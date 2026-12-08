# A PVC hook is deleted at each sync, and the sync waits for the deletion for ever

**Severity: Medium.** A user who has a PVC with `argocd.argoproj.io/hook: PreSync` gets a PVC that stays `Terminating`, and a sync that never ends.

## Summary

The default policy `BeforeHookCreation` deletes the live PVC hook at the start of each sync (same cause as 3837). A PVC that a Pod uses has the finalizer `kubernetes.io/pvc-protection`. The delete request succeeds, but the PVC stays, with a `deletionTimestamp`. `runTasks` returns `pending` and the sync sets the phase `Running` with the message "waiting for deletion of hook". The controller calls `Sync` again. The PVC is still there, so `Sync` sends the delete request again. This loop has no end. The controller flag `--sync-timeout` is 0 by default, so nothing stops the sync.

## Location

Commit `9ed20acb8` of `master`.

- `gitops-engine/pkg/sync/sync_context.go:1717-1741` (`runTasks`): sends the delete request at each call, and returns `pending`.
- `gitops-engine/pkg/sync/sync_context.go:737-741` (`Sync`): sets `Running`, "waiting for deletion of hook". No other exit.
- `gitops-engine/pkg/sync/hook/delete_policy.go:22-24`: the default policy.

## Property

A sync always ends. In the model: temporal property `SyncEnds`.

## How found

`docs/bugs/models/tla/hooks/HookLifecycle.tla` with `PVCDeleteBlocksSync.cfg` (`Blocked = TRUE`). TLC does not print the name of the violated property, so the `EXPECT` line names the repeated action `Delete`.

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Init | The PVC exists. A Pod uses it. | `live = "present"`, `phase = "running"` |
| 2 | `Delete` | `sync_context.go:1726` | `live = "terminating"` |
| 3 | `Delete`, for ever | `sync_context.go:1717` runs at each call | `phase = "running"` for ever |

## Go test

`gitops-engine/pkg/sync/fv_3846_pvc_hook_deletion_never_completes_test.go`, test `TestFV3846PVCHookDeletionNeverCompletes`. The fake API server accepts the delete request and keeps the PVC (the effect of the finalizer). It fails at commit `7cf2459ed`:

```text
=== RUN   TestFV3846PVCHookDeletionNeverCompletes
    fv_3846_pvc_hook_deletion_never_completes_test.go:51: 
        	Error:      	Should be true
        	Test:       	TestFV3846PVCHookDeletionNeverCompletes
        	Messages:   	the sync must end: phase Running, message "waiting for deletion of hook /PersistentVolumeClaim/test-node-pvc", 10 delete requests for the PVC
--- FAIL: TestFV3846PVCHookDeletionNeverCompletes (0.00s)
FAIL
FAIL
```

The test does not model the real finalizer of Kubernetes. It models its effect. Confidence: high that `Sync` never ends while the object stays. Medium that this is what each reporter saw.

## Impact

The application shows "one or more tasks are running" and cannot sync, until a person removes the PVC finalizer or the Pod. The reporters of 3846 also see the PVC deleted when a later phase fails. Workaround: `hook-delete-policy: HookFailed`, or use a sync wave and no hook.

## Proposed fix

The same change as in [3837](3837-presync-hook-resources-are-deleted-and-recreated-on-every-sync.md): a PVC is never deleted before the create. The diff is in that file. With the fix, the Go test passes, and `FixedDefaultPolicy.cfg` finds no error (`SyncEnds` holds with `Blocked = TRUE`). A hook of another kind (a Job) that is blocked in the same way still waits for ever. A bounded wait that fails the sync with a clear message is a second, separate fix.

## Related issues

- #3837 (20 👍): same default policy.
- #13429 (27 👍): hooks that are deleted and not created again.
