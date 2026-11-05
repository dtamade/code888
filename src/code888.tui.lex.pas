unit code888.tui.lex;

{**
 * T3.3 — 词法判据单源（纯函数、零分配、零 IO、无 UI 依赖）。
 *
 * 收敛前的重复：`syntax.IsWordCh`、`doc.EditorIsIdentChar`、
 * `complete.EditorIdentChar`/`EditorIdentStart` 四份同一谓词；三份临时扫描
 * 状态机（`complete.OpenParenAt` 的类型内枚举、`complete.EditorSignatureContext`
 * 的匿名枚举、`pair.EditorLineInLiteral` 的手写引号机）。本单元给出一份
 * 谓词 + 一份 `TTuiLexSpec` 参数化状态机，调用方只选表、不写规则。
 *
 * 三仓对照（AGENTS#3，结论 = 表驱动 + 单一引擎；逐条证据见
 * docs/reference-codebases.md）：
 * - codex：高亮由第三方语法定义库统一驱动（`tui/src/render/highlight.rs`），
 *   编辑器词边界另有 `WORD_SEPARATORS` 字符串表（`bottom_pane/textarea.rs`）
 *   ——同为表驱动，不手写第二套状态机。
 * - grok-build：pager 同用一份语法定义库（`xai-grok-pager`），语言规则
 *   只有一份。
 * - opencode：解析器 + query 配置（`packages/tui/src/parsers-config.ts`），
 *   规则外置、同一引擎消费。
 * 本单元=code888 侧的「表 + 单引擎」地基；T3.4 把语言表下沉 core 后，
 * 首帧 tokenizer 与升级面 highlighter 共用同一张表。
 *}

{$mode objfpc}{$H+}

interface

const
  { 定界符最长 4 字节（HTML/XML 的 `<!--` / `-->`）。 }
  TUI_LEX_DELIM_MAX = 4;
  { 每种语言至多：2 个行注释前缀、3 组块注释、2 种引号。 }
  TUI_LEX_LINE_MAX = 2;
  TUI_LEX_BLOCK_MAX = 3;
  TUI_LEX_QUOTE_MAX = 2;

