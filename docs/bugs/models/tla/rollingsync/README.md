# TLA+ model of ApplicationSet RollingSync

`RollingSync.tla` models progressive sync for one Application in one step with `maxUpdate: 100%`. Round 1 (commit 59b359e41) has the ApplicationSet reconcile (in two steps: `RecA` = `PerformProgressiveSyncs`, `RecB` = `SyncDesiredApplications` and `createOrUpdateInCluster`), the application controller (start, finish, refresh), Git HEAD moves and generator spec changes. Round 2 (master 1b39fe956) adds sync windows (a deny window, `manualSync`, time that passes), the first reconcile of a new operation (`StartOp`, `ApplyOp`), a manual sync, auto-sync, and a refresh in two steps (read, then write: `Split`). See the comments in the file for the Go line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/rollingsync
```

| Config | Expected result | Result file |
|---|---|---|
| `SpecChangeStuck.cfg` | invariant `NoStuckHealthy` is violated | [30376](../../../causes/30376-rollingsync-spec-only-change-marked-healthy-without-sync.md) |
| `SpecChangeStuckFixed.cfg` | no error (`FixRecover`: Healthy from the shortcut goes back to Waiting) | [29840](../../../causes/29840-rollingsync-healthy-status-has-no-way-back.md) |
| `SyncAfterPending.cfg` | invariant `NoSyncUnlessPending` is violated | [21502](../../../causes/21502-rollingsync-second-sync-from-stale-status-snapshot.md) |
| `HeadMoveOnly.cfg` | no error. A Git revision change alone, with an atomic refresh, does not reach the stuck state. | [29840](../../../causes/29840-rollingsync-healthy-status-has-no-way-back.md) |
| `SplitRefresh.cfg` | no error. A refresh that reads, then writes with a merge patch, does not reach the stuck state either. | [29840](../../../causes/29840-rollingsync-healthy-status-has-no-way-back.md) |
| `TornRefresh.cfg` | invariant `NoStuckHealthy` is violated, only if a refresh can write `status.sync.revision` before `status.sync.status`. The code does not do this. | [29840](../../../causes/29840-rollingsync-healthy-status-has-no-way-back.md) |
| `TornRefreshFixed.cfg` | no error (`FixRecover`) | [29840](../../../causes/29840-rollingsync-healthy-status-has-no-way-back.md) |
| `WindowPrevManual.cfg` | invariant `NoOpInDeny` is violated (RollingSync operation, previous operation manual) | [30914](../../../causes/30914-automated-sync-runs-through-a-deny-window.md) |
| `WindowPrevManualFixed.cfg` | no error (`FixOpInit`) | [30914](../../../causes/30914-automated-sync-runs-through-a-deny-window.md) |
| `WindowAutoSync.cfg` | invariant `NoOpInDeny` is violated (auto-sync, the window starts after the check) | [30914](../../../causes/30914-automated-sync-runs-through-a-deny-window.md) |
| `WindowAutoSyncFixed.cfg` | no error (`FixOpInit`) | [30914](../../../causes/30914-automated-sync-runs-through-a-deny-window.md) |
| `WindowRollingRequest.cfg` | invariant `NoRequestInDeny` is violated | [29307](../../../causes/29307-rollingsync-writes-operation-in-deny-window.md) |
| `WindowSilentWait.cfg` | invariant `NoSilentWait` is violated | [29307](../../../causes/29307-rollingsync-writes-operation-in-deny-window.md) |
| `WindowRollingFixed.cfg` | no error: the 3 window properties hold (`FixRolling`, `FixOpInit`) | [29307](../../../causes/29307-rollingsync-writes-operation-in-deny-window.md) |

Limits: one Application, one step; a deny window only (no allow window, no `syncOverrun`, no time zone); the window is a boolean that time changes at most `NToggle` times; the repo server and the revision cache are not modeled; the second ApplicationSet reconcile is not time-bound. Each config takes less than 5 seconds.
