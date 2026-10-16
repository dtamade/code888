unit code888.tools.k8;

{**
 * tools.k8 — K8 tool runtime contract pure slice.
 *
 * Three layers (doc only, no new wire):
 *   typed-impl = Pascal records + pure ctors/checks in this unit;
 *   wire       = protocol TToolSpec/TToolResult/TToolStreamItem shape (unchanged);
 *   routing    = registry + sched channel mapping (unchanged, consumed read-only).
 * Reference-codebase ruling (codex/opencode/grok-build): typed errors with
 * quad fields and explicit terminal stream item are adopted; dynamic exception
 * shape sniffing is rejected (fail-closed typed checks instead).
 * Pure functions, no IO, no threads; core facades only.
 * TToolContext is not touched here (additive-only constraint).
 */}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.tools.base;

type
  { Error quad (kind/detail/source/details). kind names the failure family,
    detail is model-actionable, source names the emitting tool/layer,
    details carries optional extra context (may be empty for short errors). }
  TToolError = record
    Kind: string;
    Detail: string;
    Source: string;
    Details: string;
  end;

function MakeToolError(const AKind, ADetail, ASource,
  ADetails: string): TToolError;
{ Minimal check: Kind/Detail/Source non-empty, else False with reason. }
function CheckErrorQuad(const AErr: TToolError; out AReason: string): Boolean;
const
  kToolErrorKindEmptyText = 'tool error kind is empty';
  kToolErrorDetailEmptyText = 'tool error detail is empty';
  kToolErrorSourceEmptyText = 'tool error source is empty';
function ToolErrorKindEmptyText: string;
function ToolErrorDetailEmptyText: string;
function ToolErrorSourceEmptyText: string;

{ [Progress,Terminal] 3-ctor for TToolStreamItem. }
function MakeStreamProgress(const AMsg: string; APct: Integer): TToolStreamItem;
function MakeStreamTerminalOk: TToolStreamItem;
function MakeStreamTerminalErr(const AErr: string): TToolStreamItem;
{ No-Terminal-is-protocol-error: stream without tskTerminal is malformed. }
function CheckStreamHasTerminal(const AItems: array of TToolStreamItem): Boolean;

{ TypedExtensions open registry (name-keyed, same-name overwrite). }
type
  TTypedExtension = record
    Name: string;
    Version: string;
    Taxonomy: string;
  end;

function RegisterTypedExtension(const AExt: TTypedExtension): Boolean;
function FindTypedExtension(const AName: string;
  out AExt: TTypedExtension): Boolean;
function ListTypedExtensionNames: TStringArray;
procedure ClearTypedExtensions;

{ merge_defaults: Timeout 0 means unset and takes Defaults.Timeout;
  bools are explicit and kept as-is. }
function MergeCapabilitiesDefaults(const AUser,
  ADefaults: TToolCapabilities): TToolCapabilities;
{ Capabilities decl check: Timeout must be >= 0. }
function CheckCapabilitiesDeclared(const ACap: TToolCapabilities;
  out AReason: string): Boolean;

{ Billing 4-part (input/output/cache/tool-calls). }
type
  TToolBilling = record
    InputTokens: Int64;
    OutputTokens: Int64;
    CacheTokens: Int64;
    ToolCalls: Int64;
  end;

function ZeroBilling: TToolBilling;
function AddBilling(const A, B: TToolBilling): TToolBilling;

{ M-P2L1 金额换算纯面（L1 花费缺口；token→金额显示换算，纯整数毫厘，
  无浮点半点模式不确定；费率由调用方注入（单价/千token毫厘），本单元
  只做乘加钳制；负值钳 0；溢出钳 MaxInt64；hub L1 花费接金额面即消费此面；
  三仓对照：grok 计费底稿信任面（借显示换算与调用方供率），拒 codex/opencode
  服务端计费（本仓只换算显示，不做扣费真相）。 }
function BillingToMicroCents(const ABilling: TToolBilling;
  AInputPerK, AOutputPerK, ACachePerK: Int64): Int64;

{ P2-3a 花费上报纯面（L1 花费缺口兑现：usage→billing 桥 + 成本报告对象；
  三仓对照：借 opencode 每消息记 cost 标量（报告恒带金额标量）+ grok
  saturating 累加（腿溢出钳 Max），拒 codex 仅有计费类型无上报构造 +
  grok total 派生重算（本仓 Total 腿 verbatim 求和，不重算第二真相）+
  codex/opencode 服务端计费（只上报显示，不做扣费真相）。
  腿映射：in=InputTokens verbatim；out=OutputTokens verbatim（含 reasoning，
  计费口径不扣推理）；cache=Read+Write 饱和加；calls=0（usage 无调用计数）；
  负腿钳 0。报告 = billing 回显 + BillingToMicroCents 单源金额。 }
