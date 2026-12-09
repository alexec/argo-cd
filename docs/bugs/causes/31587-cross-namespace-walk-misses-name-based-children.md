# The walk from a cluster-scoped parent does not find children that have a name-based owner reference

**Severity: Low.** `IterateHierarchyV2` called with a cluster-scoped key does not visit the descendants that are linked by an owner reference with an empty UID (for example the Endpoints of a Service). Called with the namespaced key, it visits them. The tree of an application depends on the key that the walk starts at.

Request: #31587. Related: #24379, #26408 (the cross-namespace walk).

## Summary

The cache gives some resources an owner reference with the name of the parent and an empty UID (`references.go`: Endpoints to Service, ClusterServiceVersion to OperatorGroup). `buildGraph` resolves them by name in the namespace of the child. The index `parentUIDToChildren` skips references with an empty UID. `processNamespaceHierarchy` (a namespaced start key) uses the graph. `iterateChildrenUsingIndex` (below a cross-namespace child of a cluster-scoped parent) uses only the index. So a Service that a cluster-scoped resource owns is visited, and the Endpoints of the Service are not.

## Location

Commit `1b39fe956` of `master`.

- `gitops-engine/pkg/cache/cluster.go:1129-1160` (`iterateChildrenUsingIndex`): reads `c.parentUIDToChildren` only.
- `gitops-engine/pkg/cache/cluster.go:659-690` (`updateParentUIDToChildren`): `if ref.UID != ""`.
- `gitops-engine/pkg/cache/cluster.go:1191-1265` (`buildGraph`): resolves empty UIDs by name.
- `gitops-engine/pkg/cache/references.go:25-31`: the synthetic reference of Endpoints.

## Property

