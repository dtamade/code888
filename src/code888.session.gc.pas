unit code888.session.gc;
{**
 * session.gc — 会话保留/GC（P02）。
 * 分层：纯计划（年龄/总量选择、活跃保护、边界与 over-cap 诚实）与薄执行器
 * （活跃二次确认、原子目录删除、索引清理、0600 审计）分离；无 TUI/CLI 依赖。
 * 真源 = sessions/<wkey>/<id>/（meta/events/checkpoints）；删除后索引缓存
 * 由 session.index 清理，失败降级读侧重建（单源语义不变）。
 * 活跃 = 会话目录 `.session.lock` 上存在共享 flock（会话装载/写者持有；
 * 进程崩溃由内核释放，无陈旧标记）；探测失败按活跃 fail-closed。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.time,
  nextpas.core.time.iso8601,
  nextpas.core.time.offsetdatetime,
  nextpas.core.text.conv,
  code888.session,
  code888.session.index;

type
  { GC 候选（扫描面；UpdatedMs=0 表示时间不可知，年龄策略不删）。 }
  TGcCandidate = record
    WorkspaceKey: string;
    Id: string;
    UpdatedMs: Int64;
    Bytes: Int64;
    Active: Boolean;
  end;
  TGcCandidateArray = array of TGcCandidate;

  { 策略：0 = 该策略关闭；OlderThanSec 按 updated_at 年龄（>= 即命中）；
    MaxBytes 按候选总量从最旧开始删到 <= 上限。 }
  TGcPolicy = record
    OlderThanSec: Int64;
    MaxBytes: Int64;
  end;

  TGcPlanItem = record
    WorkspaceKey: string;
    Id: string;
    Reason: string;   { 'older-than' | 'max-size' }
    UpdatedMs: Int64;
    Bytes: Int64;
  end;
  TGcPlanItemArray = array of TGcPlanItem;

  TGcPlan = record
    Items: TGcPlanItemArray;
    Kept: Integer;
    TotalBytes: Int64;
    RemainingBytes: Int64;
    OverCap: Boolean;  { 活跃/时间不可知候选使上限无法达成（诚实保留） }
  end;

{ 纯计划（无 IO/时钟；ANowMs 注入）：活跃永不入选；年龄 >= 阈值命中；
  总量上限按最旧优先；上限恰好相等不删。 }
function PlanSessionGc(const ACandidates: TGcCandidateArray;
  const APolicy: TGcPolicy; ANowMs: Int64): TGcPlan;

{ 时长/容量解析：`90`(秒) / `30s` / `15m` / `24h` / `7d` / `2w`；
  `1024`(字节) / `512k` / `64m` / `2g`（1k=1024）。0/负数/未知后缀/溢出 False。 }
function ParseGcDurationSec(const AText: string; out ASec: Int64): Boolean;
function ParseGcSizeBytes(const AText: string; out ABytes: Int64): Boolean;

{ 扫描所有 workspace 下会话（只读 meta + 目录字节 + 活跃探测；不装载会话）。 }
function CollectGcCandidates(const AHome: string;
  out ACandidates: TGcCandidateArray): Boolean;

{ 单 id 的 workspace 位置（删除/诊断用；按目录存在枚举）。 }
function FindSessionWorkspaces(const AHome, ASessionId: string): TStringArray;
function SessionBytesAt(const AHome, AWorkspaceKey, ASessionId: string): Int64;

{ 薄执行器：dry-run 只计数；执行时二次活跃确认，逐项原子删除并写审计。
  批量删除后按受影响 workspace 一次清索引（读侧可重建）。
  AErrors 非空即部分失败（调用方 rc=2）；AWouldDelete 在 dry-run 下计数。 }
function ExecuteSessionGc(const AHome: string; const APlan: TGcPlan;
  ADryRun: Boolean; out ADeleted, AWouldDelete: Integer;
  out ABytes: Int64; out AErrors: TStringArray): Boolean;

{ 单条审计（0600 JSONL，位于 sessions/gc-audit.jsonl；失败不影响删除结果）。 }
procedure AppendSessionGcAudit(const AHome, AAction, AWorkspaceKey, ASessionId: string;
  ABytes: Int64; const AReason: string; AOk: Boolean);

implementation

function JsonAuditLine(const AAction, AWorkspaceKey, ASessionId, AReason: string;
  ABytes: Int64; AOk: Boolean): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('ts'); B.Str(FormatISO8601UTC(UnixNowSec));
  B.Key('action'); B.Str(AAction);
  B.Key('workspace_key'); B.Str(AWorkspaceKey);
  B.Key('session'); B.Str(ASessionId);
  B.Key('bytes'); B.Int(ABytes);
  B.Key('reason'); B.Str(AReason);
  B.Key('ok'); B.Bool(AOk);
  B.EndObject;
  Result := B.ToString;
end;

procedure AppendSessionGcAudit(const AHome, AAction, AWorkspaceKey, ASessionId: string;
  ABytes: Int64; const AReason: string; AOk: Boolean);
var
  Root, Path, Line: string;
  LBytes: TBytes;
  F: IFile;
begin
  if (AHome = '') or (ASessionId = '') then
    Exit;
  Root := PathJoin2(AHome, 'sessions');
  try
    if not IsDir(Root) then
      MkdirAll(Root);
    Path := PathJoin2(Root, 'gc-audit.jsonl');
    F := Open(Path, [fmWrite, fmAppend, fmCreate]);
    try
      Chmod(Path, TFilePermission($180)); { 0600 }
      Line := JsonAuditLine(AAction, AWorkspaceKey, ASessionId, AReason, ABytes, AOk) + #10;
      LBytes := StringToBytes(Line);
      if Length(LBytes) > 0 then
        F.Write(LBytes[0], SizeUInt(Length(LBytes)));
    finally
      F := nil;
    end;
  except
    { 审计是旁路证据：写失败不改变删除/保留语义。 }
    ;
  end;
end;

procedure SortPlanItems(var AItems: TGcPlanItemArray);
var
  I, J: Integer;
  Tmp: TGcPlanItem;
begin
  for I := 1 to High(AItems) do
  begin
    Tmp := AItems[I];
    J := I - 1;
    while (J >= 0) and ((AItems[J].UpdatedMs > Tmp.UpdatedMs) or
      ((AItems[J].UpdatedMs = Tmp.UpdatedMs) and (AItems[J].Id > Tmp.Id))) do
    begin
      AItems[J + 1] := AItems[J];
      Dec(J);
    end;
    AItems[J + 1] := Tmp;
  end;
end;

function PlanSessionGc(const ACandidates: TGcCandidateArray;
  const APolicy: TGcPolicy; ANowMs: Int64): TGcPlan;
var
  I, N, Best, Selected: Integer;
  Sel: array of Boolean;
  Reason: array of string;
  C: TGcCandidate;
  NeedAge: Boolean;
begin
  Result.Items := nil;
  Result.Kept := 0;
  Result.TotalBytes := 0;
  Result.RemainingBytes := 0;
  Result.OverCap := False;
  N := Length(ACandidates);
  if N = 0 then
    Exit;
  SetLength(Sel, N);
  SetLength(Reason, N);
  for I := 0 to N - 1 do
  begin
    Sel[I] := False;
    Reason[I] := '';
    if ACandidates[I].Bytes > 0 then
      Inc(Result.TotalBytes, ACandidates[I].Bytes);
    if ACandidates[I].Bytes > 0 then
      Inc(Result.RemainingBytes, ACandidates[I].Bytes);
  end;
  Selected := 0;

  { 1) 年龄策略：活跃/时间不可知永不命中；>= 阈值即删。 }
  NeedAge := APolicy.OlderThanSec > 0;
  if NeedAge then
    for I := 0 to N - 1 do
    begin
      C := ACandidates[I];
      if C.Active or (C.UpdatedMs <= 0) then
        Continue;
      if ANowMs - C.UpdatedMs >= APolicy.OlderThanSec * 1000 then
      begin
        Sel[I] := True;
        Reason[I] := 'older-than';
        Inc(Selected);
        if C.Bytes > 0 then
          Dec(Result.RemainingBytes, C.Bytes);
      end;
    end;

  { 2) 总量策略：最旧优先，活跃/时间不可知不删；无法达成即 OverCap。 }
  if APolicy.MaxBytes > 0 then
    while Result.RemainingBytes > APolicy.MaxBytes do
    begin
      Best := -1;
      for I := 0 to N - 1 do
      begin
        if Sel[I] or ACandidates[I].Active or (ACandidates[I].UpdatedMs <= 0) then
          Continue;
        if (Best < 0) or (ACandidates[I].UpdatedMs < ACandidates[Best].UpdatedMs) or
          ((ACandidates[I].UpdatedMs = ACandidates[Best].UpdatedMs) and
           (ACandidates[I].Id < ACandidates[Best].Id)) then
          Best := I;
      end;
      if Best < 0 then
      begin
        Result.OverCap := True;
        Break;
      end;
      Sel[Best] := True;
      Reason[Best] := 'max-size';
      Inc(Selected);
      if ACandidates[Best].Bytes > 0 then
        Dec(Result.RemainingBytes, ACandidates[Best].Bytes);
    end;

  SetLength(Result.Items, Selected);
  Best := 0;
  for I := 0 to N - 1 do
    if Sel[I] then
    begin
      Result.Items[Best].WorkspaceKey := ACandidates[I].WorkspaceKey;
      Result.Items[Best].Id := ACandidates[I].Id;
      Result.Items[Best].Reason := Reason[I];
      Result.Items[Best].UpdatedMs := ACandidates[I].UpdatedMs;
      Result.Items[Best].Bytes := ACandidates[I].Bytes;
      Inc(Best);
    end;
  SortPlanItems(Result.Items);
  Result.Kept := N - Selected;
  if Result.RemainingBytes < 0 then
    Result.RemainingBytes := 0;
