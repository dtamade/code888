{ L2 codeServer888：CLI→daemon UDS JSON-RPC 通道（传输件）。

  薄 CLI 的出站链路：discover 给路径（纯面）→ 本单元拨号/鉴权/收发
  （唯一生产级 UDS 客户端；tests 下的 fixture 只供门测）→ 请求串与
  应答分类复用 server.client（不自研第二 codec）→ 帧复用 server.rpc。
  对照 codex（UDS + 文件权限认证、无 bearer；远端显式、失败 fail-closed）
  与 grok-build（body-shape 存活校验）：本单元只认 socket 可达 + 响应体
  分类，不以“连上”为成功；连上后的错一律硬错，不静默回退本地。

  语义（用户定案：RPC 优先、本地兜底）：
  - Reached=False：socket 缺席/拨号失败 → 调用方回退本地直读。
  - Reached=True：已连上；Ok=False 即硬错（远端 error/坏帧/读写超时），
    调用方必须报错退出，不得回退（否则把远端真相吞成 advantageous 本地假象）。
  - 鉴权失败直接判死：auth 错即回该错帧（token 陈旧/错配 fail-fast，
    保帧对齐；调用方按终态码处理，-32001 即硬错 2）。
  底座仅 nextpas.core.net(.intf/.sync owner)/errors/time/fs/text.conv。
}
unit code888.server.udsrpc;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.net.intf;

type
  TUdsRpcResult = record
    Reached: Boolean;    { False = 缺席/不可达 → 回退本地 }
    Ok: Boolean;         { Reached 下：True=拿到 result；False=硬错 }
    ResultJson: string;  { Ok 时 result 原文 }
    ErrorCode: Integer;  { 硬错码（远端 -32xxx；本地失败 -32603） }
    ErrorMessage: string;
  end;

{ 只读本地 token（env CODE888_SERVER_PASSWORD → <home>/server.auth 文件读；
  缺席/不可读返空，不抛、不落盘；生成语义只归 server.auth.ResolveServerToken，
  本函数无副作用，session list 等只读命令可安全调用）。 }
function UdsLocalToken(const AHome: string): string;

{ 通用调用：拨 UDS → 按需 auth → 发 AReqJson（调用方经 server.client 构造）
  → 收终态响应（跳过通知/事件帧，与门测 fixture 同语义）。 }
function UdsRpcCall(const ASockPath, AToken, AReqJson: string): TUdsRpcResult;

{ state/get 列表形 + control/status 快照形（L2 短命令两形；id 固定 'uds-1'，
  auth 帧固定 'uds-auth'，同连接顺序消费，无 id 复用风险）。 }
function UdsStateList(const ASockPath, AToken: string): TUdsRpcResult;
function UdsControlStatus(const ASockPath, AToken: string): TUdsRpcResult;
{ L2-2：session/export 导出形（Doc 原文即 ResultJson；ADest 透传
  'file'/'link'，与 ClientSessionExport 同值域）。 }
function UdsSessionExport(const ASockPath, AToken, ASessionId: string;
  ASanitize: Boolean; const ADest: string): TUdsRpcResult;
{ L2-4：permission/rules 查询形（ResultJson 即 `{"rules":...}` 原文；
  无参；daemon 生效档位，override 旗不经 RPC 见 CliPermissionRules）。 }
function UdsPermissionRules(const ASockPath, AToken: string): TUdsRpcResult;
{ L2-3：state/get 单快照形（ResultJson 即快照 Doc 原文；缺席 id 由 daemon
  判 -32602 'unknown session'，调用方按文案映射退出码）。 }
function UdsStateSnapshot(const ASockPath, AToken, ASessionId: string): TUdsRpcResult;
{ P2-13：jobs/list 在表快照形（ResultJson 即 `JobsList` 原文；缺席 id 由
  daemon 判 -32602，调用方禁回退本地，与 UdsStateSnapshot 同形；
  P2-32：经预载直调组（同连接 auth → load → 主请求），与 TCP 臂对齐）。 }
{ R-B41：always 驾驶舱（远端会话）。list 形 ResultJson 即
  `{"grants":[...]}` 原文；clear 形 params 带 index（0=全清），
  ResultJson 即 `{"removed":n}` 原文。两者与 jobs/list 同预载组。 }
