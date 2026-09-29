unit code888.tui.terminal;

{**
 * tui.terminal — 真终端进出 guard（TTuiTerminalGuard：Enter/Leave 配对，退出必复原）
 * + K14 光标谁画谁清（TTerminalCursor：Draw 属主 + Clear 仅属主可清）。
 * 对照 codex terminal_palette（借三档思想，本单元只管光标归属）+
 * grok terminal_default（借极性安全思想，光标色经主题 OSC12，不硬编码）。
 */}


{$mode objfpc}{$H+}

interface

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

implementation

uses
  nextpas.core.tui.terminal;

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

end.
