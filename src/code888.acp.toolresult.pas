unit code888.acp.toolresult;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json.value,
  code888.protocol.types;

{ Pure projection of committed tool facts; no file reads or permission changes. }
function AcpToolCallUpdate(const ACall: TToolCall): string;
function AcpToolResultUpdate(const AResult: TToolResult;
  const ALogicalRoot: string): string;
function AcpToolResultUpdate(const APart: TJsonValue;
  const ALogicalRoot: string): string; overload;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.path,
  nextpas.core.text.conv,
  code888.protocol.filechanges,
  code888.protocol.codec,
  code888.acp.protocol;

function FieldText(const APart: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  V := APart.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

procedure ContentNote(const B: IJsonBuilder; const AText: string);
begin
  B.BeginObject;
  B.Key('type'); B.Str('content');
  B.Key('content'); B.BeginObject;
  B.Key('type'); B.Str('text');
  B.Key('text'); B.Str(AText);
  B.EndObject;
  B.EndObject;
end;

function ActionText(AAction: TFileChangeAction): string;
begin
  case AAction of
    fcaCreate: Result := 'create';
    fcaUpdate: Result := 'update';
    fcaDelete: Result := 'delete';
  end;
end;

procedure WriteFileContent(const B: IJsonBuilder; const AValue: TJsonValue;
  const ARoot: string);
var
  Changes: TFileChanges;
  Err, Full: string;
  I: Integer;
begin
  B.Key('content'); B.BeginArray;
  if (AValue.RawSlice.Len > kFileChangesWireMaxBytes) or
    not TryFileChangesFromJSON(AValue.RawSlice.ToString, Changes, Err) then
    ContentNote(B, 'File changes unavailable: invalid or oversized snapshot.')
  else
  begin
    for I := 0 to High(Changes.Files) do
      with Changes.Files[I] do
      begin
        if not PathIsAbsolute(ARoot) then Full := ''
        else if PathIsAbsolute(Path) then Full := PathNormalize(Path)
        else Full := PathNormalize(PathJoinN([ARoot, Path]));
        if (Full = '') or not PathWithinRoot(ARoot, Full) then
          ContentNote(B, 'File diff unavailable: invalid workspace path.')
        else if not (OldKnown and NewKnown) then
          ContentNote(B, 'File diff unavailable: ' + ActionText(Action) + ' ' + Path +
            ' (old_known=' + BoolToStr(OldKnown, 'true', 'false') +
            ', new_known=' + BoolToStr(NewKnown, 'true', 'false') +
            ', truncated=' + BoolToStr(Truncated, 'true', 'false') + ').')
        else
        begin
          B.BeginObject;
          B.Key('type'); B.Str('diff');
          B.Key('path'); B.Str(Full);
          B.Key('oldText');
          if Action = fcaCreate then B.Null else B.Str(OldText);
          B.Key('newText'); B.Str(NewText);
          B.Key('_meta'); B.BeginObject;
          B.Key('code888.action'); B.Str(ActionText(Action));
          B.EndObject;
          B.EndObject;
        end;
      end;
    if Changes.Omitted > 0 then
      ContentNote(B, 'File changes omitted: ' + IntToStr(Changes.Omitted) + '.');
  end;
  B.EndArray;
end;

function AcpToolCallUpdate(const ACall: TToolCall): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('sessionUpdate'); B.Str('tool_call');
  B.Key('toolCallId'); B.Str(ACall.Id);
  B.Key('title'); B.Str(ACall.Name);
  B.Key('kind'); B.Str(AcpToolKind(ACall.Name));
  B.Key('status'); B.Str('pending');
  if ACall.Input <> '' then
  begin
    B.Key('rawInput'); B.RawJson(string(ACall.Input));
  end;
  B.EndObject;
  Result := B.ToString;
end;

function AcpToolResultUpdate(const AResult: TToolResult;
  const ALogicalRoot: string): string;
var Doc: IJsonDocument;
begin
  Doc := JsonParse(ToolResultToJSON(AResult));
  Result := AcpToolResultUpdate(Doc.Root, ALogicalRoot);
end;

function AcpToolResultUpdate(const APart: TJsonValue;
  const ALogicalRoot: string): string;
var
  B: IJsonBuilder;
  V: TJsonValue;
  Id, Text, Status: string;
begin
  Result := '';
  if not APart.IsObject then Exit;
  Id := FieldText(APart, 'id');
  if Id = '' then Exit;
  V := APart.ObjectGet('ok');
  if V.IsValid and V.IsBool and V.AsBool then Status := 'completed'
  else Status := 'failed';
  Text := FieldText(APart, 'text');
  if Text = '' then Text := FieldText(APart, 'error');
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('sessionUpdate'); B.Str('tool_call_update');
  B.Key('toolCallId'); B.Str(Id);
  B.Key('status'); B.Str(Status);
  if Text <> '' then begin B.Key('rawOutput'); B.Str(Text); end;
  V := APart.ObjectGet('file_changes');
  if V.IsValid then WriteFileContent(B, V, ALogicalRoot);
  B.EndObject;
  Result := B.ToString;
end;

end.
