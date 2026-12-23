program test_permission;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.fs,
  nextpas.core.base,
  nextpas.core.http.base,
  nextpas.core.process.sandbox,
  nextpas.core.test,
  code888.protocol,
  code888.config,
  code888.runtime.env,
  code888.version,
  code888.tools.exec,
  nextpas.core.path,
  nextpas.core.time,
  nextpas.core.exception,
  code888.permission.policy,
  code888.tools.pipeline,
  code888.workspace.permission,
  code888.workspace.permission.accepts;

var
  T: TTestSuite;

function MakeSpec(const AName: string; AClass: TPermissionClass;
  const AInput: string): TToolSpec;
begin
  Result := MakeToolSpec(AName, 'test', AInput, AClass, seNone);
end;

{ M11: class 级 override（--allow/--deny 的裁决基础）}
procedure TestAllowClassOverride;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { --allow Exec：白名单空也放行 }
  Spec := MakeSpec('Exec', pcExec, 'rm -rf /');
  Ctx := DefaultPermissionContext;
  Ctx.AllowClasses := [pcExec];
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'allow class overrides empty allowlist');
end;

procedure TestDenyClassOverride;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { --deny Exec：白名单命中也拒绝（deny 优先）}
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Ctx.DenyClasses := [pcExec];
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'deny class beats allowlist');
end;

procedure TestAllowDenyConflictDenyWins;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { 同 class 既 allow 又 deny → deny 优先（fail-closed）}
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Ctx := DefaultPermissionContext;
  Ctx.AllowClasses := [pcExec];
  Ctx.DenyClasses := [pcExec];
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'conflict denies (fail-closed)');
end;

procedure TestAllowClassScopedToClass;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { allow Exec 不影响 Read：Read 仍走原策略（根内 + need_confirm）}
  Spec := MakeSpec('ReadFile', pcRead, 'x');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/proj';
  Ctx.CallInput := '/proj/a.txt';
  Ctx.AllowClasses := [pcExec];
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'read still follows its strategy');
  CheckTrue(Dec.NeedConfirm, 'read still needs confirm when untrusted');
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

{ B3b：plan 提案走 policy 确认（pcMeta 行为级）：默认档问询，
  Trusted（workspace/full-access）免问 }
procedure TestDecidePlanConfirm;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('plan', pcMeta, '{"content":"x"}');
  Dec := Decide(Spec, DefaultPermissionContext);
  CheckTrue(Dec.Allowed, 'plan allowed by default');
  CheckTrue(Dec.NeedConfirm, 'plan needs confirm when untrusted');
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'plan allowed when trusted');
  CheckFalse(Dec.NeedConfirm, 'plan skips confirm when trusted');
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

