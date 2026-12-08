//go:build fv

package sync

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/dynamic/fake"
	testcore "k8s.io/client-go/testing"

	testingutils "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/testing"
)

// TestFV3837PassiveHookDeletedByDefaultPolicy reproduces
// docs/bugs/causes/3837-presync-hook-resources-are-deleted-and-recreated-on-every-sync.md.
//
// A ConfigMap hook has no delete policy annotation. It already exists in the
// cluster from the last sync. The sync must keep it: no annotation asks for a
// deletion. At the bug, the sync deletes it.
func TestFV3837PassiveHookDeletedByDefaultPolicy(t *testing.T) {
	cm := fvPassiveHook("my-config", "")

	syncCtx := newTestSyncCtx(nil)
	client := fake.NewSimpleDynamicClient(runtime.NewScheme(), cm)
	deletes := 0
	client.PrependReactor("delete", "configmaps", func(_ testcore.Action) (bool, runtime.Object, error) {
		deletes++
		return false, nil, nil
	})
	syncCtx.dynamicIf = client
	syncCtx.resources = groupResources(ReconciliationResult{
		Live:   []*unstructured.Unstructured{cm},
		Target: []*unstructured.Unstructured{nil},
	})
	syncCtx.hooks = []*unstructured.Unstructured{cm}

	syncCtx.Sync(context.Background())

	assert.Zero(t, deletes, "a hook without a delete policy annotation must not be deleted at the start of a sync (namespace %s)", testingutils.FakeArgoCDNamespace)
}
