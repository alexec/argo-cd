//go:build fv

package cache

import (
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/watch"
	testcore "k8s.io/client-go/testing"
)

// TestFV9339WatchNotFoundRemovesKindForGood reproduces
// docs/bugs/causes/9339-watch-not-found-removes-kind-for-good.md.
//
// The watch of a kind gets "not found" from the API server. This answer also
// comes from a gateway or a proxy while its agent is down. stopWatching
// removes the kind and its resources from the cache, and no code starts the
// watch again, when the API answers again. Only a CRD event, Invalidate or the
// next full resync (24 hours by default) brings the kind back.
func TestFV9339WatchNotFoundRemovesKindForGood(t *testing.T) {
	f := newFVCluster(t, nil, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())
	require.Equal(t, "100", f.podVersion())
	w := f.watcher(t, 0) // the cache watches Pod

	var gone atomic.Bool
	var answers atomic.Int32
	f.client.PrependWatchReactor("pods", func(testcore.Action) (bool, watch.Interface, error) {
		if gone.Load() {
			answers.Add(1)
			return true, nil, apierrors.NewNotFound(schema.GroupResource{Resource: "pods"}, "")
		}
		return false, nil, nil
	})

	// The connection drops, and the gateway answers 404 to the next watch request.
	gone.Store(true)
	w.Stop()
	require.Eventually(t, func() bool { return answers.Load() >= 1 }, 5*time.Second, 10*time.Millisecond)
	time.Sleep(200 * time.Millisecond) // time for stopWatching

	// The API answers again. The Pod API still exists (discovery lists it).
	gone.Store(false)

	// The cache must watch Pod again, and get the changes of the pod.
	require.Eventually(t, func() bool {
		f.mu.Lock()
		defer f.mu.Unlock()
		return len(f.watchers) > 1
	}, 5*time.Second, 50*time.Millisecond,
		"BUG: the API answers again, but the cache opens no Pod watch (and stopWatching removed the pods): only a CRD event, Invalidate or the 24 hour resync brings them back")
	f.watcher(t, 1).Modify(fvPod("101"))
	require.Eventually(t, func() bool { return f.podVersion() == "101" }, 5*time.Second, 50*time.Millisecond)
}

// TestFV29732StopWatchingKeepsOtherNamespaces reproduces #29732: the watches of
// one kind in many namespaces share one context. stopWatching cancels all of
// them and purges one namespace. The pods of the other namespaces stay in the
// cache with no watch behind them. (A fix is proposed in #29731.)
func TestFV29732StopWatchingKeepsOtherNamespaces(t *testing.T) {
	other := fvPod("200")
	other.SetNamespace("other")
	other.SetName("pod2")
	other.SetUID("uid-2")
	f := newFVCluster(t, []UpdateSettingsFunc{SetNamespaces([]string{"default", "other"})}, runtime.Object(fvPod("100")), runtime.Object(other))
	require.NoError(t, f.cache.EnsureSynced())
	require.Equal(t, "100", f.podVersion())

	f.cache.stopWatching(schema.GroupKind{Kind: "Pod"}, "other")

	f.cache.lock.RLock()
	_, watched := f.cache.apisMeta[schema.GroupKind{Kind: "Pod"}]
	f.cache.lock.RUnlock()
	require.False(t, watched, "stopWatching removed the Pod watches of all namespaces")
	require.Empty(t, f.podVersion(),
		"BUG: no watch of Pod is left, but the pod of namespace default is still in the cache")
}
