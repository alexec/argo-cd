# Go tests: Helm and kustomize in the repo server, and temporary files

The tests have the build tag `fv`. Each test fails while its bug is there. The tests of the repo server use a fake `helm` or `kustomize` script on the `PATH` (no real Helm is needed). The comment on each script names the source file of the real program that it copies.

```sh
go test -tags fv ./reposerver/repository/ ./util/helm/ -run TestFV -v -count=1
(cd gitops-engine && go test -tags fv ./pkg/utils/kube/ -run TestFV -v -count=1)
```

| Test | File | Result file |
|---|---|---|
| `TestFV18122TemplateRunsDuringDependencyBuild` | `reposerver/repository/fv_18122_helm_template_during_dependency_build_test.go` | [18122](../../../causes/18122-helm-template-runs-while-another-request-builds-dependencies.md) |
| `TestFV5107KilledDependencyBuildLeavesFiles` | `reposerver/repository/fv_5107_killed_dependency_build_leaves_files_test.go` | [5107](../../../causes/5107-killed-helm-dependency-build-leaves-files-in-the-checkout.md) |
| `TestFV8008ParallelKustomizeBuildsShareChartFolder` | `reposerver/repository/fv_8008_parallel_kustomize_builds_share_chart_folder_test.go` | [8008](../../../causes/8008-parallel-kustomize-builds-pull-the-same-helm-chart.md) |
| `TestFVExtractChartTempDirLeak` | `util/helm/fv_31585_extract_chart_temp_dir_leak_test.go` | [31585](../../../causes/31585-extract-chart-leaves-a-temporary-folder-after-an-error.md) |
| `TestFV19201ManifestTempFileLeak` | `gitops-engine/pkg/utils/kube/fv_19201_manifest_temp_file_leak_test.go` | [19201](../../../causes/19201-manifest-temp-files-stay-in-dev-shm-after-an-error.md) |

`reposerver/repository/fv_helm_fake_test.go` has the helpers of the first three tests.
