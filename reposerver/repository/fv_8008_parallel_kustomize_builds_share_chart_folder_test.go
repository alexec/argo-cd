//go:build fv

package repository

import (
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
)

// The fake kustomize works as kustomize v5.8.3 does for a base with helmCharts
// (api/internal/builtins/HelmChartInflationGenerator.go): when the chart folder
// base/charts/dep does not exist, it pulls the chart into it, which takes a while; when it
// exists, it reads it. The script writes to $FV_DIR/overlap when a second build starts while
// another build of the same checkout runs.
const fvFakeKustomize = `#!/bin/bash
[ "$1" = "build" ] || exit 0
if ! mkdir "$FV_DIR/running" 2>/dev/null; then
  echo "build started during another build in this checkout" >> "$FV_DIR/overlap"
  echo "Error: accumulating resources: Error: charts/dep-1.0.0.tgz already exists" >&2
  exit 1
fi
if [ ! -d "$FV_CHARTS/dep" ]; then
  mkdir -p "$FV_CHARTS/dep"
  sleep 1
  touch "$FV_CHARTS/dep/Chart.yaml"
fi
rmdir "$FV_DIR/running"
printf -- 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: cm\n'
exit 0
`

// TestFV8008ParallelKustomizeBuildsShareChartFolder reproduces
// docs/bugs/causes/8008-parallel-kustomize-builds-pull-the-same-helm-chart.md.
//
// Two apps are two overlays of one base that has helmCharts. GenerateManifests does not
// serialize the two `kustomize build` commands, and both use base/charts.
func TestFV8008ParallelKustomizeBuildsShareChartFolder(t *testing.T) {
	stateDir := fvInstallFake(t, "kustomize", fvFakeKustomize)
	repoRoot := t.TempDir()
	charts := filepath.Join(repoRoot, "base", "charts")
	t.Setenv("FV_CHARTS", charts)
	for _, dir := range []string{"base", "overlays/o1", "overlays/o2"} {
		require.NoError(t, os.MkdirAll(filepath.Join(repoRoot, dir), 0o755))
	}
	require.NoError(t, os.WriteFile(filepath.Join(repoRoot, "base", "kustomization.yaml"),
		[]byte("helmCharts:\n- name: dep\n  repo: https://charts.example.com\n  version: 1.0.0\n  releaseName: dep\n"), 0o644))
	for _, o := range []string{"o1", "o2"} {
		require.NoError(t, os.WriteFile(filepath.Join(repoRoot, "overlays", o, "kustomization.yaml"),
			[]byte("resources:\n- ../../base\n"), 0o644))
	}
	opts := &v1alpha1.KustomizeOptions{BuildOptions: "--enable-helm"}

	var wg sync.WaitGroup
	errs := make([]error, 2)
	for i, o := range []string{"o1", "o2"} {
		wg.Go(func() {
			source := &v1alpha1.ApplicationSource{Path: "overlays/" + o, Kustomize: &v1alpha1.ApplicationSourceKustomize{}}
			errs[i] = fvGenerate(filepath.Join(repoRoot, "overlays", o), repoRoot, source, opts)
		})
	}
	wg.Wait()

	overlap, err := os.ReadFile(filepath.Join(stateDir, "overlap"))
	if err == nil {
		assert.Empty(t, string(overlap), "two kustomize builds that share a chart folder must not run at the same time")
	}
	require.NoError(t, errs[0])
	require.NoError(t, errs[1])
}
