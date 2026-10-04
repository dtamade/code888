# session CONTRACT.md

> code888/session — 会话契约（Phase 0）  
> 决策 **D19 / D21**（[`../design-conventions.md`](../design-conventions.md)）。  
> 可选灵感：[`../reference-codebases.md`](../reference-codebases.md) §3.1（非依赖）。

## 1. 模块职责

维护消息轨、绑定关系、Budget 计数、快照接口，以及**会话持久化 / resume** 的域内契约（布局见 §6）。

运行时状态机在 `runtime`：**Turn 期间由 runtime 持有并调用本模块**（D21）。  
本模块拥有 Session **类型、Event 追加、落盘与 Load/List**；不直接 chdir、不操作 git。

## 2. 公开类型

```pascal
type TSession = class          // 实现为 class（非 record，早期契约笔误）
  id      : string
  messages : array of Message     // 历史追加为主；可由 events 重建
  context  : Context
  budget   : Budget
  permissions : Permissions
  events   : EventQueue
  state    : AgentState
  compact  : Compactor            // 压缩策略入口
end;

type SessionSnapshot = record
  // 只读快照，用于 TUI/UI
  id        : string
  messages  : array of Message
  budget    : Budget
  state     : AgentState
  root      : Path              // 逻辑根
  retryNote     : string        // K83：重试瞬态提示（''=无；快照派生态）
  retryRemainMs : Int64         // K88：倒计时窗口长度（设置时值；UI 自持衰减）
end;

type ProjectResolution = record   // K90：多根模型两级身份（docs/plans/multi-root-migration.md）
  projectKey   : string           // git 仓身份键（''=全局桶——非 git 目录）
  directoryKey : string           // 物理根键（=EncodeWorkspaceKey 语义，恒有值）
  identityRoot : string           // K95：项目身份根物理路径（worktree 归一主仓；''=未命中）
end;

function ResolveProjectKeys(AMgr: IGitManager; ARoot: Path): ProjectResolution;
// K90：ARoot 起 git 发现命中仓根 → projectKey=Encode(仓根)；
// 未命中/空根/AMgr=nil → 全局桶。AMgr 注入式。
// K95：linked worktree 经 common-dir 归一到主仓根（identityRoot）。
// B1 真 submodule 独立键：ARoot/.git 为非 worktrees gitfile（含 modules/ 有效目标）
// → 不并入目标仓，自成项目（projectKey/identityRoot 取 ARoot 自身；悬空 gitfile
// 仍按 K90 回全局桶）。对照（§0.3）：opencode 主锚（project=git 仓粒度）；
// codex 无身份归一概念；grok-build 无键控证据——见 ROADMAP §8 K95/K98。
// D2 gitfile 单源：`ParseGitfileTarget(AGitFile → ADir, AExists)` 为三判据唯一源
// （`WorktreeIdentityRoot` / `GitfileTargetExists` / `IsIndependentGitfileDir` 均委托；
// 悬空 gitfile 一律全局桶，不猜测）。
// D5 多根收尾四裁决（冻结）：
// ① 全局桶共享——多无 git 目录共享 `ID.global`（`projectKey=''`）互相可见，
//    按目录再隔离为未来选项（需聚合键升级，另立项）；② 主从标注——picker 内
//    主仓/worktree 主从标注为需求驱动开关，默认无标注，双向互见已由
//    IdentityRoot 归一保证；③ 聚合帽——跨根聚合每桶 32 → 合并帽 32，
//    先滤后帽（实现见 tui 桥 ListRecent，语义在此冻结）；④ 跨项目 move 拒绝——
//    见 session-migration CONTRACT §3.12。

type ProjectRegistry = class       // K91：目录登记表（构建后只读=线程安全）
  constructor Create(AMgr: IGitManager; ARoots: array of string)
  function Contains(projectKey, directoryKey: string): Boolean   // move 守卫依据
  function ListDirectories(projectKey: string): array of string  // picker 数据源
  function ProjectKeys: array of string                          // 首见序；''=全局桶
end;

// K91 meta 扩展：`SessionMeta.ProjectId` 字段（Pascal 侧驼峰；JSON 键 `project_id`，
// 写侧恒带；读侧宽容旧档无键 → 空）
// TSession.SetProjectId(v)：懒回填出口——幂等同值零写；K87 锁内变更+SaveMeta
```

## 3. 不变量

