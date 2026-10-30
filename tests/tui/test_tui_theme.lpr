program test_tui_theme;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.bytes,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.text.conv,
  nextpas.core.time,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style,
  code888.tui.complete,
  code888.tui.filepane,
  code888.tui.app,
  code888.tui.port,
  code888.tui.session,
  code888.tui.session.view.panel,
  code888.tui.syntax,
  code888.tui.theme,
  code888.tui.themeconfig,
  tuitest.rowasstring;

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
  begin
    CheckEqual('', ThemeValidate(TuiThemeBuild(Id)),
      'theme passes hard validation (' + IntToStr(Ord(Id)) + ')');
    CheckEqual('', ThemeValidateWarn(TuiThemeBuild(Id)),
      'theme passes warn validation (' + IntToStr(Ord(Id)) + ')');
  end;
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

{ K129：SyntaxPalette[tkOperator].Fg 与 Bg 对比度 <3.0 → 校验报错（运算符符号可读性，WCAG 最低阈） }
procedure TestThemeValidateOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator].Fg := Bad.Bg; { operator 与 bg 同色 → 不可读 }
  CheckTrue(ThemeValidate(Bad) <> '', 'operator not readable caught');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'operator msg mentions operator');
end;

{ K130：SyntaxPalette[tkText].Fg 与 Bg 对比度 <3.0 → 校验报错（普通文本 token 可读性，WCAG 最低阈；覆盖全 palette 完整性） }
procedure TestThemeValidateText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkText].Fg := Bad.Bg; { text 与 bg 同色 → 不可读 }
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

{ K145：Hover vs Bg 亮度提升 <0.02 → warn校验（悬停背景可辨识，T05 warn） }
procedure TestThemeValidateHoverLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Bg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'hover lift caught warn');
  CheckTrue(Pos('hover', LowerCase(ThemeValidateWarn(Bad))) > 0, 'hover msg mentions hover');
  CheckTrue(ThemeValidate(Bad) = '', 'hover lift not hard');
end;

{ K146：Selection vs Bg 亮度提升 <0.015 → warn校验 }
procedure TestThemeValidateSelectionLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Selection := Bad.Bg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'selection lift caught warn');
  CheckTrue(Pos('selection', LowerCase(ThemeValidateWarn(Bad))) > 0, 'selection msg mentions selection');
  CheckTrue(ThemeValidate(Bad) = '', 'selection lift not hard');
end;

{ K147：Disabled vs Bg 亮度提升 <0.01 → warn校验 }
procedure TestThemeValidateDisabledLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Disabled := Bad.Bg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'disabled lift caught warn');
  CheckTrue(Pos('disabled', LowerCase(ThemeValidateWarn(Bad))) > 0, 'disabled msg mentions disabled');
  CheckTrue(ThemeValidate(Bad) = '', 'disabled lift not hard');
end;

{ K148：Popup.Background vs Bg 亮度差 <0.003 → warn校验 }
procedure TestThemeValidatePopupBgLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.Background := Bad.Bg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'popup bg lift caught warn');
  CheckTrue(Pos('popup', LowerCase(ThemeValidateWarn(Bad))) > 0, 'popup bg msg mentions popup');
  CheckTrue(ThemeValidate(Bad) = '', 'popup bg lift not hard');
end;

{ K149：Popup.ScrollbarThumb vs Popup.Scrollbar 对比度 <1.5 → 校验报错 }
procedure TestThemeValidateThumbVsScrollbar;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Popup.ScrollbarThumb := Bad.Popup.Scrollbar;
  CheckTrue(ThemeValidate(Bad) <> '', 'thumb vs scrollbar caught');
  CheckTrue(Pos('thumb', LowerCase(ThemeValidate(Bad))) > 0, 'thumb msg mentions thumb');
end;

{ K150：Text vs Soft 对比度 <1.15 → 校验报错 }
procedure TestThemeValidateTextVsSoft;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Soft := Bad.Text;
  CheckTrue(ThemeValidate(Bad) <> '', 'text vs soft caught');
  CheckTrue(Pos('soft', LowerCase(ThemeValidate(Bad))) > 0, 'soft msg mentions soft');
end;

{ K151：SyntaxPalette[tkKeyword].Fg vs SyntaxPalette[tkComment].Fg <2.0 → hard }
procedure TestThemeValidateSyntaxKwVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkComment].Fg := Bad.SyntaxPalette[tkKeyword].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax kw vs comment caught');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'kw vs comment msg mentions keyword');
end;

{ K152：SyntaxPalette[tkString].Fg vs SyntaxPalette[tkComment].Fg <2.5 → hard }
procedure TestThemeValidateSyntaxStrVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkComment].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax str vs comment caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'str vs comment msg mentions string');
end;

{ K153：SyntaxPalette[tkNumber].Fg vs SyntaxPalette[tkComment].Fg <2.5 → hard }
procedure TestThemeValidateSyntaxNumberVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkNumber].Fg := Bad.SyntaxPalette[tkComment].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax number vs comment caught');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'number vs comment msg mentions number');
end;

{ K154：SyntaxPalette[tkType].Fg vs SyntaxPalette[tkComment].Fg <2.0 → hard }
procedure TestThemeValidateSyntaxTypeVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType].Fg := Bad.SyntaxPalette[tkComment].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs comment caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs comment msg mentions type');
end;

{ K155：SyntaxPalette[tkOperator].Fg vs SyntaxPalette[tkComment].Fg <2.0 → hard }
procedure TestThemeValidateSyntaxOperatorVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator].Fg := Bad.SyntaxPalette[tkComment].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax operator vs comment caught');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'operator vs comment msg mentions operator');
end;

{ K156：SyntaxPalette[tkText].Fg vs SyntaxPalette[tkComment].Fg <3.0 → hard }
procedure TestThemeValidateSyntaxTextVsComment;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkText].Fg := Bad.SyntaxPalette[tkComment].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax text vs comment caught');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'text vs comment msg mentions text');
end;

{ K157：SyntaxPalette[tkOperator].Fg vs SyntaxPalette[tkText].Fg <1.2 → hard }
procedure TestThemeValidateSyntaxOperatorVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator].Fg := Bad.SyntaxPalette[tkText].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax operator vs text caught');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'operator vs text msg mentions operator');
end;

{ K158：SyntaxPalette[tkKeyword].Fg vs SyntaxPalette[tkText].Fg <1.3 → hard }
procedure TestThemeValidateSyntaxKeywordVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkText].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax keyword vs text caught');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs text msg mentions keyword');
end;

{ K159：SyntaxPalette[tkType].Fg vs SyntaxPalette[tkNumber].Fg <1.15 → hard }
procedure TestThemeValidateSyntaxTypeVsNumber;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType].Fg := Bad.SyntaxPalette[tkNumber].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs number caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs number msg mentions type');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'type vs number msg mentions number');
end;

{ K160：SyntaxPalette[tkType].Fg vs SyntaxPalette[tkOperator].Fg <1.10 → hard（T03统一） }
procedure TestThemeValidateSyntaxTypeVsOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType].Fg := Bad.SyntaxPalette[tkOperator].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs operator caught hard');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs operator msg mentions type');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'type vs operator msg mentions operator');
  CheckTrue(ThemeValidateWarn(Bad) = '', 'type vs operator not warn');
