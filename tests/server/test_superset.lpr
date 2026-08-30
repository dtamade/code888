program test_superset;
{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.json,
  nextpas.core.text.utf8,
  code888.version,
  code888.server.superset,
  code888.tui.tree;

var
  T: TTestSuite;

procedure TestTruncates80_NotSplitUTF8;
var
  S, Trunc: string;
  I: Integer;
  Row: TSupersetRow;
  Child: TChildSummary;
begin
  S := '';
  for I := 1 to 100 do
    S := S + '中';
  Child := Default(TChildSummary);
  Row := BuildSupersetRow('sess-1', S, Child, 0, '', '');
  Trunc := Row.DisplayTitle;
  CheckTrue(UTF8IsValid(PByte(PAnsiChar(Trunc)), SizeUInt(Length(Trunc))), 'ValidUTF8 after 80ch trunc');
  CheckTrue(UTF8Length(Trunc) = 80, '80 chars after trunc');
  CheckTrue(Length(Trunc) <= 80 * 3, 'Length <=240 bytes');
  CheckTrue(Length(Trunc) <= Length(S), 'truncated not longer');
  CheckTrue(Trunc <> S, 'was truncated');
end;

procedure TestChildSummary_Counts;
var
  Child: TChildSummary;
  Row: TSupersetRow;
  J: string;
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Child.AssistantLines := 5;
  Child.ToolCount := 2;
  Child.FailedCount := 1;
  Child.TokenSummary := '1.5K';
  Row := BuildSupersetRow('sess-2', 'hello', Child, 1234567890, 'repo/branch', 'idle');
  CheckEqual(2, Row.ChildSummary.ToolCount, 'ToolCount 2');
  CheckEqual(1, Row.ChildSummary.FailedCount, 'FailedCount 1');
  CheckEqual(5, Row.ChildSummary.AssistantLines, 'AssistantLines 5');
  CheckEqual('1.5K', Row.ChildSummary.TokenSummary, 'TokenSummary passthrough');
  CheckEqual('sess-2', Row.Id, 'Id preserved');
  J := SupersetRowToJson(Row);
  Doc := JsonParse(J);
  CheckTrue(not Doc.HasError, 'json valid');
  V := Doc.Root.ObjectGet('childSummary');
  CheckTrue(V.IsValid and V.IsObject, 'childSummary object');
  CheckEqual(Int64(2), JsonIntField(V, 'toolCount', -1), 'json toolCount');
  CheckEqual(Int64(1), JsonIntField(V, 'failedCount', -1), 'json failedCount');
end;

procedure TestTokenSummary_Compact;
begin
  CheckEqual('1.5K', FormatTokensCompact(1500), '1500 -> 1.5K compact');
  CheckEqual('1.5K', FormatTokensCompact(1500), 'reuse compact');
end;

begin
  T := TTestSuite.Create('code888.server.superset');
  T.Test('truncates 80 not split UTF8', @TestTruncates80_NotSplitUTF8);
  T.Test('child summary counts 2/1', @TestChildSummary_Counts);
  T.Test('token summary compact 1.5K', @TestTokenSummary_Compact);
  if not T.Run then
    Halt(1);
end.
