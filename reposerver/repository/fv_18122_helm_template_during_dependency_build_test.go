//go:build fv

package repository

import (
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// The fake helm acts as helm 4 does for a chart with one dependency (pkg/downloader/manager.go):
// `helm template` fails with the "missing in charts/ directory" error while charts/dep-1.0.0.tgz
// is absent, and `helm dependency build` takes a while and then writes the file. The script
// writes the line "overlap" to $FV_DIR/overlap when `helm template` runs while a build runs.
const fvFakeHelmBuild = `#!/bin/bash
case "$1" in
  template)
    if [ -e "$FV_DIR/building" ]; then echo "template started during build" >> "$FV_DIR/overlap"; fi
    if [ ! -f charts/dep-1.0.0.tgz ]; then
      echo 'Error: An error occurred while checking for chart dependencies. You may need to run @BT@helm dependency build@BT@ to fetch missing dependencies: found in Chart.yaml, but missing in charts/ directory: dep' >&2
      exit 1
    fi
    printf -- '---\napiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: cm\n'
    ;;
  dependency)
    touch "$FV_DIR/building"
    sleep 1
    mkdir -p charts && touch charts/dep-1.0.0.tgz
    rm -f "$FV_DIR/building"
    ;;
esac
exit 0
`

// TestFV18122TemplateRunsDuringDependencyBuild reproduces
// docs/bugs/causes/18122-helm-template-runs-while-another-request-builds-dependencies.md.
//
// Two requests process the same Helm app path. The first request runs
// `helm dependency build`. The second request runs `helm template` while the build runs:
// helmTemplate does not take a lock before it runs h.Template. The template sees a partial
// charts/ directory and fails with the error of #18122 and #11564.
func TestFV18122TemplateRunsDuringDependencyBuild(t *testing.T) {
	stateDir := fvInstallFake(t, "helm", fvFakeHelmBuild)
	appPath := fvHelmApp(t)
	source := &v1alpha1.ApplicationSource{Path: ".", Helm: &v1alpha1.ApplicationSourceHelm{}}

	var wg sync.WaitGroup
	errs := make([]error, 2)
	wg.Go(func() { errs[0] = fvGenerate(appPath, filepath.Dir(appPath), source, nil) })
	require.Eventually(t, func() bool {
		_, err := os.Stat(filepath.Join(stateDir, "building"))
		return err == nil
	}, 10*time.Second, 10*time.Millisecond, "the first request must start the dependency build")
	// The second request starts while the build runs.
	errs[1] = fvGenerate(appPath, filepath.Dir(appPath), source, nil)
	wg.Wait()

	require.NoError(t, errs[0])
	require.NoError(t, errs[1])
	overlap, err := os.ReadFile(filepath.Join(stateDir, "overlap"))
	if err == nil {
		assert.Empty(t, string(overlap), "helm template must not run while helm dependency build runs in the same path")
	}
}
