unit code888.tui.editor.diskdiff;

{**
 * editor/diskdiff — 磁盘版本 vs 缓冲区的统一 diff 生成（T7.4 L3）。
 *
 * 复用 core `nextpas.core.diff`（Myers + unified 编码），只做「方向与文件头」
 * 的组装：`--- a/<base>` / `+++ b/<base>` + `EmitUnified` hunks。输出可直接
 * 喂给既有 T7.1 审阅控制器（fenced diff → 逐 hunk 应用 = 按 hunk 采用磁盘）。
 * 纯函数、零 IO、零 git；磁盘读取与解码在 loop/runtimeport。
 *
 * L3b 安全合并：用 base→buffer 的本地改动区间判定 incoming hunk 是否冲突——
 * 无重叠的 hunk 自动选中（y 即采用），重叠的留空给用户逐段裁决。不做
 * diff3 文本拼接：保守地「能自动才自动」，绝不静默覆盖本地编辑。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  { 默认上下文行数（git 标准 3）。接口文档承诺「AContext < 0 用它」。 }
  kEditorDiskDiffDefaultContext = 3;
  { 命令面板入口（session.commands 与 loop 分派共用单源）。 }
  kEditorCmdDiskDiff = '/editor.diffDisk';
  { T7.4 L3b：安全合并（无重叠自动采用磁盘，冲突留给用户）。 }
  kEditorCmdMergeDisk = '/editor.mergeDisk';

type
  { 1-based 行区间；Count=0 表示「边界」（删除点）。
    用于把 base→buffer 的本地改动映射到当前缓冲区行号。 }
  TEditorLineRange = record
    Start: Integer;
    Count: Integer;
  end;
  TEditorLineRangeArray = array of TEditorLineRange;

{ 生成 buffer → disk 的单文件统一补丁；两版一致返回 ''（调用方据此提示
  「无差异」）。APath 只取 basename 进文件头（审阅控制器只展示路径）。
  AContext < 0 用 core 默认 3 行上下文。 }
function EditorDiskDiffPatch(const APath, ABufferText, ADiskText: string;
  AContext: Integer): string;

{ base→current 的本地改动区间（Myers 编辑脚本 → 新侧 1-based 行/边界）。
  安全合并判据：incoming hunk 的缓冲区旧区间若与任一本地改动相交，则视为
  冲突（保守：宁可让用户手动看，不静默覆盖本地编辑）。 }
function EditorLocalChangeRanges(const ABaseText, ACurrentText: string):
  TEditorLineRangeArray;

{ incoming hunk 的旧区间 [AOldStart, AOldStart+AOldCount) 是否与本地改动
  相交；AOldCount=0（纯插入）按插入点前后各 1 行保守判。 }
function EditorRangesTouch(const ARanges: TEditorLineRangeArray;
  AOldStart, AOldCount: Integer): Boolean;

{ 把补丁包进 ```diff fenced 块：T7.1 审阅控制器的 `EditorAiExtractPatch`
  只认围栏块（agent 回复同形），不认裸 diff。 }
function EditorDiskDiffFenced(const APatch: string): string;

implementation

uses
  nextpas.core.path,
  nextpas.core.diff,
  nextpas.core.diff.base;

function EditorDiskDiffPatch(const APath, ABufferText, ADiskText: string;
  AContext: Integer): string;
var
  LOld, LNew: TStringArray;
  LHunks, LBase: string;
begin
  Result := '';
  { 审查（2026-11-30，editor 批次4 medium）：**负值必须先落成默认 3**。
    接口注释承诺「AContext < 0 用 core 默认 3 行上下文」，但旧实现原样透传，
    而 core 只把负数钳成 **0**（nextpas.core.diff.unified.pas:137-138）⇒ 调用方
    按文档传 -1 拿到的是 **0 上下文**补丁；再叠加 core 对空旧侧强制
    `OldStart := 0`（同文件 :128-129），文件中间的纯插入被写成
    `@@ -0,0 +N,M @@`，而应用侧（tools.patch `ApplyPatchToLines`）把 0 钳成 1
    ⇒ **中段插入被应用成「插到文件最前」**，与面板显示的行号完全不符（静默
    错位，保存即落盘）。 }
  if AContext < 0 then
    AContext := kEditorDiskDiffDefaultContext;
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

function EditorLocalChangeRanges(const ABaseText, ACurrentText: string):
  TEditorLineRangeArray;
var
  LOld, LNew: TStringArray;
  LEdits: TDiffEditArray;
  LNewPos, LI, LN: Integer;

  { 同一新侧位置的「删除边界 + 插入」是 Myers 对「修改一行」的拆分；
    合并成一个区间（有插入取插入数，否则保留边界）。 }
  procedure AddRange(AStart, ACount: Integer);
  begin
    if (LN > 0) and (Result[LN - 1].Start = AStart) then
    begin
      if ACount > 0 then
        Result[LN - 1].Count := ACount;
      Exit;
    end;
    if System.Length(Result) <= LN then
      System.SetLength(Result, LN + 4);
    Result[LN].Start := AStart;
    Result[LN].Count := ACount;
    Inc(LN);
  end;

begin
  Result := nil;
  LOld := DiffSplitLines(ABaseText);
  LNew := DiffSplitLines(ACurrentText);
  LEdits := DiffLines(LOld, LNew);
  LNewPos := 0;
  LN := 0;
  for LI := 0 to System.High(LEdits) do
    case LEdits[LI].Action of
      daEqual:
        Inc(LNewPos);
      daInsert:
        begin
          AddRange(LNewPos + 1, 1);
          Inc(LNewPos);
        end;
      daDelete:
        AddRange(LNewPos + 1, 0);
    end;
  System.SetLength(Result, LN);
end;

function EditorRangesTouch(const ARanges: TEditorLineRangeArray;
  AOldStart, AOldCount: Integer): Boolean;
var
  LFrom, LTo, LI: Integer;
begin
  LFrom := AOldStart;
  LTo := AOldStart + AOldCount;
  if AOldCount = 0 then
  begin
    { 纯插入：前后各 1 行都算敏感区（保守）。 }
    LFrom := AOldStart - 1;
    LTo := AOldStart + 1;
  end;
  if LFrom < 1 then
    LFrom := 1;
  for LI := 0 to System.High(ARanges) do
  begin
    if ARanges[LI].Count > 0 then
    begin
      if (ARanges[LI].Start < LTo) and
        (ARanges[LI].Start + ARanges[LI].Count > LFrom) then
        Exit(True);
    end
    else if (ARanges[LI].Start >= LFrom) and (ARanges[LI].Start <= LTo) then
      Exit(True);
  end;
  Result := False;
end;

function EditorDiskDiffFenced(const APatch: string): string;
begin
  if APatch = '' then
    Exit('');
  Result := '```diff' + #10 + APatch + '```' + #10;
end;

end.
