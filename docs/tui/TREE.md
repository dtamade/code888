# 消息响应树设计（M13 · TREE）

> 状态：活跃（设计 v1 + S22/S39-S44 落地记录；S43/S44=08-14 见 CLOSEOUT-M13 §2.4）· 用户消息 → 其全部响应的父子关系
> 关联：protocol（TMessage/TPart/TStreamDelta）· S4 块流 · VIEWS.md（块渲染）· WORKBENCH.md
> 权威落点：`code888.tui.tree`（派生树，纯函数可单测）；不修改 protocol 与块流模型

## 0. 设计目标

1. **显式父子**：一条用户消息 → 其子树（思考/工具调用/工具结果/子代理/最终答复）
   全部有归属——UI 可做语义级展现（折叠/模态/导出/拷贝/统计）。
2. **不破坏现有层**：块流（S4 前缀和定位/增量渲染）与协议**零改动**；
   树是投影期派生的**索引结构**，叠加在块流之上。
3. **一切纯函数**：树构建/查询/导出可单测。
4. **可挖掘方向开放**：本设计落定核心（折叠/模态/导出/拷贝），
   其余方向（统计/对比/搜索/分叉）列清单，按产品优先级后续开发。

## 1. 响应树模型

```pascal
TRespKind = (rkRoot, rkCommentary, rkTool, rkFinal);

TResponseNode = record
  Id: string;                 { 消息 Id }
  ParentId: string;           { 归属根（用户消息 Id）；根节点 = 自身 Id }
  Kind: TRespKind;            { 节点角色 }
  ToolName: string;           { rkTool：工具名 }
  Subagent: Boolean;          { 该工具节点产出子代理（子树标记） }
  BlockFirst, BlockLast: Integer;  { 块流线性范围 [first, last] }
  TokensUsed: Int64;      { token 总量（Budget.TokensUsed=Input+Output，protocol L1543） }
  Failed: Boolean;            { 子树内存在失败工具（错误路径标记） }
  DurationMs: Int64;          { 子树耗时（快照时间戳派生） }
end;

TResponseTree = record
  Nodes: array of TResponseNode;   { 按块序排列（BlockFirst 单调） }
  RootIndex: array of Integer;     { 根节点下标（用户消息） }
  { 查询：}
  function RootOf(ABlockIndex: Integer): Integer;   { 块 → 根（二分） }
  function SubtreeOf(ARoot: Integer; out V: array of Integer): Integer;
  function Summary(ARoot: Integer; AMaxWidth: Integer = 0): string;
    { 折叠摘要（1 行）；AMaxWidth≤0 不裁剪（S42 增强） }
end;
```

- **S42 `TSubtreeStats`**（跨 `SubtreeStats(ATree, ARoot)` 单遍聚合 [ARoot, 下一根)）：
  Nodes（含根）/ Tools / FailedTools / Finals（**预留字段**，当前消费方 Summary、模态脚注均不展示）/
  TokensUsed（**总量** = Input+Output）/ BlockCount（子棵内非空块数 = Σ max(0, BlockLast−BlockFirst+1)）。
- **S42 `FormatTokensCompact`**：整数 half-up 就近舍入、大写 K/M/B/T、<1000 原样、负值钳 0、
  2 位小数路径 LDec<10 左补零（1050→'1.05K'）、999999→'1000K' 属预期进位。

- 构建：`TuiBuildTree(Snapshot) → TResponseTree`（纯函数）。
- 不变式：`RootOf` 用 `BlockFirst` 前缀二分 O(log n)；
  节点 `BlockFirst` 单调递增（树序 = 块流序，无乱序依赖）；
  **BlockFirst 非递减（零块节点允许相等）；零块消息 → BlockFirst=BlockLast+1（倒置区间）**。

## 2. 建立规则（归属判定）

遍历快照消息，顺序关联（turn 语义）：

| 消息 | 归属 | 说明 |
|------|------|------|
| mrUser | 新根（rkRoot） | 下一条 user 之前的所有消息归属此根 |
| mrAssistant（mpFinalAnswer） | 最近根 | rkFinal（最终答复） |
| mrAssistant（mpCommentary） | 最近根 | rkCommentary（思考/中间话） |
| mrTool | 最近根 | rkTool；ToolName 来自 part |
| 子代理输出 | 最近根 + Subagent=True | 由工具结果的子代理标记判定（T1 后协议扩展） |

- 根不存在（快照以响应开头，如续跑中途加载）→ 合成隐式根
  （ParentId = 首消息 Id，Kind=rkRoot，显示「… 续」）。
- 工具配对（tool_call → tool_result）复用 `TStreamDelta.BlockId`/part 关联
  （协议已带）——树节点不复制配对逻辑，只记范围。

## 3. UI 展现

### 3.1 对话块折叠/展开（树级折叠）

- 用户消息块 = **树节点**；折叠 → 其子树渲染为 1 行摘要：
  `❯ <用户消息首行> · 12 响应 · 1 工具 · 1✗ · 8.2K tok（Enter 展开）`（Summary 派生）。
  - 段序：N 响应 → K 工具 → F✗ → M tok；**零值项省略**；N=子树响应数（Nodes−1，不含根）；
    token 为**总量**（TokensUsed=Input+Output），FormatTokensCompact 统一大写 K/M/B/T；
    失败标记计数前置 F✗；示例用具体数字，不用元变量。
- 折叠状态：`TTuiState.FoldTree: set of string`（根 Id）；持久化 = 会话文件
  `ui.json`（S41 定案未决 3：`{"v":1,"folds":[...]}`，与 events/meta 同目录）。
