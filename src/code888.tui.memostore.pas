unit code888.tui.memostore;

{**
 * M-memo store — 备忘录落盘桥（IO 只在此；fail-soft，永不抛向调用方）。
 *
 * 布局：`<home>/memo/<key>/inbox/<id>.json`（写一次）+
 * `…/index.json`（`{"v":1,"ids":[],"pinned":[],"archived":[]}` 派生台账，
 * 缺失/损坏即扫 inbox 重建，复用 session.index 自愈形）。
 * 写经 `WriteAtomic` 原子发布；坏文件 → 空集/False，不崩；
 * 删除走读-比-删（全文 + fnv64 hex 双保险，不一致拒删）。
 * 置顶/归档只改 index（条目文件不动，B1 不可变语义）。
 *
 * 只用 nextpas.core.fs(.path) + json(.builder/.value) + bytes.ops +
 * text.conv + errors/exception（fail-soft 收敛）与 memo 纯面。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.memo;

{ 全量 id 表（index 有效即取；缺失/损坏/超帽即重建后取；全败回空） }
function MemoStoreListIds(const AHome, AKey: string): TStringArray;
{ 单条 JSON（缺档/坏文件/超帽/非法 id → ''） }
function MemoStoreTakeJson(const AHome, AKey, AId: string): string;
{ 落单条（id 非法/载荷超帽/解析不过/id 不对版 → False；原子写） }
function MemoStoreSaveJson(const AHome, AKey, AId, AJson: string): Boolean;
{ 读-比-删（盘上正文与期望全文 + 哈希 hex 双符才删；并同步 index） }
function MemoStoreDeleteChecked(const AHome, AKey, AId, AExpectText,
  AExpectHashHex: string): Boolean;
{ 置顶/归档开关（index 只改对应集；id 非法 → False） }
function MemoStoreSetPinned(const AHome, AKey, AId: string;
  APinned: Boolean): Boolean;
function MemoStoreSetArchived(const AHome, AKey, AId: string;
  AArchived: Boolean): Boolean;
{ 台账直读（测试/合成用；坏即 False + 空集） }
function MemoStoreReadIndex(const AHome, AKey: string; out AIds,
  APinned, AArchived: TStringArray): Boolean;
{ 台账重建（扫 inbox 有效条目，按名升序写回；IO 败回 False） }
function MemoStoreRebuildIndex(const AHome, AKey: string): Boolean;

implementation

uses
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.bytes.ops,
  nextpas.core.text.conv,
  nextpas.core.errors,
  nextpas.core.exception;

function StoreIndexToJson(const AIds, APinned,
  AArchived: TStringArray): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v');
  B.Int(kMemoVersion);
  B.Key('ids');
  B.BeginArray;
  for I := 0 to System.High(AIds) do
    B.Str(AIds[I]);
  B.EndArray;
  B.Key('pinned');
  B.BeginArray;
  for I := 0 to System.High(APinned) do
    B.Str(APinned[I]);
  B.EndArray;
  B.Key('archived');
  B.BeginArray;
  for I := 0 to System.High(AArchived) do
    B.Str(AArchived[I]);
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function StoreStrArrayOf(const AArr: TJsonValue): TStringArray;
var
  I, LK: Integer;
  LElem: TJsonValue;
begin
  Result := nil;
  if not AArr.IsArray then
    Exit;
  LK := 0;
  for I := 0 to Integer(AArr.ArrayLen) - 1 do
  begin
    if LK >= kMemoMaxCount then
      Break;
    LElem := AArr.ArrayGet(I);
    if not LElem.IsStr then
      Continue;
    if LElem.AsStr.ToString = '' then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := LElem.AsStr.ToString;
    Inc(LK);
  end;
end;

function StoreTryIndexFromJson(const AJson: string; out AIds, APinned,
  AArchived: TStringArray): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  AIds := nil;
  APinned := nil;
  AArchived := nil;
  if System.Length(AJson) > kMemoMaxBytes then
    Exit(False);
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit(False);
  Root := Doc.Root;
  if not Root.IsObject then
    Exit(False);
  { ids 为必备（缺失/非数组即整表无效，触发重建）；pin/arch 缺失即空集 }
  if (not Root.ObjectHas('ids')) or (not Root.ObjectGet('ids').IsArray) then
    Exit(False);
  AIds := MemoIdsNormalize(StoreStrArrayOf(Root.ObjectGet('ids')));
  if Root.ObjectHas('pinned') and Root.ObjectGet('pinned').IsArray then
    APinned := MemoIdsNormalize(StoreStrArrayOf(Root.ObjectGet('pinned')));
  if Root.ObjectHas('archived') and Root.ObjectGet('archived').IsArray then
    AArchived := MemoIdsNormalize(
      StoreStrArrayOf(Root.ObjectGet('archived')));
  Result := True;
end;

function StoreScanIds(const AInboxDir: string): TStringArray;
var
  LEntries: TDirEntryArray;
  I, LK: Integer;
  LStem: string;
begin
  { 全量扫描不截断（截断点后移到重建排序后，保证超帽时确定性保留字典序
    前 kMemoMaxCount；扫描侧截断会使保留集随 readdir 顺序漂移） }
  Result := nil;
  LK := 0;
  try
    if not DirectoryExists(AInboxDir) then
      Exit;
    LEntries := ReadDir(AInboxDir);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  for I := 0 to System.High(LEntries) do
  begin
    if LEntries[I].IsDir then
      Continue;
    if System.Length(LEntries[I].Name) <= 5 then
      Continue;
    if System.Copy(LEntries[I].Name,
      System.Length(LEntries[I].Name) - 4, 5) <> '.json' then
      Continue;
    LStem := System.Copy(LEntries[I].Name, 1,
      System.Length(LEntries[I].Name) - 5);
    if not MemoIsValidId(LStem) then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := LStem;
    Inc(LK);
  end;
end;

procedure StoreSortStr(var AArr: TStringArray);
var
  I, J: Integer;
  LTmp: string;
begin
  for I := 1 to System.High(AArr) do
  begin
    LTmp := AArr[I];
    J := I - 1;
    while (J >= 0) and (AArr[J] > LTmp) do
    begin
      AArr[J + 1] := AArr[J];
      Dec(J);
    end;
    AArr[J + 1] := LTmp;
  end;
end;

function StoreIntersect(const AKeep, AUniverse: TStringArray): TStringArray;
var
  I, J, LK: Integer;
  LFound: Boolean;
begin
  Result := nil;
  LK := 0;
  for I := 0 to System.High(AKeep) do
  begin
    LFound := False;
    for J := 0 to System.High(AUniverse) do
      if AUniverse[J] = AKeep[I] then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := AKeep[I];
    Inc(LK);
  end;
end;

function StoreWithout(const AArr: TStringArray;
  const AId: string): TStringArray;
var
  I, LK: Integer;
begin
  Result := nil;
  LK := 0;
  for I := 0 to System.High(AArr) do
  begin
    if AArr[I] = AId then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := AArr[I];
    Inc(LK);
  end;
end;

function MemoStoreReadIndex(const AHome, AKey: string; out AIds,
  APinned, AArchived: TStringArray): Boolean;
var
  LPath, LText: string;
begin
  AIds := nil;
  APinned := nil;
  AArchived := nil;
  LPath := MemoIndexPath(AHome, AKey);
  if LPath = '' then
    Exit(False);
  try
    if not Exists(LPath) then
      Exit(False);
    if FileSize(LPath) > kMemoMaxBytes then
      Exit(False);
    if not TryReadFileText(LPath, LText) then
      Exit(False);
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  Result := StoreTryIndexFromJson(LText, AIds, APinned, AArchived);
end;

function MemoStoreRebuildIndex(const AHome, AKey: string): Boolean;
var
  LInbox, LIndexPath: string;
  LIds, LOldPin, LOldArch, LDummy: TStringArray;
begin
  LInbox := MemoInboxDir(AHome, AKey);
  LIndexPath := MemoIndexPath(AHome, AKey);
  if (LInbox = '') or (LIndexPath = '') then
    Exit(False);
  LIds := StoreScanIds(LInbox);
  StoreSortStr(LIds);
  { 超帽截断保首（排序后截，确定性；正常路径 SaveJson 配额前置，至此恒不超） }
  if System.Length(LIds) > kMemoMaxCount then
    System.SetLength(LIds, kMemoMaxCount);
  { pin/arch 取旧表与存活集交集（删掉的条目不复活标记） }
  if MemoStoreReadIndex(AHome, AKey, LDummy, LOldPin, LOldArch) then
  begin
    LOldPin := StoreIntersect(LOldPin, LIds);
    LOldArch := StoreIntersect(LOldArch, LIds);
  end
  else
  begin
    LOldPin := nil;
    LOldArch := nil;
  end;
  try
    MkdirAll(FsPathDir(LIndexPath));
    WriteAtomic(LIndexPath,
      StringToBytes(StoreIndexToJson(LIds, LOldPin, LOldArch)));
    Result := True;
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
end;

function MemoStoreListIds(const AHome, AKey: string): TStringArray;
var
  LDummyA, LDummyB: TStringArray;
begin
  Result := nil;
  if MemoStoreReadIndex(AHome, AKey, Result, LDummyA, LDummyB) then
    Exit;
  if not MemoStoreRebuildIndex(AHome, AKey) then
    Exit;
  if not MemoStoreReadIndex(AHome, AKey, Result, LDummyA, LDummyB) then
    Result := nil;
end;

function MemoStoreTakeJson(const AHome, AKey, AId: string): string;
var
  LPath: string;
begin
  Result := '';
  LPath := MemoEntryPath(AHome, AKey, AId);
  if LPath = '' then
    Exit;
  try
    if not Exists(LPath) then
      Exit;
    if FileSize(LPath) > kMemoMaxBytes then
      Exit;
    if not TryReadFileText(LPath, Result) then
      Result := '';
  except
    on E: ECore do
      Result := '';
    on E: ENextPasError do
      Result := '';
  end;
end;

function MemoStoreSaveJson(const AHome, AKey, AId, AJson: string): Boolean;
var
  LPath, LDir: string;
  LEntry: TMemoEntry;
  LErr: string;
  LIds, LPin, LArch: TStringArray;
  I: Integer;
  LFound: Boolean;
begin
  LPath := MemoEntryPath(AHome, AKey, AId);
  if (LPath = '') or (AJson = '') then
    Exit(False);
  if System.Length(AJson) > kMemoMaxBytes then
    Exit(False);
  if not TryMemoEntryFromJson(AJson, LEntry, LErr) then
    Exit(False);
  if LEntry.Id <> AId then
    Exit(False);
  { 配额：新 id 且表满 → 拒收（先判后写，不留孤儿文件；老 id 重存放行） }
  try
    if not Exists(LPath) then
    begin
      LIds := MemoStoreListIds(AHome, AKey);
      LFound := False;
      for I := 0 to System.High(LIds) do
        if LIds[I] = AId then
        begin
          LFound := True;
          Break;
        end;
      if (not LFound) and (System.Length(LIds) >= kMemoMaxCount) then
        Exit(False);
    end;
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  try
    LDir := FsPathDir(LPath);
    MkdirAll(LDir);
    WriteAtomic(LPath, StringToBytes(AJson));
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  { 索引追加 id（幂等；失败不回滚条目写，index 可重建） }
  if MemoStoreReadIndex(AHome, AKey, LIds, LPin, LArch) then
  begin
    LFound := False;
    for I := 0 to System.High(LIds) do
      if LIds[I] = AId then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
    begin
      System.SetLength(LIds, System.Length(LIds) + 1);
      LIds[System.High(LIds)] := AId;
      LIds := MemoIdsNormalize(LIds);
      try
        WriteAtomic(MemoIndexPath(AHome, AKey),
          StringToBytes(StoreIndexToJson(LIds, LPin, LArch)));
      except
        on E: ECore do
          ;
        on E: ENextPasError do
          ;
      end;
    end;
  end
  else
    MemoStoreRebuildIndex(AHome, AKey);
  Result := True;
end;

function MemoStoreDeleteChecked(const AHome, AKey, AId, AExpectText,
  AExpectHashHex: string): Boolean;
var
  LPath, LJson: string;
  LEntry: TMemoEntry;
  LErr: string;
  LIds, LPin, LArch: TStringArray;
begin
  LPath := MemoEntryPath(AHome, AKey, AId);
  if LPath = '' then
    Exit(False);
  LJson := MemoStoreTakeJson(AHome, AKey, AId);
  if LJson = '' then
    Exit(False);
  if not TryMemoEntryFromJson(LJson, LEntry, LErr) then
    Exit(False);
  { 双保险：全文 + 哈希 hex 任一不符即拒删（防并发改写） }
  if LEntry.Text <> AExpectText then
    Exit(False);
  if MemoHashHex(LEntry.Hash) <> AExpectHashHex then
    Exit(False);
  try
    Remove(LPath);
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  if MemoStoreReadIndex(AHome, AKey, LIds, LPin, LArch) then
  begin
    { 摘除已删 id（条目文件已删，index 不再引用；pin/arch 同步摘） }
    LIds := StoreWithout(LIds, AId);
    LPin := StoreWithout(LPin, AId);
    LArch := StoreWithout(LArch, AId);
    try
      WriteAtomic(MemoIndexPath(AHome, AKey),
        StringToBytes(StoreIndexToJson(LIds, LPin, LArch)));
    except
      on E: ECore do
        ;
      on E: ENextPasError do
        ;
    end;
  end;
  Result := True;
end;

function MemoStoreSetPinned(const AHome, AKey, AId: string;
  APinned: Boolean): Boolean;
var
  LIds, LPin, LArch, LNew: TStringArray;
  I: Integer;
  LFound: Boolean;
begin
  if not MemoIsValidId(AId) then
    Exit(False);
  if MemoIndexPath(AHome, AKey) = '' then
    Exit(False);
  if not MemoStoreReadIndex(AHome, AKey, LIds, LPin, LArch) then
    if not MemoStoreRebuildIndex(AHome, AKey) then
      Exit(False);
  if not MemoStoreReadIndex(AHome, AKey, LIds, LPin, LArch) then
    Exit(False);
  LFound := False;
  for I := 0 to System.High(LIds) do
    if LIds[I] = AId then
    begin
      LFound := True;
      Break;
    end;
  if not LFound then
    Exit(False);
  if APinned then
  begin
    System.SetLength(LPin, System.Length(LPin) + 1);
    LPin[System.High(LPin)] := AId;
    LPin := MemoIdsNormalize(LPin);
  end
  else
  begin
    LNew := nil;
    for I := 0 to System.High(LPin) do
      if LPin[I] <> AId then
      begin
        System.SetLength(LNew, System.Length(LNew) + 1);
        LNew[System.High(LNew)] := LPin[I];
      end;
    LPin := LNew;
  end;
  try
    WriteAtomic(MemoIndexPath(AHome, AKey),
      StringToBytes(StoreIndexToJson(LIds, LPin, LArch)));
    Result := True;
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
end;

function MemoStoreSetArchived(const AHome, AKey, AId: string;
  AArchived: Boolean): Boolean;
var
  LIds, LPin, LArch, LNew: TStringArray;
  I: Integer;
  LFound: Boolean;
begin
  if not MemoIsValidId(AId) then
    Exit(False);
  if MemoIndexPath(AHome, AKey) = '' then
    Exit(False);
  if not MemoStoreReadIndex(AHome, AKey, LIds, LPin, LArch) then
    if not MemoStoreRebuildIndex(AHome, AKey) then
      Exit(False);
  if not MemoStoreReadIndex(AHome, AKey, LIds, LPin, LArch) then
    Exit(False);
  LFound := False;
  for I := 0 to System.High(LIds) do
    if LIds[I] = AId then
    begin
      LFound := True;
      Break;
    end;
  if not LFound then
    Exit(False);
  if AArchived then
  begin
    System.SetLength(LArch, System.Length(LArch) + 1);
    LArch[System.High(LArch)] := AId;
    LArch := MemoIdsNormalize(LArch);
  end
  else
  begin
    LNew := nil;
    for I := 0 to System.High(LArch) do
      if LArch[I] <> AId then
      begin
        System.SetLength(LNew, System.Length(LNew) + 1);
        LNew[System.High(LNew)] := LArch[I];
      end;
    LArch := LNew;
  end;
  try
    WriteAtomic(MemoIndexPath(AHome, AKey),
      StringToBytes(StoreIndexToJson(LIds, LPin, LArch)));
    Result := True;
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
end;

end.
