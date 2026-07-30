unit code888.provider.sse;
{**
 * SSE 客户端帧解析（Phase 2）：从完整 body 文本抽 data 载荷。
 * core 仅有服务端 StartSSE；读端在 provider 内（见 core-http-gap）。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

type
  TSSEDataArray = array of string;

{ 解析 text/event-stream 文本：收集每帧 data: 行（多行 data 用 \n 拼接）。
  忽略 event:/id:/comment；data: [DONE] 不入结果（调用方可识别结束）。 }
function ParseSSEDataPayloads(const Body: string): TSSEDataArray;
function IsSSEDonePayload(const Data: string): Boolean;

implementation

function TrimSSE(const S: string): string;
var
  L, R: Integer;
begin
  L := 1;
  R := Length(S);
  while (L <= R) and (S[L] <= ' ') do
    Inc(L);
  while (R >= L) and (S[R] <= ' ') do
    Dec(R);
  if R < L then
    Result := ''
  else
    Result := Copy(S, L, R - L + 1);
end;

function IsSSEDonePayload(const Data: string): Boolean;
begin
  Result := TrimSSE(Data) = '[DONE]';
end;

function ParseSSEDataPayloads(const Body: string): TSSEDataArray;
var
  I, Start, N: Integer;
  Line, AccData: string;
  C: Char;
  Flush: Boolean;

  procedure EmitAcc;
  begin
    if AccData = '' then
      Exit;
    if IsSSEDonePayload(AccData) then
    begin
      AccData := '';
      Exit;
    end;
    SetLength(Result, N + 1);
    Result[N] := AccData;
    Inc(N);
    AccData := '';
  end;

begin
  Result := nil;
  N := 0;
  AccData := '';
  Start := 1;
  I := 1;
  while I <= Length(Body) + 1 do
  begin
    Flush := (I > Length(Body));
    if not Flush then
    begin
      C := Body[I];
      if (C <> #10) and (C <> #13) then
      begin
        Inc(I);
        Continue;
      end;
    end;
    if I > Start then
      Line := Copy(Body, Start, I - Start)
    else
      Line := '';
    { strip CR }
    if (Length(Line) > 0) and (Line[Length(Line)] = #13) then
      SetLength(Line, Length(Line) - 1);

    if Line = '' then
      EmitAcc
    else if (Length(Line) >= 5) and (Copy(Line, 1, 5) = 'data:') then
    begin
      if AccData <> '' then
        AccData := AccData + #10;
      AccData := AccData + Copy(Line, 6, Length(Line) - 5);
      { trim one leading space after data: }
      if (Length(AccData) > 0) and (AccData[1] = ' ') then
        AccData := Copy(AccData, 2, Length(AccData) - 1);
    end;
    { event:/id:/:comment ignored }

    if Flush then
    begin
      EmitAcc;
      Break;
    end;
    if (I <= Length(Body)) and (Body[I] = #13) and (I + 1 <= Length(Body)) and
      (Body[I + 1] = #10) then
      Inc(I);
    Inc(I);
    Start := I;
  end;
end;

end.
