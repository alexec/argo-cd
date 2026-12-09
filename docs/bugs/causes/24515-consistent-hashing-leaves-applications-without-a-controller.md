# Consistent hashing gives one cluster to two controllers, or to none

**Severity: High.** With dynamic cluster distribution and consistent hashing, a normal change (a new or a deleted application) can leave the applications of a cluster with no controller. Argo CD shows no error for most of them. The condition stays until the controller pods restart.

## Summary

Consistent hashing with bounded loads (`consistent-hashing`) gives the shard of a cluster from the list of clusters **and from the number of applications of each cluster**. Each controller pod computes this itself, so all pods must have the same application counts.

At start, each pod counts all the applications (`Init`). After this, the handlers of the Application informer count an application only when `canProcessApp` is true, that is, only when this pod owns the cluster of the application. The other pods do not count it. A pod also recomputes the shards of all the clusters each time that it counts a new or a deleted application. Thus, after one new application, the pod that owns its cluster has one more application than the other pods, and the pods compute different shards for the other clusters. Then one cluster has two owners or no owner. No pod corrects this: the next `Init` is at the next restart.

The same cause gives the problem in #28558 (see [28558](28558-consistent-hashing-orphans-clusters-after-redistribution.md)): there the pods disagree after a cluster is deleted.

## Location

Commit `1b39fe956` (`argoproj/argo-cd` `master`).

- `controller/appcontroller.go:3454-3466` (`applicationEventHandlerFuncs`, `AddFunc`): `if !ctrl.canProcessApp(obj) { return }`, then `ctrl.clusterSharding.AddApp(newApp)` at `:3465`. A pod that does not own the cluster returns before `AddApp`.
- `controller/appcontroller.go:3468-3514` (`UpdateFunc`): the same, with `UpdateApp` at `:3514`.
- `controller/appcontroller.go:3516-3538` (`DeleteFunc`): the same, with `DeleteApp` at `:3538`. A pod that does not own the cluster keeps counting an application that was deleted.
- `controller/appcontroller.go:968` (`Run`): `ctrl.clusterSharding.Init(clusters, appItems)` loads all the applications. This is the only place where the pods count the same applications.
- `controller/sharding/cache.go:253-287` (`AddApp`, `DeleteApp`, `UpdateApp`): call `updateDistribution` when the set of applications changes.
- `controller/sharding/cache.go:181-206` (`updateDistribution`): recomputes the shard of each cluster with the local application counts.
- `controller/sharding/sharding.go:203-239` (`createConsistentHashingWithBoundLoads`) and `:241-252` (`getAppDistribution`): the shard of a cluster depends on the load of the shards, which is the sum of the application counts.
- `controller/sharding/consistent/consistent.go:245-263` (`loadOK`): a shard takes a cluster only if its load is below a bound that depends on the total load.

## Property

