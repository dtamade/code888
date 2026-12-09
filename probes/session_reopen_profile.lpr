program session_reopen_profile;
{**
 * session_reopen_profile — 拆解 session.open.append-reopen 的 20ms 成本。
 *
 * 真路径：与 benchmarks/session/bench_session_open.lpr 相同（复制 63k fixture、
 * 建会话目录、真实 RecordMessage+FlushPersist 追加、再 LoadSession）。额外只
 * 观测公开面的耗时：events.idx 原始读取、ReplayIndexLoadFile 校验+解码、
 * 有索引的 LoadSession、删索引后的全量 LoadSession。
 *
 * 用法（仓库根）：
 *   fpc ... -o build/bin/session_reopen_profile probes/session_reopen_profile.lpr
 *   taskset -c 2-7 build/bin/session_reopen_profile
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.time.base,
  code888.protocol.types,
  code888.session,
  code888.session.replayindex;

const
  kHome = 'build/bench-session-profile-home';
  kWorkspace = 'benchws';
  kFixture = 'benchmarks/session/fixtures/session-63k.jsonl';
  kSamples = 7;

var
  GDir: string;
  GEvents: string;

function MsSince(const A0: TInstant): Double;
begin
  Result := TInstant.Now.DurationSince(A0).AsNanoseconds / 1000000.0;
end;

function MedianOf(const AValues: array of Double): Double;
var
  I, J: Integer;
  S: array of Double;
  T: Double;
begin
  SetLength(S, System.Length(AValues));
  for I := 0 to High(AValues) do
    S[I] := AValues[I];
  for I := 0 to System.Length(S) - 2 do
    for J := 0 to System.Length(S) - 2 - I do
      if S[J] > S[J + 1] then
      begin
        T := S[J]; S[J] := S[J + 1]; S[J + 1] := T;
      end;
  Result := S[System.Length(S) div 2];
end;

function MinOf(const AValues: array of Double): Double;
var
  I: Integer;
begin
  Result := AValues[0];
  for I := 1 to High(AValues) do
    if AValues[I] < Result then
      Result := AValues[I];
end;

procedure PrintSeries(const AName: string; const AValues: array of Double);
var
  I: Integer;
begin
  WriteLn(AName, ': median_ms=', MedianOf(AValues):0:3,
    ' min_ms=', MinOf(AValues):0:3, ' samples=', System.Length(AValues));
  Write(AName, ' values=');
  for I := 0 to High(AValues) do
    Write(AValues[I]:0:3, ' ');
  WriteLn;
end;

procedure PrepareSession;
var
  S: TSession;
begin
  RemoveAll(kHome);
  GDir := SessionPersistPath(kHome, kWorkspace, 'profile-63k');
  MkdirAll(GDir);
  GEvents := PathJoin2(GDir, 'events.jsonl');
  CopyFile(kFixture, GEvents);
  { 首次装载：真实全量折叠并发布 events.idx。 }
  S := LoadSession(kHome, kWorkspace, 'profile-63k');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser,
      'profile append probe'), 'bench');
    S.FlushPersist;
  finally
    S.Free;
  end;
end;

var
  IndexPath: string;
  LoadAfterAppend: Double;
  LoadFresh: array[0..8] of Double;
  LoadWith: array[0..kSamples - 1] of Double;
  LoadNoIdx: array[0..kSamples - 1] of Double;
  IdxRead: array[0..kSamples - 1] of Double;
  IdxDecode: array[0..kSamples - 1] of Double;
  IdxStore: array[0..kSamples - 1] of Double;
  I: Integer;
  T0: TInstant;
  S: TSession;
  Idx: TReplayIndex;
  Ext: Boolean;
  Raw: TBytes;
  EventsSize: Int64;
  IdxSize: Int64;
begin
  PrepareSession;
  IndexPath := ReplayIndexPath(GDir);
  EventsSize := FileSize(GEvents);
  IdxSize := FileSize(IndexPath);
  WriteLn('fixture events_bytes=', EventsSize, ' idx_bytes=', IdxSize,
    ' ratio_pct=', (100.0 * IdxSize / EventsSize):0:2);

  { 追加后索引落后一条：首开会扩展并全量重写 events.idx（在计时窗内）。 }
  T0 := TInstant.Now;
  S := LoadSession(kHome, kWorkspace, 'profile-63k');
  LoadAfterAppend := MsSince(T0);
  S.Free;
  WriteLn('load_after_append_ms=', LoadAfterAppend:0:3);

  for I := 0 to kSamples - 1 do
  begin
    T0 := TInstant.Now;
    S := LoadSession(kHome, kWorkspace, 'profile-63k');
    LoadWith[I] := MsSince(T0);
    S.Free;

    T0 := TInstant.Now;
    Raw := ReadFile(IndexPath);
    IdxRead[I] := MsSince(T0);
    Raw := nil;

    T0 := TInstant.Now;
    ReplayIndexLoadTailFile(IndexPath, GEvents, 2000, Idx, Ext);
    IdxDecode[I] := MsSince(T0);

    T0 := TInstant.Now;
    ReplayIndexStore(IndexPath, GEvents, Idx);
    IdxStore[I] := MsSince(T0);
  end;

  { 复刻 bench 的每样本形状：新会话目录 + 夹具复制 + 真实追加，再测一次
    LoadSession（索引由 prep 追平；每样本目录都是新的）。 }
  for I := 0 to 8 do
  begin
    PrepareSession;
    Idx := Default(TReplayIndex);
    Ext := False;
    ReplayIndexLoadTailFile(IndexPath, GEvents, 2000, Idx, Ext);
    WriteLn('fresh', I, ' ext=', Ext, ' idx_count=', Idx.Count,
      ' base=', Idx.RecordsBase, ' tail_recs=', System.Length(Idx.Records),
      ' idx_size=', Idx.EventFileSize, ' events=', FileSize(GEvents));
    T0 := TInstant.Now;
    S := LoadSession(kHome, kWorkspace, 'profile-63k');
    LoadFresh[I] := MsSince(T0);
    S.Free;
  end;
  PrintSeries('load_fresh_append_reopen', LoadFresh);

  { 无索引全量路径：每轮先删旁车，确保测到真正的全量重建。 }
  for I := 0 to 2 do
  begin
    if Exists(IndexPath) then
      Remove(IndexPath);
    T0 := TInstant.Now;
    S := LoadSession(kHome, kWorkspace, 'profile-63k');
    LoadNoIdx[I] := MsSince(T0);
    S.Free;
  end;

  PrintSeries('load_with_index', LoadWith);
  PrintSeries('load_full_no_index', LoadNoIdx);
  PrintSeries('read_events_idx', IdxRead);
  PrintSeries('replay_index_decode', IdxDecode);
  PrintSeries('replay_index_store', IdxStore);
  WriteLn('RESULT load_after_append_ms=', LoadAfterAppend:0:3,
    ' load_with_index_median_ms=', MedianOf(LoadWith):0:3,
    ' idx_read_median_ms=', MedianOf(IdxRead):0:3,
    ' idx_decode_median_ms=', MedianOf(IdxDecode):0:3,
    ' idx_store_median_ms=', MedianOf(IdxStore):0:3);
  RemoveAll(kHome);
end.
