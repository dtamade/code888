unit code888.protocol.fold;
{**
 * protocol.fold — 流式折叠（StreamDelta → assistant Message 纯函数）。
 * 消费 validate 门控 + types 构造；分段累积 Flush 一次拼接 O(total)。
 * Fake/provider/门测/runtime 共用同一路径，禁止测试内重实现。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types,
  code888.protocol.validate,
  nextpas.core.text;

type
  { 累加器：只经 Init/Apply/Finish 操作，不直写字段。 }
  TAssistantBuild = record
    TextAcc: string;
    ThinkAcc: string;
    { 分段累积：delta 只追加分段，Flush 时一次定长拼接（O(total)） }
    TextSegs: array of string;
    TextSegCount: Integer;
    TextTotal: Integer;
    ThinkSegs: array of string;
    ThinkSegCount: Integer;
    ThinkTotal: Integer;
    ToolParts: array of TPart;
    ToolPartCount: Integer; { 有效前缀长；Length = 容量（倍增） }
    { 单 open 镜像（兼容旧读法）；并行 tool 以 OpenTools[] 为准 }
    OpenTool: TToolCall;
    HasOpenTool: Boolean;
    { 多 index 并行 tool_use（OpenAI tool_calls[] 交错 start） }
    OpenTools: array of TToolCall;
    OpenToolCount: Integer; { 有效前缀长；Length = 容量（倍增） }
    FinishReason: TFinishReason;
    Usage: TTokenUsage;
    HasUsage: Boolean;
    Done: Boolean;
    Failed: Boolean;
    ErrorCode: string;
    ErrorMessage: string;
  end;

function InitAssistantBuild: TAssistantBuild;
function ApplyStreamDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
function FinishAssistantMessage(const B: TAssistantBuild; const AId: string;
  out M: TMessage; out Err: string): Boolean;
{ K73：多段思考窗口时长列表（逐窗口墙钟 ms；与 part 序列按序配对） }
function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  AThinkMs: Int64 = 0): Boolean; overload;
{ K73：多段盖章——第 k 个 pkThinking part 盖 AThinkMsList[k]（>0 才盖；
  列表短于 part 数 = 余下不盖，向后兼容旧存档/单值调用） }
function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  const AThinkMsList: TInt64Array): Boolean; overload;
{ R-B82 MC2b：取消半截折叠（安全前缀）。只保留 text/thinking 公开前缀；
  工具调用一律不入历史（避免伪造结果，deepseek interruptedBlocks 同规）；
  空/空白前缀返 False 不补造空回答。成功消息 M.Cancelled=True、
  Phase=mpCommentary；无 message_end 也能折叠（与 FoldStreamDeltas 的
  严格终态判定互不影响）。 }
function FoldStreamDeltasPartial(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string): Boolean;
{ K71：头后流中断判定——deltas 含 transport_error 类 sdkError 即判
  中断（K69 双泵 SynthError 收束的下游指纹）。runtime 整轮重试以此
  为唯一判定源：确定性错误（protocol_malformed 等）绝不重试。
  K82 反哺：同构原语已下沉 core StreamHasError（枚举错误码域）；
  本域为字符串指纹域（存档兼容），保持本地不换用 }
function StreamDeltasTransportBroken(
  const ADeltas: array of TStreamDelta): Boolean;

implementation

{ 容量倍增：均摊 O(1) 追加；零拷贝证据=复用已有容量，仅耗尽时 doubling }
function BuildNextCap(AOldCap, ANeed: Integer): Integer;
begin
  Result := AOldCap * 2;
  if Result < 4 then
    Result := 4;
  if Result < ANeed then
    Result := ANeed;
end;

procedure EnsureTextSegCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.TextSegs) < ANeed then
    SetLength(B.TextSegs, BuildNextCap(Length(B.TextSegs), ANeed));
end;

procedure EnsureThinkSegCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.ThinkSegs) < ANeed then
    SetLength(B.ThinkSegs, BuildNextCap(Length(B.ThinkSegs), ANeed));
end;

