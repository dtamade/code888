unit code888.tui.selection;

{**
 * M13 S13 — 文本选择状态机（纯函数，无 IO、无时钟）。
 *
 * 坐标 = 逻辑行（模型行，非 wrap 行）+ 显示列；「wrap 续行不换行」在
 * 逻辑行坐标下自然成立。模式三态（LAYOUT §7.2，汲取 grok text_selection）：
 *   smFlash / smHold / smWordSelect（默认）——约束高亮生命周期、双击、
 *   释放复制三个维度在编译期不漂移。
 *
 * 时间依赖（双击判定 <500ms）由调用方（session/AppLoop 时钟）注入——
 * 状态机本身不持时钟（LAYOUT §7.2 P1-6）。
 *
 * 复制粘合：调用方取 SelText 后走 core TClipboard（已存在，无需反哺）。
 * 列→字节偏移（BytePosForCol）为 core ColWidthUpTo 的二分逆映射，
 * 反哺候选（core 暂缺）。
 *
 * R27 显示宽度步进单源：RowDisplayStep/RowDisplayCol（tab 显示宽 =
 * `TuiTabWidthGet`，默认 CODE888_TUI_TAB_WIDTH，见 version.pas；E4 起可在
 * 配置 `tui.editor.tab_width` 启动期改为 1..16 的整应用单源）。本单元三件
 * 映射 + render.row 列映射 + scrollback 切片/选区 run 共用此步进，禁第二套
 * 宽度口径（裸 GraphemeNext 会把 #9 记 0 列，与渲染面分家）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.version,
  nextpas.core.tui.base;

type
  TTuiSelectionMode = (smFlash, smHold, smWordSelect);

const
  { 运行时 tab 显示宽合法区间：本单元为宽度口径单源，配置 schema/解析/钳制
    都引用 version 的这一对常量（禁第二套阈值）。 }
  kTuiTabWidthMin = CODE888_TUI_TAB_WIDTH_MIN;
  kTuiTabWidthMax = CODE888_TUI_TAB_WIDTH_MAX;

type
  { 选区（Anchor/Head 无序；Normalize 后 Anchor = 左上） }
  TTextSelection = record
    Active: Boolean;
    Mode: TTuiSelectionMode;
    Anchor: TPosition;   { 按下起点（X=列, Y=逻辑行） }
    Head: TPosition;     { 当前终点 }
  end;

{ 开始选区（按下）：清旧选区，锚定新起点 }
procedure SelBegin(var ASel: TTextSelection; const APos: TPosition);

{ 拖拽扩展：更新终点 }
procedure SelExtend(var ASel: TTextSelection; const APos: TPosition);

{ 清除选区 }
procedure SelClear(var ASel: TTextSelection);

{ 运行时 tab 显示宽单源（E4 `tui.editor.tab_width`）：
  - 默认 = 编译期 `CODE888_TUI_TAB_WIDTH`（4），与 E3 逐字节等价；
  - Set 按 1..16 钳制（config schema 已限，这里是自足兜底）；
  - 全应用唯一读口：RowDisplayStep（故 wrap 断点/scrollback 切片/行列换算
    自动同宽），行渲染的面填充与缩进参考线也读同一值。
  启动期写一次（launch 解析终值）；运行期不再变，故无需锁。 }
function TuiTabWidthGet: Integer;
procedure TuiTabWidthSet(AValue: Integer);

{ 归一化：Anchor 为左上角（列/行均有序） }
function SelNormalize(const ASel: TTextSelection): TTextSelection;

{ 选区是否覆盖某点（归一化后判定） }
function SelContains(const ASel: TTextSelection; const APos: TPosition): Boolean;

{ 行数组 + 选区 → 复制文本（行间 #10；行内按列切片；空选区返回 ''）。
  刀 49 契约：ALines 是「相对行数组」——ALines[0] 对应归一化 Anchor.Y
  所在逻辑行，可长于选区跨度（Head 行后截断）。实现以相对下标遍历、
  绝对逻辑行（Anchor.Y + I）判首/末行边界；绝不用数组下标冒充逻辑行号
  ——选区首行 ≠ 0 时两者错位曾致导出恒空。锚 grok text_selection.rs
  reconstruct_selection_text：行自带 block_line_idx 身份，成员判定按
  绝对行号，不依赖数组位置巧合。 }
function SelText(const ALines: array of string; const ASel: TTextSelection): string;

{ 双击选词：词边界 = **同类连续段**（空白 / 分隔符 / 词 三分类，tmux
  `word-separators` 语义；CJK 与 ASCII 词**同类**，故 CJK 连成一段且与相邻
  ASCII 相连——t13l 改，原为「CJK 逐字符」，见实现处注与 P2-6）。
  返回该词字节范围 [AStart, AStart+ALen)（AStart = 0 起字节偏移）。 }
procedure SelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);

