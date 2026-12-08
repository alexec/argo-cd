------------------------------ MODULE HelmBuild ------------------------------
(***************************************************************************)
(* Requests that process one Helm app path in one checkout of the repo     *)
(* server. Code at commit 7cf2459ed (the same as master 9ed20acb8 for      *)
(* these files).                                                           *)
(*                                                                         *)
(* One request is helmTemplate (reposerver/repository/repository.go:1229): *)
(*   1. h.Template (line 1354): `helm template`. There is no lock.         *)
(*   2. If it fails with a missing dependency, runHelmBuild (line 1188):   *)
(*      take manifestGenerateLock(appPath) (line 1189), check the marker   *)
(*      file (line 1196), run `helm dependency build` (line 1203), write   *)
(*      the marker (line 1207), release the lock.                          *)
(*   3. Run h.Template again (line 1383).                                  *)
(*                                                                         *)
(* `helm dependency build` writes charts/ in steps (helm 4.3.3,            *)
(* pkg/downloader/manager.go:247-375): while it runs, `charts` is partial. *)
(* A `helm template` that runs at that time fails with "found in           *)
(* Chart.yaml, but missing in charts/ directory".                          *)
(*                                                                         *)
(* AllowKill: the build process dies (ARGOCD_EXEC_TIMEOUT, SIGKILL, out    *)
(* of memory). Helm 4 then leaves tmpcharts-<pid>. Helm 3 up to 3.14 uses  *)
(* the fixed name `tmpcharts` (TmpFixedName), and a second build fails     *)
(* with "rename charts tmpcharts: file exists" (issue 5107).               *)
(* FixRW: one proposed fix. `helm template` takes a read lock and the      *)
(* build takes the write lock of the app path.                             *)
(* FixCleanup: the other proposed fix. runHelmBuild deletes the temporary  *)
(* folder of a failed build.                                               *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Reqs, AllowKill, TmpFixedName, FixRW, FixCleanup

NoReq == 0

VARIABLES
    pc,          \* per request: new, tmpl1, lock, check, build, building, tmpl2, done
    res,         \* per request: result of its first template: ok or missing
    lockHolder,  \* the request that holds manifestGenerateLock(appPath)
    building,    \* the request whose `helm dependency build` runs
    charts,      \* none, partial, full
    marker,      \* the file .argocd-helm-dep-up exists
    tmpLeft,     \* a temporary folder of a build is in the chart folder
    blocked      \* a build failed because of a temporary folder (ghost)

vars == <<pc, res, lockHolder, building, charts, marker, tmpLeft, blocked>>

Init == /\ pc = [r \in Reqs |-> "new"]
        /\ res = [r \in Reqs |-> "ok"]
        /\ lockHolder = NoReq
        /\ building = NoReq
        /\ charts = "none"
        /\ marker = FALSE
        /\ tmpLeft = FALSE
        /\ blocked = FALSE

Running(r) == pc[r] \in {"tmpl1", "tmpl2"}   \* `helm template` of r runs

\* repository.go:1354. The result depends on the state of charts when the command starts.
TemplateBegin(r) ==
    /\ pc[r] = "new"
    /\ FixRW => building = NoReq
    /\ pc' = [pc EXCEPT ![r] = "tmpl1"]
    /\ res' = [res EXCEPT ![r] = IF charts = "full" THEN "ok" ELSE "missing"]
    /\ UNCHANGED <<lockHolder, building, charts, marker, tmpLeft, blocked>>

TemplateEnd(r) ==
    /\ pc[r] = "tmpl1"
    /\ pc' = [pc EXCEPT ![r] = IF res[r] = "ok" THEN "done" ELSE "lock"]
    /\ UNCHANGED <<res, lockHolder, building, charts, marker, tmpLeft, blocked>>

\* repository.go:1189
Lock(r) ==
    /\ pc[r] = "lock"
    /\ lockHolder = NoReq
    /\ lockHolder' = r
    /\ pc' = [pc EXCEPT ![r] = "check"]
    /\ UNCHANGED <<res, building, charts, marker, tmpLeft, blocked>>

\* repository.go:1196. With the marker, the request returns and runs the template again.
Check(r) ==
    /\ pc[r] = "check"
    /\ IF marker
          THEN /\ lockHolder' = NoReq
               /\ pc' = [pc EXCEPT ![r] = "tmpl2"]
          ELSE /\ pc' = [pc EXCEPT ![r] = "build"]
               /\ UNCHANGED lockHolder
    /\ UNCHANGED <<res, building, charts, marker, tmpLeft, blocked, building>>

\* repository.go:1203 (util/helm/cmd.go:355). With the fixed name, a folder of a dead build blocks it.
BuildStart(r) ==
    /\ pc[r] = "build"
    /\ building = NoReq
    /\ FixRW => \A q \in Reqs : ~Running(q)
    /\ IF tmpLeft /\ TmpFixedName
          THEN /\ blocked' = TRUE
               /\ lockHolder' = NoReq
               /\ pc' = [pc EXCEPT ![r] = "done"]
               /\ UNCHANGED <<building, charts>>
          ELSE /\ building' = r
               /\ charts' = "partial"
               /\ pc' = [pc EXCEPT ![r] = "building"]
               /\ UNCHANGED <<lockHolder, blocked>>
    /\ UNCHANGED <<res, marker, tmpLeft>>

\* repository.go:1207
BuildEnd(r) ==
    /\ pc[r] = "building"
    /\ building' = NoReq
    /\ charts' = "full"
    /\ marker' = TRUE
    /\ lockHolder' = NoReq
    /\ pc' = [pc EXCEPT ![r] = "tmpl2"]
    /\ UNCHANGED <<res, tmpLeft, blocked>>

\* The build process dies. Argo CD returns the error and does not look at the chart folder.
Kill(r) ==
    /\ AllowKill
    /\ pc[r] = "building"
    /\ building' = NoReq
    /\ lockHolder' = NoReq
    /\ tmpLeft' = ~FixCleanup
    /\ pc' = [pc EXCEPT ![r] = "done"]
    /\ UNCHANGED <<res, charts, marker, blocked>>

\* repository.go:1383
Template2(r) ==
    /\ pc[r] = "tmpl2"
    /\ pc' = [pc EXCEPT ![r] = "done"]
    /\ UNCHANGED <<res, lockHolder, building, charts, marker, tmpLeft, blocked>>

Done == \A r \in Reqs : pc[r] = "done"

Next == \/ \E r \in Reqs : \/ TemplateBegin(r) \/ TemplateEnd(r) \/ Lock(r) \/ Check(r)
                           \/ BuildStart(r) \/ BuildEnd(r) \/ Kill(r) \/ Template2(r)
        \/ (Done /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Property: no `helm template` runs while a build of the same path runs.
NoTemplateDuringBuild == \A r \in Reqs : Running(r) => building = NoReq

\* Property: a failed build does not block the next build.
NoBlockedByLeftover == ~blocked

\* Property: when no request runs, no temporary folder of a build is left.
NoLeftover == Done => ~tmpLeft
=============================================================================
