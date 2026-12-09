------------------------- MODULE OperationRefresh -------------------------
(***************************************************************************)
(* A model of the application controller for one Application: the         *)
(* operation (sync) worker, the refresh worker with auto-sync, the        *)
(* refresh annotation, and the Terminate API of the server.               *)
(*                                                                         *)
(* Code (master 9ed20acb8, same as the base branch for these files):      *)
(*   controller/appcontroller.go: processAppOperationQueueItem (1067),    *)
(*   processRequestedAppOperation (1599), keepTerminating (1817),         *)
(*   operationStatePatch (1828), setOperationStateIfPhase (1845),         *)
(*   processAppRefreshQueueItem (2172), needRefreshAppStatus (2510),      *)
(*   handleRefreshAnnotation (2759), autoSync (3015),                     *)
(*   alreadyAttemptedSync (3169), requestAppRefresh (1038),               *)
(*   isRefreshRequested (1057).                                           *)
(*   controller/state.go: evaluateRevisionChanges (465).                  *)
(*   server/application/application.go: TerminateOperation (2595).        *)
(*   util/argo/argo.go: SetAppOperation (1049), RefreshApp (326).         *)
(*                                                                         *)
(* One operation worker is one controller replica that processes the app. *)
(* NWorkers = 2 means that two replicas process the app (a shard that     *)
(* two controllers own, or a controller that is not sharded).             *)
(*                                                                         *)
(* Git: each new commit changes the files under the app path. With        *)
(* Paths = TRUE the app has the manifest-generate-paths annotation.       *)
(* Each controller write is one atomic step. A refresh and an operation   *)
(* worker are two steps: a read, then a write.                            *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS
    NRev,       \* Git revisions 1..NRev. HEAD moves up
    NWorkers,   \* operation workers (controller replicas that own the app): 1 or 2
    NTerm,      \* number of Terminate API calls
    NReq,       \* number of user refresh requests (the refresh annotation)
    Paths,      \* TRUE: the app has the manifest-generate-paths annotation
    AutoSync,   \* TRUE: spec.syncPolicy.automated (no selfHeal)
    Periodic,   \* TRUE: the periodic refresh (comparison expiry) happens
    FixOpTest,  \* TRUE: the fix for the stuck Syncing state (a test on the operation in each state write)
    FixSynced,  \* TRUE: the fix for the skipped auto-sync (compare with the synced revision)
    FixTermEarly \* TRUE: the fix for Terminate before the controller starts the operation

VARIABLES
    head,        \* the revision that HEAD resolves to
    appOp,       \* Application.operation: 0 = nil, else the revision of the operation
    gen,         \* identity of the current operation (counts SetAppOperation calls)
    phase,       \* status.operationState.phase: none (nil) | Running | Terminating | Succeeded | Terminated
    syncedRev,   \* status.operationState.syncResult.revision (0 = nil)
    deployed,    \* the revision that is live in the cluster (0 = none)
    cmpRev,      \* status.sync.revision: the last compared revision (0 = nil)
    annot,       \* the refresh annotation is set
    annotTs,     \* the refresh timestamp annotation (a counter)
    lastCmpTs,   \* the largest timestamp that a finished refresh read before its compare
    memReq,      \* refreshRequestedApps[app] (in memory)
    tick,        \* the comparison expiry (periodic refresh) is due
    reqs, terms, \* number of user refresh requests and Terminate calls made so far
    polls,       \* number of Running poll writes for the current operation (at most 2)
    applyN,      \* number of workers that finished the apply of the current operation
    opLost,      \* a stale worker cleared an operation that is not its own
    undone,      \* a worker wrote Running over Terminating
    termRejected,\* the Terminate API answered "No operation is in progress"
    wpc,         \* worker: idle | loaded
    wgen, wrev, wph,  \* worker: operation identity, revision and phase that it read
    rpc,         \* refresh worker: idle | mid
    rts, rhead, rop, rphase, rsynced, rdeployed, rmay  \* refresh worker: what it read

vars == <<head, appOp, gen, phase, syncedRev, deployed, cmpRev, annot, annotTs,
          lastCmpTs, memReq, tick, reqs, terms, polls, applyN, opLost, undone,
          termRejected, wpc, wgen, wrev, wph, rpc, rts, rhead, rop, rphase,
          rsynced, rdeployed, rmay>>

Workers == 1..NWorkers
Completed(p) == p \in {"Succeeded", "Terminated"}

TypeOK ==
    /\ head \in 1..NRev /\ appOp \in 0..NRev /\ deployed \in 0..NRev
    /\ phase \in {"none", "Running", "Terminating", "Succeeded", "Terminated"}

Init ==
    \* An automated sync to revision 1 was just requested. The controller did not start it.
    /\ head = 1 /\ appOp = 1 /\ gen = 1 /\ phase = "none"
    /\ syncedRev = 0 /\ deployed = 0 /\ cmpRev = 1
    /\ annot = FALSE /\ annotTs = 0 /\ lastCmpTs = 0
    /\ memReq = FALSE /\ tick = FALSE
    /\ reqs = 0 /\ terms = 0 /\ polls = 0 /\ applyN = 0
    /\ opLost = FALSE /\ undone = FALSE /\ termRejected = FALSE
    /\ wpc = [w \in Workers |-> "idle"]
    /\ wgen = [w \in Workers |-> 0] /\ wrev = [w \in Workers |-> 0]
    /\ wph = [w \in Workers |-> "none"]
    /\ rpc = "idle" /\ rts = 0 /\ rhead = 0 /\ rop = 0 /\ rphase = "none"
    /\ rsynced = 0 /\ rdeployed = 0 /\ rmay = FALSE

(***************************************************************************)
(* Environment                                                             *)
(***************************************************************************)

\* A commit arrives at the Git repository.
HeadMoves ==
    /\ head < NRev /\ head' = head + 1
    /\ UNCHANGED <<appOp, gen, phase, syncedRev, deployed, cmpRev, annot, annotTs,
                   lastCmpTs, memReq, tick, reqs, terms, polls, applyN, opLost, undone,
                   termRejected, wpc, wgen, wrev, wph, rpc, rts, rhead, rop,
                   rphase, rsynced, rdeployed, rmay>>

\* The comparison expires (statusRefreshTimeout). appcontroller.go:2531.
Tick ==
    /\ Periodic /\ ~tick /\ tick' = TRUE
    /\ UNCHANGED <<head, appOp, gen, phase, syncedRev, deployed, cmpRev, annot,
                   annotTs, lastCmpTs, memReq, reqs, terms, polls, applyN, opLost, undone,
                   termRejected, wpc, wgen, wrev, wph, rpc, rts, rhead, rop,
                   rphase, rsynced, rdeployed, rmay>>

\* A user requests a refresh: util/argo/argo.go:326 (RefreshApp) sets the
\* annotation and a new timestamp in one patch.
UserRefresh ==
    /\ reqs < NReq /\ reqs' = reqs + 1
    /\ annot' = TRUE /\ annotTs' = annotTs + 1
    /\ UNCHANGED <<head, appOp, gen, phase, syncedRev, deployed, cmpRev, lastCmpTs,
                   memReq, tick, terms, polls, applyN, opLost, undone, termRejected, wpc,
                   wgen, wrev, wph, rpc, rts, rhead, rop, rphase, rsynced,
                   rdeployed, rmay>>

\* The Terminate API: server/application/application.go:2595.
\* Line 2619: it fails if the operation or the operation state is nil.
\* Line 2623: it sets the phase to Terminating (an Update with a conflict check).
\* FixTermEarly: when the operation state is nil, the server removes the
\* operation (the controller did not start it).
Terminate ==
    /\ terms < NTerm /\ terms' = terms + 1
    /\ IF appOp # 0 /\ phase # "none"
         THEN /\ phase' = "Terminating"
              /\ UNCHANGED <<appOp, termRejected>>
       ELSE IF appOp # 0 /\ phase = "none" /\ FixTermEarly
         THEN /\ appOp' = 0 /\ phase' = "Terminated"
              /\ UNCHANGED termRejected
       ELSE /\ termRejected' = (termRejected \/ appOp # 0)
            /\ UNCHANGED <<appOp, phase>>
    /\ UNCHANGED <<head, gen, syncedRev, deployed, cmpRev, annot, annotTs, lastCmpTs,
                   memReq, tick, reqs, polls, applyN, opLost, undone, wpc, wgen, wrev, wph,
                   rpc, rts, rhead, rop, rphase, rsynced, rdeployed, rmay>>

(***************************************************************************)
(* Operation worker: processAppOperationQueueItem + processRequestedAppOperation *)
(***************************************************************************)

\* appcontroller.go:1100-1115: it reads the fresh app. It continues if
\* app.Operation is set. appcontroller.go:1670: the phase it read decides
\* what it does.
Load(w) ==
    /\ wpc[w] = "idle" /\ appOp # 0
    /\ wpc' = [wpc EXCEPT ![w] = "loaded"]
    /\ wgen' = [wgen EXCEPT ![w] = gen]
    /\ wrev' = [wrev EXCEPT ![w] = appOp]
    /\ wph' = [wph EXCEPT ![w] = phase]
    /\ UNCHANGED <<head, appOp, gen, phase, syncedRev, deployed, cmpRev, annot,
                   annotTs, lastCmpTs, memReq, tick, reqs, terms, polls, applyN,
                   opLost, undone, termRejected, rpc, rts, rhead, rop, rphase, rsynced,
                   rdeployed, rmay>>

\* The write of the worker is accepted. FixOpTest adds a test on the operation:
\* the stored operation must be the one that the worker read.
WriteOk(w) == ~FixOpTest \/ (appOp # 0 /\ gen = wgen[w])

\* appcontroller.go:1780-1790 and 1845-1900: the write of a Running state
\* (the sync is not finished). The patch tests that the stored phase is the
\* expected phase (the phase that the worker read, empty for a new operation).
\* If the test fails, the code reads the app again, and keepTerminating (1817)
\* gives the fresh phase. The code retries with that phase as the expected phase.
\* Only Terminating changes the state that is written.
FinalRun(w) ==
    /\ wpc[w] = "loaded" /\ polls < 2 /\ wph[w] # "Terminating"
    /\ polls' = polls + 1
    /\ wpc' = [wpc EXCEPT ![w] = "idle"]
    /\ IF ~WriteOk(w) THEN UNCHANGED phase
       ELSE IF wph[w] = "none" \/ phase = wph[w] THEN phase' = "Running"
       ELSE IF phase = "Terminating" THEN phase' = "Terminating"
       ELSE phase' = "Running"          \* retry with expected = fresh phase: the test passes
    /\ undone' = (undone \/ (phase = "Terminating" /\ phase' = "Running"))
    /\ UNCHANGED <<head, appOp, gen, syncedRev, deployed, cmpRev, annot, annotTs,
                   lastCmpTs, memReq, tick, reqs, terms, applyN, opLost,
                   termRejected, wgen, wrev, wph, rpc, rts, rhead, rop, rphase,
                   rsynced, rdeployed, rmay>>

