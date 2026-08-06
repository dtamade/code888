unit code888.tui.theme;
{**
 * M13 tui S1: 主题系统——Design Token + WCAG 对比度约束 + 多套主题。
 *
 * 参照 fafafa-grok-switch 的 theme.go：完整 design token 抽象 + 多套 hue
 * 共享对比阶 + `T` 循环切换；硬性 WCAG 对比度指标（Surface≥+0.025、
 * RowFocus≥+0.045、Dim/Bg≥3.0）保证可读性与「高级感」。
 *
 * 呈现只认 nextpas.core.tui（TStyle/TColor）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.math;

type
  { Design Token：背景阶 5 级 + 边框 + 文字 3 级 + 强调 2 档 + 语义 3 色 + 局部底 }
  TTuiTheme = record
    Bg: TColor;            { 应用背景 }
    Surface: TColor;       { 局部面板面（比 Bg 明显抬升） }
    RowFocus: TColor;      { 焦点行底色（必见，≥+0.045 对比预留） }
    RowChecked: TColor;    { 选中行 }
    RowFocusChecked: TColor; { 焦点+选中 }
    Border: TColor;        { 边框（比 Bg 稍亮灰阶） }
    Text: TColor;          { 主文字 }
    Soft: TColor;          { 次文字 }
    Dim: TColor;           { 弱化文字（标签可读，≥3.0） }
    Focus: TColor;         { 主强调 }
    AccentDim: TColor;     { 暗强调 }
    Ok: TColor;
    Warn: TColor;
    Err: TColor;
    TabOn: TColor;         { 活动 tab 底 }
    FlashBg: TColor;       { 成功闪底 }
    ErrFlashBg: TColor;    { 错误闪底 }
  end;

  TTuiThemeId = (ttGrokNight, ttObsidian, ttAtelier);

  { 主题注册表：三套 hue 共享对比阶，`Next` 循环切换 }
  TTuiThemes = record
    Current: TTuiThemeId;
    Themes: array[TTuiThemeId] of TTuiTheme;
  end;

{ 构建三套主题（grok-night 品红 / obsidian 蓝 / atelier 暖棕） }
function TuiThemeBuild(AId: TTuiThemeId): TTuiTheme;

{ 渲染用 Style 构建器（经 core.tui） }
function ThemeStyleText(const T: TTuiTheme): TStyle; inline;
function ThemeStyleSoft(const T: TTuiTheme): TStyle; inline;
function ThemeStyleDim(const T: TTuiTheme): TStyle; inline;
function ThemeStyleSurface(const T: TTuiTheme): TStyle; inline;
function ThemeStyleFocus(const T: TTuiTheme): TStyle; inline;

{ WCAG 对比度：0..1 相对亮度 + 对比度比（≥3.0 才可读） }
function RelativeLuminance(const C: TColor): Double;
function ContrastRatio(const A, B: TColor): Double;

{ 主题硬指标校验：返回所有违反项（空 = 通过） }
function ThemeValidate(const T: TTuiTheme): string;

implementation

uses
  nextpas.core.tui.cell;

function Rgb01(const R, G, B: Byte): TColor; inline;
begin
  Result := RgbColor(R, G, B);
end;

function TuiThemeBuild(AId: TTuiThemeId): TTuiTheme;
begin
  Result := Default(TTuiTheme);
  case AId of
    ttGrokNight:
      begin
        Result.Bg           := Rgb01($18, $17, $1E);   { 中性暗底 }
        Result.Surface      := Rgb01($34, $32, $42);
        Result.RowFocus     := Rgb01($44, $41, $55);
        Result.RowChecked   := Rgb01($2C, $2A, $38);
        Result.RowFocusChecked := Rgb01($3E, $3B, $4E);
        Result.Border       := Rgb01($4A, $46, $5E);
        Result.Text         := Rgb01($E6, $E1, $F5);
        Result.Soft         := Rgb01($A8, $A2, $C0);
        Result.Dim          := Rgb01($6E, $69, $8A);
        Result.Focus        := Rgb01($C4, $A0, $FF);   { 品红 accent }
        Result.AccentDim    := Rgb01($8B, $72, $C0);
        Result.Ok           := Rgb01($7B, $E0, $8A);
        Result.Warn         := Rgb01($F5, $C0, $5F);
        Result.Err          := Rgb01($F7, $7D, $7D);
        Result.TabOn        := Rgb01($26, $25, $33);
        Result.FlashBg      := Rgb01($1E, $4A, $2E);
        Result.ErrFlashBg   := Rgb01($4A, $1E, $1E);
      end;
    ttObsidian:
      begin
        Result.Bg           := Rgb01($1A, $1D, $23);   { 蓝 }
        Result.Surface      := Rgb01($34, $3A, $46);
        Result.RowFocus     := Rgb01($3E, $45, $54);
        Result.RowChecked   := Rgb01($2A, $30, $3A);
        Result.RowFocusChecked := Rgb01($38, $40, $4C);
        Result.Border       := Rgb01($3E, $47, $56);
        Result.Text         := Rgb01($E2, $E8, $F0);
        Result.Soft         := Rgb01($9C, $AA, $BD);
        Result.Dim          := Rgb01($65, $72, $84);
        Result.Focus        := Rgb01($7D, $D3, $FC);   { 蓝 accent }
        Result.AccentDim    := Rgb01($5B, $8F, $B5);
        Result.Ok           := Rgb01($7B, $E0, $8A);
        Result.Warn         := Rgb01($F5, $C0, $5F);
        Result.Err          := Rgb01($F7, $7D, $7D);
        Result.TabOn        := Rgb01($24, $2A, $34);
        Result.FlashBg      := Rgb01($1E, $4A, $2E);
        Result.ErrFlashBg   := Rgb01($4A, $1E, $1E);
      end;
    ttAtelier:
      begin
        Result.Bg           := Rgb01($22, $1C, $16);   { 暖棕 }
        Result.Surface      := Rgb01($44, $38, $2C);
        Result.RowFocus     := Rgb01($51, $43, $34);
        Result.RowChecked   := Rgb01($38, $2F, $24);
        Result.RowFocusChecked := Rgb01($46, $3B, $2E);
        Result.Border       := Rgb01($54, $48, $38);
        Result.Text         := Rgb01($F2, $E7, $D8);
        Result.Soft         := Rgb01($C4, $B4, $9E);
        Result.Dim          := Rgb01($86, $76, $62);
        Result.Focus        := Rgb01($E0, $B0, $78);   { 暖棕 accent }
        Result.AccentDim    := Rgb01($A8, $82, $5C);
        Result.Ok           := Rgb01($7B, $E0, $8A);
        Result.Warn         := Rgb01($F5, $C0, $5F);
        Result.Err          := Rgb01($F7, $7D, $7D);
        Result.TabOn        := Rgb01($31, $29, $20);
        Result.FlashBg      := Rgb01($1E, $4A, $2E);
        Result.ErrFlashBg   := Rgb01($4A, $1E, $1E);
      end;
  end;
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
  Result := StyleFgBg(T.Bg, T.Focus);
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

function ThemeValidate(const T: TTuiTheme): string;
begin
  Result := '';
  { Surface 对比度预留 ≥ +0.025（相对 Bg） }
  if RelativeLuminance(T.Surface) - RelativeLuminance(T.Bg) < 0.025 then
    Result := Result + 'surface contrast too low; ';
  { RowFocus 对比度预留 ≥ +0.045 }
  if RelativeLuminance(T.RowFocus) - RelativeLuminance(T.Bg) < 0.045 then
    Result := Result + 'row-focus contrast too low; ';
  { Dim 与 Bg 对比度 ≥ 3.0（标签可读） }
  if ContrastRatio(T.Dim, T.Bg) < 3.0 then
    Result := Result + 'dim text not readable (ratio<3.0); ';
end;

end.
