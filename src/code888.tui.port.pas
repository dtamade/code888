unit code888.tui.port;

{**
 * M13 S8 — TUI ↔ runtime 边界端口（依赖反转）。
 *
 * TUI 核心（session/loop）经本接口与 runtime 交互，不直连 runtime/
 * workspace 写路径：门测注入 Fake 实现；真接线只在装配点（cli main）。
 * 快照面为 session 门面只读镜像的零拷贝别名（单源，经 session 门面透传 core/
 * 不直连 migration/project）；符合 CONTRACT §6 不变量 2/3（TUI 不得直接访问
 * workspace/git/provider；Agent 写路径只经 runtime）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.fs.base,
  code888.session,
  code888.tui.foldpersist;

type
  { 快照面：session 门面只读镜像的零拷贝别名（单源；经 session 门面透传 core） }
  TSessionSnapshot = code888.session.TSessionSnapshot;
  TSessionMetaArray = code888.session.TSessionMetaArray;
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

implementation

end.
