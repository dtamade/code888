unit bench_mockllm;

{**
 * 真实出站路径压测夹具（goal: 消除 turn 执行层 OS 线程放大）。
 *
 * 既有 bench_turn 用 TFakeProvider（内部 TSleep，不经 core HTTP 客户端），
 * 因此测不到 K65 活流出站的 feeder 线程层——实测少算一整层（44 核 / 256 并发
 * 报 44，真实约 44 turn + 44 feeder = 88）。
 *
 * 本单元提供两件套，让 turn 走**真实出站 HTTP 客户端**：
 *   1. StartMockLLM：本地 SSE 服务端点（core NewHttpServer），回
 *      text/event-stream，帧间可注入延迟模拟 LLM 的 IO 等待。
 *   2. TMockLLMProvider：实现 TLLMProvider，ChatCompletion 经生产同款
 *      THttpLLMTransport + NewH1ClientTransport 组合发起 OpenSSE——与
 *      code888.provider.assemble.DefaultLLMTransport 逐行同构，故真实创建
 *      feeder 线程（TSSEBridge / SSEFeederProc）。
 *
 * 只用于 benchmarks/turn/，不进产品代码。跨平台：只用 nextpas.core.* facade。
}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.net.base,
  nextpas.core.http.intf,
  nextpas.core.http.server,
  nextpas.core.platform.thread,
  nextpas.core.io.intf,
  code888.protocol,
  code888.provider,
  code888.provider.transport,
  code888.provider.http;

{ 启动本地 SSE 端点：ADelayMs = 帧间模拟 IO 等待；返回实际绑定端口（0 = 失败）。 }
function StartMockLLM(const ADelayMs: Integer): UInt16;
{ 停止并 join 服务端线程。 }
procedure StopMockLLM;

type
  { 走真实 H1 客户端的 provider：ChatCompletion → OpenSSE → feeder 线程 → 读侧。 }
  TMockLLMProvider = class(TInterfacedObject, TLLMProvider)
  private
    FBaseURL: string;
    FAPIKey: string;
    FTransport: ILLMTransport;
  public
    constructor Create(const ABaseURL: string);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

implementation

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.http.base,
  nextpas.core.http.impl.h1.client,
  nextpas.core.http.headers,
  nextpas.core.exception,
  code888.provider.sse;

const
  kSseReadChunk = 4096;   { 读侧每次向 feeder 拉的字节数 }

var
  GServer: IHttpServer;
  GServerThread: TPlatformThreadHandle;
  GDelayMs: Integer;

type
  PServerArgs = ^TServerArgs;
  TServerArgs = record
    Server: IHttpServer;
  end;

  { ── SSE 读侧：把 IReader 的字节流按帧切分，逐帧产 delta ──
    只为把流驱动起来（bench 量的是线程成本，非内容正确性）：每个非 [DONE] 的
    data 帧产一个 text delta，[DONE] 后产 message_end 并终止。增量读 IReader
    → 累积缓冲 → 按空行切帧，与真实 provider 的消费形状一致。
    推送面（ILLMCompletionPush）：与生产 `TFakeCompletion.StartPush` 同构
    （FPushed 闩住二次启动 + 泵任务读-推循环 + `OnStreamEnd` 恰一次）。
    bench_turn_real 的门面意图是**走真实出站全路径**，而真实路径
    （`TLSSECompletion`）自带推送面；本 mock 若无推送面则 bench 只能量到
    同步排空那条旧路——量不到 K74 机器实际走的那条路，读数会系统性失真。 }
  PMockPushArgs = ^TMockPushArgs;
  TMockPushArgs = record
    Comp: ILLMCompletion;
    Sink: ILLMDeltaSink;
  end;

  TMockSSECompletion = class(TInterfacedObject, ILLMCompletion,
    ILLMCompletionPush)
  private
    FReader: IReader;
    FBuf: string;
    FTmp: string;
    FPos: Integer;
    FEnded: Boolean;
    FCancelled: Boolean;
    FPushed: Boolean;   { 与生产 fake 同形：闩住二次启动 }
    function NextFrame(out AData: string): Boolean;
  public
    constructor Create(const AReader: IReader);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
    function StartPush(const ASink: ILLMDeltaSink;
      const APump: ILLMPumpSubmit): Boolean;
  end;

  { ── core IHttpHandler 包装（把 method proc 接成接口） ── }
  TMockHandler = class(TInterfacedObject, IHttpHandler)
  public
    procedure ServeHTTP(const AReq: IHttpRequest; const AW: IHttpResponseWriter);
  end;

{ ── SSE 帧生成（OpenAI 兼容 wire：一串 data: JSON 帧 + data: [DONE]） ── }

function SseFrame(const AText: string): string;
begin
  Result := 'data: {"choices":[{"delta":{"content":"' + AText + '"}}]}' + #10#10;
end;

procedure DrainRequestBody(const AReq: IHttpRequest);
var
  LBuf: array[0..4095] of Byte;
  LN: SizeUInt;
  R: IReader;
