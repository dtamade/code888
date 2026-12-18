unit code888.tools.search;

{**
 * tools/search — 内容检索工具（Grep/Glob， Wave 1 刀 2）
 * 只读双工具，有界（文件数/字节/行帽）；走 permission pcRead 档。
 * Glob 有界 walk（匹配走 WildSegmentsMatch 单源，与 core.fs.glob FsGlob
 * 同语义、** 跨层，禁第二套 glob；结果帽/文件数帽早停，不再全局排序）；
 * Grep 递归走 core.fs ReadDir + ReadFileHead（大文件跳过、二进制嗅探跳过、
 * 点目录跳过），literal 子串匹配（大小写可选）。
 * 对照 opencode grep/glob 工具面。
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
  TOOL_GREP = 'Grep';
  TOOL_GLOB = 'Glob';

  kSearchMaxFiles = 2000;       { 单次 walk 上限（防大仓爆炸） }
  kSearchMaxResults = 100;      { 默认结果上限 }
  kSearchMaxResultsCap = 1000;  { max_results 参数钳制上限 }
  kSearchMaxFileBytes = 1048576;{ 超此大小的文件跳过（1 MiB） }
  kSearchMaxLineLen = 4096;     { 输出行截断（防超长行刷屏） }

function ToolGrep(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
function ToolGrep(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolGrep(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';
function ToolGlob(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
function ToolGlob(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolGlob(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';

{ 纯逻辑（可直测；ACtx 仅取 LogicalRoot）：
  SearchFiles 返回 'relpath:lineno: text' 行；GlobFiles 返回相对路径行。
  ATruncated=True 表示触帽早停（marker 行已附在末尾）。 }
function SearchFiles(const ARoot, APattern, ASubPath, AGlob: string;
  ACaseInsensitive: Boolean; AMaxResults: Integer;
  out ATruncated: Boolean): TStringArray;
{ R112：同一次搜索，额外报告帽子种类与已扫文件数（见实现处说明）。 }
procedure SearchFilesCapped(const ARoot, APattern, ASubPath, AGlob: string;
  ACaseInsensitive: Boolean; AMaxResults: Integer;
  out ATruncated, AFilesCapped: Boolean; out AFilesSeen: Integer;
  out AResult: TStringArray);
function GlobFiles(const ARoot, APattern, ASubPath: string;
  AMaxResults: Integer; out ATruncated: Boolean): TStringArray;

{ K2.1: 旧名保留一行转发（语义见 shared.jsonscalar；实现禁自算） }
function StrField(const AInput: TJsonValue; const AName, ADefault: string): string;
function IntField(const AInput: TJsonValue; const AName: string;
  ADefault: Integer): Integer;
function BoolField(const AInput: TJsonValue; const AName: string;
  ADefault: Boolean): Boolean;

{ K12 close 薄装配：web 检索域控/SSRF 复用 fetch 单源，不自建第二套归一与后验。
  SearchNormalizeDomain 为 FetchNormalizeDomain 一行转发；
  SearchWebGateAllows 为 FetchDnsPostcheckAllows 一行转发（host 直传）。 }
function SearchNormalizeDomain(const ARaw: string): string;
function SearchWebGateAllows(const AHost: string;
  const AResolvedIPs: array of string; AAllowLocal: Boolean): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.fs.glob,
  nextpas.core.path,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.wildmatch,
  code888.workspace.permission,
  code888.shared.jsonscalar,
  code888.tools.errors,
  code888.tools.fuzzy,
  code888.tools.fs,
  code888.tools.fetch;

function SearchNormalizeDomain(const ARaw: string): string;
begin
  Result := FetchNormalizeDomain(ARaw);
end;

function SearchWebGateAllows(const AHost: string;
  const AResolvedIPs: array of string; AAllowLocal: Boolean): Boolean;
begin
  Result := FetchDnsPostcheckAllows(AHost, AResolvedIPs, AAllowLocal);
end;

function ClampResults(AMax: Integer): Integer;
begin
  if AMax <= 0 then
    Result := kSearchMaxResults
  else if AMax > kSearchMaxResultsCap then
    Result := kSearchMaxResultsCap
  else
    Result := AMax;
end;

function StrField(const AInput: TJsonValue; const AName, ADefault: string): string;
begin
  { K2.1: 单源委托（旧名保留转发一版本；语义见 shared.jsonscalar） }
  Result := JsonScalarStr(AInput, AName, ADefault);
end;

function IntField(const AInput: TJsonValue; const AName: string;
  ADefault: Integer): Integer;
begin
  { K2.1: 单源委托（窄化 Int64→Integer；旧名保留转发一版本） }
  Result := Integer(JsonScalarInt(AInput, AName, ADefault));
end;

function BoolField(const AInput: TJsonValue; const AName: string;
  ADefault: Boolean): Boolean;
begin
  { K2.1: 单源委托（旧名保留转发一版本） }
  Result := JsonScalarBool(AInput, AName, ADefault);
end;

{ 相对路径（root 前缀剥离；剥不动回退全路径——只影响文面，不影响安全）。
  剥离判定走 permission.PathWithinRoot 单源原语（P2-2），与 IsPathSafe 同语义；
  零拷贝：仅命中时一次 Copy，其余回退原串。 }
function RelPath(const ARoot, AFull: string): string;
var
  R, S: string;
begin
  Result := PathToSlash(AFull);
  R := PathToSlash(PathNormalize(ARoot));
  S := PathToSlash(PathNormalize(AFull));
  if (R = '') or (S = '') then
    Exit;
  if not PathWithinRoot(R, S) then
    Exit;
  if Length(S) <= Length(R) then
    Exit;
  Result := Copy(S, Length(R) + 2, MaxInt);
end;

type
  TWalkState = record
    Root: string;
    Pattern: string;
    Glob: string;
    CaseInsensitive: Boolean;
    MaxResults: Integer;
    Out: TStringArray;
    Count: Integer;
    FilesSeen: Integer;
    FilesCapped: Boolean;
    MatchesCapped: Boolean;
  end;

procedure EmitLine(var S: TWalkState; const ALine: string);
begin
  if S.Count >= S.MaxResults then
  begin
    S.MatchesCapped := True;
    Exit;
  end;
  if S.Count >= Length(S.Out) then
  begin
    if Length(S.Out) = 0 then
      SetLength(S.Out, 16)
    else
      SetLength(S.Out, Length(S.Out) * 2);
  end;
  S.Out[S.Count] := ALine;
  Inc(S.Count);
end;

{ 单文件 literal 检索：超大跳过、二进制（NUL 嗅探）跳过；行号 1 起。 }
procedure GrepFile(var S: TWalkState; const AFull, ARel: string);
var
  Content, Line, Needle, Hay: string;
  I, LineNo, LineStart: Integer;
  Shown: string;
begin
  if FileSize(AFull) > kSearchMaxFileBytes then
    Exit;
  try
    Content := ReadFileHead(AFull, SizeUInt(kSearchMaxFileBytes));
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  if Content = '' then
    Exit;
  if Pos(#0, Content) > 0 then
    Exit; { 二进制嗅探跳过（同 ReadFile 哲学） }
  if S.CaseInsensitive then
    Needle := LowerCase(S.Pattern)
  else
    Needle := S.Pattern;
  LineNo := 1;
  LineStart := 1;
  I := 1;
  while I <= Length(Content) + 1 do
  begin
    if (I > Length(Content)) or (Content[I] = #10) then
    begin
      Line := Copy(Content, LineStart, I - LineStart);
      if (Line <> '') and (Line[Length(Line)] = #13) then
        SetLength(Line, Length(Line) - 1);
      if S.CaseInsensitive then
        Hay := LowerCase(Line)
      else
        Hay := Line;
      if Pos(Needle, Hay) > 0 then
      begin
        if Length(Line) > kSearchMaxLineLen then
          Shown := Copy(Line, 1, kSearchMaxLineLen) + '…'
        else
          Shown := Line;
        EmitLine(S, ARel + ':' + IntToStr(LineNo) + ': ' + Shown);
        if S.MatchesCapped then
          Exit;
      end;
      Inc(LineNo);
      LineStart := I + 1;
    end;
    Inc(I);
  end;
end;

{ 递归 walk（深度 + 文件数双帽；点目录跳过，防 .git 爆炸；错误目录跳过） }
procedure WalkDir(var S: TWalkState; const ADir, ARel: string; ADepth: Integer);
var
  Entries: TDirEntryArray;
  I: Integer;
  Full, Rel: string;
begin
  if S.MatchesCapped or S.FilesCapped then
    Exit;
  if ADepth > 24 then
    Exit;
  try
    Entries := ReadDir(ADir);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  for I := 0 to High(Entries) do
  begin
    if S.MatchesCapped or S.FilesCapped then
      Exit;
    if (Entries[I].Name = '') or (Entries[I].Name[1] = '.') then
      Continue; { 点文件/点目录跳过 }
    Full := PathJoin(ADir, Entries[I].Name);
    { Rel 为斜杠形展示协议（`rel:行:文本`），刻意用 '/'，与 Full 的 OS 分隔符分离；
      ARel 入口已归一为斜杠形（见 SearchFiles）。 }
    if ARel = '' then
      Rel := Entries[I].Name
    else
      Rel := ARel + '/' + Entries[I].Name;
    if Entries[I].IsDir then
    begin
      { T3 symlink 策略冻结：缺省跳过链接目录（防循环与 root 外逃逸；
        IsSymlink（lstat）失败返 False，下游 ReadDir 失败同样跳过，终态收敛跳过）。 }
      if IsSymlink(Full) then
        Continue;
      WalkDir(S, Full, Rel, ADepth + 1);
    end
    else
    begin
      Inc(S.FilesSeen);
      if S.FilesSeen > kSearchMaxFiles then
      begin
        S.FilesCapped := True;
        Exit;
      end;
      if (S.Glob = '') or (S.Glob = '*') or
         GlobMatch(S.Glob, Rel) then
        GrepFile(S, Full, Rel);
    end;
  end;
end;

function SearchFiles(const ARoot, APattern, ASubPath, AGlob: string;
  ACaseInsensitive: Boolean; AMaxResults: Integer;
  out ATruncated: Boolean): TStringArray;
var
  LFilesCapped: Boolean;
  LFilesSeen: Integer;
begin
  SearchFilesCapped(ARoot, APattern, ASubPath, AGlob, ACaseInsensitive,
    AMaxResults, ATruncated, LFilesCapped, LFilesSeen, Result);
end;

{ R112：与 SearchFiles 同一实现，额外返回**哪一种**帽子被触发。

  区分两种帽很要紧，它们的后果完全不同：

    · 匹配数达到 max_results —— 搜索是完整的，只是结果装不下；
    · 文件数达到 kSearchMaxFiles —— **搜索本身没走完**，没命中的文件根本没看过。

  后者若只说「narrow your pattern」，模型会以为自己被要求改查法，而真相是
  「仓库太大，只扫了一部分」。把两种混成一句，就是 R112 在真实仓库里踩到的
  「有 3 处命中却返回空」的来源。 }
procedure SearchFilesCapped(const ARoot, APattern, ASubPath, AGlob: string;
  ACaseInsensitive: Boolean; AMaxResults: Integer;
  out ATruncated, AFilesCapped: Boolean; out AFilesSeen: Integer;
  out AResult: TStringArray);
var
  S: TWalkState;
  Base: string;
begin
  AResult := nil;
  ATruncated := False;
  AFilesCapped := False;
  AFilesSeen := 0;
  if (ARoot = '') or (APattern = '') then
    Exit;
  S.Root := ARoot;
  S.Pattern := APattern;
  S.Glob := AGlob;
  S.CaseInsensitive := ACaseInsensitive;
  S.MaxResults := ClampResults(AMaxResults);
  S.Out := nil;
  S.Count := 0;
  S.FilesSeen := 0;
  S.FilesCapped := False;
  S.MatchesCapped := False;
  Base := '';
  if ASubPath = '' then
    Base := ARoot
  else
    Base := PathJoin(ARoot, ASubPath);
  { T3 单源：遍历展示前缀归一为斜杠形后再入 WalkDir。 }
  WalkDir(S, Base, PathToSlash(ASubPath), 0);
  SetLength(S.Out, S.Count);
  AResult := S.Out;
  AFilesCapped := S.FilesCapped;
  AFilesSeen := S.FilesSeen;
  ATruncated := S.MatchesCapped or S.FilesCapped;
end;

{ 点段过滤（单源见 tools.fuzzy.FuzzyIsIgnoredPath；core FsGlob 不跳点目录，
  此处统一语义；旧内联实现已委托，禁第二套点段判定）。 }
function HasDotSegment(const ARel: string): Boolean;
begin
  Result := FuzzyIsIgnoredPath(ARel);
end;

type
  TGlobState = record
    Root: string;
    Base: string;
    Pattern: string;
    MaxResults: Integer;
    Out: TStringArray;
    Count: Integer;
    FilesSeen: Integer;
    FilesCapped: Boolean;
    MatchesCapped: Boolean;
  end;

procedure EmitGlob(var S: TGlobState; const ARel: string);
begin
  if S.Count >= S.MaxResults then
  begin
    S.MatchesCapped := True;
    Exit;
  end;
  if S.Count >= Length(S.Out) then
  begin
    if Length(S.Out) = 0 then
      SetLength(S.Out, 16)
    else if Length(S.Out) * 2 <= S.MaxResults then
      SetLength(S.Out, Length(S.Out) * 2)
    else
      SetLength(S.Out, S.MaxResults);
  end;
  S.Out[S.Count] := ARel;
  Inc(S.Count);
end;

{ 有界 glob walk（与 WalkDir 同口径：深度 24 + 文件数 kSearchMaxFiles 双帽；
  点条目遍历期剪枝——可见结果与 HasDotSegment 后过滤一致，免 .git 全遍历；
  匹配走 WildSegmentsMatch 单源（与 FsGlob 同语义，** 跨层），命中即发射、
  触帽早停；输出按 walk 序（不再全局排序，早停与排序互斥）。 }
procedure GlobWalkDir(var S: TGlobState; const ADir: string; ADepth: Integer);
var
  Entries: TDirEntryArray;
  I: Integer;
  Full, MatchRel, OutRel: string;
begin
  if S.MatchesCapped or S.FilesCapped then
    Exit;
  if ADepth > 24 then
    Exit;
  try
    Entries := ReadDir(ADir);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  for I := 0 to High(Entries) do
  begin
    if S.MatchesCapped or S.FilesCapped then
      Exit;
    if (Entries[I].Name = '') or (Entries[I].Name[1] = '.') then
      Continue; { 点文件/点目录剪枝（可见结果与后过滤一致） }
    Full := PathJoin(ADir, Entries[I].Name);
    if Entries[I].IsDir then
    begin
      { T3 symlink 策略冻结：同 WalkDir，缺省跳过链接目录。 }
      if IsSymlink(Full) then
        Continue;
      GlobWalkDir(S, Full, ADepth + 1);
    end
    else
    begin
      Inc(S.FilesSeen);
      if S.FilesSeen > kSearchMaxFiles then
      begin
        S.FilesCapped := True;
        Exit;
      end;
      MatchRel := RelPath(S.Base, Full);
      if MatchRel = '' then
        Continue;
      if HasDotSegment(MatchRel) then
        Continue; { 点段跳过不计数（与旧语义一致） }
      if not WildSegmentsMatch(S.Pattern, MatchRel) then
        Continue;
      OutRel := RelPath(S.Root, Full);
      if OutRel = '' then
        Continue;
      if HasDotSegment(OutRel) then
        Continue;
      EmitGlob(S, OutRel);
      if S.MatchesCapped then
        Exit;
    end;
  end;
end;

function GlobFiles(const ARoot, APattern, ASubPath: string;
  AMaxResults: Integer; out ATruncated: Boolean): TStringArray;
var
  S: TGlobState;
begin
  Result := nil;
  ATruncated := False;
  if (ARoot = '') or (APattern = '') then
    Exit;
  S.Root := ARoot;
  if ASubPath = '' then
    S.Base := ARoot
  else
    S.Base := PathJoin(ARoot, ASubPath);
  S.Pattern := APattern;
  S.MaxResults := ClampResults(AMaxResults);
  S.Out := nil;
  S.Count := 0;
  S.FilesSeen := 0;
  S.FilesCapped := False;
  S.MatchesCapped := False;
  { P1-G6: 预分配 + 因子 2 指数增长消 O(n^2)；上限 Cap 有界（<=1000），
    点段跳过不计数，触帽/文件数超帽早停。 }
  if S.MaxResults > 0 then
  begin
    if S.MaxResults < 16 then
      SetLength(S.Out, S.MaxResults)
    else
      SetLength(S.Out, 16);
  end;
  GlobWalkDir(S, S.Base, 0);
  SetLength(S.Out, S.Count);
  Result := S.Out;
  ATruncated := S.MatchesCapped or S.FilesCapped;
end;

function JoinLines(const ALines: TStringArray): string;
var
  I: Integer;
  B: IStringBuilder;
begin
  { P1-G6: builder 预分配 8192 线性拼接消 O(n^2)；空集返空串语义不变。 }
  if Length(ALines) = 0 then
    Exit('');
  B := MakeStringBuilder(8192);
  for I := 0 to High(ALines) do
  begin
    if I > 0 then
      B.AppendChar(#10);
    B.AppendStr(ALines[I]);
  end;
  Result := B.ToString;
end;

function ResolveScope(const ACtx: TExecCtx; const AInput: TJsonValue;
  const ATool: string; out ARoot: string; out AResult: TToolResult): Boolean; overload;
var
  Sub: string;
begin
  Result := False;
  ARoot := ACtx.LogicalRoot;
  if ARoot = '' then
  begin
    AResult := MakeErrResultCtx(ATool, '', AInput, ToolEmptyLogicalRootText);
    Exit;
  end;
  Sub := StrField(AInput, 'path', '');
  if Sub <> '' then
  begin
    if not IsPathSafe(ARoot, Sub) then
    begin
      AResult := MakeErrResultCtx(ATool, ARoot, AInput,
        'path outside logical root: ' + Sub);
      Exit;
    end;
    ARoot := PathNormalize(PathJoinN([ARoot, Sub]));
  end;
  Result := True;
end;

function ToolGrep(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  Root, Pattern, GlobPat, Text: string;
  CaseIns: Boolean;
  MaxRes: Integer;
  Lines: TStringArray;
  Truncated, FilesCapped: Boolean;
  FilesSeen: Integer;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_GREP, ACtx.LogicalRoot, AInput,
      ToolInputMustBeObjectText);
    Exit(False);
  end;
  Pattern := StrField(AInput, 'pattern', '');
  if Pattern = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_GREP, ACtx.LogicalRoot, AInput,
      'pattern must be a non-empty string');
    Exit(False);
  end;
  if not ResolveScope(ACtx, AInput, TOOL_GREP, Root, AResult) then
    Exit(False);
  GlobPat := StrField(AInput, 'glob', '*');
  CaseIns := BoolField(AInput, 'case_insensitive', False);
  MaxRes := IntField(AInput, 'max_results', kSearchMaxResults);
  try
    SearchFilesCapped(Root, Pattern, '', GlobPat, CaseIns, MaxRes,
      Truncated, FilesCapped, FilesSeen, Lines);
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_GREP, ACtx.LogicalRoot, AInput,
        'search failed: ' + E.Message);
      Exit(False);
    end;
  end;
  Text := JoinLines(Lines);
  if Truncated then
  begin
    if Text <> '' then
      Text := Text + #10;
    { R112：两种帽分开说，因为后果不同。
      · 文件数未走完 → 没命中的文件根本没看过，**不能**让模型把它当成「不存在」；
      · 匹配数装满 → 搜索完整，只是显示不全，改 pattern/glob 才有意义。 }
    if FilesCapped then
      Text := Text + '...[truncated: file scan cap reached after ' +
        IntToStr(FilesSeen) + ' files; matches above are complete, ' +
        'but files after that point were never read — narrow path/glob ' +
        'to cover them]'
    else
      Text := Text + '...[truncated: showing the first ' + IntToStr(MaxRes) +
        ' matches; raise max_results or narrow pattern/path/glob for more]';
  end;
  if Text = '' then
    Text := '(no matches)';
  AResult := MakeToolResultOkText('', Text);
  Result := True;
end;

function ToolGrep(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolGrep(LExec, AInput, AResult);
end;

function ToolGlob(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  Root, Pattern, Text: string;
  MaxRes: Integer;
  Lines: TStringArray;
  Truncated: Boolean;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_GLOB, ACtx.LogicalRoot, AInput,
      ToolInputMustBeObjectText);
    Exit(False);
  end;
  Pattern := StrField(AInput, 'pattern', '');
  if Pattern = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_GLOB, ACtx.LogicalRoot, AInput,
      'pattern must be a non-empty string');
    Exit(False);
  end;
  if not ResolveScope(ACtx, AInput, TOOL_GLOB, Root, AResult) then
    Exit(False);
  MaxRes := IntField(AInput, 'max_results', kSearchMaxResults);
  try
    Lines := GlobFiles(Root, Pattern, '', MaxRes, Truncated);
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_GLOB, ACtx.LogicalRoot, AInput,
        'glob failed: ' + E.Message);
      Exit(False);
    end;
  end;
  Text := JoinLines(Lines);
  if Truncated then
  begin
    if Text <> '' then
      Text := Text + #10;
    { R112：与 Grep 同一课——列出来的路径都在，只是没列完，要说清是「没列完」。 }
    Text := Text + '...[truncated: showing the first ' + IntToStr(MaxRes) +
      ' paths; raise max_results or narrow pattern/path for more]';
  end;
  if Text = '' then
    Text := '(no matches)';
  AResult := MakeToolResultOkText('', Text);
  Result := True;
end;

function ToolGlob(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolGlob(LExec, AInput, AResult);
end;

end.
