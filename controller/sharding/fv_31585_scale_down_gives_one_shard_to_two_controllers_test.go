//go:build fv

package sharding

import (
	"context"
	"fmt"
	"os"
	"testing"

	"github.com/stretchr/testify/require"
	appsv1 "k8s.io/api/apps/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	kubefake "k8s.io/client-go/kubernetes/fake"

	"github.com/argoproj/argo-cd/v3/common"
	"github.com/argoproj/argo-cd/v3/util/settings"
)

// TestFVScaleDownGivesOneShardToTwoControllers reproduces
// docs/bugs/causes/31585-dynamic-sharding-scale-down-gives-one-shard-to-two-controllers.md.
// It follows the trace of docs/bugs/models/tla/sharding/ShardingTransient.cfg. Three pods
// hold shards 0, 1 and 2. spec.replicas changes to 2 and the ReplicaSet deletes pod-2.
// The first heartbeat of pod-1 replaces the ConfigMap with empty entries
// (sharding.go:371-373) and takes shard 0, which pod-0 still holds.
func TestFVScaleDownGivesOneShardToTwoControllers(t *testing.T) {
	defer func() { osHostnameFunction = os.Hostname }()
	dep := &appsv1.Deployment{
		ObjectMeta: metav1.ObjectMeta{Name: common.DefaultApplicationControllerName, Namespace: "argocd"},
		Spec:       appsv1.DeploymentSpec{Replicas: new(int32(3))},
	}
	kube := kubefake.NewSimpleClientset(dep)
	sm := settings.NewSettingsManager(t.Context(), kube, "argocd")
	pods := map[string]ClusterShardingCache{}
	for i := range 3 {
		name := fmt.Sprintf("pod-%d", i)
		osHostnameFunction = func() (string, error) { return name, nil }
		cs, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
		require.NoError(t, err)
		pods[name] = cs
		t.Logf("%s starts with Shard=%d", name, cs.(*ClusterSharding).Shard)
	}
	// readinessHealthCheck reads spec.replicas = 2 from the informer; pod-2 is deleted.
	delete(pods, "pod-2")
	osHostnameFunction = func() (string, error) { return "pod-1", nil }
	shard, err := GetOrUpdateShardFromConfigMap(kube, sm, 2, -1)
	require.NoError(t, err)
	pods["pod-1"].UpdateShard(shard)
	cm, err := kube.CoreV1().ConfigMaps("argocd").Get(context.Background(), common.ArgoCDAppControllerShardConfigMapName, metav1.GetOptions{})
	require.NoError(t, err)
	t.Logf("shard mapping ConfigMap: %s", cm.Data[ShardControllerMappingKey])
	s0, s1 := pods["pod-0"].(*ClusterSharding).Shard, pods["pod-1"].(*ClusterSharding).Shard
	t.Logf("pod-0: Shard=%d, pod-1: Shard=%d", s0, s1)
	if s0 == s1 {
		t.Errorf("pod-0 and pod-1 both process shard %d until the next heartbeat of pod-0", s0)
	}
}
