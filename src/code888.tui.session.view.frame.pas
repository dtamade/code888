{ 刀 8（S45j）—— 帧装配与视口渲染：帧段顺序、视口绘制、消息派发、键路
  映射、导航环、hint 带。

  持有什么：**什么都不持**。布局、缓冲、模型、渲染器都是形参或只读借用。
  不持有什么：任何面板/浮层的内部几何——那些在 `panel` / `modal` / `slash` /
    `picker` / `status` / `subview`。

  纯度：帧段顺序与几何的决策单源在本单元；段内绘制全部委托给各关注点单元
    的 `…Render`，本单元不重算任何一段。
}
unit code888.tui.session.view.frame;

interface

uses
  code888.tui.app,
  code888.tui.app.view,
  code888.tui.input,
  code888.tui.keybinds,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.render,
  code888.tui.scroll,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.selection,
  code888.tui.session.state,
  code888.tui.session.view.anim,
  code888.tui.session.view.coord,
  code888.tui.session.view.fold,
  code888.tui.session.view.geom,
  code888.tui.session.view.hover,
  code888.tui.session.view.panel,
  code888.tui.session.view.seam,
  code888.tui.theme,
  code888.tui.tree,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style;

{ t17b：key 映射窄口（session 不直命名 TTuiInputMap 类型）。 }
function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;

function SessionViewDefaultKeybinds: TKeybindMap;

procedure SessionViewNavCell(AState: TReqSpanState; const ATheme: TTuiTheme;
  AHot: Boolean; out AGlyph: string; out AStyle: TStyle);

function SessionViewScrollActive(ATotal: Int64; AHeight: Integer): Boolean;

function SessionViewWrapWidth(ABufWidth: Integer; AActive: Boolean): Integer;

procedure SessionViewScrollRegion(out ARegion: TuiScrollRegion;
  ATotal: Int64; AVisible: Integer; AOffset: Int64);

procedure SessionViewScrollTrack(const AScroll: TRect;
  out ALTrack, AStored: TRect);

{ 提示行文本纯函数（常文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewHintText(AWidth: Integer): string;

{ D2 主空态占位纯函数（TC-EDGE-001 文案层：messages=[] 时主列不再留白；
  宽零回 ''，显示列截断；调用方 Dim 绘制）。 }
function SessionViewEmptyMainText(AWidth: Integer): string;

procedure SessionViewNavRingPaint(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ANav: TSessionNavRing; const ACells: array of TNavTickCellRec;
  const ATheme: TTuiTheme);

procedure SessionViewViewportRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AView: TTuiViewState; var AFollow: TSessionFollowAnchor;
  const ATree: TResponseTree; const ANavRoots: array of TReqSpanState;
  ATurnActive: Boolean; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; var AFold: TScrollbackFoldOptions;
  const AFoldExpanded: array of Int64;
  const AFoldTree: array of string; const ASel: TTextSelection;
  var AUnseen: TSessionUnseen; var AHover: TSessionHover;
  const ASpans: TTuiLinkOverlay; const ACells: array of TNavTickCellRec;
  const ANav: TSessionNavRing;
  AViewH, AViewTop: Integer;
  ANowSec: Double;
  AImagePixels: Boolean; const ATheme: TTuiTheme);

function SessionViewDispatchMsg(const AMsg: TTuiMsg; AIsEdit: Boolean;
  AOnEditor: TSessionMsgEditorFn; AOnDispatch: TSessionMsgDispatchFn;
  AOnEnter: TSessionMsgEnterFn; AOnSlashCmd: TSessionMsgSlashCmdFn;
  AOnModal: TSessionMsgModalFn; AOnSlashTab: TSessionMsgSlashTabFn;
  ANowSec: Double; out AEffects: array of TTuiEffect): Integer;

procedure SessionViewFrameRender(ABuf: TBuffer; AWidth, AHeight: Integer;
  APanelsVisible, ATreeWanted: Boolean; AEditorLines: Integer;
  ASubviewActive: Boolean; AConfirmLines: Integer;
  var AViewport: TSessionViewport; var AScroll: TuiScrollState;
  const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  var AUnseen: TSessionUnseen; const AView: TTuiViewState;
  const AFollow: TSessionFollowAnchor;
  AOnNavRing: TSessionFrameNavFn; AOnViewport: TSessionFrameViewportFn;
  AOnTree: TSessionFrameTreeFn;
  AOnScroll: TSessionFrameScrollFn; AOnPanels: TSessionFramePanelsFn;
  AOnOverlays: TSessionFrameOverlaysFn);

