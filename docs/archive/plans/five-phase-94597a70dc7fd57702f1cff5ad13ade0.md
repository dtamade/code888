> 对标对象：自动选定grok-build xai-grok-pager为主对标对象，理由是其为本仓指定的TUI性能与体验锚且同为三区+Action/Effect dispatch结构可直接对标会话/渲染/回滚全链，辅以opencode与codex作组件拆分与类型化专项对照。
> 档案声明：本文件为历史计划档案（只读备查，不是指执行依据）。现行执行单源为 `docs/remediation.md`，进度权威为 `docs/plans/ROADMAP.md`。
>

# 完善前端TUI框架体系整改计划（修订版R2：会话/渲染/回滚/输入/事件泵/运行边界全链）

## 1 问题

对标 grok-build xai-grok-pager（主锚，三区+Action/Effect dispatch）+ opencode（dialog/session/picker与端口隔离专项）+ codex（强类型Action载荷与stable-prefix增量渲染专项），本仓22条已验证差距原文保留：
- 架构7×high：G1 TuiSession上帝对象（src/code888.tui.session.pas:155-230全量Facet字段，:313-655约100+方法，:753后延至约3300行级）；G2 hub-and-spoke全耦合（interface约13个code888.tui.* uses，implementation约8个code888.tui.* uses，共约20个叶单元经session互调）；G3响应树层倒置（tree uses scrollback具体实现，tree.pas:23）；G4 scrollback一模六单元+双入口+4个deprecated垫片（scrollback.pas:81-93,:180-206）；G5会话核直连workspace.git（session.pas:666 uses，:2032/:2043/:2108-2109 discover/open/diff）；G6装配点耦合权限与运行时（launch interface uses config/theme/permission，implementation uses runtime，ConfirmTrustedProfile）；G7 loop多职责+facade空心化（loop:40-60/150-213/217-250/322-453，facade:33-38仅透传）。
- API 7×medium：A1 150+公开成员违反SRP；A2 TTuiState 15字段+Model:Pointer（app.pas:124-143/:126-127）；A3 TuiDispatch弱类型载荷Int64+string（app.pas:198-201）；A4 IRuntimePort违反接口隔离（port.pas:75-112约20方法）；A5渲染器时序耦合（Render透调RenderSel/MapViewRow/InvalidateLastView/MeasureViewShortfall，session:774/1461/1505/1526四处手动调用）；A6 deprecated垫片污染公开面；A7块渲染全局GRegistry+string分发+file_write/file_edit/file_read不可达（blockrender.pas:72/98-107/109-135/283-285）。
- 性能8×medium：P1流式O(n²)拼接（cells.pas:178/183每delta经runtimeport.pas:601-618锁内全量SnapshotStore）；P2每tick全串比对+全量重投影（session:781/:788，loop:367）；P3补全每击键双轮扫描+逐候选两次LowerCase（complete.pas:178-182/209-251）；P4视口每行重复选区哈希（render.pas:632/637/658+RowTextEquals:739-754）；P5 DirtyRows仅64行位图（dirty.pas:3-6/22-26，loop:174清零）；P6空闲整屏memcpy+重建无guard（loop:172-174/204-211）；P7 TickInterval后写覆盖（loop:358-360/434-436，16ms vs 250ms）；P8优化异常吞没无可观测性（runtimeport.pas:868-877/719-737）。

## 2 根因

- 单向分层缺失：Surfaces→Runtime约束只写在CONTRACT/registry，session/launch直接uses workspace.git/permission/runtime实现，无端口卡点；叶单元经session hub互调，分层非单向导致重编波及面大。
- 状态与渲染未分离：Model/Renderer/State/交互态同类持有，无窄口facet；TTuiState用Pointer顶层大记录，Dispatch用Int64+string万能载荷，编译期无法约束。
- 单源缺失：scrollback编排与projection/types/layout/mermaid/viewport并存双入口，deprecated长期留公开面；tree高层语义依赖具体渲染Model。
- 增量语义缺失：流式/投影/渲染/补全均按全量重算+全串比对实现，无块追加/wrap缓存/stable-prefix/世代号；脏标记/缓存/节拍均按小屏假设实现。
- 可观测性缺失：优化与turn错误只记字符串或吞掉，无分类码/日志/错误面，违CONTRACT §7。

