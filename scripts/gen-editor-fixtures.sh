#!/bin/sh
# gen-editor-fixtures.sh — R882 T1.1 编辑器固定夹具生成/校验单源入口。
#
# 单源生成器：tests/tui/fixtures/gen_editor_fixtures.py（Python 3 标准库）。
# 产物落 build/fixtures/（gitignored，不入仓）；期望 (bytes, sha256) 清单
# 提交在 tests/tui/fixtures/editor-fixtures.sha256。生成与校验都走同一清单，
# 漂移即红（不做静默重写）。
#
# 用法：
#   sh scripts/gen-editor-fixtures.sh          # 生成并校验（幂等）
#   sh scripts/gen-editor-fixtures.sh --check  # 只校验既有产物
#   EDITOR_FIXTURES_DIR=/path sh scripts/gen-editor-fixtures.sh
# 退出：0=全部一致；1=缺 python3/清单或字节/hash 漂移；2=用法错误。

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=${EDITOR_FIXTURES_DIR:-"$ROOT/build/fixtures"}
MODE=
case "${1:-}" in
  "") ;;
  --check) MODE=--check ;;
  *)
    echo "usage: sh scripts/gen-editor-fixtures.sh [--check]" >&2
    exit 2
    ;;
esac

command -v python3 >/dev/null 2>&1 || {
  echo "gen-editor-fixtures: FAIL: python3 not found (required for the single-source generator)" >&2
  exit 1
}

if [ "$MODE" = "--check" ]; then
  exec python3 "$ROOT/tests/tui/fixtures/gen_editor_fixtures.py" --check --out "$OUT"
fi
exec python3 "$ROOT/tests/tui/fixtures/gen_editor_fixtures.py" --out "$OUT"
