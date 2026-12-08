#!/usr/bin/env bash
# Run the TLC model checker on one TLA+ spec with one config.
#
#   hack/tla/run.sh <spec.tla> <config.cfg> [TLC option...]
#
# The script gets tla2tools.jar at the pinned version and checks its SHA-256.
# It runs TLC with the java command if it works, else in Docker
# (eclipse-temurin:21-jre). Set TLA_DOCKER=1 to always use Docker.
set -euo pipefail

TLA_VERSION=v1.7.4
TLA_SHA256=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
TLA_URL="https://github.com/tlaplus/tlaplus/releases/download/${TLA_VERSION}/tla2tools.jar"
JAVA_IMAGE=eclipse-temurin:21-jre

if [ $# -lt 2 ]; then
  echo "usage: $0 <spec.tla> <config.cfg> [TLC option...]" >&2
  exit 2
fi
spec=$1 config=$2
shift 2
for f in "$spec" "$config"; do
  [ -f "$f" ] || { echo "$0: no file $f" >&2; exit 2; }
done

# The cache is in the home folder, because Docker on macOS (Colima, Docker
# Desktop) shares only the home folder with the containers by default.
cache="${TLA_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/tla-tools}/$TLA_VERSION"
jar="$cache/tla2tools.jar"

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

if [ ! -f "$jar" ] || [ "$(sha256 "$jar")" != "$TLA_SHA256" ]; then
  mkdir -p "$cache"
  echo "Getting tla2tools.jar $TLA_VERSION" >&2
  curl -fsSL -o "$jar.tmp" "$TLA_URL"
  got=$(sha256 "$jar.tmp")
  if [ "$got" != "$TLA_SHA256" ]; then
    rm -f "$jar.tmp"
    echo "$0: SHA-256 of $TLA_URL is $got, expected $TLA_SHA256" >&2
    exit 1
  fi
  mv "$jar.tmp" "$jar"
fi

spec_dir=$(cd "$(dirname "$spec")" && pwd)
config_dir=$(cd "$(dirname "$config")" && pwd)
spec_name=$(basename "$spec")
config_name=$(basename "$config")

# TLC writes its state files to -metadir. Use a new temporary folder, so that
# no run writes to the repository.
opts=(-XX:+UseParallelGC -cp)
tlc=(tlc2.TLC -workers auto "$@")

# On macOS, /usr/bin/java is a stub when no JDK is installed, so test it.
if [ "${TLA_DOCKER:-}" != 1 ] && java -version >/dev/null 2>&1; then
  states=$(mktemp -d)
  trap 'rm -rf "$states"' EXIT
  cd "$spec_dir"
  java "${opts[@]}" "$jar" "${tlc[@]}" -metadir "$states" \
    -config "$config_dir/$config_name" "$spec_name"
else
  if ! command -v docker >/dev/null; then
    echo "$0: no java and no docker" >&2
    exit 1
  fi
  docker run --rm \
    -v "$spec_dir":/spec:ro -v "$config_dir":/config:ro -v "$cache":/tools:ro \
    -w /spec "$JAVA_IMAGE" \
    java "${opts[@]}" /tools/tla2tools.jar "${tlc[@]}" -metadir /tmp/states \
    -config "/config/$config_name" "$spec_name"
fi
