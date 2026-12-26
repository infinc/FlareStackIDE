#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/r2.sh"

PLUGINS="$ROOT/plugins"
[ -f "$PLUGINS/index.json" ] && [ -f "$PLUGINS/index.sig" ] || { echo "plugins/index.json か index.sig がありません（./build.sh を先に実行）" >&2; exit 1; }

ONLY=""
case "${1:-}" in
    "") ;;
    --only) ONLY="${2:-}"; [[ "$ONLY" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || { echo "使い方: tools/publish-plugins.sh [--only <id>]" >&2; exit 1; } ;;
    *) echo "使い方: tools/publish-plugins.sh [--only <id>]" >&2; exit 1 ;;
esac

[ -n "$ONLY" ] || [ "${FLARESTACK_SKIP_PREFLIGHT:-}" = 1 ] || "$ROOT/tools/preflight.sh" || { echo "preflight が失敗したため公開を止めました（FLARESTACK_SKIP_PREFLIGHT=1 で飛ばせる）" >&2; exit 1; }

PUBLISHED_URL="${FLARESTACK_PUBLISHED_URL:-https://flarestackide.infinc.workers.dev/plugins}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fetch_catalog() {
    local name
    rm -rf "$WORK/published"
    mkdir -p "$WORK/published"
    for name in index.json index.sig index.meta.json index.meta.sig; do
        curl -fsS --max-time 20 -H 'Cache-Control: no-cache' "$PUBLISHED_URL/$name" -o "$WORK/published/$name" || { echo "公開中の $name を取得できません" >&2; return 1; }
    done
}

number_in() { grep -o "$1 = [0-9]*" | grep -o '[0-9]*$' | head -1; }

released_versions() {
    local tag
    tag="${FLARESTACK_RELEASE_TAG:-$(curl -fsS --max-time 15 "https://api.github.com/repos/infinc/FlareStackIDE/releases/latest" | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4)}" || tag=""
    [ -n "$tag" ] || { echo "最新のリリースを取得できません" >&2; return 1; }
    git -C "$ROOT" rev-parse -q --verify "refs/tags/$tag" >/dev/null || { echo "タグ $tag が手元にありません（git fetch --tags を実行）" >&2; return 1; }
    RELEASED_API="$(git -C "$ROOT" show "$tag:Sources/NativePlugins.swift" | number_in 'static let apiVersion')"
    RELEASED_HOST="$(git -C "$ROOT" show "$tag:Sources/HostAPI.swift" | number_in 'static let version: Int32')"
    RELEASED_TAG="$tag"
    [ -n "$RELEASED_API" ] && [ -n "$RELEASED_HOST" ] || { echo "$tag の apiVersion と hostAPI を読めません" >&2; return 1; }
}

field() { plutil -extract "$2" raw -o - "$1" 2>/dev/null || true; }

check_release_order() {
    local manifest id abi api host bad=0
    released_versions || return 1
    for manifest in "$@"; do
        id="$(basename "$(dirname "$manifest")")"
        abi="$(field "$manifest" abi)"
        api="$(field "$manifest" apiVersion)"
        host="$(field "$manifest" hostAPI)"
        if [ "$abi" = c ]; then
            [ "${host:-1}" -le "$RELEASED_HOST" ] || { echo "$id は hostAPI $host が必要ですが、公開中の本体 $RELEASED_TAG は $RELEASED_HOST です" >&2; bad=1; }
        elif [ -n "$api" ]; then
            [ "$api" = "$RELEASED_API" ] || { echo "$id は apiVersion $api ですが、公開中の本体 $RELEASED_TAG は $RELEASED_API です" >&2; bad=1; }
        fi
    done
    [ "$bad" = 0 ] || echo "本体を GitHub Releases に出してから公開してください" >&2
    return "$bad"
}

