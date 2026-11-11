# 长期机制第 4 轮（状态栏短标签）

## 真人不爽（真 tmux 稳定复现，非编造）
空目录（无 git）起 `code888 tui`，第一屏状态栏：
`│ [Idle] session=… root=… ws=unavailable | not   ▍`
—— `WorkspaceNote = 'not a git repository: <path>'` 被状态栏宽度截成半句 `not`，
真人完全看不懂「为什么 unavailable、该怎么办」。
证据 `~/.cache/gotmp/opencode/realuse-r4-screen.txt` + `ru4-observe.py`
（本地 fake、零真端点、`TRUNCATED_NOTE_ON_SCREEN True` 稳定复现）。

## 来源与根因（只读核过）
- `code888.tui.app.status.pas:303-340` `slWs` 段：`ws=unavailable` +
  `' | ' + AInfo.WorkspaceNote` 全量拼入状态栏。
- note 来自 `code888.tui.loop.services.pas:1162/1434 St.WorkspaceNote := WI.Note`；
  `not a git repository: ` 前缀在 `runtimeport.cells.pas:167` / `restore.pas:66` 等单源。
- 状态栏本就有 session/root/ws/模型/状态/提示多段，R-B7 失败 banner 又占最显著位，
  长 note 必然被 `StatusBodyText` 按 AAvail 截断成半句。
- **不是「无解释」，是「解释被截到读不懂」**——比第 3 轮更细的一处高级感缺陷。

## 四家对照（待门结束后只读核）
- codex：状态栏不放长路径/note，工作区不可用走独立提示/面板。
- opencode：状态行只放短标签，详情在 status/模态。
- grok-build：pager 状态行短标签 + 详情面板分离。
- dsh：Phase 短态 + 事件详情分离。
共识 = **状态栏只放短、可操作、完整的标签；长解释不进状态栏**。
本仓现状把整句 note 塞进状态栏 = 反模式（且 R-B7 banner 加剧拥挤）。

## 失败优先判据（先红）
`scripts/realuse/check_tui_ws_note.py`（本地 fake、空目录、零真端点、真 tmux）：
断言状态栏**不得出现被截断的 note 残片**（`| not ` / `| no ` 后接空格/框边），
且 `ws=unavailable` 仍可见、原因要么完整可读要么由短标签表达。
实现前必红（`TRUNCATED_NOTE_ON_SCREEN True`）。

## 落地切分（一次一模块）
- 刀 A（`tui.app.status` 纯面）：`slWs` 段对 `unavailable` 只输出短标签
  `ws=unavailable`（或 `ws=none`），**不拼接长 WorkspaceNote**；
  长 note 归既有详情面（review/诊断面板，已存在 `not a git repository` 文本）。
  纯函数 `SessionStatusPreviewText` 单源，门测直驱（不需 tmux 也能验字串）。
- 刀 B（真 tmux 门）：`check_tui_ws_note.py` 转绿 + 负控（有 git 时 bound_main 仍完整）。
- 刀 C：四家对照入 reference-codebases / PLAN / ROADMAP / progress。

## 纪律
不改阈、不放宽断言、不造第二套状态栏框架；复用既有纯面与详情面板；
门跑期间零工作区写入；`v0.1.0` tag 不动。

## ✅ 已落地（R-B10，2026-11-11）

- 四家对照只读核过：codex/opencode 状态行只放短标签、详情在独立面板；grok-build pager 状态行短标签 + 详情面板；dsh Phase 短态 + 事件详情分离。共识 = **状态栏不放长解释**（本仓把 67 字符 note 塞进状态栏是反模式）。
- **复用既有**：`code888.tui.app.status` 纯函数 `TuiStatusLine` 的 `slWs` 段加单源常量 `kStatusWsNoteMaxLen=40` —— 短 note（既有门测 24 字符）逐字保留，长 note 不进状态栏；长解释本就在 `session.view.review` / `runtimeport.cells` 的 `not a git repository` 全文里，零新框架、零产品语义改动。
- **失败优先门** `scripts/realuse/check_tui_ws_note.py`（本地 fake、空目录、真 tmux）：首版判据漏了「| n」更短残片**误绿**，修正为「含 ws=unavailable 的行不得含 ' | '」后精确红（`TRUNCATED_NOTE True`），实现后**绿**（`ws=unavailable mod…`、无残片）。
- 纯门测 `test_app` 加腿「长 note 不出现 / 短 note 仍在」→ **40/0**；`make code888` / `check-modules` / `docs-check` / `py_compile` / `diff --check` 全绿。
- 真 tmux 屏证据：`~/.cache/gotmp/opencode/realuse-r4-screen.txt`（红）与 `realuse-r4-gate-screen.txt`（绿）。
