//go:build fv

package sharding

import (
	"os"
	"testing"

	kubefake "k8s.io/client-go/kubernetes/fake"

	"github.com/argoproj/argo-cd/v3/common"
	"github.com/argoproj/argo-cd/v3/util/settings"
)

// TestFVStaticShardEqualToReplicas reproduces
// docs/bugs/causes/31585-static-shard-equal-to-replica-count-is-kept.md.
// go2lean found it: the contract of staticShard in
// docs/bugs/models/lean/sharding/sharding.go fails. It fails while the bug is there.
func TestFVStaticShardEqualToReplicas(t *testing.T) {
	defer func() { osHostnameFunction = os.Hostname }()
	t.Setenv(common.EnvControllerReplicas, "3")
	// A StatefulSet with spec.ordinals.start: 1 has the pods -1, -2 and -3.
	osHostnameFunction = func() (string, error) { return "argocd-application-controller-3", nil }
	kube := kubefake.NewSimpleClientset()
	sm := settings.NewSettingsManager(t.Context(), kube, "argocd")
	cs, err := GetClusterSharding(kube, sm, common.DefaultShardingAlgorithm, false)
	if err != nil {
		t.Fatal(err)
	}
	shard := cs.(*ClusterSharding).Shard
	t.Logf("replicas=3, host name ends in -3: shard=%d", shard)
	if shard >= 3 {
		t.Errorf("BUG: shard %d does not exist (valid shards are 0..2)", shard)
	}
}
