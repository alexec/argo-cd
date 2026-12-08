# Dynamic sharding keeps the replica count from startup after a scale

**Severity: High.** A usual operation (a scale of the controller) gives no reconciliation to some clusters, with no error, until all the pods restart. The docs say that no restart is necessary.

## Summary

With dynamic cluster distribution, each application controller pod keeps the replica count that it read at startup. The pod does not change this count when a person changes `spec.replicas` of the Deployment. But the heartbeat uses the new count to assign shards. Thus, after a scale, the pods use different replica counts to put clusters on shards:

- After a scale up, two pods can process the same cluster.
- After a scale down, no pod processes some clusters.

This continues until all the pods restart. The documentation says that a change of `spec.replicas` "does not require a restart of the application controller pods" (`docs/operator-manual/dynamic-cluster-distribution.md:20-22`).

## Location

Commit `59b359e41`.

- `controller/sharding/sharding.go:458-511` (`GetClusterSharding`): reads `spec.replicas` one time and gives it to `NewClusterSharding`.
- `controller/sharding/cache.go:40-58` (`NewClusterSharding`): stores the count in `ClusterSharding.Replicas` and in the distribution function (`GetDistributionFunction(..., replicas)`). No code changes these values later.
- `controller/appcontroller.go:279-310` (`readinessHealthCheck`): calls `GetOrUpdateShardFromConfigMap` with the current `spec.replicas`, then `UpdateShard(shard)`.
- `controller/sharding/cache.go:308-316` (`UpdateShard`): changes only `Shard`, not `Replicas` or the distribution function.
- `controller/sharding/cache.go:86-99` (`isManagedShard`): compares the cluster shard (from the old count) with the new shard.

## How found

TLA+ model `docs/bugs/models/tla/sharding/ShardingDynamic.tla`, configs `ShardingScaleUp.cfg` and `ShardingScaleDown.cfg`. The TLC model checker found a violation of the invariant in less than one second.

The configs `ShardingScaleFixed.cfg` and `ShardingScaleFixedDown.cfg` turn on `FixReplicas`: a heartbeat also sets the replica count of the pod to `spec.replicas`. With this change TLC finds no error.

## Property violated

`SettledExactlyOneOwner`: when all the pods have done a heartbeat after the last change of `spec.replicas`, and the ConfigMap agrees with each pod, exactly one pod processes each cluster.

## Counterexample

The model uses `LegacyDistributionFunction`: the shard of cluster `c` is `hash(c) mod replicas`. In the model, the hash of cluster `c` is `c`, for the clusters 0 to 5.

`ShardingScaleUp.cfg` (`spec.replicas` 2 to 3):

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Initial | | `spec.replicas` = 2, no ConfigMap |
| 2 | `Start(1)` | `GetClusterSharding`, `sharding.go:458-511`; `GetOrUpdateShardFromConfigMap`, `sharding.go:306-330` | pod 1: shard 0, replicas 2 |
| 3 | `Scale(3)` | a person sets `spec.replicas` to 3 | |
| 4 | `Heartbeat(1)` | `appcontroller.go:293-302`; `sharding.go:360-367` adds entry 2 | pod 1: shard 0, replicas still 2 |
| 5 | `Start(3)` | `GetClusterSharding` reads 3 | pod 3: shard 1, replicas 3 |
| 6 | `Start(2)` | `GetClusterSharding` reads 3 | pod 2: shard 2, replicas 3 |

Result: pod 1 processes clusters with `c mod 2 = 0` (0, 2, 4). Pod 3 processes `c mod 3 = 1` (1, 4). Pod 2 processes `c mod 3 = 2` (2, 5). Thus two pods process clusters 2 and 4. No pod processes cluster 3.

`ShardingScaleDown.cfg` (`spec.replicas` 3 to 2):

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Initial | | `spec.replicas` = 3 |
| 2 | `Start(2)` | `GetClusterSharding` reads 3 | pod 2: shard 0, replicas 3 |
| 3 | `Scale(2)` | a person sets `spec.replicas` to 2 | |
| 4 | `Start(1)` | `GetClusterSharding` reads 2; `sharding.go:371-373` replaces the entries | pod 1: shard 0, replicas 2 |
| 5 | `Heartbeat(2)` | `appcontroller.go:293-302`; `sharding.go:387-416` takes the empty entry 1 | pod 2: shard 1, replicas still 3 |

Result: pod 1 processes `c mod 2 = 0` (0, 2, 4). Pod 2 processes `c mod 3 = 1` (1, 4). Two pods process cluster 4. No pod processes clusters 3 and 5.

## Confirmation

Code review: the only writes to `ClusterSharding.Replicas` and `getClusterShard` are in `NewClusterSharding` (`cache.go:40-58`). `UpdateShard` (`cache.go:308-316`) changes only `Shard`. `updateDistribution` (`cache.go:181-206`) uses the old `Replicas` and the old distribution function.

