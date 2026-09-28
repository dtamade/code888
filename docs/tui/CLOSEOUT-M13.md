# M13 收口报告（S41 折叠持久化 / S42 子树统计 / 子树搜索）

> **状态**：进程存档（M13 收口工作流记录，非权威；08-12/08-14 时间戳见 §2.4/§3.4）。已落地状态以 ROADMAP.md §1.3/§8 + TREE.md §3.3 为准

> 收口总评：三方向均完成三仓对照并逐条实证，零 FPC RTL 违规、零 core 绕过、零键盘路径雷区承诺。
> **折叠持久化（S41）评审通过（sound=true）**，作为收口第一刀直接落地（源码+门测+smoke+文档四件套全绿）；
> **子树统计（S42）评审未通过（sound=false）但已按收口增量清零 8 项 issues 并落地**（closeout 工作流复核 issue 1 真实缺陷+补断言已修复，见 §3.4/§3.6）；
> **子树搜索评审未通过（sound=false）**，本轮未提交正式设计（workflow order 第三刀），暂缓并保留全部评审 issues，评审问题清零后方可入实施序列。

---

## 1. 方向一：折叠持久化（S41：FoldTree 会话文件持久化 + 静默恢复）— 评审通过（sound=true）

### 1.1 三仓对照结论

**借鉴（逐条实证）：**

1. **codex**（codex-rs/tui/src/app/config_persistence.rs 模块头『keeping persistence-heavy code out of the main app loop』+ cwd_prompt.rs L150-173 persist_remembered_cwd_selection）：持久化 glue 独立成模块、不塞主循环；UI 选择经统一 builder（ConfigEditsBuilder）写回；失败仅提示不崩 UI。→ 借其「模块纪律 + 容错姿势」，落点为**会话文件**而非全局 config。
2. **grok-build**（xai-grok-pager-render/src/appearance/cache.rs L633-642 load_bool_from_effective_config）：按 key 一次性缓存 + 任意错误回退默认值，坏文件不崩。→ 借其「懒加载（会话绑定时读一次）+ fail-soft 回退空」；另借 scrollback/state/mod.rs L1160-1163『Pinned (user-folded) entries keep their mode』语义：恢复后的折叠根在后续快照重建中保持折叠（code888 的 FoldTree 与 TuiBuildTree/SetSnapshot 天然解耦，实现须保持 restore 只写一次、不改 TreeSpans 渲染链）。
3. **grok settings/registry.rs L1206**『plan_mode: per-session, not persisted』：会话态与全局策略分开落盘的决策纪律，支撑未决 3 定案『会话文件』。

**拒绝：**

- 拒 **codex 写回全局 config.toml**：FoldTree 以根消息 Id 为键、按会话分桶，写全局配置会搅混不同 workspace/会话状态；且 code888.config 是 TOML 契约面（schema/热重载），不宜塞 UI 瞬态数据。
- 拒 **opencode ephemeral 折叠**（session/index.tsx ReasoningPart 组件级 createSignal，挂载即重置）：无按消息折叠持久化、重启即丢，是本方向反面参照；也拒其全局 config.json 无原子写落盘。
- 拒 **grok 全局布尔策略（collapsed_edit_blocks）** 替代 per-树折叠集：全局翻转越权改变所有会话渲染；折叠集是会话数据，必须落会话文件。
- 拒 **grok thread_local 全局缓存**：Pascal 单 UI 线程无此需要。
- 本切片不持久化 kind 级 FoldExpanded（块索引跨快照/会话不稳定，/compact 已语义化清空）。

### 1.2 设计要点

