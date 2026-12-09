# TLA+ model of dynamic cluster distribution (application controller)

`ShardingDynamic.tla` models the shard mapping ConfigMap, the heartbeat in `readinessHealthCheck`, controller pods that start and stop, and changes of `spec.replicas`, at commit 59b359e41. See the comments in the file for the Go line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/sharding
```

| Config | Invariant | Expected result |
|---|---|---|
| `ShardingScaleUp.cfg` | `SettledExactlyOneOwner` | violated ([24520](../../../causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md)) |
| `ShardingScaleDown.cfg` | `SettledExactlyOneOwner` | violated (the same bug) |
| `ShardingScaleFixed.cfg` | `SettledExactlyOneOwner` | no error (`FixReplicas` on) |
| `ShardingScaleFixedDown.cfg` | `SettledExactlyOneOwner` | no error (`FixReplicas` on) |
| `ShardingTransient.cfg` | `AtMostOneOwner` | violated ([31585](../../../causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md)) |

Each config takes less than 3 seconds.

## Round 3: consistent hashing and conflicts on the ConfigMap

Two more specs, at `argoproj/argo-cd` `master` 1b39fe956. A folder with more than one spec needs `\* SPEC: <Name>` in each config.

`ShardingConsistent.tla` models consistent hashing with bounded loads (`createConsistentHashingWithBoundLoads`) with a copy of the clusters and the applications in each pod, the Application informer handlers (`canProcessApp` before `AddApp`), cluster add and delete, and a change of `spec.replicas`. `CountAll` turns on the proposed fix. TLC chooses the ring position of each cluster and the cluster of each application.

| Config | Check | Expected result | Time |
|---|---|---|---|
| `ShardingConsistentApps.cfg` | `StableExactlyOneOwner` | violated ([24515](../../../causes/24515-consistent-hashing-leaves-applications-without-a-controller.md)) | 3 s |
| `ShardingConsistentDelete.cfg` | `DeleteKeepsOneOwner` | violated ([28558](../../../causes/28558-consistent-hashing-orphans-clusters-after-redistribution.md)) | 16 to 24 s |
| `ShardingConsistentAppsFixed.cfg` | `StableExactlyOneOwner` | no error (`CountAll`) | 10 to 13 s |
| `ShardingConsistentDeleteFixed.cfg` | `DeleteKeepsOneOwner` | no error (`CountAll`) | 10 to 13 s |
| `ShardingConsistentScaleFixed.cfg` | `StableExactlyOneOwner` | no error (`CountAll`, 3 pods, a change of replicas) | 36 to 57 s |

`ShardingConflict.tla` models the shard mapping ConfigMap with a resource version (Get and Update are two steps), the retry loop of `GetClusterSharding`, `Create` with `AlreadyExists`, and the heartbeat that fails. `FixLoop` and `FixFence` turn on the proposed fix. The state constraint `RvBound` limits the number of writes.

| Config | Check | Expected result | Time |
|---|---|---|---|
| `ShardingConflictExit.cfg` | `NeverExits` | violated ([21181](../../../causes/21181-conflict-when-getting-shard-from-shard-mapping-configmap.md)) | 2 s |
| `ShardingConflictLoop.cfg` | `StopAfterSuccess` | violated (21181) | 2 s |
| `ShardingConflictHeartbeat.cfg` | `AtMostOneShardOwner` | violated (21181) | 2 s |
| `ShardingConflictFixed.cfg` | the 3 invariants | no error (`FixLoop`) | 2 s |
| `ShardingConflictHeartbeatFixed.cfg` | the 3 invariants | no error (`FixLoop`, `FixFence`) | 6 s |

The times are for 4 CPUs.
