unit code888.tui.editor.ai.queue;

{**
 * T7.1 — AI 补丁提案队列（纯状态，零 IO / 零 buffer / 零 UI）。
 *
 * 多 agent/多会话同时提交 patch 时的最小裁决面：
 *   · 同一路径的提案按入队顺序串行：前一条未决议时后一条不 ready；
 *   · 不同路径的提案彼此独立：首条之前没有同路径 pending 即 ready。
 *
 * 本单元只决定「谁可以先应用」，不解析 patch、不读写正文；应用与 rebase
 * 由调用方（editor.ai.patch）按当前文本/版本执行。队列不丢条目：失败也
 * 必须 Resolve(qisRejected)，后续条目才继续推进。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

type
  TEditorAiQueueState = (qisPending, qisApplied, qisRejected);

  TEditorAiQueueEntry = record
    ProposalId: Int64;
    Path: string;
    SourceSessionId: string;
    State: TEditorAiQueueState;
  end;

  TEditorAiProposalQueue = class
  private
    FItems: array of TEditorAiQueueEntry;
    function HasPendingBefore(AIndex: Integer): Boolean;
  public
    procedure Clear;
    function Count: Integer;
    { 追加一条待议提案；返回队尾下标。空 Path 仍入队（调用方应拒绝）。 }
    function Add(AProposalId: Int64; const APath,
      ASourceSessionId: string): Integer;
    function EntryAt(AIndex: Integer): TEditorAiQueueEntry;
    { pending 且同路径之前无 pending → ready。越界/已决议 = False。 }
    function Ready(AIndex: Integer): Boolean;
    function ReadyCount: Integer;
    { 首条 ready；无则 -1。 }
    function NextReady: Integer;
    { 决议一条；只能从 pending 迁移一次。越界/重复决议 = False。 }
    function Resolve(AIndex: Integer; AApplied: Boolean): Boolean;
    function PendingCount: Integer;
  end;

implementation

procedure TEditorAiProposalQueue.Clear;
begin
  SetLength(FItems, 0);
end;

function TEditorAiProposalQueue.Count: Integer;
begin
  Result := System.Length(FItems);
end;

function TEditorAiProposalQueue.Add(AProposalId: Int64; const APath,
  ASourceSessionId: string): Integer;
var
  LIndex: Integer;
begin
  LIndex := System.Length(FItems);
  System.SetLength(FItems, LIndex + 1);
  FItems[LIndex].ProposalId := AProposalId;
  FItems[LIndex].Path := APath;
  FItems[LIndex].SourceSessionId := ASourceSessionId;
  FItems[LIndex].State := qisPending;
  Result := LIndex;
end;

function TEditorAiProposalQueue.EntryAt(
  AIndex: Integer): TEditorAiQueueEntry;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FItems)) then
  begin
    Result.ProposalId := 0;
    Result.Path := '';
    Result.SourceSessionId := '';
    Result.State := qisPending;
    Exit;
  end;
  Result := FItems[AIndex];
end;

function TEditorAiProposalQueue.HasPendingBefore(AIndex: Integer): Boolean;
var
  LI: Integer;
begin
  Result := False;
  for LI := 0 to AIndex - 1 do
    if (FItems[LI].State = qisPending) and
      (FItems[LI].Path = FItems[AIndex].Path) then
      Exit(True);
end;

function TEditorAiProposalQueue.Ready(AIndex: Integer): Boolean;
begin
  Result := False;
  if (AIndex < 0) or (AIndex >= System.Length(FItems)) then
    Exit;
  if FItems[AIndex].State <> qisPending then
    Exit;
  Result := not HasPendingBefore(AIndex);
end;

function TEditorAiProposalQueue.ReadyCount: Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.High(FItems) do
    if Ready(LI) then
      Inc(Result);
end;

function TEditorAiProposalQueue.NextReady: Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.High(FItems) do
    if Ready(LI) then
      Exit(LI);
  Result := -1;
end;

function TEditorAiProposalQueue.Resolve(AIndex: Integer;
  AApplied: Boolean): Boolean;
begin
  Result := False;
  if (AIndex < 0) or (AIndex >= System.Length(FItems)) then
    Exit;
  if FItems[AIndex].State <> qisPending then
    Exit;
  if AApplied then
    FItems[AIndex].State := qisApplied
  else
    FItems[AIndex].State := qisRejected;
  Result := True;
end;

function TEditorAiProposalQueue.PendingCount: Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.High(FItems) do
    if FItems[LI].State = qisPending then
      Inc(Result);
end;

end.
