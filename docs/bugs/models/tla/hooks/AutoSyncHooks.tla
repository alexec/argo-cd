--------------------------- MODULE AutoSyncHooks ---------------------------
(***************************************************************************)
(* A model of auto-sync (autoSync in controller/appcontroller.go) and of   *)
(* the sync status, for an application that has hook resources. Code of    *)
(* argoproj/argo-cd master at commit 9ed20acb8.                            *)
(*                                                                         *)
(* The environment does three things when no operation runs:               *)
(*  - Commit(kind): a new Git revision. The commit changes the manifests   *)
(*    of the application ("app"), only a hook of the application ("hook"), *)
(*    or only files outside the application ("other").                     *)
(*  - Drift: a person changes a live resource (kubectl scale).             *)
(*  - The controller compares the application and calls autoSync.          *)
(*                                                                         *)
(* The sync status (controller/state.go:1066) ignores hooks: a hook does   *)
(* not make the application OutOfSync. So a commit that changes only a     *)
(* hook leaves the status Synced.                                          *)
(*                                                                         *)
(* autoSync (controller/appcontroller.go:3015-3140):                       *)
(*  - 3043: it only runs when the status is OutOfSync.                     *)
(*  - 3089: alreadyAttemptedSync. When the revision may have changes        *)
(*    (shouldCompareRevisions), it compares the revision with the one of   *)
(*    the last sync. Else it compares the sources only, so it is "already  *)
(*    attempted". The controller sets shouldCompareRevisions from          *)
(*    evaluateRevisionChanges (controller/state.go:455-560). With the      *)
(*    annotation argocd.argoproj.io/manifest-generate-paths, it asks the   *)
(*    repo server if a file in the paths changed. Without the annotation,  *)
(*    every new revision "may have changes" (state.go:559).                *)
(*  - 3098: already attempted and no self-heal: skip.                      *)
(*  - 3108-3125: already attempted and self-heal: an operation with        *)
(*    op.Sync.Resources = the OutOfSync resources.                         *)
(* A sync with resources skips the hooks (controller/sync.go:385,          *)
(* skipHooks = len(syncOp.Resources) > 0).                                 *)
(*                                                                         *)
(* Constants:                                                              *)
(*  Annotated        the application has manifest-generate-paths.         *)
(*  SelfHeal         automated.selfHeal is on.                            *)
(*  FixHookTrigger   fix 1: a Synced application with a changed hook      *)
(*                   starts a sync.                                       *)
(*  FixDigest        fix 2: shouldCompareRevisions is true only if the    *)
(*                   rendered manifests (hooks included) of the new       *)
(*                   revision differ from the ones of the last sync.      *)
(*  FixSelfHealHooks fix 3: a self-heal sync runs the hooks.              *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Annotated, SelfHeal, FixHookTrigger, FixDigest, FixSelfHealHooks, MaxCommits

VARIABLES
    rev,         \* the revision at the head of the branch
    syncedRev,   \* revision of the last sync (SyncResult.Revision)
    appChange,   \* a commit since the last sync changed the manifests of the app
    hookChange,  \* a commit since the last run of the hooks changed a hook
    drift,       \* a live resource differs from the target
    op,          \* "idle", "auto" or "selfheal"
    hooksRun,    \* the running operation runs the hooks
    outside      \* the running "auto" operation started with no change in the app

vars == <<rev, syncedRev, appChange, hookChange, drift, op, hooksRun, outside>>

Init == /\ rev = 0
        /\ syncedRev = 0
        /\ appChange = FALSE
        /\ hookChange = FALSE
        /\ drift = FALSE
        /\ op = "idle"
        /\ hooksRun = TRUE
        /\ outside = FALSE

\* controller/state.go:1066: hooks are not in the sync status.
Status == IF appChange \/ drift THEN "OutOfSync" ELSE "Synced"

\* shouldCompareRevisions (controller/state.go:455-560).
RevisionMayHaveChanges ==
    IF Annotated \/ FixDigest THEN appChange \/ hookChange
    ELSE rev # syncedRev

\* controller/appcontroller.go:3089 and 3169-3190.
AlreadyAttempted == ~(RevisionMayHaveChanges /\ rev # syncedRev)

Commit(kind) ==
    /\ op = "idle"
    /\ rev < MaxCommits
    /\ rev' = rev + 1
    /\ appChange' = (appChange \/ kind = "app")
    /\ hookChange' = (hookChange \/ kind = "hook")
    /\ UNCHANGED <<syncedRev, drift, op, hooksRun, outside>>

Drift == /\ op = "idle"
         /\ ~drift
         /\ drift' = TRUE
         /\ UNCHANGED <<rev, syncedRev, appChange, hookChange, op, hooksRun, outside>>

\* appcontroller.go:3043 and 3089: a full sync, with hooks.
StartAuto == /\ op = "idle"
             /\ Status = "OutOfSync"
             /\ ~AlreadyAttempted
             /\ op' = "auto"
             /\ hooksRun' = TRUE
             /\ outside' = ~(appChange \/ hookChange)
             /\ UNCHANGED <<rev, syncedRev, appChange, hookChange, drift>>

\* appcontroller.go:3108-3125 and controller/sync.go:385.
StartSelfHeal == /\ op = "idle"
                 /\ SelfHeal
                 /\ Status = "OutOfSync"
                 /\ AlreadyAttempted
                 /\ op' = "selfheal"
                 /\ hooksRun' = FixSelfHealHooks
                 /\ outside' = FALSE
                 /\ UNCHANGED <<rev, syncedRev, appChange, hookChange, drift>>

\* Fix 1: the status is Synced, a hook changed.
StartHookSync == /\ FixHookTrigger
                 /\ op = "idle"
                 /\ Status = "Synced"
                 /\ hookChange
                 /\ op' = "auto"
                 /\ hooksRun' = TRUE
                 /\ outside' = FALSE
                 /\ UNCHANGED <<rev, syncedRev, appChange, hookChange, drift>>

\* The operation ends. It applies the target at revision rev.
Finish == /\ op # "idle"
          /\ syncedRev' = rev
          /\ appChange' = FALSE
          /\ drift' = FALSE
          /\ hookChange' = IF hooksRun THEN FALSE ELSE hookChange
          /\ op' = "idle"
          /\ hooksRun' = TRUE
          /\ outside' = FALSE
          /\ UNCHANGED rev

Next == \/ \E k \in {"app", "hook", "other"} : Commit(k)
        \/ Drift \/ StartAuto \/ StartSelfHeal \/ StartHookSync \/ Finish

Spec == Init /\ [][Next]_vars
        /\ WF_vars(StartAuto) /\ WF_vars(StartSelfHeal)
        /\ WF_vars(StartHookSync) /\ WF_vars(Finish)

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

\* A sync runs the hooks, manual or automatic. (Issue 9830.)
HooksRunOnEverySync == op # "idle" => hooksRun

\* A change of a hook runs the hook. (Issue 9830.)
HookChangeRuns == [](hookChange => <>(~hookChange))

\* Auto-sync does not start when no commit changed the application.
\* (Issue 10679.)
NoActOutsidePath == ~outside

=============================================================================
