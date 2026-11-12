program test_layout;

{**
 * M13 S9 — 布局引擎门测：
 *  1) 档位矩阵（LAYOUT.md §2.3 五例）
 *  2) 右栏容纳判定边界（TuiTrySide）
 *  3) 全尺寸扫描属性测试（W∈[20,300]×H∈[5,60]）：
 *     不重叠、纵向 Sum=全屏、宽度不越界
 *  4) 左树容纳判定（TuiTryTree）
 *  5) 三列列预算单源（TuiColumnBudget，导航优先于装饰，LAYOUT §4.6）
 *  6) 含树装配（TuiLayoutTree）
 *  7) 含树全尺寸扫描：右栏只缩不涨 + 各列拼满整宽 + 装配 == 预算
 *  8) 工作台动态高度（S19）
 *  9) 预算装配 pin（净宽单源）：无树分支消费预算 + 五档 pin（127/130/141/152/161） + PanelsVisible 语义
 *  双向引用（本文件不重复建门）：面板栈内容 → test_session TestSidePanels；
 *  短合并行拼装 → test_session t13x 两例；折叠阈值 → TestFoldRender + viewport 单元；
 *  开关切换 → test_app PanelsVisible 三例。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.text.conv,
  nextpas.core.tui.widget.file_tree,
  code888.tui.filepane,
  code888.tui.layout,
  code888.tui.scrollback.layout;

var
  T: TTestSuite;

{ 两 rect 不相交 }
function Disjoint(const A, B: TRect): Boolean;
begin
  Result := (A.Width = 0) or (B.Width = 0) or (A.Height = 0) or (B.Height = 0)
    or (A.Bottom <= B.Top) or (B.Bottom <= A.Top);
end;

{ 档位矩阵（LAYOUT.md §2.3） }
procedure TestMatrix;
var
  L: TTuiLayout;
begin
  L := TuiLayout(70, 20, False);
  CheckTrue(L.Breakpoint = bpNarrow, '70 -> narrow');
  CheckTrue(L.HeightClass = hcNormal, '20 -> normal');
  CheckEqual(0, L.PadL, 'narrow no pad');
  CheckEqual(0, L.Hint.Height, 'narrow no hint');
  CheckEqual(0, L.Side.Width, 'narrow no side');

  L := TuiLayout(50, 10, False);
  CheckTrue(L.HeightClass = hcShort, '10 -> short');
  CheckEqual(0, L.Status.Height, 'short no status');
  CheckEqual(0, L.Hint.Height, 'short no hint');
  CheckEqual(1, L.Composer.Height, 'short merged composer row');
  CheckTrue(L.Composer.Top = 9, 'merged row at bottom');

  L := TuiLayout(120, 24, False);
  CheckTrue(L.Breakpoint = bpNormal, '120 no side wanted -> normal');
  CheckEqual(1, L.Hint.Height, 'normal hint');

  L := TuiLayout(200, 40, True);
  CheckTrue(L.Breakpoint = bpWide, '200 -> wide');
  CheckTrue(L.HeightClass = hcNormal, '40 -> normal height (tall needs 48)');
  CheckEqual(0, L.TopPad, 'no top pad at 40 rows');
  CheckEqual(44, L.Side.Width, 'side width = min(200 div 3, 44)');
  CheckEqual(200 - 1 - 44, L.Scrollback.Width, 'main = W - gap - side');
  CheckEqual(2, L.PadL, 'wide pad');
  CheckTrue(L.Side.Bottom <= L.Status.Top, 'side ends above status');
  CheckEqual(L.Scrollback.Top, L.Side.Top, 'side aligned with scrollback top');

  L := TuiLayout(200, 60, True);
  CheckTrue(L.HeightClass = hcTall, '60 -> tall');
  CheckEqual(1, L.TopPad, 'tall top pad');

  L := TuiLayout(90, 10, True);
  CheckTrue(L.Breakpoint = bpNormal, '90 -> normal (side not fit)');
  CheckTrue(L.HeightClass = hcShort, '10 -> short');
  CheckEqual(0, L.Side.Width, 'no side on narrow main');
  CheckEqual(1, L.Composer.Height, 'bottom single row');
end;

{ TuiTrySide 边界：净宽单源公式（sideW=min(W div 3,44) ≥ 24 且 W-1-sideW-2*Pad ≥ 80） }
procedure TestTrySide;
var
  W: Integer;
begin
  CheckTrue(not TuiTrySide(70), '70 narrow');
  CheckTrue(not TuiTrySide(79), '79 narrow');
  CheckTrue(not TuiTrySide(80), '80: sideW=26 but content=49 < 80');
  CheckTrue(not TuiTrySide(105), '105: content=64 < 80');
  CheckTrue(not TuiTrySide(120), '120: content=75 < 80');
  CheckTrue(not TuiTrySide(121), '121: content=76 < 80 (net gate)');
  CheckTrue(not TuiTrySide(126), '126: content=79 < 80');
  CheckTrue(TuiTrySide(127), '127: content=80 fits');
  CheckTrue(TuiTrySide(130), '130 fits');
  CheckTrue(TuiTrySide(200), '200 fits');
  for W := 127 to 300 do
    if not TuiTrySide(W) then
      CheckTrue(False, 'side fits at ' + IntToStr(W));
  CheckTrue(TuiTrySide(300), '300 fits');
