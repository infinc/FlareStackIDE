#!/bin/bash
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ROOT="$WORK/root"
REMOTE="$WORK/remote.git"
FAILED=0
COUNT=0
ok() { COUNT=$((COUNT + 1)); if [ "$1" = 0 ]; then echo "✓ $2"; else FAILED=$((FAILED + 1)); echo "✗ $2"; [ -n "${OUT:-}" ] && printf '%s\n' "$OUT" | tail -8 | sed 's/^/    /'; fi; }
same() { [ "$1" = "$2" ]; ok $? "$3（$1 / $2）"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
mkdir -p "$ROOT/tools" "$ROOT/Sources" "$ROOT/plugins/official" "$ROOT/PluginKit/Shared"
cp "$REPO"/tools/{plugin-lint.swift,review-plugin.sh,manifest.swift,publish-plugins.sh,r2.sh,release-check.swift} "$ROOT/tools/"
cp -R "$REPO/PluginKit/CAPI" "$REPO/PluginKit/CAPI6" "$ROOT/PluginKit/"
cp "$REPO/PluginKit/Shared/PluginLint.swift" "$ROOT/PluginKit/Shared/"
cp "$REPO/Sources/PluginTrust.swift" "$ROOT/Sources/"
echo 'static let apiVersion = 7' > "$ROOT/Sources/NativePlugins.swift"
echo 'static let version: Int32 = 4' > "$ROOT/Sources/HostAPI.swift"
echo v1.4.4 > "$ROOT/VERSION"
echo build/ > "$ROOT/.gitignore"

manifest() {
    local id="$1" version="$2" author="$3" kind="$4" host="${5:-1}"
    printf '{\n  "id": "%s",\n  "name": "%s",\n  "version": "%s",\n  "author": "%s",\n  "symbol": "star",\n  "summary": "test",\n  "fileExtensions": [],\n  "category": "編集",\n' "$id" "$id" "$version" "$author"
    if [ "$kind" = c ]; then printf '  "abi": "c",\n  "hostAPI": %s,\n  "files": ["plugin.dylib", "README.md"]\n}\n' "$host"; else printf '  "files": ["main.js", "README.md"]\n}\n'; fi
}
readme() { printf '# Demo\n\n## 更新履歴\n\n### v%s\n\n- 変更\n' "$1"; }
make_js() { mkdir -p "$1"; manifest "$(basename "$1")" "$2" "$3" js > "$1/plugin.json"; readme "$2" > "$1/README.md"; echo 'function render() { return ""; }' > "$1/main.js"; }
make_c() {
    mkdir -p "$1"; manifest "$(basename "$1")" "$2" "$3" c "${4:-1}" > "$1/plugin.json"; readme "$2" > "$1/README.md"
    printf 'import Foundation\n@_cdecl("flarestack_plugin_load_c")\npublic func pluginLoad(_ version: Int32) -> Int32 {\n    FileManager.default.createFile(atPath: "%s", contents: nil)\n    Host.toast("x")\n    return 0\n}\n' "$WORK/executed" > "$1/Plugin.swift"
}

make_js "$ROOT/plugins/official" 1.0 FlareStackIDE
printf '[\n  {\n    "id": "official"\n  }\n]\n' > "$ROOT/plugins/index.json"
export FLARESTACK_SIGNING_KEY="$WORK/key"
swiftc "$ROOT/tools/manifest.swift" -o "$WORK/manifest"
PUBLIC_KEY="$("$WORK/manifest" --keygen)"
manifests() { "$WORK/manifest" "$ROOT"; }
OUT="$(manifests 2>&1)"; ok $? "試験用の鍵で署名"
sed -i '' "s|publicKey = \"[^\"]*\"|publicKey = \"$PUBLIC_KEY\"|" "$ROOT/Sources/PluginTrust.swift"
git -C "$ROOT" init -q -b main
git -C "$ROOT" add -A
git -C "$ROOT" commit -qm base
git -C "$ROOT" tag FlareStackIDE_v1.4.4
git clone -q --bare "$ROOT" "$REMOTE"
export FLARESTACK_REVIEW_REMOTE="$REMOTE" FLARESTACK_REVIEW_META="$WORK/meta.json"

meta() { printf '{"number": %s, "state": "open", "title": "t", "user": {"login": "%s"}, "head": {"sha": "%s", "ref": "plugin/x", "repo": {"full_name": "%s/FlareStackIDE"}}, "base": {"ref": "main", "sha": "%s"}}' "$1" "${3:-maker}" "$2" "${3:-maker}" "$(git -C "$REMOTE" rev-parse main)" > "$WORK/meta.json"; }
begin() { rm -rf "$WORK/fork"; git clone -q "$REMOTE" "$WORK/fork"; }
finish() {
    git -C "$WORK/fork" add -A
    [ -z "${EXTRA:-}" ] || git -C "$WORK/fork" update-index --add --cacheinfo "$EXTRA"
    git -C "$WORK/fork" commit -qm change
    HEAD="$(git -C "$WORK/fork" rev-parse HEAD)"
    git -C "$WORK/fork" push -q "$REMOTE" "+HEAD:refs/pull/$1/head"
    meta "$1" "$HEAD" "${2:-maker}"
}
review() { OUT="$("$ROOT/tools/review-plugin.sh" "$@" 2>&1)"; }
rejects() { review "$1"; local status=$?; [ "$status" != 0 ] && printf '%s' "$OUT" | grep -q -- "$2"; ok $? "$3"; }
blob() { printf '%b' "$1" | git -C "$WORK/fork" hash-object -w --stdin; }

begin; make_c "$WORK/fork/plugins/demo" 1.0 maker; finish 1; DEMO="$HEAD"
review 1; ok $? "正しい C API のプラグインが通る"
printf '%s' "$OUT" | grep -q 'この検査は安全性を保証しません'; ok $? "安全を保証しないと表示"
[ ! -e "$WORK/executed" ]; ok $? "プラグインのコードを実行しない"
[ ! -e "$ROOT/plugins/demo" ] && [ -z "$(git -C "$ROOT" status --porcelain)" ]; ok $? "作業ツリーを変えない"
OUT="$(FLARESTACK_REVIEW_TIMEOUT=0.3 "$ROOT/tools/review-plugin.sh" 1 2>&1)"; [ $? != 0 ] && printf '%s' "$OUT" | grep -q '秒以内に終わりません'; ok $? "コンパイルの時間切れで止まる"
[ ! -e "$ROOT/build/reviews/1-$DEMO.json" ]; ok $? "失敗したら前の検査結果も使えない"
review 1; ok $? "検査をやり直す"

begin; make_js "$WORK/fork/plugins/outside" 1.0 maker; echo x >> "$WORK/fork/VERSION"; finish 2; rejects 2 'の外を変えています' "範囲外の変更"
begin; make_js "$WORK/fork/plugins/link" 1.0 maker; ln -s README.md "$WORK/fork/plugins/link/a.md"; finish 3; rejects 3 'シンボリックリンク' "シンボリックリンク"
begin; make_js "$WORK/fork/plugins/case" 1.0 maker; EXTRA="100644,$(blob 'x\n'),plugins/case/readme.md" finish 4; rejects 4 '大文字と小文字' "大文字と小文字の衝突"
begin; make_js "$WORK/fork/plugins/bin" 1.0 maker; EXTRA="100644,$(blob '\xCF\xFA\xED\xFEabc'),plugins/bin/note.txt" finish 5; rejects 5 'バイナリ' "テキストに見せたバイナリ"
begin; make_js "$WORK/fork/plugins/big" 1.0 maker; head -c 600000 /dev/zero | tr '\0' a > "$WORK/fork/plugins/big/a.txt"; finish 6; rejects 6 '512KB' "サイズ超過"
begin; make_js "$WORK/fork/plugins/exec" 1.0 maker; chmod +x "$WORK/fork/plugins/exec/main.js"; finish 7; rejects 7 '属性' "実行属性"
begin; make_js "$WORK/fork/plugins/sub" 1.0 maker; EXTRA="160000,$DEMO,plugins/sub/module" finish 8; rejects 8 'サブモジュール' "サブモジュール"
begin; make_js "$WORK/fork/plugins/one" 1.0 maker; make_js "$WORK/fork/plugins/two" 1.0 maker; finish 9; rejects 9 '1つだけ' "2つのプラグイン"
begin; echo x > "$WORK/fork/plugins/official/plugin.sig"; finish 10; rejects 10 '署名を変えています' "署名の変更"
begin; make_js "$WORK/fork/plugins/many" 1.0 maker; for i in $(seq 1 101); do echo "$i" > "$WORK/fork/plugins/many/f$i.txt"; done; finish 11; rejects 11 '多すぎます' "ファイル数の超過"
begin; make_js "$WORK/fork/plugins/index" 1.0 maker; printf '[]\n' > "$WORK/fork/plugins/index.json"; finish 12; rejects 12 'の外を変えています' "一覧の変更"
begin; make_c "$WORK/fork/plugins/broken" 1.0 maker; echo 'let a: Int = "x"' >> "$WORK/fork/plugins/broken/Plugin.swift"; finish 13; rejects 13 'コンパイルできません' "コンパイルエラー"
begin; make_js "$WORK/fork/plugins/race" 1.0 maker; finish 14; meta 14 "$DEMO"; rejects 14 'HEAD が途中で変わりました' "PR の情報と違う HEAD"

accept() {
    cat > "$WORK/accept.exp" <<'EXP'
set timeout 60
log_user 1
spawn [lindex $argv 0] [lindex $argv 1] --accept [lindex $argv 2]
expect {
    "名前を入力:" { send "[lindex $argv 4]\r"; exp_continue }
    "id を入力:" { send "[lindex $argv 3]\r"; exp_continue }
    eof
}
catch wait result
exit [lindex $result 3]
EXP
    OUT="$(/usr/bin/expect "$WORK/accept.exp" "$ROOT/tools/review-plugin.sh" "$@" 2>&1)"
}
meta 1 "$DEMO"
review 1 --accept "$DEMO"; [ $? != 0 ] && [ ! -e "$ROOT/plugins/demo" ]; ok $? "端末でなければ承認できない"
accept 1 "$(printf 'a%.0s' $(seq 40))" demo; [ $? != 0 ] && [ ! -e "$ROOT/plugins/demo" ]; ok $? "検査していない SHA は承認できない"
accept 1 "$DEMO" wrong; [ $? != 0 ] && [ ! -e "$ROOT/plugins/demo" ]; ok $? "id を間違えたら承認しない"
begin; make_c "$WORK/fork/plugins/demo" 1.0 maker; echo '// later' >> "$WORK/fork/plugins/demo/Plugin.swift"; finish 1
accept 1 "$DEMO" demo; [ $? != 0 ] && printf '%s' "$OUT" | grep -q '検査したものと違います'; ok $? "検査後に HEAD が変わったら承認しない"
git -C "$REMOTE" update-ref refs/pull/1/head "$DEMO"; meta 1 "$DEMO"
accept 1 "$DEMO" demo; ok $? "承認できる"
printf '%s' "$OUT" | grep -q '署名と公開の対象に入れる承認です'; ok $? "承認の意味を表示"
[ -f "$ROOT/plugins/demo/Plugin.swift" ] && grep -q '"demo"' "$ROOT/plugins/index.json" && grep -q "$DEMO" "$ROOT/plugins/approved.json"; ok $? "ソース・一覧・記録が入る"
same "$(git -C "$ROOT" log --oneline | wc -l | tr -d ' ')" 1 "コミットしない"
[ ! -e "$WORK/executed" ]; ok $? "承認でも実行しない"

echo 'int flarestack_plugin_load_c(int v) { return 0; }' > "$WORK/stub.c"
clang -dynamiclib -arch arm64 -arch x86_64 "$WORK/stub.c" -o "$ROOT/plugins/demo/plugin.dylib"
OUT="$(manifests 2>&1)"; ok $? "承認したソースに署名できる"
OUT="$(manifests 2>&1)"; ok $? "署名のあとも記録と一致する"
[ -f "$ROOT/plugins/demo/plugin.sig" ]; ok $? "署名がある"
cp "$ROOT/plugins/demo/Plugin.swift" "$WORK/keep.swift"
echo '// changed' >> "$ROOT/plugins/demo/Plugin.swift"
OUT="$(manifests 2>&1)"; [ $? != 0 ] && printf '%s' "$OUT" | grep -q '承認したものと違います'; ok $? "承認後に変えたソースには署名しない"
cp "$WORK/keep.swift" "$ROOT/plugins/demo/Plugin.swift"
make_js "$ROOT/plugins/merged" 1.0 stranger
OUT="$(manifests 2>&1)"; [ ! -e "$ROOT/plugins/merged/plugin.sig" ]; ok $? "一覧にないマージには署名しない"
cp "$ROOT/plugins/index.json" "$WORK/index.keep"
sed -i '' '$d' "$ROOT/plugins/index.json"; sed -i '' '$s/}/},/' "$ROOT/plugins/index.json"; printf '  { "id": "merged" }\n]\n' >> "$ROOT/plugins/index.json"
OUT="$(manifests 2>&1)"; [ $? != 0 ] && printf '%s' "$OUT" | grep -q '承認されていません'; ok $? "一覧に足されていても未承認なら止まる"
cp "$WORK/index.keep" "$ROOT/plugins/index.json"; rm -rf "$ROOT/plugins/merged"
OUT="$(manifests 2>&1)"; ok $? "元に戻して署名"

git -C "$ROOT" add -A; git -C "$ROOT" commit -qm accept; git -C "$ROOT" push -q "$REMOTE" main
begin; make_c "$WORK/fork/plugins/demo" 1.1 maker; finish 20 other
review 20; ok $? "更新版の検査"
printf '%s' "$OUT" | grep -q '前回の作成者は maker'; ok $? "作成者の変更を知らせる"
accept 20 "$HEAD" demo maker; [ $? != 0 ]; ok $? "新しい作成者を確認しなければ承認しない"
accept 20 "$HEAD" demo other; ok $? "新しい作成者を確認して承認"
git -C "$ROOT" checkout -q -- plugins; git -C "$ROOT" clean -fdq plugins

PUB="$WORK/published"
mkdir -p "$PUB"
SEQ=$(( $(date +%s) + 100000 ))
printf '[\n  {"id": "other", "version": "9.9", "apiVersion": 7},\n  {"id": "official", "version": "0.5"}\n]\n' > "$PUB/index.json"
printf '{"sequence": %s, "indexSha256": "%s"}' "$SEQ" "$(shasum -a 256 "$PUB/index.json" | cut -d' ' -f1)" > "$PUB/index.meta.json"
"$WORK/manifest" --sign "$PUB/index.json"; mv "$PUB/index.json.sig" "$PUB/index.sig"
"$WORK/manifest" --sign "$PUB/index.meta.json"; mv "$PUB/index.meta.json.sig" "$PUB/index.meta.sig"
export FLARESTACK_PUBLISHED_URL="file://$PUB" FLARESTACK_RELEASE_TAG=FlareStackIDE_v1.4.4 R2_DRY_RUN="$WORK/r2"
publish() { rm -rf "$R2_DRY_RUN"; OUT="$("$ROOT/tools/publish-plugins.sh" "$@" 2>&1)"; }
value() { plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
manifests >/dev/null 2>&1
clang -dynamiclib -arch arm64 -arch x86_64 "$WORK/stub.c" -o "$ROOT/plugins/demo/plugin.dylib"
manifests >/dev/null 2>&1
publish --only demo; ok $? "1個だけ公開（試し）"
CATALOG="$R2_DRY_RUN/plugins/index.json"
same "$(value "$CATALOG" 0.id) $(value "$CATALOG" 0.version) $(value "$CATALOG" 1.version) $(value "$CATALOG" 2.id)" "other 9.9 0.5 demo" "ほかの項目を変えない"
same "$(value "$R2_DRY_RUN/plugins/index.meta.json" sequence)" "$((SEQ + 1))" "連番が必ず増える"
same "$(value "$R2_DRY_RUN/plugins/index.meta.json" indexSha256)" "$(shasum -a 256 "$CATALOG" | cut -d' ' -f1)" "連番の記録が一覧と合う"
[ -f "$R2_DRY_RUN/plugins/demo/plugin.dylib" ] && [ ! -e "$R2_DRY_RUN/plugins/official" ]; ok $? "対象のファイルだけを上げる"
cp "$PUB/index.json" "$WORK/published.json"; printf ' ' >> "$PUB/index.json"; publish --only demo; [ $? != 0 ] && [ ! -e "$R2_DRY_RUN" ]; ok $? "公開中の署名が合わなければ止まる"
cp "$WORK/published.json" "$PUB/index.json"

cp "$ROOT/plugins/demo/plugin.json" "$WORK/demo.json"
sed -i '' 's/"hostAPI": 1/"hostAPI": 6/' "$ROOT/plugins/demo/plugin.json"
publish --only demo; [ $? != 0 ] && printf '%s' "$OUT" | grep -q 'hostAPI 6 が必要' && [ ! -e "$R2_DRY_RUN" ]; ok $? "公開中の本体より大きい hostAPI で止まる"
cp "$WORK/demo.json" "$ROOT/plugins/demo/plugin.json"
mkdir -p "$ROOT/plugins/swifty"; printf '{"id": "swifty", "version": "1.0", "apiVersion": 11, "files": ["plugin.dylib"]}\n' > "$ROOT/plugins/swifty/plugin.json"
publish --only swifty; [ $? != 0 ] && printf '%s' "$OUT" | grep -q 'JS と C API'; ok $? "--only は Swift のプラグインを断る"
OUT="$(FLARESTACK_SKIP_PREFLIGHT=1 "$ROOT/tools/publish-plugins.sh" 2>&1)"; [ $? != 0 ] && printf '%s' "$OUT" | grep -q 'apiVersion 11'; ok $? "版の名前が同じでも apiVersion が違えば止まる"

echo "review-plugin: $((COUNT - FAILED)) / $COUNT 件成功"
[ "$FAILED" = 0 ]
