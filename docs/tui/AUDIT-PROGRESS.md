# 代码编辑器逐层/逐单元/逐文件审计进度（100% 覆盖台账）

> 目标：模块化 / 性能 / 高级感 / 复用度 / 稳定性 / 完整性。
> 分层依据：`src/*.pas` 的真实 `uses` 依赖拓扑（scripts 实测，非记忆）；
> 全集：`src/code888.tui.editor*.pas` + `code888.tui.session.editor.pas`
> + `code888.tui.lsp.bridge.pas` = **37 个单元，L0–L10，零循环依赖**。
> 每个文件必须：读全文/定位上下文 → 查框架内可复用能力 → 判定问题 →
> 有则修复并验证（门测/全门/负控）→ 标记完成，才进入下一个文件。

- 起点 main: `040a2136`（2026-11-09）
- 工作分支: `feat/tui-editor-t32-20261108`（短命，每刀即合）
- 覆盖: **9 / 37**（完成 L0 #1–#9，继续 #10）
- 跨层待办（不提前动别层文件，按序到该单元时处理）：**L2 #26 `code888.tui.lsp.bridge.pas` 824 行 >800，是唯一仍未纳入结构门的超限单元**（#2 已补 complete/find/session.editor 三个）。
- 状态标记: `[ ]` 未审 / `[~]` 审中 / `[x]` 已审（含结论与证据） / `[!]` 已修

## 分层总表

| 层 | 单元数 | 累计 | 状态 |
|---|---:|---:|---|
| L0 纯叶（无内部依赖） | 15 | 15 | 进行中 |
| L1 | 5 | 20 | 未开始 |
| L2 | 6 | 26 | 未开始 |
| L3 | 4 | 30 | 未开始 |
| L4 | 1 | 31 | 未开始 |
| L5 | 1 | 32 | 未开始 |
| L6 | 1 | 33 | 未开始 |
| L7 | 1 | 34 | 未开始 |
| L8 | 1 | 35 | 未开始 |
| L9 | 1 | 36 | 未开始 |
| L10 | 1 | 37 | 未开始 |

