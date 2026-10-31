# E5 — 编辑器智能层（补全 / 提示 / 光标与选区）

> 状态：**已落地（2026-10-30，R877）**。执行入口：`docs/plans/ROADMAP.md`；
> 契约见 `docs/tui/CONTRACT.md` §53；实测见本文 §5。
> 范围：M13 TUI 编辑器（右栏编辑页）的编辑智能面。渲染/高亮/键路基础见
> `docs/tui/CONTRACT.md` §E1.5/§52、`docs/tui/PERFORMANCE.md` §4.4。
>
> 后续：E6-A（2026-10-31，R881）已按 D3 预留接入第三来源 `eckSnippet`
> （片段模板），并同批落地自动括号配对；实现、不变量与边界见 CONTRACT §57。

## 0. 需求

用户要求编辑器达到旗舰标准：除高性能渲染/高亮外，还要有自动完成、提示、
选择与光标处理等完整编辑组件。E5 只补**编辑智能层**，不改渲染热路径。

## 1. 三仓对照（关键设计 · 强制）

| 仓 | 实现 | 借鉴 / 拒绝 |
|----|------|-------------|
| `~/projects/codex` | `codex-rs/tui/src/bottom_pane/chat_composer/popup_state.rs`：单活跃 popup + `DismissedToken`（query/token/occurrence 三元稳定身份，字节位移后仍能识别同一 token） | **借鉴**：单活跃弹层；Esc 关闭后按 token 文本抑制自动重开（本仓不做 occurrence 计数，用 token 文本 + 世代即可满足编辑器场景）。**拒绝**：多数据源枚举（编辑器当前只有 buffer/keyword 源，后续 LSP 再扩） |
| `~/projects/opencode` | `packages/tui/src/component/prompt/autocomplete.tsx`：fuzzysort 模糊匹配、`moveSelection`/`reconcileSelectionWindow`/`revealSelectionOffset`、弹层锚定输入框、`dismissedValue` | **借鉴**：模糊匹配 + 选中项窗口跟随 + 锚定 caret；**拒绝**：异步资源/网络候选（编辑页零 IO） |
| `~/projects/grok-build` | `crates/codegen/xai-grok-pager/src/views/completion_dropdown.rs`：`MAX_VISIBLE_ROWS=6`、选中项居中偏移、标签列 + 描述列、超行滚动条；`suggestion_controller`：`replace_range`/`token_text` 精确替换 + generation 栅栏 | **借鉴**：固定可见行数 + 选中项不出窗 + 标签/描述两列 + 显式替换区间 + 世代栅栏；**拒绝**：异步 AI 建议/ghost text（编辑器本刀不做网络） |

## 2. 决策

- **D1 单一弹层**：编辑页同一时刻只有一个补全弹层；查找栏打开即关闭弹层；
  弹层与页内查找/保存/关闭键互斥。
- **D2 触发**：`Ctrl+Space` 手动开；标识符前缀 ≥2 字符时自动开（可用
  `CODE888_TUI_EDIT_COMPLETE_AUTO=0` 关闭）。Esc 关闭后以「token 文本」抑制
  自动重开，直到 token 变化或再次 `Ctrl+Space`。
- **D3 候选源**：Pascal 关键字表 + 当前缓冲区词（标识符）。本刀不接 LSP；
  `TEditorCompletionEntry` 预留 `Kind`，后续加 LSP/snippet 源不改 UI 契约。
- **D4 扫描界**：候选扫描以 caret 为中心、最多 `262144` 字节并向行边界对齐；
  条目上限 200。弹层打开时建一次源快照，后续输入只在快照内过滤；退格导致
  前缀变短时重扫一次。缓冲扫描只收**前缀命中**（`ScorePrefixSpan`：大小写
  敏感前缀 > 不敏感前缀）；子序列模糊只留给关键字表与快照过滤
  （`EditorCompletionScore`）——256 KiB 窗口逐词跑模糊会让自动开面超预算。
  去重集合 4096 槽（半载 2048）；表满后按「已见」丢弃（`WordSetAddSpan` →
  False），宁可少收新词，也不让重复词把待排序集合撑到万级。
