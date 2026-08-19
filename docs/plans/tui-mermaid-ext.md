# mermaid 渲染横向扩展（刀 25）— 设计定案

> 状态：**已实现（2026-08-18 刀 25 + 刀 26 + 刀 27 + 刀 28 + 刀 29 + 2026-08-19 刀 30/31/32/34/35 + 2026-08-20 刀 36/37 收口，commit 见 ROADMAP §8）**；登记：next-plans 刀 6/7/8/9/10（挂账清项）。
> 背景：刀 24 收口挂账多项全部兑现：classDiagram / erDiagram / subgraph 分组 / direction 四轨 / **自环边** / **反向边多母线分层** / **跨组·同组反向组合** / **subgraph 内自环让位组框** / **多母线标签碰撞** / **同母线同位标签错位** / **跨层标签宽度差异** / **嵌套 subgraph** / **affordance 行**。另核验：sequence 激活条 **grok 亦无**（`"activate" | "deactivate"` 与 create/destroy/title 同列整行跳过）→ 双向挂账平账；er PK-FK、class namespace/click/style **grok 亦文本/亦跳过** → 平账。

## 1. 需求

- `classDiagram`：类盒（`«annotation»` 标题 / 属性 / 方法三区格）+ 类关系（继承/组合/聚合/箭头，实线/虚线）+ 泛型 `~T~→<T>` + 基数 `"many" -- "1"`
- `erDiagram`：实体盒（标题 / 属性区格）+ 实体关系（`A ||--o{ B : rel`，卡度 6 字符操作符）+ 别名 `p[Person]`
- direction：flowchart/graph 的 `TB/TD/LR/RL/BT`（class/er 也认 direction 语句）
- subgraph 分组：`subgraph id[标题] ... end` 视觉分组盒

## 2. 三家对照（关键设计 · 强制）

| 仓 | 实现 | 借鉴 / 拒绝 |
|----|------|-------------|
| `~/projects/grok-build`（锚） | `mermaid.rs`（查证）：**subgraph** `parse_graph` 栈式分组 + `render_grouped`（递归 scope：组作为布局 item、组间边、keep 剪枝；MAX_GROUPS=24/MAX_GROUP_DEPTH=6）；**classDiagram** `parse_class`（类块/`<<ann>>`/`A : member`/`CLASS_OPS` 14 操作符/泛型/基数/direction）+ `NodeExtra::Compartments` 多区格盒；**erDiagram** `parse_er`（实体块/裸实体/`p[Person]` 别名/6 字符关系 op）+ 同 Compartments 盒；**direction** 布局分 `vertical/place_td` 与 `horizontal/place_lr` 两轨，`BT/RL` 复用后**整画布翻面**（行/列序反转 + 箭头字符换向，文字保持正读）；关系头 glyph `△▽◁▷/◆/◇`；点线 `..`＝Dotted style；MAX_MEMBERS=8 截断 '…' | **借鉴**：四项全锚；Compartments 区格盒；head glyph 表；direction 两轨 + 翻面；卡度映射表 `er_card`（`||→1`、`o|→0..1`、`}|→1..*`、`o{→0..*`） |
| `~/projects/codex` | 无 mermaid 渲染 | 拒绝 |
| `~/projects/opencode` | 无渲染 | 拒绝 |

**关键决策**：

- **D1 范围**：classDiagram + erDiagram + direction（TD/LR，BT/RL 翻面）+ subgraph（**分组盒**）。嵌套 subgraph（组中组）**刀 36 收口**：子组框递归并入父框（框套框）+ 跨层边分歧锚；不引入 grok 递归 build_scope 布局（单画布全局 rank 布局 + 收缩盒），外层直连节点可能几何落入内层组包围盒 —— 聚类布局问题挂账（低优先）。
- **D2 结构扩展**（`code888.tui.mermaid` 单文件，其余文件零改动——blockrender/scrollback 不感知图型）：
  - `TMermaidShape` 加 `msCompartment`（多区格盒）；`TMermaidNode` 加 `Chambers: array of TMermaidRows`（区格：class = 标题/attrs/methods 三区，er = 标题/attrs 两区；每区格为行数组）
  - `TMermaidHead` 加 `mhTriangle`/`mhDiamondFill`/`mhDiamondOpen`；`TMermaidLineKind` 加 `mlDotted`
  - `TMermaidGraph` 加 `Dir: TMermaidDir`（td/lr；bt/rl 由 td/lr + 翻面表达）+ `Groups: array of TMermaidGroup{Id, Caption}` + `GroupOf: array of Integer`（节点 → 组下标，-1 无）
  - `TMermaidKind` 加 `mkClass`/`mkEr`（kind 判定：classDiagram/erDiagram 首行）