1. 历史追加为主；压缩是显式 Meta 动作  
2. 一个 Session 至多绑定一个 active worktree  
3. 快照 `SnapshotOf()` 必须是 immutable  
4. Budget 必须支持取消时原子释放资源  
5. **持久化权威日志为 `events.jsonl`**（D7 / D19）；resume 以重放 Event 为主，Message 轨可派生  
6. **会话目录按 workspace 逻辑根分桶**，不按易变进程 cwd 分桶（D15 / D19）  
7. Cancel Agent ≠ 删除会话目录；归档/删除为显式操作（对齐 D16 精神）  
8. **resume 固化 sandbox/profile（2026-08-14 登记 → 2026-08-16 深化落定 M7×D19 刀 4 → 显式拒绝面落地 刀 7）**：会话执行上下文（权限档位 `sandbox_profile` + 沙箱档位 `sandbox_mode`）写入 D19 会话 meta（§6.2 候选字段落定；events 无此事件流，meta 为唯一记录面，键缺失=无记录）。resume 装配时**对比**记录 vs 当前 config：不一致 → **显式告知**（状态条/cli 报告，含双值，不静默）；**显式请求**（`--profile`/`--sandbox` 覆写旗标，cli analyze，2026-08-16 落地）与记录不一致 → **报错拒绝**（退出码 1，`error: exec context mismatch: requested <req> but session <id> recorded <rec>` 双值 + hint；拒绝不改写记录；对照 grok `resume.rs` identity validation：requested/source 双值错误）。拒绝面语义（刀 7 定稿）：**部分显式声明**——仅校验/装配用户显式请求的旗标维度，omit 维度跟随会话记录（对齐 grok persona 仅显式请求校验）；**语义归一化**——记录 `''`（未配置）≡ `none`（沙箱）、`''` ≡ `unspecified`（档位），词面不同但执行身份等价不误拒；无记录会话 → 首个显式请求即建立首创身份（不校验）；显式沙箱档位经 runtime `SetSandboxMode` 真实注入（显式声明=真实装配），`--sandbox bwrap` 无 bubblewrap 环境 fail-closed 退出 3（同 config 前置校验）。继承语义：记录仅作基准，装配以 config 为准并刷新记录（config 变更 = 用户全局意图；无显式旗标时每次 analyze 刷新记录为当前 config 值）。  
9. 任何层改动必须先读此 CONTRACT  

## 4. 错误契约

- `BudgetExhausted` 必须包含剩余 token 和工具数  
- `SessionOpFailed` 必须包含恢复建议  
- `SessionNotFound` / `SessionCorrupt`：resume 找不到或 JSONL 无法解析时，须可区分  
- `MoveSession` 改名后重键失败 fail-closed（B27）：`LoadSession` 抛错（含 `ESessionCorrupt`）→ 回滚改名并返 `False`，源桶零损伤，不向调用方逃逸；仅审计记账（`RecordMoved`）失败维持 `True`（搬迁本身已完成）。门测 `B27 corrupt move rolls back` 锁定  

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT  
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑  
- 核心能力若在 nextpas.core 更合适，必须反哺  
- 改磁盘布局：同步 D19、`reference-codebases.md` §3.1.3、本 §6  

## 6. 持久化布局（D19 冻结）

### 6.1 家目录

| 项 | 值 |
|----|-----|
| 默认根 | `~/.code888/` |
| 覆盖 | 环境变量 `CODE888_HOME`（若设则替代 `~/.code888`） |
| 会话根 | `$CODE888_HOME/sessions/`（未设 env 时即 `~/.code888/sessions/`） |

**不**使用 `~/.grok` / `~/.codex` 写生产数据。

### 6.2 分桶与路径

```text
$CODE888_HOME/sessions/<workspace-key>/<session-id>/
  meta.json                 # 索引：标题、时间、模型、逻辑根、parent、计数
                            # ★ 可重建缓存（2026-08-14 声明）：派生字段损坏允许丢弃；权威 = events.jsonl 重放
                            # ★ worktree 绑定字段（2026-08-14 增补）：托管 id / 相对 worktree 路径 / base_ref
                            #   ——会话→托管树映射可持久化恢复（对照 grok/opencode 会话×workspace 绑定恢复）
                            # ★ 摘要只读字段（2026-09-26 增补）：last_user_text（末条 user 文本，UTF-8
                            #   安全截断 288 字节）/ rounds（user 轮数，一条 user 消息一轮）
                            #   ——派生点唯一 = SnapshotMetaLocked（锁内消息轨）；列表侧零 IO 取用
                            #   （对照 grok-build SessionPickerEntry.lastTurnSummary/numMessages 义）；
                            #   旧档缺键 → '' / -1（未供给），会话下次写入即自动补齐
  events.jsonl              # ★ resume 权威：protocol Event 追加流
  messages.jsonl            # 可选缓存：派生 Message 轨（可重建则允许缺省）
  bindings.json             # worktree / 逻辑根绑定快照（服从 D14–D16）
  subagents/                # 可选：子会话目录（isolation 默认 none，D12）
  # 后相（未冻结文件名，禁止 Phase 0 当成必选）：
  #   plan.json, rewind_points.jsonl, signals.json, feedback.jsonl, …
  # 恢复元数据候选（2026-08-14 对照登记；若实现须可派生或可丢弃，不改单一真源）：
  #   ★ parent_session_id（fork 父）——2026-08-17 落定（刀 18）：meta 键，fork 时写
  #     父会话 id；非 fork 会话缺键 → 空；events 复制保留原 id/ts 可审计，parent 键溯源
  #   session_kind（main/subagent）、worktree_label、agent_name（未落定）
  # ★ sandbox_profile / sandbox_mode（2026-08-16 落定，M7×D19 刀 4）：
  #   执行上下文固化（权限档位/沙箱档位字符串名）；meta 键，events 无事件流；
  #   装配点 RecordExecContext 刷新；Load 读回；键缺失=无记录（不校验不打扰）
  # ★ provider_name（2026-09-10 落定，B188）：生效供应商规范名（`CanonicalProviderName`
  #   别名折叠后）；meta 键，events 无事件流；装配点 RecordProvider 刷新（变化才落盘）；
  #   Load 读回；键缺失=无记录（omit 继承时视为空→缺省 fake）；cli analyze 漂移对比数据源；
  #   TUI NewBound 同源记录（B193：生效名取 `ConfiguredProviderName`，warn-and-adopt +
  #   状态条 drift note，不拒绑）
```

| 段 | 含义 |
|----|------|
| `workspace-key` | 由 **Workspace 逻辑根** 稳定编码（路径规范化 + 百分号编码或短哈希；实现二选一须在实现期写死一种） |
| `session-id` | 新建会话唯一 id（建议 UUIDv7 或等价可排序 id） |