{ 三击选行：整行范围 }
procedure SelLine(const ALine: string; out AStart, ALen: Integer);

{ 显示列 → 字节偏移（ColWidthUpTo 的二分逆映射；宽字符感知）。
  列超出行宽 → 行尾字节偏移。反哺 core 候选。
  **切点落在宽字符内部时向前（高字节）取整**：半截字符不能当起点。 }
function BytePosForCol(const S: AnsiString; ACol: Integer): Integer;

{ `BytePosForCol` 的 P/Len 面（零拷贝；编辑页鼠标落点/选区端点用行视图
  指针直接换算，不先构造行字符串）。ACol 按 [0, 行宽] 夹紧语义与字符串面
  逐字节相同：ACol ≤ 0 → 0；超宽 → ALen。 }
function BytePosForColP(AP: PAnsiChar; ALen, ACol: Integer): Integer;

{ `BytePosAfterCol` 的 P/Len 面（零拷贝；水平滚动左缘按字素上取整）。 }
function BytePosAfterColP(AP: PAnsiChar; ALen, ACol: Integer): Integer;

{ 字节偏移 → 显示列（BytePosForCol 的逆映射）。ABytePos 落在字符内部时
  **向下取整**到前一个 grapheme 边界——半个字符没有列号可言。
  双击选词/选行走这条路：SelWord/SelLine 出的是**字节**范围，选区坐标是
  **列**，中间必须过一次换算（t13k）。 }
function ColForBytePos(const S: AnsiString; ABytePos: Integer): Integer;

{ 显示列切点 → 该切点**之后**的字节偏移（选区尾端的正确算法）。
  与 BytePosForCol 的差别只在宽字符跨切点时：本函数**向上取整到字符末尾**
  （选区含它就要含全，半个 UTF-8 字符进剪贴板是坏数据），BytePosForCol 向下
  取整（选区起点不该含它）。ACol ≤ 0 → 0。 }
function BytePosAfterCol(const S: AnsiString; ACol: Integer): Integer;

{ 显示宽度步进单源（R27）：AStr 中 0 基字节 APos 处单位的字节长与显示列宽。
  `ACurCol` = 该单位起点所在显示列（调用方坐标原点）：#9 宽 = 下一停位
  （`TabW - ACurCol mod TabW`，1..TabW）；可打印 ASCII 走 1 字节/1 列快速
  路径，其余走 core 字素宽度模型（含宽字符 2 列、零宽合成）。APos 越界
  返回 False。所有字节↔列换算（本单元三件 + 渲染列映射 + scrollback
  切片/选区 run）必须经此。 }
function RowDisplayStep(AStr: PAnsiChar; ALen, APos, ACurCol: Integer;
  out ABytes, AWidth: Integer): Boolean;

{ 字节偏移 → 显示列（P/Len 面单源，零拷贝；字符串面 `RowDisplayCol` 转发
  至此）。AByte 按 [0, ALen] 夹紧；ALen = 0 时 AP 可为 nil（不读）。 }
function RowDisplayColP(AP: PAnsiChar; ALen, AByte: Integer): Integer;

{ 窗口化宽度探测（T2.7）：AStartCol = AP[0] 的绝对列；ALimit > 0 时
  达到 ALimit 即停并返回 False（AWidth = 停点），扫到行尾 True。
  长行 EOL/横向可滚判据只付可见宽。 }
function RowDisplayWidthBounded(AP: PAnsiChar; ALen, AStartCol, ALimit: Integer;
  out AWidth: Integer): Boolean;

{ 视觉段内字节 → 绝对显示列（T2.7）：从 AByteFrom 起扫到 AByte，起点列
  = AColFrom；字节夹到段内，长行装饰不再从行首重扫。 }
function RowDisplayColInSpanP(AP: PAnsiChar; ALen, AByteFrom, AByteTo,
  AColFrom, AByte: Integer): Integer;

{ T2.7 前缀 ASCII 判定：AP[0..ALen) 全为可打印 ASCII（0x20..0x7E）时
  每字节恰 1 列、无 tab/组合符；调用方可按 ACols 直接算断点。仅检查
  请求前缀，不读后缀。AP=nil/ALen<=0 返回 True。 }
function RowDisplayAsciiSimpleP(AP: PAnsiChar; ALen: Integer): Boolean;

{ 字节偏移 → 显示列（RowDisplayStep 累加）。AByte 按 [0, len] 夹紧；
  落字素内部时向上取整到该字素末端列（调用方应传字素边界）。 }
