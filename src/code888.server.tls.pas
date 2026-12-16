unit code888.server.tls;

{**
 * 服务端 TLS：自签证书的持久化与 TLS 流包装。
 *
 * 0.3.0 远程面（R03/R04）的第一个必要件：daemon 要在 LAN/tailnet 上被手机
 * 或另一台机器的浏览器直连，明文 HTTP 不可接受（PWA 的 service worker 也
 * 只在安全上下文里注册）。本单元提供两件事：
 *
 *   1. **稳定的自签证书**：首次使用生成，之后复用。稳定性是硬要求——浏览器
 *      按证书指纹记忆例外授权，每次重生成会让用户反复确认。
 *   2. **TLS 流包装**：把已 accept 的连接包成 TLS 会话，交给现有 HTTP 服务。
 *      上层不需要改任何帧处理逻辑。
 *
 * 信任模型（如实声明，不夸大）：
 *   · 自签证书**不被公共 CA 信任**，首次访问必须由用户手工确认例外。
 *   · 私钥与证书均以 0600 原子落盘，目录 0700。
 *   · 本单元不做客户端证书校验，身份仍由既有配对/token 面负责。
 *
 * 零 FPC RTL：文件与权限走 nextpas.core.fs facade，证书与上下文走
 * nextpas.core.tls facade，TLS 流包装走 nextpas.core.http.transports facade。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.net.intf,
  nextpas.core.tls.base;

const
  {** 证书文件名（与私钥同目录）。 }
  kServerTlsCertFile = 'server.crt';
  kServerTlsKeyFile = 'server.key';
  {** 证书目录（相对 home）。 }
  kServerTlsDir = 'tls';
  {** 证书有效期（天）。自签证书换新会让浏览器再确认一次，故取一年。 }
  kServerTlsValidDays = 365;

type
  {** 证书装载结果。`Generated` 为真表示本次新建，便于日志与诊断。 }
  TServerTlsMaterial = record
    CertPEM: string;
    KeyPEM: string;
    Generated: Boolean;
  end;

{** 证书目录绝对路径：<home>/tls。 }
function ServerTlsDir(const AHome: string): string;

{** 读取既有证书；缺失时生成并以 0600 落盘。
    ACommonName 写进证书 CN（供用户在浏览器例外页识别本机服务）。 }
function EnsureServerTlsMaterial(const AHome, ACommonName: string;
  out AMaterial: TServerTlsMaterial; out AError: string): Boolean;

{** 由证书材料构建服务端 TLS 上下文（TLS1.2/1.3，不校验客户端证书）。 }
function ServerTlsContext(const AMaterial: TServerTlsMaterial): ISSLContext;

{** 把已 accept 的连接包成 TLS。失败返回 nil（调用方拒服务）。 }
function WrapTlsServer(const AConn: ITcpStream;
  const AContext: ISSLContext): ITcpStream;

implementation

uses
  nextpas.core.base.utils,
  nextpas.core.fs,
  nextpas.core.text.conv,
  nextpas.core.bytes.ops,
  nextpas.core.exception,
  nextpas.core.tls.tls,
  nextpas.core.tls.context.builder,
  nextpas.core.tls.cert.builder,
  nextpas.core.tls.openssl.backed,
  nextpas.core.http.transports;

const
  kModeDir = PermOwnerRead or PermOwnerWrite or PermOwnerExec;
  kModeFile = PermOwnerRead or PermOwnerWrite;

function ServerTlsDir(const AHome: string): string;
begin
  Result := AHome + '/' + kServerTlsDir;
end;

function _ReadText(const APath: string): string;
begin
  Result := '';
  if not FileExists(APath) then
    Exit;
  try
    Result := ReadFileText(APath);
  except
    Result := '';
  end;
end;

function EnsureServerTlsMaterial(const AHome, ACommonName: string;
  out AMaterial: TServerTlsMaterial; out AError: string): Boolean;
var
  LDir, LCert, LKey, LCN, LCertPEM, LKeyPEM: string;
  LKeyPair: IKeyPairWithCertificate;
begin
  Result := False;
  AError := '';
  AMaterial.CertPEM := '';
  AMaterial.KeyPEM := '';
  AMaterial.Generated := False;
  if AHome = '' then
  begin
    AError := 'server tls: empty home directory';
    Exit;
  end;
  LDir := ServerTlsDir(AHome);
  LCert := LDir + '/' + kServerTlsCertFile;
  LKey := LDir + '/' + kServerTlsKeyFile;
  AMaterial.CertPEM := _ReadText(LCert);
  AMaterial.KeyPEM := _ReadText(LKey);
  { 只有一半也按缺失处理：用不匹配的证书/私钥起服务，握手必然失败。 }
  if (AMaterial.CertPEM <> '') and (AMaterial.KeyPEM <> '') then
    Exit(True);

  LCN := ACommonName;
  if LCN = '' then
    LCN := 'code888 remote';
  try
    LKeyPair := TCertificateBuilder.Create
      .WithCommonName(LCN)
      .WithOrganization('code888')
      .ValidFor(kServerTlsValidDays)
      .SelfSigned;
    if LKeyPair = nil then
    begin
      AError := 'server tls: self-signed certificate generation failed';
      Exit;
    end;
    LKeyPair.SaveToPEM(LCertPEM, LKeyPEM);
    if not Exists(LDir) then
      MkdirAll(LDir, kModeDir);
    Chmod(LDir, kModeDir);
    WriteAtomic(LCert, StringToBytes(LCertPEM), kModeFile);
    WriteAtomic(LKey, StringToBytes(LKeyPEM), kModeFile);
  except
    on E: Exception do
    begin
      AError := 'server tls: cannot persist certificate under ' + LDir + ': ' + E.Message;
      AMaterial.CertPEM := '';
      AMaterial.KeyPEM := '';
      Exit;
    end;
  end;
  AMaterial.CertPEM := LCertPEM;
  AMaterial.KeyPEM := LKeyPEM;
  AMaterial.Generated := True;
  Result := True;
end;

function ServerTlsContext(const AMaterial: TServerTlsMaterial): ISSLContext;
begin
  if (AMaterial.CertPEM = '') or (AMaterial.KeyPEM = '') then
    Exit(nil);
  Result := TSSLContextBuilder.Create
    .WithTLS12And13
    .WithCertificatePEM(AMaterial.CertPEM)
    .WithPrivateKeyPEM(AMaterial.KeyPEM)
    .WithVerifyNone
    .BuildServer;
end;

function WrapTlsServer(const AConn: ITcpStream;
  const AContext: ISSLContext): ITcpStream;
begin
  if (AConn = nil) or (AContext = nil) then
    Exit(nil);
  Result := NewTlsServerStream(AConn, AContext);
end;

end.
