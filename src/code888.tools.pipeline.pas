unit code888.tools.pipeline;
{**
 * tools.pipeline — F02 工具调用统一前置/收据/拒绝分类（纯逻辑）。
 * 所有工具（内置/MCP/插件）共享同一 invocation/decision/denial 词表；
 * 执行顺序仍由 runtime.turn 持有（本单元不执行、不做 IO）。
 * 权限裁决由 F01 `Decide` 提供；重试决策由 F03 提供；本单元只消费。
 * 可选 reviewer：纯状态机（超时回退人工、失败计数熔断），默认关。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.protocol.types,
  code888.workspace.permission;

type
  { 拒绝分类（typed denial）：越界/受保护路径→FsRead/FsWrite；执行→
    Capability；网络→Net；确认缺失/策略→Policy；未知/空→Policy。 }
  TToolDenialKind = (
    tdkNone,
    tdkFsRead,
    tdkFsWrite,
    tdkNet,
    tdkCapability,
    tdkPolicy,
    tdkInteractive
  );

  TToolInvocation = record
    CallId: string;
    Tool: string;
    Class_: TPermissionClass;
    Input: string;
  end;

  TToolDecision = record
    Allow: Boolean;
    Ask: Boolean;
    Denial: TToolDenialKind;
    Reason: string;
    Source: TPermRuleSource;
    Rule: string;
  end;

  TToolReceipt = record
    CallId: string;
    Tool: string;
    Allow: Boolean;
    Ask: Boolean;
    Denial: TToolDenialKind;
    Source: TPermRuleSource;
    Rule: string;
    Reason: string;
    Reviewer: string;
  end;

  TReviewerVerdict = (
    rvApprove,
    rvDeny,
    rvAsk,
    rvTimeout,
    rvCircuitOpen
  );

  TReviewerState = record
    Failures: Integer;
    Threshold: Integer;
    Open: Boolean;
  end;

function MakeInvocation(const ACallId, ATool: string; AClass: TPermissionClass;
  const AInput: string): TToolInvocation;
function ClassifyToolDenial(const ASpec: TToolSpec;
  const ADecision: TPermissionDecision): TToolDenialKind;
{ F01 裁决 → 统一 decision；Allow=allowed；Ask=allowed∧need_confirm；
  拒绝时 Denial 分类（见上）。无规则命中 Source=Unspecified/Rule=''。 }
function PipelineAuthorize(const ASpec: TToolSpec;
  const ADecision: TPermissionDecision; const AInv: TToolInvocation): TToolDecision;
function DenialKindToStr(AKind: TToolDenialKind): string;
function MakeReceipt(const AInv: TToolInvocation;
  const ADecision: TToolDecision; const AReviewer: string): TToolReceipt;

{ reviewer 状态机：默认 Threshold=3；Deny/circuit 保持 Open；Timeout 回退
  Ask（人工），失败计数在 deny/timeout 累加，approve 清零；达阈值 Open。 }
function DefaultReviewerState(AThreshold: Integer = 3): TReviewerState;
function ReviewerStep(var AState: TReviewerState;
  AVerdict: TReviewerVerdict): TToolDecision;
procedure ReviewerReset(var AState: TReviewerState);

implementation

function MakeInvocation(const ACallId, ATool: string; AClass: TPermissionClass;
  const AInput: string): TToolInvocation;
begin
  Result.CallId := ACallId;
  Result.Tool := ATool;
  Result.Class_ := AClass;
  Result.Input := AInput;
end;

function ClassifyToolDenial(const ASpec: TToolSpec;
  const ADecision: TPermissionDecision): TToolDenialKind;
var
  L: string;
begin
  if ADecision.Allowed then
    Exit(tdkNone);
  L := LowerCase(ADecision.Reason);
  case ASpec.Class_ of
    pcRead:
      if (Pos('path outside', L) > 0) or (Pos('protected', L) > 0) or
         (Pos('empty path', L) > 0) then
        Result := tdkFsRead
      else
        Result := tdkPolicy;
    pcWrite:
      if (Pos('path outside', L) > 0) or (Pos('protected', L) > 0) or
         (Pos('empty path', L) > 0) or (Pos('write_allowlist', L) > 0) then
        Result := tdkFsWrite
      else
        Result := tdkPolicy;
    pcNet: Result := tdkNet;
    pcExec: Result := tdkCapability;
    pcMeta: Result := tdkPolicy;
    pcPure: Result := tdkPolicy;
    else Result := tdkPolicy;
  end;
end;

function PipelineAuthorize(const ASpec: TToolSpec;
  const ADecision: TPermissionDecision; const AInv: TToolInvocation): TToolDecision;
begin
  Result.Allow := ADecision.Allowed;
  Result.Ask := ADecision.Allowed and ADecision.NeedConfirm;
  Result.Denial := ClassifyToolDenial(ASpec, ADecision);
  Result.Reason := ADecision.Reason;
  Result.Source := ADecision.Source;
  if ADecision.Source = prsUnspecified then
    Result.Rule := ''
  else
  begin
    Result.Rule := ADecision.Rule.Tool + ' ' + ADecision.Rule.Match + ' ' +
      code888.workspace.permission.PermRuleDecisionToStr(
        ADecision.Rule.Decision);
  end;
end;

function DenialKindToStr(AKind: TToolDenialKind): string;
begin
  case AKind of
    tdkFsRead: Result := 'fs-read';
    tdkFsWrite: Result := 'fs-write';
    tdkNet: Result := 'net';
    tdkCapability: Result := 'capability';
    tdkInteractive: Result := 'interactive';
    tdkPolicy: Result := 'policy';
    else Result := 'none';
  end;
end;

function MakeReceipt(const AInv: TToolInvocation;
  const ADecision: TToolDecision; const AReviewer: string): TToolReceipt;
begin
  Result.CallId := AInv.CallId;
  Result.Tool := AInv.Tool;
  Result.Allow := ADecision.Allow;
  Result.Ask := ADecision.Ask;
  Result.Denial := ADecision.Denial;
  Result.Source := ADecision.Source;
  Result.Rule := ADecision.Rule;
  Result.Reason := ADecision.Reason;
  Result.Reviewer := AReviewer;
end;

function DefaultReviewerState(AThreshold: Integer): TReviewerState;
begin
  Result.Failures := 0;
  if AThreshold <= 0 then
    AThreshold := 3;
  Result.Threshold := AThreshold;
  Result.Open := False;
end;

function ReviewerStep(var AState: TReviewerState;
  AVerdict: TReviewerVerdict): TToolDecision;
begin
  Result := Default(TToolDecision);
  Result.Denial := tdkNone;
  if AState.Open then
  begin
    Result.Allow := False;
    Result.Denial := tdkPolicy;
    Result.Reason := 'reviewer circuit open';
    Result.Source := prsUnspecified;
    Exit;
  end;
  case AVerdict of
    rvApprove:
      begin
        AState.Failures := 0;
        Result.Allow := True;
      end;
    rvDeny:
      begin
        Inc(AState.Failures);
        Result.Allow := False;
        Result.Denial := tdkPolicy;
        Result.Reason := 'reviewer denied';
      end;
    rvAsk:
      begin
        Result.Allow := True;
        Result.Ask := True;
        Result.Reason := 'reviewer asked';
      end;
    rvTimeout:
      begin
        Inc(AState.Failures);
        Result.Allow := True;
        Result.Ask := True;
        Result.Denial := tdkInteractive;
        Result.Reason := 'reviewer timeout -> human';
      end;
    rvCircuitOpen:
      begin
        AState.Open := True;
        Result.Allow := False;
        Result.Denial := tdkPolicy;
        Result.Reason := 'reviewer circuit open';
      end;
  end;
  if (AState.Failures >= AState.Threshold) and (not AState.Open) then
  begin
    AState.Open := True;
    Result.Allow := False;
    Result.Denial := tdkPolicy;
    Result.Reason := 'reviewer failures reached threshold';
  end;
end;

procedure ReviewerReset(var AState: TReviewerState);
begin
  AState.Failures := 0;
  AState.Open := False;
end;

end.
