program test_motion;

{ M13 S16a — 动画纯函数层门测：帧推进/缓动/色板缓存/spinner/预算。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.color,
  code888.tui.motion;

var
  T: TTestSuite;

{ 帧推进：t ∈ [0,1)；周期推进循环 }
procedure TestFrame;
begin
  CheckTrue(MotionFrame(0, 2.0, 0.0) >= 0.0, 't0 in range');
  CheckTrue(MotionFrame(0, 2.0, 0.0) < 1.0, 't0 < 1');
  CheckTrue(MotionFrame(30, 2.0, 0.0) >= 0.0, 't30 in range');
  CheckTrue(MotionFrame(60, 2.0, 0.0) < 1.0, 't60 wraps');
  { 相位平移：周期单位 = 帧（kMotionFps=15 下 2s 周期 = 30 帧）}
  CheckTrue(Abs(MotionFrame(15, 30.0, 0.0) - 0.5) < 1e-4,
    '15 帧 / 30 帧周期 = 0.5');
end;

{ 缓动端点与单调性 }
procedure TestEase;
begin
  CheckTrue(Abs(Ease(0.0, eLinear)) < 1e-6, 'linear 0');
  CheckTrue(Abs(Ease(1.0, eLinear) - 1.0) < 1e-6, 'linear 1');
  CheckTrue(Abs(Ease(0.5, eInOut) - 0.5) < 1e-5, 'inout 0.5');
  CheckTrue(Abs(Ease(0.0, eInOut)) < 1e-6, 'inout 0');
  CheckTrue(Abs(Ease(1.0, eInOut) - 1.0) < 1e-6, 'inout 1');
  CheckTrue(Abs(Ease(0.0, eCosine)) < 1e-6, 'cos 0');
  CheckTrue(Abs(Ease(1.0, eCosine) - 1.0) < 1e-6, 'cos 1');
  CheckTrue(Ease(0.25, eInOut) > 0.1, 'inout rising at 0.25');
  CheckTrue(Ease(0.75, eInOut) < 0.9, 'inout flattening at 0.75');
end;

{ 色板缓存：采样端点 + 缓存值复用（无三角函数每帧） }
procedure TestPalette;
var
  P: TMotionPalette;
begin
  P := BuildPalette(16);
  CheckEqual(16, P.Frames, 'palette frames');
  CheckTrue(Abs(P.Value(0)) < 1e-6, 'first sample 0');
  CheckTrue(Abs(P.Value(15) - 1.0) < 1e-6, 'last sample 1');
  CheckTrue(P.Value(8) > P.Value(7), 'cos rising mid');
  { 越界安全 }
  CheckTrue(P.Value(-1) >= 0.0, 'negative index safe');
  CheckTrue(P.Value(99) >= 0.0, 'overflow index safe');
end;

{ spinner：8 帧循环 }
procedure TestSpinner;
begin
  CheckTrue(SpinnerFrame(0) >= 0, 'spinner in range');
  CheckTrue(SpinnerFrame(0) < kSpinnerCount, 'spinner bounded');
  CheckEqual(3, SpinnerFrame(3), 'spinner advance');
  CheckTrue(SpinnerFrame(20) >= 0, 'spinner wraps');
end;

{ shimmer 扫描与呼吸：循环区间 }
procedure TestScan;
var
  I: Integer;
  T1, T2: Single;
begin
  T1 := ShimmerScan(0);
  T2 := ShimmerScan(30);
  CheckTrue(T1 >= 0.0, 'shimmer in range');
  CheckTrue(T2 < 1.0, 'shimmer bounded');
  CheckTrue(Abs(BreathingT(0)) < 1e-6, 'breath 0 = dim');
  CheckTrue(BreathingT(7) > 0.9, 'breath mid = bright');
  CheckTrue(BreathingT(15) < 1e-6, 'breath back to dim');
  for I := 0 to 60 do
    CheckTrue((ShimmerScan(I) >= 0.0) and (ShimmerScan(I) < 1.0),
      'scan range invariant');
end;

{ 动画帧门：上限内允许，超限拒绝（K2.4c 分名：MotionFrameOK 为正名，MotionBudgetOK 为一版本转发） }
procedure TestBudget;
begin
  CheckTrue(MotionFrameOK(0), 'zero rows ok');
  CheckTrue(MotionFrameOK(kMotionMaxRows), 'at limit ok');
  CheckTrue(not MotionFrameOK(kMotionMaxRows + 1), 'over limit rejected');
  CheckTrue(MotionBudgetOK(0), 'legacy forward ok');
  CheckTrue(not MotionBudgetOK(kMotionMaxRows + 1), 'legacy forward rejects');
end;

begin
  T := TTestSuite.Create('tui motion (M13 S16a)');
  T.Test('frame advance', @TestFrame);
  T.Test('easing table', @TestEase);
  T.Test('palette cache', @TestPalette);
  T.Test('spinner frames', @TestSpinner);
  T.Test('shimmer + breath', @TestScan);
  T.Test('budget gate', @TestBudget);
  if not T.Run then
    Halt(1);
end.
