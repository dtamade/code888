unit code888.provider.local;

{**
 * R76 — 本地模型自动发现。
 *
 * 为什么：四家里只有 opencode 在零配置下真能出结果——它内置免费档。
 * 那个模式要有人付费，本仓不做。但「零配置就能看到真结果」还有一条不需要
 * 花钱的路：**用户本机可能已经在跑模型**（Ollama / llama.cpp / LM Studio 等
 * 都提供 OpenAI 兼容端点）。此前这些服务对 code888 完全不可见，用户拿到
 * fake-reply 时并不知道本机就有能用的模型。
 *
 * 本单元只做两件事：探测候选端点是否在跑，以及**说出它是什么**。
 *
 * 契约：
 *  · 探测严格限本机回环（127.0.0.1），绝不扫局域网——那不是「本地模型」。
 *  · 超时短（默认 300ms），零配置路径不能被网络探测拖慢。
 *  · 探测失败 = 不存在，不报错、不重试、不影响原有 fake/凭据路径。
 *  · 只在**没有任何凭据**时参与决策（凭据优先，见 cli.analyze）。
 *  · 每个候选都返回可展示的名字与 base URL，供提示用户"正在用本机模型"。
 *
 * 借鉴：Ollama 的 /api/tags 与 OpenAI 兼容 /v1/models 是事实标准形状；
 * 这里只探端口与路径可达性，不解析模型清单（模型名交给 provider 层与
 * CODE888_OPENAI_MODEL 缺省，避免在本单元引入第二个模型目录）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  { 一个被识别为「本机模型服务」的候选。Found 为 False 时其余字段无意义。 }
  TLocalModelEndpoint = record
    Found: Boolean;
    { 展示名（给用户看："Ollama"、"llama.cpp"…） }
    Name: string;
    { OpenAI 兼容 base URL，可直接喂给 openai_compat（形如
      http://127.0.0.1:11434/v1） }
    BaseURL: string;
    { 探测命中的端口 }
    Port: UInt16;
  end;

const
  { 探测超时：零配置路径上的额外延迟上限。300ms 足够连本机回环，
    又不足以让用户在交互里察觉到。 }
  kLocalProbeTimeoutMs = 300;
  { R80：自动拉起后等待端口可用的上限。ollama 冷启动要加载清单，
    给到 8s；超时即当作没启动（不报错）。 }
  kLocalStartTimeoutMs = 8000;
  { ollama 的固定端口。自动拉起只针对它——其余候选不具备「启动即服务」语义。 }
  kOllamaPort: UInt16 = 11434;

{ 依次探测已知本地服务，返回第一个可用的。
  AExcludePort：跳过某端口（用于负向控制与自我排除），0 = 不排除。
  返回 Found=False 表示本机没有可用的本地模型服务——调用方应继续原有
  fake/凭据决策，而不是把它当错误。 }
function DetectLocalModel(out AEndpoint: TLocalModelEndpoint): Boolean;
function DetectLocalModelExcluding(APort: UInt16;
  out AEndpoint: TLocalModelEndpoint): Boolean;

{ 把探测结果格式化为一行用户提示（stderr 用）：
  `note: using local model server "Ollama" at http://127.0.0.1:11434/v1` }
function LocalModelNotice(const AEndpoint: TLocalModelEndpoint): string;

{ R80：本机**已装但未启动**的 Ollama 可以自动拉起。

  为什么只做 Ollama 这一个：它是唯一有标准「启动即服务」语义的本地运行时
  （`ollama serve` 起 OpenAI 兼容端点）。llama.cpp / LM Studio / vLLM 都需要
  用户先指定模型文件或图形界面，自动拉起会变成猜。

  严格边界（这些是安全与可预期性要求，不是实现细节）：
   · **只拉起，绝不下载或安装**。命令不存在就直接放弃，不改用户机器。
   · 只走 `ollama serve`，不传任何参数、不设任何环境变量。
   · 拉起后**轮询到端口可用**（有超时），失败即当作没启动。
   · 拉起是**尽力而为**：失败不报错、不影响原有 fake/凭据路径。
   · 拉起过的进程 detach 出去，父进程退出后它继续服务（用户下次直接可用）。 }
function TryStartLocalModel(out AEndpoint: TLocalModelEndpoint): Boolean;

{ 自动拉起是否可能（只做可行性判断，不启动）：
  ollama 在 PATH 上、且 11434 当前无人监听。 }
function CanAutoStartLocalModel: Boolean;

{ 拉起相关的用户说明（stderr 用），告知**我们做了这件事**：
  启动了一个后台服务。不说就等于偷偷改用户机器上的进程状态。 }
function LocalModelStartedNotice(const AEndpoint: TLocalModelEndpoint): string;

{ R84：问本机服务要一个可用模型名。空 = 服务在但没有模型。 }
function QueryLocalModelName(const AEndpoint: TLocalModelEndpoint): string;

implementation

uses
  nextpas.core.net,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.platform.process,
  nextpas.core.platform.thread,
  nextpas.core.text.ascii,
  nextpas.core.text.conv;

const
  { 候选表：端口 → 展示名。只放回环地址，绝不扫别的机器。
    Ollama 默认 11434；magpie 本地网关 3425；llama.cpp server 默认 8080；
    LM Studio 默认 1234；vLLM 常见 8000。 }
  kCandidates: array[0..4] of record
    Port: UInt16;
    Name: string;
  end = (
    (Port: 11434; Name: 'Ollama'),
    (Port: 3425; Name: 'magpie'),
    (Port: 8080; Name: 'llama.cpp'),
    (Port: 1234; Name: 'LM Studio'),
    (Port: 8000; Name: 'vLLM')
  );

function PortOpen(const APort: UInt16): Boolean;
var
  LConn: ITcpStream;
begin
  try
    LConn := TcpConnect('127.0.0.1', APort, kLocalProbeTimeoutMs);
    Result := LConn <> nil;
  except
    { 探测绝不向上抛：本机没有服务是正常状态，不是错误。 }
    Result := False;
  end;
end;

function LocalPortExcluded(APort: UInt16): Boolean;
var
  S, Tok: string;
  I, J: Integer;
begin
  Result := False;
  S := GetEnv('CODE888_LOCAL_EXCLUDE_PORTS');
  if S = '' then
    Exit;
  I := 1;
  while I <= System.Length(S) do
  begin
    J := I;
    while (J <= System.Length(S)) and (S[J] <> ',') do
      Inc(J);
    Tok := Trim(System.Copy(S, I, J - I));
    if Tok = IntToStr(APort) then
      Exit(True);
    I := J + 1;
  end;
end;

function DetectLocalModelExcluding(APort: UInt16;
  out AEndpoint: TLocalModelEndpoint): Boolean;
var
  I: Integer;
begin
  AEndpoint := Default(TLocalModelEndpoint);
  for I := 0 to High(kCandidates) do
  begin
    if (APort <> 0) and (kCandidates[I].Port = APort) then
      Continue;
    if LocalPortExcluded(kCandidates[I].Port) then
      Continue;
    if not PortOpen(kCandidates[I].Port) then
      Continue;
    AEndpoint.Found := True;
    AEndpoint.Name := kCandidates[I].Name;
    AEndpoint.Port := kCandidates[I].Port;
    AEndpoint.BaseURL := 'http://127.0.0.1:' +
      IntToStr(kCandidates[I].Port) + '/v1';
    Exit(True);
  end;
  Result := False;
end;

function DetectLocalModel(out AEndpoint: TLocalModelEndpoint): Boolean;
begin
  Result := DetectLocalModelExcluding(0, AEndpoint);
end;

function LocalModelNotice(const AEndpoint: TLocalModelEndpoint): string;
begin
  if not AEndpoint.Found then
    Exit('');
  Result := 'note: using local model server "' + AEndpoint.Name + '" at ' +
    AEndpoint.BaseURL + ' (no API key needed; nothing leaves this machine)';
end;

{ 在 PATH 上找 ollama。找不到返回 ''——这是「没装」，调用方必须放弃而不是
  尝试安装（本单元永不安装任何东西）。 }
function FindOllamaExecutable: string;
var
  PathVar, Dir, Candidate: string;
  I, Start: Integer;

  function IsExe(const APath: string): Boolean;
  begin
    Result := FileExists(APath);
  end;

begin
  Result := '';
  PathVar := GetEnv('PATH');
  if PathVar = '' then
    Exit('');
  Start := 1;
  for I := 1 to Length(PathVar) + 1 do
  begin
    if (I > Length(PathVar)) or (PathVar[I] = ':') then
    begin
      Dir := Copy(PathVar, Start, I - Start);
      Start := I + 1;
      if Dir = '' then
        Continue;
      Candidate := Dir + '/ollama';
      if IsExe(Candidate) then
        Exit(Candidate);
    end;
  end;
end;

function CanAutoStartLocalModel: Boolean;
begin
  Result := (FindOllamaExecutable <> '') and not PortOpen(kOllamaPort);
end;

{ 单引号包裹路径，内部的 ' 用 '\'' 转义。

  路径来自 PATH 解析而非用户输入，但仍按最保守方式引用——一条拼错引号的
  shell 命令会变成任意命令执行。 }
function ShellQuote(const AText: string): string;
var
  I: Integer;
begin
  Result := '''';
  for I := 1 to Length(AText) do
  begin
    if AText[I] = '''' then
      Result := Result + '''' + '\' + ''''
    else
      Result := Result + AText[I];
  end;
  Result := Result + '''';
end;

function TryStartLocalModel(out AEndpoint: TLocalModelEndpoint): Boolean;
var
  Exe, Cmd: string;
  Argv: array[0..2] of PAnsiChar;
  ShZ, DashZ, CmdZ: AnsiString;
  OutBuf: array[0..511] of AnsiChar;
  OutLen, ExitCode, Rc, Waited: Integer;
begin
  AEndpoint := Default(TLocalModelEndpoint);
  Exe := FindOllamaExecutable;
  if Exe = '' then
    Exit(False);
  if PortOpen(kOllamaPort) then
    Exit(False);

  { 用 shell 后台启动而非自己 fork：
    · `ollama serve` 是常驻进程，自己 spawn 还要处理 detach/僵尸/信号；
    · nohup + & 正是这类服务的标准启动方式，用户也能照着复现；
    · 重定向到 /dev/null，避免本进程退出后管道破裂把它带走。 }
  Cmd := 'nohup ' + ShellQuote(Exe) + ' serve >/dev/null 2>&1 &';
  ShZ := '/bin/sh';
  DashZ := '-c';
  CmdZ := AnsiString(Cmd);
  Argv[0] := PAnsiChar(ShZ);
  Argv[1] := PAnsiChar(DashZ);
  Argv[2] := PAnsiChar(CmdZ);

  FillChar(OutBuf, SizeOf(OutBuf), 0);
  OutLen := 0;
  ExitCode := 0;
  Rc := platform_process_run(PAnsiChar(ShZ), @Argv[0], nil,
    @OutBuf[0], SizeOf(OutBuf) - 1, OutLen, ExitCode);
  if Rc <> 0 then
    Exit(False);

  { 轮询到端口可用。ollama 冷启动要加载清单，给到 8s。 }
  Waited := 0;
  while Waited < kLocalStartTimeoutMs do
  begin
    if PortOpen(kOllamaPort) then
    begin
      AEndpoint.Found := True;
      AEndpoint.Name := 'Ollama';
      AEndpoint.Port := kOllamaPort;
      AEndpoint.BaseURL := 'http://127.0.0.1:' + IntToStr(kOllamaPort) + '/v1';
      Exit(True);
    end;
    platform_thread_sleep_ms(100);
    Inc(Waited, 100);
  end;
  Result := False;
end;

function LocalModelStartedNotice(const AEndpoint: TLocalModelEndpoint): string;
begin
  if not AEndpoint.Found then
    Exit('');
  Result := 'note: started "ollama serve" in the background (it was installed ' +
    'but not running) and using it at ' + AEndpoint.BaseURL;
  Result := Result + #10 +
    '  it keeps running after this command; stop it with: pkill -f "ollama serve"';
end;

{ R84：问本机服务「你有哪些模型」。

  为什么必须有这一步：openai_compat 的缺省模型名是 `gpt-4o-mini`（OpenAI 的
  模型）。把它发给真 ollama 得到 `404 model 'gpt-4o-mini' not found`——**替身
  永远接受任何模型名，所以这个问题只有接真 ollama 才暴露**。

  返回第一个可用模型名；空 = 服务在但没有模型（调用方应给出可执行的下一步：
  `ollama pull <model>`），而不是发一个注定 404 的请求。 }
function QueryOpenAICompatModel(const AText: string): string;
var
  I, J, K, E: Integer;
  Key, First, Pref: string;
begin
  First := '';
  Pref := '';
  I := 1;
  while True do
  begin
    J := PosEx('"id"', AText, I);
    if J = 0 then
      Break;
    K := J + 4;
    while (K <= System.Length(AText)) and
      (AText[K] in [' ', ':', #9]) do
      Inc(K);
    if (K <= System.Length(AText)) and (AText[K] = '"') then
      Inc(K);
    E := PosEx('"', AText, K);
    if E = 0 then
      Break;
    Key := Trim(System.Copy(AText, K, E - K));
    if (Key <> '') and (First = '') then
      First := Key;
    if Pos('raccoon/sn-deepseek', Key) > 0 then
    begin
      Pref := Key;
      Break;
    end;
    I := E + 1;
  end;
  if Pref <> '' then
    Result := Pref
  else
    Result := First;
end;

function QueryLocalModelName(const AEndpoint: TLocalModelEndpoint): string;
var
  Conn: ITcpStream;
  Req, Resp, Body: AnsiString;
  Buf: array[0..4095] of Byte;
  N, I, J, Off: Integer;
  Text, Key: string;
begin
  Result := '';
  if not AEndpoint.Found then
    Exit('');
  try
    Conn := TcpConnect('127.0.0.1', AEndpoint.Port, 2000);
    if Conn = nil then
      Exit('');
    if AEndpoint.Port = 3425 then
      Req := 'GET /v1/models HTTP/1.0'#13#10 + 'Host: 127.0.0.1'#13#10 +
        'Accept: application/json'#13#10#13#10
    else
      Req := 'GET /api/tags HTTP/1.0'#13#10 + 'Host: 127.0.0.1'#13#10 +
        'Accept: application/json'#13#10#13#10;
    Conn.Write(PAnsiChar(Req)^, Length(Req));
    Resp := '';
    repeat
      N := Conn.Read(Buf, SizeOf(Buf));
      if N <= 0 then
        Break;
      SetLength(Body, N);
      for I := 0 to N - 1 do
        Body[I + 1] := AnsiChar(Buf[I]);
      Resp := Resp + Body;
      if Length(Resp) > 262144 then
        Break;
    until False;
  except
    Exit('');
  end;
  Text := string(Resp);
  { magpie 走 OpenAI /v1/models；优先小浣熊 DeepSeek，其次第一个模型。 }
  if AEndpoint.Port = 3425 then
  begin
    Result := QueryOpenAICompatModel(Text);
    Exit;
  end;
  { 只做一件事：在 "name" 后面取第一个值。不解析完整 JSON——本地清单格式
    稳定且我们只需要第一个模型名，引入完整解析器只为一个字段不值得。 }
  { 两种 JSON 写法都要支持：真 ollama 输出 `"name":"x"`（无空格），
    替身/部分实现输出 `"name": "x"`（有空格）。前缀长度不同，偏移必须分开算——
    统一用 I+8 会在带空格的那种上错位一位，截出带引号的名字。 }
  I := Pos('"name":"', Text);
  Off := 8;
  if I = 0 then
  begin
    I := Pos('"name": "', Text);
    Off := 9;
  end;
  if I = 0 then
    Exit('');
  J := PosEx('"', Text, I + Off);
  if J <= I then
    Exit('');
  Key := Copy(Text, I + Off, J - I - Off);
  Result := Trim(Key);
end;

end.
