unit code888.runtime.compact;
{**
 * runtime compact 簇（消息组装 + 文本拼接 + 摘要压缩 + 收尾 + 熔断）。
 * 显式依赖记录零拷贝共享；文本拼接单次分配复用。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.hooks,
  code888.runtime.env,
  code888.runtime.budget,
  code888.runtime.state,
  code888.runtime.retry,
  code888.runtime.request;

type
  { 压缩/收尾显式依赖（Create 期装配引用，调用期解引，无拥有权） }
  TCompactDeps = record
    Session: TSession;
    Provider: TLLMProvider;
    Budget: TRuntimeBudget;
    State: TRuntimeState;
    Retry: TRuntimeRetry;
    Env: TRuntimeEnv;
    Request: TRequestRunner;
    { Wave 3 刀 9：预算旋钮 + 摘要专用提供方（nil=主提供方；刀 12 路由填充） }
    Knobs: TCompactKnobs;
    CompactProvider: TLLMProvider;
  end;

{ 压缩规划（纯函数）：KeepFrom=尾部起始下标（头部 [0,KeepFrom) 可压） }
type
  TCompactPlan = record
    KeepFrom: Integer;
    EstTokens: Int64;
    HeadMsgs: Integer;
    TailMsgs: Integer;
  end;

{ P1 合并记录：四散压缩 setter（Budget/Knobs/TokenBudget/Auto）的值语义单源；
  摘要提供方仍经 SetCompactionProvider 引用注入，不入值记录 }
type
  TCompactionOptions = record
    Budget: Integer;
    Knobs: TCompactKnobs;
  end;

  { F05a：失败分类（纯词面，供事务 end/stage 与调用方诊断）。 }
  TCompactFailStage = (cfsNone, cfsPlan, cfsPreHook, cfsSummary, cfsApply,
    cfsInternal);
function CompactFailStageName(AStage: TCompactFailStage): string;
{ F05a：模型目录阈值——上下文窗口 × 百分比（<=0/越界 0 = 关闭）。 }
function CompactionThresholdTokens(AContextTokens: Int64;
  APercent: Integer): Int64;
{ F05a：压缩后 checklist（纯文本；根指令/plan/memory/skills/git/recent）。 }
function CompactChecklistText(const AMsgs: array of TMessage;
  const ACompactionPrompt: string): string;

function DefaultCompactionOptions: TCompactionOptions;

function PlanCompaction(const AMsgs: array of TMessage;
  const AKnobs: TCompactKnobs): TCompactPlan;
{ K3.3/P2：粗估 token 单源在 code888.provider.sampling，本单元经 provider
  门面 ProviderEstimateMessageTokens 薄复用（不直连子单元；
  与计费 WeightedTokens/Deduct 分名分域：估算=压缩规划启发，计费=turn 扣减）。 }
function EstimateMessageTokens(const AMsgs: array of TMessage): Int64;

{ R188：把压缩前消息里的 KEY=VALUE 事实逐字追加到摘要（防模型摘要遗漏
  工具输出中的事实）；跳过密钥样式的 key/value；去重、有界。 }
function AugmentCompactionSummary(const AMsgs: array of TMessage;
  const ASummary: string): string;

{ 文本段单次分配拼接（零逐段重分配） }
function CompactConcatTextParts(const AParts: array of TPart): string;
{ P1 单签名：摘要调用三参主路（Options=Default 与两参等效；哨兵不上送由编码器保证） }
function CompactSummarizeOpts(AProvider: TLLMProvider;
  ARequest: TRequestRunner; ASession: TSession;
  const AMsgs: array of TMessage; const AOptions: TCompletionOptions;
  out ASummary: string): Boolean;
{ 摘要调用 + 截断历史；失败 False（取消/异常收敛）.
  两参旧调用保留一轮：经 DefaultCompletionOptions 转发 Opts 主路 }
function CompactSummarize(AProvider: TLLMProvider; ARequest: TRequestRunner;
  ASession: TSession; const AMsgs: array of TMessage;
  out ASummary: string): Boolean; deprecated
  'two-param retained one round; forwards via DefaultCompletionOptions to CompactSummarizeOpts';
{ 摘要调用 + 截断历史；失败 False（取消/异常收敛） }
function CompactSucceed(const D: TCompactDeps;
  const ACompactionPrompt: string): Boolean;
{ Wave 3 刀 9：预算化压缩（旋钮规划 + 剪枝 + hooks + D34 决策事件；
  ADecision 载决策说明；False=未压缩，调用方按路径处理） }
function CompactBudgeted(const D: TCompactDeps; const AKnobs: TCompactKnobs;
  const ACompactionPrompt, AReason: string; out ADecision: string): Boolean;
{ max-steps 纯文本收尾；False=取消 }
function CompactFinishWithText(const D: TCompactDeps;
  const AReason: string): Boolean;
{ doom-loop 检测/问询；False=终止 }
function CompactAskIfDoomLoop(const D: TCompactDeps;
  const ToolCalls: TToolCallArray; AConfirm: TConfirmCallback): Boolean;

implementation

uses
  nextpas.core.time,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.runtime.subagent;

function CompactNowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function CompactFailStageName(AStage: TCompactFailStage): string;
begin
  case AStage of
    cfsPlan: Result := 'plan';
    cfsPreHook: Result := 'pre_hook';
    cfsSummary: Result := 'summary';
    cfsApply: Result := 'apply';
    cfsInternal: Result := 'internal';
    else Result := 'none';
  end;
end;

function CompactionThresholdTokens(AContextTokens: Int64;
  APercent: Integer): Int64;
begin
  Result := 0;
  if (AContextTokens <= 0) or (APercent <= 0) or (APercent > 100) then
    Exit;
  Result := (AContextTokens * APercent) div 100;
end;

function CompactChecklistText(const AMsgs: array of TMessage;
  const ACompactionPrompt: string): string;
var
  I, J: Integer;
  Calls: TToolCallArray;
  L, NameL: string;
  SawPlan, SawMemory, SawSkill, SawFile: Boolean;
begin
  SawPlan := False;
  SawMemory := False;
  SawSkill := False;
  SawFile := False;
  for I := 0 to High(AMsgs) do
  begin
    Calls := CollectToolUses(AMsgs[I]);
    for J := 0 to High(Calls) do
    begin
      NameL := LowerCase(Calls[J].Name);
      if (NameL = 'plan') or (NameL = 'plan_exit') then SawPlan := True
      else if NameL = 'memory' then SawMemory := True
      else if (NameL = 'skill') or (NameL = 'skill_run') then SawSkill := True
      else if (NameL = 'read') or (NameL = 'readfile') or
        (NameL = 'write') or (NameL = 'writefile') or
        (NameL = 'edit') or (NameL = 'patch') then SawFile := True;
    end;
    L := '';
    if Length(AMsgs[I].Parts) > 0 then
      for J := 0 to High(AMsgs[I].Parts) do
        if AMsgs[I].Parts[J].Kind = pkText then
          L := L + ' ' + LowerCase(AMsgs[I].Parts[J].Text);
    if (Pos('/plan', L) > 0) then SawPlan := True;
    if (Pos('/memory', L) > 0) then SawMemory := True;
    if (Pos('/skill', L) > 0) then SawSkill := True;
  end;
  Result :=
    'compaction checklist: ' +
    'root_instructions=' + BoolToStr(ACompactionPrompt <> '', 'retained', 'none') +
    '; plan=' + BoolToStr(SawPlan, 'present', 'none') +
    '; memory=' + BoolToStr(SawMemory, 'present', 'none') +
    '; skills=' + BoolToStr(SawSkill, 'present', 'none') +
    '; git_status=recheck before edits' +
    '; recent_files=' + BoolToStr(SawFile,
      're-read referenced files in retained tail', 'none');
end;

procedure AppendCompactionStart(ASession: TSession; const AReason: string;
  const AKnobs: TCompactKnobs; AHead, ATail: Integer; AEstTokens: Int64);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('reason'); B.Str(AReason);
  B.Key('head'); B.Int(AHead);
  B.Key('tail'); B.Int(ATail);
  B.Key('est_tokens'); B.Int(AEstTokens);
  B.Key('tail_turns'); B.Int(AKnobs.TailTurns);
  B.Key('preserve_recent'); B.Int(AKnobs.PreserveRecent);
  B.Key('prune'); B.Bool(AKnobs.PruneToolResults);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), CompactNowTs, 'runtime',
    EK_COMPACTION_START, TOwnedJson(B.ToString)));
