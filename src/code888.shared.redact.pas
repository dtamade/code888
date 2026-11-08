unit code888.shared.redact;

{**
 * 外发脱敏纯函数共享单源（T-51b；对标 xai-grok-secrets 最小子集）。
 *
 * 原实现寄居 session.export（正源超集：JSON 转义键形 + PEM 双形 + 干净零拷贝），
 * 但 workspace.permission 为「纯逻辑、无 IO」叶，经 session.export 转发会拉入
 * 会话落盘面；T-51b 将扫描器下沉本底座单元，三方（session.export /
 * workspace.permission / tui.statusproc）同源消费，无第二套实现。
 *
 * secret 键值 / Bearer token / PEM 私钥整块 → '[redacted]' 系标记；
 * 纯函数无 IO；输出面专用，不改存储真源。终态 core.text.redact 见 bridge §6.6。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  REDACTED = '[redacted]';
  REDACTED_PKEY = '[redacted:private-key]';

{ 脱敏（ACount 返标记数；干净文本引用计数零拷贝）。 }
function SanitizeText(const S: string; out ACount: Integer): string;
function SanitizeText(const S: string): string;

implementation

uses
  nextpas.core.text.builder,
  nextpas.core.text.conv;

function IsWordChar(C: Char): Boolean; inline;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_') or (C = '-');
end;

{ 版本后缀归一：api_key_2 → api_key、client_secret_v2 → client_secret、
  token2 → token；'2fa' 无尾随数字保持不变。逐轮剥尾随数字 + 可选
  版本标记 'v' + 单个分隔符 [_-]，词干为空时停手（key2 剥后为裸 key，
  不在表内，仍判非密钥）。输入为已小写词，大小写分支只为直调健壮。 }
function StripSecretVersionSuffix(const W: string): string;
var
  S: string;
  E, DLen: Integer;
begin
  S := W;
  while Length(S) > 0 do
  begin
    E := Length(S);
    while (E >= 1) and (S[E] >= '0') and (S[E] <= '9') do
      Dec(E);
    DLen := Length(S) - E;
    if DLen = 0 then
      Break;
    if (E >= 1) and ((S[E] = 'v') or (S[E] = 'V')) then
      Dec(E);
    if (E >= 1) and ((S[E] = '_') or (S[E] = '-')) then
      Dec(E);
    if E < 1 then
      Break;
    S := Copy(S, 1, E);
  end;
  Result := S;
end;

{ 整词精确匹配，`my_secret_key` 等复合词仍不命中是已知局限。 }
function IsSecretKey(const W: string): Boolean;
var
  S: string;
begin
  S := StripSecretVersionSuffix(W);
  Result := (S = 'apikey') or (S = 'api_key') or (S = 'api-key') or
    (S = 'api_keys') or (S = 'auth_token') or (S = 'authtoken') or
    (S = 'access_token') or (S = 'accesstoken') or
    (S = 'refresh_token') or (S = 'refreshtoken') or
    (S = 'client_secret') or (S = 'clientsecret') or
    (S = 'private_key') or (S = 'privatekey') or
    (S = 'secret_key') or (S = 'secretkey') or
    (S = 'access_key') or (S = 'accesskey') or (S = 'x-api-key') or
    (S = 'secret') or (S = 'token') or
    (S = 'password') or (S = 'passwd') or (S = 'pwd');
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

{ 小写 haystack 上的大小写不敏感词匹配（W 已小写） }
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

function IsTokenChar(C: Char): Boolean; inline;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_') or (C = '-');
end;

function IsAlnumChar(C: Char): Boolean; inline;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9'));
end;

function IsUpperDigit(C: Char): Boolean; inline;
begin
  Result := ((C >= 'A') and (C <= 'Z')) or ((C >= '0') and (C <= '9'));
end;

function CountTokenRun(const S: string; AStart: Integer): Integer;
var
  J: Integer;
begin
  J := AStart;
  while (J <= Length(S)) and IsTokenChar(S[J]) do
    Inc(J);
  Result := J - AStart;
end;

function CountAlnumRun(const S: string; AStart: Integer): Integer;
var
  J: Integer;
begin
  J := AStart;
  while (J <= Length(S)) and IsAlnumChar(S[J]) do
    Inc(J);
  Result := J - AStart;
end;

function CountUpperRun(const S: string; AStart: Integer): Integer;
var
  J: Integer;
begin
  J := AStart;
  while (J <= Length(S)) and IsUpperDigit(S[J]) do
    Inc(J);
  Result := J - AStart;
end;

{ R933：裸 provider / VCS / 云密钥前缀 + 裸 JWT。对照 grok
  xai-grok-secrets/sanitizer.rs 的 API_KEY_PREFIX/AWS/GITHUB/VENDOR/
  GOOGLE/JWT 五组正则；前缀前要求词边界，阈值取同值（sk-/xai- 20、
  AWS 16、GitHub 20、GitLab/Slack 10、Google 35、JWT 三段各 8）。
  返回 ALen = 整段长度（含前缀）；绝不跨越词内子串（task-runner 等）。 }
function TryVendorTokenAt(const S: string; APos: Integer;
  out ALen: Integer): Boolean;
var
  R, J, Start2: Integer;
  Prefix: string;
begin
  ALen := 0;
  Result := False;
  if (APos < 1) or (APos > Length(S)) then
    Exit;
  if (APos > 1) and IsWordChar(S[APos - 1]) then
    Exit;
  { R937 快门：8 类前缀的首字母全集 = s(sk-/sk_)、x(xai-/xox/xapp)、
    A(AKIA/ASIA/AIza)、g(gh*/github_pat_/glpat-)、e(eyJ)。实现内所有前缀
    字面量大小写敏感，故不含大写 S/X/G/E。主循环每个未跳过字符都会调本
    函数；先把绝大多数的普通字符短路，避免每字符无条件 Copy(S,APos,11)
    的堆分配（1.3MB 纯文本实测 ~390ms；活会话 11MB 量级约 3.4s）。
    集合改动必须同步本函数前缀表与门测 R937 的 12 条语料。 }
  case S[APos] of
    's', 'x', 'A', 'g', 'e': ;
  else
    Exit;
  end;
  Prefix := Copy(S, APos, 11);
  if (Copy(Prefix, 1, 3) = 'sk-') or (Copy(Prefix, 1, 3) = 'sk_') then
  begin
    R := CountTokenRun(S, APos + 3);
    if R >= 20 then
    begin
      ALen := 3 + R;
      Exit(True);
    end;
    Exit;
  end;
  if Copy(Prefix, 1, 4) = 'xai-' then
  begin
    R := CountTokenRun(S, APos + 4);
    if R >= 20 then
    begin
      ALen := 4 + R;
      Exit(True);
    end;
    Exit;
  end;
  if (Copy(Prefix, 1, 4) = 'AKIA') or (Copy(Prefix, 1, 4) = 'ASIA') then
  begin
    R := CountUpperRun(S, APos + 4);
    if (R = 16) and
      ((APos + 20 > Length(S)) or (not IsWordChar(S[APos + 20]))) then
    begin
      ALen := 20;
      Exit(True);
    end;
    Exit;
  end;
  if Copy(Prefix, 1, 4) = 'AIza' then
  begin
    R := CountTokenRun(S, APos + 4);
    if (R = 35) and
      ((APos + 39 > Length(S)) or (not IsWordChar(S[APos + 39]))) then
    begin
      ALen := 39;
      Exit(True);
    end;
    Exit;
  end;
  if (Copy(Prefix, 1, 2) = 'gh') and (Length(Prefix) >= 4) and
    (Prefix[3] in ['p', 'o', 'u', 's', 'r']) and (Prefix[4] = '_') then
  begin
    R := CountAlnumRun(S, APos + 4);
    if R >= 20 then
    begin
      ALen := 4 + R;
      Exit(True);
    end;
    Exit;
  end;
  if Copy(Prefix, 1, 11) = 'github_pat_' then
  begin
    R := CountAlnumRun(S, APos + 11);
    if R >= 20 then
    begin
      ALen := 11 + R;
      Exit(True);
    end;
    Exit;
  end;
  if Copy(Prefix, 1, 6) = 'glpat-' then
  begin
    R := CountTokenRun(S, APos + 6);
    if R >= 10 then
    begin
      ALen := 6 + R;
      Exit(True);
    end;
    Exit;
  end;
  if (Copy(Prefix, 1, 5) = 'xoxa-') or (Copy(Prefix, 1, 5) = 'xoxb-') or
    (Copy(Prefix, 1, 5) = 'xoxp-') or (Copy(Prefix, 1, 5) = 'xapp-') then
  begin
    R := CountTokenRun(S, APos + 5);
    if R >= 10 then
    begin
      ALen := 5 + R;
      Exit(True);
    end;
    Exit;
  end;
  { 裸 JWT：eyJ + 三段 base64url（各 >=8），无 Bearer/sk- 前缀。 }
  if Copy(Prefix, 1, 3) = 'eyJ' then
  begin
    J := APos;
    while (J <= Length(S)) and IsTokenChar(S[J]) do
      Inc(J);
    if (J - APos >= 8) and (J <= Length(S)) and (S[J] = '.') then
    begin
      Inc(J);
      Start2 := J;
      while (J <= Length(S)) and IsTokenChar(S[J]) do
        Inc(J);
      if (J - Start2 >= 8) and (J <= Length(S)) and (S[J] = '.') then
      begin
        Inc(J);
        Start2 := J;
        while (J <= Length(S)) and IsTokenChar(S[J]) do
          Inc(J);
        if (J - Start2 >= 8) and
          ((J > Length(S)) or (not IsWordChar(S[J]))) then
        begin
          ALen := J - APos;
          Exit(True);
        end;
      end;
    end;
  end;
end;

{ R935：URL 结束位置。IPv6 字面量 authority（`scheme://[addr]`，含
  `user:pw@[addr]`）内的方括号对属于 host，不能当 URL 终止符——否则
  `https://[2001:db8::1]/x?state=...` 会在 '[' 处截断，回退通用 secret 键
  扫描，而 `state`/`code`/`id_token`/`assertion`/`auth`/`key`/`session_id`/
  `subject_token`/`code_verifier`/`requested_token` 这 10 个键只在 URL 敏感
  名单里、通用扫描不认 → 泄密。借 grok `sanitizer.rs` 的模式覆盖，但修其
  `URL_REGEX` 把 `[]` 一律排除导致的 IPv6 截断（grok 已知边界）。
  判定单源：authority = `://` **之后**到首个 `/ ? #` 之前；仅此段内的 `[`
  开启方括号模式，配对 `]` 关闭；段外的 `[`/`]`（Markdown 链接、JSON 数组、
  孤立尾括号）仍是边界。方括号内遇空白/引号/反斜杠即视为畸形并退出
  （fail-closed，不吞掉 JSON/文本结构）；无配对 `]` 同样按边界终止。
  扫描从 authority 起点开始（scheme 段恒无边界字符，Result 自然含全 URL）。 }
function UrlEndAt(const S: string; AStart: Integer): Integer;
var
  C: Char;
  P, SchemeEnd: Integer;
  InAuthority, InBracket: Boolean;
begin
  { 定位本 URL 的 '://' 尾（调用方已确认 http(s) 前缀，最长 8 字符） }
  SchemeEnd := 0;
  P := AStart;
  while (P <= Length(S)) and (P <= AStart + 8) do
  begin
    if (P + 2 <= Length(S)) and (S[P] = ':') and
      (S[P + 1] = '/') and (S[P + 2] = '/') then
    begin
      SchemeEnd := P + 2;
      Break;
    end;
    Inc(P);
  end;
  InAuthority := SchemeEnd > 0;
  InBracket := False;
  { scheme + '://' 段恒无边界字符；从 authority 首字符开始扫，避免把
    '://' 自身的 '/' 误当 authority 结束。 }
  if SchemeEnd > 0 then
    P := SchemeEnd + 1
  else
    P := AStart;
  while P <= Length(S) do
  begin
    C := S[P];
    if InAuthority then
    begin
      if C = '[' then
      begin
        InBracket := True;
        Inc(P);
        Continue;
      end;
      if (C = ']') and InBracket then
      begin
        InBracket := False;
        Inc(P);
        Continue;
      end;
      if InBracket then
      begin
        { 未闭合方括号内出现边界字符：畸形，退出方括号模式并落通用判定，
          不把后续 JSON/文本结构吞进 URL。 }
        if (C = ' ') or (C = #9) or (C = #10) or (C = #13) or
          (C = '"') or (C = '''') or (C = '\') then
          InBracket := False
        else
        begin
          Inc(P);
          Continue;
        end;
      end;
      { authority 结束：path/query/fragment 起始；此后 '[' / ']' 仍是边界。 }
      if (C = '/') or (C = '?') or (C = '#') then
        InAuthority := False;
    end;
    if (C = ' ') or (C = #9) or (C = #10) or (C = #13) or
      (C = '"') or (C = '''') or (C = '<') or (C = '>') or
      (C = '(') or (C = ')') or (C = '[') or (C = ']') or
      (C = '{') or (C = '}') or (C = ',') or (C = ';') or
      (C = '`') or (C = '\') then
      Break;
    Inc(P);
  end;
  Result := P;
end;

{ 敏感查询参数名单对照 grok sanitizer.rs SENSITIVE_QUERY_PARAMS。 }
function IsSensitiveQueryKey(const K: string): Boolean;
begin
  Result := (K = 'access_token') or (K = 'api_key') or
    (K = 'apikey') or (K = 'assertion') or (K = 'auth') or
    (K = 'client_secret') or (K = 'code') or (K = 'code_verifier') or
    (K = 'id_token') or (K = 'key') or (K = 'password') or
    (K = 'refresh_token') or (K = 'requested_token') or
    (K = 'session_id') or (K = 'state') or (K = 'subject_token') or
    (K = 'token');
end;

function RedactQuery(const AQuery: string; out ACount: Integer): string;
var
  I, J, Eq: Integer;
  Part, Key, Val: string;
begin
  ACount := 0;
  Result := '';
  I := 1;
  while I <= Length(AQuery) do
  begin
    J := I;
    while (J <= Length(AQuery)) and (AQuery[J] <> '&') do
      Inc(J);
    Part := Copy(AQuery, I, J - I);
    Eq := Pos('=', Part);
    if Eq > 0 then
    begin
      Key := LowerCase(Copy(Part, 1, Eq - 1));
      Val := Copy(Part, Eq + 1, MaxInt);
      if IsSensitiveQueryKey(Key) and (Val <> '') then
      begin
        Part := Copy(Part, 1, Eq) + REDACTED;
        Inc(ACount);
      end;
    end;
    if Result <> '' then
      Result := Result + '&';
    Result := Result + Part;
    I := J + 1;
  end;
end;

{ R933：URL 整段改写——userinfo 一律标；查询参数按敏感名单标值。
  返回 False = 无需改写（调用方仍应整段跳过通用 key 扫描，避免把
  `?api_key=x&user=bob` 的 `&` 当成值的一部分）。 }
function TryRedactUrlAt(const S: string; AStart, AEnd: Integer;
  out AOut: string; out ACount: Integer): Boolean;
var
  Raw, Rest, Scheme, Authority, Tail, Path, Query, Frag, NewAuth,
    NewQuery: string;
  SchemeEnd, AuthEnd, AtPos, QPos, HashPos, I, QCnt: Integer;
begin
  Result := False;
  AOut := '';
  ACount := 0;
  Raw := Copy(S, AStart, AEnd - AStart);
  SchemeEnd := Pos('://', Raw);
  if SchemeEnd = 0 then
    Exit;
  Scheme := LowerCase(Copy(Raw, 1, SchemeEnd - 1));
  if (Scheme <> 'http') and (Scheme <> 'https') then
    Exit;
  Rest := Copy(Raw, SchemeEnd + 3, MaxInt);
  AuthEnd := Length(Rest) + 1;
  for I := 1 to Length(Rest) do
    if Rest[I] in ['/', '?', '#'] then
    begin
      AuthEnd := I;
      Break;
    end;
  Authority := Copy(Rest, 1, AuthEnd - 1);
  Tail := Copy(Rest, AuthEnd, MaxInt);
  if Authority = '' then
    Exit;
  NewAuth := Authority;
  AtPos := 0;
  for I := 1 to Length(Authority) do
    if Authority[I] = '@' then
      AtPos := I;
  if AtPos > 0 then
  begin
    NewAuth := REDACTED + Copy(Authority, AtPos, MaxInt);
    Inc(ACount);
  end;
  Path := '';
  Query := '';
  Frag := '';
  HashPos := Pos('#', Tail);
  if HashPos > 0 then
  begin
    Frag := Copy(Tail, HashPos + 1, MaxInt);
    Tail := Copy(Tail, 1, HashPos - 1);
  end;
  QPos := Pos('?', Tail);
  if QPos > 0 then
  begin
    Query := Copy(Tail, QPos + 1, MaxInt);
    Path := Copy(Tail, 1, QPos - 1);
  end
  else
    Path := Tail;
  NewQuery := Query;
  if Query <> '' then
  begin
    NewQuery := RedactQuery(Query, QCnt);
    Inc(ACount, QCnt);
  end;
  if (NewAuth = Authority) and (NewQuery = Query) then
    Exit;
  AOut := Scheme + '://' + NewAuth + Path;
  if QPos > 0 then
    AOut := AOut + '?' + NewQuery;
  if HashPos > 0 then
    AOut := AOut + '#' + Frag;
  Result := True;
end;

function SanitizeText(const S: string; out ACount: Integer): string;
var
  Slow: string;
  I, J, K, VStart, VEnd, LCnt, VLen: Integer;
  LUrl: string;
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
    { R933：URL 优先整段处理（userinfo + 敏感查询参数）；无论是否改写都跳段，
      避免通用 key 扫描把 `?api_key=x&user=bob` 的 `&` 当成值的一部分。 }
    if (S[I] in ['h', 'H']) and
      ((I = 1) or (not IsWordChar(S[I - 1]))) and
      ((Copy(Slow, I, 7) = 'http://') or (Copy(Slow, I, 8) = 'https://')) then
    begin
      J := UrlEndAt(S, I);
      if TryRedactUrlAt(S, I, J, LUrl, LCnt) then
      begin
        Emit(LUrl);
        Inc(ACount, LCnt);
      end
      else
        Emit(Copy(S, I, J - I));
      I := J;
      Continue;
    end;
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
    { Bearer 令牌：留 scheme，吞 token。R937 词首快门：'bearer' 只在
      Slow[I]='b' 时才可能命中，避免每字符做 6 次逐字比较。 }
    if (Slow[I] = 'b') and MatchWordAtFold(Slow, 'bearer', I) then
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
    { R933：裸 provider/VCS/云密钥或裸 JWT（无键名、无 Bearer 前缀）。 }
    if TryVendorTokenAt(S, I, VLen) then
    begin
      EmitRedacted;
      Inc(I, VLen);
      Continue;
    end;
    { secret 键：key [: =] [quote] value → 值一标 }
    if IsWordChar(S[I]) then
    begin
      J := I;
      while (J <= Length(S)) and IsWordChar(S[J]) do
        Inc(J);
      { R937 词首快门：IsSecretKey 的 24 个词干首字母全集 = a/c/p/r/s/t/x
        （StripSecretVersionSuffix 只剥尾部，首字母不变）。主循环每个
        IsWordChar 词都会 Copy(Slow,I,J-I) 分配词串再查表；先短路绝大多数
        普通词（JSON 密集文本里 id/kind/payload/role/text 等全不在集合内）。
        集合改动必须同步 IsSecretKey 词表与门测 R937 等价语料。 }
      if (Slow[I] in ['a', 'c', 'p', 'r', 's', 't', 'x']) and
        IsSecretKey(Copy(Slow, I, J - I)) then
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

end.
