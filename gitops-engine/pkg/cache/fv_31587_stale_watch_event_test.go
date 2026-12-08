//go:build fv

package cache

import (
	"context"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/watch"
	"k8s.io/client-go/dynamic/fake"
	"k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/rest"
	testcore "k8s.io/client-go/testing"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube/kubetest"
)

// fvCluster is a cluster cache on a fake API server with one kind (Pod). The
// test drives the watch of the cache: each watch that the cache opens is a
// *watch.FakeWatcher in watchers.
type fvCluster struct {
	cache  *clusterCache
	client *fake.FakeDynamicClient
	gvr    schema.GroupVersionResource

	mu       sync.Mutex
	watchers []*watch.FakeWatcher
}

func newFVCluster(t *testing.T, opts []UpdateSettingsFunc, objs ...runtime.Object) *fvCluster {
	t.Helper()
	f := &fvCluster{gvr: schema.GroupVersionResource{Version: "v1", Resource: "pods"}}
	f.client = fake.NewSimpleDynamicClient(scheme.Scheme, objs...)
	listReactor := f.client.ReactionChain[0]
	f.client.PrependReactor("list", "*", func(action testcore.Action) (bool, runtime.Object, error) {
		handled, ret, err := listReactor.React(action)
		if err != nil || !handled {
			return handled, ret, err
		}
		ret.(metav1.ListInterface).SetResourceVersion("123")
		return handled, ret, nil
	})
	f.client.PrependWatchReactor("pods", func(testcore.Action) (bool, watch.Interface, error) {
		w := watch.NewFakeWithChanSize(100, false)
		f.mu.Lock()
		f.watchers = append(f.watchers, w)
		f.mu.Unlock()
		return true, w, nil
	})
	apis := []kube.APIResourceInfo{{
		GroupKind:            schema.GroupKind{Kind: "Pod"},
		GroupVersionResource: f.gvr,
		Meta:                 metav1.APIResource{Namespaced: true},
	}}
	f.cache = NewClusterCache(&rest.Config{Host: "https://test"},
		append([]UpdateSettingsFunc{SetKubectl(&kubetest.MockKubectlCmd{APIResources: apis, DynamicClient: f.client})}, opts...)...)
	t.Cleanup(func() { f.cache.Invalidate() })
	return f
}

// lastWatcher waits for the n-th watch that the cache opened.
func (f *fvCluster) watcher(t *testing.T, n int) *watch.FakeWatcher {
	t.Helper()
	var w *watch.FakeWatcher
	require.Eventually(t, func() bool {
		f.mu.Lock()
		defer f.mu.Unlock()
		if len(f.watchers) > n {
			w = f.watchers[n]
			return true
		}
		return false
	}, 5*time.Second, 5*time.Millisecond, "the cache did not open watch %d", n)
	return w
}

// setPod writes the pod on the fake API server with the given resource version.
func (f *fvCluster) setPod(t *testing.T, rv string) *unstructured.Unstructured {
	t.Helper()
	pod := fvPod(rv)
	obj := pod.DeepCopy()
	_, err := f.client.Resource(f.gvr).Namespace("default").Update(context.Background(), obj, metav1.UpdateOptions{})
	if err != nil {
		_, err = f.client.Resource(f.gvr).Namespace("default").Create(context.Background(), obj, metav1.CreateOptions{})
	}
	require.NoError(t, err)
	return pod
}

func fvPod(rv string) *unstructured.Unstructured {
	return &unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "v1",
		"kind":       "Pod",
		"metadata": map[string]any{
			"name":            "pod",
			"namespace":       "default",
			"uid":             "uid-1",
			"resourceVersion": rv,
		},
	}}
}

var fvPodKey = kube.NewResourceKey("", "Pod", "default", "pod")

// podVersion returns the resource version of the pod in the cache, or "" if the cache has no pod.
func (f *fvCluster) podVersion() string {
	f.cache.lock.RLock()
	defer f.cache.lock.RUnlock()
	if r, ok := f.cache.resources[fvPodKey]; ok {
		return r.ResourceVersion
	}
	return ""
}

