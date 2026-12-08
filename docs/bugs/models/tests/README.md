# Scratch tests

These are the Go tests that confirmed the bugs in `docs/bugs/`. Each test fails at commit 59b359e41, because the code has the bug.

The files have the suffix `.txt`, so `go test ./...` does not compile them. To run one, copy it back to its package. The file name gives the package path, for example `controller_sharding_zz_scratch_scale_test.go.txt` goes to `controller/sharding/zz_scratch_scale_test.go`. Then run, for example:

```sh
go test ./controller/sharding/ ./applicationset/progressivesync/ ./applicationset/controllers/ -run 'Go2Lean|Scratch' -v -count=1
```
