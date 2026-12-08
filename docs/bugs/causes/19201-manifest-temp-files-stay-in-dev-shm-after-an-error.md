# Manifest temporary files stay in `/dev/shm` after an error in the application controller

**Severity: Medium.** After `/dev/shm` is full once, failed writes leave files that keep it full. All the syncs and server-side diffs of the controller then fail until the pod restarts.

## Summary

The application controller writes each manifest to a temporary file in `/dev/shm` before it runs kubectl code on it. `createManifestFile` makes the file, then writes it. When the write fails (for example, `/dev/shm` is full), or when the log step fails, the function returns an error and does not delete the file. The caller deletes the file only after a success. So each failure leaves a file, and a failed write can leave partial data that takes room. A comment in #19201 reports about 15,000 files in `/dev/shm` for 10 apps, and that a restart of the pod fixes it. This matches. The model does not show what fills `/dev/shm` the first time: this is the number of manifests that run together.

## Location

Commit `7cf2459ed` (`createManifestFile` is the same on `master` 9ed20acb8).

- `gitops-engine/pkg/utils/kube/resource_ops.go:183` (`createManifestFile`): `os.CreateTemp(io.TempDir, "")`.
- `gitops-engine/pkg/utils/kube/resource_ops.go:187-194`: three returns after the creation. None deletes the file.
- `gitops-engine/pkg/utils/kube/resource_ops.go:225-229`: the caller deletes the file only after `createManifestFile` returns without error.
- `gitops-engine/pkg/utils/io/io.go:8-14`: `TempDir` is `/dev/shm` if it exists.

## Property

When an operation ends, its temporary manifest file does not exist. Model: invariant `NoLeak`.

## How found

`docs/bugs/models/tla/helm/ManifestTemp.tla` with `ManifestTempLeak.cfg` (3 operations, room for 1 manifest).

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 2, 3 | Operation 1 creates and writes its file | `resource_ops.go:183`, `187` | room is full |
| 4, 5 | Operation 2 creates its file. The write fails | `resource_ops.go:183`, `187` | error returned, file stays |
| 6, 7 | Operation 3 does the same | same | second file stays |
| 8 | Operation 1 ends and deletes its file | `resource_ops.go:229` | 2 files stay for ever |

## Go test

`gitops-engine/pkg/utils/kube/fv_19201_manifest_temp_file_leak_test.go`, test `TestFV19201ManifestTempFileLeak`. Run it from the `gitops-engine` folder. One sub-test limits the file size to make the write fail. The other makes the log step fail. It fails at commit `7cf2459ed`:

```text
--- FAIL: TestFV19201ManifestTempFileLeak/write_fails
    Error:      	Should be empty, but was [- 556347930]
    Messages:   	the temporary file of a failed write must be deleted
--- FAIL: TestFV19201ManifestTempFileLeak/log_step_fails
    Error:      	Should be empty, but was [- 1050877916]
    Messages:   	the temporary file of a failed log step must be deleted
```

**Limits.** The test makes the write fail with a file-size limit, not with a full tmpfs. I did not find which failure started the leak in the report of 15,000 files. Other leak sources, such as a process kill, are not in the model. The request of the issue (a setting for the temporary folder) is a feature that this result does not cover. Confidence: high that the leak exists; medium that it is the cause in the field reports.

## Impact

The controller keeps working until `/dev/shm` (64 MiB by default in a container) is full. After that, each failed write leaves a file and the controller does not recover. Workarounds: a larger `/dev/shm` (`emptyDir` with `medium: Memory`), or restart the pod.

## Proposed fix

Delete the file when a step after the creation fails.

```diff
diff --git a/gitops-engine/pkg/utils/kube/resource_ops.go b/gitops-engine/pkg/utils/kube/resource_ops.go
index c21dca82b..4717dd623 100644
--- a/gitops-engine/pkg/utils/kube/resource_ops.go
+++ b/gitops-engine/pkg/utils/kube/resource_ops.go
@@ -175,7 +175,7 @@ func maybeLogManifest(manifestBytes []byte, log logr.Logger) error {
 	return nil
 }
 
-func createManifestFile(obj *unstructured.Unstructured, log logr.Logger) (*os.File, error) {
+func createManifestFile(obj *unstructured.Unstructured, log logr.Logger) (_ *os.File, retErr error) {
 	manifestBytes, err := json.Marshal(obj)
 	if err != nil {
 		return nil, fmt.Errorf("failed to marshal object: %w", err)
@@ -184,6 +184,12 @@ func createManifestFile(obj *unstructured.Unstructured, log logr.Logger) (*os.Fi
 	if err != nil {
 		return nil, fmt.Errorf("failed to generate temp file for manifest: %w", err)
 	}
+	defer func() {
+		if retErr != nil {
+			_ = manifestFile.Close()
+			io.DeleteFile(manifestFile.Name())
+		}
+	}()
 	if _, err = manifestFile.Write(manifestBytes); err != nil {
 		return nil, fmt.Errorf("failed to write manifest: %w", err)
 	}
```

With the fix, the Go test passes, and the fixed model finds no error (`ManifestTempLeakFixed.cfg`).

## Related issues

- #18122, #11564, #8008, #5107 are in the same group (temporary files), but have other causes.
