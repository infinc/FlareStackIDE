#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PYTHON="${1:-$(command -v python3)}"
"$PYTHON" -c 'import ipykernel, jupyter_client' 2>/dev/null || { echo "ipykernel のある Python を指定してください: Tests/notebook.sh <python>"; exit 1; }
TEST_ONLY=notebook NOTEBOOK_PYTHON="$PYTHON" "$ROOT/test.sh"
