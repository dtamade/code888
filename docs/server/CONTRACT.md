# server CONTRACT.md

> code888/server — LSP / JSON-RPC 服务器契约（Phase 0）
> 决策 **D21 / D23 / D24**；实现语言 Pascal/FPC + nextpas.core（VSCode 等为集成目标，非依赖）。

## 1. 模块职责

将编辑器（VSCode 等）经 **LSP / JSON-RPC** 接入 agent：翻译为对 **runtime** 的调用（BindSession / RunTurn* / Cancel / GetState），推送进度与诊断类通知。

**不做**：直连 git/workspace 语义、不持有第二套 HttpClient、不替代 cli 解析 argv。
工具执行只发生在 `--tools` 显式开启后的 runtime 装配内（S5），默认关闭。

## 1.5 实现状态（历史冻结：本节 S1–S16 行内门测数与全量数为当时快照，冻结不再更新；现行门测数唯一权威见 `docs/plans/ROADMAP.md` §8，本节不复制新数；新收口只增语义行，不改本节历史数字）

- **S15 DONE（2026-08-15）**：M12 后置刀四件——**① daemon 鉴权**：`code888.server.auth` 解析 token（env `CODE888_SERVER_PASSWORD` → `<home>/server.auth` 0600 文件 → 首启 `SecureRandomBytes` 生成 32B hex secret 落盘 0600；既有文件组/他位越权 → 拒启）；连接层 `TAgentServer` 加 `FAuthToken`/`FAuthed`，未鉴权连接任何方法（含 initialize）→ **-32001** `unauthorized: call code888/auth first`；`code888/auth` 用**常量时间比较**（`ConstantTimeStrEq`：双循环到 max len，短串越界按 0 异或累加——长度差天然非零，防 timing side-channel）；token 错误统一 -32001 不泄露配置状态。**② 事件订阅**：per-connection 白名单 `FSubKinds`（缺省空 = 全收，向后兼容）；`initialize` params 可声明 `code888_events:[...]`；`code888/event/subscribe`（覆盖式白名单，空数组恢复全收）/`unsubscribe`（移出给定 kinds，空/缺省清空恢复全收）；`EmitEvent` 过滤（白名单非空且不含该 kind → 丢弃）。**锁设计关键**：订阅表用**专用递归锁 `FSubMut`**——hook 回调（session_start 等）发生在 `FTableMut` 持锁上下文（`BindEntry`/`ReloadEntry` 锁内 `BindSession`），共表锁 = 非递归互斥重入死锁（mutation 实测：加锁 → test_agent 事件用例红）。**③ UDS 控制面**：`RunAgentDaemonUds`（core `UnixListen` 反哺：bind 前 unlink + chmod 0600 socket 文件）复用同一 Accept 循环/鉴权；`code888/control/ping|status|shutdown`（status 返回 version/authed/sessions/subscribed；shutdown 响应 null + 置关停事件）。**停机机制关键**：阻塞 `accept` **无法被 close 唤醒**（Linux 语义，gdb 实测卡死）——`ServeAcceptLoop` 改**非阻塞 `TryAccept` + `IEvent.WaitTimeout(50ms)` 节拍**（shutdown `SetEvent` 立即唤醒；`GPool.Shutdown` 等存量连接自然结束，进程干净退出）；core facade 反哺 `tarAccepted/tarWouldBlock/tarTimeout` 枚举 alias（worktree 流程合回）。**④ schema**：`code888.server.schema` 静态 JsonBuilder 构造 JSON Schema（draft 2020-12：methods/errorCodes/eventKinds，数组字段标 array）；cli `server schema [--out file]`。**三仓对照**：鉴权借 codex（本机文件权限即认证 + 非回环强制）+ opencode `service start`（32B 随机密码 0600 文件）+ codex 常量时间比较；订阅借 codex initialize 每连接 opt-out（白名单缺省全收）；UDS 借 codex/grok-build（socket 文件权限控制面）；schema 借 codex `generate-json-schema --out` CLI 形态（静态生成无反射）。**决策修正**：原「非 loopback 无 token 拒绝启动」→ 因首启自动生成使 token 永非空，改为「服务端运行期总有 token，非回环放行 + cli 提示 token 位置」（与 opencode 全时密码语义一致，默认安全）。mutation：去 `FSubMut` 专用锁（共表锁）→ 事件用例红；门测 test_agent +6（auth required/auth happy/subscribe 过滤/initialize 订阅/control ping-status-shutdown/schema 构建）→ **35** 绿；test_daemon +2（auth gate over tcp / uds control + shutdown 端到端）→ **9** 绿。
- **S16 DONE（2026-08-31）**：server 富化列表 superset 行 — 新单元 `code888.server.superset` 纯函数 `TSupersetRow/TChildSummary` + `BuildSupersetRow`（首条 user 80ch 截断不跨 UTF-8 via `Utf8Truncate`，缺失回退 `DisplayTitle=id`，`CODE888_SERVER_PREVIEW_CHARS=80`）；`code888.session.SessionChildSummary` 纯查询计数源（`FoldStreamDeltas` → `assistantLines/toolCount/failedCount` + `FormatTokensCompact` 紧凑 `tokenSummary` 复用 `CODE888_TUI_TOKENS_D*`）；`code888.server.agent` 注入 `HandleControlStatus` 返回 `sessions: TSupersetRow[]` + `HandleStateGet` 列表分支同行（`Base64(lastActiveAt+id)` 单游标，`?cursor=base64(lastActiveAt+id)&limit=64`，`CODE888_SERVER_LIST_LIMIT=64`，比较 `Reverse(lastActiveAt), id`）；`code888.server.daemon` 透传 JSON（`SupersetRowToJson`）；对照 grok `MergedSession/CompositeCursor/single-cursor` 择优（拒双舱/8 Facet，精简为 3 胶囊 `repo/branch/workspace`）。门测 `tests/server/test_superset.lpr` 4 + `test_agent` 2 → superset 绿；全量 `make test` 绿。
- **S13 DONE（2026-08-06）**：同 sessionId 跨连接串行互斥 — 新单元 `code888.server.gate`：per-session 排号制 ticket 门闩（`TSessionGate` record{Mut,Cond,Next,Grant}，gate 堆分配地址稳定 + `TSessionGateTable` 懒建条目/自旋锁短临界）；`Acquire` 取号 `My := Next++` 等 `Grant >= My`，`Release` 时 `Grant++` 持锁内 Broadcast——严格 FIFO、无 owner 状态、condvar 阻塞零空转、无竞争快路径 ~100ns；create/turn 过门闩（`finally` Release 异常安全）+ turn 锁内 reload 判定（`CountEventLinesOnDisk(FHome, Key, SessId) > LoadedEvents` → `ReloadEntry`：旧 Rt/Sess/Hooks Free → `OpenOrCreateSession` 重建 → `BindEntry` 公共绑定，后到连接看到先到结果；`meta.json` 不可用——`PersistEventLine` 只 append events.jsonl）；state/get 不入闩（无锁读路径，跨 session 并行）。**三仓对照**：codex exec-server（活跃连接拒绝 -32010 + 30s TTL 恢复，tokio Mutex 全局 map + std Mutex per-session）/ opencode v2（run-coordinator join 排队合并：Deferred.await done、同 key 合并 drain、wake 合并 1 位、SQLite durable）/ grok-build leader（软独占：session_driver HashMap 只约束 driver-only 反向请求，普通请求全放行 + 断连 driver 顺位转移 + live 缓冲 4096 条回放）；**拒**拒绝式（编辑器无重试恢复语义）、**拒** join 合并（请求-响应模型无「合并 drain」语义）、**拒** driver 独占（无反向请求通道）、**拒**事件广播（S12「事件只回本连接」不变）。mutation 双验证：去 acquire/release → 门测红；去 reload 判定（恒 False）→ 门测红；恢复全量绿。门测 test_agent +1（same-session serialized across servers：双 `TAgentServer` + `IThreadPool(2)` 真并发 + `TBlockProvider` 阻塞同步）→ **28** 绿；test_daemon +1（same-session accumulates across conns）→ **7** 绿；全量 **488**。调试记：① 真并发冒烟 50% 失败（A/B 随机一侧超时）——daemon/gate 行为经逐帧日志验证**全部正确**，根因 = 测试 Python 客户端 recv 无跨调用缓冲（粘帧丢 rest：reload 方收 session_end+session_start+turn 响应 3 帧粘包，丢帧后 recv 永久等 → 超时；非 reload 方单帧即过）——修复 `BufferedFrameReader` → **8/8 并发全绿**；② `DecodeJsonRpcMessage` 不能直接吃带 Content-Length 头的帧（须 `TryReadFrame` 剥头）；③ TBlockProvider class 引用 + `SetProviderOverride` 接口引用 = 双重释放 AV → 接口引用不手动 Free；④ clean 全量重编后 build/lib 坏 ppu 致编译器内部 AV（`test.config.pas` 编译崩）→ `rm -rf build/lib` 重编恢复。
- **S14 DONE（2026-08-06）**：非阻塞控制面 — 长 turn 进行中连接读循环不阻塞，`turn/cancel` 立即并发打断、`state/get` 稳定读。**读写分离**：daemon 每连接处理器读 socket + 派发，响应/事件入**连接出站队列**（复用 core `IChannel`，`TConnSink`/`PFrame` 薄封装管字符串生命周期）→ 独立 **writer 线程**写 socket（grok 式）；`turn/run` **异步**——daemon handler 提交池任务（`RunTurnAsync`，ADeferred 防 loop 兜底 -32601），读循环继续收 cancel/state。**gate 语义调整**：turn 过 gate（串行）、state/get 过 gate（稳定读，不读半途态）、cancel 不过 gate（并发打断）。**M8 runtime 小改动**：`Rt.RequestCancel`（线程安全——仅打断 `ICancellationSource` token + 原子置 `asCancelled`，不写 FSession）+ `CancelPending`（turn 任务自身线程落 cancelled 事件一次，规避跨线程磁盘写）；现有同步 `Rt.Cancel` 复用 `CancelPending`。**三仓对照**：codex 服务端纯串行（cancel 被 turn 阻塞，拒）/ opencode `Fiber.interrupt` 真并发打断（借：cancel 立即触达）/ grok `io::split` 读写分离 + 每连接 channel 单写者（借：writer 线程 + 出站队列）；threadvar `GDaemonConn` 退役（异步任务在池线程，threadvar 失效——连接对象经 `FSink` 显式回投）。`GPool` nil（cli stdio / 测试直连）回退同步直写（旧语义）。mutation（cancel 改过 gate 串行 → 非阻塞门测挂死红）；门测 test_agent +1（non-blocking cancel during turn：TBlockProvider 阻塞 turn → cancel 立即响应 → 释放 → turn 取消）→ **29** 绿；全量 **489**。生命周期：连接关闭时 `TAgentServer.Destroy` 等所有在飞异步 turn 归零（`FInFlight` 计数 + condvar）再释放——turn 任务不触碰已释放实例；连接关闭 + turn 在飞冒烟零崩溃。性能冒烟：20 并发客户端 ×（3 turn + 3 state）0.42s 全完成、零错误零崩溃（跨 session 全并行，gate 逐 session 无全局锁）。**B23 加固**：`RunTurnAsync` 异步边界兜底——Handle 仅转 `ERuntimeError`，其余抛错（provider/IO 等）此前逃逸到池 worker（core 池只吞 core 系记 stderr，客户端静默挂死、异系异常杀 worker）；现回 -32603（带 id）经出站队列；门测 +1（`async turn error responds`：抛错 provider 直调 `RunTurnAsync`，无时序依赖）。
- **S12 DONE（2026-08-06）**：多客户端并发 — `GDaemonConn`/`GAgentNotifier` 全局 `var` → **FPC `threadvar`**（每 worker 线程独立连接句柄 + 通知器实例，天然隔离并发连接，消除 S11 单连接语义的串扰）；`RunAgentDaemon` 改为 `TcpListen` → `Accept` 循环 → 每连接 `Pool.SubmitDirect`（`ThreadPool(0)`，record 堆分配避免栈地址被循环覆盖），连接 EOF 由 `ServeAgentConnection` 内部结束、任务自然返回；program 入口补 `nextpas.core.thread.init`（cli 首次用线程必需）。**三仓对照**：codex app-server（actor 单事件循环 + 每连接 task）/ opencode v2（RunCoordinator 按 sessionID 串行）/ grok-build leader（单事件循环 + 每连接 handler task）皆 async 事件驱动；code888 无 async 栈，选 **thread-per-connection（线程池任务）** + **threadvar 每线程隔离**（Pascal 原生原语，比三仓查表路由更简）；**拒**请求 id 命名空间重写（每连接独立 loop 无跨连接转发）、**拒** driver 独占/互斥（留 S13）。mutation（GDaemonConn 全局化 → 并发门测挂死红）；门测 test_daemon +3 → **33** 绿；全量 **283**。调试记：线程池 worker 复用时 threadvar 残留上次值（前置实验验证）——任务入口 `GDaemonConn := AConn` 天然覆盖；`SubmitDirect` 的 AData 须存活到任务完成（栈地址循环覆盖 bug，改用堆分配）。
- **S11 DONE（2026-08-06）**：TCP daemon — `code888.server.daemon` 单元：`ServeAgentConnection`（单连接：独立 `TAgentServer` + 全局连接句柄适配 `TJsonRpcIo` + `RunJsonRpcLoop`，进程单连接语义对齐 `GAgentNotifier`）与 `RunAgentDaemon`（`TcpListen` → `Accept` 循环 → 服务 → 关闭；会话经 home 持久化跨连接共享）；cli `server daemon [--addr 127.0.0.1] [--port N]`（缺省 port=0 系统分配；无效 flag/port → 退出 1）；对端断开（FIN/RST）与 `Server.Free` 的 `session_end` 写失败均静默结束（`ENetworkError` 捕获）。对照 codex/opencode 均无 socket server 落地（d1 缺失，cli server 为主），**拒绝** opencode 的 HTTP+session 复合体（本模块单连接串行契约）；mutation（去 `RunJsonRpcLoop` → 3 门测红）；门测 `tests/server/test_daemon.lpr` +3 → **30** 绿；全量 **483**。调试记：`SetLength` 扩展区未初始化垃圾会误导 `TryReadFrame` 的帧长判断导致客户端永久等待——测试客户端须精确收缩缓冲（服务端 Chunk+Move 无此问题）。
- **S10 DONE（2026-08-05）**：注入截断 + 总预算 — 单文件 32 KB 截断（`...[truncated: N more bytes]` 对齐 tools 格式）；次 turn 总预算 128 KB（按原始大小计，超限后续文件跳过）；文档表与磁盘回退统一在组装点处理；对照 opencode token 预算（借）+ 本项目 tools S4 截断格式（借格式）；mutation（去截断 → 门测红）；门测 +2 → **27** 绿；全量 **480**。
- **S9 DONE（2026-08-05）**：files 磁盘回退 — 未打开文档按 `file://` 解析后仅限 session root 内读取（前缀校验，对齐 M4 语义）；越界/不存在/读失败 → 跳过；转义双引号经 JSON 还原（含控制字符安全）；文档表命中优先（不碰磁盘）；对照 codex @file 磁盘读（借回退）/ opencode root 校验（借边界）；mutation（去回退 → 磁盘注入门测红）；门测 +3 → **25** 绿；全量 **478**。调试记：`TJsonValue` 是裸指针 record，`Default` 后 FIdx=0 ≠ JSON_NODE_NONE($FFFFFFFF) 被当有效节点 → 访问 nil FDoc 崩溃；须显式 `FIdx := JSON_NODE_NONE`。**B22 加固**：URI 路径直取（旧 JSON 往返对含引号/反斜杠 URI 恒无效致永不注入）+ 内容往返抛错转跳过（读盘竞态等；hostile 内容 fail-closed 跳过该文件，请求正常收尾）；门测 +2。
- **S8 DONE（2026-08-05）**：文档注入 turn — `code888/turn/run` params 可选 `files:[uri]`；从 S7 文档表取内容组装 `<file uri=...>内容</file>` 块（多文件 + 用户文本拼为一条 RunTurnText，runtime 零改动薄编排）；未打开文档跳过；响应加 `injected` 计数（向后兼容）；对照 opencode @file server 层注入（借组装不入消息模型）；mutation（去拼接 → 注入门测红）；门测 +3 → **22** 绿；全量 **475**。调试记：固定 home 的 session 持久化跨测试运行累积历史致 mutation 误绿——S8 测试改唯一 home。
- **S7 DONE（2026-08-05）**：LSP textDocument 文档注册表 — server 级 `FOpenDocs`（VSCode 窗口 = 进程 = D24 语义）；`textDocument/didOpen`（params.text 全量注册）、`didChange`（contentChanges 末项全量替换——LSP 规范 contentChanges 与 textDocument 平级）、`didClose`（移除）；坏/空 uri 静默忽略（通知无响应）；`initialize` capabilities 声明 `textDocumentSync {openClose, change:2}`；`code888/documents` → `{documents:[{uri,length}]}`（D24 插件查询 + 可观察）；mutation（去 didOpen 注册 → 2 门测红）；门测 +4 → **19** 绿；全量 **472**。
- **S6 DONE（2026-08-05）**：`code888/turn/cancel` + state 字段 — 共享校验区并入 cancel（缺/未知 sessionId → -32602）；`Rt.Cancel`（M8 S14：写 session_state 事件 + asCancelled）→ 响应 null，幂等；`state/get` 增补 `state` 字段（Snapshot.State，VSCode/D24 回显）；单线程模型下取消 = 标记+事件（并发打断 runtime 已支持，server 层不引入线程）；mutation（去 cancel 调用 → state 门测红）；门测 +3 → **15** 绿；全量 **468**。
- **S5 DONE（2026-08-05）**：工具装配 + 工具事件 — `SetToolsEnabled`（默认关；开 → `RegisterPhase3Tools` + `SetTools(ListToolSpecs)` + `DefaultPermissionContext`）+ `SetProviderOverride`（实例注入；nil=fake 兜底）+ 默认审批回调 `DefaultServerConfirm`（只读自动放行，非交互 server 语义；S10 后非 Trusted 的 read 需确认）。tool_use/tool_result 经 S4 hooks 自动推送（零新代码）。mutation（禁用装配 → 门测红）；门测 +2 → **12** 绿；全量 **465**。e2e 边界：cli 无 provider 注入点，事件链路由 test_agent 全帧验证。**R-A5（2026-11-09）补全**：新增 `SetProviderName`（名字注入，生产）/ `EnsureProvider` 名字分支，经 CLI 显式旗标 `server daemon --provider <name>` 暴露（见 `docs/server/CONTRACT.md` R-A5 行）；`CODE888_PROVIDER` env-only 仍不劫持装配（R-A4 负向门守）。
- **S4 DONE（2026-08-05）**：事件推送 — `TAgentServer` 构造加 `AWriteFn`（nil=不推送）+ `EmitEvent(sessionId, kind, payload)`；每 entry 一个 `THookRegistry`（6 类型全注册），回调经全局 `GAgentNotifier`（Handle 入口接管/退出恢复 = 处理中实例即通知器，多实例不串扰）；`session_start` 于 create 的 BindSession 同步触发，通知帧先于响应（同写顺序）；`session_end` 随服务器退出推送；cli `--stdio` 传 `@CliStdoutWrite`。mutation（禁用写 → 门测红）；门测 +2 → **10** 绿；端到端 session_start→create→session_end 三帧。
- **S3 DONE（2026-08-05）**：`code888.server.agent` session 池 + 方法翻译 — `TAgentServer`（每 session 独立 TRuntime，隔离优先；`CreateOrGet` 对齐 D23 -s 有则载无则建）；`code888/session/create`（缺 id 自动 `srv-<tick>`）· `code888/turn/run`（缺/未知 sessionId → -32602；`ERuntimeError` → -32603；响应 `{assistant}`）· `code888/state/get`（messages/events 计数）；transport handler 加 `AUserData` 透传（Pascal 无闭包）；cli `--stdio` 用 AgentServer（LspMinHandler 退役，initialize/shutdown/exit 内建）。mutation（去未知 session 检查 → 红）；门测 **8** 绿；端到端一连接 create→turn→state 全通。
- **S2 DONE（2026-08-05）**：`code888.server.transport` stdio 传输 + 消息循环 — `TJsonRpcIo`（ReadFn/WriteFn 注入，产品 `platform_console_*`）+ `RunJsonRpcLoop`（零 LSP 语义：decode 失败回 -32700、handler 无响应 request 兜底 -32601、坏帧/EOF/AStop 终止；跨帧缓冲不丢多帧输入）；cli `server lsp --stdio` 真接线（最小 handler：initialize→空 capabilities、shutdown→null+停、exit 通知→停），无传输旗标 → 退出码 1。mutation 双点验证；门测 `tests/server/test_transport.lpr` **7** 绿。**B22 加固**：handler 抛错隔离——request 回 -32603（尽力带 id）/ notification 吞掉，循环继续（坏请求不断连接，锚 codex 按请求回 internal_error；半执行置过的 Stop/Deferred 不继承）；门测 +1 → **8** 绿。
- **S1 DONE（2026-08-05）**：`code888.server.rpc` JSON-RPC 2.0 消息层 — 编解码（request/notification/result/error；id string/int；params/result/data 原始 JSON 承载）+ LSP Content-Length 帧（增量 buffer feed、多余头忽略、非数字/缺失/超长 → fatal、8 MiB 防御）；严格校验拒绝 → -32600（缺 jsonrpc、非对象、error 缺 code/message、result+error 并存、非法 id 类型）；无 id method 消息按规范判为 notification。**R920 补口**：result 兜底分支旧 `if V.IsValid` 让 `{"jsonrpc":"2.0","id":1}`（无 result/error/method）判 `rkResult + 空结果` 成功（ClientClassify → `cakResult`），违反 spec「Response MUST 含 result 或 error」。现要求 `result` 成员存在，缺席 → `-32600 response without result`；合法空结果 `result:null` 仍接受（与编码器 `B.Null` 对称）。6 个生产调用点零改动。门测 `test_rpc` +3（拒畸形 / `result:null` 正控 / `cakBadFrame`），实现级负控 23/2/0 → 还原 25/0/0；对照见 reference-codebases §3.38。
- **未实现**：`code888/progress` 通知（可选）未落地。已实现：M12 server S1-S15 + 后置刀四件 + 刀 9/12/13/14 装配补刀——`code888/session/create`（有则载无则建，对齐 D23 -s）、`code888/session/load`（刀 17 按 id 严格 load / 刀 18 fork 分支：`beforeMessageId` 复制历史为新会话，响应 `{id,parent}`，meta parent 溯源）、`turn/run`/`turn/cancel`/`state/get`、`code888/event` 事件推送、LSP stdio + TCP daemon + 多客户端并发 + gate 串行 + 非阻塞控制面。

## 2. 公开类型

```pascal
type ServerCommand = record
  method : string       // LSP/JSON-RPC method
  params : JSONValue
end;

type ServerEvent = record
  notification : string // 通知方法名
  params : JSONValue
end;
```

## 3. 传输与进程（D24）

### 3.1 必选传输（均进入 Phase 1 **契约**；实现可分期但 API 须预留）

| 模式 | 启动示意 | 要求 |
|------|----------|------|
| **stdio** | `code888 server lsp --stdio` | **必达实现路径**；单客户端常见 |
| **daemon** | `code888 server daemon [--addr 127.0.0.1] [--port N] [--uds <path>]`（M12 S11 独立子命令；早期契约写作 `server lsp --daemon`，实现为独立 `server daemon`，以此为准） | **契约必选**；允许多客户端连同一进程；**鉴权 DONE**（S15） |
| **daemon 鉴权** | 默认绑 `127.0.0.1`；token 解析 `CODE888_SERVER_PASSWORD` env → `<home>/server.auth`（0600）→ **首启生成** 32B hex secret 落盘；连接须先 `code888/auth`（常量时间比较；未鉴权**请求** → **-32001**，未鉴权**通知**静默丢弃〔R904：门在任何业务分发之前〕）；非回环监听放行 + 启动提示 token 位置（运行期总有 token，默认安全）；绑定分类纯面 `cli.parse.LanBindClass`（回环/通配/LAN/空，通配 `0.0.0.0`/`::` 为 LAN 可达形态）+ 同机可拨 `LanDialHost`（通配→回环）+ 非回环分支单源 `LanBindIsNonLoopback`（与 `not IsLoopbackAddress` 同义，serverops 行为零变） | **DONE**（S15，M12 后置刀①；M14-L5-②纯面增补） |
| **UDS 控制面** | `code888 server daemon --uds <path>`：AF_UNIX + 0600 socket 文件（core `UnixListen` 反哺），父目录须 0700（越权拒启）；`code888/control/ping|status|shutdown`（shutdown = 停止 Accept + 等存量连接自然结束的优雅关停） | **DONE**（S15，M12 后置刀③） |
| **工具面开关** | `code888 server lsp --stdio --tools` / `code888 server daemon … --tools`（刀 13）：透传 `TAgentServer.SetToolsEnabled`（S5 默认关）——开 → `RegisterPhase3Tools` + `ListToolSpecs` + 档位同源权限上下文（`PermissionProfileFromConfig` → `BuildDefaultPermissionContext`，nil config → ppUnspecified 等价旧 DefaultPermissionContext）；cli 启动层仅在 `--tools` 时打信任档位 warning（档位生效面）；stdio 经 `RunLspStdioServer` 第二参、daemon 经 `RunAgentDaemon[Uds] → ServeAcceptLoop → TConnArgs → ServeAgentConnection` 六层透传（每连接独立装配） | **DONE**（刀 13） |

- cli 负责解析并调用 `RunLspStdioServer`（stdio）/ `RunAgentDaemon`（daemon）；server 不解析业务子命令。
- 正式帧编解码若通用可反哺 core；agent method 语义留 server。

### 3.1a LAN 组网 runbook（M14-L5-②，2026-10-08；术语：入站称 `daemon --addr/--port` 监听绑定，出站称 `hub.transport` 落定键，relay 拨号恒 WSS（P0-2 起由 `codelink888` 持有，见 `r3-hub-relay-plan.md` P0-2 节））

五步可执行（新人按序即起双端；真跨机四场景门测见 §9.4 出站 link 行与 `codeServer888.md` §13.1②）：

1. 对端起 daemon：`code888 server daemon --addr 0.0.0.0 --port 18923`（通配监听；回环自检用 `--addr 127.0.0.1`；`--uds` 与 `--addr/--port` 互斥）。
2. 防火墙放行对端端口（`18923/tcp` 入站；跨网段另放路由；公网禁止入站监听，仅局域网）。
3. 分发 token：对端 `<home>/server.auth`（0600）内容经安全通道拷本机，或双端同置 `CODE888_SERVER_PASSWORD` 后重启；轮换后双端重启（丢设备即换 token 全端更新；per-device 票据列到达刀，本轮为单 token 语义）。
4. 本机 short 命令经 TCP 可达（T-X2 落定后）：`session list/state --addr <对端IP> --port 18923`；连上后硬错映退出 2，缺席回退本地。
5. 解读 `doctor` 第 7 行 `lan tcp probe`（只报不拦）：`cross-host endpoint set` 即待拨端点形状，`lan ip <IP> (non-loopback, dial-ready)` 即 LAN 可拨，`no cross-host endpoint` 即本地态；真拨验证归门测 gated ②，不在 doctor 建连。
- 双端须不同 home（复用远端 home 撞 stale 快照时 run id 唯一防误判，见 gated ②注释）；端口 0 为系统分配（自检用），固定端口用于跨机复现与重绑。
- 传输安全边界（L5-②+④ Z-T6 冻结，文档-only）：入站 TCP/HTTP 是否 TLS 仓内无证据，标记为 `[不确定]`，本轮不建 TLS 实现；公网禁止入站监听（仅局域网）；发现面仅 UDS 纯面（无 mDNS/DHT）；presence 受限 `id/title/updated`（帽 100+72ch）；pair 纯面票据（`r3v1`/TTL300s，落库归 hub）。

### 3.2 进程与 Session 池（D24）

**一进程多 Session 池 + 显式 `sessionId` 路由**：

```text
LSP/JSON-RPC 请求
  → 从 params / 连接上下文取出 sessionId
  → SessionPool.Get(sessionId) 或 Create
  → 对应 runtime 视图：BindSession 该 Session → RunTurn*/Cancel/GetState
  → 响应/notification 带回同一 sessionId
```

