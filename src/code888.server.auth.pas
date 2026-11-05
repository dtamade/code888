{ code888.server.auth — daemon 鉴权 token 解析（M12 后置刀）

 * 解析顺序（借鉴 codex 文件权限即认证 + opencode service start 32B 密码
 * 0600 文件模式，见 docs/reference-codebases.md §3.9）：
 *   1. env CODE888_SERVER_PASSWORD 非空 → 用之（显式配置优先，不发散落盘）；
 *   2. <home>/server.auth 存在 → 读内容（须为严格 0600，权限过宽拒绝启动）；
 *   3. 都不存在 → SecureRandomBytes 生成 32B 随机 secret（64 hex），
 *      写 <home>/server.auth（0600）后返回。
 * 返回 '' = 未启鉴权（仅限 127.0.0.1 回环默认；非回环由 cli 强制 codex 语义拒绝）。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.auth;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

{ 解析 daemon 鉴权 token（见文件头注释）。失败（随机源不可用 / 权限不符）
  抛 EInvalidOperation / EInvalidArgument。 }
function ResolveServerToken(const AHome: string): string;
{ 32B 安全随机 hex（B124 门测直驱；实现零改动） }
function RandomHexToken: string;

implementation

uses
  nextpas.core.fs,
  nextpas.core.text.conv,
  nextpas.core.crypto.random;

const
  TOKEN_FILE = 'server.auth';      { 相对 AHome 的鉴权文件 }
  TOKEN_BYTES = 32;
  { 0600 = 属主读写；写文件/校验均以此为准（codex/openicode 语义） }
  TOKEN_PERM = PermOwnerRead or PermOwnerWrite;
  TOKEN_STRICT = PermGroupRead or PermGroupWrite or PermGroupExec or
    PermOtherRead or PermOtherWrite or PermOtherExec;

function RandomHexToken: string;
var
  Buf: array[0..TOKEN_BYTES - 1] of Byte;
  I: Integer;
begin
  if not SecureRandomBytes(@Buf[0], Length(Buf)) then
    raise EInvalidOperation.Create(
      'server auth: secure random unavailable (no entropy source)');
  Result := '';
  for I := 0 to High(Buf) do
    Result := Result + IntToHex(Buf[I], 2);
end;

function ResolveServerToken(const AHome: string): string;
var
  P: string;
  Info: TFileInfo;
begin
  { 1. env 显式密码最优先；全空白视为缺失，fail-closed }
  if Trim(GetEnv('CODE888_SERVER_PASSWORD')) <> '' then
    Exit(Trim(GetEnv('CODE888_SERVER_PASSWORD')));
  P := AHome + '/server.auth';
  if Exists(P) then
  begin
    { 2. 既有文件：权限必须是严格 0600（组/他位任何位 = 配置错误，拒绝启动，
      避免弱权限文件即认证的裸奔）}
    Info := Stat(P);
    if (Info.Permission and TOKEN_STRICT) <> 0 then
      raise EInvalidArgument.Create(
        'server auth: ' + P + ' has loose permissions, refusing to start ' +
        '(chmod 0600 or unset CODE888_SERVER_PASSWORD)');
    Result := Trim(ReadFileText(P));
    if Result = '' then
      raise EInvalidArgument.Create(
        'server auth: ' + P + ' is empty (delete it to regenerate)');
    Exit;
  end;
  { 3. 首启：生成随机 secret 落盘 0600。
    R902：父目录可能不存在（全新机器 CODE888_HOME 多级缺）——先 MkdirAll
    再写，否则 open(2) ENOENT 硬失败（实测：daemon 首启 rc=1，用户被迫
    先跑一次 analyze 才能起 daemon）。与 worktree.store meta/save 同惯例。 }
  Result := RandomHexToken;
  if not DirectoryExists(AHome) then
    MkdirAll(AHome, PermDirDefault);
  WriteFileText(P, Result, TOKEN_PERM);
  { WriteFileText 带权限创建；已存在路径经上面分支排除，此处不重复 Chmod }
end;

end.