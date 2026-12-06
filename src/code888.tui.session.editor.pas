{ E2-T1 — 右栏编辑页整块（组合面，CONTRACT §E1.5 装配表）。

  归属：编辑页全场——文件态机（`code888.tui.editor.TEditorFile`：
  buffer + 脏态机 + 升级面三件套）+ 页装配三件（页顶跟随 / 键路映射 / 渲染）。
  持有什么：FEd（态机 owner）、FTheme（借用）、FRect（最近一帧落账 rect）、
  FRowService（单源行渲染服务，E3-T3 W2a；列映射/token 池/行缓存均在服务内）。
  不持有什么：桥与窄口（打开文本由 loop 经窄口读回后注入；保存/外部编辑只出
  effect，写入路径单源 = loop → IRunPort，见 CONTRACT §31 / §E1.5）、reducer
  状态（编辑页不进 TTuiState）、高亮泵（loop OnTick 直取 FEd，本单元不推进）。

  纯度：零 I/O、零线程、零 fs——对外只有「文本注入」与「effect 出参」两条边。

  复用说明：头行文案 = `editor.EditorHeaderText`；行 token 供词 =
  `render.EditorTokensInto`（升级面唯一消费点，§E1.4），经 `RowTokensInto`
  送单源行服务；行绘制 = `rowrender.TRowRenderService`（token 池 + 行缓存 +
  列映射窗口 + 回读判据；本单元不写第二套绘制器 / token 获取 / 行缓存）；
  行体 = `editor.LineView` 零拷贝视图（每帧零字符串分配）；行文截断 =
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
  nextpas.core.os.env,
  nextpas.core.text.grapheme,
  nextpas.core.text.utf8,
  nextpas.core.text.width,
  nextpas.core.text.ascii,
  nextpas.core.text.selection,
  nextpas.core.checksum.fnv64,
  nextpas.core.json.builder,          { T6.3 L2b：completion params JSON }
  code888.version,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.rowrender,
  code888.tui.modal,
  code888.tui.session.view.geom,
  code888.tui.editor.doc,
  code888.tui.editor.find,
  code888.tui.editor.findbar,
  code888.tui.editor,
  code888.tui.editor.options,
  code888.tui.editor.buffers,
  code888.tui.editor.gutter,        { T3.2：gutter 几何/行号纯函数（自本单元下沉） }
  code888.tui.editor.gitmark,       { T7.4 L1：git 工作区 diff → gutter 标记 }
  code888.tui.editor.complete,
  code888.tui.editor.diagnostics,     { T6.2 L2：诊断模型（sign/underline 消费） }
  code888.tui.editor.problems,        { T6.2 L3：问题面板纯模型 }
  code888.tui.editor.lsp,             { T6.2 L4：端口契约/TEditorLspChange }
  code888.tui.editor.lsp.requests,    { T6.3 L1：特性请求编排（单槽 + gen） }
  code888.tui.editor.lsp.complete,    { T6.3 L2：completion 结果→候选 + 合并 }
  code888.tui.editor.lsp.hover,       { T6.3 L3：hover/签名纯解析叶 }
  code888.tui.editor.lsp.hover.state, { T3.2 L1：hover 状态模型 }
  code888.tui.editor.lsp.overlay.state,   { T3.2 L2：共享状态骨架 }
  code888.tui.editor.lsp.signature.state, { T3.2 L2：签名状态模型 }
  code888.tui.editor.lsp.reference.state,  { T3.2 L3：引用状态模型 }
  code888.tui.editor.lsp.locations,   { T6.3 L4：definition/references 跳转叶 }
  code888.tui.editor.lsp.symbols,     { T6.3 L7：documentSymbol 树 + breadcrumb }
  code888.tui.editor.lsp.edits,       { T6.3 L5：WorkspaceEdit 提案 + 版本门 }
  code888.tui.editor.lsp.actions,     { T6.3 L6：codeAction / formatting 解析叶 }
  code888.tui.editor.lsp.semantics,   { T6.4：语义 token / inlay hints 纯叶 }
  code888.tui.session.view.lspinfo,   { T6.3 L3：hover/签名纯绘制叶 }
  code888.tui.editor.navstate,
  code888.tui.editor.navkey,
  code888.tui.session.view.problems,  { T6.2 L3：问题面板纯绘制面 }
  code888.tui.cliptext,               { T4.3：系统剪贴板读链单源 }
  code888.tui.session.clipboard,     { T4.3：纯路由判据单源 }
  code888.tui.editor.mouse,          { T4.2：鼠标手势纯判据单源 }
  code888.tui.session.state,        { T4.2：SessionClickDown 500ms 连击单源 }
  code888.tui.session.view.sel,     { T4.2：SessionViewSelAutoScroll 帧驱动单源 }
  nextpas.core.time;   { T4.1：页脚鼠标多击时钟 GetTickCount64 }

type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionTheme = code888.tui.theme.TTuiTheme;  { T6.2 L4：端口增量回调（页控→会话→loop→IEditorLspPort，单向）。 }
  TEditorLspEditFn = procedure(const APath: string; AVersion: Int64;
    const AChange: TEditorLspChange) of object;

  { T6.3 L2b：补全请求 params 构造回调（页控→loop）。UTF-16 position 与 uri
    归 loop 层（合法 uses lsp.bridge 单源），页控只在需要时问一次；
    APrefix/AManual 由页控给，返回空串 = 不发请求（能力/uri 未就绪）。 }
  TEditorCompLspParamsFn = function(const APrefix: string;
    AManual: Boolean): string of object;

const
  { T4.1：栏型枚举字面量（唯一声明 editor.findbar，门面 const 转发） }
  ebkNone = code888.tui.editor.findbar.ebkNone;
  ebkFind = code888.tui.editor.findbar.ebkFind;
  ebkReplace = code888.tui.editor.findbar.ebkReplace;
  ebkGoto = code888.tui.editor.findbar.ebkGoto;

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
  { E3-T7 外部变更：页头尾注 + F5；干净面一键重载，脏面 loop 接走做安全
    合并（无重叠自动采用磁盘、冲突留空），不再落「先保存」死路。 }
  kEditorExternalNote = '外部已变更 F5 重载/合并';
  kEditorDirtyReloadNote = '有未保存改动：先保存（Ctrl+S）';
  { E3-T6 只读降级页脚空闲提示（26 列 ≤44）：浏览/查找/关闭三件必显。 }
  kEditorReadOnlyHint = '只读面 · Ctrl+F 查找 · Esc 关闭';
  { T6.2 L3 有诊断时的页脚提示（面板发现性；保存/撤销提示仍优先）。 }
  kEditorProblemHint = 'F8 问题 · Alt+P 面板 · Esc 关闭';

  { E5 补全弹层：可见行上限（grok-build completion_dropdown MAX_VISIBLE_ROWS=6，
    本页 8 行以覆盖关键字面）；宽上限 60 列（右栏净宽 44 时按整栏让位）。 }
  kEditorCompVisible = 8;
  kEditorCompMaxW = 60;
  kEditorCompMinW = 20;
  { E5 弹层在场时的页脚键提示（Tab/Enter 接受是主路径，Esc 关闭）。 }
  kEditorCompleteHint = 'Tab/Enter 接受 · ↑↓ 选择 · Esc 关闭';

  { T6.2 L3 问题面板在场时的页脚键提示（面板自带页脚，这里补全局入口）。 }
  kEditorProblemsHint = 'Enter 跳转 · 1-4 筛选 · Esc 关闭';
  { 面板 PgUp/PgDn 步长（无帧高上下文，固定 8 行；↑↓ 仍逐条）。 }
  kEditorProblemsPage = 8;

  { E3-T5 滚轮步长（行/格）：每次滚轮事件页顶 ±3 行（VS Code 默认同量级）。 }
  kEditorWheelRows = 3;

  { E3-T2 栏内行文（页脚栏优先于静态提示；失败不静默） }
  kEditorBarNoHit = '无命中';
  { T4.3：栏内 Ctrl+V 系统读链无文本时的显式态（不静默） }
  kEditorBarNoClipText = '剪贴板无文本 · 系统读取不可用';
  kEditorBarBadLine = '行号无效';
  { R882 T0.4：批量替换命中超上限时 fail-closed（不静默部分替换）。 }
  kEditorBarTooManyHits = '命中达上限，请缩小范围';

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

type
  { 系统复制出口（E3-T5 剪贴板单源）：会话注入（@CopyToClipboard → core
    TClipboard + hint 单源），编辑页只发不落。nil = 不发射（门测裸面）。 }
  TEditorCopyFn = procedure(const AText: string) of object;
  { T4.3：系统剪贴板读钩子（与 FCopy 写出口对称）。nil = 不发射（门测
    裸面）；生产由会话注入 @ReadClipboardText 薄包装。返回空串 = 读失败/
    无文本 → 回退 core 内建 FClipboard。 }
  TEditorPasteReadFn = function: string of object;

  { T5.3：会话/loop 注入的缓冲恢复读钩子（生产 = IWorkspacePort.ReadFileText；
    门测 = 假盘）。返回 False 表示无读面，状态/备注按 out 值。 }
  TEditorBufferReadFn = function(const APath: string; out AText: string;
    out AStatus: TuiFileReadStatus; out AByteLen: Int64;
    out AHasNul, AValidUtf8: Boolean; out ANote: string): Boolean of object;

  { T4.1：栏型唯一声明下沉 `code888.tui.editor.findbar`（纯模型层），
    本单元类型别名导出保持既有公共 API；枚举字面量以 const 转发（T3.5
    同形），使门测/调用方 `uses session.editor` 即可判 `= ebkFind` 等。
    语义：ebkFind = Ctrl+F 单查询字段；ebkReplace = Ctrl+H 查询/替换两字段
    （Tab 切换）；ebkGoto = Ctrl+G 行号单字段（Enter 跳转）。栏开时键路
    全在本页消化。 }
  TEditorBarKind = code888.tui.editor.findbar.TEditorBarKind;


  { 编辑页控制器（会话持有；Free 释放 FEd） }
  TEditorPageCtl = class
  private
    FTheme: TSessionTheme;
    FEd: TEditorFile;
    { T5.3 多缓冲：纯注册表 + 与条目平行的真实 TEditorFile。FEd 始终指向
      活跃文件，既有页面逻辑零改；切换只换指针并搬每文件视图态。 }
    FBuffers: TEditorBufferList;
    FBufferFiles: array of TEditorFile;
    FBufferReadHook: TEditorBufferReadFn;
    FPageKeyTable: TEditorKeyTable;
    FBufferClock: Int64;
    FTabCloseArmed: Boolean;
    FTabClosePath: string;
    FRestoringBuffers: Boolean;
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
    { T5.1 多光标帧快照：选区/光标一次取，行内只做区间裁剪；稳态零分配
      （数组只扩不缩）。 }
    FFrameMultiActive: Boolean;
    FFrameMultiSels: array of TTextSelectionRange;
    FFrameMultiCarets: array of Int64;
    { 分词上下文：RenderLine 前逐行设置，provider 同步取用（行服务接口
      不含行号——升级面按行号取词，故由调用方在调用边界提供）。 }
    FTokLine, FTokFrontier: Integer;
    { 头行/脚行零分配备忘（键 = 全部文案输入；稳态命中零字符串分配）。 }
    FHeadCache, FHeadPath: string;
    FHeadCursorRow, FHeadLineCount, FHeadWidth: Integer;
    FHeadDirty: TFileDirtyFlag;
    FHeadExt: Boolean;                     { 上帧页头是否带外部变更尾注 }
    FHeadReadOnly: Boolean;                { 上帧页头是否带只读尾注（E3-T6） }
    FHeadMulti: Integer;                   { 上帧页头输入：多光标数（T5.1） }
    FHeadWrap: Boolean;                    { 上帧页头输入：wrap 态 }
    FHeadScroll: Boolean;                  { 上帧页头输入：列区间在场 }
    FHeadColOff: Integer;                  { 上帧页头输入：水平偏移 }
    FHeadCrumb: string;                   { 上帧 breadcrumb（进页头缓存键） }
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
    FBarWhole: Boolean;                    { 整词（Alt+W 切）——兼容读口 }
    FBarWidth: Integer;
    { T4.1：栏真状态源（纯模型）；FBar* 旧字段仅作 BarText/BarCommit 的
      同步投影，避免大范围改既有读口语义。 }
    FBarModel: TFindBarModel;
    { E5 补全弹层（决策纯内核 = code888.tui.editor.complete）：源快照按打开
      时内容世代一次建好，打字只过滤；候选过滤空即关。FCompPrefixLower 是
      当前 token 的小写文本（Esc 抑制键）。FCompCaretX/Y 是最近一帧光标
      屏幕锚点（弹层贴 caret 下方，空间不足翻上方）。 }
    FCompOpen: Boolean;
    FCompAuto: Boolean;                    { env 单源：CODE888_TUI_EDIT_COMPLETE_AUTO=0 关自动 }
    FCompSource, FCompItems: TEditorCompletionEntryArray;
    FCompSel: Integer;
    FCompStart, FCompLen: Integer;
    FCompPrefix, FCompSuppress: string;
    FCompRev: Int64;
    FCompIndex: TCompletionIndex;          { T2.6 全文词索引（按行版本增量） }
    FCompIndexRev: Int64;                  { 索引已同步到的内容世代 }
    FCompIndexEditGen: Integer;            { 索引已应用的 EditSpan.Gen（T2.9） }
    FCompCaretX, FCompCaretY: Integer;
    FCompBoxX, FCompBoxY, FCompBoxW, FCompBoxH, FCompVis, FCompTop: Integer;
    { T6.3 L2b：LSP 补全接线。请求经 TEditorLspRequests 单槽协调（能力门 +
      同 kind 覆盖），结果回来按 label 与本地候选合并；LSP 缺席（端口 null /
      能力未声明 / 超时 / 空结果）时本地补全零改。FCompLspPending 是发起时
      的 (pos, docVersion)，用于结果二次校验——与协调层三重丢弃互补。 }
    FCompLsp: TEditorLspRequests;
    FCompLspInitJson: string;              { initialize 结果（triggerCharacters 单源） }
    FCompLspTriggerOk: Boolean;            { 有 initialize 结果可判触发字符 }
    FCompLspWanted: Boolean;               { 本次弹层想要 LSP 结果（能力+触发闸通过） }
    FCompLspRequested: Boolean;            { 已发起，等响应 }
    FCompLspStale: Integer;                { 陈旧丢弃计数（可观测，不静默） }
    FCompLspApplied: Integer;              { 成功合并次数 }
    FCompLspError: Integer;                { 错误响应次数（含超时/取消） }
    FCompLspParamsFn: TEditorCompLspParamsFn; { loop 注入的 params 构造口 }
    { T6.3 L2c：补全会话序号。每次 CompOpen/CompClose 递增；LSP 结果必须
      与发起时的序号一致才采用——「弹层关过」与「caret 恰好为 0」能区分开，
      避免 Esc 关掉后被迟到结果复活（FCompStart+FCompLen 在 caret=0 时会误通过）。 }
    FCompSession: Int64;
    FCompReqSession: Int64;                { 发起 LSP 请求时的会话号 }
    { T6.3 L3b / T3.2 L1：hover 浮层态已按状态所有权搬到
      `code888.tui.editor.lsp.hover.state.TEditorHoverState`（TEditorProblems
      同形范式）。页控只保留 LSP 请求编排与浮层绘制（那两半跨子系统），
      状态读写一律经 FHoverState，零间接层、零热路径开销。
      绘制走 session.view.lspinfo 单源；行已是归一后的纯文本。 }
    FHoverState: TEditorHoverState;
    { T6.3 L3c：signature 显示态。与 hover 同构（同样归一化后的纯数据），
      但语义不同：signature 只在「caret 在未闭合 '(' 内」时请求，且
      signature 可以有多条（activeSignature 选择）。
      LSP 签名结果优先于本地 `SignatureHint`（本地仍是回退路径）。 }
    { T3.2 L2：signature 状态已按同一骨架搬到
      `code888.tui.editor.lsp.signature.state.TEditorSignatureState`。
      共享标量（On/Pos/Version/Stale/Applied/Error）由 overlay.state 骨架持有；
      页控保留请求编排、浮层绘制与本地 SignatureHint 回退。 }
    FSigState: TEditorSignatureState;
    { T6.3 L4b：definition/references 跳转。解析叶产出 location 集；本层只
      负责「换算到字节 → 走既有 NavGoTo」与「references 列表态」。
      references 列表复用问题面板同形（不造第二个列表控件）。 }
    FDefStale: Integer;
    FDefError: Integer;
    { T3.2 L3：references 状态已搬到
      `code888.tui.editor.lsp.reference.state.TEditorReferenceState`
      （复用 overlay.state 骨架，2 项版本陈旧判据逐字保持）。
      页控保留 LSP 编排/Cancel/ReferenceText/Jump/面板绘制。 }
    FRefState: TEditorReferenceState;
    { T6.3 L7b：outline/breadcrumb。树是「当前文档符号」的纯模型（解析叶产出）；
      页控只持显示态 + 过滤词 + 选中，绘制复用问题面板几何。
      FOutlineCrumb 每帧由 caret 位置派生，进页头缓存键。 }
    FOutlineOn: Boolean;
    FOutlineTree: TEditorLspSymbolTree;
    FOutlineRows: TEditorProblemArray;
    FOutlineView: TEditorLspIndexArray;
    FOutlineSel: Integer;
    FOutlineFilter: string;
    FOutlineStale, FOutlineError: Integer;
    FOutlineReqPos, FOutlineReqVersion: Int64;
    { T6.3 L5b：rename 预览。提案是叶产出的只读值类型（多文件 + 冲突）；
      本层只持显示态与选中。确认时**只应用当前 buffer 的 edits**（其他文件
      不在 buffer 里，写盘违反「不写盘」红线）——多文件时明示降级。
      FPendingName 是用户在命令面板输入的 newName（rename 请求参数）。 }
    FRenameOn: Boolean;
    FRenameProposal: TEditorLspProposal;
    FRenameRows: TEditorProblemArray;
    FRenameSel, FRenameApplied: Integer;
    FRenameStale, FRenameError: Integer;
    FRenameReqPos, FRenameReqVersion: Int64;
    FRenameParseVersion: Int64;   { 提案解析时的文档版本（确认前二次门） }
    FRenameNewName: string;
    { T6.3 L6b：code action 选单 + formatting。
      FActionList 是叶产出的值类型列表；选中项若带 edit，交 L5 叶解析成提案
      后复用 rename 那套「预览 → 确认」通道（不造第二套事务）。
      Format 是一次 ReplaceContent（叶已算好全文），失败 fail-soft 不改文。 }
    FActionOn: Boolean;
    FActionList: TEditorLspActionList;
    FActionRows: TEditorProblemArray;
    FActionSel, FActionStale, FActionError, FActionRefused: Integer;
    FActionReqVersion: Int64;
    FFormatStale, FFormatError, FFormatApplied: Integer;
    FFormatReqVersion: Int64;
    { T6.4 L1：语义 token / inlay hints 页控态。
      默认关（env CODE888_TUI_LSP_SEMANTICS=1 才开）+ 能力门双闸；关闭时
      RowTokensInto 直接走既有语法路径（零额外开销）。 }
    FSemanticsOn: Boolean;
    FSemanticFrame: TEditorLspSemanticFrame;
    FInlayHints: TEditorLspInlayHintArray;
    FSemanticApplied, FInlayApplied: Integer;
    FSemanticStale, FSemanticError: Integer;
    FSemanticReqVersion: Int64;
    FInlayReqVersion: Int64;
    { references 转成 problem 行复用既有问题面板绘制（真复用，不造第二套列表）。 }

    { E5 参数提示缓存：上下文按 (内容世代, caret) 双键，声明参数按
      (内容世代, 名字) 双键——稳态帧零回扫。 }
    FSigRev: Int64;
    FSigCaret: Integer;
    FSigHint: string;
    FSigParamsRev: Int64;
    FSigParamsName, FSigParamsText: string;
    { E3-T2 帧内查找装饰：命中集借用视图（帧内重算/编辑会换数组，故每帧取）。
      E3-T8 起命中以列区间进入行视图（参与行缓存键），不再行后叠加。 }
    FFrameHits: PEditorFindHit;
    FFrameHitCount, FFrameHitCur: Integer;
    FFrameHitCurInRow: Integer;             { 当前命中在本行 run 集的下标（-1 无） }
    { E3-T8 行装饰层：配色（主题派生一次）+ 开关（env 单源，构造时读一次）
      + 帧内命中/括号匹配 run 复用池（行间只扩不缩）。 }
    FDecorStyle: TTuiRowDecorStyle;
    FCaretBlockStyle: TStyle;               { 光标块 = 反色(当前行底)，即 fg=RowFocus / bg=Text }
    { E4 编辑器可定制层解析终值 + 由它派生的四个样式（构造/SetOptions 时
      重建一次；渲染热路径不再拼样式）。 }
    FOpts: TTuiEditorOptions;
    FGutterStyle, FGutterCurrentStyle: TStyle;
    FSignStyle, FEolStyle, FColorColStyle: TStyle;
    FCurrentRowStyle: TStyle;               { 当前行 tint（含 cursorline 色覆写） }
    FGuidesOn, FWhitespaceOn: Boolean;
    FHitRuns: array of TTuiSelRun;
    FMatchRuns: array of TTuiSelRun;
    { T6.2 L2 诊断：打开文档绑定 LSP URI + per-URI store（UI 线程独占，与
      影子文档同线程）。FDiagRuns 是行内 underline 复用池；FDiagSpans 是
      store 行窗查询复用池（帧间只扩不缩，稳态零分配）。 }
    FDiag: TEditorDiagnosticStore;
    FDiagUri: string;
    FDiagRuns: array of TTuiDiagRun;
    FDiagSpans: array of TEditorDiagnosticSpan;
    FDiagSignStyles: array[0..3] of TStyle;
    { T6.2 L3 问题面板：FProblems 是 store 的过滤/排序投影（借用 store）；
      FProbOpen/FProbSel 是页控瞬态；过滤集合归模型。面板不给行缓存留
      stale 探针：开/关都整页失效（模态覆盖过的行必须重绘）。 }
    FProblems: TEditorProblems;
    FProbOpen: Boolean;
    FProbSel: Integer;
    { T7.4 L1：git 工作区 diff 的逐行标记（装配点推入；空 = 无标记）。
      FGitStyles 按 egmAdded/Modified/Deleted 取 Ok/Warn/Err 主题色。 }
    FGitMarks: TEditorGitMarks;
    FGitStyles: array[0..3] of TStyle;
    FFrameMatch: Boolean;
    FMatchOpenRow, FMatchOpenOfs, FMatchCloseRow, FMatchCloseOfs: Integer;
    { E3-T5 鼠标面：gutter 宽（最近一帧渲染口径，列寻址减它）+ 拖拽锚
      （按下时 caret 字节）+ 拖拽中标志；复制出口由会话注入。 }
    FGutW, FDragAnchor: Integer;
    FDragging: Boolean;
    { T4.2：本页左键按下态——只有正文按下才置位；左键释放单点收口据此
      决定是否清拖拽/自滚态并记 SessionClickUp，避免栏/弹层/页外吞 up
      后留下泄漏态或污染连击窗口。 }
    FLeftDown: Boolean;
    { T4.2：连击装配（SessionClickDown 单源；与消息面 S13b 同形，
      编辑页自持实例、互不干扰）+ 拖选自滚装订态（pointer-move 只写
      方向/速度/指针列，tick 只读不写，CONTRACT §76）。 }
    FClick: TSessionClick;
    FAutoDir, FAutoSpeed, FAutoX: Integer;
    FCopy: TEditorCopyFn;
    FPasteRead: TEditorPasteReadFn;     { T4.3：系统剪贴板读注入 }
    { T4.6 导航态（会话级单例持有，跨文件 Open/Close 存活；纯数据层为
      `editor.navstate`，键语法为 `editor.navkey`）。FNavigateByte >= 0 时
      表示本次 Open 成功后要恢复的光标字节（跨文件跳转经 efFileOpen 重入）。 }
    FNav: TEditorNavState;
    FNavPending: TEditorNavPending;
    FNavigateByte: Integer;
    { T6.3 L4b：跨文件跳转的待决**行列**（LSP 0-based）。跨文件时目标文件尚未
      打开，无法预先换算字节，故存行列；Open 成功后用 `ResolveDiagPosition`
      换成本文件字节再 MoveTo（与同文件跳转同一换算单源）。FNavigateLine < 0
      = 未设定。 }
    FNavigateLine: Integer;
    FNavigateChar: Integer;
    { T6.2 L4：LSP 编辑增量回调（页控只造 TEditorLspChange，端口在装配层）。
      FDocVersion 随每次真实编辑单调 +1；Open/Close 归零。 }
    FLspEditHook: TEditorLspEditFn;
    FDocVersion: Int64;
    function BufferClock: Int64;
    procedure ConfigureBuffer(AEd: TEditorFile);
    procedure SyncBufferDirty;
    procedure ResetBufferTransients;
    function DetachBufferFile(AIndex: Integer; AFree: Boolean): Boolean;
    function TabStripText(AWidth: Integer): string;
    procedure SyncBufferStates;
    procedure RestoreBuffersFromNav;
    procedure OnEdEdit(const ASpan: TEditorEditSpan);
    { 单行绘制：行服务 RenderLine（底色铺满 + token 分色 + 选区反色 +
      E3-T8 行装饰）+ gutter + 光标块。R27：AStartByte = 行体绝对起始字节
      （选区投影坐标）；AIsCursorRow 时 ACursorByte = 光标离屏局部字节
      （经 RowDisplayColP 定位，非 core 列）。AGutW = 行号栏宽（0 = 无栏）。 }
    procedure PaintLine(ABuf: TBuffer; ARow, AX, AWidth, AGutW, ALine,
      AStartByte, ACursorByte, AColOff: Integer;
      const AView: TEditorVisualRow; AIsCursorRow: Boolean);
    procedure PaintCaretAt(ABuf: TBuffer; ARow, LBodyX, LBodyW, LLen,
      AColOff, ACursorByte: Integer; LP: PAnsiChar;
      AByteFrom, AByteTo, AMapCol: Integer; ALastSeg: Boolean);
    { T6.4 L2：inlay 虚拟文本叠加（行尾提示列，不移位正文）。 }
    procedure PaintInlayOverlay(ABuf: TBuffer; ARow, ABodyX, ABodyW,
      ALine: Integer; const AView: TEditorVisualRow);
    { gutter：底色铺满（当前行 tint 贯穿）+ 右对齐行号（暗色；当前行主色）
      + E3-T8 变更标记（末列）。无分配十进制（栈缓冲）。 }
    procedure PaintGutter(ABuf: TBuffer; ARow, AX, AGutW, ALine: Integer;
      const ABase: TStyle; AIsCursorRow, AChanged: Boolean;
      AFoldMark: TFoldMark);
    { E3-T8 命中/括号 run 构建（行视图整段单位）：命中按半开字节区间与本
      视觉段求交 → 绝对显示列区间（裁剪到可见列窗），当前命中给出 run 下标；
      括号匹配只画本行的配对端（各 1 列）。 }
    function BuildHitRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom,
      AByteTo, AColFrom, AColOff, ABodyW: Integer): Integer;
    function BuildMatchRuns(ALine, ALen, AByteFrom, AByteTo, AColFrom,
      AColOff, ABodyW: Integer; AP: PAnsiChar): Integer;
    { T6.2 L2 诊断：位置换算回调（IInputEditor 行表；store 只收回调）+
      本视觉段诊断下划线 run 构建（字节区间 → 绝对显示列区间）。 }
    function ResolveDiagPosition(ALine, ACharacter: Integer): Int64;
    { T6.4 L1：行内 UTF-16 列 → 字节（语义 token 换算用同一单源）。 }
    function SemanticColOf(ALine, AUtf16Col: Integer): Integer;
    function BuildDiagRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom,
      AByteTo, AColFrom, AColOff, ABodyW: Integer): Integer;
    { T6.2 L3 问题面板：模态键路（面板开时全吞）、选中跳转、F8 循环、
      绘制（模型快照 + view 纯绘制）。 }
    function ProblemsKey(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect): Integer;
    function ProblemJumpIndex(AIndex: Integer;
      out AEffects: array of TTuiEffect): Boolean;
    function ProblemStep(ADelta: Integer;
      out AEffects: array of TTuiEffect): Boolean;
    procedure ProblemRender(ABuf: TBuffer; const ALayout: TSessionLayout);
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
    { R882 T0.3：终端粘贴按焦点路由（栏开时写当前字段，不落正文）。
      True = 已被栏消费；False = 栏关，调用方走正文粘贴。 }
    function BarPasteText(const AText: string): Boolean;
    { 行服务 token 供词：升级面前沿内真分词 / 前沿外首屏行级（render 单源）。 }
    procedure RowTokensInto(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
      AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer;
      out ANeeded: Integer);
    { E4：样式派生与 tab 填充串重建（构造 + SetOptions 唯一写点）。 }
    procedure ApplyOptionStyles;
    procedure RebuildTabFill;
    { E5 补全弹层键路/状态机：Close 只清在场态（抑制词保留）；Open 建源
      快照（AManual 允许空前缀在任何位置插入）；Refresh 只在内容世代变化
      后按前缀延伸过滤源快照，前缀缩短/换 token 时重扫；AfterEdit 是
      编辑器吞键后的唯一自动触发点。 }
    procedure CompClose;
    procedure SyncCompletionIndex;
    function CompTokenFromLine(out AText: string; out AStart: Integer): Boolean;
    procedure CompOpen(const APrefix: string; AManual: Boolean);
    procedure CompRefresh(const APrefix: string);
    procedure CompAfterEdit;
    function CompKey(const AEv: TKeyEvent): Boolean;
    procedure CompAccept;
    procedure CompMove(ADelta: Integer; AWrap: Boolean);
    { E5 弹层渲染：贴 caret 下方（空间不足翻上方），宽 ≤60 / 可见行 ≤8；
      行 = label + detail 两列，溢出走 modal 滚动数学（ModalListTop/Thumb）。 }
    procedure CompRender(ABuf: TBuffer; const ALayout: TSessionLayout;
      ARows, LGutW: Integer);
    procedure OutlineBuildRows;
    function RenameVersionOf(const APath: string): Int64;
    function RenameTextOf(const APath: string): string;
    procedure BuildRenameRows;
    { T6.3 L3b：hover 浮层绘制（贴 FCompCaretX/Y 锚点；与补全同坐标系）。
      只在 FHoverState.Active 且内容可见时画；不参与布局、不占行。 }
    procedure HoverRenderOverlay(ABuf: TBuffer;
      const ALayout: TSessionLayout);
    { T6.3 L3c：signature 浮层绘制（同锚点，hover 显示时不叠）。 }
    procedure SignatureRenderOverlay(ABuf: TBuffer;
      const ALayout: TSessionLayout);
    { E5 参数提示（页脚）：caret 在未闭合 '(' 内 → `Name(params) · i/n`；
      无声明/无上下文返回空串（页脚继续走撤销/空闲提示）。 }
    function SignatureHint: string;
    { T4.6 导航键路：在 `FEd.KeyOp` 之前拦截（Alt+R/M/G 前缀与
      Ctrl+O/I 在页控层消费；Alt 不产生可打印字符，不与正文输入冲突）。
      返回 -1 = 未消费（交回正常键路），≥0 = 已消费且为写出的 effect 数。 }
    function NavKey(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect): Integer;
    { 目标落点单源：同文件直接 MoveTo（钳到 ByteLen），跨文件发 efFileOpen
      + 待恢复字节（Open 成功后消费）。mark 跳与 Ctrl+O/I 共用。 }
    procedure NavGoTo(const APath: string; AByte: Integer;
      out AEffects: array of TTuiEffect);
  public
    constructor Create(const ATheme: TSessionTheme);
    { P2-165 热切换：装饰/光标/ gutter 等派生样式全部重算（ApplyOptionStyles
      是构造 + SetOptions 的唯一写点，主题换装复用同一路径）。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { T6.3 L2b：LSP 补全接线（纯转发，不做第二套匹配/弹层）。
      UTF-16 position 与能力解析都在 loop 层做（loop 合法 uses lsp.bridge，
      session 层不拉 L4 语义桥），本页只收「已构造好的能力集 / params」。 }
    procedure CompLspSetPort(const APort: IEditorLspPort);
    { 审查（2026-11-30，editor 批次2 high-1 的另一半）：**响应轮询必须走
      发请求的那个协调器**。`TEditorLspRequests.TryTakeResponse` 是**破坏性
      取出**，同一端口上两个实例同时消费会让其中一个永远拿不到响应。
      页控是发请求方，故 loop 必须委派到这里，而不是自己持有另一个实例。 }
    function CompLspPoll(ACurrentPos, ACurrentDocVersion: Int64;
      AValidateStale: Boolean;
      out AResults: TEditorLspResultArray): Integer;
    { 能力门读数（同一实例，故与真实发请求的那个门一致）。 }
    function CompLspIsEnabled(AFeature: TEditorLspFeature): Boolean;
    procedure CompLspSetCapabilities(const ACaps: TEditorLspCapabilities;
      const AInitResultJson: string);
    procedure CompLspSetParamsHook(AHook: TEditorCompLspParamsFn);
    { T6.3 L2b：caret 三元只读口（loop 构造 params 用；避免把 bridge 的
      UTF-16 换算拉进 session 层）。行列 0-based，前缀为该行到 caret 的文本。 }
    procedure CompLspCaret(out ARow, ACol: Integer; out ALinePrefix: string;
      out AByte: Int64);
    function CompLspTriggerOf(const APrefix: string): Boolean;
    procedure CompLspStart(const APrefix: string; AManual: Boolean);
    procedure CompLspApply(const AResult: TEditorLspResult);
    procedure CompLspCancel;
    function CompLspActive: Boolean;
    { T6.3 L2b 门测只读探针（未开面走安全缺省；不参与渲染）。 }
    procedure CompProbeOpen(const APrefix: string);
    procedure CompProbeClose;
    { 门测探针：走一次编辑器吞键后的自动触发路径（triggerCharacters 通路）。 }
    procedure CompProbeAfterEdit;
    function CompOpenState: Boolean;
    function CompItemCount: Integer;
    function CompItemText(AIndex: Integer): string;
    function CompLspPendingId: Int64;
    function CompLspStaleCount: Integer;
    function CompLspAppliedCount: Integer;
    function CompLspErrorCount: Integer;
    function CaretByteProbe: Int64;
    { T6.3 L3b：hover 浮层接线（与补全同一套：能力门 → 请求 → 有界泵 →
      解析叶 → 绘制叶；页控只持显示态，不持时钟也不碰 JSON）。 }
    procedure HoverStart(const AParamsJson: string);
    procedure HoverApply(const AResult: TEditorLspResult);
    procedure HoverClose;
    function HoverActive: Boolean;
    { 绘制：由帧渲染在编辑面之上调用（AArea = 编辑面可用矩形）。
      未显示/空内容 → False（不画、零开销）。 }
    function HoverRender(ABuf: TBuffer; const AArea: TRect;
      AAnchorX, AAnchorY: Integer; const ATheme: TSessionTheme): Boolean;    { 门测只读探针。 }
    function HoverLineCount: Integer;
    function HoverLine(AIndex: Integer): string;
    function HoverStaleCount: Integer;
    function HoverAppliedCount: Integer;
    function HoverErrorCount: Integer;
    { T6.3 L3c：signature 接线。上下文闸在本层（页控持有 `EditorSignature-
      Context` 单源）：不在 `(` 内就不发请求。结果优先于本地 `SignatureHint`，
      本地仍在无 LSP 结果时兜底——不替换、只增强。 }
    procedure SignatureLspStart(const AParamsJson: string);
    procedure SignatureLspApply(const AResult: TEditorLspResult);
    procedure SignatureLspClose;
    function SignatureLspActive: Boolean;
    { 当前该显示的签名文（LSP 优先，本地回退）；页脚与浮层共用此单源。 }
    function SignatureText: string;
    { 绘制 signature 浮层（caret 下方优先）。未显示 → False。 }
    function SignatureRender(ABuf: TBuffer; const AArea: TRect;
      AAnchorX, AAnchorY: Integer; const ATheme: TSessionTheme): Boolean;
    { 门测只读探针。 }
    function SignatureLspVisible: Boolean;
    function SignatureLspStaleCount: Integer;
    function SignatureLspAppliedCount: Integer;
    function SignatureLspErrorCount: Integer;
    { T6.3 L4b：definition 跳转（gd）。结果换算到字节后走既有 `NavGoTo`
      （同文件 MoveTo / 跨文件 efFileOpen + 位置恢复），不造第二套跳转。
      AEffects 是页面既有的 effect 输出（与问题面板跳转同形）。 }
    procedure DefinitionStart(const AParamsJson: string);
    procedure DefinitionApply(const AResult: TEditorLspResult;
      out AEffects: array of TTuiEffect);
    function DefinitionStaleCount: Integer;
    function DefinitionErrorCount: Integer;
    { T6.3 L4b：references 列表（gr）。列表态由本层持，绘制复用问题面板
      同形的 modal 几何；Enter 跳转走 `ReferenceJump`。 }
    procedure ReferencesStart(const AParamsJson: string);
    procedure ReferencesApply(const AResult: TEditorLspResult);
    procedure ReferencesClose;
    function ReferencesActive: Boolean;
    function ReferenceCount: Integer;
    function ReferenceText(AIndex: Integer): string;
    function ReferenceJump(AIndex: Integer;
      out AEffects: array of TTuiEffect): Boolean;
    procedure ReferenceMove(ADelta: Integer);
    function ReferenceSelected: Integer;
    function ReferencesStaleCount: Integer;
    function ReferencesErrorCount: Integer;
    { T6.3 L7b：outline/breadcrumb 接线。`elfDocumentSymbol` 在 T6.0 能力
      位图无位（§94 裁决），由调用方 `EnableDocumentSymbol` 显式使能。 }
    procedure EnableDocumentSymbol;
    procedure OutlineStart(const AParamsJson: string);
    procedure OutlineApply(const AResult: TEditorLspResult);
    procedure OutlineClose;
    function OutlineActive: Boolean;
    function OutlineCount: Integer;
    function OutlineText(AIndex: Integer): string;
    function OutlineJump(AIndex: Integer;
      out AEffects: array of TTuiEffect): Boolean;
    procedure OutlineMove(ADelta: Integer);
    procedure OutlineFilterKey(ACh: Char);
    function OutlineFilterText: string;
    function OutlineSelected: Integer;
    function OutlineStaleCount: Integer;
    function OutlineErrorCount: Integer;
    function BreadcrumbText: string;
    { T6.3 L5b：rename 预览接线。`RenameStart` 只负责发请求（newName 由命令
      面板给）；`RenameApply` 走叶的版本门，冲突则零副作用；`RenameConfirm`
      只对**当前文件**应用 edits（逆序，单次 ReplaceContent = 单撤销步）。 }
    procedure RenameStart(const AParamsJson, ANewName: string);
    procedure RenameApply(const AResult: TEditorLspResult);
    procedure RenameClose;
    function RenameActive: Boolean;
    function RenameCount: Integer;
    function RenameText(AIndex: Integer): string;
    function RenameTitle: string;
    function RenameSelected: Integer;
    procedure RenameMove(ADelta: Integer);
    function RenameConfirm: Boolean;
    function RenameStaleCount: Integer;
    function RenameErrorCount: Integer;
    function RenameAppliedEditCount: Integer;
    { T6.3 L6b：code action 选单。apply(edit 形) 复用 rename 的提案通道；
      command 形只提示不执行（叶已给出原因）。 }
    procedure ActionStart(const AParamsJson: string);
    procedure ActionApply(const AResult: TEditorLspResult);
    procedure ActionClose;
    function ActionActive: Boolean;
    function ActionCount: Integer;
    function ActionText(AIndex: Integer): string;
    function ActionSelected: Integer;
    procedure ActionMove(ADelta: Integer);
    function ActionIsOrganizeImports(AIndex: Integer): Boolean;
    { 应用选中 action：edit 形 → 解析提案（复用 rename 预览）；command 形 → 提示。
      返回 True = 提案已就绪（调用方随后按 rename 面板确认）。 }
    function ActionApplySelected: Boolean;
    function ActionStaleCount: Integer;
    function ActionErrorCount: Integer;
    { T6.3 L6b：被明确拒绝的应用次数（command 形）——可观测，不静默。 }
    function ActionRefusedCount: Integer;
    { T6.3 L6b：格式化。一次 ReplaceContent（单撤销步）；失败/无改动零副作用。 }
    procedure FormatStart(const AParamsJson: string);
    procedure FormatApply(const AResult: TEditorLspResult);
    function FormatStaleCount: Integer;
    function FormatErrorCount: Integer;
    function FormatAppliedCount: Integer;
    { 本地命令：去尾空格（选区/全文件，一次事务可撤销）。返回改动行数。 }
    function TrimTrailingWhitespace: Integer;
    { 门测探针：当前 buffer 全文（确认应用后校验内容）。 }
    function ContentProbe: string;
    { T6.4 L1：语义/inlay 接线（默认关 + 能力门 + 单槽响应）。 }
    procedure SemanticSetEnabled(AValue: Boolean);
    function SemanticEnabled: Boolean;
    procedure SemanticStart(const AParamsJson: string);
    procedure SemanticApply(const AResult: TEditorLspResult);
    procedure InlayStart(const AParamsJson: string);
    procedure InlayApply(const AResult: TEditorLspResult);
    procedure SemanticClose;
    function SemanticTokenCount: Integer;
    function InlayCount: Integer;
    function SemanticAppliedCount: Integer;
    function InlayAppliedCount: Integer;
    function SemanticStaleCount: Integer;
    function SemanticErrorCount: Integer;
    { 门测探针：某行语义 token 条数（经 AColOfLine 换算）。 }
    function SemanticLineCount(ALine: Integer): Integer;
    { 门测探针：首个语义 token 的 kind（验 legend 分级是否生效）。 }
    function SemanticFirstKind: Int64;
    { T6.3 B2：命令面板/装配侧查询已注入的请求参数构造口（零新通道，
      复用补全/跳转共用的 FCompLspParamsFn 单源）。 }
    function CompParamsAvailable: Boolean;
    function CompParamsFor(const APrefix: string; AManual: Boolean): string;
    { 门测探针：模拟「提案解析后、确认前」发生了一次编辑——FDocVersion 递增
      （生产路径由 OnEdEdit 在注入 hook 时递增，这里不依赖 hook）。 }
    procedure BumpDocVersionProbe;
    { 门测探针：把 caret 移到 (ARow, ACol)（0-based）。 }
    procedure CaretMoveProbe(ARow, ACol: Integer);
    { 门测探针：待决跨文件跳转的行（-1 = 无）。用来区分「记录了行列」与
      「只用字节 0 打开」——后者会停在文首，是真实缺陷。 }
    function PendingNavLine: Integer;
    { 门测探针：设一个待决跨文件跳转（模拟 DefinitionApply 跨文件分支）。 }
    procedure SetPendingNavProbe(ALine, AChar: Integer);

    { 打开：verdict 门 + 归一 + 建面（超帽/二进制/坏编码/IO 四拒不建面，
      AFailNote 出拒绝行文）。成功返回 True（AFailNote 为空）。
      文本由 loop 经窄口读回注入——本单元不读盘（§31）。 }
    function Open(const APath, AText: string; AStatus: TuiFileReadStatus;
      AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string;
      out AFailNote: string): Boolean;
    procedure Close;
    function Active: Boolean;
    { T4.6 会话持久化：导航态 JSON 出口/回灌入口（会话持有 persist 目录键；
      纯序列化在 `editor.navstate`，本面只转存，不碰 IO）。 }
    function NavStateJson: string;
    procedure NavStateRestore(const AJson: string);
    { T4.6 门测读口：当前待决态 / jumplist 条数。 }
    function NavPending: TEditorNavPending;
    function NavJumpCount: Integer;
    { R882 T0.1：编辑页是否有活动选区（Ctrl+C 退出闸的事实源之一）。
      文件未开/已关时恒 False。 }
    function HasSelection: Boolean;
    function HighlightActive: Boolean;
    function Ed: TEditorFile;
    { T6.2 L2 诊断面：打开/切换文档后由装配点绑定该文件对应的 LSP URI（空 =
      未绑定，诊断不显示）。publish 只消费绑定 URI 的组，字节换算走当前
      IInputEditor 行表；Clear 只清绑定 URI。 }
    procedure SetDiagnosticUri(const AUri: string);
    function DiagnosticUri: string;
    function ApplyDiagnosticPublish(const AParamsJson: string): Boolean;
    procedure ClearDiagnostics;
    function DiagnosticSignAt(ALine: Integer;
      out ASeverity: TEditorDiagnosticSeverity): Boolean;
    { 诊断 store 读口（会话/问题面板；per-URI 全量）。 }
    function Diagnostics: TEditorDiagnosticStore;
    { T7.4 L1：git 工作区 diff 标记。装配点在开面/保存/外编后推入；
      空 hunk 或 git 不可用 = 清空（gutter 回落到变更标记）。 }
    procedure SetGitMarks(const AHunks: TEditorGitHunkArray);
    procedure ClearGitMarks;
    function GitMarkedRows: Integer;
    { T6.2 L4：编辑增量钩子（装配点一次注入；nil = 未启用，零开销）。 }
    procedure SetLspEditHook(AHook: TEditorLspEditFn);
    function LspEditHook: TEditorLspEditFn;
    function DocVersion: Int64;
    { T6.2 L3 问题面板公开面：面板开合/过滤/选中/跳转。面板开时键路全吞
      （模态）；关闭态 F8/Shift+F8 循环跳转，Alt+P / Ctrl+Shift+M 开合。 }
    function ProblemsOpen: Boolean;
    procedure OpenProblems;
    procedure CloseProblems;
    procedure ToggleProblems;
    function Problems: TEditorProblems;
    function ProblemCount: Integer;
    function ProblemTotal: Integer;
    function ProblemSelected: Integer;
    procedure SetProblemFilter(AMask: TEditorProblemSeverities);
    function ProblemFilter: TEditorProblemSeverities;
    { T4.8：终端能力键位表（loop.OnInit 启动注入一次；转发到 FEd） }
    procedure SetKeyTable(ATable: TEditorKeyTable);
    function KeyTable: TEditorKeyTable;

    { T5.3 多缓冲公共面（页测/会话直驱）。 }
    procedure SetBufferReadHook(AHook: TEditorBufferReadFn);
    function BufferCount: Integer;
    function ActiveBufferIndex: Integer;
    function SwitchBuffer(AIndex: Integer): Boolean;
    function SwitchNextBuffer: Boolean;
    function SwitchPrevBuffer: Boolean;
    function CloseActiveBuffer(AForce: Boolean): Boolean;
    { T7.1 多文件补丁：按页内缓冲读路径/正文/每文件版本；不改前台。 }
    function BufferPathAt(AIndex: Integer): string;
    function BufferContentAt(AIndex: Integer): string;
    function BufferDocVersionAt(AIndex: Integer): Int64;
    function BufferReadOnlyAt(AIndex: Integer): Boolean;
    function FindBuffer(const APath: string): Integer;
    { E3-T7 外部变更提示（loop 指纹泵命中时置位）：页头尾注 `外部已变更
      F5 安全合并`；成功开面/保存完成即清（本页只持状态，检测在 loop）。 }
    procedure NoteExternalChange(AChanged: Boolean);
    function ExternalChanged: Boolean;
    { E3-T7 撤销可用性（core `UndoBytes` 透传；页脚变体的判据面）。 }
    function UndoBytes: Int64;
    { E3-T5 剪贴板单源：会话注入唯一系统复制出口（nil = 只走 core 内建）。 }
    procedure SetCopyHook(AHook: TEditorCopyFn);
    { T4.3：系统剪贴板读注入（会话装配点一次注入；门测注入假剪贴板） }
    procedure SetPasteReadHook(AHook: TEditorPasteReadFn);
    { T4.3：统一读入口——系统优先、内建兜底、纯判据单源。返回 False =
      两路皆空（调用方据此落 hint，不静默）。 }
    function ReadPasteText(out AText: string): Boolean;
    { E4 编辑器可定制层：装配点一次灌入解析终值（launch 在会话创建后、任何
      开面之前调用）。钳制/颜色校验已在上游完成；本口只落值、重派样式、
      刷新 tab 显示宽单源，并对已开面套用 wrap/scrolloff/行帽（启动期恒未
      开面，此处只为门测与将来热切面自足）。 }
    procedure SetOptions(const AOpts: TTuiEditorOptions);
    { E3-T5 鼠标面（编辑页在场时右栏整块归本页）：左键按下落 caret 并记
      拖拽锚、左键拖动 = 锚→点选区、滚轮 = 页滚 kEditorWheelRows 行；
      头/脚行只吞不落点。带外返回 False（调用方照旧）。 }
    function FoldHash: string;
    procedure FoldRestore;
    procedure FoldPersist;
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer): Boolean; overload;
    { T4.2：ANowMs 显式透传版（TuiSession.ApplyMouse/Effect 从 loop 的
      Int64(ElapsedMs) 传入；门测可给确定性时间）。旧 4 参委托本版 +
      GetTickCount64，既有调用点零改。 }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64): Boolean; overload;
    { T4.2：完整版（+ 修饰键，Shift 扩选判据）。5 参版委托本版 + []。
      会话转发从 Ev.Mouse.Modifiers 透传；门测可直接给 [kmShift]。 }
    function ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64;
      const AModifiers: TKeyModifiers): Boolean; overload;

    { T4.2 拖选自滚：pointer-move 只装订方向/速度与指针列；tick 只读
      这些值、先滚再用存下的指针列重命中选区头（grok/pointerctl 同序，
      方向速度不回写以避免边界自激）。会话 TickAutoScroll 单源调用。 }
    function AutoScrollActive: Boolean;
    function TickAutoScroll: Boolean;

    { E3-T2 栏状态读口（门测 + 会话探针）：栏型 / 字段焦点 / 当前栏文
      （含命中计数；行文优先；未渲染过时按不裁剪构造）。 }
    function BarKind: TEditorBarKind;
    { T4.1 装配私有面：flags 重扫 / 模型→旧字段投影 }
    procedure ResearchFind;
    procedure SyncBarFields;
    function BarField: Integer;
    function BarText: string;

    { E5 补全弹层读口（门测 + 会话探针）：是否在场 / 当前选中候选文本 /
      候选条数（过滤结果）。 }
    function CompletionOpen: Boolean;
    function CompletionText: string;
    function CompletionCount: Integer;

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
var
  LSemN, LI, LSyntaxN: Integer;
