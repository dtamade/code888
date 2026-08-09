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
  nextpas.core.tui.base;

const
  { 断点常量表（LAYOUT.md §2 唯一开关；改断点 = 改常量，不动渲染代码） }
  kWBreakNarrow = 80;       { W < 80 → narrow }
  kPadNormal = 2;           { normal/wide 消息区左右留白 }
  kPadNarrow = 0;
  kSideGap = 1;             { 主列与右栏间隔 }
  kSideMaxW = 44;           { min(W div 3, 44) }
  kSideMinW = 24;
  kMainMinW = 80;           { 主列下限（side 可用判定） }
  kHShort = 16;             { H < 16 → short }
  kHTall = 48;              { H ≥ 48 → tall }
  kComposerH = 2;           { 常规 composer 行数（容器模式 = 输入+状态；弃用前兼容） }
  kStatusH = 1;
  kHintH = 1;
  kShortMergedH = 1;        { short：状态并入 composer 行 }
  kWorkbenchMaxH = 12;      { 工作台容器总高上限（WORKBENCH §9.3 建议 H div 3 内） }
  kWorkbenchBorderH = 2;    { 容器顶边+底边行数 }
  kWorkbenchFrames = kWorkbenchBorderH + kStatusH;  { 边框+状态行（非输入） }
  kTabbarH = 1;             { S20 子视图切换条（HSep + 标签行） }
  kSubviewMaxH = 4;         { S20 子视图内容区最大行数（slash/todo/subagents） }

type
  TTuiBreakpoint = (bpNarrow, bpNormal, bpWide);
  TTuiHeightClass = (hcShort, hcNormal, hcTall);

  TTuiLayout = record
    Scrollback: TRect;   { 消息列表区 }
    Side: TRect;         { 右栏面板；不可用为空矩形（W=0） }
    Status: TRect;       { 状态条（容器内状态行）；short 为空（并入 composer） }
    Composer: TRect;     { 输入区（容器内）；short = 单行无边框 }
    Workbench: TRect;    { 工作台容器外框（含边框）；narrow/short 为空 }
    Subview: TRect;      { S20 子视图内容区（切换条下方）；narrow/short 为空 }
    Hint: TRect;         { workbench 提示行；narrow/short 为空 }
    PadL, PadR: Integer; { 消息区左右留白（narrow=0，normal/wide=kPadNormal） }
    Breakpoint: TTuiBreakpoint;   { 诊断/测试用（bpWide = 容纳判定成功） }
    HeightClass: TTuiHeightClass;
    TopPad: Integer;     { tall：1；否则 0 }
  end;

{ 右栏容纳判定：sideW = min(W div 3, kSideMaxW) ≥ kSideMinW 且 主列 ≥ kMainMinW }
function TuiTrySide(AWidth: Integer): Boolean;

{ 工作台输入行数（WORKBENCH §5 + S20 切换条/子视图预算）：
  上限 = min(H div 3, kWorkbenchMaxH) - 边框/状态/切换条/子视图最少 1 行 }
function TuiWorkbenchInputLines(AHeight, AInputLines: Integer): Integer;

{ S20 子视图内容区行数：容器剩余预算（≤ kSubviewMaxH，最少 1） }
function TuiSubviewLines(AHeight, AInputLines: Integer): Integer;

{ 布局生成（纯函数）：F(W, H, SideWanted, InputLines) → rect 集合；
  InputLines 为容器内输入区行数（默认 1，可随多行输入增长） }
function TuiLayout(AWidth, AHeight: Integer; ASideWanted: Boolean;
  AInputLines: Integer = 1): TTuiLayout;

implementation

function TuiTrySide(AWidth: Integer): Boolean;
var
  SideW, MainW: Integer;
begin
  if AWidth < kWBreakNarrow then
    Exit(False);
  SideW := AWidth div 3;
  if SideW > kSideMaxW then
    SideW := kSideMaxW;
  MainW := AWidth - kSideGap - SideW;
  Result := (SideW >= kSideMinW) and (MainW >= kMainMinW);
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

function TuiLayout(AWidth, AHeight: Integer; ASideWanted: Boolean;
  AInputLines: Integer): TTuiLayout;
var
  BottomH, SideW, MainW: Integer;
  LInput, LWBH, LSubH: Integer;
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

  { 底部栈：short = 合并 1 行；否则 Workbench 容器（动态高）+ Hint }
  if Result.HeightClass = hcShort then
    BottomH := kShortMergedH
  else if Result.Breakpoint = bpNarrow then
    BottomH := kShortMergedH
  else
  begin
    LInput := TuiWorkbenchInputLines(AHeight, AInputLines);
    LSubH := TuiSubviewLines(AHeight, LInput);
    LWBH := LInput + kWorkbenchFrames + kTabbarH + LSubH;
    if Result.Breakpoint <> bpNarrow then
      BottomH := LWBH + kHintH
    else
      BottomH := LWBH;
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

  { 右栏：wide 且 SideWanted }
  if (Result.Breakpoint = bpWide) and ASideWanted then
  begin
    SideW := AWidth div 3;
    if SideW > kSideMaxW then
      SideW := kSideMaxW;
    MainW := AWidth - kSideGap - SideW;
    Result.Side := TRect.Make(MainW + kSideGap, Result.TopPad, SideW,
      AHeight - Result.TopPad - BottomH);
  end
  else
    MainW := AWidth;

  { 纵向分轨（自底向上） }
  case Result.HeightClass of
    hcShort:
      Result.Composer := TRect.Make(0, AHeight - 1, MainW, 1);
    hcNormal, hcTall:
    begin
      if Result.Breakpoint = bpNarrow then
      begin
        { narrow：无边框单行输入 }
        Result.Composer := TRect.Make(0, AHeight - 1, MainW, 1);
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
        Result.Hint := TRect.Make(0, AHeight - LWBH - kHintH, MainW, kHintH);
      end;
    end;
  end;

  Result.Scrollback := TRect.Make(0, Result.TopPad, MainW,
    AHeight - Result.TopPad - BottomH);
end;

end.