\* appcontroller.go:1780-1810: the sync is finished (or terminated). The patch
\* (1828) writes the state and sets /operation to null. It has no test. Then
\* requestAppRefresh (1807) sets the in-memory refresh request.
FinalDone(w) ==
    /\ wpc[w] = "loaded"
    /\ wpc' = [wpc EXCEPT ![w] = "idle"]
    /\ applyN' = IF wgen[w] = gen THEN applyN + 1 ELSE applyN
    /\ IF WriteOk(w)
         THEN /\ phase' = IF wph[w] = "Terminating" THEN "Terminated" ELSE "Succeeded"
              /\ appOp' = 0
              /\ opLost' = (opLost \/ (appOp # 0 /\ gen # wgen[w]))
              /\ deployed' = IF wph[w] = "Terminating" THEN deployed ELSE wrev[w]
              /\ syncedRev' = IF wph[w] = "Terminating" THEN syncedRev ELSE wrev[w]
              /\ memReq' = TRUE
         ELSE UNCHANGED <<phase, appOp, opLost, deployed, syncedRev, memReq>>
    /\ UNCHANGED <<head, gen, cmpRev, undone, annot, annotTs, lastCmpTs, tick, reqs, terms,
                   polls, termRejected, wgen, wrev, wph, rpc, rts, rhead, rop,
                   rphase, rsynced, rdeployed, rmay>>

