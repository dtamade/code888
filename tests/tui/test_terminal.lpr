program test_terminal;

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.tui.color,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.os.env,
  code888.tui.terminal,
  code888.tui.terminal.fix,
  code888.tui.terminal.runtime,
  code888.tui.theme;

function Lines1(const A: string): TStringArray;
begin
  System.SetLength(Result, 1);
  Result[0] := A;
end;

function Lines2(const A, B: string): TStringArray;
begin
  System.SetLength(Result, 2);
  Result[0] := A;
  Result[1] := B;
end;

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
  T: TTestSuite;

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

{ U6 doctor 分级矩阵：tmux 无 DCS 优先；SSH 受限次之；颜色钳制；
  tmux 传统键鼠；直连全能力 none }
procedure TestTermDoctorMatrix;
var
  Caps: TTermCaps;
begin
  Caps.Colors := tclAnsi256;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toLimited;
  CheckTrue(TuiTermDoctorDiagnose(Caps, True, False) = tdiTmuxNoDCS,
    'tmux without dcs reports first');
  CheckTrue(TuiTermDoctorDiagnose(Caps, True, True) = tdiTmuxNoDCS,
    'tmux+ssh still reports tmux first');
  CheckTrue(TuiTermDoctorDiagnose(Caps, False, True) = tdiOsc52Blocked,
    'ssh limited osc reports blocked');
  Caps.Colors := tclAnsi16;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toFull;
  CheckTrue(TuiTermDoctorDiagnose(Caps, False, False) = tdiTrueColorClamp,
    '16-color direct reports clamp');
  Caps.Colors := tclTrueColor;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toFull;
  CheckTrue(TuiTermDoctorDiagnose(Caps, True, False) = tdiMouseMode,
    'tmux legacy keys reports mouse mode');
  Caps.Colors := tclTrueColor;
  Caps.Keyboard := tkKitty;
  Caps.Osc := toFull;
  CheckTrue(TuiTermDoctorDiagnose(Caps, False, False) = tdiNone,
    'direct full caps reports none');
end;

{ U6 fix 干跑 + 恢复序列：none 必 false（不碰 live 契约）；
  恢复序列非空且含三语义标记 }
procedure TestTermDoctorFixDryRun;
var
  S: string;
begin
  CheckFalse(TuiTermDoctorFixable(tdiNone),
    'none unfixable (never touch live)');
  CheckTrue(TuiTermDoctorFixable(tdiTmuxNoDCS), 'tmux dcs peer fixable');
  CheckTrue(TuiTermDoctorFixable(tdiTrueColorClamp), 'truecolor peer fixable');
  CheckTrue(TuiTermDoctorFixable(tdiMouseMode), 'mouse peer fixable');
  CheckTrue(TuiTermDoctorFixable(tdiOsc52Blocked), 'osc52 peer fixable');
  S := TuiTermRestoreSeq;
  CheckTrue(S <> '', 'restore seq non-empty');
  CheckTrue(Pos('1049', S) > 0, 'restore leaves alt screen (?1049l)');
  CheckTrue(Pos('?25h', S) > 0, 'restore shows cursor');
  CheckTrue(Pos('0m', S) > 0, 'restore resets attrs (sgr 0)');
end;

{ U6 接线：Guard.Enter→Leave 后归档 RestoreSeq（与 TuiTermRestoreSeq 同源） }
procedure TestGuardRestoreOnLeave;
var
  G: TTuiTerminalGuard;
  S: string;
begin
  G.Init;
  G.Enter;
  G.Leave;
  S := G.RestoreText;
  CheckTrue(S <> '', 'leave archives restore seq');
  CheckTrue((Pos('1049', S) > 0) or (Pos('?25h', S) > 0) or (Pos('0m', S) > 0),
    'restore carries alt-screen/cursor/sgr marker');
  CheckTrue(S = TuiTermRestoreSeq, 'archived seq equals RestoreSeq');
  G.Done;
end;

{ U6 接线：未 Enter 即 Leave 不归档（空；不误触生产序列） }
procedure TestGuardRestoreEmptyWithoutEnter;
var
  G: TTuiTerminalGuard;
begin
  G.Init;
  G.Leave;
  CheckTrue(G.RestoreText = '', 'leave without enter archives nothing');
  CheckFalse(G.FEntered, 'still not entered');
  G.Done;
  CheckTrue(G.RestoreText = '', 'done without enter keeps empty');
end;

