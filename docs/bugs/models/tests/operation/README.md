# Go tests: operation, terminate and refresh

The tests have the build tag `fv`. Each test fails while its bug is there.

```sh
go test -tags fv ./controller/ -run 'TestFV17155|TestFV27875' -v -count=1
go test -tags fv ./server/application/ -run TestFV17155 -v -count=1
```

| Test | File | Result file |
|---|---|---|
| `TestFV17155WriteAfterCompletionLeavesStuckRunning` | `controller/fv_17155_stuck_syncing_after_completion_test.go` | [17155](../../../causes/17155-terminate-fails-no-operation-in-progress.md), [23765](../../../causes/23765-synced-app-shows-syncing.md) |
| `TestFV17155TerminateBeforeControllerStartsOperation` | `server/application/fv_17155_terminate_before_start_test.go` | [17155](../../../causes/17155-terminate-fails-no-operation-in-progress.md) |
| `TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync` | `controller/fv_27875_autosync_skipped_during_sync_test.go` | [27875](../../../causes/27875-autosync-skipped-when-commit-arrives-during-sync.md), [21902](../../../causes/21902-autosync-misses-commit-pushed-during-sync.md) |
