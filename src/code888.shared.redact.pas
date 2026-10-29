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

end.
