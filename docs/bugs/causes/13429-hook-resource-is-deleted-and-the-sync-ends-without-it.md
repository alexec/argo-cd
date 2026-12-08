# A hook with BeforeHookCreation is deleted, and the sync ends before it is created again

**Severity: Medium.** A user who has ConfigMap or SecretProviderClass hooks with `BeforeHookCreation` finds them missing after a sync, until a manual sync.

## Summary

`BeforeHookCreation` is two steps: delete the old hook, then create the new one. The two steps are in two different calls of `Sync`. The sync engine cannot do them as one step. If the second call fails, the operation ends `Failed` and the hook is gone. With auto-sync, the operation has a retry (limit 5 by default). Each retry starts with an empty result list, so every hook is "pending" again and is deleted again. A retry that fails between the delete and the create leaves the hooks deleted. For a passive hook (ConfigMap, SecretProviderClass), the delete adds nothing: an apply would update the object in place.

The Go test confirms the delete-then-fail path on the real code. It does not show which failure the reporters had: the report has no logs. Confidence that this is the cause in the field: medium-low. A stale cache is not a cause: `PatchAppWithWriteBack` (`controller/appcontroller.go:1869`) updates the informer, and a result that is saved is not "pending" again in the same operation.

## Location

Commit `9ed20acb8` of `master`.

- `gitops-engine/pkg/sync/sync_context.go:1717-1741` (`runTasks`): the delete step. Returns `pending`.
- `gitops-engine/pkg/sync/sync_context.go:1769-1795` (`processCreateTasks`): the create step in the next call. An error gives `failed`.
- `gitops-engine/pkg/sync/sync_context.go:705-723` (`Sync`): `failed` ends the operation. No step puts the hook back.
- `controller/appcontroller.go:1725`: a retry sets `state.SyncResult = nil`, so all hooks are pending again.

## Property

When the operation ends, a hook that has `BeforeHookCreation` exists: the policy deletes it only to create it again. In the model: invariant `HookKeptAtEnd`.

## How found

`docs/bugs/models/tla/hooks/HookLifecycle.tla` with `DeleteThenCreateFails.cfg` (`Annotated = TRUE`, `CreateCanFail = TRUE`).

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Init | The hook exists. | `live = "present"` |
| 2 | `Delete` | `sync_context.go:1726` | `live = "absent"`, phase `running` |
| 3 | `CreateFail` | `sync_context.go:1780`, then `:705` | `phase = "failed"`, `live = "absent"` |

## Go test

`gitops-engine/pkg/sync/fv_13429_hook_deleted_before_failed_create_test.go`, test `TestFV13429HookDeletedBeforeFailedCreate`. It fails at commit `7cf2459ed`:

```text
=== RUN   TestFV13429HookDeletedBeforeFailedCreate
    fv_13429_hook_deleted_before_failed_create_test.go:58: the sync ended in phase Failed and the hook ConfigMap my-config is deleted: BeforeHookCreation deletes the hook, but no create followed
--- FAIL: TestFV13429HookDeletedBeforeFailedCreate (0.00s)
FAIL
FAIL
```

## Impact

After a failed attempt, the hook resources are missing. The next manual sync creates them. A Job that needs them fails with a missing ConfigMap. Workaround: do not use a hook for a resource that must stay (use a sync wave), or turn off the retry.

## Proposed fix

The same change as in [3837](3837-presync-hook-resources-are-deleted-and-recreated-on-every-sync.md): a passive hook is applied in place, also with an explicit `BeforeHookCreation`. There is no window with no resource. The diff is in that file. With the fix, the Go test passes, and `FixedAnnotated.cfg` finds no error. A Job still has the window: its spec is immutable, so the delete is needed. A fix for the Job needs a different design (create under a new name, then delete the old one).

## Related issues

- #3837 (20 👍) and #3846 (14 👍): the default policy deletes the same kind of hook.
