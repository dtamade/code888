unit code888.session.replayindex;

{**
 * session/replayindex — `events.idx` 事件偏移旁车（T-12）。
 *
 * 真源不变：`events.jsonl` 仍是唯一事件真源；`events.idx` 是派生缓存
 * （可删、可重建、原子发布、损坏自愈）。形状冻结为定长二进制：
 *
 *   头 64 B（LE）:
 *     +0  magic 'C8IDX1' (6 B)     +6  version u16 (=1)
 *     +8  eventFileSize u64        （本索引覆盖的 events.jsonl 字节数）
 *     +16 gen u64                  （前 min(4096, eventFileSize) 字节的 FNV-1a 64）
 *     +24 count u64                （事件记录数 = 非空行数）
 *     +32 seqTotal u64             （物理行总数，含空行；= FLoadedLines 游标）
 *     +40 snapshotBytes u64        （快照区字节数）
 *     +48 eventTableOffset u64     （= 64 + snapshotBytes，8 字节对齐）
 *     +56 flags u32                （bit0 = 覆盖完整文件）
 *     +60 headerCrc32 u32          （前 60 字节的 CRC32）
 *
 *   快照区（每 4096 事件一条 + 收尾一条）:
 *     +0  magic 'S8S1' u32         +4  version u16 (=1)
 *     +6  flags u16                （bit0 = RingComplete）
 *     +8  seq u64                  （已折叠的事件数）
 *     +16 msgCount u64             （marker 后存活条数，未裁窗）
 *     +24 appends u64              +32 markers u64
 *     +40 life u8                  +41 bindOp u8 (0/1/2)
 *     +42 terminated u8            +43 reserved u8
 *     +44 ringCount u32            +48 boundIdLen u16
 *     +50 reserved u16
 *     +52 boundWorktreeId bytes
 *     ... ring: ringCount 个无符号 varint（相邻存活事件序号的 delta；
 *              首项为绝对序号；序号升序，delta >= 1）
 *
 *   事件表（eventTableOffset 起，每事件 16 B）:
 *     offset u64 / len u32（含行尾 '\n'）/ crc32 u32（原始行字节含换行）
 *
 * 单源声明（与 `code888.session.cursor` 的关系）：cursor 是「message id →
 * 物理行位」只读查询面（Fork 分支点口径）；本单元是「事件序号 → 字节偏移」
 * 的持久化旁车。二者真源同为 events.jsonl，本单元不实现/不复制 cursor 语义。
 *
 * 写侧约定：事件先落盘、索引后更新（索引落后只损失增量，不回退事件语义）；
 * 任何索引异常都只是「下次全量重建」，绝不影响 events.jsonl 的读写。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.view,
  code888.session.pure;

const
  kReplayIndexFile = 'events.idx';
  kReplayIndexMagic = 'C8IDX1';
  kReplayIndexVersion = 1;
  kReplayIndexHeaderSize = 64;
  kReplayIndexRecSize = 16;
  kReplaySnapshotVersion = 1;
  kReplaySnapshotFixed = 52;
  kReplayGenPrefix = 4096;
  kReplayRingMax = 65536;

type
  { 单事件定长记录（LE 序列化；字段与卡面冻结形状一一对应） }
  TReplayEventRec = packed record
    Offset: QWord;
    Len: LongWord;
    Crc: LongWord;
  end;
  TReplayEventRecArray = array of TReplayEventRec;

  { 索引容器：内存态（Records/Snapshots 已解码）。
    RecordsBase = Records[0] 对应的全局记录序号；快开只装尾部范围时非 0。
    Old* 仅在增长扩展时记录扩展前的头值，供原地追平使用。 }
  TReplayIndex = record
    EventFileSize: Int64;
    Gen: QWord;
    Count: Int64;
    SeqTotal: Int64;
    RecordsBase: Int64;
    OldEventFileSize: Int64;
    OldCount: Int64;
    OldSeqTotal: Int64;
    Records: TReplayEventRecArray;
    Snapshots: TFoldSnapshotArray;
  end;

  TReplayIndexLoad = (rilMissing, rilHit, rilStale);

{ 旁车路径（<dir>/events.idx；空参即 ''） }
function ReplayIndexPath(const ADir: string): string;
{ 覆盖指纹：events.jsonl 前 min(4096, ASize) 字节的 FNV-1a 64 }
function ReplayIndexGen(const AEventsPath: string; const ASize: Int64): QWord;
{ 读 + 校验 + 内存态扩展（文件增长时只扫新增字节）；损坏/缩小/替换即 rilStale。
  扩展结果不落盘，调用方可经 ReplayIndexStore 回写（best-effort）。 }
function ReplayIndexLoadFile(const AIndexPath, AEventsPath: string;
  out AIndex: TReplayIndex; out AExtended: Boolean): TReplayIndexLoad;
{ 快开范围加载：只读头 + 快照区 + 从 max(0, Count-AKeepRecords,
  最近快照 Seq, 该快照 ring 首项) 起的尾部记录；RecordsBase 标出起点。
  扩展语义与全量加载相同。快开消费方必须用 RecordsBase 换算下标。 }
function ReplayIndexLoadTailFile(const AIndexPath, AEventsPath: string;
  const AKeepRecords: Integer; out AIndex: TReplayIndex;
  out AExtended: Boolean): TReplayIndexLoad;
{ 全量原子发布（先写临时文件再 rename）；Gen 由本函数按 EventFileSize 重算 }
function ReplayIndexStore(const AIndexPath, AEventsPath: string;
  var AIndex: TReplayIndex): Boolean;
{ 追加更新（事件已落盘后调用）：要求索引头 eventFileSize == AExpectedSize 且
  记录表尾部与之一致；只追加 records 并原地更新头（无整档重写）。
  任何不一致返回 False（索引保持旧态，下次打开扩展/重建）。 }
function ReplayIndexAppendLines(const AIndexPath, AEventsPath: string;
  const AExpectedSize: Int64; const ALines: TStringArray): Boolean;
{ 记录表原地追加（写侧/快开扩展共用）：不读全档、不重写 63k 记录，
  只在表尾写新增 16B 记录并定点更新 64B 头。ANewSeqLines 含空白物理行。 }
function ReplayIndexAppendRecs(const AIndexPath, AEventsPath: string;
  const AExpectedSize: Int64; const ANewRecords: TReplayEventRecArray;
  const ANewSeqLines: Int64): Boolean;
{ 删除旁车（缺失亦 True；只用于损坏/缩小后的自愈前清） }
function ReplayIndexDrop(const AIndexPath: string): Boolean;
{ 单行记录投影（写侧/扩展侧共用；含行尾换行的原始字节 CRC32） }
function ReplayLineRec(const ALine: string; const AOffset: QWord): TReplayEventRec;

implementation

uses
  nextpas.core.bytes.binary,
  nextpas.core.checksum.crc32,
  nextpas.core.checksum.fnv64,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.io.base;

function ReplayIndexPath(const ADir: string): string;
begin
  if ADir = '' then
    Exit('');
  Result := PathJoin2(ADir, kReplayIndexFile);
end;

function ReplayLineRec(const ALine: string; const AOffset: QWord): TReplayEventRec;
var
  L: Integer;
begin
  Result.Offset := AOffset;
  Result.Len := LongWord(System.Length(ALine));
  L := System.Length(ALine);
  if L > 0 then
    Result.Crc := Crc32Of(ALine[1], SizeUInt(L))
  else
    Result.Crc := 0;
end;

{ 前 min(kReplayGenPrefix, ASize) 字节 FNV-1a 64；ASize<=0 即空串指纹 }
function ReplayIndexGen(const AEventsPath: string; const ASize: Int64): QWord;
var
  F: IFile;
  N: Integer;
  Buf: array of Byte;
  Got: SizeUInt;
begin
  Result := FNV1A64_OFFSET;
  if (AEventsPath = '') or (ASize <= 0) then
    Exit;
  N := Integer(ASize);
  if N > kReplayGenPrefix then
    N := kReplayGenPrefix;
  SetLength(Buf, N);
  F := Open(AEventsPath, [fmRead]);
  try
    Got := F.Read(Buf[0], SizeUInt(N));
  finally
    F := nil;
  end;
  if Got <> SizeUInt(N) then
    Exit(FNV1A64_OFFSET);
  Result := Fnv1a64Of(Buf[0], SizeUInt(N));
end;

{ ── 小端读写（避免把 packed 记录当内存布局直拷） ── }

procedure PutU16(var B: array of Byte; AOff: Integer; AValue: Word); inline;
begin
  PutOrderUint16(@B[AOff], AValue, boLE);
end;

procedure PutU32(var B: array of Byte; AOff: Integer; AValue: LongWord); inline;
begin
  PutOrderUint32(@B[AOff], AValue, boLE);
end;

procedure PutU64(var B: array of Byte; AOff: Integer; AValue: QWord); inline;
begin
  PutOrderUint64(@B[AOff], AValue, boLE);
end;

function GetU16(const B: array of Byte; AOff: Integer): Word; inline;
begin
  Result := OrderUint16(@B[AOff], boLE);
end;

function GetU32(const B: array of Byte; AOff: Integer): LongWord; inline;
begin
  Result := OrderUint32(@B[AOff], boLE);
end;

function GetU64(const B: array of Byte; AOff: Integer): QWord; inline;
begin
  Result := OrderUint64(@B[AOff], boLE);
end;

function Magic6Ok(const B: array of Byte): Boolean; inline;
begin
  Result := (System.Length(B) >= 6) and
    (B[0] = Ord('C')) and (B[1] = Ord('8')) and (B[2] = Ord('I')) and
    (B[3] = Ord('D')) and (B[4] = Ord('X')) and (B[5] = Ord('1'));
end;

function SnapshotMagicOk(const B: array of Byte; AOff: Integer): Boolean; inline;
begin
  Result := (AOff + 4 <= System.Length(B)) and
    (B[AOff] = Ord('S')) and (B[AOff + 1] = Ord('8')) and
    (B[AOff + 2] = Ord('S')) and (B[AOff + 3] = Ord('1'));
end;

{ 无符号 varint（LEB128）长度/写入/读取 }
function VarintLen(AValue: QWord): Integer; inline;
begin
  Result := 1;
  while AValue >= $80 do
  begin
    AValue := AValue shr 7;
    Inc(Result);
  end;
end;

procedure PutVarint(var B: array of Byte; var AOff: Integer; AValue: QWord);
begin
  while AValue >= $80 do
  begin
    B[AOff] := Byte((AValue and $7F) or $80);
    Inc(AOff);
    AValue := AValue shr 7;
  end;
  B[AOff] := Byte(AValue);
  Inc(AOff);
end;

function GetVarint(const B: array of Byte; var AOff: Integer;
  out AValue: QWord): Boolean;
var
  Shift: Integer;
  ByteVal: Byte;
begin
  AValue := 0;
  Shift := 0;
  Result := False;
  while AOff < System.Length(B) do
  begin
    ByteVal := B[AOff];
    Inc(AOff);
    if Shift >= 64 then
      Exit;
    AValue := AValue or (QWord(ByteVal and $7F) shl Shift);
    if (ByteVal and $80) = 0 then
      Exit(True);
    Inc(Shift, 7);
  end;
end;

{ 空行判据（扩展扫描用）：只含 space/tab/CR/LF 即空 }
function SpanBlank(const B: array of Byte; AStart, ALen: Integer): Boolean;
var
  I: Integer;
  C: Byte;
begin
  for I := AStart to AStart + ALen - 1 do
  begin
    C := B[I];
    if (C <> 32) and (C <> 9) and (C <> 13) and (C <> 10) then
      Exit(False);
  end;
  Result := True;
end;

{ 头 CRC：CRC 字段视 0 后对前 60 字节取 CRC32 }
function HeaderCrcOf(var H: array of Byte): LongWord;
var
  Saved: LongWord;
begin
  Saved := GetU32(H, 60);
  PutU32(H, 60, 0);
  Result := Crc32Of(H[0], 60);
  PutU32(H, 60, Saved);
end;

{ 快照序列化长度（52 + boundId + ring varint） }
function SnapshotBytesOf(const S: TFoldSnapshot): Integer;
var
  I: Integer;
  Prev: Int64;
  D: QWord;
begin
  Result := kReplaySnapshotFixed + System.Length(S.BoundWorktreeId);
  Prev := 0;
  for I := 0 to System.Length(S.Ring) - 1 do
  begin
    D := QWord(S.Ring[I] - Prev);
    Inc(Result, VarintLen(D));
    Prev := S.Ring[I];
  end;
end;

procedure EncodeSnapshot(var B: array of Byte; var AOff: Int64;
  const S: TFoldSnapshot);
var
  I, BLen, O: Integer;
  Prev: Int64;
  Start: Integer;
begin
  O := Integer(AOff);
  Start := O;
  PutU32(B, O, LongWord(Ord('S')) or (LongWord(Ord('8')) shl 8) or
    (LongWord(Ord('S')) shl 16) or (LongWord(Ord('1')) shl 24));
  Inc(O, 4);
  PutU16(B, O, kReplaySnapshotVersion);
  Inc(O, 2);
  if S.RingComplete then
    PutU16(B, O, 1)
  else
    PutU16(B, O, 0);
  Inc(O, 2);
  PutU64(B, O, QWord(S.Seq));
  Inc(O, 8);
  PutU64(B, O, QWord(S.MsgCount));
  Inc(O, 8);
  PutU64(B, O, QWord(S.Appends));
  Inc(O, 8);
  PutU64(B, O, QWord(S.Markers));
  Inc(O, 8);
  B[O] := Byte(Ord(S.Life));
  Inc(O);
  if S.LastBindOp = 'bind' then
    B[O] := 1
  else if S.LastBindOp = 'unbind' then
    B[O] := 2
  else
    B[O] := 0;
  Inc(O);
  if S.Terminated then
    B[O] := 1
  else
    B[O] := 0;
  Inc(O);
  B[O] := 0;
  Inc(O);
  PutU32(B, O, LongWord(System.Length(S.Ring)));
  Inc(O, 4);
  BLen := System.Length(S.BoundWorktreeId);
  PutU16(B, O, Word(BLen));
  Inc(O, 2);
  PutU16(B, O, 0);
  Inc(O, 2);
  if BLen > 0 then
  begin
    Move(S.BoundWorktreeId[1], B[O], BLen);
    Inc(O, BLen);
  end;
  Prev := 0;
  for I := 0 to System.Length(S.Ring) - 1 do
  begin
    PutVarint(B, O, QWord(S.Ring[I] - Prev));
    Prev := S.Ring[I];
  end;
  AOff := O;
  { 自检：编码长度与预算一致（内部形状错误即拒绝发布，不写半条记录） }
  if O - Start <> SnapshotBytesOf(S) then
    raise EInvalidOperationError.Create(
      'ReplayIndex: snapshot encode length mismatch');
end;

function TryDecodeSnapshot(const B: array of Byte; var AOff: Integer;
  const ALimit: Integer; out S: TFoldSnapshot): Boolean;
var
  Fixed, I, BLen, RLen, Start: Integer;
  Prev, D: Int64;
  Flags: Word;
  V: QWord;
  LifeByte: Byte;
begin
  Result := False;
  S := Default(TFoldSnapshot);
  Start := AOff;
  if AOff + kReplaySnapshotFixed > ALimit then
    Exit;
  if not SnapshotMagicOk(B, AOff) then
    Exit;
  Inc(AOff, 4);
  if GetU16(B, AOff) <> kReplaySnapshotVersion then
    Exit;
  Inc(AOff, 2);
  Flags := GetU16(B, AOff);
  Inc(AOff, 2);
  S.Seq := Int64(GetU64(B, AOff));
  Inc(AOff, 8);
  S.MsgCount := Int64(GetU64(B, AOff));
  Inc(AOff, 8);
  S.Appends := Int64(GetU64(B, AOff));
  Inc(AOff, 8);
  S.Markers := Int64(GetU64(B, AOff));
  Inc(AOff, 8);
  LifeByte := B[AOff];
  Inc(AOff);
  if LifeByte > Ord(High(TSessionLife)) then
    Exit;
  S.Life := TSessionLife(LifeByte);
  case B[AOff] of
    0: S.LastBindOp := '';
    1: S.LastBindOp := 'bind';
    2: S.LastBindOp := 'unbind';
  else
    Exit;
  end;
  Inc(AOff);
  S.Terminated := B[AOff] <> 0;
  Inc(AOff);
  Inc(AOff); { reserved }
  RLen := Integer(GetU32(B, AOff));
  Inc(AOff, 4);
  BLen := GetU16(B, AOff);
  Inc(AOff, 2);
  Inc(AOff, 2); { reserved }
  if (RLen < 0) or (RLen > kReplayRingMax) or (BLen < 0) then
    Exit;
  if AOff + BLen > ALimit then
    Exit;
  if BLen > 0 then
  begin
    SetLength(S.BoundWorktreeId, BLen);
    Move(B[AOff], S.BoundWorktreeId[1], BLen);
  end;
  Inc(AOff, BLen);
  S.RingComplete := (Flags and 1) <> 0;
  SetLength(S.Ring, RLen);
  Prev := 0;
  for I := 0 to RLen - 1 do
  begin
    if not GetVarint(B, AOff, V) then
      Exit;
    if (I > 0) and (V = 0) then
      Exit;
    D := Int64(V);
    Prev := Prev + D;
    if (Prev < 0) or (Prev >= S.Seq) then
      Exit;
    S.Ring[I] := Prev;
  end;
  if AOff - Start > ALimit then
    Exit;
  { 固定区 + 变长区都必须落在快照边界内（ALimit 由调用方给出下一段起点） }
  Fixed := kReplaySnapshotFixed + BLen;
  if AOff - Start < Fixed then
    Exit;
  Result := True;
end;

{ 头 + 快照区 + 记录表的总字节数（发布前预算） }
function IndexBytesOf(const AIndex: TReplayIndex): Int64;
var
  I: Integer;
  SnapBytes: Int64;
begin
  SnapBytes := 0;
  for I := 0 to System.Length(AIndex.Snapshots) - 1 do
    Inc(SnapBytes, SnapshotBytesOf(AIndex.Snapshots[I]));
  Result := kReplayIndexHeaderSize + SnapBytes + AIndex.Count * kReplayIndexRecSize;
end;

function ReplayIndexStore(const AIndexPath, AEventsPath: string;
  var AIndex: TReplayIndex): Boolean;
var
  B: TBytes;
  H: array[0..63] of Byte;
  Total, Off, SnapOff, RecOff: Int64;
  I, N: Integer;
  ASize, GenSize: Int64;
  Flags: LongWord;
begin
  Result := False;
  if (AIndexPath = '') or (AEventsPath = '') then
    Exit;
  try
    ASize := FileSize(AEventsPath);
  except
    Exit;
  end;
  if (AIndex.EventFileSize < 0) or (AIndex.EventFileSize > ASize) then
    Exit;
  if AIndex.Count <> Int64(System.Length(AIndex.Records)) then
    Exit;
  if (AIndex.Count > 0) and
    (Int64(AIndex.Records[Integer(AIndex.Count) - 1].Offset) +
      Int64(AIndex.Records[Integer(AIndex.Count) - 1].Len) > AIndex.EventFileSize) then
    Exit;
  { flags：只有记录表精确覆盖到文件尾（无空白/未索引尾巴）才算完整覆盖 }
  Flags := 0;
  if (AIndex.EventFileSize = ASize) and
    ((AIndex.Count = 0) or
     (Int64(AIndex.Records[Integer(AIndex.Count) - 1].Offset) +
      Int64(AIndex.Records[Integer(AIndex.Count) - 1].Len) = ASize)) then
    Flags := 1;
  { gen 口径：前 min(4096, eventFileSize) 字节；追加不改该前缀 }
  GenSize := AIndex.EventFileSize;
  if GenSize > kReplayGenPrefix then
    GenSize := kReplayGenPrefix;
  AIndex.Gen := ReplayIndexGen(AEventsPath, GenSize);
  Total := IndexBytesOf(AIndex);
  if Total > High(Integer) then
    Exit;
  SetLength(B, Integer(Total));
  FillChar(B[0], Integer(Total), 0);
  { 快照区 }
  SnapOff := kReplayIndexHeaderSize;
  Off := SnapOff;
  for I := 0 to System.Length(AIndex.Snapshots) - 1 do
    EncodeSnapshot(B, Off, AIndex.Snapshots[I]);
  if Off - SnapOff <> Total - kReplayIndexHeaderSize -
    AIndex.Count * kReplayIndexRecSize then
    Exit;
  { 事件表 }
  RecOff := Off;
  for I := 0 to System.Length(AIndex.Records) - 1 do
  begin
    PutU64(B, Off, AIndex.Records[I].Offset);
    Inc(Off, 8);
    PutU32(B, Off, AIndex.Records[I].Len);
    Inc(Off, 4);
    PutU32(B, Off, AIndex.Records[I].Crc);
    Inc(Off, 4);
  end;
  if Off <> Total then
    Exit;
  { 头 }
  for N := 0 to 5 do
    H[N] := Ord(kReplayIndexMagic[N + 1]);
  PutU16(H, 6, kReplayIndexVersion);
  PutU64(H, 8, QWord(AIndex.EventFileSize));
  PutU64(H, 16, AIndex.Gen);
  PutU64(H, 24, QWord(AIndex.Count));
  PutU64(H, 32, QWord(AIndex.SeqTotal));
  PutU64(H, 40, QWord(RecOff - SnapOff));
  PutU64(H, 48, QWord(RecOff));
  PutU32(H, 56, Flags);
  PutU32(H, 60, 0);
  PutU32(H, 60, HeaderCrcOf(H));
  Move(H[0], B[0], kReplayIndexHeaderSize);
  try
    WriteAtomic(AIndexPath, B);
  except
    Exit;
  end;
  Result := True;
end;

function ReplayIndexDrop(const AIndexPath: string): Boolean;
begin
  Result := True;
  if (AIndexPath = '') or (not Exists(AIndexPath)) then
    Exit;
  try
    Remove(AIndexPath);
  except
    Result := False;
  end;
end;

{ 采样校验：读取 events.jsonl 的 [Offset, Offset+Len) 并比 CRC。
  记录超出文件尺寸或读不满即失败；空行记录（Len=0）跳过。 }
function SampleRecOk(const AEventsPath: string; const ARec: TReplayEventRec;
  const AFileSize: Int64): Boolean;
var
  F: IFile;
  Buf: TBytes;
  Got: SizeUInt;
begin
  Result := False;
  if ARec.Len = 0 then
    Exit(True);
  if Int64(ARec.Offset) + Int64(ARec.Len) > AFileSize then
    Exit;
  if (ARec.Offset > QWord(High(Int64) - 1)) or (ARec.Len > 16 * 1024 * 1024) then
    Exit;
  SetLength(Buf, ARec.Len);
  F := Open(AEventsPath, [fmRead]);
  try
    F.Seek(Int64(ARec.Offset), soBeginning);
    Got := F.Read(Buf[0], SizeUInt(ARec.Len));
  finally
    F := nil;
  end;
  if Got <> SizeUInt(ARec.Len) then
    Exit;
  Result := Crc32Of(Buf[0], SizeUInt(ARec.Len)) = ARec.Crc;
end;

function ReplayIndexLoadFile(const AIndexPath, AEventsPath: string;
  out AIndex: TReplayIndex; out AExtended: Boolean): TReplayIndexLoad;
var
  B: TBytes;
  H: array[0..63] of Byte;
  ASize, SnapBytes, TableOff, P, RecEnd, NewSize, LineStart: Int64;
  Count, SeqTotal, I, J, N, RingFirst, RingLast: Int64;
  Gen: QWord;
  SnapOffI: Integer;
  S: TFoldSnapshot;
  Snap: TFoldSnapshot;
  LineLen: Integer;
  Recs: TReplayEventRecArray;
  LastRec: TReplayEventRec;
  Need: Int64;
  F: IFile;
  Got: SizeUInt;
  Buf: TBytes;
begin
  AIndex := Default(TReplayIndex);
  AExtended := False;
  Result := rilStale;
  Recs := nil;
  if (AIndexPath = '') or (AEventsPath = '') then
    Exit;
  try
    if not Exists(AIndexPath) then
      Exit(rilMissing);
    B := ReadFile(AIndexPath);
    ASize := FileSize(AEventsPath);
  except
    Exit;
  end;
  if System.Length(B) < kReplayIndexHeaderSize then
    Exit;
  if not Magic6Ok(B) then
    Exit;
  if GetU16(B, 6) <> kReplayIndexVersion then
    Exit;
  Move(B[0], H[0], kReplayIndexHeaderSize);
  if GetU32(H, 60) <> HeaderCrcOf(H) then
    Exit;
  AIndex.EventFileSize := Int64(GetU64(H, 8));
  Gen := GetU64(H, 16);
  Count := Int64(GetU64(H, 24));
  SeqTotal := Int64(GetU64(H, 32));
  SnapBytes := Int64(GetU64(H, 40));
  TableOff := Int64(GetU64(H, 48));
  if (AIndex.EventFileSize < 0) or (Count < 0) or (SeqTotal < Count) or
    (SnapBytes < 0) or (TableOff <> kReplayIndexHeaderSize + SnapBytes) then
    Exit;
  if Count > High(Integer) then
    Exit;
  RecEnd := TableOff + Count * kReplayIndexRecSize;
  if (Count > (System.Length(B) - TableOff) div kReplayIndexRecSize) or
    (RecEnd < TableOff) or (RecEnd > System.Length(B)) then
    Exit;
  if AIndex.EventFileSize > ASize then
    Exit; { 尺寸缩小：全量重建 }
  { gen：前 min(4096, eventFileSize) 字节 }
  if Gen <> ReplayIndexGen(AEventsPath, AIndex.EventFileSize) then
    Exit;
  { 快照区解码（严格落到 TableOff 边界） }
  SnapOffI := kReplayIndexHeaderSize;
  if SnapBytes > 0 then
    while SnapOffI < TableOff do
    begin
      if not TryDecodeSnapshot(B, SnapOffI, Integer(TableOff), S) then
        Exit;
      if (S.Seq < 0) or (S.Seq > Count) or (S.MsgCount < 0) then
        Exit;
      N := System.Length(AIndex.Snapshots);
      SetLength(AIndex.Snapshots, N + 1);
      AIndex.Snapshots[N] := S;
    end;
  if SnapOffI <> TableOff then
    Exit;
  { 记录表解码 + 结构校验（单调、界内） }
  SetLength(AIndex.Records, Integer(Count));
  P := TableOff;
  LastRec.Offset := 0;
  LastRec.Len := 0;
  LastRec.Crc := 0;
  for I := 0 to Count - 1 do
  begin
    AIndex.Records[I].Offset := GetU64(B, Integer(P));
    Inc(P, 8);
    AIndex.Records[I].Len := GetU32(B, Integer(P));
    Inc(P, 4);
    AIndex.Records[I].Crc := GetU32(B, Integer(P));
    Inc(P, 4);
    if (AIndex.Records[I].Len = 0) or
      (Int64(AIndex.Records[I].Offset) + Int64(AIndex.Records[I].Len) >
        AIndex.EventFileSize) then
      Exit;
    if I > 0 then
    begin
      Need := Int64(LastRec.Offset) + Int64(LastRec.Len);
      if Int64(AIndex.Records[I].Offset) < Need then
        Exit;
    end;
    LastRec := AIndex.Records[I];
  end;
  AIndex.Gen := Gen;
  AIndex.Count := Count;
  AIndex.SeqTotal := SeqTotal;
  { 抽样 CRC：首/末 + 最近快照 ring 首/末（去重由调用代价吸收） }
  if Count > 0 then
  begin
    if not SampleRecOk(AEventsPath, AIndex.Records[0], ASize) then
      Exit;
    if not SampleRecOk(AEventsPath, AIndex.Records[Count - 1], ASize) then
      Exit;
  end;
  if System.Length(AIndex.Snapshots) > 0 then
  begin
    Snap := AIndex.Snapshots[System.Length(AIndex.Snapshots) - 1];
    if System.Length(Snap.Ring) > 0 then
    begin
      RingFirst := Snap.Ring[0];
      RingLast := Snap.Ring[System.Length(Snap.Ring) - 1];
      if (RingFirst >= 0) and (RingFirst < Count) then
        if not SampleRecOk(AEventsPath, AIndex.Records[RingFirst], ASize) then
          Exit;
      if (RingLast >= 0) and (RingLast < Count) then
        if not SampleRecOk(AEventsPath, AIndex.Records[RingLast], ASize) then
          Exit;
    end;
  end;
  { 文件增长：只扫新增字节（要求新增区以换行收尾；torn 尾巴即 stale，
    交给全量装载的 W7 自愈路径处理） }
  if ASize > AIndex.EventFileSize then
  begin
    if ASize <= 0 then
      Exit;
    try
      F := Open(AEventsPath, [fmRead]);
      try
        if F.Size <= 0 then
          Exit;
        SetLength(Buf, 1);
        F.Seek(F.Size - 1, soBeginning);
        if F.Read(Buf[0], 1) <> 1 then
          Exit;
        if Buf[0] <> 10 then
          Exit;
        NewSize := ASize - AIndex.EventFileSize;
        if (NewSize <= 0) or (NewSize > High(Integer)) then
          Exit;
        SetLength(Buf, Integer(NewSize));
        F.Seek(AIndex.EventFileSize, soBeginning);
        Got := F.Read(Buf[0], SizeUInt(NewSize));
        if Got <> SizeUInt(NewSize) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    { 逐行扩展：空白行只计 seqTotal }
    P := 0;
    while P < NewSize do
    begin
      LineStart := P;
      while (P < NewSize) and (Buf[P] <> 10) do
        Inc(P);
      if P >= NewSize then
        Exit; { 理论不可达：末字节已确认为换行 }
      Inc(P); { 含 '\n' }
      LineLen := Integer(P - LineStart);
      if not SpanBlank(Buf, Integer(LineStart), LineLen) then
      begin
        J := System.Length(Recs);
        SetLength(Recs, J + 1);
        Recs[J].Offset := QWord(AIndex.EventFileSize + LineStart);
        Recs[J].Len := LongWord(LineLen);
        Recs[J].Crc := Crc32Of(Buf[Integer(LineStart)], SizeUInt(LineLen));
        Inc(Count);
      end;
      Inc(SeqTotal);
    end;
    if System.Length(Recs) > 0 then
    begin
      N := System.Length(AIndex.Records);
      SetLength(AIndex.Records, N + System.Length(Recs));
      for I := 0 to System.Length(Recs) - 1 do
        AIndex.Records[N + I] := Recs[I];
    end;
    AIndex.EventFileSize := ASize;
    AIndex.Count := Count;
    AIndex.SeqTotal := SeqTotal;
    AExtended := True;
  end;
  Result := rilHit;
end;

{ 范围加载：只读头 + 快照区 + 尾部记录；记录表起点见 RecordsBase。
  头/快照/记录校验口径与全量加载一致，额外只信任被读入的尾部范围：
  首记录（采样 CRC）、Base-1 边界记录、尾部单调性与末记录采样。 }
function ReplayIndexLoadTailFile(const AIndexPath, AEventsPath: string;
  const AKeepRecords: Integer; out AIndex: TReplayIndex;
  out AExtended: Boolean): TReplayIndexLoad;
var
  H: array[0..63] of Byte;
  B, SnapB, RecB, NewB: TBytes;
  IndexSize, ASize, SnapBytes, TableOff, RecEnd, Base, PrevEnd, FirstOff: Int64;
  Count, SeqTotal, I, N, NewSize, P, LineStart, OldSize, OldCount, OldSeq: Int64;
  Gen: QWord;
  F: IFile;
  Got: SizeUInt;
  SnapOff, LastSnap: Integer;
  S, Last: TFoldSnapshot;
  Recs, NewRecs: TReplayEventRecArray;
  Rec: TReplayEventRec;
  RingFirst, RingLast: Int64;
  NewCount, NewSeq: Int64;
  LineLen: Integer;
begin
  Result := rilStale;
  AIndex := Default(TReplayIndex);
  AExtended := False;
  Recs := nil;
  if (AIndexPath = '') or (AEventsPath = '') then
    Exit;
  try
    if not Exists(AIndexPath) then
      Exit(rilMissing);
    ASize := FileSize(AEventsPath);
    F := Open(AIndexPath, [fmRead]);
    try
      IndexSize := F.Size;
      if IndexSize < kReplayIndexHeaderSize then
        Exit;
      SetLength(B, kReplayIndexHeaderSize);
      F.Seek(0, soBeginning);
      Got := F.Read(B[0], kReplayIndexHeaderSize);
      if Got <> SizeUInt(kReplayIndexHeaderSize) then
        Exit;
    finally
      F := nil;
    end;
  except
    Exit;
  end;
  if not Magic6Ok(B) then
    Exit;
  if GetU16(B, 6) <> kReplayIndexVersion then
    Exit;
  Move(B[0], H[0], kReplayIndexHeaderSize);
  if GetU32(H, 60) <> HeaderCrcOf(H) then
    Exit;
  AIndex.EventFileSize := Int64(GetU64(H, 8));
  Gen := GetU64(H, 16);
  Count := Int64(GetU64(H, 24));
  SeqTotal := Int64(GetU64(H, 32));
  SnapBytes := Int64(GetU64(H, 40));
  TableOff := Int64(GetU64(H, 48));
  if (AIndex.EventFileSize < 0) or (Count < 0) or (SeqTotal < Count) or
    (SnapBytes < 0) or (TableOff <> kReplayIndexHeaderSize + SnapBytes) then
    Exit;
  if Count > High(Integer) then
    Exit;
  RecEnd := TableOff + Count * kReplayIndexRecSize;
  if (RecEnd < TableOff) or (RecEnd > IndexSize) then
    Exit;
  if AIndex.EventFileSize > ASize then
    Exit;
  if Gen <> ReplayIndexGen(AEventsPath, AIndex.EventFileSize) then
    Exit;
  { 快照区整段读入（~几十 KiB，远小于记录表 1 MB）；严格解码到 TableOff。 }
  if SnapBytes > 16 * 1024 * 1024 then
    Exit;
  if SnapBytes > 0 then
  begin
    try
      F := Open(AIndexPath, [fmRead]);
      try
        SetLength(SnapB, Integer(SnapBytes));
        F.Seek(kReplayIndexHeaderSize, soBeginning);
        Got := F.Read(SnapB[0], SizeUInt(SnapBytes));
        if Got <> SizeUInt(SnapBytes) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    SnapOff := 0;
    while SnapOff < Integer(SnapBytes) do
    begin
      if not TryDecodeSnapshot(SnapB, SnapOff, Integer(SnapBytes), S) then
        Exit;
      if (S.Seq < 0) or (S.Seq > Count) or (S.MsgCount < 0) then
        Exit;
      N := System.Length(AIndex.Snapshots);
      SetLength(AIndex.Snapshots, N + 1);
      AIndex.Snapshots[N] := S;
    end;
  end;
  LastSnap := System.Length(AIndex.Snapshots) - 1;
  if LastSnap < 0 then
    Exit;
  Last := AIndex.Snapshots[LastSnap];
  RingFirst := Last.Seq;
  RingLast := Last.Seq;
  if System.Length(Last.Ring) > 0 then
  begin
    RingFirst := Last.Ring[0];
    RingLast := Last.Ring[System.Length(Last.Ring) - 1];
    if (RingFirst < 0) or (RingLast < RingFirst) or (RingLast > Count) then
      Exit;
  end;
  Base := Count - AKeepRecords;
  if Base < 0 then
    Base := 0;
  if Last.Seq < Base then
    Base := Last.Seq;
  if RingFirst < Base then
    Base := RingFirst;
  if (Base < 0) or (Base > Count) then
    Exit;
  OldSize := AIndex.EventFileSize;
  OldCount := Count;
  OldSeq := SeqTotal;
  Recs := nil;
  PrevEnd := 0;
  FirstOff := 0;
  { 首记录 + Base-1 边界：首记录保留采样 CRC；边界防止 Base 前记录越界。 }
  if Base > 0 then
  begin
    SetLength(B, kReplayIndexRecSize);
    try
      F := Open(AIndexPath, [fmRead]);
      try
        F.Seek(TableOff, soBeginning);
        Got := F.Read(B[0], kReplayIndexRecSize);
        if Got <> SizeUInt(kReplayIndexRecSize) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    Rec.Offset := GetU64(B, 0);
    Rec.Len := GetU32(B, 8);
    Rec.Crc := GetU32(B, 12);
    if not SampleRecOk(AEventsPath, Rec, AIndex.EventFileSize) then
      Exit;
    try
      F := Open(AIndexPath, [fmRead]);
      try
        F.Seek(TableOff + (Base - 1) * kReplayIndexRecSize, soBeginning);
        Got := F.Read(B[0], kReplayIndexRecSize);
        if Got <> SizeUInt(kReplayIndexRecSize) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    PrevEnd := Int64(GetU64(B, 0)) + Int64(GetU32(B, 8));
    if (PrevEnd <= 0) or (PrevEnd > AIndex.EventFileSize) then
      Exit;
  end;
  N := Count - Base;
  if N > High(Integer) div kReplayIndexRecSize then
    Exit;
  SetLength(Recs, Integer(N));
  if N > 0 then
  begin
    SetLength(B, Integer(N) * kReplayIndexRecSize);
    try
      F := Open(AIndexPath, [fmRead]);
      try
        F.Seek(TableOff + Base * kReplayIndexRecSize, soBeginning);
        Got := F.Read(B[0], SizeUInt(System.Length(B)));
        if Got <> SizeUInt(System.Length(B)) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    P := 0;
    for I := 0 to Integer(N) - 1 do
    begin
      Recs[I].Offset := GetU64(B, Integer(P));
      Inc(P, 8);
      Recs[I].Len := GetU32(B, Integer(P));
      Inc(P, 4);
      Recs[I].Crc := GetU32(B, Integer(P));
      Inc(P, 4);
      if (Recs[I].Len = 0) or
        (Int64(Recs[I].Offset) + Int64(Recs[I].Len) > AIndex.EventFileSize) then
        Exit;
      if I = 0 then
      begin
        FirstOff := Int64(Recs[I].Offset);
        if FirstOff < PrevEnd then
          Exit;
      end
      else
      begin
        PrevEnd := Int64(Recs[I - 1].Offset) + Int64(Recs[I - 1].Len);
        if Int64(Recs[I].Offset) < PrevEnd then
          Exit;
      end;
    end;
    if not SampleRecOk(AEventsPath, Recs[Integer(N) - 1],
      AIndex.EventFileSize) then
      Exit;
    if (Base = 0) and
      (not SampleRecOk(AEventsPath, Recs[0], AIndex.EventFileSize)) then
      Exit;
    if System.Length(Last.Ring) > 0 then
    begin
      if not SampleRecOk(AEventsPath,
        Recs[Integer(RingFirst - Base)], AIndex.EventFileSize) then
        Exit;
      if not SampleRecOk(AEventsPath,
        Recs[Integer(RingLast - Base)], AIndex.EventFileSize) then
        Exit;
    end;
  end;
  { 文件增长：只扫新增字节（与全量加载同口径）。 }
  NewCount := Count;
  NewSeq := SeqTotal;
  if ASize > OldSize then
  begin
    if ASize <= 0 then
      Exit;
    NewSize := ASize - OldSize;
    if (NewSize <= 0) or (NewSize > High(Integer)) then
      Exit;
    try
      F := Open(AEventsPath, [fmRead]);
      try
        SetLength(NewB, 1);
        F.Seek(F.Size - 1, soBeginning);
        if F.Read(NewB[0], 1) <> 1 then
          Exit;
        if NewB[0] <> 10 then
          Exit;
        SetLength(NewB, Integer(NewSize));
        F.Seek(OldSize, soBeginning);
        Got := F.Read(NewB[0], SizeUInt(NewSize));
        if Got <> SizeUInt(NewSize) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    NewRecs := nil;
    P := 0;
    while P < NewSize do
    begin
      LineStart := P;
      while (P < NewSize) and (NewB[P] <> 10) do
        Inc(P);
      if P >= NewSize then
        Exit;
      Inc(P);
      LineLen := Integer(P - LineStart);
      if not SpanBlank(NewB, Integer(LineStart), LineLen) then
      begin
        N := System.Length(NewRecs);
        SetLength(NewRecs, N + 1);
        NewRecs[N].Offset := QWord(OldSize + LineStart);
        NewRecs[N].Len := LongWord(LineLen);
        NewRecs[N].Crc := Crc32Of(NewB[Integer(LineStart)], SizeUInt(LineLen));
        Inc(NewCount);
      end;
      Inc(NewSeq);
    end;
    if System.Length(NewRecs) > 0 then
    begin
      N := System.Length(Recs);
      SetLength(Recs, N + System.Length(NewRecs));
      for I := 0 to System.Length(NewRecs) - 1 do
        Recs[N + I] := NewRecs[I];
    end;
    AExtended := True;
  end;
  AIndex.Gen := Gen;
  AIndex.Count := NewCount;
  AIndex.SeqTotal := NewSeq;
  AIndex.RecordsBase := Base;
  AIndex.OldEventFileSize := OldSize;
  AIndex.OldCount := OldCount;
  AIndex.OldSeqTotal := OldSeq;
  AIndex.EventFileSize := ASize;
  AIndex.Records := Recs;
  Result := rilHit;
end;

{ 头定点更新：写 64 B（CRC 重算）；记录追加从 tableOff + oldCount*16 起。
  先 records 后 header：崩溃夹缝只留下 header 未覆盖的多余尾部字节，
  读侧按 header.count 截断，下次追加从头覆盖。 }
function ReplayIndexAppendRecs(const AIndexPath, AEventsPath: string;
  const AExpectedSize: Int64; const ANewRecords: TReplayEventRecArray;
  const ANewSeqLines: Int64): Boolean;
var
  B: TBytes;
  H: array[0..63] of Byte;
  ASize, TableOff, RecOff, Off, PrevEnd, LastEnd: Int64;
  Count, SeqTotal: Int64;
  I: Integer;
  F: IFile;
  Got: SizeUInt;
  Rec: TReplayEventRec;
begin
  Result := False;
  if (AIndexPath = '') or (AEventsPath = '') or (AExpectedSize < 0) or
    (ANewSeqLines < 0) or (ANewSeqLines < System.Length(ANewRecords)) then
    Exit;
  try
    if not Exists(AIndexPath) then
      Exit;
    ASize := FileSize(AEventsPath);
  except
    Exit;
  end;
  if ASize < AExpectedSize then
    Exit;
  { 只读 64B 头 + 16B 末记录；不把 1 MB 记录表拉进内存。 }
  try
    F := Open(AIndexPath, [fmRead]);
    try
      if F.Size < kReplayIndexHeaderSize then
        Exit;
      SetLength(B, kReplayIndexHeaderSize);
      F.Seek(0, soBeginning);
      Got := F.Read(B[0], kReplayIndexHeaderSize);
      if Got <> SizeUInt(kReplayIndexHeaderSize) then
        Exit;
    finally
      F := nil;
    end;
  except
    Exit;
  end;
  if not Magic6Ok(B) then
    Exit;
  if GetU16(B, 6) <> kReplayIndexVersion then
    Exit;
  Move(B[0], H[0], kReplayIndexHeaderSize);
  if GetU32(H, 60) <> HeaderCrcOf(H) then
    Exit;
  if Int64(GetU64(H, 8)) <> AExpectedSize then
    Exit; { 索引未覆盖写入前尺寸（并发/旁路追加）：交给下次打开扩展 }
  Count := Int64(GetU64(H, 24));
  SeqTotal := Int64(GetU64(H, 32));
  TableOff := Int64(GetU64(H, 48));
  if (Count < 0) or (SeqTotal < Count) or
    (TableOff <> kReplayIndexHeaderSize + Int64(GetU64(H, 40))) then
    Exit;
  RecOff := TableOff + Count * kReplayIndexRecSize;
  if (RecOff < TableOff) or (RecOff > FileSize(AIndexPath)) then
    Exit;
  PrevEnd := AExpectedSize;
  if Count > 0 then
  begin
    try
      F := Open(AIndexPath, [fmRead]);
      try
        SetLength(B, kReplayIndexRecSize);
        F.Seek(RecOff - kReplayIndexRecSize, soBeginning);
        Got := F.Read(B[0], kReplayIndexRecSize);
        if Got <> SizeUInt(kReplayIndexRecSize) then
          Exit;
      finally
        F := nil;
      end;
    except
      Exit;
    end;
    Rec.Offset := GetU64(B, 0);
    Rec.Len := GetU32(B, 8);
    Rec.Crc := GetU32(B, 12);
    if (Int64(Rec.Offset) + Int64(Rec.Len) > AExpectedSize) then
      Exit;
    PrevEnd := Int64(Rec.Offset) + Int64(Rec.Len);
  end;
  if GetU64(H, 16) <> ReplayIndexGen(AEventsPath, AExpectedSize) then
    Exit;
  LastEnd := PrevEnd;
  for I := 0 to System.Length(ANewRecords) - 1 do
  begin
    Rec := ANewRecords[I];
    if (Rec.Len = 0) or (Int64(Rec.Offset) < PrevEnd) or
      (Int64(Rec.Offset) + Int64(Rec.Len) > ASize) then
      Exit;
    PrevEnd := Int64(Rec.Offset) + Int64(Rec.Len);
    LastEnd := PrevEnd;
  end;
  if System.Length(ANewRecords) = 0 then
    LastEnd := AExpectedSize;
  if LastEnd > ASize then
    Exit; { 记录不得越过文件尾；尾部空白行由 ANewSeqLines 单独计数 }
  { 追加记录 + 更新头（同一句柄；先记录后头） }
  try
    F := Open(AIndexPath, [fmRead, fmWrite]);
    try
      F.Seek(RecOff, soBeginning);
      Off := RecOff;
      for I := 0 to System.Length(ANewRecords) - 1 do
      begin
        Rec := ANewRecords[I];
        SetLength(B, kReplayIndexRecSize);
        PutU64(B, 0, Rec.Offset);
        PutU32(B, 8, Rec.Len);
        PutU32(B, 12, Rec.Crc);
        if F.Write(B[0], kReplayIndexRecSize) <> SizeUInt(kReplayIndexRecSize) then
          Exit;
        Inc(Off, kReplayIndexRecSize);
      end;
      Inc(Count, System.Length(ANewRecords));
      Inc(SeqTotal, ANewSeqLines);
      PutU64(H, 8, QWord(ASize));
      PutU64(H, 24, QWord(Count));
      PutU64(H, 32, QWord(SeqTotal));
      { flags 只在旧索引已完整覆盖时保持；追加后仍覆盖到新文件尾 }
      PutU32(H, 56, 1);
      PutU32(H, 60, 0);
      PutU32(H, 60, HeaderCrcOf(H));
      F.Seek(0, soBeginning);
      if F.Write(H[0], kReplayIndexHeaderSize) <> SizeUInt(kReplayIndexHeaderSize) then
        Exit;
    finally
      F := nil;
    end;
  except
    Exit;
  end;
  Result := True;
end;

function ReplayIndexAppendLines(const AIndexPath, AEventsPath: string;
  const AExpectedSize: Int64; const ALines: TStringArray): Boolean;
var
  Recs: TReplayEventRecArray;
  I, N: Integer;
  Off: Int64;
begin
  Result := False;
  if (AIndexPath = '') or (AEventsPath = '') or (AExpectedSize < 0) then
    Exit;
  if System.Length(ALines) = 0 then
    Exit(True);
  SetLength(Recs, System.Length(ALines));
  Off := AExpectedSize;
  for I := 0 to System.Length(ALines) - 1 do
  begin
    N := System.Length(ALines[I]);
    { 每行必须恰以 '\n' 收尾（写侧 AssembleWALLine 契约；否则索引不更新） }
    if (N = 0) or (ALines[I][N] <> #10) or
      (Pos(#10, Copy(ALines[I], 1, N - 1)) > 0) then
      Exit;
    Recs[I] := ReplayLineRec(ALines[I], QWord(Off));
    Inc(Off, N);
  end;
  Result := ReplayIndexAppendRecs(AIndexPath, AEventsPath, AExpectedSize,
    Recs, System.Length(ALines));
end;

end.
