# In batch mode, Invalidate leaves a goroutine that waits for ever on a nil channel

**Severity: Low.** Each `Invalidate` that runs while an event is in flight can leave one watch goroutine (or the event processor) that never ends. The goroutine holds its stack and one event. The cache data stays correct.

Request: #31587 (formal verification of the cluster cache). This file confirms the suspicion of the first pass (`31587-cluster-cache.md`, "Not confirmed"), and finds a second reader of the same field.

## Summary

With `batchEventsProcessing`, the watch goroutines send events on `watchEngine.eventMetaCh`, and the goroutine `processEvents` receives them. `Invalidate` closes the channel and sets the field to `nil`, under `c.lock`. Two readers of the field do not hold `c.lock` when they read it, or read it late:

1. `recordEvent` runs the event handlers, then reads `e.eventMetaCh` with no lock and sends on it. If `Invalidate` ran in between, the field is `nil`. A send on a `nil` channel waits for ever. The goroutine does not look at its own context, which `Invalidate` cancelled.
2. `sync` starts `go e.processEvents()` while it holds `c.lock`. `processEvents` reads the field after it gets `c.lock`, so after `sync` ends. If `Invalidate` gets the lock first, the field is `nil`, and `processEvents` waits for ever on a `nil` channel in its `select` (and its ticker runs for ever).

Read and write of the field with no common lock is also a data race in the Go memory model. The race detector could not run on the machine of this work (no C compiler, so no `-race`), so the race itself is **not confirmed by a tool**. The two hangs are confirmed by tests.

When `Invalidate` closes the channel while a goroutine already waits to send, the send panics. `watchEvents` recovers from the panic, and the watch is cancelled, so this order is harmless (`TestFV31587BatchInvalidateSendOnClosedChannelIsRecovered` passes).

## Location

Commit `1b39fe956` of `master` (the cache files are the same on this branch).

- `gitops-engine/pkg/cache/watch_engine.go:420-441` (`recordEvent`): the send at `:431` reads `e.eventMetaCh` with no lock.
- `gitops-engine/pkg/cache/watch_engine.go:302-307` (`invalidateEventMeta`): `close` and `= nil`. Called by `Invalidate` (`:291-298`) and by `sync` (`:107`).
- `gitops-engine/pkg/cache/watch_engine.go:146` and `:439-447` (`sync`, `processEvents`): the goroutine reads the field late.

## Property

- A watch goroutine ends when its context ends (`Locks` model: no thread waits for ever).
- `processEvents` always gets the channel of the sync that started it.

## How found

`docs/bugs/models/tla/cache/ClusterCacheLocks.tla`, config `LocksBatchNilChannel.cfg` (TLC: `Deadlock reached`). The model has the store lock, the live-state lock, the list semaphore and the channel. A thread that sends on, or receives from, the `nil` channel has no step: TLC reports a deadlock. `LocksBatchNilChannelFixed.cfg` (the fix below) finds no error.

## Counterexample

TLC trace (`LocksBatchNilChannel.cfg`), reader 1: `E` (a watch goroutine) is in its handlers, `I` (Invalidate) takes the store lock, closes the channel and sets `ch = nil`, `E` reads `ch = nil` and has no next step. Reader 2: `S` (sync) makes the channel and starts `P` (processEvents), `I` takes the lock before `P`, `P` reads `ch = nil`.

## Go test

`gitops-engine/pkg/cache/fv_31587_batch_invalidate_test.go`. Two tests fail at commit `1b39fe956`:

```text
=== RUN   TestFV31587BatchInvalidateLeavesGoroutineOnNilChannel
        	Error:      	Should be empty, but was [goroutine 28 [chan send (nil chan)]:
        	            	github.com/argoproj/argo-cd/gitops-engine/v3/pkg/cache.(*watchEngine).recordEvent(...)
        	            		.../watch_engine.go:431 +0x1e9
        	Messages:   	BUG: a watch goroutine of a cancelled watch is blocked for ever in recordEvent
--- FAIL: TestFV31587BatchInvalidateLeavesGoroutineOnNilChannel (0.51s)
=== RUN   TestFV31587BatchProcessEventsStartsOnNilChannel
        	Error:      	Not equal: expected: 0, actual  : 1
        	Messages:   	BUG: processEvents read a nil channel and runs for ever
--- FAIL: TestFV31587BatchProcessEventsStartsOnNilChannel (0.51s)
```

Run: `cd gitops-engine && go test -tags fv ./pkg/cache/ -run 'TestFV31587Batch' -count=1 -v`

`TestFV31587BatchInvalidateDataRace` sends events while it calls `Invalidate` and `EnsureSynced`. It is meant for `go test -race`. It passes without `-race`.

## Impact

`Invalidate` runs when the cluster settings, the cluster secret or the CA bundle change. The window is the time between the event handlers and the channel read, so the leak is rare. One leaked goroutine is a few KB. There is no wrong data. Only batch mode is affected (`ARGOCD_CLUSTER_CACHE_BATCH_EVENTS_PROCESSING`, default on).

## Proposed fix

`recordEvent` reads the field under `c.lock.RLock()` and waits on the context of the watch session too. `sync` gives the channel to `processEvents`. The fix builds on the session context of `31587-cluster-cache.md` (apply that fix first).

```diff
--- a/gitops-engine/pkg/cache/watch_engine.go
+++ b/gitops-engine/pkg/cache/watch_engine.go
@@ -143,7 +143,9 @@
 	}
 
 	if c.batchEventsProcessing {
-		go e.processEvents()
+		// Pass the channel: the goroutine must not read the field later, because
+		// Invalidate can set it to nil before the goroutine runs.
+		go e.processEventsOn(e.eventMetaCh)
 	}
 
 	discoveryEnd = time.Now()
@@ -440,7 +442,16 @@
 	}
 
 	if c.batchEventsProcessing {
-		e.eventMetaCh <- eventMeta{event, un, sessionCtx}
+		// Read the field under the store lock: Invalidate and sync write it
+		// under this lock. Wait on the session context too: Invalidate sets the
+		// field to nil, and a send on a nil channel never ends.
+		c.lock.RLock()
+		ch := e.eventMetaCh
+		c.lock.RUnlock()
+		select {
+		case ch <- eventMeta{event, un, sessionCtx}:
+		case <-sessionCtx.Done():
+		}
 	} else {
 		c.lock.Lock()
 		defer c.lock.Unlock()
@@ -452,14 +463,18 @@
 }
 
 func (e *watchEngine) processEvents() {
+	e.c.lock.Lock()
+	ch := e.eventMetaCh
+	e.c.lock.Unlock()
+	e.processEventsOn(ch)
+}
+
+// processEventsOn applies the events that arrive on ch, until ch is closed.
+func (e *watchEngine) processEventsOn(ch chan eventMeta) {
 	c := e.c
 	log := c.log.WithValues("functionName", "processItems")
 	log.V(1).Info("Start processing events")
 
-	c.lock.Lock()
-	ch := e.eventMetaCh
-	c.lock.Unlock()
-
 	eventMetas := make([]eventMeta, 0)
 	ticker := time.NewTicker(c.eventProcessingInterval)
 	defer ticker.Stop()
```

With the fix, the 4 batch tests pass, and `go test ./pkg/cache/...` of gitops-engine passes. The fixed model finds no error (`LocksBatchNilChannelFixed.cfg`).

## Related issues

- #31587 (request). Related fixes of the same area: #28343, #30171.