**对照**：

| | grok-build | codex | **code888（D19）** |
|--|------------|-------|---------------------|
| 家目录 | `~/.grok` | `~/.codex` | **`~/.code888` + `CODE888_HOME`** |
| 分桶 | encoded-cwd | 日期 YYYY/MM/DD | **workspace 逻辑根 key** |
| 形态 | 每会话一目录、多文件 | 单文件 rollout | **每会话一目录** |
| 权威日志 | `updates.jsonl` | 混合 RolloutItem | **`events.jsonl`（Event）** |

> **显式拒绝 SQLite 家目录**（2026-08-14 登记）：D19 走「events.jsonl 单一 Event 真源 + meta 可重建缓存」；
> 不引入 SQLite 复杂度（opencode 家目录 SQLite 模型；本仓以 append-only jsonl + 纯函数重放保持零依赖、可审计）。
> 外置索引同样禁 SQLite：`sessions/<workspace-key>/index.json`（K6.3 派生缓存，可删可重建）。

### 6.2.1 会话列表外置索引（K6.3）

- 位置：`sessions/<workspace-key>/index.json`（`{version:1, entries:[<meta.json 同形>]}`；单源 `code888.session.index`）。
- 真源不动：`meta.json` 仍唯一真相；索引为派生缓存（可删、可重建；旧档无索引自动重建）。
- 增量：`SessionIndexUpdate` 单 peek 单 upsert；读侧缺失/版本错/损坏即 `SessionIndexRebuild`（`ListSessions` 真源 + 回写）。
- 实测（500 会话本机）：直接扫 321ms/20 轮 vs 索引 310ms/20 轮——同量级（索引当前为“正确性 + 外置派生 + 损坏自愈”件，`index.json` 单 JSON 整读整写，解析开销与逐 meta 同源；10 万行 <16ms 级定位列后继：真分页/mmap/增量 diff，不改真源）。

### 6.3 持久化 API 边界（已实现）

```pascal
// TSession 方法（code888.session.core.pas:205-242；历史文档曾误写成自由过程）
procedure TSession.AppendEvent(const Ev: TEvent);   // 锁内零IO仅内存入队+WAL行装配，锁外 FlushPendingOutside 批量刷盘
procedure TSession.RecordMessage(const Msg: TMessage; const ASource: string); // 原子：消息轨 + message_appended
procedure TSession.SaveMeta;                       // meta.json 经 core.json 编解码
function  TSession.SnapshotOf(const StateName: string): TSessionSnapshot;  // 深拷贝
// 自由函数（Load/List/Fork 等）
function  LoadSession(home, workspaceKey, sessionId): TSession;
function  LoadSessionById(home, sessionId): TSession;  // 跨 workspace 扫描（CLI -r）
function  ListSessions(home, workspaceKey): TSessionMetaArray; // updated_at 降序
function  FindRecentSessionId(home, workspaceKey): string;
function  SessionExists(home, workspaceKey, sessionId): Boolean;
function  OpenOrCreateSession(home, root, sessionId): TSession; // D23 -s；空 id → NewSessionId
function  ForkSession(home, sourceId, beforeMessageId): TSession; // 刀 18：物理复制父历史到分支点（含）为新会话；parent_session_id 溯源
function  NewSessionId: string;       // s-YYYYMMDDTHHMMSS-<tick>
function  ListSessionsRecent(home, workspaceKey, limit): TSessionMetaArray;
function  TryPeekSessionMeta(...): Boolean; // 只读 meta，不重放 events
function  SessionEventCursorFind(const AHome, AWorkspaceKey, ASessionId, AMessageId: string): Integer; // 只读 cursor（R3 L1a）：message id 所在磁盘物理行 1-based（含空白行，与 ForkSession Keep 同口径）；0=未找到/坏参/缺文件/读错（不抛，严格语义走 Fork/Load 抛错路径）
```