- **定案未决 3**：FoldTree 落『会话文件』— `<home>/sessions/<workspace-key>/<sid>/ui.json`（bridge 经 SessionPersistPath 派生，与 D19 的 events.jsonl/meta.json 同目录同构），格式 `{"v":1,"folds":["m-a",...]}`。
- **状态归属不变**：FoldTree 仍唯一属 TTuiState（reducer 只管内存态）；持久化只是两个投影：① 内容 diff→落盘：loop.OnTick 尾与 efQuit 前 `TLoopFoldSync.Sync`（S41 方案时称 `SyncFoldPersist`；FoldTreeIds ≠ 缓存 → bridge.SaveUiFoldState，WriteAtomic 原子写，失败静默 WARN 不崩 UI）；② 绑定→过滤恢复：OnInit/OnTick 的 SetSnapshot 后 `TLoopFoldSync.Restore`（S41 方案时称 `MaybeRestoreFold`；会话 id 变化时 bridge.TakeFoldIds → session.RestoreFoldIds → 每会话只恢复一次，空/坏文件回退空 = 全展开）。
- **实现步骤**：新增 src/code888.tui.foldpersist.pas 纯函数（TuiFoldIdsToJson/TuiTryFoldIdsFromJson，解析模式对齐 TryMetaFromJSON：坏 JSON/非数组/元素非字符串容错、去重、上限 512、>1MiB 拒）→ tree.pas 加 FilterExistingRootIds（按 rkRoot Id 保序去重过滤陈旧 Id）→ session.pas 加 FoldTreeIds（拷贝）与 RestoreFoldIds（替换语义，顺带修『/new 后跨会话残留折叠』）→ runtimeport.pas 加 SaveUiFoldState/TakeFoldIds（NewBound 时读一次，单 UI 线程无需锁）→ loop.pas 接线（`TLoopFoldSync.Restore`/`Sync`，`loop.services.pas:95`）→ smoke_tui.py 加折叠持久化轮 → 文档收口（TREE.md §3.3 标 ✅S41 + 未决 3 定案；ROADMAP M13 S41 行）。
- **零键盘路径改动**（不触 S38/S39/S40 键位雷区）；**零 core 反哺**（WriteAtomic/StringToUTF8Bytes/JsonBuilder 均为既有 nextpas.core.* API）。

### 1.3 门测计划

- 新增 tests/tui/test_foldpersist.lpr：空/多 id 往返；CJK 与引号转义往返；坏 JSON → False+空；folds 非数组（字符串/对象/缺失）→ 空不崩；元素非字符串跳过；去重；超 512 截断；超大输入拒。
- test_tree.lpr +1 组：FilterExistingRootIds 保留/剔陈旧/保序/去重/空输入。
- test_session.lpr +2：FoldTreeIds 拷贝语义（改拷贝不影响 State）；RestoreFoldIds 替换 + 跨 SetSnapshot 陈旧过滤。
- test_loop.lpr +2（真 TRuntimeBridge + tmp home）：SaveUiFoldState 落盘 → 新 bridge ResumeSession 同 id → TakeFoldIds 还原；手写坏 ui.json → 恢复空不崩；/new 后折叠清空归位。
- smoke_tui.py 加轮：round1 折叠 → /quit → round2 /resume 真字节断言摘要行还原（全量 32 套件 + smoke 全轮绿后收口）。

### 1.4 评审结论（通过 sound=true）

评审实证：三仓引用属实（grok 惰性表述需修正）、无 RTL 违规与 core 绕过、测试可执行、键位零触碰、折叠键（根消息 Id）跨重启稳定性已证实（MessageToJSON 含 id、RebuildMessagesFromEvents 原样克隆消息）。**评审通过**，附 8 项实施补充事项（不阻断，须在增量内落实）：

1. smoke 折叠轮触发机制未指定：树级折叠无键盘快捷键（仅鼠标点根块→模态→↓↓→Enter），而 smoke_tui.py 目前只注入键盘字节，折叠轮需新增 **SGR 鼠标注入**（core input.pas L200-270 已支持）+ 屏幕坐标计算，设计未覆盖该工作量。
2. tests/tui/test_foldpersist.lpr 未注册进 Makefile test-tui 目标（该目标逐文件列出 L130-175），files 列表亦缺 Makefile；不加则 make test 不跑新套件且『全量 32 套件』需改 33。
3. grok-build 对照描述不精确：cache.rs L600-628 prime() 在启动时已预读各 key，并非『启动零阻塞』，实际是启动预读 + 按 key 一次性缓存 + fail-soft；code888 适配『会话绑定时读一次』本身成立，但源描述需修正。
4. TakeFoldIds 语义二义：『NewBound 时读一次』与『会话 id 变化时 bridge.TakeFoldIds』并存，需定案是 NewBound 缓存后 loop 拉缓存还是每次读盘。
5. 『>1MiB 拒』与『解析模式对齐 TryMetaFromJSON』不符：TryMetaFromJSON（code888.session.pas L1044-1084）并无大小上限，1MiB 帽是新增约束而非对齐。
6. 崩溃窗口未声明：折叠变更 → 进程在下一 OnTick/efQuit 前被杀则折叠丢失，diff-sync 固有取舍，建议在 TREE.md 记录。
7. 跨会话瞬时错写窗口：实现须固定『restore 先于同 tick 的 sync』顺序（/new 换绑后若先 sync 会把旧会话 FoldTree 写进新会话 ui.json；restore 过滤可自愈，但顺序不定则有一 tick 脏文件窗口）。
8. 同 home/workspace/session 双 TUI 实例并发写 ui.json 未处理（全量替换互相覆盖，弱于 D19 events.jsonl 的 append-only）。

