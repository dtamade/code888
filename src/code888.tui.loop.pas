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
  code888.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.state,
  code888.tui.app.status,
  code888.tui.port,
  code888.tui.loop.services,
  code888.session,
  code888.version;

type
  TTuiEffect = code888.tui.app.TTuiEffect;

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
    { T2 resize 记因：最近一次 UpdateViewport 异常的原因与尺寸
      （自愈语义不变：仍 RequestRedraw，下帧 render 按不等处理自愈）。 }
    FResizeNote: TLoopResizeNote;
    { T12 resize 合并 pending：16ms 窗内只记不渲，窗外先冲旧再渲新；
      慢 tick 下多帧合并天然降级为最新一帧（不补中间帧）。 }
    FResizePending: TLoopResizeNote;
    FHasResizePending: Boolean;
    { U3 启动窗锚点（ElapsedMs 时钟；evPaste 噪声剥离仅窗内生效）。 }
    FStartupMs: QWord;
    { U3 首键窗一次闩：首个 evKey 即置位（吞/放均关窗，后续键直通）。 }
    FStartupKeyDone: Boolean;
    function EffectToPort(const E: TTuiEffect): Boolean;
    { S24/K94 换绑同步缝：Resume/NewSession 经桥 NewBound 后镜像已就绪，
      此处经与 OnTick 同一 PumpSnapshot 缝同步换装，下帧 Render 即见，
      不再等双闲 2000ms tick；无推新即无操作。 }
    procedure PullSwitchSnapshot;
    { S24 三处会话列表同源注入（picker / completion / 左树）：一次
      ListRecent 读三处消费；左树与 picker 走同一只读面（SESSION-TREE §3）。 }
    procedure RefreshSessionLists;
    { 左树单独刷新（换绑/启动时用；不打扰 picker 开关态） }
    procedure RefreshSessionTree;
  protected
    procedure OnInit; override;
    procedure Render(var Frame: TFrame); override;
    procedure HandleEvent(const Ev: TEvent); override;
    procedure OnTick; override;
    { t13s：把 Ctrl+C 的**退出判定**让开一次。core 的 IsQuit 把它一律判退出
      （裸 q/Q 与 Esc 被特意排除，Ctrl+C 没有），DispatchInputStep 先问
      IsQuitEvent、真就 RequestQuit ⇒ 会话侧的阶梯收不到这个键。会话阶梯会
      接住（有选区复制 / turn 在飞中断）时不判退出，让事件继续下沉；两者皆
      假时沿 core 原义（退出）——**逃生阀必须留着**，否则用户再也退不出应用。 }
    function IsQuitEvent(const Ev: TEvent): Boolean; override;
    { 空闲关闸：双闲（无滚动流/无重试倒计时）时把 core 轮询超时从 200ms
      放到 CODE888_TUI_TICK_IDLE_MS——事件仍由 PollEvent 阻塞等待即时唤醒，
      输入延迟不变；200ms 量子自唤醒从 5/s 降到 0.5/s，15s 窗 tick 期望从
      ~1 落到 ~0，关闸 0.1%（1.5 tick）下留足余量。活跃态仍走仲裁的
      16/250ms。独立命名 IdlePollTimeoutMs（core 同名函数非 virtual 不可覆盖，
      FPC 会判重复定义）；主循环实际超时走下方 OnTick 内对 IdleTickInterval
      的赋值。 }
    function IdlePollTimeoutMs: Integer;
  public
    { 空闲关闸决策的公开只读探针（单测直驱用；主循环走 OnTick 内对
      IdleTickInterval 的赋值，本体保持 protected 不扩大可见性）。 }
    function IdleTimeoutForTest: Integer;
    { t13s 同款：IsQuitEvent 决策的公开直驱探针（同 IdleTimeoutForTest 形状）。
      必须打真对象——本刀的门测价值全在「core 问出来的那个答案」上，重实现
      一遍判据等于没测。 }
    function QuitEventForTest(const Ev: TEvent): Boolean;
    { T2 resize 记因只读探针（单测直驱用；空串 = 无异常记账）。 }
    function ResizeNoteForTest: string;
    { U3 启动窗只读探针（OnInit 锚定的 ElapsedMs；单测算窗用）。 }
    function StartupMsForTest: QWord;
    { U3 启动粘贴过滤探针（与 evPaste 同一函数；ANowMs 显示喂时钟）。 }
    function StartupPasteForTest(const AText: string; ANowMs: QWord): string;
    constructor Create(ASession: TuiSession; ABridge: IRuntimePort;
      const ATheme: TTuiTheme);
    destructor Destroy; override;
  end;

