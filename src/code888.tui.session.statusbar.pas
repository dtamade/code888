{ S45h —— 状态条与 `/status` 控制器（组合面）：快照态落账 + 配置注入 +
  外进程 command 段 runner 的接线与泵 + **状态行预览文本与帧段绘制**。
  归属：从 `code888.tui.session` 搬出的状态条**全链**面——状态快照落账
  （K103，保留异步 CommandSeg）、状态行设置注入（K102/K108）、状态行只读
  出口、command runner 接线/视口更新/输出落账/泵/请求刷新，以及 S45h
  视图装配刀接进来的状态行**预览文本（K83）+ 行绘制（刀 40/S20 容器带）**。

  持有什么：一件**runner 实例**（FStatusRunner = 外进程 command 段轮询器；
    惰性创建——未配置 command 时不占资源）。
  不持有什么：状态条与状态本体（都在 reducer：`FState.Status` /
    `FState.StatusLine`，只读借用裸指针）。重试倒计时与 note（会话侧字段，
    按地址借——每快照/每 tick 改写）、渲染时钟（同）、复制 hint（剪贴板
    单元自持，经只读窄口投影）、滚动条拖拽中（指针侧自持，经谓词窄口）、
    工作台启用判定（子视图单元自持，经谓词窄口）——四项都**只借不转移**。

  纯度：padding 钳制 / 活性判定 / 预览文本拼装的决策单源在
    `code888.tui.app.status`（ClampStatusPadding / HasStatusItem）与
    `code888.tui.session.state`（SessionStatusPreviewText）；几何区间与
    动画门在 `code888.tui.session.view.status`（StatusSpan /
    StatusWBText / StatusLineRender）与 `code888.tui.session.view.anim`（AnimGate / SpinnerChar）——本单元只执行。
}
unit code888.tui.session.statusbar;

interface

uses
  nextpas.core.base,
  nextpas.core.text.builder,
  nextpas.core.tui.buffer,
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.session.clipop,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.session.escarm,
  code888.tui.session.state,
  code888.tui.theme,
  code888.tui.session.view.anim,
  code888.tui.session.view.status,
  code888.tui.statusproc;

