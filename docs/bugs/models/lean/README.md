# go2lean models of Argo CD functions

These Go packages are copies of Argo CD functions (commit 59b359e41), with `//lean:` contracts. [go2lean](https://github.com/kitproj/go2lean) translates them to Lean 4, and Lean tries to prove the contracts. Each file marks each change from the original with `MODEL:`.

| Package | Original | Result |
|---|---|---|
| `sharding` | `controller/sharding/sharding.go` | `getDefaultShardMappingData` is proved. `generateDefaultShardMappingCM`, `staticShard`, `legacyShard` and `roundRobinShard` fail. See the bug files in `docs/bugs`. |
| `progsync` | `applicationset/progressivesync/progressive_sync.go` | `maxUpdateAllowed` fails. `scaled` is a trusted model of `intstr.GetScaledValueFromIntOrPercent`. |
| `syncwindow` | `pkg/apis/application/v1alpha1/types.go` | `hasDeny` is proved, with a hand proof of one loop step. |

## How to run

You need Go, Lean 4 (elan) and a clone of go2lean at `~/go2lean` (v0.3.0).

```sh
cd ~/go2lean && go build -o /tmp/go2lean ./cmd/go2lean
cd docs/bugs/models/lean
/tmp/go2lean check ./...
```

> [!NOTE]
> `lean/lakefile.toml` requires the Go2Lean Lean library by a local path (`~/go2lean/lean`). A go2lean binary built from a clone with changes writes the revision `v0.3.0+dirty`, which is not a Git tag. Change the path if your clone is at a different location.

`check` lists each Go function whose contract it cannot prove. The Lean build output shows the condition that failed. In the bug files, each counterexample comes from that condition.
