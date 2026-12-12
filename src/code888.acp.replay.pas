unit code888.acp.replay;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.sync,
  code888.protocol.types,
  code888.session;

const
  kAcpReplayMaxUpdates = 4096;
  kAcpReplayMaxBytes = 4 * 1024 * 1024;
  kAcpReplayMaxTotalUpdates = 65536;
  kAcpReplayMaxTotalBytes = 64 * 1024 * 1024;
  kAcpReplayMaxBatches = 4096;

type
  TAcpReplayUpdateArray = array of string;

  TAcpReplayBatch = record
    Cursor, NextCursor: string;
    MaxMessages, Updates: Integer;
    SourceBytes, EncodedBytes: Int64;
  end;

  { Borrows one immutable reader through its lifetime. Preflight retains only
    batch descriptors; ReadBatch rematerializes one validated batch at a time. }
  TAcpHistoryReplayPlan = class
  private
    FReader: TSessionHistoryReader;
    FRoot: string;
    FBatches: array of TAcpReplayBatch;
    FUpdateCount: Integer;
    FSourceBytes, FEncodedBytes: Int64;
    function GetBatchCount: Integer;
  public
    function ReadBatch(AIndex: Integer; out AUpdates: TAcpReplayUpdateArray;
      out AErr: string; const ACancel: IEvent = nil): Boolean;
    property BatchCount: Integer read GetBatchCount;
    property UpdateCount: Integer read FUpdateCount;
    property SourceBytes: Int64 read FSourceBytes;
    property EncodedBytes: Int64 read FEncodedBytes;
  end;

{ Failure publishes no plan. The caller keeps AReader alive until Plan.Free. }
function AcpPrepareHistoryReplay(const AReader: TSessionHistoryReader;
  const ALogicalRoot: string; out APlan: TAcpHistoryReplayPlan;
  out AErr: string; const ACancel: IEvent = nil): Boolean;

{ Pure projection of a validated message sequence. Failure leaves no updates. }
function AcpReplayMessages(const AMessages: array of TMessage;
  const ALogicalRoot: string; out AUpdates: TAcpReplayUpdateArray;
  out AErr: string): Boolean;
{ Reads the complete immutable session transcript through bounded pages. The
  result is published only when every page passes the global ACP replay budget. }
function AcpReplayHistoryReader(const AReader: TSessionHistoryReader;
  const ALogicalRoot: string; out AUpdates: TAcpReplayUpdateArray;
  out AErr: string): Boolean;

implementation

uses
  code888.protocol.validate,
  code888.acp.protocol,
  code888.acp.toolresult;

function PartBytes(const P: TPart): Int64;
begin
  Result := Int64(Length(P.Text)) + Length(P.ImageRef) + Length(P.Metadata) +
    Length(P.ToolUse.Id) + Length(P.ToolUse.Name) + Length(P.ToolUse.Input) +
    Length(P.ToolUse.InputError) + Length(P.ToolResult.Id) +
    Length(P.ToolResult.Text) + Length(P.ToolResult.Error) +
    Length(P.ToolResult.Output) + Length(P.ToolResult.FileChanges);
end;

function CheckHistory(const AMessages: array of TMessage;
  AInitialUpdates: Integer; AInitialSourceBytes: Int64;
  out AUpdateCount: Integer; out ASourceBytes: Int64;
  out AErr: string): Boolean;
var
  I, J: Integer;
  M: TMessage;
  Bytes: Int64;
