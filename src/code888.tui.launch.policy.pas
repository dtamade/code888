unit code888.tui.launch.policy;

{**
 * TUI 装配策略（t12）：信任档位确认、生效档位解析与显式登记根解析。
 *
 * launch 只做只读装配；权限确认与 config 读取下沉至此，由 tui 侧消费。
 * TUI-local：profile 词面直取 shared.permissionprofile（T-51b 下沉；
 * 本叶不再拉入 workspace.permission 裁决单元）。
 * 零拷贝：const 透传；异常路径无资源需终结。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.config,
  code888.shared.permissionprofile;

type
  { 读行回调（门测注入；nil=core StdInReadLine） }
  TReadLineCallback = function(const AMaxLen: SizeUInt): string;
  { launch 兼容别名（同类型，避免 launch 直引 permission 单元） }
  TLaunchTrustedProfile = TPermissionProfile;

{ 信任档位启动确认：workspace/full-access 需 y/N 确认；
  确认(y/Y/yes) → 原档位；拒绝/EOF/空 → ppReadOnly；
  非信任档位 → 原样且不读行。 }
function ConfirmTrustedProfile(const AProfile: TPermissionProfile;
  const AReadLine: TReadLineCallback = nil): TPermissionProfile;

{ 生效档位覆盖串（直传桥构造；ACfg 借用不 owns，不释放）。 }
function ResolveTrustedProfileOverride(const ACfg: TConfig;
  const AReadLine: TReadLineCallback = nil): string;

{ K93 显式登记根（config `session.project_roots` 数组键通道，exec_allowlist
  同款；nil/缺键/空表即空数组，去重交注册表构建期；ACfg 借用不 owns）。 }
function ResolveProjectRoots(const ACfg: TConfig): TStringArray;

{ R-B16：TUI 启动 profile 提示（不改裁决，只让真人知道怎么解）。
  未配置（unspecified）→ 工具调用逐次确认；read-only → 写/执行/网络整类拒。
  空串 = 无需提示（workspace/full-access）。AProfileStr 取
  ResolveTrustedProfileOverride 的返回串（非法名 fail-closed 按 read-only 提示）。 }
function TuiProfileHintText(const AProfileStr: string): string;

{ R-B22：信任档（workspace/full-access）下 tools.exec_allowlist 为空时，
  Exec 全部被拒（StrategyExec 的空表=全 deny）。启动告知配置键，避免
  「配了 full-access 还是不能跑命令」的困惑。空串 = 无需提示。 }
function TuiExecAllowlistHintText(const AProfileStr: string;
  AAllowlistEmpty: Boolean): string;

{ R-B27b：allowlist「显式配置为空」判定单源。AOrigin='default' = 未配置
  （含 ACfgObj=nil 的全新机器），不提示；只有显式配置了空表才提示。 }
function TuiAllowlistExplicitEmpty(const AOrigin: string;
  ACount: Integer): Boolean;

implementation

uses
  nextpas.core.io,
  nextpas.core.text.conv;

function ConfirmTrustedProfile(const AProfile: TPermissionProfile;
  const AReadLine: TReadLineCallback): TPermissionProfile;
var
  L: string;
begin
  if (AProfile <> ppWorkspace) and (AProfile <> ppFullAccess) then
    Exit(AProfile);
  if AReadLine = nil then
    L := StdInReadLine(64)
  else
    L := AReadLine(64);
  L := Trim(L);
  if (L = 'y') or (L = 'Y') or (L = 'yes') or (L = 'YES') then
    Exit(AProfile);
  Exit(ppReadOnly);
end;

function ResolveTrustedProfileOverride(const ACfg: TConfig;
  const AReadLine: TReadLineCallback): string;
var
  OrigP, ProfileP: TPermissionProfile;
begin
  if ACfg = nil then
    OrigP := ppUnspecified
  else
    OrigP := ParsePermissionProfile(ACfg.GetStr('permission.profile'));
  if OrigP in [ppWorkspace, ppFullAccess] then
  begin
    WriteLn('permission.profile=', PermissionProfileToStr(OrigP),
      '（信任档位：write/meta 免确认）');
    ProfileP := ConfirmTrustedProfile(OrigP, AReadLine);
    if ProfileP = ppReadOnly then
      WriteLn('确认被拒绝，已降级为 read-only（fail-closed）');
  end
  else
    ProfileP := OrigP;
  { R-B30：ppUnspecified 必须回空 override，不能把 'unspecified' 传下去——
    runtime ConfigureAssembly 见空串会回落 config 提取（仍是 ppUnspecified）；
    而 ParsePermissionProfile('unspecified') 会按非法值 fail-closed 成
    read-only，导致无配置首启把写/执行整类拒掉、审计 ProfileDeprecated 也错。
    空串同时让 TuiProfileHintText 走 unspecified 分支。 }
  if ProfileP = ppUnspecified then
    Result := ''
  else
    Result := PermissionProfileToStr(ProfileP);
end;

function ResolveProjectRoots(const ACfg: TConfig): TStringArray;
begin
  Result := nil;
  if ACfg = nil then
    Exit;
  Result := ACfg.GetStrArray('session.project_roots');
end;

function TuiProfileHintText(const AProfileStr: string): string;
var
  P: TPermissionProfile;
begin
  { PermissionProfileToStr 会产出 'unspecified'，但 ParsePermissionProfile
    只认用户配置名（'unspecified' 属未知 → fail-closed read-only）——这里先做
    往返识别，避免把「未配置」误报成「read-only」；其余仍交 Parse fail-closed。 }
  if (AProfileStr = '') or (AProfileStr = 'unspecified') then
    P := ppUnspecified
  else
    P := ParsePermissionProfile(AProfileStr);
  case P of
    ppUnspecified:
      { R-B30：措辞与真实矩阵对齐——未配置时 read/meta 逐次确认，
        write/exec/net 是整类拒绝（不是“所有工具都会问一次”）。 }
      Result := 'permission.profile not configured; read/meta ask for ' +
        'confirmation per call, write/exec/net are denied (set ' +
        'permission.profile=workspace|full-access in config and restart TUI)';
    ppReadOnly:
      Result := 'permission.profile=read-only; write/exec/net are denied ' +
        '(set permission.profile=workspace|full-access in config and restart TUI)';
    else
      Result := '';
  end;
end;

function TuiAllowlistExplicitEmpty(const AOrigin: string;
  ACount: Integer): Boolean;
begin
  Result := (AOrigin <> 'default') and (ACount = 0);
end;

function TuiExecAllowlistHintText(const AProfileStr: string;
  AAllowlistEmpty: Boolean): string;
var
  P: TPermissionProfile;
begin
  if not AAllowlistEmpty then
    Exit('');
  if (AProfileStr = '') or (AProfileStr = 'unspecified') then
    P := ppUnspecified
  else
    P := ParsePermissionProfile(AProfileStr);
  if P in [ppWorkspace, ppFullAccess] then
    Result := 'tools.exec_allowlist is empty; Exec calls will be denied ' +
      '(add command names in config and restart TUI)'
  else
    Result := '';
end;

end.