- 与现有 kind 级折叠（VIEWS.md §5.1）**两级共存**：树级折叠 = 语义折叠
  （整棵子树），kind 级折叠 = 渲染装饰（块内截断）——互不干扰。
- 展开：scrollback 焦点 + Enter（点击块头同效——点击已切焦点，LAYOUT.md §6）。

### 3.2 点击对话块 → 模态窗口（对话操作）

- 点击（或选中后 Enter）用户消息块 → 覆盖层模态（WORKBENCH/覆盖层机制）：
  ```
  ╭─ 对话 m-3f2a ─────────────╮
  │ 1 用户消息（首行）          │
  │ 2 思考        ··· 2 段     │
  │ 3 ▸ bash     1.2s  · 1.1K tok
  │ 4 ✗ grep     0.3s  · 失败  │
  │ 5 答复       640 tok       │
  │ 4 响应 · 2 工具（1 失败）· 1.7K tok · 5 块    │
  │ ─────────────────────────  │
  │ [拷贝] [导出] [搜索] [折叠] [关闭] │
  ╰────────────────────────────╯
  ```
- 内容 = 子树摘要（节点行：kind 图标 + 名称 + 耗时/token + 失败标记）。
- 动作：
  - **拷贝**：子树 → 纯文本 → core `TClipboard`（OSC52 链，LAYOUT.md §7.4）。
  - **导出**：子树 → Markdown（用户消息 + 工具 + 结果 + 答复，围栏标记语言）；
    写到剪贴板或文件（文件写走 core.io，D27）。
  - **搜索**（S43）：对该根子树按关键字过滤（匹配面=节点 SearchText 消息全文 +
    仅 rkTool 并入 ToolName；正/反向大小写不敏感=UTF8ToLower；纯子串零评分零排序）——
    搜索子模态框高 4+max(1,min(命中数,8)) 上限 12、底部锚定，↑↓ 选命中（不回绕）、
    Enter 关模态+跳到命中节点块首行、零命中/空查询 Enter 与空查询 Backspace 均 no-op、
    Esc 两段（先退搜索回动作栏、再关模态）。
  - **折叠**：切换 FoldTree。
  - 关闭：Esc/Enter（默认动作「拷贝」由 Tab 选中后 Enter——未决 2）。
  - 失败子树另有「定位 ✗」（S39）：跳到子树首个失败工具节点。
  - **对比**（S44）：动作栏「diff」→ 对比子模态两阶段——picker 列出另一根
    （候选=RootIndex 剔除当前根、初始选中上一根，↑↓ 不回绕、Enter 一次计算进
    result、Esc 回动作栏）；result 视图底部锚定 4+max(1,min(记录数,8))：
    统计行『N 步 · K 同 · L 删 · M 增』（零值省略、恒显 N 步）、步骤行
    =/−/+ ▸ 工具名（失败 · ✗、token 尾缀，选中高亮）、无差异态（Dropped=Added=0
    含双空）显示 'no differences' 不逐行 '='、[jump] 无差异时 dim 且 Enter no-op、
    Enter 选中步 = 单键原子『复位对比态→关模态→taScrollToRow』、Esc 两段
    （result→picker→动作栏）。对比面 = 子树内 rkTool 序列 (ToolName, Ok) 精确相等
    （与 S43 全文搜索正交：对比=结构语义、搜索=文本语义）；纯函数 `TuiDiffSubtree`
    （公共前后缀剥离 + 中缀 LCS DP，n·m>1e6 降级『左删+右增』近似，容量写保护、
    越界/负根全零）。跨会话对比见 F-series 跨会话 diff 真入口
   （`docs/remediation.md` F-series 章 Wave 4c：`RebuildCrossDiff` 双面 picker→result；
    S43 `ARoot=-1` 冻结纪律限子树搜索域内，不约束跨会话入口）。
  - **分叉**（FH-D2-①）：动作栏「fork」→ fork picker（候选=当前树用户消息 id 倒序最新在前，↑↓ 不回绕、Enter 经 `ForkRunAtSel` 执行；成功 `efResumeSession` 跳新会话，失败 `efStatusNote` 载 `ForkLastError` 留 picker；空候选诚实 'no targets'，Enter 静默 no-op；Esc 回动作栏选中落 fork）。恒可见（会话级动作）。
  - **跨会话对比**（FH-D2-①）：动作栏「xdiff」→ 跨 picker（候选=门面 `ListSessionsRecent` 近 12 会话剔除自身与隐藏，↑↓ 不回绕、Enter 一次计算进 result）→ result（统计行 + `=`/`-`/`+` 行 + 无差异空态 'no differences'，与 S44 result 同形；数据源为 `RebuildCrossDiff` 文本面镜像）；result Enter 关模态回动作栏（选中落 xdiff），Esc 两段（result→picker→动作栏）。恒可见（会话级动作）。
  - **断点**（P3-bptui）：动作栏「breakpoint@4」→ 调用选择器（候选=快照派生 `TuiBreakpointCands`——根消息起至下一 mrUser 区间内 tool_use，input 原文直通；↑↓ 不回绕、Enter 装配 `efBreakpointSet` 载荷 `tool#10input` 关 picker 回动作栏；空候选诚实 'no targets'，Enter 静默 no-op；Esc 回动作栏选中落 breakpoint）。恒显（调用级动作，与 fold 内容组相邻）。
  - **断点面板**（P3-panel row5）：右栏只读（Tools 与 Subagents 之间侧栈槽；行=Id+启停位，`BreakpointListNote` 同形；空表标题+`no breakpoints` 占位；cap=False 全块 Dim 灰显行文不变；与 Side 同 tick 同分支，`UpdateBreakpoints` 回填）。
  - 动作栏尾部连续隐藏：无失败 → 藏「diff」；单根 → 再藏「locate ✗」
    （count 值域 10/9/8；无失败双根时 locate@8 显示但为 no-op，对比入口仅 count=10
    可达——已知产品限制）。全序：copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9。