end;

function ParseGcDurationSec(const AText: string; out ASec: Int64): Boolean;
var
  S, Num: string;
  Mult, V: Int64;
begin
  Result := False;
  ASec := 0;
  S := LowerCase(Trim(AText));
  if S = '' then
    Exit;
  Mult := 1;
  case S[Length(S)] of
    's': begin Mult := 1; Delete(S, Length(S), 1); end;
    'm': begin Mult := 60; Delete(S, Length(S), 1); end;
    'h': begin Mult := 3600; Delete(S, Length(S), 1); end;
    'd': begin Mult := 86400; Delete(S, Length(S), 1); end;
    'w': begin Mult := 604800; Delete(S, Length(S), 1); end;
  end;
  Num := Trim(S);
  if Num = '' then
    Exit;
  if not TryStrToInt64(Num, V) then
    Exit;
  if V <= 0 then
    Exit;
  if V > High(Int64) div Mult then
    Exit;
  ASec := V * Mult;
  Result := True;
end;

function ParseGcSizeBytes(const AText: string; out ABytes: Int64): Boolean;
var
  S, Num: string;
  Mult, V: Int64;
  L: Integer;
begin
  Result := False;
  ABytes := 0;
  S := LowerCase(Trim(AText));
  if S = '' then
    Exit;
  Mult := 1;
  L := Length(S);
  if L >= 2 then
    case Copy(S, L - 1, 2) of
      'kb': begin Mult := 1024; Delete(S, L - 1, 2); end;
      'mb': begin Mult := 1024 * 1024; Delete(S, L - 1, 2); end;
      'gb': begin Mult := Int64(1024) * 1024 * 1024; Delete(S, L - 1, 2); end;
    else
      case S[L] of
        'k': begin Mult := 1024; Delete(S, L, 1); end;
        'm': begin Mult := 1024 * 1024; Delete(S, L, 1); end;
        'g': begin Mult := Int64(1024) * 1024 * 1024; Delete(S, L, 1); end;
      end;
    end
  else if L = 1 then
    case S[1] of
      'k': begin Mult := 1024; Delete(S, 1, 1); end;
      'm': begin Mult := 1024 * 1024; Delete(S, 1, 1); end;
      'g': begin Mult := Int64(1024) * 1024 * 1024; Delete(S, 1, 1); end;
    end;
  Num := Trim(S);
  if Num = '' then
    Exit;
  if not TryStrToInt64(Num, V) then
    Exit;
  if V <= 0 then
    Exit;
  if V > High(Int64) div Mult then
    Exit;
  ABytes := V * Mult;
  Result := True;
