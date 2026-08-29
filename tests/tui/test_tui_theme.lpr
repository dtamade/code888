program test_tui_theme;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  code888.tui.syntax,
  code888.tui.theme;

var
  T: TTestSuite;

{ 三套主题可构建，字段非零（有值） }
procedure TestThemeBuild;
var
  Id: TTuiThemeId;
  Th: TTuiTheme;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    Th := TuiThemeBuild(Id);
    CheckTrue(Th.Bg.Kind = ckRgb, 'bg is rgb (' + IntToStr(Ord(Id)) + ')');
    CheckTrue(Th.Text.Kind = ckRgb, 'text is rgb');
    CheckTrue(Th.Primary.Kind = ckRgb, 'focus is rgb');
  end;
end;

{ 三套 hue 共享对比阶——背景色不同，但对比度指标一致（高级感） }
procedure TestThemeSharedTiers;
var
  G, O, A: TTuiTheme;
begin
  G := TuiThemeBuild(ttGrokNight);
  O := TuiThemeBuild(ttObsidian);
  A := TuiThemeBuild(ttAtelier);
  { 背景 hue 不同 }
  CheckFalse(ColorEquals(G.Bg, O.Bg), 'bg differ');
  CheckFalse(ColorEquals(G.Bg, A.Bg), 'bg differ');
  CheckFalse(ColorEquals(G.Primary, O.Primary), 'accent differ');
end;

{ WCAG 对比度：Dim 与 Bg ≥ 3.0（标签可读） }
procedure TestThemeContrast;
var
  Id: TTuiThemeId;
  Th: TTuiTheme;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    Th := TuiThemeBuild(Id);
    CheckTrue(ContrastRatio(Th.Dim, Th.Bg) >= 3.0,
      'dim/bg readable (' + IntToStr(Ord(Id)) + ')');
    CheckTrue(ContrastRatio(Th.Text, Th.Bg) >= 4.5,
      'text/bg readable (' + IntToStr(Ord(Id)) + ')');
  end;
end;

{ 主题硬指标校验全部通过 }
procedure TestThemeValidateOk;
var
  Id: TTuiThemeId;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
    CheckEqual('', ThemeValidate(TuiThemeBuild(Id)),
      'theme passes validation (' + IntToStr(Ord(Id)) + ')');
end;

{ 人工破坏对比度 → 校验报错（RED 验证校验器有效） }
procedure TestThemeValidateCatches;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Surface := Bad.Bg;      { surface 与 bg 同色 → 对比度不足 }
  CheckTrue(ThemeValidate(Bad) <> '', 'surface too low caught');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.RowFocus := Bad.Bg;     { row-focus 与 bg 同色 → 对比度不足 }
  CheckTrue(ThemeValidate(Bad) <> '', 'row-focus too low caught');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Dim := Bad.Bg;          { dim 与 bg 同色 → 标签不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'dim not readable caught');
end;

{ K128：Link 与 Bg 对比度 <3.0 → 校验报错（OSC8 超链接可读性，WCAG 最低可读阈） }
procedure TestThemeValidateLink;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Link := Bad.Bg;         { link 与 bg 同色 → 不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'link not readable caught');
  CheckTrue(Pos('link', LowerCase(ThemeValidate(Bad))) > 0, 'link msg mentions link');
end;

{ K129：SyntaxPalette[tkOperator] 与 Bg 对比度 <3.0 → 校验报错（运算符符号可读性，WCAG 最低阈） }
procedure TestThemeValidateOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator] := Bad.Bg; { operator 与 bg 同色 → 不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'operator not readable caught');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'operator msg mentions operator');
end;

{ K130：SyntaxPalette[tkText] 与 Bg 对比度 <3.0 → 校验报错（普通文本 token 可读性，WCAG 最低阈；覆盖全 palette 完整性） }
procedure TestThemeValidateText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkText] := Bad.Bg; { text 与 bg 同色 → 不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'text not readable caught');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'text msg mentions text');
end;

{ K131：Popup.Text 与 Popup.Background 对比度 <3.0 → 校验报错（弹窗可读性，WCAG 最低阈） }
procedure TestThemeValidatePopup;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.Text := Bad.Popup.Background; { popup text 与背景同色 → 不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'popup not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup msg mentions popup');
end;

