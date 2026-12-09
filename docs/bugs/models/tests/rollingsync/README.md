# Go tests: ApplicationSet RollingSync

The tests are in `applicationset/progressivesync/` and `applicationset/controllers/`, with the build tag `fv`. Each test fails while its bug is there.

```sh
go test -tags fv ./applicationset/progressivesync/ ./applicationset/controllers/ ./controller/ -run 'TestFV30376|TestFV21502|TestFV29840|TestFV29307|TestFV30914|TestFVInvalid' -v -count=1
```

| Test | File | Result file |
|---|---|---|
| `TestFV30376SpecOnlyChangeIsNeverSynced` | `applicationset/progressivesync/fv_30376_spec_only_change_test.go` | [30376](../../../causes/30376-rollingsync-spec-only-change-marked-healthy-without-sync.md) |
| `TestFV21502StaleSnapshotRequestsSecondSync` | `applicationset/controllers/fv_21502_stale_snapshot_test.go` | [21502](../../../causes/21502-rollingsync-second-sync-from-stale-status-snapshot.md) |
| `TestFVInvalidMaxUpdateIsIgnored` | `applicationset/progressivesync/fv_31585_invalid_maxupdate_test.go` | [31585](../../../causes/31585-invalid-maxupdate-limits-step-to-one-application.md) |
| `TestFV29840HealthyIsNeverResetWhenSameRevisionGoesOutOfSync` | `applicationset/progressivesync/fv_29840_healthy_not_reset_test.go` | [29840](../../../causes/29840-rollingsync-healthy-status-has-no-way-back.md) |
| `TestFV29307RollingSyncWritesOperationInDenyWindow` | `applicationset/controllers/fv_29307_deny_window_test.go` | [29307](../../../causes/29307-rollingsync-writes-operation-in-deny-window.md) |
| `TestFV30914NewOperationUsesInitiatorOfPreviousOperation` | `controller/fv_30914_sync_window_initiator_test.go` | [30914](../../../causes/30914-automated-sync-runs-through-a-deny-window.md) |

On master 1b39fe956, `TestFVInvalidMaxUpdateIsIgnored` fails for a different reason: PR #31563 changed the behaviour on purpose (an invalid value admits one application), so the test no longer describes a bug. This round changed its call to `UpdateApplicationSetApplicationStatusProgress` (a new `applications` argument) so that the package builds.
