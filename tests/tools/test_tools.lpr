program test_tools;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.test,
  nextpas.core.time.cpu,
  code888.protocol,
  code888.tools,
  code888.workspace.git;

var
  T: TTestSuite;

{ 测试临时目录 }
function MakeTmpDir: string;
begin
  Result := '/tmp/code888-test-tools-' + IntToStr(GetTickCount64);
  MkdirAll(Result, PermDirDefault);
end;

procedure CleanupTmpDir(const APath: string);
begin
  if DirectoryExists(APath) then
    RunIn('/usr/bin/rm', ['-rf', APath], '/tmp');
end;

{ ── 注册表测试 ──────────────────────────────────────────────────────────── }

procedure TestRegisterFind;
var
  Invoke: TToolInvoke;
  Names: TStringArray;
  B: IJsonBuilder;
begin
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;

  CheckTrue(RegisterTool('TestTool', 'desc', TOwnedJson(B.ToString), pcRead, seNone, @ToolReadFile),
    'register ok');
  Invoke := FindTool('TestTool');
  CheckTrue(Assigned(Invoke), 'find ok');

  Names := ListTools;
  CheckEqual(1, Length(Names), '1 tool');
  CheckEqual('TestTool', Names[0], 'name');
  ClearTools;
end;

procedure TestRegisterEmptyName;
var
  B: IJsonBuilder;
begin
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;
  CheckFalse(RegisterTool('', 'desc', TOwnedJson(B.ToString), pcRead, seNone, @ToolReadFile),
    'empty name fails');
  ClearTools;
end;

procedure TestRegisterNilFunction;
var
  B: IJsonBuilder;
begin
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;
  CheckFalse(RegisterTool('Test', 'desc', TOwnedJson(B.ToString), pcRead, seNone, nil),
    'nil function fails');
  ClearTools;
end;

procedure TestFindUnknown;
begin
  ClearTools;
  CheckFalse(Assigned(FindTool('NoSuchTool')), 'unknown not found');
  ClearTools;
end;

procedure TestOverwriteSameName;
var
  Invoke: TToolInvoke;
  B: IJsonBuilder;
  List: TStringArray;
begin
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;

  CheckTrue(RegisterTool('Overwrite', 'v1', TOwnedJson(B.ToString), pcRead, seNone, @ToolReadFile),
    'first register');
  CheckTrue(RegisterTool('Overwrite', 'v2', TOwnedJson(B.ToString), pcRead, seNone, @ToolListDir),
    'overwrite');

  Invoke := FindTool('Overwrite');
  CheckTrue(Assigned(Invoke), 'found after overwrite');

  List := ListTools;
  CheckEqual(1, Length(List), 'still 1 tool');
  ClearTools;
end;

{ ── ReadFile 测试 ───────────────────────────────────────────────────────── }

