# Go tests: sync hooks and auto-sync

The tests have the build tag `fv`. Each test fails while its bug is there.

```sh
(cd gitops-engine && go test -tags fv ./pkg/sync/ -run TestFV -v -count=1)
go test -tags fv ./controller/ -run TestFV -v -count=1
```

The first compile of `./controller/` takes about 2.5 minutes on a machine with 4 CPUs.

| Test | File | Result file |
|---|---|---|
| `TestFV9830HookChangeDoesNotStartAutoSync` | `controller/fv_9830_hook_change_does_not_start_auto_sync_test.go` | [9830](../../../causes/9830-hook-does-not-run-on-auto-sync.md) |
| `TestFV9830SelfHealSyncSkipsHooks` | `controller/fv_9830_self_heal_sync_skips_hooks_test.go` | [9830](../../../causes/9830-hook-does-not-run-on-auto-sync.md) |
| `TestFV10679AutoSyncActsOnCommitOutsideApp` | `controller/fv_10679_auto_sync_acts_on_commit_outside_app_test.go` | [10679](../../../causes/10679-auto-sync-applies-new-commit-when-app-is-out-of-sync.md) |
| `TestFV3837PassiveHookDeletedByDefaultPolicy` | `gitops-engine/pkg/sync/fv_3837_passive_hook_deleted_by_default_policy_test.go` | [3837](../../../causes/3837-presync-hook-resources-are-deleted-and-recreated-on-every-sync.md) |
| `TestFV3846PVCHookDeletionNeverCompletes` | `gitops-engine/pkg/sync/fv_3846_pvc_hook_deletion_never_completes_test.go` | [3846](../../../causes/3846-pvc-hook-is-deleted-and-the-sync-never-ends.md) |
| `TestFV13429HookDeletedBeforeFailedCreate` | `gitops-engine/pkg/sync/fv_13429_hook_deleted_before_failed_create_test.go` | [13429](../../../causes/13429-hook-resource-is-deleted-and-the-sync-ends-without-it.md) |

`gitops-engine/pkg/sync/fv_hooks_helper_test.go` has the hook builders of the 3 tests of `gitops-engine`.