| 规则 | 说明 |
|------|------|
| 路由键 | **sessionId**（与 D19 目录 id 一致或可映射） |
| 无 sessionId 的 `state/get` | 即列表面：`sessions` 数组 + superset 行（L1 codeServer888 薄客户端只读面即此两形；不另设 `session/list` 方法，门测 `test_agent` 命名；L2 磁盘合并：本连接内存 + `<home>/sessions` 全 workspace-key 枚举，内存赢，64 帽，坏档跳过，`control/status` 同形） |
| 无 sessionId | 可创建新 id 并在响应中返回；或返回错误——**实现须选一种并在帮助/初始化结果中固定**（推荐：initialize/自定义 create 时分配） |
| 隔离 | 不同 sessionId **禁止**共享可变 Session 状态 |
| 与 D21 | 每个逻辑「agent 视图」仍是 runtime 持有**当前** Session；池负责切换/多实例（多 runtime 实例或单 runtime 切 Bind——实现二选一须在 ARCH 写死） |
| Cancel | 按 sessionId 取消；不删 worktree、默认不删会话目录（D16/D19/D21） |
| **R3 多租户路由增量（本地形态 DONE，真桶/DB 归外部）** | 路由键扩展为 `(tenant,sessionId)`（本节现行单 `sessionId` 为 R1/R2 语义，R3 见 R3 spec 七节冻结）；改造链：`code888.session` 做 `events.jsonl` cursor 索引（append-only 不变）→ `code888.server.agent/gate` 做路由键 + `isReplay` 去重（归内核，hub 只透传）+ `TSessionGateTable` 串行保持 + `-32602` 三分（`data.code: absent/forbidden/readonly`），跟随门先于查找；设备票据校验面：TTL 600s + 每次路由查撤销 + 轮换双窗口 300s（存储面归 hub DB，见 `codehub888` CONTRACT §3-§4：分桶 64 + 32/s，审计保留 90d）；实现分刀 L1a（session 索引）→ L1b（server 去重）→ L2（relay 常驻），见 `docs/plans/r3-hub-relay-plan.md`；本地形态已落地（L5：传输档纯面 + 常驻 link 件 + `relay.stats` 64 键 + `relay.audit` 256 环，`test_http` 32 为 2026-10-03 历史冻结值，现行 92 注册（`T.Test` 行数，2026-10-14 实测；组成与通过/跳过拆分见 §9.4 门测行与 focused-gate 注记；83=77+6 为 R-T1 时点快照），hub 权威桶与 DB 落盘归 codehub888 外部（见 codeServer888 §13） |
| **C1 连接层固定 worker 池（2026-09-25 冻结）** | `ServeAcceptLoop` 建池时读 `GConnMaxWorkers`（默认 0 自适应 core 按需启动；`SetConnMaxWorkers` 注入固定上限，负值归零；调用期解引）。连接任务（ServeConnDirect + writer + 异步 turn）全进此池，上限恒定不随连接涨；core 池惰性语义（容量上界与预创建解耦，空闲不预创建 futex 睡眠线程）。门测 TC-MS-002/003（test_daemon C1：真实 Accept 循环 3 连接并发 + 上限注入边界面）。拒绝连接数涨线程数涨（grok-build 912 线程实证，见草案 §9.1） |
| **C2 poller 就绪 Accept（2026-09-25 冻结）** | `ServeAcceptLoop` 默认走 `RunAcceptPollerLoop` 就绪驱动：core `platform_poller_*` readiness（`nextpas.core.platform.io` + `.base`；`create→enable_wake→add[peReadable]→wait(-1)→drain_wake→wake→close`），listener 经 `ITcpListenerRuntime`（非阻塞 `TryAccept`）+ `ITcpSocketRuntime.NativeSocketHandle` 取 fd，`UserData=nil`，wake 条目 `Pointer(1)`，EINTR(=4) 重试；就绪后批量取连接（`ACCEPT_BATCH_MAX=64`，level-triggered 未清空立即再触发）；shutdown 经 `WakeAcceptPoller` 即时唤醒（eventfd 水平语义不丢唤醒）+ `StopEv` 收敛；poller 不可用（建/使能/挂接失败）回退旧 50ms 轮询（`RunAcceptPollLoop` 原语义）。TCP/UDS 同为 `TTcpListener` 类，路径统一，`QueryInterface` 失败即回退。门测 TC-MS-004（test_daemon C2：突发 16 连接全服务 + 排空）。 |
| **C3 accept 背压（2026-09-26 冻结）** | `TrySubmitAcceptedConn` 单源（poller 批量与旧轮询共用）：`TTcpServerConnGate.TryEnter`（`SetConnMaxConns` 注入，默认 0 不限，负值归零，调用期解引；`ServeConnSlotDirect` 收尾 `Leave`，接口持有防悬垂）→ `SharedSchedGate.TryEnter(scMeta, 1)`（瞬时准入，提交后即 `Leave`；queue/reject 统一按 shed 处理）→ 提交；任一步失败关闭连接 + 归还 + 计数（`TAcceptStats{Accepted,ShedSched,ShedConns}` 快照读）；accept 线程永不阻塞（只用 `TryEnter`）。lane 取 `scMeta`（8/48 宽松档，L6 codeServer888 §6b 修订刀：与 agent lane 对齐，防 turn 洪泛误伤 C3 瞬时准入；握手前无工具身份，进 agent/net lane 名不副实/挪用配额，全局 16/144 照常生效）。握手前无回帧通道，信号由计数器 + diag 承载。门测 TC-MS-005/006（test_daemon C3：D37 占满 shed + MaxConns 超限关闭 + 注入边界）。 |
| **C4 按连接读写就绪（2026-09-26 冻结）** | poller 路下已接连接进单 poller reactor（`ReactorAttachConn`：C3 双门先行，通过后先 `platform_poller_add[peReadable]` 再建 `TConnSink` 出站 handoff + `TAgentServer`；失败回退每连接任务）：连接可读 → `ReactorOnReadable`（`ITcpStreamRuntime.TryRead` 抽空 → `TryReadFrame` 循环成帧 → 整帧计数 `GReactorFrames` + `SubmitDirect` 帧任务做协议分发，reactor 永不 inline 跑 turn；EOF/错 → 摘除）；帧/turn 任务只 `Enqueue` 出站 Sink，写侧归 reactor 出站泵（`ReactorPumpConn`：`TryWrite` 非阻塞刷余量 + 队列，`RecvFrameTimeout(_,0)` 轮询；写不下 → `Pending` 余量 + `platform_poller_modify` 挂可写兴趣，写就绪/唤醒续刷，刷空撤兴趣；硬错/关闭 → 摘除），完成靠 `WakeAcceptPoller` 唤醒扫全部在挂（`ReactorSweepAll` 倒序，关停中也先刷，shutdown 响应不丢）；摘除先尽力刷（`ATouchPoller=False`，只刷不改兴趣）再 `remove + Server.Free + Leave + 关连接`。回退路（无原生句柄）保持每连接任务旧语义。实现注记：初版沿旧路每连接 writer 线程进 C1 固定池，12 连接 writer 常驻占满 8 worker 致帧任务饿死（TC-MS-007 红：成帧提交后帧任务永不进入）；改写侧归 reactor 后连接零常驻线程，空闲零 worker 占用。门测 TC-MS-007（test_daemon C4：8 空闲 + 4 活跃突发全服务 + worker 上界稳定 + 关停排空）。 |
| **C6 turn 执行池分离（2026-09-26 冻结）** | 长 turn 不得饿死读帧/控制请求。C1 的单池同时承载短帧分发（读帧→成帧→分发，须低延迟）与长 turn（`RunTurnAsync` 同步跑完整 LLM+工具，IO-bound 却占一个 worker 干等）；agent lane 准入 `kSchedAgentMaxRunning=8`，多个长 turn 会占满整池 → 控制请求（连 `cancel`）的读帧任务排队，**小核机（池=cores）下甚至死锁**。三仓均为「turn 等 IO 让出线程，dispatch 永不饿死」：grok/codex tokio async，opencode 单线程事件循环 + async——**没有一家用同步 thread-per-turn**。code888 线程模型下的等效止血 = **池分离**（不是草案 §8 原设想的「三处收敛为一池」）：`GConnMaxWorkers` 管短帧/连接任务（dispatch 池），`GTurnMaxWorkers`（D 章 T2 修订：默认 0=单源帽 `CODE888_TURN_POOL_CAP`，经 `TurnPoolCapEffective` 与 sched `TurnCaps.MaxRunning` 同源；正值覆盖）管长 turn（turn 池）。关停先 dispatch 后 turn 再 DetachAll。门测 TC-MS-009（test_daemon：两池各设 2 + 慢 fake 400ms/turn，A/B 占满 turn 池时 C 的 `session/create` 仍须 <250ms 返回；回退单池实测**挂死**）。注：fallback 无 epoll 路的 writer 线程仍提交 GPool（turn 池），默认 `GTurnMaxWorkers=0`(=cores) 时行为与旧版一致，且该路罕见。 |
| **C7 turn 执行可观测性（2026-09-26 冻结）** | turn 层埋点（照 grok `queue_depth`），为 async 化改造提供可量基线。`TTurnStats{Submitted,Completed,Running,QueueDepth,LatencySumMs,LatencyMaxMs}` 快照（`TurnStats()` 单锁读；`QueueDepth = Submitted - Completed` = 在飞未完成 turn 数 = grok queue_depth 同义）。埋点：`AgentHandlerDaemon` turn 提交时 `Submitted++`；`TurnTaskProc` 起止 `Running++/--`、`Completed++`、延迟累计+峰值（`GetTickCount64` 差）。reactor(提交) + turn 池(起止) 多线程写，`GStatsMu` 守护。门测并入 TC-MS-009（慢 turn 跑完后 delta 断言：提交/完成各 ≥2、延迟峰值 ≥400ms、队列深度归零）。消费面：程序化读 `TurnStats()`（bench/ops/门测）。 |
| **C5 帧归属/顺序/生命周期（2026-09-26 冻结）** | 修 C4 引入与遗留的四个连接面缺陷。**A reactor 非阻塞释放**（C4 引入·最严重）：`ReactorDetachConn` 在 reactor 线程直调 `Server.Free`，而 `TAgentServer.Destroy` 等 `FInFlight` 归零 → 带在飞 turn 的连接被摘除时冻住整个 epoll 循环。改 `TAgentServer.FreeDeferred`：置 `FFreeRequested` 绝不等待，无在飞则当场释放、有在飞则由**最后一个 `ReleaseInFlight` 的任务**（drain/turn）释放。在飞保留必须在**提交时刻**做（覆盖「已提交未起跑」窗口）：drain 在 OnReadable 空闲→活动跃迁时 `RetainInFlight`（与 drain 引用同一临界区，`ReactorDrainProc` 退出时归还）；turn 在提交时 `RetainInFlight`、`TurnTaskProc` 结束归还。**竞态注记**：drain 若「起跑才 retain」，连接在提交-起跑窗口被摘除时 `FreeDeferred` 当场释放 Server、drain 随后对已释放实例调 `RetainInFlight` → 访问违规（reactor 基准 256 并发实测暴露；轻门测 ≤16 连接未触发）。**B 同连接 FIFO 保序**：C4 每帧一 `SubmitDirect` 并发分发 → 同连接多帧乱序（`turn`+`cancel` 语义错）。改每连接**有界 Inbox（64，锚 grok SESSION_INBOX_BUFFER）+ 唯一 drain 任务**（reactor 入队时空闲→活动跃迁提交，有 drain 在跑则只入队由其续取）：出队顺序=到达顺序，跨连接仍并发；Inbox 满（慢消费）→ shed 该连接（`GShedInbox` 计数）。不抄「同连接串行执行」——codex/grok 均不做，code888 的 frame handler 短（turn 已异步），drain 串行成本低。**C Args 泄漏**：FIFO 化后每帧不再 `New(Args)`，关停竞态下 `SubmitDirect` 静默丢弃导致的大泄漏消除（drain 引用在关停丢弃时仍有界残留，已注记）。**D 关停 poller_remove 崩溃**（C4 遗留）：`RunAcceptPollerLoop` 先 `platform_poller_close`，`ServeAcceptLoop` 随后 `ReactorDetachAll` 仍在已关 poller 上 `remove` → 访问违规（C4 门测因关停时连接表已空而未暴露）；加 `GReactorPollerOpen` 标志，摘除据此跳过 `remove`（fd 随 poller 关闭消失）。三仓对照：codex 按资源键（Thread/Process）排序、明确放弃连接级顺序；grok hub SDK per-session 有界 inbox + 单 dispatch（Cancel inline 优先）最强；opencode HTTP 无帧无连接队列。门测 TC-MS-008（test_daemon：单连接单次 write 拼包连发 8 帧，响应到达顺序=发送顺序）+ TC-MS-008a（test_agent：FreeDeferred 有在飞时不释放且非阻塞、最后退出者触发实际释放）。 |
| **C8 turn 池容量可观测（2026-09-26 冻结）** | C7 只统计 code888 自己的计数器（`Submitted/Completed/Running/QueueDepth`），看不到 **turn 池本身**在排队多少、起了多少 worker。C8 补两项：`PoolStarted`（core `IThreadPool.StartedWorkerCount`，惰性扩容下「在用数 vs 容量上界」的省量锚点）+ `PoolPending`（core `IThreadPool.PendingCount`，排队+执行中的**瞬时**积压，精确值）。两者读数都在 `GStatsMu` **之外**取（池自带锁，两把锁单向不交叉，避免与 turn 任务侧互锁）。价值分工：`QueueDepth` 只数「已准入未完成」，`PoolPending` 才能反映 D37 `kSchedGlobalMaxRunning=16` 挡在外面的压力——**它是判断「并发 16 够不够、该不该上异步 turn 解锁」的唯一直接证据**。门测并入 TC-MS-009（慢 turn 在飞时 `PoolPending>=1`；跑完 `PoolPending=0`）。依赖：`PendingCount` 是 core 反哺新增 API（`feat(thread): implement IThreadPool.PendingCount`），故 pin 临时落到 `landing/reactor-drain-20260926`；合入 main 后应把 pin 改回 main 的等价提交。 |
| **C8.1 turn 并发上界实测（2026-09-27 冻结）** | `benchmarks/turn/bench_turn.lpr`（`make bench-turn`）用 N 个**不同 session** 各发一个异步 turn（跨 session 才真并发），采样 C8 池侧读数。本机 44 核、fake 延迟 300ms、**生产默认池（`ThreadPool(0)`）**实测：<br>· **D37 的 `kSchedGlobalMaxRunning=16` 在 turn 路径上不生效**——N=64/128/256 全部被准入，挡住的恒为 0。D37 门在**连接/帧分发**侧生效，不在 turn 执行侧。<br>· **真正的并发上界是 turn 池 worker 数 = CPU 核数 = 44**（`PoolStarted` 峰值恒为 44）。<br>· 墙钟 ≈ `ceil(N/44) × 单turn耗时`：N=64→670ms、128→1005ms、256→1865ms（理论 600/900/1800）。<br>· 吞吐饱和在约 137 turn/s（≈ 44/0.3s）。<br>**结论**：异步 turn 的收益点是**免掉这 44 个 IO 等待线程**，不是解锁 16。256 并发下现状 1865ms，异步化后预期回到约 300–400ms（4–5 倍）。判读一律以实测 `PoolStarted` 为准，不预设常量。 |
| **C8.1 feeder 线程可观测（2026-09-27 冻结）** | C8 的 `PoolPending`/`PoolStarted` 只覆盖 **turn 池**；真实 LLM 路径每个在飞请求还占一个 **feeder 线程**——`code888.provider.http` 的 K65 活流出站 v2 用「sink→有界管道 + feeder 线程跑 RoundTrip」把 core 客户端的推模型适配成拉式 `IReader`（读侧 turn 线程在拉，feeder 线程在推）。该线程走句柄池，但为「桥持单槽 + 全局计数」，**无容量上限**。故 `TTurnStats` 补 `FeederLive`（= `SSEFeederLiveCount`，provider.http 已在 interface 公开，零新增 core API）。**`PoolPending` 与 `FeederLive` 相乘才是真实线程成本**：turn 池 worker 几乎全在等 feeder。门测并入 TC-MS-009：fake provider 不经 core HTTP 客户端，故断言 `FeederLive = 0`（验证接线正确不误报；真实 LLM 路径下它等于在飞请求数，`bench_turn` 的 fake 负载测不到那一半）。 |
| **E4 多会话并发（2026-09-25 冻结）** | 会话是数据非线程：每 session 独立 runtime 实例（`FEntries[].FRt`），turn 线程是调用方池任务，不属于会话。同 session 跨连接串行（`TSessionGateTable` FIFO 排号，`HandleTurnRun` 内 Acquire/Release）；跨 session 并行（不同 gate 条目）；全局 agent lane 经 `TSchedGate` 跨会话收敛（门测侧占位，进程默认门 `SharedSchedGate`）。组合门测 TC-MS-001（test_agent E4：4 会话 × 2 turn 真并发证据）。拒绝 thread-per-session（grok-build `ses-*` 8MB 栈常驻实证，见草案 §9.1） |
| **T7 N 路形状 + 组合冻结（2026-10-04 冻结，目标 8）** | E4 组合语义的 N 路扩展与文字冻结（实现零改）。<br>**门序冻结**：session FIFO → 全局 lane——同会话先过 `TSessionGateTable` 串行门，再占 `TSchedGate` lane 运行位；跨会话只争 lane 位，不争 session 门。<br>**死锁自由冻结**：排队者不占池位（`TSchedGate.Enter` 排队只占队列位，不占执行线程）+ accept/泵线程永不阻塞 `Enter`、只 `TryEnter`（C3 同形）。门测 harness 注记：次 turn 不得与首 turn 同批 eager 占全局位（16 首 turn 已占满全局 16 时， parked 在 session 门上的次 turn 会反压首 turn 的准入，见 `TestMultiSessionShapeN16` 分阶段提交注释）。<br>**取消传播冻结**：turn 取消不波及后台 jobs（D32 沿用），`RequestCancel` 线程安全（S14 `TestNonBlockingCancel` 沿用）。C5-B Inbox64 + 唯一 drain 语义保持：零改（TC-MS-008/008a 点名）。<br>**gate 调参冻结**：`GATE_DEFAULT_MAX_ENTRIES=10000` / `GATE_DEFAULT_EXPIRE_MS=0`（`server.gate.pas:28-29`，值不动，只冻语义）+ 超限宁超限不断 correctness + `QueueDepth` 读面。<br>**形状门测**：`TestMultiSessionShapeN16`（test_agent T7：N=16 会话 × 三 lane 混合 agent/file/meta 各 ≥2 会话 + 三元同断言：16 首 turn 并行进入 × 同会话次 turn 串行 × agent 峰值 ≤8 + 三 lane 排空零残留；总量 16 < C9 TIER_A 64，本门为形状证据非洪泛证据）。<br>**回显接线后继**：TUI/信号书面 defer，不在本章实现。 |
| **C9 turn 侧线程上界门测 + 关停活性门（2026-09-27 冻结，同日 K74 放行后收紧）** | 把 C8/C8.1 的读数变成**回归守卫**，并把关停活性一并锁住。`TestTurnThreadsBoundedByPool`（`tests/server/test_daemon.lpr`）：显式小 turn 池（`SetConnMaxTurnWorkers(8)`）+ 慢 provider（200ms/turn）+ **两档并发 turn**（`TIER_A=64` / `TIER_B=128`，差一倍才看得出是否随 N 涨；同一 daemon 先后跑两档，每档把全部 turn 跑完并关掉连接再起下一档）。走真实 daemon 入口（连接→成帧→drain→turn 三段全路径），不直调内部函数。<br>**判据一：线程数与 N 无关。** 采样 `TurnStats().PoolStarted`，断言两档**持平**（容差 `MAX_STARTED_DRIFT=1`）、`PoolStarted < N`、且两档都 `<= MAX_STARTED`。`MAX_STARTED` 已由 16（池上限 + 余量）收紧到 **8 = `POOL_CAP`**：worker 只增不减，采样不会偶发多出一条，故不留余量。若哪天 turn 退化为每请求一线程/不经池，`PoolStarted` 会涨到 ~N，断言转红。<br>**判据二：排队不与 N 成正比。** 采样**稳态积压**——从「一半 turn 已收工、另一半仍在飞」开始记峰值（见 `RunTier`），断言两档都 `<= MAX_SUSTAINED = POOL_CAP`，外加一条 `SustB < TIER_B div 4` 卡「不与 N 成正比」。**不为 0**：一轮 turn 收工时它的续跑段要投回 turn 池，同一时刻另一条 turn 的首段可能正占着 worker，队列里出现 1 个是正常波形（两档实测都读到 1–2）。要卡死的是「turn 池成了等模型输出的寄存处」，那会让稳态积压逼近 N。turn 若退回整段占 worker，这里直接涨到 N−8 并转红。另断言两档**持平**（`MAX_SUSTAINED_DRIFT=POOL_CAP=8`（F1 后等位交出计入稳态读数，64 档读 8 属新形状正常波形），稳态读数是小整数 0–2，采样粒度与收尾竞态会让它差 1；回归到同步路则直接涨到 N−8，远超容差）——只设上限不设持平，等于允许「A 档 0、B 档 8」这种随 N 爬升蒙混过关。<br>**判据三：续跑/泵层实际接活**（异步路真生效，不是门测走了同步回落还绿）。断言每档 `AsyncStarted > 0`（若有人把默认关回去，两档同为 0，持平断言照样过，故必须先断言大于 0），再断言两档持平（`MaxAsyncDrift()=4`；泵池调用期定宽 8，实测两档恒 8——K79 前默认自适应 CPU 数，44 核机上两档 13/15 起，门测钉不住“与 N 无关”）。`AsyncPending` **不断言持平**：它是 N 个真实并发请求在等，本就该等于 N（64→128），断言持平等于把正确的事判错，只打印。<br>**到达瞬态峰值只打印不断言**：突发到达的瞬间队列里就是 N−8 个，这是构造事实而非缺陷，量级随机器负载漂移（同一份代码实测 1–41），拿它当判据等于做一条会随机红的门。放行前那个 `MAX_PENDING = TIER_B` 已删除——那是**把现状当目标**，N 一改判据就跟着松。<br>**实测读数**（K74 放行前后对照，同一份门）：放行前 `N=64 → PoolStarted=8, PoolPending=64`；`N=128 → PoolStarted=8, PoolPending≈128`（逐次 127–128）。放行后 `N=64 → PoolStarted=8, PoolPending=2, Sustained=1~2, AsyncStarted=8, AsyncPending=64`（K79 后泵池定宽 8）；`N=128 → PoolStarted=8, PoolPending=1, Sustained=1, AsyncStarted=8, AsyncPending=128`（K79 后泵池定宽 8）。**排队已与 N 解耦**；「等模型输出」整段搬到了续跑/泵层，`AsyncPending` 仍等于 N——那是 N 个真实并发的请求在等，**本来就该是 N**，不是缺陷；续跑池 worker 数两档持平（44==44，上界是 CPU 核数；K79 后泵池调用期定宽 8，两档恒 8）。本轮收紧后复测：`N=64 → PoolStarted=8, PoolPending=0~4, Sustained=0, AsyncStarted=44, AsyncPending=64`；`N=128 → PoolStarted=8, PoolPending=1, Sustained=0~1, AsyncStarted=44, AsyncPending=128`。K79 后（泵池调用期定宽 8）：`N=64 → PoolStarted=8, Sustained=0~2, AsyncStarted=8`；`N=128 → PoolStarted=8, Sustained=0~1, AsyncStarted=8`（全绿实测）。<br>**负例实测**：`MAX_SUSTAINED` 压到 0（真实读数 1–2）→ `x turn threads bounded by pool (C9)` / `tier A turn pool has no sustained backlog while turns wait on the model (sustained=1 <= 0)` / `30 passed, 1 failed`，干净转红且套件跑完——该断言确实在测东西，不是摆设。本轮新负例：`SetAsyncTurnEnabled(False)`（退回同步路）→ `tier A turn pool has no sustained backlog while turns wait on the model (sustained=32 <= 8)` / `30 passed, 1 failed`，干净转红且套件跑完——新加的稳态与续跑层断言同样咬合。<br>**关停活性门（同用例后半段）**：挂上连接后发**一次** `code888/control/shutdown`，断言 accept 循环在 5s 内收束。**不重试**——重试会把「关停靠不住」这个真实结论掩盖掉。未收束时进永生表（挂死修复，`PoolReleaseBounded`）：旧 `GKeepAlive` 语义（下个用例收尾释放）正是挂死本身——释放时任务若仍在跑，core 无超时 join 把套件永久挂死（C9 红 → C10 收尾释放长持 accept worker，gdb 取证循环健康 + StopEv 未置位；core 已反哺 `IThreadPool.ShutdownTimeout` 有界 join，本仓经 worktree 合回 main，pin 跟到 34e7968）。现失败只表现为干净的门测红，永不挂死；永生表由套件末 `abandoned pools reaped bounded (SHUT)` 统一有界回收。**关停必须写在 `finally` 里**：任一断言转红都会跳过后续语句，不发那条 RPC，accept 循环就永不收束，表现为「门限超时」而不是红。（这正是此前两次「负例没转红」的成因。）<br>**测缝修正（2026-09-27）**：`TFakeProvider` 的模拟延迟原先睡在 `ChatCompletion` 里，而真实适配器（`ChatCompletionOpts`）建流只等到响应头就返回（RoundTrip 在 feeder 线程上）、**整段模型响应都发生在 `NextDelta` 的 `FReader.Read`**——fake 的形状正好相反，那样量到的排队来自建流那一瞬而非「等模型输出」。延迟已挪到 `NextDelta`（首个 delta 前睡满，即等首 token），门测现在量的是真事。**不放这一条，K70 推送缝做完门也不会动。**<br>档位取 64/128 而非 128/256 的原因：后者单轮 384 条连接在共享机上会**间歇性挂死** accept 循环。**读数口径**：192 条在**空载**下 3/3 轮全绿（各 14s，读数一致）；共享机**高负载**下（load avg ~10，同机有 7 个 fpc + 2 个 bench 进程）实测会变慢乃至超时——那是环境争用，不是本门回归。机器的可执行设计（状态集、持久化清单、逐字复用的既有重试函数、取消/错误/重试冻结语义、验收判据）见 `docs/nextpas-core-bridge.md` §6.8.2.6，放行记录与本轮修掉的六个真缺陷见同文 §6.8.2.6.7。<br>**关停楔死根因轮（2026-09-27，已修三处）**——现象：64 并发连接下 `control/shutdown` 回得了响应，accept 循环却永不收束，局部池析构的**无超时** join 把整个套件挂死（实测挂 >7.5min 与 405s 两档）。取证链：主线程停在 `TThreadPool.Shutdown`→`platform_thread_join`；accept 线程 `wchan=epoll_wait`；`GStopEvent` 非 nil、`GAcceptPollerValid=true`；epoll 兴趣表 wake+listener+64 全注册（`/proc/PID/fdinfo` 逐项核过）；三个 shed 计数全 0；dispatch 池 worker 全空闲（排除池饥饿）；gdb 直接对该 poller 补一次 wake 立刻恢复；fd 未耗尽（201/65536）。修三处：<br>① **唤醒标记分支中途 sweep 的 use-after-free**——该分支调 `ReactorSweepAll` 会摘除对端已断连接（`ReactorPumpConn` 硬错 → `ReactorDetachConn` → `Dispose(ctx)`），而同一批 `Entries` 里排在后面的条目仍持有该 ctx 指针。带 trace 复现时直接崩在 `platform_poller_wake`（EAccessViolation），循环随后以异常路径退出且 `StopEv.IsSet=False`、64 条连接全部未摘除。**修法**：扫描中只置标记，扫完整批再统一 sweep。<br>② **关停只认进程级全局**——`GStopEvent` 在多段 daemon 生命周期（测试逐个起停）下会被后启动者覆盖、被前一段收尾清空，shutdown 因此可能投递给错误/已死的 daemon。**修法**：`TAgentServer` 增 `StopEvent` 字段，装配时由 daemon 写入**本连接所属**的停机事件；`control/shutdown` 优先用它，全局仅作回退。<br>③ **accept 等待无界**（`epoll_wait(-1)`）把关停活性完全押在跨线程唤醒送达上。**修法**：改 200ms 切片，每轮重判停机标志，活性与唤醒送达解耦。 |
| **C10 turn 提交准入 + 洪泛 shed 门（2026-09-27，同日收口）** | turn 提交点此前直通 GPool——N 个并发 turn 全进池队列，无界堆积且超限静默排队。`TestTurnSubmitShed`（`tests/server/test_daemon.lpr`）：`TIER_C=160`（> 8 运行 + 128 排队 = 136），160 条只发不收（每连接恰一帧终态）→ 等 `Completed+Shed` 双终态 + 准入批跑完 → 尾循环逐条收唯一终态帧并三分类（`rkResult` / `-32002` / 意外错误码收敛不断言外再立 `UnexpectedN=0` 断言——只认前两类会把 `-32603` 等帧跳过、再收永远不来的下一帧而挂死）。判据：完成+shed=160 且 shed 在 1..24 区间（F3 对齐洪泛后实测连读三轮 136/24；顺序发送下曾随负载漂 16~24，精确值不是不变量）+ 136 个 `rkResult` + 具名 shed（`rkError` `-32002` + data 含 `retryable`）+ `TurnStats.ShedTurn` 计数吻合 + 关停有界。**接线**：`AgentHandlerDaemon` 提交前 `SharedSchedGate.TryEnter(scTurn)` 命中即交；`sdQueue` 则 `Enter` 有界等 30s（等在连接帧任务上，不占 turn worker）；满/超时具名 shed（`TurnStatShed`，不提交、不占位、不计 Submitted）。**席位释放**：同步路 `TurnTaskProc` finally，异步路 `DaemonTurnDone`（机器终态），两条路恰一次；`DaemonTurnDone` 兼补终态帧的 `WakeAcceptPoller`（`TurnTaskProc` 帧的 wake 只覆盖首段，缺失则终态帧滞留 OutSink、计数终态但客户端永收不到——K79 实测挂死后补）。**wire 码**：`-32002`（server 扩展段，-32001 鉴权前例；S13 记 codex exec-server 用 -32010 拒活跃连接——本码另取，不照抄），data 同 grok `-32016` 形 `{"code":"turn_shed","retryable":true}`，schema `errorCodes` 同步登记（门测钉住 6 个顺序）。连接 Accept 池 burst 上限约 100（C1 门测逐条 send/recv 即为避开 accept 侧积压），故 160 拆两批（100 + 60）发；洪泛门测 dispatch=8（F1 后 shed 不依赖上游宽度；K79 时代曾放宽到 `TIER_C=160`）：drain worker 占着 `Enter` 等门时 dispatch=8 先满、门排队恒 ≤8、shed 不可达——接线错位不是门错）。shed 是准入计数行为、与分几批无关。三仓对照见 `reference-codebases.md` §3.16（含 K79 后注）。 |
| **C11 出站送达记账（2026-09-28，同日收口）**：`TConnDelivery{EnqueuedBytes,FlushedBytes,DropClosed,DetachOrphan,DetachLostBytes}`（`code888.server.conn`，`GStatsMu` 式单锁 + `ConnDeliveryStats` 快照）。Enqueue 侧单点计数（6 调用点全调 `TConnSink.Enqueue`，True=字节 +Enqueued，False=帧 +DropClosed；core `Send` 满阻塞故 False 只发生在关后——迟到帧有去处、有计数）；泵侧 `ReactorPumpConn` 两处 `TryWrite` + 旧直写路 `RunConnWriter` 按实写字节 +Flushed（partial 按 W 记，帧边界不准、字节恒准）；摘除路关出站 Sink + 孤儿记账（在飞>0 或有余量才算孤儿，干净摘除不算；余量 Pending 随 ctx 丢弃按字节上报）。记账只数出站 Sink——入站 Inbox（`DrainNew`）建时显式 `ACountDelivery=False`（曾漏关：320 个入站帧字节进 Enqueued 致等式永差 30KB，实测定位后修）。门测：C10 尾加三断言（Enqueued==Flushed＋DropClosed==0＋DetachOrphan==0，泵异步、等 2s 收敛）+ shed 精确数改区间（`1..24`：洪泛交错下 shed 数随负载漂 24→16/21，精确值不是不变量；不变量是完成+shed=160、双计数器吻合、无意外错误、送达闭环）；另 `LNeedSweep` 显式初值（FPC 局部 Boolean 不清零，首轮 Count=0 即读栈垃圾）。对照见 `reference-codebases.md` §3.17。 |
| **F1 非阻塞准入（2026-09-28，同日收口）**：drain 只 TryEnter 即返，排队搬进 daemon 侧有界等位队列（上界 = 门 TurnCaps.MaxQueued，超限具名 -32002 shed）；DaemonTurnDone 的 Leave 后 TurnWaitRetry（完成事件驱动：过期先 shed，有运行位即交，门仍满放回队首即停，无轮询线程）。等位者在飞 +1（迟到帧进 DropClosed）；关停 TurnWaitDrainAll 全 shed。C9 稳态持平容差改 MAX_SUSTAINED_DRIFT=POOL_CAP（等位交出后首段未起的在途任务计入 turn 池稳态读数，64 档读 8 属新形状正常波形，上限仍 POOL_CAP，B 档 2 证不随 N 涨）。对照见 reference-codebases.md §3.18。 |
| **F2 单 reactor 三事上限（2026-09-28，测量刀，不拆）**：新增 `TReactorBench` 快照（读字节/唤醒数/drain 提交与在飞峰值/泵进入与 partial/挂可写峰值/sweep 进入与均摊，GStatsMu 守护一次取齐） + `bench_reactor` 输出 f2 行。5 轮实测（负载机 load~9：64×4 三轮 + 128×4 两轮）：frames 恒等于请求数（一帧不丢）；perWake=1；drainSub=连接数+1、drainPeak 6~24；pumpCalls≈frames、pumpPartial=0、watchPeak=0；sweepN=3~4、sweepAvg=48/102（均摊≈连接数×0.75，随连接数线性放大但 3~4 次即收敛）。**决策：不拆 reactor**——读/分发/泵全部跟得上（无 partial、无挂起、无 shed），64→128 翻倍吞吐基本持平、线程恒 10。256 档在负载机上 5s 关停活性门超时（关停 join 等存量线程退出，非三事上限问题，另行收敛）。对照见 reference-codebases.md §3.19。三仓对照见 `reference-codebases.md` §3.16（含 K79 后注）。 |
| **F4 发完即关关停不丢（2026-09-28，同日收口）**：`TestDaemonFireCloseShutdown`（`tests/server/test_daemon.lpr`）：发 shutdown 帧即关连接、不读 ack（bench 关停形状），断言 accept 循环 5s 内收束；失败进永生表（红不挂死，C9/C10 同式，`PoolReleaseBounded`），finally 用 held-open 补发捞循环。根因：`ReactorDrainProc` 见 `Detached` 即停——读侧先入队、HUP 随后摘除时，已入队关停帧永不到 handler（`StopEv` 永不置位；held-open 无 HUP 竞态故一直可达；bench 曾取证帧全读到 GAccepted=129/Frames=513 而 StopEv 不置、dispatch 空闲）。修法：收工判据只看 Inbox 空否，摘除后仍把已入队帧跑完（`Server` 由提交时 `RetainInFlight` 保活；出站已关时响应记 `DropClosed`，停机副作用照常）。读侧事件分支无需改：core `IsReadable = peReadable in REvents` 与 HUP 独立，`IsReadable` 优先分支已覆盖 EPOLLIN+HUP 同批。实测：红态 5.2s 干净失败；绿后 201ms 收束；daemon 33/33、sched 20/20、agent 78/78；bench 128（512/512、frames=513）与 256（1024/1024、frames=1025）关停均即退、线程恒 10。对照见 reference-codebases.md §3.20。 |
| **F5 入站真有界与读侧永不阻塞（2026-09-28，同日收口）**：`TConnSink.TryEnqueue`（core `TrySend` 非阻塞，满或关回 False）+ `ReactorOnReadable` 改调它。旧 `Enqueue` 在满时阻塞调用方：reactor 持 drain 锁调它即与取帧互锁、单线程全局停顿，满则 shed 的 `GShedInbox` 分支此前不可达。出站与旧直连路保留阻塞 `Enqueue`（生产者可被节流且无全局饥饿风险）。门测：`TestConnSinkTryEnqueueNonblocking`（`tests/server/test_agent.lpr`：容量 2，满立刻回 False 且即时、排空后回收、FIFO 保序、关后回 False；红态为方法缺失编译失败）。实测：agent 79/79、daemon 33/33、sched 20/20。对照见 reference-codebases.md §3.21。 |
| **F6 关停排空等位队列（2026-09-28，同日收口）**：排空函数 F1 落地但收尾从未调用，等位者被整体遗弃。160 条慢 turn 同步路洪泛、不等跑完立刻 shutdown：运行中自然收尾，等位者人手一帧 -32002，完成加 shed 等于 160 且 ShedTurn 计数吻合。旧语义下 128 个等位连接只拿 EOF（32/160）。修法：收尾 TurnWaitDrainAll 置池 Shutdown 之前。实测红态 32/160，绿后 160/160；daemon 34/34、agent 79/79、sched 20/20。对照见 reference-codebases.md §3.22（本节标题 3.22）。 |
| **F7 关停门表最后释放（2026-09-28，同日收口）**：收尾先 Gates.Free 再等 turn 池，运行中 turn 收尾碰已释放门表，8 个运行中 turn 各回一帧 -32603（EAccessViolation）。`TestTurnNoInternalErrorOnShutdown`（32 条慢 turn 同步路洪泛、不等跑完立刻 shutdown）：终态只允许结果与 -32002，-32603 出现即红。修法：Gates.Free 移到全部池关闭与摘除之后（ConnGate 接口持有续命，原位保留）。实测红态 8 个 -32603，绿后运行中 8 个正常完成；daemon 35/35、agent 79/79、sched 20/20。对照见 reference-codebases.md 第 3.23 节。 |
| **F8 执行期异常与 shed 分家（2026-09-28，同日收口）**：-32603 兜底帧此前只以错误码散落在各门测里，无独立计数——F6/F7 的完成+shed 等式遇到它只能手写 AvN 特判。`TurnStats.InternalErrorTurn`（agent 自记三处兜底：起机器失败、同步 ERuntimeError、异步终态兜底；daemon 快照读）：shed 仍只走 ShedTurn。门测 `TestInternalErrorCounterEdges`（shed 不碰本项、记一次涨一）。实测：agent 80/80。对照见 reference-codebases.md 第 3.24 节。 |
| **F9 泵丢帧有数可查（2026-09-28，同日收口）**：泵已出队但写不出去的帧此前无计数（不在 sink、不算送达）。`ConnDeliveryStats.PumpLostBytes`（泵写失败/异常按未写字节记）+ 等位 shed 改 `TryEnqueue`（持全局锁调阻塞入队时，一个慢连接拖住全部准入；满而丢同口径记入）。门测 `TestDetachPumpLossCounted`（32 连接各 4 turn 发完即关）：红态字段缺失编译失败，首版计数 0，转绿后 1324 字节。实测：daemon 36/36、agent 80/80、sched 20/20。对照见 reference-codebases.md 第 3.25 节。 |
| **F10 慢端不断生产者（2026-09-28，同日收口）**：出站 Sink 满时旧阻塞语义把 turn worker 逐个钉死，8 个慢连接即占满 turn 池致吞吐归零。生产者一律 `TryEnqueue`（`ConnWrite` + agent turn 响应 3 处 + 事件 1 处，满而丢按字节记 `SlowDropBytes` 即返）；泵当次零送达且 Sink 仍满则断开慢端（`TReactorConn.PumpIdle` 单调布尔 + `TConnSink.IsFull`，泵内只标记、断开由 sweep 复核执行，先泵后判，瞬时堆积不误伤；`SetConnMaxOutCap` 注入，默认 256）；同步完成补 `Leave→Wake→Retry`（此前只接异步钩子，同步路下等位者等到 30s 超时才 shed）。门测 `TestSlowReaderDoesNotStallPool`（8 连接各 6 turn × 700KB，cap 4，每连接 4.2MB 灌满 2MB 内核缓冲；B 单 id 等足 30s）：判据 B 必成（`SlowDrop` 仅记录不判红：满桶与否取决于泵/生产者相对速度与内核缓冲，高负载下泵跟得上即恒 0；确定性计数由 F12（满→`SlowDrop`）与 H-H（关→`DropClosed`）单线程直调钉住，日志键 `slowdrop-full`）；红态旧阻塞 B 限超时即红，绿后 B 约 0.9s 即成（洪泛仍在排空，`running=4`）。附带两处门测根因修：① 夹具 `ClientRecv` 大帧截断（`Copy` 压实后 `SetLength(C.Pos-1+N)` 丢弃已读，>4KB 多读帧永不成，700KB 回复下 B 恒超时；改 `Rem+N` 累积）；② F9 发完即关竞态（turn 多在关后完成，帧进已关 Sink 记 `DropClosed`，`PumpLost` 看运气，F10 后恒 0；改先等 128 turn 跑完再关，`PumpLost=146` 确定性转绿）。实测：daemon 37/37、agent 80/80、sched 20/20。对照见 reference-codebases.md §3.26。 |
| **SHUT 关停收尾阶段机（2026-09-28，同日收口）**：收尾顺序曾只活在注释里，F6/F7/K74 各修过一次顺序回归。`TDaemonShutdownPhase`（`Running→Draining→DispatchDone→TurnDone→Detached→AsyncDone→GatesFreed→Done`，单调只进）+ 单一推进点（既有 6 步语义与等待原样搬运：等位排空→dispatch 池→turn 池→摘除→续跑池最后→门表最后）+ 只读快照 `DaemonShutdownPhase`（每段入口复位 Running，重复进入返回终态）。门测 `TestShutdownPhaseAdvancesMonotonically`（起 daemon，发 shutdown，快照走到 Done 且重入仍 Done）。实测：daemon 38/38、agent 80/80、sched 20/20。对照见 reference-codebases.md §3.27。 |
| **BUF 读缓冲压实 + 可写兴趣摘除（2026-09-28，同日收口）**：读缓冲只追加不压实（`Pos` 前进，已消费前缀永不释放，长连接内存无界涨）；出站泵只挂可写兴趣从不摘（`ArmWritable(False)` 零调用，注释“刷空即撤”但落空路径没有）——core poller 在 Linux 是水平触发，无兴趣即忙醒，曾经 partial 过的长连接让 `poller_wait(-1)` 永不阻塞。修法：消费前缀超 4KB 即前移（`Copy` 余量 + `Pos:=1`，余量恒为未成帧残片，均摊 O(1)）；泵落空（余量空 + 出站空）即摘兴趣。双计数 `ReactorBenchStats.BufCompacted/WatchDisarmed`（挂上不记，只记摘下/压实）。门测 `TestReadBufCompactsAndWritableDisarms`（单连接 200 ping ≈14KB 前缀 + 6×700KB turn 灌满内核再全读）：红态字段缺失编译失败，绿后 813ms、`compacted=4`、`disarmed=3`。实测：daemon 39/39、agent 80/80、sched 20/20。对照见 reference-codebases.md §3.28。 |
| **F11 解码失败帧有数可查（2026-09-28，同日收口）**：`ReactorRunFrame` 见解码失败即 `Exit`，无计数——成帧正确但 JSON-RPC 非法的垃圾可无限灌入，只烧 CPU，无背压口径。修法：失败按帧记 `ReactorBenchStats.DecodeFail`（`TReactorBench` 快照口径，差值 `>= BAD_N` 且 `<= Frames` 差值）；连接不断（垃圾断连接等于给任何客户端一把杀会话的刀），无阈值无摘除。**附带真 bug**：`DecodeJsonRpcMessage` 对非法 JSON 不查 `Doc.HasError`——core `JsonParse` 错时 `Root` 仍有效且 `IsObject=True`，`'{not json'` 被当合法请求分发（daemon 路静默、`transport` 路 `TakeResponse` 抛错）；修为错即 `-32700`（`transport` 既有 `bad json -32700` 用例即红转绿；`RawJsonValid` 同补）。门测 `TestDecodeFailCounted`（单连接 32 坏帧 + ping 屏障，同连接 FIFO 保证屏障 pong 即排空完毕；红态字段缺失编译失败；`DecodeFail` 差值判据区间化：共享机负载下读侧 `TryRead` 切片+内核合并使同连接对端数据跨 `OnReadable` 边界时各 1-3 帧可被上一轮 drain 顺手带走，全量轮曾读 29/13，单跑恒 32）。实测：daemon 40/40（4/6 轮；另 2 轮各 1 条 C6/C9 在 load~42-50 下红，非本刀路径）、agent 80/80、sched 20/20、rpc 13/13、transport 8/8。对照见 reference-codebases.md §3.29。 |
| **R904 鉴权覆盖通知 + 坏帧回包单源（2026-11-05，实测驱动）**：对抗性探测 daemon RPC 面时实测两处真缺陷。① **鉴权绕过**：`TAgentServer.Handle` 的鉴权门置于 `HandleNotification` **之后**，未鉴权客户端可用 `textDocument/didOpen` 通知把任意文本写进文档表（同名方法作 request 被拒 -32001、作 notification 却执行），随后已鉴权 turn 的 files 注入（`BuildInjectedText` → `GetOpenDocText`）会读到它——跨鉴权边界的提示注入。修法：门前移到**任何**业务分发之前；通知按 JSON-RPC 2.0 不得回包，未鉴权一律静默丢弃（fail-closed），请求仍回 -32001；豁免仅 `code888/auth` 与 pre-auth 的 `code888/hello`（§14 冻结）。② **坏帧语义三路分叉**：成帧合法但 JSON-RPC 非法的帧，stdio 回 -32700、HTTP `/rpc` 回错误、reactor daemon **静默丢弃**（F11 只加了计数，客户端只能等超时）。修法：`server.rpc.MakeDecodeErrorResponse` 单源构造（parse error 回 `id:null`；能解出 string/int id 则保型回传），stdio/HTTP/daemon 三路同调；daemon 仍**不断连接**（F11 原裁决保留：断连才是杀会话的刀），只补回包 + `WakeAcceptPoller`。**同轮抓到的隐藏 bug**：失败文档的 `Root` 视图不可直接 `ObjectGet`——core `JsonParse` 出错时 `Root.IsObject=True`，读 id 会拿到**上一次成功解析的残留值**（门测实测读到 `'7'`，独立探针因无历史而漏报）；单源构造里先查 `Doc.HasError` 再取 Root。**成本有界**：id 回传只在「非 parse error 且载荷 ≤64 KiB」时做第二次解析——初版对 8MB 坏帧解析两遍，实测往返 **1686ms**；加界后 **925ms**（残下的是既有单次解析），并发 hello 仍 p50 0.4ms / max 34.3ms（解析在 drain worker，不占 reactor）。**门测**：`test_agent` +1（`auth gate covers notifications`：未鉴权不落库 + 鉴权后同通知仍落库正控）、`test_daemon` F11 改写（首帧即 -32700 + 32 帧计数 + ping 屏障；旧「无响应当屏障」在红态会挂死，改为响应屏障后 201ms 干净转红）、`test_rpc` +1（单源构造：语法坏→id null、int/string id 保型、null 保持 null）。**负控**：门回退到通知之后 → 新用例红（`unauthenticated notification must not register document`）；daemon 回退静默 → F11 红（`first frame after bad frames is an error response`），两处逐字节还原（`cmp`）。**实测否证**：大帧分块 O(n²) 假设不成立（8MB 灌流 0.03s、并发 hello p95 0.5ms / max 37.5ms），不修。 |

