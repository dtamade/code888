{ 刀 8（S45j）—— slash 菜单纯绘制面：行标记、分组行、浮层与整框。

  持有什么：**什么都不持**。filter / sel / 命中行都是形参。
  不持有什么：slash 菜单的**状态**（`FState.Slash`）与命令执行。

  纯度：分组行切分与名字高亮是本单元唯一实现；命令名表在 `code888.tui.slash`。
}
unit code888.tui.session.view.slash;

interface

uses
  nextpas.core.text.width,   { StringDisplayWidth }
  code888.tui.session.view.geom, { ClipToWidth }
  code888.tui.layout,
  code888.tui.render.row,
  code888.tui.scroll,
  code888.tui.session.input,
  code888.tui.session.view.panel,
  code888.tui.slash,
  code888.tui.theme,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style;

{ slash 行前缀纯函数（选中 '▸ ' 否则两空格；与旧内联逐字节一致）。 }
function SessionViewSlashRowMark(ASelected: Boolean): string;

{ slash 行选中后缀纯函数（'  ▸ '+名+描述；列超宽回空串不写行）。 }
function SessionViewSlashSelSuffix(const AName, ADesc: string;
  ACol, AWidth: Integer): string;

function SessionViewWriteSlashName(ABuf: TBuffer; ARow, ACol: Integer;
  const AName: string; const AHits: array of Integer;
  const ATheme: TTuiTheme): Integer;

function SessionViewSlashGroupRows(ABuf: TBuffer;
  const AMatched: array of TuiCommandMeta;
  const AGroups: array of TuiSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, AX, ARowBase, AHintRow: Integer;
  const ATheme: TTuiTheme): Integer;

procedure SessionViewSlashOverlayTail(ABuf: TBuffer; const AFilter: string;
  ARowBase: Integer; var ATopRow: Integer; AHintRow, AScrollY, AWidth: Integer;
  const ATheme: TTuiTheme);

function SessionViewSlashOverlayBody(ABuf: TBuffer;
  const AMatched: array of TuiCommandMeta;
  const AGroups: array of TuiSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, ARowBase, AHintRow: Integer;
  const ATheme: TTuiTheme): Integer;

procedure SessionViewSlashMenuHead(ABuf: TBuffer; var ARowBase: Integer;
  ATopRow, AHintRow, AWidth, AX: Integer; AMatchedEmpty: Boolean;
  const AFilter: string; const ATheme: TTuiTheme);

procedure SessionViewSlashMenuTail(ABuf: TBuffer; const AFilter, ASuffix: string;
  ATopRow, AHintRow, ARowBase, ASubX, ASubW: Integer; AShortBar: Boolean;
  const ATheme: TTuiTheme);

procedure SessionViewSlashOverlayRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const AFilter: string; ASel: Integer;
  AExpanded: Boolean; const ATheme: TTuiTheme);

procedure SessionViewSlashMenuRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; ASlashMode: Boolean; const AFilter: string;
  ASel: Integer; AExpanded: Boolean; const ATheme: TTuiTheme);

implementation

function SessionViewSlashRowMark(ASelected: Boolean): string;
begin
  if ASelected then
    Result := '▸ '
  else
    Result := '  ';
end;

function SessionViewSlashSelSuffix(const AName, ADesc: string;
  ACol, AWidth: Integer): string;
begin
  Result := '  ▸ ' + AName + '  ' + ADesc;
  if ACol + System.Length(Result) >= AWidth then
    Result := '';
end;

function SessionViewWriteSlashName(ABuf: TBuffer; ARow, ACol: Integer;
  const AName: string; const AHits: array of Integer;
  const ATheme: TTuiTheme): Integer;
var
  LSeg: string;
  LI, LPrev, LByte: Integer;
begin
  Result := 0;
  LPrev := 1;
  for LI := 0 to System.Length(AHits) - 1 do
  begin
    LByte := AHits[LI];
    { 审查批次1 medium：0 = 无更多命中（调用方已清零填充）。
      必须在此终止，否则 0 < LPrev 只会被 Continue 跳过，
      后续项仍是垃圾。 }
    if LByte = 0 then
      Break;
    if LByte < LPrev then
      Continue;
    if LByte > LPrev then
    begin
      LSeg := System.Copy(AName, LPrev, LByte - LPrev);
      ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(ATheme));
      Inc(ACol, System.Length(LSeg));
      Inc(Result, System.Length(LSeg));
    end;
    LSeg := System.Copy(AName, LByte, 1);
    { T2 反色单源：直调 render.row（render.StyleInverted 转发壳已删，C5）。 }
    ABuf.SetString(ACol, ARow, LSeg, RenderRowInvertStyle(ThemeStyleText(ATheme)));
    Inc(ACol, System.Length(LSeg));
    Inc(Result, System.Length(LSeg));
    LPrev := LByte + 1;
  end;
  if LPrev <= System.Length(AName) then
  begin
    LSeg := System.Copy(AName, LPrev, System.Length(AName) - LPrev + 1);
    ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(ATheme));
    Inc(Result, System.Length(LSeg));
  end;
