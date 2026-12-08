# The refresh that the server asks for after a cache miss does not write the lost key, so the second read fails with "cache: key is missing"

**Severity: Medium.** Users of the UI and the CLI get the error `cache: key is missing` for an app, with no way to repair it except to wait or to restart the controller. The app is healthy.

## Summary

When Redis loses one key of an app (managed resources or resource tree), the API server gets a miss. `getCachedAppState` then asks for a refresh and reads again. The controller reconciles and calls `Set` with the same value. The two-level client skips this write when its in-memory copy is the same and fresh (less than half of the 1 hour TTL is used). The only check against a Redis that lost data is the marker key. It detects the loss of all data. It does not detect the loss of one key. So the key stays missing, and the second read fails. The key comes back at the next write after half of the TTL, up to 30 minutes later, or when the value changes.

## Location

Commit `9ed20acb8` of `master`. The files are the same on this branch.

- `util/cache/twolevelclient.go:63-82` (`Set`): skips the write if `has && isFresh && !externalCacheWasReset()`.
- `util/cache/twolevelclient.go:107-117` (`isFresh`): the in-memory copy is fresh for the first half of the TTL.
- `util/cache/twolevelclient.go:122-151` (`externalCacheWasReset`): checks only the marker key, at most every 30 seconds.
- `server/application/application.go:1516-1537` (`getCachedAppState`): one refresh, one retry, then the error.
- `controller/appcontroller.go:2350` and `:510-535` (`setAppManagedResources`): the write after the refresh.

## Property

After a write, a reader gets a miss only after the key expires (`RetryFindsKey` in the model). The server asked for a refresh, so the key that the controller has just written must be there.

## How found

`docs/bugs/models/tla/cache/AppStateCache.tla` with `LoseKey.cfg` (one key lost, marker kept) and `FlushInCheckWindow.cfg` (Redis flushed less than 30 seconds after the last marker check). The model has the Redis key and marker, the in-memory copy, the TTL in 3 steps, the 30 second check, and one request of the server (miss, refresh, retry). `...Fixed.cfg` turns on the fix.

## Counterexample

`LoseKey.cfg`:

| State | Step | Go code | Result |
|---|---|---|---|
| 1 | start | the controller wrote the key; the marker is checked | redis has the key |
| 2 | `LoseKey` | Redis loses the key (failover to a replica that was behind, eviction, or a delete by another process) | marker kept, in-memory copy kept |
| 3 | `ReadMiss` | `getCachedAppState` gets `ErrCacheMiss` | phase = refreshing |
| 4 | `Refresh` | the controller calls `Set` with the same value; `has` and `isFresh` are true and the marker is there | write skipped, key still missing |
| 5 | `Retry` | `getFromCache()` again | error "key is missing" |

`FlushInCheckWindow.cfg` is the same with a flush of Redis within 30 seconds after the last marker check. The check is not due, so the flush is not seen. An existing test (`TestTwoLevelClient_ExternalCacheCheckIsRateLimited`) asserts this miss as the expected behaviour.

## Go test

`util/cache/fv_9622_lost_key_not_rewritten_test.go`, test `TestFV9622LostKeyIsNotRewrittenByRefresh`. It uses the real two-level client and a Redis server (miniredis). It fails at commit `9ed20acb8`:

```text
=== RUN   TestFV9622LostKeyIsNotRewrittenByRefresh
    fv_9622_lost_key_not_rewritten_test.go:43: 
        	Error Trace:	/home/agents/argo-cd/.agents/worktrees/group-cluster-cache-other/util/cache/fv_9622_lost_key_not_rewritten_test.go:43
        	Error:      	Received unexpected error:
        	            	cache: key is missing
        	Test:       	TestFV9622LostKeyIsNotRewrittenByRefresh
        	Messages:   	BUG: the refresh did not write the key again; the key is missing 1 hour before its expiry
--- FAIL: TestFV9622LostKeyIsNotRewrittenByRefresh (0.00s)
FAIL
FAIL	github.com/argoproj/argo-cd/v3/util/cache	0.019s
FAIL
```

Run: `go test -tags fv ./util/cache/ -run TestFV9622 -count=1 -v`

## Impact

