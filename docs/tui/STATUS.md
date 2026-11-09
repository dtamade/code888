# 编辑器整改弧 · 站位表（唯一可读入口）

> **这是什么**：`docs/tui/remediation.md` 的 63 张整改卡的**状态索引**。
> 那 268KB 的计划文档里卡片体大多没有状态行、真值散在 `ROADMAP.md` §4
> 的流水账里；本表把「做到哪 / 卡在哪 / 下一步」压成一页，逐卡给状态与证据锚。
>
> **状态口径**（四态，不设模糊档）：
> - `DONE` — 卡片 DoD 达成，有提交 + 门测/负控证据（锚见「证据」列）
> - `BLOCKED` — 前置依赖未满足，明确写阻塞物与解除条件，不是「没排期」
> - `WIP` — 进行中：已开刀但未达 DoD，写明已落部分与剩余
> - `TODO` — 未开工，按路线图分波顺序排队
>
> **本表不重复设计细节**：卡片正文在 [`remediation.md`](remediation.md)，
> API/不变量在 [`CONTRACT.md`](CONTRACT.md)，逐轮证据在仓库根 `progress.md`。
>
> **读数日期**：2026-11-08 · **main HEAD**：`1816e80e`（R987 已合入）
> **当前开发分支**：`feat/tui-editor-t32-20261108`（**短命、基于 main、每刀即合**）
> **合并历史**：完整编辑器整改弧 R986 一次合入；R987 起改为短命分支节奏，
> 见 §3。

---

## 1. 总览

| 状态 | 卡数 | 占比 | 一句话 |
|---|---:|---:|---|
| **DONE** | **44** | 69.8% | P0 止血 → P1 度量 → P2 底座(core 反哺) → T4 编辑功能 → T6 LSP 全弧 |
| **BLOCKED** | **3** | 4.8% | T5.1/T5.2/T5.3，全部卡在 core `main` 工作树脏 |
| **WIP** | **3** | 4.8% | T3.2 拆分 / T8.2 崩溃恢复 / T7.2 选区 ask-agent |
| **TODO** | **13** | 20.6% | T3 遗留 3 张 + T7 剩 4 张 + T8 剩 6 张 |
| 合计 | **63** | 100% | |

**当前站位**：T6 弧（LSP）**全部收口且开箱可达**（R992 让默认关的功能在命令面板可见可开）；编辑器整改弧 R986 合入 main，R987 起短命分支、每刀即合。
**本轮（R992 · 让项目真正可用）**：此前几十个提交把 T6 全弧做完，但它
**默认关且无 UI 入口** —— 用户不带 env 启动时完全看不到诊断/补全/语义/
inlay。本刀补齐产品化最后一公里：
- `TLspEditorCtl.SetEnabled/ToggleEnabled`（运行时开关，关=撤进程回落空端口，
  开=不起进程、由 loop 重连当前文件，零第二套配置源）
- loop 第三个窄回调 `TEditorLspToggleFn` + `ApplyLspToggle`（换端口 +
  重建协调器 + 对当前文档重发 DidClose/DidOpen，**不重读盘覆盖未保存编辑**）
- 命令面板目录 3→5 项：`/editor.lspToggle`、`/editor.semanticsToggle`，
  与既有 codeAction/format/trim 同一条 `efEditorLspCommand` 派发链
- **真 PTY 发现并修掉可发现性短板**：fuzzy 原本只匹配命令名，用户得背
  `/editor.*`；改为 Name 未命中再匹配中文 Desc → 输「LSP」「语义」「开关」
  即可直达。新增可重放 `make check-lsp-ui`（真 TTY 两轮，均 PASS）
- `docs/user-guide.md` §5.3 写清三步操作；状态行可见反馈
- 门测：`test_editor_commands` 7/7、`test_lsp_assembly` 5/5（新增端到端
  开关腿：默认关→UI 开→回调/ensure/新端口 DidOpen→关→语义独立开关）
  + 负控删分流精确红。全门绿（详见 CONTRACT §100）
