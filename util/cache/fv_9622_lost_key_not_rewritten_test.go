//go:build fv

package cache

import (
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// TestFV9622LostKeyIsNotRewrittenByRefresh reproduces
// docs/bugs/causes/9622-app-state-cache-key-is-missing.md.
//
// Redis loses one key and keeps the marker key of the controller (a failover to
// a replica that was behind, an eviction, a delete by another process). The
// server asks for a refresh, and the controller writes the same value again.
// The two-level client skips this write, because its in-memory copy is the same
// and fresh. The key stays missing, and the server's second read gets
// "cache: key is missing".
func TestFV9622LostKeyIsNotRewrittenByRefresh(t *testing.T) {
	_, redisCache := newTestRedisCache(t)
	controller := NewTwoLevelClient(redisCache, time.Hour)
	const key = "app|managed-resources|my-app"
	item := func() *Item {
		return &Item{Key: key, Object: "diff", CacheActionOpts: CacheActionOpts{Expiration: time.Hour}}
	}

	// First reconcile writes the key. The second one finds the marker.
	require.NoError(t, controller.Set(item()))
	require.NoError(t, controller.Set(item()))

	// Redis loses the key. It keeps the marker.
	require.NoError(t, redisCache.Delete(key))

	// The server reads, gets a miss, and asks for a refresh. The controller
	// reconciles and writes the same value.
	var got string
	require.ErrorIs(t, redisCache.Get(key, &got), ErrCacheMiss)
	require.NoError(t, controller.Set(item()))

	// The server reads again.
	require.NoError(t, redisCache.Get(key, &got),
		"BUG: the refresh did not write the key again; the key is missing 1 hour before its expiry")
}
