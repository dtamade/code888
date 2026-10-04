program test_plan;

{**
 * Wave 4 刀 14 plan 闭环门测（runtime 模块）。
 * run_agent mode:"plan" 只读（写工具拒、只读行、plans/ 落笔例外由 tools
 * 侧纯门覆盖）+ D35 复核通道装配（env 默认开、provider 落定绑通道）。
 * 对照 opencode plan mode（借只读义）+ codex Guardian（借设防义）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.sync,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.time,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.subagent,
  code888.runtime.steer,
  code888.hooks,
  code888.tools,
  code888.tools.base,
  code888.workspace.permission;

var
  T: TTestSuite;

{$I subagent_fake.inc}

{ 只读探针（plan 内可执行对照；与 TeamProbe 同 invoke 计数器） }
procedure RegisterReadProbe;
var
  B: IJsonBuilder;
  Cap: TToolCapabilities;
begin
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  Cap := DefaultToolCapabilities;
  Cap.IsReadOnly := True;
  CheckTrue(RegisterToolCap('PlanReadProbe', 'plan read probe',
    TOwnedJson(B.ToString), pcRead, seNone, @ToolTeamProbe, Cap),
    'register read probe');
end;

procedure TestPlanOptsDefault;
var
  O: TSubagentRunOpts;
begin
  O := DefaultSubagentRunOpts;
  CheckFalse(O.PlanMode, 'plan off by default');
end;

procedure TestPlanModeDeniesWrite;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout","mode":"plan"}', O,
      OutTxt, Ok), 'run completes');
    CheckTrue(Ok, 'ok despite deny (tool error, not cancel)');
    CheckEqual(Int64(0), Int64(ProbeExec), 'writable probe not executed');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestPlanModeControlRuns;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout"}', O, OutTxt, Ok),
      'run completes');
    CheckTrue(Ok, 'ok');
    CheckEqual(Int64(1), Int64(ProbeExec), 'probe executed without plan mode');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestPlanModeAllowsReadonly;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    RegisterReadProbe;
    H.Tools := ListToolSpecs;
    H.ProbeName := 'PlanReadProbe';
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout","mode":"plan"}', O,
      OutTxt, Ok), 'run completes');
    CheckTrue(Ok, 'ok');
    CheckEqual(Int64(1), Int64(ProbeExec), 'readonly probe executed in plan');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

procedure TestPlanModeKeyForms;var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  { 大写 mode 照收 }
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout","mode":"PLAN"}', O,
      OutTxt, Ok), 'run completes');
    CheckEqual(Int64(0), Int64(ProbeExec), 'upper PLAN denies');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
  { 未知 mode 回落非 plan }
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout","mode":"build"}', O,
      OutTxt, Ok), 'run completes');
    CheckEqual(Int64(1), Int64(ProbeExec), 'unknown mode executes');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
  { opts 直设（无 JSON 键）同样生效 }
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    O.PlanMode := True;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout"}', O, OutTxt, Ok),
      'run completes');
    CheckEqual(Int64(0), Int64(ProbeExec), 'opts plan denies');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ Wave 4 刀 15：explore 分级（tier 键）拒写行 }
procedure TestExploreTierDeniesWrite;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout","tier":"explore"}', O,
      OutTxt, Ok), 'run completes');
    CheckTrue(Ok, 'ok despite deny');
    CheckEqual(Int64(0), Int64(ProbeExec), 'writable probe not executed');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

{ Wave 4 刀 15：explore 分级只读行（mode 别名同效） }
procedure TestExploreTierAllowsReadonly;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  O: TSubagentRunOpts;
  OutTxt: string;
  Ok: Boolean;
begin
  H := MakeHost(fmToolThenText);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  try
    RegisterReadProbe;
    H.Tools := ListToolSpecs;
    H.ProbeName := 'PlanReadProbe';
    O := DefaultSubagentRunOpts;
    CheckTrue(RunSubagentOpts(H, '{"prompt":"scout","mode":"explore"}', O,
      OutTxt, Ok), 'run completes');
    CheckTrue(Ok, 'ok');
    CheckEqual(Int64(1), Int64(ProbeExec), 'readonly probe executed');
  finally
    R.Free;
    G.Free;
    ClearTools;
  end;
end;

begin
  ProbeMu := Mutex;
  T := TTestSuite.Create('code888 runtime plan (wave4 knife14)');
  T.Test('plan opts default', @TestPlanOptsDefault);
  T.Test('plan mode denies write', @TestPlanModeDeniesWrite);
  T.Test('plan mode control runs', @TestPlanModeControlRuns);
  T.Test('plan mode allows readonly', @TestPlanModeAllowsReadonly);
  T.Test('plan mode key forms', @TestPlanModeKeyForms);
  T.Test('explore tier denies write', @TestExploreTierDeniesWrite);
  T.Test('explore tier allows readonly', @TestExploreTierAllowsReadonly);

  if not T.Run then
    Halt(1);
end.
