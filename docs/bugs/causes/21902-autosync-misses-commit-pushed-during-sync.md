# Auto-sync does not sync a commit that was pushed during a sync

**Severity: Medium.** With the `manifest-generate-paths` annotation, the app stays OutOfSync (same cause as #27875). Without the annotation, the model finds no lost commit on `master`. The sync waits for the next periodic refresh.

## Summary

The reporter (version 2.13.1) has no annotation in the report. On `master` the code has two parts that matter. (1) With the annotation, the cause is the one in `docs/bugs/causes/27875-autosync-skipped-when-commit-arrives-during-sync.md`. (2) Without the annotation, `evaluateRevisionChanges` always returns "may have changes", and `alreadyAttemptedSync` compares the synced revision with the new one, so auto-sync starts. A comment on #21902 says that a lost refresh request (#30195, merged) was the cause on old versions, and that the post-sync refresh of an automated sync does not resolve the revision again (#26278). So a commit that the repo cache does not show yet is found at the next periodic refresh (about 3 minutes), not at once.

## Location

Commit `9ed20acb8`.

- With the annotation: the lines of the result file of #27875.
- `controller/appcontroller.go:1795-1810` (`processRequestedAppOperation`): an automated operation requests `CompareWithLatest`, not `CompareWithLatestForceResolve`.

## Property

`CatchesUp` / `NoStuckOutOfSync`.

## How found

`docs/bugs/models/tla/operation/OperationRefresh.tla`: `AutoSyncNoPaths.cfg` (no annotation, expected: no error, the commit is synced), `AutoSyncSkipped.cfg` (annotation, violation). The model has no repo cache, so it cannot show the delay of up to the poll interval.

## Counterexample

See #27875 (`AutoSyncSkipped.cfg`). With no annotation, TLC finds no error.

## Go test

`TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync` covers the annotation case. I wrote no test for the case without annotation: I could not make the bug happen on `master`. I did not test with a real repo server, so I cannot say that the old report is fixed. Confidence: high that the annotation case is the same cause; low (no reproduction) for the case without annotation.

## Impact

See #27875. Without the annotation, the delay is at most the refresh period.

## Proposed fix

The fix of #27875.

## Related issues

- #27875 (7 👍): the same cause, with a clear reproduction.
- #30195 (merged): lost refresh request on write-back.
