{ K4 TUI question 反问视图 view-model（薄）。
  持有什么：标题/正文 + 选项数/选中 + 门控三布尔。
  不持什么：作答采集（tools.question provider）、渲染 buffer。
  纯度：选中合法 + 可读 + 可接受均为纯函数；门控经 permission 单源。 }
unit code888.tui.session.view.question;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.workspace.permission;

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
function QuestionViewSelectionOk(const AModel: TQuestionViewModel): Boolean;
function QuestionViewLegible(const AModel: TQuestionViewModel): Boolean;
function QuestionViewCanAccept(const AModel: TQuestionViewModel): Boolean;

implementation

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
  if AModel.OptionCount <= 0 then
    Exit(False);
  Result := (AModel.Selected >= 0) and (AModel.Selected < AModel.OptionCount);
end;

function QuestionViewLegible(const AModel: TQuestionViewModel): Boolean;
begin
  Result := ConsentLegible(AModel.Title, AModel.Body);
end;

function QuestionViewCanAccept(const AModel: TQuestionViewModel): Boolean;
begin
  Result := QuestionViewSelectionOk(AModel) and
    ConsentCanAccept(AModel.Allowed, AModel.NeedConfirm, AModel.LegiblePainted);
end;

end.
