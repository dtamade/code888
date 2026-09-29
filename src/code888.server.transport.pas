{ code888.server.transport — JSON-RPC stdio 传输与消息循环（M12 S2）
 *
 * 传输抽象：ReadFn/WriteFn 函数指针（测试注入内存、产品注入
 * platform_console_*）；RunJsonRpcLoop 零 LSP 语义，handler 全权。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.transport;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.sync,
  nextpas.core.sync.base,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.server.rpc;

type
  TJsonRpcReadFn = function(var ABuf; const ACount: SizeUInt): SizeUInt;
  TJsonRpcWriteFn = function(const ABuf; const ACount: SizeUInt): SizeUInt;

  TJsonRpcIo = record
    ReadFn: TJsonRpcReadFn;
    WriteFn: TJsonRpcWriteFn;
  end;

  { handler 全权：request/notification 都进来；设 AHasResponse 才写回；
    AStop = True 终止循环；ADeferred = True 表示异步处理（loop 不兜底 -32601）；
    AUserData 由 loop 透传（Pascal 无闭包） }
  TJsonRpcHandler = procedure(const AMsg: TJsonRpcMessage;
    var AResponse: TJsonRpcMessage; var AHasResponse: Boolean; var AStop: Boolean;
    var ADeferred: Boolean; const AUserData: Pointer);

procedure CopyJsonRpcId(const ASrc: TJsonRpcMessage; var ADst: TJsonRpcMessage);

function MakeJsonRpcIo(const AReadFn: TJsonRpcReadFn;
  const AWriteFn: TJsonRpcWriteFn): TJsonRpcIo;

{ H-I：读侧残帧计数（半包 EOF 与坏帧头各一桶；`ConnDeliveryStats` 同形，
  `Mutex` 守护快照。语义不动：`RunJsonRpcLoop` 的 `Break` 与丢弃行为本刀
  不改，只补桶。门测锚点）。 }
type
  TTransportReadStats = record
    TruncatedFrames: Int64; { 头到体半截逢 EOF（缓冲残留非空） }
    MalformedFrames: Int64; { TryReadFrame 判 AFatal（缺/非法/超长帧头） }
  end;

procedure OutStatTransportTruncated;
procedure OutStatTransportMalformed;
function TransportReadStats: TTransportReadStats;

{ H-J：循环内双 deadline（帧/idle 两层，无新线程无 timer，`GetTickCount64`
  ms 时钟经 `nextpas.core.time` facade。progress 记录由调用方持有、随
  `Buffer/FramePos` 原样回传；`AClock=nil` 即实钟。门测锚点）。 }
type
  TTransportClockFn = function: QWord;
  TTransportReadProgress = record
    Clock: TTransportClockFn; { nil = GetTickCount64 }
    FrameStartMs: QWord;      { 当前帧首字节到达时刻；0 = 尚未起算 }
    LastByteMs: QWord;        { 任一字节到达时刻；0 = 连接尚无字节 }
    FrameBytes: Int64;        { 当前帧已累积字节（含头） }
  end;

const
  { 帧 deadline：首字节到后完整帧未到即关环路（慢滴必到期；完整帧到才重装，
    碎字节不续命）。idle deadline：连接建立后任一字节未到即关环路（空连接
    占线程亦到期）。双层取严，单位 ms。 }
  kTransportFrameTimeoutMs = 30000;
  kTransportIdleTimeoutMs = 300000;

function TransportReadProgressInit(const AClock: TTransportClockFn): TTransportReadProgress;
function TransportReadFrameProgress(const AIo: TJsonRpcIo;
  var ABuffer: string; var AFramePos: Integer;
  var AProgress: TTransportReadProgress;
  out APayload: string; out AEOF: Boolean; out AFatal: Boolean): Boolean;
procedure RunJsonRpcLoopProgress(const AIo: TJsonRpcIo;
  const AHandler: TJsonRpcHandler; var AProgress: TTransportReadProgress;
  const AUserData: Pointer = nil);

{ 读一帧：成功 → True + Payload；EOF（无更多数据）→ False + AEOF；
  坏帧 → False + AFatal。ABuffer/AFramePos 为跨调用缓冲状态（调用方
  持有并原样回传；一帧可能吃掉多帧输入，剩余保留到下次）。 }
function TransportReadFrame(const AIo: TJsonRpcIo;
  var ABuffer: string; var AFramePos: Integer;
  out APayload: string; out AEOF: Boolean; out AFatal: Boolean): Boolean;

procedure TransportWriteFrame(const AIo: TJsonRpcIo; const APayload: string);

{ 消息循环：读帧 → decode → 分派；decode 失败回 -32700（尽力取 id）；
  handler 无响应且是 request → -32601；handler 抛错 → request 回 -32603
  （尽力带 id）/ notification 吞掉，循环继续（坏请求不断连接，锚 codex
  按请求回 internal_error）；坏帧/EOF/stop → 返回 }
procedure RunJsonRpcLoop(const AIo: TJsonRpcIo; const AHandler: TJsonRpcHandler;
  const AUserData: Pointer = nil);

implementation

{ H-I：读侧残帧计数实体（`conn.pas` 送达记账同形：懒建 `Mutex` + 快照读）。 }
var
  GTrMu: INativeMutex;
  GTrTruncated, GTrMalformed: Int64;

function TrMu: INativeMutex;
begin
  if GTrMu = nil then
    GTrMu := Mutex;
  Result := GTrMu;
end;

procedure OutStatTransportTruncated;
begin
  TrMu.Acquire;
  try
    Inc(GTrTruncated);
  finally
    TrMu.Release;
  end;
end;

procedure OutStatTransportMalformed;
begin
  TrMu.Acquire;
  try
    Inc(GTrMalformed);
  finally
    TrMu.Release;
  end;
end;

function TransportReadStats: TTransportReadStats;
begin
  TrMu.Acquire;
  try
    Result.TruncatedFrames := GTrTruncated;
    Result.MalformedFrames := GTrMalformed;
  finally
    TrMu.Release;
  end;
end;

{ H-J：progress 实体（调用方持有；`AClock=nil` 即实钟。`NowMs` 单点取时，
  两层共用同一次采样，零额外调用）。 }
function ProgressNowMs(const AProgress: TTransportReadProgress): QWord;
begin
  if Assigned(AProgress.Clock) then
    Result := AProgress.Clock()
  else
    Result := QWord(GetTickCount64);
end;

function SaturatedAddMs(const ABase, ADelta: QWord): QWord;
begin
  { hub-sdk `checked_add` 同形：溢出饱和到 High，避免回绕误判未到期。 }
  if ADelta >= High(QWord) - ABase then
    Result := High(QWord)
  else
    Result := ABase + ADelta;
end;

function TransportReadProgressInit(const AClock: TTransportClockFn): TTransportReadProgress;
begin
  Result.Clock := AClock;
  Result.FrameStartMs := 0;
  { idle 从建立起算：LastByte 取建立时刻（实钟）或 0（注入钟由调用方推进；
    门测时钟恒越窗口，0 即到期，无需首字节）。 }
  if Assigned(AClock) then
    Result.LastByteMs := 0
  else
    Result.LastByteMs := GetTickCount64;
  Result.FrameBytes := 0;
end;

function TransportReadFrameProgress(const AIo: TJsonRpcIo;
  var ABuffer: string; var AFramePos: Integer;
  var AProgress: TTransportReadProgress;
  out APayload: string; out AEOF: Boolean; out AFatal: Boolean): Boolean;
var
  Chunk: array[0..4095] of Byte;
  N: SizeUInt;
  NowMs: QWord;
begin
  Result := False;
  AEOF := False;
  AFatal := False;
  repeat
    { 先查缓冲里是否已有完整帧（含上次多读的剩余） }
    if TryReadFrame(ABuffer, AFramePos, APayload, AFatal) then
    begin
      { 完整帧到达即重装 frame 层（碎字节不续命）；idle 层逐字节已在下刷。 }
      AProgress.FrameStartMs := 0;
      AProgress.FrameBytes := 0;
      Exit(True);
    end;
    if AFatal then
    begin
      OutStatTransportMalformed;
      Exit(False);
    end;
    { 双 deadline 取严：帧层（首字节起算）与 idle 层（任一字节起算）任一到期
      即关环路。到期走 H-I 同路：残留非空记 Truncated，不断链外行为。 }
    NowMs := ProgressNowMs(AProgress);
    if (AProgress.FrameStartMs <> 0) and
      (NowMs - AProgress.FrameStartMs >= QWord(kTransportFrameTimeoutMs)) then
    begin
      AEOF := True;
      if Length(ABuffer) - AFramePos + 1 > 0 then
        OutStatTransportTruncated;
      Exit(False);
    end;
    if (AProgress.LastByteMs <> 0) and
      (NowMs - AProgress.LastByteMs >= QWord(kTransportIdleTimeoutMs)) then
    begin
      AEOF := True;
      if Length(ABuffer) - AFramePos + 1 > 0 then
        OutStatTransportTruncated;
      Exit(False);
    end;
    N := AIo.ReadFn(Chunk, SizeOf(Chunk));
    if N = 0 then
    begin
      AEOF := True;
      if Length(ABuffer) - AFramePos + 1 > 0 then
        OutStatTransportTruncated;
      Exit(False);
    end;
    { 字节到达：idle 层任何字节即重装（取本次采样，零额外时钟调用）；
      frame 层首字节起算（0→首字节时刻），累积字节但不重装。 }
    NowMs := ProgressNowMs(AProgress);
    AProgress.LastByteMs := NowMs;
    if AProgress.FrameStartMs = 0 then
      AProgress.FrameStartMs := NowMs;
    Inc(AProgress.FrameBytes, Int64(N));
    SetLength(ABuffer, Length(ABuffer) + Integer(N));
    Move(Chunk, ABuffer[Length(ABuffer) - Integer(N) + 1], N);
  until False;
end;

procedure CopyJsonRpcId(const ASrc: TJsonRpcMessage; var ADst: TJsonRpcMessage);
begin
  ADst.HasId := ASrc.HasId;
  ADst.IdIsInt := ASrc.IdIsInt;
  ADst.IdStr := ASrc.IdStr;
  ADst.IdInt := ASrc.IdInt;
end;

function MakeJsonRpcIo(const AReadFn: TJsonRpcReadFn;
  const AWriteFn: TJsonRpcWriteFn): TJsonRpcIo;
begin
  Result.ReadFn := AReadFn;
  Result.WriteFn := AWriteFn;
end;

function TransportReadFrame(const AIo: TJsonRpcIo;
  var ABuffer: string; var AFramePos: Integer;
  out APayload: string; out AEOF: Boolean; out AFatal: Boolean): Boolean;
var
  Chunk: array[0..4095] of Byte;
  N: SizeUInt;
begin
  Result := False;
  AEOF := False;
  AFatal := False;
  repeat
    { 先查缓冲里是否已有完整帧（含上次多读的剩余） }
    if TryReadFrame(ABuffer, AFramePos, APayload, AFatal) then
      Exit(True);
    if AFatal then
    begin
      { H-I：坏帧头记一笔；语义不动（调用方仍按原分支 Break/结束）。 }
      OutStatTransportMalformed;
      Exit(False);
    end;
    N := AIo.ReadFn(Chunk, SizeOf(Chunk));
    if N = 0 then
    begin
      AEOF := True;
      { H-I：半包 EOF 记一笔——缓冲残留非空（头到体半截，纯 LF 等待亦计入；
        帧边界干净 EOF 残留为空不记）。语义不动（仍 Break，无响应）。 }
      if Length(ABuffer) - AFramePos + 1 > 0 then
        OutStatTransportTruncated;
      Exit(False);
    end;
    SetLength(ABuffer, Length(ABuffer) + Integer(N));
    Move(Chunk, ABuffer[Length(ABuffer) - Integer(N) + 1], N);
  until False;
end;

procedure TransportWriteFrame(const AIo: TJsonRpcIo; const APayload: string);
var
  F: string;
begin
  F := FramePayload(APayload);
  if Length(F) > 0 then
    AIo.WriteFn(F[1], SizeUInt(Length(F)));
end;

{ decode 失败时尽力取 id（非法 JSON 无 id → null） }
function ExtractIdForError(const AJson: string): string;
var
  Doc: IJsonDocument;
  Root, IdV: TJsonValue;
begin
  Result := '';
  { 持有 Doc 到函数结束——TJsonValue 是借视图，临时接口会悬垂（FDoc 已释放） }
  Doc := JsonParse(AJson);
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  IdV := Root.ObjectGet('id');
  if IdV.IsValid then
    Result := IdV.AsStr.ToString;
end;

procedure RunJsonRpcLoop(const AIo: TJsonRpcIo; const AHandler: TJsonRpcHandler;
  const AUserData: Pointer);
var
  P: TTransportReadProgress;
begin
  { 无 deadline 旧入口：progress 实钟初始化，语义与旧循环逐字一致
    （clean EOF 静默、坏帧 Break、无响应）；deadline 常量下实钟永不到期
    除非真 park——既有 11 个断言即回归锚。 }
  P := TransportReadProgressInit(nil);
  RunJsonRpcLoopProgress(AIo, AHandler, P, AUserData);
end;

procedure RunJsonRpcLoopProgress(const AIo: TJsonRpcIo;
  const AHandler: TJsonRpcHandler; var AProgress: TTransportReadProgress;
  const AUserData: Pointer);
var
  Payload, IdForErr: string;
  Buffer: string;
  FramePos: Integer;
  AEOF, AFatal: Boolean;
  D: TJsonRpcDecodeResult;
  Resp: TJsonRpcMessage;
  HasResp, Stop, Deferred: Boolean;
begin
  Stop := False;
  Buffer := '';
  FramePos := 1;
  while not Stop do
  begin
    if not TransportReadFrameProgress(AIo, Buffer, FramePos, AProgress,
      Payload, AEOF, AFatal) then
      Break;                        { EOF / 坏帧 / deadline：连接结束 }
    D := DecodeJsonRpcMessage(Payload);
    if not D.Ok then
    begin
      { decode 失败：回 -32700（尽力取 id）}
      IdForErr := ExtractIdForError(Payload);
      Resp := MakeJsonRpcError(IdForErr, JSONRPC_PARSE_ERROR, D.ErrorMessage, '');
      TransportWriteFrame(AIo, EncodeJsonRpcMessage(Resp));
      Continue;
    end;
    if (D.Msg.Kind = rkRequest) or (D.Msg.Kind = rkNotification) then
    begin
      HasResp := False;
      Deferred := False;
      try
        AHandler(D.Msg, Resp, HasResp, Stop, Deferred, AUserData);
      except
        on E: TObject do
        begin
          { handler 异常隔离：半执行置过的 Stop/Deferred 不继承——未完成的
            请求不终止循环；写回失败（对端已死）则异常外抛，循环结束 }
          Stop := False;
          Deferred := False;
          if D.Msg.Kind = rkRequest then
          begin
            Resp := MakeJsonRpcError(D.Msg.IdStr, JSONRPC_INTERNAL_ERROR,
              'internal error: ' + CurrentExceptionMessage, '');
            CopyJsonRpcId(D.Msg, Resp);
            HasResp := True;
          end;
        end;
      end;
      if D.Msg.Kind = rkRequest then
      begin
        if (not HasResp) and (not Deferred) then
        begin
          Resp := MakeJsonRpcError(D.Msg.IdStr, JSONRPC_METHOD_NOT_FOUND,
            'method not found: ' + D.Msg.Method, '');
          CopyJsonRpcId(D.Msg, Resp);
          HasResp := True;
        end;
        if HasResp then
          TransportWriteFrame(AIo, EncodeJsonRpcMessage(Resp));
      end;
    end;
  end;
end;

end.