| **R905 HTTP/WS 面实测加固（2026-11-05，实测驱动）**：同端口 HTTP 面（`/rpc` `/ws` `/event` `/healthz` `/readyz` `/ui`）对抗探测。① **`/rpc` bearer 是死路**（功能，最严重）：传输门校验 bearer 通过后，消息层门仍见 `FAuthed=False`（每请求新建 `TAgentServer`），除 `hello`/`auth` 外一律 `-32001`；`/rpc` 无连接态，先发 `code888/auth` 也无法放行后续请求——HTTP 面实际不可执行任何业务方法。修法：新增 `TAgentServer.MarkTransportAuthed`（只有已完成自身鉴权的传输装配方可调用），`/rpc` 与 `/ws` 在传输门通过后调用；裸 socket 路径不调用，仍走 `code888/auth`。② **`/ws` 拒绝不诚实**：鉴权失败 / `Origin: null` 走裸 `Exit`，core 默认回 **200 OK**（客户端以为握手成功）；改 401 / 403。③ **token 比较入口降级**：`/rpc` `/ws` `/event` 三处用 `<>`，而 UDS `code888/auth` 用 `ConstantTimeStrEq`；同一 secret 不因入口降级，三处统一常量时间。**实测非缺陷**（不修）：`/healthz` `/readyz` 仅 `{"status":"ok"}` 无信息泄露；未鉴权大 body 由 core `MaxBodySize=4MiB` fail-closed 413（8MB/64MB 实测 RSS 仅 +356KB）；`hello`+`status` 重复 key 仍 401（fail-closed）；`GET /rpc` 405；小写 `bearer` miss；`/event` 无 token 401。**另见**：`/ui/*` 装配函数在 `server.web` 但 daemon 未挂载（实测 404），已在 §路由 行如实标注。**门测**：`test_http` +3（`rpc bearer allows methods` 正控 + 坏 bearer 反控、`ws reject statuses honest` 401/403、`ws bearer allows methods` 真 WS 客户端 query token + 首帧 status）；三条负控（去掉 MarkTransportAuthed ×2、WS 裸 Exit）实测分别变红且报出 200/-32001，逐字节还原。 |
| **R906 会话飞行记录器 + 确定性重放（2026-11-05，产品能力）**：三仓审计（codex/opencode/grok-build）一致确认：**产品路径均为「重建上下文 + 重新请求模型」**，无「录制真实模型流 → 零网络重放 → 逐字节校验」能力（opencode 仅有测试用 HTTP cassette，grok 仅重放 workflow host-call 的 JSON 等值结果）。本仓新增 `session.flightrec`：每个 turn 在 `TTurnMachine.DoAfterInfer` 落 `<PersistDir>/.replay/r<seq>.json`（两行信封：头 / 大体；环形 16 条、单条 2 MiB；CRC32 覆盖体；`WriteAtomic` 原子写；坏档 fail-closed）；记录内容 = 原始 `TStreamDelta` 全序列 + 思考时长列表 + 折叠后的 assistant 消息 JSON。CLI `session replay <id> [--list] [--turn <assistantId>] [--verify]`：`--list` 只读首行列记录；缺省/`--verify` **零网络**重新折叠模型流并与记录时消息 JSON 逐字节比对，输出 `ok turn=… deltas=…` 或 `mismatch at byte …`。退出码分档：0 通过/列表；1 用法/会话不存在/比对不一致/记录缺席；2 记录损坏（CRC/头/体/截断）。**诚实边界**：只证明「模型流 → 消息」折叠确定，不执行、也不重放工具副作用（工具 exactly-once 不在本刀）。**门测**：`test_session` +6（roundtrip / CRC 篡改 / expected 不一致 / 环淘汰 / 超限截断 / 缺席诚实）、`test_phase1` +1（replay 旗标纯解析）；真机 fake-provider turn 后 `session replay --list/--verify` 通过；负控两条：翻转体字节 → `crc_mismatch`（退出 2）；只改 expected 并重算 CRC → `mismatch at byte 183`（退出 1）。server e2e 场景 B 追加重放断言（daemon turn 落盘 → CLI verify）。 |
| **R907 重放批量校验 + 会话真源对账（2026-11-05，CI 化）**：R906 的 verify 只证明「记录内部自洽」（folded == expected），不证明记录仍是会话的事实。本刀补两件：① `--all` 遍历全部记录逐条校验（不早停，逐条报失败；退出码取首条失败分类），成功 `ok turns=N`；② `--against-session` 追加与会话真源对账——按 assistant id 从 `events.jsonl` 折叠出的消息轨取同一条消息，要求 `MessageToJSON` 与重折结果**逐字节**相等，否则 `durable_mismatch at byte …`（记录自洽但已不是会话事实）；消息已被 rewind 移除时报 `not_in_track:<id>`（记录仅自己可验，退出 1）。批量 JSON `{"ok","session","turns","results":[{"turn","ok","detail"}]}`；`--all` 与 `--turn`/`--list` 互斥，`--against-session` 仅 verify 用。门测：`test_session` roundtrip 追加 durable mismatch/equal 两腿、`test_phase1` 解析 +6 腿（all/against/互斥/重复）；真机两条负控：批量中翻转旧记录体 → `--all` 报该条 `crc_mismatch` 且另一条仍 ok、退出 2；rewind 后 `--turn <dropped> --against-session` → `not_in_track` 退出 1，而同条不带 `--against-session` 仍 `ok`（证明对账是独立一刀）。server e2e 场景 B 追加 `--all --against-session` 断言。 |
| **R908 同名会话跨工作区解析修复（2026-11-05，实测驱动）**：隔离复现——两个工作区各建 `-s dup` 会话后，篡改 wsA 的 `.replay` 记录，wsA/wsB 的 `session replay dup --verify` **都仍报 ok**（读到 wsB 的完好记录）；`session rewind --session dup` 也会作用到另一个工作区。根因：`LoadSessionById` 全局按 `meta.updated_at` 取最新桶（为跨目录 `-r` 设计），本地命令无「工作区优先」入口。修法：新增 `LoadSessionByIdInWorkspace`——当前 workspace-key 的会话**目录在即认本地**（损坏也本地 `ESessionCorrupt`，绝不静默漂走），本地没有才回退全局；`session rewind` / `session recover` / `session replay` 三处改走它（`-r` / `state` / `export` 的全局语义不变）。门测：`test_session` +1（本地优先胜过更新桶 + 本地缺席回退全局 + 本地损坏不回退）；活体复验：篡改 wsA 记录后 wsA `--verify` → `crc_mismatch` 退出 2，wsB 仍 `ok`；wsA rewind `--to 0` 后 wsA `message_count=0`、wsB 仍 2。 |
| **R909 飞行记录头部完整性 + 全字节截断矩阵（2026-11-05，完整性硬化）**：R906 的 CRC32 只覆盖体（行 2），头（行 1：assistant/site/delta_count/bytes/truncated…）不在校验内——改 `assistant` 可把记录改归属，改 `delta_count` 可撒谎且仍 `ok`。本刀：格式升 **v2**，新增 `hcrc32` 覆盖全部头字段（用占位重建同形头计算，读写两侧同法；CRC 输入含 v/seq/assistant/site/delta_count/bytes/crc32/truncated/reason）；`ParseHead` 读侧重算，失配报 `header_crc_mismatch`（退出 2），且 `FindRecording` 在头 CRC 失配但 id 仍可读时保留候选，避免把篡改伪装成 `absent`；v1 记录不再接受（fail-closed）。门测 `test_session` +2：头部 `delta_count` 篡改 → `header_crc_mismatch`；从 0 到 N-1 **逐字节截断矩阵**，任一断点 load 必须 False 且带 reason，恢复全文后 verify 仍 ok。活体：改 `delta_count:2→3` 后 `session replay --verify` → `load_failed:header_crc_mismatch` 退出 2。**连带修**：坏头此前被 List 静默跳过（`--all` 谎报 `ok turns=0`、单条伪装 `absent`），现 `TFlightRecInfo.Corrupt/Reason` 让坏档仍进列表，`--all` 报 `corrupt:<reason>` 退出 2，`FindRecording` 对坏档保留候选；v1 → `unsupported_version`。活体 v1 降级：`--list` 显示 `corrupt=TRUE reason=unsupported_version`、`--all` 与单条 `--verify` 均退出 2。门测 +3。 |
| **R910 会话完整性体检（2026-11-05，三仓共同缺口）**：三仓审计一致确认无「会话完整性自检」产品面（codex 读侧跳过坏行、无 checksum；opencode 损坏只报 decode error、无 integrity check/repair；grok 会话行无 checksum/序号、坏行只跳过）。本仓新增 `session.integrity` + CLI `session verify --session <id>`：五面只读体检——① **events 真源**：逐行用生产 codec 审计（中段坏行 = error、尾行 torn tail = warn），并以生产 `LoadSession` 重放为 oracle；② **meta 缓存**：与重放计数对账，漂移/不可读 = warn（可重建）；③ **events.idx 旁车**：`ReplayIndexLoadFile` 判 hit/missing/stale；④ **飞行记录**：坏头 = error、截断 = warn、头全好 = info；⑤ **运行 journal**：新增 `RunJournalAudit` 把 `RunJournalScan` 此前静默跳过的坏 JSON / 哈希失效 / 版本不符 / seq 空洞具名计数，损坏 = error。plain 逐行 findings，json 信封 `{ok,session,dir,events,messages,counts,journal,findings}`；退出 0 无 error / 1 用法或会话不存在 / 2 数据损坏。**诚实边界（R912 更正）**：初版事实面只读，但 `LoadSession` 仍会自愈 `events.idx`（stale 即删、按需重建），与「只读体检」承诺不符；R912 已改为 `LoadSessionReadOnly` 全路径零写。不自动修 torn tail、不退役 intent、不重写历史。**门测**：`test_journal` +1（坏行/伪造哈希/坏 seq 具名计数）、`test_phase1` 解析矩阵；真机：健康会话 `ok=TRUE` 退出 0；注入 bad journal + v1 flightrec + meta 漂移 → 3 面同时具名、退出 2；中段坏事件行 → `bad_line: line 3` + `load_failed` 退出 2（体检不因 `LoadSession` 抛错而只回一句 session corrupt）。 |
| **R922 修复资格单源 + 六面复跑同源（2026-11-06，R921 真机登记的独立缺陷）**：R913 在 CLI 留了 `if R.ErrorCount > 0` 的双重守卫，R914/R916/R917 把 journal/tool_ledger 的 warn/damage 也计入 `R.ErrorCount` 后，守卫把**非真源** error 一律写成死理由 `event source has unrepairable findings; no safe repair`：真机场景 A「flightrec 坏头（error）+ 可修 torn tail」被过度拒修且谎报理由（`actions=[]`）；场景 B「坏 journal 行（CLI 追加面 error）+ 真源健康」同样谎报。且 `--apply` 后 `R2 := SessionIntegrityCheck(...)` 只跑前四面，漏掉 CLI 追加的 journal/tool_ledger findings → 可谎报健康（负控 B 实测 `ok=True rc=0`）。修法：① owner 层公开 `EventSourceHasUnrepairable`（R913 自己的 fail-closed 单源，逐行判真源），CLI 守卫改用它，只拒真源真不可修并附具体行号（`unrepairable event line 3; refuse repair`），其它失败由 `SessionIntegrityRepair` 的 `AErr` 如实回传；② 抽 `BuildVerifyReport` 六面单源（前四面 + journal + tool_ledger 全经 `IntegrityAddFinding`），前置报告与 apply 后 `R2` 共用。语义明确区分「修复动作成功」与「会话仍不健康」：场景 A `--apply` 输出 `applied=true` 且 `torn_tail applied=true`，但因 flightrec 坏头未消除 → `ok=false rc=2`；post verify `warnings=0 errors=1`。**门测** `check_cli_contract.py` 新增 `probe_verify_repair_scope`（场景 A/B 真机会话 + 六面 error face 断言 + plan 列 torn_tail + apply ok/rc 同源 + R2 含 CLI 面），旧行为 **5/89 红**；实现级负控 A（完整改回旧守卫+旧理由）→ 5/89 红、负控 B（R2 改回裸 `SessionIntegrityCheck`）→ `R922 apply 复跑必须含 CLI 追加面 — ok=True rc=0` 1/89 红，逐字节还原均 91/91 绿；负控 C（`RepairOk` 改回 `(not ApplyMode) or R2.Ok`）→ dry-run 谎报 `ok=True rc=0` 1/91 红。`--repair-plan` 与 `--apply` 统一 `RepairOk := R2.Ok`，损坏会话 plan 也 `ok=false rc=2` 但仍列 `torn_tail` 计划。R913 真源真坏（中段坏行）仍具名拒修退出 2，契约兼容。 |
| **R921 修复模式 json 单文档 + ok 同源（2026-11-06，集成一致性收口）**：R910/R912/R913/R914/R916/R917 多轮叠加后，`--format json` 与 `--repair-plan`/`--apply` 组合时 `CliSessionVerify` 串行打印 `IntegrityReportJson`（体检报告）与 `IntegrityRepairJson`（修复信封）两个 JSON 对象，stdout 非单文档（`json.load` 报 `Extra data`），而所有其它 `--format json` 子命令及 `check_crash_matrix.py` 都是单文档消费。附带同源漂移：修复信封 `ok := (AErr='')`、报告 `ok := R.ErrorCount=0`、退出码又按 `R.Ok/R2.Ok`，三套判据（apply 成功但复跑体检不 ok 时信封 `ok=true` 却退出 2）。修法：修复模式 json **只输出修复信封一个文档**（非修复模式仍是单个完整报告；plain 两模式保留完整报告 + 修复行），`IntegrityRepairJson` 的 `ok` 改由调用方单一 `RepairOk` 传入并**同时驱动退出码**。门测 `check_cli_contract.py` 新增 `probe_verify_repair_json`（真机最小会话：健康 plan/apply 单文档 + 信封键白名单 + `applied` 与旗标一致 + `ok` 与 rc 同源；中段坏行拒修单文档 `ok=false` rc=2 具名 error），旧行为 58 项中 3 项红（`Extra data`），修后 76/76；实现级负控 A 改回双写 → 3/58 红、负控 B 拒修分支 `AOk` 改 True → `R921 拒修 ok=false — ok=True` 1/76 红，逐字节还原均绿。**登记 R922（本刀不摊）**：真机另发现「flightrec 坏头（非真源 error）+ 可修 torn tail」时 R913 守卫 `R.ErrorCount>0` 用写死理由 `event source has unrepairable findings` 过度拒修且谎报、且 `--apply` 后 `R2 := SessionIntegrityCheck(...)` 漏 CLI 追加的 journal/tool_ledger findings；属独立语义缺陷，证据 `~/.cache/gotmp/opencode/r921-r2`。 |
| **R917 完整性报告 counts/findings 单源（2026-11-06，自洽性修复）**：R914/R916 让 CLI 把 tool_ledger 结论单独 `WriteLn` 并手工 `Inc(R.WarnCount)`，导致 json 自相矛盾——真机 `counts.warnings=1` 但 `findings` 零 warn（plain 有 `warn tool_ledger unresolved_call` 行、json 无对应 finding），这正是 opencode 审计点名的「读模型与事件源不一致」同族。修法：`session.integrity` 把私有 `AddFinding` 公开为 `IntegrityAddFinding`（计数 Error/Warn/InfoCount 与 Findings 数组由同一处驱动，20 处内部调用统一改名）；CLI 删除所有手工 `Inc(R.WarnCount/ErrorCount)` 与重复 `WriteLn`，journal/ledger 的 error/warn/info 与**逐条** `unresolved_call`（带 call/tool/params_hash）全部经该函数追加；`R.Ok := R.ErrorCount = 0` 单源重算。plain 与 json 共用同一 findings 数组。**门测** `test_session` +1（counts 与 findings 各severity 计数逐项相等）；`check_crash_matrix.py` 四阶段都断言 `len(warn findings) == counts.warnings`，负控：改回「只 Inc 不加 finding」→ `counts/findings disagree: warnings=1 vs []` RC=1，还原 RC=0。 |
| **R916 显式重跑取代未决工具意图（2026-11-06，R914 契约收口）**：`session recover --retry` 是用户显式批准的重跑（同族于 grok `turn_resumed` / 本仓 `ClaimResume` 的显式动作留痕）。R914 初版遗留：重跑用新 turn id，旧 turn 的 in-flight intent 永久残留、`session verify` 永远挂 warn，无法区分「未处理」与「已重试但仍未知」。修法：`runtime.tooljournal` 新增 `supersede` 行与 `ToolLedgerSupersede`（reason 记明 `session recover --retry`）；recover 在 `J.Flush` 后对该 turn 的每个 in-flight 项逐条落 supersede（失败只警告不阻断 retry，台账是凭证非前提）。审计配对优先级 `commit > supersede > in-flight`：被 supersede 的 intent 从 `InFlight` 移到新计数 `Superseded`，`ToolLedgerInFlight` 只列 active 未决；`session verify` json 增 `tool_ledger.superseded`、plain 增 `info tool_ledger superseded: … side-effect state is still UNKNOWN (not reported as committed)`。**诚实边界**：supersede **不是 commit**，不把未决断言为已提交、也不注入「未执行」合成结果；只表明「用户已显式批准重跑，副作用状态仍未知」。孤儿 supersede（无对应 intent）→ `OrphanCommit` 具名。**门测** `test_journal` +1（supersede 后 `InFlight=0 Superseded=1 Committed=0`、active 列表空、伪造 orphan 具名）；真机：SIGKILL at `tool_inflight` → `in_flight=1` warn → `recover --retry` → `in_flight=0 superseded=1 warnings=0` 退出 0。 |
| **R915 工具台账跨 turn seq 续写（2026-11-06，R914 回归修复）**：R914 把 `FLedgerSeq` 放在 `TTurnMachine` 实例里、每 turn 从 0 起，但台账是会话级文件且 `ToolLedgerAudit` 要求 seq 严格递增——真机复现「同一会话连跑两 turn 各 1..20」→ 第二 turn 20 行全被判 `BadSeq`（`damage=20`、健康会话 `session verify` 假红退出 2）。修法：`runtime.tooljournal` 新增 `ToolLedgerMaxSeq(ASession, APersistDir)`（只读扫描本会话最大 seq，坏行/跨会话行跳过）；`LedgerIntentBatch` 每批开始时把 `FLedgerSeq` 设为该值续写，而非 turn 局部计数。**门测** `test_journal` +1（模拟跨 turn 新实例续写 1..40 严格连续、全 settled、零 BadSeq；foreign session 返 0）。真机：连跑 3 turn × 10 轮 → 60 行 `strictly=True max=60`、`committed=30 in_flight=0 damage=0` 退出 0。 |
| **R914 工具 intent-commit 台账（2026-11-05，三仓对照 §3.35）**：三仓审计一致确认无「工具执行前落持久意图、崩溃后可判定副作用是否已提交」的产品面（codex rollout 只重建历史 + `ExecCommandBegin` transient 不落盘；opencode `Tool.Called` durable 但 `restart.ts` 自认 at-least-once、`file-mutation.ts` TODO 承认窗口无幂等；grok workflow journal 是「执行后 result 日志」+ 文档明说 "resume is not exactly-once"）。本仓新增 `runtime.tooljournal`：`<PersistDir>/.run/toolcalls.jsonl` 追加式，`intent` 行（session/turn/call/tool/params_hash/hash）**先 `F.Sync`（fsync）后 dispatch，落盘失败即整批不执行**（fail-closed，拒 codex persist 失败不阻断）；工具结果进事件轨后落 `commit`（state=ok/failed）。`session verify` 第六面由 CLI 层直接问 owner（依赖朝内合规）：`tool_ledger` json 块 + plain `info tool_ledger …`；**in-flight（有 intent 无 commit）= 未决，报 warn 并逐条列 `call`/`tool`/`params_hash` 交人工对账**，不自动重放、不由模型续跑、不注入「未执行」合成结果；坏行/坏 hash/坏 seq/孤儿 commit = error。`DoTools` 在 `ExecuteBatch` 前落 intent、`RecordMessage` 后落 commit；`hook 中止` 保持 in-flight 未决。**诚实边界**：不声称 exactly-once 副作用（写文件/执行命令无法被原子化），只声称意图可判定；同 `(turn,call)` 多轮重发按逐对抵消结算，不误判重复。**门测**：`test_journal` **17/0/0**（+5：往返 / in-flight 可见 / 坏档具名 / 哈希单源 / 同 call 多轮）；`scripts/check_crash_matrix.py` 新增 `tool_inflight` 阶段（replay fixture 发 tool_use → 真实 SIGKILL 落在 intent 已 fsync、工具未 dispatch 窗口）断言崩溃后 `in_flight=1` + warn 可见 + 无 damage + 退出 0 + recover 仍可见未收尾 turn。真机：10 轮工具调用逐对 `committed=10 in_flight=0 damage=0` 退出 0；SIGKILL 负控 4 阶段全绿。`CODE888_REPLAY_FIXTURE` 演练 env 默认关，生产零行为变化。 |
| **R913 会话完整性体检显式修复（2026-11-05，三仓对照 §3.34）**：R910/R912 把「损坏」变得可见且零写，但三仓审计确认 codex（坏尾只补换行不截断）、opencode（无 repair）、grok（坏行只跳过、无会话修复）都没有产品级修复命令。新增 `session verify --repair-plan`（dry-run 零写）与 `--apply`（显式写）：只修两类可证明安全项——① 无尾换行的半写尾行（前缀逐行经生产 codec 校验后，**先写 `events.jsonl.corrupt` 原子备份**，再原子写回完整前缀，即截断半写字节而非补换行）；② 坏/stale 派生 `events.idx`（先写 `events.idx.corrupt` 备份再 `ReplayIndexDrop`，下次普通装载重建）。拒修 fail-closed：中段坏行 / 完整但非法尾行 / 真源缺失 / 前缀不可解析 / 备份已存在 / 写失败一律具名 `refuse repair` 且退出 2；owner 层 `EventSourceHasUnrepairable` 与 CLI 层 `R.ErrorCount>0` 双重守卫（初版只 CLI 兜住，门测 `unparseable prefix refuses repair` 曾 242/1/0 变红后补 owner 层）。`ParseVerifyOptions` 使 `--repair-plan`/`--apply` 互斥、重复即拒；json 修复信封 `{ok,session,applied,error,actions[]}`。不改 meta 漂移 / journal 坏行 / 飞行记录坏头 / 中段事件坏行。**门测**：`test_session` +1（dry-run 零写字节级不变、apply 后备份保留且 post-verify 零 warning、中段坏行拒修）、`test_phase1` +1（旗标互斥/重复/未知项矩阵）；真机：dry-run 全目录 `size+mtime_ns+SHA256` 快照 `identical=True`；apply 后 `warnings=0`；中段坏行 `--repair-plan` 退出 2 且 `error: … repair refused: event source has unrepairable findings`。 |
| **R912 会话完整性体检真正零写（2026-11-05，诚实性修复）**：R910 文档写「事实面只读、派生缓存沿用生产自愈」，但用户跑 `session verify` 时 `LoadSession` 仍可能删 stale `events.idx`、截断 torn tail、回写重建索引、建目录——与 R901「纯读路径不写盘」同族缺陷。修法：`session.core` 新增 `FReadOnlyLoad` 内部位与 `LoadSessionReadOnly` 门面（与 `LoadSession` 同一生产折叠路径，仅关闭写）；受影响写点逐个封口——`EnablePersist` 不 `MkdirAll`、`HealTornTail` 不 `Truncate`、`TryLoadFromReplayIndex` 不 `ReplayIndexDrop`/`ReplayIndexStore`、全量装载不 `ReplayIndexStore`、析构不 `FlushPersist`。`session.integrity` 改走只读装载；默认 `LoadSession` 逐字不变。**门测**：`test_session` +1（放坏 `events.idx` 后体检：文件仍在、字节不变、stale 双 warn）；活体零写证明：健康会话与坏索引会话分别对会话目录全部文件做 size+mtime_ns+SHA256 快照，`session verify` 前后 `identical=True`；负控为 R910 初版行为（坏索引会被删）。 |
| **F12 等位 shed 满丢归生产者桶（2026-09-28，同日收口）**：`TurnWaitShedLocked` 把 shed 错帧往连接 Sink 做 `TryEnqueue`，满而丢时按字节记了 `PumpLost`——桶错了。`PumpLost` 是泵已出队但写失败，`SlowDrop` 才是生产者遇满丢弃；shed 错帧的生产者就是持 `TurnWaitMu` 的排空调用方，与 `ConnWrite`、agent turn 响应、事件同属生产者侧。修法：满丢分支 `OutStatPumpLost` 改 `OutStatSlowDrop`，一行；注释 F9 句同步改 F12。附带测试钩子：`TTurnWaiter` 类型由实现段上移接口 + `TurnWaitShedLocked` 前向公开（B95 例，行为零改），门测直驱。门测 `TestTurnWaitShedFullDropsSlowDrop`（`tests/server/test_agent.lpr`：cap=1 Sink 先填满，直调 shed，断言 `ShedTurn+1`、`SlowDrop>0`、`PumpLost` 零动；红态两段：先类型缺失编译失败，再错桶行为失败；单线程零关停零等待）。实测：agent 81/81、daemon 40/40×4、sched 20/20、rpc 13/13、transport 8/8。对照见 reference-codebases.md §3.30。 |
| **H1 注入 root 前缀加分隔符边界（2026-09-28，同日收口）**：`BuildInjectedText` 磁盘回退的 root 归属用纯字符串前缀判定——`Root=/tmp/root` 时 `/tmp/root-evil/pwn.txt` 同样通过，同胞目录越界注入。修法：前缀命中后剩余首字节须为 `/`（Root 自身相等即文件本身亦可）；`..`/symlink 归一另刀。门测 `TestTurnInjectRootSiblingRejected`（`tests/server/test_agent.lpr`：`root/` 与 `root-evil/` 同级各一文件，一次 turn 带两 `file://`，断言 `injected=1`、合法内容到达 provider、越界内容零出现；红态 `injected=2` 行为失败）。实测：agent 82/82、daemon 40/40×3、sched 20/20、rpc 13/13、transport 8/8。对照见 reference-codebases.md §3.31。 |
| **H2 出站 Sink 默认容量单源（2026-09-28，同日收口）**：默认 256 以字面量散在两处装配点——直连路直写 `Create(256)`，reactor 路另写 `if 注入>0 … else 256`。修法：`kDefaultOutCap = 256` 具名常量 + `NewOutSinkCap` 纯函数（注入>0 即注入值，否则默认），两路同调一源；默认行为零变化。门测 `TestOutSinkCapSingleSource`（`tests/server/test_agent.lpr`：默认/注入 8/负值归零三分支断言；红态缺符号编译失败）。实测：agent 83/83、daemon 40/40×3、sched 20/20、rpc 13/13、transport 8/8。对照见 reference-codebases.md §3.32。 |
| **H5 帧分隔符只认 CRLF（2026-09-28，同日收口）**：`TryReadFrame` 注释写头结束接受 `"\r\n\r\n"（或 "\n\n"）`，实现只扫 `#13#10#13#10`——纯 LF 帧既不成功也不致命，永久等更多数据，名实不符且零覆盖。修法：改注释钉住仅 CRLF（收紧不放宽：写端 `FramePayload`、读端扫描、`+4` 步长三处一致；新增 LF 容忍等于扩大走私面，零调用方需要）。门测 `TestFrameCrlfOnlyPinned`（`tests/server/test_rpc.lpr`：CRLF 成帧 + LF 等待非致命位针不动；红态按注释写法断言成帧干净失败）+ `TestLfFrameEofNoResponse`（`tests/server/test_transport.lpr`：内存 IO 直驱循环，LF 帧静默等 EOF 无响应）。实测：rpc 14/14、transport 9/9。对照见 reference-codebases.md §3.33。 |
| **H-A 连接余量字节记账归连接自有锁（2026-09-28，同日收口）**：`TConnSink.FPendingBytes` 生产者线程 `Inc`、writer/pump 线程 `Dec`、读裸读 + 负值钳零——C11 注释称“锁由通道内部保证”，但通道锁不覆盖该字段，多核 read-modify-write 丢更新，钳零把下溢藏成 0，摘除孤儿记账随负载漂。修法：`TConnSink` 自有 `INativeMutex`（构造期建），两 `Inc`、两 `Dec`、读同锁；全局七桶仍归 `GDelivMu`。门测 `TestConnSinkPendingBytesConcurrent`（`tests/server/test_agent.lpr`：`ThreadPool` 4 生产 + 1 消费真并发，多轮，全排空后余量恒 0；红态丢更新致余量漂正干净失败）。对照见 reference-codebases.md §3.34。 |
| **H-B 关后提交许可门与配对回滚（2026-09-28，同日收口）**：core `TThreadPool.SubmitDirect` 关后直接 `Exit`（无抛错无回值）——关停期三处提交静默丢任务：等位准入丢意图（无 shed 无计数无帧）、快路丢堆 `Args` + 在飞/门席位泄漏、drain wedge 丢后 `Active` 卡 True + `Refs`/在飞泄漏（摘除等在飞归零即挂死）。修法：`TurnSubmitAllowed`（阶段未进 `psDispatchDone`；判定与提交间 ns 级交错窗口仍在，关掉的是确定性丢弃；core 返回值是反哺事项）+ 三处守卫：等位 `TurnWaitAdmitOrShedLocked`（拒收就地 shed，waiter 完好）、快路拒收 `TurnFastSubmitRefused`（席位 + 在飞双归还 + 具名 -32002，`Submitted` 不计数，堆 `Args` 释放）、wedge 拒收就地回滚（同临界区 `Active` 复位 + `Dec Refs` + 在飞归还 + `DrainRefused` 计数；不调 `DrainRefRelease`——它再取 `D^.Mu`，持锁重入死锁；帧留 Inbox 随摘除收尾）。锁序无新增（TurnWaitMu→StatsMu、D^.Mu→StatsMu 均为既有顺序）。门测 `tests/server/test_agent.lpr` +4（许可四阶段 + 等位拒收 shed 配对 + 快路拒收配对 + `DrainRefused` 边缘；红态缺符号编译失败；快路放行路由洪泛套件覆盖，wedge 放行路由 drain 套件覆盖）。实测：agent 88/88×2、daemon 40/40（首轮 C9 在 load~47 下 sustained=9 越 8，同既往负载抖形，重跑即绿）、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.34（H-B/H-C 排队注记）。 |
| **H-C 关停排队有界排空 + 丢弃有数（2026-09-28，同日收口）**：core `TThreadPool.Shutdown` 把队列未派发任务 `FreeNode` 丢弃不执行——H-B 挡住关后新提交，关停时刻已在队列里的任务仍静默消失（drain 帧不到 handler、turn 意图消失 `Submitted-Completed` 虚高、续跑泵任务丢后挂流 turn 永不收尾）。修法：`WaitPoolDrainBounded`（`PendingCount` 零即止 + `WaitAllTimeout` 总 deadline 循环 2s/池，补偿 core 单次等待语义；nil 池返 0）+ 三池 `Shutdown` 前各一段有界等（dispatch→turn→续跑，阶段机原序不动）+ 配对计数（dispatch 域补 `DrainDone`：正常收工 +1，wedge 拒收不走；丢弃数 = 关停后 `Submitted-Done` 差值，纯算 `ShutdownDropCount`，Pre 锚钳零）。拒逐任务 shed 响应（core 无排队枚举 API，`FQueue` 私有，`SubmitBatch` 截断不可观测；重建任务注册表锁与生命周期双风险）。core 反哺候选（本刀不动）：`SubmitCounted: Boolean` + `Shutdown` 排空分支持锁 `FDropped`。门测 `tests/server/test_agent.lpr` +4（快任务排空归零 + 阻塞池限时返余量 + `ShutdownDropCount` 三边 + `DrainDone` 边缘；红态缺符号编译失败）。实测：agent 92/92×2、daemon 40/40、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.35。 |
<!-- 一刀一行：新收口追加新行，禁止同行续接（同行续接曾致合并冲突） -->
| **H-D 摘除孤儿余量全记（2026-09-28，同日收口）**：摘除分支有在飞 turn 时只报读侧 `Pending` 字符串长度，漏掉出站 `Sink.PendingBytes`——有在飞恰是最常见摘除（turn 中掉线），余量系统性漏记，`Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost` 对不上。修法：有在飞分支同样加 `Sink.PendingBytes`（两分支同一表达式，抽纯算 `DetachOrphanLostBytes` 门测锚点；泵刷→记账→关 Sink 时序不动）。门测 `TestDetachOrphanLostBytesArithmetic`（`tests/server/test_agent.lpr`：四边纯算；红态缺符号编译失败）。实测：agent 93/93×2、daemon 40/40、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.36。 |
| **H-E 泵面关后提交门（2026-09-29，同日收口）**：H-B 只守三处同步提交点，泵面无门——`TPoolPump.Submit` 直调续跑池 `SubmitDirect`，`StartTurnMachine` 入口在 `RetainInFlight + New(Ctx)` 之前无许可判定。关停期泵提交命中已 `Shutdown` 的池即静默丢弃：续跑票/`ArmResume`/owner 票/门席位/在飞/堆 `PTurnCtx` 全悬空，无计数无响应。修法：双守卫同 H-B 形状——`PumpSubmitAllowed`（阶段未进 `psAsyncDone`，续跑池最后才关故阈值晚于 turn 门）+ `TPoolPump.Submit` 内守卫（拒收即 `PumpRefused` +1 返，签名不动，泵调用方票据走自有 `finally` 归还）+ `StartTurnMachine` 入口同阈值守卫（经 `PumpShutdownPhase` 只读回调问门，daemon 接口段 `uses code888.provider` 补缝、`code888.server.daemon` 只进 agent 实现段，无循环依赖；不过即 `Exit(False)` 落在 `Retain + New` 之前，走既有同步回落/错误分支，gate 由 `HandleTurnRun finally` 归还）。借 opencode/grok-build 显式失败语义（拒收可配对）；借 codex/grok-build 拒收不占数（门不过即不持有任何票据）；拒改 `ILLMPumpSubmit.Submit` 签名为布尔（涟漪进 provider/request/runtime 三单元，破单模块）；拒动 `runtime.turn.pas:1142-1145` 直调点（runtime 反向 `uses` server 倒置分层，列反哺候选：给 `TTurnMachine` 注入 `Allowed` 谓词）。门测缝 `NewPoolPump`（行为零改，只直驱拒收分支）。门测 `tests/server/test_agent.lpr` +3（泵门九阶段 + `PumpRefused` 边缘 + 真池拒收同步零等待/回 Running 即跑；红态缺符号编译失败，`PumpSubmitAllowed` 缺失即红）。实测：agent 96/96、daemon 40/40、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.37。 |
| **F13 阻塞 Enqueue 死码退役（2026-09-29，同日收口）**：`TConnSink.Enqueue`（core `Send` 阻塞语义）产品调用点为零——F9/F10/F12 已全转 `TryEnqueue + SlowDrop`，仅门测直驱保留；三处注释仍称阻塞路保留，名实不符。修法：删 `IConnSink.Enqueue` + `TConnSink.Enqueue` 声明与实现，三处注释同步改 `TryEnqueue` 口径（`conn.pas` 头注/类注/H-A 注与 `daemon.pas` reactor 写端注；F9/F10 沿革行“旧 Enqueue 阻塞”如实保留），门测 `tests/server/test_daemon.lpr:840` 直驱改 `TryEnqueue`（空槽同成功，断言加返回值）。零行为变化：产品路径本就只走 `TryEnqueue`。门测无新增（红态为删除后旧名引用编译失败，探针已证 `Identifier idents no member "Enqueue"`；放行路由由既有出站/关停套件覆盖）。实测：agent 96/96、daemon 40/40、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.38。 |
| **H-F 关停丢弃数落盘（2026-09-29，同日收口）**：H-C 三处 `WaitPoolDrainBounded` 返回值直接丢弃，`ShutdownDropCount` 全仓零调用——注释写“丢弃数 = 差值，由调用方快照配对”但调用方从未配对。关停排队任务被 `Shutdown` 丢弃后 `QueueDepth` 永久残留，多段先后起停旧差值污染新段；续跑池连可配对的计数器都没有。修法：三池丢弃各落一数——turn 池前后 `Submitted/Completed` 经既有纯算记 `ShutdownDropped`，dispatch 池前后 `DrainSubmitted/DrainDone` 同形记 `DrainDropped`，续跑池记 `Wait` 返回余量为 `AsyncDropped`（预算内排空即 0；Wait 与 Shutdown 间完成的竞态只使实丢更小，余量是诚实上界）。计数只加不减，收尾接线无锁持有（快照与记数皆 `GStatsMu` 内，无新锁序）。借 codex 关停报告逐项枚举（`thread_manager.rs:206,1184`）；借 grok 被取消仍计数；拒逐任务 shed 响应（H-C 已拒，理由沿用）；拒续跑泵任务全生命周期计数（完成点散在各续跑段，进 runtime 倒置分层，列后刀）。门测 `tests/server/test_agent.lpr` +4（三计数边缘 + 收尾配对字段选择纯算；红态缺符号编译失败）。实测：agent 100/100、daemon 40/40、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.39。 |
| **H-G 回退 writer 泵损落桶（2026-09-29，同日收口）**：同一事件“已出队但对端已走”，reactor 泵按整帧记 `PumpLost`，旧 `RunConnWriter`（直连/回退路）异常即 `Break` 不记——差额 `Enqueued-Flushed` 在回退路无桶可归，C11 闭环只覆盖健康 reactor 路。修法：异常分支按整帧记 `PumpLost`（与 reactor 泵 `W` 未定口径同形；成功分支 `Flushed` 本就记）。借 codex 原因分桶（`realtime_conversation.rs:746-754`）；拒分异常种类（死因间无可操作差异）；拒动 `CloseConnWriter` 时序（B11 已绿）。门测 `tests/server/test_daemon.lpr` +1（死连接直调：`PumpLost+Len`、`Flushed` 零动、`Done` 照常；红态行为失败 `expected: 12`）。实测：agent 100/100、daemon 41/41、rpc 14/14、transport 9/9、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.40。 |
| **H-E2 泵门回调装配 runtime（2026-09-29，`PumpShutdownPhase` 退役）**：H-E 在 `StartTurnMachine` 入口直问相位回调，前置拒收；runtime 侧 `TTurnAllowedFn` 落位后，同一阈值有了正式注入面。修法：`BindLocal` 单点装配 `Rt.SetTurnAllowed(@PumpSubmitAllowed)`（新建/重载两条创建路径同经本漏斗）；`StartTurnMachine` 删前置问门——拒收由 `TTurnRunner.RunMachine` 入口判定（机器不建返 nil，落既有 False 分支：`Dispose(Ctx)` + `ReleaseInFlight` + 同步回落，与此前前置 `Exit(False)` 同语义，仅多一次 Ctx 建/释且仅关停期）；删 `PumpShutdownPhase` 声明与实体（全仓零引用，缺失即编译失败）。阈值与语义零变化（仍未进 `psAsyncDone` 即许）。门测：`TestPumpSubmitAllowedPhases` 删两条相位镜像断言（阈值断言逐字保留）；拒收真分支由 runtime 侧 `test_steer` 新门测覆盖（deny 即返 False + 泵零触碰）+ `TestPoolPumpSubmitRefused` 不动。经真实连接的端到端拒收走不到本门（drain 快路先 shed，见门测注记）。对照见 reference-codebases.md §3.37（阈值与借/拒结论不变）。 |
| **H-I 传输半包与坏帧头有数可查（2026-09-30，同日收口）**：`TransportReadFrame` 两处静默——头到体半截逢 EOF 即 `AEOF` 返回、`Buffer` 残片丢弃，`RunJsonRpcLoop` 一律 `Break` 无响应无计数，请求凭空消失；坏帧头（`AFatal`）掐断整条循环，已缓冲的后续合法帧一并作废；另无读 deadline，大 `Content-Length` 慢滴可 park 读线程。修法：只补计数、语义钉住不动——`transport.pas` 新增 `TTransportReadStats{TruncatedFrames, MalformedFrames}`（`Mutex` 守护快照，`ConnDeliveryStats` 同形）：EOF 时缓冲残留非空记 `Truncated` +1（帧边界干净 EOF 不记），`TryReadFrame` 判 `AFatal` 记 `Malformed` +1；`Break` 语义与既有 `TestBadFrameStops`/`TestLfFrameEofNoResponse` 断言逐字保留。借 codex 仅帧边界 EOF 算干净（截断即具名错误）；借 opencode 类型化流错误与 Bedrock 不完整留缓冲纪律；借 grok `channel_full/channel_closed` 分路遥测。拒跳过坏头续解后续帧（长度前缀无自同步，codex 二进制帧同理）；拒本刀加读 deadline（需时钟注入 + 签名改动，另起一刀；三家稳态帧读同样无 per-read deadline）；拒 `Queue.unbounded + CloseEvent` 哨兵（有界 `IChannel` 前提不同）；拒以三家无计数器为由不做计数（可告警指标是三家的缺口）。门测 `tests/server/test_transport.lpr` +2（半包 EOF 与坏帧头各一，内存 IO 直驱、entry-relative 差值、单线程确定性；红态缺符号编译失败）。实测：agent 101/101、daemon 41/41、rpc 14/14、transport 11/11、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.42。 |
| **H-J 传输读 deadline 防 slow-drip（2026-09-30，同日收口）**：`TransportReadFrame` 循环无时间界——对端半截后 1 字节/分钟慢滴，`ReadFn` 恒有返回，`AEOF` 永不到，读线程永久 park；stdio 与 TCP 两条产品路共用同一循环，一处 park 即占一条线程。修法：循环内双 deadline、无新线程无 timer——`transport.pas` 新增 `TTransportReadProgress{Clock, FrameStartMs, LastByteMs, FrameBytes}`（调用方持有随 `Buffer/FramePos` 回传，`nil` 即 `GetTickCount64` 实钟，经 `nextpas.core.time` facade）+ `kTransportFrameTimeoutMs/kTransportIdleTimeoutMs` 双具名常量：帧层从首字节起算、仅完整帧到达才重装（碎字节不续命，慢滴必到期）；idle 层任一字节即重装（空连接占线程亦到期）；到期走 H-I 同路（残留非空记 `Truncated`，`RunJsonRpcLoop` 照常 `Break` 无响应，干净 EOF 仍静默不记）。借 codex pong-deadline 做 `select` 一臂 + 仅有效进展重装；借 opencode 分层命名与“成功收到才重装”；借 grok `min(4×ping,120s)` 取严思想 + `checked_add` 饱和（`High` 钳位防回绕）+ kill 走正常结束语义。拒 tokio/select/sleep/prune/Promise.race/AbortSignal 整套（线程模型不可移植，内联 ms 比较代替）；拒任意字节重装 frame 层（1 字节/分钟可永久续命）；拒心跳保活帧（破坏 `Content-Length` 成帧）；拒超时回错（对端半死写不出去，且推翻 H-I 已钉语义）；拒本刀碰 connect/握手层（另刀）。门测 `tests/server/test_transport.lpr` +2（frame 慢滴到期 + idle 空转到期；内存 IO 直驱 + 注入时钟/可控滴灌、entry-relative 差值、单线程确定性；红态缺符号编译失败；另补 revert-impl 回退验证 8 缺符号）。旧 `RunJsonRpcLoop` 改经 progress 实钟入口，11 个既有断言逐字绿即回归锚。实测：agent 101/101、daemon 42/42、rpc 14/14、transport 13/13、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.43。 |
| **H-K reactor 首帧超时可观测（2026-09-30，同日收口）**：reactor 读路径只认字节不认时间——建连后一字节不发的连接永久在挂（`PumpIdle` 不置位、`IsFull` 为假，sweep 的 F10 复核双条件永不成立）；H-J 只守了阻塞循环，reactor 非阻塞路是 sweep 视野盲区。修法（可观测行）：`daemon.pas` 新增 `kReactorFirstFrameTimeoutMs` 具名常量 + `FirstFrameTimedOut` 判定纯算（首字节时刻 + 超时窗 + 当前时刻 → 是否到期；干净空闲无残留永不到期，时钟回拨不误杀；H-D `DetachOrphanLostBytes` 同形，零 IO 零锁）。借 codex 空闲驱逐（`close_expired_clients` 发 `ConnectionClosed`）+ 仅有效进展重装；借 opencode `prune`/超龄重建（sweep 复核即 prune）；借 grok RTT-only（空转不续命）。拒新 timer/线程（sweep 即既有复核点）；拒字节率（除法加窗口平均，一刀只取二值判定）；拒摘除前回错（对端半死写不出去）。真机摘除接线经复现证伪（`ReactorDetachConn` 的 `Server.FreeDeferred` 在飞归零与 `control/shutdown` 归属事件竞态，20s 关停 bound 收不回——收尾配对另刀），本刀只落可观测判定 + 常量，摘除接线不动。门测 `tests/server/test_daemon.lpr` +1（纯算四边：窗外到期/窗内幸存/干净空闲/时钟回拨；零 IO；红态缺符号编译失败；另补 revert-impl 回退验证 5 缺符号）。实测：agent 101/101、daemon 43/43、rpc 14/14、transport 13/13、superset 4/4、sched 20/20。对照见 reference-codebases.md §3.44。 |