begin
  AUpdateCount := AInitialUpdates;
  ASourceBytes := AInitialSourceBytes;
  AErr := '';
  for I := 0 to High(AMessages) do
  begin
    M := AMessages[I];
    if M.Role = mrSystem then Continue;
    if not (M.Role in [mrUser, mrAssistant, mrTool]) then
    begin
      AErr := 'session history replay has unsupported message role';
      Exit(False);
    end;
    Inc(ASourceBytes, Length(M.Id));
    if ASourceBytes > kAcpReplayMaxBytes then
    begin
      AErr := 'session history replay exceeds source byte limit';
      Exit(False);
    end;
    for J := 0 to High(M.Parts) do
    begin
      Inc(AUpdateCount);
      if AUpdateCount > kAcpReplayMaxUpdates then
      begin
        AErr := 'session history replay exceeds update limit';
        Exit(False);
      end;
      Bytes := PartBytes(M.Parts[J]);
      Inc(ASourceBytes, Bytes);
      if ASourceBytes > kAcpReplayMaxBytes then
      begin
        AErr := 'session history replay exceeds source byte limit';
        Exit(False);
      end;
      if ((M.Role = mrUser) and not (M.Parts[J].Kind in [pkText, pkImage])) or
        ((M.Role = mrAssistant) and not
          (M.Parts[J].Kind in [pkText, pkThinking, pkToolUse, pkImage])) or
        ((M.Role = mrTool) and (M.Parts[J].Kind <> pkToolResult)) then
      begin
        AErr := 'session history replay has unsupported part for message role';
        Exit(False);
      end;
    end;
    if not ValidateMessage(M, AErr) then
    begin
      AErr := 'session history replay: ' + AErr;
      Exit(False);
    end;
  end;
  Result := True;
end;

function ProjectMessages(const AMessages: array of TMessage;
  const ALogicalRoot: string; var ACumulativeUpdates: Integer;
  var ACumulativeSourceBytes, ACumulativeEncodedBytes: Int64;
  out AUpdates: TAcpReplayUpdateArray; out AErr: string): Boolean;
var
  I, J, N, NewUpdateCount: Integer;
  NewSourceBytes, NewEncodedBytes: Int64;
  M: TMessage;
  P: TPart;
  U, Kind: string;
  Updates: TAcpReplayUpdateArray;
begin
  Result := False;
  AUpdates := nil;
  if not CheckHistory(AMessages, ACumulativeUpdates,
    ACumulativeSourceBytes, NewUpdateCount, NewSourceBytes, AErr) then Exit;

  SetLength(Updates, NewUpdateCount - ACumulativeUpdates);
  N := 0;
  NewEncodedBytes := ACumulativeEncodedBytes;
  for I := 0 to High(AMessages) do
  begin
    M := AMessages[I];
    if M.Role = mrSystem then Continue;
    if M.Role = mrUser then Kind := 'user_message_chunk'
    else Kind := 'agent_message_chunk';
    for J := 0 to High(M.Parts) do
    begin
      P := M.Parts[J];
      case P.Kind of
        pkText:
          U := AcpMessageChunkUpdate(Kind, P.Text, M.Id, M.Cancelled);
        pkThinking:
          U := AcpMessageChunkUpdate('agent_thought_chunk', P.Text, M.Id, M.Cancelled);
        pkToolUse:
          U := AcpToolCallUpdate(P.ToolUse);
        pkToolResult:
          U := AcpToolResultUpdate(P.ToolResult, ALogicalRoot);
        pkImage:
          U := AcpMessageChunkUpdate(Kind,
            '[image content omitted during session replay]', M.Id, M.Cancelled);
      end;
      Inc(NewEncodedBytes, Length(U));
      if NewEncodedBytes > kAcpReplayMaxBytes then
      begin
        AErr := 'session history replay exceeds encoded byte limit';
        Exit;
      end;
      Updates[N] := U;
      Inc(N);
    end;
  end;

  ACumulativeUpdates := NewUpdateCount;
  ACumulativeSourceBytes := NewSourceBytes;
  ACumulativeEncodedBytes := NewEncodedBytes;
  AUpdates := Updates;
  Result := True;
end;

function AcpReplayMessages(const AMessages: array of TMessage;
  const ALogicalRoot: string; out AUpdates: TAcpReplayUpdateArray;
  out AErr: string): Boolean;
var
  UpdateCount: Integer;
  SourceBytes, EncodedBytes: Int64;
