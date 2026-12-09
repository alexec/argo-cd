//go:build fv

package controller

import (
	"context"
	"fmt"
	"testing"

	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/runtime"

	"github.com/argoproj/argo-cd/v3/common"
	"github.com/argoproj/argo-cd/v3/controller/sharding"
	appv1 "github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// The tests of docs/bugs/causes/24515-consistent-hashing-leaves-applications-without-a-controller.md
// and docs/bugs/causes/28558-consistent-hashing-orphans-clusters-after-redistribution.md.
// They follow the traces of docs/bugs/models/tla/sharding/ShardingConsistent.tla.
// Each pod is a real ApplicationController (with a fake API server) with the real handlers of the
// Application informer and the real sharding cache.

func fvServer(i int) string { return fmt.Sprintf("https://cluster-%d.example.com", i) }

// fvLocalhost is a cluster that the fake controller (newFakeController) always has.
const fvLocalhost = "https://localhost:6443"

// fvPods starts one controller for each shard, with consistent hashing. Each pod calls Init with all
// the clusters and all the applications, as ApplicationController.Run does (appcontroller.go:955-968).
func fvPods(ctx context.Context, t *testing.T, replicas int, clusters []int, apps []*appv1.Application) []*ApplicationController {
	t.Helper()
	var secrets []testCluster
	for _, i := range clusters {
		secrets = append(secrets, testCluster{secretName: fmt.Sprintf("secret-%d", i), clusterName: fmt.Sprintf("c%d", i), server: fvServer(i)})
	}
	var objs []runtime.Object
	list := &appv1.ApplicationList{}
	for _, a := range apps {
		objs = append(objs, a)
		list.Items = append(list.Items, *a)
	}
	var pods []*ApplicationController
	for shard := range replicas {
		ctrl := newShardedController(ctx, t, shard, replicas, false, secrets, objs)
		ctrl.clusterSharding = sharding.NewClusterSharding(nil, shard, replicas, common.ConsistentHashingWithBoundedLoadsAlgorithm)
		clusterList, err := ctrl.db.ListClusters(ctx)
		require.NoError(t, err)
		ctrl.clusterSharding.Init(clusterList, list)
		pods = append(pods, ctrl)
	}
	return pods
}

func fvApp(name, server string) *appv1.Application {
	return appWithDestination(name, appv1.ApplicationDestination{Server: server, Namespace: "default"})
}

// fvBadClusters logs the shards that process each cluster. It returns the number of clusters that do
// not have exactly one owner. A pod processes a cluster if canProcessApp is true for an application
// that has this cluster as destination.
func fvBadClusters(t *testing.T, pods []*ApplicationController, servers []string) (bad int) {
	t.Helper()
	for _, server := range servers {
		probe := appWithDestination("probe", appv1.ApplicationDestination{Server: server, Namespace: "default"})
		var owners []int
		for shard, p := range pods {
			if p.canProcessApp(probe) {
				owners = append(owners, shard)
			}
		}
		t.Logf("cluster %s: processed by shards %v", server, owners)
		if len(owners) != 1 {
			bad++
		}
	}
	return bad
}

// TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution: 2 pods and 4 clusters start with the
// same data, so they agree. A person creates one application on cluster 0. Only the pod that owns
// cluster 0 counts it (AddFunc, appcontroller.go:3455-3466), so the pods use different
// application counts. After this, a cluster has no owner. It fails while the bug is there.
func TestFV24515AppCreatedOnOneShardChangesOnlyItsDistribution(t *testing.T) {
	servers := []string{fvServer(0), fvServer(1), fvServer(2), fvLocalhost}
	pods := fvPods(t.Context(), t, 2, []int{0, 1, 2}, []*appv1.Application{fvApp("app-a", fvServer(0))})
	require.Zero(t, fvBadClusters(t, pods, servers), "the pods must agree after the start")

	app := fvApp("app-b", fvServer(0))
	for _, p := range pods {
		p.applicationEventHandlerFuncs().OnAdd(app, false) // the informer of each pod gets the event
	}
	t.Log("after the creation of app-b on cluster 0:")
	for shard, p := range pods {
		t.Logf("shard %d: apps by cluster=%v, shard of each cluster=%v", shard, p.clusterSharding.GetAppDistribution(), p.clusterSharding.GetDistribution())
	}
	require.Zero(t, fvBadClusters(t, pods, servers), "each cluster must have exactly one owner")
}

// TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge: the same 2 pods. 6 applications
// exist at the start (3 on cluster 0, 1 on cluster 1, 2 on localhost). A new application is created
// on cluster 0. The pods still agree on the owner of each cluster. Then a person deletes cluster 1.
// Each pod recomputes the distribution (ClusterSharding.Delete) with its own application counts. A
// cluster has no owner. It fails while the bug is there.
func TestFV28558ClusterDeleteOrphansAClusterAfterAppCountsDiverge(t *testing.T) {
	servers := []string{fvServer(0), fvServer(1), fvServer(2), fvLocalhost}
	apps := []*appv1.Application{
		fvApp("app-a", fvServer(0)), fvApp("app-b", fvServer(0)), fvApp("app-c", fvServer(0)),
		fvApp("app-d", fvServer(1)),
		fvApp("app-e", fvLocalhost), fvApp("app-f", fvLocalhost),
	}
	pods := fvPods(t.Context(), t, 2, []int{0, 1, 2}, apps)
	require.Zero(t, fvBadClusters(t, pods, servers), "the pods must agree after the start")

	app := fvApp("app-g", fvServer(0))
	for _, p := range pods {
		p.applicationEventHandlerFuncs().OnAdd(app, false)
	}
	t.Log("after the creation of app-g on cluster 0:")
	require.Zero(t, fvBadClusters(t, pods, servers), "the pods still agree: the bug is not visible yet")

	for _, p := range pods {
		p.clusterSharding.Delete(fvServer(1)) // the cluster informer of each pod, ClusterSharding.Delete
	}
	t.Log("after the deletion of cluster 1:")
	require.Zero(t, fvBadClusters(t, pods, []string{fvServer(0), fvServer(2), fvLocalhost}), "each remaining cluster must have exactly one owner")
}
