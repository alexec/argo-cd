//go:build fv

package cache

import (
	"fmt"
	"math/rand"
	"testing"

	"github.com/stretchr/testify/require"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/watch"

	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/kube"
)

// expectedParentIndex computes parentUIDToChildren from the resources: a parent
// UID maps to each resource that has an owner reference with this UID.
func expectedParentIndex(c *clusterCache) map[types.UID]map[kube.ResourceKey]bool {
	want := map[types.UID]map[kube.ResourceKey]bool{}
	for key, r := range c.resources {
		for _, ref := range r.OwnerRefs {
			if ref.UID == "" {
				continue
			}
			if want[ref.UID] == nil {
				want[ref.UID] = map[kube.ResourceKey]bool{}
			}
			want[ref.UID][key] = true
		}
	}
	return want
}

func actualParentIndex(c *clusterCache) map[types.UID]map[kube.ResourceKey]bool {
	got := map[types.UID]map[kube.ResourceKey]bool{}
	for uid, set := range c.parentUIDToChildren {
		got[uid] = map[kube.ResourceKey]bool{}
		for k := range set {
			got[uid][k] = true
		}
	}
	return got
}

// checkIndexes returns an error text when an index differs from the value that the resources give.
func checkIndexes(c *clusterCache) string {
	c.lock.RLock()
	defer c.lock.RUnlock()
	want, got := expectedParentIndex(c), actualParentIndex(c)
	if fmt.Sprint(want) != fmt.Sprint(got) { // fmt prints maps in key order
		return fmt.Sprintf("parentUIDToChildren differs.\n want %v\n got  %v", want, got)
	}
	// nsIndex holds each resource once, in its namespace.
	count := 0
	for ns, m := range c.nsIndex {
		if len(m) == 0 {
			return fmt.Sprintf("nsIndex has an empty set for namespace %q", ns)
		}
		for k, r := range m {
			count++
			if c.resources[k] != r || k.Namespace != ns {
				return fmt.Sprintf("nsIndex[%q][%v] is not the resource in c.resources", ns, k)
			}
		}
	}
	if count != len(c.resources) {
		return fmt.Sprintf("nsIndex has %d resources, c.resources has %d", count, len(c.resources))
	}
	return ""
}

// TestFV31587IndexesEqualValueFromResources runs random watch events (create,
// update, delete, a new UID for the same name, owner references with and
// without UID, StatefulSets that infer PVC owners) and checks after each event
// that nsIndex and parentUIDToChildren equal the value computed from the
// resources. It passes: the property holds on this event model.
func TestFV31587IndexesEqualValueFromResources(t *testing.T) {
	uids := []string{"u1", "u2", "u3", "u4"}
	for seed := int64(1); seed <= 40; seed++ {
		rng := rand.New(rand.NewSource(seed))
		c := newCluster(t)
		rv := 0
		for step := 0; step < 1500; step++ {
			rv++
			un := randomObject(rng, uids, rv)
			event := watch.Modified
			switch rng.Intn(4) {
			case 0:
				event = watch.Deleted
			case 1:
				event = watch.Added
			}
			c.recordEvent(event, un)
			if msg := checkIndexes(c); msg != "" {
				require.Failf(t, "index differs", "seed %d step %d after %s of %s:\n%s", seed, step, event, un.GetName(), msg)
			}
		}
	}
}

func randomObject(rng *rand.Rand, uids []string, rv int) *unstructured.Unstructured {
	ns := []string{"a", "b"}[rng.Intn(2)]
	uid := uids[rng.Intn(len(uids))]
	var un *unstructured.Unstructured
	switch rng.Intn(5) {
	case 0: // cluster-scoped owner
		un = fvObj("v1", "Namespace", "", fmt.Sprintf("cl%d", rng.Intn(2)), uid)
	case 1: // StatefulSet "db" with a claim template "data": it infers the PVCs data-db-N
		un = fvObj("apps/v1", "StatefulSet", ns, "db", uid)
		un.Object["spec"] = map[string]any{"volumeClaimTemplates": []any{map[string]any{"metadata": map[string]any{"name": "data"}}}}
	case 2: // PVC that a StatefulSet can own
		var owners []map[string]any
		if rng.Intn(2) == 0 {
			owners = append(owners, fvOwner("apps/v1", "StatefulSet", "db", uids[rng.Intn(len(uids))]))
		}
		un = fvObj("v1", "PersistentVolumeClaim", ns, fmt.Sprintf("data-db-%d", rng.Intn(2)), uid, owners...)
	case 3: // Endpoints: the cache adds an owner reference with an empty UID
		un = fvObj("v1", "Endpoints", ns, fmt.Sprintf("svc%d", rng.Intn(2)), uid)
	default: // a generic child with 0 to 2 owner references
		var owners []map[string]any
		for i := rng.Intn(3); i > 0; i-- {
			ouid := uids[rng.Intn(len(uids))]
			if rng.Intn(4) == 0 {
				ouid = ""
			}
			owners = append(owners, fvOwner("v1", "Namespace", "cl0", ouid))
		}
		un = fvObj("v1", "ConfigMap", ns, fmt.Sprintf("cm%d", rng.Intn(3)), uid, owners...)
	}
	un.SetResourceVersion(fmt.Sprint(rv))
	return un
}
