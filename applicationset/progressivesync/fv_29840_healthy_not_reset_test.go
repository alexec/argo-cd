//go:build fv

package progressivesync

import (
	"testing"
	"time"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/health"
	synccommon "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	log "github.com/sirupsen/logrus"
	"github.com/stretchr/testify/require"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	argov1alpha1 "github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// TestFV29840HealthyIsNeverResetWhenSameRevisionGoesOutOfSync reproduces the end of
// docs/bugs/causes/29840-rollingsync-healthy-status-has-no-way-back.md. It starts from the state
// of the issue: the ApplicationSet records Healthy for revision B (message of the Synced shortcut),
// and the Application is OutOfSync at revision B, with no operation for B. It follows the state
// reached by docs/bugs/models/tla/rollingsync/TornRefresh.cfg. The test does not show how the
// state starts. It shows that no reconcile leaves it. It fails while the bug is there.
func TestFV29840HealthyIsNeverResetWhenSameRevisionGoesOutOfSync(t *testing.T) {
	appSet := regressionAppSet(nil) // Healthy / abc123, "Application resource has synced, updating status to Healthy"
	m := regressionManager(t, &appSet)
	logCtx := log.NewEntry(log.New())
	stepMap := map[string]int{"storm-a": 0}

	t0 := time.Now().Add(-time.Minute)
	appSet.Status.ApplicationStatus[0].LastTransitionTime = &metav1.Time{Time: t0}

	// The Application of the issue: revision B (abc123), OutOfSync, Healthy, last operation for revision A.
	live := regressionApp("HEAD", new(false))
	live.Status.Sync.Status = argov1alpha1.SyncStatusCodeOutOfSync
	live.Status.Health.Status = health.HealthStatusHealthy
	live.Status.ReconciledAt = &metav1.Time{Time: t0.Add(30 * time.Second)}
	live.Status.OperationState = &argov1alpha1.OperationState{
		Phase:      synccommon.OperationSucceeded,
		StartedAt:  metav1.Time{Time: t0.Add(-time.Hour)},
		SyncResult: &argov1alpha1.SyncOperationResult{Revision: "revisionA"},
	}
	desired := regressionApp("HEAD", new(false))

	var op *argov1alpha1.Operation
	for i := 1; i <= 4; i++ { // several reconcile intervals
		apps := []argov1alpha1.Application{live}
		st, err := m.UpdateApplicationSetApplicationStatus(t.Context(), logCtx, &appSet, apps, []argov1alpha1.Application{desired}, stepMap)
		require.NoError(t, err)
		appSet.Status.ApplicationStatus = st // the controller persists it (testDeps do not)
		steps, _, _ := buildAppDependencyList(logCtx, appSet, []argov1alpha1.Application{desired})
		toSync := getAppsToSync(appSet, steps, apps)
		st, err = m.UpdateApplicationSetApplicationStatusProgress(t.Context(), logCtx, &appSet, toSync, stepMap, apps)
		require.NoError(t, err)
		appSet.Status.ApplicationStatus = st
		out := m.SyncDesiredApplications(logCtx, &appSet, toSync, []argov1alpha1.Application{desired})
		op = out[0].Operation
		t.Logf("reconcile %d: status=%s message=%q operation requested=%v", i, st[0].Status, st[0].Message, op != nil)
		if op != nil {
			break
		}
		// The ApplicationSet controller refreshes the Application; the controller compares again: still OutOfSync.
		live.Status.ReconciledAt = &metav1.Time{Time: live.Status.ReconciledAt.Add(time.Minute)}
	}
	require.NotNil(t, op, "BUG: the Application is OutOfSync at the revision that the ApplicationSet records as Healthy, and no sync is ever requested")
}