Users see `error getting cached app managed resources: cache: key is missing` or the same for the resource tree. The reports on #9622 (the Redis restart, the node upgrade, "random" misses) match this. Most reports are for Redis HA or a Redis restart. A failover to a replica that was behind loses the newest keys and keeps the old marker. A flush of the whole Redis is also repaired late: only the first `Set` after the next check finds it. Other apps that reconciled in the 30 second window stay missing until their next reconcile.

Confidence: high that the behaviour exists and that it gives this error. Medium that it is the cause for most reporters. I could not check the version mix (the `:latest` tag) and the compression mismatch that other comments name. The old versions in the reports (2.3 to 2.12) did not have the marker check from #24492 or the TTL refresh from #26710, so more cases applied to them. Workaround: restart the application controller, or change the app.

## Proposed fix

Before the two-level client skips a write, it asks Redis if the key exists (one `EXISTS` command, no payload). The traffic that the skip saves is the payload, so the saving stays. If the external cache cannot answer, the client behaves as before.

```diff
diff --git a/util/cache/redis.go b/util/cache/redis.go
index cd3901a94..cf3b97e63 100644
--- a/util/cache/redis.go
+++ b/util/cache/redis.go
@@ -157,6 +157,15 @@ func (r *redisCache) Get(key string, obj any) error {
 	return r.unmarshal(data, obj)
 }
 
+// Exists reports whether the key is in Redis, without reading its value.
+func (r *redisCache) Exists(key string) (bool, error) {
+	n, err := r.client.Exists(context.TODO(), r.getKey(key)).Result()
+	if err != nil {
+		return false, fmt.Errorf("failed to check key: %w", err)
+	}
+	return n > 0, nil
+}
+
 func (r *redisCache) Delete(key string) error {
 	return r.cache.Delete(context.TODO(), r.getKey(key))
 }
diff --git a/util/cache/twolevelclient.go b/util/cache/twolevelclient.go
index c62e26597..815b95cdf 100644
--- a/util/cache/twolevelclient.go
+++ b/util/cache/twolevelclient.go
@@ -62,7 +62,7 @@ func (c *twoLevelClient) Rename(oldKey string, newKey string, expiration time.Du
 // it is fresh and the external cache has not been reset.
 func (c *twoLevelClient) Set(item *Item) error {
 	has, err := c.inMemoryCache.HasSame(item.Key, item.Object)
-	if has && c.isFresh(item) && !c.externalCacheWasReset() {
+	if has && c.isFresh(item) && !c.externalCacheWasReset() && c.externalCacheHasKey(item.Key) {
 		return nil
 	}
 	if err != nil {
@@ -81,6 +81,27 @@ func (c *twoLevelClient) Set(item *Item) error {
 	return err
 }
 
+// existsChecker is implemented by the external caches that can test a key without reading its value.
+type existsChecker interface {
+	Exists(key string) (bool, error)
+}
+
+// externalCacheHasKey reports whether the external cache still holds the key. The marker key detects the loss of
+// all data, not the loss of one key (a failover to a replica that was behind, an eviction). The check is one
+// EXISTS command with no payload. If the cache cannot check, or the check fails, it assumes the key is there.
+func (c *twoLevelClient) externalCacheHasKey(key string) bool {
+	ec, ok := c.externalCache.(existsChecker)
+	if !ok {
+		return true
+	}
+	exists, err := ec.Exists(key)
+	if err != nil {
+		log.Warnf("Failed to check key '%s' in external cache: %v", key, err)
+		return true
+	}
+	return exists
+}
+
 // isFresh reports whether the in-memory entry has used less than half of the item's expiration. Entries loaded by Get
 // are never fresh since their external TTL is unknown, and items without an expiration always are.
 func (c *twoLevelClient) isFresh(item *Item) bool {
```

With the fix, the Go test passes and the fixed configs (`LoseKeyFixed.cfg`, `FlushInCheckWindowFixed.cfg`) find no error. The existing test `TestTwoLevelClient_ExternalCacheCheckIsRateLimited` then fails, because it asserts the miss. It must assert that the key is written. All other tests of `util/cache` pass. Note: the model fix in `Fix = TRUE` is "the refresh always writes". The `EXISTS` check gives the same result for the cases in the model.

## Related issues

- #9622 (28 👍): this file.
- #24492 and #26710: earlier fixes of the same client. They cover the loss of all data and the TTL. This bug is the loss of one key.
- #5068, #10554, #12970: named in the comments of #9622 as the same error. Not checked.
