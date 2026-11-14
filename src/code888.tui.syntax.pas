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
 * 升级面对位 core 真引擎（逐行语义见 TokenizeDiffLineInto/TokenizeMdLineInto 头注）。
 * 跨行策略：本单元逐行无状态（首屏近似）；块内保 /
 * 跨块不保由文档域升级面承担（code888.tui.editor.highlight 头注）。
 * yaml 不借 toml 引擎（`key =` 与 `key:` 语义不同；错位裁决书面行见
 * code888.tui.editor.highlight.EditorHighlighterFor）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.lex,
  nextpas.core.tui.langspec,
  nextpas.core.tui.widget.syntax;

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

  { Into 面 token 视图（E3-T3）：与 `TTuiToken` **同布局**（别名，不另立第二份
    结构——Move 可整段搬运，9 值词表单源）。`PTuiTokenSpan` 指向调用方缓冲
    （栈或服务池），供 `TokenizeLineInto` 零分配填充。 }
  TTuiTokenSpan = TTuiToken;
  PTuiTokenSpan = ^TTuiToken;

  { 语言 id（无序列化、无按序号索引——增删成员安全；顺序 = 一期矩阵序）
    lgFenceLine = E3-T8 围栏行（``` 行）专用着色 id：与 lgMermaidQuiet 同属
    「渲染授予」的显示语言（不是内容语言），由 render 的围栏行判定授予，
    升级面不使用（COB 消费者按 HasUpgrade 语言现货过滤）。 }
  TLangId = (lgNone, lgDiff, lgShell, lgJSON, lgYaml, lgToml, lgPascal, lgPython,
    lgMarkdown, lgMermaidQuiet, lgFenceLine,
    { T3.4：16 语言覆盖——新 8 语言追加在末尾（既有成员序不变）。 }
    lgC, lgCpp, lgRust, lgGo, lgJavaScript, lgTypeScript, lgSql, lgHtml);

const
  { 刀 39：mermaid affordance 行标签字节长（'◇ mermaid' = 3+1+7）。
    与 scrollback.kAffordRow 前缀同步——改动须两侧同改（显示列 9，
    按钮起始列 = 9 + gap 3 = 12，见 scrollback.kAffordButtCol；单源 CODE888_TUI_SYNTAX_MERMAID_LABEL_BYTES）。 }
  kMermaidLabelBytes = CODE888_TUI_SYNTAX_MERMAID_LABEL_BYTES;

{ 围栏检测：```lang 首行 → 语言（无 → lgNone） }
function DetectFenceLanguage(const AFirstLine: string): TLangId;

{ 围栏标记行判定（零分配 P 面）：行首可空、随后三反引号即真。与
  `DetectFenceLanguage` 同一标记口径——编辑器逐行可见化复用，
  scrollback 的围栏状态机亦以此为准。 }
function IsFenceMarkerLineP(AP: PAnsiChar; ALen: Integer): Boolean;

{ 工具/文件名检测（UX §2.2：bash→shell，read/write *.json→json，git diff→diff） }
function DetectLanguageByTool(const AToolName, AFileName: string): TLangId;

{ T3.4：app 语言 id ↔ core 语言规格 id 的唯一映射（两阶段共用的表）。 }
function TuiCoreLang(ALang: TLangId): TTuiLangId;
function TuiLangOfCore(AId: TTuiLangId): TLangId;

{ T4.4：注释切换定界符（表单源 = core `tui.langspec`）。
  ALine=True 取行注释前缀（AClose 恒 ''）；False 取块注释对（表内
  BlockOpen/Close，缺省回退 CommentToggleOpen/Close，覆盖 markdown 的
  `<!-- -->`）。该语言无此类注释 → False 且两参置空。 }
function TuiCommentDelims(ALang: TLangId; ALine: Boolean;
  out AOpen, AClose: string): Boolean;

{ 行 token 化（每行独立、无跨行状态——首屏近似；跨行字符串不做——流式
  行级语义。块内保 / 跨块不保由升级面承担，见 editor.highlight 头注）。
  本函数是 `TokenizeLineInto` 的字符串面薄包装（栈缓冲 + 超帽精确重放），
  逐字节等价；渲染热路径走 Into 面（零分配）。 }
function TokenizeLine(const ALine: string; ALang: TLangId): TTuiTokenArray;

{ 行 token 化（P 面单源，**零分配**）：`AP[0..ALen-1]` 为行字节（不含行尾符；
  ALen = 0 时 AP 可为 nil）。token 写入 `AOut[0..ACap-1]`，返回写入个数；
  `ANeeded` = 完整 token 数——超帽时只计数不写（按 ANeeded 精确重放即可拿全，
  输出永不截断）。`ByteFrom` 0 基字节偏移、`ByteLen` 字节长（与 `TokenizeLine`
  同域）。 }
