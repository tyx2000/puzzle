#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/vendor/swiftterm/Sources/SwiftTerm"
OUTPUT="$ROOT/.obj/swiftterm"
SDK="$1"
TARGET="$2"
LIBRARY="$OUTPUT/libSwiftTerm.a"
STAMP="$TARGET $SDK $(git -C "$ROOT/vendor/swiftterm" rev-parse HEAD)"

SOURCES=()
rebuild=false
while IFS= read -r -d '' source; do
  SOURCES+=("$source")
  if [ "$source" -nt "$LIBRARY" ]; then rebuild=true; fi
done < <(find "$SOURCE" -name '*.swift' -type f -print0)

if [ "$rebuild" = true ] || [ ! -f "$LIBRARY" ] || [ ! -f "$OUTPUT/SwiftTerm.swiftmodule" ] \
   || [ ! -f "$OUTPUT/build-stamp" ] || [ "$(cat "$OUTPUT/build-stamp")" != "$STAMP" ]; then
  echo "==> Compiling SwiftTerm"
  mkdir -p "$OUTPUT"
  swiftc -O -sdk "$SDK" -target "$TARGET" -module-cache-path "$ROOT/.obj/module-cache" \
    -module-name SwiftTerm -emit-module -emit-library -static \
    -emit-module-path "$OUTPUT/SwiftTerm.swiftmodule" -o "$LIBRARY" "${SOURCES[@]}"
  echo "$STAMP" > "$OUTPUT/build-stamp"
fi
