# A hook does not run on auto-sync

**Severity: High.** A user with PreSync, Sync or PostSync hooks (migrations, tests) finds that auto-sync does not run them in two cases.

## Summary

Case 1: a commit changes only a hook. A hook is not part of the sync status (`controller/state.go:1066`). The status stays `Synced`, `autoSync` returns at `appcontroller.go:3043`, and no operation starts. The hook never runs, until another change or a manual sync. The existing test `TestSkipAutoSync/AlreadyInSyncedState` states this on purpose.

Case 2: self-heal. `autoSync` fills `op.Sync.Resources` with the OutOfSync resources (`appcontroller.go:3117`). `SyncAppState` skips the hooks for each sync that has resources (`controller/sync.go:385`). The docs say the opposite: "A self-heal ... will all run them again" (`docs/user-guide/sync-waves.md:245`). A maintainer named this in the issue ("automated sync doesn't trigger sync hooks when it's a self-heal action").

The reporters' workarounds (a dummy resource that changes with each commit) fit case 1.

## Location

Commit `9ed20acb8` of `master`.

- `controller/state.go:1066-1070` (`CompareAppState`): `resState.Hook` makes the case skip the resource: no effect on `syncCode`.
- `controller/appcontroller.go:3043` (`autoSync`): only `OutOfSync` starts a sync.
- `controller/appcontroller.go:3048-3060` (`autoSync`): a live hook has no target, so `RequiresPruning` is true. A hook-only app counts as "prune only".
- `controller/appcontroller.go:3115-3125` (`autoSync`): self-heal sets `op.Sync.Resources`.
- `controller/sync.go:385` (`SyncAppState`): `skipHooks = IsApplyStrategy() || len(Resources) > 0`.

## Property

A hook runs on each sync, manual or automatic. A change of a hook runs it. In the model: invariant `HooksRunOnEverySync` and property `HookChangeRuns`.

## How found

`docs/bugs/models/tla/hooks/AutoSyncHooks.tla`. `HookOnlyChange.cfg` (case 1, the `EXPECT` line names the action `Commit` because TLC does not print the property name). `SelfHealSkipsHooks.cfg` (case 2).

## Counterexample

Case 1 (`HookOnlyChange.cfg`):

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Init | | `syncedRev = 0` |
| 2 | `Commit("hook")` | a commit changes a hook | `hookChange = TRUE`, status `Synced` (`state.go:1066`) |
| 3 | no `StartAuto` | `appcontroller.go:3043` returns | `hookChange` stays `TRUE` for ever |

Case 2 (`SelfHealSkipsHooks.cfg`): `Commit("app")`, `StartAuto`, `Finish`, `Drift`, `StartSelfHeal` (`appcontroller.go:3115`) gives `hooksRun = FALSE` (`sync.go:385`).

## Go test

Case 1: `controller/fv_9830_hook_change_does_not_start_auto_sync_test.go`, `TestFV9830HookChangeDoesNotStartAutoSync`. Case 2: `controller/fv_9830_self_heal_sync_skips_hooks_test.go`, `TestFV9830SelfHealSyncSkipsHooks` (it runs `SyncAppState`; the fake cluster has no API server, so the tasks fail at discovery, but the list of tasks shows the hook is missing). Both fail at commit `7cf2459ed`:

```text
=== RUN   TestFV9830HookChangeDoesNotStartAutoSync
    fv_9830_hook_change_does_not_start_auto_sync_test.go:61: sync status Synced, revision bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb, revisionsMayHaveChanges true
    fv_9830_hook_change_does_not_start_auto_sync_test.go:67: 
        	Error:      	Expected value not to be nil.
        	Test:       	TestFV9830HookChangeDoesNotStartAutoSync
        	Messages:   	a commit that changes a hook must start an auto-sync: the hook must run (sync status Synced)
--- FAIL: TestFV9830HookChangeDoesNotStartAutoSync (0.31s)

=== RUN   TestFV9830SelfHealSyncSkipsHooks
    fv_9830_self_heal_sync_skips_hooks_test.go:77: self-heal attempts 1, resources of the operation [{ ConfigMap cm  false}]
    fv_9830_self_heal_sync_skips_hooks_test.go:85: sync result: ConfigMap cm hookType="" status=SyncFailed message="failed to discover server resources for group version v1: Get \"https://localhost:6443/api/v1?timeout=32s\": dial tcp [::1]:6443: connect: conne
    fv_9830_self_heal_sync_skips_hooks_test.go:90: 
        	Error:      	Should be true
        	Test:       	TestFV9830SelfHealSyncSkipsHooks
        	Messages:   	a self-heal sync must run the PreSync hook (phase Failed: one or more synchronization tasks are not valid: failed to discover server resources for group version v1: Get "https://localhost:6443/api/v1?timeout=32s": dial tcp [::1]:6443: con
--- FAIL: TestFV9830SelfHealSyncSkipsHooks (0.31s)
```

## Impact

High: hooks that run migrations or tests silently do not run. The 43 👍 are the most of the group. Workaround: a dummy resource that changes with each commit, or a manual sync.

## Proposed fix

1. A `Synced` app that has hooks, and whose revision may have changes, becomes `OutOfSync` in the comparison (so a manual user sees it too). The prune-only check in `autoSync` ignores hook entries.
2. A self-heal operation (`SelfHealAttemptsCount > 0`) does not skip the hooks.
3. The flag "revision may have changes" is exact when the annotation is not set: compare the manifests of the new revision with the ones of the last synced revision (see 10679). Without this, each new commit would run the hooks of each app that has hooks.

