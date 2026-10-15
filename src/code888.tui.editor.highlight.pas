unit code888.tui.editor.highlight;

{**
 * E-EDITOR E-T2 — 两阶段高亮装配：首屏同步行级 + 文档域异步升级。
 *
 * 借 grok-build `edit_highlight_worker` 成本模型（首屏 hunk-only 同步，
 * UI 线程永不全文件；off-thread 升级到末 hunk 行；超帽/读失败留首屏）与
 * codex 三帽（512KB / 10000 行 / 4KiB 行）+ 大 patch 跳高亮，经
 * nextpas.core 文档模型重写，不搬运：
 * 首屏 = 既有 `code888.tui.syntax.TokenizeLine`（语义保持）；
 * 升级 = core `TSyntaxDoc`（懒 token 化 + `Invalidate/NotifyInsert/
 * NotifyDelete`）+ `IHighlighter`（pascal/json/toml 现货）+ `TSyntaxView`
 * 视口渲染。无 core 现货语言（shell/diff/python/yaml/markdown）留首屏
 * 行级，不自写第二套 token 上色（缺口进反哺队列，见 E-T5）。
 *
 * 后台泵：合流队列（同 path latest-wins）+ tick 分片 `Pump`（`EnsureCleanTo`
 * 限 MaxLines 步进，帧预算内），走调用方既有 tick（`loop.services` 定时面），
 * 不新建线程池语义（core.thread 未在 tui 登记，线程化列反哺后继）。
 * 五校验：job_id + path + theme + gen + lang 全等才应用升级，否则丢弃
 * （stale 保护；零 JobId 永不接受）。
 *
 * 跨行策略（codex hunk 策略 Pascal 重述，E-EDITOR2 T3）：块内保——同一连续
 * clean 区间内 core 文档域按行携带 TLineState（Pascal `{ }`/`(* *)` 块注释
 * 跨行保持）；跨块不保——不跨分块拼接状态；首屏行级无跨行状态（近似），
 * 升到 clean 区间后收敛。
 * 语言裁决（E-EDITOR2 T3，书面行见 EditorHighlighterFor）：core 现货仅
 * Pascal/JSON/TOML；lgYaml 不映射 TOML 引擎（`key:` 与 `key =` 语义不同），
 * yaml 留首屏行级，core 侧 YAML 高亮器进反哺队列（bridge §6.10 DQ6）。
 *
 * 本单元为 feature 域装配（只依 core-base/view/feature：syntax 纯面 +
 * core tui widget.syntax），禁回指 session/装配顶。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.syntax,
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

{ 语言 → core 高亮器（pascal/json/toml 现货；其余 nil = 留首屏行级） }
function EditorHighlighterFor(ALang: TLangId): IHighlighter;

{ 双帽检查：字节 + 行数（超任一即回落首屏纯文本，不升级） }
function HighlightCapsOk(AByteLen: Int64; ALineCount: Integer): Boolean;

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

{ 文档升级机：持有行 + core 文档，按需分词（调用方 tick 内分片 Pump） }
type
  TEditorHighlight = class
  private
    FLines: array of string;
    FDoc: TSyntaxDoc;
    FHl: IHighlighter;
    FLang: TLangId;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
  public
    constructor Create(ALang: TLangId);
    destructor Destroy; override;
    { 行装载（全文；超帽文件调用方不建本机，直接回落，见 CapsOk） }
    procedure SetLines(const ALines: array of string);
    function LineCount: Integer;
    { 首屏：同步行级 token（与 render 既有消费同语义） }
    function FirstPaintTokens(AIndex: Integer): TTuiTokenArray;
    { 升级：确保分词到 AToLine（EnsureCleanTo 步进；返回实际 clean 行数） }
    function UpgradeToLine(AToLine: Integer): Integer;
    { 升级 token（core 文档面；ADst 复用调用方缓冲，超 MaxTokens 截断计数） }
    function UpgradeTokens(AIndex: Integer; ADst: PToken; AMaxTokens: Integer): Integer;
    function HasDocUpgrade: Boolean;
    function Lang: TLangId;
  end;

implementation

function EditorHighlighterFor(ALang: TLangId): IHighlighter;
begin
  { E-EDITOR2 T3 错位裁决（书面行）：core 现货高亮器仅 TPascal / TJson /
    TToml。lgYaml 曾映射 TTomlHighlighter——TOML 引擎按 `word =` 判键、
    `[table]` 判段；YAML 是 `key:` 语义，借 TOML 引擎会把 YAML 里的
    `word =` 行误染关键字且键名永不染色 → 裁决为不映射：lgYaml 留首屏
    行级（TokenizeLine），core 侧 YAML 高亮器进反哺队列（bridge §6.10
    DQ6）。lgToml 对位 TTomlHighlighter（首屏 TomlKeyFollows 同判据）。 }
  case ALang of
    lgPascal:
      Result := TPascalHighlighter.Create;
    lgJSON:
      Result := TJsonHighlighter.Create;
    lgToml:
      Result := TTomlHighlighter.Create;
  else
    Result := nil;
  end;
end;

function HighlightCapsOk(AByteLen: Int64; ALineCount: Integer): Boolean;
begin
  Result := (AByteLen <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES) and
    (ALineCount <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES);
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

constructor TEditorHighlight.Create(ALang: TLangId);
begin
  inherited Create;
  FLang := ALang;
  FLines := nil;
  FHl := EditorHighlighterFor(ALang);
  if FHl <> nil then
    FDoc := TSyntaxDoc.Create(FHl, 0, @GetLine)
  else
    FDoc := nil;
end;

destructor TEditorHighlight.Destroy;
begin
  FDoc.Free;
  inherited Destroy;
end;

procedure TEditorHighlight.GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
begin
  if (LineIndex >= 0) and (LineIndex < System.Length(FLines)) then
  begin
    if System.Length(FLines[LineIndex]) > 0 then
      P := @FLines[LineIndex][1]
    else
      P := nil;
    Len := System.Length(FLines[LineIndex]);
  end
  else
  begin
    P := nil;
    Len := 0;
  end;
end;

procedure TEditorHighlight.SetLines(const ALines: array of string);
var
  I: Integer;
begin
  SetLength(FLines, System.Length(ALines));
  for I := 0 to High(ALines) do
    FLines[I] := ALines[I];
  if FDoc <> nil then
  begin
    FDoc.SetLineCount(System.Length(FLines));
    FDoc.Invalidate(0);
  end;
end;

function TEditorHighlight.LineCount: Integer;
begin
  Result := System.Length(FLines);
end;

function TEditorHighlight.FirstPaintTokens(AIndex: Integer): TTuiTokenArray;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FLines)) then
    Result := TokenizeLine(FLines[AIndex], FLang)
  else
    Result := nil;
end;

function TEditorHighlight.UpgradeToLine(AToLine: Integer): Integer;
var
  LT: PToken;
  LC: Integer;
  I: Integer;
begin
  Result := 0;
  if FDoc = nil then
    Exit;
  FDoc.EnsureCleanTo(AToLine);
  { 实际 clean 行数：逐行取 token，首个缺席即停（EnsureCleanTo 语义内） }
  for I := 0 to AToLine do
  begin
    if I >= FDoc.LineCount then
      Break;
    FDoc.GetTokens(I, LT, LC);
    Inc(Result);
  end;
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

function TEditorHighlight.HasDocUpgrade: Boolean;
begin
  Result := FDoc <> nil;
end;

function TEditorHighlight.Lang: TLangId;
begin
  Result := FLang;
end;

end.
