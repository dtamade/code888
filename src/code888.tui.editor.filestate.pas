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
 * `editor.highlight`（TEditorHighlight + 合流队列 + 任务记录），行表 =
 * core `nextpas.core.text.lineindex`（caret 模型，与 buffer 同形）。本单元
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
 * §E1.6 逐条对应（W2a 热路径改：docs/remediation.md §T2 裁决 C）：
 * - 打开：`EditorTextNormalize` = BOM 剥离 + `CRLF/CR → LF`（内存编辑模型恒
 *   LF）；保存形状（**首个现存行尾** + BOM 在场；借 codex apply-patch
 *   `LineEnding` 首现口径）由调用方在归一前采集、经 `Open` 记录，`SaveBegin`
 *   按记录回写（LF/无 BOM 面零改写）。`Open` 只收已归一文本，并**在内部**裁 caps
 *   （调用方不再预扫全文自行切分——旧面每开一个文件多付一遍全文切分）。
 * - 打开门：`EditorOpenVerdictOf` 与 `editor.doc.FileOpenCheck` 单源（超帽恒判
 *   `AByteLen > ACap`）。
 * - 高亮：`HighlightCapsOk`（字节帽 = 文件帽（R28 并帽：消灭 512KiB–1MiB
 *   死带）/ 10000 **逻辑行**；行数口径见 `EditorLogicalLineCount`）或语言无
 *   core 现货 → 不建
 *   升级面（`HasUpgrade` 恒 False），留首屏行级；分片步长
 *   `CODE888_TUI_EDIT_HIGHLIGHT_SLICE`（泵每拍取 `Frontier + SLICE` 行为目标，
 *   文档内部再限步）。
 * - 行表（W2a 换）：**caret 模型**（行数 = 1 + #10 数，与 core `IInputEditor.
 *   LineCount`/`CursorRow` 同形，空文也占 1 行），由 core `text.lineindex`
 *   建（`LineIndexBuildEditor`，冷开一次 O(全文) 且与首屏共用）与增量拼接
 *   （`LineIndexSplice`，O(改动字节 + 尾行数)）维护，唯一写点 = `NoteEdited`。
 *   旧模型「末换行不产空尾行」会让末行光标落在行表外（页头显示 `2/1`、成帧
 *   丢光标行）——W2a 一并钉齐为 caret 模型（差分腿对 core `LineIndexBuildEditor`）。
 * - 内容改动（W2a 换掉 `Resync` 全文重建/全量重灌）：唯一入口读 core
 *   `IInputEditor.EditSpan`（改动前坐标；`Gen` 未变即无内容变更），
 *   ① 镜像 `FSource`（唯一副本，逐键只此一次全文拷贝；不共享 buffer 的
 *   `FText`，否则 buffer 每次改动都要整篇 COW）→
 *   ② 行表按跨度拼接 → ③ 升级面 `ApplySpan`（增量失效，core
 *   `NotifySyntaxRange` 同形）→ ④ 高亮前沿回拉 `min(Frontier, 改动行 - 1)`
 *   （本行之前必然仍干净，本行之后未验证）。泵据此一拍内跳满真实干净前缀
 *   （`UpgradeToLine` 返 `CleanLineCount`），不再整篇重清。
 * - 保存失败：buffer 与 `fdsSaveFailed` 态保留（`editor.doc` 保证）+ note 落
 *   本单元，不静默。
 * - 外部编辑：`ApplyExternal` 只写回 buffer 并置脏（落盘仍走 Ctrl+S 单源）；
 *   走整文替换跨度 → 行表整篇重建 + 前沿归 -1（同一条跨度入口，无第二条路）。
 * - 键委派边界：只委派可打印字符（无 Ctrl/Alt）、Backspace/Delete/方向/
 *   Home/End/PgUp/PgDn 与编辑器自有 Ctrl 集 A/C/X/V/Z/Y/D；**其余 Ctrl+字母
 *   不委派**——core 未认领的 Ctrl+字母落 `InsertChar(K.Ch)`，会把字母写进
 *   buffer。Enter/Tab/BackTab 走编辑器语义臂（E3-T1）：Enter = 继承前导空白 +
 *   语言块增量（`EditorEnterText` 纯表）；Tab = 插 `#9`；BackTab/Shift+Tab =
 *   行首反缩进一层。三者都经 core 既有写漏斗（`PasteText`/`ReplaceContent`）
 *   一次落成、各为单撤销步——`InsertChar` 拒 <32（core 白名单尚未落
 *   `origin/main`，AGENTS.md §8），故 Tab 不复用该面，也不自建 buffer 写路径
 *   （CONTRACT §E1.5）。
 * - R27 编辑页语义补口：`LineWindow`（可见行窗起始字节，选区/光标投影取数，
 *   与 core `CaretByte`/`SelectionSpan` 同坐标系）+ `PasteAtCaret`（文件域帽
 *   拒绝不截断 + core 单撤销步插入，内容变更仍走 `NoteEdited` 单入口）。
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
  code888.tui.editor.find,
  code888.tui.editor.highlight,
  nextpas.core.text.lineindex,
  nextpas.core.text.view,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

type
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
  或行尾改写任一即 True）。保存形状（首个现存行尾 + BOM 在场）必须在调用方
  **归一前**从原始文本采集并随 `Open` 传入——归一后信息不可逆；回写见
  `SaveBegin`（E1.6）。 }
