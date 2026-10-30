unit code888.tui.motion;

{**
 * M13 S16a — 动画纯函数层（UX.md §1）：时间驱动颜色/字符动画。
 *
 * 时钟 = AppLoop OnTick（与选区同注入源）；本单元全部纯函数、无 IO。
 * 预算：kMotionFps=15（grok 30fps 收紧版）。**卡节拍，不卡行数**——
 * t13i 退役 `kMotionMaxRows`/`MotionFrameOK`：三仓一致（codex 只有
 * `MAX_ANIMATION_FPS=60`、opencode 只有 `maxFps=30`，grok-build 的
 * `PaintedAnimations{spinner,blink}` 是**布尔**且头注写死「投影但未绘制的
 * 行不计入」），**没有一家给「同时动画的行数」设上限**；行数上限要成立得有
 * 逐行动画登记点 + 淘汰序，本仓唯一逐帧变样式的面是状态行
 * （`view.status.pas`，`ALayout.Status.Y` 固定容器行），既不可淘汰也不滚动。
 * 留一个零调用点、名字却断言着一条没有实现的策略，比没有更坏——后来人 grep
 * 到它会以为预算在生效。详见 UX.md §1.4。
 * 颜色混合复用 core ColorInterp（RGB 线性插值，任一端非 RGB 退化）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.version,
  nextpas.core.tui.color;

const
  { 动画预算（UX.md §1.1/§1.4；单源 CODE888_MOTION_*）。
    t13i：只剩帧率上限——「动画行数上限」已退役，理由见单元头注。 }
  kMotionFps = CODE888_MOTION_FPS;

  { spinner 帧序列（无真彩回退的纯字符动画；单源 CODE888_TUI_SPINNER_COUNT） }
  kSpinnerFrames = '⠋⠙⠹⠸⠼⠴⠦⠧';
  kSpinnerCount = CODE888_TUI_SPINNER_COUNT;

  { P2-169 消费面节拍：新块 fade 时长 + `▼N new` 闪 2 次的相宽/总长。 }
  kMotionFadeMs = CODE888_MOTION_FADE_MS;
  kUnseenBlinkMs = CODE888_TUI_UNSEEN_BLINK_MS;
  kUnseenBlinkPhaseMs = CODE888_TUI_UNSEEN_BLINK_PHASE_MS;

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

{ 新块 fade 进度（P2-169）：首 kMotionFadeMs 线性 0→1；负年龄钳 0，
  到期恒 1。调用方以块出生毫秒与当前渲染时钟算年龄。 }
function MotionFade(AAgeMs: Int64): Single;

{ `▼N new` 闪烁相（P2-169）：SinceSec<0 = 无闪（常显）；自 SinceSec 起
  4 × kUnseenBlinkPhaseMs 相（奇相隐、偶相显），总长 kUnseenBlinkMs 后
  恒显（闪 2 次后静态）。纯函数，调用方按渲染时钟判断显隐。 }
function MotionBlinkOn(ASinceSec, ANowSec: Double): Boolean;

{ T13 ReducedMotion 开关（默认关；开后各 RM 节拍函数取静态回退值，
  关闭零成本——调用方 anim 口据此短路，不推进帧）。 }
function ReducedMotionEnabled: Boolean;
procedure SetReducedMotion(AEnabled: Boolean);

{ MotionAllowed = 非 Reduced 即 True（节拍门谓词；与 AAnimEnabled 同层装配）。 }
function MotionAllowed: Boolean;

{ RM 静态回退节拍（Reduced 时恒返中性值：spinner 恒 0 即首帧静态字形；
  shimmer 恒 0.0 即无扫描带；breathing 恒 0.5 即半亮常显）。 }
function SpinnerFrameRM(AFrame: QWord): Integer;
function ShimmerScanRM(AFrame: QWord; APeriod: Double = 2.0): Single;
function BreathingTRM(AFrame: QWord; APeriod: Double = 1.0): Single;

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

function MotionFade(AAgeMs: Int64): Single;
begin
  if AAgeMs <= 0 then
    Exit(0.0);
  if AAgeMs >= kMotionFadeMs then
    Exit(1.0);
  Result := AAgeMs / kMotionFadeMs;
end;

function MotionBlinkOn(ASinceSec, ANowSec: Double): Boolean;
var
  LAgeMs: Double;
begin
  if ASinceSec < 0 then
    Exit(True);
  LAgeMs := (ANowSec - ASinceSec) * 1000.0;
  if LAgeMs <= 0 then
    Exit(True);
  { 秒差转毫秒会落在相位边界内侧（10.2-10.0 → 199.999…），补亚毫秒 ε
    归一到边界语义：200ms 即进奇相（隐），800ms 即出窗（恒显）。 }
  LAgeMs := LAgeMs + 1e-6;
  if LAgeMs >= kUnseenBlinkMs then
    Exit(True);
  Result := (Trunc(LAgeMs) div kUnseenBlinkPhaseMs) mod 2 = 0;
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

var
  { T13 ReducedMotion 全局开关（默认关；只经 SetReducedMotion 改写）。 }
  GReducedMotion: Boolean = False;

function ReducedMotionEnabled: Boolean;
begin
  Result := GReducedMotion;
end;

procedure SetReducedMotion(AEnabled: Boolean);
begin
  GReducedMotion := AEnabled;
end;

function MotionAllowed: Boolean;
begin
  Result := not GReducedMotion;
end;

function SpinnerFrameRM(AFrame: QWord): Integer;
begin
  if GReducedMotion then
    Exit(0);
  Result := SpinnerFrame(AFrame);
end;

function ShimmerScanRM(AFrame: QWord; APeriod: Double): Single;
begin
  if GReducedMotion then
    Exit(0.0);
  Result := ShimmerScan(AFrame, APeriod);
end;

function BreathingTRM(AFrame: QWord; APeriod: Double): Single;
begin
  if GReducedMotion then
    Exit(0.5);
  Result := BreathingT(AFrame, APeriod);
end;

end.
