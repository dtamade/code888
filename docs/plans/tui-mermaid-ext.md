# mermaid 渲染横向扩展（刀 25）— 设计定案

> 状态：**已实现（2026-08-18 刀 25 + 刀 26 + 刀 27 收口，commit 见 ROADMAP §8）**；登记：next-plans 刀 6/7（挂账清项）。
> 背景：刀 24 收口挂账多项全部兑现：classDiagram / erDiagram / subgraph 分组 / direction 四轨 / **自环边**。另核验：sequence 激活条 **grok 亦无**（`"activate" | "deactivate"` 与 create/destroy/title 同列整行跳过）→ 双向挂账平账。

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

- **D1 范围**：classDiagram + erDiagram + direction（TD/LR，BT/RL 翻面）+ subgraph（**单层**分组盒）。嵌套 subgraph（组中组）不进布局（顶层组盒包围即可，内层成员自然落入外层盒内，不单独画框 —— 裁剪 grok 递归 scope；理由：可读优先、跨组边直切可接受）。
- **D2 结构扩展**（`code888.tui.mermaid` 单文件，其余文件零改动——blockrender/scrollback 不感知图型）：
  - `TMermaidShape` 加 `msCompartment`（多区格盒）；`TMermaidNode` 加 `Chambers: array of TMermaidRows`（区格：class = 标题/attrs/methods 三区，er = 标题/attrs 两区；每区格为行数组）
  - `TMermaidHead` 加 `mhTriangle`/`mhDiamondFill`/`mhDiamondOpen`；`TMermaidLineKind` 加 `mlDotted`
  - `TMermaidGraph` 加 `Dir: TMermaidDir`（td/lr；bt/rl 由 td/lr + 翻面表达）+ `Groups: array of TMermaidGroup{Id, Caption}` + `GroupOf: array of Integer`（节点 → 组下标，-1 无）
  - `TMermaidKind` 加 `mkClass`/`mkEr`（kind 判定：classDiagram/erDiagram 首行）
- **D3 布局**：`LayoutFlowchart` 方向参数化 —— TD：rank 行横排；LR：rank 列纵排。**刀 26 收口**：`TMermaidDir` 四值 (mdTD/mdBT/mdLR/mdRL)——**BT/RL 语义用 rank 处理序反转实现**（BT：rank0 最底；RL：rank0 最右；等效 grok 整画布翻面但规避字符镜像/中文正读问题），锚点镜像（BT 源顶出/目标底入、RL 源左出/目标右入）+ head glyph 端序对调；**LR 列间隙按最大边标签显示宽自适应**（锚 grok `place_lr` `base_gap = max(GAP_X+1, max_label+3)`）；**环反向边绕行母线**（锚 grok route_back/route_back_lr：TD/BT 右缘→右侧母线列、LR/RL 底缘→底部母线行，画布按需扩边 1，头 TD 反向 ◀ / LR 反向 ▲ 水平/垂直进入目标——修复环图 `A→B→A` 收尾边静默丢边）。class/er 复用同一布局。subgraph 组盒 = 组内节点包围盒扩 1 格 + 顶部标题行；**边布线不感知组**（跨组边锚点从组边缘外引——TD From 组底行/Dest 组顶行；LR From 组右缘/Dest 组左缘；BT/RL 镜像）。**刀 27 收口——自环边**（`A --> A`，锚 grok `route_self` + `extra_h`/`box_w.max(7)`/`self_label_w`）：自环节点盒下预留 2 行绕行区（LExtra，行高/列高含扩）+ 盒最窄 7（route_self 需 ret_x > exit_x）+ 标签右扩 2+标签宽；绘制 `DrawSelfLoop`——**TD/LR/RL 盒下环**（底框 `┬` 接出 → `│` → `╰` → `─` → `╯` → `▲` 头指回盒底）、**BT 盒上环**（顶框 `┴` 接出 → `╭` → `╮` → `▼` 头指回盒顶 = grok 整画布翻面后的等效形态），dotted 用 `╎/╌`；自环在 DrawEdgesTd/Lr 两遍循环前拦截（防画穿盒/丢边）；**顺带修复两处既有潜伏 bug**：FindEdgeOp `-.->` 字符序错误（查 `--.>` 致点线箭头永不匹配、`-> Y` 沦为节点）与 `mlDashed` 不渲染点线（渲染判定仅认 mlDotted）——`IsDotted` 统一两值。
- **D4 盒绘**：区格盒 = 标题行 + 侧边框 + `├─┤` 分隔行 + 各区行（Chambers 驱动，标题 wrap ≤2 行、区行截断 kMermaidLabelWidth）；dotted 线 = 文本覆盖 `┄`（横）/`┆`（纵）（非掩码合成；拐角无合成字形，接受）；head glyph 表：Triangle `△▽◁▷`（按方向）、DiamondFill `◆`、DiamondOpen `◇`、Arrow `▶◀▲▼`；**卡度并入边标签**（锚 grok `[card_from, rel_label, card_to].join(" ")`——er 卡度与 class 基数不单独画文本，合成边标签居中显示）。
- **D5 限制（挂账）**：嵌套 subgraph 布局、er 复合键 PK/FK 结构化展示（属性文本原样展示）、class namespace/click/callback/style（整行语法跳过）、er/class 与 sequence 混排（mermaid 不支持）、图上交互。sequence 激活条挂账**平账**（grok 亦仅 skip）。

