# Go tests: controller sharding

The tests are in `controller/sharding/`, with the build tag `fv`. Each test fails while its bug is there.

```sh
go test -tags fv ./controller/sharding/ -run TestFV -v -count=1
```

| Test | File | Result file |
|---|---|---|
| `TestFV24520ScaleKeepsStartupReplicas` | `fv_24520_scale_keeps_startup_replicas_test.go` | [24520](../../../causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md) |
| `TestFVScaleDownGivesOneShardToTwoControllers` | `fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go` | [31585](../../../causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md) |
| `TestFVShardMappingConfigMapPanics` | `fv_31585_shard_mapping_configmap_panics_test.go` | [31585](../../../causes/31585-shard-mapping-configmap-panics-when-shard-equals-replicas.md) |
| `TestFVStaticShardEqualToReplicas` | `fv_31585_static_shard_equal_to_replicas_test.go` | [31585](../../../causes/31585-static-shard-equal-to-replica-count-is-kept.md) |
| `TestFVNegativeClusterShard` | `fv_31585_negative_cluster_shard_test.go` | [31585](../../../causes/31585-negative-cluster-shard-is-managed-by-no-controller.md) |
