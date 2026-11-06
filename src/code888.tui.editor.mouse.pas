unit code888.tui.editor.mouse;

{**
 * editor.mouse — 编辑页鼠标面单源。
 *   E3-T5：视觉行上的光标寻址（Up/Down 保列、选区锚反推）——TEditorMouseBase。
 *   T4.2 L2：鼠标手势**纯判据**（连击数→手势 / 词·行字节范围 / 中键与
 *   越界自滚的路由决策），零 IO、零第二套计时/词边界状态机。
 *
 * 高复用（全局规则 §8 / CONTRACT §76）：计时由装配层调既有
 * `code888.tui.session.state.SessionClickDown`（同位 500ms 累加），本层只把
 * 「连击数」映射到手势；词/行边界直接转发本单元已 uses 的
 * `code888.tui.selection.SelWord/SelLine`（tmux 三分类、CJK 与 ASCII 同类、
 * 宽字符列↔字节）；越界自滚由装配层调既有
 * `code888.tui.session.view.sel.SessionViewSelAutoScroll`（grok compute_autoscroll
 * 同形），本层不重写方向/速度阶梯。core `IInputEditor` 无 SelectWordAt/SelectLine，
 * 不臆造；`tui.lex.TuiLexIsIdentChar` 是 ASCII 标识符判据，不用于双击选词。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.port,
  code888.tui.selection,
  code888.tui.editor.view,
  code888.tui.editor.command,
  nextpas.core.text.width,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

type
  { T4.2：一次 mkDown 的手势决策（装配层据此执行，纯层不碰文件态机）。 }
  TEditorGesture = (
    egNone,          { 无需动作（如 mkUp / 非左键非中键） }
    egCaret,         { 单击：落 caret + 起拖选锚（兼容既有 FDragAnchor/FDragging） }
    egWord,           { 双击：SelWord 选词 }
    egLine,           { 三击：SelLine 选行 }
    egExtend,         { Shift+单击：从既有选区锚扩选到目标点 }
    egMiddlePaste,    { 中键：读系统剪贴板 → 按焦点路由粘贴 }
    egAutoScroll      { 拖出内容带：帧驱动自滚（方向/速度由装配层算） }
  );

  { T4.2：中键源通道（纯决策；CONTRACT §76 裁决）。
    读 CLIPBOARD（T4.3 门面），不读 X11 PRIMARY，不实现 OSC52 读。 }
  TEditorMiddleSource = (emsClipboard);

const
  { 连击 ≥4 重新计为单击的阈值（与 core TLineEdit.HandleMouse 三击后
    FClickCount:=0 的栏面语义一致；消息面 SessionClickDown 原语义零改）。 }
  CODE888_TUI_GESTURE_CLICK_RESET = 4;
  { 手势时间窗单源说明：500ms 同位判据在
    code888.tui.session.state.SessionClickDown，本层不复制常量。 }

{ 连击数 + 修饰键 + 按钮 → 手势。AClickCount 由 SessionClickDown 产出；
  ≥4 击按 egCaret 处理（显式裁决，门测覆盖 1/2/3/4）。Shift 优先于多击
  （Shift+双击 = 扩选，不额外选词，与 grok/codex 修饰键优先同形）。
  返回 egNone 时装配层不动作。 }
function EditorGestureDecide(AClickCount: Integer; AShift: Boolean;
  AButton: TMouseButton): TEditorGesture;

{ 双击选词字节范围：直接转发 selection.SelWord（单源、零第二套边界）。
  ACol = 点击点在该行的显示列；返回 [AStartByte, AStartByte+ALenByte)。
  **ALenByte=0 = 点击落在空白/分隔符段（SelWord 既定语义）** → 装配层
  据此把 egWord 降级为 egCaret（双击空白不选中空白段，见 CONTRACT §76 D）。 }
procedure EditorGestureWordRange(const ALine: string; ACol: Integer;
  out AStartByte, ALenByte: Integer);

{ 三击选行字节范围：直接转发 selection.SelLine（整行）。 }
procedure EditorGestureLineRange(const ALine: string;
  out AStartByte, ALenByte: Integer);

{ 双击选词的最终手势：把 WordRange 的零长结果降级为单击（CONTRACT §76 D）。
  装配层只需调这一个函数，不自己判 ALen=0。 }
function EditorGestureWordDecide(const ALine: string; ACol: Integer;
  out AStartByte, ALenByte: Integer): TEditorGesture;

{ Shift 扩选目标：既有选区锚 + 新点 → SelectToByte(AAnchor, ATarget)。
  纯函数只回「是否需要扩选」与规范化的两个端点，执行面在装配层。 }
function EditorGestureExtend(AHasSelection, AAnchorByte, ATargetByte: Integer;
  out AFrom, ATo: Integer): Boolean;

{ 中键决策：按钮 = mbMiddle 且栏/正文均可粘贴 → True；
  ASource 恒 emsClipboard（不碰 PRIMARY / OSC52 读）。 }
function EditorGestureMiddle(AButton: TMouseButton;
  out ASource: TEditorMiddleSource): Boolean;

type
  TEditorMouseBase = class(TEditorCommandBase)
  protected
    function SelAnchorByte: Integer;
    function CaretScreenCol(ACols: Integer): Integer;
  public
    function VisualMove(ADelta: Integer; ASelecting: Boolean): Boolean;
  end;

implementation

function EditorGestureWordDecide(const ALine: string; ACol: Integer;
  out AStartByte, ALenByte: Integer): TEditorGesture;
begin
  EditorGestureWordRange(ALine, ACol, AStartByte, ALenByte);
  if ALenByte <= 0 then
    Exit(egCaret);                    { 空白/分隔符段：退化为单击（CONTRACT 76 D） }
  Result := egWord;
end;


function TEditorMouseBase.VisualMove(ADelta: Integer; ASelecting: Boolean): Boolean;
var
  LCaret, LRow, LSeg, LTargetRow, LTargetSeg, LWant, LCount: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
  LP: PAnsiChar;
  LLen, LSegStart, LSegEnd, LSegW, LRel, LByte, LLineStart, LI: Integer;
  LAnchor: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) or (ADelta = 0) or (not FWrap) then
    Exit;
  LCaret := FEditor.CaretByte;
  if not SegmentOfByte(LCaret, FWrapCols, LRow, LSeg) then
    Exit;
  LWant := FWantCol;
  { 期望列只对「上次垂直移动落点」有效：光标经跳转/查找/直接 MoveTo 挪过
    则旧列作废，按当前屏幕列重锚（否则会带着上一次夹紧后的 0 列乱跳）。 }
  if (LWant < 0) or (FWantCaret <> LCaret) then
    LWant := CaretScreenCol(FWrapCols);
  LTargetRow := LRow;
  LTargetSeg := LSeg;
  if ADelta > 0 then
  begin
    for LI := 1 to ADelta do
      if not StepVisual(LTargetRow, LTargetSeg, FWrapCols) then
      begin
        FWantCol := LWant;
        FWantCaret := LCaret;
        Exit;
      end;
  end
  else
    for LI := 1 to -ADelta do
      if not StepVisualBack(LTargetRow, LTargetSeg, FWrapCols) then
      begin
        FWantCol := LWant;
        FWantCaret := LCaret;
        Exit;
      end;
  if (LTargetRow = LRow) and (LTargetSeg = LSeg) then
    Exit;
  LineView(LTargetRow, LP, LLen);
  LCount := WrapBreaksOf(LTargetRow, FWrapCols, LBreaks, LCols);
  TuiWrapSegment(LBreaks, LCount, LLen, LTargetSeg, LSegStart, LSegEnd);
  LSegW := RowDisplayColP(LP, LLen, LSegEnd) - RowDisplayColP(LP, LLen, LSegStart);
  if LWant > LSegW then
    LWant := LSegW;
  LRel := SegByteAtCol(LP + LSegStart, LSegEnd - LSegStart, LWant,
    LTargetSeg = LCount - 1);
  LLineStart := LineStartByte(LTargetRow);
  LByte := LLineStart + LSegStart + LRel;
  if ASelecting then
  begin
    LAnchor := SelAnchorByte;
    if not SelectToByte(LAnchor, LByte) then
      Exit;
  end
  else
  begin
    FEditor.MoveTo(LByte);
    FCloseArmed := False;
  end;
  FWantCol := LWant;
  FWantCaret := FEditor.CaretByte;
  Result := True;
