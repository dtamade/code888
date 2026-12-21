unit code888.tools.fs;

{**
 * tools.fs — 文件工具（读/写/编辑；PathWithinRoot 门控；检索 glob 经 core.fs.glob，禁第二套）。
 */}


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

function IsPathSafe(const ALogicalRoot, APath: string): Boolean;
{ R719 越根文案单源（本单元 `'path outside logical root: '+RelPath` 三处手写：
  read/list/write 三腿，改词须三改；此处叶常量唯一文本环 + 纯函数，
  三腿同词消费，门测同词钉住）。 }
const
  kFsOutsideRootPrefix = 'path outside logical root: ';
function FsOutsideRootText(const ARelPath: string): string;
{ R815 二进制拒收文面单源（本单元 `'binary file refused: '+RelPath` 两处手写：
  页路 + 全读路两腿，改词须两改；此处叶常量唯一文本环 + 纯函数，
  两腿同词消费，门测同词钉住）。 }
const
  kFsBinaryRefusedPrefix = 'binary file refused: ';
function FsBinaryRefusedText(const ARelPath: string): string;
{ R816 必填字段缺失文面单源（本单元 `'missing required field: '+Field` 三处手写：
  read path + write path + write content 三腿，改词须三改；此处叶常量唯一文本环 + 纯函数，
  三腿同词消费，门测同词钉住）。 }
const
  kFsMissingFieldPrefix = 'missing required field: ';
function FsMissingFieldText(const AField: string): string;
{ R186：写前空间门（纯函数）。AFreeBytes < 0 = 未知 → 放行；内容 +
  4KiB 元数据余量超过可用空间 → 返回具名拒绝串（含 need/available）。 }
const
  kFsWriteSpaceMargin = 4096;
function FsWriteSpaceRefusal(AWantBytes, AFreeBytes: Int64): string;
{ 有界文件头读（search 复用；超大文件只读前 AMaxBytes 字节） }
function ReadFileHead(const APath: string; AMaxBytes: SizeUInt): string;
{ 窄主路（P1-B2：文件域取 LogicalRoot；const 引用零拷贝）。旧 TToolContext 重载仅
  deprecated 转发一轮（经 ExecCtxFromToolCtx），下一轮删除。 }
