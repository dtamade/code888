{ K4 TUI plan 审批视图 view-model（薄）。
  持有什么：计划标题/正文 + 门控三布尔。
  不持什么：计划执行（runtime.subagent）、渲染 buffer。
  纯度：同 permission 视图；可读经 ConsentLegible 单源，可接受经 ConsentCanAccept 单源。 }
unit code888.tui.session.view.plan;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.workspace.permission;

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
function PlanViewTitle(const AModel: TPlanViewModel): string;
function PlanViewBody(const AModel: TPlanViewModel): string;
function PlanViewLegible(const AModel: TPlanViewModel): Boolean;
function PlanViewCanAccept(const AModel: TPlanViewModel): Boolean;

implementation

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
  Result := AModel.Title;
end;

function PlanViewBody(const AModel: TPlanViewModel): string;
begin
  Result := AModel.Body;
end;

function PlanViewLegible(const AModel: TPlanViewModel): Boolean;
begin
  Result := ConsentLegible(AModel.Title, AModel.Body);
end;

function PlanViewCanAccept(const AModel: TPlanViewModel): Boolean;
begin
  Result := ConsentCanAccept(AModel.Allowed, AModel.NeedConfirm,
    AModel.LegiblePainted);
end;

end.