{ U3 启动粘贴过滤（纯函数；evPaste 与单测同源）。
  窗内（ANowMs-AStartupMs<=1500ms）且首 3 字节命中 LoopIsNoiseSeq
  （X10/SGR-mouse 前缀）时剥离该 3 字节前缀；其余原样返回。 }
function LoopStartupPasteFiltered(const AText: string;
  AStartupMs, ANowMs: QWord): string;

implementation

uses
  { 体-only：异常基类（resize 记因 on E 分支；接口不直连异常面）。 }
  nextpas.core.exception;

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
  FStartupMs := 0;
  FStartupKeyDone := False;
end;

destructor TuiAppLoop.Destroy;
begin
  FPump.Free;
  FFold.Free;
  FLinks.Free;
  FCache.Free;
  inherited Destroy;
end;

function TuiAppLoop.QuitEventForTest(const Ev: TEvent): Boolean;
begin
  Result := IsQuitEvent(Ev);
end;

function TuiAppLoop.ResizeNoteForTest: string;
begin
  Result := LoopResizeNoteText(FResizeNote);
end;

function TuiAppLoop.StartupMsForTest: QWord;
begin
  Result := FStartupMs;
end;

function TuiAppLoop.StartupPasteForTest(const AText: string;
  ANowMs: QWord): string;
begin
  Result := LoopStartupPasteFiltered(AText, FStartupMs, ANowMs);
end;

{ U3 启动窗内噪声粘贴剥离（首 3 字节 X10/SGR-mouse 前缀；余部照粘）。 }
function LoopStartupPasteFiltered(const AText: string;
  AStartupMs, ANowMs: QWord): string;
var
  Head: array[0..2] of Byte;
begin
  Result := AText;
  if (ANowMs - AStartupMs) > QWord(1500) then
    Exit;
  if Length(AText) < 3 then
    Exit;
  Head[0] := Byte(AText[1]);
  Head[1] := Byte(AText[2]);
  Head[2] := Byte(AText[3]);
  if not LoopIsNoiseSeq(Head) then
    Exit;
  Result := Copy(AText, 4, Length(AText) - 3);
end;

function TuiAppLoop.IsQuitEvent(const Ev: TEvent): Boolean;
begin
  { 会话尚未装配时（构造早于 OnInit 的窗口）不抢占，纯 core 语义。 }
  if (FSession <> nil) and FSession.GrabsCtrlCFromQuit(Ev) then
    Exit(False);
  Result := inherited IsQuitEvent(Ev);
end;

function TuiAppLoop.IdlePollTimeoutMs: Integer;
begin
  { 双闲才放长：任一活跃（滚动流/重试倒计时）即回落 core 默认仲裁，
    16/250ms 节律不受影响；FSession=nil（启动瞬态）同样回落。
    独立命名（不叫 NextPollTimeout）：core 同名非 virtual，子类同名会被
    FPC 判重复定义；本函数供单测直驱与 OnTick 内决策，主循环实际超时走
    下方对 IdleTickInterval 的赋值。 }
  if (FSession <> nil) and (not FSession.ScrollStreamActive) and
     (not FSession.RetryCountdownActive) then
    Exit(CODE888_TUI_TICK_IDLE_MS);
  Result := inherited NextPollTimeout;
end;

function TuiAppLoop.IdleTimeoutForTest: Integer;
begin
  Result := IdlePollTimeoutMs;
end;

procedure TuiAppLoop.OnInit;
var
  Snap: TSessionSnapshot;