**R993 订正（用户指出「别糊弄我」后实测）**：R992 的 PTY 探针用命令名残留当命中、且用 `lspToggle` 精确过滤绕开文档真实路径；实际「输 LSP → Enter」执行的是 `/editor.codeAction`，**开不了 LSP**。已把两个开关排到编辑器目录最前（目录序=Enter 默认动作），门测钉死 `C[0]=lspToggle`，PTY 探针重写为「只取 Enter 之后新增的状态提示」。主仓 `make check-lsp-ui`：`ENTER_EXECUTED_TOGGLE=True` ×2 / `PTY_TOGGLE_REALLY_WORKS=True`。详见 CONTRACT §101。

**主仓落地后验收（R992 @ `bef5a8f9`，2026-11-09）**：`make accept-0.1.0`
**PASS 18/18 user-facing CLI checks**（fresh HOME、无 API keys）；
`make check-lsp-ui` 真 PTY 两开关可达 PASS；`code888 --version`/`--help`
OK；`make test-tui` 63 套件 rc=0；`check-editor-1m` 12/12（p50 422 /
p99 529µs）；G3F 9/9、T6.5 异常 8/8、`check-core`、结构门 12 严格 +
1 冻结 6217L、四静态门、`smoke-quick` 真 PTY、`docs-check`/`diff --check`
全绿。`code888 doctor --format json` 严重失败项 **0**。
主仓 HEAD/ref/index 三方一致、工作树干净；并行写者的发布门全程未触碰。

**本轮（R996 · 真正的差异化：选区 ask-agent）**：用户说前两刀「不够」—— 它们只是追平 nvim 的 swapfile。计划把「会话内右栏编辑 + agent 上下文集成」标为唯一超越机会（G11/G13/G14，T7 系列）。本刀做 T7.2 L1：编辑器选中代码 → 命令面板「解释 / 生成测试 / 改写」→ 结构化上下文（文件/语言/范围/选区/动作）打包 → **走既有 efRunRequest 送进同一个会话 agent**。nvim 需插件+外部进程才能做到，这是本仓架构独有。新纯单元 `code888.tui.editor.ai.context`（fence 注入防护 / 256 KiB 帽 / 空选区拒绝 / 结果帽），零新 port/effect。三层证据：纯函数 8/8、端到端真选区→turn 6/6、真 PTY 入口可达+派发 PASS、2 组负控精确红→还原绿。全门绿。T7.2 保持 WIP（patch 预览/取消超时/异步窄口未做，逐条记账）。

**上一轮（R995 · 把崩溃恢复接进用户路径）**：R994 只证明「底层不丢数据」，
用户路径仍断。本刀闭环：`OnInit` 扫描 swap 给启动提示；命令面板
`/editor.recoverApply` / `/editor.recoverDiscard`（**恢复写 `.recovered`
副本、绝不覆盖磁盘原件**）；`OnTick` 2s 节流 + 脏态 + 内容哈希去重
（`EditorRecoveryShouldSnapshot` 纯判据，门测直测）；保存成功删 swap。
**真 PTY `make check-recovery-ui` 全绿**：启动提示→输「恢复」→副本含
未保存 `Z`→原件未变→干净退出；负控删分流精确红（并修掉探针「上一轮
副本残留导致假阳性」的缺陷）。全门绿。**T8.2 仍 WIP**：卡片 DoD 的
「事务增量快照 / 异步 worker / 可配置间隔」未达，逐条记账不标 DONE。

**上一轮（R994 · 生产级「崩溃不丢数据」）**：用户要求「生产级、超越 nvim」。
实测全仓 `swapfile|autosave|crash-recover|persistent-undo` = **零**，而 nvim
有 swapfile —— 数据安全的底线缺口。core main 仍有并行写者刚建的
`test_tui_cjk_width`，按 AGENTS#7 不动 core；`editor_probe` 早就留了
`--recover lands with T8.2` 挂点。本刀：
- 新 `code888.tui.editor.recovery`（299 行）：JSON 记录（路径/整篇内容/
  caret/版本/时间戳）+ core `WriteAtomic` 原子写 + FNV 路径哈希 +
  损坏/缺字段/超帽/超期 fail-soft + `ReadDir` 扫描清理；**零 core 反哺**
- `editor_probe --swap/--recover/--discard/--hold` 接**真编辑器**
  （真 `KeyOp` 产生未保存编辑、`Ed.EditorContent` 取真内容）
