#!/bin/bash
# Fails unless every Mach-O binary in an app bundle has both arm64 and x86_64.
# Usage: scripts/check-architectures.sh path/to/TokenEater.app
set -euo pipefail

APP_PATH="${1:?usage: $0 path/to/TokenEater.app}"
APP_BINARY="$APP_PATH/Contents/MacOS/TokenEater"
WIDGET_BINARY="$APP_PATH/Contents/PlugIns/TokenEaterWidgetExtension.appex/Contents/MacOS/TokenEaterWidgetExtension"

failed=0

# Named explicitly so a moved or missing binary fails instead of being skipped.
for binary in "$APP_BINARY" "$WIDGET_BINARY"; do
  if ! lipo -archs "$binary" >/dev/null; then
    echo "::error::No readable binary at $binary"
    failed=1
  fi
done

while IFS= read -r -d '' file; do
  # lipo fails on anything that is not a Mach-O file: those are resources.
  archs=$(lipo -archs "$file" 2>/dev/null) || continue
  echo "${file#"$APP_PATH"/}: $archs"
  for arch in arm64 x86_64; do
    if [[ " $archs " != *" $arch "* ]]; then
      echo "::error::$file is missing $arch (has: $archs)"
      failed=1
    fi
  done
done < <(find "$APP_PATH" -type f -print0)

exit "$failed"
