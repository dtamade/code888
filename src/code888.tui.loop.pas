unit code888.tui.loop;

{**
 * M13 S8 — TuiAppLoop：真终端主循环（core TApp 集成）。
 *
 * 薄胶水，无业务逻辑：
 *   1. OnInit —— 建立会话/布局初始状态
 *   2. Render —— 把 TuiSession 画进 TFrame.Buffer
 *   3. HandleEvent —— TEvent → TuiSession.ApplyEvent → TTuiEffect → IRuntimePort
 *   4. OnTick —— 空闲刷新（S9 接 runtime 快照轮询；现为 no-op）
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.port,
  code888.tui.app;

type
  TuiAppLoop = class(TApp)
  private
    FSession: TuiSession;
    FPort: IRuntimePort;
    FTheme: TTuiTheme;
    function EffectToPort(const E: TTuiEffect): Boolean;
  protected
    procedure OnInit; override;
    procedure Render(var Frame: TFrame); override;
    procedure HandleEvent(const Ev: TEvent); override;
    procedure OnTick; override;
  public
    constructor Create(ASession: TuiSession; APort: IRuntimePort;
      const ATheme: TTuiTheme);
  end;

implementation

constructor TuiAppLoop.Create(ASession: TuiSession; APort: IRuntimePort;
  const ATheme: TTuiTheme);
begin
  inherited Create;
  FSession := ASession;
  FPort := APort;
  FTheme := ATheme;
end;

procedure TuiAppLoop.OnInit;
begin
  inherited OnInit;
end;

procedure TuiAppLoop.Render(var Frame: TFrame);
begin
  FSession.Render(Frame.Buffer);
end;

function TuiAppLoop.EffectToPort(const E: TTuiEffect): Boolean;
begin
  Result := False;
  if FPort = nil then
    Exit;
  case E.Kind of
    efRunRequest: FPort.RunRequest(E.Payload);
    efCancelRun: FPort.CancelRun;
    efResumeSession: FPort.ResumeSession(E.Payload);
    efStatusRefresh: FPort.RequestStatus;
    efQuit: begin FPort.Quit; Quit; end;
    else Exit;
  end;
  Result := True;
end;

procedure TuiAppLoop.HandleEvent(const Ev: TEvent);
var
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
  LMap: TTuiInputMap;
begin
  case Ev.Kind of
    evKey:
      begin
        LMap := TuiMapKey(Ev.Key, FSession.State.View.Height);
        if LMap.Handled then
          N := FSession.ApplyAction(LMap.Action, LMap.Arg, LMap.ArgStr, Fx)
        else
          N := FSession.ApplyEvent(Ev.Key, Fx);
        for I := 0 to N - 1 do
          EffectToPort(Fx[I]);
      end;
    evResize:
      begin
        { 布局在下一帧 Render 时按 buffer 尺寸自动求值 }
      end;
    evMouse:
      begin
        { S12 文本选择接线（现为 no-op；鼠标事件已由 core 解析） }
      end;
  end;
end;

procedure TuiAppLoop.OnTick;
begin
  inherited OnTick;
end;

end.
