{ S45i —— 键路分域编排（组合面）：`ApplyEvent` 的**优先级路由**与十段
  域内执行体。

  归属：从 `code888.tui.session` 搬出的**键路**面（session-split-plan 刀 7）。
  搬之前的 `ApplyEvent` 是 303 行单方法，十个优先级域（confirm 拒因框 →
  复核 overlay → 对话模态 → `/resume` 抽屉 → 左树 → slash 菜单 → 补全面板
  → todo 子视图 → 编辑器前导航 → 编辑器/全局映射）按 `Exit(...)` 早退串在
  一处，改任何一段都得在整块里数 `Exit`。本单元把**路由顺序**收成
  `KeyOp` 里的十行调用，每段域体一个方法，优先级一眼可见。

  持有什么：**什么都不持**。reducer 状态（`FState`）、拒因框（`FConfirm`）、
    todo 选区（`FTodoSel`）、响应树（`FTree`）、视口（`FViewport`）、
    自定义键位表（`FKeybinds`）六处一律按**字段地址**借——它们每帧/每键被
    reducer 回写或被 `SetKeybinds` 换装，按值拷会停在旧值。
  不持有什么：编辑器（`IInputEditor` 接口，引用语义借用）、六个已拆控制器
    （补全 / 节点模态 / 复核 / 抽屉 / 左树 / 输入域回写——按实例引用借，
    直接调它们的方法，不再经会话侧的转发方法中转）、`/resume` 抽屉要读的
    会话家目录（每次按键由会话侧按值传入 `KeyOp` 的 `AHome` 形参——它会经
    `SetSessionHome` 改，不能在构造时定死）、以及唯一两条真需要窄口的面：
    reducer 派发（`ApplyMsg`）与根位置跳转（`JumpToRootPos`，要
    `FModel.BlockStartRow` 算绝对行，属装配面）。

  纯度：十个域的**决策**全部单源在 `code888.tui.session.input` 的纯 op
    （SessionConfirmKeyOp / SessionModalKeyOp / SessionSlashKeyOp /
    SessionTodoKeyOp / SessionPreEditKeyOp）与既有单元的 KeyOp
    （抽屉 / 左树 / 补全 / 复核）。本单元只执行分支体，**不新增任何判据**，
    也不改分支语义与优先级——搬迁是逐字搬运，三处改写都是「早退折成出参」
    这一件事的同一个形状：
      ① `Exit(N)` ⇒ `AHandled := True` 在段首一次性置位；
      ② 原本「落到 case 之外继续下一域」的 `ckoPass` / `peoPass` 显式写成
         `AHandled := False`（行为与原先落穿一致，写出来是为了让「域外」
         不必靠读枚举成员表推）；
      ③ `mkoAct*` 四段原本 `ApplyMsg(...); Exit(0);`——**丢弃**派发返回值、
         恒回 0，逐字保留（改成 `Exit(ApplyMsg(...))` 会把 effect 条数从
         0 变成 N，是本刀最容易踩的语义漂移点）。

  S45n 追加 `EditorDispatch`（刀 10 第三刀，从 `TuiSession` 并入 31 行）：
    **零新依赖、零构造参数改动**——方法体只用一个字段 `FEditor`，另两个被它调的
    `SyncComposerFromEditor` / `RefreshCompletion` 本来就只是
    `FPasteCtl.SyncComposer` 与 `FCompletionCtl.Refresh` 的一层转发，而这三个
    实例 `TKeyRouteCtl` 刀 7 就持有着。`RefreshCompletion` 的**三个调用点全在
    本方法体内**，搬走后它成了零调用者的私有转发，本刀一并删除（死代码不留）。搬进来是因为它和本单元已那段键盘侧
    （`FEditor.HandleKey` + `FPaste.SyncComposer` + `FCompletion.Refresh`）
    是**同一个域的两半**：一边是物理键、一边是合成消息（打字 / 退格 / 光标
    移动）。落到一起之后「输入怎么进编辑器」在本仓只有一个归属，读者不必
    在两个单元之间找。会话侧的落点是 public 的 `MsgEditorCb`——它是
    `session.input` 编辑器分支缝的方法指针，Self 必须是 `TuiSession`，
    那边只留一行。
}
unit code888.tui.session.keyroute;

interface

uses
  code888.tui.session.confirm.types,

  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor,
  code888.tui.app,
  code888.tui.session.completion,
  { S45n 编辑器消息派发（打字 / 退格 / 光标移动）要调 composer 的三条纯编排，
    显式引——不靠 completion 的传递依赖。 }
  code888.tui.session.composer,
  code888.tui.session.export,
  code888.tui.session.nodemodal,
  code888.tui.session.paste,
  code888.tui.session.escarm,
  code888.tui.port,
  code888.tui.session.pickerctl,
  code888.tui.session.review,
  code888.tui.review,
  code888.tui.session.state,
  code888.tui.session.tree,
  code888.tui.session.view.frame,
  code888.tui.session.view.sel,
  { t13n：选区段要经 view 接缝清选区，接缝那侧的类型别名指向本单元的
    TTextSelection——FPC 不做单元名传递可见性，故显式引。 }
  code888.tui.selection,
  code888.tui.keybinds,
  { T4.5：命令面板的目录类型 + 过滤/跟随纯面（单源复用，不写第二套）。 }
  code888.tui.slash,
  code888.tui.session.picker,
  code888.tui.session.commands,
  { P2-165：主题选择器枚举面（Count/At/Name）与预览态判据。 }
  code888.tui.theme,
  code888.tui.tree;

