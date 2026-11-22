{ D2 L1 TUI 快照订阅面（codeServer888 §9d:174 §3a / §12 L1）。

  TUI 经 UDS 连 codeServer888 跑通列表 / 快照 / 订阅的客户端面
  （`--local` = daemon 缺席时走本地桥；回退语义与 CLI sessionops 同形，
  见 code888.server.udsrpc 单元头）：
    - ASockPath = '' 或 Reached = False（缺席/拨号失败）→ urLocal，
      调用方回退本地直读，不记错；
    - Reached 且 Ok → urDaemon；
    - Reached 但硬错（远端 error / 坏帧 / 读写超时）→ urHardError，
      调用方必须报错展示，不得回退（否则把远端真相吞成 advantageous
      本地假象；与 UdsRpcCall 语义同源）。

  口径边界（诚实注记，不虚构能力）：
    - daemon `state/get` 单快照形只回摘要（id/messages/events/state/
      bound_worktree_id/sandbox_*，见 server.agent HandleStateGet），
      不含全量消息；D-UDS-L1 裁决 A：摘要即收尾终值，渲染仍走本地桥，
      全量消息方法不在 L1 范围（见 TUI CONTRACT §40.1）；
      本面 fetch 到的摘要以路由终态消费到跟随/状态面（达且 ok 清错行，
      硬错置 UDS 错行），快照 `queue{position,waitMs}` + `stale` 经
      `LoopFollowQueueApply` 投影到会话排队/stale 写点（P2-36），
      `cancel{cancelled}` 经同缝投影到对端取消 latch（P2-37；
      `by` 只定真伪不上行文，`canCancel` 无会话槽位不消费）。
    - `code888/event/subscribe` 短连接调用只做覆盖写跟随集声明
      （**订阅声明**，发后即关连接；P2-42 起跟随轮询不再发此声明：
      每连接 `TAgentServer` 自持 FSub，关连接即丢，故每轮重申零持久
      效果；显式 `TuiUdsSubscribe/TuiTcpSubscribe` 保留供 ROADMAP
      P2-161 长连接事件流）；
      长连接**事件流**（`code888/event`
      帧持续消费 + cursor 续传）见 ROADMAP P2-161。
      P2-161 覆盖事件流长连接消费（首帧快照 + 心跳 + cursor 续传 +
      isReplay 去重）；本单元保持短连接。
    - 超时/不重试（见 TUI CONTRACT §40.1 超时表）：读写限时沿 `udsrpc`
      `kUdsRead/WriteTimeoutMs=15s` 单源；缺席回本地不记错不重试循环；
      硬错不重试不回退；跟随轮询节流为调用方时间戳比对
      （`TuiUdsPollDue`，5000ms 状态面节律），本单元无 `Sleep/Retry`
      循环、无常驻线程（`TThread` 零命中为门）。
    - 编解码一律经 server.rpc / server.client 单源，不自研第二 codec；
      本单元只读使用 server 面，不改 server 行为。
      （`tui → server.*` 唯一例外，见 check-modules `D2-TUI-SERVER-USES`；
      `launch/loop.services` 只调本单元薄 helper，不直引 server。）

  对照：CLI CliSessionList/CliSessionState（同语义 RPC 优先本地兜底）；
  借其判定形状，拒把「连上」当成功（只认终态分类）。
}
unit code888.tui.udssnap;

{$mode objfpc}{$H+}

interface

uses
  code888.server.udsrpc;

type
  { UDS 快照路由：本地兜底 / 走 daemon / 硬错（禁回退）。 }
  TUdsSnapRoute = (urLocal, urDaemon, urHardError);

{ 纯路由判定（零 IO，可单测）：ASockPath = '' 即 urLocal，不看后两参。 }
function TuiUdsSnapRouteOf(const ASockPath: string; AReached,
  AOk: Boolean): TUdsSnapRoute;

{ 订阅请求串纯构造（id 调用方给；params 经 JSON 构造非拼串；
  与 server.client 同形：EncodeJsonRpcMessage(MakeJsonRpcRequest(...))）。 }
function TuiUdsSubscribeReq(const AId, ASessionId: string): string;

{ 薄取数（UDS 短连接；语义见单元头）：ResultJson 为 daemon result 原文
  （列表形即 sessions 数组外壳，见 server.superset DaemonList*；
  快照形即摘要对象，见 HandleStateGet；jobs 形即 JobsList 对象，
  见 server CONTRACT §9.6）；urLocal 时 AErr = ''。 }
