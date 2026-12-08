# TLA+ model of dynamic cluster distribution (application controller)

`ShardingDynamic.tla` models the shard mapping ConfigMap, the heartbeat in `readinessHealthCheck`, controller pods that start and stop, and changes of `spec.replicas`, at commit 59b359e41. See the comments in the file for the Go line of each step.

| Config | Invariant | Expected result |
|---|---|---|
| `ShardingScaleUp.cfg` | `SettledExactlyOneOwner` | violated (`dynamic-sharding-keeps-startup-replica-count-after-scale.md`) |
| `ShardingScaleDown.cfg` | `SettledExactlyOneOwner` | violated (same bug) |
| `ShardingScaleFixed.cfg` | `SettledExactlyOneOwner` | no error (`FixReplicas` on) |
| `ShardingScaleFixedDown.cfg` | `SettledExactlyOneOwner` | no error (`FixReplicas` on) |
| `ShardingTransient.cfg` | `AtMostOneOwner` | violated (`dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md`) |

Run all the configs, or some of them (needs Docker and `~/.cache/tla-tools/tla2tools.jar`):

```sh
docs/bugs/models/tla/run-sharding.sh
docs/bugs/models/tla/run-sharding.sh ShardingScaleUp
```
