# 分层守护映射表（guard ↔ registry）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 权威：本表是 `scripts/check-modules.sh` 内 `layer()` 数字与 `module-registry.md` 内 L1/L2/L3 的唯一对照；行为判定以脚本 exit code 为准。
> 范围：守护口径对齐 + 双模过渡（physical-guard-decision）：`src/*.pas` 平铺为现行真源（Mode A），目标目录布局仅登记不搬（Mode B 规划，见 [`physical-isolation-decision.md`](./physical-isolation-decision.md)）；不改产品语义。
> 对齐：[`../module-registry.md`](../module-registry.md) · [`../nextpas-core-bridge.md`](../nextpas-core-bridge.md) §7.1。

## 1. 映射表（数字相反、方向一致）

`layer()` 数字越小越内（0 最内 → 4 最外）；registry L1 最外（表层）→ L3 最内（子域）。
判定一律外→内合法、同层互用合法、内→外为 `REVERSE-DEP`。

| `layer()` | 含义 | registry | 成员（`src/code888.*.pas` 前缀） | 说明 |
|-----------|------|----------|----------------------------------|------|
| 0 | 底座最内 | L2（底座） | `protocol` | 纯数据零依赖；`PROTOCOL-DEP` 钉死 |
| 1 | 域内核/纯底座 | L2（含底座） | `session*`、`provider*`、`config*`、`hooks*`、`version`（底座）、`shared*`（底座）、`diag*`（G-34 剖面叶）、`secrets*`（A02a 凭据存储，零 code888 依赖） | `version` 零依赖被所有外层依赖；`shared/tokens` 纯函数底座（见 §5）；`diag/profile` 纯叶（仅 core 门面，runtime/server/tui 外→内消费）；`secrets` 仅经 core keyring/fs/path/env 朝内，cli/auth 外→内消费 |
| 2 | 域/编排 | L2 + L3 | `workspace*`（含 `workspace/git`、`workspace/worktree*`、`workspace/permission`、`workspace/restore`）、`tools*` | L3 子域坍缩至此层；父→子/子→父同层合法 |
| 3 | 装配 | L2 + L3 | `runtime*`（含 `runtime.workflow` L3 编排子域：K11，父→子/子→父同层合法；`runtime.jobs/subagent/steer/queue/sched` 同层互用）、`lsp*`（T6.0 登记：LSP transport/client 服务；**禁依赖 tui/页面**，页面适配由 L4 `tui.lsp.bridge` 实现 `IEditorLspPort`） | 持有 Session/长生命周期服务，依赖接口朝内 |
| 4 | 表层最外 | L1（含 L2 表层例外） | `cli*`（L1）、`tui*`（L2 表层）、`server*`（L2 表层）、`promptlib`（L1 表层，见 §3） | 表层互用同层合法（如 `tui.complete` → `promptlib`） |

换算式（单源，本节为准；registry 只注 L1/L2/L3，脚本只认 `layer()` 数字）：
`L1 ↔ layer 4`（表层；`tui*`/`server*` 为 L2 表层例外仍取 4）；`L2 ↔ layer 1/2/3`（按上表成员列归属）；
`L3 ↔ layer 2`（坍缩至域/编排层，父→子/子→父同层合法）。编号相反、方向一致（均为依赖朝内）；
行为判定以脚本 exit code 为准；`layer()` 函数变更留 `physical-guard-decision` 任务，本任务不动脚本。
K11 补充：`runtime.workflow` 登记为 L3（编排子域），`layer()` 仍取 3（`runtime*`
通配已覆盖，无需改脚本分支；同层互用合法，workflow→jobs/subagent 朝内一致）。

## 2. 判定规则（脚本原文为准）

- `UNKNOWN-LAYER`：`layer()` 回 9（未登记前缀），须先登记本表与 registry 再补脚本。
- `UNKNOWN-DEP`：依赖目标未映射（含未来 `shared.*` 未登记即红，本表已预登记）。
- `REVERSE-DEP`：`ulayer < dlayer`（低层引用高层）。
- `WS-TOOLS-SUB-DEP`（禁令优先于同层合法，wstools-explicit-cap）：`workspace*`/`tools*`
  同属 `layer()`=2，同层互用默认合法，但跨域互引禁令先于同层判定——脚本先判
  `wstools_denied()` 再落 `layer()` 朝内判定。`ws→tools` 一律红；`tools→ws` 仅
  `→workspace.permission` 中性类型例外，其余一律红。值面经 runtime 门面注入
  （`InjectToolContextPerTool` 盖章进 `TToolContext`/`TNetCtx`），tools 不直调
  permission `Decide`；git 句柄经同一门面注入 `GitRepo`（端口类型归 tools 拥有）。
  例外明细与反例见 [`ws-tools-allowlist.md`](./ws-tools-allowlist.md) §2–§4。
- `PROTOCOL-DEP`：`code888.protocol` 任何出站依赖即红。
- `RTL-LEAK`：`Classes/SysUtils/Math/StrUtils/DateUtils/Process` 进 `uses` 即红。
- `CORE-DEP`：`nextpas.core.*` 越权（http 仅 provider 等，见脚本 `core_denied()`）。
- `T7-RTL-CALL`（T7 新增，零容忍）：`System.<折叠/转换>`（`LowerCase/UpperCase/IntToHex/IntToHexLower/Trim*`）限定直调即红；改走 `nextpas.core.text.conv` 门面（ASCII-only、locale 无关；差分证据 `probes/t7_system_fold_probe.lpr`）。
- `T7-RTL-CALL-GROWTH`（T7 新增）：其余非内建裸 `System.*`（`Delete/Str/UpCase` 等）冻结只减不增（脚本 `T7_BARE_MAX=33`；`Length/SetLength/Copy/Pos/High/Low/Ord/Move/Round` 固有内建豁免）。

