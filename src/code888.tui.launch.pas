unit code888.tui.launch;

{**
 * M13 S23 — TUI 装配点（主程序 --tui 入口）。
 *
 * 只做装配，无业务逻辑：主题 → 会话 → 运行时桥 → 事件循环。
 * 事件循环/快照协议见 docs/tui/EVENTLOOP.md。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.config,
  code888.tui.theme;

{ M13 S23: TUI 装配入口；ACfg 可选（cli 移交；nil=无配置）。
  config 由 LaunchTui 消费（TRuntimeBridge 内 ApplyConfig），末尾释放。 }
function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig = nil): Integer;

implementation

uses
  nextpas.core.fs,
  nextpas.core.tui.app,
  nextpas.core.tui.terminal,
  code888.session,
  code888.tui.session,
  code888.tui.runtimeport,
  code888.tui.loop;

function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig): Integer;
var
  Th: TTuiTheme;
  Sess: TuiSession;
  Br: TRuntimeBridge;
  Lp: TuiAppLoop;
  LO: TTerminalOptions;
begin
  Th := TuiThemeBuild(AThemeId);
  Sess := TuiSession.Create(Th);
  Br := TRuntimeBridge.Create(Code888Home, GetCwd, ACfg);
  try
    Lp := TuiAppLoop.Create(Sess, Br, Th);
    try
      { S38+：请求 DECSET 2004 bracketed paste——终端粘贴整包落地
        （core 默认 off；开启后粘贴不再逐字符触发快捷键） }
      LO := Lp.TerminalOptions;
      LO.BracketedPaste := True;
      Lp.TerminalOptions := LO;
      Lp.Run;
    finally
      Lp.Free;
    end;
  finally
    Br.Free;
    Sess.Free;
  end;
  { config 消费完毕（TRuntimeBridge 各 NewBound 已读）；cli 移交后不再持有 }
  ACfg.Free;
  Result := 0;
end;

end.