{ K132：Popup.Title 与 Popup.Background 对比度 <3.0 → 校验报错（弹窗标题可读性，WCAG 最低阈） }
procedure TestThemeValidatePopupTitle;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.Title := Bad.Popup.Background; { popup title 与背景同色 → 不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'popup title not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup title msg mentions popup');
  CheckTrue(Pos('title', LowerCase(ThemeValidate(Bad))) > 0, 'popup title msg mentions title');
end;

{ K133：Popup.Border 与 Popup.Background 对比度 <3.0 → 校验报错（弹窗边框可辨识，WCAG 最低阈） }
procedure TestThemeValidatePopupBorder;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.Border := Bad.Popup.Background; { popup border 与背景同色 → 不可辨 }
  CheckTrue(ThemeValidate(Bad) <> '', 'popup border not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup border msg mentions popup');
  CheckTrue(Pos('border', LowerCase(ThemeValidate(Bad))) > 0, 'popup border msg mentions border');
end;

{ K134：Popup.Scrollbar vs Popup.Background 对比度 <3.0 → 校验报错（弹窗滚动条可辨识，WCAG 最低阈） }
procedure TestThemeValidatePopupScrollbar;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.Scrollbar := Bad.Popup.Background;
  CheckTrue(ThemeValidate(Bad) <> '', 'popup scrollbar not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup scrollbar msg mentions popup');
  CheckTrue(Pos('scrollbar', LowerCase(ThemeValidate(Bad))) > 0, 'popup scrollbar msg mentions scrollbar');
end;

{ K135：Ok vs Bg 对比度 <3.0 → 校验报错（语义成功色可读，WCAG 最低阈） }
procedure TestThemeValidateOkReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Ok := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'ok not readable caught');
  CheckTrue(Pos('ok', LowerCase(ThemeValidate(Bad))) > 0, 'ok msg mentions ok');
end;

{ K136：Warn vs Bg 对比度 <3.0 → 校验报错（语义警告色可读，WCAG 最低阈） }
procedure TestThemeValidateWarnReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Warn := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'warn not readable caught');
  CheckTrue(Pos('warn', LowerCase(ThemeValidate(Bad))) > 0, 'warn msg mentions warn');
end;

{ K137：Err vs Bg 对比度 <3.0 → 校验报错（语义错误色可读，WCAG 最低阈） }
procedure TestThemeValidateErrReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Err := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'err not readable caught');
  CheckTrue(Pos('err', LowerCase(ThemeValidate(Bad))) > 0, 'err msg mentions err');
end;

{ K138：Info vs Bg 对比度 <3.0 → 校验报错（语义信息色可读，WCAG 最低阈） }
procedure TestThemeValidateInfoReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Info := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'info not readable caught');
  CheckTrue(Pos('info', LowerCase(ThemeValidate(Bad))) > 0, 'info msg mentions info');
end;

{ K139：Popup.ButtonNormal vs Popup.Background <3.0 → 校验报错（弹窗常规按钮可辨识，WCAG 最低阈） }
procedure TestThemeValidatePopupButtonNormal;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.ButtonNormal := Bad.Popup.Background;
  CheckTrue(ThemeValidate(Bad) <> '', 'popup button not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup button msg mentions popup');
  CheckTrue(Pos('button', LowerCase(ThemeValidate(Bad))) > 0, 'popup button msg mentions button');
end;

{ K140：Popup.ButtonSelected vs Popup.Background <3.0 → 校验报错（弹窗选中按钮可辨识，WCAG 最低阈） }
procedure TestThemeValidatePopupButtonSelected;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.ButtonSelected := Bad.Popup.Background;
  CheckTrue(ThemeValidate(Bad) <> '', 'popup selected button not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup selected msg mentions popup');
  CheckTrue(Pos('selected', LowerCase(ThemeValidate(Bad))) > 0, 'popup selected msg mentions selected');
end;

{ K141：Popup.ScrollbarThumb vs Popup.Background <3.0 → 校验报错（弹窗滑块可辨识，WCAG 最低阈） }
procedure TestThemeValidatePopupScrollbarThumb;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.ScrollbarThumb := Bad.Popup.Background;
  CheckTrue(ThemeValidate(Bad) <> '', 'popup thumb not readable caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup thumb msg mentions popup');
  CheckTrue(Pos('thumb', LowerCase(ThemeValidate(Bad))) > 0, 'popup thumb msg mentions thumb');
