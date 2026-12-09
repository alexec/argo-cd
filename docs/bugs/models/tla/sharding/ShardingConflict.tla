-------------------------- MODULE ShardingConflict --------------------------
(***************************************************************************)
(* A model of the conflicts on the shard mapping ConfigMap, of the retry   *)
(* loop at the start of a controller pod, and of a heartbeat that fails.   *)
(* Code at commit 1b39fe956 (argoproj/argo-cd master).                     *)
(*                                                                         *)
(* ShardingDynamic.tla does Get and Update in one step. Here they are two  *)
(* steps, with the resourceVersion of the ConfigMap, so that another pod   *)
(* can write between them. The Update of an old version fails with a       *)
(* Conflict. A Create of a ConfigMap that exists fails with AlreadyExists. *)
(*                                                                         *)
(* A pod runs:                                                             *)
(*  1. GetClusterSharding (sharding.go:458-511): a loop of 1 +             *)
(*     AppControllerHeartbeatUpdateRetryCount = 3 = Attempts calls of      *)
(*     GetOrUpdateShardFromConfigMap (sharding.go:306-330). Each call is   *)
(*     Get, then Create or Update. The loop passes the shard that the      *)
(*     previous call returned (-1 after an error). The loop does not stop  *)
(*     after a success. The error of the last call goes to CheckError,     *)
(*     which exits the process. An error that is not a Conflict (for       *)
(*     example AlreadyExists) stops the loop at once, and exits.           *)
(*  2. the heartbeat, readinessHealthCheck (appcontroller.go:279-310):     *)
(*     GetOrUpdateShardFromConfigMap, then UpdateShard. When it fails,     *)
(*     the probe fails and the pod keeps its shard.                        *)
(*                                                                         *)
(* FixLoop: the loop stops at the first success, a Conflict or             *)
(*   AlreadyExists is retried, and when all the attempts fail the pod      *)
(*   starts with shard -1 and the heartbeat gives the shard.               *)
(* AllowHBFail: a heartbeat can fail for another reason (API server        *)
(*   error, timeout). AllowExpire: the entry of a pod expires              *)
(*   (HeartbeatTimeout passes) when its heartbeat fails.                   *)
(* FixFence: a pod with a failed heartbeat sets its shard to -1 before     *)
(*   its entry can expire (a lease: the pod stops after a time that is     *)
(*   shorter than HeartbeatTimeout).                                       *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS
    Pods,        \* pod ids, positive integers
    Replicas,    \* spec.replicas (constant)
    Attempts,    \* 1 + AppControllerHeartbeatUpdateRetryCount
    MaxRv,       \* bound on the resourceVersion (state constraint RvBound)
    FixLoop, FixFence, AllowHBFail, AllowExpire

NoPod == 0
Empty == [name |-> NoPod, fresh |-> FALSE]

VARIABLES
    cm,        \* the entries; <<>> if the ConfigMap does not exist
    rv,        \* resourceVersion of the ConfigMap
    pst,       \* "none", "start" (in GetClusterSharding), "run", "exited"
    ppc,       \* "get", "put", "idle", "hbput"
    snap, snaprv,  \* what the last Get returned
    iter,      \* calls done in the loop
    cur,       \* the shardNumber variable of the loop
    lasterr,   \* error of the last call: "ok", "conflict", "exists"
    got,       \* a call of the loop did succeed
    hbfailed,  \* the last heartbeat failed
    pshard     \* ClusterSharding.Shard

vars == <<cm, rv, pst, ppc, snap, snaprv, iter, cur, lasterr, got, hbfailed, pshard>>

-----------------------------------------------------------------------------
Grow(d, r) == IF Len(d) < r THEN d \o [i \in 1..(r - Len(d)) |-> Empty] ELSE d
Shrink(d, r) == IF Len(d) > r THEN [i \in 1..r |-> Empty] ELSE d
Resized(d, r) == Shrink(Grow(d, r), r)     \* sharding.go:360-373

FirstIdx(d, P(_)) ==
    IF \E i \in 1..Len(d) : P(i)
    THEN CHOOSE i \in 1..Len(d) : P(i) /\ \A j \in 1..(i-1) : ~P(j)
    ELSE 0

\* The result of GetOrUpdateShardFromConfigMap for the data d that the Get
\* returned (<<>>: not found), the pod p and the shard s of the caller:
\* [cm |-> new entries, shard |-> the shard]. sharding.go:318-418.
Calc(d, p, s) ==
    IF d = <<>>
    THEN \* the default ConfigMap, sharding.go:315-330
        LET sh == IF s = -1 THEN 0 ELSE s
        IN [cm |-> [i \in 1..Replicas |-> IF i = sh + 1 THEN [name |-> p, fresh |-> TRUE] ELSE Empty],
            shard |-> sh]
    ELSE
        LET d0 == Resized(d, Replicas)
            given == s # -1 /\ s < Replicas                              \* :375
            mine == FirstIdx(d0, LAMBDA i : d0[i].name = p)              \* :387-399
            d1 == IF given THEN [d0 EXCEPT ![s + 1] = [name |-> p, fresh |-> TRUE]]
                  ELSE IF mine # 0 THEN [d0 EXCEPT ![mine] = [name |-> p, fresh |-> TRUE]]
                  ELSE d0
            s1 == IF given THEN s ELSE mine - 1
            free == FirstIdx(d1, LAMBDA i : d1[i].name = NoPod \/ ~d1[i].fresh)   \* :404-416
        IN IF s1 # -1 THEN [cm |-> d1, shard |-> s1]
           ELSE IF free # 0 THEN [cm |-> [d1 EXCEPT ![free] = [name |-> p, fresh |-> TRUE]], shard |-> free - 1]
           ELSE [cm |-> d1, shard |-> -1]

\* The Create or Update of pod p, with the data of its last Get.
\* "ok", "conflict" or "exists".
WriteResult(p) ==
    IF snap[p] = <<>>
    THEN IF cm = <<>> THEN "ok" ELSE "exists"        \* Create, sharding.go:325
    ELSE IF rv = snaprv[p] THEN "ok" ELSE "conflict"  \* Update with resourceVersion, :349

-----------------------------------------------------------------------------
Init ==
    /\ cm = <<>>
    /\ rv = 0
    /\ pst = [p \in Pods |-> "none"]
    /\ ppc = [p \in Pods |-> "get"]
    /\ snap = [p \in Pods |-> <<>>]
    /\ snaprv = [p \in Pods |-> 0]
    /\ iter = [p \in Pods |-> 0]
    /\ cur = [p \in Pods |-> -1]
    /\ lasterr = [p \in Pods |-> "ok"]
    /\ got = [p \in Pods |-> FALSE]
    /\ hbfailed = [p \in Pods |-> FALSE]
    /\ pshard = [p \in Pods |-> -1]

Start(p) ==
    /\ pst[p] = "none"
    /\ pst' = [pst EXCEPT ![p] = "start"]
    /\ UNCHANGED <<cm, rv, ppc, snap, snaprv, iter, cur, lasterr, got, hbfailed, pshard>>

\* The Get of a call in the loop of GetClusterSharding.
StartGet(p) ==
    /\ pst[p] = "start" /\ ppc[p] = "get"
    /\ snap' = [snap EXCEPT ![p] = cm]
    /\ snaprv' = [snaprv EXCEPT ![p] = rv]
    /\ ppc' = [ppc EXCEPT ![p] = "put"]
    /\ UNCHANGED <<cm, rv, pst, iter, cur, lasterr, got, hbfailed, pshard>>

\* The Create or Update of a call in the loop, and the loop test.
StartPut(p) ==
    /\ pst[p] = "start" /\ ppc[p] = "put"
    /\ LET res == WriteResult(p)
           c == Calc(snap[p], p, cur[p])
           n == iter[p] + 1
           newcur == IF res = "ok" THEN c.shard ELSE -1   \* an error returns -1
           \* the loop test, sharding.go:481-495
           exit == IF FixLoop THEN FALSE
                   ELSE IF res = "exists" THEN TRUE
                   ELSE res = "conflict" /\ n = Attempts   \* CheckError(err)
           done == IF FixLoop THEN res = "ok" \/ n = Attempts ELSE n = Attempts
           leave == exit \/ done
       IN /\ cm' = IF res = "ok" THEN c.cm ELSE cm
          /\ rv' = IF res = "ok" THEN rv + 1 ELSE rv
          /\ iter' = [iter EXCEPT ![p] = n]
          /\ cur' = [cur EXCEPT ![p] = newcur]
          /\ lasterr' = [lasterr EXCEPT ![p] = res]
          /\ got' = [got EXCEPT ![p] = got[p] \/ res = "ok"]
          /\ pst' = [pst EXCEPT ![p] = IF exit THEN "exited" ELSE IF leave THEN "run" ELSE "start"]
          /\ ppc' = [ppc EXCEPT ![p] = IF leave THEN "idle" ELSE "get"]
          /\ pshard' = [pshard EXCEPT ![p] = IF leave THEN newcur ELSE -1]
    /\ UNCHANGED <<snap, snaprv, hbfailed>>

\* readinessHealthCheck, appcontroller.go:279-310: the Get of the heartbeat.
HBGet(p) ==
    /\ pst[p] = "run" /\ ppc[p] = "idle"
    /\ snap' = [snap EXCEPT ![p] = cm]
    /\ snaprv' = [snaprv EXCEPT ![p] = rv]
    /\ ppc' = [ppc EXCEPT ![p] = "hbput"]
    /\ UNCHANGED <<cm, rv, pst, iter, cur, lasterr, got, hbfailed, pshard>>

\* The Create or Update of the heartbeat. On an error the probe fails and the
\* pod keeps its shard (appcontroller.go:295-297).
HBPut(p) ==
    /\ pst[p] = "run" /\ ppc[p] = "hbput"
    /\ LET res == WriteResult(p)
           c == Calc(snap[p], p, -1)
       IN /\ cm' = IF res = "ok" THEN c.cm ELSE cm
          /\ rv' = IF res = "ok" THEN rv + 1 ELSE rv
          /\ pshard' = [pshard EXCEPT ![p] = IF res = "ok" THEN c.shard ELSE @]
          /\ hbfailed' = [hbfailed EXCEPT ![p] = res # "ok"]
    /\ ppc' = [ppc EXCEPT ![p] = "idle"]
    /\ UNCHANGED <<pst, snap, snaprv, iter, cur, lasterr, got>>

\* The heartbeat fails for another reason: the API server is not available.
HBFail(p) ==
    /\ AllowHBFail
    /\ pst[p] = "run" /\ ppc[p] \in {"idle", "hbput"}
    /\ ppc' = [ppc EXCEPT ![p] = "idle"]
    /\ hbfailed' = [hbfailed EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<cm, rv, pst, snap, snaprv, iter, cur, lasterr, got, pshard>>

\* FixFence: a pod with a failed heartbeat stops processing clusters.
Fence(p) ==
    /\ FixFence
    /\ pst[p] = "run" /\ hbfailed[p] /\ pshard[p] # -1
    /\ pshard' = [pshard EXCEPT ![p] = -1]
    /\ UNCHANGED <<cm, rv, pst, ppc, snap, snaprv, iter, cur, lasterr, got, hbfailed>>

\* HeartbeatTimeout passes for the entry i of a pod whose heartbeat fails.
Expire(i) ==
    /\ AllowExpire
    /\ i \in 1..Len(cm)
    /\ cm[i].name # NoPod /\ cm[i].fresh
    /\ pst[cm[i].name] = "run" /\ hbfailed[cm[i].name]
    /\ ~FixFence \/ pshard[cm[i].name] = -1
    /\ cm' = [cm EXCEPT ![i].fresh = FALSE]
    /\ rv' = rv + 1
    /\ UNCHANGED <<pst, ppc, snap, snaprv, iter, cur, lasterr, got, hbfailed, pshard>>

Next ==
    \/ \E p \in Pods : Start(p) \/ StartGet(p) \/ StartPut(p) \/ HBGet(p) \/ HBPut(p) \/ HBFail(p) \/ Fence(p)
    \/ \E i \in 1..Len(cm) : Expire(i)

Spec == Init /\ [][Next]_vars

\* The heartbeat writes without end: TLC checks the states with at most MaxRv writes.
RvBound == rv <= MaxRv

-----------------------------------------------------------------------------
\* A conflict on the ConfigMap does not stop the controller.
NeverExits == \A p \in Pods : pst[p] # "exited"

\* After a successful call, the loop does not call again.
StopAfterSuccess == \A p \in Pods : ~(pst[p] = "start" /\ got[p] /\ ppc[p] = "get")

\* Two running pods never have the same shard.
AtMostOneShardOwner ==
    \A p, q \in Pods : (p # q /\ pst[p] = "run" /\ pst[q] = "run" /\ pshard[p] >= 0) => pshard[p] # pshard[q]
=============================================================================
