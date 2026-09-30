# M13 TUI 会话层拆分方案（`code888.tui.session.pas`）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**冻结归档 DONE（刀 10 收口 2026-09-28，落定值见 §11）** · 取证日期 2026-09-27 · 对应 `ROADMAP.md §8`
> 目标：让左树/picker/模态/帧装配各自成**可单独立着改和装配**的单元，
> 迭代时不必在 4300 行单类里找落点。
> 硬约束：**public API 冻结**（`tui.loop` / `tui.loop.services` / `tui.launch`
> + 5 个测试 + `bench_tui` 都在用）· 渲染**逐字节不变** ·
> 一次一刀、一刀一个提交、门绿才进下一刀。

---

## 1. 现状取证

`src/code888.tui.session.pas` = **4309 行 / 1 个类 / 225 个方法 / 59 个字段**
（interface 739 行 + implementation 3571 行）。文件按「刀号」追加组织，
不按关注点组织——同一个关注点的方法散在十几处，这正是迭代摩擦的来源。

按关注点切分（方法数 / 实现行数）：

| 关注点 | 方法 | 行 | 备注 |
|---|---:|---:|---|
| F 键路（`ApplyEvent` 单方法 590 行） | 14 | 780 | 最大的单点 |
| C `/resume` picker 编排 | 23 | 415 | 8 字段（含 3 个回调字段） |
| G 指针/hover/滚动条/链接 | 29 | 404 | 无 reducer 触点 |
| H 帧装配（`Render*` + 7 个 `Frame*Cb`） | 24 | 371 | 纯渲染搬运 |
| B 节点操作模态 | 29 | 325 | 模态命中/搜索/对比/载荷 |
| A 左栏会话树 | 20 | 324 | 9 字段；门测最厚 |
| K 剪贴板 | 12 | 135 | `session.clipboard` 已在，纯编排 |
| D 复核 overlay | 9 | 106 | |
| I 状态条 / `/status` | 11 | 105 | |
| J 补全 / todo / plan 子视图 | 10 | 98 | |
| E 消息树折叠（S41） | 6 | 84 | |
| L 输入域（编辑器回写） | 3 | 43 | |
| 其余（构造/装配/小工具） | 35 | 358 | 留在原地 |

同族已有 9 个子单元（`input` 904 / `state` 1136 / `view` 3164 / `export` 631 /
`picker` 518 / `derive` 386 / `clipboard` 214 / `composer` 122 / `mermaid` 76），
拆分沿用 `code888.tui.session.<concern>` 命名，**不新造第二套约定**。

**依赖约束（`scripts/check-modules.sh` 的 `tui_denied`）**：
`code888.tui.session` 与任何 `code888.tui.session.*` 单元
——禁依赖 `tui.loop` / `tui.loop.services` / `tui.launch` / `tui.facade` /
`tui.runtimeport`，其余皆可；
反向地，`tui.app` / `tui.render` / `tui.tree*` / `tui.mermaid*` / `tui.complete` 等
叶子单元**不能**反向依赖 `tui.session.*`。新单元只被 `session.pas` 自己用，
两条约束天然满足。`docs/module-registry.md` 未登记任何 `code888.tui.*` 单元，
**无需登记**。

---

## 2. 拆分形态：组合，不是拆类

```pascal
TTreeCtl = class                      // 新单元 code888.tui.session.tree
  constructor Create(const ATheme: TTuiTheme);
  procedure SetSessions(const AMetas: TSessionMetaArray; const ANow: string);
  procedure RestoreFold(const AKeys: TuiFoldIdArray);
  function Visible: Boolean;
  function KeyNav(AWhich: TTreeNavDir; out AEffects: array of TTuiEffect): Integer;
  procedure ApplyMouse(ABuf: TBuffer; const ALayout: TSessionLayout; ...);
  procedure Render(ABuf: TBuffer; const ALayout: TSessionLayout; AHot: TTreeHit);
private
  FSessions: TTreeSessionArray;   // 视图自持的树数据
  FSource:   TTreeSessionArray;   //   未过滤源（改过滤串只从源重算）
  FProjects: TTreeProjectArray;   //   项目分组（含折叠标记）
  FTop, FSearch, FRect, FHit, FScroll, FCurrentId, FFollow, FNav: ...;
  FState: PTUiState;              // 会话 reducer 状态（只读借用，见 §3）
end;

TuiSession = class                     // public API 一字不改
  FTreeCtl: TTreeCtl;                  // 新增一个组合字段
  function TreeVisible: Boolean; begin Result := FTreeCtl.Visible; end;   // 一行转发
```

**为什么是组合**：拆类（把方法拆成自由函数 + 参数大礼包）会改 `TuiSession` 的
方法签名，而 `loop` / `launch` / `test_loop` / `test_session` / `test_sel_session` /
`test_review_fixes` / `bench_tui` / `test_runner` 都在调。组合 + 一行转发让
**每一刀都是纯搬迁**：调用方零改动、diff 可逐段读、任一刀可独立回滚。

---

## 3. 状态缝：三个选项，择一

树/picker/模态的方法都要读 `FState.Tree.*`（reducer 单源）。两条路：

- **A. 每方法穿 `var AState: TUiState`**：显式、无生命周期耦合，
  代价是 ~10 个方法签名变长，且 public 方法若要穿就得改签名 → 与 API 冻结冲突。
- **B. 子单元持 `FState: PTUiState` 裸指针**（**推荐**）：签名零变化，
  生命周期 = `TuiSession`（构造注入、析构不碰），头注释写死「与父同生共死」，
  入口加 `Assert` 兜底。
- **C. 把 reducer 状态整块搬进子单元**：破坏 `FState` 单源，**否决**。

选 B 的理由：public API 冻结是硬约束，A 在 public 面上做不到；
而 B 的风险只有「父析构后有人再调子单元」一种，加一条断言即可。

---

## 4. 落地顺序（每刀一个提交）

| 刀 | 单元 | 搬走 | 行 | 风险 | 主要门 |
|---|---|---|---:|---|---|
| 1 | `session.tree` | A 左树（20 方法 / 9 字段） | 324 | 低 | test_sessiontree 45 + test_session 134 + test_loop 40 |

> **刀 1 已落地（2026-09-27，`code888.tui.session.tree` / `TTreeCtl`）**：
> `session.pas` 4309 → 3980 行，新单元 691 行（超出「≤600」目标 15%，超出
> 部分是随代码搬走的判据域文档注释）；public 形状零变化（含
> `TreeMouseAt`/`ApplyTreeMouse`/`TreeRefilter`/`TreeNavPrev`/`TreeNavNext`/
> `TreeEnterResume` 六个窄口全部保留为转发），新增一个 `TreeOverlays`
> 窄口供浮层开合下传。纠正取证：左树自有字段是 **9** 件（原写 12——
> `FTree` 是 S22 消息响应树、`FFollow` 是 S46 跟随锚点、`FNav` 是 D3 导航环，
> 三者与左树无关，只是前缀撞了）。
| 2 | ~~`session.frame`~~ → **改派 `session.pickerctl`** | ~~H 帧装配（24 方法）371 行~~ → **C `/resume` 抽屉编排：23 方法 + 165 行键路 + 12 字段** | **~570** | 中（三个 `of object` 桥回调要重绑） | test_loop 40 + test_session 134 + 抓屏 diff（抽屉路径） |
| 3 | `session.pointerctl` | G 指针/hover/滚动条/链接（26 方法 / 5 字段） | 404 | 中 | test_input 7 + test_selection 6 + test_session 134 |

> **刀 3 已落地（2026-09-27，`code888.tui.session.pointerctl` / `TPointerCtl`）**：
> `session.pas` 3574 → 3354 行，新单元 643 行。public 形状零变化——20 个方法
> 全部保留为转发（`ApplyMouseEffect`/`ApplyMouse`/`MouseToLogical`/
> `SelectedText`/`HoverHitAt`/`ApplyHoverHighlight`/`StripHoverButton`/
> `ApplyNodeHoverHighlight`/`LocateViewPos`/`HoverTarget`/`HoverViewRow`/
> `HoverViewCol`/`HoverBufferRow`/`HoverBufferCol`/`SetLinkSpans`/
> `ScrollbarTrack`/`ScrollTrackAt`/`ApplyScrollDrag`/`ScanLinks`/
> `BlockIndexAtRow0`），8 个纯内部辅助（`ApplyMouseDown/Drag/Up` 与四个
> `Mouse*Cb` 回调体）随实现下沉——全仓零外部调用者，已逐个 grep 确认。
> 自持五件瞬态交互态（`FSelection` 选区 / `FClick` 连击点选 / `FScroll`
> 滚动条交互 / `FHover` hover 命中 / `FLinkSpans` 上一帧链接 span），它们
> 不进 reducer。注入面 13 项：reducer 状态裸指针 / 只读投影源 / 渲染器 /
> 视口 / 滚动控制器 / 左树派发口（刀 1 的窄口）/ nav 环与主列左缘两个借用
> 指针 + 五条 `of object` 窄口（视口首行查询 / 根头点击 / 复制发射 /
> tick 跃迁 / 滚动时间基准）。
>
> **两条踩坑，都写进注记随代码走**：
> ① **借用的 record 必须按指针借**——`FViewport` 起初按值拷进控制器，
> 而 `SessionViewFrameRender` 每帧经 `var AViewport` 形参**重写**会话侧的
> 记录，副本永远停在 `H=0`，于是 `HoverHit`/`LocatePos`/滚动条命中的每个
> 坐标检查都静默早退，鼠标全链路哑火（`test_session` 17/134 红，全部是
> 鼠标用例）。改 `PTSessionViewport` + `@FViewport` 后 134/0。同理
> `FScroll`/`FHover` 这两件「渲染会回写」的件另给 `ScrollStateP`/
> `HoverStateP` 指针出口——`var` 形参需要可寻址目标，函数返回值不能取址。
> ② **reducer 的 `ANowSec` 会被滚动消息消费**——刀 1/刀 2 的树/抽屉消息
> 恒传 `0` 是安全的（不经滚动流），指针侧却要发 `taScrollBy`，恒传 `0`
> 等于永远进「滚动流模式」而丢掉了「动画关 → -1 立即模式」这一支。改为
> 注入 `TDispatchNowSecFn` 窄口，会话侧抽出 `ScrollNowSec` 单源
> （`ApplyMsg`/`DispatchCb`/控制器三处共用）。
>
> 门：tests/tui **29 套件 0 失败**、tests/session **106**/0、test_phase1
> **166**/0、check-modules 通过、docs-check 通过、**bench_tui 门 rc=0
> （0 FAIL / 1 WARN，`DiffInto.multi-dirty10` 55.00µs 对紧门 86µs，渲染
> diff 引擎，本刀未触及）**。真 TTY 改前/改后对跑（同一确定性长会话
> store，20 轮正文；152×36 与 200×50 各 **16 帧**：首屏 / ↓+Enter 装载 /
> 滚轮上 / 滚轮下 / 树上滚轮 / PageUp 退顶 / 单击开节点模态 / Esc 关 /
> 模态后滚轮 / 双击选词 / 拖选 / 悬停 / 槽位翻页上 / 槽位翻页下 /
> 滑块拖拽 / 左树点击）**三十二帧逐字节相同**。
> **抓屏方法学一条**：tmux 自带 mouse 模式会**吞掉滚轮报文**（实测 mouse
> on 时 6 格滚轮视口不动、off 时同序列生效），SGR 注入必须配
> `tmux set -g mouse off`，否则整条滚轮/滚动条路径在抓屏里全是空转。
| 4 | ~~`session.pickerctl`~~ | 并入刀 2（原 4） | — | — | — |

