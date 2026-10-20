unit code888.provider.openai;
{**
 * openai_compat 适配器（D28 / Phase 2）：Chat Completions 映射。
 * 门测：脚本化响应体（无公网）；解析 SSE / 非流式 → StreamDelta。
 * 禁止 uses FPC SysUtils / Classes；JSON 经 nextpas.core.json。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.agent.base,
  nextpas.core.agent.client.openai.encode,
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider,
  code888.provider.adaptercommon,
  code888.provider.coremapping,
  code888.provider.reqmapping,
  code888.provider.sse,
  code888.provider.transport;

type
  { K3.1：装配面继承 TCompatAdapterBase（key/env/baseURL/model/options/
    transport/scripted/重试泵单源）；本类仅留 ChatURL/BuildOutbound/
    ChatCompletionOpts/GetModels + 采样 extras（seed/penalties）协议差异。 }
  TOpenAICompatProvider = class(TCompatAdapterBase)
  private
    FSeed: Int64;
    FFrequencyPenalty: Double;
    FPresencePenalty: Double;
    function ChatURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    function BuildOutboundEff(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Eff: TCompletionOptions): TLLMHttpRequest;
  protected
    procedure ApplySamplingExtras(const Options: TCompletionOptions); override;
    procedure EmergeSamplingExtras(var Eff: TCompletionOptions); override;
  public
    constructor Create(const AModel: string = 'gpt-4o-mini');
    procedure SetSeed(ASeed: Int64);
    procedure SetFrequencyPenalty(AVal: Double);
    procedure SetPresencePenalty(AVal: Double);
    function ChatCompletionOpts(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion; override;
    function GetModels: specialize TArray<TLLMModel>; override;
  end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double = CTempUnset;
  AMaxTokens: Integer = 0): string; overload;
function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice): string; overload;
function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences): string; overload;
function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double): string; overload;
function ParseOpenAINonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
{ GW-T1：finish 词表（含 Gemini 原生大写回落）可测面；实现单源 MapOpenAIFinish }
function MapOpenAIFinish(const S: string): TFinishReason;
procedure EnsureOpenAICompatRegistered(const AModel: string = 'gpt-4o-mini');

implementation

uses
  nextpas.core.agent.client.openai.decode,
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  code888.provider.gateway;

type
  TToolBucket = record
    Index: Integer;
    Id: string;
    Name: string;
    { P8: 碎片用 Builder 累积，避免逐 chunk 字符串拼接 O(n²) }
    ArgsB: IStringBuilder;
    Started: Boolean;
    Ended: Boolean;
  end;
  TToolBucketArray = array of TToolBucket;

type
  { K63 真流式：SSE payload → StreamDelta 单引擎。整包 ParseOpenAISSE 与
    活流 TOPenAILSSECompletion 共用，保证两路逐 delta 等价。
    扣帧规则：message_end 落定后可能仍被 include_usage 尾包回填 usage，
    Finish 定稿前 TakeNext 不吐该尾帧——活流观察者看到的 usage 与整包一致。
    Handle False = 流中止（mid-stream error 帧 → sdkError 已入列；
    chunk json 错 → 合成 sdkError）。中止后 Finish 只封口不合成 end，
    与整包版 error 帧 Exit 语义对齐。
    锚三家：codex codex-api / grok-build sampler eventsource_stream、
    opencode tool-stream.ts 均 chunk 消费，无一家整包缓冲。 }
  TOPenAIStreamMapper = class(TSSEDeltaMapperBase)
  private
    FBuckets: TToolBucketArray;
    FSawEnd: Boolean;
    FPendingUsage: TTokenUsage;
    FHasPendingUsage: Boolean;
    FPendingFinish: TFinishReason;
    FHasPendingFinish: Boolean;
    FAll: TStreamDeltaArray;
    FCount: Integer;
    FReported: Integer;
    FHoldTail: Boolean;   { 尾帧 message_end 暂扣待 include_usage 回填 }
    FErr: string;
    FStopped: Boolean;    { Handle False 后置位；Finish 不再合成 }
    FSealed: Boolean;
    FStreamError: Boolean;{ True=error 帧中止（整包 Result=True）；False=json 错 }
    procedure Emit(const D: TStreamDelta);
  public
    constructor Create;
    { 喂一个 data payload（JSON 文本）；False = 流应中止 }
    function Handle(const APayload: string): Boolean; override;
    { EOF / [DONE] 收束：合成缺失 end、回填 usage；幂等 }
    procedure Finish; override;
    { 取走已定稿前缀的下一个 delta；无货返回 False }
    function TakeNext(out Delta: TStreamDelta): Boolean; override;
    procedure SynthError(const ACode, AMsg: string); override;
    property Err: string read FErr;
    property StreamError: Boolean read FStreamError;
  end;

  { K63 活流 completion：feeder+reader+mapper 泵。边读边解、逐 delta 吐出；
    Cancel 语义与 TBufferedCompletion 一致（frCancelled 收束一次）。
    语义偏差（已记录）：mid-stream 错误缓冲版走 raise，活流版以 sdkError
    delta 收束后 False——观察者可先收到部分内容再收错误。 }
  TOPenAILSSECompletion = class(TLSSECompletion)
  public
    constructor Create(const AReader: IReader); reintroduce;
  end;