type
  PTuiState = ^TTuiState;
  TSessionStatusRunner = code888.tui.statusproc.TStatusCmdRunner;
  { runner 实例的**字段地址**（不是实例）——实例仍由会话侧持有，因为 public
    面 `StatusRunner` 属性直读那个字段；本单元只惰性创建/配置/泵它。 }
  PTSessionStatusRunner = ^TSessionStatusRunner;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionClock = code888.tui.session.state.TSessionClock;
  PTSessionClock = ^TSessionClock;
  TSessionRetryCountdown = code888.tui.session.state.TSessionRetryCountdown;
  { 倒计时 record 每 tick 被 SessionRetryDecayS 回写 —— 借字段地址。 }
  PTSessionRetryCountdown = ^TSessionRetryCountdown;
  { 重试 note 是会话侧字符串字段，每快照换装 —— 借字段地址。 }
  PStrField = ^string;
  { 滚动条拖拽中谓词窄口（指针侧自持，动画门要判「动起来了别闪」）。 }
  TScrollDraggingFn = function: Boolean of object;
  { 工作台启用谓词窄口（子视图侧自持；状态行按容器带/整行两态排版）。 }
  TWorkbenchActiveFn = function(const ALayout: TSessionLayout): Boolean of object;
  { t13w：arm/召回只读投影（会话自持瞬态 + 时钟现算；状态条渲染面消费。
    与 `TCopyHintFn` 同形跨域窄口——渲染只读，不推进时钟）。 }
  TEscHintFn = procedure(out AArmed, AHasStash,
    AComposerEmpty: Boolean) of object;
  { D2 双端跟随一致性只读投影（会话自持瞬态，状态条渲染面消费；
    与 `TCopyHintFn` 同形跨域窄口——渲染只读，不推进时钟。
    AQueuePos<=0 即无排队；四者全空即无跟随注记，零扰动。
    数据源待 L1 长连接接通，本刀生产者为会话 setters（门测驱动），
    daemon 事件到达后由 loop 经同 setters 注入，不改签名。
    P2-37 起带对端取消位 ACancelPeer（与 ACancelLocal 正交双段）。 }
  TFollowStateFn = procedure(out AQueuePos: Integer;
    out AQueueWaitMs: Int64; out AStale, ACancelLocal: Boolean;
    out ACancelPeer: Boolean; out AUdsError: string) of object;

  TStatusBarCtl = class
  public
    constructor Create(AState: PTuiState; ARunner: PTSessionStatusRunner;
      const ATheme: TSessionTheme; AClock: PTSessionClock;
      ARetry: PTSessionRetryCountdown; ARetryNote: PStrField;
      AScrollDragging: TScrollDraggingFn; AWorkbenchActive: TWorkbenchActiveFn;
      ACopyHint: TCopyHintFn; AEscHint: TEscHintFn;
      AFollowState: TFollowStateFn);
    { P2-165 热切换：状态条渲染配色换装。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 状态快照落账（loop 快照分支；K103 保留既有异步 CommandSeg） }
    procedure UpdateStatus(const AInfo: TTuiStatusInfo);
    { 状态行设置注入（launch 于 config 读键后调用；渲染消费） }
    procedure ApplyStatusLine(const AMode: TStatusLineMode;
      const AItems: TStatusLineItemArray; APadding: Integer);
    function StatusLineMode: TStatusLineMode;
    function StatusLineItems: TStatusLineItemArray;

    { 外进程 command 段 runner 接线（launch 注入 Configure，loop 泵，
      ConsumeDisplay 变更才 Apply；空跳过渲染单点已在 TuiStatusLineItems
      case 分支；slmOff / 无 slCommand 隐藏≠继续烧进程由活性门保证） }
    procedure ConfigureStatusCommand(const ACmd, ARoot: string;
      AIntervalSec: Integer);
    procedure UpdateViewport(ACols, ARows: Integer);
    procedure ApplyStatusCommandOutput(const AText: string);
    function PumpStatusCommand(ANowSec: Double): Boolean;
    procedure RequestStatusRefresh;

    { K83：状态行文本组装（渲染消费 + 门测直测面） }
    function StatusLinePreview: string;
    { 帧段绘制（面板段：工作台带内最暗层 / 带外整行留白 + spinner） }
    procedure RenderLine(ABuf: TBuffer; const ALayout: TSessionLayout);
  private
    { 状态行组装缓冲：容量跨帧复用，稳态（无内容变化）零堆分配。 }
    FLine: TBufStringBuilder;
    FState: PTuiState;
    PRunner: PTSessionStatusRunner;
    FTheme: TSessionTheme;
    PClock: PTSessionClock;
    PRetry: PTSessionRetryCountdown;
    PRetryNote: PStrField;
    FScrollDragging: TScrollDraggingFn;
    FWorkbenchActive: TWorkbenchActiveFn;
    FCopyHint: TCopyHintFn;
    FEscHint: TEscHintFn;
    FFollowState: TFollowStateFn;
    { 预览文本追加（RenderLine 与 StatusLinePreview 共用同一组装逻辑）。 }
    procedure BuildPreviewInto(var ABuilder: TBufStringBuilder);
  end;

{ G23 turn 进度纯文本（事件触发面：turn 起止沿由调用方显式开后组装，
  非每帧；非活跃/负窗即空；秒截断；默认状态行不自动拼接）。 }
function SessionTurnProgressText(AActive: Boolean; AElapsedSec: Double): string;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.view,
  nextpas.core.text.width,
  nextpas.core.tui.base,
  nextpas.core.tui.style;

constructor TStatusBarCtl.Create(AState: PTuiState;
  ARunner: PTSessionStatusRunner; const ATheme: TSessionTheme;
  AClock: PTSessionClock; ARetry: PTSessionRetryCountdown;
  ARetryNote: PStrField; AScrollDragging: TScrollDraggingFn;
  AWorkbenchActive: TWorkbenchActiveFn; ACopyHint: TCopyHintFn;
  AEscHint: TEscHintFn; AFollowState: TFollowStateFn);