### 3.3 可挖掘方向（清单，按优先级）

| 方向 | 说明 | 依赖 |
|------|------|------|
| ~~子树统计~~ **✅ S42 已落地** | TSubtreeStats 单遍聚合 + FormatTokensCompact（大写 K/M/B/T 就近舍入、2 位小数补零）+ Summary 增强（AMaxWidth 预算）+ 模态统计脚注『N 响应 · K 工具（F 失败）· M tok · B 块』；BlockCount=子树内非空块数=Σ max(0,BlockLast−BlockFirst+1)；token 口径=总量；Finals 预留；耗时/TokensIn/子代理数诚实排除（协议无时间戳/无分侧字段/无 Subagent 标记） | 树构建；门测计数见 ROADMAP §8 |
| ~~错误路径~~ **✅ S39 已落地** | 模态「定位 ✗」（失败子树动态动作）+ `FirstFailedTool` 跳转失败点 | 树 + 滚动 |
| ~~树导航~~ **✅ S39 已落地** | Alt+↑/↓ 在根节点间跳转（视口首行定位当前根，边界不回绕） | 树 + 滚动 |
| ~~折叠持久化~~ **✅ S41 已落地** | FoldTree 存会话文件 `ui.json`（重启静默恢复） | config/io |
| ~~对话对比~~ **✅ S44 已落地** | 会话内双根子树 rkTool 序列 (ToolName, Ok) 精确对比（公共前后缀+LCS DP，>1e6 降级近似）+ 对比子模态两阶段 picker→result（统计『N 步·K 同·L 删·M 增』/步骤 =/−/+ ▸/无差异空态 'no differences'/单键原子跳）；纯函数 `TuiDiffSubtree`；入口=动作栏「diff」（无失败藏、单根藏，count=10 可达；D-T6同步10序，单源CONTRACT §42 P3-bptui）；跨会话对比见 F-series（`docs/remediation.md` F-series 章，TUI 跨会话 diff 真入口；旧“文档占位”口径自 F-series Wave 4 起作废）；三仓对照：codex TurnDiff=文件编辑 unified diff（有差异才输出）/opencode 无对话对比（两段式 picker 借交互形状）/grok-build 无工具序列对比（N/A）→ 差异化定位 | 树构建；门测计数见 ROADMAP §8 |
| ~~子树搜索~~ **✅ S43 已落地** | 模态「搜索」动作：匹配面=节点 SearchText（构建期 parts 拼装整条消息全文、part 间 #10、不截断）+ 仅 rkTool 并入 ToolName；大小写不敏感=逐码位 Unicode simple lowercase（core `text.unicode.UTF8ToLower`，不做 full casefold：ß 不折 ss；不 NFC/NFD；非法 UTF-8→U+FFFD；ASCII 快速路径等价）+ 连续子串 Pos，零评分零排序（S26 picker Pos 纯子串范式同构复用；fuzzy 仅 S18 TuiSlashMatch 反例）；纯函数 `TuiSearchTree`（作用域 [ARoot,下一根)、空查询 0、ARoot<0 恒 0 命中——-1 为全局语义文档占位，未来全局搜索须新独立入口）；回车跳转=单键原子『复位搜索态→关模态→taScrollToRow』（与 S39 定位同构）+ 搜索框 4+max(1,min(命中,8)) 上限 12 底部锚定；Esc 两段 | 树构建；门测计数见 ROADMAP §8 |
| 会话分叉 | 根下多分支（branch）——树天然支持，TUI树分叉UI已落地 `RebuildForkCands`/`ForkRun`（FH-D2-① fork picker→run，动作 `fork@6`，空槽先验槽长再 `ForkSessionEx` 空即False且不落盘）；session层 `ForkSession` 物理复制＋`parent_session_id` 溯源已落地（刀18，见 `session/CONTRACT.md` §6.3），F-series分支查询/预览与TUI入口见 `docs/remediation.md` F-series章 | 协议扩展 |

- 当前切片（S22）只做：树构建 + 树级折叠 + 模态（拷贝/导出/折叠/关闭）。
- S22 已落地（2026-08-09）：`code888.tui.tree`（TuiBuildTree + RootOf 二分 +
  Summary/SubtreeOf，纯函数）；块范围由 `TScrollbackModel.MessageBlockCount`
  （空块不产块规则与 ProjectMessage 一致）；树级折叠 = FoldTree（根 Id 集）
  → 渲染层 TreeSpans 截断（不动 TotalRows）；对话模态（dialog <root> 摘要 +
  copy/export/fold/close，↑↓/Enter/Esc）；点击根块开模态、点击摘要行展开。
  门测：test_tree 7/7（归属/多根/隐式根/失败标记/块区间/RootOf/折叠视口映射）；
  test_tui_session 集成 5 项（折叠渲染/模态开/模态键/折叠动作/载荷）。
- S39 已落地（2026-08-12）：`taScrollToRow` 绝对定位原语（smFixed + 钳制下界）
  + 模态动作动态化【失败子树 → 加「定位 ✗」动作，`FirstFailedTool`（tree 静态
  派生 + 失败标记）+ `BlockStartRow`（scrollback 块首行）→ 关模态 + 绝对跳转】
  + Alt+↑/↓ 根级导航（`BlockIndexAtRow0` 定位当前根 → 前/后一根顶，边界不回绕）。
  loop 快速路径同步修正：`TuiMapKey` 对 kmAlt 修饰的 kcUp/kcDown 让位（此前被
  无条件映射 `taScrollBy` 截走，真实终端 Alt+↑/↓ 根导航不可达——smoke 8.4 抓出）。
  门测：test_tree 8/8（+ FirstFailedTool）、test_session 45（+ Alt 导航 + 模态跳转）；
  smoke 轮 8.4a/b 六消息长会话真字节闭环。
