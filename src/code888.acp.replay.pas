unit code888.acp.replay;

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types;

const
  kAcpReplayMaxUpdates = 4096;
  kAcpReplayMaxBytes = 4 * 1024 * 1024;

type
  TAcpReplayUpdateArray = array of string;

{ Pure projection of the session's retained message window. Failure leaves no
  updates; the caller sends the validated batch before the load response. }
function AcpReplayMessages(const AMessages: array of TMessage;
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

function CheckHistory(const AMessages: array of TMessage; out ACount: Integer;
  out AErr: string): Boolean;
var I, J: Integer; Bytes: Int64; M: TMessage;
begin
  ACount := 0;
  AErr := '';
  Bytes := 0;
  for I := 0 to High(AMessages) do
  begin
    M := AMessages[I];
    if M.Role = mrSystem then Continue;
    if not (M.Role in [mrUser, mrAssistant, mrTool]) then
    begin
      AErr := 'session history replay has unsupported message role';
      Exit(False);
    end;
    Inc(Bytes, Length(M.Id));
    for J := 0 to High(M.Parts) do
    begin
      Inc(ACount);
      if ACount > kAcpReplayMaxUpdates then
      begin
        AErr := 'session history replay exceeds update limit';
        Exit(False);
      end;
      Inc(Bytes, PartBytes(M.Parts[J]));
      if Bytes > kAcpReplayMaxBytes then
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

function AcpReplayMessages(const AMessages: array of TMessage;
  const ALogicalRoot: string; out AUpdates: TAcpReplayUpdateArray;
  out AErr: string): Boolean;
var
  I, J, N: Integer;
  Bytes: Int64;
  M: TMessage;
  P: TPart;
  U, Kind: string;
  Updates: TAcpReplayUpdateArray;
begin
  AUpdates := nil;
  if not CheckHistory(AMessages, N, AErr) then Exit(False);
  SetLength(Updates, N);
  N := 0;
  Bytes := 0;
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
      else
        begin
          AErr := 'session history replay has unsupported part';
          Exit(False);
        end;
      end;
      Inc(Bytes, Length(U));
      if Bytes > kAcpReplayMaxBytes then
      begin
        AErr := 'session history replay exceeds encoded byte limit';
        Exit(False);
      end;
      Updates[N] := U;
      Inc(N);
    end;
  end;
  AUpdates := Updates;
  Result := True;
end;

end.