```diff
diff --git a/controller/appcontroller.go b/controller/appcontroller.go
index 8f3bc9c6a..621eb1317 100644
--- a/controller/appcontroller.go
+++ b/controller/appcontroller.go
@@ -3048,5 +3048,11 @@ func (ctrl *ApplicationController) autoSync(ctx context.Context, app *appv1.Appl
 	if !app.Spec.SyncPolicy.Automated.GetPrune() {
 		requirePruneOnly := true
+		seenResource := false
 		for _, r := range resources {
+			if r.Hook {
+				// a live hook has no target: it is not an extra resource to prune
+				continue
+			}
+			seenResource = true
 			if r.Status != appv1.SyncStatusCodeSynced && !r.RequiresPruning {
 				requirePruneOnly = false
@@ -3054,5 +3060,5 @@ func (ctrl *ApplicationController) autoSync(ctx context.Context, app *appv1.Appl
 			}
 		}
-		if requirePruneOnly {
+		if requirePruneOnly && seenResource {
 			logCtx.Infof("Skipping auto-sync: need to prune extra resources only but automated prune is disabled")
 			return nil, 0
diff --git a/controller/state.go b/controller/state.go
index 1a075df2f..0b12e0ba7 100644
--- a/controller/state.go
+++ b/controller/state.go
@@ -765,4 +765,13 @@ func (m *appStateManager) CompareAppState(ctx context.Context, app *v1alpha1.App
 		} else {
 			m.repoErrorCache.Delete(app.Name)
+			// Without manifest-generate-paths, every new revision "may have changes". Compare the
+			// manifests with the ones of the last synced revision (the repo server caches them).
+			if revisionsMayHaveChanges && !app.Spec.HasMultipleSources() &&
+				app.Status.Sync.Revision != "" && len(manifestInfos) == 1 && manifestInfos[0].Revision != app.Status.Sync.Revision {
+				oldObjs, _, _, oldErr := m.GetRepoObjs(ctx, app, sources, appLabelKey, []string{app.Status.Sync.Revision}, noCache, noRevisionCache, project.EffectiveSourceIntegrity(), project, false)
+				if oldErr == nil && sameObjects(oldObjs, targetObjs) {
+					revisionsMayHaveChanges = false
+				}
+			}
 		}
 	} else {
@@ -1121,4 +1130,8 @@ func (m *appStateManager) CompareAppState(ctx context.Context, app *v1alpha1.App
 	} else if app.HasChangedManagedNamespaceMetadata() {
 		syncCode = v1alpha1.SyncStatusCodeOutOfSync
+	} else if syncCode == v1alpha1.SyncStatusCodeSynced && len(reconciliation.Hooks) > 0 && revisionsMayHaveChanges {
+		// A hook is not part of the diff, but a sync would run a changed hook. The application stays
+		// OutOfSync until a sync runs the hooks at this revision.
+		syncCode = v1alpha1.SyncStatusCodeOutOfSync
 	}
 
@@ -1502,2 +1515,15 @@ func isSelfReferencedObj(obj *unstructured.Unstructured, aiv argo.AppInstanceVal
 		obj.GetObjectKind().GroupVersionKind().Kind == aiv.Kind
 }
+
+// sameObjects reports whether the two lists have the same objects in the same order.
+func sameObjects(a, b []*unstructured.Unstructured) bool {
+	if len(a) != len(b) {
+		return false
+	}
+	for i := range a {
+		if !reflect.DeepEqual(a[i].Object, b[i].Object) {
+			return false
+		}
+	}
+	return true
+}
diff --git a/controller/sync.go b/controller/sync.go
index 6acc01c9a..9860de496 100644
--- a/controller/sync.go
+++ b/controller/sync.go
@@ -383,5 +383,5 @@ func (m *appStateManager) SyncAppState(ctx context.Context, app *v1alpha1.Applic
 			}, un, res)
 		}),
-		sync.WithOperationSettings(syncOp.DryRun, syncOp.Prune, syncOp.SyncStrategy.Force(), syncOp.IsApplyStrategy() || len(syncOp.Resources) > 0),
+		sync.WithOperationSettings(syncOp.DryRun, syncOp.Prune, syncOp.SyncStrategy.Force(), syncOp.IsApplyStrategy() || (len(syncOp.Resources) > 0 && syncOp.SelfHealAttemptsCount == 0)),
 		sync.WithInitialState(state.Phase, state.Message, initialResourcesRes, state.StartedAt),
 		sync.WithResourcesFilter(func(key kube.ResourceKey, target *unstructured.Unstructured, live *unstructured.Unstructured) bool {
```

With the fix, the 2 Go tests pass, and `FixedAutoSync.cfg` and `FixedAutoSyncNoSelfHeal.cfg` find no error. Existing tests need updates: `TestCompareAppStateHook` expects `Synced` for a hook-only app, and some tests with a fixed number of mocked `GenerateManifest` answers (for example `TestCompareAppStateReusesDiffCacheWhenManifestGeneratePathsUnchanged`, `TestCompareAppStateServerSideDiffStaleCacheAfterFailedCompare`) get one more call. I did not run the whole `./controller/` suite after those updates. The extra repo-server call per new revision uses the cache of the repo server. Case 2 is a choice: the docs say self-heal runs hooks, but a user may not want a PreSync migration at each self-heal. A maintainer must decide, and fix the docs if the answer is "no".

## Related issues

- #10679 (20 👍): the same "revision may have changes" signal.
- #3837, #3846, #13429: other hook behavior of the sync engine.
