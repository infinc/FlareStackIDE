#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_ARCH=x86_64 exec "$ROOT/build.sh"