function ToolReadFile(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolReadFile(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';
function ToolListDir(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolListDir(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';
function ToolWriteFile(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolWriteFile(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';

implementation

uses
  nextpas.core.exception,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.io.intf,
  nextpas.core.json.builder,
  nextpas.core.path,
  nextpas.core.time,
  code888.workspace.permission,
  code888.workspace.worktree.guard,
  code888.tools.errors,
  code888.tools.truncate,
  code888.tools.filechanges;

{ R138：文件类型 → 可读的名字（错误文案用）。

  core 没有现成的类型名函数，而报错必须让用户看懂是哪种文件
  （「named pipe (FIFO)」比「unknown」有用得多）。分支全部基于 core 的
  TFileType 枚举，不引第二套判定。 }
function FileTypeName(const AType: TFileType): string;
begin
  case AType of
    ftRegular: Result := 'regular file';
    ftDirectory: Result := 'directory';
    ftSymlink: Result := 'symbolic link';
    ftCharDevice: Result := 'character device';
    ftBlockDevice: Result := 'block device';
    ftFifo: Result := 'named pipe (FIFO)';
    ftSocket: Result := 'socket';
  else
    Result := 'unknown file type';
  end;
end;

{ R719 越根文案单源实现（与 kFsOutsideRootPrefix 同词；改词即三腿同红）。 }
function FsOutsideRootText(const ARelPath: string): string;
begin
  Result := kFsOutsideRootPrefix + ARelPath;
end;

{ R815 二进制拒收文面单源实现（与 kFsBinaryRefusedPrefix 同词；改词即两腿同红）。 }
function FsBinaryRefusedText(const ARelPath: string): string;
begin
  Result := kFsBinaryRefusedPrefix + ARelPath;
end;

{ R816 必填字段缺失文面单源实现（与 kFsMissingFieldPrefix 同词；改词即三腿同红）。 }
function FsMissingFieldText(const AField: string): string;
begin
  Result := kFsMissingFieldPrefix + AField;
end;

function FsWriteSpaceRefusal(AWantBytes, AFreeBytes: Int64): string;
begin
  Result := '';
  if AFreeBytes < 0 then
    Exit;
  if AWantBytes + kFsWriteSpaceMargin <= AFreeBytes then
    Exit;
  Result := 'insufficient disk space (need ' + IntToStr(AWantBytes) +
    ' bytes, available ' + IntToStr(AFreeBytes) + ' bytes)';
end;

{ R186：同目录唯一临时名（原子写的落点）。tick 防同进程复用，循环防残留。 }
function FsTempWritePath(const APath: string): string;
var
  N: Integer;
begin
  N := 0;
  repeat
    Inc(N);
    Result := APath + '.c888-tmp-' + IntToStr(GetTickCount64) + '-' +
      IntToStr(N);
  until not Exists(Result);
end;

function IsPathSafe(const ALogicalRoot, APath: string): Boolean;
var
  Root, P: string;
  RealRoot, RealP, DirPart: string;
  LProbe, LTail: string;
begin
  if (ALogicalRoot = '') or (APath = '') then Exit(False);
  { 词法拼写：与 CheckPath 同一原语（PathWithinRoot：Normalize+ToSlash 后
    精确/分隔符前缀，P2-2 单源；兄弟前缀与退化根 fail-closed）。 }
  if PathIsAbsolute(APath) then P := PathNormalize(APath)
  else P := PathNormalize(PathJoinN([ALogicalRoot, APath]));
  Root := PathNormalize(ALogicalRoot);
  if not PathWithinRoot(Root, P) then Exit(False);
  // canonical check via PathRealPath (fail-closed for symlink; IO 仅此分支)
  try
    RealRoot := PathNormalize(PathRealPath(ALogicalRoot));
    if RealRoot = '' then RealRoot := Root;
    if Exists(P) or IsSymlink(P) then
    begin
      RealP := PathNormalize(PathRealPath(P));
      if not PathWithinRoot(RealRoot, RealP) then Exit(False);
    end
    else
    begin
      { H2（2026-11-26 全仓审查）：**父目录不存在时也必须判 canonical**。
        旧实现在 Exists(DirPart)=False 时整段跳过 —— 只要先放一个
        `root/link -> /tmp/outside`（链接本身存在），再写 `root/link/a/b/x.txt`
        （a/b 不存在），词法前缀看似在根内，MkdirAll 却沿链接在根外建目录并
        落盘（实测写出根外）。修法：从 P 的目录开始向上找**最近的存在（或
        符号链接）祖先**，对祖先做 realpath，再把已积累的未存在尾段拼回去
        判 PathWithinRoot；尾段不含 `..`（词法检查已过）故拼接不逃逸。 }
      LProbe := PathDir(P);
      if LProbe = '' then
        LProbe := Root;
      LTail := '';
      while LProbe <> '' do
      begin
        if Exists(LProbe) or IsSymlink(LProbe) then
          Break;
        LTail := PathJoin2(PathBase(LProbe), LTail);
        LProbe := PathDir(LProbe);
      end;
      if LProbe <> '' then
        RealP := PathNormalize(PathJoinN([PathRealPath(LProbe), LTail,
          PathBase(P)]))
      else
        RealP := '';
      if RealP <> '' then
        if not PathWithinRoot(RealRoot, RealP) then
        begin
              Exit(False);
        end;
    end;
  except
    on E: ECore do
      ; // lexical fallback already passed; unresolvable stays lexical
    on E: ENextPasError do
      ; // 同上（新 core 异常根）
    on E: Exception do
      ; // 同上（异类 RTL 系亦回落词法，不杀调用方）
    on E: TObject do
      ; // 同上（foreign 全接，不杀调用方）
  end;
  Result := True;
end;

{ B12：读文件头（超大文件有界读；常驻内存 ≤ 输出帽量级） }
function ReadFileHead(const APath: string; AMaxBytes: SizeUInt): string;
var
  F: IFile;
  N: SizeUInt;
begin
  Result := '';
  if AMaxBytes = 0 then
    Exit;
  F := Open(APath, [fmRead]);
  if F = nil then
    Exit;
  SetLength(Result, AMaxBytes);
  N := F.Read(Result[1], AMaxBytes);
  SetLength(Result, N);
end;

{ B16：分页参数（缺失/null → 缺省；非整数直拒，交 S11 后再守一次直接 Invoke 路） }
function ReadPageParam(const AInput: TJsonValue; const AName: string;
  ADefault: Int64; out AValue: Int64; out AErr: string): Boolean;
var
  V: TJsonValue;
begin
  V := AInput.ObjectGet(AName);
  if (not V.IsValid) or (V.Kind = jnkNull) then
  begin
    AValue := ADefault;
    AErr := '';
    Exit(True);
  end;
  if V.Kind <> jnkInt then
  begin
    AErr := AName + ' must be an integer';
    Exit(False);
  end;
  AValue := V.AsInt;
  AErr := '';
  Result := True;
end;

{ B16：行分页流式读（offset 1 起；分块 64KB，常驻 ≤ chunk + 页帽；
  LF 分行、CR 保留拼回无损；无 LF 收尾非空算一行。跳过区/计数区不攒
  字节，超长行常驻有界。NUL 由调用方嗅 served 页。） }
function ReadFilePage(const APath: string; AOffset, ALimit: Int64;
  out ATotalLines: Int64; out AEOF, AByteCapped: Boolean;
  out AFirstLine, ALastLine: Int64): string;
const
  kChunk = 65536;
var
  F: IFile;
  Buf, Carry, Page, Piece: string;
  N: SizeUInt;
  P, Q: SizeUInt;
  LineNo, Collected, PageBytes, Budget, Need: Int64;
  PageFull, Stop, TailPending: Boolean;

  procedure CompleteLine(const ALine: string);
  var
    Take: Int64;
  begin
    if (LineNo < AOffset) or PageFull then
    begin
      Inc(LineNo);
      Exit;
    end;
    Need := Length(ALine);
    if Collected > 0 then
      Inc(Need);
    if PageBytes + Need > Budget then
    begin
      if Collected = 0 then
      begin
        Take := Budget - PageBytes;
        Page := Page + Copy(ALine, 1, Take);
        PageBytes := Budget;
        Inc(Collected);
        AFirstLine := LineNo;
        ALastLine := LineNo;
      end;
      AByteCapped := True;
      Stop := True;
      Inc(LineNo);
      Exit;
    end;
    if Collected > 0 then
      Page := Page + #10;
    Page := Page + ALine;
    PageBytes := PageBytes + Need;
    Inc(Collected);
    if Collected = 1 then
      AFirstLine := LineNo;
    ALastLine := LineNo;
    Inc(LineNo);
    if (ALimit <> -1) and (Collected >= ALimit) then
      PageFull := True;
  end;

begin
  Result := '';
  Page := '';
  Carry := '';
  LineNo := 1;
  Collected := 0;
  PageBytes := 0;
  Budget := Int64(MAX_TOOL_OUTPUT_BYTES) - 128;
  ATotalLines := -1;
  AEOF := False;
  AByteCapped := False;
  AFirstLine := 0;
  ALastLine := 0;
  PageFull := False;
  Stop := False;
  TailPending := False;
  F := Open(APath, [fmRead]);
  if F = nil then
  begin
    AEOF := True;
    ATotalLines := 0;
    Exit;
  end;
  SetLength(Buf, kChunk);
  repeat
    N := F.Read(Buf[1], kChunk);
    P := 1;
    while (P <= N) and (not Stop) do
    begin
      Q := P;
      while (Q <= N) and (Buf[Q] <> #10) do
        Inc(Q);
      if Q <= N then
      begin
        { 行闭合：跳过区/计数区只计行号，不攒字节 }
        if (LineNo < AOffset) or PageFull then
          CompleteLine('')
        else
        begin
          Piece := Copy(Buf, P, Q - P);
          Carry := Carry + Piece;
          CompleteLine(Carry);
        end;
        Carry := '';
        TailPending := False;
        P := Q + 1;
      end
      else
      begin
        Piece := Copy(Buf, P, N - P + 1);
        if Piece <> '' then
          TailPending := True;
        if (LineNo < AOffset) or PageFull then
        begin
          { 行跨块但无需内容：丢弃 }
        end
        else if (Collected = 0) and (Length(Carry) + Length(Piece) >= Budget) then
        begin
          { 首行即超页帽：截断服务一行并封口（B12 头部截断同义） }
          Carry := Copy(Carry + Piece, 1, Budget);
          CompleteLine(Carry);
          Carry := '';
          TailPending := False;
        end
        else
          Carry := Carry + Piece;
        P := N + 1;
      end;
    end;
    if Stop then
      Break;
    if N < kChunk then
    begin
      AEOF := True;
      Break;
    end;
  until False;
  if AEOF and (not Stop) then
  begin
    if Carry <> '' then
    begin
      if (LineNo < AOffset) or PageFull then
        Inc(LineNo)
      else
        CompleteLine(Carry);
      Carry := '';
      TailPending := False;
    end
    else if TailPending then
    begin
      { 跳过区/计数区丢弃的无 LF 尾行：存在但未计数 }
      Inc(LineNo);
      TailPending := False;
    end;
    ATotalLines := LineNo - 1;
  end;
  Result := Page;
end;

function ToolReadFile(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
const
  { B12：marker 预留（字节）：TruncationMarker 上限 47B（15 前缀 + ≤19 位数 +
    12 后缀 + 1 换行），取 64 恒大于 → kept + marker 恒 ≤ 输出帽，下游
    TruncateToolResult 不再二次裁字节（行截断照常，见函数注释）。 }
  kReadHeadReserve = 64;
var
  PathVal: TJsonValue;
  RelPath, FullPath, Content: string;
  LSize: Int64;
  LOffset, LLimit: Int64;
  LinesShown, Total: Integer;
  LInfo: TFileInfo;
  ParamErr: string;
  Page: string;
  TotalLines, FirstLine, LastLine: Int64;
  ReachedEOF, ByteCapped: Boolean;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  PathVal := AInput.ObjectGet('path');
  if (not PathVal.IsValid) or (PathVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, FsMissingFieldText('path'));
    Exit(False);
  end;
  RelPath := PathVal.AsStr.ToString;
  if RelPath = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'path must not be empty');
    Exit(False);
  end;
  if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, FsOutsideRootText(RelPath));
    Exit(False);
  end;
  FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  if not Exists(FullPath) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'file not found: ' + RelPath);
    Exit(False);
  end;
  { B16 行分页（opencode ReadTool 主锚；codex 模型面无分页为辅证保留默认路；
    grok 字节区间拒于模型面——模型按行思考，本工具只做 UTF-8 文本）：
    缺省 offset=1、无 limit → B12 原路逐字节等价；任一参数具名 → 行窗路。 }
  if not ReadPageParam(AInput, 'offset', 1, LOffset, ParamErr) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, ParamErr + ': ' + RelPath);
    Exit(False);
  end;
  if not ReadPageParam(AInput, 'limit', -1, LLimit, ParamErr) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, ParamErr + ': ' + RelPath);
    Exit(False);
  end;
  if LOffset < 1 then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'offset must be >= 1 (1-indexed): ' + RelPath);
    Exit(False);
  end;
  if (LLimit <> -1) and (LLimit < 1) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'limit must be >= 1: ' + RelPath);
    Exit(False);
  end;
  try
    if (LOffset > 1) or (LLimit <> -1) then
    begin
      Page := ReadFilePage(FullPath, LOffset, LLimit, TotalLines, ReachedEOF,
        ByteCapped, FirstLine, LastLine);
      if Pos(#0, Page) > 0 then
      begin
        AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, FsBinaryRefusedText(RelPath));
        Exit(False);
      end;
      if FirstLine = 0 then
      begin
        if ReachedEOF and (TotalLines = 0) and (LOffset = 1) then
          Content := ''
        else
        begin
          AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput,
            'offset ' + IntToStr(LOffset) + ' is out of range for this file (' +
            IntToStr(TotalLines) + ' lines): ' + RelPath);
          Exit(False);
        end;
      end
      else if ByteCapped then
        Content := Page + #10 + '(Output capped at ' +
          IntToStr(MAX_TOOL_OUTPUT_BYTES) + ' bytes. Showing lines ' +
          IntToStr(FirstLine) + '-' + IntToStr(LastLine) + '. Use offset=' +
          IntToStr(LastLine + 1) + ' to continue.)'
      else if TotalLines > LastLine then
        Content := Page + #10 + '(Showing lines ' + IntToStr(FirstLine) + '-' +
          IntToStr(LastLine) + ' of ' + IntToStr(TotalLines) + '. Use offset=' +
          IntToStr(LastLine + 1) + ' to continue.)'
      else
        Content := Page + #10 + '(End of file - total ' + IntToStr(TotalLines) + ' lines)';
      AResult := MakeToolResultOkText('', Content);
      Result := True;
      Exit;
    end;
    { B12 有界读（opencode ReadTool 主锚；输出帽 2000行/64KiB（L6 已对齐），
      本刀只补读侧缺口）：小文件全读（旧语义零回归，常驻 ≤ 输出帽）；
      超大文件 FileSize 预检后只读前 MAX-64 字节 + 同格式 marker
      （省略数 = 精确 size - kept；下游 TruncateToolResult 行截断照常）。
      NUL 首嗅拒收二进制（opencode BinaryFileError 之义；UTF-16 亦含 NUL，
      本工具只做 UTF-8 文本）。 }
    { R138：**拒绝非常规文件**。

      实测缺陷：工作区里一个 FIFO（命名管道）就让 `ReadFile` **永久阻塞**——
      打开无写者的管道会一直等，而工具层没有超时，turn 就此卡死。

      先看类型：非常规文件（FIFO / socket / 块设备 / 字符设备）直接明确报错，
      并说清是哪种。这样用户得到的是一句可理解的话，不是「agent 不动了」。 }
    LInfo := Stat(FullPath);
    if LInfo.FileType <> ftRegular then
    begin
      AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput,
        'not a regular file: ' + RelPath + ' ('
        + FileTypeName(LInfo.FileType) + '); refusing to read it');
      Exit(False);
    end;
    LSize := LInfo.Size;
    if (LSize < 0) or (LSize <= MAX_TOOL_OUTPUT_BYTES) then
      Content := ReadFileText(FullPath)
    else
    begin
      { R118：默认读（无 offset/limit）遇到超大文件时，**必须告诉模型怎么接着读**。

        实测：6648 行 / 240 KB 的文件，这里只回前 64 KiB 加一句
        `...[truncated: N more bytes]`——没有行号、没有 offset 提示。
        而分页路径（带 offset/limit）是有
        `Use offset=<N> to continue` 的。同一个工具两条路径，一条可续、一条不可续。

        后果不是"少看几行"：模型不知道还能读，会以为接口到此为止，
        或者换个 pattern 反复筛——两种都比直接续读慢得多。

        修法：默认路径也走一次行统计，给出续读位置与总行数。 }
      { R118：正文留 320 字节给下方提示串，避免它把总长顶过
        MAX_TOOL_OUTPUT_BYTES、再被 TruncateToolResult 二次截断
        （实测会叠出 `...more bytes` 这层无用噪声）。 }
      Content := ReadFileHead(FullPath,
        SizeUInt(MAX_TOOL_OUTPUT_BYTES - 320));
      LinesShown := CountLines(Content);
      Total := CountLines(ReadFileText(FullPath));
      Content := Content + #10 + '...(Lines 1-' + IntToStr(LinesShown) +
        ' of ' + IntToStr(Total) + '. Use offset=' + IntToStr(LinesShown + 1) +
        ' to continue.)';
    end;
    if Pos(#0, Content) > 0 then
    begin
      AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, FsBinaryRefusedText(RelPath));
      Exit(False);
    end;
    AResult := MakeToolResultOkText('', Content);
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'read failed: ' + E.Message);
      Exit(False);
    end;
    on E: TObject do
    begin
      AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'read failed: foreign: ' + CurrentExceptionMessage);
      Exit(False);
    end;
  end;