function UdsPermissionAlwaysList(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
function UdsPermissionAlwaysClear(const ASockPath, AToken, ASessionId: string;
  AIndex: Integer): TUdsRpcResult;
function UdsJobsList(const ASockPath, AToken, ASessionId: string): TUdsRpcResult;
{ P2-24：breakpoint/list 在表快照形（ResultJson 即 `BreakpointList` 原文；
  缺席 id 由 daemon 判 -32602，调用方禁回退本地，与 UdsJobsList 同形；
  P2-32：经预载直调组，与 TCP 臂对齐）。 }
function UdsBreakpointList(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
{ P2-32 UDS 跟随读 params 内点（JsonBuilder 逐项编码；缺席键不送，
  与 TCP `TcpFollowParams` 单源同形；P2-33 扩为四参：读形只送 sessionId，
  写形加 id/tool/input，名键语义由服务端 `BreakpointServerKeyOf` 单源保证；
  P2-45 扩为六参：写形加 AWithEnabled/AEnabled（与 CLI `BpParamsJson`/
  `ClientBreakpointSet` 同对形；缺省不送，daemon 侧缺席即缺省 true，
  见 server.agent HandleBreakpointSet，故缺省零行为变；TUI 跟随臂仍走缺省，
  与本地窄口显式 on 同形，见 runtimeport BreakpointSetEnabled(...,True)
  （P2-61 旧恒启用别名已删）。）
  P2-33：写穿组经本内点 + 预载直调组，与 TCP 臂一一对称，删 bespoke 三帧。 }
{ R-B42：always clear 的 params（`{"sessionId":…,"index":n}`，单源；
  UDS/TCP 两臂共用，不各写一份）。 }
function UdsPermissionClearParams(const ASession: string;
  AIndex: Integer): string;
function UdsFollowParams(const ASession, ABpId, ATool, AInput: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): string;
{ P2-28 写穿连接组（同连接预载 + 写：短连接语义下预载只暖本连接，
  故写穿组须同拨号同连接三帧：auth → load → set；任一失败即停，
  后继不发（保帧对齐，与 UdsAnalyzeTurn 同形）；token 首帧鉴权，
  后继空 token。clear 组同形。ResultJson 即末帧 Ack 原文。 }
function UdsBreakpointSetPrimed(const ASockPath, AToken, ASessionId,
  ABpId, ATool, AInput: string; AWithEnabled: Boolean = False;
  AEnabled: Boolean = True): TUdsRpcResult;
function UdsBreakpointClearPrimed(const ASockPath, AToken, ASessionId,
  ABpId: string): TUdsRpcResult;
{ P2-38 跟随取消写穿通道（与读臂同 params 读形：只送 sessionId；
  内部经预载直调组同连接 auth → load → turn/cancel；
  cancel 幂等 null，load miss 即真缺席；与 TCP `TcpTurnCancelPrimed`
  一一对称）。 }
function UdsTurnCancelPrimed(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
{ P2-28 预载直调组（同连接预载 + 任意主请求：auth → load → 主请求三帧
  同连接；load miss 即真缺席直接回错不发主请求；主请求原文调用方给
  （CLI BpCall 组装，含 id/method/params）；ResultJson 即末帧原文。
  只读 list 与写 set/clear 同组——load 恒幂等，禁按读写分两路。 }
function UdsSessionPrimeAndCall(const ASockPath, AToken, AMethod,
  AParamsJson: string): TUdsRpcResult;
{ L2-A：turn/run 执行形（ResultJson 即 `{"assistant":...,"injected":...}`
  原文；同连接先 `state/get` 暖加载（触发 daemon 侧磁盘真相载入，
  server 内存逐连接隔离，跨连接暖加载无效）再 `turn/run`；
  暖加载未命中即回该错（调用方回退本地，不发 turn）；
  长读限时见 kUdsTurnReadTimeoutMs，写限时与短命令同值）。 }
function UdsAnalyzeTurn(const ASockPath, AToken, ASessionId, AText: string;
  const ACreateRoot: string = ''): TUdsRpcResult;

type
  { P2-161 W4：事件流长连接单帧轮询终态。
  - ussIdle：本拍无终态帧（对端无数据）；连接仍健康。
  - ussFrame：拿到一帧 `code888/event/stream` result 原文。
  - ussClosed：对端关闭/读错/未打开（传输事件，不是硬错）。
  - ussHardError：坏帧或 auth 错（粘滞，调用方禁回退本地）。 }
TUdsStreamState = (ussIdle, ussFrame, ussClosed, ussHardError);

{ P2-161 W4：事件流长连接（唯一生产级客户端；TUI 单帧非阻塞消费）。
  - Open：拨号一次，pipeline 写 auth（有 token 时）+ 首个
    `code888/event/stream` 请求（cursor 调用方给），不等响应；
  - Poll：每拍至多消费一帧终态——先消费 auth 应答（错即 hard error），
    余为 stream result 原文；无数据即 ussIdle；
  - 零常驻线程、零阻塞读：读走 `ITcpStreamRuntime.TryRead`
    （MSG_DONTWAIT），读限时每拍重臂（deadline 是绝对时刻，长连接空闲
    会误判 `tsiorTimeout`）；
  - 硬错（坏帧/auth 错）粘滞本对象，调用方禁回退本地（与 UdsRpcCall
    同源语义）；对端掉线不算硬错（ussClosed，调用方重连 + cursor 续传）；
  - 生命周期：Open 成功即持有连接，Close/Destroy 关闭；Open 前先 Close。 }
TUdsStreamClient = class
private
  FConn: ITcpStream;
  FBuf: string;
  FBufPos: Integer;
  FAuthPending: Boolean;
  FHardError: string;
  FErrorCode: Integer;
  FSessionId: string;
  FCursor: Int64;
  FEpoch: string;
  FOutstanding: Boolean;
  function SendNext: Boolean;
public
  constructor Create;
  destructor Destroy; override;
  { True = 已发出首请求；False = 拨号缺席（HardError=''）或写失败
    （HardError 非空，调用方按硬错处理）。 }
  function Open(const ASockPath, AToken, ASessionId: string;
    ACursor: Int64): Boolean;
  { MC2：带 hub epoch 的打开（重连续传须回送首帧 epoch；旧 epoch 服务端
    必 reset+快照）。AEpoch='' 与 Open 逐字同义（旧客户端语义）。 }
  function OpenEx(const ASockPath, AToken, ASessionId: string;
    ACursor: Int64; const AEpoch: string): Boolean;
  function Poll(out AReplyJson, AErr: string): TUdsStreamState;
  procedure Close;
  function IsOpen: Boolean;
  property HardError: string read FHardError;
  property ErrorCode: Integer read FErrorCode;
end;

{ 帧事务单源（M14-L5-② T-X2：`server.tcprpc` 复用，不复制帧逻辑）。
  按需 auth（空 token 跳过；auth 错即停保帧对齐）+ 发请求收终态；
  True = 收到终态响应，False = 无响应/坏帧/EOF/读写错。 }
function UdsTransact(AConn: ITcpStream; const AToken, AReqJson: string;
  out AResp: string): Boolean;
{ 终态分类填结果（True = 拿到 result；False = 远端 error/坏帧，码与文案已填）。 }
procedure UdsFillResult(const AResp: string; var R: TUdsRpcResult);
{ 连接 finally 关（nil 安全）。 }
procedure UdsClose(AConn: ITcpStream);

implementation

uses
  nextpas.core.errors,
  nextpas.core.net,
  nextpas.core.net.sync,
  nextpas.core.text.conv,
  nextpas.core.time,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  code888.server.rpc,
  code888.server.client,
  code888.server.eventstream;

const
  kUdsReadTimeoutMs = 15000;
  kUdsWriteTimeoutMs = 15000;
  { P2-161 W4：事件流长连接读限时（TryRead 每拍重臂；deadline 过期即
    tsiorTimeout，故取大于心跳窗的值，空闲不误判死链）。 }
  kUdsStreamReadTimeoutMs = 60000;
  { L2-A：turn 专用读限时（LLM + 工具可数分钟，exec_cpu 缺省 60s；短命令
    15s 不动，见 D6）。写限时与短命令同值（请求体小，无需加长）。 }
  kUdsTurnReadTimeoutMs = 120000;
  kUdsReadChunk = 4096;

function UdsLocalToken(const AHome: string): string;
var
  P: string;
begin
  Result := '';
  try
    if Trim(GetEnv('CODE888_SERVER_PASSWORD')) <> '' then
      Exit(Trim(GetEnv('CODE888_SERVER_PASSWORD')));
    if Trim(AHome) = '' then
      Exit;
    { 与 server.auth 同字面（<home>/server.auth），只读不生成 }
    P := AHome + '/server.auth';
    if not Exists(P) then
      Exit;
    Result := Trim(ReadFileText(P));
  except
    on E: Exception do
      Result := '';
  end;
end;

{ 全量写（偏写循环；对端已关即抛，由调用方记硬错） }
procedure UdsWriteAll(const AConn: ITcpStream; const AFrame: string);
var
  Sent, N: SizeUInt;
begin
  Sent := 0;
  while Sent < SizeUInt(Length(AFrame)) do
  begin
    N := AConn.Write(AFrame[1 + Sent], SizeUInt(Length(AFrame)) - Sent);
    if N = 0 then
      raise ENetworkError.Create('uds write returned 0 (peer closed)');
    Inc(Sent, N);
  end;
end;

{ 收终态响应（result/error；通知/事件帧跳过；EOF/致命帧/读错返 False） }
function UdsRecvResponse(const AConn: ITcpStream; out APayload: string): Boolean;
var
  Buf: string;
  Pos: Integer;
  Payload: string;
  Fatal: Boolean;
  D: TJsonRpcDecodeResult;
  N: LongInt;
  Rem: Integer;
begin
  Result := False;
  APayload := '';
  Buf := '';
  Pos := 1;
  repeat
    if TryReadFrame(Buf, Pos, Payload, Fatal) then
    begin
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind in [rkResult, rkError]) then
      begin
        APayload := Payload;
        Exit(True);
      end;
      Continue;
    end;
    if Fatal then
      Exit(False);
    { 精确扩展：只保留未消费部分 + 新读入（与门测 fixture 同形——
      SetLength 扩展区未初始化，垃圾会误导帧长判断） }
    Buf := Copy(Buf, Pos, Length(Buf) - Pos + 1);
    Pos := 1;
    Rem := Length(Buf);
    SetLength(Buf, Rem + kUdsReadChunk);
    try
      N := AConn.Read(Buf[Rem + 1], kUdsReadChunk);
    except
      on E: ENetworkError do
        Exit(False);
      on E: ETimeoutError do
        Exit(False);
    end;
    if N = 0 then
      Exit(False);
    SetLength(Buf, Rem + N);
  until False;
end;

{ 内点：拨号 + 读写限时装配（nil = 空路径/缺席/拒连；限时 best-effort，
  不支持的流实现忽略）。 }
function UdsDial(const ASockPath: string; AReadTimeoutMs: LongInt): ITcpStream;
var
  ReadMs: LongInt;
begin
  Result := nil;
  if Trim(ASockPath) = '' then
    Exit;
  ReadMs := AReadTimeoutMs;
  if ReadMs <= 0 then
    ReadMs := kUdsReadTimeoutMs;
  try
    Result := UnixConnect(ASockPath);
  except
    on E: Exception do
    begin
      Result := nil;
      Exit;
    end;
  end;
  try
    Result.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(ReadMs)));
  except
    on E: Exception do
      ;
  end;
  try
    Result.SetWriteDeadline(TDeadline.After(
      TDuration.FromMilliseconds(kUdsWriteTimeoutMs)));
  except
    on E: Exception do
      ;
  end;
