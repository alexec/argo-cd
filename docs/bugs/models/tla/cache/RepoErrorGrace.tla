---------------------------- MODULE RepoErrorGrace ----------------------------
\* Model of the grace period for repo errors in CompareAppState.
\* Code, commit 9ed20acb8: controller/state.go:750-767 (repoErrorCache),
\* controller/appcontroller.go:2338 (ErrCompareStateRepo is ignored).
\*
\* Two apps have the same name in two namespaces. Each app fails or succeeds in
\* a request to the repo server. The first error is ignored, and so are the next
\* ones inside the grace period. After the grace period, the status is Unknown.
\* Success removes the entry.
\*
\* Qualified = FALSE: the key of the entry is app.Name (master).
\* Qualified = TRUE: the key is namespace/name (the proposed fix).
EXTENDS Naturals

CONSTANTS Qualified

Apps == {"A", "B"}
VARIABLES
  entry,   \* [key -> "none" | "fresh" | "old"]: repoErrorCache
  own,     \* [app -> same]: the ghost state of what each app has alone
  status,  \* [app -> "Synced" | "Unknown"]
  bad      \* ghost: an app became Unknown before its own errors lasted longer than the grace period

vars == <<entry, own, status, bad>>
Key(a) == IF Qualified THEN a ELSE "name"
Keys == IF Qualified THEN Apps ELSE {"name"}

Init == /\ entry = [k \in Keys |-> "none"]
        /\ own = [a \in Apps |-> "none"]
        /\ status = [a \in Apps |-> "Synced"]
        /\ bad = FALSE

Fail(a) ==
  /\ own' = [own EXCEPT ![a] = IF own[a] = "none" THEN "fresh" ELSE own[a]]
  /\ IF entry[Key(a)] = "old"
       THEN /\ status' = [status EXCEPT ![a] = "Unknown"]
            /\ bad' = (bad \/ own[a] # "old")
            /\ UNCHANGED entry
       ELSE /\ entry' = [entry EXCEPT ![Key(a)] = "fresh"]
            /\ UNCHANGED <<status, bad>>

Succeed(a) ==
  /\ entry' = [entry EXCEPT ![Key(a)] = "none"]
  /\ own' = [own EXCEPT ![a] = "none"]
  /\ status' = [status EXCEPT ![a] = "Synced"]
  /\ UNCHANGED bad

\* The grace period passes for all entries.
Age ==
  /\ entry' = [k \in Keys |-> IF entry[k] = "fresh" THEN "old" ELSE entry[k]]
  /\ own' = [a \in Apps |-> IF own[a] = "fresh" THEN "old" ELSE own[a]]
  /\ UNCHANGED <<status, bad>>

Next == \E a \in Apps : Fail(a) \/ Succeed(a)
        \/ Age
Spec == Init /\ [][Next]_vars

\* An app becomes Unknown only after its own errors lasted longer than the grace
\* period (its ghost state was "old" before the step).
UnknownNeedsOwnLongFailure == ~bad
=============================================================================