- **D5 替换区间**：`TEditorCompletionToken` 记录 `[Start, Start+Len)` 字节区间
  （grok `replace_range` 同形）；接受候选用 `ReplaceContent` 整文替换 +
  单撤销步，caret 落在插入文本末尾。
- **D6 键路**：弹层开时 `↑/↓`、`Ctrl+N/P` 移动；`Tab`/`Enter` 接受；`Esc` 只关
  弹层；`PgUp/PgDn` 按页移动；其余可打印字符/退格照常进 buffer 后刷新过滤；
  `←/→/Home/End` 先关弹层再移动。
- **D7 渲染**：弹层锚定 caret 下方，空间不足翻到上方；宽 ≤60 且不越右栏；
  可见行 ≤8；`ModalListTop` 保证选中项不出窗；标签列 + 右侧 detail 列；
  无候选自动关闭（不画空框）。
- **D8 提示**：页脚优先级 = 行文 > 保存成功 > 补全键提示（弹层开）> 参数提示
  （caret 在 `Name(` 内且本文件能解析到 `procedure/function Name(...)`）>
  撤销提示 > 空闲提示。参数提示由纯函数解析声明，不做类型检查/LSP。
- **D9 光标/选区**：补 `Ctrl+Home/End`（文档首/尾）与 `Ctrl+Shift+Home/End`
  （扩选到文档首/尾）；词移动/词删/词选沿用 core `IInputEditor` 既有能力
  （`Ctrl+←/→`、`Ctrl+Shift+←/→`、`Ctrl+Backspace/Delete`），本刀只补门测。

## 3. 模块增量

新增 feature 纯单元 `code888.tui.editor.complete`（零 IO / 零线程）：

```pascal
TEditorCompletionKind = (eckKeyword, eckBuffer);
TEditorCompletionEntry = record Text, Detail: string; Kind: ...; end;
TEditorCompletionToken = record Active: Boolean; Start, Len: Integer; end;

EditorCompletionTokenAt(AText, ACaret): TEditorCompletionToken
EditorCompletionScore(ACandidate, APrefix): Integer      // 前缀 > CI 前缀 > 子序列
                                                         // 缓冲扫描用 ScorePrefixSpan（只认前缀）
EditorCompletionCollect(AText, APrefix, ACaret, AMax, out AEntries)
EditorCompletionFilter(ASource, APrefix, AMax, out AEntries)
EditorCompletionApply(AText, AToken, AEntry, out ANewText, ANewCaret): Boolean
EditorSignatureContext(AText, ACaret, out AName, out AParamIndex): Boolean
EditorSignatureParams(AText, AName): string
EditorSignatureFormat(AName, AParams, AParamIndex): string
```

编辑页 `code888.tui.session.editor` 增量：弹层状态（开/选中/源快照/token/
抑制 token/最近绘制矩形）+ 键路 + 渲染 + 页脚参数提示；状态不进 reducer。

## 4. 波次与验收

| 波次 | 内容 | 验收 |
|------|------|------|
| E5-T1 | 纯单元：token/评分/收集/过滤/写出/参数提示 | `test_editor` 纯面用例全绿（token 边界、CI/模糊排序、替换区间、声明解析、参数序号） |
| E5-T2 | 弹层状态 + 键路 + 渲染 + 鼠标 | 页级用例：Ctrl+Space 开、输入过滤、↑↓/PgUp/PgDn、Tab/Enter 接受、Esc 关且抑制、左/右关、鼠标点选；渲染帧含弹层且不越界 |
| E5-T3 | 光标/选区补全 + 页脚提示 | Ctrl+Home/End、Ctrl+Shift+Home/End、词移动/词选/词删门测；参数提示页脚出现/消失 |
| E5-T4 | 文档与门禁 | ROADMAP/CONTRACT/user-guide/allowlist/CHANGELOG 同步；`check-modules`/`check-duplication`/`docs-check`/`FULL=1 make test` 绿；报告通过/失败/跳过数 |

