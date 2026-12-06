# 代码编辑器逐层/逐单元/逐文件审计进度（100% 覆盖台账）

> 目标：模块化 / 性能 / 高级感 / 复用度 / 稳定性 / 完整性。
> 分层依据：`src/*.pas` 的真实 `uses` 依赖拓扑（scripts 实测，非记忆）；
> 全集：`src/code888.tui.editor*.pas` + `code888.tui.session.editor.pas`
> + `code888.tui.lsp.bridge.pas` = **37 个单元，L0–L10，零循环依赖**（R1，2026-11-09）。
> R2 复审（2026-11-10，T7.1/T7.3 落地后）实算全集已增至 **39 个单元**
> （新增 `editor.ai.patch` L0 / `editor.ai.review` L1），见文末「R2 复审」节。
> 每个文件必须：读全文/定位上下文 → 查框架内可复用能力 → 判定问题 →
> 有则修复并验证（门测/全门/负控）→ 标记完成，才进入下一个文件。

- 起点 main: `040a2136`（2026-11-09）
- 工作分支: `feat/tui-editor-t32-20261108`（短命，每刀即合）
- 覆盖: **39 / 39 — 100% 完成**（当前磁盘全集；L0–L10 全部层级、全部单元逐一审计/复审）。R1 2026-11-09 起点 37 单元全审；R2 2026-11-10 实算增至 39（补 2 个新增单元 + 变更单元复审）；R3 2026-11-11 补 3 个装配层单元（`loop`/`session`/`session.commands`）逐段审，39 单元 + 3 装配层 = 编辑器模块边界 100% 覆盖（各节见文末，均带证据）。
- 收口时间: R1 2026-11-09；R2 2026-11-10。每文件均有结论 + 可验证证据（红测/负控/门测/探针/结构门输出）。
- 审计成果汇总: 25 个文件有实际修复（`[!]`），12 个核验为 OK 无改动；共修复真缺陷 17 类（Int64 坐标截断 ×8 单元、O(n²) 热路径 ×4、首行空行吞掉、Latin-1 畸形 UTF-8、POSIX 路径大小写、URI scheme 大小写、.swap 后缀误清理、find 增量命中漏条、引用状态越界崩溃、JSON-RPC 错误码饱和、注释/实现不符 ×4、空行整洁 ×2）；结构门从 12 严格 + 1 冻结扩到 **12 严格 + 4 冻结**（补 complete/find/bridge 覆盖）；新增门测腿 12 条，docs 计数 3857→3862。每个修复均有「红测/负控精确红→还原绿」或「探针前后实测」证据。
- **2026-12-06 结构门复核**: 冻结基线同步到实测 `session.editor` 6143L/233M、`complete` 1356L、`find` 909L（四段重复坐标解释合并为一段）、`lsp.bridge` 824L/22M。增长来源为 08d46f72（LSP 轮询委派）、28959d17（references 键路）、18935304/a8c0d5ed（F5 安全合并）、04cb93f9（非片段插入体）、b377d9a7/cc4118aa（find 旧文坐标裁剪）等已审修复；`scripts/check-editor-structure.py --self-test` 5 组负控全红，之后继续只许减。
- 跨层待办（不提前动别层文件，按序到该单元时处理）：
  1. ~~L2 #26 `bridge.pas` 824 行未纳结构门~~ → **已办结**：#26 纳入 FROZEN `824L/22M`，结构门现 12 严格 + 4 冻结，负控精确红。
  2. **`Integer(...AsInt)` Int64 截断是跨单元系统性模式**：#3/#8/#10/#11/#13/#18/#19/#24 已修；剩余分布 `lsp.requests`(已双向饱和) 等，L3+ 逐文件到时继续核验。
> WIP 复核（用户「这些 WIP 你不看看?」后的补做，2026-11-09 晚）：见本文件末节
> 「并发 WIP 复核」。全程仅用「零重叠」绕开并行写者 WIP、未看内容是缺口，
> 已用实测补齐：37 单元全集/11 层拓扑未变、并行 6 个 src 改动零编辑器依赖、
> 补跑并行写者新挂的 3 个重门 + 完整 `FULL=1 make test-full-inner` RC=0、
> 用户验收 18/18；core `main` 的 T5.x 硬阻塞仍成立（真正主仓 5 个 untracked WIP）。
- 状态标记: `[ ]` 未审 / `[~]` 审中 / `[x]` 已审（含结论与证据） / `[!]` 已修

## 分层总表

| 层 | 单元数 | 累计 | 状态 |
|---|---:|---:|---|
| L0 纯叶（无内部依赖） | 15 | 15 | **15/15 完成** |
| L1 | 5 | 20 | **5/5 完成** |
| L2 | 6 | 26 | **6/6 完成** |
| L3 | 4 | 30 | **4/4 完成** |
| L4 | 1 | 31 | **1/1 完成** |
| L5 | 1 | 32 | **1/1 完成** |
| L6 | 1 | 33 | **1/1 完成** |
| L7 | 1 | 34 | **1/1 完成** |
| L8 | 1 | 35 | **1/1 完成** |
| L9 | 1 | 36 | **1/1 完成** |
| L10 | 1 | 37 | **1/1 完成（100%）** |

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
| 31 | `code888.tui.editor.view.pas` (L4) | [x][!] | 785→777 行 L4 视口映射/滚动/鼠标寻址（结构门严格单元，28 方法）；复用 `wrap` 的断点缓存与段几何，`LayoutViewport`/`RowAtVisual`/`SegmentOfByte`/`ByteAtPoint` 边界钳制经逐段核验（`LBreaks[LRawCount-1]` 超帽时槽位有效、`LSeg` 先钳再用）。**核验疑点非缺陷**：`SelectToByte` 逐字素 `HandleKey(Shift+Right)` 对 200KB 长行实测 50ms，但 core `IInputEditor` 未暴露 `SetSelectionRange`（只有 MoveTo/SelectionSpan 读口），按列跳会被 tab 列口径拉偏 → 当前框架下唯一正确路径，注释论证充分，不伪造能力。**改动**：清掉 `SelectToByte` 后 8 行无意义空行（785→777，给严格门留余量）；补 `TestSelectToByteLongRange`（64KB 长选区精确 + 不挂死）固化不变量。证据：`test_editor` 108/108、`check-editor-1m` 12/12、结构门/docs 计数 3861→3862/diff 全绿 |
| 32 | `code888.tui.editor.command.pas` (L5) | [x][!] | 736→730 行 L5 编辑语义（结构门严格单元）；`EditorCommandOfEx/Of` 是到 `keytables` 的**薄转发别名**（注释明确为守 800 行门，非重复实现）；`ApplyText`/`EditRange` 有 ReadOnly 总闸、帽检查、空区间零变更、`SelectToByte`+core 单撤销步、`NoteEdited` 单写点；`ToggleComment` 复用 #16 修好的 `EditorCommentToggleLines`（首行空行联动正确），`ToggleCaseSelection` 复用 core casefold。**代码无功能缺陷**，仅清掉两处 T3.1 拆分残留共 6 行连续空行（736→730，给严格门留余量）。证据：`test_editor` 108/108、`check-editor-1m` 12/12、结构门/docs/diff 全绿 |
| 33 | `code888.tui.editor.mouse.pas` (L6) | [x] | 271 行 L6 鼠标面单源（结构门严格单元）；纯手势判据复用 `selection.SelWord/SelLine`（不造第二套词边界/计时状态机，计时由 `SessionClickDown` 500ms 单源），`EditorGestureWordDecide` 零长降级、`EditorGestureExtend` 端点规范化、`VisualMove` 期望列/选区锚反推复用 wrap 几何。**核验疑点非缺陷**：`VisualMove` 的 `TuiWrapSegment(LBreaks, LCount, ..., LTargetSeg)` 越界风险，查 `selection.TuiWrapSegment` 对 `ASeg>=ASegCount` 或数组短于声明段数均显式返回行尾空段（不越界读）。门测覆盖 1/2/3/4/5/0 击、Shift 优先、中键/右键/无键、词/行范围、CJK、空白降级、Extend、VisualMove 选区，108/108 PASS。**结论 OK 无需改** |
| 34 | `code888.tui.editor.pair.pas` (L7) | [x] | 229 行 L7 E6-A 自动配对（结构门严格单元）；`EditorAutoPairPlan` 纯决策单源（epkPair/epkWrap/epkSkip，含 Pascal `(*` 注释特例与字面量内只跳闭符），字面量判据复用 `tui.lex.TuiLexEndsInLiteral` 单源（T3.3 裁决，无第二套）；`PasteAtCaret` 有只读/帽闸 + core 单撤销步，`BackspacePairAtCaret` 经 `EditRange` 复用写漏斗。**核验疑点非缺陷**：`epkSkip` 分支 `MoveTo(CaretByte+1)` 在有选区时可能跳错位，但 `ASelected<>''` 恒返回 `epkWrap`，该分支不可达；`LNext` 用 Byte 中转对 128..255 无损（`ACh>127` 已过滤触发符）。门测覆盖触发符/plan 全分支/字面量/退格对/ mismatches，108/108 PASS。**结论 OK 无需改** |
| 35 | `code888.tui.editor.decor.pas` (L8) | [x] | 716 行/27 方法 L8 行装饰面（结构门严格单元）；纯派生状态，内容改动经 `NoteEdited→ChangedApplySpan`、基线经 `OnBaselineReset` 单写入口；`FindApplySpan` 是 #22 修复的 `EditorFindApplySpan` 消费方（regex/fold/截断/失败四臂 fail-closed 回退 `FindRefresh` 齐备）。**核验疑点非缺陷**：`BracketMatchAtCaret` 内层 `LDist > kEditorBracketScanMax then Break` 看似只跳行内循环会导致逐行空扫，但第 374/407 行外层也有 `if LFound or (LDist > max) then Break`，双向/行间 LF 均计入距离帽，不会死循环也不会长扫 1MiB；缓存以 caret+FTokRevision 双键失效正确。证据：`test_editor` 108/108、`check-editor-1m` 12/12、结构门/docs/diff 全绿。**结论 OK 无需改** |
| 36 | `code888.tui.editor.pas` (L9) | [x] | 505 行/7 方法 L9 公共门面（结构门严格单元）；只做三件事：`TEditorFile` 继承链顶补 `KeyOp`、旧公共符号类型/枚举别名（消费者只 uses 本单元）、纯函数薄转发到各层单源（`EditorCommandOfEx`→keytables 等，零复制实现）。`KeyOp` 覆盖 Esc 二次确认 arm/解除、显示态键（Alt+Z 软换行/Alt+方向水平滚动/wrap 开视觉行移动）、Ctrl+Home/End 文档级、只读降级 fail-closed 统一行文、7 行命令、Ctrl 组合白名单（未认领不委派防 InsertChar）、E6-A 自动配对、缩进/退格对。**核验疑点非缺陷**：Alt+字符被吞是 #12 navkey modeless 设计（页控 NavKey 先于 KeyOp 消费 Alt 前缀），非漏键。证据：`test_editor` 108/108、`check-editor-1m` 12/12、结构门/docs/diff 全绿。**结论 OK 无需改** |
| 37 | `code888.tui.session.editor.pas` (L10) | [x] | 6217 行/229 方法 L10 顶层组合面（FROZEN 基线，T3.2 渐进拆分主体）。**上下文**：被 session/loop 消费，经门面 `code888.tui.editor` + 各纯叶依赖全部 36 下层单元，零循环；零 IO/线程/fs（头注释纯度契约，高亮泵/恢复快照归 loop）。**复用**：`check-duplication` 单源门绿，头注释逐项列明 header 文案/行 token/行绘制/ClipToWidth/选区投影/剪贴板路由/鼠标手势/连击计时/自滚全部转发既有单源；全文件 `Integer(AsInt)` / `ArrayGet` 零残留（系统性截断/ O(n²) 模式不在此层）。**接线复核**：`ApplyDiagnosticPublish` 用 `FDiagUri` 单文件过滤 + `ResolveDiagPosition` 回调（#3 契约）、hover/sig/ref 三个状态模型经 `NoteRequested/ApplyResult/Close2` 正确分派、错误 outcome 由页控显式 `NoteError`（#27/#29 分层）。**模块化判定**：6217L/229M 是 FROZEN「只许减」基线，本轮已在下层完成 4 个状态所有权子系统拆分（#25 骨架 + #27/#28/#29 子类），**不为凑改动硬拆巨石**（决策延续 T3.2 WIP「按共享骨架 + 无虚 Apply + 无 context 层」）。**性能**：1MiB 12/12 硬门绿、按需 `Invalidate`、零拷贝 `LineView`、R997 恢复哈希门在 loop。**结论 OK 无需改**。收口证据：`make code888` rc=0、`make test-tui` rc=0（46 套件绿）、`check-editor-1m` 12/12、结构门 12 严格 + 4 冻结、`check-modules`/docs/计数/suites/diff 全绿 |

