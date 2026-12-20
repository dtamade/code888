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
  code888.shared.text,
  code888.tools.base;

const
  TOOL_GREP = 'Grep';
  TOOL_GLOB = 'Glob';

  kSearchMaxFiles = 2000;       { 单次 walk 上限（防大仓爆炸） }
  kSearchMaxResults = 100;      { 默认结果上限 }
  kSearchMaxResultsCap = 1000;  { max_results 参数钳制上限 }
  { R134：单文件扫描上限从 1 MiB 提到 16 MiB。

    实测缺陷：2.4 MB 的单行文件里需求串明明存在，Grep 返回空——
    因为旧上限 1 MiB 直接 `Exit`，**整个文件不参与搜索**，也没有任何提示。
    模型据此断定「不存在」，是假阴性。多 MB 的 lockfile / 压缩后的
    JS / 生成代码在真实仓库里很常见。

    仍有上限（防超大二进制），但超限时**计入 skipped 并上报**（见 walk 尾部）。 }
  kSearchMaxFileBytes = 16777216;
  { 目录遍历深度上限；超限时**计数并上报**，不静默剪枝（同 R134 原则）。 }
  kSearchMaxDepth = 24;
  { R139：**搜索有界时限**。

    实测：工具层只有 exec/fetch 有超时，检索类完全没有——网络文件系统、
    坏盘、超大目录都会让 `Grep`/`Glob` **无限等待**，用户看到的是 agent 不动。

    R138 已挡住「非常规文件导致的永久阻塞」；这一刀挡住「慢」。

    默认 30 秒（正常大仓搜索远小于此）；`CODE888_SEARCH_DEADLINE_MS`
    可覆盖，供测试构造可复现的超时。 }
  kSearchDeadlineMsDefault = 30000;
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
  out AOversizeSkipped, ADepthPruned, AUnreadable, AReencoded,
  ASpecial: Integer; out ATimedOut: Boolean;
  out AResult: TStringArray);
function GlobFiles(const ARoot, APattern, ASubPath: string;
  AMaxResults: Integer; out ATruncated: Boolean): TStringArray;
{ R134：同一次 walk，额外报告深度剪枝数（见实现处说明）。 }
procedure GlobFilesCapped(const ARoot, APattern, ASubPath: string;
  AMaxResults: Integer; out ATruncated: Boolean;
  out ADepthPruned, AUnreadable: Integer; out AResult: TStringArray);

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
  nextpas.core.encoding.gbk,
  nextpas.core.simd,
  nextpas.core.time,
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
    { R134：部分结果的两种来源——超大文件跳过、深度剪枝。
      都要如实上报，否则「没搜到」会被当成「不存在」。 }
    OversizeSkipped: Integer;
    DepthPruned: Integer;
    { R135：读不到的条目（权限/挂载失败）。必须计数，否则用户以为
      「只有这些」——与 R134 的超大文件、深度剪枝同一类静默遗漏。 }
    Unreadable: Integer;
    { R136：非 UTF-8（GBK 等）被解码后再搜索的文件数。要报出来，
      否则用户不知道这次命中的是哪种编码。 }
    Reencoded: Integer;
    { R138：非常规文件（FIFO/socket/设备）跳过数。

      实测缺陷：工作区里一个 **FIFO** 就让 `Grep` **永久挂起**——
      `Open` 一个无写者的管道会阻塞，工具没有超时，turn 就此卡死，
      用户看到的是 agent 不动了。

      修法：搜索**只处理常规文件**；非常规文件计数并上报
      （用户知道有东西没被搜，而不是以为卡死或搜完了）。 }
    Special: Integer;
    { R139：超时。命中即早停并把已找到的结果带回去，同时明确说「没搜完」。 }
    DeadlineMs: Int64;
    StartedAt: Int64;
    TimedOut: Boolean;
  end;

{ R139：解析搜索时限（毫秒）。env 覆盖便于构造可复现的超时测试；
  非正数/非法一律回落默认，绝不解释成「无时限」。 }