begin
  AUpdates := nil;
  UpdateCount := 0;
  SourceBytes := 0;
  EncodedBytes := 0;
  Result := ProjectMessages(AMessages, ALogicalRoot, UpdateCount, SourceBytes,
    EncodedBytes, AUpdates, AErr);
end;

function AcpReplayHistoryReader(const AReader: TSessionHistoryReader;
  const ALogicalRoot: string; out AUpdates: TAcpReplayUpdateArray;
  out AErr: string): Boolean;
var
  Cursor, NextCursor: string;
  Messages: TSessionHistoryMessageList;
  PageUpdates, AllUpdates: TAcpReplayUpdateArray;
  UpdateCount, I, N: Integer;
  SourceBytes, EncodedBytes: Int64;
  More: Boolean;
begin
  Result := False;
  AUpdates := nil;
  AErr := '';
  if AReader = nil then
  begin
    AErr := 'session history replay has no reader';
    Exit;
  end;

  Cursor := '';
  AllUpdates := nil;
  UpdateCount := 0;
  SourceBytes := 0;
  EncodedBytes := 0;
  repeat
    if not AReader.ReadPage(Cursor, kSessionHistoryMaxPageMessages,
      kSessionHistoryMaxPageBytes, Messages, NextCursor, More, AErr) then
      Exit;
    if More and ((Length(Messages) = 0) or (NextCursor = Cursor)) then
    begin
      AErr := 'session history replay page cursor did not advance';
      Exit;
    end;
    if not ProjectMessages(Messages, ALogicalRoot, UpdateCount, SourceBytes,
      EncodedBytes, PageUpdates, AErr) then
      Exit;
    N := Length(AllUpdates);
    SetLength(AllUpdates, N + Length(PageUpdates));
    for I := 0 to High(PageUpdates) do
      AllUpdates[N + I] := PageUpdates[I];
    Cursor := NextCursor;
  until not More;

  AUpdates := AllUpdates;
  Result := True;
end;

function ReplayCancelled(const ACancel: IEvent; out AErr: string): Boolean;
begin
  Result := (ACancel <> nil) and ACancel.IsSet;
  if Result then AErr := 'session history replay cancelled';
end;

function TAcpHistoryReplayPlan.GetBatchCount: Integer;
begin
  Result := Length(FBatches);
end;

function TAcpHistoryReplayPlan.ReadBatch(AIndex: Integer;
  out AUpdates: TAcpReplayUpdateArray; out AErr: string;
  const ACancel: IEvent): Boolean;
var
  Messages: TSessionHistoryMessageList;
  NextCursor: string;
  More: Boolean;
  Count: Integer;
  BatchSourceBytes, BatchEncodedBytes: Int64;
begin
  Result := False;
  AUpdates := nil;
  AErr := '';
  if ReplayCancelled(ACancel, AErr) then Exit;
  if (AIndex < 0) or (AIndex >= Length(FBatches)) then
  begin
    AErr := 'session history replay: invalid batch index';
    Exit;
  end;
  if not FReader.ReadPage(FBatches[AIndex].Cursor,
    FBatches[AIndex].MaxMessages, kSessionHistoryMaxPageBytes,
    Messages, NextCursor, More, AErr) then Exit;
  if NextCursor <> FBatches[AIndex].NextCursor then
  begin
    AErr := 'session history replay: immutable batch cursor changed';
    Exit;
  end;
  if ReplayCancelled(ACancel, AErr) then Exit;
  Count := 0;
  BatchSourceBytes := 0;
  BatchEncodedBytes := 0;
  if not ProjectMessages(Messages, FRoot, Count, BatchSourceBytes, BatchEncodedBytes,
    AUpdates, AErr) then Exit;
  if (Count <> FBatches[AIndex].Updates) or
    (BatchSourceBytes <> FBatches[AIndex].SourceBytes) or
    (BatchEncodedBytes <> FBatches[AIndex].EncodedBytes) then
  begin
    AUpdates := nil;
    AErr := 'session history replay: immutable batch projection changed';
    Exit;
  end;
  if ReplayCancelled(ACancel, AErr) then
  begin
    AUpdates := nil;
    Exit;
  end;
  Result := True;
