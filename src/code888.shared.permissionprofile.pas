unit code888.shared.permissionprofile;

{**
 * 权限档位词面共享单源（T-51b）。
 *
 * `permission.profile` 的枚举与纯 parse/format 原寄居 workspace.permission；
 * TUI 装配叶 `tui.launch.policy` 需要该词面，却不应把整个裁决单元拉进
 * core-base 叶。T-51b 将词面下沉本底座单元，workspace.permission 保留
 * 同名别名 + 一行转发（公开面零变化），launch.policy 直取本单元。
 *
 * 纯数据 + 纯函数，无 IO。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

type
  { D-Deep7: 顶层权限档位（纯数据；TOML `permission.profile` 注入）。
    ppUnspecified（0 值，未启用）：保持旧语义——Trusted 原样、各策略照旧。
    显式档位主导 Ctx.Trusted：read-only→false（一切 need_confirm）；
    workspace/full-access→true（信任免除确认）。见 Decide 分支。 }
  TPermissionProfile = (ppUnspecified, ppReadOnly, ppWorkspace, ppFullAccess);

{ D-Deep7: 解析 profile 词面——''/空 → ppUnspecified（未启用）；
  'read-only' / 'workspace' / 'full-access'（大小写不敏感）→ 对应档；
  其他 → ppReadOnly（fail-closed 降级，对照 codex 违禁回落 read_only） }
function ParsePermissionProfile(const S: string): TPermissionProfile;
function PermissionProfileToStr(const AProfile: TPermissionProfile): string;

implementation

uses
  nextpas.core.text.conv;

function ParsePermissionProfile(const S: string): TPermissionProfile;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = '' then
    Result := ppUnspecified
  else if L = 'read-only' then
    Result := ppReadOnly
  else if L = 'workspace' then
    Result := ppWorkspace
  else if L = 'full-access' then
    Result := ppFullAccess
  else
    Result := ppReadOnly;  { fail-closed：非法值降级最严档 }
end;

function PermissionProfileToStr(const AProfile: TPermissionProfile): string;
begin
  case AProfile of
    ppUnspecified: Result := 'unspecified';
    ppReadOnly: Result := 'read-only';
    ppWorkspace: Result := 'workspace';
    ppFullAccess: Result := 'full-access';
  end;
end;

end.
