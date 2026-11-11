{ 刀 8（S45j）—— 状态行纯绘制面：整框、文本区间、截断与工作台后缀。

  T4 去向（见 docs/tui/view-ruling.md TUI view 裁决表 #12）：merge→app.status；
  状态条拼装与应用状态行同源，视图侧只留调用（调用方 `session.statusbar`）；
  本单元不改逻辑；REMOVAL_IN：无（keep 薄绘制面）。

  持有什么：**什么都不持**。预览文本与行模型由形参传入
    （`session.statusbar` 装配后传入）。
  不持什么：预览文本的**组装**（单源在 `session.state` 的
    `SessionStatusPreviewText`）、动画帧（`anim`）。

  纯度：区间几何与截断判据在本单元；文本组装不重算。
}
unit code888.tui.session.view.status;

interface

uses
  code888.tui.layout,
  code888.tui.session.view.anim,
  code888.tui.theme,
  nextpas.core.text.builder,
  nextpas.core.tui.buffer,
  nextpas.core.tui.color,
  nextpas.core.tui.style;

procedure SessionViewStatusLineRender(ABuf: TBuffer; LX0, LXMax, LStatusY: Integer;
  const AText, ASpin: string; AAvail: Integer; AAnimOn: Boolean;
  AFrame: QWord; const ATheme: TTuiTheme);

{ 指针/长度版（W2 零分配硬门）：body 已由调用方完成截断与 spinner 拼接，
  本过程只按列写入（SetStringP 零拷贝、零临时串）；AAvail 只用于光标判据。 }
procedure SessionViewStatusLineRenderBody(ABuf: TBuffer;
  LX0, LStatusY: Integer; ABody: PAnsiChar; ABodyLen, AAvail: Integer;
  AAnimOn: Boolean; AFrame: QWord; const ATheme: TTuiTheme);

{ 状态行工作台后缀纯函数（预览 + 双空格 + 快捷键提示；与旧内联逐字节一致）。 }
function SessionViewStatusWBText(const APreview: string): string;
{ 后缀追加版（单源常量；稳态不产生临时串）。 }
procedure SessionViewStatusWBAppend(var ABuilder: TBufStringBuilder);

{ 状态行截断纯函数（R-B13）：按【显示列】整字素裁剪 + 明确省略标记，
  预留动画 7 列 spinner 永不被砍。复用 core TruncateToWidth 单源，杜绝
  按字节撕 UTF-8 / 砍出 "mode" 半截 label（真 tmux realuse-r6-screen）。 }
function SessionViewStatusTruncated(const AText: string; AAvail: Integer): string;

procedure SessionViewStatusSpan(const ALayout: TTuiLayout; AWorkbench: Boolean;
  APad: Integer; out AX0, AXMax: Integer);

{ 状态行主体+spinner 后缀纯函数（截断预留动画 7 列；动画关则无后缀）。 }
function SessionViewStatusBodyText(const APreview, ASpin: string;
  AAvail: Integer; AAnimOn: Boolean): string;

{ D2 双端跟随一致性纯文案面（server CONTRACT §9.4 呈现侧；数据源待 L1
  UDS 面接通，本刀只落文案 + 门测，零装配——无信号时一律回 '' 零扰动；
  命名避开视口跟随词 smFollow/TreeFollow，统一用 跟随/排队位）。
  QueueText：APos<=0 即 ''；宽零回 ''，显示列截断。 }
function SessionViewFollowQueueText(APos: Integer; AWaitMs: Int64;
  AWidth: Integer): string;
function SessionViewFollowStaleText(AWidth: Integer): string;
function SessionViewApprovalSupersededText(AFirstApproved: Boolean;
  AWidth: Integer): string;
function SessionViewCancelAttributionText(AByPeer: Boolean;
  AWidth: Integer): string;
function SessionViewShedRetryText(AWidth: Integer): string;
function SessionViewSnapshotErrorText(AWidth: Integer): string;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.width,
  nextpas.core.tui.base;

const
  { 工作台状态行后缀单源（与旧内联拼接逐字节一致）。 }
  kWBSuffix = '  Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';

procedure SessionViewStatusLineRenderBody(ABuf: TBuffer;
  LX0, LStatusY: Integer; ABody: PAnsiChar; ABodyLen, AAvail: Integer;
  AAnimOn: Boolean; AFrame: QWord; const ATheme: TTuiTheme);
var
  LStyle: TStyle;
  LShimmer: Single;
  LBandPos, LEnd, LWrittenCols: Integer;
begin
  if AAnimOn then
    LStyle := StyleFg(ColorInterp(ATheme.Dim, ATheme.RowFocus,
      SessionViewBreathing(AFrame)))
  else
    { WORKBENCH §3.1：状态行 = 容器内最暗层（Surface 底）。FillRect 只铺到
      LXMax，但主体 SetString 的 fg-only 风格只覆写文本列，后续空格列的
      Surface 底由本处整段重铺保证（否则尾部留 bg0，见 three-band 门测）。 }
    LStyle := StyleFgBg(ATheme.Dim, ATheme.Surface);
  { R-B13：SetStringP 返回实际写入【显示列】数（按字素推进）。cursor 与
    shimmer 一律用列量纲，绝不能拿 ABodyLen（字节）当列偏移——状态行含中文
    banner / 工作台后缀 / '…' 时字节≫列，旧法会让呼吸光标误判消失、扫描带
    从汉字中间起笔写出乱码（真 tmux realuse-r6-screen 同源缺陷）。 }
  LWrittenCols := ABuf.SetStringP(LX0, LStatusY, ABody, ABodyLen,
    MaxInt, LStyle);
  if not AAnimOn then
    Exit;
  LShimmer := SessionViewShimmer(AFrame);
  SessionViewShimmerBand(LShimmer, LWrittenCols, LBandPos, LEnd);
  if LEnd > LBandPos then
    { 按【列区间】上色，不按字节偏移重写字串：保留字素、汉字不被切坏。 }
    ABuf.SetStyle(TRect.Make(LX0 + LBandPos, LStatusY,
      LEnd - LBandPos, 1), ThemeStyleFocus(ATheme));
  if SessionViewStatusCursorOnLen(LWrittenCols, AAvail) then
    ABuf.SetString(LX0 + LWrittenCols, LStatusY, '▍',
      StyleFg(ColorInterp(ATheme.Dim, ATheme.RowFocus,
      SessionViewBreathing(AFrame))));
