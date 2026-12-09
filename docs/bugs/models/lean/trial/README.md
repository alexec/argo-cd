# Trial of go2lean v0.5.0 for the 4 go2lean groups of #31585

This area is a trial, not a model of a bug. Each package is a scratch copy of code of `argoproj/argo-cd` `master` at `98e352c2a`, made with as few changes as possible. A `MODEL:` comment marks each change. `go2lean needs -all` ran on the real packages, from a clean export of `master`.

`hack/go2lean/check.sh trial` passes. It takes about 8 seconds when the Lean library is built (the first `check` on a new machine took 62 seconds).

| Package | Copy of | Result |
|---|---|---|
| `diffnorm` | `gitops-engine/pkg/diff/diff.go:619` `removeNamespaceAnnotation` | Remodelled with closed types. Proved. |
| `appname` | `util/argo/argo.go:1340-1370` `parseName`, `ParseFromQualifiedName`, `ParseInstanceName`, `AppInstanceName` | Translated with no change. 5 contracts proved. |
| `helmvalues` | `pkg/apis/application/v1alpha1/types.go:431` `GetAPIVersionsOrDefault` | 3 `slices.Clone` changes. 3 contracts proved. |
| `helmcreds` | `reposerver/repository/repository.go:1396` `getRepoCredential` | Returns a copy, not a pointer. 1 contract proved. |
| `helmrepos` | `reposerver/repository/repository.go:1079` `getHelmRepos` | No contract. Translates. The proof of "no panic" did not end in 35 minutes. |
| `mergesrc` | `reposerver/repository/repository.go:1619` `mergeSourceParameters` | No contract. Cannot be translated (see `go2lean needs -all`). |

## Limits that the trial found

- `any` that holds a map or a slice is not supported, and `any` cannot be in a struct or in a map value. So `unstructured.Unstructured` (`map[string]any`) cannot be translated. `diffnorm` uses a closed type for metadata. This changes the code, so it hides what `any` does.
- A function that returns a slice parameter, or a pointer that is not new, is not supported. `GetAPIVersionsOrDefault` needs a copy.
- A map of pointers, and a pointer into a slice that the function writes, are not supported (`getHelmRepos`, `getRepoCredential`).
- `strings.SplitN` has a model, but its spec has no fact such as "no separator gives the string". A contract about the parts of `parseName` needs a new Lean lemma.
- A string `+` needs a bound on the lengths (`//lean:requires len(s) < 1000000`).
- `go2lean check` translates and proves each function of a package that has a contract, also the ones with no contract. Put a function that cannot be proved in its own package.
