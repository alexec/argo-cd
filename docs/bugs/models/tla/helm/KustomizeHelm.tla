----------------------------- MODULE KustomizeHelm -----------------------------
(***************************************************************************)
(* Two Applications are two overlays of one kustomize base that has        *)
(* helmCharts. Both build in one checkout of the repo server, and both     *)
(* use the folder base/charts. Code at commit 7cf2459ed.                   *)
(*                                                                         *)
(* GenerateManifests runs `kustomize build` for each request               *)
(* (reposerver/repository/repository.go:1503, util/kustomize/              *)
(* kustomize.go:124). The repo lock lets both run (lock.go:77, same        *)
(* revision, AllowsConcurrentProcessing is true). Nothing else is locked.  *)
(* kustomize v5.8.3 (api/internal/builtins/HelmChartInflationGenerator.go) *)
(* in Generate:                                                            *)
(*   1. chartExistsLocally (line 283, 362): is charts/<name> a folder?     *)
(*   2. If not, `helm pull --untar --untardir charts` (line 288).          *)
(*   3. `helm template` of the folder (line 301).                          *)
(* The pull writes the folder in steps: it is partial while it runs.       *)
(*                                                                         *)
(* FixLock: one proposed fix. GenerateManifests takes a lock of the        *)
(* checkout around `kustomize build` when --enable-helm is set.            *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Reqs, FixLock

NoReq == 0

VARIABLES
    pc,         \* new, check, pull, pulling, read, done
    chartDir,   \* none, partial, full
    puller,     \* the request whose `helm pull` runs
    lockHolder, \* the request that holds the lock of the checkout (FixLock)
    collision,  \* two pulls ran together: "archive already exists" (ghost)
    readPartial \* a build read a partial chart folder (ghost)

vars == <<pc, chartDir, puller, lockHolder, collision, readPartial>>

Init == /\ pc = [r \in Reqs |-> "new"]
        /\ chartDir = "none"
        /\ puller = NoReq
        /\ lockHolder = NoReq
        /\ collision = FALSE
        /\ readPartial = FALSE

Start(r) ==
    /\ pc[r] = "new"
    /\ IF FixLock THEN /\ lockHolder = NoReq /\ lockHolder' = r
                  ELSE UNCHANGED lockHolder
    /\ pc' = [pc EXCEPT ![r] = "check"]
    /\ UNCHANGED <<chartDir, puller, collision, readPartial>>

\* HelmChartInflationGenerator.go:362. A partial folder exists.
Check(r) ==
    /\ pc[r] = "check"
    /\ pc' = [pc EXCEPT ![r] = IF chartDir # "none" THEN "read" ELSE "pull"]
    /\ UNCHANGED <<chartDir, puller, lockHolder, collision, readPartial>>

\* HelmChartInflationGenerator.go:288. The second pull finds the archive.
PullBegin(r) ==
    /\ pc[r] = "pull"
    /\ IF puller # NoReq
          THEN /\ collision' = TRUE
               /\ pc' = [pc EXCEPT ![r] = "done"]
               /\ lockHolder' = IF lockHolder = r THEN NoReq ELSE lockHolder
               /\ UNCHANGED <<chartDir, puller>>
          ELSE /\ puller' = r
               /\ chartDir' = "partial"
               /\ pc' = [pc EXCEPT ![r] = "pulling"]
               /\ UNCHANGED <<lockHolder, collision>>
    /\ UNCHANGED readPartial

PullEnd(r) ==
    /\ pc[r] = "pulling"
    /\ puller' = NoReq
    /\ chartDir' = "full"
    /\ pc' = [pc EXCEPT ![r] = "read"]
    /\ UNCHANGED <<lockHolder, collision, readPartial>>

\* HelmChartInflationGenerator.go:301
Read(r) ==
    /\ pc[r] = "read"
    /\ readPartial' = (readPartial \/ chartDir = "partial")
    /\ pc' = [pc EXCEPT ![r] = "done"]
    /\ lockHolder' = IF lockHolder = r THEN NoReq ELSE lockHolder
    /\ UNCHANGED <<chartDir, puller, collision>>

Done == \A r \in Reqs : pc[r] = "done"

Next == \/ \E r \in Reqs : Start(r) \/ Check(r) \/ PullBegin(r) \/ PullEnd(r) \/ Read(r)
        \/ (Done /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Property: two builds never pull the same chart together.
NoCollision == ~collision

\* Property: a build never reads a chart folder that another build writes.
NoPartialRead == ~readPartial
=============================================================================
