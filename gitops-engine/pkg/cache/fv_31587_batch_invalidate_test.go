//go:build fv

package cache

import (
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
)

// goroutinesIn returns the stack dumps of the goroutines that have "fn" in their stack.
func goroutinesIn(fn string) []string {
	buf := make([]byte, 1<<20)
	buf = buf[:runtime.Stack(buf, true)]
	var found []string
	for _, g := range strings.Split(string(buf), "\n\n") {
		if strings.Contains(g, fn) {
			found = append(found, g)
		}
	}
	return found
}

// TestFV31587BatchInvalidateLeavesGoroutineOnNilChannel confirms the suspicion
// of docs/bugs/causes/31587-cluster-cache.md (batch mode, recordEvent).
//
// recordEvent runs the event handlers, then reads e.eventMetaCh with no lock and
// sends on it. Invalidate closes the channel and sets the field to nil. A watch
// goroutine that is in the handlers during Invalidate reads nil, and a send on
// a nil channel blocks for ever. The goroutine ignores its cancelled context.
func TestFV31587BatchInvalidateLeavesGoroutineOnNilChannel(t *testing.T) {
	f := newFVCluster(t, []UpdateSettingsFunc{
		SetBatchEventsProcessing(true),
		SetEventProcessingInterval(10 * time.Millisecond),
	}, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())

	arrived, release := f.blockEvent("101")
	f.watcher(t, 0).Modify(fvPod("101"))
	<-arrived // the goroutine is in the event handlers, before it reads eventMetaCh

	f.cache.Invalidate() // cancels the watch, closes the channel, sets the field to nil
	release()

	time.Sleep(500 * time.Millisecond)
	require.Empty(t, goroutinesIn("(*watchEngine).recordEvent"),
		"BUG: a watch goroutine of a cancelled watch is blocked for ever in recordEvent")
}

// TestFV31587BatchInvalidateSendOnClosedChannelIsRecovered checks the other
// order: the goroutine already waits to send when Invalidate closes the
// channel. The send panics, and watchEvents recovers from the panic. The
// event is lost, but its watch is cancelled, so nothing is wrong. This test
// passes: it records that this order is harmless.
func TestFV31587BatchInvalidateSendOnClosedChannelIsRecovered(t *testing.T) {
	var inBatch atomic.Bool
	release := make(chan struct{})
	var once sync.Once
	f := newFVCluster(t, []UpdateSettingsFunc{
		SetBatchEventsProcessing(true),
		SetEventProcessingInterval(10 * time.Millisecond),
		SetPopulateResourceInfoHandler(func(un *unstructured.Unstructured, _ bool) (any, bool) {
			if un.GetResourceVersion() == "101" {
				once.Do(func() { inBatch.Store(true); <-release }) // processEventsBatch stops here, before c.lock
			}
			return nil, false
		}),
	}, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())
	defer func() {
		select {
		case <-release:
		default:
			close(release)
		}
	}()

	w := f.watcher(t, 0)
	w.Modify(fvPod("101"))
	require.Eventually(t, inBatch.Load, 2*time.Second, 5*time.Millisecond) // the processor is busy
	before := len(goroutinesIn("(*watchEngine).recordEvent"))              // goroutines of other tests
	w.Modify(fvPod("102"))                                                 // nobody receives: the goroutine waits in the send
	require.Eventually(t, func() bool { return len(goroutinesIn("(*watchEngine).recordEvent")) == before+1 },
		2*time.Second, 5*time.Millisecond)

	f.cache.Invalidate() // closes the channel: the send panics, watchEvents recovers
	close(release)
	require.Eventually(t, func() bool { return len(goroutinesIn("(*watchEngine).recordEvent")) == before },
		2*time.Second, 5*time.Millisecond, "the goroutine must end after the panic")
}

// TestFV31587BatchInvalidateDataRace finds the data race on e.eventMetaCh. Run it with -race:
//
//	go test -race -tags fv ./pkg/cache/ -run TestFV31587BatchInvalidateDataRace -count=1
//
// recordEvent reads the field with no lock. Invalidate and sync write it under
// c.lock. The test sends events while it calls Invalidate and EnsureSynced.
func TestFV31587BatchInvalidateDataRace(t *testing.T) {
	f := newFVCluster(t, []UpdateSettingsFunc{
		SetBatchEventsProcessing(true),
		SetEventProcessingInterval(time.Millisecond),
	}, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())

	for round := 0; round < 30; round++ {
		w := f.watcher(t, round)
		stop := make(chan struct{})
		var wg sync.WaitGroup
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; ; i++ {
				select {
				case <-stop:
					return
				default:
				}
				func() {
					defer func() { _ = recover() }() // the cache stops the fake watcher on Invalidate
					w.Modify(fvPod(strconv.Itoa(1000*round + i)))
				}()
				time.Sleep(50 * time.Microsecond)
			}
		}()
		time.Sleep(2 * time.Millisecond)
		f.cache.Invalidate()
		require.NoError(t, f.cache.EnsureSynced())
		close(stop)
		wg.Wait()
	}
}

// TestFV31587BatchProcessEventsStartsOnNilChannel checks the other reader of
// the field. sync starts processEvents with `go e.processEvents()`, and
// processEvents reads e.eventMetaCh when it gets the store lock, after sync
// ended. If Invalidate takes the lock first, it closes the channel and sets
// the field to nil, and processEvents reads nil: it waits for ever on the nil
// channel (and its ticker runs for ever). The test makes this order: it holds
// the store lock through the sync and the Invalidate.
func TestFV31587BatchProcessEventsStartsOnNilChannel(t *testing.T) {
	f := newFVCluster(t, []UpdateSettingsFunc{
		SetBatchEventsProcessing(true),
		SetEventProcessingInterval(10 * time.Millisecond),
	}, fvPod("100"))
	before := len(goroutinesIn("(*watchEngine).processEvents"))

	e := watchEngineOf(f.cache)
	f.cache.lock.Lock() // what EnsureSynced does
	require.NoError(t, e.sync())
	e.onInvalidate() // Invalidate wins the lock before processEvents
	f.cache.lock.Unlock()

	time.Sleep(500 * time.Millisecond)
	require.Equal(t, before, len(goroutinesIn("(*watchEngine).processEvents")),
		"BUG: processEvents read a nil channel and runs for ever")
}
