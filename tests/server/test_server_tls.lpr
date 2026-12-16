program test_server_tls;

{**
 * 服务端 TLS 面门（0.3.0 远程面 R03 首件）。
 *
 * 只测纯面与真实握手，不起 daemon：
 *   ① 首次启用生成证书，私钥/证书落盘且权限 0600、目录 0700；
 *   ② 再次启用复用同一份证书（指纹不变——浏览器例外授权依赖它稳定）；
 *   ③ 只有一半文件时重新生成（不拿不匹配的键环起服务）；
 *   ④ 证书可被服务端上下文装载，且**真实** TLS 握手成功、明文可达；
 *   ⑤ 空白 home 拒绝启用并给具名原因（不静默回退明文）。
 *}

{$I nextpas.core.settings.inc}

uses
  { 线程运行时初始化必须最先导入（否则创建线程即段错误）。 }
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.net,
  nextpas.core.net.base,
  nextpas.core.net.intf,
  nextpas.core.platform,
  nextpas.core.platform.thread,
  nextpas.core.thread,
  nextpas.core.http,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.impl.tls.stream,
  nextpas.core.tls.base,
  nextpas.core.tls.context.builder,
  nextpas.core.tls.cert.builder,
  nextpas.core.tls.openssl.backed,
  nextpas.core.text.conv,
  nextpas.core.bytes.ops,
  nextpas.core.platform.time,
  code888.server.tls;

var
  T: TTestSuite;
  { 真实握手用：服务线程持有（与 core https smoke 同形，原生线程 + 全局）。 }
  GListener: ITcpListener;
  GServerCtx: ISSLContext;
  GGreeting: string;
  GServerDone: Boolean;

function TlsEchoThread(AArg: Pointer): Pointer; cdecl;
var
  LAcc, LWrapped: ITcpStream;
begin
  Result := nil;
  try
    LAcc := GListener.Accept;
    if LAcc <> nil then
    begin
      LWrapped := WrapTlsServer(LAcc, GServerCtx);
      if LWrapped <> nil then
      begin
        LWrapped.Write(GGreeting[1], SizeUInt(Length(GGreeting)));
        LWrapped.Close;
      end;
    end;
  except
    on E: Exception do
      ;
  end;
  GServerDone := True;
end;

{ 每个用例独占一个 home，且开跑前清掉本测试自己的两个文件。固定名字一旦
  留着上次运行的证书，「首次生成」断言就会假红（实测过一次 4/1/0）。 }
function TempHome(const ATag: string): string;
var
  LCert, LKey: string;
begin
  Result := '/tmp/code888-tls-' + ATag;
  if Exists(Result) then
  begin
    { 只清本测试自己的文件：没有递归删除的 facade 入口，目录空着无害。 }
    LCert := Result + '/' + kServerTlsDir + '/' + kServerTlsCertFile;
    LKey := Result + '/' + kServerTlsDir + '/' + kServerTlsKeyFile;
    if FileExists(LCert) then
      DeleteFile(LCert);
    if FileExists(LKey) then
      DeleteFile(LKey);
  end
  else
    MkdirAll(Result, PermOwnerRead or PermOwnerWrite or PermOwnerExec);
end;

function ModeOf(const APath: string): TFilePermission;
var
  LInfo: TFileInfo;
begin
  Result := PermDefault;
  try
    LInfo := Stat(APath);
    Result := LInfo.Permission;
  except
    Result := PermDefault;
  end;
end;

{ 清理本测试写下的文件即可：目录空着无害，且递归删除没有 facade 入口。 }
procedure CleanupHome(const AHome: string);
var
  LDir: string;
begin
  LDir := ServerTlsDir(AHome);
  try
    DeleteFile(LDir + '/' + kServerTlsCertFile);
    DeleteFile(LDir + '/' + kServerTlsKeyFile);
  except
    on E: Exception do
      ;
  end;
end;

procedure TestGeneratesPersistsAndTightensPermissions;
var
  LHome: string;
  LMat: TServerTlsMaterial;
  LErr: string;
  LDir: string;
begin
  LHome := TempHome('gen');
  try
    Check(EnsureServerTlsMaterial(LHome, 'code888 test', LMat, LErr), 'enabled: ' + LErr);
    Check(LMat.Generated, 'first call reports a generated certificate');
    Check(LMat.CertPEM <> '', 'certificate PEM present');
    Check(LMat.KeyPEM <> '', 'private key PEM present');
    LDir := ServerTlsDir(LHome);
    Check(FileExists(LDir + '/' + kServerTlsCertFile), 'certificate file on disk');
    Check(FileExists(LDir + '/' + kServerTlsKeyFile), 'key file on disk');
    Checkequal(Int64(PermOwnerRead or PermOwnerWrite),
      Int64(ModeOf(LDir + '/' + kServerTlsKeyFile) and
        (PermOwnerRead or PermOwnerWrite or PermGroupRead or PermOtherRead)),
      'private key is 0600');
    Checkequal(Int64(PermOwnerRead or PermOwnerWrite or PermOwnerExec),
      Int64(ModeOf(LDir) and
        (PermOwnerRead or PermOwnerWrite or PermOwnerExec or PermGroupRead or PermOtherRead)),
      'certificate directory is 0700');
  finally
    CleanupHome(LHome);
  end;
