unit code888.runtime.subagent.seeds;
{**
 * runtime subagent seeds 叶 — 纯种子装配与审计文面单源。
 * 无 IO、无锁、无时钟；执行语义由 code888.runtime.subagent 承载。
 * 目标拆分：subagent 内纯函数下沉至此；父单元仅别名 + inline 转发。
 * 纯依赖：nextpas.core.* + protocol.types + runtime.steer；永不 uses 父单元。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.thread.intf,
  code888.protocol.types,
  code888.runtime.steer;

const
  { fork 上下文继承上限（防 all 爆窗） }
  kForkMaxMsgs = 50;
  { bare 'recent' 缺 N 时的默认条数 }
  kForkDefaultRecent = 5;

type
  TMessageArray = array of TMessage;

  TSubagentFork = (sfNone, sfRecent, sfAll);

  TSubagentRunOpts = record
    Parent: TMessageArray;
    MaxRounds: Integer;      { 0=宿主默认（JSON max_rounds 优先于本字段） }
    Mailbox: TSteerBox;      { nil=无消息通道 }
    Cancel: ICancellationToken; { nil=仅宿主取消 }
    AllowConfirm: Boolean;
    { Wave 4 刀 14：plan 只读模式（JSON mode:"plan" 优先于本字段；写工具
      仅 plans/ 落笔，其余一律拒，见 tools.planmode 纯门） }
    PlanMode: Boolean;
    { Wave 4 刀 15：explore 分级（JSON tier:"explore" 或 mode:"explore" 优先；
      纯侦察：只读工具行，其余一律拒，见 ExploreAllowsTool） }
    ExploreTier: Boolean;
  end;

{ 解析 fork_turns：'none'（默认；非法回落）| 'all' | 'recent:N'（N>0，
  上限 kForkMaxMsgs；bare 'recent' 取默认条数） }
procedure ParseForkTurns(const S: string; out AMode: TSubagentFork;
  out AN: Integer);
{ 种子消息装配（纯函数）：继承上下文只读前缀（重编 sactx 序号 id 防碰撞）
  + 末尾 user prompt（id 'sa0'） }
function BuildSubagentSeedMessages(const APrompt: string;
  const AParent: array of TMessage; AMode: TSubagentFork;
  AN: Integer): TMessageArray;

function DefaultSubagentRunOpts: TSubagentRunOpts;

{ B86：计划审批审计载荷单源（主 turn B68/B69 与子代理编排三消费：
  批准 → (call_id, tool)；拒绝 → (call_id, tool, feedback)。
  字段序与既有落盘形状逐字节一致，转调方只换构造不换文面） }
function PlanAuditPayload(const ACallId, AToolName, AFeedback: string;
  AApproved: Boolean): string;

{ 审批+执行前置单源（与 turn.pas RunOneToolCall 同语义；turn 待迁入防双轨漂移） }
function SubagentConfirmReason(ANeedPolicy: Boolean): string;
function SubagentInvokeNotFoundPart(const ACall: TToolCall): TPart;

{ B69/B81 文面镜像：与 hooks.ConfirmDenyMessage 逐字一致，本层不 trim }
function SubagentDenyText(const AToolName, AFeedback: string): string;
{ P2-91：取消文面单源（子代理取消七分支 + 主 turn 取消比对分支手写同值多写，
  改词须多改；此处中断盒归属叶常量唯一文本环，八分支同词消费，门测同词钉住，
  零新依赖边——subagent/turn/jobs/team 门测既有 subagent 边不动）。 }
const
  kSubagentCancelledText = 'run_agent: cancelled';

implementation

uses
  nextpas.core.json.builder,
  nextpas.core.text.conv;

procedure ParseForkTurns(const S: string; out AMode: TSubagentFork;
  out AN: Integer);
var
  T, NStr: string;
  N64: Int64;
begin
  AMode := sfNone;
  AN := 0;
  T := LowerCase(Trim(S));
  if T = 'all' then
  begin
    AMode := sfAll;
    Exit;
  end;
  if T = 'recent' then
  begin
    AMode := sfRecent;
    AN := kForkDefaultRecent;
    Exit;
  end;
  if (Copy(T, 1, 7) = 'recent:') then
  begin
    NStr := Trim(Copy(T, 8, Length(T) - 7));
    if TryStrToInt(NStr, N64) and (N64 > 0) then
    begin
      AMode := sfRecent;
      if N64 > kForkMaxMsgs then
        AN := kForkMaxMsgs
      else
        AN := Integer(N64);
    end;
  end;
end;

function BuildSubagentSeedMessages(const APrompt: string;
  const AParent: array of TMessage; AMode: TSubagentFork;
  AN: Integer): TMessageArray;
var
  Take, Start, I: Integer;
begin
  Result := nil;
  Take := 0;
  Start := 0;
  case AMode of
    sfAll:
      begin
        Take := Length(AParent);
        if Take > kForkMaxMsgs then
          Take := kForkMaxMsgs;
        Start := Length(AParent) - Take;
      end;
    sfRecent:
      begin
        Take := AN;
        if Take <= 0 then
          Take := 0
        else if Take > kForkMaxMsgs then
          Take := kForkMaxMsgs;
        if Take > Length(AParent) then
          Take := Length(AParent);
        Start := Length(AParent) - Take;
      end;
  end;
  SetLength(Result, Take + 1);
  for I := 0 to Take - 1 do
  begin
    Result[I] := AParent[Start + I];
    Result[I].Id := 'sactx' + IntToStr(I);
  end;
  Result[Take] := MakeTextMessage('sa0', mrUser, APrompt);
end;

function DefaultSubagentRunOpts: TSubagentRunOpts;
begin
  Result := Default(TSubagentRunOpts);
  Result.AllowConfirm := True;
  Result.PlanMode := False;
  Result.ExploreTier := False;
end;

function PlanAuditPayload(const ACallId, AToolName, AFeedback: string;
  AApproved: Boolean): string;
var
  B: IJsonBuilder;
begin
  if AApproved then
    B := JsonBuilder(64)
  else
    B := JsonBuilder(128);
  B.BeginObject;
  B.Key('call_id'); B.Str(ACallId);
  B.Key('tool'); B.Str(AToolName);
  if not AApproved then
  begin
    B.Key('feedback'); B.Str(AFeedback);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function SubagentConfirmReason(ANeedPolicy: Boolean): string;
begin
  if ANeedPolicy then
    Result := 'permission policy requires confirmation'
  else
    Result := 'tool capability requires confirmation';
end;

function SubagentInvokeNotFoundPart(const ACall: TToolCall): TPart;
begin
  Result := MakeToolResultPart(
    MakeToolResultError(ACall.Id, esExecuting, 'tool invoke not found'));
end;

function SubagentDenyText(const AToolName, AFeedback: string): string;
begin
  Result := 'user denied: ' + AToolName;
  if AFeedback <> '' then
    Result := Result + ' (feedback: ' + AFeedback + ')';
end;

end.
