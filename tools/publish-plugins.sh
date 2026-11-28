#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/r2.sh"

PLUGINS="$ROOT/plugins"
[ -f "$PLUGINS/index.json" ] && [ -f "$PLUGINS/index.sig" ] || { echo "plugins/index.json か index.sig がありません（./build.sh を先に実行）" >&2; exit 1; }

for manifest in "$PLUGINS"/*/plugin.json; do
    dir="$(dirname "$manifest")"
    id="$(basename "$dir")"
    [ -f "$dir/plugin.sig" ] || { echo "$id/plugin.sig がありません" >&2; exit 1; }
    for file in $(plutil -extract files json -o - "$manifest" 2>/dev/null | tr -d '[]"' | tr ',' ' '); do
        [ -f "$dir/$file" ] || { echo "$id/$file がありません" >&2; exit 1; }
        r2_put "plugins/$id/$file" "$dir/$file"
    done
    r2_put "plugins/$id/plugin.json" "$manifest" no-cache
    r2_put "plugins/$id/plugin.sig" "$dir/plugin.sig" no-cache
done

r2_put "plugins/index.json" "$PLUGINS/index.json" no-cache
r2_put "plugins/index.sig" "$PLUGINS/index.sig" no-cache
echo "$R2_UPLOADED 個のファイルを $R2_BUCKET/plugins/ に上げました（変わっていない $R2_SKIPPED 個は飛ばした）"