{ U6 接线：4 issue 各对等一条 tmux 持久配置命令文本 }
procedure TestFixCommandsPeers;
var
  C: TStringArray;
begin
  C := TuiTermDoctorFixCommands(tdiTmuxNoDCS);
  CheckEqual(Int64(1), Int64(System.Length(C)), 'tmux dcs one command');
  CheckTrue(Pos('allow-passthrough', C[0]) > 0, 'dcs peer is allow-passthrough');
  C := TuiTermDoctorFixCommands(tdiTrueColorClamp);
  CheckEqual(Int64(1), Int64(System.Length(C)), 'truecolor one command');
  CheckTrue(Pos('terminal-overrides', C[0]) > 0, 'clamp peer is terminal-overrides');
  C := TuiTermDoctorFixCommands(tdiMouseMode);
  CheckEqual(Int64(1), Int64(System.Length(C)), 'mouse one command');
  CheckTrue(Pos('mouse', C[0]) > 0, 'mouse peer enables mouse');
  C := TuiTermDoctorFixCommands(tdiOsc52Blocked);
  CheckEqual(Int64(1), Int64(System.Length(C)), 'osc52 one command');
  CheckTrue(Pos('set-clipboard', C[0]) > 0, 'osc52 peer is set-clipboard');
end;

{ U6 接线：tdiNone 回空数组（不碰 live 契约） }
procedure TestFixCommandsNoneEmpty;
var
  C: TStringArray;
begin
  C := TuiTermDoctorFixCommands(tdiNone);
  CheckEqual(Int64(0), Int64(System.Length(C)), 'none yields no commands');
end;

{ G19 探测矩阵 + 降级表：默认关保持 + 显式开细化 + 三通道文本 }
procedure TestProbeExDegradeMatrix;
var
  Ex, ExOn, ExMo: TTermExtProbe;
  P: TTermProbe;
  Caps, KittyCaps, TmuxCaps: TTermCaps;
  D: TTermDegrade;
begin
  Ex := TuiTermExtProbeInit;
  CheckFalse(Ex.Enabled, 'ext probe default off');
  CheckTrue(TuiTermKeyProtoOf(Ex) = tkpLegacy, 'disabled ext stays legacy');
  P := TuiTermProbeOf('xterm-256color', 256, '', '');
  Caps := TuiTermCapsOf(P);
  CheckTrue(TuiTermCapsKeyProto(Caps, Ex) = tkpLegacy, 'base legacy kept when off');
  P := TuiTermProbeOf('xterm-kitty', 256, '1', '');
  KittyCaps := TuiTermCapsOf(P);
  CheckTrue(TuiTermCapsKeyProto(KittyCaps, Ex) = tkpKitty, 'base kitty kept when off (K14)');
  ExOn := TuiTermExtProbeEnable(Ex, '', 'xterm-kitty', 'csi-u');
  CheckTrue(ExOn.Enabled, 'explicit enable turns on');
  CheckTrue(TuiTermKeyProtoOf(ExOn) = tkpKitty, 'kitty hint refines to kitty');
  CheckTrue(TuiTermCapsKeyProto(Caps, ExOn) = tkpKitty, 'legacy base refined by kitty hint');
  ExMo := TuiTermExtProbeEnable(Ex, '', '', 'modifyOtherKeys');
  CheckTrue(TuiTermKeyProtoOf(ExMo) = tkpModifyOther, 'modifyOther hint refines');
  D := TuiTermDegradeOf(Caps, Ex);
  CheckEqual('legacy SS3', D.Key, 'legacy key degrade text');
  CheckEqual('256 indexed (quantize)', D.Color, '256 color degrade text');
  CheckEqual('full OSC52/11', D.Osc, 'direct osc degrade text');
  D := TuiTermDegradeOf(KittyCaps, ExOn);
  CheckEqual('full kitty CSI-u', D.Key, 'kitty key degrade text');
  P := TuiTermProbeOf('tmux-256color', 256, '', '/tmp/tmux-1');
  TmuxCaps := TuiTermCapsOf(P);
  D := TuiTermDegradeOf(TmuxCaps, Ex);
  CheckTrue(Pos('limited', D.Osc) > 0, 'tmux osc degrade mentions limited');
end;

{ T4.8 能力 → 键位表矩阵（纯判据单源；不依赖 tmux/PTY）。
  五类终端画像：xterm / screen（tmux 内必测）、kitty、wezterm、xterm
  modifyOtherKeys；外加「扩展探针默认关」「tmux 强制回退」两条边界。 }
