//go:build fv

package controller

import (
	"encoding/json"
	"testing"

	synccommon "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
	. "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/testing"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/reposerver/apiclient"
	"github.com/argoproj/argo-cd/v3/test"
)

// TestFV9830SelfHealSyncSkipsHooks reproduces
// docs/bugs/causes/9830-hook-does-not-run-on-auto-sync.md (part 2).
//
// The application has auto-sync with self-heal and a PreSync hook. A person
// changes a live ConfigMap. The controller self-heals: autoSync starts an
// operation, and the controller runs it (SyncAppState). The docs say that a
// self-heal runs the hooks (docs/user-guide/sync-waves.md:245). At the bug,
// the operation lists the OutOfSync resources (appcontroller.go:3117), a sync
// with resources skips the hooks (sync.go:385), and the hook is not in the
// sync result.
func TestFV9830SelfHealSyncSkipsHooks(t *testing.T) {
	cm := func(value string) *unstructured.Unstructured {
		return &unstructured.Unstructured{Object: map[string]any{
			"apiVersion": "v1", "kind": "ConfigMap",
			"metadata": map[string]any{"name": "cm", "namespace": test.FakeDestNamespace},
			"data":     map[string]any{"key": value},
		}}
	}
	hook := NewPod()
	hook.SetNamespace(test.FakeDestNamespace)
	hook.SetAnnotations(map[string]string{synccommon.AnnotationKeyHook: "PreSync"})
	cmBytes, err := json.Marshal(cm("git"))
	require.NoError(t, err)
	hookBytes, err := json.Marshal(hook)
	require.NoError(t, err)

	liveCM := cm("changed by kubectl edit")
	app := newFakeApp()
	app.Spec.SyncPolicy.Automated.SelfHeal = new(true)
	app.Status.Sync = v1alpha1.SyncStatus{Revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
	manifest := &apiclient.ManifestResponse{
		Manifests: []string{string(cmBytes), string(hookBytes)},
		Namespace: test.FakeDestNamespace,
		Server:    test.FakeClusterURL,
		Revision:  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
	}
	data := fakeData{
		apps: []runtime.Object{app, &defaultProj},
		// one answer for the compare, one for autoSync's compare, one for SyncAppState
		manifestResponses: []*apiclient.ManifestResponse{manifest, manifest, manifest},
		managedLiveObjs: map[kube.ResourceKey]*unstructured.Unstructured{kube.GetResourceKey(liveCM): liveCM},
	}
	ctrl := newFakeController(t.Context(), &data, nil)

	compRes, err := ctrl.appStateManager.CompareAppState(t.Context(), app, &defaultProj, []string{""}, []v1alpha1.ApplicationSource{app.Spec.GetSource()}, false, false, nil, false)
	require.NoError(t, err)
	require.Equal(t, v1alpha1.SyncStatusCodeOutOfSync, compRes.syncStatus.Status)
	cond, _ := ctrl.autoSync(t.Context(), app, compRes.syncStatus, compRes.resources, compRes.revisionsMayHaveChanges)
	require.Nil(t, cond)

	got, err := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(test.FakeArgoCDNamespace).Get(t.Context(), app.Name, metav1.GetOptions{})
	require.NoError(t, err)
	require.NotNil(t, got.Operation, "self-heal must start an operation")
	require.NotNil(t, got.Operation.Sync)
	t.Logf("self-heal attempts %d, resources of the operation %v", got.Operation.Sync.SelfHealAttemptsCount, got.Operation.Sync.Resources)

	// The controller runs the operation.
	opState := NewOperationState(*got.Operation)
	ctrl.appStateManager.SyncAppState(t.Context(), got, &defaultProj, opState)
	require.NotNil(t, opState.SyncResult)
	hookRan := false
	for _, res := range opState.SyncResult.Resources {
		t.Logf("sync result: %s %s hookType=%q status=%s message=%q", res.Kind, res.Name, res.HookType, res.Status, res.Message)
		if res.HookType != "" {
			hookRan = true
		}
	}
	assert.True(t, hookRan, "a self-heal sync must run the PreSync hook (phase %s: %s)", opState.Phase, opState.Message)
}