- **`make check-editor-recovery` 20/20 真 SIGKILL 矩阵**：写 swap 后
  `--hold` 存活 → `kill -9` → 全新进程恢复；负例 + 2 组负控精确红→还原绿
- 实测 `WriteAtomic` 1MiB = 7–16ms（卡片 ≤50ms 满足）；据此定
  「OnTick 节流 2s」的后续接线依据（本刀未接，如实记账）
- 门测 `test_editor_recovery` 8/8；全门绿（详见 CONTRACT §102）

**上一轮（R991）**：T3.2 **L3 最佳实践** —— 按共享骨架搬 `References`。
实测发现它与 Hover/Sig **判据不同**（陈旧只有 2 项版本校验、不校验 caret/pos；
成功只 Active 不增 applied），故**不硬塞骨架**：给骨架加并列窄方法
`IsStaleVersionOnly` / `Activate`，Hover/Sig 语义零影响。新建
`TEditorReferenceState`（202 行）持 `FRefs/FRefRows/FRefSel/Top/Vis/
FRefRequested`，页控删 10 个 `FRef*` 字段、11 方法薄转发；LSP 编排、
Cancel、`ReferenceText/Jump`、面板绘制留页控。**冻结基线 6288→6217**（−71），
严格单元 12 个。新增 `test_lsp_reference_state` 8 腿，2 组负控精确红
（把 2 项闸误换成 4 项 → 专属腿红；删页控委托 → nav_wiring 3 腿红）。
`FRefTop/FRefVis` 实测只写不读的死字段**如实搬入模型、不擅自删**，记账待独立清理刀。
**下一刀**：`Bar`（`KeyOp` 双向耦合，需先拆调用点）→ 之后 T3.6/3.7/3.8、P2 LSP UI 可开。

---

## 2. 63 卡逐张状态

### P0 止血 · T0.1–T0.8 — 8/8 DONE

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T0.1–T0.8 | **DONE** | 2026-11-02，worktree `feat/tui-editor-p0-20261101`，`73 套件 3448/0/6`，已 ff 合 main `9727598b`（`ROADMAP.md` §4 编辑器整改弧段） |

### P1 度量 · T1.1–T1.7 — 7/7 DONE

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T1.1–T1.7 | **DONE** | 2026-11-02 R886：`editor_probe` 12 模式、bench 口径单源、PTY 12 景、计数 GEN 块；`FULL=1 make test` 73 套件 3448/0/6 |

### P2 底座 · T2.0–T2.10 — 11/11 DONE（含 4 次 core 反哺）

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T2.0 spike | **DONE** | R887，选中 AVL rope + 行首数组（1MiB p50 30.3µs / p99 78.9µs / mem 2.648×） |
| T2.1 `text.buffer` | **DONE** | R890，core `52f6cee669`；8/8 门测 + 10^6 编辑对拍 |
| T2.2 `text.undo` | **DONE** | R892，core `6b8a34cf74`；7/7 + 5 万事务对拍 |
| T2.3 `text.marks` | **DONE** | R893，core `82edf75721`；6/6 + 2 万随机对拍 |
| T2.4 `IInputEditor` 适配 | **DONE** | R895，core `492521aa58` |
| T2.5 filestate 去镜像 | **DONE** | R897，core `5bf4a43dec`；`test_editor` 81/81（含 1MiB 往返） |
| T2.6 缓存键/补全索引/find 增量 | **DONE** | R902–R904；`test_editor` 84/84、`test_rowrender` 19/19 |
| T2.7 长行与 tab 停位 | **DONE** | R913–R915 + core `ba1f6b1cdf`/`b71a7acbcc`；1MiB 单行 p50 277–288µs |
| T2.8 高亮帽与只读大文件 | **DONE** | R916；8MiB open p50 55.6ms / scroll p99 309–420µs |
| T2.9 1MiB 性能门 | **DONE** | R917；`check-editor-1m` 12/12，当前 p50 408µs / p99 487µs（门 500/1000µs） |
| T2.10 兼容与符号登记 | **DONE** | R894；`check-core` capabilities missing 0 |