// blockEvent makes the watch goroutine stop in the OnEvent handler for the event
// with resource version rv, which is before it takes the store lock. This is a
// watch event that the goroutine has read and not yet applied. The returned
// channels say that the event arrived, and let it go on.
func (f *fvCluster) blockEvent(rv string) (arrived <-chan struct{}, release func()) {
	arr := make(chan struct{})
	rel := make(chan struct{})
	var once sync.Once
	f.cache.OnEvent(func(_ watch.EventType, un *unstructured.Unstructured) {
		if un.GetResourceVersion() == rv {
			once.Do(func() {
				close(arr)
				<-rel
			})
		}
	})
	return arr, func() { close(rel) }
}

// TestFV31587StopWatchingResurrectsResource reproduces
// docs/bugs/causes/31587-cluster-cache.md (bug 1).
//
// A watch event that the goroutine read before stopWatching is applied after
// stopWatching purged the group-kind. The resource is in the cache again, and
// no watch exists that can delete it.
func TestFV31587StopWatchingResurrectsResource(t *testing.T) {
	f := newFVCluster(t, nil, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())
	require.Equal(t, "100", f.podVersion())

	arrived, release := f.blockEvent("101")
	w := f.watcher(t, 0)
	w.Modify(fvPod("101"))
	<-arrived // the goroutine holds the event and has not taken the lock

	// The API server drops the Pod API (for example a CRD is deleted): the watch stops.
	f.cache.stopWatching(schema.GroupKind{Kind: "Pod"}, "")
	require.Empty(t, f.podVersion(), "stopWatching must purge the pod")

	release()
	time.Sleep(200 * time.Millisecond) // let the goroutine take the lock and apply the event

	require.Empty(t, f.podVersion(),
		"BUG: the event from the stopped watch put the pod back in the cache; nothing watches Pod now, so nothing deletes it")
}

// TestFV31587InvalidateThenStaleEvent reproduces
// docs/bugs/causes/31587-cluster-cache.md (bug 2).
//
// An event that the old watch goroutine read before Invalidate is applied after
// the next sync listed a newer version of the resource. The cache keeps the old
// version. The new watch starts from the list version, so no later event
// corrects it.
func TestFV31587InvalidateThenStaleEvent(t *testing.T) {
	f := newFVCluster(t, nil, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())

	arrived, release := f.blockEvent("101")
	w := f.watcher(t, 0)
	w.Modify(fvPod("101"))
	<-arrived

	f.setPod(t, "102") // the API server moves on
	f.cache.Invalidate()
	require.NoError(t, f.cache.EnsureSynced()) // the new sync lists version 102
	require.Equal(t, "102", f.podVersion())

	release()
	time.Sleep(200 * time.Millisecond)

	require.Equal(t, "102", f.podVersion(),
		"BUG: the event of the old watch (101) replaced the newer listed version (102) and the cache stays marked as synced")
}

// TestFV31587BatchStaleEventAfterRelist reproduces
// docs/bugs/causes/31587-cluster-cache.md (bug 3).
//
// With batch processing, an event waits in the batch until the next tick. The
// watch lists again before the tick (after "resource version too old"): it lists a newer version and puts it in the
// cache. Then the tick applies the older event over it.
func TestFV31587BatchStaleEventAfterRelist(t *testing.T) {
	f := newFVCluster(t, []UpdateSettingsFunc{
		SetBatchEventsProcessing(true),
		SetEventProcessingInterval(1500 * time.Millisecond),
	}, fvPod("100"))
	require.NoError(t, f.cache.EnsureSynced())

	w := f.watcher(t, 0)
	w.Modify(fvPod("101")) // queued in the batch; the tick is at 1.5 s
	f.setPod(t, "102")     // the API server moves on

	// The API server answers "resource version too old" (410). The watch
	// goroutine lists again, and the list (102) replaces the cache entry.
	w.Error(&metav1.Status{Status: metav1.StatusFailure, Code: 410, Reason: metav1.StatusReasonGone})
	f.watcher(t, 1)
	require.Eventually(t, func() bool { return f.podVersion() == "102" }, time.Second, 10*time.Millisecond)

	// The tick (1.5 s) applies the queued event 101.
	time.Sleep(1500 * time.Millisecond)

	require.Equal(t, "102", f.podVersion(),
		"BUG: the queued event (101) replaced the version that the relist loaded (102)")
}
