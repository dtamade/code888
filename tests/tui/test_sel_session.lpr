program test_sel_session;

{ M13 S13b — 会话鼠标选择门测：状态机路由（连击/拖选）+ 复制文本 +
  wrap 映射 + 渲染反色。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  nextpas.core.tui.modifier,
  code888.session,
  code888.protocol,
  code888.tui.theme,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.selection,
  code888.tui.render,
  code888.tui.app,
  code888.tui.app.view,
  code888.tui.link,
  code888.version,
  code888.tui.session,
  code888.tui.session.view.seam,
  code888.tui.session.view.sel;

var
  T: TTestSuite;

function MakeSnap(const AText: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'm1';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkText;
  S.Messages[0].Parts[0].Text := AText;
  Result := S;
end;

function MakeSession(const AText: string): TuiSession;
begin
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Result.SetSnapshot(MakeSnap(AText));
end;

{ 刀 44：mermaid 会话（```mermaid 围栏 → art 行 + affordance 行 + 源码表） }
function MakeMermaidSession: TuiSession;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'mm';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkText;
  S.Messages[0].Parts[0].Text :=
    '```mermaid'#10'graph TD'#10'  A --> B'#10'```';
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Result.SetSnapshot(S);
end;

{ 拖选：down(2,1) → drag(3,2) → up；选区文本跨行（S46 窗顶行 +1） }
procedure TestMouseDrag;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('ab cd'#10'ef gh');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 2, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 2, 1020);
  CheckEqual(' cd'#10'ef g', Sess.SelectionText, 'drag across rows');
  { 释放后选区保留（渲染反色依赖）；再次单击新位置起新选 }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 1, 2000);
  Sess.ApplyMouse(mkUp, mbLeft, 0, 1, 2010);
  CheckEqual('', Sess.SelectionText, 'single click empty selection');
  B.Free;
  Sess.Free;
end;

{ 双击选词（<500ms 同位连击）}
procedure TestDblClickWord;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('ab cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 1, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 1, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 1, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 1, 1110);
  CheckEqual('cd', Sess.SelectionText, 'double click selects word');
  B.Free;
  Sess.Free;
end;

{ 三击选整行 }
procedure TestTripleClickLine;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('ab cd'#10'ef');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 1, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 1, 1110);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1200);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 1, 1210);
  CheckEqual('ab cd', Sess.SelectionText, 'triple click selects line');
  B.Free;
  Sess.Free;
end;

{ t13k：宽字符（CJK）行的连击选区。**旧门测全是纯 ASCII**（'ab cd' /
  'ef'）——字节==列，缺陷完全隐形，所以一直没被发现。

  'ab中文cd' 字节 10 / 显示列 8（a0 b1 中2,3 文4,5 c6 d7）。双击 文（列 4）：
    旧 → 把 SelWord 的字节 [5,8) 当列 ⇒ 列 5..7 ⇒ 复制出 '文cd'、高亮多盖两列
    新 → 列 4..5 ⇒ '文' }
procedure TestWideCharClickSelect;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  C: PCell;
begin
  Th := TuiThemeBuild(ttGrokNight);
  { ① 双击选词：行用**分隔符**把「中」单独隔出来（'ab 中 文 cd'，
    列 a0 b1 ␣2 中3,4 ␣5 文6,7 ␣8 c9 d10），于是「中」自成一个词段——
    一条断言同时锁住两件事：t13k 的字节↔列换算（旧码把字节[3,6) 当列 ⇒
    复制出 '中 ' 带尾空格）与 t13l 的段语义。
    **行里必须让「中」「文」之间也有分隔符**——写成 'ab 中文 cd' 时两者相邻
    同类，本就是一个词段，t13l 语义下双击「中」选出 '中文' 才是对的。
    连续串版本（'ab中文cd' 整行一个词）由 ④ 覆盖。 }
  Sess := MakeSession('ab 中 文 cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 1, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 1, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 1, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 1, 1110);
  CheckEqual('中', Sess.SelectionText,
    'cjk double click selects exactly the segment (was "中 " with a tail space)');
  Sess.Render(B);
  C := B.CellAt(3, 1);
  CheckTrue((C <> nil) and ColorEquals(C^.Bg, Th.Text),
    'wide char first cell highlighted');
  C := B.CellAt(6, 1);
  CheckTrue((C = nil) or (not ColorEquals(C^.Bg, Th.Text)),
    'highlight stops at the glyph, does not bleed into the next segment');
  B.Free;
  Sess.Free;

  { ② 三击选行：'中文ab' 字节 8 / 显示列 6。尾列应是 5，
    旧的 `Length - 1` = 7（字节长当列）。**这条是潜伏缺陷**：多选的列已经
    超出行尾，渲染没东西可画、复制又被行尾钳住，所以可见症状为零——门测按
    「不回归 + 尾列正确」立，不假装它有可见症状。 }
  Sess := MakeSession('中文ab');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 1, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 1, 1110);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1200);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 1, 1210);
  CheckEqual('中文ab', Sess.SelectionText, 'triple click on wide line');
  Sess.Render(B);
  C := B.CellAt(5, 1);
  CheckTrue((C <> nil) and ColorEquals(C^.Bg, Th.Text),
    'last ascii cell of wide line highlighted');
  B.Free;
  Sess.Free;

  { ③ 普通拖选跨宽字符：命中测试本来就走列（MouseToLogical），这条是锁住
    「别把已经对的路径改坏」——与 ①② 的连击路径正好互为对照。 }
  Sess := MakeSession('ab中文cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 5, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 1, 1020);
  CheckEqual('中文', Sess.SelectionText, 'drag across wide chars is column-exact');
  B.Free;
  Sess.Free;

  { ④ t13l：整行无分隔符 ⇒ 整行一个词段。'ab中文cd' 字节 10 / 列 8，
    双击「文」（列 4）⇒ 选区 0..7 ⇒ 复制出整行。旧语义（逐字符）只给 '文'。 }
  Sess := MakeSession('ab中文cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 4, 1, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 4, 1, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 4, 1, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 4, 1, 1110);
  CheckEqual('ab中文cd', Sess.SelectionText,
    'cjk double click takes the whole run (was one char)');
  B.Free;
  Sess.Free;
end;

{ t13m：边缘自滚判据纯函数。锚 grok-build `compute_autoscroll`
  （scrollback/text_selection.rs:40-60）与 `speed_for_distance`（:69-77）。 }
procedure TestAutoScrollPredicate;
var
  LDir, LSpeed: Integer;
begin
  { 边缘带是**绝对 2 行**，不随视口高度缩放（EDGE_THRESHOLD=2 绝对常量） }
  CheckTrue(SessionViewSelAutoScroll(0, 0, 30, LDir, LSpeed), 'row 0 arms');
  CheckEqual(-1, LDir, 'row 0 direction up');
  CheckEqual(1, LSpeed, 'row 0 = distance 2 = slowest');
  CheckTrue(SessionViewSelAutoScroll(1, 0, 30, LDir, LSpeed), 'row 1 arms');
  CheckEqual(-1, LDir, 'row 1 direction up');
  CheckEqual(1, LSpeed, 'row 1 = distance 1 = slowest');
  CheckFalse(SessionViewSelAutoScroll(2, 0, 30, LDir, LSpeed),
    'row 2 is inside the band');
  CheckFalse(SessionViewSelAutoScroll(15, 0, 30, LDir, LSpeed),
    'middle is inside the band');
  CheckFalse(SessionViewSelAutoScroll(27, 0, 30, LDir, LSpeed),
    'row 27 is inside the band');
  CheckTrue(SessionViewSelAutoScroll(28, 0, 30, LDir, LSpeed),
    'row 28 arms down');
  CheckEqual(1, LDir, 'row 28 direction down');
  CheckEqual(1, LSpeed, 'on the outer edge = slowest');
  CheckTrue(SessionViewSelAutoScroll(29, 0, 30, LDir, LSpeed),
    'row 29 arms down');
  CheckEqual(1, LDir, 'row 29 direction down');
  CheckEqual(1, LSpeed, 'row 29 = distance 2 = still slowest');
  { **超调**（指针拖过最后一行进入输入区）仍判底边自滚，且速度沿阶梯爬升——
    这正是阶梯 1/2/3/5 唯一能到高档的路径。第一版误加下界守卫把它挡了。 }
  CheckTrue(SessionViewSelAutoScroll(30, 0, 30, LDir, LSpeed),
    'one row past the content still arms (overshoot)');
  CheckEqual(1, LDir, 'overshoot direction down');
  CheckEqual(2, LSpeed, 'overshoot distance 3 steps the ramp up');
  CheckTrue(SessionViewSelAutoScroll(33, 0, 30, LDir, LSpeed),
    'deeper overshoot arms');
  CheckEqual(3, LSpeed, 'overshoot distance 6 = 3');
  CheckTrue(SessionViewSelAutoScroll(40, 0, 30, LDir, LSpeed),
    'far overshoot arms');
  CheckEqual(5, LSpeed, 'overshoot distance 13 hits the top rung');
  { 行号在内容带**之上**（粘性头/上方 chrome）不自滚——只拒上界 }
  CheckFalse(SessionViewSelAutoScroll(-1, 0, 30, LDir, LSpeed),
    'negative row is outside');
  { 更大视口：带仍是 2 行（不缩放） }
  CheckFalse(SessionViewSelAutoScroll(4, 0, 200, LDir, LSpeed),
    'tall view: row 4 still inside');
  CheckTrue(SessionViewSelAutoScroll(198, 0, 200, LDir, LSpeed),
    'tall view: row 198 arms');
  CheckEqual(1, LDir, 'tall view direction down');
  CheckFalse(SessionViewSelAutoScroll(196, 0, 200, LDir, LSpeed),
    'tall view: row 196 still inside');
  { 退化几何：内容带必须**严格宽于**两倍边缘带，否则两条带相接/相叠。 }
  CheckFalse(SessionViewSelAutoScroll(0, 0, 0, LDir, LSpeed), 'empty band');
  CheckFalse(SessionViewSelAutoScroll(0, 0, 4, LDir, LSpeed),
    'band == 2*edge rows: two bands tile the whole band, no interior');
  { 带 5：顶带 0-1 / 底带 3-4 / 行 2 为内部行——完全正常，装订。
    我第一版误断言「带 5 也不滚」，那会把一个合理配置判死。 }
  CheckTrue(SessionViewSelAutoScroll(0, 0, 5, LDir, LSpeed),
    'band 5 arms (top band 0-1, bottom band 3-4)');
  CheckEqual(-1, LDir, 'band 5 row 0 is the top band');
  CheckFalse(SessionViewSelAutoScroll(2, 0, 5, LDir, LSpeed),
    'band 5 row 2 is the single interior row');
  { 速度阶梯 1/2/3/5 硬上限 5 }
  CheckEqual(1, SessionViewSelAutoSpeed(0), 'speed d0');
  CheckEqual(1, SessionViewSelAutoSpeed(2), 'speed d2');
  CheckEqual(2, SessionViewSelAutoSpeed(3), 'speed d3');
  CheckEqual(2, SessionViewSelAutoSpeed(5), 'speed d5');
  CheckEqual(3, SessionViewSelAutoSpeed(6), 'speed d6');
  CheckEqual(3, SessionViewSelAutoSpeed(10), 'speed d10');
  CheckEqual(5, SessionViewSelAutoSpeed(11), 'speed d11');
  CheckEqual(CODE888_TUI_SEL_AUTOSCROLL_MAX, SessionViewSelAutoSpeed(9999),
    'speed hard-capped');
end;

{ 200 行会话（自滚要有多余内容才滚得动） }
function MakeLongLines(ALines: Integer): string;
var
  I: Integer;
begin
  { 行内容只需互不相同即可（自滚只盯偏移与选区长度）。core 门面的 IntToStr
    只收一个参数，没有 RTL 那个宽度参数，故不补零。 }
  Result := 'line0';
  for I := 1 to ALines - 1 do
    Result := Result + #10 + 'line' + IntToStr(I);
end;

{ t13m 端到端：拖到边缘装订自滚 → 每拍滚一格且**选区头跟到新露出的行**
  → 偏移单调不回弹 → 松手撤销。

  **不回弹**是这块最要紧的不变式，锚 grok-build 为此专门有 PTY 回归
  `drag_autoscroll_no_bounce_pty.rs` 与 `held_pointer_autoscroll_is_monotonic_
  and_clamp_stable`。回弹的成因是 tick 回写方向/速度——本实现的方向只由
  指针移动写（pointerctl FSelAuto 注），门测逐拍盯偏移单调即锁住它。 }
procedure TestDragEdgeAutoScroll;
var
  Sess: TuiSession;
  B: TBuffer;
  R, LTopRow, LBotRow, I: Integer;
  LPrev, LCur: Int64;
  LText0: string;
begin
  Sess := MakeSession(MakeLongLines(200));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 40), TCell(CELL_EMPTY));
  Sess.Render(B);

  { ① 向上探顶边：从中间往 0 走，第一个 armed 的行就是顶边带末行 }
  Sess.ApplyMouse(mkDown, mbLeft, 2, 20, 1000);
  LTopRow := -1;
  for R := 19 downto 0 do
  begin
    Sess.ApplyMouse(mkDrag, mbLeft, 2, R, 1000 + (19 - R) * 5);
    if (LTopRow < 0) and Sess.AutoScrollActive then
      LTopRow := R;
  end;
  CheckTrue(LTopRow >= 0, 'drag up: edge band arms somewhere near the top');
  CheckTrue(LTopRow <= CODE888_TUI_SEL_EDGE_ROWS - 1,
    'top band is the absolute edge width, not a fraction');
  LText0 := Sess.SelectionText;

  { ② 逐拍上滚：偏移**单调不增**（不回弹），选区随视口一起长。

    **基线必须从第一拍之后取**：follow 态下 `View.Offset` 恒为 0、并不是真实
    滚动位（真实位置在 row0，由 `SessionViewRow0` 现算）。第一拍会先把 follow
    接管成裸偏移（≈上界），拿循环前的 0 当基线就会看成「往上跳」——我第一版
    就是这么错的，报出 `offset keeps moving up at tick 1`。 }
  CheckTrue(Sess.TickAutoScroll, 'first tick takes over from follow mode');
  LText0 := Sess.SelectionText;
  LPrev := Sess.State.View.Offset;
  for I := 2 to 7 do
  begin
    CheckTrue(Sess.TickAutoScroll, 'tick ' + IntToStr(I) + ' scrolled');
    LCur := Sess.State.View.Offset;
    CheckTrue(LCur < LPrev, 'offset keeps moving up at tick ' + IntToStr(I));
    LPrev := LCur;
  end;
  CheckTrue(System.Length(Sess.SelectionText) > System.Length(LText0),
    'selection head follows the scroll');

  { ③ 指针回到带内 → 撤销装订，tick 不再滚 }
  Sess.ApplyMouse(mkDrag, mbLeft, 2, 20, 2000);
  CheckFalse(Sess.AutoScrollActive, 'leaving the band disarms');
  LPrev := Sess.State.View.Offset;
  CheckFalse(Sess.TickAutoScroll, 'tick does nothing when disarmed');
  CheckEqual(LPrev, Sess.State.View.Offset, 'offset frozen when disarmed');

  { ④ 向下探底边：armed 的最大行 = 底边带末行 }
  LBotRow := -1;
  for R := 21 to 39 do
  begin
    Sess.ApplyMouse(mkDrag, mbLeft, 2, R, 2000 + (R - 21) * 5);
    if Sess.AutoScrollActive then
      LBotRow := R;
  end;
  CheckTrue(LBotRow > 20, 'drag down: bottom band arms below the middle');
  LPrev := Sess.State.View.Offset;
  Sess.ApplyMouse(mkDrag, mbLeft, 2, LBotRow, 2400);
  if Sess.AutoScrollActive then
  begin
    LCur := Sess.State.View.Offset;
    CheckTrue(Sess.TickAutoScroll, 'bottom band scrolls down');
    CheckTrue(Sess.State.View.Offset > LCur, 'offset moved down');
  end;

  { ⑤ 松手无条件撤销（滑块那条早退路径也要） }
  Sess.ApplyMouse(mkUp, mbLeft, 2, LBotRow, 2500);
  CheckFalse(Sess.AutoScrollActive, 'release disarms');
  CheckFalse(Sess.TickAutoScroll, 'no scroll after release');
  B.Free;
  Sess.Free;
end;

{ t13n：Esc 清选区。

  锚 opencode `util/selection.ts:65-70`——选区激活时 Esc 被选区吞掉
  （`clearSelection()` + `preventDefault()` + `stopPropagation()`），不落到应用层
  的取消/清输入。段位在键路里**所有模态段之下、编辑器段之上**（见 keyroute
  `KeyOp` 注）：残留选区不该把人困在对话框里，但选区是最近、最局部、后果最小的
  对象。

  三家对照：opencode 实现了（且更激进——任何非选区键都清选区，同文件 :77）；
  grok-build 的 scrollback 选区是**持久**的（`keep_text_selection` + 150ms 高亮
  过期，Esc 不清），codex 无自绘选区。所以这是「三选一」而非「三家共识」，
  取 opencode 的原因是它与本仓「Esc 逐层退出」的既有模型最贴合。

  **观测口径（踩过，记下来）**：`SelectedText` 在两种情况下都返回空串——
  ① 选区未激活；② 选区仍激活但行号越界（`LTo >= FModel.LogicalLineCount` 时
  提前 Exit，见 `TPointerCtl.SelectedText`）。所以「复制文本变空」**不能**当
  「选区被清」的证据。我第一版测试先往 composer 里敲了两个字符（想验证「Esc 清谁」），
  那一下把模型重投影了，于是负例里「第一按就清了选区」是假象——真实原因是观测
  退化成了越界空串，把负例的结论带歪了。本版不碰 composer，只测 t13n 的契约本身。

  「Esc 清不掉 composer」是**另一条先前就存在的缺陷**，与本刀无关，已单列为
  下一刀（t13o）。**订正本注释第一版的错误判据**：第一版写的是「`Composer.Input.Text`
  镜像全仓只被赋 `Empty`、从不回填编辑器内容 ⇒ 判据恒为假」。**实测是反的**——
  镜像由 `SessionInputSyncComposer`（`session.input.pas:331`）在**每次被编辑器
  处理的按键之后**经 `FPaste.SyncComposer` 回填，探针实测「敲 abc 之后
  EditorContent='abc' Mirror='abc'」。真缺陷是**单向失同步**：reducer 的
  `etComposer` 分支清掉了镜像、清不掉真编辑器，于是「Esc 后 EditorContent='abc'
  仍在、Mirror 已是 ''」——字留在屏上，而判据已经变假，第二次 Esc 连镜像路径
  都走不到。**教训**：断言某个判据「恒为假」之前，先探针量一次它的实际取值；
  本注释的第一版是纯静态推演（只 grep 了赋值点、没看调用点），推演方向就反了。 }
procedure TestEscClearsSelection;
var
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeSession('alpha beta gamma');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 正文拖出选区（Anchor≠Head，否则 mkUp 的单击逻辑会自己清掉） }
  Sess.ApplyMouse(mkDown, mbLeft, 1, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 8, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 8, 1, 1020);
  CheckTrue(System.Length(Sess.SelectionText) > 0, 'drag created a selection');
  { Esc：模型未被触碰，故「文本变空」此时只可能是选区被清 }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.SelectionText, 'esc clears the selection');
  { 再按一次：选区已无，Esc 不得产生副作用（本刀不碰别的键路） }
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckEqual('', Sess.SelectionText, 'second esc is a no-op');
  B.Free;
  Sess.Free;
end;

{ wrap 段映射：窄视口下第二段列 = 段宽 + 渲染列 }
procedure TestWrapMapping;
var
  Sess: TuiSession;
  B: TBuffer;
  LLine, LCol: Integer;
begin
  Sess := MakeSession('abcdefghij klmnop');   { 17 列 → 窄 buffer wrap 12 → 段2: 'lmnop' }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 12, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { wrap 由 buffer 宽驱动（生产一致）；模型级映射断言 }
  CheckTrue(Sess.Model.ViewRowToLogicalPos(0, 0, 2, LLine, LCol),
    'row0 maps');
  CheckEqual(0, LLine, 'row0 = logical line 0');
  CheckEqual(2, LCol, 'row0 col');
  CheckTrue(Sess.Model.ViewRowToLogicalPos(0, 1, 0, LLine, LCol),
    'row1 maps');
  CheckEqual(0, LLine, 'row1 = logical line 0 (wrap)');
  CheckEqual(12, LCol, 'row1 col = wrap offset + 0');
  { 跨 wrap 段拖选：段2 屏列 0..4 = 逻辑 12..16，屏列 0..3 = 'lmno'（S46 视图行 +1） }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 2, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 2, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 2, 1020);
  CheckEqual('lmno', Sess.SelectionText, 'selection on wrapped segment 2');
  B.Free;
  Sess.Free;
end;

{ 渲染反色：选中列 fg/bg 交换（bg = 原 fg） }
procedure TestRenderInvert;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := MakeSession('ab cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 4, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 4, 1, 1020);
  Sess.Render(B);
  CheckTrue(ColorEquals(B.CellAt(4, 1)^.Bg, Th.Text),
    'selected cell bg = inverted fg');
  CheckTrue(not ColorEquals(B.CellAt(1, 1)^.Bg, Th.Text),
    'unselected cell bg untouched');
  B.Free;
  Sess.Free;
end;

{ 刀 44：mkMoved hover 状态机 + 渲染高亮——进入按钮 → htMermaidButton +
  重渲 + BOLD/UNDERLINED；按钮内移动不重渲；离开 → htNone + 剥修饰；
  普通行恒 None 不重渲；普通行间移动不重渲。 }
procedure TestHoverMermaid;
var
  Sess: TuiSession;
  B: TBuffer;
  LRow: Integer;
  C: PCell;
begin
  Sess := MakeMermaidSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LRow := Sess.Model.BlockAt(0).MermaidAffords[0].Row;
  Inc(LRow); { S46：块内行 → 视口行（窗顶行 +1）；以下全用视口系 }
  { 初始无 hover }
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'no hover initially');
  CheckEqual(-1, Sess.HoverViewRow, 'no hover row initially');
  { 进入按钮首字符（显示列 12）→ 目标 + 重渲 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, kMermaidButtonCol, LRow, 5000),
    'enter button requests redraw');
  CheckEqual(Ord(htMermaidButton), Ord(Sess.HoverTarget), 'hover target mermaid');
  CheckEqual(LRow, Sess.HoverViewRow, 'hover view row');
  CheckEqual(kMermaidButtonCol, Sess.HoverViewCol, 'hover view col');
  { 渲染 → 按钮段 BOLD+UNDERLINED }
  Sess.Render(B);
  C := B.CellAt(kMermaidButtonCol, LRow);
  CheckTrue(C <> nil, 'button cell present');
  CheckTrue(mbBold in C^.Modifier, 'hover button bold');
  CheckTrue(mbUnderlined in C^.Modifier, 'hover button underlined');
  { 按钮内移动（同目标同行）→ 不重渲 }
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, kMermaidButtonCol + 8, LRow, 5010),
    'within button no redraw');
  CheckEqual(Ord(htMermaidButton), Ord(Sess.HoverTarget),
    'within button keeps target');
  { 移出到标签列 → 目标清空 + 重渲；渲染剥掉修饰（renderer 行缓存
    以文本为键，样式变化靠剥/加对称自愈——不剥会滞留旧 bold） }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 3, LRow, 5100),
    'leave button requests redraw');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'label no target');
  Sess.Render(B);
  C := B.CellAt(kMermaidButtonCol, LRow);
  CheckTrue(not (mbBold in C^.Modifier), 'no bold after leave');
  CheckTrue(not (mbUnderlined in C^.Modifier), 'no underline after leave');
  { 普通行（边线行视口 4 列 0——块内 3 + 窗顶行；行 0 是 A 盒顶边框，已属节点 hover
    目标）与普通行间移动 → 恒 None 不重渲 }
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 0, 4, 5200), 'plain row no redraw');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'plain row no target');
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 30, 11, 5300), 'plain move no redraw');
  { 重新进入 → 再次高亮（剥/加对称的往复验证） }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, kMermaidButtonCol, LRow, 5400),
    're-enter requests redraw');
  Sess.Render(B);
  C := B.CellAt(kMermaidButtonCol, LRow);
  CheckTrue(mbBold in C^.Modifier, 're-hover button bold');
  { 刀 45：纵向离开（按钮行 → 下一行普通行）——旧加亮行需经 FHoverBtnRow
    记账剥净（横向离开同行可原地剥；此场景修复前滞留 stale bold） }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, kMermaidButtonCol, LRow + 1, 5500),
    'vertical leave requests redraw');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'vertical leave no target');
  Sess.Render(B);
  C := B.CellAt(kMermaidButtonCol, LRow);
  CheckTrue(not (mbBold in C^.Modifier), 'no bold after vertical leave');
  B.Free;
  Sess.Free;
end;

{ 刀 45：tall 模式（hcTall TopPad=1）鼠标「屏幕绝对坐标 → 视口相对坐标」换算。
  布局：100x50 → TopPad=1，滚动区屏幕行 1..(1+FViewH)——屏幕行 1 = 视口行 0。修复前：屏幕 Y 被当视口 Y → 选区/拖选/hover/模态单击系统性偏
  1 行（刀 44 挂账收口）；滚动条槽位 rect 同步改视口系（原屏幕系自洽、双系
  并存是隐患——改后全管线单约定）。锚 grok `app/mouse.rs`：事件保持屏幕
  坐标、命中处按区域 rect 换算（mouse.row - area.y）；code888 单鼠标区域 →
  入口单点换算等价更集中。 }
procedure TestTallMouseMapping;
var
  Sess: TuiSession;
  B: TBuffer;
  LRow, I: Integer;
  C: PCell;
  LSrc: string;
begin
  { ① 拖选映射：屏幕 (0,2)→(4,3) = 视口 (0,1)→(4,2) = 逻辑行 0 列 0 →
    行 1 列 4（选区 head 包含式——拖满两行；S46 窗顶行 +1） }
  Sess := MakeSession('line0'#10'line1'#10'line2');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 50), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 0, 2, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 4, 3, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 4, 3, 1020);
  CheckEqual('line0'#10'line1', Sess.SelectionText,
    'tall: screen row maps to viewport row (drag)');
  B.Free;
  Sess.Free;

  { ② hover 映射：affordance 按钮视口行 LRow+1 → 屏幕行 LRow+2；渲染高亮落
    buffer 行 = TopPad + 视口行 = LRow+2（S46 窗顶行 +1） }
  Sess := MakeMermaidSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 50), TCell(CELL_EMPTY));
  Sess.Render(B);
  LRow := Sess.Model.BlockAt(0).MermaidAffords[0].Row + 1;
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, kMermaidButtonCol, LRow + 1, 5000),
    'tall: enter button at screen row LRow+2 requests redraw');
  CheckEqual(Ord(htMermaidButton), Ord(Sess.HoverTarget), 'tall hover target');
  CheckEqual(LRow, Sess.HoverViewRow, 'tall hover view row');
  Sess.Render(B);
  C := B.CellAt(kMermaidButtonCol, LRow + 1);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'tall hover bold at screen row');
  CheckTrue((C <> nil) and (mbUnderlined in C^.Modifier),
    'tall hover underline at screen row');
  { 离开：屏幕 LRow+2（视口 LRow+1，普通行）→ 目标清空 + 剥修饰 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 3, LRow + 2, 5100),
    'tall: leave to plain row requests redraw');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'tall plain row no target');
  Sess.Render(B);
  C := B.CellAt(kMermaidButtonCol, LRow + 1);
  CheckTrue((C <> nil) and not (mbBold in C^.Modifier), 'tall no bold after leave');
  B.Free;
  Sess.Free;

  { ③ 滚动条：50 行内容 → 槽位激活；槽位 rect 视口系（Y=0 = 滚动区首行）；
    屏幕行 11（视口 10 = thumb 内）按下 → 拖到屏幕 21 → 离 follow 并滚动 }
  LSrc := '';
  for I := 0 to 49 do
    LSrc := LSrc + 'l' + IntToStr(I) + #10;
  Sess := MakeSession(LSrc);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 50), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Sess.ScrollbarTrack.Height > 0, 'tall: scrollbar active');
  CheckEqual(0, Sess.ScrollbarTrack.Y, 'tall: track rect viewport-relative');
  CheckTrue(Sess.ScrollTrackAt(99, 0), 'tall: track top at viewport row 0');
  CheckTrue(Sess.ScrollTrackAt(99, Sess.ScrollbarTrack.Height - 1),
    'tall: track bottom at last viewport row');
  Sess.ApplyMouse(mkDown, mbLeft, 99, 11, 6000);
  Sess.ApplyMouse(mkDrag, mbLeft, 99, 21, 6010);
  Sess.ApplyMouse(mkUp, mbLeft, 99, 21, 6020);
  CheckEqual(Ord(smFixed), Ord(Sess.State.View.Mode), 'tall: drag leaves follow');
  CheckTrue(Sess.State.View.Offset > 0, 'tall: scrollbar drag scrolls');
  B.Free;
  Sess.Free;
end;

{ 刀 46：模拟 loop.Render 一帧——Render → scan（带 session hover 坐标，
  buffer 绝对）→ 注入 span（事件时链接命中判定用）。 }
procedure SimulateLoopFrame(Sess: TuiSession; B: TBuffer);
var
  L: array of TTuiLinkSpan;
  LN: Integer;
  Th: TTuiTheme;
begin
  Sess.Render(B);
  Th := TuiThemeBuild(ttGrokNight);
  SetLength(L, 64);
  LN := TuiScanLinksHover(B, Th, '', '', Sess.HoverBufferRow,
    Sess.HoverBufferCol, L);
  SetLength(L, LN);
  Sess.SetLinkSpans(L);
end;

{ 刀 46：链接 hover——mkMoved 命中 OSC 8 链接 span → htLink + 重渲；
  渲染期 scan（带 hover 坐标）给命中链接加粗、idle 剥粗自愈（保留下划线）；
  链接内移动不重渲；同行跨链接移动重渲（FHoverLinkIdx 记账）；普通行不重渲。 }
procedure TestLinkHover;
var
  Sess: TuiSession;
  B: TBuffer;
  C: PCell;
begin
  { URL 行视口 1：'see https://example.com/x now'——URL 显示列 4..24（span [4,25)；S46 +1） }
  Sess := MakeSession('see https://example.com/x now'#10'plain line');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  SimulateLoopFrame(Sess, B);
  { 初始无 hover }
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'link: no hover initially');
  { 进入链接（列 6）→ htLink + 重渲 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 6, 1, 5000),
    'link: enter redraws');
  CheckEqual(Ord(htLink), Ord(Sess.HoverTarget), 'link: hover target');
  { 链接内移动（同链接同行不同列）→ 不重渲 }
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 20, 1, 5010),
    'link: within link no redraw');
  { 渲染帧：scan 带 hover 坐标 → 命中链接加粗 }
  SimulateLoopFrame(Sess, B);
  C := B.CellAt(4, 1);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'link: hover bold first char');
  C := B.CellAt(20, 1);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'link: hover bold mid-span');
  { 同行离开链接（列 0 普通文本）→ htNone + 重渲；scan idle 剥粗 + 保留下划线 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 0, 1, 5100),
    'link: leave redraws');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'link: plain col no target');
  SimulateLoopFrame(Sess, B);
  C := B.CellAt(6, 1);
  CheckTrue((C <> nil) and not (mbBold in C^.Modifier), 'link: no bold after leave');
  CheckTrue((C <> nil) and (mbUnderlined in C^.Modifier),
    'link: idle underline kept');
  { 普通行（视口 2）→ 恒 htNone 不重渲 }
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 5, 2, 5200),
    'link: plain row no redraw');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'link: plain row no target');
  B.Free;
  Sess.Free;

  { 同行跨链接移动：'x https://a.co y https://b.co z'——a.co span [2,14)、
    b.co span [17,29)；目标同 htLink、行同 → FHoverLinkIdx 变化才重渲 }
  Sess := MakeSession('x https://a.co y https://b.co z');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  SimulateLoopFrame(Sess, B);
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 5, 2, 6000),
    'link: plain row no redraw (cross session)');
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 5, 1, 6010),
    'link: link-A enter redraws');
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 20, 1, 6020),
    'link: cross-link move redraws');
  CheckEqual(Ord(htLink), Ord(Sess.HoverTarget), 'link: cross-link keeps target');
  B.Free;
  Sess.Free;
end;

{ buffer 行文本定位（ASCII 子串首行；URL 命中行不预设，走 shipped 渲染真值）。 }
function FindRowWithText(const B: TBuffer; const AText: string): Integer;
var
  R, C: Integer;
  Cell: PCell;
  S: string;
begin
  Result := -1;
  for R := 0 to B.Height - 1 do
  begin
    S := '';
    for C := 0 to B.Width - 1 do
    begin
      Cell := B.CellAt(C, R);
      if (Cell <> nil) and (Cell^.Glyph.Len = 1) then
        S := S + Chr(Cell^.Glyph.Bytes[0])
      else
        S := S + ' ';
    end;
    if Pos(AText, S) > 0 then
      Exit(R);
  end;
end;

function MkOneTreeMeta: TSessionMetaArray;
var
  A: TSessionMetaArray;
begin
  SetLength(A, 1);
  A[0] := Default(TSessionMeta);
  A[0].Id := 's0';
  A[0].Title := 't0';
  A[0].MessageCount := 1;
  A[0].WorkspaceKey := 'proj0';
  A[0].Root := '/home/u/proj0';
  A[0].UpdatedAt := '2026-09-24T10:00:00Z';
  Result := A;
end;

{ L1 链接命中基线（有树 200 宽）：span 系 buffer 绝对列（含左树 32 偏移），
  命中须用原始 AX——裸 LCol 比较整体左偏 32 会全灭。树带同行不是链接。 }
procedure TestLinkHoverTreeOffset;
var
  Sess: TuiSession;
  B: TBuffer;
  R: Integer;
begin
  Sess := MakeSession('see https://example.com/x now');
  Sess.SetTreeSessions(MkOneTreeMeta);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  SimulateLoopFrame(Sess, B);
  CheckTrue(Sess.TreeVisible, 'tree-link: wide viewport shows tree');
  R := FindRowWithText(B, 'https://example.com/x');
  CheckTrue(R >= 0, 'tree-link: url row painted');
  { 树带先行：消息 hover 保持 htNone（树走自己的 hover 轨） }
  Sess.ApplyMouse(mkMoved, mbNone, 6, R, 7000);
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'tree-link: tree band no link');
  { 主列左缘 32：URL 文本列 4 → buffer 列 38 命中 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 32 + 6, R, 7010),
    'tree-link: offset link redraws');
  CheckEqual(Ord(htLink), Ord(Sess.HoverTarget), 'tree-link: offset link target');
  B.Free;
  Sess.Free;
end;

{ L1 链接命中基线（无树 wrap 续段）：80 列主列 + 80 个 P 首段，
  短 URL 整串落第二段（buffer 列 0..12）。同屏列首段行无链接——
  LCol 口径在此误命中（LCol=5 ∈ [0,12)），续段 LCol=85 则漏命中。 }
procedure TestLinkHoverWrapSegment;
var
  Sess: TuiSession;
  B: TBuffer;
  R: Integer;
begin
  Sess := MakeSession(StringOfChar('P', 80) + 'https://a.co');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 30), TCell(CELL_EMPTY));
  SimulateLoopFrame(Sess, B);
  R := FindRowWithText(B, 'https://a.co');
  CheckTrue(R > 0, 'wrap-link: url lands on continuation row');
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 5, R - 1, 7100),
    'wrap-link: same screen col on first segment no redraw');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'wrap-link: first segment no link');
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 5, R, 7110),
    'wrap-link: continuation segment redraws');
  CheckEqual(Ord(htLink), Ord(Sess.HoverTarget), 'wrap-link: continuation hit');
  B.Free;
  Sess.Free;
end;

{ 刀 47：mermaid 节点 hover——mkMoved 命中节点盒（整盒 = 命中区）→
  htMermaidNode + 重渲；渲染期全量重写节点 span（命中盒加粗、其余剥粗
  自愈）；节点内移动不重渲；同行跨节点移动重渲（FHoverNodeIdx 记账）；
  离开剥粗 + 往复；普通行/盒外不重渲。 }
procedure TestNodeHover;
var
  Sess: TuiSession;
  B: TBuffer;
  C: PCell;
  LBlk: TScrollbackBlock;
  I, LBC, LBR: Integer;
begin
  { TD：A 盒视口行 1..3 列 0..4、B 盒视口行 6..8（上下排；S46 +1） }
  Sess := MakeMermaidSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'node: no hover initially');
  { 进入 A 盒（标签行列 2）→ htMermaidNode + 重渲 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 2, 2, 5000),
    'node: enter redraws');
  CheckEqual(Ord(htMermaidNode), Ord(Sess.HoverTarget), 'node: hover target');
  { 渲染 → A 盒（顶/标签/底行）加粗、B 盒不加粗 }
  Sess.Render(B);
  C := B.CellAt(2, 2);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'node: A label bold');
  C := B.CellAt(0, 1);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'node: A top row bold');
  C := B.CellAt(2, 6);
  CheckTrue((C <> nil) and not (mbBold in C^.Modifier), 'node: B not bold');
  { 节点内移动（同节点同行不同列）→ 不重渲 }
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 4, 2, 5010),
    'node: within node no redraw');
  { 节点内纵向移动（A 标签行 → A 底行）→ 行变 → 重渲（目标仍 node） }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 1, 3, 5020),
    'node: within node row change redraws');
  CheckEqual(Ord(htMermaidNode), Ord(Sess.HoverTarget),
    'node: row move keeps target');
  { 离开到边线行（视口 5 列 0，盒外）→ htNone + 重渲；渲染剥粗 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 0, 5, 5100),
    'node: leave redraws');
  CheckEqual(Ord(htNone), Ord(Sess.HoverTarget), 'node: outside no target');
  Sess.Render(B);
  C := B.CellAt(2, 2);
  CheckTrue((C <> nil) and not (mbBold in C^.Modifier),
    'node: no bold after leave');
  { 重新进入 → 再加粗（剥/加对称往复） }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 2, 2, 5200),
    'node: re-enter redraws');
  Sess.Render(B);
  C := B.CellAt(2, 2);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'node: re-hover bold');
  B.Free;
  Sess.Free;

  { 同行跨节点（LR：A/B 并排同排）：A → B 移动（目标同/行同/节点变）
    → FHoverNodeIdx 变化才重渲；B 内移动不重渲；跨后 A 剥粗 }
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Sess.SetSnapshot(MakeSnap(
    '```mermaid'#10 +
    'flowchart LR'#10 + '  A --> B'#10 +
    '```'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LBlk := Sess.Model.BlockAt(0);
  LBC := -1;
  LBR := -1;
  for I := 0 to System.Length(LBlk.MermaidNodeHits) - 1 do
    if LBlk.MermaidNodeHits[I].Caption = 'B' then
    begin
      LBC := LBlk.MermaidNodeHits[I].ColFrom;
      LBR := LBlk.MermaidNodeHits[I].Row;
      Break;
    end;
  Inc(LBR); { S46：块内行 → 视口行（窗顶行 +1）；以下全用视口系 }
  CheckTrue(LBC >= 0, 'lr: B span found');
  { 进入 A（列 1，B 同行）→ 重渲 }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, 1, LBR, 6000),
    'lr: enter A redraws');
  CheckFalse(Sess.ApplyMouse(mkMoved, mbNone, 2, LBR, 6010),
    'lr: within A no redraw');
  { 同行跨节点 A → B → 重渲（目标同、行同、节点变） }
  CheckTrue(Sess.ApplyMouse(mkMoved, mbNone, LBC + 1, LBR, 6020),
    'lr: cross-node redraws');
  CheckEqual(Ord(htMermaidNode), Ord(Sess.HoverTarget),
    'lr: cross-node keeps target');
  Sess.Render(B);
  C := B.CellAt(LBC + 1, LBR);
  CheckTrue((C <> nil) and (mbBold in C^.Modifier), 'lr: B bold after cross');
  C := B.CellAt(1, LBR);
  CheckTrue((C <> nil) and not (mbBold in C^.Modifier),
    'lr: A stripped after cross');
  B.Free;
  Sess.Free;
end;

{ 刀 49：中段行拖选导出——选区首行 ≠ 逻辑行 0（无 mermaid，纯文本）。
    回归门：SelText 曾以绝对行号索引相对行数组 → 非 0 基导出恒空。 }
procedure TestMidSessionDragExport;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('alpha'#10'bravo'#10'charlie');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 视口行 2 列 1 → 行 3 列 3（Head 列含端点）：'ravo'#10'char'（S46 +1） }
  Sess.ApplyMouse(mkDown, mbLeft, 1, 2, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 3, 1010);
  CheckEqual('ravo'#10'char', Sess.SelectionText, 'mid-session export');
  Sess.ApplyMouse(mkUp, mbLeft, 3, 3, 1020);
  CheckEqual('ravo'#10'char', Sess.SelectionText, 'export survives release');
  B.Free;
  Sess.Free;
end;

{ 多块会话（每条消息一个块）——滚动后视口首块不再是块 0 的前提。 }
function MakeMultiBlockSession(AMsgs, ALines: Integer): TuiSession;
var
  S: TSessionSnapshot;
  I, J: Integer;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, AMsgs);
  for I := 0 to AMsgs - 1 do
  begin
    S.Messages[I].Id := 'm' + IntToStr(I);
    S.Messages[I].Role := mrAssistant;
    SetLength(S.Messages[I].Parts, 1);
    S.Messages[I].Parts[0].Kind := pkText;
    S.Messages[I].Parts[0].Text := '';
    for J := 0 to ALines - 1 do
      S.Messages[I].Parts[0].Text := S.Messages[I].Parts[0].Text +
        'r' + IntToStr(I) + '_' + IntToStr(J) + #10;
  end;
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Result.SetSnapshot(S);
end;

{ 滚动之后选区高亮仍在位。回归锁：viewport 侧喂给 SelContains 的行号曾从
  0 起算（视口相对），选区写入侧（鼠标命中）用 ScrollbackLogicalBase 从块 0
  起算（全局）——两个基不同，视口首块不是块 0 时（任何滚动之后）渲染侧行号
  比选区持有的少一个固定偏移 ⇒ **高亮整片消失，而剪贴板内容仍然正确**
  （导出走全局基）。既有选区门测全部落在未滚动的单块会话里，掩盖了它。 }
procedure TestScrolledSelectionHighlight;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  C: PCell;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := MakeMultiBlockSession(40, 2);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { 视口推到会话中段——内容 40 块远高过 30 行视口，视口首块此刻必不是块 0，
    这正是回归的前提。走 public 的 ApplyScrollDrag（拖拽映射，立即语义）
    而不是硬编滚轮/滑块几何：硬编几何只会让用例因无关原因变红，而本门测要
    盯的是**渲染侧喂给 SelContains 的行号**。 }
  CheckTrue(Sess.ScrollbarTrack.Height > 0, 'scrollbar active');
  Sess.ApplyScrollDrag(99, Sess.ScrollbarTrack.Height - 1);
  CheckEqual(Ord(smFixed), Ord(Sess.State.View.Mode), 'drag leaves follow');
  CheckTrue(Sess.State.View.Offset > 0, 'scrolled off the top');
  Sess.Render(B);
  { 可见区拖选一行（屏幕行 5 = 视口行 4） }
  Sess.ApplyMouse(mkDown, mbLeft, 1, 5, 6000);
  Sess.ApplyMouse(mkDrag, mbLeft, 6, 5, 6010);
  Sess.ApplyMouse(mkUp, mbLeft, 6, 5, 6020);
  CheckTrue(System.Length(Sess.SelectionText) > 0, 'scrolled selection has text');
  Sess.Render(B);
  C := B.CellAt(3, 5);
  CheckTrue((C <> nil) and ColorEquals(C^.Bg, Th.Text),
    'scrolled selection still highlighted on screen');
  C := B.CellAt(60, 5);
  CheckTrue((C = nil) or (not ColorEquals(C^.Bg, Th.Text)),
    'unselected cell bg untouched after scroll');
  B.Free;
  Sess.Free;
end;

{ 扫 buffer 找含 ASub 的那一行（**不硬编行号**——硬编的行号换一份内容后必然
  指错地方，t13e 已记）。-1 = 没找到。 }
function RowWith(ABuf: TBuffer; const ASub: string): Integer;
var
  I, J: Integer;
  LG, LRow: string;
begin
  Result := -1;
  for I := 0 to ABuf.Height - 1 do
  begin
    LRow := '';
    for J := 0 to ABuf.Width - 1 do
    begin
      LG := CellGlyphAsString(ABuf.CellAt(J, I)^);
      if LG <> ' ' then
        LRow := LRow + LG;
    end;
    if Pos(ASub, LRow) > 0 then
      Exit(I);
  end;
end;

{ mermaid 块 + 其后一条文本消息。折叠 mermaid 块会把 art（多行）换成 1 行
  摘要 ⇒ **其后那一块整体上移**——这正是「块还在、行号平移」的现场。 }
function MakeMermaidThenTextSession: TuiSession;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 2);
  S.Messages[0].Id := 'mm';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkText;
  S.Messages[0].Parts[0].Text :=
    '```mermaid'#10'graph TD'#10'  A --> B'#10'```';
  S.Messages[1].Id := 't1';
  { **assistant 而不是 user**：user 块首行是带 `╭─❯` 的**块头**（chrome 行、
    不可选），探针实测按内容扫到的第一行正是它、拖了没反应；assistant 块首行
    就是正文，扫到的行可以直接拖。 }
  S.Messages[1].Role := mrAssistant;
  SetLength(S.Messages[1].Parts, 1);
  S.Messages[1].Parts[0].Kind := pkText;
  S.Messages[1].Parts[0].Text := 'TAILTEXT-TAILTEXT-TAILTEXT';
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Result.SetSnapshot(S);
end;

{ t13p：选区按**块身份**锚定，内容重排后要么跟着文字走、要么整条清掉。

  改前选区只存**全局逻辑行**。实测：选区指着 'ELTA'（D1-DELTA 的第 4..8 列），
  换一份更长的文档之后，**同一坐标**落到了 'OMEGA8' 的 'A8' 上——选区文本
  变成 'A8'，高亮照画在屏幕上。用户在完全不相干的文字上看到自己的选区高亮，
  复制出来还是那段不相干的文字。块没了（换文档）本该清空而不是重锚到别处。

  两条分支各测一条，都是真路径（Render 走读面 → SyncSelection）：
    ① 块还在、行号平移（折叠 mermaid 块）⇒ 选区**跟着文字走**，文本不变；
    ② 块没了（SetSnapshot 换文档）        ⇒ 整条清空。

  判据用 `SelectionText`（读的是编辑器真值那套路径），不用镜像字段。 }
procedure TestSelectionReanchors;
var
  Sess: TuiSession;
  B: TBuffer;
  Snap: TSessionSnapshot;
  LRow: Integer;
  LBefore: string;
begin
  { ── ① 块还在、行号平移 ── }
  Sess := MakeMermaidThenTextSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LRow := RowWith(B, 'TAILTEXT');
  CheckTrue(LRow >= 0, 'tail text row located');
  Sess.ApplyMouse(mkDown, mbLeft, 1, LRow, 7000);
  Sess.ApplyMouse(mkDrag, mbLeft, 8, LRow, 7010);
  Sess.ApplyMouse(mkUp, mbLeft, 8, LRow, 7020);
  LBefore := Sess.SelectionText;
  CheckTrue(System.Length(LBefore) > 0, 'selection made on the tail block');
  { 折叠 mermaid 块：art 多行 → 1 行摘要，其后那一块整体上移。世代递增
    （SetMermaidFoldKeys → RecomputeTotal → Inc(FGen)）。 }
  Sess.ToggleMermaidFold('graph TD'#10'  A --> B'#10);
  Sess.Render(B);
  CheckTrue(RowWith(B, 'TAILTEXT') < LRow,
    'tail block moved up after the mermaid block folded');
  CheckEqual(LBefore, Sess.SelectionText,
    'selection follows its text across the shift');
  B.Free;
  Sess.Free;

  { ── ② 块没了（换文档）⇒ 整条清空 ── }
  Sess := MakeMermaidThenTextSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  LRow := RowWith(B, 'TAILTEXT');
  Sess.ApplyMouse(mkDown, mbLeft, 1, LRow, 8000);
  Sess.ApplyMouse(mkDrag, mbLeft, 8, LRow, 8010);
  Sess.ApplyMouse(mkUp, mbLeft, 8, LRow, 8020);
  CheckTrue(System.Length(Sess.SelectionText) > 0, 'selection made before the swap');
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 'other';
  Snap.Messages[0].Role := mrAssistant;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := 'OMEGA-OMEGA-OMEGA';
  Sess.SetSnapshot(Snap);
  Sess.Render(B);
  CheckEqual('', Sess.SelectionText,
    'selection dropped when its block is gone');
  B.Free;
  Sess.Free;

  { ── ③ 选区所在块自己被折叠 ⇒ 块内行越出本块，必须整条清掉 ── }
  { 这条钉的是 `ResolveBlockRow` 里「解算出来的行**仍属本块**」那道检查。
    去掉它就只剩全局行数上界：折叠后 art（多行）塌成 1 行摘要，块内行号
    越出本块、落进**后面的块**，解算照样「成功」⇒ 选区被悄悄挪到另一段
    完全无关的文字上——比直接失败更坏。只判上界时这条会红。 }
  Sess := MakeMermaidThenTextSession;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { art 的第 2 行（探针实测 box 的 │A│ 行可选，块头行不可选） }
  LRow := RowWith(B, 'A│');
  CheckTrue(LRow >= 0, 'mermaid art row located');
  Sess.ApplyMouse(mkDown, mbLeft, 1, LRow, 9000);
  Sess.ApplyMouse(mkDrag, mbLeft, 6, LRow, 9010);
  Sess.ApplyMouse(mkUp, mbLeft, 6, LRow, 9020);
  CheckTrue(System.Length(Sess.SelectionText) > 0, 'selection made inside the art');
  Sess.ToggleMermaidFold('graph TD'#10'  A --> B'#10);
  Sess.Render(B);
  CheckEqual('', Sess.SelectionText,
    'selection dropped when its own block collapsed');
  B.Free;
  Sess.Free;
end;

begin
  T := TTestSuite.Create('tui sel session (M13 S13b)');
  T.Test('mouse drag select', @TestMouseDrag);
  T.Test('dbl click word', @TestDblClickWord);
  T.Test('triple click line', @TestTripleClickLine);
  T.Test('wide char click select (t13k)', @TestWideCharClickSelect);
  T.Test('autoscroll predicate (t13m)', @TestAutoScrollPredicate);
  T.Test('drag edge autoscroll (t13m)', @TestDragEdgeAutoScroll);
  T.Test('esc clears selection (t13n)', @TestEscClearsSelection);
  T.Test('wrap segment mapping', @TestWrapMapping);
  T.Test('render inverted runs', @TestRenderInvert);
  T.Test('mermaid hover state + highlight (k44)', @TestHoverMermaid);
  T.Test('tall-mode mouse view mapping (k45)', @TestTallMouseMapping);
  T.Test('link hover state + scan highlight (k46)', @TestLinkHover);
  T.Test('link hover tree offset (L1)', @TestLinkHoverTreeOffset);
  T.Test('link hover wrap segment (L1)', @TestLinkHoverWrapSegment);
  T.Test('mermaid node hover + highlight (k47)', @TestNodeHover);
  T.Test('mid-session drag export (k49)', @TestMidSessionDragExport);
  T.Test('scrolled selection highlight (t13e)', @TestScrolledSelectionHighlight);
  T.Test('selection re-anchors on content change (t13p)', @TestSelectionReanchors);

  if not T.Run then
    Halt(1);
end.
