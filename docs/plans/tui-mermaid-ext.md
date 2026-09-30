# mermaid 渲染横向扩展（刀 25）— 设计定案

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**已实现（2026-08-18 刀 25 + 刀 26 + 刀 27 + 刀 28 + 刀 29 + 2026-08-19 刀 30/31/32/34/35 + 2026-08-20 刀 36/37/38/39 收口，commit 见 ROADMAP §8）**；登记：next-plans 刀 6/7/8/9/10（挂账清项）。
> 背景：刀 24 收口挂账多项全部兑现：classDiagram / erDiagram / subgraph 分组 / direction 四轨 / **自环边** / **反向边多母线分层** / **跨组·同组反向组合** / **subgraph 内自环让位组框** / **多母线标签碰撞** / **同母线同位标签错位** / **跨层标签宽度差异** / **嵌套 subgraph** / **affordance 行** / **render_mermaid 设置** / **标签弱化样式** / **LR/RL 自环在侧化**。另核验：sequence 激活条 **grok 亦无**（`"activate" | "deactivate"` 与 create/destroy/title 同列整行跳过）→ 双向挂账平账；er PK-FK、class namespace/click/style **grok 亦文本/亦跳过** → 平账。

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
- **D3 布局**：`LayoutFlowchart` 方向参数化 —— TD：rank 行横排；LR：rank 列纵排。**刀 26 收口**：`TMermaidDir` 四值 (mdTD/mdBT/mdLR/mdRL)——**BT/RL 语义用 rank 处理序反转实现**（BT：rank0 最底；RL：rank0 最右；等效 grok 整画布翻面但规避字符镜像/中文正读问题），锚点镜像（BT 源顶出/目标底入、RL 源左出/目标右入）+ head glyph 端序对调；**LR 列间隙按最大边标签显示宽自适应**（锚 grok `place_lr` `base_gap = max(GAP_X+1, max_label+3)`）；**环反向边绕行母线**（锚 grok route_back/route_back_lr：TD/BT 右缘→右侧母线列、LR/RL 底缘→底部母线行，画布按需扩边 1，头 TD 反向 ◀ / LR 反向 ▲ 水平/垂直进入目标——修复环图 `A→B→A` 收尾边静默丢边）。class/er 复用同一布局。subgraph 组盒 = 组内节点包围盒扩 1 格 + 顶部标题行；**边布线不感知组**（跨组边锚点从组边缘外引——TD From 组底行/Dest 组顶行；LR From 组右缘/Dest 组左缘；BT/RL 镜像）。**刀 27 收口——自环边**（`A --> A`，锚 grok `route_self` + `extra_h`/`box_w.max(7)`/`self_label_w`）：自环节点盒下预留 2 行绕行区（LExtra，行高/列高含扩）+ 盒最窄 7（route_self 需 ret_x > exit_x）+ 标签右扩 2+标签宽；绘制 `DrawSelfLoop`——**TD/LR/RL 盒下环**（底框 `┬` 接出 → `│` → `╰` → `─` → `╯` → `▲` 头指回盒底）、**BT 盒上环**（顶框 `┴` 接出 → `╭` → `╮` → `▼` 头指回盒顶 = grok 整画布翻面后的等效形态），dotted 用 `╎/╌`；自环在 DrawEdgesTd/Lr 两遍循环前拦截（防画穿盒/丢边）；**顺带修复两处既有潜伏 bug**：FindEdgeOp `-.->` 字符序错误（查 `--.>` 致点线箭头永不匹配、`-> Y` 沦为节点）与 `mlDashed` 不渲染点线（渲染判定仅认 mlDotted）——`IsDotted` 统一两值。**刀 28 收口——反向边多母线分层**（锚 grok `lane_spans` + `assign_tracks` 贪心区间染色）：反向边不再共用单母线——`AssignBackLanes` 收集每反向边 span（TD/BT 垂直段行区间 `[min(cy),max(cy)]`、LR/RL 水平段列区间，判定公式与 Anchors OK 逐方向精确一致，防正常边误判），按起点升序排序后贪心染色：**区间不相交（留 2 格间隙）或同源/同目标 → 兼容共母线**（`e2+2<=s || e+2<=s2 || f2==f || t2==t`，锚 grok 原式）→ `BusSlot` 槽位 → 母线列/行 = `lane_base + slot`（slot 0 贴内容侧 = 旧版单母线坐标，零回归）；画布按母线层数扩边（TD/BT 加宽、LR/RL 加高）；每边水平段/垂直段按自身槽位定位——**多环并存分列分层不重叠**、**同源/同目标环共干线**；顺带修复既有几何缺陷「反向边水平段/垂直段画穿兄弟盒」（`│─D─│` 盒内出横线）：`InNodeBox` + `CvLineHSkipBoxes`/`CvLineVSkipBoxes` 盒内格跳过（盒先画边后画，盒内空格格不再被掩码覆盖）。**刀 29 收口——跨组·同组反向组合**（挂账「锚点未外扩到组缘」兑现）：**判定统一**——新模块级 `IsBackEdge`（Anchors OK 判定含跨组组缘外扩的单一真理源：TD/BT 比组缘行、LR/RL 比组缘列，仅 LFG<>LDG 外扩——`GroupRect` 包围盒坐标），`DrawEdgesTd/Lr` 的 Anchors 与 `AssignBackLanes` 染色**共用同一判定**，杜绝「布局未染色退化 lane 0」类判定分叉（跨组反向边真实染色 + 画布按层扩边）；**端头外扩**——反向边源/目标端头（◀/▲）与目标汇入段在**端点属组**时外扩到组缘外 1 列（组右线列 = 盒右缘+1，原头骑组框线致组框断格）：TD 目标头/源端头 `组右缘+1`、LR 目标头/源端头 `组底缘+1`（不要求跨组——同组环同样骑框，一并修复）；水平段/垂直段终点同步外扩（防头线错位）；头与母线列同位（组右缘+1=母线列）时头覆盖母线垂直段终点 = 箭头即线段终点语义 ✓。**刀 36 增补——嵌套 subgraph**：`TMermaidGroup.Parent`（解析栈 push 时记父，-1 顶层）+ `GroupChain` 根→叶链 + **分歧锚 `EdgeAnchorGroup`**（边两端组链公共前缀后首个分歧组 = 该侧锚定组，全等 → 盒缘；单层下与 GroupOf 逐点等价）+ `BackAnchorGroup`（分歧锚 -1 回退 GroupOf——保刀 29 同组环端头贴组线）只用于反向边头/汇入锚；**GroupRect 递归并入子组框**（各扩 1 格含标题行，父框含子框）；`IsBackEdge` 同位层算前向（贴缘前向边不误判反向）；TD/BT 行距 kGapY+1 + 根组画布重基线（入组边头落空行——组框顶/底行=标题行/框线，紧贴源盒时头与垂直段无处安放）。**刀 51 增补——LR/RL 自环在侧化**（挂账兑现，mermaid JS 语义对齐；grok route_self 统一盒下环为现款对照、codex/opencode 无渲染拒）：`LExtra` 语义方向感知（TD/BT=绕行行数不变 / LR/RL=侧伸列数）；LR/RL 盒增高 `H := max(H,5)`（端点行 Y+1 出 / Y+H-2 回 + 防御 `LRetY <= LExitY then Exit`），盒最窄 7 与标签右扩 LLabExt 仅 TD/BT；列内纵向累加去 LExtra（侧伸不占纵向）；**RL 右移垫宽**（单节点 rank0 贴 X=0 时左伸 2 列落负列被裁 → 有自环全体 `Inc(X,2)` + `Inc(LTotalW,2)`）；组内自环纵向 bump 收窄为仅 TD/BT（LR/RL 水平外伸由侧伸垫宽 + GroupRect 水平扩承担）；`GroupRect` 方向扩（mdBT 顶扩/mdTD 底扩/mdLR 右扩/mdRL 左扩）；`DrawSelfLoop` 侧环分支——LR：`├` 于 (X+W-1,Y+1) 右框接出 → stub `CvBits(kbL or kbR)`（dotted `╌` 字面）→ `╮` 外伸列 → 竖段 `CvBits(kbU or kbD)`（`╎`）→ `╯` 回折 → `◀` 头指回盒右缘；RL 镜像 `╭─┤` 出 / `╰▶` 回（角标与头相邻无横线格）；实线直线段走掩码与正向边交叉合并 ┼、圆角 CvSet（掩码表无圆角字型）；标签盒下首行左对齐 + **LSideLab 补行**（末 rank 节点下无通道行、LTotalH 止于盒底 → 标签 Y+H 落画布外被 CvSet 静默丢弃 → 带标签自环 `Inc(LTotalH)` 补 1 行；中间 rank 有 kGapY=2 通道天然容纳）。已知限制挂账：组内带标签 LR/RL 自环标签行与组框底线同位冲突（CvSet 文本优先覆写框线字符）。**刀 52 收口——组内带标签自环标签让位**（上述挂账兑现 + TD/BT 同族既有骑右线缺陷（刀 27/30 起：盒右标签起点 X+W+1 骑组框右线、断口=标签宽）一并修复）：节点级 `SelfLabExt` 字段（0=无；TD/BT = 标签宽+2 右扩列数 / LR/RL = 1 底扩行数），布局自环扫描填充 → `GroupRect` 方向感知消费（mdBT/mdTD 右线移到标签尾列外；mdLR/mdRL 底线移到标签行下；嵌套子组递归并入父框天然继承）；`LSideLab` 补行收窄为仅无组执行（有组由 GroupRect 底扩进根组框范围，盲补在根组重定基线后退化为尾空行）。调试实证：UTF-8 盒绘/ASCII 混排行间 Pos 字节偏移不可换算显示列，几何断言须按 UTF-8 首字节扫描显示列取字符。
- **D4 盒绘**：区格盒 = 标题行 + 侧边框 + `├─┤` 分隔行 + 各区行（Chambers 驱动，标题 wrap ≤2 行、区行截断 kMermaidLabelWidth）；dotted 线 = 文本覆盖 `┄`（横）/`┆`（纵）（非掩码合成；拐角无合成字形，接受）；head glyph 表：Triangle `△▽◁▷`（按方向）、DiamondFill `◆`、DiamondOpen `◇`、Arrow `▶◀▲▼`；**卡度并入边标签**（锚 grok `[card_from, rel_label, card_to].join(" ")`——er 卡度与 class 基数不单独画文本，合成边标签居中显示）。
- **D5 限制（挂账）**：全局 rank + 收缩盒布局下外层直连节点可能几何落入内层组包围盒（聚类布局问题，grok 递归 build_scope 规避）、**Open Image / Copy Image Path 按钮**（grok `DiagramAffordance` 三按钮 + PNG 懒渲染；code888 无 PNG 引擎 → 刀 37 只落地 **[Copy Source]**）、**`◇` 标签弱化样式已实现（刀 39）**：'◇ mermaid' 标签 → syntax `lgMermaidQuiet` 令牌（tkComment = 主题 Dim），gap + [Copy Source] 保持块基础色——锚 grok `mermaid_content.rs` 标签 gray_dim / `media.rs` paint_diagram_affordances 前景（标签永不抢按钮视觉权重）；走现有 token 染色管线，无需样式元数据）、er/class 与 sequence 混排（mermaid 不支持）、~~图上交互~~（✅ **刀 47：节点点击复制 + 节点 hover 高亮 + 整图折叠展开**——数据面 `TMermaidNodeHit{Row,ColFrom,ColTo,NodeIdx,Caption}` + `CollectNodeHits`（逐节点逐盒行 span，**整盒含边框 = 命中区**）→ `TScrollbackBlock.MermaidNodeHits` 投影（折叠/off 清空）；hover = `htMermaidNode` + `ApplyNodeHoverHighlight`（刀 46 scan 哲学：每帧全量重写可见节点 span cell 命中 +Bold/未命中 -Bold，自愈无记账，链接节点内优先）；点击 = affordance label 区 [0,12) 折叠切换 / 节点盒复制 Caption（刀 37 同剪贴板通道）/ 按钮区复制源码不变；折叠 = 内容指纹 key（fence 源串）存 `TTuiState.MermaidFoldKeys`（**不持久化**）→ `SetMermaidFoldKeys` 重投影 1 行摘要 `◇ mermaid   ▸ N 行`。**render_mermaid 设置（auto/on/off）已实现（刀 38）**：art 恒渲染（含 off——Unicode 盒绘由消息投影产），off 仅省 affordance 交互行（`MermaidDisplay::SourceOnly` vs `Affordances`，锚 grok `mermaid_display`）；终端能力从不被查询，auto≡on 显示同效；config 键 `render_mermaid`（cli schema 枚举校验）+ `/mermaid [auto|on|off]` 命令（无参 auto↔off 切换）+ `efMermaidSetting` 即时重投影（RawLines 投影源）。sequence 激活条挂账**平账**（grok 亦仅 skip）；er PK-FK、class namespace/click/callback/style **平账**（grok mermaid.rs 亦文本渲染/整行跳过）。