### 4.1 落地证据（R877）

- 纯单元腿 `editor completion pure (E5)`：token 边界、前缀/CI/模糊排序、去重、
  快照过滤、替换区间、声明解析、参数序号。
- 页级腿 `editor completion page (E5)`：Ctrl+Space 开、输入过滤、↑↓/PgUp/PgDn、
  Tab/Enter 接受（单撤销步）、Esc 关且抑制重开、←/→ 关、滚轮/点选/点外关闭、
  弹层渲染与不越界。
- 光标/选区腿 `filestate word motions (E5)`：Ctrl+←/→、Ctrl+Shift+←/→、
  Ctrl+Backspace/Delete、只读降级；`Ctrl+Home/End` 与扩选在既有页级腿。
- `test_editor` 全量 **71 passed / 0 failed / 0 skipped**。
- 探针经 `make e5t4-completion-probe` 编译（与 E3 探针同口径：
  `$(FPC_FLAGS)` + `CODE888_SRC_ALL` 闭包），`build/bin/e5t4_completion_perf_probe`
  → `VERDICT: PASS`（数据见 §5）。变基 main `bf8ba4bb` 后复跑：自动打开
  p50 **1332 µs**、过滤 **119 µs**、关闭键路 **0 µs**，仍 PASS。
- 变基后全量门：`FULL=1 make test` **72 套件 3406 passed / 0 failed / 6 skipped**；
  `check-modules` edges=2800 全登记；`check-duplication` / `docs-check` 绿；
  `check-tui-snapshots` / `check-tui-pty` 各 **59/59**。

## 5. 性能预算与实测

- 弹层关闭时：键路零新增扫描（仅一次 token 判定 O(前缀长)），不改变
  type-latency 基线。
- 自动打开：扫描 ≤256 KiB，目标 ≤1.5 ms；条目上限 200，排序 O(n log n)。
- 过滤：只在源快照内评分，目标 ≤0.3 ms（200 条）。

探针 `probes/e5t4_completion_perf_probe.lpr`：夹具 262144 字节、caret 居中、
前缀 `pr`、64 个循环词在 8700 行内重复（重复词远多于新词的最坏面）；预热 20
轮后取 200 轮。

| 面 | p50 | p90 | p99 | 预算 |
|---|---|---|---|---|
| 自动打开（256 KiB，68 候选） | 1.36–1.38 ms | 1.44 ms | 1.5–1.7 ms | ≤1.5 ms（门禁 p50） |
| 过滤（200 条快照） | 123 µs | 133–147 µs | 153–179 µs | ≤300 µs（门禁 p50） |
| 弹层关闭键路 | 0 µs | 0 µs | 0–16 µs | ≤10 µs（门禁 p50） |
| 手动开面（空前缀，仅报告） | 2.9 ms | 3.0 ms | 3.4 ms | — |
| 裸扫描地板（仅报告） | 0.9 ms | 0.94 ms | 1.0 ms | — |

门禁取 p50：本机可抢占（后台构建与其他会话共用 CPU），200 样本的 p99 实际取
第 2 慢样本，量到的是调度停顿而不是代码成本（同一二进制 p99 波动
1415–2488 µs，min 稳定 1188–1331 µs）。裸扫描 0.9 ms 占 p50 约 65%；余下是
逐词前缀判定 + 去重。

## 6. 非目标

- LSP/语义补全、签名类型检查、多光标、折叠、项目级符号索引。
- ghost text / AI 建议（需网络与 generation 栅栏，另立波次）。
- 弹层内文档注释/预览（后续可复用 `Detail` 扩展）。

## 7. 风险

- 自动弹层可能干扰连续输入：Esc 抑制 + `CODE888_TUI_EDIT_COMPLETE_AUTO=0`
  双保险；候选为空立即关闭。
- 大文件扫描：窗口 + 条目上限封顶；退格重扫只在弹层已开时发生。
- 参数提示误判：只在能解析到本文件声明时显示；无声明不显示，不猜测。