implementation

function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;
var
  LMap: TTuiInputMap;
begin
  LMap := TuiMapKeyBinds(AKey, AViewH, ABinds);
  AAction := LMap.Action;
  AArg := LMap.Arg;
  AArgStr := LMap.ArgStr;
  Result := LMap.Handled;
end;

function SessionViewDefaultKeybinds: TKeybindMap;
begin
  Result := DefaultKeybinds;
end;

procedure SessionViewNavCell(AState: TReqSpanState; const ATheme: TTuiTheme;
  AHot: Boolean; out AGlyph: string; out AStyle: TStyle);
begin
  case AState of
    rsFailed:
      begin
        AGlyph := 'x';
        AStyle := StyleFg(ATheme.Err);
      end;
    rsActive:
      begin
        AGlyph := '*';
        AStyle := StyleFg(ATheme.Ok);
      end;
  else
    begin
      AGlyph := 'o';
      AStyle := StyleFg(ATheme.Dim);
    end;
  end;
  if AHot then
    AStyle.AddMod := [mbBold];
end;

function SessionViewScrollActive(ATotal: Int64; AHeight: Integer): Boolean;
begin
  Result := ATotal > AHeight;
end;

function SessionViewWrapWidth(ABufWidth: Integer; AActive: Boolean): Integer;
begin
  Result := ABufWidth;
  if AActive then
    Dec(Result);
end;

procedure SessionViewScrollRegion(out ARegion: TuiScrollRegion;
  ATotal: Int64; AVisible: Integer; AOffset: Int64);
begin
  ARegion := Default(TuiScrollRegion);
  ARegion.Total := ATotal;
  ARegion.Visible := AVisible;
  ARegion.Offset := AOffset;
end;

procedure SessionViewScrollTrack(const AScroll: TRect;
  out ALTrack, AStored: TRect);
begin
  ALTrack := TRect.Make(AScroll.X + AScroll.Width - 1,
    AScroll.Y, 1, AScroll.Height);
  AStored := TRect.Make(ALTrack.X, 0, 1, ALTrack.Height);
end;

function SessionViewHintText(AWidth: Integer): string;
begin
  Result := 'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  if AWidth <= 0 then
    Exit('');
  { 截断口径单源（L3）：显示列收敛。 }
  Result := ClipToWidth(Result, AWidth);
end;

function SessionViewEmptyMainText(AWidth: Integer): string;
begin
  Result := '空会话 · 输入消息开始，或输入 /help 查看命令';
  if AWidth <= 0 then
    Exit('');
  Result := ClipToWidth(Result, AWidth);
end;

procedure SessionViewNavRingPaint(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ANav: TSessionNavRing; const ACells: array of TNavTickCellRec;
  const ATheme: TTuiTheme);
var
  I: Integer;
  LGlyph: string;
  LStyle: TStyle;
begin
  if not ANav.Visible then
    Exit;
  for I := 0 to System.Length(ACells) - 1 do
  begin
    SessionViewNavCell(ACells[I].State, ATheme, ACells[I].Hot,
      LGlyph, LStyle);
    ABuf.SetString(ANav.Rect.X + ACells[I].DX,
      ALayout.Scrollback.Y + ANav.Rect.Y + ACells[I].DY, LGlyph, LStyle);
  end;
end;

procedure SessionViewViewportRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AView: TTuiViewState; var AFollow: TSessionFollowAnchor;
  const ATree: TResponseTree; const ANavRoots: array of TReqSpanState;
  ATurnActive: Boolean; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; var AFold: TScrollbackFoldOptions;
  const AFoldExpanded: array of Int64;
  const AFoldTree: array of string; const ASel: TTextSelection;
  var AUnseen: TSessionUnseen; var AHover: TSessionHover;
  const ASpans: TTuiLinkOverlay; const ACells: array of TNavTickCellRec;
  const ANav: TSessionNavRing;
  AViewH, AViewTop: Integer;
  ANowSec: Double;
  AImagePixels: Boolean; const ATheme: TTuiTheme);
