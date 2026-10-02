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
  - 鉴权失败不直接判死：无 token 的 daemon 对 auth 回 -32001，但后继
    主请求仍可通；是否硬错只由主请求终态决定（token 陈旧 + 有 token
    daemon → 主请求同样 -32001 → 硬错，正确）。
  底座仅 nextpas.core.net(.intf/.sync owner)/errors/time/fs/text.conv。
}
unit code888.server.udsrpc;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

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

implementation

uses
  nextpas.core.errors,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.net.sync,
  nextpas.core.text.conv,
  nextpas.core.time,
  nextpas.core.fs,
  code888.server.rpc,
  code888.server.client;

const
  kUdsReadTimeoutMs = 15000;
  kUdsWriteTimeoutMs = 15000;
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

function UdsRpcCall(const ASockPath, AToken, AReqJson: string): TUdsRpcResult;
var
  Conn: ITcpStream;
  LToken, Resp: string;
  Ans: TClientAnswer;
begin
  Result := Default(TUdsRpcResult);
  Result.Reached := False;
  if Trim(ASockPath) = '' then
    Exit;
  Conn := nil;
  try
    Conn := UnixConnect(ASockPath);
  except
    on E: Exception do
      Exit; { 缺席/拒连 → 回退本地（不记错、不抛） }
  end;
  Result.Reached := True;
  try
    try
      { 读/写双限时 best-effort：不支持的流实现忽略，调用照常继续 }
      try
        Conn.SetReadDeadline(TDeadline.After(
          TDuration.FromMilliseconds(kUdsReadTimeoutMs)));
      except
        on E: Exception do
          ;
      end;
      try
        Conn.SetWriteDeadline(TDeadline.After(
          TDuration.FromMilliseconds(kUdsWriteTimeoutMs)));
      except
        on E: Exception do
          ;
      end;
      LToken := Trim(AToken);
      if LToken <> '' then
      begin
        UdsWriteAll(Conn, FramePayload(ClientAuth('uds-auth', LToken)));
        { auth 响应只消费不判定（见单元头：无 token daemon 回 -32001
          仍放行主请求；判定归主请求终态） }
        UdsRecvResponse(Conn, Resp);
      end;
      UdsWriteAll(Conn, FramePayload(AReqJson));
      if not UdsRecvResponse(Conn, Resp) then
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: no response (peer closed or timeout)';
        Exit;
      end;
      Ans := ClientClassify(Resp);
      case Ans.Kind of
        cakResult:
          begin
            Result.Ok := True;
            Result.ResultJson := Ans.ResultJson;
          end;
        cakError:
          begin
            Result.Ok := False;
            Result.ErrorCode := Ans.ErrorCode;
            Result.ErrorMessage := Ans.ErrorMessage;
          end;
      else
        begin
          Result.Ok := False;
          Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
          Result.ErrorMessage := 'uds: bad frame';
        end;
      end;
    except
      on E: Exception do
      begin
        Result.Ok := False;
        Result.ErrorCode := JSONRPC_INTERNAL_ERROR;
        Result.ErrorMessage := 'uds: ' + E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    if Conn <> nil then
      try
        Conn.Close;
      except
        on E: Exception do
          ;
      end;
  end;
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

function UdsPermissionRules(const ASockPath, AToken: string): TUdsRpcResult;
begin
  Result := UdsRpcCall(ASockPath, AToken, ClientPermissionRules('uds-1'));
end;

end.
