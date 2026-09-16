unit code888.tui.session.view;

{**
 * 浮层几何 + 显示宽截断单源（session 渲染剥离）。
 * 宽钳制 Min(ScrollW,AMaxW[,AMinW]) + X 居中；CenterBox = Y 居中，
 * BottomBox = Y 底锚 Bottom-H-1；均钳制不越上缘。
 * 截断复用 core 原语；窄路零拷贝直返，宽路一次截断一次拷贝。
 *
 * t17b hub 解耦转接面：session 不再直调 motion/syntax/dirty/img/
 * clipimage/link/app.view/input/review 叶单元实现，一律经本面薄转发
 * （const/out 零拷贝透传，无状态、无资源持有、无异常逃逸）。
 * 对照 grok-build 薄 hub + facet 编排取窄口转发，拒其大而全 Store。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  code888.protocol,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.keybinds,
  code888.tui.review,
  code888.tui.img,
  code888.tui.app.view;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function ClipToWidth(const S: string; AWidth: Integer): string;
function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;

{ t17b：motion 窄口（session 动画帧/ spinner /呼吸/shimmer 唯一入口）。 }
function SessionViewAnimFrame(ANowSec: Double): QWord;
function SessionViewSpinnerChar(AFrame: QWord): string;
function SessionViewBreathing(AFrame: QWord): Single;
function SessionViewShimmer(AFrame: QWord): Single;

{ t17b：dirty 窄口（直写 cell 后的行标记唯一入口）。 }
procedure SessionViewMarkDirty(ABuf: TBuffer; AY: Integer);

{ t17b：link 窄口（零拷贝扫描封装；out 入口恒 nil，直设 64，无复用）。 }
function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;

{ t17b：img/clipimage 窄口（粘贴路径形状/占位符/mime/上限/剪贴板读图）。 }
function SessionViewLooksLikeImagePath(const APaste: string;
  out APath: string): Boolean;
function SessionViewExtractPlaceholders(const AText: string): TTuiImageRefs;
function SessionViewImagePlaceholder(const APath: string;
  ANumber: Integer): string;
function SessionViewImageMimeOfBytes(const AData: TBytes): string;
function SessionViewMaxImageBytes: Integer;
function SessionViewReadClipboardImage: TBytes;

{ t17b：view-mode 窄口（session 不直命名 smFollow/smFixed 枚举值）。 }
function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
procedure SessionViewSetFollow(var AView: TTuiViewState);
procedure SessionViewSetFixed(var AView: TTuiViewState);

{ t17b：key 映射窄口（session 不直命名 TTuiInputMap 类型）。 }
function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;

{ t17b：review 窄口（复核状态机/补丁/渲染/预览唯一入口）。 }
procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
procedure SessionViewReviewClose(var S: TReviewState);
function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
function SessionViewReviewReversePatch(const S: TReviewState): string;
function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;

implementation

uses
  nextpas.core.text.width,
  code888.tui.input,
  code888.tui.motion,
  code888.tui.dirty,
  code888.tui.link,
  code888.tui.clipimage;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
begin
  ABoxW := ALayout.Scrollback.Width;
  if ABoxW > AMaxW then
    ABoxW := AMaxW;
  if ABoxW < AMinW then
    ABoxW := AMinW;
  AX := ALayout.Scrollback.X + (ALayout.Scrollback.Width - ABoxW) div 2;
  if AX < ALayout.Scrollback.X then
    AX := ALayout.Scrollback.X;
end;

function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Y +
    (ALayout.Scrollback.Height - ABoxH) div 2;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Bottom - ABoxH - 1;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function ClipToWidth(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
    Result := TruncateToWidth(S, AWidth)
  else
    Result := S;
end;

function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
  begin
    { 省略号占一列：先收一列再补 '…'，保证结果显示宽 ≤ AWidth }
    if AWidth <= 1 then
      Exit('…');
    Result := TruncateToWidth(S, AWidth - 1) + '…';
  end
  else
    Result := S;
end;

function SessionViewAnimFrame(ANowSec: Double): QWord;
begin
  Result := Trunc(ANowSec * kMotionFps);
end;

function SessionViewSpinnerChar(AFrame: QWord): string;
begin
  { 每字符 3 字节（kSpinnerFrames UTF-8），按字符取；薄转发零额外状态。 }
  Result := System.Copy(kSpinnerFrames, SpinnerFrame(AFrame) * 3 + 1, 3);
end;

function SessionViewBreathing(AFrame: QWord): Single;
begin
  Result := BreathingT(AFrame);
end;

function SessionViewShimmer(AFrame: QWord): Single;
begin
  Result := ShimmerScan(AFrame);
end;

procedure SessionViewMarkDirty(ABuf: TBuffer; AY: Integer);
begin
  TuiMarkDirty(ABuf, AY);
end;

function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;
begin
  SetLength(AOverlay, 64);
  Result := TuiScanLinksHover(ABuf, ATheme, ARoot, AHome,
    AHoverRow, AHoverCol, AOverlay);
  SetLength(AOverlay, Result);
end;

function SessionViewLooksLikeImagePath(const APaste: string;
  out APath: string): Boolean;
begin
  Result := TuiLooksLikeImagePath(APaste, APath);
end;

function SessionViewExtractPlaceholders(const AText: string): TTuiImageRefs;
begin
  Result := TuiExtractImagePlaceholders(AText);
end;

function SessionViewImagePlaceholder(const APath: string;
  ANumber: Integer): string;
begin
  Result := TuiImagePlaceholder(APath, ANumber);
end;

function SessionViewImageMimeOfBytes(const AData: TBytes): string;
begin
  Result := TuiImageMimeOfBytes(AData);
end;

function SessionViewMaxImageBytes: Integer;
begin
  Result := kTuiImageMaxFileBytes;
end;

function SessionViewReadClipboardImage: TBytes;
begin
  Result := ReadClipboardImageBytes;
end;

function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
begin
  Result := AView.Mode = smFollow;
end;

procedure SessionViewSetFollow(var AView: TTuiViewState);
begin
  AView.Mode := smFollow;
end;

procedure SessionViewSetFixed(var AView: TTuiViewState);
begin
  AView.Mode := smFixed;
end;

function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;
var
  LMap: TTuiInputMap;
begin
  LMap := TuiMapKeyBinds(AKey, AViewH, ABinds);
  AAction := LMap.Action;
  AArg := LMap.Arg;
  AArgStr := LMap.ArgStr;
  Result := LMap.Handled;
end;

procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
begin
  ReviewOpen(S, AHunks, ADefaultAccept);
end;

procedure SessionViewReviewClose(var S: TReviewState);
begin
  ReviewClose(S);
end;

function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
begin
  Result := ReviewKey(S, AKey);
end;

function SessionViewReviewReversePatch(const S: TReviewState): string;
begin
  Result := ReviewReversePatch(S);
end;

function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
begin
  Result := ReviewRenderRows(S);
end;

function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreview(AMsgs, AMaxLines);
end;

end.
