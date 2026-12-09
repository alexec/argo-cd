//go:build fv

package application

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/argoproj/argo-cd/v3/pkg/apiclient/application"
)

// TestFV17155TerminateBeforeControllerStartsOperation reproduces
// docs/bugs/causes/17155-terminate-fails-no-operation-in-progress.md (second cause).
//
// The UI shows Syncing as soon as app.operation is set. The controller writes
// status.operationState later. Terminate in this window must not fail with
// "No operation is in progress".
func TestFV17155TerminateBeforeControllerStartsOperation(t *testing.T) {
	ctx := t.Context()
	appServer := newTestAppServer(t)
	testApp := newTestApp()
	testApp.Spec.Source.RepoURL = "https://github.com/argoproj/argo-cd.git"
	app, err := appServer.Create(ctx, &application.ApplicationCreateRequest{Application: testApp})
	require.NoError(t, err)
	app, err = appServer.Sync(ctx, &application.ApplicationSyncRequest{Name: &app.Name})
	require.NoError(t, err)
	require.NotNil(t, app.Operation)
	require.Nil(t, app.Status.OperationState) // the controller did not start the operation

	_, err = appServer.TerminateOperation(ctx, &application.OperationTerminateRequest{Name: &app.Name})
	require.NoError(t, err)
}
