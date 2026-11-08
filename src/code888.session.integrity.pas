unit code888.session.integrity;
{**
 * session.integrity — 会话完整性体检（R910，只读）。
 *
 * 为什么：三仓审计一致确认 codex/opencode/grok 均无「会话完整性自检」产品面：
 * codex 读侧跳过坏行、无 checksum；opencode 损坏只报 decode error、无
 * integrity check/repair；grok 会话行无 checksum/序号，坏行只跳过。
 *
 * 设计纪律：
 *  - 不造第二套事件解析器：events 真源判定唯一经 session.LoadSession +
 *    SnapshotOf（与 export/rewind/state 同一条生产折叠路径）；
 *  - 各面问各自 owner：meta 经 TryPeekSessionMeta，旁车经
 *    ReplayIndexLoadFile，飞行记录经 FlightRecList，CLI 侧组装 journal；
 *  - R912：全路径只读（events/meta/journal/flightrec 与派生缓存均不写）——
 *    经 LoadSessionReadOnly 关闭建目录 / torn-tail 截断 / events.idx 删除与
 *    重建 / 析构 flush；截断 torn tail / 退役 intent 归各 owner，本单元只报告；
 *  - 分级：error = 数据不可信；warn = 可重建缓存/派生面不一致；
 *    info = 正常但值得知道的状态（如缺席旁车）。
 *  - 禁用 FPC RTL；IO/JSON 只经 nextpas.core.* 与既有 code888 面。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.view,
  code888.protocol.types,
  code888.session.core;

type
  TIntegritySeverity = (isvInfo, isvWarn, isvError);

  TIntegrityFinding = record
    Severity: TIntegritySeverity;
    Face: string;
    Code: string;
    Detail: string;
  end;
  TIntegrityFindingArray = array of TIntegrityFinding;

  TIntegrityReport = record
    SessionId: string;
    PersistDir: string;
    Ok: Boolean;
    ErrorCount: Integer;
    WarnCount: Integer;
    InfoCount: Integer;
    Events: Integer;
    Messages: Integer;
    EventLines: Integer;
    BadEventLines: Integer;
    TornTailLines: Integer;
    Findings: TIntegrityFindingArray;
  end;

  { R913：显式修复计划/动作。默认只列计划，不写盘；--apply 才执行。 }
  TIntegrityRepairAction = record
    Face: string;
    Code: string;
    Detail: string;
    Applied: Boolean;
  end;
  TIntegrityRepairActionArray = array of TIntegrityRepairAction;

{ R913：真源「不可修」判定的 owner 层单源（R922 公开给 CLI 复用，避免
  造第二套事件解析、也不靠 R.ErrorCount 猜）。任何「不可解析且不是可修
  torn 尾行」的事件行、或真源缺失/不可读都返回 True。CLI 修复资格判定
  直接消费它：其它面（flightrec/journal/tool_ledger）的 error 不该被
  谎报成「event source 不可修」而过度拒修。 }
function EventSourceHasUnrepairable(const APersistDir: string;
  out AErr: string): Boolean;

{ 对一个已定位的持久目录做只读体检。AHome/AWorkspaceKey 用于 meta 与
  真源重放；APersistDir 用于旁车/飞行记录。异常一律作为 error finding，
  不向外抛（CLI 需要稳定退出码）。 }
function SessionIntegrityCheck(const AHome, AWorkspaceKey, ASessionId,
  APersistDir: string; out AReport: TIntegrityReport): Boolean;

{ R913：可证明安全的修复计划/执行。只处理两类：① 末行半写（无尾换行 +
  torn 形状 + 前缀全部可解析）→ 备份原档后原子写回完整前缀；② events.idx
  损坏/stale（派生缓存）→ 备份后删除，下次普通装载重建。
  AApply=False = dry-run：只返回计划，零写。任何中段坏行 / 真源缺失 /
  备份已存在 / 前缀不可解析一律 False + AErr，绝不猜。 }
function SessionIntegrityRepair(const APersistDir: string; AApply: Boolean;
  out AActions: TIntegrityRepairActionArray; out AErr: string): Boolean;

function IntegritySeverityToStr(const S: TIntegritySeverity): string;
{ R917：CLI 追加 tool_ledger 结论用。计数（Error/Warn/InfoCount）与
  Findings 数组必须由同一处驱动，否则 json 会出现 counts.warnings=1 但
  findings 零 warn 的自相矛盾（plain 有行、json 无对应 finding）。 }
procedure IntegrityAddFinding(var R: TIntegrityReport;
  const S: TIntegritySeverity; const AFace, ACode, ADetail: string);

implementation

uses
  nextpas.core.fs,
  nextpas.core.bytes.ops,
  nextpas.core.path,
  nextpas.core.text.ascii,
  code888.protocol,
  code888.session.replayindex,
  code888.session.flightrec;

function IntegritySeverityToStr(const S: TIntegritySeverity): string;
begin
  case S of
    isvInfo: Result := 'info';
    isvWarn: Result := 'warn';
    isvError: Result := 'error';
  end;
end;

{ R917：公开单源。计数（Error/Warn/InfoCount）与 Findings 数组由同一处
  驱动，CLI 追加 tool_ledger 结论也走这里，避免 json 出现 counts 与
  findings 自相矛盾。 }
procedure IntegrityAddFinding(var R: TIntegrityReport;
  const S: TIntegritySeverity; const AFace, ACode, ADetail: string);
var
  N: Integer;
begin
  N := Length(R.Findings);
  SetLength(R.Findings, N + 1);
  R.Findings[N].Severity := S;
  R.Findings[N].Face := AFace;
  R.Findings[N].Code := ACode;
  R.Findings[N].Detail := ADetail;
  case S of
    isvInfo: Inc(R.InfoCount);
    isvWarn: Inc(R.WarnCount);
    isvError: Inc(R.ErrorCount);
  end;
end;

procedure CheckFiles(const APersistDir: string; var R: TIntegrityReport);
var
  EventsP, MetaP: string;
begin
  EventsP := PathJoin2(APersistDir, 'events.jsonl');
  MetaP := PathJoin2(APersistDir, 'meta.json');
  if not FileExists(EventsP) then
    IntegrityAddFinding(R, isvError, 'events', 'missing',
      'events.jsonl absent; session has no authoritative source');
  if not FileExists(MetaP) then
    IntegrityAddFinding(R, isvWarn, 'meta', 'missing',
      'meta.json absent; rebuildable cache (counts fall back to events)');
end;

{ 逐行审计事件真源（与生产 loader 同一 codec 谓词，但不静默吞坏行）。
  生产 LoadSession 会容忍「最后一条 torn tail」并自愈；体检必须把它报出来，
  同时不把合法自愈误判为数据损坏（torn tail=warn，中段坏行=error）。 }
procedure CheckEventLines(const APersistDir: string; var R: TIntegrityReport);
var
  P: string;
  Lines: TStringArray;
  I, LastNonBlank: Integer;
  E: TEvent;
  Err: string;
begin
  P := PathJoin2(APersistDir, 'events.jsonl');
  if not FileExists(P) then
    Exit;
  try
    Lines := ReadFileLines(P);
  except
    on Ex: TObject do
    begin
      IntegrityAddFinding(R, isvError, 'events', 'read_failed',
        'events.jsonl read failed: ' + Ex.ClassName);
      Exit;
    end;
  end;
  LastNonBlank := -1;
  for I := 0 to High(Lines) do
    if Trim(Lines[I]) <> '' then
      LastNonBlank := I;
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    Inc(R.EventLines);
    if not TryEventFromJSON(Lines[I], E, Err) then
    begin
      if (I = LastNonBlank) and IsTornTailLine(Lines[I]) then
      begin
        Inc(R.TornTailLines);
        IntegrityAddFinding(R, isvWarn, 'events', 'torn_tail',
          'line ' + IntToStr(I + 1) + ': truncated tail (production load heals)');
      end
      else
      begin
        Inc(R.BadEventLines);
        IntegrityAddFinding(R, isvError, 'events', 'bad_line',
          'line ' + IntToStr(I + 1) + ': ' + Err);
      end;
    end;
  end;
end;

type
  { R930：同一次真源重放产出的消息真源（id → 折叠 JSON），供飞行记录
    durable 对账；只读、只在本单元内流转。 }
  TIntegrityTruthMessage = record
    Id: string;
    Json: string;
  end;
  TIntegrityTruth = array of TIntegrityTruthMessage;

function TruthJsonOf(const ATruth: TIntegrityTruth;
  const AId: string): string;
var
  I: Integer;
begin
  Result := '';
  if AId = '' then
    Exit;
  for I := 0 to High(ATruth) do
    if ATruth[I].Id = AId then
      Exit(ATruth[I].Json);
end;

procedure CheckTruth(const AHome, AWorkspaceKey, ASessionId: string;
  var R: TIntegrityReport; out ATruth: TIntegrityTruth;
  out ATruthKnown: Boolean);
var
  S: TSession;
  Snap: TSessionSnapshot;
  M: TSessionMeta;
  Err: string;
  MetaOk: Boolean;
  I: Integer;

  procedure ReportMeta;
  begin
    if not MetaOk then
    begin
      IntegrityAddFinding(R, isvWarn, 'meta', 'unreadable',
        'meta.json unreadable: ' + Err);
      Exit;
    end;
    if R.Events >= 0 then
    begin
      if M.EventCount <> R.Events then
        IntegrityAddFinding(R, isvWarn, 'meta', 'event_count',
          'meta.event_count=' + IntToStr(M.EventCount) +
          ' vs replayed=' + IntToStr(R.Events));
      if M.MessageCount <> R.Messages then
        IntegrityAddFinding(R, isvWarn, 'meta', 'message_count',
          'meta.message_count=' + IntToStr(M.MessageCount) +
          ' vs replayed=' + IntToStr(R.Messages));
    end;
  end;

begin
  ATruth := nil;
  ATruthKnown := False;
  { meta 是独立可重建缓存：即使事件真源已坏、生产 LoadSession 抛错，
    也必须单独报告它，不能因为一个面失败就吞掉其余体检结果。 }
  MetaOk := TryPeekSessionMeta(AHome, AWorkspaceKey, ASessionId, M, Err);
  R.Events := -1;
  R.Messages := -1;
  if not FileExists(PathJoin2(R.PersistDir, 'events.jsonl')) then
  begin
    ReportMeta;
    Exit;
  end;
  try
    S := LoadSessionReadOnly(AHome, AWorkspaceKey, ASessionId);
  except
    on E: TObject do
    begin
      IntegrityAddFinding(R, isvError, 'events', 'load_failed',
        'LoadSession rejected the event source: ' + E.ClassName);
      ReportMeta;
      Exit;
    end;
  end;
  try
    Snap := S.SnapshotOf('integrity-check');
    R.Events := Snap.EventCount;
    R.Messages := Snap.MessageCount;
    { R930：真源已成功重放，保留同 id 折叠 JSON 供录制 durable 对账。 }
    ATruthKnown := True;
    SetLength(ATruth, Length(Snap.Messages));
    for I := 0 to High(Snap.Messages) do
    begin
      ATruth[I].Id := Snap.Messages[I].Id;
      ATruth[I].Json := MessageToJSON(Snap.Messages[I]);
    end;
    IntegrityAddFinding(R, isvInfo, 'events', 'replay_ok',
      'event source replayed; events=' + IntToStr(R.Events) +
      ' messages=' + IntToStr(R.Messages));
    if S.LoadStats.ReplayIndexStale > 0 then
      IntegrityAddFinding(R, isvWarn, 'index', 'stale',
        'events.idx was stale during load (rebuilt or ignored)');
  finally
    S.Free;
  end;
  ReportMeta;
end;

procedure CheckIndex(const APersistDir: string; var R: TIntegrityReport);
var
  IdxPath, EventsP: string;
  Idx: TReplayIndex;
  Extended: Boolean;
  LoadRes: TReplayIndexLoad;
begin
  IdxPath := ReplayIndexPath(APersistDir);
  EventsP := PathJoin2(APersistDir, 'events.jsonl');
  if IdxPath = '' then
    Exit;
  if not FileExists(IdxPath) then
  begin
    IntegrityAddFinding(R, isvInfo, 'index', 'absent',
      'events.idx absent (derived cache; rebuilt on next load)');
    Exit;
  end;
  if not FileExists(EventsP) then
    Exit;
  try
    LoadRes := ReplayIndexLoadFile(IdxPath, EventsP, Idx, Extended);
  except
    on E: TObject do
    begin
      IntegrityAddFinding(R, isvWarn, 'index', 'load_failed',
        'events.idx load raised ' + E.ClassName);
      Exit;
    end;
  end;
  case LoadRes of
    rilHit:
      IntegrityAddFinding(R, isvInfo, 'index', 'ok',
        'events.idx valid; records=' + IntToStr(Idx.Count));
    rilMissing:
      IntegrityAddFinding(R, isvInfo, 'index', 'absent', 'events.idx missing');
    rilStale:
      IntegrityAddFinding(R, isvWarn, 'index', 'stale',
        'events.idx stale/corrupt; derived cache can be rebuilt');
  end;
end;

procedure CheckFlightRec(const APersistDir: string;
  const ATruth: TIntegrityTruth; ATruthKnown: Boolean;
  var R: TIntegrityReport);
var
  Recs: TFlightRecInfoArray;
  Probe: TFlightRecInfo;
  Reason, LTruth: string;
  I, Bad, BadBody, Orphans: Integer;
begin
  Recs := FlightRecList(APersistDir);
  Bad := 0;
  for I := 0 to High(Recs) do
    if Recs[I].Corrupt then
      Inc(Bad);
  if Bad > 0 then
    IntegrityAddFinding(R, isvError, 'flightrec', 'corrupt_header',
      IntToStr(Bad) + ' recording(s) with damaged headers');
  for I := 0 to High(Recs) do
    if Recs[I].Truncated then
      IntegrityAddFinding(R, isvWarn, 'flightrec', 'truncated',
        'turn=' + Recs[I].Assistant + ' reason=' + Recs[I].Reason);
  { R926：头健康还要验 body——旧实现只看头，body CRC/JSON/delta 坏时
    verify 报 headers_ok 假阴性（session replay 已能报 crc_mismatch）。
    逐条走 owner 层 FlightRecProbe；坏 body 是 error（录制不可回放，
    与 R909 坏头同级），truncated 仍是 warn（崩溃半写，R911 预期）。 }
  BadBody := 0;
  Orphans := 0;
  for I := 0 to High(Recs) do
    if (not Recs[I].Corrupt) and (not Recs[I].Truncated) then
    begin
      LTruth := '';
      if ATruthKnown then
        LTruth := TruthJsonOf(ATruth, Recs[I].Assistant);
      if not FlightRecProbe(Recs[I].Path, Probe, Reason, LTruth) then
      begin
        Inc(BadBody);
        { R930：自洽但与真源不一致是 error（录制不是该会话事实）；其余
          body/预期损坏沿用 R926/R928 的 bad_payload。 }
        if Pos('durable_mismatch', Reason) = 1 then
          IntegrityAddFinding(R, isvError, 'flightrec', 'durable_mismatch',
            'turn=' + Recs[I].Assistant + ' reason=' + Reason)
        else
          IntegrityAddFinding(R, isvError, 'flightrec', 'bad_payload',
            'turn=' + Recs[I].Assistant + ' reason=' + Reason);
      end
      else if ATruthKnown and (LTruth = '') then
      begin
        { R930：录制不在当前消息窗（rewind/compact 后的派生残留）是
          warn——不能与「同 id 内容不同」同级报 error；replay --against
          仍保持严格。 }
        Inc(Orphans);
        IntegrityAddFinding(R, isvWarn, 'flightrec', 'not_in_track',
          'turn=' + Recs[I].Assistant +
          ' (recording not in current message window; rewind/compaction)');
      end;
    end;
  if Length(Recs) = 0 then
    IntegrityAddFinding(R, isvInfo, 'flightrec', 'absent',
      'no recordings (turns before R906 or persistence disabled)')
  else if (Bad = 0) and (BadBody = 0) and (Orphans = 0) then
    IntegrityAddFinding(R, isvInfo, 'flightrec', 'headers_ok',
      IntToStr(Length(Recs)) + ' recording header(s) verified');
end;

procedure AddAction(var A: TIntegrityRepairActionArray;
  const AFace, ACode, ADetail: string; AApplied: Boolean);
var
  N: Integer;
begin
  N := Length(A);
  SetLength(A, N + 1);
  A[N].Face := AFace;
  A[N].Code := ACode;
  A[N].Detail := ADetail;
  A[N].Applied := AApplied;
end;

{ 与 session.core 的 torn-tail 判定同源（花括号配平 + 字符串状态）。
  只在「无尾换行」时调用，前缀逐行经生产 codec 校验；不把完整但非法
  JSON 的尾行误判为可修。 }
function IsTornTailShape(const ALine: string): Boolean;
var
  Depth, I: Integer;
  InStr, Esc: Boolean;
begin
  Result := False;
  if (Trim(ALine) = '') or (ALine[1] <> '{') then
    Exit;
  Depth := 0;
  InStr := False;
  Esc := False;
  for I := 1 to Length(ALine) do
  begin
    if InStr then
    begin
      if Esc then
        Esc := False
      else if ALine[I] = '\' then
        Esc := True
      else if ALine[I] = '"' then
        InStr := False;
      Continue;
    end;
    if ALine[I] = '"' then
      InStr := True
    else if ALine[I] = '{' then
      Inc(Depth)
    else if ALine[I] = '}' then
      Dec(Depth);
  end;
  Result := (Depth <> 0) or InStr or Esc;
end;

function PlanTornTail(const APersistDir: string; AApply: Boolean;
  var AActions: TIntegrityRepairActionArray; out AErr: string): Boolean;
var
  P, Text, Prefix, Backup: string;
  Lines: TStringArray;
  I, CutAt: Integer;
  E: TEvent;
  Err: string;
begin
  Result := True;
  AErr := '';
  P := PathJoin2(APersistDir, 'events.jsonl');
  if not FileExists(P) then
    Exit;
  try
    Text := ReadFileTextVerbatim(P);
  except
    on Ex: TObject do
    begin
      Result := False;
      AErr := 'cannot read events.jsonl: ' + Ex.ClassName;
      Exit;
    end;
  end;
  if (Text = '') or (Text[Length(Text)] = #10) then
    Exit;
  Lines := ReadFileLines(P);
  if Length(Lines) = 0 then
    Exit;
  if not IsTornTailShape(Lines[High(Lines)]) then
    Exit;
  for I := 0 to High(Lines) - 1 do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    if not TryEventFromJSON(Lines[I], E, Err) then
    begin
      Result := False;
      AErr := 'prefix line ' + IntToStr(I + 1) + ' is not parseable; refuse repair';
      Exit;
    end;
  end;
  CutAt := Length(Text) - Length(Lines[High(Lines)]);
  if (CutAt < 0) or (CutAt > Length(Text)) then
  begin
    Result := False;
    AErr := 'prefix length inconsistent; refuse repair';
    Exit;
  end;
  Prefix := Copy(Text, 1, CutAt);
  Backup := P + '.corrupt';
  if FileExists(Backup) then
  begin
    Result := False;
    AErr := 'backup exists; refuse to overwrite: ' + Backup;
    Exit;
  end;
  if AApply then
  begin
    try
      WriteAtomic(Backup, StringToBytes(Text), PermDefault);
      WriteAtomic(P, StringToBytes(Prefix), PermDefault);
    except
      on Ex: TObject do
      begin
        Result := False;
        AErr := 'repair write failed: ' + Ex.ClassName;
        Exit;
      end;
    end;
  end;
  AddAction(AActions, 'events', 'torn_tail',
    'drop ' + IntToStr(Length(Text) - CutAt) + ' unparseable tail byte(s); backup=' +
    ExtractFileName(Backup), AApply);
end;

function PlanIndex(const APersistDir: string; AApply: Boolean;
  var AActions: TIntegrityRepairActionArray; out AErr: string): Boolean;
var
  IdxPath, EventsP, Backup: string;
  Idx: TReplayIndex;
  Extended: Boolean;
  LoadRes: TReplayIndexLoad;
begin
  Result := True;
  AErr := '';
  IdxPath := ReplayIndexPath(APersistDir);
  EventsP := PathJoin2(APersistDir, 'events.jsonl');
  if (IdxPath = '') or (not FileExists(IdxPath)) or (not FileExists(EventsP)) then
    Exit;
  try
    LoadRes := ReplayIndexLoadFile(IdxPath, EventsP, Idx, Extended);
  except
    LoadRes := rilStale;
  end;
  if LoadRes = rilHit then
    Exit;
  Backup := IdxPath + '.corrupt';
  if FileExists(Backup) then
  begin
    Result := False;
    AErr := 'backup exists; refuse to overwrite: ' + Backup;
    Exit;
  end;
  if AApply then
  begin
    try
      WriteAtomic(Backup, StringToBytes(ReadFileText(IdxPath)), PermDefault);
      if not ReplayIndexDrop(IdxPath) then
      begin
        Result := False;
        AErr := 'events.idx removal failed';
        Exit;
      end;
    except
      on Ex: TObject do
      begin
        Result := False;
        AErr := 'index repair failed: ' + Ex.ClassName;
        Exit;
      end;
    end;
  end;
  AddAction(AActions, 'index', 'stale',
    'drop derived events.idx; backup=' + ExtractFileName(Backup), AApply);
end;

{ R913：修复前置的 fail-closed 检查。任何「不可解析且不是可修 torn 尾行」
  的事件行都拒修——包括以换行结尾的完整坏行、中段坏行、以及前缀坏行。
  这样 owner 自身就不会把「真源已坏但恰好没有半写尾」误报成安全。 }
function EventSourceHasUnrepairable(const APersistDir: string;
  out AErr: string): Boolean;
var
  P, Text: string;
  Lines: TStringArray;
  I, LastNonBlank: Integer;
  E: TEvent;
  Err: string;
  EndsNewline, TornTail: Boolean;
begin
  Result := False;
  AErr := '';
  P := PathJoin2(APersistDir, 'events.jsonl');
  if not FileExists(P) then
  begin
    Result := True;
    AErr := 'events.jsonl absent; refuse repair';
    Exit;
  end;
  try
    Text := ReadFileTextVerbatim(P);
    Lines := ReadFileLines(P);
  except
    on Ex: TObject do
    begin
      Result := True;
      AErr := 'cannot read events.jsonl: ' + Ex.ClassName;
      Exit;
    end;
  end;
  EndsNewline := (Text <> '') and (Text[Length(Text)] = #10);
  LastNonBlank := -1;
  for I := 0 to High(Lines) do
    if Trim(Lines[I]) <> '' then
      LastNonBlank := I;
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    if TryEventFromJSON(Lines[I], E, Err) then
      Continue;
    TornTail := (I = LastNonBlank) and (not EndsNewline) and
      IsTornTailShape(Lines[I]);
    if not TornTail then
    begin
      Result := True;
      AErr := 'unrepairable event line ' + IntToStr(I + 1) + '; refuse repair';
      Exit;
    end;
  end;
end;

function SessionIntegrityRepair(const APersistDir: string; AApply: Boolean;
  out AActions: TIntegrityRepairActionArray; out AErr: string): Boolean;
begin
  AActions := nil;
  AErr := '';
  if EventSourceHasUnrepairable(APersistDir, AErr) then
    Exit(False);
  Result := PlanTornTail(APersistDir, AApply, AActions, AErr);
  if not Result then
    Exit;
  Result := PlanIndex(APersistDir, AApply, AActions, AErr);
end;

function SessionIntegrityCheck(const AHome, AWorkspaceKey, ASessionId,
  APersistDir: string; out AReport: TIntegrityReport): Boolean;
var
  Truth: TIntegrityTruth;
  TruthKnown: Boolean;
begin
  AReport := Default(TIntegrityReport);
  AReport.SessionId := ASessionId;
  AReport.PersistDir := APersistDir;
  CheckFiles(APersistDir, AReport);
  CheckEventLines(APersistDir, AReport);
  CheckTruth(AHome, AWorkspaceKey, ASessionId, AReport, Truth, TruthKnown);
  CheckIndex(APersistDir, AReport);
  CheckFlightRec(APersistDir, Truth, TruthKnown, AReport);
  AReport.Ok := AReport.ErrorCount = 0;
  Result := AReport.Ok;
end;

end.
