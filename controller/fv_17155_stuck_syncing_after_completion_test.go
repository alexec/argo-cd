//go:build fv

package controller

import (
	"testing"
	"time"

	synccommon "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// TestFV17155WriteAfterCompletionLeavesStuckRunning reproduces
// docs/bugs/causes/17155-terminate-fails-no-operation-in-progress.md.
//
// A second writer (a second controller that owns the app, or a worker that
// read the app before the operation finished) writes the Running state after
// the first writer finished the operation. The first writer set the phase to
// Succeeded and removed app.operation. The stored app must not go back to
// phase Running with no operation: the UI shows Syncing for ever, and the
// Terminate API says "No operation is in progress".
func TestFV17155WriteAfterCompletionLeavesStuckRunning(t *testing.T) {
	finishedAt := metav1.NewTime(time.Now())

	// What the slow writer read: the operation, in phase Running.
	slowApp := func() *v1alpha1.Application {
		app := newFakeApp()
		app.Operation = &v1alpha1.Operation{Sync: &v1alpha1.SyncOperation{}}
		app.Status.OperationState.Operation = *app.Operation
		app.Status.OperationState.Phase = synccommon.OperationRunning
		app.Status.OperationState.FinishedAt = nil
		return app
	}
	// What the cluster stores: the other writer finished the operation
	// (appcontroller.go:1828-1838: phase Succeeded, and /operation is null).
	stored := func() *v1alpha1.Application {
		app := slowApp()
		app.Operation = nil
		app.Status.OperationState.Phase = synccommon.OperationSucceeded
		app.Status.OperationState.FinishedAt = &finishedAt
		return app
	}

	tests := []struct {
		name     string
		readApp  func() *v1alpha1.Application
		expected synccommon.OperationPhase
	}{
		{
			// appcontroller.go:1780-1790 and 1845-1900: the poll write of an operation in progress.
			// The phase test fails, and keepTerminating (1817) returns Succeeded as the new expected phase.
			name:     "poll write of a running operation",
			readApp:  slowApp,
			expected: synccommon.OperationRunning,
		},
		{
			// appcontroller.go:1757-1760: the write of a new operation has no phase test.
			name: "initial write of a new operation",
			readApp: func() *v1alpha1.Application {
				app := slowApp()
				app.Status.OperationState = nil
				return app
			},
			expected: "",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			app := tt.readApp()
			ctrl := newFakeController(t.Context(), &fakeData{apps: []runtime.Object{stored()}}, nil)

			ctrl.setOperationStateIfPhase(t.Context(), app, NewOperationState(*app.Operation), tt.expected)

			got, err := ctrl.applicationClientset.ArgoprojV1alpha1().Applications(app.Namespace).Get(t.Context(), app.Name, metav1.GetOptions{})
			require.NoError(t, err)
			require.NotNil(t, got.Status.OperationState)
			stuck := got.Operation == nil && !got.Status.OperationState.Phase.Completed()
			assert.False(t, stuck, "no operation, and phase %s: the app shows Syncing, and Terminate fails", got.Status.OperationState.Phase)
		})
	}
}
