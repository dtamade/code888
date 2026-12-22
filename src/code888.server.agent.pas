{ code888.server.agent — session 池 + code888/* 方法翻译（M12 S3）
 *
 * 每 session 独立 TRuntime（隔离优先，ARCH 二选一写死：不共享可变状态）。
 * 方法面：code888/session/create · code888/turn/run · code888/state/get。
 * 标准 LSP（initialize/shutdown/exit）在此处理；其余 → -32601。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.agent;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.intf,   { K74：IThreadPool（异步 turn 的 turn 池） }
  nextpas.core.json.types,
  nextpas.core.json.builder, { 接口签名需 IJsonBuilder（AppendSupersetRows），不下沉 }
  code888.server.rpc,
  code888.server.transport,
  code888.server.gate,
  code888.server.sessions,
  code888.server.bg.intf,
  code888.server.approval,
  code888.server.conn,
  code888.server.eventhub, { P2-161 W4：进程级会话事件环（接口签名需 TEventHub） }
  code888.server.activity, { MC3：每连接活动 inbox 类型（接口字段） }
  code888.server.notify,   { MC5：离场通知窄口/决策/失败语义（纯面 + 接口字段） }
  code888.runtime.activity, { MC3：IActivitySink 接口字段 }
  code888.server.ide,
  code888.server.commands,
  code888.server.agent.documents,
  code888.session.export,
  code888.version,
  code888.session.cursor,
  code888.hooks,
  code888.session,
  code888.config,
  code888.runtime,
  code888.runtime.jobs, { P2-8：TJobSnapshot/JobStateToStr 只读面（快照行文单源） }
  code888.runtime.turn,     { K74：TTurnMachine（异步 turn 的机器） }
  code888.server.breakpoint, { P3-bpui1：TBreakpointTable（会话域断点表） }
  code888.workspace.permission,
  code888.provider,
  code888.tools.mcp.store;
  { 接口仅留签名必需：实现体专用移实现段（exception/fs/json+value/
    text.conv/time/protocol/tools/provider.assemble），builder 留接口（签名需 IJsonBuilder） }

type
  { 池记录封装：字段仅本单元可见，外部经只读访问器读取，禁直写池实例 }
  TAgentEntry = record
  private
    FId: string;
    FOwner: IServerSessionOwner;
    FSess: TSession;
    FRt: TRuntime;
    FHooks: THookRegistry;
    FLoadedEvents: Integer;   { M12 S13: 本实例已从磁盘加载的事件数（reload 判定；
      W1 口径：必须为 SnapshotOf 全量（SnapshotOf.EventCount），禁传 TSession.EventCount
      内存窗口值（截窗 2000 会话会误判历史不完整而反复 reload） }
    function GetSession: TSession;
    function GetRuntime: TRuntime;
    function GetHooks: THookRegistry;
    function GetLoadedEvents: Int64;
  public
    property Id: string read FId;
    property Sess: TSession read GetSession;
    property Rt: TRuntime read GetRuntime;
    property Hooks: THookRegistry read GetHooks;
    property LoadedEvents: Int64 read GetLoadedEvents;
  end;
  { 池内实例不透明句柄：FEntries 下标，经私有访问器操作，禁外部直改 }
  TAgentEntryHandle = Integer;

  { K74：turn 终态回调（daemon 装，签名只带一个整数 ⇒ 可安全经指针传递）。
    异步路的 C7 延迟按整段时长在这里收口。 }
  TProcInt64 = procedure(ALatencyMs: Int64);

  { MC1.3：出站第三档——裸 JSON-RPC 回调（WS 事件驱动路径注入）。
    APayload 为已编码 JSON 文本（无 LSP 帧）；AUserData = TAgentServer
    实例（Pointer），写回方从 server.RpcSinkCtx 取连接出站端点。 }
  { MC1.3 第二次反哺：出站第三档回调——AReply=True 表示 RPC reply（WS 侧
    走 SendTextReplyFromWorker 保留槽语义），False=普通通知（可弃）。 }
  TJsonRpcSinkFn = procedure(const APayload: string; AReply: Boolean;
    const AUserData: Pointer);

  { MC3 增量可见：出站帧入队成功后的唤醒钩。reactor 装配路注入
    WakeAcceptPoller（否则流式推送帧要等下一次无关唤醒才被泵刷出，
    §6e.6「增量可见延迟」退化为回合末一次性到达——F10 同步响应同类
    缺陷的推送面补丁）。nil = 线程 writer/直写路（自有唤醒，无需钩）。 }
  TOutboundQueuedProc = procedure;

  { M12 S7: LSP 文档注册表（server 级；VSCode 窗口 = 进程 = D24 语义）。
    K5b：存储搬运至 agent.documents facet（TAgentDocStore）；此处类型别名
    保兼容，字段由 FDocStore 持有。 }
  TOpenDocument = code888.server.agent.documents.TAgentOpenDocument;

  { MC1.2: completion and every runtime segment hold this context strongly.
    Payload/operation survive the done callback until the final segment exits.
    Server is a delivery endpoint retained by its in-flight counter, never the
    session owner. Pointer avoids the FPC cross-section class forward issue. }
  TTurnCtx = class(TInterfacedObject)
  public
    Server: Pointer;
    { K74：端到端延迟起点。异步路下 turn 任务的帧在首段后就返回了，端到端
      延迟只能由收尾钩子按「此刻 − 起点」记账（这才是 C7 埋点的真实口径）。}
    StartTick: Int64;
    Rt: TRuntime;
    Operation: IServerSessionOperation;
    Payload: IServerSessionPayload;
    CancelTarget: IGateCancelTarget;
    Done, Registered, Retained, Handed: Boolean;
    SessId: string;
    { MC1.4 K2：客户端幂等键（''=不去重）；终态回调凭此录 operation_done。 }
    OperationId: string;
    Msg: TJsonRpcMessage;
    Injected: Integer;
    IdeInjected: Integer;
    { S1+S2：本 turn 票号（HandleTurnRun 占席取票；收尾钩子凭票归还）。 }
    Ticket: Int64;
    { S1：入口排队初位（收尾钩子凭此判尾位帧；-1=未排队）。 }
    QPos0: Int64;
    destructor Destroy; override;
  end;

{ M12 S10: 注入预算——单文件截断 + 次 turn 总预算（对照 tools 50KB；单源 CODE888_INJECT_*） }
const
  MAX_INJECT_BYTES_PER_FILE = CODE888_INJECT_MAX_PER_FILE;
  MAX_INJECT_BYTES_TOTAL = CODE888_INJECT_MAX_TOTAL;

{ M12 后置刀: 鉴权拒绝码（server error 区）}
const
  JSONRPC_UNAUTHORIZED = -32001;

{ 控制面方法前缀 }
const
  CONTROL_PREFIX = 'code888/control/';

{ FEntries 有界：满表新 session fail-closed 不增长，与 approval 表同值同哲学 }
const
  kAgentSessionMaxEntries = 4096;

type
  TAgentServer = class
  private
    FHome: string;
    FSessions: IServerSessionRegistry;
    FBgRegistry: IServerBgRegistry;
    FSharedSessions: Boolean;
    { C9 修复：**本连接所属 daemon 的**停机事件（accept 循环的 StopEv）。
      关停必须投递给「接下这条连接的那个 daemon」，不能走进程级全局
      ——全局在多段 daemon 生命周期（测试逐个起停）下会被后启动者覆盖、
      被前一段收尾清空，导致 shutdown 请求回得了响应却停不下 accept
      循环。装配时由 daemon 写入；nil 表示非 reactor 回退路径（沿用旧
      全局语义）。 }
    FStopEvent: IEvent;
    FWriteFn: TJsonRpcWriteFn;
    { MC1.3：出站第三档（WS 事件驱动路径）；见 SetJsonRpcSinkFn。 }
    FJsonRpcSinkFn: TJsonRpcSinkFn;
    { MC3：出站入队成功唤醒钩；见 SetOutboundHook。 }
    FOutboundHook: TOutboundQueuedProc;
    { MC3 高频 delta 合批：仅 reactor 路且出站有积压时攒批（见 PushActivity）。
      泵跟得上就逐帧直推——快路延迟零变化，已冻结的增量可见门不受影响。 }
    FActivityPending: TActivityEvents;
    FActivityPendingSession: string;
    FActivityPendingBytes: Integer;
    FActivityPendingSince: Int64;
    FActivityPushMerged: Int64;
    { 攒批跨线程：turn 线程追加（PushActivity），reactor poller 线程刷出
      （FlushActivityPushes 经 sweep/tick）——动态数组必须同锁。 }
    FActivityBatchMu: INativeMutex;
    { MC1.3：回投上下文（连接的 WS 帧会话）；见 SetRpcSinkCtx。 }
    FRpcSinkCtx: IInterface;
    FToolsEnabled: Boolean;
    FMcpStore: TMcpStore;
    FProviderOverride: TLLMProvider;
    { R-A5：daemon --provider <name> 注入的名字（空 = 旧 fake 兜底行为零变）。
      与 FProviderOverride 并存：实例注入优先（门测用），名字注入供 CLI
      装配；两者都空才 ResolveNamedProvider('fake')。 }
    FProviderName: string;
    FGates: TSessionGateTable;
    { M13×D-Deep7 刀 9: server 装配 config（不 owns；cli 移交生命周期内有效）——
      档位提取（PermissionProfileFromConfig）与白名单键装配用 }
    FConfig: TConfig;
    { M12 S14: 连接出站队列（daemon 异步回投）；nil = 直写 FWriteFn }
    FSink: IConnSink;
    { K74 异步 turn：泵面（K70 缝，completion 推送 + 续跑回投都往这投）与
      turn 池（续跑与工具执行回此池，承载真实并发上限）。两者皆 nil = 异步面
      缺席，turn 走原同步路径（行为不变）。由 daemon 装配时注入。 }
    FAsyncPump: ILLMPumpSubmit;
    FTurnPool: IThreadPool;
    { K4 门测缝（红门先行）：准入探针（nil=关闭，零开销）。 }
    FTurnAdmitProc: TGateCancelProc;
    FTurnAdmitData: Pointer;
    { MC2 门测缝：快照捕获中途探针（在 snapshot 已建、cursor 复验前回调；
      nil=关闭，零开销）。用于确定性复现发布屏障竞态。 }
    FSnapshotProbeProc: TGateCancelProc;
    FSnapshotProbeData: Pointer;
    { K74：turn 终态回调（daemon 装）。异步路的 C7 延迟按整段时长在这里收口。}
    FTurnDone: TProcInt64;
    { MC3：活动订阅（每连接独立有界 inbox；owner runtime 多订阅）。 }
    FActivityInbox: TActivityInbox;
    FActivityInboxRef: IActivitySink;
    FActivityPayload: IServerSessionPayload;
    FActivitySubId: Int64;
    { M12 S14: 在飞异步 turn 计数 + 等待（Destroy 等其归零，避免 turn 任务用已释放实例） }
    FInFlight: Integer;
    FInFlightMut: INativeMutex;
    FInFlightCond: ICondVar;
    { C5 缺陷 A：延迟释放三标志（FInFlightMut 守护）。FreeDeferred 只置
      FFreeRequested 绝不阻塞；真正释放由「在飞归零且已请求」的一方执行
      （FreeDeferred 观察到已归零则当场释放，否则由最后一个 RetainInFlight
      的对偶 ReleaseInFlight 释放）。FFreed 防双重释放。
      动机：reactor（单线程 epoll）不能因 Server 释放而阻塞——挂在 reactor
      上直接 Free 会等在飞 turn 跑完，把整个事件循环冻住。
      注：非 reactor 的回退路径（每连接任务）仍走直接 Free（在池 worker 上，
      阻塞可接受，历史行为不变）；两条路径不混用于同一连接。 }
    FFreeRequested: Boolean;
    FFreed: Boolean;
    { P9: FEntries 表锁——处理线程（create/cancel/state，gate 外）与池任务线程
      （turn，gate 内 ReloadEntry）并发访问同一实例的 FEntries：SetLength 扩容 vs
      遍历、Rt 替换 vs 读取均为数据竞争。锁内操作必须快速（Find/Rt 引用/Rt 方法
      调用），不持锁做长 IO。 }
    FTableMut: INativeMutex;
    { 只增不删不移位，Ent 索引稳定；有界 kAgentSessionMaxEntries=4096，满表 fail-closed 不增长 }
    FEntries: array of TAgentEntry;
    { K5b：文档存储（facet 持有；锁经 IAgentDocLock 回调供给 FTableMut） }
    FDocStore: TAgentDocStore;
    { Wave 4 刀 16：IDE 上下文（最近一次推送；server 级，与文档存储同锁；
      P2 刀 16 起经 BuildIdeInjectedText 消费注入 turn） }
    FIdeContext: TIdeContext;
    { M12 后置刀: 鉴权 token（空 = 不鉴权，仅测试/内部直连）+ 已鉴权标记。
      事件订阅过滤表（空 = 全收；非空 = 只收表内 kind，per-connection 私有）。 }
    FAuthToken: string;
    FAuthed: Boolean;
    { LR-20: transport trust marker. UDS/stdio can be marked local by the
      assembler; TCP/HTTP/WS stay False. Local-only policy (full-access /
      sandbox=none) checks this. }
    FLocalTransport: Boolean;
    { LR-42: bounded command_id -> result payload receipts (mutating RPCs). }
    FReceiptKeys: TStringArray;
    FReceiptVals: TStringArray;
    FReceiptNext: Integer;
    { LR-23: per-connection inbound token bucket. Requests only; the
      shutdown control path is exempt so overload cannot block draining. }
    FRateMu: INativeMutex;
    FRateTokens: Int64;
    FRateLastMs: Int64;
    FRatePerSec: Int64;
    FRateBurst: Int64;
    FSubKinds: TStringArray;
    { M14 R2: 跟随会话过滤表（空 = 全会话；非空 = 只收表内 sessionId，per-connection 私有）。 }
    FSubSessionIds: TStringArray;
    { M14-L5-⑤：本地去重统计租户（link 配置透传；空 = 本地聚合键 ''，
      与 relay.stats 回退语义同源；只影响统计/审计键，不做准入）。 }
    FTenant: string;
    { S2 审批仲裁表（daemon 作用域共享，各连接共用；nil 参即自持私有，
      所有权随 FOwnApprovals；首决恒定，详见 approval 单元）。 }
    FApprovals: TApprovalRegistry;
    FOwnApprovals: Boolean;
    { P3-bpui1 断点表（daemon 作用域共享，各连接共用；nil 参即自持私有，
      所有权随 FOwnBreakpoints；会话域内存真源，独立于审批仲裁表；
      进程内存，重启清空）。 }
    FBreakpoints: TBreakpointTable;
    FOwnBreakpoints: Boolean;
    { P3-bpui2 逐次命中等待上限（ms；缺省 kBreakpointWaitDefaultMs；
      SetBreakpointWaitMs 为门测缝，生产不动）。 }
    FBreakpointWaitMs: Int64;
    { MC5 离场通知（引擎侧）：渠道由装配点注入（仓外 codelink/hub 适配器），
      未装配即 null ⇒ 决策一律 nsNoChannel 跳过，零成本零行为变化。
      FNotifyState/FNotifyLedgers 由 FNotifyMu 守护（turn 池线程与断点确认
      线程都会到达）；N1 纪律：派发在终态之后、异常全吞，绝不承重。 }
    FNotifyHub: TServerNotifyHub;
    { True=本 server 自建（单测/旧路径）；False=daemon 注入的进程级 hub
      （不 owns，生命周期归 daemon 段）。 }
    FOwnNotifyHub: Boolean;
    { 订阅表专用递归锁：事件过滤在池线程（turn hook）执行，subscribe/
      unsubscribe 在连接线程执行；hook 回调本身可发生在 FTableMut 持锁
      上下文（BindEntry/ReloadEntry 锁内 BindSession），故不能共用表锁
      （非递归 → 重入死锁）。 }
    FSubMut: INativeMutex;
    { P2-161 W4：进程级会话事件环（daemon 段共享；nil = 无 hub，事件流
      退化为仅快照）。不 owns，生命周期归 daemon accept 段。 }
    FEventHub: TEventHub;
    { P0-2 窄临界区耗时计数（FTableMut 守护；锁内累加，读端快照） }
    FCreateSlowPaths: Integer;
    FCreateContentionHits: Integer;
    FCreateIoMsTotal: Int64;
    FCreateLockMsTotal: Int64;
    FReloadCount: Integer;
    FReloadIoMsTotal: Int64;
    FReloadLockMsTotal: Int64;
    function HasSubKind(const AKind: string): Boolean;
    function HasSubSession(const ASessId: string): Boolean;
    function FindDocUnlocked(const AUri: string): Integer;
    function FindDoc(const AUri: string): Integer;
    function GetOpenDocText(const AUri: string; out AText: string): Boolean;
    procedure RegisterDocument(const AUri, AText: string);
    procedure UpdateDocument(const AUri, AText: string);
    procedure RemoveDocument(const AUri: string);
    function FindUnlocked(const AId: string): TAgentEntryHandle;
    function Find(const AId: string): TAgentEntryHandle;
    function Sessions: IServerSessionRegistry;
    function LeaseOwner(const AEntry: TAgentEntryHandle): IServerSessionOwner;
    function LeaseEntry(const AOwner: IServerSessionOwner): TAgentEntryHandle;
    function EntrySession(const AEntry: TAgentEntryHandle): TSession;
    function EntryRuntime(const AEntry: TAgentEntryHandle): TRuntime;
    function BuildPayload(const AId, ARoot: string;
      AExplicitIdentity: Boolean): IServerSessionPayload;
    { 满表返 -1（table-full sentinel，不增长；调用方必须守卫，禁索引 FEntries[Ent]）。 }
    function ReceiptLookup(const AKey: string; out AVal: string): Boolean;
    procedure ReceiptStore(const AKey, AVal: string);
    { LR-23：每连接入站令牌桶（0 = 关闭）。 }
    function InboundRateAllowed: Boolean;
    function CreateOrGet(const AId, ARoot: string;
      AExplicitIdentity: Boolean = False): TAgentEntryHandle;
    function EnsureProvider: TLLMProvider;
    procedure ApplyEntryToolsLocal(var AEntry: TAgentEntry);
    procedure BindLocal(var AEntry: TAgentEntry;
      AExplicitIdentity: Boolean = False);
    procedure FreeLocal(var AEntry: TAgentEntry);
    procedure ReloadEntry(const AEntry: TAgentEntryHandle;
      AExplicitIdentity: Boolean = False;
      const AOperation: IServerSessionOperation = nil);
    { S-identity: 显式身份比对/记录/装配（对齐 cli 刀 7 + grok resume 显式校验）。
      无显式 → True（BindEntry 已自动固化 config 派生值）。
      有显式 → 有记录则比对（omit 维跟记录；drift 填 ADetail，False；
      拒收不写记录），通过后部分更新记录 + 显式维真实装配。
      必须在 FGates 内调用（与 ReloadEntry/turn 串行）。 }
    function ApplyExplicitIdentity(const AEntry: TAgentEntryHandle;
      const ASessId, AProfile, ASandbox: string;
      out ADetail: string): Boolean;
    { Handle 分派子过程：各分支限单一职责，Handle 仅做种类/鉴权/分派 }
    function GetParams(const AMsg: TJsonRpcMessage;
      out TmpDoc: IJsonDocument): TJsonValue;
    function HandleNotification(const AMsg: TJsonRpcMessage;
      var AStop: Boolean): Boolean;
    function HandleInitialize(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
    function HandleAuth(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    { Loopback freeze (P01): pre-auth hello (version single-source schema;
      always answers truthfully, never fails on mismatch). }
    function HandleHello(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    function HandleEventSub(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    function HandleControl(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      var AStop: Boolean): Boolean;
    function HandleDocuments(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
    { Wave 4 刀 16：扩展面三方法（commands 三源合并 + IDE 上下文收/查） }
    function HandleCommandsList(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    function HandleIdeContext(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    function HandleIdeContextGet(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
    { Wave 4 刀 18：脱敏导出（sessionId! + sanitize?=true + destination?=file；
      link 走三态门，server 侧三态只读 env，见 session.export） }
    function HandleSessionExport(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    { L2-4：daemon 生效档位查询（无参；daemon 自身 config 生效上下文经
      ExportPermRows 行协议回 `{"rules":...}`；只读，follower 放行） }
    function HandlePermissionRules(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
    function HandleSessionCreate(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    function HandleSessionLoad(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    { R01：code888/bg/* 后台会话控制面（daemon registry）。 }
    function HandleBg(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    function HandleSessionScoped(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue): Boolean;
    { M12 S8: files 注入拼装（开文档/磁盘回退 + 双预算截断；零注入零拷贝） }
    function BuildInjectedText(const P: TJsonValue;
      const Ent: TAgentEntryHandle; const BaseText: string;
      out Injected: Integer): string;
    { P2（surpass-final §5 刀 16）：IDE 上下文注入（最近一次推送快照，server 级；
      空上下文零拷贝；与文档存储同锁；选择区+标签页行协议，条目 capped） }
    function BuildIdeInjectedText(const BaseText: string;
      out IdeInjected: Integer): string;
    function HandleTurnRun(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    function HandleTurnCancel(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const Ent: TAgentEntryHandle): Boolean;
    function HandleSessionBind(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    function HandleSessionUnbind(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const SessId: string; const Ent: TAgentEntryHandle): Boolean;
    { S2 双端审批仲裁（先到为准，后到明确码；跟随端可决，bind/unbind 外
      唯一写面；key=`MakeApprovalKey(tool,input)`，session 域隔离）。 }
    function HandleApprovalDecide(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    { P3-bpui1 断点管理三方法（set/clear/list；key 服务端
      BreakpointServerKeyOf 单源生成（input 缺席/空即名键）；会话域内存
      真源 FBreakpoints；跟随端同权）。 }
    function HandleBreakpointSet(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    { P2-8 jobs 只读面（list：会话域在表快照只读；跟随端同权；
      状态串与 runtime JobStateToStr 同源 'running/done/failed/cancelled'）。 }
    function HandleJobsList(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    { R-B41：本会话 always 授权驾驶舱（远端 `/permissions`）。
      list → `{"grants":[...]}`；clear index（0=全清）→ `{"removed":n}`。
      两者读写 Ent 的会话审批表，与本地桥同语义。 }
    function HandlePermissionAlwaysList(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    function HandlePermissionAlwaysClear(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    function HandleBreakpointClear(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    function HandleBreakpointList(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    { P3-bpui2 逐次命中裁决（不过 gate：turn 持门等待中，他端可决；
      两端同权，与审批双端同形）。 }
    function HandleBreakpointDecide(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    { P3-bpui1 断点重装（BindLocal 尾调用：表快照→新 Rt.SetBreakpoints；
      缺席即空 registry）。 }
    procedure ReinstallBreakpoints(const ASessId: string;
      ARt: TRuntime);
    { P3-bpui1 忙态只读判定（HoldMs 只读不占席；FGates=nil 恒不忙）。 }
    function BreakpointBusy(const ASessId: string): Boolean;
    { P2-161 W4：state 快照 JSON 单源（state/get 与 event/stream 首帧/reset 共用）。 }
    function BuildStateSnapshotJson(const SessId: string;
      const Ent: TAgentEntryHandle): string;
    { MC2：快照+边界 cursor 一致性捕获（seqlock：建快照前后 cursor 相等才
      接受；不等则重试，持续竞态退回 C0 并标 exact=false——宁重不丢）。 }
    function CaptureSnapshotWithCursor(const SessId: string;
      const Ent: TAgentEntryHandle; out ASnapshot: string;
      out AExact: Boolean): Int64;
    function HandleStateGet(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const SessId: string; const Ent: TAgentEntryHandle): Boolean;
    { MC3：活动视图拉取面（snapshot/stream；内存活动状态，非持久事实）。 }
    function ActivityJsonOf(const Ent: TAgentEntryHandle): string;
    function HandleActivityGet(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const SessId: string; const Ent: TAgentEntryHandle): Boolean;
    { MC3：活动事件主动推送（ack 后启用；快路逐帧，拥塞时合批）。
      慢端由 inbox 兜底；合批见 PushActivity/FlushActivityPushes。 }
    procedure PushActivity(const ASessionId: string;
      const AEvents: TActivityEvents);
    { MC3 合批内部件：真正编码+入队；攒批与刷出分离。 }
    procedure DoPushActivity(const ASessionId: string;
      const AEvents: TActivityEvents);
    procedure FlushActivityPending;
    function HandleActivityStream(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
    { P2-161 W4：事件流单帧（cursor 拉取；首帧/reset 附快照）。 }
    function HandleEventStream(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
      const P: TJsonValue; const SessId: string;
      const Ent: TAgentEntryHandle): Boolean;
  public
    { S1 测试缝（尾位帧现算现推；生产调用方为收尾钩子与同步归还点）。 }
    procedure EmitQueueTail(const ASessId: string);
    function LoadedEventsOf(const ASessId: string): Int64;
    procedure SnapshotSessions(out SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
      out SnapCnt: Integer);
    procedure MergeDiskSessions(const AHome: string;
      var SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
      var SnapCnt: Integer);
    { L2-3：磁盘归属 key 查找（任一 workspace-key 下 SessionExists 即命中，
      纯读零持柄；非法 id/空 home/目录缺席一律返空，不抛）。 }
    function FindDiskWorkspaceKey(const AId: string): string;
    function SessionIdInSnap(const SnapIds: TStringArray;
      const SnapCnt: Integer; const AId: string): Boolean;
    function SessionHasHandle(const AId: string): Boolean;
    { L3/T1：排队三信号快照（只读不阻塞；Depth/Peak 经门表读 + signals 纯算）。
      AConsumed=已消费数（快照 EventCount/LoadedEvents）；缺席/无门即 idle 缺省
      （position=-1, waitMs=0, canCancel=True）。恒 True（缺省亦回显，不断言失败）。 }
    function QueueFieldsFor(const ASessId: string; AConsumed: Int64;
      out APosition, AWaitMs, AOrder: Int64; out ACanCancel: Boolean): Boolean;
    { L3/T1：排队推进事件（queue-changed；节流由调用方保证位变化才调；
      仍只回本连接，S12 不变）。 }
    procedure EmitQueueChanged(const ASessId: string;
      APosition, AWaitMs, AOrder: Int64; ACanCancel: Boolean);
    { L3/T3：取消归因 owner（follower/leader；不上 wire 的审计留痕复用）。 }
    function CancelOwner: string;
    { L3/T7：列表首条单源（内存首 user → 磁盘末 user → Title → id 回退由调用方；
      本函数只定三源优先级，不截断；截断归 BuildSupersetRow 80ch）。 }
    function ListFirstText(const AFirstUser, ALastUser, ATitle: string): string;
    procedure AppendSupersetRows(const B: IJsonBuilder;
      const SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
      const SnapCnt: Integer; const LNow: Int64);
  public
    { AWriteFn = 事件推送写端；nil = 不推送。
      AGates = 跨连接 session 门闩表（M12 S13 同 session 串行）；nil = 不互斥。
      ASink = 连接出站队列（M12 S14 daemon 异步回投；设置后事件/异步响应入队）；
      nil = 直写 AWriteFn（cli stdio / 测试）。
      ACfg = server 装配 config（nil=无；档位/白名单键提取用，不 owns）。
      AApprovalReg = 跨连接审批仲裁表（S2 先到为准；nil=自持私有，daemon 传共享例）。 }
    constructor Create(const AHome: string; const AWriteFn: TJsonRpcWriteFn = nil;
      const AGates: TSessionGateTable = nil; const ASink: IConnSink = nil;
      const AAuthToken: string = ''; const ACfg: TConfig = nil;
      const AApprovalReg: TApprovalRegistry = nil;
      const ABreakpointTable: TBreakpointTable = nil;
      const ASessions: IServerSessionRegistry = nil);
    destructor Destroy; override;
    { C9 修复：装配方（daemon）写入本连接所属 daemon 的停机事件；
      code888/control/shutdown 优先用它停**本** daemon 的 accept 循环。 }
    property StopEvent: IEvent read FStopEvent write FStopEvent;
    { R905：传输层鉴权已通过（HTTP bearer / query token 等）——把消息层
      鉴权门置为已放行。**只有已完成自身鉴权**的传输装配方可调用（HTTP 三
      入口在各自门后调用）；裸 socket 路径不得调用，仍走 code888/auth。
      动机：/rpc 每请求新建实例，bearer 只过传输门时消息层仍回 -32001，
      导致除 hello/auth 外无方法可用（实测）。 }
    procedure MarkTransportAuthed;
    { LR-20: UDS/stdio 为本地信任传输；TCP/HTTP/WS 不调用。 }
    procedure MarkLocalTransport;
    { M14 R2: 跟随标记（置过 sessionIds 过滤即跟随连接，只读，不得 cancel）。 }
    function IsFollower: Boolean;
    { M12 S14: 异步 turn——在当前（池任务）线程执行 Handle 并响应入 FSink。
      daemon 读到 turn/run 时提交池任务调本方法（读循环不阻塞）。 }
    { AAsyncTurn=True ⇒ 本次 turn 交给了可挂起机器，调用方**不要**把 C7 延迟
      记在这条帧上（端到端口径由机器终态回调记）。}
    procedure RunTurnAsync(const AMsg: TJsonRpcMessage; out AAsyncTurn: Boolean);
    { M12 S7: 文档注册表（D24 VSCode 查询）}
    function DocumentCount: Integer;
    { M12 S5: 工具装配开关（默认关；开 → 经 Rt.Assembly.EnablePhase3Tools 装配 + 默认权限）}
    procedure SetToolsEnabled(const AValue: Boolean);
    { W2-T1 per-session MCP store (nil=default store) }
    procedure SetMcpStore(AStore: TMcpStore);
    { M14-L5-⑤：本地去重统计租户（Trim 后空仍为 ''；只收 link 配置透传，
      不解析票据；统计/审计键用，不做准入）。 }
    procedure SetStatTenant(const AValue: string);
    function StatTenant: string;
    { P2-161 W4：装配进程级事件环（daemon 段共享；nil = 关闭事件流共享，
      事件流退化为仅快照）。不 owns。 }
    procedure SetEventHub(AHub: TEventHub);
    { R01：daemon 段共享的后台会话注册表（nil = 本连接不支持 code888/bg/*）。 }
    procedure SetBgRegistry(const ARegistry: IServerBgRegistry);
    { S1：出站槽位切换（daemon 握手后同实例切异步；会话句柄沿用，无悬空）。
      接口赋值原子；调用方保证切换时无在飞读写（测试直调串行）。 }
    procedure SetSink(const ASink: IConnSink);
    { MC3：出站入队成功后的唤醒钩（reactor 路注入；nil=不唤醒）。 }
    procedure SetOutboundHook(AProc: TOutboundQueuedProc);
    { MC3 合批兜底：reactor tick 调用；超窗或出站已空即刷攒下的事件。 }
    function FlushActivityPushes: Boolean;
    { MC3 合批读数：累计合并进单帧的事件数（诊断锚点）。 }
    function ActivityPushMerged: Int64;
    { MC1.3：出站第三档——裸 JSON-RPC 回调（WS 事件驱动路径注入）；
      APayload 为已编码 JSON 文本，无 LSP 帧。写回点三档单源：
      FSink → FJsonRpcSinkFn → FWriteFn。nil=未装（既有语义）。 }
    procedure SetJsonRpcSinkFn(const AFn: TJsonRpcSinkFn);
    { MC1.3：回投上下文（IInterface 引用，原子赋值）。WS sink 装配时
      放连接的帧会话；daemon 的写回函数经它取本连接出站端点。
      连接关闭时由装配方置 nil。 }
    procedure SetRpcSinkCtx(const ACtx: IInterface);
    function RpcSinkCtx: IInterface;
    { MC1.3：出站三档单源（线程安全；FJsonRpcSinkFn 由 WS sink 保证）。
      AJson 为裸 JSON 文本（无 LSP 帧）；AReply=True 走 reply 语义
      （有界保留槽），False 走通知语义。 }
    procedure EmitRpcText(const AJson: string; AReply: Boolean);
    { K74：装配异步面（泵面 + turn 池）。传 nil 泵面 = 关闭异步，turn 走原
      同步路径。daemon 在建 Server 后立刻注入。 }
    procedure SetAsyncPump(const APump: ILLMPumpSubmit; const APool: IThreadPool);
    { K4 门测缝（红门先行）：准入探针——取票后、dedup/TryBegin 前回调（W0 窗）。
      nil=关闭，零开销；红门经它确定性复现 pre-start 取消窗。 }
    procedure SetTurnAdmitProbe(AProc: TGateCancelProc; AData: Pointer);
    { MC2 门测缝：快照捕获中途探针（screen=发布屏障 before/during/after）。
      nil=关闭，零开销。 }
    procedure SetSnapshotProbe(AProc: TGateCancelProc; AData: Pointer);
    procedure SetTurnDoneHook(AProc: TProcInt64);
    { K74：续跑段包裹——把 hook 事件的进程级路由装回本连接。续跑跑在别的池
      线程上（不经 RunTurnAsync），不装则续跑段里的 tool hook 路由到别的连接
      或直接丢。
      实现刻意是**普通过程**而非方法：签名里 AOwner 已经带了宿主实例，
      方法指针没有额外好处，而 FPC 在这条链上对方法指针形参的处理不稳
      （内联时直接 Internal error 200408162，拆出独立方法后才编过）。}
    { K74：起异步 turn（见实现段注释的三种返回语义）。
      ABind = L3/T3 跨端打断绑定（PCancelBind；交出去则移交终态回调，
      否则调用方自释；nil=不登记）。 }
    function StartTurnMachine(const AMsg: TJsonRpcMessage;
      const Ent: TAgentEntryHandle; const SessId, AText: string;
      const AInjected, AIdeInjected: Integer; out AErrMsg: string;
      out ALifetime: IInterface;
      ABind: Pointer = nil; ATicket: Int64 = -1;
      AQPos0: Int64 = -1;
      const AOperation: IServerSessionOperation = nil;
      const AOperationId: string = ''): Boolean;
    { MC1.4 K2：操作幂等只读判定（gate/执行前，与 R3 replay 同形）。
      True=命中短路（响应已构好）；False=未命中，AOperationId 带解析键。 }
    function TryDedupOperation(const AMsg: TJsonRpcMessage;
      const P: TJsonValue; const Ent: TAgentEntryHandle; const SessId: string;
      out AOperationId: string;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
    { MC1.4 K2b：在飞附着（owner admitted 表命中→挂附件+operation-attached
      通知；True=已附着，响应由终态 notify 后投，调用方留 HasResponse=False）。 }
    function TryAttachInFlight(const AMsg: TJsonRpcMessage;
      const Ent: TAgentEntryHandle; const SessId, AOperationId: string): Boolean;
    { M12 S5: provider 注入（测试）；nil = fake 兜底 }
    procedure SetProviderOverride(const AProvider: TLLMProvider);
    { R-A5：daemon --provider <name> 名字注入（生产）。空名 = 关闭注入，
      退回 fake 兜底；名字经 ResolveNamedProvider 解析，坏名 fail-closed
      由装配点抛错（与 analyze --provider 同语义）。 }
    procedure SetProviderName(const AName: string);
    { P3-bpui2 门测缝（在飞命中等待上限 ms；缺省 kBreakpointWaitDefaultMs；
      超时即暂停 fail-closed，迟到 decide 见 expired）。 }
    { MC5：装配通知渠道（nil = 卸载，退化为 null 语义）。渠道在场即视为
      「已注册设备」（注册生命周期在仓外通道侧）；参数 Enabled 为总闸。 }
    procedure SetNotifyChannel(AChannel: IServerNotifyChannel;
      const AParams: TNotifyParams);
    { MC5 A 刀：注入进程级 hub（daemon 作用域，跨连接共享台账/重试队列）。
      不 owns；nil 忽略。未注入时 server 自建私有 hub（单测/旧路径不变）。 }
    procedure SetNotifyHub(AHub: TServerNotifyHub);
    { 只读观测面（门测/状态面用；快照拷贝，不暴露内部锁）。 }
    function NotifyStateSnapshot: TNotifyState;
    function NotifyLedgerFor(const ASession: string): TNotifyLedger;
    function NotifyLedgerCount: Integer;
    function NotifyLedgerEvictions: Int64;
    { MC5 B 刀：到期重试泵的 **tick 入口**（daemon 200ms 切片驱动；单测直驱）。
      返回本轮成功投出条数。无待重试时零开销；永不抛（N1）。 }
    function NotifyTick(ANowMs: Int64): Integer;
    { 观测快照（`code888/control/status` 的 notify 段单源）。 }
    function NotifyStatsSnapshot: TNotifyStats;
    function NotifyStateSnapshotNamed: string;
    procedure SetBreakpointWaitMs(AMs: Int64);
    { P3-bpui2 在飞命中只读（门测轮询：turn 命中阻塞中即 True）。 }
    { MC5 离场通知派发（终态/待批准后调用；永不抛、永不承重）。
      turnId 为空即视为非法请求（决策层跳过），不构造兜底文本。 }
    procedure NotifyDispatch(AKind: TNotifyKind;
      const ASessId, ATurnId, AText: string);
    { 到期重试泵（单源；Dispatch 与 tick 共用）。 }
    procedure NotifyPumpOnce(AHub: TServerNotifyHub; ANowMs: Int64);
    function BreakpointHitPending(const ASessId, AId: string): Boolean;
    { M13×D-Deep7 刀 9: 生效档位（config 提取；nil → ppUnspecified；坏值 →
      ppReadOnly fail-closed——诊断/门测锚点，装配点同源单点提取） }
    function PermissionProfile: TPermissionProfile;
    procedure EmitEvent(const ASessId, AKind, APayload: string;
      APublish: Boolean = True);
    { R-B84：会话持久事件镜像缝（TSession.EventObserver 的落地）。
      与 hook 通道共用同一投递面（EmitEvent = EventHub 环 + 连接推送），
      但来源不同：hook 只覆盖 9 种（session_start/tool_use/…），持久轨覆盖
      message_appended / session_state / user_message_* / turn_finished 等
      对话内容——两套 kind 名不重叠，故不产生重复帧。 }
    procedure NotifySessionEvent(const ASessId, AKind, APayload: string);
    { P0-2 窄临界区可观测（快照读；FTableMut 短持） }
    function CreateSlowPaths: Integer;
    function CreateContentionHits: Integer;
    function CreateIoMsTotal: Int64;
    function CreateLockMsTotal: Int64;
    function ReloadCount: Integer;
    function ReloadIoMsTotal: Int64;
    function ReloadLockMsTotal: Int64;
    procedure HandleHook(const ACtx: THookContext);
    procedure Handle(const AMsg: TJsonRpcMessage;
      var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean);
    { C5 缺陷 A：在飞护栏（帧/turn 任务进入 +1、退出 -1；reactor 的
      FreeDeferred 据此决定「当场释放」还是「交给最后一个退出者释放」）。
      调用方：drain 任务整段持有；RunTurnAsync 自带（见其实现）。 }
    procedure RetainInFlight;
    procedure ReleaseInFlight;
    { C11：只读在飞数（摘除孤儿记账用：Detach 时在飞 >0 说明迟到帧必到，
      关 Sink 后它们进 DropClosed 而非沉默孤儿）。 }
    function InFlightCount: Integer;
    { F1：只读出站 Sink（等位队列持有：迟到 shed 错帧入原连接 Sink）。
      接口引用，线程安全。 }
    function OutSink: IConnSink;
    { C5 缺陷 A：非阻塞释放。reactor 摘除连接时调用——置释放请求，
      若当前无在飞则当场 Free，否则由最后一个 ReleaseInFlight 释放。
      全程不等待，绝不阻塞 reactor。 }
    procedure FreeDeferred;
  end;


{ 适配 TJsonRpcHandler（AUserData = TAgentServer） }
procedure AgentHandlerProc(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);

{ M12 S4: hook 回调为全局过程指针（Pascal 无闭包）。
  M12 S12: 改 threadvar——多连接并发下每 worker 线程独立通知器实例，
  多实例/多服务器/多连接互不串扰（S4 注释语义自动每线程成立）。 }
threadvar
  GAgentNotifier: TAgentServer;
  { P3-bpui2：本线程在跑 turn 的会话（同步路由 HandleTurnRun 置/复；
    异步路由 TurnSegmentEnter 按段重装；断点确认回调据此定位会话域
    pending；空=不在 turn 内，断点命中 fail-closed 暂停）。 }
  GBreakpointSess: string;
  { MC1.4 K2b：本线程本次 Handle 是否以「在飞附着」短路。附着与异步机器
    移交都留 HasResp=False，但附着**没有机器终态钩子**——DaemonTurnDone
    永不触发，若按异步分流则 scTurn 席位泄漏（E-T5 恰一次配平破）。
    RunTurnAsync 入口清零、Handle 后读取：附着按同步口径记账（finally
    归还席位+TurnStatDone），池任务分类每线程每任务独立。 }
  GOperationAttached: Boolean;

procedure AgentHookCallback(const ACtx: THookContext);
procedure AgentSessionEventRoute(const AId, AKind, APayload: string);

{ C5 缺陷 A：TAgentServer 析构累计（门测锚点——验证延迟释放「不阻塞 +
  最终确实释放」；Destroy 内自增，观测读）。 }
function AgentServerFreedCount: Int64;
{ F8：执行期异常兜底计数（-32603；与 shed 分家，agent 自记，daemon 快照读） }
procedure AgentStatInternalError;
function AgentInternalErrorCount: Int64;

{ M12 S5: 默认审批——只读工具自动放行（非交互 server 语义；
  F-F always 通道：server 无 always 键，恒 False） }
function DefaultServerConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;

{ P3-bpui2 逐次命中确认（装配点见 ApplyEntryToolsLocal，经 threadvar
  定位 server + 会话；`__breakpoint__:` 前缀分流断点命中，其余委托默认；
  无 server/会话即暂停 fail-closed）。 }
function ServerBreakpointConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;

{ LR-25 test seam: bind the confirm globals to a server/session so the shipped
  DefaultServerConfirm can be driven against a real TApprovalRegistry. }
procedure SetConfirmTestContext(AServer: TAgentServer; const ASessId: string);
function ApprovalRegistryForTest(AServer: TAgentServer): TApprovalRegistry;

{ P3-bpui2 逐次命中等待上限/切片（单源；门测经 SetBreakpointWaitMs 覆盖）。 }
const
  kBreakpointWaitDefaultMs = 30000;
  kBreakpointWaitSliceMs = 10;
  kBreakpointHitEventKind = 'breakpoint-hit';

{ P2-74 resume 缺席三分码单源（P2-70/71/72 breakpoint 码值单源先例：
  `absent/forbidden/readonly` 手写字面改词须多改；此处叶常量唯一文本环，
  `ResumeAbsentDataCode` 同词消费，门测同词钉住）。 }
const
  kResumeAbsentCode = 'absent';
  kResumeForbiddenCode = 'forbidden';
  kResumeReadonlyCode = 'readonly';

{ R710 未知会话文案单源（本单元四处 `'unknown session: '+SessId` 手写，
  改词须四改；此处叶常量唯一文本环 + 纯函数，四腿同词消费，门测同词钉住）。 }
const
  kServerUnknownSessionPrefix = 'unknown session: ';
function ServerUnknownSessionText(const ASessId: string): string;
{ R713 满表文案单源（本单元 `'session table full (fail-closed)'` 三处手写，
  改词须三改；此处叶常量唯一文本环 + 纯函数，三腿同词消费，门测同词钉住）。 }
const
  kServerSessionTableFullText = 'session table full (fail-closed)';
function ServerSessionTableFullText: string;
{ R714 缺 sessionId 文案单源（本单元两处手写 → 叶常量 + 纯函数，两腿同词
  消费，门测同词钉住）。R822：文本环上移协议核，本常量转别名（唯一文本环
  = server.rpc.SESSION_ID_REQUIRED_TEXT，TCP/UDS 预取腿同词消费）。 }
const
  kServerSessionIdRequiredText = code888.server.rpc.SESSION_ID_REQUIRED_TEXT;
function ServerSessionIdRequiredText: string;

{ M12 S10: 注入单文件截断（32 KB 上限 + 截断标记） }
function TruncateInjectText(const AText: string): string;

{ M12 后置刀: 常量时间字符串比较（防 timing side-channel；门测直驱，
  实现见 implementation 段——异或累加无早退，长度差亦计入）。 }
function ConstantTimeStrEq(const A, B: string): Boolean;

{ S-identity: 显式身份参数解析 + 严格枚举校验（门测直驱 B95；
  实现见 implementation 段——create/turn 双入口共用 fail-closed 门）。 }
function ParseIdentityParams(const P: TJsonValue;
  out AProfile, ASandbox, AErr: string): Boolean;

{ LR-20: server-side session identity policy. The daemon sets this once at
  startup (allowed roots = startup cwd by default, max profile = workspace,
  full-access/sandbox=none local-only). Unset = legacy in-process behavior. }
procedure SetServerIdentityPolicy(const AAllowedRoots: array of string;
  const AMaxProfile: string; AAllowLocalFullAccess, AAllowSandboxNone: Boolean);
procedure ClearServerIdentityPolicy;
function ServerIdentityPolicyActive: Boolean;
function ServerIdentityPolicyJson: string;
function ValidateSessionRoot(const ARoot: string; out AErr: string): Boolean;
function ValidateIdentityPolicy(ALocalTransport: Boolean;
  const AProfile, ASandbox: string; out AErr: string): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.encoding,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  code888.errors,
  nextpas.core.time,
  nextpas.core.process.sandbox,
  code888.protocol,
  code888.tools,
  code888.tools.assemble,
  code888.runtime.ops,
  code888.runtime.confirmctx,
  code888.provider.assemble,
  code888.runtime.env,
  code888.server.auth,
  code888.server.superset,
  code888.server.signals,
  code888.server.diag,
  code888.server.opid, { MC1.4 K2：操作幂等事件推导（纯面，签名不需故移实现段） }
  code888.server.relay.stats,
  code888.server.relay.audit,
  code888.server.relay.envelope,
  code888.server.relay.link,
  code888.server.eventstream, { P2-161 W4：事件流编解码（server/TUI 共用单源） }
  code888.server.schema;
  { LR-50：泵门回调经 gate 叶子注册表装配（daemon 段入口安装
    `PumpSubmitAllowed`；agent 不反向 uses daemon）。 }

const
  { MC3 合批阈值：64 条 / 8KiB 或 16ms 窗（reactor tick 兜底另算）。
    量级取「一帧装下一次 16ms 的 delta 量产」——手机一帧的显示预算。 }
  kActivityPushBatchMaxEvents = 64;
  kActivityPushBatchMaxBytes = 8192;
  kActivityPushBatchWindowMs = 16;


var
  GIdentityPolicyActive: Boolean = False;
  GIdentityAllowedRoots: TStringArray;
  GIdentityMaxProfile: string = 'workspace';
  GIdentityAllowLocalFullAccess: Boolean = False;
  GIdentityAllowSandboxNone: Boolean = False;

function IdentityProfileRank(const AProfile: string): Integer;
begin
  if AProfile = 'read-only' then
    Result := 0
  else if AProfile = 'workspace' then
    Result := 1
  else if AProfile = 'full-access' then
    Result := 2
  else
    Result := -1;
end;

function IdentityCanonicalPath(const APath: string): string;
begin
  Result := PathRealPath(APath);
  if Result = '' then
    Result := PathNormalize(APath);
end;

function IdentityJsonQuote(const AValue: string): string;
begin
  Result := StringReplace(AValue, '\', '\\', True);
  Result := StringReplace(Result, '"', '\"', True);
end;

procedure SetServerIdentityPolicy(const AAllowedRoots: array of string;
  const AMaxProfile: string; AAllowLocalFullAccess, AAllowSandboxNone: Boolean);
var
  I: Integer;
begin
  SetLength(GIdentityAllowedRoots, Length(AAllowedRoots));
  for I := 0 to High(AAllowedRoots) do
    GIdentityAllowedRoots[I] := AAllowedRoots[I];
  if AMaxProfile = '' then
    GIdentityMaxProfile := 'workspace'
  else
    GIdentityMaxProfile := AMaxProfile;
  GIdentityAllowLocalFullAccess := AAllowLocalFullAccess;
  GIdentityAllowSandboxNone := AAllowSandboxNone;
  GIdentityPolicyActive := True;
end;

procedure ClearServerIdentityPolicy;
begin
  SetLength(GIdentityAllowedRoots, 0);
  GIdentityMaxProfile := 'workspace';
  GIdentityAllowLocalFullAccess := False;
  GIdentityAllowSandboxNone := False;
  GIdentityPolicyActive := False;
end;

function ServerIdentityPolicyActive: Boolean;
begin
  Result := GIdentityPolicyActive;
end;

function ServerIdentityPolicyJson: string;
var
  I: Integer;
  LRoots: string;
begin
  LRoots := '';
  for I := 0 to High(GIdentityAllowedRoots) do
  begin
    if I > 0 then
      LRoots := LRoots + ',';
    LRoots := LRoots + '"' + IdentityJsonQuote(GIdentityAllowedRoots[I]) + '"';
  end;
  Result := '{"allowed_roots":[' + LRoots + ']' +
    ',"max_profile":"' + IdentityJsonQuote(GIdentityMaxProfile) + '"' +
    ',"allow_local_full_access":';
  if GIdentityAllowLocalFullAccess then Result := Result + 'true' else Result := Result + 'false';
  Result := Result + ',"allow_sandbox_none":';
  if GIdentityAllowSandboxNone then Result := Result + 'true' else Result := Result + 'false';
  Result := Result + '}';
end;

function ValidateSessionRoot(const ARoot: string; out AErr: string): Boolean;
var
  I: Integer;
  LRoot, LAllowed: string;
  LAny: Boolean;
begin
  AErr := '';
  Result := True;
  if not GIdentityPolicyActive then
    Exit;
  LRoot := ARoot;
  if Trim(LRoot) = '' then
    LRoot := GetCurrentDir;
  if PathHasDotDotSegment(LRoot) then
  begin
    AErr := 'session root must not contain .. segments';
    Exit(False);
  end;
  LRoot := IdentityCanonicalPath(LRoot);
  if LRoot = '' then
  begin
    AErr := 'session root is empty or invalid';
    Exit(False);
  end;
  LAny := False;
  for I := 0 to High(GIdentityAllowedRoots) do
  begin
    LAny := True;
    LAllowed := IdentityCanonicalPath(GIdentityAllowedRoots[I]);
    if (LAllowed <> '') and PathWithinRoot(LAllowed, LRoot) then
      Exit(True);
  end;
  if not LAny then
  begin
    LAllowed := IdentityCanonicalPath(GetCurrentDir);
    if (LAllowed <> '') and PathWithinRoot(LAllowed, LRoot) then
      Exit(True);
  end;
  AErr := 'session root not allowed: ' + LRoot +
    ' (see server --allowed-root)';
  Result := False;
end;

function ValidateIdentityPolicy(ALocalTransport: Boolean;
  const AProfile, ASandbox: string; out AErr: string): Boolean;
begin
  AErr := '';
  Result := True;
  if not GIdentityPolicyActive then
    Exit;
  if AProfile <> '' then
  begin
    if IdentityProfileRank(AProfile) < 0 then
    begin
      AErr := 'profile must be read-only|workspace|full-access';
      Exit(False);
    end;
    if IdentityProfileRank(AProfile) > IdentityProfileRank(GIdentityMaxProfile) then
    begin
      AErr := 'profile ' + AProfile + ' exceeds server max profile ' +
        GIdentityMaxProfile;
      Exit(False);
    end;
    if (AProfile = 'full-access') and
      (not (GIdentityAllowLocalFullAccess and ALocalTransport)) then
    begin
      AErr := 'profile full-access is local-only and disabled for this transport';
      Exit(False);
    end;
  end;
  if ASandbox = 'none' then
  begin
    if not (GIdentityAllowSandboxNone and ALocalTransport) then
    begin
      AErr := 'sandbox=none is local-only and disabled for this transport';
      Exit(False);
    end;
  end;
end;

{ C5 缺陷 A：TAgentServer 析构累计（Destroy 自增；门测读）。 }
var
  GAgentServerFreed: Int64;
  GAgentServerFreedMut: INativeMutex;
{ F8：执行期异常兜底计数（同上互斥模式） }
var
  GAgentInternalError: Int64;
  GAgentInternalErrorMut: INativeMutex;

procedure AgentStatInternalError;
begin
  if GAgentInternalErrorMut = nil then
    GAgentInternalErrorMut := Mutex;
  GAgentInternalErrorMut.Acquire;
  try
    Inc(GAgentInternalError);
  finally
    GAgentInternalErrorMut.Release;
  end;
end;

function AgentInternalErrorCount: Int64;
begin
  if GAgentInternalErrorMut = nil then
    GAgentInternalErrorMut := Mutex;
  GAgentInternalErrorMut.Acquire;
  try
    Result := GAgentInternalError;
  finally
    GAgentInternalErrorMut.Release;
  end;
end;

function AgentServerFreedCount: Int64;
begin
  if GAgentServerFreedMut = nil then
    GAgentServerFreedMut := Mutex;
  GAgentServerFreedMut.Acquire;
  try
    Result := GAgentServerFreed;
  finally
    GAgentServerFreedMut.Release;
  end;
end;


procedure TAgentServer.RetainInFlight;
begin
  FInFlightMut.Acquire;
  try
    Inc(FInFlight);
  finally
    FInFlightMut.Release;
  end;
end;

function TAgentServer.InFlightCount: Integer;
begin
  FInFlightMut.Acquire;
  try
    Result := FInFlight;
  finally
    FInFlightMut.Release;
  end;
end;

function TAgentServer.OutSink: IConnSink;
begin
  { 接口读本身原子；调用方（等位队列）持有引用防释放。 }
  Result := FSink;
end;

procedure TAgentServer.ReleaseInFlight;
var
  DoFree: Boolean;
begin
  FInFlightMut.Acquire;
  try
    Dec(FInFlight);
    { 最后一个退出者：若释放已被请求且已归零 → 我来释放（此刻在池 worker
      上，Destroy 的等待为空转，非阻塞）。 }
    DoFree := (FInFlight = 0) and FFreeRequested and (not FFreed);
    if DoFree then
      FFreed := True;
    FInFlightCond.Broadcast;
  finally
    FInFlightMut.Release;
  end;
  if DoFree then
    Free;
end;

procedure TAgentServer.FreeDeferred;
var
  DoFree: Boolean;
begin
  DoFree := False;
  FInFlightMut.Acquire;
  try
    if not (FFreed or FFreeRequested) then
    begin
      FFreeRequested := True;
      if FInFlight = 0 then
      begin
        FFreed := True;
        DoFree := True;
      end;
    end;
  finally
    FInFlightMut.Release;
  end;
  { 无在飞 → 当场释放（此刻在 reactor 上，但 Destroy 的等待为空转，不阻塞）。
    有在飞 → 不释放，交给最后一个 ReleaseInFlight（reactor 立即返回）。 }
  if DoFree then
    Free;
end;


{ S-identity: 显式身份参数解析 + 严格枚举校验（对齐 cli 刀 7 字面量：
  profile ∈ read-only|workspace|full-access，sandbox ∈ none|bwrap；
  非法/缺 bwrap 环境 → AErr，False；不做 fail-closed 降级）。
  非 string 类型视为非法（显式请求必须可读）。 }
function ParseIdentityParams(const P: TJsonValue;
  out AProfile, ASandbox, AErr: string): Boolean;
var
  V: TJsonValue;
begin
  AProfile := '';
  ASandbox := '';
  AErr := '';
  Result := False;
  if P.ObjectHas('profile') then
  begin
    V := P.ObjectGet('profile');
    if not (V.IsValid and (V.Kind = jnkString)) then
    begin
      AErr := 'profile must be read-only|workspace|full-access';
      Exit;
    end;
    AProfile := V.AsStr.ToString;
    if (AProfile <> 'read-only') and (AProfile <> 'workspace') and
       (AProfile <> 'full-access') then
    begin
      AErr := 'profile must be read-only|workspace|full-access';
      Exit;
    end;
  end;
  if P.ObjectHas('sandbox') then
  begin
    V := P.ObjectGet('sandbox');
    if not (V.IsValid and (V.Kind = jnkString)) then
    begin
      AErr := 'sandbox must be none|bwrap';
      Exit;
    end;
    ASandbox := V.AsStr.ToString;
    if (ASandbox <> 'none') and (ASandbox <> 'bwrap') then
    begin
      AErr := 'sandbox must be none|bwrap';
      Exit;
    end;
  end;
  { D29 fail-closed：显式 bwrap 无环境即拒（对齐 cli 刀 7，不静默降级；
    grok 落 off 为已否决反例）。 }
  if (ASandbox = 'bwrap') and not BwrapAvailable then
  begin
    AErr := 'sandbox=bwrap requires bubblewrap ' +
      '(bwrap not found or sandboxing unavailable in this environment)';
    Exit;
  end;
  Result := True;
end;

{ P6: 响应三连样板——构造 result + 回填 id（含 int id）+ 置 AHasResponse。
  agent 各方法此前 12 处重复 `MakeJsonRpcX + CopyJsonRpcId + AHasResponse:=True`，
  收敛为单一入口（行为不变，仅为消除样板）。 }
procedure RespondResult(const AMsg: TJsonRpcMessage; const AResult: string;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean);
begin
  AResponse := MakeJsonRpcResult(AMsg.IdStr, AResult);
  CopyJsonRpcId(AMsg, AResponse);
  AHasResponse := True;
end;

procedure RespondError(const AMsg: TJsonRpcMessage; const ACode: Integer;
  const AMessage: string;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean);
begin
  AResponse := MakeJsonRpcError(AMsg.IdStr, ACode, AMessage, '');
  CopyJsonRpcId(AMsg, AResponse);
  AHasResponse := True;
end;

{ LR-45：带稳定 data.code 的 JSON-RPC 错误（旧客户端忽略 data 不受影响）。 }
procedure RespondErrorData(const AMsg: TJsonRpcMessage; const ACode: Integer;
  const AMessage, AData: string;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean);
begin
  AResponse := MakeJsonRpcError(AMsg.IdStr, ACode, AMessage, AData);
  CopyJsonRpcId(AMsg, AResponse);
  AHasResponse := True;
end;

{ M12 后置刀: 常量时间字符串比较（防 timing side-channel；长度差也计入
  异或累加——短串越界按 0，与长串对应字节异或后必非 0）。 }
function ConstantTimeStrEq(const A, B: string): Boolean;
var
  I, N: Integer;
  X, Y, D: Cardinal;
begin
  N := Length(A);
  if Length(B) > N then
    N := Length(B);
  D := 0;
  for I := 1 to N do
  begin
    X := 0;
    if I <= Length(A) then
      X := Ord(A[I]);
    Y := 0;
    if I <= Length(B) then
      Y := Ord(B[I]);
    D := D or (X xor Y);
  end;
  Result := D = 0;
end;

function TAgentServer.HasSubKind(const AKind: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FSubKinds) do
    if FSubKinds[I] = AKind then
      Exit(True);
end;

function TAgentServer.HasSubSession(const ASessId: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FSubSessionIds) do
    if FSubSessionIds[I] = ASessId then
      Exit(True);
end;

procedure TAgentServer.MarkTransportAuthed;
begin
  FAuthed := True;
end;

procedure TAgentServer.MarkLocalTransport;
begin
  FLocalTransport := True;
end;

function TAgentServer.IsFollower: Boolean;
begin
  Result := Length(FSubSessionIds) > 0;
end;

type
  { K5b doc lock adapter }
  TAgentDocTableLock = class(TInterfacedObject, IAgentDocLock)
  private
    FMut: INativeMutex;
  public
    constructor Create(AMut: INativeMutex);
    procedure Acquire;
    procedure Release;
  end;

constructor TAgentDocTableLock.Create(AMut: INativeMutex);
begin
  inherited Create;
  FMut := AMut;
end;

procedure TAgentDocTableLock.Acquire;
begin
  FMut.Acquire;
end;

procedure TAgentDocTableLock.Release;
begin
  FMut.Release;
end;

function TAgentServer.FindDocUnlocked(const AUri: string): Integer;
var
  Snap: TAgentOpenDocumentArray;
  I: Integer;
begin
  { 仅存测试/兼容路径：快照读（facet 快照带锁，结果与锁内遍历一致） }
  Snap := FDocStore.Snapshot;
  for I := 0 to High(Snap) do
    if Snap[I].Uri = AUri then
      Exit(I);
  Result := -1;
end;

function TAgentServer.FindDoc(const AUri: string): Integer;
begin
  Result := FDocStore.FindDoc(AUri);
end;

procedure TAgentServer.RegisterDocument(const AUri, AText: string);
begin
  { P9: 表锁内写——turn（池线程）files 注入并发读（锁在 facet 内） }
  FDocStore.RegisterDocument(AUri, AText);
end;

procedure TAgentServer.UpdateDocument(const AUri, AText: string);
begin
  RegisterDocument(AUri, AText);
end;

procedure TAgentServer.RemoveDocument(const AUri: string);
begin
  FDocStore.RemoveDocument(AUri);
end;

{ P9: 锁内重读打开文档文本——FindDoc 探测与使用之间 didClose 可能已移除该文档；
  turn（池线程）注入场景必须锁内复制文本（字符串引用计数安全，锁在 facet 内）}
function TAgentServer.GetOpenDocText(const AUri: string; out AText: string): Boolean;
begin
  Result := FDocStore.GetOpenDocText(AUri, AText);
end;

function TAgentServer.DocumentCount: Integer;
begin
  Result := FDocStore.DocumentCount;
end;

{ R710 未知会话文案单源实现（与 kServerUnknownSessionPrefix 同词；改前缀即四腿同红）。 }
function ServerUnknownSessionText(const ASessId: string): string;
begin
  Result := kServerUnknownSessionPrefix + ASessId;
end;

{ R713 满表文案单源实现（与 kServerSessionTableFullText 同词；改词即三腿同红）。 }
function ServerSessionTableFullText: string;
begin
  Result := kServerSessionTableFullText;
end;

{ R714 缺 sessionId 文案单源实现（与 kServerSessionIdRequiredText 同词；改词即两腿同红）。 }
function ServerSessionIdRequiredText: string;
begin
  Result := kServerSessionIdRequiredText;
end;

{ M12 S10: 单文件截断——超限保留头部 + 截断标记（对齐 tools 格式） }
function TruncateInjectText(const AText: string): string;
begin
  if Length(AText) <= MAX_INJECT_BYTES_PER_FILE then
    Exit(AText);
  Result := Copy(AText, 1, MAX_INJECT_BYTES_PER_FILE) +
    TruncationMarker(Length(AText) - MAX_INJECT_BYTES_PER_FILE);
end;


{ ── 池 ─────────────────────────────────────────────────────────────────── }

constructor TAgentServer.Create(const AHome: string; const AWriteFn: TJsonRpcWriteFn;
  const AGates: TSessionGateTable; const ASink: IConnSink; const AAuthToken: string;
  const ACfg: TConfig; const AApprovalReg: TApprovalRegistry;
  const ABreakpointTable: TBreakpointTable;
  const ASessions: IServerSessionRegistry);
var Options: TServerSessionOptions;
  V: Int64;
begin
  inherited Create;
  FHome := AHome;
  FWriteFn := AWriteFn;
  FGates := AGates;
  FSink := ASink;
  FAuthToken := AAuthToken;
  FAuthed := False;
  FLocalTransport := False;
  FConfig := ACfg;   { 刀 9: 不 owns；cli 移交生命周期内有效 }
  FSubMut := RecursiveMutex;
  FInFlight := 0;
  FActivityInbox := nil;
  FActivityInboxRef := nil;
  FActivityPayload := nil;
  FActivitySubId := 0;
  FInFlightMut := Mutex;
  FInFlightCond := CondVar;
  { MC3 攒批锁：构造期建（与 FInFlightMut 同款，避免首用并发竞态）。 }
  FActivityBatchMu := Mutex;
  FActivityPending := nil;
  FActivityPendingSession := '';
  FActivityPendingBytes := 0;
  FActivityPendingSince := 0;
  FActivityPushMerged := 0;
  FTableMut := Mutex;
  { LR-23：入站令牌桶（0=关；默认 2000 req/s、burst 4000——本地 agent
    正常流量远低于此，仍能挡住无限帧风暴/单连接 CPU 饥饿）。 }
  FRateMu := Mutex;
  FRatePerSec := 2000;
  FRateBurst := 4000;
  if TryStrToInt64(GetEnv('CODE888_SERVER_RATE_PER_SEC'), V) and (V >= 0) then
    FRatePerSec := V;
  if TryStrToInt64(GetEnv('CODE888_SERVER_RATE_BURST'), V) and (V >= 0) then
    FRateBurst := V;
  if FRateBurst < 1 then
    FRateBurst := 1;
  FRateTokens := FRateBurst;
  FRateLastMs := Int64(GetTickCount64);
  FDocStore := TAgentDocStore.Create(TAgentDocTableLock.Create(FTableMut));
  FToolsEnabled := False;
  FProviderOverride := nil;
  SetLength(FEntries, 0);
  { S2：nil 参即自持私有表（stdio/单测）；daemon 传共享例（不 owns）。 }
  FOwnApprovals := AApprovalReg = nil;
  if FOwnApprovals then
    FApprovals := TApprovalRegistry.Create
  else
    FApprovals := AApprovalReg;
  { P3-bpui1：同上（断点表 daemon 作用域共享跨连接一致；单测自持）。 }
  FOwnBreakpoints := ABreakpointTable = nil;
  if FOwnBreakpoints then
    FBreakpoints := TBreakpointTable.Create
  else
    FBreakpoints := ABreakpointTable;
  { P3-bpui2：逐次命中等待上限缺省 30s（超时暂停 fail-closed）。 }
  FBreakpointWaitMs := kBreakpointWaitDefaultMs;
  { 默认自建私有 hub：单测与「未注入」路径行为与旧版一致；daemon 装配
    经 SetNotifyHub 注入进程级 hub（跨连接共享台账）。 }
  FNotifyHub := TServerNotifyHub.Create;
  FOwnNotifyHub := True;
  FSessions := ASessions;
  FSharedSessions := ASessions <> nil;
  if FSessions <> nil then
  begin
    if FSessions.Home <> AHome then
      raise ESessionError.Create('session registry home mismatch');
    Options := FSessions.Options;
    if FOwnApprovals then FApprovals.Free;
    if FOwnBreakpoints then FBreakpoints.Free;
    FOwnApprovals := False;
    FOwnBreakpoints := False;
    FApprovals := Options.Approvals;
    FBreakpoints := Options.Breakpoints;
    FGates := Options.Gates;
    FConfig := Options.Config;
    FProviderName := Options.ProviderName;
    FProviderOverride := Options.ProviderOverride;
    FToolsEnabled := Options.ToolsEnabled;
    FEventHub := Options.EventHub;
    FStopEvent := Options.StopEvent;
  end;
end;

function TAgentEntry.GetSession: TSession;
begin
  if FOwner <> nil then Result := FOwner.Payload.Session else Result := FSess;
end;

function TAgentEntry.GetRuntime: TRuntime;
begin
  if FOwner <> nil then Result := FOwner.Payload.Runtime else Result := FRt;
end;

function TAgentEntry.GetHooks: THookRegistry;
begin
  if FOwner <> nil then Result := FOwner.Payload.Hooks else Result := FHooks;
end;

function TAgentEntry.GetLoadedEvents: Int64;
begin
  if FOwner <> nil then Result := FOwner.EventCount else Result := FLoadedEvents;
end;

function TAgentServer.Sessions: IServerSessionRegistry;
var Options: TServerSessionOptions;
begin
  FTableMut.Acquire;
  try
    if FSessions = nil then
    begin
      Options := Default(TServerSessionOptions);
      Options.Gates := FGates;
      Options.Config := FConfig;
      Options.Approvals := FApprovals;
      Options.Breakpoints := FBreakpoints;
      Options.ProviderName := FProviderName;
      Options.ProviderOverride := FProviderOverride;
      Options.ToolsEnabled := FToolsEnabled;
      Options.EventHub := FEventHub;
      Options.StopEvent := FStopEvent;
      FSessions := NewServerSessionRegistry(FHome, Options,
        @AgentSessionEventRoute);
    end;
    Result := FSessions;
  finally FTableMut.Release; end;
end;

function TAgentServer.LeaseOwner(const AEntry: TAgentEntryHandle): IServerSessionOwner;
begin
  FTableMut.Acquire;
  try Result := FEntries[AEntry].FOwner; finally FTableMut.Release; end;
end;

function TAgentServer.EntrySession(const AEntry: TAgentEntryHandle): TSession;
begin Result := LeaseOwner(AEntry).Payload.Session; end;

function TAgentServer.EntryRuntime(const AEntry: TAgentEntryHandle): TRuntime;
begin Result := LeaseOwner(AEntry).Payload.Runtime; end;

function TAgentServer.LeaseEntry(const AOwner: IServerSessionOwner): TAgentEntryHandle;
var N: Integer;
begin
  Result := -1;
  if AOwner = nil then Exit;
  FTableMut.Acquire;
  try
    Result := FindUnlocked(AOwner.Id);
    if Result >= 0 then Exit;
    N := Length(FEntries);
    if N >= kAgentSessionMaxEntries then Exit(-1);
    SetLength(FEntries, N + 1);
    FEntries[N].FId := AOwner.Id;
    FEntries[N].FOwner := AOwner;
    Result := N;
  finally FTableMut.Release; end;
end;

function TAgentServer.BuildPayload(const AId, ARoot: string;
  AExplicitIdentity: Boolean): IServerSessionPayload;
var Local: TAgentEntry; Registry: IServerSessionRegistry; Key: string;
begin
  Registry := Sessions;
  Key := FindDiskWorkspaceKey(AId);
  if (Key <> '') and (Key <> EncodeWorkspaceKey(ARoot)) then
    raise ESessionError.Create('session root mismatch: ' + AId);
  Local := Default(TAgentEntry);
  try
    Local.FId := AId;
    Local.FSess := OpenOrCreateSession(FHome, ARoot, AId);
    Local.FRt := TRuntime.Create;
    BindLocal(Local, AExplicitIdentity);
    Result := Registry.AdoptPayload(Local.FSess, Local.FRt, Local.FHooks);
  finally FreeLocal(Local); end;
end;

function TAgentServer.PermissionProfile: TPermissionProfile;
begin
  Result := code888.runtime.env.PermissionProfileFromConfig(FConfig);
end;

procedure TAgentServer.SetToolsEnabled(const AValue: Boolean);
begin
  if FSharedSessions then Exit; { daemon canonical options own execution policy }
  { 注册由 ApplyEntryTools 经 Rt.Assembly.EnablePhase3Tools 完成，此处仅记开关 }
  FToolsEnabled := AValue;
end;

procedure TAgentServer.SetMcpStore(AStore: TMcpStore); begin
  FMcpStore := AStore;
end;

{ M14-L5-⑤：经 RelayNormalizeTenant 单源修整（与 link 侧 LinkStatTenant 同源）；
  空仍为 ''（本地聚合键）。 }
procedure TAgentServer.SetStatTenant(const AValue: string);
begin
  FTenant := RelayNormalizeTenant(AValue);
end;

function TAgentServer.StatTenant: string;
begin
  Result := FTenant;
end;

{ P2-161 W4：装配进程级事件环（daemon 段共享；不 owns）。 }
procedure TAgentServer.SetEventHub(AHub: TEventHub);
begin
  if FSharedSessions and (AHub = nil) then Exit;
  if FSessions <> nil then FSessions.SetEventHub(AHub);
  FEventHub := AHub;
end;

procedure TAgentServer.SetBgRegistry(const ARegistry: IServerBgRegistry);
begin
  FBgRegistry := ARegistry;
end;

{ S1：出站槽位切换（见接口注记）。 }
procedure TAgentServer.SetSink(const ASink: IConnSink);
begin
  FSink := ASink;
end;

procedure TAgentServer.SetOutboundHook(AProc: TOutboundQueuedProc);
begin
  FOutboundHook := AProc;
end;

procedure TAgentServer.SetJsonRpcSinkFn(const AFn: TJsonRpcSinkFn);
begin
  FJsonRpcSinkFn := AFn;
end;

procedure TAgentServer.SetRpcSinkCtx(const ACtx: IInterface);
begin
  FRpcSinkCtx := ACtx;
end;

function TAgentServer.RpcSinkCtx: IInterface;
begin
  Result := FRpcSinkCtx;
end;

procedure TAgentServer.EmitRpcText(const AJson: string; AReply: Boolean);
var
  F: string;
begin
  { 出站三档单源：FSink（daemon 队列；LSP 帧头在此补齐）→
    FJsonRpcSinkFn（WS 帧会话；裸 JSON，无 LSP 帧）→
    FWriteFn（cli stdio / 测试直写；裸 JSON-RPC wire 与 LSP 同一约定：
    本档历史上收 FramePayload 帧——见调用点，各调用点已统一改传裸 JSON，
    本档补帧头保持 wire 兼容）。 }
  if FSink <> nil then
  begin
    F := FramePayload(AJson);
    if AReply then
    begin
      if not FSink.TryEnqueueReply(F) then
        OutStatSlowDropUnlessClosed(FSink, Int64(Length(F)))
      else if FOutboundHook <> nil then
        FOutboundHook();
    end
    else
    begin
      if not FSink.TryEnqueue(F) then
        OutStatSlowDropUnlessClosed(FSink, Int64(Length(F)))
      else if FOutboundHook <> nil then
        FOutboundHook();
    end;
    Exit;
  end;
  if FJsonRpcSinkFn <> nil then
  begin
    if AJson <> '' then
      FJsonRpcSinkFn(AJson, AReply, Pointer(Self));
    Exit;
  end;
  if (FWriteFn <> nil) and (AJson <> '') then
  begin
    F := FramePayload(AJson);
    FWriteFn(F[1], SizeUInt(Length(F)));
  end;
end;

procedure TAgentServer.SetProviderOverride(const AProvider: TLLMProvider);
begin
  if FSharedSessions then Exit;
  FProviderOverride := AProvider;
end;

procedure TAgentServer.SetProviderName(const AName: string);
begin
  if FSharedSessions then Exit;
  FProviderName := Trim(AName);
end;

{ MC5 通知派发单源（N1/N2/N3/N4）：终态之后调用；一切异常与跳过都在
  本过程内收敛，调用点无需 try、返回值也不参与任何裁决。 }
procedure TAgentServer.NotifyDispatch(AKind: TNotifyKind;
  const ASessId, ATurnId, AText: string);
var
  LReq: TNotifyRequest;
  LDecision: TNotifyDecision;
  LCh: IServerNotifyChannel;
  LParams: TNotifyParams;
  LResult: TNotifyResult;
  LPayload: TNotifyPayload;
  LHub: TServerNotifyHub;
begin
  { 请求先构造（异常路径也要用同一键/时间戳记账），再进承重隔离 try。 }
  LReq.Kind := AKind;
  LReq.Session := ASessId;
  LReq.TurnId := ATurnId;
  LReq.AtMs := Int64(GetTickCount64);
  LPayload := NotifyBuildPayload(AKind, ASessId, AText);
  LReq.Title := LPayload.Title;
  LReq.Body := LPayload.Body;
  try
    LHub := FNotifyHub;
    if (LHub = nil) or (ASessId = '') then
      Exit;
    if not LHub.BeginSend(LReq, LDecision, LCh, LParams) then
      { 跳过/未装配：不泵。到期重试由 tick 泵负责（B 刀），此处泵会让
        「跳过」意外投递他人残留的待重试（曾致 token-invalid 门 Calls 1→2）。 }
      Exit;
    { 泵先于新请求：把到期重试投出去（有界；逐条记账回流）。 }
    NotifyPumpOnce(LHub, LReq.AtMs);
    { 投递在锁外：渠道实现可慢，绝不占锁、绝不阻塞已完成的 turn。 }
    try
      LResult := LCh.Send(LReq);
      if LResult.Failure = nfDelivered then
        LHub.NoteSent(LReq)
      else
        LHub.NoteFailure(LReq, LResult, LParams.RetryBaseMs);
    except
      { N1：异常吞掉但必须可见（记 channel-error 并回流重试计划）。 }
      try
        LHub.NoteFailure(LReq, NotifyFailResult(nfChannelError, 0),
          LParams.RetryBaseMs);
      except
      end;
    end;
  except
    { N1：通知永不承重。 }
  end;
end;

{ 到期重试泵（单源实现已下沉到 hub.PumpDue）：Dispatch 在投递新通知前顺手
  泵一次，daemon 由 200ms tick 驱动——两处同一实现，不复制判定/记账。 }
procedure TAgentServer.NotifyPumpOnce(AHub: TServerNotifyHub; ANowMs: Int64);
begin
  if AHub = nil then
    Exit;
  try
    AHub.PumpDue(ANowMs, 0);
  except
  end;
end;

procedure TAgentServer.SetNotifyChannel(AChannel: IServerNotifyChannel;
  const AParams: TNotifyParams);
begin
  { 测试缝：写入所属 hub（daemon 装配走 SetNotifyHub）。渠道在场即视为设备
    已注册；失效由失败归类回退（见 NotifyApplyOutcome）。 }
  if FNotifyHub = nil then
    Exit;
  FNotifyHub.Configure(AChannel, AParams);
end;

{ MC5 A 刀：注入**进程级** hub（daemon 作用域）。不 owns——生命周期归 daemon
  段，与 Gates/Approvals/Breakpoints 同族；断开连接不销毁台账，故跨重连去重
  与待重试不丢成立。 }
procedure TAgentServer.SetNotifyHub(AHub: TServerNotifyHub);
begin
  if AHub = nil then
    Exit;
  if FOwnNotifyHub and (FNotifyHub <> nil) then
    FNotifyHub.Free;
  FNotifyHub := AHub;
  FOwnNotifyHub := False;
end;

function TAgentServer.NotifyStateSnapshot: TNotifyState;
var
  LSnap: TNotifyHubSnapshot;
begin
  if FNotifyHub = nil then
    Exit(nstUnknown);
  LSnap := FNotifyHub.Snapshot;
  Result := LSnap.State;
end;

function TAgentServer.NotifyStateSnapshotNamed: string;
var
  LSnap: TNotifyHubSnapshot;
begin
  if FNotifyHub = nil then
    Exit('unknown');
  LSnap := FNotifyHub.Snapshot;
  Result := NotifyStateName(LSnap.State);
end;

function TAgentServer.NotifyTick(ANowMs: Int64): Integer;
begin
  Result := 0;
  if FNotifyHub = nil then
    Exit;
  try
    Result := FNotifyHub.PumpDue(ANowMs, 0);
  except
    { N1：tick 绝不外抛（它跑在 daemon accept 循环里，抛了会打断 accept）。 }
    Result := 0;
  end;
end;

function TAgentServer.NotifyStatsSnapshot: TNotifyStats;
var
  LSnap: TNotifyHubSnapshot;
begin
  if FNotifyHub = nil then
  begin
    Result := Default(TNotifyStats);
    Exit;
  end;
  LSnap := FNotifyHub.Snapshot;
  Result := LSnap.Stats;
end;

function TAgentServer.NotifyLedgerFor(const ASession: string): TNotifyLedger;
begin
  if FNotifyHub = nil then
  begin
    Result := Default(TNotifyLedger);
    Exit;
  end;
  Result := FNotifyHub.LedgerFor(ASession);
end;

function TAgentServer.NotifyLedgerCount: Integer;
begin
  if FNotifyHub = nil then
    Exit(0);
  Result := FNotifyHub.Snapshot.Stats.Sessions;
end;

function TAgentServer.NotifyLedgerEvictions: Int64;
begin
  if FNotifyHub = nil then
    Exit(0);
  Result := FNotifyHub.Snapshot.Stats.Evictions;
end;

procedure TAgentServer.SetBreakpointWaitMs(AMs: Int64);
begin
  if AMs > 0 then
    FBreakpointWaitMs := AMs;
end;

function TAgentServer.BreakpointHitPending(const ASessId,
  AId: string): Boolean;
begin
  Result := (FBreakpoints <> nil) and FBreakpoints.HitPending(ASessId, AId);
end;

procedure TAgentServer.SetAsyncPump(const APump: ILLMPumpSubmit;
  const APool: IThreadPool);
begin
  FAsyncPump := APump;
  FTurnPool := APool;
end;

procedure TAgentServer.SetTurnAdmitProbe(AProc: TGateCancelProc;
  AData: Pointer);
begin
  FTurnAdmitProc := AProc;
  FTurnAdmitData := AData;
end;

procedure TAgentServer.SetSnapshotProbe(AProc: TGateCancelProc;
  AData: Pointer);
begin
  FSnapshotProbeProc := AProc;
  FSnapshotProbeData := AData;
end;

procedure TAgentServer.SetTurnDoneHook(AProc: TProcInt64);
begin
  FTurnDone := AProc;
end;

procedure TAgentServer.ApplyEntryToolsLocal(var AEntry: TAgentEntry);
var
  LMcpReg: TToolRegistry;
  LMcpErr: string;
begin
  if FToolsEnabled then
  begin
    { M13×D-Deep7 刀 9: 权限上下文与 cli/TUI 同源装配——档位从 config 提取
      （nil → ppUnspecified，与旧 DefaultPermissionContext 行为等价）+ 白名单
      键；server 无交互渠道，档位直接生效（对齐 cli 直跑语义，warning 由
      cli 启动层打一次） }
    AEntry.Rt.Assembly.EnablePhase3Tools(
      code888.runtime.env.BuildDefaultPermissionContext(code888.runtime.env.PermissionProfileFromConfig(FConfig), FConfig));
    LMcpReg := RequireDefaultRegistry(LMcpErr);
    if LMcpReg <> nil then RegisterMcpToolsTo(LMcpReg, FMcpStore);
    AEntry.Rt.SetTools(ListToolSpecs);
    { P3-bpui2：逐次命中确认（含断点分流；常规确认委托默认，行为零变）。 }
    AEntry.Rt.Assembly.SetConfirmCallback(@ServerBreakpointConfirm);
  end
  else
  begin
    AEntry.Rt.SetTools([]);
    AEntry.Rt.Assembly.SetConfirmCallback(nil);
  end;
end;

{ P0-2 窄临界区可观测快照 }
function TAgentServer.CreateSlowPaths: Integer;
begin
  FTableMut.Acquire;
  try
    Result := FCreateSlowPaths;
  finally
    FTableMut.Release;
  end;
end;

function TAgentServer.CreateContentionHits: Integer;
begin
  FTableMut.Acquire;
  try
    Result := FCreateContentionHits;
  finally
    FTableMut.Release;
  end;
end;

function TAgentServer.CreateIoMsTotal: Int64;
begin
  FTableMut.Acquire;
  try
    Result := FCreateIoMsTotal;
  finally
    FTableMut.Release;
  end;
end;

function TAgentServer.CreateLockMsTotal: Int64;
begin
  FTableMut.Acquire;
  try
    Result := FCreateLockMsTotal;
  finally
    FTableMut.Release;
  end;
end;

function TAgentServer.ReloadCount: Integer;
begin
  FTableMut.Acquire;
  try
    Result := FReloadCount;
  finally
    FTableMut.Release;
  end;
end;

function TAgentServer.ReloadIoMsTotal: Int64;
begin
  FTableMut.Acquire;
  try
    Result := FReloadIoMsTotal;
  finally
    FTableMut.Release;
  end;
end;

function TAgentServer.ReloadLockMsTotal: Int64;
begin
  FTableMut.Acquire;
  try
    Result := FReloadLockMsTotal;
  finally
    FTableMut.Release;
  end;
end;

destructor TAgentServer.Destroy;
  { 注意：自建 hub 在原有清理段之后释放（见下方 finally 尾部注释）。 }
begin
  { M12 S14: 等所有在飞异步 turn 结束再释放（turn 任务可能仍在用 FEntries/Rt） }
  FInFlightMut.Acquire;
  try
    while FInFlight > 0 do
      FInFlightCond.Wait(FInFlightMut);
  finally
    FInFlightMut.Release;
  end;
  if GAgentNotifier = Self then
    GAgentNotifier := nil;
  { MC3：先退订活动 sink（runtime 可能在其它连接/池线程派发）；payload
    接口持有 owner 生命周期，避免裸 runtime 指针悬空。 }
  if (FActivityPayload <> nil) and (FActivitySubId > 0) then
    FActivityPayload.Runtime.RemoveActivitySink(FActivitySubId);
  FActivitySubId := 0;
  FActivityPayload := nil;
  { 接口引用持有对象：退订后置 nil 自动释放，禁再 Free 裸指针（双重释放）。 }
  FActivityInboxRef := nil;
  FActivityInbox := nil;
  SetLength(FEntries, 0);
  FSessions := nil;
  FDocStore.Free;
  if FOwnApprovals then
    FApprovals.Free;
  FApprovals := nil;
  if FOwnBreakpoints then
    FBreakpoints.Free;
  FBreakpoints := nil;
  { H6（2026-11-26 全仓审查）：**自建 hub 必须释放**。
    根因：Create 里 `FNotifyHub := TServerNotifyHub.Create`（FOwnNotifyHub=True），
    而本析构只释放 FDocStore/FApprovals/FBreakpoints —— 全文唯一
    `FNotifyHub.Free` 在 SetNotifyHub（仅 daemon 注入共享 hub 时）。HTTP `/rpc`
    每请求 new 一个 TAgentServer 且从不 SetNotifyHub ⇒ 每请求泄漏一个 hub
    （内嵌 64 台账 + 32 pending 定长表，~12KB）。按 1000 req/s 计 ≈ 12MB/s。
    注入的共享 hub（FOwnNotifyHub=False）不在此释放（归 daemon 段）。 }
  if FOwnNotifyHub then
    FNotifyHub.Free;
  FNotifyHub := nil;
  if GAgentServerFreedMut = nil then
    GAgentServerFreedMut := Mutex;
  GAgentServerFreedMut.Acquire;
  try
    Inc(GAgentServerFreed);
  finally
    GAgentServerFreedMut.Release;
  end;
  inherited Destroy;
end;

function TAgentServer.FindUnlocked(const AId: string): TAgentEntryHandle;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FEntries) do
    if FEntries[I].Id = AId then
      Exit(I);
end;

function TAgentServer.Find(const AId: string): TAgentEntryHandle;
begin
  FTableMut.Acquire;
  try
    Result := FindUnlocked(AId);
  finally
    FTableMut.Release;
  end;
  if Result < 0 then Result := LeaseEntry(Sessions.AcquireExisting(AId));
end;

function TAgentServer.ReceiptLookup(const AKey: string; out AVal: string): Boolean;
var
  I: Integer;
begin
  AVal := '';
  for I := 0 to High(FReceiptKeys) do
    if FReceiptKeys[I] = AKey then
    begin
      AVal := FReceiptVals[I];
      Exit(True);
    end;
  Result := False;
end;

procedure TAgentServer.ReceiptStore(const AKey, AVal: string);
begin
  if (AKey = '') or (AVal = '') then
    Exit;
  if Length(FReceiptKeys) < 256 then
  begin
    SetLength(FReceiptKeys, Length(FReceiptKeys) + 1);
    SetLength(FReceiptVals, Length(FReceiptVals) + 1);
    FReceiptKeys[High(FReceiptKeys)] := AKey;
    FReceiptVals[High(FReceiptVals)] := AVal;
  end
  else
  begin
    FReceiptKeys[FReceiptNext] := AKey;
    FReceiptVals[FReceiptNext] := AVal;
    FReceiptNext := (FReceiptNext + 1) mod 256;
  end;
end;

function TAgentServer.InboundRateAllowed: Boolean;
var
  NowMs, Elapsed, Add: Int64;
begin
  if FRatePerSec <= 0 then
    Exit(True);
  NowMs := Int64(GetTickCount64);
  FRateMu.Acquire;
  try
    Elapsed := NowMs - FRateLastMs;
    if Elapsed > 0 then
    begin
      Add := (Elapsed * FRatePerSec) div 1000;
      if Add > 0 then
      begin
        if FRateTokens + Add >= FRateBurst then
          FRateTokens := FRateBurst
        else
          Inc(FRateTokens, Add);
        FRateLastMs := NowMs;
      end;
    end;
    if FRateTokens > 0 then
    begin
      Dec(FRateTokens);
      Result := True;
    end
    else
      Result := False;
  finally
    FRateMu.Release;
  end;
end;

function TAgentServer.CreateOrGet(const AId, ARoot: string;
  AExplicitIdentity: Boolean): TAgentEntryHandle;
var
  Owner: IServerSessionOwner;
  Registry: IServerSessionRegistry;
  Builder: TServerSessionBuilder;
  T0: QWord;
  Built: Boolean;
begin
  T0 := GetTickCount64;
  Built := False;
  Registry := Sessions;
  Owner := Registry.AcquireExisting(AId);
  if Owner <> nil then
  begin
    Owner.AssertRoot(ARoot);
    Exit(LeaseEntry(Owner));
  end;
  Builder := function: IServerSessionPayload
    begin
      Built := True;
      Result := BuildPayload(AId, ARoot, AExplicitIdentity);
    end;
  Owner := Registry.AcquireOrCreate(AId, ARoot, Builder);
  Builder := nil;
  Result := LeaseEntry(Owner);
  FTableMut.Acquire;
  try
    if Built then Inc(FCreateSlowPaths) else Inc(FCreateContentionHits);
    FCreateIoMsTotal := FCreateIoMsTotal + Int64(GetTickCount64 - T0);
  finally FTableMut.Release; end;
end;

{ M12 S13: 绑定入口公共过程（hooks 注册 + tools 装配 + BindSession）。
  顺序关键：先 SetHookRegistry 再 BindSession，否则 session_start 丢失
  （FireHook 遇 nil 静默）。通知帧先于 create 响应——同写顺序。 }
procedure TAgentServer.BindLocal(var AEntry: TAgentEntry;
  AExplicitIdentity: Boolean);
begin
  AEntry.FHooks := THookRegistry.Create;
  try
    AEntry.Hooks.RegisterHook(htPreToolUse, @AgentHookCallback, 'agent-server');
    AEntry.Hooks.RegisterHook(htPostToolUse, @AgentHookCallback, 'agent-server');
    AEntry.Hooks.RegisterHook(htSessionStart, @AgentHookCallback, 'agent-server');
    AEntry.Hooks.RegisterHook(htSessionEnd, @AgentHookCallback, 'agent-server');
    AEntry.Hooks.RegisterHook(htBudgetExhausted, @AgentHookCallback, 'agent-server');
    AEntry.Hooks.RegisterHook(htWorkspaceEvent, @AgentHookCallback, 'agent-server');
    AEntry.Rt.Assembly.SetHookRegistry(AEntry.Hooks);
    { H-E2：关停期泵许可谓词装配（`PumpSubmitAllowed`，阈值未进 psAsyncDone，
      与泵门同源；两条创建路径（新建/重载）同经本单漏斗，一处装配；nil 永不
      ——此处恒装配，runtime 仍零 `uses server`）。 }
    AEntry.Rt.SetTurnAllowed(TurnAllowedProc);
    AEntry.Rt.BindSession(AEntry.Sess, False);
    { R-B84：持久事件镜像缝装配——会话每次新增事件（AppendEvent）即回调本服务，
      由 NotifySessionEvent 送入 EventHub 环 + 连接推送。放在 BindSession 之后：
      绑定前的创建期事件（session_start 等）走 hook 通道，不重复。 }
    { AdoptPayload installs the owner bridge; it never captures this connection. }
    { M13 刀 12: config → runtime 全键——agent.* 预算/循环/压缩、
      provider.retry_*、hooks.tool_gate 门档、tools.* 超时/沙箱与 cli/TUI
      同源生效（BindSession 后、工具装配前，装配顺序对齐 TUI NewBound；
      SetHookRegistry 已先 → tool_gate 键可达；nil config 无操作） }
    AEntry.Rt.Assembly.ApplyConfig(FConfig);
    { M13 刀 14: 工具逻辑根装配——session root 非空才设（对齐 cli/TUI 刀 5
      语义：工具 exec cwd 落逻辑根 + canonical 防护）；空 root（客户端未传）
      保持现状零变化 }
    if AEntry.Sess.Root <> '' then
      AEntry.Rt.Assembly.SetLogicalRoot(AEntry.Sess.Root);
    { T-24：默认 store 单源接线（SetMcpStore 从死码变活码；显式注入仍可覆盖）。 }
    SetMcpStore(GetMcpStore);
    ApplyEntryToolsLocal(AEntry);
    { P3-bpui1 断点重装（ReloadEntry 换血后新 Rt 回装表真相；缺席即空）。 }
    ReinstallBreakpoints(AEntry.FId, AEntry.FRt);
    { S-identity: config 派生执行上下文自动固化（对齐 TUI NewBound/刀 4；
      显式请求在途时跳过——调用方比对后部分更新，拒收不写记录）。 }
    if (not AExplicitIdentity) and (FConfig <> nil) then
      AEntry.Sess.RecordExecContext(
        PermissionProfileToStr(code888.runtime.env.PermissionProfileFromConfig(FConfig)),
        SandboxModeToStr(ParseSandboxMode(FConfig.GetStr('tools.sandbox', 'none'))));
  except
    FreeLocal(AEntry);
    raise;
  end;
end;

procedure TAgentServer.FreeLocal(var AEntry: TAgentEntry);
var
  LRt: TRuntime;
  LSess: TSession;
  LHooks: THookRegistry;
begin
  LRt := AEntry.FRt;
  LSess := AEntry.FSess;
  LHooks := AEntry.FHooks;
  AEntry.FRt := nil;
  AEntry.FSess := nil;
  AEntry.FHooks := nil;
  AEntry.FId := '';
  AEntry.FLoadedEvents := 0;
  { Rt 不 owns session；先 Rt 后 Sess 后 Hooks（对齐 Destroy 顺序） }
  { R-B84：先摘观察者再放会话——会话若另有持有者（快照/导出），
    残留的 Self 指针回调会在本服务销毁后变成悬垂调用。 }
  if LSess <> nil then
    LSess.EventObserver := nil;
  try
    if LRt <> nil then
      LRt.Free;
  finally
    try
      if LSess <> nil then
        LSess.Free;
    finally
      if LHooks <> nil then
        LHooks.Free;
    end;
  end;
end;

{ M12 S13: 从磁盘重建入口（reload）——旧 Sess/Rt/Hooks 释放后换新并重绑定。
  必须在 FGates.Acquire 后调用（与其它连接串行）。 }
procedure TAgentServer.ReloadEntry(const AEntry: TAgentEntryHandle;
  AExplicitIdentity: Boolean; const AOperation: IServerSessionOperation);
var
  Owner: IServerSessionOwner;
  Operation: IServerSessionOperation;
  Payload: IServerSessionPayload;
  T0: QWord;
begin
  Owner := LeaseOwner(AEntry);
  Operation := AOperation;
  if (Operation = nil) and (not Owner.TryBeginOperation(Operation)) then Exit;
  T0 := GetTickCount64;
  Payload := BuildPayload(Owner.Id, Owner.Root, AExplicitIdentity);
  Owner.ReplacePayload(Payload, Operation);
  FTableMut.Acquire;
  try
    Inc(FReloadCount);
    FReloadIoMsTotal := FReloadIoMsTotal + Int64(GetTickCount64 - T0);
  finally FTableMut.Release; end;
end;

{ S-identity: 显式身份比对/记录/装配（对齐 cli 刀 7：仅校验显式维，
  omit 维跟记录；拒绝错误含 requested/recorded 双值，对齐 grok resume；
  部分更新 + 显式维真实装配）。必须在 FGates 内调用。 }
function TAgentServer.ApplyExplicitIdentity(const AEntry: TAgentEntryHandle;
  const ASessId, AProfile, ASandbox: string; out ADetail: string): Boolean;
var
  Sess: TSession;
  RecP, RecM, ReqP, ReqM, RecT, ReqT, Note: string;
begin
  ADetail := '';
  Result := True;
  if (AProfile = '') and (ASandbox = '') then
    Exit(True);
  Sess := EntrySession(AEntry);
  if (Sess.SandboxProfile <> '') or (Sess.SandboxMode <> '') then
  begin
    RecP := Sess.SandboxProfile;
    if RecP = '' then
      RecP := 'unspecified';
    RecM := Sess.SandboxMode;
    if RecM = '' then
      RecM := 'none';
    ReqP := AProfile;
    if ReqP = '' then
      ReqP := RecP;
    ReqM := ASandbox;
    if ReqM = '' then
      ReqM := RecM;
    if not code888.runtime.env.CompareResumeExecContext(RecP, RecM, ReqP, ReqM, RecT, ReqT, Note) then
    begin
      ADetail := 'exec context mismatch: requested ' + ReqT + ' but session ' +
        ASessId + ' recorded ' + RecT +
        '; omit profile/sandbox to follow the recorded identity, or create a fresh session';
      Exit(False);
    end;
  end;
  { 部分更新：仅显式维写入，omit 维保留现值（无记录首显式 = 首创身份） }
  RecP := Sess.SandboxProfile;
  RecM := Sess.SandboxMode;
  if AProfile <> '' then
    RecP := AProfile;
  if ASandbox <> '' then
    RecM := ASandbox;
  Sess.RecordExecContext(RecP, RecM);
  { 显式声明 = 真实装配：档位重建权限上下文（含白名单键，同 ApplyEntryTools
    形状），沙箱直注运行时；枚举已严格校验，Parse 为精确映射。 }
  if AProfile <> '' then
    EntryRuntime(AEntry).Assembly.SetPermissionContext(
      code888.runtime.env.BuildDefaultPermissionContext(ParsePermissionProfile(AProfile), FConfig));
  if ASandbox <> '' then
    EntryRuntime(AEntry).Assembly.SetSandboxBwrap(ParseSandboxMode(ASandbox) = sbmBwrap);
  Result := True;
end;

function TAgentServer.EnsureProvider: TLLMProvider;
begin
  if FProviderOverride <> nil then
    Exit(FProviderOverride);
  { R-A5：daemon --provider <name> 生效。空名保持旧行为逐字不变（fake）。
    名字经装配点解析：bad/缺密钥由 ResolveNamedProvider 抛错，与
    analyze --provider 同语义、绝不静默回落。 }
  if FProviderName <> '' then
    Exit(ResolveNamedProvider(FProviderName));
  { fake 兜底经装配点收口，与 cli 缺省一致 }
  Result := ResolveNamedProvider('fake');
end;

{ Handle 子分派：Params 复用解码期文档，免二次解析（P8d 零拷贝） }
function TAgentServer.GetParams(const AMsg: TJsonRpcMessage;
  out TmpDoc: IJsonDocument): TJsonValue;
begin
  if AMsg.ParamsDoc <> nil then
  begin
    TmpDoc := AMsg.ParamsDoc;
    Result := TmpDoc.Root.ObjectGet('params');
  end
  else
  begin
    TmpDoc := JsonParse(AMsg.Params);
    Result := TmpDoc.Root;
  end;
end;

{ LSP/通知面：exit + didOpen/didChange/didClose；通知恒无响应 }
function TAgentServer.HandleNotification(const AMsg: TJsonRpcMessage;
  var AStop: Boolean): Boolean;
var
  P: TJsonValue;
  IdV, Idx, TextV: TJsonValue;
  TmpDoc: IJsonDocument;
  Root: string;
begin
  Result := False;
  if AMsg.Kind <> rkNotification then
    Exit;
  Result := True;
  if AMsg.Method = 'exit' then
  begin
    AStop := True;
    Exit;
  end;
  if (AMsg.Method = 'textDocument/didOpen') or
     (AMsg.Method = 'textDocument/didChange') or
     (AMsg.Method = 'textDocument/didClose') then
  begin
    TmpDoc := nil;
    P := GetParams(AMsg, TmpDoc);
    IdV := P.ObjectGet('textDocument');
    if IdV.IsValid then
    begin
      Idx := IdV.ObjectGet('uri');
      if Idx.IsValid and (Idx.Kind = jnkString) then
      begin
        Root := Idx.AsStr.ToString;
        if AMsg.Method = 'textDocument/didOpen' then
        begin
          Idx := IdV.ObjectGet('text');
          if Idx.IsValid and (Idx.Kind = jnkString) then
            RegisterDocument(Root, Idx.AsStr.ToString);
        end
        else if AMsg.Method = 'textDocument/didChange' then
        begin
          Idx := P.ObjectGet('contentChanges');
          if Idx.IsValid and (Idx.Kind = jnkArray) and (Idx.ArrayLen > 0) then
          begin
            Idx := Idx.ArrayGet(Idx.ArrayLen - 1);
            TextV := Idx.ObjectGet('text');
            if TextV.IsValid and (TextV.Kind = jnkString) then
              UpdateDocument(Root, TextV.AsStr.ToString);
          end;
        end
        else
          RemoveDocument(Root);
      end;
    end;
  end;
end;

function TAgentServer.HandleInitialize(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
var
  P: TJsonValue;
  IdV, Idx: TJsonValue;
  TmpDoc: IJsonDocument;
  I, N: Integer;
begin
  Result := False;
  if AMsg.Method <> 'initialize' then
    Exit;
  Result := True;
  FSubMut.Acquire;
  try
    FSubKinds := [];
    TmpDoc := nil;
    P := GetParams(AMsg, TmpDoc);
    IdV := P.ObjectGet('code888_events');
    if IdV.IsValid and (IdV.Kind = jnkArray) then
    begin
      { 一次预分配 + 下标填充，尾部一次截断，无逐元扩容搬移 }
      SetLength(FSubKinds, IdV.ArrayLen);
      N := 0;
      for I := 0 to IdV.ArrayLen - 1 do
      begin
        Idx := IdV.ArrayGet(I);
        if Idx.IsValid and (Idx.Kind = jnkString) then
        begin
          FSubKinds[N] := Idx.AsStr.ToString;
          Inc(N);
        end;
      end;
      SetLength(FSubKinds, N);
    end;
  finally
    FSubMut.Release;
  end;
  { MC1.4 K2：operationIdempotency 诚实声明——K2a（事件日志推导重放）+
    K2b（在飞附着）行为门全绿后翻 true（test_agent 同步面 162 + test_http
    异步面 94）。SDK 按 caps 灰显；保留窗内幂等，修剪/压实后落回正常执行。 }
  RespondResult(AMsg,
    '{"capabilities":{"textDocumentSync":{"openClose":true,"change":2},' +
    '"operationIdempotency":true}}',
    AResponse, AHasResponse);
end;

function TAgentServer.HandleAuth(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  IdV: TJsonValue;
begin
  Result := False;
  if AMsg.Method <> 'code888/auth' then
    Exit;
  Result := True;
  IdV := P.ObjectGet('token');
  if IdV.IsValid and (IdV.Kind = jnkString)
    and ConstantTimeStrEq(IdV.AsStr.ToString, FAuthToken) then
  begin
    FAuthed := True;
    RespondResult(AMsg, 'null', AResponse, AHasResponse);
  end
  else
    RespondError(AMsg, JSONRPC_UNAUTHORIZED, 'invalid token',
      AResponse, AHasResponse);
end;

{ Loopback freeze (P01): pre-auth hello. Params {protocolVersion:int!,
  client?:string}; result {protocolVersion, serverVersion, methods}.
  Mismatch policy: valid int always answers truthfully (client negotiates);
  missing/non-int protocolVersion is -32602 (existing error shape). }
function TAgentServer.HandleHello(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  VerV: TJsonValue;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/hello' then
    Exit;
  Result := True;
  VerV := P.ObjectGet('protocolVersion');
  if not (VerV.IsValid and (VerV.Kind = jnkInt)) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'protocolVersion is required', AResponse, AHasResponse);
    Exit;
  end;
  if VerV.AsInt <> kServerProtocolVersion then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'unsupported protocolVersion ' + IntToStr(VerV.AsInt) +
      ' (server ' + IntToStr(kServerProtocolVersion) + ')',
      AResponse, AHasResponse);
    Exit;
  end;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('protocolVersion');
  B.Int(kServerProtocolVersion);
  B.Key('serverVersion');
  B.Str(CODE888_VERSION);
  B.Key('methods');
  B.Int(kServerMethodCount);
  B.Key('minClientProtocol');
  B.Int(kServerProtocolVersion);
  B.Key('capabilities');
  B.BeginArray;
  B.Str('approval.request');
  B.Str('event.stream');
  B.Str('pty.caps');
  B.EndArray;
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

function TAgentServer.HandleEventSub(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  IdV, Idx: TJsonValue;
  I, J, N, M: Integer;
  Kind: string;
  SessId: string;
begin
  Result := False;
  if AMsg.Method = 'code888/event/subscribe' then
  begin
    Result := True;
    FSubMut.Acquire;
    try
      FSubKinds := [];
      IdV := P.ObjectGet('kinds');
      if IdV.IsValid and (IdV.Kind = jnkArray) then
      begin
        { 一次预分配 + 下标填充，尾部一次截断，无逐元扩容搬移 }
        SetLength(FSubKinds, IdV.ArrayLen);
        N := 0;
        for I := 0 to IdV.ArrayLen - 1 do
        begin
          Idx := IdV.ArrayGet(I);
          if Idx.IsValid and (Idx.Kind = jnkString) then
          begin
            FSubKinds[N] := Idx.AsStr.ToString;
            Inc(N);
          end;
        end;
        SetLength(FSubKinds, N);
      end;
      { M14 R2: 跟随会话维覆盖写；缺省/空数组 = 全会话，保持向后兼容 }
      FSubSessionIds := [];
      IdV := P.ObjectGet('sessionIds');
      if IdV.IsValid and (IdV.Kind = jnkArray) then
      begin
        SetLength(FSubSessionIds, IdV.ArrayLen);
        M := 0;
        for I := 0 to IdV.ArrayLen - 1 do
        begin
          Idx := IdV.ArrayGet(I);
          if Idx.IsValid and (Idx.Kind = jnkString) then
          begin
            FSubSessionIds[M] := Idx.AsStr.ToString;
            Inc(M);
          end;
        end;
        SetLength(FSubSessionIds, M);
      end;
    finally
      FSubMut.Release;
    end;
    RespondResult(AMsg, 'null', AResponse, AHasResponse);
    Exit;
  end;
  if AMsg.Method = 'code888/event/unsubscribe' then
  begin
    Result := True;
    FSubMut.Acquire;
    try
      IdV := P.ObjectGet('kinds');
      if IdV.IsValid and (IdV.Kind = jnkArray) and (IdV.ArrayLen > 0) then
        for I := 0 to IdV.ArrayLen - 1 do
        begin
          Idx := IdV.ArrayGet(I);
          if not (Idx.IsValid and (Idx.Kind = jnkString)) then
            Continue;
          { 单次转换复用；无序集合交换删除 O(1)，成员语义不变 }
          Kind := Idx.AsStr.ToString;
          for J := 0 to High(FSubKinds) do
            if FSubKinds[J] = Kind then
            begin
              FSubKinds[J] := FSubKinds[High(FSubKinds)];
              SetLength(FSubKinds, Length(FSubKinds) - 1);
              Break;
            end;
        end
      else if not (IdV.IsValid and (IdV.Kind = jnkArray)) then
        SetLength(FSubKinds, 0);
      IdV := P.ObjectGet('sessionIds');
      if IdV.IsValid and (IdV.Kind = jnkArray) and (IdV.ArrayLen > 0) then
        for I := 0 to IdV.ArrayLen - 1 do
        begin
          Idx := IdV.ArrayGet(I);
          if not (Idx.IsValid and (Idx.Kind = jnkString)) then
            Continue;
          SessId := Idx.AsStr.ToString;
          for J := 0 to High(FSubSessionIds) do
            if FSubSessionIds[J] = SessId then
            begin
              FSubSessionIds[J] := FSubSessionIds[High(FSubSessionIds)];
              SetLength(FSubSessionIds, Length(FSubSessionIds) - 1);
              Break;
            end;
        end
      else if not (IdV.IsValid and (IdV.Kind = jnkArray)) then
        SetLength(FSubSessionIds, 0);
    finally
      FSubMut.Release;
    end;
    RespondResult(AMsg, 'null', AResponse, AHasResponse);
  end;
end;

{ session 快照：锁内复制 id/首条 user 文本/workspace/life，上限截断 }
procedure TAgentServer.SnapshotSessions(out SnapIds, SnapTexts, SnapWs,
  SnapStatus: TStringArray; out SnapCnt: Integer);
var
  I, J, K: Integer;
  Sess: TSession;
  MsgTmp: TMessage;
  Text: string;
  Owners: TServerSessionOwners;
  Pin: ILockGuard;
  Payload: IServerSessionPayload;
begin
    Owners := Sessions.SnapshotOwners;
    SnapCnt := Length(Owners);
    if SnapCnt > CODE888_SERVER_LIST_LIMIT then
      SnapCnt := CODE888_SERVER_LIST_LIMIT;
    SetLength(SnapIds, SnapCnt);
    SetLength(SnapTexts, SnapCnt);
    SetLength(SnapWs, SnapCnt);
    SetLength(SnapStatus, SnapCnt);
    for I := 0 to SnapCnt - 1 do
    begin
      Pin := Owners[I].PinRead;
      Payload := Owners[I].Payload;
      Sess := Payload.Session;
      SnapIds[I] := Owners[I].Id;
      Text := '';
      if Sess <> nil then
      begin
        for J := 0 to Sess.MessageCount - 1 do
        begin
          MsgTmp := Sess.GetMessage(J);
          if MsgTmp.Role = mrUser then
          begin
            for K := 0 to High(MsgTmp.Parts) do
              if MsgTmp.Parts[K].Kind = pkText then
              begin
                Text := MsgTmp.Parts[K].Text;
                Break;
              end;
            Break;
          end;
        end;
        SnapWs[I] := Sess.WorkspaceKey;
        SnapStatus[I] := SessionLifeToStr(Sess.Life);
      end
      else
      begin
        SnapWs[I] := '';
        SnapStatus[I] := 'idle';
      end;
      { L3/T7：首条单源（内存首 user → Title；磁盘末 user → Title 由
        MergeDiskSessions 同函数；截断归 BuildSupersetRow 80ch）。 }
      if Sess <> nil then
        SnapTexts[I] := ListFirstText(Text, '', Sess.Title)
      else
        SnapTexts[I] := ListFirstText(Text, '', '');
      Payload := nil;
      Pin := nil;
    end;
    { L2：磁盘合并——本连接内存之外的会话（他连内存态/纯磁盘历史）同样列出。
      先内存（最新真相优先），磁盘 meta 只补“内存无”者；内存有则内存赢。
      总帽 CODE888_SERVER_LIST_LIMIT（64）钳住；FEntries 只追加（先创先排），
      超帽留前 64（最旧在内、最新在外）+ 磁盘补位即停（cursor 分页另刀）。
      锁内只读 meta（TryPeek 无持柄零 reload）；坏档（corrupt）跳过不炸列表。 }
    MergeDiskSessions(FHome, SnapIds, SnapTexts, SnapWs, SnapStatus, SnapCnt);
end;

procedure TAgentServer.AppendSupersetRows(const B: IJsonBuilder;
  const SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
  const SnapCnt: Integer; const LNow: Int64);
var
  I: Integer;
  CChild: TChildSummary;
  CRow: TSupersetRow;
begin
  for I := 0 to SnapCnt - 1 do
  begin
    { L2 磁盘合并行无本地内存句柄（SnapWs 有值）：child 走轻量磁盘计数
      （SessionDiskChildSummary：纯读 events.jsonl/message 计数，不持柄、
      不 reload/不建 server）；内存行（SnapWs='' 由调用方置 idle 哨兵除外）
      走既有句柄路径。 }
    if (SnapWs[I] <> '') and (not SessionHasHandle(SnapIds[I])) then
      CChild := SessionDiskChildSummary(FHome, SnapWs[I], SnapIds[I])
    else
      CChild := SessionChildSummary(SnapIds[I]);
    CRow := BuildSupersetRow(SnapIds[I], SnapTexts[I], CChild, LNow,
      SnapWs[I], SnapStatus[I]);
    B.RawJson(SupersetRowToJson(CRow));
  end;
end;

{ L2 磁盘合并本体（SnapshotSessions 锁内调用；只读 meta 无持柄零 reload）。
  <home>/sessions 下每 workspace-key 子目录逐一 ListSessions（含隐藏，
  坏档由 ListSessions 容错跳过）；内存已见跳过（内存赢）；SnapWs 恒置
  workspace-key（磁盘行恒有归属；内存 nil-Sess 行才用 '' + idle 哨兵，
  两形不混）。 }
procedure TAgentServer.MergeDiskSessions(const AHome: string;
  var SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
  var SnapCnt: Integer);
var
  Root: string;
  Entries: TDirEntryArray;
  I, J: Integer;
  Metas: TSessionMetaArray;
  M: TSessionMeta;
begin
  if Trim(AHome) = '' then
    Exit;
  Root := PathJoin2(AHome, 'sessions');
  if not IsDir(Root) then
    Exit;
  Entries := ReadDir(Root);
  for I := 0 to High(Entries) do
  begin
    if SnapCnt >= CODE888_SERVER_LIST_LIMIT then
      Exit;
    if not Entries[I].IsDir then
      Continue;
    if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
      Continue;
    { 子目录 = workspace-key；枚举失败不炸列表（下一 key 继续） }
    try
      Metas := ListSessions(AHome, Entries[I].Name, True);
    except
      on E: Exception do
        Continue;
    end;
    for J := 0 to High(Metas) do
    begin
      if SnapCnt >= CODE888_SERVER_LIST_LIMIT then
        Exit;
      M := Metas[J];
      if SessionIdInSnap(SnapIds, SnapCnt, M.Id) then
        Continue;
      if SnapCnt >= Length(SnapIds) then
      begin
        SetLength(SnapIds, SnapCnt + 1);
        SetLength(SnapTexts, SnapCnt + 1);
        SetLength(SnapWs, SnapCnt + 1);
        SetLength(SnapStatus, SnapCnt + 1);
      end;
      SnapIds[SnapCnt] := M.Id;
      { L3/T7：与内存行同单源（首 user → Title；磁盘侧首=user 即末条 user）。 }
      SnapTexts[SnapCnt] := ListFirstText('', M.LastUserText, M.Title);
      SnapWs[SnapCnt] := M.WorkspaceKey;
      if SnapWs[SnapCnt] = '' then
        SnapWs[SnapCnt] := Entries[I].Name;
      SnapStatus[SnapCnt] := 'idle';
      Inc(SnapCnt);
    end;
  end;
end;

{ 快照 id 存在性（线性扫；快照恒 ≤64，短数组线性最简无索引负担） }
function TAgentServer.SessionIdInSnap(const SnapIds: TStringArray;
  const SnapCnt: Integer; const AId: string): Boolean;
var
  K: Integer;
begin
  Result := False;
  for K := 0 to SnapCnt - 1 do
    if SnapIds[K] = AId then
      Exit(True);
end;

{ 本 server 内存有柄与否（nil-Sess 行也算有位——内存赢，不让磁盘覆盖） }
function TAgentServer.SessionHasHandle(const AId: string): Boolean;
begin
  Result := Sessions.AcquireExisting(AId) <> nil;
end;

{ L3/T5 replay id 单源（默认 'rm'+cursor；调用方Opaque，非 rm 形走回退分支）。 }
function ReplayIdForCursor(ACursor: Int64): string;
begin
  Result := 'rm' + IntToStr(ACursor);
end;

{ L3/T1 turn 耗时毫秒（StartTick=0 即未计时，返 0 不污染峰值）。 }
function TurnElapsedMs(AStartTick: QWord): Int64;
var
  NowMs: QWord;
begin
  if AStartTick = 0 then
    Exit(0);
  NowMs := QWord(GetTickCount64);
  if NowMs >= AStartTick then
    Result := Int64(NowMs - AStartTick)
  else
    Result := 0;
end;

{ L3/T1：排队三信号快照（只读不阻塞）。 }
function TAgentServer.QueueFieldsFor(const ASessId: string; AConsumed: Int64;
  out APosition, AWaitMs, AOrder: Int64; out ACanCancel: Boolean): Boolean;
var
  Depth, Peak: Int64;
begin
  APosition := -1;
  AWaitMs := 0;
  AOrder := AConsumed;
  ACanCancel := True;
  Result := True;
  if (ASessId = '') or (FGates = nil) then
    Exit;
  Depth := FGates.QueueDepth(ASessId);
  Peak := FGates.TurnPeakMs;
  if Depth > 0 then
    APosition := Depth - 1
  else
    APosition := -1;
  AWaitMs := QueueWaitEstimateMs(APosition, Peak);
  AOrder := SteerEffectiveOrder(AConsumed, Depth);
  if AOrder < 0 then
    AOrder := AConsumed;
  { 三元齐备才算就绪；未就绪仍回显缺省（不半报：位/wait/order 全给，调用方
    以 position=-1 判空闲）。 }
  if not QueueSignalsReady(APosition, AWaitMs, ACanCancel) then
  begin
    if APosition < 0 then
    begin
      AWaitMs := 0;
      AOrder := AConsumed;
    end;
  end;
end;

{ S1：已消费数快照（短临界；缺席即 0，不抛）。 }
function TAgentServer.LoadedEventsOf(const ASessId: string): Int64;
var
  Owner: IServerSessionOwner;
  Pin: ILockGuard;
begin
  Result := 0;
  if ASessId = '' then
    Exit;
  Owner := Sessions.AcquireExisting(ASessId);
  if Owner = nil then Exit;
  Pin := Owner.PinRead;
  Result := Owner.EventCount;
end;

{ S1：门闩释放后尾位帧（现算现推；调用方节流）。 }
procedure TAgentServer.EmitQueueTail(const ASessId: string);
var
  P, W, O: Int64;
  C: Boolean;
begin
  if ASessId = '' then
    Exit;
  QueueFieldsFor(ASessId, LoadedEventsOf(ASessId), P, W, O, C);
  EmitQueueChanged(ASessId, P, W, O, C);
end;

{ L3/T1：排队推进事件。 }
procedure TAgentServer.EmitQueueChanged(const ASessId: string;
  APosition, AWaitMs, AOrder: Int64; ACanCancel: Boolean);
var
  B: IJsonBuilder;
begin
  if ASessId = '' then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('position');
  B.Int(APosition);
  B.Key('waitMs');
  B.Int(AWaitMs);
  B.Key('canCancel');
  B.Bool(ACanCancel);
  B.Key('order');
  B.Int(AOrder);
  B.EndObject;
  EmitEvent(ASessId, 'queue-changed', B.ToString);
end;

{ L3/T3：取消归因 owner。 }
function TAgentServer.CancelOwner: string;
begin
  if IsFollower then
    Result := 'follower'
  else
    Result := 'leader';
end;

{ L3/T7：列表首条单源。 }
function TAgentServer.ListFirstText(const AFirstUser, ALastUser,
  ATitle: string): string;
begin
  if AFirstUser <> '' then
    Exit(AFirstUser);
  if ALastUser <> '' then
    Exit(ALastUser);
  Result := ATitle;
end;

function TAgentServer.HandleControl(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  var AStop: Boolean): Boolean;
var
  B: IJsonBuilder;
  SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
  SnapCnt: Integer;
  LNow: Int64;
  NStats: TNotifyStats;
  NSkip: TNotifySkip;
  NFail: TNotifyFailure;
begin
  Result := False;
  if Copy(AMsg.Method, 1, Length(CONTROL_PREFIX)) <> CONTROL_PREFIX then
    Exit;
  Result := True;
  if AMsg.Method = CONTROL_PREFIX + 'ping' then
  begin
    RespondResult(AMsg, '"pong"', AResponse, AHasResponse);
    Exit;
  end;
  if AMsg.Method = CONTROL_PREFIX + 'status' then
  begin
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('version');
    B.Str(CODE888_VERSION);
    B.Key('authed');
    B.Bool(FAuthed);
    B.Key('sessions');
    B.BeginArray;
    LNow := Int64(GetTickCount64);
    SnapshotSessions(SnapIds, SnapTexts, SnapWs, SnapStatus, SnapCnt);
    AppendSupersetRows(B, SnapIds, SnapTexts, SnapWs, SnapStatus, SnapCnt, LNow);
    B.EndArray;
    B.Key('subscribed');
    FSubMut.Acquire;
    try
      B.Bool((Length(FSubKinds) > 0) or (Length(FSubSessionIds) > 0));
    finally
      FSubMut.Release;
    end;
    { MC5 观测面（加性；回答「为什么没收到通知」——state + 逐原因计数）。 }
    B.Key('notify');
    B.BeginObject;
    B.Key('state');
    B.Str(NotifyStateSnapshotNamed);
    NStats := NotifyStatsSnapshot;
    B.Key('sessions');
    B.Int(NStats.Sessions);
    B.Key('sent');
    B.Int(NStats.SentTotal);
    B.Key('suppressed');
    B.Int(NStats.SuppressedTotal);
    B.Key('evictions');
    B.Int(NStats.Evictions);
    B.Key('failed');
    B.Int(NStats.FailedTotal);
    B.Key('pending');
    B.Int(NStats.PendingCount);
    B.Key('pending_dropped');
    B.Int(NStats.PendingDropped);
    B.Key('retry_exhausted');
    B.Int(NStats.RetryExhausted);
    B.Key('failures');
    B.BeginObject;
    for NFail := Low(TNotifyFailure) to High(TNotifyFailure) do
      if (NFail <> nfDelivered) and (NFail <> nfNone) then
      begin
        B.Key(NotifyFailureName(NFail));
        B.Int(NStats.Failures[NFail]);
      end;
    B.EndObject;
    B.Key('skips');
    B.BeginObject;
    for NSkip := Low(TNotifySkip) to High(TNotifySkip) do
      if NSkip <> nsSend then
      begin
        B.Key(NotifySkipName(NSkip));
        B.Int(NStats.Skips[NSkip]);
      end;
    B.EndObject;
    B.EndObject;
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;
  if AMsg.Method = CONTROL_PREFIX + 'shutdown' then
  begin
    RespondResult(AMsg, 'null', AResponse, AHasResponse);
    AStop := True;
  end;
end;

function TAgentServer.HandleDocuments(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
var
  B: IJsonBuilder;
  I: Integer;
  DocsSnap: TAgentOpenDocumentArray;
begin
  Result := False;
  if AMsg.Method <> 'code888/documents' then
    Exit;
  Result := True;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('documents');
  B.BeginArray;
  DocsSnap := FDocStore.Snapshot;
  for I := 0 to High(DocsSnap) do
  begin
    B.BeginObject;
    B.Key('uri');
    B.Str(DocsSnap[I].Uri);
    B.Key('length');
    B.Int(Length(DocsSnap[I].Text));
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

{ Wave 4 刀 16：扩展面三方法实现 }

function TAgentServer.HandleCommandsList(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  RootV: TJsonValue;
  Root: string;
begin
  Result := False;
  if AMsg.Method <> 'code888/commands/list' then
    Exit;
  Result := True;
  Root := '';
  if P.IsValid and P.IsObject then
  begin
    RootV := P.ObjectGet('root');
    if RootV.IsValid and (RootV.Kind = jnkString) then
      Root := RootV.AsStr.ToString;
  end;
  RespondResult(AMsg, CommandsToJson(CommandsForRoot(Root)),
    AResponse, AHasResponse);
end;

function TAgentServer.HandleIdeContext(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  Ctx: TIdeContext;
  Err: string;
begin
  Result := False;
  if AMsg.Method <> METHOD_IDE_CONTEXT then
    Exit;
  Result := True;
  if not ParseIdeContext(P, Ctx, Err) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse);
    Exit;
  end;
  { server 级最近推送（文档存储同锁；消费注入 turn 后移） }
  FTableMut.Acquire;
  try
    FIdeContext := Ctx;
  finally
    FTableMut.Release;
  end;
  RespondResult(AMsg, '{"ok":true}', AResponse, AHasResponse);
end;

function TAgentServer.HandleIdeContextGet(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
var
  Ctx: TIdeContext;
begin
  Result := False;
  if AMsg.Method <> METHOD_IDE_CONTEXT_GET then
    Exit;
  Result := True;
  FTableMut.Acquire;
  try
    Ctx := FIdeContext;
  finally
    FTableMut.Release;
  end;
  RespondResult(AMsg, IdeContextToJson(Ctx), AResponse, AHasResponse);
end;

{ Wave 4 刀 18：脱敏导出实现（本地读，无网络面；link 恒过三态门） }

function TAgentServer.HandleSessionExport(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  SessId, Doc, Err, DestS: string;
  Sanitize: Boolean;
  Dest: TExportDestination;
  V: TJsonValue;
begin
  Result := False;
  if AMsg.Method <> 'code888/session/export' then
    Exit;
  Result := True;
  SessId := '';
  Sanitize := True;
  Dest := edFile;
  if P.IsValid and P.IsObject then
  begin
    V := P.ObjectGet('sessionId');
    if V.IsValid and (V.Kind = jnkString) then
      SessId := V.AsStr.ToString;
    V := P.ObjectGet('sanitize');
    if V.IsValid and (V.Kind = jnkBool) then
      Sanitize := V.AsBool;
    V := P.ObjectGet('destination');
    if V.IsValid and (V.Kind = jnkString) then
    begin
      DestS := V.AsStr.ToString;
      if DestS = 'link' then
        Dest := edLink
      else if (DestS <> '') and (DestS <> 'file') then
      begin
        RespondError(AMsg, JSONRPC_INVALID_PARAMS,
          'unknown destination: ' + DestS, AResponse, AHasResponse);
        Exit;
      end;
    end;
  end;
  if SessId = '' then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      ServerSessionIdRequiredText, AResponse, AHasResponse);
    Exit;
  end;
  if not ExportSessionToJson(FHome, SessId, Sanitize, Dest,
    EffectiveShareMode(''), Doc, Err) then
  begin
    if ExportErrIsRefused(Err) then
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse)
    else if ExportErrIsNotFound(Err) then
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse)
    else
      RespondError(AMsg, JSONRPC_INTERNAL_ERROR, Err, AResponse, AHasResponse);
    Exit;
  end;
  RespondResult(AMsg, Doc, AResponse, AHasResponse);
end;

{ L2-4：daemon 生效档位查询实现（`code888/permission/rules`，无参）。
  口径 = daemon 自身装配单源（PermissionProfileFromConfig + 默认上下文，
  与 SetToolsEnabled 装配同源；CLI 本地形走同一函数族，见 cli.support）。
  CLI override 旗（--allow/--deny/--profile）是本地审计意图，不经 RPC
  （见 CliPermissionRules），故本方法无参即完备，不收 override。 }
function TAgentServer.HandlePermissionRules(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
var
  B: IJsonBuilder;
  Ctx: TPermissionContext;
begin
  Result := False;
  if AMsg.Method <> 'code888/permission/rules' then
    Exit;
  Result := True;
  Ctx := code888.runtime.env.BuildDefaultPermissionContext(
    code888.runtime.env.PermissionProfileFromConfig(FConfig), FConfig);
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('rules');
  B.Str(ExportPermRules(Ctx));
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

function TAgentServer.HandleSessionCreate(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  IdV, RootV: TJsonValue;
  SessId, Root, WtId: string;
  ReqProfile, ReqSandbox, IdErr, CmdId, RKey, RVal: string;
  CmdV: TJsonValue;
  Ent: Integer;
  B: IJsonBuilder;
  LTicket: Int64;
  Operation: IServerSessionOperation;
begin
  Result := False;
  if AMsg.Method <> 'code888/session/create' then
    Exit;
  Result := True;
  SessId := '';
  IdV := P.ObjectGet('id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    SessId := IdV.AsStr.ToString;
  Root := '';
  RootV := P.ObjectGet('root');
  if RootV.IsValid and (RootV.Kind = jnkString) then
    Root := RootV.AsStr.ToString;
  WtId := '';
  IdV := P.ObjectGet('worktree_id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    WtId := IdV.AsStr.ToString;
  if not ParseIdentityParams(P, ReqProfile, ReqSandbox, IdErr) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
    Exit;
  end;
  if not ValidateSessionRoot(Root, IdErr) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
    Exit;
  end;
  if not ValidateIdentityPolicy(FLocalTransport, ReqProfile, ReqSandbox, IdErr) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
    Exit;
  end;
  CmdId := '';
  CmdV := P.ObjectGet('command_id');
  if CmdV.IsValid and (CmdV.Kind = jnkString) then
    CmdId := CmdV.AsStr.ToString;
  RKey := FAuthToken + '|' + CmdId;
  if (CmdId <> '') and ReceiptLookup(RKey, RVal) then
  begin
    RespondResult(AMsg, RVal, AResponse, AHasResponse);
    Exit;
  end;
  if SessId = '' then
  begin
    { 随机 hex 优先（不可预测、防并发碰撞）；熵源不可用时回退 tick 拼盘 }
    try
      SessId := 'srv-' + RandomHexToken;
    except
      SessId := 'srv-' + IntToStr(GetTickCount64 mod 1000000);
    end;
  end;
  LTicket := -1;
  if FGates <> nil then
    LTicket := FGates.AcquireTicket(SessId);
  try
    Ent := CreateOrGet(SessId, Root, (ReqProfile <> '') or (ReqSandbox <> ''));
    if Ent < 0 then
    begin
      { FEntries 满表 fail-closed（-1 sentinel；同 INVALID_PARAMS 形，不新码；
        finally 照常 ReleaseIfHead）。 }
      RespondError(AMsg, JSONRPC_INVALID_PARAMS,
        ServerSessionTableFullText, AResponse, AHasResponse);
      Exit;
    end;
    if not LeaseOwner(Ent).TryBeginOperation(Operation) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, 'session is busy or shutting down',
        AResponse, AHasResponse);
      Exit;
    end;
    Operation.LockForExecution;
    if ((ReqProfile <> '') or (ReqSandbox <> '')) and
       (not ApplyExplicitIdentity(Ent, SessId, ReqProfile, ReqSandbox, IdErr)) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
      Exit;
    end;
    if WtId <> '' then
    begin
      try
        if EntrySession(Ent).BoundWorktreeId <> WtId then
          EntrySession(Ent).BindWorktree(WtId);
      except
        on E: EInvalidArgument do
        begin
          RespondError(AMsg, JSONRPC_INVALID_PARAMS,
            E.Message, AResponse, AHasResponse);
          Exit;
        end;
        on E: ESessionError do
        begin
          RespondError(AMsg, JSONRPC_INVALID_PARAMS,
            E.Message, AResponse, AHasResponse);
          Exit;
        end;
      end;
    end;
    WtId := EntrySession(Ent).BoundWorktreeId;
  finally
    Operation := nil;
    if FGates <> nil then
      FGates.ReleaseIfHead(SessId, LTicket);
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('id');
  B.Str(SessId);
  B.Key('bound_worktree_id');
  B.Str(WtId);
  B.EndObject;
  if CmdId <> '' then
    ReceiptStore(RKey, B.ToString);
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

function TAgentServer.HandleSessionLoad(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  IdV: TJsonValue;
  SessId, BeforeMid, OutId, Key, Root: string;
  LTicket: Int64;
  N: Integer;
  Sess: TSession;
  Local: TAgentEntry;
  Registry: IServerSessionRegistry;
  Owner: IServerSessionOwner;
  Builder: TServerSessionBuilder;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/session/load' then
    Exit;
  Result := True;
  SessId := '';
  IdV := P.ObjectGet('id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    SessId := IdV.AsStr.ToString;
  if SessId = '' then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'id is required', AResponse, AHasResponse);
    Exit;
  end;
  BeforeMid := '';
  IdV := P.ObjectGet('beforeMessageId');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    BeforeMid := IdV.AsStr.ToString;
  LTicket := -1;
  try
    try
      Registry := Sessions;
      OutId := SessId;
      Sess := nil;
      Local := Default(TAgentEntry);
      try
        Owner := Registry.AcquireExisting(SessId);
        { Attaching an already published owner only adds this connection's
          lease. Waiting for its running turn would prevent a reconnecting
          controller from reaching state/cancel. Cold load and fork still
          serialize their disk/runtime work under the original session gate. }
        if ((Owner = nil) or (BeforeMid <> '')) and (FGates <> nil) then
        begin
          LTicket := FGates.AcquireTicket(SessId);
          Owner := Registry.AcquireExisting(SessId);
        end;
        if Owner <> nil then
          Root := Owner.Root
        else
        begin
          Key := FindDiskWorkspaceKey(SessId);
          if Key = '' then raise ESessionError.Create(ServerUnknownSessionText(SessId));
          if Key = EncodeWorkspaceKey('') then Root := '' else Root := UrlDecode(Key);
        end;
        if BeforeMid <> '' then
        begin
          { Reject ambiguous source identities before the session facade resolves it. }
          FindDiskWorkspaceKey(SessId);
          Sess := ForkSession(FHome, SessId, BeforeMid);
          OutId := Sess.Id;
          Root := Sess.Root;
          Local.FId := OutId;
          Local.FSess := Sess;
          Sess := nil;
          Builder := function: IServerSessionPayload
            begin
              Local.FRt := TRuntime.Create;
              BindLocal(Local);
              Result := Registry.AdoptPayload(Local.FSess, Local.FRt, Local.FHooks);
            end;
          Owner := Registry.AcquireOrCreate(OutId, Root, Builder);
          Builder := nil;
          N := LeaseEntry(Owner);
        end
        else
        begin
          if Owner = nil then N := CreateOrGet(SessId, Root)
          else N := LeaseEntry(Owner);
        end;
        if N < 0 then raise ESessionError.Create(ServerSessionTableFullText);
      finally
        Builder := nil;
        FreeLocal(Local);
        Sess.Free;
      end;
    except
      on E: ESessionNotFound do
      begin
        RespondError(AMsg, JSONRPC_INVALID_PARAMS,
          ServerUnknownSessionText(SessId), AResponse, AHasResponse);
        Exit;
      end;
      on E: ESessionError do
      begin
        RespondError(AMsg, JSONRPC_INVALID_PARAMS,
          E.Message, AResponse, AHasResponse);
        Exit;
      end;
    end;
  finally
    if (FGates <> nil) and (LTicket >= 0) then
      FGates.ReleaseIfHead(SessId, LTicket);
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('id');
  B.Str(OutId);
  if BeforeMid <> '' then
  begin
    B.Key('parent');
    B.Str(SessId);
  end;
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

function TAgentServer.HandleTurnCancel(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const Ent: TAgentEntryHandle): Boolean;
var
  Owner, SessId: string;
  Operation: IServerSessionOperation;
  SessionOwner: IServerSessionOwner;
begin
  Result := False;
  if AMsg.Method <> 'code888/turn/cancel' then
    Exit;
  Result := True;
  { L3/T2+T3：双路径取消——排队挂起（确有等待者才挂，无等待者不挂，
    防下一 turn 误食 stale）+ 在飞打断（既有语义不变）+ 归因留痕。
    响应恒 null 幂等（wire 不变）；归因经本端事件 + state 可查态双端可见。 }
  Owner := CancelOwner;
  SessId := LeaseOwner(Ent).Id;
  if FGates <> nil then
  begin
    FGates.RequestQueuedCancel(SessId, Owner);
    FGates.MarkCancelled(SessId, Owner);
    { L3/T3：跨端打断（广播命中本 session 全部运行登记，含对端连接实例；
      本实例在飞亦在登记中，一并命中；无登记即空转，幂等不变）。 }
    FGates.BroadcastCancel(SessId);
  end;
  { Runtime cancellation is thread safe; operation registration owns its lifetime. }
  SessionOwner := LeaseOwner(Ent);
  if (FSink = nil) and SessionOwner.TryBeginOperation(Operation) then
    EntryRuntime(Ent).Cancel
  else
    EntryRuntime(Ent).RequestCancel;
  { L3/T3：本端归因事件（仍只回本连接，S12 不变；对端经 state 轮询见态）。 }
  EmitEvent(SessId, 'turn-cancelled', '{"by":"' + Owner + '"}');
  RespondResult(AMsg, 'null', AResponse, AHasResponse);
end;

function TAgentServer.HandleSessionBind(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  IdV: TJsonValue;
  WtId: string;
  B: IJsonBuilder;
  LTicket: Int64;
  Operation: IServerSessionOperation;
begin
  Result := False;
  if AMsg.Method <> 'code888/session/bind' then
    Exit;
  Result := True;
  WtId := '';
  IdV := P.ObjectGet('worktree_id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    WtId := IdV.AsStr.ToString;
  if WtId = '' then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'worktree_id is required', AResponse, AHasResponse);
    Exit;
  end;
  LTicket := -1;
  if FGates <> nil then
    LTicket := FGates.AcquireTicket(SessId);
  try
    if not LeaseOwner(Ent).TryBeginOperation(Operation) then
      raise ESessionError.Create('session is busy or shutting down');
    Operation.LockForExecution;
    try
      if EntrySession(Ent).BoundWorktreeId <> WtId then
        EntrySession(Ent).BindWorktree(WtId);
    except
      on E: EInvalidArgument do
      begin
        RespondError(AMsg, JSONRPC_INVALID_PARAMS,
          E.Message, AResponse, AHasResponse);
        Exit;
      end;
      on E: ESessionError do
      begin
        RespondError(AMsg, JSONRPC_INVALID_PARAMS,
          E.Message, AResponse, AHasResponse);
        Exit;
      end;
    end;
    WtId := EntrySession(Ent).BoundWorktreeId;
  finally
    Operation := nil;
    if FGates <> nil then
      FGates.ReleaseIfHead(SessId, LTicket);
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('id');
  B.Str(SessId);
  B.Key('bound_worktree_id');
  B.Str(WtId);
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

function TAgentServer.HandleSessionUnbind(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const SessId: string; const Ent: TAgentEntryHandle): Boolean;
var
  B: IJsonBuilder;
  LTicket: Int64;
  Operation: IServerSessionOperation;
begin
  Result := False;
  if AMsg.Method <> 'code888/session/unbind' then
    Exit;
  Result := True;
  LTicket := -1;
  if FGates <> nil then
    LTicket := FGates.AcquireTicket(SessId);
  try
    if not LeaseOwner(Ent).TryBeginOperation(Operation) then
      raise ESessionError.Create('session is busy or shutting down');
    Operation.LockForExecution;
    EntrySession(Ent).UnbindWorktree;
  finally
    Operation := nil;
    if FGates <> nil then
      FGates.ReleaseIfHead(SessId, LTicket);
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('id');
  B.Str(SessId);
  B.Key('bound_worktree_id');
  B.Str('');
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

{ S2 双端审批仲裁：params {sessionId!, key!, approved!}（key=
  MakeApprovalKey(tool,input)，调用方 opaque 非空串）。
  首决 `{ok:true,first:true,approved}`；后到 `-32602` + data
  （`ApprovalSupersededData` 单源，形 `{"code":<码>,"retryable":false,"approved":<首决>}`）；
  表满 `-32002` + `retryable:true`（fail-closed）。
  跟随端可决（双端之第二端）；未知会话走 absent 三分码。
  MC1.4 K3：generation=turn 代际（owner.TurnGeneration 高水位）。在场且失配
  → `-32602` + `ApprovalStaleData`（approval-stale，先于 Claim 不录痕迹）；
  在场且匹配→按该代际 Claim（跨 turn 同键各槽独立）；缺席→盖当前代际
  （legacy 兼容，新旧端混用同槽仲裁）。 }
function TAgentServer.HandleApprovalDecide(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  KeyV, ApprovedV, GenV: TJsonValue;
  Key, Owner, Data: string;
  Approved, WinnerApproved: Boolean;
  Outcome: TApprovalClaimOutcome;
  Gen, CurGen: Int64;
  SessionOwner: IServerSessionOwner;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/approval/decide' then
    Exit;
  Result := True;
  Key := '';
  KeyV := P.ObjectGet('key');
  if KeyV.IsValid and (KeyV.Kind = jnkString) then
    Key := KeyV.AsStr.ToString;
  ApprovedV := P.ObjectGet('approved');
  if (Key = '') or (not ApprovedV.IsValid) or (not ApprovedV.IsBool) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'key and approved are required', AResponse, AHasResponse);
    Exit;
  end;
  Approved := ApprovedV.AsBool;
  { MC1.4 K3：当前 turn 代际取 owner.TurnGeneration（turn token 高水位；
    state/bind/cancel 推裸 FToken 不推此值）；nil owner 防御路径→0。 }
  SessionOwner := LeaseOwner(Ent);
  if SessionOwner <> nil then
    CurGen := SessionOwner.TurnGeneration
  else
    CurGen := 0;
  { 缺席→盖当前代际（legacy 客户端无代际表达；盖当前保新旧端同槽首决赢）。 }
  Gen := CurGen;
  GenV := P.ObjectGet('generation');
  if GenV.IsValid then
  begin
    if GenV.Kind <> jnkInt then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS,
        'generation must be an integer', AResponse, AHasResponse);
      Exit;
    end;
    Gen := GenV.AsInt;
    if Gen <> CurGen then
    begin
      { stale 类型化拒绝先于 Claim：旧审批对新 turn 请求无效，不录痕迹。 }
      AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
        'approval belongs to a stale turn generation', ApprovalStaleData);
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
      Exit;
    end;
  end;
  if IsFollower then
    Owner := 'follower'
  else
    Owner := 'leader';
  Outcome := FApprovals.Claim(SessId, Key, Gen, Owner, Approved, WinnerApproved);
  case Outcome of
    acoFirst:
      begin
        B := JsonBuilder(32);
        B.BeginObject;
        B.Key('ok');
        B.Bool(True);
        B.Key('first');
        B.Bool(True);
        B.Key('approved');
        B.Bool(Approved);
        B.EndObject;
        RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
        { L5-① T1 approval 首决 tap（hub 只透传首决帧；best-effort，
          异常吞掉保响应路，满忽略；仲裁语义零变；后到 superseded/shed 不 tap）。 }
        try
          if AMsg.IdIsInt then
            Data := IntToStr(AMsg.IdInt)
          else
            Data := AMsg.IdStr;
          RelayLinkEnqueueResponse(Data, MakeEnvelope(kEnvelopeOpApproval, B.ToString, Data));
        except
          on E: Exception do ;
        end;
      end;
    acoSuperseded:
      begin
        { P2-77 后到数据走 ApprovalSupersededData 单源（与 shed 分支
          `ApprovalShedData` 同形；wire 逐字节不变）。 }
        Data := ApprovalSupersededData(WinnerApproved);
        AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
          'approval already decided by first end', Data);
        CopyJsonRpcId(AMsg, AResponse);
        AHasResponse := True;
      end;
  else
    begin
      { S3：shed 数据经 ApprovalShedData 单源（码值逐字节冻结）。 }
      AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_SERVER_BUSY,
        'server busy; approval table shed (retryable)',
        ApprovalShedData);
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
    end;
  end;
end;

procedure TAgentServer.ReinstallBreakpoints(const ASessId: string;
  ARt: TRuntime);
begin
  { 表内自锁快照；缺席即空 registry；锁外调 runner。 }
  if ARt <> nil then
    ARt.SetBreakpoints(FBreakpoints.Snapshot(ASessId));
end;

{ P3-bpui1 忙态只读判定（IsHeld 只读不占席；TryEnter 禁用于检查；
  FGates=nil 即测试直连无门，恒不忙）。 }
function TAgentServer.BreakpointBusy(const ASessId: string): Boolean;
begin
  Result := (FGates <> nil) and FGates.IsHeld(ASessId);
end;

function TAgentServer.HandleBreakpointSet(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  IdV, ToolV, InputV, EnV: TJsonValue;
  Id, Tool, Input, Key: string;
  Enabled: Boolean;
  Rt: TRuntime;
  Operation: IServerSessionOperation;
begin
  Result := False;
  if AMsg.Method <> 'code888/breakpoint/set' then
    Exit;
  Result := True;
  Id := '';
  Tool := '';
  Input := '';
  IdV := P.ObjectGet('id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    Id := IdV.AsStr.ToString;
  ToolV := P.ObjectGet('tool');
  if ToolV.IsValid and (ToolV.Kind = jnkString) then
    Tool := ToolV.AsStr.ToString;
  InputV := P.ObjectGet('input');
  if InputV.IsValid then
  begin
    if InputV.Kind <> jnkString then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS,
        'input must be string', AResponse, AHasResponse);
      Exit;
    end;
    Input := InputV.AsStr.ToString;
  end;
  Enabled := True;
  EnV := P.ObjectGet('enabled');
  if EnV.IsValid then
  begin
    if EnV.Kind <> jnkBool then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS,
        'enabled must be boolean', AResponse, AHasResponse);
      Exit;
    end;
    Enabled := EnV.AsBool;
  end;
  if (Id = '') or (Tool = '') then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'id and tool are required', AResponse, AHasResponse);
    Exit;
  end;
  { key 服务端单源生成（P2-18：input 缺席/空即 tool-name-only 名键，
    命中该 tool 全调用；客户端禁重序列化，空白/字段序漂移防漏命中）。 }
  Key := BreakpointServerKeyOf(Tool, Input);
  if BreakpointBusy(SessId) or (not LeaseOwner(Ent).TryBeginOperation(Operation)) then
  begin
    AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
      code888.server.breakpoint.kBreakpointBusyNote, BreakpointBusyData);
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;
  { 封顶即 shed（表内判定；同 Id 覆盖不增行不触顶）。 }
  if not FBreakpoints.SetPoint(SessId, Id, Key, Enabled) then
  begin
    AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_SERVER_BUSY,
      code888.server.breakpoint.kBreakpointShedNote, BreakpointShedData);
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;
  { 快照重装进 entry Rt（表内自锁；runner 侧 turn 外无并发写）。 }
  FTableMut.Acquire;
  try
    Rt := FEntries[Ent].Rt;
  finally
    FTableMut.Release;
  end;
  if Rt <> nil then
    Rt.SetBreakpoints(FBreakpoints.Snapshot(SessId));
  RespondResult(AMsg, '{"ok":true}', AResponse, AHasResponse);
end;

{ R-B41：always 授权列表（只读；忙态可查，与 jobs/list 同形）。
  会话/装配缺席即空表（空表是有效答案，不报错）。 }
function TAgentServer.HandlePermissionAlwaysList(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  I: Integer;
  LKeys: TApprovalKeyArray;
  LRt: TRuntime;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/permission/always/list' then
    Exit;
  Result := True;
  if P.IsValid then ;
  if SessId = '' then
  begin
    RespondError(AMsg, -32602, 'session id required', AResponse, AHasResponse);
    Exit;
  end;
  FTableMut.Acquire;
  try
    LRt := FEntries[Ent].Rt;
  finally
    FTableMut.Release;
  end;
  LKeys := nil;
  if LRt = nil then
  begin
    { R-B49（防御）：未装配会话不伪装成「空表」。当前 Ent 由 session/create
      装配后 Rt 恒非 nil，正常流程不可达；此分支防的是将来会话表结构与
      生命周期变化（以及测试夹具手工塞 Ent）时的静默错误。 }
    RespondError(AMsg, -32602, 'unknown session', AResponse, AHasResponse);
    Exit;
  end;
  { R-B44：原子键集读取（Get→改→Set 会覆盖并发 turn 写入）。 }
  LKeys := LRt.Assembly.ApprovalAlwaysKeys;
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('grants');
  B.BeginArray;
  for I := 0 to High(LKeys) do
    B.Str(LKeys[I]);
  B.EndArray;
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

{ R-B41：always 撤销（index 0=全清，n=第 n 条 1-based）。
  坏参/越界 fail-closed -32602；回 `{"removed":n}`。 }
function TAgentServer.HandlePermissionAlwaysClear(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  LIdxV: TJsonValue;
  LIdx, LRemoved: Integer;
  LOk: Boolean;
  LRt: TRuntime;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/permission/always/clear' then
    Exit;
  Result := True;
  if SessId = '' then
  begin
    RespondError(AMsg, -32602, 'session id required', AResponse, AHasResponse);
    Exit;
  end;
  LIdx := -1;
  if P.IsValid and P.IsObject then
  begin
    LIdxV := P.ObjectGet('index');
    if LIdxV.IsValid and (LIdxV.Kind = jnkInt) then
      LIdx := LIdxV.AsInt;
  end;
  if LIdx < 0 then
  begin
    RespondError(AMsg, -32602, 'index must be >= 0', AResponse, AHasResponse);
    Exit;
  end;
  FTableMut.Acquire;
  try
    LRt := FEntries[Ent].Rt;
  finally
    FTableMut.Release;
  end;
  LRemoved := 0;
  LOk := False;
  if LRt = nil then
  begin
    { R-B49（防御）：未装配会话必须报错。若删掉本分支，`LOk` 会保持
      未初始化（out 参数不保证清零）而被 `if not LOk` 读到栈残值 → 可能
      假成功返回 {"removed":0}。同 list：当前正常流程不可达（Ent 装配后
      Rt 恒非 nil），属防御性守卫，不是已复现的现场 bug。 }
    RespondError(AMsg, -32602, 'unknown session', AResponse, AHasResponse);
    Exit;
  end;
  { R-B46：Ex 版直接判别越界（不再靠只读预检猜，消除两段之间的窗口）。 }
  LRemoved := LRt.Assembly.ClearApprovalAlwaysAtEx(LIdx, LOk);
  if not LOk then
  begin
    RespondError(AMsg, -32602, 'no such grant', AResponse, AHasResponse);
    Exit;
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('removed');
  B.Int(LRemoved);
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

function TAgentServer.HandleBreakpointClear(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  IdV: TJsonValue;
  Id: string;
  Rt: TRuntime;
  Operation: IServerSessionOperation;
begin
  Result := False;
  if AMsg.Method <> 'code888/breakpoint/clear' then
    Exit;
  Result := True;
  Id := '';
  IdV := P.ObjectGet('id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    Id := IdV.AsStr.ToString;
  if Id = '' then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'id is required', AResponse, AHasResponse);
    Exit;
  end;
  if BreakpointBusy(SessId) or (not LeaseOwner(Ent).TryBeginOperation(Operation)) then
  begin
    AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
      code888.server.breakpoint.kBreakpointBusyNote, BreakpointBusyData);
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;
  { 幂等：无此 id 仍 ok（CancelJob 先例）。 }
  FBreakpoints.ClearPoint(SessId, Id);
  FTableMut.Acquire;
  try
    Rt := FEntries[Ent].Rt;
  finally
    FTableMut.Release;
  end;
  if Rt <> nil then
    Rt.SetBreakpoints(FBreakpoints.Snapshot(SessId));
  RespondResult(AMsg, '{"ok":true}', AResponse, AHasResponse);
end;

function TAgentServer.HandleBreakpointList(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  I: Integer;
  L: TBreakpointArray;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/breakpoint/list' then
    Exit;
  Result := True;
  { 只读放行（忙态可查；P/Ent 未用，签名与三方法同形；引用防未用提示）。 }
  if P.IsValid then ;
  if Ent < -1 then ;
  L := FBreakpoints.ListPoints(SessId);
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('breakpoints');
  B.BeginArray;
  for I := 0 to High(L) do
  begin
    B.BeginObject;
    B.Key('id');
    B.Str(L[I].Id);
    B.Key('enabled');
    B.Bool(L[I].Enabled);
    B.Key('key');
    B.Str(L[I].ApprovalKey);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
end;

{ P2-8 jobs 只读面实现（见类注）：entry Rt.Jobs.Snapshots 单锁值拷贝；
  只读放行（忙态可查，与 BreakpointList 同形）；行文 `JobStateToStr`
  单源（状态串与 runtime 落轨载荷同值）；空表即 `jobs:[]`，不抛。 }
function TAgentServer.HandleJobsList(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  J: Integer;
  JL: TJobSnapshotArray;
  JB: IJsonBuilder;
  JRt: TRuntime;
begin
  Result := False;
  if AMsg.Method <> 'code888/jobs/list' then
    Exit;
  Result := True;
  { 只读放行（忙态可查；P 未用，签名与断点三方法同形）。 }
  if P.IsValid then ;
  FTableMut.Acquire;
  try
    JRt := FEntries[Ent].Rt;
  finally
    FTableMut.Release;
  end;
  if JRt = nil then
    JL := nil
  else
    JL := JRt.Jobs.Snapshots;
  JB := JsonBuilder(64);
  JB.BeginObject;
  JB.Key('jobs');
  JB.BeginArray;
  for J := 0 to High(JL) do
  begin
    JB.BeginObject;
    JB.Key('id');
    JB.Str(JL[J].Id);
    JB.Key('state');
    JB.Str(JobStateToStr(JL[J].State));
    JB.Key('beat');
    JB.Int(JL[J].Beat);
    JB.Key('recorded');
    JB.Bool(JL[J].Recorded);
    JB.EndObject;
  end;
  JB.EndArray;
  JB.EndObject;
  RespondResult(AMsg, JB.ToString, AResponse, AHasResponse);
end;

{ P3-bpui2 逐次命中裁决：params {sessionId!, id!, approved!}（id=断点 Id）。
  首决 `{ok:true,first:true,approved}`；后到 `-32602` + data
  （`ApprovalSupersededData` 单源；与 approval 双端同形）；无在飞命中（超时摘除后迟到/从未命中）`-32602` +
  `BreakpointExpiredData` 单源（重跑 turn 即重命中，
  重决无意义）。跟随端可决（双端之第二端）；未知会话走 absent 三分码；
  缺参 `-32602`。本方法**不过 session gate**——turn 持门等待中他端可决；
  state/get 只读分支不变。 }
function TAgentServer.HandleBreakpointDecide(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  IdV, ApprovedV: TJsonValue;
  Id, Owner, Data: string;
  Approved, WinnerApproved: Boolean;
  Outcome: TBreakpointDecideOutcome;
  B: IJsonBuilder;
begin
  Result := False;
  if AMsg.Method <> 'code888/breakpoint/decide' then
    Exit;
  Result := True;
  { P/Ent 未用（不过门不占席；签名与四方法同形，引用防未用提示）。 }
  if P.IsValid then ;
  if Ent < -1 then ;
  Id := '';
  IdV := P.ObjectGet('id');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    Id := IdV.AsStr.ToString;
  ApprovedV := P.ObjectGet('approved');
  if (Id = '') or (not ApprovedV.IsValid) or (not ApprovedV.IsBool) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'id and approved are required', AResponse, AHasResponse);
    Exit;
  end;
  Approved := ApprovedV.AsBool;
  if IsFollower then
    Owner := 'follower'
  else
    Owner := 'leader';
  if Owner = '' then ;
  Outcome := FBreakpoints.DecideHit(SessId, Id, Approved, WinnerApproved);
  case Outcome of
    bdoFirst:
      begin
        B := JsonBuilder(32);
        B.BeginObject;
        B.Key('ok');
        B.Bool(True);
        B.Key('first');
        B.Bool(True);
        B.Key('approved');
        B.Bool(Approved);
        B.EndObject;
        RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
      end;
    bdoSuperseded:
      begin
        Data := BreakpointSupersededData(WinnerApproved);
        AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
          'breakpoint already decided by first end', Data);
        CopyJsonRpcId(AMsg, AResponse);
        AHasResponse := True;
      end;
  else
    begin
      Data := BreakpointExpiredData;
      AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
        'no pending breakpoint hit (expired)', Data);
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
    end;
  end;
end;

{ M12 S8: 可选 files 注入——S7 文档表内已打开文档拼入 prompt；未打开跳过。
  开文档经 GetOpenDocText 锁内重读（didClose 并发安全）；未打开走磁盘回退
  （仅 root 内 file://）；单文件 32KB 截断 + 次 turn 总预算封顶；
  零注入时 Result 即 BaseText（零拷贝），否则 Builder 摊还追加。 }
function TAgentServer.BuildInjectedText(const P: TJsonValue;
  const Ent: TAgentEntryHandle; const BaseText: string;
  out Injected: Integer): string;
var
  IdV, Idx: TJsonValue;
  Snapshot: TSessionSnapshot;
  InjB: IStringBuilder;
  UriStr, PathStr, DocText, FragText, FileText, RootReal: string;
  InjectedBytes, DocIdx, FileLen, DocLen, I: Integer;
begin
  Injected := 0;
  InjectedBytes := 0;
  InjB := nil;
  Result := BaseText;
  IdV := P.ObjectGet('files');
  if not (IdV.IsValid and (IdV.Kind = jnkArray)) then
    Exit;
  for I := 0 to IdV.ArrayLen - 1 do
  begin
    Idx := IdV.ArrayGet(I);
    if not (Idx.IsValid and (Idx.Kind = jnkString)) then
      Continue;
    UriStr := Idx.AsStr.ToString;
    DocIdx := FindDoc(UriStr);
    if DocIdx < 0 then
    begin
      { M12 S9: 未打开文档 → 磁盘回退（仅 root 内；file:// 解析）}
      if Copy(UriStr, 1, 7) = 'file://' then
      begin
        { LR-21: 路径即字符串；realpath + root containment + 拒绝 .. / symlink
          越界；先 FileSize 预算再读，内容直接使用，不再经 JSON 往返
          （旧往返对换行/制表/控制字符恒失败，多行源码永不注入）。 }
        PathStr := Copy(UriStr, 8, Length(UriStr) - 7);
        if PathStr = '' then
          Continue;
        Snapshot := FEntries[Ent].Rt.GetState;
        if PathHasDotDotSegment(PathStr) then
          Continue;
        { LR-21 fail-closed：缺失/不可归一/越界一律跳过，不把异常带进 turn。
          先 FileExists 再 realpath：realpath 对不存在路径会抛错。 }
        if not FileExists(PathStr) then
          Continue;
        try
          PathStr := PathRealPath(PathStr);
        except
          on E: TObject do
            Continue;
        end;
        if PathStr = '' then
          Continue;
        if Snapshot.Root <> '' then
        begin
          RootReal := PathRealPath(Snapshot.Root);
          if RootReal = '' then
            RootReal := PathNormalize(Snapshot.Root);
          if not PathWithinRoot(RootReal, PathStr) then
            Continue;
        end;
        if not FileExists(PathStr) then
          Continue;
        FileLen := FileSize(PathStr);
        if (FileLen < 0) or (FileLen > MAX_INJECT_BYTES_PER_FILE) then
          Continue;
        try
          FileText := ReadFileText(PathStr);
        except
          on E: TObject do
            Continue;
        end;
        { Hostile/invalid UTF-8 不注入：字符串后续要进 JSON/终端，坏字节会
          让请求或渲染失败；缺文件同路径 fail-closed。 }
        if not UTF8ValidString(FileText) then
          Continue;
        FileLen := Length(FileText);
        if InjectedBytes + FileLen > MAX_INJECT_BYTES_TOTAL then
          Break;
        FragText := TruncateInjectText(FileText);
        if InjB = nil then
        begin
          InjB := MakeStringBuilder(SizeUInt(Length(Result) +
            MAX_INJECT_BYTES_TOTAL + 1024));
          InjB.AppendStr(Result);
        end;
        if Injected > 0 then
          InjB.AppendStr(#13#10);
        InjB.AppendStr('<file uri="');
        InjB.AppendStr(UriStr);
        InjB.AppendStr('">');
        InjB.AppendStr(FragText);
        InjB.AppendStr('</file>');
        Inc(Injected);
        Inc(InjectedBytes, FileLen);
      end;
      Continue;
    end;
    { P9: 锁内重读——FindDoc 与使用之间 didClose 可能已移除该文档（跳过注入）}
    if not GetOpenDocText(UriStr, DocText) then
      Continue;
    { 缓存长度复用于预算与计数，Builder 摊还追加消 O(n2) }
    DocLen := Length(DocText);
    if InjectedBytes + DocLen > MAX_INJECT_BYTES_TOTAL then
      Break;
    FragText := TruncateInjectText(DocText);
    if InjB = nil then
    begin
      InjB := MakeStringBuilder(SizeUInt(Length(Result) +
        MAX_INJECT_BYTES_TOTAL + 1024));
      InjB.AppendStr(Result);
    end;
    if Injected > 0 then
      InjB.AppendStr(#13#10);
    InjB.AppendStr('<file uri="');
    InjB.AppendStr(UriStr);
    InjB.AppendStr('">');
    InjB.AppendStr(FragText);
    InjB.AppendStr('</file>');
    Inc(Injected);
    Inc(InjectedBytes, DocLen);
  end;
  { 一次拼接回填；零注入时 InjB=nil，Result 零拷贝保持 BaseText }
  if InjB <> nil then
    Result := InjB.ToString;
end;

{ P2（surpass-final §5 刀 16）：IDE 上下文注入实现 }
function TAgentServer.BuildIdeInjectedText(const BaseText: string;
  out IdeInjected: Integer): string;
var
  Ctx: TIdeContext;
  InjB: IStringBuilder;
  I, Cap: Integer;
begin
  IdeInjected := 0;
  Result := BaseText;
  { 与文档存储同锁快照（推送与 turn 并发时不读半截） }
  FTableMut.Acquire;
  try
    Ctx := FIdeContext;
  finally
    FTableMut.Release;
  end;
  if (Length(Ctx.Selections) = 0) and (Length(Ctx.OpenTabs) = 0) and
    (Ctx.ActiveTab = '') then
    Exit;
  InjB := MakeStringBuilder(SizeUInt(Length(Result) + 4096));
  InjB.AppendStr(Result);
  InjB.AppendStr(#13#10'<ide_context>');
  if Ctx.ActiveTab <> '' then
  begin
    InjB.AppendStr(#13#10'active_tab: ');
    InjB.AppendStr(Ctx.ActiveTab);
    Inc(IdeInjected);
  end;
  { 条目 capped（推送无界，注入有界；路径+行号短行，不做字节预算） }
  Cap := CODE888_IDE_INJECT_MAX_ITEMS;
  for I := 0 to High(Ctx.OpenTabs) do
  begin
    if IdeInjected >= Cap then
      Break;
    InjB.AppendStr(#13#10'open_tab: ');
    InjB.AppendStr(Ctx.OpenTabs[I]);
    Inc(IdeInjected);
  end;
  for I := 0 to High(Ctx.Selections) do
  begin
    if IdeInjected >= Cap then
      Break;
    InjB.AppendStr(#13#10'selection: ');
    InjB.AppendStr(Ctx.Selections[I].Path);
    InjB.AppendStr(':');
    InjB.AppendStr(IntToStr(Ctx.Selections[I].StartLine));
    InjB.AppendStr(':');
    InjB.AppendStr(IntToStr(Ctx.Selections[I].StartChar));
    InjB.AppendStr('-');
    InjB.AppendStr(IntToStr(Ctx.Selections[I].EndLine));
    InjB.AppendStr(':');
    InjB.AppendStr(IntToStr(Ctx.Selections[I].EndChar));
    Inc(IdeInjected);
  end;
  InjB.AppendStr(#13#10'</ide_context>');
  Result := InjB.ToString;
end;

{ K74 异步分支：起机器、装续跑段包裹、挂收尾钩子。
  True = 已交出去（gate/响应/在飞占位由机器终态回调接管，本方法不碰 gate）；
  False + AErrMsg<>'' = 起机器抛了错（已在内部回收在飞与完成记录）；
  False + AErrMsg='' = 异步面缺席或队列空（调用方走原同步路）。
  引用纪律：RetainInFlight 与完成记录同生共死——起成了就等收尾钩子来收，
  没起成就当场一并回收，两条路都不漏。}
destructor TTurnCtx.Destroy;
var Srv: TAgentServer;
begin
  Srv := TAgentServer(Server);
  try
    if Registered and (Srv.FGates <> nil) then
      Srv.FGates.UnregisterCancelTarget(SessId, CancelTarget);
  finally
    try
      if Payload <> nil then Payload.Runtime.SetTurnSegmentScope(nil, nil, nil);
    finally
      CancelTarget := nil;
      Payload := nil;
      Operation := nil;
      try
        if Handed and (Srv.FGates <> nil) then
        begin
          Srv.FGates.ReleaseIfHead(SessId, Ticket);
          if (QPos0 >= 0) or (Srv.FGates.QueueDepth(SessId) > 0) then
          try Srv.EmitQueueTail(SessId); except on E: TObject do AgentStatInternalError; end;
        end;
      finally
        if Retained then Srv.ReleaseInFlight;
      end;
    end;
  end;
  inherited Destroy;
end;

type
  TAgentTurnScope = class(TInterfacedObject)
  private
    FContext: IInterface;
    FOperation: IServerSessionOperation;
    FPrevious: TAgentServer;
    FPreviousSession: string;
  public
    constructor Create(AContext: TTurnCtx);
    destructor Destroy; override;
  end;

constructor TAgentTurnScope.Create(AContext: TTurnCtx);
begin
  inherited Create;
  FContext := AContext;
  FOperation := AContext.Operation;
  FPrevious := GAgentNotifier;
  FPreviousSession := GBreakpointSess;
  GAgentNotifier := TAgentServer(AContext.Server);
  GBreakpointSess := AContext.SessId;
end;

destructor TAgentTurnScope.Destroy;
begin
  GAgentNotifier := FPrevious;
  GBreakpointSess := FPreviousSession;
  FOperation := nil;
  FContext := nil;
  inherited Destroy;
end;

function AgentTurnScope(AOwner, AData: Pointer): IInterface;
begin
  if AData <> nil then ;
  Result := TAgentTurnScope.Create(TTurnCtx(AOwner));
end;

{ MC1.4 K2b：在飞操作附件的 agent 域实现。捕获 retry 连接 server 指针与
  请求 msg 副本；RetainInFlight 保实例活到终态投递（连接先关亦安全：
  EmitRpcText 对已关 sink 走 TryEnqueue 失败统计，不抛）。notify 换请求 id
  回投本连接出站（Respond* 凭 FMsg 构响应），成功体经 ReplayTurnResult
  补 additive deduped:true（parse+rebuild，与日志重放同单源）。 }
type
  TOperationAttachment = class(TInterfacedObject, IServerOperationAttachment)
  private
    FServer: TAgentServer;
    FMsg: TJsonRpcMessage;
    FReleased: Boolean;
  public
    constructor Create(AServer: TAgentServer; const AMsg: TJsonRpcMessage);
    destructor Destroy; override;
    procedure NotifyDone(const AResponseJson: string);
    procedure NotifyError(ACode: Integer; const AMessage: string);
  end;

constructor TOperationAttachment.Create(AServer: TAgentServer;
  const AMsg: TJsonRpcMessage);
begin
  inherited Create;
  FServer := AServer;
  FMsg := AMsg;
  FServer.RetainInFlight;
end;

destructor TOperationAttachment.Destroy;
begin
  { 未 notify 即析构（owner 安全网前的意外释放）亦须归还计数。 }
  if not FReleased then
    FServer.ReleaseInFlight;
  inherited Destroy;
end;

procedure TOperationAttachment.NotifyDone(const AResponseJson: string);
var
  Response: TJsonRpcMessage;
  HasResp: Boolean;
begin
  if FReleased then Exit;
  FReleased := True;
  try
    RespondResult(FMsg, ReplayTurnResult(AResponseJson), Response, HasResp);
    if HasResp then
      FServer.EmitRpcText(EncodeJsonRpcMessage(Response), True);
  finally
    FServer.ReleaseInFlight;
  end;
end;

procedure TOperationAttachment.NotifyError(ACode: Integer;
  const AMessage: string);
var
  Response: TJsonRpcMessage;
  HasResp: Boolean;
begin
  if FReleased then Exit;
  FReleased := True;
  try
    RespondError(FMsg, ACode, AMessage, Response, HasResp);
    if HasResp then
      FServer.EmitRpcText(EncodeJsonRpcMessage(Response), True);
  finally
    FServer.ReleaseInFlight;
  end;
end;

{ MC1.4 K2：操作事件追加单源（accepted/done 同路）。TSession.AppendEvent
  持 FMu 线程安全（tramp 在池线程调用）；NextId 与消息轨同源不碰撞。
  守护语义由调用方决定：响应路不被日志失败打断（best-effort 守卫）。 }
procedure AppendOperationEventTo(ASession: TSession;
  const AKind, APayload: string);
var
  Ev: TEvent;
begin
  Ev := MakeEvent(ASession.NextId('ev'),
    FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow),
    'server', AKind, TOwnedJson(APayload));
  ASession.AppendEvent(Ev);
end;

function TAgentServer.TryAttachInFlight(const AMsg: TJsonRpcMessage;
  const Ent: TAgentEntryHandle; const SessId, AOperationId: string): Boolean;
var
  Att: IServerOperationAttachment;
  B: IJsonBuilder;
begin
  Att := TOperationAttachment.Create(Self, AMsg);
  Result := LeaseOwner(Ent).TryAttachOperation(AOperationId, Att);
  if Result then
  begin
    { 附着确定性见证（queue-changed 先例的 additive 推送种类；订阅过滤
      与事件环发布同既有口径）。响应不在此刻——终态由附件 notify 回投。 }
    B := JsonBuilder(48);
    B.BeginObject;
    B.Key('operationId'); B.Str(AOperationId);
    B.EndObject;
    EmitEvent(SessId, 'operation-attached', B.ToString);
    {本线程本次 Handle 以附着短路：RunTurnAsync 据此按同步口径归还
      scTurn 席位（无机器终态钩子，异步分流会泄漏席位）。 }
    GOperationAttached := True;
  end;
end;

function TAgentServer.TryDedupOperation(const AMsg: TJsonRpcMessage;
  const P: TJsonValue; const Ent: TAgentEntryHandle; const SessId: string;
  out AOperationId: string;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean): Boolean;
var
  OpIdV: TJsonValue;
  Sess: TSession;
  Lines: TStringArray;
  DiskPath: string;
  N, I: Integer;
  Scan: TOperationScanResult;
  B: IJsonBuilder;
begin
  Result := False;
  AOperationId := '';
  OpIdV := P.ObjectGet('operationId');
  if OpIdV.IsValid and (OpIdV.Kind = jnkString) then
    AOperationId := OpIdV.AsStr.ToString;
  if AOperationId = '' then
    Exit;
  { MC1.4 K2b：在飞附着先于扫描（对完成原子、最廉价；命中即短路，
    HasResponse 留 False——终态由附件 notify 后投）。 }
  if TryAttachInFlight(AMsg, Ent, SessId, AOperationId) then
  begin
    Result := True;
    Exit;
  end;
  Sess := EntrySession(Ent);
  N := Sess.EventCount;
  Lines := nil;
  if DiskHasMoreEvents(FHome, Sess.WorkspaceKey, SessId, N) then
  begin
    { 内存滞后磁盘（懒装载）：磁盘行是全量真相；读失败回退内存
      （fail-open 与 cursor 同形——宁重跑不吞请求）。 }
    DiskPath := PathJoin2(SessionPersistPath(FHome, Sess.WorkspaceKey, SessId),
      'events.jsonl');
    if Exists(DiskPath) then
      try
        Lines := ReadFileLines(DiskPath);
      except
        on E: ECore do ;
        on E: ENextPasError do ;
      end;
  end;
  if Length(Lines) = 0 then
  begin
    SetLength(Lines, N);
    for I := 0 to N - 1 do
      Lines[I] := EventToJSON(Sess.GetEvent(I));
  end;
  Scan := ScanOperationEvents(Lines, AOperationId);
  case Scan.Hit of
    oshDone:
      begin
        { 终态精确重放（成功体原样 + additive deduped；错误体原码原消息，
          重试请求 id 由 Respond* 回投）。 }
        if Scan.Ok then
          RespondResult(AMsg, ReplayTurnResult(Scan.ResponseJson),
            AResponse, AHasResponse)
        else
          RespondError(AMsg, Scan.Code, Scan.Message, AResponse, AHasResponse);
        Result := True;
      end;
    oshAccepted:
      begin
        { MC1.4 K2b 双检：登记先于 accepted 追加⇒accepted 可见则条目必曾
          登记（可能晚于入口首检）。再附着命中→在飞活窗接管；未命中→
          崩溃中断（条目随进程消失）或已 Resolve（done 追加失败兜底），
          消息窗推导终态，诚实重放已持久者。 }
        if TryAttachInFlight(AMsg, Ent, SessId, AOperationId) then
        begin
          Result := True;
          Exit;
        end;
        B := JsonBuilder(96);
        B.BeginObject;
        B.Key('assistant'); B.Str(Scan.Assistant);
        B.Key('injected'); B.Int(Scan.Injected);
        B.Key('ide_injected'); B.Int(Scan.IdeInjected);
        B.Key('deduped'); B.Bool(True);
        B.EndObject;
        RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
        Result := True;
      end;
  end;
end;

{ MC5 通知去重键单源：优先操作幂等键（跨重放稳定），否则用请求帧 id。 }
function NotifyTurnKey(const AOperationId, AFrameId: string): string;
begin
  if AOperationId <> '' then
    Exit('op:' + AOperationId);
  if AFrameId <> '' then
    Exit('id:' + AFrameId);
  Result := '';
end;

procedure TurnMachineDoneTramp(AData: Pointer);
var
  C: TTurnCtx;
  Srv: TAgentServer;
  Response: TJsonRpcMessage;
  HasResp: Boolean;
  Snapshot: TSessionSnapshot;
  B: IJsonBuilder;
  F, Text, FrameId, ErrMsg: string;
  I: Integer;
begin
  C := TTurnCtx(AData);
  Srv := TAgentServer(C.Server);
  C.Done := True;
  { Completion observers must never unwind through runtime StopNow: it still
    has to release its machine owner ticket after this callback returns. }
  try
  try
    try
      Snapshot := C.Rt.GetState;
      Text := '';
      for I := Snapshot.MessageCount - 1 downto 0 do
        if Snapshot.Messages[I].Role = mrAssistant then
        begin
          if Length(Snapshot.Messages[I].Parts) > 0 then
            Text := Snapshot.Messages[I].Parts[0].Text;
          Break;
        end;
      B := JsonBuilder(32);
      B.BeginObject;
      B.Key('assistant'); B.Str(Text);
      B.Key('injected'); B.Int(C.Injected);
      B.Key('ide_injected'); B.Int(C.IdeInjected);
      B.EndObject;
      RespondResult(C.Msg, B.ToString, Response, HasResp);
      { MC1.4 K2：终态录 done（先于 EmitRpcText 上线；重试判定序的持久锚点）。
        best-effort：日志失败不打断响应路（推导重放是诚实兜底）。 }
      if C.OperationId <> '' then
      begin
        try
          AppendOperationEventTo(C.Payload.Session, EK_OPERATION_DONE,
            OperationDonePayload(C.OperationId, B.ToString));
        except on E: TObject do ; end;
        { MC1.4 K2b：done 先于 Resolve；在飞附件同获原终态（锁外回投各
          重试连接；deduped 由附件 ReplayTurnResult 补）。 }
        if C.Operation <> nil then
          try
            C.Operation.Owner.ResolveAdmittedOperation(C.OperationId, True,
              B.ToString, 0, '');
          except on E: TObject do ; end;
      end;
    except
      on E: TObject do
      begin
        AgentStatInternalError;
        ErrMsg := CurrentExceptionMessage;
        RespondError(C.Msg, JSONRPC_INTERNAL_ERROR,
          'turn failed: ' + ErrMsg, Response, HasResp);
        if C.OperationId <> '' then
        begin
          try
            AppendOperationEventTo(C.Payload.Session, EK_OPERATION_DONE,
              OperationDoneErrorPayload(C.OperationId, JSONRPC_INTERNAL_ERROR,
                'turn failed: ' + ErrMsg));
          except on E: TObject do ; end;
          if C.Operation <> nil then
            try
              C.Operation.Owner.ResolveAdmittedOperation(C.OperationId, False,
                '', JSONRPC_INTERNAL_ERROR, 'turn failed: ' + ErrMsg);
            except on E: TObject do ; end;
        end;
      end;
    end;
    if HasResp then
      Srv.EmitRpcText(EncodeJsonRpcMessage(Response), True);
    if HasResp and (Response.Kind = rkResult) then
    try
      if C.Msg.IdIsInt then FrameId := IntToStr(C.Msg.IdInt)
      else FrameId := C.Msg.IdStr;
      RelayLinkEnqueueResponse(FrameId,
        MakeEnvelope(kEnvelopeOpAnswer, B.ToString, FrameId));
    except on E: TObject do ; end;
    if Assigned(Srv.FTurnDone) and (C.StartTick <> 0) then
      Srv.FTurnDone(GetTickCount64 - C.StartTick);
    { MC5：异步终态通知（在既有终态承重点之后派发）。 }
    if C.Msg.IdIsInt then
      FrameId := IntToStr(C.Msg.IdInt)
    else
      FrameId := C.Msg.IdStr;
    if HasResp and (Response.Kind = rkResult) then
      Srv.NotifyDispatch(nkTurnDone, C.SessId,
        NotifyTurnKey(C.OperationId, FrameId), Text)
    else
      Srv.NotifyDispatch(nkTurnFailed, C.SessId,
        NotifyTurnKey(C.OperationId, FrameId), ErrMsg);
  finally
    try
      if Srv.FGates <> nil then
      begin
        if C.Registered then
          Srv.FGates.UnregisterCancelTarget(C.SessId, C.CancelTarget);
        C.Registered := False;
        Srv.FGates.RecordTurnLatency(TurnElapsedMs(QWord(C.StartTick)));
      end;
    finally
      C._Release; { the last execution scope returns the session ticket }
    end;
  end;
  except
    on E: TObject do
    try AgentStatInternalError; except on EStat: TObject do ; end;
  end;
end;

function TAgentServer.StartTurnMachine(const AMsg: TJsonRpcMessage;
  const Ent: TAgentEntryHandle; const SessId, AText: string;
  const AInjected, AIdeInjected: Integer; out AErrMsg: string;
  out ALifetime: IInterface;
  ABind: Pointer = nil; ATicket: Int64 = -1;
       AQPos0: Int64 = -1;
       const AOperation: IServerSessionOperation = nil;
       const AOperationId: string = ''): Boolean;
var
  Ctx: TTurnCtx;
  Keep: IInterface;
begin
  Result := False;
  AErrMsg := '';
  ALifetime := nil;
  if (FAsyncPump = nil) or (FTurnPool = nil) then
    Exit;
  { H-E2：关停期泵许可改走 runtime 注入门（`BindLocal` 装配
    `PumpSubmitAllowed` 回调，阈值未进 psAsyncDone，与泵门同源）。此处
    不再前置问门：拒收由 `TTurnRunner.RunMachine` 入口判定（机器不建，
    返 nil），落到下方既有 False 分支（`Dispose(Ctx)` + `ReleaseInFlight`
    + 同步回落，gate 由 HandleTurnRun finally 归还）——与此前前置
    `Exit(False)` 同语义，仅多一次 Ctx 建/释（仅关停期）。
    `PumpShutdownPhase` 回调已退役。 }
  if ABind <> nil then ; { legacy signature; new callers use operation targets }
  Ctx := TTurnCtx.Create;
  Keep := Ctx;
  Ctx.Server := Self;
  Ctx.Operation := AOperation;
  Ctx.Payload := LeaseOwner(Ent).Payload;
  Ctx.Rt := Ctx.Payload.Runtime;
  Ctx.StartTick := GetTickCount64;
  Ctx.SessId := SessId;
  Ctx.OperationId := AOperationId;
  Ctx.Msg := AMsg;
  Ctx.Injected := AInjected;
  Ctx.IdeInjected := AIdeInjected;
  Ctx.Ticket := ATicket;
  Ctx.QPos0 := AQPos0;
  if AOperation <> nil then Ctx.CancelTarget := AOperation.CancelTarget;
  Ctx.Registered := (FGates <> nil) and (Ctx.CancelTarget <> nil);
  RetainInFlight;
  Ctx.Retained := True;
  Ctx._AddRef; { transferred to done only if RunTurnMachine accepts }
  try
    Ctx.Rt.SetProvider(EnsureProvider);
    Ctx.Rt.SetTurnSegmentScope(@AgentTurnScope, Ctx, nil);
    Result := Ctx.Rt.RunTurnMachine(AText, FAsyncPump, FTurnPool,
      @TurnMachineDoneTramp, Ctx);
    if Result or Ctx.Done then
    begin
      Result := True;
      Ctx.Handed := True;
      ALifetime := Keep;
    end
    else
    begin
      Ctx.Registered := False;
      Ctx._Release;
    end;
  except
    on E: TObject do
    begin
      if Ctx.Done then
      begin
        Result := True;
        Ctx.Handed := True;
        ALifetime := Keep;
      end
      else
      begin
        AErrMsg := CurrentExceptionMessage;
        Ctx.Registered := False;
        Ctx._Release;
      end;
    end;
  end;
end;

{ R3 L1b：replay 去重 + 缺席三分码（只读纯面；执行与 gate 不变） }
function ResumeReplayShouldDedup(ACursor: Integer; AIsReplay: Boolean): Boolean; inline;
begin
  Result := AIsReplay and (ACursor > 0);
end;

function ResumeAbsentDataCode(AFound: Boolean; AForbidden, AReadonly: Boolean): string; inline;
begin
  if not AFound then
    Exit(kResumeAbsentCode);
  if AForbidden then
    Exit(kResumeForbiddenCode);
  if AReadonly then
    Exit(kResumeReadonlyCode);
  Result := '';
end;

function TAgentServer.HandleTurnRun(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  TextV, ReplayV, CursorV, IsReplayV: TJsonValue;
  Snapshot: TSessionSnapshot;
  B: IJsonBuilder;
  Text: string;
  { MC1.4 K2：操作幂等键（''=缺席不去重；判定抽 TryDedupOperation，
    本过程只留调用点——FPC 大过程崩链纪律，见 StartTurnMachine 注释）。 }
  OperationId: string;
  LPayload: string;
  LFrameText: string;
  ReqProfile, ReqSandbox, IdErr: string;
  Injected, IdeInjected, I: Integer;
  GateHeld, AsyncHanded: Boolean;
  ErrMsg: string;
  LCursor: Integer;
  LIsReplay: Boolean;
  { L3/T1+T2：排队初位快照 + 取消绑定（栈外堆分配，随 turn 窗口）。 }
  QPos0, QWait0, QOrder0: Int64;
  QCan0, WasQueuedCancel: Boolean;
  SkipBy: string;
  RegActive: Boolean;
  T0: QWord;
  { K4：取消代际 baseline——取票后立即捕获（先于 dedup IO/执行）；起跑后
    复验凭它判定 W0/W1/W2 窗内到达的取消并对新 token 重 apply。 }
  CancelBaseline: Int64;
  { S1+S2：本 turn 票号（AcquireTicket 返；终态凭票归还，迟到归还吞掉）。 }
  MyTicket: Int64;
  SessionOwner: IServerSessionOwner;
  Operation: IServerSessionOperation;
  Target: IGateCancelTarget;
  ReadPin: ILockGuard;
  PreviousSession: string;
  TurnLifetime: IInterface;
begin
  Result := False;
  if AMsg.Method <> 'code888/turn/run' then
    Exit;
  Result := True;
  SessionOwner := LeaseOwner(Ent);
  ReadPin := SessionOwner.PinRead;
  Text := '';
  TextV := P.ObjectGet('text');
  if TextV.IsValid and (TextV.Kind = jnkString) then
    Text := TextV.AsStr.ToString;
  if not ParseIdentityParams(P, ReqProfile, ReqSandbox, IdErr) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
    Exit;
  end;
  if not ValidateIdentityPolicy(FLocalTransport, ReqProfile, ReqSandbox, IdErr) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
    Exit;
  end;
  { MC1.4 K2：操作幂等只读判定先于 gate/执行（与 R3 replay 同形；键缺席=
    不去重，向后兼容）。命中即短路：done 精确重放 / accepted 窗推导。 }
  if TryDedupOperation(AMsg, P, Ent, SessId, OperationId,
    AResponse, AHasResponse) then
    Exit;
  { M12 S8: files 注入拼装外包（零注入时原文零拷贝返回） }
  Text := BuildInjectedText(P, Ent, Text, Injected);
  { P2（surpass-final §5 刀 16）：IDE 上下文注入（空上下文零拷贝零行为变化） }
  Text := BuildIdeInjectedText(Text, IdeInjected);
  { R3 L1b：replay 去重——只读判定先于 gate/执行；isReplay 且 cursor 行位命中
    （经 L1a `SessionEventCursorFind`，与分支点同口径）即短路结果，不跑机器 }
  LCursor := 0;
  LIsReplay := False;
  ReplayV := P.ObjectGet('replay');
  if ReplayV.IsValid and (ReplayV.Kind = jnkObject) then
  begin
    CursorV := ReplayV.ObjectGet('cursor');
    if CursorV.IsValid and (CursorV.Kind = jnkInt) then
      LCursor := CursorV.AsInt;
    IsReplayV := ReplayV.ObjectGet('isReplay');
    if IsReplayV.IsValid and IsReplayV.IsBool then
      LIsReplay := IsReplayV.AsBool;
  end;
  if ResumeReplayShouldDedup(LCursor, LIsReplay) then
    if SessionEventCursorFind(FHome, EntrySession(Ent).WorkspaceKey, SessId,
      ReplayIdForCursor(Int64(LCursor))) > 0 then
    begin
      { L5 §5a：isReplay 去重数进租户级统计（本地引擎记 transport=local；
        hub 侧去重由 hub 记，本表只收同形；审计记 dedup 事件可查）。
        M14-L5-⑤：tenant 取本连接统计租户（link 配置透传；空即本地聚合键）。 }
      RelayStatsRecordIsReplay(kRelayStatsLocalTransport, FTenant);
      RelayAuditEmit(rakDedup, kRelayStatsLocalTransport, FTenant,
        SessId + ':cursor=' + IntToStr(Int64(LCursor)),
        QWord(GetTickCount64));
      B := JsonBuilder(16);
      B.BeginObject;
      B.Key('deduped');
      B.Bool(True);
      B.EndObject;
      RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
      Exit;
    end
    else
    begin
      { L3/T5 回退：精确 id 未命中但行位已存在（非 rm 自定义 id）→
        fail-open 重跑（不吞请求）+ 记回退数可查。 }
      if (FGates <> nil) and
        (CountEventLinesOnDisk(FHome, EntrySession(Ent).WorkspaceKey,
          SessId) >= LCursor) then
        FGates.RecordReplayFallback;
    end;
  { S2：入席前巡检（上一席持有超窗即先取消在飞再强制放行，后到仍 FIFO；
    常态窗内即两次短临界读，无操作不阻塞；replay 短路之后、排队快照之前，
    快照读到巡检后真相）。 }
  ReadPin := nil;
  if FGates <> nil then
    FGates.PatrolSession(SessId, kGateHoldTimeoutMs);
  { L3/T1：排队初位快照（只读，不占位；位 >=0 才推推进事件，节流）。 }
  QPos0 := -1;
  QWait0 := 0;
  QOrder0 := SessionOwner.EventCount;
  QCan0 := True;
  QueueFieldsFor(SessId, SessionOwner.EventCount, QPos0, QWait0, QOrder0,
    QCan0);
  if QPos0 >= 0 then
    EmitQueueChanged(SessId, QPos0, QWait0, QOrder0, QCan0);
  GateHeld := False;
  AsyncHanded := False;
  RegActive := False;
  MyTicket := -1;
  if FGates <> nil then
  begin
    { S1+S2：占席即取票（阻塞到轮到）；终态凭票归还。 }
    MyTicket := FGates.AcquireTicket(SessId);
    GateHeld := True;
  end;
  try
  { K4：取消代际 baseline——取票后立即捕获（先于 dedup 磁盘 IO/TryBegin）。
    seq 域=gate TItem（FLock 域）；ClearCancelled 只抹旗标不清 seq。 }
  CancelBaseline := 0;
  if FGates <> nil then
    CancelBaseline := FGates.CancelSeq(SessId);
  { K4 门测缝（红门先行）：准入探针——取票后、dedup/TryBegin 前（W0 窗）。
    nil 零开销。 }
  if FTurnAdmitProc <> nil then
    FTurnAdmitProc(FTurnAdmitData);
  { MC1.4 K2b gate 后复检：入口判定 miss 后到占席之间，同键操作可能已被
    接受（在飞→附着）或完成（done→重放）——不复检则排队重试会双跑。
    命中即 Exit：票由外层 finally 归还（AsyncHanded=False），附着响应由
    附件 notify 后投。缺 operationId 时本判定零开销直退。 }
  if TryDedupOperation(AMsg, P, Ent, SessId, OperationId,
    AResponse, AHasResponse) then
    Exit;
  if not SessionOwner.TryBeginOperation(Operation) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS, 'session is busy or shutting down',
      AResponse, AHasResponse);
    Exit;
  end;
  { L3/T3：跨端打断登记（广播会合；只调 RequestCancel，无重入）。 }
  if (FGates <> nil) and GateHeld then
  begin
    Target := Operation.CancelTarget;
    FGates.RegisterCancelTarget(SessId, Target);
    RegActive := True;
  end;
  { L3/T2：排队取消消费（命中即跳过执行，永不跑；gate 立即归还）。
    先消费后清零：消费期到达的取消由挂起位捕获（不丢），token 覆盖
    100ns 级竞态窗（登记在先，广播已命中本 Rt）。 }
  WasQueuedCancel := (FGates <> nil) and FGates.ConsumeQueuedCancel(SessId);
  if WasQueuedCancel then
  begin
    FGates.MarkCancelled(SessId, CancelOwner);
    SkipBy := '';
    FGates.IsCancelled(SessId, SkipBy);
    if RegActive then
    begin
      FGates.UnregisterCancelTarget(SessId, Target);
      RegActive := False;
    end;
    { The outer finally releases the operation before returning the FIFO ticket. }
    { 准入事件（曾排队才推，位 -1 空闲；调用方以此知“轮到但被取消”）。 }
    EmitQueueChanged(SessId, -1, 0, QOrder0, True);
    B := JsonBuilder(16);
    B.BeginObject;
    B.Key('cancelled');
    B.Bool(True);
    B.Key('by');
    B.Str(SkipBy);
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;
  if FGates <> nil then
    FGates.ClearCancelled(SessId);
  { L3/T1：准入事件（曾排队才推；位 -1 空闲）。 }
  if QPos0 >= 0 then
    EmitQueueChanged(SessId, -1, 0, QOrder0, True);
  { P3-bpui2：同步路由会话装配（断点确认回调线程级定位；交出去的异步路由
    首段进来即 TurnSegmentEnter 重装；finally 复位，见下）。 }
  PreviousSession := GBreakpointSess;
  GBreakpointSess := SessId;
  try
    if DiskHasMoreEvents(FHome, EntrySession(Ent).WorkspaceKey, SessId,
      SessionOwner.EventCount) then
      ReloadEntry(Ent, (ReqProfile <> '') or (ReqSandbox <> ''), Operation);
    Operation.LockForExecution;
    if ((ReqProfile <> '') or (ReqSandbox <> '')) and
       (not ApplyExplicitIdentity(Ent, SessId, ReqProfile, ReqSandbox, IdErr)) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, IdErr, AResponse, AHasResponse);
      Exit;
    end;
    { K74 异步面：turn 状态机带泵面起跑，首段（准备+建流）跑完即返回。
      **gate 不在这里归还**——turn 可能挂在流上，帧一返回就放 gate 等于同
      session 串行不变量破；gate/响应/在飞占位三者一并交给机器终态回调。
      细节抽成 StartTurnMachine：内联进来会让本过程过大，FPC 在这条链上
      直接崩（Internal error 200408162），拆开既绕开也更好读。}
    { MC1.4 K3：turn 代际锚——真接受即录本 turn 租约 token（两执行路共享；
      先于 accepted/执行，与 K2 时序同锚）。state/bind/cancel 等操作推裸
      FToken 不推此值；审批 decide 代际校验与 state generation 同源于此。 }
    SessionOwner.NoteTurnGeneration(Operation.Token);
    { MC1.4 K2：真接受 → 录 accepted（两执行路同序：严格先于本 turn 的
      user 消息与 done）。准入前拒绝（shed/忙/cancel-skip/参数错）已在上方
      退出，不录持久痕迹、可重试。best-effort：日志失败不阻断执行（未录
      accepted 的操作重试落回正常执行，fail-open 与 cursor 同形）。 }
    if OperationId <> '' then
    begin
      { MC1.4 K2b：登记先于 accepted 日志可见（双检不变量的锚：accepted
        可见⇒条目必曾登记）。token 取本操作租约代际（K3/K4 复用同源）。 }
      SessionOwner.AdmitOperation(OperationId, Operation.Token);
      try
        AppendOperationEventTo(EntrySession(Ent), EK_OPERATION_ACCEPTED,
          OperationAcceptedPayload(OperationId, Injected, IdeInjected));
      except on E: TObject do ; end;
    end;
    ErrMsg := '';
    T0 := QWord(GetTickCount64);
    if StartTurnMachine(AMsg, Ent, SessId, Text, Injected, IdeInjected,
      ErrMsg, TurnLifetime, nil, MyTicket, QPos0, Operation, OperationId) then
    begin
      { L3/T3：登记移交终态回调（本 finally 不注销不释放，由 tramp 接管）。 }
      AsyncHanded := True;
      RegActive := False;
      { K4：pre-start 取消代际复验——baseline 后到达的取消（W0/W1/W2 窗）
        被 ClearCancelled/DoPrepare 双重覆盖丢失，此处对**新 token** 重 apply。
        owner token 守护（FActive∧FToken=AToken）⇒迟到取消不误伤后继。 }
      if (FGates <> nil) and (FGates.CancelSeq(SessId) > CancelBaseline) then
        Target.RequestCancel;
    end
    else if ErrMsg <> '' then
    begin
      { 起机器就炸：自兜成一条错误响应（gate 由 finally 归还）。
        F8：执行期异常与 shed 分家记数。
        MC1.4 K2：起机器失败属准入后终态（accepted 已录），录 done-error
        ——接受即可能有副作用，重放错误比重跑安全。 }
      AgentStatInternalError;
      if OperationId <> '' then
      begin
        try
          AppendOperationEventTo(EntrySession(Ent), EK_OPERATION_DONE,
            OperationDoneErrorPayload(OperationId, JSONRPC_INTERNAL_ERROR,
              'turn failed: ' + ErrMsg));
        except on E: TObject do ; end;
        { MC1.4 K2b：done 追加先于 Resolve（条目缺席⇒done 已在日志）；
          附件同获错误终态。独立守卫：日志失败不阻断附件投递。 }
        try
          SessionOwner.ResolveAdmittedOperation(OperationId, False, '',
            JSONRPC_INTERNAL_ERROR, 'turn failed: ' + ErrMsg);
        except on E: TObject do ; end;
      end;
      RespondError(AMsg, JSONRPC_INTERNAL_ERROR, 'turn failed: ' + ErrMsg,
        AResponse, AHasResponse);
      Exit;
    end
    else
    begin
      { 异步面缺席或没起成：原同步路，语义不变 }
      try
        EntryRuntime(Ent).SetProvider(EnsureProvider);
        EntryRuntime(Ent).RunTurnText(Text);
      except
        on E: ERuntimeError do
        begin
          AgentStatInternalError;
          { MC1.4 K2：同步执行失败亦为准入后终态，录 done-error。 }
          if OperationId <> '' then
          begin
            try
              AppendOperationEventTo(EntrySession(Ent), EK_OPERATION_DONE,
                OperationDoneErrorPayload(OperationId, JSONRPC_INTERNAL_ERROR,
                  'turn failed: ' + E.Message));
            except on E: TObject do ; end;
            try
              SessionOwner.ResolveAdmittedOperation(OperationId, False, '',
                JSONRPC_INTERNAL_ERROR, 'turn failed: ' + E.Message);
            except on E: TObject do ; end;
          end;
          RespondError(AMsg, JSONRPC_INTERNAL_ERROR,
            'turn failed: ' + E.Message, AResponse, AHasResponse);
          NotifyDispatch(nkTurnFailed, SessId, NotifyTurnKey(OperationId, ''),
            E.Message);
          Exit;
        end;
      end;
      { L3/T1：同步路峰值记入共享门表（wait=位×峰值）。 }
      if FGates <> nil then
        FGates.RecordTurnLatency(TurnElapsedMs(T0));
    end;
  finally
    { L3/T3：登记注销（交出去的由 tramp 接管，此处只管未交出的）。 }
    if RegActive and (FGates <> nil) then
    begin
      FGates.UnregisterCancelTarget(SessId, Target);
      RegActive := False;
    end;
    { 只有**没交出去**的路径才在这里归还 gate；交出去的那条由收尾钩子凭票归还。 }
    { P3-bpui2：同步路 threadvar 会话复位（同线程后续帧不误认在 turn 内）。 }
    GBreakpointSess := PreviousSession;
  end;
  if AsyncHanded then
  begin
    { 响应由收尾钩子异步给出，这里不构造（HasResponse 留 False） }
    Exit;
  end;
  Snapshot := EntryRuntime(Ent).GetState;
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('assistant');
  Text := '';
  for I := Snapshot.MessageCount - 1 downto 0 do
    if Snapshot.Messages[I].Role = mrAssistant then
    begin
      if Length(Snapshot.Messages[I].Parts) > 0 then
        Text := Snapshot.Messages[I].Parts[0].Text;
      Break;
    end;
  B.Str(Text);
  B.Key('injected');
  B.Int(Injected);
  B.Key('ide_injected');
  B.Int(IdeInjected);
  B.EndObject;
  { R-G22 answers-path tap (ONE call site; reuses existing
    RelayLinkEnqueueResponse, no new symbol; best-effort, ignore full).
    Frame id: int id as decimal else raw string; envelope id echoes it. }
  LPayload := B.ToString;
  { MC1.4 K2：同步终态录 done（先于响应上线；重试判定序的持久锚点）。
    best-effort：日志失败不打断响应路（推导重放是诚实兜底）。 }
  if OperationId <> '' then
  begin
    try
      AppendOperationEventTo(EntrySession(Ent), EK_OPERATION_DONE,
        OperationDonePayload(OperationId, LPayload));
    except on E: TObject do ; end;
    { MC1.4 K2b：done 先于 Resolve；在飞附件同获原终态（deduped 由附件补）。 }
    try
      SessionOwner.ResolveAdmittedOperation(OperationId, True, LPayload, 0, '');
    except on E: TObject do ; end;
  end;
  if AMsg.IdIsInt then
    LFrameText := IntToStr(AMsg.IdInt)
  else
    LFrameText := AMsg.IdStr;
  try
    RelayLinkEnqueueResponse(LFrameText, MakeEnvelope(kEnvelopeOpAnswer, LPayload, LFrameText));
  except
    on E: Exception do ; { best-effort tap，异常吞掉保响应路，与 ignore-full 同形 }
  end;
  RespondResult(AMsg, LPayload, AResponse, AHasResponse);
  { MC5：同步终态通知（LFrameText 上文已算好，无第二次求值）。 }
  NotifyDispatch(nkTurnDone, SessId, NotifyTurnKey(OperationId, LFrameText),
    Text);
  finally
    if AsyncHanded then
    begin
      Target := nil;
      Operation := nil;
      TurnLifetime := nil;
    end
    else
    begin
      if RegActive and (FGates <> nil) then
        FGates.UnregisterCancelTarget(SessId, Target);
      Target := nil;
      Operation := nil;
      if GateHeld and (FGates <> nil) then
      begin
        FGates.ReleaseIfHead(SessId, MyTicket);
        if (QPos0 >= 0) or (FGates.QueueDepth(SessId) > 0) then
          EmitQueueTail(SessId);
      end;
    end;
  end;
end;

{ MC2：快照 messageList 正文提取——按 part 顺序拼接 pkText；tool/thinking/
  image 不入正文（各有事件面），只做只读值拷贝。 }
function SnapshotMessageText(const M: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(M.Parts) do
    if (M.Parts[I].Kind = pkText) and (M.Parts[I].Text <> '') then
      Result := Result + M.Parts[I].Text;
end;

function TAgentServer.BuildStateSnapshotJson(const SessId: string;
  const Ent: TAgentEntryHandle): string;
var
  Snapshot: TSessionSnapshot;
  B: IJsonBuilder;
  { MC2：完整正文/审批详情（加性字段，旧端忽略）。 }
  Claims: TApprovalClaimArray;
  Hits: TBreakpointHitArray;
  I: Integer;
  { L3/T1+T3：排队三信号 + 取消归因（只读不阻塞，加性字段，旧端忽略）。 }
  QPos, QWait, QOrder: Int64;
  QCan: Boolean;
  Cancelled: Boolean;
  CancelBy: string;
  { S1：门外快照即 stale（reload 缺席走下一轮；nil-sink 旧直读恒 fresh）。 }
  StaleSnap: Boolean;
  { S1：state 快路径席位（TryEnter 命中才占席，函数尾凭票归还）。 }
  FastTicket: Int64;
  FastHeld: Boolean;
  Owner: IServerSessionOwner;
  Operation: IServerSessionOperation;
  Payload: IServerSessionPayload;
  Pin: ILockGuard;
  Profile, Sandbox: string;
begin
  FastTicket := -1;
  FastHeld := False;
  StaleSnap := False;
  { S1：daemon 快照读分离——席位空闲即门内 reload + 快照（与 turn 同源真相）；
    席位占中即门外内存快照 + stale:true（不等门，不与 turn 互锁）。
    nil-sink 测试路径沿旧直读语义。 }
  Owner := LeaseOwner(Ent);
  if FGates <> nil then
    FastHeld := FGates.TryEnter(SessId, FastTicket);
  try
    if ((FGates = nil) or FastHeld) and Owner.TryBeginOperation(Operation) then
    begin
      { L3 S1-daemon 双端同一快照：磁盘有更新（他端已落轨）即 reload，
        与 turn 路同一判定同源（DiskHasMoreEvents + ReloadEntry），
        本连接内存不滞后他端真相；无更新时零开销（只 stat 一次）。
        TryEnter 命中即本 turn 已占席，快照原子；miss 即 stale 路（下分支）。 }
      Payload := Owner.Payload;
      if DiskHasMoreEvents(FHome, Payload.Session.WorkspaceKey, SessId,
           Owner.EventCount) then
        ReloadEntry(Ent, False, Operation);
      { P9：表锁内快照（GetState 纯内存 + session 锁，无长 IO；
        防 turn 侧门内 ReloadEntry 换血 + 锁外释旧 Rt 时的悬空读）。 }
      StaleSnap := False;
    end
    else
    begin
      { stale 路：内存快照（Rt.GetState 自带 session 锁），reload 缺席走下一轮。
        nil-sink 旧直读恒 fresh（无门竞争）；仅 daemon 占席 miss 标 stale。
        表锁内快照，理由同上（miss 恰发生在 turn 持门期间，换血窗口真实）。 }
      StaleSnap := ((FGates <> nil) and (not FastHeld)) or Owner.IsBusy;
    end;
    Pin := Owner.PinRead;
    Payload := Owner.Payload;
    Snapshot := Payload.Runtime.GetState;
    Profile := Payload.Session.SandboxProfile;
    Sandbox := Payload.Session.SandboxMode;
  finally
    Pin := nil;
    Payload := nil;
    Operation := nil;
    if FastHeld and (FGates <> nil) then
      FGates.ReleaseIfHead(SessId, FastTicket);
  end;
  { L3/T1+T3：门表只读快照（不 Acquire gate；S1 快路径门内 reload 快照，
    未命中门外内存快照 + stale，可查不等门；nil-sink 旧直读恒 fresh）。 }
  CancelBy := '';
  QueueFieldsFor(SessId, Snapshot.EventCount, QPos, QWait, QOrder, QCan);
  Cancelled := (FGates <> nil) and FGates.IsCancelled(SessId, CancelBy);
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('id');
  B.Str(SessId);
  B.Key('messages');
  B.Int(Snapshot.MessageCount);
  { MC2：完整正文列表（reset 后重建的正文单源；`messages` 计数保留兼容）。
    大 payload 在环内按内存帽只留 kind，本列表必须给全文。 }
  B.Key('messageList');
  B.BeginArray;
  for I := 0 to Snapshot.MessageCount - 1 do
    if I <= High(Snapshot.Messages) then
    begin
      B.BeginObject;
      B.Key('id');
      B.Str(Snapshot.Messages[I].Id);
      B.Key('role');
      B.Str(RoleToStr(Snapshot.Messages[I].Role));
      B.Key('text');
      B.Str(SnapshotMessageText(Snapshot.Messages[I]));
      B.EndObject;
    end;
  B.EndArray;
  B.Key('events');
  B.Int(Snapshot.EventCount);
  B.Key('state');
  B.Str(Snapshot.State);
  B.Key('bound_worktree_id');
  B.Str(Snapshot.BoundWorktreeId);
  B.Key('sandbox_profile');
  B.Str(Profile);
  B.Key('sandbox_mode');
  B.Str(Sandbox);
  B.Key('queue');
  B.BeginObject;
  B.Key('position');
  B.Int(QPos);
  B.Key('waitMs');
  B.Int(QWait);
  B.Key('canCancel');
  B.Bool(QCan);
  B.Key('order');
  B.Int(QOrder);
  B.EndObject;
  B.Key('cancel');
  B.BeginObject;
  B.Key('cancelled');
  B.Bool(Cancelled);
  B.Key('by');
  B.Str(CancelBy);
  B.EndObject;
  { S1：daemon 快照新鲜度（TryEnter miss 即门外快照，stale:true；旧端忽略）。 }
  B.Key('stale');
  B.Bool(StaleSnap);
  { MC1.4 K3：turn 代际（owner turn token 高水位；加性，旧端忽略）。Pin 已
    释放后读（FOperationMu 与 FDataLock 零锁序交集）；state/get 与 event/stream
    首帧/reset 共用本快照单源⇒双端同值。客户端以此绑 approval/decide generation。 }
  B.Key('generation');
  B.Int(Owner.TurnGeneration);
  { MC2：审批详情（重连对账面）。`approvals`=本会话首决（key/generation/
    owner/approved，跨连接共享表会话切片）；`pendingApprovals`=断点命中在飞
    详情（id/key/tool/seq/decided/approved；已决未取走也在内）。均加性。 }
  Claims := FApprovals.ClaimsForSession(SessId);
  B.Key('approvals');
  B.BeginArray;
  for I := 0 to High(Claims) do
  begin
    B.BeginObject;
    B.Key('key');
    B.Str(Claims[I].Key);
    B.Key('generation');
    B.Int(Claims[I].Generation);
    B.Key('owner');
    B.Str(Claims[I].Owner);
    B.Key('approved');
    B.Bool(Claims[I].Approved);
    B.EndObject;
  end;
  B.EndArray;
  if FBreakpoints <> nil then
    Hits := FBreakpoints.HitsForSession(SessId)
  else
    Hits := nil;
  B.Key('pendingApprovals');
  B.BeginArray;
  for I := 0 to High(Hits) do
  begin
    B.BeginObject;
    B.Key('id');
    B.Str(Hits[I].Id);
    B.Key('key');
    B.Str(Hits[I].Key);
    B.Key('tool');
    B.Str(Hits[I].Tool);
    B.Key('seq');
    B.Int(Hits[I].Seq);
    B.Key('decided');
    B.Bool(Hits[I].Decided);
    B.Key('approved');
    B.Bool(Hits[I].Approved);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

{ MC2 发布屏障：快照与边界 cursor 必须原子一致。
  seqlock 读法：先取 C0，建快照，再取 C1；C1=C0 说明捕获窗内无 Publish，
  快照恰对应 C0。期间有新事件则重试（快照会含新事件、cursor 也前移，二者
  仍一致）。极端持续发布下用尽重试：退回 C0 并标 exact=false——快照可能已
  含 C0..C1 事件，客户端按 seq/身份幂等应用，宁可重放不可丢。 }
function TAgentServer.CaptureSnapshotWithCursor(const SessId: string;
  const Ent: TAgentEntryHandle; out ASnapshot: string; out AExact: Boolean): Int64;
const
  kSnapshotBarrierRetries = 16;
var
  C0, C1: Int64;
  I: Integer;
begin
  ASnapshot := '';
  AExact := False;
  C0 := 0;
  for I := 0 to kSnapshotBarrierRetries - 1 do
  begin
    if FEventHub = nil then
    begin
      ASnapshot := BuildStateSnapshotJson(SessId, Ent);
      Exit(0);
    end;
    C0 := FEventHub.CursorOf(SessId);
    ASnapshot := BuildStateSnapshotJson(SessId, Ent);
    if FSnapshotProbeProc <> nil then
      FSnapshotProbeProc(FSnapshotProbeData);
    C1 := FEventHub.CursorOf(SessId);
    if C1 = C0 then
    begin
      AExact := True;
      Exit(C0);
    end;
  end;
  Result := C0;
end;

function TAgentServer.HandleStateGet(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const SessId: string; const Ent: TAgentEntryHandle): Boolean;
begin
  Result := False;
  if AMsg.Method <> 'code888/state/get' then
    Exit;
  Result := True;
  RespondResult(AMsg, BuildStateSnapshotJson(SessId, Ent), AResponse, AHasResponse);
end;

{ P2-161 W4：事件流单帧。语义见 code888.server.eventstream 单元头与
  docs/server/CONTRACT.md §9.40：
    - cursor=0 → 首帧快照（reset=false，cursor=hub 当前边界）；
    - cursor>0 且在 256 环内 → 回放其后事件（isReplay=true）；
    - cursor 过期/大于服务端 seq → reset=true + 快照（调用方清 dedupe）；
    - 无快照且无事件 → heartbeat=true（TUI 心跳超时判据）。
  快照与 cursor 走 `CaptureSnapshotWithCursor` seqlock：建快照前后 cursor
  相等才接受（exact=true）；期间有 Publish 则重试，二者同步前移；极端持续
  发布退回 C0 并标 exact=false（客户端按 seq/身份幂等应用，宁重不丢）。 }
function TAgentServer.ActivityJsonOf(const Ent: TAgentEntryHandle): string;
var
  Owner: IServerSessionOwner;
  Payload: IServerSessionPayload;
begin
  Result := '';
  Owner := LeaseOwner(Ent);
  if Owner = nil then
    Exit;
  Payload := Owner.Payload;
  if Payload = nil then
    Exit;
  Result := ActivitySnapshotToJson(Payload.Runtime.ActivitySnapshot);
end;

function TAgentServer.HandleActivityGet(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const SessId: string; const Ent: TAgentEntryHandle): Boolean;
var
  J: string;
begin
  Result := False;
  if AMsg.Method <> kActivityGetMethod then
    Exit;
  Result := True;
  J := ActivityJsonOf(Ent);
  if J = '' then
  begin
    RespondError(AMsg, JSONRPC_INTERNAL_ERROR,
      'activity snapshot unavailable', AResponse, AHasResponse);
    Exit;
  end;
  RespondResult(AMsg, J, AResponse, AHasResponse);
end;

function TAgentServer.HandleActivityStream(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  LSess, J: string;
  LCursor: Int64;
  LMax: Integer;
  Snap: TActivitySnapshot;
  LReply: TActivityStreamReply;
  LEvs: TActivityEvents;
  LReset: Boolean;
  Owner: IServerSessionOwner;
  Payload: IServerSessionPayload;
begin
  Result := False;
  if AMsg.Method <> kActivityStreamMethod then
    Exit;
  Result := True;
  if not ParseActivityStreamParams(P.RawSlice.ToString, LSess, LCursor, LMax)
  then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'invalid params: sessionId required; cursor/max must be integers',
      AResponse, AHasResponse);
    Exit;
  end;
  if LSess <> SessId then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'invalid params: sessionId mismatch', AResponse, AHasResponse);
    Exit;
  end;
  Owner := LeaseOwner(Ent);
  if Owner = nil then
  begin
    RespondError(AMsg, JSONRPC_INTERNAL_ERROR,
      'activity snapshot unavailable', AResponse, AHasResponse);
    Exit;
  end;
  Payload := Owner.Payload;
  if Payload = nil then
  begin
    RespondError(AMsg, JSONRPC_INTERNAL_ERROR,
      'activity snapshot unavailable', AResponse, AHasResponse);
    Exit;
  end;
  Snap := Payload.Runtime.ActivitySnapshot;
  J := ActivitySnapshotToJson(Snap);
  { 每连接独立有界 inbox：首帧订阅并清旧（快照已覆盖），此后增量拉取。 }
  if FActivityInbox = nil then
  begin
    FActivityInbox := TActivityInbox.Create;
    FActivityInbox.SessionId := SessId;
    FActivityInbox.OnPush := @PushActivity;
    FActivityInboxRef := FActivityInbox;
    FActivityPayload := Payload;
    FActivitySubId := FActivityPayload.Runtime.AddActivitySink(FActivityInboxRef);
  end;
  LReply := Default(TActivityStreamReply);
  LReply.Ack := True;
  LReply.SubscriptionId := FActivitySubId;
  if LCursor <= 0 then
  begin
    FActivityInbox.ResetTo(Snap.Seq);
    LReply.Cursor := Snap.Seq;
    LReply.HasSnapshot := True;
    LReply.Snapshot := J;
  end
  else
  begin
    LReply.Cursor := FActivityInbox.Drain(LCursor, LMax, LEvs, LReset);
    if LReset then
    begin
      { 慢端溢出/缺口/超前：完整快照重锚。 }
      LReply.Cursor := Snap.Seq;
      LReply.Reset := True;
      LReply.HasSnapshot := True;
      LReply.Snapshot := J;
    end
    else
    begin
      LReply.Events := LEvs;
      if Length(LEvs) = 0 then
      begin
        if LReply.Cursor = Snap.Seq then
          LReply.Heartbeat := True
        else
          LReply.Cursor := Snap.Seq;
      end;
    end;
  end;
  RespondResult(AMsg, EncodeActivityStreamReply(LReply), AResponse,
    AHasResponse);
  { ack 帧已入队后才允许推送，保证「ACK 后才发布」。 }
  if LCursor <= 0 then
    FActivityInbox.EnablePush;
end;

{ 活动事件通知：{sessionId, subscriptionId, events:[...]}；只推送不落盘。 }
procedure TAgentServer.DoPushActivity(const ASessionId: string;
  const AEvents: TActivityEvents);
var
  B: IJsonBuilder;
  N: TJsonRpcMessage;
  I: Integer;
begin
  if Length(AEvents) = 0 then
    Exit;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.Key('subscriptionId');
  B.Int(FActivitySubId);
  B.Key('events');
  B.BeginArray;
  for I := 0 to High(AEvents) do
  begin
    B.BeginObject;
    B.Key('seq'); B.Int(AEvents[I].Seq);
    B.Key('turnId'); B.Str(AEvents[I].TurnId);
    B.Key('attempt'); B.Int(AEvents[I].Attempt);
    B.Key('kind'); B.Str(ActivityEventKindToStr(AEvents[I].Kind));
    B.Key('blockId'); B.Str(AEvents[I].BlockId);
    B.Key('blockKind'); B.Str(ActivityBlockKindToStr(AEvents[I].BlockKind));
    if AEvents[I].Text <> '' then
    begin
      B.Key('text'); B.Str(AEvents[I].Text);
    end;
    if AEvents[I].ToolName <> '' then
    begin
      B.Key('toolName'); B.Str(AEvents[I].ToolName);
    end;
    if AEvents[I].ToolInput <> '' then
    begin
      B.Key('toolInput'); B.Str(AEvents[I].ToolInput);
    end;
    B.Key('state'); B.Str(AEvents[I].State);
    B.Key('cancelled'); B.Bool(AEvents[I].Cancelled);
    B.Key('truncated'); B.Bool(AEvents[I].Truncated);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  N := MakeJsonRpcNotification('code888/activity', B.ToString);
  EmitRpcText(EncodeJsonRpcMessage(N), False);
end;

{ MC3 合批：出站有余量（泵跟得上）就立即推——快路逐帧、延迟零变化；
  出站有积压（慢端/高并发）才攒批，达量/超窗/终态即刷。tick 兜底见
  FlushActivityPushes。 }
procedure TAgentServer.PushActivity(const ASessionId: string;
  const AEvents: TActivityEvents);
var
  Due, WasEmpty, FlushNow: Boolean;
  I: Integer;
begin
  if Length(AEvents) = 0 then
    Exit;
  { 无线程 writer 兜底（FSink=nil）或无 reactor 泵（钩子未装）时不攒批：
    那些路没有 tick 人来刷，攒了就可能永不出队。 }
  if (FSink = nil) or (FOutboundHook = nil) then
  begin
    DoPushActivity(ASessionId, AEvents);
    Exit;
  end;
  Due := False;
  WasEmpty := False;
  FlushNow := False;
  FActivityBatchMu.Acquire;
  try
    WasEmpty := Length(FActivityPending) = 0;
    if WasEmpty then
    begin
      FActivityPendingSession := ASessionId;
      FActivityPendingSince := Int64(GetTickCount64);
    end;
    for I := 0 to High(AEvents) do
    begin
      SetLength(FActivityPending, Length(FActivityPending) + 1);
      FActivityPending[High(FActivityPending)] := AEvents[I];
      Inc(FActivityPendingBytes, Length(AEvents[I].Text) +
        Length(AEvents[I].ToolName) + Length(AEvents[I].ToolInput));
    end;
    Due := (Length(FActivityPending) >= kActivityPushBatchMaxEvents) or
      (FActivityPendingBytes >= kActivityPushBatchMaxBytes) or
      (FSink.PendingBytes = 0) or
      (AEvents[High(AEvents)].Kind = aekEnd);
    FlushNow := Due;
  finally
    FActivityBatchMu.Release;
  end;
  if FlushNow then
    FlushActivityPending
  else if WasEmpty then
    { 攒批首条：唤醒一次泵。泵追上后 sweep 会立刻刷攒批（不靠 200ms tick），
      避免拥塞时把可见延迟拖到 tick 粒度；每批只唤醒一次，不成风暴。 }
    FOutboundHook();
end;

procedure TAgentServer.FlushActivityPending;
var
  Evs: TActivityEvents;
  Sess: string;
begin
  Evs := nil;
  Sess := '';
  FActivityBatchMu.Acquire;
  try
    if Length(FActivityPending) = 0 then
      Exit;
    Evs := FActivityPending;
    Sess := FActivityPendingSession;
    Inc(FActivityPushMerged, Length(Evs));
    FActivityPending := nil;
    FActivityPendingSession := '';
    FActivityPendingBytes := 0;
    FActivityPendingSince := 0;
  finally
    FActivityBatchMu.Release;
  end;
  { 锁外入队：DoPushActivity 走 EmitRpcText（可能慢/唤醒泵），不占攒批锁。 }
  if Length(Evs) > 0 then
    DoPushActivity(Sess, Evs);
end;

function TAgentServer.FlushActivityPushes: Boolean;
var
  Due: Boolean;
begin
  Result := False;
  FActivityBatchMu.Acquire;
  try
    if Length(FActivityPending) = 0 then
      Exit;
    { tick 兜底：出站已空（泵追上）或超窗即刷；否则继续攒（下一 tick 再看）。 }
    Due := (FSink = nil) or (FSink.PendingBytes = 0) or
      (Int64(GetTickCount64) - FActivityPendingSince >= kActivityPushBatchWindowMs);
  finally
    FActivityBatchMu.Release;
  end;
  if Due then
  begin
    FlushActivityPending;
    Result := True;
  end;
end;

function TAgentServer.ActivityPushMerged: Int64;
begin
  Result := FActivityPushMerged;
end;

function TAgentServer.HandleEventStream(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue; const SessId: string;
  const Ent: TAgentEntryHandle): Boolean;
var
  LSess: string;
  LCursor: Int64;
  LMax: Integer;
  LEpoch: string;
  LExact: Boolean;
  LReply: TEventStreamReply;
  LHubEvents: TEventHubEvents;
  LReset: Boolean;
  LSeq: Int64;
  I: Integer;
begin
  Result := False;
  if AMsg.Method <> kEventStreamMethod then
    Exit;
  Result := True;
  if not ParseEventStreamParamsEx(P.RawSlice.ToString, LSess, LCursor, LMax,
    LEpoch) then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'invalid params: sessionId required; cursor/max must be integers',
      AResponse, AHasResponse);
    Exit;
  end;
  if LSess <> SessId then
  begin
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      'invalid params: sessionId mismatch', AResponse, AHasResponse);
    Exit;
  end;
  LReply := Default(TEventStreamReply);
  LReply.TsMs := Int64(GetTickCount64);
  if FEventHub = nil then
  begin
    { 无 hub（单元测试/旧装配）：仅快照，cursor 恒 0，事件空。 }
    LReply.Cursor := 0;
    LReply.Reset := False;
    LReply.HasSnapshot := True;
    LReply.Snapshot := BuildStateSnapshotJson(SessId, Ent);
    LReply.Heartbeat := False;
    RespondResult(AMsg, EncodeEventStreamReply(LReply), AResponse, AHasResponse);
    Exit;
  end;
  LReply.Epoch := FEventHub.Epoch;
  { MC2：epoch 判别先于 cursor——daemon 重启后新 hub seq 可能与旧 cursor
    恰同值（心跳假象，永久丢 session_start），故旧 epoch 恒 reset+快照。
    空 epoch（旧客户端）不做代际判别，保持既有 cursor 语义逐字不变。 }
  if (LEpoch <> '') and (LEpoch <> FEventHub.Epoch) then
  begin
    LReply.Cursor := CaptureSnapshotWithCursor(SessId, Ent, LReply.Snapshot,
      LExact);
    LReply.SnapshotExact := LExact;
    LReply.Reset := True;
    LReply.HasSnapshot := True;
    LReply.Heartbeat := False;
    RespondResult(AMsg, EncodeEventStreamReply(LReply), AResponse, AHasResponse);
    Exit;
  end;
  if LCursor <= 0 then
  begin
    LReply.Cursor := CaptureSnapshotWithCursor(SessId, Ent, LReply.Snapshot,
      LExact);
    LReply.SnapshotExact := LExact;
    LReply.Reset := False;
    LReply.HasSnapshot := True;
  end
  else
  begin
    LSeq := FEventHub.Since(SessId, LCursor, LMax, LHubEvents, LReset);
    LReply.Cursor := LSeq;
    LReply.Reset := LReset;
    if LReset then
    begin
      LReply.Cursor := CaptureSnapshotWithCursor(SessId, Ent, LReply.Snapshot,
        LExact);
      LReply.SnapshotExact := LExact;
      LReply.HasSnapshot := True;
    end
    else
    begin
      SetLength(LReply.Events, Length(LHubEvents));
      for I := 0 to High(LHubEvents) do
      begin
        LReply.Events[I].Seq := LHubEvents[I].Seq;
        LReply.Events[I].Kind := LHubEvents[I].Kind;
        LReply.Events[I].Payload := LHubEvents[I].Payload;
        LReply.Events[I].IsReplay := True;
      end;
    end;
  end;
  LReply.Heartbeat := (not LReply.HasSnapshot) and (Length(LReply.Events) = 0);
  RespondResult(AMsg, EncodeEventStreamReply(LReply), AResponse, AHasResponse);
end;

{ L2-3 磁盘归属 key 查找本体（HandleSessionScoped 只读分支调用；
  <home>/sessions 下每 workspace-key 子目录逐一 SessionExists，
  命中即返 key 名；非法 id/空 home/目录缺席/枚举失败一律返空，不抛）。 }
function TAgentServer.FindDiskWorkspaceKey(const AId: string): string;
var
  LRoot: string;
  LEntries: TDirEntryArray;
  LI: Integer;
  Found: Boolean;
begin
  Result := '';
  if not IsValidSessionId(AId) then
    Exit;
  if Trim(FHome) = '' then
    Exit;
  LRoot := PathJoin2(FHome, 'sessions');
  if not IsDir(LRoot) then
    Exit;
  try
    LEntries := ReadDir(LRoot);
  except
    on E: Exception do
      Exit;
  end;
  for LI := 0 to High(LEntries) do
  begin
    if not LEntries[LI].IsDir then
      Continue;
    if (LEntries[LI].Name = '.') or (LEntries[LI].Name = '..') then
      Continue;
    try
      Found := SessionExists(FHome, LEntries[LI].Name, AId);
    except
      on E: Exception do
        Continue;
    end;
    if Found then
    begin
      if Result <> '' then
        raise ESessionError.Create('ambiguous session identity: ' + AId);
      Result := LEntries[LI].Name;
    end;
  end;
end;

procedure WriteBgInfoJson(const B: IJsonBuilder; const AInfo: TServerBgJobInfo);
begin
  B.BeginObject;
  B.StrField('jobId', AInfo.JobId);
  B.StrField('sessionId', AInfo.SessionId);
  B.StrField('root', AInfo.Root);
  B.StrField('prompt', AInfo.Prompt);
  B.StrField('state', ServerBgStateToStr(AInfo.State));
  B.StrField('startedAt', AInfo.StartedAt);
  B.StrField('endedAt', AInfo.EndedAt);
  B.StrField('error', AInfo.Error);
  B.Key('frameCount');
  B.Int(AInfo.FrameCount);
  B.EndObject;
end;

function TAgentServer.HandleBg(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  B: IJsonBuilder;
  Info: TServerBgJobInfo;
  Infos: TServerBgJobInfos;
  Frames: TServerBgFrames;
  JobId, SessId, Text, Root, Err: string;
  After: Int64;
  I: Integer;
  V: TJsonValue;
begin
  Result := False;
  if Copy(AMsg.Method, 1, 11) <> 'code888/bg/' then
    Exit;
  Result := True;
  if FBgRegistry = nil then
  begin
    RespondError(AMsg, JSONRPC_INTERNAL_ERROR,
      'background registry unavailable', AResponse, AHasResponse);
    Exit;
  end;
  JobId := '';
  SessId := '';
  Text := '';
  Root := '';
  After := 0;
  V := P.ObjectGet('jobId');
  if V.IsValid and (V.Kind = jnkString) then JobId := V.AsStr.ToString;
  V := P.ObjectGet('sessionId');
  if V.IsValid and (V.Kind = jnkString) then SessId := V.AsStr.ToString;
  V := P.ObjectGet('text');
  if V.IsValid and (V.Kind = jnkString) then Text := V.AsStr.ToString;
  V := P.ObjectGet('root');
  if V.IsValid and (V.Kind = jnkString) then Root := V.AsStr.ToString;
  V := P.ObjectGet('after');
  if V.IsValid and (V.Kind = jnkInt) then After := V.AsInt;

  if AMsg.Method = 'code888/bg/start' then
  begin
    if not FBgRegistry.Start(SessId, Text, Root, Info, Err) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse);
      Exit;
    end;
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('job');
    WriteBgInfoJson(B, Info);
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;

  if AMsg.Method = 'code888/bg/list' then
  begin
    Infos := FBgRegistry.List;
    B := JsonBuilder(512);
    B.BeginObject;
    B.Key('jobs');
    B.BeginArray;
    for I := 0 to High(Infos) do
      WriteBgInfoJson(B, Infos[I]);
    B.EndArray;
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;

  if AMsg.Method = 'code888/bg/logs' then
  begin
    if not FBgRegistry.Logs(JobId, After, Frames, Info, Err) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse);
      Exit;
    end;
    B := JsonBuilder(512);
    B.BeginObject;
    B.Key('job');
    WriteBgInfoJson(B, Info);
    B.Key('frames');
    B.BeginArray;
    for I := 0 to High(Frames) do
    begin
      B.BeginObject;
      B.Key('seq');
      B.Int(Frames[I].Seq);
      B.Key('frame');
      B.RawJson(Frames[I].Json);
      B.EndObject;
    end;
    B.EndArray;
    B.Key('cursor');
    B.Int(Info.FrameCount);
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;

  if AMsg.Method = 'code888/bg/stop' then
  begin
    if not FBgRegistry.Stop(JobId, Info, Err) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse);
      Exit;
    end;
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('job');
    WriteBgInfoJson(B, Info);
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;

  if AMsg.Method = 'code888/bg/rm' then
  begin
    if not FBgRegistry.Remove(JobId, Err) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse);
      Exit;
    end;
    RespondResult(AMsg, '{}', AResponse, AHasResponse);
    Exit;
  end;

  if AMsg.Method = 'code888/bg/respawn' then
  begin
    if not FBgRegistry.Respawn(JobId, Info, Err) then
    begin
      RespondError(AMsg, JSONRPC_INVALID_PARAMS, Err, AResponse, AHasResponse);
      Exit;
    end;
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('job');
    WriteBgInfoJson(B, Info);
    B.EndObject;
    RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
    Exit;
  end;

  { Known prefix but unknown verb: fail closed with invalid params. }
  RespondError(AMsg, JSONRPC_INVALID_PARAMS,
    'unknown background method: ' + AMsg.Method, AResponse, AHasResponse);
end;

function TAgentServer.HandleSessionScoped(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean;
  const P: TJsonValue): Boolean;
var
  IdV: TJsonValue;
  SessId: string;
  Ent: TAgentEntryHandle;
  B: IJsonBuilder;
  DWKey, DRoot, LRootErr: string;
  SnapIds, SnapTexts, SnapWs, SnapStatus: TStringArray;
  SnapCnt: Integer;
  LNow: Int64;
  { L3/T1：列表并行排队映射 locals。 }
  LI: Integer;
  QPos, QWait, QOrder: Int64;
  QCan: Boolean;
  Pin: ILockGuard;
begin
  Result := False;
  if (AMsg.Method <> 'code888/turn/run') and (AMsg.Method <> 'code888/turn/cancel') and
     (AMsg.Method <> 'code888/state/get') and
     (AMsg.Method <> kEventStreamMethod) and
     (AMsg.Method <> kActivityGetMethod) and
     (AMsg.Method <> kActivityStreamMethod) and
     (AMsg.Method <> 'code888/approval/decide') and
     (AMsg.Method <> 'code888/breakpoint/set') and
     (AMsg.Method <> 'code888/breakpoint/clear') and
     (AMsg.Method <> 'code888/breakpoint/list') and
     (AMsg.Method <> 'code888/breakpoint/decide') and
     (AMsg.Method <> 'code888/jobs/list') and
     { R-B41：远端驾驶舱两会话作用域方法。 }
     (AMsg.Method <> 'code888/permission/always/list') and
     (AMsg.Method <> 'code888/permission/always/clear') and
     (AMsg.Method <> 'code888/session/bind') and
     (AMsg.Method <> 'code888/session/unbind') then
    Exit;
  Result := True;
  SessId := '';
  IdV := P.ObjectGet('sessionId');
  if IdV.IsValid and (IdV.Kind = jnkString) then
    SessId := IdV.AsStr.ToString;
  { L3 codeServer888 §6 跟随者排队可写（server CONTRACT §9.4 修订刀已落）：
    读放行，turn 写进同一门排队（满才具名 shed）；cancel 并发打断两端同见；
    仅 bind/unbind（连接归属管理）仍拒；审批后到明确码待审批 RPC 刀。 }
  if IsFollower and ((AMsg.Method = 'code888/session/bind') or
     (AMsg.Method = 'code888/session/unbind')) then
  begin
    AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
      'follower connection is read-only', '{"code":"' +
      ResumeAbsentDataCode(True, False, True) + '"}');
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;
  if SessId = '' then
  begin
    if AMsg.Method = 'code888/state/get' then
    begin
      B := JsonBuilder(256);
      B.BeginObject;
      B.Key('sessions');
      B.BeginArray;
      LNow := Int64(GetTickCount64);
      SnapshotSessions(SnapIds, SnapTexts, SnapWs, SnapStatus, SnapCnt);
      AppendSupersetRows(B, SnapIds, SnapTexts, SnapWs, SnapStatus, SnapCnt, LNow);
      B.EndArray;
      { L3/T1+T7：列表并行排队映射（superset 行不动；同 id 同标题一致由
        SnapshotSessions 单源保证；每行排队位可查，空闲即 position=-1）。 }
      B.Key('queues');
      B.BeginObject;
      for LI := 0 to SnapCnt - 1 do
      begin
        QueueFieldsFor(SnapIds[LI], 0, QPos, QWait, QOrder, QCan);
        B.Key(SnapIds[LI]);
        B.BeginObject;
        B.Key('position');
        B.Int(QPos);
        B.Key('waitMs');
        B.Int(QWait);
        B.Key('canCancel');
        B.Bool(QCan);
        B.Key('order');
        B.Int(QOrder);
        B.EndObject;
      end;
      B.EndObject;
      B.EndObject;
      RespondResult(AMsg, B.ToString, AResponse, AHasResponse);
      Exit;
    end;
    RespondError(AMsg, JSONRPC_INVALID_PARAMS,
      ServerSessionIdRequiredText, AResponse, AHasResponse);
    Exit;
  end;
  { R216/R217：turn/cancel 走无状态路径。运行中的 turn 持有会话写锁，先
    CreateOrGet/load 会恰好在最需要取消时返回 "session is busy"。
    取消只依赖跨连接共享的 gate 表：按 sessionId 广播即可。 }
  if AMsg.Method = 'code888/turn/cancel' then
  begin
    { 未知会话仍按旧语义 -32602（测试/客户端契约）；已在盘但本连接未载入的
      会话可以只经共享 gate 广播取消，不再 load（load 会撞运行中 turn 的锁）。 }
    if (Find(SessId) < 0) and (FindDiskWorkspaceKey(SessId) = '') then
    begin
      AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
        ServerUnknownSessionText(SessId), '{"code":"' +
        ResumeAbsentDataCode(False, False, False) + '"}');
      CopyJsonRpcId(AMsg, AResponse);
      AHasResponse := True;
      Exit;
    end;
    if FGates <> nil then
    begin
      FGates.RequestQueuedCancel(SessId, CancelOwner);
      FGates.MarkCancelled(SessId, CancelOwner);
      FGates.BroadcastCancel(SessId);
    end;
    { 本连接已载入的 entry：同时打 runtime 取消，state 立即可查（旧语义）。 }
    if Find(SessId) >= 0 then
      EntryRuntime(Find(SessId)).RequestCancel;
    EmitEvent(SessId, 'turn-cancelled', '{"by":"' + CancelOwner + '"}');
    RespondResult(AMsg, 'null', AResponse, AHasResponse);
    Exit;
  end;
  Ent := Find(SessId);
  if Ent < 0 then
  begin
    { L2-3：快照读只加载磁盘真相，永不创建（仅 state/get 只读分支；
      turn 系仍走门内 load 语义，不在此偷渡——turn/run 的未知 id 语义
      保持 -32602，由其自有分支判定）。
      磁盘命中（任一 workspace-key 下 SessionExists）→ 按归属 key 反解
      root 后经 CreateOrGet 载入本连接，走同一快照路径；
      磁盘缺席 → -32602 'unknown session'（不创建，会话数零增长）；
      CreateOrGet 抛错（坏档等）→ 同码 -32602（文案带原因，
      CLI 同映退出码 1，不编造快照）。 }
    if (AMsg.Method = 'code888/state/get') or
       (AMsg.Method = kEventStreamMethod) then
    begin
      DWKey := FindDiskWorkspaceKey(SessId);
      if DWKey = '' then
      begin
        AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
          ServerUnknownSessionText(SessId), '{"code":"' +
          ResumeAbsentDataCode(False, False, False) + '"}');
        CopyJsonRpcId(AMsg, AResponse);
        AHasResponse := True;
        Exit;
      end;
      if DWKey = EncodeWorkspaceKey('') then
        DRoot := ''
      else
        DRoot := UrlDecode(DWKey);
      if not ValidateSessionRoot(DRoot, LRootErr) then
      begin
        AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
          LRootErr, '{"code":"session-root-not-allowed"}');
        CopyJsonRpcId(AMsg, AResponse);
        AHasResponse := True;
        Exit;
      end;
      try
        Ent := CreateOrGet(SessId, DRoot);
      except
        on E: Exception do
        begin
          AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
            ServerUnknownSessionText(SessId), '{"code":"' +
            ResumeAbsentDataCode(False, False, False) + '"}');
          CopyJsonRpcId(AMsg, AResponse);
          AHasResponse := True;
          Exit;
        end;
      end;
      if Ent < 0 then
      begin
        { FEntries 满表 fail-closed（-1 sentinel；同 INVALID_PARAMS 形，不新码；
          缺席码不适用（会话在盘，仅表满），故 data 置空）。 }
        AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
          ServerSessionTableFullText, '');
        CopyJsonRpcId(AMsg, AResponse);
        AHasResponse := True;
        Exit;
      end;
    end;
  end;
  if Ent < 0 then
  begin
    AResponse := MakeJsonRpcError(AMsg.IdStr, JSONRPC_INVALID_PARAMS,
      ServerUnknownSessionText(SessId), '{"code":"' +
      ResumeAbsentDataCode(False, False, False) + '"}');
    CopyJsonRpcId(AMsg, AResponse);
    AHasResponse := True;
    Exit;
  end;
  { Turn/reload takes an operation before selecting its payload. All remaining
    handlers pin this generation on the calling thread for their bounded read. }
  if HandleTurnRun(AMsg, AResponse, AHasResponse, P, SessId, Ent) then Exit;
  if HandleStateGet(AMsg, AResponse, AHasResponse, SessId, Ent) then Exit;
  if HandleEventStream(AMsg, AResponse, AHasResponse, P, SessId, Ent) then Exit;
  if HandleActivityGet(AMsg, AResponse, AHasResponse, SessId, Ent) then Exit;
  if HandleActivityStream(AMsg, AResponse, AHasResponse, P, SessId, Ent) then Exit;
  if HandleSessionBind(AMsg, AResponse, AHasResponse, P, SessId, Ent) then Exit;
  if HandleSessionUnbind(AMsg, AResponse, AHasResponse, SessId, Ent) then Exit;
  Pin := LeaseOwner(Ent).PinRead;
  if HandleTurnCancel(AMsg, AResponse, AHasResponse, Ent) then
    Exit;
  if HandleApprovalDecide(AMsg, AResponse, AHasResponse, P, SessId, Ent) then
    Exit;
  if HandleBreakpointSet(AMsg, AResponse, AHasResponse, P, SessId, Ent) then
    Exit;
  if HandleBreakpointClear(AMsg, AResponse, AHasResponse, P, SessId, Ent) then
    Exit;
  if HandleBreakpointList(AMsg, AResponse, AHasResponse, P, SessId, Ent) then
    Exit;
  if HandleBreakpointDecide(AMsg, AResponse, AHasResponse, P, SessId, Ent) then
    Exit;
  { R-B41：远端会话 always 驾驶舱（list/clear 同源会话审批表）。 }
  if HandlePermissionAlwaysList(AMsg, AResponse, AHasResponse, P, SessId, Ent) then Exit;
  if HandlePermissionAlwaysClear(AMsg, AResponse, AHasResponse, P, SessId, Ent) then Exit;
  if HandleJobsList(AMsg, AResponse, AHasResponse, P, SessId, Ent) then
    Exit;
end;

procedure TAgentServer.Handle(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean);
var
  P: TJsonValue;
  TmpDoc: IJsonDocument;
  PrevNotifier: TAgentServer;
  RErr: TErrorInfo;
  LCmdId, LRKey, LSessionId, LReceiptVal: string;
  LCmdV, LSessV: TJsonValue;
begin
  AStop := False;
  AHasResponse := False;
  { T-24：MCP 生命周期每帧推进（断线重连复用 store backoff；异常不拖垮帧）。 }
  try
    OpsMcpTick(GetMcpStore, Int64(GetTickCount64));
  except
  end;
  { M12 S4: 单线程处理中实例即通知器（多实例测试/多服务器共存不串扰） }
  PrevNotifier := GAgentNotifier;
  GAgentNotifier := Self;
  try
    { M12 后置刀: 鉴权——设了 token 的连接必须先经 code888/auth 放行（除 auth 外
      任何方法未鉴权即拒绝 -32001；含 initialize）。
      Loopback freeze (P01): code888/hello 与 auth 同为 pre-auth（版本握手先行）。
      R904：本门必须在**任何**业务分发之前，此前置于 HandleNotification 之后
      → 未鉴权客户端可用 textDocument/didOpen 通知把任意文本写进文档表，
      随后已鉴权 turn 的 files 注入会读到它（同名方法作 request 被拒 -32001、
      作 notification 却执行，构成鉴权绕过）。通知按 JSON-RPC 2.0 不得回包，
      未鉴权一律静默丢弃（fail-closed）；请求仍回 -32001。 }
    if (FAuthToken <> '') and (not FAuthed) and (AMsg.Method <> 'code888/auth') and
      (AMsg.Method <> 'code888/hello') then
    begin
      if AMsg.Kind = rkRequest then
        RespondError(AMsg, JSONRPC_UNAUTHORIZED,
          'unauthorized: call code888/auth first', AResponse, AHasResponse);
      Exit;
    end;
    { LR-23：入站限流。shutdown 豁免（过载时仍可优雅关停）；通知超限静默
      丢弃（JSON-RPC 通知本就不回包），请求回 -32002 retryable。 }
    if (AMsg.Method <> 'code888/control/shutdown') and
      (not InboundRateAllowed) then
    begin
      if AMsg.Kind = rkRequest then
      begin
        if TryErrorByCode('rate-limited', RErr) then
          RespondErrorData(AMsg, RErr.RpcCode, RErr.Message, ErrorDataJson(RErr),
            AResponse, AHasResponse)
        else
          RespondError(AMsg, JSONRPC_SERVER_BUSY, 'rate limited (retry)',
            AResponse, AHasResponse);
      end;
      Exit;
    end;
    if HandleNotification(AMsg, AStop) then Exit;
    if AMsg.Kind <> rkRequest then Exit;
    if HandleInitialize(AMsg, AResponse, AHasResponse) then Exit;
    if AMsg.Method = 'shutdown' then
    begin
      RespondResult(AMsg, 'null', AResponse, AHasResponse);
      AStop := True;
      Exit;
    end;
    { P8d: 复用解码期已解析文档（根为整条消息，params 是其子对象），
      免二次解析；手工构造消息（ParamsDoc=nil）解析 params 文本本身。
      TmpDoc 在本方法持有，P 零拷贝引用其 params 子对象。 }
    TmpDoc := nil;
    P := GetParams(AMsg, TmpDoc);
    { LR-42：turn/run 的 command_id 收据（同步路径）。异步 turn 的终态由
      池回调发射，当前不在本表缓存；重复同步请求返回原结果，不重复执行。 }
    LCmdId := '';
    LRKey := '';
    if AMsg.Method = 'code888/turn/run' then
    begin
      LCmdV := P.ObjectGet('command_id');
      if LCmdV.IsValid and (LCmdV.Kind = jnkString) then
        LCmdId := LCmdV.AsStr.ToString;
      LSessV := P.ObjectGet('sessionId');
      if LSessV.IsValid and (LSessV.Kind = jnkString) then
        LSessionId := LSessV.AsStr.ToString
      else
        LSessionId := '';
      if LCmdId <> '' then
        LRKey := FAuthToken + '|turn/run|' + LSessionId + '|' + LCmdId;
      if (LRKey <> '') and ReceiptLookup(LRKey, LReceiptVal) then
      begin
        RespondResult(AMsg, LReceiptVal, AResponse, AHasResponse);
        Exit;
      end;
    end;
    if HandleAuth(AMsg, AResponse, AHasResponse, P) then Exit;
    if HandleHello(AMsg, AResponse, AHasResponse, P) then Exit;
    if HandleEventSub(AMsg, AResponse, AHasResponse, P) then Exit;
    if HandleControl(AMsg, AResponse, AHasResponse, AStop) then Exit;
    if HandleDocuments(AMsg, AResponse, AHasResponse) then Exit;
    { Wave 4 刀 16：扩展面（commands 三源合并 + IDE 上下文收/查；Freeze
      协议面，消费注入 turn 后移） }
    if HandleCommandsList(AMsg, AResponse, AHasResponse, P) then Exit;
    if HandleIdeContext(AMsg, AResponse, AHasResponse, P) then Exit;
    if HandleIdeContextGet(AMsg, AResponse, AHasResponse) then Exit;
    { Wave 4 刀 18：脱敏导出（本地读；link 恒过三态门 fail-closed） }
    if HandleSessionExport(AMsg, AResponse, AHasResponse, P) then Exit;
    { L2-4：daemon 生效档位查询（无参只读；鉴权门在 Handle 头已过） }
    if HandlePermissionRules(AMsg, AResponse, AHasResponse) then Exit;
    try
      if HandleSessionCreate(AMsg, AResponse, AHasResponse, P) then Exit;
      if HandleSessionLoad(AMsg, AResponse, AHasResponse, P) then Exit;
      if HandleBg(AMsg, AResponse, AHasResponse, P) then Exit;
      if HandleSessionScoped(AMsg, AResponse, AHasResponse, P) then
      begin
        if (LRKey <> '') and AHasResponse and (AResponse.Result <> '') then
          ReceiptStore(LRKey, AResponse.Result);
        Exit;
      end;
    except
      on E: ESessionError do
        RespondError(AMsg, JSONRPC_INVALID_PARAMS, E.Message, AResponse, AHasResponse);
    end;
    { 未知方法：无响应 → loop 兜底 -32601 }
  finally
    GAgentNotifier := PrevNotifier;
  end;
end;

{ M12 S14: 异步 turn——在当前（池任务）线程执行 Handle 并响应入 FSink。
  由 daemon 在读到 turn/run 时提交池任务调用；读循环因此不阻塞。
  Handle 的 turn 分支已过门闩（同 session 串行）；事件经 FSink 入队（线程安全）。 }
{ K74 异步 turn 收尾：机器终态时在**池 worker** 上跑（不是 reactor、也不是
  读帧线程）。四件事一次做完，任一失败都不许把剩下三件吞掉：
  ① 读快照构造响应（与同步路径同源：取最后一条 assistant 文本）；② 入出站
  队列（FSink 线程安全）；③ 归还 session gate；④ 释放在飞占位。
  ③④ 是**活性契约**——Server.Destroy 等在飞归零，gate 等下一轮同 session 的
  turn；漏任一个都会表现为「连接永远不释放」或「同 session 卡死」。}

procedure TAgentServer.RunTurnAsync(const AMsg: TJsonRpcMessage;
  out AAsyncTurn: Boolean);
var
  AResponse: TJsonRpcMessage;
  HasResp, Stop: Boolean;
  Prev: TAgentServer;
begin
  { 在飞 +1：Destroy 会等归零（连接关闭时 turn 任务仍在使用本实例）；
    C5 缺陷 A：经 Retain/Release，使 reactor 的 FreeDeferred 能把「归零后
    的释放」交给本任务（最后一个退出者）而不阻塞 reactor。 }
  AAsyncTurn := False;   { 默认同步路：Handle 抛错也按同步口径记账 }
  RetainInFlight;
  Prev := GAgentNotifier;
  GAgentNotifier := Self;
  try
    HasResp := False;
    Stop := False;
    GOperationAttached := False;
    try
      Handle(AMsg, AResponse, HasResp, Stop);
      { K74：同步路把响应就地构好（HasResp=True），异步路把响应交给机器终态
        回调（此刻 HasResp=False）——这就是「有没有交出去」的无侵入判据，
        不用给 Handle 再加一个出参去穿四层。
        MC1.4 K2b 例外：在飞附着也留 HasResp=False 但无机器终态钩子
        （DaemonTurnDone 永不触发）——按同步口径分流，finally 恰一次归还
        scTurn 席位；否则席位泄漏、等位者永不起跑（E-T5 配平）。 }
      AAsyncTurn := (not HasResp) and (not GOperationAttached);
      if HasResp then
        EmitRpcText(EncodeJsonRpcMessage(AResponse), True);
    except
      on E: TObject do
      begin
        { 异步边界兜底：Handle 仅转 ERuntimeError 为 -32603，其余错误
          （provider/IO 等）外抛 → 此处给客户端一个 -32603 交代。同步路径
          由 RunJsonRpcLoop 兜底；此处无 loop，必须自兜，否则客户端静默挂死、
          非 core 系异常还会杀死池 worker（core 池只吞 core 系记 stderr）。 }
        if (FSink <> nil) or (FJsonRpcSinkFn <> nil) then
        begin
          RespondError(AMsg, JSONRPC_INTERNAL_ERROR,
            'turn failed: ' + CurrentExceptionMessage, AResponse, HasResp);
          if HasResp then
            EmitRpcText(EncodeJsonRpcMessage(AResponse), True);
        end;
      end;
    end;
  finally
    GAgentNotifier := Prev;
    ReleaseInFlight;
  end;
end;

procedure AgentHandlerProc(const AMsg: TJsonRpcMessage;
  var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
  var ADeferred: Boolean; const AUserData: Pointer);
begin
  ADeferred := False;
  TAgentServer(AUserData).Handle(AMsg, AResponse, AHasResponse, AStop);
end;

procedure AgentHookCallback(const ACtx: THookContext);
begin
  if GAgentNotifier <> nil then
    GAgentNotifier.HandleHook(ACtx);
end;

procedure AgentSessionEventRoute(const AId, AKind, APayload: string);
begin
  { Registry routing carries no connection pointer. A live execution scope
    installs and restores its delivery endpoint on this thread. }
  if GAgentNotifier <> nil then
    GAgentNotifier.EmitEvent(AId, AKind, APayload, False);
end;

{ 默认审批：只读工具自动放行，其余拒绝（非交互 server 语义；
  F-F always 通道：server 无 always 键，恒 False）。 }
function DefaultServerConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
var
  Spec: TToolSpec;
  Srv: TAgentServer;
  SessId, Key, Input, Payload: string;
  Ent: TAgentEntryHandle;
  Gen, Deadline: Int64;
  Appr: Boolean;
  B: IJsonBuilder;
begin
  AFeedback := '';
  AApproved := False;
  AAlways := False;
  { B3b：plan 提案 headless 放行（无外部副作用；TUI 走模态批准） }
  if AToolName = TOOL_PLAN then
  begin
    AApproved := True;
    Exit(True);
  end;
  if FindToolSpec(AToolName, Spec) and Spec.Capabilities.IsReadOnly then
  begin
    AApproved := True;
    Exit(True);
  end;
  { LR-25: normal write/exec approval is an event + decide loop. Read-only
    tools and plan are auto-approved above; everything else fails closed when
    no server/session is available. }
  Srv := GAgentNotifier;
  SessId := GBreakpointSess;
  if (Srv = nil) or (SessId = '') then
    Exit(True);
  Input := TakeConfirmInput;
  Key := MakeApprovalKey(AToolName, Input);
  Gen := 0;
  Ent := Srv.Find(SessId);
  if Ent >= 0 then
    Gen := Srv.LeaseOwner(Ent).TurnGeneration;
  if Srv.FApprovals.Decided(SessId, Key, Gen, Appr) then
  begin
    AApproved := Appr;
    Exit(True);
  end;
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('key'); B.Str(Key);
  B.Key('tool'); B.Str(AToolName);
  B.Key('reason'); B.Str(AReason);
  B.Key('input'); B.Str(Input);
  B.Key('generation'); B.Int(Gen);
  B.EndObject;
  Payload := B.ToString;
  Srv.EmitEvent(SessId, 'approval_request', Payload, False);
  Deadline := GetTickCount64 + 120000;
  while GetTickCount64 < Deadline do
  begin
    if Srv.FApprovals.Decided(SessId, Key, Gen, Appr) then
    begin
      AApproved := Appr;
      Exit(True);
    end;
    MsSleep(50);
  end;
  { timeout = deny, fail-closed }
  AApproved := False;
  Result := True;
end;

procedure SetConfirmTestContext(AServer: TAgentServer; const ASessId: string);
begin
  GAgentNotifier := AServer;
  GBreakpointSess := ASessId;
end;

function ApprovalRegistryForTest(AServer: TAgentServer): TApprovalRegistry;
begin
  if AServer = nil then
    Result := nil
  else
    Result := AServer.FApprovals;
end;

{ P3-bpui2 逐次命中确认：命中登记在飞→事件→切片等决（`__breakpoint__:` 前缀
  剥 Id；断点失活（已 clear）仍逐次问——deny/清除语义由 turn 侧 BreakpointHitCheck
  决定，本回调只管"等决"，不解释 registry；等决期间 decide 经独立 RPC 到达，
  本线程只做 poll 消费（不回调重入），与 approval 单端回调等待同形；
  超时/取消即暂停 fail-closed 并 Expire 摘除（迟到 decide 见 expired）。
  非断点名委托 DefaultServerConfirm（装配点同源，常规确认行为零变）。 }
function ServerBreakpointConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
var
  Srv: TAgentServer;
  SessId, HitId, SkipBy: string;
  Elapsed, WaitMs: Int64;
  LApproved: Boolean;
  B: IJsonBuilder;
begin
  AFeedback := '';
  AApproved := False;
  AAlways := False;
  if Copy(AToolName, 1, Length(kBreakpointHitPrefix)) <>
    kBreakpointHitPrefix then
    Exit(DefaultServerConfirm(AToolName, AReason, AApproved, AFeedback,
      AAlways));
  Srv := GAgentNotifier;
  SessId := GBreakpointSess;
  { 无 server/会话即暂停 fail-closed（与 bp-wire 无通道暂停同形）。 }
  if (Srv = nil) or (Srv.FBreakpoints = nil) or (SessId = '') then
    Exit(True);
  HitId := Copy(AToolName, Length(kBreakpointHitPrefix) + 1,
    Length(AToolName));
  if HitId = '' then
    Exit(True);
  { 登记在飞（同命中 join 首赢；key/tool 仅审计留痕不进确认面）。 }
  Srv.FBreakpoints.PushHit(SessId, HitId, '', AReason);
  { 逐次事件（订阅白名单外即丢，SDK 按需订阅；S12 只回本连接不变）。 }
  B := JsonBuilder(32);
  B.BeginObject;
  B.Key('id');
  B.Str(HitId);
  B.EndObject;
  Srv.EmitEvent(SessId, kBreakpointHitEventKind, B.ToString);
  { MC5：待批准通知（键 = 命中 id，逐次唯一；正文优先用命中原因，
    缺失时退回工具名——渠道必须拿到可显示内容）。 }
  if AReason <> '' then
    Srv.NotifyDispatch(nkApprovalPending, SessId, 'hit:' + HitId, AReason)
  else
    Srv.NotifyDispatch(nkApprovalPending, SessId, 'hit:' + HitId, AToolName);
  { 切片等决（10ms 起 Slice 单源；poll 取决 consume 一次性；取消即停）。 }
  WaitMs := Srv.FBreakpointWaitMs;
  if WaitMs <= 0 then
    WaitMs := kBreakpointWaitDefaultMs;
  Elapsed := 0;
  while Elapsed < WaitMs do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(kBreakpointWaitSliceMs));
    Inc(Elapsed, kBreakpointWaitSliceMs);
    if Srv.FBreakpoints.PollHit(SessId, HitId, LApproved) then
    begin
      AApproved := LApproved;
      Exit(True);
    end;
    if (Srv.FGates <> nil) and Srv.FGates.IsCancelled(SessId, SkipBy) then
      Break;
  end;
  { 超时/取消即暂停 fail-closed（deny 本次阻断不断点失活：断点仍在表，
    下次重跑同 key 仍命中重问；过期摘除后迟到 decide 见 expired）。 }
  Srv.FBreakpoints.ExpireHit(SessId, HitId);
  Result := True;
end;

procedure TAgentServer.EmitEvent(const ASessId, AKind, APayload: string;
  APublish: Boolean);
var
  B: IJsonBuilder;
  N: TJsonRpcMessage;
  SubOK: Boolean;
begin
  { P2-161 W4：先发布到进程级事件环（跨连接跟随的真相源），再做本连接
    订阅过滤。hub 只存 kind/payload 原文，不解释会话语义；nil = 无共享。 }
  if APublish and (FEventHub <> nil) then
    FEventHub.Publish(ASessId, AKind, APayload);
  if (FWriteFn = nil) and (FJsonRpcSinkFn = nil) then
    Exit;
  { M12 后置刀: per-connection 订阅过滤——白名单非空且不含该 kind 则丢弃。
    M14 R2: 跟随会话维合取——sessionIds 非空且不含该 sessionId 则丢弃。
    L3/T1+T3: 排队推进（queue-changed）与对端取消归因（turn-cancelled）两
    生产者已落地（见 EmitQueueChanged / HandleTurnCancel；仍只回本连接，
    S12 不变）；shed 来源注记归 relay 侧，见 server CONTRACT §11。
    专用递归锁：事件在池线程（turn hook）产生，subscribe/initialize 在连接
    线程写 FSubKinds；hook 回调可发生在 FTableMut 持锁上下文，故不能共用表锁。 }
  FSubMut.Acquire;
  try
    SubOK := ((Length(FSubKinds) = 0) or HasSubKind(AKind)) and
      ((Length(FSubSessionIds) = 0) or HasSubSession(ASessId));
  finally
    FSubMut.Release;
  end;
  if not SubOK then
    Exit;
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessId);
  B.Key('kind');
  B.Str(AKind);
  if APayload <> '' then
  begin
    B.Key('payload');
    B.RawJson(APayload);
  end;
  B.EndObject;
  N := MakeJsonRpcNotification('code888/event', B.ToString);
  EmitRpcText(EncodeJsonRpcMessage(N), False);
end;

procedure TAgentServer.HandleHook(const ACtx: THookContext);
var
  SessId: string;
begin
  SessId := '';
  if ACtx.Session <> nil then
    SessId := ACtx.Session.Id;
  EmitEvent(SessId, ACtx.Event.Kind, string(ACtx.Event.Payload));
end;

procedure TAgentServer.NotifySessionEvent(const ASessId, AKind, APayload: string);
begin
  { 只做镜像：不落盘（真相已由会话自己写 events.jsonl）、不改状态。
    EmitEvent 内部按订阅白名单/会话维过滤后入环 + 推送。 }
  EmitEvent(ASessId, AKind, APayload);
end;

end.
