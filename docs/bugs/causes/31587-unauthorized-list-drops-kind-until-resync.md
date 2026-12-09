# A 401 during a sync removes the kind from the cache, and the sync reports no error

**Severity: Medium.** When respectRBAC is `normal` and a list gets 401 (for example an expired token), the cache is marked as synced and has no resources of the kind. The kind returns at the next full sync (24 hours by default). Applications show their resources as missing in the meantime.

Request: #31587. Related: #28928 (a wave of 401 errors, another symptom).

## Summary

`isRestrictedResource` treats 401 (unauthorized) like 403 (forbidden). When a list fails with a restricted error and respectRBAC is `normal`, `sync` removes the kind from `apisMeta` and returns no error. A 403 means "this account has no permission for this kind". A 401 means "the credentials are not valid now". After a 401 the account may have the permission, and the next request may work. The sync keeps the empty state as a result, and `EnsureSynced` says the cache is synced. With respectRBAC `strict`, the access review also gets a 401, so the sync fails and retries, which is right.

## Location

Commit `1b39fe956` of `master`.

- `gitops-engine/pkg/cache/cluster.go:924-927` (`isRestrictedResource`): `IsForbidden(err) || IsUnauthorized(err)`.
- `gitops-engine/pkg/cache/watch_engine.go:178` (`sync`) and `:243` (`startMissingWatches`): a restricted list error removes the kind.

## Property

`Recovers`: when the environment is good for ever (the token is valid again), the cache becomes good for ever without a full resync.

## How found

`docs/bugs/models/tla/cache/ClusterCacheWatches.tla`, config `Unauthorized401Drops.cfg` (TLC: `Recovers` violated: the token expires, the sync drops the kind, the token is renewed, nothing lists the kind again). `Unauthorized401DropsFixed.cfg` (`Fix401`) and `Unauthorized401Strict.cfg` find no error. `PermGrantedLater.cfg` shows the same shape for a permission that is granted later: this is by design (see Impact).

## Go test

`gitops-engine/pkg/cache/fv_31587_unauthorized_test.go`, test `TestFV31587UnauthorizedListDropsKindForTheWholeSync`. It fails at commit `1b39fe956`:

```text
=== RUN   TestFV31587UnauthorizedListDropsKindForTheWholeSync
        	Error:      	Condition never satisfied
        	Messages:   	BUG: EnsureSynced returned no error, the cache is synced, and the pod is missing, although the API lists it (first sync error: <nil>)
--- FAIL: TestFV31587UnauthorizedListDropsKindForTheWholeSync (3.01s)
```

Run: `cd gitops-engine && go test -tags fv ./pkg/cache/ -run TestFV31587Unauthorized -count=1 -v`

## Impact

Needs respectRBAC `normal` (`resource.respectRBAC: normal`) and a 401 on a list during a sync: an exec credential plugin or a proxy that fails for a short time, or a token that expires. All kinds are dropped if the token is bad for the whole sync. The result is a cache with few or no resources. Applications then show resources as missing, until the next full sync or "Invalidate cache". There is no log line that says why, except the sync log. A 403 that is later fixed by a new permission gives the same state. This is the documented behaviour of respectRBAC (the permission is read at each sync), so it is not part of this fix.

## Proposed fix

Treat only 403 as "restricted". A 401 is an error: the sync fails, `EnsureSynced` returns the error, and the next call syncs again after `ClusterRetryTimeout`.

```diff
--- a/gitops-engine/pkg/cache/cluster.go
+++ b/gitops-engine/pkg/cache/cluster.go
@@ -921,9 +924,12 @@
 	return nil
 }
 
-// isRestrictedResource checks if the kube api call is unauthorized or forbidden
+// isRestrictedResource checks if the kube api call is forbidden. A 401 (unauthorized)
+// means the credentials are not valid now, for example an expired token. It says nothing
+// about the permission to list the kind, so it is an error that the caller retries, and
+// not a reason to drop the kind until the next full sync.
 func (c *store) isRestrictedResource(err error) bool {
-	return c.respectRBAC != RespectRbacDisabled && (apierrors.IsForbidden(err) || apierrors.IsUnauthorized(err))
+	return c.respectRBAC != RespectRbacDisabled && apierrors.IsForbidden(err)
 }
 
 // checkPermission runs a self subject access review to check if the controller has permissions to list the resource
```

With the fix, the test passes, and `go test ./pkg/cache/...` of gitops-engine passes. Limit: a Kubernetes API server that answers 401 where 403 is meant (some proxies do) now fails the sync for such a kind, instead of dropping it. The maintainers must decide if they want this. The model shows the cost of each choice.

## Related issues

- #28928 (0 👍): a wave of 401 errors on 90 kinds; this bug is not the cause of its deadlock (see `31587-cluster-cache.md`), but it shares the trigger.
- #31587: request for the model.
