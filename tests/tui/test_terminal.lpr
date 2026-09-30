program test_terminal;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  nextpas.core.tui.color,
  code888.tui.terminal,
  code888.tui.theme;

procedure TestGuardPair;
var
  G: TTuiTerminalGuard;
begin
  G.Init;
  CheckFalse(G.FEntered, 'initial not entered');
  G.Enter;
  CheckTrue(G.FEntered, 'entered after Enter');
  G.Enter;
  CheckTrue(G.FEntered, 'idempotent Enter still entered');
  G.Leave;
  CheckFalse(G.FEntered, 'left after Leave');
  G.Leave;
  CheckFalse(G.FEntered, 'idempotent Leave still not entered');
  G.Done;
  CheckFalse(G.FEntered, 'Done without enter stays not entered');
end;

procedure TestGuardException;
var
  G: TTuiTerminalGuard;
begin
  G.Init;
  G.Enter;
  CheckTrue(G.FEntered, 'entered before exception');
  try
    raise Exception.Create('boom');
  except
    G.Leave;
  end;
  CheckFalse(G.FEntered, 'left on exception via finally Leave');
  // Done auto-leaves if still entered
  G.Init;
  G.Enter;
  CheckTrue(G.FEntered, 'entered again');
  G.Done;
  CheckFalse(G.FEntered, 'Done auto-leaves when entered');
end;

{ K14 光标谁画谁清：属主登记 + 非属主不可清 + 属主可清 }
procedure TestCursorWhoDrawsClears;
var
  C: TTerminalCursor;
begin
  C.Init;
  CheckFalse(C.Visible, 'initial hidden');
  CheckFalse(C.Draw(''), 'empty owner rejected');
  CheckFalse(C.Visible, 'still hidden after empty draw');
  CheckTrue(C.Draw('composer'), 'composer draws');
  CheckTrue(C.Visible, 'visible after draw');
  CheckEqual('composer', C.Owner, 'owner recorded');
  CheckFalse(C.Clear('statusbar'), 'non-owner cannot clear');
  CheckTrue(C.Visible, 'still visible after foreign clear');
  CheckTrue(C.Clear('composer'), 'owner clears');
  CheckFalse(C.Visible, 'hidden after owner clear');
  CheckEqual('', C.Owner, 'owner released');
  CheckFalse(C.Clear('composer'), 'clear when hidden is no-op');
end;

var
  Suite: TTestSuite;

{ T7 探测+降级矩阵：tmux/kitty/真彩组合→Caps 断言 }
procedure TestProbeDegradeMatrix;
var
  P: TTermProbe;
  Caps: TTermCaps;
begin
  P := TuiTermProbeOf('xterm-256color', 256, '', '');
  CheckTrue(P.ColorCount = 256, 'plain colors kept');
  CheckFalse(P.Kitty, 'no kitty env');
  CheckFalse(P.Tmux, 'no tmux env');
  CheckFalse(P.TrueColor, '256 is not truecolor');
  Caps := TuiTermCapsOf(P);
  CheckTrue(Caps.Colors = tclAnsi256, '256 term keeps colors');
  CheckTrue(Caps.Keyboard = tkLegacy, 'no kitty leaves legacy keys');
  CheckTrue(Caps.Osc = toFull, 'no tmux leaves full osc');
  P := TuiTermProbeOf('tmux-256color', 256, '', '/tmp/tmux-1');
  CheckTrue(P.Tmux, 'tmux env detected');
  Caps := TuiTermCapsOf(P);
  CheckTrue(Caps.Colors = tclAnsi256, 'tmux keeps color level (passthrough)');
  CheckTrue(Caps.Osc = toLimited, 'tmux limits osc (52/11 passthrough)');
  CheckTrue(Caps.Keyboard = tkLegacy, 'tmux without kitty leaves legacy keys');
  P := TuiTermProbeOf('xterm-kitty', 256, '1', '');
  CheckTrue(P.Kitty, 'kitty env detected');
  Caps := TuiTermCapsOf(P);
  CheckTrue(Caps.Keyboard = tkKitty, 'kitty enables kitty keyboard');
  CheckTrue(Caps.Colors = tclAnsi256, 'kitty keeps color level');
  CheckTrue(Caps.Osc = toFull, 'kitty without tmux keeps full osc');
  P := TuiTermProbeOf('xterm-truecolor', 16777216, '', '');
  CheckTrue(P.TrueColor, '24bit colors detected as truecolor');
  Caps := TuiTermCapsOf(P);
  CheckTrue(Caps.Colors = tclTrueColor, 'truecolor term keeps truecolor');
  P := TuiTermProbeOf('TMUX-256COLOR', 256, '', '');
  CheckTrue(P.Tmux, 'TERM tmux prefix case-insensitive');
  P := TuiTermProbeOf('xterm', -5, '', '');
  CheckTrue(P.ColorCount = 0, 'negative colors clamped to zero');
  CheckTrue(not P.TrueColor, 'clamped zero is not truecolor');
  CheckTrue(TuiTermColorLevel(P) = tclUnknown, 'zero colors unknown level');