> **性能红线（不得静默放宽）**：typing p50 ≤500µs / p99 ≤1ms、open/save
> 50/100ms、scroll p99 ≤2ms、mem ≤6×。每轮 `make check-editor-1m` 复验。

### T3 模块化 · 4/8 DONE，1 WIP，3 TODO

| 卡 | 状态 | 证据锚 / 说明 |
|---|---|---|
| T3.1 filestate 拆分 | **DONE** | R901；删 3701 行，门面 + 7 层继承链，8 单元全 ≤800 行 |
| T3.2 session.editor 拆分 | **WIP** | **R987 L0** 冻结护栏（6397L/229M 只许减，5 组负控 + 真实 +1 行生产级负控）→ **R989 L1** hover 首搬（冻结 6338）→ **R990 L2** 共享骨架（无虚函数）+ signature 复用（冻结 6288）→ **R991 L3** references 复用 + 骨架并列窄方法（2 项版本陈旧 / Activate 不增 applied，**不硬塞 4 项闸**），**冻结 6217**、严格单元 12、套件 63、计数 3836。每刀真实减量：6397→6338→6288→6217。范式 = 状态自持 + 门面转发 + 共享骨架，零 context 层、零热路径改动。DoD「≤800 行」尚未达成；下一刀拆 `Bar`（KeyOp 双向耦合） |
| T3.3 词法判据单源 | **DONE** | R919；新增 `code888.tui.lex`，删 4 份副本 |
| T3.4 双语法引擎单源 / 16 语言 | **DONE** | R921；core `e995e31284`，`test_tui_syntax` 17/17 |
| T3.5 死代码与双枚举清理 | **DONE** | R920；删 `editor.paste` 与 `TFileOpenVerdict` |
| T3.6 补全弹层复用 modal | **TODO** | 未开工 |
| T3.7 模块注册表与 allowlist | **TODO** | 未开工（`check-modules`/allowlist 机制已在用，但本卡 DoD 未逐条验收） |
| T3.8 截断 helper 单源 | **TODO** | 未开工 |

### T4 编辑功能 · 8/8 DONE

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T4.1 查找栏/正则/预览 | **DONE** | R927–R931；`test_editor` 100/100；`UnicodeFold` 改 `Alt+F` 显式开关保住 1MiB 门 |
| T4.2 鼠标完整性 | **DONE** | R936–R940；app-only 子集；**横向滚轮/原生 ClickCount 仍挂账 core**（见 §4） |
| T4.3 剪贴板统一路由 | **DONE** | R932–R935；OSC52 读按三仓裁决不实现（`CONTRACT §75` 取舍） |
| T4.4 注释切换 | **DONE** | R922；16 语言「切换→再切还原」矩阵 |
| T4.5 命令面板/帮助/键位自定义 | **DONE** | R940–R943；复用 `TSlashRegistry` 不造第二套 |
| T4.6 寄存器/mark/jumplist | **DONE** | R923–R924；modeless Alt 键表（Vim 式前缀实测吞 1MiB typing 键，已改） |
| T4.7 编码支持 | **DONE** | R925；5 编码 round-trip，1MiB 转换 ≤50ms |
| T4.8 终端键位兼容矩阵 | **DONE** | R926；`check-tui-terminals` PASS，kitty/wezterm 标 [环境限制] |

> W3 3B 链 `T4.1→T4.3→T4.2`、3C 链 `T4.5→T4.8` 全部完成。

### T5 多光标/折叠/多缓冲 · 0/3 DONE，3 BLOCKED

| 卡 | 状态 | 阻塞物 / 解除条件 |
|---|---|---|
| T5.1 多光标/多选区（6d） | **BLOCKED** | core-first：需 core `text.selection` 新单元。按 AGENTS#7，core `main` 工作树有并行写者未提交改动时不能反哺/合并。**解除条件** = core `main` 干净且可安全开 worktree |
| T5.2 折叠与 sticky scroll（6d） | **BLOCKED** | 同上（core 行模型先行） |
| T5.3 多缓冲/tab/会话恢复（5d） | **BLOCKED** | 顺延（依赖 T5.1/T5.2 的 core 前置） |

