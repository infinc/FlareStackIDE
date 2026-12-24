R2_BUCKET="${R2_BUCKET:-flarestackide}"
R2_STAMPS="$ROOT/build/r2-stamps/$R2_BUCKET"
R2_UPLOADED=0
R2_SKIPPED=0

if [ -n "${R2_DRY_RUN:-}" ]; then
    WRANGLER=()
elif command -v wrangler >/dev/null; then
    WRANGLER=(wrangler)
elif command -v npx >/dev/null; then
    WRANGLER=(npx --yes wrangler)
else
    echo "wrangler が見つかりません（npm i -g wrangler のあと wrangler login）" >&2
    exit 1
fi

r2_content_type() {
    case "$1" in
        *.json) echo "application/json" ;;
        *.md) echo "text/markdown; charset=utf-8" ;;
        *.js) echo "text/javascript; charset=utf-8" ;;
        *) echo "application/octet-stream" ;;
    esac
}

r2_put() {
    local key="$1" file="$2" cache="${3:-}"
    local digest stamp="$R2_STAMPS/$key"
    digest="$(shasum -a 256 "$file" | cut -d' ' -f1)"
    if [ -z "${R2_FORCE:-}${R2_DRY_RUN:-}" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$digest" ]; then
        R2_SKIPPED=$((R2_SKIPPED + 1))
        return 0
    fi
    if [ -n "${R2_DRY_RUN:-}" ]; then
        mkdir -p "$(dirname "$R2_DRY_RUN/$key")"
        cp "$file" "$R2_DRY_RUN/$key"
        R2_UPLOADED=$((R2_UPLOADED + 1))
        echo "  $key（試し。アップロードしていません）"
        return 0
    fi
    local args=(r2 object put "$R2_BUCKET/$key" --file "$file" --content-type "$(r2_content_type "$key")" --remote)
    [ "$cache" = no-cache ] && args+=(--cache-control "no-cache")
    "${WRANGLER[@]}" "${args[@]}" >/dev/null
    mkdir -p "$(dirname "$stamp")"
    echo "$digest" > "$stamp"
    R2_UPLOADED=$((R2_UPLOADED + 1))
    echo "  $key"
}