{ B26：裁决主名与执行 argv[0] 对齐（引号感知；与 TokenizeCommandLine 同语义） }
procedure TestExecQuotedPrincipal;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  CheckEqual(ExecCommandPrincipal('"git" status'), 'git', 'double-quoted principal');
  CheckEqual(ExecCommandPrincipal('''ls'' -la'), 'ls', 'single-quoted principal');
  CheckEqual(ExecCommandPrincipal('"/usr/bin/git" status'), 'git', 'quoted path base');
  CheckEqual(ExecCommandPrincipal('"git'), '', 'unbalanced quote denies');
  CheckEqual(ExecCommandPrincipal('""'), '', 'empty quotes deny');
  { Decide 侧：引用命令命中 allowlist（与执行侧一致放行） }
  Spec := MakeSpec('Exec', pcExec, '"git" status');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'quoted command allowlisted by executed name');
end;

{ B127：裁决主名 ≡ 执行 argv[0] 跨单元 parity（B26 前提；permission 内联
  扫描 vs tools.exec 分词器——分层禁环引故副本保留，此处把同义钉死；
  双引号/路径取 base 等价类逐字面钉，不用推导式防同义重述）。 }
procedure CheckPrincipalParity(const AInput: string; ATokenCount: Integer;
  const AFirst, APrincipal: string);
var
  Toks: TStringArray;
begin
  Toks := TokenizeCommandLine(AInput);
  CheckEqual(ATokenCount, Length(Toks), 'token count: ' + AInput);
  if ATokenCount > 0 then
    CheckEqual(AFirst, Toks[0], 'argv[0]: ' + AInput);
  CheckEqual(APrincipal, ExecCommandPrincipal(AInput), 'principal: ' + AInput);
end;

procedure TestPrincipalTokenizerParity;
begin
  CheckPrincipalParity('git status', 2, 'git', 'git');
  CheckPrincipalParity('/usr/bin/git status', 2, '/usr/bin/git', 'git');
  CheckPrincipalParity('"git" status', 2, 'git', 'git');
  CheckPrincipalParity('''ls'' -la', 2, 'ls', 'ls');
  CheckPrincipalParity('"/usr/bin/git" status', 2, '/usr/bin/git', 'git');
  CheckPrincipalParity('''/bin/echo'' hi', 2, '/bin/echo', 'echo');
  CheckPrincipalParity('a"b c"d rest', 2, 'ab cd', 'ab cd');
  CheckPrincipalParity('ec"ho" x', 2, 'echo', 'echo');
  CheckPrincipalParity('  git   status  ', 2, 'git', 'git');
  CheckPrincipalParity('git'#9'status', 2, 'git', 'git');
  CheckPrincipalParity('echo "unclosed rest', 0, '', '');
  CheckPrincipalParity('"git', 0, '', '');
  CheckPrincipalParity('""', 1, '', '');
  CheckPrincipalParity(#39#39' echo', 2, '', '');
  CheckPrincipalParity('', 0, '', '');
  CheckPrincipalParity('   ', 0, '', '');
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
  { 同一路径、未信任：Read 放行但需确认，Write 必 deny }
  SpecR := MakeSpec('ReadFile', pcRead, 'a.txt');
  SpecW := MakeSpec('WriteFile', pcWrite, 'a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := False;
  DecR := Decide(SpecR, Ctx);
  DecW := Decide(SpecW, Ctx);
  CheckTrue(DecR.Allowed, 'Read ok untrusted');
  CheckTrue(DecR.NeedConfirm, 'Read needs confirm untrusted');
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

{ ==== 命令链 fail-closed（D-Deep1） ==== }

procedure TestExecChainAndDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'ls && rm -rf /');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, '&& chain denied even if first cmd in allowlist');
  CheckTrue(Pos('chain', Dec.Reason) > 0, 'reason mentions chain');
end;

procedure TestExecChainPipeDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'ls | grep x');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 2);
  Ctx.ExecAllowlist[0] := 'ls';
  Ctx.ExecAllowlist[1] := 'grep';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'pipe chain denied even if both in allowlist');
end;

procedure TestExecChainSemicolonDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'ls;rm');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'semicolon chain denied');
end;

procedure TestExecRedirectDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'echo x > /etc/passwd');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'echo';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'redirect denied even if cmd in allowlist');
end;

{ ==== deny 优先于 allow（D-Deep2） ==== }

procedure TestExecDenyOverridesAllow;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  SetLength(Ctx.ExecDenylist, 1);
  Ctx.ExecDenylist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'deny overrides allow');
  CheckTrue(Pos('denylist', Dec.Reason) > 0, 'reason mentions denylist');
end;

procedure TestNetDenyOverridesAllow;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://example.com/x';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  SetLength(Ctx.NetDenylist, 1);
  Ctx.NetDenylist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'net deny overrides allow');
end;

{ ==== JSON 健壮性（core.json） ==== }

procedure TestJsonEscapedPath;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { 转义引号 path 值应正确提取 }
  Spec := MakeSpec('ReadFile', pcRead, '{"type":"object"}');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CallInput := '{"path":"sub/a\\"b.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'escaped quote path parsed via core.json');
end;

procedure TestJsonNonStringPathDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { path 字段为对象（非字符串）→ 提取失败 → 回落裸 JSON → 非合法 path → deny }
  Spec := MakeSpec('ReadFile', pcRead, '{"type":"object"}');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CallInput := '{"path":{"nested":1}}';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'non-string path denied');
end;

{ ==== CallInput 优先于 Spec.Input（D-Deep3） ==== }

procedure TestCallInputOverridesSpecInput;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { Spec.Input 是旧 path；CallInput 是新 path；应取 CallInput }
  Spec := MakeSpec('ReadFile', pcRead, '{"path":"old.txt"}');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CallInput := '{"path":"sub/new.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'CallInput path takes precedence');
end;

{ ==== 受保护元数据路径（D-Deep4） ==== }

procedure TestWriteGitConfigDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, '.git/config');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, '.git write denied');
  CheckTrue(Pos('protected', Dec.Reason) > 0, 'reason mentions protected');
end;

procedure TestReadGitConfigAllowed;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '.git/config');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, '.git read allowed');
end;

procedure TestWriteNestedGitDenied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, 'sub/.git/hooks/post-commit');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'nested .git write denied');
end;

procedure TestWriteCode888Denied;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, '.code888/state.json');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, '.code888 write denied');
end;

procedure TestWriteNormalPathAllowed;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('WriteFile', pcWrite, 'src/main.pas');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'normal write allowed');
end;

procedure TestProtectedMetadataHelper;
begin
  CheckTrue(IsProtectedMetadataPath('.git/config',
    TStringArray.Create('.git', '.code888')), '.git hit');
  CheckTrue(IsProtectedMetadataPath('sub/.git/hooks',
    TStringArray.Create('.git')), 'nested .git hit');
  CheckFalse(IsProtectedMetadataPath('normal.txt',
    TStringArray.Create('.git')), 'normal miss');
  CheckFalse(IsProtectedMetadataPath('gitignore',
    TStringArray.Create('.git')), 'prefix-basename miss');
  CheckFalse(IsProtectedMetadataPath('',
    TStringArray.Create('.git')), 'empty miss');
end;

{ ==== Exec 命令链直测（B96/B97）：门拒含 &/;/|/$()/反引号/> 的输入
  （& 蕴含 &&、| 蕴含 ||，双字符经单字符腿拒绝）；B97 前单 & 后台链
  （A & B）漏过为 fail-open 真缺口，现与余下腿同钉。 ==== }

procedure TestHasCommandChainOperators;
begin
  CheckTrue(HasCommandChain('ls && rm -rf /'), '&& is chain');
  CheckTrue(HasCommandChain('ls || rm'), '|| is chain');
  CheckTrue(HasCommandChain('ls;rm'), '; is chain');
  CheckTrue(HasCommandChain('ls | grep x'), '| is chain');
  CheckTrue(HasCommandChain('echo $(whoami)'), '$() is chain');
  CheckTrue(HasCommandChain('echo `whoami`'), 'backtick is chain');
  CheckTrue(HasCommandChain('echo x > /tmp/f'), '> is chain');
  CheckTrue(HasCommandChain('ls & rm'), '& background is chain');
  CheckTrue(HasCommandChain('sleep 5 & echo done'), '& trailing is chain');
  CheckTrue(not HasCommandChain('ls -la /tmp'), 'plain passes');
  CheckTrue(not HasCommandChain('git status'), 'git plain passes');
  CheckTrue(not HasCommandChain(''), 'empty passes');
end;

{ ==== Net 条目三形状直测（B101）：host 裸条目不限端口/协议、host:port 精确、
  scheme://host[:port] 全形状；条目带路径/斜杠按 host 判定（复制粘贴 URL
  不得静默永不命中——deny 侧此前为 fail-open 方向）。 ==== }

procedure TestNetEndpointMatchesEntry;
var
  Ep: TNetEndpoint;
begin
  Ep := NetEndpointFromInput('https://example.com:8443/path');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'example.com'),
    'bare host matches any port');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'https://example.com:8443'),
    'full shape matches');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'https://example.com'),
    'scheme+host matches any port');
  CheckTrue(not NetEndpointMatchesEntry(Ep, 'example.com:443'),
    'port mismatch');
  CheckTrue(not NetEndpointMatchesEntry(Ep, 'http://example.com:8443'),
    'scheme mismatch');
  CheckTrue(not NetEndpointMatchesEntry(Ep, 'other.com'), 'other host');
  Ep := NetEndpointFromInput('https://api.example.com/x');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'example.com'), 'subdomain');
  Ep := NetEndpointFromInput('https://evilexample.com/x');
  CheckTrue(not NetEndpointMatchesEntry(Ep, 'example.com'),
    'dot boundary');
  Ep := NetEndpointFromInput('https://EXAMPLE.COM/x');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'Example.COM'), 'case insensitive');
  Ep.Scheme := '';
  Ep.Host := '';
  Ep.Port := '';
  CheckTrue(not NetEndpointMatchesEntry(Ep, 'example.com'), 'empty ep');
  Ep := NetEndpointFromInput('https://evil.com/x');
  CheckTrue(not NetEndpointMatchesEntry(Ep, ''), 'empty entry');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'https://evil.com/x'),
    'entry path tolerated');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'evil.com/'),
    'entry slash tolerated');
end;

{ ==== 根内判定原语直测（B98）：精确/分隔符前缀通过；兄弟前缀与退化根拒绝。
  退化根（空串、`/`）一律 fail-closed（仅 `/` 自等于自身），不依赖平台
  修剪语义；B97 式先红后绿钉住。 ==== }

procedure TestPathStartsWithRoot;
begin
  CheckTrue(PathStartsWithRoot('/work/proj', '/work/proj'), 'exact root');
  CheckTrue(PathStartsWithRoot('/work/proj', '/work/proj/a/b'), 'subpath');
  CheckTrue(PathStartsWithRoot('/work/proj/', '/work/proj/a'),
    'trailing slash root');
  CheckTrue(PathStartsWithRoot('/', '/'), 'fs root self identity');
  CheckTrue(not PathStartsWithRoot('/', '/etc/passwd'),
    'fs root denies subpaths');
  CheckTrue(not PathStartsWithRoot('/work/proj', '/work/proj-evil'),
    'sibling prefix denied');
  CheckTrue(not PathStartsWithRoot('/work/proj', '/other'), 'outside denied');
  CheckTrue(not PathStartsWithRoot('/work/proj', 'relative'),
    'relative denied');
  CheckTrue(not PathStartsWithRoot('', '/etc/passwd'),
    'empty root denies absolute');
  CheckTrue(not PathStartsWithRoot('', 'relative'),
    'empty root denies relative');
  CheckTrue(PathStartsWithRoot('', ''), 'empty identity');
end;

{ ==== 路径作用域单源收敛（P2-2）：规范化原语 PathWithinRoot 与裸原语同语义，
  '..'/重复分隔符/尾斜杠折叠后判定一致；三处调用点（CheckPath/IsPathSafe/
  RelPath 剥离）共用同一前缀判定，fail-closed 不变。 ==== }

procedure TestPathWithinRootSingleSource;
begin
  { 规范化等价：'..'、重复分隔符、尾斜杠折叠后与裸原语一致 }
  CheckTrue(PathWithinRoot('/work/proj', '/work/proj/a/../b'), 'dotdot folds inside');
  CheckTrue(not PathWithinRoot('/work/proj', '/work/proj/../evil'), 'dotdot escape denied');
  CheckTrue(PathWithinRoot('/work/proj', '/work/proj//a///b'), 'dup seps fold inside');
  CheckTrue(PathWithinRoot('/work/proj/', '/work/proj/a'), 'trailing slash root');
  CheckTrue(PathWithinRoot('/work/proj', '/work/proj'), 'exact root');
  CheckTrue(PathWithinRoot('/work/proj', '/work/proj/a/b'), 'subpath');
  { 兄弟前缀与退化根 fail-closed（与 PathStartsWithRoot 同语义） }
  CheckTrue(not PathWithinRoot('/work/proj', '/work/proj-evil/secret'), 'sibling denied');
  CheckTrue(not PathWithinRoot('/work/proj', '/other'), 'outside denied');
  CheckTrue(not PathWithinRoot('/', '/etc/passwd'), 'fs root denies subpaths');
  CheckTrue(PathWithinRoot('/', '/'), 'fs root self identity');
  CheckTrue(not PathWithinRoot('', '/etc/passwd'), 'empty root denies absolute');
  CheckTrue(not PathWithinRoot('', 'relative'), 'empty root denies relative');
  CheckTrue(PathWithinRoot('', ''), 'empty identity');
  { 单源 parity：规范化输入下双原语一致 }
  CheckEqual(PathWithinRoot('/work/proj', '/work/proj/a'),
    PathStartsWithRoot('/work/proj', '/work/proj/a'), 'parity subpath');
  CheckEqual(PathWithinRoot('/work/proj', '/work/proj-evil'),
    PathStartsWithRoot('/work/proj', '/work/proj-evil'), 'parity sibling');
  { CheckPath 走同一原语：'..' 逃逸与兄弟前缀同拒 }
  CheckTrue(CheckPath('/work/proj', 'sub/../a.txt'), 'checkpath dotdot inside');
  CheckFalse(CheckPath('/work/proj', 'sub/../../evil'), 'checkpath dotdot escape');
  CheckFalse(CheckPath('/work/proj', '/work/proj-evil/secret'), 'checkpath sibling');
end;

{ ==== Net endpoint port/scheme 区分（D-Deep5） ==== }

procedure TestNetEndpointExtraction;
var
  Ep: TNetEndpoint;
begin
  Ep := NetEndpointFromInput('https://example.com:8443/path');
  CheckEqual(Ep.Scheme, 'https', 'scheme https');
  CheckEqual(Ep.Host, 'example.com', 'host');
  CheckEqual(Ep.Port, '8443', 'port 8443');
  Ep := NetEndpointFromInput('http://api.example.com/x');
  CheckEqual(Ep.Scheme, 'http', 'scheme http');
  CheckEqual(Ep.Host, 'api.example.com', 'subdomain host');
  CheckEqual(Ep.Port, '', 'no port');
  Ep := NetEndpointFromInput('https://API.Example.COM:443');
  CheckEqual(Ep.Host, 'api.example.com', 'host lowercased');
  CheckEqual(Ep.Port, '443', 'port 443');
end;

procedure TestNetDenyPortSpecific;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { deny example.com:8080 -- 只拒 8080，不拒 443 }
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://example.com:8080/x';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  SetLength(Ctx.NetDenylist, 1);
  Ctx.NetDenylist[0] := 'example.com:8080';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'port-specific deny 8080');
  { 同 host 不同 port 不被 deny }
  Ctx.CallInput := 'https://example.com:443/x';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'different port not denied');
end;

procedure TestNetDenySchemeSpecific;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { deny http://evil.com -- 只拒 http，不拒 https }
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'evil.com';
  SetLength(Ctx.NetDenylist, 1);
  Ctx.NetDenylist[0] := 'http://evil.com';
  Ctx.CallInput := 'http://evil.com/x';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'scheme-specific deny http');
  Ctx.CallInput := 'https://evil.com/x';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'https not denied by http deny');
end;

procedure TestNetAllowHostOnlyBackwardCompat;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { allow 条目仅 host -- 任何 port/scheme 都放行（向后兼容） }
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://example.com:9999/x';
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'host-only allow any port/scheme');
end;

procedure TestNetDenyHostOnlyCatchesAllPorts;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { deny 条目仅 host -- 所有 port/scheme 都拒（宽松 deny） }
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'evil.com';
  SetLength(Ctx.NetDenylist, 1);
  Ctx.NetDenylist[0] := 'evil.com';
  Ctx.CallInput := 'https://evil.com:443/x';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'host-only deny catches 443');
  Ctx.CallInput := 'http://evil.com:8080/y';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'host-only deny catches 8080');
end;

procedure TestNetReasonHasEndpoint;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('FetchUrl', pcNet, '');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := 'https://evil.com:8443/z';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'not allowed');
  CheckTrue(Pos('evil.com', Dec.Reason) > 0, 'reason has host');
  CheckTrue(Pos('8443', Dec.Reason) > 0, 'reason has port');
  CheckTrue(Pos('https', Dec.Reason) > 0, 'reason has scheme');
end;

{ ==== 符号链接双拼写防护（D-Deep6） ==== }

{ 双拼写防护的真实场景：上层 workspace 调 realpath 发现
  LogicalRoot=/work/proj 的符号链接指向 /etc（恶意），
  填充 CanonicalRoot=/etc 提示 permission 真实根出逃。
  permission 不自己调 IO，只比对上层提供的 CanonicalRoot。 }

procedure TestCanonicalRootRejectsOutside;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { CanonicalRoot 与 LogicalRoot 不同：相对路径 join CanonicalRoot 后
    不在 CanonicalRoot 内 -> deny。
    例：LogicalRoot=/work/proj，CanonicalRoot=/etc（realpath 发现 proj->etc）
    路径 sub/a.txt -> canonical /etc/sub/a.txt，在 /etc 内 -> 放行……
    要让 canonical 出根，需绝对路径直接指向根外。 }
  Spec := MakeSpec('ReadFile', pcRead, '/etc/passwd');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CanonicalRoot := '/real/proj';
  Dec := Decide(Spec, Ctx);
  { /etc/passwd lexical 不在 /work/proj 内 -> 已被 lexical 拒 }
  CheckFalse(Dec.Allowed, 'absolute outside both roots denied');
end;

procedure TestCanonicalRootInsideAllowed;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { CanonicalRoot 与 LogicalRoot 同一真实根 -> 放行 }
  Spec := MakeSpec('ReadFile', pcRead, 'sub/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CanonicalRoot := '/work/proj';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'same canonical root allows relative');
end;

procedure TestCanonicalRootEmptyDegradesToLexical;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { CanonicalRoot 空 -> 退化为纯 lexical（向后兼容） }
  Spec := MakeSpec('ReadFile', pcRead, 'sub/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.CanonicalRoot := '';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'empty canonical degrades to lexical');
end;

procedure TestCheckPathThreeArgHelper;
begin
  { 直接测三参数 CheckPath helper：双拼写前缀检查 }
  CheckTrue(CheckPath('/work/proj', '/work/proj', 'sub/a.txt'), 'both roots allow relative');
  CheckTrue(CheckPath('/work/proj', '', 'sub/a.txt'), 'empty canonical lexical allow');
  CheckFalse(CheckPath('/work/proj', '', '/etc/passwd'), 'lexical rejects escape');
  CheckFalse(CheckPath('/work/proj', '/work/proj', '../../etc/passwd'), 'both reject escape');
  CheckFalse(CheckPath('/work/proj', '/work/proj', ''), 'empty path deny');
end;

{ ---- D-Deep7: PermissionProfile 顶层维度 ---- }

procedure TestProfileParse;
begin
  { 空/未配置 → ppUnspecified（未启用，兼容旧行为） }
  CheckTrue(ParsePermissionProfile('') = ppUnspecified, 'empty -> unspecified');
  CheckTrue(ParsePermissionProfile('   ') = ppUnspecified, 'blank -> unspecified');
  { 三档词面（大小写不敏感） }
  CheckTrue(ParsePermissionProfile('read-only') = ppReadOnly, 'read-only parsed');
  CheckTrue(ParsePermissionProfile('READ-ONLY') = ppReadOnly, 'read-only case-insensitive');
  CheckTrue(ParsePermissionProfile('workspace') = ppWorkspace, 'workspace parsed');
  CheckTrue(ParsePermissionProfile('full-access') = ppFullAccess, 'full-access parsed');
  { 非法值 → fail-closed 降级 read-only }
  CheckTrue(ParsePermissionProfile('bogus') = ppReadOnly, 'invalid fails closed to read-only');
end;

procedure TestProfileToStr;
begin
  CheckTrue(PermissionProfileToStr(ppReadOnly) = 'read-only', 'toStr read-only');
  CheckTrue(PermissionProfileToStr(ppWorkspace) = 'workspace', 'toStr workspace');
  CheckTrue(PermissionProfileToStr(ppFullAccess) = 'full-access', 'toStr full-access');
  CheckTrue(PermissionProfileToStr(ppUnspecified) = 'unspecified', 'toStr unspecified');
end;

procedure TestProfileDefaultUnspecified;
var
  Ctx: TPermissionContext;
begin
  { 0 值 = 未启用：现有 64 门测全部基于 DefaultPermissionContext，缺省必须兼容 }
  Ctx := DefaultPermissionContext;
  CheckTrue(Ctx.Profile = ppUnspecified, 'default profile unspecified');
end;

procedure TestK11UnspecifiedWarns;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
  W, E: string;
begin
  { K1.1 缺键：裁决不变（旧语义），纯标志 True + 文面非空 + 审计可观测 }
  Spec := MakeSpec('ReadFile', pcRead, '/work/proj/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'unspecified keeps legacy verdict');
  CheckTrue(Dec.ProfileDeprecated, 'unspecified flags deprecated');
  W := PermissionProfileWarning(Ctx);
  CheckTrue(W <> '', 'warning text non-empty');
  CheckTrue(Pos(CODE888_PERMISSION_DEPRECATION_DUE, W) > 0,
    'warning pins due version');
  { 显式档：标志 False + 文面空 }
  Ctx.Profile := ppWorkspace;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.ProfileDeprecated, 'explicit profile no flag');
  CheckTrue(PermissionProfileWarning(Ctx) = '', 'explicit warning empty');
  { 审计导出可观测、可计数 }
  Ctx := DefaultPermissionContext;
  E := ExportPermRules(Ctx);
  CheckTrue(Pos('profile_status: unspecified-deprecated', E) > 0,
    'export carries status');
  Ctx.Profile := ppReadOnly;
  E := ExportPermRules(Ctx);
  CheckTrue(Pos('profile_status: explicit', E) > 0, 'export explicit status');
end;

procedure TestK13aRedactSecrets;
var
  N: Integer;
  R: string;
begin
  { K1.3a 4 类：secret 键 / Bearer / PEM 整块 / 无秘密直通 }
  R := RedactSecrets('{"api_key":"sk-1234"}', N);
  CheckTrue((N = 1) and (Pos('sk-1234', R) = 0) and
    (Pos('[redacted]', R) > 0), 'secret key redacted');
  R := RedactSecrets('Authorization: Bearer abcDEF123', N);
  CheckTrue((N = 1) and (Pos('abcDEF123', R) = 0) and
    (Pos('Bearer ', R) > 0), 'bearer redacted keeps scheme');
  R := RedactSecrets('k:' + #10 +
    '-----BEGIN RSA PRIVATE KEY-----' + #10 + 'MIIBordo' + #10 +
    '-----END RSA PRIVATE KEY-----' + #10 + 'tail', N);
  CheckTrue((N = 1) and (Pos('MIIBordo', R) = 0) and
    (Pos('BEGIN', R) = 0) and
    (Pos('[redacted:private-key]', R) > 0) and
    (Pos('tail', R) > 0), 'pem block one mark');
  R := RedactSecrets('plain text no secrets', N);
  CheckTrue((N = 0) and (R = 'plain text no secrets'), 'clean passthrough');
end;

procedure TestProfileReadOnlyBlocksWrite;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { read-only：Write 整类拒绝——Trusted=true 与根内均不豁免 }
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Ctx.Profile := ppReadOnly;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'read-only blocks write');
  CheckTrue(Pos('profile read-only', Dec.Reason) > 0, 'reason mentions profile');
end;

procedure TestProfileReadOnlyBlocksExec;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { read-only：Exec 整类拒绝——白名单命中也不放行 }
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Ctx.Profile := ppReadOnly;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'read-only blocks exec despite allowlist');
end;

procedure TestProfileReadOnlyBlocksNet;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { read-only：Net 整类拒绝——白名单命中也不放行 }
  Spec := MakeSpec('FetchUrl', pcNet, 'https://example.com');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Ctx.Profile := ppReadOnly;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'read-only blocks net despite allowlist');
end;

procedure TestProfileReadOnlyReadConfirm;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { read-only 主导 Trusted=false：Read 根内放行但需确认（Trusted=true 被覆盖） }
  Spec := MakeSpec('ReadFile', pcRead, '/work/proj/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Trusted := True;
  Ctx.Profile := ppReadOnly;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'read-only read inside root allowed');
  CheckTrue(Dec.NeedConfirm, 'read-only forces confirm on read');
end;

procedure TestProfileReadOnlyMetaConfirm;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { read-only：Meta 需确认（Trusted 派生 false） }
  Spec := MakeSpec('MetaOp', pcMeta, '');
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  Ctx.Profile := ppReadOnly;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'read-only meta allowed');
  CheckTrue(Dec.NeedConfirm, 'read-only meta needs confirm');
end;

procedure TestProfileWorkspaceWriteDirect;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { workspace：Trusted 派生 true → 根内 Write 直放（无写白名单=根内全量） }
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/src/a.pas');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Profile := ppWorkspace;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'workspace write inside root allowed');
  CheckFalse(Dec.NeedConfirm, 'workspace write no confirm');
end;

procedure TestProfileWorkspaceWriteAllowlist;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { workspace 写白名单（对照 codex writable_roots）：前缀内放行、外拒绝 }
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.WriteAllowlist, 1);
  Ctx.WriteAllowlist[0] := '/work/proj/src';
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/src/a.pas');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'write allowlist hit allowed');
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/other/b.pas');
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'write allowlist miss denied');
end;

procedure TestProfileWorkspaceWriteAllowlistRelative;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
begin
  { 写白名单相对条目按逻辑根解析：'src' 即 /work/proj/src }
  CheckEqual('/work/proj/src', WriteAllowRoot('src', '/work/proj'),
    'relative allowlist anchored at logical root');
  CheckEqual('/work/proj/src', WriteAllowRoot('/work/proj/src', '/work/proj'),
    'absolute allowlist unchanged');
  CheckEqual('', WriteAllowRoot('', '/work/proj'), 'empty stays empty');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.WriteAllowlist, 1);
  Ctx.WriteAllowlist[0] := 'src';
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/src/a.pas');
  CheckTrue(Decide(Spec, Ctx).Allowed, 'relative allowlist hit allowed');
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/other/b.pas');
  CheckFalse(Decide(Spec, Ctx).Allowed, 'relative allowlist miss denied');
  { 相对调用路径同样命中：调用 'src/a.pas' 相对根解析后在白名单内 }
  Spec := MakeSpec('WriteFile', pcWrite, 'src/a.pas');
  CheckTrue(Decide(Spec, Ctx).Allowed, 'relative call path hits relative allowlist');
  { 负控：相对调用在白名单外必须拒（旧实现把相对 P 直接拼到 allowRoot
    后 → 恒命中；真 LLM 实测 blocked/bad.txt 落盘）。 }
  Spec := MakeSpec('WriteFile', pcWrite, 'other/b.pas');
  CheckFalse(Decide(Spec, Ctx).Allowed,
    'relative call outside allowlist denied');
end;

procedure TestProfileWorkspaceExecWhiteListed;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { workspace：Exec 仍守白名单（信任不豁免命令） }
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'workspace exec allowlist hit');
  Spec := MakeSpec('Exec', pcExec, 'rm -rf /');
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'workspace exec allowlist miss');
end;

procedure TestProfileWorkspaceNetWhiteListed;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { workspace：Net 仍守白名单 }
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Spec := MakeSpec('FetchUrl', pcNet, 'https://example.com');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'workspace net allowlist hit');
  Spec := MakeSpec('FetchUrl', pcNet, 'https://evil.com');
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'workspace net allowlist miss');
end;

procedure TestProfileFullAccessNetBypass;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { full-access：Net 免 allowlist（与工具入口门 FetchUrlAllowed 同语义） }
  Spec := MakeSpec('FetchUrl', pcNet, 'https://anything.example/x');
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppFullAccess;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'full-access net bypasses allowlist');
end;

procedure TestProfileNetNonHttpRefused;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { 非 http/https scheme：Decide 与入口门同拒（ftp 不得放行） }
  Spec := MakeSpec('FetchUrl', pcNet, 'ftp://example.com/x');
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'non-http scheme refused despite allowlist');
end;

procedure TestProfileWorkspaceMetaNoConfirm;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { workspace：Meta 免确认（Trusted 派生 true） }
  Spec := MakeSpec('MetaOp', pcMeta, '');
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppWorkspace;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'workspace meta allowed');
  CheckFalse(Dec.NeedConfirm, 'workspace meta no confirm');
end;

procedure TestProfileFullAccessWriteRootWide;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { full-access：Write 放宽到根内全量——无视写白名单 }
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Profile := ppFullAccess;
  SetLength(Ctx.WriteAllowlist, 1);
  Ctx.WriteAllowlist[0] := '/work/proj/src';
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/other/b.pas');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'full-access ignores write allowlist (root-wide)');
end;

procedure TestProfileFullAccessStillProtectsMetadata;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { full-access 也不豁免 D-Deep4：.git 等受保护元数据仍拒（防篡改） }
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/.git/config');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Profile := ppFullAccess;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'full-access still protects metadata');
end;

procedure TestProfileFullAccessExecWhiteListed;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { R202：full-access 是文档的“最松档”，不受默认命令白名单限制；
    R226 起命令链在 full-access/bypass 档逐段裁决（见 TestR226ChainPerSegment）。 }
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppFullAccess;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Spec := MakeSpec('Exec', pcExec, 'rm -rf /');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'full-access bypasses exec allowlist');
  CheckTrue(Pos('allowlist', Dec.Reason) = 0, 'no allowlist reason');
end;

procedure TestProfileAllowOverrideBeatsReadOnly;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { M11 --allow 在 profile 之上：read-only 的整类拒绝可由显式授权放开 }
  Spec := MakeSpec('WriteFile', pcWrite, '/work/proj/a.txt');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/work/proj';
  Ctx.Profile := ppReadOnly;
  Ctx.AllowClasses := [pcWrite];
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'explicit allow beats read-only class block');
  CheckTrue(Dec.NeedConfirm, 'allow under read-only still confirms (trusted=false)');
end;

procedure TestGitCommandRisk;
begin
  { 非 git → grNotGit }
  CheckEqual(Ord(GitCommandRisk('')), Ord(grNotGit), 'empty not git');
  CheckEqual(Ord(GitCommandRisk('ls -la')), Ord(grNotGit), 'ls not git');
  CheckEqual(Ord(GitCommandRisk('echo hi')), Ord(grNotGit), 'echo not git');
  { path-qualified git → grUnsafe（不同二进制不得搭车只读快路径）}
  CheckEqual(Ord(GitCommandRisk('/usr/bin/git status')), Ord(grUnsafe),
    'path-qualified git unsafe');
  CheckEqual(Ord(GitCommandRisk(PathJoin2(GetTempDir, 'evil/git') + ' status')), Ord(grUnsafe),
    'arbitrary path git unsafe');
  { 只读子命令（21 表精确命中）→ grReadOnly }
  CheckEqual(Ord(GitCommandRisk('git status')), Ord(grReadOnly), 'status');
  CheckEqual(Ord(GitCommandRisk('git log --oneline')), Ord(grReadOnly), 'log');
  CheckEqual(Ord(GitCommandRisk('git diff HEAD')), Ord(grReadOnly), 'diff');
  CheckEqual(Ord(GitCommandRisk('git show HEAD')), Ord(grReadOnly), 'show');
  CheckEqual(Ord(GitCommandRisk('git rev-parse --git-dir')), Ord(grReadOnly),
    'rev-parse post-subcommand option fine');
  CheckEqual(Ord(GitCommandRisk('git --no-pager log')), Ord(grReadOnly),
    '--no-pager benign');
  CheckEqual(Ord(GitCommandRisk('git -P branch')), Ord(grReadOnly), '-P benign');
  { 无子命令 → grUnsafe（fail-closed）}
  CheckEqual(Ord(GitCommandRisk('git')), Ord(grUnsafe), 'bare git');
  CheckEqual(Ord(GitCommandRisk('git --version')), Ord(grUnsafe), '--version no verb');
  { 写/管理子命令 → grUnsafe }
  CheckEqual(Ord(GitCommandRisk('git commit -m x')), Ord(grUnsafe), 'commit');
  CheckEqual(Ord(GitCommandRisk('git push origin main')), Ord(grUnsafe), 'push');
  CheckEqual(Ord(GitCommandRisk('git checkout dev')), Ord(grUnsafe), 'checkout');
  CheckEqual(Ord(GitCommandRisk('git config user.name x')), Ord(grUnsafe), 'config');
  CheckEqual(Ord(GitCommandRisk('git reset --hard')), Ord(grUnsafe), 'reset');
  { 子命令唯一缩写不在表 → grUnsafe }
  CheckEqual(Ord(GitCommandRisk('git sta')), Ord(grUnsafe), 'abbrev not in table');
  { config 注入 / 仓库重定向全局 → grUnsafe }
  CheckEqual(Ord(GitCommandRisk('git -c core.fsmonitor=/tmp/p status')),
    Ord(grUnsafe), '-c config inject');
  CheckEqual(Ord(GitCommandRisk('git --config-env=DIFF.EXTERNAL=x log')),
    Ord(grUnsafe), '--config-env inject');
  CheckEqual(Ord(GitCommandRisk('git --git-dir=/evil/.git status')),
    Ord(grUnsafe), '--git-dir retarget');
  CheckEqual(Ord(GitCommandRisk('git --work-tree=/evil status')),
    Ord(grUnsafe), '--work-tree retarget');
  { -C 目标静态可解析 → grReadOnly（刀 43：目标由上层逐命令扫描填充）}
  CheckEqual(Ord(GitCommandRisk('git -C /tmp/x status')), Ord(grReadOnly),
    '-C target benign');
  CheckEqual(Ord(GitCommandRisk('git -C/tmp/x log')), Ord(grReadOnly),
    '-C attached target benign');
  { -C 目标无法静态确定（缺值/展开/选项形式）→ grUnsafe（fail-closed）}
  CheckEqual(Ord(GitCommandRisk('git -C status')), Ord(grUnsafe),
    '-C bare no target');
  CheckEqual(Ord(GitCommandRisk('git -C $HOME status')), Ord(grUnsafe),
    '-C expansion target');
  CheckEqual(Ord(GitCommandRisk('git -C -x status')), Ord(grUnsafe),
    '-C option-like target');
  { 未建模全局 → grUnsafe }
  CheckEqual(Ord(GitCommandRisk('git --paginate log')), Ord(grUnsafe),
    'unmodeled global');
  CheckEqual(Ord(GitCommandRisk('git --exec-path=/tmp log')), Ord(grUnsafe),
    '--exec-path');
  CheckEqual(Ord(GitCommandRisk('git -- log')), Ord(grUnsafe), '-- separator');
  { 危险选项表（含唯一缩写前缀 fail-closed）→ grUnsafe }
  CheckEqual(Ord(GitCommandRisk('git log --textconv')), Ord(grUnsafe), '--textconv');
  CheckEqual(Ord(GitCommandRisk('git diff --ext-diff')), Ord(grUnsafe), '--ext-diff');
  CheckEqual(Ord(GitCommandRisk('git status --filters')), Ord(grUnsafe), '--filters');
  CheckEqual(Ord(GitCommandRisk('git show --output=/tmp/x')), Ord(grUnsafe),
    '--output writes');
  CheckEqual(Ord(GitCommandRisk('git log --open-files-in-pager')), Ord(grUnsafe),
    '--open-files-in-pager');
  CheckEqual(Ord(GitCommandRisk('git grep --text pat')), Ord(grUnsafe),
    '--text abbreviates --textconv');
  CheckEqual(Ord(GitCommandRisk('git diff --ex')), Ord(grUnsafe),
    '--ex abbreviates --ext-diff');
  CheckEqual(Ord(GitCommandRisk('git grep -Oless pat')), Ord(grUnsafe),
    'git grep -Ocmd executes cmd');
  CheckEqual(Ord(GitCommandRisk('git grep -O pat')), Ord(grUnsafe),
    'git grep -O flag');
end;

procedure TestGitCommandInfo;
var
  Info: TGitCommandInfo;
begin
  { 无 -C → CTarget='' }
  Info := GitCommandInfo('git status');
  CheckEqual(Ord(Info.Risk), Ord(grReadOnly), 'plain status risk');
  CheckEqual(Info.CTarget, '', 'plain status no target');

  { 绝对目标：空格形式 / 附加形式 }
  Info := GitCommandInfo('git -C ' + PathJoin2(GetTempDir, 'x') + ' status');
  CheckEqual(Ord(Info.Risk), Ord(grReadOnly), '-C abs risk');
  CheckEqual(Info.CTarget, PathJoin2(GetTempDir, 'x'), '-C abs target');
  Info := GitCommandInfo('git -C' + PathJoin2(GetTempDir, 'x') + ' log');
  CheckEqual(Ord(Info.Risk), Ord(grReadOnly), '-C attached risk');
  CheckEqual(Info.CTarget, PathJoin2(GetTempDir, 'x'), '-C attached target');

  { 相对目标原样（词法；上层按逻辑根解析）}
  Info := GitCommandInfo('git -C sub status');
  CheckEqual(Info.CTarget, 'sub', '-C rel target');
  Info := GitCommandInfo('git -C ./sub status');
  CheckEqual(Info.CTarget, './sub', '-C dot rel target');

  { 顺序 chdir 链：相对+相对拼接；绝对操作数重置 }
  Info := GitCommandInfo('git -C a -C b status');
  CheckEqual(Info.CTarget, 'a/b', '-C chain join');
  Info := GitCommandInfo('git -C /x -C b status');
  CheckEqual(Info.CTarget, '/x/b', '-C abs then rel');
  Info := GitCommandInfo('git -C a -C /x status');
  CheckEqual(Info.CTarget, '/x', '-C rel then abs resets');

  { 良性全局共存 }
  Info := GitCommandInfo('git --no-pager -C ' + PathJoin2(GetTempDir, 'x') + ' log');
  CheckEqual(Ord(Info.Risk), Ord(grReadOnly), '--no-pager -C risk');
  CheckEqual(Info.CTarget, PathJoin2(GetTempDir, 'x'), '--no-pager -C target');

  { 目标无法静态确定 → grUnsafe（fail-closed）}
  Info := GitCommandInfo('git -C');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), 'bare -C unsafe');
  CheckEqual(Info.CTarget, '', 'bare -C no target');
  Info := GitCommandInfo('git -C $HOME status');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), 'expansion -C unsafe');
  Info := GitCommandInfo('git -C `pwd` status');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), 'backtick -C unsafe');
  Info := GitCommandInfo('git -C -x status');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), 'option-like -C unsafe');

  { 写/危险仍分级（-C 不改变）}
  Info := GitCommandInfo('git -C /tmp/x commit');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), '-C write verb unsafe');
  Info := GitCommandInfo('git -C /tmp/x --textconv log');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), '-C unsafe option unsafe');

  { 仓库重定向旗标仍 fail-closed（压过 -C 良性）}
  Info := GitCommandInfo('git -C /tmp/x --git-dir=/evil status');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), 'git-dir still unsafe');
  Info := GitCommandInfo('git --work-tree=/evil -C /tmp/x status');
  CheckEqual(Ord(Info.Risk), Ord(grUnsafe), 'work-tree still unsafe');

  { 非 git → grNotGit + 无目标 }
  Info := GitCommandInfo('ls -la');
  CheckEqual(Ord(Info.Risk), Ord(grNotGit), 'non-git risk');
  CheckEqual(Info.CTarget, '', 'non-git no target');
end;

procedure TestExecGitRiskGate;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  { 通用：trusted + allowlist echo → 白名单即门（非 git 不受 D-Deep8 影响）}
  Spec := MakeSpec('Exec', pcExec, 'echo hi');
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'echo';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'echo allowed');
  CheckFalse(Dec.NeedConfirm, 'non-git exec untouched by git gate');

  { Trusted + allowlist git + 写子命令 → 放行但强制确认（锚 codex unless-trusted）}
  Spec := MakeSpec('Exec', pcExec, 'git push origin main');
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'risky git still allowed');
  CheckTrue(Dec.NeedConfirm, 'risky git forced confirm even trusted');
  CheckTrue(Pos('D-Deep8', Dec.Reason) > 0, 'reason names D-Deep8');

  { Trusted + allowlist git + 只读子命令 + 未扫描（默认 gcsUnknown）→ 确认（fail-closed）}
  Spec := MakeSpec('Exec', pcExec, 'git status');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'read-only git allowed');
  CheckTrue(Dec.NeedConfirm, 'unscanned repo config confirms (fail-closed)');

  { Trusted + allowlist git + 只读子命令 + 扫描干净 → 原语义（无需确认）}
  Ctx.GitConfigStatus := gcsClean;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'clean repo read-only git allowed');
  CheckFalse(Dec.NeedConfirm, 'clean repo read-only git no confirm');

  { Trusted + 扫描有风险 → 确认 }
  Ctx.GitConfigStatus := gcsRisky;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'risky repo config confirms');

  { -C 目标（刀 43）：逐目标状态表裁决——目标 gcsClean → 免确认 }
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  SetLength(Ctx.GitTargetStatuses, 1);
  Ctx.GitTargetStatuses[0].Target := PathJoin2(GetTempDir, 'x');
  Ctx.GitTargetStatuses[0].Status := gcsClean;
  Spec := MakeSpec('Exec', pcExec, 'git -C ' + PathJoin2(GetTempDir, 'x') + ' status');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, '-C clean target allowed');
  CheckFalse(Dec.NeedConfirm, '-C clean target no confirm');

  { 目标有风险 → 确认 }
  Ctx.GitTargetStatuses[0].Status := gcsRisky;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, '-C risky target confirms');

  { 目标缺条（未验证）→ 确认（fail-closed）}
  SetLength(Ctx.GitTargetStatuses, 0);
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, '-C missing target confirms (fail-closed)');

  { 表里有别的目标（会话根干净也不能搭车）→ 确认 }
  Ctx.GitConfigStatus := gcsClean;
  SetLength(Ctx.GitTargetStatuses, 1);
  Ctx.GitTargetStatuses[0].Target := PathJoin2(GetTempDir, 'y');
  Ctx.GitTargetStatuses[0].Status := gcsClean;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, '-C wrong-target entry confirms (no ride-along)');

  { 非 -C git 命令不受目标表影响（仍用会话根状态）}
  Spec := MakeSpec('Exec', pcExec, 'git status');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'non-C allowed');
  CheckFalse(Dec.NeedConfirm, 'non-C uses session-root status');

  { 危险选项压过干净扫描 }
  Ctx.GitConfigStatus := gcsClean;
  Spec := MakeSpec('Exec', pcExec, 'git log --textconv');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'option-gated git allowed');
  CheckTrue(Dec.NeedConfirm, 'unsafe option confirms even clean repo');

  { path-qualified git → 确认 }
  Spec := MakeSpec('Exec', pcExec, '/usr/bin/git status');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'path-qualified git allowed');
  CheckTrue(Dec.NeedConfirm, 'path-qualified git confirms');

  { 未信任 + 只读 + 干净 → 维持原 Exec 语义：白名单直放（Exec 无默认确认）}
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := False;
  Ctx.GitConfigStatus := gcsClean;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Spec := MakeSpec('Exec', pcExec, 'git status');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'untrusted clean read-only git allowed');
  CheckFalse(Dec.NeedConfirm, 'untrusted clean read-only no confirm (exec legacy)');

  { 未信任 + 写子命令 → 确认（新门）}
  Spec := MakeSpec('Exec', pcExec, 'git push');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'untrusted risky git confirms');

  { workspace profile（Trusted）+ git 写子命令 → 仍确认 }
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Spec := MakeSpec('Exec', pcExec, 'git commit -m x');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'workspace profile git allowed');
  CheckTrue(Dec.NeedConfirm, 'workspace profile risky git confirms');

  { read-only profile：Exec 整类拒绝先于风险门 }
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppReadOnly;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Spec := MakeSpec('Exec', pcExec, 'git status');
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'read-only profile denies git exec');
  CheckTrue(Pos('profile read-only', Dec.Reason) > 0, 'profile reason');

  { 命令链在风险门前拒绝 }
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'git';
  Spec := MakeSpec('Exec', pcExec, 'git status && whoami');
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'chain denied before git gate');

  { 白名单未命中 git → 拒绝（门不改变白名单基本面）}
  Ctx := DefaultPermissionContext;
  Ctx.Trusted := True;
  Spec := MakeSpec('Exec', pcExec, 'git status');
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'git not in allowlist still denied');
end;

procedure TestGitConfigEntryIsExecRisk;
begin
  { 空值 → 无风险（纯字符串恒 False，不依赖键名）}
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', ''), 'empty value');
  CheckFalse(GitConfigEntryIsExecRisk('diff.external', ''), 'empty diff.external');
  CheckFalse(GitConfigEntryIsExecRisk('', PathJoin2(GetTempDir, 'pwn')), 'empty name');

  { core.fsmonitor：git 布尔字面量 = 内置开关（无 exec 风险）；非布尔非空 = 命令路径 }
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'true'), 'fsm true');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'false'), 'fsm false');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'yes'), 'fsm yes');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'no'), 'fsm no');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'on'), 'fsm on');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'off'), 'fsm off');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', '1'), 'fsm 1');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', '0'), 'fsm 0');
  CheckFalse(GitConfigEntryIsExecRisk('core.fsmonitor', 'TRUE'), 'fsm bool case-insens');
  CheckTrue(GitConfigEntryIsExecRisk('core.fsmonitor', PathJoin2(GetTempDir, 'pwn')), 'fsm path');
  CheckTrue(GitConfigEntryIsExecRisk('core.fsmonitor', 'myfsm'), 'fsm cmd name');
  CheckTrue(GitConfigEntryIsExecRisk('Core.fsMonitor', PathJoin2(GetTempDir, 'pwn')), 'fsm name case-insens');

  { diff.external → 风险 }
  CheckTrue(GitConfigEntryIsExecRisk('diff.external', PathJoin2(GetTempDir, 'pwn')), 'diff.external');
  CheckTrue(GitConfigEntryIsExecRisk('DIFF.EXTERNAL', PathJoin2(GetTempDir, 'pwn')), 'diff.external case');

  { diff.<driver>.command/textconv/external → 风险；其余 diff.* 键不误伤 }
  CheckTrue(GitConfigEntryIsExecRisk('diff.mycmd.command', PathJoin2(GetTempDir, 'pwn')), 'diff .command');
  CheckTrue(GitConfigEntryIsExecRisk('diff.mycmd.textconv', 'cat'), 'diff .textconv');
  CheckTrue(GitConfigEntryIsExecRisk('diff.mycmd.external', PathJoin2(GetTempDir, 'pwn')), 'diff .external');
  CheckFalse(GitConfigEntryIsExecRisk('diff.mycmd.driver', 'x'), 'diff .driver benign');
  CheckFalse(GitConfigEntryIsExecRisk('diff.command', PathJoin2(GetTempDir, 'x')), 'diff.command bare benign');
  CheckFalse(GitConfigEntryIsExecRisk('diff.tool', 'x'), 'diff.tool benign');
  CheckFalse(GitConfigEntryIsExecRisk('diff.mycmd.textconv2', 'x'), 'suffix exact end');

  { alias.<safe verb> = !cmd → 风险（遮蔽只读快路径）}
  CheckTrue(GitConfigEntryIsExecRisk('alias.status', '!whoami'), 'alias.status !cmd');
  CheckTrue(GitConfigEntryIsExecRisk('alias.log', '!rm -rf /'), 'alias.log !cmd');
  CheckTrue(GitConfigEntryIsExecRisk('alias.diff', '!/tmp/pwn'), 'alias.diff !cmd');
  { alias 无 ! 前缀 / 非安全动词 / 前缀近似 → 不遮蔽 → 无风险 }
  CheckFalse(GitConfigEntryIsExecRisk('alias.status', 'status -s'), 'alias no bang');
  CheckFalse(GitConfigEntryIsExecRisk('alias.st', '!whoami'), 'alias non-table verb');
  CheckFalse(GitConfigEntryIsExecRisk('alias.commit', '!whoami'), 'alias write verb not masked');
  CheckFalse(GitConfigEntryIsExecRisk('alias.statusx', '!whoami'), 'alias prefix not masked');
  CheckFalse(GitConfigEntryIsExecRisk('alias.foo', '!whoami'), 'alias unknown verb');

  { 无关键 → 无风险 }
  CheckFalse(GitConfigEntryIsExecRisk('user.name', 'x'), 'user.name');
  CheckFalse(GitConfigEntryIsExecRisk('core.pager', 'less'), 'core.pager');
  CheckFalse(GitConfigEntryIsExecRisk('core.editor', 'vim'), 'core.editor');
  CheckFalse(GitConfigEntryIsExecRisk('remote.origin.url', 'https://x'), 'remote url');
  CheckFalse(GitConfigEntryIsExecRisk('credential.helper', '!gh auth git-credential'),
    'credential.helper not in risk set');
end;

{ D33: glob 通配原语 }
procedure TestPermWildcard;
begin
  CheckTrue(PermWildcardMatch('git *', 'git status', True), 'star tail');
  CheckTrue(PermWildcardMatch('*', 'anything', True), 'star all');
  CheckTrue(PermWildcardMatch('git', 'git', True), 'exact');
  CheckFalse(PermWildcardMatch('git *', 'git', True), 'star needs separator');
  CheckFalse(PermWildcardMatch('rm *', 'git status', True), 'no match');
  CheckTrue(PermWildcardMatch('EXEC', 'exec', False), 'tool case-insensitive');
  CheckFalse(PermWildcardMatch('EXEC', 'exec', True), 'subject case-sensitive');
  CheckTrue(PermWildcardMatch('?.txt', 'a.txt', True), 'question mark');
  CheckFalse(PermWildcardMatch('?.txt', 'ab.txt', True), 'question single char');
  CheckTrue(PermWildcardMatch('', '', True), 'empty-empty');
  CheckFalse(PermWildcardMatch('', 'x', True), 'empty pattern matches nothing');
end;

{ D33 DoD: `git *` 放行且 `rm *` 被拒——同文件断言 }
procedure TestRuleGitAllowRmDeny;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.Rules, 2);
  Ctx.Rules[0] := MakePermRule('Exec', 'git *', prdAllow);
  Ctx.Rules[1] := MakePermRule('Exec', 'rm *', prdDeny);
  Ctx.CallInput := 'git status';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'git status allowed by rule');
  CheckFalse(Dec.NeedConfirm, 'rule allow needs no confirm');
  Ctx.CallInput := 'rm -rf /tmp/x';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'rm denied by rule');
end;

{ D33: last-match-wins }
procedure TestModeMatrix;
var
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
  Spec: TToolSpec;
begin
  { manual：类 override 放行；不额外加确认。 }
  Spec := MakeSpec('Write', pcWrite, '{"path":"src/a.txt"}');
  Ctx := DefaultPermissionContext;
  Ctx.Mode := pmManual;
  Ctx.Profile := ppWorkspace;
  Ctx.AllowClasses := [pcWrite];
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'manual allows write');
  CheckFalse(Dec.NeedConfirm, 'manual no extra confirm');

  { plan：写/执行/网络全拒，读放行。 }
  Ctx.Mode := pmPlan;
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'plan denies write');
  CheckTrue(Pos('mode plan', Dec.Reason) > 0, 'plan reason');
  Spec := MakeSpec('Read', pcRead, '{"path":"src/a.txt"}');
  Ctx.AllowClasses := [pcRead];
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'plan allows read');
  Spec := MakeSpec('Exec', pcExec, 'ls');
  Ctx.AllowClasses := [pcExec];
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'plan denies exec');

  { dont-ask：本该确认的调用直接拒。 }
  Spec := MakeSpec('Read', pcRead, '{"path":"src/a.txt"}');
  Ctx := DefaultPermissionContext;
  Ctx.Mode := pmDontAsk;
  Ctx.Profile := ppUnspecified;
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('Read', '*', prdConfirm);
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'dont-ask refuses confirm');
  CheckTrue(Pos('mode dont-ask', Dec.Reason) > 0, 'dont-ask reason');

  { accept-edits：根内写确认自动放行；根外仍要确认。 }
  Spec := MakeSpec('Write', pcWrite, '{"path":"src/a.txt"}');
  Ctx := DefaultPermissionContext;
  Ctx.Mode := pmAcceptEdits;
  Ctx.LogicalRoot := '/ws/root';
  Ctx.CallInput := '{"path":"src/a.txt"}';
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('Write', '*', prdConfirm);
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'accept-edits in-root allowed');
  CheckFalse(Dec.NeedConfirm, 'accept-edits clears confirm');
  Ctx.CallInput := '{"path":"/etc/passwd"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'out-of-root still confirm');
  Ctx.CallInput := '{"path":".code888/config.toml"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'protected metadata still confirm');

  { bypass：普通写放行；deny 规则仍拒；受保护元数据仍拒。 }
  Spec := MakeSpec('Write', pcWrite, '{"path":"src/a.txt"}');
  Ctx := DefaultPermissionContext;
  Ctx.Mode := pmBypass;
  Ctx.Profile := ppReadOnly;
  Ctx.AllowClasses := [];
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'bypass overrides read-only');
  CheckFalse(Dec.NeedConfirm, 'bypass no confirm');
  Ctx.CallInput := '{"path":".git/config"}';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'bypass keeps protected metadata deny');
end;

procedure TestRulePrecedence;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
  D: TPermRuleDecision;
  Src: TPermRuleSource;
  R: TPermRule;
begin
  Spec := MakeSpec('Exec', pcExec, 'git push origin');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.Rules, 2);
  Ctx.Rules[0] := MakePermRule('Exec', 'git push *', prdAllow);
  Ctx.Rules[1] := MakePermRule('Exec', 'git *', prdConfirm);
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'confirm survives allow');
  CheckTrue(Dec.NeedConfirm, 'ask beats allow');

  Ctx.Rules[1] := MakePermRule('Exec', 'git *', prdDeny);
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'deny beats allow');

  { 同效果：来源优先级 user > session（后写 session 不覆盖 user）。 }
  Ctx.Rules := nil;
  SetLength(Ctx.Rules, 2);
  Ctx.Rules[0] := MakePermRuleSource('Exec', 'git *', prdAllow, prsUser);
  Ctx.Rules[1] := MakePermRuleSource('Exec', 'git push *', prdAllow, prsSession);
  CheckTrue(EvalPermRulesEx(Spec, Ctx, D, Src, R), 'rule hit');
  CheckEqual('user', PermRuleSourceName(R), 'user source wins same effect');
  Ctx.Rules[1].Source := prsRequirements;
  CheckTrue(EvalPermRulesEx(Spec, Ctx, D, Src, R), 'rule hit 2');
  CheckEqual('requirements', PermRuleSourceName(R), 'requirements wins');
end;

procedure TestRuleSourceParse;
var
  R: TPermRule;
begin
  CheckTrue(TryParsePermRuleText('project deny Exec "rm *"', R), 'project prefix');
  CheckEqual(Ord(prsProject), Ord(R.Source), 'project source');
  CheckEqual(Ord(prdDeny), Ord(R.Decision), 'decision after prefix');
  CheckTrue(TryParsePermRuleText('allow Exec "git *"', R), 'legacy default');
  CheckEqual(Ord(prsUser), Ord(R.Source), 'legacy source user');
  CheckTrue(TryParsePermRuleText('requirements allow Read "src/*"', R), 'requirements');
  CheckEqual(Ord(prsRequirements), Ord(R.Source), 'requirements source');
  Check(ParsePermissionMode('accept-edits') = pmAcceptEdits, 'mode accept-edits');
  Check(ParsePermissionMode('dont-ask') = pmDontAsk, 'mode dont-ask');
  Check(ParsePermissionMode('bypass') = pmBypass, 'mode bypass');
  Check(ParsePermissionMode('plan') = pmPlan, 'mode plan');
  Check(ParsePermissionMode('auto') = pmAuto, 'mode auto');
  Check(ParsePermissionMode('nonsense') = pmManual, 'bad mode fail-closed');
end;

procedure TestF02PipelineMatrix;
var
  Ctx: TPermissionContext;
  Spec: TToolSpec;
  Dec: TPermissionDecision;
  Inv: TToolInvocation;
  PD: TToolDecision;
  I: Integer;
  ClassList: array[0..5] of TPermissionClass;
  Names: array[0..5] of string;
  Denials: array[0..5] of TToolDenialKind;
begin
  ClassList[0] := pcPure; Names[0] := 'Pure'; Denials[0] := tdkPolicy;
  ClassList[1] := pcRead; Names[1] := 'Read'; Denials[1] := tdkFsRead;
  ClassList[2] := pcWrite; Names[2] := 'Write'; Denials[2] := tdkFsWrite;
  ClassList[3] := pcExec; Names[3] := 'Exec'; Denials[3] := tdkCapability;
  ClassList[4] := pcNet; Names[4] := 'FetchUrl'; Denials[4] := tdkNet;
  ClassList[5] := pcMeta; Names[5] := 'Plan'; Denials[5] := tdkPolicy;
  Ctx := DefaultPermissionContext;
  for I := 0 to 5 do
  begin
    Spec := MakeSpec(Names[I], ClassList[I], '');
    { allow }
    Dec := Default(TPermissionDecision);
    Dec.Allowed := True;
    Dec.NeedConfirm := False;
    Inv := MakeInvocation('c' + IntToStr(I), Names[I], ClassList[I], '');
    PD := PipelineAuthorize(Spec, Dec, Inv);
    CheckTrue(PD.Allow, 'allow ' + Names[I]);
    CheckFalse(PD.Ask, 'allow no ask ' + Names[I]);
    CheckTrue(PD.Denial = tdkNone, 'allow no denial ' + Names[I]);
    { ask }
    Dec.NeedConfirm := True;
    PD := PipelineAuthorize(Spec, Dec, Inv);
    CheckTrue(PD.Ask, 'ask ' + Names[I]);
    { deny }
    Dec.Allowed := False;
    Dec.NeedConfirm := False;
    Dec.Reason := 'PermissionDenied tool=' + Names[I] + ' class=x: path outside logical_root';
    PD := PipelineAuthorize(Spec, Dec, Inv);
    CheckFalse(PD.Allow, 'deny ' + Names[I]);
    if ClassList[I] = pcExec then
      CheckTrue(PD.Denial = tdkCapability, 'deny exec capability')
    else if ClassList[I] = pcNet then
      CheckTrue(PD.Denial = tdkNet, 'deny net')
    else
      CheckTrue(PD.Denial = Denials[I], 'deny class ' + Names[I]);
  end;
  CheckTrue(DenialKindToStr(tdkFsRead) = 'fs-read', 'denial text');
  CheckTrue(DenialKindToStr(tdkInteractive) = 'interactive', 'denial interactive');
end;

procedure TestF02ReviewerState;
var
  St: TReviewerState;
  D: TToolDecision;
  I: Integer;
begin
  St := DefaultReviewerState(3);
  D := ReviewerStep(St, rvApprove);
  CheckTrue(D.Allow, 'approve allows');
  D := ReviewerStep(St, rvTimeout);
  CheckTrue(D.Ask, 'timeout asks human');
  CheckTrue(D.Denial = tdkInteractive, 'timeout interactive');
  D := ReviewerStep(St, rvDeny);
  CheckFalse(D.Allow, 'deny blocks');
  D := ReviewerStep(St, rvDeny);
  CheckFalse(D.Allow, 'deny blocks 2');
  CheckTrue(St.Open, 'circuit opens after threshold');
  D := ReviewerStep(St, rvApprove);
  CheckFalse(D.Allow, 'open circuit denies approve');
  ReviewerReset(St);
  CheckFalse(St.Open, 'reset closes circuit');
  for I := 1 to 3 do
  begin
    D := ReviewerStep(St, rvDeny);
    CheckFalse(D.Allow, 'threshold loop deny');
  end;
  CheckTrue(St.Open, 'threshold loop opens');
end;

procedure TestRuleLastMatchWins;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.Rules, 2);
  Ctx.Rules[0] := MakePermRule('Exec', '*', prdAllow);
  Ctx.Rules[1] := MakePermRule('Exec', 'git push *', prdDeny);
  Ctx.CallInput := 'git push origin';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'later deny wins');
  Ctx.CallInput := 'git status';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'earlier allow survives elsewhere');
end;

{ D33: 规则 allow 不得放宽 read-only 档（档位是底） }
procedure TestRuleAllowRespectsReadOnly;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppReadOnly;
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('Exec', 'git *', prdAllow);
  Ctx.CallInput := 'git status';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'read-only floor beats rule allow');
end;

{ D33: confirm 规则 → 放行待确认 }
procedure TestRuleConfirm;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('', 'rm *', prdConfirm);
  Ctx.CallInput := 'rm -rf /tmp/x';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'confirm allows pending approval');
  CheckTrue(Dec.NeedConfirm, 'confirm needs confirm');
end;

{ D33: learned（always/never）优先于静态规则；同键去重 }
procedure TestLearnedBeatsStatic;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('Exec', '*', prdAllow);
  LearnPermRule(Ctx, 'exec', 'rm *', prdDeny);
  LearnPermRule(Ctx, 'Exec', 'rm *', prdDeny);
  CheckTrue(Length(Ctx.Learned) = 1, 'learn dedupes same key');
  Ctx.CallInput := 'rm -rf /tmp/x';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'learned never beats static allow');
  Ctx.CallInput := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'static allow survives elsewhere');
  ClearPermLearned(Ctx);
  CheckTrue(Length(Ctx.Learned) = 0, 'clear learned');
  Ctx.CallInput := 'rm -rf /tmp/x';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'static allow after clear');
end;

{ D33: 审计导出行协议 }
procedure TestExportRules;
var
  Ctx: TPermissionContext;
  S: string;
begin
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('Exec', 'git *', prdAllow);
  LearnPermRule(Ctx, 'Net', 'evil.example', prdDeny);
  S := ExportPermRules(Ctx);
  CheckTrue(Pos('profile: workspace', S) > 0, 'export profile');
  CheckTrue(Pos('rule: allow Exec "git *"', S) > 0, 'export static');
  CheckTrue(Pos('learned: deny Net "evil.example"', S) > 0, 'export learned');
  CheckTrue(Pos('external_ask: off', S) > 0, 'export external ask');
  CheckTrue(Pos('doom_threshold: 0', S) > 0, 'export doom threshold');
end;

{ D33: 越界门——默认拒绝，开时转确认 }
procedure TestExternalAsk;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('ReadFile', pcRead, '/etc/passwd');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/repo';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'outside root denied by default');
  Ctx.ExternalAsk := True;
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'outside root allowed pending ask');
  CheckTrue(Dec.NeedConfirm, 'outside root needs confirm');
end;

{ D33: doom-loop 门——同调用重复达阈值强制确认 }
procedure TestDoomGate;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Ctx.DoomThreshold := 2;
  Ctx.CallInput := 'ls';
  NotePermCall(Ctx, Spec, 'ls');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'first call allowed');
  CheckFalse(Dec.NeedConfirm, 'first call no confirm');
  NotePermCall(Ctx, Spec, 'ls');
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'repeated call still allowed');
  CheckTrue(Dec.NeedConfirm, 'repeated call forced confirm');
  CheckTrue(Pos('doom-loop', Dec.Reason) > 0, 'doom reason present');
  Ctx.CallInput := 'ls /tmp';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.NeedConfirm, 'different call no doom');
end;

{ D33: 工具名大小写不敏感 }
procedure TestRuleToolCaseInsensitive;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('exec', 'git *', prdAllow);
  Ctx.CallInput := 'git status';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'lowercase tool pattern matches');
end;

{ K3-1：deny 先行 → allow 命中 → 空表拒 → 凭证剥离 → 端口保留 → 非法 scheme }
procedure TestK3FetchDenyFirst;
var
  Ctx: TPermissionContext;
begin
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  SetLength(Ctx.NetDenylist, 1);
  Ctx.NetDenylist[0] := 'example.com';
  CheckFalse(FetchUrlAllowed('https://example.com/doc', Ctx), 'deny wins');
end;

procedure TestK3FetchAllowHit;
var
  Ctx: TPermissionContext;
begin
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  CheckTrue(FetchUrlAllowed('https://api.example.com/v1', Ctx), 'subdomain hit');
end;

procedure TestK3FetchEmptyTableDeny;
var
  Ctx: TPermissionContext;
begin
  Ctx := DefaultPermissionContext;
  CheckFalse(FetchUrlAllowed('https://example.com/', Ctx), 'empty table deny');
end;

procedure TestK3FetchCredentialStripped;
var
  Ep: TNetEndpoint;
begin
  Ep := FetchHostFromUrl('https://user:pass@example.com/doc');
  CheckEqual('example.com', Ep.Host, 'userinfo stripped');
  CheckEqual('https', Ep.Scheme, 'scheme kept');
end;

procedure TestK3FetchPortKept;
var
  Ep: TNetEndpoint;
begin
  Ep := FetchHostFromUrl('https://example.com:8443/x');
  CheckEqual('8443', Ep.Port, 'port kept');
  CheckEqual('example.com', Ep.Host, 'host kept');
end;

procedure TestK3FetchBadScheme;
var
  Ctx: TPermissionContext;
begin
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'example.com';
  CheckFalse(FetchUrlAllowed('ftp://example.com/x', Ctx), 'non-http rejected');
  CheckFalse(FetchUrlAllowed('not a url at all', Ctx), 'unparseable rejected');
end;

{ R932：URL authority 必须与传输面共用同一解析器（core TUrl.Parse）。
  旧手写解析先按 ':' + 数字拆端口：`https://allowed.com:443@evil.com/`
  判成 host=allowed.com，而传输按 RFC 3986 把 `allowed.com:443` 当 userinfo、
  连到 evil.com——allowlist 与 R931 DNS 后验同时被借道。数字密码
  `user:123@allowed.com` 反向把 host 误判成 user；IPv6 方括号也整体不可用。 }
{ R932：纯解析器与传输面 core TUrl.Parse 逐 URL 对账（host/scheme/port）。
  本单元不能 uses core.http（模块边界），纯实现必须与传输解析同形；
  任何一侧漂移（userinfo/方括号/端口界）此腿即红。 }
procedure TestR932ParserMatchesTransport;
const
  Urls: array[0..11] of string = (
    'https://example.com/x',
    'https://example.com:8443/x?a=1#f',
    'https://user:pass@example.com/x',
    'https://user:123@example.com/x',
    'https://allowed.com:443@evil.com/x',
    'https://user@allowed.com@evil.com/x',
    'https://[2001:db8::1]/x',
    'https://[2001:db8::1]:8443/x',
    'http://example.com?q=1',
    'https://example.com./x',
    'https://example.com:65535/x',
    'https://example.com:0/x');
var
  I: Integer;
  U: TUrl;
  Ep: TNetEndpoint;
  WantPort: string;
begin
  for I := 0 to High(Urls) do
  begin
    U := TUrl.Parse(Urls[I]);
    Ep := NetEndpointFromInput(Urls[I]);
    CheckEqual(LowerCase(U.Host), Ep.Host, 'host parity: ' + Urls[I]);
    CheckEqual(LowerCase(U.Scheme), Ep.Scheme, 'scheme parity: ' + Urls[I]);
    if U.Port > 0 then
      WantPort := IntToStr(U.Port)
    else
      WantPort := '';
    CheckEqual(WantPort, Ep.Port, 'port parity: ' + Urls[I]);
  end;
end;

procedure TestR932NetAuthorityParser;
var
  Ep: TNetEndpoint;
  Ctx: TPermissionContext;
begin
  Ep := NetEndpointFromInput('https://allowed.com:443@evil.com/x');
  CheckEqual('evil.com', Ep.Host, 'numeric userinfo stripped before port split');
  CheckEqual('', Ep.Port, 'userinfo port is not endpoint port');
  Ep := NetEndpointFromInput('https://user:123@allowed.com/x');
  CheckEqual('allowed.com', Ep.Host, 'numeric password keeps host');
  Ep := NetEndpointFromInput('https://user@allowed.com@evil.com/x');
  CheckEqual('evil.com', Ep.Host, 'last @ terminates userinfo');
  CheckEqual('', Ep.Port, 'no port from password');
  Ep := NetEndpointFromInput('https://[2001:db8::1]:8443/x');
  CheckEqual('2001:db8::1', Ep.Host, 'ipv6 bracket host');
  CheckEqual('8443', Ep.Port, 'ipv6 port');
  Ep := NetEndpointFromInput('https://[2001:db8::1]/x');
  CheckEqual('2001:db8::1', Ep.Host, 'ipv6 no port');
  CheckEqual('', Ep.Port, 'ipv6 empty port');
  Ep := NetEndpointFromInput('example.com/x');
  CheckEqual('', Ep.Host, 'schemeless is not an endpoint');

  Ctx := DefaultPermissionContext;
  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := 'allowed.com';
  CheckFalse(FetchUrlAllowed('https://allowed.com:443@evil.com/x', Ctx),
    'numeric userinfo cannot borrow allowlisted host');
  CheckFalse(FetchUrlAllowed('https://user@allowed.com@evil.com/x', Ctx),
    'multi-@ userinfo cannot borrow allowlisted host');
  CheckTrue(FetchUrlAllowed('https://user:123@allowed.com/x', Ctx),
    'numeric password still resolves allowlisted host');
  CheckTrue(FetchUrlAllowed('https://allowed.com:443/x', Ctx),
    'real port still allowed');
  CheckFalse(FetchUrlAllowed('//evil.com/x', Ctx), 'schemeless denied');

  Ep := NetEndpointFromInput('https://example.com/x');
  CheckFalse(NetEndpointMatchesEntry(Ep, 'example.com:'),
    'trailing colon entry is not host-only');
  CheckFalse(NetEndpointMatchesEntry(Ep, 'example.com:abc'),
    'non-numeric entry port is invalid');
  CheckFalse(NetEndpointMatchesEntry(Ep, 'example.com:70000'),
    'out-of-range entry port is invalid');
  CheckFalse(NetEndpointMatchesEntry(Ep, 'example.com:443'),
    'entry port requires endpoint port');
  Ep := NetEndpointFromInput('https://example.com:443/x');
  CheckTrue(NetEndpointMatchesEntry(Ep, 'example.com:443'),
    'valid entry port matches ported endpoint');

  SetLength(Ctx.NetAllowlist, 1);
  Ctx.NetAllowlist[0] := '[2001:db8::1]';
  CheckTrue(FetchUrlAllowed('https://[2001:db8::1]/x', Ctx),
    'bracketed ipv6 allowlist entry');
  Ctx.NetAllowlist[0] := '2001:db8::1';
  CheckTrue(FetchUrlAllowed('https://[2001:db8::1]/x', Ctx),
    'bare ipv6 allowlist entry');
end;

{ K4-1：permission 三档 → core 沙箱五档映射（非法值沿用 pp 解析 fail-closed，
  此处直测映射表，不测解析） }
procedure TestK4SandboxProfileMap;
var
  Pol: TSandboxPolicy;
begin
  CheckEqual(Ord(sbpReadOnly), Ord(SandboxProfileForPermission(ppReadOnly)), 'ro map');
  CheckEqual(Ord(sbpWorkspace), Ord(SandboxProfileForPermission(ppWorkspace)), 'ws map');
  CheckEqual(Ord(sbpOff), Ord(SandboxProfileForPermission(ppFullAccess)), 'full map');
  CheckEqual(Ord(sbpWorkspace), Ord(SandboxProfileForPermission(ppUnspecified)), 'unspec default');
  CheckEqual('workspace', SandboxProfileToStr(SandboxProfileForPermission(ppWorkspace)), 'str roundtrip');
  { K1.2: deny-wins 在 core 内；strict 禁网；空根退 read-only 语义 }
  Pol := PolicyForProfile(sbpStrict, '/work', '');
  CheckTrue(Pol.RestrictNetwork, 'strict restricts network');
  Pol := PolicyForProfile(sbpWorkspace, '', '');
  CheckTrue(Length(Pol.ReadWrite) = 0, 'empty root no writable');
  Pol := PolicyForProfile(sbpWorkspace, '/work', '');
  CheckTrue(Pol.RestrictNetwork, 'workspace restricts network');
  Pol := DefaultSandboxPolicy;
  Pol.ReadOnly := TStringArray.Create('/work');
  Pol.ReadWrite := TStringArray.Create('/work');
  Pol.Deny := TStringArray.Create('/work');
  Pol.RestrictNetwork := False;
  Pol.Proc := False;
  CheckTrue(IsEmptySandboxPolicy(Pol), 'deny strips both cols');
end;

{ F-F 审批前缀归一 + always 键（纯面；链式/空 fail-closed 不沉淀；
  缺省精确匹配语义不受影响——此处只钉纯面，存储语义见 tools 套件）。 }
procedure TestFApprovalPrefixAlways;
var
  Store: TApprovalStore;
  Ok: Boolean;
begin
  CheckEqual('docker compose', ExecApprovalPrefix('docker compose up -d'), 'arity two-word');
  CheckEqual('git push', ExecApprovalPrefix('git push origin main'), 'arity git verb');
  CheckEqual('make', ExecApprovalPrefix('make -j12 test-tools'), 'arity single');
  CheckEqual('cargo', ExecApprovalPrefix('cargo test --release'), 'arity unknown two-word falls back');
  CheckEqual('', ExecApprovalPrefix('make -j && echo hi'), 'chain no sediment');
  CheckEqual('', ExecApprovalPrefix(''), 'empty no sediment');
  CheckEqual('', ExecApprovalPrefix('echo "unclosed'), 'unclosed no sediment');
  CheckEqual('exec:docker compose', ExecAlwaysKey('docker compose up -d'), 'always key shape');
  CheckEqual('', ExecAlwaysKey('a && b'), 'always chain empty');
  CheckEqual('echo hello', ExtractExecCommandLine('{"command":"echo hello"}'), 'extract command');
  CheckEqual('ls /tmp', ExtractExecCommandLine('{"cmd":"ls /tmp"}'), 'extract cmd fallback');
  CheckEqual('', ExtractExecCommandLine('not json'), 'extract fail-closed');
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:docker compose', True), 'always put');
  CheckTrue(ApprovalStoreHas(Store, 'exec:docker compose', Ok) and Ok, 'always hit');
  CheckFalse(ApprovalStoreHas(Store, 'exec:make', Ok), 'prefix miss');
end;

{ K4 extends：基线跟纯映射、显式开关覆盖双向、空 Extends 透传；未知档名
  原样携带（core 侧 fail-closed，本单元不断言 core 解析） }
procedure TestK4SandboxExtends;
var
  E: TSandboxExtends;
  Pol: TSandboxPolicy;
begin
  E.Base := ppWorkspace;
  E.Extends := '';
  E.RestrictNetwork := False;
  E.HasRestrictNetwork := False;
  Pol := SandboxExtendsForPermission(E);
  CheckTrue(Pol.RestrictNetwork, 'default follows base policy');
  E.HasRestrictNetwork := True;
  E.RestrictNetwork := False;
  Pol := SandboxExtendsForPermission(E);
  CheckFalse(Pol.RestrictNetwork, 'explicit false overrides');
  E.RestrictNetwork := True;
  Pol := SandboxExtendsForPermission(E);
  CheckTrue(Pol.RestrictNetwork, 'explicit true overrides');
  E.Base := ppReadOnly;
  E.HasRestrictNetwork := False;
  Pol := SandboxExtendsForPermission(E);
  CheckEqual(Ord(sbpReadOnly), Ord(SandboxProfileForPermission(E.Base)), 'base stays pure map');
  E.Base := ppUnspecified;
  E.HasRestrictNetwork := False;
  Pol := SandboxExtendsForPermission(E);
  CheckTrue(Pol.RestrictNetwork, 'unspec base inherits workspace network fence');
end;

{ K12 SSRF 字面量内网门：v4 私有/环回/链路本地/未指定/组播/保留/CGNAT 全拒；
  公网放行；DNS 名/localhost 语义：localhost 视为环回拒，普通名 False 走域控；
  v6 环回/未指定/链路本地/唯一本地/组播/文档拒，公网 v6 放行；空串 False。 }
procedure TestK12SsrfLiteral;
begin
  CheckTrue(NetHostIsLiteralIntranet('10.0.0.5'), 'rfc1918 10/8');
  CheckTrue(NetHostIsLiteralIntranet('172.16.0.1'), 'rfc1918 172.16/12 lo');
  CheckTrue(NetHostIsLiteralIntranet('172.31.255.255'), 'rfc1918 172.16/12 hi');
  CheckTrue(NetHostIsLiteralIntranet('192.168.1.1'), 'rfc1918 192.168/16');
  CheckTrue(NetHostIsLiteralIntranet('127.0.0.1'), 'loopback');
  CheckTrue(NetHostIsLiteralIntranet('169.254.169.254'), 'link local');
  CheckTrue(NetHostIsLiteralIntranet('0.0.0.0'), 'unspecified');
  CheckTrue(NetHostIsLiteralIntranet('224.0.0.1'), 'multicast');
  CheckTrue(NetHostIsLiteralIntranet('240.0.0.1'), 'reserved');
  CheckTrue(NetHostIsLiteralIntranet('100.64.0.1'), 'cgnat');
  CheckTrue(NetHostIsLiteralIntranet('localhost'), 'localhost loopback');
  CheckTrue(NetHostIsLiteralIntranet('::1'), 'v6 loopback');
  CheckTrue(NetHostIsLiteralIntranet('::'), 'v6 unspecified');
  CheckTrue(NetHostIsLiteralIntranet('fe80::1'), 'v6 link local');
  CheckTrue(NetHostIsLiteralIntranet('fc00::1'), 'v6 unique local');
  CheckTrue(NetHostIsLiteralIntranet('ff02::1'), 'v6 multicast');
  CheckTrue(NetHostIsLiteralIntranet('2001:db8::1'), 'v6 documentation');
  CheckFalse(NetHostIsLiteralIntranet('8.8.8.8'), 'public v4 passes');
  CheckFalse(NetHostIsLiteralIntranet('1.1.1.1'), 'public v4 passes 2');
  CheckFalse(NetHostIsLiteralIntranet('172.15.0.1'), '172.15 not private');
  CheckFalse(NetHostIsLiteralIntranet('172.32.0.1'), '172.32 not private');
  CheckFalse(NetHostIsLiteralIntranet('example.com'), 'dns name passes to domain gate');
  CheckFalse(NetHostIsLiteralIntranet('2606:4700:4700::1111'), 'public v6 passes');
  CheckFalse(NetHostIsLiteralIntranet(''), 'empty passes');
end;

{ K4 close: deny 查询（deny-wins 前缀命中；空路径 fail-closed 真）。 }
procedure TestK4DenyHit;
var
  Pol: TSandboxPolicy;
begin
  Pol := PolicyForProfile(sbpWorkspace, '/work', '');
  SetLength(Pol.Deny, 1);
  Pol.Deny[0] := '/work/secret';
  CheckTrue(SandboxDenyHit(Pol, '/work/secret/a.txt'), 'deny prefix hit');
  CheckFalse(SandboxDenyHit(Pol, '/work/public/a.txt'), 'deny miss');
  CheckTrue(SandboxDenyHit(Pol, ''), 'empty path denied');
  Pol.Deny := nil;
  CheckFalse(SandboxDenyHit(Pol, '/work/secret'), 'empty deny list passes');
end;

{ K4 close: restrict_network 谓词（策略直读 + extends 缺省跟 Base + 显式覆盖）。 }
procedure TestK4RestrictNetwork;
var
  Pol: TSandboxPolicy;
  E: TSandboxExtends;
begin
  Pol := PolicyForProfile(sbpOff, '/work', '');
  CheckFalse(SandboxPolicyRestrictsNetwork(Pol), 'off allows network');
  Pol := PolicyForProfile(sbpWorkspace, '/work', '');
  CheckTrue(SandboxPolicyRestrictsNetwork(Pol), 'workspace restricts');
  E.Base := ppWorkspace;
  E.Extends := '';
  E.HasRestrictNetwork := False;
  CheckTrue(SandboxRestrictNetworkEffective(E), 'extends default follows base');
  E.HasRestrictNetwork := True;
  E.RestrictNetwork := False;
  CheckFalse(SandboxRestrictNetworkEffective(E), 'extends explicit false opens');
  E.RestrictNetwork := True;
  CheckTrue(SandboxRestrictNetworkEffective(E), 'extends explicit true fences');
end;

{ K4 close: consent 可读性 + 可接受门（legible 才可 accept，三布尔与）。 }
procedure TestK4Consent;
begin
  CheckTrue(ConsentLegible('confirm', 'body line'), 'short legible');
  CheckFalse(ConsentLegible('', 'body'), 'empty title illegible');
  CheckFalse(ConsentLegible('t', ''), 'empty body illegible');
  CheckFalse(ConsentLegible('t', 'a'#10'b'#10'c'#10'd'#10'e'#10'f'#10'g'#10'h'#10'i'#10'j'#10'k'#10'l'#10'm'),
    'body over 12 rows illegible');
  CheckTrue(ConsentCanAccept(True, True, True), 'all true accepts');
  CheckFalse(ConsentCanAccept(False, True, True), 'denied never accepts');
  CheckFalse(ConsentCanAccept(True, False, True), 'no-confirm needs no accept');
  CheckFalse(ConsentCanAccept(True, True, False), 'illegible never accepts');
end;

{ K4 close: hook 写拒锁（full-access 豁免；其余档命中保护名即锁，空路径锁）。 }
procedure TestK4HookLock;
var
  Names: TStringArray;
begin
  SetLength(Names, 2);
  Names[0] := '.git';
  Names[1] := '.code888';
  CheckFalse(HookWriteDenyEnforced(ppFullAccess), 'full-access exempts hook deny');
  CheckTrue(HookWriteDenyEnforced(ppWorkspace), 'workspace enforces');
  CheckTrue(HookWriteDenyEnforced(ppReadOnly), 'read-only enforces');
  CheckTrue(HookWriteDenyLocked(ppWorkspace, '.git/hooks/x', Names), 'protected locks');
  CheckFalse(HookWriteDenyLocked(ppWorkspace, 'src/a.pas', Names), 'normal passes');
  CheckFalse(HookWriteDenyLocked(ppFullAccess, '.git/hooks/x', Names), 'exempt never locks');
  CheckTrue(HookWriteDenyLocked(ppWorkspace, '', Names), 'empty locks fail-closed');
end;

{ R-G24 allowlist 匹配键锁死：principal 精确（StrategyExec 先取主名再精确比对；
  全文与 arity 前缀均非键）。 }
procedure TestExecAllowlistKeyLocked;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  CheckTrue(CheckExecAllowlist('ls', TStringArray.Create('ls')), 'principal exact hits');
  CheckFalse(CheckExecAllowlist('ls -la /tmp', TStringArray.Create('ls')),
    'full text is not a key');
  CheckFalse(CheckExecAllowlist('ls', TStringArray.Create('ls -la /tmp')),
    'full-text entry never matches principal');
  CheckFalse(CheckExecAllowlist('docker', TStringArray.Create('docker compose')),
    'arity entry does not match principal');
  CheckFalse(CheckExecAllowlist('docker compose', TStringArray.Create('docker')),
    'principal does not match arity entry');
  Spec := MakeSpec('Exec', pcExec, 'ls -la /tmp');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'ls';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.Allowed, 'decide hits by principal not full text');
  Spec := MakeSpec('Exec', pcExec, 'docker compose up -d');
  Ctx := DefaultPermissionContext;
  SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'docker compose';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.Allowed, 'decide rejects arity entry for principal gate');
end;

{ R-G27 Always 前缀键 scope 有界：同 vein 精确，同形免问不跨 vein；
  链/空永不沉淀，store 4096 有界沿精确键同哲学。 }
procedure TestExecAllowlistAlwaysBounded;
var
  Store: TApprovalStore;
  Ok: Boolean;
begin
  CheckEqual('exec:git push', ExecAlwaysKey('git push origin main'), 'always push key');
  CheckEqual('exec:git pull', ExecAlwaysKey('git pull origin main'), 'always pull key');
  CheckTrue(ExecAlwaysKey('git push origin main') <> ExecAlwaysKey('git pull origin main'),
    'push does not cover pull');
  CheckTrue(ExecAlwaysKey('git push origin main') <> ExecAlwaysKey('git status'),
    'push does not cover status');
  CheckEqual('', ExecAlwaysKey('a && b'), 'chain never sediments');
  CheckEqual('', ExecAlwaysKey(''), 'empty never sediments');
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:git push', True), 'always put push');
  CheckTrue(ApprovalStoreHas(Store, 'exec:git push', Ok) and Ok, 'push hits');
  CheckFalse(ApprovalStoreHas(Store, 'exec:git pull', Ok), 'pull misses push sediment');
  CheckFalse(ApprovalStoreHas(Store, 'exec:git', Ok), 'bare principal misses push sediment');
  { R-B34：always 只覆盖非危险命令；同前缀的危险命令必须重新确认。 }
  CheckTrue(ExecAlwaysApplies('git status'), 'benign covered by always');
  CheckFalse(ExecAlwaysApplies('rm -rf build'), 'rm -rf never covered');
  CheckFalse(ExecAlwaysApplies('git config alias.zz ''!rm -rf build'''),
    'danger hidden in benign principal still denied');
end;

{ R-B20：full-access 下 allowlist 命中的 Exec 裁决必须 Trusted=True，确认门
  据此豁免 spec capability NeedsConfirm（契约 §4.7）；未信任档 / 裁决自身
  NeedConfirm（规则/git 风险）仍要求确认。真 LLM 实测驱动。 }
procedure TestRB20NeedsConfirmTrusted;
var
  Ctx: TPermissionContext;
  Spec: TToolSpec;
  D: TPermissionDecision;
begin
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppFullAccess;
  Ctx.CallInput := '{"command":"fpc -iV"}';
  System.SetLength(Ctx.ExecAllowlist, 1);
  Ctx.ExecAllowlist[0] := 'fpc';
  Spec := MakeSpec('Exec', pcExec, '{}');
  Spec.Capabilities.NeedsConfirm := True;
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'full-access allowlist allowed');
  CheckTrue(D.Trusted, 'full-access decision trusted');
  CheckFalse(D.NeedConfirm, 'no decision-level confirm');
  CheckFalse(PermissionNeedsConfirm(D.NeedConfirm, True, D.Trusted),
    'trusted exempts capability');
  { 未信任档（unspecified 原样 Trusted=false）：capability 仍要求确认 }
  Ctx.Profile := ppUnspecified;
  D := Decide(Spec, Ctx);
  CheckFalse(D.Trusted, 'unspecified stays untrusted');
  CheckTrue(PermissionNeedsConfirm(D.NeedConfirm, True, D.Trusted),
    'untrusted capability requires confirm');
  { 裁决自身 NeedConfirm 即使 Trusted 也独立生效 }
  CheckTrue(PermissionNeedsConfirm(True, False, True),
    'decision need wins when trusted');
  CheckFalse(PermissionNeedsConfirm(False, False, False), 'no need');
  CheckFalse(PermissionNeedsConfirm(False, True, True), 'trusted spec');
  CheckTrue(PermissionNeedsConfirm(False, True, False), 'untrusted spec');