- **Append-only 经 `FlushPendingOutside` 锁外批量刷盘**：`AppendEvent` 锁内仅序号分配+`AssembleWALLine`+内存入队+`FPendingLines`入队+`FMetaDirty`（零IO）；锁外 steal→单次批量 Write→按 `EventSyncBatch` 攒批 Sync（`FlushPersist`/`DisablePersist`/`Terminate`/meta 路径强制 Sync，对标 grok durable append）；失败整批回队下次重试，一律转 `ESessionOpFailed`+recovery（`ECore`/`ENextPasError`/foreign 全路径回队，资源异常路径完整）
- **禁止**就地改写历史行；压缩 = `meta_compacted` Event（D7）
- **Compact 存活 Load**：`RebuildMessagesFromEvents` 遇 `meta_compacted` 按 payload `kept` **截断消息轨后缀**；jsonl 全量保留；**多轮 compact + 压缩后续写** 链式 fold
- **内存窗口 `SessionMemCap=2000` 按快照截断（`TrimEventsLocked`）**：`EventCount`/`GetEvent` 仅内存窗口（最新 2000 事件），**不等于历史总数**；`SnapshotOf.EventCount` 为 WAL 全量（=`FEventTotal`，与 `SnapshotMetaLocked` 同口径）；全量序号 `FEventTotal` 恒增，`meta.event_count`=`FEventTotal`、`NextId`/`FSeq` 均以它为源；`LoadEventsFromDisk` 增量游标（`FLoadedLines`/`FLoadedSize`，收缩重置）+落盘后同口径截窗，`FEventTotal`/`FSeq` 仍诚实；截窗会话历史完整性以 WAL（`events.jsonl` 全量）为准，导出经 WAL 回放无损（见 §6.3.3）
- **AppendEvent / RecordMessage 锁外刷盘顺带刷 meta**：锁内 `SnapshotMetaLocked` 取样（`UpdatedAt` 临界区内），锁外 `WriteAtomic` 落盘；`event_count`=全量总数（不随窗口缩水）/`message_count`/`updated_at`/`title` 与 List/FindRecent/`-c` 一致
- **meta.json 与 fork 拷贝原子写（K1）**：`SaveMeta` / `RenameSession` / fork `events.jsonl` 全量拷贝一律经 `nextpas.core.fs.WriteAtomic`（临时文件 + rename）；崩溃不断半写，失败抛 `ESessionOpFailed` 且旧文件仍可解析；`events.jsonl` 追加语义不动（append + 批量 Sync）；**已知局限**：`WriteAtomic` 不 fsync 父目录——掉电极端下目录项可能丢失，该面无 core 门面可用时登记为 defer，不列本轮  
- **Title seed**：`Title` 空时首条 user 文本（≤72）写入；人工 Title 不覆盖（对标 grok `generated_title_if_absent`）  
- **摘要只读字段（`last_user_text` / `rounds`）**：`SnapshotMetaLocked` 锁内从消息轨派生——`rounds` = user 消息计数（一条 user 记一轮），`last_user_text` = 末条带 `pkText` 的 user 文本（UTF-8 安全截断 288 字节；纯工具轮无文本则上溯到上一条有文本的 user）。**写侧唯一派生点**、随既有 meta 落盘（`FlushPendingOutside` / `SaveMeta`），读侧 `ListSessions`/`ListSessionsRecent`/`ListRecent` 零 IO 同值，**不重放 events**。口径与 `message_count` 同为内存消息轨（2000 窗）。旧档缺键读侧得 `''` / `-1`（未供给），调用方据此省去对应段，不编造  
- **id 安全**：拒空、`/` `\`、`..`、控制字符（路径穿越）；合法字符集含 `:` 等跨平台保留字符——id 由 `NewSessionId` 生成（`s-…` 形），手工 `-s` 指定 exotic id 在 Windows 上可能不可建文件，调用方自负  
- **Load 后 FSeq**：`FSeq := FEventTotal`（全量序号，不随 2000 窗口缩水），避免 NextId 与历史碰撞  
- **LoadSessionById**：同 id 多 workspace-key 时取 `updated_at` **最新**桶  
- **BudgetCommitReserved** → 可选 `budget_updated` Event（用量可观测）  
- **Terminate** → `session_state` Terminated + Load 恢复 life  
- **增量重放预研（2026-08-14 登记，P2）**：`LoadEventsSince(home, workspaceKey, id, afterSeq)` / `ApplyEventsSince(session, events)` —— 按 `afterSeq` 追尾重放，供多连接追尾（server S13 已有 reload 判定）与 resume 用量回放复用；**接口形状预留、不排期**（避免 server 侧重造）  
- **Bind/UnbindWorktree** → `workspace_changed` Event；Load `ApplyBindFromEvents` 恢复绑定  
- **Hidden**：meta.`hidden`；`ListSessions`/`FindRecent` 默认过滤（对标 grok `is_hidden`）  
- **ForkSession（刀 18）**：物理复制父 `events.jsonl` 到分支点（含）为新会话；事件保留原 id/ts（可审计）；新会话内存状态经 `LoadSessionById` 重载——events 单一真源重建，与 Load 路径一致；同父 WKey 桶（父实际 workspace key）；分支点缺失 → `ESessionOpFailed`；源轨含非许可 kind（未知相位）→ `ESessionOpFailed`（白名单 `IsForkAdmittedKind` = 已知相位谓词，未知 kind 不默许携带）
- **DeleteSession**：硬删会话目录（不碰 worktree 物理树）  
- **CountEventLinesOnDisk**：磁盘非空行探针；**DiskHasMoreEvents 按全量语义**：优先 `meta.event_count`（=`FEventTotal`）>`ALoaded`，meta 缺失/损坏才回退行数探针；`ALoaded` 应传全量口径（meta/`FEventTotal`/WAL 行数），**禁传内存窗口 `EventCount` 作总数比较**（截窗会话会误判历史完整性）
- **只读 cursor（R3 L1a，`code888.session.cursor`）**：`SessionEventCursorFind` 仅 `ReadFileLines` + `TryEventFromJSON` + payload `id` 比对，零写盘（不截盘、不愈合 torn-tail）；返回命中行的磁盘物理行号（含空白行计数，与 `ForkSession` Keep 同口径），未找到/空参/非法 id/缺文件/读异常即 `0` 不抛；遇坏行即止（返回已见前缀，未见即 `0`），严格坏行语义仍走 `ForkSession`/`LoadSession` 的 `ESessionCorrupt(line)` 路径；行号非内存窗口下标，窗口外 id 仍可定位  
- `LoadSession`：meta.json（core.json）+ 重放 events；坏行 → `ESessionCorrupt` **含 1-based 行号**  
- `ListSessions` / `ListSessionsRecent`：扫 `meta.json`，按 `updated_at` **降序**；limit 截断（对标 grok recent）；`limit<=0` = 不限（返回全量降序，B105 落字）  
- 物理 IO **只** `nextpas.core.fs` + `core.json`；**禁止** FPC `SysUtils`/`Classes`  
- **D21**：runtime `RecordMessage` 主路径；Turn 成功 → SaveMeta；**Cancel → `session_state`（reason=user_cancel）+ SaveMeta**，**不**删目录  
- **示例门测 pin（examples-gate-cover）**：`examples/hello.pas` 覆盖 `Code888Home`/`EncodeWorkspaceKey`/`OpenOrCreateSession` + `TSession(Id/PersistDir/NextId/RecordMessage/MessageCount/EventCount)` + `protocol.MakeTextMessage/mrUser` + `fs.GetCwd`；`make hello` 复用主构建 `FPC_FLAGS`（漂移即编译红），`make test-examples` 隔离 `CODE888_HOME` 双跑断言 `events.jsonl` 含示例文本

### 6.3.2 多域检查点（Wave 3 刀 10）

> 对照：codex rollback（借 user-turn 边界语义）+ grok checkpoint
> （借 FS+git 联合语义）；实现不 `uses` 对照仓。

- **归属**：新单元 `code888.session.checkpoint`（`TCheckpointManager` +
  `ICheckpointHost` 端口）；只拥有会话目录下 `checkpoints/` 读写，
  git/工作区一律经注入 Host（nil = 轨迹模式：水位 + 事件，恢复标记
  `fs_restored=false`，诚实不装）。门面 `code888.session` 薄转发（B113）。
- **检查点内容**：轨迹水位（`Seq/EventCount + MessageCount`）+ 脏文件快照
  （`staging-<检查点id>` 隔离落盘后原子改名；并发建点互不干扰；`Existed=False` 恢复即删）+ hunk 增量 patch
  （32KB 截帽 + `PatchTruncated`）+ `HeadOid/IndexDigest`（恢复不依赖
  index 精确重放）+ `checkpoint_created` 审计事件。
- **回滚**：`RollbackTurns(N)` 按 user 消息数定界（codex 语义：超量 clamp
  留预上下文；`N<=0`/无 user turn fail-closed）+ 先落 `pre-rollback` 点
  （可恢复性；失败则不动轨迹）；`RollbackTo(id)` 回到指定点。
  FS 恢复 = 快照回写 + 检查点后新建未跟踪删除 + `CheckoutPaths(HEAD)`
  联合（tracked 工作区+暂存区同归；checkout 后重放快照使检查点脏内容终态胜出）。
- **不改写历史**：回滚 = 追加 `checkpoint_rolled_back` marker（含
  `drop_messages/kept/fs_restored/git_restored`）+ 内存 keep-前缀截断；
  Load 按 `drop_messages` 丢尾（`meta_compacted` 仍按 `kept` 留后缀，
  双键并存；`FoldKeepLast/FoldKeepFirst` 共用）。
- **归档**：`ArchiveSession` 搬自身 + 同桶 parent 链子孙到
  `_archived/<wkey>/<id>`；成功即对传入会话 `DisablePersist`
  （析构不重建旧址；其余存活句柄调用方自负，与 `DeleteSession` 同约）。
  全部目标预检通过才开搬：任一目标已存在即整单 `False` 且不搬任一项
  （无半搬迁；W7 门测钉住）。
- **索引**：`checkpoints.json` 是缓存（拒 SQLite，D19）——每点自带
  `meta.json`，索引缺失/损坏/失配即扫目录重建。
- **每 prompt 落点**：runtime `cluster.RunTurn` 顶部（用户消息已 admit，
  工具零生效前）+ `SetCheckpointPerPrompt`（默认关 = 零行为变化）+
  `SetCheckpointHost`（`TRuntimeCheckpointHost`：root + 懒 git，异常转
  False，`IsTracked` 不确定取 True 永不误删）。
- 门测：`tests/session/test_session.lpr` **+20**（创建/水位/索引重建/
  损坏恢复/fail-closed×3 + 快照恢复/新建删/删除建/untracked/截帽 +
  turn 回滚/clamp/非法/fold/无 turn + 归档自身/子孙/新点拒 + 计数）；
  `tests/runtime/test_checkpoint_wire.lpr` **6 用例**（默认关/每 prompt/
  轨迹模式/联合回滚/真仓 untracked/非 git）；protocol 稳定集 +2。  

### 6.3.3 脱敏导出与分享三态（Wave 4 刀 18）

> 对照：opencode export（借按值打标脱敏）+ opencode share
> （借 manual/auto/disabled 三态名）；拒云 relay（link 恒拒，理由诚实）+
> 拒 part-schema 耦合（行级文本脱敏不跟踪 part 类型）；实现不 `uses` 对照仓。

- **归属**：新单元 `code888.session.export`（纯扫描 + 薄装配；只读
  `events.jsonl` 全量 WAL 回放（非空 WAL 逐行回放复现全历史，空 WAL 回退内存快照），落盘只在调用方 CLI `--out`）。
- **脱敏**：`SanitizeText`（secret 键 `:`/`=` 形 + `Bearer` + PEM 整块；
  JSON `\"` 转义与 `\n` 转义双形识别；标记无引号反斜杠，行替换恒保
  JSON 合法；干净文本逐字节一致；计数回注）。