begin
  inherited Create;
  FState := AState;
  PRunner := ARunner;
  FTheme := ATheme;
  PClock := AClock;
  PRetry := ARetry;
  PRetryNote := ARetryNote;
  FScrollDragging := AScrollDragging;
  FWorkbenchActive := AWorkbenchActive;
  FCopyHint := ACopyHint;
  FEscHint := AEscHint;
  FFollowState := AFollowState;
  FLine.Init(256);
end;

procedure TStatusBarCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TStatusBarCtl.Destroy;
begin
  FLine.Done;
  inherited Destroy;
end;

procedure TStatusBarCtl.UpdateStatus(const AInfo: TTuiStatusInfo);
var
  LKeep: string;
begin
  { K103：CommandSeg 为 runner 异步面（非快照驱动），UpdateStatus 来自
    loop 快照分支的 St 重建（不含 CommandSeg）→ 保留既有异步段，避免
    每快照 tick 清空已得外进程文本。 }
  LKeep := FState^.Status.CommandSeg;
  FState^.Status := AInfo;
  FState^.Status.CommandSeg := LKeep;
end;

{ 刀 40：状态行设置注入（launch 于 config 读键后调用；渲染消费）。
  K102：落 AState（reducer /status 直改同源）
  K108：+ padding 0..16 钳制（锚 grok MAX_PADDING_PER_SIDE） }
procedure TStatusBarCtl.ApplyStatusLine(const AMode: TStatusLineMode;
  const AItems: TStatusLineItemArray; APadding: Integer);
begin
  FState^.StatusLine.Mode := AMode;
  FState^.StatusLine.Items := AItems;
  FState^.StatusLine.Padding := ClampStatusPadding(APadding);
end;

function TStatusBarCtl.StatusLineMode: TStatusLineMode;
begin
  Result := FState^.StatusLine.Mode;
end;

function TStatusBarCtl.StatusLineItems: TStatusLineItemArray;
begin
  Result := FState^.StatusLine.Items;
end;

procedure TStatusBarCtl.ConfigureStatusCommand(const ACmd, ARoot: string;
  AIntervalSec: Integer);
begin
  if PRunner^ = nil then
    PRunner^ := TSessionStatusRunner.Create;
  PRunner^.Configure(ACmd, ARoot, AIntervalSec);
end;

procedure TStatusBarCtl.UpdateViewport(ACols, ARows: Integer);
begin
  if PRunner^ <> nil then
    PRunner^.UpdateViewport(ACols, ARows);
end;

procedure TStatusBarCtl.ApplyStatusCommandOutput(const AText: string);
begin
  FState^.Status.CommandSeg := AText;
end;

function TStatusBarCtl.PumpStatusCommand(ANowSec: Double): Boolean;
var
  LActive: Boolean;
  LDisp: string;
begin
  Result := False;
  if PRunner^ = nil then
    Exit;
  LActive := (FState^.StatusLine.Mode = slmBuiltin) and
    HasStatusItem(FState^.StatusLine.Items, slCommand);
  PRunner^.Pump(ANowSec, LActive);
  if PRunner^.ConsumeDisplay(LDisp) then
  begin
    ApplyStatusCommandOutput(LDisp);
    Result := True;
  end;
end;

procedure TStatusBarCtl.RequestStatusRefresh;
begin
  if PRunner^ <> nil then
    PRunner^.RequestRefresh;
end;

{ D2 跟随注记拼接纯函数（空段跳过，双空格分隔；const 零拷贝）。 }
function FollowNoteJoin(const ABase, APart: string): string;
begin
  if APart = '' then
    Exit(ABase);
  if ABase = '' then
    Exit(APart);
  Result := ABase + '  ' + APart;
end;

{ K83：状态行文本组装单源见 session.state（SessionStatusPreviewText
  值语义组装；RenderLine 消费 + 门测直测面）；本方法仅打包实例态。
  刀 40：off → 空（整行留白契约，布局 rect 恒在）；builtin → 段集拼装。
  K83：RetryNote 次前插段——快照派生态（非空即显示，无独立时钟）；
  刀 50：CopyHint 保持最显著位（双守卫：非空 + 未过期）。
  K88：note 尾缀活倒数「· 等 Ns」（装配展示秒由 SetSnapshot 预卷 +
  UpdateRetryCountdown 推进；≤0 无尾——过渡瞬态不臆造数字） }
