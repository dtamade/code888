unit code888.tui.theme;
{**
 * M13 tui S1: 主题系统——Design Token + WCAG 对比度约束 + 多套主题。
 *
 * 参照 fafafa-grok-switch 的 theme.go：完整 design token 抽象 + 多套 hue
 * 共享对比阶 + `T` 循环切换；硬性 WCAG 对比度指标（Surface≥+0.025、
 * RowFocus≥+0.045、Dim/Bg≥3.0）保证可读性与「高级感」。
 *
 * 六维分级闭环（T02-T05+T10）：薄余量收敛 warn 1.01/1.005/1.02 + 校色，
 * 语法互区分硬 1.03-1.06/1.04/1.05（实测 minima *0.99），语义 Pri-Sec 1.03/Pri-Acc 1.06其余 warn 1.01-1.08，
 * 交互 Hover/Selection/Disabled/PopupBg warn 0.020/0.015/0.010/0.003 + 1.01-1.08，吞吐 2000µs，实测收敛 57/57。
 *
 * 呈现只认 nextpas.core.tui（TStyle/TColor）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.math,
  code888.tui.syntax,
  code888.version;

type
  { 语法 token 样式（E3-T8 F13）：前景色 + 三个 SGR 属性位。
    属性不参与 ThemeValidate 对比度判据（只判 .Fg vs Bg 与 Fg 互区分）。 }
  TTuiSyntaxStyle = record
    Fg: TColor;
    Bold: Boolean;
    Italic: Boolean;
    Underline: Boolean;
  end;

  { 弹窗/模态专属 token——双背景浮起感（tui-design PopupTheme 参照） }
  TTuiPopupTheme = record
    Background: TColor;   { 弹窗底（比主 Bg 更深 = 浮起） }
    Border: TColor;       { 弹窗边框（用 primary 强调） }
    Title: TColor;
    Text: TColor;
    ButtonNormal: TColor;
    ButtonSelected: TColor;
    Scrollbar: TColor;
    ScrollbarThumb: TColor;
  end;

  { Design Token：背景阶 + 主/次/强调 + 文字三级 + 语义 4 色 + 交互色 + 弹窗专属
    组件映射（design4 定稿）：
    外框/分隔弱线 → Line（Border 留给组件边框）；会话轮次 ○ → Rail，
    当前轮 ● → Primary；主区浮动拇指 █ → Primary；模态滚动轨 │/拇指 █ →
    Popup.Scrollbar/Thumb；输入 hero 底 → Selection；活动会话底 → Selection；
    hover 卡底 → Popup.Background（与主 Bg 同系深浮起）。 }
  TTuiTheme = record
    Primary: TColor;       { 主强调 }
    Secondary: TColor;     { 次强调（紫色系） }
    Bg: TColor;            { 应用背景 }
    Text: TColor;          { 前景文字 }
    Soft: TColor;          { 次文字（Text/Dim 之间） }
    Accent: TColor;        { 强调色（橙/品红，区别于 Primary） }
    Ok: TColor;            { success }
    Warn: TColor;          { warning }
    Err: TColor;           { error }
    Info: TColor;          { info }
    Border: TColor;        { 组件边框（比 Bg 稍亮灰阶） }
    Line: TColor;          { 弱线（全幅规则/分隔，装饰性，lift>Bg 可见即可） }
    Rail: TColor;          { 轮次轨 idle ○（装饰性，vs Bg ≥1.5 且 vs Primary ≥1.5） }
    Selection: TColor;     { 选中 }
    Hover: TColor;         { hover }
    Disabled: TColor;      { 禁用 }
    Link: TColor;          { 超链接（OSC 8 刀 21）：工具输出/路径可点击 }
    Surface: TColor;       { 局部面板面 }
    RowFocus: TColor;      { 焦点行 }
    Dim: TColor;           { 弱化文字 }
    Popup: TTuiPopupTheme; { 弹窗专属 }
    { 语法样式表（S17b + E3-T8）：token 类型 → 前景色 + 字重/斜体/下划线；
      极性安全由 ThemeValidate 兜底（只判 Fg，属性不参与对比） }
    SyntaxPalette: array[TTuiTokenKind] of TTuiSyntaxStyle;
  end;

  TTuiThemeId = (ttGrokNight, ttObsidian, ttAtelier, ttCatppuccinMocha, ttTokyoNight);

  { 主题注册表：五套 hue 共享对比阶，`Next` 循环切换 }
  TTuiThemes = record
    Current: TTuiThemeId;
    Themes: array[TTuiThemeId] of TTuiTheme;
  end;

{ 构建五套主题（grok-night 品红 / obsidian 蓝 / atelier 暖棕 / catppuccin-mocha / tokyo-night） }
function TuiThemeBuild(AId: TTuiThemeId): TTuiTheme;

{ 渲染用 Style 构建器（经 core.tui；Bg 配对单源：主区用 Bg，弹窗用 Popup.Background，
  输入区用 Surface——调用方不再手配 StyleFgBg，避免底色错配） }
function ThemeStyleText(const T: TTuiTheme): TStyle; inline;
function ThemeStyleSoft(const T: TTuiTheme): TStyle; inline;
function ThemeStyleDim(const T: TTuiTheme): TStyle; inline;
function ThemeStyleSurface(const T: TTuiTheme): TStyle; inline;
function ThemeStyleFocus(const T: TTuiTheme): TStyle; inline;
function ThemeStyleBorder(const T: TTuiTheme): TStyle; inline;
function ThemeStyleLine(const T: TTuiTheme): TStyle; inline;
function ThemeStyleRail(const T: TTuiTheme): TStyle; inline;
function ThemeStylePrimary(const T: TTuiTheme): TStyle; inline;
function ThemeStyleAccent(const T: TTuiTheme): TStyle; inline;
function ThemeStyleOk(const T: TTuiTheme): TStyle; inline;
function ThemeStyleWarn(const T: TTuiTheme): TStyle; inline;
function ThemeStyleErr(const T: TTuiTheme): TStyle; inline;
function ThemeStyleInfo(const T: TTuiTheme): TStyle; inline;
function ThemeStyleLink(const T: TTuiTheme): TStyle; inline;
function ThemeStyleHover(const T: TTuiTheme): TStyle; inline;
function ThemeStyleSelection(const T: TTuiTheme): TStyle; inline;

{ E3-T2 查找命中装饰（页面在行渲染后叠加，partial style 语义：底色覆盖、
  前景/属性保留 token 色）：普通命中 = 轻 tint；当前命中 = 反色块。 }
function ThemeStyleFindMatch(const T: TTuiTheme): TStyle; inline;
function ThemeStyleFindCurrent(const T: TTuiTheme): TStyle; inline;

{ E3-T8 行装饰层配色（五主题统一从 token 派生，不硬编码）：
  - 当前行 tint = 焦点行底（比 Selection 更强，选区反色在其上仍可见）；
  - 围栏行轻 tint = 弱线色作底（比 Bg 略亮，围栏行可辨）；
  - 变更标记 = Info（蓝，区别于 cursor 行号 Primary）；
  - 缩进参考线 = Rail（装饰弱线，vs Bg ≥1.5 的既有约束）；
  - 空白点 = Disabled（比正文更弱，默认关时才可见）；
  - 括号匹配 = Warn 底 + Bg 前景（与查找命中 Primary 底区分）。 }
function ThemeStyleCurrentRow(const T: TTuiTheme): TStyle; inline;
function ThemeStyleFenceTint(const T: TTuiTheme): TStyle; inline;
function ThemeStyleChangeMark(const T: TTuiTheme): TStyle; inline;
function ThemeStyleGuide(const T: TTuiTheme): TStyle; inline;
function ThemeStyleWhitespace(const T: TTuiTheme): TStyle; inline;
function ThemeStyleBracketMatch(const T: TTuiTheme): TStyle; inline;
function ThemeStylePopupText(const T: TTuiTheme): TStyle; inline;
function ThemeStylePopupTitle(const T: TTuiTheme): TStyle; inline;
function ThemeStylePopupButton(ASelected: Boolean; const T: TTuiTheme): TStyle; inline;
function ThemeStylePopupScrollbar(const T: TTuiTheme): TStyle; inline;
function ThemeStylePopupThumb(const T: TTuiTheme): TStyle; inline;

{ WCAG 对比度：0..1 相对亮度 + 对比度比（≥3.0 才可读） }
function RelativeLuminance(const C: TColor): Double;
function ContrastRatio(const A, B: TColor): Double;

{ 主题校验分级：hard=阻断（WCAG/布局硬门），warn=日志不阻断（薄余量/交互） }
function ThemeValidate(const T: TTuiTheme): string;
function ThemeValidateWarn(const T: TTuiTheme): string;
function ThemeValidateAll(const T: TTuiTheme): string; inline;

{ K14 量化链（truecolor→256→16 + ANSI16 极性覆写 + OSC11/12 自适应 + rollout 门）。
  对照 codex terminal_palette（借 TrueColor/256/16 三档 + best_color 最近邻；
  拒其 supports_color 运行时探测——本单元纯函数，探测由调用方注入）+
  grok pager-render theme/terminal_default（借弱终端全量 Indexed 化 +
  极性安全 Reset/ANSI16 思想；拒其 ratatui 类型）+ opencode（借主题 token
  经当前主题取色，拒其未安装 @opentui/core 全委托）。
  颜色永不硬编码：量化输入一律为当前主题色（TColor/TTuiTheme），
  16 锚表为终端调色板（非主题硬编码，见 Quant16Anchors）；
  rollout 关时 ThemeQuantizeTheme 原样返回（既有 5 主题视觉零变化）。 }
type
  TTermColorLevel = (tclTrueColor, tclAnsi256, tclAnsi16, tclUnknown);

{ rollout 门（默认关=零行为变化；开后弱终端才量化） }
function ThemeQuantGateEnabled: Boolean;
procedure SetThemeQuantGate(AValue: Boolean);
{ 纯检测（无 IO；ATerm 为 $TERM 小写形，AColorCount 为 colors 能力值） }
function ThemeColorLevelForTerm(const ATerm: string;
  AColorCount: Integer): TTermColorLevel;
{ 256 量化（RGB→最近邻 0..255；非 RGB 直通） }
function ThemeQuantize256(const C: TColor): TColor;
{ 16 量化（最近邻 0..15 + 极性覆写；APolarityDark=True=暗背景） }
function ThemeQuantize16(const C: TColor; APolarityDark: Boolean): TColor;
{ 链（True 直通 / 256 经 256 / 16+Unknown 经 16；非 RGB 直通） }
function ThemeQuantizeColor(const C: TColor; ALevel: TTermColorLevel;
  APolarityDark: Boolean): TColor;
{ 整主题量化（门关原样返回；经当前主题逐字段，不硬编码） }
function ThemeQuantizeTheme(const T: TTuiTheme; ALevel: TTermColorLevel;
  APolarityDark: Boolean): TTuiTheme;
{ OSC11 极性（True=暗背景；解析失败回 True=暗，保持既有视觉） }
function ThemePolarityFromOsc11(const AOsc11Hex: string): Boolean;
{ OSC11 自适应（解析成功则 Bg 取终端实测值，否则原样；经当前主题） }
function ThemeAdaptBgFromOsc11(const T: TTuiTheme;
  const AOsc11Hex: string): TTuiTheme;
{ OSC12 光标（解析成功取终端值，否则取当前主题 Primary；经当前主题） }
function ThemeCursorFromOsc12(const T: TTuiTheme;
  const AOsc12Hex: string): TColor;

{ T7 auto 跟随 + 用户覆写 + 实时预览（只增；既有 5 主题 token 不动）。
  对照 grok terminal_default（借 OSC11 极性跟随思想，拒 ratatui 类型）+
  opencode（借 token 经当前主题取色）。
  auto 极性唯一信号为 OSC11（Probe 无关：键盘/OSC/色数只影响量化与降级，
  不影响 hue 选择；且 terminal↔theme 双向 interface uses 在 FPC 下成环，
  故本函数只取 OSC11 hex，Probe→主题组合由调用方完成，见 CONTRACT §18）。 }
function TuiThemeAuto(const AOsc11Hex: string): TTuiThemeId;

type
  { 用户覆写三字段（toFg 映射 Text；纯函数，无全局可变槽） }
  TTuiThemeField = (toBg, toFg, toPrimary);
  TTuiThemeOverride = record
    Field: TTuiThemeField;
    Value: TColor;
  end;

function TuiThemeApplyOverrides(const ABase: TTuiTheme;
  const AOverrides: array of TTuiThemeOverride): TTuiTheme;
{ 实时预览一行（Bg/Fg/Primary hex；hex 经 core ColorToHex——禁 SysUtils
  IntToHex，见实现注释；索引/复位色亦有确定串，纯函数）。 }
function TuiThemePreviewText(const ATheme: TTuiTheme): string;
{ G20 /theme 别名（主题侧纯面；picker 装配见 ROADMAP P2-165，modal 禁碰）。
  稳定小写名 + 大小写/连字符/下划线/空格容忍 + 短名；空/未知/auto 回 False
  （auto 非具体主题，由调用方经 TuiThemeAuto 解析，不存盘为 Id）。 }
function TuiThemeName(AId: TTuiThemeId): string;
function TuiThemeIdOfAlias(const AName: string; out AId: TTuiThemeId): Boolean;
{ P2-165：选择器枚举面（顺序 = 枚举顺序；picker 与 /theme list 共用）。
  Count/At/IndexOf 是纯索引运算；Description 是菜单一行说明。 }
function TuiThemeCount: Integer; inline;
function TuiThemeAt(AIndex: Integer): TTuiThemeId;
function TuiThemeIndexOf(AId: TTuiThemeId): Integer;
function TuiThemeDescription(AId: TTuiThemeId): string;
{ G20 QuantGate 告警阶段纯文本（真彩回空；256/16/Unknown 回弱终端告警串；
  只产文本，渲染不变；强制阶段等 G26 后补刀）。 }
function ThemeQuantAlertText(ALevel: TTermColorLevel): string;
{ QuantGate 两阶段版号（只读上报 CODE888_TUI_QUANT_ROLLOUT；0=关=原样返回，
  非零预留告警→强制；默认仍关，见 CONTRACT §18）。 }
function ThemeQuantStage: Integer;

implementation

uses
  nextpas.core.tui.cell;

function Rgb01(const R, G, B: Byte): TColor; inline;
begin
  Result := RgbColor(R, G, B);
end;

{ 共享语义色常量（复用度：三主题共用 Warn/Err 减少重复） }
const
  kSharedWarnRgb: array[0..2] of Byte = ($F7, $CA, $75);
  kSharedErrRgb: array[0..2] of Byte = ($F7, $7D, $7D);
  kSharedOkRgb: array[0..2] of Byte = ($8A, $E6, $9A);

function SharedWarn: TColor; inline;
begin
  Result := Rgb01(kSharedWarnRgb[0], kSharedWarnRgb[1], kSharedWarnRgb[2]);
end;

function SharedErr: TColor; inline;
begin
  Result := Rgb01(kSharedErrRgb[0], kSharedErrRgb[1], kSharedErrRgb[2]);
end;

function SharedOk: TColor; inline;
begin
  Result := Rgb01(kSharedOkRgb[0], kSharedOkRgb[1], kSharedOkRgb[2]);
end;

{ Lift 等距 helper：基于 Bg 亮度等距生成 Hover/Selection（五主题共享对比阶，高级感）
  当前五主题手工校色以贴 WCAG 最小值，预留等距原语供未来第 6 hue 复用。 }
function Lifted(const Bg: TColor; DeltaByte: Byte): TColor; inline;
var
  R, G, B: Byte;
begin
  R := Bg.R;
  G := Bg.G;
  B := Bg.B;
  { 等距提亮：每通道 +Delta，clamp 255，保证 RelativeLuminance 差值等距 }
  if R <= 255 - DeltaByte then Inc(R, DeltaByte) else R := 255;
  if G <= 255 - DeltaByte then Inc(G, DeltaByte) else G := 255;
  if B <= 255 - DeltaByte then Inc(B, DeltaByte) else B := 255;
  Result := Rgb01(R, G, B);
end;

function SynStyle(const AFg: TColor; ABold, AItalic, AUnderline: Boolean): TTuiSyntaxStyle; inline;
begin
  Result.Fg := AFg;
  Result.Bold := ABold;
  Result.Italic := AItalic;
  Result.Underline := AUnderline;
end;

{ E3-T8：token 属性表单源（五主题共用一套字重口径，仅 Fg 取各自 token 色）。
  可读性理由：kw/type 加粗给语法骨架以非色彩权重（弱终端/色觉差异仍可辨）；
  comment 斜体与代码正文分层（不占 fg 色阶，注释仍是最弱前景）；
  string/number/operator/text 保持常规——色相与对比门已区分，再叠字重会
  打乱等宽代码的列节奏；added/removed 保持常规，增删语义由 +/- 形态
  + Ok/Err 色承载（见 ThemeValidate R38 注）。 }
procedure FillSyntaxPalette(var T: TTuiTheme);
begin
  T.SyntaxPalette[tkKeyword]  := SynStyle(T.Primary, True, False, False);
  T.SyntaxPalette[tkString]   := SynStyle(T.Ok, False, False, False);
  T.SyntaxPalette[tkComment]  := SynStyle(T.Dim, False, True, False);
  T.SyntaxPalette[tkNumber]   := SynStyle(T.Warn, False, False, False);
  T.SyntaxPalette[tkType]     := SynStyle(T.Info, True, False, False);
  T.SyntaxPalette[tkOperator] := SynStyle(T.Soft, False, False, False);
  T.SyntaxPalette[tkText]     := SynStyle(T.Text, False, False, False);
  T.SyntaxPalette[tkAdded]    := SynStyle(T.Ok, False, False, False);
  T.SyntaxPalette[tkRemoved]  := SynStyle(T.Err, False, False, False);
end;

function TuiThemeBuild(AId: TTuiThemeId): TTuiTheme;
begin
  Result := Default(TTuiTheme);
  case AId of
    ttGrokNight:
      begin
        Result.Primary      := Rgb01($C4, $A0, $FF);   { 品红 accent }
        Result.Secondary    := Rgb01($8B, $72, $C0);
        Result.Bg           := Rgb01($18, $17, $1E);   { 中性暗底 }
        Result.Text         := Rgb01($E6, $E1, $F5);
        Result.Soft         := Rgb01($B2, $AD, $CC);   { 提亮 0.008 → 余量≥1.10 }
        Result.Accent       := Rgb01($FF, $79, $C6);   { 品红粉，区别于 Primary }
        Result.Ok           := SharedOk;   { 复用：提亮 +0.012 → string-number余量 }
        Result.Warn         := SharedWarn; { 复用：提亮 → 语义互区分余量 }
        Result.Err          := SharedErr;
        Result.Info         := Rgb01($4E, $B6, $E6);   { 加深 0.01 → type-operator余量 }
        Result.Link        := Result.Info;
        Result.Border       := Rgb01($5E, $5A, $72);
        Result.Line         := Rgb01($26, $25, $30);
        Result.Rail         := Rgb01($3C, $3A, $4C);
        Result.Selection    := Rgb01($2E, $2C, $3E);   { +0.002 → Hover-Selection 1.08余量 }
        Result.Hover        := Rgb01($40, $3E, $52);   { +0.004 → lift 0.020余量 }
        Result.Disabled     := Rgb01($3A, $39, $47);
        Result.Surface      := Rgb01($4E, $4C, $5C);
        Result.RowFocus     := Rgb01($44, $41, $55);
        Result.Dim          := Rgb01($6E, $69, $8A);
        Result.Popup.Background := Rgb01($0F, $0E, $15);
        Result.Popup.Border := Result.Primary;
        Result.Popup.Title  := Result.Text;
        Result.Popup.Text   := Result.Text;
        Result.Popup.ButtonNormal   := Result.Dim;
        Result.Popup.ButtonSelected := Result.Primary;
      end;
    ttObsidian:
      begin
        Result.Primary      := Rgb01($7D, $D3, $FC);   { 蓝 accent }
        Result.Secondary    := Rgb01($5B, $8F, $B5);
        Result.Bg           := Rgb01($1A, $1D, $23);
        Result.Text         := Rgb01($E2, $E8, $F0);
        Result.Soft         := Rgb01($A8, $B8, $C8);   { 提亮 → operator余量 }
        Result.Accent       := Rgb01($FF, $79, $C6);   { 品红，区别于 Primary： pri-acc 1.12 复用 }
        Result.Ok           := SharedOk;   { 复用 }
        Result.Warn         := SharedWarn; { 复用 }
        Result.Err          := SharedErr;  { 复用 }
        Result.Info         := Rgb01($4A, $B4, $E6);   { 加深 }
        Result.Link        := Result.Info;
        Result.Border       := Rgb01($56, $5F, $6E);
        Result.Line         := Rgb01($28, $2C, $36);
        Result.Rail         := Rgb01($3E, $44, $54);
        Result.Selection    := Rgb01($2C, $32, $42);   { +0.002 }
        Result.Hover        := Rgb01($3A, $43, $52);   { +0.004 }
        Result.Disabled     := Rgb01($30, $35, $3F);
        Result.Surface      := Rgb01($49, $4F, $5B);
        Result.RowFocus     := Rgb01($3E, $45, $54);
        Result.Dim          := Rgb01($65, $72, $84);
        Result.Popup.Background := Rgb01($12, $14, $1A);
        Result.Popup.Border := Result.Primary;
        Result.Popup.Title  := Result.Text;
        Result.Popup.Text   := Result.Text;
        Result.Popup.ButtonNormal   := Result.Dim;
        Result.Popup.ButtonSelected := Result.Primary;
      end;
    ttAtelier:
      begin
        Result.Primary      := Rgb01($E0, $B0, $78);   { 暖棕 accent }
        Result.Secondary    := Rgb01($A8, $82, $5C);
        Result.Bg           := Rgb01($22, $1C, $16);
        Result.Text         := Rgb01($F2, $E7, $D8);
        Result.Soft         := Rgb01($CC, $BE, $B0);   { 提亮 }
        Result.Accent       := Rgb01($7D, $D3, $FC);   { 蓝，区别于 Primary }
        Result.Ok           := SharedOk;   { 复用 }
        Result.Warn         := SharedWarn; { 复用 }
        Result.Err          := SharedErr;  { 复用 }
        Result.Info         := Rgb01($4E, $B6, $E6);
        Result.Link        := Result.Info;
        Result.Border       := Rgb01($68, $5C, $4C);
        Result.Line         := Rgb01($30, $2A, $24);
        Result.Rail         := Rgb01($4A, $40, $34);
        Result.Selection    := Rgb01($3A, $31, $26);   { +0.002 }
        Result.Hover        := Rgb01($48, $3E, $32);   { +0.004 }
        Result.Disabled     := Rgb01($3A, $32, $28);
        Result.Surface      := Rgb01($59, $4D, $41);
        Result.RowFocus     := Rgb01($51, $43, $34);
        Result.Dim          := Rgb01($86, $76, $62);
        Result.Popup.Background := Rgb01($16, $12, $10);
        Result.Popup.Border := Result.Primary;
        Result.Popup.Title  := Result.Text;
        Result.Popup.Text   := Result.Text;
        Result.Popup.ButtonNormal   := Result.Dim;
        Result.Popup.ButtonSelected := Result.Primary;
      end;
    ttCatppuccinMocha:
      begin
        Result.Primary      := Rgb01($CB, $A6, $F7);   { mauve }
        Result.Secondary    := Rgb01($89, $B4, $FA);   { blue }
        Result.Bg           := Rgb01($1E, $1E, $2E);   { base }
        Result.Text         := Rgb01($CD, $D6, $F4);
        Result.Soft         := Rgb01($C0, $C8, $E0);   { 提亮 0.006 }
        Result.Accent       := Rgb01($F5, $C2, $E7);   { pink }
        Result.Ok           := Rgb01($A6, $E3, $A1);   { green }
        Result.Warn         := Rgb01($F9, $E2, $AF);   { yellow }
        Result.Err          := Rgb01($F3, $8B, $A8);   { red }
        Result.Info         := Rgb01($89, $DC, $EB);   { sky }
        Result.Link        := Result.Info;
        Result.Border       := Rgb01($5C, $5E, $71);   { surface1 }
        Result.Line         := Rgb01($2C, $2C, $40);
        Result.Rail         := Rgb01($42, $42, $5C);
        Result.Selection    := Rgb01($33, $34, $48);   { +0.002 }
        Result.Hover        := Rgb01($47, $4A, $5E);   { +0.004 }
        Result.Disabled     := Rgb01($2C, $2D, $3D);
        Result.Surface      := Rgb01($4D, $4F, $62);   { surface1（比 base 亮 ≥0.025） }
        Result.RowFocus     := Rgb01($58, $5B, $70);   { overlay0（≥0.045） }
        Result.Dim          := Rgb01($6C, $70, $86);   { overlay0 }
        Result.Popup.Background := Rgb01($18, $18, $25);
        Result.Popup.Border := Result.Primary;
        Result.Popup.Title  := Result.Text;
        Result.Popup.Text   := Result.Text;
        Result.Popup.ButtonNormal   := Result.Dim;
        Result.Popup.ButtonSelected := Result.Primary;
      end;
    ttTokyoNight:
      begin
        Result.Primary      := Rgb01($7A, $A2, $F7);   { blue }
        Result.Secondary    := Rgb01($BB, $9A, $F7);   { purple }
        Result.Bg           := Rgb01($1A, $1B, $26);
        Result.Text         := Rgb01($C0, $CA, $F5);
        Result.Soft         := Rgb01($B0, $B9, $DE);   { 提亮 }
        Result.Accent       := Rgb01($73, $DA, $CA);   { teal }
        Result.Ok           := Rgb01($9E, $CE, $6A);   { green }
        Result.Warn         := Rgb01($E0, $AF, $68);   { yellow }
        Result.Err          := Rgb01($F7, $76, $8E);   { red }
        Result.Info         := Rgb01($7D, $CF, $FF);   { cyan 加亮 0.006 }
        Result.Link        := Result.Info;
        Result.Border       := Rgb01($56, $5D, $7D);
        Result.Line         := Rgb01($28, $2D, $42);
        Result.Rail         := Rgb01($3E, $44, $60);
        Result.Selection    := Rgb01($2B, $30, $46);   { +0.002 }
        Result.Hover        := Rgb01($32, $38, $4E);   { +0.004 }
        Result.Disabled     := Rgb01($2B, $2F, $3D);
        Result.Surface      := Rgb01($48, $4E, $65);   { 比 bg 亮 ≥0.025 }
        Result.RowFocus     := Rgb01($41, $48, $70);   { 比 bg 亮 ≥0.045 }
        Result.Dim          := Rgb01($5F, $68, $97);   { comment（提亮过 3.0 门限） }
        Result.Popup.Background := Rgb01($13, $14, $1E);
        Result.Popup.Border := Result.Primary;
        Result.Popup.Title  := Result.Text;
        Result.Popup.Text   := Result.Text;
        Result.Popup.ButtonNormal   := Result.Dim;
        Result.Popup.ButtonSelected := Result.Primary;
      end;
  end;
  FillSyntaxPalette(Result);
  { Popup 滚动条复用：5 主题统一 Dim/Primary（DRY，新增 hue 零遗漏） }
  Result.Popup.Scrollbar := Result.Dim;
  Result.Popup.ScrollbarThumb := Result.Primary;
end;

function ThemeStyleText(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Text);
end;

function ThemeStyleSoft(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Soft);
end;

function ThemeStyleDim(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Dim);
end;

function ThemeStyleSurface(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Text, T.Surface);
end;

function ThemeStyleFocus(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Bg, T.Primary);
end;

function ThemeStyleBorder(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Border);
end;

function ThemeStyleLine(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Line);
end;

function ThemeStyleRail(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Rail);
end;

function ThemeStylePrimary(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Primary);
end;

function ThemeStyleAccent(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Accent);
end;

function ThemeStyleOk(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Ok);
end;

function ThemeStyleWarn(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Warn);
end;

function ThemeStyleErr(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Err);
end;

function ThemeStyleInfo(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Info);
end;

function ThemeStyleLink(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Link);
end;

function ThemeStyleHover(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Text, T.Hover);
end;

function ThemeStyleSelection(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Text, T.Selection);
end;

function ThemeStyleFindMatch(const T: TTuiTheme): TStyle;
begin
  { 只设底：`TBuffer.SetStyle` 的 partial 语义下前景/属性保持 token 色
    （轻 tint 不吞语法高亮）。 }
  Result := StyleBg(T.Surface);
end;

function ThemeStyleFindCurrent(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Bg, T.Primary);
end;

function ThemeStyleCurrentRow(const T: TTuiTheme): TStyle;
begin
  { Fg 保持正文色：底色换 RowFocus，token 色与属性照常叠加（行服务把本式
    并入基底后写文本，选区反色再叠其上——当前行 tint 永不覆盖选区）。 }
  Result := StyleFgBg(T.Text, T.RowFocus);
end;

function ThemeStyleFenceTint(const T: TTuiTheme): TStyle;
begin
  { 只设底：围栏行文本保持原 token 色，轻 tint 标出「这是围栏行」。 }
  Result := StyleBg(T.Line);
end;

function ThemeStyleChangeMark(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Info);
end;

function ThemeStyleGuide(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Rail);
end;

function ThemeStyleWhitespace(const T: TTuiTheme): TStyle;
begin
  Result := StyleFg(T.Disabled);
end;

function ThemeStyleBracketMatch(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Bg, T.Warn);
end;

function ThemeStylePopupText(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Popup.Text, T.Popup.Background);
end;

function ThemeStylePopupTitle(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Popup.Title, T.Popup.Background);
end;

function ThemeStylePopupButton(ASelected: Boolean; const T: TTuiTheme): TStyle;
begin
  if ASelected then
    Result := StyleFgBg(T.Popup.ButtonSelected, T.Popup.Background)
  else
    Result := StyleFgBg(T.Popup.ButtonNormal, T.Popup.Background);
end;

function ThemeStylePopupScrollbar(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Popup.Scrollbar, T.Popup.Background);
end;

function ThemeStylePopupThumb(const T: TTuiTheme): TStyle;
begin
  Result := StyleFgBg(T.Popup.ScrollbarThumb, T.Popup.Background);
end;

function RelativeLuminance(const C: TColor): Double;
var
  R, G, B: Double;
  Line: function(X: Double): Double;
begin
  { 非 RGB（indexed/reset）→ 按中灰近似 }
  if C.Kind <> ckRgb then
    Exit(0.5);
  R := C.R / 255.0;
  G := C.G / 255.0;
  B := C.B / 255.0;
  Line := function(X: Double): Double
    begin
      if X <= 0.04045 then
        Result := X / 12.92
      else
        Result := Power((X + 0.055) / 1.055, 2.4);
    end;
  R := Line(R);
  G := Line(G);
  B := Line(B);
  Result := 0.2126 * R + 0.7152 * G + 0.0722 * B;
end;

function ContrastRatio(const A, B: TColor): Double;
var
  LA, LB, Hi, Lo: Double;
begin
  LA := RelativeLuminance(A);
  LB := RelativeLuminance(B);
  if LA >= LB then
  begin
    Hi := LA;
    Lo := LB;
  end
  else
  begin
    Hi := LB;
    Lo := LA;
  end;
  Result := (Hi + 0.05) / (Lo + 0.05);
end;

const
  kEps = CODE888_TUI_THEME_EPS;

function ThemeValidate(const T: TTuiTheme): string;
var
  LBg, LPopupBg: Double;
  { 同基准对比缓存版（Bg/PopupBg 亮度各算一次；公式与 ContrastRatio 同构） }
  function RatioCached(const A: TColor; ACached: Double): Double;
  var
    LA, Hi, Lo: Double;
  begin
    LA := RelativeLuminance(A);
    if LA >= ACached then
    begin
      Hi := LA;
      Lo := ACached;
    end
    else
    begin
      Hi := ACached;
      Lo := LA;
    end;
    Result := (Hi + 0.05) / (Lo + 0.05);
  end;
begin
  Result := '';
  LBg := RelativeLuminance(T.Bg);
  LPopupBg := RelativeLuminance(T.Popup.Background);
  { Surface/RowFocus 基础阈（ThemeValidate 0.025/0.045 hard）与 Workbench 阈（0.060/0.030 hard）双轨：前者保最小面板可见，后者保工作台 6%/3% 分隔 }
  { Surface 对比度预留 ≥ +0.025（相对 Bg）— hard（基础；单源 CODE888_TUI_THEME_SURFACE_DELTA） }
  if RelativeLuminance(T.Surface) - LBg + kEps < CODE888_TUI_THEME_SURFACE_DELTA then
    Result := Result + 'surface contrast too low; ';
  { RowFocus 对比度预留 ≥ +0.045 — hard（基础；单源 CODE888_TUI_THEME_ROWFOCUS_DELTA） }
  if RelativeLuminance(T.RowFocus) - LBg + kEps < CODE888_TUI_THEME_ROWFOCUS_DELTA then
    Result := Result + 'row-focus contrast too low; ';
  { Dim 与 Bg 对比度 ≥ 3.0（标签可读）— hard }
  if RatioCached(T.Dim, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'dim text not readable (ratio<3.0); ';
  { Link 与 Bg 对比度 ≥ 3.0 — hard }
  if RatioCached(T.Link, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'link not readable (ratio<3.0); ';
  { 语法色极性安全（UX §2.3）：非文本 token 前景与 Bg 对比度 ≥ 3.0 — hard }
  if RatioCached(T.SyntaxPalette[tkKeyword].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax keyword not readable; ';
  if RatioCached(T.SyntaxPalette[tkString].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax string not readable; ';
  if RatioCached(T.SyntaxPalette[tkComment].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax comment not readable; ';
  if RatioCached(T.SyntaxPalette[tkNumber].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax number not readable; ';
  if RatioCached(T.SyntaxPalette[tkType].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax type not readable; ';
  if RatioCached(T.SyntaxPalette[tkOperator].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax operator not readable; ';
  if RatioCached(T.SyntaxPalette[tkText].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax text not readable; ';
  { R38：语法色极性安全扩到 diff 行级角色（tkAdded/tkRemoved）。只查 vs-Bg
    可读性；**不设** added↔removed 互区分门——(a) 等亮度绿/红是主流编辑器
    规范（增删语义由行首 `+`/`-` 形态承载，色彩只作辅助）；(b) 五主题实测
    ok/err 互比 1.45–1.69，均低于语法互区分 2.0 档，任何 ≥2.0 门都会误伤
    合理主题（GrokNight/Obsidian/Atelier 1.69、Catppuccin 1.56、TokyoNight
    1.45；ok/bg 9.35–11.75、err/bg 6.46–7.08 远过 3.0 门）。 }
  if RatioCached(T.SyntaxPalette[tkAdded].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax added not readable; ';
  if RatioCached(T.SyntaxPalette[tkRemoved].Fg, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax removed not readable; ';
  { 弹窗可读性：Popup.Text/Title/Border/Scrollbar vs Popup.Background ≥3.0 — hard }
  if RatioCached(T.Popup.Text, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup text not readable; ';
  if RatioCached(T.Popup.Title, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup title not readable; ';
  if RatioCached(T.Popup.Border, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup border not readable; ';
  if RatioCached(T.Popup.Scrollbar, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup scrollbar not readable; ';
  { 语义色可读性：Ok/Warn/Err/Info vs Bg ≥3.0 — hard }
  if RatioCached(T.Ok, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'ok not readable; ';
  if RatioCached(T.Warn, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'warn not readable; ';
  if RatioCached(T.Err, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'err not readable; ';
  if RatioCached(T.Info, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'info not readable; ';
  { 弹窗按钮可辨识：Popup.ButtonNormal/Selected vs Popup.Background ≥3.0 — hard }
  if RatioCached(T.Popup.ButtonNormal, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup button not readable; ';
  if RatioCached(T.Popup.ButtonSelected, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup selected not readable; ';
  if RatioCached(T.Popup.ScrollbarThumb, LPopupBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'popup thumb not readable; ';
  if RatioCached(T.Primary, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'primary not readable; ';
  if RatioCached(T.Secondary, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'secondary not readable; ';
  if RatioCached(T.Accent, LBg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'accent not readable; ';
  { popup thumb vs scrollbar 1.5 — hard }
  if ContrastRatio(T.Popup.ScrollbarThumb, T.Popup.Scrollbar) + kEps < CODE888_TUI_THEME_POPUP_THUMB then
    Result := Result + 'popup thumb vs scrollbar too close; ';
  { 弱线/轮次轨：装饰性可见即可 — hard（lift>0，非 3.0 可读门） }
  if RelativeLuminance(T.Line) - LBg + kEps < CODE888_TUI_THEME_LINE_DELTA then
    Result := Result + 'line not visible over bg; ';
  if RelativeLuminance(T.Rail) - LBg + kEps < CODE888_TUI_THEME_RAIL_DELTA then
    Result := Result + 'rail not visible over bg; ';
  if RatioCached(T.Rail, LBg) + kEps < CODE888_TUI_THEME_RAIL_CONTRAST_MIN then
    Result := Result + 'rail vs bg too close; ';
  if ContrastRatio(T.Primary, T.Rail) + kEps < CODE888_TUI_THEME_RAIL_ACTIVE_DISTINCT then
    Result := Result + 'rail active vs idle too close; ';
  { text vs soft 1.15 — hard }
  if ContrastRatio(T.Text, T.Soft) + kEps < CODE888_TUI_THEME_TEXT_SOFT then
    Result := Result + 'text vs soft too close; ';
  { 语法互区分硬门：与 comment 的区分 — hard（Atelier type-comment 1.91 收敛） }
  if ContrastRatio(T.SyntaxPalette[tkKeyword].Fg, T.SyntaxPalette[tkComment].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_KW_COMMENT then
    Result := Result + 'syntax keyword vs comment too close; ';
  if ContrastRatio(T.SyntaxPalette[tkString].Fg, T.SyntaxPalette[tkComment].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_STR_COMMENT then
    Result := Result + 'syntax string vs comment too close; ';
  if ContrastRatio(T.SyntaxPalette[tkNumber].Fg, T.SyntaxPalette[tkComment].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_NUMBER_COMMENT then
    Result := Result + 'syntax number vs comment too close; ';
  if ContrastRatio(T.SyntaxPalette[tkType].Fg, T.SyntaxPalette[tkComment].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_TYPE_COMMENT then
    Result := Result + 'syntax type vs comment too close; ';
  if ContrastRatio(T.SyntaxPalette[tkOperator].Fg, T.SyntaxPalette[tkComment].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_KW_COMMENT then
    Result := Result + 'syntax operator vs comment too close; ';
  if ContrastRatio(T.SyntaxPalette[tkText].Fg, T.SyntaxPalette[tkComment].Fg) + kEps < CODE888_TUI_THEME_CONTRAST_MIN then
    Result := Result + 'syntax text vs comment too close; ';
  { 语法互区分硬门：operator-text 1.14 / keyword-text 1.30 / type-number 1.15 / type-text 1.06 / string-operator 1.05 / number-text 1.13 — hard；单源 CODE888_TUI_THEME_SYNTAX_* }
  if ContrastRatio(T.SyntaxPalette[tkOperator].Fg, T.SyntaxPalette[tkText].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_OP_TEXT then
    Result := Result + 'syntax operator vs text too close; ';
  if ContrastRatio(T.SyntaxPalette[tkKeyword].Fg, T.SyntaxPalette[tkText].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_KW_TEXT then
    Result := Result + 'syntax keyword vs text too close; ';
  if ContrastRatio(T.SyntaxPalette[tkType].Fg, T.SyntaxPalette[tkNumber].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_TYPE_NUMBER then
    Result := Result + 'syntax type vs number too close; ';
  if ContrastRatio(T.SyntaxPalette[tkType].Fg, T.SyntaxPalette[tkText].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_TYPE_TEXT then
    Result := Result + 'syntax type vs text too close; ';
  if ContrastRatio(T.SyntaxPalette[tkString].Fg, T.SyntaxPalette[tkOperator].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_STRING_OP then
    Result := Result + 'syntax string vs operator too close; ';
  if ContrastRatio(T.SyntaxPalette[tkNumber].Fg, T.SyntaxPalette[tkText].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_NUMBER_TEXT then
    Result := Result + 'syntax number vs text too close; ';
  { T03 语法互区分硬门：收敛阈（实测 minima *0.99）— hard；单源 CODE888_TUI_THEME_SYNTAX_* }
  if ContrastRatio(T.SyntaxPalette[tkKeyword].Fg, T.SyntaxPalette[tkType].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_KW_TYPE then
    Result := Result + 'syntax keyword vs type too close; ';
  if ContrastRatio(T.SyntaxPalette[tkString].Fg, T.SyntaxPalette[tkType].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_STR_TYPE then
    Result := Result + 'syntax string vs type too close; ';
  if ContrastRatio(T.SyntaxPalette[tkType].Fg, T.SyntaxPalette[tkOperator].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_TYPE_OP then
    Result := Result + 'syntax type vs operator too close; ';
  { T03 新增缺3：keyword-string / keyword-number / number-operator — hard；单源 CODE888_TUI_THEME_SYNTAX_* }
  if ContrastRatio(T.SyntaxPalette[tkKeyword].Fg, T.SyntaxPalette[tkString].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_KW_STRING then
    Result := Result + 'syntax keyword vs string too close; ';
  if ContrastRatio(T.SyntaxPalette[tkKeyword].Fg, T.SyntaxPalette[tkNumber].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_KW_NUMBER then
    Result := Result + 'syntax keyword vs number too close; ';
  if ContrastRatio(T.SyntaxPalette[tkNumber].Fg, T.SyntaxPalette[tkOperator].Fg) + kEps < CODE888_TUI_THEME_SYNTAX_NUMBER_OP then
    Result := Result + 'syntax number vs operator too close; ';
  { T04 语义分级硬门：Primary/Secondary/Accent互区分 — hard（实测收敛）；单源 CODE888_TUI_THEME_SEMANTIC_* }
  if ContrastRatio(T.Primary, T.Secondary) + kEps < CODE888_TUI_THEME_SEMANTIC_PRIMARY_SECONDARY then
    Result := Result + 'primary vs secondary too close; ';
  if ContrastRatio(T.Primary, T.Accent) + kEps < CODE888_TUI_THEME_SEMANTIC_PRIMARY_ACCENT then
    Result := Result + 'primary vs accent too close; ';
  if ContrastRatio(T.Secondary, T.Accent) + kEps < CODE888_TUI_THEME_SEMANTIC_SECONDARY_ACCENT then
    Result := Result + 'secondary vs accent too close; ';
  { 工作台硬门：surface 6% / border 3% / text 7:1 / soft 4.5:1 — hard；单源 CODE888_TUI_THEME_WORKBENCH_* }
  if RelativeLuminance(T.Surface) - LBg + kEps < CODE888_TUI_THEME_WORKBENCH_SURFACE then
    Result := Result + 'workbench surface lift <6%; ';
  if RelativeLuminance(T.Border) - RelativeLuminance(T.Surface) + kEps < CODE888_TUI_THEME_WORKBENCH_BORDER then
    Result := Result + 'workbench border lift <3%; ';
  if RatioCached(T.Text, LBg) + kEps < CODE888_TUI_THEME_WORKBENCH_TEXT then
    Result := Result + 'workbench text <7:1; ';
  if RatioCached(T.Soft, LBg) + kEps < CODE888_TUI_THEME_WORKBENCH_SOFT then
    Result := Result + 'workbench soft <4.5:1; ';
end;

function ThemeValidateWarn(const T: TTuiTheme): string;
begin
  Result := '';
  { T02 薄余量 warn（实测收敛：1.005-1.02；单源 CODE888_TUI_THEME_WARN_*） }
  if ContrastRatio(T.SyntaxPalette[tkString].Fg, T.SyntaxPalette[tkNumber].Fg) + kEps < CODE888_TUI_THEME_WARN_1_01 then
    Result := Result + 'syntax string vs number too close; ';
  if ContrastRatio(T.SyntaxPalette[tkKeyword].Fg, T.SyntaxPalette[tkOperator].Fg) + kEps < CODE888_TUI_THEME_WARN_1_005 then
    Result := Result + 'syntax keyword vs operator too close; ';
  if ContrastRatio(T.SyntaxPalette[tkString].Fg, T.SyntaxPalette[tkText].Fg) + kEps < CODE888_TUI_THEME_WARN_1_02 then
    Result := Result + 'syntax string vs text too close; ';
  if ContrastRatio(T.Primary, T.Ok) + kEps < CODE888_TUI_THEME_WARN_1_05 then
    Result := Result + 'primary vs ok too close; ';
  if ContrastRatio(T.Ok, T.Warn) + kEps < CODE888_TUI_THEME_WARN_1_01 then
    Result := Result + 'ok vs warn too close; ';
  { T04 语义其余互区分 warn（实测收敛：极小值+0.01；单源 CODE888_TUI_THEME_WARN_*） }
  if ContrastRatio(T.Primary, T.Warn) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'primary vs warn too close; ';
  if ContrastRatio(T.Primary, T.Err) + kEps < CODE888_TUI_THEME_WARN_1_04 then
    Result := Result + 'primary vs err too close; ';
  if ContrastRatio(T.Primary, T.Info) + kEps < CODE888_TUI_THEME_WARN_1_06 then
    Result := Result + 'primary vs info too close; ';
  if ContrastRatio(T.Secondary, T.Ok) + kEps < CODE888_TUI_THEME_WARN_1_03 then
    Result := Result + 'secondary vs ok too close; ';
  if ContrastRatio(T.Secondary, T.Warn) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'secondary vs warn too close; ';
  if ContrastRatio(T.Secondary, T.Err) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'secondary vs err too close; ';
  if ContrastRatio(T.Secondary, T.Info) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'secondary vs info too close; ';
  if ContrastRatio(T.Accent, T.Ok) + kEps < CODE888_TUI_THEME_WARN_1_02 then
    Result := Result + 'accent vs ok too close; ';
  if ContrastRatio(T.Accent, T.Warn) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'accent vs warn too close; ';
  if ContrastRatio(T.Accent, T.Err) + kEps < CODE888_TUI_THEME_WARN_1_07 then
    Result := Result + 'accent vs err too close; ';
  if ContrastRatio(T.Accent, T.Info) + kEps < CODE888_TUI_THEME_WARN_1_01 then
    Result := Result + 'accent vs info too close; ';
  if ContrastRatio(T.Ok, T.Err) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'ok vs err too close; ';
  if ContrastRatio(T.Ok, T.Info) + kEps < CODE888_TUI_THEME_WARN_1_04 then
    Result := Result + 'ok vs info too close; ';
  if ContrastRatio(T.Err, T.Info) + kEps < CODE888_TUI_THEME_WARN_1_08 then
    Result := Result + 'err vs info too close; ';
  { 保留经验阈 warn（阈精确到0.01；单源 CODE888_TUI_THEME_WARN_*）：Warn-Err 1.32 / Info-Warn 1.16 }
  if ContrastRatio(T.Warn, T.Err) + kEps < CODE888_TUI_THEME_WARN_1_32 then
    Result := Result + 'warn vs err too close; ';
  if ContrastRatio(T.Info, T.Warn) + kEps < CODE888_TUI_THEME_WARN_1_16 then
    Result := Result + 'info vs warn too close; ';
  { T05 交互 warn：Hover/Selection/Disabled/PopupBg 亮度差（单源 CODE888_TUI_THEME_*_DELTA，精确0.01） }
  if RelativeLuminance(T.Hover) - RelativeLuminance(T.Bg) + kEps < CODE888_TUI_THEME_HOVER_DELTA then
    Result := Result + 'hover lift <2%; ';
  if RelativeLuminance(T.Selection) - RelativeLuminance(T.Bg) + kEps < CODE888_TUI_THEME_SELECTION_DELTA then
    Result := Result + 'selection lift <1.5%; ';
  if RelativeLuminance(T.Disabled) - RelativeLuminance(T.Bg) + kEps < CODE888_TUI_THEME_DISABLED_DELTA then
    Result := Result + 'disabled lift <1%; ';
  if RelativeLuminance(T.Bg) - RelativeLuminance(T.Popup.Background) + kEps < CODE888_TUI_THEME_POPUP_BG_DELTA then
    Result := Result + 'popup background lift <0.3%; ';
  { T05 交互互区分 warn（实测收敛；单源 CODE888_TUI_THEME_HOVER_SELECTION/SELECTION_DISABLED） }
  if ContrastRatio(T.Hover, T.Selection) + kEps < CODE888_TUI_THEME_HOVER_SELECTION then
    Result := Result + 'hover vs selection too close; ';
  if ContrastRatio(T.Hover, T.Disabled) + kEps < CODE888_TUI_THEME_HOVER_SELECTION then
    Result := Result + 'hover vs disabled too close; ';
  if ContrastRatio(T.Selection, T.Disabled) + kEps < CODE888_TUI_THEME_SELECTION_DISABLED then
    Result := Result + 'selection vs disabled too close; ';
end;

function ThemeValidateAll(const T: TTuiTheme): string;
begin
  Result := ThemeValidate(T) + ThemeValidateWarn(T);
end;

{ ── K14 量化链 ── }

var
  GThemeQuantGate: Boolean = False;

function ThemeQuantGateEnabled: Boolean;
begin
  Result := GThemeQuantGate;
end;

procedure SetThemeQuantGate(AValue: Boolean);
begin
  GThemeQuantGate := AValue;
end;

function ThemeColorLevelForTerm(const ATerm: string;
  AColorCount: Integer): TTermColorLevel;
var
  L: string;
  I: Integer;
begin
  L := '';
  for I := 1 to Length(ATerm) do
  begin
    if (ATerm[I] >= 'A') and (ATerm[I] <= 'Z') then
      L := L + Chr(Ord(ATerm[I]) + 32)
    else
      L := L + ATerm[I];
  end;
  if (Pos('truecolor', L) > 0) or (Pos('24bit', L) > 0) or
    (Pos('direct', L) > 0) then
    Exit(tclTrueColor);
  if AColorCount >= 256 then
    Exit(tclAnsi256);
  if AColorCount >= 16 then
    Exit(tclAnsi16);
  if (Pos('256', L) > 0) then
    Exit(tclAnsi256);
  if (Pos('16', L) > 0) or (Pos('ansi', L) > 0) then
    Exit(tclAnsi16);
  Result := tclUnknown;
end;

function QuantDist2(AR1, AG1, AB1, AR2, AG2, AB2: Integer): Integer; inline;
begin
  Result := (AR1 - AR2) * (AR1 - AR2) + (AG1 - AG2) * (AG1 - AG2) +
    (AB1 - AB2) * (AB1 - AB2);
end;

function ThemeQuantize256(const C: TColor): TColor;
var
  R, G, B, Idx, Best, BestD, D, Q: Integer;
  V: array[0..5] of Integer;
begin
  if C.Kind <> ckRgb then
    Exit(C);
  R := C.R;
  G := C.G;
  B := C.B;
  { 灰阶（r=g=b）走 232..255 斜坡，否则 6x6x6 立方 }
  if (R = G) and (G = B) then
  begin
    if R < 8 then
      Idx := 16
    else if R > 248 then
      Idx := 231
    else
    begin
      Q := (R - 8) * 24 div 240;
      if Q < 0 then
        Q := 0;
      if Q > 23 then
        Q := 23;
      Idx := 232 + Q;
    end;
    { 灰阶与立方交界取最近（232 斜坡 vs 16/231 端点） }
    Best := Idx;
    BestD := QuantDist2(R, G, B, 8 + (Best - 232) * 10, 8 + (Best - 232) * 10,
      8 + (Best - 232) * 10);
    if Best = 232 then
    begin
      D := QuantDist2(R, G, B, 0, 0, 0);
      if D < BestD then
        Best := 16;
    end;
    Exit(IndexedColor(Byte(Best)));
  end;
  V[0] := 0;
  V[1] := 95;
  V[2] := 135;
  V[3] := 175;
  V[4] := 215;
  V[5] := 255;
  Best := 16;
  BestD := MaxInt;
  for Idx := 16 to 231 do
  begin
    Q := Idx - 16;
    D := QuantDist2(R, G, B, V[Q div 36], V[(Q div 6) mod 6], V[Q mod 6]);
    if D < BestD then
    begin
      BestD := D;
      Best := Idx;
    end;
  end;
  Result := IndexedColor(Byte(Best));
end;

{ xterm ANSI16 锚（终端调色板，非主题硬编码；极性覆写见下） }
const
  kQuant16R: array[0..15] of Byte = (0, 170, 0, 170, 0, 170, 0, 170,
    85, 255, 85, 255, 85, 255, 85, 255);
  kQuant16G: array[0..15] of Byte = (0, 0, 170, 85, 0, 0, 170, 170,
    85, 85, 255, 255, 85, 255, 255, 255);
  kQuant16B: array[0..15] of Byte = (0, 0, 0, 0, 170, 170, 170, 170,
    85, 85, 85, 85, 255, 255, 255, 255);

function ThemeQuantize16(const C: TColor; APolarityDark: Boolean): TColor;
var
  R, G, B, I, Best, BestD, D: Integer;
begin
  if C.Kind = ckIndexed then
  begin
    { 已为索引：16 档内直通，256 档折叠到最近 16（弱终端链） }
    if C.Index < 16 then
      Exit(C);
    R := 0;
    G := 0;
    B := 0;
    if C.Index < 232 then
    begin
      I := C.Index - 16;
      case (I div 36) of
        0: R := 0;
        1: R := 95;
        2: R := 135;
        3: R := 175;
        4: R := 215;
      else
        R := 255;
      end;
      case ((I div 6) mod 6) of
        0: G := 0;
        1: G := 95;
        2: G := 135;
        3: G := 175;
        4: G := 215;
      else
        G := 255;
      end;
      case (I mod 6) of
        0: B := 0;
        1: B := 95;
        2: B := 135;
        3: B := 175;
        4: B := 215;
      else
        B := 255;
      end;
    end
    else
    begin
      R := 8 + (C.Index - 232) * 10;
      G := R;
      B := R;
    end;
  end
  else if C.Kind = ckRgb then
  begin
    R := C.R;
    G := C.G;
    B := C.B;
  end
  else
    Exit(C);
  Best := 0;
  BestD := MaxInt;
  for I := 0 to 15 do
  begin
    D := QuantDist2(R, G, B, kQuant16R[I], kQuant16G[I], kQuant16B[I]);
    if D < BestD then
    begin
      BestD := D;
      Best := I;
    end;
  end;
  { 极性覆写（grok terminal_default 思想：暗背景用亮前景，亮背景反之；
    黑↔亮灰在极性翻转时对调，保证弱终端可读） }
  if not APolarityDark then
  begin
    if Best = 0 then
      Best := 7
    else if Best = 7 then
      Best := 0;
  end;
  Result := IndexedColor(Byte(Best));
end;

function ThemeQuantizeColor(const C: TColor; ALevel: TTermColorLevel;
  APolarityDark: Boolean): TColor;
var
  Q: TColor;
begin
  case ALevel of
    tclTrueColor:
      Exit(C);
    tclAnsi256:
      Exit(ThemeQuantize256(C));
    tclAnsi16, tclUnknown:
      begin
        Q := ThemeQuantize256(C);
        Exit(ThemeQuantize16(Q, APolarityDark));
      end;
  end;
end;

function QuantField(const C: TColor; ALevel: TTermColorLevel;
  APolarityDark: Boolean): TColor; inline;
begin
  Result := ThemeQuantizeColor(C, ALevel, APolarityDark);
end;

function ThemeQuantizeTheme(const T: TTuiTheme; ALevel: TTermColorLevel;
  APolarityDark: Boolean): TTuiTheme;
var
  K: TTuiTokenKind;
begin
  { rollout 关=原样返回（既有 5 主题视觉零变化，仅弱终端生效） }
  if not GThemeQuantGate then
    Exit(T);
  Result := T;
  Result.Primary := QuantField(T.Primary, ALevel, APolarityDark);
  Result.Secondary := QuantField(T.Secondary, ALevel, APolarityDark);
  Result.Bg := QuantField(T.Bg, ALevel, APolarityDark);
  Result.Text := QuantField(T.Text, ALevel, APolarityDark);
  Result.Soft := QuantField(T.Soft, ALevel, APolarityDark);
  Result.Accent := QuantField(T.Accent, ALevel, APolarityDark);
  Result.Ok := QuantField(T.Ok, ALevel, APolarityDark);
  Result.Warn := QuantField(T.Warn, ALevel, APolarityDark);
  Result.Err := QuantField(T.Err, ALevel, APolarityDark);
  Result.Info := QuantField(T.Info, ALevel, APolarityDark);
  Result.Border := QuantField(T.Border, ALevel, APolarityDark);
  Result.Line := QuantField(T.Line, ALevel, APolarityDark);
  Result.Rail := QuantField(T.Rail, ALevel, APolarityDark);
  Result.Selection := QuantField(T.Selection, ALevel, APolarityDark);
  Result.Hover := QuantField(T.Hover, ALevel, APolarityDark);
  Result.Disabled := QuantField(T.Disabled, ALevel, APolarityDark);
  Result.Link := QuantField(T.Link, ALevel, APolarityDark);
  Result.Surface := QuantField(T.Surface, ALevel, APolarityDark);
  Result.RowFocus := QuantField(T.RowFocus, ALevel, APolarityDark);
  Result.Dim := QuantField(T.Dim, ALevel, APolarityDark);
  Result.Popup.Background := QuantField(T.Popup.Background, ALevel,
    APolarityDark);
  Result.Popup.Border := QuantField(T.Popup.Border, ALevel, APolarityDark);
  Result.Popup.Title := QuantField(T.Popup.Title, ALevel, APolarityDark);
  Result.Popup.Text := QuantField(T.Popup.Text, ALevel, APolarityDark);
  Result.Popup.ButtonNormal := QuantField(T.Popup.ButtonNormal, ALevel,
    APolarityDark);
  Result.Popup.ButtonSelected := QuantField(T.Popup.ButtonSelected, ALevel,
    APolarityDark);
  Result.Popup.Scrollbar := QuantField(T.Popup.Scrollbar, ALevel,
    APolarityDark);
  Result.Popup.ScrollbarThumb := QuantField(T.Popup.ScrollbarThumb, ALevel,
    APolarityDark);
  for K := Low(TTuiTokenKind) to High(TTuiTokenKind) do
    Result.SyntaxPalette[K].Fg := QuantField(T.SyntaxPalette[K].Fg, ALevel,
      APolarityDark);
end;

function ThemePolarityFromOsc11(const AOsc11Hex: string): Boolean;
var
  C: TColor;
  L: Double;
begin
  Result := True;
  if not TryParseHexColor(AOsc11Hex, C) then
    Exit;
  if C.Kind <> ckRgb then
    Exit;
  L := RelativeLuminance(C);
  Result := L < 0.5;
end;

function ThemeAdaptBgFromOsc11(const T: TTuiTheme;
  const AOsc11Hex: string): TTuiTheme;
var
  C: TColor;
begin
  Result := T;
  if not TryParseHexColor(AOsc11Hex, C) then
    Exit;
  if C.Kind <> ckRgb then
    Exit;
  Result.Bg := C;
end;

function ThemeCursorFromOsc12(const T: TTuiTheme;
  const AOsc12Hex: string): TColor;
var
  C: TColor;
begin
  if TryParseHexColor(AOsc12Hex, C) and (C.Kind = ckRgb) then
    Exit(C);
  Result := T.Primary;
end;

{ ── T7 auto/覆写/预览/门版号 ── }

function TuiThemeAuto(const AOsc11Hex: string): TTuiThemeId;
begin
  { 空回退当前默认 ttGrokNight；暗→ttGrokNight；亮→ttCatppuccinMocha。
    五主题全暗底，Bg 相对亮度实测：mocha 0.01402 最高，其次 atelier 0.01229 /
    obsidian 0.01220 / tokyo 0.01143 / grok-night 0.00901——亮跟随取名义最亮者；
    坏值经 ThemePolarityFromOsc11 回暗（保既有视觉）。 }
  if AOsc11Hex = '' then
    Exit(ttGrokNight);
  if ThemePolarityFromOsc11(AOsc11Hex) then
    Exit(ttGrokNight);
  Result := ttCatppuccinMocha;
end;

function TuiThemeApplyOverrides(const ABase: TTuiTheme;
  const AOverrides: array of TTuiThemeOverride): TTuiTheme;
var
  I, F: Integer;
begin
  Result := ABase;
  for I := 0 to High(AOverrides) do
  begin
    F := Ord(AOverrides[I].Field);
    if (F < Ord(Low(TTuiThemeField))) or (F > Ord(High(TTuiThemeField))) then
      Continue; { 越界 ordinal 忽略 }
    case TTuiThemeField(F) of
      toBg:
        Result.Bg := AOverrides[I].Value;
      toFg:
        Result.Text := AOverrides[I].Value;
      toPrimary:
        Result.Primary := AOverrides[I].Value;
    end;
  end;
end;

function TuiThemePreviewText(const ATheme: TTuiTheme): string;
begin
  { hex 经 core tui.color ColorToHex（RGB→#rrggbb 确定串；禁 SysUtils IntToHex）。 }
  Result := 'Bg=' + ColorToHex(ATheme.Bg) + ' Fg=' + ColorToHex(ATheme.Text) +
    ' Primary=' + ColorToHex(ATheme.Primary);
end;

{ ── G20 /theme 别名 + 告警阶段（零颜色字面量：只产名/布尔/告警串） ── }

function TuiThemeName(AId: TTuiThemeId): string;
begin
  case AId of
    ttGrokNight:
      Exit('grok-night');
    ttObsidian:
      Exit('obsidian');
    ttAtelier:
      Exit('atelier');
    ttCatppuccinMocha:
      Exit('catppuccin-mocha');
    ttTokyoNight:
      Exit('tokyo-night');
  end;
  Result := 'grok-night';
end;

function TuiThemeNormAlias(const AName: string): string;
var
  I: Integer;
  C: Char;
begin
  { 手工归一化（禁 SysUtils LowerCase：小写折叠 + 下划线/空格→连字符）。 }
  Result := '';
  for I := 1 to Length(AName) do
  begin
    C := AName[I];
    if (C >= 'A') and (C <= 'Z') then
      Result := Result + Chr(Ord(C) + 32)
    else if (C = '_') or (C = ' ') then
      Result := Result + '-'
    else
      Result := Result + C;
  end;
end;

function TuiThemeIdOfAlias(const AName: string; out AId: TTuiThemeId): Boolean;
var
  N: string;
begin
  AId := ttGrokNight;
  if AName = '' then
    Exit(False);
  N := TuiThemeNormAlias(AName);
  if (N = 'grok-night') or (N = 'grok') then
  begin
    AId := ttGrokNight;
    Exit(True);
  end;
  if N = 'obsidian' then
  begin
    AId := ttObsidian;
    Exit(True);
  end;
  if N = 'atelier' then
  begin
    AId := ttAtelier;
    Exit(True);
  end;
  if (N = 'catppuccin-mocha') or (N = 'catppuccin') or (N = 'mocha') then
  begin
    AId := ttCatppuccinMocha;
    Exit(True);
  end;
  if (N = 'tokyo-night') or (N = 'tokyo') then
  begin
    AId := ttTokyoNight;
    Exit(True);
  end;
  Result := False;
end;

function TuiThemeCount: Integer;
begin
  Result := Ord(High(TTuiThemeId)) - Ord(Low(TTuiThemeId)) + 1;
end;

function TuiThemeAt(AIndex: Integer): TTuiThemeId;
begin
  if (AIndex < 0) or (AIndex >= TuiThemeCount) then
    Exit(ttGrokNight);
  Result := TTuiThemeId(Ord(Low(TTuiThemeId)) + AIndex);
end;

function TuiThemeIndexOf(AId: TTuiThemeId): Integer;
begin
  Result := Ord(AId) - Ord(Low(TTuiThemeId));
end;

function TuiThemeDescription(AId: TTuiThemeId): string;
begin
  case AId of
    ttGrokNight: Result := '深蓝夜色';
    ttObsidian: Result := '石墨中性';
    ttAtelier: Result := '暖褐工坊';
    ttCatppuccinMocha: Result := '柔和暖灰';
    ttTokyoNight: Result := '东京霓虹';
  end;
end;

function ThemeQuantAlertText(ALevel: TTermColorLevel): string;
begin
  { 告警阶段：只产文本，渲染不变（门关原样返回保持；强制等 G26 后补刀）。 }
  case ALevel of
    tclTrueColor:
      Exit('');
    tclAnsi256:
      Exit('quantize warn: 256-color terminal, theme quantized to 256 indexed (stage 1 alert, rendering unchanged)');
    tclAnsi16:
      Exit('quantize warn: 16-color terminal, theme quantized to 16 indexed polarity-safe (stage 1 alert, rendering unchanged)');
    tclUnknown:
      Exit('quantize warn: unknown color capability, theme quantized to 16 indexed polarity-safe (stage 1 alert, rendering unchanged)');
  end;
  Result := '';
end;

function ThemeQuantStage: Integer;
begin
  { 单源 CODE888_TUI_QUANT_ROLLOUT（当前 0=关）；两阶段语义书面化于 CONTRACT §18，
    本刀不改默认（GThemeQuantGate 初值 False 保持）。 }
  Result := CODE888_TUI_QUANT_ROLLOUT;
end;

end.