end;

{ 内点：按需 auth（空 token 跳过；响应只消费不判定，见单元头）+ 发请求收终态
  （True = 收到终态响应；False = 无响应/坏帧/EOF/读写错，调用方记硬错）。 }
function UdsTransact(AConn: ITcpStream; const AToken, AReqJson: string;
  out AResp: string): Boolean;
var
  LToken, Discard: string;
  DAuth: TJsonRpcDecodeResult;
begin
  Result := False;
  AResp := '';
  LToken := Trim(AToken);
  if LToken <> '' then
  begin
    UdsWriteAll(AConn, FramePayload(ClientAuth('uds-auth', LToken)));
    { auth 错即停：token 陈旧/错配时后继主请求同样 -32001，且两个响应帧
      会错位成“主请求吃到 auth 响应”——fail-fast 保帧对齐（D3b 修正）。 }
    if not UdsRecvResponse(AConn, Discard) then
      Exit;
    DAuth := DecodeJsonRpcMessage(Discard);
    if DAuth.Ok and (DAuth.Msg.Kind = rkError) then
    begin
      AResp := Discard;
      Exit(True);
    end;
  end;
  UdsWriteAll(AConn, FramePayload(AReqJson));
  if not UdsRecvResponse(AConn, AResp) then
    Exit;
  Result := True;