## 3. 模块改动

- `code888.tui.mermaid`：解析（ParseGraph 加 subgraph/direction 栈与语句；新 ParseClass（锚 grok parse_class 子集：类块/«ann»/`A : member`/CLASS_OPS 14 关系/泛型~T~/基数/direction）；新 ParseEr（实体块/裸实体/别名 `[ ]`/6 字符关系 op 卡度映射/方向））+ 布局（LayoutFlowchart 方向参数化 + 翻面 + 组盒绘制）+ 盒绘（msCompartment 区格盒/Dotted 线/head glyph 表）。

## 4. 测试

- `tests/tui/test_mermaid` 扩（**24 门测全绿**）：class（三区盒断言 «ann»/成员/方法、`<|--` 继承三角、`*--/o--` 组合聚合、泛型、基数并入标签）+ er（内联别名、`||--o{` 卡度并入标签、`..` dotted 横/纵、裸实体块式 `CUSTOMER { 属性 }`）+ subgraph（组标题行、组盒边框、跨组边仍连）+ direction（graph LR 两盒同行 ≥13 列、**RL X 在右 rank0 最右、BT B 顶 A 底 + ▲ 向上**）+ back edge（TD/LR 环 `A→B→A` 反向边 ◀/▲ 母线可见）+ **multi back edge**（TD 两环 2 母线标签 '1'/'2' 异列、LR 两环 2 母线异行、同源两环 1 母线共干线同位标签错位保留（刀 32 断言从同位覆盖改异位）、TD 三环 `┘│││` 3 母线列并存）+ **back edge label spacing**（刀 31：TD/BT 2 字符标签列区间不相交、LR/RL 异行、TD 三环两两互斥）+ **adjacent lane widths**（刀 35：TD/BT 双环 x(1字符)/longlabel(9字符) 相邻母线两标签都显示且列区间不相交——右邻层宽语义判别；LR/RL 母线分行零回归）+ **shared lane labels**（刀 32：TD/BT 同母线同位标签错行、LR/RL 错列四向 p1/q2 都显示且异位）+ **mixed composition**（刀 34：subgraph+自环+反向边母线+标签共图组合回归——标签不丢/角标齐全 + 刀 35 'in'/'back' 相邻母线标签 **≥1 列间隔**严格断言；10 环 9 字符长标签母线区超限 → TooWide 源码框回落固化）+ **cross-group back edge**（TD 跨组单环 `││◀` 组右线完整、TD 跨组双环标签异列、TD 同组环 `││◀`、LR 跨组双环 ▲ + 标签异列）+ **nested subgraph**（刀 36：TD 嵌套前向框套框 `│┌内层` + 外层/内层标题行序 + 头 ▼ 落空行 + 无母线、TD 三层 `││┌三层` 标题行递增、TD 嵌套双向 E↔A 母线 ┼/◀ 保持、LR 嵌套头 ▶ + 行序、BT 嵌套头 ▲ + 行序、TD 外层直连节点进内层头 ▼ 无母线）+ **self loop**（TD `A-->A` ╰╯▲┬、标签 `-->|again|` 盒右侧头行、共存正向边不覆盖环角标、LR 盒下环 ▲ + 正向 ▶、BT 盒上环 ▼ + ╭/╮、dotted `A -.-> A` ╎）+ **self loop in group**（刀 30：TD/LR 绕行区行在组框底线之上、BT 在顶线之下）+ **dotted 顺带**（`X -.-> Y` ┆ 点线）+ 回归（现有 9 例不动）。
+ **affordance 行**（刀 37：art 末行 `◇ mermaid   [Copy Source]` 交互行——`tests/tui/test_scrollback` 14 门测（TestMermaidProjection 行数 11/投影行 + TestMermaidAffordanceHit 命中边界矩阵）+ `tests/tui/test_session` 70 门测（TestMermaidAffordanceCopy 单击 [Copy Source] 显示列 [12,25) → 载荷 = fence 源码、未命中/他行/普通消息 → '' 无 modal、两图各自 y=8/y=12 源正确、中文 fence 源码原样））。
+ **render_mermaid 设置**（刀 38：auto/on/off 显隐 affordance 行——`tests/tui/test_scrollback` 16 门测（TestMermaidSettingApi：canonical 解析矩阵 auto/on/off/未知/空/大小写回退 + 往返 + 显隐判定；TestMermaidSettingProjection：默认 auto 9 行 → off 8 行 + MermaidAffords 清空 + 命中恒 miss → auto 恢复 → on 同效 → 同值 no-op + 非 mermaid 块零影响）+ `tests/tui/test_session` 71 门测（TestMermaidSettingSlash：/mermaid 无参 toggle → efMermaidSetting 'off' + 消费后渲染无行 + 单击无命中 → 恢复可点 → 带参 off/on/非法回退）+ `tests/phase1` 91 门测（cli schema：三值合法 + 非法枚举/类型 → 退出码 3））。
+ **affordance 标签弱化**（刀 39：`◇ mermaid` 标签 → 主题 Dim、[Copy Source] 按钮保持块基础色——锚 grok `mermaid_content.rs` 标签 gray_dim / `media.rs` paint_diagram_affordances 前景；走 token 染色管线：syntax `lgMermaidQuiet`（TokenizeLine 产 '◇ mermaid' 11 字节 = tkComment = 主题 Dim，gap+按钮 = tkText = 基础色）+ scrollback 纯函数 `TuiIsMermaidAffordRow` + render.RenderSel Lang 授予——`tests/tui/test_render` 12 门测（TestMermaidAffordDim：标签显示列 0..8 = Dim / tkComment 色、gap 列 9 与按钮列 12/19 = 块基础色 Text、art 行零影响）+ `tests/tui/test_scrollback` 17 门测（TestMermaidIsAffordRow：affordance 行 → True、art 行/越界/负行/plain 块/off 模式 → False 矩阵））。
- 全量：make test + check-modules + docs-check + smoke-tui 全绿（test-tui 全套件 0 failed）。

