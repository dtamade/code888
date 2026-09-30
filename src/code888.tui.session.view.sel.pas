{ 刀 8（S45j）—— 文本选区判据窄口。

  T4 去向（见 docs/tui/view-ruling.md TUI view 裁决表 #6）：merge→selection；
  sel 自述零持有全转发，叶 `code888.tui.selection` 为真源；本单元一行转发保持，
  不改逻辑；REMOVAL_IN：无（keep 薄转发，调用方 pointerctl/keyroute 经此不直调叶）。

  持有什么：**什么都不持**。八件全是薄转发到 `code888.tui.selection` 的
    纯面（归一化 / 取文本 / 起选 / 扩选 / 清空 / 取词 / 取行 / 位点；取词
    取行走**列**口径，见下）。
  不持有什么：选区的**状态**（在 `pointerctl` 自持的 `FSelection`）。

  纯度：选区判据单源在 `code888.tui.selection`，本单元零自有决策——它的
    存在意义是让渲染面不直调叶单元（t17b 起的既定分层）。
}
unit code888.tui.session.view.sel;

interface

uses
  code888.version,
  code888.tui.selection,
  nextpas.core.tui.base;

{ t17b：selection 纯函数窄口（session 不直引 selection 叶单元）。 }
function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;

function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;

procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);

procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);

procedure SessionViewSelClear(var ASel: TTextSelection);

{ t13k：**列**坐标的双击选词 / 选行——选区 X 是列，所以窄口只出**列**范围。
  旧窄口出的是**字节**范围（`SelWord`/`SelLine` 的口径），调用方拿字节当列
  用，在任何含 CJK 的行上都会错位（'ab中文cd' 双击 文：字节 5..7 当列用 ⇒
  选中 列5..7 = 文的右半 + cd，正确是 列4..5），t13k 已连同字节版窄口一并退役。
  字节↔列换算单源在 `code888.tui.selection`（`ColForBytePos` / `BytePosAfterCol`）。 }
procedure SessionViewSelWordCols(const ALine: string; ACol: Integer;
  out AFromCol, AToCol: Integer);

procedure SessionViewSelLineCols(const ALine: string;
  out AFromCol, AToCol: Integer);

{ t13m：拖选到视口边缘的自滚判据（纯函数）。ARow = 指针所在 buffer 行，
  [ATop, ABottom) = 内容行带（buffer 行）。返回是否该自滚，并给出方向
  （-1 上 / +1 下）与速度（行/拍）。

  锚 grok-build `compute_autoscroll`（scrollback/text_selection.rs:40-60）：
  边缘带 `EDGE_THRESHOLD = 2` 是**绝对常量**、不随视口高度缩放；带外直接
  不滚。速度按「越过边缘带外沿的距离」取阶梯 `speed_for_distance`（:69-77）：
  0-2 → 1、3-5 → 2、6-10 → 3、11+ → 5，**纯每拍量、无时间项、硬上限 5**。
  下方分支的距离要 +1（:57），否则指针正好压在带外沿上时算成 0。

  关键不变式（照抄 grok-build 的教训）：**本函数只由指针移动事件调用**，
  tick 侧只读已算好的方向/速度、绝不回写——否则在边界上会自激来回抖
  （他们为此专门有 PTY 回归 `drag_autoscroll_no_bounce_pty.rs`）。 }
function SessionViewSelAutoScroll(ARow, ATop, ABottom: Integer;
  out ADir, ASpeed: Integer): Boolean;

{ 速度阶梯：越过边缘的距离 → 行/拍。距离 ≤ 0 归 1（指针正压带外沿）。 }
function SessionViewSelAutoSpeed(ADistance: Integer): Integer;

function SessionViewSelPos(AX, AY: Integer): TPosition;

implementation

function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;
begin
  Result := SelNormalize(ASel);
end;

function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;
begin
  Result := SelText(ALines, ASel);
end;

procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);
begin
  SelBegin(ASel, APos);