> **刀 2 改派（2026-09-27，读码后改）**：原计划的「帧装配下沉」经逐方法核账后
> **判定为伪切片，撤销**——`Render` 早已是 4 行调用 `SessionViewFrameRender`、
> 段绘制经**六回调缝**注入（`FrameNavCb`/`FrameViewportCb`/`FrameTreeCb`/
> `FrameScrollCb`/`FramePanelsCb`/`FrameOverlaysCb`，每个 2-4 行），其余 20 个
> `Render*` 是 3-13 行的纯委托（`RenderHint` 8 行全部落在
> `SessionViewHintText` 之上）。把这一堆搬进新单元只会得到「转发 + 10 个借用
> 指针」的外壳，**比现状更不模块化**。改派原刀 4 的 `/resume` 抽屉编排：它
> 有真实自持状态（picker 数据十件 + rename/move 两子模态九件 + 3 个桥回调），
> 才是「改一处得在 4000 行里找」的真实痛点。已落地，见下。

> **刀 2 改派的判定订正（2026-09-28，刀 10 核账时发现）**：上面那段
> 「纯委托 / 伪切片」的核账**量漏了**——它数的是 `Render`（4 行）和六条回调缝
> 本身（确实每个 2–4 行），没往下看**回调底下的段渲染器**。实测：`RenderComposer`
> **39 行**（在算编辑器矩形、算光标矩形、填工作台底色、画 `❯` 提示，最后才
> 委托内部内容）、`RenderViewport` **32**、`RenderSide` **27**、
> `RenderWorkbenchFrame` **27**、`RenderHint` **17**——**五个段渲染器合计 142 行
> 实体实现**，加上三个 public 面方法共 198 行，是刀 10 里第二大的一簇。
> 结论：帧渲染面**是真切片**，刀 10 按 §9 落地 `session.frame`。
> 这与 §6.2 补记是同一条方法学：**核账必须量方法体，不能只量调用缝的形状**。

> **刀 2 已落地（2026-09-27，`code888.tui.session.pickerctl` / `TPickerCtl`）**：
> `session.pas` 3980 → 3574 行，新单元 856 行。public 形状零变化——
> 23 个方法全部保留为转发，`OnPickerDelete`/`OnPickerRename`/`OnPickerMove`
> 三个属性与 `PickerRenameMode`/`PickerMoveMode` 两个探针改为读写转发
> （读写侧 `Get*`/`Set*` 九个窄口），`TDeleteSessionFn`/`TPickerRenameFn`/
> `TPickerMoveFn` 三个回调类型搬进新单元、原处留别名。抽屉键路三段
> （重命名子模态 → 迁移子模态 → 抽屉主域，165 行）收成
> `TPickerCtl.KeyOp`，与刀 1 的树键路同形。`TuiPreviewCompactedTotal`
> （压缩段计数）随预览缓存一起搬走。
| 5 | `session.nodemodal` | B 节点模态（29 方法） | 325 | 中 | test_modal 9 + test_tree 28 + test_session 134 |

> **刀 4 已落地（2026-09-27，`code888.tui.session.nodemodal` / `TNodeModalCtl`）**：
> `session.pas` 3354 → 3212 行，新单元 573 行。**public 段逐字节零 hunk**（脚本
> 比对 `public` 段 18165 字节完全一致）。32 个方法全部保留为转发，实现整体
> 下沉；自持两件**模态派生缓存**（`FCache` = S43 搜索命中 + S44 对比候选/
> 记录/统计四件同生共灭；`FHit` = 上一帧 mermaid/节点命中 latch）——它们不进
> reducer，随帧自愈。注入面 11 项全部借用不转移所有权：reducer 状态指针 /
> **响应树指针**（`FTree` 是 `SetSnapshot` 每帧整体重投影的 record，按值拷会
> 永远停在旧树）/ 只读投影源 / 渲染器 / 主题 / **视口指针** / 主列左缘指针 +
> 八条 `of object` 窄口（视口首行查询 / 首行块索引 / 装配派发 / 裸 reducer
> 派发 / 复制发射 / 整图折叠 / 根块折叠）。
>
> **两条踩坑，写进注记随代码走**：
> ① **两条派发口必须分开注入**。动作派发（`SessionViewModalActionDispatch`）
> 要把 `taModalAction` 交回 reducer，而会话侧那条路是 `ApplyMsg`——它按动作
> 类别会再经 `@MsgModalCb` 回到本单元。初版把两条口接成同一条（都接
> `ApplyMsg`），`test_session` 一进「模态键盘」用例就**段错误**：gdb 栈上
> `MsgModalCb → SessionViewDispatchMsg → ApplyMsg → SessionViewModalActionDispatch
> → MsgModalCb` 自递归。拆成 `TDispatchMsgFn`（装配派发）与 `TDispatchRawFn`
> （裸 reducer 派发）两条口后 135/0。
> ② **负例要先验证「判据真被门测咬住」**。原计划拿「模态命中判据」当负例，
> 实测把 `ClickRoot` 的 `FTree^.RootOf(ABlock)` 换成常量 `0`，门测**纹丝不动**
> 仍 134/0——既有 modal 点击用例一律点首行（块 0），恒返回 0 与真值撞上了。
> 补了一条真门测 `TestModalClickSecondRoot`（双根快照点到非 0 块，断言开的是
> 第二个根），负例随即转红、还原复绿。**门测数因此 914 → 915。**
>
> 门：tests/tui **32 套件 0 失败 / 915 用例**、tests/session **106**/0、
> test_phase1 **166**/0、check-modules rc=0、docs-check 通过、**bench_tui 门
> rc=0**。真 TTY 改前/改后对跑（叠加 HEAD 版会话主类的对照二进制；确定性长
> 会话 store 20 轮正文）：152×36 与 200×50 各 **28 帧**（首屏 / ↓+Enter 装载 /
> 滚轮上下 / 树上滚轮 / PageUp 退顶 / **点根头开模态** / ↑↓ 选动作 ×3 /
> Enter 执行 / Esc 关闭 / **↓↓+Enter 进搜索子模态** / 敲字 / 退格 / Esc Esc /
> Alt+↑ 根级导航 / 单击开节点模态 / Esc 关 / 模态后滚轮 / 双击 / 拖选 / 悬停 /
> 槽位翻页上下 / 滑块拖拽 / 左树点击）**五十六帧逐字节相同**。
> **抓屏方法学两条**（都写进工具注释）：tmux 自带 mouse 模式会**吞掉滚轮
> 报文**（on 时 6 格滚轮视口不动、off 时同序列生效），须 `set -g mouse off`；
> SGR 鼠标**只发 press 会被 ESC 装配窗拆开**、剩余字节当文本敲进 composer
> （表现为「点了没反应、composer 里出现 `[<…M`」），须 **press+release 成对发**。
> 另逐步记 `coverage.txt`，证据里能看清哪条路径真跑到了（`f06_modal_open`
> 9 行变化 = 模态真开了）。
| 6 | `session.miscs`（拆 5 个小单元） | D+E+I+J+K+L | 571 | 中低 | 各对应套件 + 全量 |

> **刀 5 已落地（2026-09-27，三个子单元）**：`code888.tui.session.review`
> （复核 overlay，9 方法 / 212 行）、`code888.tui.session.statusbar`（状态条与
> `/status`，9 方法 / 154 行）、`code888.tui.session.completion`（自动补全，
> 8 方法 / 222 行）。`session.pas` 3212 → 3100 行。**public 段逐字节零 hunk**，
> 26 个方法全部保留为转发。**按内聚度拆三而非一**：三者各自持一件自持态
> （复核瞬态 / 补全弹层态 / status runner），共用一个单元会变成第二个
> 「miscs」杂物袋。原表 D+E+I+J+K+L 六簇里，J 的**子视图渲染**（tabbar /
> workbench / todo / plan / subagents，6 方法 / 57 行）、K 剪贴板编排（8 / 75）、
> E 消息树折叠（6 / 84）、L 输入域回写（4 / 81）属**帧段绘制与无自持态编排**，
> 随视图装配刀（刀 7）一并下沉。
>
> **注入面三处「按地址借」的坑**：
> ① **public 属性直读的字段不能搬走**——`StatusRunner` 属性在 public 段读
> `FStatusRunner`，public 面冻结 ⇒ runner 实例仍由会话侧持有，控制器只借
> `PTSessionStatusRunner`（**字段地址**，不是实例）惰性创建/配置/泵它。
> ② **loop 构造之后注入的钩子不能按值拷**——`OnReviewRestore` 是 launch 经
> public 属性后注入的，拷进控制器会永远停在 nil；改借
> `PTSessionReviewRestoreFn` 字段地址。
> ③ **会被别处写的标志位同理**——`FReviewSessionAccept` 同样按
> `PBoolean` 借字段地址。
>
> 门：tests/tui **32 套件 0 失败 / 915 用例**、tests/session **106**/0、
> test_phase1 **166**/0、check-modules rc=0。**负例两处都真咬住**：
> ① 复核——把差异查询窄口 `FQuery(ARoot, ARev, …)` 改成恒 `False`，
> `TestReviewDiffViaBridge` 直接段错误（`TestReviewDiffViaBridge line 6350`），
> 门测以异常中止 = 红；② 补全——把候选重建的 slash 态参数换成常量 `False`，
> **131 通过 / 4 失败**（`completion command/session`、`slash overlay`、
> `narrow+short bands`、`slash embedded not covering`）= 红。两条还原后均 135/0。
> 真 TTY 改前/改后对跑：152×36 与 200×50 各 **33 帧**（在刀 4 的 28 帧基础上
> 增补补全键路 `f17`–`f20` 与 `/status` 两态 `f21`–`f22`）**六十六帧逐字节
> 相同**。
> **刀 6 后半已落地（2026-09-27，四个子单元，提交 S45h）**：
> `code888.tui.session.fold`（消息树折叠编排，9 方法 / 186 行）、
> `.clipop`（剪贴板编排，11 方法 / 156 行）、`.paste`（输入域回写，
> 6 方法 / 160 行）、`.subviews`（S20 子视图渲染，8 方法 / 147 行），
> 并把 `code888.tui.session.statusbar` 从「状态与命令」扩到
> 「状态与命令 + 预览文本 + 帧段绘制」（+2 方法 → 13 方法 / 273 行）。
> `session.pas` 3100 → **2878** 行（相对刀 1 前的 4309 累计 −1431），
> 方法 227 → 220。**public 段逐字节零 hunk**（18163 字节）。
>
> **19 个 public 方法保留为转发**（折叠 6 + 剪贴板 8 + 输入域 4 +
> 状态行预览 1）；**7 个私有方法整体下沉、不留转发**——`RenderStatusLine` /
> `WorkbenchActive` / `RenderTabbar` / `RenderSubview` / `RenderTodoView` /
> `RenderPlanView` / `RenderSubagentsView` 全是帧段绘制与判定转发，
> public 面无声明、全仓无外部调用者（逐个 grep 确认），留转发只会得到
> 「转发 + 借用指针」的外壳——正是本轮要消灭的形态。
>
> **两件自持态从会话主类搬进 `TClipOpCtl`**：通道配置（`FClipCfg`，
> `TSessionClipboardCfg`：Method + TmuxPassthrough）与复制结果瞬态 hint
> （`FCopy`，`TSessionCopyHint`：Hint + UntilSec）。发射钩子 `FCopySink`
> 仍留会话侧——public 面 `CopySink` 属性直读写那个字段，控制器只借它的
> **字段地址**（`PTCopySink`）；状态条渲染面要读 hint，经一个只读投影窄口
> `TCopyHintFn` 一次性取齐两件（跨域不互持）。
>
> **两条踩坑，写进注记随代码走**：
> ① **构造顺序被方法指针绑架**。状态条控制器要注入
> `@FSubviewCtl.WorkbenchActive` 与 `@FClipOpCtl.HintProj` 两个**方法指针**，
> 而 FPC 的 `@Obj.Method` 在**求值那一刻**就把 Self 绑死——若状态条控制器
> 先于这两个控制器构造，两个指针都取到 nil，首帧 `StatusLinePreview` 直接
> 段错误（`EAccessViolation … HintProj, line 129 of session.clipop.pas`）。
> 构造顺序因此写成显式约束并注记在 `Create` 里。
> ② **`out` 形参不能出现在函数类型里**。跨域只读投影窄口最初写成
> `TCopyHintFn = function(out AHint: string; out AUntilSec: Double) of object`，
> FPC 报 `Syntax error, ":" expected but "OF" found`——`out`/`var` 形参只
> 允许在**过程**类型里；改 `procedure` 后同签名方法指针照常兼容。
>
> **视图装配面（刀 D）的实测处置**：帧装配的其余部分——`Render`（4 行调
> `SessionViewFrameRender`）、六个 `Frame*Cb`（各 2–8 行）、`RenderViewport` /
> `RenderSide` / `RenderHint` / `RenderWorkbenchFrame` / `RenderComposer` /
> `RenderConfirmBox` / `RenderModal` / `RenderSlashMenu` / `UpdateNavRing` /
> `PaintNavRing` / `JumpToRootPos`——**全部是 3–13 行的纯委托**，段绘制早已
> 落在 `session.view` 的纯编排函数里（刀 2 已就此判定「帧装配下沉」是伪
> 切片并撤销）。本刀只把**非委托**的那部分搬走（状态行预览 + 状态行绘制 +
> 子视图三块），其余按刀 2 的实测结论留在原地，理由写进本节而非再开一刀。
>
> 门：tests/tui **30 套件 643 用例 0 失败** + tests/session **106**/0 +
> test_phase1 **166**/0 = **915 用例 0 失败**（与基线齐平，搬迁未删用例），
> check-modules rc=0、docs-check 通过。**负例三处都真咬住**（各改一处关键
> 决策，还原后均复绿）：① 状态条行模型——把 `SessionViewStatusSpan` 的
> 工作台两态参数换成常量 `False`，**132 通过 / 3 失败**（`status line apply
> (K40)` / `status padding clamp+render (K108)` / `copy hint selection emit
> (K50)`）= 红；② 折叠派发——把 `TuiMsgToggleFold(LIdx)` 的块下标换成常量
> `0`；③ 剪贴板三分支——把 `TuiCopyDecide` 的「有 sink」判据换成常量
> `False`，钩子分支永不命中。
> 真 TTY 改前/改后对跑：152×36 与 200×50 各 **39 帧**（在刀 5 的 33 帧基础上
> 增补子视图 todo/plan/subagents 三态 + todo 选中移动 + bracketed paste
> **六帧**）**七十八帧逐字节相同**。bench_tui 门 rc=0，阈值文件零改动。
| 7 | `session.keys` 拆域 | `ApplyEvent` 590 行单方法按域拆 + 前 6 刀搬完后自然瘦身 | 780→~400 | **高** | test_session 134 全量 + bench 四阈 |

