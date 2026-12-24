#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
unset LC_ALL
export LC_COLLATE=C
NAME="FlareStackIDE"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BASE_VERSION="${VERSION#v}"
VERSION="$BASE_VERSION${VERSION_SUFFIX:-}"
ARCH="${TARGET_ARCH:-arm64}"
ARCHS="${PLUGIN_ARCHS:-arm64 x86_64}"
read -r -a ARCH_LIST <<< "$ARCHS"
case "$ARCH" in arm64|x86_64) ;; *) echo "TARGET_ARCH は arm64 か x86_64: $ARCH" >&2; exit 1 ;; esac
[[ " $ARCHS " == *" $ARCH "* ]] || { echo "PLUGIN_ARCHS に $ARCH がありません: $ARCHS" >&2; exit 1; }
APP="$ROOT/build/$ARCH/$NAME.app"
ICONSET="$ROOT/build/AppIcon.iconset"
STEPS=$(( $([ -n "${NO_DMG:-}" ] && echo 6 || echo 7) + ${#ARCH_LIST[@]} ))
STEP=0

progress() {
    STEP=$((STEP + 1))
    local width=30 filled=$((STEP * 30 / STEPS))
    local bar
    bar="$(printf '%*s' "$filled" '' | tr ' ' '#')$(printf '%*s' $((width - filled)) '' | tr ' ' '-')"
    printf '\r\033[K[%s] %3d%% %s' "$bar" $((STEP * 100 / STEPS)) "$1"
    [ "$STEP" -eq "$STEPS" ] && printf '\n'
    return 0
}

trap 'printf "\n"' ERR

progress "準備"
rm -rf "$ICONSET" "$ROOT/build/$NAME.app" "$ROOT/build/module/$NAME.swiftmodule"
mkdir -p "$ICONSET"

progress "コンパイル中 (swiftc, $ARCH)"
MODULE="$ROOT/build/module/$ARCH"
rm -rf "$APP" "$MODULE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$MODULE"
swiftc -no-color-diagnostics -target "$ARCH-apple-macos13" -O -wmo -enable-testing -module-name "$NAME" -emit-executable \
    -emit-module-path "$MODULE/$NAME.swiftmodule" "$ROOT"/Sources/*.swift \
    -o "$APP/Contents/MacOS/$NAME" -Xlinker -export_dynamic

for arch in "${ARCH_LIST[@]}"; do
    [ "$arch" = "$ARCH" ] && continue
    progress "プラグイン用の swiftmodule ($arch)"
    MODULE="$ROOT/build/module/$arch"
    rm -rf "$MODULE"
    mkdir -p "$MODULE"
    swiftc -no-color-diagnostics -target "$arch-apple-macos13" -O -wmo -enable-testing -module-name "$NAME" -emit-module \
        -emit-module-path "$MODULE/$NAME.swiftmodule" "$ROOT"/Sources/*.swift
done

SERVICE="$APP/Contents/XPCServices/FlareStackPluginHost.xpc/Contents"
mkdir -p "$SERVICE/MacOS"
swiftc -target "$ARCH-apple-macos13" -O -wmo -module-name FlareStackPluginHost "$ROOT"/Worker/*.swift -o "$SERVICE/MacOS/FlareStackPluginHost"
cat > "$SERVICE/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.flarestackide.app.PluginHost</string>
    <key>CFBundleName</key><string>FlareStackPluginHost</string>
    <key>CFBundleExecutable</key><string>FlareStackPluginHost</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>XPCService</key>
    <dict>
        <key>ServiceType</key><string>Application</string>
    </dict>
</dict>
</plist>
PLIST

progress "プラグインのコンパイル (plugins/*/plugin.dylib)"
STAMPS="$ROOT/build/plugin-stamps"
OBJS="$ROOT/build/plugin-objs"
mkdir -p "$STAMPS"
MODULES=()
for arch in "${ARCH_LIST[@]}"; do MODULES+=("$ROOT/build/module/$arch/$NAME.swiftmodule"); done
without_compat_warning() {
    local log status=0
    log="$(mktemp)"
    "$@" 2>"$log" || status=$?
    grep -v "libswiftCompatibilityPacks.a': fat file missing arch" "$log" >&2 || true
    rm -f "$log"
    return "$status"
}
copy_kit() { cmp -s "$1" "$2" || cp "$1" "$2"; }
copy_kit "$ROOT/PluginKit/CAPI/FlareStackHost.swift" "$ROOT/plugins/plugin-dev/FlareStackHost.swift.txt"
copy_kit "$ROOT/PluginKit/CAPI6/FlareStackHost6.swift" "$ROOT/plugins/plugin-dev/FlareStackHost6.swift.txt"
for dir in "$ROOT"/plugins/*/; do
    sources=("$dir"*.swift)
    [ -e "${sources[0]}" ] || continue
    for extra in "$dir"Toolchain/*.swift "$dir"Views/*.swift; do [ -e "$extra" ] && sources+=("$extra"); done
    id="$(basename "$dir")"
    ckit=("$ROOT"/PluginKit/CAPI/*.swift)
    host="$(grep -o '"hostAPI": *[0-9]*' "$dir/plugin.json" 2>/dev/null | grep -o '[0-9]*$' || true)"
    [ "${host:-0}" -ge 6 ] && ckit+=("$ROOT"/PluginKit/CAPI6/*.swift)
    if grep -q '"abi": *"c"' "$dir/plugin.json" 2>/dev/null; then
        stamp="$( { printf '%s' "$ARCHS"; cat "${sources[@]}" "${ckit[@]}"; } | shasum -a 256 | cut -d' ' -f1)"
    else
        stamp="$( { printf '%s' "$ARCHS"; cat "${sources[@]}" "$ROOT"/PluginKit/*.swift "${MODULES[@]}"; } | shasum -a 256 | cut -d' ' -f1)"
    fi
    if [ -f "$dir/plugin.dylib" ] && [ "$(cat "$STAMPS/$id" 2>/dev/null)" = "$stamp" ]; then continue; fi
    slices=()
    for arch in "${ARCH_LIST[@]}"; do
        out="$OBJS/$arch/$id.dylib"
        mkdir -p "$OBJS/$arch"
        if grep -q '"abi": *"c"' "$dir/plugin.json" 2>/dev/null; then
            without_compat_warning swiftc -target "$arch-apple-macos13" -O -wmo -emit-library -module-name "FSPlugin_${id//-/_}" \
                "${sources[@]}" "${ckit[@]}" -o "$out"
        else
            without_compat_warning swiftc -target "$arch-apple-macos13" -O -wmo -emit-library -module-name "FSPlugin_${id//-/_}" -I "$ROOT/build/module/$arch" \
                "${sources[@]}" "$ROOT"/PluginKit/*.swift -o "$out" -Xlinker -undefined -Xlinker dynamic_lookup
        fi
        slices+=("$out")
    done
    lipo -create "${slices[@]}" -output "$dir/plugin.dylib"
    printf '%s' "$stamp" > "$STAMPS/$id"
done
for dir in "$ROOT"/plugins/*/; do
    workers=("$dir"worker/*.swift)
    [ -e "${workers[0]}" ] || continue
    id="$(basename "$dir")"
    shared=()
    if [ -f "$dir/worker/shared.txt" ]; then
        while IFS= read -r line; do [ -n "$line" ] && shared+=("$dir$line"); done < "$dir/worker/shared.txt"
    fi
    stamp="$( { printf '%s' "$ARCHS"; cat "${workers[@]}" ${shared[@]+"${shared[@]}"}; } | shasum -a 256 | cut -d' ' -f1)"
    if [ -f "$dir/worker.dylib" ] && [ "$(cat "$STAMPS/$id.worker" 2>/dev/null)" = "$stamp" ]; then continue; fi
    slices=()
    for arch in "${ARCH_LIST[@]}"; do
        out="$OBJS/$arch/$id.worker.dylib"
        mkdir -p "$OBJS/$arch"
        without_compat_warning swiftc -target "$arch-apple-macos13" -O -wmo -emit-library -module-name "FSWorker_${id//-/_}" \
            "${workers[@]}" ${shared[@]+"${shared[@]}"} -o "$out"
        slices+=("$out")
    done
    lipo -create "${slices[@]}" -output "$dir/worker.dylib"
    printf '%s' "$stamp" > "$STAMPS/$id.worker"
done
MODULE="$ROOT/build/module/$ARCH"

json() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$s"; }
jsonlist() { local out="" a; for a in "$@"; do out+="${out:+,}$(json "$a")"; done; printf '%s' "$out"; }
SDK="$(xcrun --show-sdk-path)"
FIRST=1
emit() {
    local args="$1" f
    shift
    for f in "$@"; do
        [ "$FIRST" -eq 1 ] || printf ','
        FIRST=0
        printf '\n{"directory":%s,"file":%s,"arguments":[%s]}' "$(json "$ROOT")" "$(json "$f")" "$args"
    done
}
{
    printf '['
    emit "$(jsonlist swiftc -target "$ARCH-apple-macos13" -sdk "$SDK" -enable-testing -module-name "$NAME" "$ROOT"/Sources/*.swift)" "$ROOT"/Sources/*.swift
    kit=("$ROOT"/PluginKit/*.swift)
    pending=("${kit[@]}")
    for dir in "$ROOT"/plugins/*/; do
        sources=("$dir"*.swift)
        [ -e "${sources[0]}" ] || continue
        for extra in "$dir"Toolchain/*.swift "$dir"Views/*.swift; do [ -e "$extra" ] && sources+=("$extra"); done
        id="$(basename "$dir")"
        emit "$(jsonlist swiftc -target "$ARCH-apple-macos13" -sdk "$SDK" -module-name "FSPlugin_${id//-/_}" -I "$MODULE" "${sources[@]}" "${kit[@]}")" \
            "${sources[@]}" ${pending[@]+"${pending[@]}"}
        pending=()
    done
    printf '\n]\n'
} > "$ROOT/build/compile_commands.json"

progress "マニフェストと署名 (plugins/*/plugin.sig)"
swift "$ROOT/tools/manifest.swift" "$ROOT" >/dev/null
swift "$ROOT/tools/l10n-check.swift" "$ROOT" >/dev/null

progress "アイコン生成"
for s in 16 32 128 256 512; do
    sips -z $s $s "$ROOT/data/pics/icon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ROOT/data/pics/icon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$ROOT/build/AppIcon.icns"
rm -rf "$ICONSET"

progress "リソースと Info.plist"
cat > "$ROOT/build/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>com.flarestackide.app</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
        <key>NSAllowsLocalNetworking</key><true/>
    </dict>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>File</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.data</string>
                <string>public.content</string>
                <string>public.text</string>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

cp "$ROOT/build/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/data/pics/interpolate.png" "$APP/Contents/Resources/interpolate.png"
if [ -n "${BUNDLE_PLUGINS:-}" ]; then
    BUNDLED="$APP/Contents/Resources/Plugins"
    mkdir -p "$BUNDLED"
    for dir in "$ROOT"/plugins/*/; do
        [ -f "$dir/plugin.json" ] || continue
        id="$(basename "$dir")"
        ditto "$dir" "$BUNDLED/$id"
        find "$BUNDLED/$id" -name '*.swift' -delete
        find "$BUNDLED/$id" -type d -empty -delete
    done
    date +%s > "$BUNDLED/.build-stamp"
fi
rm -f "$ROOT/build/Info.plist" "$ROOT/build/AppIcon.icns"

if [ -n "${NO_DMG:-}" ]; then
    progress "完了"
    echo "Built $APP ($VERSION, $ARCH)"
    exit 0
fi

progress "dmg 作成中 ($ARCH)"
DMG="$ROOT/$NAME-$BASE_VERSION-$ARCH${VERSION_SUFFIX:-}.dmg"
STAGE="$ROOT/build/dmg-$ARCH"
rm -rf "$STAGE" "$DMG" "$DMG.sig"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" 2> >(grep -v deprecated >&2) >/dev/null
rm -rf "$STAGE"
swift "$ROOT/tools/manifest.swift" --sign "$DMG"
progress "完了"

echo "Built $APP ($VERSION, $ARCH)"
echo "Built $DMG"