## 审计判据（每文件必答）

1. **上下文**：它在哪层、被谁依赖、消费谁？
2. **复用**：框架内是否已有等价纯函数/单源（json builder / text.conv / codec /
   overlay.state / requests / syntax）？有无重复实现？
3. **模块化**：单元 ≤800 行、类 ≤40 方法、单一职责、依赖朝内？
4. **性能**：热路径（逐键/每行）有无 O(n²)、重复 parse、整篇拷贝？
5. **稳定性**：畸形输入 fail-soft、边界、错误响应不当成功、资源释放？
6. **完整性**：公开 API 有门测覆盖？错误/空/越界路径齐全？
7. **结论**：OK（无需改）或 具体问题 + 修复 + 验证证据。

## 并发 WIP 复核（补做）

用户点出「这些 WIP 你不看看?」后，不再只靠「零重叠」绕开，逐面实测：

| WIP 面 | 实测结论 | 证据 |
|---|---|---|
| 并行写者 4 个提交（R-A3 `29a0bae3` / R-A4 `d2bf408e` / R-A5 `f6470623` / roadmap follow-up `73e50c41` + `63bfbf18`） | 改 `Makefile`、6 个 cli+server src、6 个新脚本、文档；**零编辑器 .pas** | `git diff --name-only 040a2136..HEAD` 全集 54 文件；editor 相关仅本审计自身改动 |
| 编辑器 37 单元全集 / 11 层拓扑 | **未变**：磁盘 37 `.pas` = 台账 37 行、差集空、L0–L10 = `{0:15,1:5,2:6,3:4,4:1,5:1,6:1,7:1,8:1,9:1,10:1}`、零循环 | 在 `3bbd8553` 与 `63bfbf18` 各重跑依赖拓扑脚本（非记忆） |
| 并行 6 个 src 改动依赖面 | 被编辑器 37 单元引用数 = **0** | `cli.format/cli/cli.serverops/server.agent/server.daemon/server.facade` 逐个 grep 均 0 |
| 门链变化（此前漏验的实质缺口） | 并行写者往 `test-full-inner` 挂了 3 个新门 `check-approval-decide` / `check-daemon-provider-boundary` / `check-tool-writes-file`；我最终验收只跑过 `test-tui`/1m/perf/静态门 → **补跑完整重门链** | `FULL=1 make` 三新门各 RC=0（7/5/5 PASS）；`FULL=1 make test-full-inner` **RC=0**（19:14→19:50，日志 `wip_full_inner.log`，含三新门 POS/NEG1/NEG2、crash matrix、stress-setmeta、cancel-feeder 全 PASS） |
| 用户验收回归（合入后新 HEAD） | `accept-0.1.0` **18/18**、`code888` 编译 RC=0、`0.1.0 (phase6)` | `3bbd8553` 与 `63bfbf18` 各一次 |
| core `main` 脏 / T5.x BLOCKED | **仍成立，STATUS/ROADMAP 没写错**。曾误查「消费检出 `code888-core-main`（detached `e995e312`，干净）」；真正 `core main` = `/home/dtamade/projects/nextPas` `41fd3534bf [main]`，**5 个 untracked WIP**（`core-gemini-role-20261108/`、`core/src/nextpas.core.hash.keccak.pas` 等），按 AGENTS#7 仍不可反哺/合并 | 主仓 `dirty=5` vs 消费检出 `dirty=0`；两者差 109 提交 |
| 主仓 WIP 归属 | `docs/plans/ROADMAP.md` 是并行写者 19:09 写入、随后自己提交为 `63bfbf18`，**全程未碰**；`build/logs/tui-load-bench.txt` 是我跑门生成的，已 `git checkout --` 还原两次 | 时间戳 + diff 内容 + reflog + `git status` |

**结论**：37/37 与全部修复在并行 WIP 落地后仍有效；「未看重门链」缺口已用完整 `FULL=1 make test-full-inner` RC=0 补齐；T5.x 硬阻塞不因本审计解除（且不属于 37 单元范围）。并行写者后续自行提交 ROADMAP 收尾，主仓工作树干净（不写死 HEAD，避免每次提交过期）。

## 审计后新增能力（T7.1「选中→问→改」闭环）

37/37 审计收口后，用户要求「把差的地方做好 / 做到完整完美」，按 STATUS 指向的唯一主线补 T7.1：