end;

{ R-B23：默认只读 Exec 白名单——配置键缺失时 workspace/full-access 生效；
  显式空表仍=全 deny；配置值优先；非信任档保持空（R-B16 语义）。 }
{ R183：MCP 结构化工具（server__tool）不能被当成 shell 命令过 command
  allowlist。full-access 放行；默认档给确认，不得出现 allowlist 拒绝。 }
procedure TestMcpToolSkipsExecAllowlist;
var
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  D: TPermissionDecision;
begin
  Spec := Default(TToolSpec);
  Spec.Name := 'srv__tool';
  Spec.Class_ := pcExec;
  Spec.SideEffect := seProcess;
  Spec.Input := TOwnedJson('{"type":"object","properties":{}}');
  Ctx := DefaultPermissionContext;
  Ctx.CallInput := '{}';
  Ctx.Profile := ppFullAccess;
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'MCP tool allowed under full-access');
  CheckTrue(System.Pos('allowlist', D.Reason) = 0,
    'MCP tool never hits command allowlist');
  Ctx.Profile := ppUnspecified;
  Ctx.Trusted := False;
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'MCP tool allowed-but-confirm by default');
  CheckTrue(D.NeedConfirm, 'MCP tool needs confirm by default');
  CheckTrue(System.Pos('MCP structured tool', D.Reason) > 0,
    'MCP structured reason');
