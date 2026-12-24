#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCES=("$ROOT/tools/plugin-lint.swift" "$ROOT/PluginKit/Shared/PluginLint.swift")
TOOL="$ROOT/build/tools/plugin-lint-$(cat "${SOURCES[@]}" | shasum -a 256 | cut -c1-16)"
if [ ! -x "$TOOL" ]; then
    mkdir -p "$ROOT/build/tools"
    swiftc -O -parse-as-library -module-name PluginReview "${SOURCES[@]}" -o "$TOOL.tmp"
    mv "$TOOL.tmp" "$TOOL"
fi
case "${1:-}" in
    --check) exec "$TOOL" check "${2:?プラグインのフォルダを指定してください}" ;;
    --digest) exec "$TOOL" digest "${2:?プラグインのフォルダを指定してください}" ;;
    ""|-*) echo "使い方: tools/review-plugin.sh <PR番号> [--accept <40桁のSHA>]" >&2; exit 1 ;;
esac
if [ $# -eq 1 ]; then exec "$TOOL" review "$ROOT" "$1"; fi
if [ $# -eq 3 ] && [ "$2" = --accept ]; then exec "$TOOL" accept "$ROOT" "$1" "$3"; fi
echo "使い方: tools/review-plugin.sh <PR番号> [--accept <40桁のSHA>]" >&2
exit 1
