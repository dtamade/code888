unit code888.tui.clipimage;

{**
 * 刀 58 — 系统剪贴板位图读取（Linux 外部工具回退链）。
 *
 * 终端不经 bracketed paste 传递位图；读系统剪贴板 = 产出外部工具
 * （锚 codex clipboard_paste.rs paste_image_as_png——剪贴板无图 → 空失败，
 * 不抛不重试）。链序 wl-paste（Wayland）→ xclip（X11），png 先于 jpeg。
 * 字节保真：core process StdOut 为 raw Move 聚合（process.pipe AppendPipeChunk）。
 * 测试注入：GClipboardImageReader（nil = 生产链，门测零子进程）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

type
  TClipboardImageReadFn = function: TBytes;

var
  { 门测注入点；nil = 生产回退链 }
  GClipboardImageReader: TClipboardImageReadFn;
  { 门测隔离开关：True = 生产链禁用。有桌面会话（DISPLAY=:0）且剪贴板
    恰含图片的机器上，wl-paste/xclip 真实成功会让"nil 落穿静默"用例
    不确定——门测置位保证确定性，生产路径不受影响 }
  GClipboardProdDisabled: Boolean;

{ 读系统剪贴板图片字节；无图 / 工具不可用 / 读失败 → 空数组（不抛） }
function ReadClipboardImageBytes: TBytes;

{ T4 去向注记（见 docs/tui/view-ruling.md 剪贴板单出口节）：传输链 keep；
  单步复用 code888.tui.cliptext.ClipRunChain（超时走 version 单源
  CODE888_TUI_CLIP_READ_MS，失败空串继续下一后端，不抛不重试）。
  本链沿用既有四腿（Wayland png/jpeg → X11 png/jpeg），T4 不补 macOS 腿、
  不改语义；只取 CLIPBOARD 选区，PRIMARY 支持与否待 T6 书面裁决。
  REMOVAL_IN：无（keep 冻结）。 }

implementation

uses
  code888.tui.cliptext;

{ AnsiString → 原始字节（StdOut 为 raw Move 聚合，逐字节拷回） }
function StrToBytes(const S: string): TBytes;
var
  LLen: Integer;
begin
  LLen := System.Length(S);
  Result := nil;
  SetLength(Result, LLen);
  if LLen > 0 then
    System.Move(S[1], Result[0], LLen);
end;

function TryCapture(const ABin: string; const AArgs: array of string): TBytes;
begin
  { T4：单步委托 ClipRunChain 公共（超时/失败契约见 cliptext；空串→空数组
    继续下一后端，不抛不重试，零语义变更）。 }
  Result := StrToBytes(ClipRunChain(ABin, AArgs));
end;

function ChainRead: TBytes;
begin
  Result := nil;
  { Wayland：wl-paste 按类型取 }
  Result := TryCapture('wl-paste', ['-t', 'image/png']);
  if System.Length(Result) > 0 then
    Exit;
  Result := TryCapture('wl-paste', ['-t', 'image/jpeg']);
  if System.Length(Result) > 0 then
    Exit;
  { X11：xclip 输出到 stdout。只取 clipboard 选区，不碰 primary
    （PRIMARY 支持与否待 T6 书面裁决，见 docs/tui/view-ruling.md）。 }
  Result := TryCapture('xclip',
    ['-selection', 'clipboard', '-t', 'image/png', '-o']);
  if System.Length(Result) > 0 then
    Exit;
  Result := TryCapture('xclip',
    ['-selection', 'clipboard', '-t', 'image/jpeg', '-o']);
end;

function ReadClipboardImageBytes: TBytes;
begin
  if GClipboardImageReader <> nil then
    Result := GClipboardImageReader()
  else if GClipboardProdDisabled then
    SetLength(Result, 0)
  else
    Result := ChainRead;
end;

end.