end;

{ 全尺寸扫描：不重叠、纵向和=全屏、宽不越界、容器内布局 }
procedure TestScan;
var
  W, H: Integer;
  L: TTuiLayout;
  LSum: Integer;
begin
  for W := 20 to 300 do
    for H := 5 to 60 do
    begin
      L := TuiLayout(W, H, True);
      CheckTrue(Disjoint(L.Scrollback, L.Hint), 'sb/hint');
      CheckTrue(Disjoint(L.Scrollback, L.Status), 'sb/status');
      CheckTrue(Disjoint(L.Scrollback, L.Composer), 'sb/composer');
      CheckTrue(Disjoint(L.Scrollback, L.Workbench), 'sb/workbench');
      if L.Side.Width > 0 then
        CheckTrue(L.Scrollback.Right <= L.Side.X, 'sb left of side');
      CheckTrue(Disjoint(L.Hint, L.Status), 'hint/status');
      CheckTrue(Disjoint(L.Hint, L.Composer), 'hint/composer');
      CheckTrue(Disjoint(L.Hint, L.Workbench), 'hint/workbench');
      CheckTrue(Disjoint(L.Status, L.Composer), 'status/composer');
      CheckTrue(Disjoint(L.Status, L.Side), 'status/side');
      CheckTrue(Disjoint(L.Composer, L.Side), 'composer/side');
      CheckTrue(Disjoint(L.Hint, L.Side), 'hint/side');
      CheckTrue(Disjoint(L.Workbench, L.Side), 'workbench/side');
      CheckTrue(Disjoint(L.Subview, L.Side), 'subview/side');
      if L.Workbench.Height > 0 then
      begin
        { 容器模式：外框贴底，内部（自上而下）= 顶边 + 输入区 + 状态行 +
          切换条 + 子视图区 + 底边（S20） }
        CheckTrue(L.Workbench.Bottom = H, 'workbench at bottom');
        CheckTrue(L.Composer.Top = L.Workbench.Top + 1, 'input below top frame');
        CheckTrue(L.Composer.Bottom <= L.Status.Top, 'input above status');
        CheckTrue(L.Status.Bottom <= L.Subview.Top, 'status above tabbar');
        CheckTrue(L.Subview.Top = L.Status.Bottom + 1, 'tabbar row between');
        CheckTrue(L.Subview.Bottom = H - 1, 'subview above bottom frame');
        CheckTrue(L.Workbench.Height >= 6, 'workbench min 6 rows');
        LSum := L.TopPad + L.Scrollback.Height + L.Hint.Height +
          L.Workbench.Height;
      end
      else
        LSum := L.TopPad + L.Scrollback.Height + L.Status.Height +
          L.Composer.Height;
      CheckTrue(LSum = H, 'vertical sum at ' + IntToStr(W) + 'x' + IntToStr(H));
      CheckTrue(L.Scrollback.Width <= W, 'sb width at ' + IntToStr(W) + 'x' + IntToStr(H));
      CheckTrue(L.Composer.Width <= W, 'composer width at ' + IntToStr(W) + 'x' + IntToStr(H));
      CheckTrue(Disjoint(L.Scrollback, L.Subview), 'sb/subview');
      CheckTrue(Disjoint(L.Hint, L.Subview), 'hint/subview');
      if L.Workbench.Height > 0 then
        CheckTrue(L.Workbench.Bottom = H, 'workbench at bottom')
      else
        CheckTrue(L.Composer.Bottom = H, 'composer at bottom');
      if L.Side.Width > 0 then
      begin
        if W div 3 < 44 then
          CheckTrue(L.Side.Width = W div 3, 'side width = W div 3')
        else
          CheckTrue(L.Side.Width = 44, 'side width capped at 44');
        CheckTrue(L.Scrollback.Width = W - 1 - L.Side.Width, 'main width rule');
      end;
    end;
end;

{ WORKBENCH 动态高（S19+S20）：输入行数 → 容器高（含切换条+子视图区），上界 clamp }
procedure TestWorkbenchHeight;
var
  L, L2: TTuiLayout;
