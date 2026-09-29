{ K4 TUI permission 审批视图 view-model（薄）。
  持有什么：审批展示文本 + 门控三布尔（Allowed/NeedConfirm/LegiblePainted）。
  不持什么：裁决（permission.Decide）、渲染 buffer（调用方 view.confirm 绘制）。
  纯度：标题/可读/可接受均为纯函数；可接受经 permission.ConsentCanAccept 单源。 }
unit code888.tui.session.view.permission;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.workspace.permission;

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
function PermViewTitle(const AModel: TPermViewModel): string;
function PermViewBody(const AModel: TPermViewModel): string;
function PermViewLegible(const AModel: TPermViewModel): Boolean;
function PermViewCanAccept(const AModel: TPermViewModel): Boolean;

implementation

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
  Result := '确认 · ' + AModel.Tool;
end;

function PermViewBody(const AModel: TPermViewModel): string;
begin
  Result := AModel.Reason;
end;

function PermViewLegible(const AModel: TPermViewModel): Boolean;
begin
  Result := ConsentLegible(PermViewTitle(AModel), PermViewBody(AModel));
end;

function PermViewCanAccept(const AModel: TPermViewModel): Boolean;
begin
  Result := ConsentCanAccept(AModel.Allowed, AModel.NeedConfirm,
    AModel.LegiblePainted);
end;

end.
