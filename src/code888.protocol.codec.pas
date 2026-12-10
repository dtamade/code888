unit code888.protocol.codec;
{**
 * protocol.codec — 域类型 JSON 编解码（经 nextpas.core.json）。
 * 仅依赖 types；Try* 失败返 False+Err，不抛业务异常为主路径。
 * Message 附带事件构造（MessageToJSON 复用）收敛本单元防漂移。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.reader,
  nextpas.core.json.span,
  nextpas.core.json.token,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text.escape,
  nextpas.core.text.number,
  nextpas.core.text.scan,
  nextpas.core.text.view,
  code888.protocol.types;

{ R824 json 解析失败文面单源（TryPartFromJSON 自持解析腿 +
  TryParseRootObject 公共前奏腿两处手写；改词须两改；
  叶常量唯一文本环，门测同词钉住）。 }
const
  kJsonParseErrorText = 'json parse error';

{ S8: ToolCapabilities 编解码（JSON 对象） }
function ToolCapabilitiesToJSON(const C: TToolCapabilities): string;
function TryToolCapabilitiesFromJSON(const Json: string;
  out C: TToolCapabilities): Boolean;

function MessageToJSON(const M: TMessage): string;
function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean;

function PartToJSON(const P: TPart): string;
function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean;

function EventToJSON(const E: TEvent): string;
function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean;

{ T-11 装载热路视图入口（零中间串；语义与 *FromJSON 逐字段同）。
  与 *FromJSON 的唯一差别：payload / input / output / metadata 这类
  「自持 JSON 文本」字段取**原文切片**而非 `JsonStringify` 规整串——
  同语义（解析方再解析结果一致）、零序列化成本。事件装载按行切片直喂。 }
function TryMessageFromView(const Json: TStringView; out M: TMessage;
  out Err: string): Boolean;
function TryPartFromView(const Json: TStringView; out P: TPart;
  out Err: string): Boolean;
function TryEventFromView(const Line: TStringView; out E: TEvent;
  out Err: string): Boolean;

{ T-11 流式装载入口：只做信封词法 + payload 跨度定位，字段零拷贝。
  与 TryEventFromView 共用同一信封扫描核（ScanEventEnvelope），故接受域
  逐字节一致；调用方在行文本存活期内消费 payload 视图。 }
type
  TEventEnvelopeView = record
    KindId: TEventKindId;
    Payload: TStringView;
    HasPayload: Boolean;
    Id: TStringView;
    IdKind: TJsonTokenKind;
    Ts: TStringView;
    TsKind: TJsonTokenKind;
    Source: TStringView;
    SourceKind: TJsonTokenKind;
    Kind: TStringView;
    KindKind: TJsonTokenKind;
  end;

function TryEventEnvelopeFromView(const Line: TStringView;
  out AEnv: TEventEnvelopeView; out Err: string): Boolean;

{ 单层对象标量字段浅读（跨度走法）：供 marker / bind 这类 1~2 字段 payload
  使用，免每次一次 DOM 建树。返回 False = JSON 结构坏或根非对象（与
  `JsonParse(...).HasError` 同域）；键缺失或类型不符时出参为默认值
  （与 `ObjectGet(k).AsStr/AsInt` 同语义）。 }
function TryJsonObjectStrField(const AJson: TStringView; const AKey: string;
  out AVal: string): Boolean;
function TryJsonObjectIntField(const AJson: TStringView; const AKey: string;
  out AVal: Int64): Boolean;

function StreamDeltaToJSON(const D: TStreamDelta): string;
function TryStreamDeltaFromJSON(const Json: string; out D: TStreamDelta;
  out Err: string): Boolean;

function ToolSpecToJSON(const S: TToolSpec): string;
function TryToolSpecFromJSON(const Json: string; out S: TToolSpec;
  out Err: string): Boolean;

function ToolCallToJSON(const C: TToolCall): string;
function ToolResultToJSON(const R: TToolResult): string;

function MakeMessageAppendedEvent(const AId, ATs, ASource: string;
  const M: TMessage): TEvent;
function MakeSessionStateEvent(const AId, ATs, ASource, AStateJson: string): TEvent;

implementation

uses
  nextpas.core.base,
  code888.protocol.filechanges;

{ P9: Try*FromJSON 公共前奏——解析 + 根必须为对象（收敛全部重复样板：
  capabilities / delta / toolspec）。ADoc 经 out 交还调用方保持存活——
  Root 指向 Doc 树，Doc 释放则悬垂。前置 forward 让早段消费者
  （TryToolCapabilitiesFromJSON）也能复用，避免第二套 JsonParse+IsObject。 }
function TryParseRootObject(const Json, AName: string; out ADoc: IJsonDocument;
  out Root: TJsonValue; out Err: string): Boolean; forward;

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

{ codec-local string adapter over types.JsonObjOrEmpty (single semantic
  source stays in types; this only fixes the string type for RawJson emit). }
function RawOrEmptyObject(const Raw: TOwnedJson): string;
begin
  Result := string(code888.protocol.types.JsonObjOrEmpty(Raw));
end;

{ ── S8: ToolCapabilities 编解码 ────────────────────────────────────────── }

function ToolCapabilitiesToJSON(const C: TToolCapabilities): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('parallel'); B.Bool(C.Parallel);
  B.Key('idempotent'); B.Bool(C.Idempotent);
  B.Key('needs_confirm'); B.Bool(C.NeedsConfirm);
  B.Key('timeout'); B.Int(C.Timeout);
  B.Key('streamable'); B.Bool(C.Streamable);
  B.Key('is_read_only'); B.Bool(C.IsReadOnly);
  B.EndObject;
  Result := B.ToString;
end;

function TryToolCapabilitiesFromJSON(const Json: string;
  out C: TToolCapabilities): Boolean;
var
  Doc: IJsonDocument;
  V, F: TJsonValue;
  LErr: string;
begin
  C := DefaultToolCapabilities;
  { 审计 L0#2：复用同单元公共前奏（解析+根对象+错误文面单源），
    零第二套 JsonParse 样板；无 Err 出参故忽略 LErr，行为逐字不变。 }
  if not TryParseRootObject(Json, 'capabilities', Doc, V, LErr) then
    Exit(False);

  F := V.ObjectGet('parallel');
  if F.IsValid and F.IsBool then C.Parallel := F.AsBool;
  F := V.ObjectGet('idempotent');
  if F.IsValid and F.IsBool then C.Idempotent := F.AsBool;
  F := V.ObjectGet('needs_confirm');
  if F.IsValid and F.IsBool then C.NeedsConfirm := F.AsBool;
  F := V.ObjectGet('timeout');
  if F.IsValid and (F.Kind in [jnkInt]) then C.Timeout := F.AsInt;
  F := V.ObjectGet('streamable');
  if F.IsValid and F.IsBool then C.Streamable := F.AsBool;
  F := V.ObjectGet('is_read_only');
  if F.IsValid and F.IsBool then C.IsReadOnly := F.AsBool;

  Result := True;
end;

{ ── 编解码内部 ───────────────────────────────────────────────────────── }

function BudgetToBuilder(B: IJsonBuilder; const Bud: TBudget): Boolean;
begin
  B.BeginObject;
  B.Key('tokens_used'); B.Int(Bud.TokensUsed);
  B.Key('tokens_limit'); B.Int(Bud.TokensLimit);
  B.Key('tools_used'); B.Int(Bud.ToolsUsed);
  B.Key('tools_limit'); B.Int(Bud.ToolsLimit);
  B.EndObject;
  Result := True;
end;

function UsageToBuilder(B: IJsonBuilder; const U: TTokenUsage): Boolean;
begin
  B.BeginObject;
  B.Key('input_tokens'); B.Int(U.InputTokens);
  B.Key('output_tokens'); B.Int(U.OutputTokens);
  B.Key('total_tokens'); B.Int(U.TotalTokens);
  B.Key('non_cached_input_tokens'); B.Int(U.NonCachedInputTokens);
  B.Key('cache_read_input_tokens'); B.Int(U.CacheReadInputTokens);
  B.Key('cache_write_input_tokens'); B.Int(U.CacheWriteInputTokens);
  B.Key('reasoning_tokens'); B.Int(U.ReasoningTokens);
  { T-P9：0=未知不上送（缺键即0，旧快照兼容） }
  if U.CostNanos <> 0 then
  begin
    B.Key('cost_nanos'); B.Int(U.CostNanos);
  end;
  B.EndObject;
  Result := True;
end;

{ codec 内部复用：ToolCall 字段发射单点，Part/Call 共用防漂移 }
procedure EmitToolCallFields(B: IJsonBuilder; const C: TToolCall);
begin
  B.Key('id'); B.Str(C.Id);
  B.Key('name'); B.Str(C.Name);
  B.Key('input'); B.RawJson(RawOrEmptyObject(C.Input));
  { R924：仅坏参数时上送（旧存档无此键 → 默认空，逐字节兼容）。 }
  if C.InputError <> '' then
  begin
    B.Key('input_error'); B.Str(C.InputError);
  end;
  B.Key('status'); B.Str(ToolStatusToStr(C.Status));
end;

function ToolCallToBuilder(B: IJsonBuilder; const C: TToolCall): Boolean;
begin
  B.BeginObject;
  EmitToolCallFields(B, C);
  B.EndObject;
  Result := True;
end;

procedure EmitToolResultFields(B: IJsonBuilder; const R: TToolResult);
var
  Err: string;
begin
  if not ValidateFileChangesJSON(R.FileChanges, Err) then
    raise EInvalidArgument.Create(Err);
  B.Key('id'); B.Str(R.Id);
  B.Key('ok'); B.Bool(R.Ok);
  B.Key('body_kind'); B.Str(ToolResultBodyKindToStr(R.BodyKind));
  case R.BodyKind of
    trbJson:
      begin
        B.Key('output');
        B.RawJson(RawOrEmptyObject(R.Output));
      end;
    trbText:
      begin
        B.Key('text');
        B.Str(R.Text);
      end;
    trbError:
      begin
        { error 统一在下方条件发射（对齐 PartToBuilder，Ok=true+Error 非空不丢） }
      end;
  end;
  if (R.Error <> '') or (R.BodyKind = trbError) then
  begin
    B.Key('error');
    B.Str(R.Error);
  end;
  if R.FileChanges <> '' then
  begin
    B.Key('file_changes'); B.RawJson(string(R.FileChanges));
  end;
end;

function ToolResultToBuilder(B: IJsonBuilder; const R: TToolResult): Boolean;
begin
  B.BeginObject;
  EmitToolResultFields(B, R);
  B.EndObject;
  Result := True;
end;

function PartToBuilder(B: IJsonBuilder; const P: TPart): Boolean;
begin
  B.BeginObject;
  B.Key('kind'); B.Str(PartKindToStr(P.Kind));
  case P.Kind of
    pkText, pkThinking:
      begin
        B.Key('text');
        B.Str(P.Text);
        { K68：思考时长（>0 才发——缺省键 = 旧版读取兼容） }
        if (P.Kind = pkThinking) and (P.DurationMs > 0) then
        begin
          B.Key('duration_ms');
          B.Int(P.DurationMs);
        end;
      end;
    pkImage:
      begin
        B.Key('image_ref');
        B.Str(P.ImageRef);
      end;
    pkToolUse:
      begin
        EmitToolCallFields(B, P.ToolUse);
      end;
    pkToolResult:
      EmitToolResultFields(B, P.ToolResult);
  end;
  { T-P9：空=无不上送（旧读取兼容） }
  if P.Metadata <> '' then
  begin
    B.Key('metadata');
    B.RawJson(RawOrEmptyObject(P.Metadata));
  end;
  B.EndObject;
  Result := True;
end;

function ToolCallToJSON(const C: TToolCall): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  ToolCallToBuilder(B, C);
  Result := B.ToString;
end;

function ToolResultToJSON(const R: TToolResult): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  ToolResultToBuilder(B, R);
  Result := B.ToString;
end;

function PartToJSON(const P: TPart): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  PartToBuilder(B, P);
  Result := B.ToString;
end;

function MessageToJSON(const M: TMessage): string;
var
  B: IJsonBuilder;
  I: Integer;
  Ph: string;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(M.Id);
  B.Key('role'); B.Str(RoleToStr(M.Role));
  Ph := PhaseToStr(M.Phase);
  if Ph <> '' then
  begin
    B.Key('phase');
    B.Str(Ph);
  end;
  { R-B82：true 才写出——正常消息 wire 逐字节不变；旧端读档缺键=False。 }
  if M.Cancelled then
  begin
    B.Key('cancelled');
    B.Bool(True);
  end;
  B.Key('budget');
  BudgetToBuilder(B, M.Budget);
  B.Key('parts');
  B.BeginArray;
  for I := 0 to High(M.Parts) do
    PartToBuilder(B, M.Parts[I]);
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function MakeMessageAppendedEvent(const AId, ATs, ASource: string;
  const M: TMessage): TEvent;
begin
  Result := MakeEvent(AId, ATs, ASource, EK_MESSAGE_APPENDED,
    TOwnedJson(MessageToJSON(M)));
end;

function MakeSessionStateEvent(const AId, ATs, ASource, AStateJson: string): TEvent;
var
  Pay: TOwnedJson;
begin
  if AStateJson = '' then
    Pay := JSON_EMPTY_OBJECT
  else
    Pay := TOwnedJson(AStateJson);
  Result := MakeEvent(AId, ATs, ASource, EK_SESSION_STATE, Pay);
end;

function EventToJSON(const E: TEvent): string;
var
  B: IJsonBuilder;
  Pay: string;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(E.Id);
  B.Key('ts'); B.Str(E.Ts);
  B.Key('source'); B.Str(E.Source);
  B.Key('kind'); B.Str(E.Kind);
  B.Key('payload');
  Pay := string(E.Payload);
  if Pay = '' then
    B.RawJson(JSON_EMPTY_OBJECT)
  else
    B.RawJson(Pay);
  B.EndObject;
  Result := B.ToString;
end;

function StreamDeltaToJSON(const D: TStreamDelta): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('kind'); B.Str(StreamDeltaKindToStr(D.Kind));
  if D.BlockId <> '' then
  begin
    B.Key('block_id'); B.Str(D.BlockId);
  end;
  if D.Text <> '' then
  begin
    B.Key('text'); B.Str(D.Text);
  end;
  if D.ToolId <> '' then
  begin
    B.Key('tool_id'); B.Str(D.ToolId);
  end;
  if D.ToolName <> '' then
  begin
    B.Key('tool_name'); B.Str(D.ToolName);
  end;
  B.Key('tool_index'); B.Int(D.ToolIndex);
  if D.ToolArgsFrag <> '' then
  begin
    B.Key('tool_args_frag'); B.Str(D.ToolArgsFrag);
  end;
  if D.Kind = sdkToolUseEnd then
  begin
    { R924：模型参数可能是坏 JSON。RawJson 直写会让整帧（飞行记录 /
      传输帧）变成非法 JSON；坏原文改走字符串键，读侧还原后交给 fold
      生成 InputError。合法值路径逐字节不变（旧录制兼容）。
      审计 L0#5：`not JsonParse(...).HasError` 与
      `code888.protocol.validate.IsValidOwnedJson` 逐字同义；本单元受
      check-modules proto_denied 约束（codec 只允 types，禁其它 code888
      依赖），故不反向 uses validate，保持本行自持。改 JSON 合法性口径
      须两处同步（此处 + validate.IsValidOwnedJson）。 }
    if (string(D.ToolInput) = '') or
      (not JsonParse(string(D.ToolInput)).HasError) then
    begin
      B.Key('tool_input');
      B.RawJson(RawOrEmptyObject(D.ToolInput));
    end
    else
    begin
      B.Key('tool_input_raw'); B.Str(string(D.ToolInput));
    end;
  end;
  if D.Kind = sdkMessageEnd then
  begin
    B.Key('finish_reason'); B.Str(FinishReasonToStr(D.FinishReason));
    B.Key('has_usage'); B.Bool(D.HasUsage);
    if D.HasUsage then
    begin
      B.Key('usage');
      UsageToBuilder(B, D.Usage);
    end;
  end;
  if D.Kind = sdkError then
  begin
    B.Key('error_code'); B.Str(D.ErrorCode);
    B.Key('error_message'); B.Str(D.ErrorMessage);
  end;
  B.Key('done'); B.Bool(D.Done);
  B.EndObject;
  Result := B.ToString;
end;

function ToolSpecToJSON(const S: TToolSpec): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('name'); B.Str(S.Name);
  B.Key('description'); B.Str(S.Description);
  B.Key('input'); B.RawJson(RawOrEmptyObject(S.Input));
  B.Key('class'); B.Str(PermissionClassToStr(S.Class_));
  B.Key('side_effect'); B.Str(SideEffectToStr(S.SideEffect));
  B.Key('exposure'); B.Str(ToolExposureToStr(S.Exposure));
  B.Key('capabilities'); B.RawJson(ToolCapabilitiesToJSON(S.Capabilities));
  B.EndObject;
  Result := B.ToString;
end;

{ ── T-11 装载热路：跨度游标（零 DOM、零中间串） ────────────────────────
  实测（63k 事件 / 10.9 MB）：DOM 信封 JsonParse ≈ 594 ms + 15360 条 payload
  ≈ 210 ms，节点/接口/RTTI 记账再占 ~22%，合计 ≈1359 ms——离 S1 硬门 250 ms
  太远。装载热路改走 core 零拷贝分词器（nextpas.core.json.reader 逐 token 走法
  → 执行期修订为 nextpas.core.json.span 跨度走法，见下）按字节取字段：
  · 语义与 DOM 逐字段同：首键胜、AsStr/AsInt/AsBool 宽容降级、错误文面逐字同；
  · 取 token 的字节判定由 reader 的逐 token 走法换成跨度扫描（字符串
    JsonScanStringToken / 数值与字面量 JsonScanSkipValue / 容器按单字节），
    整值跳过由「逐 token 递归」换成一次主 span 扫描 —— 结构约束（键后必须
    ':'、值后必须 ','/闭符、禁尾逗号、括号配对、禁裸露分隔符、禁尾随内容）
    由跨度扫描器与游标两侧共同维持；
  · payload/input/output/metadata 取**原文切片**（TOwnedJson 只需可再解析），
    零 JsonStringify；字符串值命中转义才解码。
  三条已知边界（本仓 writer 不产出）：① 键自身含转义序列时按未知键跳过；
  ② 同一文档多处畸形时按文本序报首个字段错误（DOM 按固定字段序）；
  ③ 深度上限按被跳过值的局部深度计（reader 按整行累计），只在 510..512 层可见。
  「Message.tools 第二真源」仍全程优先（与 DOM 同序）。 }

type
  TEvField = (efNone, efId, efTs, efSource, efKind, efPayload);
  TMsgField = (mfNone, mfId, mfRole, mfPhase, mfBudget, mfParts, mfTools,
    mfCancelled);
  TPartField = (tfNone, tfKind, tfText, tfDurationMs, tfImageRef, tfImage,
    tfId, tfName, tfInput, tfInputError, tfStatus, tfOk, tfBodyKind,
    tfOutput, tfError, tfMetadata, tfFileChanges);
  TBudgetField = (bfNone, bfTokensUsed, bfTokensLimit, bfToolsUsed,
    bfToolsLimit);
  TPartSeen = set of TPartField;
  TEvSeen = set of TEvField;
  TMsgSeen = set of TMsgField;
  TBudgetSeen = set of TBudgetField;

  { 视图游标不变量：取 token 前 FStart = 去空白后的确切起始字节，且该字节不得
    为 ',' / ':'。不变量成立 ⇒ 该 token 起点 = FStart。

    T-11 执行期新增四：取 token 的字节判定改走 core 跨度扫描器
    （`nextpas.core.json.span`：`JsonScanStringToken` / `JsonScanSkipValue`），
    整值跳过由「逐 token 递归走法（每 token 一次 reader.Next）」换成
    「主 span 走法的整值扫描（每值一次调用）」。语义对齐由
    `tests/protocol` 的 T-11 差分门（视图判 vs DOM 判 + 3000 变异 + 夹具全量）
    与 `tests/session` 的装载等价门双向钉住。
    第三条有界偏差（随实现单源记录）：深度上限按**被跳过值的局部深度**计数
    （reader 走法按整行累计深度），即被跳过值内部嵌套 ≥510 层时 reader 判拒、
    跨度扫描器判收；本仓 writer 不产出该形状，且该区间只在深度 510..512 可见。 }
  TJsonCursor = record
  private
    FSrc: TStringView;
    { 事件级错误暂存（Init 注入调用方局部；跨度扫描器只写不读）。
      把错误串从每个 token 调用提升到每次事件解析一次：`TakeRaw` / `SkipValue`
      是热路上的百万次级调用，函数内托管局部会为每次调用压/弹异常帧。
      生命周期由 Init 的调用方保证（游标不越过该栈帧）。 }
    FScanErr: PString;
    FFailed: Boolean;
    FStart: SizeUInt;
    FTokStart: SizeUInt;
    FTokEnd: SizeUInt;
    FNumInt: Int64;
    FNumFloat: Double;
    function WsAt(const AFrom: SizeUInt): SizeUInt; inline;
    function Fail: Boolean; inline;
    function GetErr: string; inline;
  public
    procedure Init(const ALine: TStringView; var AScanErr: string); inline;
    property Err: string read GetErr;
    function TokenEnd: SizeUInt; inline;
    function TokStart: SizeUInt; inline;
    function AtEnd: Boolean; inline;
    function TakeRaw(out AKind: TJsonTokenKind;
      out AVal: TStringView): Boolean;
    function Take(out AKind: TJsonTokenKind;
      out AVal: TStringView): Boolean; inline;
    function TakeKey(out AKey: TStringView; out AIsEnd: Boolean): Boolean;
    function AfterValue(const ACh1, ACh2: AnsiChar;
      out ASep: AnsiChar): Boolean;
    function SkipValue(const AKind: TJsonTokenKind): Boolean; inline;
    function SkipContainer(const AKind: TJsonTokenKind): Boolean;
    function SkipValueView(const AKind: TJsonTokenKind;
      out AView: TStringView): Boolean;
    function StrOf(const AKind: TJsonTokenKind;
      const AVal: TStringView): string;
    procedure StrInto(const AKind: TJsonTokenKind; const AVal: TStringView;
      out S: string);
    function IntOf(const AKind: TJsonTokenKind): Int64; inline;
    function BoolOf(const AKind: TJsonTokenKind): Boolean; inline;
  end;

{ 原始 token 文本 → 字符串值：无转义零拷贝直出，命中转义才解码；解码失败
  （坏转义）返空串——DOM 在解析期即整条拒绝，同域宽容降级语义。 }
{ 解码进目标串：热路每事件 4~9 次调用，避免「返回临时串 + 赋值 + 析构」的
  两次 refcount 往返；无转义走 SetString 单次分配，有转义走单缓冲。 }
procedure DecodeStrInto(const V: TStringView; out S: string);
var
  UErr: TUnescapeError;
  N: SizeUInt;
begin
  if V.Len = 0 then
  begin
    S := '';
    Exit;
  end;
  if not JsonNeedsEscapeView(V) then
  begin
    SetString(S, V.Data, V.Len);
    Exit;
  end;
  SetLength(S, V.Len);
  N := JsonUnescapeToBuffer(V.Data, V.Len, PAnsiChar(S), UErr, V.Len);
  if UErr <> ueNone then
    S := ''
  else
    SetLength(S, N);
end;

function DecodeStrTok(const V: TStringView): string;
begin
  DecodeStrInto(V, Result);
end;

{ token 值 → 字符串视图：非字符串 token 归空（与 StrInto 的宽容降级同语义），
  供先收视图、后一次性解码的解析分支使用（零分配）。 }
function StrViewOf(const AKind: TJsonTokenKind;
  const AVal: TStringView): TStringView; inline;
begin
  if AKind = jtkString then
    Result := AVal
  else
    Result := TStringView.Empty;
end;

{ 字段名比较：字面量以 PAnsiChar+长度传入（**非托管参数**）。
  热路上每 token 一次字段派发，const string 形参会迫使调用方为每个字面量
  付一次托管参数/异常帧代价（63k 事件实测该家族 ≈13% Ir）。 }
function ViewEqLit(const V: TStringView; const ALit: PAnsiChar;
  const ALen: SizeUInt): Boolean;
var
  I: SizeUInt;
begin
  if V.Len <> ALen then
    Exit(False);
  for I := 0 to ALen - 1 do
    if V.Data[I] <> ALit[I] then
      Exit(False);
  Result := True;
end;

function TJsonCursor.WsAt(const AFrom: SizeUInt): SizeUInt;
var
  B: Byte;
begin
  Result := AFrom;
  if Result >= FSrc.Len then
    Exit;
  { 标量首字节快径：JSON 行内绝大多数位置不是空白，付一次比较即可，
    免去每 token 一次 SIMD 掩码启动（63k 夹具实测该家族 ≈24% Ir）。
    跳过集与 ScanSkipWhitespace 的 4 集单一源一致（space/HT/LF/CR）。 }
  B := Byte(FSrc.Data[Result]);
  if (B <> 32) and (B <> 9) and (B <> 10) and (B <> 13) then
    Exit;
  Inc(Result, SizeUInt(ScanSkipWhitespace(FSrc.Data + Result,
    FSrc.Len - Result)));
end;

function TJsonCursor.Fail: Boolean;
begin
  FFailed := True;
  Result := False;
end;

function TJsonCursor.GetErr: string;
begin
  if FFailed then
    Result := kJsonParseErrorText
  else
    Result := '';
end;

procedure TJsonCursor.Init(const ALine: TStringView; var AScanErr: string);
begin
  FSrc := ALine;
  FScanErr := @AScanErr;
  FFailed := False;
  FStart := WsAt(0);
  FTokStart := FStart;
  FTokEnd := FStart;
  FNumInt := 0;
  FNumFloat := 0;
end;

function TJsonCursor.TokenEnd: SizeUInt;
begin
  Result := FTokEnd;
end;

function TJsonCursor.TokStart: SizeUInt;
begin
  Result := FTokStart;
end;

function TJsonCursor.AtEnd: Boolean;
begin
  Result := WsAt(FTokEnd) >= FSrc.Len;
end;

{ 单 token 取原样切片：起点 FStart 已去空白且确认非 ','/':'，
  按首字节分派到 core 跨度扫描器（`nextpas.core.json.span`）：
  · 字符串走 JsonScanStringToken（内层转义/控制字节判定与 reader 同集）；
  · 数值/字面量走 JsonScanSkipValue（严格数字 owner + 字面量精确匹配 + 后随边界）；
  · 容器开闭符按单字节（值切片含该字节）。
  返回值 AVal：字符串为**体**（不含引号，与 reader.TokenStr 同口径），
  其余为 token 原样切片。 }
function TJsonCursor.TakeRaw(out AKind: TJsonTokenKind;
  out AVal: TStringView): Boolean;
var
  B: Byte;
  N, C: SizeUInt;
  Tok: TStringView;
  I: SizeUInt;
  HasDotOrExp: Boolean;
begin
  AKind := jtkNone;
  if FStart >= FSrc.Len then
    Exit(Fail);
  B := Byte(FSrc.Data[FStart]);
  if (B = Ord(',')) or (B = Ord(':')) then
    Exit(Fail);
  FTokStart := FStart;
  N := FSrc.Len - FStart;
  case B of
    Ord('{'):
      begin
        AKind := jtkBeginObject;
        FTokEnd := FStart + 1;
        AVal := TStringView.Create(FSrc.Data + FStart, 1);
      end;
    Ord('}'):
      begin
        AKind := jtkEndObject;
        FTokEnd := FStart + 1;
        AVal := TStringView.Create(FSrc.Data + FStart, 1);
      end;
    Ord('['):
      begin
        AKind := jtkBeginArray;
        FTokEnd := FStart + 1;
        AVal := TStringView.Create(FSrc.Data + FStart, 1);
      end;
    Ord(']'):
      begin
        AKind := jtkEndArray;
        FTokEnd := FStart + 1;
        AVal := TStringView.Create(FSrc.Data + FStart, 1);
      end;
    Ord('"'):
      begin
        { 跨度已校验（FStart < Len ⇒ Data 非 nil），切片无需再夹取：
          省一次 TryClampSlice（每 token 一次，63k 夹具上 ~1M 次） }
        if not JsonScanStringToken(FSrc.Data + FStart, N, Tok, C, FScanErr^) then
          Exit(Fail);
        AKind := jtkString;
        AVal := TStringView.Create(FSrc.Data + FStart + 1, C - 2);
        FTokEnd := FStart + C;
      end;
    Ord('t'):
      begin
        { 字面量快径：精确字节匹配。token 边界由上游 AfterValue/AtEnd 收口，
          接受域与旧 `JsonScanSkipValue` 同（后随非分隔符两路都拒）。 }
        if (N < 4) or (Byte(FSrc.Data[FStart + 1]) <> Ord('r')) or
          (Byte(FSrc.Data[FStart + 2]) <> Ord('u')) or
          (Byte(FSrc.Data[FStart + 3]) <> Ord('e')) then
          Exit(Fail);
        C := 4;
        AKind := jtkBool;
        FTokEnd := FStart + C;
        AVal := TStringView.Create(FSrc.Data + FStart, C);
      end;
    Ord('f'):
      begin
        if (N < 5) or (Byte(FSrc.Data[FStart + 1]) <> Ord('a')) or
          (Byte(FSrc.Data[FStart + 2]) <> Ord('l')) or
          (Byte(FSrc.Data[FStart + 3]) <> Ord('s')) or
          (Byte(FSrc.Data[FStart + 4]) <> Ord('e')) then
          Exit(Fail);
        C := 5;
        AKind := jtkBool;
        FTokEnd := FStart + C;
        AVal := TStringView.Create(FSrc.Data + FStart, C);
      end;
    Ord('n'):
      begin
        if (N < 4) or (Byte(FSrc.Data[FStart + 1]) <> Ord('u')) or
          (Byte(FSrc.Data[FStart + 2]) <> Ord('l')) or
          (Byte(FSrc.Data[FStart + 3]) <> Ord('l')) then
          Exit(Fail);
        C := 4;
        AKind := jtkNull;
        FTokEnd := FStart + C;
        AVal := TStringView.Create(FSrc.Data + FStart, C);
      end;
  else
    begin
      { 数值快径：`ScanJsonNumber` 是严格 owner（前导零 / 1. / +1 / .5 全拒），
        旧走法经 `JsonScanSkipValue` 的泛型值扫描为同一个 token 付递归与
        托管 Err 参数帧；token 边界同样交给上游 AfterValue/AtEnd。 }
      C := nextpas.core.json.token.ScanJsonNumber(FSrc.Data + FStart, N);
      if C = 0 then
        Exit(Fail);
      FTokEnd := FStart + C;
      AVal := TStringView.Create(FSrc.Data + FStart, C);
      { 数值：含 '.'/'e'/'E' ⇒ float（与 reader 同判据），解析口径同
        reader.ReadNumber（ParseInt64/ParseDouble），溢出即拒（reader 报
        number overflow 同域）。 }
      HasDotOrExp := False;
      for I := 0 to C - 1 do
        if (AVal.Data[I] = '.') or (AVal.Data[I] = 'e') or
          (AVal.Data[I] = 'E') then
        begin
          HasDotOrExp := True;
          Break;
        end;
      if HasDotOrExp then
      begin
        if not ParseDouble(AVal.Data, AVal.Len, FNumFloat) then
          Exit(Fail);
        AKind := jtkFloat;
      end
      else
      begin
        if not ParseInt64(AVal.Data, AVal.Len, FNumInt) then
          Exit(Fail);
        AKind := jtkInt;
      end;
    end;
  end;
  { 取到 token 即推进游标：FStart 指向 token 之后的下一个候选位置。
    调用方无论用 TakeRaw（数组元素/空容器探测）还是 Take（值 token）取 token，
    后续 TakeKey/Take/AfterValue 都按同一不变量从这里续推 —— 逐 token 走法里
    这一步由 reader 自身的位置推进完成，跨度走法必须在游标内显式补上。 }
  FStart := WsAt(FTokEnd);
  Result := True;
end;

function TJsonCursor.Take(out AKind: TJsonTokenKind;
  out AVal: TStringView): Boolean;
begin
  if not TakeRaw(AKind, AVal) then
    Exit(False);
  if (AKind = jtkEndObject) or (AKind = jtkEndArray) then
    Exit(Fail);
  Result := True;
end;

function TJsonCursor.TakeKey(out AKey: TStringView;
  out AIsEnd: Boolean): Boolean;
var
  K: TJsonTokenKind;
  V: TStringView;
  P: SizeUInt;
begin
  AIsEnd := False;
  if not TakeRaw(K, V) then
    Exit(False);
  if K = jtkEndObject then
  begin
    AIsEnd := True;
    FStart := WsAt(FTokEnd);
    Exit(True);
  end;
  if K <> jtkString then
    Exit(Fail);
  P := WsAt(FTokEnd);
  if (P >= FSrc.Len) or (Byte(FSrc.Data[P]) <> Ord(':')) then
    Exit(Fail);
  AKey := V;
  FStart := WsAt(P + 1);
  Result := True;
end;

function TJsonCursor.AfterValue(const ACh1, ACh2: AnsiChar;
  out ASep: AnsiChar): Boolean;
var
  P: SizeUInt;
  B: Byte;
begin
  P := WsAt(FTokEnd);
  if P >= FSrc.Len then
    Exit(Fail);
  B := Byte(FSrc.Data[P]);
  if (B <> Byte(ACh1)) and (B <> Byte(ACh2)) then
    Exit(Fail);
  ASep := AnsiChar(B);
  if B = Byte(ACh2) then
  begin
    { 闭符由**本层**消费（读作 token）：父层 AfterValue 才能看到真正的分隔符，
      且本层值切片含闭符。TakeKey/TakeRaw 在「空容器」处同法消费闭符。 }
    FTokStart := P;
    FTokEnd := P + 1;
    FStart := WsAt(FTokEnd);
  end
  else
    FStart := WsAt(P + 1);
  Result := True;
end;

function TJsonCursor.SkipValue(const AKind: TJsonTokenKind): Boolean;
begin
  { 标量 token 无需扫描（TakeRaw 已定位）；只有容器需要整值跨度扫描。
    此包装不持任何托管局部——热路上每个字段都会调一次（63k 夹具 ≈445k 次），
    异常帧成本必须留在冷路径 `SkipContainer` 内。 }
  if (AKind = jtkBeginObject) or (AKind = jtkBeginArray) then
    Result := SkipContainer(AKind)
  else
    Result := True;
end;

function TJsonCursor.SkipContainer(const AKind: TJsonTokenKind): Boolean;
var
  C: SizeUInt;
begin
  { 整值跳过：一次跨度扫描覆盖全部嵌套 token（含结构校验），起点 = 当前
    token 起始字节。FStart 不动 —— 由调用方 AfterValue 按 FTokEnd 续推。 }
  if not JsonScanSkipValue(FSrc.Data + FTokStart,
    FSrc.Len - FTokStart, C, FScanErr^) then
    Exit(Fail);
  FTokEnd := FTokStart + C;
  Result := True;
end;

function TJsonCursor.SkipValueView(const AKind: TJsonTokenKind;
  out AView: TStringView): Boolean;
var
  LStart: SizeUInt;
begin
  LStart := FTokStart;
  if not SkipValue(AKind) then
    Exit(False);
  AView := FSrc.Slice(LStart, FTokEnd - LStart);
  Result := True;
end;

function TJsonCursor.StrOf(const AKind: TJsonTokenKind;
  const AVal: TStringView): string;
begin
  if AKind = jtkString then
    Result := DecodeStrTok(AVal)
  else
    Result := '';
end;

procedure TJsonCursor.StrInto(const AKind: TJsonTokenKind;
  const AVal: TStringView; out S: string);
begin
  if AKind = jtkString then
    DecodeStrInto(AVal, S)
  else
    S := '';
end;

function TJsonCursor.IntOf(const AKind: TJsonTokenKind): Int64;
begin
  if AKind = jtkInt then
    Result := FNumInt
  else if AKind = jtkFloat then
    Result := Int64(Trunc(FNumFloat))
  else
    Result := 0;
end;

function TJsonCursor.BoolOf(const AKind: TJsonTokenKind): Boolean;
begin
  Result := (AKind = jtkBool) and (FTokEnd > FTokStart) and
    (Byte(FSrc.Data[FTokStart]) = Ord('t'));
end;

function EvFieldOf(const K: TStringView): TEvField;
begin
  if K.Len = 0 then
    Exit(efNone);
  case K.Data[0] of
    's':
      if ViewEqLit(K, 'source', 6) then
        Exit(efSource);
    'k':
      if ViewEqLit(K, 'kind', 4) then
        Exit(efKind);
    'i':
      if ViewEqLit(K, 'id', 2) then
        Exit(efId);
    't':
      if ViewEqLit(K, 'ts', 2) then
        Exit(efTs);
    'p':
      if ViewEqLit(K, 'payload', 7) then
        Exit(efPayload);
  end;
  Result := efNone;
end;

function MsgFieldOf(const K: TStringView): TMsgField;
begin
  if K.Len = 0 then
    Exit(mfNone);
  case K.Data[0] of
    'i':
      if ViewEqLit(K, 'id', 2) then
        Exit(mfId);
    'r':
      if ViewEqLit(K, 'role', 4) then
        Exit(mfRole);
    'p':
      if ViewEqLit(K, 'phase', 5) then
        Exit(mfPhase)
      else if ViewEqLit(K, 'parts', 5) then
        Exit(mfParts);
    'b':
      if ViewEqLit(K, 'budget', 6) then
        Exit(mfBudget);
    't':
      if ViewEqLit(K, 'tools', 5) then
        Exit(mfTools);
    'c':
      if ViewEqLit(K, 'cancelled', 9) then
        Exit(mfCancelled);
  end;
  Result := mfNone;
end;

function PartFieldOf(const K: TStringView): TPartField;
begin
  if K.Len = 0 then
    Exit(tfNone);
  case K.Data[0] of
    'k':
      if ViewEqLit(K, 'kind', 4) then
        Exit(tfKind);
    't':
      if ViewEqLit(K, 'text', 4) then
        Exit(tfText);
    'd':
      if ViewEqLit(K, 'duration_ms', 11) then
        Exit(tfDurationMs);
    'i':
      if ViewEqLit(K, 'image_ref', 9) then
        Exit(tfImageRef)
      else if ViewEqLit(K, 'image', 5) then
        Exit(tfImage)
      else if ViewEqLit(K, 'id', 2) then
        Exit(tfId)
      else if ViewEqLit(K, 'input', 5) then
        Exit(tfInput)
      else if ViewEqLit(K, 'input_error', 11) then
        Exit(tfInputError);
    'n':
      if ViewEqLit(K, 'name', 4) then
        Exit(tfName);
    's':
      if ViewEqLit(K, 'status', 6) then
        Exit(tfStatus);
    'o':
      if ViewEqLit(K, 'ok', 2) then
        Exit(tfOk)
      else if ViewEqLit(K, 'output', 6) then
        Exit(tfOutput);
    'b':
      if ViewEqLit(K, 'body_kind', 9) then
        Exit(tfBodyKind);
    'e':
      if ViewEqLit(K, 'error', 5) then
        Exit(tfError);
    'f':
      if ViewEqLit(K, 'file_changes', 12) then
        Exit(tfFileChanges);
    'm':
      if ViewEqLit(K, 'metadata', 8) then
        Exit(tfMetadata);
  end;
  Result := tfNone;
end;

function BudgetFieldOf(const K: TStringView): TBudgetField;
begin
  if ViewEqLit(K, 'tokens_used', 11) then
    Exit(bfTokensUsed);
  if ViewEqLit(K, 'tokens_limit', 12) then
    Exit(bfTokensLimit);
  if ViewEqLit(K, 'tools_used', 10) then
    Exit(bfToolsUsed);
  if ViewEqLit(K, 'tools_limit', 11) then
    Exit(bfToolsLimit);
  Result := bfNone;
end;

{ ── FromJSON helpers ─────────────────────────────────────────────────── }

function ReadOwnedJsonSubtree(const V: TJsonValue): TOwnedJson;
begin
  if not V.IsValid then
    Exit(TOwnedJson(JSON_EMPTY_OBJECT));
  Result := TOwnedJson(JsonStringify(V));
end;

function TakeBudgetTok(var C: TJsonCursor; const AKind: TJsonTokenKind;
  out Bud: TBudget; out AErr: string): Boolean;
var
  K, V: TStringView;
  Kd: TJsonTokenKind;
  IsEnd: Boolean;
  Sep: AnsiChar;
  Seen: TBudgetSeen;
begin
  Bud := EmptyBudget;
  if AKind <> jtkBeginObject then
    Exit(C.SkipValue(AKind));
  Seen := [];
  if not C.TakeKey(K, IsEnd) then
    Exit(False);
  while not IsEnd do
  begin
    if not C.Take(Kd, V) then
      Exit(False);
    case BudgetFieldOf(K) of
      bfTokensUsed:
        if not (bfTokensUsed in Seen) then
        begin
          Bud.TokensUsed := C.IntOf(Kd);
          Include(Seen, bfTokensUsed);
        end;
      bfTokensLimit:
        if not (bfTokensLimit in Seen) then
        begin
          Bud.TokensLimit := C.IntOf(Kd);
          Include(Seen, bfTokensLimit);
        end;
      bfToolsUsed:
        if not (bfToolsUsed in Seen) then
        begin
          Bud.ToolsUsed := C.IntOf(Kd);
          Include(Seen, bfToolsUsed);
        end;
      bfToolsLimit:
        if not (bfToolsLimit in Seen) then
        begin
          Bud.ToolsLimit := C.IntOf(Kd);
          Include(Seen, bfToolsLimit);
        end;
    end;
    if not C.SkipValue(Kd) then
      Exit(False);
    if not C.AfterValue(',', '}', Sep) then
      Exit(False);
    if Sep <> ',' then
      Exit(True);
    if not C.TakeKey(K, IsEnd) then
      Exit(False);
    if IsEnd then
      Exit(False);
  end;
  Result := True;
end;

function ParseUsage(const V: TJsonValue; out U: TTokenUsage): Boolean;
var
  F: TJsonValue;
begin
  U := EmptyUsage;
  if not V.IsObject then
    Exit(True);
  F := V.ObjectGet('input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.InputTokens := F.AsInt;
  F := V.ObjectGet('output_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.OutputTokens := F.AsInt;
  F := V.ObjectGet('total_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.TotalTokens := F.AsInt;
  F := V.ObjectGet('non_cached_input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.NonCachedInputTokens := F.AsInt;
  F := V.ObjectGet('cache_read_input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.CacheReadInputTokens := F.AsInt;
  F := V.ObjectGet('cache_write_input_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.CacheWriteInputTokens := F.AsInt;
  F := V.ObjectGet('reasoning_tokens');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.ReasoningTokens := F.AsInt;
  F := V.ObjectGet('cost_nanos');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    U.CostNanos := F.AsInt;
  Result := True;
end;

{ 部件值单遍收集：kind 未定则字段归属未定（text 归 part 还是 tool_result、
  status 只在 tool_use 下校验），故先收原始字段再按 kind 定位——与 DOM
  「先校验 kind 再取字段」的报错序一致。首键胜、非匹配类型宽容降级（file_changes 按独立严格契约拒载）。
  input/output/metadata 取原文切片（DOM 侧为 JsonStringify 规整串，同语义）。 }
function TakePartValue(var C: TJsonCursor; const AKind: TJsonTokenKind;
  out P: TPart; out Err: string): Boolean;
var
  K, V: TStringView;
  Kd: TJsonTokenKind;
  IsEnd, Captured: Boolean;
  Sep: AnsiChar;
  Seen: TPartSeen;
  { 原文切片暂存：kind 未定时字段归属未定，先收视图、按 kind 一次性解码
    进目标字段。视图是非托管记录，函数因此没有托管局部——热路每 part
    一次调用，托管局部会付 RTTI 初始化/终结与异常帧（实测 ≈5% Ir）。 }
  KindV, TextV, ImageRefV, ImageV, IdV, NameV, StatusV, BodyV, ErrV: TStringView;
  InErrV: TStringView;
  Duration: Int64;
  OkVal: Boolean;
  InView, OutView, MetaView, ChangesView: TStringView;
  K2: TPartKind;
begin
  Err := '';
  ClearPartPayload(P);
  if AKind <> jtkBeginObject then
  begin
    Err := 'part not object';
    Exit(False);
  end;
  Seen := [];
  KindV := TStringView.Empty;
  TextV := TStringView.Empty;
  ImageRefV := TStringView.Empty;
  ImageV := TStringView.Empty;
  IdV := TStringView.Empty;
  NameV := TStringView.Empty;
  StatusV := TStringView.Empty;
  BodyV := TStringView.Empty;
  ErrV := TStringView.Empty;
  InErrV := TStringView.Empty;
  Duration := 0;
  OkVal := False;
  InView := TStringView.Empty;
  OutView := TStringView.Empty;
  MetaView := TStringView.Empty;
  ChangesView := TStringView.Empty;
  if not C.TakeKey(K, IsEnd) then
    Exit(False);
  while not IsEnd do
  begin
    if not C.Take(Kd, V) then
      Exit(False);
    Captured := False;
    case PartFieldOf(K) of
      tfKind:
        if not (tfKind in Seen) then
        begin
          KindV := StrViewOf(Kd, V);
          Include(Seen, tfKind);
        end;
      tfText:
        if not (tfText in Seen) then
        begin
          TextV := StrViewOf(Kd, V);
          Include(Seen, tfText);
        end;
      tfDurationMs:
        if not (tfDurationMs in Seen) then
        begin
          Duration := C.IntOf(Kd);
          Include(Seen, tfDurationMs);
        end;
      tfImageRef:
        if not (tfImageRef in Seen) then
        begin
          ImageRefV := StrViewOf(Kd, V);
          Include(Seen, tfImageRef);
        end;
      tfImage:
        if not (tfImage in Seen) then
        begin
          ImageV := StrViewOf(Kd, V);
          Include(Seen, tfImage);
        end;
      tfId:
        if not (tfId in Seen) then
        begin
          IdV := StrViewOf(Kd, V);
          Include(Seen, tfId);
        end;
      tfName:
        if not (tfName in Seen) then
        begin
          NameV := StrViewOf(Kd, V);
          Include(Seen, tfName);
        end;
      tfStatus:
        if not (tfStatus in Seen) then
        begin
          StatusV := StrViewOf(Kd, V);
          Include(Seen, tfStatus);
        end;
      tfOk:
        if not (tfOk in Seen) then
        begin
          OkVal := C.BoolOf(Kd);
          Include(Seen, tfOk);
        end;
      tfBodyKind:
        if not (tfBodyKind in Seen) then
        begin
          BodyV := StrViewOf(Kd, V);
          Include(Seen, tfBodyKind);
        end;
      tfError:
        if not (tfError in Seen) then
        begin
          ErrV := StrViewOf(Kd, V);
          Include(Seen, tfError);
        end;
      tfInput:
        if not (tfInput in Seen) then
        begin
          Include(Seen, tfInput);
          if not C.SkipValueView(Kd, InView) then
            Exit(False);
          Captured := True;
        end;
      tfInputError:
        if not (tfInputError in Seen) then
        begin
          InErrV := StrViewOf(Kd, V);
          Include(Seen, tfInputError);
        end;
      tfOutput:
        if not (tfOutput in Seen) then
        begin
          Include(Seen, tfOutput);
          if not C.SkipValueView(Kd, OutView) then
            Exit(False);
          Captured := True;
        end;
      tfFileChanges:
        if not (tfFileChanges in Seen) then
        begin
          Include(Seen, tfFileChanges);
          if not C.SkipValueView(Kd, ChangesView) then
            Exit(False);
          Captured := True;
        end;
      tfMetadata:
        if not (tfMetadata in Seen) then
        begin
          Include(Seen, tfMetadata);
          if not C.SkipValueView(Kd, MetaView) then
            Exit(False);
          Captured := True;
        end;
    end;
    if not Captured and (not C.SkipValue(Kd)) then
      Exit(False);
    if not C.AfterValue(',', '}', Sep) then
      Exit(False);
    if Sep <> ',' then
      Break;
    if not C.TakeKey(K, IsEnd) then
      Exit(False);
    if IsEnd then
      Exit(False);
  end;

  if not (tfKind in Seen) then
  begin
    Err := 'part missing kind';
    Exit(False);
  end;
  if not TryPartKindOfView(KindV, K2) then
  begin
    Err := 'unknown part kind: ' + KindV.ToString;
    Exit(False);
  end;
  P.Kind := K2;
  if tfFileChanges in Seen then
  begin
    Err := 'file_changes requires tool_result';
    if K2 <> pkToolResult then
      Exit(False);
    Err := 'file_changes: wire limit exceeded';
    if ChangesView.Len > kFileChangesWireMaxBytes then
      Exit(False);
    P.ToolResult.FileChanges := TOwnedJson(ChangesView.ToString);
    if not ValidateFileChangesJSON(P.ToolResult.FileChanges, Err) then
      Exit(False);
  end;
  case K2 of
    pkText, pkThinking:
      begin
        if tfText in Seen then
          DecodeStrInto(TextV, P.Text);
        if (K2 = pkThinking) and (tfDurationMs in Seen) then
          P.DurationMs := Duration;
      end;
    pkImage:
      begin
        if tfImageRef in Seen then
          DecodeStrInto(ImageRefV, P.ImageRef)
        else
          DecodeStrInto(ImageV, P.ImageRef);
      end;
    pkToolUse:
      begin
        { 直写目标字段：免 TToolCall 局部记录的 RTTI 初始化 + 整记录拷贝。
          ClearPartPayload 已把未出现字段置默认。 }
        if tfId in Seen then
          DecodeStrInto(IdV, P.ToolUse.Id);
        if tfName in Seen then
          DecodeStrInto(NameV, P.ToolUse.Name);
        if tfInput in Seen then
          P.ToolUse.Input := TOwnedJson(InView.ToString)
        else
          P.ToolUse.Input := JSON_EMPTY_OBJECT;
        if tfInputError in Seen then
          DecodeStrInto(InErrV, P.ToolUse.InputError);
        if StatusV.IsEmpty then
          P.ToolUse.Status := tsPending
        else if not TryToolStatusOfView(StatusV, P.ToolUse.Status) then
        begin
          Err := 'bad tool status';
          Exit(False);
        end;
      end;
    pkToolResult:
      begin
        if tfId in Seen then
          DecodeStrInto(IdV, P.ToolResult.Id);
        P.ToolResult.Ok := OkVal;
        if BodyV.IsEmpty then
        begin
          if (tfError in Seen) and (not P.ToolResult.Ok) then
            P.ToolResult.BodyKind := trbError
          else if tfText in Seen then
            P.ToolResult.BodyKind := trbText
          else
            P.ToolResult.BodyKind := trbJson;
        end
        else if not TryToolResultBodyKindOfView(BodyV, P.ToolResult.BodyKind) then
        begin
          Err := 'bad body_kind';
          Exit(False);
        end;
        if tfOutput in Seen then
          P.ToolResult.Output := TOwnedJson(OutView.ToString);
        if tfText in Seen then
          DecodeStrInto(TextV, P.ToolResult.Text);
        if tfError in Seen then
          DecodeStrInto(ErrV, P.ToolResult.Error);
      end;
  end;
  if tfMetadata in Seen then
    P.Metadata := TOwnedJson(MetaView.ToString);
  Result := True;
end;

function TryPartFromView(const Json: TStringView; out P: TPart;
  out Err: string): Boolean;
var
  C: TJsonCursor;
  Kd: TJsonTokenKind;
  V: TStringView;
  ScanErr: string;
begin
  Err := '';
  C.Init(Json, ScanErr);
  if not C.Take(Kd, V) then
  begin
    Err := C.Err;
    Exit(False);
  end;
  if not TakePartValue(C, Kd, P, Err) then
  begin
    if Err = '' then
      Err := C.Err;
    Exit(False);
  end;
  { 与 DOM 同拒尾随内容 }
  if not C.AtEnd then
  begin
    Err := kJsonParseErrorText;
    Exit(False);
  end;
  Result := True;
end;

function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean;
begin
  Result := TryPartFromView(TStringView.FromStr(Json), P, Err);
end;

{ P9: Try*FromJSON 公共前奏——解析 + 根必须为对象（4 处重复样板收敛）。
  ADoc 经 out 交还调用方保持存活——Root 指向 Doc 树，Doc 释放则悬垂。 }
function TryParseRootObject(const Json, AName: string; out ADoc: IJsonDocument;
  out Root: TJsonValue; out Err: string): Boolean;
begin
  ADoc := JsonParse(Json);
  if ADoc.HasError then
  begin
    Err := kJsonParseErrorText;
    Exit(False);
  end;
  Root := ADoc.Root;
  if not Root.IsObject then
  begin
    Err := AName + ' root not object';
    Exit(False);
  end;
  Result := True;
end;

{ parts 数组：非数组 → 'parts not array'（与 DOM 同文面）；元素须为对象。 }
function TakePartsTok(var C: TJsonCursor; const AKind: TJsonTokenKind;
  out M: TMessage; out AErr: string): Boolean;
var
  Kd: TJsonTokenKind;
  V: TStringView;
  Sep: AnsiChar;
  N, Cap: Integer;
begin
  if AKind <> jtkBeginArray then
  begin
    AErr := 'parts not array';
    Exit(False);
  end;
  if not C.TakeRaw(Kd, V) then
    Exit(False);
  if Kd = jtkEndArray then
    Exit(True);
  N := 0;
  Cap := 0;
  while True do
  begin
    if Kd = jtkEndObject then
      Exit(False);
    { 先扩容再就地解析：免去 TPart 局部记录的 RTTI 初始化/终结与一次
      多托管字段记录拷贝（每 part 一次；15k 消息量级可观测）。 }
    if N >= Cap then
    begin
      { 从 1 起步：单 part 消息（装载热路主流形态）一次分配到位，
        末尾 SetLength(M.Parts, N) 同长即无操作——旧实现先扩 4 再缩 1，
        收缩要终结 3 个默认 TPart（多托管字段），63k 夹具实测该族 ≈77M Ir。 }
      if Cap = 0 then
        Cap := 1
      else
        Cap := Cap * 2;
      SetLength(M.Parts, Cap);
    end;
    if not TakePartValue(C, Kd, M.Parts[N], AErr) then
      Exit(False);
    Inc(N);
    if not C.AfterValue(',', ']', Sep) then
      Exit(False);
    if Sep <> ',' then
      Break;
    if not C.TakeRaw(Kd, V) then
      Exit(False);
    if Kd = jtkEndArray then
      Exit(False);
  end;
  SetLength(M.Parts, N);
  Result := True;
end;

{ message 对象：与 DOM 同序——①「tools 第二真源」优先；②字段取值。
  role/phase 属标量错（对象可续走，留待看有无 tools）；parts 内文错无法续走，
  当场按 HasTools 结算。 }
function TakeMessageTok(var C: TJsonCursor; const AKind: TJsonTokenKind;
  out M: TMessage; out Err: string): Boolean;
var
  K, V: TStringView;
  Kd: TJsonTokenKind;
  IsEnd, Consumed, HasTools: Boolean;
  Sep: AnsiChar;
  Seen: TMsgSeen;
  { 视图暂存（同 TakePartValue：免托管局部与每字段临时串） }
  IdV, RoleV, PhaseV: TStringView;
  CancelledKind: TJsonTokenKind;
  CancelledV: TStringView;
  Bud: TBudget;
  Ph: TMessagePhase;
  R: TMessageRole;
begin
  Err := '';
  M.Id := '';
  M.Role := mrUser;
  SetLength(M.Parts, 0);
  M.Budget := EmptyBudget;
  M.Phase := mpNone;
  M.Cancelled := False;
  if AKind <> jtkBeginObject then
  begin
    Err := 'message root not object';
    Exit(False);
  end;
  Seen := [];
  HasTools := False;
  IdV := TStringView.Empty;
  RoleV := TStringView.Empty;
  PhaseV := TStringView.Empty;
  Bud := EmptyBudget;
  if not C.TakeKey(K, IsEnd) then
    Exit(False);
  while not IsEnd do
  begin
    if not C.Take(Kd, V) then
      Exit(False);
    Consumed := False;
    case MsgFieldOf(K) of
      mfId:
        if not (mfId in Seen) then
        begin
          IdV := StrViewOf(Kd, V);
          Include(Seen, mfId);
        end;
      mfRole:
        if not (mfRole in Seen) then
        begin
          RoleV := StrViewOf(Kd, V);
          Include(Seen, mfRole);
        end;
      mfPhase:
        if not (mfPhase in Seen) then
        begin
          PhaseV := StrViewOf(Kd, V);
          Include(Seen, mfPhase);
        end;
      mfTools:
        HasTools := True;
      mfBudget:
        if not (mfBudget in Seen) then
        begin
          Include(Seen, mfBudget);
          if not TakeBudgetTok(C, Kd, Bud, Err) then
            Exit(False);
          Consumed := True;
        end;
      mfParts:
        if not (mfParts in Seen) then
        begin
          Include(Seen, mfParts);
          if not TakePartsTok(C, Kd, M, Err) then
          begin
            if HasTools then
              Err := 'forbidden Message.tools second source';
            Exit(False);
          end;
          Consumed := True;
        end;
      mfCancelled:
        if not (mfCancelled in Seen) then
        begin
          Include(Seen, mfCancelled);
          CancelledKind := Kd;
          CancelledV := V;
        end;
    end;
    if not Consumed and (not C.SkipValue(Kd)) then
      Exit(False);
    if not C.AfterValue(',', '}', Sep) then
      Exit(False);
    if Sep <> ',' then
      Break;
    if not C.TakeKey(K, IsEnd) then
      Exit(False);
    if IsEnd then
      Exit(False);
  end;

  { 「tools 第二真源」与 DOM 同序：压过一切字段错 }
  if HasTools then
  begin
    Err := 'forbidden Message.tools second source';
    Exit(False);
  end;
  if mfId in Seen then
    DecodeStrInto(IdV, M.Id);
  if not TryRoleOfView(RoleV, R) then
  begin
    Err := UnknownRoleText(RoleV.ToString);
    Exit(False);
  end;
  M.Role := R;
  if mfPhase in Seen then
  begin
    if not TryPhaseOfView(PhaseV, Ph) then
    begin
      Err := 'unknown phase';
      Exit(False);
    end;
    M.Phase := Ph;
  end;
  { R-B82：cancelled 必须是 bool 字面量（fail-closed；缺键=False 旧档兼容）。 }
  if mfCancelled in Seen then
  begin
    if CancelledKind <> jtkBool then
    begin
      Err := 'message cancelled must be boolean';
      Exit(False);
    end;
    M.Cancelled := CancelledV.Equals(TStringView.FromStr('true'));
  end;
  if mfBudget in Seen then
    M.Budget := Bud;
  Result := True;
end;

function TryMessageFromView(const Json: TStringView; out M: TMessage;
  out Err: string): Boolean;
var
  C: TJsonCursor;
  Kd: TJsonTokenKind;
  V: TStringView;
  ScanErr: string;
begin
  Err := '';
  C.Init(Json, ScanErr);
  if not C.Take(Kd, V) then
  begin
    Err := C.Err;
    Exit(False);
  end;
  if not TakeMessageTok(C, Kd, M, Err) then
  begin
    if Err = '' then
      Err := C.Err;
    Exit(False);
  end;
  if not C.AtEnd then
  begin
    Err := kJsonParseErrorText;
    Exit(False);
  end;
  Result := True;
end;

function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean;
begin
  Result := TryMessageFromView(TStringView.FromStr(Json), M, Err);
end;

{ 对象字段查找：全对象结构校验 + 首个匹配键的原始 token 视图。 }
function FindObjectField(const AJson: TStringView; const AKey: string;
  out AKind: TJsonTokenKind; out AVal: TStringView): Boolean;
var
  C: TJsonCursor;
  K, V: TStringView;
  Kd: TJsonTokenKind;
  IsEnd, Found: Boolean;
  Sep: AnsiChar;
  ScanErr: string;
  KeyP: PAnsiChar;
  KeyLen: SizeUInt;
begin
  AKind := jtkNone;
  AVal := TStringView.Empty;
  Found := False;
  KeyP := PAnsiChar(AKey);
  KeyLen := SizeUInt(Length(AKey));
  C.Init(AJson, ScanErr);
  if not C.Take(Kd, V) then
    Exit(False);
  if Kd <> jtkBeginObject then
    Exit(False);
  if not C.TakeKey(K, IsEnd) then
    Exit(False);
  while not IsEnd do
  begin
    if not C.Take(Kd, V) then
      Exit(False);
    if (not Found) and ViewEqLit(K, KeyP, KeyLen) then
    begin
      AKind := Kd;
      AVal := V;
      Found := True;
    end;
    if not C.SkipValue(Kd) then
      Exit(False);
    if not C.AfterValue(',', '}', Sep) then
      Exit(False);
    if Sep <> ',' then
      Break;
    if not C.TakeKey(K, IsEnd) then
      Exit(False);
    if IsEnd then
      Exit(False);
  end;
  { 尾随内容与 DOM 同拒 }
  Result := C.AtEnd;
end;

function TryJsonObjectStrField(const AJson: TStringView; const AKey: string;
  out AVal: string): Boolean;
var
  Kd: TJsonTokenKind;
  V: TStringView;
begin
  AVal := '';
  Result := FindObjectField(AJson, AKey, Kd, V);
  if not Result then
    Exit;
  if Kd = jtkString then
    DecodeStrInto(V, AVal);
end;

function TryJsonObjectIntField(const AJson: TStringView; const AKey: string;
  out AVal: Int64): Boolean;
var
  Kd: TJsonTokenKind;
  V: TStringView;
  D: Double;
  N: Int64;
begin
  AVal := 0;
  Result := FindObjectField(AJson, AKey, Kd, V);
  if not Result then
    Exit;
  if Kd = jtkInt then
  begin
    if ParseInt64(V.Data, V.Len, N) then
      AVal := N;
  end
  else if Kd = jtkFloat then
  begin
    if ParseDouble(V.Data, V.Len, D) then
      AVal := Int64(Trunc(D));
  end;
end;

function EventKindIdOfEnvelope(const V: TStringView;
  const K: TJsonTokenKind): TEventKindId;
begin
  if K <> jtkString then
    Exit(ekiOther);
  { 长度分派：五个 EK_* 长度互异（13/14/16/17/22），每事件至多一次字节
    比较。旧路逐条做 5 次 TStringView.Equals，每次构造 2 个 TByteSpan →
    RequireNonEmptyPointer 守卫；63k 夹具实测该守卫族 123.4M Ir/12.88%。 }
  case V.Len of
    13:
      if ViewEqLit(V, 'session_state', 13) then
        Exit(ekiSessionState);
    14:
      if ViewEqLit(V, 'meta_compacted', 14) then
        Exit(ekiMetaCompacted);
    16:
      if ViewEqLit(V, 'message_appended', 16) then
        Exit(ekiMessageAppended);
    17:
      if ViewEqLit(V, 'workspace_changed', 17) then
        Exit(ekiWorkspaceChanged);
    22:
      if ViewEqLit(V, 'checkpoint_rolled_back', 22) then
        Exit(ekiCheckpointRolledBack);
  end;
  { 转义兜底：本仓 writer 的 kind 恒为字面量；含转义时按解码文本判定，
    与旧路（先解码再比串）同域。转义只会让原文更长，不会命中上面的
    字面量长度，故兜底仍可达。 }
  if (V.Len > 0) and
    (ScanFindSubstring(PAnsiChar(V.Data), V.Len, '\', 1) >= 0) then
    Exit(EventKindIdOf(DecodeStrTok(V)));
  Result := ekiOther;
end;

{ 规范信封快径：本仓 writer（EventToJSON）恒按
  `{"id":"…","ts":"…","source":"…","kind":"…","payload":…}` 紧凑序落行。
  该形态下逐字段派发（TakeKey/EvFieldOf/AfterValue + 键名串扫描）是纯开销：
  63k 夹具实测信封扫描 512.3M Ir / 79.9%，其中 TakeKey 子树 147.2M。
  快径按固定分隔串推进，只保留值串扫描与 payload 结构校验；任何形态偏差
  （空白/异序/重复键/尾随字节）即返回 False，由通用核按原语义重扫——
  接受域只会是该通用核的子集，报错面与旧实现逐字节一致。 }
function LineHasLit(const ALine: TStringView; const AAt: SizeUInt;
  const ALit: PAnsiChar; const ALitLen: SizeUInt): Boolean; inline;
var
  P, Q: PAnsiChar;
  N: SizeUInt;
begin
  if AAt + ALitLen > ALine.Len then
    Exit(False);
  P := ALine.Data + AAt;
  Q := ALit;
  N := ALitLen;
  { 定长分隔串按字宽比较（x86_64 允许非对齐读）：6~11 B 的字面量在
    63k 行上各出现 4 次，逐字节环比函数调用是主要自持成本。 }
  while N >= 8 do
  begin
    if PUInt64(P)^ <> PUInt64(Q)^ then
      Exit(False);
    Inc(P, 8);
    Inc(Q, 8);
    Dec(N, 8);
  end;
  while N > 0 do
  begin
    if P^ <> Q^ then
      Exit(False);
    Inc(P);
    Inc(Q);
    Dec(N);
  end;
  Result := True;
end;

function ScanEventEnvelopeCanonical(const ALine: TStringView;
  out AEnv: TEventEnvelopeView): Boolean;
var
  P, C: SizeUInt;
  Tok: TStringView;
  SErr: string;
begin
  Result := False;
  if ALine.Len < 8 then
    Exit;
  if not LineHasLit(ALine, 0, '{"id":', 6) then
    Exit;
  P := 6;
  if not JsonScanStringToken(ALine.Data + P, ALine.Len - P, Tok, C, SErr) then
    Exit;
  AEnv.Id := TStringView.Create(ALine.Data + P + 1, C - 2);
  AEnv.IdKind := jtkString;
  Inc(P, C);
  if not LineHasLit(ALine, P, ',"ts":', 6) then
    Exit;
  Inc(P, 6);
  if not JsonScanStringToken(ALine.Data + P, ALine.Len - P, Tok, C, SErr) then
    Exit;
  AEnv.Ts := TStringView.Create(ALine.Data + P + 1, C - 2);
  AEnv.TsKind := jtkString;
  Inc(P, C);
  if not LineHasLit(ALine, P, ',"source":', 10) then
    Exit;
  Inc(P, 10);
  if not JsonScanStringToken(ALine.Data + P, ALine.Len - P, Tok, C, SErr) then
    Exit;
  AEnv.Source := TStringView.Create(ALine.Data + P + 1, C - 2);
  AEnv.SourceKind := jtkString;
  Inc(P, C);
  if not LineHasLit(ALine, P, ',"kind":', 8) then
    Exit;
  Inc(P, 8);
  if not JsonScanStringToken(ALine.Data + P, ALine.Len - P, Tok, C, SErr) then
    Exit;
  AEnv.Kind := TStringView.Create(ALine.Data + P + 1, C - 2);
  AEnv.KindKind := jtkString;
  Inc(P, C);
  if not LineHasLit(ALine, P, ',"payload":', 11) then
    Exit;
  Inc(P, 11);
  if not JsonScanSkipValue(ALine.Data + P, ALine.Len - P, C, SErr) then
    Exit;
  AEnv.Payload := ALine.Slice(P, C);
  AEnv.HasPayload := True;
  Inc(P, C);
  if (P + 1 <> ALine.Len) or (ALine.Data[P] <> '}') then
    Exit;
  AEnv.KindId := EventKindIdOfEnvelope(AEnv.Kind, AEnv.KindKind);
  Result := True;
end;

function ScanEventEnvelopeGeneric(const ALine: TStringView;
  out AEnv: TEventEnvelopeView; out AErr: string): Boolean; forward;

function ScanEventEnvelope(const ALine: TStringView;
  out AEnv: TEventEnvelopeView; out AErr: string): Boolean;
begin
  AErr := '';
  AEnv := Default(TEventEnvelopeView);
  if ScanEventEnvelopeCanonical(ALine, AEnv) then
    Exit(True);
  Result := ScanEventEnvelopeGeneric(ALine, AEnv, AErr);
end;

{ 通用信封扫描核（单源）：字段首次出现生效；payload 只定位跨度不解析。
  循环序与旧实现一致，故重复键/尾随垃圾/坏 token 的报错面不变。 }
function ScanEventEnvelopeGeneric(const ALine: TStringView;
  out AEnv: TEventEnvelopeView; out AErr: string): Boolean;
var
  C: TJsonCursor;
  K, V: TStringView;
  Kd: TJsonTokenKind;
  IsEnd, Consumed: Boolean;
  Sep: AnsiChar;
  Seen: TEvSeen;
  ScanErr: string;
begin
  AErr := '';
  AEnv := Default(TEventEnvelopeView);
  C.Init(ALine, ScanErr);
  if not C.Take(Kd, V) then
  begin
    AErr := C.Err;
    Exit(False);
  end;
  if Kd <> jtkBeginObject then
  begin
    AErr := 'event root not object';
    Exit(False);
  end;
  Seen := [];
  if not C.TakeKey(K, IsEnd) then
  begin
    AErr := C.Err;
    Exit(False);
  end;
  while not IsEnd do
  begin
    if not C.Take(Kd, V) then
    begin
      AErr := C.Err;
      Exit(False);
    end;
    Consumed := False;
    case EvFieldOf(K) of
      efId:
        if not (efId in Seen) then
        begin
          AEnv.Id := V;
          AEnv.IdKind := Kd;
          Include(Seen, efId);
        end;
      efTs:
        if not (efTs in Seen) then
        begin
          AEnv.Ts := V;
          AEnv.TsKind := Kd;
          Include(Seen, efTs);
        end;
      efSource:
        if not (efSource in Seen) then
        begin
          AEnv.Source := V;
          AEnv.SourceKind := Kd;
          Include(Seen, efSource);
        end;
      efKind:
        if not (efKind in Seen) then
        begin
          AEnv.Kind := V;
          AEnv.KindKind := Kd;
          Include(Seen, efKind);
        end;
      efPayload:
        if not (efPayload in Seen) then
        begin
          Include(Seen, efPayload);
          if not C.SkipValueView(Kd, AEnv.Payload) then
          begin
            AErr := C.Err;
            Exit(False);
          end;
          AEnv.HasPayload := True;
          Consumed := True;
        end;
    end;
    if not Consumed and (not C.SkipValue(Kd)) then
    begin
      AErr := C.Err;
      Exit(False);
    end;
    if not C.AfterValue(',', '}', Sep) then
    begin
      AErr := C.Err;
      Exit(False);
    end;
    if Sep <> ',' then
      Break;
    if not C.TakeKey(K, IsEnd) then
    begin
      AErr := C.Err;
      Exit(False);
    end;
    if IsEnd then
    begin
      AErr := kJsonParseErrorText;
      Exit(False);
    end;
  end;
  { T-11 fail-closed：根值之后必须只剩空白——否则 `{...}x` 这类尾随垃圾会被
    静默收下（DOM 判非法）。与 TryMessageFromView 的收尾同一条不变量。 }
  if not C.AtEnd then
  begin
    AErr := kJsonParseErrorText;
    Exit(False);
  end;
  AEnv.KindId := EventKindIdOfEnvelope(AEnv.Kind, AEnv.KindKind);
  Result := True;
end;

function TryEventEnvelopeFromView(const Line: TStringView;
  out AEnv: TEventEnvelopeView; out Err: string): Boolean;
begin
  Result := ScanEventEnvelope(Line, AEnv, Err);
end;

function TryEventFromView(const Line: TStringView; out E: TEvent;
  out Err: string): Boolean;
var
  Env: TEventEnvelopeView;
begin
  Err := '';
  E.Id := '';
  E.Ts := '';
  E.Source := '';
  E.Kind := '';
  E.Payload := JSON_EMPTY_OBJECT;
  if not ScanEventEnvelope(Line, Env, Err) then
    Exit(False);
  if Env.IdKind = jtkString then
    DecodeStrInto(Env.Id, E.Id);
  if Env.TsKind = jtkString then
    DecodeStrInto(Env.Ts, E.Ts);
  if Env.SourceKind = jtkString then
    DecodeStrInto(Env.Source, E.Source);
  if Env.KindKind = jtkString then
    DecodeStrInto(Env.Kind, E.Kind);
  if Env.HasPayload then
    E.Payload := TOwnedJson(Env.Payload.ToString);
  Result := True;
end;

function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean;
begin
  Result := TryEventFromView(TStringView.FromStr(Json), E, Err);
end;

function TryStreamDeltaFromJSON(const Json: string; out D: TStreamDelta;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  KindStr, Fr: string;
  K: TStreamDeltaKind;
begin
  D.Kind := sdkTextDelta;
  D.BlockId := '';
  D.Text := '';
  D.ToolId := '';
  D.ToolName := '';
  D.ToolIndex := -1;
  D.ToolArgsFrag := '';
  D.ToolInput := '';
  D.FinishReason := frUnknown;
  D.Usage := EmptyUsage;
  D.HasUsage := False;
  D.ErrorCode := '';
  D.ErrorMessage := '';
  D.Done := False;
  if not TryParseRootObject(Json, 'delta', Doc, Root, Err) then
    Exit(False);
  KindStr := ViewToStr(Root.ObjectGet('kind').AsStr);
  if not TryStrToStreamDeltaKind(KindStr, K) then
  begin
    Err := 'unknown delta kind';
    Exit(False);
  end;
  D.Kind := K;
  D.BlockId := ViewToStr(Root.ObjectGet('block_id').AsStr);
  D.Text := ViewToStr(Root.ObjectGet('text').AsStr);
  D.ToolId := ViewToStr(Root.ObjectGet('tool_id').AsStr);
  D.ToolName := ViewToStr(Root.ObjectGet('tool_name').AsStr);
  if Root.ObjectHas('tool_index') then
    D.ToolIndex := Integer(Root.ObjectGet('tool_index').AsInt)
  else
    D.ToolIndex := -1;
  D.ToolArgsFrag := ViewToStr(Root.ObjectGet('tool_args_frag').AsStr);
  { R924：坏原文经字符串键保存；还原为原文，fold 再判 InputError。 }
  if Root.ObjectHas('tool_input_raw') then
    D.ToolInput := TOwnedJson(ViewToStr(Root.ObjectGet('tool_input_raw').AsStr))
  else if Root.ObjectHas('tool_input') then
    D.ToolInput := ReadOwnedJsonSubtree(Root.ObjectGet('tool_input'));
  Fr := ViewToStr(Root.ObjectGet('finish_reason').AsStr);
  if Fr <> '' then
  begin
    if not TryStrToFinishReason(Fr, D.FinishReason) then
      D.FinishReason := frUnknown;
  end;
  D.HasUsage := Root.ObjectGet('has_usage').AsBool;
  if Root.ObjectHas('usage') then
    ParseUsage(Root.ObjectGet('usage'), D.Usage);
  D.ErrorCode := ViewToStr(Root.ObjectGet('error_code').AsStr);
  D.ErrorMessage := ViewToStr(Root.ObjectGet('error_message').AsStr);
  D.Done := Root.ObjectGet('done').AsBool;
  Err := '';
  Result := True;
end;

function TryToolSpecFromJSON(const Json: string; out S: TToolSpec;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  Cl, Se: string;
begin
  S.Name := '';
  S.Description := '';
  S.Input := '';
  S.Class_ := pcPure;
  S.SideEffect := seNone;
  S.Exposure := teDirect;
  if not TryParseRootObject(Json, 'toolspec', Doc, Root, Err) then
    Exit(False);
  S.Name := ViewToStr(Root.ObjectGet('name').AsStr);
  S.Description := ViewToStr(Root.ObjectGet('description').AsStr);
  if Root.ObjectHas('input') then
    S.Input := ReadOwnedJsonSubtree(Root.ObjectGet('input'))
  else
    S.Input := JSON_EMPTY_OBJECT;
  Cl := ViewToStr(Root.ObjectGet('class').AsStr);
  if Cl = '' then
    S.Class_ := pcPure
  else if not TryStrToPermissionClass(Cl, S.Class_) then
  begin
    Err := 'bad permission class';
    Exit(False);
  end;
  Se := ViewToStr(Root.ObjectGet('side_effect').AsStr);
  if Se = '' then
    S.SideEffect := seNone
  else if not TryStrToSideEffect(Se, S.SideEffect) then
  begin
    Err := 'bad side_effect';
    Exit(False);
  end;
  { S6: exposure（可选字段，缺失默认 teDirect） }
  if Root.ObjectHas('exposure') then
  begin
    if not TryStrToToolExposure(ViewToStr(Root.ObjectGet('exposure').AsStr),
      S.Exposure) then
    begin
      Err := 'bad exposure';
      Exit(False);
    end;
  end;
  { S8: capabilities（可选字段，缺失默认 DefaultToolCapabilities） }
  S.Capabilities := DefaultToolCapabilities;
  if Root.ObjectHas('capabilities') then
  begin
    if not TryToolCapabilitiesFromJSON(
      JsonStringify(Root.ObjectGet('capabilities')), S.Capabilities) then
    begin
      Err := 'bad capabilities';
      Exit(False);
    end;
  end;
  Err := '';
  Result := True;
end;

end.
