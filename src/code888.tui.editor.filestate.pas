unit code888.tui.editor.filestate;

{**
 * E-EDITOR2 E2-T1 — 编辑状态机装配面（feature 域；零 I/O · 零线程）。
 *
 * 命名：契约 §E1.3 原名 `code888.tui.editor.file`——`file` 是 ObjFPC 保留字，
 * 不能作单元标识符（实测 Fatal: Syntax error, "identifier" expected but
 * "FILE" found；`&file` 转义虽可编译，但门禁 deps 正则吃不下 `&` 且消费方
 * 全要转义，故不可用）；沿用本仓 E-T1 改名先例（`editor.file` →
 * `editor.doc`，见 progress.md R13）定名 `filestate`（语义不变：一个打开
 * 文件的状态机）。契约文档的单元名同步由主代理执行。
 *
 * 职责：把纯面单元拼成「一个打开的文件」——buffer = core `IInputEditor`
 * （内容唯一真源），脏态机 = `editor.doc`（TFileDoc 四态），升级面 =
 * `editor.highlight`（TEditorHighlight + 合流队列 + 任务记录）。本单元
 * **不读不写任何文件**（core fs 不在本单元）、不建线程：保存/外部编辑的 IO
 * 由会话经 runtime 窄口执行（E1.1-1 分支 A：TUI 叶子不引 fs 写面），高亮泵
 * 由 loop tick 直驱（E1.5）。
 *
 * 来源（三仓对照裁决见 CONTRACT §E1.1-4，本单元只装配不另立语义）：buffer
 * 单真源 + 行表缓存 = grok-build `EditBuffer(text, identity, generation)` 行存
 * 语义的 Pascal 重述（不搬运）；外部编辑只写回 buffer 置脏、落盘仍走保存
 * 单源 = codex `external_editor.rs` + opencode `editor.ts` 的一致结论（写侧
 * 单入口）。签名冻结面 = CONTRACT §E1.3；语义与配额 = §E1.6。
 *
 * §E1.6 逐条对应：
 * - 打开：`EditorTextNormalize` = BOM 剥离 + `CRLF/CR → LF`（保存写 LF；
 *   BOM/CRLF 保真不在 T1）；`Open` 只收已归一文本。
 * - 打开门：`EditorOpenVerdictOf` 与 `editor.doc.FileOpenCheck` 单源（超帽恒判
 *   `AByteLen > ACap`）。
 * - 高亮：`AHighlightCapsOk`（512KiB / 10000 行）或语言无 core 现货 → 不建
 *   升级面（`HasUpgrade` 恒 False），留首屏行级；分片步长
 *   `CODE888_TUI_EDIT_HIGHLIGHT_SLICE` 由泵（loop tick）算好后交
 *   `AcceptAdvance` 推进前沿。
 * - 行表：内容脏即全文重建（T1 基线；T2 换 gap-buffer/piece-table 增量）；
 *   `Resync` = 行表重建 + `SetLines`（内含 `Invalidate(0)`）+ 新任务
 *   （JobId/Gen 递增）→ 前沿归 -1。
 * - 保存失败：buffer 与 `fdsSaveFailed` 态保留（`editor.doc` 保证）+ note 落
 *   本单元，不静默。
 * - 外部编辑：`ApplyExternal` 只写回 buffer 并置脏（落盘仍走 Ctrl+S 单源）。
 * - 键委派边界：只委派可打印字符（无 Ctrl/Alt）、Backspace/Delete/方向/
 *   Home/End/PgUp/PgDn、Enter（走 `InsertNewline`：core 裸 `kcEnter` 返回
 *   False 不插行）、Tab（core 无 kcTab 支且 `InsertChar` 拒 <32，现状 no-op）
 *   与编辑器自有 Ctrl 集 A/C/X/V/Z/Y/D；**其余 Ctrl+字母不委派**——core 未
 *   认领的 Ctrl+字母落 `InsertChar(K.Ch)`，会把字母写进 buffer。
 *
 * 零 app 域依赖：`KeyOp` 只出 `TEditorKeyOp`，不产 effect、不碰 session。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.editor.doc,
  code888.tui.editor.highlight,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

type
  { 行表（值语义；调用方整体读取） }
  TEditorLineArray = array of string;

  { 打开裁决：超帽/二进制/非 UTF-8/IO 四拒 + ok（口径与 editor.doc.FileOpenCheck
    单源：超帽恒判 AByteLen > ACap） }
  TEditorOpenVerdict = (eovOk, eovOverCap, eovBinary, eovBadEncoding, eovIoError);

  { 键路决策（session 侧映射为 effect；本单元零 app 域依赖）。
    ekoPass 保留给「无编辑面在场」（未打开文件）——会话自决，不吞键；
    ekoNeedOpen 是会话侧 Enter 决策（E1.5 树页行），本单元不产出（留位）。 }
  TEditorKeyOp = (ekoPass, ekoConsumed, ekoNeedOpen, ekoNeedSave,
    ekoNeedExternal, ekoClose);

  { 合流队列指针（契约 §E1.3 `QueuePtr: PHighlightQueue` 的指针别名；队列记录
    与纯函数归 code888.tui.editor.highlight，本单元只导出别名不复制队列实现） }
  PHighlightQueue = ^THighlightQueue;

{ 打开裁决（TuiFileReadStatus 由桥只报事实，裁决留 TUI，见 E1.1-1） }
function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;

{ 归一：BOM（`EF BB BF`）剥离 + `CRLF/CR → LF`；返回是否发生归一（BOM 剥离
  或行尾改写任一即 True）。保存写 LF（E1.6）；BOM/CRLF 保真不在 T1。 }
function EditorTextNormalize(const AText: string; out AOut: string): Boolean;

{ 行切分：每个 #10 起新行；**末换行不产空尾行**（`'a'#10` → `['a']`）。
  空串 → `['']`（单空行）：行数恒 ≥ 1（与 core `IInputEditor.LineCount` 对空文
  同形），且「切分后按 #10 join」逐字节还原原串。 }
function EditorSplitLines(const AText: string): TEditorLineArray;

{ 编辑页头行：路径 + 脏标 + 光标行/行数（显示 1-based，`ACursorRow` 传 buffer
  的 0-based 绝对行），按 `AWidth` 截断。截断口径照
  `session.view.panel.SessionViewSideLineText` 单源（超宽取头部 AWidth 字节、
  不补省略号；空串回落由调用方给，本函数不含 fallback）——该单源在 session
  域，feature 域不得回指（tui-allowlist），故此处同形复述并点名单源；改口径
  须两侧同改。 }
function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer): string;

{ 页顶跟随（纯函数单源）：光标出窗即平移到窗内最近位置，窗内不动；窗高
  ≤ 0 不动（无窗可谈）。与左树 FollowVisible / 文件窗选中跟随同形。 }
function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;

type
  { 打开的文件（buffer + 脏态机 + 升级面三件套；会话持有，Free 释放） }
  TEditorFile = class
  private
    FEditor: IInputEditor;
    FDoc: TFileDoc;
    FHighlight: TEditorHighlight;
    FLines: TEditorLineArray;
    FPath: string;
    FLang: TLangId;
    FNote: string;
    FJob: THighlightJob;
    FQueue: THighlightQueue;
    FJobId: Int64;
    FGen: Int64;
    FFrontier: Integer;
    FTopRow: Integer;
    FOpen: Boolean;
    FLinesStale: Boolean;   { 行表落后于 buffer（取值时懒重建；T1 基线全量） }
    FContentDirty: Boolean; { 泵欠账：内容已变更且未 Resync（loop 直取） }
    FCloseArmed: Boolean;   { Esc 二次确认臂（脏才 arm） }
    function Unsaved: Boolean;
    procedure NoteEdited;
    procedure EnsureLines;
    procedure RebuildLines;
    function DelegateEdit(const AEv: TKeyEvent): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { AText 已归一；caps/语言现货不满足即不建升级面（HasUpgrade 恒 False） }
    function Open(const APath, AText: string; ALang: TLangId;
      AHighlightCapsOk: Boolean): Boolean;
    procedure Close;
    function IsOpen: Boolean;
    function PathText: string;
    function Lang: TLangId;
    function DirtyFlag: TFileDirtyFlag;
    function DirtyMark: string;              { '' / ' ●' / ' …' / ' !' }
    function NoteText: string;
    procedure SetNote(const AValue: string);
    function LineCount: Integer;             { 行表（脏即重建；见 E1.6） }
    function LineText(AIndex: Integer): string;
    function EditorContent: string;
    function Editor: IInputEditor;
    function Highlight: TEditorHighlight;
    function HasUpgrade: Boolean;            { 升级面在场（caps ∧ 语言现货） }
    function KeyOp(const AEv: TKeyEvent): TEditorKeyOp;
    procedure ClampTop(AVisibleRows: Integer);   { 页顶钳制（越界回窗内） }
    { 页顶跟随光标（EditorPageTop 单源 + ClampTop 收口；渲染每帧调用。
      唯一写点：契约 §E1.3 原面只给读口，装配期补写口见 §E1.3 补注。 }
    procedure FollowCursor(AVisibleRows: Integer);
    function TopRow: Integer;
    { 保存生命周期 }
    function SaveBegin(out APath, AText: string): Boolean;
    procedure SaveFinished(AOk: Boolean; const ANote: string);
    { 外部编辑 }
    procedure ExternalSeed(out APath, AText: string);
    procedure ApplyExternal(const ANewText: string);
    { 高亮泵面（loop 直驱；见 E1.5） }
    function ContentDirty: Boolean;
    function Resync: Boolean;                { 行表重建 + SetLines + Invalidate(0) + 新任务 }
    function QueuePtr: PHighlightQueue;
    function JobRec: THighlightJob;
    function AcceptJob(const AJob: THighlightJob): Boolean;  { 五校验 }
    function Frontier: Integer;
    procedure AcceptAdvance(AValue: Integer);
    function HighlightActive: Boolean;       { 欠账：升级面在场 ∧ 前沿未到末行 }
  end;

implementation

const
  { 脏标（与 TFileDirtyFlag 四态一一对应；E1.3 四取值：'' / ' ●' / ' …' / ' !'）。
    fdsSaving 含「存中又被编辑」——editor.doc.FileDirtyMark 只置 PendingEdit，
    Dirty 保持 fdsSaving，故存中编辑仍是 `' …'`，存完才落 dirty/clean。 }
  kDirtyMarkSaving = ' …';
  kDirtyMarkDirty = ' ●';
  kDirtyMarkFailed = ' !';

  { Esc 首按（脏 ∧ 未 arm）提示行；二次 Esc 才关（零 effect，会话只回显 note）。
    与 tui.session.escarm 的 composer 臂同形（先 arm 后确认）；本单元无时钟，
    故不设 TTL——臂只由后续非 Esc 键或保存生命周期解除。 }
  kDiscardHintText = '未保存改动 · 再按一次 Esc 丢弃关闭';

  { 编辑缓冲行帽：行数 ≤ 字节数 + 1（每行至少 0 字节，末行可无换行），打开门已
    限 AByteLen ≤ CODE888_TUI_FILE_MAX_BYTES → 行数上限 = 帽 + 1。core
    `TInputEditor.New` 缺省 FMaxLines = 4 会截断多行文件的 InsertNewline/粘贴，
    故 file buffer 必须显式给帽（单源取字节帽，不另写数字）。 }
  kBufferMaxLines = CODE888_TUI_FILE_MAX_BYTES + 1;

{ Ctrl+字母比对（大小写等价：'a' 与 'A' 同判；非字母不命中） }
function CtrlLetterIs(ACh: LongWord; ALower: Char): Boolean;
begin
  Result := (ACh = Ord(ALower)) or (ACh = Ord(ALower) - 32);
end;

function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;
begin
  case AStatus of
    tfrTooLarge: Exit(eovOverCap);
    tfrNotFound, tfrIoError: Exit(eovIoError);
  else
    begin end;                           { tfrOk：落到下方帽/NUL/编码三判 }
  end;
  { tfrOk：超帽恒判 AByteLen > ACap（判据在 FileOpenCheck 单源内）；NUL/编码两门
    复用 FileOpenCheck（不写第二套），判定序 = 帽 → NUL → 编码 }
  if AByteLen > ACap then
    Exit(eovOverCap);
  case FileOpenCheck(AByteLen, AHasNul, AValidUtf8) of
    fovOverCap: Result := eovOverCap;     { ACap 宽于 version 帽时仍由单源兜住 }
    fovBinary: Result := eovBinary;
    fovBadEncoding: Result := eovBadEncoding;
  else
    Result := eovOk;
  end;
end;

function EditorTextNormalize(const AText: string; out AOut: string): Boolean;
var
  LWork: string;
  LStripped, LHasCr: Boolean;
  I, J, LLen: Integer;
begin
  LStripped := FileStripBom(AText, LWork);
  LLen := System.Length(LWork);
  LHasCr := False;
  for I := 1 to LLen do
    if LWork[I] = #13 then
    begin
      LHasCr := True;
      Break;
    end;
  if not LHasCr then
  begin
    AOut := LWork;                        { 无 CR：零改写（BOM 剥离仍单独计） }
    Exit(LStripped);
  end;
  System.SetLength(AOut, LLen);           { CRLF/CR → LF 只减不增，长度上界 = 原长 }
  J := 0;
  I := 1;
  while I <= LLen do
  begin
    if LWork[I] = #13 then
    begin
      Inc(J);
      AOut[J] := #10;
      if (I < LLen) and (LWork[I + 1] = #10) then
        Inc(I);                           { CRLF 整体折成一个 LF }
    end
    else
    begin
      Inc(J);
      AOut[J] := LWork[I];
    end;
    Inc(I);
  end;
  System.SetLength(AOut, J);
  Result := True;
end;

function EditorSplitLines(const AText: string): TEditorLineArray;
var
  I, LLen, LCap, LIdx, LStart: Integer;
begin
  Result := nil;
  LLen := System.Length(AText);
  LCap := 1;
  for I := 1 to LLen do
    if AText[I] = #10 then
      Inc(LCap);
  if (LLen > 0) and (AText[LLen] = #10) then
    Dec(LCap);                           { 末换行不产空尾行 }
  System.SetLength(Result, LCap);
  LIdx := 0;
  LStart := 1;
  for I := 1 to LLen do
    if AText[I] = #10 then
    begin
      Result[LIdx] := System.Copy(AText, LStart, I - LStart);
      Inc(LIdx);
      LStart := I + 1;
    end;
  if LIdx < LCap then
    Result[LIdx] := System.Copy(AText, LStart, LLen - LStart + 1);
end;

function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer): string;
var
  LNum: string;
begin
  Result := APath + AMark + ' ';
  System.Str(ACursorRow + 1, LNum);      { 显示 1-based：ACursorRow 为 0-based 绝对行 }
  Result := Result + LNum + '/';
  System.Str(ALineCount, LNum);
  Result := Result + LNum;
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);   { 同 SessionViewSideLineText：只取头部 }
end;

function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;
begin
  Result := ATopRow;
  if AVisibleRows <= 0 then
    Exit;
  if ATopRow < 0 then
    ATopRow := 0;
  if ACursorRow < ATopRow then
    Result := ACursorRow
  else if ACursorRow >= ATopRow + AVisibleRows then
    Result := ACursorRow - AVisibleRows + 1;
  if Result < 0 then
    Result := 0;
end;

{ TEditorFile }

constructor TEditorFile.Create;
begin
  inherited Create;
  FDoc := FileDocClean;
  FJob := Default(THighlightJob);
  HighlightQueueInit(FQueue);            { 值语义记录：Count 用前必须 Init }
  FJobId := 0;
  FGen := 0;
  FFrontier := -1;
  FTopRow := 0;
  FOpen := False;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FLinesStale := False;
  FContentDirty := False;
  FCloseArmed := False;
end;

destructor TEditorFile.Destroy;
begin
  FHighlight.Free;                       { 升级面由本单元持有（buffer 是接口，引用计数自管） }
  FEditor := nil;
  inherited Destroy;
end;

function TEditorFile.Open(const APath, AText: string; ALang: TLangId;
  AHighlightCapsOk: Boolean): Boolean;
var
  LLineCount: Integer;
begin
  Result := False;
  if APath = '' then
    Exit;                                { 无路径不建编辑面（fail-closed） }
  Close;                                 { 换文件：旧面全清（含升级面/队列/前沿） }
  FLines := EditorSplitLines(AText);
  LLineCount := System.Length(FLines);
  FEditor := TInputEditor.NewWithMaxLines(kBufferMaxLines);
  FEditor.ReplaceContent(AText, 0);      { 首载一条撤销步（一次 Undo 回空文） }
  FPath := APath;
  FLang := ALang;
  FDoc := FileDocClean;
  FOpen := True;
  { 升级面在场条件 = caps ∧ 行帽 ∧ 语言有 core 现货（pascal/json/toml）；任一不
    满足即留首屏行级（E1.6：HasUpgrade 恒 False） }
  if AHighlightCapsOk and (LLineCount <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES) then
  begin
    FHighlight := TEditorHighlight.Create(ALang);
    if not FHighlight.HasDocUpgrade then
    begin
      FHighlight.Free;                   { 无现货高亮器：不留空升级面 }
      FHighlight := nil;
    end
    else
    begin
      FHighlight.SetLines(FLines);       { 全文重灌（内含 Invalidate(0)） }
      Inc(FJobId);                       { 新任务（JobId/Gen 递增；零值永不接受） }
      Inc(FGen);
      FJob.JobId := FJobId;
      FJob.Path := APath;
      FJob.ThemeId := 0;                 { T1 无主题切换面：主题位恒 0（五校验留位） }
      FJob.Gen := FGen;
      FJob.Lang := ALang;
      FFrontier := -1;                   { 前沿归 -1：整篇欠账 }
    end;
  end;
  Result := True;
end;

procedure TEditorFile.Close;
begin
  FEditor := nil;
  FHighlight.Free;
  FHighlight := nil;
  FLines := nil;
  FDoc := FileDocClean;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FJob := Default(THighlightJob);
  HighlightQueueInit(FQueue);
  FJobId := 0;
  FGen := 0;
  FFrontier := -1;
  FTopRow := 0;
  FOpen := False;
  FLinesStale := False;
  FContentDirty := False;
  FCloseArmed := False;
end;

function TEditorFile.IsOpen: Boolean;
begin
  Result := FOpen;
end;

function TEditorFile.PathText: string;
begin
  Result := FPath;
end;

function TEditorFile.Lang: TLangId;
begin
  Result := FLang;
end;

function TEditorFile.DirtyFlag: TFileDirtyFlag;
begin
  Result := FDoc.Dirty;
end;

function TEditorFile.DirtyMark: string;
begin
  case FDoc.Dirty of
    fdsDirty: Result := kDirtyMarkDirty;
    fdsSaving: Result := kDirtyMarkSaving;
    fdsSaveFailed: Result := kDirtyMarkFailed;
  else
    Result := '';                        { fdsClean }
  end;
end;

function TEditorFile.NoteText: string;
begin
  Result := FNote;
end;

procedure TEditorFile.SetNote(const AValue: string);
begin
  FNote := AValue;
end;

function TEditorFile.Unsaved: Boolean;
begin
  Result := (FDoc.Dirty = fdsDirty) or (FDoc.Dirty = fdsSaving) or
    (FDoc.Dirty = fdsSaveFailed);
end;

{ 编辑落账：脏态机推进 + 行表标落后 + 泵欠账置位。buffer 内容变更的唯一汇点
  （KeyOp 编辑键 / ApplyExternal），保证脏标与泵口径不散落。 }
procedure TEditorFile.NoteEdited;
begin
  FDoc := FileDirtyMark(FDoc);
  FLinesStale := True;
  FContentDirty := True;
end;

procedure TEditorFile.RebuildLines;
begin
  if FEditor = nil then
    FLines := nil
  else
    FLines := EditorSplitLines(FEditor.Content);
  FLinesStale := False;
end;

procedure TEditorFile.EnsureLines;
begin
  if FLinesStale then
    RebuildLines;                        { 取值即见最新（T1 基线：内容脏即全文重建） }
end;

function TEditorFile.LineCount: Integer;
begin
  EnsureLines;
  Result := System.Length(FLines);
end;

function TEditorFile.LineText(AIndex: Integer): string;
begin
  EnsureLines;
  if (AIndex >= 0) and (AIndex < System.Length(FLines)) then
    Result := FLines[AIndex]
  else
    Result := '';
end;

function TEditorFile.EditorContent: string;
begin
  if FEditor = nil then
    Result := ''
  else
    Result := FEditor.Content;
end;

function TEditorFile.Editor: IInputEditor;
begin
  Result := FEditor;
end;

function TEditorFile.Highlight: TEditorHighlight;
begin
  Result := FHighlight;
end;

function TEditorFile.HasUpgrade: Boolean;
begin
  Result := FHighlight <> nil;
end;

{ 委派编辑键到 buffer，返回内容是否实际变化。探测口径：长度变化，或操作前有
  选区（选区被等长内容替换时长度不变，如等长粘贴覆盖）；`Content` 为引用读，
  长度探测零拷贝。core 对裸 `kcEnter` 返回 False 不插行（E1.6），故 Enter 走
  `InsertNewline`；Tab 现状 no-op（core 无 kcTab 支且 `InsertChar` 拒 <32），
  不假造缩进语义。 }
function TEditorFile.DelegateEdit(const AEv: TKeyEvent): Boolean;
var
  LBefore, LAfter: Integer;
  LHadSel: Boolean;
begin
  LHadSel := FEditor.HasSelection;
  LBefore := System.Length(FEditor.Content);
  if AEv.Code = kcEnter then
    FEditor.InsertNewline
  else
    FEditor.HandleKey(AEv);              { 其余委派键经 core 键路由 }
  LAfter := System.Length(FEditor.Content);
  Result := (LAfter <> LBefore) or LHadSel;
end;

{ 键路（§E1.5 键路表 + §E1.6 键委派边界；本单元零 app 域依赖，只出决策）。 }
function TEditorFile.KeyOp(const AEv: TKeyEvent): TEditorKeyOp;
begin
  if not FOpen then
    Exit(ekoPass);                       { 无编辑面在场：不吞键，会话自决 }
  if AEv.Code = kcEsc then
  begin
    if Unsaved and not FCloseArmed then
    begin
      FCloseArmed := True;               { 首按：只 arm + 丢弃提示（零 effect） }
      FNote := kDiscardHintText;
      Exit(ekoConsumed);
    end;
    Exit(ekoClose);                      { 干净 ∨ 已 arm：会话回树页 }
  end;
  FCloseArmed := False;                  { 非 Esc 键解除臂（继续操作即撤确认） }
  case AEv.Code of
    kcChar:
      if kmCtrl in AEv.Modifiers then
      begin
        { Ctrl+S / Ctrl+E 先于 buffer 拦截（E1.5 两 effect）；其余 Ctrl+字母只认
          core 认领的 A/C/X/V/Z/Y/D，未认领的一律不委派（core 会把字母
          InsertChar 进 buffer，E1.6） }
        if CtrlLetterIs(AEv.Ch, 's') then
          Exit(ekoNeedSave)
        else if CtrlLetterIs(AEv.Ch, 'e') then
          Exit(ekoNeedExternal)
        else if CtrlLetterIs(AEv.Ch, 'a') or CtrlLetterIs(AEv.Ch, 'c') then
          FEditor.HandleKey(AEv)         { 全选/复制：纯读委派，不置脏 }
        else if CtrlLetterIs(AEv.Ch, 'x') or CtrlLetterIs(AEv.Ch, 'v') or
          CtrlLetterIs(AEv.Ch, 'z') or CtrlLetterIs(AEv.Ch, 'y') or
          CtrlLetterIs(AEv.Ch, 'd') then
        begin
          if DelegateEdit(AEv) then      { 剪/贴/撤/重/删行：委派 + 变更探测 }
            NoteEdited;
        end;
      end
      else if not (kmAlt in AEv.Modifiers) then
      begin
        if DelegateEdit(AEv) then        { 可打印字符（无 Ctrl/Alt）委派 }
          NoteEdited;
      end;
    kcEnter, kcTab, kcBackspace, kcDelete:
      if DelegateEdit(AEv) then          { Enter 走 InsertNewline；Tab 现状 no-op }
        NoteEdited;
    kcLeft, kcRight, kcUp, kcDown, kcHome, kcEnd, kcPageUp, kcPageDown:
      FEditor.HandleKey(AEv);            { 移动/选区/词移：不改内容 }
  else
    begin end;                           { kcBackTab/kcInsert/kcF 等：吞键不委派 }
  end;
  Result := ekoConsumed;                 { 编辑页吃掉其余键（含 Alt+PgUp/Dn 切页） }
end;

procedure TEditorFile.ClampTop(AVisibleRows: Integer);
var
  LMax: Integer;
begin
  LMax := LineCount - AVisibleRows;
  if LMax < 0 then
    LMax := 0;
  if FTopRow > LMax then
    FTopRow := LMax;
  if FTopRow < 0 then
    FTopRow := 0;
end;

procedure TEditorFile.FollowCursor(AVisibleRows: Integer);
begin
  if FEditor = nil then
  begin
    ClampTop(AVisibleRows);
    Exit;
  end;
  FTopRow := EditorPageTop(FEditor.CursorRow, FTopRow, AVisibleRows);
  ClampTop(AVisibleRows);
end;

function TEditorFile.TopRow: Integer;
begin
  Result := FTopRow;
end;

function TEditorFile.SaveBegin(out APath, AText: string): Boolean;
var
  LStarted: Boolean;
begin
  APath := '';
  AText := '';
  Result := False;
  if not FOpen then
    Exit;
  FDoc := FileSaveBegin(FDoc, LStarted);
  if not LStarted then
    Exit;                                { 仅 fdsDirty 起存（saving/失败/clean 不重入） }
  APath := FPath;
  AText := EditorContent;
  FCloseArmed := False;
  Result := True;
end;

procedure TEditorFile.SaveFinished(AOk: Boolean; const ANote: string);
begin
  if not FOpen then
    Exit;
  FDoc := FileSaveFinished(FDoc, AOk);
  FCloseArmed := False;
  if AOk then
    FNote := ''
  else
    FNote := ANote;                      { 失败不静默（E1.6） }
end;

procedure TEditorFile.ExternalSeed(out APath, AText: string);
begin
  APath := '';
  AText := '';
  if not FOpen then
    Exit;
  APath := FPath;
  AText := EditorContent;                { 种子 = 当前 buffer（stale 指纹由桥侧判） }
end;

procedure TEditorFile.ApplyExternal(const ANewText: string);
begin
  if not FOpen then
    Exit;
  { 只写回 buffer 并置脏：落盘仍走 Ctrl+S（写入路径单源，E1.6）。
    ReplaceContent 单撤销步（一次 Undo 回写回前全文）；光标位归 0（光标/选区
    文件语义归 W2c T4）。 }
  FEditor.ReplaceContent(ANewText, 0);
  FCloseArmed := False;
  NoteEdited;
end;

function TEditorFile.ContentDirty: Boolean;
begin
  { 泵欠账口径：内容变更且未 Resync 前恒 True（行表取值虽已懒重建，升级面重灌
    与新任务生成仍以 Resync 为唯一入口，故不随懒重建清零） }
  Result := FContentDirty;
end;

function TEditorFile.Resync: Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;                                { 无面可同步 }
  if not FContentDirty then
    Exit;                                { 无欠账即无推进（loop 以返回值判重绘） }
  RebuildLines;                          { ① 行表重建（全文，T1 基线） }
  FContentDirty := False;
  if FHighlight = nil then
    Exit(True);                          { 无升级面：行表已重建即本轮推进 }
  FHighlight.SetLines(FLines);           { ② 全文重灌 + Invalidate(0)（SetLines 内含） }
  Inc(FJobId);                           { ③ 新任务（JobId/Gen 递增） }
  Inc(FGen);
  FJob.JobId := FJobId;
  FJob.Path := FPath;
  FJob.Gen := FGen;
  FJob.Lang := FLang;
  FFrontier := -1;                       { 前沿归 -1：整篇重新欠账 }
  Result := True;
end;

function TEditorFile.QueuePtr: PHighlightQueue;
begin
  Result := @FQueue;
end;

function TEditorFile.JobRec: THighlightJob;
begin
  Result := FJob;
end;

function TEditorFile.AcceptJob(const AJob: THighlightJob): Boolean;
begin
  { 五校验（job_id + path + theme + gen + lang 全等，零 JobId 永不接受）；
    stale 取件即丢弃。无升级面时一律拒收（无面可升级） }
  Result := (FHighlight <> nil) and HighlightJobAccept(AJob, FJob);
end;

function TEditorFile.Frontier: Integer;
begin
  Result := FFrontier;
end;

procedure TEditorFile.AcceptAdvance(AValue: Integer);
var
  LMax: Integer;
begin
  if FHighlight = nil then
    Exit;
  if AValue > FFrontier then
    FFrontier := AValue;                 { 单调推进：不回退（stale 迟到不缩前沿） }
  LMax := LineCount - 1;
  if FFrontier > LMax then
    FFrontier := LMax;                   { 越上界钳到末行（行数变化后仍自洽） }
  if FFrontier < -1 then
    FFrontier := -1;
end;

function TEditorFile.HighlightActive: Boolean;
begin
  { 欠账：升级面在场 ∧ 前沿未到末行（loop 据此进 16ms 快拍，E1.5） }
  Result := (FHighlight <> nil) and (FFrontier < LineCount - 1);
end;

end.
