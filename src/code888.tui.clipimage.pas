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

{ 读系统剪贴板图片字节；无图 / 工具不可用 / 读失败 → 空数组（不抛） }
function ReadClipboardImageBytes: TBytes;

implementation

uses
  nextpas.core.exception,
  nextpas.core.process;

{ AnsiString → 原始字节（StdOut 为 raw Move 聚合，逐字节拷回） }
function StrToBytes(const S: string): TBytes;
var
  LLen: Integer;
begin
  LLen := System.Length(S);
  SetLength(Result, LLen);
  if LLen > 0 then
    System.Move(S[1], Result[0], LLen);
end;

function TryCapture(const ABin: string; const AArgs: array of string): TBytes;
var
  Outp: TProcessOutput;
begin
  SetLength(Result, 0);
  try
    Outp := Run(ABin, AArgs);
    if ProcessSucceeded(Outp) then
      Result := StrToBytes(Outp.StdOut);
  except
    on E: ECore do
      SetLength(Result, 0);   { 工具不存在/管道故障 → 尝试下一链 }
  end;
end;

function ChainRead: TBytes;
begin
  SetLength(Result, 0);
  { Wayland：wl-paste 按类型取 }
  Result := TryCapture('wl-paste', ['-t', 'image/png']);
  if System.Length(Result) > 0 then
    Exit;
  Result := TryCapture('wl-paste', ['-t', 'image/jpeg']);
  if System.Length(Result) > 0 then
    Exit;
  { X11：xclip 输出到 stdout }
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
  else
    Result := ChainRead;
end;

end.
