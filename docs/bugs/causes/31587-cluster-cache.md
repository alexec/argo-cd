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
- **Locks.** Modelled in the second pass (see "Second pass" below). The suspicion about `eventMetaCh` is confirmed: `31587-batch-invalidate-nil-channel.md`.
- **CRD and APIService events.** `startMissingWatches` is modelled only as `Sync` and `Stop`. The `apisMeta == nil` guard after `Invalidate` was checked by reading, and an existing test covers it.
- **Not modelled in the first pass** (done in the second pass, see below): more than one key, UIDs, owner references and the indexes, the locks, namespaces and permissions. Still not modelled: paging, the two-level resource version of a real API server.

## Second pass: more keys, UIDs, indexes, locks, namespaces, and open bugs

Branch `fv/cluster-cache-2`. Cache files as in commit `1b39fe956` of `master`. Models are in `docs/bugs/models/tla/cache/` (README there). Run: `hack/tla/check.sh docs/bugs/models/tla/cache`. Each config declares its expected result.

| Model | What it covers | Configs |
|---|---|---|
| `ClusterCacheKeys.tla` | 2 keys, 2 UIDs, owner references, `parentUIDToChildren`, `onNodeUpdated` with a new UID (#30705), relist (`replaceResourceCache`), `stopWatching`, `Invalidate`, stale events | `KeysIndexHolds`, `KeysIndexAllSteps`, `KeysStaleDelete`, `KeysStaleDeleteUid`, `KeysStaleDeleteFixed`, `KeysAllFixed` |
| `HierarchyWalk.tla` | `buildGraph`, `iterateChildrenV2`, `processNamespaceHierarchy`, `processCrossNamespaceChildren`, `iterateChildrenUsingIndex`, on all graphs of 3 keys (cycles, self-references, name-based references) | `WalkMaster`, `WalkMissesNameChildren`, `WalkMissesNameChildrenFixed` |
| `ClusterCacheLocks.tla` | store lock (RWMutex with a waiting writer), live-state lock of the controller, list semaphore, batch channel, the two handlers that the controller registers | `LocksNoBatch`, `LocksBatchNilChannel`(+`Fixed`), `LocksHandlerReenters`, `LocksLiveLockHeldDuringCall`, `LocksHungList`(+`Timeout`) |
| `ClusterCacheWatches.tla` | the watch of one kind in the namespaces of the cluster secret: sync, `startMissingWatches`, `stopWatching`, `Invalidate`, respectRBAC (`disabled`, `normal`, `strict`), 401, 403, 404, CRD that goes and comes back | `Watch*`, `Unauthorized401*`, `SyncFailsClosed`, `PermGrantedLater` |

### Properties that hold

- **The indexes.** `nsIndex` and `parentUIDToChildren` equal the value that the resources give after each event: with a delete and a create of the same name and a new UID, with owner references that change, with stale events, `Invalidate`, `stopWatching` and relist (TLC: 1.4 million states, `KeysIndexAllSteps`). A random test on the real code agrees: 40 seeds of 1,500 events (create, update, delete, new UID, owner references with and without UID, StatefulSet to PVC inferred references), `TestFV31587IndexesEqualValueFromResources`.
- **The walk** calls the action one time for each resource, finds nothing that is not a descendant, finds the namespaced children of cluster-scoped parents (also through a cluster-scoped intermediate, #24379, #26408), and ends on every cycle and self-reference (`WalkMaster`: 110,592 graphs). One exception: `31587-cross-namespace-walk-misses-name-based-children.md`.
- **The lock protocol has no deadlock**: store lock, live lock, list semaphore, handlers lock and batch channel, with the handlers of the controller (`LocksNoBatch`). The handler of the controller takes the live lock for reading only, and the controller releases `liveStateCache.lock` before it calls the cluster cache.
- **UID change** (#30705): a delete and a create of the same name apply in order in one watch session. The only wrong result comes from a stale event (the bug of the first pass; `KeysStaleDeleteUid` shows it for a delete).
- **A CRD that goes away and comes back** recovers (`WatchSharedCtxFixed`): the Added event runs `startMissingWatches`.

### What the models refuted

- The triage bot of #28928 says that `sync` holds a read lock and the watch goroutines wait for the write lock. This is not so: `sync` holds the **write** lock, and `RunAllAsync` waits for the workers, not for the watch goroutines. `LocksNoBatch` finds no cycle. The dump of #28928 (a sync that waits 966 minutes in `RunAllAsync`, watch goroutines that wait for `c.lock`) fits a sync **worker** that never returns: a list that never answers keeps a permit of the list semaphore, and the other workers wait for a permit (`LocksHungList` finds this deadlock). The REST client of the controller has `config.Timeout = 0` and `ARGOCD_K8S_SERVER_SIDE_TIMEOUT` is 0 by default (`pkg/apis/application/v1alpha1/types.go:4378`, `cluster_constants.go:66`), so nothing ends a list that does not answer. This is a possible cause only. The dump has no stack of a worker, so it is not confirmed. A deadline on each list ends the wait (`LocksHungListTimeout`).
- An `Invalidate` during a sync does not leave a synced cache with old data (first pass, still true).
- The lock order `c.lock` then `syncStatus.lock`, and `handlersLock` held only to copy the list: no inversion.
- A send on a channel that `Invalidate` closed, when the goroutine already waits to send: the send panics and `watchEvents` recovers. Harmless.
- #15464 and #14134 (`Watch failed ... context canceled` every 12 hours): not reproduced. With a fake watcher, a cancelled watch ends with no log line. The log line comes from the real HTTP watch in `client-go` (`retrywatcher.go`) when `sync` cancels the watches (the cache age goes to 0 at the same time, as #15464 reports). No data is wrong. Not confirmed.

### Bugs found in the second pass

| Bug | Severity | Test | File |
|---|---|---|---|
| Batch mode: `Invalidate` leaves a goroutine on a nil channel (two readers) | Low | `TestFV31587BatchInvalidateLeavesGoroutineOnNilChannel`, `TestFV31587BatchProcessEventsStartsOnNilChannel` | `31587-batch-invalidate-nil-channel.md` |
| A "not found" answer to a watch removes the kind for good (#9339) | Medium | `TestFV9339WatchNotFoundRemovesKindForGood` | `9339-watch-not-found-removes-kind-for-good.md` |
| `stopWatching` keeps the other namespaces (#29732, fix open in #29731) | Low | `TestFV29732StopWatchingKeepsOtherNamespaces` | `29732-stop-watching-keeps-other-namespaces.md` |
| A 401 during a sync drops the kind (respectRBAC `normal`) | Medium | `TestFV31587UnauthorizedListDropsKindForTheWholeSync` | `31587-unauthorized-list-drops-kind-until-resync.md` |
| The walk from a cluster-scoped parent misses name-based children | Low | `TestFV31587CrossNamespaceWalkMissesNameBasedChildren` | `31587-cross-namespace-walk-misses-name-based-children.md` |

With all the fixes of the 6 files applied in order (this file, then the others), the 12 `fv` tests of the package pass, `go test ./pkg/cache/...` of gitops-engine passes, and the fixed configs find no error.

### Design choices that the model explains (not bugs in the code)

- **One failing kind fails the whole cluster** (#20828, 17 👍; #24709). With respectRBAC `disabled`, `sync` returns the first list error (`RunAllAsync`), so all the applications of the cluster show an error: for example a conversion webhook that is down, or a deleted namespace that stays in the `namespaces` list of the cluster secret and gives 403. `SyncFailsClosed.cfg` shows it (`SyncUsable` violated). It protects against a wrong live state (a kind that is missing from the cache would look deleted). Workarounds: `resource.exclusions` for the kind, respectRBAC `normal` for 403, or remove the namespace from the secret. A change needs a decision of the maintainers, so there is no fix here.
- **respectRBAC `normal` drops a kind that is forbidden at the sync**, also if the permission comes later (`PermGrantedLater.cfg`), until the next full sync.

### Limits

- **The data race on `eventMetaCh` is not confirmed by the race detector.** This machine has no C compiler, so `go test -race` cannot run. The two hangs are confirmed by tests. The `-race` run is still to do (`TestFV31587BatchInvalidateDataRace`).
- `HierarchyWalk.tla` takes the keys in a fixed order (Go ranges over maps in a random order), and the action always returns true. A prune (`action` returns false) can make the action run more than one time for a resource with two parents. The model does not cover this.
- `ClusterCacheWatches.tla` has one kind, 2 namespaces, and runs a pass over all namespaces in one step. It does not model the details of a partial sync (workers in parallel). The prefix rule (namespaces before the first failing one are kept) is an approximation of `processApi`.
- `ClusterCacheLocks.tla` models one pass of each thread, with a semaphore of 1 permit (the real default is 50). A hung list is an assumption (see above). The model does not look at the content of the handlers, only at the locks that they take.
- The fixes are proposals. They were tested with the `fv` tests, the existing tests of `pkg/cache`, and the fixed configs. They are not in the Argo CD code.
- The fix for the 401 and the fix for #9339 change behaviour. A maintainer must agree.

## Related issues

- #31587 (the request for this model).
- #7556 and #9622 are not caused by this bug. See their result files.