function RowDisplayCol(const AText: AnsiString; AByte: Integer): Integer;

type
  { 软换行段起点（字节偏移，升序；[0] 恒 0）。复用调用方容量，稳态零分配。
    E3-T6 起归本单元（宽度步进单源的同一坐标面）：行渲染服务与编辑态映射
    共用一套断点算法，避免 feature → view 新边。 }
  TTuiWrapBreaks = array of Integer;

{ 软换行断点纯算法（E3-T6）：按显示列宽 ACols 求各段起始字节偏移，单遍走
  `RowDisplayStep`。返回段数（≥1；空行 = 1 段）；ABreaks[0] = 0、升序、
  数组容量 ≥ 返回值。断点只落字素边界；单字素本身宽于 ACols 时独占一段
  （不产空段）；ACols <= 0 → 单段。`AColStarts[i]` = 第 i 段起点在本行内的
  绝对显示列（续行渲染与列滚动共用同一列坐标）。
  AMaxSegs > 0 → 至多产出 AMaxSegs+1 个起点即停（大行首屏只付可见宽）：
  返回 AMaxSegs+1 时末段区间不可信，调用方只应渲染前 AMaxSegs 段。 }
function TuiWrapBreaksCols(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks, AColStarts: TTuiWrapBreaks; AMaxSegs: Integer = 0): Integer;

{ 字节面（不建列数组）：语义同 `TuiWrapBreaksCols`。 }
function TuiWrapBreaks(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks: TTuiWrapBreaks; AMaxSegs: Integer = 0): Integer;

{ T2.7 纯可打印 ASCII 前缀快路径：每字节恰 1 列、无 tab/组合符，段起点即
  k*ACols，跳过一次 `RowDisplayStep` 扫描。只检查生成前 AMaxSegs 段所需的
  字节（截断时含下一段首字节，保证边界是字素起点）。返回 0 表示前缀含
  tab/控制符/非 ASCII，调用方必须回退 `TuiWrapBreaksCols`；否则返回段数，
  语义与 `TuiWrapBreaksCols` 完全一致（含 AMaxSegs 截断 = AMaxSegs+1）。 }
function TuiWrapBreaksAscii(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks, AColStarts: TTuiWrapBreaks; AMaxSegs: Integer = 0): Integer;

{ 取第 ASeg 段字节区间 [AStartByte, AEndByte)：段 i 终点 = 段 i+1 起点，
  末段终点 = ALen；ASeg 越界 → [ALen, ALen)（空段）。 }
procedure TuiWrapSegment(const ABreaks: TTuiWrapBreaks; ASegCount,
  ALen, ASeg: Integer; out AStartByte, AEndByte: Integer);

{ 字节偏移 → 段号（二分查找；结果夹紧到 [0, ASegCount-1]）。 }
function TuiWrapSegOf(const ABreaks: TTuiWrapBreaks; ASegCount,
  AByte: Integer): Integer;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.grapheme;

var
  { 0 = 未显式设置 → 沿编译期默认（避免单元初始化顺序影响缺省值）。 }
  GTuiTabWidth: Integer = 0;

function TuiTabWidthGet: Integer;
begin
  if GTuiTabWidth = 0 then
    Result := CODE888_TUI_TAB_WIDTH
  else
    Result := GTuiTabWidth;
end;

procedure TuiTabWidthSet(AValue: Integer);
begin
  if AValue < kTuiTabWidthMin then
    AValue := kTuiTabWidthMin
  else if AValue > kTuiTabWidthMax then
    AValue := kTuiTabWidthMax;
  GTuiTabWidth := AValue;
end;

procedure SelBegin(var ASel: TTextSelection; const APos: TPosition);
begin
  ASel.Active := True;
  ASel.Anchor := APos;
  ASel.Head := APos;
end;

procedure SelExtend(var ASel: TTextSelection; const APos: TPosition);
begin
  if ASel.Active then
    ASel.Head := APos;
end;

procedure SelClear(var ASel: TTextSelection);
begin
  ASel.Active := False;
end;

function SelNormalize(const ASel: TTextSelection): TTextSelection;
begin
  Result := ASel;
  if not Result.Active then
    Exit;
  if (Result.Head.Y < Result.Anchor.Y) or
    ((Result.Head.Y = Result.Anchor.Y) and (Result.Head.X < Result.Anchor.X)) then
  begin
    Result.Anchor := ASel.Head;
    Result.Head := ASel.Anchor;
  end;
end;

function SelContains(const ASel: TTextSelection; const APos: TPosition): Boolean;
var
  LSel: TTextSelection;
