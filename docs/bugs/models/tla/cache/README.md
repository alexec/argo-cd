# TLA+ models of the cluster cache and the app-state cache

Commit `9ed20acb8` of `master`. See the comments in the files for the Go line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/cache
```

| Spec | Config | Check | Expected result |
|---|---|---|---|
| `ClusterCache.tla` | `StopResurrects.cfg` | `NoResurrection` | violated ([31587](../../../causes/31587-cluster-cache.md), bug 1) |
| | `InvalidateStale.cfg` | `Converged` | violated (bug 2) |
| | `BatchRelistStale.cfg` | `Converged` | violated (bug 3) |
| | `...Fixed.cfg` (3) and `AllFixed.cfg` | the same, and `NoRegression` | no error |
| `ClusterCacheKeys.tla` (2 keys, UIDs, owner references, the index) | `KeysIndexHolds.cfg`, `KeysIndexAllSteps.cfg` | `IndexInv`, `Converged`, `UidSafe`, `NoRegression` | no error |
| | `KeysStaleDelete.cfg`, `KeysStaleDeleteUid.cfg` | `Converged`, `UidSafe` | violated (a stale delete removes the new object) |
| | `KeysStaleDeleteFixed.cfg`, `KeysAllFixed.cfg` | all | no error |
| `HierarchyWalk.tla` (walk of all graphs of 3 keys) | `WalkMaster.cfg` | `VisitOnce`, `Sound`, `CrossChildrenFound`; ends on cycles | no error |
| | `WalkMissesNameChildren.cfg` | `Complete` | violated ([walk](../../../causes/31587-cross-namespace-walk-misses-name-based-children.md)) |
| | `WalkMissesNameChildrenFixed.cfg` | all | no error |
| `ClusterCacheLocks.tla` (locks, semaphore, channel) | `LocksNoBatch.cfg`, `LocksBatchNilChannelFixed.cfg`, `LocksHungListTimeout.cfg` | no deadlock | no error |
| | `LocksBatchNilChannel.cfg` | no deadlock | deadlock ([nil channel](../../../causes/31587-batch-invalidate-nil-channel.md)) |
| | `LocksHandlerReenters.cfg`, `LocksLiveLockHeldDuringCall.cfg` | no deadlock | deadlock: contract and lock-order rules that the code follows today |
| | `LocksHungList.cfg` | no deadlock | deadlock: a list that never answers (possible cause of #28928, not confirmed) |
| `ClusterCacheWatches.tla` (watch lifecycle, RBAC, namespaces) | `WatchesBaseline.cfg`, `...Fixed.cfg` (4), `Unauthorized401Strict.cfg` | `NoOrphanCache`, `Recovers` | no error |
| | `WatchSharedCtx.cfg` | `NoOrphanCache` | violated ([29732](../../../causes/29732-stop-watching-keeps-other-namespaces.md)) |
| | `WatchNotFoundStaysDown.cfg` | `Recovers` | violated ([9339](../../../causes/9339-watch-not-found-removes-kind-for-good.md)) |
| | `Unauthorized401Drops.cfg` | `Recovers` | violated ([401](../../../causes/31587-unauthorized-list-drops-kind-until-resync.md)) |
| | `SyncFailsClosed.cfg`, `PermGrantedLater.cfg` | `SyncUsable`, `Recovers` | violated, by design (see the second pass in [31587](../../../causes/31587-cluster-cache.md)) |
| `AppStateCache.tla` | `LoseKey.cfg`, `FlushInCheckWindow.cfg` | `RetryFindsKey` | violated ([9622](../../../causes/9622-app-state-cache-key-is-missing.md)) |
| | `LoseKeyFixed.cfg`, `FlushInCheckWindowFixed.cfg` | `RetryFindsKey` | no error |
| `RepoErrorGrace.tla` | `GraceSharedKey.cfg` | `UnknownNeedsOwnLongFailure` | violated ([7556](../../../causes/7556-apps-turn-unknown-on-repo-timeout.md)) |
| | `GraceSharedKeyFixed.cfg` | the same | no error |

Each config takes less than 10 seconds, except these (4 CPUs, 2 workers):

| Config | Time |
|---|---|
| `KeysIndexAllSteps.cfg`, `KeysAllFixed.cfg` | about 17 seconds (1.4 million states) |
| `WalkMaster.cfg`, `WalkMissesNameChildren.cfg`, `WalkMissesNameChildrenFixed.cfg` | 30 to 45 seconds (110,592 graphs) |

`HierarchyWalk.tla` and `ClusterCacheWatches.tla` say in their header how they differ from the Go code. The `Recovers` properties need the fairness of `Spec`: the steps of the code (sync, retry, watch event) happen when they are enabled; the full resync and the environment steps do not have to happen.