procedure TStatusBarCtl.BuildPreviewInto(var ABuilder: TBufStringBuilder);
var
  LView: TSessionStatusPreview;
  LHint: string;
  LUntil: Double;
  LQPos: Integer;
  LQWait: Int64;
  LStale, LCancelLocal, LCancelPeer: Boolean;
  LUdsErr: string;
begin
  FCopyHint(LHint, LUntil);
  LView.Status := FState^.Status;
  LView.Items := FState^.StatusLine.Items;
  LView.RetryNote := PRetryNote^;
  LView.RetryRemainS := PRetry^.RemainS;
  LView.CopyHint := LHint;
  LView.CopyHintUntil := LUntil;
  LView.FailureNote := FState^.FailureNote;
  { R-B52：待接受的项目层放宽规则提示（常驻，与 FailureNote 同层无 TTL）。 }
  LView.ProjectNote := FState^.ProjectNote;
  { D2 跟随注记尾缀（四者全空即 ''，下游零扰动；格式化宽度取 120 足容，
    最终截断仍由渲染侧 StatusBodyText 按 AAvail 收敛；
    P2-37 本端/对端取消双段正交，双置位即双段并列）。 }
  FFollowState(LQPos, LQWait, LStale, LCancelLocal, LCancelPeer, LUdsErr);
  LView.FollowNote := '';
  if LQPos > 0 then
    LView.FollowNote := SessionViewFollowQueueText(LQPos, LQWait, 120);
  if LStale then
    LView.FollowNote := FollowNoteJoin(LView.FollowNote,
      SessionViewFollowStaleText(120));
  if LCancelLocal then
    LView.FollowNote := FollowNoteJoin(LView.FollowNote,
      SessionViewCancelAttributionText(False, 120));
  if LCancelPeer then
    LView.FollowNote := FollowNoteJoin(LView.FollowNote,
      SessionViewCancelAttributionText(True, 120));
  { D-UDS-L1 UDS 错行尾缀（非空即 hard-error 注记，静态行文 + 明细 retained
    在会话 FUdsError 可读出口；空串零扰动）。 }
  if LUdsErr <> '' then
    LView.FollowNote := FollowNoteJoin(LView.FollowNote,
      SessionViewSnapshotErrorText(120));
  LView.NowSec := PClock^.NowSec;
  SessionStatusPreviewTextInto(FState^.StatusLine.Mode, LView, ABuilder);
end;

function TStatusBarCtl.StatusLinePreview: string;
var
  LBuilder: TBufStringBuilder;
begin
  LBuilder.Init(256);
  try
    BuildPreviewInto(LBuilder);
    Result := LBuilder.ToString;
  finally
    LBuilder.Done;
  end;
end;

function SessionTurnProgressText(AActive: Boolean; AElapsedSec: Double): string;
var
  LSec: Int64;
begin
  Result := '';
  if not AActive then
    Exit;
  if AElapsedSec < 0 then
    Exit;
  LSec := Trunc(AElapsedSec);
  Result := 'working ' + IntToStr(LSec) + 's';
end;