begin
  { AGen = 行服务 token 世代（内容键已含行体/语言）；升级面取词按行号 +
    前沿判据，上下文由 PaintLine 在调用边界设置。 }
  EditorTokensInto(FEd.Highlight, FTokLine, FTokFrontier, AP, ALen, ALang,
    AOut, ACap, ANeeded);
  { T6.4 L1：语义 token **覆盖**语法 token。默认关/能力未声明/帧为空 →
    直接早退（关闭零开销，不进这段分支）。语义优先：命中同一行时把语义
    span 追加在语法 span 之后，由行服务按序绘制后者覆盖前者；未覆盖区间
    仍保留语法 token（回退），满足卡片「语义/语法一致」。 }
  if (not FSemanticsOn) or (FSemanticFrame.Count = 0) then
    Exit;
  if FCompLsp = nil then
    Exit;
  if (not FCompLsp.IsEnabled(elfSemanticTokens)) then
    Exit;
  if (FTokLine < 0) or (ACap <= 0) or (AOut = nil) then
    Exit;
  EditorLspSemanticTokensOfLine(FSemanticFrame, FTokLine, ALen,
    @SemanticColOf, nil, 0, LSemN);
  if LSemN = 0 then
    Exit;                              { 该行无语义 token → 全用语法 }
  { 记录语法条数，语义追加在其后；总需求 = 语法 + 语义。 }
  LSyntaxN := ANeeded;
  if LSyntaxN > ACap then
    LSyntaxN := ACap;                { 语法本身已溢出：只报总需求，不写 }
  ANeeded := ANeeded + LSemN;        { 让行服务按真实总数扩容重取 }
  if LSyntaxN < ACap then
    EditorLspSemanticTokensOfLine(FSemanticFrame, FTokLine, ALen,
      @SemanticColOf,
      PTuiTokenSpan(PByte(AOut) + SizeOf(TTuiTokenSpan) * LSyntaxN),
      ACap - LSyntaxN, LI);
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
  FEd.SetEditNotify(@OnEdEdit);        { T6.2 L4：统一编辑事件单写点 }
  FRect := TRect.Make(0, 0, 0, 0);
  FLastRect := TRect.Make(0, 0, 0, 0);
  FBlockDirty := True;
  FRowService := TRowRenderService.Create(@RowTokensInto);
  FCompIndex := TCompletionIndex.Create;
  EditorNavStateInit(FNav);
  FNavPending := npNone;
  FNavigateByte := -1;
  FNavigateLine := -1;
  FNavigateChar := -1;
  FLspEditHook := nil;
  FDocVersion := 0;
  FCompIndexRev := -1;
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
  FHeadCrumb := '';
  FExternalChanged := False;
  FSaveHint := '';
  FSaveHintTok := -1;
  FHeadDirty := fdsClean;
  FFootCache := '';
  FFootNote := '';
  FFootWidth := -1;
  FBarModel.Init;
  FBarKind := ebkNone;
  FBarField := 0;
  FBarQuery := '';
  FBarReplace := '';
  FBarGoto := '';
  FBarNote := '';
  FBarWhole := False;
  FBarWidth := 0;
  FCompOpen := False;
  { E5 自动弹层开关（env 单源，构造读一次）：默认开，`0` 关。 }
  FCompAuto := GetEnv('CODE888_TUI_EDIT_COMPLETE_AUTO') <> '0';
  FCompSource := nil;
  FCompItems := nil;
  FCompSel := 0;
  FCompStart := 0;
  FCompLen := 0;
  FCompPrefix := '';
  FCompSuppress := '';
  FCompRev := -1;
  FCompCaretX := 0;
  FCompCaretY := 0;
  FCompBoxX := 0;
  FCompBoxY := 0;
  FCompBoxW := 0;
  FCompBoxH := 0;
  FCompVis := 0;
  FCompTop := 0;
  { T6.3 L2b：LSP 补全接线初始态（null 端口 = 能力门全关、零请求、零开销；
    真端口与能力由 loop 在开面后注入）。 }
  FCompLsp := TEditorLspRequests.Create(
    TEditorLspNullPort.Create as IEditorLspPort);
  FCompLspInitJson := '';
  FCompLspTriggerOk := False;
  FCompLspWanted := False;
  FCompLspRequested := False;
  FCompLspStale := 0;
  FCompLspApplied := 0;
  FCompLspError := 0;
  FCompLspParamsFn := nil;
  { T6.3 L3b：hover 状态模型（构造即空、零计数）。 }
  FHoverState := TEditorHoverState.Create;
  { T6.3 L3c：signature 初始态（未显示、零计数）。 }
  FSigState := TEditorSignatureState.Create;
  { T6.3 L4b / T3.2 L3：definition 计数 + references 状态模型。 }
  FDefStale := 0;
  FDefError := 0;
  FRefState := TEditorReferenceState.Create;
  { T6.3 L7b：outline/breadcrumb 初始态。 }
  FOutlineOn := False;
  FOutlineTree.Nodes := nil;
  FOutlineTree.Roots := nil;
  FOutlineTree.Count := 0;
  FOutlineTree.Truncated := False;
  FOutlineTree.FlatOnly := False;
  FOutlineRows := nil;
  FOutlineView := nil;
  FOutlineSel := 0;
  FOutlineFilter := '';
  FOutlineStale := 0;
  FOutlineError := 0;
  FOutlineReqPos := -1;
  FOutlineReqVersion := -1;
  { T6.3 L5b：rename 预览初始态。 }
  FRenameOn := False;
  FRenameProposal.Files := nil;
  FRenameProposal.FileCount := 0;
  FRenameProposal.EditCount := 0;
  FRenameProposal.Conflict := elcNone;
  FRenameProposal.ConflictPath := '';
  FRenameProposal.ConflictDetail := '';
  FRenameRows := nil;
  FRenameSel := 0;
  FRenameApplied := 0;
  FRenameStale := 0;
  FRenameError := 0;
  FRenameReqPos := -1;
  FRenameReqVersion := -1;
  FRenameParseVersion := -1;
  FRenameNewName := '';
  { T6.3 L6b：code action / format 初始态。 }
  FActionOn := False;
  FActionList.Items := nil;
  FActionList.Count := 0;
  FActionList.Truncated := False;
  FActionList.Malformed := False;
  FActionRows := nil;
  FActionSel := 0;
  FActionStale := 0;
  FActionError := 0;
  FActionRefused := 0;
  FActionReqVersion := -1;
  FFormatStale := 0;
  FFormatError := 0;
  FFormatApplied := 0;
  FFormatReqVersion := -1;
  { T6.4 L1：默认关（env CODE888_TUI_LSP_SEMANTICS=1 才开）。关闭时
    RowTokensInto 早退，零解析/零绘制开销。 }
  FSemanticsOn := GetEnv('CODE888_TUI_LSP_SEMANTICS') = '1';
  FSemanticFrame.Tokens := nil;
  FSemanticFrame.Count := 0;
  FSemanticFrame.ResultId := '';
  FSemanticFrame.Data := nil;
  FSemanticFrame.LegendNames := nil;
  FSemanticFrame.Truncated := False;
  FSemanticFrame.Malformed := False;
  FInlayHints := nil;
  FSemanticApplied := 0;
  FInlayApplied := 0;
  FSemanticStale := 0;
  FSemanticError := 0;
  FSemanticReqVersion := -1;
  FInlayReqVersion := -1;
  FSigRev := -1;
  FSigCaret := -1;
  FSigHint := '';
  FSigParamsRev := -1;
  FSigParamsName := '';
  FSigParamsText := '';
  FFrameHits := nil;
  FFrameHitCount := 0;
  FFrameHitCur := -1;
  FOpts := EditorOptionsDefault;
  FBuffers := TEditorBufferList.Create;
  FPageKeyTable := ektFallback;
  FBufferClock := 0;
  FTabCloseArmed := False;
  FRestoringBuffers := False;
  ConfigureBuffer(FEd);
  ApplyOptionStyles;
  FHitRuns := nil;
  FMatchRuns := nil;
  { T6.2 L2：诊断 store 构造即建；URI 在开面后由装配点绑定。 }
  FDiag := TEditorDiagnosticStore.Create;
  FDiagUri := '';
  FDiagRuns := nil;
  FDiagSpans := nil;
  { T6.2 L3：问题列表借用 store；过滤全开，首次读取才重建。 }
  FProblems := TEditorProblems.Create(FDiag);
  FProbOpen := False;
  FProbSel := 0;
  FGitMarks := TEditorGitMarks.Create;
  FFrameMatch := False;
  FMatchOpenRow := -1;
  FMatchOpenOfs := 0;
  FMatchCloseRow := -1;
  FMatchCloseOfs := 0;
  { E3-T8 装饰开关（env 单源，构造读一次）：缩进参考线默认开（可
    CODE888_TUI_EDITOR_GUIDES=0 关）；空白点默认关（CODE888_TUI_EDITOR_WHITESPACE=1 开）。 }
  FGuidesOn := GetEnv('CODE888_TUI_EDITOR_GUIDES') <> '0';
  FWhitespaceOn := GetEnv('CODE888_TUI_EDITOR_WHITESPACE') = '1';
  FGutW := 0;
  FDragAnchor := 0;
  FDragging := False;
  FLeftDown := False;
  SessionClickInit(FClick);
  FAutoDir := 0;
  FAutoSpeed := 0;
  FAutoX := 0;
  FCopy := nil;
  FPasteRead := nil;
  RebuildTabFill;
end;

{ 样式派生（构造 + SetOptions 唯一写点）：默认路径逐字段等于 E3 主题派生；
  颜色覆写只改对应字段，不动其它视觉位。 }
procedure TEditorPageCtl.ApplyOptionStyles;
begin
  FDecorStyle := TuiRowDecorStyleFor(FTheme);
  FCurrentRowStyle := FDecorStyle.CurrentRow;
  if FOpts.HasCursorLineBg then
  begin
    FCurrentRowStyle := FCurrentRowStyle.WithBg(FOpts.CursorLineBg);
    FDecorStyle.CurrentRow := FCurrentRowStyle;
  end;
  if FOpts.CursorLine then
    FCaretBlockStyle := TuiRowInvertStyle(FDecorStyle.CurrentRow)
  else
    { 无行 tint 时用「文本色反显」（fg=主题底、bg=文本色），与行内 token 色
      区分仍清楚；不依赖终端 reverse 属性。 }
    FCaretBlockStyle := StyleFgBg(FTheme.Bg, FTheme.Text);
  FGutterStyle := ThemeStyleDim(FTheme);
  if FOpts.HasGutterFg then
    FGutterStyle := FGutterStyle.WithFg(FOpts.GutterFg);
  FGutterCurrentStyle := ThemeStylePrimary(FTheme);
  if FOpts.HasGutterCurrentFg then
    FGutterCurrentStyle := FGutterCurrentStyle.WithFg(FOpts.GutterCurrentFg);
  FSignStyle := ThemeStyleChangeMark(FTheme);
  if FOpts.HasSignFg then
    FSignStyle := FSignStyle.WithFg(FOpts.SignFg);
  { T6.2 L2：诊断 sign 色（severity 单字符 E/W/I/H）；变更标记在其下。 }
  FDiagSignStyles[0] := ThemeStyleErr(FTheme);
  FDiagSignStyles[1] := ThemeStyleWarn(FTheme);
  FDiagSignStyles[2] := ThemeStyleInfo(FTheme);
  FDiagSignStyles[3] := ThemeStyleDim(FTheme);
  FGitStyles[1] := ThemeStyleOk(FTheme);      { added }
  FGitStyles[2] := ThemeStyleWarn(FTheme);    { modified }
  FGitStyles[3] := ThemeStyleErr(FTheme);     { deleted }
  FEolStyle := ThemeStyleDim(FTheme);
  if FOpts.HasEolFg then
    FEolStyle := FEolStyle.WithFg(FOpts.EolFg);
  FColorColStyle := StyleBg(FTheme.RowFocus);   { 缺省 tint = 主题焦点层 }
  if FOpts.HasColorColumnBg then
    FColorColStyle := StyleBg(FOpts.ColorColumnBg);
end;

{ tab 光标块填充：空格串，宽 = 运行时单源（行服务展开同宽）。 }
procedure TEditorPageCtl.RebuildTabFill;
var
  LWidth: Integer;
begin
  LWidth := FOpts.TabWidth;
  if LWidth < kEditorTabWidthMin then
    LWidth := kEditorTabWidthMin
  else if LWidth > kEditorTabWidthMax then
    LWidth := kEditorTabWidthMax;
  System.SetLength(FTabFill, LWidth);
  if LWidth > 0 then
    FillChar(FTabFill[1], LWidth, Ord(' '));
end;

procedure TEditorPageCtl.SetOptions(const AOpts: TTuiEditorOptions);
var
  LOpts: TTuiEditorOptions;
begin
  LOpts := AOpts;
  EditorOptionsNormalize(LOpts);
  FOpts := LOpts;
  ApplyOptionStyles;
  RebuildTabFill;
  { tab 显示宽 = 全应用单源（行服务/选区/scrollback 同读）。运行期不热切，
    启动期在开面前写一次；写后清行缓存，门测切宽也能立即全量重绘。 }
  TuiTabWidthSet(FOpts.TabWidth);
  FRowService.InvalidateAll;
  FBlockDirty := True;
  if FEd.IsOpen then
  begin
    FEd.SetScrollOff(FOpts.ScrollOff);
    FEd.SetHighlightMaxLines(FOpts.HighlightMaxLines);
    FEd.SetWrap(FOpts.Wrap);
  end;
end;

procedure TEditorPageCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
  ApplyOptionStyles;
  { 行服务缓存按文本/语法键，不按主题；但装饰/光标样式变了，强制整屏重绘
    由 loop 的 RequestRedraw 负责，这里只保证下次渲染取到新样式。 }
  FBlockDirty := True;
end;

destructor TEditorPageCtl.Destroy;
begin
  FHoverState.Free;
  FSigState.Free;
  FRefState.Free;
  FProblems.Free;
  FGitMarks.Free;
  FDiag.Free;
  if FCompLsp <> nil then
  begin
    FCompLsp.CancelAll;      { 续命端口前先撤 pending，不留悬挂请求 }
    FCompLsp.Free;
  end;
  FCompIndex.Free;
  FRowService.Free;
  if FBuffers <> nil then
  begin
    while FBuffers.Count > 0 do
    begin
      if (FBuffers.Count - 1 <= System.High(FBufferFiles)) and
        (FBufferFiles[FBuffers.Count - 1] <> nil) and
        (FBufferFiles[FBuffers.Count - 1] <> FEd) then
        FBufferFiles[FBuffers.Count - 1].Free;
      FBuffers.RemoveAt(FBuffers.Count - 1);
      System.SetLength(FBufferFiles, System.Length(FBufferFiles) - 1);
    end;
    FBuffers.Free;
  end;
  FEd.Free;
  inherited Destroy;
end;

function TEditorPageCtl.Open(const APath, AText: string; AStatus: TuiFileReadStatus;
  AByteLen: Int64; AHasNul, AValidUtf8: Boolean; const ANote: string;
  out AFailNote: string): Boolean;
var
  LVerdict: TEditorOpenVerdict;
  LText: string;
  LNormalized, LDecodeOk: Boolean;
  LLang: TLangId;
  LShape: TFileShape;
  LExisting, LEvict, LIndex: Integer;
  LPrevEd, LNewEd, LFile: TEditorFile;
  LCreated: Boolean;
  LEvictedPath: string;
