{ K4 TUI question 反问视图（T4 薄转发；真源见 view.approval）。
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)' — 新代码直用
  code888.tui.session.view.approval（TApprovalKind=apQuestion）；本单元仅兼容转发，
  下一轮（0.2.0）移除。渲染仍走 view.confirm。 }
unit code888.tui.session.view.question deprecated 'use view.approval (REMOVAL_IN 0.2.0)';

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.tui.session.view.approval;

type
  TQuestionViewModel = record
    Title: string;
    Body: string;
    OptionCount: Integer;
    Selected: Integer;
    Allowed: Boolean;
    NeedConfirm: Boolean;
    LegiblePainted: Boolean;
  end;

function MakeQuestionViewModel(const ATitle, ABody: string;
  AOptionCount, ASelected: Integer;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TQuestionViewModel;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function QuestionViewSelectionOk(const AModel: TQuestionViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function QuestionViewLegible(const AModel: TQuestionViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';
function QuestionViewCanAccept(const AModel: TQuestionViewModel): Boolean;
  deprecated 'use view.approval (REMOVAL_IN 0.2.0)';

implementation

function ToApproval(const AModel: TQuestionViewModel): TApprovalViewModel;
begin
  Result := MakeApprovalViewModel(apQuestion, AModel.Title, AModel.Body,
    AModel.OptionCount, AModel.Selected,
    AModel.Allowed, AModel.NeedConfirm, AModel.LegiblePainted);
end;

function MakeQuestionViewModel(const ATitle, ABody: string;
  AOptionCount, ASelected: Integer;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TQuestionViewModel;
begin
  Result.Title := ATitle;
  Result.Body := ABody;
  Result.OptionCount := AOptionCount;
  Result.Selected := ASelected;
  Result.Allowed := AAllowed;
  Result.NeedConfirm := ANeedConfirm;
  Result.LegiblePainted := ALegiblePainted;
end;

function QuestionViewSelectionOk(const AModel: TQuestionViewModel): Boolean;
begin
  Result := ApprovalSelectionOk(ToApproval(AModel));
end;

function QuestionViewLegible(const AModel: TQuestionViewModel): Boolean;
begin
  Result := ApprovalLegible(ToApproval(AModel));
end;

function QuestionViewCanAccept(const AModel: TQuestionViewModel): Boolean;
begin
  Result := ApprovalCanAccept(ToApproval(AModel));
end;

end.