## 3 目标形态（量化）

- 会话核薄化：TuiSession只做状态核编排+窄口装配；复用既有session.clipboard/picker/mermaid/view +新建session.state/input共6 facet可独立测试复用；本次不新建View/Hover facet（范围冻结，见§5）。量化：session.pas ≤2200行（基线约3300，↓≥30%），公开方法/属性≤35个（基线约100+，↓≥60%），interface中code888.tui.* uses ≤8个（基线约13），implementation中code888.tui.* uses ≤6个（基线约8+散装review/motion/syntax直调清零或经facet/端口）。
- 单向分层：Surfaces→RuntimePort→Bridge→Runtime；session/loop不再uses workspace.git写路径与permission策略；launch只做只读fs/path装配+策略下沉；facade收口45单元互调为内外边界，白名单见§6。
- 单源收敛：scrollback唯一门面+projection单源，tree只依赖protocol/scrollback.types纯面；deprecated只在scrollback.compat保留一版转发+迁移指引。
- 强类型边界：TTuiState分域+不透明快照句柄；TuiDispatch新增variant Msg联合体按动作分载荷，旧签名仅留COMPAT转发；IRuntimePort拆Run/Snapshot/Fold/Workspace窄端口，旧名仅组合别名；Render单入口内聚缓存时序；块SubKind枚举+显式Registry注入。
- 性能达标：见§10具体数字；错误面可诊断。

## 4 整改方案（分阶段串行集成，否决12任务同层并行）

