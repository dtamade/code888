unit code888.tui.session.view.commands;

{**
 * T4.5 — 命令面板 / 帮助 overlay 纯绘制面（view 家族叶，零 IO、零状态）。
 *
 * 单源：
 *   · 外框/滚动/行写 = `code888.tui.modal`（ModalGeom/ModalRenderBox/
 *     ModalListTop/ModalRenderTrack/ModalRenderFooter）+ `session.view.modal`
 *     的 `SessionViewModalPopupRow`（与主题/doctor/recent 同一行写口径）。
 *   · 面板列表 = `session.commands.TuiCommandFiltered`（内部转发
 *     `slash.TuiSlashMatch`；本单元不写第二套匹配器）。
 *   · 帮助行由调用方（会话）用 `session.commands.TuiHelpRows` 生成后传入，
 *     键位与命令目录仍是同一份构造，本单元只画。
 *
 * 不持有：开合/查询/选中/滚动偏移全在 reducer 的 `TTuiCommandState`；
 * 本单元每帧按传入值重算，不缓存列表映射（目录/键位可运行时重绑）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.slash,
  code888.tui.session.commands,
  code888.tui.session.picker,
  code888.tui.session.view.modal,
  code888.tui.theme,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style;

{ 命令面板：居中盒 + fuzzy 过滤列表 + 跟随滚动 + 选中高亮 + 空态行。
  ASel 是**过滤后**下标（调用方保证与 TuiCommandFiltered 同源）。 }
function SessionViewCommandPaletteRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const ACmds: TuiCommandMetaArray;
  const AFilter: string; ASel: Integer; const ATheme: TTuiTheme): TRect;

{ 帮助 overlay：键位段 + 命令段（行文已由 TuiHelpRows 机械生成）。
  ATop 是内容首行；越界在此钳制（键路只负责加减，不持可见高度）。 }
function SessionViewHelpRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ARows: TuiCommandRows; ATop: Integer; const ATheme: TTuiTheme): TRect;

implementation

function SessionViewCommandPaletteRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const ACmds: TuiCommandMetaArray;
  const AFilter: string; ASel: Integer; const ATheme: TTuiTheme): TRect;
var
  LIdx: TSessionPickerIndexArray;
  LN, LContentN, LShow, LRow, LTop, LI, LSel: Integer;
  LG: TModalGeom;
  LTitle, LText: string;
begin
  LIdx := TuiCommandFiltered(ACmds, AFilter);
  LN := System.Length(LIdx);
  LContentN := LN;
  if LContentN < 1 then
    LContentN := 1;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 56, 12, LContentN);
  LTitle := ' 命令';
  if AFilter <> '' then
    LTitle := LTitle + ' · ' + AFilter;
  ModalRenderBox(ABuf, LG, LTitle, ATheme);
  LRow := LG.Y + 3;
  LTop := 0;
  { ModalRenderBox 只画边框与标题行底，内容 interior 归调用方（其契约）；
    先整块铺 Popup 底，避免复用 buffer 时叠出上一层 overlay/正文残影。 }
  if (LG.ViewH > 0) and (LG.ContentW > 0) then
    ABuf.FillRect(TRect.Make(LG.X + 1, LG.Y + 3, LG.ContentW, LG.ViewH),
      ' ', StyleBg(ATheme.Popup.Background));
  LSel := ASel;
  if LSel >= LN then
    LSel := LN - 1;
  if LSel < 0 then
    LSel := 0;
  if LG.ViewH > 0 then
  begin
    LShow := LContentN;
    if LShow > LG.ViewH then
      LShow := LG.ViewH;
    LTop := ModalListTop(LSel, LShow, LContentN);
    for LI := LTop to LTop + LShow - 1 do
    begin
      if LI < LN then
      begin
        LText := ACmds[LIdx[LI]].Icon + ' ' + ACmds[LIdx[LI]].Name;
        if ACmds[LIdx[LI]].Desc <> '' then
          LText := LText + '  ' + ACmds[LIdx[LI]].Desc;
      end
      else
        LText := '  无匹配命令';
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LText, LG.ContentW,
        (LN > 0) and (LI = LSel), LN = 0, ATheme);
      Inc(LRow);
    end;
  end;
  ModalRenderTrack(ABuf, LG, LContentN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG,
    ' Enter=执行   ↑↓ 选择   Esc=关闭 ', LN > 0, ATheme);
  { 返回盒矩形：会话侧据此在下一帧先擦旧盒（布局/开合切换防残影）。 }
  Result := TRect.Make(LG.X, LG.Y, LG.BoxW, LG.BoxH);
end;

function SessionViewHelpRender(ABuf: TBuffer; const ALayout: TTuiLayout;
  const ARows: TuiCommandRows; ATop: Integer; const ATheme: TTuiTheme): TRect;
var
  LN, LShow, LRow, LTop, LI, LMaxTop, LLen: Integer;
  LG: TModalGeom;
  LText: string;
  LHeader: Boolean;
begin
  LN := System.Length(ARows);
  if LN < 1 then
    LN := 1;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 76, 16, LN);
  ModalRenderBox(ABuf, LG, ' 帮助 · 键位与命令 ', ATheme);
  LRow := LG.Y + 3;
  LShow := LN;
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  if (LG.ViewH > 0) and (LG.ContentW > 0) then
    ABuf.FillRect(TRect.Make(LG.X + 1, LG.Y + 3, LG.ContentW, LG.ViewH),
      ' ', StyleBg(ATheme.Popup.Background));
  LTop := ATop;
  if LTop < 0 then
    LTop := 0;
  LMaxTop := LN - LShow;
  if LMaxTop < 0 then
    LMaxTop := 0;
  if LTop > LMaxTop then
    LTop := LMaxTop;
  if LG.ViewH > 0 then
    for LI := LTop to LTop + LShow - 1 do
    begin
      LText := '';
      if LI < System.Length(ARows) then
        LText := ARows[LI];
      LLen := System.Length(LText);
      LHeader := (LLen > 0) and (LText[1] <> ' ');
      SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, LText, LG.ContentW,
        False, (LLen = 0) or LHeader, ATheme);
      Inc(LRow);
    end;
  ModalRenderTrack(ABuf, LG, LN, LTop, ATheme);
  ModalRenderFooter(ABuf, LG, ' ↑↓ 滚动   Esc 关闭 ', False, ATheme);
  Result := TRect.Make(LG.X, LG.Y, LG.BoxW, LG.BoxH);
end;

end.
