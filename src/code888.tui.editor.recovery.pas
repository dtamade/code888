unit code888.tui.editor.recovery;

{**
 * T8.2 L1 — 编辑器崩溃恢复的 swap 记录与原子存储（纯模型层）。
 *
 * 目标：崩溃（kill -9 / 断电）后不丢未保存编辑。nvim 用 swapfile +
 * persistent undo；本仓不复制其实现，而是用既有 core 单源：
 *   · JsonBuilder / JsonParse  —— 记录编解码（转义单源）
 *   · WriteAtomic             —— 临时文件 + rename，绝不半写
 *   · ReadDir / Remove        —— 扫描与清理
 *
 * 记录内容 = 当前整篇文本 + 路径 + caret + 文档版本 + 时间戳。
 * 不存 undo 历史（IInputEditor 未暴露 SaveToBytes，且恢复「最近一次快照
 * 的文本」已满足「不丢未保存编辑」的底线；undo 历史持久化留后续刀）。
 *
 * 纪律：
 *   · 所有磁盘失败 fail-soft（读/写/删均返回 Bool 或空，不抛给 UI）；
 *   · 损坏 JSON / 缺字段 / 超帽 / 超期一律判为「无有效恢复」，绝不把
 *     半写内容当恢复结果；
 *   · 路径用 FNV-1a 稳定哈希，避免把绝对路径写进文件名；
 *   · 零线程、零全局态：调用方（loop）负责节流与投递。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.text.conv;

const
  { swap 单文件帽：1MiB 文本 + 记录开销留余量；超限不写（fail-soft）。 }
  kEditorRecoveryMaxBytes = 2 * 1024 * 1024;
  { 默认超期：7 天。超期记录扫描时判为不可恢复并清理。 }
  kEditorRecoveryMaxAgeMs = 7 * 24 * 60 * 60 * 1000;
  { T8.2：快照节流窗可配置（默认 2s；env 覆盖在 loop 侧归一，本单元保持纯）。
    钳制范围防误配：过小会打爆 IO，过大失去崩溃保护。 }
  kEditorRecoveryIntervalMs = 2000;
  kEditorRecoveryMinIntervalMs = 200;
  kEditorRecoveryMaxIntervalMs = 60000;

type
  TEditorRecoveryRecord = record
    Path: string;
    Content: string;
    CaretByte: Int64;
    DocVersion: Int64;
    TimestampMs: Int64;
  end;

  TEditorRecoveryArray = array of TEditorRecoveryRecord;

{ 前置闸门：仅时间 + 脏态，**不含任何内容参数**。loop 在它返回 False
  时必须直接 Exit，连 EditorContentText / WyHashStr 都不调用 —— R997
  性能红线：1MiB 整篇拷贝 + 哈希实测 ≈615µs，不得每拍执行。 }
{ 节流窗钳制：0/负/超界 → 默认 2000ms（fail-soft，不报错）。 }
function EditorRecoveryClampInterval(AIntervalMs: Int64): Int64;
function EditorRecoveryGateOpen(ADirtyKind: Integer;
  ANowMs, ALastMs: Int64): Boolean; overload;
function EditorRecoveryGateOpen(ADirtyKind: Integer;
  ANowMs, ALastMs, AIntervalMs: Int64): Boolean; overload;

{ 是否应在本次 tick 写快照（纯判据，loop 与门测同源）。
  ADirtyKind >0 才写；AIntervalMs 节流；内容哈希与上次相同则跳过。 }
function EditorRecoveryShouldSnapshot(ADirtyKind: Integer;
  ANowMs, ALastMs: Int64; AContentHash, ALastHash: QWord): Boolean; overload;
function EditorRecoveryShouldSnapshot(ADirtyKind: Integer;
  ANowMs, ALastMs: Int64; AContentHash, ALastHash: QWord;
  AIntervalMs: Int64): Boolean; overload;

{ 记录 → JSON（转义单源）。 }
function EditorRecoveryEncode(const ARec: TEditorRecoveryRecord): string;
{ JSON → 记录。损坏/缺字段 → False 且 ARec 清零。 }
function EditorRecoveryDecode(const AJson: string;
  out ARec: TEditorRecoveryRecord): Boolean;

{ swap 文件名（FNV-1a 稳定哈希，无路径分隔符）。 }
function EditorRecoverySwapName(const APath: string): string;
{ 目录下完整路径。 }
function EditorRecoverySwapPath(const ADir, APath: string): string;

{ 原子写。超帽 / 空路径 / IO 失败 → False，绝不半写。 }
function EditorRecoverySave(const ADir: string;
  const ARec: TEditorRecoveryRecord): Boolean;
{ 读单条。不存在 / 超帽 / 损坏 / 超期 → False（ANowMs 传当前时间）。 }
function EditorRecoveryLoad(const ADir, APath: string; ANowMs: Int64;
  out ARec: TEditorRecoveryRecord): Boolean;
{ 删除。不存在视为成功。 }
function EditorRecoveryDelete(const ADir, APath: string): Boolean;

{ 扫描目录内所有 *.swap，返回有效（未损坏、未超期）记录；
  顺带删除超期/损坏文件，保证不留垃圾。 }
function EditorRecoveryScan(const ADir: string; ANowMs: Int64):
  TEditorRecoveryArray;

implementation

function EditorRecoveryClampInterval(AIntervalMs: Int64): Int64;
begin
  Result := AIntervalMs;
  if (Result <= 0) or (Result > kEditorRecoveryMaxIntervalMs) then
    Result := kEditorRecoveryIntervalMs
  else if Result < kEditorRecoveryMinIntervalMs then
    Result := kEditorRecoveryMinIntervalMs;
end;

function EditorRecoveryGateOpen(ADirtyKind: Integer;
  ANowMs, ALastMs, AIntervalMs: Int64): Boolean;
begin
  Result := False;
  if ADirtyKind <= 0 then
    Exit;                              { 未开面(-1)/clean(0)：零 IO }
  if (ALastMs <> 0) and
    (ANowMs - ALastMs < EditorRecoveryClampInterval(AIntervalMs)) then
    Exit;                              { 节流窗（默认 2s，可配置） }
  Result := True;
end;

function EditorRecoveryGateOpen(ADirtyKind: Integer;
  ANowMs, ALastMs: Int64): Boolean;
begin
  Result := EditorRecoveryGateOpen(ADirtyKind, ANowMs, ALastMs,
    kEditorRecoveryIntervalMs);
end;

function EditorRecoveryShouldSnapshot(ADirtyKind: Integer;
  ANowMs, ALastMs: Int64; AContentHash, ALastHash: QWord;
  AIntervalMs: Int64): Boolean;
begin
  Result := False;
  if not EditorRecoveryGateOpen(ADirtyKind, ANowMs, ALastMs, AIntervalMs) then
    Exit;
  if (ALastMs <> 0) and (AContentHash = ALastHash) then
    Exit;                              { 内容未变：不重复写 }
  Result := True;
end;

function EditorRecoveryShouldSnapshot(ADirtyKind: Integer;
  ANowMs, ALastMs: Int64; AContentHash, ALastHash: QWord): Boolean;
begin
  Result := EditorRecoveryShouldSnapshot(ADirtyKind, ANowMs, ALastMs,
    AContentHash, ALastHash, kEditorRecoveryIntervalMs);
end;

function Fnv1aHex(const S: string): string;
var
  H: QWord;
  I: Integer;
begin
  H := 14695981039346656037;
  for I := 1 to System.Length(S) do
  begin
    H := H xor Ord(S[I]);
    H := H * 1099511628211;
  end;
  Result := UIntToStr(H);
end;

function EditorRecoverySwapName(const APath: string): string;
begin
  Result := 'e-' + Fnv1aHex(APath) + '.swap';
end;

function EditorRecoverySwapPath(const ADir, APath: string): string;
begin
  Result := PathJoin2(ADir, EditorRecoverySwapName(APath));
end;

function EditorRecoveryEncode(const ARec: TEditorRecoveryRecord): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(SizeUInt(System.Length(ARec.Content)) + 256);
  B.BeginObject;
  B.StrField('path', ARec.Path);
  B.StrField('content', ARec.Content);
  B.Key('caret'); B.Int(ARec.CaretByte);
  B.Key('version'); B.Int(ARec.DocVersion);
  B.Key('ts'); B.Int(ARec.TimestampMs);
  B.EndObject;
  Result := B.ToString;
end;

function EditorRecoveryDecode(const AJson: string;
  out ARec: TEditorRecoveryRecord): Boolean;
var
  D: IJsonDocument;
  R: TJsonValue;
begin
  ARec.Path := '';
  ARec.Content := '';
  ARec.CaretByte := 0;
  ARec.DocVersion := 0;
  ARec.TimestampMs := 0;
  Result := False;
  if AJson = '' then
    Exit;
  D := JsonParse(AJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit;
  R := D.Root;
  if (not R.ObjectHas('path')) or (not R.ObjectHas('content')) or
    (not R.ObjectHas('ts')) then
    Exit;
  ARec.Path := JsonStrField(R, 'path');
  ARec.Content := JsonStrField(R, 'content');
  ARec.CaretByte := JsonIntField(R, 'caret', 0);
  ARec.DocVersion := JsonIntField(R, 'version', 0);
  ARec.TimestampMs := JsonIntField(R, 'ts', 0);
  { 空路径 = 半写/损坏；时间戳 <=0 无效。内容允许为空（空文件是合法态）。 }
  Result := (ARec.Path <> '') and (ARec.TimestampMs > 0);
  if not Result then
  begin
    ARec.Path := '';
    ARec.Content := '';
  end;
end;

function EditorRecoverySave(const ADir: string;
  const ARec: TEditorRecoveryRecord): Boolean;
var
  LJson, LPath: string;
  LBytes: TBytes;
begin
  Result := False;
  if (ADir = '') or (ARec.Path = '') then
    Exit;
  LJson := EditorRecoveryEncode(ARec);
  if System.Length(LJson) > kEditorRecoveryMaxBytes then
    Exit;
  LBytes := StringToBytes(LJson);
  LPath := EditorRecoverySwapPath(ADir, ARec.Path);
  try
    MkdirAll(ADir);
    WriteAtomic(LPath, LBytes);
    Result := True;
  except
    Result := False;
  end;
end;

function EditorRecoveryLoad(const ADir, APath: string; ANowMs: Int64;
  out ARec: TEditorRecoveryRecord): Boolean;
var
  LPath, LText: string;
  LSize: Int64;
begin
  Result := False;
  ARec.Path := '';
  ARec.Content := '';
  ARec.CaretByte := 0;
  ARec.DocVersion := 0;
  ARec.TimestampMs := 0;
  if (ADir = '') or (APath = '') then
    Exit;
  LPath := EditorRecoverySwapPath(ADir, APath);
  try
    if not Exists(LPath) then
      Exit;
    LSize := FileSize(LPath);
    if (LSize <= 0) or (LSize > kEditorRecoveryMaxBytes) then
      Exit;
    LText := ReadFileText(LPath);
  except
    Exit;
  end;
  if not EditorRecoveryDecode(LText, ARec) then
    Exit;
  { 恢复记录必须属于该文件；超期视为无效并删除。 }
  if ARec.Path <> APath then
  begin
    ARec := Default(TEditorRecoveryRecord);   { T8.3：失败出口不留下解码出的脏记录 }
    Exit;
  end;
  if (ANowMs > 0) and (ARec.TimestampMs > 0) and
    (ANowMs - ARec.TimestampMs > kEditorRecoveryMaxAgeMs) then
  begin
    try
      Remove(LPath);
    except
      { 清理失败不阻断判无效 }
    end;
    ARec := Default(TEditorRecoveryRecord);   { T8.3：超期判无效时清空出参，
      否则调用方在 Result=False 后仍可能拿到超期内容（真缺陷，门测实锤） }
    Result := False;
    Exit;
  end;
  Result := True;
end;

function EditorRecoveryDelete(const ADir, APath: string): Boolean;
var
  LPath: string;
begin
  Result := True;
  if (ADir = '') or (APath = '') then
    Exit;
  LPath := EditorRecoverySwapPath(ADir, APath);
  try
    if Exists(LPath) then
      Remove(LPath);
  except
    Result := False;
  end;
end;

function EditorRecoveryScan(const ADir: string; ANowMs: Int64):
  TEditorRecoveryArray;
var
  LEntries: TDirEntryArray;
  LFull, LText: string;
  LRec: TEditorRecoveryRecord;
  LI, LN: Integer;
begin
  Result := nil;
  if ADir = '' then
    Exit;
  try
    if not Exists(ADir) then
      Exit;
    LEntries := ReadDir(ADir);
  except
    Exit;
  end;
  LN := 0;
  for LI := 0 to System.High(LEntries) do
  begin
    { 只认 .swap **后缀**：旧 Pos 子串匹配会把 `x.swap.bak` / `notes.swap.txt`
      等无关文件也读进来并按「损坏」删掉（数据安全单元不得过度清理）。
      文件名由 EditorRecoverySwapName 产出，恒以 .swap 结尾。 }
    if System.Copy(LEntries[LI].Name,
      System.Length(LEntries[LI].Name) - 4, 5) <> '.swap' then
      Continue;
    LFull := PathJoin2(ADir, LEntries[LI].Name);
    LText := '';
    try
      if FileSize(LFull) > kEditorRecoveryMaxBytes then
      begin
        Remove(LFull);
        Continue;
      end;
      LText := ReadFileText(LFull);
    except
      Continue;
    end;
    if not EditorRecoveryDecode(LText, LRec) then
    begin
      try
        Remove(LFull);
      except
      end;
      Continue;
    end;
    if (ANowMs > 0) and
      (ANowMs - LRec.TimestampMs > kEditorRecoveryMaxAgeMs) then
    begin
      try
        Remove(LFull);
      except
      end;
      Continue;
    end;
    if System.Length(Result) <= LN then
      System.SetLength(Result, LN + 4);
    Result[LN] := LRec;
    Inc(LN);
  end;
  System.SetLength(Result, LN);
end;

end.
