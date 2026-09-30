unit code888.tui.terminal;

{**
 * tui.terminal — 真终端进出 guard（TTuiTerminalGuard：Enter/Leave 配对，退出必复原）
 * + K14 光标谁画谁清（TTerminalCursor：Draw 属主 + Clear 仅属主可清）。
 * 对照 codex terminal_palette（借三档思想，本单元只管光标归属）+
 * grok terminal_default（借极性安全思想，光标色经主题 OSC12，不硬编码）。
 */}


{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.builder,
  nextpas.core.tui.ansi,
  nextpas.core.tui.terminal,
  code888.tui.theme;

type
  TTuiTerminalGuard = object
    FEntered: Boolean;
    { Leave 时归档的恢复序列（RestoreSeq 进生产调用；发射由 core 负责）。 }
    FRestore: string;
    constructor Init;
    procedure Enter;
    procedure Leave;
    function RestoreText: string;
    destructor Done;
  end;

  { 光标归属（谁画谁清：Draw 登记属主并点亮，Clear 仅属主可灭；
    非属主 Clear 即 False，不扰动他人光标） }
  TTerminalCursor = object
    FOwner: string;
    FVisible: Boolean;
    constructor Init;
    { 画（登记属主；空属主拒收即 False） }
    function Draw(const AOwner: string): Boolean;
    { 清（仅属主可清；成功即 True 并灭） }
    function Clear(const AOwner: string): Boolean;
    function Owner: string;
    function Visible: Boolean;
  end;

  { T7 终端能力探测（纯函数，无 IO；环境串由调用方经 nextpas.core.os.env
    注入，本单元不读环境）。对照 codex terminal_palette（借三档思想；
    拒 supports_color 运行时探测——纯函数注入）+ grok terminal_default
    （借极性安全思想）+ tmux 真彩透传（tmux 内颜色不降档，见 TuiTermCapsOf）。 }
  TTermProbe = record
    Term: string;        { $TERM 原样（匹配大小写不敏感） }
    ColorCount: Integer; { colors 能力值（已钳 ≥0） }
    Kitty: Boolean;      { KittyEnv 非空 }
    Tmux: Boolean;       { TmuxEnv 非空或 TERM 以 tmux 开头 }
    TrueColor: Boolean;  { ColorCount≥16777216 或 TERM 含 24bit/truecolor }
  end;

  TTermKeyboard = (tkLegacy, tkKitty);
  TTermOsc = (toFull, toLimited);

  { 失败降级矩阵（结构化；键/真彩/OSC 各自降级，见 CONTRACT §18） }
  TTermCaps = record
    Colors: TTermColorLevel; { 经 TuiTermColorLevel（复用 ThemeColorLevelForTerm） }
    Keyboard: TTermKeyboard; { Kitty?tkKitty:tkLegacy }
    Osc: TTermOsc;           { Tmux?toLimited:toFull（tmux 下 OSC52/11 透传受限） }
  end;

function TuiTermProbeOf(const ATermEnv: string; AColorCount: Integer;
  const AKittyEnv, ATmuxEnv: string): TTermProbe;
function TuiTermColorLevel(const AProbe: TTermProbe): TTermColorLevel;
function TuiTermCapsOf(const AProbe: TTermProbe): TTermCaps;

type
  { U6 终端 doctor 诊断面（T7 探测矩阵的报告层；对照 grok diagnostics
    分级一则）。fix 本刀零执行：dry-run 语义，见 TuiTermDoctorFixable。 }
  TuiTermDoctorIssue = (tdiNone, tdiTmuxNoDCS, tdiTrueColorClamp,
    tdiMouseMode, tdiOsc52Blocked);

{ 分级诊断（结合 T7 既有 Caps 字段 + tmux/SSH 环境位；纯函数无 IO）。
  优先级：tmux 下 DCS 缺失 > SSH 下 OSC52 受限 > 颜色钳制 >
  tmux 下传统键鼠协议；直连全能力即 tdiNone。 }
function TuiTermDoctorDiagnose(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): TuiTermDoctorIssue;
{ fix 可否：仅 4  concrete issue 各对等一项 tmux 持久配置，其余 false。
  tdiNone 必 false = 不碰 live server 契约；写文件在后刀，须作者确认。 }
function TuiTermDoctorFixable(AIssue: TuiTermDoctorIssue): Boolean;
{ 各 issue 对等的 tmux 持久配置命令文本（dry-run 文本，不写文件；
  tdiNone 回空数组；执行面后刀，须作者确认）。 }
function TuiTermDoctorFixCommands(AIssue: TuiTermDoctorIssue): TStringArray;
{ 异常退出恢复序列（预计算；ShowCursor + LeaveAltScreen + ResetAttrs，
  经 core.tui.ansi 组装，无裸 ESC；对照 grok crash-handler 信号安全一则，
  本刀只产序列与归档语义，不做常驻监控）。 }
function TuiTermRestoreSeq: string;

implementation

constructor TTuiTerminalGuard.Init;
begin
  FEntered := False;
  FRestore := '';
end;

procedure TTuiTerminalGuard.Enter;
begin
  if FEntered then
    Exit;
  FEntered := True;
end;

procedure TTuiTerminalGuard.Leave;
begin
  if not FEntered then
    Exit;
  FRestore := TuiTermRestoreSeq;
  FEntered := False;
end;

function TTuiTerminalGuard.RestoreText: string;
begin
  Result := FRestore;
end;

destructor TTuiTerminalGuard.Done;
begin
  if FEntered then
    Leave;
end;

constructor TTerminalCursor.Init;
begin
  FOwner := '';
  FVisible := False;
end;

function TTerminalCursor.Draw(const AOwner: string): Boolean;
begin
  Result := False;
  if AOwner = '' then
    Exit;
  FOwner := AOwner;
  FVisible := True;
  Result := True;
end;

function TTerminalCursor.Clear(const AOwner: string): Boolean;
begin
  Result := False;
  if not FVisible then
    Exit;
  if FOwner <> AOwner then
    Exit;
  FVisible := False;
  FOwner := '';
  Result := True;
end;

function TTerminalCursor.Owner: string;
begin
  Result := FOwner;
end;

function TTerminalCursor.Visible: Boolean;
begin
  Result := FVisible;
end;

{ ── T7 探测/降级（ASCII 小写手写，不用 SysUtils LowerCase，禁 RTL） ── }

function TermLower(const S: string): string; inline;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if (Result[I] >= 'A') and (Result[I] <= 'Z') then
      Result[I] := Chr(Ord(Result[I]) + 32);
end;

function TuiTermProbeOf(const ATermEnv: string; AColorCount: Integer;
  const AKittyEnv, ATmuxEnv: string): TTermProbe;
var
  L: string;
begin
  Result.Term := ATermEnv;
  if AColorCount < 0 then
    Result.ColorCount := 0
  else
    Result.ColorCount := AColorCount;
  Result.Kitty := AKittyEnv <> '';
  L := TermLower(ATermEnv);
  Result.Tmux := (ATmuxEnv <> '') or
    ((Length(L) >= 4) and (Copy(L, 1, 4) = 'tmux'));
  Result.TrueColor := (Result.ColorCount >= 16777216) or
    (Pos('24bit', L) > 0) or (Pos('truecolor', L) > 0);
end;

function TuiTermColorLevel(const AProbe: TTermProbe): TTermColorLevel;
begin
  { Probe.TrueColor 短路；其余复用 ThemeColorLevelForTerm 单行为源
    （其 direct 分支仍可上探真彩，见 theme 源码；tmux/kitty 不影响颜色档——
    tmux 支持真彩透传不降档，kitty 只影响键盘面）。 }
  if AProbe.TrueColor then
    Exit(tclTrueColor);
  Result := ThemeColorLevelForTerm(AProbe.Term, AProbe.ColorCount);
end;

function TuiTermCapsOf(const AProbe: TTermProbe): TTermCaps;
begin
  Result.Colors := TuiTermColorLevel(AProbe);
  if AProbe.Kitty then
    Result.Keyboard := tkKitty
  else
    Result.Keyboard := tkLegacy;
  if AProbe.Tmux then
    Result.Osc := toLimited
  else
    Result.Osc := toFull;
end;

{ ── U6 doctor/恢复（纯面；fix 执行面本刀零实现） ── }

function TuiTermDoctorDiagnose(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): TuiTermDoctorIssue;
begin
  if ATmux and (ACaps.Osc = toLimited) then
    Exit(tdiTmuxNoDCS);
  if ASsh and (ACaps.Osc = toLimited) then
    Exit(tdiOsc52Blocked);
  { 256 档可用不报；仅 16/未知视为需持久配置提级。 }
  if (ACaps.Colors = tclAnsi16) or (ACaps.Colors = tclUnknown) then
    Exit(tdiTrueColorClamp);
  if ATmux and (ACaps.Keyboard = tkLegacy) then
    Exit(tdiMouseMode);
  Result := tdiNone;
end;

function TuiTermDoctorFixable(AIssue: TuiTermDoctorIssue): Boolean;
begin
  { 4 issue ↔ 4 项 tmux 持久配置（allow-passthrough / terminal-overrides
    真彩 / mouse on / set-clipboard）；执行面后刀。 }
  Result := AIssue <> tdiNone;
end;

function TuiTermDoctorFixCommands(AIssue: TuiTermDoctorIssue): TStringArray;
begin
  Result := nil;
  case AIssue of
    tdiTmuxNoDCS:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -g allow-passthrough on';
      end;
    tdiTrueColorClamp:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -ga terminal-overrides ",*:Tc"';
      end;
    tdiMouseMode:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -g mouse on';
      end;
    tdiOsc52Blocked:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -g set-clipboard on';
      end;
    tdiNone: ;
  end;
end;

function TuiTermRestoreSeq: string;
var
  B: TBufStringBuilder;
begin
  { 预计算一次，下次启动前重放归档；record 配对 Init/Done（core 同式）。 }
  B.Init(32);
  try
    AnsiShowCursor(B);
    AnsiLeaveAltScreen(B);
    AnsiSgrReset(B);
    Result := B.ToString;
  finally
    B.Done;
  end;
end;

end.
