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
 * `editor.highlight`（TEditorHighlight + 合流队列 + 任务记录），行索引 =
 * core buffer（`LineCount`/`LineStart`/`LineOfByte`，caret 模型）。本单元
 * **不读不写任何文件**（core fs 不在本单元）、不建线程：保存/外部编辑的 IO
 * 由会话经 runtime 窄口执行（E1.1-1 分支 A：TUI 叶子不引 fs 写面），高亮泵
 * 由 loop tick 直驱（E1.5）。
 *
 * 来源（三仓对照裁决见 CONTRACT §E1.1-4，本单元只装配不另立语义）：buffer
 * 单真源 + 行索引 = grok-build `EditBuffer(text, identity, generation)` 行存
 * 语义的 Pascal 重述（不搬运）；外部编辑只写回 buffer 置脏、落盘仍走保存
 * 单源 = codex `external_editor.rs` + opencode `editor.ts` 的一致结论（写侧
 * 单入口）。签名冻结面 = CONTRACT §E1.3；语义与配额 = §E1.6。
 *
 * §E1.6 逐条对应（W2a 热路径改：docs/remediation.md §T2 裁决 C）：
 * - 打开：调用方在归一前 `FileShapeCapture`（首个现存行尾 + BOM + 编码；
 *   `editor.doc` 单源，借 codex apply-patch `LineEnding` 首现口径），再
 *   `FileShapeNormalize` 剥 BOM + 归一 `CRLF/CR → LF`（core `text.newlines`；
 *   内存编辑模型恒 LF），经 `OpenShape` 记录 `TFileShape`；`SaveBegin` 走
 *   `FileShapeEncode` 按记录回写（LF/无 BOM 面零改写）。`Open` 只收已归一
 *   文本，并**在内部**裁 caps（调用方不再预扫全文自行切分）。
 * - 打开门：`EditorOpenVerdictOf` 与 `editor.doc.FileOpenCheck` 单源（超帽恒判
 *   `AByteLen > ACap`）。
 * - 高亮：`HighlightCapsOk`（字节帽 = 文件帽（R28 并帽：消灭 512KiB–1MiB
 *   死带）/ 10000 **逻辑行**；行数口径见 `EditorLogicalLineCount`）或语言无
 *   core 现货 → 不建
 *   升级面（`HasUpgrade` 恒 False），留首屏行级；分片步长
 *   `CODE888_TUI_EDIT_HIGHLIGHT_SLICE`（泵每拍取 `Frontier + SLICE` 行为目标，
 *   文档内部再限步）。
 * - 行表/镜像（T2.5 去镜像）：**caret 模型**（行数 = 1 + #10 数，与 core
 *   `IInputEditor.LineCount`/`CursorRow` 同形，空文也占 1 行）。行数、行首、
 *   字节→行、行体切片全部委托 core buffer 行索引（`LineCount`/`LineStart`/
 *   `LineOfByte`/`LineView`/`TextSlice`）；本单元不再保留整串内容镜像
 *   或独立行表，逐键路径零全文复制。
 * - 内容改动：唯一入口读 core `IInputEditor.EditSpan`（改动前坐标；`Gen` 未变
 *   即无内容变更）→ ① 升级面 `ApplySpan`（增量失效，core
 *   `NotifySyntaxRange` 同形）→ ② 高亮前沿回拉 `min(Frontier, 改动行 - 1)`
 *   （本行之前必然仍干净，本行之后未验证）。泵据此一拍内跳满真实干净前缀
 *   （`UpgradeToLine` 返 `CleanLineCount`），不再整篇重清。
 * - 保存失败：buffer 与 `fdsSaveFailed` 态保留（`editor.doc` 保证）+ note 落
 *   本单元，不静默。
 * - 外部编辑：`ApplyExternal` 只写回 buffer 并置脏（落盘仍走 Ctrl+S 单源）；
 *   走整文替换跨度 → 行索引随 buffer 自动更新 + 前沿归 -1（同一条跨度入口）。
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
 * - E3-T5 行命令组 + 鼠标寻址（W5a）：键表单源 `EditorCommandOf`（纯函数，
 *   与 core 认领键 A/C/X/V/Z/Y/D 零冲突；每命令有 legacy 可编码绑定，kitty
 *   另给 Ctrl+Shift 别名）；每条命令 = 一次局部跨度写（`SelectToByte` 合成
 *   选区 → `PasteText`/`DeleteSelected`）⇒ core 单撤销步 + 增量行索引/高亮，
 *   `ReplaceContent` 整篇替换仅保留给 `OutdentLine`/替换全部等既有面。
 *   鼠标落点 = 行视图 + `selection.BytePosForColP`（显示宽单源，tab = 4 列）；
 *   core `ByteOffsetAt` **书面拒绝**：其列走查经 `CodepointWidth`，控制字符
 *   （含 #9）恒 0 列（core `text.width.codepoint.pas:51-57`），与渲染面
 *   tab = `CODE888_TUI_TAB_WIDTH` 分家 ⇒ 点击 tab 之后会系统性落左；见
 *   `probes/e3t5_cmd_probe.lpr` 实测行与 CONTRACT §E1.5 注。
 *   滚轮 = `ScrollPage`（页顶独立驻留 `FPagePinned`；任意键/点击解除驻留，
 *   恢复 `FollowCursor` 跟随）。
 *
 * 零 app 域依赖：`KeyOp` 只出 `TEditorKeyOp`，不产 effect、不碰 session。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.selection,
  code888.tui.editor.doc,
  code888.tui.editor.find,
  code888.tui.editor.highlight,
  nextpas.core.text.buffer,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.text.unicode.casefold,
  nextpas.core.text.width,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

const
  { E3-T6 只读降级（写帽 < 文件 ≤ 读帽）：页头原因与编辑拒绝的唯一文案源，
    会话页头/页脚与门测共用；改文案改这里，禁第二份字面量。 }
  EditorReadOnlyHeaderNote = '只读：超出编辑帽';
  EditorReadOnlyEditNote = '只读面：编辑与保存已禁用（Esc 关闭）';

  { E3-T6 续行标记（非末视觉段行体末列）：渲染面与 PTY 门测共用一份字面量。 }
  EditorWrapMarker = '↪';

type
  { 可见视觉行映射（E3-T6 单源）：wrap 开时一条源码行可占多条视觉行。
    ARow = 源码行；ARowStart = 该源码行行首绝对字节（页内光标/选区换算的
    单源取数，O(1) 行首表直取）；[AByteFrom, AByteTo) = 该视觉行覆盖的行内
    字节区间（行体坐标，首段起 0、末段止 Len）；AFirstSeg/ALastSeg 标段位
    （行号栏只标首段、非末段尾随 `↪`）。wrap 关时每条源码行恰一段 [0, Len)。 }
  TEditorVisualRow = record
    Row, ByteFrom, ByteTo, ColFrom: Integer;
    RowStart: Integer;
    { 列映射原点（真实显示列）：wrap 段 = ColFrom；wrap 关水平滚动时由页按
      左缘字素上取整改写（见 session.editor Render）。 }
    MapCol: Integer;
    FirstSeg, LastSeg: Boolean;
  end;

  { wrap 断点缓存条目（E3-T6）：键 = 行号 + 视口列宽 + 内容世代（Rev）。
    只缓存段数 ≤ CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS 的行；超帽长行
    每帧按需全扫（正确性不变，不占常驻内存）。 }
  TEditorWrapEntry = record
    Row, Cols, SegCount: Integer;
    Rev: Int64;
    Breaks, ColStarts: TTuiWrapBreaks;
  end;

  { 打开裁决：只读降级/超读帽/二进制/非 UTF-8/IO 四拒 + ok（口径与
    `editor.doc.FileOpenCheck` 单源：写帽内 ok，写帽..读帽 = 只读降级，
    读帽外恒拒） }
  TEditorOpenVerdict = (eovOk, eovOverCap, eovReadOnlyOverCap, eovBinary,
    eovBadEncoding, eovIoError);

  { 键路决策（session 侧映射为 effect；本单元零 app 域依赖）。
    ekoPass 保留给「无编辑面在场」（未打开文件）——会话自决，不吞键；
    ekoNeedOpen 是会话侧 Enter 决策（E1.5 树页行），本单元不产出（留位）。 }
  TEditorKeyOp = (ekoPass, ekoConsumed, ekoNeedOpen, ekoNeedSave,
    ekoNeedExternal, ekoClose);

  { E3-T5 行级命令（键表单源 `EditorCommandOf` 的产出口；每命令 = 单撤销步）。
    edcNone 表示本键不属命令组，照旧走既有键路。 }
  TEditorCommand = (edcNone, edcDuplicateLine, edcMoveLineUp, edcMoveLineDown,
    edcDeleteLine, edcDeleteToLineEnd, edcJoinLine, edcToggleCase);

  { 合流队列指针（契约 §E1.3 `QueuePtr: PHighlightQueue` 的指针别名；队列记录
    与纯函数归 code888.tui.editor.highlight，本单元只导出别名不复制队列实现） }
  PHighlightQueue = ^THighlightQueue;

{ 行命令键表（纯函数单源；KeyOp 与门测共用，禁第二份 if 链）：
    Alt+Up / Alt+Down            行上移 / 下移（legacy CSI 1;3A/B）
    Alt+Shift+Down               复制行（legacy CSI 1;4B，VSCode 同形）
    Alt+K                        删行
    Ctrl+K                       删至行尾（行尾处删换行 = 与下一行接合）
    Alt+J                        与下一行接合
    Alt+U                        切换选区大小写
  kitty 键盘协议别名（legacy 终端无法区分 Ctrl+Shift+字母，故仅 kitty 生效）：
    Ctrl+Shift+D 复制行 / Ctrl+Shift+K 删行 / Ctrl+Shift+J 接合 / Ctrl+Shift+U 切大小写。
  冲突面：core 认领的 Ctrl 集 = A/C/X/V/Z/Y/D，本表不取其中任何一键
  （legacy Ctrl+Shift+D 落成 Ctrl+D，仍归 core 删行，行为不回归）。 }
function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;

{ 大小写切换（纯函数；UTF-8 逐码点，Simple Case Mapping 单源 =
  nextpas.core.text.unicode.casefold）：有 upper 映射即转 upper，否则有 lower
  映射即转 lower，无可转映射原样保留（数字/标点/无大小写文字）。非法 UTF-8
  字节按原样透传（打开门已保证合法；本函数不制造二次损坏）。 }
function EditorToggleCaseText(const AText: string): string;

{ 打开裁决（TuiFileReadStatus 由桥只报事实，裁决留 TUI，见 E1.1-1） }
function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;

{ 归一：BOM（`EF BB BF`）剥离 + `CRLF/CR → LF`；返回是否发生归一（BOM 剥离
  或行尾改写任一即 True）。保存形状（首个现存行尾 + BOM 在场）必须在调用方
  **归一前**从原始文本采集并随 `Open` 传入——归一后信息不可逆；回写见
  `SaveBegin`（E1.6）。 }
function EditorTextNormalize(const AText: string; out AOut: string): Boolean;

{ 编辑页头行：路径 + 脏标 + 光标行/行数（显示 1-based，`ACursorRow` 传 buffer
  的 0-based 绝对行），可选尾部外部变更标注（E3-T7），按 `AWidth` 显示宽截断
  （`TruncateToWidth`：CJK 双列不被字节截断撕开；空串回落由调用方给，本函数
  不含 fallback）。`AWidth <= 0` 回空串。wrap 关且已横向滚动时以
  `AColFrom..AColTo`（1-based 闭区间显示列）显式标注可见列区间。 }
function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer;
  const AExtNote: string = ''; AColFrom: Integer = 0;
  AColTo: Integer = 0): string;

{ 页顶跟随（纯函数单源）：光标出窗即平移到窗内最近位置，窗内不动；窗高
  ≤ 0 不动（无窗可谈）。与左树 FollowVisible / 文件窗选中跟随同形。 }
function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;

{ 自动缩进语言族映射（E3-T1，纯函数）：Pascal 词收尾 / Shell 词收尾 /
  Python·YAML 冒号 / JSON·TOML 括号 / 其余不增量。 }
function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;

type
  { E6-A 自动配对决策（纯函数输出；调用方负责一次写入）。 }
  TEditorPairKind = (epkNone, epkPair, epkWrap, epkSkip);
  TEditorPairPlan = record
    Kind: TEditorPairKind;
    Text: string;        { epkPair/epkWrap 的一次插入体 }
    CaretDelta: Integer; { 写入后 caret 相对写入起点的字节偏移 }
  end;

{ 触发字符：ASCII 圆括号、方括号、花括号与单/双引号。 }
function EditorPairTrigger(ACh: AnsiChar): Boolean; inline;

{ 配对决策：AInLiteral = caret 行前缀处于字符串/注释内（由
  `EditorLineInLiteral` 判）；ANext = caret 右侧字节（0 = 文末）。 }
function EditorAutoPairPlan(ACh: AnsiChar; const ASelected: string;
  AInLiteral: Boolean; ANext: AnsiChar): TEditorPairPlan;

{ 空对退格判据：左右两字节恰为同一对开/闭符。 }
function EditorBackspacePair(ALeft, ARight: AnsiChar): Boolean; inline;

{ 行前缀是否落在字符串/注释内（E5 自动弹层与 E6-A 自动配对共用的单行
  启发式）：双斜线注释、花括号注释、圆括号星号注释与单引号串；跨行块注释
  不追踪（已知边界，最多多配一次，不误写 buffer 之外的内容）。 }
function EditorLineInLiteral(const ALinePrefix: string): Boolean;

