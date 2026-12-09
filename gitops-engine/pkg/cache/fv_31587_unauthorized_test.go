//go:build fv

package cache

import (
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/runtime"
	testcore "k8s.io/client-go/testing"
)

// TestFV31587UnauthorizedListDropsKindForTheWholeSync reproduces
// docs/bugs/causes/31587-unauthorized-list-drops-kind-until-resync.md.
//
// With respectRBAC "normal", a list that fails with 401 (the token expired)
// is treated like a list that fails with 403 (no permission): sync removes the
// kind from the watch list and returns no error. The cache is marked synced.
// The kind comes back at the next full sync, 24 hours later by default.
func TestFV31587UnauthorizedListDropsKindForTheWholeSync(t *testing.T) {
	f := newFVCluster(t, []UpdateSettingsFunc{SetRespectRBAC(RespectRbacNormal), SetClusterSyncRetryTimeout(50 * time.Millisecond)}, fvPod("100"))
	var expired atomic.Bool
	expired.Store(true)
	f.client.PrependReactor("list", "pods", func(testcore.Action) (bool, runtime.Object, error) {
		if expired.Load() {
			return true, nil, apierrors.NewUnauthorized("token expired")
		}
		return false, nil, nil
	})

	// The first sync sees the expired token.
	err := f.cache.EnsureSynced()
	expired.Store(false) // the token is renewed: the API lists the pod now

	// The cache must not stay synced with no pod. Either the sync fails and
	// EnsureSynced syncs again after the retry timeout, or the cache has the pod.
	require.Eventually(t, func() bool {
		return f.cache.EnsureSynced() == nil && f.podVersion() == "100"
	}, 3*time.Second, 50*time.Millisecond,
		"BUG: EnsureSynced returned no error, the cache is synced, and the pod is missing, although the API lists it (first sync error: %v)", err)
}
