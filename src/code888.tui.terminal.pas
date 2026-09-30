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
  nextpas.core.tui.terminal,
  code888.tui.theme;

type
  TTuiTerminalGuard = object
    FEntered: Boolean;
    constructor Init;
    procedure Enter;
    procedure Leave;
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

implementation

constructor TTuiTerminalGuard.Init;
begin
  FEntered := False;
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
  FEntered := False;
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

end.