> 阻塞自 2026-11-06 起，历次实测 core `main` 脏项举例：
> `core/src/nextpas.core.mem.*.pas` (M)、`compiler/.../hir.model.pas` (M)、
> `core/src/nextpas.core.hash.keccak.pas` (??)。**不是排期靠后，是硬阻塞。**

### T6 LSP 全弧 · 6/6 DONE（R992 已产品化 · 开箱可达）

> **R992 补**：此前 6 张卡虽 DONE，但功能默认关且无 UI 入口，用户不带 env
> 启动完全看不到。现已在命令面板开箱可用：`Ctrl+Shift+P` → 输「LSP」→
> 选「LSP 开关」；再输「语义」→ 选语义/inlay 开关。状态行有明确反馈，
> 无 server 时 fail-soft 提示且编辑器照常可用。真 PTY 门 `make check-lsp-ui`
> 可重放。详见 `docs/user-guide.md` §5.3、`CONTRACT.md` §100。

| 卡 | 状态 | 证据锚 |
|---|---|---|
| T6.0 端口契约/分层/假 server | **DONE** | R944；`IEditorLspPort` 9 方法零 IO，fake server 6 模式 |
| T6.1 异步 client 服务 | **DONE** | R945–R948；transport→client→bridge 三层，1MiB DidChange p99 27–28µs |
| T6.2 诊断与问题面板 | **DONE** | R949–R953；ensure 闭环（开文件→起 server→真端口→Did*→tick 泵） |
| T6.3 补全/hover/签名/跳转/rename/action/format/outline | **DONE** | R955–R975；G3F 能力矩阵端到端门；全量回审修 7 个真实缺陷（含「outline 接线后从未真正工作」） |
| T6.4 语义 token 与 inlay hints | **DONE** | R980–R983；L0 纯叶 → L1 接线 → L2 init 原文闭环 → **R983 最佳形态**（delta 编排 / inlay 真实绘制 / 判形单一真源 / 6 组负控） |
| T6.5 LSP 稳定性与生命周期测试 | **DONE** | R979；`test_lsp_stability` 8 格异常矩阵，`check-editor-lsp` 8/8 |

**当前门测基线（R983 提交态，全绿）**：
`test-tui` 60 套件 · `check-editor-1m` 12/12（p50 408µs / p99 487µs）·
`check-editor-lsp-functional` 34 模式 + **9/9 行 24 组断言** ·
`check-editor-lsp` **8/8** 异常矩阵 · `check-core` / `check-modules`
(edges 3137) / `gen-test-count` (3767) / `tui-suites-check (60)` / `docs-check` /
`diff --check` 全 PASS。纯叶 `test_lsp_semantics` 9/9、接线
`test_lsp_semantics_wiring` 13/13（含 Render 像素级读回）。

**架构裁决不做（非遗漏）**：`semanticTokens/range` —— 客户端已声明
`requests.range=false`，本模块是「文档级单帧 + 驻留触发 + 单槽」模型，
视口级 range 会引入第二套帧/请求模型，与 1MiB 热路径及默认关零开销冲突。
详见 `CONTRACT.md` §95 H。

### T7 Agent 集成 · 0 DONE / 1 WIP / 4 TODO

| 卡 | 状态 | 说明 |
|---|---|---|
| T7.1 补丁预览/逐 hunk 应用 | **TODO** | 依赖 T6 的 WorkspaceEdit 提案（已具备） |
| T7.2 选区 ask-agent / inline | **WIP** | **R996 L1（差异化起点）**：新 `code888.tui.editor.ai.context`（纯函数单源：动作字面量 / 结构化上下文打包 / 空选区·超限·非法范围拒绝 / fence 注入防护 / 结果帽）；命令面板 3 项（解释 / 生成测试 / 改写）；loop `EditorAiAsk` 取真编辑器选区 → 打包 → **复用既有 `efRunRequest` 送进同一会话 agent**（nvim 需插件+外部进程，这是本仓「编辑器与 agent 同会话」的独有优势，零新 port/effect）。证据：`test_editor_ai_context` 8/8、`test_lsp_assembly` 6/6（真选区→假 run port 收到含选区代码的上下文；空选区零 turn）、`make check-editor-ai-ui` 真 PTY 可达+派发 PASS、2 组负控精确红→还原绿。**未达 DoD（如实）**：patch 预览、取消/超时映射、`IEditorAiPort` 异步窄口、错误串、结果回填 UI 未做 → 不标 DONE |
| T7.3 诊断解释与一键修复 | **TODO** | — |
| T7.4 多文件审阅/语义 diff/git gutter/并发队列 | **TODO** | — |
| T7.5 编辑预测（可选） | **TODO** | 可选卡 |

