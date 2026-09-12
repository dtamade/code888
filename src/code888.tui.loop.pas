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
  nextpas.core.tui.cell,
  nextpas.core.tui.terminal,
  nextpas.core.tui.event,
  nextpas.core.tui.app,
  code888.tui.theme,
  code888.tui.input,
  code888.tui.keybinds,
  code888.tui.session,
  code888.tui.app,
  code888.tui.foldpersist,
  code888.tui.port,
  code888.version;

type
  TuiAppLoop = class(TApp)
  private
    FSession: TuiSession;
    FBridge: IRuntimePort;
    FTheme: TTuiTheme;
    { S41 折叠持久化：已恢复折叠的会话 Id（每会话只恢复一次）+ 最近
      落盘折叠集的 JSON 指纹（diff → 仅变更时写盘）}
    FBoundSessionId: string;
    FSyncedFoldJson: string;
    { 刀 40：turn 计时沿沿沿（running 上升沿记起点 → St.TurnStartedAt →
      timer 计时段；离开 running 清 0）}
    FStatusWasRunning: Boolean;
    FTurnStartedAt: Double;
    { S45 空闲帧重放：上帧渲染结果整屏缓存。空闲（无输入/无快照推新/
      无动画）时跳过全量重渲染，只回拷缓存——core 帧模型每帧 Reset
      buffer，不回拷下一帧会被 EndFrame 当清零输出（详见 PERFORMANCE.md §4.2）}
    FRenderCache: TBuffer;
    FNeedRedraw: Boolean;   { 输入/快照/优化结果推新 → 下帧重渲 }
    FLastStreamText: string;  { K65：上次注入的流式文本（变化才重投影） }
    FLastStreamThink: string;  { K66：上次注入的流式思考段 }
    FReplayWanted: Boolean; { 缓存可安全重放（上帧无图片占位）}
    FCachedW: Integer;
    FCachedH: Integer;
    { 刀 21：OSC 8 链接 overlay——真实重渲后扫描 buffer 收集，设到
      Terminal；空闲重放帧重设（core EndFrame 每帧输出用它）}
    FLinkOverlay: TTuiLinkOverlay;
    function EffectToPort(const E: TTuiEffect): Boolean;
    procedure MaybeRestoreFold(const ASnap: TSessionSnapshot);
    procedure SyncFoldPersist;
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

uses
  code888.tui.app.status; { turn 谓词/计时单源（app.pas 薄转发已删，直调实现） }

constructor TuiAppLoop.Create(ASession: TuiSession; ABridge: IRuntimePort;
  const ATheme: TTuiTheme);
begin
  inherited Create;
  FSession := ASession;
  FBridge := ABridge;
  FTheme := ATheme;
  FRenderCache := nil;
  FNeedRedraw := False;
  FReplayWanted := False;
  FCachedW := 0;
  FCachedH := 0;
end;

destructor TuiAppLoop.Destroy;
begin
  FRenderCache.Free;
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
    MaybeRestoreFold(Snap);
  end;
  { Wave 4 刀 13：loop 注入——session 家目录（transcript 预览源）与工作根
    （复核 diff 仓发现起点）；桥属性只读，注入失败留空=无预览/非仓态 }
  if FBridge <> nil then
  begin
    FSession.SetSessionHome(FBridge.SessionHome);
    FSession.SetWorkRoot(FBridge.SessionRoot);
  end;
end;

{ S41：会话 Id 变化 → 从桥缓存取回折叠并恢复（每会话只恢复一次）。
  RestoreFoldIds 为替换语义（过滤陈旧根），天然清掉 /new 跨会话残留；
  恢复后基线 = 恢复结果 → 同 tick 的 sync 不重复写（避免脏写窗口） }
