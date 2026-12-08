# A hook without a delete policy is deleted and created again at each sync

**Severity: Medium.** A user who has a PreSync resource such as a ConfigMap, a Secret, a PVC or an ExternalSecret sees it deleted and created again at each sync.

## Summary

A hook that has no `argocd.argoproj.io/hook-delete-policy` annotation gets the default policy `BeforeHookCreation`. At the start of each sync, the sync engine deletes the live hook. Then it creates the hook again. This is correct for a Job: a Job cannot run again. It is not useful for a resource that has no completion state (ConfigMap, Secret, PVC, ServiceAccount, CR without a health check). The deletion removes a resource that other resources use, and it triggers a restart of the Pods that depend on it. The docs state the default (`docs/user-guide/sync-waves.md:53`), so the code does what the docs say. The result is still the one that the reporter calls a bug. `hook/delete_policy.go` gives the default to all kinds. The comment in `gitops-engine/pkg/sync/doc.go:40` says the opposite: "Named hooks ... will only be created once".

## Location

Commit `9ed20acb8` of `master`.

- `gitops-engine/pkg/sync/hook/delete_policy.go:22-24` (`DeletePolicies`): with no annotation, the policy list is `BeforeHookCreation`.
- `gitops-engine/pkg/sync/sync_task.go:138-140` (`deleteBeforeCreation`): true for a pending hook that has a live object and this policy.
- `gitops-engine/pkg/sync/sync_context.go:1717-1741` (`runTasks`): sends the delete request, then returns `pending`.

## Property

A hook resource is deleted only by its deletion policy. For a resource that has no completion state, the default must not delete it. In the model: invariant `NoDeleteWithoutAnnotation`.

## How found

`docs/bugs/models/tla/hooks/HookLifecycle.tla` with `DefaultPolicyDeletesHook.cfg` (`Passive = TRUE`, `Annotated = FALSE`).

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Init | The hook exists from the last sync. | `live = "present"` |
| 2 | `Delete` | `sync_context.go:1726` `deleteResource` | `live = "absent"`, `deleted = TRUE`. The hook has no annotation. |

## Go test

`gitops-engine/pkg/sync/fv_3837_passive_hook_deleted_by_default_policy_test.go`, test `TestFV3837PassiveHookDeletedByDefaultPolicy`. It fails at commit `7cf2459ed` (the files under test are the same as in `9ed20acb8`):

```text
=== RUN   TestFV3837PassiveHookDeletedByDefaultPolicy
    fv_3837_passive_hook_deleted_by_default_policy_test.go:43: 
        	Error:      	Should be zero, but was 1
        	Test:       	TestFV3837PassiveHookDeletedByDefaultPolicy
        	Messages:   	a hook without a delete policy annotation must not be deleted at the start of a sync (namespace fake-argocd-ns)
--- FAIL: TestFV3837PassiveHookDeletedByDefaultPolicy (0.00s)
FAIL
FAIL
```

## Impact

Each sync deletes and creates again every hook of a passive kind. Users report: a PVC that is stuck in `Terminating` (see 3846), ExternalSecret and SecretStore objects that are created again, and Pods that restart. The workaround is the annotation `argocd.argoproj.io/hook-delete-policy: HookFailed` (or `HookSucceeded`), or to use sync waves and no hook.

## Proposed fix

A hook that has no completion state is applied in place. The sync never deletes it before the create. The check uses the health check of the resource (no health check means no completion state) and the kind PVC, which has a health check but is long-lived. The one function covers the three issues 3837, 3846 and 13429.

```diff
diff --git a/gitops-engine/pkg/sync/sync_context.go b/gitops-engine/pkg/sync/sync_context.go
index 4b43d4f39..e529a9d36 100644
--- a/gitops-engine/pkg/sync/sync_context.go
+++ b/gitops-engine/pkg/sync/sync_context.go
@@ -737,5 +737,5 @@ func (sc *syncContext) Sync(ctx context.Context) {
 	default:
 		sc.setRunningPhase(tasks.Filter(func(task *syncTask) bool {
-			return task.deleteBeforeCreation() || (task.isPrune() && task.pending())
+			return sc.deletesBeforeCreation(task) || (task.isPrune() && task.pending())
 		}), true)
 	}
@@ -930,4 +930,21 @@ func (sc *syncContext) removeHookFinalizer(ctx context.Context, task *syncTask)
 }
 
+// deletesBeforeCreation reports whether the sync deletes the live hook of the task before it creates the hook again.
+// A passive hook (a resource that has no completion state, like a ConfigMap or a PVC) is applied in place:
+// a delete and create would remove a resource that other resources use, and it opens a window with no resource.
+func (sc *syncContext) deletesBeforeCreation(t *syncTask) bool {
+	return t.deleteBeforeCreation() && !sc.isPassiveHook(t)
+}
+
+// isPassiveHook reports whether the hook has no completion state: it has no health check, or it is a PVC.
+func (sc *syncContext) isPassiveHook(t *syncTask) bool {
+	o := t.obj()
+	if o.GetKind() == "PersistentVolumeClaim" && o.GroupVersionKind().Group == "" {
+		return true
+	}
+	h, err := health.GetResourceHealth(o, sc.healthOverride)
+	return err == nil && h == nil
+}
+
 func (sc *syncContext) deleteHooks(ctx context.Context, hooksPendingDeletion syncTasks) {
 	for _, task := range hooksPendingDeletion {
@@ -1715,5 +1732,5 @@ func (sc *syncContext) runTasks(ctx context.Context, tasks syncTasks, dryRun boo
 
 	// delete anything that need deleting
-	hooksPendingDeletion := createTasks.Filter(func(t *syncTask) bool { return t.deleteBeforeCreation() })
+	hooksPendingDeletion := createTasks.Filter(func(t *syncTask) bool { return sc.deletesBeforeCreation(t) })
 	if hooksPendingDeletion.Len() > 0 {
 		ss := newStateSync(state)
```

With the fix, the Go test passes, and `FixedDefaultPolicy.cfg` finds no error. The tests of `gitops-engine/pkg/sync/...` pass. A maintainer must decide: the list of kinds (here: "no health check, or PVC"), and whether a CR with a custom health check counts. The change alters a documented default: `docs/user-guide/sync-waves.md:53` must change too. A ConfigMap with `immutable: true` that changes in Git now fails to apply instead of being created again. Such a hook needs `BeforeHookCreation` and the kind in an opt-in list.

## Related issues

- #3846 (14 👍): the same default, with a PVC that cannot be deleted.
- #13429 (27 👍): an explicit `BeforeHookCreation` on a passive hook.
- #9830 (43 👍): other hook issue (see its result file).