begin
  if not ASel.Active then
    Exit(False);
  LSel := SelNormalize(ASel);
  if (APos.Y < LSel.Anchor.Y) or (APos.Y > LSel.Head.Y) then
    Exit(False);
  if APos.Y = LSel.Anchor.Y then
    if APos.X < LSel.Anchor.X then
      Exit(False);
  if APos.Y = LSel.Head.Y then
    if APos.X > LSel.Head.X then
      Exit(False);
  Result := True;
end;

function RowDisplayStep(AStr: PAnsiChar; ALen, APos, ACurCol: Integer;
  out ABytes, AWidth: Integer): Boolean;
var
  LGR: TGraphemeResult;
  LTabW, LCh: Integer;
begin
  ABytes := 0;
  AWidth := 0;
  if (APos < 0) or (APos >= ALen) or (AStr = nil) then
    Exit(False);
  if AStr[APos] = #9 then
  begin
    LTabW := TuiTabWidthGet;
    if LTabW < 1 then
      LTabW := 1;
    if ACurCol < 0 then
      ACurCol := 0;
    ABytes := 1;                         { tab：1 字节、宽到下一停位 }
    AWidth := LTabW - (ACurCol mod LTabW);
    Exit(True);
  end;
  LCh := Byte(AStr[APos]);
  { 可打印 ASCII 单字节快速路径：仅在下一字节也是 ASCII（或行尾）时成立。
    下一字节 >= $80 可能是组合符/VS16/ZWJ，必须走字素模型，否则会把
    `e`+重音、`1`+键帽拆成两个步进。 }
  if (LCh >= 32) and (LCh < 127) and
    ((APos + 1 >= ALen) or (Byte(AStr[APos + 1]) < 128)) then
  begin
    ABytes := 1;
    AWidth := 1;
    Exit(True);
  end;
  LGR := GraphemeNext(PByte(AStr) + APos, SizeUInt(ALen - APos));
  ABytes := LGR.ByteLen;
  if ABytes <= 0 then
    ABytes := 1;
  AWidth := LGR.Width;
  if AWidth < 0 then
    AWidth := 0;
  Result := True;
end;

function RowDisplayColP(AP: PAnsiChar; ALen, AByte: Integer): Integer;
var
  LPos, LStepB, LStepW: Integer;
begin
  if AByte < 0 then
    AByte := 0
  else if AByte > ALen then
    AByte := ALen;
  Result := 0;
  LPos := 0;
  while LPos < AByte do
  begin
    if not RowDisplayStep(AP, ALen, LPos, Result, LStepB, LStepW) then
      Break;
    Inc(LPos, LStepB);
    Inc(Result, LStepW);
  end;
end;

function RowDisplayCol(const AText: AnsiString; AByte: Integer): Integer;
begin
  Result := RowDisplayColP(PAnsiChar(AText), System.Length(AText), AByte);
end;

{ 窗口化宽度探测：从 AP[0] 扫到行尾，AStartCol = AP[0] 的绝对列。
  ALimit > 0 且宽度达到 ALimit 即停并返回 False（AWidth = 停点）；
  扫到行尾返回 True，AWidth = 行尾绝对列。 }
function RowDisplayWidthBounded(AP: PAnsiChar; ALen, AStartCol, ALimit: Integer;
  out AWidth: Integer): Boolean;
var
  LPos, LStepB, LStepW: Integer;
begin
  AWidth := AStartCol;
  if (AP = nil) or (ALen <= 0) then
    Exit(True);
  LPos := 0;
  while LPos < ALen do
  begin
    if not RowDisplayStep(AP, ALen, LPos, AWidth, LStepB, LStepW) then
      Break;
    Inc(LPos, LStepB);
    Inc(AWidth, LStepW);
    if (ALimit > 0) and (AWidth >= ALimit) then
      Exit(False);
  end;
  Result := True;
end;

{ 视觉段内字节 → 绝对显示列：从 AByteFrom 起扫到 AByte，起点列 = AColFrom。
  AByte 夹到 [AByteFrom, AByteTo] 且不越 [0, ALen]；只付段内宽度。 }
function RowDisplayColInSpanP(AP: PAnsiChar; ALen, AByteFrom, AByteTo,
  AColFrom, AByte: Integer): Integer;
var
  LPos, LStop, LStepB, LStepW: Integer;
begin
  if AByteFrom < 0 then
    AByteFrom := 0
  else if AByteFrom > ALen then
    AByteFrom := ALen;
  if AByteTo < AByteFrom then
    AByteTo := AByteFrom
  else if AByteTo > ALen then
    AByteTo := ALen;
  if AByte < AByteFrom then
    AByte := AByteFrom
  else if AByte > AByteTo then
    AByte := AByteTo;
  Result := AColFrom;
  LPos := AByteFrom;
  LStop := AByte;
  while LPos < LStop do
  begin
    if not RowDisplayStep(AP, ALen, LPos, Result, LStepB, LStepW) then
      Break;
    Inc(LPos, LStepB);
    Inc(Result, LStepW);
  end;
