//go:build fv

package controller

import (
	"encoding/json"
	"testing"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/reposerver/apiclient"
	"github.com/argoproj/argo-cd/v3/test"
)

// TestFV10679AutoSyncActsOnCommitOutsideApp reproduces
// docs/bugs/causes/10679-auto-sync-applies-new-commit-when-app-is-out-of-sync.md.
//
// The application has auto-sync, no self-heal. It was synced at revision
// "aaaa...". A new commit "bbbb..." changes no file of the application: the
// manifests at "bbbb..." are the manifests at "aaaa...". A person changes a
// live ConfigMap (kubectl edit), so the application is OutOfSync. Auto-sync
// must not start: no commit changed the application, and self-heal is off.
// With the annotation manifest-generate-paths, it does not start (control).
// Without the annotation, it starts and applies the Git state over the change.
func TestFV10679AutoSyncActsOnCommitOutsideApp(t *testing.T) {
	cm := func(value string) *unstructured.Unstructured {
		return &unstructured.Unstructured{Object: map[string]any{
			"apiVersion": "v1", "kind": "ConfigMap",
			"metadata": map[string]any{"name": "cm", "namespace": test.FakeDestNamespace},
			"data":     map[string]any{"key": value},
		}}
	}
	cmBytes, err := json.Marshal(cm("git"))
	require.NoError(t, err)

	run := func(t *testing.T, annotated bool) *v1alpha1.Application {
		t.Helper()
		app := newFakeApp()
		if annotated {
			app.SetAnnotations(map[string]string{v1alpha1.AnnotationKeyManifestGeneratePaths: "."})
		}
		app.Status.Sync = v1alpha1.SyncStatus{Revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
		liveCM := cm("changed by kubectl edit")
		manifest := &apiclient.ManifestResponse{
			Manifests: []string{string(cmBytes)}, // the same at both revisions
			Namespace: test.FakeDestNamespace,
			Server:    test.FakeClusterURL,
			Revision:  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
		}
		ctrl := newFakeController(t.Context(), &fakeData{
			apps:                           []runtime.Object{app, &defaultProj},
			manifestResponses:              []*apiclient.ManifestResponse{manifest, manifest}, // the new revision, then the synced revision
			managedLiveObjs:                map[kube.ResourceKey]*unstructured.Unstructured{kube.GetResourceKey(liveCM): liveCM},
			updateRevisionForPathsResponse: &apiclient.UpdateRevisionForPathsResponse{Changes: false, Revision: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
		}, nil)
		compRes, err := ctrl.appStateManager.CompareAppState(t.Context(), app, &defaultProj, []string{""}, []v1alpha1.ApplicationSource{app.Spec.GetSource()}, false, false, nil, false)
		require.NoError(t, err)
		require.Equal(t, v1alpha1.SyncStatusCodeOutOfSync, compRes.syncStatus.Status)
		t.Logf("annotated=%v: revisionsMayHaveChanges=%v, status revision %s", annotated, compRes.revisionsMayHaveChanges, compRes.syncStatus.Revision)
		cond, _ := ctrl.autoSync(t.Context(), app, compRes.syncStatus, compRes.resources, compRes.revisionsMayHaveChanges)
		require.Nil(t, cond)
		got, err := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(test.FakeArgoCDNamespace).Get(t.Context(), app.Name, metav1.GetOptions{})
		require.NoError(t, err)
		return got
	}

	t.Run("with manifest-generate-paths", func(t *testing.T) {
		assert.Nil(t, run(t, true).Operation, "no file of the application changed: auto-sync must not start")
	})
	t.Run("without manifest-generate-paths", func(t *testing.T) {
		assert.Nil(t, run(t, false).Operation, "the manifests are the same at both revisions: auto-sync must not start")
	})
}
