unit code888.permission.policy;
{**
 * permission.policy — F01 权限模式与规则来源词表（纯数据，无 IO）。
 * 模式是显式安全边界（manual/acceptEdits/plan/dontAsk/bypass/auto）；
 * 来源用于同效果规则的解释与稳定排序：requirements > managed > user >
 * project > session。本单元不被 workspace.permission 反向依赖（叶）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.shared.permissionprofile;

type
  { 0 值 pmUnspecified = 未配置，保持 0.2.0 profile 行为（迁移安全）。
    auto = manual + 可选 reviewer（reviewer 默认关，本版不自动放行）。 }
  TPermissionMode = (
    pmUnspecified,
    pmManual,
    pmAcceptEdits,
    pmPlan,
    pmDontAsk,
    pmBypass,
    pmAuto
  );

  { 规则来源。0 值 = 旧配置/旧测试未标注（按 user 处理，保持兼容）。 }
  TPermRuleSource = (
    prsUnspecified,
    prsSession,
    prsProject,
    prsUser,
    prsManaged,
    prsRequirements
  );

{ 词面解析（大小写不敏感；空=Unspecified；未知=fail-closed manual；
  `accept-edits`/`acceptedits`、`dont-ask`/`dontask`、`bypass` 同义）。 }
function ParsePermissionMode(const S: string): TPermissionMode;
function PermissionModeToStr(const AMode: TPermissionMode): string;
{ 旧 profile → 等价模式（仅用于迁移提示/explain，不改变未配置行为）：
  read-only→plan（写/执行/网络全拒），workspace→manual，full-access→bypass？}
function LegacyProfileMode(const AProfile: TPermissionProfile): TPermissionMode;

function ParsePermRuleSource(const S: string): TPermRuleSource;
function PermRuleSourceToStr(const ASource: TPermRuleSource): string;
{ 同效果冲突时的来源优先级（数值大者胜）；Unspecified 视作 user。 }
function PermRuleSourcePriority(const ASource: TPermRuleSource): Integer;
{ 规则来源是否允许被项目层自动放宽（只有 user/managed/requirements 可写 allow；
  session 是显式用户动作，project 必须经接受清单）。 }
function PermRuleSourceCanWiden(const ASource: TPermRuleSource): Boolean;

implementation

function ParsePermissionMode(const S: string): TPermissionMode;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = '' then
    Result := pmUnspecified
  else if (L = 'manual') or (L = 'ask') then
    Result := pmManual
  else if (L = 'accept-edits') or (L = 'acceptedits') or (L = 'accept_edits') then
    Result := pmAcceptEdits
  else if (L = 'plan') or (L = 'read-only') then
    Result := pmPlan
  else if (L = 'dont-ask') or (L = 'dontask') or (L = 'dont_ask') then
    Result := pmDontAsk
  else if (L = 'bypass') or (L = 'bypass-permissions') then
    Result := pmBypass
  else if (L = 'auto') then
    Result := pmAuto
  else
    Result := pmManual;  { fail-closed：坏值不静默放宽 }
end;

function PermissionModeToStr(const AMode: TPermissionMode): string;
begin
  case AMode of
    pmUnspecified: Result := 'unspecified';
    pmManual: Result := 'manual';
    pmAcceptEdits: Result := 'accept-edits';
    pmPlan: Result := 'plan';
    pmDontAsk: Result := 'dont-ask';
    pmBypass: Result := 'bypass';
    pmAuto: Result := 'auto';
  end;
end;

function LegacyProfileMode(const AProfile: TPermissionProfile): TPermissionMode;
begin
  case AProfile of
    ppReadOnly: Result := pmPlan;
    ppWorkspace: Result := pmManual;
    ppFullAccess: Result := pmManual;
    else Result := pmUnspecified;
  end;
end;

function ParsePermRuleSource(const S: string): TPermRuleSource;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = '' then
    Result := prsUnspecified
  else if L = 'session' then
    Result := prsSession
  else if L = 'project' then
    Result := prsProject
  else if L = 'user' then
    Result := prsUser
  else if L = 'managed' then
    Result := prsManaged
  else if L = 'requirements' then
    Result := prsRequirements
  else
    Result := prsUnspecified;
end;

function PermRuleSourceToStr(const ASource: TPermRuleSource): string;
begin
  case ASource of
    prsSession: Result := 'session';
    prsProject: Result := 'project';
    prsUser: Result := 'user';
    prsManaged: Result := 'managed';
    prsRequirements: Result := 'requirements';
    else Result := 'unspecified';
  end;
end;

function PermRuleSourcePriority(const ASource: TPermRuleSource): Integer;
begin
  case ASource of
    prsRequirements: Result := 5;
    prsManaged: Result := 4;
    prsUser, prsUnspecified: Result := 3;
    prsProject: Result := 2;
    prsSession: Result := 1;
    else Result := 0;
  end;
end;

function PermRuleSourceCanWiden(const ASource: TPermRuleSource): Boolean;
begin
  Result := ASource in [prsUnspecified, prsUser, prsManaged, prsRequirements,
    prsSession];
end;

end.