begin
  L := TuiLayout(120, 24, False, 1);
  CheckEqual(8, L.Workbench.Height, 'wb 8 rows at 1 input line');
  CheckEqual(1, L.Composer.Height, 'input 1 line');
  CheckEqual(15, L.Scrollback.Height, 'sb loses container rows');
  CheckEqual(1, L.Status.Height, 'status row');
  CheckEqual(3, L.Subview.Height, 'subview area 3 rows at 24');
  L := TuiLayout(120, 24, False, 3);
  CheckEqual(3, L.Composer.Height, 'input 3 lines');
  CheckEqual(1, L.Subview.Height, 'subview shrinks to 1');
  CheckEqual(8, L.Workbench.Height, 'wb stays bounded');
  L := TuiLayout(120, 24, False, 99);
  CheckTrue(L.Workbench.Height <= 12, 'wb capped at kWorkbenchMaxH');
  L := TuiLayout(120, 30, False, 9);
  CheckEqual(5, L.Composer.Height, 'input capped by H div 3 rule');
  CheckEqual(1, L.Subview.Height, 'subview min 1 row');
  L := TuiLayout(120, 60, False, 1);
  CheckTrue(L.Subview.Height >= 3, 'tall screen gives subview room');
  { narrow / short：降级无边框，Workbench 空 }
  L := TuiLayout(50, 10, False, 3);
  CheckEqual(0, L.Workbench.Height, 'short no workbench');
  L := TuiLayout(70, 24, False, 3);
  CheckEqual(0, L.Workbench.Height, 'narrow no workbench');
  CheckEqual(1, L.Composer.Height, 'narrow single input row');
  { R-B28：composer 态（无子视图）不预留子视图区——WORKBENCH §1「0..M 行」 }
  L := TuiLayout(120, 24, False, 1, False);
  CheckEqual(5, L.Workbench.Height, 'composer wb 5 rows at 24');
  CheckEqual(0, L.Subview.Height, 'composer subview 0 rows');
  CheckEqual(18, L.Scrollback.Height, 'composer scrollback gains subview rows');
  CheckEqual(L.Workbench.Bottom - 1, L.Subview.Top,
    'empty subview tail at bottom border');
  L := TuiLayout(120, 24, False, 3, False);
  CheckEqual(7, L.Workbench.Height, 'composer 3 input lines -> 7 rows');
  CheckEqual(3, L.Composer.Height, '3 input lines kept');
  { R-B33：权限操作台 docked 在 workbench 上方，占布局高度 }
  L := TuiLayout(120, 40, False, 1, False, 8);
  CheckEqual(8, L.Confirm.Height, 'confirm console 8 rows');
  CheckEqual(L.Workbench.Y - 8, L.Confirm.Y, 'confirm sits above workbench');
  CheckEqual(L.Workbench.Y, L.Confirm.Bottom, 'confirm touches workbench');
  CheckEqual(L.Confirm.Y - 1, L.Hint.Y, 'hint above confirm');
  L2 := TuiLayout(120, 40, False, 1, False, 0);
  CheckEqual(0, L2.Confirm.Height, 'no confirm -> empty rect');
  CheckEqual(L2.Scrollback.Height, L.Scrollback.Height + 8,
    'confirm shrinks scrollback');
end;

{ 左树容纳判定：wide 专属，窄屏/普通宽隐藏；三列挤压由 TuiLayoutTree 再守 }
procedure TestTryTree;
begin
  CheckTrue(not TuiTryTree(70), '70 narrow no tree');
  CheckTrue(not TuiTryTree(120), '120 normal no tree');
  CheckTrue(not TuiTryTree(126), '126 still no tree');
  CheckTrue(TuiTryTree(127), '127 wide tree alone fits');
  CheckTrue(TuiTryTree(200), '200 tree fits');
  CheckTrue(not TuiTryTree(79), '79 narrow');
end;

{ 三列列预算单源（导航优先于装饰）：树先占 32，右栏只从剩余里取且只缩不涨，
  给不出 kSideMinW 就整块不给。design4 定稿宽 152 正是被旧规则挤掉树的那一档。 }
procedure TestColumnBudget;
var
  Bd: TColumnBudget;
begin
  Bd := TuiColumnBudget(100, True, True);
  CheckEqual(0, Bd.TreeW, 'narrow: no tree');
  CheckEqual(0, Bd.SideW, 'narrow: no rail');
  CheckEqual(100, Bd.MainW, 'narrow: main takes all');

  { design4 定稿宽 152：旧规则右栏先拿 44，树被挤掉（实测 sb=107 左 108 列
    全空）；新规则右栏让到 35，树与主列都在场。 }
  Bd := TuiColumnBudget(152, True, True);
  CheckEqual(32, Bd.TreeW, '152: tree wins');
  CheckEqual(35, Bd.SideW, '152: rail yields 44 -> 35');
  CheckEqual(84, Bd.MainW, '152: main 84 (content 80)');
  CheckEqual(32 + 84 + 1 + 35, 152, '152: columns tile the width exactly');

  Bd := TuiColumnBudget(152, True, False);
  CheckEqual(0, Bd.TreeW, '152 no tree: none');
  CheckEqual(44, Bd.SideW, '152 no tree: rail keeps full width');
  CheckEqual(107, Bd.MainW, '152 no tree: main 107');

  Bd := TuiColumnBudget(130, True, True);
  CheckEqual(32, Bd.TreeW, '130: tree kept');
  CheckEqual(0, Bd.SideW, '130: rail cannot reach min -> dropped');

  Bd := TuiColumnBudget(200, True, True);
  CheckEqual(32, Bd.TreeW, '200: tree');
  CheckEqual(44, Bd.SideW, '200: rail capped at 44');
  CheckEqual(123, Bd.MainW, '200: main 123');

  { 右栏只缩不涨：任何宽度下都不超过单列规则给的宽度 }
  CheckEqual(44, TuiSideRailW(152), 'rail target = min(W div 3, 44)');
  CheckEqual(33, TuiSideRailW(100), 'rail target at 100 = 33');
  Bd := TuiColumnBudget(160, True, True);
  CheckTrue(Bd.SideW <= TuiSideRailW(160), 'budget never widens the rail');