- 阶段0基线（t00）：先复现PERFORMANCE §1/§4.1同机测量并在bench_tui锁定数字阈值，后续所有优化以此为证伪基线。
- 阶段1热点与单源（t01/t02/t11/t03/t05/t06/t07）：端口仓储抽象（加法不破编译）、cells尾缓冲O(1)（仅尾缓冲范围，端到端O(1)留t16/t18b）、scrollback单源先于tree断链、块枚举、补全节流、脏全高度。t03依赖t11，t06依赖t00，t04依赖t07+t11，保证语义一致。
- 阶段2立类型与端口（t04→t10→t09）：渲染单入口（含session 4处Invalidate迁移，故含session.pas）、app强类型（加法新增Msg+分域，旧签名转发保留，消费者迁移留t15-t17）、端口拆分（加法窄口+别名，消费者迁移留t12/t13/t14/t15）。风险收益正序：热点先行，破坏性类型变更串行其后。
- 阶段3桥与会话切流（t12/t08/t14a→t14b→t15→t16）：launch策略下沉、facade边界（在窄口/facet定义之后）、桥仓储实现→错误面、会话git切流→tick增量。t13事件泵在t16之后（同改tick路径，伪并行消除）。
- 阶段4会话拆分与收尾（t17a→t17b→t18a→t18b→t19）：状态核+input先行，再hub解耦剩余uses，最后存量门测迁移→bench聚合→文档。t13拆为t13a抽取services与t13b节拍仲裁两步，t14拆仓储/错误面两步，t17拆核心facet/hub解耦两步，单done_when可独立验证回滚。
- 全程不扩范围：只改tui/*+port/bridge+bench/docs/tests/tui，不碰provider/runtime/session磁盘语义与cli行为，不自造第二套TUI框架，不绕过nextpas.core。TUI-local澄清（解§5矛盾）：仓储发现/差异查询由tui.runtimeport桥内复用nextpas.core git/fs只读面实现，不改workspace/runtime/provider；分类错误码为TUI桥本地枚举+日志，不改runtime转圈逻辑；launch.policy由tui.launch消费，不改runtime策略层。

## 5 涉及范围

- 直接写入（files无遗漏，含存量迁移）：t00 bench_tui；t01 port+fakeport；t02 cells；t11 scrollback+compat+test_scrollback；t03 tree/nav+test_tree；t05 blockrender+test_blockrender；t06 complete+test_complete；t07 dirty+test_dirty；t04 render+session+test_render；t10 app+test_app（加法）；t09 port+fakeport；t12 launch+launch.policy；t08 facade+test_runner（白名单门测）；t14a/t14b runtimeport+test_loop；t15/t16/t17a/t17b session(+state/input/view)+test_session；t18a test_app/test_blockrender/test_tree/test_scrollback迁移；t18b bench_tui+test_runner聚合；t19 docs三件套。新增单元冻结为5个：scrollback.compat/launch.policy/loop.services/session.state/session.input；复用clipboard/picker/mermaid/view；View/Hover全facet本次不做（与§6描述一致）。
- 只读核验：docs/tui/CONTRACT.md:10-15、docs/module-registry.md、docs/reference-codebases.md:20-21、docs/tui/PERFORMANCE.md §1/§4.1、benchmarks/tui/bench_tui.lpr:299-302。
- 不碰：provider/http、runtime转圈逻辑、session磁盘格式、workspace写路径、server/cli行为、core TUI框架本身（缺能力走反哺流程，本计划不含）。

## 6 API架构调整（含sunset）

- port.pas：t01新增IWorkspaceRead面RepoDiscover/DiffQuery只读（加法，旧IRuntimePort不动）→t09拆为IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort，原IRuntimePort保留为组合别名+deprecated指路，桥与会话只依赖窄口；Fake同步实现窄口。 sunset：别名保留至下一Phase，t18a门禁新代码禁止uses旧别名（allowlist grep）。
- app.pas：t10新增分域记录+不透明快照句柄+variant Msg（按ta*分载荷），Model:Pointer与旧TuiDispatch(AArg:Int64;AArgStr:string)仅留COMPAT段转发并标deprecated+TODO移除版本；session 7处调用与test_app约20处调用迁移在t15-t17/t18a，不在t10破编译。
- session.pas：t04迁移4处InvalidateLastView（774/1461/1505/1526）到Render内聚世代通知；t15切git直连；t16增量投影（stable-prefix+末块增量+世代守卫）；t17a拆state/input核，t17b解剩余hub直调（review/motion/syntax/link/img/clipimage/dirty经facet/services/端口），达§3量化。
- render.pas：Render/RenderSel合并单一Render入口，MapViewRow/InvalidateLastView/MeasureViewShortfall/ClearCache内聚到Model世代通知；选区哈希每行每帧至多一次。
- scrollback.pas：删除公开deprecated透传（ProjectMessage/MessageBlockCount/StatusGlyph/StatusIsChanged），移入scrollback.compat保留一版转发+迁移指引；projection为单源。
- blockrender.pas：string SubKind→TBlockSubKind枚举，GRegistry全局可变→TBlockRegistry对象注入（支持注销），删除file_write/file_edit/file_read不可达分支；旧string注册入口仅留deprecated转发一版。
- loop/facade/launch：t13a抽取loop.services（缓存重放/links overlay/折叠持久化/状态泵），t13b独立仲裁滚动16ms与重试250ms+消除空闲整屏Move+重建guard；facade只暴露LaunchTui+窄面类型，白名单允许uses：launch/loop/app/port/theme/config，禁止直调render/session/cells/tree/scrollback.projection/blockrender/complete/dirty内部单元（t08 grep门测）；launch剥离ConfirmTrustedProfile到launch.policy。

## 7 实现顺序（DAG串行，风险收益正序）

1. t00基线；2. t01/t02/t11/t05/t07并行（files无交集，加法为主）；3. t03依赖t11，t06依赖t00；4. t04依赖t07+t11；5. t10依赖t02+t04；6. t09依赖t01+t10；7. t12依赖t09，t14a依赖t09+t02，t13a依赖t09+t07+t04；8. t08依赖t09+t12，t14b依赖t14a；9. t15依赖t14a+t10+t04；10. t16依赖t15+t02；11. t13b依赖t13a+t16；12. t17a依赖t16+t10+t04→t17b依赖t17a；13. t18a依赖t17b+t09+t10+t05+t03+t11→t18b依赖t18a与全部性能相关变更→t19依赖t18b与全部实现。

## 8 前置依赖

- 同文件串行：port.pas t01→t09；runtimeport.pas t14a→t14b；loop.pas/services t13a→t13b；session.pas t04→t15→t16→t17a→t17b；test_loop t13a→t13b→t14b（t14b读不写test_loop则仅t13链串行，t14b用独立断言文件段）；bench_tui t00→t18b；test_runner t08→t18b；docs三件套仅t19写。
- 语义依赖：t03→t11（tree经scrollback实现），t04→t07/t11（脏语义/单源），t10→t02/t04（热点稳定后立类型），t09→t01/t10，t12/t13a/t14a→t09，t08→t09/t12，t15→t14a/t10/t04，t16→t15/t02，t13b→t13a/t16（tick同路），t17→t16/t10/t04，t18a→t17b等，t18b→t18a+t02/t04/t06/t07/t13b/t16/t14b/t05/t03/t15，t19→t18b+t17b/t14b/t11/t13b/t09/t10/t04/t05/t06/t07/t08/t12/t15/t16。无环（port/bridge/session/test_runner/bench/docs均为单向收口）。

## 9 测试与验证

- 全量门测（30文件，一个不漏）：test_app/test_blockrender/test_complete/test_dirty/test_foldpersist/test_img/test_input/test_layout/test_link/test_loop/test_mermaid/test_motion/test_promptlib/test_render/test_review/test_runner/test_scroll/test_scrollback/test_sel_session/test_selection/test_session/test_slash/test_statusproc/test_syntax/test_terminal/test_tree/test_tui_theme + tuitest.fakeport/rowasstring/pngheader编译。t18a负责旧路径迁移（test_app/blockrender/tree/scrollback改走新窄口/枚举/单源），t18b聚合runner。
- 新增/强化断言：git边界（session零workspace.git）、facade白名单、窄口Fake注入、facet独立单测、Tick优先级、脏全高度、空闲无拷贝、补全2000条目节流、优化错误码、compat零新用。
- 手工：高终端（>64行）滚动、长会话流式跟手、mermaid折叠、picker改名/移动、剪贴板图、链接overlay、重试倒计时+滚动并发。

## 10 性能要求（数字阈值+机器无关规则）

- 基线：t00在PERFORMANCE §1/§4.1同机复现grok-build测量并落bench常量：COMPLETE_2000_MAX_MS、DELTA_APPEND_10K_MAX_MS、VIEWPORT_200R_MAX_MS、SELHASH_PER_ROW_PER_FRAME_MAX=1。
- 阈值（CI参考机，失败即不通过；机器无关规则为相对基线不退化≥10%即 fail）：delta尾追加10k×1字符≤50ms且均摊O(1)（单字符增量不触发全快照重排，stable-prefix+末块增量+世代守卫）；2000条目补全filter 'doc' ≤30ms（前缀腿一次规范化+缓存，子串腿仅前缀无命中且防抖≥50ms后执行）；200行视口Render ≤16ms（选区哈希每行每帧≤1次，RowTextEquals仅miss路径）；脏标记覆盖任意高度（>64行正确，无全量memcmp退化）；空闲零整屏Move；16ms/250ms独立仲裁不互覆盖。现有bench仅测量无断言→t18b全部加断言。
- t02中间态可验证（解虚假完成）：done_when仅断言尾缓冲追加O(1)（拷贝字节数≤O(delta)），明确端到端O(1)需t16+t18b才成立。

## 11 兼容性迁移影响

- 破坏面可控：IRuntimePort组合别名、TuiDispatch旧签名COMPAT转发、scrollback.compat一版转发、blockrender旧string注册转发各保留一版并标deprecated+TODO(下一Phase移除)。
- 调用方迁移：t15/t16/t17/t13/t12改窄口注入；tree/test改projection单源；t18a迁移存量门测；门禁：除compat/alias/COMPAT段外新代码零用旧路径（§13精确grep）。
- 无磁盘/协议破坏：不改session存储格式与provider协议；仅TUI内部API重组。

## 12 完成标准（量化可判定）

- G1/G2/G5/G6：session无workspace.git/permission/runtime深引用，行数≤2200、公开成员≤35、interface/implementation tui uses≤8/≤6，facet独立单测绿。
- G3/G4/G7：tree只依赖纯面，scrollback单门面无双入口（compat除外），loop为薄胶水（loop.pas≤450行，tick/dispatch外逻辑在services），facade唯一边界白名单绿。
- A1-A7：Pointer/弱载荷/大接口/时序外露/垫片/stringly/不可达分支消除且门测锁定（旧路径仅COMPAT/compat/别名一版）。
- P1-P8：§10数字阈值全过，64+行正确，长会话跟手，Tick并发不丢节奏，优化失败分类可诊断。
- 文档与门测同步，无过期双入口指引；t00基线可复现。

## 13 最终验收流程（严格完整可执行）

1. 静态边界（精确排除兼容段，避免误报）：`grep -rn "workspace\.git" src/code888.tui.session.pas`零检出；`grep -rn "workspace\.permission\|code888\.runtime\b" src/code888.tui.launch.pas | grep -v "launch\.policy"`接口零深引；`grep -rn "deprecated.*ProjectMessage\|MessageBlockCount\|StatusGlyph" src/code888.tui.scrollback.pas`零检出（compat除外：`grep -rn deprecated src/code888.tui.scrollback.compat.pas`恰一版）；`grep -rn "'file_write'\|'file_edit'\|'file_read'" src/code888.tui.blockrender.pas | grep -v COMPAT`零检出，`grep -rn "GRegistry" src/code888.tui.blockrender.pas | grep -v "FRegistry\|A LoudRegistry\|COMPAT"`零全局直写；facade白名单`grep -n "^  code888" src/code888.tui.facade.pas`仅允许launch/loop/app/port/theme/config。
2. 类型边界：`grep -n "Model: Pointer" src/code888.tui.app.pas | grep -v COMPAT`零检出；`grep -n "AArg: Int64.*AArgStr" src/code888.tui.app.pas | grep -v COMPAT`仅COMPAT转发一段；`grep -n "IRunPort\|ISnapshotPort\|IFoldPort\|IWorkspacePort" src/code888.tui.port.pas`四口全含且`IRuntimePort =`仅组合别名一行；`grep -rn "InvalidateLastView" src/code888.tui.session.pas`零检出。
3. 编译门测：逐个编译运行全部30 lpr（§9清单）+test_runner聚合，全部通过才继续；任一失败回对应task修复后从步骤1重走。
4. 性能门测：运行benchmarks/tui/bench_tui.lpr，DELTA_10K≤50ms、COMPLETE_2000≤30ms、VIEWPORT_200R≤16ms、SELHASH每行每帧≤1、相对t00基线不退化≥10%即fail；2000条目与长会话delta无回归。
5. 行为抽查：高终端滚动、大屏脏标记、空闲重放、16ms/250ms并发、优化断网错误面、picker/mermaid/剪贴板/links overlay逐项手工通过。
6. 文档一致：docs/tui/CONTRACT.md、ARCHITECTURE.md、PERFORMANCE.md已同步新分层/端口/单源/阈值，无过期双入口指引。
7. 上述任一步失败即整体不通过，回退到对应task修复后从步骤1重走全流程。

## 附 三审22条逐条回应

- G2覆盖：新增t17b hub解耦+§3/§12量化uses/行数/成员，G2收敛可证。
- 破坏面漏配：t01/t09含fakeport，t04含session+test_render，t05含test_blockrender，t06含test_complete，t07含test_dirty，t10含test_app，t18a集中迁移存量门测，t12/t13/t14/t15覆盖消费者。
- 依赖冲突：t17依赖t04+t10，t08在t09/t12后，t13a在t04/t07/t09后，t13b在t16后，同文件全部串行。
- P1/P2虚假完成：t02限尾缓冲O(1)，端到端留t16/t18b，阈值仅t18b验收。
- 范围矛盾：TUI-local实现，不改runtime/provider/workspace写路径（§4）。
- 兼容削弱：sunset下一Phase+新代码零用门禁（§11/§13）。
- 基线缺失：t00复现+锁定数字（§10）。
- 验收vs兼容矛盾：§13精确排除COMPAT/compat/别名，可执行。
- 无量化：§3/§12/§10全部数字。
- 并行不可执行：§7/§8串行DAG，无12任务同层并行。
- 巨型打包：t13→t13a/t13b，t14→t14a/t14b，t17→t17a/t17b。
- 门限缺失：§10 ms数字+相对规则，bench加断言。
- t08不可验证：白名单+grep+test_runner断言。
- 范围膨胀：冻结5新单元，View/Hover递延，§6与files一致。
- 风险错序：t10在t02/t04后，t17/t15依赖t10。
- t04缺文件：t04含session.pas四调用点。
- 伪并行：t03→t11，t13b→t16，t08→t12语义依赖。
- t18依赖不全：t18b依赖全部性能相关变更。
- t19依赖不全：t19依赖t18b+全部实现。
- 步骤2误报：排除COMPAT精确模式。
- 步骤3不全：30 lpr全列。
- 性能不可量化：§10数字+机器无关规则。
