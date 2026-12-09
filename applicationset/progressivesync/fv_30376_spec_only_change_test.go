//go:build fv

package progressivesync

import (
	"testing"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/health"
	log "github.com/sirupsen/logrus"
	"github.com/stretchr/testify/require"

	argov1alpha1 "github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// TestFV30376SpecOnlyChangeIsNeverSynced reproduces
// docs/bugs/causes/30376-rollingsync-spec-only-change-marked-healthy-without-sync.md:
// a spec-only change to a Synced and Healthy Application. It follows the trace of
// docs/bugs/models/tla/rollingsync/SpecChangeStuck.cfg. It fails while the bug is there.
func TestFV30376SpecOnlyChangeIsNeverSynced(t *testing.T) {
	appSet := regressionAppSet(nil)
	m := regressionManager(t, &appSet)
	logCtx := log.NewEntry(log.New())
	stepMap := map[string]int{"storm-a": 0}

	// Live app: old spec (path leaves/x), Synced and Healthy at abc123.
	live := regressionApp("HEAD", new(false))
	live.Status.Sync.Status = argov1alpha1.SyncStatusCodeSynced
	live.Status.Health.Status = health.HealthStatusHealthy
	// Generated app: new spec (a generator parameter changed the path), same Git revision.
	desired := regressionApp("HEAD", nil)
	desired.Spec.Source.Path = "leaves/y"

	// Reconcile N: the change is found before createOrUpdateInCluster writes it.
	st, err := m.UpdateApplicationSetApplicationStatus(t.Context(), logCtx, &appSet,
		[]argov1alpha1.Application{live}, []argov1alpha1.Application{desired}, stepMap)
	require.NoError(t, err)
	t.Logf("reconcile N:   status=%s message=%q", st[0].Status, st[0].Message)
	appSet.Status.ApplicationStatus = st

	// createOrUpdateInCluster writes the new spec. The application controller compares it: OutOfSync.
	live.Spec.Source.Path = "leaves/y"
	live.Status.Sync.Status = argov1alpha1.SyncStatusCodeOutOfSync

	// Reconcile N+1.
	st, err = m.UpdateApplicationSetApplicationStatus(t.Context(), logCtx, &appSet,
		[]argov1alpha1.Application{live}, []argov1alpha1.Application{desired}, stepMap)
	require.NoError(t, err)
	t.Logf("reconcile N+1: status=%s message=%q", st[0].Status, st[0].Message)
	appSet.Status.ApplicationStatus = st

	steps, _, _ := buildAppDependencyList(logCtx, appSet, []argov1alpha1.Application{desired})
	toSync := getAppsToSync(appSet, steps, []argov1alpha1.Application{live})
	st, err = m.UpdateApplicationSetApplicationStatusProgress(t.Context(), logCtx, &appSet, toSync, stepMap, []argov1alpha1.Application{live})
	require.NoError(t, err)
	appSet.Status.ApplicationStatus = st
	out := m.SyncDesiredApplications(logCtx, &appSet, toSync, []argov1alpha1.Application{desired})
	t.Logf("after progress: status=%s, operation requested=%v", st[0].Status, out[0].Operation != nil)

	require.NotNil(t, out[0].Operation, "BUG: the Application is OutOfSync with the new spec, the ApplicationSet records it Healthy, and no sync is requested")
}