function EditorTextNormalize(const AText: string; out AOut: string): Boolean;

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

{ 自动缩进语言族映射（E3-T1，纯函数）：Pascal 词收尾 / Shell 词收尾 /
  Python·YAML 冒号 / JSON·TOML 括号 / 其余不增量。 }
function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;

type
  { 打开的文件（buffer + 脏态机 + 升级面 + 行表四件套；会话持有，Free 释放） }
  TEditorFile = class
  private
    FEditor: IInputEditor;
    FDoc: TFileDoc;
    FHighlight: TEditorHighlight;
    FSource: string;         { 内容镜像：buffer 真源的唯一副本，行提供者零拷贝取指针 }
    FStarts: TLineStarts;    { caret 行表（core text.lineindex 维护；Length = 行数） }
    FSpanGen: Integer;       { 已消费的改动跨度序号（core EditSpan.Gen 镜像） }
    FPath: string;
    FLang: TLangId;
    FNote: string;
    FJob: THighlightJob;
    FQueue: THighlightQueue;
    FJobId: Int64;
    FGen: Int64;
    FTokRevision: Int64;     { 内容世代（每次内容改动 +1；兼容读口） }
    FTokGens: array of Int64; { 逐行 token 世代（泵真正分词该行时 +1） }
    FFrontier: Integer;
    FTopRow: Integer;
    FOpen: Boolean;
    FCloseArmed: Boolean;    { Esc 二次确认臂（脏才 arm） }
    FEol: TFileEol;          { 打开时记录的首个现存行尾（保存回写目标） }
    FHasBom: Boolean;        { 打开时 UTF-8 BOM 在场（保存恰回填一个） }
    { E3-T2 查找态：命中集是 FSource 的字节区间（与 caret/选区同坐标系）；
      匹配单源 = editor.find（本单元只持状态 + 走 core 写漏斗）。 }
    FFindOn: Boolean;
    FFindQuery: string;
    FFindFlags: TEditorFindFlags;
    FFindHits: TEditorFindHits;
    FFindCur: Integer;       { 当前命中下标；-1 = 无 }
    function Unsaved: Boolean;
    procedure NoteEdited;
    procedure SyncSource;
    procedure SyncSourceFrom(const AText: string);
    procedure PullFrontier(AValue: Integer);
    procedure GetLineP(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    procedure DelegateEdit(const AEv: TKeyEvent);
    procedure FindRefresh(APreferOffset: Integer);
  public
    constructor Create;
    destructor Destroy; override;
    { AText 已归一；AEol/AHasBom = 调用方在归一**前**采集的保存形状（首个现存
      行尾 + BOM 在场；缺省 = feLf/无 BOM = 纯 LF 面原样往返）。caps（字节/
      行数）与语言现货都在内部裁——不满足即不建升级面（HasUpgrade 恒 False，
      留首屏行级）。行表建立（O(全文)）在内部一次完成。 }
    function Open(const APath, AText: string; ALang: TLangId;
      AEol: TFileEol = feLf; AHasBom: Boolean = False): Boolean;
    procedure Close;
    function IsOpen: Boolean;
    function PathText: string;
    function Lang: TLangId;
    function DirtyFlag: TFileDirtyFlag;
    function DirtyMark: string;              { '' / ' ●' / ' …' / ' !' }
    function NoteText: string;
    procedure SetNote(const AValue: string);
    function LineCount: Integer;             { O(1)：行表长度（caret 模型） }
    function LineText(AIndex: Integer): string;
    { 行视图（0 拷贝；行体口径与 `LineText` 逐字节相同：行尾符不算行体）。
      越界/空表 → AP=nil、ALen=0。**AP^ 不得解引用**——视图只作「指针 +
      长度」传递（渲染面唯一取行入口，F19：热路径零字符串分配）。
      AP 可为 nil（ALen = 0 时）；与私有 provider 面 `GetLineP` 同一实现。 }
    procedure LineView(AIndex: Integer; out AP: PAnsiChar; out ALen: Integer);
    { R27 行窗访问器（0 拷贝）：填充可见行窗 [ATop, ATop+ACount) 每行的绝对
      起始字节（UTF-8 字节坐标，与 core `CaretByte`/`SelectionSpan` 同坐标系）；
      行数越界即止，返回实际填充行数（≤ ACount）。调用方每帧取一次，供选区
      投影与光标字节→显示列换算（行体文本仍走 `LineText`）。 }
    function LineWindow(ATop, ACount: Integer;
      var AStartBytes: array of Integer): Integer;
    function EditorContent: string;
    function Editor: IInputEditor;
    function Highlight: TEditorHighlight;
    function HasUpgrade: Boolean;            { 升级面在场（caps ∧ 语言现货） }
    function KeyOp(const AEv: TKeyEvent): TEditorKeyOp;
    { R27 编辑页粘贴（evPaste 路由的编辑页端）：文件域帽
      (`CODE888_TUI_FILE_MAX_BYTES`，与打开同帽) 内插入 caret 处——替换选区 =
      core 单撤销步；超帽**拒绝**不截断（返回 False，页脚行文由调用方落）。
      内容变更统一走 `NoteEdited`（镜像/行表/升级面/前沿单入口）。 }
    function PasteAtCaret(const AText: string): Boolean;
    { E3-T1 编辑语义：Tab 插 `#9`（文件保真；渲染展开 CODE888_TUI_TAB_WIDTH）。
      经 core 既有文本插入漏斗 `PasteText`（替换选区 + 单撤销步），不自建
      buffer 写路径（`InsertChar` 拒 <32，见 CONTRACT §E1.5 注）。 }
    function InsertTab: Boolean;
    { E3-T1 反缩进：光标行（有选区则选区覆盖的各行）去掉一层行首空白——
      制表符一层 = 1 字节，空格一层 = 至多 TAB_WIDTH 字节。整篇替换走 core
      `ReplaceContent`（单撤销步；core 每次改动本就快照全文，故不劣于逐字节删）。
      返回是否真发生删除。 }
    function OutdentLine: Boolean;
    { E3-T1 回车缩进文本（纯口径转发）：APrevLine = 当前行光标前的行前缀，
      返回 `#10 + 继承前导 + 块增量`（单撤销步由调用方一次插入完成）。 }
    function IndentTextForEnter(const APrevLine: string): string;
    { 当前行光标前的前缀（0 拷贝源上切片；返回新串供缩进判据）。 }
    function CaretLinePrefix: string;
    { 回车落键：一次插入 `IndentTextForEnter` 结果（单撤销步，含块增量）。 }
    procedure EnterWithIndent;
    procedure ClampTop(AVisibleRows: Integer);   { 页顶钳制（越界回窗内） }
    { 页顶跟随光标（EditorPageTop 单源 + ClampTop 收口；渲染每帧调用，
      ACursorRow = 本帧已取的 buffer 光标行——一帧只走一次光标查询）。
      唯一写点：契约 §E1.3 原面只给读口，装配期补写口见 §E1.3 补注。 }
    procedure FollowCursor(AVisibleRows, ACursorRow: Integer);
    function TopRow: Integer;
    { 保存生命周期：SaveBegin 产出 = buffer（LF）按打开记录编码（首个行尾 +
      BOM；LF/无 BOM 零改写）= 落盘字节（调用方原字节直写，不再变换） }
    function SaveBegin(out APath, AText: string): Boolean;
    procedure SaveFinished(AOk: Boolean; const ANote: string);
    { 外部编辑 }
    procedure ExternalSeed(out APath, AText: string);
    procedure ApplyExternal(const ANewText: string);
    { 高亮泵面（loop 直驱；见 E1.5） }
    function QueuePtr: PHighlightQueue;
    function JobRec: THighlightJob;
    function AcceptJob(const AJob: THighlightJob): Boolean;  { 五校验 }
    function Frontier: Integer;
    { 文件世代（升级面创建时递增；渲染行缓存源标识，E3-T3 W2a 加性读口）。
      无升级面时恒 0——内容键仍覆盖行体变化，正确性不依赖此值。 }
    function Gen: Int64;
    { 逐行 token 世代（E3-T3 W2a 行缓存键）：泵真正分词该行时 +1——
      打字只改本行内容键（1 行 1 miss），上下文未变的后续行保持命中；
      上下文变化时随泵推进逐行失效，不做整页翻位。 }
    function LineTokGen(AIndex: Integer): Int64;
    { 内容世代（每次内容改动 +1；兼容读口，行键不再使用）。 }
    function TokenRevision: Int64;
    { 前沿推进：AValue = 真实干净前缀末行，ATokenizedTo = 本拍真正请求
      分词到的末行；世代只对 (旧前沿, min(AValue, ATokenizedTo)] 递增。 }
    procedure AcceptAdvance(AValue: Integer;
      ATokenizedTo: Integer = High(Integer));
    function HighlightActive: Boolean;       { 欠账：升级面在场 ∧ 前沿未到末行 }

    { ---- E3-T2 查找/替换/跳转（匹配单源 = code888.tui.editor.find） ----
      FindBegin：设查询（smart-case；AWholeWord 整词）并全量重算命中，返回命中数；
      空查询 = 无命中但保持查找态（栏可继续输入）。
      FindStep：当前命中按 ADelta 循环移动（±1，环绕），并把 caret 移到命中起点
      （core `MoveTo`：只动光标、清选区、不进撤销栈）。
      ReplaceCurrent：替换当前命中（单撤销步），当前命中顺移到替换后首个匹配。
      ReplaceAllOccurrences：整篇一次替换（单撤销步），返回替换处数。
      GotoLine：1-based 行号跳转（clamp 到 1..LineCount，行首落 caret）。
      FindClose：退出查找态并清命中/查询（Esc 关栏后状态复位）。 }
    function FindBegin(const AQuery: string; AWholeWord: Boolean): Integer;
    function FindStep(ADelta: Integer): Boolean;
    function ReplaceCurrent(const AWithText: string): Boolean;
    function ReplaceAllOccurrences(const AWithText: string): Integer;
    function GotoLine(ALine: Integer): Boolean;
    procedure FindClose;
    function FindActive: Boolean;
    function FindQuery: string;
    function FindHitCount: Integer;
    function FindCursor: Integer;            { -1 = 无当前命中 }
    function FindHitPtr: PEditorFindHit;     { 帧内借用：FindHitCount 条 }
    function FindHitTruncated: Boolean;      { 命中数达上限被截断 }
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
  { CR 在场探测走 core `text.view`（bytes.ops SIMD `MemFindByte`）单源；
    旧逐字节索引环 244KB 实测 ~0.55ms，SIMD 腿 ~0.02ms。 }
  LHasCr := TStringView.FromStr(LWork).IndexOf(#13) >= 0;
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

function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;
begin
  case ALang of
    lgPascal: Result := eikPascal;
    lgPython, lgYaml: Result := eikColon;
    lgShell: Result := eikShell;
    lgJSON, lgToml: Result := eikBrace;
  else
    Result := eikNone;                   { diff/markdown/text：不增量 }
  end;
end;

{ TEditorFile }

constructor TEditorFile.Create;
begin
  inherited Create;
  FDoc := FileDocClean;
  FJob := Default(THighlightJob);
  HighlightQueueInit(FQueue);            { 值语义记录：Count 用前必须 Init }
  FSource := '';
  FStarts := nil;
  FSpanGen := 0;
  FJobId := 0;
  FGen := 0;
  FTokRevision := 0;
  FTokGens := nil;
  FFrontier := -1;
  FTopRow := 0;
  FOpen := False;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FCloseArmed := False;
  FEol := feLf;
  FHasBom := False;
end;

destructor TEditorFile.Destroy;
begin
  FHighlight.Free;                       { 升级面由本单元持有（buffer 是接口，引用计数自管） }
  FEditor := nil;
  inherited Destroy;
end;

function TEditorFile.Open(const APath, AText: string; ALang: TLangId;
  AEol: TFileEol; AHasBom: Boolean): Boolean;
begin
  Result := False;
  if APath = '' then
    Exit;                                { 无路径不建编辑面（fail-closed） }
  Close;                                 { 换文件：旧面全清（含升级面/队列/前沿） }
  FSource := '';                         { 镜像唯一副本：见 SyncSource 注释 }
  SyncSourceFrom(AText);
  LineIndexBuildEditor(FSource, FStarts);   { 冷开一次 O(全文)；行数 = 行表长度 }
  { 逐行世代按行数一次备好（80KB/10k 行）：冷开泵只递增，不在预算内长数组。
    须在行表建好之后取长度（先前置零会让排空期按 4→8→… 反复重分配）。 }
  System.SetLength(FTokGens, System.Length(FStarts));
  FEditor := TInputEditor.NewWithMaxLines(kBufferMaxLines);
  FEditor.ReplaceContent(AText, 0);      { 首载一条撤销步（一次 Undo 回空文） }
  FSpanGen := FEditor.EditSpan.Gen;      { 首载跨度已由行表/升级面直接建立 }
  FPath := APath;
  FLang := ALang;
  FEol := AEol;                          { 保存形状：归一前采集、随开记录 }
  FHasBom := AHasBom;
  FDoc := FileDocClean;
  FOpen := True;
  { 升级面在场条件 = caps（字节 ∧ **逻辑行数**）∧ 语言有 core 现货（pascal/json/
    toml/shell/python/yaml + R38 diff/markdown）；任一不满足即留首屏行级（E1.6：
    HasUpgrade 恒 False）。行数口径：行表长度是 caret 行数（含空尾行），caps
    必须按逻辑行数判——否则「10000 行、以 LF 收尾」的常规文件（10001 行表行）
    永远拿不到升级面。 }
  if HighlightCapsOk(System.Length(FSource),
    EditorLogicalLineCount(System.Length(FStarts),
      EditorSourceTailEmpty(FSource))) then
  begin
    FHighlight := TEditorHighlight.Create(ALang, @GetLineP,
      System.Length(FStarts));
    if not FHighlight.HasDocUpgrade then
    begin
      FHighlight.Free;                   { 无现货高亮器：不留空升级面 }
      FHighlight := nil;
    end
    else
    begin
      Inc(FJobId);                       { 新任务（JobId/Gen 递增；零值永不接受） }
      Inc(FGen);
      FJob.JobId := FJobId;
      FJob.Path := APath;
      FJob.ThemeId := 0;                 { T1 无主题切换面：主题位恒 0（五校验留位） }
      FJob.Gen := FGen;
      FJob.Lang := ALang;
      FFrontier := -1;                   { 前沿归 -1：整篇欠账（冷开首帧即首屏行级） }
    end;
  end;
  Result := True;
end;

procedure TEditorFile.Close;
begin
  FEditor := nil;
  FHighlight.Free;
  FHighlight := nil;
  FSource := '';
  FStarts := nil;
  FSpanGen := 0;
  FDoc := FileDocClean;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FJob := Default(THighlightJob);
  HighlightQueueInit(FQueue);
  FJobId := 0;
  FGen := 0;
  FTokRevision := 0;
  FTokGens := nil;
  FFrontier := -1;
  FTopRow := 0;
  FOpen := False;
  FCloseArmed := False;
  FEol := feLf;
  FHasBom := False;
  FFindOn := False;
  FFindQuery := '';
  FFindFlags := [];
  FFindHits := nil;
  FFindCur := -1;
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

{ 内容镜像（唯一副本）：显式拷成自有缓冲，**不**与 buffer 的 `FText` 共享
  引用——共享会让 buffer 每次改动都触发整篇 COW（逐键 O(全文)），而镜像只需
  每改动一次拷贝（同长时 SetLength 不重分配，缓冲稳定）。 }
procedure TEditorFile.SyncSource;
var
  LNew: string;
  LLen: Integer;
begin
  LNew := FEditor.Content;               { 只读共享：语句结束即释放 }
  LLen := System.Length(LNew);
  System.SetLength(FSource, LLen);
  if LLen > 0 then
    Move(LNew[1], FSource[1], LLen);
  LNew := '';
end;

{ 首载/换文镜像（Open 用：源是调用方字符串，同样拷成自有缓冲） }
procedure TEditorFile.SyncSourceFrom(const AText: string);
begin
  System.SetLength(FSource, System.Length(AText));
  if System.Length(AText) > 0 then
    Move(AText[1], FSource[1], System.Length(AText));
end;

{ 行提供者：core 文档每次要行时直取镜像指针（零拷贝）。行体口径 = 行表
  `LineRangeOf`（LF/CR 终止符不算行体，与 core `GetLineForSyntax` 的
  LineEndByte 口径一致）。 }
procedure TEditorFile.LineView(AIndex: Integer; out AP: PAnsiChar;
  out ALen: Integer);
var
  LStart, LLen: SizeUInt;
begin
  AP := nil;
  ALen := 0;
  if AIndex < 0 then
    Exit;
  if not LineRangeOf(FSource, FStarts, UInt32(AIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    AP := @FSource[SizeInt(LStart) + 1];
  ALen := Integer(LLen);
end;

{ 高亮 provider 面（core 文档域回调）：同一实现转发——取行口径单源。 }
procedure TEditorFile.GetLineP(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  LineView(LineIndex, P, Len);
end;

{ 编辑落账（buffer 内容变更的唯一汇点）：脏态机推进 + 镜像/行表/升级面按
  core 改动跨度增量维护 + 前沿回拉。`EditSpan.Gen` 未变即无内容变更
  （核心保证：空改动与同文整替不产生跨度），此时不置脏、不动表。 }
procedure TEditorFile.NoteEdited;
var
  LSpan: TEditorEditSpan;
begin
  if FEditor = nil then
    Exit;
  LSpan := FEditor.EditSpan;
  if LSpan.Gen = FSpanGen then
    Exit;                                { 无内容变更：零副作用 }
  FSpanGen := LSpan.Gen;
  Inc(FTokRevision);                     { token 世代：内容改动即全行键失效 }
  FDoc := FileDirtyMark(FDoc);
  SyncSource;                            { ① 镜像（唯一副本） }
  LineIndexSplice(FSource, SizeUInt(LSpan.Offset), SizeUInt(LSpan.Removed),
    SizeUInt(LSpan.Inserted), SizeUInt(LSpan.Row), FStarts);   { ② 行表增量 }
  if FHighlight <> nil then
    FHighlight.ApplySpan(LSpan, System.Length(FStarts));       { ③ 文档域增量失效 }
  PullFrontier(LSpan.Row - 1);                                  { ④ 前沿回拉 }
  { ⑤ 查找命中随内容失效：命中集是字节区间，编辑后必须按新文重算（否则区间
    越界/错位）。查找态在场的编辑才付这一次扫描；bar 输入不进 buffer，故打字
    路径不受影响（E3-T2）。 }
  if FFindOn then
    FindRefresh(FEditor.CaretByte);
end;

{ 前沿回拉：只降不升（泵推进走 AcceptAdvance 单调上）。改动行之前必然仍干净，
  本行之后未验证 → 真实干净前缀 = 改动行（0-based 行号 LSpan.Row）。 }
procedure TEditorFile.PullFrontier(AValue: Integer);
begin
  if FHighlight = nil then
    Exit;
  if AValue < FFrontier then
    FFrontier := AValue;
  if FFrontier < -1 then
    FFrontier := -1;
end;

function TEditorFile.LineCount: Integer;
begin
  Result := System.Length(FStarts);      { O(1)：行表长度即行数（caret 模型） }
end;

function TEditorFile.LineText(AIndex: Integer): string;
var
  LStart, LLen: SizeUInt;
begin
  Result := '';
  if AIndex < 0 then
    Exit;
  if not LineRangeOf(FSource, FStarts, UInt32(AIndex) + 1, LStart, LLen) then
    Exit;                                { 越界/空表：空串（与旧行表同口径） }
  if LLen > 0 then
    Result := System.Copy(FSource, SizeInt(LStart) + 1, SizeInt(LLen));
end;

function TEditorFile.LineWindow(ATop, ACount: Integer;
  var AStartBytes: array of Integer): Integer;
var
  LCount: Integer;
begin
  Result := 0;
  if ACount > System.Length(AStartBytes) then
    ACount := System.Length(AStartBytes);
  if ACount <= 0 then
    Exit;
  LCount := System.Length(FStarts);
  if ATop < 0 then
    ATop := 0;
  { FStarts[i] 即第 i 行（0 基）绝对起始字节（core LineIndexBuildEditor 口径：
    空文本亦保有行 0 = [0]），与 CaretByte/SelectionSpan 同坐标系；直读行表
    O(窗行数)。不走 LineRangeOf——它对零行体（空文本）给 False，会把空文件
    的可见窗清空。 }
  while (Result < ACount) and (ATop + Result < LCount) do
  begin
    AStartBytes[Result] := Integer(FStarts[ATop + Result]);
    Inc(Result);
  end;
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

{ 委派编辑键到 buffer，随后统一落账（内容是否真变由 core `EditSpan.Gen` 判，
  不再用长度/选区启发式——等长替换（如选中一字再输入一字）同样算改动）。
  Enter/Tab/BackTab 不走本路：E3-T1 起各有编辑语义臂（`EnterWithIndent`/
  `InsertTab`/`OutdentLine`）。 }
procedure TEditorFile.DelegateEdit(const AEv: TKeyEvent);
begin
  FEditor.HandleKey(AEv);                { core 键路由 }
  NoteEdited;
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
          DelegateEdit(AEv);             { 剪/贴/撤/重/删行：委派 + 变更落账 }
      end
      else if not (kmAlt in AEv.Modifiers) then
        DelegateEdit(AEv)                { 可打印字符（无 Ctrl/Alt）委派 }
      else
        begin end;                       { Alt+字符：不委派（吞键） }
    kcEnter:
      EnterWithIndent;                   { 继承前导 + 块增量，单撤销步 }
    kcTab:
      if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
        begin end                        { 修饰组合不插空白：吞键 }
      else if kmShift in AEv.Modifiers then
        OutdentLine                      { Shift+Tab 与 kcBackTab 同义 }
      else
        InsertTab;
    kcBackTab:
      OutdentLine;
    kcBackspace, kcDelete:
      DelegateEdit(AEv);                 { 删除键委派 core 键路由 }
    kcLeft, kcRight, kcUp, kcDown, kcHome, kcEnd, kcPageUp, kcPageDown:
      FEditor.HandleKey(AEv);            { 移动/选区/词移：不改内容 }
  else
    begin end;                           { kcInsert/kcF 等：吞键不委派 }
  end;
  Result := ekoConsumed;                 { 编辑页吃掉其余键（含 Alt+PgUp/Dn 切页） }
end;

function TEditorFile.PasteAtCaret(const AText: string): Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;
  if AText = '' then
    Exit(True);                          { 空粘贴：接受且零副作用 }
  { 文件域帽（与打开同帽）：现值 + 粘贴值 > 帽即拒（不截断）。选区替换会略高估
    （替换本可缩身），拒绝侧保守——与 composer 帽「reject-don't-truncate」同锚。 }
  if Int64(System.Length(FSource)) + Int64(System.Length(AText)) >
    Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.PasteText(AText);              { 替换选区 = core 单撤销步 }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorFile.CaretLinePrefix: string;
var
  LRow, LStart, LCaret: Integer;
begin
  Result := '';
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := FEditor.CursorRow;
  if (LRow < 0) or (LRow >= System.Length(FStarts)) then
    Exit;
  LStart := Integer(FStarts[LRow]);
  if LCaret <= LStart then
    Exit;
  Result := System.Copy(FSource, LStart + 1, LCaret - LStart);
end;

function TEditorFile.IndentTextForEnter(const APrevLine: string): string;
begin
  Result := EditorEnterText(APrevLine, IndentKindOfLang(FLang));
end;

procedure TEditorFile.EnterWithIndent;
begin
  if not FOpen then
    Exit;
  { 一次插入 `#10 + 缩进`：单撤销步（与 core `InsertNewline` 同粒度）；
    前导继承 + 块增量由纯函数表定，本处只做一次写。 }
  FEditor.PasteText(IndentTextForEnter(CaretLinePrefix));
  FCloseArmed := False;
  NoteEdited;
end;

function TEditorFile.InsertTab: Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;
  { 文件域帽与粘贴同口径（+1 字节，保守判；超帽拒绝不截断） }
  if Int64(System.Length(FSource)) + 1 > Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.PasteText(#9);                 { core 唯一文本插入漏斗：替换选区 = 单撤销步 }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorFile.OutdentLine: Boolean;
var
  LSelStart, LSelEnd, LCaret, LCount: Integer;
  LRow0, LRow1, LRow: Integer;
  LCnts: array of Integer;
  LLineStart, LLineEnd, LSkip, LCopyLen: Integer;
  LTotal, LOut, LNewCaret, LRemovedBefore: Integer;
  LClamped: Boolean;
  LNew: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCount := System.Length(FStarts);
  if LCount <= 0 then
    Exit;
  FEditor.SelectionSpan(LSelStart, LSelEnd);
  LCaret := FEditor.CaretByte;
  if LSelEnd > LSelStart then
  begin
    LRow0 := Integer(LineIndexOf(FStarts, SizeUInt(LSelStart)));
    LRow1 := Integer(LineIndexOf(FStarts, SizeUInt(LSelEnd)));
    { 选区止于行首：该行未被覆盖（主流编辑器同口径） }
    if (LRow1 > LRow0) and
      (LSelEnd = Integer(FStarts[LRow1])) then
      Dec(LRow1);
  end
  else
  begin
    LRow0 := FEditor.CursorRow;
    LRow1 := LRow0;
  end;
  if LRow0 < 0 then
    LRow0 := 0;
  if LRow1 >= LCount then
    LRow1 := LCount - 1;
  if LRow0 > LRow1 then
    Exit;

  System.SetLength(LCnts, LCount);
  LTotal := 0;
  for LRow := LRow0 to LRow1 do
  begin
    LLineStart := Integer(FStarts[LRow]);
    if LRow + 1 < LCount then
      LLineEnd := Integer(FStarts[LRow + 1]) - 1   { LF 位置 = 行体尾 }
    else
      LLineEnd := System.Length(FSource);
    if LLineEnd < LLineStart then
      LLineEnd := LLineStart;
    LCnts[LRow] := EditorOutdentBytesP(@FSource[LLineStart + 1],
      LLineEnd - LLineStart);
    Inc(LTotal, LCnts[LRow]);
  end;
  if LTotal <= 0 then
    Exit;                                { 无可反缩进：零副作用 }

  { 新全文一次构造：逐行抄行体、跳过本行删除前缀；行间 LF 原样保留 }
  System.SetLength(LNew, System.Length(FSource) - LTotal);
  LOut := 1;
  for LRow := 0 to LCount - 1 do
  begin
    LLineStart := Integer(FStarts[LRow]);
    if LRow + 1 < LCount then
      LLineEnd := Integer(FStarts[LRow + 1]) - 1
    else
      LLineEnd := System.Length(FSource);
    if LLineEnd < LLineStart then
      LLineEnd := LLineStart;
    LSkip := LCnts[LRow];
    LCopyLen := LLineEnd - LLineStart - LSkip;
    if LCopyLen > 0 then
      System.Move(FSource[LLineStart + LSkip + 1], LNew[LOut], LCopyLen);
    Inc(LOut, LCopyLen);
    if LRow + 1 < LCount then
    begin
      LNew[LOut] := #10;
      Inc(LOut);
    end;
  end;

  { 光标映射：删除均在行首；跨过已删前缀的偏移左移，落在前缀内贴新行首 }
  LNewCaret := LCaret;
  LRemovedBefore := 0;
  LClamped := False;
  for LRow := LRow0 to LRow1 do
  begin
    if LCnts[LRow] <= 0 then
      Continue;
    LLineStart := Integer(FStarts[LRow]);
    if LLineStart + LCnts[LRow] <= LCaret then
      Inc(LRemovedBefore, LCnts[LRow])
    else if LLineStart < LCaret then
    begin
      LNewCaret := LLineStart - LRemovedBefore;
      LClamped := True;
      Break;
    end;
  end;
  if not LClamped then
    Dec(LNewCaret, LRemovedBefore);

  FEditor.ReplaceContent(LNew, LNewCaret);   { 单撤销步（core 整文替换） }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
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

procedure TEditorFile.FollowCursor(AVisibleRows, ACursorRow: Integer);
begin
  FTopRow := EditorPageTop(ACursorRow, FTopRow, AVisibleRows);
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
  { 保存形状回写（E1.6）：buffer 恒 LF/无 BOM → 按打开记录编码；LF/无 BOM 面
    零改写，产出即落盘字节（调用方经窄口原字节直写，不再变换） }
  AText := FileApplyBom(FileEolEncode(EditorContent, FEol), FHasBom);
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
    文件语义归 W2c T4）。整文替换 = 跨度覆盖全文 → 行表整篇重建 + 前沿归 -1，
    与逐键改动同一条跨度入口。 }
  FEditor.ReplaceContent(ANewText, 0);
  FCloseArmed := False;
  NoteEdited;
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

function TEditorFile.Gen: Int64;
begin
  Result := FGen;
end;

function TEditorFile.TokenRevision: Int64;
begin
  Result := FTokRevision;
end;

function TEditorFile.LineTokGen(AIndex: Integer): Int64;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FTokGens)) then
    Exit(0);
  Result := FTokGens[AIndex];
end;

procedure TEditorFile.AcceptAdvance(AValue, ATokenizedTo: Integer);
var
  LMax, LI, LFrom, LTo: Integer;
begin
  if FHighlight = nil then
    Exit;
  LFrom := FFrontier + 1;
  if AValue > FFrontier then
    FFrontier := AValue;                 { 单调推进：不回退（回拉另有 PullFrontier） }
  LMax := LineCount - 1;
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

function TEditorFile.HighlightActive: Boolean;
begin
  { 欠账：升级面在场 ∧ 前沿未到末行（loop 据此进 16ms 快拍，E1.5）。
    内容改动即回拉前沿（NoteEdited ④），故本判据同时是「内容欠账」判据——
    旧面另立的 `ContentDirty/Resync` 双判据（全文重扫 + 全量重灌）已随 W2a 退役。 }
  Result := (FHighlight <> nil) and (FFrontier < LineCount - 1);
end;

{ ---- E3-T2 查找/替换/跳转（匹配单源 = editor.find；结果只读缓存） ---- }

procedure TEditorFile.FindRefresh(APreferOffset: Integer);
var
  LN: Integer;
begin
  FFindHits := EditorFindAll(FSource, FFindQuery, FFindFlags);
  LN := System.Length(FFindHits);
  if LN = 0 then
    FFindCur := -1
  else
  begin
    FFindCur := EditorFindFirstIntersect(FFindHits, APreferOffset);
    if FFindCur >= LN then
      FFindCur := 0;                     { 越过末命中 → 环绕回首命中 }
  end;
end;

function TEditorFile.FindBegin(const AQuery: string; AWholeWord: Boolean): Integer;
var
  LPrefer: Integer;
begin
  FFindOn := True;
  FFindQuery := AQuery;
  FFindFlags := EditorFindFlagsOf(AQuery, AWholeWord);
  LPrefer := 0;
  if FEditor <> nil then
    LPrefer := FEditor.CaretByte;
  FindRefresh(LPrefer);
  Result := System.Length(FFindHits);
end;

function TEditorFile.FindStep(ADelta: Integer): Boolean;
var
  LN, LIdx: Integer;
begin
  Result := False;
  if (FEditor = nil) or (not FFindOn) then
    Exit;
  LN := System.Length(FFindHits);
  if LN = 0 then
    Exit;
  LIdx := FFindCur;
  if LIdx < 0 then
  begin
    if ADelta < 0 then
      LIdx := LN - 1
    else
      LIdx := 0;
  end
  else
  begin
    LIdx := LIdx + ADelta;
    if LIdx < 0 then
      LIdx := LN - 1
    else if LIdx >= LN then
      LIdx := 0;
  end;
  FFindCur := LIdx;
  { 只动光标（清选区、不进撤销栈；core MoveTo 契约）。关注点落在命中起点，
    渲染层按命中集反色当前命中。 }
  FEditor.MoveTo(FFindHits[LIdx].Start);
  Result := True;
end;

function TEditorFile.ReplaceCurrent(const AWithText: string): Boolean;
var
  LHit: TEditorFindHit;
  LNew: string;
  LLen, LWithLen, LNewCaret: Integer;
begin
  Result := False;
  if (FEditor = nil) or (not FFindOn) or (FFindCur < 0) or
    (FFindCur >= System.Length(FFindHits)) then
    Exit;
  LHit := FFindHits[FFindCur];
  LLen := System.Length(FSource);
  { 防御：命中区间越界（外部写回/陈旧缓存）→ 按现文重算并放弃本次替换。 }
  if (LHit.Start < 0) or (LHit.Len <= 0) or (LHit.Start + LHit.Len > LLen) then
  begin
    FindRefresh(FEditor.CaretByte);
    Exit;
  end;
  LWithLen := System.Length(AWithText);
  System.SetLength(LNew, LLen - LHit.Len + LWithLen);
  if LHit.Start > 0 then
    System.Move(FSource[1], LNew[1], LHit.Start);
  if LWithLen > 0 then
    System.Move(AWithText[1], LNew[LHit.Start + 1], LWithLen);
  if LHit.Start + LHit.Len < LLen then
    System.Move(FSource[LHit.Start + LHit.Len + 1],
      LNew[LHit.Start + LWithLen + 1], LLen - LHit.Start - LHit.Len);
  LNewCaret := LHit.Start + LWithLen;
  { 单撤销步：整文替换漏斗（core 一次快照）；命中集由 NoteEdited ⑤ 按新文重算。 }
  FEditor.ReplaceContent(LNew, LNewCaret);
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorFile.ReplaceAllOccurrences(const AWithText: string): Integer;
var
  LNew: string;
begin
  Result := 0;
  if (FEditor = nil) or (not FFindOn) then
    Exit;
  { 命中集是当前镜像的命中（查找态不变量：FindBegin/NoteEdited 同步刷新）→
    直接按命中成文，不再重跑匹配器（W4 性能：批量替换 = 一次成文 +
    一次 ReplaceContent = 单撤销步，无逐命中重算）。 }
  if System.Length(FFindHits) = 0 then
    Exit;
  Result := System.Length(FFindHits);
  LNew := EditorReplaceHits(FSource, AWithText, FFindHits);
  FEditor.ReplaceContent(LNew, 0);
  FCloseArmed := False;
  NoteEdited;
end;

function TEditorFile.GotoLine(ALine: Integer): Boolean;
var
  LCount: Integer;
begin
  Result := False;
  if FEditor = nil then
    Exit;
  LCount := System.Length(FStarts);
  if LCount <= 0 then
    Exit;
  if ALine < 1 then
    ALine := 1
  else if ALine > LCount then
    ALine := LCount;
  FEditor.MoveTo(Integer(FStarts[ALine - 1]));
  Result := True;
end;

procedure TEditorFile.FindClose;
begin
  FFindOn := False;
  FFindQuery := '';
  FFindFlags := [];
  FFindHits := nil;
  FFindCur := -1;
end;

function TEditorFile.FindActive: Boolean;
begin
  Result := FFindOn;
end;

function TEditorFile.FindQuery: string;
begin
  Result := FFindQuery;
end;

function TEditorFile.FindHitCount: Integer;
begin
  Result := System.Length(FFindHits);
end;

function TEditorFile.FindCursor: Integer;
begin
  Result := FFindCur;
end;

function TEditorFile.FindHitPtr: PEditorFindHit;
begin
  if System.Length(FFindHits) = 0 then
    Result := nil
  else
    Result := @FFindHits[0];
end;

function TEditorFile.FindHitTruncated: Boolean;
begin
  Result := System.Length(FFindHits) >= CODE888_TUI_FIND_MAX_HITS;
end;

end.
