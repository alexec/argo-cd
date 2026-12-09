# Terminate says "No operation is in progress" while the UI shows Syncing

**Severity: High.** A user cannot stop a sync that the UI shows as running. The app shows Syncing for ever. A restart of the controller does not help.

## Summary

The controller finishes an operation with one patch. The patch sets the phase to `Succeeded` and sets `/operation` to null. Other state writes of the controller have no test on `/operation`. If a second writer finishes the operation first, the slow writer can write the phase `Running` after that. The stored app then has no `operation` and the phase `Running`. The UI shows Syncing, because the phase is not completed. The Terminate API checks `a.Operation == nil` and answers "No operation is in progress". No code removes this state. The controller only handles apps with `app.Operation != nil`. The second writer needs a second controller that owns the app (no sharding, or a shard that two controllers own). A comment on #17155 reports that the problem went away after the sharding was set right.

There is a second, shorter cause. After a sync is requested, `app.operation` is set and `status.operationState` is nil until the controller starts the operation. The UI shows Syncing. Terminate in this window gives the same error, because the server checks `a.Status.OperationState == nil`.

## Location

Commit `9ed20acb8` of `argoproj/argo-cd` `master`.

- `controller/appcontroller.go:1827-1840` (`operationStatePatch`): the patch has no test on `/operation`. For a completed phase it also has no phase test, and it sets `/operation` to null.
- `controller/appcontroller.go:1732-1737` (`processRequestedAppOperation`): the write of a new operation has an empty expected phase, so the patch has no test at all.
- `controller/appcontroller.go:1790`: the write of a Running state tests the phase `Running`.
- `controller/appcontroller.go:1884-1893` (`setOperationStateIfPhase`) and `:1817-1825` (`keepTerminating`): if the phase test fails, the code reads the app and uses the fresh phase as the new expected phase. This is right for `Terminating`. For `Succeeded` the retry passes and writes `Running` over the finished operation.
- `server/application/application.go:2616-2619` (`TerminateOperation`): `a.Operation == nil || a.Status.OperationState == nil` gives the error. This covers the stuck state and the short window before the controller starts the operation.

## Property

`NoStuckSyncing`: the app never shows Syncing after the operation ends (`operation` is nil implies the phase is not `Running` or `Terminating`). `TerminateAccepted`: Terminate is not rejected while the UI shows an operation.

## How found

TLA+ model `docs/bugs/models/tla/operation/OperationRefresh.tla`, configs `StuckSyncing.cfg` (two controllers own the app), `TerminateEarly.cfg`, `UndoneTerminate.cfg`, `RunsTwice.cfg`. The config `OneController.cfg` (one controller) finds no error for the same properties.

## Counterexample

`StuckSyncing.cfg`, TLC finds the violation in 5 states:

| State | Model action | Result | Go code |
|---|---|---|---|
| 1 | Init | operation to revision 1, no operation state | `argo.SetAppOperation` (`util/argo/argo.go:1049`) |
| 2 | `Load(1)` | controller A reads the app | `appcontroller.go:1100-1115` |
| 3 | `Load(2)` | controller B reads the app | same |
| 4 | `FinalDone(1)` | phase `Succeeded`, `operation` nil | `appcontroller.go:1790-1815`, patch `:1827` |
| 5 | `FinalRun(2)` | phase `Running`, `operation` nil. Stuck. | `appcontroller.go:1737` or `:1884-1893` |

`TerminateEarly.cfg`: state 2 is `Terminate` while `operation` is set and the operation state is nil. The server rejects it (`application.go:2616`).

## Go test

`controller/fv_17155_stuck_syncing_after_completion_test.go`, test `TestFV17155WriteAfterCompletionLeavesStuckRunning` (two cases: the poll write and the initial write). `server/application/fv_17155_terminate_before_start_test.go`, test `TestFV17155TerminateBeforeControllerStartsOperation`. They fail at commit `9ed20acb8` (the base branch has the same code in these files):

```text
=== RUN   TestFV17155WriteAfterCompletionLeavesStuckRunning
=== RUN   TestFV17155WriteAfterCompletionLeavesStuckRunning/poll_write_of_a_running_operation
    Error:      	Should be false
    Messages:   	no operation, and phase Running: the app shows Syncing, and Terminate fails
=== RUN   TestFV17155WriteAfterCompletionLeavesStuckRunning/initial_write_of_a_new_operation
    Error:      	Should be false
    Messages:   	no operation, and phase Running: the app shows Syncing, and Terminate fails
--- FAIL: TestFV17155WriteAfterCompletionLeavesStuckRunning (1.86s)
FAIL	github.com/argoproj/argo-cd/v3/controller
=== RUN   TestFV17155TerminateBeforeControllerStartsOperation
    Error:      	Received unexpected error:
                	rpc error: code = InvalidArgument desc = Unable to terminate operation. No operation is in progress
--- FAIL: TestFV17155TerminateBeforeControllerStartsOperation (0.88s)
FAIL	github.com/argoproj/argo-cd/v3/server/application
```

The tests write the state of the slow writer into an app that the first writer has finished. They do not start two real controllers. So the Go tests confirm the write path. The model, a comment on #17155, and the code give the reason for the second writer. I did not reproduce two controllers. Confidence: high for the write path and for the short Terminate window, medium for the two-controller cause as the only way to the stuck state in the field.

## Impact

The user sees Syncing and cannot terminate. A new sync can still start (a manual sync, or auto-sync when the app is OutOfSync), because `SetAppOperation` resets the state. For a Synced app with no new commit, the state stays until a new sync. The workaround is to start a sync, or to set the sharding right. The short Terminate window is a few seconds, or longer when the controller queue is long.