var
  LW: Integer;
  LRow0: Int64;
  LShort, LStep, LI: Integer;
  LRow0b: Int64;
begin
  SessionViewFoldOptionsInto(AFoldExpanded, AFold);
  if System.Length(ATree.Nodes) > 0 then
  begin
    LW := ALayout.Scrollback.Width - 8;
    if LW < 16 then
      LW := 16;
    SessionViewTreeFoldSpansInto(ATree, AFoldTree, ANavRoots, ATurnActive,
      LW, AFold.TreeSpans);
    AFollow.ChromeRows := SessionViewChromeRows(AFold.TreeSpans);
  end
  else
  begin
    AFollow.ChromeRows := 0;
    AFold.TreeSpans := nil;
  end;
  SessionFollowNewGen(AFollow, AModel.Generation, AFollow.ChromeRows <> 0);
  LRow0 := SessionViewRow0(AModel.TotalRows, AFollow.ChromeRows,
    AFollow.Slack, ALayout.Scrollback.Height, AView);
  if SessionViewIsFollow(AView) then
    for LI := 1 to 3 do
    begin
      LShort := ARenderer.MeasureViewShortfall(AModel, LRow0, AFold,
        ALayout.Scrollback.Height);
      if (LShort <= 0) or (LRow0 <= 0) then
        Break;
      LStep := SessionFollowConvergeStep(LShort, LRow0);
      LRow0 := LRow0 - LStep;
      AFollow.Slack := AFollow.Slack + LStep;
    end;
  ARenderer.Render(AModel, LRow0, ABuf,
    DefaultRenderTheme(ATheme), AFold, ASel, ALayout.Scrollback.Height,
    ALayout.Scrollback.Y, AImagePixels, ALayout.Scrollback.X,
    ALayout.Scrollback.Width);
  { D2 主空态占位：零行时主列首行一句 Dim 指引（非空帧零扰动；
    高度零由 Clip 隐式保，宽零文本函数回 ''）。 }
  if AModel.TotalRows = 0 then
    ABuf.SetString(ALayout.Scrollback.X, ALayout.Scrollback.Y,
      SessionViewEmptyMainText(ALayout.Scrollback.Width),
      ThemeStyleDim(ATheme));
  SessionUnseenNoteRender(AUnseen, SessionViewIsFollow(AView),
    AModel.TotalRows, ANowSec);
  { 锚行在 normal/wide 由 frame.Hint 承担（可闪烁）；narrow/short 无 Hint
    行，退回主列首行静态提示（闪烁会擦掉底下的 scrollback 行，故不闪）。 }
  if (ALayout.Hint.Height < 1) and (not SessionViewIsFollow(AView)) and
    (AUnseen.Unseen > 0) then
    ABuf.SetString(ALayout.Scrollback.X, ALayout.Scrollback.Y,
      SessionViewUnseenText(AUnseen.Unseen),
      ThemeStyleFocus(ATheme));
  LRow0b := SessionViewRow0(AModel.TotalRows, AFollow.ChromeRows,
    AFollow.Slack, AViewH, AView);
  SessionViewHoverHighlight(ABuf, ALayout.Scrollback, AHover, AModel,
    ARenderer, LRow0b, AViewH);
  SessionViewNodeHover(ABuf, ALayout.Scrollback, AHover, AModel,
    ARenderer, LRow0b, AViewH);
  SessionViewNavRingPaint(ABuf, ALayout, ANav, ACells, ATheme);
end;

function SessionViewDispatchMsg(const AMsg: TTuiMsg; AIsEdit: Boolean;
  AOnEditor: TSessionMsgEditorFn; AOnDispatch: TSessionMsgDispatchFn;
  AOnEnter: TSessionMsgEnterFn; AOnSlashCmd: TSessionMsgSlashCmdFn;
  AOnModal: TSessionMsgModalFn; AOnSlashTab: TSessionMsgSlashTabFn;
  ANowSec: Double; out AEffects: array of TTuiEffect): Integer;
var
  LHandled: Boolean;
