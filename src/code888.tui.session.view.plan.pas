{ K4 TUI plan 审批视图（T4 薄转发；真源见 view.approval）。
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)' — 新代码直用
  code888.tui.session.view.approval（TApprovalKind=apPlan）；本单元仅兼容转发，
  下一轮（0.2.0）移除。渲染仍走 view.confirm。 }
unit code888.tui.session.view.plan deprecated 'use view.approval (REMOVAL_IN 0.2.0)';

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.tui.session.view.approval;

type
  TPlanViewModel = record
    Title: string;
    Body: string;
    Allowed: Boolean;
    NeedConfirm: Boolean;
    LegiblePainted: Boolean;
  end;

function MakePlanViewModel(const ATitle, ABody: string;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TPlanViewModel;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PlanViewTitle(const AModel: TPlanViewModel): string;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PlanViewBody(const AModel: TPlanViewModel): string;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PlanViewLegible(const AModel: TPlanViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PlanViewCanAccept(const AModel: TPlanViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';

implementation

function ToApproval(const AModel: TPlanViewModel): TApprovalViewModel;
begin
  Result := MakeApprovalViewModel(apPlan, AModel.Title, AModel.Body,
    0, -1, AModel.Allowed, AModel.NeedConfirm, AModel.LegiblePainted);
end;

function MakePlanViewModel(const ATitle, ABody: string;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TPlanViewModel;
begin
  Result.Title := ATitle;
  Result.Body := ABody;
  Result.Allowed := AAllowed;
  Result.NeedConfirm := ANeedConfirm;
  Result.LegiblePainted := ALegiblePainted;
end;

function PlanViewTitle(const AModel: TPlanViewModel): string;
begin
  Result := ApprovalTitle(ToApproval(AModel));
end;

function PlanViewBody(const AModel: TPlanViewModel): string;
begin
  Result := ApprovalBody(ToApproval(AModel));
end;

function PlanViewLegible(const AModel: TPlanViewModel): Boolean;
begin
  Result := ApprovalLegible(ToApproval(AModel));
end;

function PlanViewCanAccept(const AModel: TPlanViewModel): Boolean;
begin
  Result := ApprovalCanAccept(ToApproval(AModel));
end;

end.