function ResolveSearchDeadlineMs: Int64;
var
  LEnv: string;
  LN: Int64;
begin
  LEnv := Trim(GetEnv('CODE888_SEARCH_DEADLINE_MS'));
  if LEnv <> '' then
  begin
    if TryStrToInt64(LEnv, LN) and (LN > 0) then
      Exit(LN);
  end;
  Result := kSearchDeadlineMsDefault;
end;

{ R139：到点了吗（纯判定，无副作用）。 }
function DeadlineHit(const S: TWalkState): Boolean;
begin
  Result := (S.DeadlineMs > 0) and
    ((GetTickCount64 - S.StartedAt) >= UInt64(S.DeadlineMs));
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

{ 单文件 literal 检索：超大跳过、二进制（NUL 嗅探）跳过；行号 1 起。

  R134：**单个文件出问题不能中止整个搜索。**

  实测缺陷：工作区里有一个符号链接环（`loopA -> loopB -> loopA`）时，
  `Grep` 直接报
  `search failed: file_size failed (40): ... Too many levels of symbolic links`
  ——整个搜索失败，用户在该目录里搜**任何**东西都得不到结果。
  真实的 node_modules / docker 挂载 / 历史遗留链接都会造成这种环。

  根因：`FileSize` 写在 `try` 块**外面**，它的 ELOOP 异常一路冒到工具层。
  修法：把它挪进 `try`；任何单文件错误只跳过该文件，遍历继续。 }
procedure GrepFile(var S: TWalkState; const AFull, ARel: string);
var
  Content, Line, Needle, Hay: string;
  I, LineNo, LineStart: Integer;
  Shown: string;
  LSize: Int64;
  LMatch, LWinStart: Integer;
  LBytes, LDecoded: TBytes;
  LInfo: TFileInfo;
  LPatternIsAscii: Boolean;
  LI: Integer;