function TuiUdsFetchList(const ASockPath, AToken: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiUdsFetchSnapshot(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
{ P2-13 jobs 在表取数（UDS 短连接；语义见上注；路由分类与上二者同形）。 }
{ R-B41：always 驾驶舱远端腿（UDS 短连接；路由与 jobs/breakpoint 同形；
  list 得 `{"grants":[...]}`、clear 得 `{"removed":n}`；缺席即 urLocal
  走本地桥，硬错即错行禁回退）。 }
function TuiUdsFetchPermissionAlways(const ASockPath, AToken,
  ASessionId: string; out AResultJson, AErr: string): TUdsSnapRoute;
function TuiUdsClearPermissionAlways(const ASockPath, AToken, ASessionId: string;
  AIndex: Integer; out AResultJson, AErr: string): TUdsSnapRoute;
function TuiUdsFetchJobs(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
{ P2-24 断点在表取数（UDS 短连接；语义见上注；路由分类与上三者同形；
  ResultJson 即 `BreakpointList` 原文，见 server CONTRACT §9.5）。 }
function TuiUdsFetchBreakpoints(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
{ P2-25 断点写穿（UDS 短连接；语义见上注；路由分类与取数同形；
  ResultJson 即 `Ack` 原文，成功与否由路由终态判定，不解析行；
  缺席（sock 空/拨号失败）即 urLocal 走本地写，硬错即错行禁回退）。
  P2-46 六参：写形加 AWithEnabled/AEnabled（与 server `UdsBreakpointSetPrimed`/
  `UdsFollowParams` 同对形；缺省不送，daemon 侧缺席即缺省 true；
  TUI loop 仍走缺省，与本地窄口显式 on 同形，见 runtimeport
  BreakpointSetEnabled(...,True)（P2-61 旧恒启用别名已删））。 }
function TuiUdsStoreBreakpoint(const ASockPath, AToken, ASessionId, ABpId,
  ATool, AInput: string; out AErr: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): TUdsSnapRoute;
function TuiUdsDropBreakpoint(const ASockPath, AToken, ASessionId,
  ABpId: string; out AErr: string): TUdsSnapRoute;
{ P2-38 跟随取消写穿（UDS 短连接；与写穿同路由分类；result null 幂等，
  成功与否由路由终态判定，不解析；缺席即 urLocal 走纯本地取消，
  硬错即错文禁回退吞没（调用方经 copy-hint 行文呈现，见 loop 注）；
  P2-39：空会话 id 即 urLocal（无远端可取消，纯本地零噪音；
  与轮询空 id 早退同形，防 Esc 在未绑会话时刷 daemon 错行）。 }
function TuiUdsCancelTurn(const ASockPath, AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;
{ P2-30 TUI 跟随 TCP 臂（与上八者一一对称，唯传输为 TCP：
  AHasTcp=False（未配端点）即 urLocal 走本地；端点已配而拨号失败/
  拒连即 urHardError（TCP 显式远端永不回退本地，与 UDS 缺席回退不同，
  见 server.tcprpc 单元头）；连上后硬错即错行禁回退。
  内部经 server.tcprpc 类型化通道（同连接 load 预载 + 主请求）；
  取数形 ResultJson 原文语义与 UDS 同形；写穿形成功与否由路由终态判定；
  订阅/轮询形与 UDS 同三路最差路由。 }
function TuiTcpFetchList(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken: string; out AResultJson, AErr: string): TUdsSnapRoute;
function TuiTcpFetchSnapshot(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
{ R-B42：always 驾驶舱 TCP 臂（与 UDS 腿一一对称；AHasTcp=False 即 urLocal，
  拒连即硬错禁回退）。 }
function TuiTcpFetchPermissionAlways(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiTcpClearPermissionAlways(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string; AIndex: Integer;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiTcpFetchJobs(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiTcpFetchBreakpoints(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiTcpStoreBreakpoint(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId, ABpId, ATool, AInput: string;
  out AErr: string; AWithEnabled: Boolean = False;
  AEnabled: Boolean = True): TUdsSnapRoute;
function TuiTcpDropBreakpoint(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId, ABpId: string;
  out AErr: string): TUdsSnapRoute;
{ P2-38 跟随取消 TCP 臂（与 `TuiUdsCancelTurn` 同语义，唯传输为 TCP；
  AHasTcp=False 即 urLocal 走纯本地；拒连即硬错禁回退；
  P2-39：空会话 id 即 urLocal，与 UDS 臂同形）。 }
function TuiTcpCancelTurn(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;
function TuiTcpSubscribe(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken, ASessionId: string; out AErr: string): TUdsSnapRoute;
function TuiTcpPollFollow(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken, ASessionId: string;
  out AListJson, ASnapJson, AErr: string): TUdsSnapRoute;
function TuiUdsSubscribe(const ASockPath, AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;

{ 启动决议纯面（零 IO，可单测）：显式路径非空即它（`--uds` 覆盖），
  否则缺省 `<AHome>/codeServer888.sock`（见 server.discover），
  空 home 返空（调用方 fail-closed 走本地）。 }
function TuiUdsResolveSock(const AExplicitSock, AHome: string): string;

{ 只读 token 薄包装（env → `<home>/server.auth` 只读，不生成不落盘；
  server 接触面唯一收口，launch/loop 不直调 server.udsrpc）。 }
function TuiUdsLocalToken(const AHome: string): string;

{ 跟随轮询节流纯判据（零 IO，可单测）：从未轮询（ALastMs=0）或距上次
  ≥5000ms 即 True；单调时钟相减，首轮恒 True。 }
function TuiUdsPollDue(ALastMs, ANowMs: QWord): Boolean;

{ 跟随轮询一次（短连接组；语义见单元头）：列表取数 + 有会话 id 时快照取数
  两路（P2-42 起不再发订阅声明：短连接声明随关连接即丢零持久效果；
  显式 Subscribe 保留供 ROADMAP P2-161 长连接事件流）；两路最差路由获胜
  （硬错 > daemon > 本地），AErr 为硬错文案 `'; '` 拼接，
  urLocal 时 `AErr=''`。 }
function TuiUdsPollFollow(const ASockPath, AToken, ASessionId: string;
  out AListJson, ASnapJson, AErr: string): TUdsSnapRoute;

{ P2-161 W4 事件流长连接（server 面 `code888/event/stream` 的单帧消费）。

  与上八腿的分工：短连接组负责列表 + 周期快照（queue/stale 等无事件
  载体的状态），本驱动负责**事件**（cursor 续传、去重、断线重连）；
  两者同拍可并存，投影缝 `LoopFollowQueueApply` 幂等。

  传输缝：Open/Poll/Close 与 `code888.server.udsrpc.TUdsStreamClient`
  同语义；分离出来是为了让驱动状态机（cursor/去重/退避/心跳）零 IO
  可单测。生产装配 `TUdsStreamTransport`。

  驱动不变量（门测钉住）：
  - 单帧非阻塞：每拍至多消费一帧，无常驻线程、无阻塞读、无 Sleep 循环；
  - cursor 续传：重连带 `FCursor`，服务端回放 `isReplay=true`；
  - 去重：`seq <= FLastSeq` 一律丢弃（重投/回放不重复交付）；
    快照/reset 把 `FLastSeq` 锚到快照边界；
  - 断线（ussClosed）静默重连，不报错、不降级（既有真相保留）；
  - 缺席（拨号失败/空 sock/空会话 id）→ urLocal，不记错；
  - 硬错（坏帧/auth 错）粘滞 → urHardError，禁回退本地，不重试；
  - 心跳帧（无快照无事件）不置 Changed（空闲不重绘）；
  - 退避 250ms 起、倍增至 5000ms 封顶；活跃 100ms / 空闲 1000ms 轮询；
    心跳窗 15s，超时视为死链静默重连。 }

type
  { 单事件（stream result 的 events 行投影；payload 为 raw JSON 原文）。 }
TTuiStreamEvent = record
  Seq: Int64;
  Kind: string;
  Payload: string;
end;
TTuiStreamEvents = array of TTuiStreamEvent;

{ 一拍交付：Route 为路由终态；Changed 才需重渲（心跳/退避静默为 False）；
  HasSnapshot 时 SnapshotJson 与短连接快照同形（同一 `LoopFollowQueueApply`
  投影）；Events 已去重。 }
TTuiStreamUpdate = record
  Route: TUdsSnapRoute;
  Changed: Boolean;
  Cursor: Int64;
  HasSnapshot: Boolean;
  SnapshotJson: string;
  Events: TTuiStreamEvents;
  Err: string;
end;

{ 单帧轮询终态（TUI 侧命名；生产传输把 server.udsrpc.TUdsStreamState
  映射到此，传输缝不泄漏 server 类型）。 }
TTuiStreamState = (tssIdle, tssFrame, tssClosed, tssHardError);

TTuiStreamTransport = class
public
  { True = 已发出首请求；False = 缺席或写失败（硬错经 LastError 带出）。 }
  function Open(const ASockPath, AToken, ASessionId: string;
    ACursor: Int64): Boolean; virtual; abstract;
  { MC2：带 hub epoch 的打开（默认退化为 Open，旧传输零改；生产传输经
    TUdsStreamClient.OpenEx 回送 epoch，daemon 重启必 reset）。 }
  function OpenEx(const ASockPath, AToken, ASessionId: string;
    ACursor: Int64; const AEpoch: string): Boolean; virtual;
  function Poll(out AReplyJson, AErr: string): TTuiStreamState;
    virtual; abstract;
  procedure Close; virtual; abstract;
  function LastError: string; virtual;
end;

{ 生产传输：包 `TUdsStreamClient`（唯一生产 UDS 客户端；本单元是
  tui → server.* 的唯一例外，见 check-modules `D2-TUI-SERVER-USES`）。 }
TUdsStreamTransport = class(TTuiStreamTransport)
private
  FClient: TUdsStreamClient;
public
  constructor Create;
  destructor Destroy; override;
  function Open(const ASockPath, AToken, ASessionId: string;
    ACursor: Int64): Boolean; override;
  function OpenEx(const ASockPath, AToken, ASessionId: string;
    ACursor: Int64; const AEpoch: string): Boolean; override;
  function Poll(out AReplyJson, AErr: string): TTuiStreamState; override;
  procedure Close; override;
  function LastError: string; override;
end;

TTuiEventStreamDriver = class
private
  FTransport: TTuiStreamTransport;
  FOwnsTransport: Boolean;
  FCursor: Int64;
  FLastSeq: Int64;
  FEpoch: string;
  FSessionId: string;
  FSockPath: string;
  FToken: string;
  FOpen: Boolean;
  FHardError: string;
  FBackoffMs: QWord;
  FNextTryMs: QWord;
  FLastFrameMs: QWord;
  FNextPollMs: QWord;
  FWasDaemon: Boolean;
  procedure Drop(ANowMs: QWord);
  procedure ScheduleRetry(ANowMs: QWord);
  procedure ClearState;
public
  constructor Create(ATransport: TTuiStreamTransport;
    AOwnsTransport: Boolean = True);
  destructor Destroy; override;
  { 一拍：True = 有可消费变化（AUpdate 有效）；False = 静默（退避/心跳/
    无数据）。空 sock / 空会话 id 即本地，不记错。 }
  function Poll(ANowMs: QWord; const ASockPath, AToken, ASessionId: string;
    out AUpdate: TTuiStreamUpdate): Boolean;
  { 显式复位（换链路/退出前）：关连接 + 清 cursor/去重/硬错/退避。 }
  procedure Reset;
  property Cursor: Int64 read FCursor;
  property HardError: string read FHardError;
  property IsOpen: Boolean read FOpen;
end;

{ S5：快照 queue/cancel 纯解析（零 IO，可单测；daemon HandleStateGet 同形：
  `queue{position,waitMs,canCancel,order}` + `cancel{cancelled,by}` + `stale`；
  坏帧/缺键即 False，不抛；旧快照无键即缺省 idle，不误报排队）。 }
function TuiUdsParseFollowQueue(const ASnapJson: string; out APos: Integer;
  out AWaitMs: Int64; out ACanCancel, ACancelled, AStale: Boolean;
  out ABy: string): Boolean;
{ P2-150 跟随硬错文面单源（udssnap UDS daemon 八腿 + TCP 拒连八腿 + TCP 远错八腿共二十四处手写，改词须二十四改；
  此处叶常量五件唯一文本环 + 三纯函数，二十四腿同词消费，门测同词钉住）。 }
function TuiUdsDaemonErrText(const AMsg: string; ACode: Integer): string;
function TuiTcpDaemonErrText(const AMsg: string; ACode: Integer): string;
function TuiTcpUnreachableText: string; inline;

const
  { 跟随轮询节流窗（状态面节律；TuiUdsPollDue 唯一消费处）。 }
  kUdsFollowPollMs = 5000;
  { P2-161 W4 事件流驱动节律（驱动内单源；TUI 节拍只决定调用频率）。 }
  kUdsStreamBackoffMinMs = 250;
  kUdsStreamBackoffMaxMs = 5000;
  kUdsStreamHeartbeatMs = 15000;
  kUdsStreamActivePollMs = 100;
  kUdsStreamIdlePollMs = 1000;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  code888.server.rpc,
  code888.server.client,
  code888.server.discover,
  code888.server.eventstream,
  code888.server.tcprpc;

  { P2-150 跟随硬错文面叶常量唯一文本环（五件；
    UDS/TCP daemon 前缀双件 + 码缀双件 + 拒连整句单件，
    二十四腿同词消费，门测同词钉住）。 }
const
  kTuiUdsDaemonErrPrefix = 'uds: daemon: ';
  kTuiTcpDaemonErrPrefix = 'tcp: daemon: ';
  kTuiTcpUnreachableText = 'tcp: daemon unreachable (is the daemon running?)';
  kTuiDaemonErrCodePrefix = ' (code ';
  kTuiDaemonErrCodeSuffix = ')';

{ P2-150 跟随硬错文面纯函数（叶常量唯一文本环；带数形非 inline：
  IntToStr 经实现区既有 text.conv 边，接口段不新增 uses）。 }
function TuiUdsDaemonErrText(const AMsg: string; ACode: Integer): string;
begin
  Result := kTuiUdsDaemonErrPrefix + AMsg + kTuiDaemonErrCodePrefix +
    IntToStr(ACode) + kTuiDaemonErrCodeSuffix;
end;

function TuiTcpDaemonErrText(const AMsg: string; ACode: Integer): string;
begin
  Result := kTuiTcpDaemonErrPrefix + AMsg + kTuiDaemonErrCodePrefix +
    IntToStr(ACode) + kTuiDaemonErrCodeSuffix;
end;

function TuiTcpUnreachableText: string; inline;
begin
  Result := kTuiTcpUnreachableText;
end;

function TuiUdsSnapRouteOf(const ASockPath: string; AReached,
  AOk: Boolean): TUdsSnapRoute;
begin
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  if not AReached then
    Exit(urLocal);
  if AOk then
    Exit(urDaemon);
  Result := urHardError;
end;

function TuiUdsSubscribeReq(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionIds');
  B.BeginArray;
  B.Str(ASessionId);
  B.EndArray;
  B.EndObject;
  Result := EncodeJsonRpcMessage(MakeJsonRpcRequest(AId,
    'code888/event/subscribe', B.ToString));
end;

function SnapRouteOfRes(const ASockPath: string;
  const ARes: TUdsRpcResult): TUdsSnapRoute;
begin
  Result := TuiUdsSnapRouteOf(ASockPath, ARes.Reached, ARes.Ok);
end;

function TuiUdsFetchList(const ASockPath, AToken: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsStateList(ASockPath, AToken);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiUdsFetchSnapshot(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsStateSnapshot(ASockPath, AToken, ASessionId);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiUdsFetchPermissionAlways(const ASockPath, AToken,
  ASessionId: string; out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsPermissionAlwaysList(ASockPath, AToken,
    ASessionId);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError: AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
  end;
end;

function TuiUdsClearPermissionAlways(const ASockPath, AToken, ASessionId: string;
  AIndex: Integer; out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsPermissionAlwaysClear(ASockPath, AToken,
    ASessionId, AIndex);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError: AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
  end;
end;

{ P2-13 jobs 在表取数实现（见上注；与上二者同形）。 }
function TuiUdsFetchJobs(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsJobsList(ASockPath, AToken, ASessionId);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

{ P2-24 断点在表取数实现（见上注；与上三者同形）。 }
function TuiUdsFetchBreakpoints(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsBreakpointList(ASockPath, AToken,
    ASessionId);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

{ P2-25 断点写穿实现（见上注；与取数同路由分类；Ack 原文不解析，
  成功即 urDaemon，调用方随后走本地窄口收敛行文；
  P2-46 六参透传 server `UdsBreakpointSetPrimed` 同对形）。 }
function TuiUdsStoreBreakpoint(const ASockPath, AToken, ASessionId, ABpId,
  ATool, AInput: string; out AErr: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  { P2-28：预载连接组（短连接内存隔离：同连接 load→set，跨连接写恒 miss）。 }
  Res := code888.server.udsrpc.UdsBreakpointSetPrimed(ASockPath, AToken,
    ASessionId, ABpId, ATool, AInput, AWithEnabled, AEnabled);
  Result := SnapRouteOfRes(ASockPath, Res);
  if Result = urHardError then
    AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

function TuiUdsDropBreakpoint(const ASockPath, AToken, ASessionId,
  ABpId: string; out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  { P2-28：预载连接组（与 set 同形：同连接 load→clear）。 }
  Res := code888.server.udsrpc.UdsBreakpointClearPrimed(ASockPath, AToken,
    ASessionId, ABpId);
  Result := SnapRouteOfRes(ASockPath, Res);
  if Result = urHardError then
    AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

{ P2-38 跟随取消写穿实现（见上注；与断点写穿同预载连接组：
  同连接 load→cancel；null 幂等不解析；P2-39 空 id 早退纯本地）。 }
function TuiUdsCancelTurn(const ASockPath, AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  if Trim(ASessionId) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsTurnCancelPrimed(ASockPath, AToken,
    ASessionId);
  Result := SnapRouteOfRes(ASockPath, Res);
  if Result = urHardError then
    AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

function TuiUdsSubscribe(const ASockPath, AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := UdsRpcCall(ASockPath, AToken,
    TuiUdsSubscribeReq('tui-uds-1', ASessionId));
  Result := SnapRouteOfRes(ASockPath, Res);
  if Result = urHardError then
    AErr := TuiUdsDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

function TuiUdsResolveSock(const AExplicitSock, AHome: string): string;
begin
  if Trim(AExplicitSock) <> '' then
    Exit(Trim(AExplicitSock));
  Result := DiscoverDefaultSockPath(AHome);
end;

function TuiUdsLocalToken(const AHome: string): string;
begin
  Result := code888.server.udsrpc.UdsLocalToken(AHome);
end;

{ P2-30 TCP 路由内点（见上注；未配端点即本地，余下按终态分类；
  UDS 的“拨号失败即本地”在此不适用——TCP 显式远端拒连即硬错）。 }
function TcpRouteOfRes(AHasTcp: Boolean;
  const ARes: TUdsRpcResult): TUdsSnapRoute;
begin
  if not AHasTcp then
    Exit(urLocal);
  if not ARes.Reached then
    Exit(urHardError);
  if ARes.Ok then
    Exit(urDaemon);
  Result := urHardError;
end;

{ P2-30 TCP 取数实现（见上注；与 UDS 取数同形，唯通道为 TCP 类型化组
  + 错文前缀 tcp:）。 }
function TuiTcpFetchList(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken: string; out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpStateList(AAddr, APort, AToken);
  Result := TcpRouteOfRes(AHasTcp, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        if not Res.Reached then
          AErr := TuiTcpUnreachableText
        else
          AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiTcpFetchSnapshot(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpStateSnapshot(AAddr, APort, AToken,
    ASessionId);
  Result := TcpRouteOfRes(AHasTcp, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        if not Res.Reached then
          AErr := TuiTcpUnreachableText
        else
          AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiTcpFetchPermissionAlways(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpPermissionAlwaysList(AAddr, APort, AToken,
    ASessionId);
  Result := TcpRouteOfRes(AHasTcp, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        if not Res.Reached then
          AErr := TuiTcpUnreachableText
        else
          AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiTcpClearPermissionAlways(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string; AIndex: Integer;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpPermissionAlwaysClear(AAddr, APort, AToken,
    ASessionId, AIndex);
  Result := TcpRouteOfRes(AHasTcp, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        if not Res.Reached then
          AErr := TuiTcpUnreachableText
        else
          AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiTcpFetchJobs(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpJobsList(AAddr, APort, AToken, ASessionId);
  Result := TcpRouteOfRes(AHasTcp, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        if not Res.Reached then
          AErr := TuiTcpUnreachableText
        else
          AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

function TuiTcpFetchBreakpoints(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpBreakpointList(AAddr, APort, AToken,
    ASessionId);
  Result := TcpRouteOfRes(AHasTcp, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        if not Res.Reached then
          AErr := TuiTcpUnreachableText
        else
          AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
      end;
  end;
end;

{ P2-30 TCP 写穿实现（见上注；与 UDS 写穿同路由分类；Ack 原文不解析；
  P2-46 六参透传 server `TcpBreakpointSetPrimed` 同对形）。 }
function TuiTcpStoreBreakpoint(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId, ABpId, ATool, AInput: string;
  out AErr: string; AWithEnabled: Boolean = False;
  AEnabled: Boolean = True): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpBreakpointSetPrimed(AAddr, APort, AToken,
    ASessionId, ABpId, ATool, AInput, AWithEnabled, AEnabled);
  Result := TcpRouteOfRes(AHasTcp, Res);
  if Result = urHardError then
    if not Res.Reached then
      AErr := TuiTcpUnreachableText
    else
      AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

function TuiTcpDropBreakpoint(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId, ABpId: string;
  out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpBreakpointClearPrimed(AAddr, APort, AToken,
    ASessionId, ABpId);
  Result := TcpRouteOfRes(AHasTcp, Res);
  if Result = urHardError then
    if not Res.Reached then
      AErr := TuiTcpUnreachableText
    else
      AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

{ P2-38 跟随取消 TCP 臂实现（见上注；与 UDS 取消同预载连接组；
  P2-39 空 id 早退纯本地）。 }
function TuiTcpCancelTurn(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  if Trim(ASessionId) = '' then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpTurnCancelPrimed(AAddr, APort, AToken,
    ASessionId);
  Result := TcpRouteOfRes(AHasTcp, Res);
  if Result = urHardError then
    if not Res.Reached then
      AErr := TuiTcpUnreachableText
    else
      AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

function TuiTcpSubscribe(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken, ASessionId: string; out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Res := code888.server.tcprpc.TcpRpcCall(AAddr, APort, AToken,
    TuiUdsSubscribeReq('tui-tcp-1', ASessionId));
  Result := TcpRouteOfRes(AHasTcp, Res);
  if Result = urHardError then
    if not Res.Reached then
      AErr := TuiTcpUnreachableText
    else
      AErr := TuiTcpDaemonErrText(Res.ErrorMessage, Res.ErrorCode);
end;

{ P2-30 TCP 轮询实现（见上注；与 UDS 轮询同三路最差路由）。 }
function TuiTcpPollFollow(const AAddr: string; APort: UInt16; AHasTcp: Boolean;
  const AToken, ASessionId: string;
  out AListJson, ASnapJson, AErr: string): TUdsSnapRoute;
var
  LTmp, LE: string;
  R: TUdsSnapRoute;

  procedure JoinErr(const APart: string);
  begin
    if APart = '' then
      Exit;
    if AErr <> '' then
      AErr := AErr + '; ';
    AErr := AErr + APart;
  end;

begin
  AListJson := '';
  ASnapJson := '';
  AErr := '';
  if not AHasTcp then
    Exit(urLocal);
  Result := urLocal;
  R := TuiTcpFetchList(AAddr, APort, AHasTcp, AToken, LTmp, LE);
  case R of
    urDaemon:
      begin
        AListJson := LTmp;
        Result := urDaemon;
      end;
    urHardError:
      begin
        JoinErr(LE);
        Result := urHardError;
      end;
  end;
  if Trim(ASessionId) = '' then
    Exit(Result);
  R := TuiTcpFetchSnapshot(AAddr, APort, AHasTcp, AToken, ASessionId,
    LTmp, LE);
  case R of
    urDaemon:
      begin
        ASnapJson := LTmp;
        if Result = urLocal then
          Result := urDaemon;
      end;
    urHardError:
      begin
        JoinErr(LE);
        Result := urHardError;
      end;
  end;
  { P2-42：与 UDS 臂同因（短连接订阅零持久效果），轮询只做两路；
    TuiTcpSubscribe 保留供 ROADMAP P2-161 长连接事件流。 }
end;

function TuiUdsPollDue(ALastMs, ANowMs: QWord): Boolean;
begin
  if ALastMs = 0 then
    Exit(True);
  Result := (ANowMs - ALastMs) >= QWord(kUdsFollowPollMs);
end;

function TuiUdsPollFollow(const ASockPath, AToken, ASessionId: string;
  out AListJson, ASnapJson, AErr: string): TUdsSnapRoute;
var
  LTmp, LE: string;
  R: TUdsSnapRoute;

  procedure JoinErr(const APart: string);
  begin
    if APart = '' then
      Exit;
    if AErr <> '' then
      AErr := AErr + '; ';
    AErr := AErr + APart;
  end;

begin
  AListJson := '';
  ASnapJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Result := urLocal;
  R := TuiUdsFetchList(ASockPath, AToken, LTmp, LE);
  case R of
    urDaemon:
      begin
        AListJson := LTmp;
        Result := urDaemon;
      end;
    urHardError:
      begin
        JoinErr(LE);
        Result := urHardError;
      end;
  end;
  if Trim(ASessionId) = '' then
    Exit(Result);
  R := TuiUdsFetchSnapshot(ASockPath, AToken, ASessionId, LTmp, LE);
  case R of
    urDaemon:
      begin
        ASnapJson := LTmp;
        if Result = urLocal then
          Result := urDaemon;
      end;
    urHardError:
      begin
        JoinErr(LE);
        Result := urHardError;
      end;
  end;
  { P2-42：短连接订阅声明随连接关闭即丢（daemon 侧 FSub 跟随集为
    per-connection 内存态，见 server.agent ServeAgentConnection；
    每轮 poll 发 subscribe 即多一次往返零持久效果），故轮询只做
    列表 + 快照两路；显式 TuiUdsSubscribe 保留供 ROADMAP P2-161 长连接事件流。 }
end;

{ S5：快照 queue/cancel 纯解析（坏帧/缺键即 False；旧快照无键即 idle 缺省）。 }
function TuiUdsParseFollowQueue(const ASnapJson: string; out APos: Integer;
  out AWaitMs: Int64; out ACanCancel, ACancelled, AStale: Boolean;
  out ABy: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Q, C, V: TJsonValue;
begin
  APos := -1;
  AWaitMs := 0;
  ACanCancel := True;
  ACancelled := False;
  AStale := False;
  ABy := '';
  Result := False;
  if Trim(ASnapJson) = '' then
    Exit;
  try
    Doc := JsonParse(ASnapJson);
    if Doc.HasError then
      Exit;
    Root := Doc.Root;
    if not Root.IsObject then
      Exit;
    Q := Root.ObjectGet('queue');
    if Q.IsValid and Q.IsObject then
    begin
      V := Q.ObjectGet('position');
      if V.IsValid and V.IsInt then
        APos := V.AsInt;
      V := Q.ObjectGet('waitMs');
      if V.IsValid and V.IsInt then
        AWaitMs := V.AsInt;
      V := Q.ObjectGet('canCancel');
      if V.IsValid and V.IsBool then
        ACanCancel := V.AsBool;
    end;
    C := Root.ObjectGet('cancel');
    if C.IsValid and C.IsObject then
    begin
      V := C.ObjectGet('cancelled');
      if V.IsValid and V.IsBool then
        ACancelled := V.AsBool;
      V := C.ObjectGet('by');
      if V.IsValid and V.IsStr then
        ABy := V.AsStr.ToString;
    end;
    V := Root.ObjectGet('stale');
    if V.IsValid and V.IsBool then
      AStale := V.AsBool;
    Result := True;
  except
    Result := False;
  end;
end;

{ P2-161 W4 生产传输实现（薄包装；本单元是 tui → server.* 唯一例外）。 }

constructor TUdsStreamTransport.Create;
begin
  inherited Create;
  FClient := TUdsStreamClient.Create;
end;

destructor TUdsStreamTransport.Destroy;
begin
  FClient.Free;
  inherited Destroy;
end;

function TUdsStreamTransport.Open(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64): Boolean;
begin
  Result := FClient.Open(ASockPath, AToken, ASessionId, ACursor);
end;

function TUdsStreamTransport.OpenEx(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64; const AEpoch: string): Boolean;
begin
  Result := FClient.OpenEx(ASockPath, AToken, ASessionId, ACursor, AEpoch);
end;

function TUdsStreamTransport.Poll(out AReplyJson,
  AErr: string): TTuiStreamState;
begin
  case FClient.Poll(AReplyJson, AErr) of
    ussIdle: Result := tssIdle;
    ussFrame: Result := tssFrame;
    ussClosed: Result := tssClosed;
  else
    Result := tssHardError;
  end;
end;

procedure TUdsStreamTransport.Close;
begin
  FClient.Close;
end;

function TUdsStreamTransport.LastError: string;
begin
  Result := FClient.HardError;
end;

function TTuiStreamTransport.LastError: string;
begin
  Result := '';
end;

function TTuiStreamTransport.OpenEx(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64; const AEpoch: string): Boolean;
begin
  { 旧传输无代际概念：逐字退化为 Open（行为零变）。 }
  Result := Open(ASockPath, AToken, ASessionId, ACursor);
end;

{ P2-161 W4 驱动实现（见接口注；零 IO 状态机，传输经缝注入）。 }

constructor TTuiEventStreamDriver.Create(ATransport: TTuiStreamTransport;
  AOwnsTransport: Boolean);
begin
  inherited Create;
  FTransport := ATransport;
  FOwnsTransport := AOwnsTransport;
  ClearState;
end;

destructor TTuiEventStreamDriver.Destroy;
begin
  if FTransport <> nil then
  begin
    FTransport.Close;
    if FOwnsTransport then
      FTransport.Free;
  end;
  inherited Destroy;
end;

procedure TTuiEventStreamDriver.ClearState;
begin
  FCursor := 0;
  FLastSeq := 0;
  FEpoch := '';
  FSessionId := '';
  FSockPath := '';
  FToken := '';
  FOpen := False;
  FHardError := '';
  FBackoffMs := kUdsStreamBackoffMinMs;
  FNextTryMs := 0;
  FLastFrameMs := 0;
  FNextPollMs := 0;
  FWasDaemon := False;
end;

procedure TTuiEventStreamDriver.Reset;
begin
  if FTransport <> nil then
    FTransport.Close;
  ClearState;
end;

procedure TTuiEventStreamDriver.Drop(ANowMs: QWord);
begin
  if FTransport <> nil then
    FTransport.Close;
  FOpen := False;
  FNextPollMs := ANowMs;
end;

procedure TTuiEventStreamDriver.ScheduleRetry(ANowMs: QWord);
begin
  FNextTryMs := ANowMs + FBackoffMs;
  FBackoffMs := FBackoffMs * 2;
  if FBackoffMs > kUdsStreamBackoffMaxMs then
    FBackoffMs := kUdsStreamBackoffMaxMs;
end;

function TTuiEventStreamDriver.Poll(ANowMs: QWord;
  const ASockPath, AToken, ASessionId: string;
  out AUpdate: TTuiStreamUpdate): Boolean;
var
  LReply, LErr: string;
  LState: TTuiStreamState;
  LRep: TEventStreamReply;
  I, N: Integer;
  LSeq, LMax: Int64;
begin
  AUpdate := Default(TTuiStreamUpdate);
  AUpdate.Route := urLocal;
  AUpdate.Cursor := FCursor;
  Result := False;

  { 空 sock / 空会话 id = 无远端可读：本地，不记错（与短连接组同口径；
    空 id 早退防未绑会话时把 -32602 当硬错刷屏）。 }
  if (Trim(ASockPath) = '') or (Trim(ASessionId) = '') then
  begin
    if FOpen then
      Drop(ANowMs);
    AUpdate.Changed := FWasDaemon;
    FWasDaemon := False;
    Exit(AUpdate.Changed);
  end;

  { 换链路/换会话：cursor 与去重态属旧会话，重连从 0 起（首帧即快照）。 }
  if (FSessionId <> ASessionId) or (FSockPath <> ASockPath) or
     (FToken <> AToken) then
  begin
    if FOpen then
      Drop(ANowMs);
    FCursor := 0;
    FLastSeq := 0;
    FEpoch := '';
    FSessionId := ASessionId;
    FSockPath := ASockPath;
    FToken := AToken;
    FHardError := '';
    FBackoffMs := kUdsStreamBackoffMinMs;
    FNextTryMs := 0;
  end;

  { 硬错闩：不重试、不回退（换链路或显式 Reset 才解）。 }
  if FHardError <> '' then
  begin
    AUpdate.Route := urHardError;
    AUpdate.Err := FHardError;
    AUpdate.Changed := FWasDaemon;
    FWasDaemon := False;
    Exit(AUpdate.Changed);
  end;

  if not FOpen then
  begin
    if ANowMs < FNextTryMs then
      Exit(False);
    if not FTransport.OpenEx(FSockPath, FToken, FSessionId, FCursor, FEpoch) then
    begin
      if FTransport.LastError <> '' then
      begin
        FHardError := FTransport.LastError;
        AUpdate.Route := urHardError;
        AUpdate.Err := FHardError;
        AUpdate.Changed := True;
        FWasDaemon := False;
        Exit(True);
      end;
      { 拨号缺席 → 本地（不记错）；退避后再试。 }
      ScheduleRetry(ANowMs);
      AUpdate.Changed := FWasDaemon;
      FWasDaemon := False;
      Exit(AUpdate.Changed);
    end;
    FOpen := True;
    FLastFrameMs := ANowMs;
    FBackoffMs := kUdsStreamBackoffMinMs;
    FNextPollMs := ANowMs;
    FWasDaemon := True;
  end;

  if ANowMs < FNextPollMs then
    Exit(False);

  LState := FTransport.Poll(LReply, LErr);
  case LState of
    tssIdle:
      begin
        if (ANowMs - FLastFrameMs) >= kUdsStreamHeartbeatMs then
        begin
          { 心跳超时 = 死链：静默重连（不降级、不报错）。 }
          Drop(ANowMs);
          ScheduleRetry(ANowMs);
          Exit(False);
        end;
        FNextPollMs := ANowMs + kUdsStreamIdlePollMs;
      end;
    tssClosed:
      begin
        { 掉线属传输事件：保留既有真相，静默重连 + cursor 续传。 }
        Drop(ANowMs);
        ScheduleRetry(ANowMs);
        Exit(False);
      end;
    tssHardError:
      begin
        FHardError := LErr;
        if FHardError = '' then
          FHardError := FTransport.LastError;
        if FHardError = '' then
          FHardError := 'uds: stream hard error';
        Drop(ANowMs);
        AUpdate.Route := urHardError;
        AUpdate.Err := FHardError;
        AUpdate.Changed := True;
        FWasDaemon := False;
        Exit(True);
      end;
    tssFrame:
      begin
        FLastFrameMs := ANowMs;
        if not ParseEventStreamReply(LReply, LRep) then
        begin
          FHardError := 'uds: bad event stream frame';
          Drop(ANowMs);
          AUpdate.Route := urHardError;
          AUpdate.Err := FHardError;
          AUpdate.Changed := True;
          FWasDaemon := False;
          Exit(True);
        end;
        { 心跳（无快照无事件）= 空闲拍：按空闲节律续挂，不 100ms 空转；
          真帧按活跃节律追平。 }
        if LRep.Heartbeat and (not LRep.HasSnapshot) and
           (Length(LRep.Events) = 0) then
          FNextPollMs := ANowMs + kUdsStreamIdlePollMs
        else
          FNextPollMs := ANowMs + kUdsStreamActivePollMs;
        FCursor := LRep.Cursor;
        { MC2：记住 hub 代际，重连时回送；旧 epoch 服务端必 reset。 }
        if LRep.Epoch <> '' then
          FEpoch := LRep.Epoch;
        AUpdate.Route := urDaemon;
        AUpdate.Cursor := FCursor;
        if LRep.Reset then
          FLastSeq := 0;
        if LRep.HasSnapshot then
        begin
          { 快照即边界：其后 seq <= 边界的事件都是重投，不再交付。 }
          FLastSeq := LRep.Cursor;
          AUpdate.HasSnapshot := True;
          AUpdate.SnapshotJson := LRep.Snapshot;
          AUpdate.Changed := True;
        end;
        LMax := FLastSeq;
        N := 0;
        SetLength(AUpdate.Events, Length(LRep.Events));
        for I := 0 to High(LRep.Events) do
        begin
          LSeq := LRep.Events[I].Seq;
          if LSeq <= FLastSeq then
            Continue; { isReplay 只说明来源，去重一律看 seq }
          AUpdate.Events[N].Seq := LSeq;
          AUpdate.Events[N].Kind := LRep.Events[I].Kind;
          AUpdate.Events[N].Payload := LRep.Events[I].Payload;
          Inc(N);
          if LSeq > LMax then
            LMax := LSeq;
        end;
        SetLength(AUpdate.Events, N);
        if N > 0 then
        begin
          FLastSeq := LMax;
          AUpdate.Changed := True;
        end;
        FWasDaemon := True;
        Result := AUpdate.Changed;
      end;
  end;
end;

end.