put_plugin() {
    local manifest="$1" dir id file asset
    dir="$(dirname "$manifest")"
    id="$(basename "$dir")"
    [ -f "$dir/plugin.sig" ] || { echo "$id/plugin.sig がありません" >&2; exit 1; }
    for file in $(plutil -extract files json -o - "$manifest" 2>/dev/null | tr -d '[]"\\' | tr ',' ' '); do
        [ -f "$dir/$file" ] || { echo "$id/$file がありません" >&2; exit 1; }
        r2_put "plugins/$id/$file" "$dir/$file"
    done
    if [ -d "$dir/assets" ]; then
        for asset in "$dir"/assets/*; do [ -f "$asset" ] && r2_put "plugins/$id/assets/$(basename "$asset")" "$asset"; done
    fi
    r2_put "plugins/$id/plugin.json" "$manifest" no-cache
    r2_put "plugins/$id/plugin.sig" "$dir/plugin.sig" no-cache
}

put_catalog() {
    local name
    for name in index.meta.json index.meta.sig index.json index.sig; do R2_FORCE=1 r2_put "plugins/$name" "$WORK/catalog/$name" no-cache; done
}

if [ -n "$ONLY" ]; then
    manifest="$PLUGINS/$ONLY/plugin.json"
    [ -f "$manifest" ] || { echo "plugins/$ONLY/plugin.json がありません" >&2; exit 1; }
    if [ "$(field "$manifest" abi)" != c ] && grep -q '"plugin.dylib"' "$manifest"; then
        echo "--only で公開できるのは JS と C API のプラグインだけです（$ONLY は本体の版に合わせて全体で公開します）" >&2
        exit 1
    fi
    check_release_order "$manifest" || exit 1
    fetch_catalog || exit 1
    swift "$ROOT/tools/manifest.swift" --catalog "$ROOT" "$WORK/published" "$ONLY" "$WORK/catalog"
    PLUGINS_SOURCE="$PUBLISHED_URL" swift "$ROOT/tools/release-check.swift" "$ROOT" --local --no-dmg --only "$ONLY" || { echo "配布チェックが失敗したため公開を止めました" >&2; exit 1; }
    put_plugin "$manifest"
    put_catalog
    echo "$ONLY だけを公開しました（$R2_UPLOADED 個のファイル）"
    exit 0
fi

[ "${FLARESTACK_FORCE_PUBLISH:-}" = 1 ] || check_release_order "$PLUGINS"/*/plugin.json || exit 1

check_released_host() {
    local tag host worktree
    tag="$(git -C "$ROOT" describe --tags --abbrev=0 --match 'FlareStackIDE_v*' 2>/dev/null)" || { echo "リリースのタグがありません" >&2; return 1; }
    host="$ROOT/build/compat-host/$tag"
    if [ ! -x "$host" ]; then
        worktree="$(mktemp -d)/src"
        git -C "$ROOT" worktree add --detach "$worktree" "$tag" >/dev/null 2>&1 || { echo "$tag を取り出せません" >&2; return 1; }
        mkdir -p "$(dirname "$host")"
        swiftc -target arm64-apple-macos13 -O -wmo -enable-testing -module-name FlareStackIDE -emit-executable \
            "$worktree"/Sources/*.swift -o "$host" -Xlinker -export_dynamic >/dev/null 2>&1 || { git -C "$ROOT" worktree remove --force "$worktree"; echo "$tag の本体をコンパイルできません" >&2; return 1; }
        git -C "$ROOT" worktree remove --force "$worktree"
    fi
    "$ROOT/tools/abi-compat.sh" "$host" "$PLUGINS" | grep -v '^✓' || return 1
}
[ "${FLARESTACK_FORCE_PUBLISH:-}" = 1 ] || check_released_host || { echo "公開中の本体で読み込めないプラグインがあります。本体を先にリリースしてください" >&2; exit 1; }

check_current_abi() {
    local api manifest id found stale=0
    api="$(grep -o 'static let apiVersion = [0-9]*' "$ROOT/Sources/NativePlugins.swift" | grep -o '[0-9]*$')"
    for manifest in "$PLUGINS"/*/plugin.json; do
        grep -q '"abi": *"c"' "$manifest" && continue
        found="$(grep -o '"apiVersion": *[0-9]*' "$manifest" | grep -o '[0-9]*$' || true)"
        [ -z "$found" ] && continue
        id="$(basename "$(dirname "$manifest")")"
        [ "$found" = "$api" ] || { echo "$id の apiVersion が $found です（今の本体は $api）。古い型番のプラグインは公開しません" >&2; stale=1; }
    done
    return "$stale"
}
check_current_abi || { echo "./build.sh でプラグインを作り直してから公開してください" >&2; exit 1; }

fetch_catalog || exit 1
swift "$ROOT/tools/manifest.swift" --catalog "$ROOT" "$WORK/published" --all "$WORK/catalog"
for manifest in "$PLUGINS"/*/plugin.json; do
    if grep -q "\"id\": \"$(basename "$(dirname "$manifest")")\"" "$PLUGINS/index.json"; then put_plugin "$manifest"; fi
done
[ -n "${R2_DRY_RUN:-}" ] || cp "$WORK"/catalog/index* "$PLUGINS/"
put_catalog
[ -f "$PLUGINS/themes.json" ] && r2_put "plugins/themes.json" "$PLUGINS/themes.json" no-cache
echo "$R2_UPLOADED 個のファイルを $R2_BUCKET/plugins/ に上げました（変わっていない $R2_SKIPPED 個は飛ばした）"
