unit code888.tui.render;

{**
 * M13 S5 — 流式增量渲染器。
 *
 * 把 TScrollbackModel 视口增量写进 core.tui TBuffer：
 * 上一帧行缓存（文本 + 块样式）比较，稳定前缀命中 → 零重写，
 * 只有变化行走 SetString（自然标 dirty），下游 DiffInto 单行输出。
 * 对齐 codex streaming「stable prefix + 末块增量」。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  code888.tui.scrollback,
  code888.tui.theme;

type
  { 按块 Kind 的样式表 }
  TRenderTheme = record
    User: TStyle;
    Agent: TStyle;
    ToolCall: TStyle;
    ToolResult: TStyle;
    Error: TStyle;
    System: TStyle;
  end;

  { 增量视口渲染器：只重写变化行 }
  TScrollbackRenderer = class
  private
    FCacheText: array of string;
    FCacheKind: array of TScrollbackKind;
    FCacheCount: Integer;
    FRow0: Int64;
  public
    constructor Create;
    destructor Destroy; override;

    { 渲染视口 [ARow0, ARow0+AHeight) 到 ABuf 顶部 AHeight 行。
      AHeight 缺省 = 整个 buffer 高（三区布局下滚动区 < 全屏，由 session 指定）。 }
    procedure Render(AModel: TScrollbackModel; ARow0: Int64;
      ABuf: TBuffer; const ATheme: TRenderTheme; AHeight: Integer = -1);

    procedure ClearCache;
  end;

{ 六种块样式（经 core.tui 构建；Error 用主题 Err 色） }
function DefaultRenderTheme(const T: TTuiTheme): TRenderTheme;

{ 按块 Kind 取样式 }
function StyleForKind(const ATheme: TRenderTheme; AKind: TScrollbackKind): TStyle;

implementation

function DefaultRenderTheme(const T: TTuiTheme): TRenderTheme;
begin
  Result.User := StyleFgBg(T.Text, T.Surface);
  Result.Agent := StyleFg(T.Text);
  Result.ToolCall := StyleFg(T.Dim);
  Result.ToolResult := StyleFg(T.Soft);
  Result.Error := StyleFg(T.Err);
  Result.System := StyleFg(T.Info);
end;

function StyleForKind(const ATheme: TRenderTheme; AKind: TScrollbackKind): TStyle;
begin
  case AKind of
    sbUser: Result := ATheme.User;
    sbAgent: Result := ATheme.Agent;
    sbToolCall: Result := ATheme.ToolCall;
    sbToolResult: Result := ATheme.ToolResult;
    sbError: Result := ATheme.Error;
    sbSystem: Result := ATheme.System;
    else Result := ATheme.Agent;
  end;
end;

constructor TScrollbackRenderer.Create;
begin
  inherited Create;
  FRow0 := -1;
  FCacheCount := 0;
end;

destructor TScrollbackRenderer.Destroy;
begin
  inherited Destroy;
end;

procedure TScrollbackRenderer.ClearCache;
begin
  FCacheCount := 0;
  FRow0 := -1;
end;

procedure TScrollbackRenderer.Render(AModel: TScrollbackModel; ARow0: Int64;
  ABuf: TBuffer; const ATheme: TRenderTheme; AHeight: Integer = -1);
var
  LView: array of TScrollbackViewLine;
  LCount, I: Integer;
  LKind: TScrollbackKind;
  LStyle: TStyle;
  LSame: Boolean;
begin
  if AHeight < 0 then
    AHeight := ABuf.Height;
  LCount := AHeight;
  SetLength(LView, LCount);
  LCount := AModel.ViewportLines(ARow0, LCount, LView);
  if LCount > System.Length(FCacheText) then
  begin
    SetLength(FCacheText, LCount);
    SetLength(FCacheKind, LCount);
  end;
  for I := 0 to LCount - 1 do
  begin
    LKind := AModel.BlockAt(LView[I].BlockIndex).Kind;
    LSame := (ARow0 = FRow0) and (I < FCacheCount) and
      (FCacheText[I] = LView[I].Text) and (FCacheKind[I] = LKind);
    if not LSame then
    begin
      LStyle := StyleForKind(ATheme, LKind);
      ABuf.SetString(0, I, LView[I].Text, LStyle);
      if I < System.Length(FCacheText) then
        FCacheText[I] := LView[I].Text;
      if I < System.Length(FCacheKind) then
        FCacheKind[I] := LKind;
    end;
  end;
  { 视口变矮：清掉多出的旧槽位行 }
  if ARow0 = FRow0 then
    for I := LCount to FCacheCount - 1 do
    begin
      if I < System.Length(FCacheText) then
      begin
        ABuf.SetString(0, I, '', ATheme.Agent);
        FCacheText[I] := '';
      end;
    end;
  FRow0 := ARow0;
  FCacheCount := LCount;
end;

end.