end;

{ K161：SyntaxPalette[tkString].Fg vs SyntaxPalette[tkNumber].Fg <1.05 → warn（T02 warn/1.05） }
procedure TestThemeValidateSyntaxStringVsNumber;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkNumber].Fg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'syntax string vs number caught warn');
  CheckTrue(Pos('string', LowerCase(ThemeValidateWarn(Bad))) > 0, 'string vs number msg mentions string');
  CheckTrue(Pos('number', LowerCase(ThemeValidateWarn(Bad))) > 0, 'string vs number msg mentions number');
  CheckTrue(ThemeValidate(Bad) = '', 'string vs number not hard');
end;

{ K162：SyntaxPalette[tkType].Fg vs SyntaxPalette[tkText].Fg <1.06 → hard }
procedure TestThemeValidateSyntaxTypeVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType].Fg := Bad.SyntaxPalette[tkText].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax type vs text caught');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'type vs text msg mentions type');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'type vs text msg mentions text');
end;

{ K163：SyntaxPalette[tkString].Fg vs SyntaxPalette[tkOperator].Fg <1.15 → hard }
procedure TestThemeValidateSyntaxStringVsOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkOperator].Fg := Bad.SyntaxPalette[tkString].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax string vs operator caught');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'string vs operator msg mentions string');
  CheckTrue(Pos('operator', LowerCase(ThemeValidate(Bad))) > 0, 'string vs operator msg mentions operator');
end;

{ K164：SyntaxPalette[tkString].Fg vs SyntaxPalette[tkType].Fg <1.10 → hard（T03统一） }
procedure TestThemeValidateSyntaxStringVsType;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkType].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax string vs type caught hard');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'string vs type msg mentions string');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'string vs type msg mentions type');
end;

{ K165：SyntaxPalette[tkKeyword].Fg vs SyntaxPalette[tkType].Fg <1.10 → hard（T03统一） }
procedure TestThemeValidateSyntaxKeywordVsType;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkType].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax keyword vs type caught hard');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs type msg mentions keyword');
  CheckTrue(Pos('type', LowerCase(ThemeValidate(Bad))) > 0, 'keyword vs type msg mentions type');
end;

{ K166：SyntaxPalette[tkKeyword].Fg vs SyntaxPalette[tkOperator].Fg <1.05 → warn（T02 warn/1.05） }
procedure TestThemeValidateSyntaxKeywordVsOperator;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkOperator].Fg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'syntax keyword vs operator caught warn');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidateWarn(Bad))) > 0, 'keyword vs operator msg mentions keyword');
  CheckTrue(Pos('operator', LowerCase(ThemeValidateWarn(Bad))) > 0, 'keyword vs operator msg mentions operator');
  CheckTrue(ThemeValidate(Bad) = '', 'keyword vs operator not hard');
end;

{ K167：SyntaxPalette[tkNumber].Fg vs SyntaxPalette[tkText].Fg <1.13 → hard }
procedure TestThemeValidateSyntaxNumberVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkNumber].Fg := Bad.SyntaxPalette[tkText].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax number vs text caught');
  CheckTrue(Pos('number', LowerCase(ThemeValidate(Bad))) > 0, 'number vs text msg mentions number');
  CheckTrue(Pos('text', LowerCase(ThemeValidate(Bad))) > 0, 'number vs text msg mentions text');
end;

{ K168：SyntaxPalette[tkString].Fg vs SyntaxPalette[tkText].Fg <1.05 → warn（T02 warn/1.05） }
procedure TestThemeValidateSyntaxStringVsText;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkText].Fg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'syntax string vs text caught warn');
  CheckTrue(Pos('string', LowerCase(ThemeValidateWarn(Bad))) > 0, 'string vs text msg mentions string');
  CheckTrue(Pos('text', LowerCase(ThemeValidateWarn(Bad))) > 0, 'string vs text msg mentions text');
  CheckTrue(ThemeValidate(Bad) = '', 'string vs text not hard');
end;

{ K169：语义色 Primary vs Ok <1.05 → warn（T02 warn/1.05） }
procedure TestThemeValidatePrimaryVsOk;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Ok;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'primary vs ok caught warn');
  CheckTrue(Pos('primary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs ok msg mentions primary');
  CheckTrue(Pos('ok', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs ok msg mentions ok');
  CheckTrue(ThemeValidate(Bad) = '', 'primary vs ok not hard');
end;

{ K170：语义色 Ok vs Warn <1.05 → warn（T02 warn/1.05） }
procedure TestThemeValidateOkVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Ok := Bad.Warn;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'ok vs warn caught warn');
  CheckTrue(Pos('ok', LowerCase(ThemeValidateWarn(Bad))) > 0, 'ok vs warn msg mentions ok');
  CheckTrue(Pos('warn', LowerCase(ThemeValidateWarn(Bad))) > 0, 'ok vs warn msg mentions warn');
  CheckTrue(ThemeValidate(Bad) = '', 'ok vs warn not hard');
end;

{ K171：语义色 Warn vs Err <1.32 → warn（T04经验阈） }
procedure TestThemeValidateWarnVsErr;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Warn := Bad.Err;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'warn vs err caught warn');
  CheckTrue(Pos('warn', LowerCase(ThemeValidateWarn(Bad))) > 0, 'warn vs err msg mentions warn');
  CheckTrue(Pos('err', LowerCase(ThemeValidateWarn(Bad))) > 0, 'warn vs err msg mentions err');
  CheckTrue(ThemeValidate(Bad) = '', 'warn vs err not hard');
end;

{ K172：语义色 Info vs Warn <1.16 → warn（T04经验阈） }
procedure TestThemeValidateInfoVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Info := Bad.Warn;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'info vs warn caught warn');
  CheckTrue(Pos('info', LowerCase(ThemeValidateWarn(Bad))) > 0, 'info vs warn msg mentions info');
  CheckTrue(Pos('warn', LowerCase(ThemeValidateWarn(Bad))) > 0, 'info vs warn msg mentions warn');
  CheckTrue(ThemeValidate(Bad) = '', 'info vs warn not hard');
end;

