{ code888.server.rpc — JSON-RPC 2.0 消息层（M12 S1）
 *
 * 纯函数消息编解码 + LSP Content-Length 帧（D24 stdio 必达路径地基）。
 * 零 IO：不做传输、不做 session 池（S2+）。
 * 严格校验拒绝 → -32600 invalid request。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.rpc;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.version;

type
  { 消息种类：request / notification / result / error }
  TJsonRpcMsgKind = (rkRequest, rkNotification, rkResult, rkError);

  { JSON-RPC 错误对象 }
  TJsonRpcError = record
    Code: Integer;
    Message: string;
    Data: string;   { 原始 JSON；空 = 无 data }
  end;

  { 消息模型：params/result/data 均以原始 JSON 字符串承载（所有权清晰，
    handler 层再按需解析）；id 支持 string 或 int（规范仅二者） }
  TJsonRpcMessage = record
    Kind: TJsonRpcMsgKind;
    HasId: Boolean;
    { P8d: Decode 产物若带 params，则持解析后的文档，handler/Encode 直接复用，
      消除「decode 解析 → stringify → 再解析」的双解析。字符串字段保留供
      测试断言/EO 原始回传；Doc 保证其合法性。 }
    ParamsDoc: IJsonDocument;
    IdIsInt: Boolean;
    IdStr: string;
    IdInt: Int64;
    Method: string;    { request / notification }
    Params: string;    { request / notification；空 = 无 params }
    Result: string;    { result }
    Error: TJsonRpcError;
  end;

  TJsonRpcDecodeResult = record
    Ok: Boolean;
    Msg: TJsonRpcMessage;
    ErrorCode: Integer;      { 0 = ok；否则 JSON-RPC 错误码 }
    ErrorMessage: string;
  end;

{ 规范错误码 }
const
  JSONRPC_PARSE_ERROR      = -32700;
  JSONRPC_INVALID_REQUEST  = -32600;
  JSONRPC_METHOD_NOT_FOUND = -32601;
  JSONRPC_INVALID_PARAMS   = -32602;
  JSONRPC_INTERNAL_ERROR   = -32603;

{ R821 JSON-RPC 版本文面单源（编码 B.Str + 解码校验 + 错误文面三腿同词；
  改词须三改；叶常量唯一文本环，门测同词钉住）。 }
const
  JSONRPC_VERSION = '2.0';

{ R822 缺 sessionId 拒收文面单源（TCP/UDS 两通道预取腿 + agent 别名 +
  门测同词；改词须改一处；叶常量唯一文本环）。 }
const
  SESSION_ID_REQUIRED_TEXT = 'sessionId is required';

{ R829 无响应文面单源（tcprpc 3 腿 + udsrpc 5 腿同词消费：两通道
  RpcCallWithTimeout / Prefetch 预取腿 / AnalyzeTurn 腿；改词须改一处；
  叶常量唯一文本环，门测同词双钉 + 真 listener 逐腿真路）。 }
const
  TCP_NO_RESPONSE_TEXT = 'tcp: no response (peer closed or timeout)';
  UDS_NO_RESPONSE_TEXT = 'uds: no response (peer closed or timeout)';

{ C10 turn shed（D37 scTurn 满/超时）：-320xx 服务器扩展段（-32001 鉴权前例；
  S13 记 codex exec-server 用 -32010 拒活跃连接——本码另取 -32002，不照抄）。
  data 恒带过载帧（码 `code888.server.relay.kRelayShedCode`，源 local-d37；
  形见 `RelayShedData` 单源；grok -32016 tool_busy 同形，码值自立）。schema errorCodes 同步登记，门测钉住顺序。 }
  JSONRPC_SERVER_BUSY      = -32002;

{ 帧头上限（防御性；8 MiB） }
const
  RPC_MAX_FRAME_HEADER = CODE888_RPC_MAX_FRAME_HEADER;

{ 解码失败回包时「尽力回传 id」的载荷上限（超过即回 null）：id 是锦上添花，
  不值得为它对大帧做第二次解析（实测 8MB 单次解析 ~0.85s；JSON-RPC 2.0
  允许 parse error / invalid request 回 id:null）。 }
const
  DECODE_ERROR_ID_MAX_PAYLOAD = 64 * 1024;

function MakeJsonRpcRequest(const AId, AMethod, AParams: string): TJsonRpcMessage;
function MakeJsonRpcNotification(const AMethod, AParams: string): TJsonRpcMessage;
function MakeJsonRpcResult(const AId, AResult: string): TJsonRpcMessage;
function MakeJsonRpcError(const AId: string; ACode: Integer;
  const AMessage, AData: string): TJsonRpcMessage;

{ 解码失败的标准错误响应（单源）：JSON-RPC 2.0 §5 规定 parse error /
  invalid request 必须回响应且 id 为 null；原消息若能解出 string/int id
  则尽力回传（int 保持 int，不降级字符串）。stdio 循环、HTTP /rpc、
  reactor daemon 三路共用，杜绝「同一坏帧在不同传输上有回包/静默丢弃
  两种语义」（R904 实测：daemon 曾静默丢弃，客户端只能等超时）。 }
function MakeDecodeErrorResponse(const APayload: string;
  const ADecode: TJsonRpcDecodeResult): TJsonRpcMessage;

{ 编码：消息 → 紧凑 JSON 文本 }
function EncodeJsonRpcMessage(const AMsg: TJsonRpcMessage): string;

{ 解码：JSON 文本 → 消息；严格校验，失败 → ErrorCode = JSONRPC_INVALID_REQUEST }
function DecodeJsonRpcMessage(const AJson: string): TJsonRpcDecodeResult;

{ 帧：payload → "Content-Length: N\r\n\r\n" + payload }
function FramePayload(const APayload: string): string;

{ 增量读帧：从 ABuffer 的 APos 起解析一帧。
  - 成功：返回 True，APayload 拿到 body，APos 推进过整帧
  - 数据不足：返回 False，AFatal = False（等更多数据）
  - 坏帧/超长：返回 False，AFatal = True（连接级错误，无法恢复）
  多余头字段（Content-Type 等）忽略；Content-Length 必选。 }
function TryReadFrame(const ABuffer: string; var APos: Integer;
  out APayload: string; out AFatal: Boolean): Boolean;

implementation

function MakeJsonRpcRequest(const AId, AMethod, AParams: string): TJsonRpcMessage;
begin
  Result := Default(TJsonRpcMessage);
  Result.Kind := rkRequest;
  Result.HasId := True;
  Result.IdStr := AId;
  Result.Method := AMethod;
  Result.Params := AParams;
end;

function MakeJsonRpcNotification(const AMethod, AParams: string): TJsonRpcMessage;
begin
  Result := Default(TJsonRpcMessage);
  Result.Kind := rkNotification;
  Result.Method := AMethod;
  Result.Params := AParams;
end;

function MakeJsonRpcResult(const AId, AResult: string): TJsonRpcMessage;
begin
  Result := Default(TJsonRpcMessage);
  Result.Kind := rkResult;
  Result.HasId := True;
  Result.IdStr := AId;
  Result.Result := AResult;
end;

function MakeJsonRpcError(const AId: string; ACode: Integer;
  const AMessage, AData: string): TJsonRpcMessage;
begin
  Result := Default(TJsonRpcMessage);
  Result.Kind := rkError;
  Result.HasId := AId <> '';
  Result.IdStr := AId;
  Result.Error.Code := ACode;
  Result.Error.Message := AMessage;
  Result.Error.Data := AData;
end;

function MakeDecodeErrorResponse(const APayload: string;
  const ADecode: TJsonRpcDecodeResult): TJsonRpcMessage;
var
  Doc: IJsonDocument;
  Root, IdV: TJsonValue;
begin
  Result := MakeJsonRpcError('', ADecode.ErrorCode, ADecode.ErrorMessage, '');
  { 两处不做第二次解析：
    ① parse error（-32700）：JsonParse 本身已失败——没有可信 id，失败文档的
       Root 视图还会指向上一次解析的残留（见下）；
    ② 超大帧（>64 KiB）：id 回传是尽力而为，规范允许回 null，不值得为它把
       8MB 坏帧的解析成本翻倍（实测单次 ~0.85s）。
    **HasError 守卫仍保留**：调用方可能传入与 APayload 不匹配的 ADecode；
    失败文档的 Root 视图不可信——直接 ObjectGet 会读到上一次成功解析的 id
    （R904 门测实测读到 '7'），把错误响应的 id 张冠李戴。 }
  if (ADecode.ErrorCode = JSONRPC_PARSE_ERROR) or
    (Length(APayload) > DECODE_ERROR_ID_MAX_PAYLOAD) then
    Exit;
  Doc := JsonParse(APayload);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  IdV := Root.ObjectGet('id');
  if not IdV.IsValid or IdV.IsNull then
    Exit;
  if IdV.Kind = jnkString then
  begin
    Result.HasId := True;
    Result.IdStr := IdV.AsStr.ToString;
  end
  else if IdV.Kind = jnkInt then
  begin
    Result.HasId := True;
    Result.IdIsInt := True;
    Result.IdInt := IdV.AsInt;
  end;
end;

{ ── 编码 ────────────────────────────────────────────────────────────────── }

{ 校验原始 JSON 片段有效性（空 = 省略） }
function RawJsonValid(const ARaw: string): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  if ARaw = '' then
    Exit(False);
  { 持有 Doc 到函数结束——TJsonValue 是借视图，临时接口悬垂 }
  Doc := JsonParse(ARaw);
  if Doc.HasError then
    Exit(False);
  V := Doc.Root;
  Result := V.IsValid;
end;

function EncodeJsonRpcMessage(const AMsg: TJsonRpcMessage): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('jsonrpc');
  B.Str(JSONRPC_VERSION);
  case AMsg.Kind of
    rkRequest, rkNotification:
      begin
        if AMsg.Kind = rkRequest then
        begin
          B.Key('id');
          if AMsg.IdIsInt then
            B.Int(AMsg.IdInt)
          else
            B.Str(AMsg.IdStr);
        end;
        B.Key('method');
        B.Str(AMsg.Method);
        { P8d: 解码路径已带文档——直接用 Root 判定（零重建）；
          手工构造（ParamsDoc=nil）走 RawJsonValid 兜底 }
        if (AMsg.ParamsDoc <> nil)
          or RawJsonValid(AMsg.Params) then
        begin
          B.Key('params');
          B.RawJson(AMsg.Params);
        end;
      end;
    rkResult:
      begin
        B.Key('id');
        if AMsg.IdIsInt then
          B.Int(AMsg.IdInt)
        else
          B.Str(AMsg.IdStr);
        B.Key('result');
        if RawJsonValid(AMsg.Result) then
          B.RawJson(AMsg.Result)
        else
          B.Null;
      end;
    rkError:
      begin
        B.Key('id');
        if AMsg.HasId then
        begin
          if AMsg.IdIsInt then
            B.Int(AMsg.IdInt)
          else
            B.Str(AMsg.IdStr);
        end
        else
          B.Null;
        B.Key('error');
        B.BeginObject;
        B.Key('code');
        B.Int(AMsg.Error.Code);
        B.Key('message');
        B.Str(AMsg.Error.Message);
        if RawJsonValid(AMsg.Error.Data) then
        begin
          B.Key('data');
          B.RawJson(AMsg.Error.Data);
        end;
        B.EndObject;
      end;
  end;
  B.EndObject;
  Result := B.ToString;
end;

{ ── 解码 ────────────────────────────────────────────────────────────────── }

function FailDecode(const ACode: Integer; const AMessage: string;
  out AResult: TJsonRpcDecodeResult): TJsonRpcDecodeResult;
begin
  AResult := Default(TJsonRpcDecodeResult);
  AResult.Ok := False;
  AResult.ErrorCode := ACode;
  AResult.ErrorMessage := AMessage;
  Result := AResult;
end;

function DecodeJsonRpcMessage(const AJson: string): TJsonRpcDecodeResult;
var
  Doc: IJsonDocument;
  Root, V, IdV, ErrV, CodeV, MsgV, DataV, MethodV: TJsonValue;
begin
  Result := Default(TJsonRpcDecodeResult);
  { P8d: 持有解析文档到函数结束——TJsonValue 是借视图，直接
    JsonParse(AJson).Root 会让临时接口在语句结束即释放（悬垂）。
    解析产物（ParamsDoc）随消息传出，handler/Encode 复用，免二次解析。 }
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit(FailDecode(JSONRPC_PARSE_ERROR, 'invalid JSON', Result));
  Root := Doc.Root;
  if not Root.IsObject then
    Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'root must be an object', Result));

  V := Root.ObjectGet('jsonrpc');
  if not V.IsValid or (V.Kind <> jnkString) or (V.AsStr.ToString <> JSONRPC_VERSION) then
    Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'jsonrpc must be "' + JSONRPC_VERSION + '"', Result));

  ErrV := Root.ObjectGet('error');
  if ErrV.IsValid then
  begin
    { error 消息：id 可空；必须有 code + message；不得有 result }
    if Root.ObjectGet('result').IsValid then
      Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'result and error both present', Result));
    if not ErrV.IsObject then
      Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'error must be an object', Result));
    CodeV := ErrV.ObjectGet('code');
    if not CodeV.IsValid or (CodeV.Kind <> jnkInt) then
      Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'error.code must be an integer', Result));
    MsgV := ErrV.ObjectGet('message');
    if not MsgV.IsValid or (MsgV.Kind <> jnkString) then
      Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'error.message must be a string', Result));
    DataV := ErrV.ObjectGet('data');
    Result.Ok := True;
    Result.Msg.Kind := rkError;
    IdV := Root.ObjectGet('id');
    if IdV.IsValid and not IdV.IsNull then
    begin
      if (IdV.Kind <> jnkString) and (IdV.Kind <> jnkInt) then
        Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'id must be string or int', Result));
      Result.Msg.HasId := True;
      Result.Msg.IdIsInt := IdV.Kind = jnkInt;
      Result.Msg.IdStr := IdV.AsStr.ToString;
      Result.Msg.IdInt := IdV.AsInt;
    end;
    Result.Msg.Error.Code := CodeV.AsInt;
    Result.Msg.Error.Message := MsgV.AsStr.ToString;
    if DataV.IsValid then
      Result.Msg.Error.Data := JsonStringify(DataV);
    Exit;
  end;

  MethodV := Root.ObjectGet('method');
  if MethodV.IsValid then
  begin
    { request / notification }
    if MethodV.Kind <> jnkString then
      Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'method must be a string', Result));
    Result.Msg.Method := MethodV.AsStr.ToString;
    IdV := Root.ObjectGet('id');
    if IdV.IsValid then
    begin
      if (IdV.Kind <> jnkString) and (IdV.Kind <> jnkInt) then
        Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'id must be string or int', Result));
      Result.Msg.Kind := rkRequest;
      Result.Msg.HasId := True;
      Result.Msg.IdIsInt := IdV.Kind = jnkInt;
      Result.Msg.IdStr := IdV.AsStr.ToString;
      Result.Msg.IdInt := IdV.AsInt;
    end
    else
      Result.Msg.Kind := rkNotification;
    V := Root.ObjectGet('params');
    if V.IsValid then
    begin
      Result.Msg.Params := JsonStringify(V);
      { P8d: 解析文档随消息传出，handler/Encode 复用，免二次解析 }
      Result.Msg.ParamsDoc := Doc;
    end;
    Result.Ok := True;
    Exit;
  end;

  { result 消息：必须有 id }
  IdV := Root.ObjectGet('id');
  if not IdV.IsValid then
    Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'response without id', Result));
  if (IdV.Kind <> jnkString) and (IdV.Kind <> jnkInt) then
    Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'id must be string or int', Result));
  Result.Msg.Kind := rkResult;
  Result.Msg.HasId := True;
  Result.Msg.IdIsInt := IdV.Kind = jnkInt;
  Result.Msg.IdStr := IdV.AsStr.ToString;
  Result.Msg.IdInt := IdV.AsInt;
  V := Root.ObjectGet('result');
  { R920：JSON-RPC 2.0 Response MUST 含 result 或 error。error/method 分流
    已在上方处理，走到这里必须有 result；旧代码 `if V.IsValid` 让
    {"jsonrpc":"2.0","id":1} 掉进 rkResult + 空结果（ClientClassify →
    cakResult），把畸形/被截断的响应帧谎报成成功。合法空结果是
    result:null（编码器 rkResult 的 B.Null 同形），不是「result 缺席」。 }
  if not V.IsValid then
    Exit(FailDecode(JSONRPC_INVALID_REQUEST, 'response without result', Result));
  Result.Msg.Result := JsonStringify(V);
  Result.Ok := True;
