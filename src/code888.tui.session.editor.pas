{ E2-T1 — 右栏编辑页整块（组合面，CONTRACT §E1.5 装配表）。

  归属：编辑页全场——文件态机（`code888.tui.editor.filestate.TEditorFile`：
  buffer + 脏态机 + 升级面三件套）+ 页装配三件（页顶跟随 / 键路映射 / 渲染）。
  持有什么：FEd（态机 owner）、FTheme（借用）、FRect（最近一帧落账 rect）、
  FRowService（单源行渲染服务，E3-T3 W2a；列映射/token 池/行缓存均在服务内）。
  不持有什么：桥与窄口（打开文本由 loop 经窄口读回后注入；保存/外部编辑只出
  effect，写入路径单源 = loop → IRunPort，见 CONTRACT §31 / §E1.5）、reducer
  状态（编辑页不进 TTuiState）、高亮泵（loop OnTick 直取 FEd，本单元不推进）。

  纯度：零 I/O、零线程、零 fs——对外只有「文本注入」与「effect 出参」两条边。

  复用说明：头行文案 = `editor.filestate.EditorHeaderText`；行 token 供词 =
  `render.EditorTokensInto`（升级面唯一消费点，§E1.4），经 `RowTokensInto`
  送单源行服务；行绘制 = `rowrender.TRowRenderService`（token 池 + 行缓存 +
  列映射窗口 + 回读判据；本单元不写第二套绘制器 / token 获取 / 行缓存）；
  行体 = `filestate.LineView` 零拷贝视图（每帧零字符串分配）；行文截断 =
  `session.view.geom.ClipToWidth`（显示宽口径：CJK 双列不被字节截断撕开）；光标块反色 =
  `rowrender.TuiRowInvertStyle`。

  R27 补：选区渲染 = 行窗 ∩ 选区字节跨度过 `selection.RowDisplayColP` 投影为
  SelRuns（宽度步进与行服务 tab 展开同源，tab = CODE888_TUI_TAB_WIDTH 列）；
  光标块按离屏字节（core `CaretByte`）定位、整字素显示宽反色；终端粘贴入口
  `PasteText`（会话路由的编辑页端，文件域帽拒绝不截断）。
}
unit code888.tui.session.editor;

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.tui.event,
  nextpas.core.text.grapheme,
  nextpas.core.text.utf8,
  code888.version,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.rowrender,
  code888.tui.session.view.geom,
  code888.tui.editor.doc,
  code888.tui.editor.find,
  code888.tui.editor.filestate;

type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionTheme = code888.tui.theme.TTuiTheme;

const
  { 打开拒绝行文（verdict 四态 + 窄口缺席；§E1.6「失败不静默」）。
    文案进状态行（会话 SetCopyHint），不是编辑页脚——拒绝时无页面可挂脚。 }
  kEditorOverCapNote = '打开失败：超过大小上限';
  kEditorBinaryNote = '打开失败：二进制内容（含 NUL）';
  kEditorBadEncNote = '打开失败：非 UTF-8 编码';
  kEditorIoNote = '打开失败：读取未完成';
  kEditorNoWorkPortNote = '打开失败：无工作区窄口';
  { 页内行文（编辑页脚；保存失败 / 外部编辑保留原稿都不静默，§E1.6） }
  kEditorKeptNote = '外部编辑未采纳 · 原稿保留';
  kEditorNormalizedNote = '行尾已归一为 LF · 保存按原行尾写回';
  kEditorSaveNoPortNote = '保存未执行：无运行时窄口';
  { R25 异步保存：完成交付时端口未给 note 的保底行文（失败不静默） }
  kEditorSaveFailNote = '保存失败';
  kEditorEditNoPortNote = '外部编辑未执行：无运行时窄口';
  { 页脚静态键提示：右栏净宽上限 44 列（CODE888_LAYOUT_SIDE_MAX_W），
    文案按显示宽 ≤44 编排（Tab/Shift+Tab 缩进 · 保存 · 关闭三件必显）。 }
  kEditorIdleHint = 'Tab/Shift+Tab 缩进 · Ctrl+S 保存 · Esc 关闭';
  { E3-T7 撤销可用性反馈（`UndoBytes` 非零即亮）：42 列 ≤44，保存/关闭两件
    仍在；与上方同一键表，只增「可撤销」这一状态位。 }
  kEditorUndoHint = 'Tab 缩进 · ↶ 撤销 · Ctrl+S 保存 · Esc 关闭';
  { E3-T7 外部变更（tick 指纹命中）：页头尾注 + F5 一键重载；脏面拒重载的
    页脚行文（保存前重载会丢改动，不静默）。 }
  kEditorExternalNote = '外部已变更 F5 重载';
  kEditorDirtyReloadNote = '有未保存改动：先保存（Ctrl+S）';
  { E3-T6 只读降级页脚空闲提示（26 列 ≤44）：浏览/查找/关闭三件必显。 }
  kEditorReadOnlyHint = '只读面 · Ctrl+F 查找 · Esc 关闭';

  { E3-T5 滚轮步长（行/格）：每次滚轮事件页顶 ±3 行（VS Code 默认同量级）。 }
  kEditorWheelRows = 3;

  { E3-T2 栏内行文（页脚栏优先于静态提示；失败不静默） }
  kEditorBarNoHit = '无命中';
  kEditorBarBadLine = '行号无效';

{ 裁决 → 行文（纯函数，门测直测面）：verdict 非 ok 按四态取文案，
  桥 note 非空即附「 · 」，ok 返回空串（调用方不写状态行）。 }
function EditorVerdictNote(AVerdict: TEditorOpenVerdict;
  const ANote: string): string;