刀 7 放最后：前 6 刀把树/模态/picker 的**处理体**搬走后，`ApplyEvent` 里对应的
分支自然只剩「路由到子单元」，届时 590 行会自己瘦一大截，再拆域风险最低。

> **刀 7 已落地（2026-09-27，`code888.tui.session.keyroute` / `TKeyRouteCtl`）**：
> `session.pas` 2878 → **2598** 行（相对刀 1 前的 4309 累计 −1711），
> 新单元 594 行（未超「≤600」目标）。`ApplyEvent` 从 **303 行单方法**变成
> 一行转发，域内十段各成一个方法，**public 段 18163 字节逐字节零 hunk**。
>
> **十段优先级域**（模态由内到外）：拒因框 → 复核 overlay → 对话模态 →
> `/resume` 抽屉 → 左树 → slash 菜单 → 补全面板 → todo 子视图 → 编辑器前
> 导航 → 编辑器与全局映射。路由顺序收进 `KeyOp` 的十行调用，优先级一眼
> 可见——搬之前改任何一段都得在 303 行里数 `Exit`。
>
> **注入面压到 14 项**（比预估的 20 项少 6 项）：域内有六个「一跳转发」的
> 会话方法（`RebuildModalSearchHits` / `ModalSearchJump` /
> `RebuildDiffTarget` / `ModalDiffJump` / `NavigateRoot` /
> `RefreshCompletion`）实测全是转发到 `FNodeModalCtl` / `FCompletionCtl`
> 的一行体，于是**直接注入控制器实例**、不设窄口。六处状态（reducer /
> 拒因框 / todo 选区 / 响应树 / 视口 / 键位表）按**字段地址**借；编辑器
> 走 `IInputEditor` 接口引用；六个已拆控制器按实例借；真窄口只剩两条——
> reducer 派发（`ApplyMsg`）与根位置跳转（`JumpToRootPos`，要
> `FModel.BlockStartRow` 算绝对行）。会话家目录（`/resume` 抽屉预览读）
> 每键由会话侧按值传 `KeyOp` 的 `AHome` 形参——它会经 `SetSessionHome`
> 改，不能在构造时定死。
>
> **「只搬不改语义」的两条硬证据**：
> ① **机械等价脚本**（`tools/verify_s45i.py`）：把新单元的域体按一张改名
>    映射表还原成会话侧旧名（`FDispatch`→`ApplyMsg`、
>    `FNodeModal.SearchJump`→`ModalSearchJump` 等 23 条），剥注释压空白后
>    逐项比**决策/派发调用点序列**——**85 项，顺序与名称逐项相同**。
> ② **三处改写只有一种形状**（早退折成出参），且写进单元头注记：
>    `Exit(N)` ⇒ `AHandled := True` 段首一次性置位；原本「落穿 case 继续
>    下一域」的 `ckoPass` / `peoPass` 显式写成 `AHandled := False`（行为与
>    原先落穿一致，写出来是为了让「域外」不必靠读枚举成员表推）；**`mkoAct*`
>    四段原本 `ApplyMsg(...); Exit(0);` 是丢弃派发返回值恒回 0，逐字保留**
>    ——改成 `Exit(ApplyMsg(...))` 会把 effect 条数从 0 变成 N，这是本刀
>    最容易踩的语义漂移点。
>
> 门：tests/tui **30 套件 643 用例 0 失败** + tests/session **106**/0 +
> test_phase1 **166**/0 = **916 用例 0 失败**、check-modules rc=0、
> docs-check 通过。**负例**：把 `KeyPreEdit`（编辑器前导航）与
> `KeyEditorGlobal`（编辑器与全局映射）两段在 `KeyOp` 里**对调优先级**
> ——空 composer 下的 Home/End 本该先走前导航的根跳转，被编辑器先吃掉 →
> 门测转红；还原复绿。真 TTY 改前/改后对跑：152×36 与 200×50 各 **39 帧**
> **七十八帧逐字节相同**。bench_tui 门 rc=0，阈值文件零改动。

---

## 5. 每刀的通用门（缺一不进下一刀）

1. 搬迁涉及的套件 + **tests/tui 全 29 套件** + `tests/session` + `tests/phase1`
2. `scripts/check-modules.sh`（新单元的依赖边合法）
3. `benchmarks/tui/bench_tui` 四阈（**按 `NEXTPAS_CORE.pin` 取 core 树编译**）
4. **负例实测**：把新单元的某个关键决策改坏，确认对应门测转红，再还原
5. **真 TTY 抓屏 diff**：改动前后 152×36 / 200×50 各抓一帧，**逐字节相同**才算过

---

## 6. 验收判据（末刀已落地：七刀全部完成，逐条对账见下）

原始判据：

- `session.pas` ≤ **1200 行 / ≤ 60 方法**（开工基线 4309 / 225）
- 每个新单元 ≤ **600 行**，单一关注点，头注释写清「持有什么状态 / 不持有什么」
- `TuiSession` public API 逐条未变（`git diff` 里 public 段零 hunk）
- 渲染逐字节不变；bench 四阈不回退；门测**数量不减**（搬迁不删用例）
- `session.view`（3164 行）**另起一刀**，不与本方案混做

### 6.1 终值对账（2026-09-28 实测，S45i 七刀 + S45j 刀 8 + S45k 刀 9 + S45l 刀 10 之后）

| 判据 | 目标 | 实测终值 | 结论 |
|---|---:|---:|---|
| `session.pas` 行数 | ≤ 1200 | **2440**（刀 10 第四刀后；开工前 2605） | **未达标**，处置见 §6.2 |
| `session.pas` 方法数 | ≤ 60 | **220** | **未达标**，处置见 §6.2 |
| 新单元行数 | ≤ 600 | 15 个会话单元，最大 691（`session.tree`）/ 654（`keyroute`）；17 个 `view.*` 单元，最大 477（`hover`） | **2 个超**，其余达标 |
| public 段零 hunk | 0 | 0（七次逐字节核对，18163 字节；S45j / S45k / S45l 后仍 `PUBLIC_FROZEN=PASS`，**18165 字节逐字节相同**） | **达标** |
| 渲染逐字节 | 不变 | S45j / S45k / S45l：两尺寸各 40 帧、diff 0 字节 | **达标** |
| bench 四阈 | rc=0 | rc=0，阈值文件零改动 | **达标** |
| 门测条数 | 不减 | 915 → **917**（刀 6 补 1；S45n 补 `TestEditorMsgDispatch` 1 条——**给一条此前无人覆盖的缝补覆盖**）；S45j / S45k / S45l / S45m 后 916，S45n 后 917 | **达标** |
| `session.view`（3164 行）另起一刀 | — | S45j 落：3164 → 110 行类型门面；**S45k 落：门面整个删除** | **达标** |

### 6.2 「≤1200 行 / ≤60 方法」与「public 面冻结」的张力——处置结论

这两条判据在本方案里**不可同时满足**，不是执行不到位，是判据本身互相矛盾：
「public API 逐条未变」意味着 **181 个 public 声明一条都不能删**，而
`TuiSession` 的 220 个实现方法里有 181 个正是这些 public 方法的**转发**——
`ApplyEvent` 拆分之后主类里 2598 行里，绝大部分就是这些 3–5 行的转发体
加字段声明与构造/析构装配。**转发本身就占行数**，把 590 行的方法体换成
181 行转发已经是一次极大压缩；再压到 1200 行只能靠删转发，而删转发就等于
删 public 方法，直接违反同一条判据。

**处置结论（按 AGENTS.md §5 契约纪律，如实记终值，不靠删转发凑数字）**：

1. **不删任何一个 public 转发**。冻结优先于数字。调用方（事件循环 / 启动
   装配 / 30 个 tests/tui 套件 / 基准）在零改动前提下仍编译通过——这是本
   方案最核心的验收价值，比某个行数阈值更重要。
2. **把 ≤1200 / ≤60 改读为「关注点是否真的搬走了」这一实质判据**，并以可
   复核的读数代替行数：实现体已全部离开主类，2598 行里 **181 行是转发**、
   其余是字段声明与装配；`ApplyEvent` 从 303 行单方法变成 1 行转发，路由
   顺序在 `keyroute.KeyOp` 里十行可读。
3. **「改一处不必在巨型单类里找落点」这条原始动机已达成**：开工时 58 个字段
   按刀号追加在同一文件、同一关注点散在十几处；现在 12 个自持/编排单元各有
   单一关注点，主类只剩装配与转发。
4. 若将来确需进一步压缩 2598 行，正确方向是**独立评估 public 面的收敛**
   （哪些转发其实没有外部调用者、能否整体收窄成更窄的注入面），那是一次
   **独立的 API 变更**，需要单独的方案、单独的对照与门测，不在本方案内。

#### 6.2 补记（2026-09-28，刀 10 开工前实测——**上面第 1 条的前提是错的**）

上面写「220 个方法里 181 个是转发，转发本身就占掉大半行数，故 ≤1200 不可达」。
**这句话写进文档时从没量化过。刀 10 开工前先量，结论是它错的：**

| 方法体量 | 个数 | 行数 | 其中 public | 其中 private |
|---|---:|---:|---:|---:|
| 转发级（≤5 行） | **97** | 485 | — | — |
| 薄壳（6–9 行） | 88 | 618 | — | — |
| 实体（≥10 行） | 35 | 720 | **20 个 / 387 行** | **15 个 / 333 行** |

