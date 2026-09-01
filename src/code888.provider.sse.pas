unit code888.provider.sse;
{**
 * SSE 客户端帧解析（Phase 2）：从完整 body 文本抽 data 载荷。
 * P9 反哺：解析本体移入 core（nextpas.core.http.sse.ParseSSE），
 * 本单元为薄包装（data 提取 + [DONE] 过滤语义不变）。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.http.sse,
  nextpas.core.text.conv;

type
  TSSEDataArray = array of string;

{ 解析 text/event-stream 文本：收集每帧 data: 行（多行 data 用 \n 拼接）。
  忽略 event:/id:/comment；data: [DONE] 不入结果（调用方可识别结束）。 }
function ParseSSEDataPayloads(const Body: string): TSSEDataArray;
function IsSSEDonePayload(const Data: string): Boolean;

implementation

function IsSSEDonePayload(const Data: string): Boolean;
begin
  Result := Trim(Data) = '[DONE]';
end;

function ParseSSEDataPayloads(const Body: string): TSSEDataArray;
var
  Evs: TSSEventArray;
  I, N: Integer;
begin
  Result := nil;
  Evs := ParseSSE(Body);
  N := 0;
  for I := 0 to High(Evs) do
    if not IsSSEDonePayload(Evs[I].Data) then
    begin
      if N = Length(Result) then
        if Length(Result) = 0 then SetLength(Result, 8) else SetLength(Result, Length(Result) * 2);
      Result[N] := Evs[I].Data;
      Inc(N);
    end;
  SetLength(Result, N);
end;

end.