- **导出**：`ExportSessionToJson`（`ExportDoc{version:1,session,workspace,
  sanitized,redactions,destination,events[]}`；坏行/8MB 超限 fail-closed
  无半文档；`destination=link` 先过三态门）。
- **三态**：`TShareMode` + `ResolveShareMode`（空=manual；未知→disabled+
  理由）+ env `CODE888_SHARE` 覆盖；`ShareLinkAllowed`（file 恒放行，
  link 三态恒拒各给其理由）。
- 门测：`tests/session/test_session.lpr` **+8**（JSON 对/env 对/
  Bearer+PEM 双形/干净一致/脱敏往返/raw 保留/缺席 fail-closed/三态骨架）。

### 6.3.1 三仓对照（实现结论 · 含 borrow/refuse）

| 轴 | codex | opencode | grok-build | **code888 选择** | 借鉴 / 拒绝 |
|----|-------|----------|------------|------------------|-------------|
| **真源** | 多类型 `RolloutItem` jsonl（含 `CompactedItem`） | **SQLite** `session`/`message` 表为权威 | 每会话目录 + `updates.jsonl` | **仅 `events.jsonl` Event 行** | 借 grok「一行一更新」；**拒** opencode SQLite 作真源（D19 纯 Event、无第二存储） |
| **Compact 存活 resume** | `CompactedItem` + `replacement_history`；`reconstruct_history_from_rollout` 反向扫到 checkpoint 后只重放后缀 | compaction 消息类型写回 DB | `updates.jsonl` **永不改写**；compact 叠层/摘要 | `meta_compacted` + Load 时 **fold `kept` 后缀**；jsonl **不删行** | 借 codex「marker + 重建」精神与 grok「永不改写」；**拒** codex 整段 `replacement_history` 嵌入（Phase 先 keep-suffix，摘要压缩后移） |
| **耐久写** | rollout recorder 落盘 | DB 事务 | `AppendDurability::Durable` + `sync_all`/`fullfsync` + commit-aware | Open(append)+Write+**IFile.Sync**；失败 → `ESessionOpFailed` | 借 grok durable append；**拒** 假装 fsync 永不失败 |
| **列表 / 最近** | `list_threads` + state_db 索引 + cursor | SQL `ORDER BY` + project 过滤 | `list_sessions` 读 summary；`list_sessions_recent` mtime 截断 | 扫 `meta.json`，`updated_at` 降序；`FindRecent` = 头 | 借 grok「摘要/meta 列表不扫整段 jsonl」；**拒** 现上 state_db/FTS（§6.5 后移） |
| **索引诚实** | thread meta 与 rollout 双轨 | DB 行即索引 | append 后更新 summary | **每次耐久 AppendEvent 刷 meta** + Turn 成功 SaveMeta | 借 grok「写更新后刷 summary」；**拒** 只 Cancel 才刷 meta（会让 `-c` 序撒谎） |
| **分桶** | 日期路径 + cwd 过滤 | project/workspace id | cwd-encoded 目录 | **workspace-key** 分桶 | 借「按工作区隔离」；**拒** 纯日期分桶（跨 cwd 难 resume） |
| **CLI continue** | resume by id / picker | session.list API | 最近会话 + 标题模糊 | D23 `-c` = FindRecent+Load；空→1 坏→2 | 借「最近一条」；**拒** 标题模糊（后移） |
| **检查点/回滚** | `rollback` 按 user-turn 定界（非 N 条记录；超量 clamp）+ `archive` | 会话 DB 行 | checkpoint 联合语义（FS+git 同恢复） | turn 边界回滚 + marker 不改写 + FS 快照/`CheckoutPaths` 联合 + JSON 索引 + 自身/子孙归档 | 借 codex 定界语义与 grok 联合；**拒** SQLite 与历史改写（§6.3.2，刀 10） |