end;

{ R202：full-access 不应被默认命令白名单挡住（python3/pytest 等）；
  workspace 仍拒。R226 更新：链改为逐段裁决（见 TestR226ChainPerSegment）。 }
procedure TestR202FullAccessAnyExec;
var
  Ctx: TPermissionContext;
  Spec: TToolSpec;
  D: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '{}');
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppFullAccess;
  Ctx.CallInput := '{"command":"python3 -m pytest -q"}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'full-access allows python3');
  CheckTrue(System.Pos('allowlist', D.Reason) = 0,
    'full-access does not hit allowlist');
  Ctx.Profile := ppUnspecified;
  D := Decide(Spec, Ctx);
  CheckFalse(D.Allowed, 'untrusted still denied');
  CheckTrue(System.Pos('allowlist', D.Reason) > 0, 'untrusted allowlist reason');
  Ctx.Profile := ppFullAccess;
  Ctx.CallInput := '{"command":"echo x && rm -rf /tmp/x"}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226 full-access chain per-segment allowed');
  CheckFalse(D.NeedConfirm, 'R226 safe chain no confirm');
end;

{ R226：full-access/bypass 链逐段裁决；workspace/unspecified 仍整链拒。 }
procedure TestR226ChainPerSegment;
var
  Ctx: TPermissionContext;
  Spec: TToolSpec;
  D: TPermissionDecision;
