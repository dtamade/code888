unit code888.tools.truncate;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.tools.base;

procedure TruncateToolResult(var AResult: TToolResult);
function TruncationMarker(const AOmitted: Integer): string;

implementation

function CountLines(const S: string): Integer;
var
  I: Integer;
begin
  if S = '' then Exit(0);
  Result := 1;
  for I := 1 to Length(S) do if S[I] = #10 then Inc(Result);
end;

function FindLineEnd(const S: string; AMaxLines: Integer): Integer;
var
  I, Lines: Integer;
begin
  if AMaxLines <= 0 then Exit(0);
  Lines := 1;
  I := 1;
  while I <= Length(S) do
  begin
    if S[I] = #10 then
    begin
      if Lines >= AMaxLines then Exit(I);
      Inc(Lines);
    end;
    Inc(I);
  end;
  Result := Length(S);
end;

function TruncationMarker(const AOmitted: Integer): string;
begin
  Result := '...[truncated: ' + IntToStr(AOmitted) + ' more bytes]';
end;

procedure TruncateToolResult(var AResult: TToolResult);
var
  Text, Marker: string;
  TotalLines, CutPos, OmittedLines, OmittedBytes: Integer;
begin
  case AResult.BodyKind of
    trbText:
      begin
        Text := AResult.Text; { 零拷贝复用：仅引用，Copy 时才分配 }
        TotalLines := CountLines(Text);
        if TotalLines > MAX_TOOL_OUTPUT_LINES then
        begin
          CutPos := FindLineEnd(Text, MAX_TOOL_OUTPUT_LINES);
          OmittedLines := TotalLines - MAX_TOOL_OUTPUT_LINES;
          Text := Copy(Text, 1, CutPos);
          Text := Text + '...[truncated: ' + IntToStr(OmittedLines) + ' more lines]' + #10;
        end;
        if Length(Text) > MAX_TOOL_OUTPUT_BYTES then
        begin
          OmittedBytes := Length(Text) - MAX_TOOL_OUTPUT_BYTES;
          Text := Copy(Text, 1, MAX_TOOL_OUTPUT_BYTES);
          Text := Text + #10 + TruncationMarker(OmittedBytes);
        end;
        AResult.Text := Text;
      end;
    trbJson:
      begin
        Text := string(AResult.Output);
        if Length(Text) > MAX_TOOL_OUTPUT_BYTES then
        begin
          OmittedBytes := Length(Text) - MAX_TOOL_OUTPUT_BYTES;
          AResult.BodyKind := trbText;
          AResult.Text := Copy(Text, 1, MAX_TOOL_OUTPUT_BYTES) + #10 + TruncationMarker(OmittedBytes);
          AResult.Output := '';
        end;
      end;
    trbError: ;
  end;
end;

end.