### 1.5 作者建议

**通过，作为 M13 收口第一刀落地**。实施增量内顺带消化 8 项补充事项：1/2 属增量必须项（SGR 鼠标注入基建 + Makefile 注册 test_foldpersist 并更新套件数）；3/6/8 属文档如实记录（TREE.md 注记崩溃窗口与并发边界，grok 描述改为『启动预读 + fail-soft』）；4/5/7 属实现定案（TakeFoldIds = NewBound 读一次缓存后 loop 拉缓存；1MiB 帽标注为新增约束；restore 先于 sync 固定顺序）。提交拆 feat(tui)（源码/测试/smoke）与 docs(tui)（TREE.md/ROADMAP）。

---

## 2. 方向二：子树搜索（TREE §3.3 · M13 S43）— 已落地（8 项评审 issues 处置完毕）

> **【已落地，2026-08-14】** 8 项评审 issues 处置完毕：6 项（#1/#2/#3/#5/#6/#7）评审 sound=true 直接清零；2 项（#4/#8）sound=false 未清零，修正值（边界用例落可断言状态、框高行号按 Bottom=20 重算）由主编吸收进实施规格书，实施后清零。评审原文与处置记录保留如下。

### 2.1 三仓对照结论

**借鉴（逐条实证）：**

- **grok**（xai-grok-pager/src/scrollback/search.rs + slash/commands/find.rs）：搜索两阶段（编辑查询→接受→游标浏览）、n/N 命中循环、空查询零命中、内容变更才重建索引的不变式、entry→行定位跳转语义（对应 BlockStartRow+taScrollToRow，S39 已备）。
- **codex**（chat_composer_history.rs Ctrl+R 反向增量搜索 / resume_picker.rs L1090-1096 两段式 Esc）：搜索态独占输入、逐键增量重查询、两段式 Esc（先退搜索再退模态）、取消恢复原态。
- **opencode**（dialog-select filter 输入框 L154-172/L573-593）：搜索框内持续输入、列表动态收窄的 UX 范式（该范式 S26 picker filter 已内化，本次同构复用）。

**拒绝：**

- 拒 grok 后台 SearchDaemon 线程（树节点数=消息数，单帧子串扫代价可忽略，core.test 单线程纪律）；拒 grok regex/smart-case TextMatcher（core 无零成本正则，子串匹配确定可测）；拒 grok 扁平 entry 全文索引（无子树语义——差异化点恰是过滤作用域=根子树）。
- 拒 codex token 化异步分页与远端扫描（服务层规模，对内存派生树过度工程）。
- 拒 opencode fuzzysort 模糊打分（搜索要确定性/中性，模糊排序引入噪音）。
- 不做滚动视口命中高亮（需改 ViewportLinesFold+渲染契约）、不做 grep 过滤视图（破坏 TotalRows 不变量）、不做跨根全局 /find（评审 #5 已将 ARoot=-1 收窄为文档占位——本切片恒 0 命中，未来全局搜索须新独立入口如 TuiSearchAll）。
- 无需 core 反哺。

### 2.2 设计要点

- **产品语义**：对话模态（TREE.md §3.2）动作栏新增「搜索」动作——对当前根子树按内容过滤（工具名/关键字），列出命中节点（kind 图标+工具名/首行），↑↓ 选择、Enter 跳到命中节点块首行（复用 S39 taScrollToRow+BlockStartRow）、Esc 两段退出。
- **实现步骤**：① tree.pas：TuiBuildTree 扩展为所有节点派生 FirstLine（rkRoot/commentary/final 取首条非空 pkText 前 40 字；rkTool 搜索面=配对 ToolName），新增纯函数 TuiSearchTree（空查询→0、大小写不敏感子串、作用域 [ARoot,下一根)、ARoot=-1 预留全局、匹配面=ToolName(仅 rkTool)+FirstLine(其余)、输出按块序 O(子树节点数)）；② app.pas：TTuiState 增 ModalSearch/ModalSearchSel/ModalSearchOpen（TuiStateInit 初始化、taModalOpen 一并复位），常量改 kModalActSearch=2/Fold=3/Close=4/JumpFail=5/Count=6，新 action taModalSearchOpen/SelNext/SelPrev/Jump/Close（**实施定案：5 个新 action 不落地**——评审 #3 认可，搜索态按键在 ApplyEvent 模态独占分支的 ModalSearchOpen 子分支直处理，对齐 S26 picker），taModalAction 增 kModalActSearch 分支；③ session.pas：ApplyEvent 模态独占分支内前置 ModalSearchOpen 子分支（kcChar≥32 追加查询、Backspace 删尾、↑↓ 游标不回绕、Enter→ModalSearchJump、Esc 回动作栏），命中经 FTree+TuiSearchTree 实时派生；RenderModal 增搜索模式（标题 search <root-id>、命中列表选中反色、底部 [jump][close]）；ModalActCount 失败子树 6/否则 5、kActionNames 增 'search'。
- **数据流**：输入全在既有模态独占分支内消费，不经 TuiMapKey，不新增全局键路径（合规撞车警示）；loop 无需改动（模态分支优先已覆盖）。

