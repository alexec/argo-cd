-------------------------- MODULE ClusterCacheLocks --------------------------
\* Model of the locks of the cluster cache: the store lock (c.lock, a RWMutex), the
\* lock of the live state cache of the application controller (liveStateCache.lock, a
\* RWMutex), the list semaphore, and the batch event channel. Each thread runs one
\* program. TLC looks for a deadlock: a state where a thread waits and no step is
\* possible. `Done` is the state of a thread that ended.
\* Code: gitops-engine/pkg/cache/cluster.go and watch_engine.go, commit 9ed20acb8;
\*       controller/cache/cache.go (populate handler :649, handleResourceUpdated :908).
\*
\* A Go RWMutex lets a waiting Lock() block new RLock() calls. The model has this
\* ("q" is the set of threads that wait for the write lock).
\*
\* The threads:
\*   S   EnsureSynced: takes the store lock, runs the workers W1 and W2, waits for them, unlocks.
\*   W1, W2  the sync workers: take a permit, list, build the resources (the populate handler
\*       takes the live lock for reading, while the thread holds the permit), release the permit.
\*   G   a watch goroutine that lists again (loadInitialState): permit, list, populate, release the
\*       permit, then the store lock (replaceResourceCache), and the resource-updated handler
\*       (takes the live lock for reading, with the store lock held).
\*   E   a watch goroutine with one event. Without batch it takes the store lock and runs the
\*       handler. With batch it sends the event on the channel.
\*   P   the batch processor: receives, takes the read lock, then the write lock, runs the handler.
\*   I   Invalidate: store lock; with batch it closes the channel and sets the field to nil.
\*   C   a reader (IterateHierarchyV2, FindResources): store read lock.
\*   L   a writer of the live state cache (getCluster, invalidate): live write lock.
\*
\* Options (constants):
\*   Batch              batchEventsProcessing
\*   HandlerReenters    the resource-updated handler calls a method of the cache that takes the store read lock
\*   LiveCallsCache     L calls the cluster cache (EnsureSynced) while it holds the live write lock
\*   Hung               threads whose list never answers (no client timeout; see the result file)
\*   ListTimeout        every list ends (a deadline on the list context): the fix for Hung
\*   FixCtx             the send in recordEvent also waits on the context of the watch (the fix of the nil channel)
\*   FixPassCh          sync passes the channel to processEvents, which does not read the field later
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS Batch, HandlerReenters, LiveCallsCache, Hung, ListTimeout, FixCtx, FixPassCh, Permits

Threads == {"S", "W1", "W2", "G", "E", "P", "I", "C", "L"}

R(l) == [o |-> "acqR", l |-> l]
U(l) == [o |-> "relR", l |-> l]
RW(l) == [o |-> "regW", l |-> l]
AW(l) == [o |-> "acqW", l |-> l]
UW(l) == [o |-> "relW", l |-> l]
Op(x) == [o |-> x, l |-> "-"]

\* populate handler: live read lock
Populate == <<R("live"), U("live")>>
\* resource-updated handler (runs with the store write lock held)
Handler == <<R("live"), U("live")>> \o (IF HandlerReenters THEN <<R("store"), U("store")>> ELSE <<>>)

Prog(t) ==
  CASE t = "S" -> <<RW("store"), AW("store")>> \o (IF Batch THEN <<Op("mkch")>> ELSE <<>>)   \* sync: e.eventMetaCh = make(chan eventMeta)
                  \o <<[o |-> "spawn", ts |-> {"W1", "W2"} \cup (IF Batch THEN {"P"} ELSE {})],
                    [o |-> "join", ts |-> {"W1", "W2"}], UW("store")>>
    [] t \in {"W1", "W2"} -> <<Op("semA"), Op("list")>> \o Populate \o <<Op("semR")>>
    [] t = "G" -> <<Op("semA"), Op("list")>> \o Populate \o <<Op("semR"), RW("store"), AW("store")>> \o Handler \o <<UW("store")>>
    [] t = "E" -> IF Batch THEN <<Op("send")>>
                  ELSE <<RW("store"), AW("store")>> \o Handler \o <<UW("store")>>
    [] t = "P" -> IF ~Batch THEN <<>>
                  ELSE (IF FixPassCh THEN <<>> ELSE <<RW("store"), AW("store"), Op("readch"), UW("store")>>)  \* processEvents: c.lock.Lock(); ch := e.eventMetaCh
                       \o <<Op("recv"), R("store"), U("store"), RW("store"), AW("store")>> \o Handler \o <<UW("store")>>
    [] t = "I" -> <<RW("store"), AW("store")>> \o (IF Batch THEN <<Op("setnil")>> ELSE <<>>) \o <<UW("store")>>
    [] t = "C" -> <<R("store"), U("store")>>
    [] t = "L" -> <<RW("live"), AW("live")>>
                  \o (IF LiveCallsCache THEN <<RW("store"), AW("store"), UW("store")>> ELSE <<>>)
                  \o <<UW("live")>>

VARIABLES pc, started, store, live, sem, ch, pch
vars == <<pc, started, store, live, sem, ch, pch>>

FreeLock == [w |-> "-", r |-> {}, q |-> {}]

Init ==
  /\ pc = [t \in Threads |-> 1]
  /\ started = [t \in Threads |-> t \notin {"W1", "W2", "P"}]
  /\ store = FreeLock /\ live = FreeLock
  /\ sem = Permits
  /\ ch = "open"
  /\ pch = "unset"   \* the channel that processEvents received

Done(t) == pc[t] > Len(Prog(t))
CanR(lk) == lk.w = "-" /\ lk.q = {}
CanW(lk) == lk.w = "-" /\ lk.r = {}

