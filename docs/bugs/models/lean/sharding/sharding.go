// Package sharding has copies of the shard arithmetic of
// controller/sharding/sharding.go (argo-cd commit 59b359e41).
// Changes from the original are marked "MODEL:".
package sharding

// shardApplicationControllerMapping is a copy of the original struct.
// MODEL: ControllerName is a bool (set or not set) and HeartbeatTime is
// removed, because only the indexing is checked.
type shardApplicationControllerMapping struct {
	ShardNumber    int
	ControllerName bool
}

// getDefaultShardMappingData is a copy of the original (sharding.go:446).
// MODEL: `for i := range replicas` is a counted for loop.
//
//lean:requires replicas >= 0
//lean:ensures len(result) == replicas
func getDefaultShardMappingData(replicas int) []shardApplicationControllerMapping {
	shardMappingData := make([]shardApplicationControllerMapping, 0)
	//lean:invariant 0 <= i && i <= replicas && len(shardMappingData) == i
	//lean:decreases replicas - i
	for i := 0; i < replicas; i++ {
		mapping := shardApplicationControllerMapping{
			ShardNumber: i,
		}
		shardMappingData = append(shardMappingData, mapping)
	}
	return shardMappingData
}

// generateDefaultShardMappingCM is the index logic of the original
// (sharding.go:421). MODEL: the ConfigMap, the JSON marshal and the
// heartbeat time are removed. It returns the shard that it assigns.
//
// The caller GetOrUpdateShardFromConfigMap gives replicas > 1 (from
// GetClusterSharding) and the shard from ARGOCD_CONTROLLER_SHARD, which
// env.ParseNumFromEnv limits to -MaxInt32 .. MaxInt32 (default -1, which the
// caller changes to 0).
//
// Contract: no panic, and the result is a valid shard.
//
//lean:requires replicas > 1 && replicas <= 2147483647
//lean:requires shard >= -2147483647 && shard <= 2147483647 && shard != -1
//lean:ensures 0 <= result && result < replicas
//fv:expect-fail docs/bugs/causes/31585-shard-mapping-configmap-panics-when-shard-equals-replicas.md
func generateDefaultShardMappingCM(replicas, shard int) int {
	shardMappingData := getDefaultShardMappingData(replicas)

	// if shard is not assigned to a controller, we use shard 0
	if shard == -1 || shard > replicas {
		shard = 0
	}
	shardMappingData[shard].ControllerName = true
	return shard
}

// staticShard is the shard selection of GetClusterSharding for a
// StatefulSet (sharding.go:495-503), with enableDynamicClusterDistribution
// false and replicasCount > 1. MODEL: InferShard is the parameter inferred,
// the number at the end of the host name (0 or more).
//
// Contract: the controller gets a shard that exists, 0 .. replicas-1.
//
//lean:requires replicasCount > 1 && replicasCount <= 2147483647
//lean:requires shardNumber >= -2147483647 && shardNumber <= 2147483647
//lean:requires inferred >= 0 && inferred <= 2147483647
//lean:ensures 0 <= result && result < replicasCount
//fv:expect-fail docs/bugs/causes/31585-static-shard-equal-to-replica-count-is-kept.md
func staticShard(replicasCount, shardNumber, inferred int) int {
	if shardNumber < 0 {
		shardNumber = inferred
	}
	if shardNumber > replicasCount {
		shardNumber = 0
	}
	return shardNumber
}

