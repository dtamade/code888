program tui_drawer_demo;
{**
 * M13 S1 真实终端原型：TApp 事件循环 + 底部圆角抽屉 + 主题。
 * 非产品——验证真实终端排版/动画效果，作为 S1 骨架与抽屉的视觉基准。
 * 用 nextpas.core.tui.full 门面 + code888.tui.theme。
 * 按键：Enter/space 展开收起抽屉 · Esc 退出。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.tui.full,
  nextpas.core.tui.anim,
  nextpas.core.base,
  code888.tui.theme;

type
  TDrawerState = (dsHidden, dsOpening, dsOpen, dsClosing);

  TDrawerDemo = class(TApp)
  private
    FState: TDrawerState;
    FAnim: TTransition;
    FTheme: TTuiTheme;
  protected
    procedure Render(var AFrame: TFrame); override;
    procedure HandleEvent(const Ev: TEvent); override;
    procedure OnTick; override;
  public
    constructor Create;
    procedure Toggle;
  end;

constructor TDrawerDemo.Create;
begin
  inherited Create;
  FState := dsOpen;
  FAnim := TTransition.Create(1.0, 1.0, 0);
  FTheme := TuiThemeBuild(ttGrokNight);
end;

procedure TDrawerDemo.Toggle;
begin
  case FState of
    dsHidden, dsClosing:
      begin
        FState := dsOpening;
        FAnim := TTransition.Create(0.0, 1.0, 200);
      end;
    dsOpen, dsOpening:
      begin
        FState := dsClosing;
        FAnim := TTransition.Create(1.0, 0.0, 180);
      end;
  end;
end;

procedure TDrawerDemo.OnTick;
begin
  { 推进抽屉动画 }
  if (FState = dsOpening) or (FState = dsClosing) then
  begin
    FAnim.Advance(16);
    if (FState = dsOpening) and FAnim.Done then
      FState := dsOpen
    else if (FState = dsClosing) and FAnim.Done then
      FState := dsHidden;
    RequestAnimationFrame;
  end;
end;

procedure TDrawerDemo.Render(var AFrame: TFrame);
var
  B: TBuffer;
  W, H, DH, DrawerH, I: Integer;
  Line: string;
  st: TStyle;
const
  SP = #32;
begin
  B := AFrame.Buffer;
  W := B.Width;
  H := B.Height;
  WriteLn(StdErr, 'DBG buf W=' + IntToStr(W) + ' H=' + IntToStr(H) + ' area=' + IntToStr(AFrame.Area.Width) + 'x' + IntToStr(AFrame.Area.Height));
  { 全屏铺底 }
  B.FillRect(TRect.Make(0, 0, W, H), SP, StyleFgBg(FTheme.Text, FTheme.Bg));

  { Header }
  B.SetString(0, 0, ' code888 0.1.0  ', StyleFg(FTheme.Primary));
  B.SetString(W - 24, 0, 'MCP · Skill · 设置 [s]', StyleFg(FTheme.Dim));
  Line := '';
  for I := 0 to W - 1 do
    Line := Line + '─';
  B.SetString(0, 1, Line, StyleFg(FTheme.Border));

  { tabs }
  B.SetString(2, 1, '[Grok 1]', StyleFg(FTheme.Primary));
  B.SetString(11, 1, '  [Files 2]  [Edit 3]  [Diff 4]  [Todo 5]', StyleFg(FTheme.Soft));

  { body 双栏 }
  B.SetString(1, 3, ' workspace  │  $ 你好，我能帮你什么？', StyleFg(FTheme.Soft));
  B.SetString(1, 4, ' src/       │  助理：我正在分析代码库…', StyleFg(FTheme.Soft));
  B.SetString(1, 5, ' runtime    │  ┌─ diff ─────────────────┐', StyleFg(FTheme.Soft));
  B.SetString(18, 6, '│ - old line              │', StyleFg(FTheme.Err));
  B.SetString(18, 7, '│ + new line              │', StyleFg(FTheme.Ok));
  B.SetString(18, 8, '└─────────────────────────┘', StyleFg(FTheme.Soft));
  B.SetString(1, 9, '           │  · 正在流式输出…', StyleFg(FTheme.Soft));

  { 底部抽屉 }
  DrawerH := Round(8 * FAnim.Value);
  if FState = dsOpen then
    DrawerH := 8;
  if DrawerH > 0 then
  begin
    DH := DrawerH;
    B.FillRect(TRect.Make(1, H - DH, W - 2, DH), SP, StyleFgBg(FTheme.Text, FTheme.Surface));
    { 圆角顶边 }
    Line := '╭';
    for I := 0 to W - 4 do
      Line := Line + '─';
    Line := Line + '╮';
    B.SetString(1, H - DH, Line, StyleFg(FTheme.Border));
    { 标题栏 + 收起按钮 }
    B.SetString(3, H - DH + 1, ' ▔▔▔▔▔▔ 会话抽屉', StyleFg(FTheme.Primary));
    B.SetString(W - 10, H - DH + 1, '[×]', StyleFg(FTheme.Dim));
    Line := '';
    for I := 0 to W - 3 do
      Line := Line + '─';
    B.SetString(1, H - DH + 2, Line, StyleFg(FTheme.Border));
    if DH > 3 then
    begin
      B.SetString(3, H - DH + 3, ' ● 分析代码库       1m ago', StyleFg(FTheme.Primary));
      B.SetString(3, H - DH + 4, '   重新设计权限模型', StyleFg(FTheme.Text));
      B.SetString(3, H - DH + 5, ' ○ 修复 daemon 并发', StyleFg(FTheme.Text));
      if DH > 6 then
      begin
        B.SetString(3, H - DH + 6, ' ○ 添加 test_config schema', StyleFg(FTheme.Text));
        B.SetString(3, H - DH + 7, ' [新建 ⌘N]  [删除 ⌘⌫]  [继续 ⏎]', StyleFg(FTheme.Soft));
      end;
    end;
  end;

  { 底部状态行 }
  B.SetString(1, H - 1, ' Enter 展开/收起 · Esc 退出 ', StyleFg(FTheme.Dim));
end;

procedure TDrawerDemo.HandleEvent(const Ev: TEvent);
begin
  if Ev.Kind = evKey then
  begin
    if Ev.Key.Code = kcEnter then
      Toggle
    else if Ev.Key.Code = kcEsc then
      Quit;
  end;
  inherited HandleEvent(Ev);
end;

var
  App: TDrawerDemo;
begin
  App := TDrawerDemo.Create;
  try
    App.Run;
  finally
    App.Free;
  end;
end.