end;

{ ── 帧 ──────────────────────────────────────────────────────────────────── }

function FramePayload(const APayload: string): string;
begin
  Result := 'Content-Length: ' + IntToStr(Length(APayload)) + #13#10#13#10 + APayload;
end;

{ 从头中提取 Content-Length 值；失败 → AFatal（缺/非法/超长） }
function TryHeaderLength(const AHeader: string; out ALength: Integer): Boolean;
var
  I, J, K: Integer;
  Line, Key, Value: string;
begin
  Result := False;
  ALength := 0;
  I := 1;
  while I <= Length(AHeader) do
  begin
    J := I;
    while (J <= Length(AHeader)) and (AHeader[J] <> #13) and (AHeader[J] <> #10) do
      Inc(J);
    Line := Copy(AHeader, I, J - I);
    K := Pos(':', Line);
    if K > 0 then
    begin
      Key := LowerCase(Trim(Copy(Line, 1, K - 1)));
      Value := Trim(Copy(Line, K + 1, Length(Line) - K));
      if Key = 'content-length' then
      begin
        if (Value = '') or (Length(Value) > 9) then
          Exit(False);
        for K := 1 to Length(Value) do
          if (Value[K] < '0') or (Value[K] > '9') then
            Exit(False);
        ALength := StrToInt(Value);
        Exit(True);
      end;
    end;
    while (J <= Length(AHeader)) and ((AHeader[J] = #13) or (AHeader[J] = #10)) do
      Inc(J);
    I := J;
  end;
end;

function TryReadFrame(const ABuffer: string; var APos: Integer;
  out APayload: string; out AFatal: Boolean): Boolean;
var
  I, HeaderEnd, Len: Integer;
  Header: string;
begin
  Result := False;
  AFatal := False;
  APayload := '';
  I := APos;
  { 找头结束 "\r\n\r\n"（只认 CRLF；纯 LF 按数据不足等待，EOF 即丢弃，
    与 FramePayload 互为镜像）}
  HeaderEnd := 0;
  while I <= Length(ABuffer) - 3 do
  begin
    if (ABuffer[I] = #13) and (ABuffer[I + 1] = #10) and
       (ABuffer[I + 2] = #13) and (ABuffer[I + 3] = #10) then
    begin
      HeaderEnd := I;
      Break;
    end;
    Inc(I);
  end;
  if HeaderEnd = 0 then
  begin
    { 数据不足；但若缓冲已超上限 → 防御性致命 }
    if (Length(ABuffer) - APos + 1) > RPC_MAX_FRAME_HEADER then
      AFatal := True;
    Exit(False);
  end;
  Header := Copy(ABuffer, APos, HeaderEnd - APos);
  if not TryHeaderLength(Header, Len) then
  begin
    AFatal := True;
    Exit(False);
  end;
  if Len > RPC_MAX_FRAME_HEADER then
  begin
    AFatal := True;
    Exit(False);
  end;
  if (HeaderEnd + 4 - 1 + Len) > Length(ABuffer) then
    Exit(False);               { body 未到齐，等更多 }
  APayload := Copy(ABuffer, HeaderEnd + 4, Len);
  APos := HeaderEnd + 4 + Len;
  Result := True;
end;

end.
