unit code888.tui.editor.buffers;

{**
 * editor.buffers — T5.3 多缓冲注册表/标签/LRU（纯数据，零 IO、零渲染）。
 *
 * 每个条目只存路径、内容身份 hash、脏标、LRU 时间与每文件视图态
 * （caret/anchor/top/seg/wrap/coloff/folds）。真正的 `TEditorFile` 由页控
 * 并行持有；本单元只决定「谁在前台、谁被淘汰、状态怎么搬」，便于不渲染
 * 的纯门测。容量固定 kEditorBufferCap（>=10）；淘汰只选干净且最久未用，
 * 全脏时拒绝新开而不是丢编辑。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  kEditorBufferCap = 10;

type
  TEditorBufferViewState = record
    CaretByte: Integer;
    AnchorByte: Integer;                 { -1 = 无选区 }
    TopRow: Integer;
    TopSeg: Integer;
    Wrap: Boolean;
    ColOff: Integer;
    FoldRows: array of Integer;          { collapsed fold header rows }
  end;

  TEditorBufferEntry = record
    Path: string;
    ContentHash: string;
    Dirty: Boolean;
    LastUse: Int64;
    DocVersion: Int64;                   { 每文件编辑版本（切换不丢） }
    View: TEditorBufferViewState;
  end;

  TEditorBufferList = class
  private
    FItems: array of TEditorBufferEntry;
    FActive: Integer;
    function FindIndex(const APath: string): Integer;
    function MakeRoom(ANow: Int64; out AEvictIndex: Integer): Boolean;
  public
    constructor Create;
    procedure Clear;

    function Count: Integer;
    function ActiveIndex: Integer;
    function ActivePath: string;
    function EntryAt(AIndex: Integer): TEditorBufferEntry;
    function Find(const APath: string): Integer;

    { 已存在 → 只激活并 touch（不重复入表）；未存在 → 必要时淘汰 LRU
      干净项后追加并激活。全脏且满 → -1（调用方拒绝新开）。
      AEvictedPath 非空表示调用方需销毁对应 TEditorFile。 }
    function Add(const APath, AContentHash: string; ANow: Int64;
      out AEvictedPath: string): Integer;
    function RemoveAt(AIndex: Integer): Boolean;
    function SwitchTo(AIndex: Integer; ANow: Int64): Boolean;
    function SwitchNext(ANow: Int64): Integer;   { 返回新 active；空表 -1 }
    function SwitchPrev(ANow: Int64): Integer;

    procedure SetDirty(AIndex: Integer; AValue: Boolean);
    procedure SetView(AIndex: Integer; const AView: TEditorBufferViewState);
    procedure SetHash(AIndex: Integer; const AContentHash: string);
    procedure SetDocVersion(AIndex: Integer; AValue: Int64);

    { 全部脏且满 → False；否则 True + AEvictIndex（-1 = 无需淘汰）。 }
    function CanAdd(out AEvictIndex: Integer): Boolean;
  end;

function EditorBufferLabel(const APath: string): string;

implementation

function EditorBufferLabel(const APath: string): string;
var
  LI: Integer;
begin
  for LI := System.Length(APath) downto 1 do
    if (APath[LI] = '/') or (APath[LI] = '\\') then
      Exit(System.Copy(APath, LI + 1, System.Length(APath) - LI));
  Result := APath;
end;

constructor TEditorBufferList.Create;
begin
  inherited Create;
  Clear;
end;

procedure TEditorBufferList.Clear;
begin
  SetLength(FItems, 0);
  FActive := -1;
end;

function TEditorBufferList.Count: Integer;
begin
  Result := System.Length(FItems);
end;

function TEditorBufferList.ActiveIndex: Integer;
begin
  if (FActive >= 0) and (FActive < System.Length(FItems)) then
    Result := FActive
  else
    Result := -1;
end;

function TEditorBufferList.ActivePath: string;
begin
  if ActiveIndex >= 0 then
    Result := FItems[FActive].Path
  else
    Result := '';
end;

function TEditorBufferList.EntryAt(AIndex: Integer): TEditorBufferEntry;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FItems)) then
    Result := FItems[AIndex]
  else
  begin
    Result.Path := '';
    Result.ContentHash := '';
    Result.Dirty := False;
    Result.LastUse := 0;
    Result.DocVersion := 0;
    Result.View.CaretByte := 0;
    Result.View.AnchorByte := -1;
    Result.View.TopRow := 0;
    Result.View.TopSeg := 0;
    Result.View.Wrap := True;
    Result.View.ColOff := 0;
    Result.View.FoldRows := nil;
  end;
end;

