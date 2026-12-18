unit code888.tools.truncate;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.shared.text,
  code888.tools.base;

procedure TruncateToolResult(var AResult: TToolResult);
function TruncationMarker(const AOmitted: Integer): string;
{ R118：POSIX 行数（'\n' 计数 + 末尾无换行补一）。导出给 ReadFile 的默认路径
  报「已显示到第几行 / 共几行」，与分页路径的续读提示同一口径。 }
function CountLines(const S: string): Integer;

{ T4 换行单源（thin re-export：本单元零实现，全部委托 `shared.text`；
  normalize/convert 方向再由 `shared.text` 转发 core `text.newlines`）。
  语义见 `shared.text`（crlf/lf/cr 首签为准；调用方 Split 全文单 EOL 设计）。 }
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
begin
  Result := TextDetectLineEnding(S);
end;

function NormalizeToLF(const S: string): string;
begin
  Result := TextNormalizeToLF(S);
end;

function ConvertBackToEOL(const S, AEOL: string): string;
begin
  Result := TextConvertBackToEOL(S, AEOL);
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
          { B107：字节省略数以原文计——终文前 64KiB 含行 marker 时 marker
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
