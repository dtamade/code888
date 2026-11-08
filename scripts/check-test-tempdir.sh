#!/usr/bin/env sh
# R941：测试临时目录命名单源门。
#
# 缺陷形状（R934 的同族尾部）：`PathJoin2(GetTempDir, '<tag>-' +
# IntToStr(Random(1000000)))` 用 100 万空间的随机数命名临时 HOME，且残留
# 目录从不清理。累计运行次数上升后必然复用同名目录（生日悖论：1000 次
# 采样碰撞概率 39%，2000 次 86%），第二/三次运行会在同一目录累积状态
# （实测 fts-miss 两目录各有 2/3 个 checkpoint），使断言 expected 1 失败。
#
# 单源：core `nextpas.core.fs.TempDir('', '<tag>-')` 用 16 hex / 8 随机字节
# + O_EXCL 原子创建（32 次重采样），与 `tempfile::TempDir` 同义；本仓
# tests/tui/test_terminal.lpr、tests/workspace/test_worktree.lpr 等已是惯例。
#
# 本门断言：tests/**/*.lpr 的实现行（剥注释后）不得再出现两类**跨运行
# 随机 HOME 根命名**：
#   (a) IntToStr(Random(<N>))                  —— 百万/十万随机空间
#   (b) IntToStr(Integer(GetTickCount64 mod <N>)) —— tick 取模，同属有限空间
# 边界（R942 登记，本轮不摊）：`IntToStr(GetTickCount64 mod <N>)`
# （无 Integer() 包装）还有 67 处，形态是 `CfgBase()` / `TestTmpRoot()`
# 固定基目录下的子目录（tests/phase1、tests/server、tests/runtime），
# 影响面与「随机 HOME 根」不同，另刀按真机证据裁决，不在此门虚报覆盖。
# 退出 0 = 两类随机 HOME 根已收敛；1 = 仍有残留（逐行点名）。
#
# 用法: sh scripts/check-test-tempdir.sh [repo-root]
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
TESTS="$ROOT/tests"

# 剥 // 行注释与 { } 块注释（与 check-duplication.sh 同口径），
# 只检查实现行，避免把说明性注释里的反例当违规。
strip() {
  awk '
    { buf = buf $0 "\n" }
    END {
      while (match(buf, /\{[^}]*\}/)) buf = substr(buf, 1, RSTART-1) substr(buf, RSTART+RLENGTH)
      n = split(buf, lines, "\n")
      for (i = 1; i <= n; i++) { sub(/\/\/.*$/, "", lines[i]); print lines[i] }
    }
  ' "$1"
}

hits=0
for f in $(find "$TESTS" -name '*.lpr' -type f | sort); do
  body=$(strip "$f")
  bad=$(echo "$body" | grep -n 'IntToStr(Random(\|IntToStr(Integer(GetTickCount64 mod' || true)
  if [ -n "$bad" ]; then
    echo "check-test-tempdir: random temp-dir naming in ${f#$ROOT/}:"
    echo "$bad" | sed 's/^/  /'
    hits=$((hits + 1))
  fi
done

if [ "$hits" -ne 0 ]; then
  echo "check-test-tempdir: FAIL ($hits file(s)); use nextpas.core.fs.TempDir('', '<tag>-')"
  exit 1
fi
echo "check-test-tempdir: PASS (all test temp dirs use core TempDir single source)"
exit 0
