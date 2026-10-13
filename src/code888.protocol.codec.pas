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
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text.view,
  code888.protocol.types;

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

procedure ClearToolCall(var C: TToolCall);
begin
  C.Id := '';
  C.Name := '';
  C.Input := '';
  C.Status := tsPending;
end;

procedure ClearToolResult(var R: TToolResult);
begin
  R.Id := '';
  R.Ok := False;
  R.BodyKind := trbJson;
  R.Output := '';
  R.Text := '';
  R.Error := '';
end;

procedure ClearPartPayload(var P: TPart);
begin
  P.Text := '';
  ClearToolCall(P.ToolUse);
  ClearToolResult(P.ToolResult);
  P.ImageRef := '';
  P.DurationMs := 0;
  P.Metadata := '';
end;

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function RawOrEmptyObject(const Raw: TOwnedJson): string;
begin
  if Raw = '' then
    Result := JSON_EMPTY_OBJECT
  else
    Result := string(Raw);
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
begin
  C := DefaultToolCapabilities;
  Doc := JsonParse(Json);
  if Doc.HasError or not Doc.Root.IsObject then
    Exit(False);
  V := Doc.Root;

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
  B.Key('status'); B.Str(ToolStatusToStr(C.Status));
end;

function ToolCallToBuilder(B: IJsonBuilder; const C: TToolCall): Boolean;
begin
  B.BeginObject;
  EmitToolCallFields(B, C);
  B.EndObject;
  Result := True;
end;

function ToolResultToBuilder(B: IJsonBuilder; const R: TToolResult): Boolean;
begin
  B.BeginObject;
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
      begin
        B.Key('id'); B.Str(P.ToolResult.Id);
        B.Key('ok'); B.Bool(P.ToolResult.Ok);
        B.Key('body_kind');
        B.Str(ToolResultBodyKindToStr(P.ToolResult.BodyKind));
        if P.ToolResult.BodyKind = trbJson then
        begin
          B.Key('output');
          B.RawJson(RawOrEmptyObject(P.ToolResult.Output));
        end;
        if P.ToolResult.BodyKind = trbText then
        begin
          B.Key('text');
          B.Str(P.ToolResult.Text);
        end;
        if (P.ToolResult.Error <> '') or (P.ToolResult.BodyKind = trbError) then
        begin
          B.Key('error');
          B.Str(P.ToolResult.Error);
        end;
      end;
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
    B.Key('tool_input');
    B.RawJson(RawOrEmptyObject(D.ToolInput));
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

{ ── FromJSON helpers ─────────────────────────────────────────────────── }

function ReadOwnedJsonSubtree(const V: TJsonValue): TOwnedJson;
begin
  if not V.IsValid then
    Exit(TOwnedJson(JSON_EMPTY_OBJECT));
  Result := TOwnedJson(JsonStringify(V));
end;

function ParseBudget(const V: TJsonValue; out Bud: TBudget): Boolean;
var
  F: TJsonValue;
begin
  Bud := EmptyBudget;
  if not V.IsObject then
    Exit(True);
  F := V.ObjectGet('tokens_used');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.TokensUsed := F.AsInt;
  F := V.ObjectGet('tokens_limit');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.TokensLimit := F.AsInt;
  F := V.ObjectGet('tools_used');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.ToolsUsed := F.AsInt;
  F := V.ObjectGet('tools_limit');
  if F.IsValid and (F.Kind in [jnkInt, jnkReal]) then
    Bud.ToolsLimit := F.AsInt;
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

function ParseToolCallFields(const V: TJsonValue; out C: TToolCall;
  out Err: string): Boolean;
var
  St: string;
begin
  ClearToolCall(C);
  if not V.IsObject then
  begin
    Err := 'tool_use not object';
    Exit(False);
  end;
  C.Id := ViewToStr(V.ObjectGet('id').AsStr);
  C.Name := ViewToStr(V.ObjectGet('name').AsStr);
  if V.ObjectHas('input') then
    C.Input := ReadOwnedJsonSubtree(V.ObjectGet('input'))
  else
    C.Input := JSON_EMPTY_OBJECT;
  St := ViewToStr(V.ObjectGet('status').AsStr);
  if St = '' then
    C.Status := tsPending
  else if not TryStrToToolStatus(St, C.Status) then
  begin
    Err := 'bad tool status';
    Exit(False);
  end;
  Err := '';
  Result := True;
end;

function ParseToolResultFields(const V: TJsonValue; out R: TToolResult;
  out Err: string): Boolean;
var
  Bk: string;
begin
  ClearToolResult(R);
  if not V.IsObject then
  begin
    Err := 'tool_result not object';
    Exit(False);
  end;
  R.Id := ViewToStr(V.ObjectGet('id').AsStr);
  { AsBool 缺键/非 bool 一律 False——无须二次判断 }
  R.Ok := V.ObjectGet('ok').AsBool;
  Bk := ViewToStr(V.ObjectGet('body_kind').AsStr);
  if Bk = '' then
  begin
    if V.ObjectHas('error') and (not R.Ok) then
      R.BodyKind := trbError
    else if V.ObjectHas('text') then
      R.BodyKind := trbText
    else
      R.BodyKind := trbJson;
  end
  else if not TryStrToToolResultBodyKind(Bk, R.BodyKind) then
  begin
    Err := 'bad body_kind';
    Exit(False);
  end;
  if V.ObjectHas('output') then
    R.Output := ReadOwnedJsonSubtree(V.ObjectGet('output'));
  R.Text := ViewToStr(V.ObjectGet('text').AsStr);
  R.Error := ViewToStr(V.ObjectGet('error').AsStr);
  Err := '';
  Result := True;
end;

