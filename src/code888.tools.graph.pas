unit code888.tools.graph;

{**
 * tools/graph — 代码图检索接口（K4.5，tools 单模块；只立接口不实现）。
 *
 * `IGraphSearch` 为调用点/被调点/定义点查询的稳定入口形状；当前唯一实现
 * `TNullGraphSearch` 显式不可用（`IsAvailable=False`，`Search` 返 False 并
 * 给出后继指引，不抛异常、不伪造结果）。
 *
 * 后继（不在本刀实现，不虚构能力）：
 *   - 真实图谱（索引/引用边）；
 *   - `gix-status` 线程预算（core git 面）；
 *   - `fsnotify` 增量刷新替代全量扫（core fs 面，worktree 池级锁保持不变）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  IGraphSearch = interface
    ['{8F3A2B1C-4D5E-4F70-A8B9-C0D1E2F30405}']
    { 符号查询；未实现恒返 False（AResults=nil，AErr=后继指引），不抛。 }
    function Search(const AQuery: string; out AResults: TStringArray;
      out AErr: string): Boolean;
    { 图谱是否可用（空实现恒 False）。 }
    function IsAvailable: Boolean;
  end;

{ 空实现单例（显式不可用；调用方以 IsAvailable 门控，零副作用）。 }
function NullGraphSearch: IGraphSearch;

implementation

type
  TNullGraphSearch = class(TInterfacedObject, IGraphSearch)
  public
    function Search(const AQuery: string; out AResults: TStringArray;
      out AErr: string): Boolean;
    function IsAvailable: Boolean;
  end;

function TNullGraphSearch.Search(const AQuery: string;
  out AResults: TStringArray; out AErr: string): Boolean;
begin
  AResults := nil;
  AErr := 'graph search not implemented (K4.5 successor: index + gix-status budget + fsnotify refresh)';
  Result := False;
end;

function TNullGraphSearch.IsAvailable: Boolean;
begin
  Result := False;
end;

var
  GNull: IGraphSearch = nil;

function NullGraphSearch: IGraphSearch;
begin
  if GNull = nil then
    GNull := TNullGraphSearch.Create;
  Result := GNull;
end;

end.
