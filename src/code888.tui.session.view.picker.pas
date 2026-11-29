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

function SessionViewPickerPreviewRows(ABuf: TBuffer; AX, ARow, ABottom,
  AWidth: Integer;
  const ALines: array of string; const ATheme: TTuiTheme): Integer;

function SessionViewPickerListRows(ABuf: TBuffer; LX, LRow, ABottomEdge, LBoxW,
  LTop, LBottom, ASel: Integer; const AMetas: TSessionMetaArray;
  const AFiltered: array of Integer; const AGroups: array of Integer;
  const ATheme: TTuiTheme; const ACurrentId: string = ''): Integer;

procedure SessionViewRecentPickerRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ANowIso, ARenameText: string;
  ARenameMode: Boolean; ARenameTarget: Integer; ARenameFailHint: Boolean;
  AMoveMode: Boolean; AMoveTarget: Integer; AMoveFailHint: Boolean;
  AMoveWithChanges: Boolean; const ATheme: TTuiTheme);

{ P2-166 会话名册（只读）：平坦列表 + transcript 预览 + 空态/fail-soft
  提示；过滤按 Id（无标题列）。决策面单源在 session.picker 的 TuiRoster*。 }
procedure SessionViewRosterRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ATheme: TTuiTheme);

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

function SessionViewPickerPreviewRows(ABuf: TBuffer; AX, ARow, ABottom,
  AWidth: Integer; const ALines: array of string;
  const ATheme: TTuiTheme): Integer;
var
  LI: Integer;
begin
  { 审查批次1 medium（2026-11-28）：**预览行必须裁剪到盒内，header 也要判底**。
    旧实现 header 无 `Result < ABottom` 检查、行文本直接 SetString 不裁剪
    ⇒ 预览行来自 transcript 首行（MsgFirstLine 只按 72 字节截断，加 `agent: `
    可达 79 显示列），而 picker ContentW ≤61 ⇒ **最多约 18 列画到盒外**
    （覆盖右侧留白/滚动轨）；很矮窗口里 header 还会写到 ABottom 之下。 }
  Result := ARow;
  if Result >= ABottom then
    Exit;
  ABuf.SetString(AX + 2, Result,
    ClipToWidth('--- preview ---', AWidth), ThemeStylePopupTitle(ATheme));
  Inc(Result);
  for LI := 0 to System.Length(ALines) - 1 do
  begin
    if Result >= ABottom then
      Break;
    ABuf.SetString(AX + 2, Result, ClipToWidth(ALines[LI], AWidth),
      ThemeStylePopupScrollbar(ATheme));
    Inc(Result);
  end;
end;

function SessionViewPickerListRows(ABuf: TBuffer; LX, LRow, ABottomEdge, LBoxW,
  LTop, LBottom, ASel: Integer; const AMetas: TSessionMetaArray;
  const AFiltered: array of Integer; const AGroups: array of Integer;
  const ATheme: TTuiTheme; const ACurrentId: string): Integer;
var
  LI, LDisp, LPg, LG, LIdx, LXMeta: Integer;
  LLeft, LTitle, LMeta: string;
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
      LLeft := TuiPickerDisplayTitle(AMetas[LIdx].Title, AMetas[LIdx].Id);
      if (ACurrentId <> '') and (AMetas[LIdx].Id = ACurrentId) then
        LLeft := '● ' + LLeft;
      SessionViewPickerEntryLayout(LLeft, LMeta, LBoxW, LX, LTitle, LXMeta);
      if LPopup then
      begin
        SessionViewModalPopupRow(ABuf, LX + 1, Result, LTitle, LBoxW - 2,
          LI = ASel, LI <> ASel, ATheme);
        if LMeta <> '' then
          ABuf.SetString(LXMeta, Result, LMeta,
            ThemeStylePopupTitle(ATheme));
      end
      else if LI = ASel then
      begin
        ABuf.SetString(LX + 2, Result, LTitle, ThemeStyleFocus(ATheme));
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
  LContentN, LPrevN, LVisible: Integer;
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
  LVisible := kVisRows;
  if LPrevN > 0 then
    LContentN := kVisRows + 1 + LPrevN
  else
    LContentN := kVisRows;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 64, kVisRows + 8,
    LContentN);
  { 审查批次1 medium（2026-11-28）：**可见行数必须跟随 ModalGeom 的 ViewH**。
    旧实现固定用常量 kVisRows（10 行），而 ModalGeom 会把 ViewH 压到可用高
    （80×20 时 ViewH=8，footer 画在 LG.Y+3+LG.ViewH）⇒ 列表最后两行落在
    分隔/动作行并被 footer 覆盖；TuiPickerClampTop 仍按 10 行窗，选中第 9/10
    行时高亮被 footer 盖掉；80×16 时列表更画到盒外。
    现按 ViewH 计算可见行（有预览时预留 1 + LPrevN 给预览区）。 }
  if LPrevN > 0 then
    LVisible := LG.ViewH - 1 - LPrevN
  else
    LVisible := LG.ViewH;
  if LVisible < 1 then
    LVisible := 1;
  if LVisible > kVisRows then
    LVisible := kVisRows;
  LTop := TuiPickerClampTop(AData.ScrollTop, LTotal, LVisible);
  AData.ScrollTop := LTop;
  LBottom := LTop + LVisible - 1;
  ModalRenderBox(ABuf, LG,
    SessionPickerTitleRow(AData.Metas,
      AData.Filtered, ARenameMode, ARenameTarget, ARenameFailHint,
      SessionPickerTargetId(AData.Metas, ARenameTarget),
      ARenameText, AMoveMode, AMoveTarget, AMoveFailHint,
      SessionPickerTargetId(AData.Metas, AMoveTarget), AMoveWithChanges,
      AData.DeleteArmSel, AData.DeleteFailHint, ARecent.Filter,
      ARecent.Sel), ATheme);
  LRow := LG.Y + 3;
  LRow := SessionViewPickerListRows(ABuf, LG.X, LRow, LG.Y + 3 + LVisible,
    LG.ContentW + 2, LTop, LBottom, ARecent.Sel,
    AData.Metas, AData.Filtered, LGroups, ATheme);
  if LPrevN > 0 then
    SessionViewPickerPreviewRows(ABuf, LG.X, LRow, LG.Y + 3 + LG.ViewH,
      LG.ContentW, AData.PreviewLines, ATheme);
  ModalRenderTrack(ABuf, LG, LTotal, AData.ScrollTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' Enter=恢复  Esc=关闭  d=删除 ', True, ATheme);
