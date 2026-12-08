# go2lean models: controller sharding

`sharding/sharding.go` has copies of functions of `controller/sharding/sharding.go` (commit 59b359e41), with `//lean:` contracts. Each change from the original is marked `MODEL:`.

```sh
hack/go2lean/check.sh sharding
```

| Function | Expected result | Result file |
|---|---|---|
| `getDefaultShardMappingData` | proved | |
| `generateDefaultShardMappingCM` | fails: `shard == replicas` and `shard < -1` index out of range | [31585](../../../causes/31585-shard-mapping-configmap-panics-when-shard-equals-replicas.md) |
| `staticShard` | fails: a shard equal to the replica count is kept | [31585](../../../causes/31585-static-shard-equal-to-replica-count-is-kept.md) |
| `legacyShard`, `roundRobinShard` | fail: a negative manual shard is used | [31585](../../../causes/31585-negative-cluster-shard-is-managed-by-no-controller.md) |
| `generateDefaultShardMappingCMFixed`, `staticShardFixed`, `legacyShardFixed`, `roundRobinShardFixed` | proved: a possible fix of each bug | |

The proofs are in `lean/Verify/Proofs/Sharding.lean`. The hash path of `legacyShard` and `legacyShardFixed` (`int32(h.Sum32() % uint32(replicas))`) has a proof by hand, because `go_auto` cannot prove the integer conversions. The check takes about 15 seconds when the Lean library is built.