begin
  AFailNote := '';
  Result := False;
  if APath = '' then
  begin
    AFailNote := kEditorIoNote;
    Exit;
  end;
  { T5.3：已打开路径只切前台，不重读/不覆盖未保存内容。 }
  LExisting := FBuffers.Find(APath);
  if LExisting >= 0 then
  begin
    { 脏缓冲：保留未保存内容，只切前台；干净缓冲：按盘上新内容重开
      （F5/再次打开必须清旧标记与外部提示，不能把旧视图当新盘面）。 }
    if FBufferFiles[LExisting].DirtyFlag <> fdsClean then
    begin
      Result := SwitchBuffer(LExisting);
      if not Result then
        AFailNote := kEditorIoNote;
      Exit;
    end;
    if LExisting = FBuffers.ActiveIndex then
    begin
      LFile := FBufferFiles[LExisting];
      FEd := TEditorFile.Create;
      ConfigureBuffer(FEd);
      DetachBufferFile(LExisting, False);
      LFile.Free;
    end
    else
      DetachBufferFile(LExisting, True);
  end;
  LVerdict := EditorOpenVerdictOf(AStatus, AByteLen,
    CODE888_TUI_FILE_MAX_BYTES, AHasNul, AValidUtf8);
  if (LVerdict <> eovOk) and (LVerdict <> eovReadOnlyOverCap) then
  begin
    { T6.3 审查修复：打开失败（超限/二进制/编码）必须作废待决跳转目标。
      这类早退**不经过** OpenShape，若不在此清理，残留目标会让下一次
      手动打开任意文件被莫名跳走（FNavigate* 是「一次性意图」）。 }
    FNavigateByte := -1;
    FNavigateLine := -1;
    FNavigateChar := -1;
    AFailNote := EditorVerdictNote(LVerdict, ANote);
    Exit;
  end;
  { T4.7 文件形状单源（§E1.6）：原始盘上字节 → 检测编码 → 解码到 UTF-8 →
    行尾/BOM 形状 + 归一到 LF（内存编辑模型恒 LF；保存按记录回写）。
    `FileShapeDecode` 一次完成检测+解码+形状+归一，打开/外编共用，避免
    Capture/Normalize 两次检测与「在 UTF-16 原始字节上判 EOL」的错判。 }
  LNormalized := FileShapeDecode(AText, LShape, LText, LDecodeOk);
  if not LDecodeOk then
  begin
    { 同上：解码失败也是「打开失败」，待决目标要作废。 }
    FNavigateByte := -1;
    FNavigateLine := -1;
    FNavigateChar := -1;
    AFailNote := kEditorBadEncNote;
    Exit;
  end;
  { T5.3：先腾出 LRU 干净槽；全脏拒绝新开而不是丢编辑。 }
  if FBuffers.Count >= kEditorBufferCap then
  begin
    SyncBufferDirty;
    if (not FBuffers.CanAdd(LEvict)) or (LEvict < 0) then
    begin
      AFailNote := '打开缓冲已达上限且全部有未保存改动';
      Exit;
    end;
    if not DetachBufferFile(LEvict, True) then
    begin
      AFailNote := kEditorIoNote;
      Exit;
    end;
  end;
  { 切到新 buffer 前先保存当前 buffer 的视图态/脏标（open 不经过 Switch）。 }
  if (FBuffers.ActiveIndex >= 0) and (FEd <> nil) and FEd.IsOpen then
  begin
    FBuffers.SetView(FBuffers.ActiveIndex, FEd.CaptureViewState);
    FBuffers.SetDocVersion(FBuffers.ActiveIndex, FDocVersion);
    SyncBufferDirty;
  end;
  LPrevEd := FEd;
  LCreated := FEd.IsOpen;
  if LCreated then
  begin
    LNewEd := TEditorFile.Create;
    ConfigureBuffer(LNewEd);
    FEd := LNewEd;
  end
  else
    LNewEd := FEd;
  { 语言：复用 syntax 的扩展名单源（AToolName='read' = 按文件名判据支，
    不另写第二套扩展名表）。lgNone 即留首屏行级。 }
  LLang := code888.tui.syntax.DetectLanguageByTool('read', APath);
  { caps（字节/行数）与语言现货由态机内部一次裁清——旧面在这里多切一遍全文
    只为算行数（W2a 去掉重复全文扫描）
    E4：scrolloff / 高亮行帽是编辑态参数，开面前注入（行帽在 Open 内判 caps，
    scrolloff 在每帧跟随生效）。 }
  FEd.SetScrollOff(FOpts.ScrollOff);
  FEd.SetHighlightMaxLines(FOpts.HighlightMaxLines);
  Result := FEd.OpenShape(APath, LText, LLang, LShape,
    LVerdict = eovReadOnlyOverCap);
  if not Result then
  begin
    { 打开失败：待决跳转目标必须作废——否则下次用户手动打开任意文件会被
      这个残留目标莫名跳走（跨文件跳转的 FNavigate* 是「一次性意图」）。 }
    if LCreated then
    begin
      FEd := LPrevEd;
      LNewEd.Free;
    end;
    FNavigateByte := -1;
    FNavigateLine := -1;
    FNavigateChar := -1;
    AFailNote := kEditorIoNote;
    Exit;
  end;
  FEd.SetWrap(FOpts.Wrap);               { 启动期恒缺省 True = 旧行为 }
  FoldRestore;                           { T5.2：path+hash 命中才恢复折叠 }
  FGitMarks.Clear;                       { T7.4 L1：新面由装配点重新推入 }
  { T4.6：跨文件跳转重入后恢复目标位置（OpenShape 会把新面 caret 置 0）。
    T6.3 L4b：行列优先（LSP 跨文件跳转只知道 line/character，目标文件打开后
    才能换算）——用与同文件跳转同一个 `ResolveDiagPosition` 单源。
    两种待决都消费一次即清，绝不留到下一次 Open。 }
  if FNavigateLine >= 0 then
  begin
    FEd.Editor.MoveTo(Integer(ResolveDiagPosition(FNavigateLine,
      FNavigateChar)));
  end
  else if FNavigateByte >= 0 then
  begin
    if FNavigateByte > Integer(FEd.Editor.ByteLen) then
      FNavigateByte := Integer(FEd.Editor.ByteLen);
    FEd.Editor.MoveTo(FNavigateByte);
  end;
  FNavigateByte := -1;
  FNavigateLine := -1;
  FNavigateChar := -1;
  FNavPending := npNone;                 { 开面即清待决（避免跨面挂起） }
  FExternalChanged := False;             { 新面即新基线：旧提示不跨面残留 }
  { T6.2 L2：新面 = 新诊断基线——旧 publish 的字节偏移不可跨内容复用；
    URI 由装配点在开面后重新绑定（未绑定则诊断不显示）。 }
  FDiag.ClearAll;
  FDiagUri := '';
  FDocVersion := 0;                     { T6.2 L4：新文档 = 新 LSP 版本基线 }
  { T6.2 L3：诊断清空 → 问题快照失效；面板开合态不跨面（旧选中下标无意义）。 }
  FProblems.Invalidate;
  FProbOpen := False;
  FProbSel := 0;
  FSaveHint := '';
  CompClose;
  FCompSuppress := '';
  FSigRev := -1;
  FSigParamsRev := -1;
  FBlockDirty := True;                   { 新面首帧整块铺底（顶替旧面板内容） }
  { T4.2：新面即新鼠标基线——旧拖拽/自滚装订态不得跨文件复活。 }
  FDragging := False;
  FLeftDown := False;
  FDragAnchor := 0;
  SessionClickInit(FClick);
  FAutoDir := 0;
  FAutoSpeed := 0;
  FAutoX := 0;
  { T5.3：成功开面后登记注册表；新建 buffer 的 hash 以归一后内容为准。 }
  LIndex := FBuffers.Add(APath, Fnv1a64HexStr(FEd.EditorContent),
    BufferClock, LEvictedPath);
  if LIndex < 0 then
  begin
    if LCreated then
    begin
      FEd := LPrevEd;
      LNewEd.Free;
    end;
    AFailNote := '打开缓冲已达上限';
    Exit;
  end;
  System.SetLength(FBufferFiles, FBuffers.Count);
  FBufferFiles[LIndex] := FEd;
  FBuffers.SetDirty(LIndex, FEd.DirtyFlag <> fdsClean);
  FBuffers.SetView(LIndex, FEd.CaptureViewState);
  { 非 UTF-8 打开优先展示编码提示（保存按原编码回写）；其余沿用行尾归一提示。 }
  if LShape.Encoding <> feUtf8 then
    FEd.SetNote(FileShapeEncodingNote(LShape))
  else if LNormalized then
    FEd.SetNote(kEditorNormalizedNote);
end;

procedure TEditorPageCtl.Close;
begin
  FoldPersist;                           { T5.2：折叠兼容条目 }
  CloseActiveBuffer(True);               { T5.3：关当前 tab；还有则留在页内 }
end;

function TEditorPageCtl.Active: Boolean;
begin
  Result := FEd.IsOpen;
end;

function TEditorPageCtl.HasSelection: Boolean;
begin
  Result := FEd.IsOpen and FEd.HasSelection;
end;

function TEditorPageCtl.HighlightActive: Boolean;
begin
  Result := FEd.IsOpen and FEd.HighlightActive;
end;

function TEditorPageCtl.Ed: TEditorFile;
begin
  Result := FEd;
end;

procedure TEditorPageCtl.SetDiagnosticUri(const AUri: string);
begin
  { 绑定切换只改「哪组诊断属于本面」；旧组留在 store（问题面板可跨文件读），
    渲染键含 DiagCount，下一帧自然失效受影响行。 }
  FDiagUri := AUri;
end;

function TEditorPageCtl.DiagnosticUri: string;
begin
  Result := FDiagUri;
end;

function TEditorPageCtl.ResolveDiagPosition(ALine,
  ACharacter: Integer): Int64;
begin
  Result := 0;
  if FEd.Editor = nil then
    Exit;
  if ALine < 0 then
    ALine := 0;
  if ALine >= FEd.Editor.LineCount then
    Exit(FEd.Editor.ByteLen);
  Result := EditorDiagnosticByteOfLineText(FEd.Editor.LineText(ALine),
    FEd.Editor.LineStart(ALine), ACharacter);
end;

function TEditorPageCtl.ApplyDiagnosticPublish(
  const AParamsJson: string): Boolean;
begin
  Result := False;
  if (not FEd.IsOpen) or (FEd.Editor = nil) or (FDiagUri = '') then
    Exit;
  Result := FDiag.ApplyPublishEx(AParamsJson, FDiagUri,
    @ResolveDiagPosition);
  if Result then
    FProblems.Invalidate;                { L3：面板快照按需重建，不逐帧扫描 }
end;

procedure TEditorPageCtl.ClearDiagnostics;
begin
  if FDiagUri <> '' then
    FDiag.Clear(FDiagUri)
  else
    FDiag.ClearAll;
  FProblems.Invalidate;
end;

function TEditorPageCtl.DiagnosticSignAt(ALine: Integer;
  out ASeverity: TEditorDiagnosticSeverity): Boolean;
begin
  ASeverity := edsHint;
  if FDiagUri = '' then
    Exit(False);
  Result := FDiag.LineSign(FDiagUri, ALine, ASeverity);
end;

function TEditorPageCtl.Diagnostics: TEditorDiagnosticStore;
begin
  Result := FDiag;
end;


procedure TEditorPageCtl.SetGitMarks(const AHunks: TEditorGitHunkArray);
var
  LCount: Integer;
begin
  LCount := 0;
  if (FEd.IsOpen) and (FEd.Editor <> nil) then
    LCount := FEd.Editor.LineCount;
  FGitMarks.BuildFrom(AHunks, LCount);
  FBlockDirty := True;                   { 标记只挂 gutter 单列，仍整块重铺 }
end;

procedure TEditorPageCtl.ClearGitMarks;
begin
  if FGitMarks.MarkedRows > 0 then
  begin
    FGitMarks.Clear;
    FBlockDirty := True;
  end;
end;

function TEditorPageCtl.GitMarkedRows: Integer;
begin
  Result := FGitMarks.MarkedRows;
end;
procedure TEditorPageCtl.SetLspEditHook(AHook: TEditorLspEditFn);
begin
  FLspEditHook := AHook;
end;

function TEditorPageCtl.LspEditHook: TEditorLspEditFn;
begin
  Result := FLspEditHook;
end;

function TEditorPageCtl.DocVersion: Int64;
begin
  Result := FDocVersion;
end;

{ T6.2 L4：门面 AfterEdit 单写点转来的字节跨度；buffer 已是改动后内容，
  Span.Offset/Inserted 即新插入区间（Undo/Redo/整文替换亦自然表达）。
  零堆分配（除 NewText 一次切片）。 }
procedure TEditorPageCtl.OnEdEdit(const ASpan: TEditorEditSpan);
var
  LChange: TEditorLspChange;
  LPath: string;
begin
  { T8.2：版本必须每次真实编辑递增（不依赖 LSP hook），否则无 LSP 时 FDocVersion 恒 0，T7.1 补丁版本闸失效。 }
  Inc(FDocVersion);
  if FBuffers.ActiveIndex >= 0 then
    FBuffers.SetDocVersion(FBuffers.ActiveIndex, FDocVersion);
  if (FLspEditHook = nil) or (FEd.Editor = nil) or (not FEd.IsOpen) then
    Exit;
  LChange := EditorLspChangeMake(Int64(ASpan.Offset),
    Int64(ASpan.Removed),
    FEd.Editor.TextSlice(Int64(ASpan.Offset), Int64(ASpan.Inserted)));
  LPath := FEd.PathText;
  FLspEditHook(LPath, FDocVersion, LChange);
end;

function TEditorPageCtl.ProblemsOpen: Boolean;
begin
  Result := FProbOpen;
end;

procedure TEditorPageCtl.OpenProblems;
var
  LByte: Int64;
begin
  if not FEd.IsOpen then
    Exit;
  FProblems.Rebuild;
  LByte := 0;
  if FEd.Editor <> nil then
    LByte := FEd.Editor.CaretByte;
  FProbSel := FProblems.InitialIndex(FDiagUri, LByte);
  FProbOpen := True;
  { 开面板即结束任何正文拖拽/自滚装订（否则 tick 会在模态后继续滚正文）。 }
  FLeftDown := False;
  FDragging := False;
  FAutoDir := 0;
  FAutoSpeed := 0;
  FAutoX := 0;
  CompClose;                             { 面板与补全/栏互斥 }
  if FBarKind <> ebkNone then
    BarClose(False);
  { 面板覆盖过的正文行必须重绘（行缓存探针被模态字覆盖）。 }
  FRowService.InvalidateAll;
end;

procedure TEditorPageCtl.CloseProblems;
begin
  if not FProbOpen then
    Exit;
  FProbOpen := False;
  FRowService.InvalidateAll;
end;

procedure TEditorPageCtl.ToggleProblems;
begin
  if FProbOpen then
    CloseProblems
  else
    OpenProblems;
end;

function TEditorPageCtl.Problems: TEditorProblems;
begin
  Result := FProblems;
end;

function TEditorPageCtl.ProblemCount: Integer;
begin
  Result := FProblems.Count;
end;

function TEditorPageCtl.ProblemTotal: Integer;
begin
  Result := FProblems.TotalCount;
end;

function TEditorPageCtl.ProblemSelected: Integer;
begin
  Result := FProbSel;
end;

procedure TEditorPageCtl.SetProblemFilter(AMask: TEditorProblemSeverities);
var
  LCount: Integer;
begin
  FProblems.SetFilter(AMask);
  FProblems.Rebuild;
  LCount := FProblems.Count;
  if FProbSel >= LCount then
    FProbSel := LCount - 1;
  if FProbSel < 0 then
    FProbSel := 0;
end;

function TEditorPageCtl.ProblemFilter: TEditorProblemSeverities;
begin
  Result := FProblems.Filter;
end;

function TEditorPageCtl.ProblemJumpIndex(AIndex: Integer;
  out AEffects: array of TTuiEffect): Boolean;
var
  LP: TEditorProblem;
  LPath: string;
  LByte: Int64;
begin
  Result := False;
  if (AIndex < 0) or (AIndex >= FProblems.Count) then
    Exit;
  LP := FProblems.Get(AIndex);
  CompClose;                             { 跳转换位置：补全弹层状态不再可信 }
  LPath := LP.Path;
  if LPath = '' then
    LPath := EditorProblemUriToPath(LP.Uri);
  { 同文件：按 LSP 行列在**当前** buffer 重新换算（编辑后、下一次 publish
    前也不跳旧字节）；跨文件才用发布时字节（目标文件打开后钳到文末）。 }
  if ((LPath <> '') and (LPath = FEd.PathText)) or
    ((LP.Uri <> '') and (LP.Uri = FDiagUri)) then
  begin
    if FEd.Editor = nil then
      Exit;
    LByte := ResolveDiagPosition(LP.Line, LP.Character);
    if LByte > FEd.Editor.ByteLen then
      LByte := FEd.Editor.ByteLen;
    if LByte < 0 then
      LByte := 0;
    FEd.Editor.MoveTo(Integer(LByte));
    Exit(True);
  end;
  if LPath = '' then
    Exit;                                { 远程/非 file URI：不静默乱跳 }
  NavGoTo(LPath, Integer(LP.StartByte), AEffects);
  Result := True;
end;

function TEditorPageCtl.ProblemStep(ADelta: Integer;
  out AEffects: array of TTuiEffect): Boolean;
var
  LByte: Int64;
  LIdx: Integer;
begin
  Result := False;
  FProblems.Rebuild;
  if FProblems.Count <= 0 then
    Exit;
  LByte := 0;
  if FEd.Editor <> nil then
    LByte := FEd.Editor.CaretByte;
  LIdx := FProblems.StepFrom(FDiagUri, LByte, ADelta);
  if LIdx < 0 then
    Exit;
  Result := ProblemJumpIndex(LIdx, AEffects);
end;

function TEditorPageCtl.ProblemsKey(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect): Integer;
var
  LDelta, LCount: Integer;
  LFilterChanged: Boolean;
begin
  Result := 0;
  if AEv.Code = kcEsc then
  begin
    CloseProblems;
    Exit;
  end;
  { Ctrl+Shift+M 在面板内也作开合（与全局入口同键）。 }
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
    (kmShift in AEv.Modifiers) and
    ((AEv.Ch = Ord('m')) or (AEv.Ch = Ord('M'))) then
  begin
    CloseProblems;
    Exit;
  end;
  if AEv.Code = kcEnter then
  begin
    if ProblemJumpIndex(FProbSel, AEffects) then
    begin
      if System.Length(AEffects) > 0 then
        Result := 1;
      CloseProblems;
    end;
    Exit;
  end;
  LDelta := 0;
  if AEv.Code = kcUp then
    LDelta := -1
  else if AEv.Code = kcDown then
    LDelta := 1
  else if (AEv.Code = kcF) and (AEv.F = 8) then
  begin
    if kmShift in AEv.Modifiers then
      LDelta := -1
    else
      LDelta := 1;
  end
  else if AEv.Code = kcPageUp then
    LDelta := -kEditorProblemsPage
  else if AEv.Code = kcPageDown then
    LDelta := kEditorProblemsPage
  else if AEv.Code = kcHome then
  begin
    FProbSel := 0;
    Exit;
  end
  else if AEv.Code = kcEnd then
  begin
    FProbSel := FProblems.Count - 1;
    if FProbSel < 0 then
      FProbSel := 0;
    Exit;
  end;
  if LDelta <> 0 then
  begin
    LCount := FProblems.Count;
    if LCount > 0 then
    begin
      FProbSel := (FProbSel + LDelta) mod LCount;
      if FProbSel < 0 then
        Inc(FProbSel, LCount);
    end;
    Exit;
  end;
  { 1-4 翻转 severity；a/A 全开。 }
  if (AEv.Code = kcChar) and (not (kmCtrl in AEv.Modifiers)) and
    (not (kmAlt in AEv.Modifiers)) then
  begin
    LFilterChanged := True;
    case AEv.Ch of
      Ord('1'): FProblems.ToggleSeverity(edsError);
      Ord('2'): FProblems.ToggleSeverity(edsWarning);
      Ord('3'): FProblems.ToggleSeverity(edsInformation);
      Ord('4'): FProblems.ToggleSeverity(edsHint);
      Ord('a'), Ord('A'):
        FProblems.SetFilter(EditorProblemAllSeverities);
    else
      LFilterChanged := False;
    end;
    if LFilterChanged then
    begin
      FProblems.Rebuild;
      LCount := FProblems.Count;
      if FProbSel >= LCount then
        FProbSel := LCount - 1;
      if FProbSel < 0 then
        FProbSel := 0;
    end;
  end;
  { 其余键全吞：面板是模态（不把可打印字符写进正文）。 }
end;

