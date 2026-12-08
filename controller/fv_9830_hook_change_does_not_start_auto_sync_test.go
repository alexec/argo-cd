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

// TestFV9830HookChangeDoesNotStartAutoSync reproduces
// docs/bugs/causes/9830-hook-does-not-run-on-auto-sync.md (part 1).
//
// The application has auto-sync. The last sync was at revision "aaaa...". A new
// commit "bbbb..." changes only a PreSync hook (its image). The controller
// compares the application (CompareAppState) and then calls autoSync, as
// processAppRefreshQueueItem does (appcontroller.go:2331 and 2358). The hook
// must run, so auto-sync must start an operation. At the bug, the status is
// Synced (a hook is not part of the sync status) and no operation starts.
func TestFV9830HookChangeDoesNotStartAutoSync(t *testing.T) {

	pod := NewPod()
	pod.SetNamespace(test.FakeDestNamespace)
	pod.SetAnnotations(map[string]string{synccommon.AnnotationKeyHook: "PreSync"})
	pod.Object["spec"] = map[string]any{"containers": []any{map[string]any{"name": "migrate", "image": "migrate:2"}}}
	podBytes, err := json.Marshal(pod)
	require.NoError(t, err)

	liveHook := pod.DeepCopy()
	liveHook.Object["spec"] = map[string]any{"containers": []any{map[string]any{"name": "migrate", "image": "migrate:1"}}}

	app := newFakeApp()
	data := fakeData{
		apps: []runtime.Object{app, &defaultProj},
		manifestResponse: &apiclient.ManifestResponse{
			Manifests: []string{string(podBytes)},
			Namespace: test.FakeDestNamespace,
			Server:    test.FakeClusterURL,
			Revision:  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
		},
		managedLiveObjs: map[kube.ResourceKey]*unstructured.Unstructured{kube.GetResourceKey(liveHook): liveHook},
	}
	ctrl := newFakeController(t.Context(), &data, nil)

	// One reconciliation, as in processAppRefreshQueueItem (appcontroller.go:2331 and 2358).
	compRes, err := ctrl.appStateManager.CompareAppState(t.Context(), app, &defaultProj, []string{""}, []v1alpha1.ApplicationSource{app.Spec.GetSource()}, false, false, nil, false)
	require.NoError(t, err)
	require.Len(t, compRes.reconciliationResult.Hooks, 1)
	t.Logf("sync status %s, revision %s, revisionsMayHaveChanges %v", compRes.syncStatus.Status, compRes.syncStatus.Revision, compRes.revisionsMayHaveChanges)
	cond, _ := ctrl.autoSync(t.Context(), app, compRes.syncStatus, compRes.resources, compRes.revisionsMayHaveChanges)
	require.Nil(t, cond)

	got, err := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(test.FakeArgoCDNamespace).Get(t.Context(), app.Name, metav1.GetOptions{})
	require.NoError(t, err)
	assert.NotNil(t, got.Operation, "a commit that changes a hook must start an auto-sync: the hook must run (sync status %s)", compRes.syncStatus.Status)
}
