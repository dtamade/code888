program test_activity;

{**
 * MC3 活动视图纯门（runtime 模块）。
 * 断言：块身份/版本单调、attempt 重置、终态后迟到 delta 拒绝、UTF-8 上限
 * 安全截断（显式 Truncated）、快照独立拷贝。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.text.utf8,
  code888.protocol.types,
  code888.runtime.activity;

var
  T: TTestSuite;

function TextDelta(const AText: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkTextDelta;
  Result.Text := AText;
end;

function ThinkDelta(const AText: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkThinkingDelta;
  Result.Text := AText;
end;

function ToolStart(const AId, AName: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkToolUseStart;
  Result.ToolId := AId;
  Result.ToolName := AName;
end;

function ToolArgs(const AId, AFrag: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkToolUseDelta;
  Result.ToolId := AId;
  Result.ToolArgsFrag := AFrag;
end;

function ToolEnd(const AId, AInput: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkToolUseEnd;
  Result.ToolId := AId;
  Result.ToolInput := TOwnedJson(AInput);
end;

function MessageEnd: TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkMessageEnd;
  Result.FinishReason := frStop;
  Result.Done := True;
end;

procedure TestBlocksAndVersions;
var
  A: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  S: TActivitySnapshot;
  Ok: Boolean;
begin
  ActivityBegin(A, 'turn-1', 'Inferring', E);
  CheckEqual(1, Length(E), 'begin event');
  CheckEqual(Ord(aekBegin), Ord(E[0].Kind), 'begin kind');
  CheckEqual('turn-1', E[0].TurnId, 'turn id');
  CheckEqual(Int64(1), E[0].Seq, 'begin seq');

  D := TextDelta('Hel');
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'text accepted');
  D := TextDelta('lo');
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'text appended');

  D := ThinkDelta('think');
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'thinking accepted');

  D := ToolStart('c1', 'Exec');
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'tool start accepted');
  D := ToolArgs('c1', '{"cmd":');
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'tool args accepted');
  D := ToolEnd('c1', '{"cmd":"ls"}');
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'tool end accepted');

  D := MessageEnd;
  ActivityApplyDelta(A, D, E, Ok);
  CheckFalse(Ok, 'message_end closes nothing new');

  S := ActivitySnapshotOf(A);
  CheckEqual('turn-1', S.TurnId, 'snapshot turn');
  CheckEqual(1, S.Attempt, 'attempt 1');
  CheckEqual(Int64(3), Int64(Length(S.Blocks)), 'three blocks');
  CheckEqual(Ord(abkText), Ord(S.Blocks[0].Kind), 'text block first');
  CheckEqual('Hello', S.Blocks[0].Text, 'text appended in place');
  CheckEqual(Ord(abkThinking), Ord(S.Blocks[1].Kind), 'thinking second');
  CheckEqual('think', S.Blocks[1].Text, 'thinking text');
  CheckEqual(Ord(abkTool), Ord(S.Blocks[2].Kind), 'tool third');
  CheckTrue(S.Blocks[2].Closed, 'tool closed');
  CheckEqual('{"cmd":"ls"}', S.Blocks[2].ToolInput, 'tool input authoritative');
  CheckTrue(S.Seq >= 8, 'seq monotonic');
  CheckFalse(S.Closed, 'turn still open');
end;

procedure TestAttemptResetsBlocks;
var
  A: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  S: TActivitySnapshot;
  Ok: Boolean;
  I: Integer;
  SawAttempt: Boolean;
