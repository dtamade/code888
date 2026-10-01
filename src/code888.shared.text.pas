unit code888.shared.text;

{**
 * shared/text — 文本跨平台纯单源（X4；类比 shared/jsonscalar 纯函数底座）。
 * 换行 detect/normalize/convert-back + 尾随单剥 + BOM 剥离/保留判定 +
 * 输出解码分级（ascii/utf8/binary 嗅探），全部纯函数，无 IO、无线程、
 * 零 code888 依赖（除 nextpas.core.text.conv 字符串原语）。
 * tools.truncate 的 T4 三函数真源在此（truncate 仅一行转发，保持调用点零改）；
 * tui.cliptext 经 truncate 间接同源（tui 不直引 tools，防表层反向依赖）。
 * 对照 codex bytes_to_string_smart（分级思想）/ opencode BOM 保留 /
 * grok-build vars_os 跳过（缺 core 面即反哺，不在仓内第二套实现）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.text.conv;

{ 换行种类（按首次命中；混合按首签；无则 none） }
function TextDetectLineEnding(const S: string): string;
{ 归一到 LF（CRLF→LF，孤立 CR→LF；单次预分配线性） }
function TextNormalizeToLF(const S: string): string;
{ 按目标写回（crlf 添 CR，cr 全换 CR，余下原样） }
function TextConvertBackToEOL(const S, AEOL: string): string;
{ 尾随换行单剥（LF 或 CRLF 各剥一层） }
function StripOneTrailingNewline(const S: string): string;
{ BOM：是否含 UTF-8 BOM 头 }
function HasUtf8Bom(const S: string): Boolean;
{ 剥 BOM（有则去首三字节，无则原样） }
function StripUtf8Bom(const S: string): string;
{ 输出解码分级（纯嗅探：含 NUL 即 binary；余下 ascii/utf8 二态；
  UTF-16 含 NUL 亦判 binary，与 fs 拒收语义一致） }
function SniffTextKind(const S: string): string;

implementation

function TextDetectLineEnding(const S: string): string;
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

function TextNormalizeToLF(const S: string): string;
var
  I, O: Integer;
begin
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

function TextConvertBackToEOL(const S, AEOL: string): string;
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

function StripOneTrailingNewline(const S: string): string;
begin
  Result := S;
  if (Length(Result) > 0) and (Result[Length(Result)] = #10) then
    Delete(Result, Length(Result), 1);
  if (Length(Result) > 0) and (Result[Length(Result)] = #13) then
    Delete(Result, Length(Result), 1);
end;

function HasUtf8Bom(const S: string): Boolean;
begin
  Result := (Length(S) >= 3) and (S[1] = #$EF) and (S[2] = #$BB) and
    (S[3] = #$BF);
end;

function StripUtf8Bom(const S: string): string;
begin
  if HasUtf8Bom(S) then
    Result := Copy(S, 4, MaxInt)
  else
    Result := S;
end;

function SniffTextKind(const S: string): string;
var
  I: Integer;
  High: Boolean;
begin
  High := False;
  for I := 1 to Length(S) do
  begin
    if S[I] = #0 then
      Exit('binary');
    if Ord(S[I]) >= $80 then
      High := True;
  end;
  if High then
    Exit('utf8');
  Result := 'ascii';
end;

end.
