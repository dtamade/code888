# 代码编辑器逐层/逐单元/逐文件审计进度（100% 覆盖台账）

> 目标：模块化 / 性能 / 高级感 / 复用度 / 稳定性 / 完整性。
> 分层依据：`src/*.pas` 的真实 `uses` 依赖拓扑（scripts 实测，非记忆）；
> 全集：`src/code888.tui.editor*.pas` + `code888.tui.session.editor.pas`
> + `code888.tui.lsp.bridge.pas` = **37 个单元，L0–L10，零循环依赖**。
> 每个文件必须：读全文/定位上下文 → 查框架内可复用能力 → 判定问题 →
> 有则修复并验证（门测/全门/负控）→ 标记完成，才进入下一个文件。

- 起点 main: `040a2136`（2026-11-09）
- 工作分支: `feat/tui-editor-t32-20261108`（短命，每刀即合）
- 覆盖: **30 / 37**（**L0 15/15 + L1 5/5 + L2 6/6 + L3 4/4 完成**，继续 L4 #31）
- 跨层待办（不提前动别层文件，按序到该单元时处理）：
  1. ~~L2 #26 `bridge.pas` 824 行未纳结构门~~ → **已办结**：#26 纳入 FROZEN `824L/22M`，结构门现 12 严格 + 4 冻结，负控精确红。
  2. **`Integer(...AsInt)` Int64 截断是跨单元系统性模式**：#3/#8/#10/#11/#13/#18/#19/#24 已修；剩余分布 `lsp.requests`(已双向饱和) 等，L3+ 逐文件到时继续核验。
- 状态标记: `[ ]` 未审 / `[~]` 审中 / `[x]` 已审（含结论与证据） / `[!]` 已修

## 分层总表