procedure TestTermKeyTableMatrix;
var
  Ex, ExKitty, ExMo: TTermExtProbe;
  P: TTermProbe;
  Caps: TTermCaps;
  Row: string;
begin
  Ex := TuiTermExtProbeInit;
  ExKitty := TuiTermExtProbeEnable(Ex, '', 'xterm-kitty', 'csi-u');
  ExMo := TuiTermExtProbeEnable(Ex, '', '', 'modifyOtherKeys');

  { ① legacy（xterm-256color / screen-256color 直连）：扩展探针默认关 → 回退 }
  P := TuiTermProbeOf('xterm-256color', 256, '', '');
  Caps := TuiTermCapsOf(P);
  CheckTrue(TuiTermKeyTableOf(Caps, Ex) = ktFallback,
    'xterm legacy -> fallback');
  Row := TuiTermKeyMatrixRow('xterm-256color', Caps, Ex);
  CheckTrue(Pos('legacy-SS3', Row) > 0, 'xterm row proto legacy');
  CheckTrue(Pos('fallback', Row) > 0, 'xterm row table fallback');
  CheckTrue(Pos('| no |', Row) > 0, 'xterm row ext keys unreachable');

  P := TuiTermProbeOf('screen-256color', 256, '', '');
  Caps := TuiTermCapsOf(P);
  CheckTrue(TuiTermKeyTableOf(Caps, Ex) = ktFallback,
    'screen legacy -> fallback');

  { ② kitty 直连：base kitty（K14 保持）→ 扩展 }
  P := TuiTermProbeOf('xterm-kitty', 256, '1', '');
  Caps := TuiTermCapsOf(P);
  CheckTrue(TuiTermKeyTableOf(Caps, Ex) = ktExtended,
    'kitty -> extended');
  Row := TuiTermKeyMatrixRow('xterm-kitty', Caps, Ex);
  CheckTrue(Pos('kitty-csi-u', Row) > 0, 'kitty row proto');
  CheckTrue(Pos('extended', Row) > 0, 'kitty row table extended');

  { ③ wezterm（经 KittyEnv hint）→ 扩展 }
  P := TuiTermProbeOf('xterm-256color', 256, '1', '');
  Caps := TuiTermCapsOf(P);
  CheckTrue(TuiTermKeyTableOf(Caps, Ex) = ktExtended,
    'wezterm/kitty-env hint -> extended');

  { ④ legacy base 但扩展探针显式判出 csi-u / modifyOtherKeys → 升级扩展 }
  P := TuiTermProbeOf('xterm-256color', 256, '', '');
  Caps := TuiTermCapsOf(P);
  CheckTrue(TuiTermKeyTableOf(Caps, ExKitty) = ktExtended,
    'legacy base + kitty hint -> extended');
  CheckTrue(TuiTermKeyTableOf(Caps, ExMo) = ktExtended,
    'legacy base + modifyOtherKeys hint -> extended');
  CheckTrue(Pos('xterm-modifyOtherKeys',
    TuiTermKeyMatrixRow('xterm-mo', Caps, ExMo)) > 0,
    'modifyOtherKeys row proto');

  { ⑤ tmux：即便外层 kitty（base kitty）也强制回退——CSI u 不可靠穿透（RK9） }
  P := TuiTermProbeOf('tmux-256color', 256, '1', '/tmp/tmux-1');
  Caps := TuiTermCapsOf(P);
  CheckTrue(Caps.Osc = toLimited, 'tmux caps limited osc');
  CheckTrue(TuiTermKeyTableOf(Caps, Ex) = ktFallback,
    'tmux outer kitty -> fallback');
  CheckTrue(TuiTermKeyTableOf(Caps, ExKitty) = ktFallback,
    'tmux + kitty hint -> fallback');
  Row := TuiTermKeyMatrixRow('tmux-256color', Caps, ExKitty);
  CheckTrue(Pos('fallback', Row) > 0, 'tmux row table fallback');

  { ⑥ 回退键（Alt 组合）任何终端都可达 }
  CheckTrue(Pos('| yes', Row) > 0, 'tmux row fallback keys reachable');
end;

{ G19 doctor 分级 + JSON 机读面：分级 0/1/2 + 稳定键 + 字段 + 转义同源 }
procedure TestDoctorSeverityJson;
var
  Caps: TTermCaps;
  S: string;
