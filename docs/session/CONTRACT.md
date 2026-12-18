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
9. **R102 落盘时机**：`events.jsonl` 是权威日志（§3.5），但**不要求每条同步 fsync**。
   析构时只写不刷（`FlushPersist(AForceSync=False)`）：数据进页缓存，进程退出不丢，
   仅**掉电**会丢；显式耐久确认（`FlushAndAck`）仍强制 `fsync`。
   依据：对照 grok-build `persist.rs`「No fsync: a record only matters within one
   kernel boot, and the page cache outlives a process restart」；codex / opencode
   的会话写入同样不逐条 fsync。动机见 [`findings.md`](../../findings.md) R101/R102：
   一次 analyze 只写 ~3.6KB，却在繁忙磁盘上因强制 fsync 等待数秒。
10. 任何层改动必须先读此 CONTRACT  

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
  # ★ budget_tokens_limit / budget_tools_limit（2026-12-10 落定，A05d）：会话预算
  #   限额（int64，0 = 未配置/无限）。写侧 = `TSession.InitBudget`（变化即经
  #   SaveMeta/WriteAtomic 原子落盘）；Load 恢复到 FBudget（只读装载零写）；
  #   events 无新事件类型；`usage` 在无 budget_updated 事件时按限额回答余量，
  #   事件优先。旧档缺键 → 0 = 无限额（兼容）；负数/错类型 meta fail-closed。
  # ★ budget_tokens_used / budget_tools_used（2026-12-10 落定，A05e）：已用预算
  #   （int64，0 = 未用）。与限额同一次 meta 写落盘；Load 恢复（reserved 恒 0）；
  #   `InitBudgetPreserveUsage`（BindSession/限额重配）保留已用，`InitBudget`
  #   清零；旧档缺键 → 0；负数/错类型 fail-closed。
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

- 位置：`sessions/<workspace-key>/index.json`（`{version:1, entries:[<meta.json 同形>]}`）+ `index.jsonl` 边车（一行一 meta，同条目同序、无尾换行；S2，2026-10-14）；单源 `code888.session.index`。写侧双原子发布（jsonl 优先 + json 兼容，`IndexWrite/Update` 双写）；读侧 jsonl 行流早停首选，json 缺失/损坏兼容读 + 回填；torn-tail 经兼容路愈合。
- 十万行（S2/S5/S6，2026-10-14；skeptic 对账）：20k slim 探针实测 legacy 全解析页 8725ms vs jsonl 流式页 4ms（`{SCRATCH}/probe-paged-20k.log`，一次性探针已删）；bench 夹具 slim 形约 14MB（core JSON DOM 16MB 上限内，json 兼容路可解析；全形 meta 约 36MB 恒解析失败不用）；完整性门（建后 + 终态 jsonl 行数 + ranked 非空，偏离即 `Halt(2)` 作废本次输出）——旧 34µs/op 系空库读数已退役；有界重测（fresh binary；2026-10-15 R73 本机复测：list 779.92µs/op、events 38.47µs/op（均 PASS ≤50000µs），find 1.333 s/op（100 iters，fixture intact：jsonl 100000 行 + ranked 50；见 round-73-raw.log）；724.73/39.12/1.389 为 2026-10-14 时点值，本轮降为历史快照；阈值按实测×5取整到 7000000µs，见 `bench_session_index.lpr` 头注 + `bench-check.sh`），见 `{SCRATCH}/bench-{list,events,find}.log`。**T-15 重标定（2026-10-27，fresh binary，`BENCH_MIN_MS=300`，samples 3–4，fixture intact）**：`session.Index.list-100k-paged-50` 717.63µs/op、`session.Index.find-100k-ranked` 26.02ms/op（median 25.871ms / p95 26.282ms / p99 26.319ms）、`session.Events.scan-100k-paged` 43.54µs/op；find 相对 1.389 s/op 提速约 54.7×，GATE-1000（生产 find 入口 p50 ≤50ms）达标；`bench-check.sh` find 阈值收至 125000µs（紧门 50000µs、WARN 31250µs），list/events 维持 50000µs，日志 `build/logs/bench-session-index.txt`。
- 真源不动：`meta.json` 仍唯一真相；索引为派生缓存（可删、可重建；旧档无索引自动重建）。
- 增量：`SessionIndexUpdate` 单 peek 单 upsert；读侧缺失/版本错/损坏即 `SessionIndexRebuild`（`ListSessions` 真源 + 回写）。写路径结论（Y-T5，2026-10-14）：读侧重建 + 写侧增量——新建/fork/rename 成功后增量 upsert（失败降级重建不变）；`ListForkChildren` 复用索引快照；批量归档路径不接（防 `O(n²)` 写放大）。
- 实测（500 会话本机）：直接扫 321ms/20 轮 vs 索引 310ms/20 轮——同量级（索引当前为“正确性 + 外置派生 + 损坏自愈”件，`index.json` 单 JSON 整读整写，解析开销与逐 meta 同源；10 万行 <16ms 级定位列后继：真分页/mmap/增量 diff，不改真源）。
- 健康视图（Y-T4）：`SessionIndexHealth` 只读无锁快照，fail-open 不抛；`Stale`=索引缺失/版本错/损坏，`Mismatch`=前 32 抽样 `meta.event_count` vs WAL 非空行背离数（含>2000 越窗告警，不新增事件语义），`TotalSessions`=真源会话数，`Skipped/Unchanged`=抽样外跳过/抽样内一致数，超限即 `ReachedCap`；`DiskHasMoreEvents` meta 先信语义不动。

### 6.3 持久化 API 边界（已实现）

```pascal
// TSession 方法（code888.session.core.pas:205-242；历史文档曾误写成自由过程）
procedure TSession.AppendEvent(const Ev: TEvent);   // 锁内零IO仅内存入队+WAL行装配，锁外 FlushPendingOutside 批量刷盘
procedure TSession.RecordMessage(const Msg: TMessage; const ASource: string); // 原子：消息轨 + message_appended
procedure TSession.SaveMeta;                       // meta.json 经 core.json 编解码
function  TSession.SnapshotOf(const StateName: string): TSessionSnapshot;  // 深拷贝
// 自由函数（Load/List/Fork 等）
function  LoadSession(home, workspaceKey, sessionId): TSession;
function  LoadSessionReadOnly(home, workspaceKey, sessionId): TSession; // R912/A05d：禁写装载（不建目录/不愈合 torn tail/不重建索引/析构不 flush）
function  LoadSessionById(home, sessionId): TSession;  // 跨 workspace 扫描（CLI -r）
function  LoadSessionByIdReadOnly(home, sessionId): TSession; // A05d：只读解析（usage 等纯读命令）
function  LoadSessionByIdInWorkspace(home, workspaceKey, sessionId): TSession; // R908：本地优先，缺席才全局回退
function  LoadSessionByIdInWorkspaceReadOnly(home, workspaceKey, sessionId): TSession; // A05d：R908 解析 + 只读装载
function  ListSessions(home, workspaceKey): TSessionMetaArray; // updated_at 降序
function  FindRecentSessionId(home, workspaceKey): string;
function  SessionExists(home, workspaceKey, sessionId): Boolean;
function  OpenOrCreateSession(home, root, sessionId): TSession; // D23 -s；空 id → NewSessionId
function  ForkSession(home, sourceId, beforeMessageId): TSession; // 刀 18：物理复制父历史到分支点（含）为新会话；parent_session_id 溯源
function  NewSessionId: string;       // s-<UUIDv7 去横线 32 hex>；**唯一性不变量**，见下方「id 安全」
function  ListSessionsRecent(home, workspaceKey, limit): TSessionMetaArray;
function  TryPeekSessionMeta(...): Boolean; // 只读 meta，不重放 events
function  SessionEventCursorFind(const AHome, AWorkspaceKey, ASessionId, AMessageId: string): Integer; // 只读 cursor（R3 L1a）：message id 所在磁盘物理行 1-based（含空白行，与 ForkSession Keep 同口径）；0=未找到/坏参/缺文件/读错（不抛，严格语义走 Fork/Load 抛错路径）
function  OpenSessionHistoryReader(const AHome, AWorkspaceKey, ASessionId: string;
  out AErr: string): TSessionHistoryReader; // 只读语义 transcript 快照；nil+错误表示地址/WAL/大小/结构失败
// TSessionHistoryReader.ReadPage(cursor, maxMessages, maxPayloadBytes, out messages,
//   out nextCursor, out more, out err): 每页 1..256 条、源 payload 1..4 MiB；
//   cursor 只对打开它的 reader 有效，失败不推进；reader 释放后失效
```