function UsageToBilling(const AUsage: TTokenUsage): TToolBilling;
type
  TCostReport = record
    Billing: TToolBilling;
    MicroCents: Int64;
  end;
function BuildCostReport(const ABilling: TToolBilling;
  AInputPerK, AOutputPerK, ACachePerK: Int64): TCostReport;

{ BehaviorVersion unknown-hard-error: only Known passes. }
type
  TBehaviorVersion = record
    Major: Integer;
    Minor: Integer;
  end;

function KnownBehaviorVersion: TBehaviorVersion;
function CheckBehaviorVersion(const AVer: TBehaviorVersion;
  out AReason: string): Boolean;
const
  kBehaviorVersionUnknownText = 'unknown behavior version';
function BehaviorVersionUnknownText: string;

{ ToolSearchIndex swappable backend (fn pointer; nil = no index). }
type
  TToolSearchBackendFn = function(const AQuery: string): TStringArray;

procedure SetToolSearchBackend(AFn: TToolSearchBackendFn);
function SearchTools(const AQuery: string): TStringArray;

{ MCP model_output never-empty (whitespace-only counts as empty). }
function CheckMcpModelOutput(const AOutput: string;
  out AReason: string): Boolean;
const
  kMcpModelOutputEmptyText = 'mcp model_output must not be empty';
function McpModelOutputEmptyText: string;

implementation

var
  GExts: array of TTypedExtension = nil;
  GSearchBackend: TToolSearchBackendFn = nil;

function MakeToolError(const AKind, ADetail, ASource,
  ADetails: string): TToolError;
begin
  Result.Kind := AKind;
  Result.Detail := ADetail;
  Result.Source := ASource;
  Result.Details := ADetails;
end;

function CheckErrorQuad(const AErr: TToolError; out AReason: string): Boolean;
begin
  if AErr.Kind = '' then
  begin
    AReason := ToolErrorKindEmptyText;
    Exit(False);
  end;
  if AErr.Detail = '' then
  begin
    AReason := ToolErrorDetailEmptyText;
    Exit(False);
  end;
  if AErr.Source = '' then
  begin
    AReason := ToolErrorSourceEmptyText;
    Exit(False);
  end;
  AReason := '';
  Result := True;
end;

function ToolErrorKindEmptyText: string;
begin
  Result := kToolErrorKindEmptyText;
end;
function ToolErrorDetailEmptyText: string;
begin
  Result := kToolErrorDetailEmptyText;
end;
function ToolErrorSourceEmptyText: string;
begin
  Result := kToolErrorSourceEmptyText;
end;

function MakeStreamProgress(const AMsg: string; APct: Integer): TToolStreamItem;
begin
  Result := Default(TToolStreamItem);
  Result.Kind := tskProgress;
  Result.ProgressMsg := AMsg;
  Result.ProgressPct := APct;
end;

function MakeStreamTerminalOk: TToolStreamItem;
begin
  Result := Default(TToolStreamItem);
  Result.Kind := tskTerminal;
  Result.TerminalOk := True;
  Result.TerminalError := '';
end;

function MakeStreamTerminalErr(const AErr: string): TToolStreamItem;
begin
  Result := Default(TToolStreamItem);
  Result.Kind := tskTerminal;
  Result.TerminalOk := False;
  Result.TerminalError := AErr;
end;

function CheckStreamHasTerminal(const AItems: array of TToolStreamItem): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AItems) do
    if AItems[I].Kind = tskTerminal then
      Exit(True);
  Result := False;
end;

function RegisterTypedExtension(const AExt: TTypedExtension): Boolean;
var
  I: Integer;
begin
  if AExt.Name = '' then
    Exit(False);
  for I := 0 to High(GExts) do
    if GExts[I].Name = AExt.Name then
    begin
      GExts[I] := AExt;
      Exit(True);
    end;
  SetLength(GExts, Length(GExts) + 1);
  GExts[High(GExts)] := AExt;
  Result := True;
end;

function FindTypedExtension(const AName: string;
  out AExt: TTypedExtension): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(GExts) do
    if GExts[I].Name = AName then
    begin
      AExt := GExts[I];
      Exit(True);
    end;
  AExt := Default(TTypedExtension);
  Result := False;
end;

function ListTypedExtensionNames: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(GExts));
  for I := 0 to High(GExts) do
    Result[I] := GExts[I].Name;
end;

procedure ClearTypedExtensions;
begin
  SetLength(GExts, 0);
end;

function MergeCapabilitiesDefaults(const AUser,
  ADefaults: TToolCapabilities): TToolCapabilities;
begin
  Result := AUser;
  if Result.Timeout = 0 then
    Result.Timeout := ADefaults.Timeout;
