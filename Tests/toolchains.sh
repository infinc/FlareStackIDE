#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/build"
swiftc -target "${ARCH:-arm64}-apple-macos13" -Onone "$ROOT"/plugins/lsp-client/Toolchain/*.swift "$ROOT/Tests/Toolchains/main.swift" -o "$ROOT/build/toolchains"
[ "${1:-}" = "--build-only" ] || "$ROOT/build/toolchains" "$ROOT" "$@"
