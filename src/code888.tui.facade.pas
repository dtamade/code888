unit code888.tui.facade;

{**
 * TUI — 统一门面：cli 唯一入口，内转 launch 装配。
 * 接口仅主题 Id + LaunchTui；子单元细节下沉 launch 实现内。
 * 薄转发：const 透传，无额外串/数组拷贝。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.theme;

type
  TTuiThemeId = code888.tui.theme.TTuiThemeId;

const
  ttGrokNight = code888.tui.theme.ttGrokNight;
  ttObsidian = code888.tui.theme.ttObsidian;
  ttAtelier = code888.tui.theme.ttAtelier;
  ttCatppuccinMocha = code888.tui.theme.ttCatppuccinMocha;
  ttTokyoNight = code888.tui.theme.ttTokyoNight;

{ TUI 装配入口；ACfgObj 为不透明配置借用（nil=无配置），所有权移交 Launch 消费并释放。 }
function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject = nil): Integer;

implementation

uses
  code888.tui.launch;

function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject): Integer;
begin
  Result := code888.tui.launch.LaunchTui(AThemeId, ACfgObj);
end;

end.
