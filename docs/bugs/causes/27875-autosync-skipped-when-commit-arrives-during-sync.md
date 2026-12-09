# Auto-sync skips a commit that arrives during a sync (manifest-generate-paths)

**Severity: High.** An app with auto-sync and the `manifest-generate-paths` annotation stays OutOfSync for ever after a commit that arrives during a sync. With `selfHeal` the app is synced only as a partial sync with no history entry.

## Summary

A refresh during the sync to commit A compares the app with the new commit B. It writes B to `status.sync.revision` and shows OutOfSync. Auto-sync does not start (an operation runs). After the sync, the next refresh asks the repo server if the files of the app changed between `status.sync.revision` (now B) and the new revision (B). The answer is "no change". Auto-sync then thinks that the revisions have no changes, and does not compare B with the synced revision A (`alreadyAttemptedSync`). It skips the sync. The next refreshes give the same answer. The code must compare with the last synced revision (A), not with the last compared revision (B).

## Location

Commit `9ed20acb8` of `argoproj/argo-cd` `master`.

- `controller/state.go:472` (`evaluateRevisionChanges`): `syncedRevision := app.Status.Sync.Revision`. This is the last compared revision.
- `controller/state.go:506-516`: `UpdateRevisionForPaths` gets `SyncedRevision: syncedRevision`. With B and B, the repo server returns `Changes: false` (`reposerver/repository/repository.go:3319-3338`).
- `controller/state.go:337-367` (`GetRepoObjs`): `revisionsMayHaveChanges` is false.
- `controller/appcontroller.go:2358` (`processAppRefreshQueueItem`): passes it to `autoSync` as `shouldCompareRevisions`.
- `controller/appcontroller.go:3172-3199` (`alreadyAttemptedSync`; the revision check is at `:3185`): with `false`, it compares only the sources. They are equal, so the sync "was already attempted".
- `controller/appcontroller.go:3098` (`autoSync`): without `selfHeal`, it skips.

## Property

`NoStuckOutOfSync` (and the liveness form `CatchesUp`): a commit that arrives during a sync is synced later by auto-sync.

## How found

TLA+ model `docs/bugs/models/tla/operation/OperationRefresh.tla`, config `AutoSyncSkipped.cfg`.

## Counterexample

TLC finds it in 7 states (`NRev = 2`, `Paths = TRUE`):

| State | Model action | Result | Go code |
|---|---|---|---|
| 1 | Init | operation to revision 1 is not done, `cmpRev = 1` | |
| 2 | `HeadMoves` | HEAD is revision 2 | commit B |
| 3 | `Load` | the operation worker starts | `appcontroller.go:1599` |
| 4-5 | `Tick`, `RStart` | a refresh reads HEAD = 2 and the operation is still running | `appcontroller.go:2172` |
| 6 | `FinalDone` | the sync to revision 1 ends, `syncedRev = 1` | `appcontroller.go:1780` |
| 7 | `RFinish` | the refresh writes `cmpRev = 2`. OutOfSync. | `appcontroller.go:2380`; autoSync skipped because the operation ran at the start (`:3033`) |

Then each refresh gives `MayChange = FALSE` (`head = cmpRev`), `AlreadyAttempted = TRUE`. This is the cycle. `AutoSyncNoPaths.cfg` (no annotation) finds no error. `AutoSyncSkippedFixed.cfg` finds no error.

## Go test

`controller/fv_27875_autosync_skipped_during_sync_test.go`, test `TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync`. It fails at commit `9ed20acb8`:

```text
=== RUN   TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync
2026/12/08 23:43:55 proto: tag has too few fields: "-"
    fv_27875_autosync_skipped_during_sync_test.go:65: 
        	Error Trace:	/home/agents/argo-cd/.agents/worktrees/group-operation-terminate/controller/fv_27875_autosync_skipped_during_sync_test.go:65
        	Error:      	Expected value not to be nil.
        	Test:       	TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync
        	Messages:   	auto-sync must start a sync to commit B; hasChanges=false
--- FAIL: TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync (0.47s)
FAIL
FAIL	github.com/argoproj/argo-cd/v3/controller	0.569s
FAIL
```