end;

function RowDisplayAsciiSimpleP(AP: PAnsiChar; ALen: Integer): Boolean;
var
  LPos: Integer;
begin
  if (AP = nil) or (ALen <= 0) then
    Exit(True);
  LPos := 0;
  while LPos + 8 <= ALen do
  begin
    if (Byte(AP[LPos]) < 32) or (Byte(AP[LPos]) > 126) or
      (Byte(AP[LPos + 1]) < 32) or (Byte(AP[LPos + 1]) > 126) or
      (Byte(AP[LPos + 2]) < 32) or (Byte(AP[LPos + 2]) > 126) or
      (Byte(AP[LPos + 3]) < 32) or (Byte(AP[LPos + 3]) > 126) or
      (Byte(AP[LPos + 4]) < 32) or (Byte(AP[LPos + 4]) > 126) or
      (Byte(AP[LPos + 5]) < 32) or (Byte(AP[LPos + 5]) > 126) or
      (Byte(AP[LPos + 6]) < 32) or (Byte(AP[LPos + 6]) > 126) or
      (Byte(AP[LPos + 7]) < 32) or (Byte(AP[LPos + 7]) > 126) then
      Exit(False);
    Inc(LPos, 8);
  end;
  while LPos < ALen do
  begin
    if (Byte(AP[LPos]) < 32) or (Byte(AP[LPos]) > 126) then
      Exit(False);
    Inc(LPos);
  end;
  Result := True;
end;

function BytePosForCol(const S: AnsiString; ACol: Integer): Integer;
begin
  Result := BytePosForColP(PAnsiChar(S), System.Length(S), ACol);
end;

function BytePosForColP(AP: PAnsiChar; ALen, ACol: Integer): Integer;
var
  LPos, LWidth, LStepB, LStepW: Integer;
begin
  Result := 0;
  if (ACol <= 0) or (ALen <= 0) or (AP = nil) then
    Exit;
  { 单遍线性：逐显示步进累宽，宽超限即停（与二分语义等价，结果恒落 grapheme 边界；
    tab 记 CODE888_TUI_TAB_WIDTH 列——R27 单源，与渲染列映射同口径） }
  LPos := 0;
  LWidth := 0;
  while LPos < ALen do
  begin
    if not RowDisplayStep(AP, ALen, LPos, LWidth, LStepB, LStepW) then
      Break;
    if LWidth + LStepW > ACol then
      Break;
    Inc(LPos, LStepB);
    Inc(LWidth, LStepW);
  end;
  Result := LPos;
end;

function ColForBytePos(const S: AnsiString; ABytePos: Integer): Integer;
var
  LPos, LLen, LStepB, LStepW: Integer;
begin
  Result := 0;
  if (ABytePos <= 0) or (System.Length(S) = 0) then
    Exit;
  LLen := System.Length(S);
  LPos := 0;
  { **向下取整**：只计**完整落在**切点之前的字形。切点落在这个字形内部就停。
    这与 BytePosAfterCol 的向上取整是一对，方向不能反——
    选区起点取整到字形**首**列（宽字符整字选中），尾端取整到字形**末**之后。
    锚 grok-build `endpoint_start_col` / `endpoint_end_col`（text_selection.rs
    :979-987）：「a selection whose first cell is col: the first column of the
    grapheme there, so a wide character is selected whole」。 }
  while LPos < ABytePos do
  begin
    if not RowDisplayStep(PAnsiChar(S), LLen, LPos, Result, LStepB, LStepW) then
      Break;
    if LPos + LStepB > ABytePos then
      Break;
    Inc(LPos, LStepB);
    Inc(Result, LStepW);
  end;
end;

function BytePosAfterCol(const S: AnsiString; ACol: Integer): Integer;
begin
  Result := BytePosAfterColP(PAnsiChar(S), System.Length(S), ACol);
end;

function BytePosAfterColP(AP: PAnsiChar; ALen, ACol: Integer): Integer;
var
  LPos, LWidth, LStepB, LStepW: Integer;
