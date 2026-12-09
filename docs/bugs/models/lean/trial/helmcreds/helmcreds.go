// Package helmcreds is a scratch copy of getRepoCredential from
// reposerver/repository/repository.go (argo-cd master 98e352c2a, line 1396).
// getHelmRepos is in the package helmrepos, with no contract.
//
// MODEL changes: RepoCreds has only the fields that the function uses;
// oci.URLPrefix is a constant; the function returns a copy of the credential
// and a flag, not a pointer into the slice (so the write `cred.EnableOCI = true`
// does not change the caller's slice, as it does in the original).
package helmcreds

import "strings"

const urlPrefix = "oci://" // MODEL: oci.URLPrefix

// MODEL: v1alpha1.RepoCreds.
type RepoCreds struct {
	URL       string
	Type      string
	Username  string
	Password  string
	EnableOCI bool
}

// A list with no element has no credential.
//
//lean:requires len(repoURL) < 1000000
//lean:ensures len(repoCredentials) == 0 ==> !result1
func getRepoCredential(repoCredentials []RepoCreds, repoURL string) (RepoCreds, bool) { // MODEL: returns a copy
	for _, cred := range repoCredentials {
		if cred.Type != "oci" {
			if strings.HasPrefix(strings.TrimPrefix(repoURL, urlPrefix), cred.URL) {
				return cred, true
			}
		} else if strings.HasPrefix(urlPrefix+repoURL, cred.URL) {
			cred.EnableOCI = true
			return cred, true
		}
	}
	return RepoCreds{}, false
}
