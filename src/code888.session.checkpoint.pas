{**
 * session.checkpoint — 多域检查点（Wave 3 刀 10）。
 *
 * 每 prompt 检查点（FS 重写点快照 + hunk 增量 patch + git HEAD/index 联合恢复）+
 * rollback(N)（丢最后 N turns）+ archive（含子孙）+ checkpoints.json 列表索引。
 *
 * 分层：本单元只拥有会话目录下 `checkpoints/` 的读写（core.fs）；git/工作区
 * 一律经调用方注入的 `ICheckpointHost`（端口在消费方定义、装配方实现——与
 * runtime ISubagentHost 同形）。Host=nil 时退化为轨迹检查点（水位 + 事件，
 * FS/git 为空，恢复标记 fs_restored=false，诚实不装）。
 *
 * 不变量：永不改写 events.jsonl——回滚 = 追加 `checkpoint_rolled_back`
 * marker + 内存截断；Load 经 kept 后缀 fold（与 meta_compacted 同形，
 * 见 session.core RebuildMessagesFromEvents）。索引是缓存：每检查点自带
 * meta.json，checkpoints.json 损坏/缺失即扫目录重建（D19 meta-可重建 doctrine）。
 *
 * 对照（§0.3）：codex rollback（借 user-turn 边界语义：按 user 消息数，
 * 超量 clamp 留预上下文）+ grok checkpoint（借 FS+git 联合语义）；
 * 拒 opencode SQLite（D19：JSON 索引）；拒改写历史（marker+fold）。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

unit code888.session.checkpoint;

interface

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  nextpas.core.time,
  code888.protocol,
  code888.session.core,
  code888.session.index;

const
  { 单检查点 patch 上限（超截断 + PatchTruncated 置位；快照拷贝不受限） }
  CHECKPOINT_PATCH_MAX = 32768;
  { 单检查点文件数上限（超截断 + FilesTruncated 置位，fail-open 索引诚实） }
  CHECKPOINT_FILES_MAX = 1024;
  { M-P2F1 检查点 FTS（R-G29；拒 SQLite，D19 缓存 doctrine）：
    摘要面倒排索引，落盘 `checkpoints/fts.json` 缓存（{version:1, docs:[...]}），
    缺失/损坏/失配即全量重建（与 checkpoints.json 同 doctrine）。
    索引面 = label + 文件 relpath（双轨分离：快照文件内容不进索引，
    借 grok `Meta 轻量 picker + 本体点查`；拒 codex rg 子进程全文）。
    查询 = AND 首选 + OR 兜底（借 grok 查询形）；召回上限
    kCkptFtsRecallMax；空 query 即全量列表。 }
  CHECKPOINT_FTS_VERSION = 1;
  CHECKPOINT_FTS_FILE = 'fts.json';
  kCkptFtsRecallMax = 50;
  kCkptFtsMinTokenLen = 2;

type
  { 检查点宿主端口（装配方实现；nil 宿主 = 轨迹模式） }
  ICheckpointHost = interface
    ['{C8C88801-0D22-4F18-9B01-C0DE888F0010}']
    { 工作区根（绝对路径；Rel 与之互转） }
    function WorkRoot: string;
    { Rel → 绝对路径 }
    function ResolvePath(const ARel: string): string;
    { Abs → Rel（不在根下返 False） }
    function ToRel(const AAbsPath: string; out ARel: string): Boolean;
    { 当前脏文件（绝对路径；False=不支持 → 轨迹模式） }
    function ListDirtyFiles(out AAbsPaths: TStringArray): Boolean;
    { HEAD oid（False=无仓库/不可读 → 空串） }
    function GetHeadOid(out AOid: string): Boolean;
    { 暂存区摘要（False → 空串；恢复不依赖其精确重放） }
    function GetIndexDigest(out ADigest: string): Boolean;
    { 工作区相对 HEAD 的补丁（hunk 增量审计；False → 空串） }
    function GetWorkdirPatch(out APatch: string): Boolean;
    { 是否跟踪文件（未跟踪新建恢复=删除） }
    function IsTracked(const AAbsPath: string): Boolean;
    { 联合恢复：tracked 路径工作区+暂存区同归 AHeadOid
     （core.git CheckoutPaths 语义） }
    function RestoreTracked(const AHeadOid: string; out AErr: string): Boolean;
  end;

  TCheckpointFile = record
    RelPath: string;
    Existed: Boolean;
    Size: Int64;
  end;
  TCheckpointFileArray = array of TCheckpointFile;

  TCheckpoint = record
    Id: string;
    SessionId: string;
    Ts: string;
    ALabel: string;
    { 轨迹水位（创建时 EventCount/MessageCount；回滚目标比较用） }
    Seq: Integer;
    MessageCount: Integer;
    HeadOid: string;
    IndexDigest: string;
    Patch: string;
    PatchTruncated: Boolean;
    Files: TCheckpointFileArray;
    FilesTruncated: Boolean;
  end;
  TCheckpointArray = array of TCheckpoint;

  TCheckpointManager = class
  private
    FSessionDir: string;
    FSessionId: string;
    FHost: ICheckpointHost;
    function CheckpointsDir: string;
    function CheckpointDir(const AId: string): string;
    { W7 单检查点暂存：staging-<id> 隔离并发 CreateCheckpoint 互抢
     （旧全局 staging 同会话两线程互偷文件；名含 'staging-' 前缀，
      IsValidCheckpointId 恒假，RebuildIndex 跳过）。 }
    function StageDir(const ACheckpointId: string): string;
    function IndexPath: string;
    function CheckSession(ASession: TSession; out Err: string): Boolean;
    function SnapshotFiles(out AFiles: TCheckpointFileArray;
      out ATruncated: Boolean; const ACheckpointId: string;
      out Err: string): Boolean;
    function WriteCheckpointMeta(const CP: TCheckpoint; out Err: string): Boolean;
    function RebuildIndex(out Err: string): Boolean;
    function FindCheckpoint(const AId: string; out CP: TCheckpoint): Boolean;
    { M-P2F1 fts.json 缓存面（派生缓存，原子发布；D19 同 doctrine） }
    function WriteFtsIndex(const AList: TCheckpointArray;
      out Err: string): Boolean;
    function ReadFtsIndex(out AIds, ATexts: TStringArray;
      out Err: string): Boolean;
    function RebuildFtsIndex(out Err: string): Boolean;
    function MatchFtsIndex(const AIds, ATexts: TStringArray;
      const AQueryToks: TStringArray; const ARawQuery: string;
      ARequireAll: Boolean;
      out AList: TCheckpointArray; out Err: string): Boolean;
    function ScanCheckpointsLinear(const AQueryToks: TStringArray;
      const ARawQuery: string; ARequireAll: Boolean;
      out AList: TCheckpointArray;
      out Err: string): Boolean;
    { M-P2F1 两遍选路（先 AND 后 OR；索引面/线性面各走一遍） }
    function FindCheckpointsTwoPass(
      const AUseIndex: Boolean; const AIds, ATexts: TStringArray;
      const AQueryToks: TStringArray; const ARawQuery: string;
      out AList: TCheckpointArray; out Err: string): Boolean;
    function RestoreCheckpointFiles(const CP: TCheckpoint;
      out AFSRestored: Boolean; out Err: string): Boolean;
    function CreateCheckpointInner(ASession: TSession; const ALabel: string;
      out CP: TCheckpoint; out Err: string): Boolean;
  public
    { ASessionDir = 会话持久目录（TSession.PersistDir）；AHost 可 nil }
    constructor Create(const ASessionDir, ASessionId: string;
      AHost: ICheckpointHost);
    { 创建检查点（快照 + 索引 + checkpoint_created 事件）；False=Err 有因 }
    function CreateCheckpoint(ASession: TSession; const ALabel: string;
      out CP: TCheckpoint; out Err: string): Boolean;
    { 丢最后 ATurns 个 user-turn（codex 边界语义；先落 pre-rollback 点）；
      ACheckpointId = 恢复到的检查点（''=仅轨迹） }
    function RollbackTurns(ASession: TSession; ATurns: Integer;
      out ACheckpointId: string; out Err: string): Boolean;
    { 回到指定检查点（FS+git+轨迹联合；先落 pre-rollback 点） }
    function RollbackTo(ASession: TSession; const ACheckpointId: string;
      out Err: string): Boolean;
    { 归档自身 + 子孙（parent 链）到 _archived；AMovedIds 为搬迁 id 表。
      成功即对传入会话 DisablePersist（析构不再重建旧目录；其余指向
      被归档会话的存活句柄调用方自负——与 DeleteSession 同约） }
    function ArchiveSession(ASession: TSession; out AMovedIds: TStringArray;
      out Err: string): Boolean;
    function ListCheckpoints(out AList: TCheckpointArray;
      out Err: string): Boolean;
    function CheckpointCount: Integer;
    { M-P2F1 检查点 FTS 检索（R-G29；摘要面 label + 文件 relpath 倒排，
      快照文件内容不进索引；空 query 即全量列表；索引缺失/损坏即重建，
      重建失败即线性回退全扫，fail-open 永不抛 False）。 }
    function FindCheckpoints(const AQuery: string; out AList: TCheckpointArray;
      out Err: string): Boolean;
  end;

function EmptyCheckpoint: TCheckpoint;
function IsValidCheckpointId(const AId: string): Boolean;
{ T-32：崩溃续跑前丢弃 intent 水位（AKeepMessages）之后的残留消息，
  追加 `resume_partial` marker；无残留零动作。返回丢弃条数。 }
function DropResumePartial(ASession: TSession; AKeepMessages: Integer;
  const ATurn: string): Integer;
{ S-T4 分词单源：门测直驱（委托 index.FtsTokenize；实现见实现区）。 }
function CkptFtsTokenize(const S: string; out ATokens: TStringArray): Boolean;
{ R726 git 恢复失败文案单源（RollbackTurns/RollbackTo 双腿手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kCkptGitRestoreFailedPrefix = 'checkpoint: git restore failed: ';
function CkptGitRestoreFailedText(const AErr: string): string;
{ R727 无可丢文案单源（RollbackTurns/RollbackTo 双腿手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kCkptNothingToDropText = 'checkpoint: nothing to drop';
function CkptNothingToDropText: string;
const
  kCkptFtsCorruptText = 'checkpoint: fts corrupt';
function CkptFtsCorruptText: string;
const
  kCkptPrefix = 'checkpoint: ';
function CkptText(const AWhat: string): string;
function CkptFailText(const AWhat, ADetail: string): string;
{ M32：检查点 meta 反序列化（纯函数，门测直驱）。**拒绝不安全 rel 路径**：
  绝对路径与含 `..` 段的 rel 一律整体拒绝（fail-closed），否则回滚会用它
  拼 ResolvePath / CheckpointDir 路径 → 任意写/删。 }
function TryCheckpointFromJSON(const S: string; out CP: TCheckpoint): Boolean;

implementation

{ R726 git 恢复失败文案单源实现（与 kCkptGitRestoreFailedPrefix 同词；改词即两腿同红）。 }
function CkptGitRestoreFailedText(const AErr: string): string;
begin
  Result := kCkptGitRestoreFailedPrefix + AErr;
end;

{ R727 无可丢文案单源实现（与 kCkptNothingToDropText 同词；改词即两腿同红）。 }
function CkptNothingToDropText: string;
begin
  Result := kCkptNothingToDropText;
end;

function CkptFtsCorruptText: string;
begin
  Result := kCkptFtsCorruptText;
end;
function CkptText(const AWhat: string): string;
begin
  Result := kCkptPrefix + AWhat;
end;
function CkptFailText(const AWhat, ADetail: string): string;
begin
  Result := kCkptPrefix + AWhat + ': ' + ADetail;
end;

function EmptyCheckpoint: TCheckpoint;
begin
  Result.Id := '';
  Result.SessionId := '';
  Result.Ts := '';
  Result.ALabel := '';
  Result.Seq := 0;
  Result.MessageCount := 0;
  Result.HeadOid := '';
  Result.IndexDigest := '';
  Result.Patch := '';
  Result.PatchTruncated := False;
  SetLength(Result.Files, 0);
  Result.FilesTruncated := False;
end;

function DropResumePartial(ASession: TSession; AKeepMessages: Integer;
  const ATurn: string): Integer;
begin
  Result := 0;
  if ASession = nil then
    Exit;
  Result := ASession.MessageCount - AKeepMessages;
  if Result <= 0 then
  begin
    Result := 0;
    Exit;
  end;
  ASession.DropRolledBack(Result, 'journal:' + ATurn, 'resume_partial',
    False, False);
end;

function IsValidCheckpointId(const AId: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(AId) < 4) or (Copy(AId, 1, 2) <> 'c-') then
    Exit;
  for I := 3 to Length(AId) do
    if not (AId[I] in ['0'..'9', 'A'..'Z', 'a'..'z', '-']) then
      Exit;
  Result := True;
end;

function NewCheckpointId(ASeq: Integer): string;
begin
  Result := 'c-' + FormatDateTime('%Y%m%dT%H%M%S', DateTimeNow) + '-' +
    IntToStr(GetTickCount64 mod 1000000) + '-' + IntToStr(ASeq);
end;

function CheckpointNowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

{ ── JSON 编解码（索引缓存；坏行宽容跳过，调用方扫目录重建） ── }

procedure WriteCheckpointJson(B: IJsonBuilder; const CP: TCheckpoint);
var
  I: Integer;
begin
  B.BeginObject;
  B.Key('id'); B.Str(CP.Id);
  B.Key('session_id'); B.Str(CP.SessionId);
  B.Key('ts'); B.Str(CP.Ts);
  B.Key('label'); B.Str(CP.ALabel);
  B.Key('seq'); B.Int(CP.Seq);
  B.Key('message_count'); B.Int(CP.MessageCount);
  B.Key('head_oid'); B.Str(CP.HeadOid);
  B.Key('index_digest'); B.Str(CP.IndexDigest);
  B.Key('patch_truncated'); B.Bool(CP.PatchTruncated);
  B.Key('files_truncated'); B.Bool(CP.FilesTruncated);
  B.Key('patch'); B.Str(CP.Patch);
  B.Key('files');
  B.BeginArray;
  for I := 0 to High(CP.Files) do
  begin
    B.BeginObject;
    B.Key('rel'); B.Str(CP.Files[I].RelPath);
    B.Key('existed'); B.Bool(CP.Files[I].Existed);
    B.Key('size'); B.Int(CP.Files[I].Size);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
end;

function CheckpointToJSON(const CP: TCheckpoint): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(512);
  WriteCheckpointJson(B, CP);
  Result := B.ToString;
end;

function ViewToStrLocal(const V: TJsonValue): string;
begin
  Result := V.AsStr.ToString;
end;

function TryCheckpointFromJSON(const S: string; out CP: TCheckpoint): Boolean;
var
  Doc: IJsonDocument;
  R, F, Item: TJsonValue;
  N, K: UInt32;
  LRel: string;
begin
  Result := False;
  CP := EmptyCheckpoint;
  Doc := JsonParse(S);
  if Doc.HasError then
    Exit;
  R := Doc.Root;
  if not R.IsObject then
    Exit;
  if not R.ObjectHas('id') then
    Exit;
  CP.Id := ViewToStrLocal(R.ObjectGet('id'));
  if not IsValidCheckpointId(CP.Id) then
    Exit;
  if R.ObjectHas('session_id') then
    CP.SessionId := ViewToStrLocal(R.ObjectGet('session_id'));
  if R.ObjectHas('ts') then
    CP.Ts := ViewToStrLocal(R.ObjectGet('ts'));
  if R.ObjectHas('label') then
    CP.ALabel := ViewToStrLocal(R.ObjectGet('label'));
  if R.ObjectHas('seq') then
    CP.Seq := Integer(R.ObjectGet('seq').AsInt);
  if R.ObjectHas('message_count') then
    CP.MessageCount := Integer(R.ObjectGet('message_count').AsInt);
  if R.ObjectHas('head_oid') then
    CP.HeadOid := ViewToStrLocal(R.ObjectGet('head_oid'));
  if R.ObjectHas('index_digest') then
    CP.IndexDigest := ViewToStrLocal(R.ObjectGet('index_digest'));
  if R.ObjectHas('patch') then
    CP.Patch := ViewToStrLocal(R.ObjectGet('patch'));
  if R.ObjectHas('patch_truncated') then
    CP.PatchTruncated := R.ObjectGet('patch_truncated').AsBool;
  if R.ObjectHas('files_truncated') then
    CP.FilesTruncated := R.ObjectGet('files_truncated').AsBool;
  SetLength(CP.Files, 0);
  if R.ObjectHas('files') then
  begin
    F := R.ObjectGet('files');
    if F.IsArray then
    begin
      { N=0 空数组：1..N 直接跳过（UInt32 下溢禁区） }
      N := F.ArrayLen;
      for K := 1 to N do
      begin
        Item := F.ArrayGet(K - 1);
        if not Item.IsObject or not Item.ObjectHas('rel') then
          Continue;
        LRel := ViewToStrLocal(Item.ObjectGet('rel'));
        { M32（2026-11-26 全仓审查）：rel 必须是安全相对路径。绝对路径或含
          `..` 段会在回滚时被拼成仓库外路径（Existed=true 写穿、false 删除），
          故整份 meta fail-closed 拒绝（不静默跳过单条，避免半可信索引）。 }
        if (LRel = '') or PathIsAbsolute(LRel) or PathHasDotDotSegment(LRel) then
        begin
          CP := EmptyCheckpoint;
          Exit;
        end;
        SetLength(CP.Files, Length(CP.Files) + 1);
        CP.Files[High(CP.Files)].RelPath := LRel;
        CP.Files[High(CP.Files)].Existed := False;
        CP.Files[High(CP.Files)].Size := 0;
        if Item.ObjectHas('existed') then
          CP.Files[High(CP.Files)].Existed :=
            Item.ObjectGet('existed').AsBool;
        if Item.ObjectHas('size') then
          CP.Files[High(CP.Files)].Size := Item.ObjectGet('size').AsInt;
      end;
    end;
  end;
  Result := True;
end;

{ ── manager ── }

constructor TCheckpointManager.Create(const ASessionDir, ASessionId: string;
  AHost: ICheckpointHost);
begin
  inherited Create;
  FSessionDir := ASessionDir;
  FSessionId := ASessionId;
  FHost := AHost;
end;

function TCheckpointManager.CheckpointsDir: string;
begin
  Result := PathJoin2(FSessionDir, 'checkpoints');
end;

function TCheckpointManager.CheckpointDir(const AId: string): string;
begin
  Result := PathJoin2(CheckpointsDir, AId);
end;

function TCheckpointManager.IndexPath: string;
begin
  Result := PathJoin2(CheckpointsDir, 'checkpoints.json');
end;

function TCheckpointManager.CheckSession(ASession: TSession;
  out Err: string): Boolean;
begin
  Result := False;
  Err := '';
  if ASession = nil then
  begin
    Err := CkptText('nil session');
    Exit;
  end;
  if ASession.Id <> FSessionId then
  begin
    Err := CkptText('session id mismatch');
    Exit;
  end;
  if not ASession.PersistEnabled then
  begin
    Err := CkptText('session not persisted');
    Exit;
  end;
  if ASession.PersistDir <> FSessionDir then
  begin
    Err := CkptText('session dir mismatch');
    Exit;
  end;
  Result := True;
end;

function TCheckpointManager.StageDir(const ACheckpointId: string): string;
begin
  Result := PathJoin2(CheckpointsDir, 'staging-' + ACheckpointId);
end;

function TCheckpointManager.SnapshotFiles(out AFiles: TCheckpointFileArray;
  out ATruncated: Boolean; const ACheckpointId: string;
  out Err: string): Boolean;
var
  AbsList: TStringArray;
  I: Integer;
  Rel, Abs, Dst, DstDir: string;
  Rec: TCheckpointFile;
begin
  Result := False;
  SetLength(AFiles, 0);
  ATruncated := False;
  Err := '';
  if FHost = nil then
    Exit(True);
  if not FHost.ListDirtyFiles(AbsList) then
    Exit(True);
  for I := 0 to High(AbsList) do
  begin
    Abs := AbsList[I];
    if not FHost.ToRel(Abs, Rel) then
      Continue;
    if Length(AFiles) >= CHECKPOINT_FILES_MAX then
    begin
      ATruncated := True;
      Break;
    end;
    Rec.RelPath := Rel;
    Rec.Existed := Exists(Abs);
    Rec.Size := 0;
    if Rec.Existed then
    begin
      Dst := PathJoin2(StageDir(ACheckpointId), Rel);
      DstDir := ExtractFileDir(Dst);
      if DstDir <> '' then
        MkdirAll(DstDir);
      try
        CopyFile(Abs, Dst);
      except
        on E: Exception do
        begin
          Err := CkptFailText('snapshot copy failed', Rel);
          Exit(False);
        end;
      end;
    end;
    SetLength(AFiles, Length(AFiles) + 1);
    AFiles[High(AFiles)] := Rec;
  end;
  Result := True;
end;

function TCheckpointManager.WriteCheckpointMeta(const CP: TCheckpoint;
  out Err: string): Boolean;
begin
  Result := False;
  Err := '';
  try
    MkdirAll(CheckpointDir(CP.Id));
    { W1 原子发布：崩溃不断半写（与 meta.json K1 同形） }
    WriteAtomic(PathJoin2(CheckpointDir(CP.Id), 'meta.json'),
      StringToBytes(CheckpointToJSON(CP)));
  except
    on E: Exception do
    begin
      Err := CkptFailText('meta write failed', E.Message);
      Exit;
    end;
  end;
  Result := True;
end;

function TCheckpointManager.RebuildIndex(out Err: string): Boolean;
var
  Entries: TDirEntryArray;
  I: Integer;
  MetaText: string;
  CP: TCheckpoint;
  B: IJsonBuilder;
begin
  Result := False;
  Err := '';
  try
    MkdirAll(CheckpointsDir);
    B := JsonBuilder(1024);
    B.BeginArray;
    if DirectoryExists(CheckpointsDir) then
    begin
      Entries := ReadDir(CheckpointsDir);
      for I := 0 to High(Entries) do
      begin
        if not Entries[I].IsDir then
          Continue;
        if not IsValidCheckpointId(Entries[I].Name) then
          Continue;
        if not TryReadFileText(PathJoin2(PathJoin2(CheckpointsDir,
          Entries[I].Name), 'meta.json'), MetaText) then
          Continue;
        if not TryCheckpointFromJSON(MetaText, CP) then
          Continue;
        WriteCheckpointJson(B, CP);
      end;
    end;
    B.EndArray;
    { W1 原子发布：索引为派生缓存，崩溃不断半写；读侧缺失/损坏仍重建 }
    WriteAtomic(IndexPath, StringToBytes(B.ToString));
  except
    on E: Exception do
    begin
      Err := CkptFailText('index rebuild failed', E.Message);
      Exit;
    end;
  end;
  Result := True;
end;

function TCheckpointManager.FindCheckpoint(const AId: string;
  out CP: TCheckpoint): Boolean;
var
  MetaText: string;
begin
  Result := False;
  CP := EmptyCheckpoint;
  if not IsValidCheckpointId(AId) then
    Exit;
  if not TryReadFileText(PathJoin2(CheckpointDir(AId), 'meta.json'),
    MetaText) then
    Exit;
  if not TryCheckpointFromJSON(MetaText, CP) then
    Exit;
  Result := True;
end;

{ ── M-P2F1 检查点 FTS（R-G29；纯摘要倒排 + fts.json 缓存 + 线性回退） ── }

function CkptFtsPath(const ACheckpointsDir: string): string;
begin
  Result := PathJoin2(ACheckpointsDir, CHECKPOINT_FTS_FILE);
end;

{ S-T4 分词单源：委托 session.index.FtsTokenize（签名保留薄转发；
  raw 子串兜底在匹配侧 CkptFtsTokenHits/CkptFtsQueryMatches 合一；
  CJK 零 token 即空数组由调用方 raw 保底，不空页）。 }
function CkptFtsTokenize(const S: string; out ATokens: TStringArray): Boolean;
begin
  Result := True;
  ATokens := FtsTokenize(S);
end;

{ 摘要面取词：label + 文件 relpath（快照文件内容不进索引，双轨分离）。 }
function CkptFtsDocText(const CP: TCheckpoint): string;
var
  I: Integer;
begin
  Result := CP.ALabel;
  for I := 0 to High(CP.Files) do
    Result := Result + ' ' + CP.Files[I].RelPath;
end;

{ token 在摘要面的命中（分词命中其一，或 CJK 整段子串命中；
  大小写已在分词侧折叠，子串侧再折一次防 CJK 整段大小写）。 }
function CkptFtsTokenHits(const AToken, ADocLower, ARawLower: string;
  const ADocToks: TStringArray): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(ADocToks) do
    if ADocToks[I] = AToken then
      Exit(True);
  if (AToken <> '') and (Pos(AToken, ADocLower) > 0) then
    Exit(True);
  if (ARawLower <> '') and (ARawLower <> AToken) and
    (Pos(ARawLower, ADocLower) > 0) then
    Exit(True);
end;

{ 查询匹配：AND/OR 由调用方选路（借 grok 查询形：先 AND 全命中，
  空即 OR 任一命中；空 query 由调用方短路；CJK 等零 token 查询走 raw 子串）。 }
function CkptFtsQueryMatches(const AQueryToks: TStringArray;
  const ARawQuery, ADocText: string; ARequireAll: Boolean): Boolean;
var
  DocToks: TStringArray;
  DocLower, RawLower: string;
  I, Hits: Integer;
begin
  Result := False;
  DocLower := LowerCase(ADocText);
  RawLower := LowerCase(Trim(ARawQuery));
  if Length(AQueryToks) = 0 then
  begin
    { 零 token（CJK 整段等）：raw 子串即判据 }
    if RawLower <> '' then
      Result := Pos(RawLower, DocLower) > 0;
    Exit;
  end;
  CkptFtsTokenize(ADocText, DocToks);
  Hits := 0;
  for I := 0 to High(AQueryToks) do
    if CkptFtsTokenHits(AQueryToks[I], DocLower, '', DocToks) then
      Inc(Hits);
  if ARequireAll then
    Result := Hits = Length(AQueryToks)
  else
    Result := Hits > 0;
end;

{ fts.json 写回（{version, docs:[{id, text}]}；派生缓存，原子发布）。 }
function TCheckpointManager.WriteFtsIndex(const AList: TCheckpointArray;
  out Err: string): Boolean;
var
  B: IJsonBuilder;
  I: Integer;
begin
  Result := False;
  Err := '';
  try
    B := JsonBuilder(1024);
    B.BeginObject;
    B.Key('version'); B.Int(CHECKPOINT_FTS_VERSION);
    B.Key('docs');
    B.BeginArray;
    for I := 0 to High(AList) do
    begin
      B.BeginObject;
      B.Key('id'); B.Str(AList[I].Id);
      B.Key('text'); B.Str(CkptFtsDocText(AList[I]));
      B.EndObject;
    end;
    B.EndArray;
    B.EndObject;
    WriteAtomic(CkptFtsPath(CheckpointsDir), StringToBytes(B.ToString));
  except
    on E: Exception do
    begin
      Err := CkptFailText('fts write failed', E.Message);
      Exit(False);
    end;
  end;
  Result := True;
end;

{ fts.json 读回（版本失配/损坏即 False，调用方全量重建）。 }
function TCheckpointManager.ReadFtsIndex(out AIds, ATexts: TStringArray;
  out Err: string): Boolean;
var
  Text: string;
  Doc: IJsonDocument;
  R, Item: TJsonValue;
  N, K: UInt32;
begin
  Result := False;
  SetLength(AIds, 0);
  SetLength(ATexts, 0);
  Err := '';
  if not TryReadFileText(CkptFtsPath(CheckpointsDir), Text) then
  begin
    Err := CkptText('fts missing');
    Exit(False);
  end;
  Doc := JsonParse(Text);
  if Doc.HasError or not Doc.Root.IsObject then
  begin
    Err := CkptFtsCorruptText;
    Exit(False);
  end;
  R := Doc.Root;
  if not R.ObjectHas('version') or
    (Integer(R.ObjectGet('version').AsInt) <> CHECKPOINT_FTS_VERSION) then
  begin
    Err := CkptText('fts version mismatch');
    Exit(False);
  end;
  if not R.ObjectHas('docs') or not R.ObjectGet('docs').IsArray then
  begin
    Err := CkptFtsCorruptText;
    Exit(False);
  end;
  R := R.ObjectGet('docs');
  N := R.ArrayLen;
  for K := 1 to N do
  begin
    Item := R.ArrayGet(K - 1);
    if not Item.IsObject or not Item.ObjectHas('id') or
      not Item.ObjectHas('text') then
      Continue;
    SetLength(AIds, Length(AIds) + 1);
    AIds[High(AIds)] := ViewToStrLocal(Item.ObjectGet('id'));
    SetLength(ATexts, Length(ATexts) + 1);
    ATexts[High(ATexts)] := ViewToStrLocal(Item.ObjectGet('text'));
  end;
  Result := True;
end;

{ fts.json 全量重建（List 真源 + 写回；失败 False）。 }
function TCheckpointManager.RebuildFtsIndex(out Err: string): Boolean;
var
  L: TCheckpointArray;
begin
  Result := False;
  Err := '';
  if not ListCheckpoints(L, Err) then
    Exit(False);
  if not WriteFtsIndex(L, Err) then
    Exit(False);
  Result := True;
end;

{ 索引面线性匹配（fts.json docs 全量内存过滤；id 失配 meta 即跳过，
  不触发重建——重建由缺失/损坏/版本失配驱动；ARequireAll=True 即 AND，
  False 即 OR，选路由调用方做，先 AND 后 OR）。 }
function TCheckpointManager.MatchFtsIndex(const AIds, ATexts: TStringArray;
  const AQueryToks: TStringArray; const ARawQuery: string;
  ARequireAll: Boolean;
  out AList: TCheckpointArray; out Err: string): Boolean;
var
  I, N: Integer;
  CP: TCheckpoint;
begin
  Result := True;
  SetLength(AList, 0);
  Err := '';
  N := 0;
  SetLength(AList, Length(AIds));
  for I := 0 to High(AIds) do
  begin
    if not IsValidCheckpointId(AIds[I]) then
      Continue;
    if not CkptFtsQueryMatches(AQueryToks, ARawQuery, ATexts[I], ARequireAll) then
      Continue;
    if not FindCheckpoint(AIds[I], CP) then
      Continue;
    AList[N] := CP;
    Inc(N);
    if N >= kCkptFtsRecallMax then
      Break;
  end;
  SetLength(AList, N);
end;

{ 线性回退全扫（索引不可用时 List 真源 + 同谓词内存过滤；fail-open；
  ARequireAll=True 即 AND，False 即 OR，选路由调用方做，先 AND 后 OR）。 }
function TCheckpointManager.ScanCheckpointsLinear(const AQueryToks: TStringArray;
  const ARawQuery: string; ARequireAll: Boolean; out AList: TCheckpointArray;
  out Err: string): Boolean;
var
  L: TCheckpointArray;
  I, N: Integer;
begin
  Result := False;
  SetLength(AList, 0);
  Err := '';
  if not ListCheckpoints(L, Err) then
    Exit(False);
  N := 0;
  SetLength(AList, Length(L));
  for I := 0 to High(L) do
  begin
    if not CkptFtsQueryMatches(AQueryToks, ARawQuery, CkptFtsDocText(L[I]),
      ARequireAll) then
      Continue;
    AList[N] := L[I];
    Inc(N);
    if N >= kCkptFtsRecallMax then
      Break;
  end;
  SetLength(AList, N);
  Result := True;
end;

{ 两遍选路：先 AND 全命中，空即 OR 任一命中（借 grok 先 AND 后 OR；
  两遍同谓词，索引面与线性面各走一遍，fail-open 语义不变）。 }
function TCheckpointManager.FindCheckpointsTwoPass(
  const AUseIndex: Boolean; const AIds, ATexts: TStringArray;
  const AQueryToks: TStringArray; const ARawQuery: string;
  out AList: TCheckpointArray; out Err: string): Boolean;
begin
  Result := False;
  SetLength(AList, 0);
  Err := '';
  if AUseIndex then
  begin
    if not MatchFtsIndex(AIds, ATexts, AQueryToks, ARawQuery, True,
      AList, Err) then
      Exit(False);
    if Length(AList) > 0 then
      Exit(True);
    Exit(MatchFtsIndex(AIds, ATexts, AQueryToks, ARawQuery, False,
      AList, Err));
  end;
  if not ScanCheckpointsLinear(AQueryToks, ARawQuery, True, AList, Err) then
    Exit(False);
  if Length(AList) > 0 then
    Exit(True);
  Result := ScanCheckpointsLinear(AQueryToks, ARawQuery, False, AList, Err);
end;

function TCheckpointManager.FindCheckpoints(const AQuery: string;
  out AList: TCheckpointArray; out Err: string): Boolean;
var
  QToks, Ids, Texts: TStringArray;
  FtsErr: string;
begin
  Result := False;
  SetLength(AList, 0);
  Err := '';
  if Trim(AQuery) = '' then
    Exit(ListCheckpoints(AList, Err));
  CkptFtsTokenize(AQuery, QToks);
  if not ReadFtsIndex(Ids, Texts, FtsErr) then
  begin
    { 缺失/损坏/版本失配即重建；重建失败即线性回退，fail-open 永不抛 False }
    if RebuildFtsIndex(FtsErr) then
    begin
      if ReadFtsIndex(Ids, Texts, FtsErr) then
        Exit(FindCheckpointsTwoPass(True, Ids, Texts, QToks, AQuery,
          AList, Err));
    end;
    SetLength(Ids, 0);
    SetLength(Texts, 0);
    Exit(FindCheckpointsTwoPass(False, Ids, Texts, QToks, AQuery,
      AList, Err));
  end;
  Result := FindCheckpointsTwoPass(True, Ids, Texts, QToks, AQuery,
    AList, Err);
end;

function TCheckpointManager.CreateCheckpointInner(ASession: TSession;
  const ALabel: string; out CP: TCheckpoint; out Err: string): Boolean;
var
  Patch: string;
  Oid, Digest: string;
  Ev: TEvent;
  B: IJsonBuilder;
  Staged, Final: string;
begin
  Result := False;
  CP := EmptyCheckpoint;
  Err := '';
  if not CheckSession(ASession, Err) then
    Exit(False);
  CP.Seq := ASession.EventCount;
  CP.MessageCount := ASession.MessageCount;
  CP.Id := NewCheckpointId(CP.Seq);
  CP.SessionId := FSessionId;
  CP.Ts := CheckpointNowTs;
  CP.ALabel := ALabel;
  if FHost <> nil then
  begin
    if FHost.GetHeadOid(Oid) then
      CP.HeadOid := Oid;
    if FHost.GetIndexDigest(Digest) then
      CP.IndexDigest := Digest;
    if FHost.GetWorkdirPatch(Patch) then
    begin
      if Length(Patch) > CHECKPOINT_PATCH_MAX then
      begin
        CP.Patch := Copy(Patch, 1, CHECKPOINT_PATCH_MAX);
        CP.PatchTruncated := True;
      end
      else
        CP.Patch := Patch;
    end;
  end;
  { 快照文件先落 staging，再原子改名到终态（崩溃不留半点） }
  if not SnapshotFiles(CP.Files, CP.FilesTruncated, CP.Id, Err) then
    Exit(False);
  try
    MkdirAll(CheckpointDir(CP.Id));
    Staged := StageDir(CP.Id);
    Final := PathJoin2(CheckpointDir(CP.Id), 'files');
    if DirectoryExists(Staged) then
    begin
      if DirectoryExists(Final) then
      begin
        Err := CkptText('slot collision');
        Exit(False);
      end;
      Rename(Staged, Final);
    end
    else
      MkdirAll(Final);
  except
    on E: Exception do
    begin
      Err := CkptFailText('stage commit failed', E.Message);
      Exit(False);
    end;
  end;
  if not WriteCheckpointMeta(CP, Err) then
    Exit(False);
  if not RebuildIndex(Err) then
    Exit(False);
  { M-P2F1：fts.json 增量刷新 best-effort（失败不卡建点，读侧重建兜底；
    R-G29 增量纪律：单点单 upsert 语义 = 重建全量当量，点数小库可接受） }
  RebuildFtsIndex(Err);
  Err := '';
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('checkpoint_id'); B.Str(CP.Id);
  B.Key('label'); B.Str(CP.ALabel);
  B.Key('message_count'); B.Int(CP.MessageCount);
  B.Key('files'); B.Int(Length(CP.Files));
  B.Key('head_oid'); B.Str(CP.HeadOid);
  B.EndObject;
  Ev := MakeEvent(ASession.NextId('ev'), CheckpointNowTs, 'session',
    EK_CHECKPOINT_CREATED, B.ToString);
  try
    ASession.AppendEvent(Ev);
  except
    on E: Exception do
    begin
      Err := CkptFailText('audit event failed', E.Message);
      Exit(False);
    end;
  end;
  Result := True;
end;

function TCheckpointManager.CreateCheckpoint(ASession: TSession;
  const ALabel: string; out CP: TCheckpoint; out Err: string): Boolean;
begin
  Result := CreateCheckpointInner(ASession, ALabel, CP, Err);
end;

function TCheckpointManager.RestoreCheckpointFiles(const CP: TCheckpoint;
  out AFSRestored: Boolean; out Err: string): Boolean;
var
  I, J: Integer;
  Abs, Src, Parent: string;
  Cur: TStringArray;
  InSnap, Tracked: Boolean;
  HaveCur: Boolean;
begin
  Result := False;
  AFSRestored := False;
  Err := '';
  if FHost = nil then
    Exit(True);
  { 1) 快照回写：存在即拷回（含已删重建），检查点时不存在即删除 }
  for I := 0 to High(CP.Files) do
  begin
    Abs := FHost.ResolvePath(CP.Files[I].RelPath);
    Src := PathJoin2(PathJoin2(CheckpointDir(CP.Id), 'files'),
      CP.Files[I].RelPath);
    try
      if CP.Files[I].Existed then
      begin
        if not Exists(Src) then
          Continue;
        Parent := ExtractFileDir(Abs);
        if Parent <> '' then
          MkdirAll(Parent);
        CopyFile(Src, Abs);
      end
      else if Exists(Abs) then
        if not DeleteFile(Abs) then
        begin
          Err := CkptFailText('remove created file failed', CP.Files[I].RelPath);
          Exit(False);
        end;
    except
      on E: Exception do
      begin
        Err := CkptFailText('restore file failed', CP.Files[I].RelPath);
        Exit(False);
      end;
    end;
  end;
  { 2) 检查点后新建的未跟踪文件删除（tracked 的漂移由 3) 联合恢复）
    H11（2026-11-26 全仓审查）：**索引被截断时不得执行本步**。
    CP.Files 上限 1024，超限只置 FilesTruncated=True（fail-open 索引诚实）；
    本步旧实现仅判「dirty 且未 tracked 且不在 CP.Files」，于是第 1025 个起、
    **检查点之前就存在**的未跟踪文件也被当「检查点后新建」删除，且无快照
    可恢复（静默数据丢失，实测复现）。
    取舍：截断时无法区分「后建」与「既有」，只能整体跳过删除（宁可留下
    后建文件，不可删既有文件）；回滚报告会把该情形如实标注。 }
  HaveCur := False;
  if not CP.FilesTruncated then
    HaveCur := FHost.ListDirtyFiles(Cur);
  if HaveCur then
    for I := 0 to High(Cur) do
    begin
      if not FHost.ToRel(Cur[I], Abs) then
        Continue;
      InSnap := False;
      for J := 0 to High(CP.Files) do
        if CP.Files[J].RelPath = Abs then
        begin
          InSnap := True;
          Break;
        end;
      if InSnap then
        Continue;
      try
        Tracked := FHost.IsTracked(Cur[I]);
      except
        Tracked := True;
      end;
      if not Tracked then
        try
          if Exists(Cur[I]) then
            DeleteFile(Cur[I]);
        except
          on E: Exception do
          begin
            Err := CkptText('remove untracked failed');
            Exit(False);
          end;
        end;
    end;
  { 3) tracked 联合恢复由调用方经 Host.RestoreTracked(HEAD) 执行
    （本函数之后），再重放一次本函数使快照内容终态胜出 }
  AFSRestored := True;
  Result := True;