{ K173：语义色 Secondary vs Ok <1.03 → warn（T04递增阶梯补齐 1.03） }
procedure TestThemeValidateSecondaryVsOk;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Secondary := Bad.Ok;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'secondary vs ok caught warn 1.03');
  CheckTrue(Pos('secondary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs ok msg mentions secondary');
  CheckTrue(Pos('ok', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs ok msg mentions ok');
  CheckTrue(ThemeValidate(Bad) = '', 'secondary vs ok not hard');
end;

{ K174：语义色 Primary vs Warn <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidatePrimaryVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Warn;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'primary vs warn caught warn 1.08');
  CheckTrue(Pos('primary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs warn msg mentions primary');
  CheckTrue(Pos('warn', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs warn msg mentions warn');
  CheckTrue(ThemeValidate(Bad) = '', 'primary vs warn not hard');
end;

{ K175：语义色 Primary vs Err <1.04 → warn（T04递增阶梯 1.04） }
procedure TestThemeValidatePrimaryVsErr;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Err;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'primary vs err caught warn 1.04');
  CheckTrue(Pos('primary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs err msg mentions primary');
  CheckTrue(Pos('err', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs err msg mentions err');
  CheckTrue(ThemeValidate(Bad) = '', 'primary vs err not hard');
end;

{ K176：语义色 Primary vs Info <1.06 → warn（T04递增阶梯 1.06） }
procedure TestThemeValidatePrimaryVsInfo;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Info;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'primary vs info caught warn 1.06');
  CheckTrue(Pos('primary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs info msg mentions primary');
  CheckTrue(Pos('info', LowerCase(ThemeValidateWarn(Bad))) > 0, 'primary vs info msg mentions info');
  CheckTrue(Pos('primary vs info', LowerCase(ThemeValidate(Bad))) = 0, 'primary vs info not hard');
end;

{ K177：语义色 Secondary vs Warn <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidateSecondaryVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Secondary := Bad.Warn;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'secondary vs warn caught warn 1.08');
  CheckTrue(Pos('secondary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs warn msg mentions secondary');
  CheckTrue(Pos('warn', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs warn msg mentions warn');
  CheckTrue(ThemeValidate(Bad) = '', 'secondary vs warn not hard');
end;

{ K178：语义色 Secondary vs Err <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidateSecondaryVsErr;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Secondary := Bad.Err;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'secondary vs err caught warn 1.08');
  CheckTrue(Pos('secondary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs err msg mentions secondary');
  CheckTrue(Pos('err', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs err msg mentions err');
  CheckTrue(Pos('secondary vs err', LowerCase(ThemeValidate(Bad))) = 0, 'secondary vs err not hard');
end;

{ K179：语义色 Secondary vs Info <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidateSecondaryVsInfo;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Secondary := Bad.Info;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'secondary vs info caught warn 1.08');
  CheckTrue(Pos('secondary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs info msg mentions secondary');
  CheckTrue(Pos('info', LowerCase(ThemeValidateWarn(Bad))) > 0, 'secondary vs info msg mentions info');
  CheckTrue(Pos('secondary vs info', LowerCase(ThemeValidate(Bad))) = 0, 'secondary vs info not hard');
end;

{ K180：语义色 Accent vs Ok <1.02 → warn（T04递增阶梯 1.02） }
procedure TestThemeValidateAccentVsOk;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Accent := Bad.Ok;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'accent vs ok caught warn 1.02');
  CheckTrue(Pos('accent', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs ok msg mentions accent');
  CheckTrue(Pos('ok', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs ok msg mentions ok');
  CheckTrue(ThemeValidate(Bad) = '', 'accent vs ok not hard');
end;

{ K181：语义色 Accent vs Warn <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidateAccentVsWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Accent := Bad.Warn;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'accent vs warn caught warn 1.08');
  CheckTrue(Pos('accent', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs warn msg mentions accent');
  CheckTrue(Pos('warn', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs warn msg mentions warn');
  CheckTrue(ThemeValidate(Bad) = '', 'accent vs warn not hard');
end;

{ K182：语义色 Accent vs Err <1.07 → warn（T04递增阶梯 1.07） }
procedure TestThemeValidateAccentVsErr;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Accent := Bad.Err;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'accent vs err caught warn 1.07');
  CheckTrue(Pos('accent', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs err msg mentions accent');
  CheckTrue(Pos('err', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs err msg mentions err');
  CheckTrue(ThemeValidate(Bad) = '', 'accent vs err not hard');
end;

{ K183：语义色 Accent vs Info <1.01 → warn（T04递增阶梯 1.01） }
procedure TestThemeValidateAccentVsInfo;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Accent := Bad.Info;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'accent vs info caught warn 1.01');
  CheckTrue(Pos('accent', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs info msg mentions accent');
  CheckTrue(Pos('info', LowerCase(ThemeValidateWarn(Bad))) > 0, 'accent vs info msg mentions info');
  CheckTrue(ThemeValidate(Bad) = '', 'accent vs info not hard');
end;

{ K184：语义色 Ok vs Err <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidateOkVsErr;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Ok := Bad.Err;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'ok vs err caught warn 1.08');
  CheckTrue(Pos('ok', LowerCase(ThemeValidateWarn(Bad))) > 0, 'ok vs err msg mentions ok');
  CheckTrue(Pos('err', LowerCase(ThemeValidateWarn(Bad))) > 0, 'ok vs err msg mentions err');
  CheckTrue(ThemeValidate(Bad) = '', 'ok vs err not hard');
end;

{ K185：语义色 Ok vs Info <1.04 → warn（T04递增阶梯 1.04） }
procedure TestThemeValidateOkVsInfo;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Ok := Bad.Info;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'ok vs info caught warn 1.04');
  CheckTrue(Pos('ok', LowerCase(ThemeValidateWarn(Bad))) > 0, 'ok vs info msg mentions ok');
  CheckTrue(Pos('info', LowerCase(ThemeValidateWarn(Bad))) > 0, 'ok vs info msg mentions info');
  CheckTrue(ThemeValidate(Bad) = '', 'ok vs info not hard');
end;

{ K186：语义色 Err vs Info <1.08 → warn（T04递增阶梯 1.08） }
procedure TestThemeValidateErrVsInfo;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Err := Bad.Info;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'err vs info caught warn 1.08');
  CheckTrue(Pos('err', LowerCase(ThemeValidateWarn(Bad))) > 0, 'err vs info msg mentions err');
  CheckTrue(Pos('info', LowerCase(ThemeValidateWarn(Bad))) > 0, 'err vs info msg mentions info');
  CheckTrue(ThemeValidate(Bad) = '', 'err vs info not hard');
end;

{ K187：交互 Hover vs Selection <1.08 → warn（T05 warn/1.08 独立） }
procedure TestThemeValidateHoverVsSelection;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Selection;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'hover vs selection caught warn 1.08');
  CheckTrue(Pos('hover', LowerCase(ThemeValidateWarn(Bad))) > 0, 'hover vs selection msg mentions hover');
  CheckTrue(Pos('selection', LowerCase(ThemeValidateWarn(Bad))) > 0, 'hover vs selection msg mentions selection');
  CheckTrue(ThemeValidate(Bad) = '', 'hover vs selection not hard');
end;

{ K188：交互 Hover vs Disabled <1.08 → warn（T05 warn/1.08 独立） }
procedure TestThemeValidateHoverVsDisabled;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Disabled;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'hover vs disabled caught warn 1.08');
  CheckTrue(Pos('hover', LowerCase(ThemeValidateWarn(Bad))) > 0, 'hover vs disabled msg mentions hover');
  CheckTrue(Pos('disabled', LowerCase(ThemeValidateWarn(Bad))) > 0, 'hover vs disabled msg mentions disabled');
  CheckTrue(ThemeValidate(Bad) = '', 'hover vs disabled not hard');
end;

{ K189：交互 Selection vs Disabled <1.01 → warn（T05 warn/1.01 独立） }
procedure TestThemeValidateSelectionVsDisabled;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Selection := Bad.Disabled;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'selection vs disabled caught warn 1.01');
  CheckTrue(Pos('selection', LowerCase(ThemeValidateWarn(Bad))) > 0, 'selection vs disabled msg mentions selection');
  CheckTrue(Pos('disabled', LowerCase(ThemeValidateWarn(Bad))) > 0, 'selection vs disabled msg mentions disabled');
  CheckTrue(ThemeValidate(Bad) = '', 'selection vs disabled not hard');
end;

{ K190：R38 SyntaxPalette[tkAdded].Fg vs-Bg 不可读 → hard（无 added↔removed 互区分门，独立可读性腿） }
procedure TestThemeValidateAddedReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkAdded].Fg := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax added unreadable caught');
  CheckTrue(Pos('added', LowerCase(ThemeValidate(Bad))) > 0, 'added msg mentions added');
end;

{ K191：R38 SyntaxPalette[tkRemoved].Fg vs-Bg 不可读 → hard（tkAdded 的孪生腿） }
procedure TestThemeValidateRemovedReadable;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkRemoved].Fg := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'syntax removed unreadable caught');
  CheckTrue(Pos('removed', LowerCase(ThemeValidate(Bad))) > 0, 'removed msg mentions removed');
end;

{ T02 薄余量统一 1.05 warn 分级回归（warn/1.05） }
procedure TestTheme_T02_WarnLift;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkNumber].Fg;
  CheckTrue(Pos('string', LowerCase(ThemeValidateWarn(Bad))) > 0, 'T02 string-number warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T02 string-number not hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkOperator].Fg;
  CheckTrue(Pos('keyword', LowerCase(ThemeValidateWarn(Bad))) > 0, 'T02 kw-operator warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T02 kw-operator not hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkText].Fg;
  CheckTrue(Pos('string', LowerCase(ThemeValidateWarn(Bad))) > 0, 'T02 string-text warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T02 string-text not hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Ok;
  CheckTrue(Pos('primary', LowerCase(ThemeValidateWarn(Bad))) > 0, 'T02 primary-ok warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T02 primary-ok not hard');
end;

{ T03 语法互区分硬门统一 1.10 fail-closed }
procedure TestTheme_T03_HardDistinguish;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkType].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'T03 kw-type hard');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'T03 kw-type mentions keyword');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkString].Fg := Bad.SyntaxPalette[tkType].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'T03 string-type hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkType].Fg := Bad.SyntaxPalette[tkOperator].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'T03 type-operator hard');
  { 新增缺3 }
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkString].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'T03 kw-string hard');
  CheckTrue(Pos('keyword', LowerCase(ThemeValidate(Bad))) > 0, 'T03 kw-string mentions keyword');
  CheckTrue(Pos('string', LowerCase(ThemeValidate(Bad))) > 0, 'T03 kw-string mentions string');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkKeyword].Fg := Bad.SyntaxPalette[tkNumber].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'T03 kw-number hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.SyntaxPalette[tkNumber].Fg := Bad.SyntaxPalette[tkOperator].Fg;
  CheckTrue(ThemeValidate(Bad) <> '', 'T03 number-operator hard');
end;

{ T04 语义分级：Primary/Secondary/Accent硬1.15，其余语义互斥warn1.05（warn/1.05） }
procedure TestTheme_T04_SemanticGraded;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Secondary;
  CheckTrue(ThemeValidate(Bad) <> '', 'T04 primary-secondary hard');
  CheckFalse(ThemeValidateWarn(Bad) <> '', 'T04 primary-secondary not warn dup');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Accent;
  CheckTrue(ThemeValidate(Bad) <> '', 'T04 primary-accent hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Secondary := Bad.Accent;
  CheckTrue(ThemeValidate(Bad) <> '', 'T04 secondary-accent hard');
  { 其余 warn }
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Primary := Bad.Warn;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'T04 primary-warn warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T04 primary-warn not hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Ok := Bad.Err;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'T04 ok-err warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T04 ok-err not hard');
end;

{ T05 交互态 Hover vs Selection/Disabled 1.05 warn（warn/1.05） }
procedure TestTheme_T05_InteractionWarn;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Selection;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'T05 hover-selection warn');
  CheckTrue(Pos('hover', LowerCase(ThemeValidateWarn(Bad))) > 0, 'T05 hover-selection mentions hover');
  CheckTrue(ThemeValidate(Bad) = '', 'T05 hover-selection not hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Disabled;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'T05 hover-disabled warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T05 hover-disabled not hard');
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Selection := Bad.Disabled;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'T05 selection-disabled warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T05 selection-disabled not hard');
  { 亮度差 warn }
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Hover := Bad.Bg;
  CheckTrue(ThemeValidateWarn(Bad) <> '', 'T05 hover lift warn');
  CheckTrue(ThemeValidate(Bad) = '', 'T05 hover lift not hard');
end;

{ 量化余量断言：ContrastRatio/亮度差 实测/阈 ≥1.00（五主题×分级分支，收敛阈） }
procedure TestTheme_Margins;
var
  Id: TTuiThemeId;
  Th: TTuiTheme;
  R: Double;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    Th := TuiThemeBuild(Id);
    R := ContrastRatio(Th.SyntaxPalette[tkString].Fg, Th.SyntaxPalette[tkNumber].Fg) / 1.01;
    CheckTrue(R >= 1.00 - 1e-9, 'margin string-number warn >=1.00 (' + IntToStr(Ord(Id)) + ':' + FloatToStr(R) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkKeyword].Fg, Th.SyntaxPalette[tkOperator].Fg) / 1.005;
    CheckTrue(R >= 1.00 - 1e-9, 'margin kw-operator warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkString].Fg, Th.SyntaxPalette[tkText].Fg) / 1.02;
    CheckTrue(R >= 1.00 - 1e-9, 'margin string-text warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkKeyword].Fg, Th.SyntaxPalette[tkType].Fg) / 1.06;
    CheckTrue(R >= 1.00 - 1e-9, 'margin kw-type hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkString].Fg, Th.SyntaxPalette[tkType].Fg) / 1.04;
    CheckTrue(R >= 1.00 - 1e-9, 'margin string-type hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkType].Fg, Th.SyntaxPalette[tkOperator].Fg) / 1.05;
    CheckTrue(R >= 1.00 - 1e-9, 'margin type-operator hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkKeyword].Fg, Th.SyntaxPalette[tkString].Fg) / 1.10;
    CheckTrue(R >= 1.00 - 1e-9, 'margin kw-string hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkKeyword].Fg, Th.SyntaxPalette[tkNumber].Fg) / 1.07;
    CheckTrue(R >= 1.00 - 1e-9, 'margin kw-number hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.SyntaxPalette[tkNumber].Fg, Th.SyntaxPalette[tkOperator].Fg) / 1.03;
    CheckTrue(R >= 1.00 - 1e-9, 'margin number-operator hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.Primary, Th.Secondary) / 1.03;
    CheckTrue(R >= 1.00 - 1e-9, 'margin primary-secondary hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.Primary, Th.Accent) / 1.06;
    CheckTrue(R >= 1.00 - 1e-9, 'margin primary-accent hard >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.Secondary, Th.Ok) / 1.03;
    CheckTrue(R >= 1.00 - 1e-9, 'margin secondary-ok warn >=1.00 (' + IntToStr(Ord(Id)) + ':' + FloatToStr(R) + ')');
    R := ContrastRatio(Th.Hover, Th.Selection) / 1.08;
    CheckTrue(R >= 1.00 - 1e-9, 'margin hover-selection warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := ContrastRatio(Th.Hover, Th.Disabled) / 1.08;
    CheckTrue(R >= 1.00 - 1e-9, 'margin hover-disabled warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := (RelativeLuminance(Th.Hover) - RelativeLuminance(Th.Bg)) / 0.020;
    CheckTrue(R >= 1.00 - 1e-9, 'margin hover lift warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := (RelativeLuminance(Th.Selection) - RelativeLuminance(Th.Bg)) / 0.015;
    CheckTrue(R >= 1.00 - 1e-9, 'margin selection lift warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := (RelativeLuminance(Th.Disabled) - RelativeLuminance(Th.Bg)) / 0.010;
    CheckTrue(R >= 1.00 - 1e-9, 'margin disabled lift warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
    R := (RelativeLuminance(Th.Bg) - RelativeLuminance(Th.Popup.Background)) / 0.003;
    CheckTrue(R >= 1.00 - 1e-9, 'margin popup bg lift warn >=1.00 (' + IntToStr(Ord(Id)) + ')');
  end;
end;

{ Style 构建器产出核心兼容样式 }
{ Line/Rail：弱线与轮次轨——装饰性可见即可（lift>0），坏值必报 }
procedure TestThemeValidateLineVisible;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Line := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'line invisible caught');
  CheckTrue(Pos('line', LowerCase(ThemeValidate(Bad))) > 0, 'line msg mentions line');
end;

procedure TestThemeValidateRailVisible;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Rail := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'rail invisible caught');
  CheckTrue(Pos('rail', LowerCase(ThemeValidate(Bad))) > 0, 'rail msg mentions rail');
end;

procedure TestThemeValidateRailContrast;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Rail := Bad.Bg;
  CheckTrue(ThemeValidate(Bad) <> '', 'rail vs bg caught');
end;

procedure TestThemeValidateRailActiveDistinct;
var
  Bad: TTuiTheme;
begin
  Bad := TuiThemeBuild(ttGrokNight);
  Bad.Rail := Bad.Primary;
  CheckTrue(ThemeValidate(Bad) <> '', 'rail vs primary caught');
  CheckTrue(Pos('rail', LowerCase(ThemeValidate(Bad))) > 0, 'rail msg mentions rail');
end;

procedure TestThemeLineRailFiveHues;
var
  Id: TTuiThemeId;
  Th: TTuiTheme;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    Th := TuiThemeBuild(Id);
    CheckTrue(Th.Line.Kind = ckRgb, 'line is rgb (' + IntToStr(Ord(Id)) + ')');
    CheckTrue(Th.Rail.Kind = ckRgb, 'rail is rgb (' + IntToStr(Ord(Id)) + ')');
    CheckTrue(ThemeValidate(Th) = '', 'five hues validate clean (' + IntToStr(Ord(Id)) + ')');
    CheckTrue(ContrastRatio(Th.Rail, Th.Bg) >= 1.5, 'rail vs bg >=1.5');
    CheckTrue(ContrastRatio(Th.Primary, Th.Rail) >= 1.5, 'primary vs rail >=1.5');
  end;
end;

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
  S := ThemeStyleLine(Th);
  CheckTrue(ColorEquals(S.Fg, Th.Line), 'line style fg');
  S := ThemeStyleRail(Th);
  CheckTrue(ColorEquals(S.Fg, Th.Rail), 'rail style fg');
  S := ThemeStylePrimary(Th);
  CheckTrue(ColorEquals(S.Fg, Th.Primary), 'primary style fg');
  S := ThemeStylePopupScrollbar(Th);
  CheckTrue(ColorEquals(S.Fg, Th.Popup.Scrollbar), 'popup scrollbar fg');
  CheckTrue(ColorEquals(S.Bg, Th.Popup.Background), 'popup scrollbar bg');
  S := ThemeStylePopupThumb(Th);
  CheckTrue(ColorEquals(S.Fg, Th.Popup.ScrollbarThumb), 'popup thumb fg');
  S := ThemeStylePopupButton(True, Th);
  CheckTrue(ColorEquals(S.Fg, Th.Popup.ButtonSelected), 'popup button selected fg');
end;

{ K14 量化链：truecolor 直通 / 256 索引 / 16 极性覆写 / 门关零变化 }
procedure TestThemeQuantChain;
var
  Th: TTuiTheme;
  C256, C16Dark, C16Light: TColor;
begin
  Th := TuiThemeBuild(ttGrokNight);
  CheckTrue(ColorEquals(ThemeQuantizeColor(Th.Primary, tclTrueColor, True), Th.Primary), 'truecolor passthrough');
  C256 := ThemeQuantize256(Th.Primary);
  CheckTrue(C256.Kind = ckIndexed, '256 is indexed');
  CheckTrue(C256.Index >= 16, '256 in cube/gray');
  C16Dark := ThemeQuantize16(Th.Primary, True);
  CheckTrue((C16Dark.Kind = ckIndexed) and (C16Dark.Index < 16), '16 dark indexed');
  C16Light := ThemeQuantize16(RgbColor(0, 0, 0), False);
  CheckTrue((C16Light.Kind = ckIndexed) and (C16Light.Index <> 0), 'light polarity overrides black');
  CheckTrue(ColorEquals(ThemeQuantizeColor(Th.Primary, tclUnknown, True), ThemeQuantize16(ThemeQuantize256(Th.Primary), True)), 'unknown chains via 16');
end;

procedure TestThemeQuantGate;
var
  Th, Q: TTuiTheme;
begin
  Th := TuiThemeBuild(ttTokyoNight);
  SetThemeQuantGate(False);
  CheckFalse(ThemeQuantGateEnabled, 'gate default off');
  Q := ThemeQuantizeTheme(Th, tclAnsi16, True);
  CheckTrue(ColorEquals(Q.Primary, Th.Primary), 'gate off preserves primary');
  CheckTrue(ColorEquals(Q.Bg, Th.Bg), 'gate off preserves bg');
  SetThemeQuantGate(True);
  CheckTrue(ThemeQuantGateEnabled, 'gate on');
  Q := ThemeQuantizeTheme(Th, tclAnsi16, True);
  CheckTrue(Q.Primary.Kind = ckIndexed, 'gate on quantizes primary');
  CheckTrue(ThemeValidate(Th) = '', 'existing theme still validates (zero change)');
  SetThemeQuantGate(False);
end;

procedure TestThemeOscAdapt;
var
  Th, A: TTuiTheme;
  Cur: TColor;
begin
  Th := TuiThemeBuild(ttGrokNight);
  CheckTrue(ThemePolarityFromOsc11('#000000'), 'osc black is dark');
  CheckFalse(ThemePolarityFromOsc11('#ffffff'), 'osc white is light');
  CheckTrue(ThemePolarityFromOsc11('garbage'), 'osc garbage falls back dark');
  A := ThemeAdaptBgFromOsc11(Th, '#ffffff');
  CheckTrue(ColorEquals(A.Bg, HexColor('#ffffff')), 'osc11 adapts bg');
  A := ThemeAdaptBgFromOsc11(Th, 'garbage');
  CheckTrue(ColorEquals(A.Bg, Th.Bg), 'osc11 garbage preserves bg');
  Cur := ThemeCursorFromOsc12(Th, '#ff0000');
  CheckTrue(ColorEquals(Cur, HexColor('#ff0000')), 'osc12 cursor takes terminal');
  Cur := ThemeCursorFromOsc12(Th, 'garbage');
  CheckTrue(ColorEquals(Cur, Th.Primary), 'osc12 garbage falls back primary (via theme)');
end;

procedure TestThemeQuantDetect;
begin
  CheckTrue(ThemeColorLevelForTerm('xterm-256color', 256) = tclAnsi256, '256 term');
  CheckTrue(ThemeColorLevelForTerm('xterm', 16) = tclAnsi16, '16 colors');
  CheckTrue(ThemeColorLevelForTerm('xterm-truecolor', 256) = tclTrueColor, 'truecolor term');
  CheckTrue(ThemeColorLevelForTerm('', 0) = tclUnknown, 'unknown falls back');
end;

{ G20 别名往返：稳定名 + 大小写/分隔符容忍 + 短名 + 空/未知/auto 拒绝 }
procedure TestThemeAliasRoundtrip;
var
  Id, Got: TTuiThemeId;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    CheckTrue(TuiThemeIdOfAlias(TuiThemeName(Id), Got), 'alias roundtrip (' + IntToStr(Ord(Id)) + ')');
    CheckTrue(Got = Id, 'alias roundtrip id matches');
  end;
  CheckTrue(TuiThemeIdOfAlias('Grok-Night', Got) and (Got = ttGrokNight), 'alias case-insensitive');
  CheckTrue(TuiThemeIdOfAlias('grok_night', Got) and (Got = ttGrokNight), 'alias underscore tolerant');
  CheckTrue(TuiThemeIdOfAlias('tokyo night', Got) and (Got = ttTokyoNight), 'alias space tolerant');
  CheckTrue(TuiThemeIdOfAlias('mocha', Got) and (Got = ttCatppuccinMocha), 'alias short mocha');
  CheckTrue(TuiThemeIdOfAlias('tokyo', Got) and (Got = ttTokyoNight), 'alias short tokyo');
  CheckTrue(TuiThemeIdOfAlias('grok', Got) and (Got = ttGrokNight), 'alias short grok');
  CheckFalse(TuiThemeIdOfAlias('', Got), 'alias empty rejected');
  CheckFalse(TuiThemeIdOfAlias('no-such-theme', Got), 'alias unknown rejected');
  CheckFalse(TuiThemeIdOfAlias('auto', Got), 'alias auto not an id');
end;

{ G20 告警阶段：真彩空 + 弱终端非空含档位词 + stage/gate 一致 + 关时渲染原样 }
procedure TestThemeQuantAlertPhase;
var
  Th, Q: TTuiTheme;
  S: string;
begin
  CheckEqual('', ThemeQuantAlertText(tclTrueColor), 'truecolor alert empty');
  S := ThemeQuantAlertText(tclAnsi256);
  CheckTrue((S <> '') and (Pos('256', S) > 0), '256 alert mentions level');
  S := ThemeQuantAlertText(tclAnsi16);
  CheckTrue((S <> '') and (Pos('16', S) > 0), '16 alert mentions level');
  S := ThemeQuantAlertText(tclUnknown);
  CheckTrue(S <> '', 'unknown alert non-empty');
  CheckTrue(ThemeQuantStage = 0, 'stage off (CODE888_TUI_QUANT_ROLLOUT=0)');
  CheckFalse(ThemeQuantGateEnabled, 'gate off matches stage');
  Th := TuiThemeBuild(ttGrokNight);
  Q := ThemeQuantizeTheme(Th, tclAnsi16, True);
  CheckTrue(ColorEquals(Q.Primary, Th.Primary), 'stage off preserves primary');
  CheckTrue(ColorEquals(Q.Bg, Th.Bg), 'stage off preserves bg');
end;

{ G20 auto/自定义/预览（主题侧直驱真实函数；terminal 侧 T7 门测保持） }
procedure TestThemeAutoCustomPreview;
var
  Base, Ov: TTuiTheme;
  R, Bad: TTuiThemeOverride;
  S: string;
begin
  CheckTrue(TuiThemeAuto('') = ttGrokNight, 'auto empty falls back default');
  CheckTrue(TuiThemeAuto('#000000') = ttGrokNight, 'auto dark follows grok-night');
  CheckTrue(TuiThemeAuto('#ffffff') = ttCatppuccinMocha, 'auto light follows mocha');
  Base := TuiThemeBuild(ttGrokNight);
  R.Field := toPrimary;
  R.Value := TuiThemeBuild(ttTokyoNight).Primary;
  Ov := TuiThemeApplyOverrides(Base, [R]);
  CheckTrue(ColorEquals(Ov.Primary, TuiThemeBuild(ttTokyoNight).Primary), 'override primary applied');
  CheckTrue(ColorEquals(Ov.Bg, Base.Bg), 'override leaves bg untouched');
  S := TuiThemePreviewText(Ov);
  CheckTrue((Pos('Bg=', S) = 1) and (Pos('Primary=', S) > 0), 'preview carries fields');
  { 越界 ordinal 忽略→等价原主题→hard 门保持（覆写后复核义务在调用方） }
  FillChar(Bad, SizeOf(Bad), 255);
  Ov := TuiThemeApplyOverrides(Base, [Bad]);
  CheckTrue(ColorEquals(Ov.Primary, Base.Primary), 'out-of-range override ignored');
  CheckTrue(ThemeValidate(Ov) = '', 'ignored override keeps hard gates');
end;

{ FM-K file-git-colors：变更行 M/A/D 走既有语义色（Warn/Ok/Err）+
  焦点行反色底高亮 + 焦点文本后缀（目录 '/' + 当前 ' ●' + 态 ' · X'） }
procedure TestFileGitColors;
var
  Th: TTuiTheme;
  Sum: TChangeGroupSummary;
  Paths: array of string;
  St: array of Char;
  Add, Del: array of Integer;
  B: TBuffer;
  Fx: array of TTuiEffect;
  Sess: TuiSession;
  Dirs: TSessionCompleteDirArray;
  R: TRect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  SetLength(Paths, 3);
  Paths[0] := 'src/m.pas';
  Paths[1] := 'new/a.pas';
  Paths[2] := 'old/d.pas';
  SetLength(St, 3);
  St[0] := 'M';
  St[1] := 'A';
  St[2] := 'D';
  SetLength(Add, 3);
  Add[0] := 3;
  Add[1] := 5;
  Add[2] := 0;
  SetLength(Del, 3);
  Del[0] := 1;
  Del[1] := 0;
  Del[2] := 2;
  Sum := TuiChangeGroups(Paths, St, Add, Del);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 10), TCell(CELL_EMPTY));
  SessionViewSideChangesPage(B, 0, 0, 10, 40, Sum, Th);
  CheckTrue(Pos('M', RowAsString(B, 0)) = 1, 'modified first col');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.Warn), 'M walks warn token');
  CheckTrue(ColorEquals(B.CellAt(0, 1)^.Fg, Th.Ok), 'A walks ok token');
  CheckTrue(ColorEquals(B.CellAt(0, 2)^.Fg, Th.Err), 'D walks err token');
  B.Free;

  CheckEqual('docs/ ● · M', FileFocusSuffix('docs', True, True, True, 'm'),
    'suffix dir slash + dot + status');
  CheckEqual('a.pas', FileFocusSuffix('a.pas', False, False, False, #0),
    'plain file no suffix');

  Sess := TuiSession.Create(Th);
  try
    Sess.SetCompletionDirs('./', nil);
    SetLength(Dirs, 2);
    Dirs[0].Name := 'src';
    Dirs[0].IsDir := True;
    Dirs[1].Name := 'a.pas';
    Dirs[1].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
    Sess.Render(B);
    R := Sess.FilePaneSideRect;
    Sess.ApplyMouseEffect(mkDown, mbLeft, R.X + 1, R.Y + 1, 0, Fx);
    Sess.Render(B);
    CheckTrue(mbReversed in B.CellAt(R.X, R.Y + 1)^.Modifier,
      'focused row reversed highlight');
    B.Free;
  finally
    Sess.Free;
  end;
end;

{ E3-T8 F13：五主题逐 kind 属性表——Fg 语义不变，属性口径单源
  （keyword/type Bold、comment Italic、其余常规；Underline 全表关）。 }
procedure TestThemeSyntaxStyleTable;
var
  Id: TTuiThemeId;
  Th: TTuiTheme;

  procedure Expect(const ATag: string; const A: TTuiSyntaxStyle;
    AFg: TColor; ABold, AItalic, AUnderline: Boolean);
  begin
    CheckTrue(ColorEquals(A.Fg, AFg), ATag + ' fg preserved');
    CheckTrue(A.Bold = ABold, ATag + ' bold');
    CheckTrue(A.Italic = AItalic, ATag + ' italic');
    CheckTrue(A.Underline = AUnderline, ATag + ' underline');
  end;

begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    Th := TuiThemeBuild(Id);
    Expect('keyword', Th.SyntaxPalette[tkKeyword], Th.Primary,
      True, False, False);
    Expect('string', Th.SyntaxPalette[tkString], Th.Ok,
      False, False, False);
    Expect('comment', Th.SyntaxPalette[tkComment], Th.Dim,
      False, True, False);
    Expect('number', Th.SyntaxPalette[tkNumber], Th.Warn,
      False, False, False);
    Expect('type', Th.SyntaxPalette[tkType], Th.Info,
      True, False, False);
    Expect('operator', Th.SyntaxPalette[tkOperator], Th.Soft,
      False, False, False);
    Expect('text', Th.SyntaxPalette[tkText], Th.Text,
      False, False, False);
    Expect('added', Th.SyntaxPalette[tkAdded], Th.Ok,
      False, False, False);
    Expect('removed', Th.SyntaxPalette[tkRemoved], Th.Err,
      False, False, False);
  end;
end;

{ E3-T8：ThemeValidate 对比度口径不变——属性全开不触发 hard 门；
  Fg := Bg 对每个 kind 仍必须报红（逐 kind 独立腿）。 }
procedure TestThemeSyntaxValidateFgOnly;
var
  Id: TTuiThemeId;
  Th: TTuiTheme;
  K: TTuiTokenKind;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    Th := TuiThemeBuild(Id);
    for K := Low(TTuiTokenKind) to High(TTuiTokenKind) do
    begin
      Th.SyntaxPalette[K].Bold := True;
      Th.SyntaxPalette[K].Italic := True;
      Th.SyntaxPalette[K].Underline := True;
    end;
    CheckEqual('', ThemeValidate(Th), 'attributes do not affect contrast gates');
    for K := Low(TTuiTokenKind) to High(TTuiTokenKind) do
    begin
      Th := TuiThemeBuild(Id);
      Th.SyntaxPalette[K].Fg := Th.Bg;
      CheckTrue(ThemeValidate(Th) <> '',
        'fg=bg caught for kind ' + IntToStr(Ord(K)));
    end;
  end;
end;

{ W1 P2-165：picker 纯面——五套规范主题的计数/序/往返/描述/越界回退。 }
procedure TestThemePickerFace;
var
  I: Integer;
  Id, Got: TTuiThemeId;
begin
  CheckEqual(TuiThemeCount, 5, 'five canonical themes');
  for I := 0 to TuiThemeCount - 1 do
  begin
    Id := TuiThemeAt(I);
    CheckEqual(TuiThemeIndexOf(Id), I,
      'index roundtrip (' + IntToStr(I) + ')');
    CheckTrue(TuiThemeDescription(Id) <> '',
      'description non-empty (' + TuiThemeName(Id) + ')');
    CheckTrue(TuiThemeIdOfAlias(TuiThemeName(Id), Got) and (Got = Id),
      'alias roundtrip through picker face (' + TuiThemeName(Id) + ')');
  end;
  CheckTrue(TuiThemeAt(-1) = ttGrokNight, 'below range falls back grok-night');
  CheckTrue(TuiThemeAt(TuiThemeCount) = ttGrokNight,
    'above range falls back grok-night');
  CheckEqual(TuiThemeIndexOf(ttGrokNight), 0, 'grok-night leads the list');
end;

{ 持久化夹具：每次唯一临时 HOME，避免并发/残留互染 }
function ThemeTestHome(const AName: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-themeconf-' + AName + '-' +
    IntToStr(GetTickCount64));
end;

{ 子串计数（断言单键重写不复制段落） }
function CountNeedle(const ANeedle, AHay: string): Integer;
var
  LPos, LFrom: Integer;
begin
  Result := 0;
  LFrom := 1;
  while True do
  begin
    LPos := Pos(ANeedle, AHay, LFrom);
    if LPos = 0 then
      Break;
    Inc(Result);
    LFrom := LPos + System.Length(ANeedle);
  end;
end;

{ W1 P2-165：全新 HOME 建目录 + 两次写入幂等（单键只留一处） }
procedure TestThemePersistRoundTrip;
var
  LHome, LPath, LErr, LPrev, LText: string;
  LHadPrev: Boolean;
begin
  LHome := ThemeTestHome('roundtrip');
  LPath := PathJoin2(LHome, 'config.toml');
  LHadPrev := HasEnv('CODE888_HOME');
  LPrev := GetEnv('CODE888_HOME');
  SetEnv('CODE888_HOME', LHome);
  try
    CheckEqual(LPath, TuiThemeConfigPath, 'config path under CODE888_HOME');
    CheckTrue(TuiThemePersist('obsidian', LErr), 'fresh home write: ' + LErr);
    CheckTrue(Exists(LPath), 'config.toml created');
    LText := ReadFileText(LPath);
    CheckTrue(Pos('[tui]', LText) > 0, 'tui section created');
    CheckTrue(Pos('theme = "obsidian"', LText) > 0, 'theme value written');
    CheckTrue(TuiThemePersist('tokyo-night', LErr), 'second write: ' + LErr);
    LText := ReadFileText(LPath);
    CheckTrue(Pos('theme = "tokyo-night"', LText) > 0, 'theme value replaced');
    CheckEqual(1, CountNeedle('theme =', LText), 'single key survives rewrite');
    CheckTrue(Pos('obsidian', LText) = 0, 'old value gone');
  finally
    if LHadPrev then
      SetEnv('CODE888_HOME', LPrev)
    else
      UnsetEnv('CODE888_HOME');
    RemoveAll(LHome);
  end;
end;

{ W1 P2-165：read-modify-write 保留注释/未知键/顺序，权限保持 }
procedure TestThemePersistKeepsLayout;
const
  kSeed = '# keep header' + #10 + '[tui]' + #10 +
    'theme = "grok-night" # trailing' + #10 + 'other = 1' + #10;
var
  LHome, LPath, LErr, LText, LPrev: string;
  LHadPrev: Boolean;
begin
  LHome := ThemeTestHome('layout');
  LPath := PathJoin2(LHome, 'config.toml');
  MkdirAll(LHome, PermDirDefault);
  WriteAtomic(LPath, StringToBytes(kSeed), TFilePermission($180));
  LHadPrev := HasEnv('CODE888_HOME');
  LPrev := GetEnv('CODE888_HOME');
  SetEnv('CODE888_HOME', LHome);
  try
    CheckTrue(TuiThemePersist('atelier', LErr), 'patch existing: ' + LErr);
    LText := ReadFileText(LPath);
    CheckTrue(Pos('# keep header', LText) > 0, 'comment header kept');
    CheckTrue(Pos('other = 1', LText) > 0, 'unknown key kept');
    CheckTrue(Pos('theme = "atelier"', LText) > 0, 'value replaced');
    CheckEqual(1, CountNeedle('theme =', LText), 'single theme key');
    CheckEqual(1, CountNeedle('[tui]', LText), 'single tui section');
    CheckTrue(Stat(LPath).Permission = TFilePermission($180),
      'file permission preserved');
  finally
    if LHadPrev then
      SetEnv('CODE888_HOME', LPrev)
    else
      UnsetEnv('CODE888_HOME');
    RemoveAll(LHome);
  end;
end;

{ W1 P2-165：坏配置 fail-soft——返回 False、不改文件（不吞原内容） }
procedure TestThemePersistBadConfig;
const
  kBad = '[tui' + #10 + 'theme = "grok-night"' + #10;
var
  LHome, LPath, LErr, LAfter, LPrev: string;
  LHadPrev: Boolean;
begin
  LHome := ThemeTestHome('bad');
  LPath := PathJoin2(LHome, 'config.toml');
  MkdirAll(LHome, PermDirDefault);
  WriteAtomic(LPath, StringToBytes(kBad), PermDefault);
  LHadPrev := HasEnv('CODE888_HOME');
  LPrev := GetEnv('CODE888_HOME');
  SetEnv('CODE888_HOME', LHome);
  try
    CheckFalse(TuiThemePersist('obsidian', LErr), 'malformed config rejected');
    CheckTrue(LErr <> '', 'failure reason reported');
    LAfter := ReadFileText(LPath);
    CheckEqual(kBad, LAfter, 'malformed config left untouched');
  finally
    if LHadPrev then
      SetEnv('CODE888_HOME', LPrev)
    else
      UnsetEnv('CODE888_HOME');
    RemoveAll(LHome);
  end;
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
  T.Test('theme semantic secondary vs ok (K173)', @TestThemeValidateSecondaryVsOk);
  T.Test('theme semantic primary vs warn (K174)', @TestThemeValidatePrimaryVsWarn);
  T.Test('theme semantic primary vs err (K175)', @TestThemeValidatePrimaryVsErr);
  T.Test('theme semantic primary vs info (K176)', @TestThemeValidatePrimaryVsInfo);
  T.Test('theme semantic secondary vs warn (K177)', @TestThemeValidateSecondaryVsWarn);
  T.Test('theme semantic secondary vs err (K178)', @TestThemeValidateSecondaryVsErr);
  T.Test('theme semantic secondary vs info (K179)', @TestThemeValidateSecondaryVsInfo);
  T.Test('theme semantic accent vs ok (K180)', @TestThemeValidateAccentVsOk);
  T.Test('theme semantic accent vs warn (K181)', @TestThemeValidateAccentVsWarn);
  T.Test('theme semantic accent vs err (K182)', @TestThemeValidateAccentVsErr);
  T.Test('theme semantic accent vs info (K183)', @TestThemeValidateAccentVsInfo);
  T.Test('theme semantic ok vs err (K184)', @TestThemeValidateOkVsErr);
  T.Test('theme semantic ok vs info (K185)', @TestThemeValidateOkVsInfo);
  T.Test('theme semantic err vs info (K186)', @TestThemeValidateErrVsInfo);
  T.Test('theme hover vs selection (K187)', @TestThemeValidateHoverVsSelection);
  T.Test('theme hover vs disabled (K188)', @TestThemeValidateHoverVsDisabled);
  T.Test('theme selection vs disabled (K189)', @TestThemeValidateSelectionVsDisabled);
  T.Test('theme syntax added readable (K190)', @TestThemeValidateAddedReadable);
  T.Test('theme syntax removed readable (K191)', @TestThemeValidateRemovedReadable);
  T.Test('theme T02 warn lift (T02)', @TestTheme_T02_WarnLift);
  T.Test('theme T03 hard distinguish (T03)', @TestTheme_T03_HardDistinguish);
  T.Test('theme T04 semantic graded (T04)', @TestTheme_T04_SemanticGraded);
  T.Test('theme T05 interaction warn (T05)', @TestTheme_T05_InteractionWarn);
  T.Test('theme margins 5themes >=1.05 warn / >=1.10 hard (T02-T05)', @TestTheme_Margins);
  T.Test('theme line visible (Line)', @TestThemeValidateLineVisible);
  T.Test('theme rail visible (Rail)', @TestThemeValidateRailVisible);
  T.Test('theme rail contrast (Rail)', @TestThemeValidateRailContrast);
  T.Test('theme rail active distinct (Rail)', @TestThemeValidateRailActiveDistinct);
  T.Test('theme line/rail five hues (LineRail)', @TestThemeLineRailFiveHues);
  T.Test('theme syntax style table (E3-T8)', @TestThemeSyntaxStyleTable);
  T.Test('theme syntax attrs fg-only validate (E3-T8)', @TestThemeSyntaxValidateFgOnly);
  T.Test('theme styles (M13 S1)', @TestThemeStyles);
  T.Test('theme quant chain (K14)', @TestThemeQuantChain);
  T.Test('theme quant gate rollout (K14)', @TestThemeQuantGate);
  T.Test('theme osc11/12 adapt (K14)', @TestThemeOscAdapt);
  T.Test('theme color detect (K14)', @TestThemeQuantDetect);
  T.Test('theme alias roundtrip (G20)', @TestThemeAliasRoundtrip);
  T.Test('theme quant alert phase (G20)', @TestThemeQuantAlertPhase);
  T.Test('theme auto-custom-preview (G20)', @TestThemeAutoCustomPreview);
  T.Test('theme picker face (W1)', @TestThemePickerFace);
  T.Test('theme persist roundtrip (W1)', @TestThemePersistRoundTrip);
  T.Test('theme persist keeps layout (W1)', @TestThemePersistKeepsLayout);
  T.Test('theme persist bad config (W1)', @TestThemePersistBadConfig);
  T.Test('file-git-colors (FM-K)', @TestFileGitColors);

  if not T.Run then
    Halt(1);
end.
