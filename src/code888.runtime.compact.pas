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
  end;

{ 文本段单次分配拼接（零逐段重分配） }
function CompactConcatTextParts(const AParts: array of TPart): string;
{ 摘要调用 + 截断历史；失败 False（取消/异常收敛） }
function CompactSucceed(const D: TCompactDeps;
  const ACompactionPrompt: string): Boolean;
{ max-steps 纯文本收尾；False=取消 }
function CompactFinishWithText(const D: TCompactDeps;
  const AReason: string): Boolean;
{ doom-loop 检测/问询；False=终止 }
function CompactAskIfDoomLoop(const D: TCompactDeps;
  const ToolCalls: TToolCallArray; AConfirm: TConfirmCallback): Boolean;

implementation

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

function CompactSucceed(const D: TCompactDeps;
  const ACompactionPrompt: string): Boolean;
var
  Msgs: array of TMessage;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
  Summary: string;
  SysMsg: TMessage;
  ThinkMsList: TInt64Array;
  Snap: TSessionSnapshot;
begin
  Result := False;
  try
    SysMsg := MakeTextMessage(D.Session.NextId('msg'), mrSystem, ACompactionPrompt);
    Snap := D.Session.SnapshotOf('');
    Msgs := Snap.Messages;
    Insert(SysMsg, Msgs, 0);
    Comp := D.Provider.ChatCompletion(Msgs, []);
    try
      D.Request.DrainCompletionObserved(Comp, Deltas, ThinkMsList, True);
    except
      on E: ECancelAbort do
        Exit(False);
    end;
    if not FoldStreamDeltas(Deltas, D.Session.NextId('msg'), Asst, Err) then
      Exit(False);
    Summary := CompactConcatTextParts(Asst.Parts);
    if Summary = '' then
      Exit(False);
    SysMsg := MakeTextMessage(D.Session.NextId('msg'), mrSystem, Summary);
    D.Session.RecordMessage(SysMsg, 'runtime');
    D.Session.Compact(12);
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
  D.Session.RecordMessage(Asst, 'runtime');
  if D.Budget.Deduct(D.Budget.WeightedTokens(Deltas), 0) then
    D.Env.FireHook(htBudgetExhausted, 'budget_exhausted',
      HookPayloadBudgetExhausted('budget exhausted'));
  D.State.AppendTurnFinished(AReason);
  Result := True;
end;

function CompactAskIfDoomLoop(const D: TCompactDeps;
  const ToolCalls: TToolCallArray; AConfirm: TConfirmCallback): Boolean;
var
  Key: string;
  ApproveOk: Boolean;
  DoomFeedback: string;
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
  if (not Assigned(AConfirm)) or
     (not AConfirm('__doom_loop__',
       'doom loop detected: repeated tool ' + ToolCalls[0].Name, ApproveOk,
       DoomFeedback)) then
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

end.