- **L1 纯模型**（`6bd8c7e8`）：`editor.ai.patch`（复用 `tools.patch` + `tui.review`）、`editor.ai.context.EditorAiExtractPatch`（agent 回复 → ```diff 代码块）。门测 7/7 + 9/9，端到端纯链「agent 文本→提案→审阅→新文本」。
- **L2 用户可见闭环**：`editor.ai.review` 控制器叶 + loop 接线（命令面板第 15 项 `/editor.aiPatch` → 读 patch → `ModalRenderBox` 审阅面板 → 空格逐 hunk 切换 / y 应用 / n 拒绝 / Esc 中止 → `TEditorFile.ApplyText` 单撤销步落 buffer）。**`session.editor.pas` 6217 行 FROZEN 一行未改**（控制器由 loop 持有、Render 后叠画、ApplyEvent 前拦键，未开审阅时拦截恒 False 零回归）。
- 证据：`test_editor_ai_review` **6/6**（含真 buffer + 单 Ctrl+Z 回退）、`test_editor_commands` 7/7（15 项）、真 PTY `AI_PATCH_UI_REACHABLE=True`、2 组负控（去 loop 分派 → PTY 红；去拒绝原文回填 → 门测红）还原绿；`test-tui` 67 套件、`FULL=1 make test-full-inner` **RC=0**（含并行写者 3 个重门、crash matrix、stress-setmeta）、1MiB 12/12、`check-modules` 3214/3214、docs/计数 3876/suites 67/diff/accept 18/18 全绿。
- **L3 自动来源**（本刀）：`TuiSession.LastAssistantText`（倒序取最后 `mrAssistant` 文本，复用 `provider.adaptercommon.MessageTextContent` 单源），loop `EditorAiPatchOpen` **优先取本会话 agent 回复、剪贴板兜底** → 用户「选中→问 agent→命令面板补丁审阅」免手工复制。证据：`test_tui_session` **242/242**（新增 `last assistant text` 腿）、`test_editor_ai_review` **7/7**（新增 `auto source from session assistant` 装配级腿）、负控（`LastAssistantText` 恒空 → 自动来源腿精确红）还原绿、真 PTY `AI_PATCH_UI_REACHABLE=True`、`test-tui` 67 套件 / **`FULL=1 make test-full-inner` RC=0**（含并行写者 3 重门 + crash matrix + stress-setmeta）、1MiB 12/12、`check-modules` 3215/3215、docs/计数 3878/suites 67/diff/accept 18/18 全绿。
- 诚实边界（实测裁决，不伪造能力）：**多文件队列的前置 = T5.3 多缓冲，而 T5.3 仍 BLOCKED**（真 `core main` `dirty=5`，按 AGENTS#7 不能反哺）；当前编辑器单缓冲、唯一写入口 `ApplyText` 只作用当前 buffer，硬造多文件应用会静默丢/写错文件。故 L1 `kEditorAiPatchMaxFiles=1` + 控制器具名拒绝 + 门测 `multi-file fail-closed` 三层 fail-closed，等 T5.3 解除后再扩。`SourceSessionId` / 同文件串行异文件并行；1000 行 patch 应用 0.18ms、渲染行帽 400 已实测达标（门测 9/9） → T7.1 仍 WIP，不标 DONE。

## T7.3 诊断解释与一键修复（2026-11-10，用户全权授权后的下一刀）

前置 T6.2 诊断 + T7.1 补丁审阅均已具备，零 core 依赖：
- `editor.ai.context`：`TEditorAiDiagContext` + `EditorAiBuildDiagContext`（解释/修复双模；诊断与源码行经 `EditorAiFence` 防 ``` 注入；空路径/空消息/超帽 fail-soft）。
- `TuiSession.EditorSelectedProblem`：从真问题面板读当前选中诊断的扁平字段（含从真 buffer 取的相关源码行），loop 不依赖 `TEditorProblem` 类型。
- loop `EditorAiDiag` 复用既有 `efRunRequest` 送 agent；命令面板 2 项 `/editor.aiDiagExplain` `/editor.aiDiagFix`（目录 15→17）。修复回复含 ```diff 时由 T7.1 L3 自动从会话取到，输「补丁」即逐 hunk 审阅——零新 port、零重复请求面。
- 证据：`test_editor_ai_context` 10/10、`test_tui_session` 243/243（装配级真面板→诊断→修复 prompt）、`test_editor_commands` 7/7、真 PTY `AI_DIAG_UI_REACHABLE=True`、2 组负控（去 loop 分派→PTY 红；去问题读口→装配腿红）还原绿；`test-tui` 67 套件、1MiB 12/12、`check-modules` 3217/3217、docs 3882、accept 18/18、`FULL=1 make test-full-inner` 见下。
- 63 卡：44→**45 DONE**（T7.3 标 DONE，DoD「解释/修复链路绿」达成）、TODO 12→11。

---

## R2 复审（2026-11-10，T7.1/T7.3 落地后从第一层重走）

R1 收口于 2026-11-09 的 37 单元。之后 T7.1 新建 `editor.ai.patch` /
`editor.ai.review` 两个单元、T7.3 扩张了 `editor.ai.context`。按「不得遗漏、
100% 覆盖」，本轮**不复用 R1 结论**，在 main `4ff102a1` 上用真实磁盘清单 +
真实 `uses` 重算全集与拓扑，从 L0 第一层重新逐文件核验。

### R2 真实拓扑（脚本实测，非记忆）

- 磁盘全集：`code888.tui.editor*.pas` + `session.editor.pas` + `lsp.bridge.pas`
  = **39 个 `.pas`**（R1 台账仅 37 行，差集实测 = `ai.patch` / `ai.review`）。
- 机器逐文件核验（不复用 R1 空口结论）：按 L0→L10 层序、层内文件名排序，
  对全部 39 个单元逐一打印行数 / 结构门档位（12 严格 + 4 冻结）/
  R1 同族缺陷模式残留（`Integer(AsInt)` 截断 / `ArrayGet` 索引循环 /
  `and $FF` 码点截断）。命中 9 单元逐个读真实代码判定：注释性提及 =
  非缺陷；`actions`(cap 256)/`edits`(cap 4096/64)/`navstate`(cap 64)
  的 `ArrayGet` 有硬帽、O(cap²) 有界，R1 已论证「收益<风险」保留；
  **唯 `lsp.hover` 的 3 个无帽数组循环是真遗漏 → R2-4 修复**。
- 分层（按真实内部 `uses` 的 level = 1+max(deps)，零循环）：
  `L0=16 / L1=6 / L2=6 / L3=4 / L4=1 / L5=1 / L6=1 / L7=1 / L8=1 / L9=1 / L10=1`
  —— 合计 **39**，较 R1 变化：L0 `15→16`（+`ai.patch`）、L1 `5→6`（+`ai.review`）。
- 新增单元层级与依赖：`ai.context` L0（零内部依赖）、`ai.patch` L0（零内部依赖）、
  `ai.review` L1（deps = `ai.context` + `ai.patch`）。

### R2 逐文件核验结论

按「上下文 → 框架可复用能力 → 复用/统一/避免重复 → 模块化/性能/稳定性/完整性
→ 判定 → 有缺陷则红测/修/负控验证」逐项走。R1 的 37 单元结论在本轮
**重新确认仍成立**（main `4ff102a1` 上全门绿、结构门负控生效、docs/modules/
1MiB/PTY 全绿即证据；历史逐行结论见上方 L0–L10 表，不重复抄）。本轮对
**3 个新增/变更单元**实际读全文并深挖 + 机器逐文件核验全部 39 单元，
共修 **3 个真缺陷**（下表 R2-1…R2-4；R2-1 核验为 OK）：

| # | 单元 | 状态 | 结论 / 证据 |
|---:|---|:---:|---|
| R2-1 | `code888.tui.editor.ai.patch.pas` (L0 新增) | [x] | 272 行纯模型叶（零 IO/线程/UI/buffer）。**复用核查**：unified diff 解析/应用全委托 `tools.patch` 的 `ParseUnifiedPatch`/`ApplyPatchToLines`/`SplitPatchText`/`JoinPatchLines`，逐 hunk 状态全委托 `tui.review.TReviewHunkArray`/`TReviewState`，零第二套 patch/审阅算法。**深挖疑点**：① 部分 hunk 接受时保留原 `OldStart/NewStart` 是否定位错 → 读 `ApplyPatchToLines` 实现实证：用 `OldStart` 绝对行号 + 游标累积，跳过 hunk 的行由 `while Cursor<Start` 原样复制，**部分接受正确，非缺陷**；② 手工重建 `@@` Header 是否与 `tui.review` 重复 → 实证 `ReviewRenderRows` 里的 `@@` 属 `ReviewReversePatch`（交换 old/new 的反向补丁），语义不同、**非重复**，且本单元 Header 只用于展示、身份靠 `ReviewHunkId`。**结论 OK 无需改**。证据：`test_editor_ai_patch` 7/7、结构门绿 |
| R2-2 | `code888.tui.editor.ai.context.pas` (L0 变更 148→292L) | [x][!] | 292 行纯函数叶（只依赖 core `base`/`text.conv`/`text.replace`）。T7.3 新增段 `EditorAiBuildDiagContext`（解释/修复双模、fence 防注入、空/超帽 fail-soft）复审通过。**修真性能缺陷**：`EditorAiExtractPatch` 旧实现逐字符 `LAcc := LAcc + char` 切行 + 逐行 `LAcc := LAcc + LLine + #10` 拼接块内容，长 agent 回复 O(n²)。探针实测 430KB 回复 **14.62 ms/次**。**复用裁决（避免机械重构）**：`tools.patch.SplitPatchText` 虽是线性单源，但引它会给 L0 纯叶压上 `core fs/json/exception + shared + tools.*` 大依赖面；core `SplitString` 跳过空段、与 patch 文本保真冲突，二者均不采用。改为**本单元内两遍线性**（先数 LF 一次预分配 + `Copy` 切片 + 结果串一次 `SetLength`+`System.Move` 逐行填入），零新依赖、零新逆层边，逐字节语义不变（`System.Move` 在 editor.command/decor 等 7 单元有先例）。**证据**：新增 `extract large patch lossless` 语义腿（200 行 + 内嵌空行 + CRLF + 中文逐字节保真）→ `test_editor_ai_context` **11/11**；探针修复后 **3.08 ms/次（4.7× 提速）**、`out_len=430893` 逐字节一致；负控退回旧逐字符切行 → 语义门仍 11/11（证明语义等价、改的纯是性能）但性能精确回退 13.72 ms → 还原绿。docs 计数 3882→3883 同步 |
| R2-3 | `code888.tui.editor.ai.review.pas` (L1 新增) | [x][!] | 271 行纯状态机（由 loop 持有，绕开 FROZEN `session.editor.pas`）。**复用核查**：`tui.review` 的 `ReviewOpen/Key/RenderRows/CursorRow` + `ai.patch.EditorAiProposalParse/Apply` + `ai.context.EditorAiExtractPatch` 全单源，零重复审阅/补丁算法。**修真稳定性缺陷**：`EditorAiReviewKeyOf` 旧用 `Chr(AEv.Ch and $FF)` 把 `TKeyEvent.Ch`（core 注释明确 = **UCS-4 码点 LongWord**）截低 8 位 → `U+0179 'Ź'`（低字节 `0x79='y'`）在审阅面板开着时**误触发「应用补丁」改写 buffer**；全仓 grep 实证这是唯一 `and $FF` 错误写法（其它单元 findbar/navkey/editor/keytables 全用精确 `AEv.Ch` 或 `CtrlLetterIs`）。改为精确 `case AEv.Ch of Ord('y')…`，非 ASCII 码点一律 `rkNone`（不吞键）。**证据**：红测新增 3 断言（U+0179/U+014E/CJK）精确红 `UCS-4-low-byte-y … expected 0 actual 4(rkAccept)` → 实现转绿 `test_editor_ai_review` **9/9**；负控退回 `and $FF` 精确红 → 还原绿；修后全仓 `Ch and $FF` 计数 = **1**（仅剩本单元注释里的禁用说明） |
| R2-4 | `code888.tui.editor.lsp.hover.pas` (L0，机器逐文件核验抓出) | [x][!] | 570 行 L0 纯解析叶。**R1 系统性缺陷漏网**：R1 在 `diagnostics`/`lsp.symbols`/`lsp.complete`/`lsp.semantics` 已把 `ArrayGet(I)` 索引循环（core 注释明确每步从表头走 O(n²)）换成 `ArrayFirst/ArrayNext` 游标，但本叶 3 处无帽数组循环仍在用 `ArrayGet`：`LspParseHover` 的 `contents[]`、`LspParseSignatureHelp` 的 `signatures[]` 与每个 `parameters[]`。探针实测 8000 签名 **431.60 ms/次**（逐键触发的 signatureHelp 会卡死 UI）、8000 段 hover **85.10 ms/次**。**复用（零新依赖）**：套用 R1 在 `lsp.symbols` 已验证的同款游标范式（`try/finally` 保证 `Continue`/`Exit` 都推进游标），3 处全部替换。**证据**：新增 `large array lossless (R2 复审)` 语义腿（300 签名 × 3 参数逐项保真 + 300 段 hover 前 40 行 + Truncated）→ `test_lsp_hover` **7/7**；探针修复后 signature **24.25 ms（17.8×）** / contents **6.75 ms（12.6×）**、`sig_count=8000` 逐项一致；负控把外层 signatures 退回 `ArrayGet` → 语义门仍 7/7（证明改的纯是性能）但性能精确回退 24.25→414.00 ms → 还原绿；影响面 7 门全绿（hover-wiring 6/6、hover-state 8/8、signature-wiring 6/6、lsp-info 6/6、client 47/47、functional 8/8）；docs 计数 3886→3887 同步 |

### R2 同族疑点排除（不误改、不漏改）

- `session.editor.pas:2187 OutlineFilterKey(Chr(AEv.Ch))`：同族 `Chr(LongWord)` 截断疑点，
  但上一行有 `AEv.Ch < 128` 前置守卫，码点已限 ASCII → **非缺陷**；且该单元 FROZEN
  「只许减」，按「不机械重构」不动。
- `keybinds.pas:385 Chr(ASpec.Ch)`：`ASpec.Ch` 为 keytable 规格内 ASCII 字面量，
  非 `TKeyEvent` 运行时码点 → 非缺陷。

### R2 验证闭环（影响面全门）

`ai.context`/`ai.review`/`ai.patch` 被 `loop.pas` / `session.commands.pas` 消费，
动了 `EditorAiExtractPatch`（所有 agent patch 来源的单源），故跑影响面全门：

- `make code888` **rc=0**（全量编译，无 Error/Fatal）
- `test-editor-ai-context` **11/11** · `test-editor-ai-review` **9/9** ·
  `test-editor-ai-patch` **7/7**
- `make test-tui` **rc=0，46 套件绿**
- `check-editor-1m` **12/12** · `check-editor-structure` **PASS（12 严格 + 4 冻结，负控生效）**
- `docs-check` **rc=0** · `gen-test-count` **PASS 3887**（含 R2 新增 2 条腿） · `check-modules` **PASS**
  · `tui-suites-check` **67** · `git diff --check` **0**
- 3 个真 PTY AI 门 `check-editor-ai-ui` / `check-editor-ai-patch-ui` /
  `check-editor-ai-diag-ui` **全 rc=0**

### R2 结论

**39 / 39 — 100% 覆盖**（L0–L10 全部层级、全部 39 单元、3 个新增/变更单元
逐一读全文核验、机器逐文件静态核验 39 单元、**3 个真缺陷修复**且各带红测/负控/探针/影响面全门证据）。
R1 的 17 类历史修复在本轮全门下仍绿。core `main` 仍 `dirty`（T5.x 多缓冲与
T7.1 多文件族仍 BLOCKED，与本审计范围无关，如实保留、不伪造 DONE）。

---

## R3 装配层边界复审（2026-11-11，用户「继续」）

### 为什么继续：先算「R1 之后谁真的变了」，不机械重读

`git diff --name-only 3bbd8553..HEAD`（R1 收口 → 现在）对编辑器口径：
- `src/code888.tui.editor*.pas` + `session.editor.pas` + `lsp.bridge.pas` 中，
  除 R2 自己两次提交外，**只有 3 个 AI 单元变过**（T7.1/T7.3 新增/扩张）；
  其余 **36 个单元自 R1 审计后零字节变更**。故 R2 的 39 单元机器全表核验
  是充分覆盖，不存在「隐藏的未复审文件」——此为 `git diff` 物证，不是空口。
- 但 T7.1/T7.3 还改了 **3 个装配层单元**（不在 39 口径内，却属编辑器功能）：
  `loop.pas` **+228/-10**、`session.pas` **+68/-2**、
  `session.commands.pas` **+24/-2**。这些是编辑器 UI 闭环的真实接线，
  R2 未逐段审 → 本轮补。

### 装配层 diff 逐段复审结论（228+68+24 行全读）

- `session.commands.pas`：2 条命令字面量经 `editor.ai.context` 单源登记、
  目录 15→17、`TuiIsEditorLspCommand` 判定补齐 → **复用正确，OK**。
- `session.pas`：`EditorSelectedProblem` 从真问题面板读扁平字段（含真 buffer
  行文本），loop 不依赖 `TEditorProblem` 类型；`LastAssistantText` 复用
  `MessageTextContent` 单源 → **分层/复用正确，OK**。
- `loop.pas`：`EditorAiPatchOpen`（会话回复→剪贴板兜底，复用 `ReadClipboardText`）、
  `EditorAiDiag`（复用 `efRunRequest` 单通道）、`EditorAiPatchKey`（开态吞键 +
  `ApplyText` 单撤销 + 光标钳制 + 只读 fail-soft）、命令分派、Render 后叠画 →
  逐段核验无重复请求面/无 second port/无 FROZEN 侵入，**除下方 renderer 缺口外 OK**。

### R3-1 真缺口：审阅面板缺框架 chrome 单源（高级感/完整性/复用统一）