end;

procedure SessionViewStatusLineRender(ABuf: TBuffer; LX0, LXMax, LStatusY: Integer;
  const AText, ASpin: string; AAvail: Integer; AAnimOn: Boolean;
  AFrame: QWord; const ATheme: TTuiTheme);
var
  LBody: string;
begin
  LBody := SessionViewStatusBodyText(AText, ASpin, AAvail, AAnimOn);
  SessionViewStatusLineRenderBody(ABuf, LX0, LStatusY, PAnsiChar(LBody),
    System.Length(LBody), AAvail, AAnimOn, AFrame, ATheme);
end;

function SessionViewStatusWBText(const APreview: string): string;
begin
  Result := APreview + kWBSuffix;
end;

procedure SessionViewStatusWBAppend(var ABuilder: TBufStringBuilder);
begin
  ABuilder.AppendStr(kWBSuffix);
end;

function SessionViewStatusTruncated(const AText: string; AAvail: Integer): string;
var
  LKeepCols: Integer;
begin
  { 稳态零分配：按显示列判超宽；纯 ASCII/中文都不用按字节裁。 }
  LKeepCols := AAvail - 7;
  if LKeepCols < 0 then
    LKeepCols := 0;
  if Integer(StringDisplayWidth(AText)) <= LKeepCols then
    Exit(AText);
  if LKeepCols = 0 then
    Exit('');
  { 省略标记占 1 列：正文按整字素裁到 LKeepCols-1 列 + '…'。 }
  Result := TruncateToWidth(AText, LKeepCols - 1) + '…';
end;

procedure SessionViewStatusSpan(const ALayout: TTuiLayout; AWorkbench: Boolean;
  APad: Integer; out AX0, AXMax: Integer);
begin
  if AWorkbench then
  begin
    AX0 := ALayout.Workbench.X + 2 + APad;
    AXMax := ALayout.Workbench.X + ALayout.Workbench.Width - 2 - APad;
  end
  else
  begin
    AX0 := ALayout.Status.X + APad;
    AXMax := ALayout.Status.X + ALayout.Status.Width - APad;
  end;
  if AXMax < AX0 then
    AXMax := AX0;
end;

function SessionViewStatusBodyText(const APreview, ASpin: string;
  AAvail: Integer; AAnimOn: Boolean): string;
begin
  Result := SessionViewStatusTruncated(APreview, AAvail);
  if AAnimOn then
    Result := Result + ' ' + ASpin;
end;

function SessionViewFollowClip(const S: string; AWidth: Integer): string;
begin
  if AWidth <= 0 then
    Exit('');
  if Integer(StringDisplayWidth(S)) > AWidth then
    Result := TruncateToWidth(S, AWidth)
  else
    Result := S;
end;

function SessionViewFollowQueueText(APos: Integer; AWaitMs: Int64;
  AWidth: Integer): string;
var
  LWait: string;
begin
  if (APos <= 0) or (AWidth <= 0) then
    Exit('');
  if AWaitMs < 0 then
    LWait := '预计 --'
  else
    LWait := '预计 ~' + IntToStr(AWaitMs div 1000) + 's';
  Result := SessionViewFollowClip('排队 #' + IntToStr(APos) + ' · ' +
    LWait + ' · Esc 取消排队', AWidth);
end;

function SessionViewFollowStaleText(AWidth: Integer): string;
begin
  if AWidth <= 0 then
    Exit('');
  Result := SessionViewFollowClip('远端 stale · 重连补齐中', AWidth);
end;

function SessionViewApprovalSupersededText(AFirstApproved: Boolean;
  AWidth: Integer): string;
begin
  if AWidth <= 0 then
    Exit('');
  if AFirstApproved then
    Result := SessionViewFollowClip(
      '已被对端先决：同意（你的选择未生效）· approval-superseded', AWidth)
  else
    Result := SessionViewFollowClip(
      '已被对端先决：拒绝（你的选择未生效）· approval-superseded', AWidth);
end;

function SessionViewCancelAttributionText(AByPeer: Boolean;
  AWidth: Integer): string;
begin
  if AWidth <= 0 then
    Exit('');
  if AByPeer then
    Result := SessionViewFollowClip('已取消（对端）', AWidth)
  else
    Result := SessionViewFollowClip('已取消（本端）', AWidth);
end;

function SessionViewShedRetryText(AWidth: Integer): string;
begin
  if AWidth <= 0 then
    Exit('');
  Result := SessionViewFollowClip('排队已满 · 稍后重试（local-d37）', AWidth);
end;

function SessionViewSnapshotErrorText(AWidth: Integer): string;
begin
  if AWidth <= 0 then
    Exit('');
  Result := SessionViewFollowClip('快照读取失败 · 显示旧帧', AWidth);
end;

end.
