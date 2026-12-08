#!/usr/bin/env bash
# Run `go2lean check` on each area of the go2lean models, and compare the
# contracts that fail with the expected ones.
#
#   hack/go2lean/check.sh [area...]
#
# An area is a folder of docs/bugs/models/lean with a Lake project in lean/.
# The default is all the areas.
#
# A contract that must fail, because the function has a bug, has this line in
# the doc comment of the Go function:
#
#   //fv:expect-fail docs/bugs/causes/<issue>-<description>.md
#
# All the other contracts must be proved. So a model of a bug must still find
# its bug, and a fixed model must find no error.
#
# The go2lean version is the one in docs/bugs/models/lean/go.mod. Each
# lean/lakefile.toml and lean/lean-toolchain must agree with it. To change the
# version, run hack/go2lean/set-version.sh.
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
models="$root/docs/bugs/models/lean"
cd "$models" || exit 1

# elan installs lean and lake in ~/.elan/bin.
if ! command -v lake >/dev/null && [ -x "$HOME/.elan/bin/lake" ]; then
  PATH="$HOME/.elan/bin:$PATH"
fi
if ! command -v lake >/dev/null; then
  echo "no lake: install elan (https://github.com/leanprover/elan)" >&2
  exit 1
fi

version=$(go list -m -f '{{.Version}}' github.com/kitproj/go2lean) || exit 1
moddir=$(go mod download -json github.com/kitproj/go2lean | sed -n 's/^[[:space:]]*"Dir": "\(.*\)",$/\1/p')
toolchain=$(cat "$moddir/cmd/go2lean/assets/lean-toolchain")
tool=$(go tool go2lean version) || exit 1
if [ "$tool" != "$version" ]; then
  echo "FAIL go tool go2lean is $tool, go.mod requires $version" >&2
  exit 1
fi

areas=("$@")
if [ ${#areas[@]} -eq 0 ]; then
  for l in */lean/lakefile.toml; do areas+=("${l%%/*}"); done
fi

status=0
for area in "${areas[@]}"; do
  area=${area%/}
  area=${area##*/}
  lean="$area/lean"
  rev=$(sed -n 's/^rev = "\(.*\)"$/\1/p' "$lean/lakefile.toml")
  if [ "$rev" != "$version" ]; then
    echo "FAIL $area: $lean/lakefile.toml requires go2lean $rev, go.mod requires $version; run hack/go2lean/set-version.sh $version"
    status=1
    continue
  fi
  if [ "$(cat "$lean/lean-toolchain")" != "$toolchain" ]; then
    echo "FAIL $area: $lean/lean-toolchain is $(cat "$lean/lean-toolchain"), go2lean $version uses $toolchain; run hack/go2lean/set-version.sh $version"
    status=1
    continue
  fi

  # The functions whose contract must fail.
  expected=$(find "$area" -name '*.go' ! -name '*_test.go' -not -path '*/lean/*' -exec awk '
    /^\/\/fv:expect-fail/ { want = 1; next }
    want && /^func / {
      sub(/^func (\([^)]*\) )?/, ""); sub(/[\[(].*/, ""); print; want = 0
    }' {} + | sort -u)

  start=$(date +%s)
  out=$(cd "$area" && go tool go2lean check ./... 2>&1)
  code=$?
  secs=$(( $(date +%s) - start ))
  failed=$(printf '%s\n' "$out" | sed -n 's/^[^ ]*: \([^ :]*\): the proof of its contract failed$/\1/p' | sort -u)
  other=$(printf '%s\n' "$out" | grep -c 'the generated model does not compile')

  # A proof that fails is an error, not a sorry. A sorry passes lake build;
  # the axiom check finds it, but it does not run when lake build fails.
  sorries=$(grep -lw sorry "$lean"/Verify/Proofs/*.lean 2>/dev/null)

  if [ "$code" -eq 0 ] && [ -z "$expected" ]; then
    echo "ok   $area: all contracts proved (${secs}s)"
  elif [ "$code" -ne 0 ] && [ "$failed" = "$expected" ] && [ -n "$failed" ] && [ "$other" -eq 0 ] && [ -z "$sorries" ]; then
    echo "ok   $area: proved, except the expected failures: $(echo $expected) (${secs}s)"
  else
    echo "FAIL $area (${secs}s)"
    echo "  expected to fail: $(echo $expected)"
    echo "  failed:           $(echo $failed)"
    [ -n "$sorries" ] && echo "  sorry in:         $(echo $sorries)"
    printf '%s\n' "$out" | tail -40 | sed 's/^/  | /'
    status=1
  fi
done
exit $status
