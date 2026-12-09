#!/usr/bin/env bash
# Run TLC on each config of the TLA+ models, and compare each result with the
# expected result that the config declares.
#
#   hack/tla/check.sh [folder or config...]
#
# The default is all the configs in docs/bugs/models/tla. Each .cfg has one
# line that declares its expected result:
#
#   \* EXPECT: no error
#   \* EXPECT: invariant NoStuckHealthy
#   \* EXPECT: property EventuallySynced
#   \* EXPECT: deadlock
#
# A config can name its spec with a line "\* SPEC: Name". Else the spec is the
# one .tla file in the folder of the config.
#
# A config of a fixed model must find no error. A config of a bug must still
# find its bug, so that the model stays a valid test of a fix.
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
run="$root/hack/tla/run.sh"

configs=()
for a in "${@:-$root/docs/bugs/models/tla}"; do
  if [ -d "$a" ]; then
    while IFS= read -r c; do configs+=("$c"); done < <(find "$a" -name '*.cfg' | sort)
  else
    configs+=("$a")
  fi
done
if [ ${#configs[@]} -eq 0 ]; then
  echo "no configs" >&2
  exit 2
fi

status=0
for config in "${configs[@]}"; do
  dir=$(dirname "$config")
  name=${config#"$root"/}
  expect=$(sed -n 's/^\\\* *EXPECT: *//p' "$config" | head -1 | tr -d '\r')
  spec=$(sed -n 's/^\\\* *SPEC: *//p' "$config" | head -1 | tr -d '\r')
  if [ -n "$spec" ]; then
    spec="$dir/$spec.tla"
  else
    specs=("$dir"/*.tla)
    if [ ${#specs[@]} -ne 1 ]; then
      echo "FAIL $name: ${#specs[@]} .tla files in the folder; add a line '\\* SPEC: Name'"
      status=1
      continue
    fi
    spec=${specs[0]}
  fi
  case "$expect" in
    "no error") want="Model checking completed. No error has been found." ;;
    invariant\ *) want="Invariant ${expect#invariant } is violated" ;;
    property\ *) want="Temporal properties were violated." ;;
    deadlock) want="Deadlock reached." ;;
    *)
      echo "FAIL $name: no line '\\* EXPECT: no error|invariant <name>|property <name>|deadlock'"
      status=1
      continue
      ;;
  esac
  start=$(date +%s)
  out=$("$run" "$spec" "$config" 2>&1)
  secs=$(( $(date +%s) - start ))
  ok=false
  # Use a pattern match, not "printf | grep -q": grep -q can end before printf
  # has written all of a long trace, and pipefail then reports a failure.
  if [[ $out == *"$want"* ]]; then
    ok=true
    # TLC does not name a violated temporal property in its output, so check that
    # the config lists the property that it expects to be violated.
    if [[ $expect == property\ * ]] && ! grep -qE "^PROPERTY.*[[:space:]]${expect#property }([[:space:]]|\$)" "$config"; then
      ok=false
    fi
  fi
  if $ok; then
    echo "ok   $name: $expect (${secs}s)"
  else
    echo "FAIL $name: expected \"$expect\" (${secs}s)"
    printf '%s\n' "$out" | grep -E 'Error|error|violated|Deadlock|No error|Exception' | head -20
    status=1
  fi
done
exit $status
