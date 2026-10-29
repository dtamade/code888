program test_diag_profile;

{**
 * G-34 内建剖面单测（T-17）：开关零成本 / 记录-直方图 / 快照 / 落盘 / 复位。
 * 环境开关自设自清（platform.env），不复位会污染同进程其他
 * DiagSnapshot 形态断言——所有开关测试末尾 UnsetProfileEnv 收敛。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.platform.env,
  nextpas.core.fs,
  code888.diag.profile,
  code888.server.diag;

var
  GOut: string;

procedure SetProfileEnv(const APath: string);
begin
  CheckEqual(0, platform_env_set('CODE888_SPAN_PROFILE_OUT',
    PAnsiChar(AnsiString(APath))), 'env set ok');
end;

procedure UnsetProfileEnv;
begin
  platform_env_unset('CODE888_SPAN_PROFILE_OUT');
  ProfileReset;
end;

{ 关闭态：零成本（记录为空转）+ 快照安静。 }
procedure TestG34OffQuiet;
var
  Snap: string;
begin
  UnsetProfileEnv;
  CheckFalse(ProfileActive, 'off: not active by default');
  CheckEqual(0, ProfileStageCount, 'off: no stages');
  ProfileRecord('t.quiet', 12345);
  CheckEqual(0, ProfileStageCount, 'off: record is a no-op');
  Snap := ProfileSnapshot;
  CheckTrue(Pos('enabled=0', Snap) > 0, 'off: snapshot says enabled=0');
end;

{ 落盘：flush 写唯一文件且内容含阶段行；关闭态返回 False。 }
procedure TestG34FlushWrites;
var
  Body: string;
begin
  GOut := TempPath('/tmp', 'g34-diag-profile-', '.txt');
  SetProfileEnv(GOut);
  ProfileReset;
  ProfileRecord('t.stage', 1000);
  ProfileRecord('t.stage', 3000);
  ProfileRecord('t.stage-b', 512);
  CheckTrue(ProfileFlush, 'flush: returns true on write');
  CheckTrue(Exists(GOut), 'flush: file created');
  Body := ReadFileTextVerbatim(GOut);
  CheckTrue(Pos('profile-stage: name=t.stage ', Body) > 0, 'flush: stage line in file');
end;

{ 开启态：两样本聚合 count/total/min/max；第二阶段独立。 }
procedure TestG34OnStats;
var
  St: TProfileStageStat;
begin
  CheckTrue(ProfileActive, 'on: active with env set');
  CheckEqual(2, ProfileStageCount, 'on: two stages registered');
  St := ProfileStageAt(0);
  CheckEqual('t.stage', St.Name, 'on: stage name');
  CheckEqual(2, St.Count, 'on: sample count');
  CheckEqual(4000, St.TotalNs, 'on: total ns');
  CheckEqual(1000, St.MinNs, 'on: min ns');
  CheckEqual(3000, St.MaxNs, 'on: max ns');
  St := ProfileStageAt(1);
  CheckEqual('t.stage-b', St.Name, 'on: second stage name');
  CheckEqual(1, St.Count, 'on: second stage count');
end;

{ 越界索引回空记录。 }
procedure TestG34StageEdges;
var
  St: TProfileStageStat;
begin
  St := ProfileStageAt(-1);
  CheckEqual('', St.Name, 'edges: negative index blank');
  CheckEqual(0, St.Count, 'edges: negative index count 0');
  St := ProfileStageAt(99);
  CheckEqual(0, St.Count, 'edges: out-of-range blank');
end;

{ 快照：头行带 out 路径 + 阶段行全形 + 两阶段各两/一桶直方图行。 }
procedure TestG34SnapshotShape;
var
  Snap, Rest: string;
  HLines, P: Integer;
begin
  Snap := ProfileSnapshot;
  CheckTrue(Pos('profile: enabled=1 out=' + GOut + ' stages=', Snap) > 0,
    'snapshot: header echoes out path');
  CheckTrue(Pos('profile-stage: name=t.stage count=2 total_ns=4000 min_ns=1000 max_ns=3000', Snap) > 0,
    'snapshot: stage line full shape');
  { t.stage 两样本落两桶；t.stage-b 一桶。 }
  Rest := Snap;
  HLines := 0;
  while True do
  begin
    P := Pos('profile-hist: name=t.stage ', Rest);
    if P = 0 then
      Break;
    Inc(HLines);
    Rest := Copy(Rest, P + 26, Length(Rest) - P - 26);
  end;
  CheckEqual(2, HLines, 'snapshot: two histogram lines for t.stage');
  HLines := 0;
  Rest := Snap;
  while True do
  begin
    P := Pos('profile-hist: name=t.stage-b ', Rest);
    if P = 0 then
      Break;
    Inc(HLines);
    Rest := Copy(Rest, P + 28, Length(Rest) - P - 28);
  end;
  CheckEqual(1, HLines, 'snapshot: one histogram line for t.stage-b');
end;

{ 复位 + 关闭态收敛：清表回安静，保证后续套件 DiagSnapshot 形态纯净。 }
procedure TestG34ResetQuiet;
var
  Snap: string;
begin
  UnsetProfileEnv;
  CheckFalse(ProfileActive, 'reset: active off');
  CheckEqual(0, ProfileStageCount, 'reset: stages cleared');
  Snap := ProfileSnapshot;
  CheckTrue(Pos('enabled=0', Snap) > 0, 'reset: snapshot quiet');
end;

{ Diag 挂接：关闭态输出逐字不变；开启态追加分阶段聚合（G-34：现成诊断面收编，
  不开第二套输出面）。 }
procedure TestG34DiagHook;
var
  Base, After: string;
begin
  UnsetProfileEnv;
  Base := DiagSnapshot;
  CheckTrue(Pos('profile:', Base) = 0, 'diag: legacy output stays profile-free when off');
  SetProfileEnv(GOut);
  ProfileReset;
  ProfileRecord('t.diag-st', 2048);
  After := DiagSnapshot;
  CheckTrue(Pos('profile: enabled=1 out=' + GOut + ' stages=1', After) > 0,
    'diag: profile block appended when on');
  CheckTrue(Pos('profile-stage: name=t.diag-st count=1', After) > 0,
    'diag: stage line present');
  CheckTrue(Pos(Base, After) = 1, 'diag: legacy text is a strict prefix');
  UnsetProfileEnv;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('G-34 diag profile (T-17)');
  T.Test('G34 off zero-cost + quiet snapshot', @TestG34OffQuiet);
  T.Test('G34 flush writes unique file', @TestG34FlushWrites);
  T.Test('G34 records stage stats', @TestG34OnStats);
  T.Test('G34 stage lookup edges', @TestG34StageEdges);
  T.Test('G34 snapshot shape', @TestG34SnapshotShape);
  T.Test('G34 reset quiets process', @TestG34ResetQuiet);
  T.Test('G34 DiagSnapshot hook', @TestG34DiagHook);
  if not T.Run then
    Halt(1);
end.
