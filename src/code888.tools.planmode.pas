{**
 * tools.planmode — plan 只读模式工具门（Wave 4 刀 14）。
 *
 * run_agent `mode:"plan"` 的子代理只允许侦察与落笔：只读工具 +
 * plan/todo/question/plan_exit 工作流工具 + plans/ 目录下 WriteFile；
 * 其余（Exec / ApplyPatch / 他处 WriteFile / run_agent 嵌套）一律拒绝。
 * 纯决策（输入 JSON 只读 path 键），执行由 runtime.subagent 在裁决后调用。
 *
 * 对照 opencode plan mode（借只读 + plans 目录除外义；Exec 在 plan 内
 * 全禁——无路径域可证只读，不断言半只读）+ codex Guardian（借高风险设防
 * 义；拒其本地策略表——本仓高风险复核走第二模型，见 tools.exec D35 门）。
 *}

{$I nextpas.core.settings.inc}

unit code888.tools.planmode;

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

{ plan 模式落笔目录（WriteFile 相对路径归一后此前缀放行） }
const
  PLAN_WRITE_PREFIX = 'plans/';{ plan 模式是否允许该工具调用（纯函数；AReason 为拒绝理由，允许时为空）。
  允许：IsReadOnly 工具（run_agent 除外，禁嵌套）+ plan/todo/question/
  plan_exit + plans/ 下 WriteFile。未知工具（spec 名空）一律拒绝。 }
function PlanModeAllowsTool(const AToolName: string; const ASpec: TToolSpec;
  const AInputJson: string; out AReason: string): Boolean;

{ WriteFile 相对路径是否落在 plans/ 下（大小写不敏感，斜杠归一） }
function PlanWritePathAllowed(const APath: string): Boolean;

{ Wave 4 刀 15：explore 分级只读门（纯函数；比 plan 更严——纯侦察：
  IsReadOnly 工具放行（run_agent 除外），其余一律拒绝，
  含 plan/todo/question 落笔与 plans/ 例外） }
function ExploreAllowsTool(const AToolName: string; const ASpec: TToolSpec;
  out AReason: string): Boolean;

implementation

function PlanWritePathAllowed(const APath: string): Boolean;
var
  P: string;
  I: Integer;
begin
  P := LowerCase(APath);
  for I := 1 to Length(P) do
    if P[I] = '\' then
      P[I] := '/';
  while (Length(P) > 0) and (P[1] = '/') do
    Delete(P, 1, 1);
  Result := (P = 'plans') or (Copy(P, 1, Length(PLAN_WRITE_PREFIX)) = PLAN_WRITE_PREFIX);
end;

function PlanInputPath(const AInputJson: string): string;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := '';
  if not TryJsonParse(AInputJson, Doc) then
    Exit;
  if not Assigned(Doc) or not Doc.Root.IsObject then
    Exit;
  V := Doc.Root.ObjectGet('path');
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function PlanModeAllowsTool(const AToolName: string; const ASpec: TToolSpec;
  const AInputJson: string; out AReason: string): Boolean;
begin
  AReason := '';
  Result := False;
  if AToolName = '' then
  begin
    AReason := 'plan mode: unknown tool denied';
    Exit;
  end;
  { 嵌套子代理在 plan 内无意义（深度 1 已由编排侧剔除，此处纵深拒绝） }
  if AToolName = TOOL_RUN_AGENT then
  begin
    AReason := 'plan mode: nested run_agent denied (read-only scout)';
    Exit;
  end;
  { plan 工作流工具：落笔计划/待办/反问/退出问询 }
  if (AToolName = TOOL_PLAN) or (AToolName = TOOL_TODO) or
    (AToolName = TOOL_QUESTION) or (AToolName = TOOL_PLAN_EXIT) then
  begin
    Result := True;
    Exit;
  end;
  { 只读工具：侦察自由 }
  if ASpec.Capabilities.IsReadOnly then
  begin
    Result := True;
    Exit;
  end;
  { plans/ 落笔例外：起草文档不算污染工作树 }
  if AToolName = TOOL_WRITEFILE then
  begin
    if PlanWritePathAllowed(PlanInputPath(AInputJson)) then
    begin
      Result := True;
      Exit;
    end;
    AReason := 'plan mode: WriteFile outside plans/ denied (read-only scout)';
    Exit;
  end;
  AReason := 'plan mode: ' + AToolName + ' denied (read-only scout)';
end;

function ExploreAllowsTool(const AToolName: string; const ASpec: TToolSpec;
  out AReason: string): Boolean;
begin
  AReason := '';
  Result := False;
  if AToolName = '' then
  begin
    AReason := 'explore: unknown tool denied';
    Exit;
  end;
  if AToolName = TOOL_RUN_AGENT then
  begin
    AReason := 'explore: nested run_agent denied (read-only scout)';
    Exit;
  end;
  if ASpec.Capabilities.IsReadOnly then
  begin
    Result := True;
    Exit;
  end;
  AReason := 'explore: ' + AToolName + ' denied (read-only scout)';
end;

end.