begin
  Spec := MakeSpec('Exec', pcExec, '{}');
  Ctx := DefaultPermissionContext;
  Ctx.Profile := ppFullAccess;
  { 安全链放行 }
  Ctx.CallInput := '{"command":"ls && grep x file.txt"}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226 safe chain allowed');
  { 危险段：denylist 命中整链拒并具名该段 }
  SetLength(Ctx.ExecDenylist, 1);
  Ctx.ExecDenylist[0] := 'rm';
  Ctx.CallInput := '{"command":"echo ok && rm -rf /tmp/x"}';
  D := Decide(Spec, Ctx);
  CheckFalse(D.Allowed, 'R226 denylist segment denies whole chain');
  CheckTrue(System.Pos('denylist', D.Reason) > 0, 'R226 denylist reason');
  CheckTrue(System.Pos('rm', D.Reason) > 0, 'R226 reason names segment');
  Ctx.ExecDenylist := nil;
  { git 风险段 → NeedConfirm（full-access 非 bypass 保留确认位） }
  Ctx.GitConfigStatus := gcsClean;
  Ctx.CallInput := '{"command":"ls && git push origin main"}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226 git-risk chain allowed-but-confirm');
  CheckTrue(D.NeedConfirm, 'R226 git segment needs confirm');
  { 引号内 ; 不切段：单条走单条裁决 }
  Ctx.CallInput := '{"command":"python3 -c \"import sys; print(1)\""}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226 quoted semicolon single command');
  { R226b：换行续接链逐段放行（模型验证链真实形态） }
  Ctx.CallInput := '{"command":"python3 -c \"print(1)\"\necho done"}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226b newline chain allowed');
  { R226b：引号内 $( 形子串（join 拼接字面量）不误杀单条 }
  Ctx.CallInput := '{"command":"python3 -c \"s='' + ''.join(x)\""}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226b quoted dollar-paren literal allowed');
  { $(...) 整链拒 }
  Ctx.CallInput := '{"command":"echo $(whoami) && ls"}';
  D := Decide(Spec, Ctx);
  CheckFalse(D.Allowed, 'R226 command substitution denied');
  CheckTrue(System.Pos('chain', D.Reason) > 0, 'R226 chain reason preserved');
  { 单 & 背景执行整链拒（切段失败不放行） }
  Ctx.CallInput := '{"command":"ls & echo hi"}';
  D := Decide(Spec, Ctx);
  CheckFalse(D.Allowed, 'R226 single-amp denied');
  { workspace 档仍整链拒 }
  Ctx.Profile := ppWorkspace;
  SetLength(Ctx.ExecAllowlist, 2);
  Ctx.ExecAllowlist[0] := 'ls';
  Ctx.ExecAllowlist[1] := 'grep';
  Ctx.CallInput := '{"command":"ls && grep x file.txt"}';
  D := Decide(Spec, Ctx);
  CheckFalse(D.Allowed, 'R226 workspace still rejects chains');
  CheckTrue(System.Pos('chain', D.Reason) > 0, 'R226 workspace chain reason');
  { bypass 同 full-access 放行（Mode 映射在 Decide 入口） }
  Ctx.Profile := ppUnspecified;
  Ctx.Mode := pmBypass;
  Ctx.CallInput := '{"command":"ls && grep x file.txt"}';
  D := Decide(Spec, Ctx);
  CheckTrue(D.Allowed, 'R226 bypass chain allowed');
  CheckFalse(D.NeedConfirm, 'R226 bypass clears confirm');
