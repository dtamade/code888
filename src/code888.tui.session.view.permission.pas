{ K4 TUI permission 审批视图（T4 薄转发；真源见 view.approval）。
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)' — 新代码直用
  code888.tui.session.view.approval（TApprovalKind=apPermission）；本单元仅兼容转发，
  下一轮（0.2.0）移除。渲染仍走 view.confirm。 }
unit code888.tui.session.view.permission deprecated 'use view.approval (REMOVAL_IN 0.2.0)';

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.tui.session.view.approval;

type
  TPermViewModel = record
    Tool: string;
    Reason: string;
    Allowed: Boolean;
    NeedConfirm: Boolean;
    LegiblePainted: Boolean;
  end;

function MakePermViewModel(const ATool, AReason: string;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TPermViewModel;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PermViewTitle(const AModel: TPermViewModel): string;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PermViewBody(const AModel: TPermViewModel): string;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PermViewLegible(const AModel: TPermViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function PermViewCanAccept(const AModel: TPermViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';

implementation

function ToApproval(const AModel: TPermViewModel): TApprovalViewModel;
begin
  Result := MakeApprovalViewModel(apPermission, AModel.Tool, AModel.Reason,
    0, -1, AModel.Allowed, AModel.NeedConfirm, AModel.LegiblePainted);
end;

function MakePermViewModel(const ATool, AReason: string;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TPermViewModel;
begin
  Result.Tool := ATool;
  Result.Reason := AReason;
  Result.Allowed := AAllowed;
  Result.NeedConfirm := ANeedConfirm;
  Result.LegiblePainted := ALegiblePainted;
end;

function PermViewTitle(const AModel: TPermViewModel): string;
begin
  Result := ApprovalTitle(ToApproval(AModel));
end;

function PermViewBody(const AModel: TPermViewModel): string;
begin
  Result := ApprovalBody(ToApproval(AModel));
end;

function PermViewLegible(const AModel: TPermViewModel): Boolean;
begin
  Result := ApprovalLegible(ToApproval(AModel));
end;

function PermViewCanAccept(const AModel: TPermViewModel): Boolean;
begin
  Result := ApprovalCanAccept(ToApproval(AModel));
end;

end.