## 5. 挂账（本轮后剩余）

1. ~~全局 rank + 收缩盒布局下**外层直连节点可能几何落入内层组包围盒**~~（✅ **刀 59 聚类重叠消解**：布局后 `ResolveClusterOverlaps` 组子树刚体平移——外来节点盒/异组框与本组框矩形相交时，整簇沿平移轴（TD/BT 纵轴下移、LR/RL 横轴右移）推离至脱离；最深组优先、迭代至不动点、画布按实际最大缘+根框边距重算；不动列分配与 barycenter 序，既有几何零扰动。grok build_scope 整簇定位为设计期规避，code888 为渲染期后处理近似——语义等价：组永不被外来节点视觉侵占；er PK-FK 结构化 / class 交互语法已**平账**：grok 亦文本/亦跳过）
2. ~~自环边~~（✅ 刀 27）；~~反向边多母线分层~~（✅ 刀 28，grok assign_tracks 区间染色落定）；~~跨组·同组反向组合~~（✅ 刀 29：IsBackEdge 判定统一 + 端头组缘外扩）；~~反向边标签碰撞~~（✅ 刀 31：BusLaneSpans 层间距 = max(1, 层内最大标签宽+1)，母线列/行按槽位累计偏移，相邻母线同位 ≥2 字符标签不重叠）；~~同母线多标签同位互撞~~（✅ 刀 32：同位标签按 E 序错行 TD/BT / 错列 LR/RL，标签第二遍头后统一画——共干线第二条重画母线线不覆盖同位标签）；~~自环 + subgraph 组合~~（✅ 刀 30：LExtra 写回节点 + GroupRect 组框让位 + 画布纵向扩，绕行区 ╰╯/╭╮ 不穿组框）；~~跨类别标签同位紧贴~~（✅ 刀 35：根因非跨类别——'in' 实为反向边母线标签，与 'back' 相邻母线同位碰撞，层间距改右邻层宽语义后 ≥1 列净空；门测 'in'/'back' 严格间隔断言 + x/longlabel 判别用例）；~~LR/RL 自环右侧/左侧化~~（✅ 刀 51：侧环分支 `├─╮`/`◀`·`╭─┤`/`╰▶` + RL 右移垫宽 + GroupRect 方向扩 + LSideLab 标签补行；mermaid JS 语义对齐，tmux E2E 双向实证）
3. ~~PNG 渲染~~（❌ B72 NO-GO 归档，见 §8.1——grok 全套 JS→SVG→PNG＋子进程隔离量级不符；盒绘 art 即终态呈现）
4. ~~affordance 行~~（✅ 刀 37：[Copy Source] 落地——art 末行 `◇ mermaid   [Copy Source]` + 单击复制 fence 源码，core TClipboard cmOSC52/cmExternal 通道；数据面 MermaidAffords + 纯函数 TuiMermaidAffordHit 显示列判定）；**~~render_mermaid auto/on/off 设置~~**（✅ 刀 38：config 键 `render_mermaid`（cli schema 枚举校验、坏值退出码 3）+ `/mermaid [auto|on|off]` 命令（无参 auto↔off 切换）+ `TTuiState.RenderMermaid` + `efMermaidSetting` → `SetRenderMermaid` 全块重投影（RawLines 投影源：首次投影保留原始行、off 清 MermaidAffords 防命中残留、AppendLines 同步追加）；off = 纯 art（锚 grok mermaid_display SourceOnly））；**~~`◇` 标签弱化样式~~**（✅ 刀 39：syntax `lgMermaidQuiet` 令牌（'◇ mermaid' → tkComment = 主题 Dim，gap+按钮 → tkText 块基础色）+ `TuiIsMermaidAffordRow` + render Lang 授予——锚 grok `mermaid_content.rs` 标签 gray_dim / `media.rs` paint_diagram_affordances，走 token 染色管线，无样式元数据耦合）；剩余：~~Open Image / Copy Image Path~~（❌ B72 NO-GO 归档，见 §8.1；affordance 永久 [Copy Source] 单按钮）
5. 图上 hover/点击交互；sequence 激活条（与 grok 一致仅 skip）