procedure TestReadFileOk;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'test.txt']);
    WriteFileText(FilePath, 'hello world', PermDefault);
    Ctx.LogicalRoot := TmpDir;

    TryJsonParse('{"path":"test.txt"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Result);
    CheckTrue(Ok, 'read ok');
    CheckTrue(Result.Ok, 'result ok');
    CheckEqual('hello world', Result.Text, 'content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

procedure TestReadFileOutsideRoot;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"/etc/passwd"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Result);
    CheckFalse(Ok, 'outside root fails');
    CheckFalse(Result.Ok, 'result not ok');
    CheckTrue(Pos('outside', Result.Error) > 0, 'error mentions outside');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

procedure TestReadFileMissingPath;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolReadFile(Ctx, Input, Result);
  CheckFalse(Ok, 'missing path fails');
  CheckFalse(Result.Ok, 'result not ok');
  CheckTrue(Pos('path', Result.Error) > 0, 'error mentions path');
end;

{ ── ListDir 测试 ────────────────────────────────────────────────────────── }

procedure TestListDirOk;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir: string;
  Ok: Boolean;
  Data: IJsonDocument;
  Arr: TJsonValue;
  N: UInt32;
begin
  TmpDir := MakeTmpDir;
  try
    WriteFileText(PathJoinN([TmpDir, 'a.txt']), 'a', PermDefault);
    WriteFileText(PathJoinN([TmpDir, 'b.txt']), 'b', PermDefault);
    Ctx.LogicalRoot := TmpDir;

    TryJsonParse('{}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolListDir(Ctx, Input, Result);
    CheckTrue(Ok, 'listdir ok');
    CheckTrue(Result.Ok, 'result ok');

    TryJsonParse(string(Result.Output), Data);
    CheckTrue(Assigned(Data), 'output parse ok');
    Arr := Data.Root;
    CheckTrue(Arr.IsArray, 'is array');
    N := Arr.ArrayLen;
    CheckTrue(N >= 2, 'at least 2 entries');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ ── GitStatus 测试 ──────────────────────────────────────────────────────── }

procedure TestGitStatusNoRepo;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolGitStatus(Ctx, Input, Result);
  CheckFalse(Ok, 'no repo fails');
  CheckFalse(Result.Ok, 'result not ok');
  CheckTrue(Pos('git repository', Result.Error) > 0, 'error mentions git');
end;

{ ── GitDiff 测试 ────────────────────────────────────────────────────────── }

procedure TestGitDiffNoRepo;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolGitDiff(Ctx, Input, Result);
  CheckFalse(Ok, 'no repo fails');
  CheckFalse(Result.Ok, 'result not ok');
  CheckTrue(Pos('git repository', Result.Error) > 0, 'error mentions git');
end;

{ ── WriteFile 测试 ──────────────────────────────────────────────────────── }

procedure TestWriteFileOk;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
  Content: string;
begin
  TmpDir := MakeTmpDir;
  try
    Ctx.LogicalRoot := TmpDir;
    FilePath := PathJoinN([TmpDir, 'sub', 'new.txt']);
    TryJsonParse('{"path":"sub/new.txt","content":"hello write"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Result);
    CheckTrue(Ok, 'write ok');
    CheckTrue(Result.Ok, 'result ok');
    CheckTrue(Exists(FilePath), 'file exists');
    Content := ReadFileText(FilePath);
    CheckEqual('hello write', Content, 'content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

procedure TestWriteFileOutsideRoot;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"/etc/cron","content":"evil"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Result);
    CheckFalse(Ok, 'outside root fails');
    CheckFalse(Result.Ok, 'result not ok');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ ── Exec 测试 ───────────────────────────────────────────────────────────── }

procedure TestExecStubDenied;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{"command":"ls -la"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckFalse(Ok, 'exec stub fails');
  CheckFalse(Result.Ok, 'result not ok');
  CheckTrue(Pos('denied', Result.Error) > 0, 'error mentions denied');
end;

{ ── RegisterPhase3Tools 测试 ────────────────────────────────────────────── }

procedure TestRegisterPhase3Tools;
var
  Names: TStringArray;
  Invoke: TToolInvoke;
  I: Integer;
  Expected: TStringArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3 tools');

  Expected := TStringArray.Create(
    TOOL_READFILE, TOOL_LISTDIR, TOOL_GITSTATUS,
    TOOL_GITDIFF, TOOL_WRITEFILE, TOOL_EXEC);

  Names := ListTools;
  CheckEqual(Length(Expected), Length(Names), '6 tools registered');

  for I := 0 to High(Expected) do
  begin
    Invoke := FindTool(Expected[I]);
    CheckTrue(Assigned(Invoke), Expected[I] + ' found');
  end;

  ClearTools;
end;

{ ── 主程序 ──────────────────────────────────────────────────────────────── }

begin
  T := TTestSuite.Create('code888.tools');

  { 注册表 }
  T.Test('register and find', @TestRegisterFind);
  T.Test('register empty name fails', @TestRegisterEmptyName);
  T.Test('register nil function fails', @TestRegisterNilFunction);
  T.Test('find unknown', @TestFindUnknown);
  T.Test('overwrite same name', @TestOverwriteSameName);

  { ReadFile }
  T.Test('readfile ok', @TestReadFileOk);
  T.Test('readfile outside root', @TestReadFileOutsideRoot);
  T.Test('readfile missing path', @TestReadFileMissingPath);

  { ListDir }
  T.Test('listdir ok', @TestListDirOk);

  { GitStatus }
  T.Test('gitstatus no repo', @TestGitStatusNoRepo);

  { GitDiff }
  T.Test('gitdiff no repo', @TestGitDiffNoRepo);

  { WriteFile }
  T.Test('writefile ok', @TestWriteFileOk);
  T.Test('writefile outside root', @TestWriteFileOutsideRoot);

  { Exec }
  T.Test('exec stub denied', @TestExecStubDenied);

  { RegisterPhase3Tools }
  T.Test('register phase 3 tools', @TestRegisterPhase3Tools);

  if not T.Run then
    Halt(1);
end.