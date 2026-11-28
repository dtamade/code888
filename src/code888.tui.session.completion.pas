{ S45g —— 自动补全控制器（组合面）：S33 补全面板的状态与写回编排。
  归属：从 `code888.tui.session` 搬出的补全**状态与写回**面——候选重建、
  目录基待取时发 `efNeedDirList`、目录条目注入、最近会话注入、选中项写回
  编辑器（覆盖尾部 token + 单 undo + 尾 caret）、只读出口与弹层绘制。

  持有什么：一件**补全弹层态**（FBox：开合 / 选中 / 条目 / 目录基 / 目录
    待取与已发两标志）。它是输入驱动的瞬态——不进 reducer，随编辑文本自愈。
  不持有什么：reducer 状态（只读借用 `FState`，仅取 composer 的 slash 态）；
    编辑器（`IInputEditor` 类实例借用，本单元只读其内容或整文替换，不拥有）；
    主题（构造期传值）；编辑器→composer 回同步（跨关注点口，主类窄口注入）。

  纯度：候选重建 / token 切分 / 选中应用 / 会话条目映射 / 弹层渲染的决策
    单源在 `code888.tui.complete`（BoxRebuild / Token / Apply /
    SessionEntries / Close / CompletionRender）——本单元只执行、只编排。
}
unit code888.tui.session.completion;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor,
  code888.session.core,
  code888.tui.app,
  code888.tui.complete,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.filepane,
  code888.tui.session.composer,
  code888.tui.session.input,
  code888.tui.session.view.panel;

type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  PTuiState = ^TTuiState;
  TSessionCompletionBox = code888.tui.complete.TSessionCompletionBox;
  TSessionCompletionArray = code888.tui.complete.TCompletionEntryArray;
  TSessionCompleteDirArray = code888.tui.complete.TDirEntryArray;
  TSessionTheme = code888.tui.theme.TTuiTheme;
  { 编辑器→composer 回同步（输入域；补全写回后 caret/文本要回到 composer 面） }
  TSyncComposerFn = procedure of object;

  TCompletionCtl = class
  public
    constructor Create(AState: PTuiState; AEditor: IInputEditor;
      const ATheme: TSessionTheme; ASyncComposer: TSyncComposerFn);
    { P2-165 热切换：候选面板渲染配色换装。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 候选重建（编辑器文本 + slash 态打包） }
    procedure Compute;
    { 重建 + 目录基待取且未发时发 efNeedDirList（返回 effect 条数） }
    function Refresh(out AEffects: array of TTuiEffect): Integer;
    { 选中项写回 editor（覆盖尾部 token；目录基保留） }
    procedure ApplySelected;
    { 目录条目注入（桥 ListDir 回调）/ 最近会话注入（桥 ListRecent 同源） }
    procedure SetDirs(const ABase: string;
      const ADirs: TSessionCompleteDirArray);
    procedure SetSessions(const ASessions: TSessionMetaArray);
    { FM-D：文件 glob 注入（世代栅栏 + 两态机语义；与 ckPath 同族）。
      旧包（AGeneration < FileGeneration）丢弃：FileNames/DirPending
      不动，候选不重算，返回 False；否则落账 FileNames + 世代推进 +
      pending 清零 + 候选重算，返回 True。同步调用方传 AGeneration =
      当前世代即可透传（语义 = 最新包）。 }
    function SetFileNames(const ANames: array of string;
      AGeneration: Int64): Boolean;
    { FM-D 世代读数（会话侧文件窗同源注入的单调推进基）。 }
    function Generation: Int64;
    { @文件两态机的只读出口（键路与门测消费；与 IsOpen/Candidates 同族）。
      True = 后台 glob 仍在途且未投递过 ⇒ 弹层保持关闭、不做过滤。 }
    function FileNeedsFetch: Boolean;
    { 只读出口（键路与门测消费） }
    function IsOpen: Boolean;
    function Candidates: TSessionCompletionArray;
    { 补全面板键路（决策单源见 session.input 的 SessionCompleteKeyOp；
      开时 ↑↓/Tab/Esc 先落面板——须在 IInputEditor 之前拦截，core 的
      IInputEditor 会吃掉方向键做行内移动）。AHandled=False = 域外，
      照常落后续键路；返回值 = effect 条数。 }
    function KeyOp(AEv: TKeyEvent; out AHandled: Boolean): Integer;
    { 面板关闭（键路互斥点：slash 菜单 / 编辑器 / 提交各路收口） }
    procedure ClosePanel;
    { 弹层绘制（帧 overlay 段） }
    procedure RenderPanel(ABuf: TBuffer; const ALayout: TSessionLayout);
  private
    FState: PTuiState;
    FEditor: IInputEditor;
    FTheme: TSessionTheme;
    FSyncComposer: TSyncComposerFn;
    FBox: TSessionCompletionBox;
  end;

implementation

constructor TCompletionCtl.Create(AState: PTuiState; AEditor: IInputEditor;
  const ATheme: TSessionTheme; ASyncComposer: TSyncComposerFn);
begin
  inherited Create;
  FState := AState;
  FEditor := AEditor;
  FTheme := ATheme;
  FSyncComposer := ASyncComposer;
  TuiCompletionBoxInit(FBox);
end;

procedure TCompletionCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TCompletionCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TCompletionCtl.Compute;
begin
  { S33 候选重建单源见 complete 切面（BoxRebuild 整体下沉）；
    本方法仅持锁执行（编辑器文本 + slash 态打包）。 }
  TuiCompletionBoxRebuild(FBox, string(FEditor.Content),
    FState^.Composer.SlashMode);
end;