begin
  inherited OnInit;
  { t13d 动画节拍：core AnimTickInterval 默认 33ms（≈30fps），与本仓动画
    标称 15fps 不匹配。单一取 1000 div CODE888_MOTION_FPS（66ms）——节拍
    ≥ 标称 fps 的不变式，且不多画（grok AnimationConfig::tick_interval
    同式 1000/fps）。只在动画门开时经 RequestAnimationFrame 生效。 }
  AnimTickInterval := CODE888_TUI_TICK_ANIM_MS;
  { U3 启动窗锚点：首帧前记 ElapsedMs，evPaste 噪声剥离以此算窗。 }
  FStartupMs := ElapsedMs;
  FStartupKeyDone := False;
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
    { S45b 左栏折叠态：工作区桶、跨会话恒定 → 首帧前注一次。换绑与
      turn 收尾的 RefreshSessionTree 不重复注入，否则会把用户刚折的行
      冲回展开态。 }
    FSession.RestoreTreeFold((FBridge as ITreeFoldPort).TakeTreeFoldKeys);
    { SESSION-TREE 左树：首帧前注入只读 meta 镜像（否则首帧左栏空白，
      直到 /resume 或换绑才出内容）。只读面同 picker（§3）。 }
    RefreshSessionTree;
  end;
end;

procedure TuiAppLoop.Render(var Frame: TFrame);
begin
  { t13d 动画续帧：三仓同构动作（codex status_indicator_widget 在自己
    render 末尾 schedule_frame_in(32ms)；opencode spinner 定时器戳
    requestRender；grok-build schedule_tick 自续 animation_tick 臂）——
    core 已备好公开的 RequestAnimationFrame/AHasWork 钩子，code888 此前
    一次没调，节拍遂塌到空闲轮询 2000ms。
    放在 Render 而非 OnTick：DispatchNoneStep 的次序是 DispatchTick →
    ConsumeAnimationRequest，tick 内布的请求会被同一轮立刻消费掉，下一次
    NextPollTimeout 读到的仍是 AHasWork=False。
    门关（动画开关关 / turn 结束）即不再布请求 → AHasWork=False → core
    回落 CODE888_TUI_TICK_IDLE_MS，空闲 0.5/s 不变（grok TickDemand::None
    不续期、opencode dropLive 停表，同一语义）。 }
  if (FSession <> nil) and FSession.AnimationsEnabled and
     TuiTurnActive(FSession.State.Status.State) then
    RequestAnimationFrame;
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
    { T12 尾帧冲刷：全量帧已按 Buffer 地面真值同步视口，悬空 pending
      至此收敛，直接清位（evResize 常带 RequestRedraw，故吞掉的 pending
      至多滞留一帧；空闲跳过帧尺寸与缓存一致，无 pending 可滞）。 }
    FHasResizePending := False;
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
    efResumeSession:
      begin
        FBridge.ResumeSession(E.Payload);
        PullSwitchSnapshot;
      end;
    efNewSession:
      begin
        FBridge.NewSession;
        PullSwitchSnapshot;
      end;
    efContinueRun: FBridge.ContinueRun;
    efListSessions:
      begin
        RefreshSessionLists;
      end;
    efNeedDirList:
      begin
        { FM-J：失败粘滞即查即用（成功清零；补全侧仍视空，行为不变）。 }
        FSession.SetCompletionDirs(E.Payload,
          FBridge.ListDir(E.Payload), FBridge.ListDirFailed);
      end;
    efOptimizePrompt: FBridge.OptimizePrompt(E.Payload);
    efMermaidSetting: FSession.ApplyRenderMermaid(E.Payload);
    efStatusNote: FSession.SetCopyHint(E.Payload);
    { S45b：折叠是用户动作，事件驱动落盘（每次切换一次写；tick 泵零开销） }
    efTreeFoldSave: (FBridge as ITreeFoldPort).SaveTreeFoldJson(E.Payload);
    efReviewOpen: FSession.OpenReviewDiff;
    { M-memo：/memo 开备忘录 overlay（home/key 装配桥实现编码键后注入） }
    efMemoOpen:
      begin
        FSession.SetMemoHome(FBridge.SessionHome,
          code888.session.EncodeWorkspaceKey(FBridge.SessionRoot));
        FSession.OpenMemo;
      end;
    { t13o：reducer 清不到 core 的 IInputEditor（编辑器在 session 侧），
      真清由这里落地。 }
    efComposerClear: FSession.ClearComposer;
    efAnswerConfirm: FBridge.AnswerConfirm(E.Payload = 'approve',
      code888.tui.session.state.SessionConfirmFeedbackOf(E.Payload));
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

procedure TuiAppLoop.PullSwitchSnapshot;
var
  LSnapPort: ISnapshotPort;
  LWork: IWorkspacePort;
  LFoldPort: IFoldPort;