The test uses the real `EvaluateAppRevisionsChanges` and `autoSync`. The repo server is a mock that answers like the real one: `Changes` is true only if the synced revision differs from the resolved revision.

## Impact

Reported on v3.4.2 and v3.4.3 by several users. All source types are affected, when the annotation is set. The workaround `selfHeal: true` hides it: the sync is partial and it has no history entry. Removing the annotation is another workaround.

## Proposed fix

Give the repo server the last synced revision (`status.operationState.syncResult.revision`, or the revision of the source for multi-source apps) for the paths check. Keep `status.sync.revision` for the other checks and for the hydrator.

```diff
diff --git a/controller/state.go b/controller/state.go
index 1a075df2f..4f311ca77 100644
--- a/controller/state.go
+++ b/controller/state.go
@@ -462,6 +462,21 @@ func (m *appStateManager) GetRepoObjs(ctx context.Context, app *v1alpha1.Applica
 
 // evaluateRevisionChanges checks if a single source revision has changes without generating manifests.
 // Returns the resolved revision and whether changes were detected.
+// lastSyncedRevision returns the revision that the last sync applied for the source, or "".
+func lastSyncedRevision(app *v1alpha1.Application, sourceIndex int) string {
+	if app.Status.OperationState == nil || app.Status.OperationState.SyncResult == nil {
+		return ""
+	}
+	result := app.Status.OperationState.SyncResult
+	if app.Spec.HasMultipleSources() {
+		if sourceIndex >= 0 && sourceIndex < len(result.Revisions) {
+			return result.Revisions[sourceIndex]
+		}
+		return ""
+	}
+	return result.Revision
+}
+
 func (m *appStateManager) evaluateRevisionChanges(ctx context.Context, app *v1alpha1.Application, source v1alpha1.ApplicationSource, sourceIndex int, revision string, refSources v1alpha1.RefTargetRevisionMapping, syncedRefSources v1alpha1.RefTargetRevisionMapping, noRevisionCache bool, trackingMethod string, appLabelKey string, installationID string, serverVersion string, apiVersions []string, proj *v1alpha1.AppProject, repoClient apiclient.RepoServerServiceClient, sourceIntegrity *v1alpha1.SourceIntegrity) (string, bool, error) {
 	alwaysResolveRevision := false
 	if revision == "" {
@@ -506,10 +521,19 @@ func (m *appStateManager) evaluateRevisionChanges(ctx context.Context, app *v1al
 	keyManifestGenerateAnnotationVal := app.Annotations[v1alpha1.AnnotationKeyManifestGeneratePaths]
 
 	if syncedRevision != "" && keyManifestGenerateAnnotationVal != "" {
+		// status.sync.revision is the last compared revision, not the last synced one. A refresh
+		// that ran during a sync already moved it to the new commit. Ask which files changed
+		// since the last sync, so that auto-sync sees the commit that arrived during that sync.
+		pathsSyncedRevision := syncedRevision
+		if app.Spec.SourceHydrator == nil {
+			if lastSynced := lastSyncedRevision(app, sourceIndex); lastSynced != "" {
+				pathsSyncedRevision = lastSynced
+			}
+		}
 		updateRevisionResult, err := repoClient.UpdateRevisionForPaths(ctx, &apiclient.UpdateRevisionForPathsRequest{
 			Repo:               repo,
 			Revision:           revision,
-			SyncedRevision:     syncedRevision,
+			SyncedRevision:     pathsSyncedRevision,
 			NoRevisionCache:    noRevisionCache,
 			Paths:              path.GetSourceRefreshPaths(app, source),
 			AppLabelKey:        appLabelKey,
```

With the fix, the Go test passes. The fixed config `AutoSyncSkippedFixed.cfg` finds no error. Limit: a refresh of type "compare with recent" uses `status.sync.revision` as the revision, so the early return at `state.go:496` still gives "no changes". The next full refresh finds the change. The open pull request #28908 has the same idea.

## Related issues

- #21902 (13 👍): the same report with an older version, see its result file.
- #27875 (7 👍): this issue.
- PR #28227 (merged, then reverted by #28692) tried to fix this. PR #28908 is open.
