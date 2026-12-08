#!/bin/sh
# Run TLC on each config given (default: all), in a Java container.
# The jar is ~/.cache/tla-tools/tla2tools.jar.
cd "$(dirname "$0")" || exit 1
for c in ${@:-SpecChangeStuck HeadMoveOnly TornRefresh SyncAfterPending}; do
  echo "=== $c"
  docker run --rm -v "$PWD":/spec:ro -v "$HOME/.cache/tla-tools":/tools:ro -w /tmp \
    eclipse-temurin:21-jre java -XX:+UseParallelGC -cp /tools/tla2tools.jar \
    tlc2.TLC -workers auto -deadlock -metadir /tmp/states -noGenerateSpecTE \
    -config "/spec/$c.cfg" /spec/RollingSync.tla
done
