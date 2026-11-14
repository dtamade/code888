unit code888.tui.editor.highlight;

{**
 * E-EDITOR2 E-T2 — 两阶段高亮装配：首屏同步行级 + 文档域异步升级。
 *
 * 借 grok-build `edit_highlight_worker` 成本模型（首屏 hunk-only 同步，
 * UI 线程永不全文件；off-thread 升级到末 hunk 行；超帽/读失败留首屏）与
 * codex 高亮帽行口径（10000 行 / 4KiB 行；字节帽 R28 裁决并文件帽 1MiB，
 * 每拍成本 O(SLICE) 有界，见 build/logs/r28-band-probe.log）+ 大 patch
 * 跳高亮，经 nextpas.core 文档模型重写，不搬运：
 * 首屏 = 既有 `code888.tui.syntax.TokenizeLine`（语义保持）；
 * 升级 = core `TSyntaxDoc`（懒 token 化 + `Invalidate/NotifyInsert/
 * NotifyDelete`）+ `IHighlighter`（pascal/json/toml/shell/python/yaml/diff/
 * markdown 现货）+ `TSyntaxView` 视口渲染。core 现货语言全接线（R38 补齐
 * diff/markdown，core R37 `7fdcbc25d2`）；仅 lgMermaidQuiet 无引擎留首屏
 * 行级（affordance 弱化行，非语言面），不自写第二套 token 上色。
 *
 * W2a 热路径（docs/remediation.md §T2 裁决 C）：本机**不持行文本**——行文本
 * 唯一源是宿主（`TEditorFile.FSource`，内容真源 buffer 的镜像），本机只收
 * `TGetLineFunc` 提供者，`TSyntaxDoc` 每次要行时直取宿主指针（零拷贝、零
 * 行数组拷贝）。内容改动不再整篇重灌：宿主读 core `IInputEditor.EditSpan`
 * 后调 `ApplySpan`，本单元按 core 私有 `TInputEditor.NotifySyntaxRange`
 * （input_editor.pas:863-877）同形重述「删 Row+1 起 RemovedLines 行 + 插入
 * InsertedLines 行 + 行数钉齐 + Invalidate(Row)」——改动行之后的行连同缓存
 * 整体平移，缓存自洽；只有改动行到收敛前沿需要重算（见 D5b 分量）。
 *
 * 后台泵：合流队列（同 path latest-wins）+ tick 分片 `UpgradeToLine`（内部
 * `EnsureCleanTo` 限 MaxLines 步进），走调用方既有 tick（`loop.services` 定时
 * 面），不新建线程池语义（core.thread 未在 tui 登记，线程化列反哺后继）。
 * 五校验：job_id + path + theme + gen + lang 全等才应用升级，否则丢弃
 * （stale 保护；零 JobId 永不接受）。
 *
 * 跨行策略（codex hunk 策略 Pascal 重述，E-EDITOR2 T3；R33/R35 扩到
 * shell/python/yaml）：块内保——同一连续 clean 区间内 core 文档域按行携带
 * TLineState（Pascal 块注释、shell heredoc、python 三引号串、yaml 块标量
 * 跨行保持）；跨块不保——不跨分块拼接状态；首屏行级无跨行状态（近似），
 * 升到 clean 区间后收敛。
 * 语言裁决（E-EDITOR2 T3 立判 + R35 跟进，书面行见 EditorHighlighterFor）：
 * lgYaml **不借** TOML 引擎（`key:` 与 `key =` 语义不同）——否决的是借位，
 * 不是 YAML 真引擎；R33 在 core 落了 TShell/TPython/TYamlHighlighter
 * （core main `88656deb66`），本轮三语言对位真引擎接线（bridge §6.10 DQ6）。
 *
 * 本单元为 feature 域装配（只依 core-base/view/feature：syntax 纯面 +
 * core tui widget.syntax/input_editor），禁回指 session/装配顶。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.syntax,
  nextpas.core.tui.langspec,
  nextpas.core.tui.widget.input_editor,
  nextpas.core.tui.widget.syntax;

type
  { 升级任务（值语义；调用方整体传递） }
  THighlightJob = record
    JobId: Int64;
    Path: string;
    ThemeId: Integer;
    Gen: Int64;
    Lang: TLangId;
  end;

  { 待升级队列（同 path latest-wins；定容 8，超容丢最旧未执行） }
  THighlightQueue = record
    Jobs: array[0..7] of THighlightJob;
    Count: Integer;
  end;

const
  kHighlightQueueCap = 8;

  { 冷开首个 token 池种子：core 文档按 32 token/行预辟池（10k 行 = 3.84MiB），
    而多数行只用个位数 token。1024 × 32 = 32768 槽覆盖 ~1k 行，余下由
    `EnsurePoolCapacity` 倍增补齐；池容量只影响分配节奏，不影响分词语义。
    实测（E3-T3 冷开探针，10k 行/244KB）：种子 256/1024/4096 总墙钟相当，
    但 4096 会把 ~0.9ms 整块清零搬到开面（用户可见延迟）——取 1024。 }
  kSyntaxPoolSeedLines = 1024;

{ 语言 → core 高亮器：pascal/json/toml/shell/python/yaml/diff/markdown
  + 表驱动 C/C++/Rust/Go/JS/TS/SQL/HTML（共 16 语言全接线）；
  lgNone/lgMermaidQuiet 无引擎 = nil，留首屏行级。零自写第二套上色。 }
function EditorHighlighterFor(ALang: TLangId): IHighlighter;

{ 双帽检查：字节 + **逻辑行数**（超任一即回落首屏纯文本，不升级）。
  ALogicalLines 是 caps 判定口径，由 `EditorLogicalLineCount` 归一——传 caret
  行数会把「以 LF 收尾的 10000 行文件」判成 10001 行而整篇不升级。
  AMaxLines > 0 时行帽再取 min(core 硬顶, AMaxLines)（配置
  `tui.editor.highlight_max_lines` 只能**下调**，不能越过 core 硬顶）。 }
function HighlightCapsOk(AByteLen: Int64; ALogicalLines: Integer;
  AMaxLines: Integer = 0): Boolean;

{ caps 行数口径归一：caret 行数 → 逻辑行数（去掉尾部空行）。
  caret 模型下行数 = 1 + #10 数，故以 LF 收尾的文件恒多一个空尾行（末行可落
  笔，同主流编辑器）；空尾行不产生任何分词工作，不该吃行帽余量——去掉它才
  等价于用户眼里的「这个文件有多少行」。 }
function EditorLogicalLineCount(ARowCount: Integer; ALastRowEmpty: Boolean): Integer;

{ 末行是否空（O(1)，只看尾字节）：caret 模型下「空文 ∨ 以 LF 收尾」即空尾行。 }
function EditorSourceTailEmpty(const AText: string): Boolean;

{ 行帽检查：单行超 CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES 即该行不升级 }
function HighlightLineCapsOk(AByteLen: Integer): Boolean;

{ 五校验：job_id + path + theme + gen + lang 全等才应用（stale 升级丢弃；
  零 JobId 永不接受，见 HighlightJobAccept） }
function HighlightJobAccept(const AJob, ACurrent: THighlightJob): Boolean;

{ 合流提交：同 path 覆盖（latest-wins），新 path 追加；满 8 丢最旧 }
procedure HighlightQueueSubmit(var Q: THighlightQueue; const AJob: THighlightJob);
{ 取出最旧待执行（空返回 False） }
function HighlightQueueTake(var Q: THighlightQueue; out AJob: THighlightJob): Boolean;
{ 队列初始化（记录值语义：Count 未初始化为垃圾，使用前必须 Init） }
procedure HighlightQueueInit(var Q: THighlightQueue);

{ 文档升级机：**不持行文本**，只持 core 文档 + 行提供者（宿主唯一内容源） }
type
  TEditorHighlight = class
  private
    FDoc: TSyntaxDoc;
    FHl: IHighlighter;
    FLang: TLangId;
  public
    { AProvider 每次按行号取宿主指针（零拷贝）；ALineCount 必须 = 宿主行表长度
      （caret 模型：行数 = 1 + #10 数，恒 ≥ 1，与 core `IInputEditor.LineCount`
      同形）。ALineCount < 1 按 1 收（core 文档行表长度为 0 时取 token 越界）。 }
    constructor Create(ALang: TLangId; AProvider: TGetLineFunc;
      ALineCount: Integer);
    destructor Destroy; override;
    { 文档域行数（恒 = 宿主行表长度的镜像；差分腿据此判同步） }
    function LineCount: Integer;
    { 升级：确保分词到 AToLine（`EnsureCleanTo` 步进；MaxLines 内置限步），
      返回**真实干净前缀行数**（core `CleanLineCount`：不触发分词、不说谎）。
      调用方按 `返回值 - 1` 推进前沿即一次跳满。 }
    function UpgradeToLine(AToLine: Integer): Integer;
    { 升级 token（core 文档面；ADst 复用调用方缓冲，超 MaxTokens 截断计数） }
    function UpgradeTokens(AIndex: Integer; ADst: PToken; AMaxTokens: Integer): Integer;
    { 增量失效（唯一内容改动入口）：坐标 = core 改动前跨度，ANewLineCount =
      改动后宿主行表长度。语义 = core `TInputEditor.NotifySyntaxRange`
      （input_editor.pas:863-877）同形重述——单一语义源在 core，本处不另立。 }
    procedure ApplySpan(const ASpan: TEditorEditSpan; ANewLineCount: Integer);
    function HasDocUpgrade: Boolean;
    function Lang: TLangId;
  end;

implementation

constructor TEditorHighlight.Create(ALang: TLangId; AProvider: TGetLineFunc;
  ALineCount: Integer);
begin
  inherited Create;
  FLang := ALang;
  FHl := EditorHighlighterFor(ALang);
  FDoc := nil;
  if FHl = nil then
    Exit;                                { 无现货高亮器：不建文档域（留首屏行级） }
  if ALineCount < 1 then
    ALineCount := 1;                     { caret 模型恒 ≥ 1；0 行文档取 token 越界 }
  { 池容量按需长：`Create` 会按 32 token/行预辟池（10k 行 = 3.8MiB，冷开付整块
    页错误 ~1.5ms），实测多数行只用个位数 token。先建 1 行文档再 `ResetDoc`
    钉行数（公开整篇语义：行状态/off/len 清零、脏前沿归零），池由
    `EnsurePoolCapacity` 倍增补齐——初始状态与直接建 N 行文档等价。 }
  FDoc := TSyntaxDoc.Create(FHl, kSyntaxPoolSeedLines, AProvider);
  FDoc.ResetDoc(ALineCount);
end;

function EditorHighlighterFor(ALang: TLangId): IHighlighter;
begin
  { E-EDITOR2 T3 错位裁决 + R35 跟进（书面行）：core 现货高亮器 =
    TPascal / TJson / TToml / TShell / TPython / TYaml。历史裁决仍成立的
    部分：lgYaml **不借** TTomlHighlighter——TOML 引擎按 `word =` 判键、
    `[table]` 判段，YAML 是 `key:` 语义，借位会把 YAML 里的 `word =` 行
    误染关键字且键名永不染色；R33 在 core 落了三语言真引擎（core main
    `88656deb66`：shell heredoc / python 三引号串 / yaml 块标量跨行状态），
    故三语言对位真引擎接线。lgToml 对位 TTomlHighlighter（首屏
    TomlKeyFollows 同判据）。首屏行级（TokenizeLine）三语言仍走本仓近似。 }
  case ALang of
    lgPascal:
      Result := TPascalHighlighter.Create;
    lgJSON:
      Result := TJsonHighlighter.Create;
    lgToml:
      Result := TTomlHighlighter.Create;
    lgShell:
      Result := TShellHighlighter.Create;
    lgPython:
      Result := TPythonHighlighter.Create;
    lgYaml:
      Result := TYamlHighlighter.Create;
    { R38：R37 core 落的两引擎对位接线（core main `7fdcbc25d2`，bridge
      §6.10 DQ6 由此结清）。首屏行级两语言为本仓近似（TokenizeDiffLine /
      TokenizeMdLine，行级构造），升级面按 core 逐行状态收敛——
      diff 的 hunk 态与 markdown 的围栏态只在 core 侧持有。 }
    lgDiff:
      Result := TUnifiedDiffHighlighter.Create;
    lgMarkdown:
      Result := TMarkdownHighlighter.Create;
    { T3.4：新 8 语言对位 core 表驱动高亮器——与首帧 `TokenizeLine`
      同一张语言表、同一个引擎（`tui.langspec.TTuiLangSpecHighlighter`），
      首帧与升级面不再可能漂移。 }
    lgC, lgCpp, lgRust, lgGo, lgJavaScript, lgTypeScript, lgSql, lgHtml:
      Result := TTuiLangSpecHighlighter.Create(TuiCoreLang(ALang));
  else
    Result := nil;
  end;
end;

function HighlightCapsOk(AByteLen: Int64; ALogicalLines: Integer;
  AMaxLines: Integer): Boolean;
var
  LLineCap: Integer;
begin
  LLineCap := CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES;
  if (AMaxLines > 0) and (AMaxLines < LLineCap) then
    LLineCap := AMaxLines;
  Result := (AByteLen <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES) and
    (ALogicalLines <= LLineCap);
end;

function EditorLogicalLineCount(ARowCount: Integer; ALastRowEmpty: Boolean): Integer;
begin
  Result := ARowCount;
  if ALastRowEmpty then
    Dec(Result);
  if Result < 0 then
    Result := 0;
end;

function EditorSourceTailEmpty(const AText: string): Boolean;
var
  LLen: Integer;
begin
  LLen := System.Length(AText);
  Result := (LLen = 0) or (AText[LLen] = #10);
end;

function HighlightLineCapsOk(AByteLen: Integer): Boolean;
begin
  Result := AByteLen <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES;
end;

function HighlightJobAccept(const AJob, ACurrent: THighlightJob): Boolean;
begin
  { JobId 零值永不接受：零值记录（未初始化）与任何记录都不等，避免
    两个零值记录误判为同任务（stale 保护的第一条） }
  Result := (AJob.JobId <> 0) and (AJob.JobId = ACurrent.JobId) and
    (AJob.Path = ACurrent.Path) and
    (AJob.ThemeId = ACurrent.ThemeId) and (AJob.Gen = ACurrent.Gen) and
    (AJob.Lang = ACurrent.Lang);
end;

procedure HighlightQueueInit(var Q: THighlightQueue);
begin
  Q.Count := 0;
end;

procedure HighlightQueueSubmit(var Q: THighlightQueue; const AJob: THighlightJob);
var
  I, J: Integer;
begin
  for I := 0 to Q.Count - 1 do
    if Q.Jobs[I].Path = AJob.Path then
    begin
      Q.Jobs[I] := AJob; { 同 path latest-wins：覆盖，不增队列 }
      Exit;
    end;
  if Q.Count < kHighlightQueueCap then
  begin
    Q.Jobs[Q.Count] := AJob;
    Inc(Q.Count);
  end
  else
  begin
    for J := 1 to kHighlightQueueCap - 1 do
      Q.Jobs[J - 1] := Q.Jobs[J];
    Q.Jobs[kHighlightQueueCap - 1] := AJob;
  end;
end;

function HighlightQueueTake(var Q: THighlightQueue; out AJob: THighlightJob): Boolean;
var
  J: Integer;
begin
  if Q.Count <= 0 then
  begin
    AJob := Default(THighlightJob);
    Exit(False);
  end;
  AJob := Q.Jobs[0];
  for J := 1 to Q.Count - 1 do
    Q.Jobs[J - 1] := Q.Jobs[J];
  Dec(Q.Count);
  Q.Jobs[Q.Count] := Default(THighlightJob);
  Result := True;
end;

destructor TEditorHighlight.Destroy;
begin
  FDoc.Free;
  inherited Destroy;
end;

function TEditorHighlight.LineCount: Integer;
begin
  if FDoc = nil then
    Result := 0
  else
    Result := FDoc.LineCount;
end;

function TEditorHighlight.UpgradeToLine(AToLine: Integer): Integer;
begin
  if FDoc = nil then
    Exit(0);
  FDoc.EnsureCleanTo(AToLine);           { 内置 MaxLines 限步：单拍不长占帧 }
  Result := FDoc.CleanLineCount;         { 真实干净前缀（旧式按目标行数估值会说谎） }
end;

function TEditorHighlight.UpgradeTokens(AIndex: Integer; ADst: PToken;
  AMaxTokens: Integer): Integer;
var
  LT: PToken;
  LC, I: Integer;
begin
  Result := 0;
  if (FDoc = nil) or (ADst = nil) or (AMaxTokens <= 0) then
    Exit;
  if (AIndex < 0) or (AIndex >= FDoc.LineCount) then
    Exit;
  FDoc.EnsureCleanTo(AIndex);
  FDoc.GetTokens(AIndex, LT, LC);
  if LC > AMaxTokens then
    LC := AMaxTokens;
  for I := 0 to LC - 1 do
    ADst[I] := LT[I];
  Result := LC;
end;

procedure TEditorHighlight.ApplySpan(const ASpan: TEditorEditSpan;
  ANewLineCount: Integer);
var
  LDoc, LRow, LRemoved, LInserted: Integer;
begin
  if FDoc = nil then
    Exit;
  { core `TInputEditor.NotifySyntaxRange` 同形重述（单一语义源在 core）：
    改动行自身重算，其后 RemovedLines 行整行消失、插入段里 InsertedLines 行
    整行是新的——文档用「删 Row+1 起 RemovedLines 行 + 在 Row+1 插
    InsertedLines 行」表达，Row 之后的尾巴行连同缓存整体平移。两处钳制定位
    为契约防御（跨度按定义落在 [0, 行数) 与行内）。 }
  LDoc := FDoc.LineCount;
  LRow := ASpan.Row;
  if LRow >= LDoc then
    LRow := LDoc - 1;
  if LRow < 0 then
    LRow := 0;
  LRemoved := ASpan.RemovedLines;
  if LRemoved > LDoc - LRow - 1 then
    LRemoved := LDoc - LRow - 1;
  LInserted := ASpan.InsertedLines;
  { 整文替换（Row=0 且旧行全数被替掉）：没有可平移的尾巴，整篇重置即一次
    FillChar + 池回收，省掉 NotifyDelete/NotifyInsert 的逐行搬移与两次数组
    扩缩（W4 实测 10k 行：约 0.5–0.7 ms → 0.1 ms 量级）。语义与增量路径
    等价：所有行 token 失效、行数钉到新值、脏前缀归零。 }
  if (LRow = 0) and (LRemoved >= LDoc - 1) then
  begin
    FDoc.ResetDoc(ANewLineCount);
    FDoc.Invalidate(0);
    Exit;
  end;
  if LRemoved > 0 then
    FDoc.NotifyDelete(LRow + 1, LRemoved);
  if LInserted > 0 then
    FDoc.NotifyInsert(LRow + 1, LInserted);
  if FDoc.LineCount <> ANewLineCount then
    FDoc.SetLineCount(ANewLineCount);    { 行数钉齐（宿主行表为唯一权威） }
  if LRow > ANewLineCount then
    LRow := ANewLineCount;
  FDoc.Invalidate(LRow);
end;

function TEditorHighlight.HasDocUpgrade: Boolean;
begin
  Result := FDoc <> nil;
end;

function TEditorHighlight.Lang: TLangId;
begin
  Result := FLang;
end;

end.