### 2.3 门测计划

- test_tree.lpr（追加）：① BuildTree 全节点 FirstLine 派生（rkRoot 取首文本/40 字截断/rkTool 面=ToolName）；② TuiSearchTree 命中 ToolName（bash）、命中 rkFinal 文本、大小写不敏感、空查询→0、无命中→0、子树作用域边界（root A 命中不波及 root B）、输出块序。
- test_app.lpr（追加）：taModalAction(kModalActSearch)→ModalSearchOpen=True+清查询；SelNext/Prev 游标（AArg=命中数，不回绕）；taModalSearchClose 复位；taModalOpen 复位搜索态。
- test_session.lpr（追加）：动作栏含「search」（失败子树 6 项/否则 5 项断言翻转）；覆盖层 kcChar 追加/Backspace 删尾/↑↓ 选命中；Enter→taScrollToRow effect LRow=命中节点 BlockStartRow；空查询 Enter 无效果；Esc 先退搜索再退模态；与 S39 失败跳转互不干扰。
- scripts/smoke_tui.py（追加）：六消息含工具调用会话→开模态→搜索 bash→Enter→视口停命中块真字节闭环。

### 2.4 评审结论（原始 sound=false → S43 已处置落地）

评审实证：三仓对照全部逐条成立（grok 两阶段搜索/n-N/空查询/重建不变式、codex 独占输入/逐键重查/两段式 Esc、opencode filter 输入框；code888 侧 kModalAct 常量 L162-167、taScrollToRow L358、模态独占分支 L1148-1162、ModalJumpToFail 先关模态再跳 L974-984、RenderModal LBoxH=LSub+3 L1948-1955、loop 快速路径 ModalRoot<>'' 直走 ApplyEvent L117-121 可达、tree.pas FirstLine 截断 L165-176 与 ARoot<0 guard、core LowerCase ASCII-only L33-34），无 FPC RTL 违规。结论为**测试计划不完整（两条索引断言必红）+ 跳转模态关闭语义含糊 + 匹配面局限**，故 sound=false。保留 issues：

1. **重新编号破既有断言且测试计划未覆盖**：kModalActSearch=2 使 fold→3、locate→5，tests/tui/test_session.lpr 的 TestTreeModalFold（L1729 CheckEqual(2,ModalSel)，Enter 将开搜索而非折叠→fold toggles 断言必红）与 TestModalJumpFail（L1872-1890 ↓×4 落索引 4=Close 而非 locate→smFixed/Offset 断言必红）均不在计划的『断言翻转』之列。
2. **搜索跳转的模态关闭语义含糊**：方案写『关搜索+taScrollToRow』，但 S39 ModalJumpToFail（session.pas L974-984）是先 taModalClose 再跳（模态覆盖层会遮住命中块）；若 Enter 只关搜索不关模态，跳转目标被覆盖层遮挡，且测试只断言 scroll effect 未断言模态状态。
3. **『按内容过滤』名不副实**：匹配面=40 字首行 FirstLine+ToolName（tree.pas L165-176 截断），rkFinal/rkCommentary/rkRoot 首 40 字之后与 rkTool 工具结果正文不可搜，agent 会话最常见的『工具输出关键词』将零命中。
4. **边界用例缺失**：零命中 Enter（ModalSearchJump 需 no-op）、空查询 Backspace、隐式根『… 续』空 FirstLine 均未入测试计划（仅『空查询 Enter 无效果』）。
5. **ARoot=-1『预留全局』与既有 guard 冲突**：SubtreeOf/FirstFailedTool（tree.pas L272-289/L226-240）对 ARoot<0 直接返回空，TuiSearchTree 照抄该模式则 -1 静默 0 命中而非全树扫描，需显式特判，方案未说明。
6. **『S18/S26 已有 fuzzy 先例』不属实**：S26 picker 过滤是 session.pas L780 RebuildPickerFilter 的 Pos 纯子串，fuzzy 仅 S18 TuiSlashMatch（slash.pas L31）。
7. **core.text.conv.LowerCase 文档注明 ASCII-only**（nextpas.core.text.conv.pas L33-34），非 ASCII（é/Ü 等）大小写折叠不生效，『大小写不敏感子串』范围被高估且方案未注明。
8. **搜索模式框体尺寸未定**：RenderModal（session.pas L1948-1955）按 LSub+3 定 LBoxH，命中列表与子树节点列表长度不同，搜索态高度重算规则未说明。

