---------------------------- MODULE RollingSync ----------------------------
(***************************************************************************)
(* A model of ApplicationSet progressive sync (RollingSync) for one        *)
(* Application in one step with maxUpdate 100%.                            *)
(*                                                                         *)
(* Code: applicationset/controllers/applicationset_controller.go           *)
(*       (Reconcile) and applicationset/progressivesync/progressive_sync.go *)
(* at commit 59b359e41.                                                    *)
(*                                                                         *)
(* Processes:                                                              *)
(*  - The ApplicationSet controller. One reconcile is two steps:           *)
(*    RecA = PerformProgressiveSyncs (status update, reconcile check,      *)
(*           Waiting -> Pending), from one read of the Application.        *)
(*    RecB = SyncDesiredApplications + createOrUpdateInCluster: write the  *)
(*           generated spec, and an operation if the status is Pending.    *)
(*    The application controller can run between RecA and RecB.           *)
(*  - The application controller: start and finish an operation, and      *)
(*    refresh (compare) the Application.                                   *)
(*  - The environment: Git HEAD moves; the generated spec changes          *)
(*    (a generator parameter, with the same Git revision).                 *)
(*                                                                         *)
(* Round 2 adds: sync windows (a deny window, manual sync, time that passes), *)
(* the first reconcile of a new operation in the application controller     *)
(* (controller/appcontroller.go:1668-1682 and controller/sync.go:123, :728), *)
(* auto-sync, and a refresh in two steps (read, then write).                *)
(*                                                                         *)
(* Time: each time stamp is a new, larger integer. So this model does not  *)
(* have the one-second precision problem of metav1.Time (issue #21502).   *)
(* The workload is always Healthy.                                         *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS
    NRev,     \* number of Git revisions that HEAD can point to (1..NRev)
    NSpec,    \* number of generated spec versions (1..NSpec)
    Torn,     \* TRUE: a refresh can write status.sync.revision before status.sync.status
    MaxClock, \* bound on time stamps, to keep the state space finite
    \* --- round 2 ---
    Split,       \* TRUE: a refresh reads, then writes (two steps, merge patch of the changed fields)
    Windows,     \* TRUE: the project has a deny window that can open and close
    StartDeny,   \* TRUE: the deny window is active in the first state
    NToggle,     \* number of times that the deny window changes state (time passes)
    ManualSync,  \* the deny window has manualSync: true
    PrevManual,  \* the operation before the first one was a manual sync
    AutoSync,    \* TRUE: the Application has automated sync (the app controller starts operations)
    Rolling,     \* TRUE: the ApplicationSet controller runs (RollingSync)
    FixOpInit,   \* TRUE: fix of #30914: the window check uses the new operation
    FixRolling,  \* TRUE: fix of #29307: RollingSync does not write an operation in a deny window
    FixRecover   \* TRUE: fix of #29840: Healthy that came from the Synced shortcut goes back to Waiting when the app is OutOfSync


VARIABLES
    head,         \* the revision that targetRevision (HEAD) resolves to
    desired,      \* the spec that the generators make now
    liveSpec,     \* Application.spec
    appOp,        \* Application.operation: 0 = nil, else the pinned revision
    opPhase,      \* Application.status.operationState.phase: "none" | "running" | "done"
    opStarted,    \* Application.status.operationState.startedAt
    opRev,        \* revision of the running or last operation
    opSpec,       \* spec of the running or last operation
    deployed,     \* <<rev, spec>> that is live in the cluster
    syncRev,      \* Application.status.sync.revision
    synced,       \* Application.status.sync.status = Synced
    reconciledAt, \* Application.status.reconciledAt (0 = nil)
    tornPending,  \* Torn only: revision written, verdict not yet written
    asStatus,     \* ApplicationSet.status.applicationStatus[app], or NONE
    pc,           \* "idle" | "mid" (between RecA and RecB)
    snap,         \* the ApplicationSet status that Reconcile read at its start
    ats,          \* appsToSync[app], from RecA
    gen,          \* the spec that this Reconcile generated (controller.go:204), 0 when idle
    clock,
    badWrite,     \* RecB wrote an operation while the stored status was not Pending
    \* --- round 2 ---
    win,          \* TRUE: a deny window is active
    toggles,      \* number of window changes so far
    appOpAuto,    \* Application.operation.initiatedBy.automated (of the request)
    opAuto,       \* automated flag of the operation in status.operationState
    applied,      \* the running operation applied its resources
    badApply,     \* an operation applied while a deny window forbade it
    badReq,       \* RollingSync wrote an operation while a deny window was active
    msgWin,       \* the ApplicationSet status says that it waits for a sync window
    rdone,        \* Split only: a refresh has read, and has not written yet
    rrev, rsyn,   \* Split only: what the refresh read: revision and verdict
    manualDone    \* the user started a manual sync

wv == <<win, toggles, appOpAuto, opAuto, applied, badApply, badReq, msgWin, rdone, rrev, rsyn, manualDone>>

vars == <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
          deployed, syncRev, synced, reconciledAt, tornPending, asStatus, pc,
          snap, ats, gen, clock, badWrite, wv>>

St(s, r, t, m) == [st |-> s, rev |-> r, ltt |-> t, msg |-> m]

\* No entry in status.applicationStatus for the app.
NONE == St("None", 0, 0, "none")

\* Steady state: rev 1 and spec 1 are deployed, synced and recorded Healthy.
Init ==
    /\ head = 1 /\ desired = 1 /\ liveSpec = 1
    /\ appOp = 0 /\ opPhase = "done" /\ opStarted = 1 /\ opRev = 1 /\ opSpec = 1
    /\ deployed = <<1, 1>> /\ syncRev = 1 /\ synced = TRUE /\ reconciledAt = 1
    /\ tornPending = FALSE
    /\ asStatus = St("Healthy", 1, 1, "synced")
    /\ pc = "idle" /\ snap = NONE /\ ats = FALSE /\ gen = 0
    /\ clock = 1 /\ badWrite = FALSE
    /\ win = (Windows /\ StartDeny) /\ toggles = 0
    /\ appOpAuto = TRUE /\ opAuto = ~PrevManual /\ applied = TRUE
    /\ badApply = FALSE /\ badReq = FALSE /\ msgWin = FALSE
    /\ rdone = FALSE /\ rrev = 0 /\ rsyn = FALSE /\ manualDone = FALSE

-----------------------------------------------------------------------------
(* ApplicationSet controller, RecA: PerformProgressiveSyncs                 *)
(* progressive_sync.go:117-168                                              *)

\* GetLatestWaitingTransitionTimeOfAppset, progressive_sync.go:673-693
LatestWaiting(s) ==
    IF s /= NONE /\ s.st = "Waiting" /\ s.msg = "pending" THEN s.ltt ELSE 0

\* UpdateApplicationSetApplicationStatus, progressive_sync.go:440-577
UpdateStatus(s, now) ==
    LET cur == IF s = NONE THEN St("Waiting", syncRev, now, "new") ELSE s  \* :446-459
        revChanged  == cur.rev /= syncRev                                      \* :474
        specChanged == liveSpec /= desired                                     \* :477-495
        \* FixRecover: a status that the Synced shortcut made Healthy ("synced") with
        \* no sync, and the app is OutOfSync and was refreshed after that.
        recover == FixRecover /\ cur.st = "Healthy" /\ cur.msg = "synced"
                   /\ ~synced /\ reconciledAt > cur.ltt
        n1 == IF revChanged \/ specChanged \/ recover                           \* :497-510
              THEN St("Waiting", syncRev, now, "pending") ELSE cur
    IN IF n1.st = "Waiting"
       THEN IF synced THEN St("Healthy", n1.rev, now, "synced")               \* :512-526
            ELSE n1
       ELSE IF cur.st = "Pending"                                              \* :529-555
               /\ (reconciledAt = 0 \/ reconciledAt > n1.ltt)
               /\ opPhase /= "none" /\ opStarted > cur.ltt
            THEN St("Progressing", n1.rev, now, "progressing")
       ELSE IF cur.st = "Progressing" /\ synced                               \* :557-565
            THEN St("Healthy", n1.rev, now, "progressed")
       ELSE n1

RecA ==
    /\ pc = "idle"
    /\ clock + 2 <= MaxClock
    /\ LET now  == clock + 1
           now2 == clock + 2
           prevW == LatestWaiting(asStatus)                                     \* :130
           n2 == UpdateStatus(asStatus, now)                                    \* :132
           lw == IF prevW /= 0 THEN prevW ELSE LatestWaiting(n2)                \* :764-770
           allRec == lw = 0 \/ (reconciledAt /= 0 /\ reconciledAt >= lw)        \* :738-754, :788
           \* Single step, so appsToSync holds the app when allRec (:154, :588-632).
           \* maxUpdate 100% always permits (:837-878).
           n3 == IF allRec /\ n2.st = "Waiting"                                 \* :880-893
                 THEN St("Pending", n2.rev, now2, "pending-sync")
                 ELSE n2
       IN /\ asStatus' = n3
          /\ ats' = allRec                                                      \* :143-147
          /\ snap' = asStatus  \* Reconcile keeps its own copy (controller.go:296)
          /\ clock' = now2
    /\ gen' = desired
    /\ pc' = "mid"
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev,
                   opSpec, deployed, syncRev, synced, reconciledAt, tornPending,
                   badWrite, wv>>

(* RecB: SyncDesiredApplications (progressive_sync.go:1032-1065) with the   *)
(* status that Reconcile read at its start (controller.go:138, :348), then        *)
(* createOrUpdateInCluster (controller.go:750-876), which Gets the live     *)
(* Application again and patches it only if it differs (createOrUpdate.go:145). *)
(* The code has no check of the sync windows (issue #29307). FixRolling adds   *)
(* one: in a deny window it writes no operation and it sets a message.        *)
RecB ==
    /\ pc = "mid"
    /\ LET doSync == ats /\ snap /= NONE /\ snap.st = "Pending"                 \* :1043, :1054
           pinned == IF snap /= NONE THEN snap.rev ELSE 0                       \* :1050
           skip == FixRolling /\ win                                            \* the fix
       IN /\ liveSpec' = gen
          /\ IF doSync /\ appOp /= pinned /\ ~skip
             THEN /\ appOp' = pinned
                  /\ appOpAuto' = TRUE                                          \* :1219 Automated: true
                  /\ badWrite' = (badWrite \/ asStatus.st /= "Pending")
                  /\ badReq' = (badReq \/ win)
                  /\ msgWin' = FALSE
             ELSE /\ UNCHANGED <<appOp, appOpAuto, badWrite, badReq>>
                  /\ msgWin' = IF doSync /\ skip THEN TRUE ELSE msgWin
    /\ pc' = "idle"
    /\ snap' = NONE /\ gen' = 0
    /\ UNCHANGED <<head, desired, opPhase, opStarted, opRev, opSpec, deployed,
                   syncRev, synced, reconciledAt, tornPending, asStatus, ats, clock,
                   win, toggles, opAuto, applied, badApply, rdone, rrev, rsyn, manualDone>>

-----------------------------------------------------------------------------
(* Application controller                                                  *)

\* Sync window check, controller/sync.go:728 (syncWindowPreventsSync).
\* A deny window forbids an automated operation. A manual operation is allowed
\* only if the window has manualSync (types.go:3650 canSyncFrom). SyncOverrun
\* is not modeled (the operation start time is nil or is not before the window).
Blocked(manual) == win /\ ~(manual /\ ManualSync)

\* The first reconcile of a new operation: appcontroller.go:1668-1682 makes
\* the new state, then calls SyncAppState (sync.go:123) with the OLD app.
\* syncWindowPreventsSync reads the initiator from app.Status.OperationState
\* (sync.go:629), the previous operation. With no previous operation, it takes
\* manual = FALSE. FixOpInit uses the initiator of the new operation.
StartOp ==
    /\ appOp /= 0 /\ opPhase /= "running"
    /\ clock < MaxClock
    /\ LET manualSeen == IF FixOpInit THEN ~appOpAuto ELSE ~opAuto
           blockedNow == Blocked(manualSeen)
           reallyBlocked == Blocked(~appOpAuto)   \* what the window rule says
       IN /\ applied' = ~blockedNow
          /\ badApply' = (badApply \/ (~blockedNow /\ reallyBlocked))
    /\ opPhase' = "running" /\ opStarted' = clock + 1 /\ clock' = clock + 1
    /\ opAuto' = appOpAuto
    /\ opRev' = appOp /\ opSpec' = liveSpec
    /\ UNCHANGED <<head, desired, liveSpec, appOp, deployed, syncRev, synced,
                   reconciledAt, tornPending, asStatus, pc, snap, ats, gen, badWrite,
                   win, toggles, appOpAuto, badReq, msgWin, rdone, rrev, rsyn, manualDone>>

\* Each later poll of the same operation: the app is fresh, so the initiator
\* is the one of the operation (sync.go:629). A parked operation applies when
\* the window allows it.
ApplyOp ==
    /\ opPhase = "running" /\ ~applied /\ ~Blocked(~opAuto)
    /\ applied' = TRUE
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus, pc,
                   snap, ats, gen, clock, badWrite, win, toggles, appOpAuto, opAuto,
                   badApply, badReq, msgWin, rdone, rrev, rsyn, manualDone>>

\* The sync succeeds; the controller clears Application.operation.
FinishOp ==
    /\ opPhase = "running" /\ applied
    /\ deployed' = <<opRev, opSpec>> /\ opPhase' = "done" /\ appOp' = 0
    /\ UNCHANGED <<head, desired, liveSpec, opStarted, opRev, opSpec, syncRev,
                   synced, reconciledAt, tornPending, asStatus, pc, snap, ats,
                   gen, clock, badWrite, wv>>

\* CompareAppState writes revision and verdict together (atomic, Split = FALSE).
\* Split = TRUE: RefreshRead reads and compares; RefreshWrite writes later,
\* with a merge patch of the fields that differ from the copy that it read
\* (persistAppStatus, appcontroller.go:2933: createMergePatch).
Refresh ==
    /\ ~Split /\ ~tornPending
    /\ clock < MaxClock
    /\ \/ syncRev /= head \/ synced /= (deployed = <<head, liveSpec>>)
       \/ reconciledAt < clock   \* a refresh that only updates reconciledAt
    /\ IF Torn /\ syncRev /= head
       THEN /\ syncRev' = head /\ tornPending' = TRUE
            /\ UNCHANGED <<synced, reconciledAt, clock>>
       ELSE /\ syncRev' = head /\ synced' = (deployed = <<head, liveSpec>>)
            /\ reconciledAt' = clock + 1 /\ clock' = clock + 1
            /\ UNCHANGED tornPending
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev,
                   opSpec, deployed, asStatus, pc, snap, ats, gen, badWrite, wv>>

RefreshVerdict ==
    /\ tornPending
    /\ clock < MaxClock
    /\ synced' = (deployed = <<syncRev, liveSpec>>)
    /\ reconciledAt' = clock + 1 /\ clock' = clock + 1
    /\ tornPending' = FALSE
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev,
                   opSpec, deployed, syncRev, asStatus, pc, snap, ats, gen, badWrite, wv>>

RefreshRead ==
    /\ Split /\ ~rdone /\ clock < MaxClock
    /\ rdone' = TRUE /\ rrev' = head /\ rsyn' = (deployed = <<head, liveSpec>>)
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev,
                   opSpec, deployed, syncRev, synced, reconciledAt, tornPending,
                   asStatus, pc, snap, ats, gen, clock, badWrite,
                   win, toggles, appOpAuto, opAuto, applied, badApply, badReq, msgWin, manualDone>>

\* The base of the patch is the informer copy at the start. The same worker is
\* the only writer of status.sync, so the base is the live value (write-back).
RefreshWrite ==
    /\ Split /\ rdone /\ clock < MaxClock
    /\ syncRev' = rrev /\ synced' = rsyn
    /\ reconciledAt' = clock + 1 /\ clock' = clock + 1
    /\ rdone' = FALSE
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev,
                   opSpec, deployed, tornPending, asStatus, pc, snap, ats, gen, badWrite,
                   win, toggles, appOpAuto, opAuto, applied, badApply, badReq, msgWin,
                   rrev, rsyn, manualDone>>

\* Auto-sync: processAppRefreshQueueItem, appcontroller.go:2358-2360, checks the
\* window with CanSync(false, nil) at this time, then autoSync (:3015) sets
\* the operation if the app is OutOfSync and has no operation.
AutoSyncReq ==
    /\ AutoSync /\ ~win /\ ~synced /\ syncRev = head /\ appOp = 0 /\ opPhase /= "running"
    /\ ~(deployed = <<head, liveSpec>>)
    /\ appOp' = head /\ appOpAuto' = TRUE
    /\ UNCHANGED <<head, desired, liveSpec, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus, pc,
                   snap, ats, gen, clock, badWrite, win, toggles, opAuto, applied,
                   badApply, badReq, msgWin, rdone, rrev, rsyn, manualDone>>

-----------------------------------------------------------------------------
(* Environment                                                             *)

HeadMoves ==
    /\ head < NRev /\ head' = head + 1
    /\ UNCHANGED <<desired, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus,
                   pc, snap, ats, gen, clock, badWrite, wv>>

SpecChanges ==
    /\ desired < NSpec /\ desired' = desired + 1
    /\ UNCHANGED <<head, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus,
                   pc, snap, ats, gen, clock, badWrite, wv>>

\* Time passes: the deny window starts or ends.
WindowToggles ==
    /\ Windows /\ toggles < NToggle
    /\ win' = ~win /\ toggles' = toggles + 1
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus,
                   pc, snap, ats, gen, clock, badWrite, appOpAuto, opAuto, applied,
                   badApply, badReq, msgWin, rdone, rrev, rsyn, manualDone>>

\* A user starts a manual sync (the UI or the CLI): SetAppOperation, argo.go:1049.
\* It needs no operation in progress.
ManualReq ==
    /\ Windows /\ appOp = 0 /\ opPhase /= "running" /\ deployed /= <<head, liveSpec>>
    /\ ~manualDone
    /\ appOp' = head /\ appOpAuto' = FALSE
    /\ manualDone' = TRUE
    /\ UNCHANGED <<head, desired, liveSpec, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus, pc,
                   snap, ats, gen, clock, badWrite, win, toggles, opAuto, applied,
                   badApply, badReq, msgWin, rdone, rrev, rsyn, manualDone>>

Next == \/ Rolling /\ (RecA \/ RecB)
        \/ StartOp \/ ApplyOp \/ FinishOp \/ Refresh \/ RefreshVerdict
        \/ RefreshRead \/ RefreshWrite \/ AutoSyncReq
        \/ HeadMoves \/ SpecChanges \/ WindowToggles

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Properties                                                              *)

\* A state that no transition of the code can leave (see the bug files):
\* the ApplicationSet records Healthy for the current revision, the live
\* spec is the generated spec, the Application controller has compared it
\* and reports OutOfSync, and no operation is requested or running.
StuckHealthy ==
    /\ pc = "idle" /\ ~tornPending
    /\ asStatus /= NONE /\ asStatus.st = "Healthy"
    /\ liveSpec = desired /\ syncRev = head /\ asStatus.rev = head
    /\ ~synced /\ deployed /= <<head, liveSpec>>
    /\ appOp = 0 /\ opPhase /= "running"
    \* With FixRecover, a Healthy that the shortcut made has a way out, after a refresh.
    /\ ~(FixRecover /\ asStatus.msg = "synced" /\ reconciledAt > asStatus.ltt)

NoStuckHealthy == ~StuckHealthy

\* SyncDesiredApplications requests a sync only for an Application whose
\* status is Pending (comment at progressive_sync.go:1044).
NoSyncUnlessPending == ~badWrite

\* No operation applies resources while a deny window forbids it (#30914).
NoOpInDeny == ~badApply

\* RollingSync writes no operation in a deny window (#29307).
NoRequestInDeny == ~badReq

\* An operation that waits for a window is not silent: the ApplicationSet
\* status says so. A parked operation (running, not applied) in a deny window
\* with no message is the case of #29307: the status stays Pending, with no
\* sign of the window, and the slot of maxUpdate is held.
NoSilentWait ==
    ~(pc = "idle" /\ win /\ ~msgWin
      /\ asStatus.st \in {"Pending", "Progressing"}
      /\ opPhase = "running" /\ ~applied)

=============================================================================
