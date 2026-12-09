# A conflict on the shard mapping ConfigMap stops the controller or leaves two owners

**Severity: Medium.** With dynamic cluster distribution, when two controller pods start together, one of them can stop (and restart). A heartbeat that fails can give one shard to two controllers.

## Summary

`GetClusterSharding` gets the shard of a new controller pod from the shard mapping ConfigMap (`argocd-app-controller-shard-cm`). Another pod can write the ConfigMap between the read and the write of this pod. Then the write fails with a Conflict. This is normal, and the code retries. The report (#21181) shows the warning `conflict when getting shard from shard mapping configMap. Retrying (0/3)` to `(3/3)`. The code has 3 problems that make these conflicts more frequent, or fatal:

1. **The retry loop does not stop after a success.** The loop calls `GetOrUpdateShardFromConfigMap` 4 times, always. A pod that got its shard at the first call writes the ConfigMap 3 more times. Each write is a new chance for a conflict with the other pods. With N pods that start together, the pods make 4 N writes and conflict with each other.
2. **A conflict on the last attempt stops the process.** The comment says "If we still see conflicts after the retries, wait for next iteration of heartbeat process". But the code passes the error of the last call to `errors.CheckError`, which calls `os.Exit(20)`. The error of the last call is a Conflict when another pod wrote at the same time. This is true also if the first calls did succeed, so that the pod already had its shard. The pod restarts and the warnings come again. The log of #21181 has 4 conflicts in 1 second; this is the path that ends in the exit.
3. **`AlreadyExists` stops the process.** On a new install the ConfigMap does not exist. Two pods that start together both get `NotFound`, and both call `Create`. The second one gets `AlreadyExists`. This error is not a Conflict, so the loop stops at once and the pod exits.

Also, a heartbeat that fails (a conflict, or an API error) does not change the shard of the pod (`readinessHealthCheck` returns the error before `UpdateShard`). The entry of the pod expires after `HeartbeatTimeout` (30 seconds). The next pod that starts takes the expired entry, and the old pod still processes the same shard until a heartbeat works. This gives two owners for the clusters of this shard.

The second warning of the report (`The cluster https://kubernetes.default.svc has no assigned shard.`) is a different thing: see "Not explained".

## Location

Commit `1b39fe956` (`argoproj/argo-cd` `master`).

- `controller/sharding/sharding.go:483-492` (`GetClusterSharding`): the loop `for i := 0; i <= AppControllerHeartbeatUpdateRetryCount; i++` has no `break` when `err == nil`. It passes `shardNumber`, which the previous call returned (`-1` after an error), as the shard of the next call.
- `controller/sharding/sharding.go:494` (`errors.CheckError(err)`): the error of the last call. `util/errors/errors.go` (`CheckError`, `Fatal`) calls `os.Exit`.
- `controller/sharding/sharding.go:485-488`: `err != nil && !apierrors.IsConflict(err)` leaves the loop for any error that is not a Conflict, including `AlreadyExists` from `Create` (`sharding.go:328-329`).
- `controller/sharding/sharding.go:313` and `:349` (`GetOrUpdateShardFromConfigMap`): Get, then Update with the resource version of the Get. Another pod can write between them.
- `controller/appcontroller.go:281-310` (`readinessHealthCheck`): on an error of `GetOrUpdateShardFromConfigMap`, it returns at `:298` and does not call `UpdateShard` (`:302`).
- `controller/sharding/sharding.go:407` (`getOrUpdateShardNumberForController`): a pod takes the first entry that is empty or expired.
- `controller/sharding/cache.go:308-316` (`UpdateShard`): changes `Shard` only. It also writes `Shard` under a read lock (`RLock`), and reads it without a lock.

## Property

- A conflict on the ConfigMap does not stop the controller: `NeverExits`.
- After a success, the loop does not call again: `StopAfterSuccess`.
- Two running pods never have the same shard: `AtMostOneShardOwner`.

## How found

TLA+ model `docs/bugs/models/tla/sharding/ShardingConflict.tla`. It splits Get and Update of the ConfigMap into two steps with a resource version, so that another pod can write between them. It has the loop of `GetClusterSharding` with 4 attempts, `Create` and `AlreadyExists`, and the heartbeat. Each run is under 6 seconds.

| Config | Invariant | Result |
|---|---|---|
| `ShardingConflictExit.cfg` | `NeverExits` | violated (`AlreadyExists` on `Create`) |
| `ShardingConflictLoop.cfg` | `StopAfterSuccess` | violated (4 states) |
| `ShardingConflictHeartbeat.cfg` | `AtMostOneShardOwner` | violated (a failed heartbeat; the loop is fixed) |
| `ShardingConflictFixed.cfg` | the 3 invariants | no error (`FixLoop`) |
| `ShardingConflictHeartbeatFixed.cfg` | the 3 invariants | no error (`FixLoop` and `FixFence`) |

The state constraint `RvBound` limits the resource version to 7 writes, because the heartbeat writes without end. So a result of "no error" is for the runs of up to 7 writes.

## Counterexample

`ShardingConflictExit.cfg` (2 pods, the ConfigMap does not exist):

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | `Start(pod 1)`, `Start(pod 2)`; both do `Get` | `sharding.go:313` | both get `NotFound` |
| 2 | pod 1 does `Create` | `sharding.go:328` | the ConfigMap exists, pod 1 has shard 0 |
| 3 | pod 2 does `Create` | `sharding.go:328` | `AlreadyExists` |
| 4 | the loop of pod 2 leaves | `sharding.go:485-488`, then `:494` | `CheckError` exits the process of pod 2 |

`ShardingConflictLoop.cfg`: pod 2 gets shard 0 at its first call (`got` is true, 3 steps). The model has the next `Get` at once: the loop does not stop. A conflict on the 4th call is then the same as in `ShardingConflictExit.cfg`, with the pod that has a shard.

`ShardingConflictHeartbeat.cfg` (heartbeat fails, the loop is fixed):

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | both pods start, pod 1 takes the entry 0 | `GetClusterSharding` | pod 1 runs with shard 0 |
| 2 | the heartbeat of pod 1 fails | `appcontroller.go:298` | `UpdateShard` is not called. Pod 1 keeps shard 0 |
| 3 | `HeartbeatTimeout` passes for the entry 0 | `sharding.go:407` | the entry is expired |
| 4 | pod 2 starts and does `Get`, `Update` | `sharding.go:404-416` | pod 2 takes the expired entry 0 |

Result: pods 1 and 2 both have shard 0 until the heartbeat of pod 1 works.

## Go test

`controller/sharding/fv_21181_conflict_on_shard_configmap_test.go`. It uses the real `GetClusterSharding` and a fake client with a reactor that makes writes fail. The tests fail at commit `1b39fe956` (the sharding code on the branch is the same as on `master`):

- `TestFV21181RetryLoopContinuesAfterSuccess`: counts the writes of one start without any error. It expects 1.
- `TestFV21181ConflictStopsTheProcess`: runs `GetClusterSharding` in a child process (because `CheckError` calls `os.Exit`) for 3 cases: a conflict on the 4th write only, a conflict on every write, and `AlreadyExists` on the first `Create`.
- `TestFV21181FailedHeartbeatKeepsShard`: pod 0 starts, its heartbeat is one hour old, and then pod 1 starts. It expects one owner of the in-cluster.

```text
=== RUN   TestFV21181RetryLoopContinuesAfterSuccess
    fv_21181_..._test.go:70: writes of the shard mapping ConfigMap in one start: 4
    fv_21181_..._test.go:71: 
--- FAIL: TestFV21181RetryLoopContinuesAfterSuccess (0.00s)
=== RUN   TestFV21181ConflictStopsTheProcess
=== RUN   TestFV21181ConflictStopsTheProcess/conflict-on-every-attempt
    fv_21181_..._test.go:118: child process: exit status 20
        time="2026-12-09T03:53:06Z" level=fatal msg="error creating shard mapping configmap Operation cannot be fulfilled on configmaps \"argocd-app-controller-shard-cm\": the object has been modified
    fv_21181_..._test.go:119: 
        	            	exit status 20
=== RUN   TestFV21181ConflictStopsTheProcess/create-race
    fv_21181_..._test.go:118: child process: exit status 20
        time="2026-12-09T03:53:06Z" level=fatal msg="unable to get shard due to error updating the sharding config map: error creating shard mapping configmap configmaps \"argocd-app-controller-shard-
    fv_21181_..._test.go:119: 
        	            	exit status 20
=== RUN   TestFV21181ConflictStopsTheProcess/conflict-on-last-attempt
    fv_21181_..._test.go:118: child process: exit status 20
        time="2026-12-09T03:53:06Z" level=fatal msg="Operation cannot be fulfilled on configmaps \"argocd-app-controller-shard-cm\": the object has been modified"
    fv_21181_..._test.go:119: 
        	            	exit status 20
--- FAIL: TestFV21181ConflictStopsTheProcess (0.27s)
    --- FAIL: TestFV21181ConflictStopsTheProcess/conflict-on-every-attempt (0.07s)
    --- FAIL: TestFV21181ConflictStopsTheProcess/create-race (0.12s)
    --- FAIL: TestFV21181ConflictStopsTheProcess/conflict-on-last-attempt (0.08s)
=== RUN   TestFV21181FailedHeartbeatKeepsShard
    fv_21181_..._test.go:150: pod-0: Shard=0, pod-1: Shard=0
    fv_21181_..._test.go:157: 
--- FAIL: TestFV21181FailedHeartbeatKeepsShard (0.00s)
FAIL
FAIL	github.com/argoproj/argo-cd/v3/controller/sharding	0.353s
FAIL
```

## Impact

- When 2 or more controller pods start together (a new install, a rollout, a scale up), one of them can stop with `error creating shard mapping configmap ... already exists` or `Operation cannot be fulfilled on configmaps ... the object has been modified`, and restart. The reporter of #21181 saw 4 conflicts in 1 second and then a restart. There is no data loss: the pod restarts and tries again. But it can restart more than once (a crash loop for a short time), and the logs show warnings at each start.
- A failed heartbeat (conflict, API error, API server slow) lets a pod keep a shard that another pod takes. For up to a heartbeat period, two controllers process the same clusters. This is the same effect as [31585 (scale down)](31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md), with another trigger.
- Workaround: start the pods one by one (a `StatefulSet` or `podManagementPolicy`), or do not use dynamic cluster distribution.

## Not explained

The second warning of the report, `The cluster https://kubernetes.default.svc has no assigned shard`, comes from `isManagedShard` (`cache.go:86-99`) for a cluster that is not in `ClusterSharding.Shards`. The report shows it after the restart, and again with `dynamicClusterDistribution` off. It has no link with the ConfigMap. I did not find its cause. The code treats it as a warning: the cluster is managed by shard 0. Confidence that it is harmless: low. No test.

## Proposed fix

1. Stop the loop at the first success.
2. Retry `AlreadyExists` like a Conflict. Keep the `shard` from the environment in a separate variable (the loop gives `-1` after an error).
3. If all the attempts fail, log a warning and continue with shard `-1`, as the comment says: the heartbeat gives the shard.
4. Make the shard a lease: the heartbeat renews it (`UpdateShard`), and a controller does not process any cluster when the last heartbeat is older than `HeartbeatTimeout - HeartbeatDuration` (20 seconds with the default values). Another pod can take the shard only after `HeartbeatTimeout` (30 seconds). `UpdateShard` also takes the write lock.

```diff
diff --git a/controller/sharding/cache.go b/controller/sharding/cache.go
index 7ea7cfaa7..eb9253188 100644
--- a/controller/sharding/cache.go
+++ b/controller/sharding/cache.go
@@ -4,6 +4,7 @@ import (
 	"maps"
 	"strconv"
 	"sync"
+	"time"
 
 	log "github.com/sirupsen/logrus"
 
@@ -35,6 +36,11 @@ type ClusterSharding struct {
 	Apps            map[string]*v1alpha1.Application
 	lock            sync.RWMutex
 	getClusterShard DistributionFunction
+	// leased is true with dynamic cluster distribution. The shard is valid only for
+	// HeartbeatTimeout - HeartbeatDuration after the last successful heartbeat (UpdateShard): after
+	// HeartbeatTimeout another controller can take the shard.
+	leased        bool
+	lastHeartbeat time.Time
 }
 
 func NewClusterSharding(_ db.ArgoDB, shard, replicas int, shardingAlgorithm string) ClusterShardingCache {
@@ -64,7 +70,7 @@ func (sharding *ClusterSharding) IsManagedCluster(c *v1alpha1.Cluster) bool {
 	if c == nil {
 		// nil cluster (an unresolvable destination) is managed by shard 0 only, as the distribution
 		// functions assign it, so that it is not processed by every shard.
-		return sharding.Shard == 0
+		return sharding.Shard == 0 && sharding.leaseValid()
 	}
 	return sharding.isManagedShard(c.Server, c.Annotations)
 }
@@ -76,7 +82,7 @@ func (sharding *ClusterSharding) IsManagedClusterByServer(server string) (bool,
 	defer sharding.lock.RUnlock()
 	c, ok := sharding.Clusters[server]
 	if !ok {
-		return sharding.Shard == 0, false
+		return sharding.Shard == 0 && sharding.leaseValid(), false
 	}
 	return sharding.isManagedShard(server, c.Annotations), true
 }
@@ -84,6 +90,9 @@ func (sharding *ClusterSharding) IsManagedClusterByServer(server string) (bool,
 // isManagedShard reports whether the cluster identified by the given server URL and annotations
 // belongs to this shard. Callers must hold at least the read lock.
 func (sharding *ClusterSharding) isManagedShard(server string, annotations map[string]string) bool {
+	if !sharding.leaseValid() {
+		return false
+	}
 	if skipReconcile, err := strconv.ParseBool(annotations[common.AnnotationKeyAppSkipReconcile]); err == nil && skipReconcile {
 		log.Debugf("Cluster %s has %s annotation set, skipping", server, common.AnnotationKeyAppSkipReconcile)
 		return false
@@ -304,13 +313,27 @@ func (sharding *ClusterSharding) GetAppDistribution() map[string]int {
 	return appDistribution
 }
 
-// UpdateShard will update the shard of ClusterSharding when the shard has changed.
+// leaseValid reports whether this controller can still process its shard. Callers must hold at least the read lock.
+func (sharding *ClusterSharding) leaseValid() bool {
+	if !sharding.leased {
+		return true
+	}
+	validFor := time.Duration(HeartbeatTimeout-HeartbeatDuration) * time.Second
+	return heartbeatCurrentTime().Sub(sharding.lastHeartbeat) <= validFor
+}
+
+// UpdateShard renews the lease of the shard (it is called after each successful heartbeat), and updates the
+// shard of ClusterSharding when the shard has changed. It returns true when the caller must process all the
+// applications again: the shard has changed, or the lease had expired.
 func (sharding *ClusterSharding) UpdateShard(shard int) bool {
+	sharding.lock.Lock()
+	defer sharding.lock.Unlock()
+	lapsed := sharding.leased && !sharding.leaseValid()
+	sharding.leased = true
+	sharding.lastHeartbeat = heartbeatCurrentTime().Time
 	if shard != sharding.Shard {
-		sharding.lock.RLock()
 		sharding.Shard = shard
-		sharding.lock.RUnlock()
 		return true
 	}
-	return false
+	return lapsed
 }
diff --git a/controller/sharding/sharding.go b/controller/sharding/sharding.go
index 02a7b4c0a..197a6c0a5 100644
--- a/controller/sharding/sharding.go
+++ b/controller/sharding/sharding.go
@@ -479,17 +479,25 @@ func GetClusterSharding(kubeClient kubernetes.Interface, settingsMgr *settings.S
 		if enableDynamicClusterDistribution {
 			var err error
 			// retry 3 times if we find a conflict while updating shard mapping configMap.
-			// If we still see conflicts after the retries, wait for next iteration of heartbeat process.
+			// Another controller that starts at the same time can also make the ConfigMap before this one does
+			// (AlreadyExists). Stop at the first success: each write is a new chance for a conflict.
+			envShard := shardNumber
 			for i := 0; i <= common.AppControllerHeartbeatUpdateRetryCount; i++ {
-				shardNumber, err = GetOrUpdateShardFromConfigMap(kubeClient, settingsMgr, replicasCount, shardNumber)
-				if err != nil && !apierrors.IsConflict(err) {
-					err = fmt.Errorf("unable to get shard due to error updating the sharding config map: %w", err)
+				shardNumber, err = GetOrUpdateShardFromConfigMap(kubeClient, settingsMgr, replicasCount, envShard)
+				if err == nil {
 					break
 				}
-				// if `err == nil`, should not log the following warning message
-				if err != nil {
-					log.Warnf("conflict when getting shard from shard mapping configMap. Retrying (%d/3)", i)
+				if !apierrors.IsConflict(err) && !apierrors.IsAlreadyExists(err) {
+					err = fmt.Errorf("unable to get shard due to error updating the sharding config map: %w", err)
+					break
 				}
+				log.Warnf("conflict when getting shard from shard mapping configMap (attempt %d/%d)", i+1, common.AppControllerHeartbeatUpdateRetryCount+1)
+			}
+			if err != nil && (apierrors.IsConflict(err) || apierrors.IsAlreadyExists(err)) {
+				// If we still see conflicts after the retries, wait for next iteration of heartbeat process.
+				// Do not stop the controller: the heartbeat gives the shard.
+				log.Warn("could not get a shard from the shard mapping configMap. The next heartbeat will get it")
+				shardNumber, err = -1, nil
 			}
 			errors.CheckError(err)
 		} else {
@@ -508,5 +516,10 @@ func GetClusterSharding(kubeClient kubernetes.Interface, settingsMgr *settings.S
 		shardNumber = 0
 	}
 	db := db.NewDB(settingsMgr.GetNamespace(), settingsMgr, kubeClient)
-	return NewClusterSharding(db, shardNumber, replicasCount, shardingAlgorithm), nil
+	clusterSharding := NewClusterSharding(db, shardNumber, replicasCount, shardingAlgorithm)
+	if enableDynamicClusterDistribution {
+		// The shard is a lease: the heartbeat renews it (UpdateShard).
+		clusterSharding.UpdateShard(shardNumber)
+	}
+	return clusterSharding, nil
 }
```

With the fix, the 3 Go tests pass (also the 3 cases of the child process), the existing tests of `controller/sharding` pass, and the fixed models find no error (`ShardingConflictFixed.cfg`, `ShardingConflictHeartbeatFixed.cfg`).

Limits of the fix: the lease needs the clocks of the pods to agree to within `HeartbeatDuration` (10 seconds). When the lease ends, the pod ignores the events of its applications, so `UpdateShard` returns `true` at the next successful heartbeat and the caller starts a resync (`resyncAppsAfterShardChange`). A pod with shard `-1` after the start has no cluster to process until its first heartbeat (up to 10 seconds).

## Related issues

- #21181 (5 👍): this file.
- [31585: scale down gives one shard to two controllers](31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md): another trigger of two owners.
- [24520](24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md): the replica count of a pod after a scale.