end;

function LatestAtOrBefore(const AList: TCheckpointArray; AWatermark: Integer;
  const AExcludeId: string; out CP: TCheckpoint): Boolean;
var
  I: Integer;
  Best: Integer;
begin
  Result := False;
  CP := EmptyCheckpoint;
  Best := -1;
  for I := 0 to High(AList) do
  begin
    if AList[I].Id = AExcludeId then
      Continue;
    if AList[I].MessageCount > AWatermark then
      Continue;
    if (not Result) or (AList[I].MessageCount > Best) then
    begin
      Best := AList[I].MessageCount;
      CP := AList[I];
      Result := True;
    end;
  end;
end;

function TurnCutIndex(ASession: TSession; ATurns: Integer): Integer;
var
  I, Seen, FirstUser: Integer;
begin
  Result := -1;
  FirstUser := -1;
  Seen := 0;
  for I := ASession.MessageCount - 1 downto 0 do
    if ASession.GetMessage(I).Role = mrUser then
    begin
      FirstUser := I;
      Inc(Seen);
      if Seen >= ATurns then
      begin
        Result := I;
        Exit;
      end;
    end;
  { 超量 clamp：留检查点前预上下文（codex 语义），全无 user 消息则 -1 }
  Result := FirstUser;
end;

function TCheckpointManager.RollbackTurns(ASession: TSession;
  ATurns: Integer; out ACheckpointId: string; out Err: string): Boolean;