| 层 | 单元数 | 累计 | 状态 |
|---|---:|---:|---|
| L0 纯叶（无内部依赖） | 15 | 15 | **15/15 完成** |
| L1 | 5 | 20 | **5/5 完成** |
| L2 | 6 | 26 | **6/6 完成** |
| L3 | 4 | 30 | **4/4 完成** |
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
| 10 | `code888.tui.editor.lsp.semantics.pas` | [x][!] | 594→613 行 L0 纯解析叶；复用 `tui.syntax` 的 9 值 token 词表（不新造枚举）、core `ArrayFirst/ArrayNext` 游标（注释已钉 O(n²) 红线）、`JsonBuilder` 构造 delta params；default-off 零成本；门测 9 腿含 21000-token 帽/转义/多 edit。**修 2 个真缺陷（探针实锤）**：① delta edit `start=2^32` 回绕成 0 → 接受畸形 edit 并**静默篡改第 0 个 token**（探针 ok=TRUE、data[0]=9 而 base=0）；② inlay `character=2^31` → `-2147483648` 负坐标。加 `ClampLspUIntIndex` 饱和钳制，并把 `LStart+LDelete` 越界检查改 Int64（防两个 High(Integer) 相加回绕绕过检查）。证据：负控退化为 `Integer(AsInt)` 精确红两条腿（delta 篡改 + inlay 坐标）→ 还原 9/9；探针修复后 `ok=FALSE`、数据零副作用、坐标 `2147483647`；影响面 semantics-wiring 13/13、functional 8/8、client 47/47、结构门/docs/diff 全绿 |
| 11 | `code888.tui.editor.lsp.symbols.pas` | [x][!] | 586→619 行 L0 纯叶；与 codec `LspParseSymbols` 分工（展平喂 agent vs 真树喂 outline）经头注释论证为非重复；门测 6 腿含 4101 节点帽/混合形/breadcrumb。**修 2 类真缺陷**：① `Integer(AsInt)` 8 处（ReadRange 4 + selectionRange 内联 2 + kind 2）超大 line 回绕成 0（探针 `2^32→0`、`2^31→0`），outline 把第 4 亿行符号钉到第 0 行；加 `ClampLspCoord` 饱和钳制。② 两处 `ArrayGet(K-1)` 索引循环 O(n²)，4096 节点实测 2276ms/20 次；复用 core `ArrayFirst/ArrayNext` 游标（`try/finally` 保证 `Continue`/`Exit` 都推进），降到 589ms/20（≈3.9×）。证据：负控①去钳制精确红 `expected 2147483647 actual 0`；负控②退化成 `ArrayGet` 门测仍绿但性能精确回退 589→2261ms → 还原绿；影响面 functional 8/8、client 47/47、outline-wiring 8/8、audit 3/3、结构门/docs/diff 全绿 |
| 12 | `code888.tui.editor.navkey.pas` | [x] | 201 行 L0 纯判定表（零状态/零 IO，只依赖 core `tui.event`）；头注释明确复用 `EditorCommandOf` 同形、不建第二套键表框架。**核验键冲突**：findbar Alt+R（切正则）与本表 Alt+R（寄存器前缀）看似撞键，实测 `KeyOp` 派发 `BarKey`(2117) 先于 `NavKey`(2192) 且栏开时全吞 → 上下文隔离正确，无需改。门测 `TestEditorNavKeyPure` 覆盖前缀/待决/Esc 取消/大小写/LSP Alt 键/非字母解臂/冲突键；`test_editor` 106/106 PASS。**结论 OK** |
| 13 | `code888.tui.editor.navstate.pas` | [x][!] | 466→489 行 L0 纯数据层（寄存器/mark/jumplist + JSON 持久化），复用 `foldpersist` 形状与 core json builder/value，零 IO/全局态；被 runtimeport.cells/session.editor/session 消费。**修 3 个持久化入口真缺陷（探针实锤）**：`Integer(AsInt)` 让 `v=2^32+1` 回绕成 1 **接受伪造版本**、`mark.b=2^32→0` 静默把偏移改成文件头、`jc=2^32-1→-1` 伪装合法哨兵错置恢复游标。加 `SaturateInt` 饱和钳制；版本号改 **Int64 直比**（不转换）；`jc` 负值统一 -1、正值钳到 High(Integer) 再按 JumpCount 收口。保留 `jump` 的 `ArrayGet` 索引循环（cap 64，改游标收益 < 风险，不机械重构）。证据：红测新增 4 断言 → `test_editor` 106/106；负控退化精确红 `wrapped huge version rejected` → 还原绿；探针修复后 `ok=FALSE / byte=2147483647 / jc=0`；影响面 `test_loop` 133/133、functional 8/8、结构门/docs/diff 全绿 |
| 14 | `code888.tui.editor.options.pas` | [x] | 171 行 L0 纯配置终值层；默认值/边界钳制/颜色解析均单源（颜色复用 core `TryParseHexColor`），R998 运行时外观命令字面量定义在 interface 供 commands/loop 引用（无漂移）。探针实测 `EditorOptionClampInt` 对 `±2^40` 正确钳到边界、`Normalize` 五字段上下界正确。**核验「第二套钳制」疑点**：`selection.TuiTabWidthSet` 是全局 scrollback 状态的独立 setter；`session.editor.RebuildTabFill` 是防御性二次钳制 —— 均非缺陷，删掉会削弱 fail-soft，按「不机械重构」保留。**代码无缺陷**，仅补门测把公开 `EditorOptionClampInt` 的 Int64 极值不变量钉死。证据 `test_editor` 106/106、结构门/docs/diff 绿 |
| 15 | `code888.tui.editor.recovery.pas` | [x][!] | 332 行 L0 崩溃恢复底座；全复用 core `JsonBuilder`/`JsonParse`/`WriteAtomic`/`ReadDir`/`Fnv 哈希`，`JsonIntField` 返回 Int64 故**无** #3/#8/#10 的截断问题（已核 core 实现）；门测 10 腿含真磁盘/1MiB/SIGKILL 矩阵。**修 1 个真缺陷**：`EditorRecoveryScan` 用 `Pos('.swap', Name)` 子串匹配，探针实测 `e-999.swap.bak` 被误读并按损坏清理（`bak still exists=FALSE`）—— 数据安全单元不得碰无关文件；改为精确 `.swap` 后缀（`Copy` 尾 5 字符）。未来时间戳记录经分析**不修**（钳制会丢时钟回拨时的真实未保存数据，且 7 天后自然超期，非缺陷）。证据：红测 9/2（新腿精确红 + 并发编译下 1MiB 250ms 硬帽偶发抖动，单跑 75ms 通过，门测注释已如实记账）→ 绿 11/11；负控恢复 `Pos` 精确红 `.swap.bak untouched` → 还原绿；探针修复后 `bak still exists=TRUE`；docs 计数 3858→3859 同步、结构门/diff 全绿 |

