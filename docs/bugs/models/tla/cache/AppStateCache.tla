--------------------------- MODULE AppStateCache ---------------------------
\* Model of one app-state key (managed resources or resource tree) in Redis, the
\* two-level client of the application controller, and the retry in the API
\* server. Code, commit 9ed20acb8:
\*   util/cache/twolevelclient.go   Set, isFresh, externalCacheWasReset
\*   util/cache/appstate/cache.go   SetAppManagedResources, SetAppResourcesTree
\*   server/application/application.go:1516-1537   getCachedAppState
\*   controller/appcontroller.go    processAppRefreshQueueItem -> setAppManagedResources
\*
\* The key has the same value at each reconcile. Time has 3 steps: age 0 is the
\* first half of the TTL, age 1 is the second half, age 2 is after the expiry.
\*
\* Fix = FALSE: master. Fix = TRUE: a refresh that a user or the server asked
\* for drops the local copy of the key before the controller writes it
\* (the proposed fix in docs/bugs/causes/9622-app-state-cache-key-is-missing.md).
EXTENDS Naturals

CONSTANTS Fix, AllowFlush, AllowLoseKey

VARIABLES
  redis,     \* the key is in Redis
  marker,    \* the marker key of this controller is in Redis
  local,     \* the controller has the key in its in-memory cache
  age,       \* 0 = first half of the TTL, 1 = second half, 2 = expired
  checkDue,  \* the next check of the marker is allowed (30 s since the last)
  phase,     \* state of one request in the server
  lost       \* a loss of data happened

vars == <<redis, marker, local, age, checkDue, phase, lost>>

Init ==
  \* The controller wrote the key once, and checked the marker just now.
  /\ redis = TRUE /\ marker = TRUE /\ local = TRUE /\ age = 0
  /\ checkDue = FALSE /\ phase = "idle" /\ lost = FALSE

\* Redis loses all its data (restart without persistence).
Flush ==
  /\ AllowFlush /\ ~lost /\ phase = "idle"
  /\ redis' = FALSE /\ marker' = FALSE /\ lost' = TRUE
  /\ UNCHANGED <<local, age, checkDue, phase>>

\* Redis loses one key and keeps the marker (failover of a replica that was
\* behind, eviction, a delete by another process).
LoseKey ==
  /\ AllowLoseKey /\ ~lost /\ phase = "idle"
  /\ redis' = FALSE /\ lost' = TRUE
  /\ UNCHANGED <<marker, local, age, checkDue, phase>>

\* The time goes on. The check of the marker is due again after 30 s.
Tick ==
  /\ age < 2
  /\ age' = age + 1
  /\ redis' = IF age + 1 = 2 THEN FALSE ELSE redis
  /\ local' = IF age + 1 = 2 THEN FALSE ELSE local
  /\ checkDue' = TRUE
  /\ UNCHANGED <<marker, phase, lost>>

CheckBecomesDue ==
  /\ ~checkDue
  /\ checkDue' = TRUE
  /\ UNCHANGED <<redis, marker, local, age, phase, lost>>

\* Controller: the reconcile writes the same value (twoLevelClient.Set).
\* forced = the Fix drops the local copy first.
Write(forced) ==
  LET skipByLocal == local /\ age = 0 /\ ~forced IN
  /\ IF skipByLocal
       THEN IF checkDue
              THEN IF ~marker
                     THEN \* reset found: flush local, write, write marker
                          /\ redis' = TRUE /\ marker' = TRUE /\ local' = TRUE
                          /\ age' = 0 /\ checkDue' = FALSE
                     ELSE /\ checkDue' = FALSE
                          /\ UNCHANGED <<redis, marker, local, age>>
              ELSE UNCHANGED <<redis, marker, local, age, checkDue>>
       ELSE /\ redis' = TRUE /\ local' = TRUE /\ age' = 0
            /\ UNCHANGED <<marker, checkDue>>

Reconcile == Write(FALSE) /\ UNCHANGED <<phase, lost>>

\* Server: a request reads the key and gets a miss (getCachedAppState).
ReadMiss ==
  /\ phase = "idle" /\ ~redis
  /\ phase' = "refreshing"
  /\ UNCHANGED <<redis, marker, local, age, checkDue, lost>>

\* Server: it asks for a refresh. The controller reconciles and writes the key.
Refresh ==
  /\ phase = "refreshing"
  /\ Write(Fix)
  /\ phase' = "retry"
  /\ UNCHANGED lost

\* Server: it reads again. A miss now, before the expiry (age < 2), is the error of the issue.
Retry ==
  /\ phase = "retry"
  /\ phase' = IF redis THEN "ok" ELSE IF age = 2 THEN "expired" ELSE "error"
  /\ UNCHANGED <<redis, marker, local, age, checkDue, lost>>

Next == Flush \/ LoseKey \/ Tick \/ CheckBecomesDue \/ Reconcile \/ ReadMiss \/ Refresh \/ Retry
Spec == Init /\ [][Next]_vars

\* After a write, a reader gets a miss only after the key expired. The refresh
\* of the server has just written the key, so the second read must find it.
RetryFindsKey == phase # "error"
=============================================================================
