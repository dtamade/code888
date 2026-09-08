unit code888.tui.port;

{**
 * M13 S8 — TUI ↔ runtime 边界端口（依赖反转）。
 *
 * TUI 核心（session/loop）经本接口与 runtime 交互，不直连 runtime/
 * workspace 写路径：门测注入 Fake 实现；真接线只在装配点（cli main）。
 * 快照面为 session.core 只读镜像的零拷贝别名（单源，不经 session 门面/
 * migration/project）；符合 CONTRACT §6 不变量 2/3（TUI 不得直接访问
 * workspace/git/provider；Agent 写路径只经 runtime）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.fs.base,
  code888.session.core,
  code888.tui.foldpersist;

type
  { 快照面：session.core 只读镜像的零拷贝别名（单源；不经 session 门面） }
  TSessionSnapshot = code888.session.core.TSessionSnapshot;
  TSessionMetaArray = code888.session.core.TSessionMetaArray;
  TuiFoldIdArray = code888.tui.foldpersist.TuiFoldIdArray;

  { 运行时桥快照轮询与流式通道抽象（原 TRuntimeBridge 具体方法提升至端口） }
  TStreamPhase = (spNone, spThinking, spText);
  TTuiWorkspaceInfo = record
    State: string;
    Active: string;
    Note: string;
  end;

  { 动作单源：input 纯键位映射与 app Dispatch 同向依赖本端口，
    打破 input→app 高层引用（零运行时成本，枚举序保持稳定） }
  TTuiAction = (
    taNone,
    taAppendUser,
    taAppendAgent,
    taAppendTool,
    taScrollTop,
    taScrollBottom,
    taScrollBy,
    taScrollToRow,
    taWrapWidth,
    taLayout,
    taTypeChar,
    taBackspace,
    taComposerMove,
    taEnter,
    taCancel,
    taEscape,
    taTogglePanels,
    taToggleFold,
    taSlashNext,
    taSlashPrev,
    taSlashTab,
    taSlashCommand,
    taSubviewNext,
    taToggleTreeFold,
    taModalOpen,
    taModalClose,
    taModalSelNext,
    taModalSelPrev,
    taModalAction,
    taRecentSelNext,
    taRecentSelPrev,
    taRecentClose,
    taRecentAction
  );

  IRuntimePort = interface
    { 提交用户输入（Enter）→ 发起一轮 agent 运行 }
    procedure RunRequest(const AText: string);
    { 取消当前运行（UI 取消，不删会话目录，CONTRACT §7） }
    procedure CancelRun;
    { /resume <id>：恢复既有会话 }
    procedure ResumeSession(const AId: string);
    { /new：新建会话 }
    procedure NewSession;
    { /continue：重发最后用户消息 }
    procedure ContinueRun;
    { S33b：/optimize——提示词优化（provider completion 一回合，异步）
      结果经 PollOptimizeResult 回注 }
    procedure OptimizePrompt(const AText: string);
    { 刷新状态条（budget/session/state） }
    procedure RequestStatus;
    { /quit：退出 TUI }
    procedure Quit;
    { 快照面轮询（IRuntimePort 扩展，原 TRuntimeBridge 能力经端口暴露） }
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    { B3a：confirm 问询轮询（worker 阻塞中 → 主循环开模态应答）。
      True = 有待决问询（ATool/AReason 为展示文本） }
    function PollConfirm(out ATool, AReason: string): Boolean;
    { B3a：confirm 应答（主循环模态键 → worker 唤醒；无待决 = no-op）。
      B69：拒绝可附理由经 AFeedback 回传（''=无理由） }
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    function ListRecent: TSessionMetaArray;
    function ListDir(const ABase: string): TDirEntryArray;
    function TakeFoldIds: TuiFoldIdArray;
    procedure SaveUiFoldState(const AIds: array of string);
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
    property SessionRoot: string read GetSessionRoot;
    property SessionHome: string read GetSessionHome;
    property QuitRequested: Boolean read GetQuitRequested;
  end;

  { 测试桩：记录全部调用，供断言 }
  TFakeRuntimePort = class(TInterfacedObject, IRuntimePort)
  public
    RunCalls: array of string;
    CancelCalls: Integer;
    ResumeCalls: array of string;
    OptimizeCalls: array of string;
    StatusCalls: Integer;
    QuitCalls: Integer;
    AnswerCalls: array of Boolean;
    AnswerFeedbacks: array of string;
    FakeConfirmPending: Boolean;
    FakeConfirmTool: string;
    FakeConfirmReason: string;
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    procedure Quit;
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    function PollConfirm(out ATool, AReason: string): Boolean;
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    function ListRecent: TSessionMetaArray;
    function ListDir(const ABase: string): TDirEntryArray;
    function TakeFoldIds: TuiFoldIdArray;
    procedure SaveUiFoldState(const AIds: array of string);
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
  end;

implementation

procedure TFakeRuntimePort.RunRequest(const AText: string);
begin
  System.SetLength(RunCalls, System.Length(RunCalls) + 1);
  RunCalls[System.Length(RunCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.CancelRun;
begin
  Inc(CancelCalls);
end;

procedure TFakeRuntimePort.ResumeSession(const AId: string);
begin
  System.SetLength(ResumeCalls, System.Length(ResumeCalls) + 1);
  ResumeCalls[System.Length(ResumeCalls) - 1] := AId;
end;

procedure TFakeRuntimePort.RequestStatus;
begin
  Inc(StatusCalls);
end;

procedure TFakeRuntimePort.OptimizePrompt(const AText: string);
begin
  System.SetLength(OptimizeCalls, System.Length(OptimizeCalls) + 1);
  OptimizeCalls[System.Length(OptimizeCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.Quit;
begin
  Inc(QuitCalls);
end;

procedure TFakeRuntimePort.NewSession;
begin
end;

procedure TFakeRuntimePort.ContinueRun;
begin
end;

function TFakeRuntimePort.PollSnapshot(out Snap: TSessionSnapshot): Boolean;
begin
  Snap := Default(TSessionSnapshot);
  Result := False;
end;

function TFakeRuntimePort.PollStreamTail(out AThink, AText: string): TStreamPhase;
begin
  AThink := '';
  AText := '';
  Result := spNone;
end;

function TFakeRuntimePort.PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
begin
  AText := '';
  AOk := False;
  Result := False;
end;

function TFakeRuntimePort.PollConfirm(out ATool, AReason: string): Boolean;
begin
  ATool := FakeConfirmTool;
  AReason := FakeConfirmReason;
  Result := FakeConfirmPending;
end;

procedure TFakeRuntimePort.AnswerConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  System.SetLength(AnswerCalls, System.Length(AnswerCalls) + 1);
  AnswerCalls[System.Length(AnswerCalls) - 1] := AApproved;
  System.SetLength(AnswerFeedbacks, System.Length(AnswerFeedbacks) + 1);
  AnswerFeedbacks[System.Length(AnswerFeedbacks) - 1] := AFeedback;
  FakeConfirmPending := False;
end;

function TFakeRuntimePort.ListRecent: TSessionMetaArray;
begin
  Result := nil;
end;

function TFakeRuntimePort.ListDir(const ABase: string): TDirEntryArray;
begin
  Result := nil;
end;

function TFakeRuntimePort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

procedure TFakeRuntimePort.SaveUiFoldState(const AIds: array of string);
begin
end;

function TFakeRuntimePort.WorkspaceInfo: TTuiWorkspaceInfo;
begin
  Result := Default(TTuiWorkspaceInfo);
end;

function TFakeRuntimePort.GetSessionRoot: string;
begin
  Result := '';
end;

function TFakeRuntimePort.GetSessionHome: string;
begin
  Result := '';
end;

function TFakeRuntimePort.GetQuitRequested: Boolean;
begin
  Result := False;
end;

end.