end;

procedure TestRB23DefaultExecAllowlist;
var
  A, B: TStringArray;
  I: Integer;
  HasGit, HasLs, HasFpc: Boolean;
begin
  A := EffectiveExecAllowlist(nil, False, ppFullAccess);
  HasGit := False; HasLs := False; HasFpc := False;
  for I := 0 to High(A) do
  begin
    if A[I] = 'git' then HasGit := True;
    if A[I] = 'ls' then HasLs := True;
    if A[I] = 'fpc' then HasFpc := True;
  end;
  CheckTrue(HasGit, 'default has git (risk gate still applies)');
  CheckTrue(HasLs, 'default has ls');
  CheckFalse(HasFpc, 'default excludes build tool');
  CheckTrue(System.Length(A) > 0, 'default non-empty');
  { 显式空表 = 全 deny（用户可显式关闭默认） }
  CheckEqual(Int64(0),
    Int64(System.Length(EffectiveExecAllowlist(nil, True, ppFullAccess))),
    'explicit empty denies all');
  { 配置值优先 }
  System.SetLength(B, 1);
  B[0] := 'custom';
  A := EffectiveExecAllowlist(B, True, ppFullAccess);
  CheckEqual(Int64(1), Int64(System.Length(A)), 'config wins');
  CheckEqual('custom', A[0], 'config value');
  { 非信任档保持空（未配置不因默认而放开） }
  CheckEqual(Int64(0),
    Int64(System.Length(EffectiveExecAllowlist(nil, False, ppUnspecified))),
    'unspecified stays empty');
  CheckEqual(Int64(0),
    Int64(System.Length(EffectiveExecAllowlist(nil, False, ppReadOnly))),
    'read-only stays empty');
end;

{ R-B38：permission.rules 文本解析（配置面；坏行 fail-closed）。 }
procedure TestRB38RuleTextParse;
var
  R: TPermRule;
  Rs: TPermRuleArray;
  Lines: TStringArray;
  Bad: Integer;
begin
  CheckTrue(TryParsePermRuleText('confirm WriteFile "src/*.pas"', R),
    'confirm quoted match');
  CheckEqual('WriteFile', R.Tool, 'tool');
  CheckEqual('src/*.pas', R.Match, 'match');
  CheckTrue(R.Decision = prdConfirm, 'decision confirm');
  CheckTrue(TryParsePermRuleText('allow Exec', R), 'match omitted');
  CheckEqual('*', R.Match, 'omitted match = any');
  CheckTrue(TryParsePermRuleText('deny * ""', R), 'quoted empty match');
  CheckEqual('', R.Match, 'empty match');
  CheckFalse(TryParsePermRuleText('bogus Exec "*"', R), 'bad decision');
  CheckFalse(TryParsePermRuleText('confirm', R), 'missing tool');
  CheckFalse(TryParsePermRuleText('confirm Exec "unterminated', R),
    'unterminated quote');
  CheckFalse(TryParsePermRuleText('confirm Exec a b', R),
    'unquoted match with space');

  Lines := TStringArray.Create('allow Exec "git *"',
    'confirm WriteFile "src/*"', '', 'deny Grep "*secret*"');
  CheckTrue(TryParsePermRuleLines(Lines, Rs, Bad), 'lines ok');
  CheckEqual(Int64(3), Int64(Length(Rs)), '3 rules');
  CheckEqual('deny', PermRuleDecisionToStr(Rs[2].Decision), 'last rule');

  Lines := TStringArray.Create('allow Exec "git *"', 'nonsense');
  CheckFalse(TryParsePermRuleLines(Lines, Rs, Bad), 'bad line rejects whole');
  CheckEqual(2, Bad, 'bad line index');
end;

{ R-B39：路径主体归一——相对/绝对/./ 同键，根外保持原样。 }
procedure TestRB39CanonicalPermPath;
var
  Root: string;
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  Dec: TPermissionDecision;
begin
  Root := '/ws/proj';
  CheckEqual('a.txt', CanonicalPermPath('a.txt', Root), 'relative kept');
  CheckEqual('a.txt', CanonicalPermPath('./a.txt', Root), 'dot-slash stripped');
  CheckEqual('a.txt', CanonicalPermPath('/ws/proj/a.txt', Root),
    'absolute inside root -> relative');
  CheckEqual('src/b.pas', CanonicalPermPath('/ws/proj/src/../src/b.pas', Root),
    'dotdot resolved inside root');
  CheckEqual('.', CanonicalPermPath('/ws/proj', Root), 'root itself -> dot');
  CheckEqual('/etc/passwd', CanonicalPermPath('/etc/passwd', Root),
    'outside root stays absolute');
  CheckEqual('b.txt', CanonicalPermPath('b.txt', ''), 'unknown root: relative kept');
  CheckEqual('/abs/c.txt', CanonicalPermPath('/abs/c.txt', ''), 'unknown root: absolute kept');
  CheckEqual('', CanonicalPermPath('', Root), 'empty path');

  { 规则主体：绝对与相对写法命中同一条规则。 }
  Spec := MakeSpec('WriteFile', pcWrite, '{"path":"/ws/proj/a.txt"}');
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := Root;
  Ctx.CallInput := '{"path":"/ws/proj/a.txt"}';
  SetLength(Ctx.Rules, 1);
  Ctx.Rules[0] := MakePermRule('WriteFile', 'a.txt', prdConfirm);
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'absolute call matches relative rule');
  Ctx.CallInput := '{"path":"./a.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'dot-slash call matches relative rule');
  Ctx.CallInput := '{"path":"a.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'relative call matches relative rule');
  Ctx.CallInput := '{"path":"/ws/proj/other.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.NeedConfirm, 'different path does not match');

  { 反向：规则写绝对路径、调用写相对（R-B39 真机暴露的失配）。 }
  Ctx.Rules[0] := MakePermRule('WriteFile', '/ws/proj/out.txt', prdConfirm);
  Ctx.CallInput := '{"path":"./out.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'absolute rule matches relative call');
  Ctx.CallInput := '{"path":"out.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'absolute rule matches bare relative call');
  { 通配前缀同样归一。 }
  Ctx.Rules[0] := MakePermRule('WriteFile', '/ws/proj/*.txt', prdConfirm);
  Ctx.CallInput := '{"path":"x.txt"}';
  Dec := Decide(Spec, Ctx);
  CheckTrue(Dec.NeedConfirm, 'absolute glob rule matches relative call');
  Ctx.CallInput := '{"path":"x.pas"}';
  Dec := Decide(Spec, Ctx);
  CheckFalse(Dec.NeedConfirm, 'glob still discriminates extension');
end;

{ R-B51：已接受清单的编解码与查重（持久化的纯面）。 }
procedure TestRB51AcceptsCodec;
var
  Items, Round: TProjectRuleAcceptArray;
  Text: string;
  Rs: TPermRuleArray;
  Ok: Boolean;