end;

{ K142：Primary vs Bg <3.0 → 校验报错（主强调色可读，WCAG 最低阈） }
procedure TestThemeValidatePrimaryReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'primary not readable caught');
  CheckTrue(Pos('primary', LowerCase(ThemeValidate(Bad))) > 0, 'primary msg mentions primary');
end;

{ K143：Secondary vs Bg <3.0 → 校验报错（次强调色可读，WCAG 最低阈） }
procedure TestThemeValidateSecondaryReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Secondary := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'secondary not readable caught');
  CheckTrue(Pos('secondary', LowerCase(ThemeValidate(Bad))) > 0, 'secondary msg mentions secondary');
end;

{ K144：Accent vs Bg <3.0 → 校验报错（强调色可读，WCAG 最低阈） }
procedure TestThemeValidateAccentReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Accent := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'accent not readable caught');
  CheckTrue(Pos('accent', LowerCase(ThemeValidate(Bad))) > 0, 'accent msg mentions accent');
end;

{ K145：Hover vs Bg 亮度提升 <0.02 → 校验报错（悬停背景可辨识，WORKBENCH 悬浮阈） }
procedure TestThemeValidateHoverLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'hover lift caught');
  CheckTrue(Pos('hover', LowerCase(ThemeValidate(Bad))) > 0, 'hover msg mentions hover');
end;

{ K146：Selection vs Bg 亮度提升 <0.015 → 校验报错（选中背景可辨识，WORKBENCH 选中阈） }
procedure TestThemeValidateSelectionLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Selection := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'selection lift caught');
  CheckTrue(Pos('selection', LowerCase(ThemeValidate(Bad))) > 0, 'selection msg mentions selection');
end;

{ K147：Disabled vs Bg 亮度提升 <0.01 → 校验报错（禁用态可辨识，WORKBENCH 禁用阈） }
procedure TestThemeValidateDisabledLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Disabled := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'disabled lift caught');
  CheckTrue(Pos('disabled', LowerCase(ThemeValidate(Bad))) > 0, 'disabled msg mentions disabled');
end;

{ K148：Popup.Background vs Bg 亮度差 <0.003 → 校验报错（弹窗底悬浮可辨识，WORKBENCH 弹窗阈） }
procedure TestThemeValidatePopupBgLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.Background := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'popup bg lift caught');
  CheckTrue(Pos('popup', LowerCase(ThemeValidate(Bad))) > 0, 'popup bg msg mentions popup');
end;

{ K149：Popup.ScrollbarThumb vs Popup.Scrollbar 对比度 <1.5 → 校验报错（滑块与轨道可区分，WCAG 最低阈） }
procedure TestThemeValidateThumbVsScrollbar;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.ScrollbarThumb := Bad.Popup.Scrollbar;
  CheckTrue(ThemeValidate(Bad) <> '', 'thumb vs scrollbar caught');
  CheckTrue(Pos('thumb', LowerCase(ThemeValidate(Bad))) > 0, 'thumb msg mentions thumb');
end;

{ K150：Text vs Soft 对比度 <1.15 → 校验报错（主次文字可区分，WORKBENCH 文字层级） }
procedure TestThemeValidateTextVsSoft;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Soft := Bad.Text;
  CheckTrue(ThemeValidate(Bad) <> '', 'text vs soft caught');
  CheckTrue(Pos('soft', LowerCase(ThemeValidate(Bad))) > 0, 'soft msg mentions soft');
end;

{ K151：SyntaxPalette[tkKeyword] vs SyntaxPalette[tkComment] 对比度 <2.0 → 校验报错（关键字与注释可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxKwVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkComment] := Bad.SyntaxPalette[tkKeyword];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax kw vs comment caught');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'kw vs comment msg mentions keyword');
end;

{ K152：SyntaxPalette[tkString] vs SyntaxPalette[tkComment] 对比度 <2.5 → 校验报错（字符串与注释可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxStrVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString] := Bad.SyntaxPalette[tkComment];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax str vs comment caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'str vs comment msg mentions string');
end;