end;

procedure AppendCompactionSummary(ASession: TSession; AChars: Integer);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('summary_chars'); B.Int(AChars);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), CompactNowTs, 'runtime',
    EK_COMPACTION_SUMMARY, TOwnedJson(B.ToString)));
end;

procedure AppendCompactionEnd(ASession: TSession; AOk: Boolean;
  AStage: TCompactFailStage; AKept, ACompressed: Integer;
  const AChecklist: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('ok'); B.Bool(AOk);
  B.Key('stage'); B.Str(CompactFailStageName(AStage));
  B.Key('kept'); B.Int(AKept);
  B.Key('compressed'); B.Int(ACompressed);
  B.Key('checklist'); B.Str(AChecklist);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), CompactNowTs, 'runtime',
    EK_COMPACTION_END, TOwnedJson(B.ToString)));
end;

function DefaultCompactionOptions: TCompactionOptions;
begin
  Result.Budget := 1;
  Result.Knobs := DefaultCompactKnobs;
end;

function EstimateMessageTokens(const AMsgs: array of TMessage): Int64;
begin
  { P2 门面薄复用：经 provider 门面访问采样单源（实现零重复）。 }
  Result := ProviderEstimateMessageTokens(AMsgs);
end;

function PlanCompaction(const AMsgs: array of TMessage;
  const AKnobs: TCompactKnobs): TCompactPlan;