{ R27 粘贴超帽行文（页脚）：帽值单源 CODE888_TUI_FILE_MAX_BYTES（显示 MiB）。
  与 composer 帽同锚「reject, don't truncate」（codex clipboard_copy.rs）。 }
function EditorPasteOverCapNote: string;

{ 页脚静态键提示（E3-T1：键面与提示同源面）。显示宽经 `ClipToWidth` 截断，
  全量文案按右栏净宽上限（CODE888_LAYOUT_SIDE_MAX_W）编排；门测与
  `scripts/check-duplication.sh` 规则 23 共同钉住「提示覆盖键表」。 }
function EditorIdleHint: string;

{ gutter 宽（显示列）单源（E3-T2 起）：行号位数 + 1（末列分隔空格），下限 3；
  正文至少留 8 列，否则整栏让位正文（0）。渲染与鼠标列寻址（E3-T5）同用
  本函数——列坐标换算与绘制口径不得分叉。 }
function EditorGutterWidth(AWidth, ALineCount: Integer): Integer;

type
  { 系统复制出口（E3-T5 剪贴板单源）：会话注入（@CopyToClipboard → core
    TClipboard + hint 单源），编辑页只发不落。nil = 不发射（门测裸面）。 }
  TEditorCopyFn = procedure(const AText: string) of object;

  { E3-T2 页脚查找/替换/跳转栏（一栏三型；栏开时键路全在本页消化）：
    ebkFind = Ctrl+F（单查询字段）；ebkReplace = Ctrl+H（查询/替换两字段，
    Tab 切换）；ebkGoto = Ctrl+G（行号单字段，Enter 跳转）。 }
  TEditorBarKind = (ebkNone, ebkFind, ebkReplace, ebkGoto);

  { 编辑页控制器（会话持有；Free 释放 FEd） }
  TEditorPageCtl = class
  private
    FTheme: TSessionTheme;
    FEd: TEditorFile;
    FRect: TRect;
    { 右栏整块铺底判据（E3-T6 起缓存回读依赖行格跨帧保留）：整块只在面板
      换手/开面/尺寸变化时铺一次；稳态帧只铺头行、脚行与视口末行以下。
      整块铺底每帧执行会把行服务探针格清零 → 稳态行缓存恒 miss。 }
    FLastRect: TRect;
    FBlockDirty: Boolean;
    FRowService: TRowRenderService;         { 单源行渲染服务（本页一实例） }
    FSelRuns: array of TTuiSelRun;          { R27 选区投影复用池（行间只扩不缩） }
    FViewRows: array of TEditorVisualRow;   { E3-T6 视觉行映射复用池（帧内单源） }
    FTabFill: AnsiString;                   { tab 光标块填充（宽 = version 单源） }
    FFrameHasSel: Boolean;                  { 帧内选区状态（Render 一次取） }
    FFrameSelStart, FFrameSelEnd: Integer;
    { 分词上下文：RenderLine 前逐行设置，provider 同步取用（行服务接口
      不含行号——升级面按行号取词，故由调用方在调用边界提供）。 }
    FTokLine, FTokFrontier: Integer;
    { 头行/脚行零分配备忘（键 = 全部文案输入；稳态命中零字符串分配）。 }
    FHeadCache, FHeadPath: string;
    FHeadCursorRow, FHeadLineCount, FHeadWidth: Integer;
    FHeadDirty: TFileDirtyFlag;
    FHeadExt: Boolean;                     { 上帧页头是否带外部变更尾注 }
    FHeadReadOnly: Boolean;                { 上帧页头是否带只读尾注（E3-T6） }
    FHeadWrap: Boolean;                    { 上帧页头输入：wrap 态 }
    FHeadScroll: Boolean;                  { 上帧页头输入：列区间在场 }
    FHeadColOff: Integer;                  { 上帧页头输入：水平偏移 }
    { E3-T7 文件生命周期反馈：外部变更提示（页头）+ 保存成功行文（页脚，
      绑内容世代——下一次编辑自然失效）。 }
    FExternalChanged: Boolean;
    FSaveHint: string;
    FSaveHintTok: Int64;
    FFootCache, FFootNote: string;
    FFootWidth: Integer;
    { E3-T2 页脚栏：栏型 + 字段焦点 + 三字段文本 + 行文（note 优先显示）。
      FBarWidth = 最近一帧净宽（BarText 按宽裁剪查/替换段、保留计数）。 }
    FBarKind: TEditorBarKind;
    FBarField: Integer;                    { 0 = 查询/行号；1 = 替换文 }
    FBarQuery, FBarReplace, FBarGoto: string;
    FBarNote: string;
    FBarWhole: Boolean;                    { 整词（Alt+W 切） }
    FBarWidth: Integer;
    { E3-T2 帧内查找装饰：命中集借用视图（帧内重算/编辑会换数组，故每帧取）
      + 行缓存失效签名（命中集/当前命中变化 → 全行缓存失效，否则缓存命中
      不回写缓冲会残留旧 tint）。 }
    FFrameFind: Boolean;
    FFrameHits: PEditorFindHit;
    FFrameHitCount, FFrameHitCur: Integer;
    FFindSigHits, FFindSigCur, FFindSigFirst, FFindSigLast: Integer;
    { E3-T5 鼠标面：gutter 宽（最近一帧渲染口径，列寻址减它）+ 拖拽锚
      （按下时 caret 字节）+ 拖拽中标志；复制出口由会话注入。 }
    FGutW, FDragAnchor: Integer;
    FDragging: Boolean;
    FCopy: TEditorCopyFn;
    { 单行绘制：行服务 RenderLine（底色铺满 + token 分色 + 选区反色）+
      gutter + 命中装饰 + 光标块。R27：AStartByte = 行体绝对起始字节
      （选区投影坐标）；AIsCursorRow 时 ACursorByte = 光标离屏局部字节
      （经 RowDisplayColP 定位，非 core 列）。AGutW = 行号栏宽（0 = 无栏）。 }
    procedure PaintLine(ABuf: TBuffer; ARow, AX, AWidth, AGutW, ALine,
      AStartByte, ACursorByte, AColOff: Integer;
      const AView: TEditorVisualRow; AIsCursorRow: Boolean);
    { gutter：底色铺满（当前行强调贯穿）+ 右对齐行号（暗色；当前行主色）。
      无分配十进制（栈缓冲）。 }
    procedure PaintGutter(ABuf: TBuffer; ARow, AX, AGutW, ALine: Integer;
      const ABase: TStyle; AIsCursorRow: Boolean);
    { 命中装饰叠加（行渲染后、光标前）：半开字节区间 → 显示列，裁到正文宽；
      当前命中反色、其余底色轻 tint（partial style 保 token 前景）。 }
    procedure PaintHits(ABuf: TBuffer; ARow, ABodyX, ABodyW, AStartByte,
      AByteFrom, AByteTo, AColOff, ALen: Integer; LP: PAnsiChar);
    { 查找栏键路（栏开时全吞）：字段编辑 / Tab 切字段 / Enter 提交 /
      Ctrl+Enter 全部替换 / Alt+W 整词 / Esc 关栏并清查找态。 }
    function BarKey(const AEv: TKeyEvent): Boolean;
    { 栏快捷键（栏关时）：Ctrl+F / Ctrl+H / Ctrl+G。 }
    function BarShortcut(const AEv: TKeyEvent): Boolean;
    procedure BarOpen(AKind: TEditorBarKind);
    procedure BarClose(AClearFind: Boolean);
    procedure BarCommit;
    procedure BarReplaceAll;
    { 栏字段变动：AResearch 才重算命中（替换文编辑不重扫全文）。 }
    procedure BarChanged(AResearch: Boolean);
    { 行服务 token 供词：升级面前沿内真分词 / 前沿外首屏行级（render 单源）。 }
    procedure RowTokensInto(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
      AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer;
      out ANeeded: Integer);
  public
    constructor Create(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 打开：verdict 门 + 归一 + 建面（超帽/二进制/坏编码/IO 四拒不建面，
      AFailNote 出拒绝行文）。成功返回 True（AFailNote 为空）。
      文本由 loop 经窄口读回注入——本单元不读盘（§31）。 }
    function Open(const APath, AText: string; AStatus: TuiFileReadStatus;
      AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string;
      out AFailNote: string): Boolean;
    procedure Close;
    function Active: Boolean;
    function HighlightActive: Boolean;
    function Ed: TEditorFile;
    { E3-T7 外部变更提示（loop 指纹泵命中时置位）：页头尾注 `外部已变更
      F5 重载`；成功开面/保存完成即清（本页只持状态，检测在 loop）。 }
    procedure NoteExternalChange(AChanged: Boolean);
    function ExternalChanged: Boolean;
    { E3-T7 撤销可用性（core `UndoBytes` 透传；页脚变体的判据面）。 }
    function UndoBytes: Int64;
    { E3-T5 剪贴板单源：会话注入唯一系统复制出口（nil = 只走 core 内建）。 }
    procedure SetCopyHook(AHook: TEditorCopyFn);
    { E3-T5 鼠标面（编辑页在场时右栏整块归本页）：左键按下落 caret 并记
      拖拽锚、左键拖动 = 锚→点选区、滚轮 = 页滚 kEditorWheelRows 行；
      头/脚行只吞不落点。带外返回 False（调用方照旧）。 }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer): Boolean;

    { E3-T2 栏状态读口（门测 + 会话探针）：栏型 / 字段焦点 / 当前栏文
      （含命中计数；行文优先；未渲染过时按不裁剪构造）。 }
    function BarKind: TEditorBarKind;
    function BarField: Integer;
    function BarText: string;

    { 键路（§E1.5 键路表）：编辑页在场一律吞键（含 Alt+PgUp/Dn 切页）；
      AHandled=False 只在编辑页不在场时回（调用方照走后续键路）。 }
    function KeyOp(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;

    { 保存生命周期（loop 经会话出口透传） }
    function SaveBegin(out APath, AText: string): Boolean;

    { R27 终端粘贴的编辑页端（evPaste 路由；会话只在 Active 时转来）：
      文件域帽内插入 caret 处（替换选区 = 单撤销步）；超帽拒绝并落页脚行文，
      上一次的拒绝行文在成功粘贴时清掉（不碰别类行文）。 }
    procedure PasteText(const AText: string);
    procedure SaveFinished(AOk: Boolean; const ANote: string);
    { 行服务读口（E3-T3 探针判据③）：累计命中/重写计数差值即单帧读数。 }
    procedure RowStats(out AHits, AMisses: Int64);
    procedure ExternalSeed(out APath, AText: string);
    { 外部编辑回灌：桥只回机械探测位，裁决单源 = editor.doc.ExternalEditDecide；
      eeoApplied 才写回 buffer 并置脏（落盘仍走 Ctrl+S）。返回是否求重渲。 }
    function ExternalResult(AOk: Boolean; const ANewText: string;
      AExitCode: Integer; AStale, ANewOverCap, ANewBad: Boolean;
      const ANote: string): Boolean;

    { 渲染面：编辑页在场即占右栏整块（头行 + 视口行 + 页脚）。 }
    procedure Render(ABuf: TBuffer; const ALayout: TSessionLayout);
    function Rect: TRect;
  end;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.selection,
  code888.tui.render;

procedure TEditorPageCtl.RowTokensInto(AP: PAnsiChar; ALen: Integer;
  ALang: TLangId; AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer;
  out ANeeded: Integer);
begin
  { AGen = 行服务 token 世代（内容键已含行体/语言）；升级面取词按行号 +
    前沿判据，上下文由 PaintLine 在调用边界设置。 }
  EditorTokensInto(FEd.Highlight, FTokLine, FTokFrontier, AP, ALen, ALang,
    AOut, ACap, ANeeded);
end;

function EditorVerdictNote(AVerdict: TEditorOpenVerdict;
  const ANote: string): string;
var
  LBase: string;
begin
  case AVerdict of
    eovOverCap: LBase := kEditorOverCapNote;
    eovBinary: LBase := kEditorBinaryNote;
    eovBadEncoding: LBase := kEditorBadEncNote;
    eovIoError: LBase := kEditorIoNote;
  else
    Exit('');                            { eovOk / eovReadOnlyOverCap：非拒绝 }
  end;
  if ANote = '' then
    Result := LBase
  else
    Result := LBase + ' · ' + ANote;
end;

function EditorPasteOverCapNote: string;
begin
  Result := '粘贴超上限（' +
    IntToStr(CODE888_TUI_FILE_MAX_BYTES div (1024 * 1024)) + 'M），已取消';
end;

function EditorIdleHint: string;
begin
  Result := kEditorIdleHint;
end;

{ TEditorPageCtl }

constructor TEditorPageCtl.Create(const ATheme: TSessionTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FEd := TEditorFile.Create;
  FRect := TRect.Make(0, 0, 0, 0);
  FLastRect := TRect.Make(0, 0, 0, 0);
  FBlockDirty := True;
  FRowService := TRowRenderService.Create(@RowTokensInto);
  FSelRuns := nil;
  FViewRows := nil;
  FFrameHasSel := False;
  FFrameSelStart := 0;
  FFrameSelEnd := 0;
  FTokLine := -1;
  FTokFrontier := -1;
  FHeadCache := '';
  FHeadPath := '';
  FHeadCursorRow := -1;
  FHeadLineCount := -1;
  FHeadWidth := -1;
  FHeadExt := False;
  FHeadReadOnly := False;
  FHeadWrap := False;
  FHeadScroll := False;
  FHeadColOff := 0;
  FExternalChanged := False;
  FSaveHint := '';
  FSaveHintTok := -1;
  FHeadDirty := fdsClean;
  FFootCache := '';
  FFootNote := '';
  FFootWidth := -1;
  FBarKind := ebkNone;
  FBarField := 0;
  FBarQuery := '';
  FBarReplace := '';
  FBarGoto := '';
  FBarNote := '';
  FBarWhole := False;
  FBarWidth := 0;
  FFrameFind := False;
  FFrameHits := nil;
  FFrameHitCount := 0;
  FFrameHitCur := -1;
  FFindSigHits := 0;
  FFindSigCur := -1;
  FFindSigFirst := 0;
  FFindSigLast := 0;
  FGutW := 0;
  FDragAnchor := 0;
  FDragging := False;
  FCopy := nil;
  { 光标 tab 块填充：空格串，宽 = CODE888_TUI_TAB_WIDTH（显示宽单源）。 }
  if CODE888_TUI_TAB_WIDTH > 0 then
  begin
    System.SetLength(FTabFill, CODE888_TUI_TAB_WIDTH);
    FillChar(FTabFill[1], CODE888_TUI_TAB_WIDTH, Ord(' '));
  end;
end;

destructor TEditorPageCtl.Destroy;
begin
  FRowService.Free;
  FEd.Free;
  inherited Destroy;
end;

function TEditorPageCtl.Open(const APath, AText: string; AStatus: TuiFileReadStatus;
  AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string;
  out AFailNote: string): Boolean;
var
  LVerdict: TEditorOpenVerdict;
  LText: string;
  LNormalized: Boolean;
  LLang: TLangId;
  LBomProbe: string;
  LEol: TFileEol;
  LHasBom: Boolean;
begin
  AFailNote := '';
  Result := False;
  if APath = '' then
  begin
    AFailNote := kEditorIoNote;
    Exit;
  end;
  LVerdict := EditorOpenVerdictOf(AStatus, AByteLen,
    CODE888_TUI_FILE_MAX_BYTES, AHasNul, AValidUtf8);
  if (LVerdict <> eovOk) and (LVerdict <> eovReadOnlyOverCap) then
  begin
    AFailNote := EditorVerdictNote(LVerdict, ANote);
    Exit;
  end;
  { 保存形状采集（§E1.6）：首个现存行尾 + UTF-8 BOM 在场——必须在归一**前**
    从原始文本取（归一后信息不可逆）；BOM 剥后的文本由 EditorTextNormalize
    单源再剥（此处只取在场事实） }
  LEol := FileEolOf(AText);
  LHasBom := FileStripBom(AText, LBomProbe);
  { BOM 剥离 + CRLF/CR → LF（内存编辑模型恒 LF；保存按记录回写，§E1.6） }
  LNormalized := EditorTextNormalize(AText, LText);
  { 语言：复用 syntax 的扩展名单源（AToolName='read' = 按文件名判据支，
    不另写第二套扩展名表）。lgNone 即留首屏行级。 }
  LLang := code888.tui.syntax.DetectLanguageByTool('read', APath);
  { caps（字节/行数）与语言现货由态机内部一次裁清——旧面在这里多切一遍全文
    只为算行数（W2a 去掉重复全文扫描） }
  Result := FEd.Open(APath, LText, LLang, LEol, LHasBom,
    LVerdict = eovReadOnlyOverCap);
  if not Result then
  begin
    AFailNote := kEditorIoNote;
    Exit;
  end;
  FExternalChanged := False;             { 新面即新基线：旧提示不跨面残留 }
  FSaveHint := '';
  FBlockDirty := True;                   { 新面首帧整块铺底（顶替旧面板内容） }
  if LNormalized then
    FEd.SetNote(kEditorNormalizedNote);
end;

procedure TEditorPageCtl.Close;
begin
  FEd.Close;
  FExternalChanged := False;
  FSaveHint := '';
  FBarKind := ebkNone;
  FBarField := 0;
  FBarNote := '';
  FRect := TRect.Make(0, 0, 0, 0);
  FBlockDirty := True;                   { 关面后右栏可能换手：下次开面重铺 }
  FDragging := False;
  FDragAnchor := 0;
  FGutW := 0;
end;

function TEditorPageCtl.Active: Boolean;
begin
  Result := FEd.IsOpen;
end;

function TEditorPageCtl.HighlightActive: Boolean;
begin
  Result := FEd.IsOpen and FEd.HighlightActive;
end;

function TEditorPageCtl.Ed: TEditorFile;
begin
  Result := FEd;
end;

procedure TEditorPageCtl.NoteExternalChange(AChanged: Boolean);
begin
  FExternalChanged := AChanged;
end;

function TEditorPageCtl.ExternalChanged: Boolean;
begin
  Result := FExternalChanged;
end;

function TEditorPageCtl.UndoBytes: Int64;
begin
  Result := FEd.UndoBytes;
end;

procedure TEditorPageCtl.SetCopyHook(AHook: TEditorCopyFn);
begin
  FCopy := AHook;
end;

function TEditorPageCtl.ApplyMouse(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer): Boolean;
var
  LRows, LX, LY: Integer;
begin
  Result := False;
  if (not FEd.IsOpen) or (FRect.Width = 0) or (FRect.Height = 0) then
    Exit;
  if (AX < Integer(FRect.X)) or
    (AX >= Integer(FRect.X) + Integer(FRect.Width)) or
    (AY < Integer(FRect.Y)) or
    (AY >= Integer(FRect.Y) + Integer(FRect.Height)) then
    Exit;
  Result := True;                        { 编辑页占右栏整块：带内一律归本页 }
  LRows := Integer(FRect.Height) - 2;    { 头 1 + 脚 1 }
  if LRows < 1 then
    LRows := 1;
  case AKind of
    mkScrollUp:
      FEd.ScrollPage(-kEditorWheelRows, LRows);
    mkScrollDown:
      FEd.ScrollPage(kEditorWheelRows, LRows);
    mkDown:
      if AButton = mbLeft then
      begin
        LY := AY - (Integer(FRect.Y) + 1);
        if (LY >= 0) and (LY < LRows) then
        begin
          LX := AX - (Integer(FRect.X) + FGutW);
          if FEd.CaretAtPoint(LX, LY) then
          begin
            FDragAnchor := FEd.CaretByte;
            FDragging := True;
          end;
        end;
      end;
    mkDrag:
      if FDragging and (AButton = mbLeft) then
      begin
        LY := AY - (Integer(FRect.Y) + 1);
        LX := AX - (Integer(FRect.X) + FGutW);
        FEd.SelectToByte(FDragAnchor, FEd.ByteAtPoint(LX, LY));
      end;
    mkUp:
      FDragging := False;
    mkMoved:
      begin end;
  end;
end;

function TEditorPageCtl.KeyOp(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LOp: TEditorKeyOp;
begin
  Result := 0;
  AHandled := False;
  if not FEd.IsOpen then
    Exit;                                { 无编辑面：会话自决，不吞键 }
  AHandled := True;                      { 编辑页在场：一律吞键（§E1.5 末行） }
  if BarKey(AEv) then
    Exit;                                { 栏开：键全在栏内消化 }
  if BarShortcut(AEv) then
    Exit;
  { E3-T7 外部变更一键重载（F5）：干净面重走打开入口（窄口读盘 → verdict 门
    → 建面，读仍是 loop 的只读面，本单元不碰盘）；脏面拒绝并落页脚行文
    （保存前重载会丢改动，不静默）。}
  if (AEv.Code = kcF) and (AEv.F = 5) then
  begin
    if FEd.DirtyFlag <> fdsClean then
    begin
      FEd.SetNote(kEditorDirtyReloadNote);
      Exit;
    end;
    if System.Length(AEffects) > 0 then
    begin
      AEffects[0].Kind := efFileOpen;
      AEffects[0].Payload := FEd.PathText;
      Result := 1;
    end;
    Exit;
  end;
  { E3-T5 剪贴板单源：Ctrl+C/X 有选区 → 先经本页唯一系统复制出口（会话
    注入）发射；随后照旧委派 core（其内建剪贴板同步，X 的裁剪单撤销步不
    旁路）。无选区不拦——core 吞键语义不变。 }
  if (FCopy <> nil) and FEd.HasSelection and (AEv.Code = kcChar) and
    (kmCtrl in AEv.Modifiers) and (not (kmAlt in AEv.Modifiers)) then
    if (AEv.Ch = Ord('c')) or (AEv.Ch = Ord('C')) or
      (AEv.Ch = Ord('x')) or (AEv.Ch = Ord('X')) then
      FCopy(FEd.SelectedText);
  { 查找态（E3-T2）：F3/Shift+F3 与 Ctrl+N/Ctrl+P 循环命中（环绕）；
    Esc 首按只清查找装饰，再按才进 core 的关页/丢弃臂。 }
  if (AEv.Code = kcF) and (AEv.F = 3) then
  begin
    if not FEd.FindActive then
      BarOpen(ebkFind)
    else if kmShift in AEv.Modifiers then
      FEd.FindStep(-1)
    else
      FEd.FindStep(1);
    Exit;
  end;
  if FEd.FindActive then
  begin
    if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) then
    begin
      if (AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')) then
      begin
        FEd.FindStep(1);
        Exit;
      end;
      if (AEv.Ch = Ord('p')) or (AEv.Ch = Ord('P')) then
      begin
        FEd.FindStep(-1);
        Exit;
      end;
    end;
    if AEv.Code = kcEsc then
    begin
      FEd.FindClose;
      Exit;
    end;
  end;
  LOp := FEd.KeyOp(AEv);
  case LOp of
    ekoNeedSave:
      if System.Length(AEffects) > 0 then
      begin
        AEffects[0].Kind := efFileSave;
        AEffects[0].Payload := '';
        Result := 1;
      end;
    ekoNeedExternal:
      if System.Length(AEffects) > 0 then
      begin
        AEffects[0].Kind := efFileExternalEdit;
        AEffects[0].Payload := '';
        Result := 1;
      end;
    ekoClose:
      Close;                             { 干净 ∨ 已 arm：回树页 }
  else
    begin end;                           { ekoConsumed：零 effect（键已落 buffer） }
  end;
end;

function TEditorPageCtl.BarKind: TEditorBarKind;
begin
  Result := FBarKind;
end;

function TEditorPageCtl.BarField: Integer;
begin
  Result := FBarField;
end;

function TEditorPageCtl.BarText: string;
var
  LS: TEditorFindBarState;
begin
  if FBarNote <> '' then
    Exit(FBarNote);
  if FBarKind = ebkGoto then
    Exit('▸:' + FBarGoto);
  if FBarKind = ebkNone then
    Exit('');
  LS := Default(TEditorFindBarState);
  LS.Query := FBarQuery;
  LS.Replace := FBarReplace;
  LS.Hits := FEd.FindHitCount;
  LS.Cur := FEd.FindCursor;
  LS.Field := FBarField;
  LS.ReplaceMode := FBarKind = ebkReplace;
  LS.WholeWord := FBarWhole;
  LS.Truncated := FEd.FindHitTruncated;
  LS.Width := FBarWidth;
  Result := EditorFindBarText(LS);
end;

function TEditorPageCtl.BarShortcut(const AEv: TKeyEvent): Boolean;
begin
  Result := False;
  if (not (kmCtrl in AEv.Modifiers)) or (AEv.Code <> kcChar) then
    Exit;
  case AEv.Ch of
    Ord('f'), Ord('F'):
      begin
        BarOpen(ebkFind);
        Result := True;
      end;
    Ord('h'), Ord('H'):
      begin
        BarOpen(ebkReplace);
        Result := True;
      end;
    Ord('g'), Ord('G'):
      begin
        BarOpen(ebkGoto);
        Result := True;
      end;
  else
    begin end;
  end;
end;

procedure TEditorPageCtl.BarOpen(AKind: TEditorBarKind);
var
  LSel: string;
begin
  FBarKind := AKind;
  FBarField := 0;
  FBarNote := '';
  if AKind = ebkGoto then
  begin
    FBarGoto := '';
    Exit;
  end;
  FBarQuery := FEd.FindQuery;
  { 选区预填（单行选区）：Ctrl+F 直接查选中词；多行选区留上次查询。 }
  if (FBarQuery = '') and (FEd.Editor <> nil) and FEd.Editor.HasSelection then
  begin
    LSel := FEd.Editor.SelectedText;
    if (LSel <> '') and (System.Pos(#10, LSel) = 0) then
      FBarQuery := LSel;
  end;
  FEd.FindBegin(FBarQuery, FBarWhole);
end;

procedure TEditorPageCtl.BarClose(AClearFind: Boolean);
begin
  if AClearFind then
    FEd.FindClose;
  FBarKind := ebkNone;
  FBarField := 0;
  FBarNote := '';
end;

procedure TEditorPageCtl.BarChanged(AResearch: Boolean);
begin
  FBarNote := '';
  if AResearch and (FBarKind <> ebkGoto) then
    FEd.FindBegin(FBarQuery, FBarWhole);
end;

procedure TEditorPageCtl.BarCommit;
var
  LLine: Integer;
begin
  case FBarKind of
    ebkFind:
      begin
        if FBarQuery = '' then
          FEd.FindClose
        else
          FEd.FindStep(0);               { 光标落到当前命中 }
        FBarKind := ebkNone;             { 命中保留：F3 / Ctrl+N/P 继续循环 }
        FBarField := 0;
      end;
    ebkReplace:
      if not FEd.ReplaceCurrent(FBarReplace) then
        FBarNote := kEditorBarNoHit;
    ebkGoto:
      begin
        if not EditorJumpLineOf(FBarGoto, LLine) then
          FBarNote := kEditorBarBadLine
        else
        begin
          FEd.GotoLine(LLine);
          FBarKind := ebkNone;
          FBarField := 0;
        end;
      end;
  else
    begin end;
  end;
end;

procedure TEditorPageCtl.BarReplaceAll;
var
  LN: Integer;
begin
  LN := FEd.ReplaceAllOccurrences(FBarReplace);
  if LN <= 0 then
    FBarNote := kEditorBarNoHit
  else
    FBarNote := IntToStr(LN) + ' 处已替换';
end;

function TEditorPageCtl.BarKey(const AEv: TKeyEvent): Boolean;
var
  LCtrl, LAlt: Boolean;
  LCh: LongWord;
  LResearch: Boolean;
begin
  Result := False;
  if FBarKind = ebkNone then
    Exit;
  Result := True;                        { 栏开：一律吞键 }
  LCtrl := kmCtrl in AEv.Modifiers;
  LAlt := kmAlt in AEv.Modifiers;
  if AEv.Code = kcEsc then
  begin
    BarClose(True);
    Exit;
  end;
  if AEv.Code = kcEnter then
  begin
    if LCtrl and (FBarKind = ebkReplace) then
      BarReplaceAll
    else
      BarCommit;
    Exit;
  end;
  if (AEv.Code = kcTab) or (AEv.Code = kcBackTab) then
  begin
    if FBarKind = ebkReplace then
      FBarField := 1 - FBarField;        { 查询 ⇄ 替换文字段 }
    Exit;
  end;
  if LAlt and (AEv.Code = kcChar) and
    ((AEv.Ch = Ord('w')) or (AEv.Ch = Ord('W'))) then
  begin
    FBarWhole := not FBarWhole;
    BarChanged(True);
    Exit;
  end;
  if AEv.Code = kcBackspace then
  begin
    if FBarKind = ebkGoto then
      FBarGoto := UTF8TrimLastChar(FBarGoto)
    else if (FBarKind = ebkReplace) and (FBarField = 1) then
      FBarReplace := UTF8TrimLastChar(FBarReplace)
    else
      FBarQuery := UTF8TrimLastChar(FBarQuery);
    LResearch := (FBarKind = ebkFind) or
      ((FBarKind = ebkReplace) and (FBarField = 0));
    BarChanged(LResearch);
    Exit;
  end;
  if LCtrl then
  begin
    { Ctrl+Z / Ctrl+Y：栏开时仍直达编辑面撤销/重做（替换后立即回退是主路径；
      栏文 note 随之清掉，命中由 NoteEdited 重算）。其余 Ctrl 组合不落字段
      （防串键）。 }
    if (AEv.Code = kcChar) and
      ((AEv.Ch = Ord('z')) or (AEv.Ch = Ord('Z')) or
       (AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y'))) then
    begin
      FEd.KeyOp(AEv);
      BarChanged(False);
      Exit;
    end;
    { Ctrl+U 清当前字段（readline 口径）；其余 Ctrl 组合不落字段（防串键） }
    if (AEv.Code = kcChar) and
      ((AEv.Ch = Ord('u')) or (AEv.Ch = Ord('U'))) then
    begin
      if FBarKind = ebkGoto then
        FBarGoto := ''
      else if (FBarKind = ebkReplace) and (FBarField = 1) then
        FBarReplace := ''
      else
        FBarQuery := '';
      LResearch := (FBarKind = ebkFind) or
        ((FBarKind = ebkReplace) and (FBarField = 0));
      BarChanged(LResearch);
    end;
    Exit;
  end;
  if (AEv.Code <> kcChar) or LAlt then
    Exit;
  LCh := AEv.Ch;
  if LCh < 32 then
    Exit;
  if FBarKind = ebkGoto then
  begin
    { 行号栏只收 ASCII 数字（非法字符不落字段，避免无效态） }
    if (LCh < Ord('0')) or (LCh > Ord('9')) then
      Exit;
    if System.Length(FBarGoto) < 8 then
      FBarGoto := FBarGoto + UTF8EncodeToStr(LCh);
    BarChanged(False);
    Exit;
  end;
  if (FBarKind = ebkReplace) and (FBarField = 1) then
  begin
    FBarReplace := FBarReplace + UTF8EncodeToStr(LCh);
    BarChanged(False);
  end
  else
  begin
    FBarQuery := FBarQuery + UTF8EncodeToStr(LCh);
    BarChanged(True);
  end;
end;

function TEditorPageCtl.SaveBegin(out APath, AText: string): Boolean;
begin
  Result := FEd.SaveBegin(APath, AText);
end;

procedure TEditorPageCtl.PasteText(const AText: string);
begin
  if not FEd.IsOpen then
    Exit;
  if FEd.PasteAtCaret(AText) then
  begin
    if FEd.NoteText = EditorPasteOverCapNote then
      FEd.SetNote('');                   { 成功粘贴清掉上次拒绝行文（不碰别类） }
  end
  else
    FEd.SetNote(EditorPasteOverCapNote);
end;

procedure TEditorPageCtl.RowStats(out AHits, AMisses: Int64);
var
  LC: TTuiRowCounters;
begin
  LC := FRowService.Counters;
  AHits := LC.RowHits;
  AMisses := LC.RowMiss;
end;

procedure TEditorPageCtl.SaveFinished(AOk: Boolean; const ANote: string);
begin
  FEd.SaveFinished(AOk, ANote);
  if AOk then
  begin
    FExternalChanged := False;           { 自写覆盖盘面：外部变更提示解除 }
    { 保存成功行文（如备份说明）绑当前内容世代：下一次编辑即失效，页脚回到
      撤销/空闲变体（行文不跨内容残留）。 }
    FSaveHint := ANote;
    FSaveHintTok := FEd.TokenRevision;
  end
  else
    FSaveHint := '';                     { 失败走 FEd.NoteText（不静默） }
end;

procedure TEditorPageCtl.ExternalSeed(out APath, AText: string);
begin
  FEd.ExternalSeed(APath, AText);
end;

function TEditorPageCtl.ExternalResult(AOk: Boolean; const ANewText: string;
  AExitCode: Integer; AStale, ANewOverCap, ANewBad: Boolean;
  const ANote: string): Boolean;
begin
  Result := False;
  if not FEd.IsOpen then
    Exit;
  Result := True;
  if not AOk then
  begin
    FEd.SetNote(ANote);                  { 窄口/进程未见结果：只落行文不动稿 }
    Exit;
  end;
  if ExternalEditDecide(AExitCode, AStale, ANewOverCap, ANewBad) = eeoApplied then
  begin
    FEd.ApplyExternal(ANewText);         { 写回 buffer + 置脏（落盘仍走 Ctrl+S） }
    FEd.SetNote(ANote);
  end
  else
    FEd.SetNote(kEditorKeptNote);        { 任一探测命中：原稿保留（不静默） }
end;

function TEditorPageCtl.Rect: TRect;
begin
  Result := FRect;
end;

{ 无分配十进制：写 ABuf（≥10 字节）返回位数（gutter 行号热路径；不留
  每行 IntToStr 的堆分配）。 }
function DecToChars(AValue: Integer; ABuf: PAnsiChar): Integer;
var
  LDigits: array[0..9] of AnsiChar;
  LN, LI: Integer;
begin
  LN := 0;
  repeat
    LDigits[LN] := AnsiChar(Ord('0') + (AValue mod 10));
    AValue := AValue div 10;
    Inc(LN);
  until (AValue = 0) or (LN = 10);
  for LI := 1 to LN do
    (ABuf + LI - 1)^ := LDigits[LN - LI];
  Result := LN;
end;

function EditorGutterWidth(AWidth, ALineCount: Integer): Integer;
var
  LDigits: array[0..11] of AnsiChar;
begin
  Result := DecToChars(ALineCount, @LDigits[0]) + 1;
  if Result < 3 then
    Result := 3;
  if AWidth - Result < 8 then
    Result := 0;
end;

procedure TEditorPageCtl.PaintGutter(ABuf: TBuffer; ARow, AX, AGutW, ALine: Integer;
  const ABase: TStyle; AIsCursorRow: Boolean);
var
  LDigits: array[0..11] of AnsiChar;
  LN, LX: Integer;
  LStyle: TStyle;
begin
  { 底色铺满 gutter：光标行强调带贯通到行号栏（ABase 含 selection 底）。 }
  ABuf.FillRect(TRect.Make(AX, ARow, AGutW, 1), ' ', ABase);
  LN := DecToChars(ALine + 1, @LDigits[0]);
  { 右对齐到 AGutW-1 列（末列固定空格分隔正文）。防御：位数超出槽宽
    （文件帽下不可达）时截高位，保证不越进正文。 }
  if LN > AGutW - 1 then
    LN := AGutW - 1;
  LX := AX + AGutW - 1 - LN;
  if LX < AX then
    LX := AX;
  if AIsCursorRow then
    LStyle := ThemeStylePrimary(FTheme)
  else
    LStyle := ThemeStyleDim(FTheme);
  ABuf.SetStringP(LX, ARow, @LDigits[0], LN, LN, LStyle);
end;

procedure TEditorPageCtl.PaintHits(ABuf: TBuffer; ARow, ABodyX, ABodyW,
  AStartByte, AByteFrom, AByteTo, AColOff, ALen: Integer; LP: PAnsiChar);
var
  LI, LEnd, LFrom, LTo, LColFrom, LColTo: Integer;
  LHit: PEditorFindHit;
  LStyle: TStyle;
begin
  if (not FFrameFind) or (FFrameHitCount <= 0) or (ALen <= 0) or
    (AByteTo <= AByteFrom) then
    Exit;
  LEnd := AStartByte + ALen;
  { 命中按 Start 升序：二分到首个可能与本行相交的命中，顺序扫到行尾。 }
  LI := EditorFindFirstIntersectP(FFrameHits, FFrameHitCount, AStartByte);
  while LI < FFrameHitCount do
  begin
    LHit := FFrameHits + LI;
    if LHit^.Start >= LEnd then
      Break;
    { 命中绝对字节 → 行内字节，再与视觉段求交：段外命中不出现在本视觉行。 }
    LFrom := LHit^.Start - AStartByte;
    if LFrom < AByteFrom then
      LFrom := AByteFrom;
    LTo := LHit^.Start + LHit^.Len - AStartByte;
    if LTo > AByteTo then
      LTo := AByteTo;
    if LTo > LFrom then
    begin
      LColFrom := RowDisplayColP(LP, ALen, LFrom) - AColOff;
      LColTo := RowDisplayColP(LP, ALen, LTo) - AColOff;
      if LColFrom < 0 then
        LColFrom := 0;
      if LColTo > ABodyW then
        LColTo := ABodyW;              { 裁到正文宽：不越进左侧面板 }
      if LColTo > LColFrom then
      begin
        if LI = FFrameHitCur then
          LStyle := ThemeStyleFindCurrent(FTheme)
        else
          LStyle := ThemeStyleFindMatch(FTheme);
        ABuf.SetStyle(TRect.Make(ABodyX + LColFrom, ARow,
          LColTo - LColFrom, 1), LStyle);
      end;
    end;
    Inc(LI);
  end;
end;

procedure TEditorPageCtl.PaintLine(ABuf: TBuffer; ARow, AX, AWidth, AGutW, ALine,
  AStartByte, ACursorByte, AColOff: Integer; const AView: TEditorVisualRow;
  AIsCursorRow: Boolean);
var
  LP: PAnsiChar;
  LLen, LByteFrom, LByteTo, LCol, LCursorW, LBodyX, LBodyW: Integer;
  LBase: TStyle;
  LRow: TTuiRowView;
  LHasSel: Boolean;
  LGR: TGraphemeResult;
begin
  { 行体零拷贝视图（filestate 行首表区间；渲染期无编辑，视图有效）——
    F19：热路径零字符串分配。 }
  FEd.LineView(ALine, LP, LLen);
  LBase := ThemeStyleText(FTheme);
  if AIsCursorRow then
    LBase := ThemeStyleSelection(FTheme);   { 当前行底：选区色（光标行可见） }
  LBodyX := AX + AGutW;
  LBodyW := AWidth - AGutW;
  { E3-T6 续行：gutter 对齐留白（行号只标源码行首段），底色与行底同源。 }
  if AGutW > 0 then
  begin
    if AView.FirstSeg then
      PaintGutter(ABuf, ARow, AX, AGutW, ALine, LBase, AIsCursorRow)
    else
      ABuf.FillRect(TRect.Make(AX, ARow, AGutW, 1), ' ', LBase);
  end;
  if LBodyW < 1 then
    Exit;                                { 防御：正文无列（gutter 不吞满行） }
  LByteFrom := AView.ByteFrom;
  if LByteFrom < 0 then
    LByteFrom := 0
  else if LByteFrom > LLen then
    LByteFrom := LLen;
  LByteTo := AView.ByteTo;
  if LByteTo < LByteFrom then
    LByteTo := LByteFrom
  else if LByteTo > LLen then
    LByteTo := LLen;
  LRow := Default(TTuiRowView);
  LRow.P := LP;
  LRow.Len := LLen;
  LRow.Source := rsEditor;
  LRow.SourceTag := FEd.Gen;
  LRow.Lang := FEd.Lang;
  LRow.CaretByte := ACursorByte;
  { E3-T6 视觉段：行服务按 [ByteFrom, ByteTo) 写、屏幕列减 ColOff
    （wrap 开 = 段首绝对显示列；wrap 关 = 水平偏移）。默认 0/0/0 即整行。 }
  LRow.ByteFrom := LByteFrom;
  LRow.ByteTo := LByteTo;
  LRow.ColFrom := AColOff;
  LRow.MapCol := AView.MapCol;
  { 行 token：单源行服务经 RowTokensInto 取（前沿内 = 升级面真分词，
    前沿外 = 首屏行级；渲染永不触发同步分词）。上下文在调用边界设置。 }
  FTokLine := ALine;
  FTokFrontier := FEd.Frontier;
  { 行 token 键 = 逐行世代：泵真正分词该行时 +1（冷开逐行、编辑后状态稳定
    短路只动本行）。内容改动只改本行内容键 → 打字 1 行 1 miss；上下文变化时
    后续行随泵推进逐行失效。不再用全局内容世代（那会让每次按键全屏失效）。 }
  LRow.TokGen := FEd.LineTokGen(ALine);
  LRow.TokId := Int64(ALine) + 1;
  { R27 选区投影：帧内选区字节跨度 ∩ 本行行体 → 显示列区间（SelRuns）；
    宽度步进 = selection.RowDisplayColP 单源（tab = CODE888_TUI_TAB_WIDTH 列，
    与行服务展开一致）。行尾换行符不算行体：选过行尾只染到行体末列。
    E3-T6：run 仍按行内绝对显示列，行服务按视觉段自行裁剪/偏移。 }
  LHasSel := False;
  if FFrameHasSel and (FFrameSelStart < AStartByte + LLen) and
    (FFrameSelEnd > AStartByte) then
  begin
    LByteFrom := FFrameSelStart - AStartByte;
    LByteTo := FFrameSelEnd - AStartByte;
    if LByteFrom < 0 then
      LByteFrom := 0;
    if LByteTo > LLen then
      LByteTo := LLen;
    if LByteTo > LByteFrom then
    begin
      if System.Length(FSelRuns) < 1 then
        System.SetLength(FSelRuns, 1);
      FSelRuns[0].ColFrom := RowDisplayColP(LP, LLen, LByteFrom);
      FSelRuns[0].ColTo := RowDisplayColP(LP, LLen, LByteTo);
      if FSelRuns[0].ColTo > FSelRuns[0].ColFrom then
      begin
        LRow.SelRuns := @FSelRuns[0];
        LRow.SelCount := 1;
        LHasSel := True;
      end;
    end;
  end;
  if LHasSel then
    LRow.SelHash := TuiSelRunsHash(LRow.SelRuns, LRow.SelCount)
  else
    LRow.SelHash := TuiSelRunsHash(nil, 0);
  { 光标行：本函数据行缓存命中后仍要写光标块（行外叠加），回读抽检必然
    与缓存期望不同——该行按「键即真」跳回读；查找装饰同理（装饰是行渲染后
    叠加，缓存回读看不到），有命中时全行跳回读。E3-T6 续行标记同属行外
    叠加（写在行体末列，会覆盖行服务捕获的探针格），非末视觉段同样跳回读。
    跨页仍由其它行/源世代兜底。 }
  { E3-T6 水平滚动左缘：被上取整的宽字素左半列留空（否则上帧半字形残留）。
    wrap 开时 LayoutViewport 段首列 = MapCol → 恒 0；wrap 关时最多 1 列。 }
  LCol := LRow.MapCol - AColOff;
  if LCol > 0 then
  begin
    if LCol > LBodyW then
      LCol := LBodyW;
    ABuf.FillRect(TRect.Make(LBodyX, ARow, LCol, 1), ' ', LBase);
  end;
  FRowService.RenderLine(ABuf, ARow, LBodyX, LBodyW, LRow, LBase,
    FTheme.SyntaxPalette, True,
    AIsCursorRow or FFrameFind or (not AView.LastSeg));
  PaintHits(ABuf, ARow, LBodyX, LBodyW, AStartByte, LRow.ByteFrom, LRow.ByteTo,
    AColOff, LLen, LP);
  { E3-T6 续行标记：非末视觉段行体末列（wrap 开渲染为标记预留该列；
    wrap 关恒单段不画）。 }
  if (not AView.LastSeg) and (LBodyW > 0) then
    ABuf.SetStringP(LBodyX + LBodyW - 1, ARow, PAnsiChar(EditorWrapMarker),
      System.Length(EditorWrapMarker), 1, ThemeStyleDim(FTheme));
  if not AIsCursorRow then
    Exit;
  { R27 光标块：列 = 离屏字节经 RowDisplayColP（宽度模型单源）；块面 =
    该字素整显示宽（tab → CODE888_TUI_TAB_WIDTH 空格；行尾 → 1 空格）。
    E3-T6：光标只画在所在视觉段（段止字节仅末段含行尾位置）。 }
  if ACursorByte < 0 then
    Exit;
  if (ACursorByte < LRow.ByteFrom) or (ACursorByte > LRow.ByteTo) then
    Exit;
  if (ACursorByte = LRow.ByteTo) and (not AView.LastSeg) then
    Exit;
  LCol := RowDisplayColP(LP, LLen, ACursorByte) - AColOff;
  if (LCol < 0) or (LCol >= LBodyW) then
    Exit;
  if ACursorByte >= LLen then
  begin
    ABuf.SetStringN(LBodyX + LCol, ARow, ' ', 1, TuiRowInvertStyle(LBase));
    Exit;
  end;
  if LP[ACursorByte] = #9 then
  begin
    ABuf.SetStringN(LBodyX + LCol, ARow, FTabFill, CODE888_TUI_TAB_WIDTH,
      TuiRowInvertStyle(LBase));
    Exit;
  end;
  LGR := GraphemeNext(PByte(LP) + ACursorByte, SizeUInt(LLen - ACursorByte));
  LCursorW := LGR.Width;                   { 整字素显示宽（宽 2；宽 0 组合面兜 1） }
  if LCursorW < 1 then
    LCursorW := 1;
  if LCol + LCursorW > LBodyW then
    LCursorW := LBodyW - LCol;             { 防御：段尾宽字素不越正文右缘 }
  if LCursorW < 1 then
    Exit;
  { 零拷贝写整字素（不再 System.Copy 临时串：稳态每帧零分配）。 }
  ABuf.SetStringP(LBodyX + LCol, ARow, LP + ACursorByte, LGR.ByteLen, LCursorW,
    TuiRowInvertStyle(LBase));
end;

procedure TEditorPageCtl.Render(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LPrevRect: TRect;
  LWidth, LHeight, LRows, LLineCount, LCursorRow, LColUnused: Integer;
  LI, LViewCount, LCaretByte, LCursorByte, LGutW, LBodyW: Integer;
  LWrapCols, LFirst, LLast, LColFrom, LColTo, LColOff: Integer;
  LHScroll: Boolean;
  LHead, LNote, LPath, LExtNote: string;
  LView: TEditorVisualRow;
  LP: PAnsiChar;
  LLen: Integer;
begin
  if not FEd.IsOpen then
    Exit;
  LPrevRect := FRect;
  FRect := ALayout.Side;
  LWidth := Integer(ALayout.Side.Width);
  LHeight := Integer(ALayout.Side.Height);
  if (LWidth <= 0) or (LHeight < 3) then
    Exit;                                { 窄屏右栏空矩形：不画（与文件窗同判据） }
  { 页面独占右栏整块：换手/开面/尺寸变化时整块铺底（顶替右栏其它面板的旧
    字符——SetString 不回写尾格）。稳态帧只铺头行、脚行与视口末行以下：正文
    行格必须跨帧保留，行服务缓存回读以此判屏面仍为本页所写（E3-T6；整块铺底
    每帧执行会把探针格清零，稳态行缓存恒 miss）。 }
  if FBlockDirty or (not RectEquals(LPrevRect, ALayout.Side)) then
  begin
    ABuf.FillRect(ALayout.Side, ' ', ThemeStyleText(FTheme));
    FBlockDirty := False;
  end
  else
  begin
    ABuf.FillRect(TRect.Make(ALayout.Side.X, ALayout.Side.Y, LWidth, 1),
      ' ', ThemeStyleText(FTheme));
    ABuf.FillRect(TRect.Make(ALayout.Side.X,
      Integer(ALayout.Side.Bottom) - 1, LWidth, 1), ' ',
      ThemeStyleText(FTheme));
  end;
  LLineCount := FEd.LineCount;
  LCursorRow := 0;
  LColUnused := 0;
  { 一帧一次光标查询：core `CursorRowCol` 单遍给出绝对行 + 行内列；行取行表
    口径（宽度模型无关），**列不再取用**——R27 起光标列由 `CaretByte` 经
    RowDisplayCol 单源换算（core 列口径与 tab 显示宽不同源）。 }
  if FEd.Editor <> nil then
    FEd.Editor.CursorRowCol(LCursorRow, LColUnused);
  LRows := LHeight - 2;                  { 头 1 行 + 脚 1 行 }
  if LRows < 1 then
    LRows := 1;
  { E3-T2 gutter：宽 = 行号位数 + 1（末列分隔空格），下限 3；正文至少留 8 列，
    否则窄栏整体让位正文（右栏净宽下限 24 → 10k 行 6 列 + 18 列正文）。
    E3-T5 起本函数即鼠标列寻址的减项口径（单源）。E3-T6 起正文宽也是 wrap
    断行与水平跟随的基准。 }
  LGutW := EditorGutterWidth(LWidth, LLineCount);
  FGutW := LGutW;
  LBodyW := LWidth - LGutW;
  if LBodyW < 1 then
    LBodyW := 1;
  { 帧内一次取：选区字节跨度 + 光标字节（R27 单源坐标系）。 }
  FFrameHasSel := False;
  FFrameSelStart := 0;
  FFrameSelEnd := 0;
  LCaretByte := 0;
  if FEd.Editor <> nil then
  begin
    FEd.Editor.SelectionSpan(FFrameSelStart, FFrameSelEnd);
    FFrameHasSel := FFrameSelEnd > FFrameSelStart;
    LCaretByte := FEd.Editor.CaretByte;
  end;
  { E3-T6 视觉行视口（渲染/鼠标/页头列区间单源）：wrap 开按正文宽断行，末列
    预留给续行标记（内容宽 = 正文宽 − 1）；wrap 关单行一段 + 水平偏移。
    页顶跟随与视口映射同一入口（FollowCursorVisual → LayoutViewport），页高
    与断行列宽由此写入态机（PgUp/PgDn、滚轮、ByteAtPoint 共用）。 }
  LWrapCols := LBodyW;
  if FEd.WrapOn and (LWrapCols > 1) then
    Dec(LWrapCols);
  FEd.FollowCursorVisual(LWrapCols, LRows, LCursorRow, LCaretByte);
  if System.Length(FViewRows) < LRows then
    System.SetLength(FViewRows, LRows);
  LViewCount := FEd.LayoutViewport(LWrapCols, LRows, FViewRows);
  { 视口末行以下：文件不足一屏（或 wrap 段数收缩）时整段保持正文底（无行号、
    无旧字）。这是整块铺底之外唯一需要按帧清底的正文区域。 }
  if LViewCount < LRows then
    ABuf.FillRect(TRect.Make(ALayout.Side.X,
      Integer(ALayout.Side.Y) + 1 + LViewCount, LWidth, LRows - LViewCount),
      ' ', ThemeStyleText(FTheme));
  { E3-T2 帧内查找装饰：命中集借用视图 + 行缓存失效签名。命中集/当前命中
    一变即全行缓存失效——装饰是行渲染后叠加，缓存命中不回写缓冲，旧 tint
    （含关查找后的残留）会被留在屏上。 }
  FFrameHits := FEd.FindHitPtr;
  FFrameHitCount := FEd.FindHitCount;
  FFrameHitCur := FEd.FindCursor;
  FFrameFind := FFrameHitCount > 0;
  LFirst := 0;
  LLast := 0;
  if FFrameHitCount > 0 then
  begin
    LFirst := FFrameHits^.Start;
    LLast := (FFrameHits + FFrameHitCount - 1)^.Start;
  end;
  if (FFrameHitCount <> FFindSigHits) or (FFrameHitCur <> FFindSigCur) or
    (LFirst <> FFindSigFirst) or (LLast <> FFindSigLast) then
  begin
    FFindSigHits := FFrameHitCount;
    FFindSigCur := FFrameHitCur;
    FFindSigFirst := LFirst;
    FFindSigLast := LLast;
    FRowService.InvalidateAll;
  end;
  { 头行：路径 + 脏标 + 光标行/行数（1-based 显示，§E1.3 单源）。
    E3-T6：wrap 关可见列区间（已滚或内容超宽时显示）。备忘键 = 全部文案输入；
    稳态复用同一字符串（每帧零分配）。 }
  LHScroll := (not FEd.WrapOn) and FEd.HScrollActive(LBodyW);
  LColFrom := 0;
  LColTo := 0;
  if LHScroll then
  begin
    LColFrom := FEd.ColOff + 1;
    LColTo := FEd.ColOff + LBodyW;
  end;
  LPath := FEd.PathText;
  LExtNote := '';
  if FEd.ReadOnly then
    LExtNote := EditorReadOnlyHeaderNote;
  if FExternalChanged then
  begin
    if LExtNote <> '' then
      LExtNote := LExtNote + ' · ';
    LExtNote := LExtNote + kEditorExternalNote;
  end;
  if (FHeadPath <> LPath) or (FHeadDirty <> FEd.DirtyFlag) or
    (FHeadCursorRow <> LCursorRow) or (FHeadLineCount <> LLineCount) or
    (FHeadWidth <> LWidth) or (FHeadExt <> FExternalChanged) or
    (FHeadReadOnly <> FEd.ReadOnly) or (FHeadWrap <> FEd.WrapOn) or
    (FHeadScroll <> LHScroll) or (FHeadColOff <> FEd.ColOff) then
  begin
    FHeadPath := LPath;
    FHeadDirty := FEd.DirtyFlag;
    FHeadCursorRow := LCursorRow;
    FHeadLineCount := LLineCount;
    FHeadWidth := LWidth;
    FHeadExt := FExternalChanged;
    FHeadReadOnly := FEd.ReadOnly;
    FHeadWrap := FEd.WrapOn;
    FHeadScroll := LHScroll;
    FHeadColOff := FEd.ColOff;
    FHeadCache := EditorHeaderText(LPath, FEd.DirtyMark, LCursorRow,
      LLineCount, LWidth, LExtNote, LColFrom, LColTo);
  end;
  LHead := FHeadCache;
  case FEd.DirtyFlag of
    fdsSaveFailed: ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
      ThemeStyleErr(FTheme));
    fdsDirty, fdsSaving: ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
      ThemeStyleWarn(FTheme));
  else
    ABuf.SetString(ALayout.Side.X, ALayout.Side.Y, LHead,
      ThemeStyleFocus(FTheme));
  end;
  for LI := 0 to LViewCount - 1 do
  begin
    LView := FViewRows[LI];
    LCursorByte := -1;
    if LView.Row = LCursorRow then
      LCursorByte := LCaretByte - LView.RowStart;
    if FEd.WrapOn then
      LColOff := LView.ColFrom
    else
    begin
      { wrap 关：水平滚动窗口 [ColOff, ColOff + 正文宽)。左缘按字素上取整
        到边界（BytePosAfterColP），映射原点取该字素真实列；左侧余列留空，
        宽字素不被截半（wrap 段则由 LayoutViewport 直接给出 ByteFrom）。 }
      LColOff := FEd.ColOff;
      FEd.LineView(LView.Row, LP, LLen);
      LView.ByteTo := LLen;
      if LColOff > 0 then
      begin
        LView.ByteFrom := BytePosAfterColP(LP, LLen, LColOff);
        LView.MapCol := RowDisplayColP(LP, LLen, LView.ByteFrom);
      end
      else
      begin
        LView.ByteFrom := 0;
        LView.MapCol := 0;
      end;
      LView.ColFrom := LColOff;
    end;
    PaintLine(ABuf, Integer(ALayout.Side.Y) + 1 + LI, Integer(ALayout.Side.X),
      LWidth, LGutW, LView.Row, LView.RowStart,
      LCursorByte, LColOff, LView, LView.Row = LCursorRow);
  end;
  { E3-T2 页脚栏：栏开即整行强调带 + 栏文（含命中计数；行文优先），
    并让位静态提示/备忘。 }
  FBarWidth := LWidth;
  if FBarKind <> ebkNone then
  begin
    LNote := ClipToWidth(BarText, LWidth);
    ABuf.FillRect(TRect.Make(ALayout.Side.X,
      Integer(ALayout.Side.Bottom) - 1, LWidth, 1), ' ', ThemeStyleFocus(FTheme));
    ABuf.SetString(ALayout.Side.X, Integer(ALayout.Side.Bottom) - 1,
      LNote, ThemeStyleFocus(FTheme));
    Exit;
  end;
  { 脚行：行文优先（保存失败 / 归一 / 外部编辑 / 粘贴拒绝 / 脏面拒重载），
    其次保存成功行文（绑内容世代，编辑即失效），再次撤销可用性变体
    （`UndoBytes` 非零），最后静态键提示。备忘键 = (行文, 宽)；稳态复用同一
    字符串（每帧零分配）。截断走显示宽（CJK 双列；字节截断会撕开多字节字素）。 }
  LNote := FEd.NoteText;
  if LNote = '' then
  begin
    if (FSaveHint <> '') and (FSaveHintTok = FEd.TokenRevision) then
      LNote := FSaveHint
    else
    begin
      FSaveHint := '';                   { 世代已变：保存行文自然失效 }
      if FEd.ReadOnly then
        LNote := kEditorReadOnlyHint
      else if FEd.UndoBytes > 0 then
        LNote := kEditorUndoHint
      else
        LNote := kEditorIdleHint;
    end;
  end;
  if (FFootNote <> LNote) or (FFootWidth <> LWidth) then
  begin
    FFootNote := LNote;
    FFootWidth := LWidth;
    FFootCache := ClipToWidth(LNote, LWidth);
  end;
  ABuf.SetString(ALayout.Side.X, Integer(ALayout.Side.Bottom) - 1,
    FFootCache, ThemeStyleDim(FTheme));
end;

end.