end;

function CheckCapabilitiesDeclared(const ACap: TToolCapabilities;
  out AReason: string): Boolean;
begin
  if ACap.Timeout < 0 then
  begin
    AReason := 'capabilities timeout must be >= 0';
    Exit(False);
  end;
  AReason := '';
  Result := True;
end;

function ZeroBilling: TToolBilling;
begin
  Result := Default(TToolBilling);
end;

function AddBilling(const A, B: TToolBilling): TToolBilling;
begin
  Result.InputTokens := A.InputTokens + B.InputTokens;
  Result.OutputTokens := A.OutputTokens + B.OutputTokens;
  Result.CacheTokens := A.CacheTokens + B.CacheTokens;
  Result.ToolCalls := A.ToolCalls + B.ToolCalls;
end;

{ M-P2L1：金额 = input/1000*inRate + output/1000*outRate + cache/1000*cacheRate
  （整数除先行防溢出：(t div 1000)*rate + (t mod 1000)*rate div 1000；
  任一输入<0 即钳 0 项；和超 MaxInt64 即钳 MaxInt64）。 }
function BillingToMicroCents(const ABilling: TToolBilling;
  AInputPerK, AOutputPerK, ACachePerK: Int64): Int64;
var
  LPart: Int64;
  function AddClamped(A, B: Int64): Int64;
  begin
    if B > High(Int64) - A then
      Exit(High(Int64));
    Result := A + B;
  end;
  function Term(ATokens, ARate: Int64): Int64;
  var
    LQ, LR: Int64;
  begin
    if (ATokens <= 0) or (ARate <= 0) then
      Exit(0);
    LQ := ATokens div 1000;
    LR := ATokens mod 1000;
    Result := AddClamped(LQ * ARate, (LR * ARate) div 1000);
  end;
begin
  Result := 0;
  LPart := Term(ABilling.InputTokens, AInputPerK);
  Result := AddClamped(Result, LPart);
  LPart := Term(ABilling.OutputTokens, AOutputPerK);
  Result := AddClamped(Result, LPart);
  LPart := Term(ABilling.CacheTokens, ACachePerK);
  Result := AddClamped(Result, LPart);
end;

function KnownBehaviorVersion: TBehaviorVersion;
begin
  Result.Major := 1;
  Result.Minor := 0;
end;

function BehaviorVersionUnknownText: string;
begin
  Result := kBehaviorVersionUnknownText;
end;

function CheckBehaviorVersion(const AVer: TBehaviorVersion;
  out AReason: string): Boolean;
var
  K: TBehaviorVersion;
begin
  K := KnownBehaviorVersion;
  if (AVer.Major <> K.Major) or (AVer.Minor <> K.Minor) then
  begin
    AReason := BehaviorVersionUnknownText;
    Exit(False);
  end;
  AReason := '';
  Result := True;
end;

{ P2-3a 实体：腿 verbatim + 饱和加（与 BillingToMicroCents 同钳制习语）。 }
function UsageToBilling(const AUsage: TTokenUsage): TToolBilling;
  function Clamp0(V: Int64): Int64;
  begin
    if V < 0 then
      Result := 0
    else
      Result := V;
  end;
  function AddSat(A, B: Int64): Int64;
  begin
    if B > High(Int64) - A then
      Result := High(Int64)
    else
      Result := A + B;
  end;
begin
  Result := Default(TToolBilling);
  Result.InputTokens := Clamp0(AUsage.InputTokens);
  Result.OutputTokens := Clamp0(AUsage.OutputTokens);
  Result.CacheTokens := AddSat(Clamp0(AUsage.CacheReadInputTokens),
    Clamp0(AUsage.CacheWriteInputTokens));
  Result.ToolCalls := 0;
end;

function BuildCostReport(const ABilling: TToolBilling;
  AInputPerK, AOutputPerK, ACachePerK: Int64): TCostReport;
begin
  Result.Billing := ABilling;
  Result.MicroCents := BillingToMicroCents(ABilling, AInputPerK,
    AOutputPerK, ACachePerK);
end;

procedure SetToolSearchBackend(AFn: TToolSearchBackendFn);
begin
  GSearchBackend := AFn;
end;

function SearchTools(const AQuery: string): TStringArray;
begin
  Result := nil;
  if not Assigned(GSearchBackend) then
    Exit;
  Result := GSearchBackend(AQuery);
end;

function CheckMcpModelOutput(const AOutput: string;
  out AReason: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(AOutput) do
    if AOutput[I] > ' ' then
    begin
      AReason := '';
      Exit(True);
    end;
  AReason := McpModelOutputEmptyText;
  Result := False;
end;

function McpModelOutputEmptyText: string;
begin
  Result := kMcpModelOutputEmptyText;
end;

end.