## 3. 裁决：promptlib 归表层

- 结论：`promptlib` 取 `layer()`=4，registry 由 L2 修正为 **L1（表层）**。
- 事实：`src/code888.promptlib.pas` `uses` 含 `code888.tools.skill`（`TSkillMeta` 中性类型）与 `nextpas.core.text.utf8`；`src/code888.tui.complete.pas` 接口/实现双处消费 `code888.promptlib`（中性候选 → `TCompletionEntry/csPrompt` 由 tui 侧标定）。
- 理由：`promptlib` 必须外于 `tools`（4 > 2，外→内合法）；若下移至内层则 `promptlib(1) → tools.skill(2)` 反成 `REVERSE-DEP`，在不改 `src/` 约束下唯一最小解是保持 4；`tui(4) → promptlib(4)` 同层合法。
- 约束不变：**禁止** `promptlib` 依赖 `tui.*`，方向恒为 `tui → promptlib`。

## 4. 裁决：version 为底座

- 结论：`version` 取 `layer()`=1 不动，registry 标注 **L2（底座）**：零 `code888`/core 依赖、被所有外层依赖。
- 事实：`src/code888.version.pas` 纯常量无 `uses`；消费方跨 1/2/4 全层（`session.core`、`provider.*`、`tools.base`、`hooks.executor`、`tui.*`、`server.*`、`cli` 等），一律外→内或同层（1→1），无反向边。
- 理由：保持 1 是最小改动；`shared(1) → version(1)` 同层合法（若 `version` 下移至 0 反需同步搬 `shared`，无收益不做）。

## 5. 映射：shared 已预登记

- 结论：`code888.shared*` 取 `layer()`=1，registry 对应行 `shared/tokens`、`shared/jsonscalar`、`shared/redact`、`shared/permissionprofile`、`shared/consent`（L2 底座）。
- 事实与后继：分诊定 `FormatTokensCompact` 留 code888（阈值走 `version` D1-D4，S42 half-up 口径）；现状为 `tui.tree.tokens` 正本 + `server.superset` 本地副本 + `tui.tree` 薄包装，后继 tokens-task 落 `shared.tokens` 单源消副本（本任务只预登记守护，不消副本）。T-51b 新增三叶：`shared.redact`（core.base/text.builder/text.conv，无 IO）、`shared.permissionprofile`（core.base/text.conv，无 IO）、`shared.consent`（core.base/text.conv，无 IO）；消费方 `session.export`/`workspace.permission`/`tui.statusproc`/`tui.launch.policy`/`tui.session.view.approval` 全为外→内。
- 方向：`shared(1)` 仅依赖 `protocol/version` + core 纯函数门面（text.conv 等），无 IO；`tui/server(4) → shared(1)` 外→内合法。

## 6. 验证

复现：`sh scripts/check-modules.sh`（即 `make check-modules`）须 `exit 0`。

- 现状 `src/` 248 单元（2026-10-07 实测 `ls src/*.pas | wc -l`）前缀全命中 0-4，无 `UNKNOWN-LAYER`；`promptlib(4)→tools(2)`、`tui(4)→promptlib(4)`、`各层→version(1)`、`tui.tree.tokens(4)→version(1)` 均非反向；`protocol` 零出站；`shared*` 预留后 `shared.tokens`/`shared.jsonscalar`/`shared.redact`/`shared.permissionprofile` 不触发 `UNKNOWN-DEP`。
- 本任务仅改守护注释/映射与文档零热路径，性能零影响；脚本 `set -u` + `fail` 旗 + 全量遍历资源路径不变，无新增异常分支。

## 7. 附录：RTL_EXEMPT 清单与审批口径

- 清单（唯一真相源为 `scripts/check-modules.sh` 内 `RTL_EXEMPT` 变量）：`tests/provider/test_provider.lpr`（`SysUtils`，B10 异类异常替身，测试专用，不进产品路径）。
- 范围：`src` + `programs` + `tests` + `benchmarks`；除清单外 `Classes/SysUtils/Math/StrUtils/DateUtils/Process` 进 `uses` 即 `RTL-LEAK`。
- 判定：以脚本 exit code 为准，`grep -rn uses.*Classes|SysUtils` 仅辅助。
- 审批：新增豁免由 guard 任务定义，须同步更新脚本变量与本附录并注明理由/测试专用/轮次；无审批不得豁免。

## 8. 计时基线

- 基线：`2026-09-24`，`sh scripts/check-modules.sh` → `exit 0`，`172` 单元（Plan 旧断言 169 已过时，见 `grok-build-baseline.md` §0），耗时约 `15.2s`（`verify/timing-baseline.txt` 实测 15.196s，复测 15.306s +0.7%）。
- 现状注记（2026-10-07）：`src/` 现 248 单元，15.2s 计时基线待复测（§6 现状数已同步，§8 历史行冻结）。
- 复测：`time sh scripts/check-modules.sh`；劣化≤20% 为通过口径。
