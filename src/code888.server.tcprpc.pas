{ M14-L5-② T-X2：CLI→daemon TCP JSON-RPC 通道（传输件，生产级跨主机短命令）。

  薄拨号：`TcpConnect(host,port)` → 非阻塞询读收发（`TryRead/TryWrite`
  纯询，不翻转连接阻塞态——阻塞态即对端 reactor 摘除语义，不得由客户端
  改写）→ 帧分类复用 `server.rpc` 单源（`TryReadFrame/DecodeJsonRpcMessage`，
  不复制帧语义；请求串复用 `server.client`；结果分类复用 `UdsFillResult`）。
  对照 codex（远端显式、失败 fail-closed）与本单元 UDS 兄长语义：
  - Reached=False：拨号失败/不可达 → 调用方显式报错（跨机远端禁止静默
    回退本地，否则把远端真相吞成 advantageous 本地假象；与 UDS 缺席回退
    本地不同，TCP 显式远端永不回退）。
  - Reached=True：已连上；Ok=False 即硬错（远端 error/坏帧/读写超时），
    调用方报错退出。
  底座仅 nextpas.core.net(.intf/.sync owner)/errors/time/sync(.intf)/
  text.conv（与 udsrpc 同族，无新增门面；`TcpConnect` owner 为 `net.sync`）。
}
unit code888.server.tcprpc;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.server.udsrpc;

{ 通用调用：拨 TCP → 按需 auth → 发 AReqJson → 收终态响应。
  不可达即 Reached=False（不记错、不抛）；连上后无响应即硬错。
  AReadTimeoutMs 为读写轮询预算（毫秒，<=0 即 15s 缺省；读写双向同预算）。 }
function TcpRpcCallWithTimeout(const AHost: string; APort: UInt16;
  const AToken, AReqJson: string; AReadTimeoutMs: LongInt): TUdsRpcResult;
function TcpRpcCall(const AHost: string; APort: UInt16;
  const AToken, AReqJson: string): TUdsRpcResult;

{ state/get 列表形 + control/status 快照形（与 UDS 两形同语义；id 固定
  'tcp-1'，auth 帧固定 'tcp-auth'，同连接顺序消费）。 }
function TcpStateList(const AHost: string; APort: UInt16;
  const AToken: string): TUdsRpcResult;
function TcpControlStatus(const AHost: string; APort: UInt16;
  const AToken: string): TUdsRpcResult;
{ state/get 单快照形（ResultJson 即快照 Doc 原文；未知会话由 daemon 判
  -32602，调用方按文案映射退出码，与 UDS 同口径）。 }
