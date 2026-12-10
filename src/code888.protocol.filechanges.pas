unit code888.protocol.filechanges;

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types;

const
  kFileChangesMaxFiles = 64;
  kFileChangePathMaxBytes = 4096;
  kFileChangeTextMaxBytes = 65536;
  kFileChangesMaxBytes = 262144;
  kFileChangesWireMaxBytes = 2097152;

function ValidateFileChanges(const AChanges: TFileChanges;
  out AErr: string): Boolean;
function FileChangesToJSON(const AChanges: TFileChanges): string;
function TryFileChangesFromJSON(const AJson: string; out AChanges: TFileChanges;
  out AErr: string): Boolean;
function ValidateFileChangesJSON(const AJson: TOwnedJson;
  out AErr: string): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.utf8;

function ActionName(AAction: TFileChangeAction): string;
begin
  Result := '';
  case AAction of
    fcaCreate: Result := 'create';
    fcaUpdate: Result := 'update';
    fcaDelete: Result := 'delete';
  end;
end;

function TextValid(const AText: string): Boolean;
begin
  Result := (Pos(#0, AText) = 0) and UTF8ValidString(AText);
end;

function ValidateFileChanges(const AChanges: TFileChanges;
  out AErr: string): Boolean;
var
  I, Total: Integer;
begin
  Result := False;
  AErr := 'file_changes: invalid omitted count';
  if AChanges.Omitted < 0 then
    Exit;
  AErr := 'file_changes: file count limit exceeded';
  if Length(AChanges.Files) > kFileChangesMaxFiles then
    Exit;
  Total := 0;
  for I := 0 to High(AChanges.Files) do
    with AChanges.Files[I] do
    begin
      AErr := 'file_changes: invalid path or path limit';
      if (Path = '') or (Length(Path) > kFileChangePathMaxBytes) or
        (not TextValid(Path)) then
        Exit;
      AErr := 'file_changes: invalid action';
      if ActionName(Action) = '' then
        Exit;
      AErr := 'file_changes: text limit exceeded';
      if (Length(OldText) > kFileChangeTextMaxBytes) or
        (Length(NewText) > kFileChangeTextMaxBytes) then
        Exit;
      AErr := 'file_changes: invalid UTF-8 or binary text';
      if (not TextValid(OldText)) or (not TextValid(NewText)) then
        Exit;
      AErr := 'file_changes: unknown image carries text';
      if ((not OldKnown) and (OldText <> '')) or
        ((not NewKnown) and (NewText <> '')) then
        Exit;
      AErr := 'file_changes: create requires known absent old image';
      if (Action = fcaCreate) and ((not OldKnown) or (OldText <> '')) then
        Exit;
      AErr := 'file_changes: delete requires known absent new image';
      if (Action = fcaDelete) and ((not NewKnown) or (NewText <> '')) then
        Exit;
      AErr := 'file_changes: complete images cannot be truncated';
      if Truncated and OldKnown and NewKnown then
        Exit;
      Inc(Total, Length(Path) + Length(OldText) + Length(NewText));
      AErr := 'file_changes: total payload limit exceeded';
      if Total > kFileChangesMaxBytes then
        Exit;
    end;
  AErr := '';
  Result := True;
end;

function FileChangesToJSON(const AChanges: TFileChanges): string;
var
  B: IJsonBuilder;
  I: Integer;
  Err: string;
begin
  if not ValidateFileChanges(AChanges, Err) then
    raise EInvalidArgument.Create(Err);
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('files'); B.BeginArray;
  for I := 0 to High(AChanges.Files) do
    with AChanges.Files[I] do
    begin
      B.BeginObject;
      B.Key('path'); B.Str(Path);
      B.Key('action'); B.Str(ActionName(Action));
      B.Key('old_known'); B.Bool(OldKnown);
      B.Key('new_known'); B.Bool(NewKnown);
      B.Key('old_text'); B.Str(OldText);
      B.Key('new_text'); B.Str(NewText);
      B.Key('truncated'); B.Bool(Truncated);
      B.EndObject;
    end;
  B.EndArray;
  B.Key('omitted'); B.Int(AChanges.Omitted);
  B.EndObject;
  Result := B.ToString;
end;

function ReadString(const AObj: TJsonValue; const AKey: string;
  out AText: string): Boolean;
var
  V: TJsonValue;
begin
  V := AObj.ObjectGet(AKey);
  Result := V.IsValid and (V.Kind = jnkString);
  if Result then
    AText := V.AsStr.ToString;
end;

function ReadBool(const AObj: TJsonValue; const AKey: string;
  out AValue: Boolean): Boolean;
var
  V: TJsonValue;
begin
  V := AObj.ObjectGet(AKey);
  Result := V.IsValid and V.IsBool;
  if Result then
    AValue := V.AsBool;
end;

function TryFileChangesFromJSON(const AJson: string; out AChanges: TFileChanges;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Files, Item, Omitted: TJsonValue;
  Parsed: TFileChanges;
  I: Integer;
  ActionText: string;
begin
  Result := False;
  AChanges := Default(TFileChanges);
  AErr := 'file_changes: wire limit exceeded';
  if Length(AJson) > kFileChangesWireMaxBytes then
    Exit;
  AErr := 'file_changes: expected object';
  Doc := JsonParse(AJson);
  if Doc.HasError or (not Doc.Root.IsObject) then
    Exit;
  Files := Doc.Root.ObjectGet('files');
  Omitted := Doc.Root.ObjectGet('omitted');
  AErr := 'file_changes: expected files array and nonnegative integer omitted';
  if (not Files.IsValid) or (not Files.IsArray) or
    (not Omitted.IsValid) or (Omitted.Kind <> jnkInt) then
    Exit;
  if (Omitted.AsInt < 0) or (Omitted.AsInt > High(Integer)) then
    Exit;
  AErr := 'file_changes: file count limit exceeded';
  if Files.ArrayLen > kFileChangesMaxFiles then
    Exit;
  Parsed := Default(TFileChanges);
  Parsed.Omitted := Integer(Omitted.AsInt);
  SetLength(Parsed.Files, Files.ArrayLen);
  for I := 0 to High(Parsed.Files) do
    with Parsed.Files[I] do
    begin
      Item := Files.ArrayGet(I);
      AErr := 'file_changes: invalid file field type or missing field';
      if not Item.IsObject then
        Exit;
      if (not ReadString(Item, 'path', Path)) or
        (not ReadString(Item, 'action', ActionText)) or
        (not ReadString(Item, 'old_text', OldText)) or
        (not ReadString(Item, 'new_text', NewText)) or
        (not ReadBool(Item, 'old_known', OldKnown)) or
        (not ReadBool(Item, 'new_known', NewKnown)) or
        (not ReadBool(Item, 'truncated', Truncated)) then
        Exit;
      AErr := 'file_changes: invalid action';
      if ActionText = 'create' then
        Parsed.Files[I].Action := fcaCreate
      else if ActionText = 'update' then
        Parsed.Files[I].Action := fcaUpdate
      else if ActionText = 'delete' then
        Parsed.Files[I].Action := fcaDelete
      else
        Exit;
    end;
  if not ValidateFileChanges(Parsed, AErr) then
    Exit;
  AChanges := Parsed;
  Result := True;
end;

function ValidateFileChangesJSON(const AJson: TOwnedJson;
  out AErr: string): Boolean;
var
  Parsed: TFileChanges;
begin
  if AJson = '' then
  begin
    AErr := '';
    Exit(True);
  end;
  Result := TryFileChangesFromJSON(string(AJson), Parsed, AErr);
end;

end.