end;

function SessionViewSlashGroupRows(ABuf: TBuffer;
  const AMatched: array of TuiCommandMeta;
  const AGroups: array of TuiSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, AX, ARowBase, AHintRow: Integer;
  const ATheme: TTuiTheme): Integer;
var
  LHits: array[0..7] of Integer;
  LI, LK, LCol, LRowNo, LSelRow, LSkip, LVisible: Integer;
  LText, LName, LDesc: string;
  LHitOk: Boolean;
  LMatchName: string;
  LStyle: TStyle;
  LGroup: TuiSlashGroup;

  { R-B24：把「选中项」滚动进可视区（旧实现只按 AHintRow 截断，选中第 10+
    项时屏上看不到，/help 菜单无法浏览）。行号含分组标题；LSkip 之前的行
    不写 buffer。 }
  procedure CountRows;
  var
    GI, GK: Integer;
  begin
    LSelRow := -1;
    LRowNo := 0;
    GK := 0;
    for GI := 0 to System.Length(AGroups) - 1 do
    begin
      Inc(LRowNo);
      while (GK < System.Length(AMatched)) and
        (AMatched[GK].Group = AGroups[GI]) do
      begin
        if GK = ASelIdx then
          LSelRow := LRowNo;
        Inc(LRowNo);
        Inc(GK);
      end;
    end;
    LSkip := 0;
    { 小可视区（1-2 行，S20 subview 锚定形态）不滚动，保持既有行号契约；
      3+ 行才把选中项滚进视野。 }
    if (ASelIdx >= 0) and (LVisible >= 3) and (LSelRow >= LVisible) then
      LSkip := LSelRow - LVisible + 1;
  end;

begin
  Result := ARowBase;
  LVisible := AHintRow - ARowBase;
  if LVisible < 1 then
    Exit;
  CountRows;
  LRowNo := 0;
  LK := 0;
  for LI := 0 to System.Length(AGroups) - 1 do
  begin
    LGroup := AGroups[LI];
    if Result >= AHintRow then
      Break;
    if LRowNo >= LSkip then
    begin
      ABuf.SetString(AX, Result,
        TuiSlashGroupTitleText(LGroup, AWidth), ThemeStyleDim(ATheme));
      Inc(Result);
    end;
    Inc(LRowNo);
    while (LK < System.Length(AMatched)) and
      (AMatched[LK].Group = LGroup) do
    begin
      if Result >= AHintRow then
        Break;
      if LRowNo >= LSkip then
      begin
        LName := AMatched[LK].Name;
        if LK = ASelIdx then
          LStyle := StyleFgBg(ATheme.Text, ATheme.Primary)
        else
          LStyle := ThemeStyleText(ATheme);
        LCol := 0;
        ABuf.SetString(AX + LCol, Result,
          SessionViewSlashRowMark(LK = ASelIdx), LStyle);
        LCol := LCol + 2;
        ABuf.SetString(AX + LCol, Result, AMatched[LK].Icon + ' ', LStyle);
        LCol := LCol + System.Length(AMatched[LK].Icon) + 1;
        { 审查批次1 medium（2026-11-28）：**命中数组必须先清零**。
          旧实现 LHits 是未初始化的栈数组，而 `SessionViewWriteSlashName`
          无条件遍历 Length(AHits)（=8）项整段消费；`TuiSlashMatch` 只写前 N 项
          （空 filter 时甚至直接返回 True 不写）⇒ 剩余项是**栈垃圾**：随机
          字符被反色、分段列数错误、命令名/描述错位，且结果依赖栈内容无法
          稳定钉住。现每次匹配前清零，writer 见 0 即终止。 }
        FillChar(LHits, SizeOf(LHits), 0);
        LHitOk := TuiSlashMatch(AFilter, LName, LHits);
        { 审查批次1 medium（2026-11-28）：**命中下标与写入串必须同一坐标系**。
          `TuiSlashMatch` 先 `Delete(LName,1,1)` 去掉前导 `/` 再记下标（`/` 本身
          不算命中），而这里把**含 `/` 的** LName 交给 writer ⇒ 高亮整体左移一位
          （`/status` 输入 `st` 时反色落在 `/s` 而非 `st`）。现把去掉 `/` 后的
          名字交给 writer，保证 hit 与写入串同坐标空间。 }
        if (System.Length(LName) > 0) and (LName[1] = '/') then
          LMatchName := System.Copy(LName, 2, System.Length(LName) - 1)
        else
          LMatchName := LName;
        if LK = ASelIdx then
          ABuf.SetString(AX + LCol, Result, LName, LStyle)
        else if LHitOk then
          LCol := LCol + SessionViewWriteSlashName(ABuf, Result, AX + LCol,
            LMatchName, LHits, ATheme)
        else
          ABuf.SetString(AX + LCol, Result, LName, LStyle);
        LCol := LCol + System.Length(LName);
        if TuiSlashDescFits(LCol, AMatched[LK].Desc, AWidth, LK = ASelIdx) then
        begin
          LDesc := TuiSlashDescClipped(AMatched[LK].Desc, LCol, AWidth);
          ABuf.SetString(AX + AWidth - System.Length(LDesc), Result, LDesc,
            ThemeStyleSoft(ATheme));
        end;
        Inc(Result);
      end;
      Inc(LRowNo);
      Inc(LK);
    end;
  end;