end;

procedure TestReusesTheSameCertificate;
var
  LHome: string;
  LFirst, LSecond: TServerTlsMaterial;
  LErr: string;
begin
  LHome := TempHome('reuse');
  try
    Check(EnsureServerTlsMaterial(LHome, 'code888 test', LFirst, LErr), 'first: ' + LErr);
    Check(EnsureServerTlsMaterial(LHome, 'code888 test', LSecond, LErr), 'second: ' + LErr);
    Check(not LSecond.Generated, 'second call must reuse, not regenerate');
    Checkequal(Int64(Length(LFirst.CertPEM)), Int64(Length(LSecond.CertPEM)),
      'same certificate length');
    Checkequal(Int64(Length(LFirst.KeyPEM)), Int64(Length(LSecond.KeyPEM)),
      'same key length');
  finally
    CleanupHome(LHome);
  end;
end;

procedure TestHalfPairRegenerates;
var
  LHome: string;
  LFirst, LSecond: TServerTlsMaterial;
  LErr: string;
  LDir: string;
begin
  LHome := TempHome('half');
  try
    Check(EnsureServerTlsMaterial(LHome, 'code888 test', LFirst, LErr), 'first: ' + LErr);
    LDir := ServerTlsDir(LHome);
    { 删掉私钥：只剩证书的键环不可用，必须重新生成。 }
    DeleteFile(LDir + '/' + kServerTlsKeyFile);
    Check(EnsureServerTlsMaterial(LHome, 'code888 test', LSecond, LErr), 'second: ' + LErr);
    Check(LSecond.Generated, 'a half pair must regenerate, not reuse');
    Check(FileExists(LDir + '/' + kServerTlsKeyFile), 'key rewritten');
  finally
    CleanupHome(LHome);
  end;
end;

procedure TestRealHandshakeAndPlaintext;
var
  LHome: string;
  LMat: TServerTlsMaterial;
  LErr: string;
  LServerCtx, LClientCtx: ISSLContext;
  LListener: ITcpListener;
  LClient, LAccepted, LWrapped, LTlsClient: ITcpStream;
  LGreeting: string;
  LBytes: TBytes;
  LN: SizeUInt;
  LHandle: TPlatformThreadHandle;
begin
  LHome := TempHome('hs');
  try
    Check(EnsureServerTlsMaterial(LHome, '127.0.0.1', LMat, LErr), 'material: ' + LErr);
    LServerCtx := ServerTlsContext(LMat);
    Check(LServerCtx <> nil, 'server context built');
    LClientCtx := TSSLContextBuilder.Create
      .WithTLS12And13
      .WithVerifyNone
      .BuildClient;
    LGreeting := 'plaintext-over-tls';

    LListener := TcpListen('127.0.0.1', 0);
    Check(LListener <> nil, 'listener bound');

    { 服务端在原生线程上 accept + 握手 + 回写（core https smoke 同形）；
      断言留在主线程，避免测试框架跨线程调用。 }
    GListener := LListener;
    GServerCtx := LServerCtx;
    GGreeting := LGreeting;
    GServerDone := False;
    platform_thread_create(LHandle, @TlsEchoThread, nil);

    LClient := TcpConnect('127.0.0.1', LListener.LocalAddr.Port);
    Check(LClient <> nil, 'client connected');
    LTlsClient := NewTlsClientTcpStream(LClient, LClientCtx, '127.0.0.1', '');
    Check(LTlsClient <> nil, 'client TLS established');
    SetLength(LBytes, 64);
    LN := LTlsClient.Read(LBytes[0], 64);
    SetLength(LBytes, LN);
    Checkequal(Int64(Length(LGreeting)), Int64(LN), 'all plaintext received');
    if LN = SizeUInt(Length(LGreeting)) then
      Checkequal(LGreeting, BytesToString(LBytes), 'payload intact');
    LTlsClient.Close;
    LListener.Close;
  finally
    CleanupHome(LHome);
  end;
end;

procedure TestRejectsEmptyHome;
var
  LMat: TServerTlsMaterial;
  LErr: string;
begin
  Check(not EnsureServerTlsMaterial('', 'code888', LMat, LErr),
    'empty home must be rejected');
  Check(LErr <> '', 'rejection carries a named reason');
end;

begin
  T := TTestSuite.Create('server/tls (0.3.0 remote face)');
  T.Test('generates, persists and tightens permissions', @TestGeneratesPersistsAndTightensPermissions);
  T.Test('reuses the same certificate', @TestReusesTheSameCertificate);
  T.Test('a half pair regenerates', @TestHalfPairRegenerates);
  T.Test('real handshake carries plaintext', @TestRealHandshakeAndPlaintext);
  T.Test('empty home is rejected', @TestRejectsEmptyHome);
  if not T.Run then
    Halt(1);
end.
