{ S-perm UX：确认操作台的纯类型与选项单源（无 IO/无状态）。
  R-B33：确认卡 = 标题 / 分隔 / 可滚动正文 / 分隔 / 按钮；
  权限卡 docked 在 composer 上方，不走居中模态。 }
unit code888.tui.session.confirm.types;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

type
  TConfirmRisk = (crSafe, crSensitive, crDanger);
  TConfirmStage = (csPermission, csAlways, csReject);
  TConfirmAction = (caReject, caAllowOnce, caAllowAlways,
    caBreakAllow, caBreakBlock, caSave, caCancel, caBack, caSendDeny);

  TConfirmPrompt = record
    Detail: string;          { 首行摘要：$ command / path / url }
    Reason: string;          { 桥传入的原始理由（具体风险门时非空） }
    Scope: string;           { 始终允许时保存的范围：前缀/路径/工具 }
    Risk: TConfirmRisk;
    AllowAlways: Boolean;
    IsBreakpoint: Boolean;
    Body: TStringArray;      { 未换行正文：命令/路径/内容/diff }
  end;

  TConfirmActionArray = array of TConfirmAction;

{ 当前阶段可用动作（顺序即按钮顺序）。危险级隐藏 always；断点二选项。 }
function ConfirmStageActions(const APrompt: TConfirmPrompt;
  AStage: TConfirmStage): TConfirmActionArray;
function ConfirmActionAt(const APrompt: TConfirmPrompt;
  AStage: TConfirmStage; AIndex: Integer): TConfirmAction;
function ConfirmActionLabel(AAction: TConfirmAction): string;
function ConfirmDefaultSelected(const APrompt: TConfirmPrompt;
  AStage: TConfirmStage): Integer;
function ConfirmActionIsAllow(AAction: TConfirmAction): Boolean;

implementation

function ConfirmStageActions(const APrompt: TConfirmPrompt;
  AStage: TConfirmStage): TConfirmActionArray;
begin
  Result := nil;
  case AStage of
    csPermission:
      if APrompt.IsBreakpoint then
      begin
        SetLength(Result, 2);
        Result[0] := caBreakAllow;
        Result[1] := caBreakBlock;
      end
      else if APrompt.Risk = crDanger then
      begin
        SetLength(Result, 2);
        Result[0] := caReject;
        Result[1] := caAllowOnce;
      end
      else
      begin
        SetLength(Result, 2);
        Result[0] := caReject;
        Result[1] := caAllowOnce;
        if APrompt.AllowAlways then
        begin
          SetLength(Result, 3);
          Result[2] := caAllowAlways;
        end;
      end;
    csAlways:
      begin
        SetLength(Result, 2);
        Result[0] := caCancel;
        Result[1] := caSave;
      end;
    csReject:
      begin
        SetLength(Result, 2);
        Result[0] := caBack;
        Result[1] := caSendDeny;
      end;
  end;
end;

function ConfirmActionAt(const APrompt: TConfirmPrompt;
  AStage: TConfirmStage; AIndex: Integer): TConfirmAction;
var
  A: TConfirmActionArray;
begin
  A := ConfirmStageActions(APrompt, AStage);
  if (AIndex < 0) or (AIndex >= System.Length(A)) then
    Exit(caReject);
  Result := A[AIndex];
end;

function ConfirmActionLabel(AAction: TConfirmAction): string;
begin
  case AAction of
    caReject: Result := '拒绝';
    caAllowOnce: Result := '允许一次';
    caAllowAlways: Result := '始终允许';
    caBreakAllow: Result := '放行一次';
    caBreakBlock: Result := '阻断本次';
    caSave: Result := '保存';
    caCancel: Result := '取消';
    caBack: Result := '返回';
    caSendDeny: Result := '拒绝并发送';
  end;
end;

function ConfirmDefaultSelected(const APrompt: TConfirmPrompt;
  AStage: TConfirmStage): Integer;
var
  A: TConfirmActionArray;
  I: Integer;
begin
  A := ConfirmStageActions(APrompt, AStage);
  Result := 0;
  if AStage = csPermission then
  begin
    { 危险/断点默认第一项（拒绝/放行一次）；普通确认默认“允许一次”。 }
    if APrompt.Risk = crDanger then
      Exit(0);
    if APrompt.IsBreakpoint then
      Exit(0);
    for I := 0 to System.Length(A) - 1 do
      if A[I] = caAllowOnce then
        Exit(I);
    Exit(0);
  end;
  { always：默认“保存”；reject：默认“拒绝并发送”。 }
  Result := System.Length(A) - 1;
end;

function ConfirmActionIsAllow(AAction: TConfirmAction): Boolean;
begin
  Result := AAction in [caAllowOnce, caAllowAlways, caBreakAllow, caSave];
end;

end.
