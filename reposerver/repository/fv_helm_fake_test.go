//go:build fv

package repository

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/api/resource"

	"github.com/argoproj/argo-cd/v3/pkg/apis/application/v1alpha1"
	"github.com/argoproj/argo-cd/v3/reposerver/apiclient"
	"github.com/argoproj/argo-cd/v3/util/git"
)

// fvInstallFake puts an executable script with the given name first on the PATH.
// @BT@ in the script is a backtick. FV_DIR is the folder where the scripts write their log.
func fvInstallFake(t *testing.T, name, script string) string {
	t.Helper()
	binDir := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(binDir, name), []byte(strings.ReplaceAll(script, "@BT@", "`")), 0o755))
	stateDir := t.TempDir()
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("FV_DIR", stateDir)
	return stateDir
}

// fvHelmApp makes a Helm chart with one dependency in a new folder and returns the app path.
func fvHelmApp(t *testing.T) string {
	t.Helper()
	appPath := filepath.Join(t.TempDir(), "app")
	require.NoError(t, os.MkdirAll(appPath, 0o755))
	chart := "apiVersion: v2\nname: app\nversion: 0.1.0\ndependencies:\n- name: dep\n  version: 1.0.0\n  repository: https://charts.example.com\n"
	require.NoError(t, os.WriteFile(filepath.Join(appPath, "Chart.yaml"), []byte(chart), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(appPath, "values.yaml"), []byte("{}\n"), 0o644))
	return appPath
}

func fvGenerate(appPath, repoRoot string, source *v1alpha1.ApplicationSource, opts *v1alpha1.KustomizeOptions) error {
	q := apiclient.ManifestRequest{
		Repo: &v1alpha1.Repository{}, AppName: "app", ApplicationSource: source, KustomizeOptions: opts,
		ProjectName: "something", ProjectSourceRepos: []string{"*"},
	}
	_, err := GenerateManifests(context.Background(), appPath, repoRoot, "", &q, false, &git.NoopCredsStore{}, resource.MustParse("0"), nil)
	return err
}
