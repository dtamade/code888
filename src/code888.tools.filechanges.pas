unit code888.tools.filechanges;

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types;

{ Called after authorization and path validation, inside the execution lane. }
function CaptureBeforeWrite(const AFullPath, ADisplayPath: string): TFileChange;
function AppliedTextChange(const APath: string; AAction: TFileChangeAction;
  const AOldText, ANewText: string): TFileChange;
procedure CompleteFileWrite(var AChange: TFileChange; const ANewText: string);
procedure AppendAppliedChange(var AChanges: TFileChanges; const AChange: TFileChange);
procedure PublishFileChanges(const AChanges: TFileChanges; var AResult: TToolResult);

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.io,
  nextpas.core.bytes,
  nextpas.core.text.utf8,
  code888.protocol.filechanges;

function KnownText(const AText: string): Boolean;
begin
  Result := (Length(AText) <= kFileChangeTextMaxBytes) and
    (Pos(#0, AText) = 0) and UTF8ValidString(AText);
end;

procedure CompleteFileWrite(var AChange: TFileChange; const ANewText: string);
begin
  AChange.NewKnown := KnownText(ANewText);
  AChange.NewText := '';
  if AChange.NewKnown then
    AChange.NewText := ANewText;
  AChange.Truncated := (not AChange.OldKnown) or (not AChange.NewKnown);
end;

function AppliedTextChange(const APath: string; AAction: TFileChangeAction;
  const AOldText, ANewText: string): TFileChange;
begin
  Result := Default(TFileChange);
  Result.Path := APath;
  Result.Action := AAction;
  Result.OldKnown := (AAction = fcaCreate) or KnownText(AOldText);
  if Result.OldKnown and (AAction <> fcaCreate) then
    Result.OldText := AOldText;
  if AAction = fcaDelete then
    CompleteFileWrite(Result, '')
  else
    CompleteFileWrite(Result, ANewText);
end;

function CaptureBeforeWrite(const AFullPath, ADisplayPath: string): TFileChange;
var
  Info: TFileInfo;
  F: IFile;
  Text: string;
begin
  Result := Default(TFileChange);
  Result.Path := ADisplayPath;
  Result.Action := fcaUpdate;
  Result.Truncated := True;
  try
    try
      Info := Lstat(AFullPath);
    except
      on E: ENotFoundError do
      begin
        Result.Action := fcaCreate;
        Result.OldKnown := True;
        Exit;
      end;
    end;
    if Info.FileType = ftSymlink then
      Info := Stat(AFullPath);
    { Skip special files before opening; bounded read also handles file growth. }
    if (Info.FileType <> ftRegular) or (Info.Size > kFileChangeTextMaxBytes) then
      Exit;
    F := Open(AFullPath, [fmRead]);
    if F = nil then
      Exit;
    Text := BytesToString(ReadAllLimited(F, kFileChangeTextMaxBytes));
    Result.OldKnown := KnownText(Text);
    if Result.OldKnown then
      Result.OldText := Text;
  except
    on E: TObject do
      ; { Display capture cannot change the outcome of the authorized write. }
  end;
end;

procedure AppendAppliedChange(var AChanges: TFileChanges; const AChange: TFileChange);
var
  Item: TFileChange;
  Probe: TFileChanges;
  I, Used: Integer;
  Err: string;
begin
  try
    Item := AChange;
    Probe := Default(TFileChanges);
    SetLength(Probe.Files, 1);
    Probe.Files[0] := Item;
    if (Length(AChanges.Files) >= kFileChangesMaxFiles) or
      (not ValidateFileChanges(Probe, Err)) then
    begin
      if AChanges.Omitted < High(Integer) then Inc(AChanges.Omitted);
      Exit;
    end;
    Used := Length(Item.Path);
    for I := 0 to High(AChanges.Files) do
      Inc(Used, Length(AChanges.Files[I].Path) + Length(AChanges.Files[I].OldText) +
        Length(AChanges.Files[I].NewText));
    if Used > kFileChangesMaxBytes then
    begin
      if AChanges.Omitted < High(Integer) then Inc(AChanges.Omitted);
      Exit;
    end;
    if Length(Item.OldText) > kFileChangesMaxBytes - Used then
    begin
      Item.OldKnown := False;
      Item.OldText := '';
    end;
    Inc(Used, Length(Item.OldText));
    if Length(Item.NewText) > kFileChangesMaxBytes - Used then
    begin
      Item.NewKnown := False;
      Item.NewText := '';
    end;
    Item.Truncated := (not Item.OldKnown) or (not Item.NewKnown);
    SetLength(AChanges.Files, Length(AChanges.Files) + 1);
    AChanges.Files[High(AChanges.Files)] := Item;
  except
    on E: TObject do
      if AChanges.Omitted < High(Integer) then Inc(AChanges.Omitted);
  end;
end;

procedure PublishFileChanges(const AChanges: TFileChanges; var AResult: TToolResult);
begin
  AResult.FileChanges := '';
  if (Length(AChanges.Files) = 0) and (AChanges.Omitted = 0) then
    Exit;
  try
    AResult.FileChanges := TOwnedJson(FileChangesToJSON(AChanges));
  except
    on E: TObject do
      ;
  end;
end;

end.