procedure TuiAppLoop.MaybeRestoreFold(const ASnap: TSessionSnapshot);
begin
  if (FSession = nil) or (FBridge = nil) then
    Exit;
  if ASnap.Id = FBoundSessionId then
    Exit;
  FBoundSessionId := ASnap.Id;
  { Wave 4 刀 13：换绑即重注（/resume 跨根后预览/diff 起点同步新根） }
  FSession.SetSessionHome(FBridge.SessionHome);
  FSession.SetWorkRoot(FBridge.SessionRoot);
  FSession.RestoreFoldIds(FBridge.TakeFoldIds);
  FSyncedFoldJson := TuiFoldIdsToJson(FSession.FoldTreeIds);
end;

{ S41：FoldTree 差异落盘——指纹与最近一次落盘不一致才写桥（原子写 +
  失败静默）。restore 已先于本调用执行（OnTick 顺序），换绑 tick 不会
  把旧会话折叠写进新会话 ui.json }
procedure TuiAppLoop.SyncFoldPersist;
var
  LJson: string;
begin
  if (FSession = nil) or (FBridge = nil) then
    Exit;
  LJson := TuiFoldIdsToJson(FSession.FoldTreeIds);
  if LJson = FSyncedFoldJson then
    Exit;
  FBridge.SaveUiFoldState(FSession.FoldTreeIds);
  FSyncedFoldJson := LJson;
end;

procedure TuiAppLoop.Render(var Frame: TFrame);
var
  LNeed: Boolean;