- **Append-only 经 `FlushPendingOutside` 锁外批量刷盘**：`AppendEvent` 锁内仅序号分配+`AssembleWALLine`+内存入队+`FPendingLines`入队+`FMetaDirty`（零IO）；锁外 steal→单次批量 Write→按 `EventSyncBatch` 攒批 Sync（`FlushPersist`/`DisablePersist`/`Terminate`/meta 路径强制 Sync，对标 grok durable append）；失败整批回队下次重试，一律转 `ESessionOpFailed`+recovery（`ECore`/`ENextPasError`/foreign 全路径回队，资源异常路径完整）
- **禁止**就地改写历史行；压缩 = `meta_compacted` Event（D7）
- **Compact 存活 Load**：`RebuildMessagesFromEvents` 遇 `meta_compacted` 按 payload `kept` **截断消息轨后缀**；jsonl 全量保留；**多轮 compact + 压缩后续写** 链式 fold
- **内存窗口 `SessionMemCap=2000` 按快照截断（`TrimEventsLocked`）**：`EventCount`/`GetEvent` 仅内存窗口（最新 2000 事件），**不等于历史总数**；`SnapshotOf.EventCount` 为 WAL 全量（=`FEventTotal`，与 `SnapshotMetaLocked` 同口径）；全量序号 `FEventTotal` 恒增，`meta.event_count`=`FEventTotal`、`NextId`/`FSeq` 均以它为源；`LoadEventsFromDisk` 增量游标（`FLoadedLines`/`FLoadedSize`，收缩重置）+落盘后同口径截窗，`FEventTotal`/`FSeq` 仍诚实；截窗会话历史完整性以 WAL（`events.jsonl` 全量）为准，导出经 WAL 回放无损（见 §6.3.3）
- **AppendEvent / RecordMessage 锁外刷盘顺带刷 meta**：锁内 `SnapshotMetaLocked` 取样（`UpdatedAt` 临界区内），锁外 `WriteAtomic` 落盘；`event_count`=全量总数（不随窗口缩水）/`message_count`/`updated_at`/`title` 与 List/FindRecent/`-c` 一致
- **析构只落「已赚到」的写入（R901，2026-11-04）**：`TSession.Destroy` 此前无条件 `FlushPersist`（= `FlushPendingOutside(True)`，强制快照 meta），造成两个用户可见缺陷——① **纯读路径也写盘**：任何 `session state`/`export`/`-c` 干跑都把 `meta.updated_at` 刷成「现在」，列表按 `updated_at` 降序被污染，读一眼老会话就把它顶成「最近」，`-c` 随后续错会话（实测复现）；② **失败路径毁数据**：`LoadSession` 异常分支 `Loaded.Free` 在半初始化对象上刷盘，把 meta 中**不可从事件重放**的非派生字段（title/provider/model/effort/parent_session_id/project_id/bound_worktree_id/hidden/sandbox_*）连同计数一起清成空/0（实测：读损坏会话 → meta 计数与 provider 全归零）。修法：新私有缝 `HasUnsavedPersistence`（待写行非空 / meta 脏 / 事件字节未 sync 三者任一），析构仅在真有未落盘工作时才 Flush；全无则零 IO。判据语义：写路径不受影响（AppendEvent 等已置脏位，析构照常兜底刷盘）——「无脏位 = 无工作 = 无写」；meta 不再在析构时被「 freshness 伪刷新」。门测：`test_session` **230/0/0**（`read-only no write + failed load keeps meta (R901)`：Load+Free 后 meta 逐字节不变 + 坏 WAL 抛错后 meta 逐字节不变 + title/provider 存活）；负控：析构改回无条件 `FlushPersist` → 该腿红 229/1。
- **meta.json 与 fork 拷贝原子写（K1）**：`SaveMeta` / `RenameSession` / fork `events.jsonl` 全量拷贝一律经 `nextpas.core.fs.WriteAtomic`（临时文件 + rename）；崩溃不断半写，失败抛 `ESessionOpFailed` 且旧文件仍可解析；`events.jsonl` 追加语义不动（append + 批量 Sync）；**已知局限**：`WriteAtomic` 不 fsync 父目录——掉电极端下目录项可能丢失，该面无 core 门面可用时登记为 defer，不列本轮  
- **Title seed**：`Title` 空时首条 user 文本（≤72）写入；人工 Title 不覆盖（对标 grok `generated_title_if_absent`）  
- **摘要只读字段（`last_user_text` / `rounds`）**：`SnapshotMetaLocked` 锁内从消息轨派生——`rounds` = user 消息计数（一条 user 记一轮），`last_user_text` = 末条带 `pkText` 的 user 文本（UTF-8 安全截断 288 字节；纯工具轮无文本则上溯到上一条有文本的 user）。**写侧唯一派生点**、随既有 meta 落盘（`FlushPendingOutside` / `SaveMeta`），读侧 `ListSessions`/`ListSessionsRecent`/`ListRecent` 零 IO 同值，**不重放 events**。口径与 `message_count` 同为内存消息轨（2000 窗）。旧档缺键读侧得 `''` / `-1`（未供给），调用方据此省去对应段，不编造  
- **id 安全**：拒空、`/` `\`、`..`、控制字符（路径穿越）；合法字符集含 `:` 等跨平台保留字符——id 由 `NewSessionId` 生成（`s-…` 形），手工 `-s` 指定 exotic id 在 Windows 上可能不可建文件，调用方自负
- **id 唯一性是覆盖防线（RB59，2026-11-17）**：`NewSessionId` = `'s-' + UuidV7MonotonicRaw.ToStringNoDash`（core `nextpas.core.id.v7.monotonic`；同毫秒靠计数器单调、超 4096/ms 才推进逻辑时间戳）。**旧实现 `s-<秒级ISO>-<毫秒tick>` 同毫秒两次调用必产生相同 id**（实测 200 次紧邻调用撞 199 次），而 `EnsurePersistDir` 只是 `MkdirAll`（已存在目录静默成功），`TSession.Create` + `EnablePersist` 也不检查存在性——**碰撞即静默覆盖**：`ForkSession` 连做两次时第二个 fork 抹掉第一个，用户永久丢一个分支且无任何报错。故 **id 唯一性是唯一防线**，任何新生成点都必须自带唯一性，不得复用「时间戳 + 毫秒计数器」——`tui.memo` 的 `MemoIdNew` 曾是同形（`m-<秒级ISO>-<tick6>`，tick 由调用方传 `GetTickCount64 mod 1000000`），已在 **RB59b** 同批改为无参、内部取同一 core 单调 UUIDv7。门测：`TestNewSessionIdUnique`（200 次紧邻零重复 + 逐个过 `IsValidSessionId`）+ `TestForkSiblingsDoNotCollide`（紧邻两次 fork 必得两个子会话）；负控：回退旧实现 → 前者点名 `expected: 0` 红
- **Load 后 FSeq**：`FSeq := FEventTotal`（全量序号，不随 2000 窗口缩水），避免 NextId 与历史碰撞  
- **LoadSessionById**：同 id 多 workspace-key 时取 `updated_at` **最新**桶  
- **LoadSessionByIdInWorkspace（R908）**：同 id 多 workspace-key 时**本地目录在即认本地**（损坏也本地抛，不静默漂到别的 workspace）；本地没有该 id 才回退 `LoadSessionById` 全局最新桶。`session rewind` / `session recover` / `session replay` 走这条（会作用于本地会话的命令）；`-r` / `session state` / `export` 仍走全局语义。门测 `test_session` R908（本地优先 + 缺席回退 + 本地损坏不回退）
- **SessionIntegrityCheck（R910）**：只读五面体检（`session.integrity`）。events 逐行用 `protocol.TryEventFromJSON` 审计（中段坏行 error / 尾 torn tail warn），生产 `LoadSession` 重放为 oracle；meta 与重放计数对账（warn）；旁车 `ReplayIndexLoadFile` 判 hit/missing/stale；飞行记录 `FlightRecList` 看 corrupt/truncated；journal 由 `RunJournalAudit` 具名计数坏行。**R912**：经 `LoadSessionReadOnly`（`FReadOnlyLoad`）全路径零写——不建目录、不截断 torn tail、不删/重建 `events.idx`、析构不 flush；事实面与派生缓存均不改写。`LoadSession` 默认行为逐字不变。CLI `session verify --session <id>`（plain|json，退出 0/1/2）。**R913**：新增 `SessionIntegrityRepair` —— `--repair-plan`（dry-run 零写）/`--apply`（显式写，先写 `.corrupt` 备份）只修半写尾行与坏/stale `events.idx` 两类；`EventSourceHasUnrepairable` 使中段坏行/真源缺失/前缀不可解析/备份已存在一律 fail-closed 拒修；不改 meta/journal/flightrec 或中段事件坏行。**R914**：台账本体在 `runtime.tooljournal`（执行前 fsync intent、结果进事件轨后 commit），不声称 exactly-once 副作用。**R915**：seq 从会话级台账 `ToolLedgerMaxSeq` 续写（跨 turn 不断裂）。**R916**：`session recover --retry` 落 `supersede` 取代旧未决，审计把它从 active `InFlight` 移到 `Superseded`，不冒充 commit。**R917**：`IntegrityAddFinding` 公开单源，counts 与 Findings 数组同源；CLI 追加 tool_ledger 结论（含逐条 `unresolved_call`）也走这里，json 与 plain 一致。**R922**：公开 `EventSourceHasUnrepairable`（CLI 修复资格单源，不再靠 `R.ErrorCount>0` 猜真源）；`BuildVerifyReport` 六面单源供前置报告与 `--apply` 后 `R2` 共用，杜绝漏 CLI 追加面而谎报健康；区分「修复动作成功」与「会话整体仍不健康」。
- **预算限额/已用持久化（A05d/A05e/A05f，2026-12-10）**：`InitBudget` 设置限额后经既有 `SaveMeta`（`WriteAtomic`）落盘 `budget_tokens_limit`/`budget_tools_limit`；`InitBudgetPreserveUsage` 只换上限、保留 `TokensUsed/ToolsUsed`（resume/运行中限额重配用），`InitBudget` 仅限新账户（已有用量时 fail-closed 拒绝，避免 events 对账把旧用量复活）。`SnapshotMetaLocked` 同一次写落 `budget_tokens_used`/`budget_tools_used`（reserved 不持久化）；`LoadSession*` 恢复限额与已用，并倒序扫描事件窗末条有效 `budget_updated`，与 meta 取 max（`FlushPendingOutside` 先写 events 后写 meta 的崩溃窗口不回退用量；坏/旧事件不阻断）；`TRuntimeBudget.BindSession`/`SetBudgetLimits` 走 preserve 变体，续跑不重置账户。只读装载变体（`LoadSessionReadOnly`/`LoadSessionByIdReadOnly`/`LoadSessionByIdInWorkspaceReadOnly`）不写 meta；`usage` 用只读变体，A05g 起以会话 budget（meta 限额 + 恢复并对账的已用）为主源输出 `remaining=limit-used` 与 used/limit 四字段；meta 无持久限额的旧会话回落末条 `budget_updated` 快照（used+remaining 推 limit）；限额 0 不冒充已知。门测 `test_session` `A05d budget limits persist/reload` + `test-usage` 重绑定保留 + `check-usage`（meta 限额/事件优先/无事件回落/清限负控/连续两轮 analyze 后 used=82、remaining=18/stale meta 对账/零写字节比对）。
- **BudgetCommitReserved** → 可选 `budget_updated` Event（用量可观测）  
- **Terminate** → `session_state` Terminated + Load 恢复 life  
- **增量重放预研（2026-08-14 登记，P2）**：`LoadEventsSince(home, workspaceKey, id, afterSeq)` / `ApplyEventsSince(session, events)` —— 按 `afterSeq` 追尾重放，供多连接追尾（server S13 已有 reload 判定）与 resume 用量回放复用；**接口形状预留、不排期**（避免 server 侧重造）  
- **Bind/UnbindWorktree** → `workspace_changed` Event；Load `ApplyBindFromEvents` 恢复绑定  
- **Hidden**：meta.`hidden`；`ListSessions`/`FindRecent` 默认过滤（对标 grok `is_hidden`）  
- **ForkSession（刀 18）**：物理复制父 `events.jsonl` 到分支点（含）为新会话；事件保留原 id/ts（可审计）；新会话内存状态经 `LoadSessionById` 重载——events 单一真源重建，与 Load 路径一致；同父 WKey 桶（父实际 workspace key）；分支点缺失 → `ESessionOpFailed`；源轨含非许可 kind（未知相位）→ `ESessionOpFailed`（白名单 `IsForkAdmittedKind` = 已知相位谓词，未知 kind 不默许携带）
- **F-series 分支查询/预览/命名 fork（`code888.session.core`，FH-B 签名节；TUI 经门面取用，不直连 core）**：
  ```pascal
  function ForkSessionEx(const AHome, ASourceId, ABeforeMessageId, ATitle: string): TSession; // ATitle='' 即 Src.Title+' (fork)'；旧三参 ForkSession 薄转发，server/CLI 零改
  function ForkPreview(const AHome, ASourceId, ABeforeMessageId: string; out P: TForkPreview): Boolean; // 零写盘；与 ForkSession 同错字面，不抛错，以 Boolean+Err 返回；TForkPreview{Found,Keep,Total,Admitted,Bytes,Err}
  function ListForkChildren(const AHome, AWorkspaceKey, AParentId: string): TSessionMetaArray; // 同桶 parent 链一跳，含隐藏；读侧抽出供归档/分支列表复用
  procedure CollectForkDescendants(const AMetas: TSessionMetaArray; const ASeedId: string; out AIds: TStringArray); // 单快照 fixpoint，与归档 BFS 同序；结果含 Seed 自身
  function SessionEventScanLines(const ALines: TStringArray; const ABeforeMessageId: string; AEnforceAdmitted: Boolean): TSessionScanResult; // 行扫描零写盘不抛错，由调用方定失败语义；TSessionScanResult{Outcome:ssoOk/ssoBadJson/ssoKindRejected,Keep(物理行 1-based 含空白),Total(非空行数),ErrLine,Err}
  function SessionEventPrefixBody(const ALines: TStringArray; AKeep: Integer): string; // 行原文逐行 + #10，空白行保留，与 Keep 同口径
  ```
  不变量：预览与执行同错字面（`not found/rejects kind/no events` 三前缀）；fork 写侧经 core，TUI 只读预览经门面；白名单谓词作调用前断言（见 §6.6.1）。书面分歧（FH-F G12 结论，2026-10-05；二选一取书面分歧）：fork 扫描保持严格语义（遇坏行即止：坏行在分支点之前即 `ssoBadJson→SessionCorrupt`，坏行在分支点处/前即分支点不可达 `not found`），与 `LoadEventsFromDisk` 的 W1 torn-tail 愈合（尾行截断形 + 文件不以换行结尾即丢尾自愈）有意分歧——Load 是读恢复（丢 torn 保可用），fork 是写复制（坏字节进新会话即污染真源，宁失败不复制）；门测 `F torn-tail scan vs load divergence`（同文件 Load 绿 + Preview/Fork 红 + 无残留）；用户指引：fork 报坏行/`not found` 且已知崩溃半写时，先 resume 该会话（Load 自愈落盘）再 fork。并发语义：同源并发双 fork 各得新 id + parent 同源 + 互不覆盖（串行双调门测 `F concurrent double fork`；真并发不加锁，`WriteAtomic` per-session 新目录天然无冲突）。诚实结论（FH-E，docs-only 二选一取后者）：会话数 <100（`kFtsIndexUseThreshold` 未达）时全局搜索经 `Fallback` 回退为本会话逐行召回（门测 `F search below 99 empty` + `f-search-run-below-threshold-source`）；计数行不区分会话/节点源（`PhaseText` 五分支门测锁定）；改计数文案区分源另立项。
- **F-series 双会话比较（`code888.session.export`，FH-B 签名节；结构 tool 名序列 + 文本消息序列双面，独立 LCS）**：
  ```pascal
  function SessionDiffStrings(const ALeft, ARight: array of string; out AStats: TSessionCompareStats): TSessionCompareItems; // 公共前后缀剥离 + 中缀 DP，n·m>1e6 降级左删+右增；与 tui.tree.TuiDiffSubtree 同形域不同故各一实现（阈值互链见 FH-F）
  function SessionToolNames(const AHome, ASessId: string; out ANames: TStringArray; out AErr: string): Boolean; // 空名跳过；fail-closed
  // H12（2026-11-26 全仓审查，越界写崩溃）：容量**按 part 总数**分配，不按消息数。
  // 一条 assistant 消息可含多个 pkToolUse（折叠时每个 tool_use_end 追加一个），
  // 旧实现 SetLength(ANames, MessageCount) 却按 part 递增写 ⇒ N > MessageCount 时
  // 越界写（-O1 -gl 无 -Cr 下实测 Runtime error 216 堆破坏/进程崩溃）。
  // 现两遍扫描（先算 part 总数定容量、再写入），并加 `if N >= LCap then Break` 守卫。
  // 门：TestSessionToolNamesMultiToolPerMessage（单消息 20 个 tool_use，MessageCount=2）
  function SessionMessageTexts(const AHome, ASessId: string; out ATexts: TStringArray; out AErr: string): Boolean; // 一消息一条（多 pkText 以 #10 拼接）；消息轨内存窗口径
  function SessionCompareSessions(const AHome, AIdA, AIdB: string; out AToolStats, ATextStats: TSessionCompareStats; out AToolItems: TSessionCompareItems; out ATextItems: TSessionCompareItems; out AErr: string): Boolean; // 双面独立提取 + 独立 LCS；任一失败即 False + Err，无半输出
  function SessionCompareSessionsByTexts(const AHome: string; const ATextsA: array of string; const AOtherId: string; out AToolStats, ATextStats: TSessionCompareStats; out AToolItems: TSessionCompareItems; out ATextItems: TSessionCompareItems; out AErr: string): Boolean; // 本树文本 vs 他会话文本（跨会话 diff 数据源；TSessionCompareOp=scoKeep/scoDrop/scoAdd，TSessionCompareStats{Total,Kept,Dropped,Added}）
  ```
  不变量：任一提取失败即 `False + AErr`，无半输出；消息轨为内存窗口径 2000（与 meta 同口径）。自比语义：工具面全零（无工具调用时）+ 文本面全 keep（序列相等）；无差异空态由调用方经 `Total=Kept`（`Dropped+Added=0`）画 `'no differences'`（TUI S44 同文案；门测 `F cross-diff self-empty`）。
- **DeleteSession**：硬删会话目录（不碰 worktree 物理树）  
- **R898（2026-11-03）异常分档**：`LoadSession` 原先把「目录存在但 `meta.json` 与 `events.jsonl` 都不存在」也抛 `ESessionNotFound`，把**数据损坏**说成 **id 不存在**；现改为 `ESessionCorrupt`（CLI 退出 **2** 而非 **1**）。判据：目录不存在 → NotFound；目录在且两持久文件都没了 → Corrupt；目录在、meta 缺失/损坏但真源完好 → 正常重放加载（**0**）；events 有坏行 → Corrupt（既有）。门测 `test_session` `ERR empty dir is corrupt (R898)`。
- **CountEventLinesOnDisk**：磁盘非空行探针；**DiskHasMoreEvents 按全量语义**：优先 `meta.event_count`（=`FEventTotal`）>`ALoaded`，meta 缺失/损坏才回退行数探针；`ALoaded` 应传全量口径（meta/`FEventTotal`/WAL 行数），**禁传内存窗口 `EventCount` 作总数比较**（截窗会话会误判历史完整性）
- **只读 cursor（R3 L1a，`code888.session.cursor`）**：`SessionEventCursorFind` 仅 `ReadFileLines` + `TryEventFromJSON` + payload `id` 比对，零写盘（不截盘、不愈合 torn-tail）；返回命中行的磁盘物理行号（含空白行计数，与 `ForkSession` Keep 同口径），未找到/空参/非法 id/缺文件/读异常即 `0` 不抛；遇坏行即止（返回已见前缀，未见即 `0`），严格坏行语义仍走 `ForkSession`/`LoadSession` 的 `ESessionCorrupt(line)` 路径；行号非内存窗口下标，窗口外 id 仍可定位  
- **R33 语义历史页（I01a-l 前置）**：`OpenSessionHistoryReader` 读取 `events.jsonl` 的不可变打开时字节前缀（64 MiB 硬上限），不创建/更新 `meta.json`、`events.idx` 或其他旁车；打开期间复用 WAL writer lock（仅读已有 lock 文件），后续追加不进入该 reader。先用 `code888.session.pure.FoldSessionEventViewsHistory` 复用唯一 compact/rollback reducer 选出存活 payload view，再在 `ReadPage` 页边按需物化 `TMessage`。每页最多 256 条、4 MiB payload 源字节；单条超预算 fail-closed 且游标不推进。游标带 reader token 与投影位置，外部不可伪造跨 reader 使用；成功页是幂等可重放的，终页返回空页 + `more=false`。坏事件信封在打开时报 `ESessionCorrupt(line)`，坏消息 payload 在到达对应页时返回错误。R34 补齐空持久会话：无 WAL 时，meta 必须有效且显式包含整数 `event_count=0` 与 `message_count=0` 才返回空 reader；计数缺失/类型错误/非零、meta 缺失/损坏均失败，读取不创建 WAL 或修改 meta。facade 导出 `TSessionHistoryMessageList` 及 `kSessionHistoryMaxPageMessages/kSessionHistoryMaxPageBytes`，复用原类型/常量。ACP 由 R36 的预检计划借用 reader 两遍读取，计划先释放、reader后释放，重试只复用同一固定快照；R37 的 ACP 取消检查位于 reader 页调用边界、批次和发送间，reader API/页预算及其有界打开/fold保持，计划失败/取消先于 reader 释放；session API/页预算保持，跨页全量预检与 wire 预算属于 [`../ide/ACP.md`](../ide/ACP.md)；CLI/config/存储格式无需迁移。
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
  （可恢复性；失败则不动轨迹）；`RollbackTo(id)` 回到指定点。 **H11（2026-11-26 全仓审查，静默数据丢失）**：文件索引**截断**（>1024 脏文件时 `FilesTruncated=True`，索引仍 fail-open 诚实）时，回滚第 2 步「删除检查点后新建的未跟踪文件」必须**整体跳过**——旧实现仅判「dirty 且未 tracked 且不在 `CP.Files`」，于是第 1025 个起、**检查点之前就存在**的未跟踪文件也被当「后建」删除，且无快照可恢复（已端到端复现）。截断时无法区分「后建」与「既有」，故抉择为「宁可留下后建，不可删既有」。门：`TestCkptRollbackTruncatedKeepsPreexistingUntracked`（1030 个真实脏文件、索引封顶 1024、既有未跟踪文件必须存活）。 **M32（2026-11-26 全仓审查，路径穿越）**：检查点 meta 的 `rel` 必须校验——绝对路径或含 `..` 段时，回滚会用它拼 `ResolvePath` / `CheckpointDir` 路径 ⇒ `Existed=true` 从仓库外拷入（任意写）、`Existed=false` 删除任意文件。现反序列化即 fail-closed 拒绝（整份 meta 作废，不静默跳过单条）；`TryCheckpointFromJSON` 已从 implementation 段提升到 interface 供门测直驱。门：`TestCkptRejectsUnsafeRelPath`（正控相对路径 + 绝对/`..`/中间 `..` 三反控）。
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
- **FTS 检索**（M-P2F1 R-G29，2026-10-10）：`FindCheckpoints` 摘要面倒排
  （label + 文件 relpath；快照文件内容不进索引，双轨分离，借 grok
  `Meta 轻量 picker + 本体点查`；拒 codex rg 子进程全文；实现不 `uses`
  对照仓）+ `fts.json` 缓存（{version:1, docs:[{id,text}]}，原子发布，
  D19 同 doctrine）+ 查询 AND 首选空即 OR 兜底（借 grok 查询形）+
  召回上限 50 + 空 query 即全量列表 + 缺失/损坏/版本失配即重建 +
  重建失败即线性回退全扫（fail-open 永不抛 False）。
- **每 prompt 落点**：runtime `cluster.RunTurn` 顶部（用户消息已 admit，
  工具零生效前）+ `SetCheckpointPerPrompt`（默认关 = 零行为变化）+
  `SetCheckpointHost`（`TRuntimeCheckpointHost`：root + 懒 git，异常转
  False，`IsTracked` 不确定取 True 永不误删）。
- **产品入口（T-32，2026-10-29）**：CLI `session rewind --session <id>
  --to <n>` 与 TUI `/rewind [<n>]` 已接 `RollbackTurns`——`--to` = 保留前
  n 个 user turn（0 = 全丢），内部换算「丢末尾 N」；成功追加
  `checkpoint_rolled_back` + pre-rollback 点，`events.jsonl` 不改写。
  生产入口当前以 nil host 建 manager → 轨迹回滚
  （`fs_restored=false/git_restored=false`），FS/git 联合恢复仍待 host
  装配面；CLI 退出码 0/1/2，TUI 忙/越界/无会话 `False`+原因。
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
  JSON 合法；干净文本逐字节一致；计数回注）。**R933**：扫描器正源
  `shared.redact` 扩为 ⑤ 类（secret 键 / Bearer / PEM / 裸 provider-VCS-云密钥与
  裸 JWT / URL userinfo + 敏感查询参数），详见 `shared/CONTRACT.md` §1；
  `session export` 行级 `SanitizeText` 因此覆盖工具结果/提示词里裸出现的
  `sk-`/`xai-`/AWS/GitHub/GitLab/Slack/Google 令牌、`eyJ...` JWT、
  `https://user:pass@host` 与 `?access_token=...`。门测 `R933 export redacts
  vendor+url` 用真实 `ExportSessionToJson` 断言秘密零出现、marker 出现、
  JSON 合法、`redactions>=2`。
- **导出**：`ExportSessionToJson`（`ExportDoc{version:1,session,workspace,
  sanitized,redactions,destination,events[]}`；坏行/8MB 超限 fail-closed
  无半文档；`destination=link` 先过三态门）。
- **三态**：`TShareMode` + `ResolveShareMode`（空=manual；未知→disabled+
  理由）+ env `CODE888_SHARE` 覆盖；`ShareLinkAllowed`（file 恒放行，
  link 三态恒拒各给其理由）。
- 门测：`tests/session/test_session.lpr` **+8**（JSON 对/env 对/
  Bearer+PEM 双形/干净一致/脱敏往返/raw 保留/缺席 fail-closed/三态骨架）。
- **分页导出**：`ExportSessionToJsonPaged`（Y-T1 加法；`afterSeq/limit` keyset +
  `events_count/total/more/next_seq` 包络；`limit<=0` 即全量，`afterSeq<0` 钳 `0`；
  `Next=afterSeq+本页行数`，`More=total>Next`；尾后终端页（`afterSeq>total`）即空页 +
  `more=false` + `next` 回显 `afterSeq`，与 `SessionEventListPaged` 同约定；
  分页两阶段诚实语义——Phase 1 经 `CountEventLinesOnDisk` 探 `total`，
  Phase 2 流式到页满即停（跳行只判空行边界不解析，仅页内行 `TryJsonParse` 校验，
  页外坏行不 fail 页；窗内坏行 fail-closed 无半文档；全量路径整文件校验旧语义保持）；
  8MB 分段 guard 按实际读取字节累积；空 WAL 回退内存快照分页）。
  旧全量入口 `ExportSessionToJson` 为薄转发（`afterSeq=0/limit<=0`）。
- 门测：`test_session` Y-T1 三腿（`TestExportPagedKeyset` 页链 + total/more/next 一致 +
  全量等值；`TestExportPagedEarlyStopHonest` 大页早停 + 窗内坏 fail-closed +
  窗外 torn-tail 自愈 + 全量遇坏 fail-closed；`TestExportPagedBeyondTail` 尾后终端页锁定）。

### 6.3.4 导出错误三元单源（P2-151，2026-10-12；§6.3.3 后追加，只增不改旧节）

> 范围：export 导出错误三元九处手写（ExportSessionToJson + SessionToolNames + SessionMessageTexts 三函数各 invalid/not-found/unreadable 一腿；export read/超大/extract 诸腿分属它形不动）。收敛：立 export 叶常量三前缀唯一文本环 + 三纯函数 `ExportInvalidSessionText` / `ExportNotFoundText` / `ExportUnreadableText`（纯字面转调 inline，同单元内零新依赖边），九腿同词消费 + 门测 session 纯面直测一腿（`test_session` 165→166：三纯函数确定 + 字面全串三钉住 + 真路缺席/非法六腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/145 前缀后缀会话必需单源先例（本刀只收导出错误三元残留，不断言新语义，不另立对照）。

- **门测**：`test_session` 166/0/0。

### 6.3.5 导出残留六件单源（P2-152，2026-10-12；§6.3.4 后追加，只增不改旧节）

> 范围：export 残留六腿各一处手写（ExportSessionToJson share-link/read/too-large/corrupt 四腿 + SessionToolNames tool-extract 一腿 + SessionMessageTexts msg-extract 一腿；P2-151 三元九腿分属它环不动）。收敛：立 export 叶常量六前缀唯一文本环 + 六纯函数 `ExportShareLinkRefusedText` / `ExportReadFailedText` / `ExportTooLargeText` / `ExportCorruptText` / `ExportToolNamesFailedText` / `ExportMsgTextsFailedText`（纯字面转调 inline，同单元内零新依赖边），六腿同词消费 + 门测 session 纯面直测一腿（`test_session` 166→167：六纯函数确定 + 字面全串六钉住 + 真路 share-link 拒腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-151 导出错误三元单源先例（本刀只收导出残留六件，不断言新语义，不另立对照）。

- **门测**：`test_session` 167/0/0。

### 6.3.6 share 名称理由单源（P2-153，2026-10-12；§6.3.5 后追加，只增不改旧节）

> 范围：share 九腿手写（ShareModeName 三名 + ResolveShareMode 归一双因/未知复合句三腿 + ShareLinkAllowed link 三因；P2-151/152 错误环分属它环不动；ParseShareMode 比对腿为匹配非生产，保持字面直比另刀再议）。收敛：立 share 叶常量十件唯一文本环 + 纯函数 `ShareUnknownModeText`（纯字面转调 inline，同单元内零新依赖边），九腿同词消费 + 门测 session 纯面直测一腿（`test_session` 167→168：名称三钉住 + 未知复合句确定全串钉住 + link 三因全串钉住 + 真路归一双因/未知腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-151/152 导出错误三元/残留六件单源先例（本刀只收 share 名称理由残留，不断言新语义，不另立对照）。

- **门测**：`test_session` 168/0/0。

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

- rewind 文件快照（`fs_restored` 真恢复）仍后移；轨迹 rewind 已由 T-32 接
  CLI/TUI（`--to <n>` / `/rewind <n>`），生产入口保持诚实 nil host  
- feedback、compaction_checkpoints 目录结构  
- state_db 类二级索引（可学 codex，等列表规模需要再加）  
- CLI 旗标语义已 **D23** 冻结（见 [`../cli/CONTRACT.md`](../cli/CONTRACT.md) §6）；本模块提供 Load/List/「最近」序（`meta.json` 更新时间）  
- 按**标题**模糊 resume（grok 能力）**后移**
- 真指针 fork（`history_base` + 环 lineage 防环）与冷 `.zst` 压缩**后移**：本轮 fork 保持物理复制（O(n)，跨 root 简单），meta `parent_session_id` 溯源保留；白名单谓词作调用前断言。fork/搜索/对比生产硬化单源见 `docs/remediation.md` F-series 章（FH-series；含分支查询/预览/命名 fork/双面比较/简表门面签名节索引，见本文件 §6.3/FH-B、§6.6.2/FH-C）。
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
  映射覆盖全部 25 种 `EK_*` 常量，未登记 kind 显式归 `unknown`（不断言、不丢弃，wire 兼容未来 kind）。
  D 章 T4：`EK_SCHED_SHED` / `EK_SCHED_PEAK` 归 `session` 相位（运行态操作信号；
  只审计不恢复，席位语义见 diag `KillRecoveryAction`）。
  E-T7：`EK_WORKFLOW_JOURNAL` 归 `session` 相位（工作流 journal 落轨；只审计不恢复）。
- 冻结规则：任何成员增删改序必须先修订本节，再改单元（门测序数钉住，改即红）。
- 消费者（K8 工具契约错误 kind 输入、K17 事件相位）只读本单元，不自建第二套分类。
- 本刀不碰 `code888.session.phase`（冻结保持；新增语义只进 `session.core`/`session.index`/`session.presence` 纯函数）。

### 6.6.1 耐久与确认（K6 会话耐久；`code888.session.core` + `session.presence` 薄面）

- 掉电契约：`events.jsonl` 追加写 + 按 `EventSyncBatch` 攒批 `Sync` 为唯一耐久点；`meta.json`/fork 拷贝经 `WriteAtomic`（临时文件 + rename，半写不可见）；历史行永不就地改写（压缩/回滚均为追加 marker + 内存 fold）。本刀不改落盘路径、不引入 actor 模型。
- 确认模式 `TAckMode = (amFireAndForget, amAwaitAck)`：`amFireAndForget` = 批量刷盘（`FlushPendingOutside(False)`，Sync 按批攒）；`amAwaitAck` = 本次必达盘（`FlushPendingOutside(True)`）。纯判定 `AckNeedsSync(AMode)`（AwaitAck 即 True）。
- 屏障为脏文件谓词（pure）：`BarrierNeedsSync(APendingLines, AMetaDirty, AForceSync)` = `(APendingLines > 0) or AMetaDirty or AForceSync`；仅脏时 Sync（干净 + 非强制即零 IO）。组合查询 `AckQuery(AMode, APendingLines, AMetaDirty, AForceSync)` = `AckNeedsSync and BarrierNeedsSync`。
- 确认路径 `TSession.FlushAndAck(AMode)`（thin）：`AckQuery` 真即 `FlushPersist`（强制 Sync）并返 True，否则零 IO 返 False；失败语义与 `FlushPersist` 一致（`ESessionOpFailed` + 恢复建议）。`session.presence.PresenceBarrierNeedsSync(AHasPending, AForceSync)` 为同语义薄别名（presence 无 meta 脏位）。
- ACP 侧不得直接依赖 `nextpas.core.session.core.TAckMode`：`code888.session` facade 提供 `TAckMode` 类型与 `SessionAwaitAckMode` 命名构造器，host 用其调用 `TSession.FlushAndAck`，使确认语义沿唯一 session facade 暴露。
- 目录 OwnerOnly 为纯检查（pure，无 IO）：`IsOwnerOnlyMode(AModeBits)` = 低 6 位（group/other，掩码 `$03F` 即八进制 `077`）零位。执行侧仍经既有 `MkdirAll` + 落盘权限，纯检查只作门测与调用前断言，不替代 umask/acl。
- Fork 许可谓词（pure 委托 phase，不改复制路径）：`IsForkAdmittedKind(AKind)` = `ClassifySessionEventPhase(AKind) <> sphUnknown`（相位映射为单源，未知 kind 返 False；wire 兼容未来 kind 但 fork 不默许携带；真源 `events.jsonl` 复制逻辑不动，谓词仅作调用前/门测断言）。
- W2 内建裁决：`System.Length/High/SetLength/Copy/Delete/Pos/Chr/Ord/IntToStr` 等 FPC 语言内禀 + `LowerCase/Trim` 字符串内禀为惯例豁免（`uses` 合规已满足 core-only；`Classes/SysUtils` 显式引用仍零容忍，由 `scripts/check-modules.sh` 锁定）。core 出词法/路径 facade 后再委托替换。
- W2 search 单入口：TUI 全局搜索经门面 `TrySessionFindBrief` 三字段投影（`index.SessionIndexFind/List` 保留全量表单源，TUI 不直调）；`FtsShouldUseIndex/FtsCapHits` 纯阈值经门面薄转发。

### 6.6.2 FTS 纯切片（K7；`code888.session.index` 单源，无 SQLite）

- 分词 `FtsTokenize(S)`（pure）：core `text.*` 无词法分词 facade，故用文档化 ASCII 回退——小写归一 + 非 `[a-z0-9]` 切分 + 长度 `< kFtsMinTokenLen(=2)` 丢弃；空串即空数组。core 出分词 facade 后可替换实现，契约（小写/alnum/最小长度）不变。
- 打分 `FtsScoreBM25Lite(ATermFreq, ADocLen, AAvgLen, ADocCount, ADocFreq)`（pure，无 `Math` 依赖）：BM25-lite 对数无关线性近似（`k1=1.2, b=0.75` 单源常量；`idf=(N-df+0.5)/(df+0.5)`，`lenNorm=1-b+b*dl/avg`，`score=idf*(tf*(k1+1))/(tf+k1*lenNorm)`；非法输入（`tf<=0`/负数/零平均）即 0，不抛）。非完整 BM25（无 `ln`，不断言跨实现可比），仅作召回排序启发。
- 打分排序查找（M-P2F2 R-G30，2026-10-10；Y-T3 诚实化，2026-10-14）：`SessionIndexFindRanked` 同召回集 + 分词 + 打分降序 + 召回帽；零分项保序缀尾；空 query 即全量；损坏语义与 `SessionIndexFind` 同（读侧重建）。打分真词频 + 真均长（同 token 在 hay token 集内计数、上限 `kFtsMaxTermFreq=32` 钳制；`ADocLen` 单遍实长、`AAvgLen` 复用已算均值；`df` 为 token 级集合比对；hay 侧同样 `FtsTokenize+Stem` 双侧同 stemming；召回 `>kFtsRankPresortCap=200` 先截候选再精排；`unicode61` 打底、CJK n-gram 仅留 `ACjkNgram` 参数位不实现完整词表），零命中即空，不回退改谓词。**T-15 接活（2026-10-27）**：生产召回统一走该函数——`TrySessionFindBrief`（库 ≥100）与 `CollectSearchMatches`（库 ≥100 索引腿）直调；`FindRanked` 退出「门测直驱」状态，`FtsTokenize/FtsScoreBM25Lite` 随之为生产活路径。
- 索引流式检索（T-15，2026-10-27）：`SessionIndexSearch(AHome, AWorkspaceKey, AQuery: string; AIncludeHidden: Boolean; AMaxMatches: Integer; out AOrdinals): TSessionMetaArray` 首选边车行流式召回 + 早停；`AOrdinals[i]` = 命中在**索引快照**（含隐藏行）中的行号，供上层换算全量表下标；`AMaxMatches <= 0` 即无界，`> 0` 即精确前缀（与无界同序，顺序扫描天然稳定）；空 query 即快照原序全量（隐藏按参数过滤，行号仍占全表位）。谓词与 `SessionIndexFind` 同源（`SessionMetaMatchesQuery`）。
- 预筛精确性（T-15）：needle 经 `LowerCase(Trim)` 后若为纯 ASCII 可打印（`#32..#126`）且不含 `"`/`\`，JSON 转义不改变其字节形（core `text.escape` 仅转义 `"`、`\`、`<#32`、DEL），故「原始行含 needle 子串」是「谓词命中」的必要条件——跳过不含 needle 的行零漏召回；含 needle 的行仍逐行全解析。查询含非 ASCII / `"` / `\` 即全程全解析（零漏召回优先）。坏行、坏信封（首 `{` 尾 `}` 不成立，含 torn tail）、空 `id` 行均判 stale → 回退 `SessionIndexList` 真源并 best-effort 回填边车（仅 json 可读且非空时覆盖，禁空快照覆盖有效边车）。索引行（json 与边车同口径）必须带非空 `id`，空 id 行按损坏处理，防止幽灵条目与行号错位。
- 损坏重建谓词（pure）：`FtsNeedsRebuild(AVersion, AExpectedVersion, AParseOk)` = `(AVersion <> AExpectedVersion) or (not AParseOk)`；`SessionIndexList` 既有“读失败即 `SessionIndexRebuild`”分支与该谓词同真值（旧档无索引自动重建不变）。
- 召回与定位阈：`kFtsRecallMax = 50`（`FtsCapHits(ATotal)` 上帽）；`kFtsIndexUseThreshold = 100`（`FtsShouldUseIndex(ASessionCount)` = `>= 100` 时走索引路径，否则直扫亦可；阈值仅作调用方选路建议，不改真源）。
- 简表门面双通道（FH-B 签名节；去留/分工冻结见 remediation FH 章 FH-C，本节只记事实）：
  ```pascal
  function TrySessionFindBrief(const AHome, AWorkspaceKey, AQuery: string; AIncludeHidden: Boolean; out Err: string): TSessionBriefArray; // Y-T2 对称后：空 query 走分页首面；未达阈（<100）走真源单快照同谓词同帽（与 CollectSearchMatches 同形），达阈走索引缓存；空 home/key 即 Err；生产调用方 server.presence
  function SessionFindBrief(const AHome, AWorkspaceKey, AQuery: string; AIncludeHidden: Boolean = False): TSessionBriefArray; // 兼容保留：经 Try 转发，Err 转 ESessionOpFailed；空数组且不抛=成功无命中
  function GlobalSearchSessionHits(const AHome, AWorkspaceKey, AQuery: string): TGlobalSearchSessionHits; // 经 CollectSearchMatches（ListSessions 单快照 + SessionMetaMatchesQuery 内存过滤；未达阈走真源直扫，达阈首选索引快照）；阈值只选路不抑制结果（与 Try 同形同谓词同帽，Y-T2 对称收敛）；空参即 nil；调用方回退 Fallback 保留给 Err/零命中；失败抛 ESessionOpFailed；生产调用方 TUI nodemodal.GlobalSearchFetchIds
  function GlobalSearchSessionBriefs(const AHome, AWorkspaceKey, AQuery: string; out Err: string): TSessionBriefArray; // 与 Hits 同快照同谓词同帽同隐藏口径，只增三字段投影（id/title/updated；TSessionBriefArray）；Err<>''=失败
  ```
  不变量：两通道匹配谓词同源（`SessionMetaMatchesQuery`，Needle 由调用方预折叠 `LowerCase(Trim)`；空 needle 即 True；隐藏由调用方按需过滤）；`SessionIndexFind` 空 query 即全量索引列表（无帽，调用方自负）；`FtsTokenize` 经 checkpoint 活边（`CkptFtsTokenize` 薄转发）+ `FtsScoreBM25Lite` 经 `FindRanked` 打分（Y-T3 真词频 + 真均长）；`FindRanked` 生产调用方 = `TrySessionFindBrief` 与 `CollectSearchMatches`（T-15 接活，2026-10-27），`SessionIndexUpdate` 经新建/fork/rename 增量 upsert（Y-T5）；`SessionIndexSearch` 的 `AOrdinals` 对索引全表（含隐藏行）计位，调用方以 `ListSessions(...,True)` 快照解释。折叠口径对照表（FH-E）：
  | 面 | 函数 | 折叠口径 | 例 |
  |----|------|----------|----|
  | meta | `SessionMetaMatchesQuery`（id/title） | FPC `LowerCase` ASCII 形（CJK 逐字节透传可命中；ß 不折 ss；NFD 不归一） | `BASH→bash` 命中；`STRASSE→2`（含 `strasse lower`）；CJK 子串可命中 |
  | 回退 | `GlobalSearchFallback`（逐行） | core `text.unicode.UTF8ToLower`（与树内同判据，上限 `FtsCapHits`） | 同上（门测 `f-search-fallback-fold` + `f-search-fallback-unicode-fold`） |
  | 树内 | `TuiSearchTree`（SearchText 全文） | core `text.unicode.UTF8ToLower` 逐码位 simple lowercase + 连续子串（`test_tree` 钉 ß≠ss/NFD miss/CJK；ASCII 快速路径等价） | 树内为准（S43）；meta/回退未达 Unicode 级为书面差异（标题/行级召回 vs 全文级定位，阈值下“全局搜索”实为本会话召回，见 FH-E 诚实结论） |
  | 检查点 | `CkptFtsTokenize`/`CkptFtsMatches`（摘要 label/relpath） | `FtsTokenize` 单源薄转发（`LowerCase` ASCII 形，与 meta 阵营同口径；匹配侧仍 `LowerCase`，对照表内） | 与 meta 同判据（Y-T6 补行，零行为改） |
  | 打分召回 | `SessionIndexFindRanked` hay 侧（title/id） | `LowerCase` 归一后 `FtsTokenize+Stem` 双侧同 stemming（Y-T3；hay 侧同样分词后集合比对，非 raw 子串） | meta 阵营（Y-T6 补行，召回只增不减，raw 保底保持） |
