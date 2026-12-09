# A cluster delete can leave a cluster with no controller (consistent hashing)

**Severity: High.** With consistent hashing, the delete of a cluster secret can leave the applications of other clusters with no controller. They are not reconciled, and a manual sync stays in "Reconciling".

## Summary

This is the same cause as [24515](24515-consistent-hashing-leaves-applications-without-a-controller.md). The pods count only the applications of the clusters that they own, so their application counts differ. The difference does not show: a pod recomputes the shard of each cluster only when a cluster or an application changes, and the pods agree on the shards that they computed at the last event. When a person deletes a cluster, each pod recomputes all the shards with its own application counts, and the pods compute different results. A cluster that is on shard A for one pod and on shard B for another pod has two owners. A cluster that is on no valid shard for the pod that should own it has none.

The reporter says that the problem comes "at times" after the delete of a cluster. This agrees with the model: the pods agree until the first event that makes all of them recompute.

## Location

Commit `1b39fe956` (`argoproj/argo-cd` `master`).

- `controller/appcontroller.go:3454-3538`: the Application handlers call `AddApp`, `UpdateApp`, `DeleteApp` only if `canProcessApp` is true (see [24515](24515-consistent-hashing-leaves-applications-without-a-controller.md) for each line).
- `controller/sharding/cache.go:127-135` (`Delete`): deletes the cluster and calls `updateDistribution`. The cluster informer calls it on every pod.
- `controller/sharding/cache.go:181-206` (`updateDistribution`): recomputes all the shards with `sharding.Apps`, the local application counts.
- `controller/sharding/sharding.go:203-239` (`createConsistentHashingWithBoundLoads`): the bounded load depends on the application counts.

A change of the cluster secret that does not change its `ID`, `Server` or `shard` (for example a new token from Crossplane) does not call `updateDistribution` (`cache.go:161-169`, `hasShardingUpdates`, `cache.go:209-230`). So the constant updates in the report are not the trigger by themselves. A tool that deletes and creates the secret, or that changes its name or server, is.

## Property

If the pods agree when a cluster is deleted, they agree when they are stable again: `DeleteKeepsOneOwner` in `ShardingConsistent.tla`.

## How found

TLA+ model `docs/bugs/models/tla/sharding/ShardingConsistent.tla`, config `ShardingConsistentDelete.cfg` (about 20 seconds). `AppsFirst` makes the application changes come before the cluster delete. The variable `hist.ok` records that the pods were stable and had one owner for each cluster at the time of the first cluster delete. The invariant says that they still have it after.

The config `ShardingConsistentDeleteFixed.cfg` (`CountAll = TRUE`) finds no error (about 10 seconds).

## Counterexample

`ShardingConsistentDelete.cfg`. 2 pods, clusters 1, 2, 3, applications 10 and 12 on cluster 1, 11 and 13 on cluster 2. All ring positions are 0.

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Initial | `Init`, `appcontroller.go:968` | both pods count 10, 11, 12. Shards: cluster 1 to 0, cluster 2 to 1, cluster 3 to 0 |
| 2 | A person creates application 13 (cluster 2) | | |
| 3 | `SyncApp(0, 13)` | `AddFunc`, `appcontroller.go:3455-3457`: pod 0 does not own cluster 2, so it returns | pod 0 counts 10, 11, 12 |
| 4 | `SyncApp(1, 13)` | `AddFunc`, `:3465`: pod 1 owns cluster 2, so it calls `AddApp`, which calls `updateDistribution` (`cache.go:253-263`) | pod 1 counts 10 to 13. The shards do not change. Both pods agree on the owner of each cluster, and the pods are stable |
| 5 | A person deletes cluster 1 | | |
| 6 | `SyncCluster(0, 1)` | `Delete`, `cache.go:127-135` | pod 0 computes with 3 applications: cluster 2 to 0, cluster 3 to 0 |
| 7 | `SyncCluster(1, 1)` | `Delete` | pod 1 computes with 4 applications: cluster 2 to 0, cluster 3 to 1 |

Result: pod 0 and pod 1 both process cluster 3.

## Go test

`controller/fv_24515_consistent_hashing_app_counts_test.go`, test `TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge`. Two real controllers, the real handlers, consistent hashing. The pods start with 6 applications and agree. A seventh application is created on cluster 0: the pods still agree. Then the cluster 1 is deleted on both pods. It fails at commit `1b39fe956` (the sharding code on the branch is the same as on `master`):

```text
=== RUN   TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge
    fv_24515_consistent_hashing_app_counts_test.go:113: cluster https://cluster-0.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:113: cluster https://cluster-1.example.com: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:113: cluster https://cluster-2.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:113: cluster https://localhost:6443: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:119: after the creation of app-g on cluster 0:
    fv_24515_consistent_hashing_app_counts_test.go:120: cluster https://cluster-0.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:120: cluster https://cluster-1.example.com: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:120: cluster https://cluster-2.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:120: cluster https://localhost:6443: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:125: after the deletion of cluster 1:
    fv_24515_consistent_hashing_app_counts_test.go:126: cluster https://cluster-0.example.com: processed by shards [0]
    fv_24515_consistent_hashing_app_counts_test.go:126: cluster https://cluster-2.example.com: processed by shards []
    fv_24515_consistent_hashing_app_counts_test.go:126: cluster https://localhost:6443: processed by shards [1]
    fv_24515_consistent_hashing_app_counts_test.go:126: 
        	Error Trace:	fv_24515_..._test.go:126
        	Error:      	Should be zero, but was 1
        	Test:       	TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge
        	Messages:   	each remaining cluster must have exactly one owner
--- FAIL: TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge (0.68s)
```

After the delete, the cluster `cluster-2` has no owner.

## Impact

As in the report: "All apps of some clusters are no longer getting reconciled (or if someone presses sync, they stay in reconciling forever because that cluster is not assigned to any controller shards" and no controller restarted. The problem is random because it needs a difference in the application counts at the time of the delete. With more clusters and more changes, it is more likely.

Workaround: restart all the controller pods (each `Init` counts all the applications), or use another algorithm (`round-robin`, `legacy`).

## Proposed fix

The fix of [24515](24515-consistent-hashing-leaves-applications-without-a-controller.md) is the fix of this problem: each pod counts all the applications. With it, both Go tests pass.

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

## Related issues

- #28558 (4 👍): this file.
- #24515 (2 👍): the same cause, see [24515](24515-consistent-hashing-leaves-applications-without-a-controller.md).
- Two people offered to fix this in the comments of #28558 (the same change as above, in the handlers).
