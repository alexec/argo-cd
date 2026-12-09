# A new automated operation runs through a deny window when the previous operation was manual

**Severity: High.** A deny window does not stop an automated operation on an Application whose last operation was a manual sync. The Application applies its resources in the window. This affects RollingSync (the ApplicationSet controller) and auto-sync.

## Summary

The application controller makes the state of a new operation. Then it calls `SyncAppState` with the Application that it read before. That Application still holds the previous operation in `status.operationState`. `syncWindowPreventsSync` reads the initiator (`automated`) and the start time from that old state, not from the new operation. If the previous operation was manual, the check treats the new automated operation as manual. A deny window with `manualSync: true` then allows it. The sync applies in the first pass. Later passes read a fresh Application, so they use the right initiator and block the operation. So the bug shows only in the first pass of an operation, and only when the previous operation was manual. The same error uses the start time of the previous operation for `syncOverrun`.

## Location

Commit `1b39fe956` of `argoproj/argo-cd` `master`.

- `controller/appcontroller.go:1734-1739` (`processRequestedAppOperation`): makes the new `state` with `NewOperationState(*app.Operation)` and writes it. The local `app` is not changed.
- `controller/appcontroller.go:1749`: calls `SyncAppState(ctx, app, project, state)` with the old `app`.
- `controller/sync.go:186` (`SyncAppState`): calls `syncWindowPreventsSync(app, project)`. It does not pass `state`.
- `controller/sync.go:728-743` (`syncWindowPreventsSync`): `:733` reads `isManual` from `app.Status.OperationState` (the previous operation). `:736` reads the start time from it. `:739` calls `CanSync(isManual, operationStartTime)`.
- `pkg/apis/application/v1alpha1/types.go:3650-3660` (`canSyncFrom`): an active deny window allows a manual operation if `manualSync` is true.
- `applicationset/progressivesync/progressive_sync.go:1213-1222` (`syncApplication`): RollingSync sets `Automated: true`.

## Property

`NoOpInDeny`: no operation applies resources while a deny window forbids it for the initiator of that operation.

## How found

TLA+ model `docs/bugs/models/tla/rollingsync/RollingSync.tla` (round 2: sync windows, `StartOp`, `ApplyOp`, `AutoSyncReq`). Configs: `WindowPrevManual.cfg` (RollingSync) and `WindowAutoSync.cfg` (auto-sync). The model has one flag, `FixOpInit`, for the fix.

## Counterexample

`WindowPrevManual.cfg` (a deny window is active, `manualSync: true`, the previous operation was manual). TLC finds the violation in 11 states:

| State | Model action | Result | Go code |
|---|---|---|---|
| 1 | Init | Healthy for revision 1, deny window active, previous operation manual (`opAuto = FALSE`) | |
| 2-3 | `HeadMoves`, `Refresh` | revision 2, app OutOfSync | a commit; `controller/state.go` compare |
| 4-9 | `RecA`, `Refresh`, `RecB` | status Waiting, then Pending | `progressive_sync.go:1020`, `:1196` |
| 10 | `RecB` | `Application.operation` for revision 2, `automated: true` | `progressive_sync.go:1200`, `:1217` |
| 11 | `StartOp` | the operation applies (`applied = TRUE`, `badApply = TRUE`) | `appcontroller.go:1749`, `sync.go:186`, `:733` |

`WindowAutoSync.cfg` finds it in 6 states: auto-sync sets the operation when no window is active, a deny window starts (time passes), and the first pass of the operation applies. `WindowPrevManualFixed.cfg` and `WindowAutoSyncFixed.cfg` (`FixOpInit = TRUE`) find no error.

## Go test

`controller/fv_30914_sync_window_initiator_test.go`, test `TestFV30914NewOperationUsesInitiatorOfPreviousOperation`. It runs `processRequestedAppOperation` with a project that has an always-active deny window (`manualSync: true`, `syncOverrun: true`). The Application has `operation` from `applicationset-controller` (`automated: true`). Two sub-tests differ in one field: the initiator of the previous operation. It fails at commit `1b39fe956`:

