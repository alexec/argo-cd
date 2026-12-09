# A "not found" answer to a watch removes the kind from the cache, and nothing brings it back

**Severity: Medium.** After a short network or gateway failure, all the resources of a kind (or of all kinds) disappear from the cache and from the UI. They stay away until the next full sync (24 hours by default), a CRD event, or a manual "Invalidate cache".

Issue: #9339 (12 👍, "Cluster cache API count missing on connection drop"). Related: #31587.

## Summary

When a watch request gets "not found" (404), `watchEvents` calls `stopWatching`. `stopWatching` cancels the watch, removes the group-kind from `apisMeta`, and removes its resources from the cache. This is right when the CRD was deleted. A gateway or proxy (the issue uses the Anthos connect gateway) also answers 404 to every request while its agent is down. `stopWatching` then removes every kind, and the log has `Stop watching: <kind> not found` for each. When the gateway works again, nothing starts the watches: only `startMissingWatches` does this, and it runs after a CRD or APIService event. The cache shows only the resources that the sync loaded for kinds that were not stopped.

## Location

Commit `1b39fe956` of `master`.

- `gitops-engine/pkg/cache/watch_engine.go:360-366` (`watchEvents`): `if apierrors.IsNotFound(err) { e.stopWatching(...) }` with no check that the kind is really gone.
- `gitops-engine/pkg/cache/watch_engine.go:273-288` (`stopWatching`): removes the group-kind and purges the cache.
- `gitops-engine/pkg/cache/watch_engine.go:212` (`startMissingWatches`): the only way back, called after a CRD or APIService event.

## Property

`Recovers`: when the environment is good for ever, the cache becomes good for ever (it watches each kind and holds the objects), without a full resync.

## How found

`docs/bugs/models/tla/cache/ClusterCacheWatches.tla`, config `WatchNotFoundStaysDown.cfg` (TLC: `Temporal properties were violated`, property `Recovers`). `WatchNotFoundStaysDownFixed.cfg` (`FixStop`) finds no error. The model also shows that a CRD that goes away and comes back recovers (`WatchSharedCtxFixed.cfg`): the Added event starts the watch.

## Counterexample

| State | Step | Go code | Result |
|---|---|---|---|
| 2 | `Gw404` | the gateway answers 404 to watches | `gw404 = TRUE` |
| 3 | `Sync` | `sync` lists, starts the watches | cache and watches are complete |
| 4 | `WatchNotFound` | the watch gets 404, `stopWatching` | no watch, cache empty, `inMeta = FALSE` |
| 6 | `Gw404` | the gateway works again | environment is good |
| 7 | stuttering | no step starts a watch (no CRD event) | `Recovers` fails |

## Go test

`gitops-engine/pkg/cache/fv_9339_watch_not_found_test.go`, test `TestFV9339WatchNotFoundRemovesKindForGood`. It fails at commit `1b39fe956`:

```text
=== RUN   TestFV9339WatchNotFoundRemovesKindForGood
E1209 ... retrywatcher.go:176] "Watch failed" err="pods \"\" not found"
        	Error:      	Condition never satisfied
        	Messages:   	BUG: the API answers again, but the cache opens no Pod watch (and stopWatching removed the pods): only a CRD event, Invalidate or the 24 hour resync brings them back
--- FAIL: TestFV9339WatchNotFoundRemovesKindForGood (6.21s)
```

Run: `cd gitops-engine && go test -tags fv ./pkg/cache/ -run TestFV9339 -count=1 -v`

## Impact

Users see missing resources, wrong "Missing" and OutOfSync states, and an empty resource count for the cluster (the screenshots of #9339). "Invalidate cache" fixes it, as the reporter says. The log has one `Stop watching` line for each kind. A user with a direct connection is affected only when a kind really goes away and comes back with no CRD event (rare).

## Proposed fix

Before `stopWatching`, ask discovery if the kind is still served. If it is, or if discovery fails, keep the watch: the retry watcher tries again. A deleted CRD is not served, so the old behaviour stays for it.

```diff
--- a/gitops-engine/pkg/cache/watch_engine.go
+++ b/gitops-engine/pkg/cache/watch_engine.go
@@ -270,6 +270,25 @@
 	return nil
 }
 
+// isServed reports whether discovery lists the kind of api. It returns true when
+// discovery fails: the answer is not known, so the watch stays.
+func (e *watchEngine) isServed(api kube.APIResourceInfo) bool {
+	c := e.c
+	c.lock.RLock()
+	kubectl, config, filter := c.kubectl, c.config, c.settings.ResourcesFilter
+	c.lock.RUnlock()
+	apis, err := kubectl.GetAPIResources(config, true, filter)
+	if err != nil {
+		return true
+	}
+	for i := range apis {
+		if apis[i].GroupKind == api.GroupKind {
+			return true
+		}
+	}
+	return false
+}
+
 // stopWatching stops the watch for gk in namespace ns and purges that
 // namespace's resources. It isn't on syncEngine; see the note there.
 func (e *watchEngine) stopWatching(gk schema.GroupKind, ns string) {
@@ -361,7 +380,11 @@
 			WatchFuncWithContext: func(ctx context.Context, options metav1.ListOptions) (watch.Interface, error) {
 				options.LabelSelector = api.LabelSelector
 				res, err := resClient.Watch(ctx, options)
-				if apierrors.IsNotFound(err) {
+				// A "not found" answer can come from a gateway or a proxy while its
+				// agent is down. Stop the watch only if discovery no longer lists the
+				// kind. Else the retry watcher tries again. Nothing starts a watch
+				// that stopWatching removed before the next CRD event or full sync.
+				if apierrors.IsNotFound(err) && !e.isServed(api) {
 					e.stopWatching(api.GroupKind, ns)
 				}
 				//nolint:wrapcheck // wrap outside the retry
```

With the fix, the test passes, and `go test ./pkg/cache/...` of gitops-engine passes. The fixed model finds no error. Limit: if a gateway also answers 404 to discovery and discovery returns an empty list without an error, the check says "gone", and the kind is stopped as before.

## Related issues

- #9339 (12 👍): this bug. The comments there say that "Invalidate cache" brings the resources back, which fits.
- #29732: `stopWatching` also leaves stale data in other namespaces (`29732-stop-watching-keeps-other-namespaces.md`).
- #31587: request for the model.
