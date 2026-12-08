# Formal verification of Argo CD bugs: how to work

This folder has the TLA+ specs, the go2lean models and the index of the Go tests that find the causes of Argo CD bugs. The results are in [`../causes/`](../causes/). The tracking issue is [#31585](https://github.com/argoproj/argo-cd/issues/31585).

> [!IMPORTANT]
> If the work finds a security issue, do not put it in an issue, a comment, a pull request, a commit or a branch that you push. Disclose it with the process in [SECURITY.md](https://github.com/argoproj/argo-cd/blob/master/SECURITY.md#reporting-a-vulnerability): validate the impact, then make a draft [GitHub security advisory](https://github.com/argoproj/argo-cd/security/advisories/new) with a short report. Keep the model, the test and the fix on your machine until the advisory is published.

## Method

Do these 4 steps for each bug:

1. Make sure that the bug is still possible on `master`. Read the code at the current commit, and write the commit in the result file.
2. Model the code, and find a trace or an input that causes the bug. Use TLA+ for concurrency (controllers, caches, operations, goroutines). Use go2lean for the logic of one function (input handling, arithmetic, indexes).
3. Reproduce the bug with a Go test on the real code. The test fails while the bug is there.
4. Propose a fix, with the test. The test passes with the fix. The fixed model must pass: a fixed TLA+ config finds no error, and a fixed go2lean function proves its contract.

## Layout

Each area has its own folder in each of the 4 places. Agents that work in parallel on different areas do not change the same files. Do not change the files of another area. Do not add files in the shared folders (`tla/`, `lean/`, `tests/`) other than an area folder.

| Path | What it has |
|---|---|
| `docs/bugs/causes/<issue>-<description>.md` | The result for one issue. `<issue>` is the number of the GitHub issue that reports the bug. If there is no such issue, it is `31585`. |
| `docs/bugs/models/tla/<area>/` | The TLA+ specs and configs of the area, and a `README.md`. |
| `docs/bugs/models/lean/<area>/` | The go2lean models of the area (Go packages), their Lake project in `lean/`, and a `README.md`. |
| `docs/bugs/models/tests/<area>/README.md` | The list of the Go tests of the area. The tests are in their Go packages (see [Go tests](#go-tests)). |

The areas now are `sharding` and `rollingsync`. To add an area, make the 3 folders, with the name of the area from the table in #31585 (for example `hooks`, `operation`, `helm`, `cache`, `diff`, `cli`).

## Commands

```sh
make fv                      # all the TLA+ configs and all the go2lean models
hack/tla/check.sh            # all the TLA+ configs
hack/tla/check.sh docs/bugs/models/tla/sharding            # the configs of one area
hack/tla/run.sh docs/bugs/models/tla/sharding/ShardingDynamic.tla docs/bugs/models/tla/sharding/ShardingScaleUp.cfg  # TLC output with the trace
hack/go2lean/check.sh        # all the go2lean areas
hack/go2lean/check.sh sharding                             # one area
go test -tags fv ./controller/sharding/ -run TestFV -v -count=1  # the Go tests of the bugs
```

`make fv` takes about 40 seconds on a new checkout when the tools are on the machine: TLC about 10 seconds (9 configs), go2lean about 30 seconds (2 areas). The first run on a new machine takes about 2 minutes more: it gets `tla2tools.jar` (and the Java image, if there is no `java`), the Lean toolchain, and the go2lean Lean library. Measured on 2026-12-08: 40 seconds on macOS (Apple silicon, Docker in Colima), 114 seconds on Linux in a new container (Java 21, new Lean toolchain).

`make fv` passes when each result is the expected one. A model of a bug must still find its bug, and a fixed model must find no error. So `make fv` passes while the bugs are in the code.

### What you need

- Go (the version in `docs/bugs/models/lean/go.mod` or later).
- Java 11 or later on the `PATH`, or Docker. `hack/tla/run.sh` uses `java` if it works, else the image `eclipse-temurin:21-jre`. On macOS with Colima or Docker Desktop, the jar cache is in the home folder, so the container can read it.
- [elan](https://github.com/leanprover/elan) (`brew install elan-init`, or `curl https://elan.lean-lang.org/elan-init.sh -sSf | sh`). The scripts add `~/.elan/bin` to the `PATH`.
- `curl`, `git`, `bash`.

## TLA+

`hack/tla/run.sh <spec> <config>` runs TLC on one config. It gets `tla2tools.jar` at the pinned version (`TLA_VERSION` in the script, now v1.7.4) to `~/.cache/tla-tools/<version>/` and checks its SHA-256. TLC writes its state files to a temporary folder, not to the repository.

Each `.cfg` declares its expected result in a comment line. `hack/tla/check.sh` runs each config and fails if the result is not the expected one:

```tla
\* EXPECT: no error
\* EXPECT: invariant SettledExactlyOneOwner
\* EXPECT: property EventuallySynced
\* EXPECT: deadlock
```

The spec of a config is the one `.tla` file in its folder. If the folder has more than one, add a line `\* SPEC: <Name>`. Put `CHECK_DEADLOCK FALSE` in the config if the spec has states with no next step that are not deadlocks. Add a constant (for example `FixReplicas`) that turns on the proposed fix, and a config with the fix on and `\* EXPECT: no error`.

Keep each config small, so that TLC finishes in less than 1 minute. Write the Go file and line of each action in a comment in the spec.

## go2lean

The models are copies of Go functions with `//lean:` contracts. [go2lean](https://github.com/kitproj/go2lean) translates them to Lean 4, and Lean proves the contracts. Read its [README](https://github.com/kitproj/go2lean/blob/v0.3.0/README.md) and [tutorial](https://github.com/kitproj/go2lean/blob/v0.3.0/docs/tutorial.md).

### Version

The go2lean version is in one place: `docs/bugs/models/lean/go.mod` (`tool github.com/kitproj/go2lean/cmd/go2lean`, now v0.3.0). `go tool go2lean` builds that version from the Go module cache. Each `lean/lakefile.toml` requires the Go2Lean Lean library by the same Git tag, and each `lean/lean-toolchain` has the Lean version of that go2lean. `hack/go2lean/check.sh` fails if they do not agree. To change the version:

```sh
hack/go2lean/set-version.sh v0.4.0
make fv
```

Do not use a `go2lean` that you built from a clone. A clone with changes writes the revision `v0.3.0+dirty` in a new `lakefile.toml`, and `lake` cannot get it.

### Add a model

```sh
mkdir -p docs/bugs/models/lean/<area>/<package>
cd docs/bugs/models/lean/<area>
go tool go2lean init         # makes lean/ with lakefile.toml at the pinned version
# write <package>/<package>.go: a copy of the Go function, with //lean: contracts
go tool go2lean check ./...
```

- Copy the Go code with as few changes as possible. Mark each change with `MODEL:` in a comment, and write the Go file and line of the original.
- Write the contract from what the code must do: its comments, the documentation, or the issue. Do not write it from what the code does.
- go2lean writes `lean/Verify/Gen/<Package>.lean` and a proof stub in `lean/Verify/Proofs/<Package>.lean`. The proof file belongs to you. If `go_verify` cannot prove a condition, read it in the build output. If the condition is false, it is the bug: write the counterexample. If it is true, write its proof by hand in the proof file (see `sharding/lean/Verify/Proofs/Sharding.lean` for conversions between integer types, which `go_auto` cannot prove now).
- A function with a bug has this line before its `func` line. `hack/go2lean/check.sh` passes only if exactly these contracts fail:

  ```go
  //fv:expect-fail docs/bugs/causes/<issue>-<description>.md
  ```

- Add a copy of the function with the proposed fix (`<name>Fixed`), with the same contract and no `//fv:expect-fail`. Its contract must be proved.
- Do not use `sorry`. `hack/go2lean/check.sh` fails if a proof file has it.

The Go module `docs/bugs/models/lean/go.mod` is separate from the Argo CD module, so `go test ./...` and `go build ./...` of Argo CD do not include the models.

## Go tests

A Go test reproduces each bug on the real code. It is in the package of the code that it tests, so that it can call functions that are not exported. Its file has the build tag `fv`, so `go test ./...` does not run it:

```go
//go:build fv

package sharding

// TestFV24520ScaleKeepsStartupReplicas reproduces
// docs/bugs/causes/24520-dynamic-sharding-keeps-startup-replica-count-after-scale.md.
func TestFV24520ScaleKeepsStartupReplicas(t *testing.T) {
```

- File name: `fv_<issue>_<description>_test.go`. Test name: `TestFV<issue><Description>` (`TestFV<Description>` when the issue is 31585).
- There is one test function for each bug. It fails while the bug is there. When the proposed fix is applied, it passes.
- Use the helpers of the other tests of the package. Do not change the files that are not `fv` tests.
- List the tests in `docs/bugs/models/tests/<area>/README.md`.

```sh
go test -tags fv ./controller/sharding/ ./applicationset/... -run TestFV -count=1
```

## Result file

Write one file for each issue in `docs/bugs/causes/<issue>-<description>.md`. Use [ASD-STE100](https://www.asd-ste100.org/) Simplified Technical English: short sentences, active voice. Use this template:

````markdown
# <Title: what is wrong, from the view of the user>

**Severity: <High | Medium | Low>.** <One sentence: who is affected, and how.>

## Summary

<What the code does, and what it must do. 3 to 6 sentences.>

## Location

Commit `<commit of master that you checked>`.

- `<path/file.go:line-line>` (`<function>`): <what this code does in the bug>.

## Property

<The property that the code must have, in words, and its name in the model:
the TLA+ invariant or property, or the go2lean contract.>

## How found

<Tool and model: `docs/bugs/models/tla/<area>/<Spec>.tla` with `<Config>.cfg`,
or `docs/bugs/models/lean/<area>/<package>/<file>.go`, function `<name>`.>

## Counterexample

<The TLC trace as a table (state, step, Go code, result), or the input that
go2lean found and the condition that failed.>

## Go test

`<package>/fv_<issue>_<description>_test.go`, test `TestFV<...>`. It fails at commit `<commit>`:

```text
<output of go test -tags fv -run TestFV<...> -v -count=1>
```

## Impact

<What a user sees. How often. Is there a workaround?>

## Proposed fix

<The change, in words.>

```diff
<the diff of the fix>
```

With the fix, the Go test passes, and the fixed model finds no error (`<Config>Fixed.cfg`, or `<name>Fixed`).

## Related issues

- #<issue> (<number> 👍): <how it is related>.
````

## Rules

- Do not change Argo CD code outside `docs/bugs/`, the `fv` Go tests and the scripts in `hack/tla/` and `hack/go2lean/`. A fix goes in its own pull request, after a maintainer agrees.
- Do not open a pull request from a branch of this work.
- Run `make fv` and the `fv` Go tests before you push.
- Write the expected time of each new config and model in the README of its area, if it is more than 10 seconds.
