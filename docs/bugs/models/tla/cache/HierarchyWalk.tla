---------------------------- MODULE HierarchyWalk ----------------------------
\* Model of IterateHierarchyV2 and the indexes that it uses. TLC checks ALL
\* small graphs: each key has a namespace, a UID and one owner reference, and
\* the start keys are any subset. The walk is written as operators that thread
\* the state (actionCallState, the visit counts, crossNSTraversed), in the order
\* of the Go code. The result is checked for each graph.
\* Code: gitops-engine/pkg/cache/cluster.go, commit 9ed20acb8:
\*   IterateHierarchyV2           :1017   processCrossNamespaceChildren :1062
\*   iterateChildrenUsingIndex    :1129   processNamespaceHierarchy     :1163
\*   buildGraph                   :1191   Resource.iterateChildrenV2    resource.go:101
\*
\* How the model differs from the Go code (limits):
\*  - Go ranges over maps in a random order. The model takes the keys in the
\*    order of their number. Keys are symmetric (TLC tries every graph), so the
\*    order of the start keys does not hide a result. The order of the children of
\*    one parent can matter when an action returns FALSE: the model does not
\*    cover this (the action always returns TRUE).
\*  - One owner reference for each key. An owner reference is one of:
\*      "none"             no reference
\*      [uid |-> u]        a reference with a UID (the normal case)
\*      [name |-> j]       a reference with an empty UID and the name of key j,
\*                         found in the same namespace (the synthetic reference of
\*                         an Endpoints object to its Service; buildGraph resolves
\*                         it by name; parentUIDToChildren does not hold it).
\*  - Namespace 0 is the cluster scope (the namespace "" in Go).
\*
\* Fix = TRUE: iterateChildrenUsingIndex also follows the references that
\* buildGraph resolves by name (proposed fix of
\* docs/bugs/causes/31587-cross-namespace-walk-misses-name-based-children.md).
EXTENDS Naturals, FiniteSets

CONSTANTS Keys, Spaces, UIDs, Fix
\* Keys: for example {1, 2, 3}. Spaces: for example {0, 1}. UIDs: for example {10, 11, 12}.

VARIABLES ns, uid, own, starts, out
vars == <<ns, uid, own, starts, out>>

None == [none |-> TRUE]
Refs == {None} \cup [uid : UIDs] \cup [name : Keys]

Min(S) == CHOOSE x \in S : \A y \in S : x <= y

\* ---- the indexes ----

\* The UID that buildGraph finds for the reference of key k: from its UID, or by
\* name in the namespace of k. 0 = no parent found.
ResolvedUid(k) ==
  IF "uid" \in DOMAIN own[k] THEN own[k].uid
  ELSE IF "name" \in DOMAIN own[k] /\ ns[own[k].name] = ns[k] THEN uid[own[k].name]
  ELSE 0

\* parentUIDToChildren (updateParentUIDToChildren): only references that have a UID.
IdxChildren(p) == {k \in Keys : "uid" \in DOMAIN own[k] /\ own[k].uid = uid[p]}

\* buildGraph, for the namespace of p: the nodes of the same namespace that
\* have a parent with the UID of p. The map is keyed by the UID of the child, so
\* two children with the same UID give one entry: the one with the lowest key.
GraphCandidates(p) == {k \in Keys : ns[k] = ns[p] /\ ResolvedUid(k) = uid[p]}
GraphChildren(p) ==
  LET C == GraphCandidates(p)
  IN {Min({k \in C : uid[k] = u}) : u \in {uid[j] : j \in C}}

\* The children that iterateChildrenUsingIndex follows.
IndexWalkChildren(p) ==
  IF Fix THEN IdxChildren(p) \cup GraphChildren(p) ELSE IdxChildren(p)

\* ---- the state of a walk ----
\* st: actionCallState (0 notCalled, 1 inProgress, 2 completed); vis: calls of the
\* action for each key; cross: crossNSTraversed; cyc: cycles that iterateChildrenV2 found.
Visit(S, k) == [S EXCEPT !.vis[k] = @ + 1]
Set(S, k, v) == [S EXCEPT !.st[k] = v]

\* Resource.iterateChildrenV2 (resource.go:101-130)
RECURSIVE IterV2(_, _), LoopV2(_, _)
IterV2(S, r) ==
  IF S.st[r] = 2 THEN S
  ELSE Set(LoopV2(Set(S, r, 1), GraphChildren(r)), r, 2)
LoopV2(S, todo) ==
  IF todo = {} THEN S
  ELSE LET c == Min(todo)
           S1 == IF S.st[c] = 1 THEN [S EXCEPT !.cyc = @ + 1]       \* "circular dependency detected"
                 ELSE IF S.st[c] = 0 THEN IterV2(Visit(S, c), c)
                 ELSE S
       IN LoopV2(S1, todo \ {c})

\* processNamespaceHierarchy for one start key (cluster.go:1163-1185)
RECURSIVE LoopNS(_, _)
NSKey(S, k) ==
  IF S.st[k] = 2 THEN S
  ELSE Set(LoopNS(Set(Visit(S, k), k, 1), GraphChildren(k)), k, 2)