```text
fv_30914_sync_window_initiator_test.go:86: phase=Succeeded message="successfully synced (no more tasks)"
    Messages:   	BUG: the new automated operation applied in a deny window (the previous manual operation set the initiator)
--- FAIL: TestFV30914NewOperationUsesInitiatorOfPreviousOperation (0.75s)
    --- FAIL: TestFV30914NewOperationUsesInitiatorOfPreviousOperation/previous_operation_manual (0.45s)
    --- PASS: TestFV30914NewOperationUsesInitiatorOfPreviousOperation/previous_operation_automated_(control) (0.30s)
```

The control (previous operation automated) gives `phase=Running message="Sync operation blocked by sync window"`. This is what the reporter saw for the other Applications.

## Impact

The reporter had about 45 operations in one hour. Only the Applications with a manual previous operation ran in the deny window. The state is a normal one: a person syncs by hand, and later RollingSync or auto-sync starts an operation. A deny window is a change control. This bug lets a rollout go through it. There is no workaround except `manualSync: false`, which stops manual syncs in the window too. If the first pass does not finish, the next pass blocks the operation and it stays `Running` (see #29307).

## Proposed fix

Pass the new operation state to `syncWindowPreventsSync`, and read the initiator and the start time from it. For a resumed operation, `state` is a copy of `app.Status.OperationState`, so the later passes do not change.

```diff
diff --git a/controller/sync.go b/controller/sync.go
index 6acc01c9a..21888a091 100644
--- a/controller/sync.go
+++ b/controller/sync.go
@@ -183,7 +183,7 @@ func (m *appStateManager) SyncAppState(ctx context.Context, app *v1alpha1.Applic
 	// A terminate request must not be blocked by a sync window. Otherwise an operation that is
 	// no longer allowed to sync by its window can never be terminated and stays in the
 	// terminating phase forever.
-	if isBlocked, err := syncWindowPreventsSync(app, project); isBlocked && state.Phase != common.OperationTerminating {
+	if isBlocked, err := syncWindowPreventsSync(app, project, state); isBlocked && state.Phase != common.OperationTerminating {
 		// If the operation is currently running, simply let the user know the sync is blocked by a current sync window
 		if state.Phase == common.OperationRunning {
 			state.Message = "Sync operation blocked by sync window"
@@ -725,14 +725,17 @@ func delayBetweenSyncWaves(_ common.SyncPhase, _ int, finalWave bool) error {
 	return nil
 }
 
-func syncWindowPreventsSync(app *v1alpha1.Application, proj *v1alpha1.AppProject) (bool, error) {
+// syncWindowPreventsSync reports whether a sync window forbids the operation in state. It reads the initiator
+// and the start time from state, the operation that is being processed. The app can still hold the previous
+// operation in app.Status.OperationState when the first reconcile of a new operation runs.
+func syncWindowPreventsSync(app *v1alpha1.Application, proj *v1alpha1.AppProject, state *v1alpha1.OperationState) (bool, error) {
 	window := proj.Spec.SyncWindows.Matches(app)
 	isManual := false
 	var operationStartTime *time.Time
-	if app.Status.OperationState != nil {
-		isManual = !app.Status.OperationState.Operation.InitiatedBy.Automated
-		if !app.Status.OperationState.StartedAt.IsZero() {
-			t := app.Status.OperationState.StartedAt.Time
+	if state != nil {
+		isManual = !state.Operation.InitiatedBy.Automated
+		if !state.StartedAt.IsZero() {
+			t := state.StartedAt.Time
 			operationStartTime = &t
 		}
 	}
```

With the fix, the Go test passes (both sub-tests), and the fixed configs find no error. The tests `TestSyncWindowDeniesSync`, `TestProcessRequestedAppOperation*` and the other window and overrun tests of `./controller/` pass.

## Related issues

- #30914: this issue. The reporter found the cause and attached a patch with the same idea.
- #29307: RollingSync starts operations in a deny window. This bug is the reason why one of them can run.
- PR #25510: the reporter thinks that it introduced the use of the start time of the operation for `syncOverrun`. That start time has the same error.
