# The cluster cache applies a watch event from a watch that has ended, and the cache keeps old data

**Severity: Medium.** The cache of a cluster can keep an old version of a resource, or a resource that was removed, until the next full sync (24 hours by default) or the next event for that resource. The controller shows a wrong live state, and this gives wrong OutOfSync, health and tree results. No error is logged.

Request: #31587 (formal verification of the cluster cache). This file gives what the model checked, the properties that hold, and 3 bugs. The bugs have one cause.

## Summary

The watch goroutine reads an event, then takes the store lock, then applies the event. The event does not carry the identity of its watch. `processEventWithResource` applies it with no check. So an event that the goroutine read before `stopWatching`, before `Invalidate` plus a new sync, or before a new list (after "resource version too old") is applied after that step. The new list has the same or newer data than the event. The older event replaces it. The new watch starts at the list version, so it never sends a newer event for this resource. The cache stays wrong. In batch mode the window is the batch interval (100 ms by default). Without batch mode the window is the time that the goroutine waits for the store lock. `sync` holds the store lock for the whole sync, so this time can be many seconds.

## Location

Commit `9ed20acb8` of `master`. The cache files are the same on this branch.

- `gitops-engine/pkg/cache/watch_engine.go:409` (`watchEvents`): reads the event and calls `recordEvent`.
- `gitops-engine/pkg/cache/watch_engine.go:420-441` (`recordEvent`): runs the event handlers, then takes `c.lock` (no batch), or sends to `eventMetaCh` (batch). It does not look at `ctx`.
- `gitops-engine/pkg/cache/watch_engine.go:470-524` (`processEventsBatch`, `processEventWithResource`): applies each event. No check of the watch session or of the version.
- `gitops-engine/pkg/cache/watch_engine.go:273-291` (`stopWatching`): purges the group-kind, but an event in flight still arrives.
- `gitops-engine/pkg/cache/cluster.go:693-712` (`Invalidate`) and `watch_engine.go:70-190` (`sync`): the new sync lists while the old event waits for `c.lock`.
- `gitops-engine/pkg/cache/watch_engine.go:310-340` (`loadInitialState`, with `lock=true`): the relist puts newer data in the cache while old events wait in the batch queue.

## Property

- `NoResurrection`: after `stopWatching`, no older event puts the resource back.
- `Converged`: when the cluster stops changing, the cache equals the cluster.
- `NoRegression` (order): the version of a resource in the cache does not go down.

## How found

`docs/bugs/models/tla/cache/ClusterCache.tla`, 7 configs (`StopResurrects`, `InvalidateStale`, `BatchRelistStale` and their `...Fixed` configs, and `AllFixed`). The model has one key, one API server with versions, one event log, one watch session at a time, the batch queue (`Batch`), `Invalidate`, `EnsureSynced`, `stopWatching` and the relist. The `Fix` constant turns on the proposed fix. Each config takes less than 10 seconds.

## Counterexample

TLC trace for `InvalidateStale.cfg` (`Converged` fails):

| State | Step | Go code | Result |
|---|---|---|---|
| 2 | `Sync` | `sync` lists, starts the watch | cache = v1 |
| 3 | `Write` | the pod is deleted (v2) | event v2 in the log |
| 4 | `Read` | the goroutine reads event v2 | held = {v2, session 1} |
| 5 | `Write` | the pod is created again (v3) | api = v3 |
| 6 | `Invalidate` | `Invalidate` cancels the watch | synced = FALSE |
| 7 | `Sync` | `EnsureSynced` lists v3 and starts session 2 | cache = v3 |
| 8 | `Apply` | the goroutine takes `c.lock` and applies v2 (delete) | cache has no pod; api has v3 |

`StopResurrects.cfg` (`NoResurrection` fails): sync, write v2, read v2, `Stop` (cache empty), `Apply` (cache = v2, and no watch exists). `BatchRelistStale.cfg` (`Converged` fails): sync, write v2, write v3, read v2 (in the batch queue), `Relist` (cache = v3), `Apply` of v2 from the queue.

## Go test

`gitops-engine/pkg/cache/fv_31587_stale_watch_event_test.go`, 3 tests. They use the real watch path: a fake dynamic client gives a fake watcher, and the test stops the watch goroutine in an `OnEvent` handler (before it takes the lock). They fail at commit `9ed20acb8`:

```text
=== RUN   TestFV31587StopWatchingResurrectsResource
    fv_31587_stale_watch_event_test.go:165: 
        	Error:      	Should be empty, but was 101
        	Test:       	TestFV31587StopWatchingResurrectsResource
        	Messages:   	BUG: the event from the stopped watch put the pod back in the cache; nothing watches Pod now, so nothing deletes it
--- FAIL: TestFV31587StopWatchingResurrectsResource (0.21s)
=== RUN   TestFV31587InvalidateThenStaleEvent
    fv_31587_stale_watch_event_test.go:193: 
        	Error:      	Not equal: 
        	            	expected: "102"
        	            	actual  : "101"
        	            	
        	            	Diff:
        	            	--- Expected
        	            	+++ Actual
        	            	@@ -1 +1 @@
        	            	-102
        	            	+101
        	Test:       	TestFV31587InvalidateThenStaleEvent
        	Messages:   	BUG: the event of the old watch (101) replaced the newer listed version (102) and the cache stays marked as synced
--- FAIL: TestFV31587InvalidateThenStaleEvent (0.21s)
=== RUN   TestFV31587BatchStaleEventAfterRelist
    fv_31587_stale_watch_event_test.go:223: 
        	Error:      	Not equal: 
        	            	expected: "102"
        	            	actual  : "101"
        	            	
        	            	Diff:
        	            	--- Expected
        	            	+++ Actual
        	            	@@ -1 +1 @@
        	            	-102
        	            	+101
        	Test:       	TestFV31587BatchStaleEventAfterRelist
        	Messages:   	BUG: the queued event (101) replaced the version that the relist loaded (102)
--- FAIL: TestFV31587BatchStaleEventAfterRelist (2.51s)
FAIL
FAIL	github.com/argoproj/argo-cd/gitops-engine/v3/pkg/cache	2.982s
FAIL
```

Run: `cd gitops-engine && go test -tags fv ./pkg/cache/ -run TestFV31587 -count=1 -v`

## Impact

- `stopWatching` runs when the API server answers NotFound to a watch (for example a CRD is deleted). An event in flight puts one resource back. Nothing watches the kind, so nothing removes it. The resource stays in the tree as live until the next full sync.
- `Invalidate` runs when the cluster settings or the cluster secret change. An event that is in flight during the new sync can replace newer data. The data stays old until the resource changes again.
- A relist runs on every watch resync (10 minutes by default) and on "resource version too old". With batch processing on, the old event in the queue replaces the list data. The next relist of this watch fixes it, so the wrong state lasts one watch period at most. In the other two cases the wrong state lasts until the 24 hour cluster resync.
- The window is small, so the bug is rare on a quiet cluster. A busy cluster with many events makes it more likely. There is no log message and no workaround except a refresh of the cluster cache (the "Invalidate cache" button).

## Proposed fix

Each watch session gets a context. The goroutine ends it when the session ends (resync, error, `stopWatching`, `Invalidate`). The event carries this context. The code that holds `c.lock` drops an event whose session ended. Every session ends before the next list, and the list is newer than all events that the session read, so no data is lost.