**超越点（D19 轴，非整产品）**：单一 Event 真源 + workspace-key + Sync 可失败语义 + Compact fold 存活 Load + meta 与 append 同路径刷新 + `-c/-r` 诚实退出码；不背 SQLite/state_db 复杂度。

### 6.4 与 runtime 交界（D21）

| 动作 | 调用方 | session 职责 |
|------|--------|--------------|
| 新建/Load | Surface 或启动器 | 返回 `Session` 值/句柄 |
| Bind | runtime | （无强制 API；所有权在 runtime） |
| RunTurn 中 RecordMessage/AppendEvent | runtime | 追加消息/事件 + 内存一致 |
| SnapshotOf | runtime 调用 session 快照入口 | 深快照 |
| Cancel | runtime | 记 Event + SaveMeta；**不**删目录 |

### 6.5 明确后移（非 D19 必选）

- rewind 文件快照、feedback、compaction_checkpoints 目录结构  
- state_db 类二级索引（可学 codex，等列表规模需要再加）  
- CLI 旗标语义已 **D23** 冻结（见 [`../cli/CONTRACT.md`](../cli/CONTRACT.md) §6）；本模块提供 Load/List/「最近」序（`meta.json` 更新时间）  
- 按**标题**模糊 resume（grok 能力）**后移**
- 真指针 fork（`history_base` + 环 lineage 防环）与冷 `.zst` 压缩**后移**：本轮 fork 保持物理复制（O(n)，跨 root 简单），meta `parent_session_id` 溯源保留；白名单谓词作调用前断言
- 增量追尾重放（`LoadEventsSince/ApplyEventsSince` 真实现）**后移**：server 跨连接 reload 判定保持 `CountEventLinesOnDisk` 全量口径（W1 口径冻结），预留接口形状不变
- 真分页/mmap/增量 diff 索引**后移**：`index.json` 保持整读整写派生缓存（正确性 + 自愈件）；`content_hash` 去重与独立 FTS crate（租约/bootstrap）后移
- opencode 三段式 revert（stage/clear/commit preview）**后移**：本轮保持 `RollbackTurns/RollbackTo` + pre-rollback 点
- 固定 prompt 模板（结构 + 合并旧总结 + 工具截断）**后移**：两遍压缩保持先选后装纯切片，执行语义不动
- 拒绝项冻结（W4/W5）：opencode 弱耐久/仅 title LIKE/分享绑远端、codex 纯 flush 无 sync/日期分桶/双历史模式、grok 多 lane 全量/prefire 双遍——一律不学，理由见 `docs/remediation.md` W4-5  
- **fork / rewind 先决清单（2026-08-14 细化，fork 已刀 18 落地）**：
  - **fork 已定案落地（2026-08-17）**：分支点 = `message_appended` 事件 payload 的 `message.id`（§6.2 字段级预留落定）；`ForkSession` 物理复制父 `events.jsonl` 到分支点（含）为新会话（D19 单一 Event 真源，父演进不影响子），meta `parent_session_id` 溯源；server `code888/session/load` 加 `beforeMessageId` 参数接线（响应 `{id,parent}`）；共同依赖 **M8 runtime 编排四刀已全绿（2026-08-14）**——清单满足
  - rewind checkpoint = `prompt_index` 多域（会话 / 预算 / sandbox state 分域）——仍后移
  - rewind 前不扩展 `events.jsonl` 语义（fork 物理复制不新增事件类型，保持语义冻结）  