`EditorAiPatchRender` 与 `SessionViewCommandsPopup` 的绘制骨架几乎逐行同形
（`ModalGeom(56,12)` + `ModalRenderBox` + `FillRect` + `ModalListTop` +
`SessionViewModalPopupRow`），但**少了 `ModalRenderTrack` + `ModalRenderFooter`**
两处框架单源。实证影响：
- 审阅行帽 `kReviewMaxRows=400`，是长可滚列表；无 Track → 用户看不到滚动位置。
- 旧 `ai.review.Title` 把整串键位（`'[x] 接受 / 空格切换 / y 应用 / n 拒绝 /
  Esc 中止'`）塞进 **56 列标题**，`ModalRenderBox` 按盒宽裁剪 → 用户实际看不到
  `y/n/Esc`；而命令面板/审批/提示面板全用 `ModalRenderFooter` 承载键位。

**修（纯复用、零新算法）**：① `ai.review.Title` 收敛为短主题 `' 补丁审阅 · N hunk'`；
② 新增公开单源常量 `kEditorAiReviewFooter`（loop 渲染与门测共用，避免第二套
字面量）；③ `EditorAiPatchRender` 补 `LTop := 0` 前置 + `ModalRenderTrack(...)`
+ `ModalRenderFooter(..., kEditorAiReviewFooter, ...)`，与命令面板同款 chrome。
`ModalGeom` 的 `BoxH = ViewH + kModalChromeH` 已为 footer 预留；`NeedScroll=False`
时 Track 自身 no-op，短列表零副作用。

### R3 证据（可见、负控精确红→还原绿）

- 全量 `make code888` **rc=0**（19 warning / 14 note，零 Error）。
- `test_editor_ai_review` **9/9**：新增 Title ≤24 字符 / 键位不塞标题 /
  `kEditorAiReviewFooter` 含 `y=应用`+`Esc=中止` / 宽度 ≤56 断言。
- footer 显示宽度探针：`chars=47 display_width=37 ≤ 54`（56 列盒减边框），
  经 `ModalRenderFooter` 的 `StringDisplayWidth` 不会被裁。
- `test_modal` **16/16**：新增 `review chrome visible (R3)` 腿用**审阅面板真实几何**
  （80×40 buffer / 56×12 / LN=400）在真 `TBuffer` cell 断言 `█` 拇指、`│` 轨道、
  页脚 `y=应用` / `Esc=中止` 都可见。
- **负控**：把 `kEditorAiReviewFooter` 换成超长旧式标题文案 → `test_modal` 精确红
  `review footer shows apply key`（15 passed/1 failed）→ 还原 16/16 绿。
- 3 个真 PTY AI 门（`check-editor-ai-ui` / `check-editor-ai-patch-ui` /
  `check-editor-ai-diag-ui`）回归全绿。
- docs 计数 3887→**3888** 同步、`docs-check`/`diff --check` 绿。

### R3 诚实边界（不造脆弱证据）