begin
  Result := 0;
  if (ACol <= 0) or (ALen <= 0) or (AP = nil) then
    Exit;
  LPos := 0;
  LWidth := 0;
  while LPos < ALen do
  begin
    if not RowDisplayStep(AP, ALen, LPos, LWidth, LStepB, LStepW) then
      Break;
    if LWidth + LStepW > ACol then
    begin
      { 切点落在这个单位内部（LWidth < ACol 说明还有剩余列没走完，不是干净
        边界）：向上取整到单位末尾。LWidth = ACol 则是正好停在边界，不进这支。 }
      if LWidth < ACol then
        Inc(LPos, LStepB);
      Break;
    end;
    Inc(LPos, LStepB);
    Inc(LWidth, LStepW);
  end;
  Result := LPos;
end;

function SelText(const ALines: array of string; const ASel: TTextSelection): string;
var
  LSel: TTextSelection;
  LI, LY, LIter: Integer;
  LStart, LLen, LSlice, LTotal, LDest, LLineLen: Integer;
  LLine: string;
  LStarts: array of Integer;
  LSlices: array of Integer;
begin
  Result := '';
  if not ASel.Active then
    Exit;
  LSel := SelNormalize(ASel);
  { LI = ALines 相对下标；LY = 绝对逻辑行（ALines[0] ↔ Anchor.Y 行）。
    数组长于选区跨度时在 Head 行截断。单次 SetLength 预分配 + Move 填充，
    行边界缓存复用（填充遍不重算 BytePos）。 }
  if System.High(ALines) < 0 then
    Exit;
  System.SetLength(LStarts, System.Length(ALines));
  System.SetLength(LSlices, System.Length(ALines));
  LIter := 0;
  LTotal := 0;
  for LI := 0 to System.High(ALines) do
  begin
    LY := LSel.Anchor.Y + LI;
    if LY > LSel.Head.Y then
      Break;
    LLine := ALines[LI];
    if LY = LSel.Anchor.Y then
      LStart := BytePosForCol(LLine, LSel.Anchor.X)
    else
      LStart := 0;
    if LY = LSel.Head.Y then
      { t13k：Head.X 是**闭区间尾列** ⇒ 尾切点在 Head.X + 1 列，且宽字符跨切点
        要向上取整。旧的 `BytePosForCol(Head.X) - LStart + 1` 是「尾字节 +1
        字节」——尾列落在一个 3 字节的 CJK 上时只切到首字节，剪贴板里半个
        UTF-8 序列。单字选中（Anchor=Head=该字首列）必踩。 }
      LLen := BytePosAfterCol(LLine, LSel.Head.X + 1) - LStart
    else
      LLen := System.Length(LLine) - LStart;
    LSlice := 0;
    if LLen > 0 then
    begin
      LLineLen := System.Length(LLine);
      if LStart < LLineLen then
      begin
        LSlice := LLen;
        if LSlice > LLineLen - LStart then
          LSlice := LLineLen - LStart;
      end;
    end;
    LStarts[LIter] := LStart;
    LSlices[LIter] := LSlice;
    Inc(LTotal, LSlice);
    if LY < LSel.Head.Y then
      Inc(LTotal);
    Inc(LIter);
  end;
  if (LIter = 0) or (LTotal = 0) then
    Exit;
  System.SetLength(Result, LTotal);
  LDest := 0;
  for LI := 0 to LIter - 1 do
  begin
    LSlice := LSlices[LI];
    if LSlice > 0 then
    begin
      LLine := ALines[LI];
      System.Move(LLine[1 + LStarts[LI]], Result[1 + LDest], LSlice);
      Inc(LDest, LSlice);
    end;
    if LSel.Anchor.Y + LI < LSel.Head.Y then
    begin
      Result[1 + LDest] := #10;
      Inc(LDest);
    end;
  end;
end;

procedure SelLine(const ALine: string; out AStart, ALen: Integer);
begin
  AStart := 0;
  ALen := System.Length(ALine);
end;

{ 双击选词：词 = **同类连续段**（空白 / 分隔符 / 词 三分类，与 tmux
  `word-separators` 语义一致）。

  t13l 之前是「CJK 逐字符」：CJK 单列一类，命中即收一个字符返回、不与前后粘连。
  改成与 ASCII 词**同类**。锚 grok-build `classify_grapheme` +
  `word_boundaries_at_col`（scrollback/text_selection.rs:1176-1240）与其
  `word_boundaries_consecutive_wide_chars` 测试（:2473-2478：两个字都是 Word 类
  ⇒ 合成 0..4）、`'a界b' → 0..4`（:2464-2471）——CJK 与相邻 ASCII 连成一个词。

  **拒绝的备选**：codex 用 `unicode_segmentation` 的 `split_word_bound_indices`
  （bottom_pane/textarea.rs:67）做真 Unicode 分词。但 UAX #29 把 CJK 逐字当独立
  词，得到的正是本刀要去掉的行为；且只用于「光标移到上词首」，不做双击选词。
  要按段选，分词库反而帮不上。

  **扩词必须按 grapheme 走**：旧的向前扩展 `Dec(AStart)` 每次退 1 **字节**，
  只对单字节字符成立——CJK 一旦并入同类就会走进 UTF-8 连续字节里。故改为
  **整行单趟前扫**（core 只有 `GraphemeNext`、没有反向游走，反向逐字形步进
  会退化成 O(n²)）：一趟里维护「当前同类段的起点」，命中点击点时记下该起点，
  再走到同类段结束。 }