- S40 已落地（2026-08-12）：S38 快速路径遗留收尾——TuiMapKey 对无修饰
  kcUp/kcDown 也改为让位 ApplyEvent（此前被无条件映射 `taScrollBy`：多行
  composer 真终端按 ↑ 滚消息而非移光标；且与 S39 同源——kmAlt 分支只是权宜）。
  让位后语境分支接管：空 composer → 滚动（S38 语义保留）、Alt → 根导航、
  有内容 → core IInputEditor 光标移动。门测：test_session 46（断言翻转 +
  TestMultilineComposerUpDown）；smoke 轮 8.6a（粘贴 3 行 → ↑ → X → Enter → X 落
  第 2 行，判负断言）+ 8.6b（空 composer ↑ 仍滚动，防回归）。
- S41 已落地（2026-08-12）：**折叠持久化**（三仓对照：借 codex
  config_persistence 模块纪律/容错姿势 + grok 按 key 懒读 + fail-soft 回退空 +
  scrollback『pinned entries keep their mode』语义，落点为会话文件而非全局
  config；拒 codex 写回全局 config.toml、拒 opencode ephemeral 组件级折叠、
  拒 grok 全局布尔策略）。新增 `code888.tui.foldpersist` 纯函数
  （`{"v":1,"folds":[...]}` 往返，坏 JSON/非数组容错、非字符串跳过、去重保序、
  上限 512、>1MiB 拒）+ tree 的 `FilterExistingRootIds`（陈旧根剔除，隐式根
  同 rkRoot 参与）+ session 的 `FoldTreeIds`（拷贝投影）/`RestoreFoldIds`
  （替换语义——顺带修 /new 跨会话残留折叠）+ 桥 `SaveUiFoldState`/`TakeFoldIds`
  （NewBound 读一次缓存，WriteAtomic 原子写，失败静默不崩）+ loop
  `TLoopFoldSync.Restore`/`TLoopFoldSync.Sync`（`loop.services.pas:95`；S41 落地
  时称 `MaybeRestoreFold`/`SyncFoldPersist`，后收拢为类方法，语义未变；会话
  换绑时 restore 先于同 tick sync，diff 指纹只写变更，efQuit 前最后落盘）。门测：test_foldpersist 9 +
  test_tree 9 + test_session 48 + test_loop 11，全量 41 套件（S41 落地时 33，今 41）；smoke 轮 8.7a/b
  （SGR 鼠标折叠 → 重启 /resume 摘要「❯」免鼠标还原）真字节闭环。
  P2-156 拒绝文本单源（2026-10-12）：`TuiTryFoldIdsFromJson` 拒绝三腿（超 1MiB/坏 JSON/根非对象）立叶常量三件唯一文本环（同单元内，零新依赖边），三腿同词消费 + 门测 `test_foldpersist` 直测一腿（17→18：叶常量全串三钉住 + 真路三腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）。
  **已知边界（如实记录）**：① 崩溃窗口——折叠变更后进程若在下一
  OnTick/efQuit 前被杀则该次变更丢失（diff-sync 固有取舍）；② 并发——
  同 home/workspace/session 双 TUI 实例对 ui.json 为全量替换（互相覆盖），
  弱于 events.jsonl 的 append-only；③ 坏文件/>1MiB → 空恢复（全展开）不崩；
  Remote grok 对照描述修正：其 cache.rs 为启动预读各 key + 按 key 一次性缓存
  + fail-soft（非『启动零阻塞』），code888 适配『会话绑定时读一次』不变。

### 3.4 S41独立节（会话桶 ui.json，D-T6收口）

- 会话桶：`<home>/sessions/<ws>/<sid>/ui.json`（`{"v":1,"folds":[...]}`，与events/meta同目录）。
- 事件驱动：折叠切换即记脏，tick泵经 `TLoopFoldSync.Sync` diff指纹只写变更（无变更零写盘）。
- diff-sync：指纹比对后写变更全量替换（非append-only，并发双实例互相覆盖，见已知边界②）。
- 换绑不重注：`Restore`首帧一次（`TakeFoldIds`注回），换绑/turn收尾 `RefreshSessionTree`不重注，否则盖掉用户刚折行；`Restore`先于同tick `Sync`。
- 退出双保险：`efQuit`前最后落盘 + loop teardown同步刷盘（`TTuiTerminalGuard`不动，纯终端语义）。
- 门测指针：focused-gate TC-D27-009-S41 → CONTRACT §42前S41节 → `test_foldpersist.lpr`往返/容错腿。

```
// 双轨对照（S41会话桶 vs S45b工作区桶，D-T6收口）
| 维度 | S41会话桶 | S45b工作区桶 |
|------|-----------|--------------|
| 桶 | sessions/<ws>/<sid>/ui.json（按会话分桶） | tree/<workspaceKey>/fold.json（按工作区键分桶，跨会话恒定） |
| 驱动 | tick diff-sync（指纹只写变更） | 事件驱动（切换即落一次盘，tick泵零I/O） |
| 换绑语义 | 换绑先restore再sync，旧会话sync拒写（D-T1加固） | 首帧前TakeTreeFoldKeys注回一次，换绑不重注 |
| 退出行为 | efQuit前最后落盘 + teardown同步刷盘 | 事件直写无teardown依赖（丢事件即丢折叠，D-T2 turn边界兜底） |
```

