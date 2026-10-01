{ 刀 8（S45j）—— `/resume` 抽屉纯绘制面：条目布局、列表行、预览、整框。

  持有什么：**什么都不持**。条目镜像由 `session.pickerctl` 持有并传入。
  不持什么：抽屉的**开合 / 过滤串 / 选中**（在 reducer 与 `pickerctl`）。

  纯度：条目布局与行高判据在本单元；通用弹层定位走 modal 单元的 ModalGeom
  单源（旧 geom CenterBox 仅 deprecated 转发，不再直调）。
}
unit code888.tui.session.view.picker;

interface

uses
  code888.session,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.port,
  code888.tui.scroll,
  code888.tui.session.picker,
  code888.tui.session.state,
  code888.tui.session.view.geom,
  code888.tui.session.view.modal,
  code888.tui.theme,
  code888.version,
  nextpas.core.text,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer;

procedure SessionViewPickerEntryLayout(const ATitle, AMeta: string;
  ABoxW, AX: Integer; out ALeft: string; out AXMeta: Integer);

function SessionViewPickerPreviewRows(ABuf: TBuffer; AX, ARow, ABottom: Integer;
  const ALines: array of string; const ATheme: TTuiTheme): Integer;

function SessionViewPickerListRows(ABuf: TBuffer; LX, LRow, ABottomEdge, LBoxW,
  LTop, LBottom, ASel: Integer; const AMetas: TSessionMetaArray;
  const AFiltered: array of Integer; const AGroups: array of Integer;
  const ATheme: TTuiTheme): Integer;

procedure SessionViewRecentPickerRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ANowIso, ARenameText: string;
  ARenameMode: Boolean; ARenameTarget: Integer; ARenameFailHint: Boolean;
  AMoveMode: Boolean; AMoveTarget: Integer; AMoveFailHint: Boolean;
  AMoveWithChanges: Boolean; const ATheme: TTuiTheme);

implementation

procedure SessionViewPickerEntryLayout(const ATitle, AMeta: string;
  ABoxW, AX: Integer; out ALeft: string; out AXMeta: Integer);
var
  LMetaW, LBudget: Integer;
begin
  LMetaW := Integer(StringDisplayWidth(AMeta));
  AXMeta := AX + 2 + (ABoxW - 4) - LMetaW;
  LBudget := ABoxW - 4 - LMetaW - 1;
  ALeft := ClipToWidth(ATitle, LBudget);
end;

function SessionViewPickerPreviewRows(ABuf: TBuffer; AX, ARow, ABottom: Integer;
  const ALines: array of string; const ATheme: TTuiTheme): Integer;
var
  LI: Integer;
begin
  Result := ARow;
  ABuf.SetString(AX + 2, Result, '--- preview ---',
    ThemeStylePopupTitle(ATheme));
  Inc(Result);
  for LI := 0 to System.Length(ALines) - 1 do
  begin
    if Result >= ABottom then
      Break;
    ABuf.SetString(AX + 2, Result, ALines[LI],
      ThemeStylePopupScrollbar(ATheme));
    Inc(Result);
  end;
end;

function SessionViewPickerListRows(ABuf: TBuffer; LX, LRow, ABottomEdge, LBoxW,
  LTop, LBottom, ASel: Integer; const AMetas: TSessionMetaArray;
  const AFiltered: array of Integer; const AGroups: array of Integer;
  const ATheme: TTuiTheme): Integer;
var
  LI, LDisp, LPg, LG, LIdx, LXMeta: Integer;
  LLeft, LMeta: string;
  LPopup: Boolean;
