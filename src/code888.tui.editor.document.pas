unit code888.tui.editor.document;

{**
 * editor.document — 打开文件状态机（T3.1 拆分后的最底层）。
 *
 * 持有：core `IInputEditor` 文档、影子撤销、脏态机（`editor.doc`）、
 * `TFileShape`（行尾/BOM/编码）、高亮升级面与合流队列、逐行 token 世代、
 * 内容前沿。行几何（`LineText`/`LineView`/`LineWindow`/`LineStartByte`/
 * `LineBodyEnd`/`RowOfByte`）也在这里，因为 buffer 是该层唯一真源。
 *
 * 上层（view/command/decor/facade）通过继承链扩展；本层只定义虚钩子
 * `AfterOpen`/`AfterClose`/`AfterEdit`/`OnBaselineReset`/`AddMemoryBytes`，
 * 不反向依赖上层。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.editor.doc,
  code888.tui.editor.highlight,
  nextpas.core.text.buffer,
  nextpas.core.tui.widget.input_editor;

const
  { E3-T6 只读降级：页头原因与编辑拒绝的唯一文案源。 }
  EditorReadOnlyHeaderNote = '只读：超出编辑帽';
  EditorReadOnlyEditNote = '只读面：编辑与保存已禁用（Esc 关闭）';
  { T4.7 回写 fail-soft：目标编码不可映射新码位（GBK/Latin-1）→ 无损回落
    UTF-8，形状归 UTF-8，页脚明确提示（不静默丢字）。 }
  EditorEncodingFallbackNote = '原编码无法表示新字符 · 已无损改存为 UTF-8';

  { 编辑缓冲行帽：行数 ≤ 字节数 + 1（每行至少 0 字节，末行可无换行）。 }
  kBufferMaxLines = CODE888_TUI_FILE_MAX_BYTES + 1;

type
  { 打开裁决单枚举（T3.5）：唯一声明在 `editor.doc`（下层），本单元别名
    导出以保持既有消费者 API；`EditorOpenVerdictOf` 追加 IO 失败臂。 }
  TEditorOpenVerdict = code888.tui.editor.doc.TEditorOpenVerdict;

  { 合流队列指针别名（队列记录与纯函数归 editor.highlight）。 }
  PHighlightQueue = ^THighlightQueue;

  { 打开文件状态机（继承链最底层）。 }
  TEditorFileBase = class
  protected
    FEditor: IInputEditor;
    FShadow: IInputEditor;
    FShadowPath: string;
    FDoc: TFileDoc;
    FHighlight: TEditorHighlight;
    FShape: TFileShape;
    FSpanGen: Integer;
    FPath: string;
    FLang: TLangId;
    FNote: string;
    FJob: THighlightJob;
    FQueue: THighlightQueue;
    FJobId: Int64;
    FGen: Int64;
    FTokRevision: Int64;
    FTokGens: array of Int64;
    FFrontier: Integer;
    FOpen: Boolean;
    FCloseArmed: Boolean;
    FReadOnly: Boolean;
    FHighlightMaxLines: Integer;
    FSaveEncodingFallback: Boolean;      { T4.7：本次保存触发编码回落 }

    { 上层钩子（本层不反向依赖）。 }
    procedure AfterOpen; virtual;
    procedure AfterClose; virtual;
    procedure AfterEdit(const ASpan: TEditorEditSpan); virtual;
    procedure OnBaselineReset; virtual;
    procedure AddMemoryBytes(var ABytes: Int64); virtual;

    function Unsaved: Boolean;
    procedure NoteEdited;
    function SourceTailEmpty: Boolean;
    procedure GetLineP(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    function LineBodyEnd(ARow: Integer): Integer;
    function RowOfByte(AByte: Integer): Integer;
  public
    constructor Create; virtual;
    destructor Destroy; override;

    function Open(const APath, AText: string; ALang: TLangId;
      AEol: TFileEol = feLf; AHasBom: Boolean = False;
      AReadOnly: Boolean = False): Boolean;
    function OpenShape(const APath, AText: string; ALang: TLangId;
      const AShape: TFileShape; AReadOnly: Boolean = False): Boolean;
    procedure Close;

    function UndoBytes: Int64;
    function MemoryBytes: Int64;
    function IsOpen: Boolean;
    function ReadOnly: Boolean;
    function PathText: string;
    function Lang: TLangId;
    function DirtyFlag: TFileDirtyFlag;
    function DirtyMark: string;
    function NoteText: string;
    procedure SetNote(const AValue: string);
    function EditorContent: string;
    function Editor: IInputEditor;
    function Highlight: TEditorHighlight;
    function HasUpgrade: Boolean;

    function LineText(AIndex: Integer): string;
    procedure LineView(AIndex: Integer; out AP: PAnsiChar; out ALen: Integer);
    function LineWindow(ATop, ACount: Integer;
      var AStartBytes: array of Integer): Integer;
    function LineStartByte(ARow: Integer): Integer;

    function SaveBegin(out APath, AText: string): Boolean;
    procedure SaveFinished(AOk: Boolean; const ANote: string);
    procedure ExternalSeed(out APath, AText: string);
    procedure ApplyExternal(const ANewText: string);

    function QueuePtr: PHighlightQueue;
    function JobRec: THighlightJob;
    function AcceptJob(const AJob: THighlightJob): Boolean;
    function Frontier: Integer;
    function Gen: Int64;
    function LineTokGen(AIndex: Integer): Int64;
    function TokenRevision: Int64;
    procedure AcceptAdvance(AValue: Integer;
      ATokenizedTo: Integer = High(Integer));
    function HighlightActive: Boolean;
  end;

{ 打开裁决（纯函数；editor.doc.FileOpenCheck 单源）。 }
const
  { 枚举值转发（Pascal 类型别名不导出成员；保持 `document.eov*` 旧调用点）。 }
  eovOk = code888.tui.editor.doc.eovOk;
  eovOverCap = code888.tui.editor.doc.eovOverCap;
  eovReadOnlyOverCap = code888.tui.editor.doc.eovReadOnlyOverCap;
  eovBinary = code888.tui.editor.doc.eovBinary;
  eovBadEncoding = code888.tui.editor.doc.eovBadEncoding;
  eovIoError = code888.tui.editor.doc.eovIoError;

function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;

{ 归一（纯函数；editor.doc.FileShapeNormalize 单源）。 }
function EditorTextNormalize(const AText: string; out AOut: string): Boolean;

implementation

const
  { 脏标（与 TFileDirtyFlag 四态一一对应；E1.3 四取值：'' / ' ●' / ' …' / ' !'）。
    fdsSaving 含「存中又被编辑」——editor.doc.FileDirtyMark 只置 PendingEdit，
    Dirty 保持 fdsSaving，故存中编辑仍是 `' …'`，存完才落 dirty/clean。 }
  kDirtyMarkSaving = ' …';
  kDirtyMarkDirty = ' ●';
  kDirtyMarkFailed = ' !';


procedure TEditorFileBase.AfterOpen;
begin
end;

procedure TEditorFileBase.AfterClose;
begin
end;

procedure TEditorFileBase.AfterEdit(const ASpan: TEditorEditSpan);
begin
end;

procedure TEditorFileBase.OnBaselineReset;
begin
end;

procedure TEditorFileBase.AddMemoryBytes(var ABytes: Int64);
begin
end;


constructor TEditorFileBase.Create;
begin
  inherited Create;
  FDoc := FileDocClean;
  FJob := Default(THighlightJob);
  HighlightQueueInit(FQueue);
  FSpanGen := 0;
  FShadow := nil;
  FShadowPath := '';
  FJobId := 0;
  FTokRevision := 0;
  FTokGens := nil;
  FFrontier := -1;
  FOpen := False;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FCloseArmed := False;
  FShape := FileShapeOf(feLf, False);
  FReadOnly := False;
  FHighlightMaxLines := 0;
  FSaveEncodingFallback := False;
end;

destructor TEditorFileBase.Destroy;
begin
  FHighlight.Free;
  FEditor := nil;
  FShadow := nil;
  inherited Destroy;
end;

function TEditorFileBase.Open(const APath, AText: string; ALang: TLangId;
  AEol: TFileEol; AHasBom: Boolean; AReadOnly: Boolean): Boolean;
begin
  Result := OpenShape(APath, AText, ALang, FileShapeOf(AEol, AHasBom), AReadOnly);
end;

function TEditorFileBase.OpenShape(const APath, AText: string; ALang: TLangId;
  const AShape: TFileShape; AReadOnly: Boolean): Boolean;
begin
  Result := False;
  if APath = '' then
    Exit;                                { 无路径不建编辑面（fail-closed） }
  Close;                                 { 换文件：旧面全清（含升级面/队列/前沿） }
  { 影子撤销（E3-T7）：同路径且盘上文与关闭时 buffer 逐字节相同 → 复用同一
    core buffer（撤销/重做栈与内容快照保留），只把光标归 0；路径不同或盘上
    文已变 → 弃影子新建（旧撤销栈对不上新文，续用会撤出用户没见过的内容）。 }
  if (FShadow <> nil) and (FShadowPath = APath) and
     (FShadow.Content = AText) then
  begin
    FEditor := FShadow;
    FShadow := nil;
    FShadowPath := '';
    FEditor.MoveTo(0);                   { 光标复位：只移光标，不进撤销栈 }
  end
  else
  begin
    FShadow := nil;
    FShadowPath := '';
    FEditor := TInputEditor.NewWithMaxLines(kBufferMaxLines);
    { T2.4：打开/重载是文档基线，不产生撤销步（旧快照模型的「首载步」
      在 0 字节快照下不可见；patch 模型若保留会立刻点亮撤销提示）。 }
    FEditor.ResetContent(AText, 0);
  end;
  { 逐行世代按 buffer 行数一次备好（80KB/10k 行）：冷开泵只递增，不在预算内
    长数组。须在 FEditor 定下之后取长度。 }
  System.SetLength(FTokGens, FEditor.LineCount);
  FSpanGen := FEditor.EditSpan.Gen;
  FPath := APath;
  FLang := ALang;
  FShape := AShape;                      { 保存形状：归一前采集、随开记录 }
  FReadOnly := AReadOnly;                { E3-T6 只读降级（写帽..读帽） }
  FDoc := FileDocClean;
  FOpen := True;
  Inc(FGen);                             { 文档世代：每次打开唯一（行缓存源标识） }
  { 升级面在场条件 = caps（字节 ∧ **逻辑行数**）∧ 语言有 core 现货（pascal/json/
    toml/shell/python/yaml + R38 diff/markdown）；任一不满足即留首屏行级（E1.6：
    HasUpgrade 恒 False）。行数口径：buffer `LineCount` 是 caret 行数（含空
    尾行），caps 必须按逻辑行数判——否则「10000 行、以 LF 收尾」的常规文件
    （10001 行）永远拿不到升级面。 }
  if HighlightCapsOk(FEditor.ByteLen,
    EditorLogicalLineCount(FEditor.LineCount, SourceTailEmpty),
    FHighlightMaxLines) then
  begin
    FHighlight := TEditorHighlight.Create(ALang, @GetLineP,
      FEditor.LineCount);
    if not FHighlight.HasDocUpgrade then
    begin
      FHighlight.Free;                   { 无现货高亮器：不留空升级面 }
      FHighlight := nil;
    end
    else
    begin
      Inc(FJobId);                       { 新任务（JobId 递增；零值永不接受） }
      FJob.JobId := FJobId;
      FJob.Path := APath;
      FJob.ThemeId := 0;                 { T1 无主题切换面：主题位恒 0（五校验留位） }
      FJob.Gen := FGen;
      FJob.Lang := ALang;
      FFrontier := -1;                   { 前沿归 -1：整篇欠账（冷开首帧即首屏行级） }
    end;
  end;
  AfterOpen;
  Result := True;
end;

procedure TEditorFileBase.Close;
begin
  if FEditor <> nil then
  begin
    FShadow := FEditor;
    FShadowPath := FPath;
  end;
  FEditor := nil;
  FHighlight.Free;
  FHighlight := nil;
  FSpanGen := 0;
  FDoc := FileDocClean;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FJob := Default(THighlightJob);
  HighlightQueueInit(FQueue);
  FJobId := 0;
  FTokRevision := 0;
  FTokGens := nil;
  FFrontier := -1;
  FOpen := False;
  FCloseArmed := False;
  FShape := FileShapeOf(feLf, False);
  FReadOnly := False;
  AfterClose;
end;

function TEditorFileBase.IsOpen: Boolean;
begin
  Result := FOpen;
end;

function TEditorFileBase.UndoBytes: Int64;
begin
  { 只读面无用户撤销语义（首载那一步不是用户操作）→ 恒 0，页脚不亮撤销提示 }
  if (not FOpen) or (FEditor = nil) or FReadOnly then
    Exit(0);
  Result := FEditor.UndoBytes;
end;

function TEditorFileBase.MemoryBytes: Int64;
begin
  Result := 0;
  if FEditor <> nil then
    Inc(Result, FEditor.MemoryBytes);
  AddMemoryBytes(Result);
end;

function TEditorFileBase.ReadOnly: Boolean;
begin
  Result := FReadOnly;
end;

function TEditorFileBase.PathText: string;
begin
  Result := FPath;
end;

function TEditorFileBase.Lang: TLangId;
begin
  Result := FLang;
end;

function TEditorFileBase.DirtyFlag: TFileDirtyFlag;
begin
  Result := FDoc.Dirty;
end;

function TEditorFileBase.DirtyMark: string;
begin
  case FDoc.Dirty of
    fdsDirty: Result := kDirtyMarkDirty;
    fdsSaving: Result := kDirtyMarkSaving;
    fdsSaveFailed: Result := kDirtyMarkFailed;
  else
    Result := '';                        { fdsClean }
  end;
end;

function TEditorFileBase.NoteText: string;
begin
  Result := FNote;
end;

procedure TEditorFileBase.SetNote(const AValue: string);
begin
  FNote := AValue;
end;

function TEditorFileBase.Unsaved: Boolean;
begin
  Result := (FDoc.Dirty = fdsDirty) or (FDoc.Dirty = fdsSaving) or
    (FDoc.Dirty = fdsSaveFailed);
end;

procedure TEditorFileBase.LineView(AIndex: Integer; out AP: PAnsiChar;
  out ALen: Integer);
var
  LView: TBufferLineView;
begin
  AP := nil;
  ALen := 0;
  if (FEditor = nil) or (AIndex < 0) then
    Exit;
  LView := FEditor.LineView(AIndex);
  ALen := Integer(LView.Text.Len);
  if ALen > 0 then
    AP := LView.Text.Data;
end;

procedure TEditorFileBase.GetLineP(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  LineView(LineIndex, P, Len);
end;

procedure TEditorFileBase.NoteEdited;
var
  LSpan: TEditorEditSpan;
begin
  if FEditor = nil then
    Exit;
  LSpan := FEditor.EditSpan;
  if LSpan.Gen = FSpanGen then
    Exit;
  FSpanGen := LSpan.Gen;
  Inc(FTokRevision);
  FDoc := FileDirtyMark(FDoc);
  if FHighlight <> nil then
    FHighlight.ApplySpan(LSpan, FEditor.LineCount);
  { 前沿回拉（内容改动后整篇欠账）：单调只回退，不越过 -1。 }
  if FHighlight <> nil then
  begin
    if LSpan.Row - 1 < FFrontier then
      FFrontier := LSpan.Row - 1;
    if FFrontier < -1 then
      FFrontier := -1;
  end;
  AfterEdit(LSpan);
end;

function TEditorFileBase.SourceTailEmpty: Boolean;
var
  LView: TBufferLineView;
begin
  if FEditor = nil then
    Exit(True);
  if FEditor.LineCount <= 0 then
    Exit(True);
  LView := FEditor.LineView(FEditor.LineCount - 1);
  Result := LView.Text.Len = 0;
end;

function TEditorFileBase.LineText(AIndex: Integer): string;
begin
  if (FEditor = nil) or (AIndex < 0) then
    Exit('');
  Result := FEditor.LineText(AIndex);    { buffer 越界 → ''（同旧行表） }
end;

function TEditorFileBase.LineWindow(ATop, ACount: Integer;
  var AStartBytes: array of Integer): Integer;
var
  LCount: Integer;
begin
  Result := 0;
  if ACount > System.Length(AStartBytes) then
    ACount := System.Length(AStartBytes);
  if ACount <= 0 then
    Exit;
  if FEditor = nil then
    Exit;
  LCount := FEditor.LineCount;
  if ATop < 0 then
    ATop := 0;
  { buffer 行首（0 基绝对字节；空文本亦保有行 0 = [0]），与
    CaretByte/SelectionSpan 同坐标系；直读行索引 O(窗行数)。 }
  while (Result < ACount) and (ATop + Result < LCount) do
  begin
    AStartBytes[Result] := Integer(FEditor.LineStart(ATop + Result));
    Inc(Result);
  end;
end;

function TEditorFileBase.LineStartByte(ARow: Integer): Integer;
var
  LCount: Integer;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  LCount := FEditor.LineCount;
  if LCount <= 0 then
    Exit;
  if ARow < 0 then
    ARow := 0
  else if ARow >= LCount then
    ARow := LCount - 1;
  Result := Integer(FEditor.LineStart(ARow));
end;

function TEditorFileBase.LineBodyEnd(ARow: Integer): Integer;
var
  LCount, LStart: Integer;
  LView: TBufferLineView;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  LCount := FEditor.LineCount;
  if LCount <= 0 then
    Exit(Integer(FEditor.ByteLen));
  if ARow < 0 then
    ARow := 0
  else if ARow >= LCount then
    ARow := LCount - 1;
  LStart := Integer(FEditor.LineStart(ARow));
  LView := FEditor.LineView(ARow);
  Result := LStart + Integer(LView.Text.Len);
end;

function TEditorFileBase.RowOfByte(AByte: Integer): Integer;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  if FEditor.LineCount <= 0 then
    Exit;
  Result := FEditor.LineOfByte(AByte);   { O(log n)，越界 clamp }
end;

function TEditorFileBase.EditorContent: string;
begin
  if FEditor = nil then
    Result := ''
  else
    Result := FEditor.Content;
end;

function TEditorFileBase.Editor: IInputEditor;
begin
  Result := FEditor;
end;

function TEditorFileBase.Highlight: TEditorHighlight;
begin
  Result := FHighlight;
end;

function TEditorFileBase.HasUpgrade: Boolean;
begin
  Result := FHighlight <> nil;
end;

function TEditorFileBase.SaveBegin(out APath, AText: string): Boolean;
var
  LStarted, LEncodeOk: Boolean;
begin
  APath := '';
  AText := '';
  Result := False;
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;     { 只读面保存 fail-closed（不静默） }
    Exit;
  end;
  FDoc := FileSaveBegin(FDoc, LStarted);
  if not LStarted then
    Exit;                                { 仅 fdsDirty 起存（saving/失败/clean 不重入） }
  APath := FPath;
  { T4.7 保存形状回写（E1.6）：buffer 恒 LF/无 BOM → 目标行尾 → 原编码字节。
    FileShapeEncodeChecked 在目标编码不可映射新码位时 AOk=False 并无损回落
    UTF-8 字节；此时把 FShape 归 UTF-8/无 BOM（后续保存一致），置回落旗标，
    SaveFinished 落提示——fail-soft 绝不静默丢字。 }
  AText := FileShapeEncodeChecked(EditorContent, FShape, LEncodeOk);
  if not LEncodeOk then
  begin
    FShape.Encoding := feUtf8;
    FShape.HasBom := False;
  end;
  FSaveEncodingFallback := not LEncodeOk;
  FCloseArmed := False;
  Result := True;
end;

procedure TEditorFileBase.SaveFinished(AOk: Boolean; const ANote: string);
begin
  if not FOpen then
    Exit;
  FDoc := FileSaveFinished(FDoc, AOk);
  FCloseArmed := False;
  if AOk then
  begin
    if FSaveEncodingFallback then
      FNote := EditorEncodingFallbackNote   { T4.7：回落提示不被成功清空 }
    else
      FNote := '';
    FSaveEncodingFallback := False;
    OnBaselineReset;
  end
  else
  begin
    FNote := ANote;
    FSaveEncodingFallback := False;
  end;
end;

procedure TEditorFileBase.ExternalSeed(out APath, AText: string);
var
  LOk: Boolean;
begin
  APath := '';
  AText := '';
  if not FOpen then
    Exit;
  APath := FPath;
  { T4.7：种子按**文件原编码/行尾/BOM**回写（与保存同一 FileShapeEncodeChecked
    单源），外部编辑器看到的是文件原生字节；读回经 ApplyExternal →
    FileShapeDecode 恢复同一形状。UTF-8/LF/无 BOM 面零改写（既有门测
    「seed = current buffer」仍成立）。编码回落时同样 lossless。 }
  AText := FileShapeEncodeChecked(EditorContent, FShape, LOk);
end;

procedure TEditorFileBase.ApplyExternal(const ANewText: string);
var
  LText: string;
  LShape: TFileShape;
  LDecodeOk: Boolean;
begin
  if not FOpen then
    Exit;
  { T2.5：外编与打开共用文件形状单源——ANewText 是盘上原始字节，先采集
    形状（行尾/BOM/编码）再归一到 LF；保存按新形状回写。只写回 buffer 并
    置脏：落盘仍走 Ctrl+S（写入路径单源，E1.6）。ReplaceContent 单撤销步
    （一次 Undo 回写回前全文）；光标位归 0。 }
  { T4.7：与打开同一单源（原始字节 → 检测/解码/形状/归一）。FileShapeDecode
    的 Result 是「是否归一」而非「是否成功」，故显式接收；AOk=False（解码失败）
    时 fail-soft 保留原稿：不写 buffer、不改形状、不置脏。 }
  FileShapeDecode(ANewText, LShape, LText, LDecodeOk);
  if not LDecodeOk then
    Exit;
  FShape := LShape;
  FEditor.ReplaceContent(LText, 0);
  FCloseArmed := False;
  NoteEdited;
  { 只读面：外部写回 = 盘上内容更新视图，不是用户编辑 → 不置脏（保存本就
    禁用，脏标只会误导）。内容/行表/升级面仍走同一条跨度入口。 }
  if FReadOnly then
  begin
    FDoc := FileDocClean;
    OnBaselineReset;
  end;
end;

function TEditorFileBase.QueuePtr: PHighlightQueue;
begin
  Result := @FQueue;
end;

function TEditorFileBase.JobRec: THighlightJob;
begin
  Result := FJob;
end;

function TEditorFileBase.AcceptJob(const AJob: THighlightJob): Boolean;
begin
  { 五校验（job_id + path + theme + gen + lang 全等，零 JobId 永不接受）；
    stale 取件即丢弃。无升级面时一律拒收（无面可升级） }
  Result := (FHighlight <> nil) and HighlightJobAccept(AJob, FJob);
end;

function TEditorFileBase.Frontier: Integer;
begin
  Result := FFrontier;
end;

function TEditorFileBase.Gen: Int64;
begin
  Result := FGen;
end;

function TEditorFileBase.TokenRevision: Int64;
begin
  Result := FTokRevision;
end;

function TEditorFileBase.LineTokGen(AIndex: Integer): Int64;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FTokGens)) then
    Exit(0);
  Result := FTokGens[AIndex];
end;

procedure TEditorFileBase.AcceptAdvance(AValue, ATokenizedTo: Integer);
var
  LMax, LI, LFrom, LTo: Integer;
begin
  if FHighlight = nil then
    Exit;
  LFrom := FFrontier + 1;
  if AValue > FFrontier then
    FFrontier := AValue;                 { 单调推进：不回退（回拉另有 PullFrontier） }
  LMax := FEditor.LineCount - 1;
  if FFrontier > LMax then
    FFrontier := LMax;                   { 越上界钳到末行（行数变化后仍自洽） }
  if FFrontier < -1 then
    FFrontier := -1;
  { 逐行 token 世代：只对「本拍真正请求分词」的行递增。冷开按 64 行整块扫，
    整块都真分词；编辑后按 1 行步进，状态稳定短路只动本行——1 行 1 miss。 }
  LTo := ATokenizedTo;
  if LTo > FFrontier then
    LTo := FFrontier;
  if LTo < LFrom then
    Exit;
  if System.Length(FTokGens) < LTo + 1 then
  begin
    LI := System.Length(FTokGens);
    System.SetLength(FTokGens, LTo + 1);
    while LI <= LTo do
    begin
      FTokGens[LI] := 0;
      Inc(LI);
    end;
  end;
  for LI := LFrom to LTo do
    Inc(FTokGens[LI]);
end;

function TEditorFileBase.HighlightActive: Boolean;
begin
  { 欠账：升级面在场 ∧ 前沿未到末行（loop 据此进 16ms 快拍，E1.5）。
    内容改动即回拉前沿（NoteEdited ④），故本判据同时是「内容欠账」判据——
    旧面另立的 `ContentDirty/Resync` 双判据（全文重扫 + 全量重灌）已随 W2a 退役。 }
  Result := (FHighlight <> nil) and (FFrontier < FEditor.LineCount - 1);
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
  { tfrOk：帽门复用 FileOpenCheck 单源（写帽内 ok / 写帽..读帽 = 只读降级 /
    读帽外拒）；调用方 ACap 更窄时超出部分同样按只读降级（不再整卡拒绝）。
    NUL/编码两门不变，判定序 = 帽 → NUL → 编码。 }
  case FileOpenCheck(AByteLen, AHasNul, AValidUtf8) of
    eovOverCap: Result := eovOverCap;
    eovReadOnlyOverCap: Result := eovReadOnlyOverCap;
    eovBinary: Result := eovBinary;
    eovBadEncoding: Result := eovBadEncoding;
  else
    if AByteLen > ACap then
      Result := eovReadOnlyOverCap
    else
      Result := eovOk;
  end;
end;

function EditorTextNormalize(const AText: string; out AOut: string): Boolean;
begin
  { 文件形状单源（editor.doc）：剥 BOM + core text.newlines 归一到 LF。 }
  Result := FileShapeNormalize(AText, AOut);
end;

end.