procedure TEditorPageCtl.ProblemRender(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LItems: TEditorProblemArray;
  LTitle, LEmpty: string;
  LCount: Integer;
begin
  FProblems.Rebuild;
  LCount := FProblems.Count;
  if FProbSel >= LCount then
    FProbSel := LCount - 1;
  if FProbSel < 0 then
    FProbSel := 0;
  LItems := FProblems.Items;
  LTitle := EditorProblemTitle(LCount, FProblems.TotalCount,
    FProblems.Filter);
  LEmpty := EditorProblemEmptyText(FDiag.Count > 0);
  SessionViewProblemsRender(ABuf, ALayout.Side, LItems, FProbSel, FDiagUri,
    LTitle, LEmpty, FTheme);
end;

procedure TEditorPageCtl.SetKeyTable(ATable: TEditorKeyTable);
begin
  FPageKeyTable := ATable;
  FEd.SetKeyTable(ATable);
end;

function TEditorPageCtl.KeyTable: TEditorKeyTable;
begin
  Result := FEd.KeyTable;
end;

function TEditorPageCtl.BufferClock: Int64;
begin
  Inc(FBufferClock);
  Result := FBufferClock;
end;

procedure TEditorPageCtl.ConfigureBuffer(AEd: TEditorFile);
begin
  AEd.SetEditNotify(@OnEdEdit);
  AEd.SetKeyTable(FPageKeyTable);
  AEd.SetScrollOff(FOpts.ScrollOff);
  AEd.SetHighlightMaxLines(FOpts.HighlightMaxLines);
  AEd.SetWrap(FOpts.Wrap);
end;

procedure TEditorPageCtl.SetBufferReadHook(AHook: TEditorBufferReadFn);
begin
  FBufferReadHook := AHook;
end;

function TEditorPageCtl.BufferCount: Integer;
begin
  Result := FBuffers.Count;
end;

function TEditorPageCtl.ActiveBufferIndex: Integer;
begin
  Result := FBuffers.ActiveIndex;
end;

function TEditorPageCtl.BufferPathAt(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex < FBuffers.Count) and
    (AIndex <= System.High(FBufferFiles)) and (FBufferFiles[AIndex] <> nil) then
    Result := FBufferFiles[AIndex].PathText
  else
    Result := '';
end;

function TEditorPageCtl.BufferContentAt(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex < FBuffers.Count) and
    (AIndex <= System.High(FBufferFiles)) and (FBufferFiles[AIndex] <> nil) then
    Result := FBufferFiles[AIndex].EditorContent
  else
    Result := '';
end;

function TEditorPageCtl.BufferDocVersionAt(AIndex: Integer): Int64;
begin
  if (AIndex >= 0) and (AIndex < FBuffers.Count) then
    Result := FBuffers.EntryAt(AIndex).DocVersion
  else
    Result := 0;
end;

function TEditorPageCtl.BufferReadOnlyAt(AIndex: Integer): Boolean;
begin
  Result := (AIndex < 0) or (AIndex >= FBuffers.Count) or
    (AIndex > System.High(FBufferFiles)) or (FBufferFiles[AIndex] = nil) or
    FBufferFiles[AIndex].ReadOnly;
end;

function TEditorPageCtl.FindBuffer(const APath: string): Integer;
begin
  if APath = '' then
    Exit(-1);
  Result := FBuffers.Find(APath);
  if (Result < 0) or (Result > System.High(FBufferFiles)) or
    (FBufferFiles[Result] = nil) then
    Result := -1;
end;

procedure TEditorPageCtl.SyncBufferDirty;
var
  LI: Integer;
begin
  for LI := 0 to FBuffers.Count - 1 do
    if (LI <= System.High(FBufferFiles)) and (FBufferFiles[LI] <> nil) then
      FBuffers.SetDirty(LI, FBufferFiles[LI].DirtyFlag <> fdsClean);
end;

function TEditorPageCtl.DetachBufferFile(AIndex: Integer;
  AFree: Boolean): Boolean;
var
  LI: Integer;
  LFile: TEditorFile;
begin
  if (AIndex < 0) or (AIndex >= FBuffers.Count) or
    (AIndex > System.High(FBufferFiles)) then
    Exit(False);
  LFile := FBufferFiles[AIndex];
  FBuffers.RemoveAt(AIndex);
  for LI := AIndex to System.High(FBufferFiles) - 1 do
    FBufferFiles[LI] := FBufferFiles[LI + 1];
  System.SetLength(FBufferFiles, System.Length(FBufferFiles) - 1);
  if AFree then
    LFile.Free;
  Result := True;
end;

procedure TEditorPageCtl.ResetBufferTransients;
begin
  FDiag.ClearAll;
  FDiagUri := '';
  FDocVersion := 0;
  FProblems.Invalidate;
  FProbOpen := False;
  FProbSel := 0;
  CompClose;
  HoverClose;
  SignatureLspClose;
  ReferencesClose;
  OutlineClose;
  RenameClose;
  ActionClose;
  SemanticClose;
  FNavigateByte := -1;
  FNavigateLine := -1;
  FNavigateChar := -1;
  FCompSuppress := '';
  FSigRev := -1;
  FSigParamsRev := -1;
  FExternalChanged := False;
  FGitMarks.Clear;
  FSaveHint := '';
  FBarKind := ebkNone;
  FBarField := 0;
  FBarNote := '';
  FBlockDirty := True;
  FRowService.InvalidateAll;
  FDragging := False;
  FLeftDown := False;
  FDragAnchor := 0;
  SessionClickInit(FClick);
  FAutoDir := 0;
  FAutoSpeed := 0;
  FAutoX := 0;
  FTabCloseArmed := False;
end;

function TEditorPageCtl.SwitchBuffer(AIndex: Integer): Boolean;
begin
  Result := False;
  if (AIndex < 0) or (AIndex >= FBuffers.Count) or
    (AIndex > System.High(FBufferFiles)) then
    Exit;
  if (AIndex = FBuffers.ActiveIndex) and (FEd = FBufferFiles[AIndex]) then
    Exit(True);
  if (FBuffers.ActiveIndex >= 0) and (FEd <> nil) and FEd.IsOpen then
  begin
    FBuffers.SetView(FBuffers.ActiveIndex, FEd.CaptureViewState);
    FBuffers.SetDocVersion(FBuffers.ActiveIndex, FDocVersion);
    SyncBufferDirty;
  end;
  ResetBufferTransients;
  FEd := FBufferFiles[AIndex];
  FEd.SetEditNotify(@OnEdEdit);
  FEd.SetScrollOff(FOpts.ScrollOff);
  FEd.SetHighlightMaxLines(FOpts.HighlightMaxLines);
  FEd.SetKeyTable(FPageKeyTable);
  FBuffers.SwitchTo(AIndex, BufferClock);
  FDocVersion := FBuffers.EntryAt(AIndex).DocVersion;
  FEd.ApplyViewState(FBuffers.EntryAt(AIndex).View);
  FBlockDirty := True;
  FRowService.InvalidateAll;
  FEd.SetNote('');
  Result := True;
end;

function TEditorPageCtl.SwitchNextBuffer: Boolean;
begin
  if FBuffers.Count <= 1 then
    Exit(False);
  Result := SwitchBuffer((FBuffers.ActiveIndex + 1) mod FBuffers.Count);
end;

function TEditorPageCtl.SwitchPrevBuffer: Boolean;
begin
  if FBuffers.Count <= 1 then
    Exit(False);
  Result := SwitchBuffer((FBuffers.ActiveIndex - 1 + FBuffers.Count) mod
    FBuffers.Count);
end;

function TEditorPageCtl.CloseActiveBuffer(AForce: Boolean): Boolean;
var
  LIndex, LNext: Integer;
  LFile: TEditorFile;
begin
  Result := False;
  LIndex := FBuffers.ActiveIndex;
  if LIndex < 0 then
    Exit(True);
  if (not AForce) and (FEd <> nil) and (FEd.DirtyFlag <> fdsClean) then
  begin
    FTabCloseArmed := True;
    FTabClosePath := FEd.PathText;
    FEd.SetNote('未保存改动 · 再次 Ctrl+Shift+W 丢弃');
    Exit;
  end;
  FTabCloseArmed := False;
  if FBuffers.Count = 1 then
  begin
    if FEd <> nil then
      FEd.Close;
    FBuffers.RemoveAt(0);
    System.SetLength(FBufferFiles, 0);
    ResetBufferTransients;
    FRect := TRect.Make(0, 0, 0, 0);
    FGutW := 0;
    Exit(True);
  end;
  LFile := FBufferFiles[LIndex];
  if not DetachBufferFile(LIndex, False) then
    Exit;
  LNext := FBuffers.ActiveIndex;
  if LNext < 0 then
    LNext := 0;
  FEd := FBufferFiles[LNext];
  FDocVersion := FBuffers.EntryAt(LNext).DocVersion;
  LFile.Free;
  FEd.SetEditNotify(@OnEdEdit);
  FEd.SetKeyTable(FPageKeyTable);
  FEd.SetScrollOff(FOpts.ScrollOff);
  FEd.SetHighlightMaxLines(FOpts.HighlightMaxLines);
  FEd.ApplyViewState(FBuffers.EntryAt(LNext).View);
  ResetBufferTransients;
  FBlockDirty := True;
  FRowService.InvalidateAll;
  FEd.SetNote('');
  Result := True;
end;

function TEditorPageCtl.TabStripText(AWidth: Integer): string;
var
  LI: Integer;
  LLabel: string;
begin
  Result := '';
  for LI := 0 to FBuffers.Count - 1 do
  begin
    LLabel := EditorBufferLabel(FBufferFiles[LI].PathText);
    if FBufferFiles[LI].DirtyFlag <> fdsClean then
      LLabel := LLabel + ' ●';
    if LI = FBuffers.ActiveIndex then
      LLabel := '[' + LLabel + ']'
    else
      LLabel := ' ' + LLabel + ' ';
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + LLabel;
    if System.Length(Result) >= AWidth then
      Break;
  end;
  if (AWidth > 0) and (System.Length(Result) > AWidth) then
    System.SetLength(Result, AWidth);
end;

procedure TEditorPageCtl.SyncBufferStates;
var
  LI: Integer;
  LEntry: TEditorBufferEntry;
begin
  System.SetLength(FNav.Buffers, 0);
  FNav.ActiveBuffer := FBuffers.ActiveIndex;
  if FBuffers.Count = 0 then
    Exit;
  System.SetLength(FNav.Buffers, FBuffers.Count);
  for LI := 0 to FBuffers.Count - 1 do
  begin
    LEntry := FBuffers.EntryAt(LI);
    if (LI <= System.High(FBufferFiles)) and (FBufferFiles[LI] <> nil) then
    begin
      LEntry.View := FBufferFiles[LI].CaptureViewState;
      LEntry.Dirty := FBufferFiles[LI].DirtyFlag <> fdsClean;
      if LEntry.ContentHash = '' then
        LEntry.ContentHash := Fnv1a64HexStr(FBufferFiles[LI].EditorContent);
    end;
    FNav.Buffers[LI].Path := LEntry.Path;
    FNav.Buffers[LI].ContentHash := LEntry.ContentHash;
    FNav.Buffers[LI].CaretByte := LEntry.View.CaretByte;
    FNav.Buffers[LI].AnchorByte := LEntry.View.AnchorByte;
    FNav.Buffers[LI].TopRow := LEntry.View.TopRow;
    FNav.Buffers[LI].TopSeg := LEntry.View.TopSeg;
    FNav.Buffers[LI].ColOff := LEntry.View.ColOff;
    FNav.Buffers[LI].Wrap := LEntry.View.Wrap;
    FNav.Buffers[LI].FoldRows := LEntry.View.FoldRows;
  end;
end;

procedure TEditorPageCtl.RestoreBuffersFromNav;
var
  LI, LIndex, LActive, LDropped, LChanged: Integer;
  LText, LNote, LFail: string;
  LStatus: TuiFileReadStatus;
  LByteLen: Int64;
  LHasNul, LValidUtf8: Boolean;
  LFile: TEditorFile;
  LEntry: TEditorBufferPersist;
  LView: TEditorBufferViewState;
begin
  LDropped := 0;
  LChanged := 0;
  if System.Length(FNav.Buffers) = 0 then
  begin
    FoldRestore;
    Exit;
  end;
  FRestoringBuffers := True;
  try
    if FBuffers.Count = 0 then
      FEd.Free
    else
    begin
      FEd := nil;
      while FBuffers.Count > 0 do
      begin
        LFile := FBufferFiles[FBuffers.Count - 1];
        FBuffers.RemoveAt(FBuffers.Count - 1);
        System.SetLength(FBufferFiles, System.Length(FBufferFiles) - 1);
        LFile.Free;
      end;
    end;
    FEd := TEditorFile.Create;
    ConfigureBuffer(FEd);
    if FBufferReadHook = nil then
    begin
      FEd.SetNote('无文件读取端口，未恢复多缓冲');
      Exit;
    end;
    LActive := FNav.ActiveBuffer;
    for LI := 0 to System.High(FNav.Buffers) do
    begin
      if FBuffers.Count >= kEditorBufferCap then
        Break;
      LEntry := FNav.Buffers[LI];
      LText := '';
      LStatus := tfrIoError;
      LByteLen := 0;
      LHasNul := False;
      LValidUtf8 := False;
      LNote := '';
      if (not FBufferReadHook(LEntry.Path, LText, LStatus, LByteLen,
        LHasNul, LValidUtf8, LNote)) or (LStatus = tfrNotFound) or
        (LStatus = tfrIoError) then
      begin
        Inc(LDropped);
        Continue;
      end;
      if not Open(LEntry.Path, LText, LStatus, LByteLen, LHasNul, LValidUtf8,
        LNote, LFail) then
      begin
        Inc(LDropped);
        Continue;
      end;
      LIndex := FBuffers.Find(LEntry.Path);
      if LIndex < 0 then
        Continue;
      if Fnv1a64HexStr(FBufferFiles[LIndex].EditorContent) = LEntry.ContentHash then
      begin
        LView := Default(TEditorBufferViewState);
        LView.CaretByte := LEntry.CaretByte;
        LView.AnchorByte := LEntry.AnchorByte;
        LView.TopRow := LEntry.TopRow;
        LView.TopSeg := LEntry.TopSeg;
        LView.Wrap := LEntry.Wrap;
        LView.ColOff := LEntry.ColOff;
        LView.FoldRows := LEntry.FoldRows;
        FBufferFiles[LIndex].ApplyViewState(LView);
        FBuffers.SetView(LIndex, LView);
      end
      else
        Inc(LChanged);
    end;
    if (LActive >= 0) and (LActive < FBuffers.Count) then
      SwitchBuffer(LActive);
    if (LDropped > 0) or (LChanged > 0) then
      FEd.SetNote('恢复：' + IntToStr(FBuffers.Count) + ' 个缓冲' +
        ' · 缺失/读取失败 ' + IntToStr(LDropped) +
        ' · 内容已变 ' + IntToStr(LChanged));
  finally
    FRestoringBuffers := False;
  end;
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

procedure TEditorPageCtl.SetPasteReadHook(AHook: TEditorPasteReadFn);
begin
  FPasteRead := AHook;
end;

function TEditorPageCtl.ReadPasteText(out AText: string): Boolean;
var
  LSys, LInternal: string;
  LSysAvail, LInternalAvail: Boolean;
  LKind: TuiClipboardReadKind;
begin
  AText := '';
  LSys := '';
  LSysAvail := FPasteRead <> nil;
  if LSysAvail then
    LSys := FPasteRead();               { 生产 = ReadClipboardText；门测 = 假剪贴板 }
  { 内建兜底：core IInputEditor 的 FClipboard 无公开读口，故以「可回退」
    标志位表达（执行面 = 不拦截、让 FEd.KeyOp 继续走 core Paste）。
    纯判据只决定「是否该回退」，不在此读 core 内部字段。 }
  LInternal := '';
  LInternalAvail := True;
  LKind := TuiClipboardPasteText(LSys, LInternal, LSysAvail,
    LInternalAvail, AText);
  Result := LKind <> rkEmpty;
  { rkInternal（系统不可用/空）返回 False：调用方据此让 core 内建 Paste
    兜底，而不是把空串写进 buffer。 }
end;

function TEditorPageCtl.FoldHash: string;
begin
  if FEd.IsOpen then
    Result := Fnv1a64HexStr(FEd.EditorContent)
  else
    Result := '';
end;

procedure TEditorPageCtl.FoldRestore;
var
  LRows: TNavFoldRows;
begin
  if FRestoringBuffers then
    Exit;
  if (not FEd.IsOpen) or (FEd.Fold.Count = 0) then
    Exit;
  if EditorNavFoldGet(FNav, FEd.PathText, FoldHash, LRows) then
    FEd.Fold.RestoreCollapsed(LRows);
end;

procedure TEditorPageCtl.FoldPersist;
begin
  if not FEd.IsOpen then
    Exit;
  EditorNavFoldPut(FNav, FEd.PathText, FoldHash,
    FEd.Fold.CollapsedStartRows);
end;

function TEditorPageCtl.ApplyMouse(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer): Boolean;
begin
  { 兼容重载：既有 4 参调用点（会话旧入口/门测）零改；时间取单调时钟。 }
  Result := ApplyMouse(AKind, AButton, AX, AY, Int64(GetTickCount64()));
end;

function TEditorPageCtl.ApplyMouse(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; ANowMs: Int64): Boolean;
begin
  { 5 参兼容版：既有会话旧入口/门测零改，修饰键缺省空集。 }
  Result := ApplyMouse(AKind, AButton, AX, AY, ANowMs, []);
end;

function TEditorPageCtl.ApplyMouse(AKind: TMouseEventKind;
  AButton: TMouseButton; AX, AY: Integer; ANowMs: Int64;
  const AModifiers: TKeyModifiers): Boolean;
var
  LRows, LX, LY, LByte, LRow, LLineStart, LCol, LStartByte, LLenByte: Integer;
  LLine: string;
  LPos: TPosition;
  LClickCount, LAnchor, LTarget, LFrom, LTo: Integer;
  LGesture: TEditorGesture;
  LSrc: TEditorMiddleSource;
  LDir, LSpeed, LScrollRow: Integer;
  LPasteText: string;
begin
  Result := False;
  if (not FEd.IsOpen) or (FRect.Width = 0) or (FRect.Height = 0) then
    Exit;
  { T4.2：左键释放单点收口——无论 up 落在正文/页脚栏/补全弹层/页外，
    先清编辑页拖拽/自滚态并记 SessionClickUp（仅当本页确有正文左键按下），
    各分支随后只做自身模型的事。否则栏/弹层/页外的早退会留下
    FDragging/FAutoDir 泄漏：tick 永续自滚，或无按下的 mkDrag 仍改选区。 }
  if (AKind = mkUp) and (AButton = mbLeft) and FLeftDown then
  begin
    FLeftDown := False;
    FDragging := False;
    FAutoDir := 0;
    FAutoSpeed := 0;
    FAutoX := 0;
    SessionClickUp(FClick, ANowMs);
  end;
  if (AX < Integer(FRect.X)) or
    (AX >= Integer(FRect.X) + Integer(FRect.Width)) or
    (AY < Integer(FRect.Y)) or
    (AY >= Integer(FRect.Y) + Integer(FRect.Height)) then
    Exit;                                { 页外不消费：上面的收口已执行 }
  Result := True;                        { 编辑页占右栏整块：带内一律归本页 }
  { T6.2 L3 问题面板是模态：带内鼠标全吞，不把点击落到面板后的正文/gutter
    （键盘已由 ProblemsKey 全吞）；面板关闭后下一帧重绘自然恢复。 }
  if FProbOpen then
    Exit;
  { T4.1：栏开且点/拖落在页脚行 → 路由到纯模型 HandleMouse（core
    TLineEdit 单击锚定/拖选/双击词/三击全选；滚轮仍留给宿主列表滚动）。
    ARelX 相对栏文首列（'▸' 前缀 1 列 + 文本），FBarWidth 为净宽。
    T4.2：中键在页脚行也复用系统读链（写当前字段），不由栏模型吞掉。 }
  if (FBarKind <> ebkNone) and
     (AY = Integer(FRect.Y) + Integer(FRect.Height) - 1) then
  begin
    if (AKind = mkDown) and EditorGestureMiddle(AButton, LSrc) then
    begin
      if ReadPasteText(LPasteText) then
      begin
        BarPasteText(LPasteText);
        FBarModel.ClearNote;
      end
      else
        FBarModel.SetNote(kEditorBarNoClipText);
      SyncBarFields;
      Exit;
    end;
    case AKind of
      mkDown, mkDrag, mkUp:
        FBarModel.HandleMouse(AX - Integer(FRect.X) - 1, FBarWidth,
          Integer(GetTickCount64()), AKind);
      mkScrollUp, mkScrollDown, mkMoved:
        begin end;                       { 滚轮/悬停不消费：宿主照常 }
    end;
    Exit;
  end;
  { E5 弹层命中优先：滚轮移动选中，左键点行 = 选中并接受；点弹层外只收
    弹层，落点照旧走正文。 }
  if FCompOpen and (FCompBoxW > 0) and
    (AX >= FCompBoxX) and (AX < FCompBoxX + FCompBoxW) and
    (AY >= FCompBoxY) and (AY < FCompBoxY + FCompBoxH) then
  begin
    case AKind of
      mkScrollUp:
        CompMove(-1, False);
      mkScrollDown:
        CompMove(1, False);
      mkDown:
        begin
          LY := AY - (FCompBoxY + 1);
          if (LY >= 0) and (LY < FCompVis) then
          begin
            FCompSel := FCompTop + LY;
            if FCompSel >= System.Length(FCompItems) then
              FCompSel := System.Length(FCompItems) - 1;
            CompAccept;
          end;
        end;
      mkDrag, mkUp, mkMoved:
        begin end;
    end;
    Exit;
  end;
  if FCompOpen and (AKind = mkDown) then
    CompClose;                           { 点弹层外：先收弹层，再照常落点 }
  LRows := Integer(FRect.Height) - 2;    { 头 1 + 脚 1 }
  if LRows < 1 then
    LRows := 1;

  { T4.2 中键：系统剪贴板读链（T4.3 门面）+ 按焦点路由粘贴。
    mbMiddle 的 down/drag/up 均已由 core SGR 解析产出（本卡 core 反哺
    只涉及 DeltaX/ClickCount，中键无需 core 改动）。 }
  if (AKind = mkDown) and EditorGestureMiddle(AButton, LSrc) then
  begin
    if ReadPasteText(LPasteText) then
    begin
      if FEd.MultiActive then
        FEd.MultiPaste(LPasteText)
      else
        PasteText(LPasteText);
    end
    else
      FEd.SetNote(kEditorBarNoClipText);
    Exit;
  end;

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
          FLeftDown := True;             { 正文左键按下：up 单点收口的依据 }
          LX := AX - (Integer(FRect.X) + FGutW);
          LByte := FEd.ByteAtPoint(LX, LY);
          { T5.1：Alt+Click 加光标；普通左键先收拢多光标，再走既有单选区
            命中/拖选路径。 }
          if kmAlt in AModifiers then
          begin
            FEd.MultiAddCaretAtByte(LByte);
            FLeftDown := False;
            Exit;
          end;
          if FEd.MultiActive then
            FEd.MultiCollapse;
          { T4.2：连击计时复用既有 SessionClickDown（同位 500ms 累加），
            纯层只接连击数；TPosition 用 (LX, LY) 作为同位判据。 }
          LPos.X := LX;
          LPos.Y := LY;
          LClickCount := SessionClickDown(FClick, ANowMs, LPos, LY);
          LGesture := EditorGestureDecide(LClickCount,
            kmShift in AModifiers, AButton);
          case LGesture of
            egWord, egLine:
              begin
                { 点击点 → 行内显示列（既有单源组合，O(log n) 单行、不全文
                  重扫）：ByteAtPoint 绝对字节 → RowOfByte → LineText →
                  ColForBytePos（字节→显示列）。 }
                { RowOfByte 是 TEditorFileBase protected；用公开
                  FEd.Editor: IInputEditor 的 LineOfByte（同一 O(log n)
                  实现，RowOfByte 内部即调它），避免改 core 可见性。 }
                LRow := FEd.Editor.LineOfByte(LByte);
                LLine := FEd.Editor.LineText(LRow);
                { 行起点用 core IInputEditor.LineStart（行索引 O(log n)）；
                  app 层 LineStartByte 是 O(n) 前缀走查、E3-T3 W2a 禁编辑页
                  第二套行取面。 }
                LLineStart := Integer(FEd.Editor.LineStart(LRow));
                LCol := ColForBytePos(LLine, LByte - LLineStart);
                if LGesture = egWord then
                  LGesture := EditorGestureWordDecide(LLine, LCol,
                    LStartByte, LLenByte)
                else
                  EditorGestureLineRange(LLine, LStartByte, LLenByte);
                { 注意：LineRange 只写 out 参数、不改 LGesture——必须按
                  「词/行成功」而不是单判 egWord，否则三击会误入 caret 臂。 }
                if (LGesture = egWord) or (LGesture = egLine) then
                begin
                  FEd.SelectToByte(LLineStart + LStartByte,
                    LLineStart + LStartByte + LLenByte);
                  FDragging := False;     { 选词/选行不起拖选 }
                end
                else
                begin
                  { 降级 egCaret（双击空白/空行）：落 caret、起拖选锚 }
                  if FEd.CaretAtPoint(LX, LY) then
                  begin
                    FDragAnchor := FEd.CaretByte;
                    FDragging := True;
                  end;
                end;
              end;
            egExtend:
              begin
                { Shift 扩选：锚 = 既有选区远端，目标 = 点击点字节 }
                LAnchor := FEd.SelectionStart;
                LTarget := FEd.SelectionEnd;
                if FEd.CaretByte <= LAnchor then
                  LAnchor := FEd.SelectionEnd
                else
                  LAnchor := FEd.SelectionStart;
                if EditorGestureExtend(Ord(FEd.HasSelection), LAnchor,
                  LByte, LFrom, LTo) then
                  FEd.SelectToByte(LFrom, LTo)
                else if FEd.CaretAtPoint(LX, LY) then
                begin
                  FDragAnchor := FEd.CaretByte;
                  FDragging := True;
                end;
              end;
          else
            { egCaret（单击 / ≥4 击 / 空白降级）：既有行为零改 }
            if FEd.CaretAtPoint(LX, LY) then
            begin
              FDragAnchor := FEd.CaretByte;
              FDragging := True;
            end;
          end;
        end;
      end;
    mkDrag:
      if FDragging and (AButton = mbLeft) then
      begin
        LY := AY - (Integer(FRect.Y) + 1);
        LX := AX - (Integer(FRect.X) + FGutW);
        { 既有拖选零改：带内只落一次 SelectToByte(锚, 当前点)。 }
        FEd.SelectToByte(FDragAnchor, FEd.ByteAtPoint(LX, LY));
        { T4.2 拖选自滚：pointer-move 只装订方向/速度（grok
          compute_autoscroll 同形，EDGE_THRESHOLD=2、速度阶梯 1/2/3/5），
          真正推进在 TickAutoScroll（tick 只读不回写，避免边界自激）。
          顶部越界（页头 LY<0）先钳到 0 再判——SessionViewSelAutoScroll
          只拒「内容带之上」，不钳则顶部自滚永远不可达（实测缺陷）。
          边缘带内（0/1 与 LRows-2/LRows-1）也装订：指针停在带上即持续
          滚，是编辑器惯例；tick 前不会二次改选区，故既有拖选门测零回归。 }
        FAutoX := LX;
        LScrollRow := LY;
        if LScrollRow < 0 then
          LScrollRow := 0;
        if SessionViewSelAutoScroll(LScrollRow, 0, LRows, LDir, LSpeed) then
        begin
          FAutoDir := LDir;
          FAutoSpeed := LSpeed;
        end
        else
        begin
          FAutoDir := 0;
          FAutoSpeed := 0;
        end;
      end;
    mkUp:
      begin end;                         { 左键 up 已由顶部单点收口处理 }
    mkMoved:
      begin end;
  end;
end;

function TEditorPageCtl.AutoScrollActive: Boolean;
begin
  Result := FEd.IsOpen and FDragging and (FAutoDir <> 0) and
    (FAutoSpeed > 0);
end;

function TEditorPageCtl.TickAutoScroll: Boolean;
var
  LRows, LEdgeY: Integer;
begin
  Result := False;
  if not AutoScrollActive then
    Exit;
  LRows := Integer(FRect.Height) - 2;    { 头 1 + 脚 1，与 ApplyMouse 同口径 }
  if LRows < 1 then
    Exit;
  { 先滚、再用存下的指针列重命中选区头（pointerctl / grok 同序：
    「scroll first, then re-hit-test the head」）。滚到内容尽头时
    ScrollPage 返回 False → 本拍无实际位移，不报重绘。 }
  if not FEd.ScrollPage(FAutoDir * FAutoSpeed, LRows) then
    Exit;
  if FAutoDir < 0 then
    LEdgeY := 0
  else
    LEdgeY := LRows - 1;
  FEd.SelectToByte(FDragAnchor, FEd.ByteAtPoint(FAutoX, LEdgeY));
  Result := True;
end;

function TEditorPageCtl.KeyOp(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LOp: TEditorKeyOp;
  LRevBefore: Int64;
  LNavEffects: Integer;
  LPasteText: string;
begin
  Result := 0;
  AHandled := False;
  if not FEd.IsOpen then
    Exit;                                { 无编辑面：会话自决，不吞键 }
  AHandled := True;                      { 编辑页在场：一律吞键（§E1.5 末行） }
  { T5.3 多缓冲键：Ctrl+Tab / Ctrl+Shift+Tab 切换；Ctrl+Shift+W 关闭当前 tab
    （脏则第一次仅 arm，第二次丢弃）。任何其它键清掉 close arm。 }
  if (AEv.Code = kcTab) and (kmCtrl in AEv.Modifiers) then
  begin
    if kmShift in AEv.Modifiers then
      SwitchPrevBuffer
    else
      SwitchNextBuffer;
    Exit;
  end;
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
    (kmShift in AEv.Modifiers) and
    ((AEv.Ch = Ord('w')) or (AEv.Ch = Ord('W'))) then
  begin
    if FTabCloseArmed and (FTabClosePath = FEd.PathText) then
      CloseActiveBuffer(True)
    else
      CloseActiveBuffer(False);
    Exit;
  end;
  if FTabCloseArmed then
    FTabCloseArmed := False;
  { T6.2 L3 问题面板是模态：开时 ↑↓/PgUp/PgDn/Home/End/Enter/Esc/1-4/a 全归
    面板，其余键也吞（不把可打印字符写进正文）。 }
  if FProbOpen then
  begin
    Result := ProblemsKey(AEv, AEffects);
    Exit;
  end;
  { E5 补全弹层先于栏/重载/查找：弹层在场时 ↑↓/Tab/Enter/Esc 归它。返回
    False 的键（可打印/退格）继续走编辑器，落键后由 CompAfterEdit 刷新。 }
  if CompKey(AEv) then
    Exit;
  if BarKey(AEv) then
    Exit;                                { 栏开：键全在栏内消化 }
  if BarShortcut(AEv) then
    Exit;
  { T6.3 L7b：大纲面板开态独占键（与命令面板同形）。过滤框直接吃可打印
    字符；上下选择、Enter 跳转、Esc 关闭。refs 面板共用同一形态。 }
  if FActionOn then
  begin
    if (AEv.Code = kcEsc) then
    begin
      ActionClose;
      Exit;
    end;
    if (AEv.Code = kcUp) or (AEv.Code = kcDown) then
    begin
      if AEv.Code = kcUp then
        ActionMove(-1)
      else
        ActionMove(1);
      Exit;
    end;
    if (AEv.Code = kcEnter) or (AEv.Code = kcChar) and (AEv.Ch = 13) then
    begin
      ActionApplySelected;
      Exit;
    end;
  end;
  if FRenameOn then
  begin
    if (AEv.Code = kcEsc) then
    begin
      RenameClose;
      Exit;
    end;
    if (AEv.Code = kcUp) or (AEv.Code = kcDown) then
    begin
      if AEv.Code = kcUp then
        RenameMove(-1)
      else
        RenameMove(1);
      Exit;
    end;
    if (AEv.Code = kcEnter) or (AEv.Code = kcChar) and (AEv.Ch = 13) then
    begin
      RenameConfirm;
      Exit;
    end;
  end;
  if FOutlineOn then
  begin
    if (AEv.Code = kcEsc) then
    begin
      OutlineClose;
      Exit;
    end;
    if (AEv.Code = kcUp) or (AEv.Code = kcDown) then
    begin
      if AEv.Code = kcUp then
        OutlineMove(-1)
      else
        OutlineMove(1);
      Exit;
    end;
    if (AEv.Code = kcEnter) or (AEv.Code = kcChar) and (AEv.Ch = 13) then
    begin
      OutlineJump(FOutlineSel, AEffects);
      Exit;
    end;
    if (AEv.Code = kcChar) and (AEv.Ch < 128) then
    begin
      OutlineFilterKey(Chr(AEv.Ch));
      Exit;
    end;
  end;
  { 审查批次1 medium（2026-11-28）：**references 列表必须有自己的键路**。
    旧实现只绘制面板（FRefState 的 Rows/Selected 传给 Problems 渲染），
    页脚却承诺「Enter 跳转 ↑↓ 选择 1-4 筛选 Esc 关闭」，而 KeyOp 全程没有
    FRefState 分支 —— 于是 Esc 落到 FEd.KeyOp → ekoClose，**干净面直接关页、
    脏面先 arm「丢弃」再按一次即丢改动**；↑↓/Enter 也可能被编辑器吃掉。
    属典型「有 UI 承诺、无输入路由」。现按 Outline 同形补齐。 }
  if FRefState.Active then
  begin
    if (AEv.Code = kcEsc) then
    begin
      ReferencesClose;
      Exit;
    end;
    if (AEv.Code = kcUp) or (AEv.Code = kcDown) then
    begin
      if AEv.Code = kcUp then
        ReferenceMove(-1)
      else
        ReferenceMove(1);
      Exit;
    end;
    if (AEv.Code = kcEnter) or (AEv.Code = kcChar) and (AEv.Ch = 13) then
    begin
      if ReferenceJump(ReferenceSelected, AEffects) then
        Result := 1;
      Exit;
    end;
  end;
  { T4.6 导航键路：必须在 FEd.KeyOp 之前（Alt 前缀由页控层消费）。 }
  LNavEffects := NavKey(AEv, AEffects);
  if LNavEffects >= 0 then
  begin
    Result := LNavEffects;
    Exit;
  end;
  { T6.2 L3：F8/Shift+F8 循环问题并跳转；Alt+P 或 Ctrl+Shift+M 开合问题
    面板。放在导航键之后：Alt+P 不是 R/M/G 前缀，NavKey 解臂后原键照走。 }
  if (AEv.Code = kcF) and (AEv.F = 8) then
  begin
    if kmShift in AEv.Modifiers then
      ProblemStep(-1, AEffects)
    else
      ProblemStep(1, AEffects);
    if System.Length(AEffects) > 0 then
      Result := 1;
    Exit;
  end;
  if ((AEv.Code = kcChar) and (kmAlt in AEv.Modifiers) and
      (not (kmCtrl in AEv.Modifiers)) and
      ((AEv.Ch = Ord('p')) or (AEv.Ch = Ord('P')))) or
     ((AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
      (kmShift in AEv.Modifiers) and
      ((AEv.Ch = Ord('m')) or (AEv.Ch = Ord('M')))) then
  begin
    ToggleProblems;
    Exit;
  end;
  { E5 手动补全：Ctrl+Space（终端送 kcChar/Ch=32/kmCtrl）在任意位置开面。 }
  if (AEv.Code = kcChar) and (AEv.Ch = 32) and (kmCtrl in AEv.Modifiers) and
    (not (kmAlt in AEv.Modifiers)) then
  begin
    CompOpen('', True);
    Exit;
  end;
  { E3-T7 外部变更 F5：干净面重走打开入口（窄口读盘 → verdict 门 → 建面，
    本单元不碰盘）；脏面生产路径由 loop 先接走做安全合并，本分支保留为
    直接驱动页面的 fail-soft（保存前重载会丢改动，不静默）。}
  if (AEv.Code = kcF) and (AEv.F = 5) then
  begin
    if FEd.MultiActive then
      FEd.MultiCollapse;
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
    旁路）。无选区不拦——core 吞键语义不变。T5.1：多光标时复制集合并按
    选区集合裁剪（一次批量撤销）。 }
  if (FCopy <> nil) and (AEv.Code = kcChar) and
    (kmCtrl in AEv.Modifiers) and (not (kmAlt in AEv.Modifiers)) and
    ((AEv.Ch = Ord('c')) or (AEv.Ch = Ord('C')) or
     (AEv.Ch = Ord('x')) or (AEv.Ch = Ord('X'))) then
  begin
    if FEd.MultiActive then
    begin
      LPasteText := FEd.MultiSelectedText;
      if LPasteText <> '' then
        FCopy(LPasteText);
      if (AEv.Ch = Ord('x')) or (AEv.Ch = Ord('X')) then
        FEd.MultiCut;
      Exit;
    end;
    if FEd.HasSelection then
      FCopy(FEd.SelectedText);
  end;
  { 查找态（E3-T2）：F3/Shift+F3 与 Ctrl+N/Ctrl+P 循环命中（环绕）；
    Esc 首按只清查找装饰，再按才进 core 的关页/丢弃臂。 }
  if (AEv.Code = kcF) and (AEv.F = 3) then
  begin
    if FEd.MultiActive then
      FEd.MultiCollapse;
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
  { T4.3 统一剪贴板读路径：正文 Ctrl+V 系统优先（ReadClipboardText 外部
    命令链经会话注入），成功 → PasteText 按焦点/选区路由；失败/无文本 →
    不拦截，让 FEd.KeyOp 走 core 内建 FClipboard 兜底（D17 修复：系统读
    路径可达，同时保持内建回退，既有门测零回归）。 }
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     (not (kmAlt in AEv.Modifiers)) and
     ((AEv.Ch = Ord('v')) or (AEv.Ch = Ord('V'))) and
     (FBarKind = ebkNone) then
  begin
    if ReadPasteText(LPasteText) then
    begin
      if FEd.MultiActive then
        FEd.MultiPaste(LPasteText)
      else
        PasteText(LPasteText);
      Exit;
    end;
    { rkEmpty/rkInternal：落到 core Paste，不写空串、不静默 }
  end;
  LRevBefore := FEd.TokenRevision;
  LOp := FEd.KeyOp(AEv);
  { E5：内容真的变了才走补全自动触发（纯移动/无落键键零成本）。 }
  if FEd.TokenRevision <> LRevBefore then
    CompAfterEdit;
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

function TEditorPageCtl.NavStateJson: string;
begin
  SyncBufferStates;
  Result := EditorNavStateToJson(FNav);
end;

procedure TEditorPageCtl.NavStateRestore(const AJson: string);
var
  LNew: TEditorNavState;
  LErr: string;
begin
  if EditorNavStateFromJson(AJson, LNew, LErr) then
  begin
    FNav := LNew;                      { 坏输入 fail-soft：原态不动 }
    if System.Length(FNav.Buffers) > 0 then
      RestoreBuffersFromNav           { T5.3：多缓冲全量恢复 }
    else
      FoldRestore;                     { T5.2：单文件折叠兼容 }
  end;
end;

function TEditorPageCtl.NavPending: TEditorNavPending;
begin
  Result := FNavPending;
end;

function TEditorPageCtl.NavJumpCount: Integer;
begin
  Result := EditorNavJumpCount(FNav);
end;

procedure TEditorPageCtl.NavGoTo(const APath: string; AByte: Integer;
  out AEffects: array of TTuiEffect);
var
  LClamped: Integer;
begin
  if APath = FEd.PathText then
  begin
    LClamped := AByte;
    if LClamped > Integer(FEd.Editor.ByteLen) then
      LClamped := Integer(FEd.Editor.ByteLen);
    if LClamped < 0 then
      LClamped := 0;
    FEd.Editor.MoveTo(LClamped);
    Exit;
  end;
  { 跨文件：efFileOpen 重入（loop 经窄口读回 → EditorOpen → Open）。
    FNavigateByte 由 Open 成功后消费，恢复目标字节。
    T6.3 L4b：AByte < 0 = 调用方已自行设置待决行列（FNavigateLine/Char），
    此时不覆盖待决字节（Open 里行列优先）。 }
  if AByte >= 0 then
  begin
    FNavigateByte := AByte;
    FNavigateLine := -1;
    FNavigateChar := -1;
  end;
  if System.Length(AEffects) > 0 then
  begin
    AEffects[0].Kind := efFileOpen;
    AEffects[0].Payload := APath;
  end;
end;

function TEditorPageCtl.NavKey(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect): Integer;
var
  LR: TEditorNavKeyResult;
  LPath: string;
  LByte, LStart, LEnd: Integer;
  LText: string;
  LParams: string;
begin
  Result := 0;                         { 默认：已消费、零 effect }
  LR := EditorNavKey(AEv, FNavPending);
  FNavPending := LR.Pending;
  case LR.Action of
    naNone:
      { 非字母解臂：本键不吞，交回正常键路（含被解臂的那个键本身） }
      Result := -1;
    naPendingCancel:
      ;                                { Esc 取消：吞键，不改 buffer }
    naLspDefinition:
    begin
      { T6.3 L4b：Alt+D 定义跳转。params 由 loop 构造（UTF-16/uri 单源），
        与补全/hover 共用同一注入口；能力未声明时零请求 + 显式提示。 }
      if (FCompLsp = nil) or (not FCompLsp.IsEnabled(elfDefinition)) then
        FEd.SetNote('LSP 无定义跳转能力')
      else if Assigned(FCompLspParamsFn) then
      begin
        LParams := FCompLspParamsFn('', True);
        if LParams <> '' then
        begin
          DefinitionStart(LParams);
          FEd.SetNote('跳转定义…');
        end;
      end;
    end;
    naLspReferences:
    begin
      { T6.3 L4b：Alt+F 引用列表。空结果不弹空列表（ReferencesApply 处置）。 }
      if (FCompLsp = nil) or (not FCompLsp.IsEnabled(elfReferences)) then
        FEd.SetNote('LSP 无引用查找能力')
      else if Assigned(FCompLspParamsFn) then
      begin
        LParams := FCompLspParamsFn('', True);
        if LParams <> '' then
        begin
          ReferencesStart(LParams);
          FEd.SetNote('查找引用…');
        end;
      end;
    end;
    naLspCodeAction:
    begin
      { T6.3 L6b：Alt+A 拉取 code action 列表。能力未声明时零请求 + 提示。 }
      if (FCompLsp = nil) or (not FCompLsp.IsEnabled(elfCodeAction)) then
        FEd.SetNote('LSP 无 code action 能力')
      else if Assigned(FCompLspParamsFn) then
      begin
        LParams := FCompLspParamsFn('', True);
        if LParams <> '' then
        begin
          ActionStart(LParams);
          FEd.SetNote('读取代码操作…');
        end;
      end;
    end;
    naLspFormat:
    begin
      { T6.3 L6b：Alt+Shift+F 格式化（一次 ReplaceContent 事务）。 }
      if (FCompLsp = nil) or (not FCompLsp.IsEnabled(elfFormat)) then
        FEd.SetNote('LSP 无格式化能力')
      else if Assigned(FCompLspParamsFn) then
      begin
        LParams := FCompLspParamsFn('', True);
        if LParams <> '' then
        begin
          FormatStart(LParams);
          FEd.SetNote('格式化中…');
        end;
      end;
    end;
    naLspRename:
    begin
      { T6.3 L5b：Alt+E 重命名预览。newName 暂用当前 token 作为占位提示——
        真实实现应由命令面板采集输入（本刀只接「发起 + 预览 + 确认」链路，
        输入 UI 归 T4.5 命令面板）。这里用空名直接提示，避免伪造输入。 }
      FEd.SetNote('重命名需要输入新名（命令面板）');
    end;
    naLspOutline:
    begin
      { T6.3 L7b：Alt+O 大纲。documentSymbol 无能力位（§94），由装配点
        EnableDocumentSymbol 显式使能；未使能时零请求 + 显式提示。 }
      if (FCompLsp = nil) or
        (not FCompLsp.IsEnabled(elfDocumentSymbol)) then
        FEd.SetNote('LSP 无大纲能力')
      else if Assigned(FCompLspParamsFn) then
      begin
        LParams := FCompLspParamsFn('', True);
        if LParams <> '' then
        begin
          OutlineStart(LParams);
          FEd.SetNote('读取符号…');
        end;
      end;
    end;
    naArmRegister, naArmMarkSet, naArmMarkJump:
      FEd.SetNote(EditorNavPendingNote(FNavPending));
    naJumpBack:
    begin
      if EditorNavJumpBack(FNav, LPath, LByte) then
      begin
        NavGoTo(LPath, LByte, AEffects);
        if LPath <> FEd.PathText then
          Result := 1;
      end
      else
        FEd.SetNote('无更早跳转位置');
    end;
    naJumpForward:
    begin
      if EditorNavJumpForward(FNav, LPath, LByte) then
      begin
        NavGoTo(LPath, LByte, AEffects);
        if LPath <> FEd.PathText then
          Result := 1;
      end
      else
        FEd.SetNote('无更新跳转位置');
    end;
    naRegister:
    begin
      { 有选区 = 写入命名寄存器；无选区 = 粘贴该寄存器（单撤销步）。
        两者都不改缺省剪贴板，寄存器是独立会话态。 }
      FEd.Editor.SelectionSpan(LStart, LEnd);
      if LEnd > LStart then
      begin
        LText := FEd.Editor.TextSlice(LStart, LEnd - LStart);
        EditorNavRegPut(FNav, LR.Slot, LText);
        FEd.SetNote('寄存器 ' + UpCase(LR.Slot) + ' ← ' +
          IntToStr(System.Length(LText)) + ' 字节');
      end
      else
      begin
        LText := EditorNavRegGet(FNav, LR.Slot);
        if LText = '' then
          FEd.SetNote('寄存器 ' + UpCase(LR.Slot) + ' 为空')
        else
        begin
          PasteText(LText);
          FEd.SetNote('寄存器 ' + UpCase(LR.Slot) + ' → ' +
            IntToStr(System.Length(LText)) + ' 字节');
        end;
      end;
    end;
    naMarkSet:
    begin
      if EditorNavMarkPut(FNav, LR.Slot, FEd.PathText, FEd.CaretByte) then
        FEd.SetNote('mark ' + LR.Slot + ' 已置')
      else
        FEd.SetNote('mark ' + LR.Slot + ' 置失败');
    end;
    naMarkJump:
    begin
      if EditorNavMarkGet(FNav, LR.Slot, LPath, LByte) then
      begin
        { 跳前把「当前位置」与「目标位置」依次入 jumplist，使 Ctrl+O
          能回到原点、Ctrl+I 再前进（浏览器/Vim 同形）。 }
        EditorNavJumpPush(FNav, FEd.PathText, FEd.CaretByte);
        EditorNavJumpPush(FNav, LPath, LByte);
        NavGoTo(LPath, LByte, AEffects);
        if LPath <> FEd.PathText then
          Result := 1;
      end
      else
        FEd.SetNote('mark ' + LR.Slot + ' 未置');
    end;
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
  { T4.1：模型 note 优先（非法正则等显式态）；FBarNote 保留兼容。 }
  if FBarModel.NoteText <> '' then
    Exit(FBarModel.NoteText);
  if FBarNote <> '' then
    Exit(FBarNote);
  if FBarKind = ebkGoto then
    Exit('▸:' + FBarModel.GotoText);
  if FBarKind = ebkNone then
    Exit('');
  LS := Default(TEditorFindBarState);
  LS.Query := FBarModel.QueryText;
  LS.Replace := FBarModel.ReplaceText;
  LS.Hits := FEd.FindHitCount;
  LS.Cur := FEd.FindCursor;
  LS.Field := FBarModel.Field;
  LS.ReplaceMode := FBarKind = ebkReplace;
  LS.WholeWord := FBarModel.WholeWord;
  LS.Regex := FBarModel.Regex;
  LS.ExplicitCase := FBarModel.ExplicitCase;
  LS.UnicodeFold := FBarModel.UnicodeFold;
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
  LSel, LPre: string;
begin
  CompClose;                             { 栏与弹层互斥：栏开即收弹层 }
  FBarNote := '';
  LPre := FEd.FindQuery;
  { 选区预填（单行选区）：Ctrl+F 直接查选中词；多行选区留上次查询。 }
  if (AKind <> ebkGoto) and (LPre = '') and (FEd.Editor <> nil) and
     FEd.Editor.HasSelection then
  begin
    LSel := FEd.Editor.SelectedText;
    if (LSel <> '') and (System.Pos(#10, LSel) = 0) then
      LPre := LSel;
  end;
  FBarModel.Open(AKind, LPre);
  SyncBarFields;
  if AKind <> ebkGoto then
    ResearchFind;                        { flags 装配单源（regex/fold/case） }
end;

procedure TEditorPageCtl.BarClose(AClearFind: Boolean);
begin
  if AClearFind then
    FEd.FindClose;
  FBarModel.Close;
  SyncBarFields;
  FBarNote := '';
end;

{ R882 T0.3：单行栏字段的粘贴归一——CR/LF 折成一个空格（不把多行字面
  塞进单行字段），其余 UTF-8 字节原样保留。 }
procedure TEditorPageCtl.BarChanged(AResearch: Boolean);
begin
  FBarNote := '';
  if AResearch and (FBarKind <> ebkGoto) then
    ResearchFind;
end;

{ T4.1：栏状态 → 编辑面查找（flags 装配单源 + 非法正则 fail-soft）。
  EditorFindTryCompile 失败 → 清空命中集 + 模型 note 显示错误，不重扫、
  不写 buffer（显式空态，合 CONTRACT §26 借鉴的 opencode 显式态）。 }
procedure TEditorPageCtl.ResearchFind;
var
  LFlags: TEditorFindFlags;
  LErr: string;
begin
  SyncBarFields;
  { 形参序 = (query, wholeWord, regex, unicodeFold, explicitCase)。
    T4.1：UnicodeFold 是**显式开关**（Alt+F），默认关——默认走既有 ASCII
    字面量快路径，1MiB find 门零回归。regex 优先，不叠 fold。 }
  LFlags := EditorFindFlagsOfEx(FBarModel.QueryText, FBarModel.WholeWord,
    FBarModel.Regex, FBarModel.UnicodeFold, FBarModel.ExplicitCase);
  if not EditorFindTryCompile(FBarModel.QueryText, LFlags, LErr) then
  begin
    FEd.FindClose;
    FBarModel.SetNote('非法正则：' + LErr);
    Exit;
  end;
  FBarModel.ClearNote;
  FEd.FindBeginEx(FBarModel.QueryText, LFlags);
end;

{ 模型 → FBar* 兼容投影（BarCommit/BarReplaceAll/旧读口零改语义）。 }
procedure TEditorPageCtl.SyncBarFields;
begin
  FBarKind := FBarModel.Kind;
  FBarField := FBarModel.Field;
  FBarQuery := FBarModel.QueryText;
  FBarReplace := FBarModel.ReplaceText;
  FBarGoto := FBarModel.GotoText;
  FBarWhole := FBarModel.WholeWord;
end;

function TEditorPageCtl.BarPasteText(const AText: string): Boolean;
var
  LText: string;
  LResearch: Boolean;
begin
  Result := FBarKind <> ebkNone;
  if (not Result) or (AText = '') then
    Exit;
  { T4.1：goto 段数字过滤 + 8 位帽已在纯模型 ApplyPaste 内收口；非 goto
    段仍走既有 EditorBarPasteSanitize（CR/LF 归一单源），由模型插光标。 }
  if FBarKind = ebkGoto then
    LText := AText
  else
    LText := EditorBarPasteSanitize(AText);
  if LText = '' then
    Exit;
  FBarModel.ApplyPaste(LText);
  LResearch := (FBarKind <> ebkGoto) and (FBarModel.Field = 0);
  SyncBarFields;
  BarChanged(LResearch);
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
  LTruncated: Boolean;
begin
  LN := FEd.ReplaceAllOccurrences(FBarReplace, LTruncated);
  if LTruncated then
    FBarNote := kEditorBarTooManyHits
  else if LN <= 0 then
    FBarNote := kEditorBarNoHit
  else
    FBarNote := IntToStr(LN) + ' 处已替换';
end;

{ ---- E5 补全弹层 / 参数提示 ---- }

{ 弹层关闭：只清在场态与源快照；抑制词保留（Esc 的语义是「这个词别再弹」）。
  旧弹层覆盖的行全部失效——行缓存探针被弹层像素顶掉，但显式失效可保证
  下一帧一定重绘，不依赖探针碰巧不同。 }
procedure TEditorPageCtl.CompLspSetPort(const APort: IEditorLspPort);
begin
  { 端口切换（开文件 / 换语言服务器 / 关闭）：旧 pending 全部取消，协调器
    重建。能力门由 CompLspSetCapabilities 单独喂，避免端口与能力必须同时到。 }
  if FCompLsp <> nil then
    FCompLsp.CancelAll;
  FCompLsp := TEditorLspRequests.Create(APort);
  FCompLspRequested := False;
  FCompLspWanted := False;
  FCompLspTriggerOk := False;
end;

function TEditorPageCtl.CompLspPoll(ACurrentPos, ACurrentDocVersion: Int64;
  AValidateStale: Boolean; out AResults: TEditorLspResultArray): Integer;
begin
  AResults := nil;
  if FCompLsp = nil then
    Exit(0);
  Result := FCompLsp.Poll(ACurrentPos, ACurrentDocVersion, AValidateStale,
    AResults);
end;

function TEditorPageCtl.CompLspIsEnabled(AFeature: TEditorLspFeature): Boolean;
begin
  Result := (FCompLsp <> nil) and FCompLsp.IsEnabled(AFeature);
end;

procedure TEditorPageCtl.CompLspSetCapabilities(
  const ACaps: TEditorLspCapabilities; const AInitResultJson: string);
begin
  if FCompLsp = nil then
    Exit;
  { 能力门：asked-for ∧ server-advertised 的交集（解析在 loop 层走 bridge 单源）。
    空 initJson = 未就绪 → 全关 → 零请求，本地补全照常。 }
  FCompLsp.SetCapabilities(ACaps);
  { T6.3 L7b：位图无 documentSymbol 位 → 按 initialize 原文的
    documentSymbolProvider 显式使能（单源在 editor.lsp.requests）。
    空 initJson = 未就绪 → 不使能 → 零请求。 }
  if EditorLspServerHasDocumentSymbol(AInitResultJson) then
    EnableDocumentSymbol
  else
    FCompLsp.DisableFeature(elfDocumentSymbol);
  { 触发字符判定需要 initialize 原文（纯函数单源在 editor.lsp.complete）。 }
  FCompLspInitJson := AInitResultJson;
  FCompLspTriggerOk := AInitResultJson <> '';
end;

procedure TEditorPageCtl.CompLspCancel;
begin
  if FCompLsp = nil then
    Exit;
  FCompLsp.Cancel(elfCompletion);
  FCompLspRequested := False;
end;

function TEditorPageCtl.CompLspActive: Boolean;
begin
  Result := FCompLspRequested;
end;

function TEditorPageCtl.CompOpenState: Boolean;
begin
  Result := FCompOpen;
end;

procedure TEditorPageCtl.CompProbeOpen(const APrefix: string);
begin
  CompOpen(APrefix, True);
end;

procedure TEditorPageCtl.CompProbeClose;
begin
  CompClose;
end;

procedure TEditorPageCtl.CompProbeAfterEdit;
begin
  CompAfterEdit;
end;

function TEditorPageCtl.CompItemCount: Integer;
begin
  Result := System.Length(FCompItems);
end;

function TEditorPageCtl.CompItemText(AIndex: Integer): string;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FCompItems)) then
    Exit('');
  Result := FCompItems[AIndex].Text;
end;

function TEditorPageCtl.CompLspPendingId: Int64;
begin
  if FCompLsp = nil then
    Exit(0);
  Result := FCompLsp.PendingId(elfCompletion);
end;

function TEditorPageCtl.CompLspStaleCount: Integer;
begin
  Result := FCompLspStale;
end;

function TEditorPageCtl.CompLspAppliedCount: Integer;
begin
  Result := FCompLspApplied;
end;

function TEditorPageCtl.CompLspErrorCount: Integer;
begin
  Result := FCompLspError;
end;

function TEditorPageCtl.CaretByteProbe: Int64;
begin
  Result := 0;
  if FEd.Editor <> nil then
    Result := FEd.Editor.CaretByte;
end;

{ ── T6.3 L3b：hover 浮层 ── }

procedure TEditorPageCtl.HoverStart(const AParamsJson: string);
var
  LId: Int64;
begin
  { T3.2 L1：页控只管 LSP 请求编排；状态记入模型（零间接层）。 }
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfHover) then
    Exit;                              { 能力未声明：零请求、零浮层 }
  LId := FCompLsp.Request(elfHover, AParamsJson, FEd.Editor.CaretByte,
    FDocVersion);
  if LId = 0 then
    Exit;
  FHoverState.NoteRequested(FEd.Editor.CaretByte, FDocVersion);
end;

procedure TEditorPageCtl.HoverApply(const AResult: TEditorLspResult);
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfHover) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    FHoverState.NoteError;             { 错误/超时/取消：不弹、不重试 }
    Exit;
  end;
  if FEd.Editor = nil then
    Exit;
  FHoverState.ApplyResult(AResult, FEd.Editor.CaretByte, FDocVersion);