end;

procedure SessionViewSlashOverlayTail(ABuf: TBuffer; const AFilter: string;
  ARowBase: Integer; var ATopRow: Integer; AHintRow, AScrollY, AWidth: Integer;
  const ATheme: TTuiTheme);
begin
  if ARowBase <= AHintRow then
    ABuf.SetString(0, AHintRow, TuiSlashHintText(AWidth),
      ThemeStyleDim(ATheme));
  if ATopRow > AScrollY then
    Dec(ATopRow);
  ABuf.SetString(0, ATopRow, TuiSlashFilterText(AFilter),
    ThemeStyleText(ATheme));
  if ATopRow > AScrollY then
    ABuf.ClearRect(TRect.Make(0, AScrollY, AWidth, ATopRow - AScrollY));
end;

function SessionViewSlashOverlayBody(ABuf: TBuffer;
  const AMatched: array of TuiCommandMeta;
  const AGroups: array of TuiSlashGroup; ASelIdx: Integer;
  const AFilter: string; AWidth, ARowBase, AHintRow: Integer;
  const ATheme: TTuiTheme): Integer;
begin
  Result := ARowBase;
  if System.Length(AMatched) = 0 then
    ABuf.SetString(0, Result, TuiSlashUnknownText(AFilter, AWidth),
      ThemeStyleDim(ATheme))
  else
    Result := SessionViewSlashGroupRows(ABuf, AMatched, AGroups, ASelIdx,
      AFilter, AWidth, 0, Result, AHintRow, ATheme);
end;

procedure SessionViewSlashMenuHead(ABuf: TBuffer; var ARowBase: Integer;
  ATopRow, AHintRow, AWidth, AX: Integer; AMatchedEmpty: Boolean;
  const AFilter: string; const ATheme: TTuiTheme);
begin
  if AHintRow > ATopRow then
    ABuf.SetString(AX, AHintRow, TuiSlashHintText(AWidth),
      ThemeStyleDim(ATheme));
  if AMatchedEmpty then
  begin
    if ARowBase < AHintRow then
    begin
      ABuf.SetString(AX, ARowBase, TuiSlashUnknownText(AFilter, AWidth),
        ThemeStyleDim(ATheme));
      Inc(ARowBase);
    end;
  end;
end;

procedure SessionViewSlashMenuTail(ABuf: TBuffer; const AFilter, ASuffix: string;
  ATopRow, AHintRow, ARowBase, ASubX, ASubW: Integer; AShortBar: Boolean;
  const ATheme: TTuiTheme);
var
  LText: string;
  LUsed: Integer;
begin
  { 审查批次1 medium（2026-11-30）：**filter 行必须按宽度裁剪**。
    旧实现直接 SetString 不裁剪 ⇒ 用户输入很长的 `/` 过滤串时，过滤行
    **画穿工作台右边框/右栏**（overlay 直接画到主列外），破坏其它面板；
    这是用户可控的无界写入。现按 ASubW 裁剪（suffix 按剩余宽裁剪）。 }
  LText := ClipToWidth(TuiSlashFilterText(AFilter), ASubW);
  if AShortBar then
    LText := ClipToWidth(LText + '  · Esc 关闭', ASubW);
  ABuf.SetString(ASubX, ATopRow, LText, ThemeStyleText(ATheme));
  if ASuffix <> '' then
  begin
    LUsed := Integer(StringDisplayWidth(LText));
    if LUsed < ASubW then
      ABuf.SetString(ASubX + System.Length(LText), ATopRow,
        ClipToWidth(ASuffix, ASubW - LUsed), ThemeStyleSoft(ATheme));
  end;
  if ARowBase < AHintRow then
    ABuf.ClearRect(TRect.Make(ASubX, ARowBase, ASubW, AHintRow - ARowBase));