{ K153：SyntaxPalette[tkNumber] vs SyntaxPalette[tkComment] 对比度 <2.5 → 校验报错（数字与注释可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxNumberVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkNumber] := Bad.SyntaxPalette[tkComment];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax number vs comment caught');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'number vs comment msg mentions number');
end;

{ K154：SyntaxPalette[tkType] vs SyntaxPalette[tkComment] 对比度 <2.0 → 校验报错（类型与注释可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxTypeVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType] := Bad.SyntaxPalette[tkComment];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs comment caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs comment msg mentions type');
end;

{ K155：SyntaxPalette[tkOperator] vs SyntaxPalette[tkComment] 对比度 <2.0 → 校验报错（运算符与注释可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxOperatorVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator] := Bad.SyntaxPalette[tkComment];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax operator vs comment caught');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'operator vs comment msg mentions operator');
end;

{ K156：SyntaxPalette[tkText] vs SyntaxPalette[tkComment] 对比度 <3.0 → 校验报错（普通文本与注释可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxTextVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkText] := Bad.SyntaxPalette[tkComment];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax text vs comment caught');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'text vs comment msg mentions text');
end;

{ K157：SyntaxPalette[tkOperator] vs SyntaxPalette[tkText] 对比度 <1.2 → 校验报错（运算符与普通文本可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxOperatorVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator] := Bad.SyntaxPalette[tkText];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax operator vs text caught');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'operator vs text msg mentions operator');
end;

{ K158：SyntaxPalette[tkKeyword] vs SyntaxPalette[tkText] 对比度 <1.3 → 校验报错（关键字与普通文本可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxKeywordVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword] := Bad.SyntaxPalette[tkText];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax keyword vs text caught');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs text msg mentions keyword');
end;

{ K159：SyntaxPalette[tkType] vs SyntaxPalette[tkNumber] 对比度 <1.15 → 校验报错（类型与数字可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxTypeVsNumber;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType] := Bad.SyntaxPalette[tkNumber];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs number caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs number msg mentions type');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'type vs number msg mentions number');
end;

{ K160：SyntaxPalette[tkType] vs SyntaxPalette[tkOperator] 对比度 <1.01 → 校验报错（类型与运算符可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxTypeVsOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType] := Bad.SyntaxPalette[tkOperator];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs operator caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs operator msg mentions type');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'type vs operator msg mentions operator');
end;

{ K161：SyntaxPalette[tkString] vs SyntaxPalette[tkNumber] 对比度 <1.02 → 校验报错（字符串与数字可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxStringVsNumber;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString] := Bad.SyntaxPalette[tkNumber];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax string vs number caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'string vs number msg mentions string');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'string vs number msg mentions number');
end;

{ K162：SyntaxPalette[tkType] vs SyntaxPalette[tkText] 对比度 <1.06 → 校验报错（类型与普通文本可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxTypeVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType] := Bad.SyntaxPalette[tkText];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs text caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs text msg mentions type');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'type vs text msg mentions text');
end;

{ K163：SyntaxPalette[tkString] vs SyntaxPalette[tkOperator] 对比度 <1.15 → 校验报错（字符串与运算符可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxStringVsOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator] := Bad.SyntaxPalette[tkString];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax string vs operator caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'string vs operator msg mentions string');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'string vs operator msg mentions operator');
end;

{ K164：SyntaxPalette[tkString] vs SyntaxPalette[tkType] 对比度 <1.04 → 校验报错（字符串与类型可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxStringVsType;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString] := Bad.SyntaxPalette[tkType];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax string vs type caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'string vs type msg mentions string');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'string vs type msg mentions type');
end;

{ K165：SyntaxPalette[tkKeyword] vs SyntaxPalette[tkType] 对比度 <1.03 → 校验报错（关键字与类型可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxKeywordVsType;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword] := Bad.SyntaxPalette[tkType];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax keyword vs type caught');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs type msg mentions keyword');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs type msg mentions type');
end;

{ K166：SyntaxPalette[tkKeyword] vs SyntaxPalette[tkOperator] 对比度 <1.02 → 校验报错（关键字与运算符可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxKeywordVsOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword] := Bad.SyntaxPalette[tkOperator];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax keyword vs operator caught');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs operator msg mentions keyword');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs operator msg mentions operator');
end;

