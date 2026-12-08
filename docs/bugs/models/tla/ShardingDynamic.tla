--------------------------- MODULE ShardingDynamic ---------------------------
(***************************************************************************)
(* A model of dynamic cluster distribution in the application controller   *)
(* (ARGOCD_ENABLE_DYNAMIC_CLUSTER_DISTRIBUTION=true, controller as a       *)
(* Deployment). Code at commit 59b359e41.                                  *)
(*                                                                         *)
(* It has:                                                                 *)
(*  - the shard mapping ConfigMap (argocd-app-controller-shard-cm), a list *)
(*    of entries {controllerName, heartbeat}. Time is not modelled: an     *)
(*    entry is "fresh" or "expired" (HeartbeatTimeout has passed).         *)
(*  - spec.replicas of the Deployment, which a person can change.          *)
(*  - controller pods. At start, GetClusterSharding                        *)
(*    (controller/sharding/sharding.go:458) reads spec.replicas and gives  *)
(*    it to NewClusterSharding, which keeps it in ClusterSharding.Replicas *)
(*    and in the distribution function.                                    *)
(*  - the heartbeat in readinessHealthCheck                                *)
(*    (controller/appcontroller.go:279): GetOrUpdateShardFromConfigMap     *)
(*    with the current spec.replicas, then UpdateShard(shard).             *)
(*    Get + Update with resourceVersion is one atomic step: a conflict     *)
(*    changes nothing (the probe fails and the pod keeps its shard).       *)
(*  - the cluster filter isManagedShard (controller/sharding/cache.go:86): *)
(*    pod p processes cluster c if Dist(c, replicas of p) = shard of p.    *)
(*    Dist is LegacyDistributionFunction: hash(c) mod replicas. Here the   *)
(*    hash of cluster c is c.                                              *)
(*                                                                         *)
(* FixReplicas turns on one possible fix: a heartbeat also sets the        *)
(* replicas of the pod's distribution function to spec.replicas.           *)
(* AllowExpire lets any entry expire at any time (a pod that cannot write  *)
(* its heartbeat for HeartbeatTimeout, for example after API errors).      *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS
    Pods,         \* pod ids (hostnames), a set of positive integers
    Clusters,     \* cluster "hashes", a set of naturals
    ReplicaSizes, \* values that spec.replicas can have
    InitReplicas, \* spec.replicas at the start
    MaxScale,     \* bound on the number of changes of spec.replicas
    FixReplicas,
    AllowExpire

NoPod == 0

VARIABLES
    cm,          \* the ConfigMap entries: <<[name, fresh]>>; index i is shard i-1
    replicas,    \* spec.replicas of the Deployment
    scales,      \* number of changes of spec.replicas so far
    podState,    \* "none" (not started), "running", "gone"
    podShard,    \* ClusterSharding.Shard, -1 if none
    podReplicas, \* ClusterSharding.Replicas (and the distribution function)
    synced       \* the pod did a heartbeat after the last change of spec.replicas

vars == <<cm, replicas, scales, podState, podShard, podReplicas, synced>>

Running == {p \in Pods : podState[p] = "running"}

Empty == [name |-> NoPod, fresh |-> FALSE]

DefaultCM(r) == [i \in 1..r |-> Empty]

Init ==
    /\ cm = <<>>                \* not found; the first heartbeat makes it
    /\ replicas = InitReplicas
    /\ scales = 0
    /\ podState = [p \in Pods |-> "none"]
    /\ podShard = [p \in Pods |-> -1]
    /\ podReplicas = [p \in Pods |-> 0]
    /\ synced = [p \in Pods |-> FALSE]

-----------------------------------------------------------------------------
(* getOrUpdateShardNumberForController, sharding.go:357, with shard = -1   *)
(* (ARGOCD_CONTROLLER_SHARD is not set on a Deployment).                   *)

\* sharding.go:360-367: add empty entries up to replicas
Grow(d, r) == IF Len(d) < r THEN d \o [i \in 1..(r - Len(d)) |-> Empty] ELSE d
\* sharding.go:371-373: more entries than replicas: replace all of them
Shrink(d, r) == IF Len(d) > r THEN DefaultCM(r) ELSE d
Resized(d, r) == Shrink(Grow(d, r), r)

FirstIdx(d, P(_)) ==
    IF \E i \in 1..Len(d) : P(i)
    THEN CHOOSE i \in 1..Len(d) : P(i) /\ \A j \in 1..(i-1) : ~P(j)
    ELSE 0

-----------------------------------------------------------------------------
(* Actions *)

\* GetOrUpdateShardFromConfigMap(replicas = r), then UpdateShard: the new
\* ConfigMap and the shard of pod p. Get + Update with resourceVersion is
\* one step; a conflict is a step that changes nothing (not modelled).
HB(p, r) ==
    LET d0   == Resized(cm, r)
        mine == FirstIdx(d0, LAMBDA i : d0[i].name = p)                     \* :387-399
        free == FirstIdx(d0, LAMBDA i : d0[i].name = NoPod \/ ~d0[i].fresh) \* :404-416
        idx  == IF mine # 0 THEN mine ELSE free
    IN /\ cm' = IF idx # 0
               THEN [d0 EXCEPT ![idx] = [name |-> p, fresh |-> TRUE]]
               ELSE d0
       /\ podShard' = [podShard EXCEPT ![p] = idx - 1]   \* -1 if none

\* The Deployment starts a pod while fewer pods run than spec.replicas.
\* GetClusterSharding, sharding.go:458-511: replicasCount := spec.replicas,
\* GetOrUpdateShardFromConfigMap, then NewClusterSharding(shard, replicasCount).
Start(p) ==
    /\ podState[p] = "none"
    /\ Cardinality(Running) < replicas
    /\ podState' = [podState EXCEPT ![p] = "running"]
    /\ podReplicas' = [podReplicas EXCEPT ![p] = replicas]
    /\ synced' = [synced EXCEPT ![p] = TRUE]
    /\ HB(p, replicas)
    /\ UNCHANGED <<replicas, scales>>

\* The ReplicaSet deletes a pod while more pods run than spec.replicas.
Stop(p) ==
    /\ podState[p] = "running"
    /\ Cardinality(Running) > replicas
    /\ podState' = [podState EXCEPT ![p] = "gone"]
    /\ UNCHANGED <<cm, replicas, scales, podShard, podReplicas, synced>>

\* A person changes spec.replicas.
Scale(r) ==
    /\ scales < MaxScale
    /\ r # replicas
    /\ replicas' = r
    /\ scales' = scales + 1
    /\ synced' = [p \in Pods |-> FALSE]
    /\ UNCHANGED <<cm, podState, podShard, podReplicas>>

\* readinessHealthCheck, appcontroller.go:279-310, with the current
\* spec.replicas from the Deployment informer.
Heartbeat(p) ==
    /\ podState[p] = "running"
    /\ HB(p, replicas)
    /\ podReplicas' = IF FixReplicas
                      THEN [podReplicas EXCEPT ![p] = replicas]
                      ELSE podReplicas
    /\ synced' = [synced EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<replicas, scales, podState>>

\* HeartbeatTimeout passes for an entry. The pod of a gone entry writes no
\* more heartbeats. With AllowExpire, a running pod can also miss them.
Expire(i) ==
    /\ i \in 1..Len(cm)
    /\ cm[i].name # NoPod
    /\ cm[i].fresh
    /\ AllowExpire \/ podState[cm[i].name] = "gone"
    /\ cm' = [cm EXCEPT ![i].fresh = FALSE]
    /\ UNCHANGED <<replicas, scales, podState, podShard, podReplicas, synced>>

Next ==
    \/ \E p \in Pods : Start(p) \/ Stop(p) \/ Heartbeat(p)
    \/ \E r \in ReplicaSizes : Scale(r)
    \/ \E i \in 1..Len(cm) : Expire(i)

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Properties *)

\* isManagedShard, cache.go:86-99, with LegacyDistributionFunction.
Owns(p, c) ==
    /\ podState[p] = "running"
    /\ podShard[p] >= 0
    /\ podReplicas[p] > 0
    /\ c % podReplicas[p] = podShard[p]

Owners(c) == {p \in Pods : Owns(p, c)}

\* All the pods have done a heartbeat after the last change of spec.replicas
\* (synced), and after it: the pods that
\* run are the ones the Deployment wants, each has a different shard, and
\* the ConfigMap agrees with each pod.
Settled ==
    /\ Cardinality(Running) = replicas
    /\ Len(cm) = replicas
    /\ \A p \in Running :
          /\ synced[p]
          /\ podShard[p] >= 0
          /\ podShard[p] < Len(cm)
          /\ cm[podShard[p] + 1].name = p
          /\ cm[podShard[p] + 1].fresh
    /\ \A i \in 1..Len(cm) : cm[i].name \in Running

\* When the system is settled, exactly one pod processes each cluster.
SettledExactlyOneOwner ==
    Settled => \A c \in Clusters : Cardinality(Owners(c)) = 1

\* At no time do two pods process the same cluster.
AtMostOneOwner == \A c \in Clusters : Cardinality(Owners(c)) <= 1
=============================================================================