var
  I, UserSeen, KeepFrom, PreserveFrom: Integer;
  Head: array of TMessage;
  LText: string;
begin
  KeepFrom := 0;
  if AKnobs.TailTurns > 0 then
  begin
    UserSeen := 0;
    for I := High(AMsgs) downto 0 do
      if AMsgs[I].Role = mrUser then
      begin
        Inc(UserSeen);
        if UserSeen >= AKnobs.TailTurns then
        begin
          KeepFrom := I;
          Break;
        end;
      end;
    { 轮次不足 tail → 全保留（KeepFrom=0）；零 user 消息 → 全可压 }
    if (UserSeen = 0) and (Length(AMsgs) > 0) then
      KeepFrom := Length(AMsgs);
  end
  else
    KeepFrom := Length(AMsgs);
  if AKnobs.PreserveRecent > 0 then
  begin
    PreserveFrom := Length(AMsgs) - AKnobs.PreserveRecent;
    if PreserveFrom < 0 then
      PreserveFrom := 0;
    if PreserveFrom < KeepFrom then
      KeepFrom := PreserveFrom;
  end;
  if KeepFrom > Length(AMsgs) then
    KeepFrom := Length(AMsgs);
  SetLength(Head, KeepFrom);
  for I := 0 to KeepFrom - 1 do
    Head[I] := AMsgs[I];
  Result.KeepFrom := KeepFrom;
  Result.EstTokens := EstimateMessageTokens(Head);
  Result.HeadMsgs := KeepFrom;
  Result.TailMsgs := Length(AMsgs) - KeepFrom;
end;

const
  kCompactFactMax = 64;
  kCompactFactChars = 8192;

function CompactFactKeyOk(const AKey: string): Boolean;
var
  I: Integer;
  U: string;
begin
  Result := False;
  if (Length(AKey) < 2) or (Length(AKey) > 32) then
    Exit;
  case AKey[1] of
    'A'..'Z', 'a'..'z', '_': ;
  else
    Exit;
  end;
  for I := 2 to Length(AKey) do
    case AKey[I] of
      'A'..'Z', 'a'..'z', '0'..'9', '_', '.', '-': ;
    else
      Exit;
    end;
  U := UpperCase(AKey);
  Result := (Pos('SECRET', U) = 0) and (Pos('TOKEN', U) = 0) and
    (Pos('PASSWORD', U) = 0) and (Pos('PASSWD', U) = 0) and
    (Pos('APIKEY', U) = 0) and (Pos('API_KEY', U) = 0) and
    (Pos('PRIVATE', U) = 0) and (Pos('CREDENTIAL', U) = 0);
end;

