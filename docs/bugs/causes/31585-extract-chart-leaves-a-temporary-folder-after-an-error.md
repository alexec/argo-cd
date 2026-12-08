# `ExtractChart` leaves a temporary folder after some errors

**Severity: Low.** Each failed chart extraction of a Helm repository leaves one folder in the temporary folder of the repo server.

## Summary

`ExtractChart` makes a temporary folder at its start. It is the folder that the closer deletes after a success. Four error paths after it return without deleting it: the failed read of the password of the OCI registry, the failed read of the pull folder, a pull that does not give exactly 1 file, and a failed rename of the archive. The other error paths delete it. The archive itself is safe: the lock of the key covers the check and the rename, and the rename is atomic.

## Location

Commit `7cf2459ed` (the same code as `master` 9ed20acb8).

- `util/helm/client.go:206` (`ExtractChart`): `files.CreateTempDir`.
- `util/helm/client.go:262` (OCI password error), `:292` (`os.ReadDir` error), `:294-295` (`len(infos) != 1`), `:300-302` (rename error): return with no `os.RemoveAll(tempDir)`.

## Property

When `ExtractChart` returns an error, all its temporary folders are deleted. Model: invariant `NoLeak`. The model also checks that the archive is never partial: `NoPartialArchive`, which holds (`ChartExtractArchive.cfg`). So the "archive already exists" and partial archive cases of #8008 are not possible in this code (the #8008 report is about kustomize).

## How found

`docs/bugs/models/tla/helm/ChartExtract.tla`, `ChartExtractLeak.cfg`.

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 2 to 5 | Request 1: temp folder, lock, no archive, the pull gives a wrong file count | `client.go:206`, `217`, `221`, `294` | error returned, temp folder stays |
| 6 to 9 | Request 2 does the same | same | second folder stays |

## Go test

`util/helm/fv_31585_extract_chart_temp_dir_leak_test.go`, test `TestFVExtractChartTempDirLeak`. A fake `helm pull` writes 2 files. It fails at commit `7cf2459ed`:

```text
Error:      	Should be empty, but was [d ae614a06-9445-4684-80da-366b58fbddf5/]
Messages:   	a failed ExtractChart must delete its temporary folders
--- FAIL: TestFVExtractChartTempDirLeak (0.01s)
```

I tested only the "expected 1 file" path. The other three have the same shape in the code. Confidence: high.

## Impact

A small folder (empty or with a chart) for each failed extraction, until the pod restarts. No issue reports it. No workaround is needed.

## Proposed fix

Delete the folder in a `defer` when the function returns an error.

```diff
diff --git a/util/helm/client.go b/util/helm/client.go
index 142386594..ab57279e0 100644
--- a/util/helm/client.go
+++ b/util/helm/client.go
@@ -194,7 +194,7 @@ func untarChart(ctx context.Context, tempDir string, cachedChartPath string, man
 	return files.Untgz(tempDir, reader, manifestMaxExtractedSize, false)
 }
 
-func (c *nativeHelmChart) ExtractChart(ctx context.Context, chart string, version string, passCredentials bool, manifestMaxExtractedSize int64, disableManifestMaxExtractedSize bool) (string, utilio.Closer, error) {
+func (c *nativeHelmChart) ExtractChart(ctx context.Context, chart string, version string, passCredentials bool, manifestMaxExtractedSize int64, disableManifestMaxExtractedSize bool) (_ string, _ utilio.Closer, retErr error) {
 	// always use Helm V3 since we don't have chart content to determine correct Helm version
 	helmCmd, err := NewCmdWithVersion("", c.enableOci, c.proxy, c.noProxy)
 	if err != nil {
@@ -208,9 +208,15 @@ func (c *nativeHelmChart) ExtractChart(ctx context.Context, chart string, versio
 		return "", nil, fmt.Errorf("error creating temporary directory: %w", err)
 	}
 
+	// Delete the temporary folder on every error return.
+	defer func() {
+		if retErr != nil {
+			_ = os.RemoveAll(tempDir)
+		}
+	}()
+
 	cachedChartPath, err := c.getCachedChartPath(chart, version)
 	if err != nil {
-		_ = os.RemoveAll(tempDir)
 		return "", nil, fmt.Errorf("error getting cached chart path: %w", err)
 	}
 
```

With the fix, the Go test passes, and the fixed model finds no error (`ChartExtractLeakFixed.cfg`).

## Related issues

- #8008 (32 👍): the archive cannot be partial in this code.