type
  { 打开的文件（buffer + 脏态机 + 升级面 + 行索引四件套；会话持有，Free 释放） }
  TEditorFile = class
  private
    FEditor: IInputEditor;
    { E3-T7 影子撤销：Close 时保留上一 buffer（最近 1 个路径），同路径同文
      重开即复用同一 core buffer（撤销/重做栈与内容快照全在）。不同路径或
      盘上文已变 → 弃影子新建（旧撤销栈对不上新文，续用会撤出用户没见过的
      内容）；纯内存、帽内（buffer 本就受文件帽约束）。 }
    FShadow: IInputEditor;
    FShadowPath: string;
    FDoc: TFileDoc;
    FHighlight: TEditorHighlight;
    { T2.5：打开时采集的文件形状（行尾 + BOM + 编码）单源；打开/保存/外编
      共用。内容与行索引全部委托 core buffer，不再保留整串镜像/行表。 }
    FShape: TFileShape;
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
    FPagePinned: Boolean;    { 滚轮驻留：True 时 FollowCursor 只钳制、不追光标 }
    FOpen: Boolean;
    FCloseArmed: Boolean;    { Esc 二次确认臂（脏才 arm） }
    { E3-T6 只读降级：写帽 < 文件 ≤ 读帽打开时为 True。编辑/保存入口
      fail-closed（统一拒绝并落 EditorReadOnlyEditNote），浏览/查找/复制/
      选区照常；页头由会话按 ReadOnly 显式标注。 }
    FReadOnly: Boolean;
    { E3-T6 软换行 / 水平滚动（纯显示态；内容坐标系不变）：FWrap 默认开；
      FTopRow 恒为页顶**源码行**，FTopSeg 为其内视觉段（wrap 关恒 0）；
      FColOff 为 wrap 关时的水平滚动列；FWantCol = 上下移动保持的屏幕列
      （-1 = 未固定，下次垂直移动按当前列重锚；FWantCaret 记录固定该列时的
      光标字节，光标被别处移动过则视为失效，避免旧列跨跳转残留）；
      FVisRows = 最近一帧正文行数（PgUp/PgDn 与滚轮步长）。FWrapCols =
      最近一帧断行列宽（0 = 未渲染）。 }
    FWrap: Boolean;
    FWrapCols: Integer;
    FTopSeg: Integer;
    FColOff: Integer;
    FWantCol: Integer;
    FWantCaret: Integer;
    FVisRows: Integer;
    { E4 编辑器可定制层的两个**编辑态**参数（其余参数是渲染面纯显示）：
      FScrollOff = 光标距视口上下缘最少保留的视觉行（0 = 贴边，E3 现状）；
      FHighlightMaxLines = 高亮行帽下调值（0 = 沿 core 硬顶）。启动期写一次。 }
    FScrollOff: Integer;
    FHighlightMaxLines: Integer;
    { 断点缓存：直接映射（行号 mod 条数）；键 = 行 + 列宽 + 内容世代。 }
    FWrapCache: array[0..CODE888_TUI_EDITOR_WRAP_CACHE_LINES - 1] of
      TEditorWrapEntry;
    FWrapScratch: TTuiWrapBreaks;       { 超帽行专用（不驻留缓存） }
    FWrapScratchCols: TTuiWrapBreaks;
    { E3-T2 查找态：命中集是 buffer 字节区间（与 caret/选区同坐标系）；
      匹配单源 = editor.find（本单元只持状态 + 走 core 写漏斗）。 }
    FFindOn: Boolean;
    FFindQuery: string;
    FFindFlags: TEditorFindFlags;
    FFindHits: TEditorFindHits;
    FFindCur: Integer;       { 当前命中下标；-1 = 无 }
    FFindTruncated: Boolean; { 命中超过上限被截断（Ex 形精确位） }
    { E3-T8 变更标记：FChanged 为容量数组（几何增长，逐键不重分配），
      FChangedLen = 有效行数（= buffer 行数）。字节位：0 干净 / 1 变更。 }
    FChanged: array of Byte;
    FChangedLen: Integer;
    { E3-T8 括号匹配缓存（键 = caret + 内容世代）：每帧只算一次。 }
    FBracketCaret: Integer;
    FBracketGen: Int64;
    FBracketValid: Boolean;
    FBracketOpenRow, FBracketOpenOfs: Integer;
    FBracketCloseRow, FBracketCloseOfs: Integer;
    function Unsaved: Boolean;
    procedure NoteEdited;
    function SourceTailEmpty: Boolean;
    procedure PullFrontier(AValue: Integer);
    procedure ChangedEnsure(ACount: Integer);
    procedure ChangedReset;
    procedure ChangedApplySpan(const ASpan: TEditorEditSpan);
    procedure BracketCacheReset;
    procedure GetLineP(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    procedure DelegateEdit(const AEv: TKeyEvent);
    procedure FindRefresh(APreferOffset: Integer);
    { 行几何（buffer 行索引单源）：行首绝对字节 / 行体尾（不含 LF）/ 字节所在行。 }
    function LineBodyEnd(ARow: Integer): Integer;
    function RowOfByte(AByte: Integer): Integer;
    { 软换行几何（E3-T6）：断点缓存取/算（复用调用方数组容量）；段计数；
      视觉行步进（前后各一步，行尾/文末回 False）；顶位钳制（页顶段合法）。 }
    procedure WrapCacheClear;
    function WrapBreaksOf(ARow, ACols: Integer;
      out ABreaks, AColStarts: TTuiWrapBreaks): Integer;
    function SegCountOfRow(ARow, ACols: Integer): Integer;
    function StepVisual(var ARow, ASeg, ACols: Integer): Boolean;
    function StepVisualBack(var ARow, ASeg, ACols: Integer): Boolean;
    procedure ClampTopVisual(ACols: Integer);
    { 段内列 → 段内字节（非末段右端吸附末字素起点：光标不跳下一视觉行）。 }
    function SegByteAtCol(AP: PAnsiChar; ALen, ACol: Integer;
      ALastSeg: Boolean): Integer;
    { 选区锚（core 无锚读口：由规范化选区 + caret 反推）。 }
    function SelAnchorByte: Integer;
    function CaretScreenCol(ACols: Integer): Integer;
    { 可见行最大显示宽（wrap 关 hscroll 上界；只扫当前页行）。 }
    function MaxVisibleWidth: Integer;
    { 单撤销步局部替换：选区就位 → PasteText（空替换 = DeleteSelected）→
      光标落 ACaret → NoteEdited 单写点。返回是否真的发生内容变更。 }
    function EditRange(AStart, AEnd: Integer; const ARepl: string;
      ACaret: Integer): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { AText 已归一；AEol/AHasBom = 调用方在归一**前**采集的保存形状（首个现存
      行尾 + BOM 在场；缺省 = feLf/无 BOM = 纯 LF 面原样往返）。caps（字节/
      行数）与语言现货都在内部裁——不满足即不建升级面（HasUpgrade 恒 False，
      留首屏行级）。buffer 行索引在 `TTextBuffer` 内一次建立。 }
    function Open(const APath, AText: string; ALang: TLangId;
      AEol: TFileEol = feLf; AHasBom: Boolean = False;
      AReadOnly: Boolean = False): Boolean;
    { T2.5：形状单源入口（打开/外编都走这里）；Open 保留旧签名转发。 }
    function OpenShape(const APath, AText: string; ALang: TLangId;
      const AShape: TFileShape; AReadOnly: Boolean = False): Boolean;
    procedure Close;
    { E3-T7 撤销可用性反馈（非零即亮）：core 撤销/重做史当前驻留字节数
      （undo+redo 合计，`IInputEditor.UndoBytes` 原值透传；无面 = 0）。 }
    function UndoBytes: Int64;
    { R882 T1.4 驻留字节汇总（additive；`editor_probe --mem` / 内存门用）：
      core 正文+撤销史（`IInputEditor.MemoryBytes`）+ 查找命中集 + 软换行
      缓存/暂存。T2.5 去镜像后不再计整串镜像/行表；高亮 token 缓存归 core
      `TSyntaxDoc` 内部（无公开计量面），本函数不计——口径见
      PERFORMANCE §4.4.1。 }
    function MemoryBytes: Int64;
    function IsOpen: Boolean;
    { E3-T6 只读降级（写帽 < 文件 ≤ 读帽）：编辑/保存入口统一 fail-closed，
      浏览/查找/复制/选区照常。页头由会话按本标志显式标注。 }
    function ReadOnly: Boolean;
    function PathText: string;
    function Lang: TLangId;
    function DirtyFlag: TFileDirtyFlag;
    function DirtyMark: string;              { '' / ' ●' / ' …' / ' !' }
    function NoteText: string;
    procedure SetNote(const AValue: string);
    function LineCount: Integer;             { O(1)：buffer 行数（caret 模型） }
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
      内容变更统一走 `NoteEdited`（升级面/前沿/变更标记单入口）。 }
    function PasteAtCaret(const AText: string): Boolean;
    { E6-A 自动配对：ASCII 括号/引号在正常代码上下文插入成对闭符；选中时
      包裹选区、紧邻同类闭符时只跳过。一次 `PasteAtCaret` + `MoveTo` =
      单撤销步；跳过闭符零内容变更。字符串/注释内不配对。 }
    function AutoPairAtCaret(ACh: LongWord): Boolean;
    { E6-A 空对退格：caret 左右恰为同一对开/闭符时一次删两字节（单撤销步）；
      有选区/只读/非空对回 False，交 core 原语义。 }
    function BackspacePairAtCaret: Boolean;
    { E5 补全接受的写漏斗：新全文 + caret 一次落 buffer（单撤销步）；
      只读拒写，内容变更统一走 `NoteEdited`（与 `PasteAtCaret` 同侧）。 }
    function ApplyText(const ANewText: string; ANewCaret: Integer): Boolean;
    { E5 参数提示取窗：caret 前后各 ABefore/AAfter 字节（钳到全文），
      AStartByte 出窗口起点（0-based）；只读不改 buffer，不整篇复制。 }
    function CaretWindow(ABefore, AAfter: Integer;
      out AStartByte: Integer): string;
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
    { E4 scrolloff：本帧生效边距（0 = 贴边）。窗高 ≤2 时归 0；否则最多
      (窗高-1) div 2（不让上下边距在窄窗里互撞，光标仍可居中）。 }
    function ScrollMargin(AVisibleRows: Integer): Integer;
    { 页顶跟随光标（EditorPageTop 单源 + ClampTop 收口；渲染每帧调用，
      ACursorRow = 本帧已取的 buffer 光标行——一帧只走一次光标查询）。
      唯一写点：契约 §E1.3 原面只给读口，装配期补写口见 §E1.3 补注。 }
    procedure FollowCursor(AVisibleRows, ACursorRow: Integer);
    function TopRow: Integer;
    { E3-T5 滚轮页滚：页顶 ±ADelta 行后钳制（页高 ≤0 不动），并置页顶驻留
      （渲染期 FollowCursor 不再把页顶拉回光标）；返回页顶是否真的移动。
      任意键（KeyOp）或鼠标落点（CaretAtPoint）解除驻留。 }
    function ScrollPage(ADelta, AVisibleRows: Integer): Boolean;
    function PagePinned: Boolean;

    { ---- E3-T6 软换行 / 水平滚动（显示态；内容坐标/撤销语义不变） ----
      FWrap 默认开。wrap 开：源码行按显示宽断成视觉行，页顶 = (源码行,
      视觉段)；Up/Down/PgUp/PgDn 按视觉行移动并保持屏幕列（FWantCol），
      段内右端吸附末字素（光标不跳下一视觉行）。wrap 关：单行一段 +
      FColOff 水平滚动（Alt+Left/Right 步进，Home/End 复用 core 行端语义，
      页头显示可见列区间）。
      LayoutViewport 是渲染/鼠标的唯一视口映射单源：填 [页顶, 页顶+容量)
      的视觉行记录并返回实际条数（wrap 关 = 逻辑行一一对应）。
      RowAtVisual/SegCountOf/SegmentOfByte 供门测与查找换算；VisualMove 出
      单步结果（不落 buffer）；FollowCursorVisual = 一帧一次的页顶跟随
      （wrap 关走既有 FollowCursor + 光标水平可见性钳制）。 }
    function WrapOn: Boolean;
    function WrapCols: Integer;
    function ColOff: Integer;
    { E4：scrolloff / 高亮行帽下调值（启动期由页面 SetOptions 注入；
      负值按 0 收口。高亮行帽在下一次 Open 生效——启动期写一次，无热切面）。 }
    procedure SetScrollOff(AValue: Integer);
    procedure SetHighlightMaxLines(AValue: Integer);
    { wrap 关且「已滚」或「可见行超出正文宽」：页头显示可见列区间。
      宽基准 = 最近一帧 LayoutViewport 已填入的 FVisRows 行。 }
    function HScrollActive(ACols: Integer): Boolean;
    procedure SetWrap(AOn: Boolean);
    function ToggleWrap: Boolean;
    function LayoutViewport(ACols, ACapacity: Integer;
      var ARows: array of TEditorVisualRow): Integer;
    function RowAtVisual(AVisual, ACols: Integer;
      out ARow, ASeg: Integer): Boolean;
    function SegCountOf(ARow, ACols: Integer): Integer;
    function SegmentOfByte(AByte, ACols: Integer;
      out ARow, ASeg: Integer): Boolean;
    function VisualMove(ADelta: Integer; ASelecting: Boolean): Boolean;
    procedure FollowCursorVisual(ACols, AVisibleRows, ACursorRow,
      ACaretByte: Integer);
    function ScrollColumns(ADelta, ACols: Integer): Boolean;

    { ---- E3-T8 行装饰面（纯消费；内容/撤销语义不变） ----
      变更标记：逐行脏位，打开/保存成功清空，编辑经 core 改动跨度增量维护
      （行数增减时尾段整体平移）；与 FDoc 脏态机独立（脏态机管文件保存形状，
      本面管「哪几行相对上次落盘变过」）。
      Changed 越界返回 False（无行可标）。
      括号匹配：caret 相邻字节对 `()`/`[]`/`{}`（先看 caret 右侧字节，再看
      左侧），沿 buffer 行视图扫描配对，返回配对两端（行号 + 行内字节偏移）。
      结果按 (caret, 内容世代) 缓存——每帧只算一次；扫描距离上限见
      `kEditorBracketScanMax`（超限视为不配，不阻塞渲染）。 }
    function Changed(ARow: Integer): Boolean;
    function BracketMatchAtCaret(out AOpenRow, AOpenOfs, ACloseRow,
      ACloseOfs: Integer): Boolean;

    { ---- E3-T5 行级命令组（每条 = core 单撤销步；边界无操作返回 False） ----
      DuplicateLine：复制当前行到其下（末行无 LF 亦成立），光标随副本同偏移；
      MoveLineUp/Down：当前行与相邻行整体换位，光标随行走；
      DeleteLine：删当前行含其行尾 LF（末行则连带前一行 LF），光标落补位行首；
      DeleteToLineEnd：光标→行体尾；已在行尾则删换行（与下一行接合）；
      JoinWithNext：删换行 + 下一行前导空白，按需补一个空格；
      ToggleCaseSelection：选区逐码点切大小写（无选区 = 无操作），保持选区。 }
    function DuplicateLine: Boolean;
    function MoveLineUp: Boolean;
    function MoveLineDown: Boolean;
    function DeleteLine: Boolean;
    function DeleteToLineEnd: Boolean;
    function JoinWithNext: Boolean;
    function ToggleCaseSelection: Boolean;

    { ---- E3-T5 鼠标寻址（页控传入「正文列 + 相对页顶行」） ----
      坐标系：AX = 正文显示列（已减 gutter），AY = 相对 TopRow 的 0 基行；
      越界按最近有效位置钳制。ByteAtPoint 只换算不改状态；CaretAtPoint 落
      caret（解除页顶驻留）；SelectToByte 合成 [anchor, target) 选区（拖拽用，
      逐字节校验，失败清选返回 False）。 }
    function ByteAtPoint(AX, AY: Integer): Integer;
    function CaretAtPoint(AX, AY: Integer): Boolean;
    function SelectToByte(AAnchor, ATarget: Integer): Boolean;
    function CaretByte: Integer;
    function SelectionStart: Integer;
    function SelectionEnd: Integer;
    { 选区读口（E3-T5 剪贴板单源）：有选区 / 选中文本（core 同坐标系，
      无选区返回空串）。 }
    function HasSelection: Boolean;
    function SelectedText: string;
    function LineStartByte(ARow: Integer): Integer;
    { 保存生命周期：SaveBegin 产出 = buffer（LF）按 `TFileShape` 编码
      （首个行尾 + BOM + 编码；LF/无 BOM 零改写）= 落盘字节（调用方原字节
      直写，不再变换） }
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
    function ReplaceAllOccurrences(const AWithText: string;
      out ATruncated: Boolean): Integer;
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

  { 未渲染前的缺省断行列宽（首帧 LayoutViewport 即覆盖为真实正文宽）：
    终端常规 80 列。首帧前到达的键/鼠标按此列宽换算，行为可预期。 }
  kDefaultWrapCols = 80;

  { E3-T8 括号配对扫描上限（字节距离）：常规文件全篇可扫；异常不配对的
    大文件不把渲染拖进 O(全文) 反复扫描（超限按不配处理，行为确定）。 }
  kEditorBracketScanMax = 262144;

  { 变更标记数组初始容量（行数再大也按几何增长，逐键不重分配）。 }
  kEditorChangedInitCap = 64;