type
  PTuiState = ^TTuiState;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  PTSessionResponseTree = ^TSessionResponseTree;
  TSessionViewport = code888.tui.session.state.TSessionViewport;
  PTSessionViewport = ^TSessionViewport;
  TSessionKeybinds = code888.tui.keybinds.TKeybindMap;
  PTSessionKeybinds = ^TSessionKeybinds;
  TSessionConfirmBox = code888.tui.session.state.TSessionConfirmBox;
  PTSessionConfirmBox = ^TSessionConfirmBox;
  TSessionTodoSel = code888.tui.session.state.TSessionTodoSel;
  PTSessionTodoSel = ^TSessionTodoSel;
  { t13n：选区（pointerctl 自持的瞬态态，借指针；本单元只读 Active + 清它） }
  TSessionSelection = code888.tui.selection.TTextSelection;
  PTSessionSelection = ^TSessionSelection;
  { t13w：arm + stash 记录（会话自持瞬态，借指针；判据单源见 escarm 纯面，
    本单元只执行：标记/发射/进槽/取回/解标记）。 }
  TSessionEscArm = code888.tui.session.escarm.TSessionEscArm;
  PTSessionEscArm = ^TSessionEscArm;
  { 会话时钟窄口（arm 的 TTL 用它；与指针/剪贴板控制器同形 @GetNowSeconds）。 }
  TKeyRouteNowSecFn = function: Double of object;

  { reducer 派发窄口（→ 会话侧 ApplyMsg：所有键路的副作用最终都落到它）。 }
  TDispatchMsgFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  { 根位置跳转窄口（要 FModel.BlockStartRow 算绝对行，属装配面）。 }
  TJumpToRootPosFn = function(APos: Integer;
    out AEffects: array of TTuiEffect): Integer of object;
  { M-memo 备忘录键回调（会话侧 TMemoCtl.KeyEvent 同形；nil = 未就绪）。 }
  TMemoKeyFn = function(const AEv: TKeyEvent;
    out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer of object;

  TKeyRouteCtl = class
  public
    constructor Create(AState: PTuiState; AConfirm: PTSessionConfirmBox;
      ATodoSel: PTSessionTodoSel; ATree: PTSessionResponseTree;
      AViewport: PTSessionViewport; AKeybinds: PTSessionKeybinds;
      const ACommands: TuiCommandMetaArray;
      AEditor: IInputEditor; ACompletion: TCompletionCtl;
      ANodeModal: TNodeModalCtl; AReview: TReviewCtl; AMemoKey: TMemoKeyFn;
      APicker: TPickerCtl; ASessionTree: TTreeCtl; APaste: TPasteCtl;
      ASelection: PTSessionSelection; AEscArm: PTSessionEscArm;
      ADispatch: TDispatchMsgFn; AJumpToRootPos: TJumpToRootPosFn;
      ANowSec: TKeyRouteNowSecFn);
    destructor Destroy; override;
    { T6.3 B2：命令面板 Enter 的分流出口（可直测，不依赖 19 参数装配）。
      AName=选中命令名；返回产生的 effect 数（0/1）。}
    function CommandEnterEffectFor(const AName: string;
      out AEffect: TTuiEffect): Integer;

    { 编辑器**消息**派发：打字 / 退格 / 光标移动三条合成消息进编辑器。
      与 `KeyOp` 里那段键盘侧（`FEditor.HandleKey` + `FPaste.SyncComposer`
      + `FCompletion.Refresh`）是同一域的两半——落到一起之后「输入怎么进
      编辑器」在本仓只有一个归属。会话侧的实现缝是 public 的 `MsgEditorCb`
      （`session.input` 的编辑器分支），它必须留在 `TuiSession`（方法指针
      的 Self），体只是一行调这里。 }
    procedure EditorDispatch(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect; out AHandled: Boolean);
    { 键路总入口：十一段域按固定优先级依次试，命中即返回（返回值 = effect
      条数；域外继续落后一段）。AHome = 会话家目录（抽屉预览用，每键现取）。
      R882 T0.2：AHandled 供上层判定「遮挡层是否吃掉本键」，未命中时方可
      回落编辑页（非模态浮层如 slash/搜索靠这条回落继续收字）。 }
    function KeyOp(const AHome: string; const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { R882 T0.2：是否有键路遮挡层（不含编辑页补全——补全是页内状态）。
      AMemoOpen 由会话传入（memoctl 不在本单元类型图内）。 }
    function OverlayActive(AMemoOpen: Boolean): Boolean;
    { R882 T0.2：全局尾段（编辑器前导航 + 编辑器/全局）。遮挡层先吃但
      未命中时，页面回落之后只跑这一段，不重跑遮挡层。 }
    function KeyGlobalTail(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { T4.5：全局 chrome 键先行（命令面板/帮助）。无遮挡层时编辑器先吃键：
      编辑页把 Ctrl+K 绑成 kill-line（fallback 表），全局映射前的
      `FEditor.HandleKey` 也会吞带修饰字符（负控实测 Ctrl+Shift+P 被吞）。
      只有这两个动作享有前置：其余全局键（Tab 缩进/Ctrl+C 等）仍先给
      编辑器。 }
    function KeyGlobalChrome(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { U1：工作区键注入（会话 SetWorkRoot 转调；搜索索引复用，真源不动） }
    procedure SetWorkspaceKey(const AKey: string);
    { F-series Wave 3f: 测试探针（门测直驱，仿 IdleTimeoutForTest/QuitEventForTest） }
    function WorkspaceKeyForTest: string;

  private
    FState: PTuiState;
    PConfirm: PTSessionConfirmBox;
    PTodoSel: PTSessionTodoSel;
    PTree: PTSessionResponseTree;
    PSel: PTSessionSelection;   { t13n：借指针，只读 Active + 清（无所有权转移） }
    PViewport: PTSessionViewport;
    PKeybinds: PTSessionKeybinds;
    { T4.5：活动命令集（会话在构造时用 TuiCommandSet 生成；注册面只增，
      面板/帮助/键路共用同一份，避免每键重建目录）。 }
    FCommands: TuiCommandMetaArray;
    FEditor: IInputEditor;
    FCompletion: TCompletionCtl;
    FNodeModal: TNodeModalCtl;
    FReview: TReviewCtl;
    { M-memo 备忘录键回调（会话侧 TMemoCtl.KeyEvent 方法指针；构造后注入，
      本单元不解释 TMemoCtl 类型——TObject 借用防 keyroute↔memoctl 成环；
      nil = memo 未就绪，关态直通） }
    FMemoKeyCb: TMemoKeyFn;
    FPicker: TPickerCtl;
    FSessionTree: TTreeCtl;
    FPaste: TPasteCtl;
    PEscArm: PTSessionEscArm; { t13w：借指针（会话自持；无所有权转移） }
    FNowSec: TKeyRouteNowSecFn; { t13w：arm TTL 用钟（@GetNowSeconds 同形） }
    FDispatch: TDispatchMsgFn;
    FJumpToRootPos: TJumpToRootPosFn;
    { U1：工作区键（SetWorkRoot 注入；搜索取数经 session.index 只读复用，真源不动） }
    FWorkspaceKey: string;

    { 每段域体同形：返回值 = effect 条数；AHandled = 本域是否接管本键
      （原内联的 Exit(...) 折成这一对出参，分支体逐字不动）。 }
    function KeyConfirm(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyReview(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyNodeModal(const AHome, AWorkspaceKey: string; const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { P2-165 主题选择器段（开时独占；↑↓/Home/End 预览、Enter 提交、Esc 还原）。
      置于 `/resume` 抽屉之前：两者都是模态，但主题 picker 是更近一次打开。 }
    function KeyThemePicker(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { T4.5：命令面板段（开时独占：字符/退格改查询、↑↓/Home/End 移动、
      Enter 经 `TuiMsgSlashCommand` 走既有 SlashPush、Esc 关；无匹配时
      Enter 零动作不关面板）。 }
    function KeyCommandPalette(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { T4.5：帮助段（开时独占：↑↓/PageUp/PageDown/Home/End 滚动、Esc 关；
      其余键吞掉，避免面板开着改到底层态）。 }
    function KeyHelpOverlay(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { P2-163 终端 doctor 面板段（开时独占：y/Enter=写入、Esc=取消零副作用；
      其余键吞掉，避免面板开着却改到底层态）。 }
    function KeyDoctorPanel(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { R-B53 项目层放宽规则审阅段（开时独占：Enter/y=接受并写盘、Esc=不接受；
      其余键吞掉——这是持久放行口，绝不能让按键漏到底层变相批准）。 }
    function KeyPermReview(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyPicker(const AHome: string; const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeySessionTree(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeySlashMenu(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyCompletion(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyTodoSubview(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyPreEdit(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { t13n：选区段（Esc 清选区）。零 effect——清选区是纯会话侧瞬态。 }
    function KeySelection(const AEv: TKeyEvent;
      out AHandled: Boolean): Integer;
    { t13w：arm 段（Esc 双击确认 + Ctrl+S stash 开关）。零 effect——标记/
      进槽/取回/清空全是会话侧瞬态 + 编辑器直写（经 ReplaceContent 单步
      undo + SyncComposer，不走 dispatch 文本双写）。 }
    function KeyEscArm(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { U1 全局搜索闭环：Ctrl+G 开搜+即时取数；gsDone/gsLoading 接管 ↑/↓/Enter/Esc }
    function KeyGlobalSearch(const AHome: string; const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { M-memo 备忘录段（overlay 开时独占；关时直通后续键路） }
    function KeyMemo(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    { 设置展示开关：Ctrl+, 翻转；开时 Esc 关；其余键正交穿透 }
    function KeySettings(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
    function KeyEditorGlobal(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
  end;

implementation

uses
  nextpas.core.text.utf8,
  code888.tui.app.status,
  code888.tui.session.input;

procedure TKeyRouteCtl.EditorDispatch(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; out AHandled: Boolean);
begin
  AHandled := False;
  case AMsg.Action of
    taTypeChar:
      begin
        { 逐码点插入单源见 session.composer（InsertText 纯编排）。 }
        SessionComposerInsertText(FEditor, AMsg.Text);
        FPaste.SyncComposer;
        FCompletion.Refresh(AEffects);
        AHandled := True;
      end;
    taBackspace:
      begin
        { 退格单源见 session.composer（DeleteBackward 纯编排）。 }
        SessionComposerDeleteBackward(FEditor);
        FPaste.SyncComposer;
        FCompletion.Refresh(AEffects);
        AHandled := True;
      end;
    taComposerMove:
      begin
        { 光标移动单源见 session.composer（Move 纯编排：负左非负右）。 }
        SessionComposerMove(FEditor, AMsg.Arg);
        FPaste.SyncComposer;
        FCompletion.Refresh(AEffects);
        AHandled := True;
      end;
  end;
end;



{ B69：拒绝理由输入 cap（字节；CJK 按 3 字节/字折算约 66 字）——随键路
  一起搬，拒因框的纯决策面在 session.input。 }
const
  kConfirmFeedbackMax = 200;

constructor TKeyRouteCtl.Create(AState: PTuiState;
  AConfirm: PTSessionConfirmBox; ATodoSel: PTSessionTodoSel;
  ATree: PTSessionResponseTree; AViewport: PTSessionViewport;
  AKeybinds: PTSessionKeybinds; const ACommands: TuiCommandMetaArray;
  AEditor: IInputEditor;
  ACompletion: TCompletionCtl; ANodeModal: TNodeModalCtl;
  AReview: TReviewCtl; AMemoKey: TMemoKeyFn; APicker: TPickerCtl;
  ASessionTree: TTreeCtl;
  APaste: TPasteCtl; ASelection: PTSessionSelection;
  AEscArm: PTSessionEscArm;
  ADispatch: TDispatchMsgFn;
  AJumpToRootPos: TJumpToRootPosFn; ANowSec: TKeyRouteNowSecFn);
begin
  inherited Create;
  FState := AState;
  PConfirm := AConfirm;
  PTodoSel := ATodoSel;
  PTree := ATree;
  PViewport := AViewport;
  PKeybinds := AKeybinds;
  FCommands := ACommands;
  FEditor := AEditor;
  FCompletion := ACompletion;
  FNodeModal := ANodeModal;
  FReview := AReview;
  FMemoKeyCb := AMemoKey;
  FPicker := APicker;
  FSessionTree := ASessionTree;
  FPaste := APaste;
  PSel := ASelection;
  PEscArm := AEscArm;
  FDispatch := ADispatch;
  FJumpToRootPos := AJumpToRootPos;
  FNowSec := ANowSec;
end;

destructor TKeyRouteCtl.Destroy;
begin
  inherited Destroy;
end;

{ U1：工作区键注入（会话 SetWorkRoot 转调；空即回退全量扫） }
procedure TKeyRouteCtl.SetWorkspaceKey(const AKey: string);
begin
  FWorkspaceKey := AKey;
end;

{ F-series Wave 3f: 测试探针（只读）。 }
function TKeyRouteCtl.WorkspaceKeyForTest: string;
begin
  Result := FWorkspaceKey;
end;

function TKeyRouteCtl.KeyOp(const AHome: string; const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LHandled: Boolean;
begin
  AHandled := False;
  { 优先级顺序即模态由内到外：拒因框 → 复核 → 对话模态 → 抽屉 → 左树 →
    slash 菜单 → 补全面板 → todo 子视图 → **选区**（t13n）→ 编辑器前导航
    → 编辑器/全局。任一段 AHandled=True 即停（返回值已是该段的 effect 条数）。 }
  Result := KeyConfirm(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyReview(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  { M-memo：备忘录 overlay 开时独占（复核同形；关时直通，不吞键）。 }
  Result := KeyMemo(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  { T4.5：命令面板 / 帮助（全局 chrome 面；先于节点模态/doctor/theme 等
    更局部的浮层——它们是最近一次显式打开的全局面，且互斥由 reducer 守）。 }
  Result := KeyCommandPalette(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyHelpOverlay(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyNodeModal(AHome, FWorkspaceKey, AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyDoctorPanel(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  { R-B53：审阅面板在 doctor 之后、其余之前——它是阻断性的授权闸。 }
  Result := KeyPermReview(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyThemePicker(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyPicker(AHome, AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeySessionTree(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeySlashMenu(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyCompletion(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyTodoSubview(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  { t13n 选区段：模态段之下、编辑器段之上。 }
  Result := KeySelection(AEv, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  { t13w arm 段：选区段之下、编辑器前导航之上。选区是更局部对象故先行；
    本段只接「落回阶梯命中 etComposer」的 Esc（空闲 + 草稿非空）与 Ctrl+S，
    其余键只做解标记（grok `pending.shortcut.matches else clear` 同形）。 }
  Result := KeyEscArm(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  { U1 全局搜索段：选区/arm 之后、编辑器前导航之前（具焦点浮层已在上游吞键）。 }
  { 设置段置搜索段之前：共存时后开（Ctrl+, 常晚于 Ctrl+G）优先 Esc 关。 }
  Result := KeySettings(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyGlobalSearch(AHome, AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyGlobalTail(AEv, AEffects, AHandled);
end;

function TKeyRouteCtl.KeyGlobalChrome(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LAction: TTuiAction;
  LArg: Int64;
  LArgStr: string;
begin
  AHandled := False;
  Result := 0;
  if not SessionViewMapKey(AEv, PViewport^.H, PKeybinds^, LAction, LArg,
    LArgStr) then
    Exit;
  { 只前置两个 chrome 动作；其余全局键保持「编辑器先看」的既有优先级。 }
  if (LAction <> taCommandPalette) and (LAction <> taHelpOverlay) then
    Exit;
  AHandled := True;
  Result := FDispatch(TuiMsgFromLegacy(LAction, LArg, LArgStr), AEffects);
end;

function TKeyRouteCtl.CommandEnterEffectFor(const AName: string;
  out AEffect: TTuiEffect): Integer;
var
  LDispatch: TTuiCommandDispatch;
  LPayload: string;
begin
  Result := 0;
  AEffect.Kind := efNone;
  AEffect.Payload := '';
  TuiCommandEnterDispatch(AName, LDispatch, LPayload);
  if LDispatch = tcdEditorLsp then
  begin
    AEffect.Kind := efEditorLspCommand;
    AEffect.Payload := LPayload;
    Result := 1;
  end;
end;

function TKeyRouteCtl.KeyCommandPalette(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LIdx: TSessionPickerIndexArray;
  LN, LSel: Integer;
  LActTmp: TTuiAction;
  LEditorEffect: TTuiEffect;
begin
  AHandled := FState^.Command.Open;
  Result := 0;
  if not AHandled then
    Exit;
  { 同一开关键再按一次 = 关（与 grok `?`/opencode 面板同形；Esc 仍是
    通用退出）。 }
  if MatchKeybind(PKeybinds^, AEv, LActTmp) and
     (LActTmp = taCommandPalette) then
    Exit(FDispatch(TuiMsgSimple(taCommandPalette), AEffects));
  { 每键以当前查询重算（目录/查询任一变化都不沿用陈旧映射）。 }
  LIdx := TuiCommandFiltered(FCommands, FState^.Command.Filter);
  LN := System.Length(LIdx);
  LSel := FState^.Command.Sel;
  if LSel >= LN then
    LSel := LN - 1;
  if LSel < 0 then
    LSel := 0;
  case AEv.Code of
    kcEsc:
      Exit(FDispatch(TuiMsgSimple(taCommandPalette), AEffects));
    kcEnter:
      begin
        if LN > 0 then
        begin
          { 先落关闭态再派发：命令自身可能再开别的 overlay（/theme 等），
            本面板只清自己的查询/选中。 }
          FState^.Command.Open := False;
          FState^.Command.Filter := '';
          FState^.Command.Sel := 0;
          { T6.3 B2：编辑器 LSP 命令（/editor.*）与 agent slash 命令**分流**。
            前者是页控动作，不属于 TuiCommandParse 的语义域；直接派发
            efEditorLspCommand（Payload=命令名）由 loop 转会话。其余命令仍走
            既有 SlashPush 路径，零改。判定单源在 session.commands。 }
          if CommandEnterEffectFor(FCommands[LIdx[LSel]].Name,
            LEditorEffect) > 0 then
          begin
            if System.Length(AEffects) > 0 then
              AEffects[0] := LEditorEffect;
            Exit(1);
          end;
          Exit(FDispatch(TuiMsgSlashCommand(FCommands[LIdx[LSel]].Name),
            AEffects));
        end;
        Exit(0);
      end;
    kcUp:
      begin
        if LSel > 0 then
          Dec(LSel);
        FState^.Command.Sel := LSel;
      end;
    kcDown:
      begin
        if LSel < LN - 1 then
          Inc(LSel);
        FState^.Command.Sel := LSel;
      end;
    kcHome:
      FState^.Command.Sel := 0;
    kcEnd:
      begin
        if LN > 0 then
          FState^.Command.Sel := LN - 1
        else
          FState^.Command.Sel := 0;
      end;
    kcBackspace:
      begin
        SessionPickerFilterBackspace(FState^.Command.Filter);
        FState^.Command.Sel := 0;
      end;
    kcChar:
      begin
        { Ctrl/Alt 组合不落查询（Ctrl+C 等仍由上层/关闭语义处理，不当文本）；
          可打印字符经 picker 过滤串单源追加（UTF-8 原样）。 }
        if not (kmCtrl in AEv.Modifiers) and
           not (kmAlt in AEv.Modifiers) then
        begin
          SessionPickerFilterAppend(FState^.Command.Filter,
            UTF8EncodeToStr(AEv.Ch));
          FState^.Command.Sel := 0;
        end;
      end;
  else
    Exit(0);
  end;
end;

function TKeyRouteCtl.KeyHelpOverlay(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LTotal, LTop, LStep: Integer;
  LActTmp: TTuiAction;
begin
  AHandled := FState^.Command.HelpOpen;
  Result := 0;
  if not AHandled then
    Exit;
  if MatchKeybind(PKeybinds^, AEv, LActTmp) and (LActTmp = taHelpOverlay) then
    Exit(FDispatch(TuiMsgSimple(taHelpOverlay), AEffects));
  { 内容行数 = 6 键位 + 2 表头 + 1 空行 + 命令数（与 TuiHelpRows 同构；
    渲染侧再按盒高钳 LTop——键路只按内容行封顶，不复制可见高度）。 }
  LTotal := 9 + System.Length(FCommands);
  { 帮助键位段在存在冲突时多一行「冲突：…」（与 TuiHelpRows 同构）。 }
  if KeybindConflictText(PKeybinds^) <> '' then
    Inc(LTotal);
  LTop := FState^.Command.HelpTop;
  case AEv.Code of
    kcEsc:
      Exit(FDispatch(TuiMsgSimple(taHelpOverlay), AEffects));
    kcUp:
      if LTop > 0 then
        Dec(LTop);
    kcDown:
      if LTop < LTotal - 1 then
        Inc(LTop);
    kcPageUp:
      begin
        LStep := 10;
        if LStep > LTop then
          LStep := LTop;
        Dec(LTop, LStep);
      end;
    kcPageDown:
      begin
        LStep := 10;
        if LTop + LStep > LTotal - 1 then
          LStep := LTotal - 1 - LTop;
        if LStep < 0 then
          LStep := 0;
        Inc(LTop, LStep);
      end;
    kcHome:
      LTop := 0;
    kcEnd:
      LTop := LTotal - 1;
  else
    Exit(0);
  end;
  if LTop < 0 then
    LTop := 0;
  if LTop > LTotal - 1 then
    LTop := LTotal - 1;
  FState^.Command.HelpTop := LTop;
end;

function TKeyRouteCtl.KeyGlobalTail(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LHandled: Boolean;
begin
  AHandled := False;
  Result := KeyPreEdit(AEv, AEffects, LHandled);
  if LHandled then
  begin
    AHandled := True;
    Exit;
  end;
  Result := KeyEditorGlobal(AEv, AEffects, LHandled);
  AHandled := LHandled;
end;

{ R882 T0.2：遮挡层聚合。只列「会争抢键」的浮层；编辑页补全是页内状态，
  不在此列（否则编辑页在补全开着时永远拿不到键）。memo 由会话传入。 }
function TKeyRouteCtl.OverlayActive(AMemoOpen: Boolean): Boolean;
begin
  Result := PConfirm^.Open
    or FReview.IsOpen
    or AMemoOpen
    or (FState^.Modal.Root <> '')
    or FState^.Theme.PickerOpen
    or FState^.Command.Open
    or FState^.Command.HelpOpen
    or FState^.Recent.Open
    or FSessionTree.DrawerOpen
    or FSessionTree.SearchActive
    or (FState^.Mode = tmSlashMenu)
    or FNodeModal.SettingsIsOpen
    { 审查批次2 high-2（2026-11-28）：**Doctor / PermReview 也是独占面板**。
      它们的键路只在 KeyOp 内（本单元 :1131 / :1160），而 KeyOp 仅在
      OverlayActive=True 时才先跑。旧实现漏列这两个 ⇒ `/doctor` 或
      `/permissions` 审阅面板打开时（可经 Ctrl+P 在编辑页在场时打开），
      OverlayActive=False → 先走 TEditorPageCtl.KeyOp，该入口「编辑页在场：
      一律吞键」⇒ y/Enter/Esc 被当正文写进打开的文件（静默改脏），面板既不能
      确认也不能关闭。权限审阅是阻断性授权闸，这里变成不可操作。 }
    or FState^.Doctor.Open
    or FState^.PermReview.Open
    or (FNodeModal.GlobalSearchState.Phase <> gsEmpty);
end;

{ B3a confirm 模态键路：决策单源见 session.input（SessionConfirmKeyOp
  纯决策）；本方法仅持锁执行（字符累积/退格/提交/应答/进理由态）。
  worker 阻塞待应答：y/Y/Enter 批准，n/N/Esc 拒绝；其余键忽略；
  Ctrl 组合穿透下方原有键路（Ctrl+C → taCancel → 桥 deny 待决 +
  中断 turn，不在此吞键）。 }
function TKeyRouteCtl.KeyConfirm(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := True;
  Result := 0;
  case SessionConfirmKeyOp(PConfirm^, AEv, kConfirmFeedbackMax) of
    ckoPass:
      begin
        AHandled := False;   { 拒因框未开 → 落回键路 }
        Exit(0);
      end;
    ckoAppendChar:
      begin
        { S43 搜索框同构：可显示字符 UTF-8 累积，200 字节 cap（决策已守卫）。 }
        SessionConfirmBoxAppend(PConfirm^, UTF8EncodeToStr(AEv.Ch));
        Exit(0);
      end;
    ckoBackspace:
      begin
        SessionConfirmBoxBackspace(PConfirm^);
        Exit(0);
      end;
    ckoSubmitDeny:
      Exit(SessionInputSubmitConfirmDeny(PConfirm^, kConfirmFeedbackMax,
        AEffects));
    ckoAbortDeny:
      begin
        SessionConfirmBoxClearFeedback(PConfirm^);
        Exit(SessionInputEmitConfirmAnswer(PConfirm^, False, AEffects));
      end;
    ckoApprove:
      Exit(SessionInputEmitConfirmAnswer(PConfirm^, True, AEffects));
    ckoApproveAlways:
      Exit(SessionInputEmitConfirmAnswerAlways(PConfirm^, AEffects));
    ckoEnterFeedback:
      begin
        SessionConfirmBoxEnterFeedback(PConfirm^);
        Exit(0);
      end;
    ckoDeny:
      Exit(SessionInputEmitConfirmAnswer(PConfirm^, False, AEffects));
    ckoSelectPrev:
      begin
        SessionConfirmBoxMove(PConfirm^, -1);
        Exit(0);
      end;
    ckoSelectNext:
      begin
        SessionConfirmBoxMove(PConfirm^, 1);
        Exit(0);
      end;
    ckoScrollUp:
      begin
        SessionConfirmBoxScroll(PConfirm^, -1);
        Exit(0);
      end;
    ckoScrollDown:
      begin
        SessionConfirmBoxScroll(PConfirm^, 1);
        Exit(0);
      end;
    ckoPageUp:
      begin
        SessionConfirmBoxScroll(PConfirm^, -PConfirm^.PageLines);
        Exit(0);
      end;
    ckoPageDown:
      begin
        SessionConfirmBoxScroll(PConfirm^, PConfirm^.PageLines);
        Exit(0);
      end;
    ckoActivate:
      case ConfirmActionAt(PConfirm^.Prompt, PConfirm^.Stage,
        PConfirm^.Selected) of
        caReject:
          begin
            SessionConfirmBoxEnterFeedback(PConfirm^);
            Exit(0);
          end;
        caAllowOnce, caBreakAllow:
          Exit(SessionInputEmitConfirmAnswer(PConfirm^, True, AEffects));
        caAllowAlways:
          begin
            SessionConfirmBoxEnterAlways(PConfirm^);
            Exit(0);
          end;
        caBreakBlock:
          Exit(SessionInputEmitConfirmAnswer(PConfirm^, False, AEffects));
        caSave:
          Exit(SessionInputEmitConfirmAnswerAlways(PConfirm^, AEffects));
        caCancel, caBack:
          begin
            SessionConfirmBoxBackToPermission(PConfirm^);
            Exit(0);
          end;
        caSendDeny:
          Exit(SessionInputSubmitConfirmDeny(PConfirm^, kConfirmFeedbackMax,
            AEffects));
      end;
    ckoEnterAlways:
      begin
        SessionConfirmBoxEnterAlways(PConfirm^);
        Exit(0);
      end;
    ckoAlwaysSave:
      Exit(SessionInputEmitConfirmAnswerAlways(PConfirm^, AEffects));
    ckoAlwaysCancel:
      begin
        SessionConfirmBoxBackToPermission(PConfirm^);
        Exit(0);
      end;
    ckoRejectSubmit:
      Exit(SessionInputSubmitConfirmDeny(PConfirm^, kConfirmFeedbackMax,
        AEffects));
    ckoRejectBack:
      begin
        SessionConfirmBoxBackToPermission(PConfirm^);
        Exit(0);
      end;
    ckoIgnore:
      Exit(0);
  end;
end;

{ Wave 4 刀 13：复核 overlay 开时独占键路（决策单源见 session.input；
  y/s/n/Esc + j/k/space，其余忽略；rkNone 吞键零 effect；
  Esc=abort 经 ReviewKey 产决策 effect）。 }
function TKeyRouteCtl.KeyReview(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := FReview.IsOpen;
  Result := 0;
  if not AHandled then
    Exit;
  if SessionReviewKeyOf(True, AEv) = rkNone then
    Exit(0);
  Exit(FReview.KeyEvent(SessionReviewKeyOf(True, AEv), AEffects));
end;

{ M-memo 备忘录键路段（overlay 开时独占；本单元只调回调，
  回调 nil 或关态 = 直通后续键路）。 }
function TKeyRouteCtl.KeyMemo(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := False;
  Result := 0;
  if not Assigned(FMemoKeyCb) then
    Exit;
  Result := FMemoKeyCb(AEv, AEffects, AHandled);
end;

{ S22 对话模态键路：决策单源见 session.input（SessionModalKeyOp 纯决策）；
  本方法仅持锁执行（↑↓ 选动作 / Enter 执行选中 / Esc 关闭；
  搜索/对比/fork/X 子模态独占输入，不经 TuiMapKey、不新增全局键路径）。
  FH-D2-①：AHome/AWorkspaceKey 由 KeyOp 线程带入（FSessionHome/FWorkspaceKey），
  fork/cross 落盘分支用；失败走 FH-D Err 通道（efStatusNote 用户可见）。 }
function TKeyRouteCtl.KeyNodeModal(const AHome, AWorkspaceKey: string;
  const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LAct: Integer;
begin
  AHandled := True;
  Result := 0;
  case SessionModalKeyOp(FState^.Modal, AEv,
    FNodeModal.CacheSearchCount,
    FNodeModal.CacheDiffCandsCount,
    FNodeModal.CacheDiffItemsCount,
    FNodeModal.CacheForkCandCount,
    FNodeModal.CacheCrossCandCount,
    FNodeModal.CacheCrossItemCount,
    FNodeModal.CacheBpCandCount) of
    mkoPass:
      begin
        AHandled := False;   { 非模态域 → 落后续共享键路 }
        Exit(0);
      end;
    mkoSearchAppend:
      begin
        { 查询改字单源见 session.state（SearchAppend 纯面：累积+选中回 0）。 }
        SessionModalSearchAppend(FState^.Modal, UTF8EncodeToStr(AEv.Ch));
        FNodeModal.RebuildSearchHits;
        Exit(0);
      end;
    mkoSearchBackspace:
      begin
        { 删尾单源见 session.state（SearchBackspace 纯面）。 }
        SessionModalSearchBackspace(FState^.Modal);
        FNodeModal.RebuildSearchHits;
        Exit(0);
      end;
    mkoSearchUp:
      begin
        SessionModalSearchMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoSearchDown:
      begin
        SessionModalSearchMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoSearchJump:
      begin
        FNodeModal.SearchJump(AEffects);
        Exit(0);
      end;
    mkoSearchClose:
      begin
        { Esc 两段式第一段：关搜索回动作栏单源见 session.state（SearchClose）。 }
        SessionModalSearchClose(FState^.Modal);
        FNodeModal.ClearSearchHits;
        Exit(0);
      end;
    mkoDiffResUp:
      begin
        SessionModalDiffResMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoDiffResDown:
      begin
        SessionModalDiffResMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoDiffJump:
      begin
        FNodeModal.DiffJump(AEffects);
        Exit(0);
      end;
    mkoDiffBackToPicker:
      begin
        { Esc 两段式第二段：回 picker 单源见 session.state（DiffBackToPicker）。 }
        SessionModalDiffBackToPicker(FState^.Modal);
        Exit(0);
      end;
    mkoDiffUp:
      begin
        SessionModalDiffMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoDiffDown:
      begin
        SessionModalDiffMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoDiffBuild:
      begin
        FNodeModal.RebuildDiffTarget;
        Exit(0);
      end;
    mkoDiffClose:
      begin
        { Esc 两段式第一段：关对比回动作栏单源见 session.state（DiffClose；
          候选/记录缓存清零留此）。 }
        SessionModalDiffClose(FState^.Modal);
        FNodeModal.ClearDiffCache;
        Exit(0);
      end;
    mkoForkUp:
      begin
        SessionModalForkMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoForkDown:
      begin
        SessionModalForkMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoForkRun:
      begin
        FNodeModal.ForkRunAtSel(AHome, AWorkspaceKey, AEffects);
        if (System.Length(AEffects) >= 1) and (AEffects[0].Kind <> efNone) then
          Exit(1);
        Exit(0);
      end;
    mkoForkClose:
      begin
        { Esc：关 fork 回动作栏（选中落 fork；候选缓存清零留此）。 }
        SessionModalForkClose(FState^.Modal);
        FNodeModal.ClearForkCache;
        Exit(0);
      end;
    { P3-bptui：断点调用选择器键路（fork 同形；Enter 经 nodemodal 装配
      efBreakpointSet，空候选静默 no-op；Esc 关回动作栏选中落 breakpoint；
      P2-50：Space 经 BpSetAtSelDisabled 装配 off 载荷，同关 picker）。 }
    mkoBpUp:
      begin
        SessionModalBpMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoBpDown:
      begin
        SessionModalBpMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoBpRun:
      begin
        FNodeModal.BpSetAtSel(AEffects);
        if (System.Length(AEffects) >= 1) and (AEffects[0].Kind <> efNone) then
          Exit(1);
        Exit(0);
      end;
    mkoBpRunDisabled:
      begin
        FNodeModal.BpSetAtSelDisabled(AEffects);
        if (System.Length(AEffects) >= 1) and (AEffects[0].Kind <> efNone) then
          Exit(1);
        Exit(0);
      end;
    mkoBpClose:
      begin
        SessionModalBpClose(FState^.Modal);
        FNodeModal.ClearBpCache;
        Exit(0);
      end;
    mkoXUp:
      begin
        SessionModalXMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoXDown:
      begin
        SessionModalXMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoXBuild:
      begin
        FNodeModal.CrossBuildAtSel(AHome, AWorkspaceKey, AEffects);
        if (System.Length(AEffects) >= 1) and (AEffects[0].Kind <> efNone) then
          Exit(1);
        Exit(0);
      end;
    mkoXJump:
      begin
        FNodeModal.CrossJumpToSel(AEffects);
        Exit(0);
      end;
    mkoXBackToPicker:
      begin
        SessionModalXBackToPicker(FState^.Modal);
        Exit(0);
      end;
    mkoXResUp:
      begin
        SessionModalXResMove(FState^.Modal, -1);
        Exit(0);
      end;
    mkoXResDown:
      begin
        SessionModalXResMove(FState^.Modal, 1);
        Exit(0);
      end;
    mkoXClose:
      begin
        { Esc 两段式第一段：关跨回动作栏（选中落 xdiff；候选/结果清零留此）。 }
        SessionModalXClose(FState^.Modal);
        FNodeModal.ClearCrossCache;
        Exit(0);
      end;
    mkoScrollUp:
      begin
        FNodeModal.ScrollPage(-1);
        Exit(0);
      end;
    mkoScrollDown:
      begin
        FNodeModal.ScrollPage(1);
        Exit(0);
      end;
    mkoActPrev:
      begin
        FDispatch(TuiMsgModalSelPrev(FNodeModal.ActCount), AEffects);
        Exit(0);
      end;
    mkoActNext:
      begin
        FDispatch(TuiMsgModalSelNext(FNodeModal.ActCount), AEffects);
        Exit(0);
      end;
    mkoActRun:
      begin
        { R-B72：Sel = 可见序，派发前换成规范动作 id（掩码后两者不再恒等）。 }
        LAct := FNodeModal.ActAt(FState^.Modal.Sel);
        if LAct >= 0 then
          FDispatch(TuiMsgModalAction(LAct), AEffects);
        Exit(0);
      end;
    mkoActClose:
      begin
        FDispatch(TuiMsgSimple(taModalClose), AEffects);
        Exit(0);
      end;
    mkoIgnore:
      Exit(0);
  end;
end;

{ P2-165 主题选择器键路：开时**独占**（其余键一律吞掉，不落编辑器/slash/
  抽屉——模态内部按键不该产生旁路副作用）。

  ↑↓ 在枚举面回绕并即时预览（发 efThemePreview；loop 只热切换、不落盘），
  Home/End 跳首/尾同形；Enter 提交当前项（efThemeCommit：热切换 + 写用户
  配置）；Esc 还原打开前主题（efThemePreview(Original)）。选择态落
  `Theme.PickerSel`，预览态由 loop 回写 `Theme.Current`——本段不自己改
  `Current`，避免「键路以为改了、渲染却仍是旧值」的双源。 }
function TKeyRouteCtl.KeyDoctorPanel(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := FState^.Doctor.Open;
  Result := 0;
  if not AHandled then
    Exit;
  case AEv.Code of
    kcEnter, kcChar:
      if (AEv.Code = kcEnter) or (AEv.Ch = Ord('y')) or
        (AEv.Ch = Ord('Y')) then
      begin
        AEffects[0].Kind := efDoctorApply;
        AEffects[0].Payload := '';
        FState^.Doctor.Open := False;
        FState^.Doctor.Rows := nil;
        Result := 1;
      end;
    kcEsc:
      begin
        FState^.Doctor.Open := False;
        FState^.Doctor.Rows := nil;
      end;
  end;
end;

{ R-B53：审阅面板段。Enter/y = 接受（effect 带面板里存的载荷），
  Esc = 不接受（不写盘）。其余键一律吞掉——这是持久放行口，任何漏到底层
  的按键都可能变相批准，宁可多吞。 }
function TKeyRouteCtl.KeyPermReview(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := FState^.PermReview.Open;
  Result := 0;
  if not AHandled then
    Exit;
  { R-B55：接受载荷优先用「用户审阅过的规则原文」（Reviewed），而不是
    索引/'all'。面板开着时项目配置可能又变，索引会漂；按原文提交才能保证
    「看到的 == 授权的」。Reviewed 空 = 只有面板外直接调用才会走索引语义。 }
  { R-B58：滚动键先处理（面板可能远超可见高度）。只读模式下 Enter 不得
    触发接受——那块面板是「查看已接受清单」，按 Enter 只该关闭。 }
  case AEv.Code of
    kcUp, kcDown, kcPageUp, kcPageDown:
      begin
        { 键路只改状态（不碰 session），渲染侧读 Top 做裁剪。 }
        if AEv.Code = kcUp then
          FState^.PermReview.Top := FState^.PermReview.Top - 1
        else if AEv.Code = kcDown then
          FState^.PermReview.Top := FState^.PermReview.Top + 1
        else if AEv.Code = kcPageUp then
          FState^.PermReview.Top := FState^.PermReview.Top - 10
        else
          FState^.PermReview.Top := FState^.PermReview.Top + 10;
        if FState^.PermReview.Top < 0 then
          FState^.PermReview.Top := 0;
        Exit;
      end;
    kcEnter:
      begin
        if FState^.PermReview.ReadOnly then
        begin
          { 只读面板：Enter 等同关闭，什么都不写。 }
          FState^.PermReview.Open := False;
          FState^.PermReview.Rows := nil;
          FState^.PermReview.Payload := '';
          FState^.PermReview.Title := '';
          FState^.PermReview.Top := 0;
          FState^.PermReview.ReadOnly := False;
          Exit;
        end;
        AEffects[0].Kind := efPermissionsAccept;
        AEffects[0].Payload := FState^.PermReview.Payload;
        FState^.PermReview.Open := False;
        FState^.PermReview.Rows := nil;
        FState^.PermReview.Payload := '';
        FState^.PermReview.Title := '';
        Result := 1;
      end;
    kcChar:
      if ((AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y')))
        and (not FState^.PermReview.ReadOnly) then
      begin
        AEffects[0].Kind := efPermissionsAccept;
        AEffects[0].Payload := FState^.PermReview.Payload;
        FState^.PermReview.Open := False;
        FState^.PermReview.Rows := nil;
        FState^.PermReview.Payload := '';
        FState^.PermReview.Title := '';
        Result := 1;
      end;
    kcEsc:
      begin
        FState^.PermReview.Open := False;
        FState^.PermReview.Rows := nil;
        FState^.PermReview.Payload := '';
        FState^.PermReview.Title := '';
      end;
  end;
end;

function TKeyRouteCtl.KeyThemePicker(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LN: Integer;
begin
  AHandled := FState^.Theme.PickerOpen;
  Result := 0;
  if not AHandled then
    Exit;
  LN := TuiThemeCount;
  if LN <= 0 then
    Exit;
  case AEv.Code of
    kcUp:
      FState^.Theme.PickerSel :=
        (FState^.Theme.PickerSel + LN - 1) mod LN;
    kcDown:
      FState^.Theme.PickerSel :=
        (FState^.Theme.PickerSel + 1) mod LN;
    kcHome:
      FState^.Theme.PickerSel := 0;
    kcEnd:
      FState^.Theme.PickerSel := LN - 1;
    kcEnter:
      begin
        AEffects[0].Kind := efThemeCommit;
        AEffects[0].Payload :=
          TuiThemeName(TuiThemeAt(FState^.Theme.PickerSel));
        FState^.Theme.PickerOpen := False;
        Exit(1);
      end;
    kcEsc:
      begin
        AEffects[0].Kind := efThemePreview;
        AEffects[0].Payload := FState^.Theme.Original;
        FState^.Theme.PickerOpen := False;
        Exit(1);
      end;
  else
    Exit(0);
  end;
  AEffects[0].Kind := efThemePreview;
  AEffects[0].Payload := TuiThemeName(TuiThemeAt(FState^.Theme.PickerSel));
  Result := 1;
end;

{ S45d 抽屉键路三段（重命名子模态 → 迁移子模态 → 抽屉主域）已下沉
  `code888.tui.session.pickerctl`（TPickerCtl.KeyOp），决策仍单源
  session.input 的三个纯 op。AHandled=False = 域外，照常落后续键路；
  返回值 = effect 条数（loop 按 N 逐条发，纯状态分支回 0）。 }
function TKeyRouteCtl.KeyPicker(const AHome: string; const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  Result := FPicker.KeyOp(AHome, AEv, AEffects, AHandled);
end;

{ S45c 左树键路整块已下沉 `code888.tui.session.tree`（搜索域 + 导航/折叠
  域，决策仍单源 session.input 的纯 op）。AHandled=False = 域外，照常
  落后续键路；返回值 = effect 条数（loop 按 N 逐条发）。 }
function TKeyRouteCtl.KeySessionTree(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  Result := FSessionTree.KeyOp(FCompletion.IsOpen, AEv, AEffects, AHandled);
end;

{ S38：slash 菜单键路——决策单源见 session.input（SessionSlashKeyOp
  纯决策）；↑↓ 导航 / Enter 空 filter 执行选中（↑↓ 不抢滚动；
  有 filter 的 Enter 走 dispatch 整行语义；补全与菜单互斥故放前面）；
  D36：slash 菜单为可消解模态，Esc 关闭（此前直落吞键）。 }
function TKeyRouteCtl.KeySlashMenu(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := True;
  Result := 0;
  case SessionSlashKeyOp(FState^.Mode = tmSlashMenu, AEv,
    FState^.Slash.Filter,
    SessionSlashSelected(FState^.Slash.Filter, FState^.Slash.Sel)) of
    skoPass:
      begin
        AHandled := False;   { 非 slash 态 → 落后续共享键路 }
        Exit(0);
      end;
    skoPrev:
      begin
        Exit(FDispatch(TuiMsgSlashPrev(
          SessionSlashCount(FState^.Slash.Filter)), AEffects));
      end;
    skoNext:
      begin
        Exit(FDispatch(TuiMsgSlashNext(
          SessionSlashCount(FState^.Slash.Filter)), AEffects));
      end;
    skoClose:
      begin
        { Esc 关菜单单源见 session.input（SlashMenuClose 纯面）。 }
        SessionInputSlashMenuClose(FState^);
        Exit(0);
      end;
    skoRun:
      begin
        Exit(FDispatch(TuiMsgSlashCommand(
          SessionSlashSelected(FState^.Slash.Filter, FState^.Slash.Sel)),
          AEffects));
      end;
    skoEnterNoop:
      begin
        AHandled := False; { 非空 filter 或无选中 Enter → 交后续键路 }
        Exit(0);
      end;
    skoFallthrough:
      begin
        AHandled := False; { 其余键交补全/编辑器键路 }
        Exit(0);
      end;
  end;
end;

{ S45g 补全面板键路整块已下沉 `code888.tui.session.completion`
  （TCompletionCtl.KeyOp，决策仍单源 session.input 的 SessionCompleteKeyOp）。
  AHandled=False = 域外，照常落后续键路；返回值 = effect 条数。 }
function TKeyRouteCtl.KeyCompletion(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  Result := FCompletion.KeyOp(AEv, AHandled);
end;

{ B4 todo 子视图键路——决策单源见 session.input（SessionTodoKeyOp
  纯决策；S33 补全面板先例：特定面板上下文优先消费方向键）。
  svTodo + 空 composer + 无修饰键：↑↓ 移动选中，Home/End 选首尾；
  其余一律穿透（保打字/编辑器/全局滚动零回归）。纯状态，零 effect。 }
function TKeyRouteCtl.KeyTodoSubview(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := True;
  Result := 0;
  case SessionTodoKeyOp(FState^.Subview = svTodo,
    FState^.Composer.Input.Text = '', AEv.Modifiers = [], AEv) of
    tdoPass:
      begin
        AHandled := False;   { 非独占域 → 落后续共享键路 }
        Exit(0);
      end;
    tdoUp:
      begin
        SessionTodoSelMove(PTodoSel^, -1, System.Length(FState^.Todo));
        Exit(0);
      end;
    tdoDown:
      begin
        SessionTodoSelMove(PTodoSel^, 1, System.Length(FState^.Todo));
        Exit(0);
      end;
    tdoHome:
      begin
        SessionTodoSelSet(PTodoSel^, 0, System.Length(FState^.Todo));
        Exit(0);
      end;
    tdoEnd:
      begin
        SessionTodoSelSet(PTodoSel^, MaxInt, System.Length(FState^.Todo));
        Exit(0);
      end;
  end;
end;

{ S39/D3/S38/刀58：编辑器前导航决策单源见 session.input
  （SessionPreEditKeyOp 纯决策）；本方法仅持锁执行（根导航/首末跳转/
  滚动/直粘）。顺序与旧内联分支一致：Alt 优先于空滚动，Ctrl 组合已在
  上方 confirm/复核/模态各段穿透之后。 }
function TKeyRouteCtl.KeyPreEdit(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := True;
  Result := 0;
  case SessionPreEditKeyOp(AEv, FState^.Composer.Input.Text = '',
    FEditor.HasSelection, TuiTurnActive(FState^.Status.State)) of
    peoPass:
      begin
        AHandled := False;   { 无前导航判据 → 落编辑器/全局键路 }
        Exit(0);
      end;
    peoNavPrev:
      Exit(FNodeModal.NavigateRoot(-1, AEffects));
    peoNavNext:
      Exit(FNodeModal.NavigateRoot(1, AEffects));
    peoOpenRoot:
      begin
        { R-B65：键盘单键深入当前根（视口首行所在根）。开成与否都算本键
          已消费——Alt+Enter 不是「开不了就退回换行」的软键（换行是裸
          Enter 的语义，二者不能混）。 }
        FNodeModal.ModalOpenRootAtRow0;
        Exit(0);
      end;
    peoJumpFirst:
      Exit(FJumpToRootPos(0, AEffects));
    peoJumpLast:
      Exit(FJumpToRootPos(PTree^.RootCount - 1, AEffects));
    peoScrollUp:
      Exit(FDispatch(TuiMsgScrollBy(-1), AEffects));
    peoScrollDown:
      Exit(FDispatch(TuiMsgScrollBy(1), AEffects));
    peoScrollTop:
      Exit(FDispatch(TuiMsgSimple(taScrollTop), AEffects));
    peoScrollBottom:
      Exit(FDispatch(TuiMsgSimple(taScrollBottom), AEffects));
    peoPasteSystem:
      begin
        FPaste.PasteSystemClipboard;
        Exit(0);
      end;
    peoCopySelection:
      begin
        FPaste.CopySelectionToClipboard;
        Exit(0);
      end;
    peoCutSelection:
      begin
        FPaste.CutSelectionToClipboard;
        Exit(0);
      end;
    peoInterrupt:
      { t13q：Ctrl+C 阶梯第二级（无选区 + turn 在飞 ⇒ 中断）。与 Esc→etTask
        走同一个 taCancel 动作 ⇒ 同一条 efCancelRun 出口，不新开旁路。 }
      Exit(FDispatch(TuiMsgSimple(taCancel), AEffects));
  end;
end;

{ S19：composer 编辑键先交 core IInputEditor（字符/退格/移动/undo/redo/
  选区/Shift+Enter 换行）；仅无修饰 Enter 返回 False → 交给 dispatch 发送。
  S38+3: Home/End 亦在此让位（行首/行尾）；Ctrl 组合已在上方拦截 }
{ t13n：选区段——Esc 且有活动选区 ⇒ 只清选区，**不再往下走**。

  锚 opencode `util/selection.ts:65-70`：选区激活时 Esc 走 `clearSelection()` +
  `preventDefault()` + `stopPropagation()`——**Esc 被选区吞掉**，不落到应用层的
  取消/清输入。opencode 更进一步：任何非选区键都清选区（同文件 :77），本仓只取
  Esc 这一条（「其余键清选区」会与 composer 抢键，是另一件事）。

  段位放在**所有模态段之下、编辑器段之上**：残留选区不该把人困在对话框里（模态段
  仍优先），但选区是最近、最局部、后果最小的对象，应抢在「取消运行」与「清
  composer」之前。代价是 turn 在飞时 Esc 变两按（先清选区、再取消），第一按有
  可见反馈，不是暗改。

  **不动 `code888.tui.escape` 的路由**：选区是 pointerctl 自持的瞬态态、明确不进
  reducer（见 pointerctl 字段注），reducer 拿不到 `SelectionActive`。本段在键路里
  就截住，Esc 于是根本不会变成 `taEscape`。零 effect——清选区无副作用出口。

  t13v：判据从「有活动 scrollback 选区」升成两格阶梯（`SessionSelEscOp` 纯决策）。
  改前只认 scrollback 一个，composer 自己的选区完全没人管——于是 composer 里
  选着一段字按 Esc，直接掉进 t13o 的 `etComposer` 把**整条草稿**清掉。锚
  grok-build `prompt_widget/mod.rs:1755-1762`（裸 Esc → `textarea.clear_selection()`），
  那是三家里唯一把「清选区」写成独立 Esc 分支的；codex 的 composer 压根没有选区
  对象（`textarea.rs:127-145`），opencode 走全局 intercept + stopPropagation。
  清完选区不重绘那条我们不用抄：`TuiAppLoop.HandleEvent`（`loop.pas:303-305`）
  对任何非鼠标移动输入都先 `RequestRedraw` 再分发，一条更宽的不变量就兜住了。 }
function TKeyRouteCtl.KeySelection(const AEv: TKeyEvent;
  out AHandled: Boolean): Integer;
begin
  Result := 0;
  case SessionSelEscOp(AEv, (PSel <> nil) and PSel^.Active,
    FEditor.HasSelection) of
    sseClearEditor:
      begin
        { 清选区不动文本 ⇒ 镜像无需回同步（t13o 那种「镜像单向失同步」的坑
          在这里不存在：写编辑器的是选中区，不是文本）。 }
        FEditor.ClearSelection;
        AHandled := True;
      end;
    sseClearScrollback:
      begin
        SessionViewSelClear(PSel^);
        AHandled := True;
      end;
    ssePass:
      AHandled := False;
  end;
end;

{ 设置展示开关（U4 HelpRows 装配）：Ctrl+, 翻转展示态；开时裸 Esc 关；
  其余键正交穿透（搜索态/编辑器/滚动零影响）。键位 Ctrl+, 全仓无
  Ord(',')+kmCtrl 占用；模态开时上游 KeyNodeModal 吞键（与 Ctrl+G 同路，
  先关模态再按）。 }
function TKeyRouteCtl.KeySettings(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  Result := 0;
  AHandled := False;
  if (AEv.Code = kcChar) and (AEv.Modifiers = [kmCtrl]) and
    (AEv.Ch = Ord(',')) then
  begin
    FNodeModal.SettingsToggle;
    AHandled := True;
    Exit(0);
  end;
  if not FNodeModal.SettingsIsOpen then
    Exit(0);
  if (AEv.Code = kcEsc) and (AEv.Modifiers = []) then
  begin
    FNodeModal.SettingsClose;
    AHandled := True;
    Exit(0);
  end;
end;

{ U1 全局搜索闭环（F-series Wave 3a：Ctrl+G 开搜+即时取数；搜索态下可打印
  字符/退格只做防抖 NoteKey 后放行（编辑器插入字符），下键/tick 经 PollFetch
  到时重跑；gsDone/gsLoading 接管 ↑/↓/Enter/Esc。
  取数消息源为树节点 SearchText（快照正文派生，节点序即命中下标，可直跳）；
  FState 无消息数组故传树派生，树空则传 nil；工作区键经 SetWorkspaceKey 由
  会话 SetWorkRoot 注入（编码键，空即回退全量扫，索引只读复用真源不动）。 }
function TKeyRouteCtl.KeyGlobalSearch(const AHome: string;
  const AEv: TKeyEvent; out AEffects: array of TTuiEffect;
  out AHandled: Boolean): Integer;
var
  LMsgs: array of string;
  LI: Integer;
  LPhase: TGlobalSearchPhase;
  LNowMs: Int64;

  procedure BuildTreeMsgs;
  var
    K: Integer;
  begin
    LMsgs := nil;
    if (PTree <> nil) and (System.Length(PTree^.Nodes) > 0) then
    begin
      System.SetLength(LMsgs, System.Length(PTree^.Nodes));
      for K := 0 to System.Length(PTree^.Nodes) - 1 do
        LMsgs[K] := PTree^.Nodes[K].SearchText;
    end;
  end;

begin
  Result := 0;
  AHandled := False;
  if (AEv.Code = kcChar) and (AEv.Modifiers = [kmCtrl]) and
    ((AEv.Ch = Ord('g')) or (AEv.Ch = Ord('G'))) then
  begin
    FNodeModal.GlobalSearchOpen(FState^.Composer.Input.Text);
    BuildTreeMsgs;
    FNodeModal.GlobalSearchRunQuery(AHome, FWorkspaceKey, LMsgs);
    AHandled := True;
    Exit(0);
  end;
  LPhase := FNodeModal.GlobalSearchState.Phase;
  if LPhase = gsEmpty then
    Exit(0);
  if (AEv.Code = kcEsc) and (AEv.Modifiers = []) then
  begin
    FNodeModal.GlobalSearchClose;
    AHandled := True;
    Exit(0);
  end;
  if (LPhase <> gsDone) and (LPhase <> gsLoading) then
    Exit(0);
  { F-series Wave 3a: 到时重跑（任一键到达先看防抖到期：到期即按当前 composer
    文本重跑一次；未到期不取数，零行为变化）。 }
  LNowMs := Trunc(FNowSec() * 1000);
  if FNodeModal.GlobalSearchShouldFetch(LNowMs) then
  begin
    BuildTreeMsgs;
    FNodeModal.GlobalSearchPollFetch(FState^.Composer.Input.Text, AHome,
      FWorkspaceKey, LMsgs, LNowMs);
    LPhase := FNodeModal.GlobalSearchState.Phase;
    if LPhase = gsEmpty then
      Exit(0);
    if (LPhase <> gsDone) and (LPhase <> gsLoading) then
      Exit(0);
  end;
  if (AEv.Code = kcUp) and (AEv.Modifiers = []) then
  begin
    FNodeModal.GlobalSearchMove(-1);
    AHandled := True;
    Exit(0);
  end;
  if (AEv.Code = kcDown) and (AEv.Modifiers = []) then
  begin
    FNodeModal.GlobalSearchMove(1);
    AHandled := True;
    Exit(0);
  end;
  if (AEv.Code = kcEnter) and (AEv.Modifiers = []) then
  begin
    FNodeModal.GlobalSearchJumpToSel(AEffects);
    AHandled := True;
    Exit(0);
  end;
  { F-series Wave 3a: 实时重跑入队（可打印字符/退格只标记 pending 后放行，
    由编辑器插入字符，防抖到期后重跑；此处零 effect、不吞键）。 }
  if ((AEv.Code = kcChar) and ((AEv.Modifiers = []) or (AEv.Modifiers = [kmShift])) and
    (AEv.Ch >= 32)) or
    ((AEv.Code = kcBackspace) and (AEv.Modifiers = [])) then
  begin
    FNodeModal.GlobalSearchNoteKey(LNowMs);
    AHandled := False;
    Exit(0);
  end;
end;

{ t13w：arm 段——Esc 双击确认 + Ctrl+S stash 开关。

  锚 grok-build `app_view.rs:435-440` ArmPending + `PendingAction:463-471`
  + `prompt.rs:784-791`（idle 非空才 arm）+ `2332-2350`（同键未过期发射、
  他键清、tick 过期清）+ `prompt_stash.rs:10-25` StashCause 单槽。
  拒绝 codex「Esc 永不清」（`chat_composer.rs:3439-3501`）——本仓 Esc 是逐层
  后退键，清 composer 档保留；拒绝 opencode 落盘 50 条（`stash.tsx:15`）——
  本仓内存单槽。

  本段只在「落回阶梯命中 etComposer」时接 Esc（空闲 + 草稿非空；判据与
  reducer `app.pas:1116-1119` 同源同形：SlashMode=模态已在上游段处理，到此
  ModalOpen 恒假，故只看 TaskActive + Text）。turn 在飞 ⇒ Pass（Esc 去取消，
  兼顺手解掉陈旧 arm，与 grok `stale_idle_arm_while_busy` 同形）；文本空 ⇒
  Pass（无数据可丢，单按直通，兼解陈旧 arm）。

  发射不走 dispatch：stash 进槽 + `ReplaceContent('',0)`（单步 undo，可
  Ctrl+Z 复活）+ `SyncComposer`（镜像清零，reducer 侧判据同步变假）+ 解标记，
  全程零 effect——reducer 的 etComposer 分支碰不到（镜像已空），`efComposerClear`
  不出，`t13o` 的 effect 落地面不受影响。

  时钟单源：`FNowSec()` 与 `ArmedAt` 同源（会话 `FClock.NowSec`）。
  门测经 `SetNowSeconds` 注入，真机由 loop 每拍 `ElapsedMs/1000` 泵入，
  直驱缺省 0 与 `ArmedAt` 同零——同源零点判据自洽，无需分域。 }
function TKeyRouteCtl.KeyEscArm(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LNow: Double;
  LTarget: Boolean;
  LText: string;
begin
  Result := 0;
  if PEscArm = nil then
  begin
    AHandled := False;
    Exit;
  end;
  LNow := FNowSec();
  { 非 Esc/Ctrl+S 键 ⇒ 解标记后放行（grok 他键清同形；过期不清自有判据兜）。 }
  if (AEv.Code <> kcEsc) and not ((AEv.Code = kcChar) and
    (AEv.Modifiers = [kmCtrl]) and ((AEv.Ch = Ord('s')) or
    (AEv.Ch = Ord('S')))) then
  begin
    SessionEscArmDisarm(PEscArm^);
    AHandled := False;
    Exit;
  end;
  { Ctrl+S stash 开关（bare Ctrl+S；Shift+Ctrl+S 之类不截）。有字⇒进槽清空，
    无字有槽⇒召回清槽，其余吞键（防编辑器插控制字符——core HandleKey 对
    未识别 Ctrl+字母走 InsertChar）。 }
  if (AEv.Code = kcChar) and (AEv.Modifiers = [kmCtrl]) and
    ((AEv.Ch = Ord('s')) or (AEv.Ch = Ord('S'))) then
  begin
    AHandled := True;
    case SessionStashOp(FEditor.Content <> '', PEscArm^.HasStash) of
      stoStash:
        begin
          SessionEscArmPutStash(PEscArm^, FEditor.Content);
          SessionEscArmDisarm(PEscArm^);
          FEditor.ReplaceContent('', 0);
          FPaste.SyncComposer;
        end;
      stoPop:
        begin
          if SessionEscArmTakeStash(PEscArm^, LText) then
          begin
            FEditor.ReplaceContent(LText, System.Length(LText));
            FPaste.SyncComposer;
          end;
        end;
      stoNoop: ;
    end;
    Exit;
  end;
  { Esc：先算落回目标（与 reducer 同源；模态已在上游消费，到此只看两档）。 }
  if TuiTurnActive(FState^.Status.State) then
  begin
    SessionEscArmDisarm(PEscArm^);
    AHandled := False;
    Exit;
  end;
  LTarget := FState^.Composer.Input.Text <> '';
  case SessionEscArmEscOp(LTarget, PEscArm^, LNow) of
    eaoPass:
      begin
        SessionEscArmDisarm(PEscArm^);
        AHandled := False;
      end;
    eaoArm:
      begin
        PEscArm^.Armed := True;
        PEscArm^.ArmedAt := LNow;
        AHandled := True;
      end;
    eaoFire:
      begin
        { 发射：进槽（空串不进——LTarget 已保证非空）+ 清空（单步 undo）+
          回同步 + 解标记。全程会话侧完结，不派 taEscape。 }
        if FEditor.Content <> '' then
          SessionEscArmPutStash(PEscArm^, FEditor.Content);
        SessionEscArmDisarm(PEscArm^);
        FEditor.ReplaceContent('', 0);
        FPaste.SyncComposer;
        AHandled := True;
      end;
  end;
end;

function TKeyRouteCtl.KeyEditorGlobal(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
var
  LAction: TTuiAction;
  LArg: Int64;
  LArgStr: string;
  LSelName: string;
begin
  AHandled := True;
  Result := 0;
  if FEditor.HandleKey(AEv) then
  begin
    FPaste.SyncComposer;
    Exit(FCompletion.Refresh(AEffects));
  end;
  { S20：slash 模式 Tab = 补全选中命令名（全局 Tab 是切换子视图）；
    待执行名单源见 session.input（SlashTabName 纯面：空=不执行）。 }
  if (AEv.Code = kcTab) and FState^.Composer.SlashMode then
  begin
    if SessionInputSlashTabName(FState^.Slash.Filter, FState^.Slash.Sel,
      LSelName) then
      Exit(FDispatch(TuiMsgSlashTab(LSelName), AEffects));
    Exit(0);
  end;
  { t17b 经 view 转接面映射（不直命名 TTuiInputMap 类型，不直调 input 叶单元）。 }
  if not SessionViewMapKey(AEv, PViewport^.H, PKeybinds^, LAction, LArg,
    LArgStr) then
    Exit(0);
  Exit(FDispatch(TuiMsgFromLegacy(LAction, LArg, LArgStr), AEffects));
end;

end.