{ K167：SyntaxPalette[tkNumber] vs SyntaxPalette[tkText] 对比度 <1.13 → 校验报错（数字与普通文本可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxNumberVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkNumber] := Bad.SyntaxPalette[tkText];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax number vs text caught');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'number vs text msg mentions number');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'number vs text msg mentions text');
end;

{ K168：SyntaxPalette[tkString] vs SyntaxPalette[tkText] 对比度 <1.02 → 校验报错（字符串与普通文本可区分，SyntaxPalette 可辨识） }
procedure TestThemeValidateSyntaxStringVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString] := Bad.SyntaxPalette[tkText];
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax string vs text caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'string vs text msg mentions string');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'string vs text msg mentions text');
end;

{ K169：语义色 Primary vs Ok 对比度 <1.02 → 校验报错（主强调与成功语义可区分） }
procedure TestThemeValidatePrimaryVsOk;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Ok;
  CheckTrue(ThemeValidate(Bad) <> '', 'primary vs ok caught');
  CheckTrue(Pos('primary', LowerCase(ThemeValidate(Bad))) > 0, 'primary vs ok msg mentions primary');
  CheckTrue(Pos('ok', LowerCase(ThemeValidate(Bad))) > 0, 'primary vs ok msg mentions ok');
end;

{ K170：语义色 Ok vs Warn 对比度 <1.02 → 校验报错（成功与警告语义可区分） }
procedure TestThemeValidateOkVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Ok := Bad.Warn;
  CheckTrue(ThemeValidate(Bad) <> '', 'ok vs warn caught');
  CheckTrue(Pos('ok', LowerCase(ThemeValidate(Bad))) > 0, 'ok vs warn msg mentions ok');
  CheckTrue(Pos('warn', LowerCase(ThemeValidate(Bad))) > 0, 'ok vs warn msg mentions warn');
end;

{ K171：语义色 Warn vs Err 对比度 <1.32 → 校验报错（警告与错误语义可区分） }
procedure TestThemeValidateWarnVsErr;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Warn := Bad.Err;
  CheckTrue(ThemeValidate(Bad) <> '', 'warn vs err caught');
  CheckTrue(Pos('warn', LowerCase(ThemeValidate(Bad))) > 0, 'warn vs err msg mentions warn');
  CheckTrue(Pos('err', LowerCase(ThemeValidate(Bad))) > 0, 'warn vs err msg mentions err');
end;

{ K172：语义色 Info vs Warn 对比度 <1.16 → 校验报错（信息与警告语义可区分） }
procedure TestThemeValidateInfoVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Info := Bad.Warn;
  CheckTrue(ThemeValidate(Bad) <> '', 'info vs warn caught');
  CheckTrue(Pos('info', LowerCase(ThemeValidate(Bad))) > 0, 'info vs warn msg mentions info');
  CheckTrue(Pos('warn', LowerCase(ThemeValidate(Bad))) > 0, 'info vs warn msg mentions warn');
end;

{ Style 构建器产出核心兼容样式 }
procedure TestThemeStyles;
var
  Th: TTuiTheme;
  S: TStyle;
begin
  Th := TuiThemeBuild(ttGrokNight);
  S := ThemeStyleText(Th);
  CheckTrue(S.Fg.Kind = ckRgb, 'text style fg');
  S := ThemeStyleFocus(Th);
  CheckTrue(S.Fg.Kind = ckRgb, 'focus style fg');
  CheckTrue(S.Bg.Kind = ckRgb, 'focus style bg');
end;

