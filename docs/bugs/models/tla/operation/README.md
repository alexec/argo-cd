# TLA+ model of the operation, terminate and refresh paths

`OperationRefresh.tla` models one Application in the application controller: the operation worker (one per controller replica that owns the app), the refresh worker with auto-sync, the refresh annotation, and the Terminate API of the server. The comments in the file give the Go file and line of each step. Code checked: `master` at commit `9ed20acb8`.

```sh
hack/tla/check.sh docs/bugs/models/tla/operation
```

| Config | Expected result | Result file |
|---|---|---|
| `StuckSyncing.cfg` | invariant `NoStuckSyncing` is violated (two controllers own the app) | [17155](../../../causes/17155-terminate-fails-no-operation-in-progress.md), [23765](../../../causes/23765-synced-app-shows-syncing.md) |
| `StuckSyncingFixed.cfg` | no error (a test on `/operation` in each state write) | same |
| `TerminateEarly.cfg` | invariant `TerminateAccepted` is violated | [17155](../../../causes/17155-terminate-fails-no-operation-in-progress.md) |
| `TerminateEarlyFixed.cfg` | no error | same |
| `UndoneTerminate.cfg` | invariant `NeverUndoTerminate` is violated (two controllers). Not covered by the fix. | same |
| `RunsTwice.cfg` | invariant `RunsOnce` is violated (two controllers) | same |
| `OneController.cfg` | no error: one controller keeps all the invariants | same |
| `AutoSyncSkipped.cfg` | invariant `NoStuckOutOfSync` is violated (`manifest-generate-paths`) | [27875](../../../causes/27875-autosync-skipped-when-commit-arrives-during-sync.md), [21902](../../../causes/21902-autosync-misses-commit-pushed-during-sync.md) |
| `AutoSyncSkippedFixed.cfg` | no error, and `CatchesUp` holds | same |
| `AutoSyncNoPaths.cfg` | no error (no annotation) | [21902](../../../causes/21902-autosync-misses-commit-pushed-during-sync.md) |
| `RefreshRequest.cfg` | no error: no lost refresh, and the refreshes stop | [17205](../../../causes/17205-endless-refresh-after-2-10-no-cause-found.md) |

Each config takes less than 5 seconds.

Limits: one app; no repo server, no revision cache, no work queue rate limit, no informer lag; a refresh of type "compare with recent" is not modeled; each new commit changes the app paths.
