//go:build fv

package sync

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/require"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic/fake"

	synccommon "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube/kubetest"
)

// TestFV13429HookDeletedBeforeFailedCreate reproduces
// docs/bugs/causes/13429-hook-resource-is-deleted-and-the-sync-ends-without-it.md.
//
// A ConfigMap hook has the policy BeforeHookCreation and exists from the last
// sync. The first call of Sync deletes it. The cache then shows that it is
// gone. The second call fails to create it (for example, an API server error
// or a webhook). The sync ends Failed. The ConfigMap must still exist: its
// policy deletes it only to create it again. At the bug, it is gone.
func TestFV13429HookDeletedBeforeFailedCreate(t *testing.T) {
	cm := fvPassiveHook("my-config", synccommon.HookDeletePolicyBeforeHookCreation)

	syncCtx := newTestSyncCtx(nil)
	client := fake.NewSimpleDynamicClient(runtime.NewScheme(), cm)
	syncCtx.dynamicIf = client
	syncCtx.resources = groupResources(ReconciliationResult{
		Live:   []*unstructured.Unstructured{cm},
		Target: []*unstructured.Unstructured{nil},
	})
	syncCtx.hooks = []*unstructured.Unstructured{cm}
	ops := syncCtx.resourceOps.(*kubetest.MockResourceOps)
	ops.Commands = map[string]kubetest.KubectlOutput{"my-config": {Err: errors.New("the server is unavailable")}}

	// Call 1: the hook is pending and exists: delete it.
	syncCtx.Sync(context.Background())
	// The cluster cache now shows that the hook is gone.
	syncCtx.resources = map[kube.ResourceKey]reconciledResource{}
	// Call 2: create the hook. It fails.
	syncCtx.Sync(context.Background())

	phase, message, _ := syncCtx.GetState()
	require.Truef(t, phase.Completed(), "the sync must end after the failed create: phase %s, message %q", phase, message)

	gvr := schema.GroupVersionResource{Version: "v1", Resource: "configmaps"}
	_, err := client.Resource(gvr).Namespace(cm.GetNamespace()).Get(context.Background(), cm.GetName(), metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		t.Fatalf("the sync ended in phase %s and the hook ConfigMap %s is deleted: BeforeHookCreation deletes the hook, but no create followed", phase, cm.GetName())
	}
	require.NoError(t, err)
}
