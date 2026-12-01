#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/debugger-tests"
mkdir -p "$ROOT/build"
SOURCES=()
for file in "$ROOT"/Sources/*.swift; do [ "$(basename "$file")" = "main.swift" ] || SOURCES+=("$file"); done
swiftc -target arm64-apple-macos13 -Onone -module-name FlareStackDebuggerTests "${SOURCES[@]}" \
    "$ROOT/PluginKit/Shared/ContentLengthPipe.swift" "$ROOT/plugins/debugger/DAPSocket.swift" "$ROOT/plugins/debugger/DAPSession.swift" \
    "$ROOT/Tests/Debuggers/main.swift" -o "$OUT"
"$OUT" "$@"
