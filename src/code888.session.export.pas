{**
 * session.export — 脱敏全量导出 + 分享三态骨架（Wave 4 刀 18）。
 *
 * `ExportSessionToJson`：经 `LoadSessionById` 定位会话 → 逐行读
 * events.jsonl（坏行 fail-closed 中止）→ 可选脱敏 → 自描述 JSON 文档
 * {version,session,workspace,sanitized,redactions,destination,events[]}。
 * 脱敏标记 `[redacted]`/`[redacted:private-key]` 不含引号与反斜杠，
 * 行级替换恒保持 JSON 合法（门测逐行复解析钉住）。
 *
 * 分享三态（manual/auto/disabled，命名对齐 opencode `share`）：
 * 本地文件导出三态全放行；`link` 目的（公网 relay，非目标）恒
 * fail-closed——disabled 给“配置禁用”理由，manual/auto 给“无 relay”
 * 理由，三态可观测、可测、可文档。
 *
 * 对照 opencode export/share（借按值打标脱敏 + 三态名；
 * 拒其 part-schema 耦合——行级文本脱敏不跟踪 part 类型；
 * 拒云 relay——link 恒拒，理由诚实）。
 *}

{$I nextpas.core.settings.inc}

unit code888.session.export;

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.text.builder,
  nextpas.core.path,
  nextpas.core.platform.env,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session.core,
  code888.shared.redact,
  code888.version;

const
  EXPORT_DOC_VERSION = 1;
  { 显式本地导出上限（超限 fail-closed 报大，防巨会话爆内存） }
  EXPORT_MAX_BYTES = 8 * 1024 * 1024;
  SHARE_ENV_KEY = 'CODE888_SHARE';
  SHARE_CONFIG_KEY = 'share';

type
  TShareMode = (smManual, smAuto, smDisabled);
  TExportDestination = (edFile, edLink);

function ShareModeName(AMode: TShareMode): string;
function ParseShareMode(const S: string; out AMode: TShareMode): Boolean;

{ 三态归一：env（CODE888_SHARE）优先于显式配置串；空串 = 默认 manual。
  未知取值 → False + AReason（调用方按 disabled fail-closed）。 }
function ResolveShareMode(const AConfigured: string;
  out AMode: TShareMode; out AReason: string): Boolean;

{ 生效三态（含 env 覆盖；未知 env 视为未设，保证默认 manual 可达） }
function EffectiveShareMode(const AConfigured: string): TShareMode;

{ link 目的门：本地 relay 缺席的诚实骨架——三态恒 False，各给其理由；
  file 目的恒 True（本地落盘不是分享）。 }
function ShareLinkAllowed(AMode: TShareMode; out AReason: string): Boolean;
{ P2-153 share 未知取值复合句纯函数（叶常量前后缀唯一文本环；ResolveShareMode 未知腿同词消费，门测同词钉住）。 }
function ShareUnknownModeText(const ATrimmed: string): string; inline;

{ 脱敏单源（纯函数；ACount 返标记数；干净文本字节一致）。
  扫描器正源已下沉 code888.shared.redact（T-51b）；本单元 SanitizeText
  为一行薄转发（公开面保留，历史调用零改）。
  workspace.permission.RedactSecrets 与 tui.statusproc 直取同一单元；
  终态 core.text.redact 见 bridge §6.6。 }