### 6.6 事件相位冻结（K6；`code888.session.phase` 单源）

- 相位枚举 `TSessionEventPhase`（input/infer/tool/budget/compact/workspace/session/job/turn_end/unknown）序冻结；
  映射覆盖全部 `EK_*` 常量，未登记 kind 显式归 `unknown`（不断言、不丢弃，wire 兼容未来 kind）。
  D 章 T4：`EK_SCHED_SHED` / `EK_SCHED_PEAK` 归 `session` 相位（运行态操作信号；
  只审计不恢复，席位语义见 diag `KillRecoveryAction`）。
- 冻结规则：任何成员增删改序必须先修订本节，再改单元（门测序数钉住，改即红）。
- 消费者（K8 工具契约错误 kind 输入、K17 事件相位）只读本单元，不自建第二套分类。
- 本刀不碰 `code888.session.phase`（冻结保持；新增语义只进 `session.core`/`session.index`/`session.presence` 纯函数）。

### 6.6.1 耐久与确认（K6 会话耐久；`code888.session.core` + `session.presence` 薄面）

- 掉电契约：`events.jsonl` 追加写 + 按 `EventSyncBatch` 攒批 `Sync` 为唯一耐久点；`meta.json`/fork 拷贝经 `WriteAtomic`（临时文件 + rename，半写不可见）；历史行永不就地改写（压缩/回滚均为追加 marker + 内存 fold）。本刀不改落盘路径、不引入 actor 模型。
- 确认模式 `TAckMode = (amFireAndForget, amAwaitAck)`：`amFireAndForget` = 批量刷盘（`FlushPendingOutside(False)`，Sync 按批攒）；`amAwaitAck` = 本次必达盘（`FlushPendingOutside(True)`）。纯判定 `AckNeedsSync(AMode)`（AwaitAck 即 True）。
- 屏障为脏文件谓词（pure）：`BarrierNeedsSync(APendingLines, AMetaDirty, AForceSync)` = `(APendingLines > 0) or AMetaDirty or AForceSync`；仅脏时 Sync（干净 + 非强制即零 IO）。组合查询 `AckQuery(AMode, APendingLines, AMetaDirty, AForceSync)` = `AckNeedsSync and BarrierNeedsSync`。
- 确认路径 `TSession.FlushAndAck(AMode)`（thin）：`AckQuery` 真即 `FlushPersist`（强制 Sync）并返 True，否则零 IO 返 False；失败语义与 `FlushPersist` 一致（`ESessionOpFailed` + 恢复建议）。`session.presence.PresenceBarrierNeedsSync(AHasPending, AForceSync)` 为同语义薄别名（presence 无 meta 脏位）。
- 目录 OwnerOnly 为纯检查（pure，无 IO）：`IsOwnerOnlyMode(AModeBits)` = 低 6 位（group/other，掩码 `$03F` 即八进制 `077`）零位。执行侧仍经既有 `MkdirAll` + 落盘权限，纯检查只作门测与调用前断言，不替代 umask/acl。
- Fork 许可谓词（pure 委托 phase，不改复制路径）：`IsForkAdmittedKind(AKind)` = `ClassifySessionEventPhase(AKind) <> sphUnknown`（相位映射为单源，未知 kind 返 False；wire 兼容未来 kind 但 fork 不默许携带；真源 `events.jsonl` 复制逻辑不动，谓词仅作调用前/门测断言）。
- W2 内建裁决：`System.Length/High/SetLength/Copy/Delete/Pos/Chr/Ord/IntToStr` 等 FPC 语言内禀 + `LowerCase/Trim` 字符串内禀为惯例豁免（`uses` 合规已满足 core-only；`Classes/SysUtils` 显式引用仍零容忍，由 `scripts/check-modules.sh` 锁定）。core 出词法/路径 facade 后再委托替换。
- W2 search 单入口：TUI 全局搜索经门面 `TrySessionFindBrief` 三字段投影（`index.SessionIndexFind/List` 保留全量表单源，TUI 不直调）；`FtsShouldUseIndex/FtsCapHits` 纯阈值经门面薄转发。

### 6.6.2 FTS 纯切片（K7；`code888.session.index` 单源，无 SQLite）

