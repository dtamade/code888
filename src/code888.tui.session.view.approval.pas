{ T4 TUI approval 审批视图 view-model（泛化真源）。
  持有什么：Kind + 标题/正文 + 选项数/选中 + 门控三布尔（Allowed/NeedConfirm/LegiblePainted）。
  不持什么：裁决（workspace.permission.Decide）、渲染 buffer（调用方 view.confirm 绘制）。
  纯度：标题/正文/选中合法/可读/可接受均为纯函数；可读经 ConsentLegible 单源，
    可接受经 ConsentCanAccept 单源（question 专用 SelectionOk 合入 CanAccept 门控）。
  T10 沙箱档位面：Tier 仅展示分级（默认 atReadOnly 等价旧行为，零行为变更）；
    atFull 在 CanAccept 上加严（重算可读，不信任 LegiblePainted 单旗）。
  T10 hunk 策略：TUI 只产键（ApprovalHunkPolicyKey），存储经 permission 面，不写盘。
  T10 fail-closed：ApprovalFailClosed 拒绝态即强制 Tier 展示为 atReadOnly。 }
unit code888.tui.session.view.approval;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.workspace.permission;

type
  TApprovalKind = (apPermission, apPlan, apQuestion, apConfirm);

  { T10 沙箱展示档（permission 档位语义保持，本面只增展示分级；
    默认 atReadOnly 即等价旧行为，显式开高档）。 }
  TApprovalTier = (atReadOnly, atWorkbench, atFull);

  TApprovalViewModel = record
    Kind: TApprovalKind;
    Title: string;
    Body: string;
    OptionCount: Integer;
    Selected: Integer;
    Allowed: Boolean;
    NeedConfirm: Boolean;
    LegiblePainted: Boolean;
    Tier: TApprovalTier;
  end;

  { T10 hunk 策略持久化判据（TUI 只产键不写盘；存储经 permission 面）。 }
  TApprovalHunkPolicy = record
    Path: string;
    Accepted: Boolean;
  end;

function MakeApprovalViewModel(AKind: TApprovalKind; const ATitle, ABody: string;
  AOptionCount, ASelected: Integer;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TApprovalViewModel;
function ApprovalTitle(const AModel: TApprovalViewModel): string;
function ApprovalBody(const AModel: TApprovalViewModel): string;
function ApprovalSelectionOk(const AModel: TApprovalViewModel): Boolean;
function ApprovalLegible(const AModel: TApprovalViewModel): Boolean;
function ApprovalCanAccept(const AModel: TApprovalViewModel): Boolean;
function ApprovalTierName(ATier: TApprovalTier): string;
function ApprovalTierDesc(ATier: TApprovalTier): string;
function ApprovalWithTier(const AModel: TApprovalViewModel;
  ATier: TApprovalTier): TApprovalViewModel;
function ApprovalHunkPolicyKey(const APolicy: TApprovalHunkPolicy): string;
function ApprovalFailClosed(const AModel: TApprovalViewModel): Boolean;

implementation

function MakeApprovalViewModel(AKind: TApprovalKind; const ATitle, ABody: string;
  AOptionCount, ASelected: Integer;
  AAllowed, ANeedConfirm, ALegiblePainted: Boolean): TApprovalViewModel;
begin
  Result.Kind := AKind;
  Result.Title := ATitle;
  Result.Body := ABody;
  Result.OptionCount := AOptionCount;
  Result.Selected := ASelected;
  Result.Allowed := AAllowed;
  Result.NeedConfirm := ANeedConfirm;
  Result.LegiblePainted := ALegiblePainted;
  { T10 默认 atReadOnly：旧构造点（含三兼容单元转发）零行为变更。 }
  Result.Tier := atReadOnly;
end;

function ApprovalTitle(const AModel: TApprovalViewModel): string;
begin
  if AModel.Kind = apPermission then
    Result := '确认 · ' + AModel.Title
  else
    Result := AModel.Title;
end;

function ApprovalBody(const AModel: TApprovalViewModel): string;
begin
  Result := AModel.Body;
end;

function ApprovalSelectionOk(const AModel: TApprovalViewModel): Boolean;
begin
  if AModel.Kind <> apQuestion then
    Exit(True);
  if AModel.OptionCount <= 0 then
    Exit(False);
  Result := (AModel.Selected >= 0) and (AModel.Selected < AModel.OptionCount);
end;

function ApprovalLegible(const AModel: TApprovalViewModel): Boolean;
begin
  Result := ConsentLegible(ApprovalTitle(AModel), ApprovalBody(AModel));
end;

function ApprovalCanAccept(const AModel: TApprovalViewModel): Boolean;
begin
  if (AModel.Kind = apQuestion) and not ApprovalSelectionOk(AModel) then
    Exit(False);
  { T10 档位门控：atReadOnly/atWorkbench 复用 ConsentCanAccept 三与门；
    atFull 加 Allowed/LegiblePainted（已在三与门内，字面钉住）并重算可读
    ApprovalLegible（不信任 LegiblePainted 单旗，即 Full 加严的实质）；
    permission 既有三档语义保持，本面只增展示档。 }
  if AModel.Tier = atFull then
    Result := ConsentCanAccept(AModel.Allowed, AModel.NeedConfirm,
      AModel.LegiblePainted) and AModel.Allowed and AModel.LegiblePainted and
      ApprovalLegible(AModel)
  else
    Result := ConsentCanAccept(AModel.Allowed, AModel.NeedConfirm,
      AModel.LegiblePainted);
end;

function ApprovalTierName(ATier: TApprovalTier): string;
begin
  case ATier of
    atReadOnly: Result := 'read-only';
    atWorkbench: Result := 'workbench';
    atFull: Result := 'full';
  end;
end;

function ApprovalTierDesc(ATier: TApprovalTier): string;
begin
  case ATier of
    atReadOnly: Result := '只读 · read-only（仅查看，不执行）';
    atWorkbench: Result := '工作台 · workbench（受限执行，需确认）';
    atFull: Result := '完全 · full（加严确认后执行）';
  end;
end;

function ApprovalWithTier(const AModel: TApprovalViewModel;
  ATier: TApprovalTier): TApprovalViewModel;
begin
  Result := AModel;
  Result.Tier := ATier;
end;

function ApprovalHunkPolicyKey(const APolicy: TApprovalHunkPolicy): string;
begin
  { TUI 只产键不写盘：稳定键串供 permission 存储面做键；Accepted 显式位。 }
  if APolicy.Accepted then
    Result := 'hunk|' + APolicy.Path + '|1'
  else
    Result := 'hunk|' + APolicy.Path + '|0';
end;

function ApprovalFailClosed(const AModel: TApprovalViewModel): Boolean;
begin
  { 拒绝态：Allowed 或可读旗任一非法即 True；调用方据此强制 Tier 展示 atReadOnly。 }
  Result := (not AModel.Allowed) or (not AModel.LegiblePainted);
end;

end.