var
  Cut, Drop: Integer;
  Pre, Target: TCheckpoint;
  List: TCheckpointArray;
  HasTarget: Boolean;
  FSRestored, GitRestored: Boolean;
  GitErr: string;
begin
  Result := False;
  ACheckpointId := '';
  Err := '';
  if not CheckSession(ASession, Err) then
    Exit(False);
  if ATurns <= 0 then
  begin
    Err := CkptText('non-positive turns');
    Exit(False);
  end;
  Cut := TurnCutIndex(ASession, ATurns);
  if Cut < 0 then
  begin
    Err := CkptText('no user turns');
    Exit(False);
  end;
  Drop := ASession.MessageCount - Cut;
  if Drop <= 0 then
  begin
    Err := CkptNothingToDropText;
    Exit(False);
  end;
  { 先落 pre-rollback 点（可恢复性；失败则 fail-closed 不动轨迹） }
  if not CreateCheckpointInner(ASession, 'pre-rollback turns=' +
    IntToStr(ATurns), Pre, Err) then
    Exit(False);
  HasTarget := False;
  if ListCheckpoints(List, Err) then
    HasTarget := LatestAtOrBefore(List, Cut, Pre.Id, Target);
  Err := '';
  FSRestored := False;
  GitRestored := False;
  if HasTarget then
  begin
    ACheckpointId := Target.Id;
    if not RestoreCheckpointFiles(Target, FSRestored, Err) then
      Exit(False);
    if (FHost <> nil) and (Target.HeadOid <> '') then
    begin
      { checkout 归位检查点后新增的 tracked 漂移；再重放一次快照，
        使检查点时刻脏文件内容（非 HEAD）成为终态 }
      if FHost.RestoreTracked(Target.HeadOid, GitErr) then
        GitRestored := True
      else
      begin
        Err := CkptGitRestoreFailedText(GitErr);
        Exit(False);
      end;
      if not RestoreCheckpointFiles(Target, FSRestored, Err) then
        Exit(False);
    end;
  end;
  ASession.DropRolledBack(Drop, ACheckpointId, 'turns=' + IntToStr(ATurns),
    FSRestored, GitRestored);
  Result := True;