end;

procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);
begin
  SelExtend(ASel, APos);
end;

procedure SessionViewSelClear(var ASel: TTextSelection);
begin
  SelClear(ASel);
end;

procedure SessionViewSelWordCols(const ALine: string; ACol: Integer;
  out AFromCol, AToCol: Integer);
var
  LStart, LLen: Integer;
begin
  AFromCol := 0;
  AToCol := -1;
  SelWord(ALine, ACol, LStart, LLen);
  if LLen <= 0 then
    Exit;
  AFromCol := ColForBytePos(ALine, LStart);
  { 尾端是闭区间列：字节尾切点换算成列后再退一列（那一列已被含在内）。 }
  AToCol := ColForBytePos(ALine, LStart + LLen) - 1;
  if AToCol < AFromCol then
    AToCol := AFromCol;
end;

procedure SessionViewSelLineCols(const ALine: string;
  out AFromCol, AToCol: Integer);
begin
  AFromCol := 0;
  { 整行显示宽 - 1 = 最后一列。旧的 `System.Length(ALine) - 1` 是**字节**长
    - 1：'中文' 得 5，而最后一列是 3 ⇒ 三击多选 2 列（超出行尾，复制也错）。 }
  AToCol := ColForBytePos(ALine, System.Length(ALine)) - 1;
  if AToCol < 0 then
    AToCol := 0;
end;

function SessionViewSelAutoSpeed(ADistance: Integer): Integer;
begin
  { 阶梯锚 grok-build speed_for_distance（text_selection.rs:69-77）。上界用
    减法而非 saturating：ADistance 已在调用方钳到非负。 }
  if ADistance <= 2 then
    Exit(1);
  if ADistance <= 5 then
    Exit(2);
  if ADistance <= 10 then
    Exit(3);
  Result := CODE888_TUI_SEL_AUTOSCROLL_MAX;
end;

function SessionViewSelAutoScroll(ARow, ATop, ABottom: Integer;
  out ADir, ASpeed: Integer): Boolean;
var
  LBand: Integer;
begin
  ADir := 0;
  ASpeed := 0;
  LBand := CODE888_TUI_SEL_EDGE_ROWS;
  { **只拒上界**：行号在内容带之上（buffer 行 < ATop，即粘性头/上方 chrome）
    不自滚——grok-build 同样把头行当惰性区（agent_view/selection.rs:987-989）。

    行号在内容带之下（ARow ≥ ABottom，即指针拖过最后一行进入输入区/状态条）
    **必须仍判为底边自滚**：那正是「超调」，速度阶梯 1→2→3→5 只在超调时爬得
    到高档（`>= ABottom - LBand` 对任意大的行号都成立）。我第一版误加了下界
    守卫、把超调整个挡掉，阶梯于是永远停在第一档——门测当场抓到。
    负数行同样拒（ATop=0 时即上界）。 }
  if ARow < ATop then
    Exit(False);
  { 空内容带 / 带窄于两倍边缘带时无自滚可言（grok-build height==0 → None） }
  if ABottom - ATop <= 0 then
    Exit(False);
  if ABottom - ATop <= LBand * 2 then
    Exit(False);
  if ARow < ATop + LBand then
  begin
    ADir := -1;
    ASpeed := SessionViewSelAutoSpeed(ATop + LBand - ARow);
    Exit(True);
  end;
  { 下方分支距离 +1：指针正压带外沿时算 0，+1 后才落到阶梯第一档 }
  if ARow >= ABottom - LBand then
  begin
    ADir := 1;
    ASpeed := SessionViewSelAutoSpeed(ARow - (ABottom - LBand) + 1);
    Exit(True);
  end;
  Result := False;
end;

function SessionViewSelPos(AX, AY: Integer): TPosition;
begin
  if AX < 0 then
    AX := 0;
  if AY < 0 then
    AY := 0;
  Result := PositionMake(Word(AX), Word(AY));
end;

end.
