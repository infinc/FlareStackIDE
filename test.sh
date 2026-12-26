#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/build/tests"
mkdir -p "$ROOT/build"
SOURCES=()
for file in "$ROOT"/Sources/*.swift; do [ "$(basename "$file")" = "main.swift" ] || SOURCES+=("$file"); done
EXTRA=()
while IFS= read -r line; do
    [ -n "$line" ] && [ "${line:0:1}" != "#" ] && EXTRA+=("$ROOT/$line")
done < "$ROOT/Tests/sources.txt"
swiftc -target "${ARCH:-arm64}-apple-macos13" -Onone -enable-testing -module-name FlareStackTests "${SOURCES[@]}" ${EXTRA[@]+"${EXTRA[@]}"} "$ROOT"/Tests/*.swift -o "$OUT" -Xlinker -export_dynamic
"$OUT" "$ROOT"
