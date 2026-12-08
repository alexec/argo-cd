# The application controller panics when it makes the shard mapping ConfigMap with a shard that is not valid

**Severity: Medium.** The controller stops at start in a crash loop. Only an incorrect ARGOCD_CONTROLLER_SHARD causes it, and the error is easy to see.

## Summary

`generateDefaultShardMappingCM` makes a slice of `replicas` entries. Then it writes the entry at the index `shard`. The function changes `shard` to 0 only when `shard == -1` or `shard > replicas`. When `shard == replicas`, or when `shard` is less than -1, the index is out of range and the controller panics.

This occurs with dynamic cluster distribution (`ARGOCD_ENABLE_DYNAMIC_CLUSTER_DISTRIBUTION=true`), when the ConfigMap `argocd-app-controller-shard-cm` does not exist, and when `ARGOCD_CONTROLLER_SHARD` is the replica count (for example 3 with 3 replicas) or a negative number other than -1.

## Location

Commit 59b359e41:

- `controller/sharding/sharding.go:431`: `if shard == -1 || shard > replicas {`. The comparison must also catch `shard == replicas` and `shard < -1`.
- `controller/sharding/sharding.go:434`: `shardMappingData[shard].ControllerName = hostname`. This statement panics.
- `controller/sharding/sharding.go:475`: `env.ParseNumFromEnv(common.EnvControllerShard, -1, -math.MaxInt32, math.MaxInt32)`. This accepts all values from -2147483647 to 2147483647.
- `controller/sharding/sharding.go:323`: `GetOrUpdateShardFromConfigMap` changes only -1 to 0, then calls `generateDefaultShardMappingCM`.

## How found

Tool: go2lean v0.3.0. Model: `docs/bugs/models/lean/sharding/sharding.go`, function `generateDefaultShardMappingCM`.

The model is a copy of the index logic. It does not have the ConfigMap, the JSON marshal or the heartbeat time. The contract has the limits that the callers give:

```go
//lean:requires replicas > 1 && replicas <= 2147483647
//lean:requires shard >= -2147483647 && shard <= 2147483647 && shard != -1
//lean:ensures 0 <= result && result < replicas
```

`getDefaultShardMappingData` is proved: its result has `replicas` entries. For `generateDefaultShardMappingCM`, go2lean cannot prove the obligation that the index is in range (the function must not panic). The Lean build shows these conditions:

```text
case vc8
h✝ : ¬(shard.toInt = -1 ∨ replicas.toInt < shard.toInt)
⊢ 0 ≤ shard.toInt
case vc9
h✝ : ¬(shard.toInt = -1 ∨ replicas.toInt < shard.toInt)
⊢ shard.toInt < ↑a✝¹.data.size
```

## Counterexample

- `replicas = 3`, `shard = 3`: `vc9` is false, because `3 < 3` is false.
- `replicas = 3`, `shard = -2`: `vc8` is false.

## Confirmation

The Go test `TestFVShardMappingConfigMapPanics` in `controller/sharding/fv_31585_shard_mapping_configmap_panics_test.go` calls the real functions. Run `go test -tags fv ./controller/sharding/ -run TestFVShardMappingConfigMapPanics -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFVShardMappingConfigMapPanics
=== RUN   TestFVShardMappingConfigMapPanics/generateDefaultShardMappingCM
    fv_31585_shard_mapping_configmap_panics_test.go:24: BUG: replicas=3 shard=3: panic: runtime error: index out of range [3] with length 3
=== RUN   TestFVShardMappingConfigMapPanics/generateDefaultShardMappingCM#01
    fv_31585_shard_mapping_configmap_panics_test.go:24: BUG: replicas=3 shard=-2: panic: runtime error: index out of range [-2]
=== RUN   TestFVShardMappingConfigMapPanics/GetOrUpdateShardFromConfigMap
    fv_31585_shard_mapping_configmap_panics_test.go:40: BUG: GetOrUpdateShardFromConfigMap(replicas=3, shard=3): panic: runtime error: index out of range [3] with length 3
--- FAIL: TestFVShardMappingConfigMapPanics (0.00s)
```

## Impact

The application controller stops with a panic at start. It cannot start until an operator changes `ARGOCD_CONTROLLER_SHARD` or creates the ConfigMap. The other value that is not valid, `shard > replicas`, gets shard 0 and a warning. So the result for a value that is not valid is not the same for all values.

When the ConfigMap exists, `getOrUpdateShardNumberForController` (`sharding.go:357`) does not panic for `shard == replicas`. But it returns shard 3 with 3 replicas, and no cluster has shard 3. See [static-shard-equal-to-replica-count-is-kept.md](31585-static-shard-equal-to-replica-count-is-kept.md) for the same off-by-one comparison in the StatefulSet path.

## Related issue

No issue found. Searches of argoproj/argo-cd: "generateDefaultShardMappingCM panic", "shard index out of range", "ARGOCD_CONTROLLER_SHARD panic".

## How to reproduce

1. Run the application controller as a Deployment with 3 replicas and `ARGOCD_ENABLE_DYNAMIC_CLUSTER_DISTRIBUTION=true`.
2. Set `ARGOCD_CONTROLLER_SHARD=3` on it.
3. Make sure that the ConfigMap `argocd-app-controller-shard-cm` does not exist.
4. Start the controller. It panics with `index out of range [3] with length 3`.

In a unit test, in package `controller/sharding`:

```go
_, _ = generateDefaultShardMappingCM("argocd", "host", 3, 3) // panics
```