- 去留冻结（FH-C 结论，2026-10-05；三选一取 ③ 书面保留，无第四态）：`FtsTokenize/FtsScoreBM25Lite` 保留为死代码——保留原因：分词/打分语义待 core 全文分词 facade（bridge §6.10 GQ1）到位后一次性接线，本轮不动召回语义；调用方：门测（`test_session` Tokenize/Score 四用例）+ 本节文档；解冻条件：core 出分词 facade 或召回改排序（另立项，同步改门测 + bench + 本节）。**解冻（T-15，2026-10-27）**：召回已改排序并接生产——`FindRanked` ← `TrySessionFindBrief` / `CollectSearchMatches`，`FtsTokenize/FtsScoreBM25Lite` 经 `FtsBuildMatchQueries` 与打分循环成为活路径，「死代码保留」状态终止；后续改分词/打分须同步本节、`test_session` 四用例与 session bench 阈值。`SessionIndexFind`（json 缓存兼容路 + 门测/小库直查）与 `CollectSearchMatches`（真源单快照路，TUI 消费）书面分工保留：前者服务 server 侧 presence 快查与兼容调用（缓存可删，缺失/损坏读侧重建），后者服务 TUI 全局搜索（阈值选路 + 回退，索引腿改用 `SessionIndexSearch` 行流）；两者匹配谓词同源（`core.SessionMetaMatchesQuery`），互链注释见三处实现（core.pas 声明处 + index.pas 引用处 + session.pas 门面处）。写路径结论（Y-T5，2026-10-14）：读侧重建 + 写侧增量——新建/fork/rename 成功后 `SessionIndexUpdate` 单 peek 单 upsert（失败降级重建不变）；`ListForkChildren` 复用索引快照；批量归档不接（防 `O(n²)` 写放大）。事实行（T-15，2026-10-27）：session 召回路 `FindRanked` 生产直调（两处门面）/ checkpoint 路 `CkptFtsTokenize` 活边 / fork 单 upsert 已接线；索引腿召回带行号并与真源快照对账（`CollectSearchMatches` 对 `LOrdinals` 越界或 id 不符即整批弃用回退真源）。