end;

procedure TEditorPageCtl.HoverClose;
begin
  if FCompLsp <> nil then
    FCompLsp.Cancel(elfHover);
  FHoverState.Close;
end;

function TEditorPageCtl.HoverActive: Boolean;
begin
  Result := FHoverState.Active;
end;

function TEditorPageCtl.HoverRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const ATheme: TSessionTheme): Boolean;
var
  LPlace: TLspInfoRect;
  LHover: TEditorLspHover;
begin
  Result := False;
  if (not FHoverState.Active) or (ABuf = nil) then
    Exit;
  LHover := FHoverState.Content;
  if not EditorLspHoverVisible(LHover) then
    Exit;
  LPlace := SessionViewLspHoverRender(ABuf, AArea, AAnchorX, AAnchorY,
    LHover, FHoverState.Title, ATheme);
  Result := LPlace.Placed;
end;

procedure TEditorPageCtl.HoverRenderOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LHover: TEditorLspHover;
begin
  if (not FHoverState.Active) or (ABuf = nil) then
    Exit;
  LHover := FHoverState.Content;
  if not EditorLspHoverVisible(LHover) then
    Exit;
  { 可用区 = 编辑面整块；锚点用补全已算好的 caret 屏幕坐标（同一单源）。 }
  SessionViewLspHoverRender(ABuf, ALayout.Side, FCompCaretX, FCompCaretY,
    LHover, FHoverState.Title, FTheme);
end;

procedure TEditorPageCtl.SignatureRenderOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LContent: TEditorLspSignatureHelp;
begin
  if (not FSigState.Active) or (ABuf = nil) then
    Exit;
  LContent := FSigState.Content;
  if not EditorLspSignatureVisible(LContent) then
    Exit;
  SessionViewLspSignatureRender(ABuf, ALayout.Side, FCompCaretX,
    FCompCaretY, LContent, FTheme);
end;

function TEditorPageCtl.HoverLineCount: Integer;
begin
  Result := FHoverState.LineCount;
end;

function TEditorPageCtl.HoverLine(AIndex: Integer): string;
begin
  Result := FHoverState.Line(AIndex);
end;

function TEditorPageCtl.HoverStaleCount: Integer;
begin
  Result := FHoverState.StaleCount;
end;

function TEditorPageCtl.HoverAppliedCount: Integer;
begin
  Result := FHoverState.AppliedCount;
end;

function TEditorPageCtl.HoverErrorCount: Integer;
begin
  Result := FHoverState.ErrorCount;
end;

procedure TEditorPageCtl.SignatureLspStart(const AParamsJson: string);
var
  LId: Int64;
  LWin, LName: string;
  LStart, LIdx: Integer;
  LCaret: Integer;
begin
  { 上下文闸：不在未闭合 '(' 内就不发（复用 EditorSignatureContext 单源，
    与本地提示同一判据）。这条闸在页控而非 loop，因为只有页控有 caret 窗口。 }
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfSignature) then
    Exit;
  LCaret := FEd.CaretByte;
  LWin := FEd.CaretWindow(CODE888_TUI_EDIT_SIGNATURE_BACK, 0, LStart);
  if LWin = '' then
    Exit;
  if not EditorSignatureContext(LWin, LCaret - LStart, LName, LIdx) then
    Exit;
  LId := FCompLsp.Request(elfSignature, AParamsJson, LCaret, FDocVersion);
  if LId = 0 then
    Exit;
  FSigState.NoteRequested(LCaret, FDocVersion);
end;

procedure TEditorPageCtl.SignatureLspApply(const AResult: TEditorLspResult);
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfSignature) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    FSigState.NoteError;
    Exit;
  end;
  if FEd.Editor = nil then
    Exit;
  FSigState.ApplyResult(AResult, FEd.Editor.CaretByte, FDocVersion);
end;

procedure TEditorPageCtl.SignatureLspClose;
begin
  if FCompLsp <> nil then
    FCompLsp.Cancel(elfSignature);
  FSigState.Close;
end;

function TEditorPageCtl.SignatureLspActive: Boolean;
begin
  Result := FSigState.Active;
end;

function TEditorPageCtl.SignatureText: string;
begin
  { LSP 结果优先；模型组装 i/n 尾巴。无结果时回退本地（依赖 FEd，留页控）。 }
  Result := FSigState.LspText;
  if Result <> '' then
    Exit;
  Result := SignatureHint;
end;

function TEditorPageCtl.SignatureRender(ABuf: TBuffer; const AArea: TRect;
  AAnchorX, AAnchorY: Integer; const ATheme: TSessionTheme): Boolean;
var
  LPlace: TLspInfoRect;
  LContent: TEditorLspSignatureHelp;
begin
  Result := False;
  if (not FSigState.Active) or (ABuf = nil) then
    Exit;
  LContent := FSigState.Content;
  if not EditorLspSignatureVisible(LContent) then
    Exit;
  LPlace := SessionViewLspSignatureRender(ABuf, AArea, AAnchorX, AAnchorY,
    LContent, ATheme);
  Result := LPlace.Placed;
end;

function TEditorPageCtl.SignatureLspVisible: Boolean;
begin
  Result := FSigState.Active and
    EditorLspSignatureVisible(FSigState.Content);
end;

function TEditorPageCtl.SignatureLspStaleCount: Integer;
begin
  Result := FSigState.StaleCount;
end;

function TEditorPageCtl.SignatureLspAppliedCount: Integer;
begin
  Result := FSigState.AppliedCount;
end;

function TEditorPageCtl.SignatureLspErrorCount: Integer;
begin
  Result := FSigState.ErrorCount;
end;

procedure TEditorPageCtl.DefinitionStart(const AParamsJson: string);
begin
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfDefinition) then
    Exit;
  FCompLsp.Request(elfDefinition, AParamsJson, FEd.Editor.CaretByte,
    FDocVersion);
end;

procedure TEditorPageCtl.DefinitionApply(const AResult: TEditorLspResult;
  out AEffects: array of TTuiEffect);
var
  LSet: TEditorLspLocationSet;
  LLoc: TEditorLspLocation;
  LByte: Int64;
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfDefinition) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FDefError);
    Exit;
  end;
  LSet.Items := nil;
  LSet.Count := 0;
  LSet.CurrentFileCount := 0;
  LSet.Truncated := False;
  LspParseLocationsForJump(AResult.PayloadJson, FEd.PathText, LSet);
  if not EditorLspLocationsVisible(LSet) then
  begin
    { 无定义（null / 空数组）：显式提示而非静默——用户按了键要有反应。 }
    Inc(FDefStale);
    Exit;
  end;
  LLoc := EditorLspFirstLocation(LSet);
  { 跳转换位置：补全/浮层状态不再可信（与问题面板跳转同处置）。 }
  CompClose;
  HoverClose;
  SignatureLspClose;
  if LLoc.InCurrentFile or
    ((LLoc.Path <> '') and (LLoc.Path = FEd.PathText)) then
  begin
    if FEd.Editor = nil then
      Exit;
    { 同文件：按 LSP 行列在**当前** buffer 重新换算（不信任旧字节）。 }
    LByte := ResolveDiagPosition(LLoc.Line, LLoc.Character);
    if LByte > FEd.Editor.ByteLen then
      LByte := FEd.Editor.ByteLen;
    if LByte < 0 then
      LByte := 0;
    FEd.Editor.MoveTo(Integer(LByte));
    Exit;
  end;
  if LLoc.Path = '' then
    Exit;                              { 非 file URI：不静默乱跳 }
  { 跨文件：目标文件尚未打开，无法预先换算字节——记录 LSP 行列，由 Open
    成功后用同一 `ResolveDiagPosition` 换算并定位（停在定义处，不是文首）。
    efFileOpen 仍走既有 NavGoTo 通道。 }
  FNavigateLine := LLoc.Line;
  FNavigateChar := LLoc.Character;
  NavGoTo(LLoc.Path, -1, AEffects);
end;

function TEditorPageCtl.DefinitionStaleCount: Integer;
begin
  Result := FDefStale;
end;

function TEditorPageCtl.DefinitionErrorCount: Integer;
begin
  Result := FDefError;
end;

{ ── T6.3 L4b：references 列表 ── }

procedure TEditorPageCtl.ReferencesStart(const AParamsJson: string);
var
  LPos: Int64;
begin
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfReferences) then
    Exit;
  LPos := FEd.Editor.CaretByte;
  FRefState.NoteRequested2(LPos, FDocVersion,
    FCompLsp.Request(elfReferences, AParamsJson, LPos, FDocVersion) <> 0);
end;

procedure TEditorPageCtl.ReferencesApply(const AResult: TEditorLspResult);
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfReferences) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    FRefState.NoteError2;
    Exit;
  end;
  if FEd.Editor = nil then
    Exit;
  FRefState.ApplyResult(AResult, FDocVersion, FEd.PathText);
end;

procedure TEditorPageCtl.ReferencesClose;
begin
  if FCompLsp <> nil then
    FCompLsp.Cancel(elfReferences);
  FRefState.Close2;
end;

function TEditorPageCtl.ReferencesActive: Boolean;
begin
  Result := FRefState.Active;
end;

function TEditorPageCtl.ReferenceCount: Integer;
begin
  Result := FRefState.Count;
end;

function TEditorPageCtl.ReferenceText(AIndex: Integer): string;
begin
  if (not FRefState.Active) or (AIndex < 0) or
    (AIndex >= FRefState.Count) then
    Exit('');
  Result := FRefState.TextOf(AIndex, FEd.PathText);
end;

function TEditorPageCtl.ReferenceJump(AIndex: Integer;
  out AEffects: array of TTuiEffect): Boolean;
var
  LLoc: TEditorLspLocation;
  LByte: Int64;
begin
  Result := False;
  if (not FRefState.Active) or (AIndex < 0) or
    (AIndex >= FRefState.Count) then
    Exit;
  LLoc := FRefState.Item(AIndex);
  CompClose;
  HoverClose;
  SignatureLspClose;
  ReferencesClose;                     { 跳转即关列表（与问题面板同处置） }
  if LLoc.InCurrentFile or
    ((LLoc.Path <> '') and (LLoc.Path = FEd.PathText)) then
  begin
    if FEd.Editor = nil then
      Exit;
    LByte := ResolveDiagPosition(LLoc.Line, LLoc.Character);
    if LByte > FEd.Editor.ByteLen then
      LByte := FEd.Editor.ByteLen;
    if LByte < 0 then
      LByte := 0;
    FEd.Editor.MoveTo(Integer(LByte));
    Exit(True);
  end;
  if LLoc.Path = '' then
    Exit;
  FNavigateLine := LLoc.Line;          { 与 definition 同：行列待 Open 后换算 }
  FNavigateChar := LLoc.Character;
  NavGoTo(LLoc.Path, -1, AEffects);
  Result := True;
end;

procedure TEditorPageCtl.ReferenceMove(ADelta: Integer);
begin
  FRefState.MoveSelection(ADelta);
end;

function TEditorPageCtl.ReferenceSelected: Integer;
begin
  Result := FRefState.Selected;
end;

function TEditorPageCtl.ReferencesStaleCount: Integer;
begin
  Result := FRefState.StaleCount;
end;

function TEditorPageCtl.ReferencesErrorCount: Integer;
begin
  Result := FRefState.ErrorCount;
end;

procedure TEditorPageCtl.EnableDocumentSymbol;
begin
  { T6.0 的 11 位能力集没有 documentSymbol 位；server-advertised 由装配点
    判定后显式使能，禁止伪造第 12 位（CONTRACT §94 A）。 }
  if FCompLsp <> nil then
    FCompLsp.EnableFeature(elfDocumentSymbol);
end;

procedure TEditorPageCtl.OutlineStart(const AParamsJson: string);
begin
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfDocumentSymbol) then
    Exit;                              { 未使能：零请求（菜单灰显由调用方） }
  FOutlineReqPos := FEd.Editor.CaretByte;
  FOutlineReqVersion := FDocVersion;
  FCompLsp.Request(elfDocumentSymbol, AParamsJson, FOutlineReqPos,
    FOutlineReqVersion);
end;

procedure TEditorPageCtl.OutlineApply(const AResult: TEditorLspResult);
var
  LN: Integer;
  LRow: Integer;
  LCol: Integer;
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfDocumentSymbol) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FOutlineError);
    Exit;
  end;
  { 迟到校验：换文件/改内容后旧符号树不能挂到新文档上。 }
  if (AResult.DocVersion <> FOutlineReqVersion) or
    (FDocVersion <> FOutlineReqVersion) then
  begin
    Inc(FOutlineStale);
    Exit;
  end;
  FOutlineTree.Nodes := nil;
  FOutlineTree.Roots := nil;
  FOutlineTree.Count := 0;
  FOutlineTree.Truncated := False;
  FOutlineTree.FlatOnly := False;
  if not LspParseDocumentSymbols(AResult.PayloadJson, FDiagUri,
    FOutlineTree) then
  begin
    FOutlineOn := False;               { 空/畸形/全被 uri 过滤：不弹空面板 }
    Exit;
  end;
  OutlineBuildRows;
  FOutlineOn := System.Length(FOutlineView) > 0;
end;

procedure TEditorPageCtl.OutlineBuildRows;
var
  LI, LN, LIdx: Integer;
  LPrefix: string;
begin
  { 过滤视图（大小写不敏感 + 保留祖先）→ problem 行（真复用既有面板绘制，
    缩进按 Depth 加，不造第二套列表控件）。 }
  FOutlineView := EditorLspSymbolsFiltered(FOutlineTree, FOutlineFilter);
  System.SetLength(FOutlineRows, System.Length(FOutlineView));
  LN := 0;
  for LI := 0 to System.Length(FOutlineView) - 1 do
  begin
    LIdx := FOutlineView[LI];
    if (LIdx < 0) or (LIdx >= FOutlineTree.Count) then
      Continue;
    LPrefix := '';
    while System.Length(LPrefix) < FOutlineTree.Nodes[LIdx].Depth * 2 do
      LPrefix := LPrefix + ' ';
    FOutlineRows[LN].Uri := FDiagUri;
    FOutlineRows[LN].Path := FEd.PathText;
    FOutlineRows[LN].Severity := edsInformation;
    FOutlineRows[LN].Line := FOutlineTree.Nodes[LIdx].Line;
    FOutlineRows[LN].Character := FOutlineTree.Nodes[LIdx].Character;
    FOutlineRows[LN].StartByte := 0;
    FOutlineRows[LN].EndByte := 0;
    FOutlineRows[LN].Message := LPrefix +
      EditorLspSymbolText(FOutlineTree, LIdx, ' ');
    FOutlineRows[LN].Source := '';
    FOutlineRows[LN].Code := '';
    Inc(LN);
  end;
  System.SetLength(FOutlineRows, LN);
  if FOutlineSel >= LN then
    FOutlineSel := LN - 1;
  if FOutlineSel < 0 then
    FOutlineSel := 0;
end;

procedure TEditorPageCtl.OutlineClose;
begin
  if FCompLsp <> nil then
    FCompLsp.Cancel(elfDocumentSymbol);
  FOutlineOn := False;
  FOutlineTree.Nodes := nil;
  FOutlineTree.Roots := nil;
  FOutlineTree.Count := 0;
  FOutlineRows := nil;
  FOutlineView := nil;
  FOutlineFilter := '';
  FOutlineSel := 0;
  FOutlineReqPos := -1;
  FOutlineReqVersion := -1;
end;

function TEditorPageCtl.OutlineActive: Boolean;
begin
  Result := FOutlineOn;
end;

function TEditorPageCtl.OutlineCount: Integer;
begin
  if not FOutlineOn then
    Exit(0);
  Result := System.Length(FOutlineRows);
end;

function TEditorPageCtl.OutlineText(AIndex: Integer): string;
begin
  if (not FOutlineOn) or (AIndex < 0) or
    (AIndex >= System.Length(FOutlineRows)) then
    Exit('');
  Result := FOutlineRows[AIndex].Message;
end;

function TEditorPageCtl.OutlineJump(AIndex: Integer;
  out AEffects: array of TTuiEffect): Boolean;
var
  LIdx, LRow, LCol, LByte: Integer;
  LPath: string;
begin
  Result := False;
  if (not FOutlineOn) or (AIndex < 0) or
    (AIndex >= System.Length(FOutlineView)) then
    Exit;
  LIdx := FOutlineView[AIndex];
  if (LIdx < 0) or (LIdx >= FOutlineTree.Count) then
    Exit;
  LRow := FOutlineTree.Nodes[LIdx].Line;
  LCol := FOutlineTree.Nodes[LIdx].Character;
  { 与 definition/references 同一路径：同文件按 LSP 行列在当前 buffer
    重新换算，不信任发布时的字节。 }
  if FEd.Editor = nil then
    Exit;
  LByte := Integer(ResolveDiagPosition(LRow, LCol));
  if LByte > Integer(FEd.Editor.ByteLen) then
    LByte := Integer(FEd.Editor.ByteLen);
  if LByte < 0 then
    LByte := 0;
  FEd.Editor.MoveTo(LByte);
  OutlineClose;                        { 跳转即关面板 }
  Result := True;
end;

procedure TEditorPageCtl.OutlineMove(ADelta: Integer);
begin
  if (not FOutlineOn) or (System.Length(FOutlineRows) = 0) then
    Exit;
  FOutlineSel := FOutlineSel + ADelta;
  if FOutlineSel < 0 then
    FOutlineSel := System.Length(FOutlineRows) - 1;
  if FOutlineSel >= System.Length(FOutlineRows) then
    FOutlineSel := 0;
end;

procedure TEditorPageCtl.OutlineFilterKey(ACh: Char);
begin
  if not FOutlineOn then
    Exit;
  if (ACh = #8) or (ACh = #127) then
  begin
    if FOutlineFilter <> '' then
      FOutlineFilter := System.Copy(FOutlineFilter, 1,
        System.Length(FOutlineFilter) - 1);
  end
  else if ACh >= ' ' then
    FOutlineFilter := FOutlineFilter + ACh;
  OutlineBuildRows;
  FOutlineOn := System.Length(FOutlineView) > 0;
end;

function TEditorPageCtl.OutlineFilterText: string;
begin
  Result := FOutlineFilter;
end;

function TEditorPageCtl.OutlineSelected: Integer;
begin
  if not FOutlineOn then
    Exit(-1);
  Result := FOutlineSel;
end;

function TEditorPageCtl.OutlineStaleCount: Integer;
begin
  Result := FOutlineStale;
end;

function TEditorPageCtl.OutlineErrorCount: Integer;
begin
  Result := FOutlineError;
end;

function TEditorPageCtl.BreadcrumbText: string;
var
  LRow, LCol: Integer;
  LPath: TEditorLspIndexArray;
begin
  Result := '';
  if (not EditorLspSymbolsVisible(FOutlineTree)) or (FEd.Editor = nil) then
    Exit;
  FEd.Editor.CursorRowCol(LRow, LCol);
  LPath := EditorLspSymbolPathAt(FOutlineTree, LRow, LCol);
  if System.Length(LPath) = 0 then
    Exit;
  Result := ' · ' + EditorLspBreadcrumbText(FOutlineTree, LPath, ' > ');
end;

{ ── T6.3 L5b：rename 预览 ── }

procedure TEditorPageCtl.RenameStart(const AParamsJson, ANewName: string);
begin
  if (FCompLsp = nil) or (AParamsJson = '') or (ANewName = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfRename) then
    Exit;                              { 能力未声明：零请求 + 调用方灰显 }
  FRenameNewName := ANewName;
  FRenameReqPos := FEd.Editor.CaretByte;
  FRenameReqVersion := FDocVersion;
  FCompLsp.Request(elfRename, AParamsJson, FRenameReqPos,
    FRenameReqVersion);
end;

{ 版本快照查询回调：只认当前文档（其余文件不在 buffer 里，返回 -1 不校验）。 }
function TEditorPageCtl.RenameVersionOf(const APath: string): Int64;
begin
  if (FEd.Editor <> nil) and ((APath = '') or (APath = FEd.PathText)) then
    Result := FDocVersion
  else
    Result := -1;
end;

{ 全文查询回调：只认当前文档。其他文件返回空串 → 叶按 elcMalformed 整单
  拒绝（**绝不猜字节**，这是叶的设计契约）。 }
function TEditorPageCtl.RenameTextOf(const APath: string): string;
begin
  if (FEd.Editor <> nil) and ((APath = '') or (APath = FEd.PathText)) then
    Result := FEd.EditorContent
  else
    Result := '';
end;

procedure TEditorPageCtl.RenameApply(const AResult: TEditorLspResult);
var
  LN, LI: Integer;
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfRename) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FRenameError);
    Exit;
  end;
  { 迟到校验：发起后文档变了，旧提案的字节偏移不可信。 }
  if (AResult.DocVersion <> FRenameReqVersion) or
    (FDocVersion <> FRenameReqVersion) then
  begin
    Inc(FRenameStale);
    Exit;
  end;
  FRenameProposal.Files := nil;
  FRenameProposal.FileCount := 0;
  FRenameProposal.EditCount := 0;
  FRenameProposal.Conflict := elcNone;
  FRenameProposal.ConflictPath := '';
  FRenameProposal.ConflictDetail := '';
  LspParseWorkspaceEdit(AResult.PayloadJson, FDiagUri, @RenameTextOf,
    @RenameVersionOf, FRenameProposal);
  { 冲突（版本/越界/重叠/过多/畸形/空）→ 不弹预览，状态行给具名原因。 }
  if FRenameProposal.Conflict <> elcNone then
  begin
    FRenameOn := False;
    Inc(FRenameError);
    Exit;
  end;
  if not EditorLspProposalVisible(FRenameProposal) then
  begin
    FRenameOn := False;
    Exit;
  end;
  { 预览行：复用问题面板几何（每文件一行 + 编辑处数/行差）。 }
  System.SetLength(FRenameRows, FRenameProposal.FileCount);
  LN := 0;
  for LI := 0 to FRenameProposal.FileCount - 1 do
  begin
    FRenameRows[LN].Uri := FRenameProposal.Files[LI].Uri;
    FRenameRows[LN].Path := FRenameProposal.Files[LI].Path;
    FRenameRows[LN].Severity := edsInformation;
    FRenameRows[LN].Line := 0;
    FRenameRows[LN].Character := 0;
    FRenameRows[LN].StartByte := 0;
    FRenameRows[LN].EndByte := 0;
    FRenameRows[LN].Message := EditorLspFileEditText(
      FRenameProposal.Files[LI]);
    FRenameRows[LN].Source := '';
    FRenameRows[LN].Code := '';
    Inc(LN);
  end;
  System.SetLength(FRenameRows, LN);
  FRenameOn := True;
  FRenameParseVersion := FDocVersion;   { 记下解析时的版本，供确认门比对 }
  FRenameSel := 0;
  FRenameApplied := 0;
  FRenameApplied := 0;