begin
  CheckEqual(Int64(0), Int64(TuiTermDoctorSeverity(tdiNone)), 'none severity 0');
  CheckEqual(Int64(1), Int64(TuiTermDoctorSeverity(tdiTrueColorClamp)), 'clamp severity 1');
  CheckEqual(Int64(1), Int64(TuiTermDoctorSeverity(tdiMouseMode)), 'mouse severity 1');
  CheckEqual(Int64(2), Int64(TuiTermDoctorSeverity(tdiTmuxNoDCS)), 'tmux severity 2');
  CheckEqual(Int64(2), Int64(TuiTermDoctorSeverity(tdiOsc52Blocked)), 'osc52 severity 2');
  CheckEqual('none', TuiTermDoctorIssueName(tdiNone), 'none key');
  CheckEqual('tmux-no-dcs', TuiTermDoctorIssueName(tdiTmuxNoDCS), 'tmux key');
  CheckEqual('truecolor-clamp', TuiTermDoctorIssueName(tdiTrueColorClamp), 'clamp key');
  CheckEqual('mouse-mode', TuiTermDoctorIssueName(tdiMouseMode), 'mouse key');
  CheckEqual('osc52-blocked', TuiTermDoctorIssueName(tdiOsc52Blocked), 'osc52 key');
  Caps.Colors := tclTrueColor;
  Caps.Keyboard := tkKitty;
  Caps.Osc := toFull;
  S := TuiTermDoctorRowText(Caps, False, False);
  CheckTrue(Pos('ok:', S) = 1, 'direct full row starts ok:');
  Caps.Colors := tclAnsi16;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toFull;
  S := TuiTermDoctorRowText(Caps, False, False);
  CheckTrue(Pos('warn:', S) = 1, 'clamp row starts warn:');
  Caps.Colors := tclAnsi256;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toLimited;
  S := TuiTermDoctorRowText(Caps, True, False);
  CheckTrue(Pos('fail:', S) = 1, 'tmux row starts fail:');
  Caps.Colors := tclTrueColor;
  Caps.Keyboard := tkKitty;
  Caps.Osc := toFull;
  S := TuiTermDoctorToJson(Caps, False, False);
  CheckTrue(Pos('"issue":"none"', S) > 0, 'json none issue');
  CheckTrue(Pos('"severity":0', S) > 0, 'json none severity');
  CheckTrue(Pos('"fixable":false', S) > 0, 'json none unfixable');
  CheckTrue(Pos('"commands":[]', S) > 0, 'json none empty commands');
  CheckTrue(Pos('"colors":"truecolor"', S) > 0, 'json colors token');
  CheckTrue(Pos('"keyboard":"kitty"', S) > 0, 'json keyboard token');
  Caps.Colors := tclAnsi256;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toLimited;
  S := TuiTermDoctorToJson(Caps, True, False);
  CheckTrue(Pos('"issue":"tmux-no-dcs"', S) > 0, 'json tmux issue');
  CheckTrue(Pos('"severity":2', S) > 0, 'json tmux severity');
  CheckTrue(Pos('"fixable":true', S) > 0, 'json tmux fixable');
  CheckTrue(Pos('allow-passthrough', S) > 0, 'json commands peer text');
  CheckTrue(Pos('"tmux":true', S) > 0, 'json tmux flag');
  Caps.Colors := tclAnsi16;
  Caps.Keyboard := tkLegacy;
  Caps.Osc := toFull;
  S := TuiTermDoctorToJson(Caps, False, False);
  CheckTrue(Pos('terminal-overrides', S) > 0, 'json clamp peer text');
  CheckTrue(Pos('\"', S) > 0, 'json quotes escaped');
end;

{ G19 fix 预览 + tmux/ssh 建议文本：对等命令 + 确认句 + 空面 }
procedure TestFixPreviewHints;
var
  S: string;
