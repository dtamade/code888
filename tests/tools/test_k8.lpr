program test_k8;

{**
 * K8 pure slice gate: error quad, capabilities decl, stream invariant,
 * plus 3-ctor, merge_defaults, billing, version, extensions, search, mcp.
 * Pure, no IO; core facades only.
 */}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.tools.base,
  code888.tools.k8;

var
  T: TTestSuite;

function FakeSearch(const AQuery: string): TStringArray;
begin
  Result := nil;
  if AQuery = 'q' then
  begin
    SetLength(Result, 1);
    Result[0] := 'ReadFile';
  end;
end;

procedure TestErrorQuad;
var
  E: TToolError;
  R: string;
begin
  E := MakeToolError('io', 'fail', 'ReadFile', '');
  CheckTrue(CheckErrorQuad(E, R), 'quad ok with empty details');
  E := MakeToolError('', 'fail', 'ReadFile', '');
  CheckFalse(CheckErrorQuad(E, R), 'empty kind rejected');
  CheckEqual('tool error kind is empty', R, 'kind reason single-source');
  CheckEqual(kToolErrorKindEmptyText, R, 'kind reason consumes leaf');
  CheckEqual(ToolErrorKindEmptyText, R, 'kind reason via pure func');
  E := MakeToolError('io', '', 'ReadFile', '');
  CheckFalse(CheckErrorQuad(E, R), 'empty detail rejected');
  CheckEqual(kToolErrorDetailEmptyText, R, 'detail reason consumes leaf');
  E := MakeToolError('io', 'fail', '', '');
  CheckFalse(CheckErrorQuad(E, R), 'empty source rejected');
  CheckEqual(kToolErrorSourceEmptyText, R, 'source reason consumes leaf');
end;

procedure TestStreamInvariant;
var
  P, OkT, ErrT: TToolStreamItem;
  WithT, WithoutT: array of TToolStreamItem;
begin
  P := MakeStreamProgress('half', 50);
  CheckTrue(P.Kind = tskProgress, 'progress kind');
  CheckEqual('half', P.ProgressMsg, 'progress msg');
  OkT := MakeStreamTerminalOk;
  CheckTrue((OkT.Kind = tskTerminal) and OkT.TerminalOk, 'terminal ok');
  ErrT := MakeStreamTerminalErr('boom');
  CheckTrue((ErrT.Kind = tskTerminal) and (not ErrT.TerminalOk), 'terminal err');
  CheckEqual('boom', ErrT.TerminalError, 'terminal err text');
  SetLength(WithT, 2);
  WithT[0] := P;
  WithT[1] := OkT;
  CheckTrue(CheckStreamHasTerminal(WithT), 'has terminal');
  SetLength(WithoutT, 1);
  WithoutT[0] := P;
  CheckFalse(CheckStreamHasTerminal(WithoutT), 'no terminal is error');
end;

procedure TestCapsAndMerge;
var
  U, D, M: TToolCapabilities;
  R: string;
begin
  U := DefaultToolCapabilities;
  D := DefaultToolCapabilities;
  D.Timeout := 5000;
  M := MergeCapabilitiesDefaults(U, D);
  CheckEqual(Int64(5000), Int64(M.Timeout), 'timeout default fills');
  U.Timeout := 100;
  M := MergeCapabilitiesDefaults(U, D);
  CheckEqual(Int64(100), Int64(M.Timeout), 'explicit kept');
  CheckTrue(CheckCapabilitiesDeclared(M, R), 'decl ok');
  M.Timeout := -1;
  CheckFalse(CheckCapabilitiesDeclared(M, R), 'negative timeout rejected');
end;

procedure TestBillingVersionExtSearchMcp;
var
  B, Z: TToolBilling;
  V, K: TBehaviorVersion;
  R: string;
  E: TTypedExtension;
  Names: TStringArray;
  Out: TStringArray;