### T8 稳定性与发布 · 0 DONE / 1 WIP / 6 TODO

| 卡 | 状态 | 说明 |
|---|---|---|
| T8.1 fuzz/属性测试 | **TODO** | — |
| T8.2 崩溃恢复/swap | **WIP** | **R994 L1**：`code888.tui.editor.recovery`（JSON+`WriteAtomic`+FNV+损坏/超期/超帽 fail-soft+扫描清理）、`editor_probe --swap/--recover/--discard/--hold`、`make check-editor-recovery` **20/20 真 SIGKILL → 全新进程恢复**、2 组负控红→绿、门测 8/8。**R995 L2（用户路径闭环）**：`OnInit` 启动扫描提示、命令面板 `/editor.recoverApply` `/editor.recoverDiscard`（写 **`.recovered` 副本，绝不覆盖原件**）、`OnTick` 2s 节流 + 脏态 + 内容哈希去重（`EditorRecoveryShouldSnapshot` 纯判据单源，门测 9/9）、保存成功删 swap；**`make check-recovery-ui` 真 PTY E2E 全绿**（启动提示→面板恢复→副本含未保存编辑→原件未变→干净退出）+ 负控删分流精确红。**仍未达 DoD（如实）**：快照存整篇内容而非「事务增量+光标+文件形状」、同步写 + 节流而非异步 worker、间隔未做成可配置、权限失败/无 `.tmp` 残留/光标恢复未逐个验 → **不标 DONE** |
| T8.3 故障注入与竞态 | **TODO** | — |
| T8.4 性能/内存/泄漏门 | **TODO** | 1MiB 性能门已在 T2.9 落地，本卡为全模块收口 |
| T8.5 PTY 全量场景与发布门 | **TODO** | — |
| T8.6 文档收口与可访问性 | **TODO** | — |
| T8.7 保持项守护 | **TODO** | — |

---

## 3. 分支与合并状态（**看得到推进的关键**）

| 项 | 值 |
|---|---|
| 工作分支 | `feat/tui-editor-t27-20261104`（独立 worktree） |
| 本分支（合并前）HEAD | `08e8175a` — `docs(editor): record read-only merge assessment … (R985)` |
| 分叉点 | `2ee3d30a` — `fix(session): make session verify truly read-only (R912)` |
| 本分支独有提交 | **94**（自 2026-11-04 起，R902→R985） |
| 合并前 `main` | `d056b433`（R943–R944 + S1 发布门轨，34 提交）；并行写者 WIP 已清空 |
| 合并状态 | **已合入 main（2026-11-08，R986）**。`--no-ff` 一次合并，合并前双 tag 备份：`backup/pre-editor-arc-merge-20261108`(`d056b433`) / `backup/editor-arc-head-20261108`(`08e8175a`)；合并态全门绿（§3.1） |
| 合并边界（用户 2026-11-08 确认） | **可批量确认**：评估无冲突后一次性合回 main，但合并前仍需给一次明确确认 |

> 历史上「看不到推进」的根因是：94 个提交长期留在 worktree 分支、从未进入
> `main`，而 `ROADMAP.md` §0 仍写「M13 tui DONE 2026-08-15」。可见性修复
> = 本表 + `ROADMAP.md` §0 活表指针（R984）；合并落地 = R986。两者都已闭环。

### 3.1 合并评估与落地（2026-11-08；评估只读，合并于 R986 完成）

评估方式：`git merge-tree --write-tree` 预测 + 隔离 worktree（detached）
真实 `git merge main`，全门验证后移除评估树。评估阶段全程未改动工作分支与 main；
合并阶段在**另一个隔离树**完成 `--no-ff`，全门绿后才快进 main ref（未触碰 main 工作树的写者环境）。