end;

{ 内点：终态分类填结果（True = 拿到 result；False = 远端 error/坏帧，
  码与文案已填；调用方按 Reached/Ok 语义处理）。 }
procedure UdsFillResult(const AResp: string; var R: TUdsRpcResult);
var
  Ans: TClientAnswer;
begin
  Ans := ClientClassify(AResp);
  case Ans.Kind of
    cakResult:
      begin
        R.Ok := True;
        R.ResultJson := Ans.ResultJson;
      end;
    cakError:
      begin
        R.Ok := False;
        R.ErrorCode := Ans.ErrorCode;
        R.ErrorMessage := Ans.ErrorMessage;
      end;
  else
    begin
      R.Ok := False;
      R.ErrorCode := JSONRPC_INTERNAL_ERROR;
      R.ErrorMessage := 'uds: bad frame';
    end;
  end;
end;

{ 内点：连接 finally 关（nil 安全）。 }
procedure UdsClose(AConn: ITcpStream);
begin
  if AConn = nil then
    Exit;
  try
    AConn.Close;
  except
    on E: Exception do
      ;
  end;
end;

{ 超时参数化内点（读限时调用方给；写限时恒 kUdsWriteTimeoutMs；其余与
  UdsRpcCall 同语义：Reached/Ok/鉴权消费/终态分类/连接 finally 关）。 }