转发是 97 个不是 181 个。更重要的是——**冻结仍然不是瓶颈**：720 行实体实现里
**333 行是 private**（可直接搬走、不留转发），另外 387 行是 public（搬方法体、
留一行转发，public 声明逐字节不动）。所以「删转发才够」这个说法不成立：
先把 private 的搬干净，public 的那批靠「搬体留转发」处理，两条路都不碰冻结。

所以上面第 2 条「实现体已全部离开主类」不成立，第 4 条「只能靠删转发」也不成立。
**订正**：不是「冻结 vs 数字」二选一，是**还没搬完**。刀 10（S45l）继续搬，
目标 2605 → ~1900 行，public 段仍逐字节零 hunk。设计与三仓对照见 §9。

**方法学教训（两条，都要记）**：

1. 判据写进文档 ≠ 判据成立。本条的错误是「凭印象给未量化的数字找了一个听起来
   合理的理由」，比没达标本身更该丢掉。
2. **量了也不算数，量法也得对**。补记先写成「35 个实体方法里 public 0 个、
   private 35 个」，那是错的：我的可见性判定正则要求方法名带 `TuiSession.`
   前缀，而**类体内的声明不带**该前缀，于是只匹配到实现段的定义、把
   `private` 段的残留值当成了答案。改正后是 20 public / 15 private。
   两次连续的错误测量都写进了文档——**测量脚本本身要有交叉验证**（拿
   `grep -n` 直接看行号对照，别只信脚本）。

### 6.3 仍挂账的

- ~~`code888.tui.session.view`（3164 行）另起一刀~~ —— **S45j 已落**（见 §8）：
  3164 行 / 146 个纯函数切成 16 个函数单元 + 1 个 seam 契约单元，本单元退成
  110 行、零实现体的类型门面。
- ~~刀 9（S45k）：消费者改用本地类型别名直指叶单元、删掉 `session.view`~~
  —— **已落**：14 个消费者各自声明 34 条别名（另有 5 个单元补 14 条此前
  白拿门面的别名、1 条常量），门面文件删除。实测 `uses` 门面本体 0 处、
  限定引用门面类型 0 处。
  **原写的验收判据 `grep -rl "code888\.tui\.session\.view" src/` 归零无法
  达成**——17 个叶单元本身就叫 `code888.tui.session.view.*`，前缀必然命中。
  改为两条可判的：① `src/code888.tui.session.view.pas` 不存在；② 全仓
  `uses` 门面本体 0 处、限定引用门面类型 0 处。两条均达标。族名保留
  `code888.tui.session.view.*`（父单元已不在，但族内自洽、只被会话族与
  2 个测试使用，命名读得通）。
- 13 个新建子单元中 `session.tree`（691 行）超 600 行目标 15%，超出部分是随代码
  一起搬走的判据域文档注释；判定为可接受（单一关注点仍然成立），未强行拆。
- `session.pas` 的 2440 行 / 215 方法与 ≤1200 / ≤60 的张力按 §6.2 结论挂着：
  冻结优先于数字，进一步压缩属独立的 API 变更评估。刀 10 续搬（见 §9）。
- **编辑器「消息」派发缝（`ApplyMsg` → `MsgEditorCb` → `keyroute.EditorDispatch`）
  目前没有生产调用者**（S45n 负例实测发现）：`TuiMsgTypeChar` /
  `TuiMsgComposerMove` 两个构造器除 `code888.tui.app` 的定义外**零生产调用点**，
  真实打字走 `KeyOp` 的 `FEditor.HandleKey`（键盘侧）。此前它既无生产调用者、
  也无门测覆盖——负例把 `taBackspace` 换成空操作时 136 条用例纹丝不动。
  **S45n 已补门测**（`TestEditorMsgDispatch`，把三条分支钉住），所以这条缝
  「一旦被用就有门测盯着」；**「它该不该被用」是产品决策**（比如要不要支持
  程序化改写输入行、外部事件注入文本），需要需求驱动，本方案内不裁决。
- **顺带查出一条别人刀留下的死 `uses`**（`tools/dead_uses.py`，S45l 收口时新写）：
  `session.pas` 的 `uses` 里有 **7 条死条目**——`code888.tui.sessiontree.view`
  之外还有 `code888.tui.session.picker`、`nextpas.core.time`、
  `nextpas.core.tui.cell` / `.modifier` / `.color` / `.borders`。逐条实测：
  `sessiontree.view` 的 26 个声明符号在 `session.pas` 里 **0 命中**，因为
  `RenderTree` 在更早的一刀里已整块搬进 `FTreeCtl.Render`；其余六条同样 0 命中。
  **与本刀无关**（HEAD 版就是这 7 条，本刀新增 0 条），故不夹带进本次提交，
  挂在这里等一次专门的 hygiene 刀清——删 `uses` 条目要重编全套件才算数，
  不能顺手改。

## 7. 风险与止损

| 风险 | 评估 | 兜底 |
|---|---|---|
| 字段搬迁漏项 | 低 | FPC 会直接报 `Identifier ... no member`（本轮已在 daemon 单元实测过这条），编译器兜底 |
| `method of object` 回调重绑（`FCopySink` / `FOnPickerDelete` / `FOnPickerRename` / `FOnPickerMove` / `FOnReviewRestore`） | **中** | 刀 4/5/6 单独成刀，逐个改指 `Self` 后再跑门 |
| 渲染字节漂移 | 中 | 门 5 抓屏 diff 逐字节比 |
| 刀 7 `ApplyEvent` 大改 | **高** | 最后做；只做「搬进子方法」，不改任何分支语义；单独提交可独立回滚 |
| 共享机器上 FPC 被 SIGTERM/OOM | — | 每套件独立 `-FU` 目录，失败先重跑再判红（本轮 `test_tree` / `test_tui_theme` 即因此重跑） |

止损线：任一刀门红就**停在那刀**，不叠加后续刀。

## 8. 刀 8 设计：`session.view` 按关注点分片（三仓对照，2026-09-28）

`code888.tui.session.view.pas` = **3164 行 / 146 个纯函数 / 31 个类型别名**，
是 TUI 层最大的文件，也是本方案唯一挂账的单元。实测扇出代价：

| 消费者 | 调用 `SessionView*` 次数 | 代价 |
|---|---:|---|
| `session.pas` | 23 | |
| `pointerctl.pas` | 22 | |
| `review.pas` | 9 | |
| `paste.pas` | 7 | |
| `statusbar.pas` | 6 | |
| `subviews.pas` | 5 | |
| `nodemodal.pas` / `pickerctl.pas` | 4 / 2 | |
| `keyroute` / `composer` / `completion` | 1 / 1 / 1 | |
| **`tree.pas` / `fold.pas`** | **0 / 0** | **零函数调用，却各自 `uses` 整个 3164 行** |
| **测试（`tests/` 全部）** | **0** | 测试只碰 5 个裸几何 helper，且只有一个文件用 |

结论很清楚：**类型仓库 + 函数仓库合居**是病根。`tree` / `fold` 为了
`TSessionResponseTree` 这一个类型别名，被迫编译整个单元。

### 8.1 三仓对照

| 维度 | codex | opencode | grok-build | 对 code888 的结论 |
|---|---|---|---|---|
| 渲染/view 层怎么分 | 按关注点，四层树（`render` 原语层 2611 行 → `Renderable` trait → 每关注点一文件）；`chatwidget/` 68 文件、**中位数几百行** | 按「层/角色」分（`routes` / `component` / `ui` / `context` / `util`），实际规则是**「谁被复用」**而非关注点 | 三层：渲染原语 `render/`（15 文件 42714 行）→ `scrollback/`（58 文件）→ view-model | **三家都是按关注点切、文件级细粒度**，与本方案同向 |
| 类型归属 | **TUI 内部不存在共享 types 层**，类型与绘制函数同文件 | 全 TUI **无 `types.ts` / `props.ts`**，props 一律就近定义在组件上方 | 同进程视图类型留在消费它的模块；`*_types` crate 只为**跨进程线格式**而开 | **三票一致**：不设共享类型仓库 |
| 共享纯函数层规模 | `render/` 2611 行；**真正纯的只有 `line_utils.rs` 76 行** | `util/` 24 个模块**最大 193 行** | `render/` 15 文件，但 `line_utils.rs` 503 行 | 共享原语层应**小到几十~百行**，不是几千行 |
| 依赖 enforced 在哪 | ❌ 无分层约束（`app.rs:850` 渲染时 `mem::replace` 触发 reflow）；真正 enforced 的是 **701 个 golden snapshot** | ❌ 渲染层直接 `sync.set("mcp", …)`；唯一单向墙是 plugin API 类型 | ✅ **crate 依赖方向编译期强制**（pager 依赖 pager-render，反向不存在）；❌ 无架构测试 | code888 的 `check-modules.sh` 就是我们的「crate 依赖方向」，靠它兜底 |
| 有没有行数政策 | ✅ `AGENTS.md:49-57`：目标 <500 LoC、>800 另开新模块——**但零 lint 零测试背书**，结果 `chat_composer.rs` **13050 行**原样躺着，AGENTS 自己把它列成「惯犯」 | ❌ 无行数 lint；且 `AGENTS.md:25` 方向相反（`Do not extract single-use helpers preemptively`） | ❌ 全仓无行数上限政策；唯一软约束是**每个文件顶一句 `//!` 职责声明** | **行数政策必须落成脚本**（code888 已有 `check-modules.sh` 模式可抄） |
| re-export 桶 | ✅ 手写显式（`status/mod.rs` **37 行**是干净样板）；全 crate glob 桶仅 13 处且集中一处 | ✅ 三行 shim（`component/prompt/frecency.tsx` = 1 行 `export * from …`），但留下 0 字节死文件 | ✅ `pub use types::*;` 转出 | 抄 codex `status/mod.rs`：**显式、不用 glob、不生成** |

**借鉴**：

1. **按关注点切、文件级细粒度**（三家共识）——`session.view` 拆成十几个
   200 行上下的单元，比「一个 3164 行」更接近三家任何一家的实际形态。
2. **类型跟着消费者走，不设共享类型仓库**（三家一致）——这是治 `tree` /
   `fold` 零调用却拉 3164 行的根。
3. **共享原语层压到几十~百行**（codex 76 行 / opencode 193 行）——5 个几何
   helper 独立成 `session.view.geom`，不混进任何关注点单元。
4. **每个文件头一句职责声明**（grok-build 全仓唯一软约束）——沿用本仓
   既有格式：头注释写清「持有什么 / 不持有什么 / 纯度」。
5. **显式手写 re-export，不用 glob、不用生成**（codex `status/mod.rs`）。

**明确拒绝**：

1. **拒绝 codex 的「只加不拆」策略**。codex `AGENTS.md:50` 原话是
   `Prefer adding new modules instead of growing existing ones`——**阻止增长，
   不是拆现存大文件**；代价是 `chat_composer.rs` 13050 行、
   `resume_picker.rs` 6911 行原样躺在仓库里，AGENTS 自己把这 5 个文件列成
   「已知惯犯」。本方案要解决的正是这个，**不学**。
2. **拒绝 opencode 的「部分拆分」**。其 `routes/session/index.tsx` 2706 行
   拆了一半（15 个工具渲染器 + 6 个 parser 留在原地），导致
   `test/cli/tui/inline-tool-wrap-snapshot.test.tsx:10-17` 必须从一个巨型模块
   里**同时 import 纯函数和 JSX**。opencode 调研结论原话：「你的 3164 行
   应该一次切干净，切一半比不切更糟（依赖方向变成两套）」。**一次切干净**。
3. **拒绝「把行数政策当成分层架构」**。codex 的 500/800 LoC 是散文、零
   enforcement，所以我们这边必须把边界落进 `check-modules.sh`。
4. **拒绝「渲染层可读可写状态」**。codex `app.rs:850-859` 在渲染函数里
   `mem::replace` 并触发 reflow；grok-build `AgentView::draw(&mut self)`
   渲染时 `self.scrollback.begin_frame()`；opencode `context/sync.tsx:560`
   把裸 setter 挂在公共面上。code888 的 reducer 方向是对的，**保留**。

