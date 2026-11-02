# focused-gate.md

> code888/tui — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)，以及决策 **D10 / D21 / D27**：

- `LaunchTui` / `Render` 单入口 / `TTuiAction` / `TTuiEffect` 表面完整（旧名 `RunTui` / `RenderSnapshot` / `TuiCommand` 仅 COMPAT，下一 Phase 移除）
- 实现入口 = cli `tui` → `LaunchTui(ttGrokNight)`（M13 S23，真终端主循环；`code888.tui.facade` 唯一对外边界）
- 渲染只消费 **只读** `SessionSnapshot`（经 runtime.GetState）
- **Agent 路径**只上送 runtime；**呈现路径**只经 `nextpas.core.tui`
- **禁止**直访 workspace / provider HTTP；**禁止**自造第二套 TUI 内核
- Phase6 面：代码高性能渲染、**完整 slash**、**会话 picker**；通用缺口 **反哺** core.tui

## 前置条件

- 编译工具链可用
- `nextpas.core.tui` 桩（或假终端后端）可用
- `session` / `runtime` 桩：`GetState`、`RunTurn*` / `Cancel`、`ListSessions`（picker）
- 无真实 PTY 依赖亦可：用虚拟帧缓冲后端
- 已读 CONTRACT（含 D27）与 ARCH §5–§7

---

## 1. 编译测试

