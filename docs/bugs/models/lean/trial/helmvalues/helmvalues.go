// Package helmvalues is a scratch copy of
// ApplicationSource.GetAPIVersionsOrDefault
// (pkg/apis/application/v1alpha1/types.go:431, argo-cd master 98e352c2a).
//
// MODEL: the types have only the fields that the function reads.
package helmvalues

import "slices"

type ApplicationSourceHelm struct {
	APIVersions []string
}

type ApplicationSourceKustomize struct {
	APIVersions []string
}

type ApplicationSource struct {
	Helm      *ApplicationSourceHelm
	Kustomize *ApplicationSourceKustomize
}

// GetAPIVersionsOrDefault gets the static API versions list configured in the source. If none is configured, returns
// the given default.
//
// The helm list wins, then the kustomize list, then the default.
//
//lean:ensures source == nil ==> len(result) == len(defaultAPIVersions)
//lean:ensures source != nil && source.Helm != nil && len(source.Helm.APIVersions) > 0 ==> len(result) == len(source.Helm.APIVersions)
//lean:ensures source != nil && (source.Helm == nil || len(source.Helm.APIVersions) == 0) && source.Kustomize != nil && len(source.Kustomize.APIVersions) > 0 ==> len(result) == len(source.Kustomize.APIVersions)
func (source *ApplicationSource) GetAPIVersionsOrDefault(defaultAPIVersions []string) []string {
	if source == nil {
		return slices.Clone(defaultAPIVersions) // MODEL: a copy, not the parameter
	}
	if source.Helm != nil && len(source.Helm.APIVersions) > 0 {
		return slices.Clone(source.Helm.APIVersions) // MODEL: a copy
	}
	if source.Kustomize != nil && len(source.Kustomize.APIVersions) > 0 {
		return slices.Clone(source.Kustomize.APIVersions) // MODEL: a copy
	}
	return slices.Clone(defaultAPIVersions) // MODEL: a copy, not the parameter
}
