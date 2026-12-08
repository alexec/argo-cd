//go:build fv

package repository

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// The fake helm makes the temporary folder of `helm dependency build` (helm 4 names it
// tmpcharts-<pid>, pkg/downloader/manager.go:254) and is killed with SIGKILL before it
// can delete it. This is what happens at ARGOCD_EXEC_TIMEOUT, or with an out-of-memory kill.
const fvFakeHelmKilled = `#!/bin/bash
case "$1" in
  template)
    echo 'Error: An error occurred while checking for chart dependencies. You may need to run @BT@helm dependency build@BT@ to fetch missing dependencies: found in Chart.yaml, but missing in charts/ directory: dep' >&2
    exit 1
    ;;
  dependency)
    mkdir -p "tmpcharts-$$" && touch "tmpcharts-$$/dep-1.0.0.tgz"
    kill -9 $$
    ;;
esac
exit 0
`

// TestFV5107KilledDependencyBuildLeavesFiles reproduces
// docs/bugs/causes/5107-killed-helm-dependency-build-leaves-files-in-the-checkout.md.
//
// runHelmBuild does not delete what a failed `helm dependency build` leaves in the chart
// folder. The files stay in the checkout until the repo server cleans it, which happens only
// when the revision changes.
func TestFV5107KilledDependencyBuildLeavesFiles(t *testing.T) {
	fvInstallFake(t, "helm", fvFakeHelmKilled)
	appPath := fvHelmApp(t)
	source := &v1alpha1.ApplicationSource{Path: ".", Helm: &v1alpha1.ApplicationSourceHelm{}}

	err := fvGenerate(appPath, filepath.Dir(appPath), source, nil)
	require.Error(t, err)

	entries, rerr := os.ReadDir(appPath)
	require.NoError(t, rerr)
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	assert.ElementsMatch(t, []string{"Chart.yaml", "values.yaml"}, names, "a failed dependency build must not leave files in the chart folder")
}
