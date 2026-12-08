------------------------------ MODULE ManifestTemp ------------------------------
(***************************************************************************)
(* Operations that make a temporary manifest file in /dev/shm in the       *)
(* application controller (gitops-engine). /dev/shm is memory with a small *)
(* size. Code at commit 7cf2459ed.                                         *)
(*                                                                         *)
(*   1. createManifestFile (gitops-engine/pkg/utils/kube/resource_ops.go:  *)
(*      178) makes the file (line 183).                                    *)
(*   2. It writes the manifest (line 187). With a full /dev/shm the write  *)
(*      fails, and the function returns an error. The file stays. Two      *)
(*      other error returns (lines 190 and 194) do the same.               *)
(*   3. On success, the caller deletes the file after the apply (line      *)
(*      229, defer io.DeleteFile).                                         *)
(*                                                                         *)
(* Capacity is the number of manifests that /dev/shm can hold. A failed    *)
(* write leaves an empty file in this model. The partial data of a real    *)
(* failed write takes more room. FixDelete deletes the file when a step    *)
(* after the creation fails.                                               *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets

CONSTANTS Ops, Capacity, FixDelete

VARIABLES
    pc,     \* new, created, written, done
    files,  \* the operations whose file is in /dev/shm
    used    \* the operations whose manifest takes room

vars == <<pc, files, used>>

Init == /\ pc = [o \in Ops |-> "new"]
        /\ files = {}
        /\ used = {}

Create(o) ==
    /\ pc[o] = "new"
    /\ files' = files \cup {o}
    /\ pc' = [pc EXCEPT ![o] = "created"]
    /\ UNCHANGED used

Write(o) ==
    /\ pc[o] = "created"
    /\ IF Cardinality(used) < Capacity
          THEN /\ used' = used \cup {o}
               /\ pc' = [pc EXCEPT ![o] = "written"]
               /\ UNCHANGED files
          ELSE /\ pc' = [pc EXCEPT ![o] = "done"]
               /\ files' = IF FixDelete THEN files \ {o} ELSE files
               /\ UNCHANGED used

\* The apply ends. The caller deletes the file.
Finish(o) ==
    /\ pc[o] = "written"
    /\ files' = files \ {o}
    /\ used' = used \ {o}
    /\ pc' = [pc EXCEPT ![o] = "done"]

Done == \A o \in Ops : pc[o] = "done"

Next == \/ \E o \in Ops : Create(o) \/ Write(o) \/ Finish(o)
        \/ (Done /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Property: when all operations are done, no manifest file is left.
NoLeak == Done => files = {}
=============================================================================