- 残余窗声明（书面冻结）：折叠变更后、下一OnTick/`efQuit`前被kill-9则该次变更丢失（diff-sync固有取舍）；并发双实例同桶全量替换互相覆盖（弱于events.jsonl append-only）；D-T1已加固退出teardown同步刷盘 + 换绑拒写 + 权威覆盖（残余TOCTOU冻结），残余窗口不再收窄。

### 3.5 子树三方向收口索引（S42 统计 / S43 搜索 / S44 对比，2026-09-28 并入）

> 本节只做对应关系索引，不复述规格：三方向均已落地（§3.3 三行 ✅），本轮工作 =
> 可追溯性收口 + 门测复核。原独立文件 `SUBTREE-CLOSEOUT.md` 内容已并入本节，
> 该文件删除（一事一主源：规格唯一落点 = 本文件 §3.3）。

- **S42 子树统计**：规格 = §3.3「子树统计」行（`TSubtreeStats` 单遍聚合 +
  `FormatTokensCompact` + 模态脚注）。评审 8 项：`CLOSEOUT-M13.md` §3.4 清零状态 +
  §3.6（closeout 复核抓出的 `FormatTokensCompact` 前导零真实缺陷已修复补断言）。
  门测：`test_tree`（统计断言）+ `test_session`（模态脚注数值断言；落地时计数
  test_tree 13 + test_session 50，计数权威见 ROADMAP §8）。
- **S43 子树搜索**：规格 = §3.3「子树搜索」行（`TuiSearchTree` 纯函数：全文匹配面、
  Unicode simple lowercase、连续子串、空查询/ARoot<0 恒 0 命中、原子跳转）。
  评审 8 项：`CLOSEOUT-M13.md` §2.4 处置结果（§2 首引：6 项直接清零 + #4/#8 由主编
  吸收进实施规格书后清零）+ §2.x 落地小节 8 条逐项定案。
  门测：`test_tree` + `test_session`（落地时计数 test_tree 17 + test_session 53，
  计数权威见 ROADMAP §8）。
- **S44 对话对比**：规格 = §3.3「对话对比」行（`TuiDiffSubtree` 纯函数：会话内双根
  rkTool 序列 `(ToolName, Ok)` 精确对比 + 公共前后缀 + LCS DP + >1e6 降级近似 +
  两阶段子模态 picker→result；跨会话对比见 F-series 真入口（Wave 4c `RebuildCrossDiff` 双面），
  旧“文档占位”口径自 F-series 起作废）。评审 8 缺口落点核实
  （2026-09-08，直读源码）：① 入口索引 `kModalActDiff = 6` 末尾追加
  （`tui.app.pas:213`），`kModalActCount=7`，既有索引零触碰（S44落地时7序；D-T6已同步10序 `copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9`，`kModalActCount=10`，值域10/9/8，单源CONTRACT §42 P3-bptui）；② 对比子模态候选根
  选择器（`FModalDiffCands`/`RebuildDiffCandidates`，与 S43 搜索子模态同构）；
  ③ 算法口径 `TuiDiffSubtree`（`tui.tree.pas:664`），两侧 rkTool 块序序列 LCS
  （`TuiDiffItem/TuiDiffStats` 记录数组）；④ 结果记录视图 + 统计行 + `=/−/+ ▸`
  步骤行（`session.pas` 结果选中）；⑤ 边界：无失败藏、单根藏，无差异空态
  `'no differences'`，空/无差异跳转 no-op；⑥ 对比面仅 rkTool 序列
  `(ToolName, Ok)`，与 S43 搜索面刻意区分；⑦ 范围会话内双根，跨会话见 F-series 真入口；
  ⑧ 三仓对照：codex TurnDiff = 文件编辑 unified diff（有差异才输出）/ opencode
  两段式 picker 借交互形状 / grok-build 无工具序列对比（N/A）→ 差异化定位。
  门测：`test_tree` + `test_session`（落地时计数 test_tree 21 + test_session 57，
  计数权威见 ROADMAP §8）。
- **本轮复核（2026-09-08）**：`test_tree` 28/28 全绿（含 S44 `diff degrade`）；
  `test_tui_session` 117/117 全绿（含 S44 模态边界、S39 定位）。三方向行为门测
  覆盖有效，无评审问题残留；跨会话对比后由 F-series Wave 4c 落真入口（见上）。

## 4. S46 请求窗边框（D1/D2 落地：一条请求 = 一窗）

- **输入**：`FTree` 全根 spans（session 现只传折叠根 → 改传全根；`TTreeFoldSpan` +=
  `Collapsed: Boolean` + `State: (rsDone, rsActive, rsFailed)`；viewport 凭 Collapsed 分支，
  既有折叠摘要路径逐字保留）。session 设 State：节点 Failed → rsFailed；尾根 + turn 运行中 →
  rsActive；余 rsDone。零块根（倒置区间）永不展框，走摘要行。
- **边框行**：顶 `╭─ <header> ─╮`、底 `╰─ <─重复─> ─╯`，宽 = WrapWidth（CJK 列宽截断，
  core `text.width`；header = `StateGlyph + ' ' + Summary(根, 宽-8)`，Summary 复用 §3.1 文式，
  StateGlyph：rsDone `❯` / rsActive `●` / rsFailed `✗`）。Hint = blhDim（装饰位；
  实际样式走边界块 kind，见下）+ LogicalLine = -2（拷贝/导出/样式路径天然跳过，
  既有 `<0` 守卫）。header 文面 = Summary 逐字复用（含 40 字节截断既有语义，不另洗）。
