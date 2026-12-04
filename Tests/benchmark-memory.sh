#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Optional snapshot of Sources enables identical before/after workloads.
SOURCE_DIR="${1:-$ROOT/Sources}"
OUTPUT="${2:-$ROOT/.obj/memory-benchmarks}"
SDK="$(xcrun --show-sdk-path)"
bash "$ROOT/script/build_swiftterm.sh" "$SDK" arm64-apple-macos13.0
SOURCES=()
for source in "$SOURCE_DIR"/*.swift; do
  if [[ "$(basename "$source")" != main.swift ]]; then SOURCES+=("$source"); fi
done
swiftc -O -sdk "$SDK" -target arm64-apple-macos13.0 -module-cache-path "$ROOT/.obj/module-cache" \
  -framework AppKit -framework CoreServices -framework AVKit \
  -framework AVFoundation -framework PDFKit \
  -import-objc-header "$SOURCE_DIR/ts_bridge.h" \
  -Xcc -I"$ROOT/vendor/tree-sitter/lib/include" \
  -I "$ROOT/.obj/swiftterm" \
  -o "$OUTPUT" "${SOURCES[@]}" "$ROOT/Tests/MemoryBenchmarks.swift" "$ROOT"/.obj/*.o \
  "$ROOT/.obj/swiftterm/libSwiftTerm.a"
"$OUTPUT" fixtures
for scenario in audio image lifecycle parser; do "$OUTPUT" "$scenario"; done
