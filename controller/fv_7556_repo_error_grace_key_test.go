//go:build fv

package controller

import (
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/reposerver/apiclient"
)

// TestFV7556RepoErrorGracePeriodSharedByNamespaces reproduces
// docs/bugs/causes/7556-apps-turn-unknown-on-repo-timeout.md.
//
// The grace period for repo errors keeps its state in repoErrorCache under
// app.Name. Two apps with the same name in two namespaces (apps in any
// namespace) share one entry. The long failure of the first app makes the first
// error of the second app set the status to Unknown at once, with no grace.
func TestFV7556RepoErrorGracePeriodSharedByNamespaces(t *testing.T) {
	appA := newFakeApp()
	appB := newFakeApp()
	appB.Namespace = "other-namespace"
	require.Equal(t, appA.Name, appB.Name)

	ctrl := newFakeController(t.Context(), &fakeData{manifestResponses: make([]*apiclient.ManifestResponse, 3)}, errors.New("repo-server: context deadline exceeded"))
	manager := ctrl.appStateManager.(*appStateManager)
	sources := []v1alpha1.ApplicationSource{appA.Spec.GetSource()}
	revisions := []string{""}

	// App A has the first error. The grace period ignores it.
	_, err := manager.CompareAppState(t.Context(), appA, &defaultProj, revisions, sources, false, false, nil, false)
	require.ErrorIs(t, err, ErrCompareStateRepo)

	// App A keeps failing for longer than the grace period.
	old := time.Now().Add(-manager.repoErrorGracePeriod - time.Second)
	manager.repoErrorCache.Range(func(k, _ any) bool {
		manager.repoErrorCache.Store(k, old)
		return true
	})

	// App B (other namespace, same name) has its first error. The grace period must ignore it.
	compRes, err := manager.CompareAppState(t.Context(), appB, &defaultProj, revisions, sources, false, false, nil, false)
	require.ErrorIs(t, err, ErrCompareStateRepo,
		"BUG: the first repo error of app B was not ignored (status %v): app B used the grace state of app A", statusOf(compRes))
}

func statusOf(r *comparisonResult) v1alpha1.SyncStatusCode {
	if r == nil {
		return ""
	}
	return r.syncStatus.Status
}