begin
  T := TTestSuite.Create('code888 tui theme (M13 S1)');
  T.Test('theme builds (M13 S1)', @TestThemeBuild);
  T.Test('theme shared tiers (M13 S1)', @TestThemeSharedTiers);
  T.Test('theme contrast (M13 S1)', @TestThemeContrast);
  T.Test('theme validate ok (M13 S1)', @TestThemeValidateOk);
  T.Test('theme validate catches (M13 S1)', @TestThemeValidateCatches);
  T.Test('theme link readable (K128)', @TestThemeValidateLink);
  T.Test('theme operator readable (K129)', @TestThemeValidateOperator);
  T.Test('theme text readable (K130)', @TestThemeValidateText);
  T.Test('theme popup readable (K131)', @TestThemeValidatePopup);
  T.Test('theme popup title readable (K132)', @TestThemeValidatePopupTitle);
  T.Test('theme popup border readable (K133)', @TestThemeValidatePopupBorder);
  T.Test('theme popup scrollbar readable (K134)', @TestThemeValidatePopupScrollbar);
  T.Test('theme semantic ok readable (K135)', @TestThemeValidateOkReadable);
  T.Test('theme semantic warn readable (K136)', @TestThemeValidateWarnReadable);
  T.Test('theme semantic err readable (K137)', @TestThemeValidateErrReadable);
  T.Test('theme semantic info readable (K138)', @TestThemeValidateInfoReadable);
  T.Test('theme popup button readable (K139)', @TestThemeValidatePopupButtonNormal);
  T.Test('theme popup selected button readable (K140)', @TestThemeValidatePopupButtonSelected);
  T.Test('theme popup thumb readable (K141)', @TestThemeValidatePopupScrollbarThumb);
  T.Test('theme primary readable (K142)', @TestThemeValidatePrimaryReadable);
  T.Test('theme secondary readable (K143)', @TestThemeValidateSecondaryReadable);
  T.Test('theme accent readable (K144)', @TestThemeValidateAccentReadable);
  T.Test('theme hover lift (K145)', @TestThemeValidateHoverLift);
  T.Test('theme selection lift (K146)', @TestThemeValidateSelectionLift);
  T.Test('theme disabled lift (K147)', @TestThemeValidateDisabledLift);
  T.Test('theme popup background lift (K148)', @TestThemeValidatePopupBgLift);
  T.Test('theme thumb vs scrollbar (K149)', @TestThemeValidateThumbVsScrollbar);
  T.Test('theme text vs soft (K150)', @TestThemeValidateTextVsSoft);
  T.Test('theme syntax kw vs comment (K151)', @TestThemeValidateSyntaxKwVsComment);
  T.Test('theme syntax str vs comment (K152)', @TestThemeValidateSyntaxStrVsComment);
  T.Test('theme syntax number vs comment (K153)', @TestThemeValidateSyntaxNumberVsComment);
  T.Test('theme syntax type vs comment (K154)', @TestThemeValidateSyntaxTypeVsComment);
  T.Test('theme syntax operator vs comment (K155)', @TestThemeValidateSyntaxOperatorVsComment);
  T.Test('theme syntax text vs comment (K156)', @TestThemeValidateSyntaxTextVsComment);
  T.Test('theme syntax operator vs text (K157)', @TestThemeValidateSyntaxOperatorVsText);
  T.Test('theme syntax keyword vs text (K158)', @TestThemeValidateSyntaxKeywordVsText);
  T.Test('theme syntax type vs number (K159)', @TestThemeValidateSyntaxTypeVsNumber);
  T.Test('theme syntax type vs operator (K160)', @TestThemeValidateSyntaxTypeVsOperator);
  T.Test('theme syntax string vs number (K161)', @TestThemeValidateSyntaxStringVsNumber);
  T.Test('theme syntax type vs text (K162)', @TestThemeValidateSyntaxTypeVsText);
  T.Test('theme syntax string vs operator (K163)', @TestThemeValidateSyntaxStringVsOperator);
  T.Test('theme syntax string vs type (K164)', @TestThemeValidateSyntaxStringVsType);
  T.Test('theme syntax keyword vs type (K165)', @TestThemeValidateSyntaxKeywordVsType);
  T.Test('theme syntax keyword vs operator (K166)', @TestThemeValidateSyntaxKeywordVsOperator);
  T.Test('theme syntax number vs text (K167)', @TestThemeValidateSyntaxNumberVsText);
  T.Test('theme syntax string vs text (K168)', @TestThemeValidateSyntaxStringVsText);
  T.Test('theme semantic primary vs ok (K169)', @TestThemeValidatePrimaryVsOk);
  T.Test('theme semantic ok vs warn (K170)', @TestThemeValidateOkVsWarn);
  T.Test('theme semantic warn vs err (K171)', @TestThemeValidateWarnVsErr);
  T.Test('theme semantic info vs warn (K172)', @TestThemeValidateInfoVsWarn);
  T.Test('theme styles (M13 S1)', @TestThemeStyles);

  if not T.Run then
    Halt(1);
end.