## L0（15 个，按文件名排序逐个审）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 1 | `code888.tui.editor.ai.context.pas` | [x][!] | L0 纯叶；被 commands/loop 依赖，字面量单源、无框架重复。148 行/无类/10 函数，空选区·超限·非法动作·结果帽 fail-soft 完整，8 腿门测 + 真 PTY/端到端覆盖。**修**：注释「截断反引号序列」与实现「降级 ~~~ 并打断 ~~~」不符，订正；门测补「多个 `~~~` 全部打断」「纯 ``` 快路径」不变量。验证 `test_editor_ai_context` 8/8、单单元编译通过 |
| 2 | `code888.tui.editor.complete.pas` | [x][!] | 1347 行 L0 纯内核；`TCompletionIndex` 增量索引、评分/排序/过滤/接受区间/参数提示集中单源，`IsWordBoundary` 已复用 `tui.lex`；core `AsciiLowerChar` 走批量封装，改用它反而给逐字符热路径加依赖边，判定不换。**发现真缺口**：1347 行与 `find.pas`(895) 均 >800 却完全未被结构门覆盖。按「不机械重构、整体最佳形态」：不拆（拆会把补全+提示一个契约拆两处），改为纳入结构门 FROZEN 只许减档（1347L/6M、895L/0M）。验证：结构门正控 12 严格 + 3 冻结全绿；负控往 complete 加 1 行精确红 1348>1347 → 还原绿 |
| 3 | `code888.tui.editor.diagnostics.pas` | [x][!] | 625→627 行 L0 纯叶；被 problems/actions/session.lsp/editor 等 7 单元消费；零 code888 依赖。头注释旧称 layer 4，订正为真实拓扑 L0。**复用**：`JsonText` 与 requests/codec 的 `ViewStr` 同形但各是纯叶私有 3 行 helper，合并会破坏零依赖分层，判定不合并。**修 3 处**：① 稳定性 bug —— `Integer(AsInt)` 把 Int64 坐标回绕（`2^32→0`），超大 LSP 行号静默落到第 0 行；加 `ClampLspCoord` 饱和钳到 `[0, High(Integer)]` 再交给既有 `EditorDiagnosticByteOfPosition` 钳到 EOF。② 性能 —— 复用 core 官方 `ArrayFirst/ArrayNext` 游标（core 注释明确 `ArrayGet(I)` 是 O(n²)）；实测 4096 条 publish 5231→1391 ms/50 次、1000 条 12.70→7.56 ms/次。③ 去掉 13 处 `ObjectHas`+`ObjectGet` 双查（core 无效哨兵 fail-soft 已实测），并对缺字段/null 用 `IsValid` 精确区分。证据：红测 `expected 18 actual 0` → 绿；`test-diagnostics` 8/8、依赖面 `test-problems` 4/4、`test-lsp-functional` 8/8、`test-lsp-reference-state` 8/8、`test_editor` 106/106；两组负控精确红（退化成 ArrayGet 性能回退 378→534ms；去钳制精确红）→ 还原绿；docs 计数 3857→3858 同步、`docs-check` 绿、结构门绿 |
| 4 | `code888.tui.editor.encoding.pas` | [x][!] | 325→333 行 L0 纯叶；被 doc/runtimeport 消费；BOM/EOL 已复用 `shared.text`，编解码复用 core `utf16`/`gbk`/`utf8` facade（零重复解析器），门测含检测矩阵/双向 byte-exact round-trip/fail-soft/1MiB。**修稳定性真缺陷**：`feLatin1` 编码分支手写 UTF-8 解析未校验续字节，探针实测 `#$C2'A'` 静默编成 `0x81`、overlong `#$C0#$80` 编成 NUL，且都 `AOk=True`（伪装成功，违反本单元「失败不伪装成功/不静默丢字」契约）。复用 core 单源 `TryUtf8Strict` 做整体合法性前置校验，保留既有 O(n) 写出循环，零新解析逻辑。证据：红测 105/1（精确 `latin1 malformed continuation fails`）→ 绿 106/106；负控删 guard 精确红 → 还原绿；影响面 test-diagnostics 8/8、test-problems 4/4、test-lsp-functional 8/8、结构门/docs/diff/计数门全绿；1MiB 腿 226ms 无回退 |
| 5 | `code888.tui.editor.findbar.pas` | [x][!] | 663→673 行 L0 纯叶（record 模型，零 code888 依赖）；单行编辑 100% 复用 core `TLineEdit`，命中扫描/栏文格式单源在 `editor.find`（`check-duplication` 门禁），无重复实现；被 session.editor 消费，门测在 test_editor.lpr（历史/键路/标志/选区/粘贴/goto）。**修逐键热路径性能缺陷**：`HandleKey` 的 Ctrl 段无条件置 `Changed=True/Research=True`，探针实测 Ctrl+←/→/Home/End 纯光标移动却让宿主 `ResearchFind()` 对 1MiB 整篇重扫（普通方向键正确为 False）。统一为与 ⑥ 普通段同一「旧文本≠新文本」判据 + 同样的 note/history 收敛，零新机制。证据：红测 105/1（精确 `ctrl+left is pure caret move`）→ 绿 106/106；探针修复后 4 类 Ctrl 移动全 `changed=FALSE research=FALSE`；负控恢复旧写法精确红 → 还原绿；结构门/docs/diff 全绿 |
| 6 | `code888.tui.editor.highlight.pas` | [x][!] | 394 行 L0 纯叶；被 config/loop/syntax/settings/render/document 消费；16 语言高亮器全复用 core 现货 + 表驱动 `NewLangSpecHighlighter`（零第二套上色），文档升级复用 `TSyntaxDoc`/`IHighlighter`，`ApplySpan` 语义同形于 core `NotifySyntaxRange`。探针核验队列满 8 同 path latest-wins、`EditorLogicalLineCount(-5,true)=0`、tail 判据均正确，**代码无缺陷**。**修**：头注释仍写「一期 6 语言」与实现（16 语言全接线）不符，订正；门测补「满队列同 path 原位覆盖、其它 path 不动」不变量（写断言时两次假设错被门测挡下，最终按真实队列内容钉死）。证据：`test_editor` 106/106；负控跳过覆盖分支精确红（`same path latest-wins expected 1 actual 2`）→ 还原绿；结构门/docs 绿。**跨层发现**：`tui.lsp.bridge.pas`(824L) 未纳结构门，记账到 L2 #26 |
| 7 | `code888.tui.editor.lsp.pas` | [x] | 188 行纯契约叶（零 uses）；`IEditorLspPort` 唯一端口定义，被 8 个 src 单元 + 12 个门测引用，全仓无第二套能力集/变更记录定义。能力名未知值 fail-soft 回 `'unknown'`、`NullPort` 写方法零副作用且轮询出参清空、集合文本按枚举序稳定；11 位能力与门测 `eleven capabilities` 断言一致。**结论 OK 无需改**：延续既有决策不往接口加方法（实现面广），新能力走窄回调。证据 `make test-lsp-client` 47/47 PASS；结构门绿 |
| 8 | `code888.tui.editor.lsp.hover.pas` | [x][!] | 560→569 行 L0 纯解析叶（零 code888 依赖）；被 view.lspinfo/signature.state/hover.state/session.editor 消费；`JsonStr`/`ContentText` 是纯叶私有 helper（合并会引入跨层依赖，不合并），Markdown 归一/caps/CRLF/surrogate 偏移均有门测。**修与 #3 同类的稳定性缺陷**：`Integer(AsInt)` 对 activeSignature/activeParameter/hover range 坐标/ParamLabel 的 [start,end] 无钳制，红测 `activeSignature=2^32→0` 选错签名（expected 1 actual 0）。加本地 `ClampLspIndex` 饱和钳到 `[0, High(Integer)]` 再按 Count 收口（纯叶零新依赖，3 行 fail-soft），顺带统一 4 处转换。证据：红测 5/1 → 绿 6/6；负控退化精确红 → 还原绿；影响面 6 门（hover-wiring 6/6、hover-state 8/8、signature-wiring 6/6、lsp-info 6/6、overlay-state 5/5、functional 8/8）全绿；结构门/docs/diff 绿 |
| 9 | `code888.tui.editor.lsp.locations.pas` | [x][!] | 331 行 L0 纯解析叶；JSON 走查/形状复用 codec `LspParseLocations` 单源（codec `UriToRel` 只去前缀不做 %XX 解码，本单元补解码是必需补集、非重复），被 session.editor/reference.state 消费。**修 2 处**：① 正确性缺陷 —— `SamePath` 无条件 `LowerCase`，POSIX 上把 `/w/Cur.pas` 与 `/w/cur.pas` 误判同文件并**去重丢真目标**（探针 count=1，应为 2）；改为斜杠归一后精确比较，`{$IFDEF MSWINDOWS}` 才补大小写不敏感。② 删 204–208 行空 `if` 死代码块（注释自述让 codec 自然处理，if 什么都没做，误导读者以为有 error 检查）。证据：红测 5/1（`expected 2 actual 1`）→ 绿 6/6；探针修复后 count=2 分组正确；负控恢复 LowerCase 精确红 → 还原绿；影响面 functional 8/8、reference-state 8/8、test_editor 106/106、结构门/docs/diff 全绿 |
| 10 | `code888.tui.editor.lsp.semantics.pas` | [ ] | |
| 11 | `code888.tui.editor.lsp.symbols.pas` | [ ] | |
| 12 | `code888.tui.editor.navkey.pas` | [ ] | |
| 13 | `code888.tui.editor.navstate.pas` | [ ] | |
| 14 | `code888.tui.editor.options.pas` | [ ] | |
| 15 | `code888.tui.editor.recovery.pas` | [ ] | |

