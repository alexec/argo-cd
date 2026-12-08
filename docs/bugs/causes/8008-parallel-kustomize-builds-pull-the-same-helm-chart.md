# Parallel kustomize builds of two overlays pull the same Helm chart into one folder

**Severity: Medium.** Applications that are overlays of one kustomize base with `helmCharts` fail with "archive already exists", or read a partial chart. They go to `Unknown` until the next refresh.

## Summary

Two Applications use two overlays of one base. The base has `helmCharts`. The repo server runs `kustomize build --enable-helm` for both in the same checkout at the same time, because the repo lock allows requests of the same revision to run together. kustomize checks if `base/charts/<chart>` exists. If not, it runs `helm pull --untar` into it. The two builds can both find no folder, and both pull. The second pull fails with "already exists", or a build reads the folder while the other build writes it. Nothing in Argo CD orders the two builds.

## Location

Commit `7cf2459ed` (the same code as `master` 9ed20acb8).

- `reposerver/repository/repository.go:1503` (`GenerateManifests`): `k.Build` runs with no lock that covers `base/charts`.
- `reposerver/repository/lock.go:77` (`Lock`): lets requests of one revision run together.
- `pkg/apis/application/v1alpha1/types.go:333-340` (`AllowsConcurrentProcessing`): true for a kustomize source with no parameters.
- kustomize v5.8.3 `api/internal/builtins/HelmChartInflationGenerator.go:283-301`: check, pull, template.

## Property

Two builds that use one chart folder do not run at the same time. Model: invariants `NoCollision` and `NoPartialRead`.

## How found

`docs/bugs/models/tla/helm/KustomizeHelm.tla` with `KustomizeHelmCollision.cfg` and `KustomizeHelmPartialRead.cfg`.

## Counterexample

`KustomizeHelmCollision.cfg`:

| State | Step | Go code | Result |
|---|---|---|---|
| 2, 3 | Both requests start | `repository.go:1503` | no lock |
| 4, 5 | Both check the chart folder | kustomize `chartExistsLocally` | both find none |
| 6, 7 | Both start `helm pull --untar` | kustomize line 288 | the second fails: "already exists" |

`KustomizeHelmPartialRead.cfg`: request 1 starts the pull; request 2 finds the partial folder and reads it.

## Go test

`reposerver/repository/fv_8008_parallel_kustomize_builds_share_chart_folder_test.go`, test `TestFV8008ParallelKustomizeBuildsShareChartFolder`. It runs `GenerateManifests` for two overlays at once, with a fake `kustomize` that copies the check-then-pull of kustomize v5.8.3. It fails at commit `7cf2459ed`:

```text
Error:      	Should be empty, but was build started during another build in this checkout
Error:      	`kustomize build .../overlays/o2 --enable-helm` failed exit status 1: Error: accumulating resources: Error: charts/dep-1.0.0.tgz already exists
--- FAIL: TestFV8008ParallelKustomizeBuildsShareChartFolder (1.02s)
```

**Limits.** The fake kustomize copies the logic that I read in the kustomize source. I did not run the real kustomize or Helm. The test proves that Argo CD runs the two builds at the same time. Confidence: high.

## Impact

The error shows when two apps of one base refresh together after a new commit or a hard refresh. It goes away at the next refresh, because the chart is then in the folder. Workarounds in #8008: commit the chart, or use a `chartHome` for each version.

## Proposed fix

Take a lock of the checkout around `kustomize build` when the build options have `--enable-helm`.

```diff
diff --git a/reposerver/repository/repository.go b/reposerver/repository/repository.go
index 8e7d57cde..6801ebaa9 100644
--- a/reposerver/repository/repository.go
+++ b/reposerver/repository/repository.go
@@ -137,6 +137,8 @@ type RepoServerInitConstants struct {
 
 var (
 	manifestGenerateLock    = sync.NewKeyLock()
+	kustomizeHelmBuildLock  = sync.NewKeyLock()
+ 	syncedRevisionFetchLock = sync.NewKeyLock()
 )
 
@@ -1500,6 +1530,11 @@ func GenerateManifests(ctx context.Context, appPath, repoRoot, revision string,
 			return nil, fmt.Errorf("could not parse kubernetes version %s: %w", q.ApplicationSource.GetKubeVersionOrDefault(q.KubeVersion), err)
 		}
 		k := kustomize.NewKustomizeApp(repoRoot, appPath, q.Repo.GetGitCreds(gitCredsStore), repoURL, kustomizeBinary, q.Repo.Proxy, q.Repo.NoProxy)
+		if q.KustomizeOptions != nil && strings.Contains(q.KustomizeOptions.BuildOptions, "--enable-helm") {
+			// Two overlays can share one base with helmCharts. Both pull the chart into base/charts.
+			kustomizeHelmBuildLock.Lock(repoRoot)
+			defer kustomizeHelmBuildLock.Unlock(repoRoot)
+		}
 		targetObjs, _, commands, err = k.Build(q.ApplicationSource.Kustomize, q.KustomizeOptions, env, &kustomize.BuildOpts{
 			KubeVersion: kubeVersion,
 			APIVersions: q.ApplicationSource.GetAPIVersionsOrDefault(q.ApiVersions),
```

With the fix, the Go test passes, and the fixed model finds no error (`KustomizeHelmFixed.cfg`). Cost: kustomize builds with `--enable-helm` in one repo run one at a time. A narrower lock (only for a base with `helmCharts`) needs a read of the kustomization files.

## Related issues

- #11564 (33 👍): the first report is kustomize `helmCharts` too, but its cause is different ([result](11564-helm-dependency-error-in-kustomize-and-helm-apps.md)).
