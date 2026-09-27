{ 刀 8（S45j）—— view 装配面的**注入契约**单元（纯类型，零实现）。

  归属：从 `session.view` 切出的第 17 个单元。原先 27 个 `procedure of
    object` / `function ... of object` 类型与实现函数混在同一个单元里，
    读的人看不出「这一层到底要 session 递给它什么」。

  持有什么：view 层装配需要的全部方法指针契约（鼠标三件 / 消息六件 /
    帧六件 / 复制·派发·关闭·差分 / 跳转二件 / 复核二件 / 点击三件），
    外加共享词汇 `THoverTarget`。
  不持有什么：任何函数、任何常量、任何状态、任何会话类型。

  为什么单独成单元：这是 TUI 与 session 之间**唯一的接缝**。换 session 实现
    只动这一个单元；装配新面板只往这里加一条契约，不必翻 16 个渲染单元。
    `THoverTarget` 也归它：它是 view 与 state 双向都要写的词汇，挂在任何
    一侧都会成环。

  三仓对照：codex / opencode / grok-build 都没有把「注入契约」单独成文件，
    契约都散在各自的渲染面里——这是本仓比三家多走的一步，也是「方便装配」
    的落点。
}

unit code888.tui.session.view.seam;

interface

uses
  code888.tui.app,
  code888.tui.layout,
  code888.tui.port,
  code888.tui.scroll,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer;

type

  THoverTarget = (htNone, htMermaidButton, htLink, htMermaidNode);

  TSessionClickFoldedFn = function(const AId: string): Boolean of object;

  TSessionClickRootFn = function(ABlock: Integer): Integer of object;

  TSessionClickRootIdFn = function(ARoot: Integer): string of object;

  TSessionCloseScrollFn = procedure(ARoot: Integer) of object;

  TSessionCopyFn = procedure(const AText: string) of object;

  TSessionDiffCandsFn = procedure(ARoot: Integer) of object;

  TSessionDiffQueryFn = function(const ARoot, ARev: string;
    out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean of object;

  TSessionDispatchFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;

  TSessionFrameNavFn = procedure(const ALayout: TTuiLayout) of object;

  TSessionFrameOverlaysFn = procedure(ABuf: TBuffer;
    const ALayout: TTuiLayout) of object;

  TSessionFramePanelsFn = procedure(ABuf: TBuffer;
    const ALayout: TTuiLayout) of object;

  TSessionFrameScrollFn = procedure(ABuf: TBuffer;
    const ALayout: TTuiLayout; const ATrack: TRect;
    const ARegion: TuiScrollRegion) of object;

  TSessionFrameTreeFn = procedure(ABuf: TBuffer;
    const ALayout: TTuiLayout) of object;

  TSessionFrameViewportFn = procedure(ABuf: TBuffer;
    const ALayout: TTuiLayout) of object;

  TSessionJumpScrollFn = procedure(ALines: Integer) of object;

  TSessionTickJumpFn = procedure(ATickPos: Integer) of object;

  TSessionMouseDownFn = procedure(AX, AY: Integer; ANowMs: Int64) of object;

  TSessionMouseDragFn = procedure(AX, AY: Integer) of object;

  TSessionMouseUpFn = procedure(ANowMs: Int64) of object;

  TSessionMsgDispatchFn = function(const AMsg: TTuiMsg; ANowSec: Double;
    out AEffects: array of TTuiEffect): Integer of object;

  TSessionMsgEditorFn = procedure(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect; out AHandled: Boolean) of object;

  TSessionMsgEnterFn = procedure(const AMsg: TTuiMsg) of object;

  TSessionMsgModalFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;

  TSessionMsgSlashCmdFn = procedure(const AMsg: TTuiMsg) of object;

  TSessionMsgSlashTabFn = procedure(const AMsg: TTuiMsg) of object;

  TSessionReviewCloseFn = procedure of object;

  TSessionReviewRestoreFn = function(const APatch: string): string of object;

implementation

end.
