#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="--local"
EXTRA=()
for arg in "$@"; do
    case "$arg" in
        --local|--remote) MODE="$arg" ;;
        *) EXTRA+=("$arg") ;;
    esac
done
exec swift "$ROOT/tools/release-check.swift" "$ROOT" "$MODE" ${EXTRA[@]+"${EXTRA[@]}"}