{ S33：RefreshCompletion + 目录基待拉取且未发时发 efNeedDirList }
function TCompletionCtl.Refresh(out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  Compute;
  if FBox.DirPending and (not FBox.DirSent) then
  begin
    FBox.DirSent := True;
    AEffects[0].Kind := efNeedDirList;
    AEffects[0].Payload := FBox.DirBase;
    Result := 1;
  end;
end;

{ S33：补全选中项写回 editor（覆盖尾部 token；目录基保留） }
procedure TCompletionCtl.ApplySelected;
var
  LText, LNew: string;
  LKind: TCompletionKind;
  LS, LL: Integer;
  LNewCaret: Integer;
begin
  if not FBox.Open or
    (FBox.Sel >= System.Length(FBox.Entries)) then
    Exit;
  LText := FEditor.Content;
  TuiCompletionToken(LText, System.Length(LText), LKind, LS, LL);
  if LL = 0 then
    Exit;
  TuiCompletionApply(LText, LS, LL, FBox.Entries[FBox.Sel], LNew, LNewCaret);
  { 整文替换单源见 session.composer（ReplaceAll 纯编排：单 undo + 尾 caret）。 }
  SessionComposerReplaceAll(FEditor, LNew);
  FSyncComposer;
  SessionCompleteClose(FBox);
end;

{ S33：目录条目注入（桥 ListDir 回调）→ 重建候选 }
procedure TCompletionCtl.SetDirs(const ABase: string;
  const ADirs: TSessionCompleteDirArray);
begin
  FBox.DirBase := ABase;
  FBox.DirPending := False;
  FBox.DirSent := False;
  FBox.Dirs := ADirs;
  Compute;
end;

{ S33：最近会话注入（桥 ListRecent 同源）→ 参与会话候选。
  映射单源见 complete 切面（TuiCompletionSessionEntries 纯构造）；
  本方法仅持锁执行（整体赋回 + 重算）。 }
procedure TCompletionCtl.SetSessions(const ASessions: TSessionMetaArray);
begin
  FBox.Sessions := TuiCompletionSessionEntries(ASessions);
  Compute;
end;

{ FM-D：文件 glob 注入实现（判据单源见 filepane.FileGlobGenerationFence）。
  nil editor/compute 保护：构造期 editor 为 nil（门测/装配过渡态）时
  Compute 读 FEditor.Content 会 AV——此时只做世代+FileNames 落账，
  跳过 Compute（调用方下一次 Refresh 自然重算；生产 editor 恒非 nil）。 }
function TCompletionCtl.SetFileNames(const ANames: array of string;
  AGeneration: Int64): Boolean;
var
  LI: Integer;
begin
  if FileGlobGenerationFence(AGeneration, FBox.FileGeneration) then
    Exit(False);
  FBox.FileGeneration := AGeneration;
  System.SetLength(FBox.FileNames, System.Length(ANames));
  for LI := 0 to System.Length(ANames) - 1 do
    FBox.FileNames[LI] := ANames[LI];
  FBox.DirPending := False;
  FBox.DirSent := False;
  { 审查批次1 medium（2026-11-28）：**必须同时收束 @文件两态机**。
    旧实现只复位 Dir* 标志，而 `TuiCompletionBoxFilePending=True` 一旦被置位
    （用户首次输入 `@x`）在进程内**再无复位路径**——`TuiCompletionBoxSetFiles`
    只被 `TuiCompletionFilePoll` 调用，而生产代码里 FileNeedsFetch/FilePoll/
    SetFileNames 零调用方（只有 tests）。结果：@文件补全弹层**永远空候选**、
    无任何提示（静默 fail-open），且 Generation 恒 0 使世代栅栏形同虚设。
    与 `TuiCompletionBoxSetFiles` 同语义：置 FileSent、清 FilePending。 }
  FBox.FilePending := False;
  FBox.FileSent := True;
  if FEditor <> nil then
    Compute;
  Result := True;
end;

function TCompletionCtl.FileNeedsFetch: Boolean;
begin
  Result := TuiCompletionBoxFileNeedsFetch(FBox);
end;

function TCompletionCtl.Generation: Int64;
begin
  Result := FBox.FileGeneration;
end;

function TCompletionCtl.IsOpen: Boolean;
begin
  Result := FBox.Open;
end;

function TCompletionCtl.Candidates: TSessionCompletionArray;
begin
  Result := FBox.Entries;
end;

procedure TCompletionCtl.RenderPanel(ABuf: TBuffer;
  const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（CompletionRender 纯编排；与旧内联逐字节一致）。 }
  SessionViewCompletionRender(ABuf, ALayout, FBox, FTheme);
end;

function TCompletionCtl.KeyOp(AEv: TKeyEvent;
  out AHandled: Boolean): Integer;
begin
  { S33：补全面板键路——决策单源见 session.input（SessionCompleteKeyOp
    纯决策）；开时 ↑↓/Tab/Esc 先落面板（普通模式；须在 FEditor
    之前拦截——core IInputEditor 会吃掉方向键做行内移动）。 }
  AHandled := False;
  Result := 0;
  case SessionCompleteKeyOp(FBox.Open, AEv) of
    cpoPass:
      ; { 面板关 → 落后续键路 }
    cpoPrev:
      begin
        SessionCompleteSelMove(FBox, -1);
        AHandled := True;
      end;
    cpoNext:
      begin
        SessionCompleteSelMove(FBox, 1);
        AHandled := True;
      end;
    cpoApply:
      begin
        ApplySelected;
        AHandled := True;
      end;
    cpoClose:
      begin
        SessionCompleteClose(FBox);
        AHandled := True;
      end;
    cpoFallthrough:
      ; { 其余键交 todo/编辑器键路 }
  end;
end;

procedure TCompletionCtl.ClosePanel;
begin
  SessionCompleteClose(FBox);
end;

end.