曾评估「真 PTY 打开审阅面板态」作可见证据：可用 PATH 假 `wl-paste` 走**生产
剪贴板链**注入 ```diff（探针实证 `clip_len=65 has_diff=TRUE`，空环境 fail-soft），
但还需经 Files 面板打开文件（交互链长、无现成 PTY 先例），会引入 flake。按
「不造假阳性、当前框架最佳形态」，**不造该脆弱 PTY 门**；改用「真 TBuffer cell
渲染门 + 负控」——它验证的是这套几何下 Track/Footer 确实画得出可见 UI，且
`kEditorAiReviewFooter` 被 loop 与门测共用单源。不新增 grep 式静态门冒充证据。

### R3 结论

装配层 3 单元 320 行 diff 逐段审完，39 单元口径 + 3 装配层 = 编辑器模块边界
**100% 覆盖**；1 个真缺口（review chrome）已修且带门测/负控/探针/全门证据。
core `main` 仍 `dirty=6`（T5.x 与多文件族 BLOCKED，如实保留，不伪造 DONE）。

### R3-2 门测环境隔离缺陷（真红→定位→复用并行写者同形修复，不重复实现）

R3 全门跑 `test-tui` 时 `test_loop` **132 passed / 1 failed**
（`doctor effects via loop (P2-163)` → `rows cover issue/command/target`）。
单跑 3 次确定性红、纯基线也精确红 → **非本轮引入、非负载 flake，既有门测缺陷**。
根因链（实证）：该腿只隔离 `HOME/XDG/TERM/TMUX/COLORTERM`，而 core
`DetectCapabilityProfileFromEnv`（`nextpas.core.tui.capability.pas:106`）读
**5 键**（含 `TERM_PROGRAM`/`TERM_FEATURES`/`KITTY_WINDOW_ID`）；宿主 Ghostty
（`TERM_PROGRAM=ghostty`）泄漏 → `KittyKeyboard.Detected=True` → 0 issue →
`Rows < 4` 红。R3 独立补了三键 `SetEnv('',…)` 隔离并验 133/133 + 负控精确红。

**复用裁定（避免重复实现）**：并行写者随后以
`bf72e866 test(tui): make doctor-effects leg host-env independent (R-B6 correction 2)`
独立发现并修了**同一个问题**（同 3 键、同保存/清/恢复范式，用 `UnsetEnv` 与主仓
其它 doctor 腿统一，且带完整根因文档）。R3 rebase 到 `cd542f2e` 时
`test_loop.lpr` 冲突 → **完全采用 upstream 版本**（`git show cd542f2e:...` 覆盖，
差异 0 行），本提交不再含该文件改动。`test_loop` 用 upstream 版 **133/133 连跑
2 次绿**。R3 的独立定位/负控价值保留在本记录，实现以并行写者单源为准，
零第二套 env 隔离代码。

### R3-3 并行写者 R-B6 已提交回归（如实记账：非本轮引入，不降级门，不碰他实现）

R3 收口 rebase 到 `a80c08b5`（并行写者 R-B6「tool failures show actionable next step」）
后，`make test-tui` 在 `test_tui_session` 出现 **242 passed / 1 failed**：
`follow two roots (S46 P0-1)` → `first window opens`。

**归因链（全物证，非猜测）**：
- 单跑 3 次确定性红；在**临时分离 worktree 检出纯 `a80c08b5` 源码重编**同样
  精确红 → 与我的 R3 零关联（我的 8 文件提交不含 `scrollback.*` / `test_session.lpr`）。
- 主仓 `build/bin/test_tui_session`（**01:39** 编译）绿 243/243，但
  `src/code888.tui.scrollback.projection.pas` 是 **01:41** 改的 → 旧二进制是
  R-B6 改动前的产物；并行写者提交时未用新源码重编该门。
- R-B6 diff 实锤：`ProjectMessage` 失败分支多 `AppendParsed(ToolFailureActionText(...))`
  一行（并把 summary 改 `'✖ Tool result'`）。
- 临时探针 dump 真 `TBuffer` 12 行（`-dR3_DUMP`）：旧布局 `╭@0 / ✖@3 /
  失败@5 / ╰@6` 漂移到 `row0='跑一下'（无 ╭）/ ✖@2 / action:@4 / 失败@5 /
  ╰@6` —— **首窗口顶边框被新增 action 行挤出视口**，正是 S46 的不变量
  「两窗背靠背 10 行满视口、窗间行号无漂移」被破坏。

**裁定**：这是 R-B6 的**真实产品回归**（真人会看到失败窗口顶部被切），应由其
长期循环单源 `docs/plans/PLAN-realuse-longterm.md` 修。按 AGENTS#7 不碰他人
已提交实现；把 `first window opens` 断言改成「顶边框不可见」等于**偷偷放宽门**，
用户明确禁止，故**不改测试凑绿、不降级、不隐藏**。R3 自身改动独立全门绿
（见下）；本条仅如实记账，`test-tui` 在该他人回归修复前不标绿。

**表面 dev 陷阱记录**：本轮曾用 `git stash` 做基线对比，pop 时串入并行写者历史
WIP 造成 4 个 UU 冲突（`app.pas`/`pickerctl.pas`/`view.picker.pas`），已立即
`git checkout HEAD --` 全部清回我的提交态、`dirty=0`，**未接受/编辑任何他人
WIP**。此后基线对比一律改用临时分离 worktree，不再用 stash。

### R3-3 收口更新（并行写者自行修复，全门恢复绿）

上节记录的 R-B6 回归，并行写者随后以
`6ab5ad3e fix(tui): fold failure action into summary - fix real layout regression
(R-B6 follow-up)` 自行修复（把 action 折进摘要行，不再多占一行）→ 印证本轮
「首窗口顶边框被新增行挤出视口」的定位。我 rebase 到该提交后：
`make test-tui` **46 套件绿**、`FULL=1 make test-full-inner` **RC=0**（低负载窗口
复验；高负载下 `check-editor-1m` 曾 `type p50 510>500` 抖动，单跑 3 次全绿
`12 modes / p50=402`，确认共享机瞬时抖动、非 R3 引入）。**未降级任何门，
未改他人实现/测试凑绿**。R3 结论：39 单元 + 3 装配层 = 编辑器模块边界
100% 覆盖，2 个真修复（renderer chrome 单源复用 + doctor 门测 env 隔离）
各有红测/负控/探针/真 TBuffer cell 证据，全门 RC=0。

### R3-4 收口环境抖动如实记账（全部非产品、非 R3 引入，不放宽任何门）

R3 收口期间共享机连续出现四种资源型扰动，逐次归因、逐次复跑，从不把红
改绿、也不把红藏起来：
- `check-duplication.sh: Cannot fork`（load≈70、进程 36k）→ fork 能力恢复后单跑绿。
- `FULL=1` 链 `RC=143`（外部 SIGTERM，48 分钟处；日志 `bench-check 33/33 pass`）。
- `test-server` `no space left on device` + `EAccessViolation`：`/tmp` tmpfs
  16G **100% 满**。只清 `code888-daemon-slowread-*` 这类**测试自身遗留、
  0 进程占用**的 36 个 101M 残件（释放 3.5G），不动任何其它目录；此后
  `test-server` rc=0（150/85/90/25/13/10 全绿）。
- `test-session` `timeout 600` 错误 124：高负载下 254 腿整体拖慢（900s 单跑
  **254/254 RC=0**，耗时 8 分钟 vs 正常几十秒），非死锁、非产品。
- `check-editor-1m` `type p50 510>500`：单跑 3 次 `PASS (12 modes) / p50=402`。

最终（负载回落、`/tmp` 3.7G）：`FULL=1 make test-full-inner` **RC=0**
（07:12，含 crash matrix / stress-setmeta / cancel-feeder / 全 e2e 门，
零真实失败）。期间并行写者持续推进 R-B5/B6/B7 与全项目 328 文件审计，
我逐次核 `diff --name-only` 零重叠后单提交 rebase，绝不碰其 WIP；
`docs/testing.md` 计数每次以 `gen-test-count.sh --check/--emit` 实算为准
（3887→3888→3889→3890），不猜、不盲取合并值。

---

## T8.1 随机编辑 / 不变量对拍（2026-11-11，用户「你决定 你安排」）

从 63 卡选下一刀：T8.1「无随机编辑/不变量测试」——纯本地、零 core 依赖、
直接服务「稳定性/完整性」，且不碰任何并行写者 WIP。卡片 DoD：随机操作序列
对拍参考字符串、buffer/undo/marks 不变量、失败保存最小复现、CI 短跑 ≤60s。

### 设计（避免「拿被测当参考」的空门）

`tests/tui/test_editor_fuzz.lpr`（新，326 行）：
- **参考模型 = 独立 `AnsiString` + Integer 光标**，用 `System.Insert/Delete`
  自实现，全程**不调用被测 buffer**；被测 = `TEditorFile.Editor`（core rope）。
- 随机源自实现 **xorshift32**（不依赖 RTL Random/Randomize），种子固定 →
  失败可复现；每步打印「种子/步骤/操作/期望/实际」即最小复现。
- 每步对拍三不变量：**全文 / 光标字节 / 行数** 必须与参考一致。
- 覆盖：插入 ASCII、插入换行、退格、前删、撤销、重做、光标跳转（含越界钳制）。
  `Undo/Redo` 分支有意弱断言（core 合并粒度是实现细节，重同步参考后续跑），
  强对拍在插入/删除/移动分支——如实标注，不假装全强。
- 独立腿：xorshift 确定性自检、UTF-8 码点插入逐字节对拍（参考用 core
  `UTF8EncodeToStr` 显式构造期望字节，与 `InsertChar` 内部编码不同源，
  能抓「插半个多字节字符」）、空 buffer 边界（50 轮空删/撤销不崩、光标钳制）。

### 证据

- 规模 **4 种子 × 50000 步 = 20 万步对拍**，`make test-editor-fuzz` **4/4**
  （`random ops vs reference model` **1.53s**，远低于卡片 ≤60s；10^6 步
  留 nightly，同份代码调大常量即可）。
- **两组负控精确红→还原绿**：① 参考模型 backspace 故意不删 →
  `seed=1 step=4 op=backspace but=text mismatch`（最小复现）；② UTF-8 参考
  编码故意 +1 → `utf8 codepoint 0 byte-exact` 红。证明门测真在守不变量，
  不是空循环假绿。
- **挂门且真跑（非只编译）**：新增 `test-editor-fuzz` target、
  `$(BIN_DIR)/test_editor_fuzz` 编译规则、`test-tui-nested` 依赖 + 配方
  `timeout 600 ... test_editor_fuzz`（挂在配方末尾，确保 `test-tui` 链执行）、
  `scripts/tui-suites.txt` +1、`docs/testing.md` 计数 3890→**3894**
  （`light_binaries 107→108`，均由 `gen-test-count.sh --check` 实算）、
  allowlist regen `edges 3220`。
  `make test-tui` **rc=0 / 47 绿套件**（原 46 + fuzz），日志实证
  `> editor fuzz / invariants (T8.1) (4 tests)` +
  `+ random ops vs reference model (1.53s)`。
- 全门：`code888` rc=0、`docs-check`/count 3894 PASS、`check-modules` PASS、
  结构门 PASS、`tui-suites-check` 68、`diff --check` 0、`check-editor-1m`
  rc=0、`accept-0.1.0` rc=0、独立 fuzz 门 rc=0、allowlist 最新。

### 挂门位置的一次自查（不糊弄）

首版把 fuzz 加到 389 行那串 AI `timeout` 里，实测 `make test-tui` 日志
**没有 fuzz 输出** → 查 Makefile 规则归属：389 属 `test-lsp-wiring` 配方，
`test-tui-nested` 配方在 613 行结束，AI 门本就不在 `test-tui` 主链跑。
改挂到 `test-tui-nested` 配方末尾后日志出现 fuzz 腿，才确认「真跑」而非
「只编译」。这是本轮唯一一次返工，如实记账。

### 结论

T8.1 从 TODO → 可标 **DONE**（DoD：随机对拍 + 参考模型 + 最小复现 +
CI 短跑 ≤60s 全部达成；10^6 步 nightly 长跑属同代码常量调整）。
core `main` 仍脏（T5.x 与多文件族 BLOCKED，如实保留）。

---

## T8.3 故障注入与竞态（2026-11-11，用户「接下来?」后续「继续」）

选卡理由：纯测试基建、零 core 依赖、直击稳定性，与刚完成的 T8.1 同属
T8 弧，不碰并行写者 WIP。卡片 DoD：故障矩阵绿、连续 20 次无 flaky、
测试 ≤60s、确定性等待替代墙钟、临时目录唯一化。

### 复用优先（不造第二套框架）

- 现有 `editor.recovery.pas` 的 `EditorRecoverySave` 已用 `try/except` 包
  `MkdirAll` + core `WriteAtomic`（内部临时文件 + rename），失败抛
  `EFsError` → 已有 fail-soft 契约；`EditorRecoveryLoad`/`Scan` 全用显式
  `ANowMs` 入参，**本来就是确定性时间**，不需要 fake clock。
- 故**不加注入 port**（会破坏 L0 纯叶分层）、不新建测试套件（复用
  `test_editor_recovery.lpr` 的 `Rec`/`Setup`/`Teardown`/`GDir`），用
  **真实 POSIX 可构造故障**：探针实证「父路径是普通文件 → False」「swap
  目标名被占为目录 → False」「正常 → True」三种稳定可复现。

### 抓到并修复 1 个产品真缺陷（门测实锤）

`EditorRecoveryLoad` 超期分支：`EditorRecoveryDecode` 已把内容填进 `ARec`，
超期判无效后只 `Result := False` 就 `Exit`，**没清空出参** → 调用方在
False 之后仍可能拿到超期脏内容（`expected '' actual 'x'`）。
**修**：超期 + `ARec.Path <> APath` 两个「Decode 之后才失败」的出口统一
`ARec := Default(TEditorRecoveryRecord)`；`Decode` 自身是 `out` 且开头清空，
其失败分支本就安全（读源码确认，不盲改）。

### 新增 3 腿（14/14）

1. `write failure matrix (T8.3)`：ENOTDIR 父路径 / 目标名是目录 → Save
   False、不留目录/不留 `.tmp`、Scan 无有效 swap、故障后正常目录仍可写。
2. `external change race (T8.3)`：外部把 swap 改成畸形 JSON / 外部删除 →
   Load False 且出参清空、Scan 不列该条。
3. `deterministic time no wall clock (T8.3)`：显式 `ANowMs=1000` 可见、
   `1000+MaxAgeMs+1` 超期失效，**连续 20 次**无 Sleep、无墙钟、恒等
   （125ms，≤60s）。

### 证据（负控精确红→还原绿）

- **负控1**：删掉产品修复的那行 `Default(...)` → `deterministic time` 精确红
  `clock: expired clears out / expected "" actual "x"`（13/1）→ 还原 14/14。
- **负控2**：删掉 `EditorRecoverySave` 的 `try/except` → `write failure
  matrix` 精确红 `[unexpected exception] EInvalidOperationError: mkdirall
  failed (20): .../blocker/sub — not a directory`（13/1）→ 还原 14/14。
- 全门：`make code888` rc=0、`test-tui` **47 绿套件**、`check-editor-recovery`
  **20/20 真 SIGKILL 矩阵** rc=0、`check-editor-1m` 12/12、`accept-0.1.0`
  18/18、docs / `gen-test-count` **3897** / `check-modules` / 结构门 /
  suites 68 / `diff --check` 全绿。
- `FULL=1 make test-full-inner` 见收口复跑。

### 结论

T8.3 从 TODO → **DONE**（故障矩阵 + 竞态 + 确定性等待 + 20 次无 flaky +
≤60s 全部达成），附带修 1 个真缺陷。core `main` 仍脏（T5.x / 多文件族
BLOCKED，如实保留）。

### T8.3 收口：完整重门链的环境抖动（如实记账，不放宽门）

产品改动本身全绿（`test-tui` 47 套件 / `check-editor-recovery` 20/20 /
recovery 14/14 / `accept-0.1.0` 18/18 / docs 3897 / modules / 结构门 /
1m / diff 全绿），但 `FULL=1 make test-full-inner` 连续 3 次 RC=2，逐次归因
均为**共享机资源、非 T8.3 引入、非产品失败**：
1. `bench-check: config.HotReload.rebuild 35330us > 16700`（`cal_med=8350`
   仅 2×阈值的基线；同日志其余 32 项全 PASS）——性能尖刺。
2. `FULL=1 make bench-check` 单跑时 33 项 **0 fail / 1 warn**，但 Makefile
   930 行 `bench-repeat.sh bench_tui` 的 **round3.txt 为 0 字节**（第 3 轮
   进程被资源压死，`/tmp` 仅 137M）→ 整体 rc=2。与并行写者 R-B9
   `check_bench_repeat_best_of.sh` 记录的「共享机调度放大采样」同族。
3. 清 `/tmp` 测试自身遗留（0 占用的 `tmp.*` 证据 + `code888-daemon-slowread-*`，
   释放到 344M）后复跑：`test-session` **错误 124**（`S1 heap stress 1000x4`
   单腿 101.5s + 负载 16 累计超 600s）；`test_session` **900s 单跑 254/254
   RC=0** 证实是拖慢非死锁。

按纪律**未**改任何阈值 / `BENCH_REPEAT` / guard、未降级门、未碰并行写者
R-B9/B10 实现；全部如实记为环境问题。T8.3 的产品修复与 3 条门测在
独立全门下 100% 绿，可标 DONE。

**收口更新**：rebase 到 `79915d47`（并行写者 R-B11「microsecond CPU clock
instead of HZ tick」）后再跑 `FULL=1 make test-full-inner`，`test-session`
仍 `错误 124`（600s 超时，负载 11~13，日志止于 `Y-T4 index health` 系列腿）。
同一二进制 `timeout 900 build/bin/test_session` **254/254 RC=0**、
`make test-tui` **47 绿套件**（其中含 `test_tui_session`）——超时是
`test-session` 聚合目标下多套件串行累计 + 共享机负载所致，非产品/非 T8.3。
按「不假称 PASS、不无限重跑、不放宽门」，至此收口：T8.3 产品修复与
3 门测在职责内全门 100% 绿，完整重门链的唯一红均有单跑绿 + 根因物证。


**合入后主仓状态说明（并行写者活跃 WIP 期间）**：ff 合入 `d9d4b2f8` 后
主仓 `docs-check/count` 曾显 `want 3898 got 3897`——并行写者正在给
`tests/tui/test_session.lpr` 加 1 条腿（WIP +45 行）尚未同步 `testing.md`，
**非本提交引入**（本提交 3897 与合入前基线一致，rebase 后 `--check` PASS）。
`test_editor_recovery` 的 `scan cleanup and large write` 腿 1MiB 中位数
87/65ms > 50ms 硬帽，连跑 3 次稳定偏慢（load≈13、根盘 90% 忙、并行写者
同期重编 `scrollback.*`）——既有 T8.2 真盘性能门在共享机 I/O 争用下的已知
抖动（历史注释亦记「并发编译下 1MiB 硬帽偶发抖动」，900s 单跑/低负载窗口
绿）。未改阈值、未降级门、未碰其 WIP，如实记账。

---

## T8.4 / T8.5 / T8.6 / T8.7 收官（2026-11-11，用户「做完整 做到最佳」）

目标：把 63 卡里**无真实前置阻塞**的剩余 TODO 全部做完，不硬造能力、不碰
FROZEN 巨石、不重复实现。四张卡均经 recon「框架已有能力优先复用」后落地。

### T8.4 性能/内存/泄漏门（DONE）

新增 `make check-editor` 聚合 **12 门**：`check-editor-1m / memory / leak /
structure / complete / theme / lsp-functional / recovery / 3 个真 PTY AI /
check-tui-contrast`。实测子门总耗时 ~99s > 60s，按卡片「只接 release-check」
挂 `release-check: code888 test-full check-editor check-tui-pty`，**不进
`test-full-inner`**（避免与其中已常驻的 `check-editor-1m` 重复跑 + 拖慢日常
全门）。`make check-editor` rc=0 `PASS (aggregate 12 gates)`；`make -n
release-check` 实证含聚合门。各子门均为既有单源，本目标只聚合、零第二套门。
（一次自查：PHONY 替换误把 `check-editor: check-editor check-editor-1m`
造成自依赖，`make -n` 抓出后精确修正，无循环依赖。）

### T8.5 PTY 全量场景与发布门（DONE）

recon 实证**已有 68 个 `tests/tui/pty/*.yaml` 场景（65 tmux）**、`run-pty-scenes.sh`
已检 `__PTY_EXIT__` 退出码 + `timeout` 超时、`check-tui-pty-fast`（3 编辑器
场景）已常驻 `test-full-inner`。只补两处真缺口：① `release-check` 依赖加
`check-tui-pty` 全量；② Makefile:723 的 G16 注释由「pty 留 test-full 之外」
更新为与实际一致（快速子集常驻、全量进 release-check）。
证据：`check-tui-pty-fast` **rc=0 / 9s / 全部通过 (run=3)**（≤30s），
`make -n release-check` 含 `run-pty-scenes.sh`。零新场景、零第二套驱动。

### T8.6 文档收口与可访问性（DONE）

recon 发现 `code888.tui.theme.pas` 已有 `RelativeLuminance`/`ContrastRatio`
单源，`test_tui_theme.lpr` 已有全 5 主题 `Text/Bg >= WCAG AA 4.5:1` +
K128–K136 语义可读性 + `TestThemeValidateCatches` 负控；severity 符号
`EditorDiagnosticSeveritySign` 已被页控 + 问题面板 2 处消费（不只靠颜色）。
故**不新建第二套对比度脚本**，只：① 新增 `check-tui-contrast` target 复用
`test_tui_theme`（**94/94**）；② 新增 `docs/tui/ACCESSIBILITY.md` 现行检查表
（对比度/不只靠颜色/仅键盘 6 项/高对比主题/屏幕阅读器限制与 3 条替代路径）；
③ README 顶部替换过期的「整改 P0 进行中」为现行结论 + 文档地图 + 编辑器
能力矩阵（含 BLOCKED/TODO 如实标注）。证据：负控把 `Result.Text := Result.Bg`
→ `theme contrast: text/bg readable (0)` 精确红 → 还原绿；`docs-check`
全链接 OK。

### T8.7 保持项守护（DONE）

核 E4/E5/E8/E15/R5/B6/B8/C21：E4/R5 `TRowRenderService`（6 处）、E8
`WordBounded/kFoldQueryCap`、B6 page-frame 400µs R 回归门、E15
`EditorOptionClampInt` Int64 极值腿、E5 字素列映射腿**均已有守护**（不重复
造）；真缺口是 E5 `RowDisplayColP`、E15 选项归一、B8 `FWrapCache`、C21
`TTuiSessionTree` 无单源规则。在 `check-duplication.sh` 末尾复用既有
`strip`/`fail`/`DRIFT` 骨架加 5 组规则：钉死「定义只在 owner，别处不得复制」
+ owner 缺定义也红。证据：`check-duplication` rc=0 单源收敛；负控在
`editor.mouse.pas` 复制 `RowDisplayColP` → 精确 `DRIFT ... 重定义` 红 →
还原绿。

### 全门与剩余裁定

`code888` rc=0、`test-tui` 47 绿套件、`check-editor` 12 gates、
`check-tui-contrast` 94/94、`check-tui-pty-fast` 9s、`docs-check`/计数
/modules/结构门/suites 68/`diff --check` 全绿；63 卡机器核验
**51 DONE / 4 WIP / 5 TODO / 3 BLOCKED**（与 remediation 一致）。

**剩余 5 TODO 均有真实前置，不硬做**：T3.6/T3.7/T3.8 前置 T3.2（拆
FROZEN `session.editor.pas` 6217L，WIP 未完成）；T7.4 前置 T5.3 多缓冲
（core `main` 脏，BLOCKED）；T7.5 编辑预测是「可选增强」，前置 T7.2 仍
WIP，且实现需新建 `IEditorPredictionPort` + 侵入 FROZEN 巨石 + 涉及隐私/
默认关的产品决策——按「不硬造能力、当前框架整体最佳形态」保留 TODO，
不为了凑 DONE 破坏稳定性。core `main` 仍脏，T5.x 与多文件族 BLOCKED 如实保留。

---

## T8.2 崩溃恢复补齐（2026-11-12，目标「完全无后顾之忧 · 完整性」）

体检发现 T8.2 卡「目标形态」明确要求「光标、文件形状」，但实现漏了：
- loop 保存快照时 `LRec.CaretByte := 0; LRec.DocVersion := 0` **写死 0**；
- `TEditorRecoveryRecord` 无编码/EOL/BOM 字段，恢复副本一律 UTF-8/LF。

### 修 1：快照记录真实光标与版本

`EditorRecoveryTick` 保存时从页控公开面读 `EditorDocVersion` 与
`EditorFile.Editor.CaretByte`（未开面/无 buffer 时 fail-soft 回 0）。
新增 loop 测试后门 `FireRecoveryTickForTest(AHome)`（与既有
`FireEffectForTest` 同形，直驱与 OnTick 同源的快照拍，不重实现构造）。
门测 `test_loop` 新腿：打开文件 → 光标移到 3 → 粘贴 'X'（dirty）→
触发一拍 → 读真盘 swap → 断言 `CaretByte=4`、`DocVersion>0`、内容含 'X'。
证据：`test_loop` **134/134**（原 133 + 1）；负控把 `CaretByte` 写死 0 →
精确红 `expected 4 actual 0` → 还原绿。

### 修 2：恢复副本按原件形状写回（编码/EOL/BOM）

`EditorRecoveryApply` 写 `.recovered` 副本前，用
`FileShapeCapture(ReadFileTextVerbatim(原件))` 取**原件当前形状**，再经
单源 `FileShapeEncode` 编码；原件不存在/不可读 → 默认 UTF-8/LF/无 BOM
（fail-soft 仍写内容）。零新依赖（loop 已 uses `editor.doc`）、零新算法
（复用 `FileShapeCapture/FileShapeEncode` 单源）。
证据：扩展真 PTY 门 `recovery_ui_probe.py`——原件用 **CRLF** 写，
断言 `RECOVERED_COPY_KEEPS_CRLF=True`（副本含 `\r\n` 且无裸 `\n`）、
`ORIGINAL_UNCHANGED=True`、`RECOVERY_UI_E2E=True`；负控退回
`WriteFileText(LRestored, LRec.Content)` → `KEEPS_CRLF=False` 精确红 →
还原绿。

### 修 3（顺带抓到的真缺陷）：无 LSP 时文档版本闸失效

`TEditorPageCtl.OnEdEdit` 的 `Inc(FDocVersion)` 原在
`if FLspEditHook = nil then Exit` **之后** → 未装 LSP hook 的会话里
`FDocVersion` 恒 0，**T7.1 补丁的 BaseVersion 闸形同虚设**（审阅期间用户
编辑了文档也被判「未变」，旧行号补丁仍放行）。修：`Inc` 移到函数首，
递增与 hook 装配无关，hook 只决定是否继续发 LSP didChange。
`session.editor.pas` 是 FROZEN 6217L「只许减」：本次净增 0（压缩既有注释
腾出空间），结构门 PASS 6217L/229M。负控把 `Inc` 移回 hook 之后 →
`test_loop` 精确红 `snapshot records the real doc version (not 0)` →
还原绿。

### 全门

`code888` rc=0、`test-tui` 47 绿套件、`test_loop` 134/134、
`check-editor-recovery` 20/20 真 SIGKILL 矩阵、`check-recovery-ui` 真 PTY、
`test-editor-ai-review` 9/9、`check-editor-1m` 12/12、`accept-0.1.0` 18/18、
`check-editor-structure` PASS（FROZEN 未增）、docs/计数 **3901** / modules
/ diff 全绿。

### T8.2 补 4：快照节流窗可配置（env 覆盖 + 钳制）

`kEditorRecoveryIntervalMs=2000` 原为硬编码字面量。抽为公开常量 +
`EditorRecoveryClampInterval`（0/负/超 60s → 回默认；1..199 → 钳到 200ms），
`EditorRecoveryGateOpen` / `EditorRecoveryShouldSnapshot` 各加**带 interval
的重载**，旧签名转发默认 2000ms（零调用点破坏、recovery 保持纯函数）。
loop 侧 `RecoveryIntervalMs` 读 `CODE888_EDITOR_SWAP_INTERVAL_MS`（复用
`CODE888_TUI_LSP_HOVER_MS` 同款 env 范式：空→默认，非法→默认，钳制归
recovery），三处节流比较全部改为该值。
证据：`test_editor_recovery` **15/15**（新增 `configurable snapshot interval
(T8.2)`：钳制 5 例 + 自定义 500ms/5000ms 窗放行/拦截 + 旧签名=2s）；
`check-editor-recovery` 20/20、`check-recovery-ui` 真 PTY、`test-tui` 47、
计数 3904、docs/modules/结构门全绿。

### T8.2 补 5：快照写盘异步化 + 删除竞态收口

卡片「不阻塞输入（异步）」原未做：1MiB 同步 `EditorRecoverySave` 在共享机实测
65~87ms，每 2s 一拍会卡一次输入。**复用** loop 既有 `TTaskManager` 任务模式
（与 `TLoopSaveJob` 同形，零自建线程），新增 `TRecoverySaveJob`
（`loop.services`）：主线程只投递 (Dir, Rec)，worker 调 `EditorRecoverySave`
（内部 core 原子写 temp+fsync+rename，崩溃不半写）；`Pump` 交付一次、
`WaitDone` 退出前排空、`Shutdown` = `ShutdownAndWait`。

**异步化引入的真实竞态（已修）**：用户保存成功 → `EditorRecoverySaved` 删
swap，若在飞快照随后完成会把脏 swap 写回。修：删除前先 `WaitDone` 排空
（保存成功路径 + 恢复/丢弃路径两处）。投递采用「乐观推进 lastMs/hash +
Pump 失败清哈希重试」的 fail-soft，不静默丢拍。

**门测（确定性，不靠固定延时）**：
- `test_loop` **135/135**（原 134 + 1）：`recovery async race closed (T8.2)`
  用 `Busy` 探针循环撞「在飞窗口」→ 走保存成功路径 → **等 worker 真正落地**
  后再 Scan，断言 swap 不复活（正控 25ms）。
- **负控精确红**：去掉 `WaitDone` → `no swap resurrected after save-delete
  (race closed): expected 0 actual 1` → 还原 135/135 绿。
- 后门：`FireRecoveryTickForTest(AWait/AForce)`、`FireRecoverySavedForTest`、
  `RecoveryJobBusyForTest`、`WaitRecoveryJobForTest`（测试专用，产品路径零
  等待、UI 零阻塞）。

**回归**：`test-tui` 47 绿套件、`check-recovery-ui` 真 PTY、
`check-editor-recovery` **20/20 真 SIGKILL 矩阵**（异步后仍无半写）、
`check-editor-1m` 12/12、`accept-0.1.0` 18/18、结构门 PASS（FROZEN 未增）、
docs/计数 **3905** / allowlist 3230 / modules / diff 全绿。

---

## T3.8 截断 helper 单源（2026-11-12，目标「复用度 · 完整性」）

recon：`TuiEllipsize` 已由 R-B17 下沉到 `code888.shared.textfit`（内部
`StringDisplayWidth` 判宽 + core `TruncateToWidth` 截断 + 省略号），
`session.view.geom/status`、`statusproc`、`scrollback.projection` 已复用；
`editor.view`/`editor.find` 用 core `TruncateToWidth`。**唯一残留真重复**：
`editor.complete.EditorSignatureFormat` 按 `System.Length`（**字节数**）截断
签名参数——300 个 CJK 参数只留 159 字节 = **53 个汉字**（显示宽仅 ~118），
内容被砍掉近一半，且宽度语义与其它路径不一致。

**修**：改为 `TuiEllipsize(AParams, CODE888_TUI_EDIT_SIGNATURE_MAX)`（显示宽度
160 列 → 保留 **79 个汉字**，实测显示宽 170）；`complete.pas` FROZEN
**1347 → 1345 行**（真实减量 2 行），结构门基线下调并 PASS。

**门测（关键：上界 + 下界双断言）**：`test_editor` 108/108。仅断言「不溢出」
会**假绿**——旧字节截断反而更窄（118 ≤ 180），真正缺陷是**内容被砍太多**。
故加下界 `display_width >= 150`：
- 正控（显示宽截断）170 ≥ 150 ✓
- **负控（旧字节截断）118 < 150 → 精确红**
  `CJK truncation keeps near-full width (not byte-truncated)` → 还原绿。

**门**：`test-tui` 47 绿套件、`check-editor-1m` 12/12、`accept-0.1.0` 18/18、
结构门 12 严格 + 4 冻结（complete 1345L）、docs/count/modules/allowlist
（edges 3231）/diff 全绿。

---

## T3.6 弹层外壳单源 + T8.5 快照收口（2026-11-12，目标「复用度 · 稳定性」）

### T3.6：弹层手绘边框为零（已达成 + 加守护）

recon：弹层（commands/problems/picker/lspinfo/modal/review/confirm）全部走
`code888.tui.modal` 的 `ModalRenderBox/Footer/Track`；`session.view.modal` /
`view.picker` 里唯一的框线字面量是**注释**，`session.pas` 的 51 处是分节注释
`── … ──`，`view.panel`/`frame` 的框线是**常驻工作区边框**（不属弹层）。
→ DoD「手绘边框代码为零」达成（mermaid 的框线是图形渲染，不属弹层）。

**加守护（防回退）**：`check-duplication.sh` 复用既定 `strip`（剥注释）
骨架，对 5 个弹层文件断言实现体内不得出现 `╭╮╰╯┌┐└┘═║`；负控在
`view.picker` 插 `const kNegBox='╭'` → 精确红
`DRIFT: ... 手绘弹层边框（T3.6 外壳单源 = code888.tui.modal）` → 还原绿。

### T8.5：快照过时 + 捕获 flake（如实）

`check-tui-snapshots` 8 场景漂移。归因：快照是 **11-04** 旧版，而
`60f3a8d1`（R-B17 截断单源）在 11-12 改了 `view.status/geom/statusproc`
渲染未重生成快照；另 `R931`（T4.1 L5）给 `editor_probe --find` 加了
`regex=/case=` 字段也未同步快照。

**首次 `--regen` 差点写坏快照**：4 个探针二进制（`layout_rect_probe` 等）
未编译，快照被写成「没有那个文件或目录」；**人工审阅 diff 发现并全部还原**
（这正是卡片「diff 人工审阅后单独提交」的价值）。编译探针后重生成，真实
变更仅 **2 个**（`editor-find` / `editor-external-change` 新增 `regex=0 case=0`），
合理。

**捕获 flake**：3 跑 1 绿，不同场景偶发 `empty capture`。根因：探针是
55MB 静态二进制，共享机 load>20 时加载+首帧可超原 4s 轮询上限。修：轮询
4s→**9s**（仍「空即 FAIL、永不写空快照」，不放宽门）。修后 3 跑 2 绿、
再跑 65 场景全绿。剩余偶发归因共享机负载，如实记录。
（一次自查：注释误用 Pascal `{ }` 导致 shell 语法错，已改 `#`。）

**证据**：`check-tui-snapshots` **65 场景全通过**、`check-duplication` rc=0、
`test_loop` **135/135 ×3**、`test-editor` 108/108、docs/modules/结构门/
计数/diff 全绿；`test-tui` 并发高负载下偶发 2 腿时序红（`cancel` /
`rename bound via exit`），单跑 3 次全绿。

---

## T3.7 registry 与 src 一一对应（2026-11-12，目标「模块化」）

机器检查（registry 模块 ↔ src 前缀双向覆盖）发现**真实缺项 2 个**：
`code888.shared.shell`（248 行，X1 shell 启动表纯单源）与
`code888.shared.text`（127 行，X4 换行/BOM 纯单源）**未归入 registry 任何
模块**（反向无 STALE 行）。

**修**：按既有 `shared/*` 形态补两行登记（L2 底座、`layer()`=1 叶、
零 IO、零 code888 依赖、依赖与职责如实写明）。补后 **32 模块 / 329 单元
/ 未覆盖 0 / 无过期行**。

**加机器守护（防未来漏登记）**：`check-modules.sh` 末尾新增
`registry coverage` 相位——每个 `code888.*` src 单元必须被
`docs/module-registry.md` 某模块行前缀覆盖，漏登记报 `UNREGISTERED`；
registry 有行但 src 无对应单元报 `STALE-REGISTRY`，两者都红。
**负控**：临时建 `src/code888.negtest.pas` → 精确红
`UNREGISTERED: code888.negtest（未归入 module-registry 任何模块）` →
删除后 `check-modules` rc=0 绿。

**证据**：`check-modules` PASS（含新相位）、`test-tui` 47 绿套件、
`check-tui-snapshots` 65 场景、1m 12/12、accept 18/18、docs/duplication/
结构门/计数/diff 全绿。

---

## T3.2 纯逻辑下沉：`TrimTrailingInRange`（2026-11-12，目标「模块化」）

**为什么这一刀**：`session.editor` 6217 行是 FROZEN「只许减」基线，但硬拆装配层
会撕裂 88 个字段的页控不变量。改为**数据驱动找真候选**：对 229 个页控方法做
「结构字段耦合度 × 方法体行数」扫描，`TrimTrailingInRange` 是 **61 行 / 0 字段**
的纯函数伪装成方法（只读参数、零 `F*`），属于典型「纯逻辑未归位」。

**下沉 + 顺手修两个真缺陷**（不是搬代码）：

1. **off-by-one**：输入偏移来自 core `TTextBuffer.LineStart`，是 **0-based**；
   Pascal string 是 **1-based**。旧实现直接 `AText[LP]` 比较/切片，范围从行首
   起时把行首字节并进「前缀」，**整行空白（TAB/空格）漏删首字节**。
   门测把这一点钉死：`'a'+#10+#9+#10+'b'` 选中间整行空白 → 旧实现
   `expected 1 actual 0`（负控精确红），新实现删净。
2. **O(n²)**：旧实现逐行 `ANewText := ANewText + Copy(...)`，大范围裁剪是二次
   装配。改为 core `IStringBuilder` 一次线性拼装（`nextpas.core.text.builder`
   放 implementation uses，不污染接口依赖序）。

**归位**：`EditorTrimTrailingInRange` 进 `code888.tui.editor.doc.pas`（纯函数单元，
与 `EditorRTrimWhite`/`EditorCommentToggle*` 同层），页控只保留 buffer 编排与
选区→行区间换算。`session.editor` **6217 → 6154（-63 行）**，`editor.doc`
638 → 708（仍 < 800 严格门）。

**门测**（`test_editor` 108 → **109**）：全范围 / 只相交行 / 空文本 / 零区间 /
负起点钳制 / CJK 不撕 / 行首缩进保留 / **整行空白删净** / 幂等。
负控：恢复旧 off-by-one → `whitespace-only line changed: expected 1 actual 0`
精确红；还原后 109/109 绿。

**证据**（rebase 到 `699a70bf` 后全量重编）：`make code888` rc=0；`test_editor`
**109/109**；`test-tui` **47 套件**；`test-lsp-actions-wiring` **9/9**（真实
`TrimTrailingWhitespace` 走下沉函数）；`check-editor-structure` PASS（**6154L/229M**，
`complete.pas` 1345）；`check-recovery-ui` **rc=0 八项全 True**；`check-modules`
PASS（allowlist v2 fresh，edges 3233）/ `docs-check` / `gen-test-count --check`
（**3913**）/ `check-duplication` / `git diff --check` / `accept-0.1.0` 全绿。
`check-editor-1m` 首跑 rc=2（共享机负载时序红），隔离复跑 **PASS 12/12**，阈值未动。

**外部阻塞观察（不改写者文件）**：干净 HEAD 上 `code888 tui` 在**全新机器无
config** 时启动即崩——`ACfgObj=nil`，`TConfig(nil).GetOrigin` 解引用 nil
（`config.pas:664` ← `launch.pas:567`）。已用真 PTY 复现（EAccessViolation 栈）、
并用两条旁证钉死范围：① main 工作树里并行写者的 R-B27b WIP（未提交）加
`ACfgObj <> nil` 守卫后同源码可启动；② 在探针 HOME 放任意合法 config 后同一
二进制正常启动。`check-recovery-ui` 的探针刻意用**全新空 HOME**，因此该门在原基线上必红——
这不是 T3.2 回归：用 `permission.profile="read-only"`（免信任档确认）跑同一
探针，`RECOVERY_UI_E2E=True` 八项全 True。R-B27b 已在 `699a70bf` 落地；本刀
rebase 到该基线后复跑 `make check-recovery-ui` **rc=0，八项全 True**。
本轮**不重复写同一守卫**（避免与写者冲突）。

---

## 门禁补洞：allowlist body 漂移纳入 `check-modules`（2026-11-12）

**发现的洞**：`module-allowlist.txt` 的 body 是 uses 图的机器投影，
`module-allowlist-regen.sh --check` 早已能判漂移，但**没有任何 Make 目标调用它**。
实证：`699a70bf`（R-B27）新增 `session.subviews → tui.base` 边后，`make check-modules`
仍 PASS，只有单独跑 `regen --check` 才 rc=1。本刀自己也曾踩到同一洞（rebase
后 T3.2 提交前才发现）。

**修法（不加第二套比较逻辑）**：`check-modules.sh` 新增
`allowlist_body_fresh_gate()`，在**全量路径末尾**与 `MODULES_ALLOWLIST_ONLY=1`
快速通路各调用一次 `module-allowlist-regen.sh --check`（复用再生成单源）：

- PASS → `allowlist body freshness PASS — module-allowlist: body 最新 — edges=…`；
- 漂移 → `ALLOWLIST-STALE: …` + 差异尾巴 + 修复命令，默认 enforce 判红；
- `MODULES_ALLOWLIST_ENFORCE=0` → 只报不拦（与 allowlist v2 同口径）；
- 快速通路新增成本实测 **0.67 s**（整段 0.80 s，仍 ≤5 s 预算）。

**证据**：`make check-modules` **rc=0**（`PASS (all rules + allowlist v2 + body fresh)`，
edges=3233）；`MODULES_ALLOWLIST_ONLY=1` **rc=0 / 802 ms**；**负控**：往 body 追加
一条重复行 → `ALLOWLIST-STALE` 精确红（make rc=2）；还原 → rc=0；
`MODULES_ALLOWLIST_ENFORCE=0` 同输入 **rc=0** 但打印 `ALLOWLIST-STALE … 只报不拦`
（证明只报档没被新门变成硬门）。文档同步 `docs/design-conventions.md` §4 机器源段。

---

## `check-editor` 聚合扩到 13 门：空 HOME 启动纳入（2026-11-12）

**为什么**：R-B27b 修的 P0（全新机器无 config → `TConfig(nil)` 解引用）是
「装好就用」最严重的一类故障，但**没有任何聚合门覆盖它**——`check-tui-pty-fast`
跑的是 `editor_probe` 不是 `tui` 应用；`tui-load-gate` 是 bench 时序门，不进
`test-full-inner`。唯一覆盖真实 `code888 tui` 空 HOME 启动的
`check-recovery-ui`（T8.2 真 PTY，八项断言）此前**没有被任何聚合门引用**。

**改法**：把 `check-recovery-ui` 加进 `make check-editor` 依赖链
（**12 → 13 门**），聚合行改为
`PASS (aggregate 13 gates; incl. empty-HOME TUI startup via recovery-ui)`。
不新建第二套启动探针——复用既有真 PTY + 真 swap + 八项断言的单源。

**证据**：`make check-editor` **rc=0 / 13 门 PASS**，日志内
`STARTUP_HINT_VISIBLE=True`、`RECOVERY_UI_E2E=True`。
**负控（复现历史 P0）**：临时把 R-B27b 的 `if ACfgObj <> nil then` 改成
`if True then`（其余逐字节不动）→ 重建 `code888` → `make check-recovery-ui`
**rc=2**、`STARTUP_HINT_VISIBLE=False`、`RECOVERY_UI_E2E=False`；
逐字节还原 + 重建 → **rc=0 / 八项全 True**。说明聚合新增依赖确实能抓住
「空 HOME 启动即崩」，不是只挂在图上。

---

## T3.2 L5：gutter 几何/行号格式化下沉（2026-11-12）

**动机**：`Gutter` 宽计算与无分配行号格式化是**零状态纯函数**，却挂在
FROZEN 的 `session.editor` 上；渲染与鼠标列寻址都依赖它，属于「列坐标换算
与绘制口径不得分叉」的契约面（E3-T2），放在装配层既难单测又占预算。

**改动**：新增纯叶 `code888.tui.editor.gutter.pas`（`EditorDecToChars` /
`EditorGutterWidthFor` / `EditorGutterWidth`），只依赖
`TTuiEditorOptions`；`session.editor` 删 3 个函数（含重复注释）并改调下沉
实现。**`session.editor` 6154 → 6094 行、229 → 228 方法**（FROZEN 基线同步
下调 6094/228）。`EditorDecToChars` 顺手对负值 fail-soft（按 0 写，避免
越界；行号只用非负值）。

**证据**：`test_editor` **109/109**；结构门 PASS（12 严格 + 4 冻结，
`session.editor=6094L/228M`）；`check-modules` PASS（allowlist v2 fresh，
新增 3 条边：`session.editor→gutter`、`gutter→editor.options`、
`gutter→core.base`）；docs/计数（3913）/duplication/`check-editor` 全绿。
**负控**：把下限 `Result < 3` 改成 `< 2` → `test_editor` **101/9** 红
（gutter 宽度/鼠标列寻址腿），逐字节还原 → 109/109 绿。

---

## T7.4 L1：git gutter（工作区 diff 逐行标记，2026-11-13）

**范围**：先做卡片实现顺序里的第一步 **gutter**（C8 差距：无 VCS 装饰）。
多文件审阅队列仍卡 T5.3 多缓冲（core `main` 脏），语义 diff/冲突视图/blame
不在本刀，如实留在 T7.4 WIP。

**分层（关键裁决）**：

- **纯模型** `code888.tui.editor.gitmark`：hunk 行号 → 逐行标记位图
  （`egmAdded/Modified/Deleted`），零 IO/零 git 依赖；删除点标记**后一行**、
  EOF 回退最后一行、删除不覆盖同行的增改（10 组矩阵门测）。
- **取数窄口** `code888.tui.runtimeport.TuiEditorGitDiffHunks`：仓库发现/
  打开/diff 全经 `workspace.git` 只读包装，**不在 editor family 里直连
  workspace**（check-modules 的 `T7-EDITOR-DEEP` 规则；最初放
  `editor.gitdiff` 被门禁精确拦下并改正）。异常/非仓库/路径不在仓内 → nil。
- **workspace.git 加法**：`DiffWorkdir(ARef, AUnified, APaths)`（`git diff
  <ref>` 语义：ref vs 工作区+index），复用 `DiffWorkingTreeEx` 与 `FlattenDiff`；
  unified=0 + 单文件过滤给 gutter 用。命名避开门禁的旧口 `DiffWorkingTree`。
- **页控**：`FGitMarks` + `SetGitMarks/ClearGitMarks`；gutter 符号优先级
  **诊断 > git > 本面变更标记**（诊断仍是最高优先，不被 VCS 标记盖掉）；
  Open/Close 清标记，不跨文件残留。
- **loop 装配**：开面成功 / 保存成功 / 外编应用后 `RefreshEditorGitMarks`；
  回调未注入（git 不可用）= 清标记，编辑器零影响。

**证据**：

- `test_editor` **113/113**：新增 4 腿——纯矩阵（10 断言）、页控渲染
  （真 TBuffer cell 断言 `+`/`~`/`_` + 重开清空 + **诊断 sign 优先于 git**）、
  桥接真仓库（unified=0 行号）、**装配闭环**（loop 开面 → 真仓库 diff →
  页控 1 个标记；去掉回调 → 0）。
- `test_git` **41/41**：`DiffWorkdir` unified/pathspec/增删行/新侧行号。
- **负控 3 组**：① `DiffWorkdir` 忽略 `AUnified` → `new-side start expected 2
  actual 1`；② loop 去掉开面刷新 → `open pushes real git marks expected 1
  actual 0`；③ `DecToChars` 下限 3→2 → 宽度/鼠标列寻址 9 腿红（L5 已记）。
  三组均逐字节还原后全绿。
- `test-tui` **47 套件**、`check-editor` **13 门**（含空 HOME 启动）、
  `check-editor-1m` **12/12**（typing 路径零改动）、`check-modules` PASS
  （edges=3240）、docs/计数 **3922**/duplication 全绿。

