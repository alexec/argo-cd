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
	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/util/settings"
)

// TestFV24520ScaleKeepsStartupReplicas reproduces
// docs/bugs/causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md.
// It follows the traces of docs/bugs/models/tla/sharding/ShardingScaleUp.cfg and
// ShardingScaleDown.cfg. It fails while the bug is there.
func TestFV24520ScaleKeepsStartupReplicas(t *testing.T) {
	for _, tc := range []struct{ from, to int32 }{{2, 3}, {3, 2}} {
		t.Run(fmt.Sprintf("%d-to-%d", tc.from, tc.to), func(t *testing.T) {
			defer func() { osHostnameFunction = os.Hostname }()
			dep := &appsv1.Deployment{
				ObjectMeta: metav1.ObjectMeta{Name: common.DefaultApplicationControllerName, Namespace: "argocd"},
				Spec:       appsv1.DeploymentSpec{Replicas: new(tc.from)},
			}
			kube := kubefake.NewSimpleClientset(dep)
			sm := settings.NewSettingsManager(t.Context(), kube, "argocd")

			// Step 1: the first pods start (GetClusterSharding, sharding.go:451).
			pods := map[string]ClusterShardingCache{}
			names := []string{}
			for i := range int(tc.from) {
				name := fmt.Sprintf("pod-%d", i)
				osHostnameFunction = func() (string, error) { return name, nil }
				cs, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
				require.NoError(t, err)
				pods[name], names = cs, append(names, name)
			}

			// Step 2: a person changes spec.replicas.
			dep.Spec.Replicas = new(tc.to)
			_, err := kube.AppsV1().Deployments("argocd").Update(context.Background(), dep, metav1.UpdateOptions{})
			require.NoError(t, err)

			// Step 3: on scale down the ReplicaSet deletes the last pod; its entry expires.
			if tc.to < tc.from {
				delete(pods, names[len(names)-1])
				names = names[:len(names)-1]
				HeartbeatTimeout = -1 // every heartbeat is expired; the remaining pods write again below
				defer func() { HeartbeatTimeout = 3 * HeartbeatDuration }()
			}
			// Step 4: heartbeats of the old pods (readinessHealthCheck, appcontroller.go:293-302), twice
			// so that each pod settles on a shard.
			for range 2 {
				for _, name := range names {
					osHostnameFunction = func() (string, error) { return name, nil }
					shard, err := GetOrUpdateShardFromConfigMap(kube, sm, int(tc.to), -1)
					require.NoError(t, err)
					pods[name].UpdateShard(shard)
				}
			}
			HeartbeatTimeout = 3 * HeartbeatDuration
			// Step 5: on scale up the Deployment starts a new pod.
			for i := len(names); i < int(tc.to); i++ {
				name := fmt.Sprintf("pod-%d", i)
				osHostnameFunction = func() (string, error) { return name, nil }
				cs, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
				require.NoError(t, err)
				pods[name], names = cs, append(names, name)
			}

			cm, err := kube.CoreV1().ConfigMaps("argocd").Get(context.Background(), common.ArgoCDAppControllerShardConfigMapName, metav1.GetOptions{})
			require.NoError(t, err)
			t.Logf("shard mapping ConfigMap: %s", cm.Data[ShardControllerMappingKey])

			clusters := &v1alpha1.ClusterList{}
			for i := range 6 {
				clusters.Items = append(clusters.Items, v1alpha1.Cluster{ID: fmt.Sprintf("c%d", i), Server: fmt.Sprintf("https://c%d", i)})
			}
			for _, name := range names {
				pods[name].Init(clusters, &v1alpha1.ApplicationList{})
				t.Logf("%s: Shard=%d Replicas=%d", name, pods[name].(*ClusterSharding).Shard, pods[name].(*ClusterSharding).Replicas)
			}
			bad := 0
			for i := range clusters.Items {
				c := &clusters.Items[i]
				owners := []string{}
				for _, name := range names {
					if pods[name].IsManagedCluster(c) {
						owners = append(owners, name)
					}
				}
				t.Logf("cluster %s: processed by %v", c.ID, owners)
				if len(owners) != 1 {
					bad++
				}
			}
			if bad > 0 {
				t.Errorf("%d of %d clusters are not processed by exactly one controller", bad, len(clusters.Items))
			}
		})
	}
}
