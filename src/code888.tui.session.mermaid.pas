unit code888.tui.session.mermaid;

{**
 * mermaid 折叠键纯查询（session 剥离）。
 * const 开放数组零拷贝只读；变更仍由会话持有者执行。
 *}

{$mode objfpc}{$H+}

interface

{ 源是否已在折叠键集中；空源调用方守卫。 }
function TuiMermaidFoldContains(const AKeys: array of string;
  const ASource: string): Boolean;

implementation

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