begin
  { R138：**只搜常规文件**。

    实测缺陷：工作区里放一个 FIFO，`Grep` 永久挂起——`Open` 无写者的管道
    会阻塞，而工具层没有超时，整个 turn 卡死。设备文件同理。

    用 `Stat` 取类型与大小（一次系统调用同时解决"是不是常规文件"和"多大"），
    非常规文件计数后跳过。 }
  try
    LInfo := Stat(AFull);
  except
    { 链接环、权限、竞态删除：跳过这一个文件，继续走完其余路径。
      R135：读不到的**计数**——静默跳过会让用户以为文件不存在。 }
    on E: ECore do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
    on E: ENextPasError do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
  end;
  if LInfo.FileType <> ftRegular then
  begin
    Inc(S.Special);
    Exit;
  end;
  LSize := LInfo.Size;
  if LSize > kSearchMaxFileBytes then
  begin
    Inc(S.OversizeSkipped);
    Exit;
  end;
  try
    Content := ReadFileHead(AFull, SizeUInt(kSearchMaxFileBytes));
  except
    on E: ECore do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
    on E: ENextPasError do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
  end;
  if Content = '' then
    Exit;
  if Pos(#0, Content) > 0 then
    Exit; { 二进制嗅探跳过（同 ReadFile 哲学） }
  { R136：**非 UTF-8 的文件（GBK/GB18030）先解码再搜。**

    实测缺陷：GBK 编码的源码/文档里，中文关键词**搜不到**，而且没有任何提示
    ——用户断定「仓库里没有这个词」。中文 Windows 编辑器默认 GBK，
    老项目与导出文件极常见。

    做法：按字节校验 UTF-8；不合法则尝试严格 GBK 解码（`GbkToUtf8` 对
    非法序列返回空，因此成功即说明确实是 GBK）。解码成功就用解码后的文本
    参与搜索，并计数上报「这次命中来自 GBK 解码」。
    两种都解不了 → 计入 Unreadable（读不懂也是没读到）。 }
  { R136：**纯 ASCII 模式不参与解码路径。**

    实测回归：Latin-1 文件（`café` 的 0xE9）不是合法 UTF-8，送去 GBK 解码
    又失败，于是 `NEEDLE_ASCII` 也搜不到了——而按字节匹配在任何单字节编码
    下都成立。所以：模式全 ASCII 时直接原样比对；只有模式含非 ASCII 字符
    （中文等）才需要解码文件。 }
  LPatternIsAscii := True;
  for LI := 1 to Length(S.Pattern) do
    if Ord(S.Pattern[LI]) >= 128 then
    begin
      LPatternIsAscii := False;
      Break;
    end;
  if (not LPatternIsAscii) and
     (not Utf8Validate(PChar(Content), SizeUInt(Length(Content)))) then
  begin
    LBytes := nil;
    SetLength(LBytes, Length(Content));
    if Length(Content) > 0 then
      Move(Content[1], LBytes[0], Length(Content));
    LDecoded := GbkBytesToUtf8Bytes(LBytes);
    if LDecoded = nil then
    begin
      Inc(S.Unreadable);
      Exit;
    end;
    SetLength(Content, Length(LDecoded));
    if Length(LDecoded) > 0 then
      Move(LDecoded[0], Content[1], Length(LDecoded));
    Inc(S.Reencoded);
  end;
  { R137：**换行归一化**（单一来源 `shared.text` → core `text.newlines`）。

    实测缺陷：旧 Mac 风格 CR-only 文件（只有 `\r`）——
      · 整个文件被当成**第 1 行**，行号全错；
      · 返回的"一行"里夹着裸 `\r`，终端显示会互相覆盖；
      · 命中的内容被当成同一行的三个片段。

    CRLF 与 LF 此前已正常（行尾 `#13` 单独剔除），所以只在**确实含 `\r`**
    时做一次归一化，普通 LF 文件零开销。 }
  if Pos(#13, Content) > 0 then
    Content := TextNormalizeToLF(Content);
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
        { R134：**超长行的摘录要包住命中位置**。

          修前：一律取行首 kSearchMaxLineLen 个字符。压缩后的 JS、
          生成代码、minified 文件都只有一行，命中往往在几十万字符处——
          于是用户看到的是一行"确实命中了"，**但看不到命中的内容**，
          还得再去猜偏移。实测 2.4 MB 单行文件即此情形。

          修法：以命中位置为中心开窗（保留少量前导上下文），
          两端用省略号标出被省略的部分。 }
        if Length(Line) > kSearchMaxLineLen then
        begin
          LMatch := Pos(Needle, Hay);
          LWinStart := LMatch - (kSearchMaxLineLen div 4);
          if LWinStart < 1 then
            LWinStart := 1;
          if LWinStart + kSearchMaxLineLen - 1 > Length(Line) then
            LWinStart := Length(Line) - kSearchMaxLineLen + 1;
          Shown := Copy(Line, LWinStart, kSearchMaxLineLen);
          if LWinStart > 1 then
            Shown := '…' + Shown;
          if LWinStart + kSearchMaxLineLen - 1 < Length(Line) then
            Shown := Shown + '…';
        end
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
  if S.TimedOut then
    Exit;
  { R139：每进一个目录查一次时限——慢文件系统上能及时停手。 }
  if DeadlineHit(S) then
  begin
    S.TimedOut := True;
    Exit;
  end;
  if ADepth > kSearchMaxDepth then
  begin
    Inc(S.DepthPruned);
    Exit;
  end;
  try
    Entries := ReadDir(ADir);
  except
    { R135：读不到的目录**计数后跳过**，不能让整个搜索静默少给。 }
    on E: ECore do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
    on E: ENextPasError do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
  end;
  for I := 0 to High(Entries) do
  begin
    if S.MatchesCapped or S.FilesCapped then
      Exit;
    if S.TimedOut then
      Exit;
    if (I and $3F) = 0 then
      { R139：每 64 个条目查一次——单目录几万个文件时也能停。 }
      if DeadlineHit(S) then
      begin
        S.TimedOut := True;
        Exit;
      end;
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
  LFilesSeen, LOversize, LPruned, LUnreadable, LReenc, LSpecial: Integer;
  LTimedOut: Boolean;
begin
  SearchFilesCapped(ARoot, APattern, ASubPath, AGlob, ACaseInsensitive,
    AMaxResults, ATruncated, LFilesCapped, LFilesSeen, LOversize, LPruned,
    LUnreadable, LReenc, LSpecial, LTimedOut, Result);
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
  out AOversizeSkipped, ADepthPruned, AUnreadable, AReencoded,
  ASpecial: Integer; out ATimedOut: Boolean;
  out AResult: TStringArray);
var
  S: TWalkState;
  Base: string;
begin
  AResult := nil;
  ATruncated := False;
  AFilesCapped := False;
  AFilesSeen := 0;
  AOversizeSkipped := 0;
  ADepthPruned := 0;
  AUnreadable := 0;
  AReencoded := 0;
  ASpecial := 0;
  ATimedOut := False;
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
  { R134：新加的两个计数必须显式清零——Pascal 的局部记录不会自动初始化，
    垃圾值会让「跳过 N 个文件」的提示恒出现（实测 32766 / 18206248）。 }
  S.OversizeSkipped := 0;
  S.DepthPruned := 0;
  S.Unreadable := 0;
  S.Reencoded := 0;
  S.Special := 0;
  S.TimedOut := False;
  S.DeadlineMs := ResolveSearchDeadlineMs;
  S.StartedAt := GetTickCount64;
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
  AOversizeSkipped := S.OversizeSkipped;
  ADepthPruned := S.DepthPruned;
  AUnreadable := S.Unreadable;
  AReencoded := S.Reencoded;
  ASpecial := S.Special;
  ATimedOut := S.TimedOut;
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
    { R134：深度剪枝计数——与 Grep 同口径，必须上报，否则
      40 层下的文件「没找到」会被当成「不存在」。 }
    DepthPruned: Integer;
    { R135：读不到的条目计数（同 Grep）。 }
    Unreadable: Integer;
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
  if ADepth > kSearchMaxDepth then
  begin
    Inc(S.DepthPruned);
    Exit;
  end;
  try
    Entries := ReadDir(ADir);
  except
    { R135：读不到的目录计数后跳过（同 Grep 口径）。 }
    on E: ECore do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
    on E: ENextPasError do
    begin
      Inc(S.Unreadable);
      Exit;
    end;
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
  LDepthPruned, LUnreadable: Integer;
begin
  GlobFilesCapped(ARoot, APattern, ASubPath, AMaxResults, ATruncated,
    LDepthPruned, LUnreadable, Result);
end;

{ R134：与 GlobFiles 同一实现，额外报告**深度剪枝数**。

  实测缺陷：40 层目录下的 `leaf.txt` 明明存在，`Glob **/leaf.txt` 返回
  `(no matches)`——因为深度上限 24 静默剪枝，用户以为文件不存在。
  与 R112 文件数帽、R134 超大文件跳过同一类假阴性。

  剪枝仍然保留（防深递归），但计数如实上报，由调用方附在结果尾部。 }
procedure GlobFilesCapped(const ARoot, APattern, ASubPath: string;
  AMaxResults: Integer; out ATruncated: Boolean;
  out ADepthPruned, AUnreadable: Integer; out AResult: TStringArray);
var
  S: TGlobState;
begin
  AResult := nil;
  ATruncated := False;
  ADepthPruned := 0;
  AUnreadable := 0;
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
  S.DepthPruned := 0;
  S.Unreadable := 0;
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
  AResult := S.Out;
  ATruncated := S.MatchesCapped or S.FilesCapped;
  ADepthPruned := S.DepthPruned;
  AUnreadable := S.Unreadable;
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
  FilesSeen, OversizeSkipped, DepthPruned, UnreadableCount, Reenc: Integer;
  SpecialCount: Integer;
  TimedOut: Boolean;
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
      Truncated, FilesCapped, FilesSeen, OversizeSkipped, DepthPruned,
      UnreadableCount, Reenc, SpecialCount, TimedOut, Lines);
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
  { R134：**部分结果必须说出来**。

    修前实测两处静默遗漏（模型都会当成「不存在」）：
      · 单文件超 1 MiB 整个不搜 —— 2.4 MB 文件里的命中找不到；
      · 目录深于 24 层静默剪枝 —— 40 层下的文件找不到。
    这两条都是假阴性，且与 R112 的文件数帽、R112 的匹配数帽同类。

    这里在结果尾部点名「有多少文件没搜、多少子目录没进」，
    用户/模型据此知道要缩小范围或换方式，而不是断定东西不存在。 }
  if OversizeSkipped > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[skipped ' + IntToStr(OversizeSkipped) +
      ' file(s) larger than ' + IntToStr(kSearchMaxFileBytes div 1048576) +
      ' MiB; a match inside them would not appear here — narrow with path/glob]';
  end;
  if DepthPruned > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[stopped at ' + IntToStr(kSearchMaxDepth) +
      ' directory levels; ' + IntToStr(DepthPruned) +
      ' deeper subdirectories were not searched — narrow with path]';
  end;
  { R139：**超时要说，而且要把已找到的带回去**。

    超时和「没有结果」对用户是两件事：前者要缩小范围重试，后者可以收工。
    这里既保留已有命中，又明确说明搜索没走完。 }
  if TimedOut then
  begin
    if Text <> '' then
      Text := Text + #10;
    { 时限小于一秒时用毫秒表示，避免打出「after 0s」这种看不懂的数字。 }
    if ResolveSearchDeadlineMs >= 1000 then
      Text := Text + '...[search stopped after ' +
        IntToStr(ResolveSearchDeadlineMs div 1000) +
        's without finishing; results above are partial — narrow path/glob]'
    else
      Text := Text + '...[search stopped after ' +
        IntToStr(ResolveSearchDeadlineMs) +
        'ms without finishing; results above are partial — narrow path/glob]';
  end;
  { R138：非常规文件（FIFO/socket/设备）要报——它们是**没搜**，不是「没有」。 }
  if SpecialCount > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[skipped ' + IntToStr(SpecialCount) +
      ' special file(s) (pipe/socket/device); they are not regular files ' +
      'and were not searched]';
  end;
  { R136：解码后参与搜索的文件要报——用户才知道这次命中是哪种编码。 }
  if Reenc > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[decoded ' + IntToStr(Reenc) +
      ' file(s) from GBK/GB18030 before searching; results above may come ' +
      'from those decoded files]';
  end;
  { R135：读不到的条目要报——否则「没搜到」会被当成「不存在」。 }
  if UnreadableCount > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[skipped ' + IntToStr(UnreadableCount) +
      ' unreadable file(s)/directory(ies) (permission or I/O); ' +
      'a match inside them would not appear here]';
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
  DepthPruned, UnreadableCount: Integer;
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
    GlobFilesCapped(Root, Pattern, '', MaxRes, Truncated, DepthPruned,
      UnreadableCount, Lines);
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
  { R134：深度剪枝如实上报（见 GlobFilesCapped 注释）。 }
  if DepthPruned > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[stopped at ' + IntToStr(kSearchMaxDepth) +
      ' directory levels; ' + IntToStr(DepthPruned) +
      ' deeper subdirectories were not searched — narrow with path]';
  end;
  { R135：读不到的条目要报——否则「没搜到」会被当成「不存在」。 }
  if UnreadableCount > 0 then
  begin
    if Text <> '' then
      Text := Text + #10;
    Text := Text + '...[skipped ' + IntToStr(UnreadableCount) +
      ' unreadable file(s)/directory(ies) (permission or I/O); ' +
      'a match inside them would not appear here]';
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
