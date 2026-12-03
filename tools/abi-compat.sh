#!/bin/bash
set -euo pipefail
HOST="${1:?使い方: tools/abi-compat.sh <本体の実行ファイル> [plugins のフォルダ]}"
PLUGINS="${2:-$(cd "$(dirname "$0")/.." && pwd)/plugins}"
ARCH="${ARCH:-arm64}"
EXPORTED="$(mktemp)"
trap 'rm -f "$EXPORTED"' EXIT
nm -gU -arch "$ARCH" "$HOST" | awk '{print $NF}' | sort -u > "$EXPORTED"
failed=0
for lib in "$PLUGINS"/*/plugin.dylib; do
    dir="$(dirname "$lib")"
    id="$(basename "$dir")"
    grep -q '"abi": *"c"' "$dir/plugin.json" 2>/dev/null && continue
    missing="$(nm -u -arch "$ARCH" "$lib" | grep '^_\$s13FlareStackIDE' | sort -u | comm -23 - "$EXPORTED" || true)"
    if [ -n "$missing" ]; then
        failed=$((failed + 1))
        echo "✗ $id: 本体にないシンボル $(printf '%s\n' "$missing" | wc -l | tr -d ' ') 個"
        printf '%s\n' "$missing" | sed 's/^_//' | xcrun swift-demangle --simplified | sed 's/^/    /' | head -8
    else
        echo "✓ $id"
    fi
done
[ "$failed" -eq 0 ] && echo "abi-compat: すべて読み込める" || { echo "abi-compat: $failed 個はこの本体で読み込めない"; exit 1; }