## L1（5）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 16 | `code888.tui.editor.doc.pas` | [x][!] | 634 行 L1 纯判据层；被 12 个单元消费；编码/EOL/BOM 全委托 `editor.encoding` + `shared.text` 单源，缩进/注释切换/脏态机/外部回退均为纯函数；`FileShapeEncodeChecked` 的 GBK/Latin-1 失败回落 UTF-8 无损字节正确。**修 1 个真 bug**：`EditorCommentToggleLines` 内层 `AppendLine` 用 `LOut <> ''` 当首行标志，首行为空时吞掉该空行（探针 `''#10'b'` → `// b`，丢开头 LF）。改独立 `LFirstLine: Boolean` 标志，零新依赖；2000 行性能实测 s/10 次（非逐键热路径），按「不机械重构」不换 builder。证据：红测 `expected "\n// b" actual "// b"` → 绿 106/106；负控恢复旧判据精确红 → 还原绿；探针修复后首行/中间空行逐字节保真；影响面 editor-commands 7/7、functional 8/8、diagnostics 8/8、结构门/docs/diff 全绿 |
| 17 | `code888.tui.editor.lsp.complete.pas` | [x][!] | 464 行 L1 纯特性叶；复用 `editor.complete` 三档类型 + core JSON，snippet 占位符降级/去重键缓存/预分配都已优化过，头注释明确与 requests 编排分层。**修 1 个真性能缺陷**：`EditorLspCompletionParse` 用 `ArrayGet(LI)` O(n²) 且**达 AMax 后仍逐条完整 `ItemToEntry`**，探针 5000 条结果（AMax=200）实测 1946ms/10 次≈195ms/次（补全每次触发都跑，可感知卡顿）。复用 core `ArrayFirst/ArrayNext` 游标 + 达帽后按剩余数批量计 DroppedItems 提前 Break；小辅助数组（triggerChars / documentation）按「不机械重构」保留索引循环。证据：修复后 97ms/10（≈20×），`kept=200 dropped=4800` 语义不变、门测 7/7；负控退化后 1849ms 且帽失效单测红 → 还原 68ms/7-7绿；影响面 complete-candidates 6/6、functional 8/8、audit 3/3、wiring 6/6、结构门/docs/diff 全绿 |
| 18 | `code888.tui.editor.lsp.edits.pas` | [x][!] | 769→787 行 L1 纯模型（WorkspaceEdit/TextEdit→提案，rename/format/codeAction 共用）；复用 diagnostics 的 `EditorDiagnosticByteOfLineText` 单源做 UTF-16→字节，冲突/版本/重叠/帽完备。**核验「UriToPath 重复」**：与 locations 逐字同形，但源码注释明确记录「两叶各自 10 行比引依赖更清晰、可独立门测」的裁决 → 保留，不机械重构。**修 1 个高危真缺陷**：`RangeStartByte/RangeEndByte` 的 4 处 `Integer(AsInt)` 让 `line=2^32/2^31` 回绕成 `startByte=0`，编辑提案会把「第 4 亿行」的修改**静默应用到文件开头**（会改坏用户数据）；探针实锤。加私有 `ClampLspCoord` 饱和钳制（与各 L0 叶同款、不跨单元引依赖）。证据：红测 `expected 18 actual 0` → 绿 7/7；负控精确红 → 还原绿；探针修复后 `startByte=11`（探针文末）/门测 18（`kTextA` 文末）；影响面 actions 7/7、actions-wiring 9/9、functional 8/8、docs 计数 3859→3860、结构门/diff 全绿 |
| 19 | `code888.tui.editor.lsp.requests.pas` | [x][!] | 735→745 行 L1 请求编排纯模型（9 特性单槽/gen/id/stale/有界泵）；头注释明确与 client 请求表分层、不建第二张表，`ClassifyPayload` 单次 JsonParse 三态分类，`Poll` 按需增长已优化，被 8 个单元依赖。**修 1 个完整性缺陷**：`ClassifyPayload` 的 `Integer(AsInt)` 让非标 server 的 `error.code=2^32→0`（伪装无错误码）。改**双向饱和**（保留标准负码 -32601/-32001/-32800 原样，正值钳 High(Integer)、负超界钳 Low(Integer)）；与其它叶的单向 helper 不同，因 JSON-RPC code 允许负数。证据：红测 `expected 2147483647 actual 0` → 绿 8/8；负控精确红 → 还原绿；影响面 8 门（audit 3/3、functional 8/8、wiring 6/6、hover-state 8/8、overlay-state 5/5、reference-state 8/8、signature-wiring 6/6、actions-wiring 9/9）全绿；结构门/docs/diff 绿 |
| 20 | `code888.tui.editor.problems.pas` | [x][!] | 438→441 行 L1 问题面板纯模型；复用 core `Sort<T>`/`PercentDecode`/`ExtractFileName` + diagnostics 单源，按组遍历避免 O(n²)、有序检测跳过排序、同 URI 只 decode 一次（已充分优化），门测 4 腿含导航环绕/URI/文本/空 store。**修 1 个框架一致性缺陷**：`EditorProblemUriToPath` 的 `file://` 前缀判断大小写敏感，而 #9 `locations` / #18 `edits` 的同类解析器已用 `LowerCase`；URI scheme 按 RFC 大小写不敏感，`FILE://` 会退化成空路径、面板改显示 URI 原串。统一为 `LowerCase` 判前缀（只作用于 scheme）。证据：红测 `uppercase scheme accepted` → 绿 4/4；负控恢复大小写敏感精确红 → 还原绿；影响面 diagnostics 8/8、reference-state 8/8、functional 8/8、结构门/docs/diff 全绿 |