function SanitizeText(const S: string; out ACount: Integer): string;
function SanitizeText(const S: string): string;
{ W3 S7 行切分单源（去 #13，留空行由调用方跳过）；旧名 SplitExportLines 兼容保留一轮 }
function SplitSessionLines(const S: string): TStringArray;
function SplitExportLines(const S: string): TStringArray;

{ 全量导出。ASanitize=True 默认（fail-closed 向安全）；
  ADestination=edLink 先过三态门（恒拒，理由见 ShareLinkAllowed）。
  成功 → AJson 为导出文档；失败 → False + AErr（会话缺失/坏行/超限）。
  Y-T1：薄转发至 ExportSessionToJsonPaged（afterSeq=0/limit<=0 即全量），
  信封加法 total/more/next_seq（旧调用方按子串/解析兼容）。 }
function ExportSessionToJson(const AHome, ASessId: string;
  ASanitize: Boolean; ADestination: TExportDestination;
  AMode: TShareMode; out AJson, AErr: string): Boolean;
{ Y-T1 导出 keyset 分页（加法）：afterSeq/limit keyset + events_count/total/more/next_seq 信封；
  limit<=0 即全量（afterSeq 之后全取）；全量单遍流式扫描全校验，
  分页两阶段（total 经 CountEventLinesOnDisk 探 + 页满即停真早停，
  仅页内行校验）；8MB 分段 guard；坏行 fail-closed 无半文档（分页仅页内行）；
  空 WAL 回退内存快照；destination 恒 'file'（link 由旧入口三态门前置拒绝）。 }
function ExportSessionToJsonPaged(const AHome, ASessId: string;
  ASanitize: Boolean; AAfterSeq: Int64; ALimit: Integer;
  out ANextSeq: Int64; out AMore: Boolean; out ATotal: Integer;
  out AJson, AErr: string): Boolean;
{ P2-151 导出错误三元单源（ExportSessionToJson + SessionToolNames + SessionMessageTexts 三函数各 invalid/not-found/unreadable 一腿共九处手写，改词须九改；
  此处叶常量三前缀唯一文本环 + 三纯函数，九腿同词消费，门测同词钉住）。
  P2-152 导出残留六件单源（share-link/read/too-large/corrupt/tool-extract/msg-extract 六腿各一处手写，改词须六改；
  此处叶常量六前缀唯一文本环 + 六纯函数，六腿同词消费，门测同词钉住）。 }
function ExportInvalidSessionText(const ASessId: string): string; inline;
function ExportNotFoundText(const ASessId: string): string; inline;
function ExportUnreadableText(const ASessId: string): string; inline;
function ExportShareLinkRefusedText(const AReason: string): string; inline;
function ExportReadFailedText(const ASessId: string): string; inline;
function ExportTooLargeText(const ASessId: string): string; inline;
function ExportCorruptText(const ASessId: string): string; inline;
function ExportToolNamesFailedText(const ASessId: string): string; inline;
function ExportMsgTextsFailedText(const ASessId: string): string; inline;
{ Y-T2 导出错误文案谓词单源（cli ExportErrToExit 与 server HandleSessionExport
  同词消费，子串判定收口于此；改前缀即两端同红，门测定住）。 }
function ExportErrIsRefused(const AErr: string): Boolean; inline;
function ExportErrIsNotFound(const AErr: string): Boolean; inline;

{ F-series Wave 2: 双会话比较底座（结构 tool 名序列 + 文本消息序列双面；
  任一提取失败即 False + AErr，无半输出；消息轨为内存窗口径 2000，与 meta 同口径）。 }
type
  TSessionCompareOp = (scoKeep, scoDrop, scoAdd);
  TSessionCompareItem = record
    Op: TSessionCompareOp;
    Text: string;
  end;
  TSessionCompareItems = array of TSessionCompareItem;
  TSessionCompareStats = record
    Total: Integer;
    Kept: Integer;
    Dropped: Integer;
    Added: Integer;
  end;
{ 纯面：字符串序列 LCS（公共前后缀剥离 + 中缀 DP，n·m>1e6 降级左删+右增；
  与 tui.tree.TuiDiffSubtree 同形同阈值同语义，域不同（session 双会话 vs TUI 单树双根）
  故各一实现，不合并不改值；互链见 session CONTRACT FH-F）。 }
function SessionDiffStrings(const ALeft, ARight: array of string;
  out AStats: TSessionCompareStats): TSessionCompareItems;
{ 提取面（fail-closed：False + AErr，无半输出；空名工具/空文本消息跳过）。 }
function SessionToolNames(const AHome, ASessId: string;
  out ANames: TStringArray; out AErr: string): Boolean;
function SessionMessageTexts(const AHome, ASessId: string;
  out ATexts: TStringArray; out AErr: string): Boolean;
function SessionCompareSessions(const AHome, AIdA, AIdB: string;
  out AToolStats, ATextStats: TSessionCompareStats;
  out AToolItems: TSessionCompareItems; out ATextItems: TSessionCompareItems;
  out AErr: string): Boolean;
{ F-series Wave 4c: 本树 vs 他会话文本比较（结构面经他会话工具名提取，
  文本面经调用方本树文本 vs 他会话文本；失败即 False + AErr，无半输出）。 }
function SessionCompareSessionsByTexts(const AHome: string;
  const ATextsA: array of string; const AOtherId: string;
  out AToolStats, ATextStats: TSessionCompareStats;
  out AToolItems: TSessionCompareItems; out ATextItems: TSessionCompareItems;
  out AErr: string): Boolean;

implementation

uses
  nextpas.core.exception;

  { P2-151 导出错误三元叶常量唯一文本环（三前缀；
    ExportSessionToJson + SessionToolNames + SessionMessageTexts 三函数 invalid/not-found/unreadable 九腿同词消费，
    门测同词钉住）。 }
const
  kExportInvalidPrefix = 'invalid session id: ';
  kExportNotFoundPrefix = 'session not found: ';
  kExportUnreadablePrefix = 'session unreadable: ';
  { P2-152 导出残留六件叶常量唯一文本环（share-link/read/too-large/corrupt/tool-extract/msg-extract 六前缀；
    ExportSessionToJson 四腿 + SessionToolNames/SessionMessageTexts 各一腿共六腿同词消费，门测同词钉住）。 }
  kExportShareLinkPrefix = 'share link refused: ';
  kExportReadPrefix = 'export read failed: ';
  kExportTooLargePrefix = 'session too large to export: ';
  kExportCorruptPrefix = 'session corrupt at event line, export aborted: ';
  kExportToolNamesPrefix = 'tool names extract failed: ';
  kExportMsgTextsPrefix = 'message texts extract failed: ';

{ P2-151 导出错误三元纯函数（叶常量唯一文本环） }
function ExportInvalidSessionText(const ASessId: string): string; inline;
begin
  Result := kExportInvalidPrefix + ASessId;
end;

function ExportNotFoundText(const ASessId: string): string; inline;
begin
  Result := kExportNotFoundPrefix + ASessId;
end;

function ExportUnreadableText(const ASessId: string): string; inline;
begin
  Result := kExportUnreadablePrefix + ASessId;
end;

{ P2-152 导出残留六件纯函数（叶常量唯一文本环） }
function ExportShareLinkRefusedText(const AReason: string): string; inline;
begin
  Result := kExportShareLinkPrefix + AReason;
end;

function ExportReadFailedText(const ASessId: string): string; inline;
begin
  Result := kExportReadPrefix + ASessId;
end;

function ExportTooLargeText(const ASessId: string): string; inline;
begin
  Result := kExportTooLargePrefix + ASessId;
end;

function ExportCorruptText(const ASessId: string): string; inline;
begin
  Result := kExportCorruptPrefix + ASessId;
end;

function ExportToolNamesFailedText(const ASessId: string): string; inline;
begin
  Result := kExportToolNamesPrefix + ASessId;
end;

function ExportMsgTextsFailedText(const ASessId: string): string; inline;
begin
  Result := kExportMsgTextsPrefix + ASessId;
end;

{ Y-T2 导出错误文案谓词单源实现（与 kExport* 前缀同词；改前缀即两端同红）。 }
function ExportErrIsRefused(const AErr: string): Boolean; inline;
begin
  Result := Pos('refused', AErr) > 0;
end;

function ExportErrIsNotFound(const AErr: string): Boolean; inline;
begin
  Result := Pos('not found', AErr) > 0;
end;

{ P2-153 share 名称/理由叶常量唯一文本环（三名 + 归一双因 + 未知前后缀 + link 三因共十件；
  ShareModeName 三腿 + ResolveShareMode 三腿 + ShareLinkAllowed 三腿共九腿同词消费，门测同词钉住；
  ParseShareMode 比对腿为匹配非生产，保持字面直比，另刀再议）。 }
const
  kShareModeManual = 'manual';
  kShareModeAuto = 'auto';
  kShareModeDisabled = 'disabled';
  kShareReasonDefault = 'default';
  kShareReasonConfigured = 'configured';
  kShareUnknownPrefix = 'unknown share mode "';
  kShareUnknownSuffix = '", fail-closed to disabled';
  kShareLinkDisabledReason = 'sharing is disabled in configuration';
  kShareLinkManualReason = 'no share relay configured (manual mode keeps export local)';
  kShareLinkAutoReason = 'no share relay configured (auto-share needs a relay)';

function ShareModeName(AMode: TShareMode): string;
begin
  case AMode of
    smManual: Result := kShareModeManual;
    smAuto: Result := kShareModeAuto;
    smDisabled: Result := kShareModeDisabled;
  end;
end;

{ P2-153 share 未知取值复合句纯函数（叶常量唯一文本环） }
function ShareUnknownModeText(const ATrimmed: string): string; inline;
begin
  Result := kShareUnknownPrefix + ATrimmed + kShareUnknownSuffix;
end;

function ParseShareMode(const S: string; out AMode: TShareMode): Boolean;
var
  L: string;
begin
  Result := True;
  L := LowerCase(Trim(S));
  if L = kShareModeManual then AMode := smManual
  else if L = kShareModeAuto then AMode := smAuto
  else if L = kShareModeDisabled then AMode := smDisabled
  else Result := False;
end;

function ResolveShareMode(const AConfigured: string;
  out AMode: TShareMode; out AReason: string): Boolean;
var
  L: string;
begin
  Result := True;
  AReason := '';
  L := Trim(AConfigured);
  if L = '' then
  begin
    AMode := smManual;
    AReason := kShareReasonDefault;
    Exit;
  end;
  if ParseShareMode(L, AMode) then
  begin
    AReason := kShareReasonConfigured;
    Exit;
  end;
  AMode := smDisabled;
  AReason := ShareUnknownModeText(L);
  Result := False;
end;

function EffectiveShareMode(const AConfigured: string): TShareMode;
var
  LEnv: string;
  LMode: TShareMode;
  LReason: string;
begin
  LEnv := string(platform_env_get_str(SHARE_ENV_KEY));
  if (Trim(LEnv) <> '') and ParseShareMode(LEnv, LMode) then
    Exit(LMode);
  if ResolveShareMode(AConfigured, LMode, LReason) then
    Exit(LMode);
  Result := smDisabled;
end;

function ShareLinkAllowed(AMode: TShareMode; out AReason: string): Boolean;
begin
  Result := False;
  case AMode of
    smDisabled:
      AReason := kShareLinkDisabledReason;
    smManual:
      AReason := kShareLinkManualReason;
    smAuto:
      AReason := kShareLinkAutoReason;
  end;
end;

{ ── 脱敏扫描器（T-51b 下沉 shared.redact，本单元保留公开转发） ───── }

function SanitizeText(const S: string; out ACount: Integer): string;
begin
  Result := code888.shared.redact.SanitizeText(S, ACount);
end;

function SanitizeText(const S: string): string;
begin
  Result := code888.shared.redact.SanitizeText(S);
end;

{ ── 全量导出 ────────────────────────────────────────────────────── }

{ W3 S7 单源：行切分（去 #13，留空行由调用方跳过；单次预分配线性）。
  migration.Apply 同形循环已收口为本函数；读侧 ReadFileLines+Trim 跳空保持。 }
function SplitSessionLines(const S: string): TStringArray;
var
  I, Start, Idx, N: Integer;
  L: string;
begin
  Result := nil;
  N := 0;
  for I := 1 to Length(S) do
    if S[I] = #10 then
      Inc(N);
  SetLength(Result, N + 1);
  Start := 1;
  Idx := 0;
  for I := 1 to Length(S) + 1 do
  begin
    if (I > Length(S)) or (S[I] = #10) then
    begin
      L := Copy(S, Start, I - Start);
      if (L <> '') and (L[Length(L)] = #13) then
        Delete(L, Length(L), 1);
      Result[Idx] := L;
      Inc(Idx);
      Start := I + 1;
    end;
  end;
end;

{ 兼容保留一轮：旧名转发单源（新代码用 SplitSessionLines）。 }
function SplitExportLines(const S: string): TStringArray; inline;
begin
  Result := SplitSessionLines(S);
end;

{ Y-T1 导出 keyset 分页实现：全量（limit<=0）WAL 单遍流式扫描
  （ScanFileLines），非空行逐行 TryJsonParse 校验（任一坏行
  fail-closed，保持旧全量语义）；分页（limit>0）两阶段——Phase 1 经
  CountEventLinesOnDisk 探 total（复用 core 单源计数；0 且文件存在
  为空/错歧义，回退旧单遍全扫），Phase 2 流式到页满即 Break 真早停
  （跳行只判空行边界不解析，仅页内行 TryJsonParse 校验，页外坏行
  不 fail 页——页完整性 + total 计数为分页保证，整文件完整性仍由
  全量路径保证）；8MB 分段 guard 按实际读取字节累积；
  空 WAL（无文件/零非空行）回退内存快照分页；无半文档（失败即 AJson=''）。 }
function ExportSessionToJsonPaged(const AHome, ASessId: string;
  ASanitize: Boolean; AAfterSeq: Int64; ALimit: Integer;
  out ANextSeq: Int64; out AMore: Boolean; out ATotal: Integer;
  out AJson, AErr: string): Boolean;
var
  Sess: TSession;
  EffAfter: Int64;
  EffLimit: Integer;
  WalPath, RawLine, Line: string;
  Scanner: IScanner;
  Doc: IJsonDocument;
  Page: TStringArray;
  PageN, TotalN, NRed, LRed, I, SnapN, EvIdx, Seq: Integer;
  ProbeTotal: Integer;
  UseEarlyStop: Boolean;
  PageCount: Integer;
  AccBytes: Int64;
  B: IJsonBuilder;
  Ev: TEvent;
  UseSnap: Boolean;
begin
  Result := False;
  AJson := '';
  AErr := '';
  if AAfterSeq < 0 then
    EffAfter := 0
  else
    EffAfter := AAfterSeq;
  ANextSeq := EffAfter;
  AMore := False;
  ATotal := 0;
  if ALimit <= 0 then
    EffLimit := 0
  else
    EffLimit := ALimit;
  try
    RequireValidSessionId(ASessId, 'export');
  except
    on E: EInvalidArgument do
    begin
      AErr := ExportInvalidSessionText(ASessId);
      Exit;
    end;
  end;
  try
    Sess := LoadSessionById(AHome, ASessId);
  except
    on E: ESessionNotFound do
    begin
      AErr := ExportNotFoundText(ASessId);
      Exit;
    end;
    on E: ESessionError do
    begin
      AErr := ExportUnreadableText(ASessId);
      Exit;
    end;
  end;
  try
    WalPath := PathJoin2(Sess.PersistDir, 'events.jsonl');
    UseSnap := not Exists(WalPath);
    Page := nil;
    PageN := 0;
    TotalN := 0;
    NRed := 0;
    AccBytes := 0;
    if not UseSnap then
    begin
      ProbeTotal := 0;
      UseEarlyStop := EffLimit > 0;
      { Phase 1：total 经 core 单源计数（非空行口径，与旧 TotalN 同义；
        fail-open：错/竞态给 0）。 }
      if UseEarlyStop then
        ProbeTotal := CountEventLinesOnDisk(AHome, Sess.WorkspaceKey, Sess.Id);
      if UseEarlyStop and (ProbeTotal > 0) then
      begin
        { Phase 2：真早停流（页满即 Break，不读到 EOF；跳行只判空行
          边界不解析；仅页内行 TryJsonParse 校验 fail-closed，页外坏行
          不 fail 页）。 }
        TotalN := ProbeTotal;
        try
          Scanner := ScanFileLines(WalPath);
        except
          on E: Exception do
          begin
            AErr := ExportReadFailedText(ASessId);
            Exit;
          end;
        end;
        try
          Seq := 0;
          while Scanner.Scan do
          begin
            RawLine := Scanner.Text;
            AccBytes := AccBytes + Int64(Length(RawLine)) + 1;
            if AccBytes > Int64(EXPORT_MAX_BYTES) then
            begin
              AErr := ExportTooLargeText(ASessId);
              Exit;
            end;
            Line := Trim(RawLine);
            if Line = '' then
              Continue;
            Inc(Seq);
            { 追加竞态：扫到比 probe 更多非空行时 total 跟涨 }
            if Seq > TotalN then
              TotalN := Seq;
            if Int64(Seq) <= EffAfter then
              Continue;
            if PageN >= EffLimit then
              Break;
            if not TryJsonParse(Line, Doc) then
            begin
              AErr := ExportCorruptText(ASessId);
              Exit;
            end;
            SetLength(Page, PageN + 1);
            Page[PageN] := Line;
            Inc(PageN);
            if PageN >= EffLimit then
              Break;
          end;
        except
          on E: Exception do
          begin
            if AErr = '' then
              AErr := ExportReadFailedText(ASessId);
            Exit;
          end;
        end;
      end
      else
      begin
        { 全量（limit<=0）与歧义回退（probe=0 且文件存在：空对错不分，
          沿旧单遍全扫——计数 + 全文件校验 + 收页）。 }
        try
          Scanner := ScanFileLines(WalPath);
        except
          on E: Exception do
          begin
            AErr := ExportReadFailedText(ASessId);
            Exit;
          end;
        end;
        try
          while Scanner.Scan do
          begin
            RawLine := Scanner.Text;
            AccBytes := AccBytes + Int64(Length(RawLine)) + 1;
            if AccBytes > Int64(EXPORT_MAX_BYTES) then
            begin
              AErr := ExportTooLargeText(ASessId);
              Exit;
            end;
            Line := Trim(RawLine);
            if Line = '' then
              Continue;
            Inc(TotalN);
            if not TryJsonParse(Line, Doc) then
            begin
              AErr := ExportCorruptText(ASessId);
              Exit;
            end;
            Seq := TotalN;
            if Int64(Seq) <= EffAfter then
              Continue;
            if (EffLimit > 0) and (PageN >= EffLimit) then
              Continue;
            SetLength(Page, PageN + 1);
            Page[PageN] := Line;
            Inc(PageN);
          end;
        except
          on E: Exception do
          begin
            if AErr = '' then
              AErr := ExportReadFailedText(ASessId);
            Exit;
          end;
        end;
      end;
      if TotalN = 0 then
        UseSnap := True;
    end;
    if UseSnap then
    begin
      SnapN := Sess.EventCount;
      TotalN := SnapN;
      Page := nil;
      PageN := 0;
      for EvIdx := 0 to SnapN - 1 do
      begin
        Seq := EvIdx + 1;
        if Int64(Seq) <= EffAfter then
          Continue;
        if (EffLimit > 0) and (PageN >= EffLimit) then
          Break;
        Ev := Sess.GetEvent(EvIdx);
        Line := EventToJSON(Ev);
        SetLength(Page, PageN + 1);
        Page[PageN] := Line;
        Inc(PageN);
      end;
    end;
    PageCount := PageN;
    ATotal := TotalN;
    ANextSeq := EffAfter + Int64(PageCount);
    AMore := Int64(TotalN) > ANextSeq;
    B := JsonBuilder(8192);
    B.BeginObject;
    B.Key('version');
    B.Int(EXPORT_DOC_VERSION);
    B.Key('session');
    B.Str(Sess.Id);
    B.Key('workspace');
    B.Str(Sess.WorkspaceKey);
    B.Key('sanitized');
    B.Bool(ASanitize);
    B.Key('destination');
    B.Str('file');
    B.Key('events');
    B.BeginArray;
    for I := 0 to PageN - 1 do
    begin
      Line := Page[I];
      if ASanitize then
      begin
        Line := SanitizeText(Line, LRed);
        NRed := NRed + LRed;
      end;
      B.RawJson(Line);
    end;
    B.EndArray;
    B.Key('redactions');
    B.Int(Int64(NRed));
    B.Key('events_count');
    B.Int(Int64(PageCount));
    B.Key('total');
    B.Int(Int64(TotalN));
    B.Key('more');
    B.Bool(AMore);
    B.Key('next_seq');
    B.Int(ANextSeq);
    B.EndObject;
    AJson := B.ToString;
    Result := True;
  finally
    Sess.Free;
  end;
end;

{ Y-T1 旧全量入口薄转发（limit<=0 即全量；link 三态门前置，成功恒 file）。 }
function ExportSessionToJson(const AHome, ASessId: string;
  ASanitize: Boolean; ADestination: TExportDestination;
  AMode: TShareMode; out AJson, AErr: string): Boolean;
var
  LNext: Int64;
  LMore: Boolean;
  LTotal: Integer;
  LinkReason: string;
begin
  Result := False;
  AJson := '';
  AErr := '';
  if ADestination = edLink then
  begin
    if not ShareLinkAllowed(AMode, LinkReason) then
    begin
      AErr := ExportShareLinkRefusedText(LinkReason);
      Exit;
    end;
  end;
  Result := ExportSessionToJsonPaged(AHome, ASessId, ASanitize, 0, 0,
    LNext, LMore, LTotal, AJson, AErr);
end;

{ F-series Wave 2: 字符串序列 LCS 纯面（与 TuiDiffSubtree 同形：
  公共前后缀剥离 + 中缀 DP，逆序收集反转得左序；中缀 n·m>1e6 降级
  『左删+右增』近似，零虚假 keep；空/越界全零统计）。 }
function SessionDiffStrings(const ALeft, ARight: array of string;
  out AStats: TSessionCompareStats): TSessionCompareItems;
var
  LOut: TSessionCompareItems;
  LN, RN, K, LC: Integer;
  I, J, NI, NJ, LW, W: Integer;
  DP: array of Int32;
  LProd: Int64;
  LI: Integer;
begin
  AStats.Total := 0;
  AStats.Kept := 0;
  AStats.Dropped := 0;
  AStats.Added := 0;
  Result := nil;
  LN := System.Length(ALeft);
  RN := System.Length(ARight);
  System.SetLength(LOut, LN + RN + 1);
  LC := 0;
  K := 0;
  { D-T7 冻结：前缀剥离故意各一（输出域=TSessionCompareItems；
    tui 版输出域=TuiDiffItem，域不同；阈值单源互链已锁，见下）。 }
  while (K < LN) and (K < RN) and (ALeft[K] = ARight[K]) do
  begin
    Inc(AStats.Kept);
    Inc(K);
  end;
  I := LN - 1;
  J := RN - 1;
  while (I >= K) and (J >= K) and (ALeft[I] = ARight[J]) do
  begin
    LOut[LC].Op := scoKeep;
    LOut[LC].Text := ALeft[I];
    Inc(LC);
    Inc(AStats.Kept);
    Dec(I);
    Dec(J);
  end;
  NI := I - K + 1;
  NJ := J - K + 1;
  if NI < 0 then
    NI := 0;
  if NJ < 0 then
    NJ := 0;
  LProd := Int64(NI) * NJ;
  { D-T5/D-T7 互链阈值：改值改 version.CODE888_DIFF_DEGRADE_PROD，四处同改；见规则18。 }
  if LProd > CODE888_DIFF_DEGRADE_PROD then
  begin
    for LI := J downto K do
    begin
      LOut[LC].Op := scoAdd;
      LOut[LC].Text := ARight[LI];
      Inc(LC);
      Inc(AStats.Added);
    end;
    for LI := I downto K do
    begin
      LOut[LC].Op := scoDrop;
      LOut[LC].Text := ALeft[LI];
      Inc(LC);
      Inc(AStats.Dropped);
    end;
  end
  else if (NI > 0) and (NJ > 0) then
  begin
    System.SetLength(DP, (NI + 1) * (NJ + 1));
    for I := 1 to NI do
      for J := 1 to NJ do
      begin
        LW := DP[(I - 1) * (NJ + 1) + J];
        if DP[I * (NJ + 1) + J - 1] > LW then
          LW := DP[I * (NJ + 1) + J - 1];
        if ALeft[K + I - 1] = ARight[K + J - 1] then
        begin
          W := DP[(I - 1) * (NJ + 1) + J - 1] + 1;
          if W > LW then
            LW := W;
        end;
        DP[I * (NJ + 1) + J] := LW;
      end;
    I := NI;
    J := NJ;
    while (I > 0) and (J > 0) do
    begin
      if ALeft[K + I - 1] = ARight[K + J - 1] then
      begin
        LOut[LC].Op := scoKeep;
        LOut[LC].Text := ALeft[K + I - 1];
        Inc(LC);
        Inc(AStats.Kept);
        Dec(I);
        Dec(J);
      end
      else if DP[(I - 1) * (NJ + 1) + J] > DP[I * (NJ + 1) + J - 1] then
      begin
        LOut[LC].Op := scoDrop;
        LOut[LC].Text := ALeft[K + I - 1];
        Inc(LC);
        Inc(AStats.Dropped);
        Dec(I);
      end
      else
      begin
        LOut[LC].Op := scoAdd;
        LOut[LC].Text := ARight[K + J - 1];
        Inc(LC);
        Inc(AStats.Added);
        Dec(J);
      end;
    end;
    while I > 0 do
    begin
      LOut[LC].Op := scoDrop;
      LOut[LC].Text := ALeft[K + I - 1];
      Inc(LC);
      Inc(AStats.Dropped);
      Dec(I);
    end;
    while J > 0 do
    begin
      LOut[LC].Op := scoAdd;
      LOut[LC].Text := ARight[K + J - 1];
      Inc(LC);
      Inc(AStats.Added);
      Dec(J);
    end;
  end
  else
  begin
    for LI := J downto K do
    begin
      LOut[LC].Op := scoAdd;
      LOut[LC].Text := ARight[LI];
      Inc(LC);
      Inc(AStats.Added);
    end;
    for LI := I downto K do
    begin
      LOut[LC].Op := scoDrop;
      LOut[LC].Text := ALeft[LI];
      Inc(LC);
      Inc(AStats.Dropped);
    end;
  end;
  { 前缀 keep 正序补写 + 逆序段反转（后缀/中缀逆序收集，反转得左序） }
  System.SetLength(Result, K + LC);
  for LI := 0 to K - 1 do
  begin
    Result[LI].Op := scoKeep;
    Result[LI].Text := ALeft[LI];
  end;
  for LI := 0 to LC - 1 do
    Result[K + LI] := LOut[LC - 1 - LI];
  AStats.Total := K + LC;
end;

{ F-series Wave 2: 工具名序列提取（消息轨内存窗口径；空名跳过；fail-closed）。 }
function SessionToolNames(const AHome, ASessId: string;
  out ANames: TStringArray; out AErr: string): Boolean;
var
  Sess: TSession;
  I, P, N, LCap: Integer;
  Msg: TMessage;
begin
  Result := False;
  ANames := nil;
  AErr := '';
  try
    RequireValidSessionId(ASessId, 'toolnames');
  except
    on E: EInvalidArgument do
    begin
      AErr := ExportInvalidSessionText(ASessId);
      Exit;
    end;
  end;
  try
    Sess := LoadSessionById(AHome, ASessId);
  except
    on E: ESessionNotFound do
    begin
      AErr := ExportNotFoundText(ASessId);
      Exit;
    end;
    on E: ESessionError do
    begin
      AErr := ExportUnreadableText(ASessId);
      Exit;
    end;
  end;
  try
    try
      { H12（2026-11-26 全仓审查）：**容量按 part 数算，不按消息数**。
        旧实现 SetLength(ANames, MessageCount) 却按 pkToolUse part 递增写入；
        一条 assistant 消息可含多个 tool_use（折叠时每个 tool_use_end 追加一个），
        于是 N 可 > MessageCount ⇒ 越界写（工程 flags 下实测 Runtime error 216
        堆破坏/崩溃）。修法：先扫一遍 part 总数定容量（上界精确、无摊销），
        再写入；末尾仍收缩到实际 N（调用方契约不变）。 }
      LCap := 0;
      for I := 0 to Sess.MessageCount - 1 do
        Inc(LCap, System.Length(Sess.GetMessage(I).Parts));
      N := 0;
      SetLength(ANames, LCap);
      for I := 0 to Sess.MessageCount - 1 do
      begin
        Msg := Sess.GetMessage(I);
        for P := 0 to High(Msg.Parts) do
          if (Msg.Parts[P].Kind = pkToolUse) and (Msg.Parts[P].ToolUse.Name <> '') then
          begin
            { 防御：容量按 part 总数已足够，此处再加一道边界断言式守卫，
              防未来有人改动上方扫描逻辑时再次静默越界。 }
            if N >= LCap then
              Break;
            ANames[N] := Msg.Parts[P].ToolUse.Name;
            Inc(N);
          end;
      end;
      SetLength(ANames, N);
    except
      on E: Exception do
      begin
        AErr := ExportToolNamesFailedText(ASessId);
        ANames := nil;
        Exit;
      end;
    end;
    Result := True;
  finally
    Sess.Free;
  end;
end;

{ F-series Wave 2: 消息文本序列提取（一消息一条（多 pkText 以 #10 拼接）；
  空文本消息跳过；fail-closed）。 }
function SessionMessageTexts(const AHome, ASessId: string;
  out ATexts: TStringArray; out AErr: string): Boolean;
var
  Sess: TSession;
  I, P, N: Integer;
  Msg: TMessage;
  T: string;
begin
  Result := False;
  ATexts := nil;
  AErr := '';
  try
    RequireValidSessionId(ASessId, 'msgtexts');
  except
    on E: EInvalidArgument do
    begin
      AErr := ExportInvalidSessionText(ASessId);
      Exit;
    end;
  end;
  try
    Sess := LoadSessionById(AHome, ASessId);
  except
    on E: ESessionNotFound do
    begin
      AErr := ExportNotFoundText(ASessId);
      Exit;
    end;
    on E: ESessionError do
    begin
      AErr := ExportUnreadableText(ASessId);
      Exit;
    end;
  end;
  try
    try
      N := 0;
      SetLength(ATexts, Sess.MessageCount);
      for I := 0 to Sess.MessageCount - 1 do
      begin
        Msg := Sess.GetMessage(I);
        T := '';
        for P := 0 to High(Msg.Parts) do
          if Msg.Parts[P].Kind = pkText then
          begin
            if T <> '' then
              T := T + #10;
            T := T + Msg.Parts[P].Text;
          end;
        if T = '' then
          Continue;
        ATexts[N] := T;
        Inc(N);
      end;
      SetLength(ATexts, N);
    except
      on E: Exception do
      begin
        AErr := ExportMsgTextsFailedText(ASessId);
        ATexts := nil;
        Exit;
      end;
    end;
    Result := True;
  finally
    Sess.Free;
  end;
end;

{ F-series Wave 2: 双会话比较（双面独立提取 + 独立 LCS；任一失败即 False + Err，
  四输出清零，无半输出）。 }
function SessionCompareSessions(const AHome, AIdA, AIdB: string;
  out AToolStats, ATextStats: TSessionCompareStats;
  out AToolItems: TSessionCompareItems; out ATextItems: TSessionCompareItems;
  out AErr: string): Boolean;
var
  LToolsA, LToolsB, LTextsA, LTextsB: TStringArray;
begin
  Result := False;
  AToolStats.Total := 0;
  AToolStats.Kept := 0;
  AToolStats.Dropped := 0;
  AToolStats.Added := 0;
  ATextStats := AToolStats;
  AToolItems := nil;
  ATextItems := nil;
  AErr := '';
  if not SessionToolNames(AHome, AIdA, LToolsA, AErr) then
    Exit;
  if not SessionToolNames(AHome, AIdB, LToolsB, AErr) then
    Exit;
  if not SessionMessageTexts(AHome, AIdA, LTextsA, AErr) then
    Exit;
  if not SessionMessageTexts(AHome, AIdB, LTextsB, AErr) then
    Exit;
  AToolItems := SessionDiffStrings(LToolsA, LToolsB, AToolStats);
  ATextItems := SessionDiffStrings(LTextsA, LTextsB, ATextStats);
  Result := True;
end;

{ F-series Wave 4c: 本树 vs 他会话文本比较（结构面经他会话工具名提取，
  文本面经调用方本树文本 vs 他会话文本；失败即 False + AErr，无半输出）。 }
function SessionCompareSessionsByTexts(const AHome: string;
  const ATextsA: array of string; const AOtherId: string;
  out AToolStats, ATextStats: TSessionCompareStats;
  out AToolItems: TSessionCompareItems; out ATextItems: TSessionCompareItems;
  out AErr: string): Boolean;
var
  LToolsB, LTextsB: TStringArray;
begin
  Result := False;
  AToolStats.Total := 0;
  AToolStats.Kept := 0;
  AToolStats.Dropped := 0;
  AToolStats.Added := 0;
  ATextStats := AToolStats;
  AToolItems := nil;
  ATextItems := nil;
  AErr := '';
  if not SessionToolNames(AHome, AOtherId, LToolsB, AErr) then
    Exit;
  if not SessionMessageTexts(AHome, AOtherId, LTextsB, AErr) then
    Exit;
  AToolItems := SessionDiffStrings([], LToolsB, AToolStats);
  ATextItems := SessionDiffStrings(ATextsA, LTextsB, ATextStats);
  Result := True;
end;

end.
