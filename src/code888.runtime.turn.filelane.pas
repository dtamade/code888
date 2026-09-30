unit code888.runtime.turn.filelane;
{**
 * turn 文件 lane 协议叶（E3 双门：file 通道位 + 同路径锁）。
 * Acquire 占位、Release 归还，跨 RunOneToolCall 调用对；拒绝具名
 * esExecuting 错 part + hook，不进 Invoke。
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
  { 双门持有三元（Acquire 占位，Release 归还） }
  TTurnFileLane = record
    GateHeld: Boolean;
    PathHeld: string;
    PathMode: TPathLockMode;
  end;

  { 钩子桥（TProcSegment 同形 plain-proc + ctx，无 of object） }
  TFileLaneHookFn = procedure(AHookCtx: Pointer; AType: THookType;
    const AKind, APayload: string);

{ True=两席位已占，调用方须 FileLaneRelease；False=已落具名错 part。 }
function FileLaneAcquire(var ALane: TTurnFileLane; const ACall: TToolCall;
  const AInput: TJsonValue; AGate: TSchedGate; ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  out APart: TPart): Boolean;
procedure FileLaneRelease(var ALane: TTurnFileLane; AGate: TSchedGate;
  ATbl: TPathLockTable);

implementation

function FileLaneAcquire(var ALane: TTurnFileLane; const ACall: TToolCall;
  const AInput: TJsonValue; AGate: TSchedGate; ATbl: TPathLockTable;
  ACancel: ICancellationToken; AHook: TFileLaneHookFn; AHookCtx: Pointer;
  out APart: TPart): Boolean;
var
  Ch: TSchedChannel;
  Mode: TPathLockMode;
  Kind: TPathExtractKind;
  LockPath: string;
  GateReason, LockReason: string;
  GateHeld: Boolean;
  Spec: TToolSpec;
  ToolRes: TToolResult;
begin
  Result := False;
  APart := Default(TPart);
  ALane.GateHeld := False;
  ALane.PathHeld := '';
  Ch := SchedChannelOf(ACall.Name, pcRead, seFilesystem);
  GateHeld := False;
  { 通道位（file 通道；无路径工具同样占通道位，防通道超配） }
  if (Ch = scFile) and (AGate <> nil) then
  begin
    if AGate.Enter(scFile, 1, -1, ACancel, GateReason) <> sdRun then
    begin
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
  end;
  { 同路径锁（仅 file 通道有路径工具；无路径/提取失败跳过） }
  Kind := PathExtractKindOf(ACall.Name);
  LockPath := '';
  if Kind = pekSingle then
    LockPath := PathExtractSingle(AInput)
  else if Kind = pekPatchFirst then
    LockPath := PathExtractPatchFirst(AInput);
  if (LockPath <> '') and (ATbl <> nil) then
  begin
    if RegistryFindSpec(ACall.Name, Spec) then
      Mode := PathLockModeOf(ACall.Name, not Spec.Capabilities.IsReadOnly)
    else
      Mode := PathLockModeOf(ACall.Name, False);
    if ATbl.Acquire(LockPath, Mode, -1, ACancel, LockReason) <> pldHold then
    begin
      if GateHeld then
      begin
        AGate.Leave(scFile, 1);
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
      AGate.Leave(scFile, 1);
    ALane.GateHeld := False;
  end;
end;

end.
