unit code888.tui.loop;

{**
 * M13 S23 — TuiAppLoop：真终端主循环（core TApp 集成）。
 *
 * 薄胶水，无业务逻辑：
 *   1. OnInit —— 初始镜像 → 会话
 *   2. Render —— 把 TuiSession 画进 TFrame.Buffer
 *   3. HandleEvent —— TEvent → TuiSession.ApplyEvent / ApplyMouse → 效果 → 桥
 *   4. OnTick —— 镜像轮询（流式刷新）+ 动画时钟 + quit 检查
 * 事件循环与快照协议见 docs/tui/EVENTLOOP.md。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.terminal,
  nextpas.core.tui.event,
  nextpas.core.tui.app,
  code888.tui.theme,
  code888.tui.input,
  code888.tui.session,
  code888.tui.app,
  code888.session,
  code888.tui.runtimeport;

type
  TuiAppLoop = class(TApp)
  private
    FSession: TuiSession;
    FBridge: TRuntimeBridge;
    FTheme: TTuiTheme;
    function EffectToPort(const E: TTuiEffect): Boolean;
  protected
    procedure OnInit; override;
    procedure Render(var Frame: TFrame); override;
    procedure HandleEvent(const Ev: TEvent); override;
    procedure OnTick; override;
  public
    constructor Create(ASession: TuiSession; ABridge: TRuntimeBridge;
      const ATheme: TTuiTheme);
  end;

implementation

uses
  code888.tui.port;

constructor TuiAppLoop.Create(ASession: TuiSession; ABridge: TRuntimeBridge;
  const ATheme: TTuiTheme);
begin
  inherited Create;
  FSession := ASession;
  FBridge := ABridge;
  FTheme := ATheme;
end;

procedure TuiAppLoop.OnInit;
var
  Snap: TSessionSnapshot;
begin
  inherited OnInit;
  if (FBridge <> nil) and FBridge.PollSnapshot(Snap) then
    FSession.SetSnapshot(Snap);
end;

procedure TuiAppLoop.Render(var Frame: TFrame);
begin
  FSession.Render(Frame.Buffer);
end;

function TuiAppLoop.EffectToPort(const E: TTuiEffect): Boolean;
begin
  Result := False;
  Writeln(StdErr, 'DBG eff kind=', Ord(E.Kind), ' payload=', E.Payload);
  if FBridge = nil then
    Exit;
  case E.Kind of
    efRunRequest: FBridge.RunRequest(E.Payload);
    efCancelRun: FBridge.CancelRun;
    efResumeSession: FBridge.ResumeSession(E.Payload);
    efListSessions: FSession.SetRecentPicker(FBridge.ListRecent);
    efStatusRefresh: FBridge.RequestStatus;
    efQuit: begin FBridge.Quit; Quit; end;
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
        { S23：全部鼠标语义（文本选择/滚动条/滚轮/模态点击）交会话 }
        FSession.ApplyMouse(Ev.Mouse.Kind, Ev.Mouse.Button,
          Integer(Ev.Mouse.X), Integer(Ev.Mouse.Y), Int64(ElapsedMs));
      end;
  end;
end;

procedure TuiAppLoop.OnTick;
var
  Snap: TSessionSnapshot;
  St: TTuiStatusInfo;
begin
  inherited OnTick;
  if FSession <> nil then
  begin
    FSession.NowSeconds := ElapsedMs / 1000.0;
    if (FBridge <> nil) and FBridge.PollSnapshot(Snap) then
    begin
      FSession.SetSnapshot(Snap);
      { S25 右栏真实数据：Budge/State/会话元 → 状态条（镜像权威） }
      St := Default(TTuiStatusInfo);
      St.State := Snap.State;
      St.SessionId := Snap.Id;
      St.Root := Snap.Root;
      St.TokensUsed := Snap.Budget.TokensUsed;
      St.TokensLimit := Snap.Budget.TokensLimit;
      if Snap.Budget.TokensLimit > 0 then
        St.BudgetPct := Trunc(
          (Snap.Budget.TokensUsed * 100) / Snap.Budget.TokensLimit)
      else
        St.BudgetPct := 0;
      FSession.UpdateStatus(St);
      { S26 右栏 Context 真实数据：从镜像派生 RecentTools（纯函数） }
      FSession.UpdateSide(TuiSideFromSnapshot(Snap));
      { S27 右栏待办真实数据：未配对 tool_use = 进行中 }
      FSession.UpdateTodo(TuiTodoFromSnapshot(Snap));
    end;
  end;
  if (FBridge <> nil) and FBridge.QuitRequested then
    Quit;
end;

end.