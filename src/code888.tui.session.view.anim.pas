{ 刀 8（S45j）—— 动画与脏标记窄口。

  持有什么：**什么都不持**。
  不持什么：动画的时钟真源（`FClock` 由会话侧持有，按值传 NowSec）。

  纯度：全部薄转发到 `code888.tui.motion` / `code888.tui.dirty`——本单元
    的存在意义是**让渲染面不直调叶单元**（t17b 起的既定分层）。
}
unit code888.tui.session.view.anim;

interface

uses
  code888.tui.dirty,
  code888.tui.motion,
  nextpas.core.base,
  nextpas.core.tui.buffer;

{ t17b：motion 窄口（session 动画帧/ spinner /呼吸/shimmer 唯一入口）。 }
function SessionViewAnimFrame(ANowSec: Double): QWord;

function SessionViewSpinnerChar(AFrame: QWord): string;

function SessionViewBreathing(AFrame: QWord): Single;

function SessionViewShimmer(AFrame: QWord): Single;

{ 渲染时钟门纯函数（动画开关 ∧ 非拖拽 ∧ turn 活跃 ∧ MotionAllowed；三调用点同谓词）。 }
function SessionViewAnimGate(AAnimEnabled, AScrollDrag,
  ATurnActive: Boolean): Boolean;

{ t17b：dirty 窄口（直写 cell 后的行标记唯一入口）。
  T2 单源：QWord fast-path（行 <64，直达 core 兼容窗）+
  显式集合（任意高度权威；core MarkRowDirty 私有，外部直写走本口显式记账，
  与 core IsRowDirty/ClearDirtyRows 同口径）。
  旧调用只标 fast-path（`TuiMarkDirty`）在高屏（≥64）漏标（C1）；
  本口经 `TuiMarkDirtyFull` 全高度记账。调用方须持有 `TTuiDirtySet`
  上下文（见签名）；composer cursor 行由 composer 口直标（见该单元）。 }
procedure SessionViewMarkDirty(ABuf: TBuffer; var ASet: TTuiDirtySet; AY: Integer);

{ shimmer 扫描带纯函数（band=5；末端钳制文本长；与旧内联逐字节一致）。 }
procedure SessionViewShimmerBand(AShimmer: Single; ATextLen: Integer;
  out ABandPos, AEnd: Integer);

{ 呼吸光标可见判定纯函数（文本+1 列仍在区间内；与旧内联逐字节一致）。 }
function SessionViewStatusCursorOn(const AText: string; AAvail: Integer): Boolean;
{ 长度版（渲染热路径直接给已组装 body 的字节长，不构造临时串）。 }
function SessionViewStatusCursorOnLen(ATextLen, AAvail: Integer): Boolean;

{ P2-169 新消息 fade 纯函数（首 300ms 线性 0→1；终态恒全亮，对比度矩阵不受影响；
  装配点为 scrollback 新块出生毫秒 → 不透明度，消费面在 `scrollback.model`
  `BlockFade255` 与 `render` 行样式）。 }
function TuiMotionFade(AAgeMs: Integer): Single;

{ P2-169 新内容指示统一文案源：`▼N new（Ctrl+L 回底）`。N≤0 或闪灭相回 ''；
  `SessionViewUnseenText`（静态回底）与本单元锚行共用本函数，禁第二套文案。 }
function TuiUnseenText(AN: Integer; AFlashOn: Boolean): string;

{ 计数正文（`▼N new`，不含回底提示）：锚行与统一文案的构造原子；
  闪灭相由调用方判定。 }
function TuiNewCountText(AN: Integer; AFlashOn: Boolean): string;

{ P2-169 闪烁相：动画关或 ReducedMotion 时恒显；否则 2 次闪灭后静态。 }
function TuiUnseenBlinkOn(ASinceSec, ANowSec: Double;
  AAnimEnabled: Boolean): Boolean;

