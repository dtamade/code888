unit code888.tui.cliptext;

{**
 * t13q — 系统剪贴板**文本**读取（Linux/Wayland 外部工具回退链）。

 * 补上的一条真缺口：读入侧此前**只有图片**（`code888.tui.clipimage`），
 * 文本粘贴在 Ctrl+V 上不可能——用户在浏览器里复制一段文字、想在输入框里
 * Ctrl+V，改前的键路决策是 `peoPasteImage`（纯图片），键被它吃掉、去读图片、
 * 静默返回空。
 *
 * **为什么走外部命令而不是 OSC 52 读**（三仓对照，AGENTS.md §0.3 强制）：
 * OSC 52 的**读**（`ESC ]52;c;?` 问询）在 codex / opencode / grok-build 里
 * **全部零命中**——它是终端→应用的异步回送，没有请求-响应语义、需终端显式
 * 授权、绝大多数终端默认禁用。所以读文本只有外部命令 / 框架 API 一条路。
 *
 * **只读 CLIPBOARD、绝不回退 PRIMARY**（锚 grok-build 用户指南的明文规定）：
 * XWayland 下 arboard 之类会误读 Wayland PRIMARY，把「选中的文字」当成
 * 「剪贴板内容」贴进来。
 *
 * 链序与 `code888.tui.clipimage` 同形：Wayland → X11 → macOS；每条都带
 * deadline（`RunTimeout`）——子进程读的是外部工具，没有 deadline 会在
 * 工具挂起时把 UI 线程一起冻住。
 *
 * 测试注入：GClipboardTextReader（nil = 生产链，门测零子进程）+
 * GClipboardProdDisabled（有桌面会话且剪贴板恰含文本的机器上，生产链
 * 真实成功会让「nil 落穿静默」用例不确定——门测置位保证确定性）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

type
  TClipboardTextReadFn = function: string;

var
  { 门测注入点；nil = 生产回退链 }
  GClipboardTextReader: TClipboardTextReadFn;
  { 门测隔离开关：True = 生产链禁用（理由同 clipimage 的同名开关） }
  GClipboardProdDisabled: Boolean;

{ 读系统剪贴板文本；无文本 / 工具不可用 / 读失败 / 超 deadline → 空串
  （不抛不重试，与 clipimage 同一失败契约） }
function ReadClipboardText: string;

{ T4 ClipRunChain：剪贴板传输链公共单步（见 docs/tui/view-ruling.md 剪贴板单出口节）。
  单后端一次尝试：RunTimeout（deadline 走 code888.version 单源
  CODE888_TUI_CLIP_READ_MS）→ 成功取 StdOut；工具缺失/管道故障/超 deadline/
  空输出 → 空串（调用方继续下一后端，不抛不重试）。
  去向：keep（传输链）；cliptext 文本链与 clipimage 位图链复用同一函数
  （Wayland→X11→macOS 同形；位图链沿用既有四腿，T4 不补腿不改语义）。
  上限：本函数不截断；粘贴体积上限走 version 单源（文本
  CODE888_TUI_CLIP_PASTE_MAX_BYTES 由 session.paste.PasteExternalText 拒绝式
  执行；位图 CODE888_TUI_IMAGE_MAX_FILE_BYTES 由粘贴编排面执行）。
  PRIMARY：本链只取 CLIPBOARD 选区，绝不回退 PRIMARY；支持与否待 T6 书面裁决。
  REMOVAL_IN：无（keep 冻结）。 }
function ClipRunChain(const ABin: string; const AArgs: array of string): string;

implementation

uses
  nextpas.core.exception,
  nextpas.core.process,
  nextpas.core.time,
  code888.version;

{ 外部工具原始 stdout → 文本。**剥掉单个尾随换行**：pbpaste / wl-paste / xclip
  都可能补一个换行，直接粘进 composer 会让用户莫名其妙多按一次退格。粘贴内容
  自身以换行结尾的情况不受影响（只剥一个，且只在末尾）。 }
function StripTrailingNewline(const S: string): string;
begin
  Result := S;
  if (System.Length(Result) > 0) and (Result[System.Length(Result)] = #10) then
    Delete(Result, System.Length(Result), 1);
  if (System.Length(Result) > 0) and (Result[System.Length(Result)] = #13) then
    Delete(Result, System.Length(Result), 1);
end;

function ClipRunChain(const ABin: string; const AArgs: array of string): string;
var
  Outp: TProcessOutput;
begin
  Result := '';
  try
    Outp := RunTimeout(ABin, AArgs,
      TDuration.FromMilliseconds(CODE888_TUI_CLIP_READ_MS));
    if ProcessSucceeded(Outp) then
      Result := Outp.StdOut;   { 剥换行在 ReadClipboardText 出口统一做 }
  except
    on E: ECore do
      Result := '';   { 工具不存在/管道故障 → 试下一链 }
    on E: ENextPasError do
      Result := '';
  end;
end;

function ChainRead: string;
begin
  Result := '';
  { Wayland：wl-paste 按类型取（与 clipimage 同一形状，共用 ClipRunChain） }
  Result := ClipRunChain('wl-paste', ['-t', 'text/plain']);
  if Result <> '' then
    Exit;
  { X11：xclip 输出到 stdout。只取 clipboard 选区，不碰 primary
    （PRIMARY 支持与否待 T6 书面裁决，见 docs/tui/view-ruling.md）。 }
  Result := ClipRunChain('xclip',
    ['-selection', 'clipboard', '-t', 'text/plain', '-o']);
  if Result <> '' then
    Exit;
  { macOS：-Prefer txt 对齐框架 API 的「要纯文本」语义（锚 grok-build
    xai-grok-shared/src/clipboard.rs:902-911）。写出侧 core Detect 已含
    pbcopy，读入侧补上同一条腿才对称。 }
  Result := ClipRunChain('pbpaste', ['-Prefer', 'txt']);
end;

function ReadClipboardText: string;
begin
  if GClipboardTextReader <> nil then
    Result := GClipboardTextReader()
  else if GClipboardProdDisabled then
    Result := ''
  else
    Result := ChainRead;
  { 剥换行放在**出口**而不是生产链内部：注入点必须与生产路径**同语义**，
    否则门测复现不出线上行为（第一版把剥换行放在 ChainRead 里、注入点直接
    返回原串，门测立刻抓到差异——尾随换行会留在 composer 里，用户得多按一
    次退格）。「注入点是测试专用后门、语义可以不同」是个很有诱惑力的想法，
    代价是门测从此只能验证自己写的那套。 }
  Result := StripTrailingNewline(Result);
end;

end.
