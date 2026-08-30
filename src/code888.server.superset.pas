unit code888.server.superset;
{$mode objfpc}{$H+}

interface

uses
  code888.version,
  nextpas.core.json,
  nextpas.core.text.utf8;

type
  TChildSummary = record
    AssistantLines: Integer;
    ToolCount: Integer;
    FailedCount: Integer;
    TokenSummary: string;
  end;

  TSupersetRow = record
    Id: string;
    DisplayTitle: string;
    ChildSummary: TChildSummary;
    LastActiveAt: Int64;
    WorkspaceKey: string;
    Status: string;
  end;

function Utf8Truncate(const S: string; AMaxChars: Integer): string;
function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
function SupersetRowToJson(const ARow: TSupersetRow): string;

implementation

uses
  nextpas.core.json.builder;

function Utf8Truncate(const S: string; AMaxChars: Integer): string;
var
  LPos: SizeUInt;
  LCount: Integer;
  LDec: TUTF8DecodeResult;
  LBytes: SizeUInt;
begin
  if AMaxChars <= 0 then
    Exit('');
  LBytes := SizeUInt(Length(S));
  if LBytes = 0 then
    Exit('');
  if UTF8Length(S) <= SizeUInt(AMaxChars) then
    Exit(S);
  LPos := 0;
  LCount := 0;
  while (LPos < LBytes) and (LCount < AMaxChars) do
  begin
    LDec := UTF8Decode(PByte(PAnsiChar(S)) + LPos, LBytes - LPos);
    if LDec.ByteLen = 0 then
    begin
      Inc(LPos);
      Inc(LCount);
    end
    else
    begin
      Inc(LPos, LDec.ByteLen);
      Inc(LCount);
    end;
  end;
  Result := Copy(S, 1, Integer(LPos));
end;

function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
begin
  Result.Id := ASessId;
  Result.DisplayTitle := Utf8Truncate(AFirstUserText, CODE888_SERVER_PREVIEW_CHARS);
  Result.ChildSummary := AChild;
  Result.LastActiveAt := ALastActiveAt;
  Result.WorkspaceKey := AWorkspaceKey;
  Result.Status := AStatus;
end;

function SupersetRowToJson(const ARow: TSupersetRow): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id');
  B.Str(ARow.Id);
  B.Key('display_title');
  B.Str(ARow.DisplayTitle);
  B.Key('workspaceKey');
  B.Str(ARow.WorkspaceKey);
  B.Key('status');
  B.Str(ARow.Status);
  B.Key('lastActiveAt');
  B.Int(ARow.LastActiveAt);
  B.Key('childSummary');
  B.BeginObject;
  B.Key('assistantLines');
  B.Int(ARow.ChildSummary.AssistantLines);
  B.Key('toolCount');
  B.Int(ARow.ChildSummary.ToolCount);
  B.Key('failedCount');
  B.Int(ARow.ChildSummary.FailedCount);
  B.Key('tokenSummary');
  B.Str(ARow.ChildSummary.TokenSummary);
  B.EndObject;
  B.EndObject;
  Result := B.ToString;
end;

end.
