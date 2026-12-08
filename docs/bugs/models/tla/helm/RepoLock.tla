-------------------------------- MODULE RepoLock --------------------------------
(***************************************************************************)
(* repositoryLock.Lock (reposerver/repository/lock.go:25). Code at commit  *)
(* 7cf2459ed. It shares one checkout of a repository between requests.     *)
(*                                                                         *)
(* A request asks for a revision and says if it allows concurrent use.     *)
(*  - If the state has no revision (lock.go:58), the request runs init     *)
(*    (a git checkout, with clean when needed, line 66), sets the state    *)
(*    revision, and goes on.                                               *)
(*  - If the state has the same revision and both allow concurrent use     *)
(*    (line 77), the request goes on at once.                              *)
(*  - Else it waits (line 83).                                             *)
(* When the last holder closes (lines 37-42), the state revision is set   *)
(* "" and lastRevision is set.                                             *)
(*                                                                         *)
(* A revision 0 stands for the empty string. The state uses "" for "no     *)
(* holder", so a holder with the revision "" looks like no holder.         *)
(* The callers of repoLock.Lock pass a resolved commit SHA, so this does   *)
(* not happen now (RepoLockEmptyRevision.cfg shows what would happen).     *)
(*                                                                         *)
(* Untracked files: a run leaves files of its revision in the checkout     *)
(* (for example the marker .argocd-helm-dep-up and charts/). init cleans   *)
(* when the last operation was not concurrent or when the revision         *)
(* changed (lock.go:60-65).                                                *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Reqs, Revs

VARIABLES
    pc,          \* per request: new, held, done
    reqRev,      \* per request: its revision (chosen at the start)
    reqConc,     \* per request: it allows concurrent use
    stateRev,    \* state.revision, 0 is ""
    lastRev,     \* state.lastRevision
    count,       \* state.processCount
    stateConc,   \* state.allowConcurrent
    checkout,    \* the revision that the git checkout has now
    untracked    \* the revisions whose untracked files are in the checkout

vars == <<pc, reqRev, reqConc, stateRev, lastRev, count, stateConc, checkout, untracked>>

Init == /\ pc = [r \in Reqs |-> "new"]
        /\ reqRev \in [Reqs -> Revs]
        /\ reqConc \in [Reqs -> BOOLEAN]
        /\ stateRev = 0
        /\ lastRev = 0
        /\ count = 0
        /\ stateConc = FALSE
        /\ checkout = 0
        /\ untracked = {}

Holders == {r \in Reqs : pc[r] = "held"}

\* The first holder: init runs, with clean when needed.
LockFirst(r) ==
    /\ pc[r] = "new"
    /\ stateRev = 0
    /\ LET needsClean == ~stateConc \/ lastRev # reqRev[r]
       IN untracked' = IF needsClean THEN {reqRev[r]} ELSE untracked \cup {reqRev[r]}
    /\ checkout' = reqRev[r]
    /\ stateRev' = reqRev[r]
    /\ count' = 1
    /\ stateConc' = reqConc[r]
    /\ pc' = [pc EXCEPT ![r] = "held"]
    /\ UNCHANGED <<reqRev, reqConc, lastRev>>

\* A later holder of the same revision.
LockJoin(r) ==
    /\ pc[r] = "new"
    /\ stateRev # 0
    /\ stateRev = reqRev[r]
    /\ stateConc /\ reqConc[r]
    /\ count' = count + 1
    /\ pc' = [pc EXCEPT ![r] = "held"]
    /\ UNCHANGED <<reqRev, reqConc, stateRev, lastRev, stateConc, checkout, untracked>>

Unlock(r) ==
    /\ pc[r] = "held"
    /\ count' = count - 1
    /\ IF count = 1
          THEN /\ lastRev' = stateRev
               /\ stateRev' = 0
          ELSE UNCHANGED <<lastRev, stateRev>>
    /\ pc' = [pc EXCEPT ![r] = "done"]
    /\ UNCHANGED <<reqRev, reqConc, stateConc, checkout, untracked>>

Done == \A r \in Reqs : pc[r] = "done"

Next == \/ \E r \in Reqs : LockFirst(r) \/ LockJoin(r) \/ Unlock(r)
        \/ (Done /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Property: all holders use the revision that the checkout has.
OneRevision == \A r \in Holders : reqRev[r] = checkout

\* Property: no file of another revision is in the checkout of a holder.
NoStaleFiles == Holders # {} => untracked \subseteq {checkout}
=============================================================================