begin
  Z := ZeroBilling;
  CheckEqual(Int64(0), Z.ToolCalls, 'zero billing');
  B := ZeroBilling;
  B.InputTokens := 3;
  B.ToolCalls := 2;
  B := AddBilling(B, B);
  CheckEqual(Int64(6), B.InputTokens, 'billing adds');
  CheckEqual(Int64(4), B.ToolCalls, 'calls add');
  K := KnownBehaviorVersion;
  CheckTrue(CheckBehaviorVersion(K, R), 'known passes');
  V := K;
  V.Minor := 99;
  CheckFalse(CheckBehaviorVersion(V, R), 'unknown hard error');
  CheckEqual('unknown behavior version', R, 'version reason single-source');
  CheckEqual(kBehaviorVersionUnknownText, R, 'version reason consumes leaf');
  CheckEqual(BehaviorVersionUnknownText, R, 'version reason via pure func');
  ClearTypedExtensions;
  E.Name := 'x';
  E.Version := '1.0';
  E.Taxonomy := 'fs';
  CheckTrue(RegisterTypedExtension(E), 'register ext');
  CheckTrue(FindTypedExtension('x', E), 'find ext');
  CheckEqual('1.0', E.Version, 'ext version');
  Names := ListTypedExtensionNames;
  CheckEqual(Int64(1), Int64(Length(Names)), 'one ext');
  CheckFalse(RegisterTypedExtension(Default(TTypedExtension)), 'empty name rejected');
  ClearTypedExtensions;
  SetToolSearchBackend(nil);
  Out := SearchTools('q');
  CheckEqual(Int64(0), Int64(Length(Out)), 'nil backend empty');
  SetToolSearchBackend(@FakeSearch);
  Out := SearchTools('q');
  CheckEqual(Int64(1), Int64(Length(Out)), 'swappable backend hit');
  SetToolSearchBackend(nil);
  CheckTrue(CheckMcpModelOutput('hello', R), 'mcp non-empty ok');
  CheckFalse(CheckMcpModelOutput('', R), 'mcp empty rejected');
  CheckEqual('mcp model_output must not be empty', R, 'mcp reason single-source');
  CheckEqual(kMcpModelOutputEmptyText, R, 'mcp reason consumes leaf');
  CheckEqual(McpModelOutputEmptyText, R, 'mcp reason via pure func');
  CheckFalse(CheckMcpModelOutput('   ', R), 'mcp blank rejected');
end;

{ M-P2L1 金额换算纯面（L1 花费缺口；整数毫厘，无浮点；负值钳 0；溢出钳 Max） }
procedure TestBillingToMicroCents;
var
  B: TToolBilling;
begin
  B := ZeroBilling;
  CheckEqual(Int64(0), BillingToMicroCents(B, 100, 200, 50), 'zero billing zero');
  B := ZeroBilling;
  B.InputTokens := 1000;
  CheckEqual(Int64(100), BillingToMicroCents(B, 100, 200, 50), 'per-k exact');
  B := ZeroBilling;
  B.InputTokens := 1500;
  B.OutputTokens := 500;
  B.CacheTokens := 2000;
  CheckEqual(Int64(150 + 100 + 100),
    BillingToMicroCents(B, 100, 200, 50), 'mixed adds');
  B := ZeroBilling;
  B.InputTokens := -10;
  CheckEqual(Int64(0), BillingToMicroCents(B, 100, 200, 50), 'negative clamped');
  CheckEqual(Int64(0), BillingToMicroCents(ZeroBilling, -5, 200, 50), 'negative rate clamped');
  B := ZeroBilling;
  B.InputTokens := High(Int64);
  CheckEqual(High(Int64), BillingToMicroCents(B, High(Int64), 0, 0), 'overflow clamped');
end;

{ P2-3a 花费上报纯面：usage 腿 verbatim 桥接 + 报告恒带金额标量。 }
procedure TestUsageToBilling;
var
  U: TTokenUsage;
  B: TToolBilling;
begin
  U := EmptyUsage;
  U.InputTokens := 2000;
  U.OutputTokens := 1000;
  U.CacheReadInputTokens := 500;
  U.CacheWriteInputTokens := 700;
  B := UsageToBilling(U);
  CheckEqual(Int64(2000), B.InputTokens, 'in verbatim');
  CheckEqual(Int64(1000), B.OutputTokens, 'out verbatim incl reasoning');
  CheckEqual(Int64(1200), B.CacheTokens, 'cache legs sum');
  CheckEqual(Int64(0), B.ToolCalls, 'no call count in usage');
  U := EmptyUsage;
  U.InputTokens := -5;
  U.CacheReadInputTokens := -1;
  B := UsageToBilling(U);
  CheckEqual(Int64(0), B.InputTokens, 'negative in clamped');
  CheckEqual(Int64(0), B.CacheTokens, 'negative cache clamped');
end;

procedure TestBuildCostReport;
var
  B: TToolBilling;
  R: TCostReport;
begin
  B := ZeroBilling;
  B.InputTokens := 1000;
  B.OutputTokens := 500;
  R := BuildCostReport(B, 100, 200, 50);
  CheckEqual(Int64(1000), R.Billing.InputTokens, 'billing echoed');
  CheckEqual(Int64(100 + 100), R.MicroCents, 'scalar via single source');
  R := BuildCostReport(ZeroBilling, 100, 200, 50);
  CheckEqual(Int64(0), R.MicroCents, 'zero report zero');
end;

begin
  T := TTestSuite.Create('k8');
  T.Test('error quad', @TestErrorQuad);
  T.Test('stream invariant 3-ctor', @TestStreamInvariant);
  T.Test('caps merge decl', @TestCapsAndMerge);
  T.Test('billing version ext search mcp', @TestBillingVersionExtSearchMcp);
  T.Test('M-P2L1 billing to microcents', @TestBillingToMicroCents);
  T.Test('P2-3a usage to billing bridge', @TestUsageToBilling);
  T.Test('P2-3a cost report carries scalar', @TestBuildCostReport);
  if not T.Run then
    Halt(1);
end.