end;

procedure TEditorPageCtl.RenameClose;
begin
  if FCompLsp <> nil then
    FCompLsp.Cancel(elfRename);
  FRenameOn := False;
  FRenameProposal.Files := nil;
  FRenameProposal.FileCount := 0;
  FRenameProposal.EditCount := 0;
  FRenameProposal.Conflict := elcNone;
  FRenameProposal.ConflictPath := '';
  FRenameProposal.ConflictDetail := '';
  FRenameRows := nil;
  FRenameSel := 0;
  FRenameNewName := '';
  FRenameReqPos := -1;
  FRenameReqVersion := -1;
  FRenameParseVersion := -1;
end;

function TEditorPageCtl.RenameActive: Boolean;
begin
  Result := FRenameOn;
end;

function TEditorPageCtl.RenameCount: Integer;
begin
  if not FRenameOn then
    Exit(0);
  Result := System.Length(FRenameRows);
end;

function TEditorPageCtl.RenameText(AIndex: Integer): string;
begin
  { 刻意**不**用 `FRenameOn` 前置短路：内容可达性只由 rows 数组决定，
    这样「面板关了但 rows 没清」能被门测直接抓到（负控曾指出这层遮蔽）。 }
  if (AIndex < 0) or (AIndex >= System.Length(FRenameRows)) then
    Exit('');
  Result := FRenameRows[AIndex].Message;
end;

function TEditorPageCtl.RenameTitle: string;
begin
  if not FRenameOn then
    Exit('');
  Result := EditorLspProposalTitle(FRenameProposal);
end;

function TEditorPageCtl.RenameSelected: Integer;
begin
  if not FRenameOn then
    Exit(-1);
  Result := FRenameSel;
end;

procedure TEditorPageCtl.RenameMove(ADelta: Integer);
begin
  if (not FRenameOn) or (System.Length(FRenameRows) = 0) then
    Exit;
  FRenameSel := FRenameSel + ADelta;
  if FRenameSel < 0 then
    FRenameSel := System.Length(FRenameRows) - 1;
  if FRenameSel >= System.Length(FRenameRows) then
    FRenameSel := 0;
end;

{ 确认应用：**只对当前 buffer**，且按 StartByte **逆序**逐条 Edit（逆序保证
  前面的偏移不被后面的改动影响），整批合并成一次 ReplaceContent = 单撤销步。
  其他文件的 edits 不写盘（红线），返回 True 时 AAppliedFiles=当前文件是否
  应用到、其余文件由调用方提示「需手动处理」。 }
function TEditorPageCtl.RenameConfirm: Boolean;
var
  LI, LF, LCount: Integer;
  LNew: string;
  LFile: TEditorLspFileEdit;
  LFound: Boolean;
begin
  Result := False;
  if (not FRenameOn) or (FEd.Editor = nil) then
    Exit;
  { 只找当前文件那一份。 }
  LFound := False;
  LFile.Uri := '';
  LFile.Path := '';
  LFile.Version := -1;
  LFile.Edits := nil;
  LFile.LineDeltas := 0;
  LFile.AddedLines := 0;
  LFile.RemovedLines := 0;
  for LF := 0 to FRenameProposal.FileCount - 1 do
    if (FRenameProposal.Files[LF].Path = FEd.PathText) or
      (FRenameProposal.Files[LF].Uri = FDiagUri) then
    begin
      LFile := FRenameProposal.Files[LF];
      LFound := True;
      Break;
    end;
  if not LFound then
  begin
    { 提案里没有当前文件（纯跨文件 rename）：不写盘，交由调用方提示。 }
    RenameClose;
    Exit;
  end;
  { 版本门：**两重**。
    ① 叶在解析时已校验 documentChanges 的 version（若给了）；但叶允许
       `version:null`（不校验），所以 ② 必须由本层补：提案解析时的文档版本
       必须仍等于当前版本——防「解析后、确认前」用户编辑导致字节偏移失效。
       只靠 ① 会在 version:null 时放行陈旧提案（门测已抓到）。 }
  if (FRenameParseVersion >= 0) and
    (FRenameParseVersion <> FDocVersion) then
  begin
    Inc(FRenameStale);
    Exit;
  end;
  if (LFile.Version >= 0) and (LFile.Version <> FDocVersion) then
  begin
    Inc(FRenameStale);
    Exit;
  end;
  LCount := System.Length(LFile.Edits);
  if LCount = 0 then
  begin
    RenameClose;
    Exit;
  end;
  { 逆序应用已提取为叶的纯函数 `EditorLspApplyTextEdits`（format 共用同一
    份实现，避免两处各写一遍偏移数学）。越界返回 False → 零副作用退出。 }
  if not EditorLspApplyTextEdits(FEd.EditorContent, LFile.Edits, LNew) then
  begin
    Inc(FRenameError);
    Exit;
  end;
  FEd.Editor.ReplaceContent(LNew, FEd.Editor.CaretByte);
  FRenameApplied := LCount;
  RenameClose;
  Result := True;
end;

function TEditorPageCtl.RenameStaleCount: Integer;
begin
  Result := FRenameStale;
end;

function TEditorPageCtl.RenameErrorCount: Integer;
begin
  Result := FRenameError;
end;

function TEditorPageCtl.RenameAppliedEditCount: Integer;
begin
  Result := FRenameApplied;
end;

function TEditorPageCtl.ContentProbe: string;
begin
  Result := '';
  if FEd.Editor <> nil then
    Result := FEd.EditorContent;
end;

{ ── T6.4 L1：语义 token / inlay hints ── }

procedure TEditorPageCtl.SemanticSetEnabled(AValue: Boolean);
begin
  { 关闭即清态（关闭零开销：RowTokensInto 早退，不解析不绘制）。 }
  if (not AValue) and FSemanticsOn then
    SemanticClose;
  FSemanticsOn := AValue;
end;

function TEditorPageCtl.SemanticEnabled: Boolean;
begin
  Result := FSemanticsOn;
end;

procedure TEditorPageCtl.SemanticClose;
begin
  if FCompLsp <> nil then
  begin
    FCompLsp.Cancel(elfSemanticTokens);
    FCompLsp.Cancel(elfInlayHint);
  end;
  FSemanticFrame.Tokens := nil;
  FSemanticFrame.Count := 0;
  FSemanticFrame.ResultId := '';
  FSemanticFrame.Data := nil;
  FSemanticFrame.LegendNames := nil;
  FSemanticFrame.Truncated := False;
  FSemanticFrame.Malformed := False;
  FInlayHints := nil;
  FSemanticReqVersion := -1;
  FInlayReqVersion := -1;
  if FRowService <> nil then
    FRowService.InvalidateAll;         { 关闭：清虚拟文本/语义色，零残影 }
end;

{ 行内 UTF-16 列 → UTF-8 字节（与诊断 `ResolveDiagPosition` 同一单源）。 }
function TEditorPageCtl.SemanticColOf(ALine, AUtf16Col: Integer): Integer;
begin
  { ResolveDiagPosition 返回**全文绝对字节**（含 LineStart）；语义 token 的
    行视图用的是**行内字节**，必须减掉行首。首版漏减导致 line>0 的 token
    全被视口钳成 0 条（门测已实测）。 }
  Result := Integer(ResolveDiagPosition(ALine, AUtf16Col));
  if FEd.Editor = nil then
    Exit;
  if (ALine >= 0) and (ALine < FEd.Editor.LineCount) then
    Result := Result - Integer(FEd.Editor.LineStart(ALine));
  if Result < 0 then
    Result := 0;
end;

procedure TEditorPageCtl.SemanticStart(const AParamsJson: string);
var
  LMethod, LParams: string;
begin
  if (not FSemanticsOn) or (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfSemanticTokens) then
    Exit;
  FSemanticReqVersion := FDocVersion;
  { T6.4 L2：同一 elfSemanticTokens 槽按上一帧 resultId 决定 full/delta。
    首帧走 full；后续走 /delta 且带 previousResultId（LSP 规范要求）。
    不新增协调器槽，复用覆盖/取消语义，零第二张 pending 表。 }
  if FSemanticFrame.ResultId <> '' then
  begin
    LMethod := 'textDocument/semanticTokens/full/delta';
    { 参数构造收归纯叶：resultId 是 opaque 字符串，必须经 builder 转义；
      原 params 单遍重建保形。畸形 params → ''（不发请求，fail-soft）。 }
    LParams := LspBuildSemanticDeltaParams(AParamsJson,
      FSemanticFrame.ResultId);
    if LParams = '' then
      Exit;
  end
  else
  begin
    LMethod := '';                    { '' = 用 feature 默认 method（full） }
    LParams := AParamsJson;
  end;
  FCompLsp.Request(elfSemanticTokens, LParams, FEd.Editor.CaretByte,
    FSemanticReqVersion, LMethod);
end;

procedure TEditorPageCtl.SemanticApply(const AResult: TEditorLspResult);
var
  LFrame: TEditorLspSemanticFrame;
begin
  if (not FSemanticsOn) or (AResult.Feature <> elfSemanticTokens) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FSemanticError);
    Exit;
  end;
  { 迟到：文档变了，旧帧的 UTF-16 列不再对应现行文。 }
  if (AResult.DocVersion <> FSemanticReqVersion) or
    (FDocVersion <> FSemanticReqVersion) then
  begin
    Inc(FSemanticStale);
    Exit;
  end;
  { 与 SemanticStart 同源：上一帧有 resultId ⇒ 本次发的是 /delta ⇒ 交纯叶
    delta 入口（它按 JSON 结构两形通吃：edits 增量 / server 回全量 data，
    且继承 ABase.LegendNames）；否则是首帧 full。零文本嗅探 —— resultId
    等任意字符串内容都参与不了判形，shape 判定单一真源在纯叶。 }
  if FSemanticFrame.ResultId <> '' then
  begin
    if not LspApplySemanticTokensDelta(AResult.PayloadJson,
      FSemanticFrame, LFrame) then
    begin
      Inc(FSemanticError);
      Exit;                            { 畸形/越界 delta：保留上一帧 }
    end;
  end
  else if not LspParseSemanticTokensFull(AResult.PayloadJson,
    EditorLspLegendFromInit(FCompLspInitJson), LFrame) then
  begin
    Inc(FSemanticError);
    Exit;                              { 畸形：保留旧帧，不改文不改色 }
  end;
  FSemanticFrame := LFrame;
  Inc(FSemanticApplied);
  if FRowService <> nil then
    FRowService.InvalidateAll;         { 语义色变化：行缓存一次性失效 }
end;

procedure TEditorPageCtl.InlayStart(const AParamsJson: string);
begin
  if (not FSemanticsOn) or (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfInlayHint) then
    Exit;
  FInlayReqVersion := FDocVersion;
  FCompLsp.Request(elfInlayHint, AParamsJson, FEd.Editor.CaretByte,
    FInlayReqVersion);
end;

procedure TEditorPageCtl.InlayApply(const AResult: TEditorLspResult);
var
  LHints: TEditorLspInlayHintArray;
begin
  if (not FSemanticsOn) or (AResult.Feature <> elfInlayHint) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FSemanticError);
    Exit;
  end;
  if (AResult.DocVersion <> FInlayReqVersion) or
    (FDocVersion <> FInlayReqVersion) then
  begin
    Inc(FSemanticStale);
    Exit;
  end;
  if not LspParseInlayHints(AResult.PayloadJson, LHints) then
  begin
    Inc(FSemanticError);
    Exit;
  end;
  FInlayHints := LHints;
  Inc(FInlayApplied);
  { 虚拟文本是叠加绘制，数据变化必须让行缓存失效（否则滚动/帧间残影）。
    只在此一次性失效，逐帧热路径零开销。 }
  if FRowService <> nil then
    FRowService.InvalidateAll;
end;

function TEditorPageCtl.SemanticTokenCount: Integer;
begin
  { 刻意**不**用 FSemanticsOn 前置短路：内容可达性只由帧决定，这样
    「关闭但没清态」能被门测直接抓到（负控已指出这层遮蔽）。 }
  Result := FSemanticFrame.Count;
end;

function TEditorPageCtl.InlayCount: Integer;
begin
  Result := System.Length(FInlayHints);
end;

function TEditorPageCtl.SemanticAppliedCount: Integer;
begin
  Result := FSemanticApplied;
end;

function TEditorPageCtl.InlayAppliedCount: Integer;
begin
  Result := FInlayApplied;
end;

function TEditorPageCtl.SemanticStaleCount: Integer;
begin
  Result := FSemanticStale;
end;

function TEditorPageCtl.SemanticErrorCount: Integer;
begin
  Result := FSemanticError;
end;

function TEditorPageCtl.SemanticLineCount(ALine: Integer): Integer;
var
  LN: Integer;
begin
  Result := 0;
  if not FSemanticsOn then
    Exit;
  if FEd.Editor = nil then
    Exit;
  EditorLspSemanticTokensOfLine(FSemanticFrame, ALine,
    System.Length(FEd.LineText(ALine)), @SemanticColOf, nil, 0, LN);
  Result := LN;
end;

function TEditorPageCtl.SemanticFirstKind: Int64;
begin
  if FSemanticFrame.Count = 0 then
    Exit(-1);
  Result := Int64(Ord(FSemanticFrame.Tokens[0].Kind));
end;

function TEditorPageCtl.CompParamsAvailable: Boolean;
begin
  Result := Assigned(FCompLspParamsFn);
end;

function TEditorPageCtl.CompParamsFor(const APrefix: string;
  AManual: Boolean): string;
begin
  Result := '';
  if Assigned(FCompLspParamsFn) then
    Result := FCompLspParamsFn(APrefix, AManual);
end;

{ ── T6.3 L6b：code action 选单 ── }

procedure TEditorPageCtl.ActionStart(const AParamsJson: string);
begin
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfCodeAction) then
    Exit;
  FActionReqVersion := FDocVersion;
  FCompLsp.Request(elfCodeAction, AParamsJson, FEd.Editor.CaretByte,
    FActionReqVersion);
end;

procedure TEditorPageCtl.ActionApply(const AResult: TEditorLspResult);
var
  LI, LN: Integer;
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfCodeAction) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FActionError);
    Exit;
  end;
  if (AResult.DocVersion <> FActionReqVersion) or
    (FDocVersion <> FActionReqVersion) then
  begin
    Inc(FActionStale);
    Exit;
  end;
  LspParseCodeActions(AResult.PayloadJson, FDiagUri, FActionList);
  if not EditorLspActionsVisible(FActionList) then
  begin
    FActionOn := False;
    if FActionList.Malformed then
      Inc(FActionError);
    Exit;
  end;
  { 选单行复用问题面板几何（与 outline/rename 同形，零第二套列表）。 }
  System.SetLength(FActionRows, FActionList.Count);
  LN := 0;
  for LI := 0 to FActionList.Count - 1 do
  begin
    FActionRows[LN].Uri := FDiagUri;
    FActionRows[LN].Path := FEd.PathText;
    FActionRows[LN].Severity := edsInformation;
    FActionRows[LN].Line := 0;
    FActionRows[LN].Character := 0;
    FActionRows[LN].StartByte := 0;
    FActionRows[LN].EndByte := 0;
    FActionRows[LN].Message := EditorLspActionText(FActionList, LI);
    FActionRows[LN].Source := '';
    FActionRows[LN].Code := '';
    Inc(LN);
  end;
  System.SetLength(FActionRows, LN);
  FActionOn := True;
  FActionSel := 0;
end;

procedure TEditorPageCtl.ActionClose;
begin
  if FCompLsp <> nil then
    FCompLsp.Cancel(elfCodeAction);
  FActionOn := False;
  FActionList.Items := nil;
  FActionList.Count := 0;
  FActionList.Truncated := False;
  FActionList.Malformed := False;
  FActionRows := nil;
  FActionSel := 0;
  FActionReqVersion := -1;
end;

function TEditorPageCtl.ActionActive: Boolean;
begin
  Result := FActionOn;
end;

function TEditorPageCtl.ActionCount: Integer;
begin
  if not FActionOn then
    Exit(0);
  Result := System.Length(FActionRows);
end;

function TEditorPageCtl.ActionText(AIndex: Integer): string;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FActionRows)) then
    Exit('');
  Result := FActionRows[AIndex].Message;
end;

function TEditorPageCtl.ActionSelected: Integer;
begin
  if not FActionOn then
    Exit(-1);
  Result := FActionSel;
end;

procedure TEditorPageCtl.ActionMove(ADelta: Integer);
begin
  if (not FActionOn) or (System.Length(FActionRows) = 0) then
    Exit;
  FActionSel := FActionSel + ADelta;
  if FActionSel < 0 then
    FActionSel := System.Length(FActionRows) - 1;
  if FActionSel >= System.Length(FActionRows) then
    FActionSel := 0;
end;

function TEditorPageCtl.ActionIsOrganizeImports(AIndex: Integer): Boolean;
begin
  Result := EditorLspActionIsOrganizeImports(FActionList, AIndex);
end;

function TEditorPageCtl.ActionApplySelected: Boolean;
var
  LAction: TEditorLspAction;
  LProposal: TEditorLspProposal;
begin
  Result := False;
  if (not FActionOn) or (FActionSel < 0) or (FActionSel >= FActionList.Count) then
    Exit;
  LAction := FActionList.Items[FActionSel];
  if not LAction.CanApply then
  begin
    { command 形：明确拒绝（计数可观测 + 提示原因），不伪造执行。 }
    Inc(FActionRefused);
    FEd.SetNote(LAction.CannotApplyReason);
    Exit;
  end;
  LProposal.Files := nil;
  LProposal.FileCount := 0;
  LProposal.EditCount := 0;
  LProposal.Conflict := elcNone;
  LProposal.ConflictPath := '';
  LProposal.ConflictDetail := '';
  LspParseWorkspaceEdit(LAction.EditJson, FDiagUri, @RenameTextOf,
    @RenameVersionOf, LProposal);
  if LProposal.Conflict <> elcNone then
  begin
    Inc(FActionError);
    FEd.SetNote('code action 应用失败：' + LProposal.ConflictDetail);
    Exit;
  end;
  if not EditorLspProposalVisible(LProposal) then
  begin
    FEd.SetNote('code action 无可应用的编辑');
    Exit;
  end;
  { 复用 rename 的预览/确认通道：把提案交给 rename 面板，确认仍走
    「只应用当前文件 + 逆序 + 单撤销步」。不造第二套事务。 }
  FRenameProposal := LProposal;
  FRenameOn := True;
  FRenameParseVersion := FDocVersion;
  FRenameSel := 0;
  FRenameApplied := 0;
  FRenameNewName := '';
  System.SetLength(FRenameRows, LProposal.FileCount);
  BuildRenameRows;
  ActionClose;
  Result := True;
end;

procedure TEditorPageCtl.BuildRenameRows;
var
  LI: Integer;
begin
  System.SetLength(FRenameRows, FRenameProposal.FileCount);
  for LI := 0 to FRenameProposal.FileCount - 1 do
  begin
    FRenameRows[LI].Uri := FRenameProposal.Files[LI].Uri;
    FRenameRows[LI].Path := FRenameProposal.Files[LI].Path;
    FRenameRows[LI].Severity := edsInformation;
    FRenameRows[LI].Line := 0;
    FRenameRows[LI].Character := 0;
    FRenameRows[LI].StartByte := 0;
    FRenameRows[LI].EndByte := 0;
    FRenameRows[LI].Message := EditorLspFileEditText(
      FRenameProposal.Files[LI]);
    FRenameRows[LI].Source := '';
    FRenameRows[LI].Code := '';
  end;
end;

function TEditorPageCtl.ActionStaleCount: Integer;
begin
  Result := FActionStale;
end;

function TEditorPageCtl.ActionErrorCount: Integer;
begin
  Result := FActionError;
end;

function TEditorPageCtl.ActionRefusedCount: Integer;
begin
  Result := FActionRefused;
end;

{ ── T6.3 L6b：格式化 ── }

procedure TEditorPageCtl.FormatStart(const AParamsJson: string);
begin
  if (FCompLsp = nil) or (AParamsJson = '') then
    Exit;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfFormat) then
    Exit;
  FFormatReqVersion := FDocVersion;
  FCompLsp.Request(elfFormat, AParamsJson, FEd.Editor.CaretByte,
    FFormatReqVersion);
end;

procedure TEditorPageCtl.FormatApply(const AResult: TEditorLspResult);
var
  LRes: TEditorLspFormatResult;
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfFormat) then
    Exit;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FFormatError);
    Exit;
  end;
  { 迟到：发起后文档变了，叶算好的全文不再对应现内容。 }
  if (AResult.DocVersion <> FFormatReqVersion) or
    (FDocVersion <> FFormatReqVersion) then
  begin
    Inc(FFormatStale);
    Exit;
  end;
  if not LspParseFormatting(AResult.PayloadJson, FEd.EditorContent, LRes) then
  begin
    Inc(FFormatError);
    Exit;                              { 畸形/越界：零副作用 }
  end;
  if not LRes.Ok then
  begin
    Inc(FFormatError);
    Exit;
  end;
  if not LRes.Changed then
    Exit;                              { 无改动：不产生空撤销步 }
  { 一次 ReplaceContent = 单撤销步；caret 钳到新长度（格式化可能缩短文本）。 }
  if FEd.Editor.CaretByte > System.Length(LRes.NewText) then
    FEd.Editor.ReplaceContent(LRes.NewText, System.Length(LRes.NewText))
  else
    FEd.Editor.ReplaceContent(LRes.NewText, FEd.Editor.CaretByte);
  Inc(FFormatApplied);
end;

function TEditorPageCtl.FormatStaleCount: Integer;
begin
  Result := FFormatStale;
end;

function TEditorPageCtl.FormatErrorCount: Integer;
begin
  Result := FFormatError;
end;

function TEditorPageCtl.FormatAppliedCount: Integer;
begin
  Result := FFormatApplied;
end;

{ ── T6.3 L6b：本地「去尾空格」命令 ── }

function TEditorPageCtl.TrimTrailingWhitespace: Integer;
var
  LText, LNew: string;
  LSelStart, LSelEnd: Integer;
  LRowStart, LRowEnd: Int64;
  LRow, LLineCount: Integer;
begin
  Result := 0;
  if (not FEd.IsOpen) or (FEd.Editor = nil) or FEd.ReadOnly then
    Exit;
  LText := FEd.EditorContent;
  FEd.Editor.SelectionSpan(LSelStart, LSelEnd);
  if LSelEnd > LSelStart then
  begin
    { 选区：按**行**裁剪（尾空格在行尾，按字节裁剪会留下半行无效）。
      起点 = 选区起点所在行的行首；终点 = 选区终点所在行的行末（不含 EOL）。
      边界在 EOL 上时按 core `LineOfByte` 的口径归到该行。 }
    LRow := FEd.Editor.LineOfByte(LSelStart);
    LRowStart := FEd.Editor.LineStart(LRow);
    LRow := FEd.Editor.LineOfByte(LSelEnd);
    { 终点行的行末：下一行行首 - 1（去掉 EOL 字节）；末行用全长。 }
    LLineCount := FEd.Editor.LineCount;
    if LRow + 1 < LLineCount then
      LRowEnd := FEd.Editor.LineStart(LRow + 1) - 1
    else
      LRowEnd := System.Length(LText);
    if LRowEnd < LRowStart then
      LRowEnd := LRowStart;
  end
  else
  begin
    { 无选区：全文件（既有行为，零改）。 }
    LRowStart := 0;
    LRowEnd := System.Length(LText);
  end;
  Result := EditorTrimTrailingInRange(LText, LRowStart, LRowEnd, LNew);
  if Result = 0 then
    Exit;                              { 无改动：不产生空撤销步 }
  { 一次 ReplaceContent = 单撤销步。caret 超新长度时钳制。 }
  if FEd.Editor.CaretByte > System.Length(LNew) then
    FEd.Editor.ReplaceContent(LNew, System.Length(LNew))
  else
    FEd.Editor.ReplaceContent(LNew, FEd.Editor.CaretByte);
  { 注：core `ReplaceContent` 会清选区，这是 core 既定语义，本层**不强行
    恢复**（跨单元假设恢复后的坐标在新文本上仍等价，风险大于收益）。用户
    再执行一次时若无选区，行为退化为全文件——这是明确且可解释的语义。 }
end;

{ 纯函数：只处理 [AStartByte, AEndByte) 覆盖的行，其余字节原样保留。
  返回改动行数；ANewText 恒为完整新全文（调用方一次 ReplaceContent）。
  行边界按 LF（内存模型恒 LF）；行尾 CR 作为可去空白处理。 }
procedure TEditorPageCtl.BumpDocVersionProbe;
begin
  Inc(FDocVersion);
  if FBuffers.ActiveIndex >= 0 then
    FBuffers.SetDocVersion(FBuffers.ActiveIndex, FDocVersion);
end;

function TEditorPageCtl.PendingNavLine: Integer;
begin
  Result := FNavigateLine;
end;

procedure TEditorPageCtl.SetPendingNavProbe(ALine, AChar: Integer);
begin
  FNavigateLine := ALine;
  FNavigateChar := AChar;
end;

procedure TEditorPageCtl.CaretMoveProbe(ARow, ACol: Integer);
var
  LI: Integer;
begin
  { 门测用：把 caret 移到 (ARow, ACol)（0-based）。core 的 IInputEditor 只用
    公开移动方法暴露 caret 定位（SetCaret 是 private），这里用 MoveHome +
    MoveDown + MoveRight 组合，不碰 core 私有 API、也不另造行表。 }
  if FEd.Editor = nil then
    Exit;
  FEd.Editor.MoveHome;
  LI := 0;
  while LI < ARow do
  begin
    FEd.Editor.MoveDown;
    FEd.Editor.MoveHome;
    Inc(LI);
  end;
  LI := 0;
  while LI < ACol do
  begin
    FEd.Editor.MoveRight;
    Inc(LI);
  end;
end;

function TEditorPageCtl.CompLspTriggerOf(const APrefix: string): Boolean;
begin
  Result := False;
  if (not FCompLspTriggerOk) or (APrefix = '') then
    Exit;
  Result := EditorLspCompletionIsTriggerChar(FCompLspInitJson,
    APrefix[System.Length(APrefix)]);
end;

procedure TEditorPageCtl.CompLspSetParamsHook(AHook: TEditorCompLspParamsFn);
begin
  FCompLspParamsFn := AHook;
end;

procedure TEditorPageCtl.CompLspCaret(out ARow, ACol: Integer;
  out ALinePrefix: string; out AByte: Int64);
begin
  ARow := 0;
  ACol := 0;
  ALinePrefix := '';
  AByte := 0;
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  { 行列 0-based（LSP 口径）；prefix 为该行到 caret 的文本，供 UTF-16 换算。 }
  FEd.Editor.CursorRowCol(ARow, ACol);
  AByte := FEd.Editor.CaretByte;
  ALinePrefix := FEd.CaretLinePrefix;
end;

procedure TEditorPageCtl.CompLspStart(const APrefix: string;
  AManual: Boolean);
var
  LId: Int64;
  LParams: string;
