unit code888.tools.truncate;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.tools.base;

procedure TruncateToolResult(var AResult: TToolResult);
function TruncationMarker(const AOmitted: Integer): string;

{ T4 换行单源（纯函数）：detect→normalize→convert back。
  - DetectLineEnding：按首次命中的换行定种类（crlf/lf/cr；无则 none）；混合输入以首签为准（调用方 Split 全文单 EOL 设计）。
  - NormalizeToLF：CRLF→LF，孤立 CR→LF。
  - ConvertBackToEOL：将 LF 按目标换行写回（crlf 添 CR，cr 全换 CR，余下原样）。 }
function DetectLineEnding(const S: string): string;
function NormalizeToLF(const S: string): string;
function ConvertBackToEOL(const S, AEOL: string): string;

implementation

{ POSIX 行数：'' → 0；否则换行符个数，末尾无换行再加一（末尾换行不
  另起空行——旧实现恒多计一行，致恰帽误截与谎报 marker）。 }
function CountLines(const S: string): Integer;
var
  I: Integer;
begin
  if S = '' then Exit(0);
  Result := 0;
  for I := 1 to Length(S) do if S[I] = #10 then Inc(Result);
  if S[Length(S)] <> #10 then Inc(Result);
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

function DetectLineEnding(const S: string): string;
var
  I: Integer;
begin
  for I := 1 to Length(S) do
    if S[I] = #10 then
    begin
      if (I > 1) and (S[I - 1] = #13) then
        Exit('crlf');
      Exit('lf');
    end
    else if S[I] = #13 then
    begin
      if (I < Length(S)) and (S[I + 1] = #10) then
        Exit('crlf');
      Exit('cr');
    end;
  Result := 'none';
end;

function NormalizeToLF(const S: string): string;
var
  I, O: Integer;
begin
  { 单次预分配线性：输出恒 ≤ 输入长。 }
  SetLength(Result, Length(S));
  O := 0;
  I := 1;
  while I <= Length(S) do
  begin
    if S[I] = #13 then
    begin
      if (I < Length(S)) and (S[I + 1] = #10) then
        Inc(I);
      Inc(O);
      Result[O] := #10;
    end
    else
    begin
      Inc(O);
      Result[O] := S[I];
    end;
    Inc(I);
  end;
  SetLength(Result, O);
end;

function ConvertBackToEOL(const S, AEOL: string): string;
var
  I, O: Integer;
begin
  if AEOL = 'crlf' then
  begin
    SetLength(Result, Length(S) * 2);
    O := 0;
    for I := 1 to Length(S) do
      if S[I] = #10 then
      begin
        Inc(O);
        Result[O] := #13;
        Inc(O);
        Result[O] := #10;
      end
      else if S[I] <> #13 then
      begin
        Inc(O);
        Result[O] := S[I];
      end;
    SetLength(Result, O);
    Exit;
  end;
  if AEOL = 'cr' then
  begin
    SetLength(Result, Length(S));
    O := 0;
    for I := 1 to Length(S) do
      if S[I] = #10 then
      begin
        Inc(O);
        Result[O] := #13;
      end
      else if S[I] <> #13 then
      begin
        Inc(O);
        Result[O] := S[I];
      end;
    SetLength(Result, O);
    Exit;
  end;
  Result := S;
end;

procedure TruncateToolResult(var AResult: TToolResult);
var
  Text: string;
  TotalLines, CutPos, OmittedLines, OmittedBytes: Integer;
  OrigLen, HeadLen, OrigKept: Integer;
begin
  case AResult.BodyKind of
    trbText:
      begin
        Text := AResult.Text; { 零拷贝复用：仅引用，Copy 时才分配 }
        OrigLen := Length(Text);
        HeadLen := OrigLen;
        TotalLines := CountLines(Text);
        if TotalLines > MAX_TOOL_OUTPUT_LINES then
        begin
          CutPos := FindLineEnd(Text, MAX_TOOL_OUTPUT_LINES);
          OmittedLines := TotalLines - MAX_TOOL_OUTPUT_LINES;
          Text := Copy(Text, 1, CutPos);
          HeadLen := Length(Text);
          Text := Text + '...[truncated: ' + IntToStr(OmittedLines) + ' more lines]' + #10;
        end;
        if Length(Text) > MAX_TOOL_OUTPUT_BYTES then
        begin
          { B107：字节省略数以原文计——终文前 51200B 含行 marker 时 marker
            字节不计入省略（单帽路径 HeadLen=OrigLen，公式退化为旧式，
            行为零变化；行 marker 把将将帽下顶过帽时，省略数恰为被截行尾
            字节，诚实）。 }
          if HeadLen > MAX_TOOL_OUTPUT_BYTES then
            OrigKept := MAX_TOOL_OUTPUT_BYTES
          else
            OrigKept := HeadLen;
          OmittedBytes := OrigLen - OrigKept;
          if OmittedBytes < 0 then
            OmittedBytes := 0;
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
