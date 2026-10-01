unit code888.tools.fuzzy;

{**
 * tools/fuzzy — 模糊检索独立单元（K4.5，tools 单模块）。
 *
 * 纯函数层（无 IO 可单测）：子序列 matcher + 紧凑度评分 + 点段忽略 +
 * 有界过滤。Grep/Glob 的字面/通配之外第三路：召回拼写漂移与路径片段。
 *
 * 忽略语义与 GlobFiles 点段过滤同源（`FuzzyIsIgnoredPath` 为单源，
 * `tools.search.HasDotSegment` 委托此处，不自研第二实现）。
 * 后台/增量思想最小落地：过滤为 O(条目×filter) 单遍 + 结果帽早停，
 * 2000 条目 filter 见 PERFORMANCE §4.3 COMPLETE_2000 口径（tui 侧门测钉住，
 * 本单元零分配折叠比较，不退化）；`gix-status` 线程预算与 `fsnotify`
 * 增量刷新列为 core git/fs 面后继（见 graph 单元注记），不在本刀实现。
 *
 * 对照 grok-build/opencode（ignore 感知 + matcher + 后台思想，借思路不引代码）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  kFuzzyMaxResults = 100;     { 默认结果上限（与 search kSearchMaxResults 同口径） }
  kFuzzyMaxResultsCap = 1000; { 结果上限钳制（同 search 口径） }
  kFuzzyMaxItems = 2000;      { 单次过滤扫描上限（防大仓爆炸，同 walk 口径） }
  kFuzzyMaxHits = 64;         { 命中缓冲帽（超长 filter 仍判定，仅前 64 记位） }

{ 子序列匹配（空 filter 全匹配；大小写 ASCII 折叠零分配；AHits 为命中字节
  偏移 1 起，缓冲不足仍判交、仅记入能记的位；与 tui slash 同语义不同域，
  命令名域归 slash，路径/候选域归此处）。 }
function FuzzyMatch(const AFilter, AName: string;
  out AHits: array of Integer): Boolean;
{ 紧凑度评分（越小越优：首命中偏移 + 命中间隙和；AHitCount<=0 即 0）。 }
function FuzzyScore(const AHits: array of Integer; AHitCount,
  ANameLen: Integer): Int64;
{ 点段忽略（与 Glob walk 一致：首段点开头或含 '/.' 即忽略，防 .git 爆炸）。 }
function FuzzyIsIgnoredPath(const ARel: string): Boolean;
{ 有界过滤（跳过忽略项；按评分稳定排序，平分保输入序；超帽截断；
  空 filter 即全量非忽略项）。 }
function FuzzyFilter(const AFilter: string; const AItems: array of string;
  AMaxResults: Integer): TStringArray;

implementation

function ClampCap(AMax: Integer): Integer;
begin
  if AMax <= 0 then
    Result := kFuzzyMaxResults
  else if AMax > kFuzzyMaxResultsCap then
    Result := kFuzzyMaxResultsCap
  else
    Result := AMax;
end;

function FuzzyMatch(const AFilter, AName: string;
  out AHits: array of Integer): Boolean;
var
  LI, LJ, LHC: Integer;
begin
  Result := False;
  if System.Length(AFilter) = 0 then
    Exit(True);
  if System.Length(AFilter) > System.Length(AName) then
    Exit(False);
  { 逐候选字节级折叠比较，零分配（与 complete TuiPrefixNorm 同手法） }
  LHC := 0;
  LJ := 1;
  for LI := 1 to System.Length(AFilter) do
  begin
    while (LJ <= System.Length(AName)) and
      (System.UpCase(AFilter[LI]) <> System.UpCase(AName[LJ])) do
      Inc(LJ);
    if LJ > System.Length(AName) then
      Exit(False);
    if LHC < System.Length(AHits) then
      AHits[LHC] := LJ;
    Inc(LHC);
    Inc(LJ);
  end;
  Result := True;
end;

function FuzzyScore(const AHits: array of Integer; AHitCount,
  ANameLen: Integer): Int64;
var
  I, LCapped: Integer;
begin
  Result := 0;
  if AHitCount <= 0 then
    Exit;
  LCapped := AHitCount;
  if LCapped > System.Length(AHits) then
    LCapped := System.Length(AHits);
  if LCapped <= 0 then
    Exit;
  Result := AHits[0];
  for I := 1 to LCapped - 1 do
    Result := Result + (AHits[I] - AHits[I - 1] - 1);
  if ANameLen < 0 then
    Result := Result + 0; { 占位：长度暂不参评，接口预留 }
end;

function FuzzyIsIgnoredPath(const ARel: string): Boolean;
begin
  { T3 点段单源：'/. ' 与 '\.' 均视为点段（含 Windows 分隔符）；首段点开头同理。 }
  Result := (ARel <> '') and
    ((ARel[1] = '.') or (System.Pos('/.', ARel) > 0) or (System.Pos('\.', ARel) > 0));
end;

function FuzzyFilter(const AFilter: string; const AItems: array of string;
  AMaxResults: Integer): TStringArray;
var
  LCap, LScan, I, J, LCount: Integer;
  LHits: array[0..kFuzzyMaxHits - 1] of Integer;
  LIdx: array of Integer;
  LScores: array of Int64;
  LHitN: Integer;
  LTmp: Integer;
  LTmpScore: Int64;
begin
  Result := nil;
  LCap := ClampCap(AMaxResults);
  LScan := System.Length(AItems);
  if LScan > kFuzzyMaxItems then
    LScan := kFuzzyMaxItems;
  SetLength(LIdx, LScan);
  SetLength(LScores, LScan);
  LCount := 0;
  for I := 0 to LScan - 1 do
  begin
    if FuzzyIsIgnoredPath(AItems[I]) then
      Continue;
    if not FuzzyMatch(AFilter, AItems[I], LHits) then
      Continue;
    LHitN := System.Length(AFilter);
    if LHitN > kFuzzyMaxHits then
      LHitN := kFuzzyMaxHits;
    LIdx[LCount] := I;
    LScores[LCount] := FuzzyScore(LHits, LHitN, System.Length(AItems[I]));
    Inc(LCount);
  end;
  { 稳定插入排序（n≤2000；平分保输入序；评分小者前） }
  for I := 1 to LCount - 1 do
  begin
    LTmp := LIdx[I];
    LTmpScore := LScores[I];
    J := I - 1;
    while (J >= 0) and (LScores[J] > LTmpScore) do
    begin
      LIdx[J + 1] := LIdx[J];
      LScores[J + 1] := LScores[J];
      Dec(J);
    end;
    LIdx[J + 1] := LTmp;
    LScores[J + 1] := LTmpScore;
  end;
  if LCount > LCap then
    LCount := LCap;
  SetLength(Result, LCount);
  for I := 0 to LCount - 1 do
    Result[I] := AItems[LIdx[I]];
end;

end.
