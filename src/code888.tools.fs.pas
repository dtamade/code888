unit code888.tools.fs;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

function IsPathSafe(const ALogicalRoot, APath: string): Boolean;
function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.io.intf,
  nextpas.core.json.builder,
  nextpas.core.path,
  code888.workspace.permission,
  code888.tools.errors,
  code888.tools.truncate;

function IsPathSafe(const ALogicalRoot, APath: string): Boolean;
var
  Root, P: string;
  RealRoot, RealP, DirPart: string;
begin
  if (ALogicalRoot = '') or (APath = '') then Exit(False);
  Root := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(ALogicalRoot)));
  if Root = '' then Exit(False);
  if PathIsAbsolute(APath) then P := PathToSlash(PathNormalize(APath))
  else P := PathToSlash(PathNormalize(PathJoinN([ALogicalRoot, APath])));
  if not PathStartsWithRoot(Root, P) then Exit(False);
  // canonical check via PathRealPath (fail-closed for symlink)
  try
    RealRoot := PathRealPath(ALogicalRoot);
    RealRoot := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(RealRoot)));
    if RealRoot = '' then RealRoot := Root;
    if Exists(P) or IsSymlink(P) then
    begin
      RealP := PathRealPath(P);
      RealP := PathToSlash(PathNormalize(RealP));
      if not PathStartsWithRoot(RealRoot, RealP) then Exit(False);
    end
    else
    begin
      DirPart := PathDir(P);
      if DirPart = '' then DirPart := Root;
      if Exists(DirPart) or IsSymlink(DirPart) then
      begin
        RealP := PathRealPath(DirPart);
        RealP := PathToSlash(PathNormalize(RealP + '/' + PathBase(P)));
        RealP := PathToSlash(PathNormalize(RealP));
        if not PathStartsWithRoot(RealRoot, RealP) then Exit(False);
      end;
    end;
  except
    on E: ECore do
      ; // lexical fallback already passed; unresolvable stays lexical
    on E: ENextPasError do
      ; // 同上（新 core 异常根）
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

function ToolReadFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
const
  { B12：marker 预留（字节）：TruncationMarker 上限 47B（15 前缀 + ≤19 位数 +
    12 后缀 + 1 换行），取 64 恒大于 → kept + marker 恒 ≤ 输出帽，下游
    TruncateToolResult 不再二次裁字节（行截断照常，见函数注释）。 }
  kReadHeadReserve = 64;
var
  PathVal: TJsonValue;
  RelPath, FullPath, Content: string;
  LSize: Int64;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'input must be an object');
    Exit(False);
  end;
  PathVal := AInput.ObjectGet('path');
  if (not PathVal.IsValid) or (PathVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'missing required field: path');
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
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'path outside logical root: ' + RelPath);
    Exit(False);
  end;
  FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  if not Exists(FullPath) then
  begin
    AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'file not found: ' + RelPath);
    Exit(False);
  end;
  try
    { B12 有界读（opencode ReadTool 主锚；输出帽 2000行/50KB 早已同值对齐，
      本刀只补读侧缺口）：小文件全读（旧语义零回归，常驻 ≤ 输出帽）；
      超大文件 FileSize 预检后只读前 MAX-64 字节 + 同格式 marker
      （省略数 = 精确 size - kept；下游 TruncateToolResult 行截断照常）。
      NUL 首嗅拒收二进制（opencode BinaryFileError 之义；UTF-16 亦含 NUL，
      本工具只做 UTF-8 文本）。 }
    LSize := FileSize(FullPath);
    if (LSize < 0) or (LSize <= MAX_TOOL_OUTPUT_BYTES) then
      Content := ReadFileText(FullPath)
    else
    begin
      Content := ReadFileHead(FullPath, SizeUInt(MAX_TOOL_OUTPUT_BYTES - kReadHeadReserve));
      Content := Content + #10 + TruncationMarker(LSize - Length(Content));
    end;
    if Pos(#0, Content) > 0 then
    begin
      AResult := MakeErrResultCtx(TOOL_READFILE, ACtx.LogicalRoot, AInput, 'binary file refused: ' + RelPath);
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
  end;
end;

function ToolListDir(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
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
    AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, 'input must be an object');
    Exit(False);
  end;
  PathVal := AInput.ObjectGet('path');
  if (PathVal.IsValid) and (PathVal.Kind = jnkString) then RelPath := PathVal.AsStr.ToString else RelPath := '';
  if RelPath = '' then FullPath := ACtx.LogicalRoot
  else
  begin
    if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
    begin
      AResult := MakeErrResultCtx(TOOL_LISTDIR, ACtx.LogicalRoot, AInput, 'path outside logical root: ' + RelPath);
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
  end;
end;

function ToolWriteFile(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  PathVal, ContentVal: TJsonValue;
  RelPath, FullPath, Content: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'input must be an object');
    Exit(False);
  end;
  PathVal := AInput.ObjectGet('path');
  if (not PathVal.IsValid) or (PathVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'missing required field: path');
    Exit(False);
  end;
  ContentVal := AInput.ObjectGet('content');
  if (not ContentVal.IsValid) or (ContentVal.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'missing required field: content');
    Exit(False);
  end;
  RelPath := PathVal.AsStr.ToString;
  Content := ContentVal.AsStr.ToString;
  if (RelPath = '') or (Content = '') then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'path and content must not be empty (path=' + RelPath + ')');
    Exit(False);
  end;
  if not IsPathSafe(ACtx.LogicalRoot, RelPath) then
  begin
    AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'path outside logical root: ' + RelPath);
    Exit(False);
  end;
  FullPath := PathNormalize(PathJoinN([ACtx.LogicalRoot, RelPath]));
  try
    MkdirAll(PathDir(FullPath), PermDirDefault);
    WriteFileText(FullPath, Content, PermDefault);
    AResult := MakeToolResultOkText('', 'written ' + IntToStr(Length(Content)) + ' bytes');
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_WRITEFILE, ACtx.LogicalRoot, AInput, 'write failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

end.
