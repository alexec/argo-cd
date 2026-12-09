# RollingSync writes an operation for an Application that a deny window forbids

**Severity: Medium.** In a project with a deny window, RollingSync still sets `Application.operation`. The application controller parks the operation. The Application keeps its `maxUpdate` slot, the step cannot go on, and a manual sync fails with "another operation is already in progress". The ApplicationSet status says nothing about the window.

## Summary

`SyncDesiredApplications` sets `Application.operation` for each Application that is `Pending`. It never reads `AppProject.spec.syncWindows`. The application controller checks the windows later, in `SyncAppState`. It does not apply the resources, but it keeps the operation in the phase `Running` with the message "Sync operation blocked by sync window". The ApplicationSet status stays `Pending` or goes to `Progressing`, with a message that does not name the window. When the window never opens for automated syncs (the deny window of #30914 is `* * * * *`), the Application waits for ever. This result confirms the report. In-flight operations that started in an allow window are out of scope, as in the report.

## Location

Commit `1b39fe956` of `argoproj/argo-cd` `master`.

- `applicationset/controllers/applicationset_controller.go:348` (`Reconcile`): calls `SyncDesiredApplications`. No project is read.
- `applicationset/progressivesync/progressive_sync.go:1196-1200` (`SyncDesiredApplications`): sets the operation if `appsToSync` holds the Application and its status is `Pending`. There is no window check. The package does not import a window function.
- `applicationset/progressivesync/progressive_sync.go:1213-1222` (`syncApplication`): the operation has `Automated: true`.
- `applicationset/progressivesync/progressive_sync.go:1020` (`UpdateApplicationSetApplicationStatusProgress`): `Waiting` becomes `Pending` and uses a `maxUpdate` slot.
- `controller/sync.go:186` (`SyncAppState`): the only place where the window blocks the operation: it returns with `state.Message = "Sync operation blocked by sync window"`. The phase stays `Running`.
- `controller/appcontroller.go:2358`: auto-sync does check `CanSync(false, nil)` before it sets an operation. RollingSync has no such check.

## Property

`NoRequestInDeny`: RollingSync does not write an operation in a deny window. `NoSilentWait`: an operation that waits for a window is not silent: the ApplicationSet status says that it waits for the window.

## How found

TLA+ model `docs/bugs/models/tla/rollingsync/RollingSync.tla` (round 2). Configs: `WindowRollingRequest.cfg` (`NoRequestInDeny`), `WindowSilentWait.cfg` (`NoSilentWait`). The fixed config `WindowRollingFixed.cfg` (`FixRolling = TRUE`) checks the three window properties together.

## Counterexample

`WindowRollingRequest.cfg` (a deny window is active from the first state). TLC finds the violation in 10 states:

| State | Model action | Result | Go code |
|---|---|---|---|
| 1 | Init | Healthy for revision 1, deny window active | |
| 2-3 | `HeadMoves`, `Refresh` | revision 2, OutOfSync | a commit and a compare |
| 4-9 | `RecA`, `RecB`, `Refresh` | Waiting, then Pending | `progressive_sync.go:1020` |
| 10 | `RecB` | `Application.operation` is set in the deny window (`badReq`) | `progressive_sync.go:1196-1200`, `applicationset_controller.go:348` |

`WindowSilentWait.cfg` goes on: `StartOp` parks the operation (`opPhase = running`, `applied = FALSE`) while the status is `Pending` and the message does not name the window.

## Go test

`applicationset/controllers/fv_29307_deny_window_test.go`, test `TestFV29307RollingSyncWritesOperationInDenyWindow`. It runs `Reconcile` twice with an always-active deny window (`0 0 * * *`, 24 h, all Applications). The Application is OutOfSync, and the ApplicationSet status is `Pending` with a `reconciledAt` after the transition. The control case has no window. It fails at commit `1b39fe956`:

```text
fv_29307_deny_window_test.go:138: ApplicationSet status: Pending (Application moved to Pending status, watching for the Application resource to start Progressing)
fv_29307_deny_window_test.go:139: Application.operation set: true
    Messages:   	BUG: RollingSync wrote an operation while a deny window is active
--- FAIL: TestFV29307RollingSyncWritesOperationInDenyWindow (0.58s)
    --- FAIL: TestFV29307RollingSyncWritesOperationInDenyWindow/deny_window_(bug) (0.36s)
    --- PASS: TestFV29307RollingSyncWritesOperationInDenyWindow/no_window_(control) (0.22s)
```

## Impact

Each RollingSync rollout in a project with a deny window, or with an inactive allow window, can start operations that the controller then parks. The `maxUpdate` slots are full, so later Applications and later steps wait. A user who wants to sync by hand gets "another operation is already in progress" (#26215). With #30914, an operation can also run in the window. The workaround is to terminate the operation by hand, or to disable RollingSync during the window.

## Proposed fix

In `PerformProgressiveSyncs`, after the status update, remove from `appsToSync` each Application that its project windows forbid for an automated sync (`CanSync(false, nil)`, the rule of the application controller). `SyncDesiredApplications` then writes no operation for it. The status stays `Pending`, with a message that names the window. When the window allows the sync, the next reconcile writes the operation. The fix needs no new parameter: `PerformProgressiveSyncs` already has the context and the list of Applications, and the Manager has a client.

```diff
diff --git a/applicationset/progressivesync/progressive_sync.go b/applicationset/progressivesync/progressive_sync.go
index 7141fce0a..843090d54 100644
--- a/applicationset/progressivesync/progressive_sync.go
+++ b/applicationset/progressivesync/progressive_sync.go
@@ -159,6 +159,17 @@ func (m *Manager) PerformProgressiveSyncs(ctx context.Context, logCtx *log.Entry
 		return nil, fmt.Errorf("failed to update applicationset application status progress: %w", err)
 	}
 
+	// Do not start an operation for an Application that a sync window forbids. The application controller
+	// would park the operation, and the Application would keep its maxUpdate slot with no message.
+	if held := m.heldBySyncWindows(ctx, logCtx, applications, appsToSync); len(held) > 0 {
+		for name := range held {
+			appsToSync[name] = false
+		}
+		if err := m.markHeldBySyncWindows(ctx, logCtx, &appset, held); err != nil {
+			return nil, fmt.Errorf("failed to update applicationset application status for sync windows: %w", err)
+		}
+	}
+
 	progressingCondition := m.getProgressingCondition(&appset)
 	invalidConfigCondition := m.getInvalidRolloutConfig(&appset)
 	conditions := []*argov1alpha1.ApplicationSetCondition{invalidConfigCondition, progressingCondition}
@@ -167,6 +178,59 @@ func (m *Manager) PerformProgressiveSyncs(ctx context.Context, logCtx *log.Entry
 	return appsToSync, nil
 }
 
+const heldBySyncWindowMsg = "Application is waiting for a sync window that allows an automated sync"
+
+// heldBySyncWindows returns the Applications in appsToSync that a sync window of their project forbids
+// for an automated sync. It uses the same rule as the application controller (CanSync with isManual false).
+// An error in the windows or a missing project holds the Application, as the application controller does.
+func (m *Manager) heldBySyncWindows(ctx context.Context, logCtx *log.Entry, applications []argov1alpha1.Application, appsToSync map[string]bool) map[string]bool {
+	held := map[string]bool{}
+	var projects *argov1alpha1.AppProjectList
+	for i := range applications {
+		app := &applications[i]
+		if !appsToSync[app.Name] {
+			continue
+		}
+		if projects == nil {
+			projects = &argov1alpha1.AppProjectList{}
+			if err := m.Client.List(ctx, projects); err != nil {
+				logCtx.WithError(err).Warn("could not list projects to check sync windows")
+				return held
+			}
+		}
+		for j := range projects.Items {
+			if projects.Items[j].Name != app.Spec.Project {
+				continue
+			}
+			canSync, err := projects.Items[j].Spec.SyncWindows.Matches(app).CanSync(false, nil)
+			if err != nil || !canSync {
+				logCtx.WithField("app.name", app.Name).Info("sync window forbids an automated sync, not starting an operation")
+				held[app.Name] = true
+			}
+			break
+		}
+	}
+	return held
+}
+
+// markHeldBySyncWindows sets a message on the Pending status of the held Applications, and removes it
+// from the Applications that the window no longer holds.
+func (m *Manager) markHeldBySyncWindows(ctx context.Context, logCtx *log.Entry, appset *argov1alpha1.ApplicationSet, held map[string]bool) error {
+	statuses := make([]argov1alpha1.ApplicationSetApplicationStatus, len(appset.Status.ApplicationStatus))
+	changed := false
+	for i, st := range appset.Status.ApplicationStatus {
+		if st.Status == argov1alpha1.ProgressiveSyncPending && held[st.Application] && st.Message != heldBySyncWindowMsg {
+			st.Message = heldBySyncWindowMsg
+			changed = true
+		}
+		statuses[i] = st
+	}
+	if !changed {
+		return nil
+	}
+	return m.dependencies.SetAppSetApplicationStatus(ctx, logCtx, appset, statuses)
+}
+
 func (m *Manager) PerformReverseDeletion(ctx context.Context, logCtx *log.Entry, appset argov1alpha1.ApplicationSet, currentApps []argov1alpha1.Application) (time.Duration, error) {
 	requeueTime := 10 * time.Second
 	stepLength := len(appset.Spec.Strategy.RollingSync.Steps)
```

With the fix, the Go test passes (both cases), `./applicationset/progressivesync/` and `./applicationset/controllers/` unit tests pass, and `WindowRollingFixed.cfg` finds no error.

Limits: the ApplicationSet controller must reconcile when the window opens. It reconciles when an Application changes and on its own requeue interval, so the delay can be as long as that interval. The model does not cover this delay. The fix lists projects with the cached client, and it does not use the namespace of the Application. The fix does not stop an operation that started in an allow window and that the window now blocks (out of scope, as in the report).

## Related issues

- #29307 (1 👍): this issue.
- #30914: a manual previous operation lets an automated operation run in the deny window. See its result file.
- #26215: the stuck operation after RollingSync queues it in a window.
- #11817 (closed): RollingSync applied through an active deny window (2.6 RC1).
- #22001: a comment says progressive syncs should respect sync windows.
