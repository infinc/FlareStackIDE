#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# localhost の検証用サーバーに接続する。サーバー証明書の発行元を DB_CA に指定する
# PG_PORT PG_USER PG_DATABASE PG_PASSWORD / MYSQL_PORT MYSQL_USER MYSQL_DATABASE MYSQL_PASSWORD
[ -n "${DB_CA:-}" ] || { echo "DB_CA に CA ファイルを指定してください"; exit 1; }
[ "${1:-}" = "--no-build" ] || TEST_ONLY=plugin-dev "$ROOT/test.sh" >/dev/null
TEST_ONLY=postgres "$ROOT/build/tests" "$ROOT" & postgres=$!
TEST_ONLY=mysql "$ROOT/build/tests" "$ROOT" & mysql=$!
status=0
wait $postgres || status=1
wait $mysql || status=1
exit $status
