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
  code888.session.core;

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

{ 脱敏单源（纯函数；ACount 返标记数；干净文本字节一致）。
  本单元 SanitizeText 为正源超集（含 JSON 转义键形 + PEM 双形 + 干净零拷贝）；
  workspace.permission.RedactSecrets 为一行薄转发（实现节 uses 本单元）；
  终态 core.text.redact 见 bridge §6.6。 }
function SanitizeText(const S: string; out ACount: Integer): string;
function SanitizeText(const S: string): string;
{ W3 S7 行切分单源（去 #13，留空行由调用方跳过）；旧名 SplitExportLines 兼容保留一轮 }
function SplitSessionLines(const S: string): TStringArray;
function SplitExportLines(const S: string): TStringArray;

{ 全量导出。ASanitize=True 默认（fail-closed 向安全）；
  ADestination=edLink 先过三态门（恒拒，理由见 ShareLinkAllowed）。
  成功 → AJson 为导出文档；失败 → False + AErr（会话缺失/坏行/超限）。 }
function ExportSessionToJson(const AHome, ASessId: string;
  ASanitize: Boolean; ADestination: TExportDestination;
  AMode: TShareMode; out AJson, AErr: string): Boolean;

implementation

uses
  nextpas.core.exception;

function ShareModeName(AMode: TShareMode): string;
begin
  case AMode of
    smManual: Result := 'manual';
    smAuto: Result := 'auto';
    smDisabled: Result := 'disabled';
  end;
end;

function ParseShareMode(const S: string; out AMode: TShareMode): Boolean;
var
  L: string;
begin
  Result := True;
  L := LowerCase(Trim(S));
  if L = 'manual' then AMode := smManual
  else if L = 'auto' then AMode := smAuto
  else if L = 'disabled' then AMode := smDisabled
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
    AReason := 'default';
    Exit;
  end;
  if ParseShareMode(L, AMode) then
  begin
    AReason := 'configured';
    Exit;
  end;
  AMode := smDisabled;
  AReason := 'unknown share mode "' + L + '", fail-closed to disabled';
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
      AReason := 'sharing is disabled in configuration';
    smManual:
      AReason := 'no share relay configured (manual mode keeps export local)';
    smAuto:
      AReason := 'no share relay configured (auto-share needs a relay)';
  end;
end;

{ ── 脱敏扫描器 ──────────────────────────────────────────────────── }

const
  REDACTED = '[redacted]';
  REDACTED_PKEY = '[redacted:private-key]';

function IsWordChar(C: Char): Boolean; inline;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_') or (C = '-');
end;

function IsSecretKey(const W: string): Boolean;
begin
  Result := (W = 'apikey') or (W = 'api_key') or (W = 'api-key') or
    (W = 'api_keys') or (W = 'auth_token') or (W = 'authtoken') or
    (W = 'access_token') or (W = 'accesstoken') or
    (W = 'refresh_token') or (W = 'refreshtoken') or
    (W = 'client_secret') or (W = 'clientsecret') or
    (W = 'secret') or (W = 'token') or
    (W = 'password') or (W = 'passwd') or (W = 'pwd');
end;

function MatchWordAt(const S, W: string; APos: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  if APos < 1 then
    Exit;
  if APos + Length(W) - 1 > Length(S) then
    Exit;
  if (APos > 1) and IsWordChar(S[APos - 1]) then
    Exit;
  for I := 1 to Length(W) do
    if S[APos + I - 1] <> W[I] then
      Exit;
  if (APos + Length(W) <= Length(S)) and IsWordChar(S[APos + Length(W)]) then
    Exit;
  Result := True;
end;

{ 小写haystack 上的大小写不敏感词匹配（W 已小写） }
function MatchWordAtFold(const Slow, W: string; APos: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  if APos < 1 then
    Exit;
  if APos + Length(W) - 1 > Length(Slow) then
    Exit;
  if (APos > 1) and IsWordChar(Slow[APos - 1]) then
    Exit;
  for I := 1 to Length(W) do
    if Slow[APos + I - 1] <> W[I] then
      Exit;
  if (APos + Length(W) <= Length(Slow)) and IsWordChar(Slow[APos + Length(W)]) then
    Exit;
  Result := True;
end;

function IsValueDelim(C: Char): Boolean; inline;
begin
  Result := (C = ' ') or (C = #9) or (C = #10) or (C = #13) or
    (C = '"') or (C = '''') or (C = ',') or (C = '}') or (C = ']') or
    (C = ';');
end;

function SanitizeText(const S: string; out ACount: Integer): string;
var
  Slow: string;
  I, J, K, VStart, VEnd: Integer;
  B: IStringBuilder;
  Q: Char;
  EscQ: Boolean;

  procedure Emit(const Frag: string);
  begin
    B.AppendStr(Frag);
  end;

  procedure EmitRedacted;
  begin
    B.AppendStr(REDACTED);
    Inc(ACount);
  end;

  { JSON 行感知推进：停在 #10 或非转义引号（PEM base64 体无引号；
    events.jsonl 单行事件经此天然有界，不会吞掉行尾 JSON） }
  function ScanLineEnd(APos: Integer): Integer;
  begin
    Result := APos;
    while Result <= Length(S) do
    begin
      if S[Result] = '\' then
        Inc(Result, 2)
      else if (S[Result] = #10) or (S[Result] = '"') then
        Break
      else
        Inc(Result);
    end;
  end;

begin
  ACount := 0;
  if S = '' then
    Exit('');
  Slow := LowerCase(S);
  B := MakeStringBuilder(8192);
  I := 1;
  while I <= Length(S) do
  begin
    { PEM 私钥块：整块一标（标记本身 JSON 安全）。
      双形：原始换行（逐行找 END）与 JSON 转义（同串内找 END，
      `\"`/`\n` 皆按转义跳过，天然以串尾为界）。 }
    if (S[I] = '-') and MatchWordAt(S, '-----BEGIN', I) then
    begin
      J := ScanLineEnd(I);
      if Pos('PRIVATE KEY', Copy(S, I, J - I)) > 0 then
      begin
        if (J <= Length(S)) and (S[J] = '"') then
        begin
          { 转义形：END 必在同串内，否则吞至串尾（fail-closed） }
          K := I;
          while K < J do
          begin
            if (S[K] = '-') and MatchWordAt(S, '-----END', K) then
              Break;
            if S[K] = '\' then
              Inc(K, 2)
            else
              Inc(K);
          end;
          Emit(REDACTED_PKEY);
          Inc(ACount);
          { 串整体被标替代，收尾引号留给主循环原样吐出（保 JSON 合法） }
          I := J;
          Continue;
        end;
        { 原始形：逐行找 END }
        K := J;
        while K <= Length(S) do
        begin
          if (S[K] = '-') and MatchWordAt(S, '-----END', K) then
          begin
            K := ScanLineEnd(K);
            Emit(REDACTED_PKEY);
            Inc(ACount);
            I := K;
            Break;
          end;
          if S[K] = '\' then
            Inc(K, 2)
          else
            Inc(K);
        end;
        if K > Length(S) then
        begin
          { 无 END：吞至串尾（fail-closed 不漏半块） }
          Emit(REDACTED_PKEY);
          Inc(ACount);
          I := Length(S) + 1;
        end;
        Continue;
      end;
    end;
    { Bearer 令牌：留 scheme，吞 token }
    if MatchWordAtFold(Slow, 'bearer', I) then
    begin
      J := I + Length('bearer');
      if (J <= Length(S)) and ((S[J] = ' ') or (S[J] = #9)) then
      begin
        while (J <= Length(S)) and ((S[J] = ' ') or (S[J] = #9)) do
          Inc(J);
        VStart := J;
        while (J <= Length(S)) and (not IsValueDelim(S[J])) do
          Inc(J);
        if J > VStart then
        begin
          Emit(Copy(S, I, VStart - I));
          EmitRedacted;
          I := J;
          Continue;
        end;
      end;
    end;
    { secret 键：key [: =] [quote] value → 值一标 }
    if IsWordChar(S[I]) then
    begin
      J := I;
      while (J <= Length(S)) and IsWordChar(S[J]) do
        Inc(J);
      if IsSecretKey(Copy(Slow, I, J - I)) then
      begin
        K := J;
        { JSON 引号键（"key" / \"key\"）：吞收尾引号再找分隔符 }
        if (K <= Length(S)) and (S[K] = '\') and (K < Length(S)) and
          ((S[K + 1] = '"') or (S[K + 1] = '''')) then
          Inc(K, 2)
        else if (K <= Length(S)) and ((S[K] = '"') or (S[K] = '''')) then
          Inc(K);
        while (K <= Length(S)) and ((S[K] = ' ') or (S[K] = #9)) do
          Inc(K);
        if (K <= Length(S)) and ((S[K] = ':') or (S[K] = '=')) then
        begin
          Inc(K);
          while (K <= Length(S)) and ((S[K] = ' ') or (S[K] = #9)) do
            Inc(K);
          Q := #0;
          EscQ := False;
          if (K <= Length(S)) and (S[K] = '\') and (K < Length(S)) and
            ((S[K + 1] = '"') or (S[K + 1] = '''')) then
          begin
            { JSON 转义形（events.jsonl 主形）：\"value\" }
            Q := S[K + 1];
            EscQ := True;
            Inc(K, 2);
          end
          else if (K <= Length(S)) and ((S[K] = '"') or (S[K] = '''')) then
          begin
            Q := S[K];
            Inc(K);
          end;
          VStart := K;
          if Q <> #0 then
          begin
            { 引号值：到配对引号（反斜杠转义跳过），JSON 主形精确 }
            if EscQ then
            begin
              while K <= Length(S) do
              begin
                if (S[K] = '\') and (K < Length(S)) and (S[K + 1] = Q) then
                  Break
                else if S[K] = '\' then
                  Inc(K, 2)
                else
                  Inc(K);
              end;
            end
            else
              while K <= Length(S) do
              begin
                if (S[K] = '\') and (K < Length(S)) then
                  Inc(K, 2)
                else if S[K] = Q then
                  Break
                else
                  Inc(K);
              end;
            VEnd := K;
          end
          else
          begin
            while (K <= Length(S)) and (not IsValueDelim(S[K])) do
              Inc(K);
            VEnd := K;
          end;
          if VEnd > VStart then
          begin
            Emit(Copy(S, I, VStart - I));
            EmitRedacted;
            I := VEnd;
            Continue;
          end;
        end;
      end;
    end;
    B.AppendChar(S[I]);
    Inc(I);
  end;
  { 干净文本零拷贝：引用计数返回，不复制字节 }
  if ACount = 0 then
    Result := S
  else
    Result := B.ToString;
end;

function SanitizeText(const S: string): string;
var
  N: Integer;
begin
  Result := SanitizeText(S, N);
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

function ExportSessionToJson(const AHome, ASessId: string;
  ASanitize: Boolean; ADestination: TExportDestination;
  AMode: TShareMode; out AJson, AErr: string): Boolean;
var
  Sess: TSession;
  LinkReason: string;
  Body, Line: string;
  Lines: TStringArray;
  I, Total, NRed, LRed: Integer;
  Doc: IJsonDocument;
  B: IJsonBuilder;
  Ev: TEvent;
  SnapN, EvIdx: Integer;
  HasWAL: Boolean;
begin
  Result := False;
  AJson := '';
  AErr := '';
  if ADestination = edLink then
  begin
    if not ShareLinkAllowed(AMode, LinkReason) then
    begin
      AErr := 'share link refused: ' + LinkReason;
      Exit;
    end;
  end;
  try
    RequireValidSessionId(ASessId, 'export');
  except
    on E: EInvalidArgument do
    begin
      AErr := 'invalid session id: ' + ASessId;
      Exit;
    end;
  end;
  try
    Sess := LoadSessionById(AHome, ASessId);
  except
    on E: ESessionNotFound do
    begin
      AErr := 'session not found: ' + ASessId;
      Exit;
    end;
    on E: ESessionError do
    begin
      AErr := 'session unreadable: ' + ASessId;
      Exit;
    end;
  end;
  try
    try
      if not Exists(PathJoin2(Sess.PersistDir, 'events.jsonl')) then
        Body := ''
      else
        Body := ReadFileText(PathJoin2(Sess.PersistDir, 'events.jsonl'));
    except
      on E: Exception do
      begin
        AErr := 'export read failed: ' + ASessId;
        Exit;
      end;
    end;
    if Length(Body) > EXPORT_MAX_BYTES then
    begin
      AErr := 'session too large to export: ' + ASessId;
      Exit;
    end;
    Lines := SplitExportLines(Body);
    Total := 0;
    NRed := 0;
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
    if ADestination = edLink then
      B.Str('link')
    else
      B.Str('file');
    B.Key('events');
    B.BeginArray;
    { P0 快照+WAL 回放：内存按 2000 快照截断，WAL（events.jsonl）为全量权威；
      非空 WAL 即逐行回放复现全历史（坏行 fail-closed 无半文档）；
      空 WAL（无文件/零事件）回退内存快照，保证空会话可导出 }
    HasWAL := False;
    for I := 0 to High(Lines) do
      if Trim(Lines[I]) <> '' then
      begin
        HasWAL := True;
        Break;
      end;
    if HasWAL then
    begin
      for I := 0 to High(Lines) do
      begin
        Line := Trim(Lines[I]);
        if Line = '' then
          Continue;
        if not TryJsonParse(Line, Doc) then
        begin
          AErr := 'session corrupt at event line, export aborted: ' + ASessId;
          Exit;
        end;
        if ASanitize then
        begin
          Line := SanitizeText(Line, LRed);
          NRed := NRed + LRed;
        end;
        B.RawJson(Line);
        Inc(Total);
      end;
    end
    else
    begin
      SnapN := Sess.EventCount;
      for EvIdx := 0 to SnapN - 1 do
      begin
        Ev := Sess.GetEvent(EvIdx);
        Line := EventToJSON(Ev);
        if ASanitize then
        begin
          Line := SanitizeText(Line, LRed);
          NRed := NRed + LRed;
        end;
        B.RawJson(Line);
        Inc(Total);
      end;
    end;
    B.EndArray;
    B.Key('redactions');
    B.Int(NRed);
    B.Key('events_count');
    B.Int(Total);
    B.EndObject;
    AJson := B.ToString;
    Result := True;
  finally
    Sess.Free;
  end;
end;

end.