**顺手去重（同文件净减）**：`session.editor` 里的 `EditorBarPasteDigits` 是
**生产零调用**的死代码，而 `findbar.ApplyPaste` 另有一份内联 O(n²) 数字过滤
并注释「与 EditorBarPasteDigits 同口径」。把两份合并为
`findbar.EditorBarPasteDigits` 单源（线性预分配），`ApplyPaste` 改调它；
连同 `EditorBarPasteSanitize` 一起下沉纯层。**FROZEN 6094 → 6091 行**
（净减 3；即本刀功能 +55 行被去重/下沉抵消），基线同步 6091/231。

**性能实测（本仓真实数据，独立探针）**：`OpenRepository + DiffWorkdir`
（unified=0 + 单文件过滤）20 次共 **75 ms（avg 3 ms）**——开面/保存同步取数
可接受，不需要为 gutter 引入工作线程。对照 `Blame(APath)`：3k 行文件
**avg 2.4 s**、6k 行文件 **avg 0.96 s**（libgit2 全文件归属）——这证实
「当前行 blame 必须异步 + 缓存」，**不接受同步首帧卡顿**，故不在本刀硬做。

**仍未做（T7.4 保持 WIP）**：多文件 patch 队列（前置 T5.3 BLOCKED）、
语义 diff/外部冲突三方视图、当前行 blame（异步 + LRU；实测必须异步）、
多 agent 同文件串行。

