{**
 * tui.escape — Esc 三段路由（Wave 4 刀 13，D36）。
 *
 * 写死顺序：可消解模态 > 运行中任务 > composer > 无操作。
 * 阻塞式确认门（confirm worker 等待中）不属可消解模态——其 Esc=拒绝
 * 语义（B3a）在确认分支内先行消费，本路由永不见该态（文档化例外）。
 * 纯决策 + 薄装配，渲染/副作用归调用方（app dispatch）。
 *
 * 对照 codex bottom_pane（借 modal-优先逐层关闭义；拒其 Esc 直杀进程——
 * 本仓无操作 fail-open 留屏）。
 *}

{$mode objfpc}{$H+}

unit code888.tui.escape;

interface

type
  { Esc 目标（写死优先级，枚举序即优先级） }
  TEscapeTarget = (
    etNone,      { 无操作 }
    etComposer,  { 清 composer（slash 退出 + 输入清空 + 回 composer 子视图） }
    etTask,      { 取消运行中任务（efCancelRun） }
    etModal      { 关闭顶层可消解模态（dialog/recent/completion/slash） }
  );

  TEscapeState = record
    ModalOpen: Boolean;     { 可消解模态任一开（confirm 门除外） }
    TaskActive: Boolean;    { turn 在途（TuiTurnActive） }
    ComposerDirty: Boolean; { 输入非空 / slash 模式 / 子视图不在 composer }
  end;

{ D36 路由：modal > task > composer > none（confirm 门例外见单元头） }
function ResolveEscapeTarget(const S: TEscapeState): TEscapeTarget;
function EscapeTargetToStr(ATarget: TEscapeTarget): string;

implementation

function ResolveEscapeTarget(const S: TEscapeState): TEscapeTarget;
begin
  if S.ModalOpen then
    Exit(etModal);
  if S.TaskActive then
    Exit(etTask);
  if S.ComposerDirty then
    Exit(etComposer);
  Result := etNone;
end;

function EscapeTargetToStr(ATarget: TEscapeTarget): string;
begin
  case ATarget of
    etModal: Result := 'modal';
    etTask: Result := 'task';
    etComposer: Result := 'composer';
  else
    Result := 'none';
  end;
end;

end.
