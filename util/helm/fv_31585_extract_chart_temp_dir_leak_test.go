//go:build fv

package helm

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	utilio "github.com/argoproj/argo-cd/v3/util/io"
)

// The fake helm writes two files where `helm pull` must write one.
const fvFakeHelmPullTwoFiles = `#!/bin/bash
if [ "$1" = "pull" ]; then
  while [ $# -gt 0 ]; do
    if [ "$1" = "--destination" ]; then dest="$2"; fi
    shift
  done
  touch "$dest/chart-1.0.0.tgz" "$dest/chart-1.0.0.tgz.prov"
fi
exit 0
`

// TestFVExtractChartTempDirLeak reproduces
// docs/bugs/causes/31585-extract-chart-leaves-a-temporary-folder-after-an-error.md.
//
// ExtractChart makes a temporary folder first. Four error paths after that return without
// deleting it. This test uses the "expected 1 file" path.
func TestFVExtractChartTempDirLeak(t *testing.T) {
	bin := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(bin, "helm"), []byte(fvFakeHelmPullTwoFiles), 0o755))
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	tmp := t.TempDir()
	t.Setenv("TMPDIR", tmp)

	// The archive cache is in its own folder, so that only the temporary folders are in TMPDIR.
	client := NewClient("https://charts.example.com", HelmCreds{}, false, "", "", WithChartPaths(utilio.NewRandomizedTempPaths(t.TempDir())))
	_, closer, err := client.ExtractChart(t.Context(), "chart", "1.0.0", false, 0, false)
	require.Error(t, err)
	require.Nil(t, closer)

	entries, rerr := os.ReadDir(tmp)
	require.NoError(t, rerr)
	assert.Empty(t, entries, "a failed ExtractChart must delete its temporary folders")
}