## 6. 刀 59 — 聚类重叠消解（2026-08-23 收口）

嵌套 subgraph 的聚类布局缺陷修复：外层直连节点不再几何落入内层组包围盒。

- **缺陷两形态**（探针实证）：① 不同组成员同 rank 交错——barycenter
  夹逼（A←L、D←{L,R}、C←R）使 outer 成员 D 排在 inner 成员 A、C 之间，
  D 盒画进 inner 框内；② 组因下游成员变宽——inner 双分支 B/C 在下一
  rank 右展列跨度，同 rank 紧邻的外组节点 E 被框吞。根因：全局 rank +
  收缩盒布局中，节点位置与组框形状解耦。
- **设计定案（锚 grok build_scope 整簇定位语义的保守后处理近似）**：
  `ResolveClusterOverlaps` 纯几何后处理——组子树视为刚体，外来障碍
  （非本子树节点盒 ∪ 互不隶属的异组框）与本组框矩形相交时整簇沿平移轴
  推离至脱离：TD/BT 纵轴下移、LR/RL 横轴右移；最深组优先（子组先脱离、
  父组携带子孙随动）、迭代至不动点（上限 4N+8 防 pathology）；不动列
  分配与 barycenter 序 → 既有几何零扰动。画布按平移后实际最大缘
  （含自环 LExtra/SelfLabExt 让位）+ 根框边距行列重算。调用点 =
  根组重定基线之后、AssignBackLanes 母线染色之前（染色读最终坐标）。
