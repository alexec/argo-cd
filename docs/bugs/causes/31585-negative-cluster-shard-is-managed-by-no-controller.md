# A cluster with a negative shard in its secret is managed by no controller

**Severity: Low.** Only an incorrect shard value in a cluster secret causes it. But then no controller manages the cluster, and no error shows.

## Summary

A cluster secret can set the field `shard` to select the controller shard. The code uses the value when it is less than the replica count: `int(*c.Shard) < replicas`. It does not check that the value is 0 or more. A negative value, for example `shard: "-1"`, passes the check. No controller has a negative shard, so no controller manages the cluster, and Argo CD shows no error.

The code comment says that the manual shard is used only when it is valid, and "otherwise it is the default calculated value".

## Location

Commit 59b359e41:

- `util/db/cluster.go:482-485`: `strconv.Atoi` parses the field. A negative number is accepted.
- `controller/sharding/cache.go:186`: `if requestedShard < sharding.Replicas {`. This is the path that the controller uses (`updateDistribution`).
- `controller/sharding/sharding.go:118`: `LegacyDistributionFunction`.
- `controller/sharding/sharding.go:149`: `RoundRobinDistributionFunction`.
- `controller/sharding/sharding.go:180`: `ConsistentHashingWithBoundedLoadsDistributionFunction`.
- `controller/sharding/sharding.go:70`: `GetClusterFilter`.

## How found

Tool: go2lean v0.3.0. Model: `docs/bugs/models/lean/sharding/sharding.go`, functions `legacyShard` and `roundRobinShard`. The model is a copy of the distribution function for one cluster. `c == nil`, `c.Shard != nil`, `c.ID == ""` and the FNV hash are parameters. The contract comes from the code comment: each cluster gets a shard from 0 to `replicas - 1`.

```go
//lean:requires replicas > 0 && replicas <= 2147483647
//lean:requires hash >= 0 && hash <= 4294967295
//lean:ensures 0 <= result && result < replicas
```

go2lean cannot prove the contract. For both functions, the Lean build shows this condition:

```text
h✝¹ : hasShard = true ∧ shard.toInt < replicas.toInt
⊢ 0 ≤ shard.toInt
```

All the other conditions are proved. For the hash path of `legacyShard` (`int32(h.Sum32() % uint32(replicas))`), the proof is by hand in `docs/bugs/models/lean/sharding/lean/Verify/Proofs/Sharding.lean`: when `replicas` is from 1 to 2147483647, the result is from 0 to `replicas - 1`. So this condition is the only failure.

## Counterexample

`replicas = 2`, the cluster secret has `shard: "-1"`. All three distribution functions return -1. The cache sets the cluster shard to -1.

## Confirmation

The Go test `TestFVNegativeClusterShard` in `controller/sharding/fv_31585_negative_cluster_shard_test.go` calls the real distribution functions and the real `ClusterSharding` cache. Run `go test -tags fv ./controller/sharding/ -run TestFVNegativeClusterShard -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFVNegativeClusterShard
=== RUN   TestFVNegativeClusterShard/DistributionFunction
    fv_31585_negative_cluster_shard_test.go:29: legacy: replicas=2, cluster shard=-1: assigned shard -1
    fv_31585_negative_cluster_shard_test.go:31: BUG: legacy: cluster with shard -1 is assigned to shard -1, which no controller processes
    fv_31585_negative_cluster_shard_test.go:29: round-robin: replicas=2, cluster shard=-1: assigned shard -1
    fv_31585_negative_cluster_shard_test.go:31: BUG: round-robin: cluster with shard -1 is assigned to shard -1, which no controller processes
    fv_31585_negative_cluster_shard_test.go:29: consistent: replicas=2, cluster shard=-1: assigned shard -1
    fv_31585_negative_cluster_shard_test.go:31: BUG: consistent: cluster with shard -1 is assigned to shard -1, which no controller processes
=== RUN   TestFVNegativeClusterShard/ClusterSharding
    fv_31585_negative_cluster_shard_test.go:46: replicas=2, cluster shard=-1: managed by shards []
    fv_31585_negative_cluster_shard_test.go:48: BUG: a cluster with shard -1 is managed by 0 controllers, not 1
--- FAIL: TestFVNegativeClusterShard (0.00s)
```

## Impact

No controller reconciles the applications on this cluster. The applications do not sync and their status does not change. A value that is too large gets a warning and shard 0, but a negative value gets no warning.

The value -1 has a special meaning in this package: the distribution functions return -1 for "no shard". An operator can think that `shard: "-1"` means "no manual shard".

## Related issue

No issue found. Search of argoproj/argo-cd: "negative shard cluster secret".

## How to reproduce

1. Run the application controller with 2 replicas.
2. Add the field `shard: "-1"` to a cluster secret.
3. Create an application with this cluster as its destination.
4. The application gets no reconciliation. `argocd admin cluster shards` shows shard -1 for the cluster.