end;

{ 左树装配：占主列左 32 列，主列区右移收窄；右栏在三列同开时可让宽（见
  TuiColumnBudget）；不足时 Tree 恒空不挤压。 }
procedure TestLayoutTree;
var
  L, B: TTuiLayout;
begin
  L := TuiLayoutTree(70, 24, False, True);
  CheckEqual(0, L.Tree.Width, 'narrow no tree');
  L := TuiLayoutTree(120, 24, False, True);
  CheckEqual(0, L.Tree.Width, 'normal no tree');
  CheckTrue(L.Breakpoint = bpNormal, '120 stays normal');

  L := TuiLayoutTree(200, 24, False, False);
  CheckEqual(0, L.Tree.Width, 'not wanted -> empty');
  B := TuiLayout(200, 24, False);
  CheckEqual(B.Scrollback.Width, L.Scrollback.Width, 'fallback equals base');

  L := TuiLayoutTree(200, 24, False, True);
  CheckEqual(32, L.Tree.Width, 'tree 32 cols');
  CheckEqual(200 - 32, L.Scrollback.Width, 'main shrinks by 32');
  CheckEqual(32, L.Scrollback.X, 'scrollback shifts right');
  CheckEqual(0, L.Tree.X, 'tree at left');
  CheckEqual(L.Scrollback.Top, L.Tree.Top, 'tree aligned with scrollback top');
  CheckEqual(L.Scrollback.Height, L.Tree.Height, 'tree same height as scrollback');
  CheckEqual(32, L.Composer.X, 'composer shifts right');
  CheckEqual(L.Scrollback.Width, L.Composer.Width, 'composer same width as scrollback');

  { 三列同开：宽裕时右栏不受影响，主列扣 32 后仍 ≥ 80 }
  L := TuiLayoutTree(200, 24, True, True);
  B := TuiLayout(200, 24, True);
  CheckEqual(32, L.Tree.Width, 'triple fits at 200');
  CheckEqual(B.Side.Width, L.Side.Width, 'side untouched');
  CheckEqual(B.Side.X, L.Side.X, 'side X untouched');
  CheckEqual(B.Scrollback.Width - 32, L.Scrollback.Width, 'scrollback carves 32');
  CheckTrue(L.Scrollback.Right <= L.Side.X, 'scrollback left of side');
  CheckTrue(L.Tree.Right <= L.Scrollback.X, 'tree left of scrollback');

  { 三列互挤：130 放不下「右栏 43 + 树 32」，列预算让装饰让位——树保留、
    右栏整块不给（主列反而比单列时宽 9）。此前是树被挤掉、右栏满宽。 }
  L := TuiLayoutTree(130, 24, True, True);
  CheckEqual(32, L.Tree.Width, 'tree wins over rail at 130');
  CheckEqual(0, L.Side.Width, 'rail dropped when it cannot coexist');
  CheckEqual(130 - 32, L.Scrollback.Width, 'main takes all but the tree');
  L := TuiLayoutTree(130, 24, True, False);
  B := TuiLayout(130, 24, True);
  CheckEqual(0, L.Tree.Width, 'tree off -> rail only');
  CheckEqual(B.Side.Width, L.Side.Width, 'tree off leaves rail untouched');
  CheckEqual(B.Scrollback.Width, L.Scrollback.Width, 'tree off main equals base');

  { 同宽单树可放：130 关右栏即放得下 }
  L := TuiLayoutTree(130, 24, False, True);
  CheckEqual(32, L.Tree.Width, 'single tree fits at 130 without side');
end;

{ 含树全尺寸扫描：纵向和=全屏、横向不越界、左右栏互不抢占 }
procedure TestTreeScan;
var
  W, H: Integer;
  L, B: TTuiLayout;
  LSum: Integer;
