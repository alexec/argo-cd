# An application shows Syncing after a successful sync

**Severity: High.** Some apps show Syncing in the UI for ever, with Synced and Healthy status. Only a delete and re-create of the app removes it.

## Summary

The reporter shows `status.operationState.phase: Running` with a `finishedAt` time and no `app.operation`. The UI shows Syncing, because the phase is not completed. This is the state that #17155 describes. The controller sets the phase to completed and removes `operation` in one patch. A later write of the phase `Running` brings the app back to this state. See `docs/bugs/causes/17155-terminate-fails-no-operation-in-progress.md` for the code, the model and the proposed fix.

## Location

Commit `9ed20acb8`. The same lines as in the result file of #17155: `controller/appcontroller.go:1737`, `:1827-1840`, `:1884-1893`.

## Property

`NoStuckSyncing` (see #17155).

## How found

`docs/bugs/models/tla/operation/OperationRefresh.tla`, config `StuckSyncing.cfg`. Go test: `TestFV17155WriteAfterCompletionLeavesStuckRunning` in `controller/fv_17155_stuck_syncing_after_completion_test.go`. It fails at commit `9ed20acb8`.

## Counterexample

The trace of `StuckSyncing.cfg` is in the result file of #17155.

## Go test

The test of #17155 shows the end state of this issue (`Running`, no `operation`):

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
```

## Impact

A part of the report does not match the cause. The reporter's state has the message "successfully synced (all tasks run)" and a `finishedAt` time with the phase `Running`. A write by the code in this repository sets the phase `Running` with the state of the slow writer, which has its own message and no `finishedAt`. So the exact state in the report may come from an older version (the report is from v3.0.11) or from a different writer. Confidence: medium that this is the same cause as #17155. I did not reproduce the exact message and time. The reporter also says that the upgrade from 2.x started it. I did not check the 2.x to 3.x change.

## Proposed fix

The fix of #17155 (a test on `/operation` in each operation-state patch). It does not repair apps that are already in the state. For those apps, the controller can reset a state with phase `Running` and no `operation` (the idea of #26941).

## Related issues

- #17155 (34 👍): same state, same cause.
