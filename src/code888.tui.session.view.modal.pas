{ 刀 8（S45j）—— S22 对话模态（子树摘要 + 动作栏）纯绘制面。

  持有什么：**什么都不持**。数据全部来自传入的响应树（只读）。
  不持有什么：模态的**状态**（开合/游标/选中）在 reducer 与
    `session.nodemodal`；本单元只画。

  纯度：动作栏文案与布局的判据单源在本单元；动作**派发**经窄口回会话侧。
}
unit code888.tui.session.view.modal;

interface

uses
  code888.tui.app,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.port,
  code888.tui.scroll,
  code888.tui.scrollback.model,
  code888.tui.session.export,
  code888.tui.session.state,
  code888.tui.session.view.seam,
  code888.tui.theme,
  code888.tui.tree,
  code888.version,
  nextpas.core.base,
  nextpas.core.text,
  nextpas.core.text.width,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style;

procedure SessionViewModalPopupRow(ABuf: TBuffer; AX, AY: Integer;
  const AText: string; AContentW: Integer; ASelected, ADim: Boolean;
  const ATheme: TTuiTheme);

procedure SessionViewModalRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TResponseTree; const AModel: TScrollbackModel;
  const ATheme: TTuiTheme);

function SessionViewModalActionDispatch(AModalSel, AModalAct: Integer;
  const ACopy, AMarkdown: string; ARootNode: Integer;
  AOnCopy: TSessionCopyFn; ACloseScroll: TSessionCloseScrollFn;
  ADispatch: TSessionDispatchFn; ADiffCands: TSessionDiffCandsFn;
  const AMsg: TTuiMsg; out AEffects: array of TTuiEffect): Integer;

implementation

procedure SessionViewModalPopupRow(ABuf: TBuffer; AX, AY: Integer;
  const AText: string; AContentW: Integer; ASelected, ADim: Boolean;
  const ATheme: TTuiTheme);
var
  LText: string;
begin
  LText := AText;
  if Integer(StringDisplayWidth(LText)) > AContentW then
    LText := TruncateToWidth(LText, AContentW);
  if ASelected then
    ABuf.SetString(AX, AY, LText, ThemeStyleFocus(ATheme))
  else if ADim then
    ABuf.SetString(AX, AY, LText,
      StyleFgBg(ATheme.Dim, ATheme.Popup.Background))
  else
    ABuf.SetString(AX, AY, LText,
      StyleFgBg(ATheme.Popup.Text, ATheme.Popup.Background));
end;

procedure SessionViewModalRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const AModal: TTuiModalState; const ACache: TSessionModalCache;
  const ATree: TResponseTree; const AModel: TScrollbackModel;
  const ATheme: TTuiTheme);
var
  LRoot, LSub: Integer;
  LNodes: array of Integer;
  LRowTexts: TStringArray;
  LTitle, LAction, LLine, LFooter: string;
  LS: TSubtreeStats;
  LHitN, LContentN, LMaxVis, LAvail, LI, LRow, LShow, LTop: Integer;
  LG: TModalGeom;
  LNoDiff: Boolean;