begin
  { S45 空闲帧重放：重渲染只发生在「画面可能变了」——
    (1) 外部输入（HandleEvent 置位 FNeedRedraw）
    (2) 镜像快照/优化结果推新（OnTick 置位）
    (3) 终端尺寸变化
    (4) running 动画时钟在跑（spinner/shimmer 每帧不同帧号）
    其余空闲帧回拷上帧完整内容 + 清行脏标记：
    core EndFrame 的 DiffInto 走「未脏行跳过」快速路径 → 零补丁零输出，
    空闲 CPU 从全量重渲染降到一次整屏 memcpy。}
  LNeed := FNeedRedraw or
    TuiTurnActive(FSession.State.Status.State) or
    FSession.ScrollStreamActive or
    (FRenderCache = nil) or (not FReplayWanted) or
    (FRenderCache.Width <> Frame.Buffer.Width) or
    (FRenderCache.Height <> Frame.Buffer.Height);
  if not LNeed then
  begin
    Move(FRenderCache.ContentPtr^, Frame.Buffer.ContentPtr^,
      FRenderCache.Length_ * SizeOf(TCell));
    Frame.Buffer.DirtyRows := 0;
    { 刀 21：空闲重放帧重设链接 overlay（内容未变，链接区样式已在缓存
      buffer 里；core EndFrame 全量重绘时仍需它做 OSC 8 包裹）}
    Terminal.SetLinkOverlay(FLinkOverlay);
    Exit;
  end;
  { K104-3 D2: viewport 同步——COLUMNS/LINES 真源（Frame.Buffer 尺寸）注入 runner，重绘前同步 }
  if FSession <> nil then
    FSession.UpdateViewport(Frame.Buffer.Width, Frame.Buffer.Height);
  { 刀 23：终端图像协议同步（kitty → 图片块像素直传；其余降级文本）。
    必须先于 Render（Render 按 FImagePixels 决定占位/降级）。 }
  FSession.SetImageProtocol(Terminal.ImageProtocol);
  FSession.Render(Frame.Buffer);
  { 刀 21/46：链接扫描经 session 封装（loop 不直链 link 域）；
    样式改写在 Frame.Buffer 上，随缓存/diff 自然生效；hover 高亮由
    session 内部 HoverBufferRow/Col 单点决定，loop 零额外拷贝 }
  if FSession <> nil then
  begin
    if FBridge <> nil then
      FSession.ScanLinks(Frame.Buffer, FTheme, FBridge.SessionRoot,
        FBridge.SessionHome, FLinkOverlay)
    else
      FSession.ScanLinks(Frame.Buffer, FTheme, '', '', FLinkOverlay);
  end
  else
    SetLength(FLinkOverlay, 0);
  Terminal.SetLinkOverlay(FLinkOverlay);
  FCachedW := Integer(Frame.Buffer.Width);
  FCachedH := Integer(Frame.Buffer.Height);
  FNeedRedraw := False;
  if (FRenderCache = nil) or (FRenderCache.Width <> Frame.Buffer.Width) or
     (FRenderCache.Height <> Frame.Buffer.Height) then
  begin
    FRenderCache.Free;
    FRenderCache := TBuffer.CreateEmpty(Frame.Buffer.Area);
  end;
  Move(Frame.Buffer.ContentPtr^, FRenderCache.ContentPtr^,
    Frame.Buffer.Length_ * SizeOf(TCell));
  { 图片在屏时禁重放：重放帧无法恢复 FCurr 的图片占位，EndFrame 的
    ImageManager 会误判图片消失。图片挂屏期间每帧重渲（画面正确优先）。 }
  FReplayWanted := Frame.Buffer.ImagePlacementCount = 0;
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
        { S33：最近会话候选与 picker 同源（loop 侧一次性读盘） }
        FSession.SetCompletionSessions(FBridge.ListRecent);
      end;
    efNeedDirList: FSession.SetCompletionDirs(E.Payload,
      FBridge.ListDir(E.Payload));
    efOptimizePrompt: FBridge.OptimizePrompt(E.Payload);
    efMermaidSetting: FSession.ApplyRenderMermaid(E.Payload);  { 刀 38：重投影 }
    efStatusNote: FSession.SetCopyHint(E.Payload);  { K102：切换反馈前插段 }
    efReviewOpen: FSession.OpenReviewDiff;  { Wave 4 刀 13：/review 开复核 }
    efAnswerConfirm: FBridge.AnswerConfirm(E.Payload = 'approve',
      ConfirmFeedbackOf(E.Payload));  { B3a + B69 拒因 }
    efQuit:
      begin
        SyncFoldPersist;          { S41：退出前最后一次落盘（折叠可能刚变） }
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
  { S45：一切外部输入都可能改变画面 → 下帧全量重渲。
    刀 44 例外：mkMoved（hover 高频）以会话判定为准——hover 目标/行
    未变不重渲（按钮内/空白区移动零重绘，防 1003 全运动跟踪事件风暴；
    grok mouse.rs 同纪律：hover 状态变才重渲）。 }
  if (Ev.Kind = evMouse) and (Ev.Mouse.Kind = mkMoved) then
    FNeedRedraw := False
  else
    FNeedRedraw := True;
  case Ev.Kind of
    evKey:
      begin
        { S24/S27 picker 与 S22 模态在 ApplyEvent 顶部有独占分支；
          TuiMapKey 的 Handled 侧（Enter/Esc/Tab…）经 ApplyAction 直达 dispatch，
          缺这些独占分支 → 必须在此优先走 ApplyEvent；
          S33 补全面板同理（↑↓/Tab/Esc 落面板，其余键在 ApplyEvent 内回落）；
          S38 slash 菜单同理（↑↓ 导航/Enter 执行选中在 ApplyEvent 语境分支） }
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
        { core bracketed paste 聚合整包 → composer 粘贴（S38+）
          PasteText 在 terminal 上读最近一次聚合结果 }
        FSession.PasteToComposer(Terminal.PasteText);
      end;
    evResize:
      begin
        { K124 原子事务：viewport 同步（COLUMNS/LINES 真源）+ 失败回滚防漂移 }
        if FSession <> nil then
        try
          FSession.UpdateViewport(Ev.Resize.Width, Ev.Resize.Height);
        except
          { fail-closed：保持旧尺寸不漂移，下帧仍可渲染 }
        end;
        FNeedRedraw := True;
      end;
    evMouse:
      begin
        { S23：全部鼠标语义（文本选择/滚动条/滚轮/模态点击）交会话；
          刀 44：mkMoved 的 ApplyMouse 返回「hover 变化」——会话判定
          已收紧，此处按结果合并（其余事件恒 True 不变） }
        if FSession.ApplyMouse(Ev.Mouse.Kind, Ev.Mouse.Button,
          Integer(Ev.Mouse.X), Integer(Ev.Mouse.Y), Int64(ElapsedMs)) then
          FNeedRedraw := True;
      end;
    evNone, evFocus: ; { 无输入/焦点事件不改变重绘判定（沿用上方过滤值） }
  end;
