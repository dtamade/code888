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
  Spec := MakeSpec('RunCommand', pcExec, '');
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
  Spec := MakeSpec('ls', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'Exec allowlist hit');
end;

procedure TestExecAllowlistMiss;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('rm', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'Exec allowlist miss');
  CheckTrue(Pos('tool=rm', Dec.Reason) > 0, 'reason has tool name');
  CheckTrue(Pos('class=Exec', Dec.Reason) > 0, 'reason has class');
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
  T.Test('Net allowlist hit', @TestNetAllowlistHit);
  T.Test('Net allowlist miss', @TestNetAllowlistMiss);
  T.Test('Read dotdot escape', @TestReadEscape);
  T.Test('Read absolute outside root', @TestReadAbsoluteOutsideRoot);
  T.Test('Read absolute inside root', @TestReadAbsoluteInsideRoot);
  T.Test('Read relative under root', @TestReadRelativeUnderRoot);
  T.Test('Trusted write inside root', @TestWriteTrustedInsideRoot);
  T.Test('Trusted write escape', @TestWriteTrustedEscape);
  T.Test('Meta trusted no confirm', @TestMetaTrustedNoConfirm);
  T.Test('Read no-root absolute denied', @TestReadNoRootAbsoluteDenied);
  if not T.Run then
    Halt(1);
end.