### 6.6.3 两遍压缩纯切片（K7；`code888.session.index` 单源，`runtime.compact` 语义不动）

- 策略 `TTwoPassPolicy{KeepLast, MaxHeadChars, PruneTools}` + `DefaultTwoPassPolicy`（`KeepLast=12, MaxHeadChars=0(=不限), PruneTools=True`；与 `runtime.compact` 溢出保留 12 同口径）。
- 选择 `TwoPassSelect(AMsgCount, AKeepLast)`（pure）：`KeepFrom = max(0, AMsgCount - max(0, AKeepLast))`（头部 `[0,KeepFrom)` 可压，尾部保留；空轨/超量即 0/钳制，不抛）。
- 装配 `TwoPassAssemble(ASummary, AKept, ADropped)`（pure）：`'summary:<n> chars|kept:<k>|dropped:<d>'` 形审计串（`n` 为摘要字符数；负数钳 0；空摘要仍带计数，不编造内容）。两遍即“先选后装”，本刀不改 `TSession.Compact`/`FoldKeep*` 执行语义。

### 6.6.4 S1 压力与 HeapTrc 门（F4；`TSSEBridge` 不在 session 域）

- `TSSEBridge` 锁竞争面归 `provider.http`，session 域不引桥、不造测试替身（分层：session 落盘仅 `fs+json+git+sync`，禁 `http`）。
- session 侧压力门为 HeapTrc 零泄漏应力：`tests/session/test_session.lpr` 常驻 `TestS1HeapStress`——默认 `1000` 追加 `× 4` 线程（`CODE888_SESS_STRESS_N` 可调；`<=0` 即回落默认；上限钳 `100000` 防误配），真实 `TSession` 路径（内存轨 + `FlushAndAck` 查询形），终态计数精确 + meta 可解析；`-gh` 构建下 `unfreed` 须为 0（HeapTrc 门由调用方构建旗标触发，测试本体不绑 `-gh`）。
- `benchmarks/session/bench_session_index.lpr` 本刀新建（Y-T6，2026-10-14）：分页首面 50 定位 / 检索 50 帽 / 事件分页三行 + `gen_100k.sh` 十万行夹具（落仓内可复现）；只进 `bench-check` 重门，不进轻门；阈值初值保守只挡 O(n²)/分配爆炸（见 `scripts/bench-check.sh` Y-T6 三行）。

