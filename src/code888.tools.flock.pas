unit code888.tools.flock;

{**
 * tools 文件路径锁（E3 文件 lane 路径互斥面）。
 * 同路径串行：同规范路径同时只一个持有者；不同路径互不干扰。
 * 写独占：写持有者等待在途读排空（FIFO 内写优先，防写饿死）；
 * 读共享：无写等待/持有时多读并发。
 * 按路径 FIFO 排队：同路径后到者排队等广播；取消/超时具名退出无残留。
 * 纯 tools-impl 叶协作（仅 base 中性类型 + core facade）；
 * 无 IO、无线程创建；锁序恒为条目锁 → 表锁（与门叶锁同级，不回调上层）。
 * 对照 grok-build file_operation_lock（借按路径 FIFO + 写优先防饿死；
 * 其独占为写互斥，本单元读共享写独占更进一步）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.intf,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types;

type
  { 路径锁模式：读共享 / 写独占 }
  TPathLockMode = (plmRead, plmWrite);

  { 路径锁裁决：持有 / 排队（调用方决定等或退） / 拒绝（表满等） }
  TPathLockDecision = (pldHold, pldQueue, pldReject);

const
  { 路径表上限（不同路径条目帽；超帽具名拒绝，不无界增长） }
  kPathLockMaxEntries = 1024;
  { 同路径等待者上限（超帽具名拒绝，不无界排队） }
  kPathLockMaxWaiters = 64;
  { 等待节拍 20ms（Leave 广播即时唤醒；取消/超时按节拍收敛，与门同值） }
  kPathLockSliceNs = 20000000;

type
  { 单路径条目（表锁守卫；等待者计数 + 写等待标志 + 持有计数） }
  PPathLockEntry = ^TPathLockEntry;
  TPathLockEntry = record
    Path: string;
    Readers: Integer;
    Writer: Boolean;
    WriteWaiters: Integer;
    Waiters: Integer;
  end;

  { 路径锁表（拥有全部条目；mutex + condvar；不持 session） }
  TPathLockTable = class
  private
    FMu: INativeMutex;
    FCond: ICondVar;
    FEntries: array of TPathLockEntry;
    function FindLocked(const APath: string): Integer;
    function LockedCompatible(AIndex: Integer; AMode: TPathLockMode): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { 规范化（去尾斜杠；空=根标记，原样返回由调用方校验） }
    function NormalizePath(const APath: string): string;
    { 非阻塞试取：可持有即占位返回 hold；否则 queue/reject，不改计数 }
    function TryAcquire(const APath: string; AMode: TPathLockMode;
      out AReason: string): TPathLockDecision;
    { 阻塞准入：ATimeoutMs<0=无限；ACancel=nil=不可取消。
      返回 hold=已占位（调用方须 Release）；reject=具名原因
      （路径表满/等待者满/超时/取消），无计数残留。 }
    function Acquire(const APath: string; AMode: TPathLockMode;
      ATimeoutMs: Int64; ACancel: ICancellationToken;
      out AReason: string): TPathLockDecision;
    procedure Release(const APath: string; AMode: TPathLockMode);
    procedure Snapshot(out AEntries, AWaiters: Integer);
  end;

  { 文件 lane 路径提取（E3 turn 接线用；tools-base 叶纯函数）：
    单路径工具取 `path`；ApplyPatch 取首个目标（多目标只锁首个，
    余量由串行 turn 覆盖，便当版语义冻结）；无路径工具返回 ''（不锁）。
    输入须为已解析对象；异型/缺失=''''。 }
  TPathExtractKind = (pekNone, pekSingle, pekPatchFirst);

function PathExtractKindOf(const AToolName: string): TPathExtractKind;
function PathExtractSingle(const AInput: TJsonValue): string;
function PathExtractPatchFirst(const AInput: TJsonValue): string;

{ 进程共享默认表（文件 lane 跨会话同路径互斥须全局；测试自建实例隔离） }
function SharedPathLockTable: TPathLockTable;

{ 工具归锁模式：写类工具（WriteFile/ApplyPatch）独占，其余共享。
  名判定（稳于 schema）；未知名按 AIsWrite 回落。 }
function PathLockModeOf(const AToolName: string; AIsWrite: Boolean): TPathLockMode;

implementation

uses
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.time;

{ 首个 +++ 路径（纯字符串扫描：'+++ b/x' → 'x'；'+++ x' → 'x'；
  '/dev/null'/NUL 视为无路径 ''（与 patch.IsDevNull 单源同义，大小写不敏感）；无则 ''） }
function PatchFirstPath(const APatch: string): string;
var
  I, J, LStart, LEnd: Integer;
  Line, P: string;
begin
  Result := '';
  I := 1;
  while I <= Length(APatch) do
  begin
    LStart := I;
    while (I <= Length(APatch)) and (APatch[I] <> #10) do
      Inc(I);
    LEnd := I;
    if (LEnd > LStart) and (APatch[LEnd - 1] = #13) then
      Dec(LEnd);
    Line := Copy(APatch, LStart, LEnd - LStart);
    if I <= Length(APatch) then
      Inc(I);
    if (Length(Line) < 5) or (Copy(Line, 1, 4) <> '+++ ') then
      Continue;
    P := Trim(Copy(Line, 5, Length(Line) - 4));
    { 去制表符后缀（'+++ b/x\t...' 取首段） }
    J := Pos(#9, P);
    if J > 0 then
      P := Trim(Copy(P, 1, J - 1));
    if (P = '/dev/null') or (P = 'dev/null') or (LowerCase(Trim(P)) = 'nul') then
      Continue;
    if (Length(P) > 2) and (P[1] = 'b') and (P[2] = '/') then
      P := Copy(P, 3, Length(P) - 2);
    if P <> '' then
      Exit(P);
  end;
end;

function PathLockModeOf(const AToolName: string; AIsWrite: Boolean): TPathLockMode;
var
  LName: string;
begin
  LName := LowerCase(Trim(AToolName));
  if (LName = 'writefile') or (LName = 'applypatch') then
    Exit(plmWrite);
  if AIsWrite then
    Exit(plmWrite);
  Result := plmRead;
end;

function PathExtractKindOf(const AToolName: string): TPathExtractKind;
var
  LName: string;
begin
  LName := LowerCase(Trim(AToolName));
  if (LName = 'readfile') or (LName = 'writefile') or (LName = 'listdir') or
    (LName = 'lsp') or (LName = 'lspdiagnostics') or (LName = 'skill') then
    Exit(pekSingle);
  if LName = 'applypatch' then
    Exit(pekPatchFirst);
  Result := pekNone;
end;

function PathExtractSingle(const AInput: TJsonValue): string;
var
  V: TJsonValue;
begin
  Result := '';
  if not AInput.IsValid then
    Exit;
  if AInput.Kind <> jnkObject then
    Exit;
  V := AInput.ObjectGet('path');
  if (not V.IsValid) or (V.Kind <> jnkString) then
    Exit;
  Result := Trim(V.AsStr.ToString);
end;

function PathExtractPatchFirst(const AInput: TJsonValue): string;
var
  V: TJsonValue;
begin
  Result := '';
  if not AInput.IsValid then
    Exit;
  if AInput.Kind <> jnkObject then
    Exit;
  V := AInput.ObjectGet('patch');
  if (not V.IsValid) or (V.Kind <> jnkString) then
    Exit;
  Result := PatchFirstPath(V.AsStr.ToString);
end;

constructor TPathLockTable.Create;
begin
  inherited Create;
  FMu := Mutex;
  FCond := CondVar;
end;

destructor TPathLockTable.Destroy;
begin
  FCond := nil;
  FMu := nil;
  inherited Destroy;
end;

function TPathLockTable.NormalizePath(const APath: string): string;
var
  L: Integer;
  S: string;
begin
  { T3 路径单源：比较键经 ToSlash 统一分隔符（含 Windows 反斜杠），尾斜杠剥除；
    a/../b 与 ./x 经 core PathNormalize 归一。
    快径（锁快径零归一开销）：无反斜杠、无点段（`/.`）、无双斜杠、非 `./` 开头、
    非 `/.` 结尾、非 `.`/`..` 时沿用旧词法（trim + 去尾 `/`），输出与旧实现逐字节一致；
    余下走全归一。方向安全：快径只跳过恒等变换。 }
  S := Trim(APath);
  if (S <> '') and (S <> '.') and (S <> '..') and
     (System.Pos('\', S) = 0) and (System.Pos('/.', S) = 0) and
     (System.Pos('//', S) = 0) and
     ((Length(S) < 2) or (Copy(S, 1, 2) <> './')) and
     ((Length(S) < 2) or (Copy(S, Length(S) - 1, 2) <> '/.')) then
  begin
    Result := S;
  end
  else
    Result := PathToSlash(PathNormalize(S));
  L := Length(Result);
  while (L > 1) and (Result[L] = '/') do
    Dec(L);
  SetLength(Result, L);
end;

function TPathLockTable.FindLocked(const APath: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FEntries) do
    if FEntries[I].Path = APath then
      Exit(I);
end;

function TPathLockTable.LockedCompatible(AIndex: Integer;
  AMode: TPathLockMode): Boolean;
begin
  if AMode = plmRead then
    { 读兼容：无写持有且无写等待（写优先，防写饿死） }
    Result := (not FEntries[AIndex].Writer) and
      (FEntries[AIndex].WriteWaiters = 0)
  else
    { 写兼容：无读者无写者 }
    Result := (not FEntries[AIndex].Writer) and
      (FEntries[AIndex].Readers = 0);
end;

function TPathLockTable.TryAcquire(const APath: string;
  AMode: TPathLockMode; out AReason: string): TPathLockDecision;
var
  NPath: string;
  Idx: Integer;
begin
  AReason := '';
  NPath := NormalizePath(APath);
  if NPath = '' then
  begin
    AReason := 'path lock: empty path';
    Exit(pldReject);
  end;
  FMu.Acquire;
  try
    Idx := FindLocked(NPath);
    if Idx < 0 then
    begin
      if Length(FEntries) >= kPathLockMaxEntries then
      begin
        AReason := 'path lock table full: ' + NPath;
        Exit(pldReject);
      end;
      SetLength(FEntries, Length(FEntries) + 1);
      Idx := High(FEntries);
      FEntries[Idx].Path := NPath;
      FEntries[Idx].Readers := 0;
      FEntries[Idx].Writer := False;
      FEntries[Idx].WriteWaiters := 0;
      FEntries[Idx].Waiters := 0;
    end;
    if FEntries[Idx].Waiters > 0 then
    begin
      if FEntries[Idx].Waiters >= kPathLockMaxWaiters then
      begin
        AReason := 'path lock waiters full: ' + NPath;
        Exit(pldReject);
      end;
      Exit(pldQueue);
    end;
    if not LockedCompatible(Idx, AMode) then
      Exit(pldQueue);
    if AMode = plmRead then
      Inc(FEntries[Idx].Readers)
    else
      FEntries[Idx].Writer := True;
    Result := pldHold;
  finally
    FMu.Release;
  end;
end;

function TPathLockTable.Acquire(const APath: string;
  AMode: TPathLockMode; ATimeoutMs: Int64; ACancel: ICancellationToken;
  out AReason: string): TPathLockDecision;
var
  NPath: string;
  Idx: Integer;
  StartTick: UInt64;
  IsWrite: Boolean;
begin
  AReason := '';
  NPath := NormalizePath(APath);
  if NPath = '' then
  begin
    AReason := 'path lock: empty path';
    Exit(pldReject);
  end;
  IsWrite := AMode = plmWrite;
  FMu.Acquire;
  try
    Idx := FindLocked(NPath);
    if Idx < 0 then
    begin
      if Length(FEntries) >= kPathLockMaxEntries then
      begin
        AReason := 'path lock table full: ' + NPath;
        Exit(pldReject);
      end;
      SetLength(FEntries, Length(FEntries) + 1);
      Idx := High(FEntries);
      FEntries[Idx].Path := NPath;
      FEntries[Idx].Readers := 0;
      FEntries[Idx].Writer := False;
      FEntries[Idx].WriteWaiters := 0;
      FEntries[Idx].Waiters := 0;
    end;
    { 免排队快径：无人等待且兼容，直接占位 }
    if (FEntries[Idx].Waiters = 0) and LockedCompatible(Idx, AMode) then
    begin
      if IsWrite then
        FEntries[Idx].Writer := True
      else
        Inc(FEntries[Idx].Readers);
      Exit(pldHold);
    end;
    if FEntries[Idx].Waiters >= kPathLockMaxWaiters then
    begin
      AReason := 'path lock waiters full: ' + NPath;
      Exit(pldReject);
    end;
    Inc(FEntries[Idx].Waiters);
    if IsWrite then
      Inc(FEntries[Idx].WriteWaiters);
    try
      StartTick := GetTickCount64;
      while True do
      begin
        if (ACancel <> nil) and ACancel.IsCancelled then
        begin
          AReason := 'path lock cancelled while queued: ' + NPath;
          Break;
        end;
        if (ATimeoutMs >= 0) and
          (GetTickCount64 - StartTick >= UInt64(ATimeoutMs)) then
        begin
          AReason := 'path lock queue timeout: ' + NPath;
          Break;
        end;
        { FIFO 头：条目等待者须按序，本线程为头且兼容才持有。
          简化 FIFO：等待者按唤醒重查，写优先由 LockedCompatible 保证
          （读遇写等待不兼容，写排空即进）。 }
        if LockedCompatible(Idx, AMode) and (FEntries[Idx].Waiters > 0) then
        begin
          Dec(FEntries[Idx].Waiters);
          if IsWrite then
            Dec(FEntries[Idx].WriteWaiters);
          if IsWrite then
            FEntries[Idx].Writer := True
          else
            Inc(FEntries[Idx].Readers);
          Exit(pldHold);
        end;
        FCond.WaitTimeout(FMu, kPathLockSliceNs);
        { 条目可能被 Release 删：重查下标 }
        Idx := FindLocked(NPath);
        if Idx < 0 then
        begin
          AReason := 'path lock entry gone: ' + NPath;
          Break;
        end;
      end;
      Dec(FEntries[Idx].Waiters);
      if IsWrite then
        Dec(FEntries[Idx].WriteWaiters);
      FCond.Broadcast;
      Result := pldReject;
    except
      Dec(FEntries[Idx].Waiters);
      if IsWrite then
        Dec(FEntries[Idx].WriteWaiters);
      FCond.Broadcast;
      raise;
    end;
  finally
    FMu.Release;
  end;
end;

procedure TPathLockTable.Release(const APath: string; AMode: TPathLockMode);
var
  NPath: string;
  Idx, I: Integer;
begin
  NPath := NormalizePath(APath);
  if NPath = '' then
    Exit;
  FMu.Acquire;
  try
    Idx := FindLocked(NPath);
    if Idx < 0 then
      Exit;
    if AMode = plmWrite then
      FEntries[Idx].Writer := False
    else
    begin
      Dec(FEntries[Idx].Readers);
      if FEntries[Idx].Readers < 0 then
        FEntries[Idx].Readers := 0;
    end;
    { 空条目回收（无持有无等待才删，防表无界增长） }
    if (not FEntries[Idx].Writer) and (FEntries[Idx].Readers = 0) and
      (FEntries[Idx].Waiters = 0) then
    begin
      for I := Idx to High(FEntries) - 1 do
        FEntries[I] := FEntries[I + 1];
      SetLength(FEntries, High(FEntries));
    end;
    FCond.Broadcast;
  finally
    FMu.Release;
  end;
end;

procedure TPathLockTable.Snapshot(out AEntries, AWaiters: Integer);
var
  I: Integer;
begin
  FMu.Acquire;
  try
    AEntries := Length(FEntries);
    AWaiters := 0;
    for I := 0 to High(FEntries) do
      Inc(AWaiters, FEntries[I].Waiters);
  finally
    FMu.Release;
  end;
end;

var
  GSharedTable: TPathLockTable = nil;

function SharedPathLockTable: TPathLockTable;
begin
  Result := GSharedTable;
end;

initialization
  GSharedTable := TPathLockTable.Create;

finalization
  GSharedTable.Free;

end.
