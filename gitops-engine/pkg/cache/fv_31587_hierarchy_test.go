//go:build fv

package cache

import (
	"sort"
	"testing"

	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
)

// fvObj makes an object. owner is "" or "kind/uid" of an owner reference.
func fvObj(apiVersion, kind, ns, name, uid string, owners ...map[string]any) *unstructured.Unstructured {
	meta := map[string]any{"name": name, "uid": uid, "resourceVersion": "1"}
	if ns != "" {
		meta["namespace"] = ns
	}
	if len(owners) > 0 {
		refs := make([]any, 0, len(owners))
		for _, o := range owners {
			refs = append(refs, o)
		}
		meta["ownerReferences"] = refs
	}
	return &unstructured.Unstructured{Object: map[string]any{"apiVersion": apiVersion, "kind": kind, "metadata": meta}}
}

func fvOwner(apiVersion, kind, name, uid string) map[string]any {
	return map[string]any{"apiVersion": apiVersion, "kind": kind, "name": name, "uid": uid}
}

// fvStore puts the objects in a cache without a cluster, the way a sync does.
func fvStore(t *testing.T, objs ...*unstructured.Unstructured) *clusterCache {
	t.Helper()
	c := newCluster(t)
	c.lock.Lock()
	defer c.lock.Unlock()
	for _, un := range objs {
		c.setNode(c.newResource(un))
	}
	return c
}

// walk returns the names (kind/ns/name) of the resources that IterateHierarchyV2 visits, with the count of visits.
func walk(c *clusterCache, keys ...kube.ResourceKey) map[string]int {
	visited := map[string]int{}
	c.IterateHierarchyV2(keys, func(r *Resource, _ map[kube.ResourceKey]*Resource) bool {
		visited[keyName(r.ResourceKey())]++
		return true
	})
	return visited
}

func keyName(k kube.ResourceKey) string { return k.String() }

func sorted(m map[string]int) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

// TestFV31587CrossNamespaceWalkMissesNameBasedChildren reproduces
// docs/bugs/causes/31587-cross-namespace-walk-misses-name-based-children.md.
//
// An Endpoints object has no owner reference. The cache gives it a synthetic
// one (references.go, resolveResourceReferences): the Service with the same
// name, with an empty UID. buildGraph finds this parent by name.
// parentUIDToChildren holds only references that have a UID, so the walk that
// starts at a cluster-scoped parent (iterateChildrenUsingIndex) does not find
// the Endpoints. The walk that starts at the Service finds them.
func TestFV31587CrossNamespaceWalkMissesNameBasedChildren(t *testing.T) {
	root := fvObj("v1", "Namespace", "", "root", "uid-root")
	svc := fvObj("v1", "Service", "ns1", "web", "uid-svc", fvOwner("v1", "Namespace", "root", "uid-root"))
	ep := fvObj("v1", "Endpoints", "ns1", "web", "uid-ep") // the cache adds the owner reference to Service "web"
	c := fvStore(t, root, svc, ep)

	fromService := walk(c, kube.GetResourceKey(svc))
	require.Contains(t, sorted(fromService), keyName(kube.GetResourceKey(ep)), "the walk from the Service finds the Endpoints")

	fromRoot := walk(c, kube.GetResourceKey(root))
	require.Contains(t, sorted(fromRoot), keyName(kube.GetResourceKey(svc)))
	require.Contains(t, sorted(fromRoot), keyName(kube.GetResourceKey(ep)),
		"BUG: the walk from the cluster-scoped parent finds the Service but not the Endpoints that the Service owns")
}