begin
  for W := 20 to 300 do
    for H := 5 to 60 do
    begin
      L := TuiLayoutTree(W, H, True, True);
      B := TuiLayout(W, H, True);
      if L.Tree.Width > 0 then
      begin
        CheckTrue(L.Breakpoint = bpWide, 'tree only when wide');
        CheckEqual(32, L.Tree.Width, 'tree fixed 32');
        CheckEqual(0, L.Tree.X, 'tree at left');
        CheckTrue(L.Side.Width <= B.Side.Width, 'rail only shrinks, never grows');
        if L.Side.Width > 0 then
        begin
          CheckEqual(W, L.Scrollback.Width + 32 + 1 + L.Side.Width,
            'main + tree + gap + rail = full width');
          CheckEqual(L.Scrollback.Right + 1, L.Side.X, 'rail hugs the main column');
        end
        else
          CheckEqual(W, L.Scrollback.Width + 32, 'main + tree = full width');
        CheckTrue(L.Tree.Right <= L.Scrollback.X, 'tree left of scrollback');
        if L.Side.Width > 0 then
          CheckTrue(L.Scrollback.Right <= L.Side.X, 'scrollback left of side');
        CheckEqual(L.Scrollback.Top, L.Tree.Top, 'tree top aligned');
        CheckEqual(L.Scrollback.Height, L.Tree.Height, 'tree height aligned');
        CheckTrue(L.Scrollback.Width >= 80, 'main after carve >= 80');
        { 装配必须等于列预算单源（决策面与装配面不各算一遍） }
        CheckEqual(TuiColumnBudget(W, True, True).SideW, L.Side.Width,
          'assembly consumes the column budget');
      end
      else
      begin
        CheckEqual(B.Scrollback.Width, L.Scrollback.Width, 'hidden equals base sb');
        CheckEqual(B.Side.Width, L.Side.Width, 'hidden side equals base');
      end;
      if L.Workbench.Height > 0 then
        LSum := L.TopPad + L.Scrollback.Height + L.Hint.Height + L.Workbench.Height
      else
        LSum := L.TopPad + L.Scrollback.Height + L.Status.Height + L.Composer.Height;
      CheckTrue(LSum = H, 'tree vertical sum at ' + IntToStr(W) + 'x' + IntToStr(H));
      CheckTrue(L.Tree.Width + L.Scrollback.Width +
        L.Side.Width + 1 <= W + 1, 'tree horizontal fit');
      if L.Side.Width > 0 then
        CheckTrue(L.Tree.Width + L.Scrollback.Width + 1 + L.Side.Width = W,
          'triple widths sum at ' + IntToStr(W) + 'x' + IntToStr(H));
    end;
end;

{ T12 O1 产品化：代表尺寸不变量（全尺寸扫描的快速代表锁；至少 6 代表
  尺寸 + 断点/高度类边界；断言走 TuiLayout/TuiLayoutTree 公开接口）。 }
procedure TestRepresentativeInvariants;
var
  LSum: Integer;

  procedure CheckOne(W, H: Integer);
  var
    L, T: TTuiLayout;
  begin
    L := TuiLayout(W, H, True);
    T := TuiLayoutTree(W, H, True, True);
    { 互不重叠 }
    CheckTrue(Disjoint(L.Scrollback, L.Hint), 'sb/hint at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Scrollback, L.Status), 'sb/status at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Scrollback, L.Composer), 'sb/composer at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Scrollback, L.Workbench), 'sb/wb at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Scrollback, L.Subview), 'sb/subview at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Hint, L.Status), 'hint/status at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Hint, L.Composer), 'hint/composer at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(Disjoint(L.Status, L.Composer), 'status/composer at ' + IntToStr(W) + 'x' + IntToStr(H));
    { 纵向和 = 全高 + 底贴屏幕底 }
    if L.Workbench.Height > 0 then
    begin
      LSum := L.TopPad + L.Scrollback.Height + L.Hint.Height + L.Workbench.Height;
      CheckTrue(L.Workbench.Bottom = H, 'wb at bottom ' + IntToStr(W) + 'x' + IntToStr(H));
    end
    else
    begin
      LSum := L.TopPad + L.Scrollback.Height + L.Status.Height + L.Composer.Height;
      CheckTrue(L.Composer.Bottom = H, 'composer at bottom ' + IntToStr(W) + 'x' + IntToStr(H));
    end;
    CheckTrue(LSum = H, 'vertical sum at ' + IntToStr(W) + 'x' + IntToStr(H));
    { 横向不越界 }
    CheckTrue(L.Scrollback.Width <= W, 'sb width at ' + IntToStr(W) + 'x' + IntToStr(H));
    CheckTrue(L.Composer.Width <= W, 'composer width at ' + IntToStr(W) + 'x' + IntToStr(H));
    { 左树：无或固定 32 列；有则左贴且与主列不抢占 }
    CheckTrue((T.Tree.Width = 0) or (T.Tree.Width = 32), 'tree 0-or-32 at ' + IntToStr(W) + 'x' + IntToStr(H));
    if T.Tree.Width > 0 then
    begin
      CheckEqual(0, T.Tree.X, 'tree at left ' + IntToStr(W) + 'x' + IntToStr(H));
      CheckTrue(T.Tree.Right <= T.Scrollback.X, 'tree left of sb ' + IntToStr(W) + 'x' + IntToStr(H));
      if T.Workbench.Height > 0 then
        LSum := T.TopPad + T.Scrollback.Height + T.Hint.Height + T.Workbench.Height
      else
        LSum := T.TopPad + T.Scrollback.Height + T.Status.Height + T.Composer.Height;
      CheckTrue(LSum = H, 'tree vertical sum at ' + IntToStr(W) + 'x' + IntToStr(H));
    end;
  end;

