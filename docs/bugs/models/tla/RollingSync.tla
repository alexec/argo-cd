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
(* Time: each time stamp is a new, larger integer. So this model does not  *)
(* have the one-second precision problem of metav1.Time (issue #21502).   *)
(* The workload is always Healthy.                                         *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS
    NRev,     \* number of Git revisions that HEAD can point to (1..NRev)
    NSpec,    \* number of generated spec versions (1..NSpec)
    Torn,     \* TRUE: a refresh can write status.sync.revision before status.sync.status
    MaxClock  \* bound on time stamps, to keep the state space finite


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
    badWrite      \* RecB wrote an operation while the stored status was not Pending

vars == <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
          deployed, syncRev, synced, reconciledAt, tornPending, asStatus, pc,
          snap, ats, gen, clock, badWrite>>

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
        n1 == IF revChanged \/ specChanged                                     \* :497-510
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
                   badWrite>>

(* RecB: SyncDesiredApplications (progressive_sync.go:1032-1065) with the   *)
(* status that Reconcile read at its start (controller.go:138, :348), then        *)
(* createOrUpdateInCluster (controller.go:750-876), which Gets the live     *)
(* Application again and patches it only if it differs (createOrUpdate.go:145). *)
RecB ==
    /\ pc = "mid"
    /\ LET doSync == ats /\ snap /= NONE /\ snap.st = "Pending"                 \* :1043, :1054
           pinned == IF snap /= NONE THEN snap.rev ELSE 0                       \* :1050
       IN /\ liveSpec' = gen
          /\ IF doSync /\ appOp /= pinned
             THEN /\ appOp' = pinned
                  /\ badWrite' = (badWrite \/ asStatus.st /= "Pending")
             ELSE UNCHANGED <<appOp, badWrite>>
    /\ pc' = "idle"
    /\ snap' = NONE /\ gen' = 0
    /\ UNCHANGED <<head, desired, opPhase, opStarted, opRev, opSpec, deployed,
                   syncRev, synced, reconciledAt, tornPending, asStatus, ats, clock>>

-----------------------------------------------------------------------------
(* Application controller                                                  *)

StartOp ==
    /\ appOp /= 0 /\ opPhase /= "running"
    /\ clock < MaxClock
    /\ opPhase' = "running" /\ opStarted' = clock + 1 /\ clock' = clock + 1
    /\ opRev' = appOp /\ opSpec' = liveSpec
    /\ UNCHANGED <<head, desired, liveSpec, appOp, deployed, syncRev, synced,
                   reconciledAt, tornPending, asStatus, pc, snap, ats, gen, badWrite>>

\* The sync succeeds; the controller clears Application.operation.
FinishOp ==
    /\ opPhase = "running"
    /\ deployed' = <<opRev, opSpec>> /\ opPhase' = "done" /\ appOp' = 0
    /\ UNCHANGED <<head, desired, liveSpec, opStarted, opRev, opSpec, syncRev,
                   synced, reconciledAt, tornPending, asStatus, pc, snap, ats,
                   gen, clock, badWrite>>

\* CompareAppState writes revision and verdict together.
Refresh ==
    /\ ~tornPending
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
                   opSpec, deployed, asStatus, pc, snap, ats, gen, badWrite>>

RefreshVerdict ==
    /\ tornPending
    /\ clock < MaxClock
    /\ synced' = (deployed = <<syncRev, liveSpec>>)
    /\ reconciledAt' = clock + 1 /\ clock' = clock + 1
    /\ tornPending' = FALSE
    /\ UNCHANGED <<head, desired, liveSpec, appOp, opPhase, opStarted, opRev,
                   opSpec, deployed, syncRev, asStatus, pc, snap, ats, gen, badWrite>>

-----------------------------------------------------------------------------
(* Environment                                                             *)

HeadMoves ==
    /\ head < NRev /\ head' = head + 1
    /\ UNCHANGED <<desired, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus,
                   pc, snap, ats, gen, clock, badWrite>>

SpecChanges ==
    /\ desired < NSpec /\ desired' = desired + 1
    /\ UNCHANGED <<head, liveSpec, appOp, opPhase, opStarted, opRev, opSpec,
                   deployed, syncRev, synced, reconciledAt, tornPending, asStatus,
                   pc, snap, ats, gen, clock, badWrite>>

Next == RecA \/ RecB \/ StartOp \/ FinishOp \/ Refresh \/ RefreshVerdict
        \/ HeadMoves \/ SpecChanges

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

NoStuckHealthy == ~StuckHealthy

\* SyncDesiredApplications requests a sync only for an Application whose
\* status is Pending (comment at progressive_sync.go:1044).
NoSyncUnlessPending == ~badWrite

=============================================================================
