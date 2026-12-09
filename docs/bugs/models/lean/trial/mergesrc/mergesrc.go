// Package mergesrc is a verbatim copy of mergeSourceParameters
// (reposerver/repository/repository.go:1619, argo-cd master 98e352c2a), with
// stand-in types for ApplicationSource and the helpers that need other packages.
// It has no contract, so `go2lean check` does not translate it: use
// `go2lean needs -all ./mergesrc`.
package mergesrc

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
)

const (
	repoSourceFile = ".argocd-source.yaml"
	appSourceFile  = ".argocd-source-%s.yaml"
)

type ApplicationSource struct {
	RepoURL        string
	Path           string
	TargetRevision string
	Chart          string
}

func (s *ApplicationSource) DeepCopy() *ApplicationSource { c := *s; return &c }

func mergeSourceParameters(source *ApplicationSource, path, appName string) error {
	repoFilePath := filepath.Join(path, repoSourceFile)
	overrides := []string{repoFilePath}
	if appName != "" {
		overrides = append(overrides, filepath.Join(path, fmt.Sprintf(appSourceFile, appName)))
	}

	merged := *source.DeepCopy()

	for _, filename := range overrides {
		info, err := os.Stat(filename)
		switch {
		case os.IsNotExist(err):
			continue
		case info != nil && info.IsDir():
			continue
		case err != nil:
			// filename should be part of error message here
			return err
		}

		data, err := json.Marshal(merged)
		if err != nil {
			return fmt.Errorf("%s: %w", filename, err)
		}
		patch, err := os.ReadFile(filename)
		if err != nil {
			return fmt.Errorf("%s: %w", filename, err)
		}
		patch, err = patch, nil // MODEL: yaml.YAMLToJSON
		if err != nil {
			return fmt.Errorf("%s: %w", filename, err)
		}
		data, err = data, nil // MODEL: jsonpatch.MergePatch
		if err != nil {
			return fmt.Errorf("%s: %w", filename, err)
		}
		err = json.Unmarshal(data, &merged)
		if err != nil {
			return fmt.Errorf("%s: %w", filename, err)
		}
	}

	// make sure only config management tools related properties are used and ignore everything else
	merged.Chart = source.Chart
	merged.Path = source.Path
	merged.RepoURL = source.RepoURL
	merged.TargetRevision = source.TargetRevision

	*source = merged
	return nil
}