- 分词 `FtsTokenize(S)`（pure）：core `text.*` 无词法分词 facade，故用文档化 ASCII 回退——小写归一 + 非 `[a-z0-9]` 切分 + 长度 `< kFtsMinTokenLen(=2)` 丢弃；空串即空数组。core 出分词 facade 后可替换实现，契约（小写/alnum/最小长度）不变。
- 打分 `FtsScoreBM25Lite(ATermFreq, ADocLen, AAvgLen, ADocCount, ADocFreq)`（pure，无 `Math` 依赖）：BM25-lite 对数无关线性近似（`k1=1.2, b=0.75` 单源常量；`idf=(N-df+0.5)/(df+0.5)`，`lenNorm=1-b+b*dl/avg`，`score=idf*(tf*(k1+1))/(tf+k1*lenNorm)`；非法输入（`tf<=0`/负数/零平均）即 0，不抛）。非完整 BM25（无 `ln`，不断言跨实现可比），仅作召回排序启发。
- 损坏重建谓词（pure）：`FtsNeedsRebuild(AVersion, AExpectedVersion, AParseOk)` = `(AVersion <> AExpectedVersion) or (not AParseOk)`；`SessionIndexList` 既有“读失败即 `SessionIndexRebuild`”分支与该谓词同真值（旧档无索引自动重建不变）。
- 召回与定位阈：`kFtsRecallMax = 50`（`FtsCapHits(ATotal)` 上帽）；`kFtsIndexUseThreshold = 100`（`FtsShouldUseIndex(ASessionCount)` = `>= 100` 时走索引路径，否则直扫亦可；阈值仅作调用方选路建议，不改真源）。

### 6.6.3 两遍压缩纯切片（K7；`code888.session.index` 单源，`runtime.compact` 语义不动）

- 策略 `TTwoPassPolicy{KeepLast, MaxHeadChars, PruneTools}` + `DefaultTwoPassPolicy`（`KeepLast=12, MaxHeadChars=0(=不限), PruneTools=True`；与 `runtime.compact` 溢出保留 12 同口径）。
- 选择 `TwoPassSelect(AMsgCount, AKeepLast)`（pure）：`KeepFrom = max(0, AMsgCount - max(0, AKeepLast))`（头部 `[0,KeepFrom)` 可压，尾部保留；空轨/超量即 0/钳制，不抛）。
- 装配 `TwoPassAssemble(ASummary, AKept, ADropped)`（pure）：`'summary:<n> chars|kept:<k>|dropped:<d>'` 形审计串（`n` 为摘要字符数；负数钳 0；空摘要仍带计数，不编造内容）。两遍即“先选后装”，本刀不改 `TSession.Compact`/`FoldKeep*` 执行语义。

### 6.6.4 S1 压力与 HeapTrc 门（F4；`TSSEBridge` 不在 session 域）

- `TSSEBridge` 锁竞争面归 `provider.http`，session 域不引桥、不造测试替身（分层：session 落盘仅 `fs+json+git+sync`，禁 `http`）。
- session 侧压力门为 HeapTrc 零泄漏应力：`tests/session/test_session.lpr` 常驻 `TestS1HeapStress`——默认 `1000` 追加 `× 4` 线程（`CODE888_SESS_STRESS_N` 可调；`<=0` 即回落默认；上限钳 `100000` 防误配），真实 `TSession` 路径（内存轨 + `FlushAndAck` 查询形），终态计数精确 + meta 可解析；`-gh` 构建下 `unfreed` 须为 0（HeapTrc 门由调用方构建旗标触发，测试本体不绑 `-gh`）。
- `benchmarks/session/bench_session_index.lpr` 本刀不建（非平凡：索引当前与直扫同量级，真分页/mmap 后继见 §6.2.1；建空 bench 即测试剧场）。

### 6.6.5 纯规则叶拆分（N5；`code888.session.pure` 单源）

- 纯规则（`TSessionLife`/`TAckMode`/`TSessionBudget` + `ESessionError`/`EBudgetExhausted` +
  `SessionSummaryFromMessages`/`BudgetTokensRemainingOf`/`BudgetToolsRemainingOf`/`CheckBudgetFit`/
  `EmptySessionBudget`/`SessionLifeToStr`/`IsValidSessionId`/`AckNeedsSync`/`BarrierNeedsSync`/
  `AckQuery`/`IsOwnerOnlyMode`/`IsForkAdmittedKind`）实现单源 = `code888.session.pure`
  （L1 叶，无 IO/无锁/无时钟；仅 `nextpas.core.*` + `code888.protocol.types`，
  永不反指 `session.core`）；`session.core` 仅类型别名 + `inline` 薄转发，
  门面 `code888.session` 签名零变化。
- 保留/拆分：签名恒同；`kMetaLastUserBytes=288` 随实现下沉 pure 叶；门测定点不变。

---

## 7. 与 server 门序交界（T7 冻结指针，目标 8）

多会话门序语义（session FIFO → 全局 lane、死锁自由、取消传播、C5-B Inbox64、gate 调参）的冻结正文见 [`../server/CONTRACT.md`](../server/CONTRACT.md) T7 行；本模块只保证 session 侧三件事：同会话跨连接串行（`TSessionGateTable` FIFO 排号语义）、`QueueDepth` 读面诚实、超限宁超限不断 correctness。两边措辞冲突时以 server 侧 T7 行为准。

本文件作为 session 层稳定契约。后续所有模块契约都必须与此对齐。