Go test `TestFV24520ScaleKeepsStartupReplicas` in `controller/sharding/fv_24520_scale_keeps_startup_replicas_test.go`. It runs the real `GetClusterSharding`, `GetOrUpdateShardFromConfigMap`, `UpdateShard`, `Init` and `IsManagedCluster` with a fake Kubernetes client, for a scale from 2 to 3 and from 3 to 2. The test fails if a cluster does not have exactly one owner.

Run `go test -tags fv ./controller/sharding/ -run TestFV24520ScaleKeepsStartupReplicas -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFV24520ScaleKeepsStartupReplicas
=== RUN   TestFV24520ScaleKeepsStartupReplicas/2-to-3
    fv_24520_scale_keeps_startup_replicas_test.go:81: shard mapping ConfigMap: [{"ShardNumber":0,"ControllerName":"pod-0","HeartbeatTime":"2026-12-08T21:49:04Z"},{"ShardNumber":1,"ControllerName":"pod-1","HeartbeatTime":"2026-12-08T21:49:04Z"},{"ShardNumber":2,"ControllerName":"pod-2","HeartbeatTime":"2026-12-08T21:49:04Z"}]
    fv_24520_scale_keeps_startup_replicas_test.go:89: pod-0: Shard=0 Replicas=2
    fv_24520_scale_keeps_startup_replicas_test.go:89: pod-1: Shard=1 Replicas=2
    fv_24520_scale_keeps_startup_replicas_test.go:89: pod-2: Shard=2 Replicas=3
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c0: processed by [pod-0]
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c1: processed by [pod-1 pod-2]
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c2: processed by [pod-0 pod-2]
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c3: processed by [pod-1]
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c4: processed by [pod-0 pod-2]
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c5: processed by [pod-1]
    fv_24520_scale_keeps_startup_replicas_test.go:106: 3 of 6 clusters are not processed by exactly one controller
=== RUN   TestFV24520ScaleKeepsStartupReplicas/3-to-2
    fv_24520_scale_keeps_startup_replicas_test.go:81: shard mapping ConfigMap: [{"ShardNumber":0,"ControllerName":"pod-1","HeartbeatTime":"2026-12-08T21:49:04Z"},{"ShardNumber":1,"ControllerName":"","HeartbeatTime":null}]
    fv_24520_scale_keeps_startup_replicas_test.go:89: pod-0: Shard=0 Replicas=3
    fv_24520_scale_keeps_startup_replicas_test.go:89: pod-1: Shard=0 Replicas=3
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c0: processed by [pod-0 pod-1]
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c1: processed by []
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c2: processed by []
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c3: processed by []
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c4: processed by []
    fv_24520_scale_keeps_startup_replicas_test.go:100: cluster c5: processed by []
    fv_24520_scale_keeps_startup_replicas_test.go:106: 6 of 6 clusters are not processed by exactly one controller
--- FAIL: TestFV24520ScaleKeepsStartupReplicas (0.01s)
```


## Impact

- After a scale up, two controllers reconcile and sync the same applications. They write the same Application status and can start the same sync operation two times.
- After a scale down, no controller reconciles the applications on some clusters. Argo CD does not show an error. The applications do not sync, and their status does not change.
- The condition continues until all the controller pods restart.

The feature is alpha (`docs/operator-manual/dynamic-cluster-distribution.md:3-7`).

## Related issue

- argoproj/argo-cd#24520 reports this bug ("some applications not be processed when shards scale down, and some applications will be process by more than one shard while scaling up"). It is open.
- argoproj/argo-cd#24147 reports allocation errors after a scale down.
- argoproj/argo-cd#30566 proposes a single-writer assignment method.

## How to reproduce

Model:

```sh
hack/tla/check.sh docs/bugs/models/tla/sharding/ShardingScaleUp.cfg docs/bugs/models/tla/sharding/ShardingScaleDown.cfg # Invariant SettledExactlyOneOwner is violated
hack/tla/check.sh docs/bugs/models/tla/sharding/ShardingScaleFixed.cfg docs/bugs/models/tla/sharding/ShardingScaleFixedDown.cfg # No error has been found
```

Cluster:

1. Install Argo CD with the controller as a Deployment (`manifests/ha/base/controller-deployment/`) and set `ARGOCD_ENABLE_DYNAMIC_CLUSTER_DISTRIBUTION=true`.
2. Set `spec.replicas` to 2. Add 6 or more clusters.
3. Set `spec.replicas` to 3. Do not restart the old pods.
4. In the logs of each controller pod, find the clusters that each pod processes. Some clusters are in the logs of two pods. Some are in the logs of no pod.
