//go:build fv

package progressivesync

import (
	"testing"

	log "github.com/sirupsen/logrus"
	"k8s.io/apimachinery/pkg/util/intstr"

	argov1alpha1 "github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// TestFVInvalidMaxUpdateIsIgnored reproduces
// docs/bugs/causes/31585-invalid-maxupdate-limits-step-to-one-application.md.
// go2lean found it: the contract of maxUpdateAllowed in
// docs/bugs/models/lean/rollingsync/progsync/progsync.go fails. An invalid maxUpdate
// must be ignored (no limit), as the log message says. It fails while the bug is there.
func TestFVInvalidMaxUpdateIsIgnored(t *testing.T) {
	for _, v := range []string{"2", "abc", "0.5%"} {
		appSet := regressionAppSet(nil)
		mu := intstr.FromString(v)
		appSet.Spec.Strategy.RollingSync.Steps[0].MaxUpdate = &mu
		appSet.Status.ApplicationStatus = nil
		stepMap := map[string]int{}
		toSync := map[string]bool{}
		for _, n := range []string{"a1", "a2", "a3", "a4"} {
			appSet.Status.ApplicationStatus = append(appSet.Status.ApplicationStatus, argov1alpha1.ApplicationSetApplicationStatus{
				Application: n, Status: argov1alpha1.ProgressiveSyncWaiting, Step: "1",
			})
			stepMap[n] = 0
			toSync[n] = true
		}
		m := regressionManager(t, &appSet)
		m.validationIssues = &ValidationIssues{}
		st, err := m.UpdateApplicationSetApplicationStatusProgress(t.Context(), log.NewEntry(log.New()), &appSet, toSync, stepMap, nil)
		if err != nil {
			t.Fatal(err)
		}
		pending := 0
		for _, s := range st {
			if s.Status == argov1alpha1.ProgressiveSyncPending {
				pending++
			}
		}
		t.Logf("maxUpdate=%q: %d of 4 Waiting applications moved to Pending; validation issues: %+v", v, pending, m.validationIssues.InvalidMaxUpdates)
		if pending != 4 {
			t.Errorf("maxUpdate=%q: BUG: the log says the invalid value is ignored, but only %d of 4 applications can update", v, pending)
		}
	}
}