{ Ctrl+字母比对（大小写等价：'a' 与 'A' 同判；非字母不命中） }
function CtrlLetterIs(ACh: LongWord; ALower: Char): Boolean;
begin
  Result := (ACh = Ord(ALower)) or (ACh = Ord(ALower) - 32);
end;

{ E3-T8 括号族（纯字节面）：1=() 2=[] 3={}；0 = 非括号。
  AIsOpen 只在命中括号时有效。 }
function EditorBracketKind(ACh: AnsiChar; out AIsOpen: Boolean): Integer;
begin
  AIsOpen := True;
  case ACh of
    '(': Result := 1;
    ')': begin Result := 1; AIsOpen := False; end;
    '[': Result := 2;
    ']': begin Result := 2; AIsOpen := False; end;
    '{': Result := 3;
    '}': begin Result := 3; AIsOpen := False; end;
  else
    Result := 0;
  end;
end;

function EditorBracketChar(AKind: Integer; AOpen: Boolean): AnsiChar;
begin
  case AKind of
    1: if AOpen then Result := '(' else Result := ')';
    2: if AOpen then Result := '[' else Result := ']';
    3: if AOpen then Result := '{' else Result := '}';
  else
    Result := #0;
  end;
end;

function EditorPairTrigger(ACh: AnsiChar): Boolean;
begin
  Result := (ACh = '(') or (ACh = '[') or (ACh = '{') or
    (ACh = '''') or (ACh = '"');
end;

function EditorAutoPairPlan(ACh: AnsiChar; const ASelected: string;
  AInLiteral: Boolean; ANext: AnsiChar): TEditorPairPlan;
var
  LClose: AnsiChar;
begin
  Result.Kind := epkNone;
  Result.Text := '';
  Result.CaretDelta := 0;
  case ACh of
    '(': LClose := ')';
    '[': LClose := ']';
    '{': LClose := '}';
    '''': LClose := '''';
    '"': LClose := '"';
  else
    Exit;
  end;
  { 已在字符串/注释内：只有紧邻同类闭符时跳过（关闭引号），否则按普通字符。 }
  if AInLiteral then
  begin
    if ANext = LClose then
    begin
      Result.Kind := epkSkip;
      Result.CaretDelta := 1;
    end;
    Exit;
  end;
  if ASelected <> '' then
  begin
    Result.Kind := epkWrap;
    Result.Text := ACh + ASelected + LClose;
    Result.CaretDelta := System.Length(Result.Text);
    Exit;
  end;
  if ANext = LClose then
  begin
    Result.Kind := epkSkip;
    Result.CaretDelta := 1;
    Exit;
  end;
  { Pascal `(*` 注释起手：不自动补 `)`，保持注释语法可输入。 }
  if (ACh = '(') and (ANext = '*') then
    Exit;
  Result.Kind := epkPair;
  Result.Text := ACh + LClose;
  Result.CaretDelta := 1;
end;

function EditorBackspacePair(ALeft, ARight: AnsiChar): Boolean;
begin
  Result := ((ALeft = '(') and (ARight = ')')) or
    ((ALeft = '[') and (ARight = ']')) or
    ((ALeft = '{') and (ARight = '}')) or
    ((ALeft = '''') and (ARight = '''')) or
    ((ALeft = '"') and (ARight = '"'));
end;

function EditorLineInLiteral(const ALinePrefix: string): Boolean;
var
  LI: Integer;
  LQuote: Boolean;
  LC: Char;
begin
  LQuote := False;
  LI := 1;
  while LI <= System.Length(ALinePrefix) do
  begin
    LC := ALinePrefix[LI];
    if LQuote then
    begin
      if LC = '''' then
      begin
        if (LI < System.Length(ALinePrefix)) and
          (ALinePrefix[LI + 1] = '''') then
          Inc(LI)                        { Pascal 串内 '' = 一个引号 }
        else
          LQuote := False;
      end;
    end
    else if LC = '''' then
      LQuote := True
    else if (LC = '/') and (LI < System.Length(ALinePrefix)) and
      (ALinePrefix[LI + 1] = '/') then
      Exit(True)
    else if LC = '{' then
      Exit(True)
    else if (LC = '(') and (LI < System.Length(ALinePrefix)) and
      (ALinePrefix[LI + 1] = '*') then
      Exit(True);
    Inc(LI);
  end;
  Result := LQuote;
end;

{ Shift+键事件（合成选区用；core 的 Shift 移动臂 = 扩展选区）。 }
function ShiftKeyOf(ACode: TKeyCodeKind): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := ACode;
  Result.Modifiers := [kmShift];
end;

function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;
var
  LCtrl, LAlt, LShift: Boolean;
begin
  Result := edcNone;
  LCtrl := kmCtrl in AEv.Modifiers;
  LAlt := kmAlt in AEv.Modifiers;
  LShift := kmShift in AEv.Modifiers;
  case AEv.Code of
    kcUp:
      if LAlt and (not LCtrl) then
      begin
        if LShift then
          Result := edcDuplicateLine
        else
          Result := edcMoveLineUp;
      end;
    kcDown:
      if LAlt and (not LCtrl) then
      begin
        if LShift then
          Result := edcDuplicateLine
        else
          Result := edcMoveLineDown;
      end;
    kcChar:
      if LCtrl and LShift and (not LAlt) then
      begin
        { kitty 别名（legacy 终端把 Ctrl+Shift+字母压成 Ctrl+字母，到不了这里） }
        if CtrlLetterIs(AEv.Ch, 'd') then
          Result := edcDuplicateLine
        else if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteLine
        else if CtrlLetterIs(AEv.Ch, 'j') then
          Result := edcJoinLine
        else if CtrlLetterIs(AEv.Ch, 'u') then
          Result := edcToggleCase;
      end
      else if LCtrl and (not LAlt) and (not LShift) then
      begin
        { 唯一 Ctrl 字母：core 未认领 K（未认领 Ctrl+字母在 core 只会因 <32 被拒） }
        if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteToLineEnd;
      end
      else if LAlt and (not LCtrl) then
      begin
        if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteLine
        else if CtrlLetterIs(AEv.Ch, 'j') then
          Result := edcJoinLine
        else if CtrlLetterIs(AEv.Ch, 'u') then
          Result := edcToggleCase;
      end;
  else
    begin end;
  end;
end;

{ 逐码点切大小写：先算输出字节数（Simple Case Mapping 一对一码点，但 UTF-8
  字节长可变），再一次写满——长选区也不产生 O(n²) 拼接。 }
function EditorToggleCaseText(const AText: string): string;
var
  LI, LLen, LOut, LTotal: Integer;
  LDec: TUTF8DecodeResult;
  LCp, LMap: LongWord;
  LBuf: array[0..3] of Byte;
  LN: Integer;
begin
  LLen := System.Length(AText);
  if LLen = 0 then
    Exit('');
  LTotal := 0;
  LI := 1;
  while LI <= LLen do
  begin
    LDec := UTF8Decode(PByte(@AText[LI]), SizeUInt(LLen - LI + 1));
    if LDec.ByteLen = 0 then
    begin
      Inc(LTotal);                       { 非法字节原样透传 1 字节 }
      Inc(LI);
      Continue;
    end;
    LMap := LDec.CodePoint;
    if CodepointToUpper(LMap) <> LMap then
      LMap := CodepointToUpper(LMap)
    else
      LMap := CodepointToLower(LMap);
    Inc(LTotal, UTF8RuneLen(LMap));
    Inc(LI, LDec.ByteLen);
  end;
  System.SetLength(Result, LTotal);
  LOut := 1;
  LI := 1;
  while LI <= LLen do
  begin
    LDec := UTF8Decode(PByte(@AText[LI]), SizeUInt(LLen - LI + 1));
    if LDec.ByteLen = 0 then
    begin
      Result[LOut] := AText[LI];
      Inc(LOut);
      Inc(LI);
      Continue;
    end;
    LCp := LDec.CodePoint;
    if CodepointToUpper(LCp) <> LCp then
      LCp := CodepointToUpper(LCp)
    else
      LCp := CodepointToLower(LCp);
    LN := Integer(UTF8Encode(LCp, @LBuf[0]));
    if LN > 0 then
      System.Move(LBuf[0], Result[LOut], LN);
    Inc(LOut, LN);
    Inc(LI, LDec.ByteLen);
  end;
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
    fovOverCap: Result := eovOverCap;
    fovReadOnlyOverCap: Result := eovReadOnlyOverCap;
    fovBinary: Result := eovBinary;
    fovBadEncoding: Result := eovBadEncoding;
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

function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer; const AExtNote: string;
  AColFrom, AColTo: Integer): string;
var
  LNum, LRange: string;
begin
  Result := APath + AMark + ' ';
  LNum := IntToStr(ACursorRow + 1);     { 显示 1-based：ACursorRow 为 0-based 绝对行 }
  Result := Result + LNum + '/';
  LNum := IntToStr(ALineCount);
  Result := Result + LNum;
  if (AColFrom > 0) and (AColTo >= AColFrom) then
  begin
    Result := Result + ' · 列 ';
    LRange := IntToStr(AColFrom);
    Result := Result + LRange + '-';
    LRange := IntToStr(AColTo);
    Result := Result + LRange;
  end;
  if AExtNote <> '' then
    Result := Result + ' · ' + AExtNote;
  if AWidth <= 0 then
    Result := ''
  else if Integer(StringDisplayWidth(Result)) > AWidth then
    Result := TruncateToWidth(Result, AWidth);  { 显示宽：整字素丢弃，不撕 CJK }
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
  FSpanGen := 0;
  FShadow := nil;
  FShadowPath := '';
  FJobId := 0;
  FGen := 0;
  FTokRevision := 0;
  FTokGens := nil;
  FFrontier := -1;
  FChanged := nil;
  FChangedLen := 0;
  BracketCacheReset;
  FTopRow := 0;
  FOpen := False;
  FPath := '';
  FLang := lgNone;
  FNote := '';
  FCloseArmed := False;
  FShape := FileShapeOf(feLf, False);
  FReadOnly := False;
  FWrap := True;                         { E3-T6：软换行默认开（显示态） }
  FWrapCols := kDefaultWrapCols;
  FScrollOff := 0;
  FHighlightMaxLines := 0;
  FTopSeg := 0;
  FColOff := 0;
  FWantCol := -1;
  FWantCaret := -1;
  FVisRows := 1;
  FWrapScratch := nil;
  FWrapScratchCols := nil;
  WrapCacheClear;
end;

destructor TEditorFile.Destroy;
begin
  FHighlight.Free;                       { 升级面由本单元持有（buffer 是接口，引用计数自管） }
  FEditor := nil;
  FShadow := nil;
  inherited Destroy;
end;

function TEditorFile.Open(const APath, AText: string; ALang: TLangId;
  AEol: TFileEol; AHasBom: Boolean; AReadOnly: Boolean): Boolean;
begin
  Result := OpenShape(APath, AText, ALang, FileShapeOf(AEol, AHasBom), AReadOnly);
end;

function TEditorFile.OpenShape(const APath, AText: string; ALang: TLangId;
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
  ChangedReset;                          { E3-T8：新开 = 全干净 }
  BracketCacheReset;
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
  if FEditor <> nil then
  begin
    FShadow := FEditor;                  { 影子：同路径重开续撤销栈（E3-T7） }
    FShadowPath := FPath;
  end;
  FEditor := nil;
  FHighlight.Free;
  FHighlight := nil;
  FSpanGen := 0;
  FDoc := FileDocClean;
  FChangedLen := 0;                       { E3-T8：标记面随文档清空 }
  System.SetLength(FChanged, 0);
  BracketCacheReset;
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
  FPagePinned := False;
  FOpen := False;
  FCloseArmed := False;
  FShape := FileShapeOf(feLf, False);
  FReadOnly := False;
  FTopSeg := 0;
  FColOff := 0;
  FWantCol := -1;
  FWantCaret := -1;
  FVisRows := 1;
  FWrapCols := kDefaultWrapCols;
  WrapCacheClear;
  FFindOn := False;
  FFindQuery := '';
  FFindFlags := [];
  FFindHits := nil;
  FFindCur := -1;
  FFindTruncated := False;
end;

function TEditorFile.IsOpen: Boolean;
begin
  Result := FOpen;
end;

function TEditorFile.UndoBytes: Int64;
begin
  { 只读面无用户撤销语义（首载那一步不是用户操作）→ 恒 0，页脚不亮撤销提示 }
  if (not FOpen) or (FEditor = nil) or FReadOnly then
    Exit(0);
  Result := FEditor.UndoBytes;
end;

function TEditorFile.MemoryBytes: Int64;
var
  LI: Integer;
begin
  Result := 0;
  if FEditor <> nil then
    Inc(Result, FEditor.MemoryBytes);
  Inc(Result, System.Length(FFindHits) * SizeOf(TEditorFindHit));
  for LI := Low(FWrapCache) to High(FWrapCache) do
  begin
    Inc(Result, System.Length(FWrapCache[LI].Breaks) * SizeOf(Integer));
    Inc(Result, System.Length(FWrapCache[LI].ColStarts) * SizeOf(Integer));
  end;
  Inc(Result, System.Length(FWrapScratch) * SizeOf(Integer));
  Inc(Result, System.Length(FWrapScratchCols) * SizeOf(Integer));
end;

function TEditorFile.ReadOnly: Boolean;
begin
  Result := FReadOnly;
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

{ 行提供者：core 文档每次要行时直取 buffer 行视图（零拷贝；借用指针只在
  下一次编辑前有效，与 TBufferLineView 契约一致）。行体口径 = 行叶文本
  （行尾 LF 不算行体，与 core `GetLineForSyntax` 同源）。 }
procedure TEditorFile.LineView(AIndex: Integer; out AP: PAnsiChar;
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

{ 高亮 provider 面（core 文档域回调）：同一实现转发——取行口径单源。 }
procedure TEditorFile.GetLineP(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  LineView(LineIndex, P, Len);
end;

{ 编辑落账（buffer 内容变更的唯一汇点）：脏态机推进 + 升级面/变更标记按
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
  if FHighlight <> nil then
    FHighlight.ApplySpan(LSpan, FEditor.LineCount);            { ① 文档域增量失效 }
  PullFrontier(LSpan.Row - 1);                                  { ② 前沿回拉 }
  ChangedApplySpan(LSpan);                                      { ⑤ 变更标记 }
  { ⑥ 查找命中随内容失效：命中集是字节区间，编辑后必须按新文重算（否则区间
    越界/错位）。查找态在场的编辑才付这一次扫描；bar 输入不进 buffer，故打字
    路径不受影响（E3-T2）。 }
  if FFindOn then
    FindRefresh(FEditor.CaretByte);
end;

{ 末行是否空（caret 模型：空文 ∨ 以 LF 收尾 → 尾行体长 0）。O(1) 行视图。 }
function TEditorFile.SourceTailEmpty: Boolean;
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

{ ---- E3-T8 变更标记（纯显示态：容量几何增长，有效长度 = buffer 行数） ---- }

procedure TEditorFile.ChangedEnsure(ACount: Integer);
var
  LCap, LNew: Integer;
begin
  LCap := System.Length(FChanged);
  if LCap >= ACount then
    Exit;
  LNew := LCap;
  if LNew < kEditorChangedInitCap then
    LNew := kEditorChangedInitCap;
  while LNew < ACount do
    LNew := LNew * 2;
  System.SetLength(FChanged, LNew);
end;

procedure TEditorFile.ChangedReset;
var
  LCount: Integer;
begin
  LCount := LineCount;
  ChangedEnsure(LCount);
  FChangedLen := LCount;
  if LCount > 0 then
    FillChar(FChanged[0], LCount, 0);
end;

{ 改动跨度 → 变更行维护：先按行数差平移尾段（System.Move 语义含重叠），
  再标新插入行区间；纯删除标接合行（边界行内容已变）。增量与行索引对不上
  （未走 NoteEdited 的路径）时全清：宁可少标，不误导。 }
procedure TEditorFile.ChangedApplySpan(const ASpan: TEditorEditSpan);
var
  LDelta, LOldLen, LNewLen, LBase, LRemoved, LInserted: Integer;
  LCopyFrom, LCopyCount, LI: Integer;
begin
  LOldLen := FChangedLen;
  LDelta := ASpan.InsertedLines - ASpan.RemovedLines;
  LNewLen := LOldLen + LDelta;
  if LNewLen <> LineCount then
  begin
    ChangedReset;
    Exit;
  end;
  LBase := ASpan.Row;
  if LBase < 0 then
    LBase := 0;
  if LBase > LOldLen then
    LBase := LOldLen;
  LRemoved := ASpan.RemovedLines;
  LInserted := ASpan.InsertedLines;
  if LRemoved < 0 then
    LRemoved := 0;
  if LInserted < 0 then
    LInserted := 0;
  LCopyFrom := LBase + LRemoved;
  if LCopyFrom > LOldLen then
    LCopyFrom := LOldLen;
  LCopyCount := LOldLen - LCopyFrom;
  ChangedEnsure(LNewLen);
  { 尾段先落位（两个方向同一处），再写接合区间——反向 Move 会把源起点
    搬到 LBase，先标后搬会把纯删除的接合行标记覆盖回干净。 }
  if (LDelta <> 0) and (LCopyCount > 0) then
    System.Move(FChanged[LCopyFrom], FChanged[LCopyFrom + LDelta], LCopyCount);
  if LInserted > 0 then
  begin
    for LI := 0 to LInserted - 1 do
      if (LBase + LI >= 0) and (LBase + LI < LNewLen) then
        FChanged[LBase + LI] := 1;
  end
  else if (LBase >= 0) and (LBase < LNewLen) then
    FChanged[LBase] := 1;
  FChangedLen := LNewLen;
end;

function TEditorFile.Changed(ARow: Integer): Boolean;
begin
  Result := (ARow >= 0) and (ARow < FChangedLen) and (FChanged[ARow] <> 0);
end;

{ ---- E3-T8 括号匹配（caret 相邻字节对；结果按 caret+世代缓存） ---- }

procedure TEditorFile.BracketCacheReset;
begin
  FBracketValid := False;
  FBracketCaret := -1;
  FBracketGen := -1;
  FBracketOpenRow := 0;
  FBracketOpenOfs := 0;
  FBracketCloseRow := 0;
  FBracketCloseOfs := 0;
end;

function TEditorFile.BracketMatchAtCaret(out AOpenRow, AOpenOfs, ACloseRow,
  ACloseOfs: Integer): Boolean;
var
  LCaret, LGen, LLen, LPos, LStep, LDepth, LI, LFoundByte: Integer;
  LKind: Integer;
  LIsOpen, LFound: Boolean;
  LOpenCh, LCloseCh: AnsiChar;
  LByte: AnsiChar;
  LProbe: string;
  LView: TBufferLineView;
  LRow, LRel, LBodyLen, LDist: Integer;
  LP: PAnsiChar;

  { 同一深度规则供双向扫描复用（与旧字节面逐值语义一致）。 }
  procedure Consider(ACh: AnsiChar);
  begin
    if ACh = LOpenCh then
    begin
      if not LIsOpen then
      begin
        if LDepth = 0 then
          LFound := True
        else
          Dec(LDepth);
      end
      else
        Inc(LDepth);
    end
    else if ACh = LCloseCh then
    begin
      if LIsOpen then
      begin
        if LDepth = 0 then
          LFound := True
        else
          Dec(LDepth);
      end
      else
        Inc(LDepth);
    end;
  end;

begin
  AOpenRow := 0;
  AOpenOfs := 0;
  ACloseRow := 0;
  ACloseOfs := 0;
  Result := False;
  if (FEditor = nil) or (not FOpen) then
    Exit;
  LCaret := FEditor.CaretByte;
  LGen := FTokRevision;
  if (FBracketCaret = LCaret) and (FBracketGen = LGen) then
  begin
    if FBracketValid then
    begin
      AOpenRow := FBracketOpenRow;
      AOpenOfs := FBracketOpenOfs;
      ACloseRow := FBracketCloseRow;
      ACloseOfs := FBracketCloseOfs;
      Result := True;
    end;
    Exit;
  end;
  FBracketCaret := LCaret;
  FBracketGen := LGen;
  FBracketValid := False;
  LLen := Integer(FEditor.ByteLen);
  { caret 相邻字节：先右后左（光标停在左括号之后即视为该括号配对）。 }
  LPos := -1;
  LKind := 0;
  LIsOpen := True;
  if (LCaret >= 0) and (LCaret < LLen) then
  begin
    LProbe := FEditor.TextSlice(LCaret, 1);
    if LProbe <> '' then
    begin
      LKind := EditorBracketKind(LProbe[1], LIsOpen);
      if LKind <> 0 then
        LPos := LCaret;
    end;
  end;
  if (LPos < 0) and (LCaret > 0) and (LCaret <= LLen) then
  begin
    LProbe := FEditor.TextSlice(LCaret - 1, 1);
    if LProbe <> '' then
    begin
      LKind := EditorBracketKind(LProbe[1], LIsOpen);
      if LKind <> 0 then
        LPos := LCaret - 1;
    end;
  end;
  if LPos < 0 then
    Exit;                                { 相邻字节无括号：不配（缓存已置） }
  LOpenCh := EditorBracketChar(LKind, True);
  LCloseCh := EditorBracketChar(LKind, False);
  if LIsOpen then
    LStep := 1
  else
    LStep := -1;
  LDepth := 0;
  LFound := False;
  LFoundByte := -1;
  LDist := 0;
  LRow := FEditor.LineOfByte(LPos);
  LRel := LPos - Integer(FEditor.LineStart(LRow));
  if LStep > 0 then
  begin
    LI := LRel + 1;
    while (LRow < FEditor.LineCount) and (not LFound) do
    begin
      LView := FEditor.LineView(LRow);
      LBodyLen := Integer(LView.Text.Len);
      LP := LView.Text.Data;
      while LI < LBodyLen do
      begin
        Inc(LDist);
        if LDist > kEditorBracketScanMax then
          Break;
        LByte := LP[LI];
        Consider(LByte);
        if LFound then
        begin
          LFoundByte := Integer(FEditor.LineStart(LRow)) + LI;
          Break;
        end;
        Inc(LI);
      end;
      if LFound or (LDist > kEditorBracketScanMax) then
        Break;
      Inc(LRow);
      if LRow >= FEditor.LineCount then
        Break;
      Inc(LDist);                        { 行间 LF：旧字节面同样计入距离 }
      if LDist > kEditorBracketScanMax then
        Break;
      LI := 0;
    end;
  end
  else
  begin
    LI := LRel - 1;
    while (LRow >= 0) and (not LFound) do
    begin
      LView := FEditor.LineView(LRow);
      LBodyLen := Integer(LView.Text.Len);
      LP := LView.Text.Data;
      while LI >= 0 do
      begin
        Inc(LDist);
        if LDist > kEditorBracketScanMax then
          Break;
        LByte := LP[LI];
        Consider(LByte);
        if LFound then
        begin
          LFoundByte := Integer(FEditor.LineStart(LRow)) + LI;
          Break;
        end;
        Dec(LI);
      end;
      if LFound or (LDist > kEditorBracketScanMax) then
        Break;
      Dec(LRow);
      if LRow < 0 then
        Break;
      Inc(LDist);                        { 行间 LF：旧字节面同样计入距离 }
      if LDist > kEditorBracketScanMax then
        Break;
      LView := FEditor.LineView(LRow);
      LI := Integer(LView.Text.Len) - 1;
    end;
  end;
  if not LFound then
    Exit;
  if LIsOpen then
  begin
    FBracketOpenRow := FEditor.LineOfByte(LPos);
    FBracketCloseRow := FEditor.LineOfByte(LFoundByte);
  end
  else
  begin
    FBracketOpenRow := FEditor.LineOfByte(LFoundByte);
    FBracketCloseRow := FEditor.LineOfByte(LPos);
  end;
  FBracketOpenOfs := Integer(FEditor.LineStart(FBracketOpenRow));
  FBracketCloseOfs := Integer(FEditor.LineStart(FBracketCloseRow));
  if LIsOpen then
  begin
    FBracketOpenOfs := LPos - FBracketOpenOfs;
    FBracketCloseOfs := LFoundByte - FBracketCloseOfs;
  end
  else
  begin
    FBracketOpenOfs := LFoundByte - FBracketOpenOfs;
    FBracketCloseOfs := LPos - FBracketCloseOfs;
  end;
  FBracketValid := True;
  AOpenRow := FBracketOpenRow;
  AOpenOfs := FBracketOpenOfs;
  ACloseRow := FBracketCloseRow;
  ACloseOfs := FBracketCloseOfs;
  Result := True;
end;

function TEditorFile.LineCount: Integer;
begin
  if FEditor = nil then
    Exit(0);                             { 关面：无行（旧行表清空同口径） }
  Result := FEditor.LineCount;           { O(1)：buffer 行索引（caret 模型） }
end;

function TEditorFile.LineText(AIndex: Integer): string;
begin
  if (FEditor = nil) or (AIndex < 0) then
    Exit('');
  Result := FEditor.LineText(AIndex);    { buffer 越界 → ''（同旧行表） }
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
var
  LPage: Integer;
  LCaret, LLineStart: Integer;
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
  FPagePinned := False;                  { 任意键解除滚轮驻留（页顶恢复跟随） }
  { E3-T6 显示态键（只读面同样放行：纯视图动作，不碰 buffer）：
    Alt+Z 切换软换行；Alt+Left/Right 水平滚动（wrap 关）；
    wrap 开时 Up/Down/PgUp/PgDn 按视觉行移动（Shift = 扩选）。 }
  if (AEv.Code = kcChar) and (kmAlt in AEv.Modifiers) and
    (not (kmCtrl in AEv.Modifiers)) and CtrlLetterIs(AEv.Ch, 'z') then
  begin
    ToggleWrap;
    Exit(ekoConsumed);
  end;
  if ((AEv.Code = kcLeft) or (AEv.Code = kcRight)) and
    (kmAlt in AEv.Modifiers) and (not (kmCtrl in AEv.Modifiers)) then
  begin
    if AEv.Code = kcLeft then
      ScrollColumns(-CODE888_TUI_EDITOR_HSCROLL_STEP, FWrapCols)
    else
      ScrollColumns(CODE888_TUI_EDITOR_HSCROLL_STEP, FWrapCols);
    Exit(ekoConsumed);
  end;
  if FWrap and (not (kmAlt in AEv.Modifiers)) and
    (not (kmCtrl in AEv.Modifiers)) then
  begin
    case AEv.Code of
      kcUp:
        begin
          VisualMove(-1, kmShift in AEv.Modifiers);
          Exit(ekoConsumed);
        end;
      kcDown:
        begin
          VisualMove(1, kmShift in AEv.Modifiers);
          Exit(ekoConsumed);
        end;
      kcPageUp, kcPageDown:
        begin
          LPage := FVisRows - 1;
          if LPage < 1 then
            LPage := 1;
          if AEv.Code = kcPageUp then
            VisualMove(-LPage, kmShift in AEv.Modifiers)
          else
            VisualMove(LPage, kmShift in AEv.Modifiers);
          Exit(ekoConsumed);
        end;
    else
      begin end;
    end;
  end;
  { E5-T3 文档级移动：Ctrl+Home/End（Shift = 从当前锚扩选到文首/文末）。
    core 的 Home/End 只认行端（Ctrl 修饰被忽略），故在委派前拦截；只读面
    同样放行（纯浏览/选区动作，不碰 buffer）。 }
  if ((AEv.Code = kcHome) or (AEv.Code = kcEnd)) and
    (kmCtrl in AEv.Modifiers) and (not (kmAlt in AEv.Modifiers)) then
  begin
    FPagePinned := False;
    FWantCol := -1;
    FWantCaret := -1;
    if kmShift in AEv.Modifiers then
    begin
      if AEv.Code = kcHome then
        SelectToByte(SelAnchorByte, 0)
      else
        SelectToByte(SelAnchorByte, Integer(FEditor.ByteLen));
    end
    else if AEv.Code = kcHome then
      FEditor.MoveTo(0)
    else
      FEditor.MoveTo(Integer(FEditor.ByteLen));
    Exit(ekoConsumed);
  end;
  FWantCol := -1;                        { 非垂直视觉移动：解除期望列 }
  FWantCaret := -1;
  { E3-T6 只读降级：只放行浏览/选区/复制键；编辑/保存/撤销/行命令一律
    fail-closed 并落统一行文（不静默吞键，也不落 buffer）。 }
  if FReadOnly then
  begin
    case AEv.Code of
      kcLeft, kcRight, kcUp, kcDown, kcHome, kcEnd, kcPageUp, kcPageDown:
        if kmAlt in AEv.Modifiers then
          FNote := EditorReadOnlyEditNote   { Alt+方向/Home/End = 行命令位 }
        else
          FEditor.HandleKey(AEv);           { 移动/选区扩展：只读可用 }
      kcChar:
        if kmCtrl in AEv.Modifiers then
        begin
          if CtrlLetterIs(AEv.Ch, 'a') or CtrlLetterIs(AEv.Ch, 'c') then
            FEditor.HandleKey(AEv)          { 全选/复制：纯读委派 }
          else
            FNote := EditorReadOnlyEditNote;
        end
        else if not (kmAlt in AEv.Modifiers) then
          FNote := EditorReadOnlyEditNote;  { 可打印字符：拒写 }
    else
      FNote := EditorReadOnlyEditNote;       { Enter/Tab/Backspace/Delete 等 }
    end;
    Exit(ekoConsumed);
  end;
  { E3-T5 行命令组先于通用键路：命中即单撤销步完成并吞键。 }
  case EditorCommandOf(AEv) of
    edcDuplicateLine:
      begin
        DuplicateLine;
        Exit(ekoConsumed);
      end;
    edcMoveLineUp:
      begin
        MoveLineUp;
        Exit(ekoConsumed);
      end;
    edcMoveLineDown:
      begin
        MoveLineDown;
        Exit(ekoConsumed);
      end;
    edcDeleteLine:
      begin
        DeleteLine;
        Exit(ekoConsumed);
      end;
    edcDeleteToLineEnd:
      begin
        DeleteToLineEnd;
        Exit(ekoConsumed);
      end;
    edcJoinLine:
      begin
        JoinWithNext;
        Exit(ekoConsumed);
      end;
    edcToggleCase:
      begin
        ToggleCaseSelection;
        Exit(ekoConsumed);
      end;
  else
    begin end;
  end;
  case AEv.Code of
    kcChar:
      if kmCtrl in AEv.Modifiers then
      begin
        { R882 T0.5：Shift 参与判定。Ctrl+Shift+Z 显式重做（core 也认
          Shift，但这里把键表语义钉在 app 侧，避免「忽略 Shift 当 undo」的
          漂移）；Ctrl+W 删前一词、Ctrl+U 删到行首，均单撤销步。 }
        if (kmShift in AEv.Modifiers) and CtrlLetterIs(AEv.Ch, 'z') then
        begin
          FEditor.Redo;
          NoteEdited;
          Exit(ekoConsumed);
        end;
        if (not (kmShift in AEv.Modifiers)) and CtrlLetterIs(AEv.Ch, 'w') then
        begin
          FEditor.DeleteWordBackward;
          NoteEdited;
          Exit(ekoConsumed);
        end;
        if (not (kmShift in AEv.Modifiers)) and CtrlLetterIs(AEv.Ch, 'u') then
        begin
          LCaret := FEditor.CaretByte;
          LLineStart := LineStartByte(RowOfByte(LCaret));
          if LCaret > LLineStart then
            EditRange(LLineStart, LCaret, '', LLineStart);
          Exit(ekoConsumed);
        end;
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
      begin
        { E6-A：触发字符先走配对决策；非触发字符不付出行前缀拷贝成本。 }
        if (AEv.Ch <= 127) and EditorPairTrigger(AnsiChar(AEv.Ch)) and
          AutoPairAtCaret(AEv.Ch) then
          { consumed }
        else
          DelegateEdit(AEv);             { 可打印字符（无 Ctrl/Alt）委派 }
      end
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
    kcBackspace:
      if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
        DelegateEdit(AEv)                { 词删/修饰语义保持 core 原路 }
      else if BackspacePairAtCaret then
        { consumed }                     { E6-A 空对一次删两字节 }
      else
        DelegateEdit(AEv);
    kcDelete:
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
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;     { E3-T6 只读：粘贴拒写 }
    Exit;
  end;
  if AText = '' then
    Exit(True);                          { 空粘贴：接受且零副作用 }
  { 文件域帽（与打开同帽）：现值 + 粘贴值 > 帽即拒（不截断）。选区替换会略高估
    （替换本可缩身），拒绝侧保守——与 composer 帽「reject-don't-truncate」同锚。 }
  if FEditor.ByteLen + Int64(System.Length(AText)) >
    Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.PasteText(AText);              { 替换选区 = core 单撤销步 }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorFile.AutoPairAtCaret(ACh: LongWord): Boolean;
var
  LBase, LLen, LNext, LLineStart, LSelStart, LSelEnd: Integer;
  LPlan: TEditorPairPlan;
  LSel, LLinePrefix, LProbe: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  if (ACh > 127) or (not EditorPairTrigger(AnsiChar(ACh))) then
    Exit;
  LLen := Integer(FEditor.ByteLen);
  if HasSelection then
  begin
    FEditor.SelectionSpan(LSelStart, LSelEnd);
    LBase := LSelStart;
    LSel := FEditor.TextSlice(LSelStart, LSelEnd - LSelStart);
  end
  else
  begin
    LBase := FEditor.CaretByte;
    LSel := '';
  end;
  if LBase < LLen then
  begin
    LProbe := FEditor.TextSlice(LBase, 1);
    if LProbe <> '' then
      LNext := Byte(LProbe[1])
    else
      LNext := 0;
  end
  else
    LNext := 0;
  LLineStart := LineStartByte(RowOfByte(LBase));
  LLinePrefix := FEditor.TextSlice(LLineStart, LBase - LLineStart);
  LPlan := EditorAutoPairPlan(AnsiChar(ACh), LSel,
    EditorLineInLiteral(LLinePrefix), AnsiChar(LNext));
  case LPlan.Kind of
    epkNone:
      Exit;
    epkSkip:
      begin
        FEditor.MoveTo(FEditor.CaretByte + 1);  { 跳过已有闭符：零撤销步 }
        Result := True;
      end;
    epkPair, epkWrap:
      begin
        if not PasteAtCaret(LPlan.Text) then
          Exit;                          { 只读/帽拒绝：交回普通输入 }
        FEditor.MoveTo(LBase + LPlan.CaretDelta);
        Result := True;
      end;
  end;
end;

function TEditorFile.BackspacePairAtCaret: Boolean;
var
  LCaret: Integer;
  LProbe: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  if HasSelection then
    Exit;                                { 有选区：交 core 删选区 }
  LCaret := FEditor.CaretByte;
  if (LCaret <= 0) or (LCaret >= Integer(FEditor.ByteLen)) then
    Exit;
  LProbe := FEditor.TextSlice(LCaret - 1, 2);
  if System.Length(LProbe) < 2 then
    Exit;
  if not EditorBackspacePair(LProbe[1], LProbe[2]) then
    Exit;
  Result := EditRange(LCaret - 1, LCaret + 1, '', LCaret - 1);
end;

function TEditorFile.ApplyText(const ANewText: string; ANewCaret: Integer): Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  if Int64(System.Length(ANewText)) > Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.ReplaceContent(ANewText, ANewCaret);   { 单撤销步（core 整文替换） }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorFile.CaretWindow(ABefore, AAfter: Integer;
  out AStartByte: Integer): string;
var
  LCaret, LFrom, LTo: Integer;
begin
  Result := '';
  AStartByte := 0;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LFrom := LCaret - ABefore;
  if LFrom < 0 then
    LFrom := 0;
  LTo := LCaret + AAfter;
  if LTo > Integer(FEditor.ByteLen) then
    LTo := Integer(FEditor.ByteLen);
  if LTo <= LFrom then
    Exit;
  AStartByte := LFrom;
  Result := FEditor.TextSlice(LFrom, LTo - LFrom);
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
  if (LRow < 0) or (LRow >= FEditor.LineCount) then
    Exit;
  LStart := Integer(FEditor.LineStart(LRow));
  if LCaret <= LStart then
    Exit;
  Result := FEditor.TextSlice(LStart, LCaret - LStart);
end;

function TEditorFile.IndentTextForEnter(const APrevLine: string): string;
begin
  Result := EditorEnterText(APrevLine, IndentKindOfLang(FLang));
end;

procedure TEditorFile.EnterWithIndent;
begin
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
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
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  { 文件域帽与粘贴同口径（+1 字节，保守判；超帽拒绝不截断） }
  if FEditor.ByteLen + 1 > Int64(CODE888_TUI_FILE_MAX_BYTES) then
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
  LContent, LNew: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  LCount := FEditor.LineCount;
  if LCount <= 0 then
    Exit;
  FEditor.SelectionSpan(LSelStart, LSelEnd);
  LCaret := FEditor.CaretByte;
  if LSelEnd > LSelStart then
  begin
    LRow0 := FEditor.LineOfByte(LSelStart);
    LRow1 := FEditor.LineOfByte(LSelEnd);
    { 选区止于行首：该行未被覆盖（主流编辑器同口径） }
    if (LRow1 > LRow0) and
      (LSelEnd = Integer(FEditor.LineStart(LRow1))) then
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

  { 命令级整篇成文：一次所有权拷贝（逐键路径不再付此成本）。 }
  LContent := FEditor.Content;
  System.SetLength(LCnts, LCount);
  LTotal := 0;
  for LRow := LRow0 to LRow1 do
  begin
    LLineStart := Integer(FEditor.LineStart(LRow));
    if LRow + 1 < LCount then
      LLineEnd := Integer(FEditor.LineStart(LRow + 1)) - 1   { LF 位置 = 行体尾 }
    else
      LLineEnd := System.Length(LContent);
    if LLineEnd < LLineStart then
      LLineEnd := LLineStart;
    LCnts[LRow] := EditorOutdentBytesP(@LContent[LLineStart + 1],
      LLineEnd - LLineStart);
    Inc(LTotal, LCnts[LRow]);
  end;
  if LTotal <= 0 then
    Exit;                                { 无可反缩进：零副作用 }

  { 新全文一次构造：逐行抄行体、跳过本行删除前缀；行间 LF 原样保留 }
  System.SetLength(LNew, System.Length(LContent) - LTotal);
  LOut := 1;
  for LRow := 0 to LCount - 1 do
  begin
    LLineStart := Integer(FEditor.LineStart(LRow));
    if LRow + 1 < LCount then
      LLineEnd := Integer(FEditor.LineStart(LRow + 1)) - 1
    else
      LLineEnd := System.Length(LContent);
    if LLineEnd < LLineStart then
      LLineEnd := LLineStart;
    LSkip := LCnts[LRow];
    LCopyLen := LLineEnd - LLineStart - LSkip;
    if LCopyLen > 0 then
      System.Move(LContent[LLineStart + LSkip + 1], LNew[LOut], LCopyLen);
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
    LLineStart := Integer(FEditor.LineStart(LRow));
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

function TEditorFile.ScrollMargin(AVisibleRows: Integer): Integer;
begin
  Result := FScrollOff;
  if Result < 0 then
    Result := 0;
  if AVisibleRows < 3 then
    Result := 0
  else if Result > (AVisibleRows - 1) div 2 then
    Result := (AVisibleRows - 1) div 2;
end;

procedure TEditorFile.FollowCursor(AVisibleRows, ACursorRow: Integer);
var
  LMargin: Integer;
begin
  if not FPagePinned then
  begin
    FTopRow := EditorPageTop(ACursorRow, FTopRow, AVisibleRows);
    { E4 scrolloff：贴边跟随后再留边距（文件首尾钳制优先，边距不得把页顶
      推到负行或越过末页）。 }
    LMargin := ScrollMargin(AVisibleRows);
    if LMargin > 0 then
    begin
      if ACursorRow - FTopRow < LMargin then
        FTopRow := ACursorRow - LMargin
      else if FTopRow + AVisibleRows - 1 - ACursorRow < LMargin then
        FTopRow := ACursorRow - AVisibleRows + 1 + LMargin;
    end;
  end;
  ClampTop(AVisibleRows);
end;

function TEditorFile.TopRow: Integer;
begin
  Result := FTopRow;
end;

function TEditorFile.ScrollColumns(ADelta, ACols: Integer): Boolean;
var
  LMax, LNew: Integer;
begin
  Result := False;
  if (not FOpen) or FWrap or (ADelta = 0) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  LMax := MaxVisibleWidth - ACols;
  if LMax < 0 then
    LMax := 0;
  LNew := FColOff + ADelta;
  if LNew < 0 then
    LNew := 0
  else if LNew > LMax then
    LNew := LMax;
  if LNew <> FColOff then
  begin
    FColOff := LNew;
    FPagePinned := True;                 { 视图驻留：跟随不抢回偏移（任意键解除） }
    Result := True;
  end;
end;

function TEditorFile.ScrollPage(ADelta, AVisibleRows: Integer): Boolean;
var
  LBeforeRow, LBeforeSeg, LI, LCount: Integer;
  LRow, LSeg: Integer;
begin
  Result := False;
  if not FOpen then
    Exit;
  FPagePinned := True;                   { 滚轮驻留：下一帧不追光标 }
  if not FWrap then
  begin
    LBeforeRow := FTopRow;
    Inc(FTopRow, ADelta);
    ClampTop(AVisibleRows);
    Exit(FTopRow <> LBeforeRow);
  end;
  if (ADelta = 0) or (AVisibleRows <= 0) then
    Exit;
  if FWrapCols < 1 then
    FWrapCols := 1;
  LBeforeRow := FTopRow;
  LBeforeSeg := FTopSeg;
  LRow := FTopRow;
  LSeg := FTopSeg;
  if ADelta > 0 then
  begin
    for LI := 1 to ADelta do
      if not StepVisual(LRow, LSeg, FWrapCols) then
        Break;
  end
  else
    for LI := 1 to -ADelta do
      if not StepVisualBack(LRow, LSeg, FWrapCols) then
        Break;
  FTopRow := LRow;
  FTopSeg := LSeg;
  if ADelta > 0 then
  begin
    { 向下滚到末屏：不足一屏时回退，保持末视觉行贴底（不留空页）。 }
    LCount := 0;
    LRow := FTopRow;
    LSeg := FTopSeg;
    while LCount < AVisibleRows do
    begin
      Inc(LCount);
      if not StepVisual(LRow, LSeg, FWrapCols) then
        Break;
    end;
    if LCount < AVisibleRows then
      for LI := 1 to AVisibleRows - LCount do
        if not StepVisualBack(FTopRow, FTopSeg, FWrapCols) then
          Break;
  end;
  Result := (FTopRow <> LBeforeRow) or (FTopSeg <> LBeforeSeg);
end;

function TEditorFile.PagePinned: Boolean;
begin
  Result := FPagePinned;
end;

function TEditorFile.LineStartByte(ARow: Integer): Integer;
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

function TEditorFile.LineBodyEnd(ARow: Integer): Integer;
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

function TEditorFile.RowOfByte(AByte: Integer): Integer;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  if FEditor.LineCount <= 0 then
    Exit;
  Result := FEditor.LineOfByte(AByte);   { O(log n)，越界 clamp }
end;

{ 断点缓存（E3-T6）：清空槽位与驻留数组（关页/换文件时释放内存）。 }
procedure TEditorFile.WrapCacheClear;
var
  LI: Integer;
begin
  for LI := 0 to High(FWrapCache) do
  begin
    FWrapCache[LI].Row := -1;
    FWrapCache[LI].Cols := 0;
    FWrapCache[LI].SegCount := 0;
    FWrapCache[LI].Rev := 0;
    System.SetLength(FWrapCache[LI].Breaks, 0);
    System.SetLength(FWrapCache[LI].ColStarts, 0);
  end;
end;

{ 断点表赋值：容量只增不减（稳态零分配；Length = 容量，消费方以段数为准）。 }
procedure WrapCopyCount(var ADst: TTuiWrapBreaks; const ASrc: TTuiWrapBreaks;
  ACount: Integer);
var
  LCap: Integer;
begin
  if ACount <= 0 then
    Exit;
  LCap := System.Length(ADst);
  if LCap < ACount then
  begin
    if LCap < 8 then
      LCap := 8;
    while LCap < ACount do
      LCap := LCap * 2;
    System.SetLength(ADst, LCap);
  end;
  System.Move(ASrc[0], ADst[0], ACount * SizeOf(Integer));
end;

function TEditorFile.WrapBreaksOf(ARow, ACols: Integer;
  out ABreaks, AColStarts: TTuiWrapBreaks): Integer;
var
  LSlot: ^TEditorWrapEntry;
  LP: PAnsiChar;
  LLen: Integer;
begin
  ABreaks := nil;
  AColStarts := nil;
  if ACols < 1 then
    ACols := 1;
  if ARow < 0 then
    ARow := 0
  else if ARow > LineCount - 1 then
    ARow := LineCount - 1;
  if ARow < 0 then
    Exit(1);
  LSlot := @FWrapCache[ARow mod CODE888_TUI_EDITOR_WRAP_CACHE_LINES];
  if (LSlot^.Row = ARow) and (LSlot^.Cols = ACols) and
    (LSlot^.Rev = FTokRevision) and (LSlot^.SegCount > 0) then
  begin
    ABreaks := LSlot^.Breaks;
    AColStarts := LSlot^.ColStarts;
    Exit(LSlot^.SegCount);
  end;
  LineView(ARow, LP, LLen);
  Result := TuiWrapBreaksCols(LP, LLen, ACols, FWrapScratch, FWrapScratchCols,
    CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS);
  if Result > CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS then
  begin
    { 超帽长行：本次直接用 scratch，不驻留（草稿容量仍复用）；槽位作废。 }
    LSlot^.Row := -1;
    LSlot^.SegCount := 0;
    ABreaks := FWrapScratch;
    AColStarts := FWrapScratchCols;
    Exit;
  end;
  WrapCopyCount(LSlot^.Breaks, FWrapScratch, Result);
  WrapCopyCount(LSlot^.ColStarts, FWrapScratchCols, Result);
  LSlot^.Row := ARow;
  LSlot^.Cols := ACols;
  LSlot^.Rev := FTokRevision;
  LSlot^.SegCount := Result;
  ABreaks := LSlot^.Breaks;
  AColStarts := LSlot^.ColStarts;
end;

function TEditorFile.SegCountOfRow(ARow, ACols: Integer): Integer;
var
  LBreaks, LCols: TTuiWrapBreaks;
begin
  Result := WrapBreaksOf(ARow, ACols, LBreaks, LCols);
end;

function TEditorFile.StepVisual(var ARow, ASeg, ACols: Integer): Boolean;
var
  LCount: Integer;
begin
  Result := False;
  if (ARow < 0) or (ARow > LineCount - 1) then
    Exit;
  LCount := SegCountOfRow(ARow, ACols);
  if ASeg + 1 < LCount then
  begin
    Inc(ASeg);
    Exit(True);
  end;
  if ARow + 1 <= LineCount - 1 then
  begin
    Inc(ARow);
    ASeg := 0;
    Exit(True);
  end;
end;

function TEditorFile.StepVisualBack(var ARow, ASeg, ACols: Integer): Boolean;
begin
  Result := False;
  if (ARow < 0) or (ARow > LineCount - 1) then
    Exit;
  if ASeg > 0 then
  begin
    Dec(ASeg);
    Exit(True);
  end;
  if ARow > 0 then
  begin
    Dec(ARow);
    ASeg := SegCountOfRow(ARow, ACols) - 1;
    if ASeg < 0 then
      ASeg := 0;
    Exit(True);
  end;
end;

procedure TEditorFile.ClampTopVisual(ACols: Integer);
var
  LCount: Integer;
begin
  if ACols < 1 then
    ACols := 1;
  if LineCount <= 0 then
  begin
    FTopRow := 0;
    FTopSeg := 0;
    Exit;
  end;
  if FTopRow < 0 then
    FTopRow := 0
  else if FTopRow > LineCount - 1 then
    FTopRow := LineCount - 1;
  if not FWrap then
  begin
    FTopSeg := 0;
    Exit;
  end;
  if FTopSeg < 0 then
    FTopSeg := 0;
  LCount := SegCountOfRow(FTopRow, ACols);
  if FTopSeg > LCount - 1 then
    FTopSeg := LCount - 1;
  if FTopSeg < 0 then
    FTopSeg := 0;
end;

function TEditorFile.SegByteAtCol(AP: PAnsiChar; ALen, ACol: Integer;
  ALastSeg: Boolean): Integer;
var
  LPos, LStepB, LStepW, LLast: Integer;
begin
  if ACol < 0 then
    ACol := 0;
  Result := BytePosForColP(AP, ALen, ACol);
  if ALastSeg or (ALen <= 0) or (Result < ALen) then
    Exit;
  { 非末段右端：吸附段内末字素起点——caret 留本视觉行，不跳到下一段首
    （断点字节属于下一段；不吸附会让 Down 一次跳过一条视觉行）。 }
  LPos := 0;
  LLast := 0;
  while LPos < ALen do
  begin
    if not RowDisplayStep(AP, ALen, LPos, LStepB, LStepW) then
      Break;
    LLast := LPos;
    Inc(LPos, LStepB);
  end;
  Result := LLast;
end;

function TEditorFile.SelAnchorByte: Integer;
var
  LStart, LEnd, LCaret: Integer;
begin
  LCaret := CaretByte;
  if not HasSelection then
    Exit(LCaret);
  FEditor.SelectionSpan(LStart, LEnd);
  if LCaret <= LStart then
    Result := LEnd
  else
    Result := LStart;
end;

function TEditorFile.CaretScreenCol(ACols: Integer): Integer;
var
  LCaret, LRow, LSeg, LLen, LRel: Integer;
  LP: PAnsiChar;
  LBreaks, LCols: TTuiWrapBreaks;
  LCount: Integer;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  LCaret := FEditor.CaretByte;
  if not SegmentOfByte(LCaret, ACols, LRow, LSeg) then
    Exit;
  LineView(LRow, LP, LLen);
  LRel := LCaret - LineStartByte(LRow);
  Result := RowDisplayColP(LP, LLen, LRel);
  if FWrap then
  begin
    LCount := WrapBreaksOf(LRow, ACols, LBreaks, LCols);
    if (LSeg >= 0) and (LSeg < LCount) and (LSeg < System.Length(LCols)) then
      Dec(Result, LCols[LSeg]);
  end;
end;

function TEditorFile.MaxVisibleWidth: Integer;
var
  LRow, LLeft, LLen, LW: Integer;
  LP: PAnsiChar;
begin
  Result := 0;
  LRow := FTopRow;
  LLeft := FVisRows;
  if LLeft < 1 then
    LLeft := 1;
  while (LRow < LineCount) and (LLeft > 0) do
  begin
    LineView(LRow, LP, LLen);
    LW := RowDisplayColP(LP, LLen, LLen);
    if LW > Result then
      Result := LW;
    Inc(LRow);
    Dec(LLeft);
  end;
end;

function TEditorFile.WrapOn: Boolean;
begin
  Result := FWrap;
end;

function TEditorFile.WrapCols: Integer;
begin
  Result := FWrapCols;
end;

function TEditorFile.ColOff: Integer;
begin
  Result := FColOff;
end;

function TEditorFile.HScrollActive(ACols: Integer): Boolean;
begin
  if ACols < 1 then
    ACols := 1;
  Result := FOpen and (not FWrap) and
    ((FColOff > 0) or (MaxVisibleWidth > ACols));
end;

procedure TEditorFile.SetWrap(AOn: Boolean);
begin
  if FWrap = AOn then
    Exit;
  FWrap := AOn;
  FColOff := 0;
  FWantCol := -1;
  FWantCaret := -1;
  FPagePinned := False;
  FTopSeg := 0;
  { 切态以光标行为页顶锚，避免页顶停在旧态不可见处。 }
  if FEditor <> nil then
    FTopRow := FEditor.CursorRow;
  ClampTopVisual(FWrapCols);
end;

procedure TEditorFile.SetScrollOff(AValue: Integer);
begin
  if AValue < 0 then
    AValue := 0;
  FScrollOff := AValue;
end;

procedure TEditorFile.SetHighlightMaxLines(AValue: Integer);
begin
  if AValue < 0 then
    AValue := 0;
  FHighlightMaxLines := AValue;
end;

function TEditorFile.ToggleWrap: Boolean;
begin
  SetWrap(not FWrap);
  Result := FWrap;
end;

function TEditorFile.LayoutViewport(ACols, ACapacity: Integer;
  var ARows: array of TEditorVisualRow): Integer;
var
  LRow, LSeg, LCount, LSegStart, LSegEnd: Integer;
  LP: PAnsiChar;
  LLen, LMaxW: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
begin
  Result := 0;
  if ACols < 1 then
    ACols := 1;
  FWrapCols := ACols;
  FVisRows := ACapacity;
  if (not FOpen) or (ACapacity <= 0) or
    (System.Length(ARows) < ACapacity) or (LineCount <= 0) then
    Exit;
  ClampTopVisual(ACols);
  LRow := FTopRow;
  LSeg := FTopSeg;
  while (Result < ACapacity) and (LRow <= LineCount - 1) do
  begin
    LineView(LRow, LP, LLen);
    if FWrap then
      LCount := WrapBreaksOf(LRow, ACols, LBreaks, LCols)
    else
      LCount := 1;
    while (LSeg < LCount) and (Result < ACapacity) do
    begin
      if FWrap then
        TuiWrapSegment(LBreaks, LCount, LLen, LSeg, LSegStart, LSegEnd)
      else
      begin
        LSegStart := 0;
        LSegEnd := LLen;
      end;
      ARows[Result].Row := LRow;
      ARows[Result].RowStart := LineStartByte(LRow);
      ARows[Result].ByteFrom := LSegStart;
      ARows[Result].ByteTo := LSegEnd;
      if FWrap and (LSeg < System.Length(LCols)) then
        ARows[Result].ColFrom := LCols[LSeg]
      else
        ARows[Result].ColFrom := 0;
      ARows[Result].MapCol := ARows[Result].ColFrom;
      ARows[Result].FirstSeg := LSeg = 0;
      ARows[Result].LastSeg := LSeg = LCount - 1;
      Inc(Result);
      Inc(LSeg);
    end;
    Inc(LRow);
    LSeg := 0;
  end;
  { wrap 关：横向偏移随内容缩短回钳（只在已滚动时付一次可见行扫描）。 }
  if (not FWrap) and (FColOff > 0) then
  begin
    LMaxW := MaxVisibleWidth;
    if FColOff > LMaxW - ACols then
    begin
      if LMaxW - ACols > 0 then
        FColOff := LMaxW - ACols
      else
        FColOff := 0;
    end;
  end;
end;

function TEditorFile.RowAtVisual(AVisual, ACols: Integer;
  out ARow, ASeg: Integer): Boolean;
var
  LCount: Integer;
begin
  Result := False;
  ARow := 0;
  ASeg := 0;
  if (not FOpen) or (AVisual < 0) or (LineCount <= 0) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  if not FWrap then
  begin
    if AVisual > LineCount - 1 then
      Exit;
    ARow := AVisual;
    Exit(True);
  end;
  ARow := 0;
  while ARow < LineCount do
  begin
    LCount := SegCountOfRow(ARow, ACols);
    if AVisual < LCount then
    begin
      ASeg := AVisual;
      Exit(True);
    end;
    Dec(AVisual, LCount);
    Inc(ARow);
  end;
end;

function TEditorFile.SegCountOf(ARow, ACols: Integer): Integer;
begin
  if (not FWrap) or (not FOpen) then
    Exit(1);
  if ACols < 1 then
    ACols := 1;
  Result := SegCountOfRow(ARow, ACols);
end;

function TEditorFile.SegmentOfByte(AByte, ACols: Integer;
  out ARow, ASeg: Integer): Boolean;
var
  LBreaks, LCols: TTuiWrapBreaks;
  LCount, LRel: Integer;
begin
  Result := False;
  ARow := 0;
  ASeg := 0;
  if (not FOpen) or (LineCount <= 0) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  ARow := RowOfByte(AByte);
  if not FWrap then
    Exit(True);
  LRel := AByte - LineStartByte(ARow);
  LCount := WrapBreaksOf(ARow, ACols, LBreaks, LCols);
  ASeg := TuiWrapSegOf(LBreaks, LCount, LRel);
  if ASeg < 0 then
    ASeg := 0;
  Result := True;
end;

function TEditorFile.VisualMove(ADelta: Integer; ASelecting: Boolean): Boolean;
var
  LCaret, LRow, LSeg, LTargetRow, LTargetSeg, LWant, LCount: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
  LP: PAnsiChar;
  LLen, LSegStart, LSegEnd, LSegW, LRel, LByte, LLineStart, LI: Integer;
  LAnchor: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) or (ADelta = 0) or (not FWrap) then
    Exit;
  LCaret := FEditor.CaretByte;
  if not SegmentOfByte(LCaret, FWrapCols, LRow, LSeg) then
    Exit;
  LWant := FWantCol;
  { 期望列只对「上次垂直移动落点」有效：光标经跳转/查找/直接 MoveTo 挪过
    则旧列作废，按当前屏幕列重锚（否则会带着上一次夹紧后的 0 列乱跳）。 }
  if (LWant < 0) or (FWantCaret <> LCaret) then
    LWant := CaretScreenCol(FWrapCols);
  LTargetRow := LRow;
  LTargetSeg := LSeg;
  if ADelta > 0 then
  begin
    for LI := 1 to ADelta do
      if not StepVisual(LTargetRow, LTargetSeg, FWrapCols) then
      begin
        FWantCol := LWant;
        FWantCaret := LCaret;
        Exit;
      end;
  end
  else
    for LI := 1 to -ADelta do
      if not StepVisualBack(LTargetRow, LTargetSeg, FWrapCols) then
      begin
        FWantCol := LWant;
        FWantCaret := LCaret;
        Exit;
      end;
  if (LTargetRow = LRow) and (LTargetSeg = LSeg) then
    Exit;
  LineView(LTargetRow, LP, LLen);
  LCount := WrapBreaksOf(LTargetRow, FWrapCols, LBreaks, LCols);
  TuiWrapSegment(LBreaks, LCount, LLen, LTargetSeg, LSegStart, LSegEnd);
  LSegW := RowDisplayColP(LP, LLen, LSegEnd) - RowDisplayColP(LP, LLen, LSegStart);
  if LWant > LSegW then
    LWant := LSegW;
  LRel := SegByteAtCol(LP + LSegStart, LSegEnd - LSegStart, LWant,
    LTargetSeg = LCount - 1);
  LLineStart := LineStartByte(LTargetRow);
  LByte := LLineStart + LSegStart + LRel;
  if ASelecting then
  begin
    LAnchor := SelAnchorByte;
    if not SelectToByte(LAnchor, LByte) then
      Exit;
  end
  else
  begin
    FEditor.MoveTo(LByte);
    FCloseArmed := False;
  end;
  FWantCol := LWant;
  FWantCaret := FEditor.CaretByte;
  Result := True;
end;

procedure TEditorFile.FollowCursorVisual(ACols, AVisibleRows, ACursorRow,
  ACaretByte: Integer);
var
  LRow, LSeg, LTopRow, LTopSeg, LTailRow, LTailSeg, LI: Integer;
  LMargin: Integer;
  LBelow: Boolean;
  LCol, LMax: Integer;
  LP: PAnsiChar;
  LLen: Integer;
begin
  if not FOpen then
    Exit;
  if ACols < 1 then
    ACols := 1;
  FWrapCols := ACols;
  FVisRows := AVisibleRows;
  if not FWrap then
  begin
    if not FPagePinned then
      FollowCursor(AVisibleRows, ACursorRow);
    { 水平跟随（wrap 关）：光标列出窗即平移到窗内；手动滚动态（PagePinned）
      不抢回偏移。列宽上界 = 可见行最大显示宽（滚到最长行末即止）。 }
    if (not FPagePinned) and (FEditor <> nil) and (LineCount > 0) then
    begin
      LRow := RowOfByte(ACaretByte);
      LineView(LRow, LP, LLen);
      LCol := RowDisplayColP(LP, LLen, ACaretByte - LineStartByte(LRow));
      if LCol < FColOff then
        FColOff := LCol
      else if LCol >= FColOff + ACols then
        FColOff := LCol - ACols + 1;
      LMax := MaxVisibleWidth;
      if FColOff > LMax - ACols then
      begin
        if LMax - ACols > 0 then
          FColOff := LMax - ACols
        else
          FColOff := 0;
      end;
      if FColOff < 0 then
        FColOff := 0;
    end;
    Exit;
  end;
  if (AVisibleRows <= 0) or (FEditor = nil) then
    Exit;
  ClampTopVisual(ACols);
  if FPagePinned then
    Exit;
  if not SegmentOfByte(ACaretByte, ACols, LRow, LSeg) then
    Exit;
  LMargin := ScrollMargin(AVisibleRows);
  LTopRow := FTopRow;
  LTopSeg := FTopSeg;
  LTailRow := LTopRow;
  LTailSeg := LTopSeg;
  for LI := 1 to AVisibleRows - 1 do
    if not StepVisual(LTailRow, LTailSeg, ACols) then
      Break;                             { 文末：窗口尾即末视觉行 }
  LBelow := (LRow > LTailRow) or ((LRow = LTailRow) and (LSeg > LTailSeg));
  if (LRow < LTopRow) or ((LRow = LTopRow) and (LSeg < LTopSeg)) then
  begin
    { 光标在窗上：页顶回退到光标前 LMargin 个视觉行（LMargin=0 即旧行为
      「页顶 = 光标」；成本 = 边距）。 }
    LTailRow := LRow;
    LTailSeg := LSeg;
    for LI := 1 to LMargin do
      if not StepVisualBack(LTailRow, LTailSeg, ACols) then
        Break;
    FTopRow := LTailRow;
    FTopSeg := LTailSeg;
  end
  else if LBelow then
  begin
    { 光标在窗下：页顶 = 光标前 (窗高-1-LMargin) 个视觉行（成本 = 窗高）。 }
    LTailRow := LRow;
    LTailSeg := LSeg;
    for LI := 1 to AVisibleRows - 1 - LMargin do
      if not StepVisualBack(LTailRow, LTailSeg, ACols) then
        Break;
    FTopRow := LTailRow;
    FTopSeg := LTailSeg;
  end;
end;

function TEditorFile.CaretByte: Integer;
begin
  if FEditor = nil then
    Result := 0
  else
    Result := FEditor.CaretByte;
end;

function TEditorFile.SelectionStart: Integer;
var
  LStart, LEnd: Integer;
begin
  if FEditor = nil then
    Exit(0);
  FEditor.SelectionSpan(LStart, LEnd);
  Result := LStart;
end;

function TEditorFile.SelectionEnd: Integer;
var
  LStart, LEnd: Integer;
begin
  if FEditor = nil then
    Exit(0);
  FEditor.SelectionSpan(LStart, LEnd);
  Result := LEnd;
end;

function TEditorFile.HasSelection: Boolean;
begin
  if FEditor = nil then
    Result := False
  else
    Result := FEditor.HasSelection;
end;

function TEditorFile.SelectedText: string;
begin
  if FEditor = nil then
    Result := ''
  else
    Result := FEditor.SelectedText;
end;

function TEditorFile.ByteAtPoint(AX, AY: Integer): Integer;
var
  LRow, LSeg, LCount, LLen, LSegStart, LSegEnd, LRel, LLineStart: Integer;
  LP: PAnsiChar;
  LBreaks, LCols: TTuiWrapBreaks;
begin
  Result := 0;
  if (not FOpen) or (LineCount <= 0) then
    Exit;
  if FWrap then
  begin
    { wrap 开：AY = 相对页顶的视觉行号（与 LayoutViewport 同源步进）。 }
    if FWrapCols < 1 then
      FWrapCols := 1;
    LRow := FTopRow;
    LSeg := FTopSeg;
    while AY > 0 do
    begin
      if not StepVisual(LRow, LSeg, FWrapCols) then
        Break;                           { 越界钳到末视觉行 }
      Dec(AY);
    end;
    LineView(LRow, LP, LLen);
    LCount := WrapBreaksOf(LRow, FWrapCols, LBreaks, LCols);
    if LSeg > LCount - 1 then
      LSeg := LCount - 1;
    if LSeg < 0 then
      LSeg := 0;
    TuiWrapSegment(LBreaks, LCount, LLen, LSeg, LSegStart, LSegEnd);
    LRel := SegByteAtCol(LP + LSegStart, LSegEnd - LSegStart, AX,
      LSeg = LCount - 1);
    Result := LineStartByte(LRow) + LSegStart + LRel;
    Exit;
  end;
  LRow := FTopRow + AY;
  if LRow < 0 then
    LRow := 0
  else if LRow > LineCount - 1 then
    LRow := LineCount - 1;
  if LRow < 0 then
    Exit(0);
  LLineStart := LineStartByte(LRow);
  if AX + FColOff <= 0 then
    Exit(LLineStart);
  LineView(LRow, LP, LLen);
  Result := LLineStart + BytePosForColP(LP, LLen, AX + FColOff);
end;

function TEditorFile.CaretAtPoint(AX, AY: Integer): Boolean;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  FPagePinned := False;
  FWantCol := -1;                        { 点击重锚：上下移动从落点列起算 }
  FWantCaret := -1;
  FEditor.MoveTo(ByteAtPoint(AX, AY));
  FCloseArmed := False;
  Result := True;
end;

function TEditorFile.SelectToByte(AAnchor, ATarget: Integer): Boolean;
var
  LLen, LRowA, LRowT, LRow, LGuard, LNow: Integer;
  LSelStart, LSelEnd, LWantStart, LWantEnd: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LLen := Integer(FEditor.ByteLen);
  if AAnchor < 0 then AAnchor := 0 else if AAnchor > LLen then AAnchor := LLen;
  if ATarget < 0 then ATarget := 0 else if ATarget > LLen then ATarget := LLen;
  FEditor.MoveTo(AAnchor);               { 清旧选区，锚 = AAnchor }
  LRowA := RowOfByte(AAnchor);
  LRowT := RowOfByte(ATarget);
  if LRowT > LRowA then
    for LRow := LRowA to LRowT - 1 do
      FEditor.HandleKey(ShiftKeyOf(kcDown))
  else if LRowT < LRowA then
    for LRow := LRowT to LRowA - 1 do
      FEditor.HandleKey(ShiftKeyOf(kcUp));
  { 目标行内列坐标：先 Shift+Home 归行首（锚保持），再逐字素右移。
    逐字素而非按列跳：列口径（tab = 4）与 core 内部列（tab = 0）不同源，
    按字节走才不会被 tab 拉偏。 }
  FEditor.HandleKey(ShiftKeyOf(kcHome));
  LGuard := 0;
  while FEditor.CaretByte < ATarget do
  begin
    LNow := FEditor.CaretByte;
    FEditor.HandleKey(ShiftKeyOf(kcRight));
    if FEditor.CaretByte = LNow then
      Break;                             { 行尾/文末防御：不前进即止 }
    Inc(LGuard);
    if LGuard > LLen + 1 then
      Break;                             { 兜底：任何异常步数都不挂死 }
  end;
  if AAnchor <= ATarget then
  begin
    LWantStart := AAnchor;
    LWantEnd := ATarget;
  end
  else
  begin
    LWantStart := ATarget;
    LWantEnd := AAnchor;
  end;
  FEditor.SelectionSpan(LSelStart, LSelEnd);
  if (LSelStart <> LWantStart) or (LSelEnd <> LWantEnd) then
  begin
    FEditor.MoveTo(ATarget);             { 失配：清选落目标，绝不半选 }
    Exit;
  end;
  Result := True;
end;

function TEditorFile.EditRange(AStart, AEnd: Integer; const ARepl: string;
  ACaret: Integer): Boolean;
var
  LSrc: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;     { E3-T6 只读：所有局部改写的总闸 }
    Exit;
  end;
  if (AStart < 0) or (AEnd < AStart) or (AEnd > Integer(FEditor.ByteLen)) then
    Exit;
  if (AStart = AEnd) and (ARepl = '') then
    Exit;                                { 空区间空替换：零内容变更 }
  if not SelectToByte(AStart, AEnd) then
    Exit;
  if ARepl = '' then
    FEditor.DeleteSelected
  else
    FEditor.PasteText(ARepl);            { 替换选区 = core 单撤销步 }
  if ACaret >= 0 then
    FEditor.MoveTo(ACaret);
  FCloseArmed := False;
  NoteEdited;                            { 升级面/前沿/变更标记单写点 }
  Result := True;
end;

function TEditorFile.DuplicateLine: Boolean;
var
  LRow, LStart, LBodyEnd, LCaret, LOff: Integer;
  LLine: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  LStart := LineStartByte(LRow);
  LBodyEnd := LineBodyEnd(LRow);
  LOff := LCaret - LStart;
  if LOff < 0 then LOff := 0;
  if LOff > LBodyEnd - LStart then LOff := LBodyEnd - LStart;
  LLine := FEditor.LineText(LRow);
  { 副本落在本行之下：插入「本行 + LF」到行首，原行整体后移一行 }
  Result := EditRange(LStart, LStart, LLine + #10,
    LStart + System.Length(LLine) + 1 + LOff);
end;

function TEditorFile.MoveLineUp: Boolean;
var
  LRow, LPrevStart, LCurStart, LCurEnd, LCaret, LOff: Integer;
  LCurText, LPrevText: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  if LRow <= 0 then
    Exit;                                { 首行上移：无操作 }
  LPrevStart := LineStartByte(LRow - 1);
  LCurStart := LineStartByte(LRow);
  LCurEnd := LineBodyEnd(LRow);
  LOff := LCaret - LCurStart;
  if LOff < 0 then LOff := 0;
  if LOff > LCurEnd - LCurStart then LOff := LCurEnd - LCurStart;
  LCurText := FEditor.LineText(LRow);
  LPrevText := FEditor.LineText(LRow - 1);
  { 跨度 = 上一行 + LF + 本行；替换 = 本行 + LF + 上一行（行尾 LF 留在原地） }
  Result := EditRange(LPrevStart, LCurEnd, LCurText + #10 + LPrevText,
    LPrevStart + LOff);
end;

function TEditorFile.MoveLineDown: Boolean;
var
  LRow, LCurStart, LCurEnd, LNextStart, LNextEnd, LCaret, LOff: Integer;
  LCurText, LNextText: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  if LRow >= LineCount - 1 then
    Exit;                                { 末行下移：无操作 }
  LCurStart := LineStartByte(LRow);
  LCurEnd := LineBodyEnd(LRow);
  LNextStart := LineStartByte(LRow + 1);
  LNextEnd := LineBodyEnd(LRow + 1);
  LOff := LCaret - LCurStart;
  if LOff < 0 then LOff := 0;
  if LOff > LCurEnd - LCurStart then LOff := LCurEnd - LCurStart;
  LCurText := FEditor.LineText(LRow);
  LNextText := FEditor.LineText(LRow + 1);
  { 跨度 = 本行 + LF + 下一行；替换 = 下一行 + LF + 本行 }
  Result := EditRange(LCurStart, LNextEnd, LNextText + #10 + LCurText,
    LCurStart + System.Length(LNextText) + 1 + LOff);
end;

function TEditorFile.DeleteLine: Boolean;
var
  LRow, LCount, LRangeStart, LRangeEnd, LNewCaret, LBodyEnd: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCount := LineCount;
  LRow := RowOfByte(FEditor.CaretByte);
  LBodyEnd := LineBodyEnd(LRow);
  if LRow + 1 < LCount then
  begin
    LRangeStart := LineStartByte(LRow);
    LRangeEnd := LineStartByte(LRow + 1);      { 含本行尾部 LF }
    LNewCaret := LRangeStart;
  end
  else if LRow > 0 then
  begin
    LRangeStart := LineBodyEnd(LRow - 1);      { 末行：删前一行 LF + 本行 }
    LRangeEnd := LBodyEnd;
    LNewCaret := LRangeStart;
  end
  else
  begin
    LRangeStart := 0;
    LRangeEnd := LBodyEnd;
    LNewCaret := 0;
  end;
  if LRangeEnd <= LRangeStart then
    Exit;                                { 唯一空行：无可删 }
  Result := EditRange(LRangeStart, LRangeEnd, '', LNewCaret);
end;

function TEditorFile.DeleteToLineEnd: Boolean;
var
  LRow, LBodyEnd, LCaret: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  LBodyEnd := LineBodyEnd(LRow);
  if LCaret < LBodyEnd then
    Result := EditRange(LCaret, LBodyEnd, '', LCaret)
  else if LRow + 1 < LineCount then
    Result := EditRange(LCaret, LCaret + 1, '', LCaret)   { 行尾：删 LF 接合 }
  else
    Result := False;                     { 文末行尾：无操作 }
end;

function TEditorFile.JoinWithNext: Boolean;
var
  LRow, LBodyEnd, LNextStart, LNextEnd, LP, LLen, LSpaceStart: Integer;
  LRepl, LNeedSpace, LProbe1, LProbe2: string;
  LPointer: PAnsiChar;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LRow := RowOfByte(FEditor.CaretByte);
  if LRow + 1 >= LineCount then
    Exit;
  LBodyEnd := LineBodyEnd(LRow);
  LNextStart := LineStartByte(LRow + 1);
  LNextEnd := LineBodyEnd(LRow + 1);
  LineView(LRow + 1, LPointer, LLen);
  LSpaceStart := LNextStart;
  LP := 0;
  while (LP < LLen) and ((LPointer[LP] = ' ') or (LPointer[LP] = #9)) do
  begin
    Inc(LP);
    Inc(LSpaceStart);
  end;
  LNeedSpace := '';
  if (LBodyEnd > LineStartByte(LRow)) and (LSpaceStart < LNextEnd) then
  begin
    LProbe1 := FEditor.TextSlice(LBodyEnd - 1, 1);
    LProbe2 := FEditor.TextSlice(LSpaceStart, 1);
    if (LProbe1 <> '') and (LProbe1[1] <> ' ') and (LProbe1[1] <> #9) and
      (LProbe2 <> '') and (LProbe2[1] <> ' ') and (LProbe2[1] <> #9) then
      LNeedSpace := ' ';
  end;
  Result := EditRange(LBodyEnd, LSpaceStart, LNeedSpace,
    LBodyEnd + System.Length(LNeedSpace));
end;

function TEditorFile.ToggleCaseSelection: Boolean;
var
  LStart, LEnd: Integer;
  LOld, LNew: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  FEditor.SelectionSpan(LStart, LEnd);
  if LEnd <= LStart then
    Exit;                                { 无选区：无操作 }
  LOld := FEditor.TextSlice(LStart, LEnd - LStart);
  LNew := EditorToggleCaseText(LOld);
  if LNew = LOld then
    Exit;                                { 无可切码点：零副作用 }
  if not EditRange(LStart, LEnd, LNew, LStart + System.Length(LNew)) then
    Exit;
  SelectToByte(LStart, LStart + System.Length(LNew));  { 保留可见选区 }
  Result := True;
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
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;     { 只读面保存 fail-closed（不静默） }
    Exit;
  end;
  FDoc := FileSaveBegin(FDoc, LStarted);
  if not LStarted then
    Exit;                                { 仅 fdsDirty 起存（saving/失败/clean 不重入） }
  APath := FPath;
  { 保存形状回写（E1.6）：buffer 恒 LF/无 BOM → 按打开记录编码；LF/无 BOM 面
    零改写，产出即落盘字节（调用方经窄口原字节直写，不再变换） }
  AText := FileShapeEncode(EditorContent, FShape);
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
  begin
    FNote := '';
    ChangedReset;                        { E3-T8：落盘成功 = 标记全清 }
  end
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
var
  LText: string;
  LShape: TFileShape;
begin
  if not FOpen then
    Exit;
  { T2.5：外编与打开共用文件形状单源——ANewText 是盘上原始字节，先采集
    形状（行尾/BOM/编码）再归一到 LF；保存按新形状回写。只写回 buffer 并
    置脏：落盘仍走 Ctrl+S（写入路径单源，E1.6）。ReplaceContent 单撤销步
    （一次 Undo 回写回前全文）；光标位归 0。 }
  LShape := FileShapeCapture(ANewText);
  FileShapeNormalize(ANewText, LText);
  FShape := LShape;
  FEditor.ReplaceContent(LText, 0);
  FCloseArmed := False;
  NoteEdited;
  { 只读面：外部写回 = 盘上内容更新视图，不是用户编辑 → 不置脏（保存本就
    禁用，脏标只会误导）。内容/行表/升级面仍走同一条跨度入口。 }
  if FReadOnly then
  begin
    FDoc := FileDocClean;
    ChangedReset;                        { E3-T8：盘上内容即基线，不标变更 }
  end;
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
  LText: string;
begin
  FFindHits := nil;
  FFindCur := -1;
  if FEditor = nil then
    Exit;
  { 查找是命令级路径：一次所有权快照喂匹配器（逐键打字不经过这里，除非
    查找栏开着且正在编辑；T2.6 再换增量索引）。 }
  LText := FEditor.Content;
  FFindHits := EditorFindAllEx(LText, FFindQuery, FFindFlags, FFindTruncated);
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
  LNew, LContent: string;
  LLen, LWithLen, LNewCaret: Integer;
begin
  Result := False;
  if (FEditor = nil) or (not FFindOn) or (FFindCur < 0) or
    (FFindCur >= System.Length(FFindHits)) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  LHit := FFindHits[FFindCur];
  LContent := FEditor.Content;
  LLen := System.Length(LContent);
  { 防御：命中区间越界（外部写回/陈旧缓存）→ 按现文重算并放弃本次替换。 }
  if (LHit.Start < 0) or (LHit.Len <= 0) or (LHit.Start + LHit.Len > LLen) then
  begin
    FindRefresh(FEditor.CaretByte);
    Exit;
  end;
  LWithLen := System.Length(AWithText);
  System.SetLength(LNew, LLen - LHit.Len + LWithLen);
  if LHit.Start > 0 then
    System.Move(LContent[1], LNew[1], LHit.Start);
  if LWithLen > 0 then
    System.Move(AWithText[1], LNew[LHit.Start + 1], LWithLen);
  if LHit.Start + LHit.Len < LLen then
    System.Move(LContent[LHit.Start + LHit.Len + 1],
      LNew[LHit.Start + LWithLen + 1], LLen - LHit.Start - LHit.Len);
  LNewCaret := LHit.Start + LWithLen;
  { 单撤销步：整文替换漏斗（core 一次快照）；命中集由 NoteEdited ⑤ 按新文重算。 }
  FEditor.ReplaceContent(LNew, LNewCaret);
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorFile.ReplaceAllOccurrences(const AWithText: string;
  out ATruncated: Boolean): Integer;
var
  LNew, LContent: string;
begin
  Result := 0;
  ATruncated := FFindTruncated;
  if ATruncated then
    Exit;
  if (FEditor = nil) or (not FFindOn) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  { 命中集是当前 buffer 的命中（查找态不变量：FindBegin/NoteEdited 同步刷新）→
    直接按命中成文，不再重跑匹配器（W4 性能：批量替换 = 一次成文 +
    一次 ReplaceContent = 单撤销步，无逐命中重算）。 }
  if System.Length(FFindHits) = 0 then
    Exit;
  Result := System.Length(FFindHits);
  LContent := FEditor.Content;
  LNew := EditorReplaceHits(LContent, AWithText, FFindHits);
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
  LCount := FEditor.LineCount;
  if LCount <= 0 then
    Exit;
  if ALine < 1 then
    ALine := 1
  else if ALine > LCount then
    ALine := LCount;
  FEditor.MoveTo(Integer(FEditor.LineStart(ALine - 1)));
  Result := True;
end;

procedure TEditorFile.FindClose;
begin
  FFindOn := False;
  FFindQuery := '';
  FFindFlags := [];
  FFindHits := nil;
  FFindCur := -1;
  FFindTruncated := False;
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
  Result := FFindTruncated;
end;

end.
