# Go tests: cluster cache and app-state cache

Run each test with the build tag `fv`. Each test fails while the bug is there.

| Test | Package | Result file |
|---|---|---|
| `TestFV31587StopWatchingResurrectsResource`, `TestFV31587InvalidateThenStaleEvent`, `TestFV31587BatchStaleEventAfterRelist` | `gitops-engine/pkg/cache` (own Go module) | [31587](../../../causes/31587-cluster-cache.md) |
| `TestFV9622LostKeyIsNotRewrittenByRefresh` | `util/cache` | [9622](../../../causes/9622-app-state-cache-key-is-missing.md) |
| `TestFV7556RepoErrorGracePeriodSharedByNamespaces` | `controller` | [7556](../../../causes/7556-apps-turn-unknown-on-repo-timeout.md) |

```sh
(cd gitops-engine && go test -tags fv ./pkg/cache/ -run TestFV31587 -count=1 -v)
go test -tags fv ./util/cache/ -run TestFV9622 -count=1 -v
go test -tags fv ./controller/ -run TestFV7556 -count=1 -v
```