(***************************************************************************)
(* Refresh worker: processAppRefreshQueueItem                              *)
(***************************************************************************)

NeedRefresh == annot \/ tick \/ memReq

\* evaluateRevisionChanges (state.go:465): with the paths annotation, the
\* repo server compares the new revision with the synced revision. The code
\* passes app.Status.Sync.Revision (state.go:476), which is the last compared
\* revision. FixSynced passes the revision of the last sync.
\* A new commit always changes the app paths.
MayChange ==
    LET base == IF FixSynced THEN syncedRev ELSE cmpRev
    IN IF Paths /\ base # 0 THEN head # base ELSE TRUE

\* appcontroller.go:2519-2562 (needRefreshAppStatus) reads the informer copy
\* and picks the reason in this order: annotation, expiry, controller request.
\* appcontroller.go:2178-2200: the worker reads, then compares (state.go).
RStart ==
    /\ rpc = "idle" /\ NeedRefresh
    /\ rpc' = "mid"
    /\ rts' = annotTs /\ rhead' = head /\ rop' = appOp /\ rphase' = phase
    /\ rsynced' = syncedRev /\ rdeployed' = deployed /\ rmay' = MayChange
    /\ tick' = IF annot THEN tick ELSE FALSE
    /\ memReq' = IF annot \/ tick THEN memReq ELSE FALSE
    /\ UNCHANGED <<head, appOp, gen, phase, syncedRev, deployed, cmpRev, annot,
                   annotTs, lastCmpTs, reqs, terms, polls, applyN, opLost, undone,
                   termRejected, wpc, wgen, wrev, wph>>