begin
  R := AReq.Body;
  if R = nil then
    Exit;
  repeat
    LN := R.Read(LBuf[0], SizeOf(LBuf));
    if LN = 0 then
      Break;
  until False;
end;

procedure WriteSseResponse(const AW: IHttpResponseWriter);
var
  I: Integer;
  Frame: string;
begin
  AW.Headers.SetHeader('Content-Type', 'text/event-stream');
  AW.Headers.SetHeader('Cache-Control', 'no-cache');
  AW.WriteHeader(200);
  { 帧间延迟 = 模拟 LLM 的 IO 等待；先发一帧立即放行（等价真实首 token 到达）。 }
  for I := 1 to 4 do
  begin
    if GDelayMs > 0 then
      TSleep.ForDuration(TDuration.FromMilliseconds(GDelayMs));
    Frame := SseFrame('tok' + IntToStr(I));
    AW.Write(Frame[1], Length(Frame));
    AW.Flush;
  end;
  Frame := 'data: [DONE]' + #10#10;
  AW.Write(Frame[1], Length(Frame));
  AW.Flush;
end;

procedure MockServe(const AReq: IHttpRequest; const AW: IHttpResponseWriter);
begin
  DrainRequestBody(AReq);
  WriteSseResponse(AW);
end;

procedure TMockHandler.ServeHTTP(const AReq: IHttpRequest;
  const AW: IHttpResponseWriter);
begin
  MockServe(AReq, AW);
end;

{ ── TMockSSECompletion 实现 ── }

constructor TMockSSECompletion.Create(const AReader: IReader);
begin
  inherited Create;
  FReader := AReader;
  FBuf := '';
  FTmp := '';
  FPos := 1;
  FEnded := False;
  FCancelled := False;
  FPushed := False;
end;

procedure TMockSSECompletion.Cancel;
begin
  FCancelled := True;
  FEnded := True;
end;

{ 从累积缓冲里切出下一个 SSE data 载荷（返回 False = 暂未成形/已尽）。 }
function TMockSSECompletion.NextFrame(out AData: string): Boolean;
var
  Nl, Nl2: Integer;
  Line: string;