end;

function DirBytesRec(const ADir: string): Int64;
var
  Entries: TDirEntryArray;
  I: Integer;
  P: string;
begin
  Result := 0;
  try
    Entries := ReadDir(ADir);
  except
    Exit;
  end;
  for I := 0 to High(Entries) do
  begin
    P := PathJoin2(ADir, Entries[I].Name);
    if Entries[I].IsDir then
      Inc(Result, DirBytesRec(P))
    else
      try
        Inc(Result, FileSize(P));
      except
        ;
      end;
  end;
end;

function TryUpdatedMs(const AUpdatedAt: string; out AMs: Int64): Boolean;
var
  ADT: TOffsetDateTime;
begin
  AMs := 0;
  Result := False;
  if AUpdatedAt = '' then
    Exit;
  { 消费 core 已落 origin/main 的 ISO8601 offset 解析（pinned rev 6ddde041
    即含；禁用本地未推送的 FlexibleTimeMs）。 }
  if not TryParseISO8601DateTimeOffset(AUpdatedAt, ADT) then
    Exit;
  AMs := ADT.ToUnixMillis;
  if AMs < 0 then
  begin
    AMs := 0;
    Exit;
  end;
  Result := True;
end;

function CollectGcCandidates(const AHome: string;
  out ACandidates: TGcCandidateArray): Boolean;
var
  Root, WDir, SDir: string;
  WEntries, SEntries: TDirEntryArray;
  I, J, N: Integer;
  M: TSessionMeta;
  Err: string;
  C: TGcCandidate;