\* alreadyAttemptedSync (appcontroller.go:3169): compares the revisions only if
\* the compare said that the revisions may have changes (3190).
AlreadyAttempted ==
    /\ rphase # "none"
    /\ (rphase = "Terminated" \/ ~rmay \/ rsynced = rhead)

\* appcontroller.go:3015-3140 (autoSync): skip if the app (informer copy)
\* has an operation, or is not OutOfSync, or the sync was already attempted.
\* SetAppOperation (argo.go:1049) reads the app again and fails if an
\* operation exists; it sets operation and clears the operation state.
\* Then (2330-2480) the status is written, and the refresh annotation is
\* removed with a test on the timestamp (appcontroller.go:2822-2837).
RFinish ==
    /\ rpc = "mid" /\ rpc' = "idle"
    /\ LET outOfSync == rdeployed # rhead
           setOp == AutoSync /\ rop = 0 /\ outOfSync /\ ~AlreadyAttempted /\ appOp = 0
       IN /\ IF setOp
                THEN /\ appOp' = rhead /\ gen' = gen + 1 /\ phase' = "none"
                     /\ syncedRev' = 0 /\ polls' = 0 /\ applyN' = 0
                ELSE UNCHANGED <<appOp, gen, phase, syncedRev, polls, applyN>>
    /\ cmpRev' = rhead
    /\ annot' = IF annot /\ annotTs = rts THEN FALSE ELSE annot
    /\ lastCmpTs' = IF rts > lastCmpTs THEN rts ELSE lastCmpTs
    /\ UNCHANGED <<head, deployed, annotTs, memReq, tick, reqs, terms, opLost, undone,
                   termRejected, wpc, wgen, wrev, wph, rts, rhead, rop, rphase,
                   rsynced, rdeployed, rmay>>

Next ==
    \/ HeadMoves \/ Tick \/ UserRefresh \/ Terminate
    \/ \E w \in Workers : Load(w) \/ FinalRun(w) \/ FinalDone(w)
    \/ RStart \/ RFinish

Fairness ==
    /\ WF_vars(RStart) /\ WF_vars(RFinish) /\ WF_vars(Tick)
    /\ \A w \in Workers : WF_vars(Load(w)) /\ WF_vars(FinalDone(w))

Spec == Init /\ [][Next]_vars /\ Fairness

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

\* The app never shows Syncing after the operation ends. When the operation
\* field is nil, the operation state must be nil or completed. Else the UI
\* shows Syncing, and Terminate says "No operation is in progress".
NoStuckSyncing == ~(appOp = 0 /\ phase \in {"Running", "Terminating"})

\* A worker never clears an operation that it did not read.
NoLostOperation == ~opLost

\* An operation never runs two times.
RunsOnce == applyN <= 1

\* Terminate is not rejected while the UI shows an operation.
TerminateAccepted == ~termRejected

\* A terminate request is never undone: Terminating never goes back to Running.
NeverUndoTerminate == ~undone

\* A refresh is never lost: when the annotation is gone, the last refresh
\* read the state after the last request.
RefreshNotLost == ~annot => lastCmpTs = annotTs

\* A commit is synced later by auto-sync.
CatchesUp == <>[](deployed = head)

\* The safety form of CatchesUp: the app is OutOfSync at HEAD, the last sync
\* succeeded, there is no operation, and the compare says that the revisions
\* have no changes. Each later refresh gives the same answer, so auto-sync
\* never starts. (This state is the cycle of the CatchesUp counterexample.)
NoStuckOutOfSync ==
    ~(AutoSync /\ appOp = 0 /\ phase = "Succeeded" /\ cmpRev = head
      /\ deployed # head /\ ~MayChange)

\* The refreshes stop when nothing changes.
Quiesces == <>[](rpc = "idle" /\ ~NeedRefresh)

=============================================================================