end;

function TEditorMouseBase.SelAnchorByte: Integer;
var
  LStart, LEnd, LCaret: Integer;
begin
  LCaret := CaretByte;
  if not HasSelection then
    Exit(LCaret);
  FEditor.SelectionSpan(LStart, LEnd);
  if LCaret <= LStart then
    Result := LEnd
  else
    Result := LStart;
end;

function TEditorMouseBase.CaretScreenCol(ACols: Integer): Integer;
var
  LCaret, LRow, LSeg, LLen, LRel: Integer;
  LP: PAnsiChar;
  LBreaks, LCols: TTuiWrapBreaks;
  LCount: Integer;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  LCaret := FEditor.CaretByte;
  if not SegmentOfByte(LCaret, ACols, LRow, LSeg) then
    Exit;
  LineView(LRow, LP, LLen);
  LRel := LCaret - LineStartByte(LRow);
  Result := RowDisplayColP(LP, LLen, LRel);
  if FWrap then
  begin
    LCount := WrapBreaksOf(LRow, ACols, LBreaks, LCols);
    if (LSeg >= 0) and (LSeg < LCount) and (LSeg < System.Length(LCols)) then
      Dec(Result, LCols[LSeg]);
  end;
end;


{ ── T4.2 L2 纯手势判据（零 IO / 零第二套状态机） ── }

