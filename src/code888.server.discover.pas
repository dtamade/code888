{ L1 codeServer888 §3b：UDS 发现落盘纯面（codeServer888.server.discover）。
  拼接/判定/清理决策全部纯函数；IO（stat/connect/ping/spawn）由调用方
  经 core facade 完成，本单元零 IO 零 core.net 依赖。
  对照 grok-build pager-bin connect_or_spawn（先连后起，不自举两次）。 }
unit code888.server.discover;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.text.conv;

{ 缺省落盘名（codeServer888 §3b；与 session §6.1 Code888Home 同根）： }
const
  kDiscoverSockName = 'codeServer888.sock';
  kDiscoverPidName = 'codeServer888.pid';

{ 缺省 UDS 路径 = PathJoin2(AHome, kDiscoverSockName)；显式 --uds 覆盖；
  空 home 返空（调用方 fail-closed）。 }
function DiscoverDefaultSockPath(const AHome: string): string;

{ 缺省 pid 路径 = PathJoin2(AHome, kDiscoverPidName)；空 home 返空。 }
function DiscoverDefaultPidPath(const AHome: string): string;

{ 目录 0700 判定：权限位含组/他读/写/执行任一即 False（沿 cli.serverops
  既有 0700 门；组/他位用 core.fs.base 权限位判定由调用方传入布尔）。 }
function DiscoverDirIsPrivate(AGroupAny, AOtherAny: Boolean): Boolean;

{ 僵尸清理决策：探活失败（APingOk=False）→ True=删 pid + unlink socket 重建；
  探活成功一律 False（不断他人进程）。 }
function DiscoverStaleCleanupWanted(APingOk: Boolean): Boolean;

{ 就绪门形状：ping 三次内一次通 + HTTP /readyz 通即连；供调用方组装，
  本函数只判布尔组合。 }
function DiscoverReadyToConnect(APingOk, AReadyzOk: Boolean): Boolean;

implementation

function DiscoverDefaultSockPath(const AHome: string): string;
begin
  if Trim(AHome) = '' then
    Exit('');
  Result := PathJoin2(AHome, kDiscoverSockName);
end;

function DiscoverDefaultPidPath(const AHome: string): string;
begin
  if Trim(AHome) = '' then
    Exit('');
  Result := PathJoin2(AHome, kDiscoverPidName);
end;

function DiscoverDirIsPrivate(AGroupAny, AOtherAny: Boolean): Boolean;
begin
  Result := (not AGroupAny) and (not AOtherAny);
end;

function DiscoverStaleCleanupWanted(APingOk: Boolean): Boolean;
begin
  Result := not APingOk;
end;

function DiscoverReadyToConnect(APingOk, AReadyzOk: Boolean): Boolean;
begin
  Result := APingOk and AReadyzOk;
end;

end.
