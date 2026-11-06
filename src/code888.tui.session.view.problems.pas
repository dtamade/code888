unit code888.tui.session.view.problems;

{**
 * T6.2 L3 — 问题面板纯绘制面（view 家族叶，零 IO、零状态）。
 *
 * 单源复用：
 *   · 外框/滚动/页脚 = `code888.tui.modal`（ModalGeom/ModalRenderBox/
 *     ModalListTop/ModalRenderTrack/ModalRenderFooter）；
 *   · 行写/截断 = `session.view.modal.SessionViewModalPopupRow`（与命令面板/
 *     帮助/doctor 同一行写口径）；
 *   · 行文/标题/空态 = `editor.problems` 纯函数（本单元只加 severity 首列
 *     颜色与显示宽截断）。
 *
 * 不持有：开合/过滤/选中/滚动偏移全在 `TEditorProblems` 与页面控制器；
 * 本单元每帧按传入快照重画，不缓存列表映射。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.editor.problems,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.session.view.modal,
  code888.tui.theme,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.color,
  nextpas.core.tui.style;

{ 在 AArea（编辑器右栏整块）内底锚绘制问题面板：标题 + 行列表 + 滚动条
  + 页脚。AItems 已按过滤/排序冻结；ASel 是过滤后下标。返回盒矩形，
  会话侧下一帧据此擦旧盒（与命令面板同契约）。 }
function SessionViewProblemsRender(ABuf: TBuffer; const AArea: TRect;
  const AItems: TEditorProblemArray; ASel: Integer;
  const ACurrentUri, ATitle, AEmptyText: string;
  const ATheme: TTuiTheme): TRect;

implementation

uses
  code888.tui.editor.diagnostics;

function ProblemSeverityColor(ASeverity: TEditorDiagnosticSeverity;
  const ATheme: TTuiTheme): TColor;
begin
  case ASeverity of
    edsError: Result := ATheme.Err;
    edsWarning: Result := ATheme.Warn;
    edsInformation: Result := ATheme.Info;
  else
    Result := ATheme.Dim;
  end;
end;

function SessionViewProblemsRender(ABuf: TBuffer; const AArea: TRect;
  const AItems: TEditorProblemArray; ASel: Integer;
  const ACurrentUri, ATitle, AEmptyText: string;
  const ATheme: TTuiTheme): TRect;
const
  kFooter = ' Enter 跳转  ↑↓ 选择  1-4 筛选  Esc 关闭 ';
var
  LN, LContentN, LShow, LRow, LTop, LI, LSel: Integer;
  LG: TModalGeom;
  LSelected: Boolean;
  LSignStyle, LFocus: TStyle;
  LSign: AnsiChar;
begin
  Result := TRect.Make(0, 0, 0, 0);
  { 矮栏（< 8 行）装不下 chrome 6 + 内容 + 页脚：整块不画，避免模态框
    越出右栏盖住其它面板；下一帧布局恢复后自然出现。 }
  if (AArea.Width < 1) or (AArea.Height < 8) then
    Exit;
  LN := System.Length(AItems);
  LContentN := LN;
  if LContentN < 1 then
    LContentN := 1;                       { 空列表也留 1 行显示空态 }
  { 顶行让给页头（路径/脏标），底行让给页脚；高度/宽度越界由 ModalGeom
    按可用区钳制（与命令面板同一几何单源）。 }
  LG := ModalGeom(AArea.X, AArea.Width, AArea.Bottom, AArea.Y + 1,
    AArea.Width, AArea.Height - 3, LContentN);
  ModalRenderBox(ABuf, LG, ATitle, ATheme);
  LRow := LG.Y + 3;
  if (LG.ViewH > 0) and (LG.ContentW > 0) then
    ABuf.FillRect(TRect.Make(LG.X + 1, LRow, LG.ContentW, LG.ViewH),
      ' ', StyleBg(ATheme.Popup.Background));
  LSel := ASel;
  if LSel >= LN then
    LSel := LN - 1;
  if LSel < 0 then
    LSel := 0;
  LTop := 0;
  if LN <= 0 then
  begin
    if (LG.ViewH > 0) and (LG.ContentW > 0) then
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, AEmptyText,
        LG.ContentW, False, True, ATheme);
  end
  else if LG.ViewH > 0 then
  begin
    LShow := LN;
    if LShow > LG.ViewH then
      LShow := LG.ViewH;
    LTop := ModalListTop(LSel, LShow, LN);
    LFocus := ThemeStyleFocus(ATheme);
    for LI := LTop to LTop + LShow - 1 do
    begin
      if LI >= LN then
        Break;
      LSelected := LI = LSel;
      { severity 首列单独上色：选中行底 = Focus 底，未选中 = Popup 底。
        文本从 +3 起（sign + 空格），与 SessionViewModalPopupRow 的
        截断宽度同域。 }
      LSign := EditorDiagnosticSeveritySign(AItems[LI].Severity);
      if LSelected then
        LSignStyle := StyleFgBg(ProblemSeverityColor(AItems[LI].Severity,
          ATheme), LFocus.Bg)
      else
        LSignStyle := StyleFgBg(ProblemSeverityColor(AItems[LI].Severity,
          ATheme), ATheme.Popup.Background);
      ABuf.SetString(LG.X + 1, LRow, LSign, LSignStyle);
      if LG.ContentW > 2 then
        SessionViewModalPopupRow(ABuf, LG.X + 3, LRow,
          EditorProblemRowText(AItems[LI], ACurrentUri), LG.ContentW - 2,
          LSelected, False, ATheme);
      Inc(LRow);
    end;
  end;
  ModalRenderTrack(ABuf, LG, LN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, kFooter, LN > 0, ATheme);
  Result := TRect.Make(LG.X, LG.Y, LG.BoxW, LG.BoxH);
end;

end.