end;

function TCheckpointManager.RollbackTo(ASession: TSession;
  const ACheckpointId: string; out Err: string): Boolean;
var
  Target, Pre: TCheckpoint;
  Drop: Integer;
  FSRestored, GitRestored: Boolean;
  GitErr: string;
begin
  Result := False;
  Err := '';
  if not CheckSession(ASession, Err) then
    Exit(False);
  if not FindCheckpoint(ACheckpointId, Target) then
  begin
    Err := CkptText('unknown checkpoint');
    Exit(False);
  end;
  Drop := ASession.MessageCount - Target.MessageCount;
  if Drop <= 0 then
  begin
    Err := CkptNothingToDropText;
    Exit(False);
  end;
  if not CreateCheckpointInner(ASession, 'pre-rollback to=' + ACheckpointId,
    Pre, Err) then
    Exit(False);
  FSRestored := False;
  GitRestored := False;
  if not RestoreCheckpointFiles(Target, FSRestored, Err) then
    Exit(False);
  if (FHost <> nil) and (Target.HeadOid <> '') then
  begin
    if FHost.RestoreTracked(Target.HeadOid, GitErr) then
      GitRestored := True
    else
    begin
      Err := CkptGitRestoreFailedText(GitErr);
      Exit(False);
    end;
    if not RestoreCheckpointFiles(Target, FSRestored, Err) then
      Exit(False);
  end;
  ASession.DropRolledBack(Drop, Target.Id, 'to=' + Target.Id, FSRestored,
    GitRestored);
  Result := True;