---

## T7.4 L2：当前行 blame（异步 + 单条缓存，2026-11-13）

**为什么异步**：`workspace.git.Blame` 实测 3k 行 **2.4s** / 6k 行 **0.96s**
（libgit2 全文件归属），同步放 UI 线程会首帧卡死。取数落地为
`BlameLine(path, line, out info)`（一次 blame + `CommitByHash` 取
作者/摘要），并新增 `TLoopBlameJob`（`TTaskManager`，单飞、结果
release/acquire、`ShutdownAndWait` 排空）把计算移出 UI 线程。

**用户路径**：命令面板 `/editor.blame`（第 18 项）→ loop 读
`EditorFile.Editor.CaretByte → LineOfByte + 1` → 异步 → 完成经 `SetCopyHint`
显示 `L<行> · <sha7> · <作者> · <摘要>`；同 path+line 复跑走单条缓存，
开面/保存/外编失效。分层：格式化纯叶 `editor.blame`（零 git）+ 取数窄口
`runtimeport.TuiEditorGitBlameLine`（经 `workspace.git`），不破
`T7-EDITOR-DEEP`。

**证据**：`test_editor` **115/115**（格式化矩阵、作业真仓库、命令闭环
`efEditorLspCommand → 异步 → hint` 含 `blame seed`/`L1`）；
`test_editor_commands` **7/7**（18 项）；`test_git` **42/42**
（BlameLine 归属/越界/缺路径）；`test-tui` 47 套件、`check-editor` 13 门、
1m 12/12、`check-modules` edges=3247、计数 **3925**。
**负控**：`BlameLine` 行匹配 off-by-one → `line 1 attributed` 红；去命令分派
→ `hint shows computing` 红；均逐字节还原绿。

