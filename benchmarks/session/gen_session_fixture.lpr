program gen_session_fixture;
{**
 * T-16a 会话夹具生成器：合成 events.jsonl（确定性 / 可复现 / 秒级）。
 *
 * 用途：会话打开基准（benchmarks/session/bench_session_open.lpr）与 T-11/T-12
 * 折叠等价性验证的夹具提供方；禁引用活用户会话做门测（T-11 前置）。
 *
 * 用法：
 *   gen_session_fixture <dir-or-file> <event-count> [--seed N] [--profile NAME]
 *   - 目标以 .jsonl 结尾 → 只写该文件；否则建目录写 <dir>/events.jsonl + meta.json
 *   - count 支持后缀：63000 / 63k / 1m
 *   - profile：default      活会话同形（标记稀疏、kept/drop 取无操作形，夹具保持可写）
 *              fold-dense   标记密集 + 真缩窗（kept/drop 真丢消息，驱动窗口搬运）
 *              terminated   default + 尾行 session_state Terminated（= count + 1 事件；
 *                           只读夹具，bench 的 append-reopen 用例会 fail-closed 拒绝）
 *
 * 形状口径（2026-10-19 只读实测活会话 11,420,001 B / 63,928 行，逐 kind 均值）：
 *   session_state 129.8 / message_appended 288.3 / user_message_promoted 177.6 /
 *   user_message_queued 155.1；default 剖面逐 kind 对齐（±10%），总字节/事件
 *   ≈176.7（活会话 178.6，-1.1%）→ 63k 事件的基线量级与活会话可比。
 * 事件混合（default，每轮 turn）：4×session_state + 1×user_message_queued +
 *   1×user_message_promoted + 2×message_appended；另按相位插入 meta_compacted /
 *   checkpoint_rolled_back / workspace_changed(bind|unbind) —— 覆盖折叠五个 reducer
 *   分支（message_appended 载荷解析 / compact 留后缀 / rollback 丢尾部 / life / bind）。
 *   default 的 compact·rollback 取「无操作形」（kept = 当前条数、drop_messages = 0），
 *   避免向夹具注入活会话没有的窗口搬运成本；真缩窗成本由 fold-dense 剖面度量。
 * 确定性：同 seed+count+profile 逐字节相同。文本不含时钟（ts 由事件序号派生），
 *   seed 只影响标记相位与填充起点，不改变 kind 分布。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.text.conv,
  code888.protocol.types;

const
  kDefaultSeed = 20261019;
  kBatchLines = 2048;
  kProfileDefault = 'default';
  kProfileFoldDense = 'fold-dense';
  kProfileTerminated = 'terminated';
  { 填充字母表（仅 [a-z0-9 ]，无需 JSON 转义） }
  kAlphabet = 'abcdefghijklmnopqrstuvwxyz0123456789 the quick brown fox jumps over lazy dog the quick brown fox ';

  { 逐 kind 文本长度：校准到活会话逐 kind 字节均值（见文件头口径） }
  kUserTextLen = 18;
  kAsstTextLen = 30;
  kQueuedTextLen = 14;

type
  TProfile = (pfDefault, pfFoldDense, pfTerminated);

var
  GBatch: array of string;
  GN: Integer;
  GBytes: Int64;
  GEvents: Int64;
  GMsgCount: Integer;
  GSeed: LongWord;
  GProfile: TProfile;
  GOut: string;
  GFirst: Boolean;
  GLastTs: string;
  GKindNames: array[0..6] of string;
  GKindCounts: array[0..6] of Int64;

procedure Usage;
begin
  WriteLn('usage: gen_session_fixture <dir-or-file.jsonl> <event-count> ' +
    '[--seed N] [--profile default|fold-dense|terminated]');
  Halt(2);
end;

function ProfileName: string;
begin
  case GProfile of
    pfFoldDense: Result := kProfileFoldDense;
    pfTerminated: Result := kProfileTerminated;
  else
    Result := kProfileDefault;
  end;
end;

function Pad(const S: string; AWidth: Integer): string;
begin
  Result := S;
  while System.Length(Result) < AWidth do
    Result := '0' + Result;
end;

function Pad2(N: Integer): string;
begin
  Result := Pad(IntToStr(N), 2);
end;

function EvId(AIdx: Int64): string;
begin
  Result := 'ev-b-' + Pad(IntToStr(AIdx), 8);
end;

function MsgId(AIdx: Int64): string;
begin
  Result := 'msg-b-' + Pad(IntToStr(AIdx), 8);
end;

function QueueId(AIdx: Int64): string;
begin
  Result := 'q-b-' + Pad(IntToStr(AIdx), 8);
end;

{ 时间戳由事件序号派生（确定性；形状同 TSession.NowTs：19 字符本地时文面） }
function TsOf(AIdx: Int64): string;
var
  Sec, H, M, S: Integer;
begin
  Sec := Integer(AIdx mod 86400);
  H := Sec div 3600;
  M := (Sec div 60) mod 60;
  S := Sec mod 60;
  Result := '2026-10-19T' + Pad2(H) + ':' + Pad2(M) + ':' + Pad2(S);
end;

{ 定长填充文本：前缀 + 字母表切片（前缀长于目标即按目标截断） }
function PaddedText(const APrefix: string; ALen: Integer): string;
var
  Need, Start: Integer;
begin
  if System.Length(APrefix) >= ALen then
    Exit(Copy(APrefix, 1, ALen));
  Need := ALen - System.Length(APrefix);
  Start := 1 + Integer(GSeed mod 8);
  Result := APrefix;
  while Need > 0 do
  begin
    if Start + Need - 1 > System.Length(kAlphabet) then
      Start := 1;
    if Start + Need - 1 > System.Length(kAlphabet) then
      Break;
    Result := Result + Copy(kAlphabet, Start, Need);
    Need := 0;
  end;
  while System.Length(Result) < ALen do
    Result := Result + 'x';
end;

function KindIndex(const AKind: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GKindNames) do
    if GKindNames[I] = AKind then
      Exit(I);
  Result := -1;
end;

{ 批量定长拼接后一次落盘：单批单次 SetLength + Move（避免逐行 O(n²) 拼接）；
  每批 2048 行 ≈ 360 KB，63k 行 31 批、1m 行 489 批。 }
procedure FlushBatch;
var
  I, Total, Off, L: Integer;
  Buf: string;
begin
  if GN = 0 then
    Exit;
  Total := 0;
  for I := 0 to GN - 1 do
    Inc(Total, System.Length(GBatch[I]));
  SetLength(Buf, Total);
  Off := 0;
  for I := 0 to GN - 1 do
  begin
    L := System.Length(GBatch[I]);
    if L > 0 then
    begin
      Move(GBatch[I][1], Buf[Off + 1], L);
      Inc(Off, L);
    end;
    GBatch[I] := '';
  end;
  if GFirst then
  begin
    WriteFileText(GOut, Buf);
    GFirst := False;
  end
  else
    AppendFileText(GOut, Buf);
  GN := 0;
end;

procedure Emit(const AKind, ALine: string);
var
  KI: Integer;
begin
  if System.Length(GBatch) < GN + 1 then
    SetLength(GBatch, GN + kBatchLines);
  GBatch[GN] := ALine;
  Inc(GN);
  Inc(GBytes, System.Length(ALine));
  Inc(GEvents);
  KI := KindIndex(AKind);
  if KI >= 0 then
    Inc(GKindCounts[KI]);
  if GN >= kBatchLines then
    FlushBatch;
end;

{ 信封：键序与紧凑形同 protocol.codec.EventToJSON（id/ts/source/kind/payload） }
function Envelope(const AIdx: Int64; const ASource, AKind, APayload: string): string;
begin
  GLastTs := TsOf(AIdx);
  Result := '{"id":"' + EvId(AIdx) + '","ts":"' + GLastTs + '","source":"' +
    ASource + '","kind":"' + AKind + '","payload":' + APayload + '}' + #10;
end;

function StatePayload(const AState: string): string;
begin
  Result := '{"state":"' + AState + '"}';
end;

{ 消息载荷键序同 protocol.codec.MessageToJSON（id/role/[phase]/budget/parts）；
  预算字面量与活会话样本同形（assistant 用 11/1，user 用 0/0，定宽） }
function MsgPayload(AIdx: Int64; AAssistant: Boolean; const AText: string): string;
begin
  Result := '{"id":"' + MsgId(AIdx) + '","role":"';
  if AAssistant then
    Result := Result + 'assistant","phase":"final_answer"'
  else
    Result := Result + 'user"';
  Result := Result + ',"budget":{"tokens_used":';
  if AAssistant then
    Result := Result + '11'
  else
    Result := Result + '0';
  Result := Result + ',"tokens_limit":0,"tools_used":';
  if AAssistant then
    Result := Result + '1'
  else
    Result := Result + '0';
  Result := Result + ',"tools_limit":0},"parts":[{"kind":"text","text":"' +
    AText + '"}]}';
end;

{ 载荷键与 production 逐键同名（session.core.Compact / DropRolledBack /
  EmitWorkspaceChanged）；折叠解析只读 kept / drop_messages / op / worktree_id }
function CompactPayload(AKept, ADrop: Integer): string;
begin
  Result := '{"kept":' + IntToStr(AKept) + ',"dropped_hint":' + IntToStr(ADrop) + '}';
end;

function RollbackPayload(const ACheckpointId: string; AKept, ADrop: Integer): string;
begin
  Result := '{"checkpoint_id":"' + ACheckpointId + '","label":"bench rollback marker"' +
    ',"drop_messages":' + IntToStr(ADrop) + ',"kept":' + IntToStr(AKept) +
    ',"fs_restored":true,"git_restored":true}';
end;

function BindPayload(const AOp, AWorktreeId: string): string;
begin
  Result := '{"op":"' + AOp + '","worktree_id":"' + AWorktreeId + '"}';
end;

{ 一轮 = 固定 8 事件 + 按相位的标记；AWant = 目标事件数（不足即截断，计数精确） }
procedure EmitTurn(ATurn, AWant: Int64);
const
  kStates: array[0..3] of string = ('Preparing', 'Inferring', 'Completing', 'Idle');
var
  Base, Msg, Drop, Kept: Int64;
  Dense: Boolean;
  PerCompact, PerRoll, PerBind, PerUnbind: Integer;
  OffCompact, OffRoll, OffBind, OffUnbind: Integer;
begin
  Base := (ATurn - 1) * 8 + 1;
  Msg := ATurn;
  Dense := GProfile = pfFoldDense;
  if Dense then
  begin
    PerCompact := 5;
    PerRoll := 11;
    PerBind := 7;
    PerUnbind := 13;
  end
  else
  begin
    PerCompact := 10;
    PerRoll := 31;
    PerBind := 23;
    PerUnbind := 37;
  end;
  OffCompact := Integer(GSeed mod LongWord(PerCompact));
  OffRoll := Integer((GSeed div 11) mod LongWord(PerRoll));
  OffBind := Integer((GSeed div 97) mod LongWord(PerBind));
  OffUnbind := Integer((GSeed div 997) mod LongWord(PerUnbind));

  { 1. 排队（admit） }
  Emit(EK_USER_MESSAGE_QUEUED, Envelope(Base, 'runtime', EK_USER_MESSAGE_QUEUED,
    '{"id":"' + QueueId(Msg) + '","text":"' +
    PaddedText('queued msg ', kQueuedTextLen) + '"}'));
  if GEvents >= AWant then
    Exit;
  { 2. 状态：Preparing }
  Emit(EK_SESSION_STATE, Envelope(Base + 1, 'runtime', EK_SESSION_STATE,
    StatePayload(kStates[0])));
  if GEvents >= AWant then
    Exit;
  { 3. 提升（promote）：与同轮 user 消息配对 }
  Emit(EK_USER_MESSAGE_PROMOTED, Envelope(Base + 2, 'runtime',
    EK_USER_MESSAGE_PROMOTED, '{"id":"' + QueueId(Msg) + '","msg_id":"' +
    MsgId(Msg) + '"}'));
  if GEvents >= AWant then
    Exit;
  { 4. user 消息落轨 }
  Emit(EK_MESSAGE_APPENDED, Envelope(Base + 3, 'runtime', EK_MESSAGE_APPENDED,
    MsgPayload(Msg, False, PaddedText('user bench msg ', kUserTextLen))));
  Inc(GMsgCount);
  if GEvents >= AWant then
    Exit;
  { 5. 状态：Inferring }
  Emit(EK_SESSION_STATE, Envelope(Base + 4, 'runtime', EK_SESSION_STATE,
    StatePayload(kStates[1])));
  if GEvents >= AWant then
    Exit;
  { 6. assistant 消息落轨 }
  Emit(EK_MESSAGE_APPENDED, Envelope(Base + 5, 'runtime', EK_MESSAGE_APPENDED,
    MsgPayload(Msg, True, PaddedText('assistant bench reply ', kAsstTextLen))));
  Inc(GMsgCount);
  if GEvents >= AWant then
    Exit;
  { 7·8. 状态：Completing / Idle }
  Emit(EK_SESSION_STATE, Envelope(Base + 6, 'runtime', EK_SESSION_STATE,
    StatePayload(kStates[2])));
  if GEvents >= AWant then
    Exit;
  Emit(EK_SESSION_STATE, Envelope(Base + 7, 'runtime', EK_SESSION_STATE,
    StatePayload(kStates[3])));
  if GEvents >= AWant then
    Exit;

  { 标记：bind / rollback / compact / unbind（按相位插入，覆盖折叠余下分支） }
  if ((ATurn + OffBind) mod PerBind) = 0 then
  begin
    Emit(EK_WORKSPACE_CHANGED, Envelope(GEvents + 1, 'session', EK_WORKSPACE_CHANGED,
      BindPayload('bind', 'wt-b-00000001')));
    if GEvents >= AWant then
      Exit;
  end;
  if ((ATurn + OffRoll) mod PerRoll) = 0 then
  begin
    if Dense and (GMsgCount > 2) then
    begin
      Drop := 2;
      Kept := GMsgCount - Drop;
      GMsgCount := Integer(Kept);
    end
    else
    begin
      Drop := 0;
      Kept := GMsgCount;
    end;
    Emit(EK_CHECKPOINT_ROLLED_BACK, Envelope(GEvents + 1, 'session',
      EK_CHECKPOINT_ROLLED_BACK, RollbackPayload('cp-b-00000001', Kept, Drop)));
    if GEvents >= AWant then
      Exit;
  end;
  if ((ATurn + OffCompact) mod PerCompact) = 0 then
  begin
    if Dense and (GMsgCount > 2) then
    begin
      Drop := 2;
      Kept := GMsgCount - Drop;
      GMsgCount := Integer(Kept);
    end
    else
    begin
      Drop := 0;
      Kept := GMsgCount;
    end;
    Emit(EK_META_COMPACTED, Envelope(GEvents + 1, 'session', EK_META_COMPACTED,
      CompactPayload(Kept, Drop)));
    if GEvents >= AWant then
      Exit;
  end;
  if ((ATurn + OffUnbind) mod PerUnbind) = 0 then
  begin
    Emit(EK_WORKSPACE_CHANGED, Envelope(GEvents + 1, 'session', EK_WORKSPACE_CHANGED,
      BindPayload('unbind', '')));
  end;
end;

function ParseCount(const S: string): Int64;
var
  Base: Int64;
  Suffix: string;
begin
  Base := StrToInt64Def(S, -1);
  if Base > 0 then
    Exit(Base);
  if System.Length(S) >= 2 then
  begin
    Suffix := LowerCase(Copy(S, System.Length(S), 1));
    Base := StrToInt64Def(Copy(S, 1, System.Length(S) - 1), -1);
    if Base > 0 then
    begin
      if Suffix = 'k' then
        Exit(Base * 1000);
      if Suffix = 'm' then
        Exit(Base * 1000000);
    end;
  end;
  Result := -1;
end;

function ParseProfile(const S: string): TProfile;
begin
  if S = kProfileDefault then
    Result := pfDefault
  else if S = kProfileFoldDense then
    Result := pfFoldDense
  else if S = kProfileTerminated then
    Result := pfTerminated
  else
  begin
    WriteLn('gen_session_fixture: unknown profile: ', S);
    Usage;
  end;
end;

function MetaJson(const ASessionId: string; AEvents, AMessages: Int64): string;
begin
  Result := '{"id":"' + ASessionId + '","workspace_key":"benchws","root":"/bench/root"' +
    ',"title":"bench session ' + IntToStr(AEvents) + ' events"' +
    ',"event_count":' + IntToStr(AEvents) +
    ',"message_count":' + IntToStr(AMessages) +
    ',"updated_at":"' + GLastTs + '"' +
    ',"hidden":false,"bound_worktree_id":"","sandbox_profile":"","sandbox_mode":""' +
    ',"provider_name":"fake","parent_session_id":"","project_id":""' +
    ',"last_user_text":"","rounds":-1}';
end;

procedure PrintSummary;
var
  I: Integer;
begin
  WriteLn('GEN fixture=', GOut, ' events=', GEvents, ' bytes=', GBytes,
    ' seed=', GSeed, ' profile=', ProfileName, ' messages=', GMsgCount);
  for I := 0 to High(GKindNames) do
    if GKindCounts[I] > 0 then
      WriteLn('GEN kind ', GKindNames[I], ' ', GKindCounts[I]);
end;

var
  Target, CountStr, Arg, MetaPath: string;
  Count, Turn: Int64;
  I: Integer;
  IsDirTarget: Boolean;

begin
  if ParamCount < 2 then
    Usage;
  GSeed := kDefaultSeed;
  GProfile := pfDefault;
  Target := ParamStr(1);
  CountStr := ParamStr(2);
  if (Target = '') or (CountStr = '') then
    Usage;
  I := 3;
  while I <= ParamCount do
  begin
    Arg := ParamStr(I);
    if Arg = '--seed' then
    begin
      if I = ParamCount then
        Usage;
      GSeed := LongWord(StrToInt64Def(ParamStr(I + 1), kDefaultSeed));
      Inc(I, 2);
    end
    else if Arg = '--profile' then
    begin
      if I = ParamCount then
        Usage;
      GProfile := ParseProfile(ParamStr(I + 1));
      Inc(I, 2);
    end
    else
      Usage;
  end;

  Count := ParseCount(CountStr);
  if Count <= 0 then
  begin
    WriteLn('gen_session_fixture: bad event-count: ', CountStr);
    Usage;
  end;

  IsDirTarget := not (LowerCase(Copy(Target, System.Length(Target) - 5, 6)) = '.jsonl');
  if IsDirTarget then
  begin
    MkdirAll(Target);
    GOut := PathJoin([Target, 'events.jsonl']);
  end
  else
  begin
    if PathDir(Target) <> '' then
      MkdirAll(PathDir(Target));
    GOut := Target;
  end;

  GKindNames[0] := EK_MESSAGE_APPENDED;
  GKindNames[1] := EK_SESSION_STATE;
  GKindNames[2] := EK_USER_MESSAGE_QUEUED;
  GKindNames[3] := EK_USER_MESSAGE_PROMOTED;
  GKindNames[4] := EK_META_COMPACTED;
  GKindNames[5] := EK_CHECKPOINT_ROLLED_BACK;
  GKindNames[6] := EK_WORKSPACE_CHANGED;
  GFirst := True;
  SetLength(GBatch, kBatchLines);
  GN := 0;
  Turn := 0;

  { 尾部 Terminated 标记另占一个事件位（terminated 剖面 = count + 1） }
  while GEvents < Count do
  begin
    Inc(Turn);
    EmitTurn(Turn, Count);
  end;
  if GProfile = pfTerminated then
  begin
    Emit(EK_SESSION_STATE, Envelope(GEvents + 1, 'runtime', EK_SESSION_STATE,
      StatePayload('Terminated')));
  end;
  FlushBatch;

  if IsDirTarget then
  begin
    MetaPath := PathJoin([Target, 'meta.json']);
    WriteFileText(MetaPath, MetaJson('s-gen-' + IntToStr(Count), GEvents, GMsgCount));
  end;

  PrintSummary;
end.