`Complete` (the walk finds each descendant of the start keys, by UID or by name) and `Sound` (it finds nothing else) and `VisitOnce` (it calls the action one time for each resource). `CrossChildrenFound` (children of a cluster-scoped parent in other namespaces: #24379, #26408).

## How found

`docs/bugs/models/tla/cache/HierarchyWalk.tla`. TLC checks all graphs of 3 keys, 2 namespaces and 2 UIDs (110,592 graphs, with cycles and self-references). `WalkMaster.cfg`: `VisitOnce`, `Sound` and `CrossChildrenFound` hold, and the walk ends on every graph, also with a cycle. `WalkMissesNameChildren.cfg`: `Complete` is violated. `WalkMissesNameChildrenFixed.cfg`: no error.

## Counterexample

Key 1 is cluster-scoped (UID 10). Key 2 is in namespace 1 (UID 10) and has a reference to UID 10. Key 3 is in namespace 1 with a reference by name to key 2. Start keys: {1}. The walk visits keys 1 and 2, and not key 3.

## Go test

`gitops-engine/pkg/cache/fv_31587_hierarchy_test.go`, test `TestFV31587CrossNamespaceWalkMissesNameBasedChildren`. It fails at commit `1b39fe956`:

```text
--- FAIL: TestFV31587CrossNamespaceWalkMissesNameBasedChildren (0.00s)
        	Error:      	[]string{"/Namespace//root", "/Service/ns1/web"} does not contain "/Endpoints/ns1/web"
        	Messages:   	BUG: the walk from the cluster-scoped parent finds the Service but not the Endpoints that the Service owns
```

## Impact

Low. Argo CD excludes Endpoints and EndpointSlice by default (`resource.exclusions`), so most users do not see this. It shows for a user who includes them, and for an OperatorGroup that a cluster-scoped resource owns.

## Proposed fix

Keep a second index, `nameRefChildren`, from the key of the parent that a reference names to the keys of its children. `updateParentUIDToChildren` and `removeIndexes` maintain it, and `iterateChildrenUsingIndex` reads both indexes. This keeps the cost of a cross-namespace walk low (no `buildGraph` of the namespace).

```diff
--- a/gitops-engine/pkg/cache/cluster.go
+++ b/gitops-engine/pkg/cache/cluster.go
@@ -310,6 +310,13 @@
 	// Using a set eliminates O(k) duplicate checking on insertions
 	// Used for cross-namespace hierarchy traversal; namespaced traversal still builds a graph
 	parentUIDToChildren map[types.UID]map[kube.ResourceKey]struct{}
+
+	// nameRefChildren holds the children whose owner reference has an empty UID, for
+	// example the Endpoints object of a Service: the cache gives it a reference with
+	// the name of the Service. It maps the key of the parent that the reference names
+	// (always in the namespace of the child) to the keys of the children.
+	// buildGraph resolves these references by name. parentUIDToChildren cannot hold them.
+	nameRefChildren map[kube.ResourceKey]map[kube.ResourceKey]struct{}
 }
 
 // clusterCache implements ClusterCache: the shared store, plus the engine that
@@ -660,6 +667,7 @@
 
 // updateParentUIDToChildren updates the parent-to-children index when a resource's owner refs change
 func (c *store) updateParentUIDToChildren(childKey kube.ResourceKey, oldResource *Resource, newResource *Resource) {
+	c.updateNameRefChildren(childKey, oldResource, newResource)
 	// Build sets of old and new parent UIDs
 	oldParents := make(map[types.UID]struct{})
 	if oldResource != nil {
@@ -692,6 +700,57 @@
 	}
 }
 
+// nameRefParents returns the keys of the parents that the owner references of r
+// with an empty UID name. A parent is in the namespace of r.
+func nameRefParents(r *Resource) map[kube.ResourceKey]struct{} {
+	if r == nil {
+		return nil
+	}
+	var parents map[kube.ResourceKey]struct{}
+	for _, ref := range r.OwnerRefs {
+		if ref.UID != "" {
+			continue
+		}
+		group, err := schema.ParseGroupVersion(ref.APIVersion)
+		if err != nil {
+			continue
+		}
+		if parents == nil {
+			parents = make(map[kube.ResourceKey]struct{})
+		}
+		parents[kube.ResourceKey{Group: group.Group, Kind: ref.Kind, Namespace: r.Ref.Namespace, Name: ref.Name}] = struct{}{}
+	}
+	return parents
+}
+
+// updateNameRefChildren keeps nameRefChildren in step with the owner references of a resource.
+func (c *store) updateNameRefChildren(childKey kube.ResourceKey, oldResource, newResource *Resource) {
+	oldParents, newParents := nameRefParents(oldResource), nameRefParents(newResource)
+	for parent := range oldParents {
+		if _, ok := newParents[parent]; !ok {
+			c.removeNameRefChild(parent, childKey)
+		}
+	}
+	for parent := range newParents {
+		if _, ok := oldParents[parent]; !ok {
+			if c.nameRefChildren == nil {
+				c.nameRefChildren = make(map[kube.ResourceKey]map[kube.ResourceKey]struct{})
+			}
+			if c.nameRefChildren[parent] == nil {
+				c.nameRefChildren[parent] = make(map[kube.ResourceKey]struct{})
+			}
+			c.nameRefChildren[parent][childKey] = struct{}{}
+		}
+	}
+}
+
+func (c *store) removeNameRefChild(parent, childKey kube.ResourceKey) {
+	delete(c.nameRefChildren[parent], childKey)
+	if len(c.nameRefChildren[parent]) == 0 {
+		delete(c.nameRefChildren, parent)
+	}
+}
+
 // Invalidate cache and executes callback that optionally might update cache settings
 func (c *clusterCache) Invalidate(opts ...UpdateSettingsFunc) {
 	c.lock.Lock()
@@ -1138,22 +1197,22 @@
 	actionCallState map[kube.ResourceKey]callState,
 	action func(resource *Resource, namespaceResources map[kube.ResourceKey]*Resource) bool,
 ) {
-	// Look up direct children of this parent using the index
-	childrenSet := c.parentUIDToChildren[parent.Ref.UID]
-	for childKey := range childrenSet {
+	// Look up direct children of this parent using the indexes: the references with a UID,
+	// and the references that name the parent (empty UID).
+	visit := func(childKey kube.ResourceKey) {
 		if actionCallState[childKey] != notCalled {
-			continue // action() already called or in progress
+			return // action() already called or in progress
 		}
 
 		child := c.resources[childKey]
 		if child == nil {
-			continue
+			return
 		}
 
 		// Only process children in the same namespace (for within-namespace traversal)
 		// Cross-namespace children are handled by the outer loop in processCrossNamespaceChildren
 		if child.Ref.Namespace != parent.Ref.Namespace {
-			continue
+			return
 		}
 
 		if action(child, nsNodes) {
@@ -1163,6 +1222,12 @@
 			actionCallState[childKey] = completed
 		}
 	}
+	for childKey := range c.parentUIDToChildren[parent.Ref.UID] {
+		visit(childKey)
+	}
+	for childKey := range c.nameRefChildren[parent.ResourceKey()] {
+		visit(childKey)
+	}
 }
 
 // processNamespaceHierarchy processes hierarchy for keys within a single namespace
@@ -1452,6 +1517,10 @@
 		}
 	}
 
+	for parent := range nameRefParents(existing) {
+		c.removeNameRefChild(parent, key)
+	}
+
 	// Clean up parent-to-children index
 	for _, ownerRef := range existing.OwnerRefs {
 		if ownerRef.UID != "" {
--- a/gitops-engine/pkg/cache/watch_engine.go
+++ b/gitops-engine/pkg/cache/watch_engine.go
@@ -116,6 +116,7 @@
 	namespacedResources := make(map[schema.GroupKind]bool)
 	defer c.namespacedResources.Store(&namespacedResources)
 	c.parentUIDToChildren = make(map[types.UID]map[kube.ResourceKey]struct{})
+	c.nameRefChildren = make(map[kube.ResourceKey]map[kube.ResourceKey]struct{})
 	syncLock.Unlock()
 	config := c.config
 	version, err := c.kubectl.GetServerVersion(config)
```

With the fix, the test passes, a throwaway random test finds `nameRefChildren` equal to the value computed from the resources after each of 60,000 random events, the fixed model finds no error (`WalkMissesNameChildrenFixed.cfg`), and `go test ./pkg/cache/...` of gitops-engine passes.

## Related issues

- #24379, #26408: earlier fixes of the same walk.
- #28539: the index is also a performance feature, so the fix does not add a graph build.
