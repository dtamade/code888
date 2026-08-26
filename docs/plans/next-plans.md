# 三轴推进计划（草稿 · 待确认）

> **硬标准**：模块化 · 非常灵活 · 性能非常高（design-conventions §0.1）。
> **当前站位**：M1–M13 主链完成（全量 739 绿 / 13 目标 / 33 套件）；无 NEXT 模块；
> 已有模块化守护 `make check-modules`；剩余增量队列见 [ROADMAP §4](./ROADMAP.md#4-推荐下一刀现在)。
> 本文件是推进路线草稿，确认后以 ROADMAP §4 为权威开工。

## 0. 三轴守护补完（先让三条标准可机器守护）

| 刀 | 内容 | 服务 | 验收 |
|----|------|------|------|
| 0.1 | **`make bench-check` 性能回归门**：解析 bench 输出 + 阈值断言（打字帧 <5µs、10 万行视口 <500µs、ANSI 解析 ≥12MB/s 等，阈值取 PERFORMANCE.md 验收线余量），超线 fail | 性能 | ✅ DONE（2026-08-15：scripts/bench-check.sh + Makefile 目标；首跑 tui 9 项/phase1 3 项全 PASS——打字帧 2.0µs、视口 150µs、追加吞吐 40K ops/s） |
| 0.2 | **bench 场景扩面**：补 session compact/恢复、permission 裁决、config 热重载、server 并发基准 | 性能 | ✅ **DONE（2026-08-15）**：phase1 bench 3→9 项——`session.Compact.1000-msgs` 3.8ms/op、`permission.Decide.exec-hot` 0.5ms/op、`config.Reload.3layer` 1.3ms/op、`server.JsonRpc.roundtrip` 1.7ms/op；bench-check THR +4 阈值（30/5/15/15ms），首跑 9 项全 PASS；数字登记 ROADMAP §8 |

## 1. M13 tui 收口（Phase 6 → DONE）——性能验收打包

- ✅ **DONE（2026-08-15）**：DoD 逐条核对过（三区+slash+picker+子树搜索+对话对比）、tui 升 `DONE`（五词规范）
- 验收达成：test-tui 19 套件 187 绿 + 真 TTY 冒烟 smoke_tui.py 28 轮 + bench-check 关闸 + §8 登记
- ✅ **挂账闭环**：空闲 CPU 事件驱动补测 —— S45 空闲帧重放（2026-08-15：5.5%→0.07%，PERFORMANCE.md §4.2）；刀 11 复核 **0.000%** + `make check-idle-cpu` 可重复脚本（2026-08-17）

## 2. M10 外部执行器实现落地——灵活旗舰

- ✅ **DONE（2026-08-15）**：module-registry 审查过（调度单元=core.thread 同步原语，拒 core.async/core.event）→ `code888.hooks.executor.THookExecutorImpl`（专用消费者线程 FIFO + gate 有界等待 fail-closed + Shutdown 排空）→ `SetExternalExecutor` 接线进 `Fire`（同步核冻结）→ 门测 6 项 EXEC-*（test_hooks 24→30，全量 739 绿）
- 验收：全量绿 + 异步化不破坏现有同步语义（未设置时行为与现状完全一致）

## 3. M5 git 更深语义——能力 + 性能

- ✅ **DONE（2026-08-15，刀 3）**：core 反哺 `DiffEx/DiffWorkingTreeEx`（unified 行数 / pathspec 过滤）+ `Blame`（worktree `feat/git-diff-blame` 49c82282b → main；ffi 按 libgit2 1.9 修 ABI：`git_diff_options` 补回调字段与 uint32、`git_blame_hunk` 补 committer/summary；core test_git 18 绿；facade re-export 51b489a72）→ code888 `IGitRepository.DiffEx`（open array 过滤 + unified 参数）/ `Blame`（透传 core TGitBlame）+ `FlattenDiff` 复用 → test-git 23 绿（TC-FUNC-009/010）
- 性能：bench `git.DiffEx.two-file` 3.5ms/op、`git.Blame.small` 2.7ms/op + bench-check 阈值（20ms/15ms 上限）
- 验收：test-git 扩绿 ✅ + bench 登记 ✅

## 贯穿纪律

每刀：`make check-modules` + 门测 + `make docs-check` + ROADMAP §8 登记 + 小步 commit。

## 4. grok-build 借鉴刀序（2026-08-17 用户裁决：性能/UI 锚 grok-build）

差距面摸底见 reference-codebases §3.2 附表 + PERFORMANCE §3.1；候选刀序（按价值/工程比）：

1. **滚动输入流分帧**（感知性能·高）：连续滚动事件合流 + 16ms 分帧推进，单事件保跟手；门测语义同步（推进帧钩子）。✅ **DONE（2026-08-17 刀 20）**——`TTuiScrollStream` 状态机 + `TuiAdvanceScroll` 时间驱动；PERFORMANCE §3.1 已登记
2. **OSC8 超链接**（UI 细节·中）：工具输出/路径可点击；需 core 反哺（cell link 模型 + OSC8 编码 + 点击路由），worktree 流程。✅ **DONE（2026-08-17 刀 21）**——样式画进 cell 驱动 diff + 输出层 OSC8 包裹（core diff 零改动）；app 级 link_opener / 媒体路径匹配待需求驱动（挂账）
3. **plan / todo 独立视图**（信息架构·大）：runtime plan 事件 + 视图设计。✅ **DONE（2026-08-17 刀 22）**——`todo`/`plan` 工具（会话内声明式）+ snapshot 派生（显式四态优先/未配对回退）+ `svPlan`/`svTodo` 子视图（Tab + `/todo` `/plan` 直达）；plan 批准循环（approve/revise）与 todo 状态交互挂账（行为层）
4. **image / video overlay**（渲染面·大）：core 图形渲染反哺 ✅ **DONE（2026-08-18 刀 23）**——消息流 `pkImage.ImageRef`（data URI）→ `sbImage` 占位块（fit 锚 grok：cell 宽高比 0.5、宽 ≤ 40 列、高 ≤ 24 行）→ core 反哺 `PlaceImageEncoded`（kitty f=100 PNG 原始字节直传、终端自解码、s/v=像素尺寸、non-kitty 跳过由调用方降级）→ 完全可见块才放置（滚动稳定整块重放）；非 PNG/非 kitty 降级元数据行 `🖼 PNG WxH (size)`；门测 core 17 绿 + code888 12 绿；video（无媒体源）/ source-crop / 附件入口 / JPEG 转换挂账
5. **mermaid 渲染**（渲染面·大）：core 图渲染反哺 ✅ **DONE（2026-08-18 刀 24）**——`code888.tui.mermaid`（纯函数，禁 RTL，无需 core 反哺）三图型（graph/flowchart + sequenceDiagram + stateDiagram）Unicode 盒绘 art（rank/barycenter 布局 + 掩码盒绘字型表 + 边标签 + note 框 + 菱形/圆角/方块，锚 grok `mermaid.rs` 首版）；宽度模型按显示列（中文双宽对齐）、标签 24 列截断（锚 grok fit_label）、整图超 100 列 → 源码落框 fallback；消息投影层 `ApplyMermaidFences`（```mermaid 闭合围栏 → art 行替换 + `blhNoWrap` 行 hint：wrap 恒 1 段宁截断不碎裂；未闭合/失败 → 原文），blockrender `SubKindOf → 'mermaid'` + `RenderMermaidBlock` 透传；门测 4 组 39 绿（mermaid 9 / scrollback 13 / blockrender 6 / render 11）；design 见 docs/plans/tui-mermaid.md；class/er/subgraph/LR、PNG 渲染、affordance 行（Open/Copy）、图上交互挂账

6. **mermaid 横向扩展**（渲染面·大）：classDiagram / erDiagram / subgraph / direction ✅ **DONE（2026-08-18 刀 25）**——`code888.tui.mermaid` 四图型：classDiagram（类块/«ann» 注解/属性·方法三区格/CLASS_OPS 14 关系：继承 `<|--`、实现 `<|..`、组合 `*--`、聚合 `o--`、依赖 `..>`、泛型 `~T~→<T>`/基数引号，锚 grok `parse_class`）+ erDiagram（实体块 `entity X { }` 与裸块式 `X { 属性 }`、别名 `id["名"]`、6 字符关系 op 卡度映射 `||→1 o|→0..1 }|→1..* o{→0..*`，锚 grok `parse_er`/`er_card`）+ subgraph 单层组盒（组标题行 + 框 + 跨组边锚点外扩组缘）+ direction 双轨（TD/LR，首行 token 与 `direction` 语句；**BT/RL 翻面挂账**）；**关键实现修正**：卡度并入边标签（`[card_from, rel, card_to]` join，锚 grok）、LR 列间隙按最大标签宽自适应（锚 grok `place_lr` base_gap）、区格盒侧边框、dotted 垂直段双向扫描；门测 14 绿（mermaid）+ 全套件 0 failed；design 见 docs/plans/tui-mermaid-ext.md；嵌套 subgraph 布局、BT/RL 翻面、er PK-FK 结构化、PNG 渲染、图上交互挂账

7. **mermaid 布线完整化**（渲染面·中）：direction 四轨 + 环反向边 ✅ **DONE（2026-08-18 刀 26）**——`TMermaidDir` 扩四值（mdTD/mdBT/mdLR/mdRL）：**BT/RL 语义 = rank 处理序反转**（BT rank0 最底、RL rank0 最右；等效 grok 整画布翻面但规避字符镜像/中文正读）+ 锚点镜像（BT 源顶出目标底入 / RL 源左出目标右入）+ head glyph 端序对调（▲/▼、◀/▶、△/▽、◁/▷ 按四轨）+ BT 头位置盒外（LCyD+1）与 Z 形水平段让位；**环反向边绕行母线**（锚 grok route_back/route_back_lr：TD/BT 右侧母线列、LR/RL 底部母线行，画布扩边 1，头 ◀/▲ 进入目标）——修复环图（`A→B→A` 等）收尾边静默丢边；布局反向判定与 Anchors OK 公式逐方向精确一致（防正常边误扩边）；门测 14→**15**（direction 加 BT B 顶 A 底 + ▲、RL X 右；back edge TD ◀ / LR ▲）；全量 test-tui 21 套件 + make test 36 套件全绿；**自环边**（需 extra_h 盒下预留 + route_self）、反向边多母线分层、跨组+反向组合挂账

8. **mermaid 自环边**（渲染面·中）：`A --> A` 盒外绕行 ✅ **DONE（2026-08-18 刀 27）**——布局预留（锚 grok `extra_h`/`box_w.max(7)`/`self_label_w`）：自环节点盒下 2 行绕行区（行高/列高含扩，四方向）+ 盒最窄 7 + 标签右扩 2+标签宽；绘制 `DrawSelfLoop`：**TD/LR/RL 盒下环**（底框 `┬` 接出 → `│` → `╰` → `─` → `╯` → `▲` 指回盒底，锚 grok route_self 原样）、**BT 盒上环**（顶框 `┴` → `╭` → `╮` → `▼` 指回盒顶 = grok 翻面后等效形态）；dotted 环 `╎/╌`；两遍布线循环前拦截（修复既有「画穿盒竖线/静默丢」）；**顺带修复两处既有潜伏 bug**：FindEdgeOp `-.->` 字符序错误（查 `--.>` → 点线箭头永不匹配、`-> Y` 沦为节点）改查 `.- >`；`mlDashed` 不渲染点线（渲染判定仅认 mlDotted）→ `IsDotted` 统一两值——`X -.-> Y` 现在真正渲染 `┆` 点线；门测 15→**16**（self loop 六断言组：TD ╰╯▲┬/标签/共存/ LR ▲+▶ / BT ▼+╭╮ / dotted ╎ + flowchart shapes 加 `X -.-> Y` ┆）；全量 test-tui 21 套件 + make test 36 套件全绿；LR/RL 自环右侧/左侧化（mermaid JS 语义）、自环+subgraph 组合、反向边多母线分层挂账

9. **mermaid 反向边多母线分层**（渲染面·中）：多环反向边分列不重叠 ✅ **DONE（2026-08-18 刀 28）**——`AssignBackLanes`（锚 grok `lane_spans` + `assign_tracks`）：每反向边 span（TD/BT 垂直段行区间、LR/RL 水平段列区间，判定公式与 Anchors OK 逐方向精确一致）按起点升序排序 → 贪心区间染色（兼容 = 区间不相交留 2 格间隙 `/` 同源/同目标共母线 `e2+2<=s || e+2<=s2 || f2==f || t2==t`）→ `BusSlot` 槽位；母线列/行 = lane_base + slot（slot 0 贴内容侧 = 旧单母线坐标零回归）；画布按层数扩边（TD/BT 加宽、LR/RL 加高）；每边按自身槽位布线——**两环 2 母线、三环 3 母线并存**（TD `┘│││`、LR 异行）、**同源/同目标环共干线**（标签同位互撞属刀 26 既有语义）；**顺带修复反向边画穿兄弟盒**（`│─D─│`）：`InNodeBox` + `CvLineHSkipBoxes`/`CvLineVSkipBoxes` 盒内格跳过；门测 16→**17**（multi back edge：TD 两环标签异列 / LR 两环异行 / 同源共线 / 三环 `┘│││`）；全量 test-tui 22 套件 + make test 36 套件全绿；跨组+反向组合（bus 退化）、≥2 字符反向标签相邻母线碰撞、自环+subgraph 组合挂账

10. **mermaid 跨组·同组反向组合**（渲染面·中）：反向边端头组缘外扩 + 判定统一 ✅ **DONE（2026-08-18 刀 29）**——**判定统一**：新模块级 `IsBackEdge`（复刻 Anchors OK 含跨组组缘外扩：TD/BT 比组缘行、LR/RL 比组缘列，仅 LFG<>LDG 外扩）→ `DrawEdgesTd/Lr` Anchors 与 `AssignBackLanes` 染色共用单一判定源（跨组反向边真实染色 + 画布按层扩边，杜绝「布局未染色退化 lane 0」分叉）；**端头外扩**：反向边源/目标端头 ◀/▲ 在端点属组时外扩到组缘外 1 列（原头骑组框右/底线致组框断格；不要求跨组——同组环同修），目标汇入水平/垂直段终点同步外扩；头与母线列同位时头覆盖母线终点 = 箭头即线段终点语义；门测 17→**18**（cross-group back edge：TD 跨组单环 `││◀` 组右线完整 / TD 跨组双环标签异列 / TD 同组环 `││◀` / LR 跨组双环 ▲+异列）；全量 make test 36 套件 + check-modules 58 单元 + docs-check + smoke-tui 28 轮全绿；反向边标签碰撞、自环+subgraph 组合挂账

> 每刀仍走「摸底 → 对照（grok-build 优先）→ 实现 → 门测 → 全量 → ROADMAP §8 登记 → 提交」。

## 推荐开工序

1. **0.1 性能回归门**（✅ DONE 2026-08-15：scripts/bench-check.sh + 阈值——「性能非常高」可守护）
2. **1 tui 收口**（✅ DONE 2026-08-15）
3. **2 外部执行器**（✅ DONE 2026-08-15）
4. **3 git 深化**（✅ DONE 2026-08-15：DiffEx/Blame 全链路 + bench 阈值）——队列无剩余项，下一步可走 0.2 bench 扩面（session compact / permission / config 热重载 / server 并发）

5. **真流式接线**（✅ **DONE 2026-08-23 刀 63+64+65+66+67 全链闭环**：openai 竖切含扣帧规则 + anthropic 同构（usage 右偏合并无扣帧/message_stop 尾）+ **runtime 渐进渲染**——桥流式通道 + session 尾块 '▌' 逐字上屏（loop tick 合流注入）+ OpenSSE v2 真 H1 活流出站（sink→有界管道+分离线程，响应头即返回；修复刀 63 整包缓冲伪活流）+ thinking_delta 补完（刀 66 桥双通道分流，尾块 think 行前置 Title='thinking'）+ 思考 UX 深化（刀 67：状态行 '[Thinking]' 相位覆盖——尾块注入须先于快照分支同拍生效 + `TuiTurnActive` 活性词表统一修五处 `='running'` 死分支 + StreamThinkHeader 粗体头提取流式/定稿同规则）+ 定稿思考折叠（刀 68：TPart.DurationMs 协议字段 + runtime 实时测量首段思考窗口墙钟 + 纯思考块折叠 'Thought for X.Xs' 实测时长——混文本块恒展开不吞正文、流式尾直播区豁免）+ 头后中断错误通道（刀 69：ISSEErrorAware 能力探测面 + 双泵 EOF 分支 sdkError('transport_error') 收束——断连绝不静默定稿，K65 已知缺口清偿）+ 活流头前自动重试（刀 70：provider 层有界重试——零字节交付铁律（发起失败/429·5xx 重开全新管道），头后中断绝不重试，LLMStatusIsRetryable/LLMRetryBackoffMs 纯函数 + SetStreamRetryPolicy 注入点）+ 头后流中断整轮重启（刀 71：runtime RequestAndFoldResilient——StreamDeltasTransportBroken 指纹判定 + 桥挂起换装观感连续 + 取消感知退避；三层递进静默优先超越三家：L1 provider 零感知恢复→L2 runtime 事件级重启不上屏→L3 预算尽才 Failed）+ 子代理流中断弹性（刀 72：SubagentResilient 三态出口——soOk/soAbort/soFoldError，S32 语义保持，与主路径同源同判）+ 多段思考窗口逐段计时（刀 73：协议 kind 切换即冲刷 + TInt64Array 逐窗墙钟全链穿透 + scrollback 投影 think↔text 切换分块——E2E 揪出投影层二次压扁同刀收口，K68「只测首段」清偿）+ 头前 Retry-After 尊重（刀 74：零接口扩展——OpenSSE 非 200 确定性收敛 + 读侧 ISSERetryHint 能力探测 + LLMStreamRetryDelayMs 提示优先同帽收敛，终败上送对齐非流式语义）+ 异常路径提示同帽收敛（刀 75：LLMClampRetryHintMs 帽策略单一源——runtime 提示分支 >10s 钳到共享帽、无提示回退 M8 配置退避保持；方法提升 public 直测）+ 状态写侧单源化（刀 76：UI 初始化词并入 runtime 词表 'Idle'，TuiTurnActive 归一保留为永久读侧容忍）；`CODE888_OPENAI_STREAM` / `CODE888_CLAUDE_STREAM` 开关；pty E2E 渐进上屏实证）；挂账：重试会话事件 UI 可视化（v1 有意静默=舒适优先）；同族债：god-object runtime 拆分（**第一片 ✅ 刀 77** 子代理登记簿抽出 code888.runtime.subagent 注入式簿记类；**第二片 ✅ 刀 78** 编排簇三方法迁出——ISubagentHost 消费方定义宿主端口七分组 + runtime 适配器纯转发注入，per-turn 成员调用期解引；**第三片 ✅ 刀 79** hook payload builders 四纯函数迁入 code888.hooks 单源——wire 契约字段名防漂移；**收官片 ✅ 刀 80** 输入队列簇迁出 code888.runtime.queue——TInputQueue 纯簿记容器 + RebuildQueuedInputs 事件轨重建纯函数，零注入全确定性门测。**四片闭环，runtime.pas 2566→2272 行**）、全局可变注册表收敛（**✅ 刀 81** tools 裸数组 GRegistry 收敛为 TToolRegistry 所有者单例+自由函数薄委托——公开 API 零变化；hooks 外部执行器单例已有「静态写入运行期只读」纪律豁免。此前状态词双词表已清偿——刀 76 写侧单源化）、**core 反哺 ✅ 刀 82** 韧性原语三纯函数下沉 `nextpas.core.agent.resilience`（WaitCancelMs 取消感知等待含溢出守卫与 nil 吸收 / StreamHasError 枚举码指纹 / ClampHintMs 钳帽）——K69-K75 四处样板收敛单点，worktree 合规流程+辨别两轮全过；protocol 字符串指纹域保持本地（存档兼容不同构）；下沉判据=双消费者或跨域复现才下沉，单消费者不预沉。**余池：空（重试会话事件 UI 可视化 ✅ 刀 83——runtime FRetryNote 真源 + 快照 RetryNote 投影 + 推送回调驱动镜像刷新，状态行前插呈现、快照派生零新增时钟；倒计时 tick ✅ 刀 88 解冻——结构化 remain+有界窗口 250ms cadence+秒翻转沿重渲，空闲零打扰）**；**core 反哺 ✅ 刀 86** HTTP 重试语义单源化——core decorator HttpStatusIsRetryable/TryParseHttpDateUnix 提升导出（K82 双消费者判据命中），code888 LLMStatusIsRetryable 委托 core 消双实现漂移 + ParseRetryAfterValueMs 补 IMF-fix date 分支清偿 K74「date 形式 v1 不解析」缺口（过期归 0 立即重试）；两域解析分歧有意保持——core 60s 传输帽无 ms 头 / code888 ms 头+K75 层 10s 语义帽，不同构不合并；**busy 中 rename ✅ 刀 87** TSession 内 RecursiveMutex 串行化 meta 变更面七入口（末写者全量快照语义）——桥 busy 拒绝移除，rename 语义真闭环；余：move 跨根迁移（依赖多根模型立项）；**K88 ✅** 重试倒计时实时 tick——结构化 RetryRemainMs wire（RetryNoteText 去内嵌秒尾）+UI 单调钟自持衰减+有界窗口 250ms cadence 秒翻转沿重渲，三家静态呈现中首开活倒数先例；**多根立项 ✅ 刀 89**——opencode 同项目跨目录模型深读（项目=git 仓/Directories 登记表/capture-apply-discard 变更随迁）+code888 触点面自查+分刀序 K90-K93，详文 docs/plans/multi-root-migration.md；move 实现刀待 K90 起；**K90 ✅** 项目身份解析 `ResolveProjectKeys`/`TProjectResolution` 落 code888.session（注入式+真实仓直测，两层键存在证明，非 git 全局桶兼容）；下一片 K91 目录登记表；**K91 ✅** TProjectRegistry（构建后只读线程安全+跨仓隔离守卫面）+ meta.ProjectId 懒回填（写侧恒带读侧宽容，SetProjectId 幂等零扰动）；下一片 K92 move 域操作；**K92 ✅** MoveSession 四件套（五重守卫链+目录原子重键+meta 单咽喉换新+session_moved 稳定审计事件）；绑定中拒绝归 K93 桥层接线；**K93 ✅ 多根弧线 v1 收官**——桥 SetProjectRoots 装配（cwd+仓根上浮+config `session.project_roots`）+ MoveSessionById 守卫链（绑定中 v1 拒/未装配 fail-closed/busy 纵深防御）+ NormalizeMoveDstRoot 规整单点 + picker Ctrl+O 迁移子模态（预填物理根/同根幂等零回调/成功行移出本桶/失败瞬态保持；Ctrl+M 字节 13 与 Enter 同源物理不可达故取 O）——pty E2E 跨根迁移端到端实证（桶迁移+session_moved 审计+目标根重启可见）；跨根聚合列表 v2 与发现式登记同批评估；**K94 ✅ 多根 v2 第一片**——桥 ListRecent 跨项目目录聚合投影（单源排序+同 id 去重+剔空+帽 32，无注册表零回归）+ NewBound 外桶恢复回退（修复 OpenOrCreate 只查本桶的同 id 分叉复制缺陷；LoadSessionById 全域扫描，事件续写落回源桶不惊移）——pty E2E 聚合可见+外桶恢复续写实证；**K95 ✅ 多根 v2 第二片（R3 清偿 2026-08-26）**——linked worktree common-dir 身份归属：`TProjectResolution` 增 IdentityRoot + `WorktreeIdentityRoot` gitfile 解析（剥 `/worktrees/<name>`=common dir，`.git` 结尾取父/否则 bare 自身；submodule 布局不归一）+ launch 装配消费身份根（worktree 启动自动并入主仓根双向互见）；零 core 反哺（单消费者不预沉，K82 判据）；test-session 48→49；多根 v2 仅余 git 变更随迁三段式（另立项待 capability 侦察）；**K96 ✅ 变更随迁立项（2026-08-26）**——三家对照深读（opencode 三段式编排+CLI patch 管道全链/codex·grok-build 无证据拒）+ core 能力盘点七项（DiffWorkingTreeEx/StatusEntries 零反哺已有；ApplyPatch/CheckoutPaths 两薄方法反哺；快照式否决）+ 关键裁决：语义采 opencode 全套、载体拒 CLI→libgit2 apply 无原子性→自建 clean 守卫+补偿回滚双层安全网；详文 docs/plans/git-change-migration.md，刀序 K97 core 反哺①→K98 域函数→K99 编排接线；**K97 ✅ 2026-08-26** worktree feat/git-apply-checkout-k97 合规合入 core main（39f46491a，git_apply/git_diff_from_buffer 双分支装订 + ApplyPatch/CheckoutPaths；门测 20→24 含 R1 原子性探针实证整包校验语义）；**K98 ✅ 2026-08-26** code888 三段式域函数（CaptureChangeSnapshot/ApplyChangeSnapshot/DiscardChangeSnapshot + d 守卫 + capture-binary/capture/apply-dirty 分型；test-session 49→51）；**K99 ✅ 2026-08-26 多根弧线收官**——编排 `MoveSessionWithChanges`（capture→apply→move→discard 四段，守卫拒回滚目标侧、源 discard 破坏性最后）+ 桥四参随迁分支 + picker Ctrl+T 开关（`[x]changes(ctrl+t)` 标记）；pty E2E 揪出脚本 `\x14` 重复注入假象（产品输入层无罪）；test-session 52 / test-tui 120 / pty E2E 三轮全绿；挂账 v2：binary patch、session_moved changes 标志位、discard 失败可见性投影
6. **会话列表层次·可操作性·可交互性深化**（✅ **DONE 2026-08-25 刀 62+84+85+87+92+93+94 全链闭环**：时间分组+滚动视口+两段式删除（刀 62）→ 行内 rename 子模态（刀 84）→ 绑定中经 runtime 出口（刀 85）→ busy 中放行（刀 87 内锁串行化）→ move 域操作四件套（刀 92）→ picker Ctrl+O 迁移子模态+桥多根装配（刀 93）→ 跨桶聚合列表+外桶恢复回退（刀 94）；rename/move 动作挂账全部清偿）

> 队列以 ROADMAP §4 为权威；5/6 为 2026-08-23 新增候选。