function TokenizeLineInto(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer): Integer;

{ 关键字集合 }
function LangName(ALang: TLangId): string;

implementation

uses
  nextpas.core.text.conv;

function TuiCoreLang(ALang: TLangId): TTuiLangId;
begin
  case ALang of
    lgPascal: Result := tlPascal;
    lgC: Result := tlC;
    lgCpp: Result := tlCpp;
    lgRust: Result := tlRust;
    lgGo: Result := tlGo;
    lgJavaScript: Result := tlJavaScript;
    lgTypeScript: Result := tlTypeScript;
    lgPython: Result := tlPython;
    lgShell: Result := tlShell;
    lgJSON: Result := tlJson;
    lgYaml: Result := tlYaml;
    lgToml: Result := tlToml;
    lgSql: Result := tlSql;
    lgHtml: Result := tlHtml;
    lgMarkdown: Result := tlMarkdown;
    lgDiff: Result := tlDiff;
  else
    Result := tlNone;
  end;
end;

function TuiLangOfCore(AId: TTuiLangId): TLangId;
begin
  case AId of
    tlPascal: Result := lgPascal;
    tlC: Result := lgC;
    tlCpp: Result := lgCpp;
    tlRust: Result := lgRust;
    tlGo: Result := lgGo;
    tlJavaScript: Result := lgJavaScript;
    tlTypeScript: Result := lgTypeScript;
    tlPython: Result := lgPython;
    tlShell: Result := lgShell;
    tlJson: Result := lgJSON;
    tlYaml: Result := lgYaml;
    tlToml: Result := lgToml;
    tlSql: Result := lgSql;
    tlHtml: Result := lgHtml;
    tlMarkdown: Result := lgMarkdown;
    tlDiff: Result := lgDiff;
  else
    Result := lgNone;
  end;
end;

function LangName(ALang: TLangId): string;
var
  LC: TTuiLangId;
begin
  { T3.4：规范名单源 = core 语言表（大小写与别名不在 app 侧复写）。 }
  LC := TuiCoreLang(ALang);
  if LC = tlNone then
    Exit('');
  Result := TuiLangSpec(LC)^.Name;
end;

function IsFenceMarkerLineP(AP: PAnsiChar; ALen: Integer): Boolean;
var
  LI: Integer;
begin
  Result := False;
  if (AP = nil) or (ALen < 3) then
    Exit;
  LI := 0;
  while (LI < ALen) and (AP[LI] = ' ') do
    Inc(LI);
  Result := (ALen - LI >= 3) and (AP[LI] = '`') and (AP[LI + 1] = '`') and
    (AP[LI + 2] = '`');
end;

function DetectFenceLanguage(const AFirstLine: string): TLangId;
var
  LTrim: string;
  L: string;
  I: Integer;
begin
  Result := lgNone;
  if not IsFenceMarkerLineP(PAnsiChar(AFirstLine), System.Length(AFirstLine)) then
    Exit;
  LTrim := AFirstLine;
  I := 1;
  while (I <= System.Length(LTrim)) and (LTrim[I] = ' ') do
    Inc(I);
  LTrim := System.Copy(LTrim, I, 60);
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
  { T3.4：围栏别名表单源 = core 语言表；'git-diff' 是本仓渲染惯例的别名，
    core 表外补一条（其余别名/大小写折叠全在 core）。 }
  Result := TuiLangOfCore(TuiLangIdOfFence(L));
  if (Result = lgNone) and (L = 'git-diff') then
    Result := lgDiff;
end;

function DetectLanguageByTool(const AToolName, AFileName: string): TLangId;
var
  LT: string;
begin
  Result := lgNone;
  LT := LowerCase(AToolName);
  if LT = 'bash' then
    Exit(lgShell);
  if (LT = 'read') or (LT = 'write') or (LT = 'edit') then
  begin
    { T3.4：扩展名表单源 = core 语言表（16 语言 + 路径/多点/大小写处理）。 }
    Exit(TuiLangOfCore(TuiLangIdOfExtension(AFileName)));
  end;
  if (LT = 'git') then
    Exit(lgDiff);
end;

{ ===== E3-T3 W1：行 token 化单源（P/Len 面，零分配） =====
  本单元全部行 token 化实现都在 P/Len 面：`AP[0..ALen-1]` 即行字节（不含
  行尾符；ALen = 0 时 AP 可为 nil），token 经 `SinkPush` 写入调用方缓冲——
  不分配行字符串、不分配 token 数组。字符串面 `TokenizeLine` 是薄包装
  （栈缓冲 + 超帽精确重放），对外行为逐字节不变。 }