- **D3 布局**：`LayoutFlowchart` 方向参数化 —— TD：rank 行横排；LR：rank 列纵排。**刀 26 收口**：`TMermaidDir` 四值 (mdTD/mdBT/mdLR/mdRL)——**BT/RL 语义用 rank 处理序反转实现**（BT：rank0 最底；RL：rank0 最右；等效 grok 整画布翻面但规避字符镜像/中文正读问题），锚点镜像（BT 源顶出/目标底入、RL 源左出/目标右入）+ head glyph 端序对调；**LR 列间隙按最大边标签显示宽自适应**（锚 grok `place_lr` `base_gap = max(GAP_X+1, max_label+3)`）；**环反向边绕行母线**（锚 grok route_back/route_back_lr：TD/BT 右缘→右侧母线列、LR/RL 底缘→底部母线行，画布按需扩边 1，头 TD 反向 ◀ / LR 反向 ▲ 水平/垂直进入目标——修复环图 `A→B→A` 收尾边静默丢边）。class/er 复用同一布局。subgraph 组盒 = 组内节点包围盒扩 1 格 + 顶部标题行；**边布线不感知组**（跨组边锚点从组边缘外引——TD From 组底行/Dest 组顶行；LR From 组右缘/Dest 组左缘；BT/RL 镜像）。**刀 27 收口——自环边**（`A --> A`，锚 grok `route_self` + `extra_h`/`box_w.max(7)`/`self_label_w`）：自环节点盒下预留 2 行绕行区（LExtra，行高/列高含扩）+ 盒最窄 7（route_self 需 ret_x > exit_x）+ 标签右扩 2+标签宽；绘制 `DrawSelfLoop`——**TD/LR/RL 盒下环**（底框 `┬` 接出 → `│` → `╰` → `─` → `╯` → `▲` 头指回盒底）、**BT 盒上环**（顶框 `┴` 接出 → `╭` → `╮` → `▼` 头指回盒顶 = grok 整画布翻面后的等效形态），dotted 用 `╎/╌`；自环在 DrawEdgesTd/Lr 两遍循环前拦截（防画穿盒/丢边）；**顺带修复两处既有潜伏 bug**：FindEdgeOp `-.->` 字符序错误（查 `--.>` 致点线箭头永不匹配、`-> Y` 沦为节点）与 `mlDashed` 不渲染点线（渲染判定仅认 mlDotted）——`IsDotted` 统一两值。**刀 28 收口——反向边多母线分层**（锚 grok `lane_spans` + `assign_tracks` 贪心区间染色）：反向边不再共用单母线——`AssignBackLanes` 收集每反向边 span（TD/BT 垂直段行区间 `[min(cy),max(cy)]`、LR/RL 水平段列区间，判定公式与 Anchors OK 逐方向精确一致，防正常边误判），按起点升序排序后贪心染色：**区间不相交（留 2 格间隙）或同源/同目标 → 兼容共母线**（`e2+2<=s || e+2<=s2 || f2==f || t2==t`，锚 grok 原式）→ `BusSlot` 槽位 → 母线列/行 = `lane_base + slot`（slot 0 贴内容侧 = 旧版单母线坐标，零回归）；画布按母线层数扩边（TD/BT 加宽、LR/RL 加高）；每边水平段/垂直段按自身槽位定位——**多环并存分列分层不重叠**、**同源/同目标环共干线**；顺带修复既有几何缺陷「反向边水平段/垂直段画穿兄弟盒」（`│─D─│` 盒内出横线）：`InNodeBox` + `CvLineHSkipBoxes`/`CvLineVSkipBoxes` 盒内格跳过（盒先画边后画，盒内空格格不再被掩码覆盖）。**刀 29 收口——跨组·同组反向组合**（挂账「锚点未外扩到组缘」兑现）：**判定统一**——新模块级 `IsBackEdge`（Anchors OK 判定含跨组组缘外扩的单一真理源：TD/BT 比组缘行、LR/RL 比组缘列，仅 LFG<>LDG 外扩——`GroupRect` 包围盒坐标），`DrawEdgesTd/Lr` 的 Anchors 与 `AssignBackLanes` 染色**共用同一判定**，杜绝「布局未染色退化 lane 0」类判定分叉（跨组反向边真实染色 + 画布按层扩边）；**端头外扩**——反向边源/目标端头（◀/▲）与目标汇入段在**端点属组**时外扩到组缘外 1 列（组右线列 = 盒右缘+1，原头骑组框线致组框断格）：TD 目标头/源端头 `组右缘+1`、LR 目标头/源端头 `组底缘+1`（不要求跨组——同组环同样骑框，一并修复）；水平段/垂直段终点同步外扩（防头线错位）；头与母线列同位（组右缘+1=母线列）时头覆盖母线垂直段终点 = 箭头即线段终点语义 ✓。**刀 36 增补——嵌套 subgraph**：`TMermaidGroup.Parent`（解析栈 push 时记父，-1 顶层）+ `GroupChain` 根→叶链 + **分歧锚 `EdgeAnchorGroup`**（边两端组链公共前缀后首个分歧组 = 该侧锚定组，全等 → 盒缘；单层下与 GroupOf 逐点等价）+ `BackAnchorGroup`（分歧锚 -1 回退 GroupOf——保刀 29 同组环端头贴组线）只用于反向边头/汇入锚；**GroupRect 递归并入子组框**（各扩 1 格含标题行，父框含子框）；`IsBackEdge` 同位层算前向（贴缘前向边不误判反向）；TD/BT 行距 kGapY+1 + 根组画布重基线（入组边头落空行——组框顶/底行=标题行/框线，紧贴源盒时头与垂直段无处安放）。
- **D4 盒绘**：区格盒 = 标题行 + 侧边框 + `├─┤` 分隔行 + 各区行（Chambers 驱动，标题 wrap ≤2 行、区行截断 kMermaidLabelWidth）；dotted 线 = 文本覆盖 `┄`（横）/`┆`（纵）（非掩码合成；拐角无合成字形，接受）；head glyph 表：Triangle `△▽◁▷`（按方向）、DiamondFill `◆`、DiamondOpen `◇`、Arrow `▶◀▲▼`；**卡度并入边标签**（锚 grok `[card_from, rel_label, card_to].join(" ")`——er 卡度与 class 基数不单独画文本，合成边标签居中显示）。
- **D5 限制（挂账）**：全局 rank + 收缩盒布局下外层直连节点可能几何落入内层组包围盒（聚类布局问题，grok 递归 build_scope 规避）、**Open Image / Copy Image Path 按钮**（grok `DiagramAffordance` 三按钮 + PNG 懒渲染；code888 无 PNG 引擎 → 刀 37 只落地 **[Copy Source]**）、`◇` 标签弱化样式（grok dim label，需 blockrender 样式元数据）、render_mermaid auto/on/off 设置（需 config 面）、er/class 与 sequence 混排（mermaid 不支持）、图上交互。sequence 激活条挂账**平账**（grok 亦仅 skip）；er PK-FK、class namespace/click/callback/style **平账**（grok mermaid.rs 亦文本渲染/整行跳过）。

