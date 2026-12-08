# An invalid maxUpdate is not ignored: it limits the step to one application

**Severity: Low.** Only an invalid maxUpdate causes it. Argo CD shows a condition, and the result is a slower rollout, which is safe. The log message is wrong.

## Summary

In a RollingSync step, when `maxUpdate` is a string that is not a valid percent (for example `"2"`, `"abc"` or `"0.5%"`), the controller logs that it ignores the maxUpdate logic for this step. But it does not ignore it. `intstr.GetScaledValueFromIntOrPercent` returns 0 with the error. Then the code that makes each percent above 0% select at least one application changes 0 to 1. So the step updates only one application at a time.

A common cause is a number in quotes in YAML: `maxUpdate: "2"` is a string without `%`, so it is not valid.

## Location

Commit 59b359e41:

- `applicationset/progressivesync/progressive_sync.go:845`: the call to `GetScaledValueFromIntOrPercent`.
- `applicationset/progressivesync/progressive_sync.go:847`: the log message "ignoring maxUpdate logic for this step".
- `applicationset/progressivesync/progressive_sync.go:870`: `if maxUpdate.Type == intstr.String && maxUpdate.StrVal != "0%" && maxUpdateVal < 1 {`. This changes the value to 1 also after an error.
- `applicationset/progressivesync/progressive_sync.go:874`: the limit check.

## How found

Tool: go2lean v0.3.0. Model: `docs/bugs/models/lean/rollingsync/progsync/progsync.go`, function `maxUpdateAllowed`. The model is a copy of `progressive_sync.go:843-876` for one application. The string is given already parsed. `scaled` is a trusted model of `intstr.GetScaledValueFromIntOrPercent`: on an error it returns 0, as the library does.

The contract comes from the log message and from `docs/operator-manual/applicationset/Progressive-Syncs.md`:

```go
//lean:ensures isString && !valid ==> result
//lean:ensures isString && valid && percent == 0 ==> !result
//lean:ensures !isString ==> (result == (updateCount < intVal))
```

go2lean proves the second and third lines. It cannot prove the first line. The Lean build shows this condition (`b✝` is the "no error" result of `scaled`):

```text
case vc5
h✝² : (!b✝) = true
h✝¹ : (isString = true ∧ notZeroLiteral = true) ∧ a✝².toInt < 1
h✝ : 1 ≤ updateCount.toInt
⊢ False
```

## Counterexample

`maxUpdate: "2"` (a string), 4 applications in the step, all Waiting and ready to sync. After one application moves to Pending, `updateCount = 1`. The limit is 1, so the other 3 stay Waiting.

## Confirmation

A scratch Go test called the real `UpdateApplicationSetApplicationStatusProgress` at commit 59b359e41. The test file was then deleted.

```text
=== RUN   TestGo2LeanInvalidMaxUpdateIsIgnored
WARN a1: AppSet has a invalid maxUpdate value '2', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
WARN a2: AppSet has a invalid maxUpdate value '2', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
WARN a3: AppSet has a invalid maxUpdate value '2', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
WARN a4: AppSet has a invalid maxUpdate value '2', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
    zz_go2lean_scratch_test.go:41: maxUpdate="2": 1 of 4 Waiting applications moved to Pending; validation issues: [{StepIndex:0 MaxUpdate:2 Error:invalid value for IntOrString: invalid type: string is not a percentage}]
    zz_go2lean_scratch_test.go:43: maxUpdate="2": BUG: the log says the invalid value is ignored, but only 1 of 4 applications can update
WARN a1: AppSet has a invalid maxUpdate value 'abc', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
WARN a2: AppSet has a invalid maxUpdate value 'abc', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
WARN a3: AppSet has a invalid maxUpdate value 'abc', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
WARN a4: AppSet has a invalid maxUpdate value 'abc', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid type: string is not a percentage
    zz_go2lean_scratch_test.go:41: maxUpdate="abc": 1 of 4 Waiting applications moved to Pending; validation issues: [{StepIndex:0 MaxUpdate:abc Error:invalid value for IntOrString: invalid type: string is not a percentage}]
    zz_go2lean_scratch_test.go:43: maxUpdate="abc": BUG: the log says the invalid value is ignored, but only 1 of 4 applications can update
WARN a1: AppSet has a invalid maxUpdate value '0.5%', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid value \"0.5%\": strconv.Atoi: parsing \"0.5\": invalid syntax
WARN a2: AppSet has a invalid maxUpdate value '0.5%', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid value \"0.5%\": strconv.Atoi: parsing \"0.5\": invalid syntax
WARN a3: AppSet has a invalid maxUpdate value '0.5%', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid value \"0.5%\": strconv.Atoi: parsing \"0.5\": invalid syntax
WARN a4: AppSet has a invalid maxUpdate value '0.5%', ignoring maxUpdate logic for this step: invalid value for IntOrString: invalid value \"0.5%\": strconv.Atoi: parsing \"0.5\": invalid syntax
    zz_go2lean_scratch_test.go:41: maxUpdate="0.5%": 1 of 4 Waiting applications moved to Pending; validation issues: [{StepIndex:0 MaxUpdate:0.5% Error:invalid value for IntOrString: invalid value "0.5%": strconv.Atoi: parsing "0.5": invalid syntax}]
    zz_go2lean_scratch_test.go:43: maxUpdate="0.5%": BUG: the log says the invalid value is ignored, but only 1 of 4 applications can update
--- FAIL: TestGo2LeanInvalidMaxUpdateIsIgnored (0.04s)
```

## Impact

The rollout is much slower than the operator expects. A step with `maxUpdate: "2"` updates one application at a time, not two. The log and the ApplicationSet condition ("Step 1 has an invalid maxUpdate value") tell the operator that the value is not valid. But the log also says that the value is ignored, and that is not true. If the operator reads the log, the operator expects all the applications in the step to update together.

The safe behaviour can be one application at a time. If so, the log message is wrong. If not, the code is wrong. The two do not agree.

## Related issue

No issue found. Search of argoproj/argo-cd: "invalid maxUpdate". PR #30988 changes maxUpdate admission for the Synced shortcut. It does not change this.

## How to reproduce

1. Create an ApplicationSet with `strategy.type: RollingSync` and one step that selects 4 applications. Set `maxUpdate: "2"` (with the quotes).
2. Change the generator so that all 4 applications are OutOfSync.
3. Look at `status.applicationStatus`. Only one application is Pending or Progressing at a time.
4. The ApplicationSet controller log has "AppSet has a invalid maxUpdate value ..., ignoring maxUpdate logic for this step".
