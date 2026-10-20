unit code888.provider.adaptercommon;
{**
 * 适配器公共工具（P1 复用度）：openai/anthropic 双适配器共用的消息 → wire 文本映射与
 * 累计结果错误探测。schema 字段名差异留在各适配器内，公共逻辑只此一份。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.async.cancellation,
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  nextpas.core.sync,
  nextpas.core.text.builder,
  nextpas.core.text.view,
  nextpas.core.text.conv,
  code888.protocol,
  code888.shared.tokens,
  code888.provider,
  code888.provider.transport;

type
  TStreamDeltaArray = code888.provider.TStreamDeltaArray;

  { K3.1 兼容适配器装配基座：key/env/baseURL/model/options/transport/scripted/
  流重试泵参数单份实现。三家（openai/anthropic/responses）继承本基座，
  仅留 URL/BuildOutbound/ChatCompletion(Opts)/GetModels 协议差异。
  采样 extras 经虚方法分区：openai/responses 挂 seed/penalties，
  anthropic 挂 top_k + max_tokens 默认钳制（EffectiveOptions 模板内聚）。 }
TCompatAdapterBase = class(TInterfacedObject, TLLMProvider, ILLMProviderOpts,
    ILLMSelection)
protected
  FAPIKey: string;
  { B8：key 来源 env 名（装配层写入；空 = 无刷新源） }
  FKeyEnvName: string;
  FBaseURL: string;
  FModel: string;
  { T-23：装配期基线模型（`SetModel('')` 回落目标；选择语义与配置键 ''
    同义，见 provider CONTRACT）。 }
  FDefaultModel: string;
  { T-23：实例级推理强度（''=不上送）。EffectiveOptions 在请求未显式给值时
    合并——单一写点在实例，请求构造不另写。 }
  FReasoningEffort: string;
  FStream: Boolean;
  FTemperature: Double;
  FMaxTokens: Integer;
  FToolChoice: TToolChoice;
  FTopP: Double;
  FStop: TStopSequences;
  FTransport: ILLMTransport;
  FLastRequestJSON: string;
  FLastRequest: TLLMHttpRequest;
  { T3 共享实例快照锁（core sync 门面 Mutex；构造期创建、析构释放）。
    LastRequest* 为调试快照（含 Authorization 明文，与 FAPIKey 同密级，
    禁 log/emit）；注册表共享实例跨 turn/会话复用，team 并行经此锁串行化
    快照读写；锁只包快照，不包传输 IO（禁持锁调 transport）。 }
  FLock: INativeMutex;
  { K70 活流头前重试预算与退避基准（默认 2 次 / 500ms，锚 AI SDK 默认） }
  FMaxStreamRetries: Integer;
  FStreamRetryBaseMs: Int64;
  { 采样 extras 分区：子类覆写挂协议差异（openai/responses seed+penalties；
    anthropic top_k；默认空实现）。 }
  procedure ApplySamplingExtras(const Options: TCompletionOptions); virtual;
  procedure EmergeSamplingExtras(var Eff: TCompletionOptions); virtual;
  { MaxTokens 默认钳制分区：anthropic 覆写钳自家 CDefaultMaxTokens；默认直通。 }
  function ClampMaxTokens(AMax: Integer): Integer; virtual;
  { SetCompletionOptions MaxTokens 赋值分区：默认无条件经 Clamp 落值
    （openai/responses 语义）；anthropic 覆写为 >0 才赋值（旧语义逐字保留）。 }
  procedure AssignCompletionMaxTokens(AMax: Integer); virtual;
  { SetScriptedResponse content-type 分区：默认按 FStream 切换 event-stream/json；
    responses 覆写恒 json。 }
  function ScriptedContentType: string; virtual;
  { B8：终态错误单源抛出（401 点名 key env） }
  procedure RaiseStatusError(AStatus: Integer; const ABody: string;
    AHintMs: Int64);
  { 装配初值单源：AInitMaxTokens 由子类传入自家默认值（openai/responses 传 0，
    anthropic 传自家 CDefaultMaxTokens），基座不硬编码他家常量。 }
  procedure InitAssembly(const AModel, ABaseURL: string; AInitMaxTokens: Integer);
public
  { T3：构造期建快照锁；析构只释锁（接口置 nil），其余状态随实例释放 }
  constructor Create;
  destructor Destroy; override;
  procedure SetAPIKey(const Key: string);
  function APIKey: string;
  procedure SetKeyEnvName(const AName: string);
  function RefreshAPIKey: Boolean;
  procedure SetBaseURL(const URL: string);
  procedure SetModel(const AModel: string);
  function GetModel: string;
  procedure SetReasoningEffort(const AEffort: string);
  function GetReasoningEffort: string;
  procedure SetStream(AStream: Boolean);
  procedure SetTemperature(ATemp: Double);
  procedure SetMaxTokens(AMax: Integer);
  procedure SetToolChoice(const AChoice: TToolChoice);
  procedure SetTopP(ATopP: Double);
  procedure SetStop(const AStop: TStopSequences);
  procedure SetCompletionOptions(const Options: TCompletionOptions);
  function EffectiveOptions(const Options: TCompletionOptions): TCompletionOptions;
  procedure SetTransport(const ATransport: ILLMTransport);
  { K70 活流头前重试策略：AMaxRetries=额外尝试次数（0=关闭），
    ABaseMs=指数退避基准。仅作用于 OpenSSE 发起失败与可重试状态码
    （429/5xx）；进入泵后的头后中断绝不重试（K69 语义） }
  procedure SetStreamRetryPolicy(AMaxRetries: Integer; ABaseMs: Int64);
  { 便利：安装 TScriptedLLMTransport（仍走 RoundTrip，非旁路） }
  procedure SetScriptedResponse(AStatus: Integer; const ABody: string);
  procedure ClearScriptedResponse;
  { T3 中央快照写（持锁原子落两字段；调用点只换写法人，取值点保持原值） }
  procedure RecordLastRequest(const AReq: TLLMHttpRequest; const AJSON: string);
  { T3 快照读（持锁返回拷贝；禁 log/emit） }
  function GetLastRequestJSON: string;
  function GetLastRequest: TLLMHttpRequest;
  function ChatCompletion(const Messages: array of TMessage;
    const Tools: array of TToolSpec): ILLMCompletion;
  function ChatCompletionOpts(const Messages: array of TMessage;
    const Tools: array of TToolSpec;
    const Options: TCompletionOptions): ILLMCompletion; virtual; abstract;
  function GetModels: specialize TArray<TLLMModel>; virtual; abstract;
  property LastRequestJSON: string read GetLastRequestJSON;
  property LastRequest: TLLMHttpRequest read GetLastRequest;
  property BaseURL: string read FBaseURL;
  property Model: string read FModel;
  property Stream: Boolean read FStream;
  property Temperature: Double read FTemperature;
  property MaxTokens: Integer read FMaxTokens;
  property ToolChoice: TToolChoice read FToolChoice;
  property TopP: Double read FTopP;
  property Stop: TStopSequences read FStop;
  property Transport: ILLMTransport read FTransport;
end;

{ SSE 活流 mapper 抽象：三适配器单引擎共用泵契约 }
  TSSEDeltaMapperBase = class
  public
    function Handle(const APayload: string): Boolean; virtual; abstract;
    procedure Finish; virtual; abstract;
    function TakeNext(out Delta: TStreamDelta): Boolean; virtual; abstract;
    procedure SynthError(const ACode, AMsg: string); virtual; abstract;
  end;

  { [DONE] 策略：openai 协议尾=Terminate；anthropic/responses 仅跳过=Skip }
  TSSEDonePolicy = (sseDoneSkip, sseDoneTerminate);

  { SSE 活流泵单源：feeder+reader+mapper 边读边解逐 delta 吐出 }
  TLSSECompletion = class(TInterfacedObject, ILLMCompletion, ILLMCompletionPush)
  private
    FReader: IReader;
    FFeeder: TSSEFeeder;
    FMapper: TSSEDeltaMapperBase;
    FDonePolicy: TSSEDonePolicy;
    FFinished: Boolean;
    FCancelled: Boolean;
    FCancelEmitted: Boolean;
    FErrorAware: ISSEErrorAware;
    FPushed: Boolean;
    procedure FeedEvents(const Evs: TSSEventArray);
  public
    constructor Create(const AReader: IReader;
      const AMapper: TSSEDeltaMapperBase; ADonePolicy: TSSEDonePolicy);
    destructor Destroy; override;
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
    function StartPush(const ASink: ILLMDeltaSink;
      const APump: ILLMPumpSubmit): Boolean;
  end;

{ K70 push seam pump task args. Both fields are interfaces, so refcounting
  keeps them alive for the pump's lifetime; no manual Retain/Free. }
  PPushArgs = ^TPushArgs;
  TPushArgs = record
    Comp: ILLMCompletion;
    Sink: ILLMDeltaSink;
  end;

{ Pump body: same read+decode loop as NextDelta, but on a PUSH thread and
  pushing output to the sink instead of returning it to the caller. The
  blocking read happens here, not on the turn execution thread. }
procedure LLMPumpProc(AData: Pointer);

{ K70 generic push driver: use the completion's native push face when it has
  one, otherwise run the same read+decode loop on a PUMP thread from here.
  Either way the blocking read is off the turn execution thread, so every
  completion gets the seam without each one implementing it.
  False = no push capability (bad sink/pump); the caller must then fall back
  to the pull path. }
function StartPushCompletion(const AComp: ILLMCompletion;
  const ASink: ILLMDeltaSink; const APump: ILLMPumpSubmit): Boolean;

{ TStringView → string（core.text.view 便利别名） }
function ViewToStr(const V: TStringView): string;
{ 消息全部文本 part 合并（多段用换行连接；safety-only，不参与 JSON 结构） }
function MessageTextContent(const M: TMessage): string;
{ 工具结果 → 字符串（失败→Error；文本→Text；JSON→Output。适配器 wire content 共用） }
function ToolResultText(const R: TToolResult): string;
{ 累计结果中是否含 sdkError；有则回传 code/message（截断 ErrorMessage 为空时回 Code） }
function AccHasSdkError(const Acc: TStreamDeltaArray; out Code, Msg: string): Boolean;

{ K63/K64 双适配器活流共用：读尽 IReader 为文本（非 200 错误详情排空用） }
function DrainReaderText(const R: IReader): string;

{ 刀 56：data URI → mime + base64 载荷（双适配器出站图像块共用）。
  要求 `data:image/<sub>;base64,<payload>` 且 mime ∈ (png,jpeg,gif,webp)
  （anthropic/openai 官方支持面）；其余（svg 等 / 非 base64 / 非 image）
  fail-closed False，调用方跳过该 part。AMime 规范小写。 }
function SplitImageDataUri(const ARef: string; out AMime, AB64: string): Boolean;

{ 消息中存在至少一个可出站编码的图片 part（SplitImageDataUri 成功） }
function MessageHasEncodableImage(const M: TMessage): Boolean;

{ K70/B8 三家共享：401 单次刷新守卫（不占 K70 预算）。
  ARefreshed 为本调用已刷新旗标（调用方局部，初值 False）；
  成功轮换出新 key 时更新 AAPIKey 并置旗返 True，
  否则（无名/同值/空值/已刷）返 False。单源 TryRefreshAPIKey。 }
function AuthRefreshOnce(var ARefreshed: Boolean; const AKeyEnvName: string;
  var AAPIKey: string): Boolean;

{ K70 三家共享重试泵：OpenSSE 头前有界重试（零字节交付安全域）。
  发起失败与 429/5xx 丢弃错误 reader 重开全新管道（指数退避 + Retry-After
  提示同帽）；401 经 AuthRefreshOnce 重建（就地补 auth 头复用 body，
  零拷贝，不占预算）；进入泵后的头后中断由调用方泵经 K69 呈现，绝不重试。
  成功时 AStatus=200 且 AReader 为活体；终态直接 raise（含 401 点名 env）。
  ABearerAuth=True 用 Authorization Bearer（openai/responses），
  False 用 x-api-key（anthropic）——线协议头形差异保留。
  P0 取消等待契约（shared.tokens 单源）：退避等待经 RetryWait 取消感知
  （有令牌一切片 kSSEWaitGranMs 内返回；nil 令牌按同粒度切片阻塞，保持旧
  backoff 语义）；抖动在延迟计算侧收敛（provider 无抖动 v1，runtime 10% 确定性），
  本泵不重算；帽经 LLMClampRetryHintMs/ClampHintMs 同帽收敛（>10s 宁烧预算不冻 UI）；
  预算 AMaxRetries 为额外尝试次数，401 刷新不占预算；feeder 收束限时
  kSSEErrSettleMs 由 transport 侧 WaitSettled 执行，本泵不二次等待。 }
procedure OpenStreamWithRetry(const ATransport: ILLMStreamTransport;
  var Req: TLLMHttpRequest; var AAPIKey: string; const AKeyEnvName: string;
  AMaxRetries: Integer; ABaseMs: Int64; ABearerAuth: Boolean;
  out AStatus: Integer; out AReader: IReader); overload;
  deprecated 'use cancel-aware overload with ACancel (shared.tokens contract)';
{ P0 取消感知重载：ACancel=nil 退化为旧阻塞语义（切片粒度同源）；非 nil 则退避
  中被取消即 raise lecCancelled（已弃错误 reader，无泄漏）。三家迁移目标签名。 }
procedure OpenStreamWithRetry(const ATransport: ILLMStreamTransport;
  var Req: TLLMHttpRequest; var AAPIKey: string; const AKeyEnvName: string;
  AMaxRetries: Integer; ABaseMs: Int64; ABearerAuth: Boolean;
  const ACancel: IAsyncCancellationToken;
  out AStatus: Integer; out AReader: IReader); overload;

implementation

uses
  code888.version,
  code888.provider.sse,
  nextpas.core.platform.thread;

const
  kSSEPumpErrBodyCap = CODE888_SSE_ERR_BODY_CAP; { P0 错误体封顶单源 version（泵侧与 http 桥同帽） }

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

{ K63/K64 双适配器活流共用：读尽 IReader 为文本（非 200 错误详情排空用）。
  P0 错误体封顶：累积超 kSSEPumpErrBodyCap 即截断返回（首段优先，防病态
  大 body 撑内存；http 桥非 200 已同帽收敛，此处覆盖 fake/直通 reader）。 }
function DrainReaderText(const R: IReader): string;
var
  Buf: array[0..4095] of Byte;
  N: SizeInt;
  B: IStringBuilder;
  LAcc: SizeUInt;
  LRem: SizeUInt;
begin
  Result := '';
  if R = nil then
    Exit;
  B := MakeStringBuilder(8192);
  LAcc := 0;
  repeat
    N := SizeInt(R.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
      Break;
    if LAcc >= SizeUInt(kSSEPumpErrBodyCap) then
      Break; { 已封顶：丢弃余量， bounded 时间+内存 }
    LRem := SizeUInt(kSSEPumpErrBodyCap) - LAcc;
    if SizeUInt(N) > LRem then
      N := SizeInt(LRem);
    B.AppendView(TStringView.Create(@Buf[0], N));
    Inc(LAcc, SizeUInt(N));
    if LAcc >= SizeUInt(kSSEPumpErrBodyCap) then
      Break;
  until False;
  Result := B.ToString;
end;

function MessageTextContent(const M: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkText then
    begin
      if Result <> '' then
        Result := Result + #10;
      Result := Result + M.Parts[I].Text;
    end;
end;

function ToolResultText(const R: TToolResult): string;
begin
  if not R.Ok then
    Result := R.Error
  else if R.BodyKind = trbText then
    Result := R.Text
  else if R.BodyKind = trbJson then
  begin
    Result := string(R.Output);
    if Result = '' then
      Result := '{}';
  end
  else
    Result := R.Text;
end;

function AccHasSdkError(const Acc: TStreamDeltaArray; out Code, Msg: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  Code := '';
  Msg := '';
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkError then
    begin
      Code := Acc[I].ErrorCode;
      Msg := Acc[I].ErrorMessage;
      if Msg = '' then
        Msg := Code;
      Exit(True);
    end;
end;

function SplitImageDataUri(const ARef: string; out AMime, AB64: string): Boolean;
const
  kPrefix = 'data:image/';
var
  LSemi, LComma: Integer;
  LSub, LEnc: string;
begin
  AMime := '';
  AB64 := '';
  Result := False;
  if System.Copy(ARef, 1, System.Length(kPrefix)) <> kPrefix then
    Exit;
  LSemi := System.Pos(';', ARef);
  LComma := System.Pos(',', ARef);
  if (LSemi < 1) or (LComma <= LSemi) then
    Exit;
  LSub := LowerCase(System.Copy(ARef, System.Length(kPrefix) + 1,
    LSemi - System.Length(kPrefix) - 1));
  LEnc := System.Copy(ARef, LSemi + 1, LComma - LSemi - 1);
  if LEnc <> 'base64' then
    Exit;
  { anthropic/openai 官方支持面；svg 等矢量格式不入站 }
  if not ((LSub = 'png') or (LSub = 'jpeg') or (LSub = 'gif') or
     (LSub = 'webp')) then
    Exit;
  AMime := 'image/' + LSub;
  AB64 := System.Copy(ARef, LComma + 1, System.Length(ARef) - LComma);
  Result := AB64 <> '';
end;

function MessageHasEncodableImage(const M: TMessage): Boolean;
var
  I: Integer;
  LMime, LB64: string;
begin
  Result := False;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkImage then
      if SplitImageDataUri(M.Parts[I].ImageRef, LMime, LB64) then
        Exit(True);
end;

function AuthRefreshOnce(var ARefreshed: Boolean; const AKeyEnvName: string;
  var AAPIKey: string): Boolean;
var
  LNew: string;
begin
  Result := False;
  if ARefreshed then
    Exit;
  if TryRefreshAPIKey(AKeyEnvName, AAPIKey, LNew) then
  begin
    AAPIKey := LNew;
    ARefreshed := True;
    Result := True;
  end;
end;

{ 就地补 auth 头复用 body（与各家 BuildOutbound 等价：body 不含 key，
  仅头差；避免重建分配，零拷贝复用）。 }
procedure PatchAuthHeader(var Req: TLLMHttpRequest; const AKey: string;
  ABearerAuth: Boolean);
var
  I: Integer;
begin
  if ABearerAuth then
  begin
    for I := 0 to High(Req.Headers) do
      if LowerCase(Req.Headers[I].Name) = 'authorization' then
      begin
        Req.Headers[I].Value := 'Bearer ' + AKey;
        Exit;
      end;
    if AKey <> '' then
      AppendLLMHeader(Req.Headers, 'Authorization', 'Bearer ' + AKey);
  end
  else
  begin
    for I := 0 to High(Req.Headers) do
      if LowerCase(Req.Headers[I].Name) = 'x-api-key' then
      begin
        Req.Headers[I].Value := AKey;
        Exit;
      end;
    if AKey <> '' then
      AppendLLMHeader(Req.Headers, 'x-api-key', AKey);
  end;
end;

{ 退避等待单源（shared.tokens 契约复用）：有令牌经 RetryWait 取消感知
  （一切片 kSSEWaitGranMs 内返回）；nil 令牌按同粒度切片阻塞，保持旧
  backoff 语义（门测快退避不受影响）。True = 已取消。零拷贝（接口引用），
  无堆分配；nil 路径栈上切片，无字符串/对象分配。 }
function WaitRetryDelay(const ACancel: IAsyncCancellationToken;
  ADelayMs: Int64): Boolean; inline;
var
  LRem, LSlice: Int64;
begin
  if ACancel <> nil then
    Exit(RetryWait(ACancel, ADelayMs));
  if ADelayMs <= 0 then
    Exit(False);
  LRem := ADelayMs;
  while LRem > 0 do
  begin
    if LRem > kSSEWaitGranMs then
      LSlice := kSSEWaitGranMs
    else
      LSlice := LRem;
    platform_thread_sleep_ns(UInt64(LSlice) * 1000000);
    Dec(LRem, LSlice);
  end;
  Result := False;
end;

procedure OpenStreamWithRetry(const ATransport: ILLMStreamTransport;
  var Req: TLLMHttpRequest; var AAPIKey: string; const AKeyEnvName: string;
  AMaxRetries: Integer; ABaseMs: Int64; ABearerAuth: Boolean;
  out AStatus: Integer; out AReader: IReader);
begin
  OpenStreamWithRetry(ATransport, Req, AAPIKey, AKeyEnvName,
    AMaxRetries, ABaseMs, ABearerAuth, nil, AStatus, AReader);
end;

procedure OpenStreamWithRetry(const ATransport: ILLMStreamTransport;
  var Req: TLLMHttpRequest; var AAPIKey: string; const AKeyEnvName: string;
  AMaxRetries: Integer; ABaseMs: Int64; ABearerAuth: Boolean;
  const ACancel: IAsyncCancellationToken;
  out AStatus: Integer; out AReader: IReader);
var
  LAttempt: Integer;
  LAuthRefreshed: Boolean;
  LBody: string;
  LHintMs: Int64;
  LHint: ISSERetryHint;
  LGrokHint: Integer;
  LGrok: ISSEGrokHint;
  StStatusLocal: Integer;
  StReaderLocal: IReader;
  StErr: string;
  LE: ELLMError;
  LSettleCheck: Integer;
begin
  { 契约锚定：收束限时由 transport 侧 WaitSettled(kSSEErrSettleMs) 正交执行，
    本泵不二次等待；经局部只读引用防双实现漂移（禁编译期折叠，零热路径开销）。 }
  LSettleCheck := kSSEErrSettleMs;
  if LSettleCheck <= 0 then
    raise ELLMError.CreateEx(lecOther, 'cancel contract: kSSEErrSettleMs');
  LAttempt := 0;
  LAuthRefreshed := False;
  while True do
  begin
    if not ATransport.OpenSSE(Req, StStatusLocal, StReaderLocal, StErr) then
    begin
      if LAttempt < AMaxRetries then
      begin
        Inc(LAttempt);
        StReaderLocal := nil;
        if WaitRetryDelay(ACancel,
          LLMRetryBackoffMs(LAttempt, ABaseMs)) then
        begin
          StReaderLocal := nil;
          raise ELLMError.CreateEx(lecCancelled, 'stream retry cancelled');
        end;
        Continue;
      end;
      raise ELLMError.CreateEx(lecTransport, StErr);
    end;
    if StStatusLocal <> 200 then
    begin
      LBody := DrainReaderText(StReaderLocal);
      if (StStatusLocal = 401) and
        AuthRefreshOnce(LAuthRefreshed, AKeyEnvName, AAPIKey) then
      begin
        StReaderLocal := nil;
        LHint := nil;
        if (ACancel <> nil) and ACancel.IsCancelled then
          raise ELLMError.CreateEx(lecCancelled, 'stream retry cancelled');
        PatchAuthHeader(Req, AAPIKey, ABearerAuth);
        Continue;
      end;
      LHintMs := -1;
      LHint := nil;
      if (StReaderLocal <> nil) and
        (StReaderLocal.QueryInterface(ISSERetryHint, LHint) = 0) then
        LHintMs := LHint.LastRetryAfterMs;
      LHint := nil;
      { GW-T1：Grok x-should-retry 否决经 ISSEGrokHint 消费（无装饰=-1沿状态语义；
        0 即一票否决；谓词单源 LLMGrokStatusRetryable，状态表不分裂）。 }
      LGrokHint := -1;
      LGrok := nil;
      if (StReaderLocal <> nil) and
        (StReaderLocal.QueryInterface(ISSEGrokHint, LGrok) = 0) then
        LGrokHint := LGrok.LastShouldRetryHint;
      LGrok := nil;
      if (LAttempt < AMaxRetries) and
        LLMGrokStatusRetryable(StStatusLocal, LGrokHint) then
      begin
        Inc(LAttempt);
        StReaderLocal := nil;
        if WaitRetryDelay(ACancel,
          LLMStreamRetryDelayMs(LAttempt, ABaseMs, LHintMs)) then
        begin
          StReaderLocal := nil;
          raise ELLMError.CreateEx(lecCancelled, 'stream retry cancelled');
        end;
        Continue;
      end;
      LE := MapHttpStatusToLLMError(StStatusLocal, LBody, LHintMs);
      if (StStatusLocal = 401) and (AKeyEnvName <> '') then
        LE.Message := LE.Message + ' (check ' + AKeyEnvName + ')';
      raise LE;
    end;
    AStatus := StStatusLocal;
    AReader := StReaderLocal;
    Exit;
  end;
end;

constructor TLSSECompletion.Create(const AReader: IReader;
  const AMapper: TSSEDeltaMapperBase; ADonePolicy: TSSEDonePolicy);
begin
  inherited Create;
  FMapper := AMapper;
  FDonePolicy := ADonePolicy;
  FFinished := False;
  FCancelled := False;
  FCancelEmitted := False;
  try
    FFeeder := TSSEFeeder.Create;
  except
    FMapper.Free;
    FMapper := nil;
    raise;
  end;
  FReader := AReader;
  if (AReader <> nil) and
    (AReader.QueryInterface(ISSEErrorAware, FErrorAware) <> 0) then
    FErrorAware := nil;
end;

destructor TLSSECompletion.Destroy;
begin
  FReader := nil;
  FErrorAware := nil;
  FMapper.Free;
  FFeeder.Free;
  inherited;
end;

procedure TLSSECompletion.FeedEvents(const Evs: TSSEventArray);
var
  I: Integer;
begin
  for I := 0 to High(Evs) do
  begin
    if IsSSEDonePayload(Evs[I].Data) then
    begin
      if FDonePolicy = sseDoneTerminate then
      begin
        FMapper.Finish;
        FFinished := True;
        Break;
      end;
      Continue;
    end;
    if not FMapper.Handle(Evs[I].Data) then
    begin
      FFinished := True;
      Break;
    end;
  end;
end;

function TLSSECompletion.NextDelta(out Delta: TStreamDelta): Boolean;
var
  Evs: TSSEventArray;
  Buf: array[0..4095] of Byte;
  S: string;
  N: SizeInt;
  LErr: string;
begin
  if FCancelled then
  begin
    if FCancelEmitted then
    begin
      Delta := EmptyStreamDelta;
      Exit(False);
    end;
    FCancelEmitted := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frCancelled;
    Delta.Done := True;
    Exit(True);
  end;

  repeat
    if FMapper.TakeNext(Delta) then
      Exit(True);
    if FFinished or (FReader = nil) then
      Break;
    N := SizeInt(FReader.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
    begin
      FReader := nil;
      FFeeder.Finish(Evs);
      FeedEvents(Evs);
      if (FErrorAware <> nil) and FErrorAware.TerminalError(LErr) then
      begin
        FMapper.SynthError('transport_error', LErr);
        FFinished := True;
      end
      else
      begin
        FMapper.Finish;
        FFinished := True;
      end;
    end
    else
    begin
      SetLength(S, N);
      Move(Buf[0], S[1], N);
      FFeeder.Feed(S, Evs);
      FeedEvents(Evs);
    end;
  until False;
  Delta := EmptyStreamDelta;
  Result := False;
end;

procedure TLSSECompletion.Cancel;
var
  LCancel: ISSECancel;
begin
  FCancelled := True;
  FFinished := True;
  { D4：活流取消传导——读侧若具 ISSECancel 面则放行在飞 RoundTrip
    （canned/fake 无面即仅置旗，零回归；异常吞没，Cancel 永不抛）。 }
  if FReader <> nil then
  begin
    LCancel := nil;
    if FReader.QueryInterface(ISSECancel, LCancel) = 0 then
      try
        LCancel.CancelSSE;
      except
        on E: TObject do ;
      end;
    LCancel := nil;
  end;
  FReader := nil;
end;

{ K70 push seam: register the sink, hand the blocking read to a PUMP thread,
  return immediately. From here the caller must NOT call NextDelta (push and
  pull are mutually exclusive) and instead resumes from OnStreamEnd.
  FPushed latches so a double StartPush is rejected rather than spawning two
  pumps reading the same pipe. }
function TLSSECompletion.StartPush(const ASink: ILLMDeltaSink;
  const APump: ILLMPumpSubmit): Boolean;
var
  Args: PPushArgs;
begin
  Result := False;
  if (ASink = nil) or (APump = nil) or FPushed or FCancelled then
    Exit;
  FPushed := True;
  New(Args);
  { self interface reference: refcount +1 for the pump's lifetime, dropped
    when the pump frees the Args record. }
  Args^.Comp := Self;
  Args^.Sink := ASink;
  APump.Submit(@LLMPumpProc, Args);
  Result := True;
end;

procedure LLMPumpProc(AData: Pointer);
var
  Args: PPushArgs;
  D: TStreamDelta;
  ErrAware: ISSEErrorAware;
  E: string;
  KeepGoing: Boolean;
begin
  Args := PPushArgs(AData);
  try
    { Same read+decode loop as NextDelta; output is pushed, not returned. }
    KeepGoing := True;
    while KeepGoing do
    begin
      if not Args^.Comp.NextDelta(D) then
        Break;
      KeepGoing := Args^.Sink.OnDelta(D);
    end;
    { K69: terminal error probe on EOF. A transport break must surface as an
      error and must never silently finalize the turn (see ISSEErrorAware). }
    E := '';
    ErrAware := nil;
    if (Args^.Comp.QueryInterface(ISSEErrorAware, ErrAware) = 0) then
    begin
      ErrAware.TerminalError(E);
      ErrAware := nil;
    end;
    { Liveness contract: OnStreamEnd exactly once. The turn resumes from
      here, so this must fire even when the pump was cut short by a cancel
      (NextDelta emits the cancel delta and then returns False). }
    Args^.Sink.OnStreamEnd(E);
  finally
    Args^.Comp := nil;
    Args^.Sink := nil;
    Dispose(Args);
  end;
end;

{ ── K3.1 TCompatAdapterBase 装配面单源 ─────────────────────────────── }

{ T3 构造/析构：快照锁与实例同生共死（refcount 归零进 Destroy 释锁） }
constructor TCompatAdapterBase.Create;
begin
  inherited Create;
  FLock := Mutex;
end;

destructor TCompatAdapterBase.Destroy;
begin
  { 只释锁：INativeMutex 置 nil 即归还；快照字段随实例释放，无需清零 }
  FLock := nil;
  inherited;
end;

{ T3 中央快照写：持锁原子落两字段，并发读永见完整快照（无撕裂/半更新） }
procedure TCompatAdapterBase.RecordLastRequest(const AReq: TLLMHttpRequest;
  const AJSON: string);
begin
  FLock.Acquire;
  try
    FLastRequest := AReq;
    FLastRequestJSON := AJSON;
  finally
    FLock.Release;
  end;
end;

function TCompatAdapterBase.GetLastRequestJSON: string;
begin
  FLock.Acquire;
  try
    Result := FLastRequestJSON;
  finally
    FLock.Release;
  end;
end;

function TCompatAdapterBase.GetLastRequest: TLLMHttpRequest;
begin
  FLock.Acquire;
  try
    Result := FLastRequest;
  finally
    FLock.Release;
  end;
end;

procedure TCompatAdapterBase.ApplySamplingExtras(
  const Options: TCompletionOptions);
begin
end;

procedure TCompatAdapterBase.EmergeSamplingExtras(var Eff: TCompletionOptions);
begin
end;

function TCompatAdapterBase.ClampMaxTokens(AMax: Integer): Integer;
begin
  Result := AMax;
end;

procedure TCompatAdapterBase.AssignCompletionMaxTokens(AMax: Integer);
begin
  FMaxTokens := ClampMaxTokens(AMax);
end;

function TCompatAdapterBase.ScriptedContentType: string;
begin
  if FStream then
    Result := 'text/event-stream'
  else
    Result := 'application/json';
end;

procedure TCompatAdapterBase.InitAssembly(const AModel, ABaseURL: string;
  AInitMaxTokens: Integer);
begin
  FModel := AModel;
  FDefaultModel := AModel;
  FBaseURL := ABaseURL;
  FStream := False;
  FTemperature := CTempUnset;
  FMaxTokens := AInitMaxTokens;
  FToolChoice := UnsetToolChoice;
  FTopP := CTopPUnset;
  FStop := nil;
  FTransport := nil;
  FMaxStreamRetries := 2;
  FStreamRetryBaseMs := 500;
  FAPIKey := '';
  FKeyEnvName := '';
  RecordLastRequest(EmptyLLMRequest, '');
end;

procedure TCompatAdapterBase.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

function TCompatAdapterBase.APIKey: string;
begin
  Result := FAPIKey;
end;

procedure TCompatAdapterBase.SetKeyEnvName(const AName: string);
begin
  FKeyEnvName := AName;
end;

function TCompatAdapterBase.RefreshAPIKey: Boolean;
var
  LNew: string;
begin
  Result := TryRefreshAPIKey(FKeyEnvName, FAPIKey, LNew);
  if Result then
    FAPIKey := LNew;
end;

procedure TCompatAdapterBase.RaiseStatusError(AStatus: Integer;
  const ABody: string; AHintMs: Int64);
var
  LE: ELLMError;
begin
  LE := MapHttpStatusToLLMError(AStatus, ABody, AHintMs);
  if (AStatus = 401) and (FKeyEnvName <> '') then
    LE.Message := LE.Message + ' (check ' + FKeyEnvName + ')';
  raise LE;
end;

procedure TCompatAdapterBase.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

procedure TCompatAdapterBase.SetModel(const AModel: string);
begin
  { 空串 = 回落装配基线（`/model default` 语义）；非空 = 显式选择。 }
  if AModel = '' then
    FModel := FDefaultModel
  else
    FModel := AModel;
end;

function TCompatAdapterBase.GetModel: string;
begin
  Result := FModel;
end;

procedure TCompatAdapterBase.SetReasoningEffort(const AEffort: string);
begin
  FReasoningEffort := AEffort;
end;

function TCompatAdapterBase.GetReasoningEffort: string;
begin
  Result := FReasoningEffort;
end;

procedure TCompatAdapterBase.SetStream(AStream: Boolean);
begin
  FStream := AStream;
end;

procedure TCompatAdapterBase.SetTemperature(ATemp: Double);
begin
  FTemperature := ATemp;
end;

procedure TCompatAdapterBase.SetMaxTokens(AMax: Integer);
begin
  FMaxTokens := ClampMaxTokens(AMax);
end;

procedure TCompatAdapterBase.SetToolChoice(const AChoice: TToolChoice);
begin
  FToolChoice := AChoice;
end;

procedure TCompatAdapterBase.SetTopP(ATopP: Double);
begin
  FTopP := ATopP;
end;

procedure TCompatAdapterBase.SetStop(const AStop: TStopSequences);
begin
  FStop := AStop;
end;

procedure TCompatAdapterBase.SetCompletionOptions(const Options: TCompletionOptions);
begin
  if Options.Model <> '' then
    FModel := Options.Model;
  FTemperature := Options.Temperature;
  AssignCompletionMaxTokens(Options.MaxTokens);
  if ToolChoiceIsSet(Options.ToolChoice) then
    FToolChoice := Options.ToolChoice;
  FTopP := Options.TopP;
  if Length(Options.Stop) > 0 then
    FStop := Options.Stop;
  if Options.ReasoningEffort <> '' then
    FReasoningEffort := Options.ReasoningEffort;
  ApplySamplingExtras(Options);
end;

function TCompatAdapterBase.EffectiveOptions(
  const Options: TCompletionOptions): TCompletionOptions;
begin
  Result := Options;
  if Result.Model = '' then
    Result.Model := FModel;
  if Result.ReasoningEffort = '' then
    Result.ReasoningEffort := FReasoningEffort;
  if not TemperatureIsSet(Result.Temperature) then
    Result.Temperature := FTemperature;
  if Result.MaxTokens <= 0 then
    Result.MaxTokens := FMaxTokens;
  if Result.MaxTokens <= 0 then
    Result.MaxTokens := ClampMaxTokens(Result.MaxTokens);
  if not ToolChoiceIsSet(Result.ToolChoice) then
    Result.ToolChoice := FToolChoice;
  if not TopPIsSet(Result.TopP) then
    Result.TopP := FTopP;
  if Length(Result.Stop) = 0 then
    Result.Stop := FStop;
  EmergeSamplingExtras(Result);
end;

procedure TCompatAdapterBase.SetTransport(const ATransport: ILLMTransport);
begin
  FTransport := ATransport;
end;

procedure TCompatAdapterBase.SetStreamRetryPolicy(AMaxRetries: Integer;
  ABaseMs: Int64);
begin
  if AMaxRetries < 0 then
    AMaxRetries := 0;
  FMaxStreamRetries := AMaxRetries;
  FStreamRetryBaseMs := ABaseMs;
end;

procedure TCompatAdapterBase.SetScriptedResponse(AStatus: Integer;
  const ABody: string);
begin
  FTransport := TScriptedLLMTransport.Create(AStatus, ABody,
    ScriptedContentType);
end;

procedure TCompatAdapterBase.ClearScriptedResponse;
begin
  FTransport := nil;
  RecordLastRequest(EmptyLLMRequest, '');
end;

function TCompatAdapterBase.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := ChatCompletionOpts(Messages, Tools, DefaultCompletionOptions);
end;

{ K70 generic push driver implementation: prefer the completion's native push
  face, else drive the shared pump body from here. }
function StartPushCompletion(const AComp: ILLMCompletion;
  const ASink: ILLMDeltaSink; const APump: ILLMPumpSubmit): Boolean;
var
  Native: ILLMCompletionPush;
  Args: PPushArgs;
begin
  Result := False;
  if (AComp = nil) or (ASink = nil) or (APump = nil) then
    Exit;
  { Native face first: the SSE completion owns its feeder, so letting it drive
    avoids one extra interface hop. QueryInterface returns 0 on success. }
  Native := nil;
  if (AComp.QueryInterface(ILLMCompletionPush, Native) = 0) then
  begin
    Result := Native.StartPush(ASink, APump);
    Native := nil;
    Exit;
  end;
  { Generic path: same pump body, driven from here. }
  New(Args);
  Args^.Comp := AComp;
  Args^.Sink := ASink;
  APump.Submit(@LLMPumpProc, Args);
  Result := True;
end;

end.
