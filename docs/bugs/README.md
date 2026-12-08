# Causes of Argo CD bugs, found with TLA+ and go2lean

This folder has the results of the formal verification work in [#31585](https://github.com/argoproj/argo-cd/issues/31585). Each result file in `causes/` is about one issue. The TLA+ specs, the go2lean models and the method are in `docs/bugs/models/`. Read `docs/bugs/models/README.md` before you start.

```sh
make fv                                        # check all the models (about 1 minute)
go test -tags fv ./controller/sharding/ ./applicationset/... -run TestFV -count=1   # the Go tests of the bugs
```

## Round 1

Commit: 59b359e41. A Go test with the build tag `fv` reproduces each bug on the real code. It fails while the bug is there.

| Bug | Severity | Tool | Go test | Related issue |
|---|---|---|---|---|
| [A RollingSync spec-only change is marked Healthy without a sync](causes/30376-rollingsync-spec-only-change-marked-healthy-without-sync.md) | High | TLA+ | `TestFV30376SpecOnlyChangeIsNeverSynced` | #30376 |
| [Dynamic sharding keeps the replica count from startup after a scale](causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md) | High | TLA+ | `TestFV24520ScaleKeepsStartupReplicas` | #24520 |
| [The shard mapping ConfigMap panics when the shard is equal to the replica count](causes/31585-shard-mapping-configmap-panics-when-shard-equals-replicas.md) | Medium | go2lean | `TestFVShardMappingConfigMapPanics` | none found |
| [A static shard equal to the replica count is kept](causes/31585-static-shard-equal-to-replica-count-is-kept.md) | Medium | go2lean | `TestFVStaticShardEqualToReplicas` | none found |
| [RollingSync requests a second sync from an old status copy](causes/21502-rollingsync-second-sync-from-stale-status-snapshot.md) | Medium | TLA+ | `TestFV21502StaleSnapshotRequestsSecondSync` | symptom in #21502 |
| [A cluster with a negative shard is managed by no controller](causes/31585-negative-cluster-shard-is-managed-by-no-controller.md) | Low | go2lean | `TestFVNegativeClusterShard` | none found |
| [An invalid maxUpdate limits the step to one application](causes/31585-invalid-maxupdate-limits-step-to-one-application.md) | Low | go2lean | `TestFVInvalidMaxUpdateIsIgnored` | none found |
| [A dynamic sharding scale-down gives one shard to two controllers](causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md) | Low | TLA+ | `TestFVScaleDownGivesOneShardToTwoControllers` | none found (related: #30566, #24147) |
