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
function UdsJobsList(const ASockPath, AToken, ASessionId: string): TUdsRpcResult;
{ P2-24：breakpoint/list 在表快照形（ResultJson 即 `BreakpointList` 原文；
  缺席 id 由 daemon 判 -32602，调用方禁回退本地，与 UdsJobsList 同形；
  P2-32：经预载直调组，与 TCP 臂对齐）。 }
function UdsBreakpointList(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
{ P2-32 UDS 跟随读 params 内点（JsonBuilder 逐项编码；只送 sessionId，
  与 TCP `TcpFollowParams` 单源同形，缺席键不送）。 }
function UdsFollowParams(const ASession: string): string;
{ P2-25：breakpoint set/clear 写穿形（ResultJson 即 `Ack` 原文；
  缺席 id/忙态/封顶由 daemon 判错，调用方按 `TUdsSnapRoute` 同语义
  消费：daemon 即成功，硬错即错行，缺席走本地，与 UdsJobsList 同形）。 }
function UdsBreakpointSet(const ASockPath, AToken, ASessionId, ABpId,
  ATool, AInput: string): TUdsRpcResult;
function UdsBreakpointClear(const ASockPath, AToken, ASessionId,
  ABpId: string): TUdsRpcResult;
{ UDS 会话预载（同连接内存载入；纯 load 语义：磁盘有即载入本连接
  条目，无即 -32602 不创建；供同连接后继写/读形复用，见单元头注记。
  缺席回调用方走本地；只读列表形禁预载（state/get 只读语义已够）。 }
function UdsSessionPrime(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
{ P2-28 写穿连接组（同连接预载 + 写：短连接语义下预载只暖本连接，
  故写穿组须同拨号同连接三帧：auth → load → set；任一失败即停，
  后继不发（保帧对齐，与 UdsAnalyzeTurn 同形）；token 首帧鉴权，
  后继空 token。clear 组同形。ResultJson 即末帧 Ack 原文。 }
function UdsBreakpointSetPrimed(const ASockPath, AToken, ASessionId,
  ABpId, ATool, AInput: string): TUdsRpcResult;
function UdsBreakpointClearPrimed(const ASockPath, AToken, ASessionId,
  ABpId: string): TUdsRpcResult;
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
function UdsAnalyzeTurn(const ASockPath, AToken, ASessionId, AText: string): TUdsRpcResult;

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
  code888.server.client;

const
  kUdsReadTimeoutMs = 15000;
  kUdsWriteTimeoutMs = 15000;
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
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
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
function UdsJobsList(const ASockPath, AToken, ASessionId: string): TUdsRpcResult;
var
  LB: IJsonBuilder;
begin
  LB := JsonBuilder(64);
  LB.BeginObject;
  LB.Key('sessionId');
  LB.Str(ASessionId);
  LB.EndObject;
  Result := UdsSessionPrimeAndCall(ASockPath, AToken, 'code888/jobs/list',
    LB.ToString);
end;

{ P2-24：breakpoint/list 通道实现（见上注；P2-32 经预载直调组，与 TCP 臂对齐）。 }
function UdsBreakpointList(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
begin
  Result := UdsSessionPrimeAndCall(ASockPath, AToken,
    'code888/breakpoint/list', UdsFollowParams(ASessionId));
end;

{ P2-32 UDS 跟随读 params 内点实现（见上注；与 TCP `TcpFollowParams`
  单源同形）。 }
function UdsFollowParams(const ASession: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASession);
  B.EndObject;
  Result := B.ToString;
end;

{ P2-25：breakpoint set/clear 写穿实现（见上注；id 固定 'uds-1'，
  与短命令同形；enabled 缺省 true 不送，由服务端补）。 }
function UdsBreakpointSet(const ASockPath, AToken, ASessionId, ABpId,
  ATool, AInput: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken,
    ClientBreakpointSet('uds-1', ASessionId, ABpId, ATool, AInput,
      False, True));
end;

function UdsBreakpointClear(const ASockPath, AToken, ASessionId,
  ABpId: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken,
    ClientBreakpointClear('uds-1', ASessionId, ABpId));
end;

function UdsPermissionRules(const ASockPath, AToken: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken, ClientPermissionRules('uds-1'));
end;

{ P2-28：session/load 预载实现（见上注；id 固定 'uds-1'，与短命令同形）。 }
function UdsSessionPrime(const ASockPath, AToken,
  ASessionId: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken,
    ClientSessionLoad('uds-1', ASessionId));
end;

{ P2-28 写穿连接组实现（见上注）。 }
function UdsBreakpointSetPrimed(const ASockPath, AToken, ASessionId,
  ABpId, ATool, AInput: string): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := UdsDial(ASockPath, kUdsReadTimeoutMs);
  if Conn = nil then
    Exit;
  Result.Reached := True;
  try
    try
      if not UdsTransact(Conn, AToken,
        ClientSessionLoad('uds-load', ASessionId), Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
        Exit;
      end;
      { load 回事件帧即连接异常（load 恒有终态；事件帧无 id，
        UdsRecvResponse 只收终态——此处无终态即对端提前关连接）。 }
      UdsFillResult(Resp, Result);
      if not Result.Ok then
        Exit;
      { P2-28 注：load 成功附带 session_start 事件帧（BindSession 经 hook
        发射，只回本连接；UdsRecvResponse 已跳过事件帧取终态，后继 set
        帧对齐无碍——create 同理，见 e2e want=2 取双帧）。 }
      if not UdsTransact(Conn, '',
        ClientBreakpointSet('uds-1', ASessionId, ABpId, ATool, AInput,
          False, True), Resp) then
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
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

function UdsBreakpointClearPrimed(const ASockPath, AToken, ASessionId,
  ABpId: string): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := UdsDial(ASockPath, kUdsReadTimeoutMs);
  if Conn = nil then
    Exit;
  Result.Reached := True;
  try
    try
      if not UdsTransact(Conn, AToken,
        ClientSessionLoad('uds-load', ASessionId), Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
        Exit;
      end;
      UdsFillResult(Resp, Result);
      if not Result.Ok then
        Exit;
      if not UdsTransact(Conn, '',
        ClientBreakpointClear('uds-1', ASessionId, ABpId), Resp) then
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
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
        Result.ErrorMessage := 'sessionId is required';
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
        Result.ErrorMessage := 'sessionId is required';
        Exit;
      end;
      if not UdsTransact(Conn, AToken,
        ClientSessionLoad('uds-load', SessId), Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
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
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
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

function UdsAnalyzeTurn(const ASockPath, AToken, ASessionId, AText: string): TUdsRpcResult;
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
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
        Exit;
      end;
      UdsFillResult(Resp, Result);
      if not Result.Ok then
        Exit;
      { 二阶段：turn/run（同连接，会话条目可见；token 已鉴权，不再重发）。 }
      if not UdsTransact(Conn, '', ClientTurnRun('uds-1', ASessionId, AText), Resp) then
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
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

end.
