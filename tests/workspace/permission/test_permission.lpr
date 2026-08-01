program test_permission;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.workspace.permission;

var
  T: TTestSuite;

function MakeSpec(const AName: string; AClass: TPermissionClass;
  const AInput: string): TToolSpec;
begin
  Result := MakeToolSpec(AName, 'test', AInput, AClass, seNone);
end;

procedure TestDecidePure;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('AnyName', pcPure, '');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckTrue(Dec.Allowed, 'Pure allowed');
end;

procedure TestDecideRead;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, 'relative/path.txt');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckTrue(Dec.Allowed, 'Read allowed');
end;

procedure TestDecideWrite;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, 'x.txt');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckFalse(Dec.Allowed, 'Write not allowed by default');
end;

procedure TestDecideExec;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckFalse(Dec.Allowed, 'Exec not allowed without allowlist');
end;

procedure TestDecideNet;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckFalse(Dec.Allowed, 'Net not allowed without allowlist');
end;

procedure TestDecideMeta;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('MetaOp', pcMeta, '');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckTrue(Dec.Allowed, 'Meta allowed');
  CheckTrue(Dec.NeedConfirm, 'Meta need_confirm');
end;

procedure TestDecideUnknown;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
  BadValue: Integer;
begin
  BadValue := 99;
  Spec := MakeSpec('UnknownTool', TPermissionClass(BadValue), '');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckFalse(Dec.Allowed, 'Unknown deny');
end;

procedure TestSameClassDifferentName;
var
  Spec1, Spec2: TToolSpec;
  Dec1, Dec2: TPermissionDecision;
begin
  Spec1 := MakeSpec('FirstTool', pcRead, 'a.txt');
  Spec2 := MakeSpec('SecondTool', pcRead, 'a.txt');
  Dec1 := Decide(Spec1, DefaultPermissionContext);
  Dec2 := Decide(Spec2, DefaultPermissionContext);
  CheckEqual(Dec1.Allowed, Dec2.Allowed, 'same class same result');
end;

procedure TestExecAllowlistHit;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { D25 工具名恒为 Exec；白名单匹配命令主名，不看 name }
  Spec := MakeSpec('Exec', pcExec, 'ls -la /tmp');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Exec allowlist hit on command principal');
end;

procedure TestExecAllowlistMiss;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'rm -rf /');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'Exec allowlist miss');
  CheckTrue(Pos('tool=Exec', Dec.Reason) > 0, 'reason has tool name');
  CheckTrue(Pos('class=Exec', Dec.Reason) > 0, 'reason has class');
  CheckTrue(Pos('rm', Dec.Reason) > 0, 'reason has command');
end;

procedure TestExecPathCommandPrincipal;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '/usr/bin/git status');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Exec path base principal');
  CheckEqual(ExecCommandPrincipal('/usr/bin/git status'), 'git', 'principal helper');
end;

procedure TestExecNameNotAllowlistKey;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { 白名单含工具名但不含命令 → 仍 deny（不看 name 作键） }
  Spec := MakeSpec('ls', pcExec, 'rm');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'tool name must not be allowlist key');
end;

procedure TestExecEmptyCommand;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'empty command denied');
  CheckTrue(Pos('empty command', Dec.Reason) > 0, 'reason empty command');
end;

procedure TestExecCommandFromJson;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '{"command":"git status"}');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Exec JSON command field');
end;

procedure TestNetAllowlistHit;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := '{"url":"https://example.com/doc"}';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Net allowlist hit');
end;

procedure TestNetAllowlistSubdomain;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://api.example.com/v1';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Net subdomain allowed');
end;

procedure TestNetAllowlistMiss;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := '{"url":"https://evil.example.org/x"}';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'Net allowlist miss');
end;

procedure TestNetSubstringNotEnough;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { 查询串含 example.com 不得放行；host 是 evil.com }
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://evil.com/search?q=example.com';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'query substring must not grant Net');
end;

procedure TestNetNotexampleCom;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://notexample.com/';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'prefix-host must not match');
end;

procedure TestReadEscape;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '../../etc/passwd');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'dotdot escape denied');
end;

procedure TestReadAbsoluteOutsideRoot;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '/etc/passwd');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'absolute outside root denied');
end;

procedure TestReadAbsoluteInsideRoot;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '/work/proj/sub/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'absolute inside root allowed');
end;

procedure TestReadRelativeUnderRoot;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, 'sub/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'relative inside root allowed');
end;

procedure TestReadPrefixAttack;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '/work/proj-evil/secret');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'prefix attack denied');
end;

procedure TestReadEmptyPath;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { MakeToolSpec 空串 → 空 schema 对象；视为无 path }
  Spec := MakeSpec('ReadFile', pcRead, '');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'empty path denied');
  CheckTrue(Pos('empty path', Dec.Reason) > 0, 'reason mentions empty');

  { 显式 CallInput path 空 }
  Spec := MakeSpec('ReadFile', pcRead, '{"type":"object"}');
  Ctx.CallInput := '{"path":""}';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'JSON empty path denied');
end;

procedure TestReadPathFromCallInput;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '{"type":"object"}');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CallInput := '{"path":"sub/a.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'path from CallInput JSON');
end;

procedure TestWriteTrustedInsideRoot;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, 'sub/out.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'trusted write inside root allowed');
end;

procedure TestWriteTrustedEscape;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, '../../outside.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'trusted write escape still denied');
end;

procedure TestWriteStricterThanRead;
var
  SpecR, SpecW: TToolSpec;
  Ctx: TPermissionContext;
  DecR, DecW: TPermissionDecision;
