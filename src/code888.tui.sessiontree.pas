{ SESSION-TREE.md §3-§6 纯函数树模型：短名/截断/状态/排序/过滤/行文。
  只读 meta，不扫目录，不持 Session；列表数据源走
  ISnapshotPort.ListRecent（调用方注入），本单元零 I/O。 }
unit code888.tui.sessiontree;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.compare,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  code888.session.core,
  code888.tui.scrollback.types;

type
  { SESSION-TREE.md §5 四档：工作/空闲/未加载/失败 }
  TTreeSessionState = (tssWorking, tssIdle, tssUnloaded, tssFailed);

  TTreeSession = record
    Id: string;
    Title: string;
    Summary1: string;
    Summary2: string;
    State: TTreeSessionState;
    UpdatedAt: string;
  end;
  TTreeSessionArray = array of TTreeSession;

  TTreeProject = record
    Key: string;
    ShortName: string;
    Count: Integer;
    Collapsed: Boolean;
  end;

  { 桥接输入：调用方按 meta 逐项供给展示字段（首/末 user 原文、显示时间、
    工具状态、轮数、是否已加载）；本函数只做映射组装 + TreeSort，不 I/O。
    Loaded 由调用方判定（当前会话 / 已打开集合）；非当前一律按 rsDone 即空闲，
    未加载由 Loaded=False 导出；ACurrentRun 只作用于 ACurrentId。 }
  TTreeSessionSource = record
    Meta: TSessionMeta;
    FirstUser, LastUser, DisplayTime, ToolState: string;
    Rounds: Integer;
    Loaded: Boolean;
  end;

const
  { 标题 seed 72 字（session/CONTRACT.md §6.3），摘要同口径；
    视图另按 24 格做显示宽截断，本单元只守字符数不断行。 }
  kTreeTitleChars = 72;
  kTreeSummaryChars = 72;

{ IdentityRoot 取 basename（''/尾部分隔符已处理，缺失回 ''）。 }
function TreeShortName(const AIdentityRoot: string): string;
{ UTF-8 字符数截断，超长加 …（非法序列处止，不抛）。 }
function TreeTruncate(const S: string; AMaxChars: Integer): string;
{ 未加载 → tssUnloaded；rsFailed → tssFailed；rsActive → tssWorking；
  其余 → tssIdle。 }
function TreeState(ALoaded: Boolean; ARun: TReqSpanState): TTreeSessionState;
{ 排序档：工作/失败=0，空闲=1，未加载=2。 }
function TreeRank(AState: TTreeSessionState): Integer;
{ 稳定排序：档升序，同档 UpdatedAt（ISO）降序。 }
procedure TreeSort(var A: TTreeSessionArray);
{ 子串过滤（标题+摘要1+摘要2，大小写无关）；空串全回。 }
function TreeFilter(const A: TTreeSessionArray;
  const Q: string): TTreeSessionArray;
{ meta.Title 优先，空取首条 user 72 字，缺失回退 id。 }
function TreeTitle(const AMeta: TSessionMeta; const AFirstUser: string): string;
{ 摘要2组装：'时间 · N轮 · 工具状态'。 }
function TreeSummary2(const ADisplayTime: string; ARounds: Integer;
  const AToolState: string): string;
{ 项目行文：'▼ 短名 ·N' / '▶ 短名 ·N'。 }
function TreeProjectHeader(const AShortName: string; ACount: Integer;
  ACollapsed: Boolean): string;
{ 项目行体（去箭头，供视图分样式绘制箭头与名）：'短名 ·N'。 }
function TreeProjectBody(const AShortName: string; ACount: Integer): string;
{ 桥接：Sources 按位映射为 TTreeSession（标题/摘要/状态）后 TreeSort；
  调用方供给展示字段，数据源走 ISnapshotPort.ListRecent（调用方注入）。 }
function TreeBuildSessions(const ACurrentId: string;
  ACurrentRun: TReqSpanState;
  const ASources: array of TTreeSessionSource): TTreeSessionArray;

implementation

function TreeShortName(const AIdentityRoot: string): string;
var
  S: string;
  P: Integer;