### 6.6.5 纯规则叶拆分（N5；`code888.session.pure` 单源）

- 纯规则（`TSessionLife`/`TAckMode`/`TSessionBudget` + `ESessionError`/`EBudgetExhausted` +
  `SessionSummaryFromMessages`/`BudgetTokensRemainingOf`/`BudgetToolsRemainingOf`/`CheckBudgetFit`/
  `EmptySessionBudget`/`SessionLifeToStr`/`IsValidSessionId`/`AckNeedsSync`/`BarrierNeedsSync`/
  `AckQuery`/`IsOwnerOnlyMode`/`IsForkAdmittedKind`）实现单源 = `code888.session.pure`
  （L1 叶，无 IO/无锁/无时钟；仅 `nextpas.core.*` + `code888.protocol.types`，
  永不反指 `session.core`）；`session.core` 仅类型别名 + `inline` 薄转发，
  门面 `code888.session` 签名零变化。
- 保留/拆分：签名恒同；`kMetaLastUserBytes=288` 随实现下沉 pure 叶；门测定点不变。

### 6.6.6 运行层 intent journal 与崩溃续跑（T-32；`runtime.journal` 单源）

- **分职**：`events.jsonl` 仍是会话内容真源；`<PersistDir>/.run/journal.jsonl`
  只记运行意图（`turn_intent` / 终态 / `turn_abandoned` / `turn_resumed`），
  由 runtime 写、session 不读不写；session 模块不为它增加任何 API。