var
  L: TTuiLayout;
begin
  { 6 代表尺寸：极窄短 / 窄屏 / 经典 80x24 / 普通宽 / 三列挤压 / 宽屏 / 高屏 }
  CheckOne(20, 5);
  CheckOne(70, 24);
  CheckOne(80, 24);
  CheckOne(120, 24);
  CheckOne(152, 24);
  CheckOne(200, 40);
  CheckOne(200, 60);
  { 边界：最大角 / 宽阈 / 高阈 / 窄阈 / 短并行 }
  CheckOne(300, 60);
  CheckOne(127, 24);
  CheckOne(120, 48);
  CheckOne(80, 16);
  CheckOne(90, 10);
  { 断点/高度类边界定格 }
  L := TuiLayout(80, 16, True);
  CheckTrue(L.Breakpoint = bpNormal, '80 -> normal (not narrow)');
  CheckTrue(L.HeightClass = hcNormal, '16 -> normal (not short)');
  L := TuiLayout(127, 24, True);
  CheckTrue(L.Breakpoint = bpWide, '127 -> wide threshold');
  L := TuiLayout(120, 48, False);
  CheckTrue(L.HeightClass = hcTall, '48 -> tall threshold');
end;

{ 净宽单源回归门：无树分支消费预算 + 五档 pin + PanelsVisible 语义。
  阈值 127（净宽单源；121-126 无右栏，见 LAYOUT §2.1）。
  面板栈内容规则（顺序/空隐藏）见 test_session TestSidePanels 双向引用；
  短合并行行内拼装见 test_session t13x 两例；折叠阈值见 TestFoldRender + viewport 单元。 }
procedure TestBudgetAssemblyPin;
var
  W: Integer;
  L: TTuiLayout;
  Bd: TColumnBudget;
begin
  for W := 20 to 300 do
  begin
    Bd := TuiColumnBudget(W, True, False);
    L := TuiLayoutTree(W, 24, True, False);
    CheckEqual(Bd.SideW, L.Side.Width, 'treeless assembly consumes budget at ' + IntToStr(W));
  end;
  L := TuiLayoutTree(121, 24, True, True);
  CheckEqual(0, L.Tree.Width, '121 below net gate: no tree');
  CheckEqual(0, L.Side.Width, '121 below net gate: no side');
  CheckEqual(121, L.Scrollback.Width, '121 single column takes all');
  L := TuiLayoutTree(127, 24, True, True);
  CheckEqual(32, L.Tree.Width, '127 tree');
  CheckEqual(0, L.Side.Width, '127 side dropped');
  CheckEqual(95, L.Scrollback.Width, '127 main 95');
  L := TuiLayoutTree(130, 24, True, True);
  CheckEqual(32, L.Tree.Width, '130 tree');
  CheckEqual(0, L.Side.Width, '130 side dropped');
  CheckEqual(98, L.Scrollback.Width, '130 main 98');
  L := TuiLayoutTree(141, 24, True, True);
  CheckEqual(32, L.Tree.Width, '141 tree');
  CheckEqual(24, L.Side.Width, '141 side 24');
  CheckEqual(84, L.Scrollback.Width, '141 main 84');
  L := TuiLayoutTree(152, 24, True, True);
  CheckEqual(32, L.Tree.Width, '152 tree');
  CheckEqual(35, L.Side.Width, '152 side 35');
  CheckEqual(84, L.Scrollback.Width, '152 main 84');
  L := TuiLayoutTree(161, 24, True, True);
  CheckEqual(32, L.Tree.Width, '161 tree');
  CheckEqual(44, L.Side.Width, '161 side 44');
  CheckEqual(84, L.Scrollback.Width, '161 main 84');
  L := TuiLayoutTree(121, 24, True, False);
  CheckEqual(0, L.Side.Width, '121 below net gate: no side');
  CheckEqual(0, L.Tree.Width, '121 treeless no tree');
  L := TuiLayoutTree(127, 24, True, False);
  CheckEqual(42, L.Side.Width, '127 treeless net side 42');
  L := TuiLayout(200, 24, False);
  CheckEqual(0, L.Side.Width, 'side unwanted -> none');
  L := TuiLayoutTree(200, 24, False, True);
  CheckEqual(0, L.Side.Width, 'tree-only keeps no side');
  CheckEqual(32, L.Tree.Width, 'tree-only keeps tree');
