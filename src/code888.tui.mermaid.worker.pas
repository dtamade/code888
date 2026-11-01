unit code888.tui.mermaid.worker;

{**
 * P2-162 mermaid 真 worker 子进程链（CONTRACT §38「真 worker 书面 defer」兑现）。
 *
 * 形态：**自重入**——父进程 exec 自身（`--mermaid-render-child`）跑渲染，
 * 不引入第二个二进制、不改打包面（对照 grok pager 重 exec `__mermaid-render`）。
 *
 * 行协议（UTF-8，输出帽 = MermaidWorkerExecMaxOutputBytes）：
 *   code888-mermaid-worker 1
 *   ok <0|1>
 *   toowide <0|1>
 *   rows <N>
 *   <N 行产物，逐字节保留行尾空格>
 *   hits <M>
 *   <row> <colFrom> <colTo> <nodeIdx> <caption>
 *   end
 * 失败产物（ok=0）不传 rows/hits 内容：父侧用自有源码构造 FallbackArt，
 * 省带宽也避免「回退串就是源码」在 64KiB 帽上翻倍。
 *
 * 非阻塞（主循环永不 block）：父侧每帧 `IChild.TryWait`（WNOHANG）轮询；
 * 超时由 core `Command.Timeout` 触发杀，另对 `TimedOut` 补 `KillTree`
 * 收整组（组恒开，见 MermaidWorkerExecNewProcessGroup 单源）。
 *
 * 缓存：源码 → 产物（正/负缓存）LRU kMermaidWorkerCacheCap；单飞（同源在飞
 * 不重复 spawn）；待排队帽 kMermaidWorkerQueueCap，满即放弃（下次投影重试）。
 * 负缓存把「超限拒绝 / 子进程失败 / 解码失败」也钉住：同一源码不反复 spawn。
 *
 * 禁止 uses FPC RTL。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.checksum.fnv64,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.process.command,
  nextpas.core.process.child,
  nextpas.core.text.conv,
  nextpas.core.time.base,
  code888.tui.mermaid,
  code888.tui.mermaid.model;

const
  { 协议魔串（父读子写同一单源；改版即改尾号，旧父不认新子 → 回退源）。 }
  kMermaidWorkerMagic = 'code888-mermaid-worker 1';
  { 缓存帽：按源码条数（非字节）；LRU 淘汰。 }
  kMermaidWorkerCacheCap = 64;
  { 待排队帽：在飞仅 1 个；队满放弃，下次投影重试（自愈，不丢块）。 }
  kMermaidWorkerQueueCap = 8;
  { 输入帽：64KiB（与 U2 worker 决策单源同值；超即拒绝、不 spawn）。 }
  kMermaidWorkerMaxSrcBytes = 64 * 1024;
  { 解码防御帽：坏输入不放大内存（正常产物远小于此）。 }
  kMermaidWorkerMaxRows = 4096;
  kMermaidWorkerMaxHits = 65536;

type
  { 产物来源裁决（缓存命中时告诉调用方该画什么）。 }
  TMermaidWorkerOutcome = (
    mwoOk,        { 真产物（可画） }
    mwoFallback,  { 子进程渲染完但 OK=False（解析失败等；父侧回退源） }
    mwoRefused,   { 输入超帽/被拒（父侧回退源，且不再 spawn） }
    mwoFailed     { 超时/输出帽/解码失败（父侧回退源，且不再 spawn） }
  );

  TMermaidWorker = class
  private
    type
      TEntry = record
        Src: string;
        Hash: string;
        Art: TMermaidArt;
        Outcome: TMermaidWorkerOutcome;
        Used: Int64;
        Valid: Boolean;
      end;
      TPending = record
        Src: string;
        Hash: string;
        Cols: Integer;
        Rows: Integer;
      end;
  private
    FExe: string;
    FEntries: array of TEntry;
    FPending: array of TPending;
    FChild: IChild;
    FChildHash: string;
    FChildSrc: string;
    FInPath, FOutPath: string;
    FChildStartMs, FChildTimeoutMs: Int64;
    FChildKilling: Boolean;
    FExtraArgs: TStringArray;
    FTimeoutOverrideMs: Integer;
    FSpawns: Int64;
    FChanged: Boolean;
    FNeedReproject: Boolean;
    FClock: Int64;
    function HashOf(const S: string): string;
    function IndexOfHash(const AHash, ASrc: string): Integer;
    function PendingIndexOf(const AHash: string): Integer;
    procedure CleanupTemp;
    function WriteTempInput(const ASrc: string): Boolean;
    procedure Store(const ASrc, AHash: string; const AArt: TMermaidArt;
      AOutcome: TMermaidWorkerOutcome);
    procedure FailSource(const ASrc, AHash: string;
      AOutcome: TMermaidWorkerOutcome);
    function StartNext: Boolean;
    procedure ReapDone;
    procedure KillChild;
    procedure TakePendingFirst(out ASrc, AHash: string;
      out ACols, ARows: Integer);
  public
    { AExePath 空 = 自重入（ParamStr(0)）；测试可显式传二进制路径。 }
    constructor Create(const AExePath: string = '');
    { 门测直驱：附加子进程参数（--hang-ms/--flood）与超时覆盖（0=按档位）。 }
    constructor CreateWithArgs(const AExePath: string;
      const AArgs: array of string; ATimeoutOverrideMs: Integer = 0);
    destructor Destroy; override;
    { 缓存查询（正/负缓存皆算命中；命中即刷新 LRU）。 }
    function Lookup(const ASrc: string; out AArt: TMermaidArt;
      out AOutcome: TMermaidWorkerOutcome): Boolean;
    { 入队（缓存命中/已在飞/队满/超帽皆返回 False，且超帽写负缓存）。
      True = 本次真的启动了子进程。 }
    function Request(const ASrc: string; AEstCols, AEstRows: Integer): Boolean;
    function HasPending: Boolean;
    { 每帧轮询（非阻塞）：收尸一个已完成子进程并启动下一个队列项。 }
    procedure Pump(ANowMs: Int64);
    { 自上次调用以来是否有新产物入缓存（调用方据此重投影）。 }
    function TakeChanged: Boolean;
    function SpawnCount: Int64; inline;
    function CacheCount: Integer;
    property ExePath: string read FExe;
  end;

{ 编码/解码纯面（无 IO；门测直驱）。Encode 超帽返回空串（父侧按失败处理）。 }
function MermaidWorkerEncode(const AArt: TMermaidArt; AMaxBytes: Int64): string;
function MermaidWorkerDecode(const AWire: string; out AArt: TMermaidArt): Boolean;

{ 自重入目标：当前可执行文件（core.fs 门面，不碰 RTL）。 }
function MermaidWorkerExe: string;

implementation

{ ── 纯面：编码 ───────────────────────────────────────────────────── }

function MermaidWorkerEncode(const AArt: TMermaidArt; AMaxBytes: Int64): string;
var
  L: string;
  I: Integer;
  LH: TMermaidNodeHit;
begin
  L := kMermaidWorkerMagic + #10;
  if AArt.OK then
    L := L + 'ok 1'#10
  else
    L := L + 'ok 0'#10;
  if AArt.TooWide then
    L := L + 'toowide 1'#10
  else
    L := L + 'toowide 0'#10;
  if AArt.OK then
  begin
    L := L + 'rows ' + IntToStr(Length(AArt.Rows)) + #10;
    for I := 0 to Length(AArt.Rows) - 1 do
      L := L + AArt.Rows[I] + #10;
    L := L + 'hits ' + IntToStr(Length(AArt.NodeHits)) + #10;
    for I := 0 to Length(AArt.NodeHits) - 1 do
    begin
      LH := AArt.NodeHits[I];
      L := L + IntToStr(LH.Row) + ' ' + IntToStr(LH.ColFrom) + ' ' +
        IntToStr(LH.ColTo) + ' ' + IntToStr(LH.NodeIdx) + ' ' +
        LH.Caption + #10;
    end;
  end
  else
    L := L + 'rows 0'#10 + 'hits 0'#10;
  L := L + 'end'#10;
  { 超帽即整包作废（父侧回退源）；不截断——截断产物会画出半张图。 }
  if (AMaxBytes > 0) and (Int64(Length(L)) > AMaxBytes) then
    Result := ''
  else
    Result := L;
end;

{ ── 纯面：解码 ───────────────────────────────────────────────────── }

function WireSplit(const S: string): TStringArray;
var
  I, P, N: Integer;
begin
  Result := nil;
  N := 0;
  P := 1;
  for I := 1 to Length(S) do
    if S[I] = #10 then
    begin
      if N >= Length(Result) then
        SetLength(Result, N + 64);
      Result[N] := Copy(S, P, I - P);
      Inc(N);
      P := I + 1;
    end;
  if P <= Length(S) then
  begin
    if N >= Length(Result) then
      SetLength(Result, N + 1);
    Result[N] := Copy(S, P, Length(S) - P + 1);
    Inc(N);
  end;
  SetLength(Result, N);
end;

function WireKeyVal(const ALine: string; out AKey, AVal: string): Boolean;
var
  LSp: Integer;
begin
  LSp := Pos(' ', ALine);
  if LSp <= 0 then
    Exit(False);
  AKey := Copy(ALine, 1, LSp - 1);
  AVal := Copy(ALine, LSp + 1, Length(ALine) - LSp);
  Result := True;
end;

function WireParseHit(const ALine: string; out AHit: TMermaidNodeHit): Boolean;
var
  LRest, LTok: string;
  LSp: Integer;
  LN: Int64;
begin
  Result := False;
  LRest := ALine;
  LSp := Pos(' ', LRest);
  if LSp <= 0 then Exit;
  LTok := Copy(LRest, 1, LSp - 1);
  LRest := Copy(LRest, LSp + 1, Length(LRest) - LSp);
  if not TryStrToInt(LTok, LN) then Exit;
  AHit.Row := Integer(LN);

  LSp := Pos(' ', LRest);
  if LSp <= 0 then Exit;
  LTok := Copy(LRest, 1, LSp - 1);
  LRest := Copy(LRest, LSp + 1, Length(LRest) - LSp);
  if not TryStrToInt(LTok, LN) then Exit;
  AHit.ColFrom := Integer(LN);

  LSp := Pos(' ', LRest);
  if LSp <= 0 then Exit;
  LTok := Copy(LRest, 1, LSp - 1);
  LRest := Copy(LRest, LSp + 1, Length(LRest) - LSp);
  if not TryStrToInt(LTok, LN) then Exit;
  AHit.ColTo := Integer(LN);

  LSp := Pos(' ', LRest);
  if LSp <= 0 then Exit;
  LTok := Copy(LRest, 1, LSp - 1);
  AHit.Caption := Copy(LRest, LSp + 1, Length(LRest) - LSp);
  if not TryStrToInt(LTok, LN) then Exit;
  AHit.NodeIdx := Integer(LN);
  Result := True;
end;

function MermaidWorkerDecode(const AWire: string; out AArt: TMermaidArt): Boolean;
var
  LLines: TStringArray;
  LN, I, LRow, LHits, LIdx: Integer;
  LKey, LVal: string;
  LNum: Int64;
  LH: TMermaidNodeHit;
begin
  Result := False;
  AArt := Default(TMermaidArt);
  LLines := WireSplit(AWire);
  LN := Length(LLines);
  if LN < 5 then Exit;
  if LLines[0] <> kMermaidWorkerMagic then Exit;
  LIdx := 1;
  if (not WireKeyVal(LLines[LIdx], LKey, LVal)) or (LKey <> 'ok') then Exit;
  AArt.OK := LVal = '1';
  Inc(LIdx);
  if (not WireKeyVal(LLines[LIdx], LKey, LVal)) or (LKey <> 'toowide') then Exit;
  AArt.TooWide := LVal = '1';
  Inc(LIdx);
  if (not WireKeyVal(LLines[LIdx], LKey, LVal)) or (LKey <> 'rows') then Exit;
  if not TryStrToInt(LVal, LNum) then Exit;
  if (LNum < 0) or (LNum > kMermaidWorkerMaxRows) then Exit;
  LRow := Integer(LNum);
  Inc(LIdx);
  if LIdx + LRow > LN then Exit;
  if AArt.OK then
  begin
    SetLength(AArt.Rows, LRow);
    for I := 0 to LRow - 1 do
      AArt.Rows[I] := LLines[LIdx + I];
  end;
  Inc(LIdx, LRow);
  if (LIdx >= LN) or
    (not WireKeyVal(LLines[LIdx], LKey, LVal)) or (LKey <> 'hits') then Exit;
  if not TryStrToInt(LVal, LNum) then Exit;
  if (LNum < 0) or (LNum > kMermaidWorkerMaxHits) then Exit;
  LHits := Integer(LNum);
  Inc(LIdx);
  if LIdx + LHits > LN then Exit;
  if AArt.OK and (LHits > 0) then
  begin
    SetLength(AArt.NodeHits, LHits);
    for I := 0 to LHits - 1 do
    begin
      if not WireParseHit(LLines[LIdx + I], LH) then Exit;
      AArt.NodeHits[I] := LH;
    end;
  end;
  Inc(LIdx, LHits);
  if (LIdx >= LN) or (LLines[LIdx] <> 'end') then Exit;
  Result := True;
end;

function MermaidWorkerExe: string;
var
  LSelf, LDir, LCand: string;
  I: Integer;
begin
  LSelf := nextpas.core.fs.ParamStr(0);
  LDir := '';
  for I := Length(LSelf) downto 1 do
    if (LSelf[I] = '/') or (LSelf[I] = '\') then
    begin
      LDir := Copy(LSelf, 1, I);
      Break;
    end;
  { 测试二进制与 code888 同目录（build/bin）：优先同目录的 code888，
    否则退回自身（生产二进制即 code888，同一条路径）。 }
  if LDir <> '' then
  begin
    LCand := LDir + 'code888';
    if nextpas.core.fs.FileExists(LCand) then
      Exit(LCand);
  end;
  Result := LSelf;
end;

{ ── TMermaidWorker ───────────────────────────────────────────────── }

constructor TMermaidWorker.Create(const AExePath: string);
begin
  inherited Create;
  if AExePath = '' then
    FExe := MermaidWorkerExe
  else
    FExe := AExePath;
  FExtraArgs := nil;
  FTimeoutOverrideMs := 0;
  FChanged := False;
  FNeedReproject := False;
  FClock := 0;
end;

constructor TMermaidWorker.CreateWithArgs(const AExePath: string;
  const AArgs: array of string; ATimeoutOverrideMs: Integer);
var
  I: Integer;
begin
  Create(AExePath);
  System.SetLength(FExtraArgs, System.Length(AArgs));
  for I := 0 to System.Length(AArgs) - 1 do
    FExtraArgs[I] := AArgs[I];
  FTimeoutOverrideMs := ATimeoutOverrideMs;
end;

destructor TMermaidWorker.Destroy;
begin
  KillChild;
  FChild := nil;
  inherited Destroy;
end;

function TMermaidWorker.HashOf(const S: string): string;
begin
  Result := Fnv1a64HexStr(S);
end;

function TMermaidWorker.IndexOfHash(const AHash, ASrc: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FEntries) do
    if FEntries[I].Valid and (FEntries[I].Hash = AHash) and
      (FEntries[I].Src = ASrc) then
      Exit(I);
end;

function TMermaidWorker.PendingIndexOf(const AHash: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (FChild <> nil) and (FChildHash = AHash) then
    Exit(0);
  for I := 0 to High(FPending) do
    if FPending[I].Hash = AHash then
      Exit(I + 1);
end;

procedure TMermaidWorker.Store(const ASrc, AHash: string;
  const AArt: TMermaidArt; AOutcome: TMermaidWorkerOutcome);
var
  I, LSlot, LOldest: Integer;
begin
  LSlot := IndexOfHash(AHash, ASrc);
  if LSlot < 0 then
  begin
    LSlot := -1;
    for I := 0 to High(FEntries) do
      if not FEntries[I].Valid then
      begin
        LSlot := I;
        Break;
      end;
    if LSlot < 0 then
    begin
      if Length(FEntries) < kMermaidWorkerCacheCap then
      begin
        SetLength(FEntries, Length(FEntries) + 1);
        LSlot := High(FEntries);
      end
      else
      begin
        LOldest := 0;
        for I := 1 to High(FEntries) do
          if FEntries[I].Used < FEntries[LOldest].Used then
            LOldest := I;
        LSlot := LOldest;
      end;
    end;
  end;
  FEntries[LSlot].Src := ASrc;
  FEntries[LSlot].Hash := AHash;
  FEntries[LSlot].Art := AArt;
  FEntries[LSlot].Outcome := AOutcome;
  FEntries[LSlot].Used := FClock;
  FEntries[LSlot].Valid := True;
  FChanged := True;
end;

procedure TMermaidWorker.FailSource(const ASrc, AHash: string;
  AOutcome: TMermaidWorkerOutcome);
var
  LArt: TMermaidArt;
begin
  LArt := FallbackArt(ASrc, True);
  Store(ASrc, AHash, LArt, AOutcome);
end;

function TMermaidWorker.Lookup(const ASrc: string; out AArt: TMermaidArt;
  out AOutcome: TMermaidWorkerOutcome): Boolean;
var
  LIdx: Integer;
  LHash: string;
begin
  Result := False;
  AArt := Default(TMermaidArt);
  AOutcome := mwoFailed;
  if ASrc = '' then Exit;
  LHash := HashOf(ASrc);
  LIdx := IndexOfHash(LHash, ASrc);
  if LIdx < 0 then Exit;
  FEntries[LIdx].Used := FClock;
  AArt := FEntries[LIdx].Art;
  AOutcome := FEntries[LIdx].Outcome;
  Result := True;
end;

procedure TMermaidWorker.TakePendingFirst(out ASrc, AHash: string;
  out ACols, ARows: Integer);
var
  I: Integer;
begin
  ASrc := FPending[0].Src;
  AHash := FPending[0].Hash;
  ACols := FPending[0].Cols;
  ARows := FPending[0].Rows;
  for I := 1 to High(FPending) do
    FPending[I - 1] := FPending[I];
  SetLength(FPending, Length(FPending) - 1);
end;

function TMermaidWorker.WriteTempInput(const ASrc: string): Boolean;
var
  LFile: IFile;
  LWritten: SizeUInt;
begin
  Result := False;
  try
    LFile := nextpas.core.fs.TempFile('', 'code888-mermaid-in');
    FInPath := LFile.Name;
    if Length(ASrc) > 0 then
    begin
      LWritten := LFile.Write(ASrc[1], SizeUInt(Length(ASrc)));
      if LWritten <> SizeUInt(Length(ASrc)) then
      begin
        LFile.Close;
        Exit(False);
      end;
    end;
    LFile.Close;
    Result := True;
  except
    on E: Exception do
      Result := False;
  end;
end;

procedure TMermaidWorker.CleanupTemp;
begin
  if FInPath <> '' then
  begin
    try
      nextpas.core.fs.DeleteFile(FInPath);
    except
    end;
    FInPath := '';
  end;
  if FOutPath <> '' then
  begin
    try
      nextpas.core.fs.DeleteFile(FOutPath);
    except
    end;
    FOutPath := '';
  end;
end;

function TMermaidWorker.StartNext: Boolean;
var
  LSrc, LHash: string;
  LCols, LRows: Integer;
  LChild: ICommand;
  LTimeoutMs: Integer;
begin
  Result := False;
  if FChild <> nil then Exit;
  if Length(FPending) = 0 then Exit;
  TakePendingFirst(LSrc, LHash, LCols, LRows);
  LTimeoutMs := MermaidWorkerTimeoutMs(LCols, LRows);
  if FTimeoutOverrideMs > 0 then
    LTimeoutMs := FTimeoutOverrideMs;
  { 文件 I/O 而非管道：TryWait 不排水，管道写满会与子进程互锁；临时文件
    让「超时」与「输出帽」都变成父侧可判定的确定行为（无线程、无阻塞读）。 }
  CleanupTemp;
  if not WriteTempInput(LSrc) then
  begin
    CleanupTemp;
    FailSource(LSrc, LHash, mwoFailed);
    Exit(True);
  end;
  FOutPath := nextpas.core.fs.TempPath('', 'code888-mermaid-out', '.txt');
  try
    LChild := Command(FExe)
      .Arg('--mermaid-render-child')
      .Arg('--in').Arg(FInPath)
      .Arg('--out').Arg(FOutPath)
      .Stdin(stNull)
      .Stdout(stNull)
      .Stderr(stNull)
      .NewProcessGroup(MermaidWorkerExecNewProcessGroup)
      .MaxOutput(MermaidWorkerExecMaxOutputBytes)
      .Timeout(TDuration.FromMilliseconds(LTimeoutMs));
    if System.Length(FExtraArgs) > 0 then
      LChild := LChild.Args(FExtraArgs);
    FChild := LChild.Spawn;
  except
    on E: Exception do
    begin
      FChild := nil;
      CleanupTemp;
      FailSource(LSrc, LHash, mwoFailed);
      Exit(True);
    end;
    on E: TObject do
    begin
      FChild := nil;
      CleanupTemp;
      FailSource(LSrc, LHash, mwoFailed);
      Exit(True);
    end;
  end;
  Inc(FSpawns);
  FChildHash := LHash;
  FChildSrc := LSrc;
  FChildStartMs := FClock;
  FChildTimeoutMs := LTimeoutMs;
  FChildKilling := False;
  Result := True;
end;

procedure TMermaidWorker.ReapDone;
var
  LOut: TProcessOutput;
  LArt: TMermaidArt;
  LSrc, LHash, LWire: string;
  LInfo: TFileInfo;
  LKilled: Boolean;
begin
  if FChild = nil then Exit;
  LOut := Default(TProcessOutput);
  try
    if not FChild.TryWait(LOut) then
    begin
      { TryWait 不执行 Command.Timeout：时限由本侧记，到点整组杀（组恒开）。 }
      if (not FChildKilling) and (FChildTimeoutMs > 0) and
        (FClock - FChildStartMs >= FChildTimeoutMs) then
      begin
        FChildKilling := True;
        try
          FChild.KillTree;
        except
        end;
      end;
      Exit;
    end;
  except
    on E: Exception do
    begin
      LSrc := FChildSrc;
      LHash := FChildHash;
      FChild := nil;
      CleanupTemp;
      FailSource(LSrc, LHash, mwoFailed);
      Exit;
    end;
  end;
  LKilled := FChildKilling or LOut.TimedOut or LOut.Cancelled or
    LOut.OutputLimited;
  LSrc := FChildSrc;
  LHash := FChildHash;
  FChild := nil;
  if LKilled or (LOut.ExitCode <> 0) then
  begin
    CleanupTemp;
    FailSource(LSrc, LHash, mwoFailed);
    Exit;
  end;
  { 输出帽：先 stat 再读（坏子写超大文件不放大内存）。 }
  LInfo := nextpas.core.fs.Stat(FOutPath);
  if (LInfo.Size < 0) or (LInfo.Size > MermaidWorkerExecMaxOutputBytes) then
  begin
    CleanupTemp;
    FailSource(LSrc, LHash, mwoFailed);
    Exit;
  end;
  LWire := nextpas.core.fs.ReadFileText(FOutPath);
  CleanupTemp;
  if MermaidWorkerDecode(LWire, LArt) then
  begin
    if LArt.OK then
      Store(LSrc, LHash, LArt, mwoOk)
    else
      Store(LSrc, LHash, LArt, mwoFallback);
  end
  else
    FailSource(LSrc, LHash, mwoFailed);
end;

procedure TMermaidWorker.KillChild;
begin
  if FChild = nil then Exit;
  try
    FChild.KillTree;
  except
  end;
  try
    FChild.Wait;
  except
  end;
  FChild := nil;
  CleanupTemp;
end;

function TMermaidWorker.Request(const ASrc: string; AEstCols, AEstRows: Integer): Boolean;
var
  LHash: string;
begin
  Result := False;
  if ASrc = '' then Exit;
  LHash := HashOf(ASrc);
  if IndexOfHash(LHash, ASrc) >= 0 then Exit;
  if Int64(Length(ASrc)) > Int64(kMermaidWorkerMaxSrcBytes) then
  begin
    FailSource(ASrc, LHash, mwoRefused);
    Exit;
  end;
  if PendingIndexOf(LHash) >= 0 then Exit;
  if Length(FPending) >= kMermaidWorkerQueueCap then
  begin
    { 队满丢弃：置自愈标志 → 队列排空后泵主动触发一次重投影，把本源重新
      入队（否则占位行会永久停留）。 }
    FNeedReproject := True;
    Exit;
  end;
  SetLength(FPending, Length(FPending) + 1);
  FPending[High(FPending)].Src := ASrc;
  FPending[High(FPending)].Hash := LHash;
  FPending[High(FPending)].Cols := AEstCols;
  FPending[High(FPending)].Rows := AEstRows;
  Result := StartNext;
end;

function TMermaidWorker.HasPending: Boolean;
begin
  Result := (FChild <> nil) or (Length(FPending) > 0) or FNeedReproject;
end;

procedure TMermaidWorker.Pump(ANowMs: Int64);
begin
  FClock := ANowMs;
  if FChild <> nil then
    ReapDone;
  if (FChild = nil) and (Length(FPending) > 0) then
    StartNext;
  { 队列已排空且有待重投影（队满丢弃过请求）：触发一次重投影，让被丢弃的
    源重新入队。只在完全空闲时做，避免重投影风暴。 }
  if (FChild = nil) and (Length(FPending) = 0) and FNeedReproject then
  begin
    FNeedReproject := False;
    FChanged := True;
  end;
end;

function TMermaidWorker.TakeChanged: Boolean;
begin
  Result := FChanged;
  FChanged := False;
end;

function TMermaidWorker.SpawnCount: Int64;
begin
  Result := FSpawns;
end;

function TMermaidWorker.CacheCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FEntries) do
    if FEntries[I].Valid then
      Inc(Result);
end;

end.
