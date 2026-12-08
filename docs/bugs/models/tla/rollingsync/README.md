# TLA+ model of ApplicationSet RollingSync

`RollingSync.tla` models progressive sync for one Application in one step with `maxUpdate: 100%`, at commit 59b359e41. It has the ApplicationSet reconcile (in two steps: `RecA` = `PerformProgressiveSyncs`, `RecB` = `SyncDesiredApplications` and `createOrUpdateInCluster`), the application controller (start, finish, refresh), Git HEAD moves and generator spec changes. See the comments in the file for the Go line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/rollingsync
```

| Config | Expected result | Result file |
|---|---|---|
| `SpecChangeStuck.cfg` | invariant `NoStuckHealthy` is violated | [30376](../../../causes/30376-rollingsync-spec-only-change-marked-healthy-without-sync.md) |
| `SyncAfterPending.cfg` | invariant `NoSyncUnlessPending` is violated | [21502](../../../causes/21502-rollingsync-second-sync-from-stale-status-snapshot.md) |
| `HeadMoveOnly.cfg` | no error. A Git revision change alone, with an atomic refresh, does not reach the stuck state. | none |
| `TornRefresh.cfg` | invariant `NoStuckHealthy` is violated, only if a refresh can write `status.sync.revision` before `status.sync.status` (issue #29840). This is not confirmed in the Go code. | none |

The model has no fixed configs yet: round 1 did not propose a fix for these bugs. Each config takes less than 3 seconds.