begin
  ACandidates := nil;
  Result := False;
  if AHome = '' then
    Exit;
  Root := PathJoin2(AHome, 'sessions');
  if not IsDir(Root) then
  begin
    Result := True;
    Exit;
  end;
  try
    WEntries := ReadDir(Root);
  except
    Exit;
  end;
  N := 0;
  for I := 0 to High(WEntries) do
  begin
    if (not WEntries[I].IsDir) or (WEntries[I].Name = '') then
      Continue;
    WDir := PathJoin2(Root, WEntries[I].Name);
    try
      SEntries := ReadDir(WDir);
    except
      Continue;
    end;
    for J := 0 to High(SEntries) do
    begin
      if not SEntries[J].IsDir then
        Continue;
      if not IsValidSessionId(SEntries[J].Name) then
        Continue;
      SDir := PathJoin2(WDir, SEntries[J].Name);
      C.WorkspaceKey := WEntries[I].Name;
      C.Id := SEntries[J].Name;
      C.Bytes := DirBytesRec(SDir);
      C.UpdatedMs := 0;
      C.Active := SessionIsActive(AHome, C.WorkspaceKey, C.Id);
      if TryPeekSessionMeta(AHome, C.WorkspaceKey, C.Id, M, Err) then
        TryUpdatedMs(M.UpdatedAt, C.UpdatedMs);
      SetLength(ACandidates, N + 1);
      ACandidates[N] := C;
      Inc(N);
    end;
  end;
  Result := True;
end;

function FindSessionWorkspaces(const AHome, ASessionId: string): TStringArray;
var
  Root: string;
  WEntries: TDirEntryArray;
  I, N: Integer;
begin
  Result := nil;
  if (AHome = '') or (not IsValidSessionId(ASessionId)) then
    Exit;
  Root := PathJoin2(AHome, 'sessions');
  if not IsDir(Root) then
    Exit;
  try
    WEntries := ReadDir(Root);
  except
    Exit;
  end;
  N := 0;
  for I := 0 to High(WEntries) do
  begin
    if (not WEntries[I].IsDir) or (WEntries[I].Name = '') then
      Continue;
    if IsDir(PathJoin2(PathJoin2(Root, WEntries[I].Name), ASessionId)) then
    begin
      SetLength(Result, N + 1);
      Result[N] := WEntries[I].Name;
      Inc(N);
    end;
  end;
end;

function SessionBytesAt(const AHome, AWorkspaceKey, ASessionId: string): Int64;
begin
  Result := 0;
  if (AHome = '') or (AWorkspaceKey = '') or (not IsValidSessionId(ASessionId)) then
    Exit;
  Result := DirBytesRec(SessionPersistPath(AHome, AWorkspaceKey, ASessionId));
end;

function ExecuteSessionGc(const AHome: string; const APlan: TGcPlan;
  ADryRun: Boolean; out ADeleted, AWouldDelete: Integer;
  out ABytes: Int64; out AErrors: TStringArray): Boolean;
var
  I, N: Integer;
  Affected: TStringArray;
  NAff: Integer;
  Ok, Found: Boolean;
  W: string;
begin
  ADeleted := 0;
  AWouldDelete := 0;
  ABytes := 0;
  AErrors := nil;
  Affected := nil;
  NAff := 0;
  Result := True;
  for I := 0 to High(APlan.Items) do
  begin
    if ADryRun then
    begin
      Inc(AWouldDelete);
      Inc(ABytes, APlan.Items[I].Bytes);
      Continue;
    end;
    if SessionIsActive(AHome, APlan.Items[I].WorkspaceKey, APlan.Items[I].Id) then
    begin
      SetLength(AErrors, Length(AErrors) + 1);
      AErrors[High(AErrors)] := 'active: ' + APlan.Items[I].Id;
      Result := False;
      Continue;
    end;
    Ok := DeleteSession(AHome, APlan.Items[I].WorkspaceKey,
      APlan.Items[I].Id, False);
    AppendSessionGcAudit(AHome, 'gc', APlan.Items[I].WorkspaceKey,
      APlan.Items[I].Id, APlan.Items[I].Bytes, APlan.Items[I].Reason, Ok);
    if not Ok then
    begin
      SetLength(AErrors, Length(AErrors) + 1);
      AErrors[High(AErrors)] := 'delete failed: ' + APlan.Items[I].Id;
      Result := False;
      Continue;
    end;
    Inc(ADeleted);
    Inc(ABytes, APlan.Items[I].Bytes);
    Found := False;
    for N := 0 to NAff - 1 do
      if Affected[N] = APlan.Items[I].WorkspaceKey then
      begin
        Found := True;
        Break;
      end;
    if not Found then
    begin
      SetLength(Affected, NAff + 1);
      Affected[NAff] := APlan.Items[I].WorkspaceKey;
      Inc(NAff);
    end;
  end;
  if not ADryRun then
    for N := 0 to NAff - 1 do
    begin
      W := Affected[N];
      if not SessionIndexDrop(AHome, W) then
        ; { 索引清理失败降级读侧重建（删除真源已完成）。 }
    end;
end;
end.
