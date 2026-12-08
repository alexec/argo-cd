# "You may need to run `helm dependency build`" in kustomize and in Helm apps

**Severity: Low.** The reporter's kustomize case is not a race. The Helm cases are the spurious error of #18122.

## Summary

#11564 has two kinds of report.

1. The first report, and several comments: kustomize with `helmCharts` that name a local chart which has `dependencies`. kustomize runs `helm template` on the chart folder. Nothing runs `helm dependency build` first. `kustomize build --enable-helm` fails in the same way on a laptop (the reporter says so). Argo CD calls `helm dependency build` only for Helm apps (`repository.go:1360`), never for kustomize. This is a missing feature, not a race.
2. Comments with pure Helm apps (and app-of-apps): this is the message that `helmTemplate` logs when `helm template` runs first and finds no `charts/`, or runs during another request's build. See [18122](18122-helm-template-runs-while-another-request-builds-dependencies.md). A comment in #18122 says that the message "is not necessarily a real error" after a hard refresh: this is correct.

## Location

Commit `7cf2459ed` (the same code as `master` 9ed20acb8).

- `reposerver/repository/repository.go:1503` (`GenerateManifests`, kustomize case): no `helm dependency build`.
- `reposerver/repository/repository.go:1354-1383` (`helmTemplate`): the Helm case.

## Property

For a Helm app, a request that can build its dependencies returns manifests. Model: `HelmBuild.tla` (`HelmBuildRaceFixed.cfg` and the cases in #18122). For kustomize, no model: the cause is a missing call.

## How found

Reading the code of both paths, and `HelmBuild.tla` for the Helm case. I made no Go test for the kustomize case: it would only show that Argo CD does not call Helm.

## Counterexample

Kustomize case: input `kustomization.yaml` with `helmCharts` and a local chart with `dependencies` and no `charts/` folder. Result: kustomize runs `helm template`, which fails with the error. No trace is needed.

## Go test

None for this issue. The Helm case is `TestFV18122TemplateRunsDuringDependencyBuild`.

## Impact

Kustomize: a deterministic failure for this chart layout. Workarounds in the issue: commit the `.tgz` files, or use a config management plugin. Helm: log noise, see #18122.

## Proposed fix

For Helm apps: the diff of [18122](18122-helm-template-runs-while-another-request-builds-dependencies.md). For kustomize: a feature (run `helm dependency build` for local charts of `helmCharts`). This is a design choice for maintainers, so I give no diff. Confidence in the split of the reports: medium (I read the first report and the comments, not all the users' logs).

## Related issues

- #18122 (17 👍), #5107 (29 👍), #8008 (32 👍).
