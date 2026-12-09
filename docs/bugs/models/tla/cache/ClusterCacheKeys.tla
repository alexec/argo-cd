---------------------------- MODULE ClusterCacheKeys ----------------------------
\* Model of the gitops-engine cluster cache with MANY keys, object UIDs, owner
\* references and the parent-to-children index (parentUIDToChildren).
\* Code: gitops-engine/pkg/cache/cluster.go and watch_engine.go, commit 9ed20acb8.
\*
\* It extends ClusterCache.tla (one key, no UID). The cache operations copy the
\* code:
\*   onNodeUpdated        cluster.go:1408  a new UID for the same key = remove, then add (#30705)
\*   setNode/updateIndexes cluster.go:566-629 and updateParentUIDToChildren:659
\*   removeIndexes        cluster.go:1428  and onNodeRemoved:1459
\*   replaceResourceCache cluster.go:500   the relist after a list
\*   processEventWithResource watch_engine.go:511  a Deleted event removes the key, with no UID check
\*
\* An object has one owner reference at most (a UID, or "-" for none). This is
\* enough for the index: the index handles each reference alone.
\*
\* Fix = FALSE: the code on master. Fix = TRUE: an event is dropped when the
\* session of its watch has ended (the fix of docs/bugs/causes/31587-cluster-cache.md).
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
  Keys,           \* the resource keys, for example {"k1", "k2"}
  UIDs,           \* the object UIDs, for example {"u1", "u2"}
  MaxV,           \* number of writes on the API server
  MaxOps,         \* number of Invalidate, stopWatching and relist steps
  Fix,            \* TRUE: the proposed fix
  AllowInvalidate, AllowStop, AllowRelist

NoOwner == "-"
\* No object. It has the shape of an object, so that comparisons are always allowed.
None == [uid |-> "-", own |-> NoOwner, ver |-> 0]

VARIABLES
  api,     \* [Keys -> Obj \cup {None}]: the objects on the API server
  nver,    \* last resource version of the API server (one counter for all keys)
  log,     \* sequence of [k, live, o]: the events of the API server
  cache,   \* [Keys -> Obj \cup {None}]: c.resources
  idx,     \* [UIDs -> SUBSET Keys]: c.parentUIDToChildren
  held,    \* sequence of [ev, s]: events that a goroutine read and did not apply
  pos,     \* index in log of the next event for the current watch
  sess,    \* the current watch session
  alive,   \* a watch is running
  synced,  \* syncStatus.syncTime is set
  ops

vars == <<api, nver, log, cache, idx, held, pos, sess, alive, synced, ops>>

Obj == [uid : UIDs, own : UIDs \cup {NoOwner}, ver : 1..MaxV]

\* The index that the resources give: the value of c.parentUIDToChildren that
\* must hold after each event.
Compute(c) == [u \in UIDs |-> {k \in Keys : c[k] # None /\ c[k].own = u}]

EmptyIdx == [u \in UIDs |-> {}]
EmptyCache == [k \in Keys |-> None]

Init ==
  /\ api = EmptyCache
  /\ nver = 0
  /\ log = <<>>
  /\ cache = EmptyCache
  /\ idx = EmptyIdx
  /\ held = <<>>
  /\ pos = 1
  /\ sess = 0
  /\ alive = FALSE
  /\ synced = FALSE
  /\ ops = 0

\* ---- the cache operations (all run with the store lock) ----

\* removeIndexes + delete from c.resources (onNodeRemoved).
RemoveNode(s, k) ==
  IF s.cache[k] = None THEN s
  ELSE LET o == s.cache[k] IN
    [cache |-> [s.cache EXCEPT ![k] = None],
     idx   |-> [u \in UIDs |-> IF u = o.own THEN s.idx[u] \ {k} ELSE s.idx[u]]]

\* setNode: c.resources[key] = n, then updateParentUIDToChildren(old, n).
SetNode(s, k, n) ==
  LET old == s.cache[k]
      oldP == IF old = None \/ old.own = NoOwner THEN {} ELSE {old.own}
      newP == IF n.own = NoOwner THEN {} ELSE {n.own}
  IN [cache |-> [s.cache EXCEPT ![k] = n],
      idx   |-> [u \in UIDs |->
                   IF u \in oldP \ newP THEN s.idx[u] \ {k}
                   ELSE IF u \in newP \ oldP THEN s.idx[u] \cup {k}
                   ELSE s.idx[u]]]

\* onNodeUpdated: a new UID for the same key is a removal, then an addition.
OnNodeUpdated(s, k, n) ==
  IF s.cache[k] # None /\ s.cache[k].uid # n.uid
    THEN SetNode(RemoveNode(s, k), k, n)
    ELSE SetNode(s, k, n)

\* replaceResourceCache (relist): update the keys with another version, remove
\* the keys that the list does not have.
RECURSIVE Replace(_, _)
Replace(s, ks) ==
  IF ks = {} THEN s
  ELSE LET k == CHOOSE x \in ks : TRUE
           rest == ks \ {k}
           s1 == IF api[k] = None
                   THEN RemoveNode(s, k)
                   ELSE IF s.cache[k] = None \/ s.cache[k].ver # api[k].ver
                          THEN OnNodeUpdated(s, k, api[k])
                          ELSE s
       IN Replace(s1, rest)

\* ---- the steps ----

\* The API server creates, updates or deletes an object. A delete and a create
\* of the same name with another UID are two writes.
Write ==
  /\ nver < MaxV
  /\ \E k \in Keys :
       \/ \* create
          /\ api[k] = None
          /\ \E u \in UIDs, w \in UIDs \cup {NoOwner} :
               LET o == [uid |-> u, own |-> w, ver |-> nver + 1] IN
                 /\ api' = [api EXCEPT ![k] = o]
                 /\ log' = Append(log, [k |-> k, live |-> TRUE, o |-> o])
       \/ \* update: same UID, new owner reference
          /\ api[k] # None
          /\ \E w \in UIDs \cup {NoOwner} :
               LET o == [uid |-> api[k].uid, own |-> w, ver |-> nver + 1] IN
                 /\ api' = [api EXCEPT ![k] = o]
                 /\ log' = Append(log, [k |-> k, live |-> TRUE, o |-> o])
       \/ \* delete
          /\ api[k] # None
          /\ LET o == [uid |-> api[k].uid, own |-> api[k].own, ver |-> nver + 1] IN
               /\ api' = [api EXCEPT ![k] = None]
               /\ log' = Append(log, [k |-> k, live |-> FALSE, o |-> o])
  /\ nver' = nver + 1
  /\ UNCHANGED <<cache, idx, held, pos, sess, alive, synced, ops>>

\* EnsureSynced -> sync: the cache is reset (c.resources, nsIndex and
\* parentUIDToChildren are new maps), then each listed object goes through setNode.
Sync ==
  /\ ~synced
  /\ LET s0 == [cache |-> EmptyCache, idx |-> EmptyIdx]
         s1 == [s0 EXCEPT !.cache = api, !.idx = Compute(api)]
     IN /\ cache' = s1.cache
        /\ idx' = s1.idx
  /\ sess' = sess + 1
  /\ alive' = TRUE
  /\ synced' = TRUE
  /\ pos' = Len(log) + 1
  /\ UNCHANGED <<api, nver, log, held, ops>>

\* The watch goroutine reads an event. One goroutine holds one event at a time.
Read ==
  /\ alive
  /\ pos <= Len(log)
  /\ held = <<>>
  /\ held' = Append(held, [ev |-> log[pos], s |-> sess])
  /\ pos' = pos + 1
  /\ UNCHANGED <<api, nver, log, cache, idx, sess, alive, synced, ops>>

\* The goroutine takes the store lock and applies the event
\* (processEventWithResource, watch_engine.go:511-524).
Apply ==
  /\ held # <<>>
  /\ LET h == Head(held)
         e == h.ev
         s == [cache |-> cache, idx |-> idx]
         stale == Fix /\ (h.s # sess \/ ~alive)
         r == IF stale THEN s
              ELSE IF e.live THEN OnNodeUpdated(s, e.k, e.o)
              ELSE RemoveNode(s, e.k)      \* a Deleted event has no UID check
     IN /\ held' = Tail(held)
        /\ cache' = r.cache
        /\ idx' = r.idx
  /\ UNCHANGED <<api, nver, log, pos, sess, alive, synced, ops>>

\* Invalidate: it cancels the watches and clears syncTime.
Invalidate ==
  /\ AllowInvalidate /\ ops < MaxOps
  /\ alive
  /\ alive' = FALSE
  /\ synced' = FALSE
  /\ ops' = ops + 1
  /\ UNCHANGED <<api, nver, log, cache, idx, held, pos, sess>>

\* stopWatching: the group-kind is purged (replaceResourceCache with no items).
Stop ==
  /\ AllowStop /\ ops < MaxOps
  /\ alive
  /\ alive' = FALSE
  /\ cache' = EmptyCache
  /\ idx' = [u \in UIDs |-> {}]
  /\ ops' = ops + 1
  /\ UNCHANGED <<api, nver, log, held, pos, sess, synced>>

\* The relist after "resource version too old" (loadInitialState with lock=true).
Relist ==
  /\ AllowRelist /\ ops < MaxOps
  /\ alive
  /\ LET r == Replace([cache |-> cache, idx |-> idx], Keys)
     IN /\ cache' = r.cache
        /\ idx' = r.idx
  /\ sess' = sess + 1
  /\ pos' = Len(log) + 1
  /\ ops' = ops + 1
  /\ UNCHANGED <<api, nver, log, held, alive, synced>>

Next == Write \/ Sync \/ Read \/ Apply \/ Invalidate \/ Stop \/ Relist
Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ api \in [Keys -> Obj \cup {None}]
  /\ cache \in [Keys -> Obj \cup {None}]
  /\ idx \in [UIDs -> SUBSET Keys]

\* The index equals the value that the resources give, after each step.
IndexInv == idx = Compute(cache)

\* Convergence: when the cluster is quiet and the cache is synced and watching,
\* the cache equals the cluster (same objects, same UIDs, same versions).
Quiet == /\ synced /\ alive /\ held = <<>> /\ pos > Len(log)
Converged == Quiet => cache = api

\* The UID in the cache is the UID in the cluster. A delete of an old UID that a
\* goroutine read before a relist must not remove the object with the new UID (#30705).
UidSafe == Quiet => \A k \in Keys : cache[k].uid = api[k].uid

\* The version of a key in the cache does not go down while the key stays.
NoRegression ==
  [][\A k \in Keys : (cache'[k] # None /\ cache[k] # None /\ cache'[k].uid = cache[k].uid)
                      => cache'[k].ver >= cache[k].ver]_vars
=============================================================================