type
  { 输出汇：满帽只计数不写。`Written` = 实际写入数、`Needed` = 完整 token 数；
    超帽时调用方按 `Needed` 精确重放即可拿全（输出永不截断）。 }
  TTuiTokSink = record
    Out: PTuiTokenSpan;
    Cap: Integer;
    Written: Integer;
    Needed: Integer;
  end;

{ 入流一个 token（空区间不入流——同旧 `AddToken` 判据；超帽只计数不写） }
procedure SinkPush(var S: TTuiTokSink; AFrom, ALen: Integer;
  AKind: TTuiTokenKind); inline;
begin
  if ALen <= 0 then
    Exit;
  Inc(S.Needed);
  if S.Written >= S.Cap then
    Exit;
  S.Out[S.Written].ByteFrom := AFrom;
  S.Out[S.Written].ByteLen := ALen;
  S.Out[S.Written].Kind := AKind;
  Inc(S.Written);
end;

{ 字节区段 ≡ 字面串（AFrom 为 1-based 列；逐字节、大小写敏感） }
function PEqSpanLit(AP: PAnsiChar; AFrom, ALen: Integer;
  const ALit: string): Boolean;
var
  I: Integer;
begin
  if System.Length(ALit) <> ALen then
    Exit(False);
  for I := 1 to ALen do
    if AP[AFrom + I - 2] <> ALit[I] then
      Exit(False);
  Result := True;
end;

{ 关键字判断（T3.4：表单源 = core 语言表；app 不持任何关键字副本）。
  AFrom 为 1-based 列。 }
function IsKeywordP(AP: PAnsiChar; AFrom, ALen: Integer;
  ALang: TLangId): Boolean;
begin
  if (AP = nil) or (ALen <= 0) then
    Exit(False);
  Result := TuiLangIsKeywordP(TuiCoreLang(ALang), AP + (AFrom - 1), ALen);
end;

{ 词字符谓词单源（T3.3）：`code888.tui.lex.TuiLexIsIdentChar`。 }
{ 操作符字符（紧凑标点串；Pascal := 等）。原实现入口判与 run 扫描各写一份
  16 字面量表，W1 上提单源（同集合，逐字节等价） }
function IsOpCh(C: AnsiChar): Boolean; inline;
begin
  Result := (C = '=') or (C = ':') or (C = '<') or (C = '>') or (C = '+') or
    (C = '-') or (C = '*') or (C = '/') or (C = '&') or (C = '|') or
    (C = '!') or (C = '~') or (C = '%') or (C = '^') or (C = '@') or (C = '$');
end;

{ TOML 键判定：词后跳空格/制表遇 '=' 即键名（镜像 core `cdToml` 同判据，
  首屏与升级对同一行判键一致）。YAML 不适用（'key:' 冒号语义）——
  错位裁决见 editor.highlight.EditorHighlighterFor 书面行。 }
function TomlKeyFollowsP(AP: PAnsiChar; ALen, AFrom: Integer): Boolean;
var
  I: Integer;