| 项 | 结果 |
|---|---|
| 评估 / 落地时 main | 评估快照 `dc677e28`；落地时重抓 `d056b433`（重跑 merge-tree，冲突面仍为同 4 个、零源码冲突）。本分支 `08e8175a`（94 提交 vs main 34） |
| 双方都改的路径 | **10 个**：7 个自动合并成功，**4 个内容冲突** |
| 冲突文件 | `Makefile`(.PHONY 并集) · `docs/plans/ROADMAP.md`(§0 站位) · `docs/testing.md`(GEN 块) · `progress.md`(R 流水并集) —— **全部是文档/构建清单，零源码冲突** |
| 真冲突块数 | Makefile 1 / ROADMAP 1 / testing 1 / progress 1 = **4 块**（progress 与 ROADMAP 正文里另有历史文字提到 `<<<<<<<`，非本次冲突） |
| 解决方式 | GEN 块由 `gen-test-count.sh --emit` 重算（合并态 `ttest_entries=3815`）；`.PHONY` 取两侧 token 并集(130)；两份流水按时间线并集；ROADMAP §0 以新站位为主 + 保留 main 的历史归档行 |
| 合并态全门 | **`test-tui` 60 套件全绿** · `check-editor-1m` 12/12（p50 398µs / p99 490µs）· `check-editor-lsp-functional` 34 模式 + 9/9 行 · `check-editor-lsp` 8/8 · `check-core` PASS · `gen-test-count` / `tui-suites-check (60)` / `module-allowlist --check` (**edges 3151**) / `check-modules` / `check-editor-plan` / `docs-check`(链接全 OK) / `diff --check` **全绿** |
| 结论 | **合并可行、风险可控**；所有冲突都是可机械判定的追加型，无源码语义冲突，合并态产品门无回归 |

⚠ **动态目标处理（已闭环）**：评估期间 main 从 `dc677e28` 前进到
`fcce5b0f`(R944)，并行写者的 `M ROADMAP.md` 随后自行提交、工作树归零。
合并前按纪律**重抓最新 main `d056b433` 并重跑 merge-tree**，确认冲突面未扩大
（仍 4 个文档/构建清单、零源码冲突）才执行。main 侧新版 §0 是活表，合并时
删除了我们侧并存的旧 text 块、把编辑器弧压成活表一行，避免两套 §0 与
「尚未合回 main」的过时表述。回滚锚点见 §3 表格双 tag。

---

## 4. 已知挂账（DONE 卡内仍未做的细项，不静默）

| 项 | 归属 | 阻塞/取舍 |
|---|---|---|
| T4.2 横向滚轮 / 终端原生 `ClickCount` | T4.2 | core SGR 把横向滚轮映射成 `mkScrollDown`，app 无法区分；需 core additive `DeltaX`/`ClickCount` + 解析填充，登记在 `core-required-symbols.txt`。**同样卡在 core `main` 脏** |
| OSC52 **读** | T4.3 | 三仓对照裁决不实现；写侧三通道已有门测覆盖（`CONTRACT §75`） |
| 万命中截断形状 57–60ms | T4.1 | core `FindAll(10001)` 截断特例，如实记录不设硬门、不静默放宽（`CONTRACT §71`） |
| `semanticTokens/range` | T6.4 | 架构裁决不做，见 §2 |
| T6.3 遗留细项 | T6.3 | `source.fixAll` 批量、`workspace/executeCommand`；去尾空格选区版(B1)与命令面板入口(B2)已于 R977/R978 补齐 |

---

## 5. 维护约定

- **每轮提交后**：在 §2 对应卡更新状态与证据锚；§1 总览数字同步；§3 的
  HEAD / 提交数按 `git log --oneline main..HEAD` 实测刷新。
- **状态变更必须带证据**：不接受「感觉做完了」。DONE 至少要有提交哈希 +
  门测结果；BLOCKED 必须写阻塞物与解除条件。
- **不在本表写设计细节**：避免变成第二个 268KB 文档。详情各自指向
  `remediation.md`（卡正文）、`CONTRACT.md`（不变量）、`progress.md`（逐轮 R 记录）。
- **单写者**：本表是编辑器弧状态的唯一可读索引；`ROADMAP.md` §0/§4 与
  `remediation.md` 文件头只放指针，不复制本表内容。