end;

procedure SessionViewSlashOverlayRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; const AFilter: string; ASel: Integer;
  AExpanded: Boolean; const ATheme: TTuiTheme);
var
  LMatched: TuiCommandMetaArray;
  LGroups: TuiSlashGroupArray;
  LRowBase, LTopRow, LHintRow: Integer;
  LSelIdx: Integer;
begin
  SessionSlashBuild(AFilter, ASel, LMatched, LGroups, LSelIdx);
  { R-B24：overlay 保持 S20 的 3 行底部锚定（既有门测按行号钉住）；
    选中项由 SessionViewSlashGroupRows 滚动进视野（修前第 10+ 项不可见）。 }
  { R-B26：/help（Expanded）用 12 行 overlay 一次浏览更多命令；普通 `/`
    输入保持 S20 的 3 行底部锚定（既有门测行号零改）。 }
  if AExpanded then
    LTopRow := ALayout.Scrollback.Bottom - 12
  else
    LTopRow := ALayout.Scrollback.Bottom - 3;
  if LTopRow < ALayout.Scrollback.Y then
    LTopRow := ALayout.Scrollback.Y;
  LHintRow := ALayout.Scrollback.Bottom - 1;
  LRowBase := LTopRow;
  LRowBase := SessionViewSlashOverlayBody(ABuf, LMatched, LGroups, LSelIdx,
    AFilter, ALayout.Scrollback.Width, LRowBase, LHintRow, ATheme);
  SessionViewSlashOverlayTail(ABuf, AFilter, LRowBase, LTopRow, LHintRow,
    ALayout.Scrollback.Y, ALayout.Scrollback.Width, ATheme);
end;

procedure SessionViewSlashMenuRender(ABuf: TBuffer;
  const ALayout: TTuiLayout; ASlashMode: Boolean; const AFilter: string;
  ASel: Integer; AExpanded: Boolean; const ATheme: TTuiTheme);
var
  LMatched: TuiCommandMetaArray;
  LGroups: TuiSlashGroupArray;
  LRowBase, LTopRow, LHintRow: Integer;
  LText: string;
  LSelIdx: Integer;
begin
  if not ASlashMode then
    Exit;
  { R-B24：保持 S20 分支判据（Subview=0 / 非 workbench 才走 overlay）；
    选中项滚动由 SessionViewSlashGroupRows 负责（修前第 10+ 项不可见）。 }
  { R-B26：/help 的 expanded 菜单统一走 12 行 overlay（不受 subview 高度
    限制）；普通 `/` 保持 S20 的 subview/3 行 overlay 分支。 }
  if AExpanded then
  begin
    SessionViewSlashOverlayRender(ABuf, ALayout, AFilter, ASel, True, ATheme);
    Exit;
  end;
  if (ALayout.Subview.Height = 0) or
     (not SessionViewWorkbenchActive(ALayout)) then
  begin
    SessionViewSlashOverlayRender(ABuf, ALayout, AFilter, ASel, False, ATheme);
    Exit;
  end;
  SessionSlashBuild(AFilter, ASel, LMatched, LGroups, LSelIdx);
  LTopRow := ALayout.Subview.Top;
  LHintRow := ALayout.Subview.Bottom - 1;
  LRowBase := LTopRow + 1;
  { R-B27：子视图菜单只占内区（X+1，宽-2），左右边框列不被菜单覆盖。 }
  SessionViewSlashMenuHead(ABuf, LRowBase, LTopRow, LHintRow,
    ALayout.Subview.Width - 2, ALayout.Subview.X + 1,
    System.Length(LMatched) = 0, AFilter, ATheme);
  if System.Length(LMatched) <> 0 then
  begin
    LRowBase := SessionViewSlashGroupRows(ABuf, LMatched, LGroups, LSelIdx,
      AFilter, ALayout.Subview.Width - 2, ALayout.Subview.X + 1,
      LRowBase, LHintRow, ATheme);
  end;
  LText := '';
  if (LSelIdx >= 0) and (LSelIdx < System.Length(LMatched)) then
    LText := SessionViewSlashSelSuffix(LMatched[LSelIdx].Name,
      LMatched[LSelIdx].Desc,
      System.Length(TuiSlashFilterText(AFilter)) +
        Ord(LHintRow <= LTopRow) * System.Length('  · Esc 关闭'),
      ALayout.Subview.Width - 2);
  SessionViewSlashMenuTail(ABuf, AFilter, LText, LTopRow, LHintRow, LRowBase,
    ALayout.Subview.X + 1, ALayout.Subview.Width - 2,
    LHintRow <= LTopRow, ATheme);
end;

end.
