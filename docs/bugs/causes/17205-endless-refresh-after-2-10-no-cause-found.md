# Endless refreshing after the update to 2.10.0: no cause found

**Severity: Medium.** Not confirmed. The reporter sees a refresh that does not end, and the error "application refresh deadline exceeded" after 60 seconds.

## Summary

No cause found on `master`. The refresh of the UI sets the refresh annotation and a timestamp annotation. The server waits for the controller to remove the annotation, up to a deadline. The model checks the code that handles the annotation, and finds no lost request and no endless loop.

## Location

Commit `9ed20acb8`. Code that the model covers:

- `util/argo/argo.go:326-362` (`RefreshApp`): annotation with a nano-second timestamp.
- `controller/appcontroller.go:2519-2562` (`needRefreshAppStatus`): the reason is the annotation, then the expiry, then the in-memory request.
- `controller/appcontroller.go:2759-2830` (`handleRefreshAnnotation`): removes the annotation with a test on the timestamp. If a new request came in during the refresh, the annotation stays and a new refresh runs.
- `controller/appcontroller.go:1038-1065` (`requestAppRefresh`, `isRefreshRequested`).
- `server/application/application.go:900-910`: the wait for the annotation to go, with the deadline.

## Property

`RefreshNotLost`: when the annotation is gone, a refresh read the state after the last request. `Quiesces`: the refreshes stop when nothing changes.

## How found

`docs/bugs/models/tla/operation/OperationRefresh.tla`, config `RefreshRequest.cfg` (two user requests, auto-sync, one controller). Result: no error.

## Counterexample

None.

## Go test

None. I found no failing behavior to reproduce.

## Impact

The model has limits. It has no repo server, no work queue rate limit, no sharding, and no informer lag. The reports for 2.10.x (all in 2024) mention the sharding change of 2.10 (`#17124`), many apps per controller, and slow repo servers. In those cases the refresh may take more than 60 seconds, and the server gives the deadline error. This is a delay, not a loop in the code that I model. The 2.10 code is not on `master`. Confidence: low that no bug exists. Only the annotation logic is checked.

## Proposed fix

None.

## Related issues

- #17124: the sharding change in 2.10.
- #17155: also reports problems with several controllers.