begin
  { 同一路径、未信任：Read 可 allow，Write 必 deny }
  SpecR := MakeSpec('ReadFile', pcRead, 'a.txt');
  SpecW := MakeSpec('WriteFile', pcWrite, 'a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := False;
  DecR := Decide(SpecR, Ctx);
  DecW := Decide(SpecW, Ctx);
  CheckTrue(DecR.Allowed, 'Read ok untrusted');
  CheckFalse(DecW.Allowed, 'Write denied untrusted — stricter');
end;

procedure TestMetaTrustedNoConfirm;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('MetaOp', pcMeta, '');
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Meta allowed when trusted');
  CheckFalse(Dec.NeedConfirm, 'Meta no confirm when trusted');
end;

procedure TestReadNoRootAbsoluteDenied;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '/etc/passwd');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckFalse(Dec.Allowed, 'absolute path denied without root');
end;

procedure TestEmptyNameStillPure;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('', pcPure, '');
  Dec := Decide(Spec);
  CheckTrue(Dec.Allowed, 'empty name Pure still allowed');
end;

procedure TestHelpers;
begin
  CheckTrue(CheckPath('/work/proj', 'a.txt'), 'CheckPath relative');
  CheckFalse(CheckPath('/work/proj', ''), 'CheckPath empty');
  CheckFalse(CheckPath('/work/proj', '../../x'), 'CheckPath escape');
  CheckTrue(CheckExecAllowlist('ls', TStringArray.Create('ls', 'git')), 'CheckExec hit');
  CheckFalse(CheckExecAllowlist('rm', TStringArray.Create('ls')), 'CheckExec miss');
  CheckTrue(CheckNetAllowlist('https://api.example.com/',
    TStringArray.Create('example.com')), 'CheckNet subdomain');
  CheckFalse(CheckNetAllowlist('https://evil.com/?q=example.com',
    TStringArray.Create('example.com')), 'CheckNet no query grant');
  CheckEqual(NetHostFromInput('https://API.Example.COM/x'), 'api.example.com',
    'host lowercased');
  CheckEqual(ExecCommandPrincipal('  /bin/ls -la '), 'ls', 'exec principal trim+base');
end;

procedure TestD6ParallelHint;
begin
  CheckTrue(PermissionClassAllowsParallel(pcPure), 'Pure parallel');
  CheckTrue(PermissionClassAllowsParallel(pcRead), 'Read parallel');
  CheckFalse(PermissionClassAllowsParallel(pcWrite), 'Write serial');
  CheckFalse(PermissionClassAllowsParallel(pcExec), 'Exec serial');
  CheckFalse(PermissionClassAllowsParallel(pcNet), 'Net serial');
  CheckFalse(PermissionClassAllowsParallel(pcMeta), 'Meta serial');
end;

procedure TestDefaultDecideOverload;
var
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, 'x.txt');
  Dec := Decide(Spec);
  CheckFalse(Dec.Allowed, 'Decide(spec) uses default ctx');
end;

begin
  T := TTestSuite.Create('code888.workspace.permission');
  T.Test('Decide Pure', @TestDecidePure);
  T.Test('Decide Read', @TestDecideRead);
  T.Test('Decide Write', @TestDecideWrite);
  T.Test('Decide Exec', @TestDecideExec);
  T.Test('Decide Net', @TestDecideNet);
  T.Test('Decide Meta', @TestDecideMeta);
  T.Test('Decide Unknown', @TestDecideUnknown);
  T.Test('Same class different name', @TestSameClassDifferentName);
  T.Test('Exec allowlist hit', @TestExecAllowlistHit);
  T.Test('Exec allowlist miss', @TestExecAllowlistMiss);
  T.Test('Exec path command principal', @TestExecPathCommandPrincipal);
  T.Test('Exec name not allowlist key', @TestExecNameNotAllowlistKey);
  T.Test('Exec empty command', @TestExecEmptyCommand);
  T.Test('Exec command from JSON', @TestExecCommandFromJson);
  T.Test('Net allowlist hit', @TestNetAllowlistHit);
  T.Test('Net allowlist subdomain', @TestNetAllowlistSubdomain);
  T.Test('Net allowlist miss', @TestNetAllowlistMiss);
  T.Test('Net substring not enough', @TestNetSubstringNotEnough);
  T.Test('Net notexample.com', @TestNetNotexampleCom);
  T.Test('Read dotdot escape', @TestReadEscape);
  T.Test('Read absolute outside root', @TestReadAbsoluteOutsideRoot);
  T.Test('Read absolute inside root', @TestReadAbsoluteInsideRoot);
  T.Test('Read relative under root', @TestReadRelativeUnderRoot);
  T.Test('Read prefix attack', @TestReadPrefixAttack);
  T.Test('Read empty path', @TestReadEmptyPath);
  T.Test('Read path from CallInput', @TestReadPathFromCallInput);
  T.Test('Trusted write inside root', @TestWriteTrustedInsideRoot);
  T.Test('Trusted write escape', @TestWriteTrustedEscape);
  T.Test('Write stricter than Read', @TestWriteStricterThanRead);
  T.Test('Meta trusted no confirm', @TestMetaTrustedNoConfirm);
  T.Test('Read no-root absolute denied', @TestReadNoRootAbsoluteDenied);
  T.Test('Empty name still Pure', @TestEmptyNameStillPure);
  T.Test('Helpers CheckPath/Exec/Net', @TestHelpers);
  T.Test('D6 parallel hint', @TestD6ParallelHint);
  T.Test('Decide(spec) default overload', @TestDefaultDecideOverload);
  if not T.Run then
    Halt(1);
end.