function TEditorBufferList.FindIndex(const APath: string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.High(FItems) do
    if FItems[LI].Path = APath then
      Exit(LI);
  Result := -1;
end;

function TEditorBufferList.Find(const APath: string): Integer;
begin
  Result := FindIndex(APath);
end;

function TEditorBufferList.MakeRoom(ANow: Int64;
  out AEvictIndex: Integer): Boolean;
var
  LI, LBest: Integer;
  LOldest: Int64;
begin
  AEvictIndex := -1;
  if System.Length(FItems) < kEditorBufferCap then
    Exit(True);
  LBest := -1;
  LOldest := High(Int64);
  for LI := 0 to System.High(FItems) do
    if (LI <> FActive) and (not FItems[LI].Dirty) and
      (FItems[LI].LastUse < LOldest) then
    begin
      LBest := LI;
      LOldest := FItems[LI].LastUse;
    end;
  if LBest < 0 then
    Exit(False);
  AEvictIndex := LBest;
  Result := True;
end;

function TEditorBufferList.CanAdd(out AEvictIndex: Integer): Boolean;
begin
  Result := MakeRoom(0, AEvictIndex);
end;

function TEditorBufferList.Add(const APath, AContentHash: string;
  ANow: Int64; out AEvictedPath: string): Integer;
var
  LIndex, LEvict: Integer;
  LNew: TEditorBufferEntry;
begin
  AEvictedPath := '';
  LIndex := FindIndex(APath);
  if LIndex >= 0 then
  begin
    FItems[LIndex].LastUse := ANow;
    FActive := LIndex;
    Exit(LIndex);
  end;
  if not MakeRoom(ANow, LEvict) then
    Exit(-1);
  if LEvict >= 0 then
  begin
    AEvictedPath := FItems[LEvict].Path;
    if LEvict < System.High(FItems) then
      for LIndex := LEvict to System.High(FItems) - 1 do
        FItems[LIndex] := FItems[LIndex + 1];
    System.SetLength(FItems, System.Length(FItems) - 1);
    if FActive > LEvict then
      Dec(FActive);
  end;
  LNew.Path := APath;
  LNew.ContentHash := AContentHash;
  LNew.Dirty := False;
  LNew.LastUse := ANow;
  LNew.DocVersion := 0;
  LNew.View.CaretByte := 0;
  LNew.View.AnchorByte := -1;
  LNew.View.TopRow := 0;
  LNew.View.TopSeg := 0;
  LNew.View.Wrap := True;
  LNew.View.ColOff := 0;
  LNew.View.FoldRows := nil;
  LIndex := System.Length(FItems);
  System.SetLength(FItems, LIndex + 1);
  FItems[LIndex] := LNew;
  FActive := LIndex;
  Result := LIndex;
end;

function TEditorBufferList.RemoveAt(AIndex: Integer): Boolean;
var
  LI: Integer;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FItems)) then
    Exit(False);
  if AIndex < System.High(FItems) then
    for LI := AIndex to System.High(FItems) - 1 do
      FItems[LI] := FItems[LI + 1];
  System.SetLength(FItems, System.Length(FItems) - 1);
  if System.Length(FItems) = 0 then
    FActive := -1
  else
  begin
    if FActive > AIndex then
      Dec(FActive)
    else if FActive = AIndex then
    begin
      if AIndex >= System.Length(FItems) then
        FActive := System.Length(FItems) - 1
      else
        FActive := AIndex;
    end;
    if FActive < 0 then
      FActive := 0;
  end;
  Result := True;
end;

function TEditorBufferList.SwitchTo(AIndex: Integer; ANow: Int64): Boolean;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FItems)) then
    Exit(False);
  FActive := AIndex;
  FItems[AIndex].LastUse := ANow;
  Result := True;
end;

function TEditorBufferList.SwitchNext(ANow: Int64): Integer;
begin
  if System.Length(FItems) = 0 then
    Exit(-1);
  FActive := (FActive + 1) mod System.Length(FItems);
  FItems[FActive].LastUse := ANow;
  Result := FActive;
end;

function TEditorBufferList.SwitchPrev(ANow: Int64): Integer;
begin
  if System.Length(FItems) = 0 then
    Exit(-1);
  FActive := (FActive - 1 + System.Length(FItems)) mod System.Length(FItems);
  FItems[FActive].LastUse := ANow;
  Result := FActive;
end;

procedure TEditorBufferList.SetDirty(AIndex: Integer; AValue: Boolean);
begin
  if (AIndex >= 0) and (AIndex < System.Length(FItems)) then
    FItems[AIndex].Dirty := AValue;
end;

procedure TEditorBufferList.SetView(AIndex: Integer;
  const AView: TEditorBufferViewState);
begin
  if (AIndex >= 0) and (AIndex < System.Length(FItems)) then
    FItems[AIndex].View := AView;
end;

procedure TEditorBufferList.SetHash(AIndex: Integer;
  const AContentHash: string);
begin
  if (AIndex >= 0) and (AIndex < System.Length(FItems)) then
    FItems[AIndex].ContentHash := AContentHash;
end;

procedure TEditorBufferList.SetDocVersion(AIndex: Integer; AValue: Int64);
begin
  if (AIndex >= 0) and (AIndex < System.Length(FItems)) then
    FItems[AIndex].DocVersion := AValue;
end;

end.