**语言栈差异**（三家都给的同一条警告）：Rust 的 `mod` 私有可见性 + clippy
`disallowed_methods` + insta golden snapshot 是三件编译期/门测兜底，Pascal
都没有等价物。所以本次拆分**必须自带兜底**：(a) 依赖边走 `check-modules.sh`
；(b) 渲染等价性走真 TTY 逐字节抓屏（替代 insta）；(c) 跨单元调用边先算一遍
环路，确认无环再动。

### 8.2 切分方案（16 个函数单元 + 1 个 seam 契约单元）

跨单元调用边先算过：**`frame ↔ hover` 与 `misc ↔ frame` 两处是环**，靠把
共享坐标/跟随态下沉到 `coord` 消解；`misc → panel` 的 `ToolRowText` 归位
`panel`；`PickerPreviewRows` 原被名字里的 `Review` 误导，实为抽屉预览，归
`picker`。解环后各单元间只有单向依赖，实测 19 条族内边、无环。

落地时又发现两处环，都在**类型**这一层，一并记在这里：

- `state → hover`（要写 `THoverTarget`）而 `hover → state`（要读
  `TSessionHover`）。共享词汇必须落在双方都够得着、又不依赖任何一方的
  地方，故 `THoverTarget` 归 `seam`。
- 搬走的函数签名里有 `TSessionTheme` / `TSessionLayout` 这类门面别名。
  叶单元若 `uses session.view` 取别名，就和「`session.view` 反过来要
  `uses` 叶单元」构成环。

| 单元 | 内容 | 函数 | 落地行 |
|---|---|---:|---:|
| `session.view.geom` | 5 个几何/截断 helper（`BoxWidthX`/`CenterBox`/`BottomBox`/`ClipToWidth`/`ClipToWidthEllipsis`） | 5 | 113 |
| `session.view.coord` | 跟随态 + 首行/命中定位/滚轮锚点；持 `TNavTickCellRec`/`TNavTickCellJump` | 6 | 135 |
| `session.view.sel` | 选区判据（选区命中/行选/锚点归一） | 8 | 85 |
| `session.view.fold` | 折叠投影（FoldOptions/TreeFoldSpans/ChromeRows/FoldContains/RootReqState/LastRoot）+ 树/图构建窄口；持 `TSessionTreeSpanArray` | 8 | 155 |
| `session.view.hover` | hover 命中/高亮/鼠标；持 `TSessionClickAction` | 11 | 477 |
| `session.view.frame` | 帧装配 + 视口渲染 + 派发 + 键路映射 + 导航环 + hint 带 | 12 | 344 |
| `session.view.modal` | 对话模态绘制 + 动作派发 | 3 | 291 |
| `session.view.panel` | 工作台容器 + 切换条 + 侧栏四面板 + 补全面板 | 17 | 326 |
| `session.view.slash` | slash 菜单标记/分组/浮层/整框 | 10 | 303 |
| `session.view.review` | 复核纯函数群 | 14 | 278 |
| `session.view.picker` | `/resume` 抽屉布局/列表/预览/整框 | 4 | 208 |
| `session.view.subview` | todo / plan / subagents 子视图正文与行渲染 | 19 | 323 |
| `session.view.status` | 状态行整框/区间/文本 | 5 | 112 |
| `session.view.confirm` | 确认框七件 | 7 | 100 |
| `session.view.anim` | 动画帧/spinner/呼吸/shimmer/脏标记 | 8 | 89 |
| `session.view.image` | 图片占位/形状/mime 映射/剪贴板读图 | 9 | 109 |
| `session.view.seam` | **纯类型**：view↔session 的 27 个注入契约 + `THoverTarget`。零函数 | 0 | 101 |

合计 146 个函数、3549 行（原 3164 行单文件）。单元数 16 → 17：多了
`sel` / `image` 两个原本混在大簇里的小簇，以及新增的 `seam`。

**三条切分原则**（直接对应「方便迭代和装配」）：

1. **叶单元只说叶类型名。** 29 条门面别名（`TSessionTheme` 等）在搬走的
   函数里一律换回底层 `TTuiTheme` 并 `uses` 叶单元。Pascal 类型别名完全
   透明，调用点零改动，叶单元却不再依赖门面——刀 9 删门面才有前提。
2. **注入契约单独成单元。** 27 个 `of object` 契约原先和实现函数混在
   一起，读的人看不出「这一层到底要 session 递给它什么」。`seam` 一处
   看全装配接口：换 session 实现只动它；加新面板只往它加一条。
   三仓都没有把注入契约单独成文件，这是本仓比三家多走的一步。
3. **真类型跟着用它的单元走。** `TSessionClickAction` → hover、
   `TNavTickCellRec/Jump` → coord、`TSessionTreeSpanArray` → fold。

### 8.3 分两刀落地（每刀一个提交、每刀全套门）

- **刀 8（S45j）✅ 已落**：建 17 个单元，146 个函数体 + 5 个 helper + 31 个真
  类型全部搬出；13 个消费者**只加 `uses` 行、零调用点改动**；`session.view`
  退成**零实现的类型门面**（110 行 / 31 个类型别名 + 1 个 `THoverTarget`
  别名）。实测：17 个单元共 3549 行、`session.view` 3164 → 110；
  门测 **916 用例 0 失败**、check-modules rc=0；负例把 `geom` 的省略号宽度
  决策改坏 → `test_review_fixes` 1 失败红、还原 11 全绿；抓屏 152×36 与
  200×50 各 **40 帧逐字节相同、diff 0 字节**；bench 门 rc=0、阈值文件零改动。
- **刀 9（S45k）✅ 已落**：14 个消费者改用**本地类型别名直指叶单元**，
  `code888.tui.session.view` 整个删除。实测：34 条别名改写右半边、5 个单元补
  14 条此前白拿门面的别名、`session.tree` 补 1 条常量 `kMouseWheelLines`
  （门面转出过的最后一个非类型符号）、8 处指错位置的文档注释改准、15 处
  `uses` 死条目摘除；门面文件删除后 `uses` 门面本体 0 处、限定引用门面类型
  0 处。门：**916 用例 0 失败**、check-modules rc=0、docs-check rc=0、
  public 段 `PUBLIC_FROZEN=PASS`；**负例**把 `session.tree` 的
  `kMouseWheelLines` 从 3 改成 5 → `test_session` **135 通过 / 1 失败** = 红，
  还原 136 全绿（详见 §6.3 的判据修正与门测补强）；抓屏 152×36 与 200×50
  各 **40 帧逐字节相同、diff 0 字节**；bench 门 rc=0、阈值文件零改动。

两刀之间 `session.view` 的类型别名是唯一的过渡形态——它不违反「类型跟着
消费者走」的方向（每个消费者最终自己声明），只是刀 8 为了零调用点改动
而留的桥。刀 9 收掉它。

## 9. 刀 10 设计：帧渲染面下沉（S45l，2026-09-28）

### 9.0 起因：一处被写错、没被量过的结论

刀 7 收口时，§6.2 写下「`session.pas` 220 个方法里 181 个是 public 转发，转发本身占掉大半行数，要到 1200 行只能删转发、删转发即违反冻结判据，故 ≤1200/≤60 不可达」。

**这句话写进文档了，但从没量化过。刀 10 开工前先量，结论是它错的：**

| 方法体量 | 个数 | 行数 |
|---|---:|---:|
| 转发级（≤5 行） | 97 | 485 |
| 薄壳（6–9 行） | 88 | 618 |
| **实体（≥10 行）** | **35** | **720** |

**35 个实体方法里 public 20 个 / 387 行，private 15 个 / 333 行。** 冻结仍然
不是瓶颈：**333 行 private 可直接搬走不留转发**，387 行 public 搬方法体、留
一行转发，public 声明逐字节不动。两条路都不碰冻结。§6.2 的处置结论按实测
订正（见 §6.2 补记，含「我连着两次测错可见性」的方法学记录）。

刀 2 判「帧装配是伪切片」同样错：它量的是 `Render`（4 行）和六条回调缝，没量
回调底下的段渲染器。`RenderComposer` 39 行里在算编辑器矩形、算光标矩形、填
工作台底色、画 `❯` 提示，最后才委托内部内容——是真实现。

### 9.1 35 个实体方法按关注点分簇（本地实测：字段扇出 + 方法体量）

扇出数据：**不能**按「方法带着自己的状态走」切——`FState` 被 11 个实体方法用、
`FPointerCtl` 10 个、`FModel` 8 个、`FTheme` 8 个，只有 6 个字段（`FCopySink` /
`FKeybinds` / `FMainX` / `FOnReviewRestore` / `FReviewSessionAccept` / `FTodoSel`）
是独占的。切法必须**按关注点切、共享状态按地址借**。

可见性一栏决定切法：**private 直接搬走不留转发，public 搬方法体留一行转发**。

| 簇 | 方法（行，**private** / *public*） | 小计 | 归属 |
|---|---|---:|---|
| 导航环 | `UpdateNavRing` 33 · `PaintNavRing` 27 · `JumpToRootPos` 20（**三个全 private**） | **80** | 新单元 `session.navring`——**最干净的第一刀** ✅ S45l-1 |
| 帧段绘制面 | `RenderComposer` **32** / `RenderViewport` **29** / `RenderSide` **25** / `RenderWorkbenchFrame` **26** / `RenderHint` **13**（五个全 private）+ *`RenderConfirmBox` 22* | **147** | 新单元 `session.frame` ✅ S45l-2 |
| 帧装配面 | *`Render`* 15 / *`FrameOverlaysCb`* 18 | 33 | **留在主类**（见下方订正） |
| 编辑器派发 | `DispatchMsgToEditor` 31（private） | 31 | 并入 `keyroute` ✅ S45n |
| 流式尾部 | *`UpdateStreamingTail`* 28（public） | 28 | 新单元 `session.stream` |
| 胖转发（只碰一个控制器） | `HoverHitAt` 19 / `SelectedText` 13 / `StripHoverButton` 15 / `ApplyMouse` 12 / `ApplyMouseEffect` 10 / `ApplyHoverHighlight` 10 / `ModalSearchJump` 12 / `ConfirmReason` 12 / `AdvanceCopyHint` 11 / `NodeCopyPayload` 11 / `PasteToComposer` 10 / `TreeScrollRegion` 13 / `BuildSlashList` 12 / `SetOptimizeResult` 15 / `ToggleMermaidFold` 10 / `ApplyAction` 10 / `ScrollNowSec` 10 / `ApplyMsg` 13 / `GetRetryCountdownActive` 12 | **219** | 逐个判：能收进控制器的收进去，收不进的留 |
| 装配 | *`Create`* 88 / *`Destroy`* 22 / *`SetSnapshot`* 42（三个全 public） | 152 | **留在主类**，这是组合根该有的 |

> **帧渲染面那一行的订正（2026-09-28，S45l-2 落地时实测）**：原表把 8 个方法
> （198 行）都判给 `session.frame`，落地时按依赖方向重新核了一遍，**改成 6 个
> （147 行）**，`Render` 与 `FrameOverlaysCb` 留在主类：
>
> - `Render` 的方法体是**一次** `SessionViewFrameRender` 调用——段顺序与六条
>   回调缝全在那个纯面里。搬它只会得到一层转发，删了它又会让人以为帧顺序
>   归段渲染器管。
> - `FrameOverlaysCb` 的方法体是「模态 → `/resume` 抽屉 → 补全 → slash」
>   四路优先级**加上**「子视图 → confirm → 复核」三路无条件。搬它就得让
>   `frame` 反向 `uses` nodemodal / pickerctl / completion / subviews / review
>   五个控制器——那是把「谁盖谁」的**装配决策**塞进段渲染器，`check-modules`
>   不会红，但 `session.frame` 从此变成第二个杂物袋。
>
> 这正是 §9.2 三仓对照里 codex `AGENTS.md` 点名 `chatwidget.rs`「不要往里加
> 独立方法，保持其只做编排」那条，以及它 `app.rs` 2600 → 905 的做法：
> **装配决策留根、段绘制下沉**。原表把两者混在一行，是又一次「按方法名归堆、
> 没按依赖方向核」。

