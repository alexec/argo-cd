//go:build fv

package sharding

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	appsv1 "k8s.io/api/apps/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	kubefake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"

	"github.com/argoproj/argo-cd/v3/common"
	"github.com/argoproj/argo-cd/v3/util/settings"
)

// The tests of docs/bugs/causes/21181-conflict-when-getting-shard-from-shard-mapping-configmap.md.
// They follow the traces of docs/bugs/models/tla/sharding/ShardingConflict.tla.

var configMapGR = schema.GroupResource{Resource: "configmaps"}

// fv21181Client returns a fake client with an application controller Deployment of 2 replicas.
// onWrite is called for each write (create or update) of the shard mapping ConfigMap, with the
// number of the write (1, 2, ...). It returns an error to make that write fail.
func fv21181Client(onWrite func(n int32, verb string) error) (*kubefake.Clientset, *atomic.Int32) {
	dep := &appsv1.Deployment{
		ObjectMeta: metav1.ObjectMeta{Name: common.DefaultApplicationControllerName, Namespace: "argocd"},
		Spec:       appsv1.DeploymentSpec{Replicas: new(int32(2))},
	}
	kube := kubefake.NewSimpleClientset(dep)
	writes := &atomic.Int32{}
	for _, verb := range []string{"create", "update"} {
		kube.PrependReactor(verb, "configmaps", func(action k8stesting.Action) (bool, runtime.Object, error) {
			n := writes.Add(1)
			if err := onWrite(n, action.GetVerb()); err != nil {
				return true, nil, err
			}
			return false, nil, nil
		})
	}
	return kube, writes
}

// TestFV21181RetryLoopContinuesAfterSuccess reproduces the first part of
// docs/bugs/causes/21181-conflict-when-getting-shard-from-shard-mapping-configmap.md.
// GetClusterSharding must write the shard mapping ConfigMap one time when no write fails.
// It fails while the retry loop (sharding.go, "for i := 0; i <= AppControllerHeartbeatUpdateRetryCount")
// does not stop after a successful write.
func TestFV21181RetryLoopContinuesAfterSuccess(t *testing.T) {
	defer func() { osHostnameFunction = os.Hostname }()
	osHostnameFunction = func() (string, error) { return "pod-0", nil }
	kube, writes := fv21181Client(func(int32, string) error { return nil })
	sm := settings.NewSettingsManager(t.Context(), kube, "argocd")

	_, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
	require.NoError(t, err)

	t.Logf("writes of the shard mapping ConfigMap in one start: %d", writes.Load())
	assert.Equal(t, int32(1), writes.Load(), "each write is a chance for a conflict with the other pods; there must be no write after a success")
}

// TestFV21181ConflictStopsTheProcess reproduces the second part. GetClusterSharding runs in a child
// process, because errors.CheckError calls os.Exit. The test fails if the child process exits.
func TestFV21181ConflictStopsTheProcess(t *testing.T) {
	cases := map[string]func(n int32, verb string) error{
		// The first 3 writes work. The 4th write conflicts with another pod. The pod already has a shard.
		"conflict-on-last-attempt": func(n int32, _ string) error {
			if n == 4 {
				return apierrors.NewConflict(configMapGR, common.ArgoCDAppControllerShardConfigMapName, errors.New("the object has been modified"))
			}
			return nil
		},
		// Each write conflicts with another pod (4 attempts). The comment in GetClusterSharding says that
		// the pod must wait for the next heartbeat.
		"conflict-on-every-attempt": func(int32, string) error {
			return apierrors.NewConflict(configMapGR, common.ArgoCDAppControllerShardConfigMapName, errors.New("the object has been modified"))
		},
		// Another pod makes the ConfigMap between our Get and our Create (all the pods start together).
		"create-race": func(n int32, verb string) error {
			if verb == "create" && n == 1 {
				return apierrors.NewAlreadyExists(configMapGR, common.ArgoCDAppControllerShardConfigMapName)
			}
			return nil
		},
	}
	if name := os.Getenv("FV21181_CHILD"); name != "" {
		defer func() { osHostnameFunction = os.Hostname }()
		osHostnameFunction = func() (string, error) { return "pod-0", nil }
		kube, _ := fv21181Client(cases[name])
		sm := settings.NewSettingsManager(t.Context(), kube, "argocd")
		cs, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
		fmt.Printf("CHILD-SURVIVED err=%v shard=%d\n", err, cs.(*ClusterSharding).Shard)
		return
	}
	for name := range cases {
		t.Run(name, func(t *testing.T) {
			cmd := exec.Command(os.Args[0], "-test.run=^TestFV21181ConflictStopsTheProcess$", "-test.v")
			cmd.Env = append(os.Environ(), "FV21181_CHILD="+name)
			out, err := cmd.CombinedOutput()
			var lines []string
			for _, l := range strings.Split(string(out), "\n") {
				if strings.Contains(l, "level=fatal") || strings.Contains(l, "CHILD-SURVIVED") {
					lines = append(lines, l)
				}
			}
			t.Logf("child process: %v\n%s", err, strings.Join(lines, "\n"))
			require.NoError(t, err, "a conflict on the shard mapping ConfigMap must not stop the controller")
			require.Contains(t, string(out), "CHILD-SURVIVED")
		})
	}
}

// TestFV21181FailedHeartbeatKeepsShard reproduces the third part of the result file. The heartbeat of
// pod-0 fails (for example the API server does not answer it). Nothing changes the shard of pod-0
// (readinessHealthCheck returns the error before UpdateShard, appcontroller.go:295-297), so pod-0
// keeps processing its clusters. After HeartbeatTimeout the entry of pod-0 is expired, and the pod
// that starts next takes it. Then two pods process the same clusters. It fails while the bug is there.
func TestFV21181FailedHeartbeatKeepsShard(t *testing.T) {
	defer func() {
		osHostnameFunction = os.Hostname
		heartbeatCurrentTime = metav1.Now
	}()
	kube, _ := fv21181Client(func(int32, string) error { return nil })
	sm := settings.NewSettingsManager(t.Context(), kube, "argocd")

	// pod-0 starts. Its last successful heartbeat is one hour ago (HeartbeatTimeout is 30 seconds).
	osHostnameFunction = func() (string, error) { return "pod-0", nil }
	heartbeatCurrentTime = func() metav1.Time { return metav1.NewTime(time.Now().Add(-time.Hour)) }
	pod0, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
	require.NoError(t, err)

	// pod-1 starts and takes the expired entry of pod-0.
	heartbeatCurrentTime = metav1.Now
	osHostnameFunction = func() (string, error) { return "pod-1", nil }
	pod1, err := GetClusterSharding(kube, sm, common.LegacyShardingAlgorithm, true)
	require.NoError(t, err)

	t.Logf("pod-0: Shard=%d, pod-1: Shard=%d", pod0.(*ClusterSharding).Shard, pod1.(*ClusterSharding).Shard)
	owners := 0
	for _, p := range []ClusterShardingCache{pod0, pod1} {
		if p.IsManagedCluster(nil) { // the in-cluster is managed by shard 0
			owners++
		}
	}
	assert.Equal(t, 1, owners, "the in-cluster must have exactly one owner")
}
