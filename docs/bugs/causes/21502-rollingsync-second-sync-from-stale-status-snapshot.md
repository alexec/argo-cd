# RollingSync requests a second sync from a stale copy of the ApplicationSet status

**Severity: Medium.** Each RollingSync rollout can sync an application two times. Usually the second sync does nothing, but hooks (for example PreSync jobs) run again.

## Summary

`Reconcile` reads the ApplicationSet once. It gives a copy (by value) to `PerformProgressiveSyncs`, which writes the new progressive sync status to that copy. Then `Reconcile` calls `SyncDesiredApplications` with its own, older copy. So `SyncDesiredApplications` decides with the status from the start of the reconcile, not with the status that this reconcile wrote.

Thus, in the reconcile that moves an Application from `Pending` to `Progressing`, `SyncDesiredApplications` still sees `Pending` and sets `Application.operation` again. If the first operation is complete, the application controller has cleared `Application.operation`. `createOrUpdateInCluster` then finds a difference and patches the new operation. The application controller runs a second sync of the same revision.

This is a cause of the double sync in issue #21502 that is different from the causes in its comments (one-second time stamps, and `reconciledAt` before the transition). It occurs also with exact time stamps and a recent `reconciledAt`.

## Location

Commit 59b359e41:

- `applicationset/controllers/applicationset_controller.go:138`: `Reconcile` reads `applicationSetInfo`.
- `applicationset/controllers/applicationset_controller.go:288`: `PerformProgressiveSyncs(ctx, logCtx, applicationSetInfo, ...)` gets a copy.
- `applicationset/progressivesync/progressive_sync.go:132` and `:157`: the status updates go to the copy (`&appset`). `setAppSetApplicationStatus` (`applicationset_controller.go:1257`, `DeepCopyInto(applicationSet)`) updates only that copy.
- `applicationset/controllers/applicationset_controller.go:348`: `SyncDesiredApplications(logCtx, &applicationSetInfo, ...)` gets the old copy.
- `applicationset/progressivesync/progressive_sync.go:1043-1058`: an Application with status `Pending` in that old copy gets an operation.
- `applicationset/controllers/applicationset_controller.go:783-785` and `applicationset/utils/createOrUpdate.go:145-155`: the operation is patched if the live Application has none.

## How found

Tool: TLA+ (TLC model checker). Model: `docs/bugs/models/tla/rollingsync/RollingSync.tla`. Config: `docs/bugs/models/tla/rollingsync/SyncAfterPending.cfg` (two Git revisions, one spec). The model splits a reconcile into `RecA` (`PerformProgressiveSyncs`) and `RecB` (`SyncDesiredApplications` and `createOrUpdateInCluster`). `RecB` uses `snap`, the status at the start of `RecA`, as the Go code does.

## Property violated

`NoSyncUnlessPending`: `SyncDesiredApplications` sets an operation only on an Application whose status is `Pending`. The code comment at `progressive_sync.go:1044` says: "only trigger a sync for Applications that are in Pending status".

## Counterexample

TLC finds the violation in 15 states. Time stamps are exact integers in the model.

| State | Model action | Changed variables | Go code |
|---|---|---|---|
| 1 | Init | rev 1 deployed, status `Healthy` | steady state |
| 2 | `HeadMoves` | `head = 2` | a Git commit |
| 3 | `Refresh` | `syncRev = 2`, `synced = FALSE` | the application controller compares rev 2 |
| 4 | `RecA` | `asStatus = Waiting/2` | `progressive_sync.go:474`, `:497-510` |
| 5 | `RecB` | none | `:1043`: the old copy is `Healthy`, so no operation |
| 6 | `Refresh` | `reconciledAt = 5` | refresh after the refresh annotation (`:795`) |
| 7 | `RecA` | `asStatus = Pending/2` (time 7) | `:788` all reconciled, `:880-883` `Waiting` to `Pending` |
| 8 | `RecB` | none | `:1043`: the old copy is `Waiting`, so no operation |
| 9 | `Refresh` | `reconciledAt = 8` | a periodic refresh |
| 10 | `RecA` | none | status stays `Pending`: no operation yet (`:533`) |
| 11 | `RecB` | `appOp = 2` | `:1043-1058`: old copy is `Pending`, operation pinned to rev 2. `applicationset_controller.go:784` patches it. |
| 12 | `StartOp` | `opPhase = running`, `opStarted = 11` | the application controller starts the sync |
| 13 | `RecA` | `asStatus = Progressing` (time 12) | `:531` `reconciledAt` 8 > 7, `:533` `startedAt` 11 > 7, `:536` `Progressing` |
| 14 | `FinishOp` | `appOp = 0`, `opPhase = done`, `deployed = <<2, 1>>` | the sync completes and the controller clears `Application.operation` |
| 15 | `RecB` | `appOp = 2`, `badWrite = TRUE` | `applicationset_controller.go:348` passes the copy from state 13's start, which is `Pending`. `:1043-1058` sets the operation. `createOrUpdate.go:145` finds that the live Application has no operation, so `:153` patches it. The stored status is `Progressing`. |