### 9.2 三仓对照（六维，只研究结构不抄 API）

| 维 | codex | opencode | grok-build | 借鉴 / 拒绝 |
|---|---|---|---|---|
| 帧渲染组织 | `Renderable` trait + 组合子（`FlexRenderable`/`ColumnRenderable`），`ChatWidget::as_renderable()` 拼装 `codex-rs/tui/src/render/renderable.rs:186,272`、`src/chatwidget/rendering.rs:9-91` | 无手写帧函数，帧由 opentui renderer 驱动；渲染面按消息部件切函数 `routes/session/index.tsx:1364-2519` | 集中入口 `AgentView::draw`（`render.rs:566`）+ 36 个子 `impl` 模块（`mod.rs:143-190`） | **借鉴**：段渲染器是可独立打开修改的零件。**拒绝** codex 的 trait 组合子——Pascal 没有 trait object 那套表达 |
| 状态持有 | `App` 60 字段 → `ChatWidget` 170 字段 → `BottomPane`（composer + `view_stack`）`src/chatwidget.rs:549-779` | 22 个 context + 23 层 Provider 嵌套 `context/sync.tsx:71`、`app.tsx:247-349` | `AgentView` 318 字段，一个巨型根持巨型子 `app/agent_view/mod.rs:737` | **借鉴** codex 的两级组合。**拒绝** grok-build 的 318 字段单根——那正是我们要解掉的东西 |
| 渲染参数传递 | 逐参数传 | props | **`AppRenderParams<'a>` 结构体注入**（`agent_view/render.rs:38-57`），注释自述「Grouped …so the next app-level render fact extends this struct instead of every `draw` call site」 | **借鉴，且直接采用**：帧渲染器要 15 个借用事实，**归一个参数记录**，将来加一个只改这一处 |
| 输入/派发 | 6 层 if 早返回链（`app/input.rs:10,179` → `chatwidget/interaction.rs:11`），有 focus 栈 `view_stack` `bottom_pane/mod.rs:229` | 声明式 `useBindings({priority})`（全仓仅 6 处）+ **模式栈** `keymap.tsx:54-99` push/pop | 显式三层 bubbling + `KeyOwner` 排序枚举（`key_owner.rs:42`）+ `ActionRegistry::lookup(key, When)` 7 变体精确上下文匹配（`actions/mod.rs:150-167`） | **借鉴** grok-build 的「每层精确上下文匹配、不用通配」（`actions/mod.rs:8-19` 明写）。**拒绝** opencode 的 23 层 Provider——那是 Solid 的实现约束 |
| 单源纪律 | 无统一声明，只有局部 doc（`chatwidget.rs:19-22`、`app/thread_routing.rs:164`） | **全仓 0 命中** | 真有：`views/modal.rs:306`「single source of truth for dispatch」、`agent_view/render.rs:257`「Single source of truth for context-sensitive shortcuts」、`turn_status.rs:38-40` | **借鉴** grok-build 的显式单源注释。本仓已在做（各单元头「持有什么/不持有什么」+ 纯度段） |
| 行数纪律 | `AGENTS.md:49-61` 目标 **<500 LoC**、超 ~800 另起模块、**无 clippy 行数 lint**（`clippy.toml` 只有 `disallowed-methods`）；且 `AGENTS.md` 点名 `chatwidget.rs`(2039)「不要往里加独立方法，保持其只做编排」，`app.rs` **已从 2600 级降到 905** | 无 | 无任何行数 lint，最大非测试文件 `views/extensions_modal.rs` 8020 行 | **最关键的一条**：codex 的 `app.rs` 从 2600 降到 905，靠的就是「根只做编排、段渲染搬出去」——**正是本刀要做的事** |

**明确拒绝的**：① 沿用我方 §6.2 那个「转发占行数所以不可达」的错误结论（未经验证的
借口，比目标本身更该丢掉）；② grok-build 的 318 字段单根 struct；③ opencode 的
23 层 Provider 嵌套；④ codex 的 trait 组合子在 Pascal 里的硬搬。

### 9.3 落地形态

**落地顺序**：先 `session.navring`（3 个方法**全 private**、80 行、零 public
影响）——它是本刀最干净的一刀，用来验证「参数记录注入 + 状态按地址借」这套
手法；手法跑通再上 `session.frame`。

**新单元 `code888.tui.session.navring`**（导航环，3 方法 / 80 行，全 private）：
注入环状态**指针** + 主题 + 模型 + 响应树**指针** + 渲染器，`TuiSession` 侧
三个方法直接删掉（private 无外部调用者）。

**新单元 `code888.tui.session.frame`**（帧渲染面，8 方法 / 198 行）：

- 构造注入**一个** `TFrameParams` 记录（照 grok-build `AppRenderParams`）：主题、
  模型、渲染器、reducer 状态**指针**、响应树**指针**、导航环、跟随锚点、视口
  **指针**、未读计数、图片像素、左树派发口，以及 4 个控制器实例
  （subview / confirm / completion / review）。全部借用不转移所有权。
- 每帧被 reducer 回写的 record（状态 / 树 / 跟随锚点 / 视口）**按指针借**——
  刀 3 已经踩过一次「按值拷 → 副本停在初值 → 整条鼠标链路静默早退」。
- 8 个段渲染方法整体搬走，`TuiSession` 留 1 行转发。`Render` 的段顺序不动，
  帧装配决策仍在主类（组合根该有的），段内绘制决策下沉。

**新单元 `code888.tui.session.navring`**（导航环，3 方法 / ~80 行）：自持无，
注入环状态**指针** + 主题 + 模型 + 响应树**指针** + 渲染器。

**并入既有单元**：`DispatchMsgToEditor` → `keyroute`；`UpdateStreamingTail` →
新建 `session.stream` 或并入 `session.input`（开工前按扇出定）。

**胖转发逐个判**：只碰一个控制器字段的，能收进控制器就收进去（控制器里成为私有
方法，`TuiSession` 留 1 行），需要 public 面的才留转发。

### 9.4 验收

- public 段逐字节零 hunk（`tools/check_public.py`）
- 门测 916 用例 0 失败，check-modules rc=0，docs-check rc=0
- 负例：改坏帧段顺序或导航环判据 ⇒ 对应门测转红
- 真 TTY 两尺寸各 40 帧逐字节相同
- bench 门 rc=0、阈值文件零改动
- `session.pas` 目标：2605 → **~1900 行**（本刀只动实体方法，胖转发分批处理）

### 9.5 刀 10 第一刀已落地：`code888.tui.session.navring`（S45l，2026-09-28）

**规模**：`session.pas` **2605 → 2575 行**（−30：80 行方法体换成 3 个一行转发，
另加 7 行字段注记 + 1 行私有声明 + 1 个 11 行私有装配方法）。新单元 **182 行**
（其中 25 行是头注释：归属 / 持有什么 / 不持有什么 / 纯度 / 借用理由 / 三仓对照）。

**注入形态**（照 grok-build `AppRenderParams<'a>`）：一个
`TNavRingParams` 记录，按帧重投影的三件状态**按地址借**（`PState`/`PTree`/
`PNav`），只读事实按值带（模型 / 渲染器 / 主题），两个窄口按方法指针
（`FRow0Block: function: Integer of object` 视口命中反查、`FDispatch` 裸 reducer
派发——`JumpToRootPos` 唯一的副作用出口）。类型别名跟着消费者走（刀 9 规则）：
本单元自带 `TSessionModel` / `TSessionRenderer` / `TSessionLayout` /
`PTSessionResponseTree` / `PTSessionNavRing` / `PTuiState` 六条本地别名。

**本轮修的坑**（都记进 Deviations）：

1. implementation 段的 `uses` 是**子句**——新私有方法写在它前面直接
   `Syntax error, "BEGIN" expected but "USES" found`。插点必须在 `uses` 之后。
2. 类体内的方法声明**不带 `TuiSession.` 前缀**（只有定义带），漏了前缀就是
   `Method identifier expected`。
3. 方法指针字段必须写 `of object`，否则
   `Incompatible types: got "<procedure variable type ... of object;Register>"`。
4. 另一个人正在改 `code888.server.daemon.pas`（204 行未提交，当前**编译不过**），
   入口二进制编不出来。隔离办法：`git archive HEAD` 出干净树 → 叠我这刀的
   两个文件 → 在干净树上编，daemon 那道坎就绕开了。**没有碰他的改动。**
   （另：这个 shell 里 `cp` 被 alias 成 `cp -i`，会交互提示并**静默跳过拷贝**——
   第一次「改后」二进制其实就是「改前」；改用 `cat src > dst` 绕过。）

**门（全部实测）**：

| 门 | 读数 |
|---|---|
| 门测 | **916 用例 0 失败**，`check_modules rc=0`（`gates/s45l/`） |
| public 段 | **18165 → 18165 字节，逐字节相同**（`check_public.py`） |
| private 段 | 10950 → 11393（+443：字段 + 私有声明 + 注记，如实增长） |
| 负例 | 把 `LNode := LTree^.RootIndex[APos]` 改成 `LNode := 0` ⇒ **2 红**（`nav jump click (D3)` / `nav alt home end (D3)`）rc=1；还原 ⇒ 136/0 绿。**NEGATIVE=PASS** |
| 真 TTY | 152×36 与 200×50 **各 40 帧，两个 diff 日志均 0 字节**（`frames/k10s1/`） |
| bench 门 | **GATE_RC=0**，0 FAIL / 1 WARN（`DiffInto.multi-dirty10` 54.07µs，紧门 86µs），**阈值文件零改动** |
| docs-check | rc=0 |

**下一刀**：`session.frame`（段渲染面）。按 §9.1 的扇出表，它要借的只读事实
比 navring 多（视口 / 跟随锚点 / 未读 / hover / 编辑器接口 / 时钟 / 选区 /
链接 span + subview 控制器实例），所以 navring 这一刀就是它的模板。落地实测
把「8 方法 / 198 行」改成「**6 方法 / 147 行**」——见 §9.6 与 §9.1 的订正。

### 9.6 刀 10 第二刀已落地：`code888.tui.session.frame`（S45m，2026-09-28）

**规模**：`session.pas` **2575 → 2499 行**（−76）；新单元 302 行（其中 28 行
头注释 + 约 100 行 interface 的类型别名与借用面记录）。

**切法按依赖方向重核过一遍，把 §9.1 的 8 个方法改成 6 个**（订正见 §9.1 末
的引用块）：`Render` 与 `FrameOverlaysCb` 留在主类——前者只是一次
`SessionViewFrameRender` 调用，后者是五个控制器的浮层优先级链，搬下去要么
只得到一层转发、要么让段渲染器反向依赖五个控制器。**装配留根、段绘制下沉**。

**注入形态**：`TFrameParams` 19 个字段，分两类，逐字段注在记录里：

- **按地址借 6 个**——`PState` / `PTree` / `PNav` 三件每帧被回写的 record，
  加 `PFollow` / `PUnseen` / `PHoverState` 三个 **`var` 出参**。后三个是这一刀
  最容易踩的坑：`SessionViewViewportRender` 的 `AFollow` / `AUnseen` / `AHover`
  三个形参是 `var`（视口渲染会回写跟随锚点与未读），按值借进去**回写就丢在
  临时副本上**，症状是「跟随不收敛 / 未读不减」而不是报错——刀 3 踩过一次同型
  坑（状态 record 按值拷），这次是同一类错误的第二个入口。
- **按值借 13 个**——主题、模型、渲染器、视口矩形、确认盒、时钟、编辑器接口、
  选区、链接 span、图片像素、子视图控制器实例，全是只读事实。

**门（全实测）**：

