unit code888.tui.scroll;

{**
 * M13 S21 — 统一滚动控制器（SCROLL.md）。
 *
 * 一处滚动语义，处处一致：scrollback / slash / todo / subagents /
 * session picker 全部复用同一控制器。全部数学委托 core IScrollbar
 * （ThumbStart/ThumbSize/HitAt/OffsetFromDragY/PageUp/PageDown/Clamped），
 * 本模块只做「区域模型 → core 数学 → 渲染/交互」的薄接线——零自研滚动几何。
 *
 * 自动隐藏（§4）：visible >= total → 不渲染（槽位回收给内容）；
 * 键位/滚轮能力保留（隐藏 ≠ 禁用）。隐藏判定属于渲染期一次比较，
 * 不进模型——零状态。
 *
 * 区域模型为值类型（数据提供者传入），控制器无状态。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  nextpas.core.tui.widget.scrollbar,
  code888.tui.theme;

type
  { 命中结果 re-export（调用方不直接 uses core widget） }
  TuiScrollHit = TScrollbarHit;

  { 滚动区域模型三元组（§1）；Total/Offset 用 Int64（模型行数可能超 32 位） }
  TuiScrollRegion = record
    Total: Int64;
    Visible: Integer;
    Offset: Int64;
  end;

  { S21 滚动条交互装配（值语义；mkDown/mkDrag/mkUp 更新，渲染/命中消费）。
    Drag = 拖拽手柄会话中；DragHit = 本次按下命中（mkUp 间保持）；
    Active = 本帧可滚（visible<total）；Track = 槽位 rect（视口坐标，
    Y=0 = 滚动区首行；Render 记录）。控制器实例仍由持有者 owner 持有，
    不入装配。 }
  TuiScrollState = record
    Drag: Boolean;
    DragHit: TuiScrollHit;
    Active: Boolean;
    Track: TRect;
  end;

{ Scroll assembly (value semantics): init + slot hit. }
procedure SessionScrollStateInit(var AState: TuiScrollState);
function SessionScrollTrackHit(const AState: TuiScrollState; AX, AY: Integer): Boolean;

type
  { 统一滚动控制器：core IScrollbar 数学的接线层 }
  TuiScrollCtrl = class
  private
    FBar: IScrollbar;
    function Bar(const ARegion: TuiScrollRegion): IScrollbar;
    function ClampToInt(AValue: Int64): Integer;
  public
    constructor Create;
    destructor Destroy; override;

    { 自动隐藏：无可滚空间（visible >= total）→ 不渲染 }
    function ShouldHide(const ARegion: TuiScrollRegion): Boolean;

    { 手柄几何（床 track 整流宽 1 列；ATrackH = 槽位高） }
    function ThumbStart(const ARegion: TuiScrollRegion;
      ATrackH: Integer): Integer;
    function ThumbSize(const ARegion: TuiScrollRegion;
      ATrackH: Integer): Integer;

    { 命中：shAbove / shThumb / shBelow（未命中槽位 → shNone） }
    function Hit(const ARegion: TuiScrollRegion; const ATrack: TRect;
      AY: Integer): TuiScrollHit;

    { 拖拽映射：拖拽 Y → 首可见行 }
    function OffsetFromDragY(const ARegion: TuiScrollRegion;
      const ATrack: TRect; ADragY: Integer): Int64;

    { 分页步长 / 钳制 }
    function PageUp(const ARegion: TuiScrollRegion): Int64;
    function PageDown(const ARegion: TuiScrollRegion): Int64;
    function Clamped(const ARegion: TuiScrollRegion): Int64;

    { 渲染：track '│' + thumb '█'（槽位 rect；1 列宽；字形与 modal/设计一致）。
      T2：主题必须显传（C4；旧三参重载已删，REMOVAL_IN 0.2.0 落 CONTRACT §10）。 }
    procedure Render(ABuf: TBuffer; const ATrack: TRect;
      const ARegion: TuiScrollRegion; const ATheme: TTuiTheme); overload;

  end;

{ G12 零分配探针（只读）：本进程累计创建的控制器数。模态键路复用单例后，
  首个暖机之后重复调用 Modal* 不得再增长（门测 test_modal 零分配项直驱）。 }
function TuiScrollCtrlCreationsForTest: Integer;

{ 共享无状态控制器：渲染/命中热路径复用（进程级单例，调用方不得 Free；
  TUI 单线程，控制器无状态）。 }
function TuiScrollCtrlShared: TuiScrollCtrl;

implementation

{ G12 创建计数（单调，只增；TUI 单线程，调用方暖机后取差值断言零新增）。 }
var
  GScrollCtrlCreations: Integer = 0;

function TuiScrollCtrlCreationsForTest: Integer;
begin
  Result := GScrollCtrlCreations;
end;

constructor TuiScrollCtrl.Create;
begin
  inherited Create;
  Inc(GScrollCtrlCreations);
  FBar := TScrollbar.New;
end;

var
  GSharedScrollCtrl: TuiScrollCtrl = nil;

function TuiScrollCtrlShared: TuiScrollCtrl;
begin
  if GSharedScrollCtrl = nil then
    GSharedScrollCtrl := TuiScrollCtrl.Create;
  Result := GSharedScrollCtrl;
end;

procedure SessionScrollStateInit(var AState: TuiScrollState);
begin
  AState.Drag := False;
  AState.DragHit := shNone;
  AState.Active := False;
  AState.Track := Default(TRect);
end;

function SessionScrollTrackHit(const AState: TuiScrollState; AX, AY: Integer): Boolean;
var
  L: TRect;
begin
  Result := False;
  if not AState.Active then
    Exit;
  L := AState.Track;
  Result := (AX = L.X) and (AY >= L.Y) and (AY < L.Y + L.Height);
end;

destructor TuiScrollCtrl.Destroy;
begin
  FBar := nil;
  inherited Destroy;
end;

function TuiScrollCtrl.ClampToInt(AValue: Int64): Integer;
begin
  if AValue > MaxInt then
    Result := MaxInt
  else if AValue < 0 then
    Result := 0
  else
    Result := Integer(AValue);
end;

function TuiScrollCtrl.Bar(const ARegion: TuiScrollRegion): IScrollbar;
begin
  Result := FBar
    .WithTotal(ClampToInt(ARegion.Total))
    .WithVisible(ARegion.Visible)
    .WithOffset(ClampToInt(ARegion.Offset));
end;

function TuiScrollCtrl.ShouldHide(const ARegion: TuiScrollRegion): Boolean;
begin
  Result := ARegion.Visible >= ARegion.Total;
end;

function TuiScrollCtrl.ThumbStart(const ARegion: TuiScrollRegion;
  ATrackH: Integer): Integer;
begin
  Result := Bar(ARegion).ThumbStart(ATrackH);
end;

function TuiScrollCtrl.ThumbSize(const ARegion: TuiScrollRegion;
  ATrackH: Integer): Integer;
begin
  Result := Bar(ARegion).ThumbSize(ATrackH);
end;

function TuiScrollCtrl.Hit(const ARegion: TuiScrollRegion;
  const ATrack: TRect; AY: Integer): TuiScrollHit;
begin
  Result := Bar(ARegion).HitAt(ATrack, AY);
end;

function TuiScrollCtrl.OffsetFromDragY(const ARegion: TuiScrollRegion;
  const ATrack: TRect; ADragY: Integer): Int64;
begin
  Result := Bar(ARegion).OffsetFromDragY(ATrack, ADragY);
end;

function TuiScrollCtrl.PageUp(const ARegion: TuiScrollRegion): Int64;
begin
  Result := Bar(ARegion).PageUp;
end;

function TuiScrollCtrl.PageDown(const ARegion: TuiScrollRegion): Int64;
begin
  Result := Bar(ARegion).PageDown;
end;

function TuiScrollCtrl.Clamped(const ARegion: TuiScrollRegion): Int64;
begin
  Result := Bar(ARegion).Clamped;
end;

procedure TuiScrollCtrl.Render(ABuf: TBuffer; const ATrack: TRect;
  const ARegion: TuiScrollRegion; const ATheme: TTuiTheme);
var
  LTS, LTSz, I: Integer;
  LTrackStyle, LThumbStyle: TStyle;
begin
  if ShouldHide(ARegion) or (ATrack.Height <= 0) then
    Exit;
  LTS := ThumbStart(ARegion, ATrack.Height);
  LTSz := ThumbSize(ARegion, ATrack.Height);
  if (LTS < 0) or (LTS + LTSz > ATrack.Height) then
    Exit;
  LTrackStyle := ThemeStylePopupScrollbar(ATheme);
  LThumbStyle := ThemeStylePopupThumb(ATheme);
  for I := 0 to ATrack.Height - 1 do
    if (I < LTS) or (I >= LTS + LTSz) then
      ABuf.SetString(ATrack.X, ATrack.Y + I, '│', LTrackStyle)
    else
      ABuf.SetString(ATrack.X, ATrack.Y + I, '█', LThumbStyle);
end;

end.