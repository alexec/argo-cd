# RollingSync marks a spec-only change Healthy and never syncs it

**Severity: High.** A usual operation (a generator change of the spec only) leaves applications OutOfSync for ever, and the ApplicationSet shows them as Healthy. No error shows.

## Summary

A generator change can change the generated Application spec but not the Git revision. An example is a new Helm parameter or a new path. If the live Application is Synced and Healthy, RollingSync records the change as `Healthy` in the same reconcile. It uses the sync verdict for the old spec. Then the controller writes the new spec, and the Application becomes `OutOfSync`. No transition of the state machine leaves this state. RollingSync disables automated sync, so nothing syncs the Application. The ApplicationSet reports `Healthy` and the rollout is complete, but the cluster still runs the old spec.

The same terminal state is the end of issue #29840. This bug is a deterministic path to it, without a torn read.

## Location

Commit 59b359e41:

- `applicationset/controllers/applicationset_controller.go:204`: Reconcile generates the desired Applications once.
- `applicationset/controllers/applicationset_controller.go:288`: `PerformProgressiveSyncs` runs before the spec is written.
- `applicationset/progressivesync/progressive_sync.go:477-495`: `specChanged` compares the desired spec with the live (old) spec.
- `applicationset/progressivesync/progressive_sync.go:497-510`: the status becomes `Waiting`.
- `applicationset/progressivesync/progressive_sync.go:512-520`: `Waiting` becomes `Healthy` because the live Application is `Synced` and `Healthy`. That verdict is for the old spec.
- `applicationset/controllers/applicationset_controller.go:358` and `:784`: `createOrUpdateInCluster` writes the new spec, with no operation.
- `applicationset/progressivesync/progressive_sync.go:527-566`: when the revision and the spec do not change, only `Pending` and `Progressing` have transitions. `Healthy` has none.
- `applicationset/progressivesync/progressive_sync.go:880` and `:1043`: only `Waiting` becomes `Pending`, and only `Pending` gets a sync.

## How found

Tool: TLA+ (TLC model checker). Model: `docs/bugs/models/tla/rollingsync/RollingSync.tla`. Config: `docs/bugs/models/tla/rollingsync/SpecChangeStuck.cfg` (one Git revision, two spec versions).

## Property violated

`NoStuckHealthy`: a state must not occur where the ApplicationSet records `Healthy` for the current revision, the live spec is the generated spec, the application controller compared it and reports `OutOfSync`, and no operation is requested or running. The code has no transition out of this state (see Confirmation).

## Counterexample

TLC finds the violation in 6 states:

| State | Model action | Changed variables | Go code |
|---|---|---|---|
| 1 | Init | rev 1 and spec 1 deployed, Synced, status `Healthy` | steady state |
| 2 | `SpecChanges` | `desired = 2` | a generator parameter changes |
| 3 | `RecA` | `asStatus = Healthy` (new transition time), `gen = 2` | `applicationset_controller.go:204` generates spec 2. `progressive_sync.go:493` sets `specChanged = true`. `:508` sets `Waiting`. `:516-520` sets `Healthy`, because the live Application (spec 1) is `Synced` and `Healthy`. |
| 4 | `Refresh` | `reconciledAt = 4` | the application controller refreshes spec 1 (no change) |
| 5 | `RecB` | `liveSpec = 2` | `progressive_sync.go:1043`: the status is not `Pending`, so no operation. `applicationset_controller.go:358`, `utils.CreateOrUpdate` patches the new spec. |
| 6 | `Refresh` | `synced = FALSE` | the application controller compares spec 2: `OutOfSync` |

After state 6, each reconcile finds `revisionsChanged = false` (`progressive_sync.go:474`) and `specChanged = false` (`:493`). The status stays `Healthy` (`:527-566`). `getAppsToSync` treats the step as complete (`:620`).

`HeadMoveOnly.cfg` (Git revision changes, no spec change) finds no error. So the Git path alone does not reach this state when a refresh writes the revision and the verdict together.

## Confirmation

Code reasoning: the steps above. The test file `applicationset/progressivesync/specchanged_regression_test.go:20-22` also says it: "a Synced+Healthy Application has its Waiting status immediately overwritten with Healthy, which masks the bug".

Go test `TestFV30376SpecOnlyChangeIsNeverSynced` in `applicationset/progressivesync/fv_30376_spec_only_change_test.go`. It calls `UpdateApplicationSetApplicationStatus` with a Synced and Healthy live Application and a new generated path. Then it writes the new spec to the live Application, sets it `OutOfSync`, and runs `UpdateApplicationSetApplicationStatus`, `getAppsToSync`, `UpdateApplicationSetApplicationStatusProgress` and `SyncDesiredApplications`. It fails if no sync is requested.

Run `go test -tags fv ./applicationset/progressivesync/ -run TestFV30376SpecOnlyChangeIsNeverSynced -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFV30376SpecOnlyChangeIsNeverSynced
    fv_30376_spec_only_change_test.go:37: reconcile N:   status=Healthy message="Application resource has synced, updating status to Healthy"
    fv_30376_spec_only_change_test.go:48: reconcile N+1: status=Healthy message="Application resource has synced, updating status to Healthy"
    fv_30376_spec_only_change_test.go:57: after progress: status=Healthy, operation requested=false
    fv_30376_spec_only_change_test.go:59:
        	Error Trace:	applicationset/progressivesync/fv_30376_spec_only_change_test.go:59
        	Error:      	Expected value not to be nil.
        	Test:       	TestFV30376SpecOnlyChangeIsNeverSynced
        	Messages:   	BUG: the Application is OutOfSync with the new spec, the ApplicationSet records it Healthy, and no sync is requested
--- FAIL: TestFV30376SpecOnlyChangeIsNeverSynced (0.41s)
```


## Impact

A generator-parameter rollout (image tag, Helm value, path) can silently not deploy. The ApplicationSet status and the `RolloutProgressing` condition say the rollout is complete. Later steps start, so the other steps deploy while this Application stays on the old spec. Only a manual sync or a new Git commit fixes it. Issue #30376 reports 5 of 9 such changes left `OutOfSync` / `Healthy`.

## Related issues

- #30376: the same bug, reported with the same cause.
- #29840: the same terminal state, reached from a Git revision change.
- #26585 and PR #26811: the earlier fix that added `specChanged`.

## How to reproduce

1. Run the model: `hack/tla/check.sh docs/bugs/models/tla/rollingsync/SpecChangeStuck.cfg`. Expect `Invariant NoStuckHealthy is violated`.
2. In a cluster: make an ApplicationSet with a list generator, `strategy.type: RollingSync`, one step, and a template that puts an element value in a Helm parameter. Wait until the Application is Synced and Healthy. Change only the element value. The Application becomes `OutOfSync`. `status.applicationStatus` shows `Healthy` with the message "Application resource has synced, updating status to Healthy". No sync starts.