procedure TStatusBarCtl.RenderLine(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LFrame: QWord;
  LSpin: string;
  LX0, LXMax, LAvail, LKeep: Integer;
  LWB: Boolean;
  LPad: Integer;
  LAnimOn: Boolean;
  LArmed, LHasStash, LComposerEmpty: Boolean;
  LBody: TStringView;
  LClipped: string;
begin
  LPad := ClampStatusPadding(FState^.StatusLine.Padding);
  LWB := FWorkbenchActive(ALayout);
  { t13w：arm/召回投影（会话瞬态 + 时钟现算；只读）。narrow 下 Hint 矩形
    让位给工作台（`TFrameCtl.Hint` 首行即退），状态后缀是唯一可见的
    shortcuts 面——arm 在此换后缀（grok shortcuts_bar 全替换同形）。 }
  FEscHint(LArmed, LHasStash, LComposerEmpty);
  { 预览 + 工作台后缀单源见 session.view（StatusWBAppend 纯函数）。
    t13w：arm 有效时后缀换成确认提示；composer 空且有槽时换成召回提示；
    其余沿旧文（下游 `StatusLineRender` 按 span 钳制，不溢出）。
    t13x：narrow/short 合并行面已迁 `TFrameCtl.Composer`（LAYOUT §2.4），
    本处只动活着的 LWB 面。 }
  FLine.Clear;
  BuildPreviewInto(FLine);
  { R-B24：状态行关闭（/status 无参切换）时整行不渲染——旧实现仍追加
    工作台快捷键后缀，留下半截状态行。 }
  if (FState^.StatusLine.Mode = slmOff) then
  begin
    FLine.Clear;
    LWB := False;
  end
  else if LWB then
  begin
    SessionViewStatusSpan(ALayout, LWB, LPad, LX0, LXMax);
    if LArmed then
    begin
      FLine.AppendStr('  ');
      FLine.AppendStr(SessionEscArmHintText(kHintNoClip));
    end
    else if LComposerEmpty and LHasStash then
    begin
      FLine.AppendStr('  ');
      FLine.AppendStr(SessionStashRecallHintText(kHintNoClip));
    end
    else
      SessionViewStatusWBAppend(FLine);
  end;
  { X 区间单源见 session.view（StatusSpan 纯函数：两态几何 + 末端钳制）。 }
  SessionViewStatusSpan(ALayout, LWB, LPad, LX0, LXMax);
  if LWB then
  begin
    { 状态行 = 容器内最暗层（fg1/Dim；WORKBENCH §3.1 Surface 底）：
      S20 后位于 Status rect（切换条/子视图区上方），非底边上 1 行。
      底色按文本 span 铺（StatusSpan 区间；span 外为容器底 Border 色——
      span 只管文本区间与 spinner，不定整行底；three band 门测取 span 内列）。 }
    ABuf.FillRect(TRect.Make(LX0, ALayout.Status.Y,
      LXMax - LX0, 1), ' ', StyleFgBg(FTheme.Soft, FTheme.Surface));
  end
  else
    ABuf.ClearRect(ALayout.Status);
  { 动画门谓词单源见 session.view（AnimGate 纯函数；三调用点同谓词语义）；
    主体/shimmer/呼吸光标整框单源见 session.view（StatusLineRenderBody）。 }
  LFrame := SessionViewAnimFrame(PClock^.NowSec);
  LAnimOn := SessionViewAnimGate(FState^.AnimationsEnabled,
    FScrollDragging(), TuiTurnActive(FState^.Status.State));
  if LAnimOn then
    LSpin := SessionViewSpinnerChar(LFrame)
  else
    LSpin := '';
  { R-B13：截断按【显示列】整字素裁剪 + … 省略标记，复用
    view.status.SessionViewStatusTruncated 单源（杜绝按字节撕 UTF-8 / 砍出
    "mode" 半截 label）。稳态不超宽时零分配：StringDisplayWidth 只读
    builder 的 view；仅超宽时才重建 FLine（非稳态允许一次分配）。 }
  LAvail := LXMax - LX0;
  LKeep := LAvail - 7;
  if LKeep < 0 then
    LKeep := 0;
  if Integer(StringDisplayWidth(PByte(FLine.AsView.Data), FLine.Len)) > LKeep then
  begin
    LClipped := SessionViewStatusTruncated(FLine.ToString, LAvail);
    FLine.Clear;
    FLine.AppendStr(LClipped);
  end;
  if LAnimOn then
  begin
    FLine.AppendChar(' ');
    FLine.AppendStr(LSpin);
  end;
  LBody := FLine.AsView;
  SessionViewStatusLineRenderBody(ABuf, LX0, ALayout.Status.Y, LBody.Data,
    Integer(LBody.Len), LAvail, LAnimOn, LFrame, FTheme);
end;

end.
