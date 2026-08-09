unit code888.tui.layout;

{**
 * M13 S9 — TUI 布局引擎（纯函数，无 IO、无状态）。
 *
 * 断点驱动（LAYOUT.md §2）：(W, H) → 完整屏 rect 集合，一次算出；
 * 渲染层只消费 rect——没有散落的 if。
 *
 * 三区（CONTRACT §4）语义不变：Scrollback / Status / Composer；
 * 右栏 = Scrollback 的装饰扩展（Side，仅 wide 且 SideWanted）。
 * Hint = composer 提示行（normal/tall 且非 narrow）。
 * short 档：Status 并入 composer 行（一行两用，§2.4），Hint 折叠。
 *
 * 不变量（门测全尺寸扫描）：
 *   - TopPad + Scrollback + Status + Hint + Composer 纵向 = 全高，互不重叠；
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
  kComposerH = 2;           { 常规 composer 行数 }
  kStatusH = 1;
  kHintH = 1;
  kShortMergedH = 1;        { short：状态并入 composer 行 }

type
  TTuiBreakpoint = (bpNarrow, bpNormal, bpWide);
  TTuiHeightClass = (hcShort, hcNormal, hcTall);

  TTuiLayout = record
    Scrollback: TRect;   { 消息列表区 }
    Side: TRect;         { 右栏面板；不可用为空矩形（W=0） }
    Status: TRect;       { 状态条；short 为空（并入 composer） }
    Composer: TRect;     { 输入行 }
    Hint: TRect;         { composer 提示行；narrow/short 为空 }
    PadL, PadR: Integer; { 消息区左右留白（narrow=0，normal/wide=kPadNormal） }
    Breakpoint: TTuiBreakpoint;   { 诊断/测试用（bpWide = 容纳判定成功） }
    HeightClass: TTuiHeightClass;
    TopPad: Integer;     { tall：1；否则 0 }
  end;

{ 右栏容纳判定：sideW = min(W div 3, kSideMaxW) ≥ kSideMinW 且 主列 ≥ kMainMinW }
function TuiTrySide(AWidth: Integer): Boolean;

{ 布局生成（纯函数）：F(W, H, SideWanted) → rect 集合 }
function TuiLayout(AWidth, AHeight: Integer; ASideWanted: Boolean): TTuiLayout;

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

function TuiLayout(AWidth, AHeight: Integer; ASideWanted: Boolean): TTuiLayout;
var
  BottomH, SideW, MainW: Integer;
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

  { 底部栈：short = 合并 1 行；否则 Composer + Status (+ Hint 非 narrow) }
  if Result.HeightClass = hcShort then
    BottomH := kShortMergedH
  else
  begin
    BottomH := kComposerH + kStatusH;
    if Result.Breakpoint <> bpNarrow then
      Inc(BottomH, kHintH);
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
      Result.Composer := TRect.Make(0, AHeight - kComposerH, MainW, kComposerH);
      Result.Status := TRect.Make(0, AHeight - kComposerH - kStatusH, MainW, kStatusH);
      if Result.Breakpoint <> bpNarrow then
        Result.Hint := TRect.Make(0, AHeight - kComposerH - kStatusH - kHintH,
          MainW, kHintH);
    end;
  end;

  Result.Scrollback := TRect.Make(0, Result.TopPad, MainW,
    AHeight - Result.TopPad - BottomH);
end;

end.