end;

procedure TuiAppLoop.OnTick;
var
  Snap: TSessionSnapshot;
  St: TTuiStatusInfo;
  WI: TTuiWorkspaceInfo;
  LOpt: string;
  LOk: Boolean;
  LStream: string;
  LStreamThink: string;
  LPhase: TStreamPhase;
  LConfirmTool: string;
  LConfirmReason: string;
  LWasConfirm: Boolean;
begin
  inherited OnTick;
  if FSession <> nil then
  begin
    FSession.NowSeconds := ElapsedMs / 1000.0;
    { K67：流通道轮询前置——相位供本 tick 状态条覆盖使用
      （尾块注入亦在本 tick 内、先于快照分支） }
    if FBridge <> nil then
      LPhase := FBridge.PollStreamTail(LStreamThink, LStream)
    else
    begin
      LStream := '';
      LStreamThink := '';
      LPhase := spNone;
    end;
    { 刀 20：滚动输入流推进（时间驱动；返回 offset 变化 → 下帧重渲）。
      流激活期间维持 16ms cadence（对齐 grok-build 重绘 cadence），
      流结束恢复自动调度（动画 33ms / 空闲 200ms）。 }
    if FSession.AdvanceScrollStream(FSession.NowSeconds) then
      FNeedRedraw := True;
    { 刀 50：复制反馈 hint 过期翻转 → 下帧重渲（空闲 cadence 200ms 内消失） }
    if FSession.AdvanceCopyHint(FSession.NowSeconds) then
      FNeedRedraw := True;
    if FSession.ScrollStreamActive then
      TickInterval := CODE888_TUI_TICK_STREAM_MS
    else if TickInterval = CODE888_TUI_TICK_STREAM_MS then
      TickInterval := -1;
    { K65/K66 流式渐进：桥通道（思考/文本双通道）变化 → session 尾块重投影
      （tick 合流，delta 高频到达不逐次渲染）。K67：必须先于下方快照分支——
      尾块激活（StreamTailActive 置位）与首个 delta 的版本 bump 同 tick 到达，
      Thinking 相位覆盖要在同一拍读到已激活的尾块（后置则单帧 reasoning 窗口
      确定性错过）；清空（turn 收尾）同路径恢复基线 }
    if (LStream <> FLastStreamText) or (LStreamThink <> FLastStreamThink) then
    begin
      FSession.UpdateStreamingTail(LStreamThink, LStream);
      FLastStreamText := LStream;
      FLastStreamThink := LStreamThink;
      FNeedRedraw := True;
    end;
    if (FBridge <> nil) and FBridge.PollSnapshot(Snap) then
    begin
      FSession.SetSnapshot(Snap);
      { S45：快照推新 → 下帧重渲（空闲帧不靠 idle tick 轮询渲染） }
      FNeedRedraw := True;
      { S41：会话换绑（含 /new、/resume、启动首帧）→ 恢复该会话折叠；
        restore 先于同 tick 的 sync，换绑 tick 不会脏写 }
      MaybeRestoreFold(Snap);
      { S25 右栏真实数据：Budge/State/会话元 → 状态条（镜像权威） }
      St := Default(TTuiStatusInfo);
      { K67：思考流相位覆盖显示词（'Thinking'），其余透传快照态
        （StreamTailActive 已由本 tick 前置的尾块注入驱动，见上） }
      St.State := TuiEffectiveStateText(Snap.State,
        FSession.StreamTailActive and (LPhase = spThinking));
      St.SessionId := Snap.Id;
      St.Root := Snap.Root;
      St.TokensUsed := Snap.Budget.TokensUsed;
      St.TokensLimit := Snap.Budget.TokensLimit;
      if Snap.Budget.TokensLimit > 0 then
        St.BudgetPct := Trunc(
          (Snap.Budget.TokensUsed * 100) / Snap.Budget.TokensLimit)
      else
        St.BudgetPct := 0;
      { M7×D19 刀 3：工作树恢复状态并入状态条（bridge 同线程装配，无锁读） }
      WI := FBridge.WorkspaceInfo;
      St.Workspace := WI.State;
      St.WorkspaceActive := WI.Active;
      St.WorkspaceNote := WI.Note;
      { 刀 40：turn 计时沿沿沿（快照沿沿沿 → 起点；timer 段消费）。
        K67：活性判定走统一词表（原写死 'running' 为死分支——状态机无此值）。
        时钟 = 本 tick 注入 session 的 NowSeconds（同源单调钟） }
      TuiLatchTurnStart(TuiTurnActive(St.State), FStatusWasRunning,
        FSession.NowSeconds, FTurnStartedAt);
      St.TurnStartedAt := FTurnStartedAt;
      FSession.UpdateStatus(St);
      { S26 右栏 Context 真实数据：从镜像派生 RecentTools（纯函数） }
      FSession.UpdateSide(TuiSideFromSnapshot(Snap));
      { S27 右栏待办真实数据：未配对 tool_use = 进行中 }
      FSession.UpdateTodo(TuiTodoFromSnapshot(Snap));
      { 刀 22: plan 投影（最近 plan 工具内容；'' = 无） }
      FSession.UpdatePlan(TuiPlanFromSnapshot(Snap));
      { K104-4 D4: 事件驱动即刷——新快照到达即置 dirty，下 tick Pump 无视间隔（busy 时 dirty 保留） }
      FSession.RequestStatusRefresh;
    end;
    { K104-3 D2: pump 前同步 viewport（Frame 缓存或 TTuiState 真源 View.Width/Height） }
    if FSession <> nil then
    begin
      if (FCachedW > 0) and (FCachedH > 0) then
        FSession.UpdateViewport(FCachedW, FCachedH)
      else
        FSession.UpdateViewport(FSession.State.View.Width, FSession.State.View.Height);
    end;
    { K103：外进程 command 段泵（活性=StatusMode=slmBuiltin 且 items 含 slCommand 才 launch；
      slmOff/无段隐藏≠烧进程；ConsumeDisplay 变更才注入，变更驱动重渲） }
    if FSession.PumpStatusCommand(FSession.NowSeconds) then
      FNeedRedraw := True;
    { K88：倒计时 cadence——仅在活动窗口武装 250ms（流式 16ms 同款机制，
      空闲节奏零打扰）；秒翻转沿驱动下帧重渲（差分渲染单行输出） }
    if FSession.UpdateRetryCountdown(FSession.NowSeconds) then
      FNeedRedraw := True;
    if FSession.RetryCountdownActive then
      TickInterval := CODE888_TUI_TICK_RETRY_MS
    else if TickInterval = CODE888_TUI_TICK_RETRY_MS then
      TickInterval := -1;
    { S33b：优化结果轮询 → 注入（成功回填 composer） }
    if (FBridge <> nil) and FBridge.PollOptimizeResult(LOpt, LOk) then
    begin
      FSession.SetOptimizeResult(LOpt, LOk);
      FNeedRedraw := True;   { S45：结果变化 → 下帧重渲 }
    end;
    { B3a：confirm 问询轮询 → 模态（worker 阻塞待应答；上升沿重渲） }
    if (FBridge <> nil) and
      FBridge.PollConfirm(LConfirmTool, LConfirmReason) then
    begin
      LWasConfirm := FSession.ConfirmOpen;
      FSession.SetConfirmPending(LConfirmTool, LConfirmReason);
      if not LWasConfirm then
        FNeedRedraw := True;
    end;
    { S41：折叠差异落盘（每 tick 尾；只读事件不打扰） }
    SyncFoldPersist;
  end;
  if (FBridge <> nil) and FBridge.QuitRequested then
    Quit;
end;

end.