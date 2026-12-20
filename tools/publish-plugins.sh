#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/r2.sh"

PLUGINS="$ROOT/plugins"
[ -f "$PLUGINS/index.json" ] && [ -f "$PLUGINS/index.sig" ] || { echo "plugins/index.json か index.sig がありません（./build.sh を先に実行）" >&2; exit 1; }

[ "${FLARESTACK_SKIP_PREFLIGHT:-}" = 1 ] || "$ROOT/tools/preflight.sh" || { echo "preflight が失敗したため公開を止めました（FLARESTACK_SKIP_PREFLIGHT=1 で飛ばせる）" >&2; exit 1; }

check_release_order() {
    local local_api remote_api version tag
    local_api="$(grep -o 'static let apiVersion = [0-9]*' "$ROOT/Sources/NativePlugins.swift" | grep -o '[0-9]*$')"
    remote_api="$(curl -fsS --max-time 15 "https://flarestackide.infinc.workers.dev/plugins/index.json" | grep -o '"apiVersion": *[0-9]*' | grep -o '[0-9]*$' | sort -n | tail -1)" \
        || { echo "公開中の index.json を取得できません（FLARESTACK_FORCE_PUBLISH=1 で確認を飛ばせる）" >&2; return 1; }
    [ -z "$remote_api" ] || [ "$local_api" -le "$remote_api" ] && return 0
    version="$(tr -d '[:space:]' < "$ROOT/VERSION")"
    tag="$(curl -fsS --max-time 15 "https://api.github.com/repos/infinc/FlareStackIDE/releases/latest" | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4)" || tag=""
    case "$tag" in
        *"_$version"|"$version") return 0 ;;
    esac
    echo "apiVersion が $remote_api → $local_api に上がっていますが、GitHub Releases の最新は ${tag:-（取得できない）} で $version ではありません。" >&2
    echo "本体 $version をリリースしてから公開してください（今公開すると、今の本体の利用者の Swift プラグインが全て止まる）。" >&2
    return 1
}
[ "${FLARESTACK_FORCE_PUBLISH:-}" = 1 ] || check_release_order || exit 1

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

for manifest in "$PLUGINS"/*/plugin.json; do
    dir="$(dirname "$manifest")"
    id="$(basename "$dir")"
    [ -f "$dir/plugin.sig" ] || { echo "$id/plugin.sig がありません" >&2; exit 1; }
    for file in $(plutil -extract files json -o - "$manifest" 2>/dev/null | tr -d '[]"' | tr ',' ' '); do
        [ -f "$dir/$file" ] || { echo "$id/$file がありません" >&2; exit 1; }
        r2_put "plugins/$id/$file" "$dir/$file"
    done
    if [ -d "$dir/assets" ]; then
        for asset in "$dir"/assets/*; do [ -f "$asset" ] && r2_put "plugins/$id/assets/$(basename "$asset")" "$asset"; done
    fi
    r2_put "plugins/$id/plugin.json" "$manifest" no-cache
    r2_put "plugins/$id/plugin.sig" "$dir/plugin.sig" no-cache
done

[ -f "$PLUGINS/index.meta.json" ] && r2_put "plugins/index.meta.json" "$PLUGINS/index.meta.json" no-cache
[ -f "$PLUGINS/index.meta.sig" ] && r2_put "plugins/index.meta.sig" "$PLUGINS/index.meta.sig" no-cache
r2_put "plugins/index.json" "$PLUGINS/index.json" no-cache
r2_put "plugins/index.sig" "$PLUGINS/index.sig" no-cache
[ -f "$PLUGINS/themes.json" ] && r2_put "plugins/themes.json" "$PLUGINS/themes.json" no-cache
echo "$R2_UPLOADED 個のファイルを $R2_BUCKET/plugins/ に上げました（変わっていない $R2_SKIPPED 個は飛ばした）"
