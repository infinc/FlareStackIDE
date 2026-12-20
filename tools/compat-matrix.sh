#!/bin/bash
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COUNT="${1:-3}"
tags=()
while IFS= read -r tag; do tags+=("$tag"); done < <(git -C "$ROOT" tag --list 'FlareStackIDE_v*' --sort=-v:refname | head -n "$COUNT")
[ "${#tags[@]}" -gt 0 ] || { echo "リリースのタグがありません" >&2; exit 1; }
api_of() { git -C "$ROOT" show "$1:Sources/NativePlugins.swift" 2>/dev/null | grep -o 'static let apiVersion = [0-9]*' | grep -o '[0-9]*$' | head -1; }
host_of() { git -C "$ROOT" show "$1:Sources/HostAPI.swift" 2>/dev/null | grep -o 'static let version: Int32 = [0-9]*' | grep -o '[0-9]*$' | head -1; }
field() { grep -o "\"$2\": *\"\\?[a-z0-9]*" "$1" | head -1 | sed 's/.*: *"\{0,1\}//'; }
printf '%-26s' "plugin"
for tag in "${tags[@]}"; do printf '%-10s' "${tag#FlareStackIDE_}"; done
printf '%-10s\n' "今の版"
printf '%-26s' ""
for tag in "${tags[@]}"; do printf '%-10s' "api$(api_of "$tag") h$(host_of "$tag")"; done
printf '%-10s\n' "api$(grep -o 'static let apiVersion = [0-9]*' "$ROOT/Sources/NativePlugins.swift" | grep -o '[0-9]*$') h$(grep -o 'static let version: Int32 = [0-9]*' "$ROOT/Sources/HostAPI.swift" | grep -o '[0-9]*$')"
unsupported=0
for json in "$ROOT"/plugins/*/plugin.json; do
    id="$(basename "$(dirname "$json")")"
    abi="$(field "$json" abi)"
    need_api="$(field "$json" apiVersion)"
    need_host="$(field "$json" hostAPI)"
    printf '%-26s' "$id"
    for tag in "${tags[@]}" HEAD; do
        if [ "$tag" = HEAD ]; then
            api="$(grep -o 'static let apiVersion = [0-9]*' "$ROOT/Sources/NativePlugins.swift" | grep -o '[0-9]*$')"
            host="$(grep -o 'static let version: Int32 = [0-9]*' "$ROOT/Sources/HostAPI.swift" | grep -o '[0-9]*$')"
        else
            api="$(api_of "$tag")"; host="$(host_of "$tag")"
        fi
        if [ "$abi" != c ] && ! grep -q '"plugin.dylib"' "$json"; then mark="✓"
        elif [ "$abi" = c ]; then
            if [ -n "$host" ] && [ "${need_host:-1}" -le "$host" ]; then mark="✓"; else mark="✗"; fi
        else
            if [ -n "$api" ] && [ "${need_api:-0}" = "$api" ]; then mark="✓"; else mark="✗"; fi
        fi
        [ "$mark" = "✗" ] && unsupported=$((unsupported + 1))
        printf '%-10s' "$mark"
    done
    printf '\n'
done
echo "対応しない組み合わせ: $unsupported（新しい本体を要求するのは公開順の注意点。古い本体でも ✗ になるのは「最新版にアップデートしてください」の対象）"