**仍未做（T7.4 WIP）**：多文件 patch 队列（前置 T5.3 BLOCKED）、语义 diff/
外部冲突三方视图、多 agent 同文件串行；blame 显示为瞬时 hint（非常驻页脚，
常驻需状态条段位契约）。

---

## T7.4 L3：磁盘 vs 缓冲区冲突 diff（2026-11-13）

**复用而非新造**：diff 引擎用 core `nextpas.core.diff`（Myers/unified），
交互用既有 T7.1 审阅面板（逐 hunk 接受/拒绝 + 单撤销步）。新增只有
「文件头 + 围栏 + 磁盘读取/形状解码」薄装配。

**行为**：`/editor.diffDisk` → 读磁盘（`FWork.ReadFileText`，8MiB 帽）→
`FileShapeDecode` 归一（编码/EOL/BOM，防 GBK/CRLF 整篇误判）→
buffer→disk 补丁 → 审阅面板；`y` 全部采用磁盘、空格逐 hunk 反选、`n` 拒绝、
Esc 中止；应用后缓冲区 dirty，保存按原文件形状回写。无差异明确提示。

**证据**：`test_editor` **117/117**——纯矩阵（修改/追加/删除/空缓冲/CRLF
等值/CJK/围栏）+ 命令闭环（**两 hunk 逐段合并**：反选第一段、只采用第二段；
再跑剩 1 hunk；全接受等于磁盘；一致提示）；`test_editor_commands` 7/7
（19 项）；`check-editor` 13 门；1m 12/12；`check-modules` edges=3252；
计数 3927。
**负控 2 组**：去命令分派 → `hint reports open` 红；方向反
（disk→buffer）→ `only hunk 2 takes disk` 红；均逐字节还原绿。

**仍未做**：多文件队列（T5.3 BLOCKED）、自动化三方合并策略、多 agent 串行。

---

## T7.4 L3b：三方安全合并（2026-11-13）

**动机**：L3 默认全选，`y` 会整篇覆盖本地未保存编辑。**不做 diff3**
（core 无该算法、core main 脏不能反哺）：用 `base→buffer` 本地改动区间做
保守预选，只有无重叠的 incoming hunk 自动选中。

**实现**：loop 记 base（开面/保存成功/外编应用更新，关面清空）；纯叶
`EditorLocalChangeRanges` + `EditorRangesTouch`（Myers 编辑脚本 → 1-based
区间/边界；同位置删除+插入合并）；`/editor.mergeDisk`（20 项）逐个
`SetAccepted`；hint `N 安全 / M 冲突`；base 未知全留空。

**F5 语义订正（勘误）**：曾误判「F5 从未绑定」——实际页面 `Key` 里早有
`kcF/F=5` 分支：干净面 = 重载（`efFileOpen`），脏面 = 「有未保存改动：先
保存」死路。本刀保留干净面重载，仅把**脏面**改为安全合并（loop 在
`EditorDirtyKind=1` 时先接走；命令面板/审阅面板开态不抢键），页头改为
「外部已变更 F5 重载/合并」。

**证据**：`test_editor` 119/119（纯矩阵 + 命令闭环：本地行首插入 X、磁盘改
1/10 行 → 1 安全 / 1 冲突 → y 后第 10 行取磁盘、第 1 行保留 X；F5 再开
→ 0 安全 / 1 冲突）；
`test_editor_commands` 7/7（20 项）；结构门 PASS；edges=3275；计数 3931。
**负控**：`EditorRangesTouch` 恒 False → 2 腿红；去分派 → 安全合并腿红；
均逐字节还原绿。

**未做**：多文件队列（T5.3 BLOCKED）、真 diff3 拼接（需 core 反哺）、
多 agent 串行。

---

## T7.4 L3c：磁盘 diff 异步化（2026-11-13）

**问题**：L3/L3b 在按键处理里同步算 Myers；实测 50k 行/1000 处改动
**1.27s**，会冻 UI。**修复**：新增 `TLoopDiskDiffJob`（TTaskManager，单飞/
排空/`FReady` release-acquire），worker 只算纯叶函数；命令/F5 只投递并回
`计算中…`，OnTick 交付后开面板；版本闸取消过期快照；base 未知仍全留空。

**证据**：`test_editor` **120/120**（stale 腿 + dispatch 返回时仍「计算中」）；
`test_editor_commands` 7/7；结构门 PASS；`check-modules` edges=3275；计数
3934。**负控**：去版本闸 → stale 腿红；去 OnTick 泵 → 3 腿红；均还原绿。

**未做**：多文件队列、真 diff3、多 agent 串行。