## L2（6）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 21 | `code888.tui.editor.document.pas` | [x] | 761 行 L2 打开文件状态机（T3.1 拆分后继承链最底层，结构门严格单元：类声明段实测 40 个常规方法正好达标、761 行 ≤800）。依赖朝内复用 core `IInputEditor`/`TTextBuffer`、`editor.doc` 脏态机/形状、`editor.highlight` 升级面/合流队列单源；只定义 5 个虚钩子不反向依赖上层。**核验 2 疑点均非缺陷**：① `Integer(FEditor.LineStart)` 在产品读帽 8MiB 内不会回绕；② 类方法数 40 是门限边界但合规。门测覆盖打开裁决/文本归一/行窗/影子撤销复用/编码回落/前沿推进，`test_editor` 106/106 PASS、结构门绿。**结论 OK 无需改** |
| 22 | `code888.tui.editor.find.pas` | [x][!] | 895 行 FROZEN 档单源匹配器（literal/regex/Unicode fold 三路径、smart-case、整词复用 `tui.lex`、10000 命中帽），`check-duplication` 单源门禁绿。**修 1 个逐键热路径正确性 bug**：`EditorFindApplySpan` 三路合并里，旧命中按 `Start < LRescanEnd`（旧坐标）丢弃、窗口命中也按 `LStartAbs < LRescanEnd`（新坐标）补回，插入 1 字节后旧命中 `(6,2)` 被丢、其平移 `(7,2)` 因 `7<7` 未补回 → 用户可见命中计数/高亮少一条。用**真产品路径** `TEditorFile`+`PasteAtCaret` 对拍 23 个插入位置，修前 4 处与全量 `FindBegin` 不一致（手工参数探针另测 66 处，含不可靠构参故以真实路径为准）。修法：窗口过滤右界改 `LRescanEnd + LDelta`（平移到新坐标系），行内注释改写保持 **895 行持平**（FROZEN「只许减」不破）。证据：新增 `TestFindSpanNewHitFromInsert` 全位置对拍腿 → `test_editor` 107/107；负控去掉 `+LDelta` 精确红 `expected 0 actual 4` → 还原绿；`check-editor-1m` 12/12（find p50=44077 ≤ gate 53600，增量能力未退化、`FFindSpanApplies` 门测仍增长）；docs 计数 3860→3861、结构门/计数门/suites/diff 全绿 |
| 23 | `code888.tui.editor.keytables.pas` | [x] | 151 行 L2 纯键表判定（零 IO/状态），复用 `editor.doc` 的 `TEditorCommand`/`TEditorKeyTable` 单源、`EditorCommandOf` 同形打表；扩展表先试后回落回退表，7 行命令双表覆盖无冲突。**核验疑点**：`FallbackCommand` 的 Alt+Shift+Up/Down 都返回 `edcDuplicateLine` 看似复制粘贴错，但门测 5802 已明确钉死 Up 同义、CONTRACT §2299 定义「复制行不分方向」→ 有意设计，非缺陷。**代码无缺陷**，仅补 `Alt+Shift+Down` 对称门测断言（原只钉 Up，CONTRACT 列的是 Down，防单侧回归）。证据 `test_editor` 107/107、结构门/docs/diff 绿 |
| 24 | `code888.tui.editor.lsp.actions.pas` | [x][!] | 413→430 行 L2 纯叶（codeAction 列表 + 裸 TextEdit[] 格式化），复用 diagnostics 的 `EditorDiagnosticByteOfLineText` 与 edits 的 `EditorLspApplyTextEdits` 单源，Command 形保留可见但 `CanApply=False`（不静默）。**修 1 个高危真缺陷**：`FormatPositionToByte` 的 2 处 `Integer(AsInt)` 让 `line=2^32` 回绕成 0，格式化编辑会**静默改到文件开头**（结果直接写回 buffer，比 #18 更贴近用户数据）。加私有 `ClampLspCoord` 饱和钳制。证据：红测 `expected "aaa\nbbb\ncccX"` 实际改开头 → 绿 7/7；负控去钳制精确红 → 还原绿；影响面 actions-wiring 9/9、functional 8/8、edits 7/7、结构门/docs/diff 全绿 |
| 25 | `code888.tui.editor.lsp.overlay.state.pas` | [x][!] | 174→180 行 L2 共享状态骨架（六标量 + IsStale/IsStaleVersionOnly 双判据 + 三计数），3 个子类（hover/signature/reference）组合复用、结构门「字段单一所有者」钉住不重复声明；门测 5 腿含跨子类共享闸、独立 fail-soft。**修 2 处**：① 头注释称「零虚函数」与实现矛盾（`ClearContent` 是 3 子类 override 的 protected 虚钩子），订正为「无虚 Apply 的组合骨架 / 主路径零多态」；② `Create` 只显式初始化 `FPos/FVersion`，另 4 个标量依赖类实例隐式零初始化 → 六标量全部显式初值（稳定性，行为不变）。证据：直接门 overlay-state 5/5、hover-state 8/8、reference-state 8/8、signature-wiring 6/6、结构门/docs/diff 全绿 |
| 26 | `code888.tui.lsp.bridge.pas` | [x][!] | 824 行 L2 编辑器↔LSP 协议桥（影子 TTextBuffer/UTF-16 换算/`SnapEdit` fail-closed/重放/重启代际/通知过滤）；`LspUtf16ColOfByte` 纯转发 requests 单源、零第二套算法；门测 47 腿含 1MiB 编辑延迟、随机影子对拍、重启重放、close 墓碑。探针核验 `LspApplyByteChange` 半字符起点/终点都 `larInvalidUtf8`、`LspPathToUri` 空格/UTF-8 转义正确，**代码无缺陷**。**办结跨层待办**：此前唯一 >800 却完全未被结构门覆盖的单元，按 #2 同款裁决纳入 FROZEN `824L/22M`（零字段冲突、22 方法），不机械拆分有状态协议桥。证据：结构门 12 严格 + **4 冻结**全绿；负控加 1 行精确红 `826 > 824` → 还原绿；`test-lsp-client` 47/47、functional 8/8、`test_editor` 107/107、docs/diff 全绿 |

