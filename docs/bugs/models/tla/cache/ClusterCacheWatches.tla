------------------------- MODULE ClusterCacheWatches -------------------------
\* Model of the watch lifecycle of ONE group-kind in the namespaces that the cluster
\* secret lists (`namespaces`): the full sync, startMissingWatches, stopWatching,
\* Invalidate, RBAC (respectRBAC) and changes of the environment: a permission
\* that changes, a token that expires (401), a gateway that answers 404, a CRD that
\* goes away and comes back, an object that changes.
\* Code: gitops-engine/pkg/cache/cluster.go and watch_engine.go, commit 9ed20acb8.
\*
\*   sync (all kinds, all namespaces)   watch_engine.go:70-190; processApi cluster.go:905
\*   list error with RBAC               watch_engine.go:157-176; isRestrictedResource cluster.go:925
\*   stopWatching(gk, ns)               watch_engine.go:273-291, called by watchEvents (:360-368)
\*   startMissingWatches                watch_engine.go:193-250, called after a CRD or APIService event
\*   Invalidate                         cluster.go:693
\*
\* One context (apisMeta[gk].watchCancel) is shared by the watches of all
\* namespaces of the group-kind. stopWatching cancels all of them, and purges only
\* the namespace that it gets.
\*
\* Fix flags (each is a proposed fix, see docs/bugs/causes/):
\*   FixShared: stopWatching purges all namespaces of the group-kind (#29731).
\*   FixStop:   a "not found" answer to a watch stops the watch only when discovery no
\*              longer lists the kind (9339-watch-not-found-removes-kind-for-good.md).
\*   Fix401:    401 is not a "restricted resource": sync fails and retries
\*              (31587-unauthorized-list-drops-kind-until-resync.md).
EXTENDS Naturals, FiniteSets

CONSTANTS
  Nss,                 \* the namespaces of the cluster secret, for example {1, 2}
  Respect,             \* "disabled" | "normal" | "strict" (respectRBAC)
  MaxOps,              \* number of environment changes
  AllowGw404, AllowExpire, AllowPerm, AllowServed, AllowWrite, AllowResync, AllowInvalidate,
  FixShared, FixStop, Fix401

VARIABLES
  served,    \* discovery lists the kind (the CRD exists)
  gw404,     \* a gateway answers 404 to watch requests
  expired,   \* the token is expired: every request answers 401
  perm,      \* [Nss -> BOOLEAN]: the controller may list the kind in the namespace
  apiHas,    \* [Nss -> BOOLEAN]: an object of the kind exists in the namespace
  cacheHas,  \* [Nss -> BOOLEAN]: the cache holds the object
  watching,  \* [Nss -> BOOLEAN]: a watch goroutine runs for the namespace
  inMeta,    \* apisMeta has the group-kind
  evt,       \* a CRD event came and startMissingWatches did not run yet
  synced,    \* syncStatus is synced
  syncErr,   \* the last sync returned an error
  ops

vars == <<evt, served, gw404, expired, perm, apiHas, cacheHas, watching, inMeta, synced, syncErr, ops>>

Order == CHOOSE f \in [1..Cardinality(Nss) -> Nss] : \A i, j \in 1..Cardinality(Nss) : i # j => f[i] # f[j]

\* The error of the list in namespace n: "401", "403" or "ok".
ListResult(n) == IF expired THEN "401" ELSE IF ~perm[n] THEN "403" ELSE "ok"

\* The list errors that respectRBAC treats as "restricted".
Restricted(r) ==
  /\ Respect # "disabled"
  /\ \/ r = "403"
     \/ r = "401" /\ ~Fix401

\* The index of the first namespace (in the order of the list) whose list fails, or 0.
FirstBad ==
  LET bad == {i \in 1..Cardinality(Nss) : ListResult(Order[i]) # "ok"}
  IN IF bad = {} THEN 0 ELSE CHOOSE i \in bad : \A j \in bad : i <= j

\* checkPermission (strict mode, cluster.go:930): the access review fails with a 401, so it is an
\* error; if the controller may list the kind in some namespace, the kind stays and the sync fails
\* with the list error; if it may not, the kind is dropped.
StrictKeepsKind == expired \/ (\E n \in Nss : perm[n])

\* The namespaces before the first failing one are listed and watched.
Prefix(f) == {Order[i] : i \in 1..(IF f = 0 THEN Cardinality(Nss) ELSE f - 1)}

\* What a pass over all namespaces gives (sync, or startMissingWatches).
\* kind: "ok" (all listed), "dropped" (kind removed, no error), "error" (error returned),
\* "gone" (discovery does not list the kind).
Outcome ==
  LET f == FirstBad
      r == IF f = 0 THEN "ok" ELSE ListResult(Order[f])
  IN IF ~served THEN [kind |-> "gone", done |-> {}]
     ELSE IF f = 0 THEN [kind |-> "ok", done |-> Nss]
     ELSE IF ~Restricted(r) THEN [kind |-> "error", done |-> Prefix(f)]
     ELSE IF Respect = "strict" /\ StrictKeepsKind THEN [kind |-> "error", done |-> Prefix(f)]
     ELSE [kind |-> "dropped", done |-> Prefix(f)]

Init ==
  /\ served = TRUE /\ gw404 = FALSE /\ expired = FALSE
  /\ perm = [n \in Nss |-> TRUE]
  /\ apiHas = [n \in Nss |-> TRUE]
  /\ evt = FALSE
  /\ cacheHas = [n \in Nss |-> FALSE]
  /\ watching = [n \in Nss |-> FALSE]
  /\ inMeta = FALSE /\ synced = FALSE /\ syncErr = FALSE
  /\ ops = 0

\* ---- the code ----

\* EnsureSynced -> sync: cancels all watches, empties the cache, lists each kind and namespace.
Sync ==
  /\ ~synced
  /\ LET o == Outcome IN
       /\ cacheHas' = [n \in Nss |-> n \in o.done /\ apiHas[n]]
       /\ watching' = [n \in Nss |-> n \in o.done]
       /\ inMeta' = (o.kind \in {"ok", "error"})   \* apisMeta[gk] is set before the list; "dropped" deletes it
       /\ syncErr' = (o.kind = "error")
  /\ synced' = TRUE
  /\ UNCHANGED <<evt, served, gw404, expired, perm, apiHas, ops>>

\* The sync error is kept for ClusterRetryTimeout; then EnsureSynced syncs again.
RetrySync ==
  /\ synced /\ syncErr
  /\ synced' = FALSE
  /\ UNCHANGED <<evt, served, gw404, expired, perm, apiHas, cacheHas, watching, inMeta, syncErr, ops>>

\* The watch of namespace n gets "not found" (the kind is gone, or a gateway answers 404).
\* stopWatching: cancel the shared context, remove the group-kind, purge namespace n.
WatchNotFound ==
  /\ \E n \in Nss :
       /\ watching[n]
       /\ IF FixStop THEN ~served ELSE (~served \/ gw404)
       /\ watching' = [m \in Nss |-> FALSE]
       /\ cacheHas' = IF FixShared THEN [m \in Nss |-> FALSE] ELSE [cacheHas EXCEPT ![n] = FALSE]
  /\ inMeta' = FALSE
  /\ UNCHANGED <<evt, served, gw404, expired, perm, apiHas, synced, syncErr, ops>>

\* startMissingWatches, after a CRD or APIService event: it starts the watches of the kinds that
\* apisMeta does not have. A failing list is only logged.
StartMissing ==
  /\ evt /\ synced /\ ~inMeta /\ served
  /\ evt' = FALSE
  /\ LET o == Outcome IN
       /\ cacheHas' = [n \in Nss |-> IF n \in o.done THEN apiHas[n] ELSE cacheHas[n]]
       /\ watching' = [n \in Nss |-> n \in o.done \/ watching[n]]
       /\ inMeta' = (o.kind # "dropped")
  /\ UNCHANGED <<served, gw404, expired, perm, apiHas, synced, syncErr, ops>>

\* A watch that runs sees a change of an object.
WatchEvent ==
  /\ \E n \in Nss : watching[n] /\ cacheHas[n] # apiHas[n]
  /\ cacheHas' = [n \in Nss |-> IF watching[n] THEN apiHas[n] ELSE cacheHas[n]]
  /\ UNCHANGED <<evt, served, gw404, expired, perm, apiHas, watching, inMeta, synced, syncErr, ops>>

\* ---- the environment ----

Tick == ops' = ops + 1

\* Invalidate: cancels the watches, apisMeta = nil, syncTime = nil. The cache stays until the next sync.
Invalidate ==
  /\ AllowInvalidate /\ ops < MaxOps
  /\ synced
  /\ synced' = FALSE
  /\ watching' = [n \in Nss |-> FALSE]
  /\ inMeta' = FALSE
  /\ Tick
  /\ UNCHANGED <<evt, served, gw404, expired, perm, apiHas, cacheHas, syncErr>>

\* The full resync of the cluster (24 hours by default).
Resync ==
  /\ AllowResync /\ ops < MaxOps
  /\ synced
  /\ synced' = FALSE
  /\ Tick
  /\ UNCHANGED <<evt, served, gw404, expired, perm, apiHas, cacheHas, watching, inMeta, syncErr>>

Gw404 ==
  /\ AllowGw404 /\ ops < MaxOps
  /\ gw404' = ~gw404
  /\ Tick
  /\ UNCHANGED <<evt, served, expired, perm, apiHas, cacheHas, watching, inMeta, synced, syncErr>>

Expire ==
  /\ AllowExpire /\ ops < MaxOps
  /\ expired' = ~expired
  /\ Tick
  /\ UNCHANGED <<evt, served, gw404, perm, apiHas, cacheHas, watching, inMeta, synced, syncErr>>

Perm ==
  /\ AllowPerm /\ ops < MaxOps
  /\ \E n \in Nss : perm' = [perm EXCEPT ![n] = ~@]
  /\ Tick
  /\ UNCHANGED <<evt, served, gw404, expired, apiHas, cacheHas, watching, inMeta, synced, syncErr>>

\* The CRD goes away or comes back. A CRD that comes back gives an Added event: startMissingWatches
\* runs (the model does it in StartMissing, which is enabled when the CRD is served).
Served ==
  /\ AllowServed /\ ops < MaxOps
  /\ served' = ~served
  /\ evt' = ~served          \* the CRD comes back: an Added event
  /\ Tick
  /\ UNCHANGED <<gw404, expired, perm, apiHas, cacheHas, watching, inMeta, synced, syncErr>>

Write ==
  /\ AllowWrite /\ ops < MaxOps
  /\ \E n \in Nss : apiHas' = [apiHas EXCEPT ![n] = ~@]
  /\ Tick
  /\ UNCHANGED <<evt, served, gw404, expired, perm, cacheHas, watching, inMeta, synced, syncErr>>

Code == Sync \/ RetrySync \/ WatchNotFound \/ StartMissing \/ WatchEvent
Env == Invalidate \/ Resync \/ Gw404 \/ Expire \/ Perm \/ Served \/ Write
Next == Code \/ Env
Spec == Init /\ [][Next]_vars /\ WF_vars(Sync) /\ WF_vars(RetrySync) /\ WF_vars(WatchEvent) /\ WF_vars(StartMissing) /\ WF_vars(WatchNotFound)

TypeOK ==
  /\ perm \in [Nss -> BOOLEAN] /\ apiHas \in [Nss -> BOOLEAN]
  /\ cacheHas \in [Nss -> BOOLEAN] /\ watching \in [Nss -> BOOLEAN]

\* ---- properties ----

\* A namespace that the cache serves as live has a watch behind it (while the cache is synced).
NoOrphanCache == synced => \A n \in Nss : cacheHas[n] => watching[n]

\* A sync that has an error makes every application of the cluster fail (the error of #20828 and #24709).
SyncUsable == ~(synced /\ syncErr)

Healthy == served /\ ~gw404 /\ ~expired /\ \A n \in Nss : perm[n]
Good == synced /\ ~syncErr /\ inMeta /\ \A n \in Nss : watching[n] /\ cacheHas[n] = apiHas[n]

\* When the environment is good for ever, the cache becomes good for ever (without a full resync).
Recovers == <>[]Healthy => <>[]Good
=============================================================================