## 3. 模块改动

- `code888.tui.mermaid`：解析（ParseGraph 加 subgraph/direction 栈与语句；新 ParseClass（锚 grok parse_class 子集：类块/«ann»/`A : member`/CLASS_OPS 14 关系/泛型~T~/基数/direction）；新 ParseEr（实体块/裸实体/别名 `[ ]`/6 字符关系 op 卡度映射/方向））+ 布局（LayoutFlowchart 方向参数化 + 翻面 + 组盒绘制）+ 盒绘（msCompartment 区格盒/Dotted 线/head glyph 表）。

## 4. 测试

- `tests/tui/test_mermaid` 扩（**24 门测全绿**）：class（三区盒断言 «ann»/成员/方法、`<|--` 继承三角、`*--/o--` 组合聚合、泛型、基数并入标签）+ er（内联别名、`||--o{` 卡度并入标签、`..` dotted 横/纵、裸实体块式 `CUSTOMER { 属性 }`）+ subgraph（组标题行、组盒边框、跨组边仍连）+ direction（graph LR 两盒同行 ≥13 列、**RL X 在右 rank0 最右、BT B 顶 A 底 + ▲ 向上**）+ back edge（TD/LR 环 `A→B→A` 反向边 ◀/▲ 母线可见）+ **multi back edge**（TD 两环 2 母线标签 '1'/'2' 异列、LR 两环 2 母线异行、同源两环 1 母线共干线同位标签错位保留（刀 32 断言从同位覆盖改异位）、TD 三环 `┘│││` 3 母线列并存）+ **back edge label spacing**（刀 31：TD/BT 2 字符标签列区间不相交、LR/RL 异行、TD 三环两两互斥）+ **adjacent lane widths**（刀 35：TD/BT 双环 x(1字符)/longlabel(9字符) 相邻母线两标签都显示且列区间不相交——右邻层宽语义判别；LR/RL 母线分行零回归）+ **shared lane labels**（刀 32：TD/BT 同母线同位标签错行、LR/RL 错列四向 p1/q2 都显示且异位）+ **mixed composition**（刀 34：subgraph+自环+反向边母线+标签共图组合回归——标签不丢/角标齐全 + 刀 35 'in'/'back' 相邻母线标签 **≥1 列间隔**严格断言；10 环 9 字符长标签母线区超限 → TooWide 源码框回落固化）+ **cross-group back edge**（TD 跨组单环 `││◀` 组右线完整、TD 跨组双环标签异列、TD 同组环 `││◀`、LR 跨组双环 ▲ + 标签异列）+ **nested subgraph**（刀 36：TD 嵌套前向框套框 `│┌内层` + 外层/内层标题行序 + 头 ▼ 落空行 + 无母线、TD 三层 `││┌三层` 标题行递增、TD 嵌套双向 E↔A 母线 ┼/◀ 保持、LR 嵌套头 ▶ + 行序、BT 嵌套头 ▲ + 行序、TD 外层直连节点进内层头 ▼ 无母线）+ **self loop**（TD `A-->A` ╰╯▲┬、标签 `-->|again|` 盒右侧头行、共存正向边不覆盖环角标、LR 盒下环 ▲ + 正向 ▶、BT 盒上环 ▼ + ╭/╮、dotted `A -.-> A` ╎）+ **self loop in group**（刀 30：TD/LR 绕行区行在组框底线之上、BT 在顶线之下）+ **dotted 顺带**（`X -.-> Y` ┆ 点线）+ 回归（现有 9 例不动）。
+ **affordance 行**（刀 37：art 末行 `◇ mermaid   [Copy Source]` 交互行——`tests/tui/test_scrollback` 14 门测（TestMermaidProjection 行数 11/投影行 + TestMermaidAffordanceHit 命中边界矩阵）+ `tests/tui/test_session` 70 门测（TestMermaidAffordanceCopy 单击 [Copy Source] 显示列 [12,25) → 载荷 = fence 源码、未命中/他行/普通消息 → '' 无 modal、两图各自 y=8/y=12 源正确、中文 fence 源码原样））。
- 全量：make test + check-modules + docs-check + smoke-tui 全绿（test-tui 全套件 0 failed）。