end;

{ L5 宽高分流判据：变宽才重算 wrap + 重钉锚点，仅变高保持偏移不重排。 }
procedure TestSizeClassChanged;
var
  LW, LH: Boolean;
begin
  CheckTrue(not TuiSizeClassChanged(120, 120, 24, 24, LW, LH), 'same size no change');
  CheckTrue(not LW and not LH, 'same size flags false');
  CheckTrue(TuiSizeClassChanged(120, 121, 24, 24, LW, LH), 'width change detected');
  CheckTrue(LW and not LH, 'width only');
  CheckTrue(TuiSizeClassChanged(120, 120, 24, 25, LW, LH), 'height change detected');
  CheckTrue(not LW and LH, 'height only keeps wrap (no rewrap)');
  CheckTrue(TuiSizeClassChanged(120, 200, 24, 60, LW, LH), 'both change');
  CheckTrue(LW and LH, 'both flags');
end;

{ U5 渲染抽象收敛：高度期望 O(1) 纯算术等价 + 钳制。
  常数时间不断言 wall-clock（防 flaky）：以算术等价式证明无逐行扫描——
  大 entry 与小 entry 的高度差恒等于行数差，与内容规模无关。 }
procedure TestScrollbackDesiredHeight;
begin
  CheckEqual(Int64(15), Int64(ScrollbackDesiredHeight(10, 5, 80)),
    'content+chrome arithmetic');
  CheckEqual(Int64(100005), Int64(ScrollbackDesiredHeight(100000, 5, 80)),
    'large entry same arithmetic (O(1), no scan)');
  CheckEqual(Int64(99990),
    Int64(ScrollbackDesiredHeight(100000, 5, 80) -
      ScrollbackDesiredHeight(10, 5, 80)),
    'delta equals row delta (no per-row cost)');
  CheckEqual(Int64(15), Int64(ScrollbackDesiredHeight(10, 5, 0)),
    'illegal width falls back, height unchanged');
  CheckEqual(Int64(15), Int64(ScrollbackDesiredHeight(10, 5, -3)),
    'negative width falls back, height unchanged');
  CheckEqual(Int64(10), Int64(ScrollbackDesiredHeight(10, -4, 80)),
    'negative chrome clamped to 0');
  CheckEqual(Int64(5), Int64(ScrollbackDesiredHeight(-7, 5, 80)),
    'negative content clamped to 0');
  CheckEqual(Int64(0), Int64(ScrollbackDesiredHeight(-7, -4, 80)),
    'both negative clamped to 0');
end;

{ U5 部分可见裁剪：越界钳制 + 零/负视口回空。 }
procedure TestScrollbackClipRange;
var
  VF, VC: Integer;
begin
  ScrollbackClipRange(100, 20, 10, VF, VC);
  CheckEqual(Int64(10), Int64(VF), 'normal first');
  CheckEqual(Int64(20), Int64(VC), 'normal count');
  ScrollbackClipRange(100, 20, 90, VF, VC);
  CheckEqual(Int64(90), Int64(VF), 'tail clamped first');
  CheckEqual(Int64(10), Int64(VC), 'tail clamped count');
  ScrollbackClipRange(100, 20, 100, VF, VC);
  CheckEqual(Int64(0), Int64(VF), 'first==total returns empty first');
  CheckEqual(Int64(0), Int64(VC), 'first==total returns empty count');
  ScrollbackClipRange(100, 20, 150, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'first beyond total returns empty');
  ScrollbackClipRange(100, 20, -5, VF, VC);
  CheckEqual(Int64(0), Int64(VF), 'negative first clamped to 0');
  CheckEqual(Int64(15), Int64(VC), 'negative first partial count');
  ScrollbackClipRange(100, 20, -50, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'viewport fully above returns empty');
  ScrollbackClipRange(100, 0, 10, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'zero viewport returns empty');
  ScrollbackClipRange(100, -3, 10, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'negative viewport returns empty');
  ScrollbackClipRange(0, 20, 0, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'zero total returns empty');
end;

{ FM-F file-flatten-window：拍平只算可视（与 ScrollbackClipRange 同语义） +
  根指纹命中即零重排 }
procedure TestFileFlattenWindow;
var
  VF, VC: Integer;
  SF, SC: Integer;
  F0, F1: QWord;
