# Go tests: ApplicationSet RollingSync

The tests are in `applicationset/progressivesync/` and `applicationset/controllers/`, with the build tag `fv`. Each test fails while its bug is there.

```sh
go test -tags fv ./applicationset/progressivesync/ ./applicationset/controllers/ -run TestFV -v -count=1
```

| Test | File | Result file |
|---|---|---|
| `TestFV30376SpecOnlyChangeIsNeverSynced` | `applicationset/progressivesync/fv_30376_spec_only_change_test.go` | [30376](../../../causes/30376-rollingsync-spec-only-change-marked-healthy-without-sync.md) |
| `TestFV21502StaleSnapshotRequestsSecondSync` | `applicationset/controllers/fv_21502_stale_snapshot_test.go` | [21502](../../../causes/21502-rollingsync-second-sync-from-stale-status-snapshot.md) |
| `TestFVInvalidMaxUpdateIsIgnored` | `applicationset/progressivesync/fv_31585_invalid_maxupdate_test.go` | [31585](../../../causes/31585-invalid-maxupdate-limits-step-to-one-application.md) |
