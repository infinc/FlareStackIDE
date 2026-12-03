#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPEC="$ROOT/plugins/debugger/js-debug.json"
field() { plutil -extract "$1" raw -o - "$SPEC"; }
FILE="$(field file)"
SHA="$(field sha256)"
SIZE="$(field size)"
URL="$(plutil -extract urls.0 raw -o - "$SPEC")"
OUT="$ROOT/plugins/debugger/assets"
mkdir -p "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fL --max-time 300 -o "$TMP/$FILE" "$URL"
[ "$(stat -f %z "$TMP/$FILE")" = "$SIZE" ] || { echo "大きさが js-debug.json と違います" >&2; exit 1; }
[ "$(shasum -a 256 "$TMP/$FILE" | cut -d' ' -f1)" = "$SHA" ] || { echo "SHA-256 が js-debug.json と違います" >&2; exit 1; }
mv "$TMP/$FILE" "$OUT/$FILE"
echo "plugins/debugger/assets/$FILE を用意しました（tools/publish-plugins.sh で R2 に上がる）"
