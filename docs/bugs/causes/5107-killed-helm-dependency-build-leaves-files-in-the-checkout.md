# A killed `helm dependency build` leaves files in the checkout

**Severity: Low.** With the Helm that Argo CD ships now (4.3.3), the files stay but do not block the next build. With Helm 3 (up to 3.14), the files block every later build of the chart until the checkout is cleaned.

## Summary

#5107 reports that `helm dependency build` fails for ever with "cannot rename charts to tmpcharts: file exists". Helm 3 used the fixed folder name `tmpcharts` in the chart folder. A build that dies (timeout, SIGKILL, out of memory) leaves it, and the next build fails. Argo CD does not delete it. The marker file is not written after a failure, so every request runs the failing build again. The repo server cleans the checkout only when the revision changes. Helm 4.3.3 uses `tmpcharts-<pid>` (`pkg/downloader/manager.go:254`), so a leftover does not block a new build. The leftover folder still stays in the checkout. Argo CD supports only Helm 4 now (`util/helm/cmd.go:36-44`), but users can install another `helm` binary.

## Location

Commit `7cf2459ed` (the same code as `master` 9ed20acb8).

- `reposerver/repository/repository.go:1203-1205` (`runHelmBuild`): on an error, it returns and does not look at the chart folder.
- `reposerver/repository/lock.go:60-66` (`Lock`): `clean` is true only for a non-concurrent run or a new revision.
- `util/helm/cmd.go:355` (`dependencyBuild`): runs the build with the exec timeout (`util/exec/exec.go:47`, 90 s by default).

## Property

When a build fails, no temporary file of the build stays in the chart folder, and a failed build does not block the next one. Model: invariants `NoLeftover` and `NoBlockedByLeftover`.

## How found

`docs/bugs/models/tla/helm/HelmBuild.tla`. `HelmBuildKillHelm3.cfg` (fixed name): `NoBlockedByLeftover` is violated. `HelmBuildKillHelm4.cfg` (Helm 4.3.3): `NoLeftover` is violated.

## Counterexample

`HelmBuildKillHelm3.cfg`:

| State | Step | Go code | Result |
|---|---|---|---|
| 2 to 5 | Request 1: template fails, lock, no marker | `repository.go:1354-1196` | build needed |
| 6, 7 | Request 2 starts a template. Request 1 starts the build | `repository.go:1203` | `charts` is partial |
| 8 | The build process dies (`Kill`) | `util/exec/exec.go` timeout | `tmpcharts` stays, no marker |
| 9 to 12 | Request 2 takes the lock and starts a build | `repository.go:1203` | the build fails because `tmpcharts` exists: `blocked` |

`HelmBuildKillHelm4.cfg` ends with `tmpLeft = TRUE` when all requests are done.

## Go test

`reposerver/repository/fv_5107_killed_dependency_build_leaves_files_test.go`, test `TestFV5107KilledDependencyBuildLeavesFiles`. The fake `helm` makes `tmpcharts-<pid>` and kills itself with SIGKILL. It fails at commit `7cf2459ed`:

```text
extra elements in list B: "tmpcharts-295709"
Messages:   	a failed dependency build must not leave files in the chart folder
--- FAIL: TestFV5107KilledDependencyBuildLeavesFiles (0.01s)
```

**Limits.** The test shows the leftover, which is the Argo CD part. I did not run a real Helm 3. That a Helm 3 build fails with a fixed `tmpcharts` folder comes from the Helm 3.4.2 to 3.14.0 source and from the error text in #5107. It cannot happen with Helm 4.3.3 as far as the source shows. Confidence: high for the leftover, medium for the block with Helm 3.

## Impact

With Helm 4: small folders (the downloaded charts) stay in the checkout until the revision changes. With Helm 3: Applications of that chart stay in `Unknown` with the error of #5107, until the next new revision or a restart of the repo server. Workaround: delete the folder in the repo server pod.

## Proposed fix

Delete `tmpcharts*` in the chart folder when the build fails. The write lock of the path is held, so no other build runs there.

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

The same diff has the fix of #18122. With the fix, the Go test passes, and the fixed models find no error (`HelmBuildKillHelm3Fixed.cfg`, `HelmBuildKillHelm4Fixed.cfg`). Risk: a user could commit a folder named `tmpcharts` in the chart. The glob would delete it from the checkout (not from git).

## Related issues

- #18122 (17 👍): the lock and the template overlap ([result](18122-helm-template-runs-while-another-request-builds-dependencies.md)).
- #11564 (33 👍).