- **恢复折叠**：`session.checkpoint.DropResumePartial(ASession, AKeepMessages,
  ATurn)` 是 cli 侧唯一写入口（C1：cli 不直写消息轨）；内部走既有
  `TSession.DropRolledBack`，checkpoint id 形 `journal:<turn>`、label
  `resume_partial`、`fs_restored=false/git_restored=false`——只折内存轨并追加
  `checkpoint_rolled_back`，不改写历史。无残留（`MessageCount<=AKeepMessages`）
  零动作；返回丢弃条数。
- **与 E-T7 的边界**：`EK_WORKFLOW_JOURNAL`（workflow 域）仍只审计不恢复；
  本节的 intent journal 是 turn 级崩溃线索，二者事件种类、写者、恢复语义均
  不同，不合并、不互读。
- **门测**：`test_journal` 11/0/0；`test_phase1` T-32 e2e（kill -9 恢复链）；
  `test_session` 既有回滚/折叠腿零回归。

---

## 7. 与 server 门序交界（T7 冻结指针，目标 8）

多会话门序语义（session FIFO → 全局 lane、死锁自由、取消传播、C5-B Inbox64、gate 调参）的冻结正文见 [`../server/CONTRACT.md`](../server/CONTRACT.md) T7 行；本模块只保证 session 侧三件事：同会话跨连接串行（`TSessionGateTable` FIFO 排号语义）、`QueueDepth` 读面诚实、超限宁超限不断 correctness。两边措辞冲突时以 server 侧 T7 行为准。

## R723 capture 非仓文案单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` CaptureChangeSnapshot 三腿 `'capture: not a git repository'` 手写（ResolveScope 非仓一腿 + gitfile 边界一腿 + 无 Probe 一腿），改词须三改。收敛：立本单元 `kCaptureNotGitText` 叶常量唯一文本环 + `CaptureNotGitText` 纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 session 直测两腿（纯面全串钉住 + 非仓真路等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R723 + focused-gate R723 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 194/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R726 git 恢复失败文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` RollbackTurns/RollbackTo 双腿 `'checkpoint: git restore failed: '+GitErr` 手写，改词须两改。收敛：立本单元 `kCkptGitRestoreFailedPrefix` 叶常量唯一文本环 + `CkptGitRestoreFailedText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 session 直测一腿（`test_session` 194→195：纯面全串钉住；真路需 git 恢复失败面，文面由纯面覆盖）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R726 + focused-gate R726 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 195/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R727 无可丢文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` RollbackTurns/RollbackTo 双腿 `'checkpoint: nothing to drop'` 手写，改词须两改。收敛：立本单元 `kCkptNothingToDropText` 叶常量唯一文本环 + `CkptNothingToDropText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 session 直测一腿（`test_session` 195→196：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R727 + focused-gate R727 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 196/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R728 FTS 损坏文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` ReadFtsIndex 双腿 `'checkpoint: fts corrupt'` 手写（非对象一腿 + docs 非数组一腿），改词须两改。收敛：立本单元 `kCkptFtsCorruptText` 叶常量唯一文本环 + `CkptFtsCorruptText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 session 直测一腿（`test_session` 196→197：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R728 + focused-gate R728 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 197/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R733 超限 kind 单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` capture 四腿 `'capture-too-large'` kind 手写（tracked patch/track 文件/untracked 文件/总 patch），改词须四改。收敛：立本单元 `kCaptureTooLargeKind` 叶常量唯一文本环 + `CaptureTooLargeKind` 纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 session 直测一腿（`test_session` 197→198：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R733 + focused-gate R733 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 198/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R734 应用 kind 双单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` Apply 双 kind 手写（`apply-dirty` 两腿 + `apply-conflict` 四腿），改词须六改。收敛：立本单元 `kApplyDirtyKind`/`kApplyConflictKind` 双叶常量唯一文本环 + `ApplyDirtyKind`/`ApplyConflictKind` 双纯函数（同单元内，零新依赖边），六腿同词消费 + 门测 session 直测一腿（`test_session` 198→199：双纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R734 + focused-gate R734 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 199/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R735 丢弃非仓文案单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` DiscardChangeSnapshot 单腿 `'discard: not a git repository'` 手写。收敛：立本单元 `kDiscardNotGitText` 叶常量唯一文本环 + `DiscardNotGitText` 纯函数（同单元内，零新依赖边），单腿同词消费 + 门测 session 直测一腿（`test_session` 199→200：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R735 + focused-gate R735 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 200/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R736 应用非仓文案单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` ApplyChangeSnapshot 单腿 `'apply: not a git repository'` 手写。收敛：立本单元 `kApplyNotGitText` 叶常量唯一文本环 + `ApplyNotGitText` 纯函数（同单元内，零新依赖边），单腿同词消费 + 门测 session 直测一腿（`test_session` 200→201：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R736 + focused-gate R736 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 201/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R737 应用脏目标文案单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` ApplyChangeSnapshot 双腿 `'apply: destination dirty: '+…` 手写（tracked 一腿 + untracked 一腿，共享前缀），改词须两改。收敛：立本单元 `kApplyDirtyPrefix` 叶常量唯一文本环 + `ApplyDirtyText`/`ApplyDirtyUntrackedText` 双纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 session 直测一腿（`test_session` 201→202：双纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R737 + focused-gate R737 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 202/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R738 无管理者后缀单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` 三腿 `'capture|apply|discard: no git manager'` 手写（capture/apply/discard 各一腿，共享后缀），改词须三改。收敛：立本单元 `kNoGitManagerSuffix` 叶常量唯一文本环 + `NoGitManagerText` 纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 session 直测一腿（`test_session` 202→203：三纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R738 + focused-gate R738 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 203/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R739 应用二进制前缀单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` Apply 三腿 `'apply: binary …: '+Rel` 手写（section corrupt/too large/write failed 各一腿，共享前缀），改词须三改。收敛：立本单元 `kApplyBinaryPrefix` 叶常量唯一文本环 + `ApplyBinaryText` 纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 session 直测一腿（`test_session` 203→204：三纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R739 + focused-gate R739 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 204/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R740 捕获前缀文案单源（2026-10-15；只增不改旧节）

