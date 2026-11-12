unit code888.tui.layout;

{**
 * M13 S9 — TUI 布局引擎（纯函数，无 IO、无状态）。
 *
 * 断点驱动（LAYOUT.md §2）：(W, H) → 完整屏 rect 集合，一次算出；
 * 渲染层只消费 rect——没有散落的 if。
 *
 * 三区（CONTRACT §4）语义：Scrollback / Status / Composer；
 * WORKBENCH（S19）升级：normal/wide 底部为工作台容器 Workbench
 *   = 顶边 + 输入区(Composer) + 状态行(Status) + 底边，动态高
 *   （输入行数可配，AInputLines）；narrow/short 降级为无边框单行输入。
 * 右栏 = Scrollback 的装饰扩展（Side，仅 wide 且 SideWanted）。
 * Hint = workbench 提示行（normal/tall 且非 narrow）。
 * short 档：Status 并入 composer 行（一行两用，§2.4），Hint 折叠。
 *
 * 不变量（门测全尺寸扫描）：
 *   - TopPad + Scrollback + Hint + Workbench 纵向 = 全高，互不重叠；
 *   - Workbench 底贴屏幕底；Composer/Status 严格位于容器内部；
 *   - Side 非空时右贴全高区（垂直范围 = Scrollback），左缘 = 主列右缘。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.version,
  nextpas.core.tui.base;

const
  { 断点常量表（LAYOUT.md §2 唯一开关；改断点 = 改常量，不动渲染代码；单源 CODE888_LAYOUT_*） }
  kWBreakNarrow = CODE888_LAYOUT_W_NARROW;
  kPadNormal = CODE888_LAYOUT_PAD_NORMAL;
  kPadNarrow = CODE888_LAYOUT_PAD_NARROW;
  kSideGap = CODE888_LAYOUT_SIDE_GAP;
  kSideMaxW = CODE888_LAYOUT_SIDE_MAX_W;
  kSideMinW = CODE888_LAYOUT_SIDE_MIN_W;
  kMainMinW = CODE888_LAYOUT_MAIN_MIN_W;
  kHShort = CODE888_LAYOUT_H_SHORT;
  kHTall = CODE888_LAYOUT_H_TALL;
  { kComposerH 已删除（L6：WORKBENCH 容器化后输入高动态化，旧 COMPOSER_H=2 零读方）。 }
  kStatusH = CODE888_LAYOUT_STATUS_H;
  kHintH = CODE888_LAYOUT_HINT_H;
  kShortMergedH = CODE888_LAYOUT_SHORT_MERGED_H;
  kWorkbenchMaxH = CODE888_LAYOUT_WORKBENCH_MAX_H;
  kWorkbenchBorderH = CODE888_LAYOUT_WORKBENCH_BORDER_H;
  kWorkbenchFrames = kWorkbenchBorderH + kStatusH;  { 边框+状态行（非输入） }
  kTabbarH = CODE888_LAYOUT_TABBAR_H;
  kSubviewMaxH = CODE888_LAYOUT_SUBVIEW_MAX_H;
  kTreeW = CODE888_LAYOUT_TREE_W;

type
  TTuiBreakpoint = (bpNarrow, bpNormal, bpWide);
  TTuiHeightClass = (hcShort, hcNormal, hcTall);

  TTuiLayout = record
    Scrollback: TRect;   { 消息列表区 }
    Side: TRect;         { 右栏面板；不可用为空矩形（W=0） }
    Tree: TRect;         { 左会话树（SESSION-TREE.md）；仅 wide 且 TreeWanted，
                           宽固定 kTreeW，不可用为空矩形（W=0）；窄屏/折叠隐藏 }
    Status: TRect;       { 状态条（容器内状态行）；short 为空（并入 composer） }
    Composer: TRect;     { 输入区（容器内）；short = 单行无边框 }
    Workbench: TRect;    { 工作台容器外框（含边框）；narrow/short 为空 }
    Subview: TRect;      { S20 子视图内容区（切换条下方）；narrow/short 为空 }
    Confirm: TRect;      { R-B33 权限操作台：docked 在 workbench 上方；
                           narrow/short 也可用（无 workbench 边框时贴 composer） }
    Hint: TRect;         { workbench 提示行；narrow/short 为空 }
    PadL, PadR: Integer; { 消息区左右留白（narrow=0，normal/wide=kPadNormal） }
    Breakpoint: TTuiBreakpoint;   { 诊断/测试用（bpWide = 容纳判定成功） }
    HeightClass: TTuiHeightClass;
    TopPad: Integer;     { tall：1；否则 0 }
  end;

{ 三列列预算（纯决策面，零 I/O）：一次算清「左树 / 主列 / 右栏」三段宽度。
  装配层（TuiLayoutTree）只把它铺成 rect，不再自己挤宽度。 }
  TColumnBudget = record
    TreeW: Integer;      { 左树宽；0 = 不给 }
    MainX: Integer;      { 诊断保留恒 0：主列恒从 0 起，树偏移由装配 TuiShiftMain 落 rect }
    MainW: Integer;      { 主列区宽（未扣左树；三列时 = SideX） }
    SideX: Integer;      { 右栏左缘（诊断；装配读 SideW + 主列 Right，不直读本字段） }
    SideW: Integer;      { 右栏；SideW=0 = 不给 }
  end;

{ 列预算单源（导航优先于装饰，LAYOUT §4 三列仲裁）：
  1. 窄屏/非 wide → 全不给（单列）；
  2. 左树要先占 kTreeW；占完主列还剩 ≥ kMainMinW 才给；
  3. 右栏从**剩余**宽度里取：封顶 min(W div 3, kSideMaxW)——只缩不涨——
     下限 kSideMinW，给不出下限就整块不给（回落成「右栏满宽 + 无树」）。 }
function TuiColumnBudget(AWidth: Integer; ASideWanted,
  ATreeWanted: Boolean): TColumnBudget;

{ 右栏目标宽（单源）：min(W div 3, kSideMaxW) }
function TuiSideRailW(AWidth: Integer): Integer;

{ 右栏容纳判定（单列门，净宽口径，与列预算同源）：sideW = min(W div 3, kSideMaxW) ≥ kSideMinW 且
  主列净宽 MainContent = W - kSideGap - sideW - 2*kPadNormal ≥ kMainMinW。
  净宽与 TuiColumnBudget:212-213 同式——单源定义。阈值 W ≥ 127
  （127 → 42/80 恰好放下；121 → 76 < 80 不放），见门测容纳边界。 }
function TuiTrySide(AWidth: Integer): Boolean;

{ 左树容纳判定（SESSION-TREE.md §2）：仅 wide 且主列扣 32 后仍 ≥ kMainMinW；
  窄屏/不足一律隐藏（返回 False），不挤压主列。 }
function TuiTryTree(AWidth: Integer): Boolean;

{ 工作台输入行数（WORKBENCH §5 + S20 切换条/子视图预算）：
  上限 = min(H div 3, kWorkbenchMaxH) - 边框/状态/切换条/子视图最少 1 行 }
function TuiWorkbenchInputLines(AHeight, AInputLines: Integer): Integer;

{ S20 子视图内容区行数：容器剩余预算（≤ kSubviewMaxH，最少 1） }
function TuiSubviewLines(AHeight, AInputLines: Integer): Integer;

{ 布局生成（纯函数）：F(W, H, SideWanted, InputLines) → rect 集合；
  InputLines 为容器内输入区行数（默认 1，可随多行输入增长） }
function TuiLayout(AWidth, AHeight: Integer; ASideWanted: Boolean;
  AInputLines: Integer = 1;
  ASubviewActive: Boolean = True;
  AConfirmLines: Integer = 0): TTuiLayout;

{ 同上但右栏宽由调用方给定（ARailW=0 → 单列）。列预算收窄右栏后重算
  纵向轨走这条（主列宽变了，纵向分轨要跟着重算，断点判定仍按整宽）。 }
function TuiLayoutRailW(AWidth, AHeight, ARailW,
  AInputLines: Integer; ASubviewActive: Boolean = True;
  AConfirmLines: Integer = 0): TTuiLayout;

{ 布局生成（含左树）：TreeWanted=False 或容纳失败时 Tree 为空矩；
  左树占主列左 32 列，主列区 rect（Scrollback/Status/Composer/Workbench/
  Subview/Hint）X 右移并收窄 32；三列仲裁走 TuiColumnBudget（导航优先：
  右栏在 141-160 列区间收窄换树，宽度表见 LAYOUT §4.6）；窄屏/非 wide 时
  Tree 恒空。 }
function TuiLayoutTree(AWidth, AHeight: Integer; ASideWanted, ATreeWanted: Boolean;
  AInputLines: Integer = 1;
  ASubviewActive: Boolean = True;
  AConfirmLines: Integer = 0): TTuiLayout;

{ L5 宽高分流判据（纯函数，布局层无状态）：变宽才需重算 wrap + 重钉锚点，
  仅变高保持偏移不重排。状态仍在调用方 model/viewport，本函数只给判据。 }
function TuiSizeClassChanged(AOldW, ANewW, AOldH, ANewH: Integer;
  out AWidthChanged, AHeightChanged: Boolean): Boolean;

implementation

function TuiTrySide(AWidth: Integer): Boolean;
var
  SideW, MainW: Integer;
begin
  if AWidth < kWBreakNarrow then
    Exit(False);
  SideW := TuiSideRailW(AWidth);
  MainW := AWidth - kSideGap - SideW - 2 * kPadNormal;
  Result := (SideW >= kSideMinW) and (MainW >= kMainMinW);
end;

function TuiTryTree(AWidth: Integer): Boolean;
begin
  { wide 专属 + 整宽扣 32 后仍能放下主列最小宽（树单独存在时的必要条件；
    与右栏同开时的三列仲裁在 TuiColumnBudget——那里右栏让位，此处不参与）。 }
  if not TuiTrySide(AWidth) then
    Exit(False);
  Result := (AWidth - kTreeW) >= kMainMinW;
end;

function TuiWorkbenchInputLines(AHeight, AInputLines: Integer): Integer;
var
  LCap: Integer;
begin
  LCap := AHeight div 3;
  if LCap > kWorkbenchMaxH then
    LCap := kWorkbenchMaxH;
  LCap := LCap - kWorkbenchFrames - kTabbarH - 1;
  if LCap < 1 then
    LCap := 1;
  if AInputLines < 1 then
    AInputLines := 1;
  if AInputLines > LCap then
    AInputLines := LCap;
  Result := AInputLines;
end;

function TuiSubviewLines(AHeight, AInputLines: Integer): Integer;
var
  LMax: Integer;
begin
  LMax := AHeight div 3;
  if LMax > kWorkbenchMaxH then
    LMax := kWorkbenchMaxH;
  LMax := LMax - AInputLines - kWorkbenchFrames - kTabbarH;
  if LMax < 1 then
    LMax := 1;
  if LMax > kSubviewMaxH then
    LMax := kSubviewMaxH;
  Result := LMax;
end;

function TuiSideRailW(AWidth: Integer): Integer;
begin
  Result := AWidth div 3;
  if Result > kSideMaxW then
    Result := kSideMaxW;
  if Result < 0 then
    Result := 0;
end;

{ 三列列预算（导航优先于装饰）：左树先占 kTreeW，右栏从剩余宽度里取且
  只缩不涨（封顶 TuiSideRailW），给不出 kSideMinW 就整块不给。
  纯函数、单源——装配层（TuiLayoutTree）只铺 rect，不再自己挤宽度。 }
function TuiColumnBudget(AWidth: Integer; ASideWanted,
  ATreeWanted: Boolean): TColumnBudget;
var
  LRailWant, LRailCap, LLeft: Integer;
begin
  Result := Default(TColumnBudget);
  Result.MainX := 0;
  Result.MainW := AWidth;
  if not TuiTrySide(AWidth) then
    Exit;   { 非 wide：单列，右栏与左树都不给 }

  LRailWant := 0;
  if ASideWanted then
    LRailWant := TuiSideRailW(AWidth);

  { 左树优先：占 kTreeW 后主列仍须 ≥ kMainMinW（判据单源 TuiTryTree） }
  if ATreeWanted and TuiTryTree(AWidth) then
    Result.TreeW := kTreeW;

  { 右栏从剩余宽度里取（只缩不涨）；主列「够宽」按**内容净宽**算：kMainMinW
    是留白内的净宽，宽屏另有 kPadNormal 两侧留白要扣掉——与单列门同式单源。 }
  LLeft := AWidth - Result.TreeW;
  LRailCap := LLeft - kSideGap - kMainMinW - 2 * kPadNormal;
  if LRailCap > LRailWant then
    LRailCap := LRailWant;
  if LRailCap >= kSideMinW then
  begin
    Result.SideW := LRailCap;
    Result.SideX := LLeft - kSideGap - LRailCap;
    Result.MainW := Result.SideX;
  end;
end;

function TuiLayoutRailW(AWidth, AHeight, ARailW,
  AInputLines: Integer; ASubviewActive: Boolean;
  AConfirmLines: Integer): TTuiLayout;
var
  BottomH, MainW: Integer;
  LInput, LWBH, LSubH, LConfirm, LMaxConfirm: Integer;
begin
  Result := Default(TTuiLayout);

  { 断点分类 }
  if AWidth < kWBreakNarrow then
    Result.Breakpoint := bpNarrow
  else if TuiTrySide(AWidth) then
    Result.Breakpoint := bpWide
  else
    Result.Breakpoint := bpNormal;

  if AHeight < kHShort then
    Result.HeightClass := hcShort
  else if AHeight < kHTall then
    Result.HeightClass := hcNormal
  else
    Result.HeightClass := hcTall;

  { 顶部留白（tall） }
  if Result.HeightClass = hcTall then
    Result.TopPad := 1;

  { R-B33：确认操作台先占高（clamp 到屏幕内，保底 1 行 scrollback）。 }
  LConfirm := AConfirmLines;
  if LConfirm < 0 then
    LConfirm := 0;
  LMaxConfirm := AHeight - kShortMergedH - 1;
  if LMaxConfirm < 0 then
    LMaxConfirm := 0;
  if LConfirm > LMaxConfirm then
    LConfirm := LMaxConfirm;

  { 底部栈：short = 合并 1 行；否则 Workbench 容器（动态高）+ Hint }
  if Result.HeightClass = hcShort then
    BottomH := kShortMergedH + LConfirm
  else if Result.Breakpoint = bpNarrow then
    BottomH := kShortMergedH + LConfirm
  else
  begin
    LInput := TuiWorkbenchInputLines(AHeight, AInputLines);
    { WORKBENCH §1：子视图区 0..M 行。composer 态（无子视图）不预留空行，
      工作台收成「顶边+输入+状态+切换条+底边」5 行；slash/todo/plan/
      subagents 激活时才占 M 行。 }
    LSubH := 0;
    if ASubviewActive then
      LSubH := TuiSubviewLines(AHeight, LInput);
    LWBH := LInput + kWorkbenchFrames + kTabbarH + LSubH;
    LMaxConfirm := AHeight - LWBH - kHintH - 1;
    if LMaxConfirm < 0 then
      LMaxConfirm := 0;
    if LConfirm > LMaxConfirm then
      LConfirm := LMaxConfirm;
    if Result.Breakpoint <> bpNarrow then
      BottomH := LWBH + kHintH + LConfirm
    else
      BottomH := LWBH + LConfirm;
  end;

  { 消息区左右留白 }
  if Result.Breakpoint = bpNarrow then
  begin
    Result.PadL := kPadNarrow;
    Result.PadR := kPadNarrow;
  end
  else
  begin
    Result.PadL := kPadNormal;
    Result.PadR := kPadNormal;
  end;

  { 右栏：调用方给定宽（0 = 单列）；断点仍按整宽判定，不因收窄降级 }
  if (Result.Breakpoint = bpWide) and (ARailW > 0) then
  begin
    MainW := AWidth - kSideGap - ARailW;
    if MainW < 0 then
      MainW := 0;
    Result.Side := TRect.Make(MainW + kSideGap, Result.TopPad, ARailW,
      AHeight - Result.TopPad - BottomH);
  end
  else
    MainW := AWidth;

  { 纵向分轨（自底向上） }
  case Result.HeightClass of
    hcShort:
      begin
        Result.Composer := TRect.Make(0, AHeight - 1, MainW, 1);
        if LConfirm > 0 then
          Result.Confirm := TRect.Make(0, AHeight - 1 - LConfirm, MainW,
            LConfirm);
      end;
    hcNormal, hcTall:
    begin
      if Result.Breakpoint = bpNarrow then
      begin
        { narrow：无边框单行输入 }
        Result.Composer := TRect.Make(0, AHeight - 1, MainW, 1);
        if LConfirm > 0 then
          Result.Confirm := TRect.Make(0, AHeight - 1 - LConfirm, MainW,
            LConfirm);
      end
      else
      begin
        { Workbench 容器：底贴屏幕底；内部（自上而下）= 顶边 + 输入区 +
          状态行 + 切换条 + 子视图区 + 底边 }
        Result.Workbench := TRect.Make(0, AHeight - LWBH, MainW, LWBH);
        Result.Composer := TRect.Make(0, AHeight - LWBH + 1, MainW,
          LWBH - kWorkbenchFrames - kTabbarH - LSubH);
        Result.Status := TRect.Make(0, AHeight - LSubH - kTabbarH -
          kStatusH - 1, MainW, kStatusH);
        Result.Subview := TRect.Make(0, AHeight - LSubH - 1, MainW, LSubH);
        if LConfirm > 0 then
          Result.Confirm := TRect.Make(0, AHeight - LWBH - LConfirm, MainW,
            LConfirm);
        Result.Hint := TRect.Make(0, AHeight - LWBH - LConfirm - kHintH,
          MainW, kHintH);
      end;
    end;
  end;

  Result.Scrollback := TRect.Make(0, Result.TopPad, MainW,
    AHeight - Result.TopPad - BottomH);
end;

function TuiLayout(AWidth, AHeight: Integer; ASideWanted: Boolean;
  AInputLines: Integer; ASubviewActive: Boolean;
  AConfirmLines: Integer): TTuiLayout;
var
  LRailW: Integer;
begin
  LRailW := 0;
  if ASideWanted then
    LRailW := TuiSideRailW(AWidth);
  Result := TuiLayoutRailW(AWidth, AHeight, LRailW, AInputLines,
    ASubviewActive, AConfirmLines);
end;

{ 主列区 rect 右移并收窄 kTreeW（仅 Width>0 时；空矩保持空，不挤压） }
procedure TuiShiftMain(var R: TRect);
begin
  if R.Width > 0 then
    R := TRect.Make(R.X + kTreeW, R.Y, R.Width - kTreeW, R.Height);
end;

function TuiLayoutTree(AWidth, AHeight: Integer; ASideWanted, ATreeWanted: Boolean;
  AInputLines: Integer; ASubviewActive: Boolean;
  AConfirmLines: Integer): TTuiLayout;
var
  Bud: TColumnBudget;
  LRailW: Integer;
begin
  Bud := TuiColumnBudget(AWidth, ASideWanted, ATreeWanted);
  { 列预算为空（窄屏/普通宽）：消费预算侧宽，单源不丢弃。
    无树时预算 SideW 即单列净宽口径（121–126 无右栏单列）。 }
  if Bud.TreeW = 0 then
  begin
    LRailW := Bud.SideW;
    Exit(TuiLayoutRailW(AWidth, AHeight, LRailW, AInputLines,
      ASubviewActive, AConfirmLines));
  end;
  { 三列同开：右栏可能比单列时窄（141-160 区间收窄换树），纵向轨跟着重算 }
  LRailW := Bud.SideW;
  Result := TuiLayoutRailW(AWidth, AHeight, LRailW, AInputLines,
    ASubviewActive, AConfirmLines);
  Result.Tree := TRect.Make(0, Result.Scrollback.Top, Bud.TreeW,
    Result.Scrollback.Height);
  TuiShiftMain(Result.Scrollback);
  TuiShiftMain(Result.Status);
  TuiShiftMain(Result.Composer);
  TuiShiftMain(Result.Workbench);
  TuiShiftMain(Result.Subview);
  TuiShiftMain(Result.Confirm);
  TuiShiftMain(Result.Hint);
end;

function TuiSizeClassChanged(AOldW, ANewW, AOldH, ANewH: Integer;
  out AWidthChanged, AHeightChanged: Boolean): Boolean;
begin
  AWidthChanged := AOldW <> ANewW;
  AHeightChanged := AOldH <> ANewH;
  Result := AWidthChanged or AHeightChanged;
end;

end.