## L3（4）

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| 27 | `code888.tui.editor.lsp.hover.state.pas` | [x] | 115 行 L3 骨架子类（T3.2 L1/L2），六标量上提 `overlay.state` 后本类只留 `FHoverContent`/`FTitle` + `LspParseHover` 解析，`ClearContent` override 是唯一虚钩子（与 #25 订正后的注释一致），零页控引用/零热路径。**核验疑点非缺陷**：`ApplyResult` 不自行 `NoteError`（错误 outcome 计数在页控 `HoverApply` 2956–2958 显式做，与 reference.state 的 `NoteError2` 同形分层），头注释措辞略宽但语义正确。门测 8 腿（初始态/请求记账/成功/四类陈旧/错误计数/畸形空/Close 保留计数/重开）8/8 PASS、结构门绿。**结论 OK 无需改** |
| 28 | `code888.tui.editor.lsp.reference.state.pas` | [x][!] | 202→209 行 L3 骨架子类（T3.2 L3）；复用 `IsStaleVersionOnly` 窄判据、`Activate`（不增 applied）、`problems.TEditorProblemArray` 行映射，差异面经头注释逐条论证、不「顺手改好」；门测 8 腿。**修 1 个稳定性缺陷**：公共读口 `Item(AIndex)`/`TextOf(AIndex)` 裸下标访问 `FRefs.Items[AIndex]`，注释称「调用方负责边界」，与本类 `Line/Count/Selected` 的 fail-soft 口径不一致。加边界检查，越界返回空记录/空串。证据：新门测越界腿 → 8/8 绿；负控恢复裸下标 → **`EAccessViolation` 崩溃**（rc=217，证明旧实现真会崩而非仅断言红）→ 还原 8/8；影响面 overlay-state 5/5、hover-state 8/8、functional 8/8、结构门/docs/diff 全绿 |
| 29 | `code888.tui.editor.lsp.signature.state.pas` | [x][!] | 106 行 L3 骨架子类（T3.2 L2），与 hover 同构、只持 `FSigContent`；`LspText` 组装 `· i/n` 参数尾巴（复用 `hover` 叶已收口的 ActiveParameter，不重算上下文），门测覆盖 label/尾巴/空态/close。错误 outcome 计数在页控 `SignatureLspApply` 3082 显式 `NoteError`（与 #27 同款分层，非缺陷）。**代码无缺陷**，仅订正头注释「零虚函数多态调用」→「无虚 Apply 的组合 / 唯一 ClearContent 虚钩子」（与 #25 订正口径一致，三个子类统一）。证据：signature-wiring 6/6、overlay-state 5/5、hover-state 8/8、functional 8/8、结构门/docs/diff 全绿 |
| 30 | `code888.tui.editor.wrap.pas` | [x] | 504 行 L3 软换行几何（结构门严格单元），已充分优化：纯 ASCII 算术快路径 `TuiWrapBreaksAscii`、断点缓存键含 `LineVersion`/`LineId`（单行编辑只失效该行）、前缀缓存多扫 8 段共享、超帽长行走 `FWrapScratch` 不驻留、段内列→字节复用 `BytePosForColP`。**核验疑点非缺陷**：`WrapBreaksOf` 超帽分支返回 `Result=MAX_SEGS+1` 并直接用 `FWrapScratch`，核对 `TuiWrapBreaksAscii` 超帽时确实 `WrapReserve` 填了 `MAX+1` 个槽 → 消费方按 Result 读不越界。证据：`test_editor` 107/107、`check-editor-1m` 12/12（wrap p50≈7ms ≤ gate 15.6ms）、结构门/docs 绿。**结论 OK 无需改** |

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
