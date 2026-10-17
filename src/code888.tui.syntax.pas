unit code888.tui.syntax;

{**
 * M13 S17a — 轻量语法引擎（UX.md §2）：语言检测 + 行级 token 流。
 *
 * 内置子集（无 C 绑定，留证 UX §2.2）：diff / shell / json / yaml / toml /
 * pascal / python。token = 字节区间 + 类型；高亮在 wrap 前（模型产行时合并进
 * TScrollbackViewLine.TokenRuns，S17b）。极性安全在主题层（SyntaxPalette）。
 *
 * 一期语言矩阵冻结（E-EDITOR2 T3，2026-10-16）：上列 7 语言 + markdown 围栏
 * 标记（围栏行经 DetectFenceLanguage 进语言态；markdown 本体不上色——core
 * 无现货，进反哺队列）。跨行策略：本单元逐行无状态（首屏近似）；块内保 /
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
    tkOperator); { 运算符 }

  TTuiToken = record
    ByteFrom, ByteLen: Integer;
    Kind: TTuiTokenKind;
  end;
  TTuiTokenArray = array of TTuiToken;

  { 语言 id（无序列化、无按序号索引——增删成员安全；顺序 = 一期矩阵序） }
  TLangId = (lgNone, lgDiff, lgShell, lgJSON, lgYaml, lgToml, lgPascal, lgPython,
    lgMermaidQuiet);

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
  if (L = 'diff') or (L = 'git-diff') then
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
    Result := lgPython;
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

{ 通用扫描：逐字节分类 → token（单引号/双引号字符串、注释、数字、词、操作符） }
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
    AddToken(Result, LN, 0, kMermaidLabelBytes, tkComment);
    AddToken(Result, LN, kMermaidLabelBytes, System.Length(ALine) - kMermaidLabelBytes,
      tkText);
    SetLength(Result, LN);
    Exit;
  end;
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
    AddToken(Result, LN, LStart - 1, LPos - LStart, tkText);
  end;
  SetLength(Result, LN);
end;

end.