procedure EnsurePartCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.ToolParts) < ANeed then
    SetLength(B.ToolParts, BuildNextCap(Length(B.ToolParts), ANeed));
end;

procedure EnsureOpenCap(var B: TAssistantBuild; ANeed: Integer);
begin
  if Length(B.OpenTools) < ANeed then
    SetLength(B.OpenTools, BuildNextCap(Length(B.OpenTools), ANeed));
end;

{ 分段追加：delta 文本只存引用，不做全串拷贝 }
procedure AppendTextSeg(var B: TAssistantBuild; const S: string);
begin
  if S = '' then
    Exit;
  EnsureTextSegCap(B, B.TextSegCount + 1);
  B.TextSegs[B.TextSegCount] := S;
  Inc(B.TextSegCount);
  Inc(B.TextTotal, Length(S));
end;

procedure AppendThinkSeg(var B: TAssistantBuild; const S: string);
begin
  if S = '' then
    Exit;
  EnsureThinkSegCap(B, B.ThinkSegCount + 1);
  B.ThinkSegs[B.ThinkSegCount] := S;
  Inc(B.ThinkSegCount);
  Inc(B.ThinkTotal, Length(S));
end;

function HasTextSegs(const B: TAssistantBuild): Boolean;
begin
  Result := (B.TextSegCount > 0) or (B.TextAcc <> '');
end;

function HasThinkSegs(const B: TAssistantBuild): Boolean;
begin
  Result := (B.ThinkSegCount > 0) or (B.ThinkAcc <> '');
end;

{ 一次定长拼接：单次 SetLength + Move（O(total)，无逐 delta 全串拷贝） }
function JoinSegs(const Segs: array of string; ACount, ATotal: Integer;
  const Legacy: string): string;
var
  I, L, Off: Integer;
begin
  if (ACount = 0) and (Legacy = '') then
    Exit('');
  if (ACount = 0) then
    Exit(Legacy);
  if (Legacy <> '') then
  begin
    ATotal := ATotal + Length(Legacy);
  end;
  SetLength(Result, ATotal);
  Off := 0;
  if Legacy <> '' then
  begin
    L := Length(Legacy);
    Move(Legacy[1], Result[Off + 1], L * SizeOf(Char));
    Off := L;
  end;
  for I := 0 to ACount - 1 do
  begin
    L := Length(Segs[I]);
    if L = 0 then
      Continue;
    Move(Segs[I][1], Result[Off + 1], L * SizeOf(Char));
    Inc(Off, L);
  end;
end;

function TakeTextAcc(var B: TAssistantBuild): string;
var
  I: Integer;
begin
  Result := JoinSegs(B.TextSegs, B.TextSegCount, B.TextTotal, B.TextAcc);
  for I := 0 to B.TextSegCount - 1 do
    B.TextSegs[I] := '';
  B.TextSegCount := 0;
  B.TextTotal := 0;
  B.TextAcc := '';
end;

function TakeThinkAcc(var B: TAssistantBuild): string;
var
  I: Integer;
begin
  Result := JoinSegs(B.ThinkSegs, B.ThinkSegCount, B.ThinkTotal, B.ThinkAcc);
  for I := 0 to B.ThinkSegCount - 1 do
    B.ThinkSegs[I] := '';
  B.ThinkSegCount := 0;
  B.ThinkTotal := 0;
  B.ThinkAcc := '';
end;

function PeekTextAcc(const B: TAssistantBuild): string;
begin
  Result := JoinSegs(B.TextSegs, B.TextSegCount, B.TextTotal, B.TextAcc);
end;

function PeekThinkAcc(const B: TAssistantBuild): string;
begin
  Result := JoinSegs(B.ThinkSegs, B.ThinkSegCount, B.ThinkTotal, B.ThinkAcc);
end;

procedure AppendToolPart(var B: TAssistantBuild; const P: TPart);
begin
  EnsurePartCap(B, B.ToolPartCount + 1);
  B.ToolParts[B.ToolPartCount] := P;
  Inc(B.ToolPartCount);
end;

