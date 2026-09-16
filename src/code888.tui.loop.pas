unit code888.tui.loop;

{**
 * M13 S23 — TuiAppLoop：真终端主循环（core TApp 集成）。
 *
 * t13a 薄胶水：tick/dispatch 编排 + EffectToPort；缓存重放 / links overlay /
 * 折叠持久化 / 状态泵下沉 code888.tui.loop.services（可独立测试复用）。
 * t13b 独立仲裁：滚动 16ms 与重试 250ms 经 LoopArbitrateTick 单点仲裁
 * （滚动优先、互不覆盖）；空闲帧经 TryIdleSkip 零拷贝跳过（只清脏）。
 * 事件循环与快照协议见 docs/tui/EVENTLOOP.md。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.terminal,
  nextpas.core.tui.event,
  nextpas.core.tui.app,
  code888.tui.theme,
  code888.tui.input,
  code888.tui.keybinds,
  code888.tui.session,
  code888.tui.app,
  code888.tui.port,
  code888.tui.loop.services;

type
  TuiAppLoop = class(TApp)
  private
    FSession: TuiSession;
    FBridge: IRuntimePort;
    FTheme: TTuiTheme;
    FCache: TLoopRenderCache;
    FLinks: TLoopLinkOverlay;
    FFold: TLoopFoldSync;
    FPump: TLoopStatePump;
    function EffectToPort(const E: TTuiEffect): Boolean;
  protected
    procedure OnInit; override;
    procedure Render(var Frame: TFrame); override;
    procedure HandleEvent(const Ev: TEvent); override;
    procedure OnTick; override;
  public
    constructor Create(ASession: TuiSession; ABridge: IRuntimePort;
      const ATheme: TTuiTheme);
    destructor Destroy; override;
  end;

implementation

constructor TuiAppLoop.Create(ASession: TuiSession; ABridge: IRuntimePort;
  const ATheme: TTuiTheme);
begin
  inherited Create;
  FSession := ASession;
  FBridge := ABridge;
  FTheme := ATheme;
  FCache := TLoopRenderCache.Create;
  FLinks := TLoopLinkOverlay.Create;
  FFold := TLoopFoldSync.Create;
  FPump := TLoopStatePump.Create;
end;

destructor TuiAppLoop.Destroy;
begin
  FPump.Free;
  FFold.Free;
  FLinks.Free;
  FCache.Free;
  inherited Destroy;
end;

procedure TuiAppLoop.OnInit;
var
  Snap: TSessionSnapshot;
begin
  inherited OnInit;
  if (FBridge <> nil) and FBridge.PollSnapshot(Snap) then
  begin
    FSession.SetSnapshot(Snap);
    FFold.Restore(FSession, FBridge as IFoldPort,
      FBridge.SessionHome, FBridge.SessionRoot, Snap);
  end;
  if FBridge <> nil then
  begin
    FSession.SetSessionHome(FBridge.SessionHome);
    FSession.SetWorkRoot(FBridge.SessionRoot);
  end;
end;

procedure TuiAppLoop.Render(var Frame: TFrame);
begin
  { S45 空闲帧跳过：画面未变则零拷贝清脏（core DiffInto 未脏行跳过 →
    零补丁零输出）；overlay 每帧重设。 }
  if not FCache.ShouldRepaint(FSession,
    Frame.Buffer.Width, Frame.Buffer.Height) then
  begin
    if FCache.TryIdleSkip(Frame.Buffer) then
    begin
      FLinks.ApplyToTerminal(Terminal);
      Exit;
    end;
  end;
  if FSession <> nil then
  begin
    FSession.UpdateViewport(Frame.Buffer.Width, Frame.Buffer.Height);
    FSession.SetImageProtocol(Terminal.ImageProtocol);
    FSession.Render(Frame.Buffer);
    if FBridge <> nil then
      FLinks.Scan(FSession, Frame.Buffer, FTheme,
        FBridge.SessionRoot, FBridge.SessionHome)
    else
      FLinks.Scan(FSession, Frame.Buffer, FTheme, '', '');
  end
  else
    FLinks.Clear;
  FLinks.ApplyToTerminal(Terminal);
  FCache.Store(Frame.Buffer);
end;

function TuiAppLoop.EffectToPort(const E: TTuiEffect): Boolean;
begin
  Result := False;
  if FBridge = nil then
    Exit;
  case E.Kind of
    efRunRequest: FBridge.RunRequest(E.Payload);
    efCancelRun: FBridge.CancelRun;
    efResumeSession: FBridge.ResumeSession(E.Payload);
    efNewSession: FBridge.NewSession;
    efContinueRun: FBridge.ContinueRun;
    efListSessions:
      begin
        FSession.SetRecentPicker(FBridge.ListRecent);
        FSession.SetCompletionSessions(FBridge.ListRecent);
      end;
    efNeedDirList: FSession.SetCompletionDirs(E.Payload,
      FBridge.ListDir(E.Payload));
    efOptimizePrompt: FBridge.OptimizePrompt(E.Payload);
    efMermaidSetting: FSession.ApplyRenderMermaid(E.Payload);
    efStatusNote: FSession.SetCopyHint(E.Payload);
    efReviewOpen: FSession.OpenReviewDiff;
    efAnswerConfirm: FBridge.AnswerConfirm(E.Payload = 'approve',
      ConfirmFeedbackOf(E.Payload));
    efQuit:
      begin
        FFold.Sync(FSession, FBridge as IFoldPort);
        FBridge.Quit;
        Quit;
      end;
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
  { S45：一切外部输入都可能改变画面 → 下帧重渲；mkMoved 以会话判定为准。 }
  if (Ev.Kind = evMouse) and (Ev.Mouse.Kind = mkMoved) then
    FCache.SetNeedRedraw(False)
  else
    FCache.RequestRedraw;
  case Ev.Kind of
    evKey:
      begin
        if (FSession.State.Modal.Root <> '') or FSession.State.Recent.Open or
          FSession.CompletionOpen or (FSession.State.Mode = tmSlashMenu) or
          FSession.ConfirmOpen then
          N := FSession.ApplyEvent(Ev.Key, Fx)
        else
        begin
          LMap := TuiMapKeyBinds(Ev.Key, FSession.State.View.Height,
            FSession.Keybinds);
          if LMap.Handled then
            N := FSession.ApplyAction(LMap.Action, LMap.Arg, LMap.ArgStr, Fx)
          else
            N := FSession.ApplyEvent(Ev.Key, Fx);
        end;
        for I := 0 to N - 1 do
          EffectToPort(Fx[I]);
      end;
    evPaste:
      begin
        FSession.PasteToComposer(Terminal.PasteText);
      end;
    evResize:
      begin
        if FSession <> nil then
        try
          FSession.UpdateViewport(Ev.Resize.Width, Ev.Resize.Height);
        except
        end;
        FCache.RequestRedraw;
      end;
    evMouse:
      begin
        if FSession.ApplyMouse(Ev.Mouse.Kind, Ev.Mouse.Button,
          Integer(Ev.Mouse.X), Integer(Ev.Mouse.Y), Int64(ElapsedMs)) then
          FCache.RequestRedraw;
      end;
    evNone, evFocus: ;
  end;
end;

procedure TuiAppLoop.OnTick;
var
  LSnapPort: ISnapshotPort;
  LWork: IWorkspacePort;
  LFoldPort: IFoldPort;
  LHome, LRoot: string;
  LNow: Double;
  LNeed: Boolean;
  LCachedW, LCachedH: Integer;
begin
  inherited OnTick;
  if FSession = nil then
  begin
    if (FBridge <> nil) and FBridge.QuitRequested then
      Quit;
    Exit;
  end;
  if FBridge <> nil then
  begin
    LSnapPort := FBridge as ISnapshotPort;
    LWork := FBridge as IWorkspacePort;
    LFoldPort := FBridge as IFoldPort;
    LHome := FBridge.SessionHome;
    LRoot := FBridge.SessionRoot;
  end
  else
  begin
    LSnapPort := nil;
    LWork := nil;
    LFoldPort := nil;
    LHome := '';
    LRoot := '';
  end;
  LNow := ElapsedMs / 1000.0;
  LNeed := FPump.PumpHead(FSession, LSnapPort, LWork, LNow,
    FFold, LFoldPort, LHome, LRoot);
  FCache.CachedSize(LCachedW, LCachedH);
  if (LCachedW > 0) and (LCachedH > 0) then
    FSession.UpdateViewport(LCachedW, LCachedH)
  else
    FSession.UpdateViewport(FSession.State.View.Width,
      FSession.State.View.Height);
  if FPump.PumpTail(FSession, LSnapPort, LFoldPort, LNow, FFold) then
    LNeed := True;
  { t13b 单点仲裁：滚动 16ms 优先于重试 250ms，互不覆盖；双闲回 -1。 }
  TickInterval := LoopArbitrateTick(FSession.ScrollStreamActive,
    FSession.RetryCountdownActive, TickInterval);
  if LNeed then
    FCache.RequestRedraw;
  if (FBridge <> nil) and FBridge.QuitRequested then
    Quit;
end;

end.
