unit code888.diag.profile;

{**
 * G-34 内建剖面：分阶段计时聚合（默认 off；`CODE888_SPAN_PROFILE_OUT` 开启）。
 *
 * 与 grok `GROK_SPAN_PROFILE_OUT` 同形：环境变量给输出路径，进程退出时写
 * 每阶段计数/累计/最小/最大 + 2^k ns 直方图。只做进程内聚合，不含跨进程、
 * 网络或 UI 越界面，不引第三方框架（本机 perf_event_paranoid=3、无 strace/
 * hyperfine 时的归因手段）。
 *
 * 零开销关闭：ProfileActive 首次读环境变量并缓存；调用点先判 ProfileActive，
 * 关闭时不取时、不加锁、不分配。开启路径以一把互斥锁保护聚合表（≤64 阶段）。
 *
 * 输出格式（纯文本；每阶段一行摘要 + 每非零桶一行直方图）：
 *   profile: enabled=1 out=<path> stages=2
 *   profile-stage: name=tui.frame.session-render count=.. total_ns=.. min_ns=..
 *                  max_ns=.. avg_ns=..
 *   profile-hist: name=tui.frame.session-render bucket_ns=4096 count=..
 *
 * 消费面：`code888.server.diag.DiagSnapshot` 在开启时追加本快照；进程退出
 * 由本单元 finalization 自动落盘（路径非空时）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  kProfileMaxStages = 64;
  kProfileBucketCount = 48;   { 2^0 .. 2^47 ns }
  kProfileEnvOut = 'CODE888_SPAN_PROFILE_OUT';

type
  TProfileStageStat = record
    Name: string;
    Count: Int64;
    TotalNs: Int64;
    MinNs: Int64;
    MaxNs: Int64;
    Buckets: array[0..kProfileBucketCount - 1] of Int64;
  end;

{ 开关（缓存环境变量；ProfileReset 后重新读取）。 }
function ProfileActive: Boolean;
function ProfileOutPath: string;
{ 单调时钟 ns（core platform.time 单源）。 }
function ProfileNowNs: Int64;
{ 记录一次阶段耗时；关闭态立即返回。 }
procedure ProfileRecord(const AStage: string; AElapsedNs: Int64);
{ 落点组合：开启态记一段耗时（AT0→now）并把基准推进到此刻；关闭态空转。
  所有单点（调用点先取 ProfileActive+ProfileNowNs）复用本过程，不出第二份。 }
procedure ProfileStageMark(const AName: string; var AT0: Int64;
  AProf: Boolean);
function ProfileStageCount: Integer;
function ProfileStageAt(AIndex: Integer): TProfileStageStat;
{ 纯文本快照（无 IO；关闭时只回 enabled=0）。 }
function ProfileSnapshot: string;
{ 写环境变量路径（'-' = stdout）；关闭或无路径返回 False。 }
function ProfileFlush: Boolean;
{ 清空聚合表 + 重新读取开关（测试/长驻重标定）。 }
procedure ProfileReset;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.os.env,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.sync.mutex,
  nextpas.core.platform.time;

var
  GActiveState: Integer = -1;   { -1=未读，0=off，1=on }
  GLock: TMutex;
  GStages: array[0..kProfileMaxStages - 1] of TProfileStageStat;
  GStageCount: Integer;

function ProfileOutPath: string;
begin
  Result := GetEnvironmentVariable(kProfileEnvOut);
end;

function ProfileActive: Boolean;
begin
  if GActiveState < 0 then
  begin
    if ProfileOutPath = '' then
      GActiveState := 0
    else
      GActiveState := 1;
  end;
  Result := GActiveState = 1;
end;

function ProfileNowNs: Int64;
begin
  Result := Int64(platform_monotonic_ns);
end;

function BucketOf(ANs: Int64): Integer;
var
  V: Int64;
  B: Integer;
begin
  if ANs <= 0 then
    Exit(0);
  V := ANs;
  B := 0;
  while (V > 1) and (B < kProfileBucketCount - 1) do
  begin
    V := V shr 1;
    Inc(B);
  end;
  Result := B;
end;

procedure ProfileRecord(const AStage: string; AElapsedNs: Int64);
var
  I, LIdx: Integer;
  LFound: Boolean;
begin
  if (AStage = '') or (AElapsedNs < 0) or (not ProfileActive) then
    Exit;
  GLock.Acquire;
  try
    LFound := False;
    LIdx := -1;
    for I := 0 to GStageCount - 1 do
      if GStages[I].Name = AStage then
      begin
        LIdx := I;
        LFound := True;
        Break;
      end;
    if not LFound then
    begin
      if GStageCount >= kProfileMaxStages then
        Exit;
      LIdx := GStageCount;
      Inc(GStageCount);
      GStages[LIdx] := Default(TProfileStageStat);
      GStages[LIdx].Name := AStage;
      GStages[LIdx].MinNs := High(Int64);
    end;
    Inc(GStages[LIdx].Count);
    Inc(GStages[LIdx].TotalNs, AElapsedNs);
    if AElapsedNs < GStages[LIdx].MinNs then
      GStages[LIdx].MinNs := AElapsedNs;
    if AElapsedNs > GStages[LIdx].MaxNs then
      GStages[LIdx].MaxNs := AElapsedNs;
    Inc(GStages[LIdx].Buckets[BucketOf(AElapsedNs)]);
  finally
    GLock.Release;
  end;
end;

procedure ProfileStageMark(const AName: string; var AT0: Int64;
  AProf: Boolean);
begin
  if not AProf then
    Exit;
  ProfileRecord(AName, ProfileNowNs - AT0);
  AT0 := ProfileNowNs;
end;

function ProfileStageCount: Integer;
begin
  GLock.Acquire;
  try
    Result := GStageCount;
  finally
    GLock.Release;
  end;
end;

function ProfileStageAt(AIndex: Integer): TProfileStageStat;
begin
  Result := Default(TProfileStageStat);
  GLock.Acquire;
  try
    if (AIndex >= 0) and (AIndex < GStageCount) then
      Result := GStages[AIndex];
  finally
    GLock.Release;
  end;
end;

function ProfileSnapshot: string;
var
  I, B: Integer;
  S: string;
  St: TProfileStageStat;
begin
  if not ProfileActive then
    Exit('profile: enabled=0');
  S := 'profile: enabled=1 out=' + ProfileOutPath + ' stages=' +
    IntToStr(ProfileStageCount) + #10;
  GLock.Acquire;
  try
    for I := 0 to GStageCount - 1 do
    begin
      St := GStages[I];
      S := S + 'profile-stage: name=' + St.Name +
        ' count=' + IntToStr(St.Count) +
        ' total_ns=' + IntToStr(St.TotalNs) +
        ' min_ns=' + IntToStr(St.MinNs) +
        ' max_ns=' + IntToStr(St.MaxNs) +
        ' avg_ns=' + IntToStr(St.TotalNs div St.Count) + #10;
      for B := 0 to kProfileBucketCount - 1 do
        if St.Buckets[B] > 0 then
          S := S + 'profile-hist: name=' + St.Name +
            ' bucket_ns=' + IntToStr(Int64(1) shl B) +
            ' count=' + IntToStr(St.Buckets[B]) + #10;
    end;
  finally
    GLock.Release;
  end;
  Result := S;
end;

function ProfileFlush: Boolean;
var
  S, LPath, LDir: string;
begin
  Result := False;
  if not ProfileActive then
    Exit;
  LPath := ProfileOutPath;
  if LPath = '' then
    Exit;
  S := ProfileSnapshot;
  if LPath = '-' then
  begin
    Write(S);
    Exit(True);
  end;
  try
    LDir := ExtractFileDir(LPath);
    if LDir <> '' then
      MkdirAll(LDir, PermDirDefault);
    WriteFileText(LPath, S);
    Result := True;
  except
    Result := False;
  end;
end;

procedure ProfileReset;
var
  I: Integer;
begin
  GLock.Acquire;
  try
    GStageCount := 0;
    for I := 0 to kProfileMaxStages - 1 do
      GStages[I] := Default(TProfileStageStat);
  finally
    GLock.Release;
  end;
  GActiveState := -1;
end;

initialization
  GLock := TMutex.Create;

finalization
  ProfileFlush;
  GLock.Free;

end.
