//go:build fv

package sync

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/dynamic/fake"
	testcore "k8s.io/client-go/testing"
)

// TestFV3846PVCHookDeletionNeverCompletes reproduces
// docs/bugs/causes/3846-pvc-hook-is-deleted-and-the-sync-never-ends.md.
//
// A PVC is a PreSync hook without a delete policy annotation. A Pod uses the
// PVC, so the PVC has the finalizer kubernetes.io/pvc-protection. A delete
// request succeeds, but the PVC stays (the API server only sets
// deletionTimestamp). The sync must end. At the bug, it asks to delete the
// PVC at each call and stays Running.
func TestFV3846PVCHookDeletionNeverCompletes(t *testing.T) {
	pvc := fvPVCHook("test-node-pvc")

	syncCtx := newTestSyncCtx(nil)
	client := fake.NewSimpleDynamicClient(runtime.NewScheme(), pvc)
	deletes := 0
	client.PrependReactor("delete", "persistentvolumeclaims", func(_ testcore.Action) (bool, runtime.Object, error) {
		// the PVC is in use: the delete only marks it, the object stays
		deletes++
		return true, nil, nil
	})
	syncCtx.dynamicIf = client
	syncCtx.resources = groupResources(ReconciliationResult{
		Live:   []*unstructured.Unstructured{pvc},
		Target: []*unstructured.Unstructured{nil},
	})
	syncCtx.hooks = []*unstructured.Unstructured{pvc}

	// The controller calls Sync again and again while the phase is Running.
	for range 10 {
		syncCtx.Sync(context.Background())
		if phase, _, _ := syncCtx.GetState(); phase.Completed() {
			break
		}
	}

	phase, message, _ := syncCtx.GetState()
	assert.Truef(t, phase.Completed(), "the sync must end: phase %s, message %q, %d delete requests for the PVC", phase, message, deletes)
}
