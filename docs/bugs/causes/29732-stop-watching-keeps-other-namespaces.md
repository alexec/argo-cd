# stopWatching leaves the cached resources of the other namespaces, with no watch behind them

**Severity: Low.** With an explicit `namespaces` list in the cluster secret, a "not found" answer for one namespace stops the watches of all the namespaces for that kind. The cache keeps the resources of the other namespaces as if they were live. They do not change until the next full sync.

Issue: #29732 (0 👍). A fix is open: #29731.

## Summary

`sync` and `startMissingWatches` make one context for each group-kind. They start one watch for each namespace with this same context. `stopWatching(gk, ns)` calls `watchCancel()` of the group-kind, so it stops all the namespaces. It purges only the resources of `ns`. This is the same model as #29732 describes. The fix purges all namespaces of the group-kind.

## Location

Commit `1b39fe956` of `master`.

- `gitops-engine/pkg/cache/watch_engine.go:273-288` (`stopWatching`): `c.replaceResourceCache(gk, nil, ns)` purges one namespace.
- `gitops-engine/pkg/cache/watch_engine.go:153` and `:238` (`sync`, `startMissingWatches`): one context for each group-kind, shared by all its namespaces.

## Property

`NoOrphanCache`: when the cache is synced, each resource in the cache has a watch behind it.

## How found

`docs/bugs/models/tla/cache/ClusterCacheWatches.tla`, config `WatchSharedCtx.cfg` (TLC: `Invariant NoOrphanCache is violated`). `WatchSharedCtxFixed.cfg` (`FixShared`) finds no error.

## Go test

`gitops-engine/pkg/cache/fv_9339_watch_not_found_test.go`, test `TestFV29732StopWatchingKeepsOtherNamespaces`. It fails at commit `1b39fe956`:

```text
--- FAIL: TestFV29732StopWatchingKeepsOtherNamespaces (0.00s)
        	Error:      	Should be empty, but was 100
        	Messages:   	BUG: no watch of Pod is left, but the pod of namespace default is still in the cache
```

## Impact

Rare: it needs an explicit `namespaces` list and a "not found" answer for a kind in one namespace. The stale resources stay until the next full sync or the next `Invalidate`.

## Proposed fix

Purge all namespaces of the group-kind. This is the change of #29731 (the diff here is the same idea, written on this branch).

```diff
--- a/gitops-engine/pkg/cache/watch_engine.go
+++ b/gitops-engine/pkg/cache/watch_engine.go
@@ -289,8 +289,8 @@
 	return false
 }
 
-// stopWatching stops the watch for gk in namespace ns and purges that
-// namespace's resources. It isn't on syncEngine; see the note there.
+// stopWatching stops the watch for gk and purges its resources. ns is the
+// namespace of the watch that got "not found". It isn't on syncEngine; see the note there.
 func (e *watchEngine) stopWatching(gk schema.GroupKind, ns string) {
 	c := e.c
 	c.lock.Lock()
@@ -302,7 +302,9 @@
 		namespacedResources := maps.Clone(c.loadNamespacedResources())
 		delete(namespacedResources, gk)
 		c.namespacedResources.Store(&namespacedResources)
-		c.replaceResourceCache(gk, nil, ns)
+		// The watches of all namespaces of gk share one context, and watchCancel
+		// stopped all of them. Purge all namespaces, not only ns.
+		c.replaceResourceCache(gk, nil, "")
 		c.log.Info(fmt.Sprintf("Stop watching: %s not found", gk))
 	}
 }
```

With the fix, the test passes, and `go test ./pkg/cache/...` of gitops-engine passes.

## Related issues

- #29732 and #29731: the report and its fix.
- #9339: the same function, another effect (`9339-watch-not-found-removes-kind-for-good.md`).
