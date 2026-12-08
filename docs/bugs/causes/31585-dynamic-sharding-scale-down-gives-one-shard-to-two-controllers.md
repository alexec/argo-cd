# After a scale down, two controllers can process the same shard

**Severity: Low.** Two controllers process the same clusters for one heartbeat period (about 10 seconds), only during a scale down.

## Summary

With dynamic cluster distribution, a scale down makes the heartbeat replace all the entries of the shard mapping ConfigMap with empty entries. The pod that does this heartbeat then takes the first empty shard. Other pods that still run do not know about this change until their next heartbeat. Thus, if the first empty shard is the shard of a different running pod, two pods process the same clusters. This continues until the next heartbeat of the other pod (one readiness probe period, 10 seconds by default, or longer if the heartbeat fails).

This bug also occurs if each pod uses the correct replica count (see [24520](24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md)).

## Location

Commit `59b359e41`.

- `controller/sharding/sharding.go:369-373` (`getOrUpdateShardNumberForController`): if the ConfigMap has more entries than `replicas`, the function replaces all of them with `getDefaultShardMappingData(replicas)`. This removes the entries of the pods that still run.
- `controller/sharding/sharding.go:387-399`: the pod looks for its name. After the replacement, it does not find it.
- `controller/sharding/sharding.go:404-416`: the pod takes the first entry that has no controller name, which is shard 0.
- `controller/appcontroller.go:293-302` (`readinessHealthCheck`): `UpdateShard(shard)` changes the shard of this pod only. The other pods keep their shards until their own heartbeat.

## How found

TLA+ model `docs/bugs/models/tla/sharding/ShardingDynamic.tla`, config `ShardingTransient.cfg`. This config turns on `FixReplicas` (so this is not the replica count bug) and checks the invariant `AtMostOneOwner`.

## Property violated

`AtMostOneOwner`: at no time do two pods process the same cluster.

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | Initial | | `spec.replicas` = 3 |
| 2 | `Start(1)` | `GetClusterSharding`, `sharding.go:458-511` | pod 1: shard 0, replicas 3; ConfigMap has 3 entries |
| 3 | `Scale(2)` | a person sets `spec.replicas` to 2 | |
| 4 | `Start(2)` | `GetClusterSharding` reads 2; `sharding.go:371-373` replaces the 3 entries with 2 empty entries; `sharding.go:404-416` takes entry 0 | pod 2: shard 0; pod 1: still shard 0 |

In state 4, pods 1 and 2 both have shard 0. In the model, the pod that does the replacement is a new pod. The Go test below shows the same result with three pods that already run, which is the usual scale down:

1. Pods 0, 1 and 2 have shards 0, 1 and 2.
2. A person sets `spec.replicas` to 2. The ReplicaSet deletes pod 2.
3. Pod 1 does its heartbeat first. `sharding.go:371-373` replaces the entries. Pod 1 takes shard 0.
4. Pod 0 still has shard 0 until its next heartbeat. Then it does not find its name and takes shard 1.

Between steps 3 and 4, pods 0 and 1 both process the clusters of shard 0. Also, both pods change shard, so each pod drops its cluster caches and loads the caches of a different shard, although no change was necessary.

## Confirmation

Code review of `sharding.go:357-418` as above.

Go test `TestFVScaleDownGivesOneShardToTwoControllers` in `controller/sharding/fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go`. It starts three pods with the real `GetClusterSharding`, then runs the heartbeat of pod 1 with `replicas` = 2 and `UpdateShard`. It fails if pod 0 and pod 1 have the same shard.

Run `go test -tags fv ./controller/sharding/ -run TestFVScaleDownGivesOneShardToTwoControllers -v`. At commit 59b359e41 the test fails, as the bug predicts. Output (info log lines removed):

```text
=== RUN   TestFVScaleDownGivesOneShardToTwoControllers
    fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go:41: pod-0 starts with Shard=0
    fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go:41: pod-1 starts with Shard=1
    fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go:41: pod-2 starts with Shard=2
    fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go:51: shard mapping ConfigMap: [{"ShardNumber":0,"ControllerName":"pod-1","HeartbeatTime":"2026-12-08T21:49:04Z"},{"ShardNumber":1,"ControllerName":"","HeartbeatTime":null}]
    fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go:53: pod-0: Shard=0, pod-1: Shard=0
    fv_31585_scale_down_gives_one_shard_to_two_controllers_test.go:55: pod-0 and pod-1 both process shard 0 until the next heartbeat of pod-0
--- FAIL: TestFVScaleDownGivesOneShardToTwoControllers (0.00s)
```


## Impact

- During the window, two controllers reconcile the same applications. They can both write the Application status and both run the same sync operation.
- All the running pods can change shard, not only the pod that the scale down removed. Each change makes the pod drop and load cluster caches (`resyncAppsAfterShardChange`, `appcontroller.go:3414`).
- The window is one readiness probe period (10 seconds in `manifests/base/application-controller-deployment/argocd-application-controller-deployment.yaml:425`). It is longer if the heartbeat of the other pod fails, for example after a ConfigMap update conflict (argoproj/argo-cd#21181).

## Related issue

- argoproj/argo-cd#30566 describes per-replica ownership split-brain and proposes a single-writer method.
- argoproj/argo-cd#24147 reports allocation errors after a scale down.

No issue names the replacement at `sharding.go:371-373`.

## How to reproduce

```sh
hack/tla/check.sh docs/bugs/models/tla/sharding/ShardingTransient.cfg # Invariant AtMostOneOwner is violated
```
