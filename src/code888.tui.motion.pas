unit code888.tui.motion;

{**
 * M13 S16a — 动画纯函数层（UX.md §1）：时间驱动颜色/字符动画。
 *
 * 时钟 = AppLoop OnTick（与选区同注入源）；本单元全部纯函数、无 IO。
 * 预算：kMotionMaxRows=8、kMotionFps=15（grok 30fps 收紧版）；
 * 颜色混合复用 core ColorInterp（RGB 线性插值，任一端非 RGB 退化）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.version,
  nextpas.core.tui.color;

const
  { 动画预算（UX.md §1.1/§1.4；单源 CODE888_MOTION_*） }
  kMotionMaxRows = CODE888_MOTION_MAX_ROWS;
  kMotionFps = CODE888_MOTION_FPS;

  { spinner 帧序列（无真彩回退的纯字符动画；单源 CODE888_TUI_SPINNER_COUNT） }
  kSpinnerFrames = '⠋⠙⠹⠸⠼⠴⠦⠧';
  kSpinnerCount = CODE888_TUI_SPINNER_COUNT;

type
  { 缓动函数表（UX.md §1.2；cos = codex shimmer 0.5(1+cos) 语义） }
  TEasing = (eLinear, eInOut, eCosine);

  { 色板缓存：cos 表预计算（避免每帧三角函数）；0..N-1 采样 [0,1] }
  TMotionPalette = record
    Frames: Integer;
    Values: array of Single;   { Ease(i/N) 采样 }
    function Value(AIndex: Integer): Single;
  end;

{ 动画推进：tick/period/phase → t ∈ [0,1)（纯函数） }
function MotionFrame(AFrame: QWord; APeriod: Double; APhase: Double): Single;

{ 缓动映射 t ∈ [0,1] → 缓动值 ∈ [0,1] }
function Ease(AT: Single; AEasing: TEasing): Single;

{ 构建色板（N 采样；eCosine = 0.5*(1+cos(2π·i/N)) 循环扫描语义） }
function BuildPalette(AFrames: Integer; AEasing: TEasing = eCosine): TMotionPalette;

{ spinner 帧索引（tick 推进；kMotionFps 节流） }
function SpinnerFrame(AFrame: QWord): Integer;

{ shimmer 扫描位置 t ∈ [0,1)（2s 周期；codex shimmer 语义） }
function ShimmerScan(AFrame: QWord; APeriod: Double = 2.0): Single;

{ 呼吸明暗（流式光标 ▍；1s 周期 cos 明暗） }
function BreathingT(AFrame: QWord; APeriod: Double = 1.0): Single;

{ 动画帧门：活动行动画行 ≤ kMotionMaxRows 才允许新增动画（K2.4c 分名：动画域称 Frame，
  Budget 一词只留计费域，旧名 MotionBudgetOK 保留一版本转发） }
function MotionFrameOK(AActiveRows: Integer): Boolean;
function MotionBudgetOK(AActiveRows: Integer): Boolean; deprecated 'use MotionFrameOK';

implementation

uses
  nextpas.core.math.scalar,
  nextpas.core.math.trig;

function MotionFrame(AFrame: QWord; APeriod: Double; APhase: Double): Single;
var
  LPos: Double;
begin
  if APeriod <= 0 then
    Exit(0.0);
  LPos := (AFrame / APeriod) + APhase;
  Result := LPos - Floor(LPos);
end;

function Ease(AT: Single; AEasing: TEasing): Single;
begin
  case AEasing of
    eInOut: Result := AT * AT * (3.0 - 2.0 * AT);
    eCosine: Result := 0.5 * (1.0 - Cos(PI_VALUE * AT));
    else Result := AT;
  end;
end;

function TMotionPalette.Value(AIndex: Integer): Single;
begin
  if (Frames <= 0) or (AIndex < 0) or (AIndex >= System.Length(Values)) then
    Exit(0.0);
  Result := Values[AIndex];
end;

function BuildPalette(AFrames: Integer; AEasing: TEasing): TMotionPalette;
var
  I: Integer;
begin
  Result.Frames := AFrames;
  SetLength(Result.Values, AFrames);
  for I := 0 to AFrames - 1 do
    if AFrames > 1 then
      Result.Values[I] := Ease(I / (AFrames - 1), AEasing)
    else
      Result.Values[I] := Ease(1.0, AEasing);
end;

function SpinnerFrame(AFrame: QWord): Integer;
begin
  { AFrame 已是调用方按 kMotionFps 推进的整数时钟，直接取模 }
  Result := AFrame mod kSpinnerCount;
end;

function ShimmerScan(AFrame: QWord; APeriod: Double): Single;
begin
  Result := MotionFrame(AFrame, APeriod * kMotionFps, 0.0);
end;

function BreathingT(AFrame: QWord; APeriod: Double): Single;
begin
  { 循环呼吸：0 暗 → 半周期最亮 → 周期末回暗（0.5*(1-cos 2πt)）}
  Result := 0.5 * (1.0 - Cos(2.0 * PI_VALUE *
    MotionFrame(AFrame, APeriod * kMotionFps, 0.0)));
end;

function MotionFrameOK(AActiveRows: Integer): Boolean;
begin
  Result := AActiveRows <= kMotionMaxRows;
end;

function MotionBudgetOK(AActiveRows: Integer): Boolean;
begin
  Result := MotionFrameOK(AActiveRows);
end;

end.
