--------------------------- MODULE HookLifecycle ---------------------------
(***************************************************************************)
(* A model of one hook resource during one sync operation, in the sync     *)
(* engine (gitops-engine/pkg/sync/sync_context.go). Code of argoproj/      *)
(* argo-cd master at commit 9ed20acb8.                                     *)
(*                                                                         *)
(* The hook is in the PreSync phase. It exists in the cluster from the     *)
(* last sync. The controller calls Sync() again and again while the phase  *)
(* is Running. One step of the model is one call of Sync() that does one   *)
(* of these things (the hook is the only task):                            *)
(*  - Delete: the delete step of runTasks (sync_context.go:1717-1741).     *)
(*    It runs for a pending hook with a live object and the policy         *)
(*    BeforeHookCreation (sync_task.go:138). Then runTasks returns         *)
(*    "pending" and the phase is Running ("waiting for deletion of hook",  *)
(*    sync_context.go:739).                                                *)
(*  - Create: processCreateTasks (sync_context.go:1769-1795) applies the   *)
(*    hook. It can fail (sync_context.go:1780, then 705-723: phase Failed).*)
(*  - Finish: the health of the hook is read (sync_context.go:565) and     *)
(*    the operation succeeds (sync_context.go:733).                        *)
(*                                                                         *)
(* The default policy is BeforeHookCreation when the hook has no           *)
(* annotation (gitops-engine/pkg/sync/hook/delete_policy.go:23). The       *)
(* Argo CD docs say the same (docs/user-guide/sync-waves.md:53).           *)
(*                                                                         *)
(* Constants:                                                              *)
(*  Passive       the kind has no completion state (ConfigMap, PVC).      *)
(*  Annotated     the hook has the annotation BeforeHookCreation.         *)
(*  Blocked       a delete request does not remove the object: another    *)
(*                holder keeps a finalizer (kubernetes.io/pvc-protection  *)
(*                while a Pod uses the PVC).                              *)
(*  CreateCanFail the apply of the hook can fail (API server error,       *)
(*                admission webhook).                                     *)
(*  FixPassive    the proposed fix: a passive hook is applied in place,   *)
(*                the sync never deletes it before the create.            *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Passive, Annotated, Blocked, CreateCanFail, FixPassive

VARIABLES
    live,    \* the hook in the cluster: "present", "terminating", "absent"
    result,  \* its entry in the sync result: "none", "running", "done"
    phase,   \* operation phase: "running", "succeeded", "failed"
    deleted  \* TRUE once the sync sent a delete request for the hook

vars == <<live, result, phase, deleted>>

\* sync_task.go:138 and the fix
DeletesBeforeCreation == ~(FixPassive /\ Passive)

Init == /\ live = "present"
        /\ result = "none"
        /\ phase = "running"
        /\ deleted = FALSE

\* sync_context.go:1717-1741: the delete request. The default policy and the
\* annotation both give BeforeHookCreation.
Delete == /\ phase = "running"
          /\ result = "none"
          /\ live \in {"present", "terminating"}
          /\ DeletesBeforeCreation
          /\ deleted' = TRUE
          /\ live' = IF Blocked THEN "terminating" ELSE "absent"
          /\ UNCHANGED <<result, phase>>

\* sync_context.go:1769-1795: apply the hook. The hook is created, or
\* updated in place when it exists.
CreateOk == /\ phase = "running"
            /\ result = "none"
            /\ (live = "absent" \/ (live = "present" /\ ~DeletesBeforeCreation))
            /\ live' = "present"
            /\ result' = "running"
            /\ UNCHANGED <<phase, deleted>>

\* sync_context.go:1780 and 705-723: the apply fails, the operation fails.
CreateFail == /\ CreateCanFail
              /\ phase = "running"
              /\ result = "none"
              /\ (live = "absent" \/ (live = "present" /\ ~DeletesBeforeCreation))
              /\ phase' = "failed"
              /\ UNCHANGED <<live, result, deleted>>

\* sync_context.go:565-569: the health of the live hook gives its result.
Complete == /\ phase = "running"
            /\ result = "running"
            /\ live = "present"
            /\ result' = "done"
            /\ UNCHANGED <<live, phase, deleted>>

\* sync_context.go:733: the last wave is done.
Finish == /\ phase = "running"
          /\ result = "done"
          /\ phase' = "succeeded"
          /\ UNCHANGED <<live, result, deleted>>

\* The operation has ended: nothing changes.
Ended == /\ phase # "running"
         /\ UNCHANGED vars

\* A blocked delete request repeats at each call of Sync().
Next == Delete \/ CreateOk \/ CreateFail \/ Complete \/ Finish \/ Ended

Spec == Init /\ [][Next]_vars /\ WF_vars(Next)

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

\* A hook that has no annotation is never deleted. (Issue 3837 and 3846.)
NoDeleteWithoutAnnotation == ~(deleted /\ ~Annotated)

\* When the operation ends, the hook exists. BeforeHookCreation deletes the
\* hook only to create it again. (Issue 13429.)
HookKeptAtEnd == phase # "running" => live # "absent"

\* A sync always ends. (Issue 3846.)
SyncEnds == <>(phase # "running")

=============================================================================