LockOf(l, s, v) == IF l = "store" THEN s ELSE v

\* One step of thread t: it runs the operation at its pc, when this is possible.
Step(t) ==
  /\ started[t] /\ ~Done(t)
  /\ LET op == Prog(t)[pc[t]]
         next == [pc EXCEPT ![t] = @ + 1]
         setLock(l, nl) == IF l = "store" THEN <<nl, live>> ELSE <<store, nl>>
         lk == IF op.l = "store" THEN store ELSE live
     IN \/ /\ op.o = "acqR" /\ CanR(lk)
           /\ store' = IF op.l = "store" THEN [store EXCEPT !.r = @ \cup {t}] ELSE store
           /\ live'  = IF op.l = "live"  THEN [live  EXCEPT !.r = @ \cup {t}] ELSE live
           /\ pc' = next /\ UNCHANGED <<started, sem, ch, pch>>
        \/ /\ op.o = "relR"
           /\ store' = IF op.l = "store" THEN [store EXCEPT !.r = @ \ {t}] ELSE store
           /\ live'  = IF op.l = "live"  THEN [live  EXCEPT !.r = @ \ {t}] ELSE live
           /\ pc' = next /\ UNCHANGED <<started, sem, ch, pch>>
        \/ /\ op.o = "regW"
           /\ store' = IF op.l = "store" THEN [store EXCEPT !.q = @ \cup {t}] ELSE store
           /\ live'  = IF op.l = "live"  THEN [live  EXCEPT !.q = @ \cup {t}] ELSE live
           /\ pc' = next /\ UNCHANGED <<started, sem, ch, pch>>
        \/ /\ op.o = "acqW" /\ t \in lk.q /\ CanW(lk)
           /\ store' = IF op.l = "store" THEN [store EXCEPT !.w = t, !.q = @ \ {t}] ELSE store
           /\ live'  = IF op.l = "live"  THEN [live  EXCEPT !.w = t, !.q = @ \ {t}] ELSE live
           /\ pc' = next /\ UNCHANGED <<started, sem, ch, pch>>
        \/ /\ op.o = "relW"
           /\ store' = IF op.l = "store" THEN [store EXCEPT !.w = "-"] ELSE store
           /\ live'  = IF op.l = "live"  THEN [live  EXCEPT !.w = "-"] ELSE live
           /\ pc' = next /\ UNCHANGED <<started, sem, ch, pch>>
        \/ /\ op.o = "semA" /\ sem > 0
           /\ sem' = sem - 1 /\ pc' = next /\ UNCHANGED <<started, store, live, ch, pch>>
        \/ /\ op.o = "semR"
           /\ sem' = sem + 1 /\ pc' = next /\ UNCHANGED <<started, store, live, ch, pch>>
        \/ /\ op.o = "list" /\ (ListTimeout \/ t \notin Hung)   \* a hung list never answers
           /\ pc' = next /\ UNCHANGED <<started, store, live, sem, ch, pch>>
        \/ /\ op.o = "spawn"
           /\ started' = [u \in Threads |-> started[u] \/ u \in op.ts]
           /\ pch' = IF Batch /\ FixPassCh THEN ch ELSE pch      \* go e.processEvents(e.eventMetaCh)
           /\ pc' = next /\ UNCHANGED <<store, live, sem, ch>>
        \/ /\ op.o = "join" /\ \A u \in op.ts : Done(u)
           /\ pc' = next /\ UNCHANGED <<started, store, live, sem, ch, pch>>
        \/ /\ op.o = "mkch"
           /\ ch' = "open" /\ pc' = next /\ UNCHANGED <<started, store, live, sem, pch>>
        \/ /\ op.o = "readch"
           /\ pch' = ch /\ pc' = next /\ UNCHANGED <<started, store, live, sem, ch>>
        \/ /\ op.o = "setnil"      \* invalidateEventMeta: close(ch), ch = nil
           /\ ch' = "nil" /\ pc' = next /\ UNCHANGED <<started, store, live, sem, pch>>
        \/ \* send on an open channel: P must wait in recv; both steps are one rendezvous
           /\ op.o = "send" /\ ch = "open"
           /\ ~Done("P") /\ Prog("P")[pc["P"]].o = "recv" /\ pch = "open"
           /\ pc' = [pc EXCEPT ![t] = @ + 1, !["P"] = @ + 1]
           /\ UNCHANGED <<started, store, live, sem, ch, pch>>
        \/ \* send on a nil channel: it blocks for ever; with FixCtx the context of the watch (cancelled by Invalidate) ends the wait
           /\ op.o = "send" /\ ch = "nil" /\ FixCtx
           /\ pc' = next /\ UNCHANGED <<started, store, live, sem, ch, pch>>
        \/ \* recv on a closed channel: the processor ends. On a nil channel it blocks for ever.
           /\ op.o = "recv" /\ pch = "open" /\ ch = "nil"
           /\ pc' = [pc EXCEPT ![t] = Len(Prog(t)) + 1] /\ UNCHANGED <<started, store, live, sem, ch, pch>>

\* The processor that waits in recv on an open channel is idle, not stuck: it waits for the next event.
Idle(t) == t = "P" /\ ~Done(t) /\ Prog(t)[pc[t]].o = "recv" /\ pch = "open" /\ ch = "open"

AllDone == /\ \A t \in Threads : Done(t) \/ ~started[t] \/ Idle(t)
           /\ UNCHANGED vars

Next == (\E t \in Threads : Step(t)) \/ AllDone
Spec == Init /\ [][Next]_vars

\* The write lock is exclusive.
LockSafety == /\ (store.w # "-" => store.r = {}) /\ (live.w # "-" => live.r = {}) /\ sem >= 0
=============================================================================
