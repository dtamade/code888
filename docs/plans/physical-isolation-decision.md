# 物理隔离决策（双模过渡，不搬文件）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**规划决策 + 路径登记**，本轮**不交付**物理隔离、不宣称超越。
> 行为判定以 `sh scripts/check-modules.sh` exit code 为准；本轮零搬文件。
> 输入：[`grok-build-baseline.md`](./grok-build-baseline.md) §2–§3；映射单源见 [`layer-mapping.md`](./layer-mapping.md) §1。

## 1. 不搬约束挑战与修订

- 原约束（[`layer-mapping.md`](./layer-mapping.md) 头部“不改 `src/` 物理布局…布局只出规划不搬”）本任务**挑战并修订**为双模过渡约束：
  平铺 `src/*.pas` 为现行真源（Mode A）；目标目录布局仅登记不搬（Mode B 规划）。
- 修订后约束：本轮**零搬文件、unit 名不变**；`layer()` 前缀现行；路径登记就绪即算完成隔离决策交付。
- Plan 节号注记：Plan 处置写“挑战 `layer-mapping.md` §5”，实指头部范围句（现 §5 为 shared 预登记，节号已漂移；以本节事实为准）。

## 2. 三仓对照（只借布局思想，不抄包名/API）

- `见 grok-build-baseline §2`：grok-build `crates/codegen` 83 + `crates/common` 12（`Cargo.toml [workspace]`）、codex `codex-rs/` 113 项、opencode `packages/` 32 项；code888 现状 `src/*.pas` 平铺 172 单元（`ls src/*.pas | wc -l`=172）。
- `见 grok-build-baseline §3`：隔离仅靠 `scripts/check-modules.sh` 前缀正则守护（`layer()`/`core_denied()`/`wstools_denied()`）。
- 借鉴：多包按域聚合（grok codegen/common 分层、codex 按子系统目录、opencode 按包目录）。
- 拒绝：照抄 crate/包名与 workspace 机制；Pascal unit 名（`code888.<prefix>.*`）与 `uses` 语义不因目录改变；不引入第二套构建。
- 结论：目标布局按现有前缀 1:1 落目录（§3），本轮只登记不搬，不称隔离交付、不下超越结论。

## 3. 目标布局（登记，非搬迁）

前缀 → 未来目录（unit 名不变，仅路径下沉；`layer()` 数字不变）：

| 前缀（现行真源） | 目标目录（规划） | `layer()` | 计数 |
|---|---|---|---:|
| `code888.protocol*` | `src/protocol/` | 0 | 5 |
| `code888.session*` | `src/session/` | 1 | 8 |
| `code888.provider*` | `src/provider/` | 1 | 16 |
| `code888.config*` | `src/config/` | 1 | 1 |
| `code888.hooks*` | `src/hooks/` | 1 | 3 |
| `code888.version` | `src/version/` | 1 | 1 |
| `code888.shared*` | `src/shared/` | 1 | 2 |
| `code888.workspace*` | `src/workspace/` | 2 | 8 |
| `code888.tools*` | `src/tools/` | 2 | 24 |
| `code888.runtime*` | `src/runtime/` | 3 | 18 |
| `code888.cli*` | `src/cli/` | 4 | 9 |
| `code888.tui*` | `src/tui/` | 4 | 60 |
| `code888.server*` | `src/server/` | 4 | 16 |
| `code888.promptlib` | `src/promptlib/` | 4 | 1 |

合计 172，与 `grok-build-baseline.md` §2 实测一致。子域 allowlist（`proto/tui/wstools_denied`）随目录原样生效（判据看 unit 名，不看路径）。

## 4. 双模定义（过渡期）

- Mode A（现行，可执行）：`src/*.pas` 平铺 + `layer()` 前缀判定；唯一真源。
- Mode B（目标，规划）：`src/<dir>/code888.*.pas` + 同一前缀判定（路径仅承载，不参与分层判定）。
- 切换规则：搬迁发生时脚本同时接受两种路径（按 unit 名归一），`layer()` 数字与 registry L1/L2/L3 不变；搬迁独立任务分批执行，本轮不启动。

## 5. 本轮交付（done_when）

- 本决策文落盘；[`layer-mapping.md`](./layer-mapping.md) 头部不搬约束已修订指向本文；registry 脚注登记双模；`scripts/check-modules.sh` 仅注释登记路径（`layer()` 行为不变）。
- 零搬文件（`git status --short` 无 `src/` 改名/移动）；`sh scripts/check-modules.sh` exit 0。
- 本轮明确**不交付**物理隔离，不宣称超越（超越待后续按 `reference-codebases.md` §2 另判）。

## 6. 验证

- `sh scripts/check-modules.sh` → exit 0（172 单元前后缀全命中 0-4，无 `UNKNOWN-LAYER`）。
- `git status --short -- src/` 无搬迁记录；`make docs-check` 绿（相对链接有效）。
- 复测：`time sh scripts/check-modules.sh` 与 [`layer-mapping.md`](./layer-mapping.md) §8 基线差 ≤20%。
