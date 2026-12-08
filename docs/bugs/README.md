# Bugs found with TLA+ and go2lean

Commit: 59b359e41. Each bug has one file. A scratch Go test confirms each bug: the test fails on the real code. The tests are in `models/tests/`.

| Bug | Severity | Tool | Related issue |
|---|---|---|---|
| [A RollingSync spec-only change is marked Healthy without a sync](rollingsync-spec-only-change-marked-healthy-without-sync.md) | High | TLA+ | #30376 |
| [Dynamic sharding keeps the replica count from startup after a scale](dynamic-sharding-keeps-startup-replica-count-after-scale.md) | High | TLA+ | #24520 |
| [The shard mapping ConfigMap panics when the shard is equal to the replica count](shard-mapping-configmap-panics-when-shard-equals-replicas.md) | Medium | go2lean | none found |
| [A static shard equal to the replica count is kept](static-shard-equal-to-replica-count-is-kept.md) | Medium | go2lean | none found |
| [RollingSync requests a second sync from an old status copy](rollingsync-second-sync-from-stale-status-snapshot.md) | Medium | TLA+ | symptom in #21502 |
| [A cluster with a negative shard is managed by no controller](negative-cluster-shard-is-managed-by-no-controller.md) | Low | go2lean | none found |
| [An invalid maxUpdate limits the step to one application](invalid-maxupdate-limits-step-to-one-application.md) | Low | go2lean | none found |
| [A dynamic sharding scale-down gives one shard to two controllers](dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md) | Low | TLA+ | none found (related: #30566, #24147) |

## Models

- `models/tla/`: `RollingSync.tla` and `ShardingDynamic.tla`, with a config for each bug. See `README-rollingsync.md` and `README-sharding.md`.
- `models/lean/`: copies of the Go functions with `//lean:` contracts for go2lean. See `README.md` there.
- `models/tests/`: the scratch Go tests.
