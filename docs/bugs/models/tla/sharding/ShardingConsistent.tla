------------------------- MODULE ShardingConsistent -------------------------
(***************************************************************************)
(* A model of consistent hashing with bounded loads in the application     *)
(* controller, and of the application counts that it uses. Code at commit  *)
(* 1b39fe956 (argoproj/argo-cd master).                                    *)
(*                                                                         *)
(* Each controller pod keeps its own copy of the clusters and of the       *)
(* applications (ClusterSharding.Clusters and ClusterSharding.Apps,        *)
(* controller/sharding/cache.go). A pod computes the shard of each cluster *)
(* (updateDistribution, cache.go:181) only when it adds or removes a       *)
(* cluster, or adds or removes an application in its copy. The shard of a  *)
(* cluster depends on the number of applications of each cluster           *)
(* (createConsistentHashingWithBoundLoads, sharding.go:203).               *)
(*                                                                         *)
(* The Application informer handlers (appcontroller.go:3455-3540) call    *)
(* AddApp, UpdateApp and DeleteApp only if canProcessApp is true, that is, *)
(* only for the applications of the clusters that the pod owns. Init       *)
(* (cache.go:104, called at start) loads all the applications.             *)
(*                                                                         *)
(* CountAll turns on the proposed fix: the handlers count each             *)
(* application before the canProcessApp check.                             *)
(*                                                                         *)
(* Approximations:                                                         *)
(*  - The pod with shard p is the pod p. The shard mapping ConfigMap is in *)
(*    ShardingConflict.tla.                                                *)
(*  - The walk of the hash ring in GetLeast (consistent.go:117) starts at  *)
(*    the position of the cluster and goes to the next shards. In the      *)
(*    model the ring has one position for each shard: the start is         *)
(*    hash[c], and the next shards are (hash[c]+1) mod replicas, ...       *)
(*  - A pod gets a change of replicas at one step (FixReplicas of          *)
(*    ShardingDynamic.tla is on).                                          *)
(*  - An application keeps its destination cluster.                        *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets, TLC

CONSTANTS
    Pods,        \* pod numbers (the shard of pod p is p), 0..N-1
    Clusters,    \* cluster ids, naturals
    Apps,        \* application names
    HashPos,     \* the possible ring positions of a cluster (naturals)
    InitApps,    \* the applications that exist at the start
    InitRepl,    \* spec.replicas at the start
    ReplSizes,   \* values of spec.replicas
    MaxOps,      \* bound on the changes (clusters, applications, replicas)
    AppsFirst,   \* TRUE: no application change after the first cluster deletion
    CountAll     \* the fix

VARIABLES
    cl,          \* the clusters that exist
    ex,          \* the applications that exist
    repl,        \* spec.replicas
    ops,         \* number of changes so far
    up,          \* the set of pods that run
    pcl,         \* pcl[p]: ClusterSharding.Clusters of pod p
    pseen,       \* pseen[p]: the applications that the informer of pod p has
    pcount,      \* pcount[p]: ClusterSharding.Apps of pod p (the ones it counts)
    prepl,       \* prepl[p]: ClusterSharding.Replicas of pod p
    pshard,      \* pshard[p]: ClusterSharding.Shards of pod p: cluster -> shard
    dest,        \* dest[a]: the cluster of application a (TLC tries all of them)
    hash,        \* hash[c]: the position of cluster c on the ring (TLC tries all of them)
    hist         \* history, for DeleteKeepsOneOwner: [del, ok]

vars == <<cl, ex, repl, ops, up, pcl, pseen, pcount, prepl, pshard, dest, hash, hist>>

-----------------------------------------------------------------------------
(* The distribution function. *)

RECURSIVE Sorted(_)
Sorted(S) ==
    IF S = {} THEN <<>>
    ELSE LET m == CHOOSE x \in S : \A y \in S : x <= y
         IN <<m>> \o Sorted(S \ {m})

RECURSIVE SumLoad(_, _)
SumLoad(load, R) == IF R = 0 THEN 0 ELSE load[R-1] + SumLoad(load, R-1)

\* consistent.go:245 loadOK: load < ceil(1.25 * max(1, (total+1) div R))
Bound(load, R) ==
    LET avg0 == (SumLoad(load, R) + 1) \div R
        avg  == IF avg0 = 0 THEN 1 ELSE avg0
    IN (5 * avg + 3) \div 4

\* createConsistentHashingWithBoundLoads, sharding.go:203-241: the clusters,
\* sorted by id, take the first shard from the ring position of the cluster
\* that has a load below the bound. Then the load of that shard grows by
\* the number of applications that the pod counts for this cluster.
RECURSIVE Walk(_, _, _, _, _, _, _)
Walk(hs, ds, cs, load, acc, R, cnt) ==
    IF cs = <<>> THEN acc
    ELSE
      LET c == Head(cs)
          bound == Bound(load, R)
          k == CHOOSE k \in 0..(R-1) :
                  /\ load[(hs[c] + k) % R] < bound
                  /\ \A j \in 0..(k-1) : ~(load[(hs[c] + j) % R] < bound)
          s == (hs[c] + k) % R
          n == Cardinality({a \in cnt : ds[a] = c})
      IN Walk(hs, ds, Tail(cs), [load EXCEPT ![s] = @ + n], acc @@ (c :> s), R, cnt)

Dist(hs, ds, cls, cnt, R) == Walk(hs, ds, Sorted(cls), [s \in 0..(R-1) |-> 0], [c \in {} |-> 0], R, cnt)

\* IsManagedCluster, cache.go:86-99: a cluster that is not in Shards has shard 0.
ShardOf(p, c) == IF c \in DOMAIN pshard[p] THEN pshard[p][c] ELSE 0

Owns(p, c) == p \in up /\ ShardOf(p, c) = p

-----------------------------------------------------------------------------
Init ==
    /\ hash \in [Clusters -> HashPos]
    /\ dest \in [Apps -> Clusters]
    /\ cl = Clusters
    /\ ex = InitApps
    /\ repl = InitRepl
    /\ ops = 0
    /\ up = {p \in Pods : p < InitRepl}
    /\ pcl = [p \in Pods |-> Clusters]
    /\ pseen = [p \in Pods |-> InitApps]
    /\ pcount = [p \in Pods |-> InitApps]
    /\ prepl = [p \in Pods |-> InitRepl]
    /\ pshard = [p \in Pods |-> Dist(hash, dest, Clusters, InitApps, InitRepl)]
    /\ hist = [del |-> FALSE, ok |-> FALSE]

\* A pod starts: GetClusterSharding, then Init with all the clusters and all
\* the applications (appcontroller.go:955-968).
Start(p) ==
    /\ p \notin up
    /\ p < repl
    /\ up' = up \cup {p}
    /\ pcl' = [pcl EXCEPT ![p] = cl]
    /\ pseen' = [pseen EXCEPT ![p] = ex]
    /\ pcount' = [pcount EXCEPT ![p] = ex]
    /\ prepl' = [prepl EXCEPT ![p] = repl]
    /\ pshard' = [pshard EXCEPT ![p] = Dist(hash, dest, cl, ex, repl)]
    /\ UNCHANGED <<cl, ex, repl, ops, dest, hash>>

Stop(p) ==
    /\ p \in up
    /\ p >= repl
    /\ up' = up \ {p}
    /\ UNCHANGED <<cl, ex, repl, ops, pcl, pseen, pcount, prepl, pshard, dest, hash>>

\* A person changes spec.replicas.
Scale(r) ==
    /\ ops < MaxOps
    /\ r # repl
    /\ repl' = r
    /\ ops' = ops + 1
    /\ UNCHANGED <<cl, ex, up, pcl, pseen, pcount, prepl, pshard, dest, hash>>

\* A person adds or deletes a cluster secret.
ToggleCluster(c) ==
    /\ ops < MaxOps
    /\ cl' = IF c \in cl THEN cl \ {c} ELSE cl \cup {c}
    /\ ops' = ops + 1
    /\ UNCHANGED <<ex, repl, up, pcl, pseen, pcount, prepl, pshard, dest, hash>>

\* A person creates or deletes an application.
ToggleApp(a) ==
    /\ ops < MaxOps
    /\ ~(AppsFirst /\ hist.del)
    /\ ex' = IF a \in ex THEN ex \ {a} ELSE ex \cup {a}
    /\ ops' = ops + 1
    /\ UNCHANGED <<cl, repl, up, pcl, pseen, pcount, prepl, pshard, dest, hash>>

\* The cluster informer of pod p gets the change of cluster c:
\* ClusterSharding.Add / Delete, then updateDistribution (cache.go:123-148).
SyncCluster(p, c) ==
    /\ p \in up
    /\ (c \in pcl[p]) # (c \in cl)
    /\ LET ncl == IF c \in cl THEN pcl[p] \cup {c} ELSE pcl[p] \ {c}
       IN /\ pcl' = [pcl EXCEPT ![p] = ncl]
          /\ pshard' = [pshard EXCEPT ![p] = Dist(hash, dest, ncl, pcount[p], prepl[p])]
    /\ UNCHANGED <<cl, ex, repl, ops, up, pseen, pcount, prepl, dest, hash>>

\* The Application informer of pod p gets the creation or the deletion of
\* application a: AddFunc / DeleteFunc, appcontroller.go:3455-3466 and
\* 3526-3539. canProcessApp is IsManagedCluster of the destination.
SyncApp(p, a) ==
    /\ p \in up
    /\ (a \in pseen[p]) # (a \in ex)
    /\ pseen' = [pseen EXCEPT ![p] = IF a \in ex THEN @ \cup {a} ELSE @ \ {a}]
    /\ LET count == CountAll \/ Owns(p, dest[a])
           ncnt == IF ~count THEN pcount[p]
                   ELSE IF a \in ex THEN pcount[p] \cup {a} ELSE pcount[p] \ {a}
           changed == ncnt # pcount[p]
       IN /\ pcount' = [pcount EXCEPT ![p] = ncnt]
          \* AddApp and DeleteApp call updateDistribution when the set changes.
          /\ pshard' = IF changed
                       THEN [pshard EXCEPT ![p] = Dist(hash, dest, pcl[p], ncnt, prepl[p])]
                       ELSE pshard
    /\ UNCHANGED <<cl, ex, repl, ops, up, pcl, prepl, dest, hash>>

\* The pod gets the new spec.replicas (the heartbeat, with the fix of 24520).
SyncRepl(p) ==
    /\ p \in up
    /\ prepl[p] # repl
    /\ prepl' = [prepl EXCEPT ![p] = repl]
    /\ pshard' = [pshard EXCEPT ![p] = Dist(hash, dest, pcl[p], pcount[p], repl)]
    /\ UNCHANGED <<cl, ex, repl, ops, up, pcl, pseen, pcount, dest, hash>>

-----------------------------------------------------------------------------
\* The pods agree with the truth, and the right pods run.
Stable ==
    /\ up = {p \in Pods : p < repl}
    /\ \A p \in up : pcl[p] = cl /\ pseen[p] = ex /\ prepl[p] = repl

OneOwner == \A c \in cl : Cardinality({p \in Pods : Owns(p, c)}) = 1

StableBad == Stable /\ ~OneOwner

Core ==
    \/ \E p \in Pods : Start(p) \/ Stop(p) \/ SyncRepl(p)
    \/ \E r \in ReplSizes : Scale(r)
    \/ \E c \in Clusters : ToggleCluster(c) \/ \E p \in Pods : SyncCluster(p, c)
    \/ \E a \in Apps : ToggleApp(a) \/ \E p \in Pods : SyncApp(p, a)

\* hist.del: a cluster has been deleted. hist.ok: when the first cluster was
\* deleted, the pods were stable and each cluster had one owner.
Next ==
    /\ Core
    /\ hist' = IF ~hist.del /\ (cl \ cl' # {})
               THEN [del |-> TRUE, ok |-> Stable /\ OneOwner]
               ELSE hist

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
\* When the pods are stable, each cluster has exactly one owner.
StableExactlyOneOwner == Stable => OneOwner

\* The pods agreed when a cluster was deleted: when they are stable again,
\* they still agree.
DeleteKeepsOneOwner == (hist.del /\ hist.ok) => ~StableBad
=============================================================================
