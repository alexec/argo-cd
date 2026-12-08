#!/bin/sh
# Run TLC on each config given (default: all Sharding*.cfg), in a Java container.
# The jar is in ~/.cache/tla-tools/tla2tools.jar (see README-sharding.md).
cd "$(dirname "$0")" || exit 1
for c in ${@:-$(ls Sharding*.cfg | sed 's/\.cfg$//')}; do
  case $c in Sharding*) spec=ShardingDynamic ;; *) spec=$c ;; esac
  echo "=== $c ($spec)"
  docker run --rm -v "$PWD":/spec:ro -v "$HOME/.cache/tla-tools":/tools:ro -w /tmp \
    eclipse-temurin:21-jre java -XX:+UseParallelGC -cp /tools/tla2tools.jar \
    tlc2.TLC -workers auto -metadir /tmp/states -noGenerateSpecTE \
    -config "/spec/$c.cfg" "/spec/$spec.tla"
done
