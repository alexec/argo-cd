//go:build fv

package controller

import (
	"testing"
	"time"

	synccommon "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/reposerver/apiclient"
	"github.com/argoproj/argo-cd/v3/test"
)

// TestFV30914NewOperationUsesInitiatorOfPreviousOperation reproduces
// docs/bugs/causes/30914-automated-sync-runs-through-a-deny-window.md.
// It follows the trace of docs/bugs/models/tla/rollingsync/WindowPrevManual.cfg.
// The project has a deny window that is always active, with manualSync: true.
// The last operation of the Application was a manual sync. The ApplicationSet
// controller then sets a new, automated operation. The first reconcile of the
// new operation must be blocked by the window. It fails while the bug is there.
func TestFV30914NewOperationUsesInitiatorOfPreviousOperation(t *testing.T) {
	// The previous operation was manual: the bug. It was automated: the control, which is blocked.
	for _, prevAutomated := range []bool{false, true} {
		name := "previous operation manual"
		if prevAutomated {
			name = "previous operation automated (control)"
		}
		t.Run(name, func(t *testing.T) { fv30914(t, prevAutomated) })
	}
}

func fv30914(t *testing.T, prevAutomated bool) {
	app := newFakeApp()
	app.Spec.Project = "default"
	app.Status.History = nil
	// The previous operation: a manual sync, finished long ago.
	app.Status.OperationState = &v1alpha1.OperationState{
		Phase:      synccommon.OperationSucceeded,
		StartedAt:  metav1.NewTime(time.Now().Add(-48 * time.Hour)),
		FinishedAt: &metav1.Time{Time: time.Now().Add(-48 * time.Hour)},
		Operation: v1alpha1.Operation{
			Sync:        &v1alpha1.SyncOperation{},
			InitiatedBy: v1alpha1.OperationInitiator{Username: "alice", Automated: prevAutomated},
		},
		SyncResult: &v1alpha1.SyncOperationResult{Revision: "abc123"},
	}
	// The new operation: what SyncDesiredApplications sets (progressive_sync.go:1219-1222).
	app.Operation = &v1alpha1.Operation{
		Sync:        &v1alpha1.SyncOperation{},
		InitiatedBy: v1alpha1.OperationInitiator{Username: "applicationset-controller", Automated: true},
	}
	project := &v1alpha1.AppProject{
		Namespace: test.FakeArgoCDNamespace,
		Name:      "default",
		Spec: v1alpha1.AppProjectSpec{
			SyncWindows: v1alpha1.SyncWindows{{
				Kind: "deny", Schedule: "0 0 * * *", Duration: "24h",
				ManualSync: true, SyncOverrun: true,
				Clusters: []string{"*"}, Namespaces: []string{"*"}, Applications: []string{"*"},
			}},
		},
	}
	ctrl := newFakeController(t.Context(), &fakeData{
		apps: []runtime.Object{app, project},
		manifestResponse: &apiclient.ManifestResponse{
			Manifests: []string{}, Namespace: test.FakeDestNamespace, Server: test.FakeClusterURL, Revision: "abc123",
		},
		managedLiveObjs: make(map[kube.ResourceKey]*unstructured.Unstructured),
	}, nil)

	// The first reconcile of the new operation (appcontroller.go:1601).
	ctrl.processRequestedAppOperation(app)

	got, err := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(app.Namespace).Get(t.Context(), app.Name, metav1.GetOptions{})
	require.NoError(t, err)
	require.NotNil(t, got.Status.OperationState)
	t.Logf("phase=%s message=%q", got.Status.OperationState.Phase, got.Status.OperationState.Message)
	assert.Equal(t, synccommon.OperationRunning, got.Status.OperationState.Phase,
		"BUG: the new automated operation applied in a deny window (the previous manual operation set the initiator)")
	assert.Contains(t, got.Status.OperationState.Message, "blocked by sync window")
}