begin
  if FBridge = nil then
    Exit;
  LSnapPort := FBridge as ISnapshotPort;
  LWork := FBridge as IWorkspacePort;
  LFoldPort := FBridge as IFoldPort;
  FPump.PumpSnapshot(FSession, LSnapPort, LWork, ElapsedMs / 1000.0,
    FFold, LFoldPort, FBridge.SessionHome, FBridge.SessionRoot);
  { 换绑后当前会话 Id 变了（SetSnapshot 落账）→ 左树重算 Loaded/未加载。 }
  RefreshSessionTree;
  { FM-H：换绑附带刷新变更页（DiffQuery 只读，失败收敛空）。 }
  FSession.RefreshChanges;
end;

procedure TuiAppLoop.RefreshSessionLists;
var
  LMetas: TSessionMetaArray;
begin
  if (FBridge = nil) or (FSession = nil) then
    Exit;
  LMetas := FBridge.ListRecent;
  FSession.SetRecentPicker(LMetas);
  FSession.SetCompletionSessions(LMetas);
  FSession.SetTreeSessions(LMetas);
end;

procedure TuiAppLoop.RefreshSessionTree;
begin
  if (FBridge = nil) or (FSession = nil) then
    Exit;
  FSession.SetTreeSessions(FBridge.ListRecent);
end;

procedure TuiAppLoop.HandleEvent(const Ev: TEvent);
var
  Fx: array[0..3] of TTuiEffect;
  N, I: Integer;
  { T12 resize 合并局量（evResize 分支专用；其余分支不动）。 }
  LResizeNew, LOldPending: TLoopResizeNote;
  LResizeNow: QWord;
  LOldHadPending: Boolean;
  { U3 首键窗丢弃量（0=放行，>0=吞键；LoopFilterStartupTypeahead 纯面返回值）。 }
  LDrop: Integer;
