//go:build fv

package sharding

import (
	"testing"

	"github.com/argoproj/argo-cd/v3/common"
	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// TestFVNegativeClusterShard reproduces
// docs/bugs/causes/31585-negative-cluster-shard-is-managed-by-no-controller.md.
// go2lean found it: the contracts of legacyShard and roundRobinShard in
// docs/bugs/models/lean/sharding/sharding.go fail. It fails while the bug is there.
func TestFVNegativeClusterShard(t *testing.T) {
	c := v1alpha1.Cluster{ID: "1", Server: "https://a", Shard: new(int64(-1))}

	// The distribution functions: a negative manual shard in the cluster secret.
	t.Run("DistributionFunction", func(t *testing.T) {
		clusters := getClusterAccessor([]v1alpha1.Cluster{c})
		apps := func() []*v1alpha1.Application { return nil }
		for name, f := range map[string]DistributionFunction{
			"legacy":      LegacyDistributionFunction(2),
			"round-robin": RoundRobinDistributionFunction(clusters, 2),
			"consistent":  ConsistentHashingWithBoundedLoadsDistributionFunction(clusters, apps, 2),
		} {
			got := f(clusters()[0])
			t.Logf("%s: replicas=2, cluster shard=-1: assigned shard %d", name, got)
			if got < 0 || got >= 2 {
				t.Errorf("BUG: %s: cluster with shard -1 is assigned to shard %d, which no controller processes", name, got)
			}
		}
	})

	// The cache that the controller uses: no shard manages a cluster with shard -1.
	t.Run("ClusterSharding", func(t *testing.T) {
		managedBy := []int{}
		for shard := range 2 {
			cs := NewClusterSharding(nil, shard, 2, common.DefaultShardingAlgorithm)
			cs.Init(&v1alpha1.ClusterList{Items: []v1alpha1.Cluster{c}}, &v1alpha1.ApplicationList{})
			if cs.IsManagedCluster(&c) {
				managedBy = append(managedBy, shard)
			}
		}
		t.Logf("replicas=2, cluster shard=-1: managed by shards %v", managedBy)
		if len(managedBy) != 1 {
			t.Errorf("BUG: a cluster with shard -1 is managed by %d controllers, not 1", len(managedBy))
		}
	})
}