## 4. 方法面（最小集，可扩展）

### 4.1 标准 LSP（按需实现）

- `initialize` / `initialized` / `shutdown` / `exit`
- 其余 textDocument/* 按产品需要增量；**不**要求 Phase 1 实现完整语言服务器

### 4.2 code888 扩展（前缀冻结）

自定义 method / notification 使用前缀 **`code888/`**（或 `code888/*` 文档表）：

| 方向 | 示意 method | 作用 |
|------|-------------|------|
| 请求 | `code888/session/create` | 创建会话，返回 sessionId；可选 workspace 根（有则载无则建，对齐 D23 -s） |
| 请求 | `code888/session/load` | **必达并冻结语义（2026-08-14 升格，刀 17 落本体 / 刀 18 落 fork）**：按 id load，**不存在则错**（-32602 `unknown session`，对齐 D23 `-r` 严格语义与 codex thread/resume）；幂等（池内已有直接复用，**仅限纯 load**）；`root` 以磁盘记录为准（load 不接受 root 参数）；跨连接/跨进程经 home 持久化恢复。**fork（刀 18）**：可选 `beforeMessageId` 参数 → 复制父会话历史到该消息（含）为**新会话**——物理复制（D19 单一 Event 真源，父继续演进不影响子），新 id 自动生成（对齐 create 缺 id 语义），响应 `{id, parent}`（parent=父会话 id，meta `parent_session_id` 溯源）；分支点不存在 → -32602 `SessionOpFailed: fork point … not found`；fork 请求每次生成新分支（父在池内也 fork）；绑定新会话同样先推 `session_start` 事件帧 |
| 请求 | `code888/turn/run` | 等价 RunTurnText/Message；params 含 sessionId + 文本或 Message；optional `operationId`（MC1.4 K1 客户端铸幂等键，去重键=(sessionId,operationId)；缺席=不去重，向后兼容）。**K2 幂等语义（事件日志推导，D19 单源，无第二套 receipt 存储）**：真接受后、执行前追加 `operation_accepted{operationId,injected,ide_injected}`，终态追加 `operation_done{operationId,ok,response\|code+message}`（含错误体；准入前拒绝 shed/忙/cancel-skip/参数错/身份失败不录、可重试）。同键重试判定序：①在飞附着（owner admitted 单条目命中→挂附件，回 additive推送 `operation-attached{operationId}`，响应由原操作终态经附件换重试请求 id 回投，`HasResponse=False`）；②日志见 done→精确重放原 TurnResult；③仅 accepted（崩溃中断，条目随进程消失）→消息窗推导终态（accepted 后首 user 开窗/次 user 冻结/末 assistant 首 text part）；④皆无→正常执行。gate 后复检防排队双跑。**重放/附着响应**=原 TurnResult + additive `deduped:true`（旧消费者忽略）；错误终态=原码原消息。**保留窗**：会话日志修剪/压实后旧 accepted/done 痕迹消失→该键重试落回正常执行（幂等仅在保留窗内保证）。owner.FToken 单调代际为 K3/K4 复用同源 |
| 请求 | `code888/turn/cancel` | 等价 Cancel(sessionId) |
| 请求 | `code888/state/get` | 等价 GetState → 可序列化快照；L2-3 单快照读：内存缺席时按磁盘真相加载（`FindDiskWorkspaceKey` 在任一 workspace-key 下 `SessionExists` 命中 → 反解 root 经 `CreateOrGet` 载入本连接，走同一快照路径），磁盘缺席 → `-32602 unknown session`（只读分支永不创建会话），坏档 → 同码 `-32602` |
| 通知 | `code888/event` | 推送 protocol Event 或精简进度（含 sessionId）；per-connection 订阅过滤见下 |
| 请求 | `code888/auth` | **鉴权握手（S15）**：params `{token}` 常量时间比较；成功 → null 并放行后续方法；失败 → -32001 |
| 请求 | `code888/event/subscribe` | 覆盖式白名单 `{kinds:[...]}`（空数组恢复全收）；仅在表内 kinds 的事件推送本连接 |
| 请求 | `code888/event/unsubscribe` | 移出给定 kinds（空/缺省 = 清空恢复全收） |
| 请求 | `code888/control/ping` | 保活/可达性 → `"pong"` |
| 请求 | `code888/control/status` | `{version, authed, sessions, subscribed}` |
| 请求 | `code888/control/shutdown` | 优雅关停：响应 null + 停止 Accept（存量连接自然结束） |
| 请求 | `code888/commands/list` | **扩展面 Freeze（Wave 4 刀 16）**：三源合并命令表 `{commands:[{name,description,source}]}`，可选 `root`（有则叠加该根 skills，无则纯内置）；优先级 builtin > skill > mcp，同名先胜静默去重，256 上限；MCP prompts 预留（现恒空） |
| 请求 | `code888/ide/context` | **扩展面 Freeze（Wave 4 刀 16）**：IDE 单向推送 selection/tab 引用 `{selections:[{path,startLine,startChar,endLine,endChar}],openTabs:[...],activeTab}`；全可选键，path 必需 + 行列 ≥1 整数，否则 -32602；成功 `{"ok":true}`（server 级存最近一次；P2 刀 16 起消费注入 turn，见下行；扩展本体仓外实现） |
| 请求 | `code888/ide/context/get` | **扩展面 Freeze（Wave 4 刀 16）**：查询最近一次推送（未推送过 = 空上下文） |
| 请求 | `code888/session/export` | **导出 Freeze（Wave 4 刀 18）**：脱敏全量导出 `{sessionId!, sanitize?=true, destination?=file}` → 导出文档 `ExportDoc`；缺席 -32602；`destination:"link"` 恒过分享三态门（`disabled`→配置禁用理由，余→无 relay 理由；公网 relay 列非目标）；L2-2 起 CLI `export` 经 `server.udsrpc` 通道消费本方法（RPC 优先本地兜底，文案口径与本地同源） |
| 请求 | `code888/jobs/list` | **jobs 只读面（P2-8，2026-10-11）**：会话域在表快照只读 `{sessionId!}` → `JobsList`（见 §9.6）；只读放行（忙态可查）；缺席/未知会话走 scope 门既有 `-32602` |
| 请求 | `code888/permission/rules` | **L2-4 生效档位查询（无参只读，2026-10-03）**：daemon 自身装配单源（`PermissionProfileFromConfig` + 默认上下文，与 `SetToolsEnabled` 装配同源）→ `{"rules":行协议}`（`ExportPermRules` 行协议：`profile:` 首行 + `profile_status:` 档位审计行 + 规则/学习/外部询问/doom 阈值行）；CLI override 旗（`--allow/--deny/--profile`）是本地审计意图，不经 RPC（在场即走本地，B176 同族）；follower 放行（无 sessionId，不经 scope 门）；schema 方法集 25→26（位置 approval 后/documents 前）；门测 `test_agent`（daemon 方法 + schema 快照）+ `test_superset`（rules 文本边）+ `test_daemon`（L2-4 通道件 E2E） |
| 通知 | `code888/progress` | 可选：阶段/百分比 |

具体 JSON schema 实现期可细表；**不得**去掉 sessionId 路由键（池模式）。

### 4.3 Superset 行模型与分页（2026-08-31 冻结，S16）

**动机**：`server` 会话列表更丰富更有概念——以“用户消息为父节点、响应四归类为子节点”的树为心智，`control/status` 与 `state/get`（列表分支）首屏即全貌，TUI 直接按树渲染。

#### TSupersetRow（`code888.server.superset` 纯函数 `BuildSupersetRow` 构造）

| 字段 | JSON key | 类型 | 说明 |
|------|----------|------|------|
| `Id` | `id` | string | `sessionId` |
| `DisplayTitle` | `display_title` | string | 首条 user 文本 80ch 截断，不跨 UTF-8（`Utf8Truncate`，`CODE888_SERVER_PREVIEW_CHARS=80`）；缺失/空 → 回退 `id` |
| `ChildSummary` | `childSummary` | object | 见 `TChildSummary` |
| `LastActiveAt` | `lastActiveAt` | int64 | unix ms，单游标分页主键 |
| `WorkspaceKey` | `workspaceKey` | string | `repo/branch/workspace` 归一键（3 胶囊） |
| `Status` | `status` | string | `working\|idle\|failed` |

#### TChildSummary

| 字段 | JSON key | 类型 | 说明 |
|------|----------|------|------|
| `AssistantLines` | `assistantLines` | integer | 纯文本行数 |
| `ToolCount` | `toolCount` | integer | `tool_use` 计数 |
| `FailedCount` | `failedCount` | integer | 失败 `tool_result` 计数（`Err` 红点） |
| `TokenSummary` | `tokenSummary` | string | `FormatTokensCompact` 紧凑串（1K/1M/1B/1T 走 `CODE888_TUI_TOKENS_D*` 单源） |

```pascal
type TChildSummary = record AssistantLines, ToolCount, FailedCount: Integer; TokenSummary: string; end;
type TSupersetRow = record Id, DisplayTitle: string; ChildSummary: TChildSummary; LastActiveAt: Int64; WorkspaceKey, Status: string; end;
function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
function SupersetRowToJson(const ARow: TSupersetRow): TJsonValue;
function SessionChildSummary(const ASessId: string): TChildSummary; // code888.session 纯查询：FoldStreamDeltas + FormatTokensCompact
```

#### 接口变更

- `code888/control/status` → `{version, authed, sessions: TSupersetRow[], subscribed}`（`sessions` 由 `string[]` 升为 `TSupersetRow[]`，旧客户端忽略新增字段增量兼容）
- `code888/state/get` → 列表分支同 `TSupersetRow[]`，单会话详情仍走 `state/get` 快照；daemon 常驻下单快照读按磁盘真相 reload（`DiskHasMoreEvents` + `ReloadEntry`，与 turn 路同判定同源；L3 S1-daemon 双端跨连接内存滞后的收敛点）
- 控件/状态会话 schema 字段与上表一致：`id, display_title(80ch UTF-8 截断), childSummary{assistantLines,toolCount,failedCount,tokenSummary}, lastActiveAt, workspaceKey, status`

#### 分页（single-cursor；另刀未实现，现状为硬 64 钳位）

- 现状：列表分支只读 `sessionId`（无即列表），不读 `cursor`/`limit` 参数；`SnapshotSessions` 硬钳 `CODE888_SERVER_LIST_LIMIT=64`（`FEntries` 只追加先创先排，留前 64 + 磁盘补位即停；见 `code888.server.agent.pas` L2 注记）。
- 形状预留（另刀实现时启用）：`?cursor=base64(lastActiveAt+id)&limit=64`
- `limit` 缺省 `CODE888_SERVER_LIST_LIMIT=64`
- 比较键：`Reverse(lastActiveAt), id`（`lastActiveAt` 降序，`id` 字典序 tie-break）
- 服务端按 `boundary` 截断，同 `grok merge_and_paginate` 等价性但单键；超时不整表失败
- 错误回退：富化字段缺失时 `DisplayTitle=id`

**底座约束**：`uses nextpas.core.json` 仅序列化；`Utf8Truncate` 不跨字符；`SessionChildSummary` 不改持久化。

## 5. VSCode 集成（D24）

- **文档要求**：插件应支持 **CLI** 与 **LSP** 双路径（与 design-conventions 一致）。
- **实现可分期**：先 LSP 或先 CLI 均可，但契约与设置项须预留两者。
- CLI：`code888 analyze …`、会话旗标 D23。
- LSP：`code888 server lsp --stdio` 与 daemon 配置。

## 6. 核心函数

```pascal
{ M12 S2/S11: 两个真实入口（早期契约写作 StartLspServer(stdio)，实现已拆分为独立入口，以此为准） }
{ 刀 9: +ACfg（server 装配 config：档位/白名单键，不 owns）；刀 13: +AToolsEnabled（--tools 开工具面 S5） }
{ W2/P0-2: +ATenant（段统计租户注入，不做准入；CLI 经 exit-3 门恒传 ''，facade 直调注入；缺席即本地聚合键 ''） }
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;  // cli ccServerLsp --stdio 路径
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');  // cli ccServerDaemon 路径（S15 加 token）
procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');  // UDS 控制面（S15）
function ResolveServerToken(const AHome: string): string;  // env → server.auth 0600 → 首启生成（S15）
{ R902（2026-11-04）：首启生成分支先 `MkdirAll(AHome, PermDirDefault)` 再写 token 文件。
  此前全新机器（`$CODE888_HOME` 多级目录不存在）`server daemon` 首启硬失败
  `server auth: open failed (2): <home>/server.auth — no such file or directory`
  （rc=1，用户被迫先跑一次 `analyze` 建目录才能起 daemon）。对照同仓写惯例：
  `session.EnablePersist`/`worktree.store` 的 meta/save 均先建父目录。既有
  env 优先 / 0600 严格权限 / 空文件拒收 语义逐条不变；app 侧 `Code888Home`
  纯函数不动。门测 `test_daemon` **85/0/0**（`server token resolve edges (B124)`
  腿新增三断言：父目录整条缺失时仍生成 64 hex、文件存在、权限 0600）；
  负控：去掉 MkdirAll → 该腿红 84/1。真机：全新多级 CODE888_HOME 下
  daemon 首启存活（rc=124=超时存活）、auth 0600 生成、客户端可连。 }
function BuildServerSchema: string;      // 静态 JSON Schema（S15）
{ S-identity: 显式身份参数解析 + 严格枚举校验（B71 门，B95 起公开以便门测直驱，
  实现零改动；create/turn 双入口共用 fail-closed 门） }
function ParseIdentityParams(const P: TJsonValue;
  out AProfile, ASandbox, AErr: string): Boolean;  // profile∈read-only|workspace|full-access/sandbox∈none|bwrap；非法枚举/非 string/缺 bwrap 环境 → AErr+False
// SessionPool 为模块内架构组件；对外经 JSON-RPC 暴露，不强制 Pascal 导出
```

## 7. 不变量

1. server 经 **runtime 池**执行 turn（每 session 独立 runtime 实例，S3/S13），
   工具面仅由 `--tools` 显式装配（`RegisterPhase3Tools` + 档位同源权限上下文，S5）；
   不直连 git/fs 业务、不自建 HttpClient、不替代 cli 解析 argv
2. 不 `uses` 业务 fs/git 替代 workspace
3. 出站 LLM 不经 server 直连；经 runtime → TLLMProvider（D18）
4. 多 Session 必须按 sessionId 隔离
5. stdio 与 daemon **均在契约内**（D24）
6. 改前读本 CONTRACT

## 7.9 运行限流与生命周期（LR-23/LR-28）

- **入站连接帽**：`GConnMaxConns` 默认 256（`SetConnMaxConns` 注入；0=不限）。
- **请求令牌桶**：每连接默认 `2000 req/s`、burst `4000`；env
  `CODE888_SERVER_RATE_PER_SEC` / `CODE888_SERVER_RATE_BURST`（0=关闭限流）。
  超限请求回 `-32002` + `data.code="rate-limited"`，通知静默丢弃；
  `code888/control/shutdown` 豁免，过载时仍可优雅关停。
- **空闲回收**：reactor 连接默认 1800s 无读写即摘除；env
  `CODE888_SERVER_IDLE_TIMEOUT_S`（0=关闭）；空闲切片每 ~1s 扫一次，
  不依赖新流量事件。
- **信号**：`SIGTERM`/`SIGINT` → 既有 StopEv 阶段机优雅关停（先排空等位、
  再关 dispatch/turn/pump 池）；`SIGHUP` 只打印「需重启」提示，0.2.0 不做
  热重载（`TConfig` 线程亲和，见 config CONTRACT §7）。
- **hello（LR-40）**：pre-auth；客户端 `protocolVersion` 必须是 1。兼容请求回
  `serverVersion` + `minClientProtocol` + `capabilities`；未来版本 → `-32602`
  + `data.minClientProtocol`（结构化 fail-closed，不静默降级）。
- **PID/监听**：启动写 `<home>/codeServer888.pid`（0600，退出删除），
  实际监听地址打印到 stderr（`--port 0` 可复制真实端口）；UDS 退出清理
  socket 文件，同路径重启自动清残留（有活 PID 则拒绝抢占）。

## 8. 错误契约

稳定错误目录（code/scope/retryable/action/JSON-RPC/HTTP）见
[`docs/errors.md`](../errors.md)，由 `code888 errors list --format json`
生成（`make check-error-catalog`）。新客户端按 `data.code` 字符串分流，
旧客户端可继续按 JSON-RPC 数值码分流；未登记错误 fail-closed 到
`internal` 形状。

- 未知 sessionId → 可映射 JSON-RPC 错误（如 InvalidParams）
- load 不存在 → 与 D23 一致的「不存在」语义
- 会话损坏 → 运行时错误语义
- superset 富化缺失 → `DisplayTitle=id` 回退，不抛错（S16）；分页 `cursor` 非法 → 视为空游标从头分页

## 9. 开发契约

- 补丁不跨模块塞 agent 逻辑
- 通用 JSON-RPC/传输反哺 core
- truth level：本契约升格后 registry 可标 `source-contract` / `focused-runtime`

## 9.1 扩展面 Freeze（Wave 4 刀 16，对照 opencode command/keybinds/ide）

- **命令三源合并**：新单元 `code888.server.commands`（`BuiltinCommands`
  内置 14 项与 TUI slash 表同源镜像 + `DiscoverSkills` 项目优先 skill +
  MCP prompts 预留现恒空；`MergeCommands` 优先级 builtin > skill > mcp，
  同名先胜静默去重，256 上限，skill 以 `/<name>` 落盘；`CommandsForRoot`
  一键装配 + `CommandsToJson` 体）。借三源合并义；拒文件命令执行体——
  skill 经 skill 工具按需加载，不注册第二执行面。
- **IDE 上下文协议**：新单元 `code888.server.ide`（`METHOD_IDE_CONTEXT/GET`
  常量；`ParseIdeContext` 纯解析 fail-closed；`IdeContextToJson` 查询体；
  `TAgentServer.FIdeContext` 存最近一次推送，与 `FOpenDocs` 同 `FTableMut`
  锁；P2 刀 16 起消费注入 turn：`BuildIdeInjectedText` 快照拼 `<ide_context>`
  块（active_tab/open_tab/selection 行，`CODE888_IDE_INJECT_MAX_ITEMS=64` 封顶，
  空上下文零拷贝，响应 `ide_injected` 计数；扩展本体仓外实现）。借 selection/tab 引用义；
  拒双向控制面——单向推送 + 查询，执行面不开放。
- 方法表见 §4.2；schema 同步三行（客户端代码生成依据）。
- 门测：`test_agent` **+7**（合并顺序/来源×1 + 内建胜冲突×1 + 预留空×1 +
  列表内置/RPC×1 + 列表带技能/RPC×1 + 非法推送×1 + 推送查询往返×1）+
  schema 断言 **+3** → **64** 绿 +
  P2-155 IDE 校验文本单源 1（`test_agent` 137→138：叶常量全串十一钉住 + 真路十一腿等值）。

### 9.1.1 IDE 校验文本单源（P2-155，2026-10-12；§9.1 后追加，只增不改旧节）

> 范围：`ParseIdeContext` 十一腿手写（params 对象一腿 + selections 数组一腿 + selection 对象一腿 + path 必需一腿 + 行列四腿 + openTabs 数组/字符串双腿 + activeTab 一腿；`IdeContextToJson` 查询体/注入拼块分属它形不动）。收敛：立 `code888.server.ide` 叶常量十一件唯一文本环（同单元内，零新依赖边），十一腿同词消费 + 门测 server 纯面直测一腿（`test_agent` 137→138：叶常量全串十一钉住 + 真路十一腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-151/152/153/154 导出错误三元/残留六件/share 名称理由/workflow 校验单源先例（本刀只收 IDE 校验残留，不断言新语义，不另立对照）。

- **门测**：`test_agent` 139/0/0。

### 9.1.2 未知会话文案单源（R710，2026-10-15；§9.1.1 后追加，只增不改旧节）

> 范围：`code888.server.agent` 四处 `'unknown session: '+SessId` 手写（turn/load 缺席一腿 + state/get 磁盘缺席/坏档/总缺席三腿）。收敛：立本单元 `kServerUnknownSessionPrefix` 叶常量唯一文本环 + `ServerUnknownSessionText` 纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 server 直测一腿（`test_agent` 138→139：纯面全串钉住 + 真路等值；首跑即绿）；wire 零变 + 钉住腿（改前缀即红）；回归即门。

- **门测**：`test_agent` 140/0/0。

### 9.1.3 满表文案单源（R713，2026-10-15；§9.1.2 后追加，只增不改旧节）

> 范围：`code888.server.agent` 三处 `'session table full (fail-closed)'` 手写（create 显式身份一腿 + load/fork 有界一腿 + state/get 满表一腿）。收敛：立本单元 `kServerSessionTableFullText` 叶常量唯一文本环 + `ServerSessionTableFullText` 纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 server 直测一腿（`test_agent` 139→140：纯面全串钉住；真路需 4096 真会话故只钉纯面，既有 cap 值钉住先例；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- **门测**：`test_agent` 141/0/0。

### 9.1.4 缺 sessionId 文案单源（R714，2026-10-15；§9.1.3 后追加，只增不改旧节）

> 范围：`code888.server.agent` 两处 `'sessionId is required'` 手写（export 缺参一腿 + 会话域分发缺参一腿；tcprpc/udsrpc 同字面分属它单元 wire 兼容不动）。收敛：立本单元 `kServerSessionIdRequiredText` 叶常量唯一文本环 + `ServerSessionIdRequiredText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 server 直测一腿（`test_agent` 140→141：纯面全串钉住 + 真路等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- **门测**：`test_agent` 141/0/0（R714 落地时点值；140→141 = R714 本刀，round-834-accept-testfull.log 实测 141/0/0；本节此前所注 139 为 R714 作者笔误的滞后值）。现行计数唯一权威 = server focused-gate 口径注记（2026-10-17 合流树：test_rpc 24 / test_transport 13 / test_agent 143 / test_daemon 84 / test_superset 13；test_http 87/0/6）。

## 9.2 SDK 使能 Freeze（Wave 4 刀 17，对照 codex SDK TS/Python 双实现）

仓内保证“手写 SDK 无需猜”（TS/Python SDK 本体列非目标，仓外实现）。
借：类型化 schema（方法参数类型/必填 + 结果形名 + 事件帧形）+
取消 signal 语义（AbortSignal→`turn/cancel` 映射依据）+ 有序流式事件；
拒：codex 的 spawn-CLI 传输（本仓 SDK 连 daemon TCP/UDS 或 stdio，
不拉子进程）。

### 结果形表（schema `result` 取值，逐项对齐 agent 实现）

| 形名 | 线形 |
|------|------|
| `InitCaps` | `{capabilities:{textDocumentSync:{openClose,change},operationIdempotency}}`（MC1.4 K2：`operationIdempotency` 布尔诚实声明——K2a 事件推导重放 + K2b 在飞附着行为门全绿后恒 `true`（test_agent 162 + test_http 94）；`turn/run` optional `operationId` 客户端铸幂等键，缺席=不去重；幂等仅在会话日志保留窗内保证） |
| `IdeCaps` | P2-1 IDE L1 能力声明（`TIdeCaps`/`IdeCapsSupported`，daemon 纯函数）：`{run,plan,toolStream,question,checkpoint,background,changeSet,terminal,breakpoint:true（changeSet 系 P2-2 起，terminal 系 P2-3b-tool 起，breakpoint 系 P3-bpui2 起：管理 + 逐次确认双闭环，见 §9.5）; cost:false（服务端计费不支持）}`；L1 八件回执表 + P2 兑现轨的代码单源，前端按 caps 灰显 |
| `Null` | JSON `null`（auth/订阅/取消/关停） |
| `NoResult` | 无响应帧（`shutdown`/`exit`/`didOpen`/`didChange`/`didClose` 通知） |
| `SessionRef` | `{id,bound_worktree_id?}`；load-fork 为 `{id,parent?}` |
| `TurnResult` | `{assistant,injected,ide_injected}`（stdio 同步直返；daemon 异步经出站队列回同 id 响应；`ide_injected` = IDE 上下文条目数，P2 刀 16：空上下文恒 0，旧消费者忽略新键）。**MC1.4 K2 additive `deduped:true`**：同 operationId 重试命中在飞附着/日志重放/崩溃推导时标记，原始终态无此键；旧消费者忽略 |
| `StateSnapshot` | `{id,messages,events,state,…}`；**省略 sessionId = 列表模式** → `SessionsList{sessions:[superset 行]}`（S16） |
| `DocumentsList` | `{documents:[{uri,length}]}` |
| `Ack` | `{"ok":true}`（ide 推送） |
| `CommandsList` | `{commands:[{name,description,source}]}`（刀 16） |
| `IdeContext` | `{selections,openTabs,activeTab}`（刀 16） |
| `Pong` | `"pong"` |
| `StatusInfo` | `{version,authed,sessions,subscribed}` |
| `ExportDoc` | `{version:1,session,workspace,sanitized,redactions,destination,events[]}`（刀 18；坏行/超限不落半文档，直接错） |
| `BreakpointList` | `{breakpoints:[{id,enabled,key}]}`（P3-bpui1；key=服务端 `MakeApprovalKey` 生成回显，客户端禁重序列化；见 §9.5） |
| `JobsList` | `{jobs:[{id,state,beat,recorded}]}`（P2-8；state=`JobStateToStr` 与 runtime 落轨载荷同源 `running/done/failed/cancelled`；空表即 `jobs:[]`；见 §9.6） |

### 取消 signal 语义（冻结，S6/S14 行为）

- `code888/turn/cancel{sessionId!}` → 结果恒 `null`；**幂等**（无 turn 照常 null）；**可并发**（不过 session 门闩，打断进行中 turn；S14 非阻塞）。
- 未知/缺失 sessionId 在 scope 门 `-32602`（与 turn/run/state 同门）。
- 映射建议：SDK `AbortSignal` → 发 cancel（fire-and-forget，结果恒 null 无需等）。

### 流式事件契约（SDK 可依赖的线序）

1. **成帧**：LSP `Content-Length` 帧（`FramePayload`），JSON-RPC 2.0；通知无 id，请求恰一响应（未知方法无分发响应，loop 兜底 `-32601`）。
2. **单连接单写者有序**：daemon 异步经连接出站队列 + writer 线程；stdio/测试直写调用序——同连接帧序恒定。
3. **`session_start` 先于 create/bind 响应**（绑定点同写顺序，S4）。
4. **异步 turn**：`turn/run` 响应仍携 `TurnResult`（同 id，经出站队列）；进度/工具事件在响应前交错到达；cancel 后 turn 以 cancelled 收尾（`CancelPending` 落盘一次）。
5. **订阅**：缺省全收；`initialize{ code888_events }` 或 `event/subscribe` 覆盖式白名单；`unsubscribe` 空即恢复全收。`eventKinds` 为核心集，线面可携带任意 protocol kind。
6. 门测：`test_agent` **+4**（方法集快照 23→24（刀 18 加 export）+ 类型化参数快照 + 事件帧/错误码快照 + 取消 null/幂等）→ **68** 绿。
7. **类型化通知实测（E-T4 docs-only）**：`eventKinds` 实测 7（`session_start/session_end/tool_use/tool_result/workspace_event/budget_warning/breakpoint-hit`，见 `code888.server.schema`）+ `relay.audit` 实测 6（`connect/disconnect/reconnect/route/dedup/shed`，见 `code888.server.relay.audit`）。

## 9.3 脱敏导出与分享三态（Wave 4 刀 18，对照 opencode export/share）

- **导出单元**：`code888.session.export`（`ExportSessionToJson`：`LoadSessionById` 定位 → 逐行读 events.jsonl → 坏行/超限（8MB）fail-closed → 可选脱敏 → `ExportDoc`；行级替换标记不含引号与反斜杠，恒保 JSON 合法）。
- **脱敏**：`SanitizeText` 纯扫描（secret 键 `:`/`=` 形 + `Bearer` + PEM 整块；JSON `\"` 转义与 `\n` 转义双形识别；干净文本逐字节一致；计数回注 `redactions`）。借 opencode 按值打标义（`[redacted]`/`[redacted:private-key]`）；拒其 part-schema 耦合——行级文本脱敏不跟踪 part 类型。
- **三态**：`TShareMode`（manual/auto/disabled，命名对齐 opencode `share`）+ `ResolveShareMode`（空=manual；未知→disabled + 理由）+ env `CODE888_SHARE` 覆盖配置串；`ShareLinkAllowed`：file 恒放行（本地落盘不是分享），link 三态恒拒（disabled→“配置禁用”，余→“无 relay”，公网 relay 列非目标）。
- **入口**：CLI `export --session! [--out] [--raw] [--share-link]`（脱敏默认开；退出 0/1/2/3）+ server `code888/session/export`（§4.2；server 侧三态只读 env）。
- 门测：`test_session` **+8**（JSON 对/env 对/Bearer+PEM/干净一致/脱敏往返/raw 保留/缺席 fail-closed/三态骨架）+ `test_agent` **+1**（导出 RPC：默认脱敏/缺席 -32602/link 拒）+ `test_phase1` **+2**（export 解析/守卫；另 zsh 快照随补全词表同步）。

## 9.4 同端口 HTTP 承载 Freeze（M14 R1/R2 2026-09-30 落地；L3 T1–T7 2026-10-05 续）

- **形态**：TCP daemon 同端口合流（首字节 sniff 为 HTTP 动词即转 H1 会话，余下走 LSP 帧；全程无新线程）。转交经 core `http.server` 新门面 `ServeAcceptedHttpConn`（sniff 消费段 prefix 重放落 core，禁 `http.impl.*` 直链）；禁出站 client，禁 QUIC-UDP 直连。
- **路由**：`/healthz` + `/readyz` 免鉴权（`HealthCheckMiddleware`）；`/rpc` 走 `THttpAgentBridge.HandleRpcJson`（Decode → `TAgentServer.Handle` → Encode，与 TCP LSP 帧同语义；**R905**：传输层 bearer/query 通过后经 `MarkTransportAuthed` 放行消息层门——此前每请求新建实例 `FAuthed=False`，普通方法一律 -32001）；`/ws` 双向承载 JSON-RPC（**R905**：鉴权失败 **401**、`Origin: null` **403**；此前裸 `Exit` 被 core 默认成 `200 OK`，客户端误以为握手成功）；`/event` SSE 首帧 `server.connected`（鉴权失败 401）；`/ui/*` 由 `server.web.RegisterServerWeb` 挂在同一 router（R-B83，自持三页 + PWA 壳，无外域）；旧 404 是挂载前历史，不再是当前实现。
- **X8-T8 B 回退冻结（2026-10-14，本轮不循环）**：`/event` 保持单帧 `server.connected` 即 Close（行为零变；实现见 `src/code888.server.http.pas:218-238`，无循环/无白名单过滤/无心跳）；订阅循环 + 白名单过滤 + 心跳/onActivity 列后继（待 X8-T10 帧上限反推后另刀）；不在 `server.http` 内打补丁第二套 SSE。
- **鉴权双通道 fail-closed**：`Authorization: Bearer <token>` 经 `core.text.strings.StringsCutPrefix` 单源剥离（禁 `System.Copy` 直调；空/短串/大小写不匹配一律 miss）回落 `?auth_token=`；服务端 `AAuthToken <> ''` 且不等即 `/rpc` 401 `-32001` / `/ws` **401** / `/event` 401（R905：三入口比较统一走 `ConstantTimeStrEq`，与 UDS `code888/auth` 同源，同一 secret 不因入口降级）；`server.auth` 空白 token 视为缺失；`cli.serverops` 非回环无 token 拒启。
- **跟随语义（L3 codeServer888 §6 修订刀已落，2026-10-02；S2 双端仲裁 2026-10-02）**：`code888/event/subscribe{sessionIds:[...]}` 覆盖写跟随集，`IsFollower` 恒真；读放行，`turn/run` 进同一门排队（满才具名 `-32002` shed，`data.source=local-d37`），`turn/cancel` 并发打断两端同见；仅 `bind/unbind`（连接归属管理）仍 `-32602` 只读；双端审批经 `code888/approval/decide` 先到为准（见下行）。门测 `test_http`（`follow queues writes` + `reconnect cursor resume zero-replay`）+ `test_agent`（S2 双端仲裁）。
- **双端审批仲裁 S2（2026-10-02，§9b-S2 闭环）**：`code888.server.approval` 纯面（`ApprovalClaimPure/WinnerPure` + `TApprovalRegistry` 有界 4096 锁包装；`key=MakeApprovalKey(tool,input)`，session 域隔离）+ `code888/approval/decide{sessionId!,key!,approved!}`（首决 `{ok,first,approved}`；后到 `-32602` + `data.code=approval-superseded,retryable:false` 附首决；表满 `-32002` shed fail-closed；跟随端可决；缺参/未知会话按既有 `-32602`）；`TAgentServer` 持表（`nil`=自持私有，daemon 段共享一例跨连接生效，收尾与门表同释）；schema 方法集 25→26（L2-4 permission/rules 在 approval 后/documents 前）；门测 `test_agent` 4 命名（pure/双端 RPC/schema 快照 + L2-4 daemon 方法）。
- **审批代际 K3（MC1.4，2026-11-22，S2 加性扩展；设计单源 codeServer888 §6e）**：仲裁键扩为 **(sessionId,key,generation)**——`TApprovalClaim.Generation: Int64`，纯面/Registry `Claim/Decided` 增代际参；跨 turn 同 tool+input 审批落不同槽（旧 turn 迟到 decide 永不赢新 turn 槽、新 turn 不被旧 claim 自动裁决；首决恒定在各代际槽内成立）。`code888/approval/decide` 增 **optional `generation`**（integer；在场非整数→`-32602` 缺参同形）：在场且 ≠ 当前 turn 代际 → **`-32602` + `ApprovalStaleData` 单源**（`{"code":"approval-stale","retryable":false}`，无 approved 键——无首决可回显；**拒绝先于 Claim 不录痕迹**，旧审批 ID 对新 turn 请求无效）；在场且相等→按该代际 Claim；**缺席→server 盖当前代际**（legacy 兼容，新旧端混用仍同槽首决赢；未跑 turn 恒 0⇒S2 既有 wire 逐字节不变）。代际源=owner **`FTurnGeneration`**（turn token 高水位，`FOperationMu` 守护，`NoteTurnGeneration/TurnGeneration` 两法入 `IServerSessionOwner`）：**仅 turn 真接受点记录**（K2 accepted 同锚，两执行路共享；dedup 重放/附着不推高）——**不是裸 FToken**（FToken 对每个排他操作递增：state/get 快路径、bind、turn/cancel 皆推高，对裸值校验会误判本 turn 后续 decide 全 stale）；nil owner 防御路径→0。**state 快照加性 `generation`**（Int64；state/get 与 event/stream 首帧/reset 共用快照单源⇒双端同值；旧端忽略）——客户端以此绑 decide。4096 帽/已决不淘汰/shed fail-closed 语义不变；**代际分区使条目随 turn 增长更快**（长会话更早触帽，帽值不扩）。常规工具确认仍非交互（DefaultServerConfirm 只读放行/其余拒）；交互面仅断点命中（每命中唯一 id+expired，无跨 turn 键碰撞，不在 K3 范围）；generation 为后继交互审批流预置。取消 target 绑代际归 K4。门测 test_agent +3（纯面分区/RPC stale+双端同代际仲裁/state 读不变）+ schema K17CheckParam generation optional；三负控各精确红后 SHA256 恢复；make test-server 436/0/6。
- **取消代际 K4（MC1.4，2026-11-22；设计单源 codeServer888 §6e）**：pre-start cancel（取票后~DoPrepare 前，三窗 W0 取票后/TryBegin 前含 dedup IO、W1 TryBegin 后/登记前、W2 登记后/NewTurnCancel 前）此前被 `ClearCancelled` 抹旗标 + `DoPrepare.NewTurnCancel` 重建 token + `SetStateByEnum(1)` 覆盖 FState **双重覆盖丢失**，turn 正常完成。修复=**gate TItem `CancelSeq: Int64` 代际计数**：`MarkCancelled` 单 choke point `Inc`（两调用方 cancel RPC/queued-cancel-skip 均 bump 无害）、`ClearCancelled` 只抹旗标**不清 seq**（pre-start 窗唯一存活信号）、新公开读 `CancelSeq(AId)`（FLock 短临界，缺席=0 不建条目）。`HandleTurnRun` 取票后**立即捕获** `CancelBaseline`（先于 dedup 磁盘 IO），`StartTurnMachine` 成功移交后复验 `CancelSeq>baseline → Target.RequestCancel`（对**新 token** 重 apply；owner token 守护 `FActive∧FToken=AToken` ⇒迟到取消不误伤后继；与广播双应用幂等）。**async-only**：仅异步移交分支复验；同步回落 `RunTurnText` 阻塞到终态、pre-start 窗保留既有暴露（诚实边界；生产 daemon 恒异步 `SetAsyncPump`）。**wire 零变化**（无 schema/方法集/事件 kind 变更；`turn/cancel` 语义逐字节不变）。门测 test_agent +3（W0 复验/late-cancel 不 latch/空闲 cancel 不 latch；门缝 `SetTurnAdmitProbe`，nil 零开销）+三负控各精确红；test-server 439/0/6。
- **WS reply 保留槽（MC1.3 第二次 core 反哺，2026-11-22，[PR #34](https://github.com/dtamade/nextPas/pull/34) 合入 origin/main merge `0569429ddd`）**：core 帧会话 worker-push 队列此前只有字节上限+溢出断开，通知洪泛可挤掉终态回包。新增 `TNetWsFrameSessionOptions.ReplyReserveBytes`（默认 0 = 行为逐字不变）+ `WithReplyReserveBytes`；**纯函数 `NetWsEnqueueDecision(AUsed,AAdd,ALimit,AReserve,AProtected)`** 为唯一配额判定：reserve>0 时通知只能用 `limit−reserve`（越界=丢弃该通知 + `NotificationDropCount` 计数，**不杀连接**），保护帧（reply/控制 pong/关帧）可用满 `limit`（仍放不下=既有溢出 fail-close）；`reserve≥limit` 时通知配额钳 0、`reserve=0` 走逐字 legacy 分支。接口 additive：`IWebSocketFrameSession.SendTextReply/SendTextReplyFromWorker/NotificationDropCount`、`IWebSocketFrameWorkerPush.SubmitSendTextReply`、内部 kind `fpSendTextReply`（worker→reactor 同一 completion 通道，**无新队列、不扩大容量**）。应用消费：`TJsonRpcSinkFn` 增 `AReply`（真穿透出站第三档）、`WsDaemonSinkFn` reply→`SendTextReplyFromWorker` 否则 `SendTextFromWorker`、WS 升级 `WithReplyReserveBytes(NET_WS_REPLY_RESERVE_BYTES=16KiB)`、reactor 同步回包/解码错误/方法不存在/内部错误全走 `SendTextReply`。门测：core `test_net_server_ws_upgrade` **+4 门 14/0/0**（配额边界 12 断言 / 确定性保留槽 `reserve=limit`⇒通知全弃 reply 唯一送达 / 24MiB 慢消费者洪泛 reply 送达+drops>0+无溢出 / 无保留槽 fail-close 负控；**结构负控 reply-as-notification 精确红后恢复**）+ net.server 全家族 **104/0/0**（65+15+10+14）+ http **102/0/0**（9+48+45）；应用 `make test-server` **440/0/6 RC=0**（agent 169）、`test_http` **95/0/6**、check-core **193/0**（消费检出 `0569429ddd`，src dirty 0）、check-modules edges=3333、GEN **4052**、docs-check PASS。
**H-series 真 hub 双端接线（2026-10-07，本章）**：`relay.pas` 新增纯决策（`RelayBackoffShouldReset`：接受证明 + 连续健康 30s 才复位，握手成功不算；`RelayLivenessShouldReap`：复用存活公式的驱逐转调；`RelayCursorHeaderValue/X-Code888-Cursor`：cursor 头单源；`RelayFirstVerdictOf`：`-32000` 鉴权拒/关闭帧正常关/余下网络错三分；`TRelayOutbox` 128 有界纯表（条目存 id + 载荷原文，8MB 封顶；满则 shed + FIFO + 写败前端回补 `PrependFront`）+ `TRelayUnackedWindow` 32 有界窗超界 shed）+ `relay.link` 接线（健康复位消费 + 主线程帧边界拆环 + 看守线程（存续期唯一，5s 切片查到期即 Cancel 建连 token + Abort 当前传输 + 记 `liveness reap`）+ cursor 组头 + 共享 outbox（三门内执行：租户允许 + 可重放 + 64KiB，门拒静默不记 shed，满拒才 shed）+ `RelayLinkDrain/RequeueFront/NoteSent/NoteAck/NoteFirstVerdict/SetHeartbeatSecForTest/HealthyLatched`；单线程半双工 + 看守；锁序 LinkMu 外层→StatsMu/AuditMu 内层不变）+ 门测 `test_http` 50→**62**（+ backoff-reset/liveness-reap/outbox-bounded/forward-gate/cursor-window/first-verdict/link-wiring/auth-kind/enqueue-gate/drain-ack/liveness-reap/verdict-wiring 十二常驻；gated ① 在场态加问答帧往返 + cursor 头断言，缺席仍 Skip 零加时）。**U-T1/U-T3 接线（2026-10-08，本章）**：`relay.pas` 加 `RelayResponseAdmitted`（响应准入：租户维恒放行 + 64KiB 唯一拒因）+ `TRelayInboundFunc`（plain function，nil 即旧保活）+ 死兼容与稳定性书面冻结（`RelayHeartbeatKeepsAlive` 保留恒真、Stop join 无超时、记账吞掉护栏、8MB 条数推导、三副本保留、`{$IFDEF TEST}` 不隔离诊断面，见 relay 头注 U-T3/U-T4 行）+ `relay.link` 加 `GLinkInbound` 槽（主 var 块，Stop 清槽，只在无线程时写）+ `RelayLinkDeliverInbound`（入站投递直调单元，锁外快照锁外调用，文本/二进制帧交消费者，关闭帧不交；读循环同路，门测伪帧直驱）+ 读循环入站缝 + `RelayLinkEnqueueResponse`（响应 tap）+ `RelayLinkNoteAppCode`（应用层 code 缝）+ `RelayLinkSetInboundFunc`；`config` 加 `HubTransportEffective` 单源（link 与 doctor 薄转调；`DRelay.Transport` 死赋值保留作门过留档，R-G8 冻结，行为零变）；门测 `test_http` 合流后 **83**（=77+6 实测钉死；本批 U-T1/U-T3 +4：response tap inbound seam + app code verdict + response admitted + hub transport effective single-source；另 N-T4/quic matrix/N-T4b 共 +4 在合流基线内；gated ①本地配对不占新注册）。**P0-2 出站移交（2026-10-09）：本节出站 link 段转参照行为——`relay.link`/`relay.dial` 留仓作参照行为实现（codelink 按它重写），daemon 只接回环不再拨号；stdio 声明 out-of-scope（见 codeServer888 适配轨），出站只经 codelink 转译。**
- **E-T3 出站参照完整性（2026-10-14，docs-only 零行为改，零新增门测腿）：抬走清单 dial 可抬走 / link 随行 / tcprpc 留仓三分（P0-2 冻结不变，daemon 只接回环）；decide/approve 禁预载（无 TCP 通道调用方不组装约定，`TcpTurnCancelPrimed` 幂等广播例外可预载；不新增拒码门测）；link 参照门保留伪帧直驱 + 纯面门，真拨号缺席显式 Skip 不虚构绿；`RelayLinkEnqueue` 门拒静默 False 零计数器触碰，未知串 no-op 口径见 `RelayLinkRecordLocalShed` / stats T-Funk。**
- **shed 同形不同源（L3 P1b）**：本地 D37 shed 与出站租户桶 shed 同为 `-32002` + `retryable:true`，`data.source` 注来源（`local-d37` / `tenant-relay`），调用方按源分流；工具拒绝 part 同形不同源三键（code/retryable/source，不新颁码）；门测 `test_daemon` C10 断言源键。精度注：`source` 键见于 turn shed（现发射值仅 `local-d37`）；`tenant-relay` 为 hub 真对端路径预留（另刀随真 hub 落发射点）；审批表满 shed（`approval-shed`）为码值形、无 `source` 键（见上行）。
> **M14-L5-⑤ F-series 接线冻结（2026-10-08）**：本地 D37 shed 记数接线点为 `RelayLinkRecordLocalShed`（Transport 落定值键，未知串 no-op 不建空桶）；出站 `tenant-relay` shed 记数随真 hub 转发刀①落发射点，本轮不接线不动发射。
- **出站常驻 link（L5 历史快照，P0-2 起转参照行为；移植自 `feat/outbound-wss-resident`，默认关闭；QUIC 出站重入规格见 bridge §4.2（含 X8 冻结：到达刀重建 `RelayTransportGate(quic, QuicFacadeAvailable)` 纯面，`Gate(quic,False)` 启动拒 exit 3 不静默回落；本轮零实现）；Q-DIAL 到达刀：QUIC 首帧/握手取严 5s，`kRelayFirstFrameBudgetMs=1000` 保持 WSS 零变，ALPN h3/UDP443/TLS1.3/0-RTT/头/isReplay 见 codeServer888 §13.1③与 bridge §4.2，流接口即 demux 否则单流直换）**：`code888.server.relay.link` 薄编排（`RelayLinkStart/Stop/Running/Stats` + `ResolveRelayOutbound[WithEnv]` + `RelayLinkJitterMs/BackoffMs/PingDue/TenantAllows` 纯面 + `RelayTransportEffective/Gate` 传输档纯面：`auto`/空→`wss` 缺省，`quic` 无门面即拒，未知串拒，不静默回落；未知串不建空桶但记 `UnknownTransportDrops`） + `cli.serverops` 传输启动门（`hub.transport` 经 config 读值，拒即退出码 3，门过后原值带入 `TRelayLinkConfig.Transport` 供统计键；Transport 仅统计/审计键用，拨号恒 WSS，到达刀再分流，本轮不抽象；daemon 到达刀 fail-closed 形状为 skip Start + 记 audit，另刀实现） + `RunAgentDaemon[Uds]` 段统计租户参（W2 起 `AHubUrl/AHubTicket` 死参已删、仅留 `ATenant`；缺席默认只入站，恒收 `''` 即本地聚合键；Transport 随 `ACfg.hub.transport`，nil 即 auto） + `cli.serverops` 三旗标（`--hub-url/--hub-ticket/--tenant`，`cli.parse` 双调同源 fail-closed；**P0-2 起任一非空即 CLI `exit 3` 拒，daemon 双入口恒收 `ATenant=''`**）+ `check-modules` 白名单（仅 `ConnectWebSocket` facade + relay 纯面；新单元 `relay.stats/audit` 只用 `base/sync`，零 http 门面）；env 回退键按 config 口径为 `CODE888_HUB__URL/TICKET/TENANT`；**Stop 语义（2026-10-03）**：`RelayLinkStop` 先 `IWebSocket.Abort` 关底层传输（parked `ReadMessage` 即刻以传输错误唤醒），再 wake 等待线程后 join——`Close` 只发 close 帧不断传输，长持对端下 join 永不返回（回环实测挂死取证；`Abort` 经 core worktree 反哺 `cde9d75`，core `test_http_websocket` 48 绿 + `test_http_websocket_client` 12 绿）；**租户/传输分列统计（2026-10-03，§5a）**：`code888.server.relay.stats`（键=`(transport 落定值, tenant)`，64 键封顶溢出记数；握手耗时/重连/isReplay/shed 五计数 + 均时；进程共享注册表自锁，link 记握手/重连、agent 记本地去重 `transport=local`；`transport=quic` 键与 wss/tcp 同形（零值可读可记，门测 `relay quic baseline frozen` 钉住），形状 64 键冻结）+ `code888.server.relay.audit`（connect/disconnect/reconnect/route/dedup/shed 六形，256 条环形溢出丢最旧记数；hub DB 90d 归 codehub888 外部存储，本环为同形前置；quic kind 记法与 wss 同形，形状 256 环冻结）；**关停 join 有界（2026-10-03，挂死修复）**：`ServeAcceptLoop` 收尾三池（dispatch/turn/async-pump）经 `PoolShutdownBounded` 走 core `IThreadPool.ShutdownTimeout`（30s 预算，core worktree 反哺 `34e7968`，core `test_thread` 26 绿含 2 新命名）——到期记 FATAL + fail-fast（`Halt(1)`），永不无超时 join；门测侧 `PoolReleaseBounded` + 永生表 + 套件末 `abandoned pools reaped bounded (SHUT)`（`test_daemon` +2 命名：slow-pool 回收直驱 + 收尾门）；门测 `test_http` 14 命名（backoff jitter/resolve chain/heartbeat tenant/lifecycle absent/outbound parse/transport gate/**tcp loopback**：本机桩双连接语义——自检连接一帧回显 `{"ok":true}`、link 连接长持，断言 `dials>=1` + bearer/tenant 头 + Stop 后 dial/attempt 双零增长 + `Transport=tcp` 键握手记数/connect 审计/**stats tenant pure**/**audit pure**/**refused redial**：拒连端口照常退避（attempts>=1）+ running 真 + 重连记数/审计 + Stop 有界/**wildcard bind**：`0.0.0.0` 通配 listener 经 127.0.0.1 拨通（LAN 同 listener 形态，跨物理主机只换 host 另刀）/**M14-L5-② LAN 入站（`test_daemon` 真 `ServeAcceptLoop` + `TcpListen` 通配/回环绑定）**：回环建连 turn 往返 + 通配建连 turn 往返（`LanDialHost` 单源）+ 通配空 token 段照常放行（具 token 鉴权门由既有 `auth gate over tcp` 覆盖） + 双端同发 4 turn 串行 messages=8（S1 LAN 形态）+ 双端审批竞态先到为准后到 `-32602 approval-superseded`（S2 LAN 形态）+ 断开重连幂等 create 快照仍 2 条零重放（S3 LAN 形态；`deduped` 精确命中 wire 由 `test_http` S3 在同 `HandleTurnRun` 真路径覆盖）+ `test_phase1` 纯面三件（绑定分类/可拨 host/非回环同义）+ `C10` LAN 批次（`CODE888_TEST_LAN_IP` 在场加跑通配/LAN-IP 绑定 160 洪泛同断言，缺席单回环轮；跨机四场景 TCP 全绿重入判据见 `codeServer888.md` §13.1②）/**hub route dual-end**：两独立 ws 连接经 hub 桩按（tenant, session）路由一帧 + 越租 `REFUSED`；**lan-ip dial**：桩 listen `CODE888_TEST_LAN_IP`（缺省 127.0.0.1），link 照常拨通 + `Transport=tcp` 键记数（LAN 同 listener 形态，跨物理主机另刀）/**reconnect timing**：up→down（backoff 记重连 + running 真）→up（dial 增长 + connect 审计）；引擎 turn 载荷经 link 转发后继，另刀）。
**R-series 本地最佳形态（2026-10-04）**：`relay.pas` 纯面单源（`RelayLivenessExpired`：`deadline = min(4×heartbeat,120s)`，仅 RTT 重装，时钟回拨永假；`RelayReconnectDelayMs`：backoff + 散射 + hint 取严 + 60s cap + 300s 钳制；`RelayShedData`：`-32002` data 单源，逐字节钉住旧字面量；`RelayDialBearerValue/RelayDialTenantValue`：拨号头值单源；`RelayFrameReplayable`：查询/订阅可重放，执行不可重放，未知 fail-closed；`RelayJitterMs`：散射核，link 转调）+ `daemon.pas` 三 shed 发射点改调单源（wire 逐字节一致）+ 等式规约收敛（字节五项 + `dropclosed_frames` 帧列，`TenantDeliveryBalanced` 良构守卫 + `DiagDeliveryLine` 六列）+ `relay.audit` Detail 256ch 截断 + 租户回退语义冻结（`tenant=''` 为本地聚合键）+ 六环→四类映射（connect/disconnect→access，余→route；issue/revoke 为 hub 侧签发面）；门测 `test_http` 32→**39**（+ liveness/reconnect-delay/shed-data/dial-headers/replayable/audit-clip/closed-loop 七常驻）+ 6 门控重入（缺席 Skip：`CODE888_TEST_HUB_URL/CROSS_HOST/QUIC_FACADE/CHAOS/TENANT_SCALE/AUDIT_DB`，Makefile 透传）+ `test_daemon` C10 白名单（现发射值集合 == `['local-d37']`）+ 时序硬化（jitter 分布形 + SLOW 档 + 端口复用分支显式记）。
**L5-④ 真重连本地缝合（2026-10-07；补刀 2026-10-08）**：`TRelayLinkConfig` 加性三字段（`BackoffBaseSec/BackoffMaxSec/HeartbeatSec`，纯数据；`ResolveRelayOutboundWithEnv` 先填缺省 1/60/15 再 `RelayLinkNormalizeConfig` 越界收敛，不依赖记录零初始化；`RunAgentDaemon[Uds]` 双入口随 `ACfg.hub.backoff_s/heartbeat_s` 装配，既有 config 解析复用，缺席走缺省）+ 参数化纯函数（`RelayBackoffSecParam/RelayReconnectDelayMsParam/RelayPingDueParam`；旧函数保持缺省值语义一致，实现体保留内联形以避编译器内联跨单元 ICE，等价性由缺省一致门测看守）+ `RelayRebuildDelayMs` 传输重建窗（200ms 起指数 2s 封顶 + 同窗确定性散射，无 RNG；`RelayLinkProc` 握手前失败走本窗、握手后断走完整退避，attempt 轴统一，零新统计键；拨号赋值后自检停机自行收敛，join 无挂死窗口；记账异常不打死常驻线程）+ `RelayAuditGapMs` 补齐间隔纯算（回拨永 0）+ 重启桩显式重绑（`L5TcpRebindProc`，确定性复用；重绑失败显式 `Skip`）；门测 `test_http` 44→**48**（+ `relay link stitch timing-cursor-local` 四元缝合：up→写三条→down→本地 turn 照跑→up→cursor 续传 `deduped` + `IsReplay` 推进→首→次 attempts 间隔下界 900ms + stitch 键 connect/disconnect/reconnect 审计配对 + `relay effective values` + `relay rebuild window` + `relay audit gap` 三纯面；6 门控 Skip 不变；`SLOW=1` 三段轮询同倍放宽）。
- **排队三信号与恢复谓词（L3 P2a/P1c；M14-L3 硬化已落，2026-10-05）**：`code888.server.signals` 纯面（排队位 + 预计等待 + 生效序回显判定，读数由调用方经门表峰值/深度传入）+ `TSessionGateTable.QueueDepth` 在队深度读面（门测 `test_agent` 锁步）；`code888.server.diag.KillRecoveryAction`（已落盘重放 / 在飞取消标记 / 未准入丢弃，`kKillRecoveryRestoresQueue=False`，门测 `test_daemon`）；`code888.server.diag.GateHoldTimedOut`（门持有超时纯判定，`kGateHoldTimeoutMs=600000`，超时记数 + 强制放行，后到仍 FIFO）。
- **排队三信号 wire（L3 T1，2026-10-05，加性字段，旧端忽略；H S1 跟进 2026-10-07）**：`code888/state/get` 单快照形增补 `queue{position,waitMs,canCancel,order}`（空闲即 `position:-1,waitMs:0,canCancel:true`；`waitMs=位×门表共享峰值`）与 `cancel{cancelled,by}`（共享归因）+ `stale`（daemon 快照新鲜度：席位空闲门内 reload 快照即 `false`，席位占中门外内存快照即 `true`，旧端忽略）；列表形增补并行 `queues{id:{…}}`（superset 行不动）；排队推进经既有 `event/subscribe` 白名单按连接推送 `queue-changed`（入口位 + 释放后尾位 + 取消跳过三发射点，turn 粒度节流，仍只回本连接，S12 不变；§11 第二生产者闭环）。
- **排队主动取消（L3 T2，2026-10-05，wire 不变恒 null 幂等；H S1/S2 跟进 2026-10-07）**：`code888/turn/cancel` 命中排队即摘除（确有等待者才挂起，holder-only 不挂，防下一 turn 误食；摘除后 gate 序号不空耗，FIFO 不重排）；等待者 Acquire 后消费跳过永不跑，回 `{"cancelled":true,"by":…}`；席位占取一律取票（`AcquireTicket`），终态凭票归还（`ReleaseIfHead`：队首票推进，迟到/重复吞掉，防看门狗先放行后的双增）；门测 `test_agent`（占门 + 排队 + cancel + 释放，等待者 cancelled，门表归零；票号守卫直驱）。
- **cancel 跨端打断（L3 T3，2026-10-05）**：运行方 Acquire 后向门表登记轻量取消过程（只调线程安全 `RequestCancel`，随 turn 窗口增删，异步路转交终态回调），取消方 `BroadcastCancel` 命中本 session 全部登记（含对端连接实例）；cancel 恒 `null` 幂等 + 本端 `turn-cancelled{by}` 事件（仍只回本连接；§11 第一生产者闭环为“本端事件 + 对端可查态”）+ 两端 `state/get` 同见 `cancel.cancelled=true`；S14 cancel 不过 gate 不变。
- **isReplay 回退（L3 T5，2026-10-05）**：`ReplayIdForCursor` 单源（默认 `'rm'+cursor`）；精确 id 未命中但行位已存在（非 rm 自定义 id）→ fail-open 重跑（不吞请求）+ 门表回退记数可查；未知 cursor 照常重跑；`test_agent`（空轨跑 + 落轨回退跑 + 记数）。
- **kill 本地 E2E（L3 T6，2026-10-05；H S2/S4 跟进 2026-10-07）**：`RunAgentDaemon` 每次新建门表；fixture 级模拟（释门表 + 丢内存 → 同 home 重建）后已落盘 WAL 全量回放零丢失、排队丢弃门表归零、`isReplay` 经磁盘真相仍去重；门闩看门狗（`PatrolSession`：turn 入口巡检，持有超 `kGateHoldTimeoutMs` 即先广播取消在飞再强制放行，记数，后到仍 FIFO）；单会话复位死码已删（重建走整表释放，门测 `grep ResetSession` 零命中）；门测 `test_agent`（同 home 重建 + 在飞取消标记/未准入丢弃分支判定 + 排队丢弃归零；`test_daemon` 同等断言随本面复用门表语义）。
- **列表收敛（L3 T7，2026-10-05；H S6/S7 跟进 2026-10-07）**：agent 列表分支首条单源（内存首 user → 磁盘末 user → Title；截断归 `BuildSupersetRow` 80ch）；presence 标题截断码位安全单源（`TruncateTitleChars`，72 帽冻结，超帽 `…` 一字，CJK 不劈半）；门测 `test_agent`（同 home 磁盘 + 内存两行并存 + 首条一致；L2 半成品同 home 重建断言，真相唯一）+ `test_superset`（presence 72 截断直驱）。
- **审批收尾（L3 T4，2026-10-05，wire 不变；H S3 跟进 2026-10-07：审计结论为 server 面无会话删除路径——删除经 TUI 桥直调 `code888.session.DeleteSession` 磁盘层，不经 server 方法，故 `ClearSession` 无生产调用点，语义冻结为 daemon 存续期保证 + 4096 shed fail-closed + 重启复位）**：`TApprovalRegistry.ClearSession`（会话 append-only 无在带删除调用，清理在 daemon 收尾释表；首决恒定只在会话存续期内保证）；`approval-shed` 数据经 `ApprovalShedData` 单源构造（码值形无 `source` 键，逐字节冻结）与 turn shed（`data.source=local-d37`）区别冻结：前者是仲裁表满 fail-closed，后者是执行准入 shed，调用方按码分流。
- **事件驱动**：`ServerHttpOptions`（`Production` + threaded 回退 epoll）为生产缺省单源；`NewServerHttpServer` 同规则强制（经 `http.base` 复出枚举，不直链 `impl`）。H1 会话是阻塞驱动：转交前连接切回阻塞（只影响本连接执行池 worker，reactor 不受影响）；reactor 只做摘除不跑会话。
- **门测**：`test_http` **17→32** 绿（R1/R2 当时口径：往返/坏帧/未授权/装配/跟随排队可写 + 重连 cursor 续传零重放（含 isReplay 记数/dedup 审计断言） + 出站 link 十四件 + 三页装配/Bearer 单源 fail-closed/事件驱动缺省 + 动词判定/sniff 回环/同连接 200 回环；现行 92 注册（`T.Test` 行数；2026-10-15 实跑 86 通过 + 6 门控跳过，见 round-58-verify.log；86+6=92 对齐；83=77+6 为 H-T2d 时点快照，其后 R-G22 信封 tap×2 + R-G28 synth×3 等增量后现行，完整 trail 见 focused-gate 口径注记；+1 peer matrix 常驻（S1–S4；gated ②在场 78 通过 + 5 跳过）；H-series +12 常驻：backoff-reset + liveness-reap + outbox-bounded + forward-gate + cursor-window + first-verdict + link-wiring + auth-kind + enqueue-gate + drain-ack + liveness-reap-link + verdict-wiring；另 M14-L5-③ +3 纯面/矩阵：quic facade available single-source + relay quic baseline frozen + relay quic effective matrix；另 M14-L5-⑤ +6 常驻：dedup tenant isolation + dedup empty tenant fallback + shed details additive + overflow surfaced + unknown transport counted + audit hub mapping；N-T4 +1：daemon shed recorded；N-T4b +1：daemon fast shed recorded（第二臂真路径，非空租户，租户释放前快照防 UAF）；另 M14-L5-④ +4 常驻：stitch timing-cursor-local + effective values + rebuild window + audit gap；另 U-T1/U-T3 +4 常驻：response tap inbound seam + app code verdict + response admitted + hub transport effective single-source（gated ①本地配对不占新注册）+ H-T2d +1（relay link config heartbeat honored）；6 跳过系 `CODE888_TEST_*` 缺席项，见 focused-gate 口径注记；39 为 R-series 时点值，50 为 H-series 起点值，63 为 H-series+③落定值（62 系③矩阵未计口径），70 为⑤+N-T4合入值，78 为 N-T4b 合入值，82 为 U-T1/U-T3 合入值，83 为 H-T2d 合入值（以上均为时点值；现行 92 见本句首）；实测以 `make test-server` 为准）；`test_agent` S2 三命名后套件计数见门测输出（schema 25→26 冻结，L2-4 permission/rules 在 approval 后/documents 前）。**D3 本地双端深化（2026-10-04）**：`code888.server.conn.ConnDeliveryBalanced` 活记录字节守恒纯算 + `code888.server.diag.DiagDeliveryLine` 等式快照行纯构造 + `code888.server.relay.link.RelayLinkRecordLocalShed` 本地 shed 落租户桶（Transport 落定值键，未知串 no-op 不建空桶，hub 真发射不动）；门测 `test_agent` +1（`D3 dual-end local deepen`：两位排队位锁步 + 小帽表满 shed + 等式正负配对）、`test_daemon` 既有 cancel 用例 +2 断言（快照 `state` 面可观测 + 对端再取消仍 null 幂等）、`test_http` 既有 S3 用例 +6 断言（cursor=0/isReplay=false 负向 + 本地 shed 落定键配对 + 未知串无桶增长）。
- **M14-L5-⑤ 租户级计数本地硬化（2026-10-07）**：`TAgentServer.SetStatTenant/StatTenant`（daemon 双入口 `ATenant` 经 `GDaemonStatTenant` 透传；空即本地聚合键 `''`，行为不变）+ 去重分支改记 `('local', FTenant)` + 溢出共享读（`RelayStatsDroppedKeys`/`RelayAuditDroppedOldest`，自锁，cap 不动）+ 快照行（`DiagOverflowLine` 两列 + `DiagTenantDeliveryLine` tenant/balanced，判据与 `TenantDeliveryBalanced` 同形）+ shed 细节 additive（`RelayShedDetailsData`，旧形逐字节不动，缺席省略，顺序稳定；rate/quota 分类：本仓唯一发射形为 rate `retryable:true`）+ 未知串拒绝记数（`RelayStatsRecordUnknownTransport/RelayStatsUnknownTransportDrops` + 共享键数读 `RelayStatsKeyCount`，不建空桶；窗口/复杂度预算书面冻结，零分片）+ 引擎永不建影子桶（hub 权威；bridge TQ1）；门测 `test_http` +6 常驻（双租户隔离 + 空租户回退 + shed 细节 + 溢出 surfacing + 未知串记数 + 审计映射）+ gated5 contention 升级（4 线程双租户 + 审计混合 + 真 Handle 去重隔离 + 耗时只记不卡）+ `test_agent` +1（租户等式行）；gated5 toward-DoD 映射见主源 §13.1a⑤。
> **M14-L5-⑤ F-series 冻结（2026-10-08，打磨单源见 `docs/remediation.md` F-series 章）**：crash 语义——stats/audit 为进程累计表，crash/重启后计数归零可接受，真相（`events.jsonl`）与去重正确性不受影响，运维以 `RelayStatsReset` 复位后重采为准；均值语义——`RelayStatsAvgHandshakeMs` 随运行稀释，窗口均值列后继，复位后重采为现行操作位；交接触发——交接三件套（环 256 + `DroppedOldest`、键 64 + `DroppedKeys`、六环→四类映射单源句，DB 本体归 codehub888 外部存储，见 codeServer888 §13.2/§13.3）；跨域对账——turn 埋点域（进程口径）与租户桶域（租户口径）分工，租户口径以 `('local',tenant)` 为准（等位满分支走分支A已接租户桶，见 remediation G-series T-G7）。
- **E-T4 可观测一屏（2026-10-14，只增行零行为改）**：`DiagSchedLineWithQueue` 含 `waitdepth/unbalanced`（等位深度经 `TurnWaitDepthSnapshot` 持锁快照，失衡经门 `UnbalancedCount`）；`QueueDepth=Submitted-Completed` 看不到门外排队（见等位行）；门侧 `LastWaitMs/UnbalancedCount/Peak` 同行；`Seq` 重启归零跨重启以 hub `ingest_ms` 为准；无总闸无租户键；`TenantDeliveryBalanced` 等式门测；`meta.json` 零调度键。
- **E-T8 缺席 Skip + 在场重入判据（2026-10-14，docs-only）**：缺席记 Skip（真拨号出站转发 / 2 租户×128 真桶并发 / `rakRoute` 真 hub 路由发射 / 128 满 shed 真拨号端到端 / turn 排队等待分布门测），默认门零加时不虚构绿；在场重入判据：真 hub 落 `tenant-relay` 发射点即补发射腿，真桶就位即跑 2×128 洪泛（A 超限 B 100% + 租户级等式）；`RelayLinkRecordLocalShed` 本地桶已有 D3/N-T4 腿为存在证据。

## 9.5 断点管理 RPC（P3-bpui1，2026-10-10；P3-bpui2 逐次命中确认，2026-10-10；对照 codex 审批/opencode permission reply/grok workflow runs 用户控制入口，三仓均无 per-tool breakpoint 前例，见 gpt-6.1-sol xhigh 裁决）

- **面**：`code888/breakpoint/set{sessionId!,id!,tool!,input?(缺席即名键),enabled?缺省true}`→`Ack` + `code888/breakpoint/clear{sessionId!,id!}`→`Ack`（幂等，无此 id 仍 ok）+ `code888/breakpoint/list{sessionId!}`→`BreakpointList`。key 一律服务端 `BreakpointServerKeyOf` 单源生成（input 非空即 `MakeApprovalKey(tool,input)` exact，缺席/空即 `BreakpointNameKeyOf(tool)` 名键，命中该 tool 全调用），客户端禁重序列化 JSON（空白/字段序漂移致漏命中由服务端单源杜绝）。exact-only v1（同调用重复调试；P2-17 registry 侧 tool-name-only 宽匹配兑现（裸 tool 名条目命中全调用，exact 优先），P2-18 管理面名键供给兑现；子串仍后继，见 runtime CONTRACT §3.3）。
- **真源**：`TAgentServer` 私有会话域断点表（`SessId→TBreakpointRegistry`，`FTableMut` 守护；`nil` 门无；进程内存，独立于 ApprovalStore/仲裁表）。`BindLocal` 尾经 `Rt.SetBreakpoints` 重装（含 ReloadEntry 换血后回装）；跨连接一致（同 daemon 用户控制面，跟随端同权）；换会话不继承；重启/进程退出清空；会话删除无 server 路径（L3 T4 审计结论：删除经 TUI 桥直调磁盘层），故清理 = daemon 存续期保证 + 会话条目随 FEntries 4096 哲学有界（单会话断点 64 封顶，超限 `-32002` + `data.code=breakpoint-shed,retryable:true`）。
- **忙态**：set/clear 在 `IsHeld` 或无法取得 owner operation 时 `-32602` + `data.code=breakpoint-busy,retryable:true`；`IsHeld` 只读不占席，不使用有同 tick 歧义的 `HoldMs` 或占席的 `TryEnter` 作检查。list 只读放行。未知/缺失 sessionId 走 scope 门既有 `-32602`；缺参 `-32602`。
- **E-T5 忙态窗口修订（MC1.2）**：旧 `IsHeld` 仅为检查时观测；现在 set/clear 在修改 runtime 前持有 owner operation，修改期间不与实际 turn/reload 重入。patrol 放行 gate 不代表 owner 已结束。
- **E-T5 释放窗口（2026-10-14，只增行零行为改）**：`AsyncTurn` 分流恰一次归还门席位（同步 `TurnTaskProc` finally vs 异步 `DaemonTurnDone`，失衡进 `FUnbalanced` 计数，C10 尾 `UnbalancedCount=0` 断言）。
- **caps**：`TIdeCaps.Breakpoint` 缺省 False（P3-bpui1 管理 RPC 落地后仍 False；P3-bpui2 起管理 + 逐次人工确认双闭环翻 True；不解释为"有启用断点/有挂起 turn"）。
- **逐次命中确认（P3-bpui2）**：`code888/breakpoint/decide{sessionId!,id!,approved!}`→首决 `{ok:true,first:true,approved}`；后到 `-32602` + `data.code=breakpoint-superseded,retryable:false`（附首决 `approved`，与审批双端同形）；无在飞命中（超时摘除后迟到/从未命中）`-32602` + `data.code=breakpoint-expired,retryable:false`（重跑 turn 即重命中，重决无意义）；跟随端可决；**不过 session gate**（turn 持门等决中他端可决）；缺参/未知会话走既有 `-32602`。turn 侧 `ServerBreakpointConfirm`：`__breakpoint__:` 前缀分流断点命中（余下委托默认确认，常规确认行为零变）→登记在飞→`breakpoint-hit{id}` 事件（订阅白名单可配，仍只回本连接）→10ms 切片 poll 等决（缺省 30s，门测缝覆盖）→超时/取消即暂停 fail-closed 并摘除（deny 本次阻断不断点失活：断点仍在表，下次重跑同 key 仍命中重问）。线程路由由同步 Handle 与异步执行段 guard 保存/恢复 threadvar，会话与 operation 强引用持到实际执行段退出。MC1.2 起 daemon 的 HTTP/WS/TCP/UDS 经同一 registry 共享断点与审批表；仅连接凭据、订阅和回包关联私有，独立无共享 registry 的 server 才自持私有表。
- **拒绝**：LLM 工具面先行（被测 agent 自改断点）、CLI/TUI/配置多入口同铺、持久化（项目 DB/配置）、模糊匹配、sticky resume/自动禁用、连带取消（opencode reject 同会话 pending 全取对象）。deny 本次阻断不断点失活（第 2 刀语义，见 runtime CONTRACT §3.3）。
- **门测**：`test_agent` +2（管理 RPC 全路：设/列/清/覆盖/跨连接一致/未知会话/缺参/幂等清/忙态拒，TC-BPUI1-001/002 + caps False 钉死 TC-IDECAPS-001）+ schema 快照三方法（approval 后/permission 前，方法集 27→30，loopback golden `>=27` 下界不动）+ P3-bpui2 **+4**（在飞纯面 TC-BPUI2-001 + 逐次命中全路 TC-BPUI2-002：批放行不写 store/拒暂停具名/迟到 expired/缺参未知会话 + 持门可决 TC-BPUI2-003 + 超时暂停重问 TC-BPUI2-004；caps True 同步 TC-IDECAPS-001）+ schema 快照一方法（decide 在 list 后/permission 前，结果形复用 `ApprovalRace`，方法集 30→31）+ 事件 kinds 6→7（`breakpoint-hit` 增补）+ P2-18 **+1**（名键供给：set 缺 input/空串即名键 `Exec` + 非串 input `-32602` + `ServerKeyOf` 单源直驱 + set input schema 必填翻 False + set 面行文同步）+ P2-22 **+1**（跨连接名键：共享表双 Server，A 设无 input 名键→B list 立见裸名，B 设 exact→A list 见 exact 键；P3-bpui1 跨连接一致同形复用）。

## 9.6 后台任务只读面（P2-8 jobs/list，2026-10-11；对照 opencode BackgroundJob 列表只读面/grok TasksPane 快照只读/codex agents-overview 只读聚合，三仓皆 list-only 不经 RPC 启停）

- **面**：`code888/jobs/list{sessionId!}`→`JobsList`（行 `{id,state,beat,recorded}`；行文 `JobStateToStr` 单源，与 runtime 落轨载荷同值 `running/done/failed/cancelled`；空表即 `jobs:[]`，不抛）。
- **真源**：entry `Rt.Jobs.Snapshots` 单锁值拷贝（`FTableMut` 内取 Rt 句柄，出锁后读快照；与 `BreakpointList` 同形只读放行——忙态可查）。
- **拒绝**：RPC 启停/等待/取消/提权（start/wait/cancel/promote 一律无 RPC 方法；受权启动仍走宿主 `PrepareToolCall` 审批门，server 层不另开入口）。
- **门测**：`test_agent` +1（空表空数组/未知会话 `-32602`）+ schema 快照一方法（decide 后/permission 前，结果形行数组形复用，方法集 31→32）。

## 9.7 TCP 预载对齐（P2-29，2026-10-11；§9.5/§9.6 后追加，只增不改旧节）

- **面**：`TcpSessionPrimeAndCall(host,port,token,method,params)`（tcprpc 预载直调组，与 `UdsSessionPrimeAndCall` 同形，唯传输为 TCP：同拨号同连接 auth → load → 主请求三帧；load miss 即真缺席直接回错不发主请求；坏 params 即 -32602 不遮缺参错；decide/approve 系在飞语义禁预载，调用方不组装）+ `TcpExpectedIdOf(reqJson)` 纯面（请求文取期望终态 id；无 id/坏帧即 'tcp-1' 缺省）。`TcpTransact` 收端改认期望 id（P2-28 前硬编码 'tcp-1'：bp-1 主请求响应永等不到终态，短命令恒超时硬错——TCP 臂此前既无预载又有 id 误收，双缺口本刀同收）。
- **调用方**：CLI `BpCall` TCP 臂四方法（set/clear/list/jobs）切预载组；decide 直调不变；不可达文案（`tcp h:p unreachable`）沿旧路。
- **门测**：`test_rpc` +1（`P2-29 tcp expected id`：bp-1/tcp-1/tcp-load/坏帧缺省）→ **21** 绿；e2e 场景 F（真 TCP daemon：空闲端口绑定 + `wait_tcp` 就绪门 + A 连接 create 后关连接 + CLI 新进程 set/list/jobs/clear/missing + 缺席 -32602 + 优雅关停退出 0）全绿（A–F 全绿）。

## 9.8 TUI 跟随 TCP 臂类型化通道（P2-30，2026-10-11；§9.7 后追加，只增不改旧节）

- **面**：`TcpJobsList/TcpBreakpointList/TcpBreakpointSetPrimed/TcpBreakpointClearPrimed`（与 `UdsJobsList/UdsBreakpointList/UdsBreakpointSetPrimed/UdsBreakpointClearPrimed` 一一对称，唯传输为 TCP：内部经 `TcpSessionPrimeAndCall` 同连接 auth → load → 主请求；params 由 `TcpFollowParams` JsonBuilder 单源构造，缺席键不送；decide/approve 系无 TCP 通道，禁预载不变）。
- **门测**：`test_loop` `tcp follow absent hard-error` 经本四通道直驱（拒连即硬错）；e2e A–F 零回归。

## 9.9 TCP-TUI live 落活（P2-31，2026-10-11；§9.8 后追加，只增不改旧节）

- **面**：`TestTcpTuiFollowLiveViaProductDial`（test_daemon 真 listener + 真 ServeAcceptLoop：A 连接 create 后关连接，TUI TCP 臂新拨号同连接 load 预载 + 主请求；名键 set（无 input）→ list 见裸 `read` 键 → 类型化 set/list/jobs 直驱同形 → clear + drop 空表 → 缺席硬错禁回退；与 e2e 场景 F（CLI 臂）同形，补 TUI 臂 live 缺口）。
- **门测**：`test_daemon` 79→**80/0/0**（含新增 live 1；拒连/缺席硬错由 P2-30 门测覆盖，面板泵缝由 test_loop 纯面覆盖）。

## 9.10 UDS 跟随读预载对齐（P2-32，2026-10-11；§9.9 后追加，只增不改旧节）

- **面**：`UdsJobsList/UdsBreakpointList` 改经 `UdsSessionPrimeAndCall` 同连接 auth → load → 主请求（与 TCP 臂 `TcpJobsList/TcpBreakpointList` 对齐；P2-13/P2-24 旧直调路在短连接内存隔离下跨进程恒 `unknown session`，写穿组 P2-28 早已预载，读臂本刀收敛）+ `UdsFollowParams` 内点（只送 sessionId，与 `TcpFollowParams` 同形）。
- **门测**：`TestUdsTuiFollowLiveViaProductDial`（test_daemon 真 UDS daemon + `RunAgentDaemonUds`：A 连接 create 后关连接，TUI UDS 臂新拨号同连接 load 预载 + 主请求；名键 set → list 见裸 `read` 键 → 类型化 list/jobs 直驱同形 → clear 空表 → 缺席硬错禁回退；旧直调路下本用例即红）→ `test_daemon` 80→**81/0/0**。环境注记：`/tmp` 满时 create 落盘失败而内存绿，load 扫不到即 miss（本刀实证：清 `/tmp` 孤儿 2.9G 后转绿；属环境非产品）。

## 9.11 UDS 写穿组收敛（P2-33，2026-10-11；§9.10 后追加，只增不改旧节）

- **面**：`UdsBreakpointSetPrimed/ClearPrimed` bespoke 三帧删并入 `UdsSessionPrimeAndCall` 薄转发（params 由 `UdsFollowParams` 四参单源构造，与 TCP `TcpFollowParams` 一一对称；主请求文缺席键不送，名键语义不变；`UdsJobsList` 内联 builder 并入同单源）。行为零变，行数净减。
- **门测**：`test_rpc` 21→**22/0/0**（含新增 `P2-33 uds follow params` 纯面 1：读形/写形/名键无 input/clear 无 tool）+ P2-32 live 双用例零回归（UDS 27ms + TCP 102ms 同绿，收敛真伪由既有裸键行双断言保证）。

## 9.12 跟随 params 跨传输单源（P2-34，2026-10-11；§9.11 后追加，只增不改旧节）

- **面**：`TcpFollowParams` 删 JsonBuilder 直构改薄转发 UDS `UdsFollowParams` 单源（两传输四形逐字等值；`TcpJobsList/BreakpointList/SetPrimed/ClearPrimed` 经同单源；`TcpFollowParams` 接口声明补齐供纯面直测；tcprpc `json.builder` 引用摘除）。行为零变。
- **门测**：`test_rpc` 22→**23/0/0**（含新增 `P2-34 follow params parity` 纯面 1：读/写/名键/clear 四形等值）+ live 双绿零回归。

## 9.13 UDS 直写旧通道删除（P2-35，2026-10-11；§9.12 后追加，只增不改旧节）

- **面**：`UdsBreakpointSet/Clear` 直调旧形删除（零调用点；P2-25 落地后 P2-28 预载组替代，P2-32/33 起读/写全线经预载直调组单路；tui CONTRACT §47.5 同步改 Primed 口径）。`server.client` 查询形保留（门测纯面直测引用，不删）。
- **门测**：`test_rpc` 23/0/0 + live 双绿零回归（删死码行为零变）。

## 9.14 跟随 queue 投影接线（P2-36，2026-10-11；§9.13 后追加，只增不改旧节）

- **面**：server 零改动（本刀纯 TUI 接线；daemon 快照 `queue/cancel/stale` 形见 §11 H S5 跟进，零变）。TUI 双泵经 `LoopFollowQueueApply/Clear` 投影 queue/stale 到会话写点，行为由 `test_daemon` live 双用例零回归保证（81/0/0）。
- **门测**：`test_daemon` 81/0/0（零回归）+ `test_loop` 81→83/0/0（TUI 侧新增缝 2，见 tui CONTRACT §47.16）。

## 9.15 对端取消归因接线（P2-37，2026-10-11；§9.14 后追加，只增不改旧节）

- **面**：server 零改动（本刀纯 TUI 接线；daemon `cancel{cancelled,by}` 形见 §11 H S5 跟进，`turn/cancel` 双路径 + `IsCancelled` 可查态零变）。TUI 泵缝经快照 `cancelled` 投影对端 latch 到状态条“已取消（对端）”段，行为由 `test_daemon` live 双用例零回归保证（81/0/0）。
- **门测**：`test_daemon` 81/0/0（零回归）+ `test_loop` 83→84/0/0（TUI 侧新增 1，见 tui CONTRACT §47.17）。

## 9.16 跟随取消写穿（P2-38，2026-10-11；§9.15 后追加，只增不改旧节）

- **面**：`UdsTurnCancelPrimed/TcpTurnCancelPrimed`（预载直调组同连接 auth → load → `code888/turn/cancel`；params 复用 `UdsFollowParams` 读形（只送 sessionId）；cancel 幂等 null 可预载——decide/approve 仲裁禁预载，cancel 广播不禁；TUI 臂经 udssnap `TuiUdsCancelTurn/TuiTcpCancelTurn` 同组装；daemon 侧 `HandleTurnCancel` L3/T3 双路径语义零变）。
- **门测**：`test_daemon` live 双用例续断言（TUI 臂 + 类型化 null 双腿，81/0/0）+ `test_loop` 缺席/拒连续断言（84/0/0）+ `test_rpc` 23/0/0 + `test_agent` 137/0/0。

## 9.17 跟随取消空会话守卫（P2-39，2026-10-11；§9.16 后追加，只增不改旧节）

- **面**：server 零改动（本刀纯 TUI 守卫；预载组 `Uds/TcpTurnCancelPrimed` 语义零变，空 id 仍走 load miss 硬错——守卫在 udssnap 臂内拒连前早退，行为由 `test_daemon` live 双用例空 id 腿零回归保证（81/0/0）。
- **门测**：`test_daemon` 81/0/0（空 id 即本地续断言）+ `test_loop` 84/0/0（缺席族续断言，见 tui CONTRACT §47.19）。

## 9.18 CLI turn 取消面（P2-40，2026-10-11；§9.17 后追加，只增不改旧节）

- **面**：server 零改动（本刀纯 CLI 面；`turn/cancel` 幂等广播语义见 §9.16，`Uds/TcpTurnCancelPrimed` 预载组由 CLI `BpCall` 复用；daemon 侧零变）。
- **门测**：`test_phase1` 191→194/0/0（CLI 侧新增 3，见 cli CONTRACT §4 + tui CONTRACT §47.20）+ `test_daemon` 81/0/0 + `test_loop` 84/0/0 + `test_rpc` 23/0/0 + `test_agent` 137/0/0。

## 9.19 CLI turn 取消 e2e 落活（P2-41，2026-10-11；§9.18 后追加，只增不改旧节）

- **面**：`check_server_e2e.py` 场景 G + G2（脚本单文件，src 零改动；UDS/TCP 双臂 `turn cancel` 幂等 null + 缺席 -32602 + 关停退出 0；与 E/F 预载场景同形，补 P2-40 CLI 面 live 缺口）。
- **门测**：e2e A–G 全绿 + `test_phase1` 194/0/0 + `test_daemon` 81/0/0 + `test_loop` 84/0/0 + `test_rpc` 23/0/0 + `test_agent` 137/0/0。

## 9.20 daemon 文面单源（P2-127，2026-10-12；§9.19 后追加，只增不改旧节）

- **面**：`DaemonListSessions` 三腿（坏帧/根非对象/缺 sessions 数组）+ `DaemonSnapshotToPlain` 五腿（坏帧/根非对象/缺 state/缺 messages/缺 events）+ `DaemonRulesToText` 三腿（坏帧/根非对象/缺 rules）共十一处手写收敛；叶常量 `kDaemonListNotJsonText` / `kDaemonListNotObjectText` / `kDaemonListMissingSessionsText` / `kDaemonSnapshotNotJsonText` / `kDaemonSnapshotNotObjectText` / `kDaemonSnapshotMissingStateText` / `kDaemonSnapshotMissingMessagesText` / `kDaemonSnapshotMissingEventsText` / `kDaemonRulesNotJsonText` / `kDaemonRulesNotObjectText` / `kDaemonRulesMissingRulesText` 唯一文本环 + 纯函数 `DaemonListNotJsonText` / `DaemonListNotObjectText` / `DaemonListMissingSessionsText` / `DaemonSnapshotNotJsonText` / `DaemonSnapshotNotObjectText` / `DaemonSnapshotMissingStateText` / `DaemonSnapshotMissingMessagesText` / `DaemonSnapshotMissingEventsText` / `DaemonRulesNotJsonText` / `DaemonRulesNotObjectText` / `DaemonRulesMissingRulesText` 十一腿同词消费（同单元内，零新依赖边），门测 superset 纯面直测一腿钉住（真路十一腿等值），改词即红；wire 零变。

## 10. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航 |
| [../cli/CONTRACT.md](../cli/CONTRACT.md) | 启动与 D23 |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | D21 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | D19 |
| [../design-conventions.md](../design-conventions.md) | VSCode 节、D24 |
| [../reference-codebases.md](../reference-codebases.md) | 编辑器集成对照 |

## 11. L1 只读面服务端冻结（D-UDS-L1，2026-10-04；只增不改旧节）

- **摘要形权威**：`code888/state/get` 单快照形只回摘要（`HandleStateGet`
  六字段），无 id 即列表形（`sessions` 数组 + superset 行，不另设
  `session/list`）。L1 收尾不新增全量方法（裁决 A，见 TUI CONTRACT §40.1）。
- **订阅声明语义**：`code888/event/subscribe` 覆盖写跟随集（`FSubKinds` +
  `FSubSessionIds`，`FSubMut` 专用递归锁保持）；短连接调用只做声明，
  长连接事件推送 + cursor 续传属后刀。编解码仍经 `server.rpc/client` 单源。
- **后刀生产者清单（`TODO(L1-next)` 注记，不虚构接线）**：对端取消归因事件
  生产者（L3 T3 已闭环为本端事件 + 对端可查态，见 §9.4）、排队先决码呈现
  生产者（L3 T1 已闭环为 `queue` 字段 + `queue-changed` 事件，见 §9.4）、
  shed 来源注记生产者（归 relay 侧，仍后刀）——余下一处无 server 面源码
  `TODO(L1-next)` 标记（server 面零标记；TUI 侧同名标记见 `tui.loop/udssnap`），TUI 侧文案先行。
  H S5 跟进（2026-10-07）：跟随面 queue 透出解析器 `TuiUdsParseFollowQueue` 已落（udssnap 纯解析 + `test_loop` 直驱；渲染沿既有跟随 / 状态面纯文案 `SessionViewFollowQueueText` 等，不新增全量方法）。
- 门测：L1 冻结当时 `test_rpc/test_agent/test_daemon/test_superset` 零变；
  M14-L3 增量（`test_agent` +9 命名，`test_daemon` L3c 双端 cancelled 断言收紧 + L3q queue wire 断言）见 §9.4；
  daemon-backed 接线由 TUI 侧 `uds wired pollfollow` 复用本层 UDS 具柄。

## 9.20 写穿 set params 单源收敛（P2-43，2026-10-11；§9.19 后追加，只增不改旧节）

- **面**：`UdsBreakpointSetPrimed` 手工 JsonBuilder 组 params 并入 `UdsFollowParams` 写形单源（与 clear/cancel 读形 + TCP `TcpBreakpointSetPrimed` 同源；服务端缺席键与空串键同等 `-32602 'id and tool are required'`，见 `HandleBreakpointSet`，故收敛保行为；行数净减）。
- **门测**：`test_rpc` 23/0/0（params 纯面 + parity 零回归）+ `test_daemon` 81/0/0（live UDS 用例续 exact 腿：有 input 写穿落活 + 双行回读 + 双清零空表）+ `test_loop` 84/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。

## 9.21 独立预载旧形删除（P2-44，2026-10-11；§9.20 后追加，只增不改旧节）

- **面**：`UdsSessionPrime` 独立单帧预载删除（P2-28 起全线经 `UdsSessionPrimeAndCall` 同连接三帧组装；独立形短连接发后即关零暖效果，零生产调用——全仓精确名命中仅声明 + 实现；`ClientSessionLoad` 查询形保留，门测纯面引用）。
- **门测**：回归即门（`test_rpc` 23/0/0 + `test_daemon` 81/0/0 live 双绿 + `test_loop` 84/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0 + e2e A–G 18 PASS）。

## 9.22 跟随 params 携 enabled（P2-45，2026-10-11；§9.21 后追加，只增不改旧节）

- **面**：`UdsFollowParams`/`TcpFollowParams`/`UdsBreakpointSetPrimed`/`TcpBreakpointSetPrimed` 四形扩为六参（`AWithEnabled/AEnabled`，与 CLI `BpParamsJson`/`ClientBreakpointSet` 同对形；缺省不送，daemon 侧缺席即缺省 true——见 `HandleBreakpointSet`，故缺省零行为变；TUI 跟随臂仍走缺省，与本地窄口恒启用同形——见 runtimeport `BreakpointSet`）。对照：三仓均无调用键断点 enabled 输送先例（codex/opencode/grok-breakpoint 无此键），本刀沿既有对形，不另立对照。
- **门测**：`test_rpc` 23/0/0（params 纯面 + parity 续断言：缺省无键 + 显式双值跨传输等值）+ `test_daemon` 81/0/0 + `test_loop` 84/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。

## 9.23 跟随禁用 picker 载荷形（P2-51，2026-10-11；§9.22 后追加，只增不改旧节）

- **面**：`TestTcp/UdsTuiFollowLiveViaProductDial` 禁用腿改走 picker 载荷形（`TuiBreakpointSetPayloadBuildEx('read','',False)` → `TuiBreakpointSetPayloadParseEx` 解析位 → 跟随臂 `AWithEnabled/AEnabled`；硬编码 `True,False` 改走解析出的 `LTool/LInput/LOn`，wire 逐字节同形——见 P2-43 单源 + P2-45 缺省无键腿）。对照：沿 §9.22 结论（本刀非产品面变更，只改门测不断言新语义，不另立对照）。
- **门测**：`test_daemon` 81/0/0（含改写禁用双腿：载荷解析 + off 位 + 回读 `enabled:false` + 清表）+ `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。

## 9.24 悬空别名引用收敛（P2-62，2026-10-11；§9.23 后追加，只增不改旧节）

> 范围：P2-61 删 tui 恒启用旧别名后，server/udssnap 侧三处旧引用悬空（`UdsFollowParams` 头注 + `UdsBreakpointSetPrimed` 实现注（src 双处）+ `TuiUdsStoreBreakpoint` 头注（tui 侧跟随参对形注））。本刀三注改“本地窄口显式 on 同形，见 runtimeport `BreakpointSetEnabled(...,True)`（P2-61 旧别名已删）”；历史 §9.22 当时语义冻结不动；TUI CONTRACT 另由后刀记一节；零行为改，回归即门。
> 对照：沿 §9.22 结论（本刀非产品面变更，只改注释不断言新语义，不另立对照）。

- **门测**：回归即门（`test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0 + `test_jobs` 31/0/0 + `test_version` 19/0/0）。

## 9.25 daemon 短语叶单源（P2-70，2026-10-11；§9.24 后追加，只增不改旧节）

> 范围：daemon 英文短语 `busy/shed` 在 agent 三处手写字面（同值多写，改词须多改；P2-67 TUI 桥 note 常量先例；wire data 另有 `BreakpointBusyData/ShedData` 码值单源，本刀只收英文短语）。收敛：立 breakpoint 叶 2 常量（`kBreakpointBusyNote/ShedNote`）唯一文本环，agent 三处同词消费（既有 uses 边不动，零新依赖边）；行文零变 + 钉住腿（busy/shed 英文短语改单源等值，改词即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立文本常量，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写 busy/shed 短语双断言）+ `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.26 门测码字单源（P2-71，2026-10-11；§9.25 后追加，只增不改旧节）

> 范围：门测 wire 码字面 `'"code":"breakpoint-busy/shed"'` 在 test_agent 两处手写（与叶 `kBreakpointBusyCode/ShedCode` 同值多写，改码须多改；P2-70 短语单源先例，本刀收码值侧；expired/superseded 同形另刀）。收敛：两断言改叶码值拼串（测试文件既有 uses 边不动，零新依赖边）；wire 零变 + 钉住腿（busy/shed 码值改单源拼串，改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写 busy/shed 码值双断言）+ `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.27 门测码字收官（P2-72，2026-10-11；§9.26 后追加，只增不改旧节）

> 范围：门测 wire 码字面剩余 6 处手写（breakpoint 叶 `superseded/expired` 5 处 + approval 叶 `approval-superseded` 1 处；P2-71 收 busy/shed 后本刀收官；测试文件双 uses 边既有不动，零新依赖边）。收敛：6 断言改叶码值拼串；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写 superseded/expired 六断言）+ `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.28 门测 data 整串等值（P2-73，2026-10-11；§9.27 后追加，只增不改旧节）

> 范围：门测 wire data 片段字面（`retryable/approved` 子串断言，含 P2-71/72 码值拼串旁的残 fragment；叶 `Busy/Shed/Superseded/ExpiredData` 构造器已是整串单源，agent 生产侧全走叶构造器）。收敛：整串可判三处改 `CheckEqual(叶Data, Error.Data)`（busy/shed/late-expired），叶自含三处改整串拼形等值（superseded 双胜负 + expired），竞赛分支改三 data 整串或等，approval 后到改整串等值 + 删三冗余子串（整串等值已蕴含）；测试文件双 uses 边既有不动，零新依赖边；wire 零变 + 钉住腿（改 data 即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言等值形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写 data 整串九断言）+ `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.29 resume 三分码单源（P2-74，2026-10-11；§9.28 后追加，只增不改旧节）

> 范围：resume 缺席三分码 `absent/forbidden/readonly` 在 agent 叶函数 `ResumeAbsentDataCode` 三处手写（`forbidden` 为死分支——生产四调用全传 False，但语义分支保留；门测 `'"code":"absent/readonly"'` 5 处手写：http 四处 + agent 一处；P2-70/71/72 breakpoint 码值单源先例）。收敛：立 agent 叶 3 常量（`kResumeAbsentCode/ForbiddenCode/ReadonlyCode`）唯一文本环，叶函数三处同词消费，门测 5 断言改单源拼串（双测试文件既有 uses 边不动，零新依赖边）；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立文本常量改字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写 absent 单源一断言）+ `test_http` 全绿（含改写 absent/readonly 四断言）+ `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.30 approval 码门测单源（P2-75，2026-10-11；§9.29 后追加，只增不改旧节）

> 范围：门测 `'"code":"approval-superseded"'` 字面 6 处手写（daemon 两处 + http 三处 + agent 一处；叶 `kApprovalSupersededCode` 在 approval 单元已单源，agent 生产侧拼串消费；P2-71/72 码值单源先例）。收敛：6 断言改单源拼串（daemon 加 approval uses 边——agent/http 既有用零新增；src 注释一处字面改常量名口径）；整串可判的 l3d 腿改整串等值 + 删两冗余子串（整串等值已蕴含）；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_daemon` 81/0/0（含改写 superseded 双断言）+ `test_http` 全绿（含改写 superseded 三断言）+ `test_agent` 137/0/0（含改写 superseded 整串一断言）+ `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.31 过载码单源（P2-76，2026-10-11；§9.30 后追加，只增不改旧节）

> 范围：过载码 `turn_shed` 在 relay 双构造器（`RelayShedData/DetailsData`）手写 + 门测整串字面 10 处手写（http 十处：单源 R-S1 三 + 细节 T-C 五 + 出站两） + rpc 注释一处字面（P2-70/71/72/75 码值单源先例；daemon/message 构造已走叶构造器零改）。收敛：立 relay 叶常量（`kRelayShedCode`）唯一文本环，双构造器同词消费 + 门测 10 断言改码/源双拼串（http 既有用零新增）+ rpc 注释改常量名口径；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立文本常量改字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_http` 全绿（含改写 shed 整串十断言）+ `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.32 后到数据构造器单源（P2-77，2026-10-11；§9.31 后追加，只增不改旧节）

> 范围：approval 后到分支在 agent 手拼 data 整串（码值已单源 P2-75，整串仍手拼；breakpoint 侧 `BreakpointSupersededData` 已有同形构造器，agent 双分支（approval 后到 + 断点后到）皆手拼之外唯二残留；门测三处拼串断言 + agent 双注释字面；P2-70/71/72/75/76 码值单源先例）。收敛：立 approval 叶构造器（`ApprovalSupersededData`，与 breakpoint 同形）+ agent 后到分支改构造器消费（删 WinnerBit 局部，减 5 行）+ 门测三断言改构造器等值（agent/l3d 整串两处 + breakpoint 纯面双胜负改双等值：胜/负各钉构造器）+ agent 双注释改构造器名口径；wire 逐字节不变 + 钉住腿（改构造器即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立构造器改拼形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写后到构造器三断言）+ `test_daemon` 81/0/0（含改写 l3d 整串一断言）+ `test_http` 全绿 + `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.33 数字码具名单源（P2-78，2026-10-11；§9.32 后追加，只增不改旧节）

> 范围：门测数字码字面 `-32602/-32002` 18 处手写（agent 十三处 + http 四处 + schema 码表数组一处；具名常量 `JSONRPC_INVALID_PARAMS/SERVER_BUSY` 在 rpc 单元已单源，门测既有 uses 边不动，零新依赖边；P2-70/71/72/75/76 码值单源先例；rpc 纯面/daemon `-32601/-32700/-32600/-32001` 散点另刀）。收敛：18 断言改具名常量等值；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写数字码十三断言）+ `test_http` 全绿（含改写数字码四断言）+ `test_daemon` 81/0/0 + `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.34 散点码具名单源（P2-79，2026-10-11；§9.33 后追加，只增不改旧节）

> 范围：门测数字码散点 8 处手写（rpc 纯面五处：`-32601` 方法缺席双处 + `-32600` 非法请求 + `-32602` 分类携带双处；http 三处：`-32700` 解析错 + `-32001` 鉴权拒 + `-32603` 裁决它码；具名常量 `METHOD_NOT_FOUND/INVALID_REQUEST/PARSE_ERROR/UNAUTHORIZED/INTERNAL_ERROR` 在 rpc 单元已单源，双测试文件既有 uses 边不动，零新依赖边；P2-78 数字码具名单源先例）。收敛：8 断言改具名常量等值；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_rpc` 23/0/0（含改写散点码五断言）+ `test_http` 全绿（含改写散点码三断言）+ `test_agent` 137/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.35 鉴权拒码单源（P2-80，2026-10-11；§9.34 后追加，只增不改旧节）

> 范围：应用层鉴权拒码 `-32000` 在 relay 分类器手写 + 门测 5 处手写（http 五处：裁决三分 + 应用 code 缝双注；叶常量此前无，P2-76 过载码单源先例；出站注释/daemon `-32002` 口径注分属它码不动）。收敛：立 relay 叶常量（`kRelayAppAuthRejectedCode`）唯一数值环，分类器同值消费 + 门测 5 处改单源值（http 既有用零新增）+ 三注释改常量名口径（relay 一 + http 二）；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立数值常量改字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_http` 全绿（含改写鉴权拒码五处）+ `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.36 shed 片段整串单源（P2-83，2026-10-11；§9.35 后追加，只增不改旧节）

> 范围：门测 shed 裸 `retryable/source` 片段 5 处手写（agent 双处 + daemon 双处 + http 零处；叶 `RelayShedData/Source` 在 relay 单元已单源，P2-76 过载码单源先例；R-G14 三臂同形看守已钉逐字节一致）。收敛：整串可判两处改 `CheckEqual(RelayShedData(Local))`（agent shed 帧 + daemon 本地桶；daemon 删一冗余源断言，整串等值已蕴含）+ 源键两处改单源拼串（daemon 租户分支）+ 码片段两处改码拼串（agent 快拒 + daemon 等位）；双测试文件加 relay uses 边（agent/daemon 皆无既有）；wire 零变 + 钉住腿（改 data 即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只改门测断言等值拼形，不断言新语义，不另立对照）。

- **门测**：`test_agent` 137/0/0（含改写 shed 双断言）+ `test_daemon` 81/0/0（含改写 shed 三断言）+ `test_http` 全绿 + `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_phase1` 194/0/0。

## 9.37 JSON-RPC 版本文面单源（R821，2026-10-16；§9.36 后追加，只增不改旧节）

> 范围：`code888.server.rpc` 三处 `'2.0'` 手写（`EncodeJsonRpcMessage` 编码一腿 + `DecodeJsonRpcMessage` 版本校验一腿 + 版本不符拒收错误文面一腿）。收敛：立本单元 `JSONRPC_VERSION` 叶常量唯一文本环（同单元内，零新依赖边），三腿同词消费 + 门测 server 直测一腿（`test_rpc` 23→24：常量全串钉住 + 编码成帧含入 + 自产自收 round-trip 接受 + 异版 `1.0` 拒收 + 错误文面含入；failing-first：先加门测报 3 unknown identifier 红，后加叶常量 + 接线转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立版本文面常量改字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_rpc` 24/0/0。

## 9.38 缺 sessionId 拒收文面单源（R822，2026-10-16；§9.37 后追加，只增不改旧节）

> 范围：`'sessionId is required'` server 模块内五处手写（`code888.server.udsrpc` 预取两腿 + `code888.server.tcprpc` 预取两腿 + `code888.server.agent` R714 叶常量初值一处；cli 消费侧 Pos 四处属 cli 模块另刀）。收敛：文本环上移协议核 `code888.server.rpc` 叶常量 `SESSION_ID_REQUIRED_TEXT`（TCP/UDS 双通道共同既有依赖，零新依赖边；agent interface 已 uses rpc，别名零新边），UDS/TCP 四腿同词消费 + agent 既有 `kServerSessionIdRequiredText` 转别名（纯函数两腿消费零改，R714 门测同词仍钉）+ 门测 server 直测一腿（`test_daemon` 81→82：常量全串钉住 + TCP 真 listener 坏 JSON/空 id 双失败模式真路（-32602 同码 + 同文）+ UDS 真 socket listener 同形双失败模式（通道对称漂移即红）；failing-first：先加门测报 5 unknown identifier 红，后加叶常量 + 接线 + 别名转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立拒收文面常量改字面拼形 + 环上移，不断言新语义，不另立对照）。

- **门测**：`test_daemon` 82/0/0 + `test_rpc` 24/0/0 + `test_agent` 141/0/0（R714 别名后同词仍钉）。

## 9.39 无响应文面单源（R829，2026-10-16；§9.38 后追加，只增不改旧节）

> 范围：两通道「无响应」硬错文面共八处手写（`'tcp: no response (peer closed or timeout)'`×3：`code888.server.tcprpc` RpcCallWithTimeout 一腿 + 预取 load/主请求两腿；`'uds: no response (peer closed or timeout)'`×5：`code888.server.udsrpc` RpcCallWithTimeout 一腿 + 预取 load/主请求两腿 + AnalyzeTurn 一/二阶段两腿）。收敛：文本环上移协议核 `code888.server.rpc` 双叶常量 `TCP_NO_RESPONSE_TEXT`/`UDS_NO_RESPONSE_TEXT`（TCP/UDS 双通道共同既有依赖，零新依赖边），八腿同词消费 + 门测 server 直测一腿（`test_daemon` 82→83：双常量全串钉住 + 两通道真 listener 八腿逐腿真路——夹具两态「读一帧即关」「读一帧回 `result {}` 终态再读一帧即关」，关闭恒在客户端帧落地之后（写-先-关 EPIPE 竞态在夹具层消除），逐腿断言 Reached=True/Ok=False/-32603/同词；failing-first：先加门测报 10 unknown identifier 红，后加双叶常量 + 接线转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 §9.22 结论（本刀只立无响应文面常量改字面拼形 + 环上移，不断言新语义，不另立对照）。

- **门测**：`test_daemon` 83/0/0（复跑 83/0/0 零 flake）+ `test_rpc` 24/0/0。

## 9.40 事件流长连接（P2-161 W4，2026-11-01；§9.39 后追加，只增不改旧节）

> **2026-11-19 范围澄清（R-B85-P0）**：本节保留既有接口与历史设计记录。事件环不是 WAL，已有快照不含完整历史；有限门测通过不代表分页、环溢出、大 payload、进程重启和生成中恢复均已验证。当前实现边界见 §9.43，补齐目标与兼容约束见 §9.44，实施顺序只维护在 `docs/plans/codeServer888.md` §6e。

> 范围：新增 **append-only** 方法 `code888/event/stream`（请求/应答 + cursor 拉取面），
> 进程级 per-session 事件环 `code888.server.eventhub`、编解码纯面
> `code888.server.eventstream`、agent/daemon 接线与 UDS 长连接客户端
> `code888.server.udsrpc.TUdsStreamClient`。既有方法面与 `code888/event` 通知
> 一字不动（旧客户端零感知）。

**A. 三仓对照与取舍（design-conventions §0.3）**

| 仓 | 观察 | 本仓取舍 |
|---|---|---|
| `~/projects/codex` | app-server 走 `OutgoingMessageSender` 逐连接推送通知（`codex-rs/app-server/src/outgoing_message.rs`），无 per-session `seq`/replay 游标（`app-server/src` 无 seq/sequence 命中） | **借鉴**：JSON-RPC 请求/应答 + 通知同通道；**拒绝**：纯推送无边界的重放面（客户端断线只能整段重取，无法证明"不重投"） |
| `~/projects/opencode` | `packages/core/src/bus.ts` 是**持久** per-aggregate 事件日志：`log({aggregateID, after, follow})`，"`follow: true` replays then transitions to live"，并有 `Synced` 水位标记 | **借鉴**：`after` 游标语义 + 回放→实时切换点；**拒绝**：持久日志（本仓 server 无独立事件库，落盘面会扩散 schema/迁移面），改内存环 + 显式 reset |
| `~/projects/grok-build` | `crates/common/xai-tool-protocol/src/bot_relay.rs` 的 `bot.event` 信封：`seq` 为 **per-(connection, agent)** 从 1 起，文档明确"redelivered event gets a fresh seq"、resync 只由 `hub:resync_required`/重连信号，绝不由 seq 推断 | **借鉴**：显式 resync 信号（本仓 `reset` 布尔）+ per-session 单调 seq；**拒绝**：seq 按连接计数（跨连接续传失去可比性）与"重投换新 seq"（会让客户端无法按 seq 去重） |

结论：三仓各有半边——codex 有通道无回放、opencode 有回放但需持久日志、grok-build
有显式 resync 但 seq 不跨连接。本仓取 **内存环 + per-session 单调 seq + 显式
reset**：断线续传可比、不重投、越界时明确要求整帧快照重锚。

**B. 协议（新方法，append-only）**

请求：

```json
{"jsonrpc":"2.0","id":"...","method":"code888/event/stream",
 "params":{"sessionId":"<id>","cursor":0,"max":64}}
```

- `sessionId!`：必须与连接解析出的会话一致（不一致 -32602 `sessionId mismatch`）。
- `cursor?`：上次回复的 `cursor`；`0`/缺省 = 首帧。
- `max?`：本拍最多交付事件数，缺省 64，钳 `1..256`。

结果：

```json
{"cursor":7,"reset":false,"heartbeat":false,"tsMs":1699999999999,
 "snapshot":{...},"events":[{"seq":5,"kind":"turn-cancelled",
 "payload":{...},"isReplay":true}]}
```

| 入参 cursor | 服务端行为 |
|---|---|
| `<= 0` | 快照锚边界：`snapshot` 在场、`events` 空、`cursor` = 会话当前尾 seq、`reset=false` |
| `0 < cursor < 尾`（环内） | 只交 `seq > cursor` 的事件（最多 `max` 条），全部 `isReplay=true`（只标来源，去重仍按 seq） |
| `cursor == 尾` | 心跳帧：`heartbeat=true`、无 `snapshot`、`events` 空 |
| `cursor > 尾`（daemon 重启/seq 回退）或低于环内最老 | `reset=true` + `snapshot` 重锚 |
| 无 hub（单元装配） | `cursor=0` + `snapshot`，`events` 空（旧装配退化面） |

**C. 环与容量（`code888.server.eventhub`）**

- `kEventHubRingMax=256`：每会话固定环，seq 自 1 单调递增；覆盖最老即被覆盖，
  越界 cursor 触发 `reset`。
- `kEventHubMaxSessions=32`：会话表 LRU 淘汰（按最近 `Publish`/`Since`）。
- `kEventHubMaxPayloadBytes=65536`：单事件 payload 上限；超限时事件仍占 seq 与
  环位，但 payload 置空（只留 kind 供触发，防单条巨型事件放大 256 环内存）。
- 锁：单 mutex 覆盖表与环；`Publish`/`Since`/`CursorOf`/`Clear` 短临界区，不回调外部。

**D. 接线（agent / daemon / schema）**

- `code888.server.agent`：`SetEventHub` 注入；`EmitEvent` **先入环再发本连接**（环是
  续传真源）；`HandleEventStream` 走既有 session 解析 + 白名单 + 盘上装载分支。
- `code888.server.daemon`：accept 环创建**一个** hub，沿 `TConnArgs` 贯穿连接池/
  poller/reactor 各装配点，池关闭后释放（无跨进程/跨环共享）。
- `code888.server.schema`：方法计数 31→33（修正既有漂移）+ `code888/event/stream` 行。
- UDS 客户端 `TUdsStreamClient`：单连接单飞——auth 与首请求 pipeline；**每消费一拍
  回复后按最新 cursor 续挂下一拍**（服务端是请求/应答面，不续挂则首帧后静默）；
  每拍重臂读限时（绝对 deadline 非滑动窗）；只交付 `result` 体；服务端 error
  即硬错（禁回退）。

**E. 不变量**

- append-only：既有方法与 `code888/event` 通知字节形不变；旧客户端不认新方法即不调。
- seq 单调 + 稳定：同一事件重投保持原 seq（与 grok-build 相反），客户端按 seq 去重。
- 快照先于事件边界：`reset`/首帧的快照锚定 `cursor`，其后 `seq <= cursor` 均为重投。
- 无 daemon 常住线程：流是请求/应答面，TUI 侧单帧非阻塞消费（见 tui CONTRACT §58）。

**F. 门测**

- `test_agent` 149/0/0（含 hub 纯面 + 流编解码 + agent 分发六腿）。
- `test_daemon` 真 UDS wire（`TestUdsEventStreamWire`）：首帧快照无事件 → 新事件按
  seq 增量 → 断线期间事件重连按 cursor 续传、gap 恰为 `cursor-LSeq` 条且无重投 →
  齐尾回心跳零事件 → 越尾 `reset`+快照 → 未知会话硬错禁回退。

**G. MC2 同步恢复增量（2026-11-22；只增不改旧节）**

> 来源缺陷（先红后修，负控各自精确红）：①分页 cursor 越页；②`>65536` payload
> 在环内只留 kind；③reset 快照只有 `messages` 计数、无正文/审批详情；④daemon
> 重启后旧同值 cursor 被误当心跳；⑤快照与 Publish 竞态可重复应用。

- **分页 cursor**：`TEventHub.Since` 返回的 cursor 改为「本页最后一条事件的 seq」
  （`AAfter + N`），不再恒返高水位 `R^.Seq`；一页被 `max` 截断时后续页逐条补齐。
  `N=0` 时保持 `R^.Seq`（心跳语义不变）。客户端仍按 `seq <= 已见尾` 去重。
- **hub epoch**：`TEventHub.Epoch` 为实例 UUID v7，创建即定；`event/stream` 回复
  恒带 `epoch`，请求可带 optional `epoch`。**旧 epoch 必 `reset=true`+快照**（先于
  cursor 判别）——覆盖 daemon 重启后新 hub seq 与旧 cursor 恰同值的心跳假象；空
  epoch（旧客户端）保持既有 cursor 语义逐字不变。UDS 客户端与 TUI 流驱动记住首帧
  epoch、重连回送（换会话/链路即清）。
- **快照全文**：state/event-stream 快照（`BuildStateSnapshotJson`）新增
  `messageList:[{id,role,text}]`——逐条拼接 `pkText` 正文；旧 `messages` 计数保留。
  环内 `kEventHubMaxPayloadBytes` 上限不变（大 payload 只留 kind），但 reset 快照
  必须能重建全文，**不得拿计数快照当全文**。
- **审批详情**：快照新增 `approvals:[{key,generation,owner,approved}]`（
  `TApprovalRegistry.ClaimsForSession` 会话切片，跨连接首决对账）与
  `pendingApprovals:[{id,key,tool,seq,decided,approved}]`（
  `TBreakpointTable.HitsForSession` 在飞断点命中，含已决未取走）。均按 session
  隔离、additive。
- **发布屏障**：首帧/reset/epoch-reset 的快照改走 `CaptureSnapshotWithCursor`
  seqlock——建快照前后 `CursorOf` 相等才接受（`snapshotExact=true`）；期间有新
  Publish 则重试（快照与 cursor 同步前移），持续竞态用尽 16 次退回 C0 并标
  `snapshotExact=false`（**宁重不丢**，客户端按 seq/身份幂等应用）。修复前 cursor
  先取、快照后建，窗内事件同时进快照与回放。
- **schema**：`code888/event/stream` 参数增 optional `epoch`（string）；结果形
  `EventStreamReply` 增 `epoch`/`snapshotExact` 与快照加性字段。
- **门测**（`test_agent` 169→**175/0/0**，`test_loop` 151/0/0）：分页 130/16 逐页
  identity、>256 溢出 reset 重建、>64KiB 环内截断但快照全文、重启同值 cursor
  旧 epoch reset/同 epoch 心跳、发布屏障 before/during/after（探针卡在快照建后
  cursor 复验前 Publish，重试后 cursor 追平且零重复）、审批详情会话隔离与首决
  翻转。负控：撤分页/撤正文/撤审批/撤 epoch/撤 seqlock/撤客户端 epoch 回送各自
  精确红，恢复逐字节一致后复绿。


---

## 9.41 daemon `--provider <name>` 显式注入（R-A5，2026-11-09；§9.40 后追加，只增不改旧节）

**为什么**：`TAgentServer` 早有 provider 注入能力（`SetProviderOverride(TLLMProvider)`
实例注入 + `EnsureProvider` 经 `ResolveNamedProvider('fake')` 兜底），但 daemon CLI
无旗标把它暴露出来 —— 生产上「让 daemon 用某个 provider 发真实 `tool_use_*` 流」
这条路断了。R-A4 用负向证据门钉住「`CODE888_PROVIDER` env-only 不劫持装配」，
R-A5 补上**显式产品能力**，不是开后门。

**契约（不变量）**

- **显式旗标**：`code888 server daemon [--provider <name>]`。名字经
  `ResolveNamedProvider` 解析；坏名 / 缺密钥抛 `EInvalidArgument`（fail-closed，
  与 `analyze --provider` 同语义），绝不静默回落 fake。
- **名字注入**：`TAgentServer.SetProviderName(name)` 存 `FProviderName`（Trim），
  `EnsureProvider` 优先级 = `FProviderOverride`（实例注入，门测用）>
  `FProviderName`（名字注入，生产）> `ResolveNamedProvider('fake')`（兜底）。
  空名 = 关闭注入，旧行为逐字不变。
- **env-only 正交**：`CODE888_PROVIDER` 仍只影响 replay 注册，不改变选定
  provider；R-A4 负向门继续绿。flag 是显式能力，env 不是装配劫持通道。
- **两处 Create 点零漂移**：`server.daemon` 进程级 `GDaemonProviderName`
  （与 `GDaemonStatTenant` 同形同生命周期，启动期一次写入、装配期只读），
  TCP `ServeAcceptLoop` 与 reactor worker 两处 `TAgentServer.Create` 后均
  调 `SetProviderName`。CLI 经 `server.facade.SetServerProviderName` 转发，
  不穿三层函数签名（避免牵动 8 处调用点）；`CliServerDaemon` 第 4 参带
  默认 `''`，保留 `test_daemon`/`test_http` 既有 3 参调用。
- **不改默认**：不带旗标时 fake 兜底逐字不变；`--provider` 仅 `ccServerDaemon`
  与 `ccAnalyze`/`ccWorkflowRun` 允许，其余命令仍 fail-closed。

**四家对照**（`docs/ARCHITECTURE-BENCHMARK.md` / `docs/reference-codebases.md`）
：codex `--oss` + `--oss_provider`（模型族选择）、opencode `--model
provider/model[#variant]`（模型即绑定 provider、格式错 `MiniInputError`）、
grok-build / deepseek-harness 靠 config/profile 而非 CLI 旗标。本仓借「CLI
显式覆盖 + 名字校验」，不抄配置层。

**门测**（`scripts/check_tool_writes_file.py`，`FULL=1 make check-tool-writes-file`，
挂进 `test-full-inner`）：真 daemon UDS，三腿——① 正向 `--provider replay`
+ `tool_use` → `code888/breakpoint/set` → `code888/breakpoint/decide --approve`
→ `WriteFile` **真写 `PROOF.txt` 内容 `TOOL_REALLY_RAN`** → 读回断言 + 优雅
关停 rc=0；② 负控不带 `--provider` → `fake-reply`、无 tool_use、不写盘；
③ 负控 `decide --deny` → 断点拒绝、不写盘。机制事实（事件轨实证）：
`ServerBreakpointConfirm` = `PushHit` → `EmitEvent` → 30s `PollHit` 等决；
`decide` 的 `id` = `breakpoint/set` 的 `id`（`ConfirmAsk` AName =
`kBreakpointHitPrefix + BreakHit.Id`）；`DecideHit` 要求 hit 已 `PushHit` 且
未 `Decided` → decide 须在窗口内重试覆盖竞态；decide 必须走「拥有会话」的
连接。恒定 replay 靠 `turn/cancel` 收敛（不 SIGKILL）；恒定重放第二轮
flightrec `expected_mismatch` 是固有对账，本门只断言「真写盘」正向事实，
不强求恒定重放全绿（诚实边界，与 R-A2 同口径）。

---

## 9.42 真 provider wire 端到端门（R-B1，2026-11-10；§9.41 后追加，只增不改旧节）

**为什么**：R-A5 之前的全部验收（accept-0.1.0 / accept-real-chain /
R-A5 正向门 / 发布门）走 `fake` 或 `replay fixture`，**绕过整个真 provider
适配器**（HTTP 出站、SSE 解析、`tool_calls` 折叠、错误分类）。四家是每天被
真人用真 LLM 跑真任务的产品；本仓缺一条「真 provider 链路真能干活」的证据。

**契约（不变量）**

- **零产品代码改动**：R-B1 不改任何 `src/`，只加门 + 文档。真链路靠既有
  装配键驱动：`CODE888_OPENAI_API_KEY` + `CODE888_OPENAI_BASE_URL` +
  `CODE888_OPENAI_STREAM=1` → `TryAssembleOpenAI` → `TOpenAICompatProvider` →
  `DefaultLLMTransport` → 真 HTTP POST `JoinProviderBaseURL(base, …,
  '/chat/completions')`（`Authorization: Bearer <key>` +
  `Content-Type: application/json`）→ `ParseOpenAISSE` → `FoldStreamDeltas`。
- **本地 mock LLM server**（Python stdlib `http.server`，绑 `127.0.0.1` 随机
  端口）吐**真 OpenAI SSE**：`tool_calls` 分两片（index 0，`function.name =
  "WriteFile"`、`arguments` 分片）+ `finish_reason: "tool_calls"` + `[DONE]`。
  零公网、零真 API key（dummy key 仅供 `Bearer` 头形状校验）。
- **正向断言**：`N` 次真 HTTP 请求确实到达 mock（POS 实测 3 次）、
  path 以 `/chat/completions` 结尾、`Authorization == "Bearer " + dummy`、
  `Content-Type == application/json`、出站 body 含 `model`/`messages`；
  `WriteFile` 真写 `PROOF.txt` 内容 `REAL_LLM_WROTE_THIS` 并读回；优雅关停 rc=0。
- **三条负控**：① SSE 只回纯文本（无 `tool_use`）→ 不写盘；② `decide
  --deny` → 不写盘；③ 不设 `CODE888_OPENAI_API_KEY` →
  `ResolveNamedProvider` fail-closed 于 turn、**零 HTTP 请求**。
- **恒定 SSE 靠 `turn/cancel` 收敛**（不 SIGKILL）；断点 id = `breakpoint/set`
  的 id（`bp1`），decide 必须走「拥有会话」的连接、窗口内重试覆盖 `PushHit`
  竞态（同 R-A5 机制）。

**诚实边界**：mock 是本地进程、非真实模型。本门证明「真 provider 适配器 +
真 wire + 真工具面」全链路可跑，**不是**「真模型智能」（L2）。换真厂地址 +
真 key 即生产路径；真实 LLM 任务仍需一把真 key + 真人反馈。分层盘点见
`docs/ARCHITECTURE-BENCHMARK.md` §7。

**门测**：`scripts/check_real_llm_wire.py`（`FULL=1 make check-real-llm-wire`，
挂进 `test-full-inner`），POS + NEG1/NEG2/NEG3 四条腿全绿。对照四家见
`docs/ARCHITECTURE-BENCHMARK.md` §7（L0/L1/L2/L3 分层）；本文件只记 server
契约，不重复架构盘点。

---

本文件作为 server 层稳定契约。

## 9.43 PWA、事件镜像与传输的当前边界（R-B83/R-B84；2026-11-19 纠正）

> 本节是当前实现记录。§9.44 是后继目标，不能把目标读成已交付。历史实测沿用当轮证据；R-B85-P0 是 docs-only，没有重跑产品测试。

### A. 已有的限定能力

- 【历史实测】R-B83（`dc053fb0`）把 `RegisterServerWeb` 注册进生产 HTTP router；`make check-web-ui` 覆盖 `/readyz`、五个 HTML 入口、manifest 与 sw.js。200 与内容类型证明路由可达，不证明页面能鉴权、发消息或接收真实流。
- 【历史实测】R-B84（`9e7c6306`）把新追加会话事件通过 `TSession.EventObserver` 镜像到 `TEventHub`，并向 `/rpc`、`/ws` 装配 daemon 的同一 hub。`event stream mirrors persisted events (R-B84)` 覆盖短轮次消息进入环与追平心跳。
- 【MC1.2 实现/局部门测】`AppendEvent` 在释放 `FMu`、调用既有刷盘路径后通知 payload 所有的稳定观察者；不再捕获连接 `Self`。registry 将持久事件写入 hub 一次，再转交连接过滤/编码；镜像异常记 `EventFailures`，不反向污染已追加事件。现有 `Load` 直接恢复事件数组，不经 `AppendEvent`；历史去重与发布顺序仍属于 MC2 验收。
- 【源码读】hook/控制事件仍由 `EmitEvent` 发布和处理当前连接订阅；持久事件转发明确跳过第二次 hub publish。这不是 WS 已具备生成中主动推送的证明。

### B. 各传输的观察范围，不是永久能力政策

| 传输 | 当前装配 | 已有证据与缺口 |
|---|---|---|
| UDS / TCP | 连接 entry 持 daemon registry 的 owner lease；既有异步 turn/出站保留 | 【MC1.2 局部门测】同 owner/runtime 跨 server 复用、释放连接后续用；不以此替代真实断线接续和 MC1.3 控制面验收 |
| WS | 一次连接一个 `TAgentServer`，与其它传输共用 registry 和 canonical 上下文 | 【源码读】仍同步调用 `HandleRpcJson`，未装配 pump/sink；慢流期间同连接控制与主动推送尚未验收 |
| HTTP `/rpc` | 每请求独立授权/回包实例，router 或 daemon 持共享 registry | 【MC1.2 实测】独立请求 create→turn→cancel→state 访问原 runtime；未知 ID 仍拒绝。默认 router 与显式 canonical provider 两条装配均有断言；生成中控制另验 |
| SSE `/event` | 鉴权后写 `server.connected` 并关闭 | 【源码读】当前不是持续事件流；不作为手机实时能力的完成证据 |

`ExtractAuthToken` 当前接受 bearer header 与 `auth_token` query，这是兼容现状，不是推荐鉴权方案。旧「query 是浏览器唯一入口」撤回；目标客户端不得把长期 bearer 放 URL。凭据升级、弃用与 Origin 校验必须有能力/兼容计划，不能在 docs-only 轮静默改现有请求行为。

### C. 完整恢复尚未证明

- hub 是有界内存缓存，256 条/会话、32 会话环、payload 上限 65536 字节；超过 payload 上限只保留 kind，原文置空。不能据此承诺消息全文永不丢失。
- `TEventHub.Since` 的分页返回水位、环 LRU、进程重启后的同值 cursor 均须失败优先门；当前快照只有计数/状态/队列，不是完整会话恢复快照。
- 【历史未决】一次 daemon 进程消失缺乏退出信号证据，后续未复现不构成排除。本轮不把它归因为异步 UAF，也不声称已修；实现阶段以进程存活、退出码与隔离复现判定。

R-B83 撤挂载负控、R-B84 撤镜像装配负控保留为历史有效的窄门；它们不覆盖 MC1/MC2 的生命周期与恢复验收。任务与命令单源见 `docs/plans/codeServer888.md` §6e。

## 9.44 持久事实、活动视图与同步恢复（目标契约，2026-11-19 修订）

> **实现状态：进行中（2026-11-23：runtime 活动视图 + server 拉取投影已落；推送订阅/订阅 ACK/慢端独立 inbox/预算门未做）。** 本节显式替代初版 D1/D2 的「状态能力只在长连接」「delta 无序号且可任意丢」「重连只等最终消息」及未校准预算；产品接口仍以已实现方法面为准。新字段/消息须先入 schema 与能力协商，不能因文档出现名字就视为 SDK 可用。

### A. owner 与连接分离

1. daemon 持有规范会话身份对应的唯一 runtime/session/hooks owner；连接持有授权、订阅与请求关联。共享执行不共享连接凭据。最后一个观察者断开也不自动取消已接受的任务；取消与 daemon 关停走显式规则。
   provider/配置与审批、断点、执行池是同一引擎上下文的依赖，所有传输一致消费，不能 HTTP/WS 默认 fake、LSP 使用显式 provider 却被当作同一产品能力。完成回调、事件观察者的生命期随 owner/operation，不随原连接的裸指针。
2. HTTP/WS/TCP/UDS 接入同一语义服务。长 turn 的执行不得占住连接控制分发；`turn/cancel`、状态读取和审批能在 provider 的完成屏障释放前处理。
3. 旧 `turn/run` 响应形状保留。若增加接受回执或操作查询，须协商能力；接受、完成、持久化耐久级别分别说明。连接请求 ID 不当作跨重连幂等键，重试同一已接受操作不得再次调用 provider/工具。
4. 审批关联具体请求、轮次与设备授权；first-wins 的后到结果明确，旧审批不可作用于新请求。不同取消/中断原因允许分别表达，转换规则只归一个 owner。

### B. 两类状态的职责

| 状态 | 权威与保存 | 连接丢失后 |
|---|---|---|
| 持久事实 | 沿用 WAL 的消息、工具结果、审批决定、终态；确认级别遵循 session 的耐久策略 | 从已提交位置回放或以一致快照补齐；hook 环只作缓存/通知，不替代 WAL |
| 活动视图 | 引擎持有当前生成内容、turn/attempt/message/block 身份与独立 live 版本；有容量界限 | 取得活动快照后接续该版本后的增量，不等待整轮完成才恢复可见内容 |

不要求把每个 token 落盘，也不禁止为恢复/取消做显式检查点。增量本身不是已提交消息；把取消部分内容转成带标记消息时，它才进入持久事实，按 R-B82 的兼容策略处理。不能把「不逐 token 落盘」解释为永远不得保存部分内容。

### C. 水位与恢复规则

- 恢复 token 必须区分会话/日志代际与提交位置。分页 cursor 不能越过尚未交付且未由完整快照覆盖的事实；回放允许 `isReplay=true`，正确性指标是按稳定身份零重复应用，而非零回放帧。
- 整数 cursor 旧面保留兼容；新代际与恢复能力以加性字段/协商提供。daemon 重启、环被淘汰、相同整数再出现时不能误认为已同步。
- 快照必须足以重建所声明的视图，并带与之相符的提交水位和 live 版本；可分页加载历史，但页边界/身份稳定。超过传输帽的 payload 返回受授权的补取引用或显式重新同步，不能以空 payload 冒充已交付全文。
- 捕获快照与注册后续订阅之间不能漏事件。以发布屏障测试捕获前/中/后更新，重建结果与权威状态一致；内存环、WAL 与活动视图的水位不能串命名空间。

### D. live 合并与背压

- live 版本仅用于该活动内容的缺口/重复检测，不与持久 seq 比较。offset 必须声明单位及 UTF-8 边界；新 turn、重试 attempt 或新 block 不能靠文本长度变小来识别。
- 追加 delta 少一段会改变内容。只有客户端能检测缺口并补快照时才允许合并/舍弃中间更新；不能静默丢追加片段。完成/取消事实只替换身份匹配的在飞块，迟到 live 更新不得覆盖终态。
- 前台推送优先，恢复拉取与受限网络长轮询复用同一状态机。出站使用有界逻辑队列与传输适配；不复制业务分发，也不将 LSP 帧当 WS 文本再剥头。线程/事件循环选型须先证明 core 能力与性能，不预设每连接一个新线程。
- 慢端只影响自身订阅。控制/终态不能被无限 delta 洪泛饿死；背压需要明确的合并、断订阅重同步或拒收策略，并按既有送达口径记录，不能用阻塞观察者拖死运行时。

### E. 取消、平台与验收边界

R-B82 方案 A 保留：取消时将部分回答保存为带标记 assistant 消息，UI 从持久标记显示一次中断。保留范围、模型输入过滤和审计/回放差异先同步 protocol/runtime/TUI 契约，再按模块实现；不在此重复维护规格正文（现有设计见 TUI CONTRACT §132）。

App/Web 共享协议与 reducer；App 随包资源与平台适配允许不同。后台允许断线，通知尽力提示，返回前台以引擎同步为准；不得承诺静默通知或轮询使关闭的 App 永久保活。长期 token 不进 URL，设备吊销与浏览器 Origin/会话分别测试。

性能方法借鉴 deepseek-harness 的负载/负控与机器留痕，但撤回将其 Node 局部 125ms/30MiB 直接用成本仓产品门限的约定。MC1 记基线、MC3 校准并冻结本仓预算；既有预算门不放松，新预算未校准不得宣布达标。设备或公网联调缺席只标未验证/阻塞；本机回环与 fake 不能替代真机验收。


### 9.44.1 已实现拉取面（MC3 第二切片，2026-11-23）

- **方法**（append-only，schema 35 方法）：`code888/activity/get{sessionId!}` →
  `ActivitySnapshot`；`code888/activity/stream{sessionId!,cursor?,max?}` →
  `ActivityStreamReply{cursor,reset,ack,heartbeat,snapshot?,events:[...]}`。
- **语义**：activity 是引擎内存活动视图（非持久事实），带 `turnId/attempt/seq/
  state/closed/cancelled/truncated` 与块 `id/kind/text/toolName/toolInput/
  closed/truncated`；`seq` 是本 turn live 版本，不与 event seq 比较。
  `cursor<=0` → `ack=true` + `subscriptionId` + 首帧快照（订阅并以快照 Seq
  为基线）；此后 `cursor` 从**每连接有界 inbox**（256 事件/64KiB，慢端丢
  最老）拉增量，`cursor==当前尾` → 心跳；缺口/溢出/超前 → `reset=true` +
  完整快照替换。**ACK 响应入队后才启用主动推送**：每批活动事件向本连接发
  `code888/activity` 通知（`{sessionId,subscriptionId,events:[...]}`），慢端
  帧可丢但 inbox 保留 cursor 可补；生成中即可取当前内容，不等待整轮完成。
- **投影**：`TAgentServer.ActivityJsonOf` 从 owner runtime `ActivitySnapshot`
  深拷贝编码；`code888.server.activity` 纯编解码 + params 解析（max 钳
  `[1,256]`）+ `TActivityInbox`（每连接有界事件队列，`IActivitySink`）。
  runtime `AddActivitySink/RemoveActivitySink` 支持多订阅者（每连接独立
  inbox，慢端只丢自己的事件并 reset，不阻塞 turn/其它订阅）。无 hub 不依赖
  event 环；活动视图无持久/回放承诺。
- **门测**：`test_agent` 175→**176/0/0**（推送流中途 `activity/get` 见
  `k4-push-reply`、`activity/stream` ack+快照、同 cursor 心跳、完成后旧 cursor
  回 reset+closed/Idle）；schema 方法集 33→35 顺序冻结；GEN 4069→**4070**；
  `make test-server` 9 套 **447/0/6 RC=0**。
- **未做**：delta 合批（当前每批一帧）、订阅 ACK 后唯一判别通知的独立
  门、真 tmux/多连接性能预算校准。不据本切片声称 MC3 完成。

## 9.45 共享会话 owner 与 operation（MC1.2；2026-11-20）

本节替代旧连接 entry 私有 runtime、每次跨连接同步均重建 runtime 的所有权口径；旧轮次门测数和历史问题保留，不据此宣称整个 MC1 已完成。

- `server.sessions` 的 registry 归 daemon accept 段所有；独立 HTTP router 未传 registry 时自持一份。`TAgentServer.FEntries` 仅是 owner lease 表，授权、文档、订阅与响应关联仍归连接。shared registry 的 config/provider/tools/approvals/breakpoints/hub/stop 是执行配置单源，连接的 provider/tools setter 不覆盖它；重复的缺省 `nil` hub 参数也不得清空 canonical 事件视图。
- 同裸 session ID 只允许一个 root，异 root 与多磁盘归属明确拒绝。creating 槽先认领、唯一 builder 锁外装配、失败撤槽并唤醒等待者；ready owner 不因最后连接释放而销毁。显式 load 复用现有 owner，fork 的随机新身份进入相同绑定/发布入口。
- **MC1.3 活动会话附着（2026-11-20）**：普通 `session/load` 若 registry 已有 ready owner，仅在本连接取得 lease，不等待正在运行的 turn gate；否则新控制端会在取得 lease 前被挡住而无法 state/cancel。冷加载及 `beforeMessageId` fork 保留 gate，拿到 gate 后重读 registry，保持并发创建与磁盘归属的既有规则。此附着不重建 runtime、不改变执行独占，也不代替权限校验。
- owner 的 generation 持有 session/runtime/hooks；reload 先完整装配新 generation，持写 pin 短交换，失败保留旧 generation。读路径在当前线程持 `PinRead` 或明确 payload 强引用；bind/unbind 先等 FIFO gate 再取 operation，禁止持读 pin 等 gate。
- operation 的强引用寿命代表实际执行独占期，patrol 强制放行 FIFO ticket 不代表旧 runtime 已退出。`LockForExecution` 固定 payload 并进入 execution 阶段，之后 `ReplacePayload` 立即拒绝；不将原生锁 guard 存进跨线程取消快照。异步完成 context、当前执行段与强取消快照保活 operation，done 在调用返回前同步发生也不提前释放宿主。
- gate 新增强接口 `IGateCancelTarget`：锁内复制强快照，锁外调用与最终释放；注销后已捕获快照仍可安全调用。旧裸回调 API 兼容，其调用方仍负责原有生命周期；整张 gate 表销毁前仍须结束并发使用。
- 完成观察者异常在 server 边界隔离；context/gate/在飞清理后正常返回 runtime，让其继续归还机器 owner 票。门测通过实际 pump 析构信号观察机器释放，不以 registry/在飞归零代替析构证明。既有 sink 路的空闲 `RequestCancel` 与直回空闲 `Cancel` 保持兼容，daemon 空闲取消不额外追加 `session_state` 事件。
- 当前 generation 的全量事件数取 `SnapshotOf('').EventCount`，不缓存创建时水位、不使用 2000 条内存窗口长度；自身追加和窗口截断不触发重复 reload。持久观察者只 publish 一次，连接转发不重复入环。
- daemon 关停先 `BeginShutdown` 拒绝新创建/operation，执行池和 pump 仍可续跑时 `WaitQuiescent`，再关闭执行池、撤连接、释放 registry，最后释放借用的 hub/gates/审批/断点；超过既有 30s 有界预算沿既有 fail-fast 政策，不释放仍有执行引用的资源。

`tests/server/test_sessions.lpr` 覆盖并发 creating/失败唤醒、跨连接复用与 root 拒绝、全量水位、单次镜像、异线程取消引用释放、真实机器 done 屏障/异常、强制放行后仍 busy，以及 queued unbind/reload 锁序。HTTP 门与四组负控、扩大回归的实际运行结果见 `progress.md` R-B85-MC1.2；不将未运行的 WS 慢流、操作重试幂等、MC2 恢复或 App 门计入通过。

**F9 夹具修订（2026-11-20）**：旧「等 turn 完成再断 32 个连接」仍不能保证命中新出队帧的写失败；本轮实测关闭前 Enqueued=Flushed=259953，PumpLost=0 是正确记账。现经与 `RunConnWriter` 同类的公开直驱缝 `ReactorPumpQueueForTest` 调用原生产 `ReactorPumpConn`，使用真实已关闭 TCP 端和一个私有队列帧，断言该帧确已出队、PumpLost 精确增加帧字节数、Flushed/DetachLost 均不增加。撤生产泵的失败计数两臂后准确红（期望 83、实际 0），还原字节一致；没有修改生产写入/计数分支或放宽预算。真实洪泛/慢端/线程界限仍由既有 F10、C9 等门覆盖；上表 F9/F10 的旧轮次计数保留为历史证据，不再称旧关闭时序为确定性触发。

**响应保留额度（MC1.2 全量发现的必要收尾）**：F10 原 4 槽场景实测健康连接已执行完 turn，但其 716906 字节终态回复被通知占满的 Sink 拒绝。daemon 的两处出站 Sink 改为显式启用 `AReserveReplySlot`，仍只有原容量 N 的一个 core IChannel，保持 FIFO 和部分帧先写完的规则；普通通知最多占 N−1 槽，`TryEnqueueReply` 可使用剩余容量。同步/异步 turn、错误、shed 和控制回包走显式 reply 入口。默认构造器与入站 inbox 不启用该模式，旧容量语义不变；容量 1 时只接 reply，空队列不因此判慢端。

该机制不扩容、不阻塞生产者、不另建队列、不驱逐已排队帧。普通 `IsFull` 同时反映数据额度和物理容量，因此数据满时 reply 仍可入队。入队和出队的普通帧额度、字节记账以实例 mutex 配对，元数据不进入 wire。确定性门覆盖总容量、FIFO、最小/旧模式、并发数据生产者、同步回复及真实异步 done 的通知预填场景；原 F10 的 8×6×700KB、4 槽与健康连接时限不变。它只保证通知不能独占全部回包空间，不承诺任意并发 reply 都不满；请求接纳与响应槽绑定仍属 MC1.3，不能据此标整个异步控制面完成。

活动附着的真实 wire 门为 `TestDaemonTurnSurvivesOriginDisconnect` 与
`TestDaemonCancelAfterOriginDisconnect`：首 delta 已交付后关闭 A 的 TCP，
观察 reactor 确已摘除；B 在独立完成屏障关闭时 load/state，随后分别验证自然
完成回 Idle、显式取消回 Cancelled，provider 均只调用一次。恢复阻塞式 load、
在连接关闭时 RequestCancel 的两组负控均能令对应门红；失败也显式释放屏障，
经控制连接关停和有界 drain。该证据不证明同一 WS 流中控制已完成；后者的新门
当前仍准确失败，端到端接纳/回包预算和重试幂等保持未完成。

## 9.46 离场通知接口层与失败语义（MC5 引擎侧，2026-11-24；§9.45 后追加，只增不改旧节）

**边界**：本仓只拥有「何时该发 / 该发什么类别 / 失败怎么归类 / 设备注册态
怎么迁移」；真正投递（APNs / FCM / Web Push）由仓外 codelink/hub 通道实现，经
`IServerNotifyChannel` 注入。**仓内 fake 通道只作隔离测试，不构成真机或公网
送达证据**——该诚实边界与 §6e.6 MC5 纪律同一口径，任何「通知已送达」的结论
必须有设备侧证据。

**单源**：`code888.server.notify`（纯面，零 IO/线程，仅 `core.base`）：

- 类别 `TNotifyKind`＝`nkTurnDone` / `nkTurnFailed` / `nkApprovalPending`；
- 决策 `NotifyDecide`（只读台账 + 参数 + 注册态）→ `TNotifySkip`
  （`send`/`disabled`/`unregistered`/`denied`/`invalid-request`/`duplicate`/
  `coalesced`/`no-channel`，稳定名单源 `NotifySkipName`）；
- 记账 `NotifyNoteSent` / `NotifyNoteSkipped`；每会话台账 `TNotifyLedger`
  （`SentCount`/`SuppressedCount`/`LastTurnId`/`LastKind`/`LastSentMs`）；
- 台账表 `TNotifyLedgerTable`（固定 `kNotifyLedgerCap = 64` + LRU 淘汰 +
  `Evictions` 计数；**不是**全局单条台账——否则多会话会互踩去重窗口）；
- 失败归类 `NotifyClassify(渠道, HTTP 状态, 渠道错误码)` →
  `nfDelivered`/`nfRetryable`/`nfThrottled`/`nfTokenInvalid`/
  `nfPermissionDenied`/`nfPermanent`/`nfChannelError`，渠道差异只体现在
  「令牌永久失效」判定表（APNs `410`/`BadDeviceToken`；FCM
  `404`/`UNREGISTERED`/`400 INVALID_ARGUMENT`；Web Push `404`/`410`/
  `400 InvalidRegistration`）；
- 注册态 `TNotifyState`（`unknown`/`registered`/`tokenInvalid`/`denied`）与
  迁移 `NotifyApplyOutcome`：仅 `tokenInvalid`→`tokenInvalid`、
  `permissionDenied`→`denied` 改变状态；**可重试/限流/通道异常一律不动
  注册态**（临时抖动不得把设备永久摘除）；
- 退避 `NotifyRetryDelayMs`：1s 起翻倍、封顶 60s；429 的 `Retry-After`
  作**下限**（不得早于渠道明示重试）。

**不变量**（每条都有门，负控可精确回红）：

- **N1 通知永不承重**：跳过、渠道异常、失败均不得改变 turn 结果、会话状态
  或审批裁决。派发点在终态之后，`NotifyDispatch` 内 `try/except` 全吞。
- **N2 只报终态与待批准**：增量 delta 永不通知（不随帧放大）。
- **N3 去重键 = (session, turnId, kind)**：同一 turn 同一终态即使被重放/重连
  也只通知一次（turnId 优先取 operationId，跨重放稳定）。
- **N4 同会话同类在 `CoalesceMs`（缺省 60s，边界 `<`）内合并**。
- **N5 失败按渠道单源归类**；令牌失效即摘注册；权限被拒即停发等用户动作。

**服务面**：`TAgentServer.SetNotifyChannel(AChannel, AParams)`（nil＝卸载，
退化为 null 语义）、`NotifyStateSnapshot` / `NotifyLedgerFor(session)` /
`NotifyLedgerCount` / `NotifyLedgerEvictions`（只读观测，快照拷贝）。
`TServerNotifyNullChannel` 显式返回 `nfPermanent`，**绝不伪造成功**。

**门测**：`tests/server/test_notify.lpr` 13 门（决策/合并/状态门/记账/三渠道
分类/迁移/退避/词表/文本单行归一/null 通道/纯性/台账表 LRU）；
`tests/server/test_agent.lpr` 5 门（终态恰一次 + 重放不打扰、渠道异常不承重、
令牌失效停投、未装配零成本、断点待批准恰一次）。负控四组：撤 N3 去重、
反 LRU、撤 N5 迁移、撤 N1 吞异常——各自精确红后逐字节恢复（sha256 校验）。

**观测面（`code888/control/status` 的 `notify` 段，加性）**：`state`
（`unknown`/`registered`/`token-invalid`/`denied`，单源 `NotifyStateName`）、
`sessions`（台账条目数）、`sent`（全局已发总数）、`suppressed`（各跳过原因
之和）、`failed`（各投递失败之和）、`evictions`（LRU 淘汰数）、
`skips`（逐原因计数对象，键为 `NotifySkipName` 单源名，不含 `send`）、
`failures`（逐失败归类对象，键为 `NotifyFailureName` 单源名，不含
`delivered`/`none`）。`pending`/`pending_dropped`/`retry_exhausted`（有界重试队列的三个计数）。语义：这是**「为什么没收到通知」的唯一可查面**——
用户侧静默必有对应桶增长（`coalesced`/`disabled`/`unregistered`/`denied`/
`duplicate`/`invalid-request`/`no-channel`），而**投递失败走 `failures`
桶、绝不混进 `skips`**（跳过=决策不发，失败=发了没成功；口径混记会让观测
面说谎）。
聚合计数与每会话台账同一写点（`NotifyTableRecordSent/RecordSkip`），不存在
第二套计数。门测 `TestNotifyControlStatusObservability`（独立 server 实例，
绝对值断言 state/sessions/sent/suppressed/evictions/skips，并验证卸载渠道后
`state` 退化为 `unknown` 而非假装 `registered`）+ 纯面
`TestNotifyTableAggregates`。负控两组：干净移除整段 → 仅本门红（185/1）；
撤全局已发自增 → 纯面 14/1 且 RPC 门 185/1（数值承重）。

**自建 hub 的释放（H6 修复，2026-11-26）**：`TAgentServer.Create` 总是自建
私有 `TServerNotifyHub`（`FOwnNotifyHub=True`），但 `Destroy` 原先只释放
FDocStore/FApprovals/FBreakpoints —— 全文唯一 `FNotifyHub.Free` 在
`SetNotifyHub`（仅 daemon 注入共享 hub 时）。而 HTTP `/rpc` **每请求** new 一个
`TAgentServer` 且从不 `SetNotifyHub` ⇒ **每请求泄漏一个 hub**（内嵌 64 台账 +
32 pending 定长表，估算 ~12KB；1000 req/s ≈ 12MB/s 直至 OOM）。
修法：`Destroy` 里 `if FOwnNotifyHub then FNotifyHub.Free`（注入的共享 hub 归
daemon 段，不在此释放）。新增 hub 生命周期计数 `NotifyHubCreatedCount`/
`NotifyHubFreedCount`（生产零成本，两个 Int64 递增），门
`TestNotifyHubNotLeakedByDestroy`（创建/释放 8 个 server 断言计数平衡；
**红门实测 created=8 freed=0**）。负控撤掉释放语句即精确红。

**daemon 真装配端到端 + 测试注入缝（R-B97，2026-11-25）**：此前所有通知门
都直连 `TAgentServer`，**daemon 里 hub 是否真被建、真被注入两条连接路径、
tick 是否真在跑，从未被端到端证明**。新增**仅测试可见**的注入缝
`SetDaemonNotifyHubForTest(AHub)`：非 nil 时段入口**借用**该实例而非自建
（生产从不调用 → 行为零变化；nil 即还原）。借用标记 `GDaemonNotifyHubBorrowed`
**独立于 override 指针**——调用方可能在段收尾前把 override 置回 nil，靠比较
指针会误 free 调用方实例（本轮实测 double free 崩在门里，已修）。
门 `TestDaemonNotifyEndToEnd`（真 daemon over UDS + 注入记录型渠道）：
① 一次 turn 终态 → 渠道被调用（证明 daemon 域 hub 已装配并注入连接）；
② 制造可重试失败后**不发任何新请求**，等 tick 切片 → 重投成功（证明 tick 在
真 daemon 循环里工作）；③ `control/status.notify` 反映进程级记账
（`sent=1 failed=1 pending=0`）。负控：撤 poller 路 tick 注入 → 该门精确红
（`daemon tick drained the queued retry without a new request`）。

**多会话 × 多类别矩阵（R-B95/D 刀，2026-11-25；只加门不改产品逻辑）**：
单会话门无法证明「A 的窗口不影响 B」「A 的一个类别不影响 A 的另一类别」，
而多设备并发正是真实负载。新增两门（均走 `BeginSend` **真实决策**，不是
直接记账——直接记账会让门对窗口/去重逻辑不敏感，实测过一次属假绿）：
- `TestNotifyMatrixMultiSession`：A done@1000、B done@1100、A approval@1200
  各发一次；随后 A done@2000 / B done@2100 必须**各自按自己窗口**合并
  （`coalesced=2`、`sent` 不增、`suppressed=2`）；逐会话台账 `LastKind`/
  `SentCount`/`SuppressedCount` 互不干扰。
- `TestNotifyDeniedStopsFutureSends`：`permissionDenied` → `state=denied` →
  后续 `BeginSend` 返回 False 且 `Skip=nsDenied`，`FailedTotal` 不增
  （拒绝后不再尝试投递）。
负控：把决策退回「全局单条最后类别」（N3 与 N4 都退）→ 本门与既有
`coalesce per kind` 等 4 门同红（19/4）→ 逐字节恢复 → 复绿 23/0。

**到期重试由 tick 驱动（R-B95/B 刀，2026-11-25）**：泵原先只在
`NotifyDispatch` 入口执行——用户离场后不再有新 turn，**待重试永不投出**，
「有界重试」形同虚设。现泵下沉为 `TServerNotifyHub.PumpDue(ANowMs, AMaxBatch)`
（单源实现；Dispatch 在投递新通知前顺手泵一次，daemon 由 tick 驱动）：
- daemon 在 poller 路**空闲切片**（`ACCEPT_WAIT_SLICE_MS=200`，既有
  `ReactorFlushActivityPending` 同点）与回退路 50ms 节拍各驱一次
  `NotifyTickFromReactor`（`GDaemonNotifyHub` 为 nil 或 `PendingCount=0` 时
  **零开销**：不取锁、不分配）；
- 泵内投递在锁外（渠道可慢），逐条回流记账；单条异常记 `channel-error` 并
  回流重试计划，**绝不外抛**（跑在 accept 循环里，抛了会打断 accept）；
- 未装配渠道时保留 pending（待装配再投，不是丢弃）。
门：`TestNotifyTickDrainsWithoutNewTurn`（503 一次 → **不发任何新 turn**，
只 `NotifyTick(now+退避)` → 渠道第 2 次调用、`sent=1 failed=1 pending=0`；
再次空 tick 返回 0 且计数不变）。负控：让 `PumpDue` 空转 → 同门与
`retry delivers on next dispatch` 双红。
**顺带修掉的测试卫生问题**：进程级 hub 让待重试跨门存活，
`TestNotifyChannelFailureDoesNotAffectTurn` 曾把残留 pending 带进后续门
（token-invalid 门 `first attempt made` 1→2 假红）；该门已改为独立
server+hub（语义不变）。

**进程级 hub 与 daemon 装配（R-B95/A 刀，2026-11-25）**：台账/重试队列/
注册态此前挂在**每连接** `TAgentServer` 上——连接断开即丢，导致「跨重连不
重复打扰」「待重试不丢」不成立，且 `control/status.notify` 只能反映单连接。
现增 `TServerNotifyHub`（进程级，daemon 作用域，与 Gates/Approvals/
Breakpoints 同族）：hub **只做加锁封装**，判定/记账全部委派既有纯函数
（单源不复制；有等价性门钉住逐字段一致）。daemon 在段入口创建一次
（`GDaemonNotifyHub`）并注入两条连接路径（writer 路与 reactor 路各一处
`SetNotifyHub`），段收尾同 `Gates` 释放；测试与未注入路径仍自建私有 hub，
行为不变。`SetNotifyChannel` 保留为测试缝（写入所属 hub）。
门：`TestNotifyHubSharedAcrossServers`（两 server 注入同一 hub：A 的记账
B 读得到、两快照逐字段相同；未注入时私有 hub 必红）+ 纯面
`TestNotifyHubMatchesPureFunctions`（决策/跳过/失败/迁移与裸表逐字段等价）。
负控：撤共享注入 → 跨实例门精确红（`first connection notifies once`）。
**跨连接窗口合并（R-B96，2026-11-25 补验）**：A 刀曾把该项记为「未覆盖、成因
待查」——**实为门写错，不是产品缺陷**：当时两个 `TAgentServer` 只共享 hub 而
未共享 `IServerSessionRegistry`，第二个连接的 `session/load` 直接
`unknown session`，turn 根本没跑（探针实测 `PROBE2 msg=unknown session`，
所有 skip/failure 桶均为 0）。修正门为**真实 daemon 形状**（共享 registry +
共享 hub）后，跨连接合并一次通过：B 连接在 A 的窗口内跑第二 turn →
`Calls=1`、`coalesced=1`、`sent=1`，两端读到的统计一致。
负控：让 hub 决策用空台账（模拟每连接私有）→ 本门与 control/status 门
**双红**（189/2）→ 逐字节恢复 → 复绿 191/0。

**按类别合并窗口（R-B94，2026-11-25）**：N4 原实现只存「最后类别」一条记录，
A→B→A 交替时同类别窗口被 B 冲掉——多设备常见「完成→待批准→完成」会重复
打扰。现台账按类别各记 `KindSentMs[]`/`KindTurnId[]`：N3 去重（同回合同
类别）与 N4 窗口（同类间隔 < `CoalesceMs`）**均按类别独立判定**，且 N3 优先
于窗口（重放不重复打扰与时间无关）。门测 `TestNotifyCoalescePerKind`
（A@1s→B@2s→A@3s 必须合并、各自过窗放行、同回合同类远滞后仍 duplicate）。
负控：退回单条 `LastKind` → 该门精确红（`done within window of previous done`）。

**载荷（R-B92，2026-11-25）**：`TNotifyRequest` 增 `Title`/`Body`——此前窄口
只有 kind/session/turnId，仓外适配器**无法渲染用户可见通知**（接口不可用）。
构建规则单源 `NotifyBuildPayload(AKind, ASession, AText)`：标题按类别固定
短句（`NotifyTitleFor`：`code888: turn finished` / `turn failed` /
`approval needed`，受 `kNotifyTitleMax` 上限）；正文经 `NotifyTextLine` 做
**单行归一（换行/制表折叠、控制字符丢弃、连续空白折叠）+ `kNotifyBodyMax`
截断**，空/纯空白正文回退为 `session <id>`——渠道**永不出空通知**。派发点
按语义给文本：turn 完成 = assistant 文本，同步失败 = 异常消息，异步失败 =
错误消息，待批准 = 命中原因（缺失退回工具名）。`NotifyTextLine` 由此从
「仅门测可见」转为产品可见（不再死面）；重试队列存整条请求，重投时载荷
原样保留。门测 `TestNotifyBuildPayload`（三类别标题、单行归一、上限截断、
空文本回退、标题恒非空）+ `TestNotifyPayloadReachesChannel`（真 turn →
渠道收到标题与 assistant 正文等值、长度受限）。负控两组：不填载荷 → RPC
门红（`done title at channel`）；撤单行归一 → 纯面门红
（`body normalized to one line`）。

**有界重试（R-B91，2026-11-25）**：可重试失败（`retryable`/`throttled`/
`channel-error`）进**有界 pending 队列**（`kNotifyPendingCap=32`，满则丢最旧
并计 `pending_dropped`，不无界增长）；退避基数由 `TNotifyParams.RetryBaseMs`
注入（<=0 取 1s），429 的 `Retry-After` 仍是下限；同一请求幂等复用同一
条目，尝试至 `kNotifyRetryMaxAttempts=5` 后移除并计 `retry_exhausted`
（显式计数，不静默丢弃）。不可重试类（`token-invalid`/`denied`/
`permanent`）**不入队**——向死 token 重试只会放大噪声。重投由**派发泵**
承担：每次 `NotifyDispatch` 入口先取走到期条目（take 语义，≤32 条）逐条
投递并回流记账，泵内单条异常记 `channel-error` 并回流重试计划，全程仍受
N1（异常全吞、不承重）。`NotifyRetryDelayMs` 由此获得产品调用方（不再是
死面）。门测 `TestNotifyRetrySchedule`/`TestNotifyRetryBounds`（纯面）+
`TestNotifyRetryDeliversOnNextDispatch`（端到端：a 会话 503 → b 会话派发
泵重投成功 + b 自己照发；`sent=2 failed=1 pending=0`，并以
`pending` 键存在性断言防 `AsInt` 假绿）。负控两组：撤泵 → RPC 门红
（`pump delivered the retry plus new send`）；撤尝试上限 → 纯面门红
（`entry removed at exhaustion`）。

**失败归属（R-B90，2026-11-24）**：旧实现把「非 delivered」一律记
`nsUnregistered` 跳过，且渠道抛异常**完全无计数**——500/429/403/令牌失效
在观测面同形，渠道缺陷隐形。现按真实归类入 `failures` 桶
（`NotifyTableRecordFailure`，唯一写点；`nfDelivered`/`nfNone` 是 no-op），
异常路径记 `nfChannelError` 且记账自身异常也被吞（记账失败不得反过来打穿
turn）。门测 `TestNotifyFailureBucketsVisible`（429→`throttled`、
异常→`channel-error`、`suppressed` 保持 0、`unregistered` 保持 0）+
纯面 `TestNotifyFailureAccounting`。负控三组各精确红：退回错桶 → RPC 门红；
异常不记账 → 同门红（`channel exception is visible`）；撤失败入桶 →
纯面门红（`failed counted`）。

**未覆盖（诚实）**：`unhandled`/渠道实现内部异常仅防御位；`nfChannelError`
无确定性触发路径（须先有注入点）。真机/公网送达、权限弹窗、token 轮换与
APNs 环境（sandbox/prod）仍待 MC5 设备与 hub 联调，不得以本层门替代。

## 9.47 后台会话控制面（R01，2026-12-10；§9.46 后追加，只增不改旧节）

- **面**：`code888/bg/start{sessionId!, text!, root!}`→`BgJob`；`bg/list{}`→`BgJobList`；`bg/logs{jobId!, after?}`→`BgLogs`（`job` + `frames[{seq,frame}]` + `cursor`）；`bg/stop{jobId!}`→`BgJob`（幂等）；`bg/rm{jobId!}`→`NoResult`（仅终态，运行中 -32602）；`bg/respawn{jobId!}`→`BgJob`（同 session/root/prompt 新 id）。
- **宿主**：daemon 段 `TServerBgRegistry` 与连接服务器共享 `TServerSessionRegistry`/`TSessionGateTable`/approvals/breakpoints/config；每个 job 持独立 `TAgentServer`（`SetJsonRpcSinkFn` 收集原始帧），worker 走 `TThreadPool(1)`，读循环不阻塞。上限 10 live jobs。
- **状态**：`running|completed|failed|cancelled|interrupted`；`stop` 向会话 runtime `RequestCancel`；`rm` 只允许终态。
- **journal**：`$CODE888_HOME/bg/<jobId>.json`（0600，start/terminal 原子写）；daemon 重启把 `running` 读成 `interrupted`，`respawn` 可重跑。事件真相仍是会话 `events.jsonl`。
- **门测**：`scripts/check_bg.py`（真 daemon + 真 CLI：start/list/运行中 rm 拒绝/attach 到终态/logs/respawn/stop/rm、SIGKILL 后重启 journal interrupted、10-job cap、非法输入）；负控运行中 rm 与未知 job/缺 session 均点名红。HTTP 面未装配 bg registry，本版只走 UDS/TCP。
