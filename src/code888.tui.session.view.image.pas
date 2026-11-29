{ 刀 8（S45j）—— 图片占位符与链接扫描纯面（刀 56/57/58 的判据侧）。

  持有什么：**什么都不持**。路径判定、mime 猜测、占位符编号、链接扫描全靠
    形参与返回值；剪贴板位图的**读取**经窄口（外部工具回退链在别处）。
  不持什么：临时文件落盘与编辑器写入（属 `session.paste` 编排面）、
    OSC8 链接的合成（属 core 的 link 面）。

  纯度：占位符判据（LooksLikeImagePath / MaxImageBytes / NextPlaceholderNo /
    ImagePlaceholder / ImageMimeOfBytes / ImageExtOfMime）单源在本单元；
    落盘副作用在编排面。
}
unit code888.tui.session.view.image;

interface

uses
  code888.tui.clipimage,
  code888.tui.img,
  code888.tui.link,
  code888.tui.theme,
  nextpas.core.base,
  nextpas.core.tui.buffer;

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

function SessionViewImageExtOfMime(const AMime: string): string;

function SessionViewMaxImageBytes: Integer;

function SessionViewReadClipboardImage: TBytes;

function SessionViewNextPlaceholderNo(const AText: string): Integer;

implementation

function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;
var
  LCap: Integer;
begin
  { 审查批次1 medium（2026-11-28）：**容量必须按行数给，不能固定 64**。
    `TuiScanLinks` 的契约是「调用方保证容量 ≥ 行数 × 2」，而旧实现固定
    SetLength(AOverlay, 64)（只够 32 行）⇒ 高终端（如 50 行需 100 span）或
    每行多链接时，第 65 个以后**静默丢弃**（写入处只有
    `if Result < Length(ALinks)` 而没有 else/计数）：core 仍给这些 cell 加
    链接样式，但 PointerCtl/FLinkSpans 与 TLoopLinkOverlay 拿不到 span ⇒
    「看起来是链接但悬停/点击/OSC8 全失效」，且无任何告警。
    现按 buffer 面积高 × 2 预分配（下限保留 64）。 }
  LCap := ABuf.Area.Height * 2;
  if LCap < 64 then
    LCap := 64;
  SetLength(AOverlay, LCap);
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

function SessionViewImageExtOfMime(const AMime: string): string;
begin
  if AMime = 'image/jpeg' then
    Result := '.jpg'
  else if AMime = 'image/gif' then
    Result := '.gif'
  else if AMime = 'image/webp' then
    Result := '.webp'
  else
    Result := '.png';
end;

function SessionViewMaxImageBytes: Integer;
begin
  Result := kTuiImageMaxFileBytes;
end;

function SessionViewReadClipboardImage: TBytes;
begin
  Result := ReadClipboardImageBytes;
end;

function SessionViewNextPlaceholderNo(const AText: string): Integer;
begin
  Result := System.Length(SessionViewExtractPlaceholders(AText)) + 1;
end;

end.