## 5. 挂账（本轮后剩余）

1. 全局 rank + 收缩盒布局下**外层直连节点可能几何落入内层组包围盒**（刀 36 嵌套收口后遗留——grok 用递归 build_scope 整组定位规避，属聚类布局问题，低优先；er PK-FK 结构化 / class 交互语法已**平账**：grok 亦文本/亦跳过）
2. ~~自环边~~（✅ 刀 27）；~~反向边多母线分层~~（✅ 刀 28，grok assign_tracks 区间染色落定）；~~跨组·同组反向组合~~（✅ 刀 29：IsBackEdge 判定统一 + 端头组缘外扩）；~~反向边标签碰撞~~（✅ 刀 31：BusLaneSpans 层间距 = max(1, 层内最大标签宽+1)，母线列/行按槽位累计偏移，相邻母线同位 ≥2 字符标签不重叠）；~~同母线多标签同位互撞~~（✅ 刀 32：同位标签按 E 序错行 TD/BT / 错列 LR/RL，标签第二遍头后统一画——共干线第二条重画母线线不覆盖同位标签）；~~自环 + subgraph 组合~~（✅ 刀 30：LExtra 写回节点 + GroupRect 组框让位 + 画布纵向扩，绕行区 ╰╯/╭╮ 不穿组框）；~~跨类别标签同位紧贴~~（✅ 刀 35：根因非跨类别——'in' 实为反向边母线标签，与 'back' 相邻母线同位碰撞，层间距改右邻层宽语义后 ≥1 列净空；门测 'in'/'back' 严格间隔断言 + x/longlabel 判别用例）；LR/RL 自环右侧/左侧化（现统一盒下环，grok 同款；mermaid JS 语义在侧——低优先）
3. PNG 渲染（需外部引擎/解码器能力）
4. ~~affordance 行~~（✅ 刀 37：[Copy Source] 落地——art 末行 `◇ mermaid   [Copy Source]` + 单击复制 fence 源码，core TClipboard cmOSC52/cmExternal 通道；数据面 MermaidAffords + 纯函数 TuiMermaidAffordHit 显示列判定）；剩余：**Open Image / Copy Image Path**（grok 三按钮之二——需 PNG 引擎/mermaid-to-svg 等价物）、`◇` 标签弱化样式（需 blockrender 样式元数据）、render_mermaid auto/on/off 设置（需 config 面）
5. 图上 hover/点击交互；sequence 激活条（与 grok 一致仅 skip）