function CompactFactValueOk(const AValue: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(AValue) < 1) or (Length(AValue) > 80) then
    Exit;
  for I := 1 to Length(AValue) do
    if (AValue[I] < #33) or (AValue[I] > #126) then
      Exit;
  Result := (Pos('sk-', AValue) <> 1) and (Pos('ghp_', AValue) <> 1) and
    (Pos('xoxb-', AValue) <> 1);
end;

function CompactFactIndex(const AKeys: TStringArray;
  const AKey: string): Integer;
begin
  for Result := 0 to High(AKeys) do
    if AKeys[Result] = AKey then
      Exit;
  Result := -1;
end;

procedure CompactCollectFacts(const AText: string; var AKeys, AVals: TStringArray;
  var AN, AChars: Integer);
var
  I, J, P, Idx: Integer;
  Tok, K, V: string;
begin
  I := 1;
  while I <= Length(AText) do
  begin
    while (I <= Length(AText)) and
      (AText[I] in [' ', #9, #10, #13, ',', ';', '(', ')', '[', ']', '{',
        '}', '"', '''', '`', '<', '>']) do
      Inc(I);
    J := I;
    while (J <= Length(AText)) and
      not (AText[J] in [' ', #9, #10, #13, ',', ';', '(', ')', '[', ']', '{',
        '}', '"', '''', '`', '<', '>']) do
      Inc(J);
    Tok := Copy(AText, I, J - I);
    P := Pos('=', Tok);
    if (P > 1) and (P < Length(Tok)) and (AN < kCompactFactMax) then
    begin
      K := Copy(Tok, 1, P - 1);
      V := Copy(Tok, P + 1, High(Integer));
      if CompactFactKeyOk(K) and CompactFactValueOk(V) and
        (AChars + Length(K) + Length(V) + 2 <= kCompactFactChars) then
      begin
        Idx := CompactFactIndex(AKeys, K);
        if Idx < 0 then
        begin
          SetLength(AKeys, AN + 1);
          SetLength(AVals, AN + 1);
          AKeys[AN] := K;
          AVals[AN] := V;
          Inc(AN);
          Inc(AChars, Length(K) + Length(V) + 2);
        end
        else
        begin
          { 重复 key 只换值，不重复占额度（PATH 等会在工具输出里反复出现）。 }
          Dec(AChars, Length(AVals[Idx]));
          AVals[Idx] := V;
          Inc(AChars, Length(V));
        end;
      end;
    end;
    I := J + 1;
  end;
end;

function AugmentCompactionSummary(const AMsgs: array of TMessage;
  const ASummary: string): string;
var
  Keys, Vals: TStringArray;
  I, J, N, Chars: Integer;
  Block: string;
begin
  Result := ASummary;
  Keys := nil;
  Vals := nil;
  N := 0;
  Chars := 0;
  for I := 0 to High(AMsgs) do
    for J := 0 to High(AMsgs[I].Parts) do
      if AMsgs[I].Parts[J].Kind = pkText then
        CompactCollectFacts(AMsgs[I].Parts[J].Text, Keys, Vals, N, Chars)
      else if AMsgs[I].Parts[J].Kind = pkToolResult then
        { R188：工具输出里的事实同样要逐字保住（ReadFile/CSV/配置）。 }
        CompactCollectFacts(AMsgs[I].Parts[J].ToolResult.Text,
          Keys, Vals, N, Chars);
  if N = 0 then
    Exit;
  Block := '';
  for I := 0 to N - 1 do
    if Pos(Keys[I] + '=' + Vals[I], Result) = 0 then
    begin
      if Length(Block) + Length(Keys[I]) + Length(Vals[I]) + 4 >
        kCompactFactChars then
        Break;
      Block := Block + #10 + Keys[I] + '=' + Vals[I];
    end;
  if Block = '' then
    Exit;
  Result := Result + #10 + #10 +
    'VERBATIM FACTS (deterministic, from messages before compaction):' + Block;
end;

function CompactConcatTextParts(const AParts: array of TPart): string;
var
  I, Total, Pos, L: Integer;
begin
  Total := 0;
  for I := 0 to High(AParts) do
    if AParts[I].Kind = pkText then
      Inc(Total, Length(AParts[I].Text));
  SetLength(Result, Total);
  Pos := 1;
  for I := 0 to High(AParts) do
    if AParts[I].Kind = pkText then
    begin
      L := Length(AParts[I].Text);
      if L > 0 then
      begin
        Move(AParts[I].Text[1], Result[Pos], L * SizeOf(Char));
        Inc(Pos, L);
      end;
    end;
end;

{ D34 决策事件（与 session 机械事件同 kind 不同载荷：本事件带 reason
  即可区分；kept 与 session 事件一致，保证事件轨重放截断正确） }
procedure AppendCompactDecision(ASession: TSession; const AReason: string;
  const AKnobs: TCompactKnobs; AKept, ACompressed: Integer;
  AEstTokens: Int64; ASummaryChars: Integer; AOk: Boolean);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('reason'); B.Str(AReason);
  B.Key('tail_turns'); B.Int(AKnobs.TailTurns);
  B.Key('preserve_recent'); B.Int(AKnobs.PreserveRecent);
  B.Key('prune'); B.Bool(AKnobs.PruneToolResults);
  B.Key('est_tokens'); B.Int(AEstTokens);
  B.Key('kept'); B.Int(AKept);
  B.Key('compressed'); B.Int(ACompressed);
  B.Key('summary_chars'); B.Int(ASummaryChars);
  B.Key('ok'); B.Bool(AOk);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), CompactNowTs,
    'runtime', EK_META_COMPACTED, TOwnedJson(B.ToString)));
end;

{ 摘要调用单源（两条路径共用）：provider 推理 + 取消感知排空 + fold +
  非空校验；False=取消/坏帧/空摘要（调用方落决策）.
  P1 单签名：经 ProviderChatCompletion 三参主路（Default 等效两参；
  哨兵 CTempUnset/CTopPUnset 不上送由编码器保证；nil 入参 fail-closed False）。
  零拷贝：const AMsgs/AOptions 引用传递；deltas 经请求泵复用，无二次拷贝。 }
function CompactSummarizeOpts(AProvider: TLLMProvider;
  ARequest: TRequestRunner; ASession: TSession;
  const AMsgs: array of TMessage; const AOptions: TCompletionOptions;
  out ASummary: string): Boolean;
var
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
  ThinkMsList: TInt64Array;
  EmptyTools: array of TToolSpec;
begin
  Result := False;
  ASummary := '';
  if (AProvider = nil) or (ARequest = nil) or (ASession = nil) then
    Exit;
  try
    EmptyTools := nil;
    Comp := ProviderChatCompletion(AProvider, AMsgs, EmptyTools, AOptions);
    try
      ARequest.DrainCompletionObserved(Comp, Deltas, ThinkMsList, True);
    except
      on E: ECancelAbort do
        Exit(False);
    end;
    if not FoldStreamDeltas(Deltas, ASession.NextId('msg'), Asst, Err) then
      Exit(False);
    { R927：内容过滤摘要不可用——被过滤残文不得当摘要写回上下文。
      R929：长度截断摘要同样不可用（半截摘要会污染上下文）。 }
    if StreamDeltasContentFiltered(Deltas) then
      Exit(False);
    if StreamDeltasTruncated(Deltas) then
      Exit(False);
    ASummary := CompactConcatTextParts(Asst.Parts);
    { R116：**空/近空摘要不能写回**。

      实测事故：一次压缩产出的"摘要"只有 1 个字符（一个空白），旧判据
      `ASummary <> ''` 放它过去，它作为 system 消息写回会话，
      把之前所有历史一次性冲掉——用户看到的是长会话突然什么都不记得。

      「非空」不是「有内容」。这一条只加了一道下限，不改任何结构与顺序：
      其它 system 消息（根指令/plan/agenda）照旧放在头部，摘要调用照旧。
      不满足就按摘要失败处理，保留原历史（宁可压不动，也不丢光）。 }
    ASummary := Trim(ASummary);
    Result := Length(ASummary) >= 2;
  except
    on E: ECore do
      Result := False;
    on E: ENextPasError do
      Result := False;
  end;
end;

function CompactSummarize(AProvider: TLLMProvider; ARequest: TRequestRunner;
  ASession: TSession; const AMsgs: array of TMessage;
  out ASummary: string): Boolean;
begin
  Result := CompactSummarizeOpts(AProvider, ARequest, ASession, AMsgs,
    DefaultCompletionOptions, ASummary);
end;

function CompactSucceed(const D: TCompactDeps;
  const ACompactionPrompt: string): Boolean;
var
  Msgs: array of TMessage;
  Summary: string;
  SysMsg: TMessage;
  Snap: TSessionSnapshot;
  Knobs: TCompactKnobs;
  Kept: Integer;
  Prov: TLLMProvider;
  Checklist: string;
begin
  Result := False;
  Knobs := DefaultCompactKnobs;
  Prov := D.CompactProvider;
  if Prov = nil then
    Prov := D.Provider;
  try
    { 溢出应急：全量摘要 + 保留 12 条（M8 S15 语义逐行保持） }
    Snap := D.Session.SnapshotOf('');
    Msgs := Snap.Messages;
    AppendCompactionStart(D.Session, 'overflow', Knobs, Length(Msgs), 12,
      EstimateMessageTokens(Msgs));
    if (D.Env <> nil) and (D.Env.FireHook(htPreCompact, kHookKindPreCompact,
      HookPayloadCompact('overflow', Length(Msgs), Length(Msgs),
      EstimateMessageTokens(Msgs))) <> hfrContinue) then
    begin
      AppendCompactionEnd(D.Session, False, cfsPreHook, 0, Length(Msgs), '');
      AppendCompactDecision(D.Session, 'overflow', Knobs, Length(Msgs), 0,
        EstimateMessageTokens(Msgs), 0, False);
      Exit(False);
    end;
    SysMsg := MakeTextMessage(D.Session.NextId('msg'), mrSystem, ACompactionPrompt);
    Insert(SysMsg, Msgs, 0);
    if not CompactSummarize(Prov, D.Request, D.Session, Msgs, Summary) then
    begin
      AppendCompactionEnd(D.Session, False, cfsSummary, 0, Length(Msgs), '');
      AppendCompactDecision(D.Session, 'overflow', Knobs, Length(Msgs), 0,
        EstimateMessageTokens(Msgs), 0, False);
      Exit(False);
    end;
    Summary := AugmentCompactionSummary(Msgs, Summary);
    Checklist := CompactChecklistText(Msgs, ACompactionPrompt);
    AppendCompactionSummary(D.Session, Length(Summary));
    SysMsg := MakeTextMessage(D.Session.NextId('msg'), mrSystem, Summary);
    D.Session.RecordMessage(SysMsg, 'runtime');
    D.Session.Compact(12);
    { kept 取实测（与 session 机械事件一致，轨重放正确） }
    Kept := D.Session.MessageCount;
    if Kept > 12 then
      Kept := 12;
    AppendCompactDecision(D.Session, 'overflow', Knobs, Kept,
      Length(Msgs) - Kept, EstimateMessageTokens(Msgs), Length(Summary),
      True);
    AppendCompactionEnd(D.Session, True, cfsNone, Kept, Length(Msgs) - Kept,
      Checklist);
    { post 纯通知（裁决忽略） }
    if D.Env <> nil then
      D.Env.FireHook(htPostCompact, kHookKindPostCompact,
        HookPayloadCompact('overflow', Length(Msgs), Length(Msgs),
        EstimateMessageTokens(Msgs)));
    Result := True;
  except
    on E: ECore do
      Result := False;
    on E: ENextPasError do
      Result := False;
  end;
end;

function CompactFinishWithText(const D: TCompactDeps;
  const AReason: string): Boolean;
var
  Msgs: array of TMessage;
  NoTools: array of TToolSpec;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  ThinkMsList: TInt64Array;
  Snap: TSessionSnapshot;
begin
  Result := False;
  NoTools := nil;
  D.Session.RecordMessage(MakeTextMessage(D.Session.NextId('msg'), mrSystem,
    'Step limit reached (' + IntToStr(D.Budget.MaxToolRounds) +
    ' tool rounds). Stop now: summarize progress in plain text; do not request tools.'),
    'runtime');
  Snap := D.Session.SnapshotOf('');
  Msgs := Snap.Messages;
  if not D.Request.RequestAndFoldResilient(Msgs, NoTools, Asst, Deltas, ThinkMsList) then
  begin
    D.State.CancelPending;
    Exit;
  end;
  { R927：收尾摘要被内容过滤 → 失败终态，不记录被过滤残文。
    R929：长度截断的收尾摘要同样不可用，不记录半截 assistant。 }
  if StreamDeltasContentFiltered(Deltas) then
  begin
    D.State.SetState(seFailed);
    Exit;
  end;
  if StreamDeltasTruncated(Deltas) then
  begin
    D.State.SetState(seFailed);
    Exit;
  end;
  D.Session.RecordMessage(Asst, 'runtime');
  if D.Budget.Deduct(D.Budget.WeightedTokens(Deltas), 0) then
    D.Env.FireHook(htBudgetExhausted, kHookKindBudgetExhausted,
      HookPayloadBudgetExhausted(kBudgetExhaustedReason));
  D.State.AppendTurnFinished(AReason);
  Result := True;
end;

function CompactAskIfDoomLoop(const D: TCompactDeps;
  const ToolCalls: TToolCallArray; AConfirm: TConfirmCallback): Boolean;
var
  Key: string;
  ApproveOk: Boolean;
  DoomFeedback: string;
  { F-F always 通道：doom 问询永不沉淀，sink 接住丢弃。 }
  DoomAlways: Boolean;
begin
  Result := True;
  if Length(ToolCalls) = 0 then
    Exit;
  Key := MakeApprovalKey(ToolCalls[0].Name, string(ToolCalls[0].Input));
  if Key = D.Budget.DoomLastKey then
    D.Budget.DoomCount := D.Budget.DoomCount + 1
  else
  begin
    D.Budget.DoomCount := 1;
    D.Budget.DoomLastKey := Key;
  end;
  if D.Budget.DoomCount < D.Budget.DoomThreshold then
    Exit;
  DoomFeedback := '';
  DoomAlways := False;
  if (not Assigned(AConfirm)) or
     (not AConfirm('__doom_loop__',
       'doom loop detected: repeated tool ' + ToolCalls[0].Name, ApproveOk,
       DoomFeedback, DoomAlways)) then
  begin
    D.State.AppendTurnFinished('doom_loop');
    Result := False;
    Exit;
  end;
  if ApproveOk then
  begin
    D.Budget.DoomCount := 0;
    Result := True;
  end
  else
  begin
    D.State.AppendTurnFinished('doom_loop');
    Result := False;
  end;
end;

{ 摘要输入剪枝（pure 形）：剔除 tool 结果体；被掏空的消息整条丢弃 }
function PruneSummaryInput(const AMsgs: array of TMessage; AHeadCount: Integer;
  APrune: Boolean): TMessageArray;
var
  I, J, W, PW: Integer;
  Parts: array of TPart;
begin
  Result := nil;
  if not APrune then
  begin
    SetLength(Result, AHeadCount);
    for I := 0 to AHeadCount - 1 do
      Result[I] := AMsgs[I];
    Exit;
  end;
  SetLength(Result, AHeadCount);
  W := 0;
  for I := 0 to AHeadCount - 1 do
  begin
    SetLength(Parts, Length(AMsgs[I].Parts));
    PW := 0;
    for J := 0 to High(AMsgs[I].Parts) do
    begin
      Parts[PW] := AMsgs[I].Parts[J];
      if Parts[PW].Kind = pkToolResult then
      begin
        { R188：剪枝不能留下“工具结果缺失”的假象——模型会把空位误判成
          turn 被中断，然后在续跑时重放旧工具调用。用中性占位替代。 }
        Parts[PW] := Default(TPart);
        Parts[PW].Kind := pkText;
        Parts[PW].Text := '[tool output omitted from compaction summary]';
      end
      else if Parts[PW].Kind = pkToolUse then
      begin
        { 同时消掉悬空的 tool_use（只有调用、没有结果，模型会猜“中断”）。 }
        Parts[PW] := Default(TPart);
        Parts[PW].Kind := pkText;
        Parts[PW].Text := '[tool call omitted from compaction summary]';
      end;
      Inc(PW);
    end;
    if PW = 0 then
      Continue;
    SetLength(Parts, PW);
    Result[W] := AMsgs[I];
    Result[W].Parts := Parts;
    Inc(W);
  end;
  SetLength(Result, W);
end;

function CompactBudgeted(const D: TCompactDeps; const AKnobs: TCompactKnobs;
  const ACompactionPrompt, AReason: string; out ADecision: string): Boolean;
var
  Snap: TSessionSnapshot;
  All: array of TMessage;
  Plan: TCompactPlan;
  SummInput: array of TMessage;
  SysMsg: TMessage;
  Summary: string;
  Prov: TLLMProvider;
  Kept, KeepLast, I, J: Integer;
  Checklist: string;
  LPrevSum: string;
begin
  Result := False;
  ADecision := '';
  try
    Snap := D.Session.SnapshotOf('');
    All := Snap.Messages;
    Plan := PlanCompaction(All, AKnobs);
    if Plan.KeepFrom <= 0 then
    begin
      ADecision := 'compact: nothing to compress';
      Exit(False);
    end;
    AppendCompactionStart(D.Session, AReason, AKnobs, Plan.HeadMsgs,
      Plan.TailMsgs, Plan.EstTokens);
    if (D.Env <> nil) and (D.Env.FireHook(htPreCompact, kHookKindPreCompact,
      HookPayloadCompact(AReason, Plan.HeadMsgs, Length(All),
      Plan.EstTokens)) <> hfrContinue) then
    begin
      ADecision := 'compact: vetoed by pre_compact hook';
      AppendCompactionEnd(D.Session, False, cfsPreHook, Length(All), 0, '');
      AppendCompactDecision(D.Session, AReason, AKnobs, Length(All), 0,
        Plan.EstTokens, 0, False);
      Exit(False);
    end;
    SummInput := PruneSummaryInput(All, Plan.KeepFrom,
      AKnobs.PruneToolResults);
    { R116/R117：**摘要指令放在最后，且为 user 角色**。

      实测（阈值 200、6 轮，两次摘要）：
        · 指令当 system 插在头部 → 摘要1 是 "I'll keep QX7741DELTA noted. What
          would you like to do with it?"（63 字口语应答）；摘要2 抄了普通回答。
        · 指令当 system 挪到末尾 → **仍无效**：core 的 OpenAI 编码器
          「system 合并去重、单条首发」，放末尾的 system 照样被提到索引 0。
          抓包实测角色序列仍是 ['system','user']，末尾是普通对话。
        · 指令当 user 放在末尾 → 编码器不动它，模型才有明确的下一条任务。

      最小对照已验证：同一段历史，指令为 user 且在末尾时 2/2 正确产出
      GOAL/FACTS，令牌逐字保留。 }
    SysMsg := MakeTextMessage(D.Session.NextId('msg'), mrUser,
      ACompactionPrompt);
    SetLength(SummInput, Length(SummInput) + 1);
    SummInput[High(SummInput)] := SysMsg;
    Prov := D.CompactProvider;
    if Prov = nil then
      Prov := D.Provider;
    if not CompactSummarize(Prov, D.Request, D.Session, SummInput,
      Summary) then
    begin
      ADecision := 'compact: summary failed';
      AppendCompactionEnd(D.Session, False, cfsSummary, Length(All), 0, '');
      AppendCompactDecision(D.Session, AReason, AKnobs, Length(All), 0,
        Plan.EstTokens, 0, False);
      Exit(False);
    end;
    Summary := AugmentCompactionSummary(All, Summary);
    Checklist := CompactChecklistText(All, ACompactionPrompt);
    AppendCompactionSummary(D.Session, Length(Summary));
    SysMsg := MakeTextMessage(D.Session.NextId('msg'), mrSystem, Summary);
    D.Session.RecordMessage(SysMsg, 'runtime');
    KeepLast := (Length(All) - Plan.KeepFrom) + 1;
    D.Session.Compact(KeepLast);
    Kept := D.Session.MessageCount;
    if Kept > KeepLast then
      Kept := KeepLast;
    AppendCompactDecision(D.Session, AReason, AKnobs, Kept,
      Plan.HeadMsgs, Plan.EstTokens, Length(Summary), True);
    AppendCompactionEnd(D.Session, True, cfsNone, Kept, Plan.HeadMsgs,
      Checklist);
    if D.Env <> nil then
      D.Env.FireHook(htPostCompact, kHookKindPostCompact,
        HookPayloadCompact(AReason, Plan.HeadMsgs, Length(All),
        Plan.EstTokens));
    ADecision := 'compact: ok';
    Result := True;
  except
    on E: ECore do
    begin
      ADecision := 'compact: internal error';
      Result := False;
    end;
    on E: ENextPasError do
    begin
      ADecision := 'compact: internal error';
      Result := False;
    end;
  end;
end;

end.