end;

{ T7 auto 跟随 + 覆写 + 预览 }
procedure TestAutoCustomPreview;
var
  Base, Ov: TTuiTheme;
  R: TTuiThemeOverride;
  Bad: TTuiThemeOverride;
  S: string;
begin
  CheckTrue(TuiThemeAuto('#000000') = ttGrokNight, 'auto dark follows grok-night');
  CheckTrue(TuiThemeAuto('#ffffff') = ttCatppuccinMocha, 'auto light follows mocha (brightest bg)');
  CheckTrue(TuiThemeAuto('') = ttGrokNight, 'auto empty falls back default');
  CheckTrue(TuiThemeAuto('garbage') = ttGrokNight, 'auto garbage falls back dark');
  Base := TuiThemeBuild(ttGrokNight);
  R.Field := toBg;
  R.Value := TuiThemeBuild(ttTokyoNight).Bg;
  Ov := TuiThemeApplyOverrides(Base, [R]);
  CheckTrue(ColorEquals(Ov.Bg, TuiThemeBuild(ttTokyoNight).Bg), 'override bg applied');
  CheckTrue(ColorEquals(Ov.Text, Base.Text), 'override leaves fg untouched');
  R.Field := toFg;
  R.Value := TuiThemeBuild(ttObsidian).Text;
  Ov := TuiThemeApplyOverrides(Base, [R]);
  CheckTrue(ColorEquals(Ov.Text, TuiThemeBuild(ttObsidian).Text), 'override fg maps text');
  R.Field := toPrimary;
  R.Value := TuiThemeBuild(ttAtelier).Primary;
  Ov := TuiThemeApplyOverrides(Base, [R]);
  CheckTrue(ColorEquals(Ov.Primary, TuiThemeBuild(ttAtelier).Primary), 'override primary applied');
  FillChar(Bad, SizeOf(Bad), 255);
  Ov := TuiThemeApplyOverrides(Base, [Bad]);
  CheckTrue(ColorEquals(Ov.Bg, Base.Bg), 'out-of-range override ignored bg');
  CheckTrue(ColorEquals(Ov.Primary, Base.Primary), 'out-of-range override ignored primary');
  CheckTrue(ThemeValidate(Ov) = '', 'override preserve keeps hard gates');
  S := TuiThemePreviewText(Base);
  CheckTrue(S <> '', 'preview text non-empty');
  CheckTrue(Pos('Bg=', S) = 1, 'preview starts with bg field');
  CheckTrue(Pos('Primary=', S) > 0, 'preview carries primary field');
end;

{ T7 QuantGate 阶段：当前阶段与门语义一致（0=关=原样返回） }
procedure TestQuantGateStage;
var
  Th, Q: TTuiTheme;
begin
  CheckTrue(ThemeQuantStage = 0, 'rollout stage off (CODE888_TUI_QUANT_ROLLOUT=0)');
  CheckFalse(ThemeQuantGateEnabled, 'gate default off matches stage');
  Th := TuiThemeBuild(ttGrokNight);
  Q := ThemeQuantizeTheme(Th, tclAnsi16, True);
  CheckTrue(ColorEquals(Q.Primary, Th.Primary), 'stage off preserves primary');
  CheckTrue(ColorEquals(Q.Bg, Th.Bg), 'stage off preserves bg');
end;

begin
  Suite := TTestSuite.Create('terminal-guard');
  Suite.Test('Guard.Enter.Leave pair', @TestGuardPair);
  Suite.Test('Guard.Leave on exception', @TestGuardException);
  Suite.Test('Cursor.who-draws-clears (K14)', @TestCursorWhoDrawsClears);
  Suite.Test('probe-degrade-matrix (T7)', @TestProbeDegradeMatrix);
  Suite.Test('auto-custom-preview (T7)', @TestAutoCustomPreview);
  Suite.Test('quant-gate-stage (T7)', @TestQuantGateStage);
  if not Suite.Run then
    Halt(1);
end.