end;

function AcpPrepareHistoryReplay(const AReader: TSessionHistoryReader;
  const ALogicalRoot: string; out APlan: TAcpHistoryReplayPlan;
  out AErr: string; const ACancel: IEvent): Boolean;
var
  Plan: TAcpHistoryReplayPlan;
  Cursor, NextCursor: string;
  Messages: TSessionHistoryMessageList;
  Updates: TAcpReplayUpdateArray;
  Limit, Count, N: Integer;
  SourceBytes, EncodedBytes: Int64;
  More: Boolean;
begin
  Result := False;
  APlan := nil;
  AErr := '';
  if ReplayCancelled(ACancel, AErr) then Exit;
  if AReader = nil then
  begin
    AErr := 'session history replay has no reader';
    Exit;
  end;
  Plan := TAcpHistoryReplayPlan.Create;
  try
    Plan.FReader := AReader;
    Plan.FRoot := ALogicalRoot;
    Cursor := '';
    repeat
      Limit := kSessionHistoryMaxPageMessages;
      repeat
        if ReplayCancelled(ACancel, AErr) then Exit;
        if not AReader.ReadPage(Cursor, Limit, kSessionHistoryMaxPageBytes,
          Messages, NextCursor, More, AErr) then Exit;
        if ReplayCancelled(ACancel, AErr) then Exit;
        Count := 0;
        SourceBytes := 0;
        EncodedBytes := 0;
        if ProjectMessages(Messages, ALogicalRoot, Count, SourceBytes,
          EncodedBytes, Updates, AErr) then Break;
        if Length(Messages) <= 1 then Exit;
        { Source pages and encoded updates have different costs. Shrink on a
          whole-message boundary; content errors still fail during preflight. }
        Limit := Length(Messages) div 2;
      until False;
      if Length(Messages) = 0 then
      begin
        if not More then Break;
        AErr := 'session history replay page cursor did not advance';
        Exit;
      end;
      if NextCursor = Cursor then
      begin
        AErr := 'session history replay page cursor did not advance';
        Exit;
      end;
      Inc(Plan.FUpdateCount, Count);
      Inc(Plan.FSourceBytes, SourceBytes);
      Inc(Plan.FEncodedBytes, EncodedBytes);
      if Plan.FUpdateCount > kAcpReplayMaxTotalUpdates then
      begin
        AErr := 'session history replay exceeds total update limit';
        Exit;
      end;
      if Plan.FSourceBytes > kAcpReplayMaxTotalBytes then
      begin
        AErr := 'session history replay exceeds total source byte limit';
        Exit;
      end;
      if Plan.FEncodedBytes > kAcpReplayMaxTotalBytes then
      begin
        AErr := 'session history replay exceeds total encoded byte limit';
        Exit;
      end;
      N := Length(Plan.FBatches);
      if N >= kAcpReplayMaxBatches then
      begin
        AErr := 'session history replay exceeds batch count limit';
        Exit;
      end;
      SetLength(Plan.FBatches, N + 1);
      Plan.FBatches[N].Cursor := Cursor;
      Plan.FBatches[N].NextCursor := NextCursor;
      Plan.FBatches[N].MaxMessages := Limit;
      Plan.FBatches[N].Updates := Count;
      Plan.FBatches[N].SourceBytes := SourceBytes;
      Plan.FBatches[N].EncodedBytes := EncodedBytes;
      Updates := nil;
      Cursor := NextCursor;
    until not More;
    if ReplayCancelled(ACancel, AErr) then Exit;
    APlan := Plan;
    Plan := nil;
    Result := True;
  finally
    Plan.Free;
  end;
end;

end.
