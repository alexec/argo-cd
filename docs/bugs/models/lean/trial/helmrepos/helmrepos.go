// Package helmrepos is a scratch copy of reposerver/repository/repository.go
// (argo-cd master 98e352c2a): getHelmRepos (line 1079) and getRepoCredential
// (line 1396). Go 1.27.4, go2lean v0.5.0 trial.
//
// MODEL changes: the types Repository, RepoCreds, HelmRepository are reduced to
// the fields that the two functions use; oci.URLPrefix is a constant; the call
// of repo.GetHelmCreds() is a stub; getHelmDependencyRepos (it reads Chart.yaml
// from the disk) is a stub with no body.
package helmrepos

import (
	"fmt"
	"strings"
)

const urlPrefix = "oci://" // MODEL: oci.URLPrefix

// MODEL: v1alpha1.Repository, only the fields that getHelmRepos uses.
type Repository struct {
	Repo                     string
	Name                     string
	Type                     string
	Username                 string
	Password                 string
	SSHPrivateKey            string
	TLSClientCertData        string
	TLSClientCertKey         string
	EnableOCI                bool
	UseAzureWorkloadIdentity bool
	InsecureOCIForceHttp     bool
}

// MODEL: v1alpha1.RepoCreds, only the fields that getHelmRepos uses.
type RepoCreds struct {
	URL                      string
	Type                     string
	Username                 string
	Password                 string
	SSHPrivateKey            string
	TLSClientCertData        string
	TLSClientCertKey         string
	EnableOCI                bool
	UseAzureWorkloadIdentity bool
	InsecureOCIForceHttp     bool
}

// MODEL: helm.HelmRepository, with the credentials as the fields of the repository.
type HelmRepository struct {
	Name                 string
	Repo                 string
	Username             string
	Password             string
	EnableOci            bool
	InsecureOCIForceHttp bool
}

// MODEL: Repository.GetHelmCreds (v1alpha1/repository_types.go:307) returns helm.Creds.
func (repo *Repository) GetHelmCreds() (string, string) {
	return repo.Username, repo.Password
}

// MODEL: net/url.Parse has no model. It fails for an invalid URL.
func urlParse(raw string) error {
	return nil
}

// MODEL: the original reads Chart.yaml and requirements.yaml of appPath.
func getHelmDependencyRepos(appPath string) ([]Repository, error) {
	return nil, nil
}

func getHelmRepos(appPath string, repositories []Repository, helmRepoCreds []RepoCreds) ([]HelmRepository, error) {
	dependencies, err := getHelmDependencyRepos(appPath)
	if err != nil {
		return nil, fmt.Errorf("error retrieving helm dependency repos: %w", err)
	}
	reposByName := make(map[string]Repository)
	reposByURL := make(map[string]Repository)
	for _, repo := range repositories {
		reposByURL[strings.TrimPrefix(repo.Repo, urlPrefix)] = repo
		if repo.Name != "" {
			reposByName[repo.Name] = repo
		}
	}

	repos := make([]HelmRepository, 0)
	for _, dep := range dependencies {
		// find matching repo credentials by URL or name
		repo, ok := reposByURL[dep.Repo]
		if !ok && dep.Name != "" {
			repo, ok = reposByName[dep.Name]
		}
		if !ok {
			// if no matching repo credentials found, use the repo creds from the credential list
			repo = Repository{Repo: dep.Repo, Name: dep.Name, EnableOCI: dep.EnableOCI}
			if repositoryCredential, found := getRepoCredential(helmRepoCreds, dep.Repo); found {
				repo.EnableOCI = repositoryCredential.EnableOCI
				repo.Password = repositoryCredential.Password
				repo.Username = repositoryCredential.Username
				repo.SSHPrivateKey = repositoryCredential.SSHPrivateKey
				repo.TLSClientCertData = repositoryCredential.TLSClientCertData
				repo.TLSClientCertKey = repositoryCredential.TLSClientCertKey
				repo.UseAzureWorkloadIdentity = repositoryCredential.UseAzureWorkloadIdentity
				repo.InsecureOCIForceHttp = repositoryCredential.InsecureOCIForceHttp
			} else if repo.EnableOCI {
				// finally if repo is OCI and no credentials found, use the first OCI credential matching by hostname
				// see https://github.com/argoproj/argo-cd/issues/14636
				for _, cred := range repositories {
					if err = urlParse(urlPrefix + dep.Repo); err != nil { // MODEL: url.Parse
						continue
					}
					// if the repo is OCI, don't match the repository URL exactly, but only as a dependent repository prefix just like in the getRepoCredential function
					// see https://github.com/argoproj/argo-cd/issues/12436
					if cred.EnableOCI && (strings.HasPrefix(dep.Repo, cred.Repo) || strings.HasPrefix(cred.Repo, dep.Repo)) || (cred.Type == "oci" && (strings.HasPrefix(urlPrefix+dep.Repo, cred.Repo) || strings.HasPrefix(cred.Repo, urlPrefix+dep.Repo))) {
						repo.Username = cred.Username
						repo.Password = cred.Password
						repo.UseAzureWorkloadIdentity = cred.UseAzureWorkloadIdentity
						repo.EnableOCI = true
						repo.InsecureOCIForceHttp = cred.InsecureOCIForceHttp
						break
					}
				}
			}
		}
		repos = append(repos, HelmRepository{Name: repo.Name, Repo: repo.Repo, Username: repo.Username, Password: repo.Password, EnableOci: repo.EnableOCI || repo.Type == "oci", InsecureOCIForceHttp: repo.InsecureOCIForceHttp})
	}
	return repos, nil
}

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