begin
  { t13f：可见首项初值。四个分支里只有「有列表且有选中项」的三支会重算它，
    剩下的分支（空列表 / 无选中项的动作清单）靠这个初值渲染滚动条偏移，
    免得读到栈垃圾。 }
  LTop := 0;
  if AModal.Root = '' then
    Exit;
  LRoot := SessionExportRootNode(ATree, AModal.Root);
  if LRoot < 0 then
    Exit;
  { 外壳一律走 code888.tui.modal：圆角 + 标题/[x] + 内右 1 列 │/█；
    内容行走 SessionViewModalPopupRow（Popup token），无滚动时槽位还给内容。 }
  if AModal.SearchOpen then
  begin
    LHitN := System.Length(ACache.SearchHits);
    LRowTexts := SessionExportSearchRowTexts(ATree, AModel, ACache.SearchHits);
    LTitle := SessionExportSearchTitle(AModal.Root, AModal.Search);
    LLine := SessionExportSearchQueryLine(AModal.Search, LHitN);
    if LHitN = 0 then
      LContentN := 2
    else
      LContentN := 1 + LHitN;
    LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
      ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56,
      1 + CODE888_TUI_MODAL_SEARCH_MAX_HITS, LContentN);
    ModalRenderBox(ABuf, LG, LTitle, ATheme);
    LRow := LG.Y + 3;
    if LG.ViewH > 0 then
    begin
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LLine, LG.ContentW,
        False, True, ATheme);
      Inc(LRow);
      if LHitN = 0 then
      begin
        if LG.ViewH >= 2 then
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no matches',
            LG.ContentW, False, True, ATheme);
      end
      else
      begin
        LShow := LHitN;
        if LShow > LG.ViewH - 1 then
          LShow := LG.ViewH - 1;
        { t13f：首项由选中项反推（原来硬编码 0）。Visible 传的就是这个
          LShow——渲染循环吃多少，ensure 就吃多少。 }
        LTop := ModalListTop(AModal.SearchSel, LShow, LHitN);
        for LI := LTop to LTop + LShow - 1 do
        begin
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
            LG.ContentW, AModal.SearchSel = LI, False, ATheme);
          Inc(LRow);
        end;
      end;
    end;
    ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
    ModalRenderFooter(ABuf, LG, ' [jump]  [close] ',
      SessionExportModalJumpOn(LHitN), ATheme);
    Exit;
  end;
  if AModal.DiffOpen then
  begin
    if AModal.DiffResult then
    begin
      LHitN := System.Length(ACache.DiffItems);
      LRowTexts := SessionExportDiffRowTexts(ATree, ACache.DiffItems);
      LNoDiff := SessionExportModalNoDiff(ACache.DiffStats.Dropped,
        ACache.DiffStats.Added);
      LTitle := SessionExportDiffResultTitle;
      LLine := SessionExportDiffStatsLine(ACache.DiffStats);
      if LNoDiff then
        LContentN := 2
      else
        LContentN := 1 + LHitN;
      LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
        ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
      ModalRenderBox(ABuf, LG, LTitle, ATheme);
      LRow := LG.Y + 3;
      if LG.ViewH > 0 then
      begin
        SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LLine, LG.ContentW,
          False, True, ATheme);
        Inc(LRow);
        if LNoDiff then
        begin
          if LG.ViewH >= 2 then
            SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no differences',
              LG.ContentW, False, True, ATheme);
        end
        else
        begin
          LShow := LHitN;
          if LShow > LG.ViewH - 1 then
            LShow := LG.ViewH - 1;
          LTop := ModalListTop(AModal.DiffResSel, LShow, LHitN);
          for LI := LTop to LTop + LShow - 1 do
          begin
            SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
              LG.ContentW, AModal.DiffResSel = LI, False, ATheme);
            Inc(LRow);
          end;
        end;
      end;
      ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
      ModalRenderFooter(ABuf, LG, ' [jump]  [close] ', not LNoDiff, ATheme);
    end
    else
    begin
      LHitN := System.Length(ACache.DiffCands);
      LRowTexts := SessionExportDiffCandRowTexts(ATree, AModel, ACache.DiffCands);
      LTitle := SessionExportDiffPickerTitle;
      LLine := SessionExportDiffCandCountText(LHitN);
      if LHitN = 0 then
        LContentN := 1
      else
        LContentN := 1 + LHitN;
      LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
        ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 9, LContentN);
      ModalRenderBox(ABuf, LG, LTitle, ATheme);
      LRow := LG.Y + 3;
      if LG.ViewH > 0 then
      begin
        if LHitN = 0 then
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, 'no targets',
            LG.ContentW, False, True, ATheme)
        else
        begin
          SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LLine, LG.ContentW,
            False, True, ATheme);
          Inc(LRow);
          LShow := LHitN;
          if LShow > LG.ViewH - 1 then
            LShow := LG.ViewH - 1;
          LTop := ModalListTop(AModal.DiffSel, LShow, LHitN);
          for LI := LTop to LTop + LShow - 1 do
          begin
            SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
              LG.ContentW, AModal.DiffSel = LI, False, ATheme);
            Inc(LRow);
          end;
        end;
      end;
      ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
      ModalRenderFooter(ABuf, LG, ' [select]  [close] ',
        SessionExportModalSelectOn(LHitN), ATheme);
    end;
    Exit;
  end;
  LNodes := SessionExportDialogNodes(ATree, LRoot);
  LSub := System.Length(LNodes);
  LRowTexts := SessionExportDialogRowTexts(ATree, AModel, LNodes, LSub);
  LS := SubtreeStats(ATree, LRoot);
  LFooter := SessionExportSubtreeFooterText(LS);
  LAction := SessionExportModalActionText(AModal.Sel,
    SessionExportActCount(ATree, AModal.Root, LRoot, kModalActCount),
    SessionModalActionNames);
  LContentN := LSub + 1;
  LAvail := Integer(ALayout.Scrollback.Height) - 6;
  if LAvail < 1 then
    LAvail := 1;
  if LContentN < LAvail then
    LMaxVis := LContentN
  else
    LMaxVis := LAvail;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, LMaxVis, LContentN);
  LTitle := SessionExportDialogTitle(AModal.Root);
  ModalRenderBox(ABuf, LG, LTitle, ATheme);
  LRow := LG.Y + 3;
  LShow := LSub;
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  for LI := 0 to LShow - 1 do
  begin
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LRowTexts[LI],
      LG.ContentW, False, False, ATheme);
    Inc(LRow);
  end;
  if LSub + 1 <= LG.ViewH then
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LFooter, LG.ContentW,
      False, True, ATheme);
  ModalRenderTrack(ABuf, LG, LContentN, 0, ATheme);
  ModalRenderFooter(ABuf, LG, LAction, True, ATheme);
end;

function SessionViewModalActionDispatch(AModalSel, AModalAct: Integer;
  const ACopy, AMarkdown: string; ARootNode: Integer;
  AOnCopy: TSessionCopyFn; ACloseScroll: TSessionCloseScrollFn;
  ADispatch: TSessionDispatchFn; ADiffCands: TSessionDiffCandsFn;
  const AMsg: TTuiMsg; out AEffects: array of TTuiEffect): Integer;
begin
  case AMsg.Arg of
    kModalActCopy:
      begin
        AOnCopy(ACopy);
        Result := 0;
      end;
    kModalActExport:
      begin
        AOnCopy(AMarkdown);
        Result := 0;
      end;
    kModalActSearch:
      Result := ADispatch(AMsg, AEffects);
    kModalActJumpFail:
      begin
        ACloseScroll(ARootNode);
        Result := 0;
      end;
    kModalActDiff:
      begin
        Result := ADispatch(AMsg, AEffects);
        ADiffCands(ARootNode);
      end;
  else
    Result := ADispatch(AMsg, AEffects);
  end;
end;

end.