LoopNS(S, todo) ==
  IF todo = {} THEN S
  ELSE LET c == Min(todo)
           S1 == IF S.st[c] = 0 THEN IterV2(Visit(S, c), c) ELSE S
       IN LoopNS(S1, todo \ {c})

\* iterateChildrenUsingIndex (cluster.go:1129-1160)
RECURSIVE IterIdx(_, _), LoopIdx(_, _, _)
IterIdx(S, p) == LoopIdx(S, p, IndexWalkChildren(p))
LoopIdx(S, p, todo) ==
  IF todo = {} THEN S
  ELSE LET c == Min(todo)
           S1 == IF S.st[c] # 0 THEN S                       \* action already called
                 ELSE IF ns[c] # ns[p] THEN S                \* other namespace: the outer loop does it
                 ELSE Set(IterIdx(Set(Visit(S, c), c, 1), c), c, 2)
       IN LoopIdx(S1, p, todo \ {c})

\* processCrossNamespaceChildren (cluster.go:1062-1127)
RECURSIVE Cross(_, _), CrossChildren(_, _, _)
Cross(S, cks) ==
  IF cks = {} THEN S
  ELSE LET ck == Min(cks)
           S1 == IF ck \in S.cross THEN S
                 ELSE CrossChildren([S EXCEPT !.cross = @ \cup {ck}], ck, IdxChildren(ck))
       IN Cross(S1, cks \ {ck})
CrossChildren(S, ck, todo) ==
  IF todo = {} THEN S
  ELSE LET c == Min(todo)
           S1 == IF S.st[c] # 0
                   THEN (IF ns[c] = 0 THEN Cross(S, {c}) ELSE S)     \* already visited: look for its cross-namespace children
                   ELSE LET Sa == IterIdx(Set(Visit(S, c), c, 1), c)
                            Sb == IF ns[c] = 0 THEN Cross(Sa, {c}) ELSE Sa
                        IN Set(Sb, c, 2)
       IN CrossChildren(S1, ck, todo \ {c})

\* IterateHierarchyV2 (cluster.go:1017-1060)
RECURSIVE LoopSpaces(_, _, _)
LoopSpaces(S, spaces, ks) ==
  IF spaces = {} THEN S
  ELSE LET n == Min(spaces)
           RECURSIVE Each(_, _)
           Each(T, todo) == IF todo = {} THEN T
                            ELSE LET k == Min(todo) IN Each(NSKey(T, k), todo \ {k})
       IN LoopSpaces(Each(S, {k \in ks : ns[k] = n}), spaces \ {n}, ks)

Walk(ks) ==
  LET S0 == [st |-> [k \in Keys |-> 0], vis |-> [k \in Keys |-> 0], cross |-> {}, cyc |-> 0]
      S1 == LoopSpaces(S0, {ns[k] : k \in ks}, ks)
  IN IF \E k \in ks : ns[k] = 0 THEN Cross(S1, {k \in ks : ns[k] = 0}) ELSE S1

\* ---- the specification: what a walk must find ----
\* k is a child of p: the reference of k points to p. A cluster-scoped parent
\* can have children in any namespace; other parents only in their namespace.
IsChild(k, p) ==
  \/ "uid" \in DOMAIN own[k] /\ own[k].uid = uid[p] /\ (ns[p] = ns[k] \/ ns[p] = 0)
  \/ "name" \in DOMAIN own[k] /\ ns[own[k].name] = ns[k] /\ uid[own[k].name] = uid[p] /\ ns[p] = ns[k]

Step(R) == R \cup {k \in Keys : \E p \in R : IsChild(k, p)}
RECURSIVE Reach(_, _)
Reach(R, n) == IF n = 0 THEN R ELSE Reach(Step(R), n - 1)
Descendants(ks) == Reach(ks, Cardinality(Keys))

Visited == {k \in Keys : out.vis[k] > 0}

\* ---- the model ----
Init ==
  /\ ns \in [Keys -> Spaces]
  /\ uid \in [Keys -> UIDs]
  /\ own \in [Keys -> Refs]
  /\ starts \in SUBSET Keys
  /\ out = Walk(starts)
Next == UNCHANGED vars
Spec == Init /\ [][Next]_vars

\* Each resource gets the action one time.
VisitOnce == \A k \in Keys : out.vis[k] <= 1

\* The walk finds no resource that is not a descendant of a start key.
Sound == Visited \subseteq Descendants(starts)

\* The walk finds each descendant. Two resources with the same UID are one
\* object that two API groups serve, so the model compares UIDs.
Complete == {uid[k] : k \in Descendants(starts)} \subseteq {uid[k] : k \in Visited}

\* Cross-namespace children of cluster-scoped parents (#24379, #26408): the part of Complete
\* for the children of the start keys that are cluster-scoped. It holds in the model of master.
CrossChildrenFound ==
  \A k \in Keys : (\E p \in starts : ns[p] = 0 /\ ns[k] # 0 /\ "uid" \in DOMAIN own[k] /\ own[k].uid = uid[p])
                    => uid[k] \in {uid[j] : j \in Visited}
=============================================================================