**S43 处置结果（8 项清零，2026-08-14）**：
- 6 项评审 sound=true 直接清零：#1 重编号断言翻转显式列入门测（TestTreeModalFold ↓×3+ModalSel=3、TestModalJumpFail 6/5 项+↓×5+ModalSel=5、smoke 8.7a ↓↓↓）；#2 跳转=ModalSearchJump 单键原子（复位搜索态→taModalClose→taScrollToRow，与 S39 同构）；#3 匹配面=SearchText 构建期 parts 拼装整条消息全文（#10 分隔、不截断）+ 仅 rkTool 并入 ToolName，FirstLine 维持显示用途；#5 ARoot<0 恒 0 命中、-1 冻结为『全局语义的文档占位』（docstring 注明禁止复用，未来须新独立入口）；#6 S26=Pos 纯子串先例已内化（§2.1 引句为证）、fuzzy 仅 S18 TuiSlashMatch 反例；#7 引入 core `text.unicode.UTF8ToLower` 逐码位 Unicode simple lowercase（ASCII 快速路径等价，ß 不折 ss、不 NFC/NFD）。
- 2 项评审 sound=false 未清零、修正值吸收后清零：#4 边界用例（'zz' 零命中态渲染断言防 'b' 误命中根首行、零命中/空查询 Enter 与空查询 Backspace 均 no-op、隐式根 SearchText 空恒不命中）；#8 框体尺寸（LBoxH=4+max(1,min(命中数,8)) 上限 12、底部锚定 LY=Scrollback.Bottom−LBoxH−1、100×30 档 Bottom=20 下断言行号整体 +1、动作栏恒行 18、命中循环新写带断行守卫）。
- 落地验证：test_tree 17（+4 组：SearchText 构建/全文命中/边界/Unicode 折叠）+ test_session 53（+3 组 + 2 处索引断言翻转）+ smoke 8.7a 注入改 + 新轮 8.8，33 套件全绿。

### 2.5 作者建议（已执行）

**S43 已实现**，原 8 项修订建议全部落实（逐项定案见 §2.4 处置结果与本节逐条）：① 重编号断言翻转显式列入门测；② 跳转=先关模态再跳（ModalSearchJump 同构 ModalJumpToFail）并断言模态状态；③ 匹配面=SearchText 整条消息全文+仅 rkTool ToolName；④ 边界用例补齐（零命中/空查询 Enter no-op、空查询 Backspace no-op、隐式根空 SearchText）；⑤ ARoot=-1 显式特判恒 0 命中；⑥ fuzzy 引用修正（S26=Pos 纯子串、fuzzy 仅 S18）；⑦ 引入逐码位 Unicode simple lowercase（UTF8ToLower）；⑧ 搜索框高 4+max(1,min(命中,8)) 上限 12 底部锚定。

---

## 3. 方向三：子树统计（TREE §3.3 首行 · M13 S42）— 已落地（评审 issues 全部清零）

> **收口增量已清零 8 项评审 issues 并完整落地**：源码（tree.pas TSubtreeStats/SubtreeStats/FormatTokensCompact/Summary 增强 + session.pas 模态脚注）、门测（test_tree 13 + test_session 50）、文档（TREE.md §1/§3.1/§3.2/§3.3、ROADMAP M13）、closeout 工作流复核又抓出 issue 1 衍生真实缺陷（2 位小数前导零）并修复+补断言。

### 3.1 三仓对照结论

**借鉴（逐条实证）：**