begin
  ActivityBegin(A, 'turn-2', 'Inferring', E);
  D := TextDelta('first attempt');
  ActivityApplyDelta(A, D, E, Ok);
  ActivityAttempt(A, 2, E);
  SawAttempt := False;
  for I := 0 to High(E) do
    if E[I].Kind = aekAttempt then
      SawAttempt := True;
  CheckTrue(SawAttempt, 'attempt event emitted');
  S := ActivitySnapshotOf(A);
  CheckEqual(2, S.Attempt, 'attempt bumped');
  CheckEqual(Int64(0), Int64(Length(S.Blocks)), 'attempt clears live blocks');
  D := TextDelta('second attempt');
  ActivityApplyDelta(A, D, E, Ok);
  S := ActivitySnapshotOf(A);
  CheckEqual(1, Length(S.Blocks), 'new attempt block');
  CheckEqual('a2b1', S.Blocks[0].Id, 'block id includes attempt');
  CheckEqual('second attempt', S.Blocks[0].Text, 'new text');
end;

procedure TestLateDeltaIgnored;
var
  A: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  Before, After: TActivitySnapshot;
  Ok: Boolean;
begin
  ActivityBegin(A, 'turn-3', 'Inferring', E);
  D := TextDelta('done');
  ActivityApplyDelta(A, D, E, Ok);
  ActivityEnd(A, 'Idle', False, E);
  Before := ActivitySnapshotOf(A);
  CheckTrue(Before.Closed, 'closed');
  D := TextDelta('late');
  ActivityApplyDelta(A, D, E, Ok);
  CheckFalse(Ok, 'late delta rejected');
  CheckEqual(0, Length(E), 'late delta emits nothing');
  After := ActivitySnapshotOf(A);
  CheckEqual(Before.Seq, After.Seq, 'late delta does not bump seq');
  CheckEqual(Before.Blocks[0].Text, After.Blocks[0].Text, 'content unchanged');
  { End 幂等 }
  ActivityEnd(A, 'Cancelled', True, E);
  CheckEqual(0, Length(E), 'second end no-op');
  After := ActivitySnapshotOf(A);
  CheckFalse(After.Cancelled, 'late end cannot flip terminal');
end;

procedure TestUtf8CapSafe;
var
  A: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  S: TActivitySnapshot;
  Big: string;
  Ok: Boolean;
  I: Integer;
begin
  ActivityBegin(A, 'turn-4', 'Inferring', E);
  Big := '';
  for I := 1 to 30000 do
    Big := Big + '中';
  D := TextDelta(Big);
  ActivityApplyDelta(A, D, E, Ok);
  CheckTrue(Ok, 'big text accepted with cap');
  S := ActivitySnapshotOf(A);
  CheckTrue(S.Truncated, 'truncation explicit');
  CheckTrue(Length(S.Blocks[0].Text) <= kActivityBlockMaxBytes,
    'block under byte cap');
  CheckTrue(UTF8ValidString(S.Blocks[0].Text), 'utf8 boundary safe');
  CheckTrue(Pos('中', S.Blocks[0].Text) > 0, 'multibyte content kept');
end;

procedure TestSnapshotIndependent;
var
  A: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  S1, S2: TActivitySnapshot;
  Ok: Boolean;
begin
  ActivityBegin(A, 'turn-5', 'Inferring', E);
  D := TextDelta('one');
  ActivityApplyDelta(A, D, E, Ok);
  S1 := ActivitySnapshotOf(A);
  D := TextDelta(' two');
  ActivityApplyDelta(A, D, E, Ok);
  S2 := ActivitySnapshotOf(A);
  CheckEqual('one', S1.Blocks[0].Text, 'old snapshot not mutated');
  CheckEqual('one two', S2.Blocks[0].Text, 'new snapshot advanced');
  CheckTrue(S2.Seq > S1.Seq, 'versions advance');
end;

begin
  T := TTestSuite.Create('runtime activity (MC3)');
  T.Test('activity blocks and versions', @TestBlocksAndVersions);
  T.Test('activity attempt resets blocks', @TestAttemptResetsBlocks);
  T.Test('activity late delta ignored', @TestLateDeltaIgnored);
  T.Test('activity utf8 cap safe', @TestUtf8CapSafe);
  T.Test('activity snapshot independent', @TestSnapshotIndependent);
  if not T.Run then
    Halt(1);
end.
