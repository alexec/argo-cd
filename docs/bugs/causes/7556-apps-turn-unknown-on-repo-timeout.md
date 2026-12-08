# Apps turn Unknown after a repo-server timeout: mostly fixed on master; the grace period is shared by apps with the same name

**Severity: Low.** On master, a short repo error no longer sets the status to Unknown. One case remains: apps with the same name in different namespaces share the grace state.

## Summary

#7556 reports apps that go to Unknown with `context deadline exceeded` from `GenerateManifest` and then return to Synced. The log is from the repo server: the request ended after 15 seconds. 15 seconds is the default of `ARGOCD_GIT_REQUEST_TIMEOUT` (`util/git/client.go:334`). So a slow Git host causes the error. The cluster cache is not involved: its errors have another text (`failed to sync cluster`), and they are not on the `GenerateManifest` path. The comments on the issue agree (a Git host problem).

At the time of the issue (v2.0.3), each failed manifest generation set the status to Unknown. This was fixed by #16085: the first error, and each error in the grace period (3 minutes by default, `--repo-error-grace-period-seconds`), is ignored (`controller/state.go:750-767`, `controller/appcontroller.go:2338`). The status is Unknown only if the errors last longer than the grace period, or for a hard refresh. A success removes the entry. So the flapping of the report cannot happen on master for errors that last less than the grace period. Step 1 of the method: the bug as reported is **not possible any more** in this form, except for the case below.

The remaining case: the grace entry is keyed by `app.Name` (`controller/state.go:752`, `:761`, `:766`). Apps in any namespace can have the same name in two namespaces. They share one entry. Then:

- App A fails for longer than the grace period. App B (same name, other namespace) has its first error. B goes to Unknown at once, with no grace period.
- App B succeeds. This removes the entry of app A, so app A gets a new grace period at each of its errors. A persistent error of A is hidden.

## Location

Commit `9ed20acb8` of `master`. The files are the same on this branch.

- `controller/state.go:750-767` (`CompareAppState`): `repoErrorCache.Load/Store/Delete(app.Name)`.

## Property

The grace state of one app does not depend on any other app (`UnknownNeedsOwnLongFailure` in the model): an app becomes Unknown only after its own errors lasted longer than the grace period.

## How found

`docs/bugs/models/tla/cache/RepoErrorGrace.tla` with `GraceSharedKey.cfg` (key = name: the property fails) and `GraceSharedKeyFixed.cfg` (key = namespace/name: no error). The model has 2 apps with one name, the shared entry, the grace period, success and failure.

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 2 | A fails | first error of A: `Store(app.Name)` | entry = fresh |
| 3 | time passes | the grace period ends | entry = old |
| 4 | B fails (first error of B) | `Load(app.Name)` finds the entry of A | B = Unknown at once |

## Go test

`controller/fv_7556_repo_error_grace_key_test.go`, test `TestFV7556RepoErrorGracePeriodSharedByNamespaces`. It fails at commit `9ed20acb8`:

```text
=== RUN   TestFV7556RepoErrorGracePeriodSharedByNamespaces
    fv_7556_repo_error_grace_key_test.go:47: 
        	Error Trace:	/home/agents/argo-cd/.agents/worktrees/group-cluster-cache-other/controller/fv_7556_repo_error_grace_key_test.go:47
        	Error:      	Expected error with "failed to get repo objects" in chain but got nil.
        	Test:       	TestFV7556RepoErrorGracePeriodSharedByNamespaces
        	Messages:   	BUG: the first repo error of app B was not ignored (status Unknown): app B used the grace state of app A
--- FAIL: TestFV7556RepoErrorGracePeriodSharedByNamespaces (0.44s)
FAIL
FAIL	github.com/argoproj/argo-cd/v3/controller	0.518s
FAIL
```

Run: `go test -tags fv ./controller/ -run TestFV7556 -count=1 -v`

## Impact

Rare: only for apps with the same name in different namespaces (apps in any namespace). It gives a wrong Unknown for one app, or a hidden error for another. It does not explain the original report. For a user who sees #7556 on a recent version: look for `git fetch` timeouts and raise `ARGOCD_GIT_REQUEST_TIMEOUT` and `ARGOCD_EXEC_TIMEOUT` of the repo server, or raise the grace period of the controller. A hard refresh still sets Unknown on the first error by design.

Confidence: high for the bug in the shared key (test). High that the original report is a repo-server timeout and is mitigated on master. I did not find a bug in the cluster cache for this issue.

## Proposed fix

Use the qualified name as the key.

```diff
diff --git a/controller/state.go b/controller/state.go
index 1a075df2f..597f74306 100644
--- a/controller/state.go
+++ b/controller/state.go
@@ -749,7 +749,7 @@ func (m *appStateManager) CompareAppState(ctx context.Context, app *v1alpha1.App
 			targetObjs = make([]*unstructured.Unstructured, 0)
 			msg := "Failed to load target state: " + err.Error()
 			conditions = append(conditions, v1alpha1.ApplicationCondition{Type: v1alpha1.ApplicationConditionComparisonError, Message: msg, LastTransitionTime: &now})
-			if firstSeen, ok := m.repoErrorCache.Load(app.Name); ok {
+			if firstSeen, ok := m.repoErrorCache.Load(app.QualifiedName()); ok {
 				if time.Since(firstSeen.(time.Time)) <= m.repoErrorGracePeriod && !noRevisionCache {
 					// if first seen is less than grace period and it's not a Level 3 comparison,
 					// ignore error and short circuit
@@ -758,12 +758,12 @@ func (m *appStateManager) CompareAppState(ctx context.Context, app *v1alpha1.App
 				}
 			} else if !noRevisionCache {
 				logCtx.Debugf("Ignoring repo error %v, new occurrence", err.Error())
-				m.repoErrorCache.Store(app.Name, time.Now())
+				m.repoErrorCache.Store(app.QualifiedName(), time.Now())
 				return nil, ErrCompareStateRepo
 			}
 			failedToLoadObjs = true
 		} else {
-			m.repoErrorCache.Delete(app.Name)
+			m.repoErrorCache.Delete(app.QualifiedName())
 		}
 	} else {
 		// Prevent applying local manifests for now when source integrity is enforced
```

With the fix, the Go test passes, and `TestCompareAppStateRepoError` passes. `GraceSharedKeyFixed.cfg` finds no error. The Go test backdates all entries, so it does not depend on the key format.

## Related issues

- #7556 (33 👍): this file.
- #16085: added the grace period.
