# go2lean models: ApplicationSet RollingSync and sync windows

Copies of Argo CD functions (commit 59b359e41), with `//lean:` contracts. Each change from the original is marked `MODEL:`.

```sh
hack/go2lean/check.sh rollingsync
```

| Package | Original | Function | Expected result |
|---|---|---|---|
| `progsync` | `applicationset/progressivesync/progressive_sync.go:843-876` | `scaled` | trusted: a model of `intstr.GetScaledValueFromIntOrPercent` |
| | | `maxUpdateAllowed` | fails: an invalid `maxUpdate` limits the step ([31585](../../../causes/31585-invalid-maxupdate-limits-step-to-one-application.md)) |
| | | `maxUpdateAllowedFixed` | proved: a possible fix |
| `syncwindow` | `pkg/apis/application/v1alpha1/types.go:3700` | `hasDeny` | proved |

The proofs are in `lean/Verify/Proofs/`. The check takes about 10 seconds when the Lean library is built.