- **三家对照**：grok build_scope 设计期整簇定位规避（递归布局）；codex/
  opencode 无 mermaid 渲染（拒）。另证 Open Image / Copy Image Path
  挂账理由成立：grok 经 `third_party/mermaid-to-svg` 全套 JS→SVG→PNG
  栈 + 自 re-exec 子进程隔离渲染（mermaid_worker.rs），code888 不引入
  该引擎量级依赖。
- 测试：test_mermaid 27→**28**（TestClusterOverlap 两形态各一用例：
  字节位↔显示列换算助手 + 标题定位组框助手 + 外来节点不落框内断言）。
  辨别四轮红全恢复：① 调用点 if False 中和 → case1 红；② 平移量恒零
  → 红；③ NodeInSubtree 恒真（无外来障碍）→ 红；④ 画布重算中和
  （extent+根框并入双双禁用）→ 'inner frame found' 红（框底被裁）。
  首轮含一次中和写法自纠（`if False then Exit(True)` 死代码非中和，
  改 `if True then` 恒真）。pty E2E：mock 回复携带缺陷源码 fence →
  TUI 渲染 → 屏面 inner 框完整定位、D 位于框外。
## 7. 刀 60 — pie 饼图终端 art（2026-09-08 收口）

- **动机**：grok `third_party/mermaid-to-svg` 全图型引擎（pie/gantt/gitGraph/journey/…）量级过重（JS→SVG→PNG 栈 + 子进程隔离渲染），code888 不引入；pie 语义简单（标签:值列表），终端条形 art 可诚实表达，选为首个非盒绘图型扩展。
- **设计**：`TMermaidKind` 加 `mkPie` + `TMermaidPie{Title,ShowData,Slices,Total}`；`ParsePie` 复刻 grok `parse_pie_diagram`（`pie [showData]` 声明、`title`、`%%` 注释、`"Label" : value` 经 core `TryStrToFloat`、total<=0/零切片/非法行/负值/超解析上限→False；声明词大小写不敏感为超集，只把落框变 art）；`BuildPieRows`（标题行 + 切片行 `标签  bar  百分比 [值]`，源码序，bar 宽 24（`█/░`，>0 至少 1 格），百分比一位小数整数拼串；超 `kMermaidMaxWidth`→False 走 TooWide 落源）；分发 `mkPie` 分支（解析失败→源码框，超宽→TooWide）；NodeHits 空（聚合文本行无节点盒，序列图空 G 同例）。
- **三家对照**：grok 饼片按值降序、图例保序——终端取源码序保可预测（有意偏离，类型注释）；codex/opencode 无渲染（拒）。
- **测试**：test_mermaid 30→**31**（TestKindOf 加 3 判定；新 TestPie：1:1 双片 50.0% + bar、标题/showData 值、5 路非法落框；TestFallbackOther 夹具 pie→gantt——pie 不再落框）；辨别一轮红恢复（百分比除数变异→红）。
- **剩余**：gantt/journey/gitGraph/mindmap 等仍源码落框；PNG/Open Image 挂账不变（需引擎）。