begin
  Result := LRow;
  LPg := -1;
  LDisp := 0;
  { modal 外壳时内容宽已扣槽位（LBoxW = ContentW + 2），行底色走 Popup，
    与 SessionViewModalPopupRow 同口径；旧裸盒时 LBoxW = 盒宽，走 Surface 系。 }
  LPopup := LBoxW < 64;
  for LI := 0 to System.Length(AFiltered) - 1 do
  begin
    LG := AGroups[LI];
    if LG <> LPg then
    begin
      if (LDisp >= LTop) and (LDisp <= LBottom) and
        (Result < ABottomEdge) then
      begin
        if LPopup then
          SessionViewModalPopupRow(ABuf, LX + 1, Result,
            TuiPickerGroupLabel(LG), LBoxW - 2, False, True, ATheme)
        else
          ABuf.SetString(LX + 2, Result, TuiPickerGroupLabel(LG),
            ThemeStyleDim(ATheme));
        Inc(Result);
      end;
      Inc(LDisp);
      LPg := LG;
    end;
    if LDisp > LBottom then
      Break;
    if (LDisp >= LTop) and (Result < ABottomEdge) then
    begin
      LIdx := AFiltered[LI];
      LMeta := TuiPickerMetaText(AMetas[LIdx].UpdatedAt,
        AMetas[LIdx].MessageCount, LG);
      SessionViewPickerEntryLayout(
        TuiPickerDisplayTitle(AMetas[LIdx].Title, AMetas[LIdx].Id),
        LMeta, LBoxW, LX, LLeft, LXMeta);
      if LPopup then
      begin
        SessionViewModalPopupRow(ABuf, LX + 1, Result, LLeft, LBoxW - 2,
          LI = ASel, LI <> ASel, ATheme);
        if LMeta <> '' then
          ABuf.SetString(LXMeta, Result, LMeta,
            ThemeStylePopupTitle(ATheme));
      end
      else if LI = ASel then
      begin
        ABuf.SetString(LX + 2, Result, LLeft, ThemeStyleFocus(ATheme));
        ABuf.SetString(LXMeta, Result, LMeta, ThemeStyleSoft(ATheme));
      end
      else
      begin
        ABuf.SetString(LX + 2, Result, LLeft, ThemeStyleText(ATheme));
        ABuf.SetString(LXMeta, Result, LMeta, ThemeStyleDim(ATheme));
      end;
      Inc(Result);
    end;
    Inc(LDisp);
  end;
  if System.Length(AFiltered) = 0 then
    if LPopup then
      SessionViewModalPopupRow(ABuf, LX + 1, Result, '(no matches)',
        LBoxW - 2, False, True, ATheme)
    else
      ABuf.SetString(LX + 2, Result, '(no matches)', ThemeStyleDim(ATheme));
end;

procedure SessionViewRecentPickerRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ANowIso, ARenameText: string;
  ARenameMode: Boolean; ARenameTarget: Integer; ARenameFailHint: Boolean;
  AMoveMode: Boolean; AMoveTarget: Integer; AMoveFailHint: Boolean;
  AMoveWithChanges: Boolean; const ATheme: TTuiTheme);
const
  kVisRows = CODE888_TUI_PICKER_RECENT_VIS;
var
  LRow, LI: Integer;
  LTop, LBottom: Integer;
  LTotal, LSelRow: Integer;
  LGroups: array of Integer;
  LG: TModalGeom;
  LContentN, LPrevN: Integer;
begin
  if not ARecent.Open then
    Exit;
  System.SetLength(LGroups, System.Length(AData.Filtered));
  for LI := 0 to System.Length(AData.Filtered) - 1 do
    LGroups[LI] := TuiPickerGroupOf(ANowIso,
      AData.Metas[AData.Filtered[LI]].UpdatedAt);
  TuiPickerDisplayModel(LGroups, ARecent.Sel, LTotal, LSelRow);
  { 外壳走 modal：标题/[x] + 内容 + 动作 + 内右 │/█；内容 = 列表窗 + 预览块。
    滚动数学走 TuiPickerClampTop（语义：跟随选中），拇指数学走 modal Track。 }
  LPrevN := System.Length(AData.PreviewLines);
  if LPrevN > 0 then
    LContentN := kVisRows + 1 + LPrevN
  else
    LContentN := kVisRows;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 64, kVisRows + 8,
    LContentN);
  LTop := TuiPickerClampTop(AData.ScrollTop, LTotal, kVisRows);
  AData.ScrollTop := LTop;
  LBottom := LTop + kVisRows - 1;
  ModalRenderBox(ABuf, LG,
    SessionPickerTitleRow(AData.Metas,
      AData.Filtered, ARenameMode, ARenameTarget, ARenameFailHint,
      SessionPickerTargetId(AData.Metas, ARenameTarget),
      ARenameText, AMoveMode, AMoveTarget, AMoveFailHint,
      SessionPickerTargetId(AData.Metas, AMoveTarget), AMoveWithChanges,
      AData.DeleteArmSel, AData.DeleteFailHint, ARecent.Filter,
      ARecent.Sel), ATheme);
  LRow := LG.Y + 3;
  LRow := SessionViewPickerListRows(ABuf, LG.X, LRow, LG.Y + 3 + kVisRows,
    LG.ContentW + 2, LTop, LBottom, ARecent.Sel,
    AData.Metas, AData.Filtered, LGroups, ATheme);
  if LPrevN > 0 then
    SessionViewPickerPreviewRows(ABuf, LG.X, LRow, LG.Y + 3 + LG.ViewH,
      AData.PreviewLines, ATheme);
  ModalRenderTrack(ABuf, LG, LTotal, AData.ScrollTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' Enter=恢复  Esc=关闭  d=删除 ', True, ATheme);
end;

end.
