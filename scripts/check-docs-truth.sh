#!/usr/bin/env sh
# check-docs-truth.sh — 当前状态文档的关键真值门。
#
# 只断言「现行结论」必须与代码/门单源一致；历史章节允许保留，但必须带历史标记。
# 这不是替代 docs-check（链接）或 gen-test-count（计数）的通用文档门，而是
# 上线整改 Plan LR-03 的点名漂移门：每加一条规则，先修文档再让门变绿。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }
need() { grep -q -- "$2" "$ROOT/$1" || bad "$1 missing: $2"; }
forbid() { ! grep -q -- "$2" "$ROOT/$1" || bad "$1 contains stale text: $2"; }

# 1. 双公理/五仓口径（README 与 docs/README 是入口，不允许三仓/D1–D28 旧口径）
need README.md 'D1–D37'
need docs/README.md 'D1–D37'
forbid README.md 'D1–D28'
forbid docs/README.md 'D1–D28'
forbid README.md 'grok-build 择优'
forbid docs/README.md 'grok-build 择优'
need README.md 'deepseek-harness'
need README.md 't3code'
need docs/README.md 'deepseek-harness'
need docs/README.md 't3code'

# 2. TUI/编辑器当前状态（BLOCKED 已解除；历史章节必须带历史标记）
forbid docs/tui/README.md '多文件缓冲/多文件审阅/并发队列：BLOCKED'
need docs/tui/README.md '多文件缓冲/多文件审阅/并发队列：DONE'
need docs/tui/CONTRACT.md '6521'
need docs/tui/CONTRACT.md '257'

# 3. hooks 外部执行器（已实现）
forbid docs/hooks/README.md '未实现，禁止调用'
need docs/hooks/README.md '已实现'

# 4. 协议方法数：schema 单源 = 35，文档不得再写「现行 27」
count=$(sed -n 's/.*kServerMethodCount = \([0-9][0-9]*\).*/\1/p' "$ROOT/src/code888.server.schema.pas" | head -n 1)
[ -n "$count" ] || bad "cannot read kServerMethodCount"
forbid docs/plans/codeServer888.md '现行 27'
need docs/server/CONTRACT.md "$count"

# 5. 配置键表：provider.base_url 只允许一行（去重）
n=$(awk '/^\| `provider\.base_url` \|/{c++} END{print c+0}' "$ROOT/docs/config/CONTRACT.md")
[ "$n" -le 1 ] || bad "docs/config/CONTRACT.md duplicate provider.base_url rows: $n"

# 6. RELEASE-0.1.0 是历史文档，必须有历史标记
need docs/plans/RELEASE-0.1.0.md '历史'
need docs/plans/RELEASE-0.1.0.md '0.2.0'

# 7. 当前状态文档不得再写「三仓」（历史章节带历史标记的除外；这里只查入口/现行页）
for f in README.md docs/README.md docs/design-conventions.md docs/reference-codebases.md; do
  forbid "$f" '三仓对照'
done

# 8. TUI STATUS 不再写死当前 HEAD（进度以 ROADMAP 为准）
forbid docs/tui/STATUS.md 'main HEAD `774dada7`'

if [ "$fail" -eq 0 ]; then
  echo "PASS: check-docs-truth"
fi
exit "$fail"