{ 流累积器单源 8x2 追加（Emit/Flush/ParseSSE 三处共用；与
  anthropic/responses mapper 同形，跨仓收敛备忘：协议分支仍各家私有，
  仅队列增长在此单源；const D 零拷贝入列，仅记录移动） }
procedure AccPushOpenAIDelta(var Acc: TStreamDeltaArray; var N: Integer;
  const D: TStreamDelta);
begin
  if N = Length(Acc) then
    if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
  Acc[N] := D;
  Inc(N);
end;

{ Build* 单一入口：TCompletionOptions 为唯一 Options 记录（const 零拷贝；
  公开 4x overload 仅组装 Options 直达此处，不再链式转发） }
function BuildOpenAIChatRequestJSONCore(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; const Options: TCompletionOptions): string;
{ R3d：域模型经 reqmapping 译为 core 请求记录，JSON 装配归 core 编码器
  （penalties/thinking 经反哺位保住；stream 全家 true-only 非流省略；
  system 由编码器合并去重单条首发；o1/o3/gpt-5 前缀改 max_completion_tokens） }
var
  Req: nextpas.core.agent.base.TCompletionRequest;
begin
  Req := NewChatCoreRequest(Messages, Tools, AModel, Options.Temperature,
    Options.TopP, Options.MaxTokens, Options.Seed,
    Options.FrequencyPenalty, Options.PresencePenalty,
    Options.Stop, Options.ToolChoice);
  { T-23：实例级 effort 经 EffectiveOptions 合并到请求；core openai 编码器
    在枚举命中时走枚举、否则原串透传（厂商自定义档位如 minimal/xhigh 不丢） }
  if Options.ReasoningEffort <> '' then
    Req := Req.WithReasoningEffortRaw(Options.ReasoningEffort);
  Result := nextpas.core.agent.client.openai.encode.EncodeOpenAIRequest(
    Req, AStream);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer): string;
var
  Opts: TCompletionOptions;
begin
  Opts := DefaultCompletionOptions;
  Opts.Temperature := ATemperature;
  Opts.MaxTokens := AMaxTokens;
  Result := BuildOpenAIChatRequestJSONCore(Messages, Tools, AModel,
    AStream, Opts);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice): string;
var
  Opts: TCompletionOptions;
begin
  Opts := DefaultCompletionOptions;
  Opts.Temperature := ATemperature;
  Opts.MaxTokens := AMaxTokens;
  Opts.ToolChoice := AToolChoice;
  Result := BuildOpenAIChatRequestJSONCore(Messages, Tools, AModel,
    AStream, Opts);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences): string;
var
  Opts: TCompletionOptions;
begin
  Opts := DefaultCompletionOptions;
  Opts.Temperature := ATemperature;
  Opts.MaxTokens := AMaxTokens;
  Opts.ToolChoice := AToolChoice;
  Opts.TopP := ATopP;
  Opts.Stop := AStop;
  Result := BuildOpenAIChatRequestJSONCore(Messages, Tools, AModel,
    AStream, Opts);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double): string;
var
  Opts: TCompletionOptions;
