unit code888.tui.syntax;

{**
 * M13 S17a — 轻量语法引擎（UX.md §2）：语言检测 + 行级 token 流。
 *
 * 内置子集（无 C 绑定，留证 UX §2.2）：diff / shell / json / yaml / toml /
 * pascal / python。token = 字节区间 + 类型；高亮在 wrap 前（模型产行时合并进
 * TScrollbackViewLine.TokenRuns，S17b）。极性安全在主题层（SyntaxPalette）。
 *
 * 一期矩阵（E-EDITOR2 T3 立，R38 扩至 9 语言）：diff/markdown 自 R37 core
 * 引擎（`7fdcbc25d2`）+ R38 双面覆盖——首屏按行级构造近似（diff 行首形状
 * 定角色、markdown 行级构造；行内强调与围栏内态留升级面，收敛纠正），
 * 升级面对位 core 真引擎（逐行语义见 TokenizeDiffLine/TokenizeMdLine 头注）。
 * 跨行策略：本单元逐行无状态（首屏近似）；块内保 /
 * 跨块不保由文档域升级面承担（code888.tui.editor.highlight 头注）。
 * yaml 不借 toml 引擎（`key =` 与 `key:` 语义不同；错位裁决书面行见
 * code888.tui.editor.highlight.EditorHighlighterFor）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version;

type
  { token 类型（映射主题 SyntaxPalette 下标） }
  TTuiTokenKind = (
    tkText,      { 普通文本 }
    tkKeyword,   { 关键字 }
    tkString,    { 字符串 }
    tkComment,   { 注释 }
    tkNumber,    { 数字 }
    tkType,      { 类型/内建（json true/false/null 等） }
    tkOperator,  { 运算符 }
    tkAdded,     { diff 新增行（R38；对位 core tkAdded，主题 = Ok 色） }
    tkRemoved);  { diff 删除行（R38；对位 core tkRemoved，主题 = Err 色） }

  TTuiToken = record
    ByteFrom, ByteLen: Integer;
    Kind: TTuiTokenKind;
  end;
  TTuiTokenArray = array of TTuiToken;

  { 语言 id（无序列化、无按序号索引——增删成员安全；顺序 = 一期矩阵序） }
  TLangId = (lgNone, lgDiff, lgShell, lgJSON, lgYaml, lgToml, lgPascal, lgPython,
    lgMarkdown, lgMermaidQuiet);

const
  { 刀 39：mermaid affordance 行标签字节长（'◇ mermaid' = 3+1+7）。
    与 scrollback.kAffordRow 前缀同步——改动须两侧同改（显示列 9，
    按钮起始列 = 9 + gap 3 = 12，见 scrollback.kAffordButtCol；单源 CODE888_TUI_SYNTAX_MERMAID_LABEL_BYTES）。 }
  kMermaidLabelBytes = CODE888_TUI_SYNTAX_MERMAID_LABEL_BYTES;

{ 围栏检测：```lang 首行 → 语言（无 → lgNone） }
function DetectFenceLanguage(const AFirstLine: string): TLangId;

{ 工具/文件名检测（UX §2.2：bash→shell，read/write *.json→json，git diff→diff） }
function DetectLanguageByTool(const AToolName, AFileName: string): TLangId;

{ 行 token 化（每行独立、无跨行状态——首屏近似；跨行字符串不做——流式
  行级语义。块内保 / 跨块不保由升级面承担，见 editor.highlight 头注） }
function TokenizeLine(const ALine: string; ALang: TLangId): TTuiTokenArray;

{ 关键字集合 }
function LangName(ALang: TLangId): string;

implementation

uses
  nextpas.core.text.conv;

function LangName(ALang: TLangId): string;
begin
  case ALang of
    lgDiff: Result := 'diff';
    lgShell: Result := 'shell';
    lgJSON: Result := 'json';
    lgYaml: Result := 'yaml';
    lgToml: Result := 'toml';
    lgPascal: Result := 'pascal';
    lgPython: Result := 'python';
    lgMarkdown: Result := 'markdown';
    else Result := '';
  end;
end;

function DetectFenceLanguage(const AFirstLine: string): TLangId;
var
  LTrim: string;
  L: string;
  I: Integer;
begin
  Result := lgNone;
  LTrim := AFirstLine;
  I := 1;
  while (I <= System.Length(LTrim)) and (LTrim[I] = ' ') do
    Inc(I);
  LTrim := System.Copy(LTrim, I, 60);
  if System.Copy(LTrim, 1, 3) <> '```' then
    Exit;
  { 本单元三处折叠均走 core.text.conv：ASCII-only、locale 无关（非 ASCII
    字节原样保留，围栏标签/工具名/文件名可含任意字节）——与旧 RTL 逐字节
    一致，256 单字节 + 65536 字节对零差分见 probes/t7_system_fold_probe.lpr }
  L := LowerCase(System.Copy(LTrim, 4, 40));
  I := 1;
  while (I <= System.Length(L)) and (L[I] <> ' ') do
    Inc(I);
  L := System.Copy(L, 1, I - 1);
  if L = '' then
    Exit;
  if (L = 'diff') or (L = 'git-diff') or (L = 'patch') then
    Result := lgDiff
  else if (L = 'bash') or (L = 'sh') or (L = 'shell') or (L = 'zsh') then
    Result := lgShell
  else if L = 'json' then
    Result := lgJSON
  else if (L = 'yaml') or (L = 'yml') then
    Result := lgYaml
  else if L = 'toml' then
    Result := lgToml
  else if (L = 'pascal') or (L = 'delphi') or (L = 'objectpascal') then
    Result := lgPascal
  else if (L = 'python') or (L = 'py') then
    Result := lgPython
  else if (L = 'markdown') or (L = 'md') then
    Result := lgMarkdown;
end;

function DetectLanguageByTool(const AToolName, AFileName: string): TLangId;
var
  LF: string;
  LT: string;
begin
  Result := lgNone;
  LT := LowerCase(AToolName);
  LF := LowerCase(AFileName);
  if LT = 'bash' then
    Exit(lgShell);
  if (LT = 'read') or (LT = 'write') or (LT = 'edit') then
  begin
    if System.Copy(LF, System.Length(LF) - 4, 5) = '.json' then
      Exit(lgJSON);
    if System.Copy(LF, System.Length(LF) - 3, 4) = '.pas' then
      Exit(lgPascal);
    if System.Copy(LF, System.Length(LF) - 2, 3) = '.py' then
      Exit(lgPython);
    if System.Copy(LF, System.Length(LF) - 2, 3) = '.sh' then
      Exit(lgShell);
    if System.Copy(LF, System.Length(LF) - 4, 5) = '.yaml' then
      Exit(lgYaml);
    if System.Copy(LF, System.Length(LF) - 3, 4) = '.yml' then
      Exit(lgYaml);
    if System.Copy(LF, System.Length(LF) - 4, 5) = '.toml' then
      Exit(lgToml);
    if System.Copy(LF, System.Length(LF) - 2, 3) = '.md' then
      Exit(lgMarkdown);
    if System.Copy(LF, System.Length(LF) - 8, 9) = '.markdown' then
      Exit(lgMarkdown);
    if System.Copy(LF, System.Length(LF) - 4, 5) = '.diff' then
      Exit(lgDiff);
    if System.Copy(LF, System.Length(LF) - 5, 6) = '.patch' then
      Exit(lgDiff);
  end;
  if (LT = 'git') then
    Exit(lgDiff);
end;

{ 关键字判断（语言关键字表） }
function IsKeyword(const AWord: string; ALang: TLangId): Boolean;
const
  LShellKeys: array[0..13] of string =
    ('if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'do', 'done',
     'case', 'esac', 'function', 'in', 'return');
  LJsonKeys: array[0..0] of string = ('');
  LPascalKeys: array[0..15] of string =
    ('begin', 'end', 'procedure', 'function', 'var', 'type', 'if', 'then',
     'else', 'while', 'do', 'for', 'to', 'downto', 'uses', 'const');
  LPythonKeys: array[0..15] of string =
    ('def', 'return', 'if', 'elif', 'else', 'for', 'while', 'import',
     'from', 'class', 'try', 'except', 'finally', 'with', 'as', 'lambda');
var
  I: Integer;
begin
  case ALang of
    lgShell:
      for I := 0 to High(LShellKeys) do
        if AWord = LShellKeys[I] then
          Exit(True);
    lgJSON:
      for I := 0 to High(LJsonKeys) do
        if AWord = LJsonKeys[I] then
          Exit(True);
    lgPascal:
      for I := 0 to High(LPascalKeys) do
        if AWord = LPascalKeys[I] then
          Exit(True);
    lgPython:
      for I := 0 to High(LPythonKeys) do
        if AWord = LPythonKeys[I] then
          Exit(True);
  else
    ; { 其余语言无关键字表 → False }
  end;
  Result := False;
end;

{ 追加一个 token（跳过空区间；容量倍增均摊 O(1)，调用方收尾定长。
  关键字表 ≤16 项，线性扫描快于哈希，刻意不用哈希） }
procedure AddToken(var A: TTuiTokenArray; var AN: Integer; AFrom, ALen: Integer;
  AKind: TTuiTokenKind);
begin
  if ALen <= 0 then
    Exit;
  if AN = System.Length(A) then
    if System.Length(A) = 0 then
      SetLength(A, 8)
    else
      SetLength(A, System.Length(A) * 2);
  A[AN].ByteFrom := AFrom;
  A[AN].ByteLen := ALen;
  A[AN].Kind := AKind;
  Inc(AN);
end;

{ 词字符（ASCII 字母数字下划线） }
function IsWordCh(C: AnsiChar): Boolean;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_');
end;

{ TOML 键判定：词后跳空格/制表遇 '=' 即键名（镜像 core `cdToml` 同判据，
  首屏与升级对同一行判键一致）。YAML 不适用（'key:' 冒号语义）——
  错位裁决见 editor.highlight.EditorHighlighterFor 书面行。 }
function TomlKeyFollows(const ALine: string; ALen, AFrom: Integer): Boolean;
var
  I: Integer;
begin
  I := AFrom;
  while (I <= ALen) and ((ALine[I] = ' ') or (ALine[I] = #9)) do
    Inc(I);
  Result := (I <= ALen) and (ALine[I] = '=');
end;

{ --- diff 首屏（R38）：core `DiffTokenizeLine` 的无状态子集 ---
  行首形状定角色：地标（diff --git/--cc/--combined、`@@` hunk 头、`--- `/`+++ `
  路径行、冲突标记）→ tkType（对位 core tkDirective）；从属元数据（index /
  mode / similarity / rename|copy / Binary / GIT binary patch / `\ No
  newline` / `-- `）→ tkComment；`+`/`-` 行 → tkAdded/tkRemoved；`\` →
  tkComment；上下文与空行 → 无 token（core hunk 内同判）。hunk 态不跨行携带
  （core 的 Flags bit0 是唯一真值）：病态输入（hunk 内原文行以 `-- `/`++ `
  开头，形如 `--- x`）首屏按路径行上色，升级面收敛后纠正——无状态近似的
  必然面，书面在案。 }

{ 行首前缀匹配（逐字节；git 元数据行恒小写，大小写敏感同 core） }
function DiffLineHasPrefix(const ALine: string; const APrefix: string): Boolean;
begin
  Result := (System.Length(ALine) >= System.Length(APrefix)) and
    (System.Copy(ALine, 1, System.Length(APrefix)) = APrefix);
end;

function DiffLineHasAnyPrefix(const ALine: string;
  const APrefixes: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(APrefixes) do
    if DiffLineHasPrefix(ALine, APrefixes[I]) then
      Exit(True);
  Result := False;
end;

function TokenizeDiffLine(const ALine: string): TTuiTokenArray;
var
  LLen, LN, LI, LJ: Integer;
begin
  Result := nil;
  LN := 0;
  LLen := System.Length(ALine);
  if LLen = 0 then
    Exit;
  if DiffLineHasAnyPrefix(ALine, ['diff --git', 'diff --cc', 'diff --combined']) then
    AddToken(Result, LN, 0, LLen, tkType)
  else if (LLen >= 2) and (ALine[1] = '@') and (ALine[2] = '@') then
  begin
    { hunk 头：闭合 `@@` 本体 tkType、其后段节标题 tkComment（core
      DiffFindHunkClose 同判：自第 3 列起找 `@@` 对；未闭合整行 tkType） }
    LJ := 3;
    while (LJ < LLen) and not ((ALine[LJ] = '@') and (ALine[LJ + 1] = '@')) do
      Inc(LJ);
    if LJ < LLen then
    begin
      AddToken(Result, LN, 0, LJ + 1, tkType);
      LI := LJ + 2;
      while (LI <= LLen) and ((ALine[LI] = ' ') or (ALine[LI] = #9)) do
        Inc(LI);
      if LI <= LLen then
        AddToken(Result, LN, LI - 1, LLen - LI + 1, tkComment);
    end
    else
      AddToken(Result, LN, 0, LLen, tkType);
  end
  else if (LLen >= 3) and (ALine[1] = '-') and (ALine[2] = '-') and
    (ALine[3] = '-') and ((LLen = 3) or (ALine[4] = ' ')) then
    AddToken(Result, LN, 0, LLen, tkType)      { --- a/x 路径行 }
  else if (LLen >= 3) and (ALine[1] = '+') and (ALine[2] = '+') and
    (ALine[3] = '+') and ((LLen = 3) or (ALine[4] = ' ')) then
    AddToken(Result, LN, 0, LLen, tkType)      { +++ b/x 路径行 }
  else if DiffLineHasAnyPrefix(ALine,
    ['<<<<<<<', '|||||||', '=======', '>>>>>>>']) then
    AddToken(Result, LN, 0, LLen, tkType)      { 冲突标记 }
  else if DiffLineHasAnyPrefix(ALine, ['index ', 'old mode ', 'new mode ',
    'new file mode ', 'deleted file mode ', 'similarity index ',
    'dissimilarity index ', 'rename from ', 'rename to ', 'copy from ',
    'copy to ', 'Binary files ', 'GIT binary patch', '\ No newline', '-- ']) then
    AddToken(Result, LN, 0, LLen, tkComment)   { 从属元数据（core 同表） }
  else if ALine[1] = '+' then
    AddToken(Result, LN, 0, LLen, tkAdded)
  else if ALine[1] = '-' then
    AddToken(Result, LN, 0, LLen, tkRemoved)
  else if ALine[1] = '\' then
    AddToken(Result, LN, 0, LLen, tkComment)
  else
    ; { 上下文行（' ' 前缀）/ 其余：无 token（行基础色，core hunk 内同判） }
  SetLength(Result, LN);
end;

{ --- markdown 首屏（R38）：core `MdTokenizeLine` 的无状态子集 ---
  行级构造：围栏开启形（≤3 缩进、run ≥3、反引号围栏 info 不含反引号）→
  run tkType + info tkKeyword（对位 core tkDirective/tkKeyword；关闭行同形
  且无 info → 与开启同渲染，恰好无状态可判）；分隔线/setext → 整行 tkType；
  ATX（≤3 缩进、1..6 `#`、其后空格/Tab/行尾）→ `#` run tkOperator（对位
  core tkSymbol）+ 标题文本 tkKeyword；引用（≤3 缩进、逐 `>` 可带一空格）→
  逐 `>` tkOperator + 内容 tkComment；列表（≤3 缩进、bullet 或 1..9 位数字
  + `.`/`)` 后随空格/行尾）→ 数字 tkNumber、标记 tkOperator、`[ ]`/`[x]`
  任务框 tkOperator/tkKeyword。差异面（书面在案）：行内强调/代码段/链接与
  围栏内态留升级面——其余行整行 tkText（覆盖性质保持：非空行必有 token）。 }

{ 同字符 run 长（AFrom 为 1-based 列） }
function MdRunLen(const ALine: string; ALen, AFrom: Integer; ACh: AnsiChar): Integer;
var
  LI: Integer;
begin
  LI := AFrom;
  while (LI <= ALen) and (ALine[LI] = ACh) do
    Inc(LI);
  Result := LI - AFrom;
end;

{ 行首空格数（≤3、≤ALen；≡ 引用/围栏/列表的缩进钳制口径） }
function MdIndentOf(const ALine: string; ALen: Integer): Integer;
begin
  Result := 0;
  while (Result < ALen) and (Result < 3) and (ALine[Result + 1] = ' ') do
    Inc(Result);
end;

{ 整行「单字符重复」族（分隔线 / setext 下划线）：≤3 列缩进后只含 ACh、
  空格、Tab，且该字符 ≥ AMin 个（core MdIsRuleLine 同判） }
function MdIsRuleLine(const ALine: string; ALen: Integer; ACh: AnsiChar;
  AMin: Integer): Boolean;
var
  LI, LIndent, LRun: Integer;
begin
  LIndent := MdIndentOf(ALine, ALen);
  LRun := 0;
  LI := LIndent + 1;
  while LI <= ALen do
  begin
    if ALine[LI] = ACh then
      Inc(LRun)
    else if (ALine[LI] <> ' ') and (ALine[LI] <> #9) then
      Exit(False);
    Inc(LI);
  end;
  Result := LRun >= AMin;
end;

{ ATX 标题标记（core MdAtxMarker 同判）：≤3 缩进 + 1..6 个 `#` + 行尾/空格/
  Tab（第 7 个 `#` 连排即非标题）。命中返回 run 长，AMarkCol/ATextCol 出参
  为标记列与首内容列（1-based；未命中归零/归 1） }
function MdAtxMarker(const ALine: string; ALen: Integer; out AMarkCol,
  ATextCol: Integer): Integer;
var
  LI, LHash: Integer;
begin
  Result := 0;
  AMarkCol := 1;
  ATextCol := 1;
  LI := MdIndentOf(ALine, ALen);
  LHash := 0;
  while (LI + LHash < ALen) and (ALine[LI + LHash + 1] = '#') and (LHash < 6) do
    Inc(LHash);
  if LHash = 0 then
    Exit;
  { 第 7 个 # 连排 = 不是标题 }
  if (LI + LHash < ALen) and (ALine[LI + LHash + 1] = '#') then
    Exit;
  if (LI + LHash < ALen) and (ALine[LI + LHash + 1] <> ' ') and
    (ALine[LI + LHash + 1] <> #9) then
    Exit;
  AMarkCol := LI + 1;
  ATextCol := LI + LHash + 1;
  Result := LHash;
end;

{ 列表标记（core MdListMarker 同判）：≤3 缩进 + (`-`/`*`/`+` 后随空格或
  行尾) 或 (1..9 位数字 + '.'/')' + 空格或行尾；分隔符只认空格（Tab 不算，
  core 同）。命中返回 True；ACol=标记起始列、ANumLen=编号位数（bullet 为
  0）、AMarkLen=标记总字节长 }
function MdListMarker(const ALine: string; ALen: Integer; out ACol, ANumLen,
  AMarkLen: Integer): Boolean;
var
  LIndent, LI: Integer;
begin
  Result := False;
  ACol := 1;
  ANumLen := 0;
  AMarkLen := 0;
  LIndent := MdIndentOf(ALine, ALen);
  if LIndent >= ALen then
    Exit;
  ACol := LIndent + 1;
  if (ALine[LIndent + 1] = '-') or (ALine[LIndent + 1] = '*') or
    (ALine[LIndent + 1] = '+') then
  begin
    if (LIndent + 1 >= ALen) or (ALine[LIndent + 2] = ' ') then
    begin
      AMarkLen := 1;
      Exit(True);
    end;
    Exit;
  end;
  if not ((ALine[LIndent + 1] >= '0') and (ALine[LIndent + 1] <= '9')) then
    Exit;
  LI := LIndent;
  while (LI < ALen) and (ALine[LI + 1] >= '0') and (ALine[LI + 1] <= '9') and
    (LI - LIndent < 9) do
    Inc(LI);
  if (LI < ALen) and ((ALine[LI + 1] = '.') or (ALine[LI + 1] = ')')) and
    ((LI + 1 >= ALen) or (ALine[LI + 2] = ' ')) then
  begin
    ANumLen := LI - LIndent;
    AMarkLen := ANumLen + 1;
    Result := True;
  end;
end;

function TokenizeMdLine(const ALine: string): TTuiTokenArray;
var
  LLen, LN, LI, LJ, LIndent, LFenceLen, LAtxRun, LMarkCol, LTextCol,
    LNumLen, LMarkLen: Integer;
  LC: AnsiChar;
  LIsFence: Boolean;
begin
  Result := nil;
  LN := 0;
  LLen := System.Length(ALine);
  if LLen = 0 then
    Exit;
  { ① 围栏开启形（core ② 同判）：反引号围栏 info 含反引号即非围栏，落后续判 }
  LIndent := MdIndentOf(ALine, LLen);
  if (LIndent < LLen) and ((ALine[LIndent + 1] = '`') or
    (ALine[LIndent + 1] = '~')) then
  begin
    LC := ALine[LIndent + 1];
    LFenceLen := MdRunLen(ALine, LLen, LIndent + 1, LC);
    if LFenceLen >= 3 then
    begin
      LIsFence := True;
      if LC = '`' then
      begin
        LI := LIndent + LFenceLen + 1;
        while LI <= LLen do
        begin
          if ALine[LI] = '`' then
          begin
            LIsFence := False;
            Break;
          end;
          Inc(LI);
        end;
      end;
      if LIsFence then
      begin
        AddToken(Result, LN, LIndent, LFenceLen, tkType);
        LI := LIndent + LFenceLen + 1;
        while (LI <= LLen) and ((ALine[LI] = ' ') or (ALine[LI] = #9)) do
          Inc(LI);
        if LI <= LLen then
          AddToken(Result, LN, LI - 1, LLen - LI + 1, tkKeyword);
        SetLength(Result, LN);
        Exit;
      end;
    end;
  end;
  { ② 分隔线 / setext 下划线（core ③ 同判）→ 整行 tkType }
  if MdIsRuleLine(ALine, LLen, '-', 3) or MdIsRuleLine(ALine, LLen, '*', 3) or
    MdIsRuleLine(ALine, LLen, '_', 3) or MdIsRuleLine(ALine, LLen, '=', 1) then
  begin
    AddToken(Result, LN, 0, LLen, tkType);
    SetLength(Result, LN);
    Exit;
  end;
  { ③ ATX 标题：`#` run tkOperator（core tkSymbol）+ 标题文本 tkKeyword }
  LAtxRun := MdAtxMarker(ALine, LLen, LMarkCol, LTextCol);
  if LAtxRun > 0 then
  begin
    AddToken(Result, LN, LMarkCol - 1, LAtxRun, tkOperator);
    while (LTextCol <= LLen) and ((ALine[LTextCol] = ' ') or
      (ALine[LTextCol] = #9)) do
      Inc(LTextCol);
    if LTextCol <= LLen then
      AddToken(Result, LN, LTextCol - 1, LLen - LTextCol + 1, tkKeyword);
    SetLength(Result, LN);
    Exit;
  end;
  { ④ 引用：逐 `>` tkOperator + 内容 tkComment（core ⑤ 同判） }
  LI := MdIndentOf(ALine, LLen);
  if (LI < LLen) and (ALine[LI + 1] = '>') then
  begin
    while (LI < LLen) and (ALine[LI + 1] = '>') do
    begin
      AddToken(Result, LN, LI, 1, tkOperator);
      Inc(LI);
      if (LI < LLen) and ((ALine[LI + 1] = ' ') or (ALine[LI + 1] = #9)) then
        Inc(LI);
    end;
    if LI < LLen then
      AddToken(Result, LN, LI, LLen - LI, tkComment);
    SetLength(Result, LN);
    Exit;
  end;
  { ⑤ 列表标记 + 任务框；标记后余文整行 tkText（行内扫描留升级面） }
  if MdListMarker(ALine, LLen, LMarkCol, LNumLen, LMarkLen) then
  begin
    if LNumLen > 0 then
    begin
      AddToken(Result, LN, LMarkCol - 1, LNumLen, tkNumber);
      AddToken(Result, LN, LMarkCol + LNumLen - 1, 1, tkOperator);
    end
    else
      AddToken(Result, LN, LMarkCol - 1, 1, tkOperator);
    LI := LMarkCol + LMarkLen;
    if (LI <= LLen) and (ALine[LI] = ' ') then
    begin
      LJ := LI + 1;
      if (LJ + 2 <= LLen) and (ALine[LJ] = '[') and (ALine[LJ + 2] = ']') and
        ((ALine[LJ + 1] = ' ') or (ALine[LJ + 1] = 'x') or
          (ALine[LJ + 1] = 'X')) then
      begin
        if ALine[LJ + 1] = ' ' then
          AddToken(Result, LN, LJ - 1, 3, tkOperator)
        else
          AddToken(Result, LN, LJ - 1, 3, tkKeyword);
        LI := LJ + 3;
      end;
    end;
    if LI <= LLen then
      AddToken(Result, LN, LI - 1, LLen - LI + 1, tkText);
    SetLength(Result, LN);
    Exit;
  end;
  { ⑥ 其余行：整行 tkText（覆盖性质：非空行必有 token） }
  AddToken(Result, LN, 0, LLen, tkText);
  SetLength(Result, LN);
end;

{ 通用扫描：逐字节分类 → token（单引号/双引号字符串、注释、数字、词、操作符）。
  **终止性契约**：外层扫描每个分支都保证 LPos 前进 ≥1 字节、token 长度 ≥1——
  任何新字符类未归类时会落到文本聚拢分支的前进保证上（退化为文本色），
  绝不原地打转（F34：'#' 曾令未分类字符零长 token 死循环）。 }
function TokenizeLine(const ALine: string; ALang: TLangId): TTuiTokenArray;
var
  LPos, LLen, LN: Integer;
  LStart: Integer;
  LCh: AnsiChar;
  LWord: string;
  LKind: TTuiTokenKind;
  LInStr: AnsiChar;
  LCommentCh: Char;
begin
  Result := nil;
  LN := 0;
  { 刀 39：mermaid affordance 行弱化（锚 grok mermaid_content.rs 标签
    gray_dim / media.rs paint_diagram_affordances 前景）——'◇ mermaid'
    标签 → tkComment（主题 Dim），gap + [Copy Source] → tkText（块基础色）。
    Lang 由 render.RenderSel 按 TuiIsMermaidAffordRow 授予。 }
  if ALang = lgMermaidQuiet then
  begin
    { 短行夹紧（E3-T3 F34 姊妹项）：调用方给的都是完整 afford 行（长度 ≥ 标签），
      但截断行/空行会算出负长度尾 token（渲染侧区间溢出）——此处按行长夹紧，
      完整行的输出逐字节不变，短行退化为「标签色 + 尾文本」无越界。 }
    LLen := System.Length(ALine);
    LStart := kMermaidLabelBytes;
    if LStart > LLen then
      LStart := LLen;
    AddToken(Result, LN, 0, LStart, tkComment);
    if LStart < LLen then
      AddToken(Result, LN, LStart, LLen - LStart, tkText);
    SetLength(Result, LN);
    Exit;
  end;
  { R38：diff/markdown 首屏专用行判（升级面收敛；见各函数头注） }
  if ALang = lgDiff then
    Exit(TokenizeDiffLine(ALine));
  if ALang = lgMarkdown then
    Exit(TokenizeMdLine(ALine));
  LLen := System.Length(ALine);
  LPos := 1;
  { 注释起始符（语言相关） }
  while LPos <= LLen do
  begin
    LCh := ALine[LPos];
    { 注释 }
    LCommentCh := #0;
    case ALang of
      lgShell, lgPython, lgYaml, lgToml: if LCh = '#' then LCommentCh := '#';
      lgPascal:
        if (LCh = '/') and (LPos < LLen) and (ALine[LPos + 1] = '/') then
          LCommentCh := '/';
    else
      ; { 其余语言无行注释符 }
    end;
    if LCommentCh <> #0 then
    begin
      AddToken(Result, LN, LPos - 1, LLen - LPos + 1, tkComment);
      SetLength(Result, LN);
      Exit;
    end;
    { 字符串（单/双引号；Pascal 单引号） }
    if (LCh = '"') or (LCh = '''') then
    begin
      LInStr := LCh;
      LStart := LPos;
      Inc(LPos);
      while (LPos <= LLen) and (ALine[LPos] <> LInStr) do
      begin
        if ALine[LPos] = '\' then
          Inc(LPos);   { 转义跳过 }
        Inc(LPos);
      end;
      if LPos <= LLen then
        Inc(LPos);
      AddToken(Result, LN, LStart - 1, LPos - LStart, tkString);
      Continue;
    end;
    { 数字 }
    if ((LCh >= '0') and (LCh <= '9')) then
    begin
      LStart := LPos;
      while (LPos <= LLen) and IsWordCh(ALine[LPos]) do
        Inc(LPos);
      AddToken(Result, LN, LStart - 1, LPos - LStart, tkNumber);
      Continue;
    end;
    { 词（关键字/类型） }
    if IsWordCh(LCh) then
    begin
      LStart := LPos;
      while (LPos <= LLen) and IsWordCh(ALine[LPos]) do
        Inc(LPos);
      LWord := System.Copy(ALine, LStart, LPos - LStart);
      if IsKeyword(LWord, ALang) then
        LKind := tkKeyword
      else if (ALang = lgJSON) and
        ((LWord = 'true') or (LWord = 'false') or (LWord = 'null')) then
        LKind := tkType
      else if (ALang = lgToml) and TomlKeyFollows(ALine, LLen, LPos) then
        LKind := tkKeyword
      else
        LKind := tkText;
      AddToken(Result, LN, LStart - 1, LPos - LStart, LKind);
      Continue;
    end;
    { 操作符（紧凑标点串；Pascal := 等） }
    if (LCh = '=') or (LCh = ':') or (LCh = '<') or (LCh = '>') or
      (LCh = '+') or (LCh = '-') or (LCh = '*') or (LCh = '/') or
      (LCh = '&') or (LCh = '|') or (LCh = '!') or (LCh = '~') or
      (LCh = '%') or (LCh = '^') or (LCh = '@') or (LCh = '$') then
    begin
      LStart := LPos;
      while (LPos <= LLen) and
        ((ALine[LPos] = '=') or (ALine[LPos] = ':') or (ALine[LPos] = '<') or
         (ALine[LPos] = '>') or (ALine[LPos] = '+') or (ALine[LPos] = '-') or
         (ALine[LPos] = '*') or (ALine[LPos] = '/') or (ALine[LPos] = '&') or
         (ALine[LPos] = '|') or (ALine[LPos] = '!') or (ALine[LPos] = '~') or
         (ALine[LPos] = '%') or (ALine[LPos] = '^') or (ALine[LPos] = '@') or
         (ALine[LPos] = '$')) do
        Inc(LPos);
      AddToken(Result, LN, LStart - 1, LPos - LStart, tkOperator);
      Continue;
    end;
    { '#'：Pascal 字符码（'#13'/'#$0A'）/JSON 非法字节 → 单字节符号 token
      （对位 core TokenizePascal/JSON 的 1 字节 tkSymbol → 本域 tkOperator，
      首屏与升级面同色）；无语言上下文归文本。此前该字符在本循环里无归属
      分支、又被下方文本聚拢循环排除 → 零长 token + LPos 不前进 = 死循环
      （E3-T3 探针实测：10k 行夹具第 13 行 '16#1F' 令编辑后首屏挂死）。 }
    if LCh = '#' then
    begin
      if (ALang = lgPascal) or (ALang = lgJSON) then
        AddToken(Result, LN, LPos - 1, 1, tkOperator)
      else
        AddToken(Result, LN, LPos - 1, 1, tkText);
      Inc(LPos);
      Continue;
    end;
    { 其他（空白/标点）→ 文本，逐个聚拢 }
    LStart := LPos;
    while (LPos <= LLen) and not IsWordCh(ALine[LPos]) and
      (ALine[LPos] <> '"') and (ALine[LPos] <> '''') and (ALine[LPos] <> '#') and
      (ALine[LPos] <> '=') and (ALine[LPos] <> ':') and (ALine[LPos] <> '<') and
      (ALine[LPos] <> '>') and (ALine[LPos] <> '+') and (ALine[LPos] <> '-') and
      (ALine[LPos] <> '*') and (ALine[LPos] <> '/') and (ALine[LPos] <> '&') and
      (ALine[LPos] <> '|') and (ALine[LPos] <> '!') and (ALine[LPos] <> '~') and
      (ALine[LPos] <> '%') and (ALine[LPos] <> '^') and (ALine[LPos] <> '@') and
      (ALine[LPos] <> '$') and not ((ALine[LPos] >= '0') and (ALine[LPos] <= '9')) do
      Inc(LPos);
    if LPos = LStart then
      Inc(LPos); { 前进保证：上方未分类字符至少消费 1 字节——零长 token 会让
                   外层 while 原地打转；宁可多一个文本 token，不可挂死 }
    AddToken(Result, LN, LStart - 1, LPos - LStart, tkText);
  end;
  SetLength(Result, LN);
end;

end.
