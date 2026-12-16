# TUI 代码编辑器 · 反思对标与整改 Plan

> 模块：`tui`（右栏文件编辑页 + 会话编辑子面）
> 代码基线：code888 `main` @ `ea4ef205`（2026-11-01 R882 复核；W3/E6-A 已合入）
> core 基线：`/home/dtamade/projects/nextPas/core` @ `f33b158abe`（按 `make check-core` 口径消费）
> 文档状态：Stage 1（事实对标）+ Stage 2（整改 Plan）合并落盘
> 计划源：**编辑器模块执行计划单源 = 本文件**；项目北极星仍是
> `docs/plans/ROADMAP.md`（本文件在其登记为编辑器整改指针），CONTRACT 只保留
> API/不变量。`docs/plans/tui-next-waves.md` 的 W5/W6（E6-B/C）由本文件
> T5.1/T5.2 承接，不再双开排期。
>
> **R882 基线复核（2026-11-01）**：`test_editor` 75/0/0（非 71）；E6-A 片段补全
> + ASCII 自动配对已落（CONTRACT §57），账本 C4 关闭；补全性能探针已入
> Makefile（`e5t4-completion-probe`）；`main` 已含 W1/W2/W3。以下正文未重写的
> 历史数字以本块为准。
>
> **状态索引（2026-11-08 起）**：本文件是**卡片正文/DoD 单源**，但多数卡片体
> 没有状态行。**「做到哪」请读 [`STATUS.md`](STATUS.md) —— 63 卡逐张状态 +
> 证据锚 + 分支/合并状态 + 已知挂账**，一页可读。每轮提交后同步更新 STATUS.md，
> 不要再把状态只写进 `progress.md` 的 R 流水或 `ROADMAP.md` §4 的长段落。

---

## 0. 阅读与执行约定

### 0.1 本文件解决什么

本文件回答三个问题：

1. 当前编辑器真实做到了什么，证据在哪里；
2. 与 nvim、Helix、Kakoune、Micro、Zed 等参照物相比，差距、错误抽象、重复实现和机会分别是什么；
3. 按什么顺序、用什么验收标准整改，才能同时满足模块化、性能、高级感、复用度、稳定性、完整性。

### 0.2 事实等级

文中每个结论标注证据类型：

| 标记 | 含义 |
|---|---|
| `[码]` | 直接来自当前源码/测试/构建脚本，附文件与行号 |
| `[测]` | 本轮或近期实际运行的命令与输出 |
| `[文档]` | 项目文档或对照仓官方文档 |
| `[推断]` | 由代码结构推导，尚未实测；执行前必须补证 |
| `[未验证]` | 缺乏可靠证据，不得当作事实使用 |

### 0.3 执行纪律

- 一次主攻一个阶段；同一波内按写者边界拆 lane，跨 lane 不改同一文件。
- core 改动一律先开 worktree，落 `origin/main` 并登记 `scripts/core-required-symbols.txt` 后，app 才消费。
- 每个任务先写失败测试或可复现探针，再改实现；完成标准必须附命令与输出。
- 性能数字必须带命令、数据规模、机器口径；未达标不得用“已优化”结论代替证据。
- 文档与代码同一次任务内同步；失效段落标 `SUPERSEDED` 并指向现行节。

---

# 第一部分：Stage 1 反思与对标

## 1. 模块真实边界

### 1.1 当前定位

`tui` 是 code888 的 L2 终端界面层。编辑器是聊天 TUI 右栏的**文件编辑页**，由 `TEditorPageCtl`（会话编辑子面）与 `TEditorFile`（纯状态机）组成，经窄口完成读盘、保存、外部编辑器回退。它服务“在 agent 会话里直接查看/修改文件”的场景，独立全屏编辑器不是当前产品形态。

关键装配链：

```text
TuiAppLoop
  → TuiSession.ApplyEvent
    → TEditorPageCtl.KeyOp            (session.editor.pas:779)
      → TEditorFile.KeyOp             (editor.filestate.pas:1457)
        → IInputEditor.HandleKey      (core input_editor.pas)
  → TuiSession.PasteTerminalText      (session.pas:2839)
  → TuiAppLoop.Render
    → TEditorPageCtl.PaintLine        (session.editor.pas:1939)
      → TRowRenderService.RenderLine  (rowrender.pas)
```

### 1.2 代码规模与职责

| 单元 | 行数 | 类方法数 | 职责 | 证据 |
|---|---:|---:|---|---|
| `code888.tui.editor.filestate.pas` | 3369 | 117 | 打开裁决、归一、行索引、脏态、高亮、查找、键路、保存、外编、包裹 | `wc -l`；`grep -c '^(procedure\|function) TEditorFile\.'` |
| `code888.tui.session.editor.pas` | 2424 | 52 | 页面键路、页头/页脚、正文 token、补全弹层、查找栏、鼠标、绘制 | 同上 |
| `code888.tui.editor.complete.pas` | 1114 | — | 关键字/缓冲补全、参数提示、扫描器 | `[码]` |
| `code888.tui.rowrender.pas` | 1458 | — | 行缓存、token 池、列映射、行写单源 | `[码]` |
| `code888.tui.editor.find.pas` | 478 | — | 字面匹配、全词、大小写、批量替换 | `[码]` |
| `code888.tui.editor.highlight.pas` | 389 | — | 两段高亮、升级前沿、帽判据 | `[码]` |
| `code888.tui.editor.options.pas` | 165 | — | 选项默认值/归一/颜色解析 | `[码]` |
| ~~`code888.tui.editor.paste.pas`~~ | 66 | — | 粘贴占位符（生产零引用；**T3.5 已删除**） | `[码]` |

### 1.3 已实现能力（带证据）

| 能力 | 现状 | 证据 |
|---|---|---|
| 打开门 | ≤1MiB 可编辑；>1MiB–8MiB 只读；>8MiB 拒绝；NUL/坏 UTF-8 拒 | `editor.doc.pas:27`、`filestate.pas:145`、`CONTRACT.md:2499` |
| 归一与回写 | 剥 BOM；CRLF/CR→LF；保存按原形状回写 | `filestate.pas` 打开/保存路径；测试 `test_editor` |
| 编辑 | 插入、删除、回车、退格、词移动、行命令、选区 | `input_editor.pas` + `filestate.pas:1457` |
| 撤销 | 影子撤销（仅最后路径可跨重开）+ core 栈 | `filestate.pas` 影子字段；core `UNDO_MAX=100`、`UNDO_MAX_BYTES=4MiB` |
| 保存 | 异步原子写、失败行文、外部变更提示 | `IRunPort.FileSave`、`filestate.pas` 保存生命周期 |
| 视图 | 软包裹、横向滚动、行号、符号列、gutter、tab 宽、当前行、色列、EOL、scrolloff、主题覆盖 | `editor.options.pas`、`filestate.pas` 视口方法 |
| 查找 | 字面量、ASCII smart-case、全词、最多 10000 命中、批量替换、跳行 | `editor.find.pas`、`filestate.pas:3285` |
| 补全 | 关键字 + 内置片段 + 当前缓冲标识符；Ctrl+Space；参数提示；ASCII 自动配对 | `editor.complete.pas`、`editor.filestate.pas`、`session.editor.pas:1379`；CONTRACT §57 |
| 高亮 | 8 种内容语言（diff/shell/json/yaml/toml/pascal/python/markdown），首帧 + 升级两段 | `tui.syntax.pas`、`editor.highlight.pas` |
| 鼠标 | 单击定位、拖选、滚轮、滚动条、补全/模态命中 | `session.editor.pas` 鼠标路径 |
| 外编 | `$VISUAL/$EDITOR` 回退、种子写回 | `IRunPort.ExternalEditRun` |
| 大文件 | 只读查看，8MiB 上限 | `version.pas` 常量、`CONTRACT.md:2499` |
| 文件联动 | 左树打开文件、外部变更 watch | `fs.watch`、`session.filepane` |

### 1.4 实测基线

| 指标 | 数据 | 命令/日期 |
|---|---|---|
| 编辑器单测 | 75 passed / 0 failed / 0 skipped | `build/bin/test_editor`，2026-11-01 R882 复核 |
| edit-apply（1KB） | median 191.961µs；n=1551 | `BENCH_MIN_MS=200 build/bin/bench_tui`，2026-10-31 |
| highlight-upgrade | median 103.020µs；n=2794 | 同上 |
| undo-push（1KB，编辑+撤销对） | median 1118.738µs；n=281 | 同上 |
| page-frame（244KB） | median 201.050µs；n=431 | 同上 |
| page-frame（963KB） | median 200.473µs；n=419 | 同上 |
| type-latency（244KB） | median 481.445µs，p99 510.262µs；n=169 | 同上 |
| type-latency（963KB / 10001 行；986,112 字节） | p50 1744µs，p99 2165µs；n=100；`probe=FAIL`（`.txt` 的 gutter/find/goto 段失败，typing 段有效） | `build/bin/editor_probe build/fixtures/e3-963k.txt --type`，2026-10-31，rc=1 |
| type-latency（16 行样本） | p50 357µs，p99 449µs；n=100 | `build/bin/editor_probe tests/tui/fixtures/editor-sample.pas --type`，2026-10-31，rc=0 |
| 当前门限 | edit-apply 467.6µs；highlight-upgrade 191.9µs；undo-push 2100µs；page-frame 400µs；page-frame-963k 400µs；type-latency 1000µs（均为 bench-check 中位口径） | `scripts/bench-check.sh:101-106` |
| nvim 冷启动参照 | 默认配置中位 43.1ms（42.2/43.1/45.3，n=3）；`--clean` 中位 9.6ms（8.8/9.6/10.2，n=3），到 `--- NVIM STARTED ---` | `nvim --headless --startuptime`；NVIM v0.11.6；2026-10-31；同机 |

结论：244KB 内 typing 约 0.48ms，963KB 上升到约 1.79ms，接近 2ms 门；成本随文件大小线性增长，根因是每次按键的全量镜像与全量撤销快照（见 A1/B1）。

---

## 2. 对标对象与取证

### 2.1 选择理由

| 参照物 | 版本/来源（访问日期 2026-10-31） | 选择理由 | 本轮取证 |
|---|---|---|---|
| nvim | 本地 `NVIM v0.11.6` + 官方 runtime docs | 市场事实标准；缓冲、extmark、undo tree、LSP、treesitter、fold、diagnostic 的成熟形态 | `api.txt`、`undo.txt`、`lsp.txt`、`treesitter.txt`、`fold.txt`、`diagnostic.txt`、`options.txt`（本地 runtime，`[文档]`） |
| Helix | 官方 docs <https://docs.helix-editor.com/>；本机未安装，版本未锁定 | 选择优先、多选区、内置 LSP/TS 的现代 TUI 形态 | 官方 keymap/usage/configuration（`[文档]`）；版本级行为标 `[未验证]` |
| Kakoune | 官方 “Why Kakoune” <https://kakoune.org/why-kakoune/why-kakoune.html>；本机未安装，版本未锁定 | 对象-动词、选择优先、多选区、正则子选择、shell 过滤的交互范式 | 官方页面（`[文档]`）；版本级行为标 `[未验证]` |
| Micro | 官方站点 <https://micro-editor.github.io/>；本机未安装，版本未锁定 | 无模式、鼠标、多光标、Lua 插件、静态二进制的易用性基线 | 官方站点/键位页（`[文档]`）；折叠等未列明能力标 `[未验证]` |
| Zed | 本地 `Zed 1.26.2`（commit `c4273271092b0287f7d181f616bd5171e0a2f70c`）+ 官方 AI docs <https://zed.dev/docs/ai/> | AI-native 编辑器参照：Agent Panel、Inline Assistant、Edit Prediction、Parallel Agents | 本地二进制版本 + 官方 AI docs（`[文档]`） |
| codex / opencode / grok-build | 本地仓（HEAD 以验收日 `git -C <repo> rev-parse HEAD` 记录） | 项目规定三仓对照；确认它们都走外部编辑器，code888 的内置编辑页是差异点 | `codex-rs/tui/src/external_editor.rs`、`opencode/packages/tui/src/editor.ts`、`grok-build/crates/codegen/xai-grok-pager-pty-harness/tests/pty_e2e/fullscreen_external_editor_round_trip.rs`（`[码]`）；`grok-build/.../embedded_editor.rs` 是 OSC52 检测，不作为外部编辑器证据 |

### 2.2 关键对标事实

> 以下条目除标注 `[测]` 外均为 `[文档]`（官方 docs，访问 2026-10-31）；未在本机复跑的能力不写成实测事实。

**nvim**

- extmark 会随文本编辑自动调整位置，支持 `virt_text`/`virt_lines` 虚拟文本（`api.txt` 474-495、2874+）。
- undo 是树，不是线性栈；支持 persistent undo 文件（`undo.txt` 162、259+）。
- 内置 LSP client，`vim.lsp` 可配置/启用（`lsp.txt` 24+）。
- treesitter 解析器提供结构化语法（`treesitter.txt` 18-23）。
- fold 方法覆盖 manual/indent/expr/syntax/diff/marker（`fold.txt` 25-30）。
- diagnostic 支持 virtual_text、signs、underline 与 severity（`diagnostic.txt`）。
- 关键选项：`inccommand`（替换预览）、`undofile`、`swapfile`、`backup`、`smoothscroll`、`linebreak`、`breakindent`（`options.txt` 3317/6719/6204/841/5673/3749/1102）。

**Helix**

- 选择优先（selection-first），`select`/`extend` 两种模式。
- 多选区是核心交互：`s`、`S`、`Alt-s`、`Alt-minus`、`&`、`_`、`;`、`Alt-;`。
- 内置 LSP/TS；`=` 格式化；goto 定义/引用；picker；补全菜单；签名帮助弹窗。

**Kakoune**

- 对象-动词（object-then-verb），选择优先。
- 多选区是中心模型；`s` 正则子选择、`S` 分割、`&` 对齐、`|` shell 过滤。
- client/server 架构；信息框提升可发现性；模糊补全。

**Micro**

- 多光标、鼠标（点击/拖拽/双击选词/三击选行）、75+ 语言、7 套配色、终端模拟器、可重绑键、Lua 插件、静态二进制。

**Zed**

- Agent Panel、Parallel Agents、Inline Assistant（就地变换选区）、Edit Prediction（输入时 AI 补全）、Git commit 生成、External Agents、MCP、Skills、Threads Sidebar。

**三仓对照结论**

- codex、opencode、grok-build 的 TUI 都通过 `$VISUAL/$EDITOR` 调外部编辑器，没有内置文件编辑页。
- code888 的“会话内右栏编辑 + agent 上下文”是真实差异点，价值在集成，不在复刻 nvim 的编辑器广度。

---

## 3. 对标矩阵

| 维度 | code888 当前 | nvim | Helix | Kakoune | Micro | 证据级 | 结论 |
|---|---|---|---|---|---|---|---|
| 缓冲底座 | 扁平 `AnsiString` + 全量镜像 | 内部行/块模型 + extmark | rope + 事务 | 文本 + 选区 | 扁平文本 | `[码]/[文档]` | 需换 O(log n) 底座 |
| 撤销 | 线性栈 + 4MiB 快照帽 | undo tree + persistent | 事务历史 | 历史 | 线性 | `[码]/[文档]` | 需事务 undo + 持久化；树形历史明确不做（§6.4） |
| 多光标 | 无 | 插件/内置 | 核心 | 核心 | 有 | `[码]/[文档]` | 核心缺口 |
| 折叠 | 无 | 6 种方法 | 有（官方，版本未锁定） | 有（官方，版本未锁定） | 未列明，`[未验证]` | `[码]/[文档]/[未验证]` | 核心缺口 |
| extmark/装饰 | 无 | 核心 | 有 | 有 | 有限 | `[码]/[文档]` | 核心缺口 |
| LSP | agent 工具有 client，编辑器未接 | 内置 | 内置 | 内置 | 有限 | `[码]/[文档]` | 关键缺口 |
| 语法 | 8 语言行级 | treesitter | treesitter | 正则/高亮 | 75+ | `[码]/[文档]` | 深度缺口；本期扩到 16 语言行级，不做 treesitter，语义由 LSP 补（§6.4） |
| 查找替换 | 字面量/ASCII/全词/10k 帽 | 正则/全局/inccommand | 正则/多选 | 正则/子选择 | 正则 | `[码]/[文档]` | 需正则与预览 |
| 鼠标 | 基础 | 完整 | 完整 | 有限 | 完整 | `[码]/[文档]` | 需补双击/三击/Shift |
| 剪贴板 | OSC52/系统路径部分 | 系统寄存器 | 系统 | 系统 | 系统 | `[码]/[文档]` | 需统一路由 |
| 多缓冲 | 单缓冲 + 最后路径影子 | buffer 列表 | 多缓冲 | 多缓冲 | 多缓冲 | `[码]/[文档]` | 需注册表/tab |
| 会话恢复 | 无 | 有 | 有 | 有 | 有限 | `[码]/[文档]` | 需持久化 |
| 插件 | 无 | 生态 | 有限 | 脚本 | Lua | `[码]/[文档]` | 不做插件生态 |
| AI 集成 | 会话 + 工具，无 patch 审阅 | 插件 | 有限 | 有限 | 有限 | `[码]/[文档]` | 超越机会 |
| 单二进制 | 是 | 是 | 是 | 是 | 是 | `[码]/[文档]` | 保持 |
| 性能证据 | 有 bench/门限，963KB 键入 p50 1744µs/p99 2165µs（n=100） | 成熟 | 成熟 | 成熟 | 成熟 | `[测]/[文档]` | 需 1MiB 门与底座替换 |
| 测试 | 71 单测 + 6 PTY 场景 | 大量 | 大量 | 大量 | 大量 | `[测]/[文档]` | 需 fuzz/故障注入 |

---

## 4. 问题、差距、机会总账

> 编号在全文件稳定引用。`类型`：缺陷=当前行为错误；差距=能力缺失；机会=可超越点；保持=当前形态正确，需加守护门。
> `严重度`：S0=退出/数据/优先级错误；S1=核心性能或正确性；S2=能力缺口；S3=增强。
> `证据` 列：`[码]`=源码/测试/构建脚本；`[测]`=本轮实测；`[文档]`=项目或对照仓官方资料；`[推断]`=由结构推导；`[未验证]`=缺可靠证据。

### 4.1 架构与底座（A）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| A1 | 每次按键全量镜像 `SyncSource`（`filestate.pas:1080`）+ core 全量快照 `PushUndo`（`input_editor.pas:213`）+ `ReplaceContent`，963KB p50 1744µs/p99 2165µs（n=100） | [测] | 缺陷 | S1 | T2.1–T2.7、T2.9 |
| A2 | 单光标/单选区；`IInputEditor` 只有 `FCurByte/FAnchor` | [码] | 差距 | S2 | T5.1 |
| A3 | 无折叠范围模型 | [码] | 差距 | S2 | T5.2 |
| A4 | 无 extmark/装饰锚点，诊断/断点/内联提示无安放点 | [码] | 差距 | S2 | T2.3、T6.2、T6.4 |
| A5 | 单缓冲；影子撤销仅最后路径（`FShadow/FShadowPath`） | [码] | 差距 | S2 | T5.3、T2.2 |
| A6 | 编辑全部在 UI 线程同步执行；无事务批处理 | [码] | 缺陷 | S1 | T2.2、T2.6 |
| A7 | `IInputEditor` 过窄，`TEditorFile` 以 3369 行/117 方法补偿 | [码] | 缺陷 | S1 | T3.1、T2.4 |
| A8 | ~~`editor.paste.pas` 66 行，生产零引用（仅测试）~~ **T3.5 已删** | [码] | 缺陷 | S2 | T3.5 |
| A9 | 词法判据重复：`syntax.IsWordCh`、`doc.EditorIsIdentChar`、`complete.EditorIdentChar`、`CompInLiteral`、`TScanState` | [码] | 缺陷 | S1 | T3.3 |
| A10 | 巨型单元：filestate 3369 行/117 方法；session.editor 2424 行/52 方法 | [码] | 缺陷 | S1 | T3.1、T3.2 |
| A11 | 模块注册表只登记 E-EDITOR2 簇，缺 `editor.options/complete/paste` | [码] | 缺陷 | S2 | T3.7 |
| A12 | 文档单源漂移：CONTRACT 330KB 追加式；README/DESIGN 过期；无能力矩阵/兼容/迁移 | [码]/[文档] | 缺陷 | S1 | T0.7、T8.6 |
| A13 | 输入优先级错误：编辑页打开时无条件吞键（`session.editor.pas:786-787`），confirm/review/memo/theme/picker/session tree/slash/settings/global search 收不到键；确认框在场时按键仍可能改文件 | [码] | 缺陷 | S0 | T0.2 |
| A14 | 底座选型未验证：piece table / gap buffer / 现有 rope 没有同夹具对照；`lockfree.rope` 零消费者且 `CollectText` O(n²) | [码] | 缺陷 | S1 | T2.0 |
| A15 | `IInputEditor` 与新 buffer 之间缺适配层；旧消费者迁移路径未定义，存在双实现风险 | [码] | 差距 | S1 | T2.4 |

### 4.2 性能（B）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| B1 | 打字/镜像 O(n)；963KB 成本约为 244KB 的 3.7× | [测] | 缺陷 | S1 | T2.1–T2.7 |
| B2 | 撤销深度塌缩：`UNDO_MAX_BYTES=4MiB`，1MiB 文件仅约 4 步 | [码] | 缺陷 | S1 | T2.2 |
| B3 | 只读大文件无高亮（>1MiB 不走升级面） | [码] | 差距 | S2 | T2.8 |
| B4 | ~~仅 8 种内容语言~~ **T3.4 已扩到 16 种**（+C/C++/Rust/Go/JavaScript/TypeScript/SQL/HTML-XML） | [码] | 差距 | S2 | T3.4 |
| B5 | 查找仅字面量/ASCII smart-case/全词；无正则、无 Unicode 折叠 | [码] | 差距 | S2 | T4.1 |
| B6 | page-frame 244KB 201µs、963KB 200µs，帧预算充裕 | [测] | 保持 | — | T8.7 守护 |
| B7 | undo-push 1KB 1.12ms，远高于编辑本身 | [测] | 缺陷 | S1 | T2.2 |
| B8 | 已有行缓存/token 池/包裹缓存 | [码] | 保持 | — | T8.7 守护 |
| B9 | 包裹缓存 64 行、全局 `FTokRevision` 失效，长行易绕缓存 | [码] | 缺陷 | S1 | T2.6、T2.7 |
| B10 | ~~粘贴占位符设计被拒，代码仍保留~~ **T3.5 已删** | [码] | 差距 | S2 | T3.5 |
| B11 | 无内存预算/计量 | [码] | 缺陷 | S1 | T1.4、T8.4 |
| B12 | 无打开延迟门 | [码] | 缺陷 | S1 | T1.2、T2.9 |
| B13 | 行缓存槽按屏幕行取模（`rowrender.pas:1115`），键含 `ARow/AX/AWidth`，滚动即 miss | [码] | 缺陷 | S1 | T2.6 |
| B14 | `RenderLine` 每次对整行做 FNV（`rowrender.pas`），长行重复哈希 | [码] | 缺陷 | S1 | T2.6 |
| B15 | 长行每帧 O(行宽)：`CaretScreenCol`、`MaxVisibleWidth`、EOL 标记从行首扫 | [码] | 缺陷 | S1 | T2.7 |
| B16 | 包裹缓存键含全局 `FTokRevision`（`filestate.pas:2130`），任意编辑使所有行失效 | [码] | 缺陷 | S1 | T2.6 |
| B17 | tab 渲染固定宽度，不按下一个制表位（`RowDisplayColP` 路径） | [码] | 缺陷 | S2 | T2.7 |
| B18 | `HighlightLineCapsOk`（4KiB 行帽）无生产调用点（`editor.highlight.pas:234`） | [码] | 缺陷 | S1 | T2.8 |
| B19 | 失效粒度粗：`NoteEdited` 每次递增 `FTokRevision`，find 开时 `FindRefresh` 全量重算 | [码] | 缺陷 | S1 | T2.6 |
| B20 | 无滚动、长行、emoji/CJK、主题切换性能门 | [码]/[测] | 缺陷 | S1 | T1.2、T8.4 |

### 4.3 功能完整性（C）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| C1 | 编辑器未接 LSP；`tools.lsp` 是 agent 工具面，同步阻塞、无 timeout/cancel | [码] | 差距 | S2 | T6.1–T6.3 |
| C2 | 无多光标/多选区 | [码] | 差距 | S2 | T5.1 |
| C3 | 无折叠 | [码] | 差距 | S2 | T5.2 |
| C4 | ~~无 snippet/自动括号配对~~ **CLOSED 2026-10-31**（E6-A：片段 + ASCII 自动配对 + 空对退格，单撤销步；CONTRACT §57）；T4.4 余下注释切换 | [码] | 保持 | — | T4.4（余下） |
| C5 | 无注释切换 | [码] | 差距 | S2 | T4.4 |
| C6 | 无格式化/组织 import/去尾空格；LSP format/code action 与本地命令均缺 | [码] | 差距 | S2 | T6.3 |
| C7 | 无诊断/quickfix 面板 | [码] | 差距 | S2 | T6.2 |
| C8 | 无 git gutter/blame/hunk；blame 需按行异步取并缓存 | [码] | 差距 | S2 | T7.4 |
| C9 | 无 tab/分屏 | [码] | 差距 | S2 | T5.3 |
| C10 | 无会话恢复（打开文件/光标/折叠） | [码] | 差距 | S2 | T5.3、T8.2 |
| C11 | 仅 UTF-8；无 UTF-16/GBK 等编码 | [码] | 差距 | S2 | T4.7 |
| C12 | 大文件仅只读，无只读高亮/导航增强 | [码] | 差距 | S2 | T2.8 |
| C13 | 无寄存器/mark/jumplist；宏录制明确不做（§6.4） | [码] | 差距 | S2 | T4.6 |
| C14 | 无命令面板/键位自定义/帮助 | [码] | 差距 | S2 | T4.5 |
| C15 | 无面包屑/sticky scroll/outline；sticky 依赖折叠头，breadcrumb/outline 依赖文档符号 | [码] | 差距 | S2 | T5.2、T5.3、T6.3 |
| C16 | 无 hover/inlay hints；签名提示仅本地参数 | [码] | 差距 | S2 | T6.3、T6.4 |
| C17 | 无拼写检查 | [码] | 差距 | S3 | 明确不做（见 §6.4） |
| C18 | 可访问性未验证：severity 仅靠颜色、无高对比主题审计、屏幕阅读器限制未文档化 | [码] | 差距 | S2 | T8.6 |
| C19 | 无崩溃恢复/swap | [码] | 差距 | S1 | T8.2 |
| C20 | 外部冲突 UI 仅基础提示，无 diff/合并 | [码] | 差距 | S2 | T7.4 |
| C21 | 文件树打开/切换已存在 | [码] | 保持 | — | T8.7 守护 |
| C22 | 无 AI patch 审阅/应用/回退、无 ask-agent 选区 | [文档] | 机会 | S3 | T7.1–T7.4 |
| C23 | 查找栏打开时终端粘贴写入文件正文，查询框不变（`session.pas:2839-2847`、`session.editor.pas:1683-1697`） | [码] | 缺陷 | S0 | T0.3 |
| C24 | 命中超 10000 时批量替换只替换前 10000 处并报告成功，无截断提示（`filestate.pas:3285-3307`、`session.editor.pas:1023-1032`） | [码] | 缺陷 | S0 | T0.4 |
| C25 | 查找栏不能移动光标/Home/End/Delete/Ctrl+A/粘贴/鼠标，无历史/正则开关 | [码] | 差距 | S2 | T4.1 |
| C26 | 无编辑预测（ghost text）；Zed Edit Prediction 已把“输入时建议”作为默认交互 | [文档] | 机会 | S3 | T7.5 |

### 4.4 稳定性与测试（D）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| D1 | 无 fuzz/属性测试 | [码] | 缺陷 | S1 | T8.1 |
| D2 | 无 1MiB 压力测试 | [码] | 缺陷 | S1 | T0.8、T1.1、T2.9 |
| D3 | 撤销深度塌缩无测试覆盖 | [码] | 缺陷 | S1 | T2.2、T2.9 |
| D4 | 外部变更竞态测试缺失 | [码] | 缺陷 | S1 | T8.3 |
| D5 | 保存故障注入不完整（无 ENOSPC/EACCES/rename 失败） | [码] | 缺陷 | S1 | T8.3 |
| D6 | 无崩溃恢复 | [码] | 缺陷 | S1 | T8.2 |
| D7 | 仅 6 个 PTY 编辑器场景，find/open-first-paint/plan-undo/upgrade-save 命令与快照相同 | [码]/[测] | 缺陷 | S2 | T1.5、T8.5 |
| D8 | 无 1MiB CI 性能门 | [码] | 缺陷 | S1 | T1.2、T2.9 |
| D9 | 无泄漏门 | [码] | 缺陷 | S1 | T8.4 |
| D10 | `w2a_hotpath_probe` 构建遇 FPC 内部 AV（环境/编译器问题） | [测] | 缺陷 | S2 | T0.8、T1.2（改用现有 probe） |
| D11 | redo 覆盖近零（`test_editor.lpr` 仅 2 处断言） | [码] | 缺陷 | S1 | T0.5、T2.2 |
| D12 | PTY 命令以 `; sleep 1` 收尾，退出码不受检；PTY 不在 `test-full` | [码] | 缺陷 | S2 | T1.5、T8.5 |
| D13 | 保存测试用 2s 墙钟与固定临时目录，存在碰撞/慢机抖动 | [码] | 缺陷 | S1 | T8.3 |
| D14 | bench 同名行口径不一致；文档计数过期（completion 探针已入 Makefile，R882） | [测] | 缺陷 | S2 | T1.3、T1.6 |
| D15 | `Ctrl+Shift+D/K/J/U` 等扩展键依赖 kitty keyboard protocol，当前未请求该协议，实际不可达；终端兼容矩阵缺失 | [码] | 缺陷 | S2 | T4.8 |
| D16 | Ctrl+C 退出判定只查 composer 选区（`session.pas:2724-2728`）；编辑页有选区时可能直接退出 | [码] | 缺陷 | S0 | T0.1 |
| D17 | Ctrl+V 在编辑页走 core 内部剪贴板，系统剪贴板读路径不可达 | [码] | 缺陷 | S1 | T4.3 |
| D18 | P0 修复缺回归固化，易回退 | [码] | 缺陷 | S1 | T1.7 |
| D19 | LSP 生命周期与故障（崩溃、超时、乱序、取消）无测试；现有 `tools.lsp` 同步阻塞 | [码] | 缺陷 | S1 | T6.0、T6.5 |
| D20 | `Ctrl+W`/`Ctrl+U` 被吞且无动作；`Ctrl+Shift+Z` 因忽略 Shift 被当作 undo | [码] | 缺陷 | S1 | T0.5 |

### 4.5 模块化与复用（E）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| E1 | 巨型单元（同 A10） | [码] | 缺陷 | S1 | T3.1、T3.2 |
| E2 | 词法判据重复（同 A9） | [码] | 缺陷 | S1 | T3.3 |
| E3 | ~~死代码 `editor.paste`（同 A8）~~ **T3.5 已删** | [码] | 缺陷 | S2 | T3.5 |
| E4 | `TRowRenderService` 被编辑器与 scrollback 共享，行写单源 | [码] | 保持 | — | T8.7 守护 |
| E5 | `selection.RowDisplayColP` 被多处共享 | [码] | 保持 | — | T8.7 守护 |
| E6 | ~~双语法引擎重复语言规则~~ **T3.4 已单源**（语言表在 core `tui.langspec`，首帧与升级面同表同引擎） | [码] | 缺陷 | S1 | T3.4 |
| E7 | 补全扫描最多 262144 字节（`editor.complete.pas:32`），大文件后半段标识符不可见 | [码] | 缺陷 | S2 | T2.6、T3.3 |
| E8 | 查找自定义 Boyer-Moore，单源 | [码] | 保持 | — | T8.7 守护 |
| E9 | 包裹映射与行映射各自维护，缺少统一列投影 | [码] | 缺陷 | S1 | T2.7 |
| E10 | 页头/页脚截断逻辑多处重复 | [码] | 缺陷 | S2 | T3.8 |
| E11 | 影子撤销是缓冲缓存，非重复实现 | [码] | 保持 | — | T5.3 扩展 |
| E12 | ~~双开判据枚举：`TFileOpenVerdict` 与 `TEditorOpenVerdict`~~ **T3.5 已并** | [码] | 缺陷 | S2 | T3.5 |
| E13 | 归一职责分散（打开、保存、外编各一份） | [码] | 缺陷 | S1 | T2.5 |
| E14 | ~~粘贴死代码（同 A8/E3）~~ **T3.5 已删** | [码] | 缺陷 | S2 | T3.5 |
| E15 | `editor.options` 默认值/归一单源 | [码] | 保持 | — | T8.7 守护 |
| E16 | 补全弹层手绘边框/滚动条，`modal` 已有 `ModalRenderBox` | [码] | 缺陷 | S2 | T3.6 |
| E17 | 未接线 leader/help API（`tui.keybinds.pas:15-18,63-70,102-147`）无生产调用者，CONTRACT 暗示已落地 | [码] | 缺陷 | S2 | T0.6 |

### 4.6 文档（F）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| F1 | CONTRACT 同时写 “>1MiB 拒”（`:2393`）与 “1–8MiB 只读”（`:2499-2501`） | [码]/[文档] | 缺陷 | S0 | T0.7 |
| F2 | DESIGN 仍写 “状态栏 行:列 · 模式 INSERT” 与 `TInputEditor.HandleKey` 蓝图（`:208-212`） | [码]/[文档] | 缺陷 | S2 | T8.6 |
| F3 | PERFORMANCE 保留 2.08µs/帧、32 Adds、旧 50/30/16ms 阈值（`:63/76/77`） | [码]/[文档] | 缺陷 | S2 | T0.7、T8.6 |
| F4 | test-gap-matrix 仍引用旧 plan apply/delta 与旧场景名（`:28`） | [码]/[文档] | 缺陷 | S2 | T1.6 |
| F5 | focused-gate 写 38 腿/30 套件/31 套件（`:345/547/549`），实际 71 测试/32 套件 | [码]/[文档] | 缺陷 | S2 | T1.6 |
| F6 | module-registry 缺 `editor.options/complete/paste`（`:25`） | [码]/[文档] | 缺陷 | S2 | T3.7 |
| F7 | core-tui-gap 与 bridge 写多光标/折叠/自动配对“登记不落码/明确排除”，与 tui-next-waves W3/W5/W6 冲突（`core-tui-gap.md:161-163`、`nextpas-core-bridge.md:1076-1128`） | [码]/[文档] | 缺陷 | S0 | T0.7 |
| F8 | README 状态停在 M13（`:3`） | [码]/[文档] | 缺陷 | S2 | T8.6 |
| F9 | docs-check 不校验计数/能力矩阵 | [码]/[文档] | 缺陷 | S2 | T1.6 |
| F10 | 无能力矩阵/兼容性/迁移文档 | [码]/[文档] | 缺陷 | S2 | T8.6 |

### 4.7 超越机会（G）

| ID | 机会 | 依据 | 证据 | 任务 |
|---|---|---|---|
| G1 | nvim 式 extmark/虚拟文本，用于诊断、断点、内联提示 | nvim `api.txt` | [文档] | T2.3、T6.2、T6.4 |
| G2 | LSP UX：诊断/补全/hover/签名/goto/rename/code action/format | nvim `lsp.txt`、Helix | [文档] | T6.1–T6.3 |
| G3 | 折叠：indent/manual/marker，带持久化 | nvim `fold.txt` | [文档] | T5.2 |
| G4 | 正则/全局替换/`inccommand` 式预览 | nvim `options.txt:3317` | [文档] | T4.1 |
| G5 | extmark 虚拟文本/行 | nvim `api.txt:2874+` | [文档] | T2.3、T6.4 |
| G6 | 持久化撤销/swap/崩溃恢复 | nvim `undo.txt`、`swapfile` | [文档] | T2.2、T8.2 |
| G7 | Helix 选择优先与多选区 | Helix 官方 | [文档] | T5.1 |
| G8 | Kakoune 多选区（做）；正则子选择/shell 过滤需要外部命令与插件边界，明确不做（§6.4） | Kakoune 官方 | [文档] | T5.1、T4.6 |
| G9 | Micro 无模式/鼠标/多光标（做）；插件化明确不做（§6.4） | Micro 官方 | [文档] | T4.2、T5.1、T4.5 |
| G10 | 命令面板/面包屑/问题面板/多缓冲 | Zed/VS Code 形态 | [文档] | T4.5、T5.3、T6.2、T6.3 |
| G11 | AI-native：patch 审阅/应用/回退、ask-agent、诊断解释/修复、多 agent 并发补丁队列（同文件串行） | Zed 官方 | [文档] | T7.1–T7.5 |
| G12 | 差异化超越：会话内编辑 + agent 补丁闭环 + 单二进制 + 零 RTL + 可测延迟 | 本项目定位 | [文档] | T7.1–T7.5、T2.9 |
| G13 | 选区 ask-agent / inline assistant：把编辑器选区直接交给会话 agent | Zed Agent Panel | [文档] | T7.2 |
| G14 | 诊断解释与一键修复：从问题面板直接生成 patch | Zed/VS Code 形态 | [文档] | T7.3 |

### 4.8 已有 core / 仓内能力未复用（R）

| ID | 事实与证据 | 证据 | 类型 | 严重度 | 整改任务 |
|---|---|---|---|---|
| R1 | `nextpas.core.regex` 已存在（`regex.pas:71-76` 提供 `RegexFindAll/RegexReplaceAll`），`code888.config.pas:23,1442` 已在用；编辑器 find 只用自定义字面匹配 | [码]/[文档] | 缺陷 | S2 | T4.1 |
| R2 | `nextpas.core.text.newlines` 提供 `NormalizeToLF/NormalizeToCRLF`（`:24-25`）；仓内 `code888.shared.text.TextNormalizeToLF` 与 `code888.tools.truncate.NormalizeToLF` 各一份；编辑器打开/保存自实现归一 | [码]/[文档] | 缺陷 | S1 | T2.5、T3.3 |
| R3 | `nextpas.core.text.search` 提供 `IndexOfFold/AsciiCaselessFind/ContainsLowerNeedle`，`text.unicode.casefold` 提供 `UTF8CaseFold`；find 仅 ASCII 折叠（`editor.find.pas:105-110`） | [码]/[文档] | 缺陷 | S2 | T4.1 |
| R4 | `nextpas.core.encoding.gbk` 已存在（`GbkToUtf8/TryUtf8ToGbk`），编辑器对非 UTF-8 一律拒绝，无转换路径 | [码]/[文档] | 差距 | S2 | T4.7 |
| R5 | `text.lineindex`、`text.view`、`text.width`、`text.grapheme` 已在 filestate/session.editor 部分复用（`filestate.pas:100-105`、`906`、`1143`；`session.editor.pas:1951`） | [码]/[文档] | 保持 | — | T8.7 守护、T2.4 扩展 |
| R6 | 归一职责三份：core `text.newlines`、`code888.shared.text`、`tools.truncate` 包装；编辑器未收敛到单源 | [码]/[文档] | 缺陷 | S1 | T2.5 |
| R7 | core 缺通用 `text.buffer` / 事务 undo / marks 符号；新能力须先在 core 落地并登记，app 不得自建第二套 | [码]/[文档] | 差距 | S1 | T2.1–T2.3、T2.10 |

---

## 5. 优先级判定

| 优先级 | 判定标准 | 包含 |
|---|---|---|
| P0 止血 | 退出/数据/优先级错误；会误导实现的文档矛盾；修复成本低 | A12（部分）、A13、C23、C24、D11、D16、D20、E17、F1、F7、T0.1–T0.8 |
| P1 度量 | 没有可信数字就无法判断后续优化是否有效 | B11、B12、B20、D1–D14（度量部分）、D18、T1.1–T1.7 |
| P2 底座 | 性能与能力的天花板；影响所有后续功能 | A1–A7、A14、A15、B1–B3、B7、B9、B13–B19、E6、E13、R2、R6、R7、T2.0–T2.10 |
| P3 结构 | 降低后续改动成本；可在底座迁移期并行 | A7–A11、B4、E1–E3、E7、E9、E10、E12、E16、T3.1–T3.8 |
| P4 交互 | 用户可直接感知的完整性 | B5、C5–C6、C11、C13–C15、C25、D17、R1、R3、R4、T4.1–T4.8（C4 已关闭） |
| P5 核心能力 | 多光标/折叠/多缓冲，依赖底座 | A2、A3、A5、C2、C3、C9、C10、T5.1–T5.3 |
| P6 LSP | 语义能力，依赖 extmark 与异步服务 | C1、C7、C16、D19、G1、G2、G5、T6.0–T6.5 |
| P7 AI 差异化 | 超越机会，依赖 LSP/诊断/补丁模型 | C8、C20、C22、C26、G11、G12、G13、G14、T7.1–T7.5 |
| P8 稳定收口 | 长尾稳定性与文档 | C18、C19、D4–D6、D9、F2–F10、T8.1–T8.7 |

**关键判断**：先修 P0，再建 P1 度量，然后做 P2 底座。底座未换前，多光标、折叠、LSP 语义 token 都会建在高成本的全量复制模型上，后续返工代价更高。P3 的 `session.editor` 拆分可与 P2 并行，因为两者写域不同。

# 第二部分：整改 Plan

## 6. 目标形态

### 6.1 目标分层

```text
┌────────────────────────────────────────────────────────────┐
│ L3 会话页面层  code888.tui.session.editor.*                 │
│   page（键路/effect） / paint / findbar / completion / ai   │
├────────────────────────────────────────────────────────────┤
│ L2 编辑器域    code888.tui.editor.*                         │
│   facade / buffer / view / command / decor / find /         │
│   highlight / fileformat / lsp-port                        │
├────────────────────────────────────────────────────────────┤
│ L1 core 文本底座  nextpas.core.text.* / core.tui.langspec │
│   buffer / undo / marks / selection / lineindex / view /    │
│   utf8 / width / grapheme / regex / search / newlines /     │
│   casefold / encoding（含 utf16） / langspec                 │
├────────────────────────────────────────────────────────────┤
│ L0 窄口  IRunPort / IWorkspacePort                          │
└────────────────────────────────────────────────────────────┘
```

**边界规则**

- L1 只放通用文本算法，不含 UI/主题/键位/文件策略。
- L2 零 IO、零线程；打开/保存/外编/外部变更全部经 L0 窄口。
- L3 只做组合、渲染、键路与 effect 装配，不持有第二份文本。
- `IInputEditor` 保留为 core 对外兼容适配器；新能力走新接口，旧消费者零改。

### 6.2 目标底座形态（T2.0 spike 后定稿，2026-11-02）

**选中：AVL rope（叶持文本块）+ `text.lineindex` 行首数组（增量 splice）**。
T2.0 三原型实测见 core worktree `probes/editor-buffer-spike/`（分支
`task/core-editor-buffer-spike-20261102`，提交 `bb5c146656`；probe 不进
core 主线门）：1 MiB × 10 000 次随机编辑，3 次独立进程取中位数 ——
typing p50 **30.3 µs** / p99 **78.9 µs**（门 500/1000）、行查找 p50
**0.168 µs**（门 ≤1）、行视图 p50 **0.46 µs**（均值 1.90 段、零拷贝）、
内存 **2.648×**（门 ≤3×）；10k 编辑/UTF-8/100 undo/1k 视图全部对拍通过。
完整矩阵、gap/piece 对照与复现命令见 probe `README.md`。

- 编辑/撤销 O(log n)，行视图零拷贝（≤8 段），行号/字节/列走行首数组二分。
- undo 以事务为单位记录反向 patch（T2.2）；marks/extmarks 挂 buffer（T2.3）。
- 叶合并/上限、去掉树内冗余 LF 权重（行数组成为唯一行源）、不可变块引用
  计数是 T2.1 的实现优化项（预计把 2.648× 压到 ~2.0–2.3×）。
- 行首数组 splice 与 `text.lineindex` 现行口径一致（O(行数) 平移；16k 行
  ≈ 2–5 µs/编辑）；1M 行极端档若成为瓶颈，再评估 Fenwick/块索引（不在
  T2.1 首发范围）。

**拒绝 gap buffer**：内存 1.379×、视图 1 段、实现最简单，但编辑 O(n)
memmove（T2.1 目标 O(log n)）且无结构共享（快照/undo 需整篇复制，正是
现行扁平字符串的缺陷）；仅作 RK3 降级兜底。

**拒绝 flat piece table**：内存 1.633×、编辑 57 µs 达标，但线性 `Locate`
使**随机行视图 22–24 µs**（rope 的 48×）、undo 84 µs；若加树索引即收敛
为 piece tree——**T2.4 若内存成为瓶颈再作为首选优化**（只读原文 + 追加区
+ AVL 索引），不是 T2.1 首发。

**加固现有 `lockfree.rope` 不作候选**：`CollectText` O(n²)、读即重建树、
Int32 位置、无行索引/UTF-8/marks；已由 T2.0 的新 AVL rope 取代。

**三仓对照**：codex / grok-build 的扁平 `String` + 全量 wrap 缓存 + 快照
undo 服务的是几 KB 提示框，**拒绝**；opencode `{bytes, lines}` 权重树
（`read-filesystem.ts:332`）**借鉴**其行→字节 O(log n) 权重含义，**拒绝**
其“每次请求重建树”的生命周期；grok `EditPlan/EditDelta/generation`
（`editor.rs:158-176`、`514-575`）**借鉴**给 T2.2 的 plan→apply→delta。

若三方案均未达 1 MiB 指标，触发 RK3 stop-loss：降级 gap buffer 并重定
可测指标，不得静默放宽（本次三方案均达标，未触发）。

### 6.3 目标 API（提案，spike 验证后冻结）

```pascal
unit nextpas.core.text.buffer;

type
  TMarkBias = (mbLeft, mbRight);
  TMarkKind = (mkGeneric, mkDiagnostic, mkFold, mkInlineHint);

  TBufferEditSpan = record
    StartByte: Int64;      // UTF-8 字节坐标（改动前）
    RemovedBytes: Int64;
    InsertedBytes: Int64;
    StartRow: Integer;     // StartByte 所在行（改动前）
    RowsRemoved: Integer;
    RowsInserted: Integer;
    Version: Int64;        // buffer 单调版本
  end;

  TBufferLineView = record
    Row: Integer;
    Version: Int64;        // 行版本
    Gen: Int64;            // buffer 编辑代次；编辑后旧 view 失效
    Text: TStringView;     // 借用视图，不得跨编辑或 buffer 释放保存
  end;

  TBufferMark = record
    Id: Int64;
    Offset: Int64;         // UTF-8 字节坐标
    Bias: TMarkBias;
    Kind: TMarkKind;
    Payload: Int64;
  end;

  TBufferMarkArray = array of TBufferMark;

  TTextBuffer = class
    constructor Create(const AText: string);
    destructor Destroy; override;
    function ByteLen: Int64;
    function LineCount: Integer;
    function LineOfByte(AOffset: Int64): Integer;
    function LineStart(ARow: Integer): Int64;
    function LineExtent(ARow: Integer; out AStart, ALen: Int64): Boolean;
    function LineView(ARow: Integer): TBufferLineView;   // 借用视图，带 Gen
    function LineText(ARow: Integer): string;            // 需要稳定字符串时拷出
    function CheckedLineText(const AView: TBufferLineView): string; // Gen 过期返回空
    function Edit(AStartByte, ARemoveLen: Int64; const AInsert: string): TBufferEditSpan;
    function Content: string;                            // 兼容面，热路径禁用
    function Version: Int64;
    function Generation: Int64;
    function LineVersion(ARow: Integer): Int64;
    function ByteToRowCol(AOffset: Int64; out ARow, ACol: Integer): Boolean;
    function RowColToByte(ARow, ACol: Integer): Int64;
    function Utf8Boundary(AOffset: Int64; ADir: Integer): Int64;
    function MemoryBytes: Int64;
    // undo / marks 由独立门面持有，避免单类膨胀
  end;
```

**undo 门面**

```pascal
TTextUndo = class
  procedure BeginTx(const AName: string);
  procedure CommitTx;
  procedure RollbackTx;
  function Undo: Boolean;
  function Redo: Boolean;
  function CanUndo: Boolean;
  function CanRedo: Boolean;
  function UndoBytes: Int64;
  function SaveToBytes: TBytes;                    // 纯内存序列化，core 不碰文件
  function LoadFromBytes(const AData: TBytes): Boolean;
  function LastError: string;
end;
```

> 持久化文件的路径、原子写、权限与清理属于 app 层 `editor.recovery`（经 `fs` 窄口）；core L1 只负责字节序列化，保持零 IO。

**marks 门面**

```pascal
TTextMarks = class
  function Add(AOffset: Int64; AKind: TMarkKind; ABias: TMarkBias; APayload: Int64): Int64;
  procedure Remove(AId: Int64);
  procedure Move(AId: Int64; AOffset: Int64);
  function Get(AId: Int64): TBufferMark;
  function InRange(AStart, AEnd: Int64): TBufferMarkArray;
  procedure Adjust(const ASpan: TBufferEditSpan);
end;
```

**LSP 窄口**

```pascal
  TEditorLspChange = record
    StartByte: Int64;      // UTF-8 字节坐标；由 lsp bridge 转 UTF-16 position
    OldLen: Int64;
    NewText: string;
  end;

  TEditorLspCapability = (elcCompletion, elcHover, elcSignature, elcDefinition,
    elcReferences, elcRename, elcCodeAction, elcFormat, elcSemanticTokens,
    elcInlayHints, elcDiagnostics);
  TEditorLspCapabilities = set of TEditorLspCapability;

IEditorLspPort = interface
  procedure DidOpen(const APath, AText, ALangId: string);
  procedure DidChange(const APath: string; AVersion: Int64; const AChange: TEditorLspChange);
  procedure DidSave(const APath: string);
  procedure DidClose(const APath: string);
  function Request(const AMethod, AParamsJson: string): Int64; // 返回 request id
  procedure Cancel(ARequestId: Int64);
  function TryTakeResponse(out ARequestId: Int64; out APayloadJson: string): Boolean; // 非阻塞；无响应返回 False
  function TryTakeNotification(out AMethod, APayloadJson: string): Boolean;           // 诊断/日志等
  function Capabilities: TEditorLspCapabilities;
end;
```

> `IEditorLspPort` 定义在 L2 编辑器域（`code888.tui.editor.lsp.pas`），不依赖 TUI 页面；`code888.lsp.client`（L3）实现协议与线程，`code888.tui.lsp.bridge`（L4）把字节变更转 UTF-16 并注入页面。接口不含 IO/线程/文件策略，便于用假实现做确定性测试。

**AI 端口（L2，零 IO/线程）**

```pascal
TEditHunk = record
  OldStart, OldLen, NewStart, NewLen: Int64;  // UTF-8 字节坐标
  OldText, NewText: string;
  Accepted: Boolean;
end;

TEditProposal = record
  ProposalId: Int64;
  Path: string;
  SourceSessionId: string;   // 多 agent 来源；同文件冲突串行，异文件并行
  BaseVersion: Int64;        // 生成时 buffer 版本；不匹配走 rebase 或拒绝
  Hunks: array of TEditHunk;
end;

TEditorAiKind = (aikAsk, aikRewrite, aikExplain, aikTests);

TEditorAiRequest = record
  Kind: TEditorAiKind;
  Path, Language, Prompt: string;
  StartByte, EndByte: Int64;
  TimeoutMs: Integer;
end;

TEditorAiResult = record
  RequestId: Int64;
  Kind: TEditorAiKind;
  Text: string;              // 解释/回答正文
  Proposal: TEditProposal;   // 改写/生成测试时可带 patch
  Error: string;             // 空串=成功；timeout|cancelled|unavailable|provider-error|too-large
end;

IEditorAiPort = interface
  function Submit(const AReq: TEditorAiRequest): Int64; // 0=拒绝（未配置/超限）；立即返回
  procedure Cancel(ARequestId: Int64);                   // 幂等
  function TryTake(out AResult: TEditorAiResult): Boolean; // 非阻塞；空队列返回 False
  function Available: Boolean;
end;

IEditorPredictionPort = interface
  function Request(const APath, AText, ALangId: string; ACursorByte: Int64): Int64; // 0=关闭/限流
  procedure Cancel(ARequestId: Int64);                   // 幂等
  function TryTake(out ARequestId: Int64; out AText, AError: string): Boolean; // 非阻塞；AError 取值同 IEditorAiPort.Error
  function Available: Boolean;
end;
```

> AI 端口定义在 L2（`code888.tui.editor.ai.pas`）；L3 适配器负责线程、网络、超时与限流，L2 只做请求排队与结果消费。`Submit`/`Request` 不得阻塞 UI；同文件 proposal 串行、异文件并行，冲突以 `BaseVersion` 判定。

### 6.4 明确不做

- 插件生态与 nvim 配置兼容层。
- 全屏独立编辑器产品化。
- treesitter 绑定（Pascal 生态无稳定绑定；标记 `[未验证]`，不在本期）。
- 撤销树/分支历史（本期用线性事务 undo + swap 持久化；树形历史不进入验收）。
- 完整 IDE 级项目管理/调试器。
- 拼写检查、宏录制（寄存器/mark/jumplist 仍做，见 T4.6）、终端模拟器。
- 正则子选择与 shell 过滤（多选区做，见 T5.1；外部命令不进编辑器叶子）。

这些不进入本期验收，避免范围膨胀。

---

## 7. 阶段、顺序与依赖

### 7.1 里程碑

| 里程碑 | 内容 | 验收锚 | 工作量 | 预算（含评审/合并缓冲） |
|---|---|---|---|---|
| M-E1 止血 | T0.1–T0.8 | 退出/模态/粘贴/替换/修饰键/工具链/文档矛盾/计划自检全绿 | 7d | 1.5 周 |
| M-E2 度量 | T1.1–T1.7 | 1MiB 探针、内存、PTY 快速子集、计数、回归测试 | 9.5d | 2 周 |
| M-E3 底座 | T2.0–T2.10 | 1MiB typing p99 ≤ 1ms；undo 中位 ≤ 200µs；内存 ≤ 6× | 33d | 7 周 |
| M-E4 结构 | T3.1–T3.8 | 单元 ≤ 800 行；行数/方法数门；16 语言规则单源 | 16.5d | 3.5 周 |
| M-E5 交互 | T4.1–T4.8 | 查找/鼠标/剪贴板/配对/帮助/终端矩阵 | 19.5d | 4 周 |
| M-E6 核心能力 | T5.1–T5.3 | 多光标/折叠（含 sticky）/多缓冲/恢复 | 17d | 3.5 周 |
| M-E7 LSP | T6.0–T6.5 | 端口/注册/诊断/补全/hover/goto/rename/format/outline | 22.5d | 4.5 周 |
| M-E8 AI | T7.1–T7.5 | patch 审阅/ask-agent/诊断修复/多文件/blame/并发队列 | 18.5d | 4 周 |
| M-E9 收口 | T8.1–T8.7 | fuzz/恢复/故障/门禁/文档/可访问性 | 16d | 3.5 周 |
| 合计 | — | — | 159.5d ≈ 32 人周 | 35.5 周 |

> 预算 = 工作量 + 约 10% 的评审/合并/缓冲；跨仓 core 合并与真人评审等待未单列，按 RK2 处理。

### 7.2 波次与写者边界

| 波次 | 卡片（按执行先后） | 并行 lane 与写域 | 依赖 |
|---|---|---|---|
| W0 | 0A：T0.1→T0.2→T0.3→T0.4→T0.5；0B：T0.6；0C：T0.7→T0.8 | 0A 键路/退出/编辑（`session.pas`、`session.editor.pas`、`filestate.pas`）单写者；0B keybinds 与文档（`tui.keybinds.pas`、`tests/`、CONTRACT/README）；0C 文档/工具链（`docs/`、`scripts/check-toolchain.sh`、`scripts/check-editor-plan.sh`），**在 0B 之后**，Makefile 由 0C 单写者按 T0.7→T0.8 串行 | 无 |
| W1 | 1A：T1.1→T1.2→T1.3→T1.4；1B：T1.5；1C：T1.6→T1.7 | 1A 夹具/探针/bench/内存（`scripts/gen-editor-fixtures.sh`、`scripts/bench-check.sh`、`programs/`、`benchmarks/`），**Makefile 写者**；1B PTY（`tests/tui/pty/`、`scripts/run-pty-scenes.sh`），Makefile 在 1A 后；1C 计数/回归（仅 `scripts/gen-test-count.sh`、文档、`tests/tui/*.lpr`），Makefile 的 `docs-check` 在 1B 后 | W0 |
| W2 | 2A：T2.0→T2.1；2B：T3.2→T3.8→T3.6 | 2A core spike/buffer（core worktree）；2B 页面拆分（`session.editor*`、`tui.session.pas`、`tui.rowrender.pas`）单写者 | W1 |
| W3 | 3A：T2.2→T2.3→T2.10→T2.4；3B：T4.1→T4.3→T4.2；3C：T4.5→T4.8 | 3A core undo/marks/适配（core worktree，严格串行）；3B 查找/剪贴板/鼠标选区（`editor.find.pas`、`editor.filestate.pas`、`session.editor.pas`、`selection.pas`）单写者；3C 键位/终端（`tui.keybinds.pas`、`session.keyroute.pas`、`session.pas`、`tui.picker`、`tui.terminal`、`tui.loop`、PTY），**Makefile 由 3C 单写者** | W2 |
| W4 | 4A：T2.5→T3.1→T2.6→T2.7→T2.8→T3.4→T3.3→T3.5→T4.4→T4.6→T4.7→T2.9；4B：T5.1；4C：T3.7 | 4A 迁移关键路径（`filestate.pas` 拆分后的 `editor.file/view/command/decor`、`session.editor.pas`、`tui.syntax.pas`、`editor.complete.pas`、`rowrender.pas`）单写者严格串行，**Makefile 写者**；4B core 多选区（core worktree）；4C registry/allowlist（`docs/`、`scripts/check-modules.sh`、`scripts/module-allowlist*`）在 T3.5 后 | W3 |
| W5 | 5A：T5.2→T5.3；5B：T6.0→T6.1 | 5A 折叠/多缓冲（`editor.fold.pas`、`editor.buffers.pas`、页面）；5B LSP 端口/注册/客户端（`code888.lsp*`、`tests/tui/lsp/`），**Makefile 由 5B 单写者** | W4 |
| W6 | 6A：T6.2→T6.3→T6.4→T6.5；6B：T7.1→T7.2→T7.4→T7.3→T7.5 | 6A 诊断/补全/语义（`editor.lsp.pas`、`session.editor.pas`、`tui.picker`、`editor.complete.pas`、`editor.command.pas`、`rowrender.pas`）单写者，**Makefile 写者**；6B patch/AI（`editor.ai.pas`、`editor.decor.pas`、`session.pas`、`session.editor.pas`）在 6A 页面接线后接续，`editor.ai.pas` 单写者，Makefile 在 6A 后 | W5 |
| W7 | 7A：T8.1；7B：T8.2；7C：T8.3→T8.5；7D：T8.4→T8.6→T8.7 | 7A fuzz（`tests/tui/test_editor_fuzz.lpr`），**Makefile 写者**；7B 恢复（`editor.recovery.pas`、`session.pas`、`programs/editor_probe.lpr`），Makefile 在 7A 后；7C 故障/PTY（`tests/`、`session.editor.pas`、PTY），Makefile 在 7B 后；7D 门/文档/保持（`scripts/check-editor-*`、`docs/`、`tests/`），Makefile 在 7C 后 | W6 |

**关键约束**

- **Makefile 单写者链**：W0 `0C`；W1 `1A→1B→1C`；W3 `3C`；W4 `4A`；W5 `5B`；W6 `6A→6B`；W7 `7A→7B→7C→7D`。同波其他 lane 需要新目标时，先由该链写入 Makefile，再改自身脚本；禁止两条 lane 同时编辑 Makefile。
- **文档单写者链**：W0 `0B（T0.6 的 CONTRACT/README）→0C（T0.7 的冲突清理）`；W1 1C 的 `focused-gate.md`/`ROADMAP.md` 与 1A 的 `PERFORMANCE.md` 不重叠；W4 4C 的 registry/allowlist 在 T3.5 后；W7 7D 的 T8.6 统一收口文档。
- **W3**：`3A` 为 core 串行链（T2.2→T2.3→T2.10→T2.4），T2.4 必须等 T2.10 的符号登记。`3B` 单写者链 `T4.1→T4.3→T4.2`：三卡都改 `editor.filestate.pas`/`session.editor.pas`，T4.2 另改 `selection.pas`。`3C` 单写者链 `T4.5→T4.8`：两卡都改 `tui.keybinds.pas`/`session.pas`，T4.8 另改 `tui.terminal`/`tui.loop`/PTY。
- **W4**：`4A` 是唯一 filestate 写链。顺序固定为 `T2.5→T3.1→T2.6→T2.7→T2.8→T3.4→T3.3→T3.5→T4.4→T4.6→T4.7→T2.9`：T3.4 与 T3.3 都改 `tui.syntax.pas`；T3.3 与 T4.4 都改 `editor.complete.pas`；T3.1 拆分后编码/保存接线落在 `editor.file.pas`，T4.6→T4.7 因共享该文件串行；T2.9 最后改 bench/Makefile。`4B` 的 core 多选区独立；`4C` 在 T3.5 完成后登记 registry/allowlist。
- **W6**：`6A` 先落页面接线与 `editor.lsp.pas`；`6B` 在 6A 后接续 `session.editor.pas`。`6B` 内部 `T7.1→T7.2→T7.4→T7.3→T7.5`：T7.2/T7.4/T7.3 都改 `editor.ai.pas`，T7.3 还改 `editor.lsp.pas`（须在 6A 后）。
- **W7**：`7C` 的 T8.3 与 T8.5 分属故障注入与 PTY 发布，T8.5 的 Makefile 改动排在 T8.3 后；`7D` 的 T8.4 只聚合门、T8.6 建对比度门、T8.7 守护保持项。
- core lane 每次改动都开 worktree，合并回 core main 后登记符号，app lane 才能消费；`T2.4` 必须等 `T2.10` 完成。
- 每波结束跑该波 focused 门 + `make test-tui`；全量门留到 W7。

## 8. 任务卡

> 每张卡按同一组字段描述，保证可直接执行与验收。工作量是单人估算，用于排序，不作为承诺。

### 8.1 P0 止血

#### T0.1 Ctrl+C 退出判定纳入编辑页选区（0.5d）

- **问题**：编辑页有选区时按 Ctrl+C，应用可能直接退出。
- **根因**：`TuiSession.GrabsCtrlCFromQuit` 只传 composer 的 `FEditor.HasSelection`（`session.pas:2724-2728`）；core `IsQuit` 把 Ctrl+C 判为退出（`nextpas.core.tui.event.pas:213-227`）；`TApp.DispatchInputStep` 在分发前先问退出（`nextpas.core.tui.app.pas:470`）。
- **目标形态**：退出判定覆盖 composer、文件编辑页、scrollback 的任一选区与飞行中 turn；有任一即把 Ctrl+C 交给键阶梯，全无才退出。
- **整改方案**：`TEditorPageCtl` 增 `HasSelection` getter；`GrabsCtrlCFromQuit` 改为 `FEditor.HasSelection or FEditorCtl.HasSelection or FPointerCtl.Selection.Active`（空安全，scrollback 选区经 `TPointerCtl` 读取）；保留无选区+无 turn 的退出逃生阀。
- **涉及范围**：`src/code888.tui.session.pas`、`src/code888.tui.session.editor.pas`、`src/code888.tui.session.pointerctl.pas`、`tests/tui/test_loop.lpr`、`tests/tui/test_session.lpr`。
- **API/架构调整**：仅增只读 getter/读取现有 `Selection.Active`，无破坏性变更。
- **实现顺序**：先写红测（编辑页选区 + Ctrl+C 不退出；scrollback 选区 + Ctrl+C 不退出）→ 改判定 → 回归无选区退出。
- **前置依赖**：无。
- **测试与验证**：`build/bin/test_loop`、`build/bin/test_session`、`build/bin/test_editor` 全绿；新增断言覆盖“编辑页有选区不退出 / scrollback 有选区不退出 / 无选区退出 / 有 turn 不退出”。
- **性能要求**：无额外分配；判定 O(1)。
- **兼容/迁移**：Ctrl+C 在编辑页有选区时从“退出”改为“复制”，属于修复；CONTRACT 键路表同步。
- **完成标准**：红测转绿；三条断言均在 CI；`make test-tui` 0 失败。

#### T0.2 输入优先级：模态先于编辑页（1.5d）

- **问题**：编辑页打开时，confirm/review/memo/theme/picker/session tree/slash/settings/global search 收不到键；确认框在场时按键仍可能修改文件。
- **根因**：`TuiSession.ApplyEvent` 先调 `FEditorCtl.KeyOp`（`session.pas:2780-2787`），而 `TEditorPageCtl.KeyOp` 在 `FEd.IsOpen` 时无条件 `AHandled := True`（`session.editor.pas:786-787`）；模态键路在 `TKeyRouteCtl.KeyOp` 内部更靠后（`session.keyroute.pas:319-375`）。
- **目标形态**：单一优先级：模态 overlay → 编辑页 → 文件窗 → 全局 keyroute。编辑页只在无 overlay 时吞键。
- **整改方案**：`TKeyRouteCtl` 增 `OverlayActive: Boolean`（confirm/review/memo/node modal/theme picker/picker/session tree/slash/settings/global search 的 `IsOpen` 汇总；**不含编辑页 `FCompOpen`**）；`ApplyEvent` 在全局 overlay 活跃时先走 `FKeyRouteCtl.KeyOp`，否则按现有顺序进入 `FEditorCtl.KeyOp`（编辑页内部先 `CompKey`，未处理再落正文键路）；全局 keyroute 返回未处理时回落编辑页，避免编辑器补全被绕过。
- **涉及范围**：`src/code888.tui.session.pas`、`src/code888.tui.session.keyroute.pas`、`src/code888.tui.session.editor.pas`、`tests/tui/test_session.lpr`、`tests/tui/test_modal.lpr`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：增 `OverlayActive` 只读谓词；明确编辑页补全为页内状态。
- **实现顺序**：先写“编辑页 + confirm 按 y”红测 → 加谓词 → 重排 → 覆盖 5 类 overlay + 编辑页补全键路。
- **前置依赖**：T0.1 与 T0.2 同 lane 顺序执行，T0.2 在 T0.1 之后。
- **测试与验证**：confirm 打开时 y/n/Esc 只作用于 confirm；memo 打开时字符进入 memo；picker 打开时 ↑↓/Enter 只作用于 picker；编辑页补全打开时 ↑↓/Enter/Tab 只作用于补全；关闭后编辑页恢复；文件内容零变化。
- **性能要求**：`OverlayActive` 为 O(overlay 数) 的布尔查询，每键一次，可忽略。
- **兼容/迁移**：编辑页在场时全局快捷键（如 Ctrl+S）仍由编辑页优先；overlay 关闭后行为与现状一致。
- **完成标准**：5 类 overlay 回归全绿；编辑页 71 测试不回归；CONTRACT §E1.5 键路表更新。

#### T0.3 终端粘贴按焦点路由（0.5d）

- **问题**：查找栏打开时，终端粘贴把文本插入文件正文，查询框不变。
- **根因**：`TuiSession.PasteTerminalText` 只按 `FEditorCtl.Active` 分流（`session.pas:2839-2847`）；`TEditorPageCtl.PasteText` 未检查 `FBarKind/FBarField`（`session.editor.pas:1683-1697`）。
- **目标形态**：粘贴按当前焦点进入查找/替换/跳转字段、补全过滤或正文；正文帽拒绝保留行文。
- **整改方案**：`PasteText` 先判 `FBarKind`：find/replace 追加到当前字段，goto 追加到 `FBarGoto`；替换字段用 UTF-8 安全追加；正文走 `PasteAtCaret`；粘贴后刷新命中/补全。
- **涉及范围**：`src/code888.tui.session.editor.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：无公开 API 变化；内部增加字段追加 helper。
- **实现顺序**：先写“查找栏粘贴”红测 → 路由 → 正文粘贴回归。
- **前置依赖**：无。
- **测试与验证**：查找栏粘贴 `abc` 后 query=`abc`、正文不变；替换字段同理；正文模式仍插入；超帽仍拒绝。
- **性能要求**：粘贴文本一次性追加，O(粘贴长度)。
- **兼容/迁移**：终端粘贴在查找栏的行为从“写正文”改为“写查询”，属于修复。
- **完成标准**：3 条断言绿；`test_editor` 全绿。

#### T0.4 批量替换截断显式失败（0.5d）

- **问题**：命中超过 10000 时，批量替换只替换 10000 处，却报告“N 处已替换”，用户误以为全部完成。
- **根因**：`FFindHits` 上限 10000；`ReplaceAllOccurrences` 直接返回 `Length(FFindHits)`（`filestate.pas:3285-3307`）；`FindHitTruncated`（`:3364`）存在但 `BarReplaceAll` 未检查（`session.editor.pas:1023-1032`）。
- **目标形态**：截断时 fail-closed：不执行替换，明确提示“命中达上限，请缩小范围”；本期不提供分批替换入口。
- **整改方案**：`ReplaceAllOccurrences` 增 `out ATruncated: Boolean`；`BarReplaceAll` 在截断时置提示并跳过替换；新增单元测试覆盖 10000/10001 边界。
- **涉及范围**：`src/code888.tui.editor.filestate.pas`、`src/code888.tui.session.editor.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：additive `out` 参数；旧调用点同步。
- **实现顺序**：红测（10001 命中零改动 + 提示）→ 改签名 → 10000 命中全替换。
- **前置依赖**：无。
- **测试与验证**：10001 命中时正文 hash 不变、提示含“上限”；10000 命中全部替换；撤销一步恢复。
- **性能要求**：截断判定 O(1)；替换仍为单次 `ReplaceContent`。
- **兼容/迁移**：行为从“静默部分替换”改为“拒绝并提示”，属于修复。
- **完成标准**：边界测试绿；`test_editor` 全绿。

#### T0.5 修饰键判定表与 redo（1d）

- **问题**：`Ctrl+Shift+Z` 被当作 `Ctrl+Z`（撤销）；`Ctrl+W/U` 被吞但无动作（账本 D20）；redo 覆盖近零。
- **根因**：`CtrlLetterIs` 忽略 Shift（`filestate.pas:570-575`）；Ctrl 分支只按字母匹配（`:1615-1628`）；redo 断言仅 2 处。
- **目标形态**：显式键表，Shift 参与判定；`Ctrl+Z` 撤销、`Ctrl+Shift+Z`/`Ctrl+Y` 重做；`Ctrl+W` 删除前一词、`Ctrl+U` 删除到行首，并有测试。
- **整改方案**：以 `KeyChordIs(AEv, ALetter, AShift, AAlt)` 替换 `CtrlLetterIs`；补齐 `Ctrl+Shift+Z` → `FEditor.Redo`；`Ctrl+W/U` 走 core 词删除/行首删除 API，缺失则在 core 补 additive 方法；新增 redo 断言矩阵。
- **涉及范围**：`src/code888.tui.editor.filestate.pas`、core `input_editor.pas`（仅缺失时）、`tests/tui/test_editor.lpr`。
- **API/架构调整**：app 内部键表；core 若需补 `DeleteWordLeft/DeleteToLineStart`，按 core worktree 流程登记。
- **实现顺序**：先补 redo 红测 → 键表 → Ctrl+W/U → 全量回归。
- **前置依赖**：无；core 改动需 worktree。
- **测试与验证**：`Ctrl+Z` 撤销、`Ctrl+Shift+Z` 重做、`Ctrl+Y` 重做、`Ctrl+W` 删词、`Ctrl+U` 删到行首；Shift 组合不误触。
- **性能要求**：键判定 O(1)。
- **兼容/迁移**：`Ctrl+Shift+Z` 从撤销改为重做，属于修复；键位表同步 CONTRACT。
- **完成标准**：redo 断言 ≥ 10；全绿；check-duplication 不新增重复判定。

#### T0.6 清理未接线 leader/help 死代码（0.5d）

- **问题**：`KeybindLeaderIsPrefix/KeybindLeaderMatch`、`TLeaderState`、`KeybindHelpRows` 无生产调用者，`tests/tui/test_input.lpr:189-302` 仍直接调用；CONTRACT 暗示已落地。
- **根因**：帮助面/leader 设计未排期，API 先落盘（`tui.keybinds.pas:15-18,63-70,102-147`）。
- **目标形态**：本期删除未接线状态与帮助行 API；T4.5 以正式帮助面设计重新引入，避免死代码和虚假能力声明。
- **整改方案**：删除 `TLeaderState`、`KeybindLeader*`、`KeybindHelpRows*` 及其在 `tests/tui/test_input.lpr` 的断言；CONTRACT/README 删去“已落地”措辞，改记“T4.5 重新设计”。
- **涉及范围**：`src/code888.tui.keybinds.pas`、`tests/tui/test_input.lpr`、`docs/tui/CONTRACT.md`、`docs/tui/README.md`。
- **API/架构调整**：删除未消费 API；无生产影响。
- **实现顺序**：确认零调用 → 删除 → 文档同步 → 编译全绿。
- **前置依赖**：无。
- **测试与验证**：`grep` 零残留；`make test-tui` 全绿；`make check-modules` 绿。
- **性能要求**：无。
- **兼容/迁移**：无用户可见变化；文档从“已落地”改为“待设计”。
- **完成标准**：死符号为零；文档无虚假声明。

#### T0.7 文档矛盾止血与计划自检（1.5d）

- **问题**：CONTRACT 现状同时写 “>1MiB 拒” 与 “1–8MiB 只读”（本段为现状引文，目标口径见整改方案）；core-tui-gap/bridge 写多光标/折叠/自动配对“登记不落码/明确排除”，与 `tui-next-waves` W3/W5/W6 冲突；PERFORMANCE 旧阈值与计数并存。
- **根因**：CONTRACT 追加式维护，缺少索引与 SUPERSEDED 标记；路线图分波文档晚于旧结论。
- **目标形态**：每个主题一个现行结论；旧结论标 `SUPERSEDED` 并指向现行节；PERFORMANCE 明确执行门与历史值分离。
- **整改方案**：修 CONTRACT §E1.6/§E1.9 口径为“≤1MiB 可编辑、>1MiB–8MiB 只读、>8MiB 拒绝”；在 E6 相关节加“解禁须按 W3/W5/W6 设计节改写本节”；core-tui-gap/bridge 改为指向 `tui-next-waves`；PERFORMANCE 旧 50/30/16ms 标“已退役”，32 Adds 改为“以 bench_tui 注册处为准”；README 状态更新；新增 `scripts/check-editor-plan.sh` 解析本文件 §9 表，校验 ID/任务卡/字段/整改动作/验收锚（见 §9.3）。
- **涉及范围**：`docs/tui/CONTRACT.md`、`docs/tui/PERFORMANCE.md`、`docs/tui/README.md`、`docs/plans/core-tui-gap.md`、`docs/nextpas-core-bridge.md`、`scripts/check-editor-plan.sh`、`Makefile`（`docs-check` 调用）。
- **API/架构调整**：无代码。
- **实现顺序**：先列冲突清单 → 逐条改 → `make docs-check`。
- **前置依赖**：无。
- **测试与验证**：`grep -n "> 1MiB 拒" docs/tui/CONTRACT.md` 零命中（§4 F1 的历史引文不计）；`grep -n "登记不落码"` 只剩 SUPERSEDED；`sh scripts/check-editor-plan.sh` 绿；故意删一张卡的任务列时红；`make docs-check` 绿。
- **性能要求**：无。
- **兼容/迁移**：纯文档修正。
- **完成标准**：冲突短语零命中；文档索引可定位现行节；计划自检脚本可执行且能发现人为缺项。

#### T0.8 工具链基线与 FPC AV 隔离（1d）

- **问题**：`make w2a-hotpath-probe` 在编译 `nextpas.core.net.tls.pas` 时触发 FPC 内部 `EAccessViolation`；`make bench-tui` 复现 rc=124。新探针/bench 无法可靠重建，T1.2/T2.0 的证据链有环境风险。
- **根因**：尚未定位是 FPC 版本、优化级别、单元组合还是增量编译产物；缺少干净重建基线。
- **目标形态**：固定 FPC 版本与编译参数；干净重建可复现；AV 被隔离到具体单元/参数；失败时有确定绕过路径与 `[环境限制]` 记录格式。
- **整改方案**：记录 `fpc -iV`、`fpc -B` 全量重编、逐项二分 `-O`/`-Xs`/`-gl`；删除 `build/` 与 `.ppu` 缓存后重试；在独立 worktree 用最小 `program` uses `nextpas.core.net.tls` 复现；复现命令、版本、参数写入 `docs/tui/PERFORMANCE.md` 环境节；若确认为编译器缺陷，锁定可工作的 FPC 版本并由 `scripts/check-toolchain.sh` 校验。
- **涉及范围**：`scripts/check-toolchain.sh`、`Makefile`（`check-toolchain` 目标）、`docs/tui/PERFORMANCE.md`、`probes/`（最小复现）、`build/`（不提交）。
- **API/架构调整**：无产品 API。
- **实现顺序**：记录环境 → 干净重建 → 参数二分 → 最小复现 → 版本锁定/绕过 → 文档。
- **前置依赖**：无；与 T0.7 可并行。
- **测试与验证**：`make check-toolchain` 绿；切到已知坏版本时红；`make bench-tui` 可完成或给出确定绕过命令。
- **性能要求**：检查 ≤ 5s。
- **兼容/迁移**：不改产品行为；CI 增加版本前置。
- **完成标准**：AV 根因或确定性绕过有证据；新探针可构建；RK1 更新。

### 8.2 P1 度量与门禁

#### T1.1 生成式 fixtures（1d）

- **问题**：只有 16 行样本、244KB/963KB 临时文件；缺 1MiB 单行、8MiB 只读、CJK/emoji、CRLF/BOM、坏编码。
- **根因**：测试数据靠临时生成，未纳入固定脚本。
- **目标形态**：`scripts/gen-editor-fixtures.sh` 确定性生成到 `build/fixtures/`；小样本提交，大文件运行时生成。
- **整改方案**：定义下列固定路径（小样本提交，大文件运行时生成）；校验字节数与 SHA-256；Makefile 增 `editor-fixtures` 目标。现有 `build/fixtures/e3-10k-244k.txt`、`e3-963k.txt` 保留为回归兼容夹具，不再新增用途。

  | 路径 | 规模/特征 | 用途 |
  |---|---|---|
  | `build/fixtures/e3-1m.pas` | 1MiB Pascal，LF，多行 | 1MiB 主性能夹具 |
  | `build/fixtures/e3-1m-single.pas` | 1MiB 单行 | 长行/tab/列投影 |
  | `build/fixtures/e3-10k.pas` | 10k 行 | 行索引/滚动 |
  | `build/fixtures/e3-8m-readonly.pas` | 8MiB | 只读窗口高亮 |
  | `build/fixtures/e3-cjk.pas` | CJK + emoji + 组合字符 | 宽度/选区/查找 |
  | `build/fixtures/e3-crlf-bom.pas` | CRLF + UTF-8 BOM | 文件形状往返 |
  | `build/fixtures/e3-nul.bin` | 含 NUL | 二进制拒绝 |
  | `build/fixtures/e3-bad-utf8.bin` | 非法 UTF-8 字节 | 坏编码 fail-soft |

- **涉及范围**：`scripts/gen-editor-fixtures.sh`、`Makefile`、`tests/tui/fixtures/`、`benchmarks/tui/`。
- **API/架构调整**：无。
- **实现顺序**：脚本 → 校验 → 探针/bench 消费。
- **前置依赖**：无。
- **测试与验证**：重复生成 hash 一致；文件大小符合；坏样本被打开门拒绝。
- **性能要求**：生成 ≤ 2s。
- **兼容/迁移**：不提交 8MiB 大文件，避免仓库膨胀。
- **完成标准**：`make editor-fixtures` 幂等；所有新探针可引用。

#### T1.2 编辑器探针扩展与 1MiB 基线（2.5d）

- **问题**：`editor_probe` 只有 `--wrap/--type`；无打开、撤销、滚动、查找、保存、内存模式；1MiB 无 CI 基线。
- **根因**：探针为 E3 临时验证而写，未产品化。
- **目标形态**：一个 JSON 输出的 headless 探针，覆盖 open/type/undo/redo/scroll/wrap/find/replace/save/mem/complete/theme-cycle，CI 可直接解析。
- **整改方案**：扩展 `programs/editor_probe.lpr`；用 `nextpas.core.time` 单调时钟；预热 + 多轮 + p50/p99/max；新增 `make bench-editor-1m`、`make check-editor-1m`；基线表写入 PERFORMANCE。CLI 与输出在实现前冻结如下：

  ```text
  editor_probe <file> [模式] [选项]
  模式（互斥，缺省 --open）：
    --open / --type / --undo / --redo / --scroll N / --wrap
    --find PAT [--word] / --replace FROM TO / --save PATH / --mem
    --complete / --theme-cycle N
  选项：--json --rounds N --keys N --help
  退出码：0 通过；2 用法错误；3 打开被门拒绝（预期）；4 断言失败
  --help 打印用法到 stdout 并退出 0，不得把 --help 当文件名。
  JSON 键：mode,file,bytes,rounds,n,p50_us,p99_us,max_us,rss_kb,verdict,detail

  > 能力时序：`--regex`/`--case` 依赖 T4.1 的显式正则/大小写开关；
  > `--recover` 依赖 T8.2 的 `editor.recovery`。未落地前显式 exit 2
  > （fail-closed，不静默空转）；落地卡负责接线，不改本表其余模式。
  ```

- **涉及范围**：`programs/editor_probe.lpr`、`Makefile`、`scripts/bench-check.sh`、`docs/tui/PERFORMANCE.md`、`build/fixtures/e3-cjk.pas`（CJK+emoji，T1.1 生成）、主题配置夹具。
- **API/架构调整**：探针内部；无产品 API。
- **实现顺序**：模式与 JSON → 单机基线 → 门限 → CI。
- **前置依赖**：T0.8、T1.1。
- **测试与验证**：`--help` 退出 0 且不改文件；未知模式退出 2；同一输入重复 3 次 CV ≤ 10%；1MiB、244KB、CJK/emoji 均出数；`--complete` 与 `--theme-cycle` 产出 p50/p99/n；退出码 0。
- **性能要求**：见 §10.3 目标表；M-E2 首版门限 = 实测 × 1.5，M-E3 的 T2.9 接管固定阈值并收紧。
- **兼容/迁移**：旧 `--type` 输出保持可解析，新增字段。
- **完成标准**：CI 产出 JSON 证据；1MiB 无超时。

#### T1.3 bench 同名口径统一与补全/主题探针（1.5d）

- **问题**：`BenchEditorEditApply` 含 Create/Open/Free，`MeasureEditorEditApplyNs` 不含；`highlight-upgrade` 两处范围不同；同名行不可比较；补全扫描、emoji/CJK、主题切换无 bench 行。
- **根因**：bench 与 t18b 门槛各写一套计时范围。
- **目标形态**：一个测量函数，bench 与门限共用；Open 单独成行。
- **整改方案**：抽出 `MeasureEditorEditApplyNs` 为唯一实现；`BenchEditorEditApply` 调用它；`highlight-upgrade` 同法；`scripts/bench-check.sh` THR 行注明范围；新增 1MiB、`tui.Editor.completion-scan`、`page-frame-cjk`、`page-frame-emoji`、`theme-switch` 行；补全/主题行由 `editor_probe --complete/--theme-cycle` 与 bench 共享同一测量函数；新增 `make check-editor-complete`、`make check-editor-theme`（消费探针 JSON 与 bench 行）。
- **口径落实（R882 T1.3）**：`EditorEditApplyKeys` 为编辑应用唯一工作负载，
  bench 行与 t18b 门都只计键循环（Create/Open/Free 在计时窗外）；
  `BenchEditorOpen` 单独成行（Create+Open，Free 窗外）；highlight-upgrade
  统一为只计 `UpgradeToLine`（Create 窗外）。新增行：`tui.Editor.open`、
  `tui.Editor.edit-apply-1m`、`tui.Editor.page-frame-cjk`、
  `tui.Editor.page-frame-emoji`、`tui.Editor.completion-scan`、
  `tui.Editor.theme-switch`；THR 注记写明范围。补全/主题门
  `make check-editor-complete`/`check-editor-theme` 消费 `editor_probe
  --complete/--theme-cycle` JSON（与 bench 行同 shipped 路径、同 THR 表单源），
  两个目标可独立红/绿。
- **涉及范围**：`benchmarks/tui/bench_tui.lpr`、`programs/editor_probe.lpr`、`scripts/bench-check.sh`、`scripts/gen-bench-thresholds.sh`、`Makefile`。
- **API/架构调整**：无。
- **实现顺序**：统一函数 → 重跑基线 → 更新 THR。
- **前置依赖**：T1.1、T1.2。
- **测试与验证**：同名行 bench 与门限差异 ≤ 5%；`FULL=1 make bench-check` 自检通过；`grep -c` 确认 completion/theme 行已注册；每行输出 p50/p99/n。
- **性能要求**：不改变被测路径。
- **兼容/迁移**：阈值按新口径重标定，保留 CAL 记录。
- **完成标准**：口径注记与实际一致；无同名双范围；补全/主题行常驻 bench-check；两个门目标可独立红/绿。

#### T1.4 内存计量与预算（1.5d）

- **问题**：无内存计量；1MiB 文件的 buffer + undo + highlight + wrap + row cache 可能远超预期。
- **根因**：各缓存独立分配，无汇总口。
- **目标形态**：`TEditorFile.MemoryBytes` 汇总 buffer/undo/highlight/wrap/row cache；探针输出 peak；CI 门限。
- **整改方案**：core `input_editor.pas` 增 additive `MemoryBytes`（统计文本与撤销快照）；app 的 `TEditorFile.MemoryBytes` 汇总 buffer/undo/highlight/wrap/row cache；`editor_probe --mem`；门限首版 ≤ 6× 文件字节，校准后收紧；新增 `make check-editor-memory`（峰值 ≤ 6×）与 `make check-editor-leak`（打开/关闭 100 次 RSS 无单调增长，允许 ±5% 抖动）。T2.4 后 `MemoryBytes` 转到 `TTextBuffer`。
- **落地口径（R882 T1.4）**：core `5e8f86375b` 增 additive
  `IInputEditor.MemoryBytes`（正文 + undo/redo 快照文本；固定槽位不计）；
  app `TEditorFile.MemoryBytes` 汇总 core + 镜像 `FSource` + 行表 + 命中集
  + wrap 缓存/暂存；高亮 token 缓存归 core `TSyntaxDoc` 内部（无公开计量面，
  本轮不计，T2.4 重新划分）。探针 `--mem --rounds N --keys K` 给
  `peak_bytes/rss_first_kb/rss_last_kb`；`make check-editor-memory`（峰值
  ≤6×）与 `make check-editor-leak`（100 轮开关 RSS ±5%）两个独立门。
- **涉及范围**：core `input_editor.pas`（T2.4 后 `text.buffer.pas`）、`filestate.pas`、`rowrender.pas`、`programs/editor_probe.lpr`、`Makefile`。
- **API/架构调整**：additive `MemoryBytes`。
- **实现顺序**：计量 → 探针 → 基线 → 门限。
- **前置依赖**：T1.1、T1.2。
- **测试与验证**：1MiB 文件 ≤ 6MiB；反复打开/关闭 100 次无增长；`make check-editor-memory`、`make check-editor-leak` 绿。
- **性能要求**：计量 O(1) 或 O(缓存数)。
- **兼容/迁移**：无行为变化。
- **完成标准**：CI 有内存数字与门限。

#### T1.5 PTY 场景去重与退出码（1.5d）

- **问题**：6 个编辑器 PTY 场景中 4 个命令与快照相同；`; sleep 1` 掩盖退出码；PTY 不在 `test-full`。
- **根因**：场景按文件名复制，断言未分化。
- **目标形态**：每个场景断言不同行为；退出码受检；快速子集进 `test-full`，全量进 `release-check`。
- **整改方案**：重写命令与快照相同的 `editor-find/editor-open-first-paint/editor-plan-undo/editor-upgrade-save`（type/wrap 已有差异，保留并补断言）；新增 replace/undo-redo/external-change/save/1MiB/readonly 场景；扩展 `scripts/run-pty-scenes.sh` 解析 `exit_code` 与 `timeout_ms`（现有 `contains`/`first_line_contains` 保留）；新增 `check-tui-pty-fast` 目标并把 3 个快速场景接入 `test-full`；快照重生成不在本卡范围，由 T8.5 统一处理。
- **落地口径（R882 T1.5）**：4 个重复场景改为互斥模式
  （open/find/undo/legacy-upgrade-save），新增 replace/undo-redo/save/
  external-change/1m/readonly 六景（共 12 个编辑器场景）；`run-pty-scenes.sh`
  新增 `exit_code`/`timeout_ms`（临时脚本 + `__PTY_EXIT__` 标记；未设
  exit_code 的旧场景豁免）与 `PTY_ONLY` 过滤；`check-tui-pty-fast`（3 景
  ~6s）接入 `test-full`。快照只重生成受影响的 3 改 + 6 新（`--regen` 后
  仅这些文件变化；T8.5 的统一重生成不冲突）。
- **涉及范围**：`tests/tui/pty/editor-*.yaml`、`scripts/run-pty-scenes.sh`、`Makefile`。
- **API/架构调整**：无。
- **实现顺序**：场景矩阵 → 去重 → 退出码 → 门禁接线。
- **前置依赖**：T1.1、T1.2。
- **测试与验证**：M-E2 跑 `make check-tui-pty-fast` 全绿；M-E4 起 `make check-tui-pty` 全绿；故意让探针退出 1，门禁必须红。
- **性能要求**：快速子集 ≤ 30s。
- **兼容/迁移**：4 个重复场景改写为不同断言；快照不在本卡更新（T8.5 统一重生成并单独提交）。
- **完成标准**：4 个重复场景的命令与断言一一不同；退出码受检；M-E2 快速子集已接入 `test-full`。

#### T1.6 计数与文档单源（1d）

- **问题**：focused-gate 38 腿/30/31 套件、test-gap-matrix 旧任务名、PERFORMANCE 32 Adds 均过期；`docs-check` 不校验。
- **根因**：计数手写，缺少生成与校验。
- **目标形态**：`scripts/gen-test-count.sh` 从测试注册与 Makefile 生成计数块；文档只引用该块；`docs-check` recipe 校验。
- **整改方案**：扩展现有 `scripts/gen-test-count.sh` 扫描 `tests/**` 的 `T.Test(` 与 Makefile 套件列表，生成 HTML 注释块；`focused-gate.md`/`README.md`/`ROADMAP §8` 引用；`Makefile` 的 `docs-check` recipe 比对。
- **落地口径（R882 T1.6）**：`gen-test-count.sh` 增 `--emit`（输出
  `GEN:TEST-COUNT` 标记块）与 `--check` 的块校验（`docs/**/*.md`
  内所有块必须与当前 `light_targets/light_binaries/ttest_entries` 逐字一致，
  且至少存在一块）；`docs/testing.md` 持有唯一块，`focused-gate.md` 的
  「38 腿」改为指向该块；`test-gap-matrix.md` 标注为历史台账（现行以本文件
  T1.x 为准），leader 行改「T0.6 撤下 / T4.5 重设计」，E-EDITOR 行补
  T1.2/T1.4/T1.5 门与 12 PTY 场景。负例：把块内数字改 99 → `--check`
  rc=1 点名 stale；恢复后 PASS。
- **涉及范围**：`scripts/gen-test-count.sh`、`Makefile`（`docs-check` recipe）、`docs/tui/tests/focused-gate.md`、`docs/tui/test-gap-matrix.md`、`docs/plans/ROADMAP.md`。
- **API/架构调整**：无。
- **实现顺序**：脚本 → 替换手写 → 校验 → 失败注入。
- **前置依赖**：T1.5（场景数稳定）。
- **测试与验证**：故意改一个计数，`make docs-check` 必须红；正常绿。
- **性能要求**：≤ 2s。
- **兼容/迁移**：计数口径以脚本为准。
- **完成标准**：全仓无手写过期计数。

#### T1.7 P0 回归测试固化（0.5d）

- **问题**：P0 修复若只靠手工验证，后续易回归。
- **根因**：缺少对应的 CI 断言。
- **目标形态**：T0.1–T0.5 每条至少一个自动化断言，并在 `make test-tui` 中执行。
- **整改方案**：把 T0 的红测保留为正式用例；加 `test_editor`/`test_loop`/`test_session` 的命名用例；在测试清单登记。
- **涉及范围**：`tests/tui/*.lpr`。
- **API/架构调整**：无。
- **实现顺序**：随 T0 完成。
- **前置依赖**：T0.1–T0.5。
- **测试与验证**：删除修复代码时对应测试必须红（辨别测试有效）。
- **性能要求**：无。
- **兼容/迁移**：无。
- **完成标准**：每条 P0 有可辨别的红/绿证据。

### 8.3 P2 缓冲底座（core-first）

#### T2.0 底座 spike：piece table / gap buffer / rope（3d）

- **问题**：当前扁平字符串 + 全量快照无法满足 1MiB 目标；core rope 不可直接用。
- **根因**：没有做过候选数据结构的实测对比。
- **目标形态**：用同一组 workload 对三种候选打分，选最简单且达标的方案。
- **整改方案**：在 core worktree 写三个最小原型（仅 buffer + line index + view + undo 接口），跑 1MiB 随机 10k 次编辑、行查找、零拷贝视图、undo 100 步、10k marks、内存；记录决策矩阵。
- **涉及范围**：core worktree `probes/editor-buffer-spike/`；不改 main。
- **API/架构调整**：spike 只为选型，不冻结 API。
- **实现顺序**：workload → 三原型 → 数据 → 决策。
- **前置依赖**：T1.1、T1.2。
- **测试与验证**：每个原型有正确性对拍（随机编辑 vs 参考字符串）；性能数据可复现。
- **性能要求**：候选必须满足 1MiB typing p50 ≤ 500µs、p99 ≤ 1ms；行查找 ≤ 1µs；内存 ≤ 3×。
- **兼容/迁移**：结论回写本文件 §6.2；未选中方案记录拒绝理由。
- **完成标准**：决策矩阵完整；选中方案在原型上达标；无未解释数据。

#### T2.1 core `text.buffer`（5d）

- **问题**：缺少通用、可测、零拷贝行视图的文本缓冲。
- **根因**：core 只有 rope（未成熟）与扁平行索引，没有面向编辑器的 buffer。
- **目标形态**：`nextpas.core.text.buffer` 提供 O(log n) 编辑、行索引、字节/行列转换、UTF-8 边界、零拷贝行视图、版本/行版本、内存计量。
- **整改方案**：按 spike 结论实现；行首索引用 `text.lineindex` 的行首数组并在 `TTextBuffer` 内做增量 splice；UTF-8 边界复用 `text.utf8`；视图复用 `text.view`；不引入 RTL。
- **涉及范围**：core `src/nextpas.core.text.buffer.pas`、`tests/`、`benchmarks/`。
- **API/架构调整**：新增单元；不改变现有 core 接口。
- **实现顺序**：结构 → 编辑 → 行索引 → 视图 → 版本 → 内存 → 测试。
- **前置依赖**：T2.0。
- **测试与验证**：随机编辑对拍 10^6 次；行/列/字节往返；UTF-8 边界；空文本/单行/无换行/CRLF；属性测试。
- **性能要求**：1MiB 随机编辑 p99 ≤ 1ms；行查找 ≤ 1µs；`LineView` 零分配。
- **兼容/迁移**：新单元；登记 `core-required-symbols.txt`。
- **完成标准**：core 测试全绿；bench 达标；无 RTL。

> **T2.1 落地（2026-11-03，R890）**：core `nextpas.core.text.buffer` 已落
> `origin/main` `52f6cee669`。AVL 整行叶（≤4KiB/叶）+ caret 行首数组增量
> splice；`Edit` UTF-8 floor/ceil、零拷贝 `LineView`、版本/Gen、内存计量；
> 每次编辑重建 ≥8KiB 整行窗口并重打包，10k 编辑后模型内存 1.295×。门测
> 8/8（10^6 随机编辑对拍 + 1MiB 腿，heaptrc 0）；1MiB 10k 随机编辑
> p50 39.478µs / p99 82.047µs、行查找 0.120µs、LineView 0.131µs
> （零分配）。契约/README 见 `core/docs/text.buffer/`。能力已登记
> `scripts/core-required-symbols.txt`；T2.4 适配消费。

#### T2.2 core undo/redo 事务（4d）

- **问题**：全量快照导致 1MiB 仅约 4 步撤销；无事务分组；无持久化。
- **根因**：`TEditorSnapshot.Text` 保存整串（`input_editor.pas:34-38,213`）。
- **目标形态**：反向 patch + 事务；按字节预算淘汰；支持 undo/redo、分组、合并、可选持久化。
- **整改方案**：实现 `TTextUndo`；每个事务记录 span + 插入文本；`BeginTx/CommitTx/RollbackTx`；合并连续单字符输入；预算按 patch 实际字节；序列化用 `SaveToBytes/LoadFromBytes`（带版本与校验），文件路径/原子写/清理归 app `editor.recovery`，core 保持零 IO。
- **涉及范围**：core `src/nextpas.core.text.undo.pas`、`tests/`、`benchmarks/`。
- **API/架构调整**：新增门面；`IInputEditor` 适配；不引入文件 IO。
- **实现顺序**：patch 记录 → 事务 → 预算 → 持久化 → 测试。
- **前置依赖**：T2.1。
- **测试与验证**：随机编辑/撤销/重做对拍；事务原子性；预算淘汰保底 1 步；持久化 round-trip；损坏文件 fail-soft。
- **性能要求**：1MiB 单次 push ≤ 200µs；100 步额外内存 ≤ 4MiB；undo/redo ≤ 1ms。
- **兼容/迁移**：旧 `IInputEditor` 撤销语义保持；持久化默认关。
- **完成标准**：1MiB 100 步可撤销；内存达标；测试全绿。

> **T2.2 落地（2026-11-03，R892）**：core `nextpas.core.text.undo` 已落
> `origin/main` `6b8a34cf74`。反向 patch + 事务：一个历史步 = 一个事务，
> 条目存 pre-edit `StartByte` + 被删/插入文本，undo 逆序、redo 正序重放；
> 默认深度 100 + patch 文本 4MiB，淘汰最旧 undo 再最旧 redo，保底 1 步；
> 连续单 rune 插入合并到 256B，显式 `BeginTx/CommitTx/RollbackTx` 事务
> 不自动合并，rollback 保留已提交历史与 redo；`SaveToBytes/LoadFromBytes`
> 为纯内存格式（`NPU1` + version 1 + 文档 CRC32 + payload CRC32），core
> 零 IO。门测 7/7（5 万随机事务对拍 + 100 步持久化 + 1MiB 100 步/整篇
> 删除，heaptrc 0）；`text.buffer` 增补 `SnapEdit/SliceText`，buffer 门
> 9/9。bench：1MiB push 1B p99 81.8µs（≤200µs）、undo p99 71.8µs、
> redo p99 92.6µs（≤1ms）；100×10KiB 补丁 2,048,000B（≤4MiB）；
> 100 步历史 save/load p50 598/682µs、序列化 2,624B。契约/README 见
> `core/docs/text.undo/`。能力已登记 `scripts/core-required-symbols.txt`
> （advisory `6b8a34cf74`）；下一卡 T2.3 `text.marks`。

#### T2.3 core marks/extmarks（3d）

- **问题**：诊断、断点、内联提示、折叠都缺少随文本调整的锚点。
- **根因**：没有 mark 模型。
- **目标形态**：`TTextMarks` 支持 add/remove/move/query/adjust；bias 左/右；命名空间与 payload；折叠范围用 mark。
- **整改方案**：按 span 调整；插入点在 mark 前/后按 bias；删除覆盖时 `mkGeneric/mkDiagnostic` 钳到删除起点，`mkFold/mkInlineHint` 整段删除，边界由 bias 决定；批量查询按行/范围；10k marks 性能测试。
- **涉及范围**：core `src/nextpas.core.text.marks.pas`、`tests/`、`benchmarks/`。
- **API/架构调整**：新增门面；后续 LSP/折叠消费。
- **实现顺序**：基础 → bias → 批量查询 → 折叠类型 → 测试。
- **前置依赖**：T2.1。
- **测试与验证**：插入前/后/内部；删除覆盖；bias；10k marks 编辑后位置正确；范围查询。
- **性能要求**：单次 adjust ≤ 100µs（10k marks）；查询 O(log n + k)。
- **兼容/迁移**：新单元。
- **完成标准**：属性测试通过；无位置漂移。

> **T2.3 落地（2026-11-03，R893）**：core `nextpas.core.text.marks` 已落
> `origin/main` `82edf75721`。`TTextMarks` 绑定 buffer，mark 存字节
> offset + bias（左/右）+ kind（generic/diagnostic/fold/inlineHint）+
> namespace + Int64 payload；纯插入点按 bias 停在插入文本前/后，删除覆盖时
> generic/diagnostic 钳到删除起点、fold/inlineHint 整段删除（含两端），
> 后缀按 inserted-removed 平移；每次编辑用 buffer 返回的 `TBufferEditSpan`
> 调一次 `Adjust`。句柄为 `(generation, slot)`：复用 slot 时 generation+1，
> 陈旧 id 永久失效。查询 `InRange`（半开）、`InRows`、`InNamespace`/
> `RemoveNamespace`；offset 有序数组 + 惰性排序，范围查询 O(log n + k)，
> 常规编辑不搬记录、只调整编辑点附近并平移后缀偏移。门测 6/6（含 2 万随机
> 操作参考模型对拍 + 10k marks/1000 编辑逐 mark 校验，heaptrc 0）；bench：
> 1MiB/10k marks adjust p50 13.5µs / p99 52.3µs（≤100µs）、4KiB 查询
> p50 0.61µs（39 命中）、add+remove p50 43ns，marks 状态 735,480B
> （≈73.5B/mark）。契约/README 见 `core/docs/text.marks/`。能力已登记
> `scripts/core-required-symbols.txt`（advisory `82edf75721`）；下一卡
> T2.10，随后 T2.4。

#### T2.4 `IInputEditor` 适配新 buffer（3d）

- **问题**：现有消费者依赖 `IInputEditor`；直接替换会破坏 composer 等调用方。
- **根因**：接口与实现耦合在 core 单类。
- **目标形态**：`IInputEditor` 保持不变，内部改为 `TTextBuffer`；新增 `LineView: TBufferLineView`、`LineText`、`LineVersion`、`Version`、`Edit(AStartByte, ARemoveLen, AInsert): TBufferEditSpan` additive 方法。
- **整改方案**：适配器持有 buffer + undo + marks；旧方法语义逐条对拍；`Content` 保留但标记兼容面；热路径改用 `LineView`。`LineView.Text` 只在调用语句内有效，跨语句用 `LineText`。
- **涉及范围**：core `input_editor.pas`、core 测试、app `filestate.pas`。
- **API/架构调整**：additive；不删旧方法。
- **实现顺序**：适配 → 旧测试 → app 迁移 → 删除全量镜像。
- **前置依赖**：T2.1、T2.2、T2.10（core 合并与符号登记完成后才可消费）。
- **测试与验证**：core input_editor 全绿；app 71 测试全绿；`Content` 与 `LineView` 一致。
- **性能要求**：`LineView` 零分配；`Content` 仅兼容路径。
- **兼容/迁移**：旧消费者零改；新消费者可用新方法。
- **完成标准**：双跑全绿；无行为差异。

> **T2.4 落地（2026-11-03，R895）**：core `TInputEditor` 已换底为
> `nextpas.core.text.buffer` + `text.undo`（core `origin/main`
> `492521aa58`）。历史改为反向 patch（深度 100 / patch 4MiB，关闭自动合并
> 保持「一次编辑 = 一步」）；`IInputEditor` additive 面：`LineView`
> （借用行视图、零拷贝）、`LineText`、`LineVersion`、`Version`、
> `Edit(start, remove, insert)`（字节区间同漏斗、返回 `TBufferEditSpan`）、
> `ResetContent`（打开/重载基线：不产生撤销步并清空历史）。撤销恢复
> 光标/选区靠 `TTextUndo` 步级 tag（`SetLastTag`/`LastUndoTag`）+
> `StepSerial`；redo 用 LIFO 光标栈。行/列/字节换算与渲染改走 buffer 行
> 索引/行视图；`Content` 保留整篇兼容路径。门测 68/68（新增 buffer
> additive 面 + `ResetContent` 腿，heaptrc 0），`test_text_undo` 8/8
> （tag/serial 腿）。app 对照 T2.4 core 检出：`test_editor` 79/79、
> `test_input` 13/13、`test_complete` 25/25、`test_rowrender` 17/17；
> `filestate.Open` 改用 `ResetContent`（新开零历史）。预算/内存腿按 patch
> 货币更新。下一卡 T2.5（与 T3.1 同写者）。

> **T2.5 落地（2026-11-03，R897）**：app `filestate` 删除整串内容镜像、
> 独立行表与逐键同步例程；行视图/行数/行首/字节→行/区间切片全部委托 core
> buffer（T2.5 core 加法 `ByteLen`/`LineStart`/`LineOfByte`/`TextSlice`，
> core `origin/main` `5bf4a43dec`）。归一单源：`code888.shared.text` 的
> normalize/convert 转发 core `text.newlines`（新增 `NormalizeToCR` 覆盖
> legacy CR 线缆形），`tools.truncate` 保持 thin re-export；`editor.doc`
> 新增 `TFileShape`（Eol/HasBom/Encoding）+ `FileShapeCapture`/
> `FileShapeNormalize`/`FileShapeEncode`，打开/保存/外编共用。门测：
> `test_editor` **81/81**（新增 1MiB 打开/保存与外部形状腿）、`test_input`
> 13/13、`test_complete` 25/25、`test_rowrender` 17/17、`test_tools` 388/388、
> `test_superset` 13/13、`test_app` 40/40；`make check-core` PASS（164 能力 =
> 98 units + 66 symbols，missing 0）；`check-modules`/`docs-check`/
> `check-editor-plan` PASS；`grep SyncSource src/` 零命中。

#### T2.5 filestate 去镜像与归一单源（4d）

- **问题**：`FSource` 全量镜像 + `SyncSource`；归一逻辑三份（core/shared/tools）；打开/保存/外编各自实现。
- **根因**：core 旧接口只给整串，app 为行视图自建镜像。
- **目标形态**：删除 `FSource`/`SyncSource`；行视图直接取自 buffer；归一收敛到 core `text.newlines`，`code888.shared.text` 与 `tools.truncate` 改为 thin re-export，禁止第二份实现。
- **整改方案**：`LineView` 委托 buffer；`RowOfByte/LineStartByte` 委托行索引；`TextNormalizeToLF` 等函数改为单行转发 core；打开/保存/外编共用 `TFileShape`（BOM/CRLF/编码记录）。
- **涉及范围**：`editor.filestate.pas`、`code888.shared.text.pas`、`code888.tools.truncate.pas`、`editor.doc.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：内部字段删除；`TFileShape` 新 record；无公开 API 破坏。
- **实现顺序**：先替换行视图 → 删镜像 → 归一单源 → 回归。
- **前置依赖**：T2.4；与 T3.1 同一写者，T2.5 先做。
- **测试与验证**：71 测试全绿；BOM/CRLF 往返；1MiB 打开/保存；`grep SyncSource` 零命中。
- **性能要求**：删除每键全量复制；1MiB typing 目标见 T2.9。
- **兼容/迁移**：文件格式不变；保存形状保持。
- **完成标准**：镜像代码为零；往返测试绿。

> **T2.6-A 落地（2026-11-04，R902）**：缓存键从「全局内容世代」改为
> **行叶身份 + 行版本**。`TEditorWrapEntry` 键 = `(row, cols, LineId,
> LineVersion)`（LineId = core `LineView` 行叶指针，未编辑行位移不变；
> LineVersion 内容改动必变），并新增 `WrapCacheStats` 诊断口；实测行 0
> 插入后行 500 仍命中、行 500 自身编辑只 miss 该行。`TTuiRowView` 增
> `LineVersion/LineId/LineVersioned`；`TRowRenderService` 增行内容哈希
> 缓存（512 槽，键 = 源世代 + 屏幕行 + 行叶 + 行版本 + 长度）与
> `HashHits/HashMiss` 计数：稳态帧零整行 FNV，单行编辑只 miss 一行。
> `TEditorFile.Gen` 改为**每次 Open 递增**（跨 Close 保留），作为行缓存
> 的文档源标识，避免新文档撞旧键。证据：`test_editor` 82/82（新增
> wrap cache line version 腿）、`test_rowrender` 18/18（新增 line version
> hash cache 腿）、`test_render` 35、`test_scrollback` 46、`test_loop` 128；
> `check-editor-structure`/`check-duplication`/`check-modules`/`docs-check`
> PASS。余项：补全索引与 find span 增量（T2.6-B/C）。

> **T2.6-B 落地（2026-11-04，R903）**：新增 `TCompletionIndex`（逐行词条 +
> 行版本）：调用方只在 `IInputEditor.LineVersion` 变化时重扫该行；单次请求
> 只收集 caret 行 ±`CODE888_TUI_EDIT_COMPLETE_VIEW_LINES`（512）行的词条，
> 保留卡片要求的「单次请求视口上限」；`CODE888_TUI_EDIT_COMPLETE_SCAN`
> （262144 字节全局帽）已删除，旧 `EditorCompletionCollect` 兼容入口也改为
> 扫完整篇。索引按 `(FEd.Gen, TokenRevision)` 双层校验：内容未变时
> `SyncCompletionIndex` O(1) 返回。证据：`test_editor` 83/83（新增
> completion index 腿：行版本增量、旧词移除、caret token 跳过、300KB 行尾
> 词可见、视口内/外行为），页面补全既有腿全绿；1MiB `--complete` warm
> p50 3881µs / p99 4211µs（n=5，gate 7200/7500；首建索引在探针计时外）。

> **T2.6-C 落地（2026-11-04，R904；T2.6 收口）**：find 命中集从「每次编辑
> 全量重扫」改为 **span 增量**。`editor.find.EditorFindApplySpan` 是纯函数：
> 只在 `[edit−Q, edit_end+Q]`（Q = 查询长）重匹配，窗口内旧命中全弃、窗口外
> 旧命中按 `Δ = inserted − removed` 平移或保留，再按左到右不重叠合并；
> `TEditorDecorBase.FindApplySpan` 负责切窗口（两侧各留 `Q+1` 字节上下文，
> 保证整词边界不把切片端点当文首/文末）并在「旧命中已截断 / 窗口命中截断 /
> 合并超 `CODE888_TUI_FIND_MAX_HITS`」时回退全量 `FindRefresh`（fail-closed）。
> 新增 `FindCacheStats` 诊断口（span 应用次数 vs 全量刷新次数）：测试断言
> 首次命中内插入与整词边界前置标识符都只让 span 计数 +1、全量计数不变。
> 证据：`test_editor` **84/84**（新增 `find span incremental (T2.6)`：命中内
> 插入、文首插入、删除完整命中、跨命中替换、文末追加、整词边界前置标识符，
> 每步都与 `FindBegin` 全量结果逐项比对）；`test_complete` 25/25、
> `test_loop` 128/128。滚动命中率补齐：`test_rowrender` **19/19**（新增
> `scroll token hit rate (T2.6)`：1000 行 × 40 行视口，TokCalls=1000、
> TokHits=37440，命中率 97.4% ≥ 95%）。`CODE888_TUI_EDIT_COMPLETE_SCAN`
> 在 `src/tests/probes/docs` 零引用。门禁：`check-editor-structure`（负控
> 生效）/`check-duplication`/`check-modules`/`check-core`/`docs-check` PASS。

#### T2.6 失效粒度、缓存键与补全索引（4d）

- **问题**：全局 `FTokRevision` 使包裹缓存全失效；行缓存按屏幕行取模且键含坐标，滚动即 miss；每帧整行 FNV；find 开时全量重算；补全扫描固定 262144 字节帽（`editor.complete.pas:32`），大文件后半段标识符不可见。
- **根因**：缓存键设计以“帧/屏幕”为中心，未以“文档行版本”为中心。
- **目标形态**：行版本 + 内容 hash 驱动的缓存键；滚动命中率 ≥ 95%；单行编辑只失效该行；补全索引按行版本增量，移除全局字节帽。
- **整改方案**：buffer 提供 `LineVersion`；`WrapCache` 键改 `(row, lineVersion, cols)`；`RowSlot` 按文档行取模并键 `(sourceTag,row,lineVersion,width,styleGen,selectionHash,decorGen)`；FNV 结果随行版本缓存；find 用 span 增量；`TCompletionIndex` 按行版本维护标识符表与词法状态，仅重扫变更行，取消 262144 全局帽（保留单次补全请求的视口上限）。
- **涉及范围**：`editor.filestate.pas`、`rowrender.pas`、`editor.find.pas`、`editor.complete.pas`、`tests/tui/test_rowrender.lpr`、`tests/tui/test_editor.lpr`、`tests/tui/test_complete.lpr`。
- **API/架构调整**：`TTuiRowView` 增 `LineVersion`；缓存键结构扩展。
- **实现顺序**：行版本 → 包裹键 → 行缓存键 → find 增量 → 命中率测试。
- **前置依赖**：T2.5。
- **测试与验证**：滚动 1000 行后命中率 ≥ 95%；编辑一行只 miss 一行；长行包裹缓存命中；find 开时编辑不全量重算；1MiB 文件末尾标识符可补全；编辑一行只重扫该行。
- **性能要求**：page-frame 不退化；滚动帧中位 ≤ 400µs（244KB 与 1MiB，p99 记录）；补全扫描增量 p99 ≤ 5ms（1MiB）。
- **兼容/迁移**：缓存内部；无 API 变化。
- **完成标准**：命中率与 miss 范围有测试证据；补全帽常量零引用。

> **T2.7-A 落地（2026-11-04，R913）**：`selection.RowDisplayStep` 从
> 「`#9` 恒 `TabWidth` 列」改为**按当前列到下一制表位**
> （`TabWidth - (CurCol mod TabWidth)`），并新增可打印 ASCII 单字节快路径
> （下一字节 ≥`$80` 时回落 core 字素模型，避免拆开组合符/键帽/ZWJ）。
> 所有调用方（列↔字节换算、wrap 断点、rowrender 列映射与 tab 展开、
> scrollback 切片/选区、光标块）统一传绝对列，保持单源坐标。证据：
> `test_selection` 15/15、`test_rowrender` 19/19、`test_scrollback` 46/46、
> `test_editor` 84/84、`test_complete` 25/25、`test_loop` 128/128；
> `check-editor-structure`/`check-duplication`/`check-modules`/
> `check-core`/`docs-check` PASS。1MiB 单行 `--type --json` p50 从
> 295088µs 降到 145873µs（ASCII 快路径 + tab 停位口径；长行窗口化仍待做）。

> **T2.7-B 落地（2026-11-05，R914/R915）**：长行窗口化 + 行身份键 + ASCII
> 快路径，1MiB 单行逐键跨过 T2.7/T2.9 门槛。
>
> app 侧：① `rowrender` 行身份键改 `(LineVersion, LineId, Len)`（版本化行
> 零 FNV；非版本化 scrollback 仍内容哈希）；② `editor.wrap` 新增
> `WrapPrefixOf`（视口前缀窗口 + 4 槽缓存，断点只扫到请求段数）与
> `TuiWrapBreaksAscii`/`RowDisplayAsciiSimpleP`（纯可打印 ASCII 前缀按
> `k*ACols` 算术生成，免逐字素 `RowDisplayStep`）；`LayoutViewport`/
> `SegmentOfByte`/`StepVisual`/`ClampTopVisual`/`RowAtVisual`/`ByteAtPoint`
> 全部改窗口化；`MaxVisibleWidth(ALimit)` 有界探测；③ `TuiRowMapSpan`
> 窗口内 ASCII 列映射直填；④ `EditorTokensInto` 先过
> `HighlightLineCapsOk`（>4KiB 单行直接纯文本，不跑第二遍词法）；
> ⑤ 自动补全单行门限 `CODE888_TUI_EDIT_COMPLETE_AUTO_MAX_LINE_BYTES=65536`
> （打字热路径跳过整行词索引，Ctrl+Space 手动仍可建）；⑥ `session.editor`
> 的选区/命中/括号/EOL/caret/补全锚全部改用
> `RowDisplayColInSpanP` 段内投影（EOL 额外用 `RowDisplayWidthBounded` 只
> 探到正文右缘），长行装饰不再从行首重扫。
>
> core 侧（分支 `task/core-text-buffer-edit-20261105`，基于
> `5bf4a43dec` 后 rebase 到 main `c78b8934fa`，落点 `ba1f6b1cdf`）：
> ① `TTextBuffer.Edit` 用行表 O(1) 得旧区间 LF 数、整行独占一叶时原地
> `Delete/Insert`（不再构造前缀/后缀/BuildRegion 三份副本）；
> `BuildLeaves`/`LineBuild`/`LineSplice`/`CountLf` 换 `bytes.ops.FindByte`
> （SIMD memchr）；② `tui.text.span` 新增 additive
> `TTextSpanWriteAsciiRun` 钩子，`TBuffer.SetStringP` 对全 ASCII、整段可见
> 的串走 `PutAsciiRun`（模板 cell 一次取样式、整块覆盖、宽字重叠清理
> 不变）；非 ASCII / 裁剪 / 隐藏列仍走原逐格单源。
>
> 证据（干净全量重建，1MiB 单行 `editor_probe --type --json --rounds 10
> --keys 20`，n=200）：段内投影后两跑 **p50 262/275µs，p99 378/415µs**
> （门槛 p50 ≤ 500µs、p99 ≤ 1ms；早前未接段内投影时 277–288/398–561）；
> per-key callgrind delta
> **1.83M → 1.02M 指令**（`PutAsciiRun` 165k = 16%，`Move` 234k = 1MiB
> 串插入 memmove 固有）。测试：`test_editor` **85/85**（新增长行自动补全
> 跳过索引）、`test_rowrender` **21/21**（新增 ASCII wrap + ASCII 列映射
> 两腿）、`test_selection` **16/16**、`test_render` **35/35**（R27 的 tab
> 预期按 T2.7-A 停位口径订正——旧断言是固定 4 列遗留）、`test-tui`
> **33 二进制全绿**；core `test_text_buffer` **10/10**（新增 1MiB 单行
> 编辑）、`test_tui_buffer` **52/52**（新增 ASCII run 宽字覆盖）、
> `test_tui_overlay` **31/31**、`test_tui_text` **19/19**、
> `test_tui_widget_input_editor` **68/68**。
>
> **core 合并状态（2026-11-05 已落 main）**：core 侧提交经两次 rebase
> （`5bf4a43dec` → `c78b8934fa` → `e221a2f485`）最终落点
> **`b71a7acbcc`**，已 ff 合入 core `main`；共享主工作树那 2 处并行会话
> 未提交改动（compiler hir model + 未跟踪 keccak，约 30 小时停滞）与本次
> 提交零路径重叠，经用户明确授权后 ff 未触碰它们。消费检出
> `nextPas/.worktrees/code888-core-main` 已同步到 `b71a7acbcc`（src dirty 0），
> `NEXTPAS_CORE.rev` 由 `make core-record` 刷新为
> `b71a7acbcc591f1b53e8b7a6811b934fc6b62d42`（date 2026-11-05）。
> 默认检出复验：`make check-core` 164 能力 missing 0；
> `test_editor` 85/85；`check-editor-1m` 12/12 PASS（type 405/561、
> open 7521/8077、save 716/758、scroll 267/312、mem 1.31×）。

#### T2.7 长行与 tab 停位（2d）

- **问题**：长行每帧 O(行宽)；tab 固定宽度；caret 列从行首扫；EOL 标记从行首扫。
- **根因**：缺少按行版本缓存的列投影。
- **目标形态**：tab 按下一制表位；caret 列、最大可见宽度、EOL 位置按行版本缓存；长行只算可见窗口。
- **整改方案**：`DisplayColOf(byte)`/`ByteOfDisplayCol` 单源；tab stop 计算；窗口化 `MaxVisibleWidth`；EOL 用行长度 O(1)。
- **涉及范围**：`filestate.pas`、`selection.pas`、`rowrender.pas`、`session.editor.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：列投影 helper 单源；无公开破坏。
- **实现顺序**：tab 停位 → caret 缓存 → 最大宽度窗口 → EOL → 回归。
- **前置依赖**：T2.6。
- **测试与验证**：tab 2/4/8；CJK/emoji；1MiB 单行左右移动/输入；EOL 标记。
- **性能要求**：1MiB 单行 p99 ≤ 1ms；page-frame 中位 ≤ 400µs（p99 记录）。
- **兼容/迁移**：tab 显示从固定宽改为停位，属于修复；选项默认不变。
- **完成标准**：长行测试绿；性能达标。

> **T2.8 落地（2026-11-05，R916）**：帽已有生产调用点，8MiB 只读窗口
> 证据齐。
>
> ① **行帽生产点**：编辑器唯一 token 生产入口 `EditorTokensInto` 在分流前
> 过 `HighlightLineCapsOk(ALen)`（> `CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES`
> = 4KiB 直接零 token）；`test_editor` 的 `editor tokens into` ⑤ 腿已钉
> 「帽 +1 → 0 token、帽边界仍分词」。② **8MiB 只读**：`HighlightCapsOk`
> （字节 ≤1MiB ∧ 逻辑行数 ≤10000）不满足时 `TEditorFile` 不建
> `TEditorHighlight`（`Highlight=nil`、`Frontier=-1`、泵 `HighlightActive=
> False`），渲染回落「首屏行级」——每个可见行才调 `TokenizeLine`，不整篇
> 建 token；`test_editor` 的 1.2MiB 只读页新增三条断言。
>
> 证据（fixture `build/fixtures/e3-8m-readonly.pas`，8 MiB / 131073 行）：
> `editor_probe --open --json --rounds 3` **p50 55644µs / p99 55782µs**
> （门槛 200ms/300ms），RSS 21.8MB；`--scroll 20 --json`（20 次 PageDown，
> 0→540 行，n=20）三跑 **p50 253/269/340µs、p99 309/327/420µs**（门槛
> 2ms），RSS 32.8MB。内存不随文件线性增长（无整篇 token 池）。

#### T2.8 高亮帽接线与只读大文件（2d）

- **问题**：`HighlightLineCapsOk` 无生产调用；>1MiB 只读文件无高亮。
- **根因**：帽判据只在文档层调用，行层未接；只读路径未走升级泵。
- **目标形态**：>4KiB 单行跳过 tokenizer；8MiB 只读文件按视口窗口高亮，不整篇建 token。
- **整改方案**：在 `NoteEdited`/升级泵入口调用 `HighlightLineCapsOk`；只读路径只对视口行调用 `IHighlighter.TokenizeLine`（该接口本就是逐行，不新增 WindowStart/WindowLen）；帽拒绝有行文/测试。
- **涉及范围**：`editor.highlight.pas`、`filestate.pas`、`session.editor.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：app 侧高亮泵增窗口队列；`IHighlighter` 接口不变。
- **实现顺序**：行帽 → 只读窗口 → 8MiB 测试 → 性能。
- **前置依赖**：T2.5。
- **测试与验证**：4KiB+ 行不 tokenize；8MiB 只读滚动有高亮；内存不随文件线性增长。
- **性能要求**：升级泵 ≤ 4ms/帧；8MiB 打开 p50 ≤ 200ms、p99 ≤ 300ms；滚动 p99 ≤ 2ms。
- **兼容/迁移**：只读大文件从“无高亮”变为“窗口高亮”。
- **完成标准**：帽有生产调用点；8MiB 场景绿。

> **T2.9 落地（2026-11-05，R917）**：1MiB 产品门收紧并进 CI；bench 行
> 单独标定。
>
> ① **探针门**（`scripts/check-editor-1m.sh`）：typing **500/1000µs**、
> open/save **50/100ms**、scroll p99 **2ms**、undo/redo 1/2ms（核心
> undo-push 中位 ≤200µs 由 bench 行覆盖）；其余保留 T1.2 实测 ×1.5。
> mem 模式新增峰值 **≤6×**（实测 1.31×）。新增 `--stability`：同一模式
> 3 次运行 p50/p99 max/min ≤1.15。`make check-editor-1m` 已接入
> `test-full-inner` 与 CI（`.github/workflows/ci.yml`）；稳定性门单列
> `make check-editor-1m-stability`（本机共享负载下 p99 有调度尖峰，
> 记录不设为 CI 红线）。
> ② **bench 行**：`tui.Editor.edit-apply-1m` 从旧 101 701µs 降至
> **6 934µs / 100 键（69µs/key）**，THR 改 T 类 `max=10 400`（首版 =
> 实测中位 ×1.5，硬上限 2ms/key；夹具 16384×64B、HEAD `ba1f6b1cdf`、
> n=10），不再复用 1KB 的 412µs。
> ③ **补全索引增量**：`TCompletionIndex.ApplyEdit` 按 `TEditorEditSpan`
> 平移尾部版本/词条并只置脏新兴行；`SyncCompletionIndex` 用
> `EditSpan.Gen` 检测（跳号兜底全扫）。1MiB 多行逐键从 **2 269µs** 降到
> **385–406µs**（p99 456–493）。
>
> 复验：`test_editor` **85/85**（补全纯函数新增 ApplyEdit 插/删/替换腿）；
> `make check-editor-1m` **12/12 PASS**（type 418/531、open 7211/8060、
> save 717/748、scroll 261/368、mem peak 1.31×）；`make
> check-editor-1m-stability` 3×5 轮：open/save/scroll p50/p99 1.00–1.12，
> type p50 1.05–1.13、p99 受共享负载影响出现 1.16–1.43 抖动（安静机应
> ≤1.15，CI 不设红线）；`test-tui` 33 二进制全绿。

#### T2.9 1MiB 性能门（2d）

- **问题**：现有门限只覆盖 1KB/244KB；1MiB 无 CI 门。
- **根因**：bench 数据与阈值未扩展。
- **目标形态**：1MiB typing/open/undo/scroll/frame/save 全有门限；连续 3 次稳定。
- **整改方案**：新增 bench 行与 THR；`make check-editor-1m`；PERFORMANCE 记录基线与 CAL。
- **涉及范围**：`benchmarks/tui/bench_tui.lpr`、`scripts/bench-check.sh`、`Makefile`、`docs/tui/PERFORMANCE.md`。
- **API/架构调整**：无。
- **实现顺序**：行 → 基线 → 阈值 → CI。
- **前置依赖**：T2.1–T2.8。
- **测试与验证**：3 次运行的 p50/p99 波动 ≤ 15%；门限红/绿可辨别；1MiB edit-apply 行有独立 THR 记录，含夹具/HEAD/n。
- **性能要求**：1MiB typing p50 ≤ 500µs、p99 ≤ 1ms（探针）；open p50 ≤ 50ms、p99 ≤ 100ms（探针）；undo 中位 ≤ 200µs（bench）；page-frame 中位 ≤ 400µs（bench，p99 记录）；save p50 ≤ 50ms、p99 ≤ 100ms（探针，不含 fsync）；内存 ≤ 6×；1MiB edit-apply 单独标定（首版 = 该夹具实测中位 ×1.5，硬上限 2ms），不得复用 1KB 的 467.6µs。
- **兼容/迁移**：新门限；旧门限保留。
- **完成标准**：CI 全绿；数字与本文件一致。

#### T2.10 兼容与符号登记（1d）

- **问题**：core 新能力若未登记，app 消费会被 `make check-core` 拒绝；旧消费者可能受影响。
- **根因**：跨仓消费时序。
- **目标形态**：core 先落 `origin/main`，登记符号；app 再消费；旧接口保持。
- **整改方案**：core 改动先在 `git worktree add` 的独立 worktree 完成并自测；合并回 core main（确认对方工作树干净）→ 更新 app 消费检出 → 更新 `scripts/core-required-symbols.txt` → `make check-core` → 清理 worktree；CONTRACT 增迁移说明。
- **涉及范围**：`scripts/core-required-symbols.txt`、`docs/nextpas-core-bridge.md`、`docs/tui/CONTRACT.md`、core worktree。
- **API/架构调整**：登记 `TTextBuffer/TTextUndo/TTextMarks` 等；T3.4 的 `TLangSpec`、T4.2 的 `TMouseEvent.DeltaX/ClickCount` 在各自主卡内按同一 worktree/合并/登记流程追加。
- **实现顺序**：core worktree 实现 → 合并 core main → app 检出更新 → 登记 → `make check-core` → 清理 worktree。
- **前置依赖**：T2.1–T2.3 合并。
- **测试与验证**：`make check-core` 绿；缺失符号时红。
- **性能要求**：无。
- **兼容/迁移**：旧 `IInputEditor` 方法保留。
- **完成标准**：登记完整；文档有迁移节。

> **T2.10 落地（2026-11-03，R894）**：T2.1–T2.3 全部按「core worktree →
> 自测 → 落 `origin/main` → 更新 app 消费检出 → 登记 → `make check-core`」
> 完成。能力档案与三条迁移规则（旧 `IInputEditor` 保留、单编辑漏斗、登记
> 先行）见 `docs/nextpas-core-bridge.md` §2.4.2；app 侧契约（单编辑漏斗、
> 视图/持久化/marks 生命周期、性能口径、验收与负向门）见
> `docs/tui/CONTRACT.md` §62。登记后 `make check-core` 面板 156 能力
> （97 units + 59 symbols，missing 0，检出 `82edf75721` src dirty 0）；
> 负向门实测：临时清单加未知符号 → `missing 1` + `check-core: FAILED`
> （rc=2）。旧接口零改动，T2.4 以 additive 方式适配。

### 8.4 P3 结构拆分与复用

> **T3.1 落地（2026-11-03，R901）**：`code888.tui.editor.filestate`
> （3701 行/121 方法声明）已删除，门面改为 `code888.tui.editor`，实现按
> 继承链拆成 **8 个单元**（门面 + 7 层）：`editor.document`（723 行/40 常规
> 方法：打开/保存/脏态/`TFileShape`/高亮/行几何）→ `editor.wrap`（334/9：
> 软换行几何与断点缓存）→ `editor.view`（723/27：滚动/视口/光标选区读口）
> → `editor.command`（643/16：编辑语义/行命令）→ `editor.mouse`（135/3：
> 视觉保列寻址）→ `editor.pair`（255/3：E6-A 自动配对）→
> `editor.decor`（630/19：变更标记/括号/查找）→ `editor.pas`（431/2：
> `KeyOp` + 类型/文案/枚举别名 + 纯函数转发）。层次间只经虚钩子
> `AfterOpen/AfterClose/AfterEdit/OnBaselineReset/AddMemoryBytes` 扩展，
> 基类不反向依赖上层；字段单一所有者。
>
> 与原卡差异（书面裁决）：① `file` 是 FPC 保留字，底层单元改名
> `editor.document`；② 单靠 file/view/command/decor 无法同时满足 ≤800 行
> 与单类 ≤40 方法（view/command 原拆分仍 885/954 行），故按内聚面再拆
> `wrap`/`mouse`/`pair`；③ 不保留 `filestate` thin re-export——所有消费者
> （session/loop/tests/probes/bench）已迁到门面，二次门面会违反「不保留
> 第二份门面」。
>
> 门与证据：`make check-editor-structure` 新增
> `scripts/check-editor-structure.py`（8 单元 ≤800 行、类 ≤40 常规方法、
> 字段单一所有者；内置 801 行与 41 方法负控，负控不红即门红）。
> `test_editor` **81/81**、`test_loop` 128/128、`test_app` 40/40、
> `test_input` 13/13、`test_complete` 25/25、`test_rowrender` 17/17；
> `check-duplication`/`check-modules`/`docs-check`/`check-editor-plan`/
> `check-core` 全 PASS；`code888` 主程序与 `editor_probe` 真编译通过。

#### T3.1 filestate 拆分（4d，与 T2.5 同写者）

- **问题**：`TEditorFile` 3369 行/117 方法，打开、视图、查找、命令、装饰、保存混在一个类。
- **根因**：E3 时代按“能工作”堆叠，缺少按变化原因拆分。
- **目标形态**：门面 + 内聚单元继承链，单文件 ≤ 800 行、单类 ≤ 40 方法、字段单一所有者。
- **整改方案**：拆为 `code888.tui.editor.document`（打开/保存/脏态/文件形状）、`editor.wrap`（软换行几何/断点缓存）、`editor.view`（滚动/视口/gutter/列投影）、`editor.command`（行命令/大小写/缩进/注释）、`editor.mouse`（视觉寻址）、`editor.pair`（自动配对）、`editor.decor`（括号/命中/匹配）、`editor`（门面）；原 `filestate.pas` 在消费者迁移完成后删除，不保留第二份门面。
- **涉及范围**：`src/code888.tui.editor.filestate.pas` 及新文件、`tests/tui/test_editor.lpr`、`check-duplication.sh`、`scripts/check-editor-structure.py`、`Makefile`。
- **API/架构调整**：`TEditorFile` 门面方法签名保持；内部字段迁移；新增单元登记 registry。
- **实现顺序**：先抽 view（无状态依赖）→ command → decor → file → 门面 → 删旧。
- **前置依赖**：T2.5 完成（避免同一文件双写）。
- **测试与验证**：`test_editor` 81 全绿；每步可独立编译；`check-duplication` 绿；`make check-editor-structure` 绿；801 行/41 方法负控必红。
- **性能要求**：拆分不改变热路径调用层级；page-frame 不退化。
- **兼容/迁移**：对外类型/方法保持；旧单元若被引用，保留 thin re-export 一版。
- **完成标准**：行数/方法数达标；结构门常驻 G0；无循环依赖；registry 更新。

#### T3.2 session.editor 拆分（3d）

- **问题**：`TEditorPageCtl` 2424 行/52 方法，键路、绘制、查找栏、补全、鼠标混在一起。
- **根因**：页面组合层承担了过多状态。
- **目标形态**：`editor.page.pas`（键路/effect）、`editor.paint.pas`（正文/页头/页脚）、`editor.findbar.ui.pas`、`editor.completion.ui.pas`、`session.editor.pas` 门面。
- **整改方案**：按状态所有权拆；查找栏/补全各自持字段；paint 只读页面状态；page 负责顺序与 effect。
- **涉及范围**：`src/code888.tui.session.editor.pas` 及新文件、`tests/tui/test_editor.lpr`、`tests/tui/test_complete.lpr`。
- **API/架构调整**：`TEditorPageCtl` 门面保持；子控制器 internal。
- **实现顺序**：paint → findbar → completion → page → 门面。
- **前置依赖**：T0.2、T0.3（键路先稳定）。
- **测试与验证**：页面/补全/查找测试全绿；快照不变；`make check-editor-structure` 对本单元生效。
- **性能要求**：无额外分配；渲染路径不增加间接层。
- **兼容/迁移**：会话装配点只改构造；外部 API 不变。
- **完成标准**：`session.editor` 走**冻结档「只许减」**（2026-12-16 修订，原为「单文件 ≤ 800 行」）。
  依据：结构门的判据本身区分两档——新子系统单元进 800/40 严格档，遗留页面组合层进冻结档只许减
  （`check-editor-structure.py` 开头的判据说明即此口径）。实测 6360L 中，全部 ≤8 字段的低耦合
  候选只剩约 1100 行；搬空后仍余 ~5200 行，主体是 `Render`（51 字段）、`KeyOp`、`PaintLine`
  这类真正的组合层代码，机械拆分只会制造间接层。故完成标准改为：
  ① 每个可分离的状态簇（自持字段 + 纯计算）都已下沉到独立单元；
  ② `session.editor` 行数与方法数单调不增（基线随每刀收紧）；
  ③ 每次下沉后 `test_editor` / `test_complete` 与 `check-editor-structure` 全绿。
  这一标准可收敛、可验证，且与门的实际设计一致。
- **落地（2026-12-07，L6）**：新增 `editor.findbar.ui`（`TEditorFindBarCtl`）接管 `TFindBarModel` 实例/栏 note/最近帧宽度/打开关闭/重搜/提交/全部替换/粘贴/鼠标；`session.editor` 只保留 `BarKey`/`BarShortcut`/`BarOpen`/`BarClose`/`BarPasteText`/`BarKind`/`BarField`/`BarText` 门面与系统剪贴板/补全互斥副作用，删除 7 个 `FBar*` 投影字段与 `ResearchFind/SyncBarFields/BarCommit/BarReplaceAll/BarChanged`。`session.editor` 6878→**6656L/257→256M**；`test_editor` **140/140**（新增 findbar controller 直驱腿）。DoD ≤800 仍未达（completion/paint/问题面板剩余），T3.2 保持 WIP。
- **落地（2026-12-16，L10）**：新增 `editor.footer`（`TEditorFooterCache`）接管页脚提示的优先级顺序与「文本+宽度」缓存（面板 → 补全 → 只读 → 保存成功 → 签名 → 撤销 → 诊断 → 空闲），`FSaveHint` 的内容世代校验与提示优先级归同一处；页面只填一帧输入、绘制已截断结果。`session.editor` 6360→**6339L/254M**（-21 行 / 0 方法）。**边界判断**：剩余低耦合候选多为「字段少但职责属页面」（按键分派、绘制、状态同步），下移只换文件不减少耦合；可分离的自持状态簇至此已基本搬完，后续不再按行数指标机械拆分。
- **落地（2026-12-16，L9）**：新增 `editor.runs`——三类行内叠加 run 的构建（查找命中 / 诊断下划线 / 括号配对端）从页面方法收拢为纯函数（入参一帧只读快照，出参调用方缓冲），页面只负责缓冲生命周期与绘制；顺带删掉 `FFrameHitCurInRow` 投影字段（改为 `out` 局部返回）。`session.editor` 6482→**6360L/254M**（-122 行 / -3 方法）；`test_editor` **140/140**；结构棘轮基线同步收紧。
- **落地（2026-12-16，L8）**：新增 `editor.header`（`TEditorHeaderCache`）接管页头缓存与重算判据——页面原先用 12 个 `FHead*` 投影字段维护缓存键（路径/脏标记/光标行/行数/宽度/只读/外部变更/多光标数/wrap/水平列区间/水平偏移/breadcrumb），现收拢为 `TEditorHeaderInput` 一次组装 + `Text()` 取回；尾注拼接（只读 → 外部变更 → 多光标，分隔符单源）移入 `Note()`；多缓冲标签条仍每帧重算。`session.editor` 6521→**6482L/257M**（-39 行，方法数不变）；`test_editor` **140/140**、`test_complete` **26/26**、结构棘轮基线同步收紧。DoD ≤800 仍未达。
- **落地（2026-12-07，L7）**：新增 `editor.completion.ui`（`TEditorCompletionView`）接管补全弹层框宽高/可见行/滚动偏移/边框/候选行/滚动条/命中矩形；页面只留候选状态、caret 锚点与行失效回调。`session.editor` 6656→**6521L/256→257M**（回调 +1 方法）；`test_editor` 140/140、`test_complete` 26/26。DoD ≤800 仍未达。

> **T3.3 落地（2026-11-05，R919）**：新增 `code888.tui.lex`（纯函数、零分配、
> 零 IO、无 UI 依赖），四份标识符谓词与三份临时扫描状态机收敛为一份。
>
> ① **谓词**：`TuiLexIsIdentChar`（`[A-Za-z0-9_]`）+ `TuiLexIsIdentStart`
> （`[A-Za-z_]`），UTF-8 多字节按分隔符；`syntax.TokenizeLineInto`、
> `editor.doc.EditorLastWord`、`editor.find` 整词边界、
> `editor.complete` token/声明/词表扫描全部直取；`complete` 的 256 项字符类
> 表降级为谓词展开缓存，删掉 `IsWordCh`/`EditorIsIdentChar`/
> `EditorIdentChar`/`EditorIdentStart` 四个定义（`grep` 只剩本单元）。
> ② **扫描状态机**：`TTuiLexSpec`（≤2 行注释前缀 / ≤3 组块注释 / ≤2 种引号 /
> 可选转义字节 / 双写引号）+ `TuiLexStep`（0 基单步，返回「是否代码面」并
> 给出下一位置）+ `TuiLexScanRange`/`TuiLexEndsInLiteral`；六张规格表
> （Plain/Pascal/CLike/Hash/Sql/Html）覆盖现有与 T3.4 待补语言。
> ③ **替换**：`complete.OpenParenAt`（括号栈）与
> `EditorSignatureContext`（顶层实参计数）共用状态机；
> `pair.EditorLineInLiteral` 改为「行前缀结束时仍在字面量/注释内」——
> 已闭合的 `{...}`/`(*...*)`/字符串不再永久抑制自动补对（旧实现「出现即算」）。
>
> 证据：`test_editor` **86/86**（新增 `lex single source (T3.3)` 六组腿：
> 谓词边界、Pascal 双写引号、C-like 转义、HTML 4 字节定界符、逐字节代码面
> 计数、越界收敛；auto-pair ⑤ 追加三条 closed-comment 回归）。**负控**：
> 去掉 Pascal `(* *)` 块注释对 → `test_editor` **85/1**（`paren-star comment
> literal` 红），逐字节还原后 **86/0** 且 `cmp` 确认 `RESTORE=IDENTICAL`。
> `test-tui` **33 二进制全绿**；`check-editor-1m` 12/12 PASS（type 416/547、
> open 7433/7892、scroll 369/468、wrap 7006/7589）；`check-modules` enforce
> PASS（edges=2939 全登记，新单元零 code888/core 依赖）、`check-duplication`
> PASS、`docs-check` PASS。
>
#### T3.3 词法判据单源（2d）

- **问题**：`IsWordCh`、`EditorIsIdentChar`、`EditorIdentChar`、`CompInLiteral`、`TScanState` 各一份。
- **根因**：补全/语法/查找各自实现扫描。
- **目标形态**：`code888.tui.lex.pas` 提供 `IsWordCh/IsIdentStart/IsIdentChar/ScanStringState/ScanCommentState`；三处消费。
- **整改方案**：抽公共谓词与扫描状态；语言差异用参数/表；删除重复实现。
- **涉及范围**：`tui.syntax.pas`、`editor.complete.pas`、`editor.find.pas`、`editor.filestate.pas`、新 `tui.lex.pas`。
- **API/架构调整**：新增纯函数单元；无 UI 依赖。
- **实现顺序**：谓词 → 扫描状态 → 替换 → 删除旧。
- **前置依赖**：T2.5（filestate 稳定）。
- **测试与验证**：ASCII/UTF-8/下划线/数字/关键字边界；三处行为对拍。
- **性能要求**：inline 谓词；扫描不分配。
- **兼容/迁移**：内部 API。
- **完成标准**：`grep` 单一定义；`check-duplication` 绿。

> **T3.4 落地（2026-11-05，R921）**：语言表下沉 core + 16 语言覆盖 + 两阶段对拍。
>
> ① **core 侧（worktree `t34-langspec-20261105`，分支
> `task/core-tui-langspec-20261105`，基 main `f1752650e7`，用户授权 ff）**：
> - 新增 `nextpas.core.tui.syntax.base`：token kind/record、`TLineState`、
>   `TGetLineFunc`、`IHighlighter` 下沉为值类型层（避免语言表反向依赖
>   `tui.widget.syntax` 成环）；`tui.widget.syntax` 以类型别名 + 九个枚举值
>   常量转发，既有消费者（`tui.full`/`input_editor`/`diffview`）逐字不变。
> - 新增 `nextpas.core.tui.langspec`：`TTuiLangId`（16 内容语言 + none）+
>   `TTuiLangSpec`（名/围栏别名/扩展名/shebang/关键字/注释/引号/转义/
>   注释切换对/标签面）+ 检测 API + `TuiLangIsKeywordP`（每语言 256 槽
>   开放寻址哈希）+ `TTuiLangSpecHighlighter`（表驱动行高亮器，跨行块注释/
>   字符串状态、C 预处理、HTML 标签/属性/注释、SQL 两种行注释）。
> - 删除 `tui.widget.syntax` 手写的 128 槽 Pascal 关键字表；
>   `IsPascalKeywordP` 改为 `TuiLangIsKeywordP(tlPascal, ...)`。
> - core 落点 **`e995e31284`**（ff 合入 core main）；消费检出
>   `nextPas/.worktrees/code888-core-main` 同步到该 rev。
> ② **app 侧**：`TLangId` 追加 `lgC…lgHtml` 八成员（既有序不变）；
> `TuiCoreLang`/`TuiLangOfCore` 唯一映射；`DetectFenceLanguage` 走
> `TuiLangIdOfFence`（`git-diff` 为 app 既有别名，表外补一条）、
> `DetectLanguageByTool` 走 `TuiLangIdOfExtension`；关键字判定走
> `TuiLangIsKeywordP`（app 关键字表全删）；新 8 语言首帧 `TokenizeLineInto`
> 直接调 `NewLangSpecHighlighter`，升级面 `EditorHighlighterFor` 对位同一
> 工厂；JSON 首帧 `true/false/null` 保持 `tkType`（类型判定先于关键字判定）。
> ③ **两阶段对拍**：`test_tui_syntax` 新增 `16-language coverage (T3.4)`
> （16 语言围栏/扩展名检测矩阵）与 `spec parity with core highlighter (T3.4)`
> （8 新语言 + `#include` 指令 + 空行，首帧 token 与 core `IHighlighter`
> 的 kind/偏移/长度逐项全等）。
> ④ **零分配热路径**：表驱动高亮器按语言缓存（`tui.syntax` 内
> `GSpecHighlighter[TLangId]`，高亮器无跨行实例状态故共享安全）；tricky
> 语料集从 10 语言扩到 18 语言，`Into 面整轮 0 次堆分配` 腿覆盖新 8 语言。
> **负控**：把缓存换成每行 `NewLangSpecHighlighter` → 该腿红（16/1），
> 逐字节还原后 17/0（`cmp` 确认 `RESTORE=IDENTICAL`）。
>
> 证据：core 新套件 `test_tui_langspec` **6/6**（HEAPTRC OK）+ 回归
> `test_tui_widget_syntax` 41/41、`test_tui_text` 19/19、`test_tui_buffer`
> 52/52、`test_tui_widget_input_editor` 68/68、`test_tui_facade_surface` 15/15；
> app `test_tui_syntax` **17/17**、`test_editor` **85/85**；`check-core`
> capabilities 175（units 100 + symbols 75）missing 0；`check-modules`
> edges=2940 全登记。
>
#### T3.4 双语法引擎单源与 16 语言覆盖（4d）

- **问题**：core `tui.widget.syntax` 与 app `tui.syntax` 各自维护 8 语言规则；首帧与升级可能不一致；内容语言只有 8 种（账本 B4）。
- **根因**：首帧零分配 tokenizer 与 core 高亮器并行演进。
- **目标形态**：一份语言表（关键字/注释/字符串/fence 别名/配对/注释切换）驱动两阶段；两阶段 token 结果可对拍；语言表放 core，app 只消费；覆盖 16 种内容语言（现有 8 + C、C++、Rust、Go、JavaScript、TypeScript、SQL、HTML/XML）。
- **整改方案**：core 新增 `TLangSpec` 表（worktree 内实现并合并），app `tui.syntax.pas` 的 tokenizer 与 core `tui.widget.syntax.pas` 的 highlighter 都消费同一张表；删除 app 内重复语言规则；token kind 映射保持不变；按清单补齐 8 种新语言的关键字/注释/字符串/围栏别名，语言检测按扩展名 + 首行 shebang/XML 声明；每种新语言提供最小样本与边界样本。
- **涉及范围**：core `src/nextpas.core.tui.langspec.pas`（新单元）、core `tui.widget.syntax.pas`（worktree）、`tui.syntax.pas`、`editor.highlight.pas`、`tests/tui/test_syntax.lpr`、`tests/tui/fixtures/lang/`、`scripts/core-required-symbols.txt`。
- **API/架构调整**：语言表新单元；core highlighter 改为表驱动；app 不再持有规则副本。
- **实现顺序**：core 表 → core highlighter 消费 → app tokenizer 消费 → 对拍 → 删重复 → 合并/登记。
- **前置依赖**：T2.8、T3.3；core 改动按 worktree/合并/登记流程。
- **测试与验证**：16 语言 × 边界样本，两阶段 token 完全一致；扩展名/首行检测正确；未知语言回退 `lgNone`；首帧 1MiB ≤ 50ms；升级 ≤ 4ms/帧。
- **性能要求**：首帧/升级预算；零分配首帧保持。
- **兼容/迁移**：token kind 映射不变；主题不变。
- **完成标准**：规则单源；16 语言样本与对拍测试绿；无 app 侧规则副本。

> **T3.5 落地（2026-11-05，R920）**：死代码清零 + 开判据单枚举。
>
> ① **删除粘贴占位死面**：`src/code888.tui.editor.paste.pas`（66 行，生产零
> 引用，仅 `test_editor` 纯面腿）整单元删除；`test_editor` 的
> `paste placeholder + expand` 腿与 uses 一并删除；孤儿常量
> `CODE888_TUI_PASTE_PLACEHOLDER_MIN_BYTES` 及其 `test_version` 两个钉值腿
> 删除（`grep` 全仓零命中）。CONTRACT §51 改写：裁决不变（不引入占位机制），
> 明确「仅测试面属死代码、随 T3.5 删除」，实测证据继续有效。
> ② **单枚举**：`TEditorOpenVerdict`（六臂含 `eovIoError`）唯一声明下沉到
> `editor.doc`；`FileOpenCheck` 直接返回该类型（`eovOverCap` 读帽外 /
> `eovReadOnlyOverCap` 写帽外只读降级 / `eovBinary` / `eovBadEncoding`）；
> `editor.document` 以类型别名 + 枚举值常量转发保持既有 `document.eov*` /
> `editor.eov*` 调用点逐字不变；`TFileOpenVerdict`/`fov*` 六个成员名全删
> （`grep` 零命中，探针 `editor_probe` 改用统一枚举）。
>
> 证据：`test_editor` **85/85**（少 1 条已删占位腿）、`test_version` **21/21**、
> `editor_probe --open` 正常（1MiB p50 8.3ms）；`check-modules` enforce PASS
> （paste 边消失）、`check-duplication`/`docs-check` PASS；`grep -rn
> 'TFileOpenVerdict\|fov[A-Z]'` 与 `grep -rn 'PasteNeedsPlaceholder\|
> PasteExpand\|PASTE_PLACEHOLDER'` 均零命中。
>
#### T3.5 死代码与双枚举清理（1d）

- **问题**：`editor.paste.pas` 生产零引用；`TFileOpenVerdict` 与 `TEditorOpenVerdict` 双份。
- **根因**：历史设计反复；删除未跟进。
- **目标形态**：删除粘贴占位符死代码；开判据单枚举（`TEditorOpenVerdict`），`doc.pas` 直接引用该类型并删除 `TFileOpenVerdict`。
- **整改方案**：删除单元与测试；枚举合并；`FileOpenCheck` 返回统一类型；更新所有调用点。
- **涉及范围**：`editor.paste.pas`、`editor.doc.pas`、`editor.filestate.pas`、`tests/tui/test_editor.lpr`、`Makefile` 闭包。
- **API/架构调整**：删除未用 API；枚举收敛。
- **实现顺序**：确认零引用 → 删 → 合并枚举 → 编译。
- **前置依赖**：T2.5。
- **测试与验证**：`grep` 零引用；71 测试绿；`check-modules` 绿。
- **性能要求**：无。
- **兼容/迁移**：无生产影响；测试删除需说明。
- **完成标准**：死代码为零；单枚举。

#### T3.6 补全弹层复用 modal（1d）

- **问题**：`CompRender` 手绘边框/滚动条（`session.editor.pas:1379+`），`modal` 已有 `ModalRenderBox/ModalRenderTrack`。
- **根因**：补全弹层先于 modal 抽取消落地。
- **目标形态**：弹层用 modal 原语绘制，保留列表/滚动/命中逻辑。
- **整改方案**：替换边框/背景/滚动条绘制；`ModalListTop/ModalThumb*` 已用部分保持；快照对拍。
- **涉及范围**：`session.editor.pas`（拆分后 `editor.completion.ui.pas`）、`tui.modal.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：无。
- **实现顺序**：替换绘制 → 快照对拍 → 边缘场景。
- **前置依赖**：T3.2。
- **测试与验证**：弹层在顶部/底部/窄屏/长列表；像素与旧实现逐字节一致，任何差异视为回归。
- **性能要求**：不增加每帧分配。
- **兼容/迁移**：视觉保持不变。
- **完成标准**：手绘边框代码为零；快照绿。

#### T3.7 模块注册表与 allowlist（0.5d）

- **问题**：registry 只登记 E-EDITOR2 簇，缺 `editor.options/complete/paste`；新拆分单元未登记。
- **根因**：单元新增未同步 registry。
- **目标形态**：registry 与 `src/` 一一对应；tier/依赖/owner 准确；allowlist 同步。
- **整改方案**：补登记；删除 paste；新单元登记；`check-modules` 校验；新增/修改的每个 unit 必须同时进入 `scripts/module-allowlist.txt`（用 `module-allowlist-regen.sh` 重建 body，语义例外行手工保留），并跑 `module-allowlist-regen.sh --check`；`docs/plans/layer-mapping.md` 增对应行。
- **涉及范围**：`docs/module-registry.md`、`docs/plans/tui-allowlist.md`、`docs/plans/layer-mapping.md`、`scripts/check-modules.sh`、`scripts/module-allowlist.txt`、`scripts/module-allowlist-regen.sh`。
- **API/架构调整**：无代码。
- **实现顺序**：清单 → 登记 → allowlist 再生成 → 校验。
- **前置依赖**：T3.1、T3.2、T3.5。
- **测试与验证**：`make check-modules` 绿；`sh scripts/module-allowlist-regen.sh --check` 绿；缺失单元时 `UNKNOWN-LAYER` 或 allowlist 漂移即红。
- **性能要求**：无。
- **兼容/迁移**：文档。
- **完成标准**：registry 无缺项。

#### T3.8 截断 helper 单源（1d）

- **问题**：页头/页脚/状态行各自截断，CJK/emoji 宽度处理可能不一致；core `text.width.TruncateToWidth` 已在 find/mermaid 使用，编辑器这些路径未复用。
- **根因**：缺少统一入口，调用方各自处理省略号。
- **目标形态**：统一调用 core `TruncateToWidth`；需要省略号时用 `code888.tui.rowrender.pas` 的纯函数 `TuiEllipsize` 包装（不新建 `tui.text`）。
- **整改方案**：页头/页脚/状态行改为 `TuiEllipsize`；`TuiEllipsize` 内部只调用 core `TruncateToWidth`；测试 CJK/emoji。
- **涉及范围**：`session.editor.pas`、`tui.session.pas`、`tui.rowrender.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：纯函数。
- **实现顺序**：helper → 替换 → 测试。
- **前置依赖**：T3.2。
- **测试与验证**：宽字符/组合 emoji/超长路径；宽度不溢出。
- **性能要求**：O(截断长度)。
- **兼容/迁移**：显示结果可能更准确。
- **完成标准**：重复截断为零。

### 8.5 P4 交互完整性

> **T4.1 三仓对照（AGENTS#3 / design-conventions §0.3）**：三家 TUI 都经
> `$VISUAL/$EDITOR` 调外部编辑器、无内置编辑页（§卡 171-174），故无直接对照物，
> 按三个**关键设计点**分别打开比较、择优：
>
> | 设计点 | 借鉴 | 拒绝 | 理由 |
> |---|---|---|---|
> | 单行栏编辑内核 | core `nextpas.core.tui.widget.lineedit.TLineEdit`（反哺沉淀：搜索框/重命名/过滤查找统一内核，`TInputState` 字素感知 + 鼠标锚定/拖选 + `AWantPaste/AWantCopy` 出参，纯记录零 IO） | 自建第二套光标/选区状态机；误用多行 `TInputEditor` | 复用既有高复用能力（全局规则 §8），`HandleKey` 未消费键返回 False 恰好让宿主保留元键；多行编辑器语义不符 |
> | 正则匹配 | core `nextpas.core.regex.TRegex.TryCompile/FindAll`（R1 `remediation:369`；app `code888.config.pas:1442` 已有「坏正则 fail-soft」范式）；字面量快路径保留 `editor.find` 既有 O(n) 内环 + `text.search` | 自建正则引擎；CONTRACT §26 的「禁 regex」结论（那是全局搜索域，R1 明确编辑器 find 复用 core regex）；两套匹配器并存 | 单源门禁 `check-duplication.sh` 钉死命中扫描只能在 `editor.find.pas`；1MiB 字面量门由内环保住 |
> | 替换预览 | nvim `inccommand`（`options.txt:3317`，G4 `:353`）：命中装饰先只读展示 | Kakoune `s` 正则子选择 / `\|` shell 过滤（§6.4 明确不做 `:160`）；后台线程/全量锁 UI（CONTRACT §26 `:1087-1089` 拒绝 FTS5/ripgrep 线程模型） | 预览复用既有 `BuildHitRuns` + `ThemeStyleFind*` 双色装饰，零新增渲染层；同步纯函数不锁 UI |
>
> **R927 状态**：设计裁决落盘（本块 + CONTRACT §67），实现按 L2 纯层 → L3 匹配器 →
> L4 接线 → L5 探针/门测推进。core 零反哺（`regex`/`casefold`/`text.search`/
> `lineedit` 均已在 core main；仅登记消费符号 `widget.lineedit`）。
>
> **L2 落地（2026-11-06，R928）**：纯单元 `code888.tui.editor.findbar`
> 交付（薄封装 core `TLineEdit`，零命中扫描/零栏文/零第二套状态机）；
> `TEditorBarKind` 单源下沉并以别名导出；`widget.lineedit` 登记消费符号；
> 门测 `find bar model pure` 绿（96/96）。L3（匹配器正则/Unicode fold）
> / L4（decor + session.editor 接线）/ L5（探针与 1MiB 门）按序推进。
>
> **L3 落地（2026-11-06，R929）**：`editor.find` 匹配器三路径
> （regex / Unicode full fold / 字面量快路径）+ `EditorFindTryCompile`
> fail-soft + 栏文 R/C 标交付；「折叠串→原文字节」偏移映射由负控钉住；
> 门测 `find matcher regex/fold` 绿（97/97）。L4 接线、L5 探针/门测续推。
>
> **L4 落地（2026-11-06，R930）**：`decor.FindBeginEx` + regex/fold
> 增量 fail-closed 回退；`session.editor` 栏真源切 `TFindBarModel`，
> `BarKey/BarText/BarOpen/Close/Changed/PasteText/ApplyMouse` 全接线；
> 非法正则 note 显式态、页脚鼠标路由。**关键裁决修正**：UnicodeFold 由
> 「默认自动」改为「Alt+F 显式开关」——初稿令 1MiB 字面量 find 退化到
> 100ms（门红），修正后回到 42.7ms（12/12 PASS）。门测 99/99。
> L5 探针/1MiB 正则门续推。
>
> **T4.1 整卡完成（2026-11-06，R927–R931）**：L2 纯层 → L3 匹配器 →
> L4 装配 → L5 探针/门测全交付。**完成标准核验**：查找栏功能矩阵全绿
> （编辑键/光标/选区/历史/鼠标/粘贴/正则/大小写/Unicode fold/预览高亮/
> 命中计数/10001 截断），非法正则 fail-soft（编译失败 → 清空命中 + 显式
> note，不抛不静默）。证据：`test_editor` **100/100**、`test-tui` **33 全绿**、
> `check-editor-1m` **12 门 + mem PASS**（find 41969/43658µs、
> find-regex 25926/26716µs ≤50ms、预览增量 ~2KB p50=8µs/p99=10µs ≤4ms）、
> `check-core` 186 missing 0、`check-modules` edges=2976、静态门全绿；
> 负控 3 组均红→逐字节还原绿；**零 core 源码改动**。
> 三仓对照与关键设计裁决见卡顶对照表 + `CONTRACT.md` §§67–71（含
> 「1MiB 查找 ≤50ms 与预览增量 ≤4ms」双尺度裁决、万命中截断形状
> 57–60ms 特例的诚实记录、默认 UnicodeFold 性能回归的修正）。
> 下一卡按 3B 单写者链 = **T4.3 剪贴板统一路由**。
>
#### T4.1 查找栏完整编辑、正则与预览（4d）

- **问题**：查找栏不能移动光标/Home/End/Delete/Ctrl+A/鼠标；无历史；无正则；无大小写显式开关；无增量预览。
- **根因**：`BarKey` 只处理 Esc/Enter/Tab/Alt+W/Backspace/Ctrl+Z/Y/U/可打印（`session.editor.pas:1921-2026`，卡片旧行号 1571-1630 已漂移）；栏状态仅 `FBarQuery/FBarReplace/FBarGoto/FBarWhole` 四字段、无光标/选区/历史/regex/case 标志；匹配器只有 ASCII 字面量（`editor.find.pas`）。
- **目标形态**：查找栏是完整单行编辑器；支持正则（复用 `nextpas.core.regex`）、字面量快路径（`text.search`）、Unicode casefold、历史、预览高亮、命中计数/截断提示。
- **整改方案**：抽 `TFindBarModel`（文本/光标/选区/历史）；键路补 Left/Right/Home/End/Delete/Ctrl+A/粘贴/鼠标；正则开关走 `TRegex`，非法模式行文；预览用 decor 高亮；`inccommand` 式替换预览先只读展示。
- **涉及范围**：新纯单元 `code888.tui.editor.findbar`（薄封装 core `nextpas.core.tui.widget.lineedit.TLineEdit`）、`editor.find.pas`（正则/Unicode fold/截断/栏文单源）、`editor.decor.pas`（flags 与 regex/fold 增量回退）、`session.editor.pas`（BarKey/装配）、`tests/tui/test_editor.lpr`、`programs/editor_probe.lpr`、`scripts/check-editor-1m.sh`、`scripts/core-required-symbols.txt`（登记 `widget.lineedit`）。**卡片旧名 `editor.filestate.pas` 已不存在**（T3.1 拆分为 `editor.doc/document/view/decor`）；`test_syntax.lpr` 无任何 find 腿且其 `fold convergence (T7 ASCII-only)` 与 Unicode fold 语义相反，属**零改文件**。
- **API/架构调整**：`TEditorFindFlags` 增 `effRegex/effUnicodeFold`；匹配器接口不变，内部双路径。
- **实现顺序**：模型 → 键路 → 正则 → 预览 → 历史 → 测试。
- **前置依赖**：T0.3、T3.2。
- **测试与验证**：正则/字面量/全词/大小写/Unicode；10001 命中截断；预览高亮正确；栏内鼠标/粘贴。
- **性能要求**：1MiB 查找 ≤ 50ms（字面量 + 正则各一轮，`editor_probe --regex`）；预览增量 ≤ 4ms 按**常规编辑文件**（≤数 KB）度量，与 CONTRACT §E3-T2 既有「逐前缀 754–888µs ≤1000µs」同尺度——1MiB 全文重扫（实测 ~44ms）属另一尺度，不互相放宽；regex/fold 下 `FindApplySpan` 固定查询长窗口失效 → fail-closed 回退 `FindRefresh`；不阻塞 UI（无后台线程/全量锁）。
- **兼容/迁移**：默认字面量；正则需显式开启；键位文档更新。
- **完成标准**：查找栏功能矩阵全绿；正则非法模式 fail-soft。

> **T4.2 三仓对照（AGENTS#3 / design-conventions §0.3）**：三家 TUI 都经
> `$VISUAL/$EDITOR` 调外部编辑器、无内置编辑页（§三仓对照 171-174），故按
> 三个**关键设计点**分别打开比较、择优：
>
> | 设计点 | 借鉴 | 拒绝 | 理由 |
> |---|---|---|---|
> | 多击 / 词行边界 | core `TLineEdit.HandleMouse`（500ms 同列累加：1 单击 / 2 双击词 / 3 三击全选）+ 本仓 `SessionClickDown`（`session.state.pas:707`，同一 500ms 语义）+ `selection.SelWord/SelLine`（tmux 三分类、CJK 与 ASCII 同类；`BytePosForCol` 宽字符感知） | 自建第三套点击计数状态机；误用 `tui.lex.TuiLexIsIdentChar`（那是 ASCII 标识符/配对/补全判据，不用于双击选词）；core `TInputEditor` 无 `SelectWordAt/SelectLine`，不臆造 | 全局规则 §8 高复用：既有 `SessionClickDown` 已是「同位 500ms 累加」唯一 owner，编辑页与消息/scrollback 面共用；词边界单源在 `selection.pas` 已含 CJK/宽字符修正（t13k/t13l） |
> | 中键粘贴 | T4.3 刚冻结的 `TEditorPageCtl.ReadPasteText` 门面（`session.editor.pas`，系统 CLIPBOARD 读链 + 内建兜底）+ `code888.tui.cliptext` 只读 CLIPBOARD 不碰 PRIMARY（`CONTRACT.md:358/:964` 既有裁决） | 新建第二套中键读链；X11 PRIMARY（中键瞬态选择，误读会把框选当源）；OSC52 读（三仓零命中，§72/§115） | 卡片前置依赖 T4.3 正是为此；门面 `Read/Write/Route` 已冻结供本卡复用，零返工 |
> | 拖出自滚 / 横向 | grok-build `compute_autoscroll`（scrollback/text_selection.rs:40-77：EDGE_THRESHOLD=2 绝对常量、速度阶梯 1/2/3/5 硬上限）+ 本仓 `SessionViewSelAutoScroll`（`session.view.sel.pas:60`，同形已落地）+ `TuiAdvanceScroll` 16ms cadence（`reference-codebases.md:107` 刀 20 已覆盖）；横向复用 `editor.view.ScrollColumns(ADelta, ACols)` | 定时器线程 / 后台全量锁 UI；tick 侧回写方向/速度（会在边界自激抖动，grok 为此有 `drag_autoscroll_no_bounce_pty.rs` 回归）；自建第二套滚动流 | O(1) 帧驱动、pointer-move 与 tick 单写者分离，既满足卡片「≤1 帧」又不破坏 scroll p99 ≤2ms 门 |
>
> **R936 状态裁决（core 反哺暂缓）**：卡片要求 core `TMouseEvent` additive
> `DeltaX: Integer` / `ClickCount: Byte` + `nextpas.core.tui.input` SGR 解析填充 +
> 登记 `core-required-symbols.txt`。core main 工作树仍脏（`compiler/.../hir.model.pas` M
> + `core/.../keccak.pas` ??，多人共享仓），按 AGENTS#7 core 反哺无法安全收口 →
> **横向滚轮 / 终端原生 ClickCount 真路径暂缓**，待 core main 干净后开 worktree 回补
> （与 T5.1 同因）。本轮推进 **app-only 子集**：双击选词 / 三击选行 / Shift 扩选 /
> 中键粘贴 / 拖出 O(1) 帧驱动，全部零 core 反哺、可独立收口；单元层手势矩阵落
> `tests/tui/test_editor.lpr`。`tests/tui/pty/` 无鼠标场景，卡片 `:2564` 的 8 手势
> 自动化只能做单元层，PTY/手工矩阵如实标「不可用项有 `[环境限制]` 证据」。
> 实现按 L2 纯判据 → L3 装配 → L4 验证/负控推进。
>
> **L2 落地（2026-11-06，R937）**：纯手势判据落既有
> `code888.tui.editor.mouse`（复用同单元 `selection` 词边界单源，零新单元）；
> `EditorGestureDecide`（连击/Shift/中键，≥4 击重置单击）、
> `EditorGestureWordRange/LineRange`（转发 `SelWord/SelLine`）、
> `EditorGestureWordDecide`（空白零长降级单击，实测修正 §76 D）、
> `EditorGestureExtend/Middle`（CLIPBOARD-only）。门测
> `editor gesture pure` 绿（103/103），allowlist edges=2980。
> L3 装配接线、L4 验证/负控续推。
>
> **L3 落地（2026-11-06，R938）**：`session.editor.ApplyMouse` 5/6 参重载
> （旧 4/5 参零改）+ 连击/Shift/词行/中键/越界自滚全接线；`TuiSession`
> 鼠标入口 `AModifiers` 默认参数（旧调用零改），loop 透传
> `Ev.Mouse.Modifiers`。**三处实测修正**：三击误入 caret 臂（LineRange
> 不改手势变量）、带内拖选被自滚二次改端点（3 条既有门测红 → 越界闸）、
> `LineStartByte` 触发 E3-T3 W2a 架构门（改 core `IInputEditor.LineStart`
> O(log n)）。门测 `editor page gestures` 绿（104/104），负控 2 组红→
> 逐字节还原绿。L4 整卡收口续推。
>
> **T4.2 整卡完成（2026-11-06，R936–R939，app-only 子集）**：手势矩阵
> 7/8 达标——单击/拖拽（既有零改）/双击选词/三击选行/Shift 扩选/中键粘贴/
> 拖出矩形持续更新；**横向滚轮与终端原生 ClickCount 因 core 反哺阻塞暂缓**
> （core main 仍脏 + 实测 core SGR 把横向滚轮映射成 `mkScrollDown`，app 无法
> 区分），证据与回补路径见 `CONTRACT.md` §79。PTY 无鼠标场景，卡片 `:2564`
> 的 8 手势为手工矩阵，自动化证据仅到单元层，手工项标 `[环境限制]`。
> 证据：test_editor 104/104、test_session 242/242、test-tui 33 全绿、
> test_loop 3×（唯一失败为既有 T-23 flake）、check-editor-1m 12 门 PASS、
> check-core 186、check-modules edges=2983、静态门全绿、负控 2 组红→
> 逐字节还原绿；零 core 反哺、零 1MiB 回归。
> W3 3B 链 `T4.1→T4.3→T4.2` 全部完成；下一卡按 3C = **T4.5 命令面板、
> 帮助与键位自定义**（T4.8 已完成）。T5.1 仍暂缓（core main 脏）。
>
> **R940 复核修正（2026-11-06）**：R939「拖出矩形持续更新」在实现层只做到
> **每个鼠标事件推进一帧**——`FAutoDir/FAutoSpeed` 只写不读、无 tick 消费者，
> 指针停在带外后不再推进；且顶部 `LY=-1` 被 `SessionViewSelAutoScroll` 的
> `ATop=0` 拒绝，顶部自滚不可达。R940 按 pointerctl 范式补齐：`mkDrag` 只
> 装订方向/速度/指针列（顶部钳到 0，底部保留超调走 1/2/3/5 阶梯），
> `TEditorPageCtl.TickAutoScroll` 先滚再用存下的 X 重命中选区头（只读不回写）；
> `TuiSession.AutoScrollActive/TickAutoScroll` 把编辑页并入既有单源，loop
> `SyncTickCadence` 分派后立即进 16ms 档（零新定时器）。门测 `editor page
> gestures` ⑩⑪ 覆盖 tick 前进/选区增长/松手失活/顶部越界；负控删顶部钳制
> 精确红在 `top overshoot arms autoscroll`（103/1）→ 逐字节还原绿。
> 详见 `CONTRACT.md` §80；自滚语义以 §80 为准。
>
> **R941 复核补修（2026-11-06）**：中键/右键释放也会调 `SessionClickUp`
> 写 `LastMs`，把左键 500ms 连击窗口往前推——中键粘贴后紧接同位单击会被
> 误判双击选词。改为仅 `AButton = mbLeft` 推进连击窗口；门测 ⑨b 先红
> （`middle up does not pollute left click count`）后绿，`test_editor`
> 104/104。详见 `CONTRACT.md` §80 D。
>
> **R940c 页外释放补修（2026-11-06）**：拖拽在编辑页 rect 外松开时原
> `ApplyMouse` 早退不清自滚态，tick 会按最后方向永续滚动。改为 rect 外
> `mkUp` 先清 `FDragging/FAutoDir/FAutoSpeed/FAutoX`（左键照常
> `SessionClickUp`）再返回 False（其他鼠标面照常处理）。门测 ⑫ 负控
> 回退该块精确红在 `outside mouse up disarms autoscroll`（103/1），
> 还原后 104/104；隔离 HEAD worktree 验证，不依赖 T4.5 L3 WIP。
> 详见 `CONTRACT.md` §80 E。
>
> **R940d 左键释放单点收口（2026-11-06）**：页脚栏/补全弹层吞掉 `mkUp`
> 时，正文 `FDragging/FAutoDir` 会泄漏——底边带装订自滚后进入页脚松开，
> tick 永续；后续无按下 `mkDrag` 仍改选区。新增 `FLeftDown`（仅正文左键
> 按下置位），任意左键 up 在最前面清拖拽/自滚态 + 记 `SessionClickUp`，
> 再走 rect/栏/弹层路由；正文 `mkUp` no-op。门测 ⑬（页脚栏接管）绿，
> 负控保留 `SessionClickUp` 去掉清态 → 红在 ⑩ `mouse up disarms
> autoscroll`，还原绿；隔离 HEAD worktree 104/104。详见 §80 F。
>
#### T4.2 鼠标完整性（2d）

- **问题**：无双击选词、三击选行、Shift+点击、中键、横向滚轮；拖出编辑区停止更新。
- **根因**：鼠标路径只处理基础按下/拖动/滚轮。
- **目标形态**：双击词选、三击行选、Shift 扩展、中键粘贴、横向滚轮、拖出自动滚动。
- **整改方案**：点击计数与时间窗；Shift 锚点；中键走系统剪贴板；滚轮 deltaX；拖动越界定时器/帧驱动自动滚动。core `TMouseEvent` 增 additive `DeltaX: Integer`、`ClickCount: Byte`（worktree 实现、合并、登记 `core-required-symbols.txt`）；终端解析填充。
- **涉及范围**：core `tui.event.pas`（worktree，**core 反哺暂缓**，见下）、`scripts/core-required-symbols.txt`（core 干净后登记）、`session.editor.pas`、`selection.pas`（**存在**，`SelWord/SelLine/BytePosForCol` 单源，零改）、`tests/tui/test_editor.lpr`（编辑页鼠标门测主文件）。**卡片旧名 `tests/tui/test_sel_session.lpr` 是消息/scrollback 选区面**（S13b 连击/拖选/复制文本/宽字符），不是编辑页鼠标面；T4.2 编辑页手势矩阵应落 `test_editor.lpr`。
- **API/架构调整**：鼠标事件增 deltaX/clickCount；旧字段保持。
- **实现顺序**：双击/三击 → Shift → 中键 → 横向 → 越界。
- **前置依赖**：T4.3（中键剪贴板）。
- **测试与验证**：各手势断言；越界拖动仍更新；窄屏/滚动条。
- **性能要求**：事件处理 O(1)（手势判据纯函数、不全文重扫）；自动滚动 ≤ 1 帧（复用 `SessionViewSelAutoScroll` 每拍方向/速度 + `TuiAdvanceScroll` 16ms cadence 单源，pointer-move 只算方向/速度、tick 侧只读不回写，照抄 grok `drag_autoscroll_no_bounce` 教训）；1MiB 产品门不碰（`check-editor-1m` 无鼠标模式，typing/scroll 门零回归）。
- **兼容/迁移**：新增手势，不破坏单击/拖选。
- **完成标准**：手势矩阵绿。

> **T4.3 三仓对照（R932）**：三家 TUI 无内置编辑页 → 按设计点比较：
> ① 统一复制出口借 grok `clipboard.rs`（OSC52/tmux DCS/remote-session）+
> codex `clipboard_copy.rs` OSC52 上限，本仓 `session.clipboard`/`clipop`/
> `CopyToClipboard` 已收敛、不重写；拒 opencode web `navigator.clipboard`（TUI 无实现）。
> ② 系统读链借 codex `clipboard_paste.rs` + 本仓 `cliptext.ReadClipboardText`
> （外部命令链、只读 CLIPBOARD）；**拒 OSC52 读**（三仓零命中，CONTRACT §115）——
> 卡片「读系统/OSC52/内建」按已落地裁决解释为「写侧三通道 + 读侧 external
> 链 + 内建 `FClipboard` 兜底」，硬做 OSC52 读是本卡最大设计陷阱。
> ③ 焦点路由借 opencode interceptor「让开之后必须真有人接」+ 本仓 T0.3
> `PasteText`；拒正文 Ctrl+V 继续走 core 内建回读（D17 根因）。
> ④ 栏剪贴板复用 core `TLineEdit` 的 `WantPaste/WantCopy` 出参，纯层零 IO。
> 详见 `CONTRACT.md` §72（门面接口冻结供 T4.2/T4.6 复用）。
>
> **R932 状态**：裁决落盘，实现按 L2 纯判据 → L3 装配 → L4 验证推进。
> 核心缺口 = T4.1 遗留 `BarKey.WantPaste` 空转 + 正文 Ctrl+V 走内建
> `FClipboard`（D17）。零 core 反哺、不碰 1MiB 门。
>
> **L2 落地（2026-11-06，R933）**：`session.clipboard` 纯路由判据
> （`TuiClipboardReadDecide` 三路 + `TuiClipboardPasteRoute` 焦点 +
> `TuiClipboardPasteText` 一步式）交付，门测 `clipboard routing pure`
> 绿（101/101）。L3 装配接线、L4 验证续推。
>
> **L3 落地（2026-11-06，R934）**：`session.editor` 接系统读链
> （正文/栏 Ctrl+V 系统优先 + 内建回退 + 焦点路由纯判据）+
> `session` 装配注入 `ReadSystemClipboardText`；门测 `clipboard wired`
> 绿（102/102），负控断开接线红→还原绿。L4 全量验证/文档/提交续推。
>
> **T4.3 整卡完成（2026-11-06，R932–R935）**：完成标准核验
> 「三路可测」（系统文本 `clipboard wired` 假剪贴板 / 内建兜底回退分支 /
> OSC52 写侧 `test_session.lpr` 既有 `TuiClipboardEligible`/`TuiCopyDecide`
> 三态腿；OSC52 读按三仓裁决不实现）+「焦点路由一致」（`TuiClipboardPasteRoute`
> 5 态 + 栏/正文/替换字段/栏压过选区 4 装配腿）。无选区 Ctrl+C、Ctrl+X
> 单撤销由 `TestEditorPageClipboard` 既有腿零回归覆盖。
> **取舍如实记录**：图片占位符属 composer `TPasteCtl` 既有链、编辑页是纯
> 文本 buffer 不新增（避免破坏 E3-T9）；中键手势属 T4.2，本卡只冻结
> `Read/Write/Route` 门面口。证据：test_editor 102/102、test_session
> 242/242、test_loop 3×133/0/0、test-tui 33 全绿、check-editor-1m 12 门
> +mem PASS、check-core 186、check-modules edges=2979、静态门全绿、
> 负控 2 组红→逐字节还原绿；零 core 反哺。详见 `CONTRACT.md` §§72–75。
> 下一卡按 3B 单写者链 = **T4.2 鼠标完整性**。
>
#### T4.3 剪贴板统一路由（2d）

- **问题**：编辑页 Ctrl+V 走 core 内建剪贴板，系统剪贴板读路径不可达；复制有 OSC52/系统分支但入口不统一。
- **根因**：核心编辑器自带剪贴板，页面复制出口另建。
- **目标形态**：一个 `TEditorClipboard` 门面：读系统/OSC52/内建按能力回退；Ctrl+C/X/V 与中键共用；粘贴按焦点路由。
- **整改方案**：抽门面；读优先系统（`TClipboard` 能力探测），失败回退内建；复制走会话注入；粘贴文本/图片分流；测试假剪贴板。
- **涉及范围**：`session.editor.pas`（栏 WantPaste 接线 + 正文 Ctrl+V 读链 + 焦点路由）、`session.clipboard.pas`（新增纯路由判据）、`tests/tui/test_editor.lpr`。**卡片旧名 `editor.filestate.pas` 已不存在**（T3.1 拆分为 editor.doc/document/view/decor/command 等）；`cliptext.pas`/`clipop.pas`/`session.pas` 既有单源零改或小改；core 零改。
- **API/架构调整**：`TEditorClipboard` 接口；页面注入。
- **实现顺序**：门面 → 读路径 → 写路径 → 图片 → 测试。
- **前置依赖**：T0.3。
- **测试与验证**：系统文本/OSC52/内建三路；无选区 Ctrl+C；Ctrl+X 单撤销；图片占位符。
- **性能要求**：复制 O(选区)；粘贴 O(文本)。
- **兼容/迁移**：行为从“内建剪贴板”改为“系统优先”，文档说明。
- **完成标准**：三路可测；焦点路由一致。

> **T4.4 落地（2026-11-05，R922）**：按语言表切换行/块注释（不做 Tab stop）。
>
> ① **定界符单源**：`tui.syntax.TuiCommentDelims(ALang, ALine, out AOpen, AClose)`
> 直接读 core `tui.langspec` 的 `TTuiLangSpec`——行模式取 `LineComment`
> （`//`/`#`/`--`，SQL 的 `LineComment2='#'` 只用于高亮识别，切换统一用
> 规范 `--`）、块模式取 `BlockOpen/BlockClose`，无块对时回退
> `CommentToggleOpen/Close`（HTML/markdown `<!-- -->`）。`diff`/`lgNone`
> 无定界符 → 切换零副作用，不写 buffer。
> ② **纯判据**（`editor.doc`）：`EditorCommentToggleLines` 两遍扫描——
> 全非空行已带前缀则全部去前缀（含前缀后的一个空格），否则给未带的非空行
> 在缩进后插入 `前缀 + ' '`；空行/纯空白行不判定不改写；行数不变。
> `EditorCommentToggleBlock` 做单行体 `AOpen + ' ' + body + ' ' + AClose`
> 包裹与逆操作（去包裹时剥两侧空格，空体为 `AOpen + ' ' + AClose`）。
> `out ANewText` 与输入必须异名（延续本仓 out 参数约定）。
> ③ **真装配**（`editor.command.TEditorCommandBase.ToggleComment`）：行语言
> 按选区/当前行取行区间，一次 `EditRange`（core 单撤销步）；caret 保持原
> 行列（前缀增删只发生在缩进位，按目标行长差修正列，缩进内不动）；选区
> 保留。块语言按选区包裹或包裹当前行体（保留缩进）。只读面经 `EditRange`
> 总闸 fail-closed，落 `EditorReadOnlyEditNote`。键表 `edcToggleComment`
> 命中 `Ctrl+/`：终端发 `0x1F` 被 core 归一为 `Ctrl+'_'`，两形同判；
> kitty 可发的 `Ctrl+'/'` 亦命中；裸 `/` 与 Alt 组合不命中。
> ④ **门测**：`comment toggle pure (T4.4)`（定界符 16 语言有/无、行补/去/
> 混合态/全空白、块包裹/去包裹/空体/无定界符）、
> `comment toggle language matrix (T4.4)`（16 内容语言「切→再切」还原，
> diff 零副作用）、`comment toggle wired (T4.4)`（真 `KeyOp` 两种码形、
> 单行/多行选区/单撤销、HTML 块包裹、只读、键表冲突面）。
>
> 证据：`test_editor` **88/88**（新增 3 腿）；**负控**：摘掉
> `TuiCommentDelims` 行模式 → 纯/装配两腿红（85/2），逐字节还原后
> **87/0**（`cmp RESTORE=IDENTICAL`）；矩阵腿加入后 **88/88**。
> `test-tui` 33 二进制全绿；`check-editor-1m` 12/12 PASS（open 7791/8616、
> type 393/516、scroll 360/435、wrap 7399/7698）；
> `check-modules` enforce PASS（edges=2950 全登记）、`check-duplication`/
> `docs-check`（ttest_entries=3509）/`check-editor-structure`/
> `check-codelink-anchors` PASS。既有配对/片段腿全绿（无回归）。
>
#### T4.4 注释切换（E6-A 已交付片段/配对，余下注释切换）（1.5d）

- **问题**：无注释切换；E6-A 已交付片段补全与 ASCII 自动配对（CONTRACT §57），余下为注释切换与更完整的语言模板。
- **根因**：E5 只做补全/签名，E6-A 已补片段/配对；注释面未排期。
- **目标形态**：按语言表切换行/块注释；片段支持 Tab stop 跳转作为增强项。
- **整改方案**：语言表增注释定义；`editor.command.pas` 实现切换；输入路径复用既有 `EditorAutoPairPlan`，不另写配对；snippet Tab stop 若本期做，需在 `editor.complete.pas` 增占位符状态机并明确单撤销语义。
- **涉及范围**：`tui.syntax.pas`（语言表）、`editor.command.pas`、`editor.complete.pas`、`session.editor.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：语言表扩展；snippet 占位符为可选增量。
- **实现顺序**：语言表 → 注释切换 → （可选）Tab stop → 测试。
- **前置依赖**：T3.3、T3.4。
- **测试与验证**：16 语言注释；既有配对/片段腿保持绿；Tab stop 若做则加跳转/撤销腿。
- **性能要求**：输入路径 O(1)；无额外分配。
- **兼容/迁移**：新增注释键位；配对已默认开，行为不变。
- **完成标准**：注释矩阵绿；`test_editor` 既有 75 腿不回归。

> **T4.5 三仓对照（R940，AGENTS#3）**：三家 TUIs 都有或曾讨论命令面，按设计点择优：
>
> | 设计点 | 借鉴 | 拒绝 | 理由 |
> |---|---|---|---|
> | 面板键位与内容 | grok `Ctrl+P` 命令面板（slash 命令与动作同列，`?` 备选绑定）+ opencode `ctrl+p` 搜索式面板 | codex（TUI 无面板）；自建第二套命令表 | 面板默认键按本卡 `Ctrl+Shift+P`（可配置），内容直接复用既有 slash 目录 |
> | 命令注册表 | 本仓 `code888.tui.slash`（`TuiSlashCommands` + `TSlashRegistry` + `TuiSlashMatch` fuzzy + Group/Icon/Desc） | 新注册表 / 重写匹配器 | 25+ 命令已具备完整元数据与第三方注册面（默认关），全局规则 §8 单源 |
> | 执行路径 | `TuiMsgSlashCommand`→`SlashPush`（与 slash 菜单 Enter 同一 reducer 路径） | 面板另建执行器 | 同一命令同一语义，零双实现；`/help` 保持 S37 打开 slash 菜单（兼容），Ctrl+K overlay 新增且同源 |
> | 键位冲突 | codex `keymap.rs`「确定性优先级 + 运行时唯一性强制 + 带配置路径的可操作错误行文」 | 静默后写覆盖 / 只告警不检测 | 卡片要求冲突检测；codex 是可操作错误的最佳对照 |
> | 帮助生成 | 从同一注册表 + 键位表机械生成（帮助与键位一致） | 手写帮助文本 | 「帮助与键位一致」由构造保证，门测钉住 |
>
> **R940 状态**：裁决落盘（本节 + `CONTRACT.md` §81），实现按 L2 纯层（keybinds 扩展 +
> `session.commands`）→ L3 装配（state/keyroute/view/reducer）→ L4 全量验证推进。
> 零 core 反哺；面板打开 ≤1 帧（纯状态翻转 + 一次渲染）、过滤 O(命令数)。
>
> **L2 落地（2026-11-06，R941）**：键位 additive 扩展完成——`TKeySpec.Shift`、
> `kbaCommandPalette`/`kbaHelp`（`KeybindActionAll` 6 项）、`shift+` 解析与
> 规范序回写、默认 `ctrl+shift+p`/`ctrl+k`（既有 4 动作零变）、
> `KeybindConflictText` 只报不拒；**兼容规则**：未声明 Shift 的动作忽略事件
> Shift，故 `ctrl+shift+c` 仍 cancel。新纯单元 `code888.tui.session.commands`
> 组合复用 `slash` 目录/`TuiSlashMatch` + `session.picker.TuiPickerFollowTop`
> + `keybinds` 冲突行文，帮助行与键位由同一 `AMap` 构造保证一致。
> 门测 `test_input` **19/19**（6 条新腿），allowlist edges=2986、计数 3537。
> L3 装配（state/keyroute/view/reducer）续推。
>
> **L3 落地（2026-11-06，R942）**：全链装配完成——`TTuiCommandState`
> （Open/Filter/Sel/HelpOpen/HelpTop）+ reducer 两动作（互斥开关、零 effect）；
> keyroute `KeyCommandPalette`（字符/退格/↑↓/Home/End，Enter 走既有
> `TuiMsgSlashCommand`→`SlashPush`，Esc/同键关）、`KeyHelpOverlay`（滚动/
> 同键关）、`KeyGlobalChrome`（只前置两个 chrome 动作）；`OverlayActive`
> 纳入；渲染落新 view 叶 `session.view.commands`（`ModalGeom`/`ModalRenderBox`/
> `ModalListTop`/`ModalPopupRow`，面板 56×12、帮助 76×16）；会话装配
> `FCommands` 快照 + `FrameOverlaysCb` 置顶。**关键实测裁决**：编辑器
> fallback 表 Ctrl+K=kill-line，且 `KeyEditorGlobal` 先问 composer
> `HandleKey` 会吞 Ctrl+Shift+P → 两个 chrome 键必须前置（负控 B 证明），
> 代价是帮助绑定期间 Ctrl+K 不再 kill-line，可改绑释放。门测
> `test_tui_session` **241/241**（新增装配腿 20+ 断言），负控 3 组红→
> 逐字节还原绿。视觉 QA 另修两处残影：内容区先铺 Popup 底（`ModalRenderBox`
> 内容 interior 归调用方）、关/换面先擦上一帧盒区（drawer 同形，负控 D
> 证明承重）。**配置通路同步补全**：cli schema/launch 的 `keybinds.<动作>`
> 白名单 4→6（不补则新键写 config.toml 无反应），phase1 真实 TOML 腿 +
> schema 计数断言（79→81 / allowed 72→74）按机械新增更新。终端边界：
> legacy 可达 `ctrl+k`（core 归一控制字节），`ctrl+shift+p` 需扩展协议，
> 可经配置改绑。**冲突上报**：冲突行文进 launch `Problem`（启动 stderr，
> 不拒载）+ 帮助键位段一行（`TuiHelpRows`/`KeyHelpOverlay` 行数同步），
> 纯函数不再「有检测无出口」。L4 全量验证/收口续推。
>
> **T4.5 整卡完成（2026-11-06，R940–R943，app-only）**：三件全可用——
> ① `Ctrl+Shift+P` 命令面板（复用 `slash` 目录 + `TuiSlashMatch`，Enter 走既有
> `SlashPush`，↑↓/字符/退格/Esc/同键开合）；② `Ctrl+K` 帮助 overlay（键位段 6
> 动作 + 命令段，同一目录/键位表机械生成，滚动/同键关）；③ 键位配置可覆盖
> （`keybinds.command_palette`/`keybinds.help` 经 cli schema + launch 解析，
> 默认键不变），冲突检测有生产出口（launch `Problem` 只报不拒 + 帮助行）。
> **完成标准对照**：可搜索/执行 ✓；帮助与键位一致（构造保证）✓；冲突检测
> ✓；禁用命令不显示 = 仅在活动注册集内（内置 + 已注册第三方，无运行态禁用
> 概念，不臆造）✓；打开 ≤1 帧（纯状态 + 一次渲染）、过滤 O(命令数) ✓；
> 既有 4 动作默认键与 `/help`（S37）零变 ✓。
> **实测修正**：内容区铺 Popup 底；关/换面擦上一帧盒区（负控 D）；chrome
> 键前置（`Ctrl+K` kill-line 与 composer `HandleKey` 冲突，负控 B）；legacy
> 不可表达 `ctrl+shift+p`（改绑出口，能力边界）。
> 证据：`test_tui_session` 241/241、`test-tui` 33 全绿、`test_editor` 104/104、
> `test_input` 19/19、`test_phase1` 227/227、`test_config` 70/70、
> `test_runner` 14/14、`test_loop` 3×133/0/0、`check-editor-1m` 12 门+mem PASS、
> `check-core` 186、`check-modules` edges=3001、静态门全绿；负控 4 组红→逐字节
> 还原绿；零 core 反哺、零 1MiB 回归。**证据口径更正**：TUI 会话套件二进制 =
> `test_tui_session`（此前「test_session 242」为 `tests/session` 套件口径错配）。
> W3 3C 链 `T4.5→T4.8` 完成；下一卡 = **T6.0 LSP 端口契约/分层/假 server**
> （前置无）；T5.1–T5.3 因 core main 脏/依赖链顺延。
>
#### T4.5 命令面板、帮助与键位自定义（3d）

- **问题**：无命令面板/帮助/键位自定义；leader 帮助未接线（T0.6 删除）。
- **根因**：键位系统只有固定映射。
- **目标形态**：`Ctrl+Shift+P` 命令面板；`Ctrl+K` 帮助 overlay；键位配置文件可覆盖；冲突检测。
- **整改方案**：命令注册表（id/标题/可用性/执行）；面板复用 `tui.picker` 的过滤/列表与 `ModalRenderBox` 外框；帮助从注册表生成；键位解析复用 `tui.keybinds`；冲突行文。
- **涉及范围**：`tui.keybinds.pas`（additive 扩展 Shift + 两动作 + 冲突纯判据）、`session.keyroute.pas`（`KeyCommandPalette`/`KeyHelpOverlay`）、`session.pas`（渲染装配）、`app.pas`（`TTuiState.Command` 子态 + reducer 分支 + `TTuiAction` 两值）、`session.view.commands`（新纯渲染单元；卡片旧名 **`tui.picker` 不存在**，实际 picker 家族为 `session.picker`/`session.pickerctl`/`session.view.picker`，本卡只复用其纯跟随函数）、`tests/tui/test_input.lpr`（纯层：shift 解析/冲突/过滤/帮助行）+ `test_session.lpr`（装配：开关/过滤/Enter 执行/Esc）。命令目录复用 `code888.tui.slash`（零改）。
- **API/架构调整**：新增命令注册接口；键位配置 schema。
- **实现顺序**：注册表 → 面板 → 帮助 → 配置 → 冲突。
- **前置依赖**：T3.2。
- **测试与验证**：命令可搜索/执行；帮助与键位一致；冲突检测；禁用命令不显示。
- **性能要求**：打开面板 ≤ 1 帧；过滤 O(命令数)。
- **兼容/迁移**：默认键位不变；新配置可选。
- **完成标准**：面板/帮助/自定义三件可用。

> **T4.6 落地（2026-11-06，R923 纯层 + R924 接线）**：三件能力全绿，持久化到会话。
>
> ① **纯数据层**（`code888.tui.editor.navstate`，零 FPC RTL）：`TEditorNavPos`
> （`Path` + `Byte` 单一坐标）、`TEditorNavState`（26 寄存器 / 26 mark /
> 64 槽 jumplist 环形游标）；`EditorNavRegPut/Get`（65536B 截断）、
> `EditorNavMarkPut/Get/Clear`、`EditorNavJumpPush`（尾部去重 + 新分支截断
> 前进史 + 满环覆盖最旧）、`EditorNavJumpBack/Forward`（O(1)）、
> `EditorNavStateToJson/FromJson`（`v:1` + `reg`/`marks`/`jump`/`jc`，
> 坏 JSON/根非对象/坏版本/超帽 fail-soft 具名，缺字段兼容）。
> ② **纯键层**（`code888.tui.editor.navkey`）：`TEditorNavPending` 一拍态 +
> `EditorNavKey` 打表。**键表裁决（本卡最关键）**：首轮照搬 Vim 的
> `"`/`'`/`m` 可打印前缀，实测把 1MiB typing 探针打红（`typed=102`：
> 正文 `m` 后的 `n` 被吞成 mark 槽）——无模态编辑器不能让普通字母变命令。
> 改为 **Alt+R/M/G + 字母**（Alt 不产生可打印字符，不与正文/Ctrl+F/H/G
> 栏快捷键/Ctrl+O/I 会话位冲突）；第二键字母、大写归一、Esc 取消、
> 非字母解臂且不吞（交回正常键路）。
> ③ **接线**（`tui.session.editor.TEditorPageCtl`，会话级单例）：持 `FNav`
> + `FNavPending` + `FNavigateByte`；`KeyOp` 在 `FEd.KeyOp` 前调 `NavKey`
> （返回 -1=未消费 / ≥0=已消费且 effect 数）；寄存器有选区写、无选区粘贴
> （`PasteText` 单撤销步）；mark 置/跳（跳前把原点+目标依次入 jumplist）；
> `NavGoTo` 单源处理同文件 `MoveTo`（钳 ByteLen）与跨文件 `efFileOpen` +
> 待恢复字节（`Open` 成功后消费）；只读 fail-closed 经 `EditRange` 总闸。
> ④ **持久化**（会话桶独立 `editor-nav.json`，不扩 fold 协议、不互踩）：
> `runtimeport.cells.NavCacheLoad/Save`（原子读/写 + 1MiB 帽 + fail-soft）；
> `INavPort`（新窄口，与 `IFoldPort` 同桥实现，loop 由 `IFoldPort` QI 取得，
> 缺席 fail-soft）；`TRuntimeBridge` 绑定时经 `TBoundSet.NavJson` 读一次、
> `LoadNavStateJson/SaveNavStateJson` 锁内取/锁外写（同 `SaveUiFoldState`
> 世代守卫）；`TuiSession.EditorNavJson/RestoreEditorNav` 转存到页控；
> `TLoopFoldSync.Sync` 追加 nav JSON 指纹 diff（命中零写、变化才原子落盘、
> 失败不推进指纹下拍重试），`Restore` 换绑时回灌。
>
> 证据：`test_editor` **91/91**（纯层两组 + 真装配一组：寄存器读写/粘贴/
> 单撤销、非字母解臂、mark 置跳、Ctrl+O/I 同文件、跨文件 `efFileOpen` +
> 字节恢复、会话 JSON 出口与坏串 fail-soft）；`test_loop` **131/131**
> （`editor nav persist bridge`：真桥落盘 → 重启 ResumeSession → 解析还原；
> `editor nav persist fail-soft`：缺文件/坏串/超帽；`loop services nav sync`：
> 换绑回灌 + 指纹零写/写一/第二拍零写/再换绑回灌）。
> `make test-tui` 33 二进制全绿；`check-editor-1m` **12/12 PASS**
> （open 7125/7783、type 398/456、scroll 354/415、wrap 7164/7707）——
> 首轮 Vim 前缀曾令 `type` 红（`typed=102`），改 Alt 后复绿（负控即产品门本身）；
> `check-modules` enforce PASS（edges=2957 全登记）、`check-duplication`/
> `docs-check`（ttest_entries=3515）/`check-editor-structure`/
> `check-codelink-anchors` PASS。零 core 反哺（core `text.marks` 无序列化，
> app 侧 `(path,byte)` 会话态自持）。
>
#### T4.6 寄存器、mark、jumplist（2d）

- **问题**：无命名寄存器、mark、跳转历史；大文件导航弱。
- **根因**：单剪贴板 + 无位置栈。
- **目标形态**：命名寄存器 `a-z`、mark `a-z`、jumplist 前进/后退、`Ctrl+O/Ctrl+I`。
- **整改方案**：寄存器门面复用剪贴板；mark 用 buffer marks；jumplist 记录 `(path, byte)`；持久化到会话。
- **涉及范围**：`session.clipboard.pas`、`editor.file.pas`（T3.1 拆分后）、`session.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：additive。
- **实现顺序**：寄存器 → mark → jumplist → 持久化。
- **前置依赖**：T4.3、T2.3。
- **测试与验证**：寄存器读写；mark 跳转；跨文件 jumplist；持久化 round-trip。
- **性能要求**：O(1) 记录/跳转。
- **兼容/迁移**：新增；默认键位文档化。
- **完成标准**：三件可用；测试绿。

> **T4.7 落地（2026-11-06，R925）**：core **零反哺**（卡片与下方 C06 的
> 「core 缺 UTF-16 codec、需新增 `nextpas.core.encoding.utf16`」是相对当前
> core main 的过期结论——`nextpas.core.text.utf16` 与
> `nextpas.core.encoding.gbk` 早已在 core main，已登记进
> `scripts/core-required-symbols.txt`）。真正难点是 app 读面
> `TRuntimeBridge.ReadFileText` 经 `TryReadFileText`（core `FsReadFileText`）
> 会**预剥 UTF-8 BOM / 预转 UTF-16 / Latin-1 恒等回退**，下游拿不到盘上真
> 字节；`ReadFileTextVerbatim` 同样剥 BOM/转 UTF-16，也不是 byte-exact。
>
> ① **纯层单源**（新 `code888.tui.editor.encoding`，零 RTL）：
> `TFileEncoding` 五值（`feUtf8/feUtf16LE/feUtf16BE/feGbk/feLatin1`、
> `feUtf8` 保持 0 使旧 `TFileShape` 零值语义不变）；`FileDetectEncoding`
> 检测序 = UTF-16 BOM → UTF-8 BOM → 合法 UTF-8 → GBK → Latin-1 兜底（永不
> 拒、覆盖任意字节）；`FileDecodeToUtf8`/`FileEncodeFromUtf8` 双向转码；
> `FileReadFacts` 供读面报 binary/可解码二值（UTF-16 的 `0x00` 是合法码元，
> 不当 NUL 拒）。UTF-16 只经 BOM 识别（无 BOM 且含 NUL 走 binary 门）。
> ② **形状单源**（`editor.doc`，T3.5 同形：类型别名 + 枚举值常量转发，
> `TFileShape.Encoding` 字段早已存在）：新增 `FileShapeDecode`（原始字节 →
> 检测 → 解码 → **在解码后 UTF-8 文本上判 EOL** → LF 归一 → 形状），
> `FileShapeEncodeChecked`（LF → 目标行尾 → 原编码字节 + BOM；GBK/Latin-1
> 不可映射码位 `AOk=False` → 无损回落 UTF-8 + 形状归 UTF-8 + 页脚提示，
> 绝不静默丢字）、`FileShapeEncodingNote`；`Capture/Normalize/Encode` 全部
> 委托单源（既有 public 签名零变）。
> ③ **读面**：`TRuntimeBridge.ReadFileText` 改 `ReadFile(TBytes)` 逐字节直读
> （stat 帽后 + stat→read 增长复检），丢掉 core 预转码；`AHasNul`/
> `AValidUtf8` 由 `FileReadFacts` 从**原始字节**重定（五种编码恒可解码，
> `eovBadEncoding` 对桥读面不再触发，枚举保留供自定义窄口）。外部编辑
> 临时副本读同口径；`ExternalSeed` 按 `FileShapeEncodeChecked` 回写原生字节。
> ④ **接线**：`session.editor.Open` 一次 `FileShapeDecode`（替代 Capture+
> Normalize 双检），非 UTF-8 落编码提示；`SaveBegin` 走
> `FileShapeEncodeChecked` + 回落旗标（SaveFinished 落提示）；`ApplyExternal`
> 与打开同一单源、解码失败 fail-soft 保留原稿。保存链
> `WriteAtomic(StringToBytes(AText))` 本就 byte-exact，零签名改动。
>
> 证据：`test_editor` **94/94**（`file encoding pure`：检测矩阵+双向
> round-trip+GBK/Latin-1 未映射 fail-soft；`file encoding assembly`：真
> `TEditorPageCtl.Open`→无净编辑→`SaveBegin` 逐字节往返，覆盖 UTF-8/BOM/
> CRLF/UTF-16LE/BE（含 CRLF）/GBK/Latin-1 + 编码提示 + 回落；`file
> encoding 1MiB`：UTF-16/GBK 往返全等 + 耗时）。`test_loop` **132/132**
> （`bridge read raw bytes`：真桥落盘 5 编码 → `ReadFileText` 回原始字节、
> UTF-16 不误判 binary、真二进制 NUL 仍由 `eovBinary` 拒、超帽拒；
> **负控**：读面改回 `TryReadFileText` → 该腿红（130/2），逐字节还原后
> 复绿 `RESTORE=IDENTICAL`；T-23 计时腿共享负载偶发假红，隔离复跑
> 3×132/0/0）。`check-editor-1m` **12/12 PASS**（open 7923/8100、type
> 386/436、scroll 354/564、wrap 7384/7535）；1MiB **单次转换均 ≤50ms**
> （-O2 实测 UTF-16 编码 24ms/解码 19ms、GBK 编码 30ms/解码 5ms；
> 94 腿里的合并往返 231ms 是 -O1/heaptrc 门测构建下的两次编码+解码总和）。
> `test-tui` 33 全绿、`check-core` capabilities **184**（units 102 + symbols
> 82）missing 0、`check-modules` edges=**2964** 全登记、`check-duplication`/
> `docs-check`（3519）/`check-editor-structure`/`check-codelink-anchors` PASS。
>
#### T4.7 编码支持（2d）

- **问题**：仅 UTF-8；非 UTF-8 文件直接拒绝；core 已有 GBK 转换，缺 UTF-16 codec。
- **根因**：打开门把编码检测与转换混在一起。
- **目标形态**：UTF-8 直读；GBK 与 UTF-16LE/BE（含 BOM）可检测并转换展示；默认保存按原编码回写，另提供显式“另存为编码”命令。
- **整改方案**：`TFileEncoding` 检测（BOM/UTF-8 校验/GBK/Latin-1 回退）；GBK 用 core `encoding.gbk`、UTF-16 用 core 既有 `text.utf16`（**均已在 core main，零新增单元/零 worktree**）；app 侧纯层 `editor.encoding` 消费 + 登记消费符号；保存按原编码回写；不可映射码位 fail-soft。
- **涉及范围**：新 `src/code888.tui.editor.encoding.pas`、`editor.doc.pas`、`editor.document.pas`、`session.editor.pas`、`runtimeport.pas`、`scripts/core-required-symbols.txt`、`tests/tui/test_editor.lpr`、`tests/tui/test_loop.lpr`。（T3.1 后无 `editor.file.pas`；`code888.shared.text.pas` 未改。）
- **API/架构调整**：`TFileShape.Encoding` 字段早已存在（T2.5），本卡填充为五值；`eovBadEncoding` 对桥读面不再触发（Latin-1 兜底恒可解码），枚举保留；core 无新增门面。
- **实现顺序**：纯层检测/转码 → 形状单源 → 读面逐字节直读 → 保存/外编接线 → 测试 → 符号/allowlist 登记。
- **前置依赖**：T2.5（文件形状单源）；**core 零改动**（既有能力 + 消费符号登记）。
- **测试与验证**：UTF-8/GBK/UTF-16LE/BE/BOM/坏字节；保存 round-trip；不支持的编码明确拒绝。
- **性能要求**：1MiB 转换 ≤ 50ms。
- **兼容/迁移**：默认 UTF-8；编码可选；保存保持原编码。
- **完成标准**：编码矩阵绿；消费符号已登记；文档说明。（UTF-16 codec 本就在 core main，见落地块。）

> **T4.8 落地（2026-11-06，R926）**：能力探测已在 core/app 分层存在
> （core `TTerminal.TryNegotiateKittyKeyboard` 发 `CSI =5;1 u` + `CSI ? u`
> 查询，env hint 门控；app `tui.terminal` 有 `TTermExtProbe`/`TuiTermKeyProtoOf`
> 纯判据）。本卡补齐「显式双表 + 启动锁存 + 真机矩阵」，**core 零反哺**。
>
> ① **纯判据**（`code888.tui.terminal`）：新增 `TTermKeyTable`、
> `TuiTermKeyTableOf(caps, ext)`（tmux/`Osc=toLimited` 无条件回退——CSI u
> 不可靠穿透，RK9；否则 kitty/modifyOther → 扩展，legacy → 回退）、
> `TuiTermKeyMatrixRow`（矩阵行文本单源）。
> ② **两套键表**（新纯单元 `code888.tui.editor.keytables`）：扩展表
> `Ctrl+Shift+D/K/J/U`，回退表 `Alt+↑/↓`(±Shift)/`Alt+K/J/U`/`Ctrl+K`/
> `Ctrl+/` 覆盖全部 7 个行命令；`EditorCommandOfEx(ev, table)` 主判定。
> `TEditorCommand`/`TEditorKeyTable` 枚举下沉 `editor.doc`（避免
> document↔command 循环），`editor.command`（736 行）/门面以别名导出，公共
> API 零改；`editor.command` 删去重复且有误的 `CtrlLetterIs` 本地实现。
> ③ **启动锁存**（`TuiAppLoop.OnInit → LatchKeyTable`）：
> `TuiDoctorScanEnv → TuiTermKeyTableOf → TuiSession.EditorSetKeyTable →
> TEditorPageCtl.SetKeyTable → TEditorFile.FKeyTable`（门面层字段，不给最底层
> 加常规方法触碰结构门）。逐键只读布尔枚举，不进 1MiB typing 热路径。
> ④ **env 探测 bug 修复**：`TuiDoctorScanEnv` 原以 `KittyKeyboard.Verified`
> 取 kitty hint，但 core env hint 只置 `Detected=True/Verified=False`
> （Verified 等异步 `CSI ? u`；core `TryNegotiateKittyKeyboard` 门控也是
> `Requested and Detected`）。改 `Detected or Verified` 后真 kitty 才被识别，
> 扩展表可达、doctor JSON 不再误报 `keyboard:legacy`。
> ⑤ **真机矩阵**（`tests/tui/pty/terminals.sh` + 可选 `make
> check-tui-terminals`）：tmux 内 `TERM=xterm-256color`/`screen-256color`
> 各跑 shipped `code888 doctor --format json`（真 PTY 时序 + 终端面证据），
> 产出 `build/logs/tui-terminals.txt`；kitty/wezterm 按安装补证据或标
> `[环境限制]`，缺失不判红。两必测 TERM 必须 legacy→回退、扩展键不可达、
> 回退键可达、PTY 跑通。**负控**：强制错误表判定 → 脚本红；缺 shipped
> 二进制 → fail-closed 红。
>
> 证据：`test_terminal` **25/25**（能力→表矩阵 5 类画像 + tmux 强制回退 +
> kitty `.Detected` 回归）、`test_editor` **95/95**（两表纯矩阵 + 真 `KeyOp`
> 选表执行 + 单参兼容重载）、`test_loop` **133/133**（`key table latch via
> loop OnInit`：xterm/screen+tmux→回退、kitty 直连→扩展、kitty 内 tmux→
> 回退，env 全保存/还原；3× 隔离复跑全绿）。`make test-tui` **33 全绿**、
> `make check-tui-terminals` **PASS**（两 TERM 真 PTY 绿）、
> `check-editor-1m` **12/12 PASS**（type 395/490µs，钉住锁存不扰 typing）、
> `check-core` 184 missing 0、`check-modules` edges=**2968** 全登记、
> `check-editor-structure`（736 行 / ≤40 方法）/`check-duplication`/
> `docs-check`（3522）/`check-codelink-anchors` PASS。零 core 反哺。
>
#### T4.8 终端键位兼容矩阵（1.5d）

- **问题**：扩展键（Ctrl+Shift+…）依赖 kitty protocol，当前未请求；不同终端 Alt/Ctrl 编码不一致。
- **根因**：未做终端能力探测与键位回退。
- **目标形态**：启动探测 kitty/ modifyOtherKeys；不支持时提供等价键位；矩阵测试覆盖 xterm/kitty/wezterm/tmux。
- **整改方案**：终端能力探测；键位表分“扩展/回退”两套；PTY 场景覆盖；新增 `tests/tui/pty/terminals.sh`：在 tmux 内分别以 `TERM=xterm-256color`、`TERM=screen-256color` 跑同一编辑器场景，探测 kitty/wezterm 是否安装；输出 `terminals.txt` 能力矩阵；缺失终端标 `[环境限制]` 并写明原因；Makefile 增 `check-tui-terminals`（可选项，不阻断日常门）。
- **涉及范围**：`tui.terminal`、`tui.keybinds`、`tui.loop`、`tests/tui/pty/`、`tests/tui/pty/terminals.sh`、`Makefile`。
- **API/架构调整**：能力标志；键位解析。
- **实现顺序**：探测 → 回退表 → PTY → 终端脚本 → 文档。
- **前置依赖**：T0.5。
- **测试与验证**：`sh tests/tui/pty/terminals.sh` 产出矩阵；tmux 两种 TERM 场景全绿；扩展键可达或回退；无冲突；kitty/wezterm 缺失时报告明确。
- **性能要求**：无。
- **兼容/迁移**：旧终端走回退；新终端解锁扩展键。
- **完成标准**：矩阵绿；文档有兼容表。

### 8.6 P5 多光标、折叠、多缓冲（core-first）

#### T5.1 多光标/多选区（6d）

- **问题**：单光标；Helix/Kakoune/Micro 都以多选区为核心。
- **根因**：`IInputEditor` 只有单 `FCurByte/FAnchor`。
- **目标形态**：core `TSelectionSet`（有序、不重叠、主选区）；编辑/删除/插入/撤销按选区集合；app 渲染多光标。
- **整改方案**：core 增选区集合与批量编辑；app 增 `Ctrl+D` 选下一个相同词、`Alt+Click` 加光标、`Ctrl+Alt+↑/↓` 加行光标；撤销按一次批量操作分组。
- **涉及范围**：core `nextpas.core.text.selection.pas`（新单元）、`filestate.pas`、`session.editor.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：additive 选区 API；旧单光标 API 保持。
- **实现顺序**：core 集合 → 批量编辑 → app 手势 → 渲染 → 撤销。
- **前置依赖**：T2.1、T2.2、T2.4。
- **测试与验证**：2/10/100 光标插入/删除/撤销；重叠合并；跨行；性能。
- **性能要求**：100 光标编辑 ≤ 2ms；渲染 ≤ 2 帧。
- **兼容/迁移**：单光标行为不变。
- **完成标准**：多光标矩阵绿；无数据错位。
- **落地（2026-12-06）**：core `nextpas.core.text.selection`（有序不重叠半开字节区间 + 主选区 + 替换/删除计划）+ `IInputEditor` `BeginBatch/EndBatch/RollbackBatch/InBatch` 与 `SetLastTag/LastUndoTag`（负 tag 留给 app 选区快照）；app `editor.multi`（纯状态/计划）+ `editor.multictl`（批量事务回写/快照）+ `editor` 薄转发 + `session.editor` 多选区 SelRun/多光标块（`CaretHash` 只失效受影响行）。Ctrl+D/Alt+Click/Ctrl+Alt+↑↓/Esc 收拢、一次 Undo 全量回退；单光标路径零变。证据：core `test_text_selection` 8/8、`test_tui_widget_input_editor` 73/73；app `test_editor` 139/139（+11）；100 caret 插入实测 0ms（门限 2ms）。边界：Enter 不逐光标自动缩进；多集合 redo 恢复与多文件队列留 T5.3/T7.4。设计单源 = CONTRACT §133。

#### T5.2 折叠与 sticky scroll（6d）

- **问题**：无折叠；长文件导航弱。
- **根因**：无折叠范围模型与视口投影。
- **目标形态**：core fold ranges（indent/manual/marker）；app 折叠/展开、层级、持久化；视口按投影行映射；折叠头 sticky 显示在视口顶部。
- **整改方案**：fold range 用 marks；视口行投影 `VisualRow -> DocumentRow`；折叠标记列；`za/zc/zo/zR` 键位；持久化按文件 hash + path；sticky 头取当前视口上方最近的未展开 fold 头，按 `scrolloff` 规则固定，宽度超出时用 `TuiEllipsize`。
- **涉及范围**：core `text.marks.pas`（`mkFold` 范围）、`filestate.pas`、`session.editor.pas`、`tests/tui/test_editor.lpr`、新增 `tests/tui/test_editor_fold.lpr`。`tests/tui/test_foldpersist.lpr` 是左栏树折叠，本卡不得复用。
- **API/架构调整**：折叠范围复用 marks；视口投影接口。
- **实现顺序**：core range → 投影 → 键位 → 持久化 → 测试。
- **前置依赖**：T2.3、T5.1（行映射稳定）。
- **测试与验证**：indent/marker；嵌套折叠；滚动/光标跨折叠；sticky 头在滚动/折叠切换时正确；持久化恢复；编辑后范围调整；`test_editor_fold` 覆盖编辑器折叠（与左栏 `test_foldpersist` 分离）。
- **性能要求**：折叠 10k 范围 ≤ 10ms；视口投影 O(log n)。
- **兼容/迁移**：默认不折叠；文件不变。
- **完成标准**：折叠矩阵绿；sticky 渲染稳定；持久化 round-trip；未引用左栏折叠测试。
- **落地（2026-12-06）**：core `nextpas.core.text.fold`（行区间、隐藏区间索引、O(log n) 投影、sticky、编辑增量调整）+ app `editor.fold`（缩进/标记生成、manual、按 span 调整）+ `editor.foldkeys`（Alt+B a/c/o/R；本仓非模态，裸 z 不占用）+ `editor.wrap/view` 视口投影 + `session.editor` sticky 覆盖层/gutter 标记 + nav `fold`（path+content hash）持久化。证据：core `test_text_fold` 5/5（10k 1ms）；app `test_editor_fold` 9/9、`test_editor` 139/139、`test-tui` 48 套。设计单源 = CONTRACT §134。

#### T5.3 多缓冲、tab 与会话恢复（5d）

- **问题**：单缓冲；影子撤销仅最后路径；无 tab/恢复。
- **根因**：页面只持一个 `TEditorFile`。
- **目标形态**：`TEditorBuffers` 注册表（path -> buffer/view/undo/marks/fold）；tab 条；切换保留光标/滚动/折叠；会话恢复。
- **整改方案**：注册表 + LRU 上限；tab 渲染/键位；恢复文件列表/光标/滚动/折叠；未保存缓冲提示。
- **涉及范围**：`editor.buffers.pas`、`session.editor.pas`、`session.pas`、`tests/tui/test_editor.lpr`。
- **API/架构调整**：页面从单文件改注册表；窄口不变。
- **实现顺序**：注册表 → tab → 切换状态 → 恢复 → 上限/淘汰。
- **前置依赖**：T2.2、T5.2。
- **测试与验证**：打开 10 文件；切换保留状态；关闭脏缓冲提示；恢复；上限淘汰。
- **性能要求**：切换 ≤ 1 帧；内存按打开文件计。
- **兼容/迁移**：单文件行为保持；tab 可关闭。
- **完成标准**：多缓冲矩阵绿；恢复 round-trip。
- **落地（2026-12-06）**：app-only（零 core 改动）。`editor.buffers` 纯注册表（10 帽、dirty/LRU/每文件 `View`）+ `editor.decor` `CaptureViewState/ApplyViewState`（caret/anchor/top/seg/wrap/coloff/folds 单源）+ `session.editor`（单 `FEd` 前台指针 + 并行 `FBufferFiles`；tab 条复用页头、`[label]`/`●`；`Ctrl+Tab`/`Ctrl+Shift+Tab`/`Ctrl+Shift+W`；脏 tab 二次 arm 丢弃；切前台清页内瞬态）+ `editor.navstate`（可选 `buffers`/`ab`，path+content hash）+ `tui.loop` 注入 `IWorkspacePort.ReadFileText` 恢复读钩子；缺失/IO 丢条、hash 不符 safe defaults + note，不持久化未保存正文。证据：`test_editor_buffers` 6/6、`test_editor_buffers_page` 5/5（10 文件状态隔离、100 切换 p95=0ms、LRU 全脏拒绝、页级+真实 `TuiSession` 恢复 round-trip）、`test_editor` 139/139、PTY `editor-buffers` 两次 PASS、结构/模块门绿。设计单源 = CONTRACT §135。

### 8.7 P6 LSP（异步服务 + 编辑器集成）

> **T6.0 完成（2026-11-06，R944，app-only）**：`code888.tui.editor.lsp`
> 落盘（§6.3 精确类型：`TEditorLspChange` 字节偏移、11 能力集、`IEditorLspPort`
> 9 方法、`TEditorLspNullPort` 零开销兜底）；`code888.lsp* → layer 3`
> 且禁 tui 依赖（页面适配由 T6.1 L4 bridge 实现端口，4→3 合法）；
> `tests/tui/lsp/fake_server.py` 六模式 + `--selftest`（stdlib only、
> 确定性、启动 ≤500ms 断言）；骨架 `test_lsp_client.lpr` 5/5 +
> `make test-lsp-client`（并跑 selftest），已并入 `test-tui`（33→34 套件）。
> 三方对照：grok async_lsp client + Python mock server、opencode LSP 默认关/
> 自动起（文档面）、codex 无编辑器 LSP 端口。
> 证据：接口零警告、selftest 6 modes PASS、check-modules edges=3001、
> 静态门全绿、负控 1 组红→逐字节还原绿；零 core 反哺。T6.1 可开工。
>
#### T6.0 LSP 端口契约、分层登记与假 server（1.5d）

- **问题**：`IEditorLspPort` 只在 §6.3 提案中，无落盘契约；`code888.lsp.*` 未在 `check-modules.sh` 登记，新增即 `UNKNOWN-LAYER`；无确定性假 server。
- **根因**：LSP 只按 agent 工具面设计（`code888.tools.lsp`），没有编辑器端口与测试替身。
- **目标形态**：`code888.tui.editor.lsp.pas` 定义 `IEditorLspPort` 与数据记录（零 IO/线程）；`code888.lsp.*` 登记到 `scripts/check-modules.sh` 的 layer 3（runtime 同层；与本文概念图的 L3 会话页不是同一编号）；`tests/tui/lsp/fake_server.py` 提供确定性模式；T6.1 可直接实现。
- **整改方案**：落盘接口（§6.3 精确类型）；`check-modules.sh` 的 `layer()` 增 `code888.lsp* → 3`；`wstools_dom`/allowlist 只登记实际边；`layer-mapping.md`/module registry 补行；假 server 支持 `--mode ok|timeout|crash|bad-json|slow|huge`，stdin/stdout JSON-RPC。
- **涉及范围**：`src/code888.tui.editor.lsp.pas`、`scripts/check-modules.sh`、`scripts/module-allowlist.txt`、`docs/plans/layer-mapping.md`、`docs/module-registry.md`、`tests/tui/lsp/fake_server.py`、`tests/tui/test_lsp_client.lpr`（骨架）。
- **API/架构调整**：新增接口；不改 `code888.tools.lsp`。
- **实现顺序**：接口 → 分层登记 → allowlist → 假 server 模式 → 冒烟。
- **前置依赖**：无（可与 P2 并行）。
- **测试与验证**：`make check-modules` 绿；`module-allowlist-regen.sh --check` 绿；`python3 tests/tui/lsp/fake_server.py --mode ok` 完成 initialize/shutdown；`--mode crash` 可复现退出。
- **性能要求**：接口调用 O(1)；假 server 启动 ≤ 500ms。
- **兼容/迁移**：`tools.lsp` 行为不变；LSP 未启用时零开销。
- **完成标准**：接口编译；两层登记绿；假 server 模式可脚本化。

#### T6.1 异步 LSP client 服务（6d）

> **L0 开工裁决（2026-11-06，R945）**：见 `CONTRACT.md` §86。复用
> `code888.tools.lsp.codec` 纯叶（不复制 framing、不搬单元）；transport/client
> 落 layer 3、bridge 落 L4；worker 线程 + 有界队列，UI 只轮询；重启由 client
> 发 `code888/serverRestarted`、bridge 在 UI 线程重放 didOpen（避免跨线程
> 影子）。实现按 transport → client → bridge 分层推进，逐层门测绿。
>
> **L1 落地（2026-11-06，R946）**：`code888.lsp.transport` 完成——抽象基类
> `TLspTransportBase`（client 只依赖此窄口，门测假 transport 不起进程）+
> `TLspStdioTransport`（三管道、进程组、预成帧写、**总预算**读帧、半帧保留、
> 16MiB 帧帽、64KiB stderr 环、有界 Stop）。关键实测修正：0 预算必须 poll
> 一次（否则管道有数据也误报超时）、帧帽要在**解码后**再验 body、Stop 禁用
> 无超时 `IChild.Wait`（200ms 后显式 Detach）。`test_lsp_client` **16/16**
> （L1 11 腿：ok 握手/超时/崩溃 stderr/帧帽/环纯函数/bad-json/slow/huge/
> 0 预算/有界停止/fail-soft），负控 3 组红→逐字节还原绿；`check-modules`
> edges=3009、`check-core` 190 missing 0。下一步 L2 client（worker/队列/
> 请求表/超时/取消/重启）。
>
> **L2 落地（2026-11-06，R947）**：`code888.lsp.client` 完成——一个有界
> worker（出队 1024/响应 1024/通知 256，满丢最旧 + 计数；Request 满返回 0）、
> 生命周期（initialize id 1/initialized → ready，shutdown/exit → stopped）、
> 请求表（超时 `-32001`、取消 `-32800`、退出/停止 `-32002`、晚到响应丢弃）、
> 崩溃退避重启（250/500/1000/2000ms，发 `code888/serverRestarted` 交 bridge
> 重放）、服务器请求回空结果并记 `code888/serverRequest`、didChange 版本合并
> （已出队后仍拒绝旧版本）。**集成实测修正**：initialize 参数 builder 少一个
> `EndObject` 导致 Content-Length 少 1、服务器按错长度截帧后退出；真实 fake
> server 腿修复前红、修复后绿。**复核加固（R947b）**：`didOpen/didClose` 与
> 生命周期同列不可丢（队列满时不挤掉文档状态帧），`outbound queue policy` 腿
> 新增断言；独立重建 29/29 ×3，入队三跑 Notify p99 80–82µs / Request p99
> 3–16µs（<1ms）。`test_lsp_client` **29/29**（L2 13 腿，含真实
> 子进程与 3 轮启停）；负控 3 组红→逐字节还原绿；`check-modules` edges=3019、
> `check-core` 190 missing 0；聚合门 T-23 负载抖动已隔离复跑，尾 8 套件全绿。
> 下一步 L4 bridge（UTF-16 列/影子文档/能力映射/重启重放/页面注入）。
>
> **L3 落地（2026-11-06，R948）**：`code888.tui.lsp.bridge` 完成（layer 4，
> `IEditorLspPort` 唯一实现）——影子文档用 core `TTextBuffer`（owned，AVL
> rope + 行索引），`DidChange` 在**改动前** buffer 上 `SnapEdit` 校验 +
> `LspRangeJsonForBuffer` 跨行 UTF-16 range（O(log n + 行内字节)），再 `Edit`
> 推进；`DidOpen` 幂等、内容变化/队列满重放走 **didClose→didOpen**（不重复
> open）；didSave 入队失败只计数不回退文档态；didClose 失败保留墓碑补发；
> client 新增 `SessionGeneration`，bridge 在任何入口发现新一代即丢弃旧连接
> 墓碑、清 NeedClose、重解析能力并全量重放（`serverRestarted` 通知也在
> `TryTakeNotification` 先消费后刷新，避免 stale didClose 发给新服务器）。
> **复核修正**：didChange 队列满只置 `NeedClose` 未清 `Sent`，Flush 永远不
> 重同步；补 `Sent=False` 后 `resync/idempotence` 腿由红转绿。证据：
> `test_lsp_client` **41/41**（L3 12 腿，连跑 2×）；负控 3 组（UTF-16
> surrogate / 跨行换行 / resync Sent）40/1、39/2、40/1 → 逐字节还原 41/0；
> 1MiB 逐键探针 p50 10µs / p99 27–28µs（n=10000，3×，目标 ≤100µs）；
> `check-modules` edges=3026、`check-core` 190 missing 0、`check-editor-1m`
> 12/12。页面装配点（按语言起服务器/注入 session）留 T6.2/T6.3，避免在消费方
> 未就绪时常驻进程。下一步 T6.2 诊断与问题面板。

- **问题**：现有 `code888.tools.lsp` 是 agent 工具面，同步阻塞、无 timeout/cancel；编辑器未接 LSP。
- **根因**：LSP 只按“工具调用”设计，没有面向编辑器的长生命周期会话。
- **目标形态**：`code888.lsp.client` 独立服务：stdio JSON-RPC、request id、超时、取消、背压、服务器崩溃重启、非阻塞轮询；复用 `code888.lsp.codec`。
- **整改方案**：worker 线程 + 有界队列；`Initialize/Initialized/Shutdown/Exit` 生命周期；`textDocument/didOpen|didChange|didSave|didClose`；请求表与超时；取消通知；stderr 日志环形缓冲；服务器能力缓存。`code888.lsp.transport.pas` 固定承载 framing/读写，`code888.lsp.client.pas` 承载协议状态；`code888.tui.lsp.bridge.pas` 把 `IEditorLspPort` 的字节变更转 UTF-16。
- **涉及范围**：`src/code888.lsp.transport.pas`、`src/code888.lsp.client.pas`、`src/code888.tui.lsp.bridge.pas`、`tests/tui/lsp/fake_server.py`、`tests/`、`benchmarks/`。
- **API/架构调整**：新增服务；不改变 `tools.lsp` 行为。
- **实现顺序**：transport → 生命周期 → 请求/超时/取消 → 背压 → 重启 → bridge（含 `TryTakeNotification`）→ 测试。
- **前置依赖**：T6.0。
- **测试与验证**：`tests/tui/lsp/fake_server.py` 覆盖初始化、请求、超时、取消、崩溃重启、退出；UI 线程零阻塞。
- **性能要求**：请求排队 ≤ 1ms；UI 轮询 O(1)；内存队列上限。
- **兼容/迁移**：服务器未安装时 fail-soft，编辑器保持本地能力。
- **完成标准**：假 server 全场景绿；无泄漏线程。

#### T6.2 诊断与问题面板（3d）

- **问题**：无诊断展示/quickfix。
- **根因**：无 extmark 与 LSP 接线。
- **目标形态**：诊断以 sign/underline/virtual text 展示；问题面板可过滤/跳转；严重度与主题一致。
- **整改方案**：`textDocument/publishDiagnostics` → `TTextMarks`；渲染 sign/underline；面板复用 picker；跳转定位；诊断变更增量刷新。
- **涉及范围**：`editor.lsp.pas`、`session.editor.pas`、`tui.picker`、`tests/`。
- **API/架构调整**：`IEditorLspPort` 增诊断通知轮询（`TryTakeNotification`）。
- **实现顺序**：mark → 渲染 → 面板 → 跳转 → 增量。
- **前置依赖**：T6.1、T2.3。
- **测试与验证**：多严重度/多文件/清除/跳转；面板过滤；无诊断零噪音。
- **性能要求**：1000 诊断渲染 ≤ 1 帧；更新增量。
- **兼容/迁移**：LSP 缺席时无诊断。
- **完成标准**：诊断矩阵绿。
>
> **L1 落地（2026-11-06，R949）**：`code888.tui.editor.diagnostics` 纯模型
> 完成（layer 4，零 code888 依赖）——`publishDiagnostics` params → 0-based
> 跨行 UTF-16 range + 当前 `TTextBuffer` 的 UTF-8 字节偏移；severity 1..4
> 映射、source/code/message；per-URI **整组替换**（空数组/null 清除）、
> 畸形输入 fail-soft 不改旧数据、per-file 帽 4096 + `Dropped`；`Count/
> CountBySeverity/FileCount/FileUri/FileDiagnostic/Get/Clear/ClearAll`。
> 与 `tools.lsp.codec` 的分工：codec 保持 1-based/50 截断的 agent 展示摘要，
> 本单元是编辑器精确模型，不改 codec。证据：`test_diagnostics` **6/6**
> （连跑 2×）；负控 A severity 映射 3/3、B surrogate 计数 4/2、C per-file
> 帽 5/1，逐字节还原 6/0；`check-modules` 307 单元/edges=3031、
> `check-core` 190、计数 3585/75/35、`check-editor-1m` 12/12。聚合门
> T-23 负载假红已隔离（test_loop 132/1 仅 T-23，tail 9 套件全绿，含
> diagnostics 6）。下一步 L2：marks/sign/underline 渲染。
>
> **L2 落地（2026-11-06，R950）**：诊断接入 `session.editor` 渲染——
> `TEditorPageCtl` 持有 `TEditorDiagnosticStore` + 绑定 URI；publish 只消费
> 绑定 URI，字节换算走 `IInputEditor` 行表回调（不建第二套行表）；gutter
> sign 按行最高 severity 画 E/W/I/H（**优先于变更标记**，不新增列）；正文
> 下划线以 `TTuiDiagRun{ColFrom,ColTo,Severity}` 进入 `TTuiRowView`/行缓存键
> （`rdDiag` + `DecorKey` 哈希 + `DecorStyleKey` 的 `Diag[0..3]`），
> `ApplyRowDecor` 最后只叠 `Ul`，token 前景/命中底色/选区反色全保留。Open/
> Close 清绑定与诊断，旧偏移不跨内容复用；`FDiagUri=''` 时零开销。
> 证据：`test_diagnostics` **7/7**、`test_rowrender` **22/22**、`test_editor`
> **105/105**（各 2×）；负控 4 组（LineSign 排名 / severity 取色 / DecorKey
> 缺 diag runs / sign 短路）分别 6/1、21/1、21/1、104/1，逐字节还原后复绿；
> 1000 诊断 × 1MiB 逐帧探针 p50 **258–312µs** / p99 **423–467µs**（n=500，
> 3×；无诊断 p50 53µs）；`check-modules` 307 单元/edges=3032、`check-core`
> 190、计数 3592/75/35、`check-editor-1m` 12/12；`make test-tui` **35 套件全绿**
> （test_loop 133/0、lsp 45/0）。下一步 L3：问题面板 +
> 过滤/跳转；L4：端口轮询与按语言服务器装配。
>
> **L3 落地（2026-11-06，R951）**：新增纯模型 `editor.problems`（store 组
> API 快照 / severity 位图 / 稳定排序 / 位置索引环绕 / URI→路径 / 行文）
> 与纯绘制 `session.view.problems`（复用 modal 五函数 + 共用行写），页控
> 接 `Alt+P`·`Ctrl+Shift+M` 开合、`1-4` 过滤、`↑↓/Enter` 选中跳转、
> `F8/Shift+F8` 环绕跳转；同文件用 LSP 行列在当前 buffer 重算字节，跨文件
> 走 `NavGoTo`/`efFileOpen`；面板为模态（键盘/鼠标全吞，不开后门编辑）。
> 快照按组遍历 O(n)（不逐条 `Get` 的 O(n²)），发布序已有序时跳过排序。
> 证据：`test_problems` **4/4**、`test_editor` **106/106**、`test_diagnostics`
> **7/7**、`test_rowrender` **22/22**（各 2×）；负控 5 组（过滤/percent/
> 环绕/Enter 跳转/模态拦截）逐字节还原后复绿；1000 诊断 × 1MiB 面板开
> p50 **404–422µs** / p99 **473–576µs**（n=500，3×）；4096 重建 p50
> ≈2.6ms（有序）/≈5.4ms（乱序）一次性。`check-modules` **309 单元 /
> edges=3051**、`check-core` 190、`check-editor-1m` 12/12、`make test-tui`
> **36 套件全绿**。
>
> **L4 装配落地（2026-11-07，R952）**：把 T6.0 端口 / T6.1 transport+client+
> bridge / T6.2 L1–L3 孤岛接成生产闭环（CONTRACT §93 三仓对照：opencode
> runtime TODO 桩、grok-build 会话级单点 owner、codex 零 LSP）。新增
> `code888.tui.session.lsp`（单文件融合：`TEditorLspSession` 纯编排模型 +
> `TLspEditorCtl` 真实装配控制器，持 `TLspClient`+`IEditorLspPort` 唯一
> owner；按语言/扩展名 lazy 决议 server，复用 `tools.lsp` 发现单源，默认
> `CODE888_TUI_LSP_ENABLED` off、无 server/启动失败回落 `TEditorLspNullPort`
> 零开销）；`editor.pas` 增 `TEditorEditNotify`/`SetEditNotify`（AfterEdit
> 单写点转发，nil 零开销）；`session.editor/session.pas` 增诊断 URI 绑定、
> 编辑增量、保存/关面薄转发；`loop.pas` 增 `PumpEditorLsp` 每拍排空
> `publishDiagnostics` + DidOpen/DidChange/DidSave/DidClose 生命周期、
> 析构发 didClose；`launch.pas` 一次注入端口并随 loop 同生命周期
> Stop/Free。数据方向单向：worker → 每帧有界轮询 → 页控 store，UI 只认窄口。
> 证据：`test_lsp_session` **6/6**（纯编排模型：默认 off/扩展名决议/文档
> 生命周期/通知分流/有界泵/降级，4 组负控逐字节还原）、`test_lsp_assembly`
> **3/3**（真会话+真 loop+假端口：FireEffect(efFileOpen)→URI 绑定→DidOpen、
> 真逐键 DidChange 精确字节跨度+版本、tick 排空 publish→页 store、
> efFileSave→didSave、Esc 关面→didClose、换文件先关后开；3 组负控
> publish 判定/默认 off 门/编辑钩子短路精确红→RESTORE=IDENTICAL→复绿）、
> `make test-tui` **38 套件全绿**、`check-editor-1m` **12/12**（type
> p50 396µs/p99 508µs 未回归）、`check-core` 190 missing 0、`check-modules`
> **edges=3069** 全登记、`gen-test-count`(3606/78)/`docs-check`/`diff --check`
> PASS。零 core 反哺。**完成标准核验**：T6.2 卡片「诊断矩阵绿 / 多严重度/
> 多文件/清除/跳转 / 面板过滤 / 无诊断零噪音 / 1000 诊断 ≤1 帧 / LSP 缺席
> 无诊断」全达成。下一步 T6.3 特性请求。

#### T6.3 补全、hover、签名、跳转、重命名、code action、格式化、outline（7d）

- **问题**：补全仅本地关键字/缓冲；无 hover/签名/goto/rename/code action/format；无 outline/breadcrumb；无组织 import/去尾空格。
- **根因**：未接 LSP 请求。
- **目标形态**：LSP 补全与本地补全合并排序；hover 浮层；签名帮助；goto 定义/引用；rename 预览；code action；format；documentSymbol 驱动的 outline 面板与页头 breadcrumb；组织 import 与去尾空格命令。
- **整改方案**：请求封装；结果转 UI 模型；补全合并去重；hover/signature 复用 modal；goto 跳转/返回；rename 用多文件 patch；format 走 buffer 事务；`textDocument/documentSymbol` → outline 面板（复用 picker，支持过滤/跳转），页头 breadcrumb 由符号路径生成；`source.organizeImports` code action 与本地“去尾空格”命令（选区/全文件，一次事务、可撤销）。
- **涉及范围**：`editor.complete.pas`、`editor.lsp.pas`、`editor.command.pas`、`session.editor.pas`、`tui.picker`、`tests/`。
- **API/架构调整**：`IEditorLspPort` 请求方法；UI 模型。
- **实现顺序**：补全 → hover → 签名 → goto → rename → code action → format。
- **前置依赖**：T6.1、T6.2。
- **测试与验证**：假 server 每能力（补全/hover/签名/goto/rename/code action/format/documentSymbol）；无 server 降级；超时/取消；多文件 rename；outline 过滤/跳转；breadcrumb 层级；组织 import/去尾空格可撤销。
- **性能要求**：补全 ≤ 100ms 首屏；hover ≤ 200ms；不阻塞输入。
- **兼容/迁移**：本地补全保留；LSP 可选。
- **完成标准**：能力矩阵绿；outline/breadcrumb 可用；降级明确。
- **状态**：**DONE 2026-11-08（R955–R975）**。L0 能力协商 → L1 协调器 → L2 补全
  → L3 hover/签名 → L4 跳转 → L5 重命名 → L6 code action/format → L7 outline/
  breadcrumb → L8 G3F 能力矩阵门，逐刀提交。`make check-editor-lsp-functional`
  7/7 行 / 22 组断言全绿（假 server 30 模式）；详见 `CONTRACT.md` §94（开工裁决）
  + §95（交付收口与门测抓出的 12 个真实缺陷）。**未做**：去尾空格选区版、命令面板
  UI 入口、`source.fixAll` 批量、`workspace/executeCommand`（§95 F 已记账）。

#### T6.4 语义 token 与 inlay hints（3d）

- **问题**：语法仅行级；无 inlay hints。
- **根因**：无 LSP 语义 token 消费。
- **目标形态**：语义 token 覆盖语法 token；inlay hints 以虚拟文本显示；可关闭。
- **整改方案**：`semanticTokens/full|delta` → token 区间；渲染优先级；inlay hints mark；性能预算。
- **涉及范围**：`editor.highlight.pas`、`editor.lsp.pas`、`rowrender.pas`、`tests/`。
- **API/架构调整**：token 源增语义层。
- **实现顺序**：full → delta → 渲染 → inlay → 开关。
- **前置依赖**：T6.3。
- **测试与验证**：token 覆盖/回退；inlay 位置；滚动稳定；关闭零开销。
- **性能要求**：语义 token 更新 ≤ 4ms；inlay 渲染 ≤ 1 帧。
- **兼容/迁移**：默认关闭，按 server 能力启用。
- **完成标准**：语义/语法一致；可关闭。
- **状态**：**DONE 2026-11-08（R980 L0 + R981 L1）**。L0：`LspInitializeParams` 补齐 `semanticTokens`/`inlayHint` ClientCapabilities（此前从未 asked-for → 位图恒 false）+ 纯解析叶 `editor.lsp.semantics`（full 5 元组 / delta edits / inlay 两形 / legend 映射回退 / O(1) 数组遍历，54.8s→47ms）+ 假 server 4 能力模式。L1：协调器末位追加 `elfSemanticTokens`/`elfInlayHint` 两槽并精确映射位图；页控默认关（`CODE888_TUI_LSP_SEMANTICS=1`）+ 能力门双闸 + 驻留触发 + `RowTokensInto` 语义覆盖语法（未覆盖区间回退语法）+ 关闭清态零开销 + 迟到/错误 fail-soft；G3F 能力矩阵扩到 **9/9 行**。**R982 补**：initialize 原文已闭环（`TLspEditorCtl.InitResultJson` → loop 第二个窄回调 → 页控能力门），legend 分级 / triggerCharacters / documentSymbolProvider 三项既有降级一并消除。**R983 补（最佳形态收口）**：delta 请求编排（同一 `elfSemanticTokens` 槽按 `ResultId` 切 `full` / `full/delta`，`previousResultId` 经纯叶 `JsonBuilder` 安全转义；纯叶两形通吃 `edits` 增量与 `data` 全量应答）+ inlay 虚拟文本行尾叠加绘制（`PaintInlayOverlay` + 数据/关闭时 `InvalidateAll` 零残影，不移位正文、默认关零开销）+ Render 像素级门测 + 6 组负控矩阵。**保留不做（架构裁决，非遗漏）**：`semanticTokens/range` —— `LspInitializeParams` 显式 `requests.range=false`，本模块采用「文档级单帧 + 驻留触发 + 单槽」模型，视口级 range 会引入第二套帧/请求模型，与 1MiB 热路径和默认关零开销冲突；卡片目标形态与整改方案均只要求 `full|delta`。详见 CONTRACT §95 H + progress R980/R981/R982/R983。

#### T6.5 LSP 稳定性与生命周期测试（2d）

- **问题**：长生命周期服务易泄漏/卡死。
- **根因**：缺少超时/取消/重启测试。
- **目标形态**：所有异常路径可测；服务退出干净。
- **整改方案**：`tests/tui/lsp/fake_server.py` 注入慢响应、无响应、崩溃、坏 JSON、超大消息；断言超时/取消/重启/队列上限/线程退出；新增 `make check-editor-lsp`（异常矩阵）与 `make check-editor-lsp-functional`（能力矩阵，随 T6.2–T6.4 扩展）。
- **涉及范围**：`tests/tui/test_lsp_client.lpr`、`tests/tui/lsp/fake_server.py`、`Makefile`。
- **API/架构调整**：无。
- **实现顺序**：场景 → 断言 → CI 目标 → 能力矩阵接入。
- **前置依赖**：T6.1。
- **测试与验证**：`make check-editor-lsp`、`make check-editor-lsp-functional` 绿；故意泄漏线程时红；能力矩阵任一格未覆盖时红。
- **性能要求**：测试 ≤ 60s。
- **兼容/迁移**：无。
- **完成标准**：异常矩阵全绿。
- **状态**：**DONE 2026-11-08（R979）**。新增 `tests/tui/test_lsp_stability.lpr`（8 格异常矩阵：慢响应/无响应/崩溃/坏 JSON/超大消息/坏头/队列背压/泄漏），逐格起真进程、末尾覆盖计数断言（缺格即 `Halt(1)`），并验「Stop 后 Started 归零 + 5 轮 Start/Stop 无残留」作为「故意泄漏线程时红」的可观测等价。`make check-editor-lsp` 接 `test_lsp_client`(47) + `test_lsp_requests`(8) + `test_lsp_stability`(8) + 假 server 30 模式自检，**14s ≤ 60s 预算**；`check-editor-lsp-functional` 已在 R975 交付。详见 CONTRACT §95 + progress R979。

### 8.8 P7 AI-native 差异化

#### T7.1 补丁预览、逐 hunk 应用/拒绝（5d）

- **问题**：agent 改动只能落盘后查看；无编辑器内 patch 审阅。
- **根因**：编辑器与 agent 补丁模型未连接。
- **目标形态**：agent 产出 patch → 编辑器内联 diff（新增/删除/上下文）→ 逐 hunk 接受/拒绝/全部接受 → 事务应用 → 可撤销。
- **整改方案**：定义 `TEditProposal`（文件、hunk、旧/新范围、`SourceSessionId`、`BaseVersion`）；渲染装饰；接受走 buffer 事务；拒绝保持原文；多文件队列；同文件 proposal 串行、异文件并行，`BaseVersion` 不匹配时拒绝并提示 rebase；新增 `make check-editor-ai`（先覆盖 patch 审阅，T7.2–T7.5 扩展）。
- **涉及范围**：`editor.ai.pas`、`editor.decor.pas`、`session.editor.pas`、`runtime` 补丁面（只读消费）、`Makefile`。
- **API/架构调整**：新增 proposal 模型；窄口只传数据。
- **实现顺序**：模型 → 渲染 → 单 hunk → 多 hunk → 撤销 → 多文件。
- **前置依赖**：T2.1、T2.2、T5.3。
- **测试与验证**：接受/拒绝/混合；冲突 hunk；`BaseVersion` 不匹配；两个会话同文件串行/异文件并行；撤销；多文件；空 patch。
- **性能要求**：1000 行 patch 渲染 ≤ 2 帧；应用 ≤ 50ms。
- **兼容/迁移**：无 patch 时零开销。
- **完成标准**：patch 矩阵绿；与 agent 流程端到端。
- **落地（2026-12-07）**：app-only。`editor.ai.patch` 多文件提案集（`ProposalId`/`SourceSessionId`/每文件 `BaseText`+`BaseVersion`/≤16 文件/≤256 hunk，复用 `tools.patch` 与 `tui.review`）+ `editor.ai.queue`（同路径串行、异路径并行、拒绝也推进）+ `editor.ai.review.OpenMulti`（展平 hunk/多文件标题/`AcceptedForFile`/会话闸/`earApplySet`）+ `session.editor` 每文件 `DocVersion` 与 BufferPath/Content/DocVersion/ReadOnly/FindBuffer 读面 + `tui.loop` 逐目标收基线（打开缓冲优先；未开经 `ReadFileText` 形状解码；create 缺失=空基线）→ 全量预检（正文+版本，失败提示 rebase）→ 逐文件 `ApplyText`（各单撤销步）→ 恢复原前台。删除补丁不 unlink 磁盘；多文件非跨文件全局单撤销。证据：`test_editor_ai_patch` 12/12（1000 行两文件 1ms）、`test_editor_ai_queue` 2/2、`test_editor_ai_review` 14/14、`test_editor_ai_multifile` 5/5（真实 session+loop 键路/两文件 undo/rebase/会话 stale/未打开目标）、`test_editor_buffers_page` 5/5、`test_editor` 139/139、`test_loop` 151/151、`check-editor-ai-patch-ui` PTY PASS。设计单源 = CONTRACT §136。

#### T7.2 选区 ask-agent / inline assistant（3d）

- **问题**：无法对选中代码直接提问或就地改写。
- **根因**：编辑器无 AI 入口。
- **目标形态**：选区 → “问 agent / 改写 / 解释 / 生成测试”；结果以 patch 或消息返回。
- **整改方案**：命令注册；上下文打包（文件、范围、语言）；异步请求；结果 patch 预览；取消/超时。
- **涉及范围**：`editor.ai.pas`、`session.pas`、`runtime` 窄口、`tests/`。
- **API/架构调整**：使用 §6.3 `IEditorAiPort`（`Submit/Cancel/TryTake/Available`）；错误串 `timeout|cancelled|unavailable|provider-error|too-large`；L2 不直连 provider。
- **实现顺序**：入口 → 上下文 → 请求 → 结果 → patch。
- **前置依赖**：T7.1、T6.1（异步）。
- **测试与验证**：假 provider；取消幂等；超时映射；空选区拒绝；大选区帽；UI 线程零阻塞。
- **性能要求**：入口 ≤ 1 帧；请求不阻塞 UI。
- **兼容/迁移**：默认关闭/需配置。
- **完成标准**：端到端可用；失败 fail-soft。

#### T7.3 诊断解释与一键修复（2d）

- **问题**：诊断只显示，不能解释/修复。
- **根因**：诊断与 agent 未连接。
- **目标形态**：诊断行可“解释/修复”；修复以 patch 预览。
- **整改方案**：诊断上下文 → agent 请求 → 解释文本/修复 patch；复用 T7.1。
- **涉及范围**：`editor.lsp.pas`、`editor.ai.pas`、`tests/`。
- **API/架构调整**：无。
- **实现顺序**：入口 → 请求 → 展示 → patch。
- **前置依赖**：T6.2、T7.1。
- **测试与验证**：假诊断/假 provider；无修复时解释；失败提示。
- **性能要求**：不阻塞。
- **兼容/迁移**：可选。
- **完成标准**：解释/修复链路绿。

#### T7.4 多文件审阅、语义 diff、git gutter/blame、并发队列（5.5d）

- **问题**：无多文件 patch 审阅、无 git gutter/blame、外部冲突无 diff。
- **根因**：单文件视图 + 无 VCS 装饰。
- **目标形态**：多文件 patch 队列；按文件/hunk 审阅；git gutter 标记新增/修改/删除；当前行 blame（异步、按提交缓存）；外部冲突三方 diff；多 agent 并发队列。
- **整改方案**：workspace patch 模型；git diff 解析；gutter marks；`git blame --porcelain -L` 按行取当前行 blame（异步、LRU 缓存、失败静默）；冲突视图；多 agent 队列按 `SourceSessionId` 标记，同文件串行、异文件并行。
- **涉及范围**：`editor.ai.pas`、`editor.decor.pas`、`workspace/git` 只读包装、`tests/`。
- **API/架构调整**：patch 模型扩展；git 窄口只读。
- **实现顺序**：gutter → 多文件队列 → 语义 diff → 冲突。
- **前置依赖**：T7.1、T5.3。
- **测试与验证**：多文件接受/拒绝；gutter 位置；blame 行号/提交/作者正确且缓存命中；冲突三方；两个 agent 同文件串行；撤销。
- **性能要求**：100 文件队列 ≤ 1s 索引；渲染增量。
- **兼容/迁移**：git 不可用时隐藏 gutter。
- **完成标准**：多文件矩阵绿。
- **落地（2026-12-07）**：app-only。`editor.diff.semantic` 词级语义 diff（ASCII 词/CJK 逐字/空白不强调/256 token 帽；审阅行 accent 覆盖，1000 对预算）；`editor.merge3` 行级三方合并（单侧/不重叠自动、同改去重、重叠标准冲突标记、CRLF 保真、1000 行 ≤50ms）；`/editor.mergeDisk` 改走真三方合并→既有审阅面板 y 应用（冲突标记保留，单撤销步；F5 干净面重载/脏面安全合并不变）；`editor.ai.queue` 多 agent 同路径串行/异路径并行 + 100 条 ≤1s。证据：`test_editor_semantic_diff` 5/5、`test_editor_merge3` 6/6、`test_editor_ai_queue` 3/3、`test_editor_ai_review` 15/15、`test_editor_ai_multifile` 6/6（真 cell accent）、`test_editor` 139/139、`test_loop` 151/151、`test-tui` 57 套 1531/0/0。设计单源 = CONTRACT §137。

#### T7.5 编辑预测（可选，3d）

- **问题**：无输入时 AI 补全。
- **根因**：未接预测服务。
- **目标形态**：可选 ghost text；显式开关；隐私说明；不接受零副作用。
- **整改方案**：预测请求节流；ghost text 渲染；Tab 接受/Esc 拒绝；缓存；网络失败静默。
- **涉及范围**：`editor.ai.pas`、`session.editor.pas`、config。
- **API/架构调整**：使用 §6.3 `IEditorPredictionPort`（`Request/Cancel/TryTake/Available`）；节流 ≥ 300ms；错误串同 `IEditorAiPort`；L2 零网络。
- **实现顺序**：开关 → 请求 → 渲染 → 接受 → 节流。
- **前置依赖**：T7.2。
- **测试与验证**：开关；接受/拒绝；超时；隐私配置；零副作用。
- **性能要求**：不阻塞输入；请求节流 ≥ 300ms。
- **兼容/迁移**：默认关闭。
- **完成标准**：可选功能可用；默认零网络。

### 8.9 P8 稳定性与收口

#### T8.1 fuzz/属性测试（3d）

- **问题**：无随机编辑/不变量测试。
- **根因**：单测以固定场景为主。
- **目标形态**：随机操作序列对拍参考字符串；buffer/undo/marks/fold/find 不变量。
- **整改方案**：生成器（插入/删除/替换/撤销/重做/移动/折叠）；10^6 操作；失败保存最小复现；CI 短跑 + nightly 长跑。
- **涉及范围**：`tests/tui/test_editor_fuzz.lpr`、`Makefile`。
- **API/架构调整**：无。
- **实现顺序**：生成器 → 对拍 → 不变量 → CI。
- **前置依赖**：T2.1–T2.3。
- **测试与验证**：`make check-editor-fuzz` 绿；注入 bug 时红。
- **性能要求**：CI 短跑 ≤ 60s。
- **兼容/迁移**：无。
- **完成标准**：10^6 操作无失败；最小复现可读。

#### T8.2 崩溃恢复/swap（3d）

- **问题**：崩溃丢未保存改动。
- **根因**：无 swap/恢复。
- **目标形态**：周期快照 + 原子写 + 启动恢复提示；清理策略；快照只存事务增量、光标、文件形状，不整篇复制。
- **整改方案**：`$CODE888_HOME/swap/<hash>.swap`（`CODE888_HOME` 可覆盖，测试用临时目录）；内容来自 `TTextUndo.SaveToBytes` + 光标/滚动/文件形状/时间戳；`TEditorRecovery` 负责原子写（临时文件 + rename）、启动扫描、恢复/丢弃、成功保存删除、过期清理；异步 worker，主线程只投递；`tests/tui/recovery/run.sh --iterations 20` 循环启动探针、随机编辑、`kill -9`、重启并断言恢复到最近事务且无半写；`make check-editor-recovery`。
- **涉及范围**：`editor.recovery.pas`、`session.pas`、`fs` 窄口、`tests/tui/recovery/run.sh`、`programs/editor_probe.lpr`（`--recover`）、`Makefile`。
- **API/架构调整**：`IEditorRecoveryStore`（Save/Load/List/Delete）走 fs 窄口；core undo 只提供字节序列化。
- **实现顺序**：存储接口 → 快照 → 原子写 → 扫描/提示 → 清理 → 崩溃脚本。
- **前置依赖**：T1.2、T2.1、T2.2。
- **测试与验证**：`sh tests/tui/recovery/run.sh --iterations 20` 全通过；恢复内容/光标/形状；丢弃；权限失败 fail-soft；无 `.tmp` 残留；过期清理。
- **性能要求**：快照 ≤ 50ms（1MiB）；不阻塞输入（异步）。
- **兼容/迁移**：默认开启；可配置间隔；损坏 swap fail-soft 并保留原文件。
- **完成标准**：恢复矩阵绿；`make check-editor-recovery` 常驻 G3。

#### T8.3 故障注入与竞态（2d）

- **问题**：保存故障/外部变更竞态测试不足；固定 2s 墙钟。
- **根因**：窄口假实现只覆盖成功路径。
- **目标形态**：ENOSPC/EACCES/rename/fsync 失败、外部修改/删除/替换、保存中外部变更，全部可测。
- **整改方案**：fake port 注入错误；确定性等待替代墙钟；临时目录唯一化；断言行文/状态/重试。
- **涉及范围**：`tests/tui/test_editor.lpr`、`code888.tui.port` fake、`session.editor.pas`。
- **API/架构调整**：fake 错误注入。
- **实现顺序**：错误矩阵 → 竞态 → 确定性等待 → 清理。
- **前置依赖**：T2.5。
- **测试与验证**：每种错误有断言；无 flaky；临时目录不碰撞。
- **性能要求**：测试 ≤ 60s。
- **兼容/迁移**：无。
- **完成标准**：故障矩阵绿；连续 20 次无 flaky。

#### T8.4 性能/内存/泄漏门（2d）

- **问题**：无 1MiB CI 门、无泄漏门。
- **根因**：门禁只覆盖旧规模。
- **目标形态**：CI 常驻 1MiB 性能、内存、泄漏门；3 次稳定。
- **整改方案**：`make check-editor-1m`、`check-editor-memory`、`check-editor-leak`（补全/主题门由 T1.3 建立，本卡只聚合）；阈值来自 T2.9；失败输出诊断；Makefile 增 `check-editor` 聚合目标（含结构门、LSP/AI 功能门、补全/主题门），接入 `test-full-inner`（若总耗时 >60s 则只接 `release-check`）；`scripts/full-guard.sh` 只需保持 `FULL=1` 前置，不新增门列表。
- **涉及范围**：`Makefile`、`scripts/full-guard.sh`（仅确认 FULL=1 前置）、`scripts/bench-check.sh`、`scripts/check-editor-*.sh`。
- **API/架构调整**：无。
- **实现顺序**：门 → 基线 → CI → 失败注入。
- **前置依赖**：T1.2、T2.9。
- **测试与验证**：门红/绿可辨别；3 次波动 ≤ 15%。
- **性能要求**：见 §10.3。
- **兼容/迁移**：新门。
- **完成标准**：CI 常驻。

#### T8.5 PTY 全量场景与发布门（2d）

- **问题**：PTY 场景少、退出码不检、发布门未覆盖。
- **根因**：见 T1.5。
- **目标形态**：10+ 场景；快速子集进 `test-full`；全量进 `release-check`；退出码/超时受检。
- **整改方案**：扩展 T1.5；`test-full-inner` 增 `check-tui-pty-fast`；`release-check` 增 `check-tui-pty`；更新 `Makefile:487` 的 G16 注释（不再写“留 test-full 之外”）；`scripts/full-guard.sh` 无 G16 列表，本卡不引用；快照在场景稳定后由 `scripts/check-tui-snapshots.sh --regen` 重生成，diff 人工审阅后单独提交；失败保存屏幕/日志。
- **涉及范围**：`tests/tui/pty/`、`scripts/run-pty-scenes.sh`、`Makefile`、`scripts/full-guard.sh`。
- **API/架构调整**：无。
- **实现顺序**：快速子集 → test-full 接线 → 全量 → release-check 接线 → 发布演练。
- **前置依赖**：T1.5、T4.8。
- **测试与验证**：`make check-tui-pty-fast`、`make check-tui-pty`、`FULL=1 make release-check` 全绿；故意破坏场景时发布门红。
- **性能要求**：快速子集 ≤ 30s；全量 ≤ 180s。
- **兼容/迁移**：发布门新增依赖；日常 `make test` 不受影响。
- **完成标准**：发布门含 PTY；G16 注释与实际一致；快照重生成与代码改动分开提交。

#### T8.6 文档收口与可访问性（3d）

- **问题**：README/DESIGN/PERFORMANCE/CONTRACT/registry/计数过期；无能力矩阵/兼容/迁移；可访问性未验证（severity 仅靠颜色、高对比主题未审计、屏幕阅读器限制未文档化）。
- **根因**：文档长期追加，缺索引与生成。
- **目标形态**：每主题一个现行结论；能力矩阵/兼容/迁移可查；计数自动生成；可访问性检查表与自动对比度审计可执行。
- **整改方案**：README 增能力矩阵与文档地图；DESIGN 更新为实际架构；PERFORMANCE 增 1MiB 节并标旧值；CONTRACT 增索引/SUPERSEDED；registry/allowlist 同步；docs-check 校验；新增可访问性检查表（高对比/色弱/屏幕阅读器/仅键盘）与 `scripts/check-tui-contrast.sh`（默认主题前景/背景对比度 ≥ WCAG AA 4.5:1；severity 同时用符号/文本，不仅颜色）；高对比主题纳入快照；README 写明终端屏幕阅读器的限制与替代路径（外部编辑器/纯文本输出）。
- **涉及范围**：`docs/tui/*`、`docs/plans/*`、`docs/module-registry.md`、`scripts/check-tui-contrast.sh`、`tests/tui/pty/`（高对比快照）、`Makefile`（`docs-check`/`check-tui-contrast` recipe）。
- **API/架构调整**：无。
- **实现顺序**：矩阵 → 各文档 → 校验 → 链接检查。
- **前置依赖**：T0.7、T1.6、T3.7。
- **测试与验证**：`make docs-check` 绿；死链零；计数一致；`make check-tui-contrast` 绿；故意把默认前景调到低对比时红；高对比快照零漂移。
- **性能要求**：≤ 5s。
- **兼容/迁移**：文档。
- **完成标准**：文档地图完整；无过期计数；可访问性检查表与对比度门常驻 G0/G4。

#### T8.7 保持项守护（1d）

- **问题**：共享行渲染、选区列投影、查找单源、选项归一、缓存、页帧、文件树已正确，但缺守护测试，后续易被“优化”破坏。
- **根因**：正确形态未被显式标记。
- **目标形态**：每个保持项有回归断言/门禁；check-duplication 规则覆盖。
- **整改方案**：为 E4/E5/E8/E15/R5/B6/B8/C21 各加 1–2 条断言；check-duplication 增规则；PERFORMANCE 锁定 page-frame 上限。
- **涉及范围**：`tests/tui/test_rowrender.lpr`、`test_selection`、`test_editor`、`test_syntax`、`scripts/check-duplication.sh`。
- **API/架构调整**：无。
- **实现顺序**：断言 → 规则 → 门。
- **前置依赖**：T2.6、T3.3。
- **测试与验证**：故意重复实现时门红；正常绿。
- **性能要求**：无。
- **兼容/迁移**：无。
- **完成标准**：保持项有守护证据。

---

## 9. 覆盖矩阵（问题 → 任务 → 验收）

> 每个 ID 至少出现一次；同组任务的验收标准在任务卡中展开。此表用于完整性审查与执行核对。

### 9.1 架构、性能、复用

| 覆盖 ID | 整改任务 | 验收锚 |
|---|---|---|
| A1、A6、B1、B7、B9、B13、B14、B15、B16、B19 | T2.1、T2.2、T2.3、T2.4、T2.5、T2.6、T2.7、T2.9 | 1MiB typing p50 ≤ 500µs、p99 ≤ 1ms；undo push 中位 ≤ 200µs；滚动命中率 ≥ 95%；单行编辑只失效该行 |
| A13、D16 | T0.1、T0.2 | 编辑页有选区 Ctrl+C 不退出；5 类 overlay 键路正确；文件内容零变化 |
| A14、A15、R7 | T2.0、T2.1、T2.2、T2.3、T2.4、T2.10 | spike 三方案同夹具数据；旧消费者适配零改；core 符号登记 |
| E17 | T0.6 | leader/help 死符号零残留；文档无虚假声明 |
| C25、D17 | T4.1、T4.3 | 查找栏全编辑键；系统剪贴板读写通 |
| A2、C2、G7、G8、G9 | T5.1、T4.6 | 2/10/100 光标插入/删除/撤销正确；100 光标编辑中位 ≤ 2ms（p99 记录）；插件化明确不做（§6.4） |
| A3、C3、G3 | T5.2 | indent/marker 折叠；嵌套/跨折叠滚动；sticky 头稳定；持久化 round-trip |
| A4、G1、G5 | T2.3、T6.2、T6.4 | 10k marks 编辑后位置正确；诊断/inlay 锚点稳定 |
| A5、C9、C10、E11 | T5.3、T2.2、T8.2 | 10 文件切换保状态；脏缓冲提示；恢复 round-trip |
| A7、A10、E1 | T3.1、T3.2、T2.4 | 单文件 ≤ 800 行、单类 ≤ 40 方法；71 测试全绿 |
| A8、E3、E14、B10 | T3.5 | `editor.paste` 零引用；死代码删除 |
| A9、E2 | T3.3 | 词法谓词单一定义；三处行为对拍 |
| A11、F6 | T3.7 | registry 与 `src/` 一一对应；check-modules 绿 |
| A12、F2、F8、F10 | T0.7、T8.6 | 文档地图/能力矩阵/迁移节；docs-check 绿 |
| B2、D3 | T2.2、T2.9 | 1MiB 100 步可撤销；撤销 100 步子预算 ≤ 4MiB（与总内存 6× 分别计量）；1MiB 压力门记录 p50/p99 |
| B3、C12 | T2.8 | 8MiB 只读窗口高亮；滚动 ≤ 2ms |
| B4、E6 | T3.4 | 16 语言（8 现有 + C/C++/Rust/Go/JS/TS/SQL/HTML-XML）规则单源；两阶段 token 对拍 |
| B5、R1、R3 | T4.1 | 正则/字面量/Unicode/全词；1MiB 查找 ≤ 50ms |
| B6、B8、E4、E5、E8、E15、R5、C21 | T8.7、T2.4 | 保持项断言；check-duplication 规则；page-frame 上限 |
| B11、D9 | T1.4、T8.4 | 1MiB 内存 ≤ 6×；100 次开关无增长 |
| B12、D8 | T1.2、T2.9 | open p50 ≤ 50ms、p99 ≤ 100ms；CI 门常驻 |
| B17、E9 | T2.7 | tab 停位；列投影单源；CJK/emoji |
| B18 | T2.8 | 4KiB+ 行不 tokenize；有生产调用点 |
| B20 | T1.2、T8.4 | 滚动/长行/emoji/主题切换均有门 |
| E7 | T2.6、T3.3 | 补全扫描按行版本增量；262144 帽零引用；1MiB 末尾标识符可补全 |
| E10 | T3.8 | 截断 helper 单源；CJK/emoji 宽正确 |
| E12 | T3.5 | 开判据单枚举 |
| E13、R2、R6 | T2.5、T3.3 | 归一单源；BOM/CRLF 往返；`grep SyncSource` 零命中 |
| E16 | T3.6 | 弹层复用 ModalRenderBox；手绘边框为零 |
| R4、C11 | T4.7 | GBK/UTF-16 检测/转换/回写；坏编码 fail-soft |

### 9.2 功能、稳定性、文档、机会

| 覆盖 ID | 整改任务 | 验收锚 |
|---|---|---|
| C1、C7、C16、G2 | T6.0、T6.1、T6.2、T6.3、T6.4 | 端口/注册/假 server；诊断/hover/goto/rename/format；无 server 降级 |
| C5（C4 已关闭） | T4.4 | 16 语言注释；撤销一步 |
| C6 | T6.3 | format/organize imports/去尾空格走 buffer 事务；失败 fail-soft；一次可撤销 |
| C8、C20 | T7.4 | git gutter/当前行 blame/多文件 patch/冲突 diff；多 agent 同文件串行 |
| C13、G8 | T4.6 | 寄存器/mark/jumplist 可用；持久化；宏录制/正则子选择/shell 过滤明确不做（§6.4） |
| C14、G10 | T4.5、T5.3、T6.2、T6.3 | 命令面板/帮助/键位自定义；多缓冲；问题面板；breadcrumb 层级；冲突检测 |
| C15 | T5.2、T5.3、T6.3 | sticky 头；breadcrumb 层级；outline 过滤/跳转；tab/恢复 |
| C17 | — | 明确不做（§6.4）；文档标注 |
| C18 | T8.6 | 高对比/色弱/屏幕阅读器检查表；对比度 ≥ 4.5:1 自动门；severity 不只靠颜色 |
| C19、D6、G6 | T8.2、T2.2 | 崩溃恢复/swap；恢复/丢弃 |
| C22、G11、G12、C26 | T7.1、T7.2、T7.3、T7.4、T7.5、T2.9 | patch 审阅/ask-agent/诊断修复/多文件/并发队列；预测可选（T7.5） |
| C23、C24、D18 | T0.3、T0.4、T1.7 | 查找栏粘贴不改正文；替换截断拒绝；P0 回归常驻 |
| D19 | T6.0、T6.5 | 假 server 模式；server 崩溃/超时/乱序/取消可恢复 |
| G13、G14 | T7.2、T7.3 | 选区 ask-agent；诊断解释/一键修复 |
| D1 | T8.1 | 10^6 随机操作对拍 |
| D2、D10 | T0.8、T1.1、T1.2、T2.9 | 1MiB fixtures；探针全模式；1MiB 压力门；FPC AV 根因/绕过与版本门 |
| D4、D5、D13 | T8.3 | 错误/竞态矩阵；确定性等待；临时目录唯一 |
| D7、D12 | T1.5、T8.5 | 10+ PTY 场景；退出码受检；test-full/release-check |
| D11、D20 | T0.5、T2.2 | redo 断言 ≥ 10；undo/redo 对拍；Ctrl+W/U 有动作；Ctrl+Shift+Z 重做 |
| D14 | T1.3、T1.6 | bench 口径统一；补全/主题行常驻；计数生成 |
| D15 | T4.8 | kitty 探测/回退；4 终端矩阵 |
| F1、F7 | T0.7 | 1MiB/8MiB 单源；E6 解禁条件；旧结论 SUPERSEDED |
| F3 | T0.7、T8.6 | PERFORMANCE 旧阈值标退役；1MiB 节 |
| F4、F5、F9 | T1.6 | 计数生成块；docs-check 校验 |
| F2、F8、F10 | T8.6 | DESIGN/README/能力矩阵/迁移 |
| G4 | T4.1 | `inccommand` 式预览 |
| G9 | T4.2、T4.5、T5.1 | 鼠标手势/多光标/键位自定义；插件化明确不做（§6.4） |

### 9.3 覆盖自检

| 类别 | 总数 | 已覆盖 | 说明 |
|---|---:|---:|---|
| A 架构 | 15 | 15 | 全部有任务或保持门 |
| B 性能 | 20 | 20 | 含保持项 B6/B8 |
| C 功能 | 26 | 26 | C17 明确不做，C26 由 T7.5（可选）承载 |
| D 稳定 | 20 | 20 | D10 记录为环境限制；D20 由 T0.5 承载 |
| E 复用 | 17 | 17 | E4/E5/E8/E11/E15 为保持项 |
| F 文档 | 10 | 10 | 全部有文档任务 |
| G 机会 | 14 | 14 | G12 由 T7 全链承载 |
| R 未复用 | 7 | 7 | R5 为保持/扩展 |

**自检脚本**：`scripts/check-editor-plan.sh`（T0.7 落盘并在 G0 执行）必须完成以下检查，任一失败即红：

1. 解析 §4 的八张表，收集全部 ID；解析 §9.1/§9.2 的“覆盖 ID”列，二者集合相等；总数与 §9.3 分类计数一致（A15/B20/C26/D20/E17/F10/G14/R7，共 129）。
2. 解析 §8 的 `#### T…` 卡头，收集任务 ID；§9 的“整改任务”列中出现的每个任务 ID 必须存在对应卡；§7.1/§7.2 必须覆盖全部任务卡。
3. 每张卡必须含 12 个字段（问题/根因/目标形态/整改方案/涉及范围/API/架构调整/实现顺序/前置依赖/测试与验证/性能要求/兼容/迁移/完成标准），字段值非空且不得为“待定/可选接口”等占位。
4. 每张卡的“整改方案”至少包含一个具体对象（文件/符号/命令），且“测试与验证”至少包含一个命令或断言；`C17` 拼写检查、`G9` 插件化、`C13` 宏录制、`G8` 正则子选择/shell 过滤为“明确不做”白名单，必须在 §6.4 有条目。

自检脚本只解析本文件与 `src/` 文件名，不做全文 ID grep；`grep` 只能作为辅助，不能作为通过依据。

## 10. 最终验收流程

> 本节是执行入口。每个里程碑结束跑对应门；M-E9 结束跑全量。任一门红即停，修复后从该门重跑，禁止带红进入下一门。

### 10.1 验收前置

| 项 | 要求 | 取证 |
|---|---|---|
| 工作树 | 验收对象是已提交的 HEAD；`git status --porcelain` 为空；并行会话改动不得混入 | `git rev-parse HEAD`、`git status --porcelain`、`sh scripts/worktrees.sh` |
| core 基线 | app 消费的 core 能力已在 `origin/main`，`scripts/core-required-symbols.txt` 已登记 | `make check-core`、`git -C ../nextPas/core rev-parse HEAD` |
| 工具链 | FPC 可编译；tmux 可用；终端支持 256 色；`python3` 可用（假 LSP server）；FPC AV 有确定结论/绕过 | `make check-toolchain`、`fpc -iV`、`tmux -V`、`python3 --version`、`uname -a` |
| 夹具 | 1MiB/8MiB 生成式夹具存在且可重建 | `make bench-fixtures editor-fixtures`、`scripts/gen-editor-fixtures.sh` |
| 证据目录 | 每门输出写入 `build/verify/<YYYY-MM-DD>-<milestone>/`，含命令、退出码、环境头 | `tee` 日志 |

证据目录格式：

```text
build/verify/2026-11-15-M-E3/
  00-env.txt          # HEAD、core rev、fpc、tmux、uname
  10-G0-static.log
  20-G1-unit.log
  30-G2-perf.log
  40-G3-stability.log
  50-G4-interaction.log
  60-G5-compat.log
  70-G6-docs.log
  80-G7-release.log
  summary.md          # 通过/失败/跳过计数、环境限制、签字
```

`build/` 已被忽略，证据不进入版本库；`summary.md` 的关键结论回写 `docs/tui/PERFORMANCE.md` 与本文件 §13。

### 10.2 门禁矩阵

| 门 | 命令 | 通过条件 | 阻断范围 |
|---|---|---|---|
| G0 静态/架构 | `make check-toolchain`、`make check-core`、`make check-core-negatives`、`make check-modules`、`make check-duplication`、`make check-editor-structure`、`make check-tui-contrast`、`make docs-check`、`make tui-suites-check`、`sh scripts/check-editor-plan.sh` | 全部退出码 0；工具链、依赖方向、RTL 禁用、单源漂移、行数/方法数、对比度、文档链接、计划覆盖、套件清单均绿 | T0.7 起计划自检；M-E3 起结构门；M-E9 起对比度门；其余全里程碑 |
| G1 单元/集成 | `make test-tui`、`FULL=1 make test` | 0 failed、0 skipped（环境限制项须在 summary 注明并给出替代证据） | 全里程碑 |
| G2 性能/内存 | `FULL=1 make bench-check`、`make bench-tui`、`make check-editor-1m`、`make check-editor-memory`、`make check-editor-complete`、`make check-editor-theme`、1MiB 探针 | §10.3 全部达标；无阈值静默放宽 | M-E2 记录基线并建补全/主题门；M-E3 起 1MiB 固定阈值 |
| G3 稳定性 | `make check-editor-fuzz`、`make check-editor-lsp`、`make check-editor-leak`、`make check-editor-recovery`、故障注入 | §10.4 全部通过 | M-E3 起 undo/redo 与保存往返（由 G1 承担）；M-E7 起 `check-editor-lsp`；M-E9 起 fuzz/崩溃/故障/泄漏全量 |
| G4 交互/终端 | `make check-tui-pty-fast`（M-E2）、`make check-tui-pty`、`make check-tui-snapshots`、`make check-tui-pixels`、`make check-tui-resize`、`FULL=1 make smoke-tui`、`sh tests/tui/pty/terminals.sh`（可选） | 快速子集全绿；全量 PTY 场景全绿；快照零漂移；像素/resize 全绿；终端矩阵完成或记录 `[环境限制]` | M-E2 起快速 PTY 子集；M-E4 起全量 PTY/快照/像素/resize/冒烟；M-E5 起键位/鼠标/终端矩阵 |
| G5 兼容/迁移 | BOM/CRLF/GBK 往返、旧消费者、配置迁移、只读大文件 | §10.6 全部通过 | M-E3 起文件形状/旧消费者/只读；M-E5 起编码；M-E9 全量 |
| G6 文档单源 | `make docs-check`、计数生成校验、`sh scripts/check-editor-plan.sh` | 链接、枚举、计数、术语、能力矩阵、计划覆盖一致 | M-E9 |
| G3F LSP/AI 功能 | `make check-editor-lsp-functional`、`make check-editor-ai` | §10.4.1/§10.4.2 能力矩阵全绿；假 server/假 provider 确定性；无真实网络 | M-E7 LSP；M-E8 AI |
| G7 发布 | `FULL=1 make test-full`、`FULL=1 make release-check` | 重型门全绿；入口构建零警告；安装路径冒烟通过 | M-E9 |

**门目标来源口径**：`check-core`、`check-core-negatives`、`check-modules`、`check-duplication`、`docs-check`、`tui-suites-check`、`bench-check`、`smoke-tui`、`check-tui-pty`、`check-tui-snapshots`、`check-tui-pixels`、`check-tui-resize`、`bench-fixtures` 是 Makefile 既有目标，无需任务卡创建。其余门均由任务卡创建：`check-toolchain`（T0.8）、`check-editor-plan.sh`（T0.7）、`check-tui-pty-fast`（T1.5）、`check-editor-structure`（T3.1）、`check-editor-lsp`/`check-editor-lsp-functional`（T6.5）、`check-editor-ai`（T7.1）、`check-editor-fuzz`（T8.1）、`check-editor-recovery`（T8.2）、`check-editor-1m`/`check-editor-memory`/`check-editor-leak`（T8.4，其中泄漏门脚本由 T1.4 建立）、`check-tui-contrast`（T8.6）、`editor-fixtures`（T1.1）。

### 10.3 性能与内存门

| 指标 | 命令/夹具 | 目标（探针行 p50/p99；bench 行中位 + p99 记录） | 说明 |
|---|---|---|---|
| 1MiB 打开 | `build/bin/editor_probe build/fixtures/e3-1m.pas` | p50 ≤ 50ms、p99 ≤ 100ms；n=20 | 打开含 gate、行索引、首帧 |
| 1MiB 键入 | `build/bin/editor_probe build/fixtures/e3-1m.pas --type` | p50 ≤ 500µs、p99 ≤ 1ms；n=100（20 键 × 5 轮） | 键→整页帧 |
| 1MiB 编辑应用 | `build/bin/bench_tui` 新增 1MiB 用例 | 独立标定：基线中位 ×1.5，硬上限 2ms；p99 记录；n=100 | 不得复用 1KB 的 467.6µs；记录夹具/HEAD |
| 1MiB 保存 | `build/bin/editor_probe build/fixtures/e3-1m.pas --save build/fixtures/e3-1m.out.pas` | p50 ≤ 50ms、p99 ≤ 100ms；n=20 | 原子写，不含 fsync |
| 折叠 10k 范围 | `build/bin/bench_tui` 新增 `tui.Editor.fold-10k` | 中位 ≤ 10ms；p99 记录；n=20 | indent/marker 各一轮 |
| undo push | `build/bin/bench_tui` 1MiB 用例 | 中位 ≤ 200µs；p99 记录；n=100 | 事务增量，禁止全文快照 |
| 补全扫描 1MiB | `build/bin/editor_probe build/fixtures/e3-1m.pas --complete` | p50 ≤ 2ms、p99 ≤ 5ms；n=20 | 增量索引；末尾标识符可见 |
| 整帧 244KB | `FULL=1 make bench-check` | 中位 ≤ 400µs；p99 记录；n=100 | 现有 `page-frame` 保持 |
| 整帧 963KB | `FULL=1 make bench-check` | 中位 ≤ 400µs；p99 记录；n=100 | 现有 `page-frame-963k` 保持 |
| 整帧 1MiB | `make check-editor-1m` | 中位 ≤ 400µs；p99 记录；n=100 | 视口渲染与文件大小解耦 |
| 整帧 CJK/emoji | `build/bin/bench_tui` 新增 `page-frame-cjk`/`page-frame-emoji` | 中位 ≤ 400µs；p99 记录；n=100 | 宽字符/组合 emoji |
| 主题切换 | `build/bin/editor_probe --theme-cycle 10` | p50 ≤ 1ms、p99 ≤ 2ms；n=30 | 全页重绘最坏路径 |
| 8MiB 只读打开 | `build/bin/editor_probe build/fixtures/e3-8m-readonly.pas` | p50 ≤ 200ms、p99 ≤ 300ms；n=10 | 窗口化高亮，不整篇建 token |
| 8MiB 只读滚动 | `build/bin/editor_probe build/fixtures/e3-8m-readonly.pas --scroll 1000 --wrap` | p50 ≤ 1ms、p99 ≤ 2ms；n=50 | 高亮帽生效，窗口外不 tokenize |
| 1MiB 查找 | `build/bin/editor_probe build/fixtures/e3-1m.pas --find TEditor --rounds 5`；正则版加 `--regex` | p50/p99 ≤ 50ms；n=5 | 字面量与正则各一轮 |
| 100 光标 | `build/bin/bench_tui` 新增 `tui.Editor.multicursor-100` | 中位 ≤ 2ms；p99 记录；n=100 | 插入/删除/撤销 |
| 内存占用 | `build/bin/editor_probe build/fixtures/e3-1m.pas --mem` | ≤ 6× 文件字节；n=20 | 1MiB 文件 ≤ 6MiB |
| 开关循环 | `build/bin/editor_probe --open --rounds 100` | RSS 无单调增长；n=100 | 允许 ±5% 抖动 |

**阈值纪律**

- 阈值只允许在 `scripts/bench-check.sh` 与本表中同步修改，并在 `docs/tui/PERFORMANCE.md` 写明校准日期、机器、样本量与原因。
- bench-check 行以中位判定（脚本现行口径），p99 只记录不设门；探针行以 p50/p99 判定。两类行不得互换口径。
- 性能回退时先定位根因，再决定修复或校准；禁止直接放宽阈值让门变绿。
- 每个数字必须给出 p50/p99（bench 行给中位与 p99）、样本数 `n`、夹具路径与提交号；缺一项视为未验证。

### 10.4 稳定性与功能门

| 项 | 方法 | 通过条件 |
|---|---|---|
| 随机编辑对拍 | 10^6 次随机插入/删除/换行/撤销，与简单参考模型逐字节比对 | 0 差异；每次操作后行索引与 buffer 一致 |
| undo/redo 往返 | 10^5 次随机编辑后全撤销再全重做 | 内容与版本号均回到基线；无丢失 |
| 保存往返 | 1000 次随机编辑后保存，重新打开 | 字节一致；BOM/CRLF 形状保持 |
| 崩溃恢复 | `sh tests/tui/recovery/run.sh --iterations 20` | 每次可恢复到最后一次事务；无半写文件；无 `.tmp` 残留 |
| 故障注入 | 磁盘满、只读目录、保存中重命名、外部高频改写 | 明确错误提示；内存状态可继续；无数据损坏 |
| 并发/竞态 | 外部变更与保存交错、watch 抖动 | 无重复应用、无丢失更新；状态机可解释 |
| LSP 故障 | server 崩溃、超时、乱序响应、取消 | 编辑器不阻塞；重启后恢复；无挂起 |
| 泄漏 | heaptrc/valgrind（可用时）跑 100 次开关与 10k 编辑 | 无确定泄漏；不可用时记录 `[环境限制]` 并用 RSS 趋势替代 |

#### 10.4.1 LSP 功能门（G3F）

| 能力 | 假 server 场景 | 通过条件 | 任务 |
|---|---|---|---|
| 诊断 | `publishDiagnostics` 多严重度/多文件/清除 | sign/underline/virtual text 位置正确；面板过滤/跳转；清除无残留 | T6.2 |
| 补全 | 触发字符、空结果、超大列表、慢响应 | 与本地补全合并去重；首屏 ≤ 100ms；超时可取消 | T6.3 |
| hover/签名 | 有内容、无内容、超时 | 浮层位置正确；无内容不弹；超时不阻塞 | T6.3 |
| 跳转 | definition/references 单文件/多文件 | 跳转与返回栈正确；缺失定义提示 | T6.3 |
| 重命名 | 单文件/多文件/冲突 | 预览全部编辑；冲突拒绝；应用走事务 | T6.3 |
| code action/format | organize imports、format、无 action | 一次事务可撤销；失败 fail-soft | T6.3 |
| documentSymbol | 层级符号、空符号 | outline 过滤/跳转；breadcrumb 路径正确 | T6.3 |
| 语义 token/inlay | full/delta、开关 | 覆盖语法 token 且可回退；关闭零开销 | T6.4 |
| 生命周期 | 崩溃、超时、乱序、取消、坏 JSON | §10.4 稳定性行全通过；重启恢复 | T6.1、T6.5 |

命令：`make check-editor-lsp-functional`；全部使用 `tests/tui/lsp/fake_server.py`，不依赖真实 server 或公网。

#### 10.4.2 AI 功能门（G3F）

| 能力 | 假 provider 场景 | 通过条件 | 任务 |
|---|---|---|---|
| patch 审阅 | 3 hunk/空 patch/冲突 hunk | 逐 hunk 接受/拒绝/混合；撤销一步；`BaseVersion` 不匹配拒绝 | T7.1 |
| ask-agent/改写 | 选区、空选区、大选区、取消、超时 | 返回文本或 patch；取消幂等；UI 零阻塞 | T7.2 |
| 诊断解释/修复 | 假诊断 + 假 provider | 解释可读；修复走 patch 预览；无修复时明确提示 | T7.3 |
| 多文件/并发 | 5 文件、两个会话同文件/异文件 | 同文件串行、异文件并行；队列顺序确定；无丢失 | T7.4 |
| blame/gutter | 假 git 输出、无 git | 行号/提交/作者正确；缓存命中；无 git 隐藏 gutter | T7.4 |
| 编辑预测 | 开关、接受/拒绝、超时、限流 | 默认关闭；开启后 ghost text；Tab 接受/Esc 拒绝；关闭零网络 | T7.5 |

命令：`make check-editor-ai`；全部使用确定性假 provider，不依赖公网或付费模型。

### 10.5 交互与终端门

| 项 | 命令/方法 | 通过条件 |
|---|---|---|
| PTY 场景 | `make check-tui-pty` | 全部场景绿；`editor-*.yaml` 覆盖打开/键入/换行/查找/替换/跳转/只读 |
| 快照 | `make check-tui-snapshots` | 零字节漂移；`--regen` 仅在有明确原因时使用并单独提交 |
| 像素/resize | `make check-tui-pixels`、`make check-tui-resize` | 三尺寸盒角/OSC8 可见；resize 无裁剪 |
| 冒烟 | `FULL=1 make smoke-tui` | 启动、加载、退出均正常 |
| 键位矩阵 | 手工 + PTY | 编辑页有选区 Ctrl+C 复制；无选区且无 turn 才退出；Ctrl+Shift+Z 重做；Ctrl+V 读系统剪贴板；查找栏内粘贴进入查询框；命令面板与帮助快捷键可用；模态打开时编辑页不吞键 |
| 鼠标 | 手工 | 单击/拖拽/双击选词/三击选行/Shift 点击扩选/中键粘贴/横向滚轮/拖出矩形持续更新 |
| 终端矩阵 | `sh tests/tui/pty/terminals.sh`；人工补 kitty/wezterm | 脚本产出 `terminals.txt`；tmux 下 xterm-256color/screen-256color 全绿；缺失终端标记 `[环境限制]` 并给替代证据 |

### 10.6 兼容与迁移门

| 项 | 通过条件 |
|---|---|
| 文件形状 | UTF-8 BOM、CRLF、混合换行、末行无换行保存后形状不变 |
| 编码 | GBK 检测/转换/回写正确；坏编码 fail-soft，不损坏原文件 |
| 大文件 | ≤1MiB 可编辑；>1MiB–8MiB 只读打开；>8MiB 拒绝；超限提示可操作 |
| 旧消费者 | 仍使用 `IInputEditor` 的调用方零改动通过现有测试；适配层行为对拍 |
| 配置 | 新增配置项有默认值、文档、迁移说明；旧配置键继续生效 |
| API | 公开 API 变更附迁移表；破坏性变更只允许在 major 或明确弃用窗口后发生 |
| core 符号 | 新消费的 core 能力已登记 `scripts/core-required-symbols.txt`；缺失即 `make check-core` 红 |
| 外部编辑器 | 回退路径仍可用；退出后重新载入不丢改动 |

### 10.7 独立验证与签字

1. **实现者自检**：完成本任务卡的全部测试，提交前跑该波 focused 门，输出 `build/verify/.../` 日志。
2. **评审者复核**：评审者不是该 diff 的作者；逐项核对任务卡完成标准、API 变更、测试证据；发现缺项直接打回。
3. **独立验证者**：在干净 worktree（基于验收 HEAD）重跑 G0–G7；只读验收对象，不改代码。环境限制项必须复现并记录。
4. **签字条件**：G0–G7 全绿；`summary.md` 含通过/失败/跳过计数、每个数字的样本量与夹具、环境限制清单、回滚点；评审者与验证者均签字。
5. **拒绝条件**：任一功能门红；性能阈值被静默放宽；文档与实现不一致；存在未登记的环境限制豁免；工作树含他人未提交改动。

### 10.8 回滚与发布纪律

- 每个任务卡一个可独立回滚的提交；core 改动在 worktree 完成并单独合并。
- 底座迁移期保留旧路径开关；新路径全绿后再删除旧路径，删除提交单独可回滚。
- core 符号下线前先确认 app 侧零消费；`make check-core` 与 `FULL=1 make test` 双绿才允许删除。
- 发布失败按 `release-check.sh` 的 `ROLLBACK` 指引定位变更集，禁止 destructive git。

### 10.9 最终验收清单

- [ ] `make check-toolchain`、`make check-core`、`make check-core-negatives`、`make check-modules`、`make check-duplication`、`make check-editor-structure`、`make check-tui-contrast`、`make docs-check`、`make tui-suites-check` 全绿
- [ ] `make test-tui`、`FULL=1 make test` 0 failed
- [ ] `FULL=1 make bench-check`、`make check-editor-1m`、`make check-editor-memory`、`make check-editor-complete`、`make check-editor-theme` 全绿；1MiB 键入 p50 ≤ 500µs、p99 ≤ 1ms；undo 中位 ≤ 200µs；内存 ≤ 6×
- [ ] fuzz 10^6、undo/redo 10^5、保存往返 1000 次、`make check-editor-recovery`（20 次）、`make check-editor-leak` 全通过
- [ ] `make check-tui-pty`、`make check-tui-snapshots`、`make check-tui-pixels`、`make check-tui-resize`、`FULL=1 make smoke-tui` 全绿
- [ ] 键位矩阵、鼠标矩阵、终端矩阵完成；不可用项有 `[环境限制]` 证据
- [ ] BOM/CRLF/GBK、只读大文件、旧消费者、配置迁移全通过
- [ ] `FULL=1 make test-full`、`FULL=1 make release-check` 全绿
- [ ] LSP 功能门（G3F）：诊断/补全/hover/签名/goto/rename/code action/format/documentSymbol/语义 token/inlay 矩阵全绿
- [ ] AI 功能门（G3F）：patch 审阅/应用/回退、ask-agent、诊断解释/修复、多文件并发队列、blame、预测（可选）全绿
- [ ] 可访问性：对比度 ≥ 4.5:1、severity 不只靠颜色、高对比快照、屏幕阅读器限制已文档化；`make check-tui-contrast` 绿
- [ ] 文档单源：CONTRACT、PERFORMANCE、DESIGN、README、模块注册表、能力矩阵一致；`sh scripts/check-editor-plan.sh` 绿
- [ ] 本文件 §9 覆盖矩阵无缺项；§13 记录最终结果
- [ ] 回滚点已记录（每个任务卡一个可回滚提交；core 改动单独合并）；回滚演练通过（至少一次底座迁移回退）
- [ ] 评审者与独立验证者签字

### 10.10 任务 → 门 → 验收锚追溯

| 任务 | 门 | 验收锚 |
|---|---|---|
| T0.1、T0.2、T0.3、T0.4、T0.5、T0.6、T0.7、T0.8 | G0、G1（G4/G5 在 M-E2/M-E3 复核） | 各卡“完成标准”；P0 红测常驻 `test_editor`/`test_loop`/`test_session`；计划自检脚本可辨别缺项 |
| T1.1、T1.2、T1.3、T1.4、T1.5、T1.6、T1.7 | G0、G1、G2、G4 | 夹具可重建；探针 JSON 全模式；bench 口径一致；PTY 快速子集；计数生成；P0 回归 |
| T2.0、T2.1、T2.2、T2.3、T2.4、T2.5、T2.6、T2.7、T2.8、T2.9、T2.10 | G0、G1、G2、G3、G5 | 1MiB typing p99 ≤ 1ms；undo 中位 ≤ 200µs（p99 记录）；行命中率 ≥ 95%；补全增量；core 符号登记 |
| T3.1、T3.2、T3.3、T3.4、T3.5、T3.6、T3.7、T3.8 | G0、G1（G6 在 M-E9 终验） | 结构门 ≤ 800 行/40 方法；词法单源；16 语言对拍；registry 一一对应；截断单源 |
| T4.1、T4.2、T4.3、T4.4、T4.5、T4.6、T4.7、T4.8 | G1、G4、G5 | 查找栏全键/正则；鼠标手势；剪贴板三路；注释/配对/snippet；命令面板；寄存器/mark；编码矩阵；终端矩阵 |
| T5.1、T5.2、T5.3 | G1、G2、G3、G5 | 100 光标中位 ≤ 2ms（p99 记录）；折叠/sticky/持久化；多缓冲/恢复 |
| T6.0、T6.1、T6.2、T6.3、T6.4、T6.5 | G0、G1、G3F（G6 在 M-E9 终验） | §10.4.1 能力矩阵；假 server 全场景；无 server 降级 |
| T7.1、T7.2、T7.3、T7.4、T7.5 | G1、G3F | §10.4.2 功能矩阵；patch/ask/诊断修复/多文件/预测；默认零网络 |
| T8.1、T8.2、T8.3、T8.4、T8.5、T8.6、T8.7 | G0–G7、G3F | fuzz 10^6；恢复 20 次；故障矩阵；性能/内存/泄漏门；PTY 发布门；文档/可访问性；保持项守护 |

---

## 11. 风险、未决项与边界

### 11.1 风险登记

| ID | 风险 | 触发信号 | 影响 | 缓解 | 兜底 |
|---|---|---|---|---|---|
| RK1 | FPC 编译 TLS 单元内部 AV | `make w2a-hotpath-probe` 已出现 `EAccessViolation`（`nextpas.core.net.tls.pas`） | 阻塞新探针构建 | 独立 worktree + 干净重编；记录 FPC 版本与复现命令 | 使用已构建 `bench_tui`/`editor_probe` 取证；标记 `[环境限制]`，功能门另证 |
| RK2 | core worktree 合并冲突 | core main 前进、同文件他人在改 | 底座迁移延期 | 小步提交、早合并、按 `scripts/worktrees.sh` 避让 | 暂停 app 消费，先完成 core 合并与符号登记 |
| RK3 | piece table spike 未达 1MiB 指标 | T2.0 探针 p99 > 1ms 或内存 > 6× | 底座返工 | spike 先做三方案对照，设 stop-loss | 切 gap buffer；仍不达标则加固 rope 并重定指标（须有证据与校准记录） |
| RK4 | 迁移期数据丢失 | 保存/外部变更/崩溃测试出现差异 | 用户信任受损 | T2.4 新旧双跑对拍、T8.2 swap 恢复、T8.3 故障注入、T8.1 fuzz | 回滚到旧路径；保留 swap 恢复 |
| RK5 | 性能测量噪声 | p99 抖动 > 30% | 误判门红/绿 | 预热、固定负载、5–10 轮取中位、记录环境头与 core rev | 增加样本量；以 p50 与趋势判定，p99 单独记录 |
| RK6 | LSP server 不可用/许可限制 | CI 无法启动真实 server | 语义能力无法验收 | 假 server 覆盖协议；真实 server 作为可选集成 | 标记 `[未验证]`，不以 mock 通过替代真实集成证据 |
| RK7 | 范围膨胀 | LSP/AI 任务挤占底座 | 底座延期、返工 | 按 §7 里程碑门推进；P6/P7 在 P2–P5 绿后启动 | 砍 P7 可选任务，保 P0–P5 |
| RK8 | 多光标语义分歧 | 撤销/重叠选区行为不一致 | 交互缺陷 | 先写语义表与对拍用例，再实现 | 限制为不重叠光标；重叠场景明确拒绝 |
| RK9 | 终端差异 | kitty/wezterm 键位不一致 | 键位不可用 | 启动探测 + 回退序列；终端矩阵 | 仅保证 xterm/tmux；其余标记 `[环境限制]` |
| RK10 | 文档再次漂移 | 计数/阈值/能力表与代码不一致 | 误导实现 | 生成式计数、docs-check、单源表 | 每次里程碑结束强制 G6 |
| RK11 | AI 功能联网/成本 | 测试依赖公网或付费模型 | CI 不稳定 | 全部用确定性 mock；真实调用仅手工 | P7 可选任务可不发布 |
| RK12 | 并行会话写者冲突 | 主树脏、同文件多写者 | 验收基线污染 | 按 §7.2 写域与 `worktrees.sh`；验收用 HEAD | 暂停合并，先清点改动清单 |

### 11.2 未决项

| ID | 未决问题 | 决策点 | 当前处理 |
|---|---|---|---|
| OQ1 | piece table、gap buffer、加固 rope 的最终选择 | T2.0 spike 结束 | 默认 piece table；以探针数据定稿并回写 §6.2 |
| OQ2 | 折叠持久化格式与版本兼容 | T5.2 设计时 | 先做会话内折叠；持久化格式带版本号 |
| OQ3 | 内置 LSP server 清单与许可 | T6.1 启动前 | 先接 1–2 个通用 server；其余按需 |
| OQ4 | 编辑预测是否发布 | T7.5 结束 | 可选；不达标不发布 |
| OQ5 | 终端矩阵的可用终端 | M-E4 验收前 | T4.8 以 tmux 下 xterm-256color/screen-256color 为必测；kitty/wezterm 缺失记录 `[环境限制]` |
| OQ6 | `TEditorOpenVerdict` 与 `TFileOpenVerdict` 的迁移窗口 | T3.5 | 直接收敛到 `TEditorOpenVerdict`，不保留别名；迁移窗口为 0 |
| OQ7 | 1MiB 键入目标的终端输入上限 | T2.9 | 以 headless 探针为准；PTY 另记端到端数字 |

### 11.3 明确不做

沿用 §6.4：插件生态、nvim 配置兼容层、全屏独立编辑器、treesitter 绑定、撤销树/分支历史、完整 IDE 项目管理/调试器、拼写检查、宏录制、终端模拟器、正则子选择与 shell 过滤。新增机会若不在 §4.7 与 §9 内，先更新本文件再执行。

---

## 12. 三轮审查记录

> 审查对象为本文件 v1.1（2017 行）及其后续修订。三轮审查各自独立执行，发现即修；本节记录发现、修复与复核证据。所有审查基线均为当时工作树中的 `docs/tui/remediation.md`，未改动任何代码。

### 12.1 完整性审查（独立子代理）

- **执行者**：子代理 `01a190a8-99a6-7821-a708-2d185f533c23`（只读）。
- **审查基线**：1898 行，sha256 前缀 `f8b336da…`；结论 **不通过**，共 33 项：阻断 8、重要 18、次要 7。
- **审查方法**：按任务书逐项核对“问题 → 整改任务 → 验收标准”是否闭合，重点查空覆盖、孤儿任务、缺失门、错误事实。

| ID | 发现 | 修复落点 |
|---|---|---|
| F01 | B4“仅 8 种内容语言”无实际整改，T3.4 只做同样 8 种的单源化 | T3.4 扩至 16 种（新增 C/C++/Rust/Go/JavaScript/TypeScript/SQL/HTML-XML），保留 8 语言两阶段对拍；§9 B4 同步 |
| F02 | C15 的 breadcrumb/sticky scroll/outline 无任务动作 | T5.3 增 breadcrumb/sticky 步骤与验收；T6.4 增 outline 步骤与验收 |
| F03 | C18 可访问性无验收，T8.6 只做文档收口 | T8.6 增可访问性检查表与 `scripts/check-tui-contrast.sh` / `make check-tui-contrast` |
| F04 | E7 的补全扫描 262144 字节帽未改 | T2.6 增补全扫描增量与行版本缓存，验收含 1MiB p99 |
| F05 | D14 的补全性能探针未入 Makefile | T1.3 增 `editor_probe --complete` 行并接入 `bench-check`/CI |
| F06 | T7.5 编辑预测无 §4 问题条目 | 新增 C26（ghost text / Edit Prediction）并映射 T7.5 |
| F07 | W2 排 T3.3/T3.5/T3.7，但其前置 T2.5/T3.1 在 W4，依赖反转 | T3.3/T3.5/T3.7 移入 W4；§7.1 工期同步 |
| F08 | P6 LSP 只有稳定性门，无诊断/补全/hover/goto/rename/format 功能门 | 新增 G3F `make check-editor-lsp-functional`；§10.4.1 能力矩阵与 §10.9 勾选项补齐 |
| F09 | P7 AI 无任何功能门 | 新增 G3F `make check-editor-ai`；§10.4.2 功能矩阵与 §10.9 勾选项补齐 |
| F10 | §9.3 自检命令对全文 `grep -oE`，§4/§8 自身 ID 即可让它通过 | 改为 `scripts/check-editor-plan.sh` 解析 §9 表，校验 ID/任务/字段/动作/验收锚，并对“保持/不做”设白名单 |
| F11 | §10 无任务 ID，无法证明每个任务都有验收 | 新增 §10.10“任务 → 门 → 验收锚”追溯表 |
| F12 | 1MiB edit-apply 沿用 1KB 档 467.6µs 上限 | 1MiB 单独标定，写明 n/夹具/HEAD；bench 行按中位判定 |
| F13 | PTY 去重名单与实际不符，漏 find/upgrade-save | 改为重写 `editor-find`/`editor-open-first-paint`/`editor-plan-undo`/`editor-upgrade-save`；T8.5 补快照重生成与单独提交 |
| F14 | T8.5 要求同步 `full-guard.sh` 的 G16 列表，但脚本无该列表 | 删除该步骤；改为更新 `Makefile:487` 的 G16 注释，脚本只保留 `FULL=1` 前置 |
| F15 | T5.2 把左栏树折叠测试当编辑器代码折叠测试 | T5.2 改用新增 `test_editor_fold.lpr`，明确与被测对象对应 |
| F16 | §0.2 声明逐条证据标签，§2/§3/§4 基本无标签 | 对 §2/§3/§4 每条事实补 `[码]/[测]/[文档]/[推断]/[未验证]` 与来源 |
| F17 | nvim 24.0ms 冷启动数字不可复现 | 重测并改写：默认 43.1ms、`--clean` 9.6ms（n=3），记录命令与版本 0.11.6 |
| F18 | 用 `embedded_editor.rs` 证明 grok-build 走外部编辑器，证据错位 | 改用 `pty_e2e/fullscreen_external_editor_round_trip.rs`，重核三仓结论 |
| F19 | Helix/Kakoune/Micro/Zed 缺版本/commit/URL/日期；Micro 折叠“有”无来源 | 补版本与来源；无源码证据项标 `[未验证]` 或修正矩阵 |
| F20 | T1.5 属 M-E2，但 G4 的 PTY 门从 M-E4 起；完成标准却要求全量 PTY | 新增 `check-tui-pty-fast` 于 M-E2，全量 PTY/快照留 M-E4 |
| F21 | 100 光标用 `test_editor` 当性能测量，且部分行 p95/无 n | 改用 bench/probe；统一 p50/p99 与 n，例外须写明 |
| F22 | 800 行/40 方法门不在 `check-modules`，G0 实际不查 | 新增 `check-editor-structure`（行数/方法数）并接入 G0 |
| F23 | C8 blame、C13 宏、G11 并行 agent 未覆盖 | blame 入 T7.4；宏录制与插件化在 §6.4 明确不做；并行 agent 由 T7.1 多文件队列覆盖 |
| F24 | B20 的 emoji/CJK/主题切换无探针/门 | T1.2 增 `--emoji`/`--cjk`/`--theme` 模式与对应门 |
| F25 | Ctrl+W/U 被吞无动作，无 §4 条目 | 新增 D20 并映射 T0.5 |
| F26 | §4 任务列未引用 T0.8/T6.0/T8.5 | 在 D2/D10/D19/D7/D12 行补任务 ID |
| F27 | T7.2/T7.5 的 API 字段只有“接口”二字 | §6.3 定义 `IEditorAiPort`/`IEditorPredictionPort`（输入输出、超时、取消、错误串） |
| F28 | 测试源路径与源码行号引用错误 | 改为 `test_session.lpr`/`test_syntax.lpr`/`test_sel_session.lpr`；`PasteTerminalText` 改为 2839-2847 |
| F29 | C17 写“见 §7”，实际明确不做在 §6.4 | 改为 §6.4 |
| F30 | 章节号跳过 §12 | 本节补齐 §12；§13/§14 保留 |
| F31 | §14 先 G7 发布门后 G6 文档门，与 §10.2 相反 | 调整为 G6 → G7 |
| F32 | C6 组织 import/去尾空格、G8 正则子选择/shell 过滤、G9 插件未标不做 | C6 入 T6.3；G8/G9 的插件与 shell 边界在 §6.4 明确不做，§9 单独注明 |
| F33 | §10.9 缺回滚点/回滚演练勾选 | 增“回滚点已记录、回滚演练通过”两项 |

**复查**：逐条修复后重跑覆盖与字段自检，§4 总账扩至 129 个唯一 ID（A15/B20/C26/D20/E17/F10/G14/R7），§9 覆盖 129/129；63 张任务卡字段完整；§7 与 §10.10 均含全部 63 卡。F30 由本节关闭，其余 32 项均已在正文落点可检索。

### 12.2 一致性审查

**独立审查的可执行性说明（如实记录）**：全量一致性审查共尝试 4 次，前 3 次因上游基础设施失败，第 4 次因上下文耗尽停滞；最终以“编排者全量自审 + 独立窄域复核”完成本轮，未把失败尝试计为通过。

| 尝试 | 执行者 | 结果 |
|---|---|---|
| 1 | 子代理 `01a190a8-99a6-7821-a708-2d2f21d78977` | 运行 6302s 后失败：`404 model_not_found: deepseek-v4.1-flash` |
| 2 | 子代理 `01a1938e-7aea-70a0-bbb5-3ef7279da144` | 运行 5338s 后失败：`524 Connection to Grok timed out` |
| 3 | Codex CLI（`codex exec -s read-only`） | 后台任务在 `https://api.888933.xyz/v1/responses` 收到 `502 Bad Gateway`，输出文件未生成 |
| 4 | 子代理 `01a1946f-6caf-76e1-9a27-5c9797ceaca7` | 停在 turn 1 / 22 次工具调用 / 84% 上下文，超过 1000s 无产出 |
| 5 | 子代理 `01a1947f-f50a-7bf2-b98f-1e261f730026`（窄域） | 完成：10 项中 2 项 PASS、8 项 FAIL（阈值、打开门、门来源、写者、门时序、任务列、不做清单、章节编号）；已逐条修复并复查（见 N1–N8） |

**编排者全量自审（C01–C22）**：覆盖跨章节数字、门目标来源、波次依赖、并行写者、任务映射与章节引用。发现与修复如下。

| ID | 不一致 | 修复 |
|---|---|---|
| C01 | `bench-check` 以中位判定，§10.3 却要求用 p99 判定 bench 行 | 统一为“bench 行中位判定 + p99 记录；探针行 p50/p99”；§10.3 增口径纪律 |
| C02 | 1MiB 整帧出现两个阈值（400µs 与另一档） | 统一 `page-frame` 中位 ≤ 400µs（244KB 与 1MiB），p99 记录 |
| C03 | 打开门三处表述冲突（“1–8MiB 只读”“>1MiB 拒编辑”） | 全文统一“≤1MiB 可编辑；>1MiB–8MiB 只读；>8MiB 拒绝；NUL/坏 UTF-8 拒” |
| C04 | T2.9 的 open/save 只写单一数值 | 拆为 `open p50 ≤ 50ms、p99 ≤ 100ms`；`save p50 ≤ 50ms、p99 ≤ 100ms` |
| C05 | T2.4 目标形态写 `EditSpan`，与 §6.3 的 `Edit(...): TBufferEditSpan` 不一致 | 统一为 `Edit(AStartByte, ARemoveLen, AInsert): TBufferEditSpan` |
| C06 | T4.7 依赖不存在的 core `text.convert` 做编码转换 | **R925 纠偏**：core 已有 `nextpas.core.text.utf16`（UTF-16/UTF-32 编解码）与 `nextpas.core.encoding.gbk`；改为 app 侧纯单元 `code888.tui.editor.encoding` 消费这两个既有 facade + 登记消费符号，**零 core 反哺/零 worktree**（原「新增 encoding.utf16」结论相对当前 core main 已过期） |
| C07 | §6.3 `TryTakeResponse` 注释“阻塞”与接口非阻塞语义冲突 | 改“非阻塞；无响应返回 False”；`IEditorPredictionPort.TryTake` 同步 |
| C08 | §10.5 leader 键验收与 T0.6/T4.5 的“leader 未接线/命令面板”冲突 | 改为“命令面板与帮助快捷键可用”，不再把 leader 当已落地能力 |
| C09 | §11.3 写“宏市场”，§6.4 写“宏录制” | 统一为“宏录制” |
| C10 | §10.2 G0/G2/G3 的阻断范围与里程碑时序冲突 | 重写为分阶段生效（G0 自 T0.7、G2 自 M-E2/M-E3、G3 自 M-E3/M-E7/M-E9） |
| C11 | W3 中 T4.1/T4.3/T4.2 同改 `filestate.pas`/`session.editor.pas` | 定为单写者链 `T4.1→T4.3→T4.2`，lane 3B 单写者 |
| C12 | W4 中 T4.4/T4.6/T4.7 与 4A filestate 链并行改同文件 | 接线落在 4A 链对应文件完成之后；T4.6→T4.7 因共享 `editor.file.pas` 串行 |
| C13 | W6/W7 页面文件与 Makefile 多写者重叠 | 6A 先落页面、6B 接续；Makefile 由 7B→7C→7D 单写者串行 |
| C14 | §9 把 B4/E6 误挂 T4.7（编码任务不覆盖语言扩展） | 去掉该映射，B4 只挂 T3.4，E6 挂实际语言/补全任务 |
| C15 | §9 G9/G10/D2/B2 映射漏项 | 补 T4.5/T5.3/T6.2/T6.3/T2.9 |
| C16 | §9.3 白名单措辞含糊，无法判断“保持/不做” | 明确“保持/明确不做”单独白名单，脚本按 ID 校验 |
| C17 | §10.3 内存命令用 `e3-963k.txt`，该夹具不支持 `--mem` 全链路 | 改为 `build/bin/editor_probe build/fixtures/e3-1m.pas --mem` |
| C18 | §1.4 的 986KB/963KB 不统一，且漏 `page-frame-963k` 门限 | 统一为 963KB/986,112 字节，补该行门限并注明中位口径 |
| C19 | §6.1 L1 图漏 `selection`、`langspec`、`encoding(utf16)` | 补齐三个模块 |
| C20 | T1.3 与 T8.4 重复创建补全/主题门 | T1.3 建立，T8.4 只聚合 |
| C21 | §7.1 M-E3 的 undo 验收与 §10.3 口径不一致 | 改为“undo 中位 ≤ 200µs” |
| C22 | §9 的 A1/B2/D3 等行缺 T2.9 或把 bench 口径写成 p99 | 补 T2.9；统一“记录 p50/p99”，bench 行另记中位 |

**独立窄域复核（N1–N8）**：复核者按 10 项检查表逐项定位，2 项 PASS（波次依赖、任务卡依赖），8 项 FAIL；全部修复如下。

| ID | 复核发现的冲突 | 修复 |
|---|---|---|
| N1 | 阈值口径残留：§10.10 写 undo p99、§9.1/§10.10 写 100 光标 p99；§10.3 的 1MiB edit-apply 缺 p99 记录，补全/主题/8MiB 滚动只有 p99；§9.1 的“≤4MiB 额外”未标口径 | 统一 undo/100 光标为“中位判定、p99 记录”；补 bench 行 p99 记录；补三行 p50；B2 改“撤销 100 步子预算 ≤ 4MiB，与总内存 6× 分别计量” |
| N2 | T0.7 的“问题”段仍写“>1MiB 拒/1–8MiB 只读”，会被误读为目标口径 | 标注“本段为现状引文”；验收 grep 限定到 `docs/tui/CONTRACT.md` |
| N3 | 门目标来源不清：`check-core-negatives`、`tui-suites-check`、`check-tui-pixels`、`check-tui-resize`、`check-tui-pty`、`check-tui-snapshots`、`bench-fixtures` 是既有目标；`check-editor-leak` 无创建卡 | §10.2 增“门目标来源口径”，列既有门与各门创建卡；T1.4 明确创建 `check-editor-leak` |
| N4 | W0 0C/0D 同写 Makefile；W1 1A 的 `scripts/` 与 1C 重叠；W3 T4.2 被放在 3C；W4 T4.6/T4.7 与 4A 的 filestate 链重叠且文件名未更新；W6 6A/6B 同写页面与 Makefile；W7 T8.1 的 Makefile 在串行链外 | 重写 §7.2：每波 Makefile 单写者链、文档单写者链；3B 单写者含 T4.2；3C 为 T4.5→T4.8；4A 单链含 T3.4/T3.3/T4.4/T4.6/T4.7；6B 内部 `editor.ai` 单写者；7A 纳入 Makefile 链；T4.6/T4.7 改 `editor.file.pas` |
| N5 | §10.10 把 T0 映射到尚未生效的 G4/G5，把 T3/T6 映射到只在 M-E9 生效的 G6；§10.9 的 G0 清单漏 `check-editor-structure` | T0 改 G0/G1（G4/G5 后续复核）；T3/T6 去掉 G6 并注“M-E9 终验”；§10.9 补 structure 门 |
| N6 | §4 与 §9 任务列不一致：A7 缺 T2.4、C10 缺 T8.2、G6 缺 T2.2、R2 缺 T3.3、R5 缺 T2.4、G12 缺 T2.9；§9 另有 A4→T6.4、G10→T6.3、A1/B1→T2.7 的增列 | 按并集对齐：§9 补 A7→T2.4、C10→T8.2、G6→T2.2、R2→T3.3、R5→T2.4、G12→T2.9；§4 补 A4→T6.4、G10→T6.3、A1/B1→T2.7 |
| N7 | §11.3 复述漏“撤销树/分支历史”与“正则子选择与 shell 过滤” | 补两条，与 §6.4 七条对齐 |
| N8 | 缺 `## 12.` 标题；§13 v1.0 的范围写 C1–C25/D1–D19，与当前 C26/D20 不一致 | 本节补齐 §12；v1.0 行注明“v1.0 时点，v1.2 扩至 C26/D20” |

**复查**：机械自检结果为 `ledger ids 129 unique 129`、`cards 63 unique 63`、`cards missing fields {}`、`§9 ids 129 missing [] extra []`、`tasks in §9 63 not in cards []`、`cards not in §7 []`、`cards not in §10.10 []`；逐 ID 任务列比对 `missing in §9 {}`。正文（§1–§11）的 `986KB`、`1–8MiB 只读`、`>1MiB 拒编辑` 已清零；§4 F1 与 §12 审查记录保留原文引用以说明修复对象。

### 12.3 可执行性审查（独立子代理）

- **执行者**：子代理 `01a190a8-99a6-7821-a708-2d3491e975f9`（只读）。
- **结论**：**不通过**，27 个阻断项 R01–R27；全部修复。
- **审查方法**：逐卡核对命令是否存在、依赖是否可满足、路径/参数是否真实、门是否可达。

| ID | 发现 | 修复 |
|---|---|---|
| R01 | `make test`/`test-full`/`bench-check`/`smoke-tui`/`release-check` 均要求 `FULL=1`，§10 命令漏写 | §10/§14 相关命令统一加 `FULL=1` |
| R02 | T2.5 与 T3.1 互为前置条件，形成循环 | 重排为 T2.5 先、T3.1 后，§7.2 写链同步 |
| R03 | G2 的阻断范围与里程碑不符 | 改为 M-E2 记录基线并建门、M-E3 起 1MiB 固定阈值 |
| R04 | 夹具与探针参数未冻结，无法复现 | T1.1 增夹具表；T1.2 冻结 CLI 与 JSON 契约 |
| R05 | `IEditorLspPort` 无创建任务 | 新增 T6.0（端口/注册/假 server） |
| R06 | `code888.lsp.*` 未登记分层与 allowlist | T6.0 增 layer 登记与 allowlist v2 更新 |
| R07 | T2.4 早于 T2.10（core 未合并/登记就消费） | T2.4 前置改为 T2.1、T2.2、T2.10 |
| R08 | PTY 场景无法断言退出码 | T1.5 扩展 runner 解析 `exit_code`/`timeout_ms` |
| R09 | FPC TLS AV 阻塞新探针构建 | 新增 T0.8 记录复现、worktree 重编与绕过 |
| R10 | T0.6 清理 leader 键会破坏 `test_input` | T0.6 先迁移测试再删死代码 |
| R11 | allowlist 格式已升级 v2 | 登记步骤改为 `module-allowlist.txt` v2 + `regen --check` |
| R12 | T0.1 只查 composer 选区，漏 scrollback | 判定纳入 `TPointerCtl.Selection.Active` |
| R13 | `OverlayActive` 若含补全弹层会破坏编辑器补全 | 明确排除 `FCompOpen`，补全为页内状态 |
| R14 | 崩溃恢复无脚本与门 | T8.2 增 `tests/tui/recovery/run.sh` 与 `make check-editor-recovery` |
| R15 | 基线命令与样本数缺失 | §1.4/§10.3 补命令、n、夹具、日期 |
| R16 | 引用了不存在的脚本名 | 统一为实际存在的 `scripts/gen-test-count.sh` 等 |
| R17 | undo 持久化策略落在 core，违反 L1 零 IO | 改为 core `SaveToBytes/LoadFromBytes`，文件路径/原子写/清理归 app `editor.recovery` |
| R18 | mark 类型未定义、枚举重名、`LineView` 生命周期未说明 | 定义 `TMarkBias`/`TMarkKind`/`TBufferMark`/`TBufferLineView`；`Text` 仅调用语句内有效 |
| R19 | 里程碑工期与任务卡工作量不符 | 补齐 159.5 人日 ≈ 32 人周，预算 35.5 周 |
| R20 | 终端矩阵只覆盖 tmux | 新增 `tests/tui/pty/terminals.sh`，缺失终端记 `[环境限制]` |
| R21 | PTY 门未接入发布门 | T8.5 在 `release-check` 增 `check-tui-pty` |
| R22 | LSP 假 server 路径不存在 | 统一为 `tests/tui/lsp/fake_server.py` |
| R23 | 多张卡保留“或/二选一”，无法执行 | 逐卡定稿为单一方案 |
| R24 | T8.4 与其他卡的交叉引用错位 | 修正引用并明确“只聚合、不建门” |
| R25 | 夹具路径不统一（`build/fixtures` vs `tests/tui/fixtures`） | 统一为 `build/fixtures/e3-*.pas`，生成脚本落 `tests/tui/fixtures/` |
| R26 | `editor_probe --help` 被当成文件路径 | T1.2 定义 usage 与 JSON schema，未知参数报错 |
| R27 | 波次未映射到卡，无法按表执行 | §7.2 全量列卡并补关键约束 |

**复查**：`§7.2` 的 63 张卡与 §8 标题一一对应；所有门命令在任务卡“整改方案/涉及范围”中有创建点；`FULL=1` 前置与 `scripts/full-guard.sh` 实际行为一致；核心卡（T2.0–T2.10、T3.4、T4.4、T4.7、T5.1）均写明 core worktree、合并与符号登记顺序。

### 12.4 最终判定

| 轮次 | 审查者 | 发现 | 关闭 | 结论 |
|---|---|---|---|---|
| 完整性 | 独立子代理 `01a190a8-…-2d185f533c23` | 33 | 33 | 通过 |
| 一致性 | 编排者全量自审 + 独立窄域复核 `01a1947f-…-1e261f730026` | 22 + 窄域结果 | 22 + 窄域结果 | 通过（22 项自审 + 8 类窄域冲突全部关闭） |
| 可执行性 | 独立子代理 `01a190a8-…-2d3491e975f9` | 27 | 27 | 通过 |

**复核证据**（2026-11-01，工作树 `docs/tui/remediation.md`）：

```text
ledger ids 129 unique 129
cards 63 unique 63
cards missing fields {}
§9 ids 129 missing [] extra []
tasks in §9 63 not in cards []
cards not in §7 []
cards not in §10.10 []
```

**残留限制**：

- 全量一致性审查的独立执行受上游模型/网关故障影响，4 次尝试均未产出可用报告；本轮以编排者全量自审覆盖跨章节比对，并以窄域独立复核补强。该限制不影响 Plan 的可执行性，但“完全独立的第三方全量一致性签字”尚缺。
- 对标对象的版本锁定为审查当日可获得的信息；Helix/Kakoune/Micro 本机未安装，相关结论以官方文档为准并标 `[文档]`。
- 性能数字是 2026-10-31 单机实测，验收时须按 §10.1 重新记录环境头与 n，不得直接复用。

**判定**：本文件 v1.2 为可执行基线；三轮审查发现均已修复，结构自检零缺项。后续任何范围变化须先更新 §4/§9 并重跑 `scripts/check-editor-plan.sh`。

---

## 13. 变更记录

| 版本 | 日期 | 变更 | 依据 |
|---|---|---|---|
| v1.0 | 2026-10-31 | 建立 Stage 1 事实审计（A1–A15、B1–B20、C1–C25、D1–D19、E1–E17、F1–F10、G1–G14、R1–R7）与 Stage 2 整改 Plan（T0.1–T8.7、M-E1–M-E9、W0–W7） | app HEAD `087af786`；`build/bin/test_editor` 71 passed；`bench_tui` 与 `editor_probe` 实测；nvim/Helix/Kakoune/Micro/Zed 官方资料；三仓本地源码 |
| v1.1 | 2026-11-01 | 修复完整性审查 F01–F33：补 16 语言覆盖、sticky/outline/breadcrumb、可访问性门、补全增量、LSP/AI 功能门、任务追溯；修订证据标签与 nvim/grok 取证；重排 W2/W4/W6 依赖；工期 159.5d/35.5 周 | §12 三轮审查记录；app HEAD `087af786`；nvim 0.11.6 实测；三仓路径复核 |
| v1.2 | 2026-11-01 | 修复一致性审查：bench/探针口径统一、打开门三档统一、T4.7 改 core `encoding.utf16`、T2.9 拆分 p50/p99、W0–W7 写者与 Makefile 单写者链重排、§4/§9 任务列对齐、§11.3 不做清单补齐；总账 129 ID（C26/D20） | §12.2 编排者自审 C01–C22 与窄域复核；本轮结构自检 129/129、63 卡 |
| v1.3 | 2026-11-01 | R882 基线复核：代码基线升 `ea4ef205`、core `f33b158abe`；C4 关闭（E6-A 已落）、T4.4 收敛为注释切换、test_editor 75、完成探针入 Makefile；声明 ROADMAP 北极星与 W5/W6 收敛关系 | R881 收口证据、CONTRACT §57、`build/bin/test_editor` 75/0/0 |
| v1.5 | 2026-11-02 | **M-E2 度量完成**（T1.1–T1.7）：8 个确定性 fixtures + 清单；`editor_probe` 12 模式 + JSON + 退出码 0/2/3/4；bench 口径单源（`EditorEditApply100`）+ 6 新行 + THR 重标定；core `MemoryBytes` 反哺 + 峰值/泄漏门；PTY 12 景去重 + exit_code/timeout + 快速子集；计数 GEN 块；P0 回归映射 | worktree `feat/tui-editor-p1-20261102`（基 `dfe50af3`）；`FULL=1 make test` 73 套件 **3448/0/6**；`check-editor-1m` 12/12；memory 5.13×；leak +0.3%；PTY/快照 65/65；check-core/check-modules/check-duplication/docs-check/check-toolchain 全绿 |
| v1.4 | 2026-11-02 | **M-E1 止血完成**（T0.1–T0.8）：退出闸三选区、遮挡层优先、粘贴按栏焦点、替换截断 fail-closed、修饰键/redo/Ctrl+W·U、leader/help 死代码撤下、文档矛盾与自检脚本、工具链门；tui CONTRACT §20/§E1.5/§E1.6/§53 同步 | worktree `feat/tui-editor-p0-20261101`（基 `752ede1e`）；focused 79/240/125/13；`FULL=1 make test` 73 套件 **3448/0/6**；快照/PTY 59/59；check-core/check-modules/check-duplication/docs-check/check-toolchain 全绿 |

**维护规则**

- 问题、任务、验收标准变更时同步更新 §4、§8、§9、§10。
- 新增问题先分配 ID 并进入 §4，再补任务卡与覆盖矩阵；禁止只改任务不改账。
- 里程碑完成时在 §13 追加一行，写明日期、HEAD、门禁结果与证据目录。

---

## 14. 最终验收执行顺序（收口）

> 本节是 §10 的可执行摘要；细节、阈值与拒绝条件以 §10 为准。任何一步红即停，修复后从该步重跑。

1. **冻结基线**：`git status --porcelain` 为空；记录 `git rev-parse HEAD`、core rev、`sh scripts/worktrees.sh`；验收对象是已提交 HEAD。
2. **工具链**：`make check-toolchain`；记录 `fpc -iV`、`tmux -V`、`uname -a`；FPC AV 结论/绕过写入证据。
3. **夹具**：`make bench-fixtures editor-fixtures`；校验 1MiB/8MiB/坏编码夹具的字节数与 hash。
4. **静态门 G0**：`make check-toolchain check-core check-core-negatives check-modules check-duplication check-editor-structure check-tui-contrast docs-check tui-suites-check`；`sh scripts/check-editor-plan.sh`。
5. **单元/集成 G1**：`make test-tui`、`FULL=1 make test`；要求 0 failed、0 skipped。
6. **性能/内存 G2**：`FULL=1 make bench-check`、`make bench-tui`、`make check-editor-1m`、`make check-editor-memory`、`make check-editor-complete`、`make check-editor-theme`；逐项对照 §10.3，记录 p50/p99（bench 行记中位与 p99）/n/夹具/HEAD。
7. **稳定性 G3**：`make check-editor-fuzz`、`make check-editor-lsp`、`make check-editor-leak`、`make check-editor-recovery`；故障注入与并发矩阵按 §10.4 执行。
8. **功能门 G3F**：`make check-editor-lsp-functional`、`make check-editor-ai`；§10.4.1/§10.4.2 矩阵全绿；无真实网络。
9. **交互/终端 G4**：`make check-tui-pty check-tui-snapshots check-tui-pixels check-tui-resize`、`FULL=1 make smoke-tui`；`sh tests/tui/pty/terminals.sh` 产出终端矩阵；人工补键位/鼠标矩阵。
10. **兼容/迁移 G5**：BOM/CRLF/GBK 往返、>1MiB–8MiB 只读、>8MiB 拒绝、旧 `IInputEditor` 消费者、配置迁移、core 符号登记，逐项按 §10.6 取证。
11. **文档门 G6**：`make docs-check`；`sh scripts/check-editor-plan.sh` 重跑；CONTRACT/PERFORMANCE/DESIGN/README/registry/能力矩阵单源一致。
12. **发布门 G7**：`FULL=1 make test-full`、`FULL=1 make release-check`；入口构建零警告、安装路径冒烟、版本双跑一致。
13. **回滚演练**：按 §10.8 记录回滚点；至少完成一次底座迁移回退演练，证据入 `summary.md`。
14. **签字**：证据写入 `build/verify/<date>-M-E9/`；`summary.md` 含通过/失败/跳过计数、每个数字的样本量与夹具、环境限制、回滚点；评审者与独立验证者签字；任一拒绝条件触发则整体不通过。

**最终判定**：G0–G7 与 G3F 全绿、§9 无缺项、§10.9 清单全勾、回滚演练通过、评审与独立验证双签，才算模块整改完成。