function ParsePartValue(const V: TJsonValue; out P: TPart;
  out Err: string): Boolean;
var
  KindStr: string;
  K: TPartKind;
  Call: TToolCall;
  Res: TToolResult;
begin
  ClearPartPayload(P);
  if not V.IsObject then
  begin
    Err := 'part not object';
    Exit(False);
  end;
  if not V.ObjectHas('kind') then
  begin
    Err := 'part missing kind';
    Exit(False);
  end;
  KindStr := ViewToStr(V.ObjectGet('kind').AsStr);
  if not TryStrToPartKind(KindStr, K) then
  begin
    Err := 'unknown part kind: ' + KindStr;
    Exit(False);
  end;
  P.Kind := K;
  case K of
    pkText, pkThinking:
      begin
        P.Text := ViewToStr(V.ObjectGet('text').AsStr);
        { K68：可选时长（缺省 0 = 旧存档） }
        if (K = pkThinking) and V.ObjectHas('duration_ms') then
          P.DurationMs := V.ObjectGet('duration_ms').AsInt;
      end;
    pkImage:
      begin
        if V.ObjectHas('image_ref') then
          P.ImageRef := ViewToStr(V.ObjectGet('image_ref').AsStr)
        else
          P.ImageRef := ViewToStr(V.ObjectGet('image').AsStr);
      end;
    pkToolUse:
      begin
        if not ParseToolCallFields(V, Call, Err) then
          Exit(False);
        P.ToolUse := Call;
      end;
    pkToolResult:
      begin
        if not ParseToolResultFields(V, Res, Err) then
          Exit(False);
        P.ToolResult := Res;
      end;
  end;
  { T-P9：缺键即空（旧存档兼容）；有键则子树收纳 }
  if V.ObjectHas('metadata') then
    P.Metadata := ReadOwnedJsonSubtree(V.ObjectGet('metadata'));
  Err := '';
  Result := True;
end;

function TryPartFromJSON(const Json: string; out P: TPart;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
begin
  ClearPartPayload(P);
  Doc := JsonParse(Json);
  if Doc.HasError then
  begin
    Err := 'json parse error';
    Exit(False);
  end;
  Result := ParsePartValue(Doc.Root, P, Err);
end;

{ P9: Try*FromJSON 公共前奏——解析 + 根必须为对象（4 处重复样板收敛）。
  ADoc 经 out 交还调用方保持存活——Root 指向 Doc 树，Doc 释放则悬垂。 }
function TryParseRootObject(const Json, AName: string; out ADoc: IJsonDocument;
  out Root: TJsonValue; out Err: string): Boolean;
begin
  ADoc := JsonParse(Json);
  if ADoc.HasError then
  begin
    Err := 'json parse error';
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

function TryMessageFromJSON(const Json: string; out M: TMessage;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Parts, One: TJsonValue;
  RoleStr, PhaseStr: string;
  R: TMessageRole;
  Ph: TMessagePhase;
  I, N: UInt32;
  Part: TPart;
begin
  M.Id := '';
  M.Role := mrUser;
  SetLength(M.Parts, 0);
  M.Budget := EmptyBudget;
  M.Phase := mpNone;

  if not TryParseRootObject(Json, 'message', Doc, Root, Err) then
    Exit(False);
  { 禁止 Message 级 tools[] 第二真源 }
  if Root.ObjectHas('tools') then
  begin
    Err := 'forbidden Message.tools second source';
    Exit(False);
  end;
  M.Id := ViewToStr(Root.ObjectGet('id').AsStr);
  RoleStr := ViewToStr(Root.ObjectGet('role').AsStr);
  if not TryStrToRole(RoleStr, R) then
  begin
    Err := 'unknown role: ' + RoleStr;
    Exit(False);
  end;
  M.Role := R;
  if Root.ObjectHas('phase') then
  begin
    PhaseStr := ViewToStr(Root.ObjectGet('phase').AsStr);
    if not TryStrToPhase(PhaseStr, Ph) then
    begin
      Err := 'unknown phase';
      Exit(False);
    end;
    M.Phase := Ph;
  end;
  if Root.ObjectHas('budget') then
    ParseBudget(Root.ObjectGet('budget'), M.Budget);
  if Root.ObjectHas('parts') then
  begin
    Parts := Root.ObjectGet('parts');
    if not Parts.IsArray then
    begin
      Err := 'parts not array';
      Exit(False);
    end;
    N := Parts.ArrayLen;
    SetLength(M.Parts, Integer(N));
    if N > 0 then
      for I := 0 to N - 1 do
      begin
        One := Parts.ArrayGet(I);
        if not ParsePartValue(One, Part, Err) then
          Exit(False);
        M.Parts[Integer(I)] := Part;
      end;
  end;
  Err := '';
  Result := True;
end;

function TryEventFromJSON(const Json: string; out E: TEvent;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  E.Id := '';
  E.Ts := '';
  E.Source := '';
  E.Kind := '';
  E.Payload := '';
  if not TryParseRootObject(Json, 'event', Doc, Root, Err) then
    Exit(False);
  E.Id := ViewToStr(Root.ObjectGet('id').AsStr);
  E.Ts := ViewToStr(Root.ObjectGet('ts').AsStr);
  E.Source := ViewToStr(Root.ObjectGet('source').AsStr);
  E.Kind := ViewToStr(Root.ObjectGet('kind').AsStr);
  if Root.ObjectHas('payload') then
    E.Payload := ReadOwnedJsonSubtree(Root.ObjectGet('payload'))
  else
    E.Payload := JSON_EMPTY_OBJECT;
  Err := '';
  Result := True;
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
  if Root.ObjectHas('tool_input') then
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
