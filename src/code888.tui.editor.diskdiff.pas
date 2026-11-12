unit code888.tui.editor.diskdiff;

{**
 * editor/diskdiff — 磁盘版本 vs 缓冲区的统一 diff 生成（T7.4 L3）。
 *
 * 复用 core `nextpas.core.diff`（Myers + unified 编码），只做「方向与文件头」
 * 的组装：`--- a/<base>` / `+++ b/<base>` + `EmitUnified` hunks。输出可直接
 * 喂给既有 T7.1 审阅控制器（fenced diff → 逐 hunk 应用 = 按 hunk 采用磁盘）。
 * 纯函数、零 IO、零 git；磁盘读取与解码在 loop/runtimeport。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  { 命令面板入口（session.commands 与 loop 分派共用单源）。 }
  kEditorCmdDiskDiff = '/editor.diffDisk';

{ 生成 buffer → disk 的单文件统一补丁；两版一致返回 ''（调用方据此提示
  「无差异」）。APath 只取 basename 进文件头（审阅控制器只展示路径）。
  AContext < 0 用 core 默认 3 行上下文。 }
function EditorDiskDiffPatch(const APath, ABufferText, ADiskText: string;
  AContext: Integer): string;

{ 把补丁包进 ```diff fenced 块：T7.1 审阅控制器的 `EditorAiExtractPatch`
  只认围栏块（agent 回复同形），不认裸 diff。 }
function EditorDiskDiffFenced(const APatch: string): string;

implementation

uses
  nextpas.core.path,
  nextpas.core.diff;

function EditorDiskDiffPatch(const APath, ABufferText, ADiskText: string;
  AContext: Integer): string;
var
  LOld, LNew: TStringArray;
  LHunks, LBase: string;
begin
  Result := '';
  LOld := DiffSplitLines(ABufferText);
  LNew := DiffSplitLines(ADiskText);
  LHunks := EmitUnified(LOld, LNew, AContext);
  if LHunks = '' then
    Exit;
  LBase := PathBase(APath);
  if LBase = '' then
    LBase := 'buffer';
  Result := '--- a/' + LBase + #10 + '+++ b/' + LBase + #10 + LHunks;
end;

function EditorDiskDiffFenced(const APatch: string): string;
begin
  if APatch = '' then
    Exit('');
  Result := '```diff' + #10 + APatch + '```' + #10;
end;

end.