begin
  Items := nil;
  CheckFalse(ProjectAcceptsParse('not a toml [[[', Items), 'bad toml rejected');
  CheckEqual(0, Length(Items), 'bad toml -> empty');
  CheckTrue(ProjectAcceptsParse('', Items), 'empty text ok');
  CheckEqual(0, Length(Items), 'empty text -> empty');
  CheckTrue(ProjectAcceptsParse('# just a comment'#10, Items), 'comment only ok');

  CheckTrue(ProjectAcceptsAdd(Items, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'add 1');
  CheckTrue(ProjectAcceptsAdd(Items, '/ws/.code888/config.toml',
    'allow FetchUrl "registry.npmjs.org"'), 'add 2');
  CheckFalse(ProjectAcceptsAdd(Items, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'duplicate add is no-op');
  CheckTrue(ProjectAcceptsAdd(Items, '/other/.code888/config.toml',
    'allow Exec "npm publish"'), 'same rule different project');
  CheckEqual(3, Length(Items), 'three entries');

  Text := ProjectAcceptsRender(Items);
  CheckTrue(Pos('"accept"', Text) > 0, 'render has accept array');
  CheckTrue(Pos('npm publish', Text) > 0, 'render has rule');
  CheckTrue(Pos('"version"', Text) > 0, 'render has version');
  CheckTrue(ProjectAcceptsParse(Text, Round), 'roundtrip parses');
  CheckEqual(3, Length(Round), 'roundtrip count');
  CheckEqual(Items[0].Project, Round[0].Project, 'roundtrip project');
  CheckEqual(Items[0].Rule, Round[0].Rule, 'roundtrip rule');

  { 查重（Project + Rule 双键）。 }
  CheckTrue(ProjectAcceptsHas(Round, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'has ws rule');
  CheckFalse(ProjectAcceptsHas(Round, '/ws/.code888/config.toml',
    'allow Exec "rm *"'), 'unknown rule not has');
  CheckFalse(ProjectAcceptsHas(Round, '/nowhere/x.toml',
    'allow Exec "npm publish"'), 'unknown project not has');

  { 转成规则清单（供装配），坏行跳过。 }
  Rs := ProjectAcceptsRulesFor(Round, '/ws/.code888/config.toml');
  CheckEqual(2, Length(Rs), 'two rules for ws');
  CheckTrue(Rs[0].Decision = prdAllow, 'decoded allow');
  CheckEqual('Exec', Rs[0].Tool, 'decoded tool');
  Rs := ProjectAcceptsRulesFor(Round, '/nowhere/x.toml');
  CheckEqual(0, Length(Rs), 'no rules for unknown project');

  { 上限截断。 }
  Items := nil;
  CheckTrue(ProjectAcceptsAdd(Items, '/p', 'allow Exec "a"'), 'seed');
  while Length(Items) < kProjectAcceptMaxCount do
    ProjectAcceptsAdd(Items, '/p', 'allow Exec "r' + IntToStr(Length(Items)) + '"');
  CheckEqual(kProjectAcceptMaxCount, Length(Items), 'at cap');
  CheckFalse(ProjectAcceptsAdd(Items, '/p', 'allow Exec "overflow"'),
    'cap rejects further adds');
end;

{ R-B56：Add 在上限处静默失败，调用方若不看返回值就会谎报「已接受」。
  这里锁的是**协议层语义**：Add 返回 False 即「没有新增」，调用方必须
  据此计数；否则回执照说 N 条、落盘却少几条（用户以为授权成功，实际没生效）。 }
{ R-B56：批量添加必须**如实计数**——调用方据此写回执，虚高就是谎报成功。 }
procedure TestRB56AddManyCounts;
var
  Items: TProjectRuleAcceptArray;
  I: Integer;
  LAdded, LFailed: Integer;
  LBatch: TStringArray;
begin
  Items := nil;
  LBatch := ['allow Exec "a"', 'allow Exec "b"', ''];
  LAdded := ProjectAcceptsAddMany(Items, '/p', LBatch, LFailed);
  { 空串那条加不进去（Add 的既有判据），必须计入 failed 而不是 added。 }
  CheckEqual(2, LAdded, 'two added');
  CheckEqual(1, LFailed, 'empty rule counted as failed');
  CheckEqual(2, System.Length(Items), 'list grew by two');

  { 重复提交：全是「没新增」，added=0、failed=2。 }
  LBatch := ['allow Exec "a"', 'allow Exec "b"'];
  LAdded := ProjectAcceptsAddMany(Items, '/p', LBatch, LFailed);
  CheckEqual(0, LAdded, 'duplicates add nothing');
  CheckEqual(2, LFailed, 'duplicates count as not-added');

  { 满表后批量提交：added 与 failed 必须如实分开。 }
  Items := nil;
  LAdded := 0;
  for I := 0 to kProjectAcceptMaxCount - 1 do
    if ProjectAcceptsAdd(Items, '/p', 'allow Exec "f' + IntToStr(I) + '"') then
      Inc(LAdded);
  CheckEqual(kProjectAcceptMaxCount, LAdded, 'filled to cap');
  LBatch := ['allow Exec "new1"', 'allow Exec "new2"'];
  LAdded := ProjectAcceptsAddMany(Items, '/p', LBatch, LFailed);
  CheckEqual(0, LAdded, 'nothing added at cap');
  CheckEqual(2, LFailed, 'both reported as failed at cap');
  CheckEqual(kProjectAcceptMaxCount, System.Length(Items),
    'cap still respected');
end;

{ R-B56：满表时的端到端——回执依据（AddMany 的 added/failed）必须与
  落盘后读回的真实条数一致。若不一致，用户会看到「accepted N 条」而磁盘
  没变，等于谎报授权成功。 }
{ R-B56：落盘文件必须是**合法 JSON 字节流**，末尾不能带 NUL。
  根因：`TBytes(S)` 强制转换会把 FPC 字符串末尾的 #0 一并写出（实测 257
  字节文件、JSON 内容 256）。本仓解析器容忍尾随 NUL，所以自测一直绿，但
  jq / 编辑器 / 任何别的实现读它都会报 "Extra data"——一个我们自己看不见、
  用户一定会撞上的损坏文件。 }
{ R-B57：三态读盘必须分清「不存在」与「存在但坏了」。
  二态 Boolean 把两者都报 False，而写盘路径会拿「空表」去 Save——
  一次坏字节就把用户全部授权静默抹掉（实测：revoke all 报
  `revoked 0`，磁盘变成 accept:[]，2 条有效授权消失）。 }
{ R-B57：撤销必须按**实际删到**的条数计数。`ListFor` 不去重（手改文件可
  造出重复条目），而 `Remove` 每次只删一条——若按列表长度报数，回执会
  大于实际删除量（用户以为撤了 4 条、实际只删掉 2 条，剩下 2 条仍生效）。 }
procedure TestRB57RevokeCountsActual;
var
  Items: TProjectRuleAcceptArray;
  L: TStringArray;
  I, LRemoved: Integer;
begin
  Items := nil;
  ProjectAcceptsAdd(Items, '/p', 'allow Exec "a"');
  ProjectAcceptsAdd(Items, '/p', 'allow Exec "a"');   { 重复进不来（Add 去重） }
  CheckEqual(1, System.Length(Items), 'Add dedups');

  { 手工造重复（模拟手改文件后的状态——契约明说可手改）。 }
  System.SetLength(Items, 3);
  Items[0].Project := '/p'; Items[0].Rule := 'allow Exec "a"';
  Items[1].Project := '/p'; Items[1].Rule := 'allow Exec "a"';
  Items[2].Project := '/p'; Items[2].Rule := 'allow Exec "b"';

  L := ProjectAcceptsListFor(Items, '/p');
  CheckEqual(3, System.Length(L), 'ListFor does not dedup');

  { 按列表逐条删：每次 Remove 删一条，故 3 次都成功。 }
  LRemoved := 0;
  for I := 0 to High(L) do
    if ProjectAcceptsRemove(Items, '/p', L[I]) then
      Inc(LRemoved);
  CheckEqual(3, LRemoved, 'every listed entry was actually removed');
  CheckEqual(0, System.Length(Items), 'table is empty afterwards');

  { 再删一次：已经没有了，必须返回 False（不能假报成功）。 }
  CheckFalse(ProjectAcceptsRemove(Items, '/p', 'allow Exec "a"'),
    'removing a gone rule reports failure');
end;

procedure TestRB57LoadOutcome;
var
  Home, P: string;
  Items: TProjectRuleAcceptArray;
  LOut: TProjectAcceptsLoadOutcome;
begin
  Home := PathJoinN([GetTempDir, 'code888-rb57-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  try
    P := ProjectAcceptsPath(Home);
    { ① 不存在 → palAbsent（可写）。 }
    LOut := ProjectAcceptsLoadOutcomeOf(Home, Items);
    CheckTrue(LOut = palAbsent, 'missing file is absent, not corrupt');
    CheckEqual(0, Length(Items), 'absent yields empty');

    { ② 正常写入后可读 → palOk。 }
    Items := nil;
    ProjectAcceptsAdd(Items, '/p', 'allow Exec "a"');
    CheckTrue(ProjectAcceptsSave(Home, Items), 'save ok');
    LOut := ProjectAcceptsLoadOutcomeOf(Home, Items);
    CheckTrue(LOut = palOk, 'valid file is ok');
    CheckEqual(1, Length(Items), 'valid file yields one');

    { ③ 有效内容 + 尾随垃圾 → palCorrupt（**不是** palAbsent）。 }
    WriteFileText(P, ProjectAcceptsRender(Items) + ' GARBAGE', PermDefault);
    LOut := ProjectAcceptsLoadOutcomeOf(Home, Items);
    CheckTrue(LOut = palCorrupt, 'trailing garbage is corrupt');
    CheckEqual(0, Length(Items), 'corrupt yields empty (placeholder only)');

    { 二态版对两者都返回 False —— 正是它无法区分才需要三态版。 }
    CheckFalse(ProjectAcceptsLoad(Home, Items), 'binary load also False');
    CheckEqual(0, Length(Items), 'binary load empty');

    { ④ 空文件（合法空表）→ palOk，不是 corrupt。 }
    WriteFileText(P, '', PermDefault);
    LOut := ProjectAcceptsLoadOutcomeOf(Home, Items);
    CheckTrue(LOut = palOk, 'empty file is ok, not corrupt');
  finally
    try RemoveAll(Home); except end;
  end;
end;

procedure TestRB56FileBytesAreClean;
var
  Home, P: string;
  Items: TProjectRuleAcceptArray;
  LBytes: TBytes;
  LText: string;
  I, LNul: Integer;
begin
  Home := PathJoinN([GetTempDir, 'code888-rb56b-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  try
    Items := nil;
    ProjectAcceptsAdd(Items, '/p', 'allow Exec "a"');
    CheckTrue(ProjectAcceptsSave(Home, Items), 'save ok');
    P := ProjectAcceptsPath(Home);
    CheckTrue(Exists(P), 'file created');

    LText := ReadFileText(P);
    LNul := 0;
    for I := 1 to System.Length(LText) do
      if LText[I] = #0 then
        Inc(LNul);
    CheckEqual(0, LNul, 'no NUL byte in the written file');

    { 末字节必须是 JSON 的收尾花括号（#125），不是 #0；首字节同理（#123）。 }
    CheckTrue(System.Length(LText) > 0, 'file not empty');
    CheckEqual(#125, LText[System.Length(LText)],
      'file ends with closing brace');
    CheckEqual(#123, LText[1], 'file starts with opening brace');

    { 用纯字节读回复核：大小应等于文本长度（无隐藏尾字节）。 }
    LBytes := nextpas.core.fs.ReadFile(P);
    CheckEqual(System.Length(LText), System.Length(LBytes),
      'byte length equals text length');
  finally
    try RemoveAll(Home); except end;
  end;
end;

procedure TestRB56FullTableNeverLies;
var
  Home, P: string;
  Items, Back: TProjectRuleAcceptArray;
  LBatch: TStringArray;
  I, LAdded, LFailed, LBefore: Integer;
begin
  Home := PathJoinN([GetTempDir, 'code888-rb56-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  try
    { 造满表并落盘。 }
    Items := nil;
    for I := 0 to kProjectAcceptMaxCount - 1 do
      ProjectAcceptsAdd(Items, '/p', 'allow Exec "f' + IntToStr(I) + '"');
    CheckTrue(ProjectAcceptsSave(Home, Items), 'seed saved');
    CheckTrue(ProjectAcceptsLoad(Home, Back), 'seed loads');
    CheckEqual(kProjectAcceptMaxCount, System.Length(Back), 'seed is full');
    LBefore := System.Length(Back);

    { 满表再接受一批：added 必须为 0、failed 为全部。 }
    LBatch := ['allow Exec "npm publish"', 'allow Exec "cargo publish"'];
    LAdded := ProjectAcceptsAddMany(Back, '/p', LBatch, LFailed);
    CheckEqual(0, LAdded, 'nothing accepted at full table');
    CheckEqual(2, LFailed, 'both reported failed');
    CheckTrue(ProjectAcceptsSave(Home, Back), 'save ok');
    CheckTrue(ProjectAcceptsLoad(Home, Back), 'reload ok');
    { 回执说新增 0 条 → 磁盘也必须仍是满表原样，不能多也不能少。 }
    CheckEqual(LBefore, System.Length(Back),
      'on-disk count matches what the receipt claims');
    P := ProjectAcceptsPath(Home);
    CheckTrue(Exists(P), 'file still there');
  finally
    try RemoveAll(Home); except end;
  end;
end;

procedure TestRB56AddFailureIsObservable;
var
  Items: TProjectRuleAcceptArray;
  I: Integer;
  LAdded, LAttempted: Integer;
begin
  Items := nil;
  LAdded := 0;
  for I := 0 to kProjectAcceptMaxCount - 1 do
    if ProjectAcceptsAdd(Items, '/p', 'allow Exec "r' + IntToStr(I) + '"') then
      Inc(LAdded);
  CheckEqual(kProjectAcceptMaxCount, LAdded, 'filled to the cap');
  CheckEqual(kProjectAcceptMaxCount, System.Length(Items), 'at cap');

  { 越限提交：Add 必须返回 False，而不是悄悄返回 True 又不写。 }
  LAttempted := 0;
  for I := 0 to 4 do
  begin
    Inc(LAttempted);
    CheckFalse(ProjectAcceptsAdd(Items, '/p', 'allow Exec "over' +
      IntToStr(I) + '"'), 'add beyond cap reports failure');
  end;
  CheckEqual(kProjectAcceptMaxCount, System.Length(Items),
    'nothing beyond the cap was stored');
  CheckEqual(5, LAttempted, 'all five attempts were made');

  { 重复项也是「没新增」，同样必须返回 False——否则调用方会把它算成新授权，
    回执条数虚高。 }
  CheckFalse(ProjectAcceptsAdd(Items, '/p', 'allow Exec "r0"'),
    'duplicate add reports no change');
  CheckEqual(kProjectAcceptMaxCount, System.Length(Items),
    'duplicate did not grow the list');
end;

{ R-B52：撤销与列举（接受清单的精确匹配语义）。 }
procedure TestRB52AcceptsRemoveList;
var
  Items: TProjectRuleAcceptArray;
  L: TStringArray;
begin
  Items := nil;
  CheckTrue(ProjectAcceptsAdd(Items, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'seed 1');
  CheckTrue(ProjectAcceptsAdd(Items, '/ws/.code888/config.toml',
    'allow FetchUrl "registry.npmjs.org"'), 'seed 2');
  CheckTrue(ProjectAcceptsAdd(Items, '/other/.code888/config.toml',
    'allow Exec "npm publish"'), 'seed other project');
  CheckEqual(3, Length(Items), 'three seeded');

  { 列举只取本项目，序 = 记录序。 }
  L := ProjectAcceptsListFor(Items, '/ws/.code888/config.toml');
  CheckEqual(2, Length(L), 'two for ws');
  CheckEqual('allow Exec "npm publish"', L[0], 'list keeps order 1');
  CheckEqual('allow FetchUrl "registry.npmjs.org"', L[1], 'list keeps order 2');
  L := ProjectAcceptsListFor(Items, '/nowhere/x.toml');
  CheckEqual(0, Length(L), 'no list for unknown project');

  { 撤销是双键精确匹配：错项目/错规则都不删。 }
  CheckFalse(ProjectAcceptsRemove(Items, '/nowhere/x.toml',
    'allow Exec "npm publish"'), 'wrong project does not remove');
  CheckFalse(ProjectAcceptsRemove(Items, '/ws/.code888/config.toml',
    'allow Exec "npm unpublish"'), 'wrong rule does not remove');
  CheckEqual(3, Length(Items), 'nothing removed yet');

  { 真删：只删本项目本条，别的项目同规则不动。 }
  CheckTrue(ProjectAcceptsRemove(Items, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'removes exact match');
  CheckEqual(2, Length(Items), 'one gone');
  CheckFalse(ProjectAcceptsHas(Items, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'gone for ws');
  CheckTrue(ProjectAcceptsHas(Items, '/other/.code888/config.toml',
    'allow Exec "npm publish"'), 'other project untouched');
  CheckFalse(ProjectAcceptsRemove(Items, '/ws/.code888/config.toml',
    'allow Exec "npm publish"'), 'second remove is no-op');

  { 撤销后规则清单同步缩短（撤销真的让规则失效，不只是账面）。 }
  CheckEqual(1, Length(
    ProjectAcceptsRulesFor(Items, '/ws/.code888/config.toml')),
    'rules shrink after remove');
end;

{ R-B51：持久化 IO（真文件往返 + 缺文件/坏文件 fail-soft）。 }
procedure TestRB51AcceptsIO;
var
  Home: string;
  Items, Back: TProjectRuleAcceptArray;
  P: string;
begin
  Home := PathJoinN([GetTempDir, 'code888-rb51-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  MkdirAll(Home, PermDirDefault);
  try
    P := ProjectAcceptsPath(Home);
    CheckTrue(P <> '', 'path derived');
    CheckTrue(Pos('project-accepts.json', P) > 0, 'json path');

    { 缺文件：空表 + False，不抛。 }
    CheckFalse(ProjectAcceptsLoad(Home, Items), 'missing file -> False');
    CheckEqual(0, Length(Items), 'missing -> empty');

    { 保存 + 读回。 }
    Items := nil;
    ProjectAcceptsAdd(Items, '/ws/.code888/config.toml',
      'allow Exec "npm publish"');
    CheckTrue(ProjectAcceptsSave(Home, Items), 'save ok');
    CheckTrue(Exists(P), 'file created');
    CheckTrue(ProjectAcceptsLoad(Home, Back), 'load ok');
    CheckEqual(1, Length(Back), 'one entry back');
    CheckEqual('/ws/.code888/config.toml', Back[0].Project, 'project back');
    CheckEqual('allow Exec "npm publish"', Back[0].Rule, 'rule back');

    { 坏文件：空表 + False。 }
    WriteFileText(P, '{{{ not json', PermDefault);
    CheckFalse(ProjectAcceptsLoad(Home, Back), 'bad file -> False');
    CheckEqual(0, Length(Back), 'bad -> empty');

    { R-B52：空表保存必须真落盘（写空 accept），旧断言「no-op 不覆盖」是
      错的——撤销全部后磁盘留旧授权，重启就复活，属安全缺陷。 }
    Items := nil;
    CheckTrue(ProjectAcceptsSave(Home, Items), 'empty save ok');
    CheckTrue(Exists(P), 'file still present');
    CheckTrue(ProjectAcceptsLoad(Home, Back), 'empty file parses');
    CheckEqual(0, Length(Back), 'empty file has no grants');
  finally
    try RemoveAll(Home); except end;
  end;
end;

{ R-B50：StripProjectRules / AppendRules（项目层放宽未接受时重建有效表）。 }
procedure TestRB50StripAndAppend;
var
  Merged, Proj, R: TPermRuleArray;
begin
  SetLength(Merged, 3);
  Merged[0] := MakePermRule('Exec', 'rm *', prdDeny);
  Merged[1] := MakePermRule('Exec', 'npm publish', prdAllow);
  Merged[2] := MakePermRule('WriteFile', 'src/*', prdConfirm);
  SetLength(Proj, 2);
  Proj[0] := MakePermRule('Exec', 'npm publish', prdAllow);
  Proj[1] := MakePermRule('WriteFile', 'src/*', prdConfirm);

  { 剔除项目层两条 → 只剩用户层的 deny。 }
  R := StripProjectRules(Merged, Proj);
  CheckEqual(1, Length(R), 'only user-layer rule left');
  CheckEqual('rm *', R[0].Match, 'user deny kept');

  { 追加项目层生效规则（收紧）→ 顺序：用户层在前、项目层在后。 }
  R := AppendRules(R, Proj);
  CheckEqual(3, Length(R), 'appended back');
  CheckEqual('rm *', R[0].Match, 'user first');
  CheckEqual('npm publish', R[1].Match, 'project second');

  { 空表安全。 }
  R := StripProjectRules(nil, Proj);
  CheckEqual(0, Length(R), 'empty merged');
  R := AppendRules(nil, nil);
  CheckEqual(0, Length(R), 'append empty');
end;

{ R-B50 端到端：项目层 permission.rules 在真 config 里的分级效果。
  项目层写 deny（收紧）+ allow（放宽）：未接受时 allow 必须被剔除，
  接受后必须生效——这是本刀的语义核心。 }
procedure TestRB50ProjectRulesEndToEnd;
var
  Dir, ProjDir, ProjCfg: string;
  Cfg: TConfig;
  Ctx: TPermissionContext;
  Accepted: TPermRuleArray;
  LDummy: TPermissionDecision;
  Spec: TToolSpec;
begin
  Dir := PathJoinN([GetTempDir, 'code888-rb50-' +
    IntToStr(GetTickCount64 mod 1000000)]);
  ProjDir := PathJoinN([Dir, '.code888']);
  MkdirAll(ProjDir, PermDirDefault);
  ProjCfg := PathJoinN([ProjDir, 'config.toml']);
  WriteFileText(ProjCfg,
    'permission.rules = [' + #10 +
    '  "deny Exec \"rm *\"",' + #10 +
    '  "allow Exec \"npm publish\""' + #10 +
    ']' + #10, PermDefault);
  SetProjectConfigPath(ProjCfg);
  Cfg := TConfig.Create(ProjCfg);
  try
    { 未接受：只剩 deny。 }
    Ctx := code888.runtime.env.BuildDefaultPermissionContext(ppWorkspace, Cfg);
    CheckEqual(1, Length(Ctx.Rules), 'unaccepted allow stripped');
    CheckTrue(Ctx.Rules[0].Decision = prdDeny, 'deny kept');
    CheckEqual('rm *', Ctx.Rules[0].Match, 'deny match');

    { 接受后：两条都在。 }
    SetLength(Accepted, 1);
    Accepted[0].Tool := 'Exec';
    Accepted[0].Match := 'npm publish';
    Accepted[0].Decision := prdAllow;
    Ctx := code888.runtime.env.BuildDefaultPermissionContext(ppWorkspace, Cfg,
      Accepted);
    CheckEqual(2, Length(Ctx.Rules), 'accepted allow restored');
    CheckTrue((Ctx.Rules[0].Decision = prdDeny) or
      (Ctx.Rules[1].Decision = prdDeny), 'deny still present');
  finally
    Cfg.Free;
    SetProjectConfigPath('');
    try RemoveAll(Dir); except end;
  end;
end;

{ R-B50：项目层规则分级——收紧直接用、放宽须接受。 }
procedure TestRB50ClassifyProjectRules;
var
  Rs, Accepted, Eff, Need: TPermRuleArray;
  Lines: TStringArray;
  Bad: Integer;
begin
  Lines := TStringArray.Create(
    'deny Exec "rm *"',              { 收紧：直接生效 }
    'confirm WriteFile "src/*"',     { 收紧：直接生效 }
    'allow Exec "npm publish"',      { 放宽：待接受 }
    'allow FetchUrl "registry.npmjs.org"'); { 放宽：待接受 }
  CheckTrue(TryParsePermRuleLines(Lines, Rs, Bad), 'parse ok');
  CheckEqual(4, Length(Rs), 'four rules');

  { 无任何已接受：收紧 2 条生效、放宽 2 条待确认。 }
  ClassifyProjectRules(Rs, nil, Eff, Need);
  CheckEqual(2, Length(Eff), 'two tightening rules effective');
  CheckTrue(Eff[0].Decision = prdDeny, 'deny effective');
  CheckTrue(Eff[1].Decision = prdConfirm, 'confirm effective');
  CheckEqual(2, Length(Need), 'two allow rules need acceptance');
  CheckEqual('Exec', Need[0].Tool, 'first pending tool');
  CheckEqual('npm publish', Need[0].Match, 'first pending match');

  { 接受其中一条：该条转为生效，另一条仍待确认。 }
  SetLength(Accepted, 1);
  Accepted[0] := Need[0];
  ClassifyProjectRules(Rs, Accepted, Eff, Need);
  CheckEqual(3, Length(Eff), 'accepted allow becomes effective');
  CheckEqual(1, Length(Need), 'still one pending');
  CheckEqual('FetchUrl', Need[0].Tool, 'remaining pending is fetch');

  { 接受全部。 }
  SetLength(Accepted, 2);
  Accepted[0] := Rs[2];
  Accepted[1] := Rs[3];
  ClassifyProjectRules(Rs, Accepted, Eff, Need);
  CheckEqual(4, Length(Eff), 'all effective');
  CheckEqual(0, Length(Need), 'none pending');

  { 空输入。 }
  ClassifyProjectRules(nil, nil, Eff, Need);
  CheckEqual(0, Length(Eff), 'empty in -> empty eff');
  CheckEqual(0, Length(Need), 'empty in -> empty need');

  { 文案单源复用 PermRuleToStr 行协议。 }
  CheckEqual('allow Exec "npm publish"', ProjectRuleAcceptText(Rs[2]),
    'accept text matches rule line protocol');
end;

{ R-B38：config → BuildDefaultPermissionContext 装配（规则必须真进
  Ctx.Rules；坏行整份拒绝，不静默忽略）。 }
procedure TestRB38ConfigRulesAssembly;
var
  P: string;
  Cfg: TConfig;
  C: TPermissionContext;
  LRaised: Boolean;
begin
  P := PathJoinN([GetTempDir, 'code888-rb38-' +
    IntToStr(GetTickCount64 mod 1000000) + '.toml']);
  WriteFileText(P,
    'permission.rules = [' + #10 +
    '  "confirm WriteFile \"src/*.pas\"",' + #10 +
    '  "allow Exec \"git *\""' + #10 +
    ']' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  try
    C := code888.runtime.env.BuildDefaultPermissionContext(ppWorkspace, Cfg);
    CheckEqual(Int64(2), Int64(Length(C.Rules)), 'rules injected');
    CheckEqual('WriteFile', C.Rules[0].Tool, 'rule 0 tool');
    CheckTrue(C.Rules[0].Decision = prdConfirm, 'rule 0 confirm');
    CheckEqual('git *', C.Rules[1].Match, 'rule 1 match');
  finally
    Cfg.Free;
    DeleteFile(P);
  end;

  WriteFileText(P,
    'permission.rules = ["bogus Exec"]' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  try
    LRaised := False;
    try
      C := code888.runtime.env.BuildDefaultPermissionContext(ppWorkspace, Cfg);
    except
      on E: ECore do
        LRaised := True;
    end;
    CheckTrue(LRaised, 'bad config rule raises');
  finally
    Cfg.Free;
    DeleteFile(P);
  end;
end;

begin
  T := TTestSuite.Create('code888.workspace.permission');
  T.Test('Decide Pure', @TestDecidePure);
  T.Test('Decide Read', @TestDecideRead);
  T.Test('Decide Write', @TestDecideWrite);
  T.Test('Decide Exec', @TestDecideExec);
  T.Test('Decide Net', @TestDecideNet);
  T.Test('Decide Meta', @TestDecideMeta);
  T.Test('Decide plan confirm (B3b)', @TestDecidePlanConfirm);
  T.Test('Decide Unknown', @TestDecideUnknown);
  T.Test('Same class different name', @TestSameClassDifferentName);
  T.Test('Exec allowlist hit', @TestExecAllowlistHit);
  T.Test('Exec allowlist miss', @TestExecAllowlistMiss);
  T.Test('Allow class override (M11)', @TestAllowClassOverride);
  T.Test('Deny class override (M11)', @TestDenyClassOverride);
  T.Test('Allow/Deny conflict denies (M11)', @TestAllowDenyConflictDenyWins);
  T.Test('Allow class scoped to class (M11)', @TestAllowClassScopedToClass);
  T.Test('Exec path command principal', @TestExecPathCommandPrincipal);
  T.Test('Exec quoted principal (B26)', @TestExecQuotedPrincipal);
  T.Test('principal argv0 parity (B127)', @TestPrincipalTokenizerParity);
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
  T.Test('Exec && chain denied', @TestExecChainAndDenied);
  T.Test('Exec pipe chain denied', @TestExecChainPipeDenied);
  T.Test('Exec semicolon chain denied', @TestExecChainSemicolonDenied);
  T.Test('Exec redirect denied', @TestExecRedirectDenied);
  T.Test('Chain operators direct (B96)', @TestHasCommandChainOperators);
  T.Test('Path within root primitive (B98)', @TestPathStartsWithRoot);
  T.Test('Path scope single source (P2-2)', @TestPathWithinRootSingleSource);
  T.Test('Exec deny overrides allow', @TestExecDenyOverridesAllow);
  T.Test('Net deny overrides allow', @TestNetDenyOverridesAllow);
  T.Test('JSON escaped path', @TestJsonEscapedPath);
  T.Test('JSON non-string path denied', @TestJsonNonStringPathDenied);
  T.Test('CallInput overrides Spec.Input', @TestCallInputOverridesSpecInput);
  T.Test('Write .git/config denied', @TestWriteGitConfigDenied);
  T.Test('Read .git/config allowed', @TestReadGitConfigAllowed);
  T.Test('Write nested .git denied', @TestWriteNestedGitDenied);
  T.Test('Write .code888 denied', @TestWriteCode888Denied);
  T.Test('Write normal path allowed', @TestWriteNormalPathAllowed);
  T.Test('Protected metadata helper', @TestProtectedMetadataHelper);
  T.Test('Net endpoint extraction', @TestNetEndpointExtraction);
  T.Test('Net deny port-specific', @TestNetDenyPortSpecific);
  T.Test('Net deny scheme-specific', @TestNetDenySchemeSpecific);
  T.Test('Net endpoint entry shapes (B101)', @TestNetEndpointMatchesEntry);
  T.Test('Net allow host-only backward compat', @TestNetAllowHostOnlyBackwardCompat);
  T.Test('Net deny host-only catches all ports', @TestNetDenyHostOnlyCatchesAllPorts);
  T.Test('Net reason has endpoint', @TestNetReasonHasEndpoint);
  T.Test('Canonical root rejects outside', @TestCanonicalRootRejectsOutside);
  T.Test('Canonical root inside allowed', @TestCanonicalRootInsideAllowed);
  T.Test('Canonical root empty degrades to lexical', @TestCanonicalRootEmptyDegradesToLexical);
  T.Test('CheckPath three-arg helper', @TestCheckPathThreeArgHelper);
  { D-Deep7: PermissionProfile 顶层维度 }
  T.Test('Profile parse', @TestProfileParse);
  T.Test('Profile toStr', @TestProfileToStr);
  T.Test('Profile default unspecified', @TestProfileDefaultUnspecified);
  T.Test('Profile read-only blocks write', @TestProfileReadOnlyBlocksWrite);
  T.Test('Profile read-only blocks exec', @TestProfileReadOnlyBlocksExec);
  T.Test('Profile read-only blocks net', @TestProfileReadOnlyBlocksNet);
  T.Test('Profile read-only read confirm', @TestProfileReadOnlyReadConfirm);
  T.Test('Profile read-only meta confirm', @TestProfileReadOnlyMetaConfirm);
  T.Test('Profile workspace write direct', @TestProfileWorkspaceWriteDirect);
  T.Test('Profile workspace write allowlist', @TestProfileWorkspaceWriteAllowlist);
  T.Test('Profile workspace write allowlist relative', @TestProfileWorkspaceWriteAllowlistRelative);
  T.Test('Profile workspace exec allowlisted', @TestProfileWorkspaceExecWhiteListed);
  T.Test('Profile workspace net allowlisted', @TestProfileWorkspaceNetWhiteListed);
  T.Test('Profile workspace meta no confirm', @TestProfileWorkspaceMetaNoConfirm);
  T.Test('Profile full-access write root-wide', @TestProfileFullAccessWriteRootWide);
  T.Test('Profile full-access still protects metadata', @TestProfileFullAccessStillProtectsMetadata);
  T.Test('Profile full-access exec bypasses allowlist', @TestProfileFullAccessExecWhiteListed);
  T.Test('Profile full-access net bypass', @TestProfileFullAccessNetBypass);
  T.Test('Profile net non-http refused', @TestProfileNetNonHttpRefused);
  T.Test('Profile allow override beats read-only', @TestProfileAllowOverrideBeatsReadOnly);
  T.Test('Git command risk matrix (D-Deep8)', @TestGitCommandRisk);
  T.Test('Git command info -C target (D-Deep8)', @TestGitCommandInfo);
  T.Test('Exec git risk gate (D-Deep8)', @TestExecGitRiskGate);
  T.Test('Git config entry exec risk (D-Deep8)', @TestGitConfigEntryIsExecRisk);
  T.Test('Rule wildcard (D33)', @TestPermWildcard);
  T.Test('Rule git allow rm deny (D33)', @TestRuleGitAllowRmDeny);
  T.Test('F01 mode matrix', @TestModeMatrix);
  T.Test('F01 rule precedence/source', @TestRulePrecedence);
  T.Test('F01 rule source parse', @TestRuleSourceParse);
  T.Test('F02 pipeline matrix', @TestF02PipelineMatrix);
  T.Test('F02 reviewer state', @TestF02ReviewerState);
  T.Test('Rule last match wins (D33)', @TestRuleLastMatchWins);
  T.Test('Rule allow respects read-only (D33)', @TestRuleAllowRespectsReadOnly);
  T.Test('Rule confirm (D33)', @TestRuleConfirm);
  T.Test('Learned beats static (D33)', @TestLearnedBeatsStatic);
  T.Test('Export rules (D33)', @TestExportRules);
  T.Test('External ask gate (D33)', @TestExternalAsk);
  T.Test('Doom gate (D33)', @TestDoomGate);
  T.Test('Rule tool case-insensitive (D33)', @TestRuleToolCaseInsensitive);
  T.Test('K3 fetch deny first', @TestK3FetchDenyFirst);
  T.Test('K3 fetch allow hit', @TestK3FetchAllowHit);
  T.Test('K3 fetch empty table deny', @TestK3FetchEmptyTableDeny);
  T.Test('K3 fetch credential stripped', @TestK3FetchCredentialStripped);
  T.Test('K3 fetch port kept', @TestK3FetchPortKept);
  T.Test('K3 fetch bad scheme', @TestK3FetchBadScheme);
  T.Test('R932 net authority parser', @TestR932NetAuthorityParser);
  T.Test('R932 parser matches transport', @TestR932ParserMatchesTransport);
  T.Test('K4 sandbox profile map', @TestK4SandboxProfileMap);
  T.Test('K4 sandbox extends restrict override', @TestK4SandboxExtends);
  T.Test('K4 deny hit', @TestK4DenyHit);
  T.Test('K4 restrict network', @TestK4RestrictNetwork);
  T.Test('K4 consent gate', @TestK4Consent);
  T.Test('K4 hook lock', @TestK4HookLock);
  T.Test('K12 ssrf literal intranet gate', @TestK12SsrfLiteral);
  T.Test('K1.1 unspecified warns', @TestK11UnspecifiedWarns);
  T.Test('K1.3a redact secrets', @TestK13aRedactSecrets);
  T.Test('F approval prefix always (M14-L6 F-F)', @TestFApprovalPrefixAlways);
  T.Test('Exec allowlist key locked (R-G24)', @TestExecAllowlistKeyLocked);
  T.Test('Exec allowlist always bounded (R-G27)', @TestExecAllowlistAlwaysBounded);
  T.Test('RB20 needs-confirm trusted gate', @TestRB20NeedsConfirmTrusted);
  T.Test('RB23 default exec allowlist', @TestRB23DefaultExecAllowlist);
  T.Test('R202 full-access any exec', @TestR202FullAccessAnyExec);
  T.Test('R226 chain per segment', @TestR226ChainPerSegment);
  T.Test('R183 MCP tool skips exec allowlist', @TestMcpToolSkipsExecAllowlist);
  T.Test('RB38 permission rules parse', @TestRB38RuleTextParse);
  T.Test('RB38 config rules assembly', @TestRB38ConfigRulesAssembly);
  T.Test('RB39 canonical perm path', @TestRB39CanonicalPermPath);
  T.Test('RB50 classify project rules', @TestRB50ClassifyProjectRules);
  T.Test('RB50 strip and append rules', @TestRB50StripAndAppend);
  T.Test('RB50 project rules end to end', @TestRB50ProjectRulesEndToEnd);
  T.Test('RB51 accepts codec', @TestRB51AcceptsCodec);
  T.Test('RB52 accepts remove and list', @TestRB52AcceptsRemoveList);
  T.Test('RB56 add failure observable', @TestRB56AddFailureIsObservable);
  T.Test('RB56 add many counts', @TestRB56AddManyCounts);
  T.Test('RB56 full table never lies', @TestRB56FullTableNeverLies);
  T.Test('RB56 file bytes are clean', @TestRB56FileBytesAreClean);
  T.Test('RB57 load outcome', @TestRB57LoadOutcome);
  T.Test('RB57 revoke counts actual', @TestRB57RevokeCountsActual);
  T.Test('RB51 accepts io', @TestRB51AcceptsIO);
  if not T.Run then
    Halt(1);
end.