> 范围：`session.migration` capture 四腿 `'capture: …'` 手写（tracked patch/track 文件/untracked 文件/总 patch，共享前缀），改词须四改。收敛：立本单元 `kCapturePrefix` 叶常量唯一文本环 + `CaptureTooLargeText`/`CaptureTooLargePathText` 双纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 session 直测一腿（`test_session` 204→205：双纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 migration + tests 单文件 test_session + session CONTRACT R740 + focused-gate R740 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 205/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R741 检查点前缀文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` 四腿 `'checkpoint: … failed: '+…` 手写（snapshot copy/meta write/index rebuild/fts write 各一腿，共享前缀），改词须四改。收敛：立本单元 `kCkptPrefix` 叶常量唯一文本环 + `CkptText`/`CkptFailText` 双纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 session 直测一腿（`test_session` 205→206：双纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R741 + focused-gate R741 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R742 会话守卫文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` CheckSession 四腿 `'checkpoint: …'` 手写（nil session/id mismatch/not persisted/dir mismatch 各一腿，共享前缀），改词须四改。收敛：复用 `kCkptPrefix` + `CkptText` 纯函数（R741 已立，零新依赖边），四腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：双纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R742 + focused-gate R742 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R743 提交审计文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` 双腿 `'checkpoint: … failed: '+E.Message` 手写（stage commit/audit event 各一腿，共享前缀），改词须两改。收敛：复用 `kCkptPrefix` + `CkptFailText` 纯函数（R741 已立，零新依赖边），两腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：双纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R743 + focused-gate R743 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R744 归档三腿文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` ArchiveSession 三腿 `'checkpoint: … failed: '+E.Message` 手写（list for archive/detach/archive move 各一腿，共享前缀），改词须三改。收敛：复用 `kCkptPrefix` + `CkptFailText` 纯函数（R741 已立，零新依赖边），三腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：三纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R744 + focused-gate R744 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R745 文件恢复三腿文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` RestoreCheckpointFiles 三腿 `'checkpoint: …'` 手写（remove created/restore file/remove untracked 各一腿，共享前缀），改词须三改。收敛：复用 `kCkptPrefix` + `CkptFailText`/`CkptText` 纯函数（R741 已立，零新依赖边），三腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：三纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R745 + focused-gate R745 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R746 索引守卫文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` ReadFtsIndex 双腿 `'checkpoint: …'` 手写（fts missing/fts version mismatch 各一腿，共享前缀），改词须两改。收敛：复用 `kCkptPrefix` + `CkptText` 纯函数（R741 已立，零新依赖边），两腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：双纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R746 + focused-gate R746 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R747 零散守卫五腿文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` 五腿 `'checkpoint: …'` 手写（slot collision/non-positive turns/no user turns/unknown checkpoint/nothing archived 各一腿，共享前缀），改词须五改。收敛：复用 `kCkptPrefix` + `CkptText` 纯函数（R741 已立，零新依赖边），五腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：五纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R747 + focused-gate R747 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R748 索引归档五腿文案单源（2026-10-15；只增不改旧节）

> 范围：`session.checkpoint` 五腿 `'checkpoint: …'` 手写（index unreadable/index corrupt/cannot derive archive layout/invalid session id/archive target exists 各一腿，共享前缀），改词须五改。收敛：复用 `kCkptPrefix` + `CkptText`/`CkptFailText` 纯函数（R741 已立，零新依赖边），五腿同词消费 + 门测 session 同腿扩展断言（`test_session` 206→206：五纯面扩展钉住，无新增用例）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：session 单模块（src 单文件 checkpoint + tests 单文件 test_session + session CONTRACT R748 + focused-gate R748 注记；server/runtime/cli/tools/tui/protocol/provider 零改动；core 零改动）。
- 门测：`test_session` 206/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R749 T-11 单遍装载折叠（2026-10-19；只增不改旧节）

> 范围：`LoadSession` 打开成本从「两次全文件读 + 每行两次解析 + 三遍折叠遍历」收敛为**单环**：一次读 + 一次信封解析 + 每次 `message_appended` 恰一次 payload 解析，messages/life/bind 在同一遍历内产出。落点：`src/code888.session.pure.pas`（纯折叠 reducer 单源）、`src/code888.session.core.pas`（装载接线）、`tests/session/test_session.lpr`（等价/形状/行号/续折/回退五组腿）。**落盘格式零变更（D19 不变）；旧档零迁移；`LoadSession`/`LoadEventsFromDisk`/`RebuildMessagesFromEvents` 签名不变（外部零迁移）。**

- **折叠入口契约（私有，不导出）**：`FoldEvents(AEvents, ALineNos)` = 全量重置折叠（清消息轨 + 重置累加器）；`FoldEventsExtend(AEvents, ALineNos)` = 从当前累加器续折；两者同源 `code888.session.pure.FoldSessionEvents[Continue]`。**`ALineNos` 与 `AEvents` 等长**，承载物理行号；空数组 = 内存窗径（沿旧无行号文面）。语义：`FoldEvents` 的执行点固定在 `LoadEventsFromDisk` 内**本批解析之后、`TrimEventsLocked` 之前**——因为 `FEvents` 是 2000 事件内存窗，而消息轨必须覆盖全历史（从窗口折叠会丢历史消息）。**任何路径都不再二次读 `events.jsonl`**（旧 `RebuildMessagesFromEvents` 磁盘重读径已删除，退化为「消息窗上限收口」）。
- **规则单源**：compact/rollback 窗口规则由 `FoldKeepLastMsgs`/`FoldKeepFirstMsgs` 唯一实现，折叠器与活轨（`TSession.Compact`/`TSession.DropRolledBack` → `FoldKeepLast`/`FoldKeepFirst`）同词消费；`ApplyLifeFromEvents`/`ApplyBindFromEvents` 作为 reducer 分支并入同一次遍历后删除，**不留转发壳**。
- **装载观测面（公开只读，可证伪）**：`TSessionLoadStats` + `property LoadStats`。形状不变量：常态 `EventFileReads = 1`（首次装载整文只读一次）；此后每次追尾调用各 +1（读增量），续折保真回退再 +1（全文重析）——故「二次全文读」在计数上可观测。`MessagePayloadParses` = 折叠过的 `message_appended` 数（每条恰一次 payload 解析，续折不重放历史）；`EventLinesParsed` 为累计解析行数（回退路径含全文重析，故会双计）；`MarkersFolded` = 折叠过的 `meta_compacted` + `checkpoint_rolled_back` 数；`FoldedMessages` = 折叠产出轨条数（marker 规则后、2000 消息窗裁剪前）。对照：grok-build 用 span 剖面给装载分段计时，此处取「装载计数」，避免引入计时框架。
- **失败语义（沿用旧文面）**：坏 payload（含合法信封 + `TryMessageFromJSON` 拒绝的角色/载荷）→ `ESessionCorrupt`，磁盘路径经行号旁车点名**物理行号**，内存窗径沿旧无行号文面；torn-tail 自愈与中段坏行 fail-closed 行为不变。
- **续折保真（增量追尾边界）**：轨迹被消息窗裁掉过前缀（`FoldedMessages > Length(FMessages)`）时，本批若含 `checkpoint_rolled_back`（keep-前缀规则）→ 轨内无法表达「含已裁前缀的全史前缀」，走 `FoldAllFromDiskLocked` 全文重折回退（= 旧磁盘重读径语义），保证**续折解 == 装载解**。keep-后缀规则（`meta_compacted`）只对轨尾敏感，裁剪只丢前缀 → 天然同解，不回退。
- **记录在案的边界（非本次变更）**：活轨回滚（`DropRolledBack`）作用于当前窗（≤2000 条），而重新装载对全史施加 marker 后裁窗；对历史 >2256 条的会话，若回滚丢弃量落在已被裁掉的前缀区间，活轨窗与重载窗可取到不同条数。该不对称在 T-11 之前即存在（旧重载径同为全史语义），T-11 保持其不变；如需收敛由 T-32（rollback 钩子）承接。
- 门测：`test_session` 213/0/0（T-11 新增 6 腿：现场↔重载逐字段对账 + 测试自算期望窗；>SessionMsgCap（2400）全史计数诚实；观测面形状与 bind/life 派生；续折追尾只折本批；合法信封坏 payload 带物理行号；被裁轨迹 + 回滚 marker 的保真回退）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿。
- 性能：63,816 事件 `LoadSession` 硬门 ≤250 ms、反回归门（解析+折叠 CPU）≤ 现状 1/8；基准口径与阈值登记由 T-16a/T-17 收口。

## R841 T-13 窗口化惰性物化（2026-10-20；只增不改旧节）

> 范围：大会话装载不再为「最终必被裁掉」的历史消息建 `TMessage`——折叠期只存 24 B payload 视图，marker 在视图窗上裁剪，收尾按 `TrimMessagesLocked` 判据只物化最终窗。**落盘格式零变更；旧会话零迁移；`FoldSessionEventViews` 仅增可选窗口参数（默认 0 = 旧逐条物化）。**

- **窗口参数（私有折叠入口）**：`AMsgCap` / `AMsgSlack` 仅在「`AMsgCap > 0` 且消息轨为空（全量装载）」时启用窗口；续折（已有物化消息）与内存径保持逐条物化，作为门测与回退的等值路径。
- **收尾判据（单源）**：存活 `S`；`S <= Cap + Slack` → 物化全部 `S`，否则只物化末 `Cap` 条。这正是 `TrimMessagesLocked` 的最终态，调用方 `TrimMessagesLocked` 成为幂等收口（不二次深拷）。
- **marker 等价**：compact 留后缀 = 视图窗 `Base` 前移；rollback 留前缀 = `VN` 收缩；与 `FoldKeepLastMsgs` / `FoldKeepFirstMsgs` 同词，视图窗容量摊还 O(1)/事件；最终窗可落在任意存活区间（含远早于尾窗的头段）。
- **观测面口径（T-13 起）**：`MessageAppends` = 折叠的 `message_appended` 总数；`MessagePayloadParses` = 实际物化条数（= 最终窗条数；小会话为全量）；`MessagePayloadSkipped` = `Appends - Parses`（marker 丢弃 + 超窗 + 窗外未物化）。T-11 节「`MessagePayloadParses` = 折叠过的 append 数」在窗口路径由本节取代；小会话（`S <= Cap + Slack`）逐字段与 T-11 一致。
- **坏 payload 边界**：窗内（最终会物化的条）坏 payload → `ESessionCorrupt` + 物理行号（同旧）；窗外 payload 只做信封跨度 JSON 结构校验，不建消息、不报 payload 错（结构性坏 JSON 仍 fail-closed）。
- **kind 分派**：`EventKindIdOfEnvelope` 按长度 13/14/16/17/22 一次字节比较；含转义 kind 走解码兜底，接受域不变。
- **规范信封快径（codec 内部）**：writer 的紧凑序 `{"id":…,"ts":…,"source":…,"kind":…,"payload":…}` 走定长分隔串 + 值串跨度扫描；任何空白/异序/重复键/尾随字节即回退通用核，接受域与报错面逐字节不变。
- 门测：`test-session` **217/0/0**（T-13 三腿：边界矩阵 0/1/1999/2000/2256/2257/2400、marker 交错 A–D、窗内/窗外坏 payload）+ `test-protocol` **76/0/0**（kind 长度分派含转义碰撞）+ `test-runtime` **224/0/0** + `check-core`/`check-modules`/`check-duplication`/`docs-check` 绿。
- 性能（63k 夹具，同机 `taskset 27,15`，n=9，loadavg 5.48）：中位 wall **67.494 ms** / CPU 70 ms（T-11 148.866 / 140 ms ⇒ **2.21×** wall）；硬门 ≤100 ms、目标 ≤75 ms 双绿；峰值 RSS **18,896 KiB**（T-11 23,060 KiB，`getrusage(RUSAGE_CHILDREN).ru_maxrss` 同口径）。callgrind **958,110,254 → 418,322,413 Ir**（−56.3%）。
- 兼容/迁移：无落盘变更；导出/分享/分页独立读 WAL 全量，不受影响。

## R842 T-12 `events.idx` 重放旁车（2026-10-20；只增不改旧节）

> 范围：大会话重开不再「整文重读 + 全史重折」。新增派生旁车 `events.idx`（新单元 `code888.session.replayindex`），记录**事件序号 → 原始行字节偏移/长度/CRC32** 与**每 4096 事件一条折叠快照**；`LoadSession` 尾部无 marker 或可安全重放时，按快照 + 尾部窗口重建消息轨，单次只读尾部区间。**`events.jsonl` 仍是唯一真源；落盘格式零变更；旧会话零迁移；旁车可删（下次全量装载重建）；`LoadSession`/`LoadEventsFromDisk`/`RebuildMessagesFromEvents` 签名不变。**

- **形状冻结（v1，定长 LE）**：头 64 B = `magic 'C8IDX1'(6) / version u16=1 / eventFileSize u64 / gen u64 / count u64 / seqTotal u64 / snapshotBytes u64 / eventTableOffset u64 / flags u32（bit0=覆盖完整文件）/ headerCrc32 u32`；快照 = `magic 'S8S1'(4) / version u16=1 / flags u16（bit0=RingComplete）/ seq u64 / msgCount u64 / appends u64 / markers u64 / life u8 / lastBindOp u8 / terminated u8 / ringCount u32 / boundIdLen u16 / boundWorktreeId / ring varint delta 序列`（固定 52 B + 变长）；事件表每事件 16 B = `offset u64 / len u32（含行尾 LF）/ crc32 u32（原始行字节含 LF）`。`gen` = `events.jsonl` 前 `min(4096, eventFileSize)` 字节的 FNV-1a 64，用于识别**同尺寸前缀替换**。
- **真源关系**：索引只读不写事件文件；事件先落盘、索引后更新。索引任何异常（缺失/头 CRC 坏/记录越界/尺寸缩小/`gen` 不匹配/尾部半写）都只导致**下次全量重建**，绝不改变 `events.jsonl` 的读写语义。重建门槛 `VN >= 4096` 事件：小会话不产旁车，既有小会话行为/门测零变化。
- **打开判定（`ReplayIndexLoadFile` / 快开 `ReplayIndexLoadTailFile`）**：文件尺寸 == `eventFileSize` → `rilHit`（命中）；文件尺寸更大 → 校验前缀 `gen` 后只读新增字节、逐行追加记录（`rilHit` + `Extended=True`，原地追加索引；空行只增 `seqTotal`，不产记录）；尺寸更小 / 记录表尾与 `eventFileSize` 不一致 / 尾读不完整 → `rilStale`；`events.jsonl` 无尾换行（torn tail）时**不进入**快路径，先走全量装载自愈。R842b（2026-12-09）：生产快开走 `ReplayIndexLoadTailFile`，只读头（64 B）+ 快照区 + `max(0, Count-SessionMemCap, 最近快照 Seq, 该快照 ring 首项)` 起的尾部记录，`RecordsBase` 标出下标起点；`session verify` 等全量审计面仍走 `ReplayIndexLoadFile`。
- **快路径安全门（单源）**：取 `Seq <= count` 的最后一条快照，要求 `count - Seq <= ReplayMaxTail(32768)`；读区间起点 = `min(ring 首记录偏移, 尾部首记录偏移, 事件窗首记录偏移(count - SessionMemCap))`，单次 `Read` 后逐条 `RecView` 做边界 + CRC 校验。尾部 marker 预判：`meta_compacted` 的 `Keep > Avail` → 回退；`checkpoint_rolled_back` 的 `Drop <> 0`（keep-first 需窗口外前缀）→ 回退。收尾窗：存活 > `SessionMsgCap + SessionTrimSlack` 时 `FoldKeepLastMsgs` 裁剪，否则必须与快照 `msgCount` 精确等长，不等即回退。**所有校验通过后才一次性提交字段**，失败路径零污染。
- **自愈与重建**：`rilStale` → `ReplayIndexStale+1` 并删除旁车（避免重复校验坏档）；全量装载完成且 `VN >= 4096` 时 `ReplayIndexStore` 原子发布（`WriteAtomic`），`ReplayIndexRebuilds+1`。进程内追尾写在 `FlushPendingOutside` 落盘成功后 `ReplayIndexAppendLines` 原位追加记录并更新头（`count/seqTotal/eventFileSize`）；失败静默降级为下次扩展。R842b（2026-12-09）：`AppendLines` 与快开扩展共用 `ReplayIndexAppendRecs`，只写新增 16 B 记录与 64 B 头，不再整档重写；扩展追平失败即丢旁车（下次全量重建），本次装载使用已校验的内存扩展结果。
- **观测面（`TSessionLoadStats` 追加，冻结只读）**：`ReplayIndexHits` = 成功走快路径的装载次数；`ReplayIndexRebuilds` = 全量装载后成功发布索引的次数；`ReplayIndexStale` = 旁车被判不可用并删除的次数。三者与 `EventFileReads` 同口径可证伪：快路径 `EventFileReads = 0`（不重读全史）；全量重建 `EventFileReads = 1`。
- **torn-tail 行基修复（T-12 同批）**：全量/增量装载丢弃半写尾行时，`FLoadedLines` 原实现把被丢行计入游标；现改为 `It.Total - TornDrop`，与旁车 `seqTotal` 及后续增量对齐。该修复对无旁车路径同样生效（旧档重载后追尾不再错位）。
- **与 `session.cursor` 的单源边界**：cursor 是「message id → 物理行位」只读查询面（Fork 分支点口径）；本单元是「事件序号 → 字节偏移」持久化旁车。二者真源同为 `events.jsonl`；本单元不实现、不复制 cursor 语义。
- 门测：`test-session` **222/0/0**（T-12 五腿：快开 + 计数 + 窗等价；自愈矩阵（缺档/头 CRC/首记录 CRC/缩档/同尺寸替换）；进程内追尾；torn-tail 自愈 + 追尾；外部 `rollback(1)` 尾部回退全量再命中）+ `SESSION-SHARD ran=13 fail=0` + `check-core`/`check-modules`（edges=2603 registered=2603，U=0）/`check-duplication`/`docs-check` 绿；direct build code888 绿。
- 性能（63k 夹具，同机 `taskset` 绑核，n=9，loadavg 12.79）：S3 append-reopen 中位 **16.745 ms**（min 16.591 / p95 17.205；硬门 ≤20 ms **PASS**）；冷开（全量 + 建索引）中位 **94.646 ms**（min 91.188 / p95 101.992；S2 ≤100 ms **PASS**）。旁车体积 **1,040,075 B = 事件文件 9.532%**（硬门 ≤10% **PASS**；构成 = 63,000×16 B 记录 + 64 B 头 + ~32 KB 快照）。证据：`build/logs/t12-s3-reopen-20261020.log`、`t12-cold-open-20261020.log`、`t12-session-1955.log`；基准新增 `ENV sidecar case=… event_bytes=… sidecar_bytes=… ratio_pct=…` 体积行（`bench_session_open.lpr`）。门禁口径（R875 起）：`run_bench_open.sh` 同窗 `BENCH_REPEAT`（默认 3）轮取最优、逐轮 log 落盘，判读仍由 `scripts/bench-check.sh` 单源执行；上列数字为单轮 n=9 记录值。
- **R842b 性能复测（2026-12-09，63k 夹具）**：快开范围加载把索引解码从全量 63k 条的 **5.79 ms** 降到尾部 8,204 条的 **0.47 ms**；`ReplayIndexAppendRecs` 让“追加后首开”从整档重写约 **26-30 ms** 降到 **11.8 ms**（同一进程热开 11.5 ms、每样本新目录冷开 12.9-16.3 ms，`probes/session_reopen_profile`）。`FULL=1 make bench-check` 在 pinned CPU `7,10,14` 全量 **rc=0**：session 冷开 91.815 ms WARN（≤100）、追加重开 **19.462 ms PASS**（min 13.8）、TUI 加载门 9/9 PASS；共享宿主 8-CPU 竞争轮仍会抖动并如实记录 `CAL_LOAD`。
- 兼容/迁移：无落盘格式变更；旁车非必需、可随时删除；`NEXTPAS_CORE.rev` 零变更（仅消费既有 core facade）。

本文件作为 session 层稳定契约。后续所有模块契约都必须与此对齐。

## R924 坏工具参数不再污染飞行记录（2026-11-06；只增不改旧节）

- 触发：R924 让 fold 容忍模型坏参数后，真机 `session replay --all` 报 `bad_payload`。根因在 `StreamDeltaToJSON`：`tool_input` 用 `B.RawJson` 直写，坏原文让**整个飞行记录 body 变成非法 JSON**（录制器自伤），`FlightRecVerify` 解析即失败。
- 修法：坏原文改走 `tool_input_raw` **字符串键**（`B.Str` 负责转义）；读侧 `TryStreamDeltaFromJSON` 优先识别 `tool_input_raw` 并还原原文，再交 fold 生成 `InputError`。合法值仍走 `tool_input` 对象旧形状，旧录制逐字节兼容。
- 证据：真机 replay 夹具发坏 `ReadFile` 参数 → `analyze` EXIT=0、会话含 `tool_input_invalid: arguments are not valid JSON [tool=ReadFile]`、两条录制 body 均 `json.loads` 成功且 `tool_input_raw=True`、`session replay --all` → `ok turns=2` RC=0、`session verify` `ok=True errors=0 warnings=0`；门测 `R924 stream delta bad input JSON safe`。

## R925 截断工具调用不再炸整轮（2026-11-06；只增不改旧节）

- 触发：真机 replay 夹具「`tool_use_start` + 部分 args + `message_end(frLength)`」旧行为 `EXIT=1` + `error: turn failed: FoldStreamDeltas failed: ApplyStreamDelta: message_end with open tool_use`。Anthropic 适配器 `Finish` 不 flush open tool，长 `WriteFile` 参数撞输出上限即触发；OpenAI 侧 `FlushOpenToolBuckets` 会补 end（其不完全参数由 R924 坏 JSON 路径兜底）。
- 修法：`ApplyMessageEnd` 在 `frStop/frLength/frToolCalls/frContentFilter/frUnknown` 下把每个未闭合调用合成 `tsPending` part（`Input={}` + `InputError`；`frLength` 专门文面），runtime 在权限/审批门前回 `tool_input_invalid`；`frCancelled/frError` 仍硬失败。记录的 `expected` 含 `input_error`，`session replay --all` 可逐字节对账。
- 证据：真机 `analyze` EXIT=0、events 含 `tool call arguments were not completed before the output token limit; break large payloads into smaller calls`、`session replay --all` → `ok turns=2` RC=0、`session verify` 干净；门测 `R925 fold incomplete tool recoverable` / `R925 fold incomplete tool cancel hard fails` / `R925 runtime incomplete tool input`；负控退回硬失败 → 协议 1 红 + phase1 1 红。

## R926 飞行记录 body 深检（2026-11-06；只增不改旧节）

- 触发：真机把 `.replay/r*.json` 的 body 改成非法 JSON（头 CRC 不变）后，`session verify` 仍 `ok=True errors=0 warnings=0` + `info flightrec headers_ok`，而 `session replay --all` 报 `load_failed:crc_mismatch` RC=2——五面体检对录制 body 假阴性。
- 修法：owner 层新增 `FlightRecProbe(path, out info, out reason)`（只读；与 `FlightRecLoad` 共用 `ParseHead`/`CrcHex`/`ParsePayload` 单源）：头 + body CRC + JSON + deltas 全解析。`CheckFlightRec` 对每条头健康且未 truncated 的录制调用它；失败 → **error** `flightrec bad_payload`（detail `turn=… reason=crc_mismatch|bad_payload|bad_delta:…`），与 R909 坏头同级（录制不可回放）；`truncated` 仍是 warn（SIGKILL 半写，R911 预期）。`headers_ok` 仅在坏头=0 且坏 body=0 时出现。
- 证据：门测 `R926 flightrec body integrity`（先红后绿）；真机坏 body `session verify --format json` → `ok=false errors=1` + `flightrec bad_payload detail=turn=msg-r926-8 reason=crc_mismatch` **EXIT=2**；健康会话仍 `ok=true` + `headers_ok`；`FULL=1 make check-crash-matrix` RC=0（崩溃半写录制仍按 truncated warn，不误报）。负控：移除 probe 调用 → 门测 `body tamper fails verify` 红，还原绿。

## R928 飞行记录语义对账（2026-11-06；只增不改旧节）

- 触发：R926 已验 body CRC/JSON/deltas 解析，但 `expected` 与 deltas 折叠结果不一致时 `session verify` 仍 `headers_ok`；真机构造 CRC 自洽、`expected={"id":"wrong"}` 的录制后，verify `ok=True` 而 `session replay --all` 报 `mismatch at byte 8`。
- 修法：`FlightRecProbe` 在 `ParsePayload` 成功后调用与 `FlightRecVerify` 相同的 `FoldStreamDeltas` + `MessageToJSON`，把折叠结果与录制 `expected` 逐字节对账；失败原因 `fold_failed:<err>` / `expected_mismatch at byte <N>`（首差单源 `FirstDiff`），由 `CheckFlightRec` 落 `flightrec bad_payload` error（退出 2）。与 replay 的 expected 对账同判据，不再两套。
- 证据：门测 `R928 flightrec expected mismatch`（先红后绿）；负控移除语义对账 → 1 红，逐字节还原绿。真机：verify **EXIT=2**、`ok=false errors=1`、`detail=turn=msg-r928-8 reason=expected_mismatch at byte 8`；`session replay --all` 同 `mismatch at byte 8`（EXIT=1）。健康录制/R926 body tamper 腿均保持绿。

## R929 长度截断的会话形态（2026-11-06；只增不改旧节）

- text-only `frLength` 失败轮仍把已流出的部分 assistant 正文记入会话（无正文则不留空 assistant），再把 session_state 置 `Failed`；`turn_finished` 不新增 reason 枚举。
- 该形态是「失败轮含部分 assistant」：`session verify` 的健康判据不变（事件真源、meta、index、录制自洽均通过即为健康），`session replay --all` 可重放该录制；消费方不能用「有 assistant 消息」推断 turn 成功，必须以 session_state / CLI 退出码为准。
- 门测 `R929 length truncated text fails turn` 钉住「状态 Failed + assistant 部分正文保留」；真机 replay 夹具验证 `session verify ok=true`、`replay --all ok turns=1`。

## R930 飞行记录与真源对账（2026-11-06；只增不改旧节）

- 触发：R926/R928 已验录制自洽（头/body CRC/JSON/deltas/expected），但自洽 ≠ 该会话事实。真机把录制 deltas 与 expected 一起改成另一段自洽正文（重算 bytes/crc32/hcrc32）后，`session verify` 仍 `ok=true` + `headers_ok`，而 `session replay --all --against-session` 报 `durable_mismatch at byte 171`（EXIT=1）。
- 修法：`CheckTruth` 在真源重放成功后把同 id 折叠 JSON 交给 `CheckFlightRec`；`FlightRecProbe` 增加可选 `ACompareJson`，在自洽校验后再与真源逐字节对账（首差同源）。同 id 内容不一致 → **error** `flightrec durable_mismatch`（detail `turn=<id> reason=durable_mismatch at byte N`，退出 2）；录制不在当前消息窗（rewind/compaction 后的派生残留）→ **warn** `flightrec not_in_track`（不改变 `ok`，但抑制 `headers_ok`）。`replay --against-session` 保持严格（not_in_track 仍 exit 1），两者意图不同：verify 区分「派生残留」与「同 id 说谎」。
- 证据：门测 `R930 flightrec durable mismatch` / `R930 flightrec not in track`（先红后绿）；负控不传真源 → durable 1 红、not_in_track 判据关闭 → orphan 1 红，逐字节还原绿；R926 健康腿改为用生产折叠同形 assistant 落轨，断言零 warn。真机：自洽改文 → verify **EXIT=2** + `ok=false errors=1` + `code=durable_mismatch detail='turn=msg-r930d-8 reason=durable_mismatch at byte 171'`；`replay --all` 仍 `ok turns=1`，`--against-session` 同字节失败；orphan 录制 → verify **EXIT=0** + `warnings=1` + `code=not_in_track`，`replay --against-session` exit 1。