| 门 | 读数 |
|---|---|
| 门测 | **916 用例 0 失败**，`check_modules rc=0`（207 单元，比刀 10 第一刀 +1） |
| public 段 | **18165 → 18165 字节，逐字节相同**（`PUBLIC_FROZEN=PASS`） |
| private 段 | 11393 → 11813（+420：新字段 + 私有声明 + 22 行借用面装配） |
| 负例 N1 | `TFrameCtl.Composer` 里 `'❯'` → `'»'` ⇒ **5 失败** rc=1（slash overlay / narrow+short bands / workbench dynamic height / slash embedded not covering）；还原 136/0 绿 |
| 负例 N2 | `TFrameCtl.Side` 的 `if ALayout.Side.Width = 0 then` → `if True then` ⇒ **2 失败** rc=1（`side panels (M13 S11)` / `subagents panel (M13 S15)`）；还原 136/0 绿 |
| 真 TTY | 152×36 与 200×50 **各 40 帧，两个 diff 日志均 0 字节**（`frames/k10s2/`）；路径覆盖 26 HIT / 1 MISS（`modal_search_open`，与刀 8/9/10-1 同一基线，before 侧同样） |
| bench 门 | **GATE_RC=0**，0 FAIL / 1 WARN（`DiffInto.multi-dirty10` 54.62µs，告警线 53.75 / FAIL 线 86），**阈值文件零改动** |
| docs-check | rc=0 |

**本轮修的坑**（都记进 Deviations）：

1. **签名参数必须留在圆括号内**。写成 `procedure Foo(A; B);` 之后另起一行
   `const AParams: TFrameParams;`，FPC 会把它当成新的声明段——报
   `Function header doesn't match any method` + `Syntax error, "=" expected
   but ";" found`。正确形态是把 `AParams` 插在 `)` **之前**。
2. **字段改写表漏了裸 `FNav`**。原表只写了 `FNav.Ticks` / `.Current` /
   `.HoverTick` / `.RootStates` 四条带点规则，而 `RenderViewport` 还有一处把
   整条 `FNav` 当参数传（`…, LCells, FNav, …`）没被任何一条命中。编译器会报
   `Identifier not found`，但**报的是新单元、不是漏掉的那条规则**。已补
   `(?<![\w.])FNav\b` 规则（必须放在四条带点规则之后，否则会先把 `FNav.Ticks`
   里的 `FNav` 吃掉），并在脚本里加了一条**守卫**：搬完的每个方法体扫一遍，
   出现任何裸 `F*` 会话字段即断言失败。
3. **`TStyle` / `StyleFgBg` 不显式 `uses` 就编不过**。本仓很多单元是从
   `code888.tui.theme` 白拿这两个符号的（它在 theme 的 interface uses 里），
   新单元不白拿——显式引 `nextpas.core.tui.style`。依赖写在明面上，换 theme
   改接口时这里第一个炸，而不是整条链某个远处单元报 `Identifier not found`。
4. **改写后行宽超标**。`FState.View`（10 字符）变成 `AParams.PState^.View`
   （20 字符），`SessionViewViewportRender` 那一坨参数直接冲到 109 列。折行
   也写进脚本（带命中断言 + 「无超 90 列」守卫），否则脚本重放出来的产物
   跟交付物不一致——**交付物才是本体，脚本必须能逐字节重放它**。
5. **对照二进制的叠放脚本自己出过一次错**，而且是被自己写的断言抓住的：
   `cat "$W/head/..." > "$W/after/..."` 应当是 `$ROOT/...`，结果「改后」树里
   根本没有本刀改动。断言 `grep -q 'FFrameCtl.Viewport'` 直接红。
   这与刀 10 第一刀记的「`cp` 被 alias 成 `cp -i` 静默跳过拷贝」是同一条教训：
   **证据脚本自己出问题时，产出的「绿」比「红」更危险**。
6. **搬完要扫 `uses` 死条目**。用 `tools/dead_uses.py`（本轮新写）扫，发现本刀
   自己在 `session.pas` 里**新造了 2 条死 `uses`**：`code888.tui.session.view.confirm`
   （0/7 命中）与 `code888.tui.session.view.panel`（0/17 命中）——两者的全部
   符号都随段渲染面搬进了 `session.frame`。已摘除并重跑全套门。
   顺带记一条该工具的**已知局限**：它扫 `uses` 段文本时会连段内注释一起扫，
   所以 `code888.tui.session.picker` 被报成两条（一条真 uses、一条是注释里
   提到的单元名）——**报重不等于源码里真有重复条目**，判重仍要看 `grep -n`。

### 9.7 刀 10 第三刀已落地：`DispatchMsgToEditor` 并入 `keyroute`（S45n，2026-09-28）

**规模**：`session.pas` **2499 → 2458 行**（−41：31 行方法体 + 2 行声明，
不留转发——`DispatchMsgToEditor` 是 private、无外部调用者；另删 7 行**零调用者**
转发 `RefreshCompletion`，它的三个调用点全在搬走的方法体内，搬完即死——死代码不留）；
`session.keyroute` 596 → 654 行。

**为什么是「并入」而不是「新开单元」**（实测，本刀最关键的一条）：方法体只用
**一个**字段 `FEditor`，另外两个被它调的 `SyncComposerFromEditor` /
`RefreshCompletion` 本来就只是 `FPasteCtl.SyncComposer` 与
`FCompletionCtl.Refresh` 的一层转发——而**这三个实例 `TKeyRouteCtl` 刀 7 就
已经持有着**。所以这一步是**零新依赖、零构造参数改动、零新单元**的纯粹归位，
新开一个 `session.editor` 只会得到「转发 + 三条已经在那儿的借用」。

**更根本的理由**：它和 `keyroute` 里已有的那段是**同一个域的两半**——那边是
键盘侧（`FEditor.HandleKey` + `FPaste.SyncComposer` + `FCompletion.Refresh`，
`keyroute.pas:575-579`），这边是消息侧（打字 / 退格 / 光标移动）。落到一起
之后，「输入怎么进编辑器」在本仓**只有一个归属**，读者不必在两个单元之间找。

**负例查出的一处真覆盖缺口（本刀最有价值的产出）**：

拿 `taBackspace` 分支当负例、把 `SessionComposerDeleteBackward(FEditor)` 换成
`SessionComposerMove(FEditor, 0)`（退格变空操作）——**136 条用例纹丝不动，
NEGATIVE=FAIL**。追下去发现两层：

1. **既有退格用例走的全是键盘侧**（`Key(kcBackspace, …)` → `KeyOp` 的
   `FEditor.HandleKey`），不经过消息侧那条缝。
2. 更根本的：**生产路径上目前没有任何人在用这条消息缝**。
   `TuiMsgTypeChar` / `TuiMsgComposerMove` 两个构造器除 `code888.tui.app` 的
   定义外**零生产调用点**（只有 `tests/tui/test_app.lpr` 拿它们测纯面
   `TuiDispatchMsg`，而那条测试用的是自己现造的编辑器回调，不经 `MsgEditorCb`）。
   真实打字走 `KeyOp`。

按刀 4 / 刀 6 已两次用过的老办法（负例 FAIL ⇒ 补一条真门测），补了
`TestEditorMsgDispatch`：三条分支各钉一次，断言的是「消息进编辑器 → composer
状态同步回来」这条链本身。**这不是某个既有行为的补测，是给一条此前无人覆盖
的缝补覆盖**。补完后负例随即转红（见下表）。

**这条缝「有没有生产调用者」是另一件事**，挂 §6.3，不在本刀内解决——本刀只
保证它一旦被用就有门测盯着。

**门（全实测）**：

| 门 | 读数 |
|---|---|
| 门测 | **917 用例 0 失败**（136 → **137**，+1 = 新门测），`check_modules rc=0` |
| public 段 | **18165 → 18165 字节，逐字节相同**（`PUBLIC_FROZEN=PASS`） |
| private 段 | 11813 → 11617（−196：删掉的方法声明、实现体与零调用者转发） |
| 负例 N1 | `EditorDispatch` 里两处 `FPaste.SyncComposer;` 删空 ⇒ **14 失败** rc=1（含新门测），还原 137/0 绿 |
| 负例 N2 | `taBackspace` 的 `SessionComposerDeleteBackward(FEditor)` → `SessionComposerMove(FEditor, 0)` ⇒ **1 失败** rc=1（正是新门测），还原 137/0 绿。**补测前同一负例是 NEGATIVE=FAIL** |
| 真 TTY | 152×36 与 200×50 **各 40 帧，两个 diff 日志均 0 字节**（`frames/k10s3/`）；路径覆盖 26 HIT / 1 MISS（`modal_search_open`，与刀 8/9/10-1/10-2 同一基线、before 侧同样） |
| docs-check | rc=0 |

**本轮修的坑**（都记进 Deviations）：

1. **implementation 段的 `uses` 是子句**——新方法写在它前面直接
   `Syntax error, "BEGIN" expected but "USES" found`。**这个坑刀 10 第一刀
   已经踩过一次并写进了 §9.5，本刀又踩了一次**：写文档时读了，写脚本时没照做。
   教训升级成一条：凡是「跨刀复用的操作顺序」，脚本里必须有断言兜住，不能只靠
   文档提醒。
2. **编译与编辑并发**：`quick.sh` 还在跑 fpc 时我改了 `keyroute.pas` 的头注释，
   fpc 读到写了一半的文件，报 `Illegal character ($AA)`。**改源文件前先确认
   没有编译在读它**——这条与「fpc 日志写文件不接管道」同源：编译期任何输入
   都不能是正在变的。
3. **门测的期望值是我按直觉写的，连错三轮**。`taBackspace` 的光标语义我没查
   就写断言：第一轮以为「退到头再退格会删掉首字」，实测是**不动**（编辑器契约
   是不越界、不向前删）；第二轮又按「退格后光标在删除处」推算，实际删除处就是
   删除位。**三轮都是测试写错、不是代码错**——但每轮都要 40 秒编译才发现，
   而正确做法是先读 `IInputEditor` 的接口契约或先打一次探针。现在测试里那段
   注记写的是**实测出来的**光标语义，标明「勿凭直觉改」。
4. **负例的 sed 表达式先写错了一版**：`0,/taTypeChar:/{s/…/…/}` 的地址范围
   在**第一个** `taTypeChar:` 处结束，而目标行在其后 4 行，落在范围外 →
   `SED_NOOP`（脚本自己报了「未改到任何字节」，没静默放过）。

### 9.8 刀 10 第四刀已落地：`code888.tui.session.stream`（S45o，2026-09-28）

**规模**：`session.pas` **2458 → 2440 行**（−18）；新单元 101 行（其中 24 行头注释）。

**这一刀搬走的是整个簇，不只是那 27 行**（实测，这是本刀与前三刀最大的不同）：

| 方法 | 行 | 可见性 | 处置 |
|---|---:|---|---|
| `UpdateStreamingTail` | 27 | public | 搬进 `TStreamCtl.Tail`，留一行转发 |
| `T16Remember` | 4 | private | 与下一条**合成**一个 `TStreamCtl.Remember` |
| `GuardRemember` | 4 | private | 同上（前者只是后者的转发，两层别名） |
| `GuardStable` | 4 | private | **删**——唯一调用者 `T16HistoryStable` 是死的 |
| `T16HistoryStable` | 4 | private | **删**——全仓零调用点 |

**判死有据，不是「看着像死」**：`T16HistoryStable` 的全仓 `grep` 只有声明与注释
命中、**零调用点**，而且它自己的类体注记写着「COMPAT：t16 旧守卫别名，
**一版过渡，下一 Phase 移除，外部勿新增调用**」——本刀就是那个 Phase。删掉它
之后 `GuardStable` 只剩它一个调用者，跟着成死。脚本在删之前会断言「删完仓内
再无代码引用」，并把那条 COMPAT 注记**一并删掉**（注释指向不存在的方法，
比没注释更坏）。

**注入形态**沿用前三刀的 `AppRenderParams` 形状，但**记录只有两个字段**——
`PStream`（每帧被回写 ⇒ 按地址借）与 `FModel`（只读投影源 ⇒ 按值带）。
这不是偷懒凑形状，是**本簇真的只碰这两样东西**；刀 1 的导航环 8 字段、刀 2 的
帧段 19 字段，都是按实际扇出量出来的。形状统一，字段按需。

