# Auto-sync applies a commit that does not change the app when the app is OutOfSync

**Severity: Medium.** A user who has many apps in one repository (a monorepo) with auto-sync and no self-heal sees a live change overwritten at the next commit to any path.

## Summary

Auto-sync only starts when the app is OutOfSync. A live change (`kubectl scale`) makes the app OutOfSync. `autoSync` then asks `alreadyAttemptedSync`. When the revision "may have changes", it compares the revision with the one of the last sync. If they differ, it syncs, and it overwrites the live change. `master` has a fix for apps with the annotation `argocd.argoproj.io/manifest-generate-paths`: the repo server tells if a file of the paths changed (`UpdateRevisionForPaths`), and with no change `alreadyAttemptedSync` compares only the sources. The Go test confirms that. Without the annotation, every new revision "may have changes" (`controller/state.go:559`), so the commit is applied. This is the case in the report. The comment of the reporter in 2023 (the annotation had no effect) matches the older code. Today the annotation works.

## Location

Commit `9ed20acb8` of `master`.

- `controller/state.go:551-559` (`evaluateRevisionChanges`): no annotation gives `revision, true`.
- `controller/appcontroller.go:3089` and `3169-3190` (`autoSync`, `alreadyAttemptedSync`): with "may have changes" and a different revision, the sync is not "already attempted".
- `controller/appcontroller.go:3098`: the only skip for the no self-heal case.

## Property

Auto-sync does not act on changes outside the path of the app. In the model: invariant `NoActOutsidePath`.

## How found

`docs/bugs/models/tla/hooks/AutoSyncHooks.tla`. `OutsidePathNoAnnotation.cfg` violates the invariant. `OutsidePathAnnotated.cfg` finds no error (the fix on `master` works).

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Init | `syncedRev = 0` | |
| 2 | `Commit("other")` | a commit outside the app | `rev = 1`, no change of the app |
| 3 | `Drift` | `kubectl scale` | status `OutOfSync` |
| 4 | `StartAuto` | `appcontroller.go:3089`: the revision differs, "may have changes" | `outside = TRUE`: the sync starts |

## Go test

`controller/fv_10679_auto_sync_acts_on_commit_outside_app_test.go`, test `TestFV10679AutoSyncActsOnCommitOutsideApp`. The subtest with the annotation passes (control). The subtest without it fails at commit `7cf2459ed`:

```text
=== RUN   TestFV10679AutoSyncActsOnCommitOutsideApp
=== RUN   TestFV10679AutoSyncActsOnCommitOutsideApp/with_manifest-generate-paths
    fv_10679_auto_sync_acts_on_commit_outside_app_test.go:74: annotated=true: revisionsMayHaveChanges=false, status revision bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
```

## Impact

Without the annotation, with auto-sync and no self-heal, one live change survives only until the next commit to the repository. Workaround: set `argocd.argoproj.io/manifest-generate-paths` on the app, or turn off auto-sync.

## Proposed fix

Without the annotation, compare the manifests of the new revision with the ones of the last synced revision. If they are the same, the revision has no changes. A path rule that uses `spec.source.path` as default would miss files outside the path (remote bases, value files), so the content check is safer. The cost is one more `GenerateManifest` for each new revision (the repo server caches the old one). The diff is the `state.go` part of the diff in [9830](9830-hook-does-not-run-on-auto-sync.md) (it also holds the hook changes).

With the fix, the Go test passes (both subtests), and `FixedAutoSync.cfg` finds no error. Same notes on existing tests as in 9830. Multi-source apps are not covered by the diff.

## Related issues

- #9830 (43 👍): the same signal gives the hook trigger.
- #27875: other issue on auto-sync and `manifest-generate-paths` (another group).