```diff
diff --git a/gitops-engine/pkg/cache/cluster.go b/gitops-engine/pkg/cache/cluster.go
index 7bc180cb4..8dd2d356a 100644
--- a/gitops-engine/pkg/cache/cluster.go
+++ b/gitops-engine/pkg/cache/cluster.go
@@ -106,6 +106,9 @@ type apiMeta struct {
 type eventMeta struct {
 	event watch.EventType
 	un    *unstructured.Unstructured
+	// ctx is done when the watch session that read the event has ended. The
+	// zero value (nil) means the event is always valid.
+	ctx context.Context
 }
 
 // ClusterInfo holds cluster cache stats
diff --git a/gitops-engine/pkg/cache/watch_engine.go b/gitops-engine/pkg/cache/watch_engine.go
index 3de55ef47..6567a3411 100644
--- a/gitops-engine/pkg/cache/watch_engine.go
+++ b/gitops-engine/pkg/cache/watch_engine.go
@@ -370,7 +370,13 @@ func (e *watchEngine) watchEvents(ctx context.Context, api kube.APIResourceInfo,
 			return fmt.Errorf("failed to create resource watcher: %w", err)
 		}
 
+		// Events of this watch are valid only while this session runs. The
+		// session ends on a resync, on an error, and on stopWatching and
+		// Invalidate (through ctx). Each of them is followed by a new list,
+		// which is newer than any event that the session read.
+		sessionCtx, endSession := context.WithCancel(ctx)
 		defer func() {
+			endSession()
 			w.Stop()
 			resourceVersion = ""
 		}()
@@ -406,7 +412,7 @@ func (e *watchEngine) watchEvents(ctx context.Context, api kube.APIResourceInfo,
 					return fmt.Errorf("failed to convert to *unstructured.Unstructured: %v", event.Object)
 				}
 
-				e.recordEvent(event.Type, obj)
+				e.recordEventFor(sessionCtx, event.Type, obj)
 				if kube.IsCRD(obj) {
 					c.handleCRDEvent(e, event.Type, obj)
 				} else if kube.IsAPIService(obj) {
@@ -418,6 +424,12 @@ func (e *watchEngine) watchEvents(ctx context.Context, api kube.APIResourceInfo,
 }
 
 func (e *watchEngine) recordEvent(event watch.EventType, un *unstructured.Unstructured) {
+	e.recordEventFor(context.Background(), event, un)
+}
+
+// recordEventFor records an event of the watch session sessionCtx. It drops the
+// event if the session ended before the event got the store lock.
+func (e *watchEngine) recordEventFor(sessionCtx context.Context, event watch.EventType, un *unstructured.Unstructured) {
 	c := e.c
 	for _, h := range c.getEventHandlers() {
 		h(event, un)
@@ -428,11 +440,14 @@ func (e *watchEngine) recordEvent(event watch.EventType, un *unstructured.Unstru
 	}
 
 	if c.batchEventsProcessing {
-		e.eventMetaCh <- eventMeta{event, un}
+		e.eventMetaCh <- eventMeta{event, un, sessionCtx}
 	} else {
 		c.lock.Lock()
 		defer c.lock.Unlock()
-		e.processEvent(key, eventMeta{event, un})
+		if sessionCtx.Err() != nil {
+			return
+		}
+		e.processEvent(key, eventMeta{event, un, sessionCtx})
 	}
 }
 
@@ -497,6 +512,9 @@ func (e *watchEngine) processEventsBatch(eventMetas []eventMeta) {
 	}()
 
 	for i, evMeta := range eventMetas {
+		if evMeta.ctx != nil && evMeta.ctx.Err() != nil {
+			continue // the watch session of this event ended
+		}
 		key := kube.GetResourceKey(evMeta.un)
 		e.processEventWithResource(key, evMeta, resources[i])
 	}
```

With the fix, the 3 Go tests pass, and `go test ./pkg/cache/` of gitops-engine passes. The fixed configs (`StopResurrectsFixed`, `InvalidateStaleFixed`, `BatchRelistStaleFixed`, `AllFixed`) find no error.

## What the model checked, and its limits

Properties that hold in the model with the fix, and in the model of master when the step is not allowed: convergence after a plain sync and watch (no step of the bugs), no regression of the version with only one watch session, and no stale data when no `Invalidate`, `stopWatching` or relist happens.

- **Invalidate during a sync.** The properties hold in the model. `sync` holds `c.lock` and `Invalidate` needs it, so `Invalidate` waits for the end of the sync and then clears `syncTime`. The cache is never marked synced with old data by this step. The model treats `sync` as one atomic step, so it does not check what happens inside `sync` when a list fails. One failed list keeps the other watches running, and the error is kept for `ClusterRetryTimeout`. This is by design.
- **Order across a UID change.** In the model, a delete and a create of the same key are two events in one log. They apply in order, when no stale event exists. The model has no UID. A UID change goes through the same code path (`onNodeUpdated`), so the bugs above also apply to it. This is not tested separately.
- **Locks.** Not modelled. By reading: the lock order is `c.lock` then `syncStatus.lock`, and `getEventHandlers` takes `handlersLock` only to copy the list, so no lock order is inverted. One finding by reading, not confirmed by a test: in batch mode `recordEvent` sends on `e.eventMetaCh` with no lock (`watch_engine.go:431`). `invalidateEventMeta` sets this field to nil. A goroutine that is in `recordEvent` during `Invalidate` can send on a nil channel and wait for ever (a leaked goroutine), and the read of the field is a data race. Confidence: medium. A test with `-race` would confirm it.
- **CRD and APIService events.** `startMissingWatches` is modelled only as `Sync` and `Stop`. The `apisMeta == nil` guard after `Invalidate` was checked by reading, and an existing test covers it.
- **Not modelled:** more than one key, owner references and the indexes (the go2lean part of #31587), paging, RBAC, the two-level resource version of a real API server.

## Related issues

- #31587 (the request for this model).
- #7556 and #9622 are not caused by this bug. See their result files.