function UdsRpcCallWithTimeout(const ASockPath, AToken, AReqJson: string;
  AReadTimeoutMs: LongInt): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := UdsDial(ASockPath, AReadTimeoutMs);
  if Conn = nil then
    Exit; { 缺席/拒连 → 回退本地（不记错、不抛） }
  Result.Reached := True;
  try
    try
      if not UdsTransact(Conn, AToken, AReqJson, Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
    except
      on E: Exception do
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: ' + E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    UdsClose(Conn);
  end;
end;

function UdsRpcCall(const ASockPath, AToken, AReqJson: string): TUdsRpcResult;
begin
  Result := UdsRpcCallWithTimeout(ASockPath, AToken, AReqJson, kUdsReadTimeoutMs);
end;

function UdsStateList(const ASockPath, AToken: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken, ClientStateList('uds-1'));
end;

function UdsControlStatus(const ASockPath, AToken: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken, ClientControlStatus('uds-1'));
end;

function UdsSessionExport(const ASockPath, AToken, ASessionId: string;
  ASanitize: Boolean; const ADest: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken,
    ClientSessionExport('uds-1', ASessionId, ASanitize, ADest));
end;

function UdsStateSnapshot(const ASockPath, AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken, ClientStateGet('uds-1', ASessionId));
end;

{ P2-13：jobs/list 通道实现（见上注；P2-32 经预载直调组，与 TCP 臂对齐；
  id 调用方给 'uds-1'，见 UdsSessionPrimeAndCall 注）。 }
function UdsPermissionAlwaysList(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/permission/always/list', UdsFollowParams(ASessionId, '', '', ''));
end;

function UdsPermissionAlwaysClear(const ASockPath, AToken, ASessionId: string;
  AIndex: Integer): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/permission/always/clear',
    UdsPermissionClearParams(ASessionId, AIndex));
end;

function UdsJobsList(const ASockPath, AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken, 'code888/jobs/list',
    UdsFollowParams(ASessionId, '', '', ''));
end;

{ P2-24：breakpoint/list 通道实现（见上注；P2-32 经预载直调组，与 TCP 臂对齐）。 }
function UdsBreakpointList(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/breakpoint/list', UdsFollowParams(ASessionId, '', '', ''));
end;

{ P2-32 UDS 跟随读 params 内点实现（见上注；与 TCP `TcpFollowParams`
  单源同形；P2-33 四参：缺席键不送；P2-45 六参：AWithEnabled 为 False 即
  不送 enabled 键（daemon 侧缺席即缺省 true），True 即送 AEnabled 值，
  与 CLI `BpParamsJson`/`ClientBreakpointSet` 同对形）。 }
function UdsPermissionClearParams(const ASession: string;
  AIndex: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  if ASession <> '' then
  begin
    B.Key('sessionId');
    B.Str(ASession);
  end;
  B.Key('index');
  B.Int(AIndex);
  B.EndObject;
  Result := B.ToString;
end;

function UdsFollowParams(const ASession, ABpId, ATool, AInput: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASession);
  if ABpId <> '' then
  begin
    B.Key('id');
    B.Str(ABpId);
  end;
  if ATool <> '' then
  begin
    B.Key('tool');
    B.Str(ATool);
  end;
  if AInput <> '' then
  begin
    B.Key('input');
    B.Str(AInput);
  end;
  if AWithEnabled then
  begin
    B.Key('enabled');
    B.Bool(AEnabled);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function UdsPermissionRules(const ASockPath, AToken: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken, ClientPermissionRules('uds-1'));
end;

{ P2-28 写穿连接组实现（见上注；P2-43 与 clear 同形收敛为预载直调组
  薄转发：主请求文由 `UdsFollowParams` 写形单源构造（缺席键不送；
  服务端缺席键与空串键同等 `-32602 'id and tool are required'`，
  见 server.agent HandleBreakpointSet，故收敛保行为；名键语义由服务端
  `BreakpointServerKeyOf` 单源保证）；与 TCP `TcpBreakpointSetPrimed`
  一一对称（该臂 P2-33 起已走单源，本刀 UDS 臂对齐）。
  P2-45：enabled 透传（缺省不送，daemon 侧缺席即缺省 true 零行为变；
  TUI 跟随臂仍走缺省，与本地窄口显式 on 同形，见 runtimeport
  BreakpointSetEnabled(...,True)（P2-61 旧恒启用别名已删））。
  ResultJson 即末帧 Ack 原文）。 }
function UdsBreakpointSetPrimed(const ASockPath, AToken, ASessionId,
  ABpId, ATool, AInput: string; AWithEnabled: Boolean = False;
  AEnabled: Boolean = True): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/breakpoint/set', UdsFollowParams(ASessionId, ABpId, ATool,
    AInput, AWithEnabled, AEnabled));
end;

{ P2-28 写穿连接组实现（见上注；P2-33 同 set 收敛：预载直调组薄转发，
  与 TCP `TcpBreakpointClearPrimed` 一一对称）。 }
function UdsBreakpointClearPrimed(const ASockPath, AToken, ASessionId,
  ABpId: string): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/breakpoint/clear', UdsFollowParams(ASessionId, ABpId, '', ''));
end;

{ P2-38 跟随取消写穿实现（见上注；params 复用读形单源，名键/断点键零耦合；
  ResultJson 即末帧 null 原文，不解析）。 }
function UdsTurnCancelPrimed(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/turn/cancel', UdsFollowParams(ASessionId, '', '', ''));
end;

{ P2-28 预载直调组实现（见上注；主请求帧调用方组装原文直发；
  load 帧 id 固定 'uds-load'，主请求 id 调用方给（'bp-1' 等）；
  load miss 即回该错，主请求不发）。 }
function UdsSessionPrimeAndCall(const ASockPath, AToken, AMethod,
  AParamsJson: string): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp, MainReq: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  SessId: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := UdsDial(ASockPath, kUdsReadTimeoutMs);
  if Conn = nil then
    Exit;
  Result.Reached := True;
  try
    try
      { 会话提取（params 文取 sessionId；坏形即缺参错，不拨 load——
        预载永不遮缺参错，由本组直接回 -32602 同形）。 }
      SessId := '';
      Doc := JsonParse(AParamsJson);
      if Doc.HasError then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INVALID_PARAMS;
        Result.ErrorMessage := SESSION_ID_REQUIRED_TEXT;
        Exit;
      end;
      Root := Doc.Root;
      if Root.IsObject then
      begin
        V := Root.ObjectGet('sessionId');
        if V.IsValid and (V.Kind = jnkString) then
          SessId := V.AsStr.ToString;
      end;
      if SessId = '' then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INVALID_PARAMS;
        Result.ErrorMessage := SESSION_ID_REQUIRED_TEXT;
        Exit;
      end;
      if not UdsTransact(Conn, AToken,
        ClientSessionLoad('uds-load', SessId), Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
      if not Result.Ok then
        Exit;
      MainReq := '{"jsonrpc":"2.0","id":"bp-1","method":"' + AMethod +
        '","params":' + AParamsJson + '}';
      if not UdsTransact(Conn, '', MainReq, Resp) then
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
    except
      on E: Exception do
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: ' + E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    UdsClose(Conn);
  end;
end;

function UdsAnalyzeTurn(const ASockPath, AToken, ASessionId, AText: string;
  const ACreateRoot: string): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := UdsDial(ASockPath, kUdsTurnReadTimeoutMs);
  if Conn = nil then
    Exit; { 缺席/拒连 → 回退本地（不记错、不抛） }
  Result.Reached := True;
  try
    try
      { 一阶段：暖加载（state/get 单快照形；内存缺席按磁盘真相载入，
        同连接后继 turn 可见；未命中即回该错，不发 turn）。 }
      if not UdsTransact(Conn, AToken, ClientStateGet('uds-1', ASessionId), Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
      { R219：新会话首轮 unknown → 同连接 create(root) 再重试 state/get；
        不另开连接，避免直接驱动 accept 循环的测试/客户端时序变化。 }
      if (not Result.Ok) and (ACreateRoot <> '') then
      begin
        if not UdsTransact(Conn, '',
          ClientSessionCreateIn('uds-c', ASessionId, ACreateRoot), Resp) then
        begin
          Result.Ok := False;
          Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
          Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
          Exit;
        end;
        UdsFillResult(Resp, Result);
        if not Result.Ok then
          Exit;
        if not UdsTransact(Conn, '',
          ClientStateGet('uds-2', ASessionId), Resp) then
        begin
          Result.Ok := False;
          Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
          Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
          Exit;
        end;
        UdsFillResult(Resp, Result);
      end;
      if not Result.Ok then
        Exit;
      { 二阶段：turn/run（同连接，会话条目可见；token 已鉴权，不再重发）。 }
      if not UdsTransact(Conn, '', ClientTurnRun('uds-1', ASessionId, AText), Resp) then
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := UDS_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
    except
      on E: Exception do
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: ' + E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    UdsClose(Conn);
  end;
end;

{ P2-161 W4 事件流长连接实现（见接口注）。 }

constructor TUdsStreamClient.Create;
begin
  inherited Create;
  FConn := nil;
  FBuf := '';
  FBufPos := 1;
  FAuthPending := False;
  FHardError := '';
  FErrorCode := 0;
  FSessionId := '';
  FCursor := 0;
  FEpoch := '';
  FOutstanding := False;
end;

destructor TUdsStreamClient.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TUdsStreamClient.IsOpen: Boolean;
begin
  Result := FConn <> nil;
end;

procedure TUdsStreamClient.Close;
begin
  if FConn <> nil then
  begin
    UdsClose(FConn);
    FConn := nil;
  end;
  FBuf := '';
  FBufPos := 1;
  FAuthPending := False;
  FOutstanding := False;
end;

{ 单飞续挂：服务端是请求/应答面（不做推送），故每消费一拍回复后按最新
  cursor 再挂下一拍；不续挂则首帧后永远静默（心跳/新事件都收不到）。 }
function TUdsStreamClient.SendNext: Boolean;
var
  LReq: string;
begin
  Result := False;
  if FConn = nil then
    Exit;
  LReq := EncodeJsonRpcMessage(MakeJsonRpcRequest('tui-stream',
    kEventStreamMethod, EventStreamParamsJsonEx(FSessionId, FCursor, 0,
    FEpoch)));
  try
    UdsWriteAll(FConn, FramePayload(LReq));
    FOutstanding := True;
    Result := True;
  except
    on E: Exception do
    begin
      FOutstanding := False;
      Close;
      Result := False;
    end;
  end;
end;

function TUdsStreamClient.Open(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64): Boolean;
begin
  Result := OpenEx(ASockPath, AToken, ASessionId, ACursor, '');
end;

function TUdsStreamClient.OpenEx(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64; const AEpoch: string): Boolean;
var
  LReq: string;
begin
  Close;
  FHardError := '';
  FErrorCode := 0;
  FSessionId := ASessionId;
  FCursor := ACursor;
  FEpoch := AEpoch;
  FConn := UdsDial(ASockPath, kUdsStreamReadTimeoutMs);
  if FConn = nil then
    Exit(False); { 缺席/拒连：调用方回退本地，不记错 }
  try
    { pipeline：auth 与首请求连发，省一次往返；响应按序消费。 }
    if Trim(AToken) <> '' then
    begin
      UdsWriteAll(FConn, FramePayload(ClientAuth('uds-auth', Trim(AToken))));
      FAuthPending := True;
    end;
    LReq := EncodeJsonRpcMessage(MakeJsonRpcRequest('tui-stream',
      kEventStreamMethod, EventStreamParamsJsonEx(ASessionId, ACursor, 0,
      AEpoch)));
    UdsWriteAll(FConn, FramePayload(LReq));
    FOutstanding := True;
    Result := True;
  except
    on E: Exception do
    begin
      FHardError := 'uds: ' + E.ClassName + ': ' + E.Message;
      FErrorCode := JSONRPC_INTERNAL_ERROR;
      Close;
      Result := False;
    end;
  end;
end;

function TUdsStreamClient.Poll(out AReplyJson, AErr: string): TUdsStreamState;
var
  LPayload: string;
  LFatal: Boolean;
  LRep: TEventStreamReply;
  LRt: ITcpStreamRuntime;
  LR: TTcpStreamIOResult;
  LN: SizeUInt;
  LRem: Integer;
  D: TJsonRpcDecodeResult;
begin
  AReplyJson := '';
  AErr := '';
  if FConn = nil then
    Exit(ussClosed);
  if FHardError <> '' then
  begin
    AErr := FHardError;
    Exit(ussHardError);
  end;
  { 续挂：上拍回复已消费（无在飞请求）即按最新 cursor 再挂一拍。 }
  if (not FOutstanding) and (not SendNext) then
    Exit(ussClosed);
  { 每拍重臂读限时（deadline 是绝对时刻，非滑动窗；不重臂即把健康空闲
    当成 tsiorTimeout 死链）。 }
  try
    FConn.SetReadDeadline(TDeadline.After(
      TDuration.FromMilliseconds(kUdsStreamReadTimeoutMs)));
  except
    on E: Exception do
      ;
  end;
  repeat
    if TryReadFrame(FBuf, FBufPos, LPayload, LFatal) then
    begin
      if LFatal then
      begin
        FHardError := 'uds: bad frame';
        FErrorCode := JSONRPC_INTERNAL_ERROR;
        AErr := FHardError;
        Exit(ussHardError);
      end;
      D := DecodeJsonRpcMessage(LPayload);
      if D.Ok and (D.Msg.Kind in [rkResult, rkError]) then
      begin
        if FAuthPending then
        begin
          FAuthPending := False;
          if D.Msg.Kind = rkError then
          begin
            { auth 错即判死：token 陈旧/错配，禁回退本地（与 UdsTransact
              的 fail-fast 同源）。 }
            FHardError := D.Msg.Error.Message;
            FErrorCode := D.Msg.Error.Code;
            AErr := FHardError;
            Exit(ussHardError);
          end;
          Continue;
        end;
        { 服务端错（会话不存在/参数不合）即判死：与 auth 同口径，禁回退。 }
        if D.Msg.Kind = rkError then
        begin
          FHardError := D.Msg.Error.Message;
          FErrorCode := D.Msg.Error.Code;
          AErr := FHardError;
          FOutstanding := False;
          Exit(ussHardError);
        end;
        { 只交付 result 体（驱动侧按流回复解）；记 cursor 供下一拍续挂。 }
        if not ParseEventStreamReply(D.Msg.Result, LRep) then
        begin
          FHardError := 'uds: bad event stream reply';
          FErrorCode := JSONRPC_INTERNAL_ERROR;
          AErr := FHardError;
          FOutstanding := False;
          Exit(ussHardError);
        end;
        FCursor := LRep.Cursor;
        if LRep.Epoch <> '' then
          FEpoch := LRep.Epoch;
        FOutstanding := False;
        AReplyJson := D.Msg.Result;
        Exit(ussFrame);
      end;
      Continue; { 通知/事件帧跳过（stream 是独立读面） }
    end;
    if LFatal then
    begin
      FHardError := 'uds: bad frame';
      FErrorCode := JSONRPC_INTERNAL_ERROR;
      AErr := FHardError;
      Exit(ussHardError);
    end;
    { 精确扩展：只留未消费段 + 新读入（同 UdsRecvResponse）。 }
    FBuf := Copy(FBuf, FBufPos, Length(FBuf) - FBufPos + 1);
    FBufPos := 1;
    LRem := Length(FBuf);
    SetLength(FBuf, LRem + kUdsReadChunk);
    LRt := nil;
    try
      FConn.QueryInterface(ITcpStreamRuntime, LRt);
    except
      LRt := nil;
    end;
    if LRt = nil then
    begin
      SetLength(FBuf, LRem);
      Exit(ussClosed);
    end;
    try
      LR := LRt.TryRead(FBuf[LRem + 1], kUdsReadChunk, LN);
    except
      on E: Exception do
      begin
        SetLength(FBuf, LRem);
        Exit(ussClosed);
      end;
    end;
    case LR of
      tsiorOk:
        begin
          if LN = 0 then
          begin
            SetLength(FBuf, LRem);
            Exit(ussClosed);
          end;
          SetLength(FBuf, LRem + Integer(LN));
        end;
      tsiorWouldBlock:
        begin
          SetLength(FBuf, LRem);
          Exit(ussIdle);
        end;
    else
      SetLength(FBuf, LRem);
      Exit(ussClosed);
    end;
  until False;
end;

end.