begin
  Opts := DefaultCompletionOptions;
  Opts.Temperature := ATemperature;
  Opts.MaxTokens := AMaxTokens;
  Opts.ToolChoice := AToolChoice;
  Opts.TopP := ATopP;
  Opts.Stop := AStop;
  Opts.Seed := ASeed;
  Opts.FrequencyPenalty := AFrequencyPenalty;
  Opts.PresencePenalty := APresencePenalty;
  Result := BuildOpenAIChatRequestJSONCore(Messages, Tools, AModel,
    AStream, Opts);
end;

function MapOpenAIFinish(const S: string): TFinishReason;
var
  L: string;
begin
  L := LowerCase(S);
  if (L = 'stop') or (L = '') then
    Result := frStop
  else if L = 'length' then
    Result := frLength
  else if L = 'tool_calls' then
    Result := frToolCalls
  else if L = 'content_filter' then
    Result := frContentFilter
  else
    { GW-T1: Gemini finish 词表回落——compat 形代装收到的 Gemini 原生串
      （SAFETY/RECITATION/BLOCKLIST 等大写）经 ClassifyGeminiError 消费，
      不立第二映射表；未知仍 frUnknown。 }
    Result := ClassifyGeminiError(S, '');
end;

function ExtractOpenAIErrorFields(const Root: TJsonValue;
  out Code, Msg: string): Boolean;
var
  E: TJsonValue;
begin
  Result := False;
  Code := '';
  Msg := '';
  if not Root.IsObject then
    Exit;
  if not Root.ObjectHas('error') then
    Exit;
  E := Root.ObjectGet('error');
  if E.IsStr then
  begin
    Msg := ViewToStr(E.AsStr);
    Result := Msg <> '';
    Exit;
  end;
  if not E.IsObject then
    Exit;
  Msg := ViewToStr(E.ObjectGet('message').AsStr);
  Code := ViewToStr(E.ObjectGet('type').AsStr);
  if Code = '' then
    Code := ViewToStr(E.ObjectGet('code').AsStr);
  if (Msg = '') and (Code = '') then
    Msg := 'openai stream error';
  Result := True;
end;

{ 用量唯一口径：流式经 core OpenAIFillUsage 取 core 用量，再经
  CoreUsageToCode888Usage 转码（Total=Input+Output 重算，不沿用
  上游 total verbatim；NonCached/cache 拆分与非流 CoreDecode 一致） }
function MapOpenAIUsage(const Usage: TJsonValue; out U: TTokenUsage): Boolean;
var
  CoreU: nextpas.core.agent.base.TTokenUsage;
  HasU: Boolean;
begin
  Result := False;
  U := EmptyUsage;
  if not Usage.IsObject then
    Exit;
  OpenAIFillUsage(Usage, CoreU);
  CoreUsageToCode888Usage(CoreU, U, HasU);
  if not HasU then
  begin
    U := EmptyUsage;
    Exit(False);
  end;
  Result := True;
end;

function ParseOpenAINonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  D: TStreamDelta;
  ErrCode, ErrMsg: string;
begin
  Result := False;
  Err := '';
  Acc := nil;
  Doc := JsonParse(Body);
  if Doc.HasError then
  begin
    Err := 'openai json parse error';
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    Err := 'openai root not object';
    Exit;
  end;
  if ExtractOpenAIErrorFields(Root, ErrCode, ErrMsg) then
  begin
    { 非流 200 + error 对象：仍产出 sdkError }
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := ErrCode;
    if D.ErrorCode = '' then
      D.ErrorCode := 'openai_error';
    D.ErrorMessage := ErrMsg;
    if D.ErrorMessage = '' then
      D.ErrorMessage := ErrCode;
    D.Done := True;
    SetLength(Acc, 1);
    Acc[0] := D;
    Err := D.ErrorMessage;
    Result := True;
    Exit;
  end;
  { 成功体：core 编解码单一真相源（R3），经桥转 delta }
  Result := CoreDecodeOpenAINonStream(Body, Acc, Err);
end;

function FindOrAddBucket(var Buckets: TToolBucketArray; AIndex: Integer): Integer;
var
  I, N: Integer;
begin
  for I := 0 to High(Buckets) do
    if Buckets[I].Index = AIndex then
      Exit(I);
  N := Length(Buckets);
  SetLength(Buckets, N + 1);
  Buckets[N].Index := AIndex;
  Buckets[N].Id := '';
  Buckets[N].Name := '';
  Buckets[N].ArgsB := MakeStringBuilder(256);
  Buckets[N].Started := False;
  Buckets[N].Ended := False;
  Result := N;