end;

function TCheckpointManager.ListCheckpoints(out AList: TCheckpointArray;
  out Err: string): Boolean;
var
  Text: string;
  Doc: IJsonDocument;
  R, Item: TJsonValue;
  N, K: UInt32;
  CP: TCheckpoint;
begin
  Result := False;
  SetLength(AList, 0);
  Err := '';
  if TryReadFileText(IndexPath, Text) then
  begin
    Doc := JsonParse(Text);
    if not Doc.HasError and Doc.Root.IsArray then
    begin
      R := Doc.Root;
      N := R.ArrayLen;
      for K := 1 to N do
      begin
        Item := R.ArrayGet(K - 1);
        if Item.IsObject and Item.ObjectHas('id') then
        begin
          if FindCheckpoint(ViewToStrLocal(Item.ObjectGet('id')), CP) then
          begin
            SetLength(AList, Length(AList) + 1);
            AList[High(AList)] := CP;
            Continue;
          end;
        end;
        { 索引条目失配 meta → 整索引重建（缓存 doctrine） }
        if not RebuildIndex(Err) then
          Exit(False);
        Exit(ListCheckpoints(AList, Err));
      end;
      Exit(True);
    end;
  end;
  { 索引缺失/损坏 → 扫目录重建后重读 }
  if not RebuildIndex(Err) then
    Exit(False);
  if not TryReadFileText(IndexPath, Text) then
  begin
    Err := CkptText('index unreadable after rebuild');
    Exit(False);
  end;
  Doc := JsonParse(Text);
  if Doc.HasError or not Doc.Root.IsArray then
  begin
    Err := CkptText('index corrupt after rebuild');
    Exit(False);
  end;
  R := Doc.Root;
  N := R.ArrayLen;
  for K := 1 to N do
  begin
    Item := R.ArrayGet(K - 1);
    if not Item.IsObject or not Item.ObjectHas('id') then
      Continue;
    if FindCheckpoint(ViewToStrLocal(Item.ObjectGet('id')), CP) then
    begin
      SetLength(AList, Length(AList) + 1);
      AList[High(AList)] := CP;
    end;
  end;
  Result := True;