begin
  I := AFrom;
  while (I <= ALen) and ((AP[I - 1] = ' ') or (AP[I - 1] = #9)) do
    Inc(I);
  Result := (I <= ALen) and (AP[I - 1] = '=');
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
function LineHasPrefixP(AP: PAnsiChar; ALen: Integer;
  const APrefix: string): Boolean;
begin
  Result := (System.Length(APrefix) <= ALen) and
    PEqSpanLit(AP, 1, System.Length(APrefix), APrefix);
end;

function LineHasAnyPrefixP(AP: PAnsiChar; ALen: Integer;
  const APrefixes: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(APrefixes) do
    if LineHasPrefixP(AP, ALen, APrefixes[I]) then
      Exit(True);
  Result := False;
end;

procedure TokenizeDiffLineInto(AP: PAnsiChar; ALen: Integer; var S: TTuiTokSink);
var
  LI, LJ: Integer;
begin
  if ALen = 0 then
    Exit;
  if LineHasAnyPrefixP(AP, ALen, ['diff --git', 'diff --cc', 'diff --combined']) then
    SinkPush(S, 0, ALen, tkType)
  else if (ALen >= 2) and (AP[0] = '@') and (AP[1] = '@') then
  begin
    { hunk 头：闭合 `@@` 本体 tkType、其后段节标题 tkComment（core
      DiffFindHunkClose 同判：自第 3 列起找 `@@` 对；未闭合整行 tkType） }
    LJ := 3;
    while (LJ < ALen) and not ((AP[LJ - 1] = '@') and (AP[LJ] = '@')) do
      Inc(LJ);
    if LJ < ALen then
    begin
      SinkPush(S, 0, LJ + 1, tkType);
      LI := LJ + 2;
      while (LI <= ALen) and ((AP[LI - 1] = ' ') or (AP[LI - 1] = #9)) do
        Inc(LI);
      if LI <= ALen then
        SinkPush(S, LI - 1, ALen - LI + 1, tkComment);
    end
    else
      SinkPush(S, 0, ALen, tkType);
  end
  else if (ALen >= 3) and (AP[0] = '-') and (AP[1] = '-') and (AP[2] = '-') and
    ((ALen = 3) or (AP[3] = ' ')) then
    SinkPush(S, 0, ALen, tkType)      { --- a/x 路径行 }
  else if (ALen >= 3) and (AP[0] = '+') and (AP[1] = '+') and (AP[2] = '+') and
    ((ALen = 3) or (AP[3] = ' ')) then
    SinkPush(S, 0, ALen, tkType)      { +++ b/x 路径行 }
  else if LineHasAnyPrefixP(AP, ALen,
    ['<<<<<<<', '|||||||', '=======', '>>>>>>>']) then
    SinkPush(S, 0, ALen, tkType)      { 冲突标记 }
  else if LineHasAnyPrefixP(AP, ALen, ['index ', 'old mode ', 'new mode ',
    'new file mode ', 'deleted file mode ', 'similarity index ',
    'dissimilarity index ', 'rename from ', 'rename to ', 'copy from ',
    'copy to ', 'Binary files ', 'GIT binary patch', '\ No newline', '-- ']) then
    SinkPush(S, 0, ALen, tkComment)   { 从属元数据（core 同表） }
  else if AP[0] = '+' then
    SinkPush(S, 0, ALen, tkAdded)
  else if AP[0] = '-' then
    SinkPush(S, 0, ALen, tkRemoved)
  else if AP[0] = '\' then
    SinkPush(S, 0, ALen, tkComment)
  else
    ; { 上下文行（' ' 前缀）/ 其余：无 token（行基础色，core hunk 内同判） }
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
function MdRunLenP(AP: PAnsiChar; ALen, AFrom: Integer; ACh: AnsiChar): Integer;
var
  LI: Integer;
begin
  LI := AFrom;
  while (LI <= ALen) and (AP[LI - 1] = ACh) do
    Inc(LI);
  Result := LI - AFrom;
end;

{ 行首空格数（≤3、≤ALen；≡ 引用/围栏/列表的缩进钳制口径） }
function MdIndentOfP(AP: PAnsiChar; ALen: Integer): Integer;
begin
  Result := 0;
  while (Result < ALen) and (Result < 3) and (AP[Result] = ' ') do
    Inc(Result);
end;

{ 整行「单字符重复」族（分隔线 / setext 下划线）：≤3 列缩进后只含 ACh、
  空格、Tab，且该字符 ≥ AMin 个（core MdIsRuleLine 同判） }
function MdIsRuleLineP(AP: PAnsiChar; ALen: Integer; ACh: AnsiChar;
  AMin: Integer): Boolean;
var
  LI, LIndent, LRun: Integer;
begin
  LIndent := MdIndentOfP(AP, ALen);
  LRun := 0;
  LI := LIndent + 1;
  while LI <= ALen do
  begin
    if AP[LI - 1] = ACh then
      Inc(LRun)
    else if (AP[LI - 1] <> ' ') and (AP[LI - 1] <> #9) then
      Exit(False);
    Inc(LI);
  end;
  Result := LRun >= AMin;
end;

{ ATX 标题标记（core MdAtxMarker 同判）：≤3 缩进 + 1..6 个 `#` + 行尾/空格/
  Tab（第 7 个 `#` 连排即非标题）。命中返回 run 长，AMarkCol/ATextCol 出参
  为标记列与首内容列（1-based；未命中归零/归 1） }
function MdAtxMarkerP(AP: PAnsiChar; ALen: Integer; out AMarkCol,
  ATextCol: Integer): Integer;
var
  LI, LHash: Integer;
begin
  Result := 0;
  AMarkCol := 1;
  ATextCol := 1;
  LI := MdIndentOfP(AP, ALen);
  LHash := 0;
  while (LI + LHash < ALen) and (AP[LI + LHash] = '#') and (LHash < 6) do
    Inc(LHash);
  if LHash = 0 then
    Exit;
  { 第 7 个 # 连排 = 不是标题 }
  if (LI + LHash < ALen) and (AP[LI + LHash] = '#') then
    Exit;
  if (LI + LHash < ALen) and (AP[LI + LHash] <> ' ') and
    (AP[LI + LHash] <> #9) then
    Exit;
  AMarkCol := LI + 1;
  ATextCol := LI + LHash + 1;
  Result := LHash;
end;

{ 列表标记（core MdListMarker 同判）：≤3 缩进 + (`-`/`*`/`+` 后随空格或
  行尾) 或 (1..9 位数字 + '.'/')' + 空格或行尾；分隔符只认空格（Tab 不算，
  core 同）。命中返回 True；ACol=标记起始列、ANumLen=编号位数（bullet 为
  0）、AMarkLen=标记总字节长 }
function MdListMarkerP(AP: PAnsiChar; ALen: Integer; out ACol, ANumLen,
  AMarkLen: Integer): Boolean;
var
  LIndent, LI: Integer;
begin
  Result := False;
  ACol := 1;
  ANumLen := 0;
  AMarkLen := 0;
  LIndent := MdIndentOfP(AP, ALen);
  if LIndent >= ALen then
    Exit;
  ACol := LIndent + 1;
  if (AP[LIndent] = '-') or (AP[LIndent] = '*') or (AP[LIndent] = '+') then
  begin
    if (LIndent + 1 >= ALen) or (AP[LIndent + 1] = ' ') then
    begin
      AMarkLen := 1;
      Exit(True);
    end;
    Exit;
  end;
  if not ((AP[LIndent] >= '0') and (AP[LIndent] <= '9')) then
    Exit;
  LI := LIndent;
  while (LI < ALen) and (AP[LI] >= '0') and (AP[LI] <= '9') and
    (LI - LIndent < 9) do
    Inc(LI);
  if (LI < ALen) and ((AP[LI] = '.') or (AP[LI] = ')')) and
    ((LI + 1 >= ALen) or (AP[LI + 1] = ' ')) then
  begin
    ANumLen := LI - LIndent;
    AMarkLen := ANumLen + 1;
    Result := True;
  end;
end;

procedure TokenizeMdLineInto(AP: PAnsiChar; ALen: Integer; var S: TTuiTokSink);
var
  LI, LJ, LIndent, LFenceLen, LAtxRun, LMarkCol, LTextCol,
    LNumLen, LMarkLen: Integer;
  LC: AnsiChar;
  LIsFence: Boolean;
begin
  if ALen = 0 then
    Exit;
  { ① 围栏开启形（core ② 同判）：反引号围栏 info 含反引号即非围栏，落后续判 }
  LIndent := MdIndentOfP(AP, ALen);
  if (LIndent < ALen) and ((AP[LIndent] = '`') or (AP[LIndent] = '~')) then
  begin
    LC := AP[LIndent];
    LFenceLen := MdRunLenP(AP, ALen, LIndent + 1, LC);
    if LFenceLen >= 3 then
    begin
      LIsFence := True;
      if LC = '`' then
      begin
        LI := LIndent + LFenceLen + 1;
        while LI <= ALen do
        begin
          if AP[LI - 1] = '`' then
          begin
            LIsFence := False;
            Break;
          end;
          Inc(LI);
        end;
      end;
      if LIsFence then
      begin
        SinkPush(S, LIndent, LFenceLen, tkType);
        LI := LIndent + LFenceLen + 1;
        while (LI <= ALen) and ((AP[LI - 1] = ' ') or (AP[LI - 1] = #9)) do
          Inc(LI);
        if LI <= ALen then
          SinkPush(S, LI - 1, ALen - LI + 1, tkKeyword);
        Exit;
      end;
    end;
  end;
  { ② 分隔线 / setext 下划线（core ③ 同判）→ 整行 tkType }
  if MdIsRuleLineP(AP, ALen, '-', 3) or MdIsRuleLineP(AP, ALen, '*', 3) or
    MdIsRuleLineP(AP, ALen, '_', 3) or MdIsRuleLineP(AP, ALen, '=', 1) then
  begin
    SinkPush(S, 0, ALen, tkType);
    Exit;
  end;
  { ③ ATX 标题：`#` run tkOperator（core tkSymbol）+ 标题文本 tkKeyword }
  LAtxRun := MdAtxMarkerP(AP, ALen, LMarkCol, LTextCol);
  if LAtxRun > 0 then
  begin
    SinkPush(S, LMarkCol - 1, LAtxRun, tkOperator);
    while (LTextCol <= ALen) and ((AP[LTextCol - 1] = ' ') or
      (AP[LTextCol - 1] = #9)) do
      Inc(LTextCol);
    if LTextCol <= ALen then
      SinkPush(S, LTextCol - 1, ALen - LTextCol + 1, tkKeyword);
    Exit;
  end;
  { ④ 引用：逐 `>` tkOperator + 内容 tkComment（core ⑤ 同判） }
  LI := MdIndentOfP(AP, ALen);
  if (LI < ALen) and (AP[LI] = '>') then
  begin
    while (LI < ALen) and (AP[LI] = '>') do
    begin
      SinkPush(S, LI, 1, tkOperator);
      Inc(LI);
      if (LI < ALen) and ((AP[LI] = ' ') or (AP[LI] = #9)) then
        Inc(LI);
    end;
    if LI < ALen then
      SinkPush(S, LI, ALen - LI, tkComment);
    Exit;
  end;
  { ⑤ 列表标记 + 任务框；标记后余文整行 tkText（行内扫描留升级面） }
  if MdListMarkerP(AP, ALen, LMarkCol, LNumLen, LMarkLen) then
  begin
    if LNumLen > 0 then
    begin
      SinkPush(S, LMarkCol - 1, LNumLen, tkNumber);
      SinkPush(S, LMarkCol + LNumLen - 1, 1, tkOperator);
    end
    else
      SinkPush(S, LMarkCol - 1, 1, tkOperator);
    LI := LMarkCol + LMarkLen;
    if (LI <= ALen) and (AP[LI - 1] = ' ') then
    begin
      LJ := LI + 1;
      if (LJ + 2 <= ALen) and (AP[LJ - 1] = '[') and (AP[LJ + 1] = ']') and
        ((AP[LJ] = ' ') or (AP[LJ] = 'x') or (AP[LJ] = 'X')) then
      begin
        if AP[LJ] = ' ' then
          SinkPush(S, LJ - 1, 3, tkOperator)
        else
          SinkPush(S, LJ - 1, 3, tkKeyword);
        LI := LJ + 3;
      end;
    end;
    if LI <= ALen then
      SinkPush(S, LI - 1, ALen - LI + 1, tkText);
    Exit;
  end;
  { ⑥ 其余行：整行 tkText（覆盖性质：非空行必有 token） }
  SinkPush(S, 0, ALen, tkText);
end;

{ 通用扫描：逐字节分类 → token（单引号/双引号字符串、注释、数字、词、操作符）。
  **终止性契约**：外层扫描每个分支都保证 LPos 前进 ≥1 字节、token 长度 ≥1——
  任何新字符类未归类时会落到文本聚拢分支的前进保证上（退化为文本色），
  绝不原地打转（F34：'#' 曾令未分类字符零长 token 死循环）。 }
function TuiCommentDelims(ALang: TLangId; ALine: Boolean;
  out AOpen, AClose: string): Boolean;
var
  LSpec: PTuiLangSpec;
begin
  AOpen := '';
  AClose := '';
  LSpec := TuiLangSpec(TuiCoreLang(ALang));
  if ALine then
  begin
    AOpen := LSpec^.LineComment;
    Result := AOpen <> '';
    Exit;
  end;
  AOpen := LSpec^.BlockOpen;
  AClose := LSpec^.BlockClose;
  if AOpen = '' then
  begin
    AOpen := LSpec^.CommentToggleOpen;
    AClose := LSpec^.CommentToggleClose;
  end;
  Result := (AOpen <> '') and (AClose <> '');
end;

{ T3.4：表驱动高亮器按语言缓存（每语言一个实例，进程内复用）。
  高亮器本身无跨行实例状态（行状态由调用方 TLineState 传入），故共享安全；
  首屏热路径每行创建接口对象会在零分配门里直接红（见 test_tui_syntax 的
  `Into 面整轮 0 次堆分配`）。未知语言返回 nil。 }
var
  GSpecHighlighter: array[TLangId] of IHighlighter;

function SpecHighlighter(ALang: TLangId): IHighlighter;
begin
  if GSpecHighlighter[ALang] = nil then
    { core `029b5e8475` 删除了 NewLangSpecHighlighter 工厂（只扫了 core
      内部引用，本仓是唯一消费者）；直接构造表驱动高亮器，同一实现。 }
    GSpecHighlighter[ALang] :=
      TTuiLangSpecHighlighter.Create(TuiCoreLang(ALang));
  Result := GSpecHighlighter[ALang];
end;

{ T3.4：8 个新语言的首帧行级 token 化直接消费 core 表驱动高亮器
  （与升级面同一引擎同一张表）。core token 1-based Start → app 0-based
  ByteFrom；kind 序数两套枚举在 0..8 一一对应（app tkType↔core tkDirective、
  app tkOperator↔core tkSymbol），故按序转写。 }
procedure TokenizeSpecLineInto(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
  var S: TTuiTokSink);
var
  LHL: IHighlighter;
  LState, LOut: TLineState;
  LBuf: array[0..255] of TToken;
  LDyn: array of TToken;
  LN, LI: Integer;
begin
  LHL := SpecHighlighter(ALang);
  if LHL = nil then
    Exit;
  LState := Default(TLineState);
  LN := LHL.TokenizeLine(AP, ALen, LState, LOut, @LBuf[0], 256);
  if LN > 256 then
  begin
    { 超帽：按 Needed 精确重放（与字符串面同一策略，输出永不截断）。 }
    System.SetLength(LDyn, LN);
    LState := Default(TLineState);
    LN := LHL.TokenizeLine(AP, ALen, LState, LOut, @LDyn[0], LN);
    for LI := 0 to LN - 1 do
      SinkPush(S, LDyn[LI].Start - 1, LDyn[LI].Len,
        TTuiTokenKind(Ord(LDyn[LI].Kind)));
    Exit;
  end;
  for LI := 0 to LN - 1 do
    SinkPush(S, LBuf[LI].Start - 1, LBuf[LI].Len,
      TTuiTokenKind(Ord(LBuf[LI].Kind)));
end;

function TokenizeLineInto(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer): Integer;
var
  S: TTuiTokSink;
  LPos, LStart: Integer;
  LCh: AnsiChar;
  LKind: TTuiTokenKind;
  LInStr: AnsiChar;
  LCommentCh: Char;
begin
  S.Out := AOut;
  S.Cap := ACap;
  S.Written := 0;
  S.Needed := 0;
  { 刀 39：mermaid affordance 行弱化（锚 grok mermaid_content.rs 标签
    gray_dim / media.rs paint_diagram_affordances 前景）——'◇ mermaid'
    标签 → tkComment（主题 Dim），gap + [Copy Source] → tkText（块基础色）。
    Lang 由 render.RenderSel 按 TuiIsMermaidAffordRow 授予。 }
  if ALang = lgMermaidQuiet then
  begin
    { 短行夹紧（E3-T3 F34 姊妹项）：调用方给的都是完整 afford 行（长度 ≥ 标签），
      但截断行/空行会算出负长度尾 token（渲染侧区间溢出）——此处按行长夹紧，
      完整行的输出逐字节不变，短行退化为「标签色 + 尾文本」无越界。 }
    LStart := kMermaidLabelBytes;
    if LStart > ALen then
      LStart := ALen;
    SinkPush(S, 0, LStart, tkComment);
    if LStart < ALen then
      SinkPush(S, LStart, ALen - LStart, tkText);
    ANeeded := S.Needed;
    Result := S.Written;
    Exit;
  end;
  { E3-T8 围栏行（``` 行语言名可见化）：标记 / 语言名 / 尾注三段着色。
    检测单源仍是 DetectFenceLanguage——本分支只着色，不做第二套围栏解析。 }
  if ALang = lgFenceLine then
  begin
    LStart := 0;
    while (LStart < ALen) and (AP[LStart] = ' ') do
      Inc(LStart);
    LPos := LStart + 3;                  { 标记 = 3 个反引号（行长处夹紧） }
    if LPos > ALen then
      LPos := ALen;
    if LPos > LStart then
      SinkPush(S, LStart, LPos - LStart, tkOperator);
    LStart := LPos;
    while (LStart < ALen) and (AP[LStart] = ' ') do
      Inc(LStart);
    LPos := LStart;
    while (LPos < ALen) and (AP[LPos] <> ' ') do
      Inc(LPos);
    if LPos > LStart then
      SinkPush(S, LStart, LPos - LStart, tkType);
    if LPos < ALen then
      SinkPush(S, LPos, ALen - LPos, tkText);
    ANeeded := S.Needed;
    Result := S.Written;
    Exit;
  end;
  { R38：diff/markdown 首屏专用行判（升级面收敛；见各函数头注） }
  if ALang = lgDiff then
  begin
    TokenizeDiffLineInto(AP, ALen, S);
    ANeeded := S.Needed;
    Result := S.Written;
    Exit;
  end;
  if ALang = lgMarkdown then
  begin
    TokenizeMdLineInto(AP, ALen, S);
    ANeeded := S.Needed;
    Result := S.Written;
    Exit;
  end;
  { T3.4：新 8 语言走 core 表驱动引擎（规则与升级面同一张表）。 }
  case ALang of
    lgC, lgCpp, lgRust, lgGo, lgJavaScript, lgTypeScript, lgSql, lgHtml:
    begin
      TokenizeSpecLineInto(AP, ALen, ALang, S);
      ANeeded := S.Needed;
      Result := S.Written;
      Exit;
    end;
  else
    ;
  end;
  LPos := 1;
  while LPos <= ALen do
  begin
    LCh := AP[LPos - 1];
    { 注释 }
    LCommentCh := #0;
    case ALang of
      lgShell, lgPython, lgYaml, lgToml: if LCh = '#' then LCommentCh := '#';
      lgPascal:
        if (LCh = '/') and (LPos < ALen) and (AP[LPos] = '/') then
          LCommentCh := '/';
    else
      ; { 其余语言无行注释符 }
    end;
    if LCommentCh <> #0 then
    begin
      SinkPush(S, LPos - 1, ALen - LPos + 1, tkComment);
      Break;
    end;
    { 字符串（单/双引号；Pascal 单引号） }
    if (LCh = '"') or (LCh = '''') then
    begin
      LInStr := LCh;
      LStart := LPos;
      Inc(LPos);
      while (LPos <= ALen) and (AP[LPos - 1] <> LInStr) do
      begin
        if AP[LPos - 1] = '\' then
          Inc(LPos);   { 转义跳过 }
        Inc(LPos);
      end;
      if LPos <= ALen then
        Inc(LPos);
      SinkPush(S, LStart - 1, LPos - LStart, tkString);
      Continue;
    end;
    { 数字 }
    if (LCh >= '0') and (LCh <= '9') then
    begin
      LStart := LPos;
      while (LPos <= ALen) and TuiLexIsIdentChar(AP[LPos - 1]) do
        Inc(LPos);
      SinkPush(S, LStart - 1, LPos - LStart, tkNumber);
      Continue;
    end;
    { 词（关键字/类型） }
    if TuiLexIsIdentChar(LCh) then
    begin
      LStart := LPos;
      while (LPos <= ALen) and TuiLexIsIdentChar(AP[LPos - 1]) do
        Inc(LPos);
      { JSON 的 true/false/null 在**首帧**保持 tkType（既有主题语义）；
        core 的 JSON 规格表把它们登记为关键字，故类型判定必须先于
        关键字判定，否则首帧会从 tkType 漂到 tkKeyword（T3.4 回归点）。 }
      if (ALang = lgJSON) and
        (PEqSpanLit(AP, LStart, LPos - LStart, 'true') or
         PEqSpanLit(AP, LStart, LPos - LStart, 'false') or
         PEqSpanLit(AP, LStart, LPos - LStart, 'null')) then
        LKind := tkType
      else if IsKeywordP(AP, LStart, LPos - LStart, ALang) then
        LKind := tkKeyword
      else if (ALang = lgToml) and TomlKeyFollowsP(AP, ALen, LPos) then
        LKind := tkKeyword
      else
        LKind := tkText;
      SinkPush(S, LStart - 1, LPos - LStart, LKind);
      Continue;
    end;
    { 操作符（紧凑标点串；Pascal := 等） }
    if IsOpCh(LCh) then
    begin
      LStart := LPos;
      while (LPos <= ALen) and IsOpCh(AP[LPos - 1]) do
        Inc(LPos);
      SinkPush(S, LStart - 1, LPos - LStart, tkOperator);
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
        SinkPush(S, LPos - 1, 1, tkOperator)
      else
        SinkPush(S, LPos - 1, 1, tkText);
      Inc(LPos);
      Continue;
    end;
    { 其他（空白/标点）→ 文本，逐个聚拢（`IsWordCh` 已覆盖数字） }
    LStart := LPos;
    while (LPos <= ALen) and not TuiLexIsIdentChar(AP[LPos - 1]) and
      (AP[LPos - 1] <> '"') and (AP[LPos - 1] <> '''') and
      (AP[LPos - 1] <> '#') and not IsOpCh(AP[LPos - 1]) do
      Inc(LPos);
    if LPos = LStart then
      Inc(LPos); { 前进保证：上方未分类字符至少消费 1 字节——零长 token 会让
                   外层 while 原地打转；宁可多一个文本 token，不可挂死 }
    SinkPush(S, LStart - 1, LPos - LStart, tkText);
  end;
  ANeeded := S.Needed;
  Result := S.Written;
end;

{ 字符串面包装（对外行为逐字节不变）：栈缓冲 256 先行，超帽按 `ANeeded`
  精确重放——既不截断，也不为常见行数付堆分配。 }
function TokenizeLine(const ALine: string; ALang: TLangId): TTuiTokenArray;
var
  LBuf: array[0..255] of TTuiTokenSpan;
  LN, LNeed, LGot, I: Integer;
begin
  Result := nil;
  LN := System.Length(ALine);
  TokenizeLineInto(PAnsiChar(ALine), LN, ALang, @LBuf[0], 256, LNeed);
  if LNeed = 0 then
    Exit;
  if LNeed > 256 then
  begin
    SetLength(Result, LNeed);
    TokenizeLineInto(PAnsiChar(ALine), LN, ALang, @Result[0], LNeed, LGot);
    Exit; { 确定性重放：LGot = LNeed }
  end;
  SetLength(Result, LNeed);
  for I := 0 to LNeed - 1 do
    Result[I] := LBuf[I];
end;

end.
