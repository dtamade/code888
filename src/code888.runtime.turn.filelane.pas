unit code888.runtime.turn.filelane;
{**
 * turn 工具 lane 准入叶（D 章 T1 全通道 + E3 文件双门 + T3 有界等待）。
 * 非 agent 工具先经 SchedChannelOf 定通道，再占该通道运行位：
 * file 通道叠加同路径锁（双门），exec/net/media/meta 为单门；
 * run_agent 永不到此（turn 内早退走 agent lane）。
 * Acquire 占位、Release 归还，跨 RunOneToolCall 调用对；拒绝具名
 * esExecuting 错 part + hook，不进 Invoke。
 * 等待一律有界（kSchedTurnEnterTimeoutMs，取消令牌可打断），超时/
 * 取消具名拒绝并归还已占位，不钉死 turn worker。
 * 宿主能力经显参注入（门/表/取消令牌/钩子桥），永不反指 runtime.turn。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.thread.intf,
  nextpas.core.json.value,
  code888.protocol,
  code888.hooks,
  code888.runtime.sched,
  code888.tools.flock,
  code888.tools.registry,
  code888.tools.truncate;

type
  { 通道占位三元（Acquire 占位，Release 归还；GateChannel 为实际占位通道，
    file=双门其余=单门，Release 据此归还——通道与占位一一对应） }
  TTurnFileLane = record
    GateHeld: Boolean;
    GateChannel: TSchedChannel;
    PathHeld: string;
    PathMode: TPathLockMode;
  end;

  { 钩子桥（TProcSegment 同形 plain-proc + ctx，无 of object） }
  TFileLaneHookFn = procedure(AHookCtx: Pointer; AType: THookType;
    const AKind, APayload: string);

{ True=两席位已占，调用方须 FileLaneRelease；False=已落具名错 part。
  AChannel 恒为解析通道（成功/拒绝皆有效，供调用方审计）；
  ARefusal 成功即 ''，拒绝即具名原因（门/锁），调用方落 sched_shed 轨。
  ASpec 为 PrepareToolCall 已解析的真身规格（Class_/SideEffect 定通道；
  调用方必传真身，不在此二次查表——单源防漂移）。 }
function FileLaneAcquire(var ALane: TTurnFileLane; const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; AGate: TSchedGate;
  ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  out APart: TPart; out AChannel: TSchedChannel; out ARefusal: string): Boolean;
procedure FileLaneRelease(var ALane: TTurnFileLane; AGate: TSchedGate;
  ATbl: TPathLockTable);

implementation

function FileLaneAcquire(var ALane: TTurnFileLane; const ACall: TToolCall;
  const ASpec: TToolSpec; const AInput: TJsonValue; AGate: TSchedGate;
  ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  out APart: TPart; out AChannel: TSchedChannel; out ARefusal: string): Boolean;
var
  Ch: TSchedChannel;
  Mode: TPathLockMode;
  Kind: TPathExtractKind;
  LockPath: string;
  GateReason, LockReason: string;
  GateHeld: Boolean;
  ToolRes: TToolResult;
begin
  Result := False;
  APart := Default(TPart);
  AChannel := scFile;
  ARefusal := '';
  ALane.GateHeld := False;
  ALane.GateChannel := scFile;
  ALane.PathHeld := '';
  { T1：调用方传入的真身规格定通道（名例外 + SideEffect 主判 + class 回落；
    与 PrepareToolCall 同一 ASpec，无二次查表漂移）。 }
  Ch := SchedChannelOf(ACall.Name, ASpec.Class_, ASpec.SideEffect);
  AChannel := Ch;
  GateHeld := False;
  { 通道位（各进各 lane；无路径工具同样占通道位，防通道超配）。
    T3：有界等待（与 turn 提交通道同源 30s，取消可打断；超时具名拒绝）。 }
  if AGate <> nil then
  begin
    if AGate.Enter(Ch, 1, kSchedTurnEnterTimeoutMs, ACancel, GateReason) <> sdRun then
    begin
      ARefusal := GateReason;
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, GateReason);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      if Assigned(AHook) then
        AHook(AHookCtx, htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
    GateHeld := True;
    ALane.GateHeld := True;
    ALane.GateChannel := Ch;
  end;
  { 同路径锁（仅 file 通道有路径工具；无路径/提取失败跳过；
    非 file 通道不进路径锁——通道拒绝更不进锁）。
    T3：路径等待同源有界，拒绝时归还通道位。 }
  Kind := PathExtractKindOf(ACall.Name);
  LockPath := '';
  if Ch = scFile then
  begin
    if Kind = pekSingle then
      LockPath := PathExtractSingle(AInput)
    else if Kind = pekPatchFirst then
      LockPath := PathExtractPatchFirst(AInput);
  end;
  if (LockPath <> '') and (ATbl <> nil) then
  begin
    { 锁模式取自同一 ASpec（只读共享/写独占；与通道判定同源）。 }
    Mode := PathLockModeOf(ACall.Name, not ASpec.Capabilities.IsReadOnly);
    if ATbl.Acquire(LockPath, Mode, kSchedTurnEnterTimeoutMs, ACancel,
      LockReason) <> pldHold then
    begin
      ARefusal := LockReason;
      if GateHeld then
      begin
        AGate.Leave(Ch, 1);
        ALane.GateHeld := False;
      end;
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, LockReason);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      if Assigned(AHook) then
        AHook(AHookCtx, htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
    ALane.PathHeld := LockPath;
    ALane.PathMode := Mode;
  end;
  Result := True;
end;

procedure FileLaneRelease(var ALane: TTurnFileLane; AGate: TSchedGate;
  ATbl: TPathLockTable);
begin
  if ALane.PathHeld <> '' then
  begin
    if ATbl <> nil then
      ATbl.Release(ALane.PathHeld, ALane.PathMode);
    ALane.PathHeld := '';
  end;
  if ALane.GateHeld then
  begin
    if AGate <> nil then
      AGate.Leave(ALane.GateChannel, 1);
    ALane.GateHeld := False;
  end;
end;

end.