begin
  AData := '';
  Result := False;
  repeat
    { 先看缓冲里有没有完整帧（data 行以空行 \n\n 结束）。 }
    Nl2 := Pos(#10#10, FBuf);
    if Nl2 > 0 then
    begin
      Line := Copy(FBuf, 1, Nl2 - 1);
      FBuf := Copy(FBuf, Nl2 + 2, Length(FBuf) - Nl2 - 1);
      if Copy(Line, 1, 5) = 'data:' then
      begin
        Nl := Pos(#10, Line);
        if Nl > 0 then
          AData := Copy(Line, 6, Nl - 6)
        else
          AData := Copy(Line, 6, Length(Line) - 5);
        Exit(True);
      end;
      Continue;   { 非 data 帧（event:/id:/注释）跳过 }
    end;
    { 缓冲不够一帧 → 从 feeder 拉更多字节。 }
    if FEnded or (FReader = nil) then
      Exit(False);
    SetLength(FTmp, kSseReadChunk);
    Nl := FReader.Read(FTmp[1], kSseReadChunk);
    if Nl = 0 then
    begin
      FEnded := True;
      Exit(False);
    end;
    FBuf := FBuf + Copy(FTmp, 1, Nl);
  until False;
end;

function TMockSSECompletion.NextDelta(out Delta: TStreamDelta): Boolean;
var
  Data, Text: string;
  P1, P2: Integer;
begin
  Delta := EmptyStreamDelta;
  if FCancelled or FEnded then
    Exit(False);
  if not NextFrame(Data) then
  begin
    { 流自然结束：补一个 message_end 收束。 }
    FEnded := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frStop;
    Delta.HasUsage := True;
    Delta.Usage.InputTokens := 1;
    Delta.Usage.OutputTokens := 1;
    Delta.Usage.TotalTokens := 2;
    Delta.Done := True;
    Exit(True);
  end;
  if IsSSEDonePayload(Data) then
  begin
    FEnded := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frStop;
    Delta.HasUsage := True;
    Delta.Usage.InputTokens := 1;
    Delta.Usage.OutputTokens := 4;
    Delta.Usage.TotalTokens := 5;
    Delta.Done := True;
    Exit(True);
  end;
  { 极简取 content 字段的值（不引 JSON 解析：bench 不校验内容，仅驱动流）。 }
  P1 := Pos('"content":"', Data);
  Text := 'tok';
  if P1 > 0 then
  begin
    P2 := P1 + 10;
    Text := Copy(Data, P2, Length(Data) - P2);
    if (Length(Text) > 0) and (Text[Length(Text)] = '"') then
      SetLength(Text, Length(Text) - 1);
  end;
  Delta := EmptyStreamDelta;
  Delta.Kind := sdkTextDelta;
  Delta.Text := Text;
  Result := True;
end;

{ 泵任务：读-推循环（与生产 `TFakePumpProc` 同构——形状一致，读数才可比）。
  `OnStreamEnd` **必到恰一次**：正常尾、取消、异常都算。 }
procedure TMockPumpProc(AData: Pointer);
var
  A: PMockPushArgs;
  D: TStreamDelta;
  Stop: Boolean;
  ErrMsg: string;
begin
  A := PMockPushArgs(AData);
  if A = nil then
    Exit;
  Stop := False;
  ErrMsg := '';
  try
    while A^.Comp.NextDelta(D) do
    begin
      if not A^.Sink.OnDelta(D) then
      begin
        Stop := True;
        Break;
      end;
    end;
  except
    on Ex: TObject do
      ErrMsg := CurrentExceptionMessage;
  end;
  A^.Sink.OnStreamEnd(ErrMsg);
  A^.Comp := nil;
  A^.Sink := nil;
  Dispose(A);
end;

function TMockSSECompletion.StartPush(const ASink: ILLMDeltaSink;
  const APump: ILLMPumpSubmit): Boolean;
var
  A: PMockPushArgs;
begin
  Result := False;
  if (ASink = nil) or (APump = nil) or FPushed then
    Exit;
  FPushed := True;
  New(A);
  A^.Comp := Self;
  A^.Sink := ASink;
  APump.Submit(@TMockPumpProc, A);
  Result := True;
end;

{ ── 服务端线程 ── }

function ServerThreadProc(AData: Pointer): Pointer; cdecl;
var
  Args: PServerArgs;
begin
  Result := nil;
  Args := PServerArgs(AData);
  try
    { 阻塞 accept 循环；Shutdown 后返回。 }
    Args^.Server.ListenAndServe('127.0.0.1', 0);
  except
    ;
  end;
end;

function StartMockLLM(const ADelayMs: Integer): UInt16;
var
  Args: PServerArgs;
  Start: UInt64;
  Handler: IHttpHandler;
begin
  Result := 0;
  GDelayMs := ADelayMs;
  Handler := TMockHandler.Create;
  GServer := NewHttpServer(Handler);
  New(Args);
  Args^.Server := GServer;
  if platform_thread_create(GServerThread, @ServerThreadProc, Args) <> 0 then
  begin
    Dispose(Args);
    GServer := nil;
    Exit;
  end;
  { 等服务端线程完成绑定（ListenAndServe 内先 bind 后进 accept 循环），
    再读实际端口（端口 0 → 临时端口）。 }
  Start := GetTickCount64;
  while (not GServer.IsRunning) and (GetTickCount64 - Start < 5000 * 1000000) do
    TSleep.ForDuration(TDuration.FromMilliseconds(5));
  if GServer.IsRunning then
    Result := GServer.LocalAddr.Port;
end;

procedure StopMockLLM;
begin
  if GServer <> nil then
    GServer.Shutdown;
  GServer := nil;
end;

{ ── provider ── }

constructor TMockLLMProvider.Create(const ABaseURL: string);
var
  Opts: TH1ClientTransportOptions;
begin
  inherited Create;
  FBaseURL := ABaseURL;
  FAPIKey := 'mock-key';
  Opts := Default(TH1ClientTransportOptions);
  Opts.Timeout := 30000;
  Opts.ConnectTimeout := 5000;
  { 与生产装配同构：真 H1 客户端 + SSE 桥（真实 feeder 线程来源）。 }
  FTransport := THttpLLMTransport.Create(NewH1ClientTransport(Opts));
end;

procedure TMockLLMProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

function TMockLLMProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

procedure TMockLLMProvider.SetKeyEnvName(const AName: string);
begin
end;

function TMockLLMProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TMockLLMProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

function TMockLLMProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := 'mock-model';
  Result[0].DisplayName := 'Mock SSE LLM';
end;

function TMockLLMProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  Req: TLLMHttpRequest;
  ST: ILLMStreamTransport;
  Status: Integer;
  Body: IReader;
  Err: string;
  Acc: string;
begin
  Acc := '';
  if (Length(Messages) > 0) and (Length(Messages[High(Messages)].Parts) > 0) then
    Acc := Messages[High(Messages)].Parts[High(Messages[High(Messages)].Parts)].Text;

  Req.Method := 'POST';
  Req.URL := FBaseURL + '/v1/chat/completions';
  Req.ContentType := 'application/json';
  Req.Body := '{"model":"mock-model","stream":true,"messages":[{"role":"user","content":"' + Acc + '"}]}';
  Req.Headers := nil;
  SetLength(Req.Headers, 2);
  Req.Headers[0].Name := 'Authorization';
  Req.Headers[0].Value := 'Bearer ' + FAPIKey;
  Req.Headers[1].Name := 'Accept';
  Req.Headers[1].Value := 'text/event-stream';
  Req.IdleTimeoutMs := 10000;
  Req.TimeoutMs := 30000;

  Result := nil;
  if FTransport.QueryInterface(ILLMStreamTransport, ST) = 0 then
    if ST.OpenSSE(Req, Status, Body, Err) and (Status = 200) then
      Result := TMockSSECompletion.Create(Body);
end;

end.