type
  { 定界符（1..4 字节；Len = 0 表示未使用槽位）。 }
  TTuiLexDelim = record
    Chars: array[0..TUI_LEX_DELIM_MAX - 1] of AnsiChar;
    Len: Byte;
  end;

  { 语法规格表：字符串/注释/转义的全部语言差异都在这里，引擎不知语言。 }
  TTuiLexSpec = record
    LineComments: array[0..TUI_LEX_LINE_MAX - 1] of TTuiLexDelim;
    LineCount: Byte;
    BlockOpens: array[0..TUI_LEX_BLOCK_MAX - 1] of TTuiLexDelim;
    BlockCloses: array[0..TUI_LEX_BLOCK_MAX - 1] of TTuiLexDelim;
    BlockCount: Byte;
    Quotes: array[0..TUI_LEX_QUOTE_MAX - 1] of AnsiChar;
    QuoteCount: Byte;
    { #0 = 无转义字符（Pascal 只有双写）；否则该字节吞掉下一个字节。 }
    EscapeCh: AnsiChar;
    { 同引号双写 = 字面量内一个引号（Pascal `''`、SQL `''`）。 }
    DoubleQuoteEscape: Boolean;
  end;

  { 扫描状态：代码面 / 字符串内 / 行注释内 / 块注释内。 }
  TTuiLexKind = (lkCode, lkString, lkLineComment, lkBlockComment);

  TTuiLexState = record
    Kind: TTuiLexKind;
    { lkString 时打开的引号字节（关闭判定只认同一种引号）。 }
    Quote: AnsiChar;
    { lkBlockComment 时命中的块注释下标（`TTuiLexSpec.BlockCloses` 索引）。 }
    Block: Byte;
  end;

{ 标识符谓词（单源）：ASCII 词字符 = [A-Za-z0-9_]，起始 = [A-Za-z_]。
  UTF-8 多字节一律按分隔符处理（编辑器标识符面为 ASCII，与三仓 TUI
  行为一致；非 ASCII 内容仍走字素宽度面，不在此处拆字节）。 }
function TuiLexIsIdentChar(ACh: AnsiChar): Boolean; inline;
function TuiLexIsIdentStart(ACh: AnsiChar): Boolean; inline;

{ 语言参数表：调用方按语言选择，引擎零语言分支。 }
function TuiLexSpecPlain: TTuiLexSpec;      { 无注释无引号（纯文本） }
function TuiLexSpecPascal: TTuiLexSpec;     { // { } (* *) ' 双写 }
function TuiLexSpecCLike: TTuiLexSpec;      { // /* */ ' " 反斜杠转义 }
function TuiLexSpecHash: TTuiLexSpec;       { # 行注释 ' " 反斜杠转义 }
function TuiLexSpecSql: TTuiLexSpec;        { -- # /* */ ' 双写 }
function TuiLexSpecHtml: TTuiLexSpec;       { <!-- --> ' " }

function TuiLexStateInit: TTuiLexState; inline;

{ 单步推进（零分配）：判定 AP[APos]（0 基）是否属于代码面。
  True = 该位置是代码字节；False = 落在字符串/注释定界符或字面量内部。
  ANext = 下一次应检查的位置（跨过 1..4 字节定界符、转义对或双写对）；
  APos 越界或 AP = nil 时返回 False、ANext = APos（调用方可据此收敛）。 }
function TuiLexStep(AP: PAnsiChar; ALen, APos: Integer;
  const ASpec: TTuiLexSpec; var AState: TTuiLexState;
  out ANext: Integer): Boolean;

{ 区间扫描 [AFrom, ATo)（0 基字节偏移），返回结束时状态。
  AFrom < 0 → 0；ATo > ALen → ALen；AFrom >= ATo 时状态不变。 }
function TuiLexScanRange(AP: PAnsiChar; ALen, AFrom, ATo: Integer;
  const ASpec: TTuiLexSpec; var AState: TTuiLexState): TTuiLexKind;

{ 行前缀 [AFrom, ATo) 结束时是否仍在字面量/注释内（自动配对用：
  在字符串或注释里不补对，在已闭合的注释后正常补对）。 }
function TuiLexEndsInLiteral(AP: PAnsiChar; ALen, AFrom, ATo: Integer;
  const ASpec: TTuiLexSpec): Boolean;

implementation

function TuiLexIsIdentChar(ACh: AnsiChar): Boolean; inline;
begin
  Result := ((ACh >= 'a') and (ACh <= 'z')) or
    ((ACh >= 'A') and (ACh <= 'Z')) or
    ((ACh >= '0') and (ACh <= '9')) or (ACh = '_');
end;

function TuiLexIsIdentStart(ACh: AnsiChar): Boolean; inline;
begin
  Result := ((ACh >= 'a') and (ACh <= 'z')) or
    ((ACh >= 'A') and (ACh <= 'Z')) or (ACh = '_');
end;

function DelimOf(const AText: AnsiString): TTuiLexDelim;
var
  LI, LLen: Integer;
begin
  Result.Chars[0] := #0;
  Result.Chars[1] := #0;
  Result.Chars[2] := #0;
  Result.Chars[3] := #0;
  LLen := System.Length(AText);
  if LLen > TUI_LEX_DELIM_MAX then
    LLen := TUI_LEX_DELIM_MAX;
  for LI := 0 to LLen - 1 do
    Result.Chars[LI] := AText[LI + 1];
  Result.Len := Byte(LLen);
end;

function TuiLexSpecPlain: TTuiLexSpec;
begin
  Result := Default(TTuiLexSpec);
  Result.LineCount := 0;
  Result.BlockCount := 0;
  Result.QuoteCount := 0;
  Result.EscapeCh := #0;
  Result.DoubleQuoteEscape := False;
end;

function TuiLexSpecPascal: TTuiLexSpec;
begin
  Result := Default(TTuiLexSpec);
  Result.LineComments[0] := DelimOf('//');
  Result.LineCount := 1;
  Result.BlockOpens[0] := DelimOf('{');
  Result.BlockCloses[0] := DelimOf('}');
  Result.BlockOpens[1] := DelimOf('(*');
  Result.BlockCloses[1] := DelimOf('*)');
  Result.BlockCount := 2;
  Result.Quotes[0] := '''';
  Result.QuoteCount := 1;
  Result.EscapeCh := #0;
  Result.DoubleQuoteEscape := True;
end;

function TuiLexSpecCLike: TTuiLexSpec;
begin
  Result := Default(TTuiLexSpec);
  Result.LineComments[0] := DelimOf('//');
  Result.LineCount := 1;
  Result.BlockOpens[0] := DelimOf('/*');
  Result.BlockCloses[0] := DelimOf('*/');
  Result.BlockCount := 1;
  Result.Quotes[0] := '''';
  Result.Quotes[1] := '"';
  Result.QuoteCount := 2;
  Result.EscapeCh := '\';
  Result.DoubleQuoteEscape := False;
end;

function TuiLexSpecHash: TTuiLexSpec;
begin
  Result := Default(TTuiLexSpec);
  Result.LineComments[0] := DelimOf('#');
  Result.LineCount := 1;
  Result.BlockCount := 0;
  Result.Quotes[0] := '''';
  Result.Quotes[1] := '"';
  Result.QuoteCount := 2;
  Result.EscapeCh := '\';
  Result.DoubleQuoteEscape := False;
end;

function TuiLexSpecSql: TTuiLexSpec;
begin
  Result := Default(TTuiLexSpec);
  Result.LineComments[0] := DelimOf('--');
  Result.LineComments[1] := DelimOf('#');
  Result.LineCount := 2;
  Result.BlockOpens[0] := DelimOf('/*');
  Result.BlockCloses[0] := DelimOf('*/');
  Result.BlockCount := 1;
  Result.Quotes[0] := '''';
  Result.QuoteCount := 1;
  Result.EscapeCh := #0;
  Result.DoubleQuoteEscape := True;
end;

function TuiLexSpecHtml: TTuiLexSpec;
begin
  Result := Default(TTuiLexSpec);
  Result.LineCount := 0;
  Result.BlockOpens[0] := DelimOf('<!--');
  Result.BlockCloses[0] := DelimOf('-->');
  Result.BlockCount := 1;
  Result.Quotes[0] := '''';
  Result.Quotes[1] := '"';
  Result.QuoteCount := 2;
  Result.EscapeCh := #0;
  Result.DoubleQuoteEscape := False;
end;

function TuiLexStateInit: TTuiLexState; inline;
begin
  Result.Kind := lkCode;
  Result.Quote := #0;
  Result.Block := 0;
end;

function DelimAt(AP: PAnsiChar; ALen, APos: Integer;
  const ADelim: TTuiLexDelim): Boolean; inline;
var
  LI: Integer;
begin
  if (ADelim.Len = 0) or (APos < 0) or (APos + ADelim.Len > ALen) then
    Exit(False);
  for LI := 0 to ADelim.Len - 1 do
    if AP[APos + LI] <> ADelim.Chars[LI] then
      Exit(False);
  Result := True;
end;

function TuiLexStep(AP: PAnsiChar; ALen, APos: Integer;
  const ASpec: TTuiLexSpec; var AState: TTuiLexState;
  out ANext: Integer): Boolean;
var
  LCh: AnsiChar;
  LI: Integer;
begin
  ANext := APos;
  if (AP = nil) or (APos < 0) or (APos >= ALen) then
    Exit(False);
  LCh := AP[APos];
  case AState.Kind of
    lkString:
    begin
      if (ASpec.EscapeCh <> #0) and (LCh = ASpec.EscapeCh) then
      begin
        ANext := APos + 2;               { 转义吞掉下一个字节 }
        if ANext > ALen then
          ANext := ALen;
        Exit(False);
      end;
      if LCh = AState.Quote then
      begin
        if ASpec.DoubleQuoteEscape and (APos + 1 < ALen) and
          (AP[APos + 1] = AState.Quote) then
        begin
          ANext := APos + 2;             { 双写：仍是字面量内部 }
          Exit(False);
        end;
        AState.Kind := lkCode;
        AState.Quote := #0;
      end;
      ANext := APos + 1;
      Exit(False);
    end;
    lkLineComment:
    begin
      { 换行本身属于代码边界之后：状态回到代码面，字节仍算注释尾部。 }
      if LCh = #10 then
        AState.Kind := lkCode;
      ANext := APos + 1;
      Exit(False);
    end;
    lkBlockComment:
    begin
      if DelimAt(AP, ALen, APos, ASpec.BlockCloses[AState.Block]) then
      begin
        ANext := APos + ASpec.BlockCloses[AState.Block].Len;
        AState.Kind := lkCode;
        AState.Block := 0;
        Exit(False);
      end;
      ANext := APos + 1;
      Exit(False);
    end;
  else
    { lkCode：行注释 → 块注释 → 引号（长定界符优先，故注释先于引号）。 }
    for LI := 0 to Integer(ASpec.LineCount) - 1 do
      if DelimAt(AP, ALen, APos, ASpec.LineComments[LI]) then
      begin
        AState.Kind := lkLineComment;
        ANext := APos + ASpec.LineComments[LI].Len;
        Exit(False);
      end;
    for LI := 0 to Integer(ASpec.BlockCount) - 1 do
      if DelimAt(AP, ALen, APos, ASpec.BlockOpens[LI]) then
      begin
        AState.Kind := lkBlockComment;
        AState.Block := Byte(LI);
        ANext := APos + ASpec.BlockOpens[LI].Len;
        Exit(False);
      end;
    for LI := 0 to Integer(ASpec.QuoteCount) - 1 do
      if LCh = ASpec.Quotes[LI] then
      begin
        AState.Kind := lkString;
        AState.Quote := LCh;
        ANext := APos + 1;
        Exit(False);
      end;
    ANext := APos + 1;
    Exit(True);
  end;
end;

function TuiLexScanRange(AP: PAnsiChar; ALen, AFrom, ATo: Integer;
  const ASpec: TTuiLexSpec; var AState: TTuiLexState): TTuiLexKind;
var
  LPos, LNext: Integer;
begin
  if AFrom < 0 then
    AFrom := 0;
  if ATo > ALen then
    ATo := ALen;
  LPos := AFrom;
  while LPos < ATo do
  begin
    TuiLexStep(AP, ALen, LPos, ASpec, AState, LNext);
    if LNext <= LPos then
      Inc(LPos)
    else
      LPos := LNext;
  end;
  Result := AState.Kind;
end;

function TuiLexEndsInLiteral(AP: PAnsiChar; ALen, AFrom, ATo: Integer;
  const ASpec: TTuiLexSpec): Boolean;
var
  LState: TTuiLexState;
begin
  LState := TuiLexStateInit;
  Result := TuiLexScanRange(AP, ALen, AFrom, ATo, ASpec, LState) <> lkCode;
end;

end.
