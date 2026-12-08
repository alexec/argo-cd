# TLA+ model of ApplicationSet RollingSync

`RollingSync.tla` models progressive sync for one Application in one step with `maxUpdate: 100%`, at commit 59b359e41. It has the ApplicationSet reconcile (in two steps: `RecA` = `PerformProgressiveSyncs`, `RecB` = `SyncDesiredApplications` and `createOrUpdateInCluster`), the application controller (start, finish, refresh), Git HEAD moves and generator spec changes. See the comments in the file for the Go line of each step.

Run all configs (needs Docker and `~/.cache/tla-tools/tla2tools.jar`):

```sh
./run-rollingsync.sh        # or: ./run-rollingsync.sh SpecChangeStuck
```

| Config | Expected result | Bug file |
|---|---|---|
| `SpecChangeStuck.cfg` | `Invariant NoStuckHealthy is violated` | `../../rollingsync-spec-only-change-marked-healthy-without-sync.md` |
| `SyncAfterPending.cfg` | `Invariant NoSyncUnlessPending is violated` | `../../rollingsync-second-sync-from-stale-status-snapshot.md` |
| `HeadMoveOnly.cfg` | No error. A Git revision change alone, with an atomic refresh, does not reach the stuck state. | none |
| `TornRefresh.cfg` | `Invariant NoStuckHealthy is violated`, only if a refresh can write `status.sync.revision` before `status.sync.status` (issue #29840). Not confirmed in the Go code. | none |