## Proposed fix

1. Every operation-state patch tests `/operation` against the operation that the worker read. If the test fails, the worker reads the app again. If the operation changed, it drops the write. The same applies to the write of a new operation.
2. When the operation state is nil, Terminate removes the operation. The controller did not start it. If the controller starts it first, the Update conflicts and the retry sees the state.

```diff
diff --git a/controller/appcontroller.go b/controller/appcontroller.go
index 8f3bc9c6a..7bb6e4a4c 100644
--- a/controller/appcontroller.go
+++ b/controller/appcontroller.go
@@ -1824,8 +1824,13 @@ func keepTerminating(freshApp *appv1.Application, state *appv1.OperationState) s
 	return freshApp.Status.OperationState.Phase
 }
 
-func operationStatePatch(state *appv1.OperationState, expectedPhase synccommon.OperationPhase) ([]byte, error) {
+func operationStatePatch(app *appv1.Application, state *appv1.OperationState, expectedPhase synccommon.OperationPhase) ([]byte, error) {
 	var patchOps []map[string]any
+	if app.Operation != nil {
+		// Write only while the stored operation is the one that this worker read. Another worker
+		// may have finished it and removed it, or replaced it with a new one.
+		patchOps = append(patchOps, map[string]any{"op": "test", "path": "/operation", "value": app.Operation})
+	}
 	if expectedPhase != "" {
 		patchOps = append(patchOps, map[string]any{"op": "test", "path": "/status/operationState/phase", "value": expectedPhase})
 	}
@@ -1857,7 +1862,7 @@ func (ctrl *ApplicationController) setOperationStateIfPhase(ctx context.Context,
 		logCtx.Infof("No operation updates necessary to '%s'. Skipping patch", app.QualifiedName())
 		return
 	}
-	patchJSON, err := operationStatePatch(state, expectedPhase)
+	patchJSON, err := operationStatePatch(app, state, expectedPhase)
 	if err != nil {
 		logCtx.WithError(err).Error("error marshaling json")
 		return
@@ -1878,10 +1883,18 @@ func (ctrl *ApplicationController) setOperationStateIfPhase(ctx context.Context,
 				nonRetryableError = err
 				return nil
 			}
-			if expectedPhase != "" && apierrors.IsInvalid(err) {
+			if apierrors.IsInvalid(err) {
 				if freshApp, getErr := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(app.Namespace).Get(ctx, app.Name, metav1.GetOptions{}); getErr == nil {
+					if app.Operation != nil && !reflect.DeepEqual(freshApp.Operation, app.Operation) {
+						// Another worker finished or replaced the operation. Do not write its state.
+						logCtx.Info("Skipping operation state update: the operation changed")
+						return nil
+					}
+					if expectedPhase == "" {
+						return fmt.Errorf("error patching application with operation state: %w", err)
+					}
 					expectedPhase = keepTerminating(freshApp, state)
-					if patchJSON, marshalErr = operationStatePatch(state, expectedPhase); marshalErr != nil {
+					if patchJSON, marshalErr = operationStatePatch(app, state, expectedPhase); marshalErr != nil {
 						return nil
 					}
 				}
```

```diff
diff --git a/server/application/application.go b/server/application/application.go
index bb0ad8cba..50e1570bf 100644
--- a/server/application/application.go
+++ b/server/application/application.go
@@ -2613,11 +2613,17 @@ func (s *Server) TerminateOperation(ctx context.Context, termOpReq *application.
 		}
 		firstAttempt = false
 
-		if a.Operation == nil || a.Status.OperationState == nil {
+		if a.Operation == nil {
 			// Returned unwrapped so that the gRPC status message is preserved as-is.
 			return status.Errorf(codes.InvalidArgument, "Unable to terminate operation. No operation is in progress")
 		}
-		a.Status.OperationState.Phase = common.OperationTerminating
+		if a.Status.OperationState == nil {
+			// The controller did not start the operation. Cancel it. If the controller starts it
+			// first, the Update fails with a conflict, and the retry sees the operation state.
+			a.Operation = nil
+		} else {
+			a.Status.OperationState.Phase = common.OperationTerminating
+		}
 		res, err := s.appclientset.ArgoprojV1alpha1().Applications(appNs).Update(ctx, a, metav1.UpdateOptions{})
 		if err != nil {
 			return fmt.Errorf("error updating application: %w", err)
```

With the fix, `TestFV17155WriteAfterCompletionLeavesStuckRunning` and `TestFV17155TerminateBeforeControllerStartsOperation` pass. `go test ./controller -run 'TestSetOperationState|TestProcessRequestedAppOperation|TestAutoSync'` and `go test ./server/application -run Terminate` pass. The fixed configs `StuckSyncingFixed.cfg` and `TerminateEarlyFixed.cfg` find no error.

The fix does not stop two controllers from running one operation (`RunsTwice.cfg` finds this). It also does not close one model trace: a new-operation write that overwrites `Terminating` (`UndoneTerminate.cfg`). That needs one owner for each app, see the sharding results.

## Related issues

- #23765 (17 👍): same stuck state, see its result file.
- #26941 (open pull request): "clean up stale operationState when operation field is nil". It repairs the stuck state. This fix stops it.
- #30293 (merged): `keepTerminating`. It protects `Terminating`, not a finished phase.
- `docs/bugs/causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md` (round 1, on the base branch): a way to get two controllers for one app.
