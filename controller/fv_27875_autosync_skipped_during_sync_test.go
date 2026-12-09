//go:build fv

package controller

import (
	"context"
	"testing"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/grpc"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/reposerver/apiclient"
	mockrepoclient "github.com/argoproj/argo-cd/v3/reposerver/apiclient/mocks"
	"github.com/argoproj/argo-cd/v3/test"
)

// TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync reproduces
// docs/bugs/causes/27875-autosync-skipped-when-commit-arrives-during-sync.md.
//
// Commit A is synced. Commit B arrived during that sync, and a refresh compared
// the app with B: status.sync.revision is B, the app is OutOfSync, and no
// operation is running. The next refresh must start an auto-sync to B.
func TestFV27875AutoSyncSkippedWhenCommitArrivesDuringSync(t *testing.T) {
	const (
		revA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" // fakeApp: status.operationState.syncResult.revision
		revB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	)
	app := newFakeApp()
	app.Annotations = map[string]string{v1alpha1.AnnotationKeyManifestGeneratePaths: "."}
	app.Spec.Source.TargetRevision = "HEAD"
	app.Status.Sync.Status = v1alpha1.SyncStatusCodeOutOfSync
	app.Status.Sync.Revision = revB // the last compared revision
	// The sync to A used the same source as the spec.
	source := app.Spec.GetSource()
	app.Status.OperationState.SyncResult.Source = source

	ctrl := newFakeController(t.Context(), &fakeData{apps: []runtime.Object{app}}, nil)
	// The repo server (reposerver/repository/repository.go:3319-3338) resolves HEAD to B.
	// It reports changes only if the resolved revision differs from the synced revision.
	repoClient := ctrl.appStateManager.(*appStateManager).repoClientset.(*mockrepoclient.Clientset).RepoServerServiceClient.(*mockrepoclient.RepoServerServiceClient)
	repoClient.EXPECT().UpdateRevisionForPaths(mock.Anything, mock.Anything).RunAndReturn(
		func(_ context.Context, in *apiclient.UpdateRevisionForPathsRequest, _ ...grpc.CallOption) (*apiclient.UpdateRevisionForPathsResponse, error) {
			return &apiclient.UpdateRevisionForPathsResponse{Revision: revB, Changes: in.SyncedRevision != revB}, nil
		})

	// The refresh: GetRepoObjs (state.go:337-367) computes revisionsMayHaveChanges.
	hasChanges, resolved, err := ctrl.appStateManager.EvaluateAppRevisionsChanges(t.Context(), app,
		[]v1alpha1.ApplicationSource{app.Spec.GetSource()}, []string{"HEAD"}, &defaultProj, false, false)
	require.NoError(t, err)
	require.Equal(t, []string{revB}, resolved)

	// Then processAppRefreshQueueItem passes it to autoSync (appcontroller.go:2284).
	syncStatus := v1alpha1.SyncStatus{Status: v1alpha1.SyncStatusCodeOutOfSync, Revision: resolved[0]}
	resources := []v1alpha1.ResourceStatus{{Name: "guestbook", Kind: kube.DeploymentKind, Status: v1alpha1.SyncStatusCodeOutOfSync}}
	_, _ = ctrl.autoSync(t.Context(), app, &syncStatus, resources, hasChanges)

	got, err := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(test.FakeArgoCDNamespace).Get(t.Context(), app.Name, metav1.GetOptions{})
	require.NoError(t, err)
	require.NotNil(t, got.Operation, "auto-sync must start a sync to commit B; hasChanges=%v", hasChanges)
	assert.Equal(t, revB, got.Operation.Sync.Revision)
}
