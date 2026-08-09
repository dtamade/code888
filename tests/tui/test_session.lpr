program test_session;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  code888.session,
  code888.protocol,
  code888.tui.theme,
  code888.tui.scrollback,
  code888.tui.render,
  code888.tui.app,
  code888.tui.session;

var
  T: TTestSuite;

function MakeSnap(AText: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'm1';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkText;
  S.Messages[0].Parts[0].Text := AText;
  Result := S;
end;

function RowAsString(ABuf: TBuffer; AY: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ABuf.Width - 1 do
    Result := Result + CellGlyphAsString(ABuf.CellAt(I, AY)^);
end;

{ 会话初始渲染：滚动区 + 状态条 + 输入行全屏合成 }
procedure TestSessionRender;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('hello tui'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('hello tui', RowAsString(B, 0)) > 0, 'scrollback first row');
  CheckTrue(Pos('idle', RowAsString(B, 28)) > 0, 'status line row 28');
  CheckTrue(Pos('❯', RowAsString(B, 29)) > 0, 'composer row 29');
  Sess.Free;
  B.Free;
end;

{ follow 模式：视口跟随末尾 }
procedure TestFollowTail;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Snap := MakeSnap('row1'#10'row2'#10'row3'#10'row4');
  Sess.SetSnapshot(Snap);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 6), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckTrue(Pos('row4', RowAsString(B, 3)) > 0, 'tail row visible');
  CheckTrue(Pos('row1', RowAsString(B, 0)) > 0, 'head row visible');
  Sess.Free;
  B.Free;
end;

{ ApplyEvent：Enter → 出 effect + composer 清空 }
procedure TestApplyEventEnter;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyAction(taTypeChar, 0, 'ls', Fx);
  N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
  CheckEqual(1, N, 'enter effect');
  CheckTrue(Fx[0].Kind = efRunRequest, 'run request');
  CheckEqual('ls', Fx[0].Payload, 'payload');
  CheckEqual('', Sess.State.Composer.Input.Text, 'composer cleared');
  Sess.Free;
end;

{ ApplyEvent：PageUp → 滚动（fixed 模式） }
procedure TestApplyEventPageUp;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyEvent(KeyCodeEvent(kcPageUp, []).Key, Fx);
  CheckTrue(Sess.State.View.Mode = smFixed, 'pageup -> fixed');
  CheckTrue(Sess.State.View.Offset = 0, 'clamp at 0');
  Sess.Free;
end;

{ ApplyEvent：End → 回底（follow） }
procedure TestApplyEventEnd;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyAction(taScrollBy, 5, '', Fx);
  CheckTrue(Sess.State.View.Mode = smFixed, 'now fixed');
  Sess.ApplyEvent(KeyCodeEvent(kcEnd, []).Key, Fx);
  CheckTrue(Sess.State.View.Mode = smFollow, 'end -> follow');
  Sess.Free;
end;

{ ApplyEvent：Esc 退出 slash 模式 }
procedure TestApplyEventEscSlash;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.ApplyAction(taTypeChar, 0, '/', Fx);
  CheckTrue(Sess.State.Composer.SlashMode, 'slash on');
  Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
  CheckFalse(Sess.State.Composer.SlashMode, 'slash off');
  CheckEqual('', Sess.State.Composer.Input.Text, 'composer cleared');
  Sess.Free;
end;

{ 窄终端 wrap：行宽跟随布局（ASCII 断言；全角宽字形由 scrollback 套件覆盖） }
procedure TestNarrowWrap;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Sess.SetSnapshot(MakeSnap('abcdefghijklmnopqrstuvwxyz'));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 12, 20), TCell(CELL_EMPTY));
  Sess.Render(B);
  CheckEqual('abcdefghijkl', System.Copy(RowAsString(B, 0), 1, 12),
    'wrap first row = first 12 cols');
  CheckEqual('mnopqrstuvwx', System.Copy(RowAsString(B, 1), 1, 12),
    'wrap second row');
  Sess.Free;
  B.Free;
end;

begin
  T := TTestSuite.Create('code888 tui session (M13 S8)');
  T.Test('session render three band', @TestSessionRender);
  T.Test('follow tail', @TestFollowTail);
  T.Test('apply event enter', @TestApplyEventEnter);
  T.Test('apply event pageup', @TestApplyEventPageUp);
  T.Test('apply event end', @TestApplyEventEnd);
  T.Test('apply event esc slash', @TestApplyEventEscSlash);
  T.Test('narrow wrap', @TestNarrowWrap);

  if not T.Run then
    Halt(1);
end.
