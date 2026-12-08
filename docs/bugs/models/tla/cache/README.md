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
| `AppStateCache.tla` | `LoseKey.cfg`, `FlushInCheckWindow.cfg` | `RetryFindsKey` | violated ([9622](../../../causes/9622-app-state-cache-key-is-missing.md)) |
| | `LoseKeyFixed.cfg`, `FlushInCheckWindowFixed.cfg` | `RetryFindsKey` | no error |
| `RepoErrorGrace.tla` | `GraceSharedKey.cfg` | `UnknownNeedsOwnLongFailure` | violated ([7556](../../../causes/7556-apps-turn-unknown-on-repo-timeout.md)) |
| | `GraceSharedKeyFixed.cfg` | the same | no error |

Each config takes less than 10 seconds.