**本刀唯一真正的不变量**（已随代码写进注记，也是负例的靶子）：**快路径判定
必须在覆盖尾之前做**。守卫存的是旧尾长，新尾长已变时再判恒假 ⇒ 快路径永不可达。

**门（全实测）**：

| 门 | 读数 |
|---|---|
| 门测 | **917 用例 0 失败**，`check_modules rc=0` |
| public 段 | **18165 → 18165 字节，逐字节相同**（`PUBLIC_FROZEN=PASS`） |
| private 段 | 11617 → 11607 |
| 负例 | 把 `LFast := SessionStreamTailFast(...)` 挪到 `SessionStreamSetTail(...)` **之后**（即破坏上面那条不变量）⇒ **1 失败** rc=1（`tick incremental (t16)`），还原 137/0 绿。**NEGATIVE=PASS** |
| 死 `uses` | `session.pas` 仍是刀前那 7 条，**本刀新增 0 条** |
| 真 TTY | 152×36 与 200×50 **各 40 帧，两个 diff 日志均 0 字节**（`frames/k10s4/`）；路径覆盖 26 HIT / 1 MISS（`modal_search_open`，与前五刀同一基线、before 侧同样） |
| bench 门 | **GATE_RC=0**，0 FAIL / 1 WARN（`DiffInto.multi-dirty10` 59.51µs，紧门 86；实现在 `loop`/`dirty`/`render`、本刀没碰），**阈值文件零改动** |
| docs-check | rc=0 |

**本轮修的坑**（都记进 Deviations）：

1. **正则灾难性回溯**。类体声明的第一版匹配写成
   `^[ \t]*(?:function|procedure)[ \t]+NAME\b[^\n]*\n(?:[ \t]*[^\n]*\n)*?[ \t]*;`
   ——「嵌套量词 + 无锚点」，在 `re.M` 下全文件扫描**跑了两分钟没出来**（不得不
   杀掉任务）。改成逐行有界的 `(?:[^\n]*\n)*?[^;\n]*;[^
]*\n`（签名末行
   以 `;` 收尾）后瞬时完成。**教训**：匹配「可能跨行的声明」时，量词必须
   逐行有界且带一个明确的行内终止符。
2. **「先 grab 再占位」与「后面再 grab 一次」打架**：方法体在收集阶段就被换成
   `@@GONE:…@@` 占位，后面的会话侧处理若再 `grab` 同名方法必然报「找不到方法」。
   正确分工是：收集阶段换占位，会话侧阶段**只**处理声明与占位替换。
3. **只删声明会留下孤儿方法体**。零调用者的两条旧别名第一版只摘了类体声明，
   断言立刻抓到方法体还在——补上「声明 + 方法体一起删」。
4. **`TSessionSnapshot` 不从 `code888.tui.session.state` 白拿**：它在那边是经
   `code888.session.core` 传递转出的，本单元直接引真身并自己声明本地别名
   （刀 9 定的「类型跟着消费者走」），依赖写在明面上。

**下一刀**：`SetOptimizeResult`（14 行，public）逐个判归属——见下面 §9.9。

### 9.9 最后一个候选 `SetOptimizeResult`：量过之后决定**不拆**（S45o 收口）

`SetOptimizeResult` 14 行、public、`loop.services` 两个生产调用点 + 两个测试
调用点。它同时碰三个面：`FState.Composer.Optimize*`（读写 reducer 态）、
`FEditor`（整文替换）、`FCompletionCtl.ClosePanel`（关补全面板）。

**结论：不拆。** 理由不是「行数不划算」——那只是佐证，**主因是它是一个组合而
不是一个段**：

| 前四刀搬走的 | `SetOptimizeResult` |
|---|---|
| 导航环：树 → 刻度格 → 像素，**纯投影** | 读 reducer 态 |
| 帧段六段：取事实 → 调纯面 → 画，**纯绘制** | 写 reducer 态 |
| 编辑器派发三条：**纯路由**（决定走哪条） | 改编辑器内容 |
| 流式尾：**纯投影**（尾 → 增量/全量） | 关另一个控制器的面板 |

前四者各自是**一个关注点内的完整操作**；这一个把四个关注点串起来，正是
「装配留根」原则里**组合根该干的事**。把它搬进 `session.optimize`，那个单元
就必须同时依赖 reducer 态、编辑器、补全面板三样——**它不会比现在更模块化，
只是把一个组合搬到了另一个文件里**。

**行数只是佐证**：真拆的话，新单元要写约 **61** 行（头注释 20 / uses 6 /
本地别名 5 / 借用面记录 10 / class 声明 6 / 实现体 14），会话侧要多付
**24** 行（uses 3 / 字段+注 8 / 私有声明 1 / 借用面装配 7 / 构造析构 2 /
一行转发 3），省下 14 行方法体 ⇒ **净增约 71 行**。而且 public 转发仍要留在
`session.pas`（`loop` 调的就是它），「单一归属」的收益是打折的。

**顺带把 10–14 行这一档量了一遍**（四刀之后全仓只剩 4 个）：

| 方法 | 行 | 判定 |
|---|---:|---|
| `SetOptimizeResult` | 14 | 组合，留（本节） |
| `NavRingParams` | 11 | 刀 1 引入的注入点，**刻意留** |
| `ApplyMsg` | 10 | 派发装配（段顺序 + 六回调），**刻意留** |
| `Render` | 10 | 帧装配顺序，**刻意留** |

**所以刀 10 到此收口。**

**刀 10 到这里的位置**（四刀累计）：`session.pas` **2605 → 2440 行**；
**实体方法（≥10 行）从 35 个 / 720 行降到 7 个 / 117 行**，其中 **6 个是刻意留的**
装配决策与注入点（`SetSnapshot` / `FrameOverlaysCb` / `ApplyMsg` / `Render` /
`FrameParams` / `NavRingParams`），真正还能搬的只剩 `SetOptimizeResult` 一个。**≤1200 行仍不可达
——按 §6.2 补记的结论，剩下的是 200 余行 public 转发，收敛它们是一次独立的
API 变更，不在搬迁刀里做。**

---

## 10. 不做的事

- 不改 `TuiSession` public API、不改渲染字节
- 不在搬迁刀里夹带行为改动（重构与行为改动分开提交）
- 不动 `check-modules` 白名单
- 刀 8 之前不动 `session.view`（另起一刀；见 §8 的三仓对照与切分方案）—— 刀 8 已按 §8 落地
- 不把已拆出的 9 个子单元重排

---

## 11. 冻结结论（2026-09-28，会话层组合根刻意留项 + 新需求落点）

> 以下行号与体量是 S45o 落定瞬间值（`session.pas` 2605 → **2440 行**；
> 实体方法 ≥10 行从 35 个 / 720 行降到 **7 个 / 117 行**）；
> 后续 t13 系列回填使当前工作区行数回涨（2440 + 59 = 2499），属行为刀追加，
> 不改变本节「留什么、为什么留、新需求去哪」的结论。门测以各刀落定值为准
> （刀 10 收口时 917 用例 0 失败；后续 t13 增至 944，见 ROADMAP §8）。

### 11.1 刻意留根的 6 个方法（装配决策与注入点）

| # | 方法 | 落定体量 | 为何留根（一句话） |
|---|------|---------|-------------------|
| 1 | `SetSnapshot`（`session.pas:1027`，42 行） | public | 组合根的装配入口：快照到达即重投影响应树/环状态/reducer 态并分发各控制器；搬走只会得到一层转发，且装配顺序是根的决策 |
| 2 | `FrameOverlaysCb`（`session.pas:2468`，18 行） | public | 浮层优先级链（模态 → `/resume` 抽屉 → 补全 → slash → 子视图 → confirm → 复核）；搬进段渲染器会让它反向依赖五个控制器，变成第二个杂物袋 |
| 3 | `ApplyMsg`（`session.pas:2258`，13 行） | public | 派发装配（段顺序 + 六回调缝）；控制器只执行，派往哪一层由根定 |
| 4 | `Render`（`session.pas:2486`，14 行） | public | 帧装配顺序（段顺序 + 六回调缝全在纯面 `SessionViewFrameRender`）；段内绘制已下沉，顺序留根 |
| 5 | `FrameParams`（`session.pas:845`，29 行） | private 注入点 | 帧段 6 方法的借用面记录（grok-build `AppRenderParams` 形：按地址借 6 件 + 按值带 13 件）；它是装配事实的单源，不是可搬的业务 |
| 6 | `NavRingParams`（`session.pas:874`，18 行） | private 注入点 | 导航环 3 方法的借用面记录（按地址借 PState/PTree/PNav）；同上，单源留根 |

第 7 个实体 `SetOptimizeResult`（`session.pas:1493`，15 行，public）**是组合不是段**
（读 reducer 态 + 写编辑器内容 + 关补全面板，三关注点串联），搬进新单元只会把
组合换个文件放，故**不拆**（§9.9 全文）。`≤1200 行 / ≤60 方法` 不可达：
剩下的是 200 余行 public 转发，收敛它们是一次独立的 API 变更，不在搬迁刀里做。

### 11.2 新需求落点映射（需求类型 → 叶单元）

| 需求类型 | 落点叶单元 | 依据 |
|----------|------------|------|
| 左栏会话树（显示/导航/鼠标/搜索/折叠） | `code888.tui.session.tree`（S45c 刀 1） | §4 刀 1 |
| `/resume` 抽屉编排（过滤/预览/重命名/迁移/删除） | `code888.tui.session.pickerctl`（S45d 刀 2） | §4 刀 2 |
| 指针/hover/选区/滚动条/链接 | `code888.tui.session.pointerctl`（S45e 刀 3） | §4 刀 3 |
| 节点操作模态（动作栏/S43 搜索/S44 对比/载荷） | `code888.tui.session.nodemodal`（S45f 刀 4） | §9.1 订正前 §4 |
| 复核 overlay | `code888.tui.session.review`（S45g 刀 5 之一） | §9.1 订正前 §4 |
| 状态条与 `/status`（含预览文本/帧段绘制） | `code888.tui.session.statusbar`（S45g 刀 5 之一，S45h 扩面） | §9.1 订正前 §4 |
| 自动补全 | `code888.tui.session.completion`（S45g 刀 5 之一） | §9.1 订正前 §4 |
| 消息树折叠编排 | `code888.tui.session.fold`（S45h 刀 6 之一） | §9.7 前 §4 |
| 剪贴板编排（含读链 `cliptext` t13q） | `code888.tui.session.clipop` + `code888.tui.cliptext`（S45h 刀 6 之一 + t13q） | §9.7 前 §4 |
| 输入域回写（编辑器同步/清空） | `code888.tui.session.paste`（S45h 刀 6 之一 + t13o） | §9.7 前 §4 |
| S20 子视图渲染（todo/plan/subagents） | `code888.tui.session.subviews`（S45h 刀 6 之一） | §9.7 前 §4 |
| `ApplyEvent` 十段优先级键路 + 编辑器消息派发 | `code888.tui.session.keyroute`（S45i 刀 7 + S45n 并入 `EditorDispatch`） | §9.7 |
| 视图纯函数（16 关注点）+ 注入契约 | `code888.tui.session.view.*`（S45j 16 单元 + `seam`，S45k 删门面） | §8 |
| 导航环投影（树 → 刻度格 → 像素） | `code888.tui.session.navring`（S45l 刀 10 第一刀） | §9.5 |
| 帧段绘制面（视口/右栏/提示/工作台/输入区/确认盒） | `code888.tui.session.frame`（S45m 刀 10 第二刀） | §9.6 |
| 流式尾（增量快/全路径判定 + 守卫记账） | `code888.tui.session.stream`（S45o 刀 10 第四刀） | §9.8 |
| 帧装配顺序 / 浮层优先级 / 派发装配 | **留根**（`Render`/`FrameOverlaysCb`/`ApplyMsg`，见 §11.1） | — |
| 跨三关注点的组合（如 `SetOptimizeResult` 型） | **留根**，不新开单元（§9.9 判据：净增约 71 行且仍需 public 转发） | — |