end;

function TCheckpointManager.CheckpointCount: Integer;
var
  L: TCheckpointArray;
  Err: string;
begin
  if not ListCheckpoints(L, Err) then
    Exit(-1);
  Result := Length(L);
end;

function TCheckpointManager.ArchiveSession(ASession: TSession;
  out AMovedIds: TStringArray; out Err: string): Boolean;
var
  BucketDir, WKey, SessionsRoot, Home, Bucket, ArchiveBase, DstBase: string;
  Metas: TSessionMetaArray;
  Ids: TStringArray;
  I: Integer;

begin
  Result := False;
  SetLength(AMovedIds, 0);
  Err := '';
  if not CheckSession(ASession, Err) then
    Exit(False);
  BucketDir := ExtractFileDir(FSessionDir);
  WKey := ExtractFileName(BucketDir);
  SessionsRoot := ExtractFileDir(BucketDir);
  Home := ExtractFileDir(SessionsRoot);
  if (BucketDir = '') or (WKey = '') or (SessionsRoot = '') or
    (Home = '') then
  begin
    Err := CkptText('cannot derive archive layout');
    Exit(False);
  end;
  if not IsValidSessionId(FSessionId) then
  begin
    Err := CkptText('invalid session id');
    Exit(False);
  end;
  { F-series Wave 1c: 子孙收集经单源 CollectForkDescendants（同桶 parent 链 BFS，
    含隐藏；fork 落同桶；与旧内联循环同序，行为零变）。
    S-T5 批量归档路径不接逐个 SessionIndexUpdate（O(n²) 写放大：每次 upsert 重写全量
    index.json；归档后读侧 SessionIndexList 缺失/损坏自动重建覆盖，不逐个 upsert）。 }
  SetLength(Ids, 0);
  try
    Metas := ListSessions(Home, WKey, True);
  except
    on E: Exception do
    begin
      Err := CkptFailText('list for archive failed', E.Message);
      Exit(False);
    end;
  end;
  CollectForkDescendants(Metas, FSessionId, Ids);
  ArchiveBase := PathJoin2(SessionsRoot, '_archived');
  Bucket := PathJoin2(ArchiveBase, WKey);
  try
    { 先脱钩传入会话（落盘旧位），再搬目录——析构不再重建旧址 }
    try
      ASession.DisablePersist;
    except
      on E: Exception do
      begin
        Err := CkptFailText('detach failed', E.Message);
        Exit(False);
      end;
    end;
    MkdirAll(Bucket);
    { W7 预检：全部目标不存在才开搬——中途 Exists 即返 False，不留半搬迁
     （AMovedIds 随 False 丢弃，已搬残留是旧坑；磁盘错中途失败仍可能半搬，
      单写者假设下仅此一处可达失败面已前移）。 }
    for I := 0 to High(Ids) do
    begin
      if not IsValidSessionId(Ids[I]) then
        Continue;
      if Exists(PathJoin2(Bucket, Ids[I])) then
      begin
        Err := CkptFailText('archive target exists', Ids[I]);
        Exit(False);
      end;
    end;
    for I := 0 to High(Ids) do
    begin
      if not IsValidSessionId(Ids[I]) then
        Continue;
      DstBase := PathJoin2(Bucket, Ids[I]);
      Rename(PathJoin2(BucketDir, Ids[I]), DstBase);
      SetLength(AMovedIds, Length(AMovedIds) + 1);
      AMovedIds[High(AMovedIds)] := Ids[I];
    end;
  except
    on E: Exception do
    begin
      Err := CkptFailText('archive move failed', E.Message);
      Exit(False);
    end;
  end;
  if Length(AMovedIds) = 0 then
  begin
    Err := CkptText('nothing archived');
    Exit(False);
  end;
  Result := True;
end;

end.