- **发射规则**：顶仅 span 顶在视口内（LWithin = 0 进 From）**且**整窗能放下
  （R1：span 逻辑行 + 2 ≤ 剩余行；放不下舍顶保内容 + 底——跟随尾长请求仍见底）；
  底在 span 尾块内容收尾即发射（与顶无关；折叠/裁剪路径 Continue 不到）。
- **行归属（S4/点击链相容）**：边框行是纯视图行（LogicalLine = -2 新哨兵，与 -1 同权：
  拷贝/导出/样式/逻辑行文本既有 `<0` 守卫天然跳过）。layout/model 逻辑行空间零改动；
  命中链（LocateViewPos/MouseToLogical）凭 renderer 滞留末帧视图行扣减其上方边框行数，
  命中边框行 → 边界块 + ALocal = -1（走根头点击语义：按下即开对话模态/折叠切换，
  不起选；MouseUp 选区门控走不到，down 直达）。
  滞留有效期 = painted 帧：模型世代失配（全量重排后未重渲：快照/换宽/mermaid
  重投影；尾部追加与流式文本不增世代，上方映射不变）或视口首行失配（滚动后）
  → 过期回落旧路径；fold 切换不增世代 → 三个折叠入口（ToggleFoldAtRow0/
  FoldRoot/RestoreFoldIds）手动作废滞留（同帧点击不误映射）。调用方契约：
  改模型必须重渲再命中（生产帧纪律）。折叠摘要行既有漂移保持现状（非本刀范围）。
- **样式**：边框行 BlockIndex = 边界块，自动取其 kind 样式（顶=用户色系，底=尾块色系；
  如实记录——真弱化需渲染 synthetic 行样式通道，另刀）。
- **跟随锚点**：ViewRow0 按视图行（TotalRows + FChromeRows − FAnchorSlack − H，
  FChromeRows = 展开 span × 2）。2E 是高估（R1 舍顶/窄屏裁剪致实际边框少）→
  主列视口段（`RenderViewport`；S45l 刀 10 起实现归属
  `code888.tui.session.frame` / `TFrameCtl.Viewport`）跟随态逐帧收敛：
  MeasureViewShortfall 只走行映射（不画、不碰滞留）
  测短缺（sticky 占行已扣），回扣锚点至多 3 轮后只画一次（同 buffer 多次重绘会
  留短盖长残边——WriteRow 只画文本列不扫尾）；世代切换/无边框 → 余量清零。
  smFixed offset 钳制沿用同一 LMax（含余量），不另收敛。
- **零回归**：spans 为空 → Build 输出逐字节一致（门测钉）。
- **三仓对照**：opencode 仅 footer expand、codex 仅 transcript expand、grok 截断 зуб——
  三家均无请求级边框，本刀为独有面（门测钉住，不宣称超越）。
- **非目标**：渐进弱化（D2 待定；D5/D3 已落本文件下文）。
- **D2 渐进弱化（本刀落地：旧窗边框弱化 + 同色系）**：
  - **通道**：合成边框样式通道（paint 循环凭现帧 `TreeSpans` 归属：
    非末窗 + 终态 done → 弱化；末窗/失败/进行中/无归属恒亮，D6 默认亮）。
    弱化色 = `ToolResult`（Soft，与 D5 摘要同色系，层级语言统一）。
  - **缓存正确性**：增量缓存以文本为键 → 并行 `FCacheDim` 列（末窗翻转文本
    不变仍重画；门测跨帧翻转钉）。
  - **范围**：仅边框行；内容行不动（token 调色板级弱化另刀）、sticky 不动、
    图片块不动。窗间距留白（spacer 行）另刀（动视图行，需另立门测）。
  - **两档非渐变**：末窗亮、旧 done 窗暗、失败/进行中恒亮。三仓对照一致：
    codex（无年龄弱化；dim 只用于分隔符/标点/次文本；closed 只暗状态点；
    错误恒亮）/ opencode（无年龄弱化；dim 按 kind/phase；错误 BOLD 亮；
    chrome muted）/ grok（无年龄弱化；仅折叠态 muted；错误 hue 锁定）——
    三家皆无按年龄渐变，本刀两档 + 失败豁免与三家惯例同构，不宣称超越。
- **D5 类型化工具结果（本刀落地：摘要恒可见 + 原文折叠）**：
  - **穿透**：`TScrollbackBlock += ToolName`（结果块配对 `ToolUse.Name`，`Title` 保持
    原值零回归）；配对按 `ToolResult.Id` 全快照扫描（邻接假设拒绝——与
    `TuiSubagentsFromSnapshot` 同范式）；无配对 → 通用『Tool result』保底原文。
  - **摘要前插**：摘要恒 `Lines[0]` → 既有折叠预算（ToolResultRows=8）天然保留
    摘要 + 头部原文，零改动视口/折叠/块 kind。按注册表真名（`code888.tools.base`，
    tui 不依赖 tools 模块，字面量对照）：Read `Read path · N lines` /
    Write `✎ Write path · …` / Exec `$ cmd · N lines`（失败沿 sbError 不变，
    `✖ Name · 首句`，exit 码已在错误串内）/ ListDir-GitStatus-GitDiff（trbJson
    物化：条目/`XY path`/hunks + `+a/-b`，预览统一 2000 行封顶）/ todo
    （`Todo done/total` + ☑/☐ 清单 + 原生 blob 垫底）/ plan（`Plan · N bytes` +
    全文 + blob）/ run_agent（`Subagent · 首行`）/ 未知名 fallthrough。
  - **染色**：行流按位——结果/diff 摘要首行 blhDim（无名沿旧式）；GitDiff 物化行
    含 `@@` → 既有 HasDiffMarkers 自动命中 diff 染色。`file_*` 死分支（小写
    write/edit，真名从未命中）移除——合成头行与投影摘要重复，复活反加重复行
    （渲染器过程保留供显式注册）。
  - **附带修复**：trbJson 空块今日不可见（PushBlock 弃空）→ 摘要保证成块，
    对齐 MessageBlockCount（树 span 1 块假设不再漂移）；拷贝含摘要行（上下文）。
  - **三仓对照**：codex（head+omitted+tail，摘要带 exit；拒绝 5 行预算与
    grapheme-fudge）/ opencode（TOOL_RULES 按名分发表 + write/edit 快照代输出；
    拒绝藏 read 输出与五钩子分散）/ grok（label 显示键隔离改名 + 上下预览；
    拒绝纯字节帽与 schema-codegen）。调用行保持 `▶ Name`（D5 只做结果）。
  - **非目标**：Write 内容预览、plan 大纲提炼（另刀）。