begin
  S := TuiTermDoctorFixPreview(tdiNone);
  CheckTrue(Pos('nothing to persist', S) > 0, 'none preview no action');
  S := TuiTermDoctorFixPreview(tdiTmuxNoDCS);
  CheckTrue(Pos('allow-passthrough', S) > 0, 'preview carries tmux command');
  CheckTrue(Pos('作者确认', S) > 0, 'preview requires author confirm');
  CheckTrue(Pos('不写任何文件', S) > 0, 'preview dry-run no file write');
  CheckTrue(TuiTermDoctorTmuxHint(tdiNone) = '', 'none tmux hint empty');
  CheckTrue(Pos('allow-passthrough', TuiTermDoctorTmuxHint(tdiTmuxNoDCS)) > 0, 'tmux hint dcs');
  CheckTrue(Pos('terminal-overrides', TuiTermDoctorTmuxHint(tdiTrueColorClamp)) > 0, 'tmux hint clamp');
  CheckTrue(Pos('mouse', TuiTermDoctorTmuxHint(tdiMouseMode)) > 0, 'tmux hint mouse');
  CheckTrue(Pos('set-clipboard', TuiTermDoctorTmuxHint(tdiOsc52Blocked)) > 0, 'tmux hint osc52');
  CheckTrue(TuiTermDoctorSshWrapHint(False) = '', 'no ssh no hint');
  CheckTrue(Pos('OSC52', TuiTermDoctorSshWrapHint(True)) > 0, 'ssh hint mentions OSC52');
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

{ P2-163：全部可修问题集合（判据独立可并存；Diagnose 仍取优先级最高） }
procedure TestDoctorIssuesSet;
var
  C: TTermCaps;
  S: TuiTermDoctorIssueSet;
begin
  C.Colors := tclAnsi16;
  C.Keyboard := tkLegacy;
  C.Osc := toLimited;
  S := TuiTermDoctorIssues(C, True, False);
  CheckTrue(tdiTmuxNoDCS in S, 'tmux dcs in set');
  CheckTrue(tdiTrueColorClamp in S, 'truecolor clamp in set');
  CheckTrue(tdiMouseMode in S, 'mouse mode in set');
  CheckFalse(tdiOsc52Blocked in S, 'osc52 not ssh');
  CheckTrue(TuiTermDoctorDiagnose(C, True, False) = tdiTmuxNoDCS,
    'diagnose priority unchanged (tmux dcs first)');
  S := TuiTermDoctorIssues(C, True, True);
  CheckTrue(tdiOsc52Blocked in S, 'osc52 in set when ssh');
  CheckTrue(TuiTermDoctorDiagnose(C, True, True) = tdiTmuxNoDCS,
    'diagnose priority unchanged with ssh');
  C.Colors := tclTrueColor;
  C.Keyboard := tkKitty;
  C.Osc := toFull;
  S := TuiTermDoctorIssues(C, False, False);
  CheckFalse(tdiNone in S, 'none never in set');
  CheckTrue(S = [], 'full caps -> empty set');
  CheckTrue(TuiTermDoctorDiagnose(C, False, False) = tdiNone, 'full caps none');
end;

{ P2-163：tmux 配置路径优先级（纯；XDG 相对路径按规范忽略） }
procedure TestDoctorPathPick;
begin
  CheckTrue(TuiDoctorPickConfigPath('/h', '/x', True, True, True) =
    PathJoin2('/h', '.tmux.conf'), 'existing home conf wins');
  CheckTrue(TuiDoctorPickConfigPath('/h', '/x', False, True, True) =
    PathJoin2('/x', 'tmux/tmux.conf'), 'xdg conf next');
  CheckTrue(TuiDoctorPickConfigPath('/h', '/x', False, False, True) =
    PathJoin2('/h', '.config/tmux/tmux.conf'), 'xdg default next');
  CheckTrue(TuiDoctorPickConfigPath('/h', '/x', False, False, False) =
    PathJoin2('/h', '.tmux.conf'), 'none -> create home conf');
  CheckTrue(TuiDoctorPickConfigPath('', '/x', True, True, True) = '',
    'empty home unresolved');
  CheckTrue(TuiDoctorPickConfigPath('/h', 'rel', False, False, False) =
    PathJoin2('/h', '.tmux.conf'), 'relative xdg ignored');
end;

{ P2-163：缺行判定 + 合并文本（幂等/保留原内容/补行尾换行） }
procedure TestDoctorMergeMissing;
var
  LEx, LMissing, LLines: TStringArray;
  S: string;