function EditorGestureDecide(AClickCount: Integer; AShift: Boolean;
  AButton: TMouseButton): TEditorGesture;
begin
  { 中键优先：中键不受连击/Shift 影响，读 CLIPBOARD 粘贴 }
  if AButton = mbMiddle then
    Exit(egMiddlePaste);
  if AButton <> mbLeft then
    Exit(egNone);
  { Shift 优先于多击：Shift+点击恒扩选（含 Shift+双击/三击） }
  if AShift then
    Exit(egExtend);
  case AClickCount of
    1: Result := egCaret;
    2: Result := egWord;
    3: Result := egLine;
  else
    Result := egCaret;                { ≥4 击 / 0：显式重置为单击 }
  end;
end;

procedure EditorGestureWordRange(const ALine: string; ACol: Integer;
  out AStartByte, ALenByte: Integer);
begin
  SelWord(ALine, ACol, AStartByte, ALenByte);
end;

procedure EditorGestureLineRange(const ALine: string;
  out AStartByte, ALenByte: Integer);
begin
  SelLine(ALine, AStartByte, ALenByte);
end;

function EditorGestureExtend(AHasSelection, AAnchorByte, ATargetByte: Integer;
  out AFrom, ATo: Integer): Boolean;
begin
  AFrom := AAnchorByte;
  ATo := ATargetByte;
  { 无既有选区 → 以点击点为锚的「空扩选」仍走 SelectToByte（其自身
    对同端点有清晰语义），返回 False 让装配层按单击起拖选处理。 }
  Result := AHasSelection <> 0;
  if AFrom > ATo then
  begin
    AFrom := ATargetByte;
    ATo := AAnchorByte;
  end;
end;

function EditorGestureMiddle(AButton: TMouseButton;
  out ASource: TEditorMiddleSource): Boolean;
begin
  ASource := emsClipboard;
  Result := AButton = mbMiddle;
end;

end.
