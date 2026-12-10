unit code888.tools.patch;

{**
 * tools/patch — 补丁工具（ApplyPatch，Wave 1 刀 4）
 * unified diff 解析 + 应用 + 空跑校验；GPT 系走 patch 路径。
 * 诚实边界：精确匹配无 fuzz（错位即失败，不猜）；不支持重命名/
 * 二进制；每文件 IsPathSafe 门控；dry_run 只验不写。
 * 纯核（Parse/ApplyToLines）无 IO 可直测；Invoke 只做 FS 装配。
 * 对照 opencode apply_patch（`usePatch` 分流）。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

const
  TOOL_APPLYPATCH = 'ApplyPatch';

  kPatchMaxFiles = 32;
  kPatchMaxBytes = 1048576;
  kPatchMaxFileBytes = 524288;

type
  TPatchHunk = record
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Lines: TStringArray; { 含 ' '/'-'/'+' 前缀的原始行 }
  end;
  TPatchHunkArray = array of TPatchHunk;

  TPatchFile = record
    OldPath: string; { /dev/null = 新建 }
    NewPath: string; { /dev/null = 删除 }
    IsCreate: Boolean;
    IsDelete: Boolean;
    Hunks: TPatchHunkArray;
  end;
  TPatchFileArray = array of TPatchFile;

{ M-P2L1 变更集条目：单文件 patch 片段 + 逐文件批核位。
  Path=目标相对路径（delete 取 OldPath）；PatchText=该文件 unified patch
  片段（---/+++ 头 + hunks，可回喂 ParseUnifiedPatch；a//b/ 前缀不保留，
  解析器双向兼容）；Approved=该文件已批（整批/逐文件两级批核见下）。 }
type
  TChangeEntry = record
    Path: string;
    PatchText: string;
    IsCreate: Boolean;
    IsDelete: Boolean;
    Approved: Boolean;
  end;
  TChangeSet = array of TChangeEntry;

{ M-P2L1 变更集对象（纯函数，不碰 FS/执行路径，ToolApplyPatch 零改动）：
  Build 复用 ParseUnifiedPatch 单源拆条（非法 patch 即 False + AErr，
  不产半集）；ApproveAll/ApproveOne 不可变返回新数组（原值不动；
  未知 Path 一律不批，fail-closed）；PendingCount 未批计数
  （空集=0，前端据此灰显/判定可落盘）。 }
function ChangeSetBuild(const APatchText: string; out ASet: TChangeSet;
  out AErr: string): Boolean;
function ChangeSetApproveAll(const ASet: TChangeSet): TChangeSet;
function ChangeSetApproveOne(const ASet: TChangeSet;
  const APath: string): TChangeSet;
function ChangeSetPendingCount(const ASet: TChangeSet): Integer;
{ P2-2 门控落盘（空集/未全批 fail-closed，全批重入 ToolApplyPatch 单源）。 }
function ApplyApprovedChangeSet(const ACtx: TExecCtx; const ASet: TChangeSet;
  ADryRun: Boolean; out AResult: TToolResult): Boolean;

{ 窄主路（P1-B2：文件域取 LogicalRoot；const 引用零拷贝）。旧重载仅 deprecated 转发。 }
function ToolApplyPatch(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
function ToolApplyPatch(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolApplyPatch(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';

{ K2.1: 旧名保留一行转发（语义见 shared.jsonscalar） }
function GetStrField(const AInput: TJsonValue; const AName: string): string;

{ T8 单源：a//b/ 前缀剥离 + 空设备判定（含 Windows NUL，大小写不敏感）。 }
function StripAB(const APath: string): string;
function IsDevNull(const APath: string): Boolean;

{ 纯核：解析 unified diff（---/+++/@@；a//b/ 前缀剥离；\ No newline 容忍跳过） }
function ParseUnifiedPatch(const APatch: string; out AFiles: TPatchFileArray;
  out AErr: string): Boolean;
{ 实际执行目标：复用解析器，delete取旧路径，其余取新路径；精确去重保序。
  零IO/授权/锁；失败无部分集。根路径身份由调用方统一。 }
function PatchTargetPaths(const APatchText: string; out APaths: TStringArray;
  out AErr: string): Boolean;
{ 纯核：把单文件补丁应用到行数组（AEndsNL=原文尾换行）；无 fuzz 精确匹配 }
function ApplyPatchToLines(const AOrig: TStringArray; AOrigEndsNL: Boolean;
  const AFile: TPatchFile; out ANew: TStringArray; out ANewEndsNL: Boolean;
  out AErr: string): Boolean;
{ P2-115 应用前缀单源（`hunk <i>` 四腿共四处手写，改前缀须四改；
  此处叶常量唯一文本环 + 纯函数，四腿同词消费，门测同词钉住）。
  非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses。 }
function PatchHunkPrefixText(const AHunk: Integer): string;
{ P2-118 解析文面单源（ParseUnifiedPatch 九腿共九处手写，改词须九改；
  此处叶常量唯一文本环 + 纯函数，九腿同词消费，门测同词钉住）。
  非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses。 }
function PatchTooManyFilesText(const AMax: Integer): string;
function PatchTooLargeText(const AMax: Integer): string;
function PatchNoHeaderPairText: string;
function PatchBothDevNullText: string;
function PatchHunkNoFileText: string;
function PatchBadHunkHeaderText(const ALine: string): string;
function PatchBadHunkBodyText(const ALine: string): string;
function PatchUnexpectedLineText(const ALine: string): string;
function PatchNoFilesText: string;
{ P2-121 装配目标后缀单源（ToolApplyPatch 读/删/写失败三对共六处手写，
  改词须六改；此处叶常量唯一文本环 + 纯函数，六腿同词消费，门测同词钉住）。 }
function PatchReadFailedText(const ATarget: string): string;
function PatchDeleteFailedText(const ATarget: string): string;
function PatchWriteFailedText(const ATarget: string): string;
{ P2-122 装配剩余单源（ToolApplyPatch 空串/无目标/越根/已存/缺失/超大/
  二进制拒/兜底八腿共八处手写，改词须八改；
  此处叶常量唯一文本环 + 纯函数，八腿同词消费，门测同词钉住）。
  非 inline 带数形经实现区既有 text.conv 边，接口段不新增 uses。 }
function PatchEmptyStringText: string;
function PatchNoTargetPathText(const AIndex: Integer): string;
function PatchOutsideRootText(const ATarget: string): string;
function PatchCreateExistsText(const ATarget: string): string;
function PatchTargetNotFoundText(const ATarget: string): string;
function PatchTargetTooLargeText(const ATarget: string): string;
function PatchBinaryRefusedText(const ATarget: string): string;
function PatchApplyFailedText(const AMsg: string): string;
{ P2-123 应用后缀单源（ApplyPatchToLines 越界/空体/上下文/删除四腿后缀
  共四处手写 + ToolApplyPatch 目标错组合一腿，改词须五改；
  此处叶常量唯一文本环 + 纯函数，五腿同词消费，门测同词钉住）。
  非 inline 带数形经实现区既有 text.conv 边，接口段不新增 uses。 }
function PatchStartsOutsideText(const AHunk: Integer): string;
function PatchEmptyBodyLineText(const AHunk: Integer): string;
function PatchContextMismatchText(const AHunk, ACursor: Integer): string;
function PatchRemovalMismatchText(const AHunk, ACursor: Integer): string;
function PatchTargetErrText(const ATarget, AErr: string): string;
{ 文本 <-> 行数组（含尾换行标记 + 原换行种类；T4 换行保留：
  SplitPatchText 记 AEOL（crlf/lf/cr/none，按首次命中；混合换行文件按首签归一写回，
  属已知诚实边界）；JoinPatchLines 按 AEOL 写回；
  旧双参重载保留一轮 deprecated 转发，走 LF 语义）。 }
procedure SplitPatchText(const AText: string; out ALines: TStringArray;
  out AEndsNL: Boolean); overload;
procedure SplitPatchText(const AText: string; out ALines: TStringArray;
  out AEndsNL: Boolean; out AEOL: string); overload;
function JoinPatchLines(const ALines: TStringArray; AEndsNL: Boolean): string; overload;
function JoinPatchLines(const ALines: TStringArray; AEndsNL: Boolean;
  const AEOL: string): string; overload;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json.builder,
  nextpas.core.path,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  code888.shared.jsonscalar,
  code888.tools.errors,
  code888.tools.fs,
  code888.tools.filechanges,
  code888.tools.truncate;

const
  { P2-115 应用前缀叶常量唯一文本环（`hunk ` + `<i>` 形四腿；
    ApplyPatchToLines 四腿同词消费，门测同词钉住）。 }
  kPatchHunkPrefix = 'hunk ';

  { P2-118 解析叶常量唯一文本环（ParseUnifiedPatch 九腿：文件帽/字节帽
    双带数形 + 无头对/双空/裸 hunk 三裸形 + 坏头/坏体/野行三带行形 +
    空集裸形；九腿同词消费，门测同词钉住）。 }
  kPatchTooManyFilesPrefix = 'too many files in patch (max ';
  kPatchTooLargePrefix = 'patch too large (max ';
  kPatchSizeSuffix = ')';
  kPatchBytesSuffix = ' bytes)';
  kPatchNoHeaderPairText = '+++ without --- header';
  kPatchBothDevNullText = 'both sides /dev/null';
  kPatchHunkNoFileText = 'hunk without file header';
  kPatchBadHunkHeaderPrefix = 'bad hunk header: ';
  kPatchBadHunkBodyPrefix = 'bad hunk body line: ';
  kPatchUnexpectedLinePrefix = 'unexpected line outside hunk: ';
  kPatchNoFilesText = 'patch contains no files';

  { P2-121 装配目标后缀叶常量唯一文本环（读/删/写失败三对；
    ToolApplyPatch 六腿同词消费，门测同词钉住）。 }
  kPatchReadFailedPrefix = 'read failed: ';
  kPatchDeleteFailedPrefix = 'delete failed: ';
  kPatchWriteFailedPrefix = 'write failed: ';

  { P2-122 装配剩余叶常量唯一文本环（空串裸形 + 无目标双带数形 +
    越根/已存/缺失/超大/二进制拒五带标形 + 兜底带信形；
    ToolApplyPatch 八腿同词消费，门测同词钉住）。 }
  kPatchEmptyStringText = 'patch must be a non-empty string';
  kPatchNoTargetPathPrefix = 'file ';
  kPatchNoTargetPathSuffix = ' has no target path';
  kPatchOutsideRootPrefix = 'path outside logical root: ';
  kPatchCreateExistsPrefix = 'create target already exists: ';
  kPatchTargetNotFoundPrefix = 'target not found: ';
  kPatchTargetTooLargePrefix = 'target too large: ';
  kPatchBinaryRefusedPrefix = 'binary file refused: ';
  kPatchApplyFailedPrefix = 'apply failed: ';

  { P2-123 应用后缀叶常量唯一文本环（越界/空体/上下文/删除四后缀 +
    目标错组合分隔；ApplyPatchToLines 四腿 + ToolApplyPatch 一腿同词消费，
    门测同词钉住）。 }
  kPatchStartsOutsideSuffix = ' starts outside file';
  kPatchEmptyBodySuffix = ' has empty body line';
  kPatchContextMismatchPrefix = ' context mismatch at line ';
  kPatchRemovalMismatchPrefix = ' removal mismatch at line ';
  kPatchTargetErrSep = ': ';

{ P2-115 应用前缀纯函数（叶常量唯一文本环） }
function PatchHunkPrefixText(const AHunk: Integer): string;
begin
  Result := kPatchHunkPrefix + IntToStr(AHunk);
end;

{ P2-118 解析文面纯函数（叶常量唯一文本环） }
function PatchTooManyFilesText(const AMax: Integer): string;
begin
  Result := kPatchTooManyFilesPrefix + IntToStr(AMax) + kPatchSizeSuffix;
end;

function PatchTooLargeText(const AMax: Integer): string;
begin
  Result := kPatchTooLargePrefix + IntToStr(AMax) + kPatchBytesSuffix;
end;

function PatchNoHeaderPairText: string;
begin
  Result := kPatchNoHeaderPairText;
end;

function PatchBothDevNullText: string;
begin
  Result := kPatchBothDevNullText;
end;

function PatchHunkNoFileText: string;
begin
  Result := kPatchHunkNoFileText;
end;

function PatchBadHunkHeaderText(const ALine: string): string;
begin
  Result := kPatchBadHunkHeaderPrefix + ALine;
end;

function PatchBadHunkBodyText(const ALine: string): string;
begin
  Result := kPatchBadHunkBodyPrefix + ALine;
end;

function PatchUnexpectedLineText(const ALine: string): string;
begin
  Result := kPatchUnexpectedLinePrefix + ALine;
end;

function PatchNoFilesText: string;
begin
  Result := kPatchNoFilesText;
end;

{ P2-121 装配目标后缀纯函数（叶常量唯一文本环） }
function PatchReadFailedText(const ATarget: string): string;
begin
  Result := kPatchReadFailedPrefix + ATarget;
end;

function PatchDeleteFailedText(const ATarget: string): string;
begin
  Result := kPatchDeleteFailedPrefix + ATarget;
end;

function PatchWriteFailedText(const ATarget: string): string;
begin
  Result := kPatchWriteFailedPrefix + ATarget;
end;

{ P2-122 装配剩余纯函数（叶常量唯一文本环） }
function PatchEmptyStringText: string;
begin
  Result := kPatchEmptyStringText;
end;

function PatchNoTargetPathText(const AIndex: Integer): string;
begin
  Result := kPatchNoTargetPathPrefix + IntToStr(AIndex) + kPatchNoTargetPathSuffix;
end;

function PatchOutsideRootText(const ATarget: string): string;
begin
  Result := kPatchOutsideRootPrefix + ATarget;
end;

function PatchCreateExistsText(const ATarget: string): string;
begin
  Result := kPatchCreateExistsPrefix + ATarget;
end;

function PatchTargetNotFoundText(const ATarget: string): string;
begin
  Result := kPatchTargetNotFoundPrefix + ATarget;
end;

function PatchTargetTooLargeText(const ATarget: string): string;
begin
  Result := kPatchTargetTooLargePrefix + ATarget;
end;

function PatchBinaryRefusedText(const ATarget: string): string;
begin
  Result := kPatchBinaryRefusedPrefix + ATarget;
end;

function PatchApplyFailedText(const AMsg: string): string;
begin
  Result := kPatchApplyFailedPrefix + AMsg;
end;

{ P2-123 应用后缀纯函数（叶常量唯一文本环） }
function PatchStartsOutsideText(const AHunk: Integer): string;
begin
  Result := PatchHunkPrefixText(AHunk) + kPatchStartsOutsideSuffix;
end;

function PatchEmptyBodyLineText(const AHunk: Integer): string;
begin
  Result := PatchHunkPrefixText(AHunk) + kPatchEmptyBodySuffix;
end;

function PatchContextMismatchText(const AHunk, ACursor: Integer): string;
begin
  Result := PatchHunkPrefixText(AHunk) + kPatchContextMismatchPrefix + IntToStr(ACursor);
end;

function PatchRemovalMismatchText(const AHunk, ACursor: Integer): string;
begin
  Result := PatchHunkPrefixText(AHunk) + kPatchRemovalMismatchPrefix + IntToStr(ACursor);
end;

function PatchTargetErrText(const ATarget, AErr: string): string;
begin
  Result := ATarget + kPatchTargetErrSep + AErr;
end;

function StripAB(const APath: string): string;
begin  { iface declared above (T8) }
  if (Copy(APath, 1, 2) = 'a/') or (Copy(APath, 1, 2) = 'b/') then
    Result := Copy(APath, 3, MaxInt)
  else
    Result := APath;
end;

function IsDevNull(const APath: string): Boolean;
begin
  { T8 单源（含 Windows NUL 空设备；大小写不敏感，fail-closed 保持）。
    D2-T5：委托 tools.base 单源实现。 }
  Result := IsDevNullName(APath);
end;

{ @@ -a[,b] +c[,d] @@ 解析；缺省 count=1；非法 False }
function ParseHunkHeader(const ALine: string; out AOldStart, AOldCount,
  ANewStart, ANewCount: Integer): Boolean;
var
  S, A, B: string;
  I: Integer;
  V: Int64;
begin
  Result := False;
  S := Trim(ALine);
  if (Copy(S, 1, 3) <> '@@ ') then
    Exit;
  Delete(S, 1, 3);
  I := Pos(' @@', S);
  if I <= 0 then
    Exit;
  S := Trim(Copy(S, 1, I - 1));
  I := Pos(' ', S);
  if I <= 0 then
    Exit;
  A := Copy(S, 1, I - 1);
  B := Trim(Copy(S, I + 1, MaxInt));
  if (A = '') or (B = '') or (A[1] <> '-') or (B[1] <> '+') then
    Exit;
  Delete(A, 1, 1);
  Delete(B, 1, 1);
  I := Pos(',', A);
  if I > 0 then
  begin
    if not TryStrToInt64(Copy(A, 1, I - 1), V) then
      Exit;
    AOldStart := V;
    if not TryStrToInt64(Copy(A, I + 1, MaxInt), V) then
      Exit;
    AOldCount := V;
  end
  else
  begin
    if not TryStrToInt64(A, V) then
      Exit;
    AOldStart := V;
    AOldCount := 1;
  end;
  I := Pos(',', B);
  if I > 0 then
  begin
    if not TryStrToInt64(Copy(B, 1, I - 1), V) then
      Exit;
    ANewStart := V;
    if not TryStrToInt64(Copy(B, I + 1, MaxInt), V) then
      Exit;
    ANewCount := V;
  end
  else
  begin
    if not TryStrToInt64(B, V) then
      Exit;
    ANewStart := V;
    ANewCount := 1;
  end;
  if (AOldStart < 0) or (AOldCount < 0) or (ANewStart < 0) or (ANewCount < 0) then
    Exit;
  { 0 起始仅与 0 计数配对（新建 -0,0 / 删空 +0,0 的标准写法） }
  if (AOldStart = 0) <> (AOldCount = 0) then
    Exit;
  if (ANewStart = 0) <> (ANewCount = 0) then
    Exit;
  Result := True;
end;

procedure SplitPatchText(const AText: string; out ALines: TStringArray;
  out AEndsNL: Boolean);
var
  LEOL: string;
begin
  SplitPatchText(AText, ALines, AEndsNL, LEOL);
end;

procedure SplitPatchText(const AText: string; out ALines: TStringArray;
  out AEndsNL: Boolean; out AEOL: string);
var
  S: string;
  I, Start, N, Idx: Integer;
begin
  ALines := nil;
  AEndsNL := False;
  AEOL := DetectLineEnding(AText);
  if AText = '' then
    Exit;
  S := AText;
  AEndsNL := (S[Length(S)] = #10);
  if AEndsNL then
    SetLength(S, Length(S) - 1);
  if (S <> '') and (S[Length(S)] = #13) then
    SetLength(S, Length(S) - 1);
  { 单次预分配线性：先数行再填，无逐行 +1 增长 }
  N := 0;
  for I := 1 to Length(S) do
    if S[I] = #10 then
      Inc(N);
  SetLength(ALines, N + 1);
  Idx := 0;
  Start := 1;
  for I := 1 to Length(S) + 1 do
    if (I > Length(S)) or (S[I] = #10) then
    begin
      ALines[Idx] := Copy(S, Start, I - Start);
      if (ALines[Idx] <> '') and (ALines[Idx][Length(ALines[Idx])] = #13) then
        SetLength(ALines[Idx], Length(ALines[Idx]) - 1);
      Inc(Idx);
      Start := I + 1;
    end;
end;

function JoinPatchLines(const ALines: TStringArray; AEndsNL: Boolean): string;
begin
  Result := JoinPatchLines(ALines, AEndsNL, 'lf');
end;

function JoinPatchLines(const ALines: TStringArray; AEndsNL: Boolean;
  const AEOL: string): string;
var
  B: IStringBuilder;
  I: Integer;
  Sep, Tail: string;
begin
  if Length(ALines) = 0 then
    Exit('');
  { T4 换行保留：分隔符与尾换行按原文 AEOL 写回；Builder 流式装配 8192 预分配。 }
  if AEOL = 'crlf' then
  begin
    Sep := #13#10;
    Tail := #13#10;
  end
  else if AEOL = 'cr' then
  begin
    Sep := #13;
    Tail := #13;
  end
  else
  begin
    Sep := #10;
    Tail := #10;
  end;
  B := MakeStringBuilder(8192);
  for I := 0 to High(ALines) do
  begin
    if I > 0 then
      B.AppendStr(Sep);
    B.AppendStr(ALines[I]);
  end;
  if AEndsNL then
    B.AppendStr(Tail);
  Result := B.ToString;
end;

function ParseUnifiedPatch(const APatch: string; out AFiles: TPatchFileArray;
  out AErr: string): Boolean;
var
  Lines: TStringArray;
  EndsNL: Boolean;
  I: Integer;
  Cur: TPatchFile;
  HaveFile: Boolean;
  H: TPatchHunk;
  Line: string;

  procedure FlushFile;
  begin
    if not HaveFile then
      Exit;
    if Length(AFiles) >= kPatchMaxFiles then
    begin
      AErr := PatchTooManyFilesText(kPatchMaxFiles);
      HaveFile := False;
      Exit;
    end;
    SetLength(AFiles, Length(AFiles) + 1);
    AFiles[High(AFiles)] := Cur;
    HaveFile := False;
  end;

  procedure FlushHunk(var AHunk: TPatchHunk; var AHas: Boolean);
  begin
    if not AHas then
      Exit;
    SetLength(Cur.Hunks, Length(Cur.Hunks) + 1);
    Cur.Hunks[High(Cur.Hunks)] := AHunk;
    AHas := False;
  end;

var
  HasHunk: Boolean;
begin
  Result := False;
  AFiles := nil;
  AErr := '';
  if Length(APatch) > kPatchMaxBytes then
  begin
    AErr := PatchTooLargeText(kPatchMaxBytes);
    Exit;
  end;
  SplitPatchText(APatch, Lines, EndsNL);
  HaveFile := False;
  HasHunk := False;
  H := Default(TPatchHunk);
  for I := 0 to High(Lines) do
  begin
    Line := Lines[I];
    if Copy(Line, 1, 4) = '--- ' then
    begin
      FlushHunk(H, HasHunk);
      FlushFile;
      if AErr <> '' then
        Exit;
      Cur.OldPath := StripAB(Trim(Copy(Line, 5, MaxInt)));
      Cur.NewPath := '';
      Cur.IsCreate := False;
      Cur.IsDelete := False;
      Cur.Hunks := nil;
      HaveFile := True;
    end
    else if Copy(Line, 1, 4) = '+++ ' then
    begin
      if not HaveFile then
      begin
        AErr := PatchNoHeaderPairText;
        Exit;
      end;
      Cur.NewPath := StripAB(Trim(Copy(Line, 5, MaxInt)));
      Cur.IsCreate := IsDevNull(Cur.OldPath);
      Cur.IsDelete := IsDevNull(Cur.NewPath);
      if Cur.IsCreate and Cur.IsDelete then
      begin
        AErr := PatchBothDevNullText;
        Exit;
      end;
    end
    else if Copy(Line, 1, 3) = '@@ ' then
    begin
      if not HaveFile then
      begin
        AErr := PatchHunkNoFileText;
        Exit;
      end;
      FlushHunk(H, HasHunk);
      H := Default(TPatchHunk);
      if not ParseHunkHeader(Line, H.OldStart, H.OldCount,
        H.NewStart, H.NewCount) then
      begin
        AErr := PatchBadHunkHeaderText(Line);
        Exit;
      end;
      H.Lines := nil;
      HasHunk := True;
    end
    else if (Line <> '') and (Line[1] = '\') then
      Continue { '\ No newline at end of file' 容忍跳过 }
    else if HasHunk then
    begin
      if (Line = '') or not (Line[1] in [' ', '-', '+']) then
      begin
        AErr := PatchBadHunkBodyText(Line);
        Exit;
      end;
      SetLength(H.Lines, Length(H.Lines) + 1);
      H.Lines[High(H.Lines)] := Line;
    end
    else if Trim(Line) <> '' then
    begin
      AErr := PatchUnexpectedLineText(Line);
      Exit;
    end;
  end;
  FlushHunk(H, HasHunk);
  FlushFile;
  if AErr <> '' then
    Exit;
  if Length(AFiles) = 0 then
  begin
    AErr := PatchNoFilesText;
    Exit;
  end;
  Result := True;
end;

function TryPatchTargetPath(const AFile: TPatchFile; AIndex: Integer;
  out APath, AErr: string): Boolean;
begin
  if AFile.IsDelete then
    APath := AFile.OldPath
  else
    APath := AFile.NewPath;
  AErr := '';
  Result := (APath <> '') and not IsDevNull(APath);
  if not Result then
    AErr := PatchNoTargetPathText(AIndex);
end;

function PatchTargetPaths(const APatchText: string; out APaths: TStringArray;
  out AErr: string): Boolean;
var
  Files: TPatchFileArray;
  Target: string;
  I, J, N: Integer;
begin
  Result := False;
  APaths := nil;
  if not ParseUnifiedPatch(APatchText, Files, AErr) then
    Exit;
  SetLength(APaths, Length(Files));
  N := 0;
  for I := 0 to High(Files) do
  begin
    if not TryPatchTargetPath(Files[I], I, Target, AErr) then
    begin
      APaths := nil;
      Exit;
    end;
    J := 0;
    while (J < N) and (APaths[J] <> Target) do
      Inc(J);
    if J = N then
    begin
      APaths[N] := Target;
      Inc(N);
    end;
  end;
  SetLength(APaths, N);
  Result := True;
end;

function ApplyPatchToLines(const AOrig: TStringArray; AOrigEndsNL: Boolean;
  const AFile: TPatchFile; out ANew: TStringArray; out ANewEndsNL: Boolean;
  out AErr: string): Boolean;
var
  HI, LI, AI, Cursor, Start, NNew, Est: Integer;
  H: TPatchHunk;
  Body: string;

  procedure Emit(const S: string);
  begin
    { 指数增长兜底；预估命中时零增长 }
    if NNew >= Length(ANew) then
    begin
      if Length(ANew) = 0 then
        SetLength(ANew, 256)
      else
        SetLength(ANew, Length(ANew) * 2);
    end;
    ANew[NNew] := S;
    Inc(NNew);
  end;

begin
  Result := False;
  ANew := nil;
  ANewEndsNL := AOrigEndsNL;
  AErr := '';
  NNew := 0;
  { 单次预分配上限：原文行 + 新增行，Emit 命中则全程零增长 }
  Est := Length(AOrig);
  for HI := 0 to High(AFile.Hunks) do
    for AI := 0 to High(AFile.Hunks[HI].Lines) do
      if (AFile.Hunks[HI].Lines[AI] <> '') and
        (AFile.Hunks[HI].Lines[AI][1] = '+') then
        Inc(Est);
  if Est > 0 then
    SetLength(ANew, Est);
  Cursor := 1; { 1-based 下一待复制原文行 }
  for HI := 0 to High(AFile.Hunks) do
  begin
    H := AFile.Hunks[HI];
    Start := H.OldStart;
    if Start < 1 then
      Start := 1; { -0,0 新建头：空原文从首行起 }
    if (Start < Cursor) or (Start - 1 > Length(AOrig)) then
    begin
      AErr := PatchStartsOutsideText(HI);
      SetLength(ANew, NNew);
      Exit;
    end;
    while Cursor < Start do
    begin
      Emit(AOrig[Cursor - 1]);
      Inc(Cursor);
    end;
    for LI := 0 to High(H.Lines) do
    begin
      if H.Lines[LI] = '' then
      begin
        AErr := PatchEmptyBodyLineText(HI);
        SetLength(ANew, NNew);
        Exit;
      end;
      Body := Copy(H.Lines[LI], 2, MaxInt);
      case H.Lines[LI][1] of
        ' ':
          begin
            if (Cursor > Length(AOrig)) or (AOrig[Cursor - 1] <> Body) then
            begin
              AErr := PatchContextMismatchText(HI, Cursor);
              SetLength(ANew, NNew);
              Exit;
            end;
            Emit(Body);
            Inc(Cursor);
          end;
        '-':
          begin
            if (Cursor > Length(AOrig)) or (AOrig[Cursor - 1] <> Body) then
            begin
              AErr := PatchRemovalMismatchText(HI, Cursor);
              SetLength(ANew, NNew);
              Exit;
            end;
            Inc(Cursor);
          end;
        '+':
          Emit(Body);
      end;
    end;
  end;
  while Cursor <= Length(AOrig) do
  begin
    Emit(AOrig[Cursor - 1]);
    Inc(Cursor);
  end;
  SetLength(ANew, NNew);
  Result := True;
end;

function GetStrField(const AInput: TJsonValue; const AName: string): string;
begin
  { K2.1: 单源委托（旧名保留转发一版本；缺字段/非串 → ''） }
  Result := JsonScalarStr(AInput, AName, '');
end;

{ 单文件 patch 片段序列化（Build 单源；与 ParseUnifiedPatch 双向兼容：
  头行无 a//b/ 前缀，StripAB 原样保留；hunk 头恒带计数，解析器兼容）。 }
function SerializeChangeFile(const AFile: TPatchFile; out AText: string): Boolean;
var
  B: IStringBuilder;
  HI, LI: Integer;
begin
  Result := False;
  AText := '';
  if AFile.IsCreate then
    B := MakeStringBuilder(256)
  else
    B := MakeStringBuilder(1024);
  if AFile.IsCreate then
    B.AppendStr('--- /dev/null'#10)
  else
    B.AppendStr('--- ' + AFile.OldPath + #10);
  if AFile.IsDelete then
    B.AppendStr('+++ /dev/null'#10)
  else
    B.AppendStr('+++ ' + AFile.NewPath + #10);
  for HI := 0 to High(AFile.Hunks) do
  begin
    B.AppendStr('@@ -' + IntToStr(AFile.Hunks[HI].OldStart) + ',' +
      IntToStr(AFile.Hunks[HI].OldCount) + ' +' +
      IntToStr(AFile.Hunks[HI].NewStart) + ',' +
      IntToStr(AFile.Hunks[HI].NewCount) + ' @@'#10);
    for LI := 0 to High(AFile.Hunks[HI].Lines) do
      B.AppendStr(AFile.Hunks[HI].Lines[LI] + #10);
  end;
  AText := B.ToString;
  Result := True;
end;

function ChangeSetBuild(const APatchText: string; out ASet: TChangeSet;
  out AErr: string): Boolean;
var
  Files: TPatchFileArray;
  I: Integer;
begin
  Result := False;
  ASet := nil;
  if not ParseUnifiedPatch(APatchText, Files, AErr) then
    Exit;
  SetLength(ASet, Length(Files));
  for I := 0 to High(Files) do
  begin
    if not TryPatchTargetPath(Files[I], I, ASet[I].Path, AErr) then
    begin
      ASet := nil;
      Exit;
    end;
    ASet[I].IsCreate := Files[I].IsCreate;
    ASet[I].IsDelete := Files[I].IsDelete;
    ASet[I].Approved := False;
    SerializeChangeFile(Files[I], ASet[I].PatchText);
  end;
  Result := True;
end;

function ChangeSetApproveAll(const ASet: TChangeSet): TChangeSet;
var
  I: Integer;
begin
  Result := Copy(ASet, 0, Length(ASet));
  for I := 0 to High(Result) do
    Result[I].Approved := True;
end;

function ChangeSetApproveOne(const ASet: TChangeSet;
  const APath: string): TChangeSet;
var
  I: Integer;
begin
  Result := Copy(ASet, 0, Length(ASet));
  for I := 0 to High(Result) do
    if Result[I].Path = APath then
      Result[I].Approved := True;
end;

function ChangeSetPendingCount(const ASet: TChangeSet): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(ASet) do
    if not ASet[I].Approved then
      Inc(Result);
end;

{ P2-2 变更集落盘执行（门控重入，无第二套 IO/解析：对照 opencode 许可判定
  前置于执行器之外，借；拒把批核位塞进 ToolApplyPatch 主路——现货行为不动）。
  空集/任一条未批即 fail-closed（False + 具名 error，文件零触碰）；
  全批即把各条目 PatchText 拼成一份多文件 patch 重入 ToolApplyPatch
  （解析 + 应用单源不变，32 文件/1MB 帽与现货同口径）；
  ADryRun 透传 dry_run（True=只验不写，供前端预览确认）。 }
function ApplyApprovedChangeSet(const ACtx: TExecCtx; const ASet: TChangeSet;
  ADryRun: Boolean; out AResult: TToolResult): Boolean;
var
  I: Integer;
  Combined: string;
  B: IJsonBuilder;
  Doc: IJsonDocument;
begin
  Result := False;
  AResult := Default(TToolResult);
  if Length(ASet) = 0 then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'changeset is empty: nothing approved to apply');
    Exit;
  end;
  if ChangeSetPendingCount(ASet) > 0 then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'changeset not fully approved: ' +
      IntToStr(ChangeSetPendingCount(ASet)) + ' file(s) pending');
    Exit;
  end;
  Combined := '';
  for I := 0 to High(ASet) do
    Combined := Combined + ASet[I].PatchText;
  B := JsonBuilder(Length(Combined) + 64);
  B.BeginObject;
  B.Key('patch');
  B.Str(Combined);
  if ADryRun then
  begin
    B.Key('dry_run');
    B.Bool(True);
  end;
  B.EndObject;
  if not TryJsonParse(B.ToString, Doc) or not Assigned(Doc) then
  begin
    AResult := MakeToolResultError('', esExecuting,
      'changeset recombine failed');
    Exit;
  end;
  Result := ToolApplyPatch(ACtx, Doc.Root, AResult);
end;

function ToolApplyPatch(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;

var
  PatchText: string;
  DryRun: Boolean;
  V: TJsonValue;
  Files: TPatchFileArray;
  AppliedList: TStringArray;
  Err, Target, Full, Content, NewContent: string;
  OrigLines, NewLines: TStringArray;
  OrigEnds, NewEnds: Boolean;
  OrigEOL: string;
  FI: Integer;
  B: IJsonBuilder;
  Change: TFileChange;
  Changes: TFileChanges;

  function Fail(const AMsg: string): Boolean;
  begin
    AResult := MakeErrResultCtx(TOOL_APPLYPATCH, ACtx.LogicalRoot, AInput, AMsg);
    PublishFileChanges(Changes, AResult);
    Result := False;
  end;

begin
  AResult := Default(TToolResult);
  Changes := Default(TFileChanges);
  if not AInput.IsObject then
    Exit(Fail(ToolInputMustBeObjectText));
  PatchText := GetStrField(AInput, 'patch');
  if PatchText = '' then
    Exit(Fail(PatchEmptyStringText));
  V := AInput.ObjectGet('dry_run');
  DryRun := (V.IsValid) and (V.Kind = jnkBool) and V.AsBool;
  if ACtx.LogicalRoot = '' then
    Exit(Fail(ToolEmptyLogicalRootText));
  if not ParseUnifiedPatch(PatchText, Files, Err) then
    Exit(Fail(Err));
  AppliedList := nil;
  try
    for FI := 0 to High(Files) do
    begin
      if not TryPatchTargetPath(Files[FI], FI, Target, Err) then
        Exit(Fail(Err));
      if not IsPathSafe(ACtx.LogicalRoot, Target) then
        Exit(Fail(PatchOutsideRootText(Target)));
      Full := PathNormalize(PathJoinN([ACtx.LogicalRoot, Target]));
      Content := '';
      OrigEOL := 'lf';
      if Files[FI].IsCreate then
      begin
        if FileExists(Full) then
          Exit(Fail(PatchCreateExistsText(Target)));
        OrigLines := nil;
        OrigEnds := True;
      end
      else
      begin
        if not FileExists(Full) then
          Exit(Fail(PatchTargetNotFoundText(Target)));
        if FileSize(Full) > kPatchMaxFileBytes then
          Exit(Fail(PatchTargetTooLargeText(Target)));
        if not DryRun then
          Change := CaptureBeforeWrite(Full, Target);
        try
          Content := ReadFileText(Full);
        except
          on E: ECore do
            Exit(Fail(PatchReadFailedText(Target)));
          on E: ENextPasError do
            Exit(Fail(PatchReadFailedText(Target)));
        end;
        if Pos(#0, Content) > 0 then
          Exit(Fail(PatchBinaryRefusedText(Target)));
        SplitPatchText(Content, OrigLines, OrigEnds, OrigEOL);
      end;
      if not ApplyPatchToLines(OrigLines, OrigEnds, Files[FI],
        NewLines, NewEnds, Err) then
        Exit(Fail(PatchTargetErrText(Target, Err)));
      if Files[FI].IsDelete then
      begin
        if not DryRun then
          try
            DeleteFile(Full);
          except
            on E: ECore do
              Exit(Fail(PatchDeleteFailedText(Target)));
            on E: ENextPasError do
              Exit(Fail(PatchDeleteFailedText(Target)));
          end;
      end
      else if not DryRun then
      begin
        NewContent := JoinPatchLines(NewLines, NewEnds, OrigEOL);
        try
          MkdirAll(PathDir(Full), PermDirDefault);
          { T8：覆盖保留原 mode（同 fs.WriteFile；新建走默认）。 }
          if Exists(Full) then
            try
              WriteFileText(Full, NewContent, Stat(Full).Permission);
            except
              on E: ECore do
                WriteFileText(Full, NewContent, PermDefault);
              on E: ENextPasError do
                WriteFileText(Full, NewContent, PermDefault);
            end
          else
            WriteFileText(Full, NewContent, PermDefault);
        except
          on E: ECore do
            Exit(Fail(PatchWriteFailedText(Target)));
          on E: ENextPasError do
            Exit(Fail(PatchWriteFailedText(Target)));
        end;
      end;
      if not DryRun then
      begin
        if Files[FI].IsCreate then
          Change := AppliedTextChange(Target, fcaCreate, '', NewContent)
        else if Files[FI].IsDelete then
        begin
          Change.Action := fcaDelete;
          CompleteFileWrite(Change, '');
        end
        else
          CompleteFileWrite(Change, NewContent);
        AppendAppliedChange(Changes, Change);
      end;
      SetLength(AppliedList, Length(AppliedList) + 1);
      AppliedList[High(AppliedList)] := Target;
    end;
  except
    on E: Exception do
      Exit(Fail(PatchApplyFailedText(E.Message)));
  end;
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('dry_run');
  B.Bool(DryRun);
  B.Key('applied');
  B.BeginArray;
  for FI := 0 to High(AppliedList) do
    B.Str(AppliedList[FI]);
  B.EndArray;
  B.EndObject;
  AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
  PublishFileChanges(Changes, AResult);
  Result := True;
end;

function ToolApplyPatch(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolApplyPatch(LExec, AInput, AResult);
end;

end.