end;

procedure FlushOpenToolBuckets(var Acc: TStreamDeltaArray; var N: Integer;
  var Buckets: TToolBucketArray);
var
  I: Integer;
  D: TStreamDelta;
begin
  for I := 0 to High(Buckets) do
  begin
    if Buckets[I].Started and (not Buckets[I].Ended) then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := Buckets[I].Id;
      D.ToolName := Buckets[I].Name;
      D.ToolIndex := Buckets[I].Index;
      D.ToolInput := TOwnedJson(Buckets[I].ArgsB.ToString);
      AccPushOpenAIDelta(Acc, N, D);
      Buckets[I].Ended := True;
    end;
  end;
end;

{ ---- K63 TOPenAIStreamMapper ---- }

constructor TOPenAIStreamMapper.Create;
begin
  inherited Create;
  FBuckets := nil;
  FSawEnd := False;
  FPendingUsage := EmptyUsage;
  FHasPendingUsage := False;
  FPendingFinish := frStop;
  FHasPendingFinish := False;
  FAll := nil;
  FCount := 0;
  FReported := 0;
  FHoldTail := False;
  FErr := '';
  FStopped := False;
  FSealed := False;
  FStreamError := False;
end;

procedure TOPenAIStreamMapper.Emit(const D: TStreamDelta);
begin
  AccPushOpenAIDelta(FAll, FCount, D);
  FHoldTail := False; { 新帧入列后旧尾不再可能回填 }
end;

procedure TOPenAIStreamMapper.SynthError(const ACode, AMsg: string);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkError;
  D.ErrorCode := ACode;
  if D.ErrorCode = '' then
    D.ErrorCode := 'openai_error';
  D.ErrorMessage := AMsg;
  D.Done := True;
  Emit(D);
  FHoldTail := False; { 错误帧即流尾，立即可吐 }
  FStopped := True;
end;