end;

function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolReadFile(LExec, AInput, AResult);
end;

function ToolListDir(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  PathVal: TJsonValue;
  RelPath, FullPath: string;
  Entries: TDirEntryArray;
  I: Integer;
  B: IJsonBuilder;
  Item: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  PathVal := AInput.ObjectGet('path');
  if (PathVal.IsValid) and (PathVal.Kind = jnkString) then RelPath := PathVal.AsStr.ToString else RelPath := '';
  if RelPath = '' then FullPath := ACtx.LogicalRoot
  else
  begin
    if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
    begin
      AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, FsOutsideRootText(RelPath));
      Exit(False);
    end;
    FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  end;
  if not DirectoryExists(FullPath) then
  begin
    AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, 'directory not found: ' + RelPath);
    Exit(False);
  end;
  try
    Entries := ReadDir(FullPath);
    B := JsonBuilder(256);
    B.BeginArray;
    for I := 0 to High(Entries) do
    begin
      if Entries[I].IsDir then Item := Entries[I].Name + '/' else Item := Entries[I].Name;
      B.Str(Item);
    end;
    B.EndArray;
    AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, 'listdir failed: ' + E.Message);
      Exit(False);
    end;
    on E: TObject do
    begin
      AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, 'listdir failed: foreign: ' + CurrentExceptionMessage);
      Exit(False);
    end;
  end;