procedure SelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
var
  LPos, LLen, LClick, LRunStart: Integer;
  LC: Byte;
  LKind, LRunKind, LCur: Integer;   { 0 非词（空白/标点）；1 词 }
  LHit: Boolean;
  LGR: TGraphemeResult;

  function CharKind(AIdx1: Integer): Integer;
  begin
    if (AIdx1 < 1) or (AIdx1 > System.Length(ALine)) then
      Exit(0);
    LC := System.Ord(ALine[AIdx1]);
    if LC < 128 then
    begin
      if ((LC >= 48) and (LC <= 57)) or ((LC >= 65) and (LC <= 90)) or
        ((LC >= 97) and (LC <= 122)) or (LC = 95) then
        Exit(1);
      Exit(0);
    end;
    if (LC and $C0) = $80 then
      Exit(0);   { UTF-8 连续字节：非词边界（不该被问到，见调用点只问首字节） }
    Exit(1);     { UTF-8 首字节：非 ASCII 文字 ⇒ 词类（与 ASCII 词同类） }
  end;

begin
  AStart := 0;
  ALen := 0;
  if ALine = '' then
    Exit;
  LLen := System.Length(ALine);
  LClick := BytePosForCol(ALine, ACol);   { 0-based 字节偏移，恒落 grapheme 起点 }
  LPos := 0;
  LRunKind := 0;
  LRunStart := 0;
  LHit := False;
  LKind := 0;
  while LPos < LLen do
  begin
    LGR := GraphemeNext(PByte(ALine) + LPos, LLen - LPos);
    if LGR.ByteLen <= 0 then
      Break;
    LCur := CharKind(LPos + 1);
    { 段尾判定必须在 Inc **之前**：此时 LPos 正是段外首字节 = 段尾切点。
      放在 Inc 之后会多算一格——'foo bar baz' 点 'bar' 会得 len 4 而不是 3。 }
    if LHit and (LCur <> LKind) then
      Break;
    if LCur <> LRunKind then
    begin
      LRunKind := LCur;
      LRunStart := LPos;
    end;
    if LPos = LClick then
    begin
      LHit := True;
      LKind := LCur;
      AStart := LRunStart;
    end;
    Inc(LPos, LGR.ByteLen);
  end;
  if not LHit then
  begin
    AStart := 0;
    ALen := 0;
    Exit;   { 切点越界（列超出行宽）→ 空词 }
  end;
  if LKind = 0 then
  begin
    AStart := 0;
    ALen := 0;
    Exit;   { 起点非词（空白/标点）→ 空词，沿旧语义 }
  end;
  ALen := LPos - AStart;
end;

{ 断点表扩容：只为写入下标 AIndex 服务；容量翻倍复用（稳态零分配）。 }
procedure WrapReserve(var AArr: TTuiWrapBreaks; AIndex: Integer);
var
  LCap: Integer;
begin
  LCap := System.Length(AArr);
  if AIndex < LCap then
    Exit;
  if LCap < 8 then
    LCap := 8;
  while LCap <= AIndex do
    LCap := LCap * 2;
  System.SetLength(AArr, LCap);
end;

{ 单遍断点扫描（两个公开面的共同实现）：AWantCols 时同步写段起点绝对列。
  AMaxSegs > 0 → 首次超出即停（返回 AMaxSegs+1 个起点，末段区间不可信）。 }
function WrapScan(AP: PAnsiChar; ALen, ACols: Integer; AMaxSegs: Integer;
  var ABreaks, AColStarts: TTuiWrapBreaks; AWantCols: Boolean): Integer;
var
  LPos, LStepB, LStepW, LSegW, LCount, LCol: Integer;
