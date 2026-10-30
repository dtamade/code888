program test_motion;

{ M13 S16a — 动画纯函数层门测：帧推进/缓动/色板缓存/spinner/预算/ReducedMotion/fade。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.tui.color,
  code888.tui.motion,
  code888.tui.session.view.anim;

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

{ ReducedMotion 静态回退：开后三 RM 函数恒值 + MotionAllowed False + 渲染口同口径；
  关后恢复 }
procedure TestReducedMotion;
begin
  SetReducedMotion(False);
  CheckTrue(MotionAllowed, 'motion allowed by default');
  CheckTrue(SpinnerFrameRM(7) = SpinnerFrame(7), 'rm off spinner passthrough');
  CheckTrue(SessionViewSpinnerChar(7) <> SessionViewSpinnerChar(0),
    'spinner char advances when motion allowed');
  CheckTrue(SessionViewAnimGate(True, False, True),
    'anim gate allows under motion');
  SetReducedMotion(True);
  CheckTrue(ReducedMotionEnabled, 'rm flag on');
  CheckTrue(not MotionAllowed, 'motion denied under reduced');
  CheckEqual(0, SpinnerFrameRM(0), 'rm spinner static frame 0');
  CheckEqual(0, SpinnerFrameRM(7), 'rm spinner static any frame');
  CheckTrue(SessionViewSpinnerChar(7) = SessionViewSpinnerChar(0),
    'rm spinner char static');
  CheckTrue(not SessionViewAnimGate(True, False, True), 'rm anim gate denies');
  CheckTrue(Abs(ShimmerScanRM(11)) < 1e-6, 'rm shimmer static 0.0');
  CheckTrue(Abs(ShimmerScanRM(29)) < 1e-6, 'rm shimmer static any frame');
  CheckTrue(Abs(BreathingTRM(3) - 0.5) < 1e-6, 'rm breathing static 0.5');
  CheckTrue(Abs(BreathingTRM(7) - 0.5) < 1e-6, 'rm breathing static any frame');
  SetReducedMotion(False);
  CheckTrue(MotionAllowed, 'motion restored');
  CheckEqual(3, SpinnerFrameRM(3), 'spinner restored');
  CheckTrue(BreathingTRM(7) > 0.9, 'breathing restored');
end;

{ fade/▼N 三态：fade 0/150/300/999 + NewCount 0/1/99 文案 }
procedure TestFadeNewCount;
begin
  CheckTrue(Abs(TuiMotionFade(0)) < 1e-6, 'fade 0ms = 0');
  CheckTrue(Abs(TuiMotionFade(-5)) < 1e-6, 'fade negative clamped');
  CheckTrue(Abs(TuiMotionFade(150) - 0.5) < 1e-6, 'fade 150ms = 0.5');
  CheckTrue(Abs(TuiMotionFade(300) - 1.0) < 1e-6, 'fade 300ms = 1');
  CheckTrue(Abs(TuiMotionFade(999) - 1.0) < 1e-6, 'fade clamped at 1');
  CheckTrue(TuiNewCountText(0, True) = '', 'newcount 0 empty');
  CheckTrue(TuiNewCountText(-2, True) = '', 'newcount negative empty');
  CheckTrue(TuiNewCountText(1, True) = '▼1 new', 'newcount 1 text');
  CheckTrue(TuiNewCountText(99, True) = '▼99 new', 'newcount 99 text');
  CheckTrue(TuiNewCountText(5, False) = '', 'newcount flash-off hidden');
end;

{ P2-169 门测：300ms fade 端点/中点 + 负年龄钳 }
procedure TestMotionFade;
begin
  CheckTrue(Abs(MotionFade(0)) < 1e-6, 'motionfade 0ms = 0');
  CheckTrue(Abs(MotionFade(-9)) < 1e-6, 'motionfade negative = 0');
  CheckTrue(Abs(MotionFade(150) - 0.5) < 1e-6, 'motionfade 150ms = 0.5');
  CheckTrue(Abs(MotionFade(300) - 1.0) < 1e-6, 'motionfade 300ms = 1');
  CheckTrue(Abs(MotionFade(9999) - 1.0) < 1e-6, 'motionfade past = 1');
end;

{ P2-169 门测：▼N new 闪 2 次（4×200ms 相）后静态 + 文案/显隐 }
procedure TestUnseenBlink;
begin
  CheckTrue(MotionBlinkOn(-1, 100.0), 'no since = static visible');
  CheckTrue(MotionBlinkOn(10.0, 10.0), 'phase 0 visible');
  CheckTrue(not MotionBlinkOn(10.0, 10.2), 'phase 1 hidden');
  CheckTrue(MotionBlinkOn(10.0, 10.4), 'phase 2 visible');
  CheckTrue(not MotionBlinkOn(10.0, 10.6), 'phase 3 hidden');
  CheckTrue(MotionBlinkOn(10.0, 10.8), 'after 800ms static visible');
  CheckTrue(MotionBlinkOn(10.0, 99.0), 'long after static visible');

  CheckTrue(TuiUnseenBlinkOn(10.0, 10.2, True) = False, 'anim gate hides phase 1');
  CheckTrue(TuiUnseenBlinkOn(10.0, 10.2, False), 'anim off static visible');

  CheckTrue(TuiUnseenBlinkActive(3, False, 10.0, 10.1, True),
    'blink active in window');
  CheckTrue(not TuiUnseenBlinkActive(3, False, 10.0, 10.8, True),
    'blink inactive after window');
  CheckTrue(not TuiUnseenBlinkActive(0, False, 10.0, 10.1, True),
    'blink inactive without unseen');
  CheckTrue(not TuiUnseenBlinkActive(3, True, 10.0, 10.1, True),
    'blink inactive while following');
  CheckTrue(not TuiUnseenBlinkActive(3, False, -1, 10.1, True),
    'blink inactive without since');

  CheckTrue(TuiUnseenText(1, True) = '▼1 new（Ctrl+L 回底）',
    'unseen text single source');
  CheckTrue(TuiUnseenText(1, False) = '', 'unseen text hidden phase');
  CheckTrue(TuiUnseenText(0, True) = '', 'unseen text zero empty');
end;

begin
  T := TTestSuite.Create('tui motion (M13 S16a)');
  T.Test('frame advance', @TestFrame);
  T.Test('easing table', @TestEase);
  T.Test('palette cache', @TestPalette);
  T.Test('spinner frames', @TestSpinner);
  T.Test('shimmer + breath', @TestScan);
  T.Test('reduced-motion-static-fallback', @TestReducedMotion);
  T.Test('fade-newcount', @TestFadeNewCount);
  T.Test('motion fade 300ms', @TestMotionFade);
  T.Test('unseen blink + copy', @TestUnseenBlink);
  if not T.Run then
    Halt(1);
end.
