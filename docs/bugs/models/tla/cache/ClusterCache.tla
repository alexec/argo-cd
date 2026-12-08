---------------------------- MODULE ClusterCache ----------------------------
\* Model of the gitops-engine cluster cache for ONE resource key: the list, the
\* watch events, the batch queue, stopWatching, Invalidate and EnsureSynced.
\* Code: gitops-engine/pkg/cache/watch_engine.go and cluster.go, commit 9ed20acb8.
\*
\* The API server holds one object with a version. Each write (or delete) gets
\* the next version and goes to the event log. A watch session reads the log in
\* order. The goroutine of a session holds the events that it read (`held`) and
\* applies them to the cache under the store lock.
\*
\* Fix = FALSE: the code on master. Apply puts the event in the cache without a
\* check (processEventWithResource, watch_engine.go:511-524).
\* Fix = TRUE: an event is dropped when the session of its watch has ended
\* (the proposed fix in docs/bugs/causes/31587-cluster-cache.md).
EXTENDS Naturals, Sequences

CONSTANTS
  MaxV,           \* number of writes on the API server
  MaxOps,         \* number of Invalidate, stopWatching and relist steps
  Batch,          \* TRUE: events wait in a queue (batchEventsProcessing)
  Fix,            \* TRUE: the proposed fix
  AllowInvalidate, AllowStop, AllowRelist

VARIABLES
  api,     \* [ver, live]: the object on the API server
  log,     \* sequence of [ver, live]: the events of the API server
  cache,   \* [ver, live]: the object in the cache (live = FALSE: no entry)
  held,    \* sequence of [ev, s]: events that a goroutine read and did not apply
  pos,     \* index in log of the next event for the current watch
  sess,    \* the current watch session
  alive,   \* a watch is running (apisMeta has the group-kind, ctx is not done)
  stopped, \* stopWatching removed the group-kind
  synced,  \* syncStatus.syncTime is set
  ops

vars == <<api, log, cache, held, pos, sess, alive, stopped, synced, ops>>

Obj == [ver : 0..MaxV, live : BOOLEAN]
Absent == [ver |-> 0, live |-> FALSE]

Init ==
  /\ api = [ver |-> 1, live |-> TRUE]
  /\ log = <<>>
  /\ cache = Absent
  /\ held = <<>>
  /\ pos = 1
  /\ sess = 0
  /\ alive = FALSE
  /\ stopped = FALSE
  /\ synced = FALSE
  /\ ops = 0

\* The API server writes or deletes the object. (kube-apiserver)
Write ==
  /\ api.ver < MaxV
  /\ \E l \in BOOLEAN :
       LET o == [ver |-> api.ver + 1, live |-> l] IN
         /\ api' = o
         /\ log' = Append(log, o)
  /\ UNCHANGED <<cache, held, pos, sess, alive, stopped, synced, ops>>

\* EnsureSynced -> watchEngine.sync (watch_engine.go:70-190). It holds the
\* store lock for the whole sync. It lists, and starts a watch at the list version.
Sync ==
  /\ ~synced
  /\ cache' = IF api.live THEN api ELSE Absent
  /\ sess' = sess + 1
  /\ alive' = TRUE
  /\ stopped' = FALSE
  /\ synced' = TRUE
  /\ pos' = Len(log) + 1
  /\ UNCHANGED <<api, log, held, ops>>

\* The watch goroutine reads an event (watch_engine.go:409-441, recordEvent).
\* Without batch, one goroutine holds one event at a time.
Read ==
  /\ alive
  /\ pos <= Len(log)
  /\ Batch \/ held = <<>>
  /\ held' = Append(held, [ev |-> log[pos], s |-> sess])
  /\ pos' = pos + 1
  /\ UNCHANGED <<api, log, cache, sess, alive, stopped, synced, ops>>

\* The goroutine takes the store lock and applies the event
\* (processEvent, or processEventsBatch at the tick).
Apply ==
  /\ held # <<>>
  /\ LET h == Head(held) IN
       /\ held' = Tail(held)
       /\ IF Fix /\ (h.s # sess \/ ~alive)
            THEN cache' = cache
            ELSE cache' = IF h.ev.live THEN h.ev ELSE Absent
  /\ UNCHANGED <<api, log, pos, sess, alive, stopped, synced, ops>>

\* Invalidate (cluster.go:693-712): it cancels the watches and clears syncTime.
Invalidate ==
  /\ AllowInvalidate /\ ops < MaxOps
  /\ alive
  /\ alive' = FALSE
  /\ synced' = FALSE
  /\ ops' = ops + 1
  /\ UNCHANGED <<api, log, cache, held, pos, sess, stopped>>

\* stopWatching (watch_engine.go:273-291): the Pod API is gone. It cancels the
\* watch and removes the resources of the group-kind from the cache.
Stop ==
  /\ AllowStop /\ ops < MaxOps
  /\ alive
  /\ alive' = FALSE
  /\ stopped' = TRUE
  /\ cache' = Absent
  /\ ops' = ops + 1
  /\ UNCHANGED <<api, log, held, pos, sess, synced>>

\* "Resource version too old" or the watch resync timeout: the goroutine lists
\* again (loadInitialState, watch_engine.go:310-340) and starts a new watch.
\* In Batch mode the old events can still be in the queue.
Relist ==
  /\ AllowRelist /\ ops < MaxOps
  /\ alive
  /\ Batch \/ held = <<>>
  /\ cache' = IF api.live THEN api ELSE Absent
  /\ sess' = sess + 1
  /\ pos' = Len(log) + 1
  /\ ops' = ops + 1
  /\ UNCHANGED <<api, log, held, alive, stopped, synced>>

Next == Write \/ Sync \/ Read \/ Apply \/ Invalidate \/ Stop \/ Relist
Spec == Init /\ [][Next]_vars

TypeOK == /\ api \in Obj /\ cache \in Obj /\ sess \in Nat

\* No resurrection: after stopWatching, no event puts the resource back.
NoResurrection == stopped => ~cache.live

\* Convergence: when the cluster is quiet (no write left, no event left) and
\* the cache is synced and watching, the cache equals the cluster.
Quiet == /\ synced /\ alive /\ held = <<>> /\ pos > Len(log)
Converged == Quiet => (cache.live = api.live /\ (cache.live => cache.ver = api.ver))

\* Order: the cache never goes to a version older than the one it has.
NoRegression == [][(cache'.live /\ cache.live) => cache'.ver >= cache.ver]_vars
=============================================================================