begin
  { 不重建源快照：CompOpen 已建本地候选，LSP 只做异步补充。params 由 loop
    构造（UTF-16 position / uri 在那一层走 bridge 单源），页控只问一次。 }
  FCompLspWanted := False;
  if (FCompLsp = nil) or (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  if not FCompLsp.IsEnabled(elfCompletion) then
    Exit;                              { 能力未声明：本地补全照常，零请求 }
  { 触发闸：手动 Ctrl+Space 无条件发；自动要求 prefix>=2 或命中触发字符。 }
  if (not AManual) and (System.Length(APrefix) < 2) and
    (not CompLspTriggerOf(APrefix)) then
    Exit;
  if not Assigned(FCompLspParamsFn) then
    Exit;                              { 无注入（门测/纯装配）：零请求 }
  LParams := FCompLspParamsFn(APrefix, AManual);
  if LParams = '' then
    Exit;                              { uri/端口未就绪：不发 }
  FCompLspWanted := True;
  { 同 kind pending 由协调层 Cancel 旧 id 并覆盖。Pos/DocVersion 记入槽，
    响应回来做二次校验（与协调层三重丢弃互补）。 }
  FCompReqSession := FCompSession;
  LId := FCompLsp.Request(elfCompletion, LParams,
    FEd.Editor.CaretByte, FDocVersion);
  FCompLspRequested := LId <> 0;
end;

procedure TEditorPageCtl.CompLspApply(const AResult: TEditorLspResult);
var
  LParse: TEditorLspCompletionParse;
  LMerged: TEditorCompletionEntryArray;
begin
  if (FCompLsp = nil) or (AResult.Feature <> elfCompletion) then
    Exit;
  FCompLspRequested := False;
  if AResult.Outcome <> eloSuccess then
  begin
    Inc(FCompLspError);                { 错误/超时/取消：不弹、不重试、不阻塞 }
    Exit;
  end;
  LParse := EditorLspCompletionParse(AResult.PayloadJson);
  if LParse.Malformed or (System.Length(LParse.Items) = 0) then
    Exit;                              { 畸形/空结果：保持本地候选不动 }
  { T6.3 L2c：本地无候选时 LSP 可以撑起弹层（此时 FCompOpen 为 False 是
    正常中间态，不是「迟到」）。判据看的是「发起时的 token 上下文是否仍是
    当前上下文」，而不是弹层开关。 }
  if (FEd.Editor = nil) or (AResult.DocVersion <> FDocVersion) or
    (FCompSession <> FCompReqSession) or
    (FEd.Editor.CaretByte <> FCompStart + FCompLen) then
  begin
    Inc(FCompLspStale);
    Exit;
  end;
  { 与既有弹层合并：LSP 优先、大小写不敏感去重、稳定序、同一帽。
    本地为空（FCompSource=nil）时等价于「纯 LSP 候选」。 }
  LMerged := EditorLspCompletionMerge(LParse.Items, FCompSource,
    CODE888_TUI_EDIT_COMPLETE_MAX);
  if System.Length(LMerged) = 0 then
    Exit;
  FCompSource := LMerged;
  FCompItems := System.Copy(LMerged, 0, System.Length(LMerged));
  FCompOpen := True;                   { LSP 结果可撑起弹层（本地空时） }
  FCompRev := FEd.TokenRevision;
  if FCompSel >= System.Length(FCompItems) then
    FCompSel := System.Length(FCompItems) - 1;
  Inc(FCompLspApplied);
end;

procedure TEditorPageCtl.CompClose;
var
  LI: Integer;
begin
  { T6.3 L2b：关弹层即撤 LSP pending，防迟到结果把旧弹层内容复活。 }
  if FCompLspRequested then
    CompLspCancel;
  if FCompBoxW > 0 then
    for LI := FCompBoxY to FCompBoxY + FCompBoxH - 1 do
      FRowService.Invalidate(LI);
  Inc(FCompSession);                   { 关面即作废所有在飞结果 }
  FCompOpen := False;
  FCompSource := nil;
  FCompItems := nil;
  FCompSel := 0;
  FCompStart := 0;
  FCompLen := 0;
  FCompPrefix := '';
  FCompBoxX := 0;
  FCompBoxY := 0;
  FCompBoxW := 0;
  FCompBoxH := 0;
  FCompVis := 0;
  FCompTop := 0;
end;

procedure TEditorPageCtl.SyncCompletionIndex;
var
  LRow, LCount, LDirtyFrom, LDirtyTo: Integer;
  LSpanGen, LSpanRow, LSpanRemoved, LSpanInserted: Integer;
  LVer: Int64;
  LFull: Boolean;
begin
  if (not FEd.IsOpen) or (FEd.Editor = nil) then
    Exit;
  LCount := FEd.Editor.LineCount;
  { T2.9：不新增 document 方法（T3.1 结构门 ≤40 方法），直接读 core 跨度
    字段；未打开时 Editor 已在上面的守卫里排除。 }
  LSpanGen := FEd.Editor.EditSpan.Gen;
  LSpanRow := FEd.Editor.EditSpan.Row;
  LSpanRemoved := FEd.Editor.EditSpan.RemovedLines;
  LSpanInserted := FEd.Editor.EditSpan.InsertedLines;
  LFull := False;
  if FCompIndex.NeedsReset(FEd.Gen, LCount) then
  begin
    FCompIndex.Reset(FEd.Gen, LCount);
    FCompIndexRev := -1;
    FCompIndexEditGen := LSpanGen;
    LFull := True;
  end;
  if FCompIndexRev = FEd.TokenRevision then
    Exit;                                { 内容未变：索引已是当前 }
  LDirtyFrom := 0;
  LDirtyTo := -1;
  if not LFull then
  begin
    { T2.9：只按最近一次 EditSpan 平移/置脏，不再每键对全文件逐行取
      LineVersion。跨度世代跳号（多次编辑未同步）即兜底全扫。 }
    if LSpanGen <> FCompIndexEditGen then
    begin
      if LSpanGen = FCompIndexEditGen + 1 then
      begin
        FCompIndex.ApplyEdit(LSpanRow, LSpanRemoved, LSpanInserted);
        LDirtyFrom := LSpanRow;
        LDirtyTo := LSpanRow + LSpanInserted;
      end
      else
        LFull := True;
      FCompIndexEditGen := LSpanGen;
    end
    else
      LFull := True;                     { 世代未动却报改动：fail-safe 全扫 }
  end;
  if LFull then
  begin
    LDirtyFrom := 0;
    LDirtyTo := LCount - 1;
  end;
  for LRow := LDirtyFrom to LDirtyTo do
  begin
    if (LRow < 0) or (LRow >= LCount) then
      Continue;
    LVer := FEd.Editor.LineVersion(LRow);
    if FCompIndex.NeedsLine(LRow, LVer) then
      FCompIndex.UpdateLine(LRow, LVer, FEd.LineText(LRow));
  end;
  FCompIndexRev := FEd.TokenRevision;
end;

{ caret 左侧 token（绝对字节坐标）：行前缀以 caret 结尾，故绝对起点 =
  caret 字节 − token 长（O(1)；编辑页禁 `LineStartByte` 整篇前缀走查）。 }
function TEditorPageCtl.CompTokenFromLine(out AText: string;
  out AStart: Integer): Boolean;
var
  LLine: string;
  LTok: TEditorCompletionToken;
begin
  AText := '';
  AStart := 0;
  Result := False;
  if FEd.Editor = nil then
    Exit;
  LLine := FEd.CaretLinePrefix;
  if LLine = '' then
    Exit;
  LTok := EditorCompletionTokenAt(LLine, System.Length(LLine));
  if not LTok.Active then
    Exit;
  AText := System.Copy(LLine, LTok.Start + 1, LTok.Len);
  AStart := FEd.Editor.CaretByte - LTok.Len;
  Result := True;
end;

{ 开弹层：源快照按当前内容世代一次建好（caret 附近帽内扫描），之后打字只
  过滤。AManual = Ctrl+Space（允许空前缀、清抑制词）；自动开要求前缀 ≥2、
  不在抑制词回显、且行前缀不在字面量内（`EditorLineInLiteral` 单源）。
  候选空即关（不画空框）。 }
procedure TEditorPageCtl.CompOpen(const APrefix: string; AManual: Boolean);
var
  LLine: string;
  LRow, LCol, LI, LN: Integer;
  LTok: TEditorCompletionToken;
  LSource: TEditorCompletionEntryArray;
  LP: PAnsiChar;
  LLen: Integer;
begin
  if (not FEd.IsOpen) or FEd.ReadOnly or (FEd.Editor = nil) then
    Exit;
  if AManual then
    FCompSuppress := '';
  LLine := FEd.CaretLinePrefix;
  LTok := EditorCompletionTokenAt(LLine, System.Length(LLine));
  if not AManual then
  begin
    if not FCompAuto then
      Exit;
    if System.Length(APrefix) < 2 then
      Exit;
    if (FCompSuppress <> '') and (LowerCase(APrefix) = FCompSuppress) then
      Exit;
    if EditorLineInLiteral(LLine) then
      Exit;
  end;
  if not LTok.Active then
  begin
    LTok.Active := True;
    LTok.Start := System.Length(LLine);
    LTok.Len := 0;
  end;
  FEd.Editor.CursorRowCol(LRow, LCol);
  { T2.7：自动弹层在超长行上跳过整行词索引（打字热路径每键 O(行宽)）；
    手动 Ctrl+Space 仍按请求建索引。 }
  if not AManual then
  begin
    FEd.LineView(LRow, LP, LLen);
    if LLen > CODE888_TUI_EDIT_COMPLETE_AUTO_MAX_LINE_BYTES then
      Exit;
  end;
  { T2.6：全文词索引按行版本增量维护，只重扫变更行；不再复制 caret 附近
    的 262144 字节窗口，也不再受该全局字节帽限制。 }
  SyncCompletionIndex;
  FCompIndex.Collect(APrefix, CODE888_TUI_EDIT_COMPLETE_MAX,
    LRow - CODE888_TUI_EDIT_COMPLETE_VIEW_LINES,
    LRow + CODE888_TUI_EDIT_COMPLETE_VIEW_LINES,
    LRow, LTok.Start, LTok.Len, LSource);
  { 自身精确等价项不弹（接受是空操作）；大小写变体保留（接受会改写大小写）。 }
  LN := 0;
  for LI := 0 to System.Length(LSource) - 1 do
    if LSource[LI].Text <> APrefix then
    begin
      if LN <> LI then
        LSource[LN] := LSource[LI];
      Inc(LN);
    end;
  System.SetLength(LSource, LN);
  if LN = 0 then
  begin
    { T6.3 L2c：本地无候选**不等于**该关弹层——LSP 可能正是唯一来源
      （新文件、`str.` 之后、仅有 LSP 索引的符号）。这里不再 CompClose，
      而是先记下「等待 LSP 撑起弹层」的意图，让 CompLspStart 有机会发请求；
      结果回来时由 CompLspApply 决定是否开面，超时/空结果再自然关闭。
      注意：这也修掉了「triggerCharacters 被本地空候选抢先关掉」的死角。 }
    FCompSource := nil;
    FCompItems := nil;
    FCompSel := 0;
    FCompStart := FEd.Editor.CaretByte - LTok.Len;
    FCompLen := LTok.Len;
    FCompPrefix := APrefix;
    FCompRev := FEd.TokenRevision;
    Inc(FCompSession);
    CompLspStart(APrefix, AManual);
    Exit;
  end;
  FCompSource := LSource;
  FCompItems := System.Copy(LSource, 0, LN);
  FCompOpen := True;
  FCompSel := 0;
  FCompStart := FEd.Editor.CaretByte - LTok.Len;
  FCompLen := LTok.Len;
  FCompPrefix := APrefix;
  FCompRev := FEd.TokenRevision;
  { T6.3 L2b：本地候选已就绪，异步补 LSP 项（能力门 + 触发闸在内部判）。
    LSP 缺席时本调用零请求，弹层语义与既有一致。 }
  Inc(FCompSession);
  CompLspStart(APrefix, AManual);
end;

{ 打字路径：前缀延伸 → 在源快照内原地收窄（不重扫文本）；前缀缩短/换词
  或内容世代变化但前缀未延 → 重建源快照。 }
procedure TEditorPageCtl.CompRefresh(const APrefix: string);
var
  LItems: TEditorCompletionEntryArray;
  LI, LN: Integer;
begin
  if not FCompOpen then
    Exit;
  if (APrefix = FCompPrefix) and (FEd.TokenRevision = FCompRev) then
    Exit;
  if (System.Length(APrefix) >= System.Length(FCompPrefix)) and
    (System.Copy(APrefix, 1, System.Length(FCompPrefix)) = FCompPrefix) and
    (FCompPrefix <> '') then
  begin
    EditorCompletionFilter(FCompSource, APrefix,
      CODE888_TUI_EDIT_COMPLETE_MAX, LItems);
    LN := 0;
    for LI := 0 to System.Length(LItems) - 1 do
      if LItems[LI].Text <> APrefix then
      begin
        if LN <> LI then
          LItems[LN] := LItems[LI];
        Inc(LN);
      end;
    System.SetLength(LItems, LN);
    if LN = 0 then
    begin
      CompClose;
      Exit;
    end;
    FCompItems := LItems;
    if FCompSel >= LN then
      FCompSel := LN - 1;
    FCompStart := FCompStart + (System.Length(APrefix) - FCompLen);
    FCompLen := System.Length(APrefix);
    FCompPrefix := APrefix;
    FCompRev := FEd.TokenRevision;
    Exit;
  end;
  CompOpen(APrefix, True);
end;

{ 编辑器吞键后的唯一自动触发点：按新的 caret token 决定开/续/关。 }
procedure TEditorPageCtl.CompAfterEdit;
var
  LPrefix: string;
  LStart: Integer;
  LLastCh: Char;
  LLinePrefix: string;
  LTriggerHit: Boolean;
begin
  if not FEd.IsOpen then
    Exit;
  { T6.3 L2c：triggerCharacters 必须有独立通路。打 `.` 后 caret 左侧 token 为空，
    旧逻辑走 CompTokenFromLine=False 直接关弹层，server 声明的触发字符形同
    虚设。这里先判「刚输入的字符是否 server 触发字符」——命中则以空前缀请求。
    取值用 caret 行前缀的末字节（O(行内)，不碰 `EditorContent` 全文复制）。 }
  LLinePrefix := FEd.CaretLinePrefix;
  LLastCh := #0;
  if LLinePrefix <> '' then
    LLastCh := LLinePrefix[System.Length(LLinePrefix)];
  LTriggerHit := (LLastCh <> #0) and CompLspTriggerOf(LLastCh);
  if not CompTokenFromLine(LPrefix, LStart) then
  begin
    if LTriggerHit then
    begin
      { 空前缀 + 触发字符：只可能来自 LSP。走 AManual=True 是因为自动路径的
        `prefix>=2` 门槛会把空前缀直接挡掉——触发字符本身就是免责条件
        （这与 `CompLspStart` 内部的 triggerCharacter 判定同一条规则）。 }
      CompOpen('', True);
      Exit;
    end;
    if FCompOpen then
      CompClose;
    Exit;
  end;
  { 自动开的前缀门槛：手动空/单字开面后继续打字保持；回删到单字即收。 }
  if FCompOpen and (System.Length(LPrefix) < 2) and (FCompLen >= 2) then
  begin
    CompClose;
    Exit;
  end;
  if FCompOpen then
  begin
    if (LStart <> FCompStart) or
      ((System.Length(LPrefix) < System.Length(FCompPrefix)) and
       (System.Copy(FCompPrefix, 1, System.Length(LPrefix)) <> LPrefix)) then
      CompOpen(LPrefix, True)
    else
      CompRefresh(LPrefix);
  end
  else if System.Length(LPrefix) >= 2 then
    CompOpen(LPrefix, False);
end;

{ 弹层键路（在场才吞）：↑↓/Ctrl+N/P 选择，PgUp/PgDn 翻页，Tab/Enter 接受，
  Esc 关闭并抑制当前词；左右/Home/End 关闭后交回编辑器；可打印/退格返回
  False 由编辑器落键，随后 CompAfterEdit 刷新。 }
function TEditorPageCtl.CompKey(const AEv: TKeyEvent): Boolean;
begin
  Result := True;
  if not FCompOpen then
    Exit(False);
  if AEv.Code = kcEsc then
  begin
    FCompSuppress := LowerCase(FCompPrefix);
    CompClose;
    Exit;
  end;
  if (AEv.Code = kcUp) or
    ((AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     ((AEv.Ch = Ord('p')) or (AEv.Ch = Ord('P')))) then
  begin
    CompMove(-1, True);
    Exit;
  end;
  if (AEv.Code = kcDown) or
    ((AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     ((AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')))) then
  begin
    CompMove(1, True);
    Exit;
  end;
  if AEv.Code = kcPageUp then
  begin
    CompMove(-FCompVis, False);
    Exit;
  end;
  if AEv.Code = kcPageDown then
  begin
    CompMove(FCompVis, False);
    Exit;
  end;
  if (AEv.Code = kcTab) and (not (kmShift in AEv.Modifiers)) then
  begin
    CompAccept;
    Exit;
  end;
  if (AEv.Code = kcEnter) and (AEv.Modifiers = []) then
  begin
    CompAccept;
    Exit;
  end;
  if (AEv.Code = kcLeft) or (AEv.Code = kcRight) or
    (AEv.Code = kcHome) or (AEv.Code = kcEnd) or
    ((AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
     ((AEv.Ch = Ord('a')) or (AEv.Ch = Ord('A')))) then
  begin
    CompClose;                           { 横向移动/全选：弹层先收，键照走 }
    Exit(False);
  end;
  Result := False;                       { 可打印/退格/删除等：编辑器落键 }
end;

{ 接受选中候选：整文替换走 TEditorFile.ApplyText（只读拒写、帽内、单撤销步），
  抑制词 = 接受词（后续同词不再自动弹）。 }
procedure TEditorPageCtl.CompAccept;
var
  LText, LNew: string;
  LTok: TEditorCompletionToken;
  LCaret: Integer;
  LEntry: TEditorCompletionEntry;
begin
  if (not FCompOpen) or (FCompSel < 0) or
    (FCompSel >= System.Length(FCompItems)) then
    Exit;
  LEntry := FCompItems[FCompSel];
  LText := FEd.EditorContent;
  LTok.Active := True;
  LTok.Start := FCompStart;
  LTok.Len := FCompLen;
  { 片段抑制词用触发前缀（展示标签含模板尾巴，用标签会漏抑制）。 }
  if LEntry.Kind = eckSnippet then
    FCompSuppress := LowerCase(FCompPrefix)
  else
    FCompSuppress := LowerCase(LEntry.Text);
  if EditorCompletionApply(LText, LTok, LEntry, LNew, LCaret) then
    FEd.ApplyText(LNew, LCaret);
  CompClose;
  FCompRev := FEd.TokenRevision;
end;

procedure TEditorPageCtl.CompMove(ADelta: Integer; AWrap: Boolean);
var
  LN: Integer;
begin
  LN := System.Length(FCompItems);
  if (not FCompOpen) or (LN <= 0) then
  begin
    CompClose;
    Exit;
  end;
  FCompSel := FCompSel + ADelta;
  if AWrap then
  begin
    while FCompSel < 0 do
      Inc(FCompSel, LN);
    while FCompSel >= LN do
      Dec(FCompSel, LN);
  end
  else
  begin
    if FCompSel < 0 then
      FCompSel := 0
    else if FCompSel >= LN then
      FCompSel := LN - 1;
  end;
end;

{ 弹层渲染：贴 caret 下方（下方装不下翻上方），宽 ≤60 且不越右栏；行 = 候选
  词 + 右列来源；溢出走 modal 滚动数学。弹层覆盖的行显式失效（行缓存探针
  被覆盖，下一帧必须重绘底层行）。 }
procedure TEditorPageCtl.CompRender(ABuf: TBuffer; const ALayout: TSessionLayout;
  ARows, LGutW: Integer);
var
  LN, LVis, LTop, LBoxW, LBoxH, LX, LY, LI, LRowY: Integer;
  LBodyTop, LBodyBottom, LMaxW, LContentW, LScrollX: Integer;
  LBaseStyle, LDimStyle, LSelStyle, LBorderStyle, LTitleStyle: TStyle;
  LLabel, LDetail, LTitle: string;
  LCols: Integer;
  LThumbOfs, LThumbH: Integer;
begin
  if (not FCompOpen) or (System.Length(FCompItems) = 0) or (ARows < 3) then
  begin
    if FCompBoxW > 0 then
      CompClose;                         { 无空间/空列表：不留半框 }
    Exit;
  end;
  LBodyTop := Integer(ALayout.Side.Y) + 1;
  LBodyBottom := Integer(ALayout.Side.Bottom) - 2;   { 末行 = 页脚上一行 }
  if LBodyBottom < LBodyTop then
    Exit;
  LN := System.Length(FCompItems);
  LVis := LN;
  if LVis > kEditorCompVisible then
    LVis := kEditorCompVisible;
  if LVis > LBodyBottom - LBodyTop - 1 then
    LVis := LBodyBottom - LBodyTop - 1;              { 上下边框后至少 1 行 }
  if LVis < 1 then
    Exit;
  LBoxH := LVis + 2;
  LMaxW := Integer(ALayout.Side.Width);
  if LMaxW < 4 then
    Exit;
  LBoxW := kEditorCompMaxW;
  if LBoxW > LMaxW then
    LBoxW := LMaxW;
  if LBoxW < kEditorCompMinW then
    LBoxW := LMaxW;
  if LBoxW < 4 then
    Exit;
  { 水平锚点：caret 列；右侧越界左移，仍越界贴栏左。 }
  LX := FCompCaretX;
  if LX < Integer(ALayout.Side.X) then
    LX := Integer(ALayout.Side.X);
  if LX + LBoxW > Integer(ALayout.Side.X) + LMaxW then
    LX := Integer(ALayout.Side.X) + LMaxW - LBoxW;
  if LX < Integer(ALayout.Side.X) then
    LX := Integer(ALayout.Side.X);
  { 垂直锚点：caret 下一行；装不下翻上方；再不行贴正文顶。 }
  LY := FCompCaretY + 1;
  if (FCompCaretY < LBodyTop) or (LY + LBoxH - 1 > LBodyBottom) then
    LY := FCompCaretY - LBoxH;
  if LY < LBodyTop then
    LY := LBodyTop;
  if LY + LBoxH - 1 > LBodyBottom then
    LY := LBodyBottom - LBoxH + 1;
  if LY < LBodyTop then
    Exit;
  FCompBoxX := LX;
  FCompBoxY := LY;
  FCompBoxW := LBoxW;
  FCompBoxH := LBoxH;
  FCompVis := LVis;
  LContentW := LBoxW - 2;
  LBaseStyle := StyleFgBg(FTheme.Popup.Text, FTheme.Popup.Background);
  LDimStyle := StyleFgBg(FTheme.Dim, FTheme.Popup.Background);
  LSelStyle := ThemeStyleFocus(FTheme);
  LBorderStyle := StyleFgBg(FTheme.Popup.Border, FTheme.Popup.Background);
  LTitleStyle := StyleFgBg(FTheme.Popup.Title, FTheme.Popup.Background);
  ABuf.FillRect(TRect.Make(LX, LY, LBoxW, LBoxH), ' ', LBaseStyle);
  ABuf.FillH(LX + 1, LY, '─', LBoxW - 2, LBorderStyle);
  ABuf.FillH(LX + 1, LY + LBoxH - 1, '─', LBoxW - 2, LBorderStyle);
  ABuf.SetString(LX, LY, '┌', LBorderStyle);
  ABuf.SetString(LX + LBoxW - 1, LY, '┐', LBorderStyle);
  ABuf.SetString(LX, LY + LBoxH - 1, '└', LBorderStyle);
  ABuf.SetString(LX + LBoxW - 1, LY + LBoxH - 1, '┘', LBorderStyle);
  for LI := 1 to LBoxH - 2 do
  begin
    ABuf.SetString(LX, LY + LI, '│', LBorderStyle);
    ABuf.SetString(LX + LBoxW - 1, LY + LI, '│', LBorderStyle);
  end;
  LTitle := ' completion ';
  if LBoxW >= 18 then
    ABuf.SetString(LX + 2, LY, ClipToWidth(LTitle, LBoxW - 4), LTitleStyle);
  LTop := ModalListTop(FCompSel, LVis, LN);
  FCompTop := LTop;
  LScrollX := LX + LBoxW - 2;
  if LN > LVis then
    Dec(LContentW);
  for LI := 0 to LVis - 1 do
  begin
    if LTop + LI >= LN then
      Break;
    LRowY := LY + 1 + LI;
    LLabel := FCompItems[LTop + LI].Text;
    LDetail := '';
    case FCompItems[LTop + LI].Kind of
      eckKeyword: LDetail := '关键字';
      eckBuffer: LDetail := '本文件';
      eckSnippet: LDetail := '片段';
    end;
    if LTop + LI = FCompSel then
    begin
      ABuf.FillRect(TRect.Make(LX + 1, LRowY, LContentW, 1), ' ', LSelStyle);
      LCols := ABuf.SetStringN(LX + 1, LRowY, LLabel, LContentW, LSelStyle);
      if (LDetail <> '') and (LCols + 3 <= LContentW) then
        ABuf.SetStringN(LX + 1 + LCols + 2, LRowY, LDetail,
          LContentW - LCols - 2, LSelStyle);
    end
    else
    begin
      LCols := ABuf.SetStringN(LX + 1, LRowY, LLabel, LContentW, LBaseStyle);
      if (LDetail <> '') and (LCols + 3 <= LContentW) then
        ABuf.SetStringN(LX + 1 + LCols + 2, LRowY, LDetail,
          LContentW - LCols - 2, LDimStyle);
    end;
  end;
  if LN > LVis then
  begin
    LThumbOfs := ModalThumbStart(LN, LVis, LVis, LTop);
    LThumbH := ModalThumbSize(LN, LVis, LVis);
    if LThumbH < 1 then
      LThumbH := 1;
    for LI := 0 to LVis - 1 do
      if (LI >= LThumbOfs) and (LI < LThumbOfs + LThumbH) then
        ABuf.SetString(LScrollX, LY + 1 + LI, '█',
          StyleFgBg(FTheme.Popup.ScrollbarThumb, FTheme.Popup.Background))
      else
        ABuf.SetString(LScrollX, LY + 1 + LI, '│',
          StyleFgBg(FTheme.Popup.Scrollbar, FTheme.Popup.Background));
  end;
  { 弹层覆盖的行：行缓存必须失效（探针格已被弹层像素顶掉；显式失效让下一帧
    一定重绘底层行，弹层移走/关闭不留残影）。 }
  for LI := LY to LY + LBoxH - 1 do
    FRowService.Invalidate(LI);
end;

{ 参数提示（页脚）：caret 在未闭合 '(' 内 → `Name(params) · i/n`。上下文按
  (内容世代, caret) 缓存；声明参数按名字缓存（声明改动在下一次名字切换/重开
  面时刷新——提示是辅助面，不做每次按键全篇回扫）。 }
function TEditorPageCtl.SignatureHint: string;
var
  LCaret, LStart: Integer;
  LWin, LName: string;
  LIdx: Integer;
begin
  Result := '';
  if (not FEd.IsOpen) or FEd.ReadOnly or (FEd.Editor = nil) then
    Exit;
  LCaret := FEd.CaretByte;
  if (FSigRev = FEd.TokenRevision) and (FSigCaret = LCaret) then
    Exit(FSigHint);
  FSigRev := FEd.TokenRevision;
  FSigCaret := LCaret;
  FSigHint := '';
  LWin := FEd.CaretWindow(CODE888_TUI_EDIT_SIGNATURE_BACK, 0, LStart);
  if LWin = '' then
    Exit;
  if not EditorSignatureContext(LWin, LCaret - LStart, LName, LIdx) then
    Exit;
  if (FSigParamsName <> LName) or (FSigParamsRev < 0) then
  begin
    FSigParamsText := EditorSignatureParams(FEd.EditorContent, LName);
    FSigParamsName := LName;
    FSigParamsRev := FEd.TokenRevision;
  end;
  if FSigParamsText = '' then
    Exit;
  FSigHint := EditorSignatureFormat(LName, FSigParamsText, LIdx);
  Result := FSigHint;
end;

function TEditorPageCtl.CompletionOpen: Boolean;
begin
  Result := FCompOpen;
end;

function TEditorPageCtl.CompletionText: string;
begin
  if FCompOpen and (FCompSel >= 0) and
    (FCompSel < System.Length(FCompItems)) then
    Result := FCompItems[FCompSel].Text
  else
    Result := '';
end;

function TEditorPageCtl.CompletionCount: Integer;
begin
  if FCompOpen then
    Result := System.Length(FCompItems)
  else
    Result := 0;
end;

function TEditorPageCtl.BarKey(const AEv: TKeyEvent): Boolean;
var
  R: TFindBarKeyResult;
  LPasteText: string;
begin
  Result := False;
  if FBarKind = ebkNone then
    Exit;
  Result := True;                        { 栏开：一律吞键 }
  { T4.1：键路全权委托纯模型（core TLineEdit 编辑内核 + 元键/历史/标志）。
    宿主只按 TFindBarKeyResult 位执行副作用。 }
  R := FBarModel.HandleKey(AEv);
  if R.UndoRedo then
  begin
    FEd.KeyOp(AEv);                      { Ctrl+Z/Y 直达编辑面撤销/重做 }
    BarChanged(False);
    SyncBarFields;
    Exit;
  end;
  if R.WantPaste then
  begin
    { T4.3：栏内 Ctrl+V 接系统剪贴板读链（与正文同一门面）。
      成功 → 写当前字段（BarPasteText 内按 goto/find/replace 收口），
      查询段变动触发重扫；失败 → 落显式 note（栏内无 core 内建可回退，
      不静默、不写空串）。 }
    if ReadPasteText(LPasteText) then
    begin
      BarPasteText(LPasteText);
      FBarModel.ClearNote;
    end
    else
      FBarModel.SetNote(kEditorBarNoClipText);
    SyncBarFields;
    Exit;
  end;
  if R.WantCopy then
  begin
    if (FCopy <> nil) and (FBarModel.SelectedText <> '') then
      FCopy(FBarModel.SelectedText);
    SyncBarFields;
    Exit;
  end;
  if R.CloseBar then
  begin
    BarClose(True);
    Exit;
  end;
  if R.Commit then
  begin
    SyncBarFields;
    BarCommit;
    Exit;
  end;
  if R.ReplaceAll then
  begin
    SyncBarFields;
    BarReplaceAll;
    Exit;
  end;
  SyncBarFields;
  if R.Research then
    ResearchFind
  else if R.Changed then
    BarChanged(False);
end;

function TEditorPageCtl.SaveBegin(out APath, AText: string): Boolean;
begin
  Result := FEd.SaveBegin(APath, AText);
end;

procedure TEditorPageCtl.PasteText(const AText: string);
var
  LFocus: TuiClipboardPasteFocus;
  LTarget: TuiClipboardPasteTarget;
begin
  if not FEd.IsOpen then
    Exit;
  { T6.2 L3：问题面板是模态——终端粘贴（evPaste 直达本口）同样不落正文。 }
  if FProbOpen then
    Exit;
  CompClose;                             { 粘贴换内容：弹层状态不再可信 }
  { T4.3：焦点路由单源（session.clipboard 纯判据）。栏开 → cptField；
    正文有选区 → cptReplaceSelection、无选区 → cptInsertCaret，两者都走
    FEd.PasteAtCaret（core 写漏斗已按选区语义处理，单撤销步不变）。 }
  case FBarKind of
    ebkGoto: LFocus := cpfGotoBar;
    ebkFind, ebkReplace: LFocus := cpfFindBar;
  else
    LFocus := cpfBody;
  end;
  LTarget := TuiClipboardPasteRoute(LFocus, FEd.HasSelection);
  if LTarget = cptField then
  begin
    BarPasteText(AText);
    Exit;
  end;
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
    FoldPersist;                         { T5.2：保存后内容 hash 变了，刷新 }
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
    CompClose;                           { 外部整文替换：弹层快照作废 }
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

procedure TEditorPageCtl.PaintGutter(ABuf: TBuffer; ARow, AX, AGutW, ALine: Integer;
  const ABase: TStyle; AIsCursorRow, AChanged: Boolean;
  AFoldMark: TFoldMark);
const
  { 变更标记：左细竖条（U+258E，1 显示列）。 }
  kChangeMark: array[0..2] of AnsiChar = #$E2#$96#$8E;
  { T5.2 折叠标记（U+25B8 ▸ / U+25BE ▾，3 字节 1 显示列）。 }
  kFoldCollapsed: array[0..2] of AnsiChar = #$E2#$96#$B8;
  kFoldOpen: array[0..2] of AnsiChar = #$E2#$96#$BE;
var
  LDigits: array[0..11] of AnsiChar;
  LN, LX, LNumW, LRight: Integer;
  LStyle, LGutterBase: TStyle;
  LSeverity: TEditorDiagnosticSeverity;
  LSign: AnsiChar;
begin
  { 底色铺满 gutter：E3-T8 起当前行 tint 与正文同源（RowFocus），
    行号/标记叠在其上（gutter 与正文同一行带，视觉连续）；E4 cursorline
    关时无 tint（与正文同步）。 }
  if AIsCursorRow and FOpts.CursorLine then
    LGutterBase := FCurrentRowStyle
  else
    LGutterBase := ABase;
  ABuf.FillRect(TRect.Make(AX, ARow, AGutW, 1), ' ', LGutterBase);
  { E4 列预算：pad 列与符号列都在 gutter 右缘；pad=0 且符号列开时单独留
    1 列（符号不压行号）。行号区宽 = AGutW - 右留列。 }
  LRight := FOpts.GutterPad;
  if FOpts.SignColumn and (LRight < 1) then
    LRight := 1;
  if AFoldMark <> fmNone then
  begin
    if AFoldMark = fmCollapsed then
      ABuf.SetStringP(AX, ARow, @kFoldCollapsed[0], 3, 1,
        FGutterStyle)
    else
      ABuf.SetStringP(AX, ARow, @kFoldOpen[0], 3, 1,
        FGutterStyle);
  end;
  if FOpts.LineNumbers then
  begin
    LNumW := AGutW - LRight;
    if AFoldMark <> fmNone then
      Dec(LNumW);
    if LNumW < 1 then
      LNumW := 1;
    LN := EditorDecToChars(ALine + 1, @LDigits[0]);
    { 右对齐到行号区末列（防御：位数超出槽宽时截高位，不越进 pad/正文）。 }
    if LN > LNumW then
      LN := LNumW;
    LX := AX;
    if AFoldMark <> fmNone then
      Inc(LX);
    Inc(LX, LNumW - LN);
    if LX < AX then
      LX := AX;
    if AIsCursorRow and FOpts.CursorLine then
      LStyle := FGutterCurrentStyle
    else
      LStyle := FGutterStyle;
    ABuf.SetStringP(LX, ARow, @LDigits[0], LN, LN, LStyle);
  end;
  if FOpts.SignColumn then
  begin
    { T6.2 L2：诊断 sign 优先于变更标记（同一列；E/W/I/H 按最高严重度）。 }
    if DiagnosticSignAt(ALine, LSeverity) then
    begin
      LSign := EditorDiagnosticSeveritySign(LSeverity);
      ABuf.SetStringP(AX + AGutW - 1, ARow, @LSign, 1, 1,
        FDiagSignStyles[Ord(LSeverity)]);
    end
    else if FGitMarks.MarkAt(ALine) <> egmNone then
    begin
      { T7.4 L1：git 标记优先于本面变更标记（HEAD 差异更权威）。 }
      LSign := EditorGitMarkSign(FGitMarks.MarkAt(ALine));
      ABuf.SetStringP(AX + AGutW - 1, ARow, @LSign, 1, 1,
        FGitStyles[Ord(FGitMarks.MarkAt(ALine))]);
    end
    else if AChanged then
      ABuf.SetStringP(AX + AGutW - 1, ARow, @kChangeMark[0],
        SizeOf(kChangeMark), 1, FSignStyle);
  end;
end;

{ 命中 run 构建（本视觉段）：命中集按 Start 升序二分到首个可能相交者，顺序
  扫到段止；字节区间 → 绝对显示列区间（行内绝对列，行服务按 AColOff 裁剪），
  右缘裁到可见列窗。当前命中 → FFrameHitCur 在本行 run 集里的下标（无 = -1）。 }
function TEditorPageCtl.BuildHitRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom,
  AByteTo, AColFrom, AColOff, ABodyW: Integer): Integer;
var
  LI, LEnd, LFrom, LTo, LColFrom, LColTo, LMax, LNeed: Integer;
  LHit: PEditorFindHit;
  LCur: Integer;
begin
  Result := 0;
  FFrameHitCurInRow := -1;
  if (FFrameHitCount <= 0) or (ALen <= 0) or (AByteTo <= AByteFrom) then
    Exit;
  LEnd := AStartByte + ALen;
  LMax := AColOff + ABodyW;
  LCur := FFrameHitCur;
  LI := EditorFindFirstIntersectP(FFrameHits, FFrameHitCount, AStartByte);
  while LI < FFrameHitCount do
  begin
    LHit := FFrameHits + LI;
    if LHit^.Start >= LEnd then
      Break;
    LFrom := LHit^.Start - AStartByte;
    if LFrom < AByteFrom then
      LFrom := AByteFrom;
    LTo := LHit^.Start + LHit^.Len - AStartByte;
    if LTo > AByteTo then
      LTo := AByteTo;
    if LTo > LFrom then
    begin
      { T2.7：命中列从视觉段起算（wrap 深段不再从行首重扫）。 }
      LColFrom := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo, AColFrom,
        LFrom);
      LColTo := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo, AColFrom,
        LTo);
      if LColFrom < 0 then
        LColFrom := 0;
      if LColTo > LMax then
        LColTo := LMax;
      if LColTo > LColFrom then
      begin
        LNeed := Result + 1;
        if System.Length(FHitRuns) < LNeed then
          System.SetLength(FHitRuns, LNeed * 2);
        FHitRuns[Result].ColFrom := LColFrom;
        FHitRuns[Result].ColTo := LColTo;
        if LI = LCur then
          FFrameHitCurInRow := Result;
        Inc(Result);
      end;
    end;
    Inc(LI);
  end;
end;

{ 括号匹配 run：只画本行配对端（各 1 显示列）；端点在视觉段外不画。 }
function TEditorPageCtl.BuildMatchRuns(ALine, ALen, AByteFrom, AByteTo, AColFrom,
  AColOff, ABodyW: Integer; AP: PAnsiChar): Integer;
var
  LOfs, LCol, LMax: Integer;
  LCount: Integer;

  procedure AddAt(AOfs: Integer);
  var
    LRun: Integer;
  begin
    if (AOfs < AByteFrom) or (AOfs >= AByteTo) or (AOfs < 0) or (AOfs >= ALen) then
      Exit;
    { T2.7：括号端列同样从视觉段起算。 }
    LCol := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo, AColFrom, AOfs);
    if (LCol + 1 <= AColOff) or (LCol >= LMax) then
      Exit;
    LRun := LCount + 1;
    if System.Length(FMatchRuns) < LRun then
      System.SetLength(FMatchRuns, 2);
    FMatchRuns[LCount].ColFrom := LCol;
    FMatchRuns[LCount].ColTo := LCol + 1;
    Inc(LCount);
  end;

begin
  LCount := 0;
  LMax := AColOff + ABodyW;
  if FFrameMatch then
  begin
    if ALine = FMatchOpenRow then
      AddAt(FMatchOpenOfs);
    if not ((FMatchCloseRow = FMatchOpenRow) and
      (FMatchCloseOfs = FMatchOpenOfs)) and (ALine = FMatchCloseRow) then
      AddAt(FMatchCloseOfs);
  end;
  Result := LCount;
end;

{ T6.2 L2：本视觉段的诊断下划线 run。store 按行窗给绝对字节区间（已裁剪、
  零宽扩 1 字节、同严重度合并）；这里只做字节 → 绝对显示列（与选区/命中
  同一 `RowDisplayColInSpanP` 单源），同严重度相邻列区间再合并。 }
function TEditorPageCtl.BuildDiagRuns(AP: PAnsiChar; ALen, AStartByte,
  AByteFrom, AByteTo, AColFrom, AColOff, ABodyW: Integer): Integer;
var
  LSpans, LI, LFrom, LTo, LColFrom, LColTo: Integer;
  LSeverity: Byte;
begin
  Result := 0;
  if (FDiagUri = '') or (FDiag = nil) or (ALen <= 0) then
    Exit;
  if (AByteTo <= AByteFrom) or (ABodyW <= 0) then
    Exit;
  LSpans := FDiag.LineSpansInto(FDiagUri, AStartByte,
    AStartByte + ALen, FDiagSpans);
  if LSpans <= 0 then
    Exit;
  for LI := 0 to LSpans - 1 do
  begin
    LFrom := Integer(FDiagSpans[LI].StartByte - AStartByte);
    LTo := Integer(FDiagSpans[LI].EndByte - AStartByte);
    if LFrom < 0 then
      LFrom := 0;
    if LTo > ALen then
      LTo := ALen;
    if LTo <= LFrom then
      Continue;
    { 与行服务同域：从视觉段起算的绝对显示列（续行不重扫行首）。 }
    LColFrom := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo,
      AColFrom, LFrom);
    LColTo := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo,
      AColFrom, LTo);
    if (LColTo <= LColFrom) or (LColFrom >= AColOff + ABodyW) or
      (LColTo <= AColOff) then
      Continue;
    LSeverity := Byte(Ord(FDiagSpans[LI].Severity));
    if (Result > 0) and (FDiagRuns[Result - 1].Severity = LSeverity) and
      (LColFrom <= FDiagRuns[Result - 1].ColTo) then
    begin
      if LColTo > FDiagRuns[Result - 1].ColTo then
        FDiagRuns[Result - 1].ColTo := LColTo;
    end
    else
    begin
      if System.Length(FDiagRuns) <= Result then
        System.SetLength(FDiagRuns, Result + 8);
      FDiagRuns[Result].ColFrom := LColFrom;
      FDiagRuns[Result].ColTo := LColTo;
      FDiagRuns[Result].Severity := LSeverity;
      Inc(Result);
    end;
  end;
end;

procedure TEditorPageCtl.PaintInlayOverlay(ABuf: TBuffer; ARow, ABodyX,
  ABodyW, ALine: Integer; const AView: TEditorVisualRow);
var
  LLine: TEditorLspInlayHintArray;
  LText: string;
  LI, LDisplayW, LX: Integer;
begin
  { wrap 非末段不画（提示挂在逻辑行末段，避免每段重复/残影）。 }
  if not AView.LastSeg then
    Exit;
  EditorLspInlayHintsOfLine(FInlayHints, ALine, LLine);
  if System.Length(LLine) = 0 then
    Exit;
  LText := '';
  for LI := 0 to System.Length(LLine) - 1 do
  begin
    if LI > 0 then
      LText := LText + ' · ';
    LText := LText + LLine[LI].Text;
  end;
  LDisplayW := Integer(StringDisplayWidth(LText));
  if (LDisplayW <= 0) or (LDisplayW >= ABodyW) then
    Exit;                              { 空间不足：fail-soft，不裁正文 }
  LX := ABodyX + ABodyW - LDisplayW;
  if LX < ABodyX then
    Exit;
  ABuf.SetStringP(LX, ARow, PAnsiChar(LText), System.Length(LText),
    LDisplayW, ThemeStyleDim(FTheme));
end;

procedure TEditorPageCtl.PaintLine(ABuf: TBuffer; ARow, AX, AWidth, AGutW, ALine,
  AStartByte, ACursorByte, AColOff: Integer; const AView: TEditorVisualRow;
  AIsCursorRow: Boolean);
const
  { E4 行尾标记 `↵`（U+21B5，1 显示列）。 }
  kEolMark: array[0..2] of AnsiChar = #$E2#$86#$B5;
var
  LP: PAnsiChar;
  LLen, LByteFrom, LByteTo, LCol, LCursorW, LBodyX, LBodyW: Integer;
  LEndCol: Integer;
  LTabN: Integer;
  LBase: TStyle;
  LRow: TTuiRowView;
  LHasSel: Boolean;
  LRunN, LI, LSelStart, LSelEnd, LFrom, LTo, LCaretLocal: Integer;
  LGR: TGraphemeResult;
  LSkip: Integer;
begin
  { 行体零拷贝视图（`editor` 行首表区间；渲染期无编辑，视图有效）——
    F19：热路径零字符串分配。 }
  FEd.LineView(ALine, LP, LLen);
  { E3-T8：当前行 tint 走装饰层（RowFocus 底），基底保持正文色；光标块
    仍是行外叠加块（独立于 tint）。 }
  LBase := ThemeStyleText(FTheme);
  LBodyX := AX + AGutW;
  LBodyW := AWidth - AGutW;
  { E3-T6 续行：gutter 对齐留白（行号只标源码行首段），底色与行底同源。 }
  if AGutW > 0 then
  begin
    if AView.FirstSeg then
      if FEd.Fold.HasCollapsed then
        PaintGutter(ABuf, ARow, AX, AGutW, ALine, LBase, AIsCursorRow,
          FEd.Changed(ALine), FEd.Fold.HeaderMark(ALine))
      else
        PaintGutter(ABuf, ARow, AX, AGutW, ALine, LBase, AIsCursorRow,
          FEd.Changed(ALine), fmNone)
    else if AIsCursorRow and FOpts.CursorLine then
      ABuf.FillRect(TRect.Make(AX, ARow, AGutW, 1), ' ',
        FCurrentRowStyle)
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
  { T2.6：行身份 = core 行版本 + 行首绝对字节；行服务据此缓存内容哈希，
    稳态帧零整行 FNV，单行编辑只失效该行。 }
  if FEd.Editor <> nil then
  begin
    LRow.LineVersion := FEd.Editor.LineVersion(ALine);
    LRow.LineId := QWord(PtrUInt(LP));   { 行叶身份：未编辑行位移仍稳定 }
    LRow.LineVersioned := True;
  end;
  LRow.Lang := FEd.Lang;
  { E3-T8 围栏行可见化：markdown 文件内、行首（可空）三反引号 → 显示语言
    lgFenceLine。行文本前缀解析与 DetectFenceLanguage 同一标记口径（零分配
    P 面）；升级面对该显示语言不产 token，故 EditorTokensInto 绕过平面。 }
  if (FEd.Lang = lgMarkdown) and (LP <> nil) then
  begin
    LSkip := 0;
    while (LSkip < LLen) and (LP[LSkip] = ' ') do
      Inc(LSkip);
    if IsFenceMarkerLineP(LP + LSkip, LLen - LSkip) then
      LRow.Lang := lgFenceLine;
  end;
  { E3-T6 视觉段：行服务按 [ByteFrom, ByteTo) 写、屏幕列减 ColOff
    （wrap 开 = 段首绝对显示列；wrap 关 = 水平偏移）。默认 0/0/0 即整行。 }
  LRow.ByteFrom := LByteFrom;
  LRow.ByteTo := LByteTo;
  LRow.ColFrom := AColOff;
  LRow.MapCol := AView.MapCol;
  { 光标字节只挂「真正画块」的视觉段：行键含它，光标跨段/跨行时旧段/旧行
    自动失效重绘（每次移动只失效 1–2 行，满足 miss ≤3）；块本身仍由页面
    行外叠加，故该段按键即真跳回读。 }
  if AIsCursorRow and (ACursorByte >= LRow.ByteFrom) and
    (ACursorByte <= LRow.ByteTo) and
    ((ACursorByte <> LRow.ByteTo) or AView.LastSeg) then
    LRow.CaretByte := ACursorByte
  else
    LRow.CaretByte := -1;
  LRow.CaretHash := 0;
  if FFrameMultiActive then
    for LI := 0 to High(FFrameMultiCarets) do
    begin
      LCaretLocal := Integer(FFrameMultiCarets[LI] - AStartByte);
      if (LCaretLocal >= LRow.ByteFrom) and (LCaretLocal <= LRow.ByteTo) and
        ((LCaretLocal <> LRow.ByteTo) or AView.LastSeg) then
        LRow.CaretHash := (LRow.CaretHash * 16777619) xor
          QWord(Cardinal(LCaretLocal));
    end;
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
    宽度步进 = selection.RowDisplayColP 单源（tab = 运行时 tab 宽，与行服务
    展开一致）。行尾换行符不算行体：选过行尾只染到行体末列。
    E3-T6：run 仍按行内绝对显示列，行服务按视觉段自行裁剪/偏移。 }
  LHasSel := False;
  LRunN := 0;
  if FFrameMultiActive then
  begin
    for LI := 0 to High(FFrameMultiSels) do
    begin
      LSelStart := Integer(FFrameMultiSels[LI].StartByte);
      LSelEnd := Integer(FFrameMultiSels[LI].EndByte);
      if (LSelEnd <= LSelStart) or (LSelStart >= AStartByte + LLen) or
        (LSelEnd <= AStartByte) then
        Continue;
      LFrom := LSelStart - AStartByte;
      LTo := LSelEnd - AStartByte;
      if LFrom < 0 then
        LFrom := 0;
      if LTo > LLen then
        LTo := LLen;
      if LTo <= LFrom then
        Continue;
      if System.Length(FSelRuns) < LRunN + 1 then
        System.SetLength(FSelRuns, LRunN + 1);
      { T2.7：选区列从视觉段起算，深 wrap 段不再从行首扫。 }
      FSelRuns[LRunN].ColFrom := RowDisplayColInSpanP(LP, LLen, LRow.ByteFrom,
        LRow.ByteTo, LRow.MapCol, LFrom);
      FSelRuns[LRunN].ColTo := RowDisplayColInSpanP(LP, LLen, LRow.ByteFrom,
        LRow.ByteTo, LRow.MapCol, LTo);
      if FSelRuns[LRunN].ColTo > FSelRuns[LRunN].ColFrom then
        Inc(LRunN);
    end;
  end
  else if FFrameHasSel and (FFrameSelStart < AStartByte + LLen) and
    (FFrameSelEnd > AStartByte) then
  begin
    LFrom := FFrameSelStart - AStartByte;
    LTo := FFrameSelEnd - AStartByte;
    if LFrom < 0 then
      LFrom := 0;
    if LTo > LLen then
      LTo := LLen;
    if LTo > LFrom then
    begin
      if System.Length(FSelRuns) < 1 then
        System.SetLength(FSelRuns, 1);
      FSelRuns[0].ColFrom := RowDisplayColInSpanP(LP, LLen, LRow.ByteFrom,
        LRow.ByteTo, LRow.MapCol, LFrom);
      FSelRuns[0].ColTo := RowDisplayColInSpanP(LP, LLen, LRow.ByteFrom,
        LRow.ByteTo, LRow.MapCol, LTo);
      if FSelRuns[0].ColTo > FSelRuns[0].ColFrom then
        LRunN := 1;
    end;
  end;
  if LRunN > 0 then
  begin
    LRow.SelRuns := @FSelRuns[0];
    LRow.SelCount := LRunN;
    LHasSel := True;
  end;
  if LHasSel then
    LRow.SelHash := TuiSelRunsHash(LRow.SelRuns, LRow.SelCount)
  else
    LRow.SelHash := TuiSelRunsHash(nil, 0);
  { E3-T8 行装饰：位 + 列 run 全部进入行缓存键（装饰变化只失效受影响行）。
    绘制优先级（行服务内落地）：命中 > 选区 > 括号匹配 > 参考线/空白点 >
    当前行/围栏 tint > 基底。 }
  LRow.Decor := [];
  if AGutW > 0 then
    Include(LRow.Decor, rdGutter);
  if AIsCursorRow and FOpts.CursorLine then
    Include(LRow.Decor, rdCurrentRow);
  if FGuidesOn then
    Include(LRow.Decor, rdGuide);
  if FWhitespaceOn then
    Include(LRow.Decor, rdWhitespace);
  if LRow.Lang = lgFenceLine then
    Include(LRow.Decor, rdFence);
  LRow.HitCount := BuildHitRuns(LP, LLen, AStartByte, LRow.ByteFrom,
    LRow.ByteTo, LRow.MapCol, AColOff, LBodyW);
  if LRow.HitCount > 0 then
  begin
    LRow.HitRuns := @FHitRuns[0];
    LRow.HitCur := FFrameHitCurInRow;
    Include(LRow.Decor, rdHit);
  end
  else
    LRow.HitCur := -1;
  LRow.MatchCount := BuildMatchRuns(ALine, LLen, LRow.ByteFrom, LRow.ByteTo,
    LRow.MapCol, AColOff, LBodyW, LP);
  if LRow.MatchCount > 0 then
  begin
    LRow.MatchRuns := @FMatchRuns[0];
    Include(LRow.Decor, rdMatch);
  end;
  { T6.2 L2：诊断下划线以列 run 进入行缓存键（发布/清除/编辑只失效受影响
    行；不做行后叠画）。 }
  LRow.DiagCount := BuildDiagRuns(LP, LLen, AStartByte, LRow.ByteFrom,
    LRow.ByteTo, LRow.MapCol, AColOff, LBodyW);
  if LRow.DiagCount > 0 then
  begin
    LRow.DiagRuns := @FDiagRuns[0];
    Include(LRow.Decor, rdDiag);
  end;
  { 光标行：本函数据行缓存命中后仍要写光标块（行外叠加），回读抽检必然
    与缓存期望不同——该行按「键即真」跳回读。E3-T6 续行标记同属行外
    叠加（写在行体末列，会覆盖行服务捕获的探针格），非末视觉段同样跳回读。
    跨页仍由其它行/源世代兜底。 }
  { E3-T6 水平滚动左缘：被上取整的宽字素左半列留空（否则上帧半字形残留）。
    wrap 开时 LayoutViewport 段首列 = MapCol → 恒 0；wrap 关时最多 1 列。 }
  LCol := LRow.MapCol - AColOff;
  if LCol > 0 then
  begin
    if LCol > LBodyW then
      LCol := LBodyW;
    if AIsCursorRow and FOpts.CursorLine then
      ABuf.FillRect(TRect.Make(LBodyX, ARow, LCol, 1), ' ',
        FCurrentRowStyle)
    else
      ABuf.FillRect(TRect.Make(LBodyX, ARow, LCol, 1), ' ', LBase);
  end;
  FRowService.RenderLine(ABuf, ARow, LBodyX, LBodyW, LRow, LBase,
    FTheme.SyntaxPalette, FDecorStyle, True,
    (LRow.CaretByte >= 0) or (not AView.LastSeg));
  { T6.4 L2：inlay 虚拟文本叠加在行尾提示列（不移位、不覆盖正文，
    避免重写行服务列映射破坏 1MiB 热路径）。默认关时连查询都不做。 }
  if FSemanticsOn and (System.Length(FInlayHints) > 0) then
    PaintInlayOverlay(ABuf, ARow, LBodyX, LBodyW, ALine, AView);
  { E3-T6 续行标记：非末视觉段行体末列（wrap 开渲染为标记预留该列；
    wrap 关恒单段不画）。 }
  if (not AView.LastSeg) and (LBodyW > 0) then
    ABuf.SetStringP(LBodyX + LBodyW - 1, ARow, PAnsiChar(EditorWrapMarker),
      System.Length(EditorWrapMarker), 1, ThemeStyleDim(FTheme));
  { E4 colorcolumn：1-based 文件显示列，整列只叠底不夺字色（CellApplyStyle
    只覆盖已设字段）。按段内列投影：wrap 段 / 水平滚动同一 AColOff 口径。 }
  if FOpts.ColorColumn > 0 then
  begin
    LCol := FOpts.ColorColumn - 1 - AColOff;
    if (LCol >= 0) and (LCol < LBodyW) then
      ABuf.SetStyle(TRect.Make(LBodyX + LCol, ARow, 1, 1), FColorColStyle);
  end;
  { E4 EOL 标记：仅末视觉段、非文件末行（末行无行尾）、内容末列有空间时画
    `↵`；光标块随后叠加（光标字符优先，标记让位）。 }
  if FOpts.EolMarks and AView.LastSeg and (ALine < FEd.LineCount - 1) then
  begin
    { T2.7：EOL 列从视觉段起算，并只探测到正文右缘（长行不整行扫宽）；
      探测越右缘 = 标记不可见，直接不画。 }
    if RowDisplayWidthBounded(LP + LRow.ByteFrom, LRow.ByteTo - LRow.ByteFrom,
      LRow.MapCol, AColOff + LBodyW + 1, LEndCol) then
    begin
      LCol := LEndCol - AColOff;
      if (LCol >= 0) and (LCol < LBodyW) then
        ABuf.SetStringP(LBodyX + LCol, ARow, @kEolMark[0], SizeOf(kEolMark), 1,
          FEolStyle);
    end;
  end;
  { T5.1：多光标时每个光标都在自己的视觉段画块（不再只画主光标行）；
    单光标路径保持既有 AIsCursorRow 早退与同一块画法。 }
  if FFrameMultiActive then
  begin
    for LI := 0 to High(FFrameMultiCarets) do
    begin
      LCaretLocal := Integer(FFrameMultiCarets[LI] - AStartByte);
      PaintCaretAt(ABuf, ARow, LBodyX, LBodyW, LLen, AColOff, LCaretLocal,
        LP, LRow.ByteFrom, LRow.ByteTo, LRow.MapCol, AView.LastSeg);
    end;
    Exit;
  end;
  if not AIsCursorRow then
    Exit;
  if ACursorByte >= 0 then
    PaintCaretAt(ABuf, ARow, LBodyX, LBodyW, LLen, AColOff, ACursorByte,
      LP, LRow.ByteFrom, LRow.ByteTo, LRow.MapCol, AView.LastSeg);
end;

procedure TEditorPageCtl.PaintCaretAt(ABuf: TBuffer; ARow, LBodyX, LBodyW, LLen,
  AColOff, ACursorByte: Integer; LP: PAnsiChar; AByteFrom, AByteTo, AMapCol: Integer;
  ALastSeg: Boolean);
var
  LCol, LCursorW, LTabN: Integer;
  LGR: TGraphemeResult;
begin
  if ACursorByte < 0 then
    Exit;
  if (ACursorByte < AByteFrom) or (ACursorByte > AByteTo) then
    Exit;
  if (ACursorByte = AByteTo) and (not ALastSeg) then
    Exit;
  LCol := RowDisplayColInSpanP(LP, LLen, AByteFrom, AByteTo, AMapCol,
    ACursorByte) - AColOff;
  if (LCol < 0) or (LCol >= LBodyW) then
    Exit;
  if ACursorByte >= LLen then
  begin
    ABuf.SetStringN(LBodyX + LCol, ARow, ' ', 1, FCaretBlockStyle);
    Exit;
  end;
  if LP[ACursorByte] = #9 then
  begin
    LTabN := TuiTabWidthGet;
    if LTabN < 1 then
      LTabN := 1;
    LTabN := LTabN - ((AColOff + LCol) mod LTabN);
    if LTabN > System.Length(FTabFill) then
      LTabN := System.Length(FTabFill);
    if LTabN > 0 then
      ABuf.SetStringN(LBodyX + LCol, ARow, FTabFill, LTabN, FCaretBlockStyle);
    Exit;
  end;
  LGR := GraphemeNext(PByte(LP) + ACursorByte, SizeUInt(LLen - ACursorByte));
  LCursorW := LGR.Width;
  if LCursorW < 1 then
    LCursorW := 1;
  if LCol + LCursorW > LBodyW then
    LCursorW := LBodyW - LCol;
  if LCursorW < 1 then
    Exit;
  ABuf.SetStringP(LBodyX + LCol, ARow, LP + ACursorByte, LGR.ByteLen, LCursorW,
    FCaretBlockStyle);
end;

procedure TEditorPageCtl.Render(ABuf: TBuffer; const ALayout: TSessionLayout);
var
  LPrevRect: TRect;
  LWidth, LHeight, LRows, LLineCount, LCursorRow, LColUnused: Integer;
  LI, LViewCount, LCaretByte, LCursorByte, LGutW, LBodyW: Integer;
  LWrapCols, LColFrom, LColTo, LColOff: Integer;
  LCol: Integer;
  LHScroll: Boolean;
  LHead, LNote, LPath, LExtNote: string;
  FOutlineCrumbNow: string;   { T6.3 L7b：本帧 breadcrumb（页头缓存键） }
  LView: TEditorVisualRow;
  LStickyView: TEditorVisualRow;
  LStickyRow: Integer;
  LMulti: TTextSelectionSet;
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
    { 整块铺底抹掉行缓存探针格（含行外叠加的光标块/续行标记）：换手与换
      尺寸后必须全失效，否则跳过回读的行走 cache hit 不重绘，留下空白/旧块。 }
    FRowService.InvalidateAll;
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
    断行与水平跟随的基准。E4：行号/符号列/pad 由解析终值决定（缺省同 E3）。 }
  LGutW := EditorGutterWidthFor(LWidth, LLineCount, FOpts);
  if FEd.Fold.HasCollapsed then
    Inc(LGutW);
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
  { T5.1：多光标帧快照。主光标由页控按集合落位，页头/视口跟随同一主光标；
    行内选区/光标块在 PaintLine 按集合裁剪，不再只认单选区。 }
  FFrameMultiActive := FEd.MultiActive;
  SetLength(FFrameMultiSels, 0);
  SetLength(FFrameMultiCarets, 0);
  if FFrameMultiActive then
  begin
    LMulti := FEd.MultiSelections;
    SetLength(FFrameMultiSels, System.Length(LMulti.Ranges));
    SetLength(FFrameMultiCarets, System.Length(LMulti.Ranges));
    for LI := 0 to High(LMulti.Ranges) do
    begin
      FFrameMultiSels[LI] := LMulti.Ranges[LI];
      FFrameMultiCarets[LI] := LMulti.Ranges[LI].EndByte;
    end;
    LCaretByte := Integer(FEd.Multi.PrimaryCaret);
    if FEd.Editor <> nil then
      LCursorRow := FEd.Editor.LineOfByte(LCaretByte);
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
  LStickyRow := -1;
  if FEd.Fold.Count > 0 then
    LStickyRow := FEd.Fold.StickyHeader(FEd.TopRow);
  { 视口末行以下：文件不足一屏（或 wrap 段数收缩）时整段保持正文底（无行号、
    无旧字）。这是整块铺底之外唯一需要按帧清底的正文区域。 }
  if LViewCount < LRows then
    ABuf.FillRect(TRect.Make(ALayout.Side.X,
      Integer(ALayout.Side.Y) + 1 + LViewCount, LWidth, LRows - LViewCount),
      ' ', ThemeStyleText(FTheme));
  { E3-T2 帧内查找装饰：命中集借用视图。E3-T8 起命中以列区间进入行视图并
    参与行缓存键（不再行后叠加），命中集变化只失效受影响行，无需整页失效。 }
  FFrameHits := FEd.FindHitPtr;
  FFrameHitCount := FEd.FindHitCount;
  FFrameHitCur := FEd.FindCursor;
  { E3-T8 括号匹配：caret 相邻字节对（缓存键 = caret + 内容世代，未变即
    O(1) 取回；选区/查找栏不抑制显示——纯装饰面）。 }
  FFrameMatch := FEd.BracketMatchAtCaret(FMatchOpenRow, FMatchOpenOfs,
    FMatchCloseRow, FMatchCloseOfs);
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
  if FFrameMultiActive then
  begin
    if LExtNote <> '' then
      LExtNote := LExtNote + ' · ';
    LExtNote := LExtNote + IntToStr(FEd.MultiCount) + ' 光标';
  end;
  { T6.3 L7b：breadcrumb 由当前符号树与 caret 位置派生，进页头缓存键
    （光标移动到别的符号内时页头必须重算，即使行列/宽高都没变）。 }
  FOutlineCrumbNow := BreadcrumbText;
  if (FHeadPath <> LPath) or (FHeadDirty <> FEd.DirtyFlag) or
    (FHeadCursorRow <> LCursorRow) or (FHeadLineCount <> LLineCount) or
    (FHeadWidth <> LWidth) or (FHeadExt <> FExternalChanged) or
    (FHeadReadOnly <> FEd.ReadOnly) or
    (FHeadMulti <> FEd.MultiCount) or (FHeadWrap <> FEd.WrapOn) or
    (FHeadScroll <> LHScroll) or (FHeadColOff <> FEd.ColOff) or
    (FHeadCrumb <> FOutlineCrumbNow) or (FBuffers.Count > 1) then
  begin
    FHeadPath := LPath;
    FHeadDirty := FEd.DirtyFlag;
    FHeadCursorRow := LCursorRow;
    FHeadLineCount := LLineCount;
    FHeadWidth := LWidth;
    FHeadExt := FExternalChanged;
    FHeadReadOnly := FEd.ReadOnly;
    FHeadMulti := FEd.MultiCount;
    FHeadWrap := FEd.WrapOn;
    FHeadScroll := LHScroll;
    FHeadColOff := FEd.ColOff;
    FHeadCrumb := FOutlineCrumbNow;
    if FBuffers.Count > 1 then
      FHeadCache := TabStripText(LWidth)
    else
      FHeadCache := EditorHeaderText(LPath, FEd.DirtyMark, LCursorRow,
        LLineCount, LWidth, LExtNote, LColFrom, LColTo) + FHeadCrumb;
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
  { E5 弹层锚点：本帧光标块的屏幕位置（贴 caret 下方；不在视口内 = -1）。 }
  FCompCaretX := -1;
  FCompCaretY := -1;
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
    { E5 弹层锚点：光标所在视觉段 → 屏幕列；段尾（非末段）不算本段。 }
    if LView.Row = LCursorRow then
    begin
      FEd.LineView(LView.Row, LP, LLen);
      if (LCursorByte >= 0) and (LCursorByte >= LView.ByteFrom) and
        (LCursorByte <= LView.ByteTo) and
        ((LCursorByte < LView.ByteTo) or LView.LastSeg) then
      begin
        { T2.7：弹层锚点列从视觉段起算（深 wrap 段不再整行扫）。 }
        LCol := RowDisplayColInSpanP(LP, LLen, LView.ByteFrom, LView.ByteTo,
          LView.MapCol, LCursorByte) - LColOff;
        if LCol < 0 then
          LCol := 0;
        if LCol >= LBodyW then
          LCol := LBodyW - 1;
        FCompCaretX := Integer(ALayout.Side.X) + LGutW + LCol;
        FCompCaretY := Integer(ALayout.Side.Y) + 1 + LI;
      end;
    end;
    PaintLine(ABuf, Integer(ALayout.Side.Y) + 1 + LI, Integer(ALayout.Side.X),
      LWidth, LGutW, LView.Row, LView.RowStart,
      LCursorByte, LColOff, LView, LView.Row = LCursorRow);
  end;
  { T5.2 sticky 头：视口顶部落在已折叠区间体内时，用最近的 fold 头覆盖
    首条正文行（渲染覆盖，不改视口容量/鼠标行映射）。 }
  if LStickyRow >= 0 then
  begin
    LStickyView := Default(TEditorVisualRow);
    LStickyView.Row := LStickyRow;
    LStickyView.RowStart := Integer(FEd.Editor.LineStart(LStickyRow));
    FEd.LineView(LStickyRow, LP, LLen);
    LStickyView.ByteTo := LLen;
    LStickyView.FirstSeg := True;
    LStickyView.LastSeg := True;
    PaintLine(ABuf, Integer(ALayout.Side.Y) + 1, Integer(ALayout.Side.X),
      LWidth, LGutW, LStickyRow, LStickyView.RowStart, -1, 0, LStickyView,
      False);
  end;
  { E5 补全弹层：正文之后、页脚之前（不越页脚行）。 }
  CompRender(ABuf, ALayout, LRows, LGutW);
  { T6.3 L3b：hover 浮层。补全弹层之后画（hover 更「临时」，不应被补全
    盖住而在视觉上消失）；锚点用补全已算好的 caret 屏幕坐标，同一坐标系
    单源，不另算一遍。 }
  if FHoverState.Active then
    HoverRenderOverlay(ABuf, ALayout);
  { T6.3 L3c：signature 浮层（hover 之后；两者锚点相同，hover 优先显示时
    signature 不再叠一层——同一 caret 同时有两者时以 hover 为准）。 }
  if FSigState.Active and (not FHoverState.Active) then
    SignatureRenderOverlay(ABuf, ALayout);
  { T6.2 L3 问题面板：正文/补全之后、页脚之前；底锚由 ModalGeom 留出页脚
    行，页头仍可见（面板只覆盖正文区）。 }
  if FProbOpen then
    ProblemRender(ABuf, ALayout);
  { T6.3 L4b：references 列表复用问题面板绘制（同几何、同键路语义）。 }
  if FRefState.Active then
    SessionViewProblemsRender(ABuf, ALayout.Side, FRefState.Rows,
      FRefState.Selected, FDiagUri,
      ' 引用 · ' + IntToStr(FRefState.Count) + ' 处', ' 无引用',
      FTheme);
  { T6.3 L7b：outline 面板（同为问题面板几何；references 与 outline 互斥由
    键路保证，同一时刻只显示一个）。 }
  if FOutlineOn then
    SessionViewProblemsRender(ABuf, ALayout.Side, FOutlineRows, FOutlineSel,
      FDiagUri, ' 大纲 · ' + IntToStr(System.Length(FOutlineRows)) + ' 项' +
      FOutlineFilter, ' 无符号', FTheme);
  { T6.3 L5b：rename 预览面板（同几何；确认只应用当前文件）。 }
  if FRenameOn then
    SessionViewProblemsRender(ABuf, ALayout.Side, FRenameRows, FRenameSel,
      FDiagUri, ' 重命名 · ' + RenameTitle, ' 无改动', FTheme);
  { T6.3 L6b：code action 选单（同几何）。 }
  if FActionOn then
    SessionViewProblemsRender(ABuf, ALayout.Side, FActionRows, FActionSel,
      FDiagUri, ' 代码操作 · ' + IntToStr(System.Length(FActionRows)) + ' 项',
      ' 无操作', FTheme);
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
  if FProbOpen then
    LNote := kEditorProblemsHint       { 面板开：全局键提示优先于旧备忘 }
  else if LNote = '' then
  begin
    if (FSaveHint <> '') and (FSaveHintTok = FEd.TokenRevision) then
      LNote := FSaveHint
    else
    begin
      FSaveHint := '';                   { 世代已变：保存行文自然失效 }
      if FCompOpen then
        LNote := kEditorCompleteHint
      else if FEd.ReadOnly then
        LNote := kEditorReadOnlyHint
      else
      begin
        LNote := SignatureText;   { T6.3 L3c：LSP 优先，本地回退 }
        if LNote = '' then
        begin
          if FEd.UndoBytes > 0 then
            LNote := kEditorUndoHint
          else if FDiag.Count > 0 then
            LNote := kEditorProblemHint
          else
            LNote := kEditorIdleHint;
        end;
      end;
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