## 8. B72 — PNG 导出 NO-GO 正式裁决 + 几何尾项归档（2026-09-09 收口）

### 8.1 PNG 导出 / Open Image / Copy Image Path：NO-GO（归档，不再占队列）

- **裁决**：mermaid 图转位图导出（PNG 渲染 + affordance 行 `[Open Image]` / `[Copy Image Path]` 两个按钮）**正式不做**，从挂账队列移除。affordance 行永久保持 `[Copy Source]` 单按钮（刀 37 现状即终态）。
- **三家对照实证（2026-09-09 复核）**：
  - grok：`third_party/mermaid-to-svg/`（Node mermaid-cli 栈）+ `crates/codegen/xai-grok-mermaid/src/{mmdc,pure,raster,engine,subprocess}.rs`（`subprocess.rs`：pager 自 re-exec 短命子进程隔离渲染单图）+ `mermaid_content.rs` 三按钮 `AFFORDANCE_OPEN/COPY_PATH/COPY_SOURCE`（注释：Open 系按钮为 PNG 锐度走 `Open`）。即 PNG = JS 向量引擎 + 光栅化 + 子进程隔离 + 磁盘缓存，全套缺一不可。
  - codex：tui 无 mermaid 渲染（拒）。
  - opencode：src 无 mermaid 面（拒）。