begin
  S := AIdentityRoot;
  while (S <> '') and ((S[Length(S)] = '/') or (S[Length(S)] = '\')) do
    Delete(S, Length(S), 1);
  if S = '' then
    Exit('');
  P := LastDelimiter('/\', S);
  if P <= 0 then
    Exit(S);
  Result := Copy(S, P + 1, Length(S) - P);
end;

function TreeTruncate(const S: string; AMaxChars: Integer): string;
var
  LPos, LCount: Integer;
  LDec: TUTF8DecodeResult;
  LBytes: SizeUInt;
begin
  if AMaxChars <= 0 then
    Exit('');
  LBytes := SizeUInt(Length(S));
  if LBytes = 0 then
    Exit('');
  LPos := 0;
  LCount := 0;
  while (SizeUInt(LPos) < LBytes) and (LCount < AMaxChars) do
  begin
    LDec := UTF8Decode(@S[1 + LPos], LBytes - SizeUInt(LPos));
    if LDec.ByteLen = 0 then
      Break;
    Inc(LPos, LDec.ByteLen);
    Inc(LCount);
  end;
  if SizeUInt(LPos) >= LBytes then
    Exit(S);
  Result := Copy(S, 1, LPos) + '…';
end;

function TreeState(ALoaded: Boolean; ARun: TReqSpanState): TTreeSessionState;
begin
  if not ALoaded then
    Exit(tssUnloaded);
  case ARun of
    rsFailed: Exit(tssFailed);
    rsActive: Exit(tssWorking);
  else
    Exit(tssIdle);
  end;
end;

function TreeRank(AState: TTreeSessionState): Integer;
begin
  case AState of
    tssWorking, tssFailed: Exit(0);
    tssIdle: Exit(1);
  else
    Exit(2);
  end;
end;

procedure TreeSort(var A: TTreeSessionArray);
var
  I, J: Integer;
  T: TTreeSession;

  function Before(const L, R: TTreeSession): Boolean;
  var
    RL, RR: Integer;
  begin
    RL := TreeRank(L.State);
    RR := TreeRank(R.State);
    if RL <> RR then
      Exit(RL < RR);
    Result := L.UpdatedAt > R.UpdatedAt;
  end;

begin
  for I := 1 to System.High(A) do
  begin
    T := A[I];
    J := I - 1;
    while (J >= 0) and Before(T, A[J]) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := T;
  end;
end;

function TreeFilter(const A: TTreeSessionArray;
  const Q: string): TTreeSessionArray;
var
  I, N: Integer;
begin
  Result := nil;
  if Q = '' then
  begin
    Result := Copy(A, 0, System.Length(A));
    Exit;
  end;
  N := 0;
  SetLength(Result, System.Length(A));
  for I := 0 to System.High(A) do
    if TextContainsI(A[I].Title, Q) or TextContainsI(A[I].Summary1, Q) or
      TextContainsI(A[I].Summary2, Q) then
    begin
      Result[N] := A[I];
      Inc(N);
    end;
  SetLength(Result, N);
end;

function TreeTitle(const AMeta: TSessionMeta; const AFirstUser: string): string;
begin
  if AMeta.Title <> '' then
    Exit(AMeta.Title);
  if AFirstUser <> '' then
    Exit(TreeTruncate(AFirstUser, kTreeTitleChars));
  Result := AMeta.Id;
end;

function TreeSummary2(const ADisplayTime: string; ARounds: Integer;
  const AToolState: string): string;
begin
  Result := ADisplayTime + ' · ' + IntToStr(ARounds) + '轮 · ' + AToolState;
end;

function TreeProjectHeader(const AShortName: string; ACount: Integer;
  ACollapsed: Boolean): string;
begin
  if ACollapsed then
    Result := '▶ ' + TreeProjectBody(AShortName, ACount)
  else
    Result := '▼ ' + TreeProjectBody(AShortName, ACount);
end;

function TreeProjectBody(const AShortName: string; ACount: Integer): string;
begin
  Result := AShortName + ' ·' + IntToStr(ACount);
end;

function TreeBuildSessions(const ACurrentId: string;
  ACurrentRun: TReqSpanState;
  const ASources: array of TTreeSessionSource): TTreeSessionArray;
var
  I: Integer;
  LRun: TReqSpanState;
begin
  Result := nil;
  SetLength(Result, System.Length(ASources));
  for I := 0 to System.High(ASources) do
  begin
    if ASources[I].Meta.Id = ACurrentId then
      LRun := ACurrentRun
    else
      LRun := rsDone;
    Result[I].Id := ASources[I].Meta.Id;
    Result[I].Title := TreeTitle(ASources[I].Meta, ASources[I].FirstUser);
    if ASources[I].LastUser <> '' then
      Result[I].Summary1 := TreeTruncate(ASources[I].LastUser, kTreeSummaryChars)
    else
      Result[I].Summary1 := '';
    Result[I].Summary2 := TreeSummary2(ASources[I].DisplayTime,
      ASources[I].Rounds, ASources[I].ToolState);
    Result[I].State := TreeState(ASources[I].Loaded, LRun);
    Result[I].UpdatedAt := ASources[I].Meta.UpdatedAt;
  end;
  TreeSort(Result);
end;

end.
