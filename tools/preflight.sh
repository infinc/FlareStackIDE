#!/bin/bash
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
failed=()
step() {
    local name="$1"; shift
    echo "▶ $name"
    if "$@"; then echo "✓ $name"; else failed+=("$name"); echo "✗ $name"; fi
}
step "単体テスト (test.sh)" ./test.sh
step "英訳の確認 (l10n-check)" swift tools/l10n-check.swift .
step "配布チェック (release-check --local)" ./tools/release-check.sh --local
echo "▶ 互換マトリクス（参考。✗ は公開順の確認用）"
./tools/compat-matrix.sh | tail -n 3
app=""
for candidate in "$ROOT/build/arm64/FlareStackIDE.app" "$ROOT/build/FlareStackIDE.app"; do
    [ -x "$candidate/Contents/MacOS/FlareStackIDE" ] && { app="$candidate"; break; }
done
if [ -n "$app" ]; then
    step "プラグインの読み込み (--self-test)" "$app/Contents/MacOS/FlareStackIDE" --self-test plugins
else
    failed+=("--self-test（build/…/FlareStackIDE.app がない。./build.sh を先に実行）")
    echo "✗ --self-test: アプリがない"
fi
if [ "${#failed[@]}" -eq 0 ]; then echo "preflight: すべて通りました"; exit 0; fi
echo "preflight: 失敗 ${#failed[@]} 件"
printf '  - %s\n' "${failed[@]}"
exit 1