begin
  { S45：一切外部输入都可能改变画面 → 下帧重渲；mkMoved 以会话判定为准。 }
  if (Ev.Kind = evMouse) and (Ev.Mouse.Kind = mkMoved) then
    FCache.SetNeedRedraw(False)
  else
    FCache.RequestRedraw;
  case Ev.Kind of
    evKey:
      begin
        { U3 首键窗：窗内首个裸 Esc 即启动幽灵（鼠标/XT 幽灵到不了 evKey，
          core 已解析为 evMouse/能力应答；gsEmpty 首键前恒成立，只查可观测
          覆层）。字节按 core 解析重构 [27] 调纯面，记因走 resize 同道。 }
        LDrop := 0;
        if not FStartupKeyDone then
        begin
          FStartupKeyDone := True;
          if (FSession <> nil) and ((ElapsedMs - FStartupMs) <= QWord(1500)) and
            (Ev.Key.Code = kcEsc) and (Ev.Key.Modifiers = []) and
            (not FSession.State.Recent.Open) and
            (FSession.State.Modal.Root = '') and
            (not FSession.ConfirmOpen) and (not FSession.CompletionOpen) and
            (not FSession.ReviewOpen) and
            (not FSession.PickerRenameMode) and (not FSession.PickerMoveMode) then
            LDrop := LoopFilterStartupTypeahead([27]);
        end;
        if LDrop > 0 then
          LoopRecordResizeError(FResizeNote, 0, 0, 'startup ghost Esc swallowed')
        else
        begin
          N := FSession.ApplyEvent(Ev.Key, Fx);
          for I := 0 to N - 1 do
            EffectToPort(Fx[I]);
        end;
      end;
    evPaste:
      begin
        { U3 启动消毒：窗内噪声前缀剥离后粘余部；窗外/非噪声原样。 }
        FSession.PasteToComposer(
          LoopStartupPasteFiltered(Terminal.PasteText, FStartupMs, ElapsedMs));
      end;
    evResize:
      begin
        { T12 16ms 合并 + T2 记因保持：窗内只记 pending 不 UpdateViewport；
          窗外先冲旧 pending 再处理新事件（各带 T2 记因）；慢 tick 下多帧
          合并天然降级为最新一帧，不补中间帧。尾帧保障：Render 侧每全量帧
          按 Frame.Buffer 实际尺寸 UpdateViewport 并清 pending（地面真值），
          故悬空 pending 永不滞留旧尺寸。自愈语义不变（窄宽下帧 render
          按不等处理自愈），异常落账不静默。 }
        if FSession <> nil then
        begin
          LResizeNew := Default(TLoopResizeNote);
          LResizeNew.Width := Ev.Resize.Width;
          LResizeNew.Height := Ev.Resize.Height;
          LResizeNow := ElapsedMs;
          LOldHadPending := FHasResizePending;
          LOldPending := FResizePending;
          if LoopResizeCoalesce(FResizePending, FHasResizePending,
            LResizeNew, LResizeNow) then
          begin
            { 窗内吞掉：pending 已取最新，只等下次窗外事件/后续帧冲刷。 }
          end
          else
          begin
            if LOldHadPending then
            try
              FSession.UpdateViewport(LOldPending.Width, LOldPending.Height);
            except
              on E: Exception do
                LoopRecordResizeError(FResizeNote, LOldPending.Width,
                  LOldPending.Height, E.Message);
            end;
            try
              FSession.UpdateViewport(Ev.Resize.Width, Ev.Resize.Height);
            except
              on E: Exception do
                LoopRecordResizeError(FResizeNote, Ev.Resize.Width,
                  Ev.Resize.Height, E.Message);
            end;
            FResizePending := LResizeNew;
            FResizePending.AtMs := LResizeNow;
            FHasResizePending := True;
          end;
        end;
        FCache.RequestRedraw;
      end;
    evMouse:
      begin
        { SESSION-TREE 鼠标面：effect 入口（左树点会话行/点 [+] 经窄口发
          efResumeSession/efNewSession，与键路同一出口）。**整槽清零**：
          Fx 是栈上静态数组，槽 1-3 留着上一帧/栈垃圾，若只清槽 0，
          下面的「非 efNone 才发」会把垃圾当真 effect 调 EffectToPort
          （实测 Access violation）。键路分支靠 ApplyEvent 返回的 N 界定
          有效槽，鼠标分支无 N，故必须整体清零。 }
        for I := 0 to 3 do
          Fx[I] := Default(TTuiEffect);
        if FSession.ApplyMouseEffect(Ev.Mouse.Kind, Ev.Mouse.Button,
          Integer(Ev.Mouse.X), Integer(Ev.Mouse.Y), Int64(ElapsedMs),
          Fx) then
          FCache.RequestRedraw;
        for I := 0 to 3 do
          if Fx[I].Kind <> efNone then
            EffectToPort(Fx[I]);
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
  { 左树增量面：turn 结束下降沿重读只读 ListRecent（当前会话元数据此刻
    才落盘）→ 当轮即见自己这行；其余节拍零 IO，空闲 CPU 不受影响。 }
  if FPump.ConsumeTurnEnded then
  begin
    RefreshSessionTree;
    LNeed := True;
  end;
  { t13m 拖选边缘自滚：每拍推进一格（滚完把选区头跟到新露出的行）。
    放在仲裁**之前**——仲裁要用到下面刚读到的 AutoScrollActive 语义。 }
  if FSession.TickAutoScroll then
    LNeed := True;
  { t13b 单点仲裁：滚动 16ms 优先于重试 250ms，互不覆盖；双闲回 -1
    （core 主循环即回落 IdleTickInterval；此处每 tick 按双闲/活跃同步该值，
    空闲关闸 0.1% 的真正生效点——IdlePollTimeoutMs 供单测直驱决策逻辑）。
    t13m 把「拖选边缘自滚」并进 16ms 那一档：自滚不按滚动节拍出帧，主循环
    就回落 2000ms 空闲节拍，拖到边缘会一卡一卡。锚 grok-build 把
    `has_drag_autoscroll()` 列为 TickDemand::Fast 的析取项（app_view.rs:5696）。 }
  TickInterval := LoopArbitrateTick(FSession.ScrollStreamActive or
    FSession.AutoScrollActive, FSession.RetryCountdownActive, TickInterval);
  if (not FSession.ScrollStreamActive) and
     (not FSession.AutoScrollActive) and
     (not FSession.RetryCountdownActive) then
    IdleTickInterval := CODE888_TUI_TICK_IDLE_MS;
  if LNeed then
    FCache.RequestRedraw;
  if (FBridge <> nil) and FBridge.QuitRequested then
    Quit;
end;

end.