end;

{ P2-166：名册渲染。几何/列表行/预览行全部复用 `/resume` 抽屉的既有纯
  助手，差异只在决策面：Id-only 过滤、平坦列表（无组头）、固定标题、
  空态/失败提示、只读页脚。 }
procedure SessionViewRosterRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; var AData: TSessionPickerData;
  const ARecent: TTuiRecentState; const ATheme: TTuiTheme);
const
  kVisRows = CODE888_TUI_PICKER_RECENT_VIS;
var
  LRow, LTop: Integer;
  LTotal, LSelRow: Integer;
  LGroups: TSessionPickerIndexArray;
  LG: TModalGeom;
  LContentN, LPrevN: Integer;
  LEmpty, LFooter: string;
begin
  if not ARecent.Open then
    Exit;
  LGroups := TuiRosterGroups(System.Length(AData.Filtered));
  TuiPickerDisplayModel(LGroups, ARecent.Sel, LTotal, LSelRow);
  LPrevN := TuiRosterPreviewCap(System.Length(AData.PreviewLines));
  if LPrevN > 0 then
    LContentN := kVisRows + 1 + LPrevN
  else
    LContentN := kVisRows;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 64, kVisRows + 8,
    LContentN);
  AData.ScrollTop := TuiPickerFollowTop(AData.ScrollTop, LTotal, LSelRow);
  LTop := AData.ScrollTop;
  ModalRenderBox(ABuf, LG, TuiRosterTitle(System.Length(AData.Filtered),
    ARecent.Filter), ATheme);
  LRow := LG.Y + 3;
  if ARecent.Hint <> '' then
  begin
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, ARecent.Hint,
      LG.ContentW, False, True, ATheme);
    Inc(LRow);
  end
  else if System.Length(AData.Filtered) = 0 then
  begin
    LEmpty := TuiRosterEmptyText(System.Length(AData.Metas), ARecent.Filter);
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LEmpty,
      LG.ContentW, False, True, ATheme);
    Inc(LRow);
  end
  else
    LRow := SessionViewPickerListRows(ABuf, LG.X, LRow, LG.Y + 3 + kVisRows,
      LG.ContentW + 2, LTop, LTop + kVisRows - 1, ARecent.Sel,
      AData.Metas, AData.Filtered, LGroups, ATheme, AData.CurrentId);
  if (LPrevN > 0) and (ARecent.Hint = '') then
    SessionViewPickerPreviewRows(ABuf, LG.X, LRow, LG.Y + 3 + LG.ViewH,
      LG.ContentW, Copy(AData.PreviewLines, 0, LPrevN), ATheme);
  ModalRenderTrack(ABuf, LG, LTotal, AData.ScrollTop, ATheme);
  if ARecent.Filter <> '' then
    LFooter := ' Enter=恢复  Esc=清过滤 '
  else
    LFooter := ' Enter=恢复  Esc=关闭 ';
  ModalRenderFooter(ABuf, LG, LFooter, True, ATheme);
end;

end.