- **否决理由**：① 引入 Node 运行时 + mermaid-cli 等价物违背 Pascal 单底座（nextpas.core）与零重依赖纪律（对标刀 60 pie 决策：同一引擎因量级被拒）；② 终端图片已有两条诚实像素路径（kitty f=100 直传 + 半块 ▀ 降级，刀 23/54/55），mermaid 盒绘 art 本身即终端原生呈现，位图导出无独立用户价值支撑引擎代价；③ 区分：core `PngDecodeRgba`（刀 54）是既有 PNG 字节解码，不等于“mermaid 向量图 → PNG 光栅化”（需布局 + 字体 + 光栅，grok 用 resvg + 内嵌字体）。
- **后果**：affordance 数据面 `TMermaidAffordance` 不扩展按钮字段；`kAffordRow` 文案冻结；后续提 PNG/Open 系需求直接引用本节关闭，不再立项。

### 8.2 几何尾项归档 DONE（零产品代码改动，探针 + 锁定回归）

- **反向边标签碰撞（评估 #5a）**：刀 31/32/35 已修，回归网 `TestBackEdgeLabelSpacing`（四向两环/三环列区间互斥）+ `TestSharedLaneLabels`（同母线同位错行/错列）+ `TestAdjacentLaneWidths`（x/longlabel 严格间隔）+ `TestMixedComposition` 全绿。B72 探针：TD 三环长标签（alpha/beta/gamma）各自母线 disjoint、RL 双环长标签分行——无碰撞。
- **自环 + subgraph 组合（评估 #5b）**：刀 30/51/52 已修，回归网 `TestSelfLoopInGroup`（TD/LR/BT）+ `TestSelfLoopLabelGroup`（四向带标签）+ `TestMixedComposition` 全绿。B72 探针：嵌套组内自环框线完整、组内反向边标签 disjoint。
- **同组双环端头叠合（探针新发现，接受不修）**：TD 同组双环两反向边端头按 K29 故意设计同落组缘同格（`BackAnchorGroup` 同组回退 `GroupOf`，对照基线无组版 4 端头 → 组版叠合为 2），视觉无碰撞；边身份由各自母线标签承载（disjoint 已断言），无信息丢失。改盒缘锚定会 regress K29 `││◀` 断言，故归档为已知接受行为，`TestSameGroupTwoCycle` 锁定（标签可见 + 互斥 + 组框首尾完整 + 母线头存在）。
- **RL 组内自环（真方向空白）**：`TestSelfLoopInGroup` 仅 TD/LR/BT，B72 补 `TestSelfLoopInGroupRL`（╭─┤/╰▶ + 组框左线完整 + 环行严格框内）；辨别：`GroupRect` mdRL 让位臂中和 → 仅本用例红（出口字形被框覆盖消失）→ 恢复绿。
- 门测 test_mermaid 31→**33**；探针程序与输出存实现草稿（throwaway，不入库）。
