# TLA+ model of dynamic cluster distribution (application controller)

`ShardingDynamic.tla` models the shard mapping ConfigMap, the heartbeat in `readinessHealthCheck`, controller pods that start and stop, and changes of `spec.replicas`, at commit 59b359e41. See the comments in the file for the Go line of each step.

```sh
hack/tla/check.sh docs/bugs/models/tla/sharding
```

| Config | Invariant | Expected result |
|---|---|---|
| `ShardingScaleUp.cfg` | `SettledExactlyOneOwner` | violated ([24520](../../../causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md)) |
| `ShardingScaleDown.cfg` | `SettledExactlyOneOwner` | violated (the same bug) |
| `ShardingScaleFixed.cfg` | `SettledExactlyOneOwner` | no error (`FixReplicas` on) |
| `ShardingScaleFixedDown.cfg` | `SettledExactlyOneOwner` | no error (`FixReplicas` on) |
| `ShardingTransient.cfg` | `AtMostOneOwner` | violated ([31585](../../../causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md)) |

Each config takes less than 3 seconds.