The application controller then runs a second sync. The operation can also complete before state 13. The result is the same.

## Confirmation

Code reasoning: the steps above. `applicationSetInfo` is a value of type `argov1alpha1.ApplicationSet`. `PerformProgressiveSyncs` takes `appset argov1alpha1.ApplicationSet` (`progressive_sync.go:117`), so its writes to `appset.Status` do not change `applicationSetInfo`.

Go test `TestFV21502StaleSnapshotRequestsSecondSync` in `applicationset/controllers/fv_21502_stale_snapshot_test.go`. It runs `Reconcile` once to create the Application. Then it sets the ApplicationSet status to `Pending` at t0, and the Application to Synced and Healthy with a Succeeded operation that started at t0+10s, `reconciledAt` t0+20s, and no `operation`. Then it runs `Reconcile` again. It fails if the status is `Progressing` and the Application has an operation.

Run `go test -tags fv ./applicationset/controllers/ -run TestFV21502StaleSnapshotRequestsSecondSync -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFV21502StaleSnapshotRequestsSecondSync
    fv_21502_stale_snapshot_test.go:134: ApplicationSet status after reconcile 2: Progressing (Application resource completed a sync successfully, updating status from Pending to Progressing)
    fv_21502_stale_snapshot_test.go:135: Application.operation after reconcile 2: true
    fv_21502_stale_snapshot_test.go:137: operation: initiatedBy=applicationset-controller revision="abc"
    fv_21502_stale_snapshot_test.go:140:
        	Error Trace:	applicationset/controllers/fv_21502_stale_snapshot_test.go:140
        	Error:      	Expected nil, but got: &v1alpha1.Operation{Sync:(*v1alpha1.SyncOperation)(0xa2194d2d3f0), InitiatedBy:v1alpha1.OperationInitiator{Username:"applicationset-controller", Automated:true}, Info:[]*v1alpha1.Info{(*v1alpha1.Info)(0xa2194d0a180)}, Retry:v1alpha1.RetryStrategy{Limit:5, Backoff:(*v1alpha1.Backoff)(nil), Refresh:false}}
        	Test:       	TestFV21502StaleSnapshotRequestsSecondSync
        	Messages:   	BUG: a second sync was requested for an Application whose status is now Progressing
--- FAIL: TestFV21502StaleSnapshotRequestsSecondSync (0.44s)
```


## Impact

Each RollingSync step can sync an Application two times. The second sync runs all hooks again: PreSync jobs such as database migrations, and PostSync smoke tests. Resources with `Replace=true` or `Force=true` are replaced again. The issue #21502 comments report this. The second sync also hides the Pending-to-Progressing transition time, so the logs and metrics count one more triggered sync (`RecordProgressiveSyncTriggered`, `progressive_sync.go:1059`).

## Related issues

- #21502: "Application sync triggered automatically immediately after being synced". Its comments name other causes of the same symptom. The fix in PR #30749 (open, not merged at 59b359e41) removes Applications whose sync started from `appsToSync`, which also stops this path.

## How to reproduce

1. Run the model: `hack/tla/check.sh docs/bugs/models/tla/rollingsync/SyncAfterPending.cfg`. Expect `Invariant NoSyncUnlessPending is violated`.
2. Run the Go test above: `go test -tags fv ./applicationset/controllers/ -run TestFV21502StaleSnapshotRequestsSecondSync -v`.
3. In a cluster: RollingSync with one step and a fast sync (a ConfigMap). Push a commit. The Application history shows two syncs of the same revision by `applicationset-controller`.