begin
  if AIsEdit then
  begin
    AOnEditor(AMsg, AEffects, LHandled);
    if LHandled then
      Exit(0);
  end;
  case AMsg.Action of
    taEnter:
      begin
        Result := AOnDispatch(AMsg, ANowSec, AEffects);
        AOnEnter(AMsg);
      end;
    taSlashCommand:
      begin
        Result := AOnDispatch(AMsg, ANowSec, AEffects);
        AOnSlashCmd(AMsg);
      end;
    taModalAction:
      Result := AOnModal(AMsg, AEffects);
    taSlashTab:
      begin
        Result := AOnDispatch(AMsg, ANowSec, AEffects);
        AOnSlashTab(AMsg);
      end;
  else
    Result := AOnDispatch(AMsg, ANowSec, AEffects);
  end;
end;

procedure SessionViewFrameRender(ABuf: TBuffer; AWidth, AHeight: Integer;
  APanelsVisible, ATreeWanted: Boolean; AEditorLines: Integer;
  ASubviewActive: Boolean; AConfirmLines: Integer;
  var AViewport: TSessionViewport; var AScroll: TuiScrollState;
  const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  var AUnseen: TSessionUnseen; const AView: TTuiViewState;
  const AFollow: TSessionFollowAnchor;
  AOnNavRing: TSessionFrameNavFn; AOnViewport: TSessionFrameViewportFn;
  AOnTree: TSessionFrameTreeFn;
  AOnScroll: TSessionFrameScrollFn; AOnPanels: TSessionFramePanelsFn;
  AOnOverlays: TSessionFrameOverlaysFn);
var
  L: TTuiLayout;
  LTotal: Int64;
  LTrack: TRect;
  LRegion: TuiScrollRegion;
begin
  { SESSION-TREE：布局含左树时主列右移收窄，右栏不动（互不抢占） }
  L := TuiLayoutTree(AWidth, AHeight, APanelsVisible, ATreeWanted,
    AEditorLines, ASubviewActive, AConfirmLines);
  SessionViewportSet(AViewport, L.Scrollback.Height, L.Scrollback.Y);
  { 审查批次1 medium（2026-11-28）：**先设换行宽再取总高，且总高计入折叠
    chrome 行**。
    旧实现三处不一致：
      ① `LTotal := TotalRows` 在 `SetWrapWidth` **之前**取值 ⇒ 终端改宽后的
         那一帧仍用旧总行数；
      ② `AScroll.Active` 用**不含 chrome** 的 LTotal，而 `SessionViewRow0`
         用含 `AFollow.ChromeRows` 的参数 ⇒ 当 TotalRows <= Height 但
         TotalRows + ChromeRows > Height 时，Active=false（**没有滚动条**）
         却仍按 chrome 行隐藏顶部内容——顶部消息被藏、滚轮分支因
         AScrollActive=false 而完全失效；
      ③ `SessionViewScrollRegion` 的 Total 少算 chrome ⇒ 拖拽/滚轮到不了
         真正底部。
    修法：SetWrapWidth 之后再取总高，并用 TotalRows + ChromeRows 同时驱动
    Active 与 ScrollRegion（与该函数内 Row0 的口径一致）。 }
  AModel.SetWrapWidth(SessionViewWrapWidth(L.Scrollback.Width,
    SessionViewScrollActive(AModel.TotalRows, L.Scrollback.Height)));
  LTotal := AModel.TotalRows + AFollow.ChromeRows;
  AScroll.Active := SessionViewScrollActive(LTotal, L.Scrollback.Height);
  if AScroll.Active then
    SessionViewScrollTrack(L.Scrollback, LTrack, AScroll.Track)
  else
    LTrack := Default(TRect);
  AOnNavRing(L);
  AOnViewport(ABuf, L);
  AOnTree(ABuf, L);
  if AScroll.Active then
  begin
    SessionViewScrollRegion(LRegion, LTotal, L.Scrollback.Height,
      SessionViewRow0(AModel.TotalRows, AFollow.ChromeRows,
        AFollow.Slack, L.Scrollback.Height, AView));
    AOnScroll(ABuf, L, LTrack, LRegion);
  end;
  AOnPanels(ABuf, L);
  AOnOverlays(ABuf, L);
end;

end.

end.
