# A controller shard equal to the replica count is kept, so that controller manages no clusters

**Severity: Medium.** The clusters of shard 0 get no reconciliation, with no error. An incorrect shard value or a StatefulSet with spec.ordinals.start: 1 causes it.

## Summary

The shards are 0 to `replicas - 1`. When the application controller runs as a StatefulSet, `GetClusterSharding` gets the shard from `ARGOCD_CONTROLLER_SHARD`, or from the number at the end of the pod host name. It changes the shard to 0 only when `shardNumber > replicasCount`. When the shard is equal to the replica count, the controller keeps it. No cluster has this shard, so the controller manages no clusters.

## Location

Commit 59b359e41:

- `controller/sharding/sharding.go:501`: `if shardNumber > replicasCount {`. The comparison must be `>=`.
- `controller/sharding/sharding.go:495-499`: the shard from `ARGOCD_CONTROLLER_SHARD` or `InferShard()`.
- `controller/sharding/sharding_test.go:856`: the test case "Statefulset multiple replicas" expects shard 3 with 3 replicas. The test records the current behaviour.

## How found

Tool: go2lean v0.3.0. Model: `docs/bugs/models/lean/sharding/sharding.go`, function `staticShard`. The model is a copy of `sharding.go:495-503`, with `enableDynamicClusterDistribution` false and `replicasCount > 1`. The result of `InferShard()` is the parameter `inferred`.

```go
//lean:requires replicasCount > 1 && replicasCount <= 2147483647
//lean:requires shardNumber >= -2147483647 && shardNumber <= 2147483647
//lean:requires inferred >= 0 && inferred <= 2147483647
//lean:ensures 0 <= result && result < replicasCount
```

go2lean cannot prove the contract. The Lean build shows these conditions:

```text
h✝¹ : shardNumber.toInt ≤ replicasCount.toInt
h✝ : 0 ≤ shardNumber.toInt
⊢ shardNumber.toInt < replicasCount.toInt

h✝¹ : inferred.toInt ≤ replicasCount.toInt
h✝ : shardNumber.toInt < 0
⊢ inferred.toInt < replicasCount.toInt
```

## Counterexample

- `replicasCount = 3`, `ARGOCD_CONTROLLER_SHARD = 3`: the result is 3.
- `replicasCount = 3`, no `ARGOCD_CONTROLLER_SHARD`, host name `argocd-application-controller-3`: the result is 3.

The second case occurs in a real cluster. A StatefulSet with `spec.ordinals.start: 1` (Kubernetes 1.27 and later) has the pods `-1`, `-2` and `-3`.

## Confirmation

The Go test `TestFVStaticShardEqualToReplicas` in `controller/sharding/fv_31585_static_shard_equal_to_replicas_test.go` calls the real `GetClusterSharding`. Run `go test -tags fv ./controller/sharding/ -run TestFVStaticShardEqualToReplicas -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFVStaticShardEqualToReplicas
    fv_31585_static_shard_equal_to_replicas_test.go:31: replicas=3, host name ends in -3: shard=3
    fv_31585_static_shard_equal_to_replicas_test.go:33: BUG: shard 3 does not exist (valid shards are 0..2)
--- FAIL: TestFVStaticShardEqualToReplicas (0.00s)
```

## Impact

The controller with shard 3 manages no clusters. No controller has shard 0, so the clusters of shard 0 get no reconciliation. Argo CD shows no error: the only log is for `shard > replicas`, and it does not occur here.

## Related issue

No issue found. Searches of argoproj/argo-cd: "shard number greater than replicas", "controller shard replicas off by one", "startOrdinal".

## How to reproduce

1. Deploy the application controller as a StatefulSet with 3 replicas and `spec.ordinals.start: 1`. Set `ARGOCD_CONTROLLER_REPLICAS=3`.
2. Add some clusters.
3. Look at the shard of each cluster (`argocd admin cluster shards`, or the controller logs).
4. The clusters of shard 0 get no reconciliation. The pod `argocd-application-controller-3` logs that it is shard 3.
