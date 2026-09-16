unit code888.tui.session.mermaid;

{**
 * mermaid 折叠键纯函数单源（session 瘦身第三刀）。
 * const 开放数组零拷贝只读；切换返回新数组，调用方整体赋值；
 * 无资源持有，坏参收敛（空源原样返回）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

{ 源是否已在折叠键集中；空源调用方守卫。 }
function TuiMermaidFoldContains(const AKeys: array of string;
  const ASource: string): Boolean;
{ 折叠切换：源 ∈ 集 → 剔除首个（展开），否则追加（折叠）；
  空源原样返回拷贝。调用方整体赋回并注入 model 重投影。 }
function TuiMermaidFoldToggled(const AKeys: array of string;
  const ASource: string): TStringArray;

implementation

function TuiMermaidFoldToggled(const AKeys: array of string;
  const ASource: string): TStringArray;
var
  I, N, W: Integer;
  LSkipped: Boolean;
begin
  Result := nil;
  if ASource = '' then
  begin
    System.SetLength(Result, System.Length(AKeys));
    for I := 0 to System.Length(AKeys) - 1 do
      Result[I] := AKeys[I];
    Exit;
  end;
  if TuiMermaidFoldContains(AKeys, ASource) then
  begin
    { 剔除首个命中（与旧持有者 Delete+Break 同语义），保序。 }
    System.SetLength(Result, System.Length(AKeys) - 1);
    LSkipped := False;
    W := 0;
    for I := 0 to System.Length(AKeys) - 1 do
      if (not LSkipped) and (AKeys[I] = ASource) then
        LSkipped := True
      else
      begin
        Result[W] := AKeys[I];
        Inc(W);
      end;
    N := W;
    System.SetLength(Result, N);
  end
  else
  begin
    System.SetLength(Result, System.Length(AKeys) + 1);
    for I := 0 to System.Length(AKeys) - 1 do
      Result[I] := AKeys[I];
    Result[System.Length(AKeys)] := ASource;
  end;
end;

function TuiMermaidFoldContains(const AKeys: array of string;
  const ASource: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(AKeys) - 1 do
    if AKeys[I] = ASource then
      Exit(True);
  Result := False;
end;

end.