{ P2-169 帧门：未读锚是否仍在闪动窗口内（调用方另判 Unseen>0/非 follow）。 }
function TuiUnseenBlinkActive(AN: Integer; AFollow: Boolean;
  ASinceSec, ANowSec: Double; AAnimEnabled: Boolean): Boolean;

implementation

function SessionViewAnimFrame(ANowSec: Double): QWord;
begin
  Result := Trunc(ANowSec * kMotionFps);
end;

function SessionViewSpinnerChar(AFrame: QWord): string;
begin
  { 每字符 3 字节（kSpinnerFrames UTF-8），按字符取；薄转发零额外状态。
    RM 走 SpinnerFrameRM：ReducedMotion 时恒首帧静态字形（motion §24）。 }
  Result := System.Copy(kSpinnerFrames, SpinnerFrameRM(AFrame) * 3 + 1, 3);
end;

function SessionViewBreathing(AFrame: QWord): Single;
begin
  { T13 ReducedMotion 短路：中性半亮静态值，不推进帧（spinner 经 SpinnerFrameRM
    同口径静态；偏好来源见 ROADMAP P2-170）。 }
  if ReducedMotionEnabled then
    Exit(0.5);
  Result := BreathingT(AFrame);
end;

function SessionViewShimmer(AFrame: QWord): Single;
begin
  { T13 ReducedMotion 短路：无扫描带静态值，不推进帧。 }
  if ReducedMotionEnabled then
    Exit(0.0);
  Result := ShimmerScan(AFrame);
end;

function SessionViewAnimGate(AAnimEnabled, AScrollDrag,
  ATurnActive: Boolean): Boolean;
begin
  Result := MotionAllowed and AAnimEnabled and (not AScrollDrag) and ATurnActive;
end;

procedure SessionViewMarkDirty(ABuf: TBuffer; var ASet: TTuiDirtySet; AY: Integer);
begin
  TuiMarkDirtyFull(ABuf, ASet, AY);
end;

procedure SessionViewShimmerBand(AShimmer: Single; ATextLen: Integer;
  out ABandPos, AEnd: Integer);
begin
  ABandPos := Trunc(AShimmer * ATextLen);
  AEnd := ABandPos + 5;
  if AEnd > ATextLen then
    AEnd := ATextLen;
end;

function SessionViewStatusCursorOn(const AText: string; AAvail: Integer): Boolean;
begin
  Result := SessionViewStatusCursorOnLen(System.Length(AText), AAvail);
end;

function SessionViewStatusCursorOnLen(ATextLen, AAvail: Integer): Boolean;
begin
  Result := ATextLen + 1 < AAvail;
end;

function TuiMotionFade(AAgeMs: Integer): Single;
begin
  { 纯转发 motion 单源；Integer 入口保留给既有调用面（块毫秒为 Int64）。 }
  Result := MotionFade(AAgeMs);
end;

function TuiNewCountText(AN: Integer; AFlashOn: Boolean): string;
begin
  if (AN <= 0) or (not AFlashOn) then
    Exit('');
  Result := '▼' + IntToStr(AN) + ' new';
end;

function TuiUnseenText(AN: Integer; AFlashOn: Boolean): string;
begin
  Result := TuiNewCountText(AN, AFlashOn);
  if Result <> '' then
    Result := Result + '（Ctrl+L 回底）';
end;

function TuiUnseenBlinkOn(ASinceSec, ANowSec: Double;
  AAnimEnabled: Boolean): Boolean;
begin
  Result := True;
  if (not AAnimEnabled) or (not MotionAllowed) then
    Exit;
  Result := MotionBlinkOn(ASinceSec, ANowSec);
end;

function TuiUnseenBlinkActive(AN: Integer; AFollow: Boolean;
  ASinceSec, ANowSec: Double; AAnimEnabled: Boolean): Boolean;
begin
  Result := AAnimEnabled and MotionAllowed and (AN > 0) and (not AFollow) and
    (ASinceSec >= 0) and
    ((ANowSec - ASinceSec) * 1000.0 + 1e-6 < kUnseenBlinkMs);
end;

end.