function TcpStateSnapshot(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
{ P2-30 TUI 跟随 TCP 臂类型化通道（与 UdsBreakpointList/UdsJobsList/
  UdsBreakpointSetPrimed/UdsBreakpointClearPrimed 一一对称，唯传输为 TCP；
  内部经 TcpSessionPrimeAndCall 同连接 auth → load → 主请求组装；
  load miss 即真缺席，坏 params 不送（params 经 UDS `UdsFollowParams`
  单源构造，缺席键不送，名键语义与 UDS 同形；P2-34 起本单元零直构）；
  decide/approve 系在飞语义
  无 TCP 通道（禁预载，见 P2-28）。
  E-T3 禁预载注记成文（docs-only，行为零改）：无 TCP 通道调用方不组装
  约定（本组不新增 decide/approve 臂，不新增拒码门测，零新增腿）。
  E-T3 抬走清单（docs-only）：dial 可抬走 / link 随行 / tcprpc 留仓三分
  （本单元留仓不随出站走；P0-2 冻结不变）。 }
{ R-B42：always 驾驶舱 TCP 臂（与 UDS 两客户端同形：list 回
  `{"grants":[...]}`、clear 回 `{"removed":n}`；同预载组）。 }
function TcpPermissionAlwaysList(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
function TcpPermissionAlwaysClear(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string; AIndex: Integer): TUdsRpcResult;
function TcpJobsList(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
function TcpBreakpointList(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
function TcpBreakpointSetPrimed(const AHost: string; APort: UInt16;
  const AToken, ASessionId, ABpId, ATool, AInput: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): TUdsRpcResult;
function TcpBreakpointClearPrimed(const AHost: string; APort: UInt16;
  const AToken, ASessionId, ABpId: string): TUdsRpcResult;
{ P2-38 跟随取消 TCP 臂（与 `UdsTurnCancelPrimed` 一一对称，唯传输为 TCP；
  内部经 TcpSessionPrimeAndCall 同连接 auth → load → turn/cancel；
  params 经 UDS `UdsFollowParams` 读形单源；cancel 系幂等广播可预载
  （与 decide/approve 仲裁语义不同，不禁；E-T3 幂等广播例外成文，行为零改）。
  E-T3 抬走清单：tcprpc 留仓（docs-only）。 }
function TcpTurnCancelPrimed(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
{ P2-29 TCP 预载直调组（与 UdsSessionPrimeAndCall 同形，唯传输为 TCP：
  同拨号同连接 auth → load → 主请求三帧；load miss 即真缺席直接回错
  不发主请求；坏 params 即 -32602 不遮缺参错；decide/approve 系在飞
  语义禁预载，调用方不组装（E-T3 成文：无 TCP 通道调用方不组装约定；
  TcpTurnCancelPrimed 可预载系幂等广播例外 tcprpc.pas:62-63；
  不新增拒码门测，零新增腿，行为零改））。ResultJson 即末帧原文。 }
function TcpSessionPrimeAndCall(const AHost: string; APort: UInt16;
  const AToken, AMethod, AParamsJson: string): TUdsRpcResult;
{ P2-29 纯面（单测直测）：请求文取期望终态 id（有 id 即该 id，
  无 id/坏帧即 'tcp-1' 缺省；TcpTransact 收端认此 id，
  P2-28 前硬编码 'tcp-1' 致 bp-1 主请求永等不到终态）。 }
function TcpExpectedIdOf(const AReqJson: string): string;
{ P2-30 跟随 params 内点（P2-34 起薄转发 UDS `UdsFollowParams` 单源；
  缺席键不送；纯面可单测等值；P2-45 六参同形跟进）。 }
function TcpFollowParams(const ASession, ABpId, ATool, AInput: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): string;

implementation

uses
  nextpas.core.errors,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.net.sync,
  nextpas.core.text.conv,
  nextpas.core.time,
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.server.rpc,
  code888.server.client;

const
  kTcpReadTimeoutMs = 15000;
  kTcpReadChunk = 4096;
  kTcpPollSliceMs = 5;
  { 询读总预算（5ms 切片 × 3000 = 15s，与读限时同量级；耗尽即硬错，
    不无限阻塞——短命令 fail-fast）。 }
  kTcpReadBudget = 3000;
  { 写预算（与读同量级；对端只连不读时写侧 WouldBlock 永真，无预算即
    短命令 fail-fast 破功——耗尽按对端失活记硬错，与读超时同口径）。 }
  kTcpWriteBudget = 3000;

{ 内点：拨号（nil = 空 host/0 端口/拒连；连接保持出厂阻塞态，
  本单元只用 TryRead/TryWrite 纯询，不翻转——阻塞态翻转即对端 reactor
  摘除语义，客户端无权改写）。 }
function TcpDial(const AHost: string; APort: UInt16): ITcpStream;
begin
  Result := nil;
  if (Trim(AHost) = '') or (APort = 0) then
    Exit;
  try
    Result := TcpConnect(Trim(AHost), APort);
  except
    on E: Exception do
      Result := nil;
  end;
end;

{ 内点：非阻塞询读单片（tsiorOk 即 AGot 字节；tsiorWouldBlock/零字节即
  本轮无数据，真；tsiorClosed/tsiorTimeout/异常即 False）。 }
function TcpTryRead(AConn: ITcpStream; var ABuf; ACount: SizeUInt;
  out AGot: SizeUInt): Boolean;
var
  LRt: ITcpStreamRuntime;
  R: TTcpStreamIOResult;
begin
  Result := False;
  AGot := 0;
  LRt := nil;
  try
    AConn.QueryInterface(ITcpStreamRuntime, LRt);
  except
    Exit;
  end;
  if LRt = nil then
    Exit;
  try
    R := LRt.TryRead(ABuf, ACount, AGot);
  except
    Exit(False);
  end;
  case R of
    tsiorOk:
      Result := True;
    tsiorWouldBlock:
      begin
        AGot := 0;
        Result := True;
      end;
  else
    Result := False;
  end;
end;

{ 内点：非阻塞询写单片（tsiorOk 即 AWrote 字节；WouldBlock 即零进展真；
  Closed/Timeout/异常即 False）。 }
function TcpTryWrite(AConn: ITcpStream; const ABuf; ACount: SizeUInt;
  out AWrote: SizeUInt): Boolean;
var
  LRt: ITcpStreamRuntime;
  R: TTcpStreamIOResult;
begin
  Result := False;
  AWrote := 0;
  LRt := nil;
  try
    AConn.QueryInterface(ITcpStreamRuntime, LRt);
  except
    Exit;
  end;
  if LRt = nil then
    Exit;
  try
    R := LRt.TryWrite(ABuf, ACount, AWrote);
  except
    Exit(False);
  end;
  case R of
    tsiorOk:
      Result := True;
    tsiorWouldBlock:
      begin
        AWrote := 0;
        Result := True;
      end;
  else
    Result := False;
  end;
end;

{ 内点：询写全量帧（零进展睡眠一切片；预算耗尽即对端失活，抛由调用方
  记硬错——与读预算同口径，无界写即短命令 fail-fast 破功）。 }
procedure TcpWriteAll(AConn: ITcpStream; const AFrame: string);
var
  Sent, N: SizeUInt;
  Budget: Integer;
begin
  Sent := 0;
  Budget := kTcpWriteBudget;
  while Sent < SizeUInt(Length(AFrame)) do
  begin
    if not TcpTryWrite(AConn, AFrame[1 + Sent],
      SizeUInt(Length(AFrame)) - Sent, N) then
      raise ENetworkError.Create('tcp write failed (peer closed)');
    if N = 0 then
    begin
      if Budget <= 0 then
        raise ENetworkError.Create('tcp write timeout (peer not draining)');
      Dec(Budget);
      TSleep.ForDuration(TDuration.FromMilliseconds(kTcpPollSliceMs));
      Continue;
    end;
    Inc(Sent, N);
  end;
end;

{ 内点：询读收终态（TryRead 纯询 + 短切片轮询；按请求 id 认终态——
  create 等调用可先收到事件通知帧（id 为字符串），取首终态帧即吃错帧，
  须认 id；EOF/致命帧/预算耗尽返 False）。ABudget 为轮询上限（调用方按
  读限时折算，<=0 即用缺省读预算）。 }
function TcpRecvResponse(AConn: ITcpStream; const AReqId: string;
  out APayload: string; ABudget: Integer): Boolean;
var
  Buf: string;
  Pos: Integer;
  Payload: string;
  Fatal: Boolean;
  D: TJsonRpcDecodeResult;
  N: SizeUInt;
  Rem: Integer;
  Budget: Integer;
begin
  Result := False;
  APayload := '';
  Buf := '';
  Pos := 1;
  if ABudget > 0 then
    Budget := ABudget
  else
    Budget := kTcpReadBudget;
  repeat
    if TryReadFrame(Buf, Pos, Payload, Fatal) then
    begin
      D := DecodeJsonRpcMessage(Payload);
      if D.Ok and (D.Msg.Kind in [rkResult, rkError]) and
        (D.Msg.IdStr = AReqId) then
      begin
        APayload := Payload;
        Exit(True);
      end;
      Continue;
    end;
    if Fatal then
      Exit(False);
    if Budget <= 0 then
      Exit(False);
    Dec(Budget);
    Buf := Copy(Buf, Pos, Length(Buf) - Pos + 1);
    Pos := 1;
    Rem := Length(Buf);
    SetLength(Buf, Rem + kTcpReadChunk);
    if not TcpTryRead(AConn, Buf[Rem + 1], kTcpReadChunk, N) then
      Exit(False);
    if N = 0 then
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(kTcpPollSliceMs));
      SetLength(Buf, Rem);
      Continue;
    end;
    SetLength(Buf, Rem + N);
  until False;
end;

{ P2-29 纯面实现（见上注）。 }
function TcpExpectedIdOf(const AReqJson: string): string;
var
  D: TJsonRpcDecodeResult;
begin
  Result := 'tcp-1';
  D := DecodeJsonRpcMessage(AReqJson);
  if D.Ok and D.Msg.HasId then
    Result := D.Msg.IdStr;
end;

{ 内点：按需 auth + 发请求收终态（与 UdsTransact 同语义，唯读写原语不同；
  auth 恒 'tcp-auth'，主请求认 TcpExpectedIdOf（P2-29 前硬编码 'tcp-1'）；
  auth 错即停保帧对齐）。AReadBudgetMs<=0 即缺省读预算。 }
function TcpTransact(AConn: ITcpStream; const AToken, AReqJson: string;
  out AResp: string; AReadBudgetMs: LongInt): Boolean;
var
  LToken, Discard: string;
  DAuth: TJsonRpcDecodeResult;
  Budget: Integer;
begin
  Result := False;
  AResp := '';
  if AReadBudgetMs > 0 then
    Budget := AReadBudgetMs div kTcpPollSliceMs
  else
    Budget := kTcpReadBudget;
  if Budget <= 0 then
    Budget := 1;
  LToken := Trim(AToken);
  if LToken <> '' then
  begin
    TcpWriteAll(AConn, FramePayload(ClientAuth('tcp-auth', LToken)));
    if not TcpRecvResponse(AConn, 'tcp-auth', Discard, Budget) then
      Exit;
    DAuth := DecodeJsonRpcMessage(Discard);
    if DAuth.Ok and (DAuth.Msg.Kind = rkError) then
    begin
      AResp := Discard;
      Exit(True);
    end;
  end;
  TcpWriteAll(AConn, FramePayload(AReqJson));
  if not TcpRecvResponse(AConn, TcpExpectedIdOf(AReqJson), AResp, Budget) then
    Exit;
  Result := True;
end;

{ 内点：连接 finally 关（nil 安全）。 }
procedure TcpClose(AConn: ITcpStream);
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

function TcpRpcCallWithTimeout(const AHost: string; APort: UInt16;
  const AToken, AReqJson: string; AReadTimeoutMs: LongInt): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := TcpDial(AHost, APort);
  if Conn = nil then
    Exit; { 拒连/不可达 → 显式不可达（调用方报错，不回退本地） }
  Result.Reached := True;
  try
    try
      if not TcpTransact(Conn, AToken, AReqJson, Resp, AReadTimeoutMs) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := TCP_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
    except
      on E: Exception do
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'tcp: ' + E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    TcpClose(Conn);
  end;
end;

function TcpRpcCall(const AHost: string; APort: UInt16;
  const AToken, AReqJson: string): TUdsRpcResult;
begin
  Result := TcpRpcCallWithTimeout(AHost, APort, AToken, AReqJson,
    kTcpReadTimeoutMs);
end;

function TcpStateList(const AHost: string; APort: UInt16;
  const AToken: string): TUdsRpcResult;
begin
  Result := TcpRpcCall(AHost, APort, AToken, ClientStateList('tcp-1'));
end;

function TcpControlStatus(const AHost: string; APort: UInt16;
  const AToken: string): TUdsRpcResult;
begin
  Result := TcpRpcCall(AHost, APort, AToken, ClientControlStatus('tcp-1'));
end;

function TcpStateSnapshot(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := TcpRpcCall(AHost, APort, AToken,
    ClientStateGet('tcp-1', ASessionId));
end;

{ P2-30 TCP 跟随通道 params 内点（P2-34 薄转发单源：经 UDS
  `UdsFollowParams` 同源构造，缺席键不送，名键语义不变；
  与 CLI BpParamsJson 同形；P2-45 六参同形跟进，缺省不送零行为变）。 }
function TcpFollowParams(const ASession, ABpId, ATool, AInput: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): string;
begin
  Result := UdsFollowParams(ASession, ABpId, ATool, AInput, AWithEnabled,
    AEnabled);
end;

function TcpPermissionAlwaysList(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/permission/always/list', UdsFollowParams(ASessionId, '', '', ''));
end;

function TcpPermissionAlwaysClear(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string; AIndex: Integer): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/permission/always/clear',
    UdsPermissionClearParams(ASessionId, AIndex));
end;

function TcpJobsList(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/jobs/list', UdsFollowParams(ASessionId, '', '', ''));
end;

function TcpBreakpointList(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/breakpoint/list', UdsFollowParams(ASessionId, '', '', ''));
end;

function TcpBreakpointSetPrimed(const AHost: string; APort: UInt16;
  const AToken, ASessionId, ABpId, ATool, AInput: string;
  AWithEnabled: Boolean = False; AEnabled: Boolean = True): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/breakpoint/set',
    UdsFollowParams(ASessionId, ABpId, ATool, AInput, AWithEnabled,
    AEnabled));
end;

function TcpBreakpointClearPrimed(const AHost: string; APort: UInt16;
  const AToken, ASessionId, ABpId: string): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/breakpoint/clear',
    UdsFollowParams(ASessionId, ABpId, '', ''));
end;

{ P2-38 跟随取消 TCP 臂实现（见上注；ResultJson 即末帧 null 原文）。 }
function TcpTurnCancelPrimed(const AHost: string; APort: UInt16;
  const AToken, ASessionId: string): TUdsRpcResult;
begin
  Result := TcpSessionPrimeAndCall(AHost, APort, AToken,
    'code888/turn/cancel', UdsFollowParams(ASessionId, '', '', ''));
end;

{ P2-29 TCP 预载直调组实现（见上注；与 UdsSessionPrimeAndCall 同形：
  主请求帧调用方组装原文直发；load 帧 id 固定 'tcp-load'，
  主请求 id 调用方给（'bp-1' 等）；load miss 即回该错，主请求不发；
  同拨号同连接三帧：auth → load → 主请求）。 }
function TcpSessionPrimeAndCall(const AHost: string; APort: UInt16;
  const AToken, AMethod, AParamsJson: string): TUdsRpcResult;
var
  Conn: ITcpStream;
  Resp, MainReq: string;
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  SessId: string;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  Conn := TcpDial(AHost, APort);
  if Conn = nil then
    Exit;
  Result.Reached := True;
  try
    try
      { 会话提取（params 文取 sessionId；坏形即缺参错，不拨 load——
        预载永不遮缺参错，由本组直接回 -32602 同形，与 UDS 组同口径）。 }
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
      if not TcpTransact(Conn, AToken,
        ClientSessionLoad('tcp-load', SessId), Resp, kTcpReadTimeoutMs) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := TCP_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
      if not Result.Ok then
        Exit;
      MainReq := '{"jsonrpc":"2.0","id":"bp-1","method":"' + AMethod +
        '","params":' + AParamsJson + '}';
      if not TcpTransact(Conn, '', MainReq, Resp, kTcpReadTimeoutMs) then
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := TCP_NO_RESPONSE_TEXT;
        Exit;
      end;
      UdsFillResult(Resp, Result);
    except
      on E: Exception do
      begin
        Result.Ok := False;
        Result.ResultJson := '';
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'tcp: ' + E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    TcpClose(Conn);
  end;
end;

end.
