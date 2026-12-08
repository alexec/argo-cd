# TLA+ models: Helm and kustomize in the repo server, and temporary files

Each spec models one mechanism, at commit 7cf2459ed. The files that it models are the same on `master` (9ed20acb8). The comments in each spec give the Go file and line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/helm
```

| Spec | Config | Expected result |
|---|---|---|
| `HelmBuild.tla` | `HelmBuildRace.cfg` | `NoTemplateDuringBuild` violated ([18122](../../../causes/18122-helm-template-runs-while-another-request-builds-dependencies.md)) |
| | `HelmBuildRaceFixed.cfg` | no error (`FixRW`) |
| | `HelmBuildKillHelm3.cfg` | `NoBlockedByLeftover` violated (Helm 3 with the fixed name `tmpcharts`; [5107](../../../causes/5107-killed-helm-dependency-build-leaves-files-in-the-checkout.md)) |
| | `HelmBuildKillHelm3Fixed.cfg` | no error (`FixCleanup`) |
| | `HelmBuildKillHelm4.cfg` | `NoLeftover` violated (Helm 4.3.3, `tmpcharts-<pid>`; same result file) |
| | `HelmBuildKillHelm4Fixed.cfg` | no error (`FixCleanup`) |
| `KustomizeHelm.tla` | `KustomizeHelmCollision.cfg` | `NoCollision` violated ([8008](../../../causes/8008-parallel-kustomize-builds-pull-the-same-helm-chart.md)) |
| | `KustomizeHelmPartialRead.cfg` | `NoPartialRead` violated (same result file) |
| | `KustomizeHelmFixed.cfg` | no error (`FixLock`) |
| `ChartExtract.tla` | `ChartExtractArchive.cfg` | no error: the archive is never partial |
| | `ChartExtractLeak.cfg` | `NoLeak` violated ([31585](../../../causes/31585-extract-chart-leaves-a-temporary-folder-after-an-error.md)) |
| | `ChartExtractLeakFixed.cfg` | no error (`FixCleanup`) |
| `ManifestTemp.tla` | `ManifestTempLeak.cfg` | `NoLeak` violated ([19201](../../../causes/19201-manifest-temp-files-stay-in-dev-shm-after-an-error.md)) |
| | `ManifestTempLeakFixed.cfg` | no error (`FixDelete`) |
| `RepoLock.tla` | `RepoLockOneRevision.cfg` | no error: all holders use one revision |
| | `RepoLockNoStaleFiles.cfg` | no error: a new revision cleans the checkout |
| | `RepoLockEmptyRevision.cfg` | `OneRevision` violated for the revision `""`, which no caller passes (latent) |

Each config takes less than 10 seconds.