begin
  if (AP = nil) or (ALen < 0) then
    ALen := 0;
  LCount := 1;
  LCol := 0;
  WrapReserve(ABreaks, 0);
  ABreaks[0] := 0;
  if AWantCols then
  begin
    WrapReserve(AColStarts, 0);
    AColStarts[0] := 0;
  end;
  if (ALen > 0) and (ACols > 0) then
  begin
    LPos := 0;
    LSegW := 0;
    while LPos < ALen do
    begin
      if not RowDisplayStep(AP, ALen, LPos, LCol, LStepB, LStepW) then
        Break;
      { 段首（LSegW = 0）不断：宽于 ACols 的单字素独占一段，不产空段 }
      if (LSegW > 0) and (LSegW + LStepW > ACols) then
      begin
        WrapReserve(ABreaks, LCount);
        ABreaks[LCount] := LPos;
        if AWantCols then
        begin
          WrapReserve(AColStarts, LCount);
          AColStarts[LCount] := LCol;
        end;
        Inc(LCount);
        LSegW := 0;
        if (AMaxSegs > 0) and (LCount > AMaxSegs) then
          Exit(LCount);
      end;
      Inc(LSegW, LStepW);
      Inc(LCol, LStepW);
      Inc(LPos, LStepB);
    end;
  end;
  Result := LCount;
end;

function TuiWrapBreaksCols(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks, AColStarts: TTuiWrapBreaks; AMaxSegs: Integer): Integer;
begin
  Result := WrapScan(AP, ALen, ACols, AMaxSegs, ABreaks, AColStarts, True);
end;

function TuiWrapBreaks(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks: TTuiWrapBreaks; AMaxSegs: Integer): Integer;
var
  LUnused: TTuiWrapBreaks;
begin
  LUnused := nil;
  Result := WrapScan(AP, ALen, ACols, AMaxSegs, ABreaks, LUnused, False);
end;

function TuiWrapBreaksAscii(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks, AColStarts: TTuiWrapBreaks; AMaxSegs: Integer): Integer;
var
  LCheck, LCount, LI: Integer;
begin
  Result := 0;
  if (AP = nil) or (ALen < 0) then
    ALen := 0;
  if ACols < 1 then
    Exit;
  if AMaxSegs < 0 then
    AMaxSegs := 0;
  if AMaxSegs > 0 then
  begin
    { 截断判定只需覆盖 AMaxSegs 段内容 + 下一段首字节（边界字素安全）。 }
    LCheck := AMaxSegs * ACols + 1;
    if LCheck > ALen then
      LCheck := ALen;
  end
  else
    LCheck := ALen;
  if not RowDisplayAsciiSimpleP(AP, LCheck) then
    Exit;
  if (AMaxSegs > 0) and (ALen > AMaxSegs * ACols) then
    LCount := AMaxSegs + 1           { 截断：末项仅是下一段边界 }
  else if ALen = 0 then
    LCount := 1
  else
    LCount := (ALen + ACols - 1) div ACols;
  for LI := 0 to LCount - 1 do
  begin
    WrapReserve(ABreaks, LI);
    WrapReserve(AColStarts, LI);
    ABreaks[LI] := LI * ACols;
    AColStarts[LI] := LI * ACols;
  end;
  Result := LCount;
end;

procedure TuiWrapSegment(const ABreaks: TTuiWrapBreaks; ASegCount,
  ALen, ASeg: Integer; out AStartByte, AEndByte: Integer);
var
  LStart, LEnd: Integer;
begin
  if ALen < 0 then
    ALen := 0;
  { 越界段 = 行尾空段；数组短于声明段数时同样不越界读 }
  if (ASegCount < 1) or (ASeg < 0) or (ASeg >= ASegCount) or
    (ASeg >= System.Length(ABreaks)) then
  begin
    AStartByte := ALen;
    AEndByte := ALen;
    Exit;
  end;
  LStart := ABreaks[ASeg];
  if LStart < 0 then
    LStart := 0
  else if LStart > ALen then
    LStart := ALen;
  if ASeg + 1 < ASegCount then
    LEnd := ABreaks[ASeg + 1]
  else
    LEnd := ALen;
  if LEnd < LStart then
    LEnd := LStart
  else if LEnd > ALen then
    LEnd := ALen;
  AStartByte := LStart;
  AEndByte := LEnd;
end;

function TuiWrapSegOf(const ABreaks: TTuiWrapBreaks; ASegCount,
  AByte: Integer): Integer;
var
  LLo, LHi, LMid, LCount: Integer;
begin
  LCount := ASegCount;
  if LCount > System.Length(ABreaks) then
    LCount := System.Length(ABreaks);
  if LCount < 1 then
    Exit(0);
  { 找最后一个起点 <= AByte 的段：负字节落段 0，行尾/越界落末段 }
  LLo := 0;
  LHi := LCount - 1;
  while LLo < LHi do
  begin
    LMid := (LLo + LHi + 1) div 2;
    if ABreaks[LMid] <= AByte then
      LLo := LMid
    else
      LHi := LMid - 1;
  end;
  Result := LLo;
end;

end.
