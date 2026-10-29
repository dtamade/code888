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
  Result := PermissionProfileToStr(ProfileP);
end;

function ResolveProjectRoots(const ACfg: TConfig): TStringArray;
begin
  Result := nil;
  if ACfg = nil then
    Exit;
  Result := ACfg.GetStrArray('session.project_roots');
end;

end.