## L1（5）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 16 | `code888.tui.editor.doc.pas` | [ ] | |
| 17 | `code888.tui.editor.lsp.complete.pas` | [ ] | |
| 18 | `code888.tui.editor.lsp.edits.pas` | [ ] | |
| 19 | `code888.tui.editor.lsp.requests.pas` | [ ] | |
| 20 | `code888.tui.editor.problems.pas` | [ ] | |

## L2（6）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 21 | `code888.tui.editor.document.pas` | [ ] | |
| 22 | `code888.tui.editor.find.pas` | [ ] | |
| 23 | `code888.tui.editor.keytables.pas` | [ ] | |
| 24 | `code888.tui.editor.lsp.actions.pas` | [ ] | |
| 25 | `code888.tui.editor.lsp.overlay.state.pas` | [ ] | |
| 26 | `code888.tui.lsp.bridge.pas` | [ ] | |

## L3（4）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 27 | `code888.tui.editor.lsp.hover.state.pas` | [ ] | |
| 28 | `code888.tui.editor.lsp.reference.state.pas` | [ ] | |
| 29 | `code888.tui.editor.lsp.signature.state.pas` | [ ] | |
| 30 | `code888.tui.editor.wrap.pas` | [ ] | |

## L4–L10（7）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 31 | `code888.tui.editor.view.pas` (L4) | [ ] | |
| 32 | `code888.tui.editor.command.pas` (L5) | [ ] | |
| 33 | `code888.tui.editor.mouse.pas` (L6) | [ ] | |
| 34 | `code888.tui.editor.pair.pas` (L7) | [ ] | |
| 35 | `code888.tui.editor.decor.pas` (L8) | [ ] | |
| 36 | `code888.tui.editor.pas` (L9) | [ ] | |
| 37 | `code888.tui.session.editor.pas` (L10) | [ ] | |

## 审计判据（每文件必答）

1. **上下文**：它在哪层、被谁依赖、消费谁？
2. **复用**：框架内是否已有等价纯函数/单源（json builder / text.conv / codec /
   overlay.state / requests / syntax）？有无重复实现？
3. **模块化**：单元 ≤800 行、类 ≤40 方法、单一职责、依赖朝内？
4. **性能**：热路径（逐键/每行）有无 O(n²)、重复 parse、整篇拷贝？
5. **稳定性**：畸形输入 fail-soft、边界、错误响应不当成功、资源释放？
6. **完整性**：公开 API 有门测覆盖？错误/空/越界路径齐全？
7. **结论**：OK（无需改）或 具体问题 + 修复 + 验证证据。