## 3. 模块改动

- `code888.tui.mermaid`：解析（ParseGraph 加 subgraph/direction 栈与语句；新 ParseClass（锚 grok parse_class 子集：类块/«ann»/`A : member`/CLASS_OPS 14 关系/泛型~T~/基数/direction）；新 ParseEr（实体块/裸实体/别名 `[ ]`/6 字符关系 op 卡度映射/方向））+ 布局（LayoutFlowchart 方向参数化 + 翻面 + 组盒绘制）+ 盒绘（msCompartment 区格盒/Dotted 线/head glyph 表）。

## 4. 测试

- `tests/tui/test_mermaid` 扩（**16 门测全绿**）：class（三区盒断言 «ann»/成员/方法、`<|--` 继承三角、`*--/o--` 组合聚合、泛型、基数并入标签）+ er（内联别名、`||--o{` 卡度并入标签、`..` dotted 横/纵、裸实体块式 `CUSTOMER { 属性 }`）+ subgraph（组标题行、组盒边框、跨组边仍连）+ direction（graph LR 两盒同行 ≥13 列、**RL X 在右 rank0 最右、BT B 顶 A 底 + ▲ 向上**）+ back edge（TD/LR 环 `A→B→A` 反向边 ◀/▲ 母线可见）+ **self loop**（TD `A-->A` ╰╯▲┬、标签 `-->|again|` 盒右侧头行、共存正向边不覆盖环角标、LR 盒下环 ▲ + 正向 ▶、BT 盒上环 ▼ + ╭/╮、dotted `A -.-> A` ╎）+ **dotted 顺带**（`X -.-> Y` ┆ 点线）+ 回归（现有 9 例不动）。
- 全量：make test + check-modules + docs-check + smoke-tui 全绿（test-tui 全套件 0 failed）。

## 5. 挂账（本轮后剩余）

1. 嵌套 subgraph 布局 / er PK-FK 结构化 / class 交互语法
2. ~~自环边~~（✅ 刀 27）；**反向边多母线分层**（现单母线，多环边共用重叠，grok assign_tracks 完整通道分配后置）；**跨组 + 反向组合**（锚点未外扩到组缘）；**自环 + subgraph 组合**（环绕行区可能与组框底缘撞线，未验证）；LR/RL 自环右侧/左侧化（现统一盒下环，grok 同款；mermaid JS 语义在侧——低优先）
3. PNG 渲染（需外部引擎/解码器能力）
4. affordance 行（Open/Copy——link_opener 机制落地后）
5. 图上 hover/点击交互；sequence 激活条（与 grok 一致仅 skip）