- **D3 全局圈导航（本刀落地：请求序列上的径向滚动条，单击直达）**：
  - **数据**：根终态单源 `RootReqState`（请求窗 span 与导航环共用；子树失败 >
    节点失败 > 尾根进行中 > Done）+ 本帧 `FRootStates` 缓存（Render 先填，
    span 循环同读；Render 唯一入口）。附带修好 S46 死语义：根节点 Failed
    永假（树只标 rkTool）→ 失败窗顶字形与失败 tick 此前到不了，改与
    Summary 的 FailedTools 同源（FirstFailedTool 子树扫描，每帧 O(节点)）。
  - **几何**：钟面 12 槽（-90° 起顺时针，Rx=4/Ry=2，9×5，纯函数
    `BuildNavTicks`/`NavTickCell`/`NavTickAt`）；>12 根 ceil 均匀分桶，
    桶态最重者胜（failed > active > done），跳转取桶首根（均匀可预测；
    拒绝失败/进行中恒独立——复杂度换可预测性，另刀可提）。
  - **呈现**：overlay 小环（滚动区右下，滚动条列 + 下边距各让 1 格；
    非布局 rect，全尺寸布局不变式零触碰）。字形永远代表终态（`o` 完成/
    `x` 失败/`*` 进行中），当前/hover 只加粗（失败不被当前覆盖，D6 如实）。
    <2 根或窄小屏（<16×8）自动隐藏；显隐跃迁清渲染缓存（防残影）。
  - **交互**：单击 tick → `JumpToRootPos`（NavigateRoot 同形：钳制 +
    BlockStartRow + 如实 effect；零块根落其后内容行一致；行号点击时实时
    解析，不滞留——流式只增不移根序稳定）。鼠标优先级：环 > 滚动条 >
    选区/模态（down 只跳不置选，拖拽自然忽略）；hover 走 mkMoved 变化重渲
    （S45 同律）。键盘：Alt+Home/End 首末根（S39 同带，不进 core 映射）。
  - **三仓对照**：三家均无环形/缩略导航（codex 只有首尾跳与线程 picker，
    借首尾跳惯例；opencode 只有 footer/session picker；grok 只有 sticky 头 +
    分组折叠——已借过）：本刀为独有面，无可抄实现，门测加倍（纯逻辑 +
    可见/跳转/键位/隐藏/hover）。
  - **实现归属**（S45l 刀 10 落地）：三段编排（每帧重算 / 每帧绘制 / 单击
    跳转）整体下沉 `code888.tui.session.navring` / `TNavRingCtl`。该单元
    **零自持状态**——导航环是纯投影（树 → 刻度格 → 像素），环状态、响应树、
    主题、模型、渲染器全靠注入；每帧被回写的三件状态（响应树 `SetSnapshot`
    整体重投影、环状态每帧重算、reducer 状态每条消息回写）**按地址借**
    （按值拷会永远停在初值、整条刻度环静默空转）。**判据单源仍在
    `session.state.NavFrame`（刻度格真值）与 `session.view.frame.NavRingPaint`
    （像素编排）**，本单元只做「取状态 → 调纯面 → 落缓存失效 / 派发消息」
    三步编排。
  - **非目标**：桶内失败恒独立、双环/螺旋、拖拽 scrub（另刀）。

## 5. 与现有模型关系

- S4 块流：**零改动**（前缀和/增量渲染/ViewportLines 全保留）。
- 折叠实现：树级折叠在视口行映射处截断子树（块流行映射已有 Kind 边界，
  树提供「子树范围」更精确的边界）——不改变 TotalRows（LAYOUT.md §5.1 原则）。
- 模态 = 覆盖层机制（VIEWS.md §4 复用）；导出/拷贝 = core TClipboard/core.io。

## 6. 三仓对照与超越点

| 维度 | grok | opencode | codex | 我们 |
|------|------|----------|-------|------|
| 消息关系 | 线性块流 + 分组 | part 树（消息内）/分叉能力 | transcript + thread_id | **显式响应树（用户根 + 子树）** |
| 折叠 | 块组折叠（kind 级） | 消息折叠 | 消息折叠 | **两级折叠：树级（语义）+ kind 级（装饰）** |
| 模态/导出 | — | dialog 组件 | popups | 对话模态（子树摘要 + 拷贝/导出/折叠） |
| 关联机制 | 渲染配置 | parentId（前端） | thread 分离 | **派生树（纯函数，协议零改动）** |

超越点：
1. **树为派生索引**（协议/块流零改动）——opencode parentId 进前端状态，
   codex thread 在服务层；我们构建即纯函数可测，重建廉价（快照变更重投影）。
2. **两级折叠共存**（树级语义 + kind 级装饰）——三仓各只有一级。
3. **子树摘要/统计在树构建时派生**（Token/Duration/Failed 汇总）——
   模态窗口零计算成本。
4. **BlockFirst 单调 + 二分 RootOf**——O(log n) 归属查询，与 S4 前缀和同阶。

