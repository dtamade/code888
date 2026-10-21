unit code888.tui.facade;

{**
  TUI 统一门面：cli 唯一入口，内转 launch 装配。
  接口仅主题 Id + LaunchTui；子单元细节下沉 launch 实现内。
  薄转发：const 透传，无额外串/数组拷贝。

  t08 内外边界：公开面仅 LaunchTui + 窄面（主题 Id/常量/TConfig）；
  白名单 uses 仅 config/launch/port/theme 四族（2026-09-28 实测；
  t08 门测是允许式，另含 loop/app 前缀）；
  禁 render/session/cells/tree/scrollback/blockrender/complete/dirty 深直调；
  装配细节经 launch 内聚，facade 不直引（门测见 tests/tui/test_runner）。
 }

{$mode objfpc}{$H+}

interface

uses
  code888.config,
  code888.tui.theme,
  code888.tui.port;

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
{ P2-15 tui 跟随链路覆盖入口（与 LaunchTui 同装配；AUdsSock 为 `--uds`
  显式路径原文（''=缺省决议），trim/空判由 `TuiUdsResolveSock` 单源收敛；
  薄转发：const 透传，无额外串/数组拷贝。
  T-14：ASessionId 为 `-r <id> tui` 恢复目标（''=新建）；首装经后台
  装载口完成，首帧不等会话 I/O。 }
function LaunchTuiSock(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AUdsSock: string; const AAddr: string = ''; APort: UInt16 = 0;
  const AModel: string = ''; const AEffort: string = '';
  const ASessionId: string = ''): Integer;
{ P2-30 tui 跟随 TCP 臂入口（与 LaunchTuiSock 同装配；`--addr/--port`
  显式远端（须双给，调用方 ParseTuiOptions 已裁决）；薄转发同形）。
  T-23：AModel/AEffort 为 CLI 显式选择（''=沿会话/配置缺省）。
  T-14：ASessionId 为 `-r <id> tui` 恢复目标。 }
function LaunchTuiTcp(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AAddr: string; APort: UInt16; const AModel: string = '';
  const AEffort: string = ''; const ASessionId: string = ''): Integer;

implementation

uses
  code888.tui.launch;

function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject): Integer;
begin
  Result := code888.tui.launch.LaunchTui(AThemeId, ACfgObj);
end;

function LaunchTuiSock(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AUdsSock: string; const AAddr: string; APort: UInt16;
  const AModel: string; const AEffort: string;
  const ASessionId: string): Integer;
begin
  Result := code888.tui.launch.LaunchTuiSock(AThemeId, ACfgObj, AUdsSock,
    AAddr, APort, AModel, AEffort, ASessionId);
end;

function LaunchTuiTcp(const AThemeId: TTuiThemeId; const ACfgObj: TObject;
  const AAddr: string; APort: UInt16; const AModel: string;
  const AEffort: string; const ASessionId: string): Integer;
begin
  Result := code888.tui.launch.LaunchTuiTcp(AThemeId, ACfgObj, AAddr, APort,
    AModel, AEffort, ASessionId);
end;

end.