// legacyShard is LegacyDistributionFunction (sharding.go:106) for one
// cluster. MODEL: c == nil is isNil, c.Shard != nil is hasShard and
// *c.Shard is shard, c.ID == "" is emptyID, and h.Sum32() is hash. The
// cluster secret field "shard" is parsed with strconv.Atoi, so shard is
// any int64.
//
// Contract: the comment says that a manual shard is used only if it is a
// valid shard, "otherwise it is the default calculated value". So a
// cluster always gets a shard 0 .. replicas-1.
//
//lean:requires replicas > 0 && replicas <= 2147483647
//lean:requires hash >= 0 && hash <= 4294967295
//lean:ensures 0 <= result && result < replicas
//fv:expect-fail docs/bugs/causes/31585-negative-cluster-shard-is-managed-by-no-controller.md
func legacyShard(replicas int, isNil bool, hasShard bool, shard int64, emptyID bool, hash uint32) int {
	if replicas == 0 {
		return -1
	}
	if isNil {
		return 0
	}
	if hasShard && int(shard) < replicas {
		return int(shard)
	}
	if emptyID {
		return 0
	}
	s := int32(hash % uint32(replicas))
	return int(s)
}

// roundRobinShard is RoundRobinDistributionFunction (sharding.go:141) for
// a cluster that is in the cluster list at index clusterIndex.
//
//lean:requires replicas > 0
//lean:requires clusterIndex >= 0
//lean:ensures 0 <= result && result < replicas
//fv:expect-fail docs/bugs/causes/31585-negative-cluster-shard-is-managed-by-no-controller.md
func roundRobinShard(replicas int, hasShard bool, shard int64, clusterIndex int) int {
	if replicas > 0 {
		if hasShard && int(shard) < replicas {
			return int(shard)
		}
		s := clusterIndex % replicas
		return s
	}
	return -1
}

// generateDefaultShardMappingCMFixed is generateDefaultShardMappingCM with a
// possible fix: a shard that is not valid (less than 0, or not less than
// replicas) becomes 0. It has the same contract, which go2lean proves.
//
//lean:requires replicas > 1 && replicas <= 2147483647
//lean:requires shard >= -2147483647 && shard <= 2147483647 && shard != -1
//lean:ensures 0 <= result && result < replicas
func generateDefaultShardMappingCMFixed(replicas, shard int) int {
	shardMappingData := getDefaultShardMappingData(replicas)

	if shard < 0 || shard >= replicas {
		shard = 0
	}
	shardMappingData[shard].ControllerName = true
	return shard
}

// staticShardFixed is staticShard with a possible fix: a shard that is not
// less than replicasCount becomes 0. It has the same contract, which
// go2lean proves.
//
//lean:requires replicasCount > 1 && replicasCount <= 2147483647
//lean:requires shardNumber >= -2147483647 && shardNumber <= 2147483647
//lean:requires inferred >= 0 && inferred <= 2147483647
//lean:ensures 0 <= result && result < replicasCount
func staticShardFixed(replicasCount, shardNumber, inferred int) int {
	if shardNumber < 0 {
		shardNumber = inferred
	}
	if shardNumber >= replicasCount {
		shardNumber = 0
	}
	return shardNumber
}

// legacyShardFixed is legacyShard with a possible fix: a manual shard is
// used only if it is not negative. It has the same contract, which go2lean
// proves.
//
//lean:requires replicas > 0 && replicas <= 2147483647
//lean:requires hash >= 0 && hash <= 4294967295
//lean:ensures 0 <= result && result < replicas
func legacyShardFixed(replicas int, isNil bool, hasShard bool, shard int64, emptyID bool, hash uint32) int {
	if replicas == 0 {
		return -1
	}
	if isNil {
		return 0
	}
	if hasShard && shard >= 0 && int(shard) < replicas {
		return int(shard)
	}
	if emptyID {
		return 0
	}
	s := int32(hash % uint32(replicas))
	return int(s)
}

// roundRobinShardFixed is roundRobinShard with a possible fix: a manual
// shard is used only if it is not negative. It has the same contract, which
// go2lean proves.
//
//lean:requires replicas > 0
//lean:requires clusterIndex >= 0
//lean:ensures 0 <= result && result < replicas
func roundRobinShardFixed(replicas int, hasShard bool, shard int64, clusterIndex int) int {
	if replicas > 0 {
		if hasShard && shard >= 0 && int(shard) < replicas {
			return int(shard)
		}
		s := clusterIndex % replicas
		return s
	}
	return -1
}
