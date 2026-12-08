//go:build fv

package controllers

import (
	"testing"
	"time"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/health"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	"github.com/stretchr/testify/require"
	corev1 "k8s.io/api/core/v1"
	apiextensionsv1 "k8s.io/apiextensions-apiserver/pkg/apis/apiextensions/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/tools/record"
	ctrl "sigs.k8s.io/controller-runtime"
	crtclient "sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	"github.com/argoproj/argo-cd/v3/applicationset/generators"
	appsetmetrics "github.com/argoproj/argo-cd/v3/applicationset/metrics"
	"github.com/argoproj/argo-cd/v3/applicationset/progressivesync"
	"github.com/argoproj/argo-cd/v3/applicationset/utils"
	argocommon "github.com/argoproj/argo-cd/v3/common"
	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	appfake "github.com/argoproj/argo-cd/v3/pkg/client/clientset/versioned/fake"
	"github.com/argoproj/argo-cd/v3/util/db"
	"github.com/argoproj/argo-cd/v3/util/settings"
)

// TestFV21502StaleSnapshotRequestsSecondSync reproduces
// docs/bugs/causes/21502-rollingsync-second-sync-from-stale-status-snapshot.md:
// SyncDesiredApplications reads the ApplicationSet status that Reconcile read at its
// start, not the status that PerformProgressiveSyncs wrote. It follows the trace of
// docs/bugs/models/tla/rollingsync/SyncAfterPending.cfg. It fails while the bug is there.
func TestFV21502StaleSnapshotRequestsSecondSync(t *testing.T) {
	scheme := runtime.NewScheme()
	require.NoError(t, v1alpha1.AddToScheme(scheme))
	require.NoError(t, corev1.AddToScheme(scheme))

	project := v1alpha1.AppProject{
		Name: "default", Namespace: "argocd",
		Spec: v1alpha1.AppProjectSpec{SourceRepos: []string{"*"}, Destinations: []v1alpha1.ApplicationDestination{{Namespace: "*", Server: "https://good-cluster"}}},
	}
	appSet := v1alpha1.ApplicationSet{
		Name: "name", Namespace: "argocd",
		Spec: v1alpha1.ApplicationSetSpec{
			Generators: []v1alpha1.ApplicationSetGenerator{{List: &v1alpha1.ListGenerator{
				Elements: []apiextensionsv1.JSON{{Raw: []byte(`{"cluster": "good-cluster","url": "https://good-cluster"}`)}},
			}}},
			Strategy: &v1alpha1.ApplicationSetStrategy{
				Type:        "RollingSync",
				RollingSync: &v1alpha1.ApplicationSetRolloutStrategy{Steps: []v1alpha1.ApplicationSetRolloutStep{{}}},
			},
			Template: v1alpha1.ApplicationSetTemplate{
				ApplicationSetTemplateMeta: v1alpha1.ApplicationSetTemplateMeta{Name: "{{cluster}}", Namespace: "argocd"},
				Spec: v1alpha1.ApplicationSpec{
					Source:      &v1alpha1.ApplicationSource{RepoURL: "https://github.com/argoproj/argocd-example-apps", Path: "guestbook"},
					Project:     "default",
					Destination: v1alpha1.ApplicationDestination{Server: "{{url}}"},
				},
			},
		},
	}
	secret := &corev1.Secret{
		Name: "my-cluster", Namespace: "argocd",
		Labels: map[string]string{argocommon.LabelKeySecretType: argocommon.LabelValueSecretTypeCluster},
		Data: map[string][]byte{
			"name": []byte("good-cluster"), "server": []byte("https://good-cluster"),
			"config": []byte("{\"username\":\"foo\",\"password\":\"foo\"}"),
		},
	}
	kubeclientset := getDefaultTestClientSet(secret)
	client := fake.NewClientBuilder().WithScheme(scheme).
		WithObjects(&appSet, &project, secret).
		WithStatusSubresource(&appSet).
		WithIndex(&v1alpha1.Application{}, ".metadata.controller", appControllerIndexer).
		Build()
	argodb := db.NewDB("argocd", settings.NewSettingsManager(t.Context(), kubeclientset, "argocd"), kubeclientset)
	clusterInformer, err := settings.NewClusterInformer(kubeclientset, "argocd")
	require.NoError(t, err)
	defer startAndSyncInformer(t, clusterInformer)()

	r := ApplicationSetReconciler{
		Client: client, Scheme: scheme, Renderer: &utils.Render{}, Recorder: record.NewFakeRecorder(100),
		Generators: map[string]generators.Generator{"List": generators.NewListGenerator()},
		ArgoDB:     argodb, ArgoCDNamespace: "argocd", KubeClientset: kubeclientset,
		Policy: v1alpha1.ApplicationsSyncPolicySync, Metrics: appsetmetrics.NewFakeAppsetMetrics(),
		ClusterInformer: clusterInformer, EnableProgressiveSyncs: true,
	}
	r.ProgressiveSyncManager = progressivesync.NewManager(r.Client, r.Client, appfake.NewSimpleClientset(), &r)
	req := ctrl.Request{Namespace: "argocd", Name: "name"}
	key := crtclient.ObjectKey{Namespace: "argocd", Name: "good-cluster"}

	// Reconcile 1 creates the Application.
	_, err = r.Reconcile(t.Context(), req)
	require.NoError(t, err)

	// The state after the first RollingSync operation: the ApplicationSet set the app to Pending
	// at t0 and wrote an operation; the application controller started it at t0+10s, finished it,
	// cleared Application.operation and refreshed at t0+20s. The app is Synced and Healthy.
	t0 := time.Now().Add(-time.Minute).Truncate(time.Second)
	var app v1alpha1.Application
	require.NoError(t, client.Get(t.Context(), key, &app))
	app.Operation = nil
	app.Status = v1alpha1.ApplicationStatus{
		Sync:         v1alpha1.SyncStatus{Status: v1alpha1.SyncStatusCodeSynced, Revision: "abc"},
		Health:       v1alpha1.AppHealthStatus{Status: health.HealthStatusHealthy},
		ReconciledAt: &metav1.Time{Time: t0.Add(20 * time.Second)},
		OperationState: &v1alpha1.OperationState{
			Phase:     common.OperationSucceeded,
			StartedAt: metav1.Time{Time: t0.Add(10 * time.Second)},
		},
	}
	require.NoError(t, client.Update(t.Context(), &app))

	var as v1alpha1.ApplicationSet
	require.NoError(t, client.Get(t.Context(), req.NamespacedName, &as))
	as.Status.ApplicationStatus = []v1alpha1.ApplicationSetApplicationStatus{{
		Application: "good-cluster", Status: v1alpha1.ProgressiveSyncPending, Step: "1",
		TargetRevisions:    []string{"abc"},
		LastTransitionTime: &metav1.Time{Time: t0},
		Message:            "Application moved to Pending status, watching for the Application resource to start Progressing",
	}}
	require.NoError(t, client.Status().Update(t.Context(), &as))

	// Reconcile 2.
	_, err = r.Reconcile(t.Context(), req)
	require.NoError(t, err)

	require.NoError(t, client.Get(t.Context(), req.NamespacedName, &as))
	require.NoError(t, client.Get(t.Context(), key, &app))
	t.Logf("ApplicationSet status after reconcile 2: %s (%s)", as.Status.ApplicationStatus[0].Status, as.Status.ApplicationStatus[0].Message)
	t.Logf("Application.operation after reconcile 2: %v", app.Operation != nil)
	if app.Operation != nil {
		t.Logf("operation: initiatedBy=%s revision=%q", app.Operation.InitiatedBy.Username, app.Operation.Sync.Revision)
	}
	require.Equal(t, v1alpha1.ProgressiveSyncProgressing, as.Status.ApplicationStatus[0].Status)
	require.Nil(t, app.Operation, "BUG: a second sync was requested for an Application whose status is now Progressing")
}
