# RollingSync records Healthy for a revision and never syncs it when the Application is later OutOfSync

**Severity: High.** An Application can stay OutOfSync for ever at a new Git revision while the ApplicationSet records it as Healthy. No sync starts, no error shows, and later steps go on without it. **Cause found in part:** the end state (no way out) is confirmed. How the Application first shows Synced for the new revision is not found.

## Summary

`UpdateApplicationSetApplicationStatus` has a shortcut. When a revision change gives a `Waiting` status, and the Application shows `Synced` and `Healthy`, the status becomes `Healthy` at once, with the message "Application resource has synced, updating status to Healthy". No sync runs. The reporter has this message on an Application that is OutOfSync at the same revision. After that, the code has no transition out of `Healthy`: the revision is the same, the spec is the same, and the code for an unchanged revision handles only `Pending` and `Progressing`. Only `Waiting` becomes `Pending`, and only `Pending` gets an operation. So the Application is not synced again. The code cannot say why the Application showed `Synced` for the new revision. The model does not find a way to that view with the code that I could read (see "What is not found").

## Location

Commit `1b39fe956` of `argoproj/argo-cd` `master`.

- `applicationset/progressivesync/progressive_sync.go:569` (`UpdateApplicationSetApplicationStatus`): `revisionsChanged` compares the recorded revisions with `app.Status.GetRevisions()`.
- `applicationset/progressivesync/progressive_sync.go:620-626`: the shortcut. `Waiting` and `Synced` and `Healthy` give `Healthy`, with no sync and no check that the Application was refreshed after the change.
- `applicationset/progressivesync/progressive_sync.go:672-715` (the `else` branch for an unchanged revision): only `Pending` (`:674`) and `Progressing` (`:702`) have transitions. `Healthy` has none.
- `applicationset/progressivesync/progressive_sync.go:1020` (`UpdateApplicationSetApplicationStatusProgress`): only `Waiting` becomes `Pending`.
- `applicationset/progressivesync/progressive_sync.go:1196` (`SyncDesiredApplications`): only `Pending` gets an operation.
- `applicationset/controllers/applicationset_controller.go:1350` (the Application event filter): an OutOfSync event does reconcile the ApplicationSet. So the reconcile runs, and finds nothing to do.

## Property

`NoStuckHealthy`: no state where the ApplicationSet records `Healthy` for the current revision, the Application controller has compared it and shows OutOfSync, and no operation is requested or running.

## How found

