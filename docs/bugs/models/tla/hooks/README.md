# TLA+ models of sync hooks and auto-sync

Code of `argoproj/argo-cd` `master` at commit `9ed20acb8`. See the comments in each file for the Go file and line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/hooks
```

Each config takes less than 5 seconds.

## `HookLifecycle.tla`

One hook resource during one sync operation (`gitops-engine/pkg/sync/sync_context.go`): the delete step of `runTasks` (policy `BeforeHookCreation`, which is the default), the create step, the health check and the end of the operation.

| Config | Expected result | Result file |
|---|---|---|
| `DefaultPolicyDeletesHook.cfg` | invariant `NoDeleteWithoutAnnotation` is violated | [3837](../../../causes/3837-presync-hook-resources-are-deleted-and-recreated-on-every-sync.md) |
| `PVCDeleteBlocksSync.cfg` | property `SyncEnds` is violated | [3846](../../../causes/3846-pvc-hook-is-deleted-and-the-sync-never-ends.md) |
| `DeleteThenCreateFails.cfg` | invariant `HookKeptAtEnd` is violated | [13429](../../../causes/13429-hook-resource-is-deleted-and-the-sync-ends-without-it.md) |
| `FixedDefaultPolicy.cfg` | no error (`FixPassive` on, no annotation) | same |
| `FixedAnnotated.cfg` | no error (`FixPassive` on, annotation `BeforeHookCreation`) | same |

TLC does not print the name of a violated temporal property. For `PVCDeleteBlocksSync.cfg`, the line `EXPECT` names the action of the trace (`Delete`), because `hack/tla/check.sh` looks for that text in the output.

## `AutoSyncHooks.tla`

Auto-sync (`autoSync` in `controller/appcontroller.go`), the sync status (hooks are not in it) and Git commits that change the application, only a hook, or only files outside the application.

| Config | Expected result | Result file |
|---|---|---|
| `HookOnlyChange.cfg` | property `HookChangeRuns` is violated | [9830](../../../causes/9830-hook-does-not-run-on-auto-sync.md) |
| `SelfHealSkipsHooks.cfg` | invariant `HooksRunOnEverySync` is violated | [9830](../../../causes/9830-hook-does-not-run-on-auto-sync.md) |
| `OutsidePathNoAnnotation.cfg` | invariant `NoActOutsidePath` is violated | [10679](../../../causes/10679-auto-sync-applies-new-commit-when-app-is-out-of-sync.md) |
| `OutsidePathAnnotated.cfg` | no error: with `manifest-generate-paths`, `master` is correct | [10679](../../../causes/10679-auto-sync-applies-new-commit-when-app-is-out-of-sync.md) |
| `FixedAutoSync.cfg` | no error (the 3 fixes on, self-heal on) | same |
| `FixedAutoSyncNoSelfHeal.cfg` | no error (the 3 fixes on, self-heal off) | same |

For `HookOnlyChange.cfg`, the line `EXPECT` names the action `Commit`, for the same reason as above.
