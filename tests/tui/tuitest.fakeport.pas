{ IRuntimePort 测试替身（调用记录供断言）：门测共享夹具，产品端口单元不含测试代码。 }
unit tuitest.fakeport;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.fs.base,
  code888.session,
  code888.tui.foldpersist,
  code888.tui.port;

type
  { 测试桩：记录全部调用，供断言 }
  TFakeRuntimePort = class(TInterfacedObject, IRuntimePort)
  public
    RunCalls: array of string;
    CancelCalls: Integer;
    ResumeCalls: array of string;
    OptimizeCalls: array of string;
    StatusCalls: Integer;
    QuitCalls: Integer;
    AnswerCalls: array of Boolean;
    AnswerFeedbacks: array of string;
    FakeConfirmPending: Boolean;
    FakeConfirmTool: string;
    FakeConfirmReason: string;
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    procedure Quit;
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    function PollConfirm(out ATool, AReason: string): Boolean;
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    function ListRecent: TSessionMetaArray;
    function ListDir(const ABase: string): TDirEntryArray;
    function TakeFoldIds: TuiFoldIdArray;
    procedure SaveUiFoldState(const AIds: array of string);
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
  end;

implementation

procedure TFakeRuntimePort.RunRequest(const AText: string);
begin
  System.SetLength(RunCalls, System.Length(RunCalls) + 1);
  RunCalls[System.Length(RunCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.CancelRun;
begin
  Inc(CancelCalls);
end;

procedure TFakeRuntimePort.ResumeSession(const AId: string);
begin
  System.SetLength(ResumeCalls, System.Length(ResumeCalls) + 1);
  ResumeCalls[System.Length(ResumeCalls) - 1] := AId;
end;

procedure TFakeRuntimePort.RequestStatus;
begin
  Inc(StatusCalls);
end;

procedure TFakeRuntimePort.OptimizePrompt(const AText: string);
begin
  System.SetLength(OptimizeCalls, System.Length(OptimizeCalls) + 1);
  OptimizeCalls[System.Length(OptimizeCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.Quit;
begin
  Inc(QuitCalls);
end;

procedure TFakeRuntimePort.NewSession;
begin
end;

procedure TFakeRuntimePort.ContinueRun;
begin
end;

function TFakeRuntimePort.PollSnapshot(out Snap: TSessionSnapshot): Boolean;
begin
  Snap := Default(TSessionSnapshot);
  Result := False;
end;

function TFakeRuntimePort.PollStreamTail(out AThink, AText: string): TStreamPhase;
begin
  AThink := '';
  AText := '';
  Result := spNone;
end;

function TFakeRuntimePort.PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
begin
  AText := '';
  AOk := False;
  Result := False;
end;

function TFakeRuntimePort.PollConfirm(out ATool, AReason: string): Boolean;
begin
  ATool := FakeConfirmTool;
  AReason := FakeConfirmReason;
  Result := FakeConfirmPending;
end;

procedure TFakeRuntimePort.AnswerConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  System.SetLength(AnswerCalls, System.Length(AnswerCalls) + 1);
  AnswerCalls[System.Length(AnswerCalls) - 1] := AApproved;
  System.SetLength(AnswerFeedbacks, System.Length(AnswerFeedbacks) + 1);
  AnswerFeedbacks[System.Length(AnswerFeedbacks) - 1] := AFeedback;
  FakeConfirmPending := False;
end;

function TFakeRuntimePort.ListRecent: TSessionMetaArray;
begin
  Result := nil;
end;

function TFakeRuntimePort.ListDir(const ABase: string): TDirEntryArray;
begin
  Result := nil;
end;

function TFakeRuntimePort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

procedure TFakeRuntimePort.SaveUiFoldState(const AIds: array of string);
begin
end;

function TFakeRuntimePort.WorkspaceInfo: TTuiWorkspaceInfo;
begin
  Result := Default(TTuiWorkspaceInfo);
end;

function TFakeRuntimePort.GetSessionRoot: string;
begin
  Result := '';
end;

function TFakeRuntimePort.GetSessionHome: string;
begin
  Result := '';
end;

function TFakeRuntimePort.GetQuitRequested: Boolean;
begin
  Result := False;
end;

end.