**TC-COMPILE-001**：tui 模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.tui.*` | 成功 |

**TC-COMPILE-002**：公开符号

| 输入 | 预期 |
|------|------|
| `TTuiAction`、`TTuiEffect`、`LaunchTui`、`Render` 单入口 | 可解析；与 CONTRACT 一致 |

**TC-COMPILE-003**：`TuiEvent` 枚举成员（D27）

| 输入 | 预期 |
|------|------|
| 枚举集合 | 含 KeyPress、CommandInput、RenderState；**以及** SessionPick、CancelRequest（或 CONTRACT 等价名） |

**TC-COMPILE-004**：强制依赖 core.tui

| 输入 | 预期 |
|------|------|
| `uses` / 链接 | 存在 `nextpas.core.tui`（或项目等价门面）；缺则编译/门测失败 |

**TC-COMPILE-005**：无 workspace uses

| 输入 | 预期 |
|------|------|
| 静态检查 | 无 `code888.workspace` 业务依赖 |

---

## 2. 核心功能测试

**TC-FUNC-001**：`Render` 单入口基本绘制

| 输入 | 预期 |
|------|------|
| 含 1 条 user 文本消息的快照 | 帧缓冲/桩输出含该文本；调用 core.tui 绘制 API |

**TC-FUNC-002**：渲染 Assistant + thinking Part

| 输入 | 预期 |
|------|------|
| parts 含 thinking | 可区分展示或折叠策略稳定；不崩溃 |

**TC-FUNC-003**：状态栏反映 `AgentState`

| 输入 | 预期 |
|------|------|
| `state=Inferring` 的快照 | UI 状态区显示 Inferring（或约定文案） |

**TC-FUNC-004**：Budget 摘要展示

| 输入 | 预期 |
|------|------|
| snapshot.budget 有剩余量 | 状态区可见 token/工具剩余（格式自定） |

**TC-FUNC-005**：解析输入行 send（`TTuiAction` → `TTuiEffect`）

| 输入 | 预期 |
|------|------|
| 输入行 `"hello"` 发送 | effect 表示 run 请求（或约定名），payload 含文本 |

**TC-FUNC-006**：解析 cancel 命令

| 输入 | 预期 |
|------|------|
| `"/cancel"` | `TTuiAction` 映射 cancel；runtime 桩 `Cancel` 被调 |

**TC-FUNC-007**：`LaunchTui` 收到 quit 退出

| 输入 | 预期 |
|------|------|
| 注入 quit 命令事件 | `LaunchTui` 返回；终端恢复桩被调用 |

**TC-FUNC-008**：`RenderState` 触发重绘

| 输入 | 预期 |
|------|------|
| 推送 `RenderState` | 再次 `GetState` + `Render` 单入口；绘制次数 +1 |

**TC-FUNC-009**：逻辑根只读展示

| 输入 | 预期 |
|------|------|
| `snapshot.root` 有值 | 展示；无 chdir 调用 |

**TC-FUNC-010**：KeyPress 进入编辑缓冲

| 输入 | 预期 |
|------|------|
| 可打印字符序列 | 输入区反映内容；未发送前 runtime 不 RunTurn |

---

## 3. 边界测试

**TC-EDGE-001**：空消息轨快照

| 输入 | 预期 |
|------|------|
| `messages=[]` | 稳定空态 UI；不崩溃 |

**TC-EDGE-002**：超长单行消息

| 输入 | 预期 |
|------|------|
| 极长 text | 折行或截断策略明确；不撑爆布局不变式 |

**TC-EDGE-003**：未知斜杠命令

| 输入 | 预期 |
|------|------|
| `"/not-a-cmd"` | 友好错误提示；不上送危险 op；不崩溃 |

**TC-EDGE-004**：空 CommandInput

| 输入 | 预期 |
|------|------|
| 空字符串确认 | 忽略或提示；不调用 RunTurn |

**TC-EDGE-005**：快速连续 RenderState

| 输入 | 预期 |
|------|------|
| 连续 N 次 | 可合并绘制但最终与最新快照一致；无数据竞争写 session |

**TC-EDGE-006**：终端尺寸为 0/极小（桩）

| 输入 | 预期 |
|------|------|
| rows/cols 极小 | 降级布局或最小安全绘制；不 AV |

**TC-EDGE-007**：快照 state=Failed

| 输入 | 预期 |
|------|------|
| Failed 快照 | 错误态可见；仍可 quit |

**TC-EDGE-008**：补全输出有界（2026-09-12）

| 输入 | 预期 |
|------|------|
| 200 命中（64 槽） | 只取 64，前缀腿优先保留；无堆越界 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误

**TC-ERR-001**：runtime 上送失败

| 输入 | 预期 |
|------|------|
| runtime 桩返回错误 | UI 显示错误；会话不经 tui 直接改 messages |

**TC-ERR-002**：core.tui 绘制失败

| 输入 | 预期 |
|------|------|
| 绘制 API 返回错误 | 可降级/退出码路径明确；不吞掉导致静默死循环无说明 |

**TC-ERR-003**：GetState 失败

| 输入 | 预期 |
|------|------|
| 快照桩失败 | 错误提示；不渲染陈旧可变引用当真理 |

### 4.2 不变量

**TC-INV-001**：必须使用 core.tui

| 验证方式 | 预期 |
|----------|------|
| 调用计数 / 源审 | 所有绘制经门面；无散落 raw CSI 主路径 |

**TC-INV-002**：禁止直访 workspace

| 验证方式 | 预期 |
|----------|------|
| uses + 符号 | 无 git/worktree/permission 业务调用 |

**TC-INV-003**：快照不可变消费

| 输入 | 预期 |
|------|------|
| Render 后修改 session 桩 | 已取快照内容不受影响；无写回 API |

**TC-INV-004**：不执行 agent 语义

| 验证方式 | 预期 |
|----------|------|
| 符号表 | 无 ExecuteTool、无 provider HTTP、无 Budget 扣减函数 |

**TC-INV-005**：Cancel 不上送删树

| 输入 | 预期 |
|------|------|
| `/cancel` | 仅 Cancel 语义；无 RemoveWorktree 直达 |

**TC-INV-006**：Agent 路径不持有可写 Session（D21/D27）

| 验证方式 | 预期 |
|----------|------|
| API / 源审 | Turn 中无 `Session.messages` 写回；发令经 runtime |

**TC-INV-007**：无第二套 TUI 内核（D27）

| 验证方式 | 预期 |
|----------|------|
| 源树审查 | 无平行 term/widget 框架作为正式绘制主路径；正式绘制经 core.tui |

### 4.3 依赖

**TC-DEP-001**：core.tui 依赖存在

| 验证方式 | 预期 |
|----------|------|
| 模块图 | 与 D10 / D27 / registry 一致 |

**TC-DEP-002**：无 provider/tools 直接依赖

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 命令只到 runtime |

**TC-DEP-003**：与 server 无编译期环依赖

| 验证方式 | 预期 |
|----------|------|
| uses 图 | tui 不 uses server；server 不 uses tui |

> **L1 例外（D2，2026-10-04）**：`code888.tui.udssnap` 一处允许只读使用
> `server.udsrpc/discover/rpc/client`（L1 UDS 快照订阅客户端面，不改 server
> 行为；见 `docs/tui/CONTRACT.md` §40）。server 仍禁回指 tui，无环。
> 守卫：`scripts/check-modules.sh` `D2-TUI-SERVER-USES`（udssnap 外新增即红）。
> **D-UDS-L1 收尾（2026-10-04，§40.1）**：短连接称订阅声明、长连接称事件流；
> `launch` 经 `udssnap` 薄 helper 一次决议路径，`loop` 节流消费摘要到跟随/
> 状态面（渲染仍走本地桥），硬错置 UDS 错行禁回退。
> 门测：`test_loop` `uds wired pollfollow` + `test_session` `uds snapshot error map`。

**TC-DEP-004**：反哺边界（D27 强制）

| 验证方式 | 预期 |
|----------|------|
| 设计审查 | 通用输入/代码视图/虚拟列表缺口记入 core.tui 反哺候选，而非仅 code888 私货长期分叉 |

**TC-DEP-005**：无 nextpas.core.http 在 tui

| 验证方式 | 预期 |
|----------|------|
| uses | tui 不直连 HTTP/LLM |

---

## 5. D27 产品面与性能门

**TC-D27-001**：完整 slash 最小集可解析

| 输入 | 预期 |
|------|------|
| `/help` `/cancel` `/new` 及 load/resume/continue/compact/退出（CONTRACT 表） | 均映射为 `TuiCommand` 且上送 runtime/session 语义；未知 slash 有帮助/错误，不崩溃 |

**TC-D27-002**：会话列表 picker

| 输入 | 预期 |
|------|------|
| `ListSessions` 返回 ≥2 条 meta | picker 展示；选择触发 load/bind 命令；**不**手写扫盘绕过 session API |

**TC-D27-003**：picker 空列表

| 输入 | 预期 |
|------|------|
| 无会话 | 明确空态 UI；不假装选中 |

**TC-D27-004**：代码 Part 高性能渲染路径

| 输入 | 预期 |
|------|------|
| Snapshot 含大段 `text` 代码围栏或 code 语义 Part | 经 **core.tui** 代码/视图 API（或文档化的 code view）；主路径无逐字符慢路径作为唯一实现 |

**TC-D27-005**：长会话滚动压力（文档/桩级）

| 输入 | 预期 |
|------|------|
| N≥500 条消息假快照 | Render 可完成或可虚拟化；不 OOM 门测阈值内；失败则记 core.tui 反哺项 |

**TC-D27-006**：编辑器向输入（多行/光标）

| 输入 | 预期 |
|------|------|
| 多行编辑、光标移动（桩） | 能力落在 core.tui 输入/editor 抽象；code888 只做提交为 `RunTurnText/Message` |

**TC-D27-007**：流式刷新不解析 provider SSE

| 输入 | 预期 |
|------|------|
| Inferring 期间多次 GetState | UI 更新；tui **无** SSE/HTTP 解析代码 |

**TC-D27-008**：slash 不执行工具/git

| 输入 | 预期 |
|------|------|
| `/` 任意已实现 slash | 无 ExecuteTool、无 git 直调 |

**TC-D27-EDIT**：文件编辑器面（E-EDITOR，CONTRACT §4.2/E1）

| 输入 | 预期 |
|------|------|
| 真实文件打开 → plan 编辑 → 保存 → 重读 | 脏态机 clean→dirty→saving→clean；超帽/二进制/坏编码进不了 buffer；保存失败 buffer 不丢（`test_editor` 真实文件往返腿） |
| stale plan / 越界 / 文本失配 / 坏光标 | 四错拒绝，内容不动（`test_editor` plan 四错腿；红触发可复现） |
| 超帽/超行高亮文件 | 回落首屏行级纯文本，不升级（`test_editor` 双帽腿含边界值；`tui.Editor.*` bench 行备查） |
| 后台升级任务 job_id/path/theme/gen/lang 变化 | stale 升级丢弃（`test_editor` 五校验腿；队列 latest-wins） |
| 一期语言矩阵（diff/shell/json/yaml/toml/pascal/python + markdown 围栏） | pascal/json/toml/shell/python/yaml/diff/markdown 八语言对位 core 真引擎升级（R33 core 三引擎 + R37 core diff/markdown 两引擎 + R35/R38 app 接线；shell heredoc / python 三引号串 / yaml 块标量 / markdown 围栏跨行状态经文档域携带，diff hunk 态由 core 侧持有）；yaml **不借** TOML 引擎（错位裁决书面行在 `editor.highlight.EditorHighlighterFor`）；mermaid-quiet 无引擎留首屏；首屏与升级对同一行判键一致（`test_syntax` toml/yaml/diff/markdown 边界腿 + `test_editor` 三腿：语言矩阵接线 + heredoc/块标量/三引号跨行 + diff/markdown 词表与坐标） |
| 跨行块注释 | 首屏逐行无状态（近似）；升级在连续 clean 区间内保 `TLineState`（`test_syntax` 无状态腿 + `test_editor` 跨行块腿） |
| 指针2跳 | 本行 → CONTRACT §4.2/E1 + `docs/remediation.md` E-EDITOR 章 → `test_editor.lpr` 门测（计数见 `docs/testing.md` 的 GEN:TEST-COUNT 块） |

**TC-D27-009-S41**：折叠持久化·会话桶（S41）

| 输入 | 预期 |
|------|------|
| 折叠状态变更后重启 | 会话桶 `sessions/<ws>/<sid>/ui.json`（`{"v":1,"folds":[...]}`，`TuiTryFoldIdsFromJson` + `WriteAtomic` + 损坏自愈），resume后保持；失败静默不崩溃 |
| 指针2跳 | 本行 → TREE.md §3.4 S41独立节 + CONTRACT §26签名节（`TLoopFoldSync.Restore/Sync` + `efQuit`前最后落盘） → `test_foldpersist.lpr` 往返/容错腿 |

**TC-D27-009-S45b**：折叠持久化·工作区桶（S45b）

| 输入 | 预期 |
|------|------|
| 左树折叠键变更后重启 | 工作区桶 `tree/<key>/fold.json`（协议与S41同族，`TuiFoldSetNormalize`归一读写共用单源；首帧前经 `ITreeFoldPort.TakeTreeFoldKeys`注回一次，换绑不重注；写盘三道闸：无桶/超帽/坏载荷不落盘）；mermaid折叠为内存态不持久（见LAYOUT §7.X：resume全展开） |
| 指针2跳 | 本行 → CONTRACT §4左树段 + `docs/tui/SESSION-TREE.md` §6折叠段 → `test_sessiontree.lpr` 归一/注回腿 |

**TC-D27-013**：备忘录（M-memo，CONTRACT §39）

| 输入 | 预期 |
|------|------|
| `/memo` 开 overlay → n 新建 → 输入 → Enter；关→开 | 落盘 `<home>/memo/<key>/inbox/<id>.json` + `index.json` 台账；重开回看同一条 |
| 坏 index / 坏条目 | 自愈（重建台账 / 占位空条目），不崩溃 |
| d 删除 → Enter 确认 | 读-比-删（全文 + fnv64 hex 双符），不符拒删 |
| 空存入 | NO_REPLY 拒收，不落盘 |
| A 会话新建 → B 会话开 `/memo` | 同桶互见（归属项目，会话仅备注） |
| s 切本会话筛 → 再按 s | 只看本会话 → 看全部；无备注时给提示不切空视图 |

**TC-D27-010**：子树统计（S42）

| 输入 | 预期 |
|------|------|
| `stats` 视图 | 展示 token/消息计数，数据源于 snapshot 投影 |

**TC-D27-011**：子树搜索（S43）

| 输入 | 预期 |
|------|------|
| `/search` 输入 | `TuiSearchTree` 过滤展示，匹配高亮 |

**TC-D27-012**：对话对比（S44）

| 输入 | 预期 |
|------|------|
| `diff` 视图 | `TuiDiffSubtree` 展示工具序列 diff，纯函数可测 |

**TC-D27-014**：断点面（P3-bptui）

| 输入 | 预期 |
|------|------|
| `/breakpoint [list\|clear]` + 模态 `breakpoint@4` + 命中确认 | slash 17 命令（sgRun）；picker 候选快照派生、载荷三段显式位直通（Enter=on/Space=off，P2-52；旧二段构造器已删，P2-53）；桥本地表+推送 runtime；确认仅放行一次/阻断本次（无 Always 四层禁）；门测 `test_session breakpoint confirm render/picker flow` + `test_loop breakpoint effects via ports` |

**TC-D27-015**：断点面板（P3-panel row5）

| 输入 | 预期 |
|------|------|
| 右栏面板 + cap 预置 | Tools/Subagents 间侧栈槽；行=Id+启停位（ListNote 同形）；空表标题+`no breakpoints`；cap=False 全块 Dim 行文不变；门测 `test_session` 纯面（渲染+解析）+ `test_loop breakpoint panel pump`（真泵落 Fake：set 回填/clear 摘除/cap 灰显） |

**TC-FORK-001**：fork候选倒序/空诚实

| 输入 | 预期 |
|------|------|
| 多用户消息树开fork picker | 候选=当前树用户消息id倒序最新在前，↑↓不回绕；空树/无用户消息即空候选诚实 `no targets`，Enter静默no-op |
| 指针2跳 | 本行 → CONTRACT §26 F-series签名节（`RebuildForkCands`） → `test_session.lpr:4610` fork picker腿 |

**TC-FORK-002**：fork空槽不落盘

| 输入 | 预期 |
|------|------|
| 空槽调ForkRun | 空槽先验槽长再`ForkSessionEx`，空即False且不落盘（D-T3句，旧“空数组腿”以本句为准） |
| 指针2跳 | 本行 → CONTRACT §26 D-T3句 → `test_session.lpr:4617` 空槽腿 |

**TC-FORK-003**：fork失败留picker

| 输入 | 预期 |
|------|------|
| ForkRun失败 | fail-closed留原会话，`efStatusNote`载`ForkLastError`留picker；成功且会话id有效即`efResumeSession`跳新会话 |
| 指针2跳 | 本行 → CONTRACT §26 + remediation FH-D Err语义 → `test_session.lpr:5065-5090` 失败/成功腿 |

**TC-XDIFF-001**：xdiff 12帽剔除

| 输入 | 预期 |
|------|------|
| 跨会话picker | 候选=门面`ListSessionsRecent`近12会话剔除自身与隐藏，↑↓不回绕，Enter一次计算进result |
| 指针2跳 | 本行 → CONTRACT §36 F-series索引节（`CrossBuildAtSel`） → `test_session` `f-cross-keyroute`腿 |

**TC-XDIFF-002**：xdiff自比全零

| 输入 | 预期 |
|------|------|
| 自比/同文本会话 | 空结果 + 统计全零，不抛；结果以内层文本面为准 |
| 指针2跳 | 本行 → CONTRACT §36跨口径冻结句 → `nodemodal.pas:1080-1125` 口径段 |

**TC-XDIFF-003**：xdiff缺席空结果

| 输入 | 预期 |
|------|------|
| 他会话坏/空 | 空结果 + 统计全零，不抛；result无差异空态 `no differences` |
| 指针2跳 | 本行 → CONTRACT §26 `RebuildCrossDiff`签名行 → `test_session` cross空结果腿 |

**TC-FOLD-CRASH-001**：换绑拒写

| 输入 | 预期 |
|------|------|
| 换绑后旧会话Sync | `Restore`先于同tick `Sync`，旧会话`Sync`拒写由代码保证 |
| 指针2跳 | 本行 → TREE §3.4 S41独立节 → `test_loop` `Restore→Sync`顺序腿 |

**TC-FOLD-CRASH-002**：收缩删键

| 输入 | 预期 |
|------|------|
| 子集覆盖同桶 | 权威覆盖（禁跨桶，删键靠覆盖生效，已删键不复活；残余TOCTOU冻结） |
| 指针2跳 | 本行 → TREE §3.4双轨表 → `test_foldpersist` 收缩腿 |

**TC-FOLD-CRASH-003**：`v=2`拒

| 输入 | 预期 |
|------|------|
| `{"v":2,...}` | 显式拒 + 空恢复全展开 + WARN记因（`TFoldWarn.BadVersion`） |
| 指针2跳 | 本行 → remediation D-series T-T2目标形态 → `test_foldpersist` v拒腿 |

**TC-FOLD-CRASH-004**：兜底自愈

| 输入 | 预期 |
|------|------|
| 坏文件/超帽/丢事件 | 坏JSON/非对象/超1MiB即空恢复不崩 + WARN计数（`TooLarge/BadJson/NonObject/BadVersion`）；512截断保首静默无OverCap计数是设计内；turn边界兜底自愈 |
| 指针2跳 | 本行 → remediation D-series WARN四键句 → `test_foldpersist` 兜底腿 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 5 | P0 |
| 核心功能 | TC-FUNC | 10 | P0 |
| 边界测试 | TC-EDGE | 7 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 7 | P0 |
| 依赖约束 | TC-DEP | 5 | P1 |
| D27 产品/性能 | TC-D27 | 14 | P0/P1 |
| 模态外壳 | TC-MODAL | 9 | P0 |
| 留存窗 | TC-RET | 4 | P1 |
| **合计** | — | **64** | — |

### 覆盖对照（CONTRACT / ARCHITECTURE / D27）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 `TTuiAction` / `TTuiEffect` | TC-COMPILE-002/003, TC-FUNC-005/006/010, TC-D27-001 |
| CONTRACT §3 `LaunchTui` / `Render` 单入口 | TC-FUNC-001..004/007/008, TC-EDGE-001 |
| CONTRACT §4 Phase6 slash/picker | TC-D27-001..003 |
| CONTRACT §5 性能与反哺 | TC-D27-004..006, TC-DEP-004, TC-INV-007 |
| CONTRACT 不变量 core.tui / 禁 workspace | TC-COMPILE-004/005, TC-INV-001/002, TC-DEP-001/005 |
| CONTRACT Agent 只经 runtime | TC-INV-006, TC-DEP-002, TC-D27-007/008 |
| ARCH §4 数据流 / 时序 | TC-FUNC-008/010, TC-EDGE-005 |
| ARCH §5 邻模块 | TC-DEP-002/003, TC-FUNC-006 |
| ARCH §7 快照只读 / Cancel | TC-INV-003/005, TC-ERR-001 |
| **D10 / D16 / D21 / D27** | TC-INV-001/005/006/007, TC-D27-*, TC-DEP-004/005 |
| CONTRACT §4.1 模态可复用外壳（M13 收口） | TC-MODAL-001..009（test_modal：几何居中底锚/钳制/隐藏/命中拖拽/外框轨拇指） |
| CONTRACT §39 备忘录（M-memo） | TC-D27-013（test_memo：写读/重建/拒删/NO_REPLY/同桶互见/s 筛） |
| 可选 UX 附录（曾对照 grok-build；非依赖、非开工门槛，本门测不以其为准） | TC-D27-001..003, TC-INV-006 |

---

### 模态外壳门测（tests/tui/test_modal.lpr，M13 收口）

| 用例 | 断言 |
|------|------|
| TC-MODAL-001 geom center/bottom/cap | 盒宽钳制 56、居中 x、底锚 y、溢出需滚动、内容宽缩 1 列 |
| TC-MODAL-002 geom no scroll reclaims | 适配时无滚动，槽位 1 列还给内容 |
| TC-MODAL-003 geom empty | 空内容零视口零盒高增量 |
| TC-MODAL-004 thumb math = core | 拇指数学与 core IScrollbar 同值（零自研断言） |
| TC-MODAL-005 clamp offset | 偏移钳制 |
| TC-MODAL-006 hit zones | 轨上/拇指/轨下三区命中 |
| TC-MODAL-007 hit hidden | 无滚动时命中隐藏 |
| TC-MODAL-008 render hidden | 无滚动时不渲染轨 |
| TC-MODAL-009 render visible track+thumb | 有滚动时轨 │ + 拇指 █ 前景式 |

> **R720 开仓失败文案单源（2026-10-15）**：`test_loop` 86→87（+1 `open-failed single-source`：纯面全串钉住；首跑即绿；wire 零变）。
>
> **R721 非仓文案单源（2026-10-15）**：`test_loop` 87→88（+1 `cell-notgit single-source`：纯面全串钉住；wire 零变）。
>
> **R722 复核 diff 失败文案单源（2026-10-15）**：`test_loop` 88→89（+1 `review-difffailed single-source`：纯面全串钉住；wire 零变）。
>
> **R724 复核非仓裸文案单源（2026-10-15）**：`test_loop` 89→90（+1 `review-notgit single-source`：纯面全串钉住；wire 零变）。
>
> **R725 hook 抛错前缀单源（2026-10-15）**：`test_loop` 90→91（+1 `review-hookthrow single-source`：纯面全串钉住；wire 零变）。
>
> **R729 会话接受前缀单源（2026-10-15）**：`test_loop` 91→92（+1 `review-sessionaccepted single-source`：纯面全串钉住；wire 零变）。
>
> **R730 恢复失败前缀单源（2026-10-15）**：`test_loop` 92→93（+1 `review-restorefailed single-source`：纯面全串钉住；wire 零变）。
>
> **R731 工作区不可用态单源（2026-10-15）**：`test_loop` 93→94（+1 `cell-unavailable single-source`：纯面全串钉住；wire 零变）。
>
> **R732 工作区余三字面单源（2026-10-15）**：`test_loop` 94→95（+1 `cell-workspace-states single-source`：三纯面全串钉住；wire 零变）。
>
> **R750 端口查询四字面单源（2026-10-15）**：`test_loop` 95→96（+1 `port-diffquery-texts single-source`：四纯面全串钉住；wire 零变）。
>
> **R757 销毁等待文案单源（2026-10-15）**：`test_loop` 96→97（+1 `bridge-destroy-join single-source`：纯面全串钉住；wire 零变）。
>
> **R756 复核判据补环（2026-10-15）**：`test_loop` 96→96（同腿判据补环：`kReviewNotGitText` 三处同红；wire 零变）。
>
> **口径注记**：合计 64 = 本门测**规范用例数**（设计态 50 + 模态外壳 9 + 留存窗 TC-RET 4（M-P2S）+ 断点面板 TC-D27-015 1（P3-panel row5；表行 TC-D27 13→14）；分类行加总 5+10+7+3+7+5+14+9+4=64 自洽；“59”为 M-P2S/面板落地前计数，本轮纠正）；实现态执行 = `make test-tui` 30 个二进制套件（另 `layout_rect_probe` 仅编译不执行 + `fork_picker_probe` 仅编译（执行经 `check-tui-pty` 由 `fork-picker-open.yaml` + `cross-diff-open.yaml` 真跑），lane 共 32；含 `test_modal 15`、`test_tui_theme 86`、`test_input 15`、`test_terminal 15`（R97：两套件由 `Suite.Test` 归一为 `T.Test` 单框架，全仓 `T.Test(` 注册 2920→2950；行为零变）；2026-10-15 实跑 30 套件全绿（0 失败 0 跳过；含 `test_loop 86`、`test_session 227`、`test_scrollback 45`，见 round-62-verify.log；2026-10-15 长间隔复跑 tui `test_session` 227/0/0（R85 round-85-verify.log；注：`build/bin/test_session` 与 session 域套件同名，R85 以 `test_session_dom` 区分重编复核 domain 191/0/0；Makefile lane 无此碰撞（tui 侧编为 `test_tui_session`，见 Makefile:265，R96 复核）。两者不混算；套件/条目全量数唯一权威 = ROADMAP §8（design-conventions §6.3）。
>
> **R836 结构调整（2026-10-17，合流树）**：原内嵌于 `$(BIN_DIR)/test_layout` 文件目标配方的 27 个嵌套套件提升为显式文件规则 + 汇总目标 `test-tui-nested`（`test-tui` 直接依赖）——修复「暖缓存下文件目标不重建 → 嵌套整段跳过」的覆盖面不稳定；同步修复 `.PHONY` 续行缺陷（原第 66 行 tab 开头且上一行无 `\`，被 make 判为 .PHONY 的 recipe 而失效，涉及 `test-tui`/`test`/`test-full`/`release-check`/`install`/`package` 等名）。现 `make test-tui` 每次确定性执行 **31 个二进制套件**（4 lane + 27 嵌套；`layout_rect_probe`/`fork_picker_probe`/`editor_probe` 仅编译，前二者经 `check-tui-pty` 真跑）。2026-10-17 合流树实跑 **31 套件 1012/0/0**（0 失败 0 跳过，2:08 total；`test_loop` 103、`test_tui_session` 234、`test_tui_theme` 86、`test_scrollback` 45、`test_sessiontree` 46、`test_tui_mermaid` 39、`test_app` 31、`test_editor` 29、`test_tree` 29、`test_foldpersist` 29；见 round-836-tui-31.log）。
>
> **R836 有界退出与 harness 预算（2026-10-17）**：`smoke_tui.py` 的 `run_tui` 退出预算原先结构性地短于产品自身收敛窗口（idle 3s + 2s + 2s ≈ 7s，而 bridge Destroy 10s join 与状态命令 10s 超时可先后发生）⇒ 正常退出但仍在收尾的进程会被 harness 自己 SIGKILL 并报「did not exit on /quit」。修正：`_EXIT_BUDGET_S=22.0`（10s join + 10s 状态命令 + 余量）+ `_PROBE_WAIT_S=2.0`，并把固定睡眠改为 `_await_exit`（`waitpid` 轮询**同时持续排空 PTY**——不读走输出可能把产品堵在 `write`，即 harness 自造挂起）；外层 CI timeout ≥340s（docstring）。产品侧同根因缺陷同步收口：`TStatusCmdRunner.Destroy` 无上限 join → `Shutdown(kStatusDetachJoinMs=500ms)` 有界收尾 + 让渡记因（见 tui CONTRACT §47.63），新 e2e `e2e/status_quit_bounded.py`（A 控制 td=0.01s 无记因；B 在飞 td=0.51s 记因在场，修复前 8.70s）+ `test_statusproc` 26/0/0。
>
> **R836 相位谓词同步与输入→节拍同步（2026-10-17）**：另两起全量门假红（`FAIL(round8.3)` ctrl+left 词移，round-836-release-check-accept.log；`FAIL(round8.4b)` alt+down 根导航，round-836-smoke3.log）分诊为两类根因、双面收敛：(a) harness 侧——round8.3 退出相位在词移注入后立即断言，框线屏幕未落定即判「did not work」（断言早于产品收敛）；round8.4b 固定时长相位在全量门负载下 paste/Enter 竞态（5 根对话四标记丢失）且退出门匹配到中途帧；修正为状态谓词门控（`_boxed()`/`_tail_settled()`/`_composer_has()`；8.4b 长对话表提到模块级复用——原函数内定义致模块级调用 `AttributeError`）；(b) 产品侧——输入事件分派后主循环下一轮 poll 超时仍按空闲档（`CODE888_TUI_TICK_IDLE_MS=2000`）计算，滚动流/新 turn 首帧空等一拍（实测 Enter→对话框上屏 2.0s、中途零字节）；修正 `SyncTickCadence` + `ArmTurnKick`（`CODE888_TUI_TURN_KICK_MS=2000` 窗内按 `CODE888_TUI_TICK_STREAM_MS=16` 排拍），`test_loop` 103→105（见 tui CONTRACT §47.64）。复验证据：standalone `FULL=1 smoke-tui` SMOKE OK（269s，round-836-smoke-tui-accept2.log）；84bl（80 spinner，端点 loadavg 12.4→99.5）5 轮 0 红 / 84bh 2 轮 0 红（round-836-84bl.log / round-836-84bh.log）；真终端探针 REALTERM-PROBE PASS（round-836-realterm-probe.log；`tui_menu_shift.py` 反证菜单位移假说）；全量门 `FULL=1 make release-check` **RC=0**（round-836-release-check-accept2.log：67 套件 3204/0/6 + 发布门 §1–§7）。
>

本文件作为 tui 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段；D27 产品面可与 Phase 6 实现同步达标（建议 P6a→P6b，见[归档 UX 附录](../../archive/tui/DESIGN-FROM-GROK.md) §5）。