function InitAssistantBuild: TAssistantBuild;
begin
  Result.TextAcc := '';
  Result.ThinkAcc := '';
  SetLength(Result.TextSegs, 0);
  Result.TextSegCount := 0;
  Result.TextTotal := 0;
  SetLength(Result.ThinkSegs, 0);
  Result.ThinkSegCount := 0;
  Result.ThinkTotal := 0;
  SetLength(Result.ToolParts, 0);
  Result.ToolPartCount := 0;
  Result.OpenTool.Id := '';
  Result.OpenTool.Name := '';
  Result.OpenTool.Input := '';
  Result.OpenTool.Status := tsPending;
  Result.HasOpenTool := False;
  SetLength(Result.OpenTools, 0);
  Result.OpenToolCount := 0;
  Result.FinishReason := frUnknown;
  Result.Usage := EmptyUsage;
  Result.HasUsage := False;
  Result.Done := False;
  Result.Failed := False;
  Result.ErrorCode := '';
  Result.ErrorMessage := '';
end;

function FindOpenToolIndex(const B: TAssistantBuild; const AId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if AId <> '' then
  begin
    for I := 0 to B.OpenToolCount - 1 do
      if B.OpenTools[I].Id = AId then
        Exit(I);
  end;
  { 无 id 时：仅当恰好一个 open 可消歧 }
  if (AId = '') and (B.OpenToolCount = 1) then
    Result := 0;
end;

procedure SyncOpenToolMirror(var B: TAssistantBuild);
var
  N: Integer;
begin
  N := B.OpenToolCount;
  B.HasOpenTool := N > 0;
  if N > 0 then
    B.OpenTool := B.OpenTools[N - 1]
  else
    B.OpenTool := Default(TToolCall);
end;

procedure RemoveOpenToolAt(var B: TAssistantBuild; AIndex: Integer);
var
  I, N: Integer;
begin
  N := B.OpenToolCount;
  if (AIndex < 0) or (AIndex >= N) then
    Exit;
  for I := AIndex to N - 2 do
    B.OpenTools[I] := B.OpenTools[I + 1];
  Dec(B.OpenToolCount);
  ClearToolCall(B.OpenTools[B.OpenToolCount]);
  SyncOpenToolMirror(B);
end;

procedure FlushAccums(var B: TAssistantBuild);
var
  S: string;
begin
  if HasThinkSegs(B) then
  begin
    S := TakeThinkAcc(B);
    AppendToolPart(B, MakeThinkingPart(S));
  end;
  if HasTextSegs(B) then
  begin
    S := TakeTextAcc(B);
    AppendToolPart(B, MakeTextPart(S));
  end;
end;

{ ── 应用子域：按 kind 分派的小过程（var/const 原位操作，无拷贝） ── }

function ApplyToolUseStart(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  N, I: Integer;
begin
  { 允许多 index 并行 open（同 id 重复 start 仍拒绝） }
  if (D.ToolId <> '') and (FindOpenToolIndex(B, D.ToolId) >= 0) then
  begin
    Err := 'ApplyStreamDelta: duplicate tool_use_start id';
    Exit(False);
  end;
  { P9: 空 id start 同判——FindOpenToolIndex 无 id 时仅在恰好一个 open
    时返回 0（无法消歧），须显式扫描空 id 重复（混合 [t1]+空 id 合法） }
  if D.ToolId = '' then
    for I := 0 to B.OpenToolCount - 1 do
      if B.OpenTools[I].Id = '' then
      begin
        Err := 'ApplyStreamDelta: duplicate tool_use_start id';
        Exit(False);
      end;
  if B.OpenToolCount = 0 then
    FlushAccums(B); { 首个 tool 前冲刷 text/thinking }
  EnsureOpenCap(B, B.OpenToolCount + 1);
  N := B.OpenToolCount;
  Inc(B.OpenToolCount);
  B.OpenTools[N].Id := D.ToolId;
  B.OpenTools[N].Name := D.ToolName;
  B.OpenTools[N].Input := JSON_EMPTY_OBJECT;
  B.OpenTools[N].InputError := '';
  B.OpenTools[N].Status := tsPending;
  SyncOpenToolMirror(B);
  Err := '';
  Result := True;
end;

function ApplyToolUseEnd(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  Oi: Integer;
  Call: TToolCall;
begin
  Oi := FindOpenToolIndex(B, D.ToolId);
  if Oi < 0 then
  begin
    { R-G13：end-without-open 一律拒绝（orphan 不再容错成 part；
      已逐出 id 重放同判——FindOpenToolIndex 仅命中当前 open）。
      否决备选“已逐出 id 表”：唯一调用方 ApplyStreamDelta 分发对
      False 同判，无需区分 orphan/重放；且免在公开 Build 上增状态。 }
    Err := 'ApplyStreamDelta: tool_use_end without open tool';
    Exit(False);
  end;
  Call.Id := D.ToolId;
  if D.ToolName <> '' then
    Call.Name := D.ToolName
  else
    Call.Name := B.OpenTools[Oi].Name;
  if Call.Name = '' then
  begin
    Err := 'ApplyStreamDelta: tool_use_end missing name';
    Exit(False);
  end;
  if string(D.ToolInput) <> '' then
    Call.Input := D.ToolInput
  else
    Call.Input := JSON_EMPTY_OBJECT;
  { R924：模型参数原文不是合法 JSON（截断/手误）不得炸整轮 fold。把
    Input 换成 {} 保证会话事件与后续 provider 请求仍是合法 JSON，同时
    记录具名原因；runtime 在权限门之前把它转成工具错误回给模型，
    模型可重发（对照 codex RespondToModel / opencode tool.input-json）。 }
  Call.InputError := '';
  if (string(Call.Input) <> '') and (not IsValidOwnedJson(Call.Input)) then
  begin
    Call.InputError := TOOL_INPUT_INVALID_JSON_REASON;
    Call.Input := JSON_EMPTY_OBJECT;
  end;
  Call.Status := tsPending;
  if not ValidateToolCall(Call, Err) then
    Exit(False);
  AppendToolPart(B, MakeToolUsePart(Call));
  RemoveOpenToolAt(B, Oi);
  Err := '';
  Result := True;
end;

function IncompleteToolInputReason(const R: TFinishReason): string;
begin
  if R = frLength then
    Result := TOOL_INPUT_LENGTH_REASON
  else
    Result := TOOL_INPUT_INCOMPLETE_REASON;
end;

function ApplyMessageEnd(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  I: Integer;
  Call: TToolCall;
  Reason: string;
begin
  if B.OpenToolCount > 0 then
  begin
    { R925：流在 tool_use_end 前截断（输出上限/干净断开）时，把每个未闭合
      调用合成为带 InputError 的 tsPending part——Input 规范化为 {} 保证
      会话/provider 请求合法，runtime 回可重试的工具错误，不炸整轮。
      cancel/error 是终态，仍按硬失败（不把取消伪装成可重试）。 }
    if (D.FinishReason = frCancelled) or (D.FinishReason = frError) then
    begin
      Err := 'ApplyStreamDelta: message_end with open tool_use';
      Exit(False);
    end;
    Reason := IncompleteToolInputReason(D.FinishReason);
    for I := 0 to B.OpenToolCount - 1 do
    begin
      Call := B.OpenTools[I];
      Call.Input := JSON_EMPTY_OBJECT;
      Call.InputError := Reason;
      Call.Status := tsPending;
      if not ValidateToolCall(Call, Err) then
        Exit(False);
      AppendToolPart(B, MakeToolUsePart(Call));
    end;
    B.OpenToolCount := 0;
    SyncOpenToolMirror(B);
  end;
  FlushAccums(B);
  B.FinishReason := D.FinishReason;
  B.HasUsage := D.HasUsage;
  if D.HasUsage then
    B.Usage := D.Usage
  else
    B.Usage := EmptyUsage;
  B.Done := True;
  Err := '';
  Result := True;
end;

function ApplyErrorDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
begin
  B.Failed := True;
  B.Done := True;
  B.ErrorCode := D.ErrorCode;
  B.ErrorMessage := D.ErrorMessage;
  if B.ErrorMessage = '' then
    B.ErrorMessage := D.ErrorCode;
  Err := B.ErrorMessage;
  Result := False;
end;

{ 应用子域分发：终端态门控 + 校验门控后按 kind 委派，不含规则细节 }
function ApplyStreamDelta(var B: TAssistantBuild; const D: TStreamDelta;
  out Err: string): Boolean;
var
  Oi: Integer;
begin
  if B.Done or B.Failed then
  begin
    Err := 'ApplyStreamDelta: build already terminal';
    Exit(False);
  end;
  if not ValidateStreamDelta(D, Err) then
    Exit(False);

  case D.Kind of
    sdkTextDelta:
      begin
        { K73：kind 切换即冲刷——think/text 交错流产独立 part 序列
          （此前累积到收尾一次性出列，交错结构被压扁） }
        if HasThinkSegs(B) then
          FlushAccums(B);
        AppendTextSeg(B, D.Text);
      end;
    sdkThinkingDelta:
      begin
        if HasTextSegs(B) then
          FlushAccums(B);
        AppendThinkSeg(B, D.Text);
      end;
    sdkToolUseStart:
      if not ApplyToolUseStart(B, D, Err) then
        Exit(False);
    sdkToolUseDelta:
      begin
        Oi := FindOpenToolIndex(B, D.ToolId);
        if Oi < 0 then
        begin
          if D.ToolId = '' then
          begin
            Err := 'ApplyStreamDelta: tool_use_delta without open tool';
            Exit(False);
          end;
          { orphan with ToolId：容忍，域信任 end.ToolInput }
        end;
        { fragments are provider-private; domain trusts tool_use_end.ToolInput }
      end;
    sdkToolUseEnd:
      if not ApplyToolUseEnd(B, D, Err) then
        Exit(False);
    sdkMessageEnd:
      if not ApplyMessageEnd(B, D, Err) then
        Exit(False);
    sdkError:
      if not ApplyErrorDelta(B, D, Err) then
        Exit(False);
  end;
  Err := '';
  Result := True;
end;

function FinishAssistantMessage(const B: TAssistantBuild; const AId: string;
  out M: TMessage; out Err: string): Boolean;
var
  Parts: array of TPart;
  N, I: Integer;
begin
  M.Id := '';
  M.Role := mrAssistant;
  SetLength(M.Parts, 0);
  M.Budget := EmptyBudget;
  M.Phase := mpNone;

  if B.Failed then
  begin
    Err := 'FinishAssistantMessage: build failed: ' + B.ErrorMessage;
    Exit(False);
  end;
  if not B.Done then
  begin
    Err := 'FinishAssistantMessage: missing message_end';
    Exit(False);
  end;
  if B.HasOpenTool then
  begin
    Err := 'FinishAssistantMessage: open tool_use';
    Exit(False);
  end;
  if AId = '' then
  begin
    Err := 'FinishAssistantMessage: empty id';
    Exit(False);
  end;

  { ToolParts 有效前缀为流式顺序（容量 Length >= 计数 ToolPartCount） }
  SetLength(Parts, B.ToolPartCount);
  for I := 0 to B.ToolPartCount - 1 do
    Parts[I] := B.ToolParts[I];
  { residual accums should be empty after message_end FlushAccums }
  if HasThinkSegs(B) then
  begin
    N := Length(Parts);
    SetLength(Parts, N + 1);
    Parts[N] := MakeThinkingPart(PeekThinkAcc(B));
  end;
  if HasTextSegs(B) then
  begin
    N := Length(Parts);
    SetLength(Parts, N + 1);
    Parts[N] := MakeTextPart(PeekTextAcc(B));
  end;

  M := MakeMessage(AId, mrAssistant, Parts);
  if B.FinishReason = frStop then
    M.Phase := mpFinalAnswer
  else if B.FinishReason = frToolCalls then
    M.Phase := mpCommentary
  else
    M.Phase := mpNone;
  if B.HasUsage then
  begin
    M.Budget.TokensUsed := B.Usage.InputTokens + B.Usage.OutputTokens;
    M.Budget.TokensLimit := 0;
    M.Budget.ToolsUsed := B.ToolPartCount;
    M.Budget.ToolsLimit := 0;
  end;
  if not ValidateMessage(M, Err) then
    Exit(False);
  Result := True;
end;

function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  AThinkMs: Int64 = 0): Boolean;
var
  L: TInt64Array;
begin
  { K73：单值 = 首窗口（K68 兼容面），委托多段盖章 }
  SetLength(L, 1);
  L[0] := AThinkMs;
  Result := FoldStreamDeltas(Deltas, AId, M, Err, L);
end;

{ K73 盖章子域：Fold/Build 完成后独立步骤，不混入 Apply/Finish }
procedure StampThinkingDurations(var M: TMessage;
  const AThinkMsList: TInt64Array);
var
  I, K: Integer;
begin
  K := 0;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkThinking then
    begin
      if (K <= High(AThinkMsList)) and (AThinkMsList[K] > 0) then
        M.Parts[I].DurationMs := AThinkMsList[K];
      Inc(K);
    end;
end;

function FoldStreamDeltas(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string;
  const AThinkMsList: TInt64Array): Boolean;
var
  B: TAssistantBuild;
  I: Integer;
begin
  B := InitAssistantBuild;
  for I := 0 to High(Deltas) do
    if not ApplyStreamDelta(B, Deltas[I], Err) then
      Exit(False);
  Result := FinishAssistantMessage(B, AId, M, Err);
  { K73：多段思考窗口盖章——第 k 个 pkThinking part 盖 List[k]
    （<=0 或越界 = 未测量，不盖） }
  if Result then
    StampThinkingDurations(M, AThinkMsList);
end;

function StreamDeltasTransportBroken(
  const ADeltas: array of TStreamDelta): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(ADeltas) do
    if (ADeltas[I].Kind = sdkError) and
       (ADeltas[I].ErrorCode = 'transport_error') then
      Exit(True);
end;

{ R-B82：取消半截折叠。只喂 text/thinking（工具/终止/错误 delta 全部跳过），
  收尾冲刷累积段。空白文本与空白 thinking 都不算公开内容；一个 part 都没有
  即 False（调用方不落空回答）。 }
function FoldStreamDeltasPartial(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string): Boolean;
var
  B: TAssistantBuild;
  I, N: Integer;
  Parts: array of TPart;
  HasPublic: Boolean;
begin
  M := Default(TMessage);
  Err := '';
  if AId = '' then
  begin
    Err := 'FoldStreamDeltasPartial: empty id';
    Exit(False);
  end;
  B := InitAssistantBuild;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta, sdkThinkingDelta:
        if not ApplyStreamDelta(B, Deltas[I], Err) then
          Exit(False);
    end;
  { 收尾：尾部仍在累积的段进 parts（与 message_end 时的 FlushAccums 同形，
    但无终态/工具校验）。 }
  FlushAccums(B);
  N := 0;
  SetLength(Parts, B.ToolPartCount);
  HasPublic := False;
  for I := 0 to B.ToolPartCount - 1 do
  begin
    case B.ToolParts[I].Kind of
      pkText:
        if Trim(B.ToolParts[I].Text) <> '' then
          HasPublic := True;
      pkThinking:
        if Trim(B.ToolParts[I].Text) <> '' then
          HasPublic := True;
    else
      Continue;   { 防御：partial 路径不应产生非 text/thinking part }
    end;
    Parts[N] := B.ToolParts[I];
    Inc(N);
  end;
  if (not HasPublic) or (N = 0) then
  begin
    Err := 'FoldStreamDeltasPartial: no public prefix';
    Exit(False);
  end;
  SetLength(Parts, N);
  M.Id := AId;
  M.Role := mrAssistant;
  M.Parts := Parts;
  M.Budget := EmptyBudget;
  M.Phase := mpCommentary;
  M.Cancelled := True;
  Result := ValidateMessage(M, Err);
end;

end.
