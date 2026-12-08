# `helm template` runs while another request builds the dependencies of the same chart

**Severity: Low.** Users of Helm apps with dependencies see the error "You may need to run `helm dependency build`" in the logs of the repo server, and in some cases in a failed refresh. The final result of the request is correct in the model and in the test.

## Summary

`helmTemplate` runs `helm template` with no lock. When the dependencies are missing, it calls `runHelmBuild`, which runs `helm dependency build` under a lock of the app path. A second request for the same path does not use this lock for its first `helm template`. It can start while the first request builds. The chart folder `charts/` is partial at that time, so the second `helm template` fails with "found in Chart.yaml, but missing in charts/ directory". The code then calls `runHelmBuild`, waits for the lock, sees the marker file, and runs `helm template` again, which works. The error is real, but the code recovers. The order `template`, `repo add`, `dependency build` that #18122 reports is by design: `template` runs first to find out if a build is needed.

## Location

Commit `7cf2459ed` (`util/helm`, `reposerver/repository/lock.go` and these functions are the same on `master` 9ed20acb8).

- `reposerver/repository/repository.go:1354` (`helmTemplate`): `h.Template` runs with no lock.
- `reposerver/repository/repository.go:1188-1207` (`runHelmBuild`): the lock `manifestGenerateLock(appPath)` covers only the build, not the templates of other requests.
- `reposerver/repository/repository.go:1383` (`helmTemplate`): the second `h.Template` after the build.
- `util/helm/cmd.go:355` (`dependencyBuild`): `helm dependency build` writes `charts/` file by file (Helm 4.3.3 `pkg/downloader/manager.go:375-433`).

## Property

No `helm template` runs in a chart folder while `helm dependency build` runs in it. Model: invariant `NoTemplateDuringBuild`.

## How found

`docs/bugs/models/tla/helm/HelmBuild.tla` with `HelmBuildRace.cfg`. The repo lock (`RepoLock.tla`, `RepoLockOneRevision.cfg`) does not prevent it: it lets requests of the same revision run together.

## Counterexample

TLC found this trace (2 requests):

| State | Step | Go code | Result |
|---|---|---|---|
| 2, 3 | Both requests start `helm template` | `repository.go:1354` | `charts` is absent: both will fail with "missing" |
| 4 to 6 | Request 1 fails, takes the lock, finds no marker | `repository.go:1360`, `1189`, `1196` | request 1 goes to build |
| 7 | Request 1 starts `helm dependency build` | `repository.go:1203` | `charts` is partial. A `helm template` of request 2 runs now: the invariant is violated |

## Go test

`reposerver/repository/fv_18122_helm_template_during_dependency_build_test.go`, test `TestFV18122TemplateRunsDuringDependencyBuild`. It uses a fake `helm` script that copies the behaviour of Helm 4 for a missing dependency. It fails at commit `7cf2459ed`:

```text
Error:      	Should be empty, but was template started during build
Messages:   	helm template must not run while helm dependency build runs in the same path
--- FAIL: TestFV18122TemplateRunsDuringDependencyBuild (1.02s)
```

Both requests return no error in the test. Only the overlap is the failure.

## Impact

A log line at error level, and one more `helm template` run for the second request. It happens when many apps share a chart path, after a new revision or a hard refresh (the first run in a new checkout). #11564 and #18122 report this message from pure Helm apps. A user can see a failed refresh only if the error is not the missing-dependency error (see the limits). No workaround is needed for the final result.

**Limits.** The model and the test show a spurious error, not a wrong final result. I did not find a path in this code where the final result is wrong. The report "the error stays" in #11564 is more probably about kustomize (see [11564](11564-helm-dependency-error-in-kustomize-and-helm-apps.md)). A request that waits for the lock (`runHelmBuild`) does not stop when its own context ends: this is not changed here.

## Proposed fix

Use a read-write lock for each app path. `helm template` takes the read lock. `runHelmBuild` takes the write lock. A template then waits for a running build, and does not fail.

