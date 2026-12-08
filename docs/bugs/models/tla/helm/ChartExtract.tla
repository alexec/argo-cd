------------------------------ MODULE ChartExtract ------------------------------
(***************************************************************************)
(* Requests that call ExtractChart (util/helm/client.go:197) for the same  *)
(* chart and version. Code at commit 7cf2459ed.                            *)
(*                                                                         *)
(*   1. tempDir = CreateTempDir (line 206). It holds the extracted chart.  *)
(*   2. repoLock.Lock(cachedChartPath) (line 217). It is a key lock of     *)
(*      this process.                                                      *)
(*   3. If the archive does not exist: `helm pull` into tempDest (line     *)
(*      276 or 282), check that tempDest has one file (line 294), and      *)
(*      os.Rename it to cachedChartPath (line 300). Rename is atomic.      *)
(*   4. untarChart (line 306) reads the archive. The caller closes the     *)
(*      returned closer, which deletes tempDir.                            *)
(*                                                                         *)
(* Fail is a choice of the environment for the pull of a request:          *)
(*   ok       the pull writes one file.                                    *)
(*   count    the pull writes two files, or none (line 294).               *)
(*   rename   the rename fails (line 300).                                 *)
(* In the count and rename paths the code returns an error and does not    *)
(* delete tempDir. FixCleanup deletes it in these paths, as the other      *)
(* error paths of the function do.                                         *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Reqs, FixCleanup

NoReq == 0

VARIABLES
    pc,         \* new, lock, check, pull, rename, untar, closer, done
    fail,       \* per request: ok, count, rename (chosen when the request starts)
    hasTemp,    \* per request: its tempDir exists
    archive,    \* none, full (the cached archive)
    lockHolder

vars == <<pc, fail, hasTemp, archive, lockHolder>>

Init == /\ pc = [r \in Reqs |-> "new"]
        /\ fail \in [Reqs -> {"ok", "count", "rename"}]
        /\ hasTemp = [r \in Reqs |-> FALSE]
        /\ archive = "none"
        /\ lockHolder = NoReq

MkTemp(r) ==
    /\ pc[r] = "new"
    /\ hasTemp' = [hasTemp EXCEPT ![r] = TRUE]
    /\ pc' = [pc EXCEPT ![r] = "lock"]
    /\ UNCHANGED <<fail, archive, lockHolder>>

Lock(r) ==
    /\ pc[r] = "lock"
    /\ lockHolder = NoReq
    /\ lockHolder' = r
    /\ pc' = [pc EXCEPT ![r] = "check"]
    /\ UNCHANGED <<fail, hasTemp, archive>>

\* line 221
Check(r) ==
    /\ pc[r] = "check"
    /\ pc' = [pc EXCEPT ![r] = IF archive = "full" THEN "untar" ELSE "pull"]
    /\ UNCHANGED <<fail, hasTemp, archive, lockHolder>>

\* lines 251-300: a failure returns an error and releases the lock (defer, line 218)
Pull(r) ==
    /\ pc[r] = "pull"
    /\ IF fail[r] = "count"
          THEN /\ pc' = [pc EXCEPT ![r] = "done"]
               /\ hasTemp' = [hasTemp EXCEPT ![r] = ~FixCleanup /\ hasTemp[r]]
               /\ lockHolder' = NoReq
          ELSE /\ pc' = [pc EXCEPT ![r] = "rename"]
               /\ UNCHANGED <<hasTemp, lockHolder>>
    /\ UNCHANGED <<fail, archive>>

Rename(r) ==
    /\ pc[r] = "rename"
    /\ IF fail[r] = "rename"
          THEN /\ pc' = [pc EXCEPT ![r] = "done"]
               /\ hasTemp' = [hasTemp EXCEPT ![r] = ~FixCleanup /\ hasTemp[r]]
               /\ lockHolder' = NoReq
               /\ UNCHANGED archive
          ELSE /\ archive' = "full"
               /\ pc' = [pc EXCEPT ![r] = "untar"]
               /\ UNCHANGED <<hasTemp, lockHolder>>
    /\ UNCHANGED fail

\* line 306. The lock is still held. Then the function returns and releases the lock.
Untar(r) ==
    /\ pc[r] = "untar"
    /\ lockHolder' = NoReq
    /\ pc' = [pc EXCEPT ![r] = "closer"]
    /\ UNCHANGED <<fail, hasTemp, archive>>

\* The caller closes the closer: tempDir is deleted.
Close(r) ==
    /\ pc[r] = "closer"
    /\ hasTemp' = [hasTemp EXCEPT ![r] = FALSE]
    /\ pc' = [pc EXCEPT ![r] = "done"]
    /\ UNCHANGED <<fail, archive, lockHolder>>

Done == \A r \in Reqs : pc[r] = "done"

Next == \/ \E r \in Reqs : MkTemp(r) \/ Lock(r) \/ Check(r) \/ Pull(r) \/ Rename(r) \/ Untar(r) \/ Close(r)
        \/ (Done /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Property: a request reads the archive only when it is complete.
NoPartialArchive == \A r \in Reqs : pc[r] = "untar" => archive = "full"

\* Property: when all requests are done, no temporary folder is left.
NoLeak == Done => \A r \in Reqs : ~hasTemp[r]
=============================================================================
