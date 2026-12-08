#!/usr/bin/env bash
# Change the go2lean version of the go2lean models.
#
#   hack/go2lean/set-version.sh v0.4.0
#
# The version is a Git tag of github.com/kitproj/go2lean. The script sets it
# in docs/bugs/models/lean/go.mod (the one place that declares it), then makes
# each area agree with it: the rev in lean/lakefile.toml, lean/lean-toolchain
# (the Lean version of that go2lean), lean/scripts/CheckAxioms.lean, and
# lean/lake-manifest.json. Then run `make fv`.
set -euo pipefail

if [ $# -ne 1 ] || [[ $1 != v* ]]; then
  echo "usage: $0 <tag, such as v0.4.0>" >&2
  exit 2
fi
version=$1

root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root/docs/bugs/models/lean"

if ! command -v lake >/dev/null && [ -x "$HOME/.elan/bin/lake" ]; then
  PATH="$HOME/.elan/bin:$PATH"
fi

go get -tool "github.com/kitproj/go2lean/cmd/go2lean@$version"
go mod tidy
moddir=$(go mod download -json github.com/kitproj/go2lean | sed -n 's/^[[:space:]]*"Dir": "\(.*\)",$/\1/p')

for lakefile in */lean/lakefile.toml; do
  lean=$(dirname "$lakefile")
  sed -i.bak "s/^rev = \".*\"$/rev = \"$version\"/" "$lakefile" && rm -f "$lakefile.bak"
  cp "$moddir/cmd/go2lean/assets/lean-toolchain" "$lean/lean-toolchain"
  cp "$moddir/cmd/go2lean/assets/CheckAxioms.lean" "$lean/scripts/CheckAxioms.lean"
  chmod 644 "$lean/lean-toolchain" "$lean/scripts/CheckAxioms.lean"
  (cd "$lean" && lake update go2lean)
  echo "$lean: go2lean $version, $(cat "$lean/lean-toolchain")"
done
