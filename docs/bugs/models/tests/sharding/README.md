# Go tests: controller sharding

The tests are in `controller/sharding/`, with the build tag `fv`. Each test fails while its bug is there.

```sh
go test -tags fv ./controller/sharding/ -run TestFV -v -count=1
go test -tags fv ./controller/ -run 'TestFV24515|TestFV28558' -v -count=1   # these 2 tests are in package controller
```

| Test | File | Result file |
|---|---|---|
| `TestFV24520ScaleKeepsStartupReplicas` | `fv_24520_scale_keeps_startup_replicas_test.go` | [24520](../../../causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md) |
| `TestFVScaleDownGivesOneShardToTwoControllers` | `fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go` | [31585](../../../causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md) |
| `TestFVShardMappingConfigMapPanics` | `fv_31585_shard_mapping_configmap_panics_test.go` | [31585](../../../causes/31585-shard-mapping-configmap-panics-when-shard-equals-replicas.md) |
| `TestFVStaticShardEqualToReplicas` | `fv_31585_static_shard_equal_to_replicas_test.go` | [31585](../../../causes/31585-static-shard-equal-to-replica-count-is-kept.md) |
| `TestFVNegativeClusterShard` | `fv_31585_negative_cluster_shard_test.go` | [31585](../../../causes/31585-negative-cluster-shard-is-managed-by-no-controller.md) |
| `TestFV21181RetryLoopContinuesAfterSuccess` | `fv_21181_conflict_on_shard_configmap_test.go` | [21181](../../../causes/21181-conflict-when-getting-shard-from-shard-mapping-configmap.md) |
| `TestFV21181ConflictStopsTheProcess` | `fv_21181_conflict_on_shard_configmap_test.go` | [21181](../../../causes/21181-conflict-when-getting-shard-from-shard-mapping-configmap.md) |
| `TestFV21181FailedHeartbeatKeepsShard` | `fv_21181_conflict_on_shard_configmap_test.go` | [21181](../../../causes/21181-conflict-when-getting-shard-from-shard-mapping-configmap.md) |
| `TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution` | `controller/fv_24515_consistent_hashing_app_counts_test.go` | [24515](../../../causes/24515-consistent-hashing-leaves-applications-without-a-controller.md) |
| `TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge` | `controller/fv_24515_consistent_hashing_app_counts_test.go` | [28558](../../../causes/28558-consistent-hashing-orphans-clusters-after-redistribution.md) |