明确拒绝：改 protocol 加 ParentId 字段（破坏协议兼容/序列化面）；
块流改造为树（S4 性能基准不回归承诺）。

## 7. 切片

| 切片 | 内容 | 门测 |
|------|------|------|
| S22 响应树 | TuiBuildTree + 树级折叠（FoldTree/视口映射截断）+ 对话模态（子树摘要/拷贝 core TClipboard/导出 Markdown/折叠/关闭） | 归属规则（多根/续跑隐式根）、RootOf 二分、Summary、折叠渲染（1 行摘要/展开恢复）、模态动作（拷贝载荷/导出文本） |
| S46 请求窗边框 | 一请求一窗（顶/底边框行 -2 哨兵，R1 舍顶保底，rsDone/rsActive/rsFailed 字形）+ 滞留末帧命中链（世代/首行守卫 + fold 手动作废）+ 跟随收敛（2E 高估回扣，先测后画） | 边框行数/哨兵/倒置/R1 双规则（test_tree）、MapViewRow 全分支（test_render）、跟随尾/高窗收敛/双根贴底/底边框点击/陈旧回落（test_session）、smoke 28 轮 |
| D5 类型渲染器 | 结果块配对工具名 + 摘要恒首行 + trbJson 物化（9 工具摘要规则）+ 行流摘要弱化 + file_* 死分支移除 | 配对/摘要/物化/清单/fallthrough（test_scrollback 9 项）、真名分发 + 摘要弱化（test_blockrender）、ANSI/折叠/分组/会话行号余波迁移 |
| D3 全局圈导航 | 终态单源 + 钟面 12 槽分桶 + overlay 小环 + 单击直达 + Alt+Home/End（含 S46 失败态死语义修复） | 分桶/钟面格/命中（test_tree 4 项）、可见/跳转/键位/隐藏/hover（test_session 5 项） |
| D2 渐进弱化 | 旧窗边框弱化（合成行样式通道 + 弱化位缓存列 + D5 同色系；失败/进行中/末窗恒亮） | 旧窗暗/末窗亮/失败亮/跨帧翻转（test_render 2 项）、端到端（test_session 1 项） |

S22 之后逐切片落地细节见 §3.3（S39 定位/导航、S41 折叠持久化、S42 统计、S43 搜索、S44 对话对比）；全模块切片总表见 [`README.md`](README.md) §6.2（SLICES 台账）。

S22 依赖 S10（会话接入）与 S13（拷贝链）；导出文件路径依赖 core.io（D27）。

## 8. 未决问题

1. ~~导出格式细节：Markdown 围栏语言标记来自语法引擎检测（UX.md §2）——复用。~~
   **B6 DONE（2026-09-05）**：`ModalExportPayload` 工具调用围栏改
   `'```' + LangName(DetectLanguageByTool(名, ''))`（`code888.tui.syntax`，
   session 同层 uses 无环；调用块名取 Title、结果块配对名取 ToolName(D5)；
   未知工具落空围栏不写假标记）。bash→` ```shell `（原 ` ```bash ` 为裸工具名），
   输出标记恒可被 `DetectFenceLanguage` 回认（shell/diff/json/yaml/toml/
   pascal/python/markdown）。门测 `modal export fence language (B6)`（bash→shell + 未知→空围栏；
   旧代码按字面必红）。
2. ~~模态默认动作（Enter = 拷贝 or 关闭）——实现时按习惯定（建议 Enter=拷贝）。~~
   **B6 定案（2026-09-05）：Enter = 执行当前选中，初选 = 拷贝（2026-09-05）**——
   产品零改动（`taModalOpen` 初选 Sel=0=拷贝、`kcEnter→taModalAction(Sel)`、
   `kcEsc→关闭` 既有行为即此语义）。三仓对照：codex `update_prompt.rs`
   `Enter→select(highlighted)`；opencode `dialog-select.tsx submit()` 触发聚焦动作；
   grok pager（line_viewer `Enter 确认/Esc 取消` + goto `Enter always confirms`）——
   三家一致「Enter 确认当前选中 / Esc 取消」，无一家 Enter=关闭。门测
   `modal enter defaults to copy (B6)` 钉住键路（新开模态 Enter 发射拷贝载荷、
   模态不关；Esc 关闭既有覆盖）。
3. ~~连发绝对跳转累加（S46 smoke 8.4 捞出，既有机制）~~ **B2 DONE
  （2026-09-05）**：taScrollToRow 流模式曾按 `Target = Offset + (AArg - Offset)`
  走相对增量进流——Offset 在流未推进时是旧值，连发绝对跳转按旧基线累加
  （ToRow 40 后 ToRow 60 得 Target=100 飞过头）。修法比原「基线取 Target」
  建议更进一步：新增 `ViewScrollStreamToRow`（`code888.tui.app.view`，绝对
  替换语义——直接置 Target := ARow；在位则断流取消在飞；在飞仅换目标/
  方向并刷新输入时刻，动画时钟保持连续），dispatch 薄包装
  `ScrollStreamToRow` 调用；相对滚动（Push）同向合并语义不动。门测
  `scroll stream to-row burst replaces target (B2)`（连发后一次胜出 +
  回跳当前位取消在飞；旧代码按算术必红）。smoke 8.4a/b 已改间隔连按，
  不依赖此语义。
4. ~~FoldTree 持久化位置（会话文件 vs 本地状态）~~ **S41 定案：会话文件**
   `<home>/sessions/<ws>/<sid>/ui.json`（拒绝 codex 写回全局 config.toml——
   FoldTree 按会话分桶；拒绝 opencode 组件级 ephemeral 折叠——重启即丢）。
