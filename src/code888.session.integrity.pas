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

{ 对一个已定位的持久目录做只读体检。AHome/AWorkspaceKey 用于 meta 与
  真源重放；APersistDir 用于旁车/飞行记录。异常一律作为 error finding，
  不向外抛（CLI 需要稳定退出码）。 }
function SessionIntegrityCheck(const AHome, AWorkspaceKey, ASessionId,
  APersistDir: string; out AReport: TIntegrityReport): Boolean;

function IntegritySeverityToStr(const S: TIntegritySeverity): string;

implementation

uses
  nextpas.core.fs,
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

procedure AddFinding(var R: TIntegrityReport; const S: TIntegritySeverity;
  const AFace, ACode, ADetail: string);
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
    AddFinding(R, isvError, 'events', 'missing',
      'events.jsonl absent; session has no authoritative source');
  if not FileExists(MetaP) then
    AddFinding(R, isvWarn, 'meta', 'missing',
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
      AddFinding(R, isvError, 'events', 'read_failed',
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
        AddFinding(R, isvWarn, 'events', 'torn_tail',
          'line ' + IntToStr(I + 1) + ': truncated tail (production load heals)');
      end
      else
      begin
        Inc(R.BadEventLines);
        AddFinding(R, isvError, 'events', 'bad_line',
          'line ' + IntToStr(I + 1) + ': ' + Err);
      end;
    end;
  end;
end;

procedure CheckTruth(const AHome, AWorkspaceKey, ASessionId: string;
  var R: TIntegrityReport);
var
  S: TSession;
  Snap: TSessionSnapshot;
  M: TSessionMeta;
  Err: string;
  MetaOk: Boolean;

  procedure ReportMeta;
  begin
    if not MetaOk then
    begin
      AddFinding(R, isvWarn, 'meta', 'unreadable',
        'meta.json unreadable: ' + Err);
      Exit;
    end;
    if R.Events >= 0 then
    begin
      if M.EventCount <> R.Events then
        AddFinding(R, isvWarn, 'meta', 'event_count',
          'meta.event_count=' + IntToStr(M.EventCount) +
          ' vs replayed=' + IntToStr(R.Events));
      if M.MessageCount <> R.Messages then
        AddFinding(R, isvWarn, 'meta', 'message_count',
          'meta.message_count=' + IntToStr(M.MessageCount) +
          ' vs replayed=' + IntToStr(R.Messages));
    end;
  end;

begin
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
      AddFinding(R, isvError, 'events', 'load_failed',
        'LoadSession rejected the event source: ' + E.ClassName);
      ReportMeta;
      Exit;
    end;
  end;
  try
    Snap := S.SnapshotOf('integrity-check');
    R.Events := Snap.EventCount;
    R.Messages := Snap.MessageCount;
    AddFinding(R, isvInfo, 'events', 'replay_ok',
      'event source replayed; events=' + IntToStr(R.Events) +
      ' messages=' + IntToStr(R.Messages));
    if S.LoadStats.ReplayIndexStale > 0 then
      AddFinding(R, isvWarn, 'index', 'stale',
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
    AddFinding(R, isvInfo, 'index', 'absent',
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
      AddFinding(R, isvWarn, 'index', 'load_failed',
        'events.idx load raised ' + E.ClassName);
      Exit;
    end;
  end;
  case LoadRes of
    rilHit:
      AddFinding(R, isvInfo, 'index', 'ok',
        'events.idx valid; records=' + IntToStr(Idx.Count));
    rilMissing:
      AddFinding(R, isvInfo, 'index', 'absent', 'events.idx missing');
    rilStale:
      AddFinding(R, isvWarn, 'index', 'stale',
        'events.idx stale/corrupt; derived cache can be rebuilt');
  end;
end;

procedure CheckFlightRec(const APersistDir: string; var R: TIntegrityReport);
var
  Recs: TFlightRecInfoArray;
  I, Bad: Integer;
begin
  Recs := FlightRecList(APersistDir);
  Bad := 0;
  for I := 0 to High(Recs) do
    if Recs[I].Corrupt then
      Inc(Bad);
  if Bad > 0 then
    AddFinding(R, isvError, 'flightrec', 'corrupt_header',
      IntToStr(Bad) + ' recording(s) with damaged headers');
  for I := 0 to High(Recs) do
    if Recs[I].Truncated then
      AddFinding(R, isvWarn, 'flightrec', 'truncated',
        'turn=' + Recs[I].Assistant + ' reason=' + Recs[I].Reason);
  if Length(Recs) = 0 then
    AddFinding(R, isvInfo, 'flightrec', 'absent',
      'no recordings (turns before R906 or persistence disabled)')
  else if Bad = 0 then
    AddFinding(R, isvInfo, 'flightrec', 'headers_ok',
      IntToStr(Length(Recs)) + ' recording header(s) verified');
end;

function SessionIntegrityCheck(const AHome, AWorkspaceKey, ASessionId,
  APersistDir: string; out AReport: TIntegrityReport): Boolean;
begin
  AReport := Default(TIntegrityReport);
  AReport.SessionId := ASessionId;
  AReport.PersistDir := APersistDir;
  CheckFiles(APersistDir, AReport);
  CheckEventLines(APersistDir, AReport);
  CheckTruth(AHome, AWorkspaceKey, ASessionId, AReport);
  CheckIndex(APersistDir, AReport);
  CheckFlightRec(APersistDir, AReport);
  AReport.Ok := AReport.ErrorCount = 0;
  Result := AReport.Ok;
end;

end.