- **codex**：ThreadGoal 的『统计 record + 独立格式化函数』模式与 format_tokens_compact 紧凑格式（63.9K/8.2k 风格，status/helpers.rs L111-147、goal_display.rs L101-109）——本方案拆出纯数据 TSubtreeStats + 纯展示 FormatTokensCompact，与 tree 纯函数纪律一致。
- **opencode**：按组件拆分 token 的展示理念（input/output/reasoning，session-event.ts L163-184、prompt/index.tsx L267-271）——但快照**无分侧字段、只有一个总量**（protocol.pas L1543 将 TokensUsed 赋为 InputTokens+OutputTokens 总量），仅保留『token 汇总』口径，实施文案不得按『输出 token』表述。
- **grok**：Turn{prompt_index,end_index,status}（scrollback/state/types.rs L29-37）证实『根+子树』即业界对话单位（与 RootOf/子树同构，无需新结构）；折叠块紧凑摘要手法（评审修正：仅见 'N more' 折叠头与 +N/-M 摘要 verb_group.rs L199、appearance/config.rs L459，表述为『紧凑折叠头/摘要』，不称右对齐）。

**拒绝：**

- 拒 codex 会话级聚合（ThreadTokenUsage total/last 需服务端状态库 + usage 事件流，且非每子树粒度）；拒 opencode step.ended 事件携带 cost/tokens 的聚合管道（为统计引入事件链，与快照重投影纯派生相悖）；拒 grok appearance::cache（TOML 持久化折叠标志属『折叠持久化』方向=未决 3，非本切片）。
- 拒耗时统计（TMessage 无时间戳字段，协议零改动纪律下数据不可得，拒绝以消息序伪近似）；拒 TokensIn（快照无输入侧）；拒子代理数（TResponseNode 无 Subagent 标志，工具名匹配 run_agent 脆弱）。
- 无需 core 反哺（仅 uses 既有 nextpas.core.text.conv），不需 worktree。

### 3.2 设计要点（已实现）

- **数据流**：SetSnapshot → TuiBuildTree（不变）→ 新纯函数 SubtreeStats 单遍聚合 → Summary（折叠摘要行）与 RenderModal（模态脚注）消费；**dispatch/键盘映射/scrollback 核心不动，渲染路径按需扩展**（规避 S38/S39/S40『TuiMapKey 让位』同源地雷）。
- ① tree.pas 新增 TSubtreeStats{Nodes,Tools,FailedTools,Finals,TokensUsed,BlockCount} + SubtreeStats(ATree,ARoot)：O(subtree) 单遍扫 [ARoot,下一根)，并把 Summary 原 2~3 遍扫描收敛为 1 遍；② 新增 FormatTokensCompact（**五级大写 K/M/B/T**，<1000 原样 / 就近舍入 half-up / 2 位小数 LDec<10 左补零 / 999999→'1000K' 属预期进位），替换 Summary 与模态节点行的 IntToStr；③ Summary 增强为『❯ <首行> · N 响应 · K 工具 · F✗ · M tok（Enter 展开）』，零值项省略，新增可选 AMaxWidth 预算参数（session 侧传 wrap 宽度，截首行段保统计段与尾缀——TBuffer.SetString 按缓冲宽右截断已实证）；④ session.pas RenderModal 节点列表后加统计脚注行『N 响应 · K 工具（F 失败）· M tok · B 块』，LBoxH := LSub + 4；⑤ 诚实排除耗时/TokensIn/子代理数（前置=protocol 扩展，归未来）；Finals 聚合但**预留**（消费方不展示，closeout issue 3 注记）。
- **实现步骤（已完成）**：tree.pas 纯函数 → session 渲染接入 → tests 红→绿（TDD：补断言 1050→'1.05K' 先红后绿）→ TREE.md 划除『子树统计』行 + ROADMAP M13 追加 S42。

### 3.3 门测计划（已落地，test_tree 13 + test_session 50）