Round 1 model `docs/bugs/models/tla/rollingsync/RollingSync.tla`. Round 2 adds the behaviour of the "Operation, terminate and refresh" group (branch `fv/operation-refresh`, result #27875): the refresh worker reads, and writes later, with a merge patch of the fields that changed (`persistAppStatus`, `appcontroller.go:2930`); an operation that a worker finishes clears `Application.operation` with no test (`opLost`); an operation that is resumed uses its own revision. These were already in the round 1 model (`StartOp`, `FinishOp` clear `appOp`; `RecB` uses a stale status), except the split refresh (`Split = TRUE`, `SplitRefresh.cfg`).

| Config | Result |
|---|---|
| `HeadMoveOnly.cfg` | no error (3 revisions, atomic refresh) |
| `SplitRefresh.cfg` | no error (3 revisions, split refresh with merge patch: 52 076 distinct states) |
| `TornRefresh.cfg` | `NoStuckHealthy` is violated. It needs a refresh that writes `status.sync.revision` before `status.sync.status`. The code does not do this. |
| `TornRefreshFixed.cfg` | no error (`FixRecover = TRUE`) |

## Counterexample

`TornRefresh.cfg` finds the stuck state in 6 states. It is the same as the end of the report:

| State | Model action | Result |
|---|---|---|
| 1 | Init | revision 1 deployed, Synced, recorded Healthy |
| 2 | `HeadMoves` | HEAD is revision 2 |
| 3 | `Refresh` (torn) | `status.sync.revision = 2`, the old verdict `Synced` stays |
| 4 | `RecA` | `revisionsChanged`: `Waiting`; `Synced` and `Healthy`: `Healthy` for revision 2 (`:620-626`) |
| 5-6 | `RecB`, `RefreshVerdict` | no operation (`:1196`); the verdict becomes `OutOfSync` |
| after 6 | any | `Healthy` has no transition: stuck |

## What is not found

The first step: the Application shows `revision = B` and `Synced`, while the cluster still has revision A. The code that I read writes both fields from one comparison (`controller/state.go:1125-1131`, `appcontroller.go:2382`). A `Synced` verdict needs live resources equal to the manifests of B. These ideas did not give the state:

- A refresh that reads and writes later (`SplitRefresh.cfg`): no error.
- A merge patch that skips a field with no change: the patch of a new comparison has the verdict and the revision. A patch of the revision alone needs `Synced` at B, which needs B live.
- A lost operation (`opLost`): the status stays `Pending` and `RecB` writes the operation again. It recovers.
- An operation with an old revision (a stale status copy, #21502): it must run after the sync of B. A reconcile cannot do this alone.
- The `manifest-generate-paths` annotation (the group of #27875): the repo server then returns the old manifests with the new revision. This can give `Synced` at B. The report does not show this annotation, and the commit changes a file in the path.

Confidence in the cause of the first step: low. Ask the reporter for `status.sync`, `status.operationState` and the controller log from the time of the change, and for the annotations of the Application. The end state is the same as the one that #30376 gets in a deterministic way (a spec change, see its result file), and a fix of the end state repairs both.

## Go test

`applicationset/progressivesync/fv_29840_healthy_not_reset_test.go`, test `TestFV29840HealthyIsNeverResetWhenSameRevisionGoesOutOfSync`. It starts from the state in the report: recorded `Healthy` with the shortcut message for revision `abc123`, the Application OutOfSync and Healthy at `abc123`, the last operation for another revision, `reconciledAt` after the transition. It runs four reconciles (status update, `getAppsToSync`, progress, `SyncDesiredApplications`). It does not show how the state starts. It shows that no reconcile leaves it. It fails at commit `1b39fe956`:

```text
fv_29840_healthy_not_reset_test.go:58: reconcile 1: status=Healthy message="Application resource has synced, updating status to Healthy" operation requested=false
fv_29840_healthy_not_reset_test.go:58: reconcile 2: status=Healthy ... operation requested=false
fv_29840_healthy_not_reset_test.go:58: reconcile 3: status=Healthy ... operation requested=false
fv_29840_healthy_not_reset_test.go:58: reconcile 4: status=Healthy ... operation requested=false
    Messages:   	BUG: the Application is OutOfSync at the revision that the ApplicationSet records as Healthy, and no sync is ever requested
--- FAIL: TestFV29840HealthyIsNeverResetWhenSameRevisionGoesOutOfSync (0.15s)
```

## Impact

The report says 1 👍 and an intermittent race. An Application that gets in this state is never synced by RollingSync. The ApplicationSet shows the rollout as complete, and later steps start. Only a manual sync or a new commit repairs it. The same end state comes from #30376.

## Proposed fix

Give `Healthy` a way out when the shortcut made it. If the recorded status is `Healthy` with the shortcut message (no sync ran), the revision is the same, the Application is `OutOfSync`, and the Application was refreshed after the transition, set `Waiting` again. The normal flow then runs: `Pending`, an operation, `Progressing`, `Healthy`. A `Healthy` from a real sync (message "became Healthy") is not changed, so drift after a sync does not start a new sync. The new message counts as a change in `GetLatestWaitingTransitionTimeOfAppset`, so the ApplicationSet waits for a refresh before it goes on.

```diff
diff --git a/applicationset/progressivesync/progressive_sync.go b/applicationset/progressivesync/progressive_sync.go
index 7141fce0a..333ebbca1 100644
--- a/applicationset/progressivesync/progressive_sync.go
+++ b/applicationset/progressivesync/progressive_sync.go
@@ -34,6 +34,10 @@ const (
 	revisionAndSpecChangedMsg = "Application has pending changes (revision and spec differ), setting status to Waiting"
 	revisionChangedMsg        = "Application has pending changes, setting status to Waiting"
 	specChangedMsg            = "Application has pending changes (spec differs), setting status to Waiting"
+	// healthyWithoutSyncMsg is the message of the shortcut that records Healthy for an Application that is
+	// already Synced and Healthy. No sync ran for it.
+	healthyWithoutSyncMsg     = "Application resource has synced, updating status to Healthy"
+	outOfSyncAfterShortcutMsg = "Application is OutOfSync after it was recorded Healthy without a sync, setting status to Waiting"
 )
 
 type deleteInOrder struct {
@@ -621,7 +625,7 @@ func (m *Manager) UpdateApplicationSetApplicationStatus(ctx context.Context, log
 				if app.Status.Health.Status == health.HealthStatusHealthy {
 					newAppStatus.LastTransitionTime = &now
 					newAppStatus.Status = argov1alpha1.ProgressiveSyncHealthy
-					newAppStatus.Message = "Application resource has synced, updating status to Healthy"
+					newAppStatus.Message = healthyWithoutSyncMsg
 					if wasCounted {
 						updateCountMap[step]--
 					}
@@ -670,6 +674,16 @@ func (m *Manager) UpdateApplicationSetApplicationStatus(ctx context.Context, log
 				updateCountMap[step]--
 			}
 		} else {
+			// The shortcut recorded Healthy, with no sync, from a Synced view of the Application. If the Application
+			// is OutOfSync at the same revision after a refresh, that view was wrong or has changed. Nothing else
+			// leaves Healthy, so go back to Waiting and let the step start a sync.
+			if currentAppStatus.Status == argov1alpha1.ProgressiveSyncHealthy && currentAppStatus.Message == healthyWithoutSyncMsg &&
+				appSyncStatus == argov1alpha1.SyncStatusCodeOutOfSync && currentAppStatus.LastTransitionTime != nil &&
+				app.Status.ReconciledAt != nil && app.Status.ReconciledAt.After(currentAppStatus.LastTransitionTime.Time) {
+				newAppStatus.LastTransitionTime = &now
+				newAppStatus.Status = argov1alpha1.ProgressiveSyncWaiting
+				newAppStatus.Message = outOfSyncAfterShortcutMsg
+			}
 			// The target revision is the same, so we need to evaluate the current revision progress
 			if currentAppStatus.Status == argov1alpha1.ProgressiveSyncPending {
 				// No need to evaluate status health further if the application did not change since our last transition
@@ -841,7 +855,7 @@ func GetLatestWaitingTransitionTimeOfAppset(appset *argov1alpha1.ApplicationSet)
 }
 
 func hasPendingChanges(appStatus argov1alpha1.ApplicationSetApplicationStatus) bool {
-	return appStatus.Message == revisionChangedMsg || appStatus.Message == revisionAndSpecChangedMsg || appStatus.Message == specChangedMsg
+	return appStatus.Message == revisionChangedMsg || appStatus.Message == revisionAndSpecChangedMsg || appStatus.Message == specChangedMsg || appStatus.Message == outOfSyncAfterShortcutMsg
 }
 
 // addRefreshAnnotationToApplications adds the refresh annotation to all Applications owned by the ApplicationSet
```

With the fix, the Go test passes (the sync is requested in the first reconcile), and the unit tests of `./applicationset/progressivesync/` and `./applicationset/controllers/` pass. The model option `FixRecover` gives `TornRefreshFixed.cfg` and `SpecChangeStuckFixed.cfg` with no error. Limit: the fixed configs check only that the state is not a dead end. The Go test shows the exit. The fix does not repair the 30376 test (`TestFV30376SpecOnlyChangeIsNeverSynced`), because that test has no `reconciledAt`. In a cluster the Application controller sets it.

## Related issues

- #29840 (1 👍): this issue.
- #30376: the same end state, reached with a generator change (see its result file).
- #19535, #29240, #29347: related RollingSync reports that the triage names. I did not read them.