begin
  LEx := Lines2('# user', 'set-option -g mouse on');
  LLines := Lines2('set-option -g mouse on', 'set-option -g allow-passthrough on');
  LMissing := TuiDoctorMissingLines(LEx, LLines);
  CheckEqual(Int64(1), Int64(Length(LMissing)), 'only missing line kept');
  CheckTrue(LMissing[0] = 'set-option -g allow-passthrough on',
    'missing line exact');
  LMissing := TuiDoctorMissingLines(LEx, Lines1('  set-option -g mouse on  '));
  CheckEqual(Int64(0), Int64(Length(LMissing)), 'trimmed idempotence');
  S := TuiDoctorMergeText('# user', Lines1('set-option -g mouse on'));
  CheckTrue(Pos('# user', S) = 1, 'existing content preserved');
  CheckTrue(Pos('set-option -g mouse on', S) > 0, 'new line appended');
  S := TuiDoctorMergeText('# user' + #10, Lines1('set-option -g mouse on'));
  CheckTrue(Pos('# user'#10#10, S) > 0, 'no double blank line at EOF');
end;

{ P2-163：写入面——拒绝零副作用 / 新建 / 幂等 / 空问题 noop }
procedure TestDoctorApplyIo;
var
  LDir, LPath, LBefore: string;
  R: TDoctorApplyResult;
begin
  LDir := TempDir('', 'code888-doctor');
  LPath := PathJoin2(LDir, 'sub/tmux.conf');
  R := TuiDoctorApply(LPath, [tdiTmuxNoDCS], False);
  CheckTrue(R.Kind = dakRefused, 'refuse kind');
  CheckFalse(Exists(LPath), 'refuse leaves file absent');
  CheckFalse(IsDir(PathJoin2(LDir, 'sub')), 'refuse creates no dir');
  R := TuiDoctorApply(LPath, [], True);
  CheckTrue(R.Kind = dakNoop, 'empty issues noop');
  R := TuiDoctorApply(LPath, [tdiTmuxNoDCS], True);
  CheckTrue(R.Kind = dakWritten, 'write ok');
  CheckEqual(Int64(1), Int64(R.Added), 'one line added');
  CheckTrue(Exists(LPath), 'file created');
  CheckTrue(Pos('allow-passthrough on', ReadFileText(LPath)) > 0,
    'command persisted');
  LBefore := ReadFileText(LPath);
  R := TuiDoctorApply(LPath, [tdiTmuxNoDCS], True);
  CheckTrue(R.Kind = dakAlready, 'second apply already');
  CheckEqual(Int64(0), Int64(R.Added), 'second apply adds nothing');
  CheckTrue(ReadFileText(LPath) = LBefore, 'second apply leaves bytes unchanged');
end;

{ P2-163：符号链接与权限保留（原子写换 inode 前先解析真实目标） }
procedure TestDoctorApplySymlinkPerm;
var
  LDir, LTarget, LLink: string;
  R: TDoctorApplyResult;
begin
  LDir := TempDir('', 'code888-doctor-link');
  LTarget := PathJoin2(LDir, 'real.conf');
  WriteFileText(LTarget, '# keep'#10, 384);
  LLink := PathJoin2(LDir, 'link.conf');
  Symlink(LTarget, LLink);
  R := TuiDoctorApply(LLink, [tdiOsc52Blocked], True);
  CheckTrue(R.Kind = dakWritten, 'symlink write ok');
  CheckTrue(IsSymlink(LLink), 'symlink preserved');
  CheckEqual(Int64(384), Int64(Stat(LTarget).Permission), 'mode preserved');
  CheckTrue(Pos('# keep', ReadFileText(LTarget)) > 0, 'target content preserved');
  CheckTrue(Pos('set-clipboard on', ReadFileText(LTarget)) > 0,
    'target got command');
end;

{ P2-163：悬空符号链接保留（写穿到目标路径，不把链接换成普通文件）；
  空 HOME 写失败回执可读。 }
procedure TestDoctorApplyDanglingLink;
var
  LDir, LTarget, LLink: string;
  R: TDoctorApplyResult;
begin
  LDir := TempDir('', 'code888-doctor-dangling');
  LTarget := PathJoin2(LDir, 'future.conf');
  LLink := PathJoin2(LDir, 'link.conf');
  Symlink(LTarget, LLink);
  CheckFalse(Exists(LTarget), 'dangling target absent');
  R := TuiDoctorApply(LLink, [tdiMouseMode], True);
  CheckTrue(R.Kind = dakWritten, 'dangling link write ok');
  CheckTrue(IsSymlink(LLink), 'dangling link preserved');
  CheckTrue(Exists(LTarget), 'target created');
  CheckTrue(Pos('mouse on', ReadFileText(LTarget)) > 0, 'target got command');
  R.Kind := dakFailed;
  R.Path := '';
  CheckTrue(Pos('HOME is empty', TuiDoctorApplyNote(R)) > 0,
    'empty path note explains');
end;

{ P2-164：启动行文——全能力零输出；有 issue 时带键与 /doctor 指路。 }
procedure TestDoctorStartupText;
var
  S: string;
begin
  CheckEqual('', TuiTermDoctorStartupTextFor([]), 'empty set silent');
  S := TuiTermDoctorStartupTextFor([tdiTmuxNoDCS]);
  CheckTrue(Pos('tmux-no-dcs', S) > 0, 'issue named');
  CheckTrue(Pos('/doctor', S) > 0, 'points to /doctor');
  S := TuiTermDoctorStartupTextFor([tdiOsc52Blocked]);
  CheckTrue(Pos('osc52-blocked', S) > 0, 'ssh issue named');
  S := TuiTermDoctorStartupTextFor([tdiMouseMode, tdiTmuxNoDCS]);
  CheckTrue(Pos('tmux-no-dcs', S) > 0, 'priority order in startup line');
  CheckTrue(Pos('mouse-mode', S) = 0, 'only top issue shown');
end;

{ P2-164：env→caps 单源——tmux/ssh 会话位与 issue 集合一次装配。 }
procedure TestDoctorScanEnv;
var
  C: TTermCaps;
  LIssues: TuiTermDoctorIssueSet;
  LTmux, LSsh: Boolean;
  LPrevTerm, LPrevTmux, LPrevColor, LPrevSshC, LPrevSshT, LPrevSshTty,
    LPrevKitty, LPrevProg: string;
  LHadTerm, LHadTmux, LHadColor, LHadSshC, LHadSshT, LHadSshTty,
    LHadKitty, LHadProg: Boolean;

  procedure SaveEnv(const AName: string; out AHad: Boolean; out APrev: string);
  begin
    AHad := HasEnv(AName);
    APrev := GetEnv(AName);
  end;

  procedure RestoreEnv(const AName: string; AHad: Boolean;
    const APrev: string);
  begin
    if AHad then
      SetEnv(AName, APrev)
    else
      UnsetEnv(AName);
  end;

begin
  SaveEnv('TERM', LHadTerm, LPrevTerm);
  SaveEnv('TMUX', LHadTmux, LPrevTmux);
  SaveEnv('COLORTERM', LHadColor, LPrevColor);
  SaveEnv('SSH_CONNECTION', LHadSshC, LPrevSshC);
  SaveEnv('SSH_CLIENT', LHadSshT, LPrevSshT);
  SaveEnv('SSH_TTY', LHadSshTty, LPrevSshTty);
  SaveEnv('KITTY_WINDOW_ID', LHadKitty, LPrevKitty);
  SaveEnv('TERM_PROGRAM', LHadProg, LPrevProg);
  try
    SetEnv('TERM', 'xterm-256color');
    SetEnv('TMUX', '1');
    SetEnv('COLORTERM', '');
    SetEnv('KITTY_WINDOW_ID', '');
    SetEnv('TERM_PROGRAM', '');
    UnsetEnv('SSH_CONNECTION');
    UnsetEnv('SSH_CLIENT');
    UnsetEnv('SSH_TTY');
    LIssues := TuiDoctorScanEnv(C, LTmux, LSsh);
    CheckTrue(LTmux, 'tmux detected from $TMUX');
    CheckFalse(LSsh, 'ssh absent');
    CheckTrue(tdiTmuxNoDCS in LIssues, 'tmux dcs issue');
    CheckFalse(tdiOsc52Blocked in LIssues, 'no ssh osc issue');

    SetEnv('SSH_CONNECTION', '1.2.3.4 1 5.6.7.8 22');
    LIssues := TuiDoctorScanEnv(C, LTmux, LSsh);
    CheckTrue(LSsh, 'ssh detected');
    CheckTrue(tdiOsc52Blocked in LIssues, 'ssh osc issue');

    UnsetEnv('TMUX');
    UnsetEnv('SSH_CONNECTION');
    LIssues := TuiDoctorScanEnv(C, LTmux, LSsh);
    CheckFalse(LTmux, 'tmux absent');
    CheckFalse(LSsh, 'ssh absent again');
    CheckTrue(LIssues = [], '256-color direct -> no issues');

    { T4.8：env hint 的 kitty 只需 Detected（Verified 等异步 CSI ? u），
      app 画像必须识别，否则扩展键表/doctor JSON 误判 legacy。 }
    SetEnv('TERM', 'xterm-kitty');
    SetEnv('KITTY_WINDOW_ID', '1');
    LIssues := TuiDoctorScanEnv(C, LTmux, LSsh);
    CheckTrue(C.Keyboard = tkKitty, 'kitty env-hint detected (not gated on Verified)');
  finally
    RestoreEnv('TERM', LHadTerm, LPrevTerm);
    RestoreEnv('TMUX', LHadTmux, LPrevTmux);
    RestoreEnv('COLORTERM', LHadColor, LPrevColor);
    RestoreEnv('SSH_CONNECTION', LHadSshC, LPrevSshC);
    RestoreEnv('SSH_CLIENT', LHadSshT, LPrevSshT);
    RestoreEnv('SSH_TTY', LHadSshTty, LPrevSshTty);
    RestoreEnv('KITTY_WINDOW_ID', LHadKitty, LPrevKitty);
    RestoreEnv('TERM_PROGRAM', LHadProg, LPrevProg);
  end;
end;

{ P2-164：启动行过滤——已落盘命令的 issue 不再提示；未确认路径保持提示。 }
procedure TestDoctorPendingIssues;
var
  LDir, LPath: string;
  S: TuiTermDoctorIssueSet;
begin
  LDir := TempDir('', 'code888-doctor-pending');
  LPath := PathJoin2(LDir, '.tmux.conf');
  S := TuiDoctorPendingIssues([tdiTmuxNoDCS], LPath);
  CheckTrue(tdiTmuxNoDCS in S, 'no file -> pending');
  WriteFileText(LPath, 'set-option -g allow-passthrough on'#10, 420);
  S := TuiDoctorPendingIssues([tdiTmuxNoDCS], LPath);
  CheckTrue(S = [], 'configured -> no pending');
  S := TuiDoctorPendingIssues([tdiTmuxNoDCS, tdiMouseMode], LPath);
  CheckFalse(tdiTmuxNoDCS in S, 'configured filtered');
  CheckTrue(tdiMouseMode in S, 'other still pending');
  CheckTrue(TuiDoctorPendingIssues([tdiMouseMode], '') = [tdiMouseMode],
    'unresolved path keeps pending');
end;

begin
  T := TTestSuite.Create('terminal-guard');
  T.Test('Guard.Enter.Leave pair', @TestGuardPair);
  T.Test('Guard.Leave on exception', @TestGuardException);
  T.Test('Cursor.who-draws-clears (K14)', @TestCursorWhoDrawsClears);
  T.Test('probe-degrade-matrix (T7)', @TestProbeDegradeMatrix);
  T.Test('auto-custom-preview (T7)', @TestAutoCustomPreview);
  T.Test('quant-gate-stage (T7)', @TestQuantGateStage);
  T.Test('doctor matrix (U6)', @TestTermDoctorMatrix);
  T.Test('doctor fix dry-run + restore (U6)', @TestTermDoctorFixDryRun);
  T.Test('guard leave archives restore (U6 wiring)', @TestGuardRestoreOnLeave);
  T.Test('guard leave without enter archives nothing (U6 wiring)', @TestGuardRestoreEmptyWithoutEnter);
  T.Test('fix commands peers (U6 wiring)', @TestFixCommandsPeers);
  T.Test('fix commands none empty (U6 wiring)', @TestFixCommandsNoneEmpty);
  T.Test('probe-ex-degrade-matrix (G19)', @TestProbeExDegradeMatrix);
  T.Test('term key table matrix (T4.8)', @TestTermKeyTableMatrix);
  T.Test('doctor-severity-json (G19)', @TestDoctorSeverityJson);
  T.Test('fix-preview-hints (G19)', @TestFixPreviewHints);
  T.Test('doctor all-issues set (P2-163)', @TestDoctorIssuesSet);
  T.Test('doctor config path pick (P2-163)', @TestDoctorPathPick);
  T.Test('doctor merge/missing (P2-163)', @TestDoctorMergeMissing);
  T.Test('doctor apply io (P2-163)', @TestDoctorApplyIo);
  T.Test('doctor apply symlink/perm (P2-163)', @TestDoctorApplySymlinkPerm);
  T.Test('doctor apply dangling link (P2-163)', @TestDoctorApplyDanglingLink);
  T.Test('doctor startup text (P2-164)', @TestDoctorStartupText);
  T.Test('doctor scan env (P2-164)', @TestDoctorScanEnv);
  T.Test('doctor pending issues (P2-164)', @TestDoctorPendingIssues);
  if not T.Run then
    Halt(1);
end.