- test_tree.lpr（+4 组，已注册）：TestSubtreeStats——FullSnap→{Nodes=5,Tools=1,FailedTools=0,Finals=1,**BlockCount=4**（倒置区间计 0）}；工具失败 Ok=False→FailedTools=1 块数不变；token 1000+9000→10000；双根快照各子树隔离；隐式根[0,-1]→3 节点 1 块；单零块 mrUser→1 节点 0 块；ARoot 越界/-1→全零；TestSummaryEnriched——『❯ 请修复 bug · 4 响应 · 1 工具（Enter 展开）』/失败『· 1✗』/token『· 8.2K tok』/单根无响应段/AMaxWidth=40 整行≤40 保 ❯ 与（Enter 展开）/≤0 不裁剪；TestFormatTokensCompact——0/负值→0/640/999 原样、1000→'1K'、8200→'8.2K'、63900→'63.9K'、999950/999999→'1000K'（half-up 进位）、**1050→'1.05K'、1005→'1.01K'、1094→'1.09K'、1005000→'1.01M'（2 位小数前导零，closeout issue 1 复核新增）**、1200000→'1.2M'、1e9→'1B'、1e12→'1T'；TestTokensUsedTotal——FoldStreamDeltas in=5000+out=3200→TokensUsed=8200、snap 后 Summary 含『8.2K tok』。
- test_session.lpr（+2 组，已注册）：TestModalStatsFooter——场景 A『4 响应 · 1 工具 · 5 块』无 tok/失败段；场景 B 失败变体『3 响应 · 1 工具（1 失败）· 8.2K tok · 4 块』且断言 '8200tok' 不出现（节点行紧凑化）；TestTreeFoldSummaryBudget——FoldRoot 后窄窗渲染摘要行保留『❯』且含（Enter 展开）、行长≤视口宽。

### 3.4 评审结论（原始未通过 sound=false → 已全部清零落地）

评审实证（当时状态）：code888 侧 Summary 现 3 遍扫描（tree.pas L301-330，S42 已收敛为单遍 SubtreeStats）、TResponseNode 无 Subagent/时间戳字段（L28-36）、uses 仅 nextpas.core.text.conv+code888（L17-24）、RenderModal LBoxH=LSub+3（L1950）、L1457 唯一 Summary 调用点、protocol.pas TMessage 无时间戳（L118-120）且 L1543 TokensUsed=input+output、MessageBlockCount（scrollback.pas L454-501）、test_tree FullSnap（L79-90）/MsgFinal 无 parts（L29-35）、TREE.md §3.1『· ✗1』、core text.conv FloatToStrF/FormatFloat（L12-14）支撑 FormatTokensCompact、TBuffer.SetString 右截断（buffer.pas L392-419）验证 AMaxWidth 理由。三仓引用逐条实证成立，无 FPC RTL 违规，无需 worktree。结论为**测试计划断言值错误 + 统计口径未定 + 文档同步缺失**，故 sound=false。保留 issues：

1. **test_tree.lpr 门测计划断言 FullSnap→BlockCount=7 落空**：MsgFinal 无 Parts（test_tree.lpr L29-35），按 MessageBlockCount（scrollback.pas L454-501）子树实为 4 块（u1/a1/a2/t1 各 1、a3 为 0），7 疑误抄自 TestTreeFoldViewport 手造 BlockTo=6（L222），照写必红。
2. **『快照只有输出侧/仅保留输出 token 汇总』理由不实**：protocol.pas L1543 将 Budget.TokensUsed 赋为 InputTokens+OutputTokens 总量，runtime 主路径均经此，树节点 TokensOut 实为总量而非输出侧，后续展示文案不得按『输出 token』口径表述。
3. **『状态机/键盘/渲染管线零改动』言过其实**：③④ 改动 session.pas RenderViewport（L1457 折叠摘要构建）与 RenderModal（L1928/L1950 LBoxH）即渲染路径，仅 dispatch/键盘映射/scrollback 核心未动。
4. **零块消息节点产生倒置块区间**（如 FullSnap final 节点 BlockFirst=4>BlockLast=3），TSubtreeStats.BlockCount 的统计口径（节点 span 求和 vs 子树首末块区间）未定义、测试未覆盖，且该场景也连带影响模态『B 块』数值。
5. **grok『折叠块右对齐紧凑摘要』借用手法证据不足**：仅查到 'N more' 折叠头与 +N/-M 摘要（verb_group.rs L199、appearance/config.rs L459），未见右对齐渲染实现。
6. **Summary 新格式『F✗』与 TREE.md §3.1 既有产品稿『· ✗1』不一致**，方案只划除 §3.3 行、未同步修订 §3.1 示例行，会造成文档×实现漂移。
7. **FormatTokensCompact 边界语义未定**：codex 源在 999,999 会进位成 '1000K'（helpers.rs L122-147），且方案正文写小写 'k'、测试写 'M'、对照源用大写 'K'，规格与断言大小写/进位规则未统一。
8. **TestModalStatsFooter 仅断言『响应/工具/块/失败』字符串存在而不断言具体计数**（如『5 块』『1 工具』），弱断言无法捕捉 BlockCount/工具数语义错误，应补数值断言。