end;

function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolListDir(LExec, AInput, AResult);
end;

function ToolWriteFile(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  PathVal, ContentVal: TJsonValue;
  RelPath, FullPath, Content: string;
  LTarget, LReal, LTmp, LRefuse: string;
  LFree: Int64;
  LPerm: TFilePermission;
  Change: TFileChange;
  Changes: TFileChanges;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  PathVal := AInput.ObjectGet('path');
  if (not PathVal.IsValid) or (PathVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, FsMissingFieldText('path'));
    Exit(False);
  end;
  ContentVal := AInput.ObjectGet('content');
  if (not ContentVal.IsValid) or (ContentVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, FsMissingFieldText('content'));
    Exit(False);
  end;
  RelPath := PathVal.AsStr.ToString;
  Content := ContentVal.AsStr.ToString;
  if RelPath = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'path must not be empty');
    Exit(False);
  end;
  if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, FsOutsideRootText(RelPath));
    Exit(False);
  end;
  FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  Changes := Default(TFileChanges);
  Change := CaptureBeforeWrite(FullPath, RelPath);
  try
    { R186：符号链接写到真实目标，保留链接本身（temp+rename 不能替换链接）。 }
    LTarget := FullPath;
    if IsSymlink(LTarget) then
    begin
      LReal := PathRealPath(LTarget);
      if LReal = '' then
        raise Exception.Create('cannot resolve symlink target');
      LTarget := LReal;
    end;
    { R186：写前空间门——磁盘已知且不够时，不碰目标文件（原内容保持）。 }
    LFree := DiskFreeBytes(ACtx.LogicalRoot, PathDir(LTarget));
    LRefuse := FsWriteSpaceRefusal(Length(Content), LFree);
    if LRefuse <> '' then
    begin
      AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput,
        'write refused: ' + RelPath + ': ' + LRefuse);
      Exit(False);
    end;
    { T8：覆盖保留原 mode；只读文件不得被 rename 绕过（POSIX 目录可写即可
      覆盖只读文件，语义上必须显式拒）。 }
    if Exists(LTarget) then
    begin
      LPerm := Stat(LTarget).Permission;
      if (Integer(LPerm) and $92) = 0 then  { 0222: 任一 write 位 }
      begin
        AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput,
          'write failed: ' + RelPath + ': read-only file');
        Exit(False);
      end;
    end
    else
      LPerm := PermDefault;
    MkdirAll(PathDir(LTarget), PermDirDefault);
    { R186：同目录 temp + rename——写失败（ENOSPC/EFBIG/配额）时目标文件
      仍是旧内容，不留半截；finally 清理临时文件。 }
    LTmp := '';
    try
      LTmp := FsTempWritePath(LTarget);
      WriteFileText(LTmp, Content, LPerm);
      Rename(LTmp, LTarget);
      LTmp := '';
    finally
      if LTmp <> '' then
        try
          Remove(LTmp);
        except
        end;
    end;
    AResult := MakeToolResultOkText('', 'written ' + IntToStr(Length(Content)) + ' bytes');
    CompleteFileWrite(Change, Content);
    AppendAppliedChange(Changes, Change);
    PublishFileChanges(Changes, AResult);
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput,
        'write failed: ' + RelPath + ': ' + E.Message +
        ' (original file left unchanged)');
      Exit(False);
    end;
    on E: TObject do
    begin
      AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput,
        'write failed: ' + RelPath + ': foreign: ' + CurrentExceptionMessage);
      Exit(False);
    end;
  end;
end;

function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolWriteFile(LExec, AInput, AResult);
end;

end.
