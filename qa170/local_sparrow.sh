#!/usr/bin/env bash
# Linux, official extracted Sparrow runtime, local JDK and Eclipse compiler.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SPARROW_HOME:?Point SPARROW_HOME to the verified Sparrow directory}"
: "${ECJ_JAR:?Point ECJ_JAR to the Eclipse compiler jar}"
: "${JAVA_HOME:?Point JAVA_HOME to a local JDK}"
umask 077
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
# The Linux distribution bundles its modules but omits the java launcher.
# Only add the launcher to a temporary copy. Never touch an installation.
cp -R "$SPARROW_HOME/lib/runtime" "$work/runtime"
cp "$JAVA_HOME/bin/java" "$work/runtime/bin/java"
export SPARROW_JAVA="$work/runtime/bin/java"
export SPARROW_CLASSES="$work/classes"
modules="$work/modules"
"$JAVA_HOME/bin/jimage" extract --dir "$modules" \
  --include 'glob:/com.sparrowwallet.*/com/sparrowwallet/**' "$work/runtime/lib/modules"
"$JAVA_HOME/bin/java" -Xmx280m -jar "$ECJ_JAR" -21 -proc:none \
  -cp "$modules/com.sparrowwallet.drongo:$modules/com.sparrowwallet.sparrow:$modules/com.sparrowwallet.merged.module" \
  -d "$SPARROW_CLASSES" qa170/SparrowRoundTrip.java
flutter test --no-pub -r expanded test/manual/sparrow_airgap.dart