**清零状态（closeout 工作流复核，2026-08-12）：8 项全部清零并落地** —— ① FullSnap BlockCount 断言修为 4（倒置区间计 0）并绿；② 口径改『token 总量』并统一文案（TokensUsed=Input+Output）；③ 声称改『dispatch/键盘映射/scrollback 核心不动，渲染路径按需扩展』；④ BlockCount 定案=子树内非空块数（span 求和、倒置区间计 0），补倒置区间与单零块测试，模态『B 块』同步；⑤ grok 表述改『紧凑折叠头/摘要』；⑥ TREE.md §3.1 示例行已同步新 Summary 格式；⑦ 定案整数 half-up 就近舍入 + 大写 K/M/B/T + 999999→'1000K' 属预期进位（规格 §3.5 ⑦同步改写）；⑧ 模态脚注双场景数值断言已补。**复核新增真实缺陷**：FormatTokensCompact 2 位小数路径 LDec<10 丢前导零（1050→'1.5K' 应为 '1.05K'，原测试取值恰好避开 [1005..1094] 波段）——TDD 先补断言（红）→ 左补零修复（绿），并补 M/B/T 同型带断言（1005000→'1.01M'）。

### 3.5 作者建议（已执行）

**按建议落地为收口增量**：本方向依赖最少（tree.pas + session.pas 两处渲染）、门测并入既有套件（无 Makefile 新增注册、无 smoke 变更、无键盘路径、零 core 反哺），8 项评审问题全部在实施增量内清零：① BlockCount 断言改 4；② Tok 口径改『token 总量』并统一文案；③ 声称改为『dispatch/键盘映射/scrollback 核心不动，渲染路径按需扩展』；④ BlockCount 口径定案（子树内非空块数，『零块节点不计/倒置区间计 0』，补倒置区间测试）并同步模态『B 块』；⑤ grok 借用手法表述修正为『紧凑折叠头/摘要』；⑥ TREE.md §3.1 示例行同步新 Summary 格式；⑦ FormatTokensCompact 进位/大小写规格定案（对齐 codex：**≥1000 就近舍入（0.5 进位），进位由舍入自然产生，999,999→'1000K' 属预期**，统一大写 K/M/B/T 五级，2 位小数 LDec<10 左补零）；⑧ 补数值断言（模态脚注双场景）。清零后作为**第二刀已实施收口**（S42）。

---

## 4. 下一步

按 **order** 顺序逐方向实施，**每方向一个独立增量**，遵循项目纪律：

1. **TDD 红→绿**：先写/改门测（含评审问题对应的断言修正）→ 确认红 → 实现 → 绿。
2. **每增量回归**：全量 `make test`（32 套件 → 方向一后 33 套件）+ `make smoke-tui` 全轮绿后收口。
3. **提交惯例**：按 `feat(tui)`（源码/门测/smoke 脚本）与 `docs(tui)`（TREE.md §3.3/未决 3 定案、ROADMAP M13 S41 行）拆分提交，提交信息写清「改了什么、为什么」。
4. **评审问题清零为入序前置**：方向一（sound=true）可直接开工；方向二/三（sound=false）为暂缓方向，须先在其增量中解决全部评审 issues（issue 清零即视为评审问题解决，实现与清零同增量完成，不额外铺多方向半成品）。
5. **零 core 反哺**：三方向均只用既有 nextpas.core.* API，无需 worktree，不触碰共享库。
6. 每个增量不得连带改动其它方向的半成品（按模块开发纪律，一次主攻一个）。

**具体次序与理由：**

- **第一刀 折叠持久化**：唯一评审通过的方向，未决 3 定案落地（重启恢复折叠 = 产品级价值），零键盘路径风险；其 8 项评审补充事项全部可在增量内消化（含 SGR 鼠标注入基建 + Makefile 注册）。**已落地收口（S41，源码+门测+smoke+文档四件套全绿）。**
- **第二刀 子树统计**：依赖最少、门测最易绿（并入既有套件、无新文件注册）、无键盘/smoke 变更；评审问题均为规格与断言级修正，增量内清零并**已落地收口（S42，TREE.md §3.3 首行划除 ✅，ROADMAP M13 追加）**。
- **第三刀 子树搜索**：收益最高但改动面最大（模态搜索状态机、kModalAct 重编号牵动既有断言、匹配面产品语义需先定案、smoke 需鼠标注入），评审问题性质偏设计缺口，放最后，等前两刀收口后基建就绪再实施。

> 三方向均已在对抗评审中确认：无 FPC RTL 违规、无 core 绕过、测试可执行；未决事项仅剩实现细节与本文所列评审 issues。