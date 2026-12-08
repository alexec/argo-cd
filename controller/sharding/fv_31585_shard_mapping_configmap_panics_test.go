//go:build fv

package sharding

import (
	"os"
	"testing"

	kubefake "k8s.io/client-go/kubernetes/fake"

	"github.com/argoproj/argo-cd/v3/util/settings"
)

// TestFVShardMappingConfigMapPanics reproduces
// docs/bugs/causes/31585-shard-mapping-configmap-panics-when-shard-equals-replicas.md.
// go2lean found it: the contract of generateDefaultShardMappingCM in
// docs/bugs/models/lean/sharding/sharding.go fails. It fails while the bug is there.
func TestFVShardMappingConfigMapPanics(t *testing.T) {
	// generateDefaultShardMappingCM: shard == replicas and shard < -1.
	for _, shard := range []int{3, -2} {
		t.Run("generateDefaultShardMappingCM", func(t *testing.T) {
			defer func() {
				if r := recover(); r != nil {
					t.Errorf("BUG: replicas=3 shard=%d: panic: %v", shard, r)
				}
			}()
			_, err := generateDefaultShardMappingCM("argocd", "host", 3, shard)
			t.Logf("replicas=3 shard=%d: err=%v", shard, err)
		})
	}

	// The same panic from the exported entry point, with no shard ConfigMap yet.
	t.Run("GetOrUpdateShardFromConfigMap", func(t *testing.T) {
		defer func() { osHostnameFunction = os.Hostname }()
		osHostnameFunction = func() (string, error) { return "argocd-application-controller-abc", nil }
		kube := kubefake.NewSimpleClientset()
		sm := settings.NewSettingsManager(t.Context(), kube, "argocd")
		defer func() {
			if r := recover(); r != nil {
				t.Errorf("BUG: GetOrUpdateShardFromConfigMap(replicas=3, shard=3): panic: %v", r)
			}
		}()
		shard, err := GetOrUpdateShardFromConfigMap(kube, sm, 3, 3)
		t.Logf("shard=%d err=%v", shard, err)
	})
}