When the clusters and the applications do not change, each cluster has exactly one owner: `StableExactlyOneOwner` in `ShardingConsistent.tla`. Also: pods that agree before a change still agree after it (`DeleteKeepsOneOwner`, see #28558).

## How found

TLA+ model `docs/bugs/models/tla/sharding/ShardingConsistent.tla`, config `ShardingConsistentApps.cfg` (TLC finds the trace in less than 3 seconds). The model has the clusters and the applications of the system, and for each pod: its own list of clusters, the applications that it counts, and its own shards. It has the bounded-load walk of `createConsistentHashingWithBoundLoads`. TLC chooses the ring position of each cluster and the cluster of each application.

The config `ShardingConsistentAppsFixed.cfg` has `CountAll = TRUE`: the handlers count each application before the `canProcessApp` check. TLC finds no error (about 10 seconds). `ShardingConsistentScaleFixed.cfg` adds a change of `spec.replicas` (3 pods, about 35 seconds).

Approximations of the model: the shard of pod `p` is `p`; the hash ring has one position for each shard (the real ring has more positions, so the real walk can differ from the model); an application keeps its cluster. The Go test below does not use these approximations.

## Counterexample

`ShardingConsistentApps.cfg`. 2 pods, 3 clusters (1, 2, 3), applications 10 and 11 on cluster 1, application 12 on cluster 2, all the ring positions 0.

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Initial | `Init`, `appcontroller.go:968` | both pods count 10, 11, 12. Both compute: cluster 1 to shard 0, cluster 2 to shard 1, cluster 3 to shard 0 |
| 2 | A person deletes application 12 (cluster 2) | | |
| 3 | `SyncApp(0, 12)`: pod 0 gets the event | `DeleteFunc`, `appcontroller.go:3538`: pod 0 does not own cluster 2 (it is on shard 1), so `canProcessApp` is false and it returns | pod 0 still counts 12. Its shards do not change |
| 4 | `SyncApp(1, 12)`: pod 1 gets the event | `DeleteFunc`: pod 1 owns cluster 2, so it calls `DeleteApp` and `updateDistribution` (`cache.go:266-272`, `:181`) | pod 1 counts 10, 11 only. It moves cluster 3 to shard 1 |

Result: cluster 3 is on shard 0 for pod 0 and on shard 1 for pod 1. Both pods process it. If the numbers go the other way, no pod processes it. The model has the case of a created application too; the Go test below uses it.

## Go test

`controller/fv_24515_consistent_hashing_app_counts_test.go`, test `TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution`. It uses two real `ApplicationController` objects (with a fake API server), the real Application informer handlers (`applicationEventHandlerFuncs`) and the real `ClusterSharding` with `consistent-hashing`. The two pods start with the same data and agree. Then the test sends the creation of one application to the handlers of both pods. It fails at commit `1b39fe956` (the sharding code on the branch is the same as on `master`):

```text
=== RUN   TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution
    fv_24515_consistent_hashing_app_counts_test.go:87: cluster https://cluster-0.example.com: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:87: cluster https://cluster-1.example.com: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:87: cluster https://cluster-2.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:87: cluster https://localhost:6443: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:93: after the creation of app-b on cluster 0:
    fv_24515_consistent_hashing_app_counts_test.go:95: shard 0: apps by cluster=map[https://cluster-0.example.com:1], shard of each cluster=map[https://cluster-0.example.com:1 https://cluster-1.example.com:1 https://cluster-2.exam
    fv_24515_consistent_hashing_app_counts_test.go:95: shard 1: apps by cluster=map[https://cluster-0.example.com:2], shard of each cluster=map[https://cluster-0.example.com:1 https://cluster-1.example.com:0 https://cluster-2.exam
    fv_24515_consistent_hashing_app_counts_test.go:97: cluster https://cluster-0.example.com: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:97: cluster https://cluster-1.example.com: processed by shards []
    fv_24515_consistent_hashing_app_counts_test.go:97: cluster https://cluster-2.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:97: cluster https://localhost:6443: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:97: 
        	Error Trace:	fv_24515_..._test.go:97
        	Error:      	Should be zero, but was 1
        	Test:       	TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution
        	Messages:   	each cluster must have exactly one owner
--- FAIL: TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution (0.80s)
```

The application `app-b` is on cluster 0. Only shard 1 owns cluster 0, so only shard 1 counts it (2 applications on cluster 0 in its view, 1 in the view of shard 0). Shard 1 moves cluster 1 to shard 0 in its own view. Shard 0 keeps cluster 1 on shard 1 in its own view. Thus no pod processes cluster 1.

## Impact

- The applications of a cluster that has no owner are not reconciled, not synced and not refreshed. The UI shows the old status. A manual sync stays in "Reconciling" (see #28558). The reporter of #24515 had 69 of 100 applications not processed.
- If a cluster has two owners, two controllers reconcile it and can write the same Application twice.
- Each new or deleted application is a chance for the pods to disagree, so the problem grows with the number of applications and clusters. It needs `consistent-hashing` and dynamic cluster distribution, or a static replica count with `consistent-hashing` (the handlers are the same). The default algorithm (`legacy`) does not use the application counts.
- Workaround: use `round-robin` or `legacy`. A restart of all the pods makes the counts equal again, until the next application change.

## Proposed fix

Each pod must count all the applications. The `canProcessApp` check must decide only if this pod reconciles the application, not if it counts it. In each of the three handlers, call `AddApp`, `UpdateApp` or `DeleteApp` before the `canProcessApp` check.

```diff
diff --git a/controller/appcontroller.go b/controller/appcontroller.go
index 8f3bc9c6a..5187f7cbc 100644
--- a/controller/appcontroller.go
+++ b/controller/appcontroller.go
@@ -3449,6 +3449,11 @@ func (ctrl *ApplicationController) invalidateAppLocalCache(obj any) {
 func (ctrl *ApplicationController) applicationEventHandlerFuncs() cache.ResourceEventHandlerFuncs {
 	return cache.ResourceEventHandlerFuncs{
 		AddFunc: func(obj any) {
+			// Every replica counts every application, so that all the replicas compute the same
+			// distribution (consistent hashing with bounded loads uses the application counts).
+			if newApp, ok := obj.(*appv1.Application); ok {
+				ctrl.clusterSharding.AddApp(newApp)
+			}
 			if !ctrl.canProcessApp(obj) {
 				return
 			}
@@ -3457,12 +3462,11 @@ func (ctrl *ApplicationController) applicationEventHandlerFuncs() cache.Resource
 			if err == nil {
 				ctrl.appRefreshQueue.AddRateLimited(key)
 			}
-			newApp, newOK := obj.(*appv1.Application)
-			if err == nil && newOK {
-				ctrl.clusterSharding.AddApp(newApp)
-			}
 		},
 		UpdateFunc: func(old, new any) {
+			if newApp, ok := new.(*appv1.Application); ok {
+				ctrl.clusterSharding.UpdateApp(newApp)
+			}
 			if !ctrl.canProcessApp(new) {
 				// Resharded elsewhere, or reconciliation disabled: this replica will not
 				// reconcile it again, so stop tracking it.
@@ -3508,7 +3512,6 @@ func (ctrl *ApplicationController) applicationEventHandlerFuncs() cache.Resource
 			if newOK && ctrl.shouldProcessOperation(newApp) {
 				ctrl.appOperationQueue.AddRateLimited(key)
 			}
-			ctrl.clusterSharding.UpdateApp(newApp)
 		},
 		DeleteFunc: func(obj any) {
 			// Unwrap DeletedFinalStateUnknown tombstones
@@ -3519,6 +3522,7 @@ func (ctrl *ApplicationController) applicationEventHandlerFuncs() cache.Resource
 			// otherwise never be forgotten.
 			if delApp, ok := obj.(*appv1.Application); ok {
 				ctrl.forgetReconciled(delApp.QualifiedName())
+				ctrl.clusterSharding.DeleteApp(delApp)
 			}
 			if !ctrl.canProcessApp(obj) {
 				return
@@ -3530,10 +3534,6 @@ func (ctrl *ApplicationController) applicationEventHandlerFuncs() cache.Resource
 				// for deletes, we immediately add to the refresh queue
 				ctrl.appRefreshQueue.Add(key)
 			}
-			delApp, delOK := obj.(*appv1.Application)
-			if err == nil && delOK {
-				ctrl.clusterSharding.DeleteApp(delApp)
-			}
 		},
 	}
 }
```

With the fix, the Go tests of #24515 and #28558 pass, and the fixed model finds no error (`ShardingConsistentAppsFixed.cfg`, `ShardingConsistentDeleteFixed.cfg`, `ShardingConsistentScaleFixed.cfg`). The existing tests of `controller` (`TestApplicationEventHandlerFuncs`, `canProcessApp`, sharding) pass.

Risks of the fix:

- Each pod now calls `updateDistribution` for each new application, not only for the applications of its own clusters. `updateDistribution` with `consistent-hashing` builds the ring again for each cluster. The cost of a start with many applications and clusters must be measured. A possible change: do not call `updateDistribution` for an application change when the algorithm does not use the application counts.
- The pods still disagree for a short time, until each pod has handled the same events. The model has this window (`Stable` is false).
- `ClusterSharding.Apps` has the key `a.Name`, without the namespace. Two applications with the same name in two namespaces use one entry. The entry that stays depends on the order of the events, which can differ between pods. From the code only; no test.

## Related issues

- #24515 (2 👍): this file.
- #28558 (4 👍): the same cause, with a cluster delete as the trigger. See [28558](28558-consistent-hashing-orphans-clusters-after-redistribution.md).
- #24520: the replica count of a pod does not change after a scale ([24520](24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md)). It is a different cause.
