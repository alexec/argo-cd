//go:build fv

package kube

import (
	"os"
	"os/signal"
	"syscall"
	"testing"

	"github.com/go-logr/logr/funcr"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/io"
)

// TestFV19201ManifestTempFileLeak reproduces
// docs/bugs/causes/19201-manifest-temp-files-stay-in-dev-shm-after-an-error.md.
//
// createManifestFile makes a temporary file in io.TempDir (/dev/shm). When the
// write fails (the disk is full), or the log step fails, it returns an error
// and does not delete the file. The caller only deletes the file after a
// success, so the file stays.
func TestFV19201ManifestTempFileLeak(t *testing.T) {
	obj := &unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "v1",
		"kind":       "ConfigMap",
		"metadata":   map[string]any{"name": "cm"},
		"data":       map[string]any{"key": "a value that is longer than the file size limit of this test"},
	}}

	t.Run("write fails", func(t *testing.T) {
		dir := t.TempDir()
		old := io.TempDir
		io.TempDir = dir
		t.Cleanup(func() { io.TempDir = old })

		// A file size limit makes a write fail like a full /dev/shm does.
		signal.Ignore(syscall.SIGXFSZ)
		t.Cleanup(func() { signal.Reset(syscall.SIGXFSZ) })
		var limit syscall.Rlimit
		require.NoError(t, syscall.Getrlimit(syscall.RLIMIT_FSIZE, &limit))
		small := limit
		small.Cur = 10
		require.NoError(t, syscall.Setrlimit(syscall.RLIMIT_FSIZE, &small))
		_, err := createManifestFile(obj, funcr.New(func(string, string) {}, funcr.Options{}))
		require.NoError(t, syscall.Setrlimit(syscall.RLIMIT_FSIZE, &limit))

		require.Error(t, err)
		entries, rerr := os.ReadDir(dir)
		require.NoError(t, rerr)
		assert.Empty(t, entries, "the temporary file of a failed write must be deleted")
	})

	t.Run("log step fails", func(t *testing.T) {
		dir := t.TempDir()
		old := io.TempDir
		io.TempDir = dir
		t.Cleanup(func() { io.TempDir = old })

		// An object without a kind makes maybeLogManifest fail when V(1) is on.
		bad := &unstructured.Unstructured{Object: map[string]any{"metadata": map[string]any{"name": "x"}}}
		_, err := createManifestFile(bad, funcr.New(func(string, string) {}, funcr.Options{Verbosity: 1}))

		require.Error(t, err)
		entries, rerr := os.ReadDir(dir)
		require.NoError(t, rerr)
		assert.Empty(t, entries, "the temporary file of a failed log step must be deleted")
	})
}
