unit code888.tui.facade;

{**
 * TUI — 统一门面（facade）：装配点唯一公开入口。
 *
 * 收口前 launch/cli 直引 theme/app/app.status/session/runtimeport/loop/terminal
 * 等子单元，public 面过度暴露。
 * 收口后：本门面聚合 TUI 装配面（主题/会话/桥/循环/端口/状态行解析/
 * 终端守卫/折叠 Id），launch 与外部调用方只用本单元。
 * 装配实现仍在 launch（消费本门面，不被本门面引用，无循环依赖）。
 * 命名注记：不用 code888.tui——FPC 禁止子单元引用与其点分前缀同名的单元
 * （code888.tui.launch uses code888.tui 报 Duplicate identifier），故取
 * 同级名 facade（先例：code888.tools.fs uses code888.tools.base）。
 * 薄转发：类型别名 + inline 透传，零拷贝（无额外串/数组拷贝）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.theme,
  code888.tui.app.status,
  code888.tui.session,
  code888.tui.port,
  code888.tui.loop,
  code888.tui.runtimeport,
  code888.tui.terminal,
  code888.tui.foldpersist;

type
  TTuiTheme = code888.tui.theme.TTuiTheme;
  TTuiThemeId = code888.tui.theme.TTuiThemeId;
  TuiSession = code888.tui.session.TuiSession;
  TuiAppLoop = code888.tui.loop.TuiAppLoop;
  TRuntimeBridge = code888.tui.runtimeport.TRuntimeBridge;
  IRuntimePort = code888.tui.port.IRuntimePort;
  TStreamPhase = code888.tui.port.TStreamPhase;
  TTuiWorkspaceInfo = code888.tui.port.TTuiWorkspaceInfo;
  TTuiTerminalGuard = code888.tui.terminal.TTuiTerminalGuard;
  TuiFoldIdArray = code888.tui.foldpersist.TuiFoldIdArray;
  TStatusLineMode = code888.tui.app.status.TStatusLineMode;
  TStatusLineItem = code888.tui.app.status.TStatusLineItem;
  TStatusLineItemArray = code888.tui.app.status.TStatusLineItemArray;
  TClipboardSetting = code888.tui.app.status.TClipboardSetting;
  TTuiStatusInfo = code888.tui.app.status.TTuiStatusInfo;

const
  csAuto = code888.tui.app.status.csAuto;
  csOsc52 = code888.tui.app.status.csOsc52;
  csExternal = code888.tui.app.status.csExternal;
  csOff = code888.tui.app.status.csOff;
  ttGrokNight = code888.tui.theme.ttGrokNight;
  ttObsidian = code888.tui.theme.ttObsidian;
  ttAtelier = code888.tui.theme.ttAtelier;
  ttCatppuccinMocha = code888.tui.theme.ttCatppuccinMocha;
  ttTokyoNight = code888.tui.theme.ttTokyoNight;

function TuiThemeBuild(AId: TTuiThemeId): TTuiTheme; inline;
function ParseStatusLineMode(const AValue: string): TStatusLineMode; inline;
function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;
function ClampStatusPadding(AValue: Integer): Integer; inline;
function ParseClipboardSetting(const AValue: string): TClipboardSetting; inline;

implementation

function TuiThemeBuild(AId: TTuiThemeId): TTuiTheme;
begin
  Result := code888.tui.theme.TuiThemeBuild(AId);
end;

function ParseStatusLineMode(const AValue: string): TStatusLineMode;
begin
  Result := code888.tui.app.status.ParseStatusLineMode(AValue);
end;

function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;
begin
  Result := code888.tui.app.status.ParseStatusLineItems(AValues);
end;

function ClampStatusPadding(AValue: Integer): Integer;
begin
  Result := code888.tui.app.status.ClampStatusPadding(AValue);
end;

function ParseClipboardSetting(const AValue: string): TClipboardSetting;
begin
  Result := code888.tui.app.status.ParseClipboardSetting(AValue);
end;

end.