```diff
diff --git a/reposerver/repository/repository.go b/reposerver/repository/repository.go
index 8e7d57cde..6801ebaa9 100644
--- a/reposerver/repository/repository.go
+++ b/reposerver/repository/repository.go
@@ -137,6 +137,8 @@ type RepoServerInitConstants struct {
 
 var (
 	manifestGenerateLock    = sync.NewKeyLock()
++	helmBuildLocks          gosync.Map // appPath -> *gosync.RWMutex
 	syncedRevisionFetchLock = sync.NewKeyLock()
 )
 
@@ -1186,8 +1188,10 @@ func sanitizeRepoName(repoName string) string {
 // Multiple goroutines might process same helm app in one repo concurrently when repo server process multiple
 // manifest generation requests of the same commit.
 func runHelmBuild(ctx context.Context, appPath string, h helm.Helm) error {
-	manifestGenerateLock.Lock(appPath)
-	defer manifestGenerateLock.Unlock(appPath)
+	// The write lock keeps `helm template` of the same path from running during the build.
+	lock := helmBuildLock(appPath)
+	lock.Lock()
+	defer lock.Unlock()
 
 	// the `helm dependency build` is potentially a time-consuming 1~2 seconds,
 	// a marker file is used to check if command already run to avoid running it again unnecessarily
@@ -1202,11 +1206,32 @@ func runHelmBuild(ctx context.Context, appPath string, h helm.Helm) error {
 
 	err = h.DependencyBuild(ctx)
 	if err != nil {
+		// A build that was killed leaves its temporary folder (tmpcharts, tmpcharts-<pid>).
+		removeHelmBuildLeftovers(appPath)
 		return fmt.Errorf("error building helm chart dependencies: %w", err)
 	}
 	return os.WriteFile(markerFile, []byte("marker"), 0o644)
 }
 
+// helmBuildLock returns the lock that orders `helm template` (read) and
+// `helm dependency build` (write) in one chart folder.
+func helmBuildLock(appPath string) *gosync.RWMutex {
+	l, _ := helmBuildLocks.LoadOrStore(appPath, &gosync.RWMutex{})
+	return l.(*gosync.RWMutex)
+}
+
+// removeHelmBuildLeftovers deletes the temporary folders of `helm dependency build`.
+// The caller holds the write lock of appPath, so no other build runs in it.
+func removeHelmBuildLeftovers(appPath string) {
+	matches, err := filepath.Glob(filepath.Join(appPath, "tmpcharts*"))
+	if err != nil {
+		return
+	}
+	for _, m := range matches {
+		_ = os.RemoveAll(m)
+	}
+}
+
 func isSourcePermitted(url string, repos []string) bool {
 	p := v1alpha1.AppProject{Spec: v1alpha1.AppProjectSpec{SourceRepos: repos}}
 	return p.IsSourcePermitted(v1alpha1.ApplicationSource{RepoURL: url})
@@ -1351,7 +1376,10 @@ func helmTemplate(ctx context.Context, appPath string, repoRoot string, env *v1a
 
 	defer h.Dispose()
 
+	buildLock := helmBuildLock(appPath)
+	buildLock.RLock()
 	out, command, err := h.Template(templateOpts)
+	buildLock.RUnlock()
 	if err != nil {
 		if !helm.IsMissingDependencyErr(err) {
 			return nil, "", redactPathsInError(err, templateOpts.ExtraValues, gitRepoPaths, ociPaths)
@@ -1380,7 +1408,9 @@ func helmTemplate(ctx context.Context, appPath string, repoRoot string, env *v1a
 			return nil, "", redactPathsInError(err, templateOpts.ExtraValues, gitRepoPaths, ociPaths)
 		}
 
+		buildLock.RLock()
 		out, command, err = h.Template(templateOpts)
+		buildLock.RUnlock()
 		if err != nil {
 			return nil, "", redactPathsInError(err, templateOpts.ExtraValues, gitRepoPaths, ociPaths)
 		}
```

With the fix, the Go test passes, and the fixed model finds no error (`HelmBuildRaceFixed.cfg`). The map of locks grows by one entry for each app path. `manifestGenerateLock` is not used after this change: delete it.

## Related issues

- #11564 (33 👍): reports the same message. See its result file.
- #5107 (29 👍): a killed build leaves files ([result](5107-killed-helm-dependency-build-leaves-files-in-the-checkout.md)).