function TOPenAIStreamMapper.Handle(const APayload: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Choices, Choice, Delta, Usage, TCalls, TC, Fn: TJsonValue;
  Frag, Reason, Tid, TName, TArgs, ErrCode, ErrMsg: string;
  J, Bi, TIdx: Integer;
  D: TStreamDelta;
  ChunkUsage: TTokenUsage;
begin
  Result := True;
  Doc := JsonParse(APayload);
  if Doc.HasError then
  begin
    FErr := 'openai sse chunk json error';
    SynthError('protocol_malformed', FErr);
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  { mid-stream error 帧 → sdkError（对标 opencode / 官方 error object） }
  if ExtractOpenAIErrorFields(Root, ErrCode, ErrMsg) then
  begin
    FErr := ErrMsg;
    if FErr = '' then
      FErr := ErrCode;
    FStreamError := True;
    SynthError(ErrCode, ErrMsg);
    Exit(False);
  end;
  { usage 可出现在任意 chunk（含 include_usage 尾包）；后写覆盖 }
  Usage := Root.ObjectGet('usage');
  if MapOpenAIUsage(Usage, ChunkUsage) then
  begin
    FPendingUsage := ChunkUsage;
    FHasPendingUsage := True;
  end;
  Choices := Root.ObjectGet('choices');
  if Choices.IsArray and (Choices.ArrayLen > 0) then
  begin
    Choice := Choices.ArrayGet(0);
    Delta := Choice.ObjectGet('delta');
    Frag := ViewToStr(Delta.ObjectGet('reasoning_content').AsStr);
    if Frag <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkThinkingDelta;
      D.Text := Frag;
      Emit(D);
    end;
    Frag := ViewToStr(Delta.ObjectGet('content').AsStr);
    if Frag <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkTextDelta;
      D.Text := Frag;
      Emit(D);
    end;
    { tool_calls[] index buckets — 多 index 并行；拼装在适配器内，不执行 }
    TCalls := Delta.ObjectGet('tool_calls');
    if TCalls.IsArray then
    begin
      for J := 0 to Integer(TCalls.ArrayLen) - 1 do
      begin
        TC := TCalls.ArrayGet(UInt32(J));
        if TC.ObjectHas('index') then
          TIdx := Integer(TC.ObjectGet('index').AsInt)
        else
          TIdx := J;
        Bi := FindOrAddBucket(FBuckets, TIdx);
        Tid := ViewToStr(TC.ObjectGet('id').AsStr);
        if Tid <> '' then
          FBuckets[Bi].Id := Tid;
        Fn := TC.ObjectGet('function');
        TArgs := '';
        if Fn.IsObject then
        begin
          TName := ViewToStr(Fn.ObjectGet('name').AsStr);
          if TName <> '' then
            FBuckets[Bi].Name := TName;
          TArgs := ViewToStr(Fn.ObjectGet('arguments').AsStr);
          if TArgs <> '' then
            FBuckets[Bi].ArgsB.AppendStr(TArgs);
        end;
        if not FBuckets[Bi].Started then
        begin
          if (FBuckets[Bi].Id <> '') or (FBuckets[Bi].Name <> '') then
          begin
            D := EmptyStreamDelta;
            D.Kind := sdkToolUseStart;
            D.ToolId := FBuckets[Bi].Id;
            D.ToolName := FBuckets[Bi].Name;
            D.ToolIndex := FBuckets[Bi].Index;
            Emit(D);
            FBuckets[Bi].Started := True;
          end;
        end;
        if TArgs <> '' then
        begin
          D := EmptyStreamDelta;
          D.Kind := sdkToolUseDelta;
          D.ToolId := FBuckets[Bi].Id;
          D.ToolName := FBuckets[Bi].Name;
          D.ToolIndex := FBuckets[Bi].Index;
          D.ToolArgsFrag := TArgs;
          Emit(D);
        end;
      end;
    end;
    Reason := ViewToStr(Choice.ObjectGet('finish_reason').AsStr);
    if Reason <> '' then
    begin
      FPendingFinish := MapOpenAIFinish(Reason);
      FHasPendingFinish := True;
      FlushOpenToolBuckets(FAll, FCount, FBuckets);
      D := EmptyStreamDelta;
      D.Kind := sdkMessageEnd;
      D.FinishReason := FPendingFinish;
      D.Done := True;
      if FHasPendingUsage then
      begin
        D.HasUsage := True;
        D.Usage := FPendingUsage;
      end;
      Emit(D);
      { include_usage 尾包仍可能回填本帧 usage：暂扣待定稿 }
      FHoldTail := True;
      FSawEnd := True;
    end;
  end
  else if FHasPendingUsage and FSawEnd and (FCount > 0) and
    (FAll[FCount - 1].Kind = sdkMessageEnd) then
  begin
    { 尾包只有 usage（stream_options.include_usage）：回填暂扣的 message_end }
    FAll[FCount - 1].HasUsage := True;
    FAll[FCount - 1].Usage := FPendingUsage;
  end;
end;

procedure TOPenAIStreamMapper.Finish;
var
  D: TStreamDelta;
begin
  if FSealed then
    Exit;
  FSealed := True;
  if FStopped then
    Exit; { 中止流不合成 end，与整包版 error 帧 Exit 语义对齐 }
  if not FSawEnd then
  begin
    FlushOpenToolBuckets(FAll, FCount, FBuckets);
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    if FHasPendingFinish then
      D.FinishReason := FPendingFinish
    else
      D.FinishReason := frStop;
    D.Done := True;
    if FHasPendingUsage then
    begin
      D.HasUsage := True;
      D.Usage := FPendingUsage;
    end;
    Emit(D);
  end
  else if FHasPendingUsage and (FCount > 0) and (FAll[FCount - 1].Kind = sdkMessageEnd) and
    (not FAll[FCount - 1].HasUsage) then
  begin
    FAll[FCount - 1].HasUsage := True;
    FAll[FCount - 1].Usage := FPendingUsage;
  end;
  FHoldTail := False; { 定稿：含尾帧全部可吐 }
end;

function TOPenAIStreamMapper.TakeNext(out Delta: TStreamDelta): Boolean;
var
  Limit: Integer;
begin
  Limit := FCount;
  if FHoldTail then
    Dec(Limit);
  if FReported < Limit then
  begin
    Delta := FAll[FReported];
    Inc(FReported);
    Result := True;
  end
  else
  begin
    Delta := EmptyStreamDelta;
    Result := False;
  end;
end;

{ ---- K63 TOPenAILSSECompletion ---- }

constructor TOPenAILSSECompletion.Create(const AReader: IReader);
var
  M: TOPenAIStreamMapper;
begin
  M := TOPenAIStreamMapper.Create;
  inherited Create(AReader, M, sseDoneTerminate);
end;

function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  M: TOPenAIStreamMapper;
  Payloads: TSSEDataArray;
  I, N: Integer;
  D: TStreamDelta;
begin
  { K63：整包路径委托同一 mapper 引擎（与活流逐 delta 等价）。
    error 帧 → StreamError=True（Result 保持 True，Acc 以 sdkError 收尾，
    调用方 AccHasSdkError raise）；chunk json 错 → Result=False（raise）。 }
  M := TOPenAIStreamMapper.Create;
  try
    Payloads := ParseSSEDataPayloads(Body);
    Result := True;
    for I := 0 to High(Payloads) do
      if not M.Handle(Payloads[I]) then
      begin
        Result := M.StreamError;
        Break;
      end;
    M.Finish;
    Err := M.Err;
    N := 0;
    SetLength(Acc, 0);
    while M.TakeNext(D) do
      AccPushOpenAIDelta(Acc, N, D);
    SetLength(Acc, N);
  finally
    M.Free;
  end;
end;

{ K64：DrainReaderText 收敛至 adaptercommon（双适配器活流共用） }

constructor TOpenAICompatProvider.Create(const AModel: string);
begin
  inherited Create;
  InitAssembly(AModel, 'https://api.openai.com/v1', 0);
  FSeed := CSeedUnset;
  FFrequencyPenalty := CPenaltyUnset;
  FPresencePenalty := CPenaltyUnset;
end;

procedure TOpenAICompatProvider.ApplySamplingExtras(
  const Options: TCompletionOptions);
begin
  FSeed := Options.Seed;
  FFrequencyPenalty := Options.FrequencyPenalty;
  FPresencePenalty := Options.PresencePenalty;
end;

procedure TOpenAICompatProvider.EmergeSamplingExtras(var Eff: TCompletionOptions);
begin
  if not SeedIsSet(Eff.Seed) then
    Eff.Seed := FSeed;
  if not PenaltyIsSet(Eff.FrequencyPenalty) then
    Eff.FrequencyPenalty := FFrequencyPenalty;
  if not PenaltyIsSet(Eff.PresencePenalty) then
    Eff.PresencePenalty := FPresencePenalty;
end;

procedure TOpenAICompatProvider.SetSeed(ASeed: Int64);
begin
  FSeed := ASeed;
end;

procedure TOpenAICompatProvider.SetFrequencyPenalty(AVal: Double);
begin
  FFrequencyPenalty := AVal;
end;

procedure TOpenAICompatProvider.SetPresencePenalty(AVal: Double);
begin
  FPresencePenalty := AVal;
end;

function TOpenAICompatProvider.ChatURL: string;
begin
  Result := JoinProviderBaseURL(FBaseURL, 'https://api.openai.com/v1',
    '/chat/completions');
end;

function TOpenAICompatProvider.BuildOutbound(const Messages: array of TMessage;
  const Tools: array of TToolSpec): TLLMHttpRequest;
begin
  { 旧入口保留作薄转发：实例组装默认成 Eff 后走 Eff 版（防未知外部调用者） }
  Result := BuildOutboundEff(Messages, Tools,
    EffectiveOptions(DefaultCompletionOptions));
end;

function TOpenAICompatProvider.BuildOutboundEff(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Eff: TCompletionOptions): TLLMHttpRequest;
begin
  Result := EmptyLLMRequest;
  Result.Method := 'POST';
  Result.URL := ChatURL;
  Result.ContentType := 'application/json';
  { T-23：Eff 是 EffectiveOptions 的终值（含实例级 model/effort），直接交给
    Core 单入口——若再走旧多参重载会丢掉 ReasoningEffort（本单修正）。 }
  Result.Body := BuildOpenAIChatRequestJSONCore(Messages, Tools, Eff.Model,
    FStream, Eff);
  RecordLastRequest(Result, Result.Body);
  if FAPIKey <> '' then
    AppendLLMHeader(Result.Headers, 'Authorization', 'Bearer ' + FAPIKey);
  AppendLLMHeader(Result.Headers, 'Content-Type', 'application/json');
end;

function TOpenAICompatProvider.ChatCompletionOpts(const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
var
  Acc: TStreamDeltaArray;
  Err, ECode, EMsg: string;
  Ok: Boolean;
  Req: TLLMHttpRequest;
  Resp: TLLMHttpResponse;
  Eff: TCompletionOptions;
  RetryMs: Int64;
  GrokHint: Integer; { GW-T1: Grok x-should-retry 提示（-1=缺席沿状态语义；0=一票否决） }
  ST: ILLMStreamTransport;
  StStatus: Integer;
  StReader: IReader;
  LAuthRefreshed: Boolean; { B8 整包 401 单次守卫（共享 AuthRefreshOnce） }
begin
  if FTransport = nil then
    raise ELLMError.CreateEx(lecTransport,
      'openai_compat: no transport; SetTransport or SetScriptedResponse');
  Eff := EffectiveOptions(Options);
  Req := BuildOutboundEff(Messages, Tools, Eff);
  RecordLastRequest(Req, Req.Body);
  { K63 真流式：transport 支持 OpenSSE 且开流 → 活读直通，不经整包缓冲。
    Scripted/Mock transport 不挂 OpenSSE，自然落回缓冲路径（既有测试零回归）。
    K74：非 200 时 Retry-After 头经读侧 ISSERetryHint 透出（http.OpenSSE
    非 200 确定性收敛）。 }
  if FStream and (FTransport.QueryInterface(ILLMStreamTransport, ST) = 0) then
  begin
    { K70/B8 共享重试泵（adaptercommon.OpenStreamWithRetry）：头前有界重试
      （发起失败/429·5xx，全新管道）+ 401 单次刷新就地补头（不占预算）；
      头后中断由泵 K69 诚实失败，绝不重试。线协议差异保留在 mapper 内。 }
    OpenStreamWithRetry(ST, Req, FAPIKey, FKeyEnvName,
      FMaxStreamRetries, FStreamRetryBaseMs, True, StStatus, StReader);
    RecordLastRequest(Req, Req.Body);
    Result := TOPenAILSSECompletion.Create(StReader);
    Exit;
  end;
  Resp := FTransport.RoundTrip(Req);
  if Resp.Status = 401 then
  begin
    { B8 整包 401 共享守卫：刷新出新 key → 重建请求再打一次（单次） }
    LAuthRefreshed := False;
    if AuthRefreshOnce(LAuthRefreshed, FKeyEnvName, FAPIKey) then
    begin
      Req := BuildOutboundEff(Messages, Tools, Eff);
      RecordLastRequest(Req, Req.Body);
      Resp := FTransport.RoundTrip(Req);
    end;
  end;
  if Resp.Status <> 200 then
  begin
    RetryMs := ParseRetryAfterMs(Resp.Headers);
    GrokHint := ParseGrokShouldRetryHint(Resp.Headers);
    if (GrokHint = 0) and LLMStatusIsRetryable(Resp.Status) then
      raise ELLMError.CreateEx(lecOther,
        'HTTP ' + IntToStr(Resp.Status) + ': grok should_retry=false veto');
    RaiseStatusError(Resp.Status, Resp.Body, RetryMs);
  end;
  if FStream then
    Ok := ParseOpenAISSE(Resp.Body, Acc, Err)
  else
    Ok := ParseOpenAINonStream(Resp.Body, Acc, Err);
  if not Ok then
    raise ELLMError.CreateEx(lecProtocolMalformed, Err);
  if AccHasSdkError(Acc, ECode, EMsg) then
    raise ELLMError.CreateEx(lecProtocolMalformed, EMsg);
  Result := TBufferedCompletion.Create(Acc);
end;

function TOpenAICompatProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := FModel;
  Result[0].DisplayName := 'OpenAI Compat: ' + FModel;
end;

procedure EnsureOpenAICompatRegistered(const AModel: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('openai_compat') then
    Exit;
  P := TOpenAICompatProvider.Create(AModel);
  RegisterProvider('openai_compat', P);
  RegisterProvider('openai', P);
end;

end.