begin
  TuiFileFlattenVisible(100, 20, 10, VF, VC);
  ScrollbackClipRange(100, 10, 20, SF, SC);
  CheckEqual(Int64(SF), Int64(VF), 'first matches cliprange');
  CheckEqual(Int64(SC), Int64(VC), 'count matches cliprange');

  TuiFileFlattenVisible(100, 90, 20, VF, VC);
  CheckEqual(Int64(90), Int64(VF), 'tail clamped first');
  CheckEqual(Int64(10), Int64(VC), 'tail clamped count');
  TuiFileFlattenVisible(100, 100, 20, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'first==total empty');
  TuiFileFlattenVisible(100, -5, 20, VF, VC);
  CheckEqual(Int64(0), Int64(VF), 'negative top clamped');
  CheckEqual(Int64(15), Int64(VC), 'negative top partial');
  TuiFileFlattenVisible(100, 10, 0, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'zero viewport empty');
  TuiFileFlattenVisible(100, 10, -3, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'negative viewport empty');
  TuiFileFlattenVisible(0, 20, 0, VF, VC);
  CheckEqual(Int64(0), Int64(VC), 'zero total empty');
  TuiFileFlattenVisible(100000, 99995, 32, VF, VC);
  CheckEqual(Int64(99995), Int64(VF), '10k tail first');
  CheckEqual(Int64(5), Int64(VC), '10k tail count');

  F0 := FileRootFingerprint(12345, [0, 1, 2]);
  F1 := FileRootFingerprint(12345, [0, 1, 2]);
  CheckTrue(F0 = F1, 'same root+expanded same fingerprint');
  CheckTrue(FileRootFingerprint(12346, [0, 1, 2]) <> F0, 'mtime differs');
  CheckTrue(FileRootFingerprint(12345, [0, 1]) <> F0, 'expanded differs');
end;

{ FM-B filetree-state-assemble：模型行 → core 状态（条目直挂深度 0，
  目录在前 + 尾 '/' + 当前 ' ●' + 空名 ' ?'，折叠旗进节点，
  越界钳界，空表零节点） }
procedure TestFileTreeStateAssemble;
var
  Names: array of string;
  IsDir: array of Boolean;
  Collapsed: array of string;
  EmptyCollapsed: array of string;
  St: TFileTreeState;
begin
  SetLength(Names, 3);
  Names[0] := 'b.pas';
  Names[1] := 'src';
  Names[2] := 'a.pas';
  SetLength(IsDir, 3);
  IsDir[0] := False;
  IsDir[1] := True;
  IsDir[2] := False;
  SetLength(Collapsed, 1);
  Collapsed[0] := 'src';
  FilePaneFileTreeState('proj', Names, IsDir, Collapsed, 1, St);
  CheckTrue(System.Length(St.Nodes) = 3, 'three nodes no root');
  CheckTrue(St.Nodes[0].IsDir, 'dirs first');
  CheckTrue(Pos('src/', string(St.Nodes[0].Name)) > 0, 'dir tail slash');
  CheckFalse(St.Nodes[0].Expanded, 'collapsed flag lands');
  CheckTrue(Pos('●', string(St.Nodes[0].Name)) > 0, 'selected dot');
  CheckTrue(St.Selected = 0, 'sel follows meta index');

  FilePaneFileTreeState('proj', Names, IsDir, Collapsed, 99, St);
  CheckTrue(St.Selected = 1, 'oob clamps to meta tail sorted pos');
  FilePaneFileTreeState('proj', Names, IsDir, EmptyCollapsed, -1, St);
  CheckTrue(St.Selected = 2, 'neg clamps to meta head sorted tail');

  SetLength(Names, 1);
  Names[0] := '';
  SetLength(IsDir, 1);
  IsDir[0] := False;
  FilePaneFileTreeState('proj', Names, IsDir, EmptyCollapsed, 0, St);
  CheckTrue(Pos('?', string(St.Nodes[0].Name)) > 0, 'empty name failed row');

  Names := nil;
  IsDir := nil;
  FilePaneFileTreeState('proj', Names, IsDir, EmptyCollapsed, 0, St);
  CheckTrue(System.Length(St.Nodes) = 0, 'empty table zero nodes');
end;

begin
  T := TTestSuite.Create('code888 tui layout (M13 S9)');
  T.Test('breakpoint matrix (M13 S9)', @TestMatrix);
  T.Test('side capacity (M13 S9)', @TestTrySide);
  T.Test('workbench dynamic height (S19)', @TestWorkbenchHeight);
  T.Test('full-size scan invariants (M13 S9)', @TestScan);
  T.Test('tree capacity (SESSION-TREE)', @TestTryTree);
  T.Test('three-column budget (SESSION-TREE)', @TestColumnBudget);
  T.Test('tree assembly (SESSION-TREE)', @TestLayoutTree);
  T.Test('tree full-size scan (SESSION-TREE)', @TestTreeScan);
  T.Test('budget assembly pin (L1)', @TestBudgetAssemblyPin);
  T.Test('size class changed (L5)', @TestSizeClassChanged);
  T.Test('representative invariants (T12 O1)', @TestRepresentativeInvariants);
  T.Test('scrollback desired height O(1) (U5)', @TestScrollbackDesiredHeight);
  T.Test('scrollback clip range (U5)', @TestScrollbackClipRange);
  T.Test('file-flatten-window (FM-F)', @TestFileFlattenWindow);
  T.Test('filetree-state-assemble (FM-B)', @TestFileTreeStateAssemble);

  if not T.Run then
    Halt(1);
end.
