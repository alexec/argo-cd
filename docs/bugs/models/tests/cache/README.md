# Go tests: cluster cache and app-state cache

Run each test with the build tag `fv`. Each test fails while the bug is there.

| Test | Package | Result file |
|---|---|---|
| `TestFV31587StopWatchingResurrectsResource`, `TestFV31587InvalidateThenStaleEvent`, `TestFV31587BatchStaleEventAfterRelist` | `gitops-engine/pkg/cache` (own Go module) | [31587](../../../causes/31587-cluster-cache.md) |
| `TestFV31587BatchInvalidateLeavesGoroutineOnNilChannel`, `TestFV31587BatchProcessEventsStartsOnNilChannel` (fail); `TestFV31587BatchInvalidateSendOnClosedChannelIsRecovered` (passes: a harmless order); `TestFV31587BatchInvalidateDataRace` (for `-race`; passes without it) | `gitops-engine/pkg/cache` | [31587 nil channel](../../../causes/31587-batch-invalidate-nil-channel.md) |
| `TestFV9339WatchNotFoundRemovesKindForGood` | `gitops-engine/pkg/cache` | [9339](../../../causes/9339-watch-not-found-removes-kind-for-good.md) |
| `TestFV29732StopWatchingKeepsOtherNamespaces` | `gitops-engine/pkg/cache` | [29732](../../../causes/29732-stop-watching-keeps-other-namespaces.md) |
| `TestFV31587UnauthorizedListDropsKindForTheWholeSync` | `gitops-engine/pkg/cache` | [31587 401](../../../causes/31587-unauthorized-list-drops-kind-until-resync.md) |
| `TestFV31587CrossNamespaceWalkMissesNameBasedChildren` | `gitops-engine/pkg/cache` | [31587 walk](../../../causes/31587-cross-namespace-walk-misses-name-based-children.md) |
| `TestFV31587IndexesEqualValueFromResources` (passes: the index property holds) | `gitops-engine/pkg/cache` | [31587](../../../causes/31587-cluster-cache.md), "Second pass" |
| `TestFV9622LostKeyIsNotRewrittenByRefresh` | `util/cache` | [9622](../../../causes/9622-app-state-cache-key-is-missing.md) |
| `TestFV7556RepoErrorGracePeriodSharedByNamespaces` | `controller` | [7556](../../../causes/7556-apps-turn-unknown-on-repo-timeout.md) |

```sh
(cd gitops-engine && go test -tags fv ./pkg/cache/ -run 'TestFV31587|TestFV9339|TestFV29732' -count=1 -v)
(cd gitops-engine && go test -race -tags fv ./pkg/cache/ -run TestFV31587BatchInvalidateDataRace -count=1 -v)   # needs a C compiler
go test -tags fv ./util/cache/ -run TestFV9622 -count=1 -v
go test -tags fv ./controller/ -run TestFV7556 -count=1 -v
```
