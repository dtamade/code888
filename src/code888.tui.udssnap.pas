{ D2 L1 TUI 快照订阅面（codeServer888 §9d:174 §3a / §12 L1）。

  TUI 经 UDS 连 codeServer888 跑通列表 / 快照 / 订阅的客户端面
  （`--local` = daemon 缺席时走本地桥；回退语义与 CLI sessionops 同形，
  见 code888.server.udsrpc 单元头）：
    - ASockPath = '' 或 Reached = False（缺席/拨号失败）→ urLocal，
      调用方回退本地直读，不记错；
    - Reached 且 Ok → urDaemon；
    - Reached 但硬错（远端 error / 坏帧 / 读写超时）→ urHardError，
      调用方必须报错展示，不得回退（否则把远端真相吞成 advantageous
      本地假象；与 UdsRpcCall 语义同源）。

  口径边界（诚实注记，不虚构能力）：
    - daemon `state/get` 单快照形只回摘要（id/messages/events/state/
      bound_worktree_id/sandbox_*，见 server.agent HandleStateGet），
      不含全量消息；全量消息经 UDS 快照直渲需服务端新方法，
      属后刀（server 侧），D2 不碰 server http 行为；
      本面 fetch 到的摘要供跟随/排队/状态面消费，渲染仍走本地桥。
    - `code888/event/subscribe` 短连接调用只做覆盖写跟随集声明；
      长连接事件推送（`code888/event` 帧持续消费 + cursor 续传）属后刀。
    - 编解码一律经 server.rpc / server.client 单源，不自研第二 codec；
      本单元只读使用 server 面，不改 server 行为。

  对照：CLI CliSessionList/CliSessionState（同语义 RPC 优先本地兜底）；
  借其判定形状，拒把「连上」当成功（只认终态分类）。
}
unit code888.tui.udssnap;

{$mode objfpc}{$H+}

interface

type
  { UDS 快照路由：本地兜底 / 走 daemon / 硬错（禁回退）。 }
  TUdsSnapRoute = (urLocal, urDaemon, urHardError);

{ 纯路由判定（零 IO，可单测）：ASockPath = '' 即 urLocal，不看后两参。 }
function TuiUdsSnapRouteOf(const ASockPath: string; AReached,
  AOk: Boolean): TUdsSnapRoute;

{ 订阅请求串纯构造（id 调用方给；params 经 JSON 构造非拼串；
  与 server.client 同形：EncodeJsonRpcMessage(MakeJsonRpcRequest(...))）。 }
function TuiUdsSubscribeReq(const AId, ASessionId: string): string;

{ 薄取数（UDS 短连接；语义见单元头）：ResultJson 为 daemon result 原文
  （列表形即 sessions 数组外壳，见 server.superset DaemonList*；
  快照形即摘要对象，见 HandleStateGet）；urLocal 时 AErr = ''。 }
function TuiUdsFetchList(const ASockPath, AToken: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiUdsFetchSnapshot(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
function TuiUdsSubscribe(const ASockPath, AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.json.builder,
  code888.server.rpc,
  code888.server.client,
  code888.server.udsrpc;

function TuiUdsSnapRouteOf(const ASockPath: string; AReached,
  AOk: Boolean): TUdsSnapRoute;
begin
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  if not AReached then
    Exit(urLocal);
  if AOk then
    Exit(urDaemon);
  Result := urHardError;
end;

function TuiUdsSubscribeReq(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionIds');
  B.BeginArray;
  B.Str(ASessionId);
  B.EndArray;
  B.EndObject;
  Result := EncodeJsonRpcMessage(MakeJsonRpcRequest(AId,
    'code888/event/subscribe', B.ToString));
end;

function SnapRouteOfRes(const ASockPath: string;
  const ARes: TUdsRpcResult): TUdsSnapRoute;
begin
  Result := TuiUdsSnapRouteOf(ASockPath, ARes.Reached, ARes.Ok);
end;

function TuiUdsFetchList(const ASockPath, AToken: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsStateList(ASockPath, AToken);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        AErr := 'uds: daemon: ' + Res.ErrorMessage +
          ' (code ' + IntToStr(Res.ErrorCode) + ')';
      end;
  end;
end;

function TuiUdsFetchSnapshot(const ASockPath, AToken, ASessionId: string;
  out AResultJson, AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AResultJson := '';
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := code888.server.udsrpc.UdsStateSnapshot(ASockPath, AToken, ASessionId);
  Result := SnapRouteOfRes(ASockPath, Res);
  case Result of
    urDaemon: AResultJson := Res.ResultJson;
    urHardError:
      begin
        AErr := 'uds: daemon: ' + Res.ErrorMessage +
          ' (code ' + IntToStr(Res.ErrorCode) + ')';
      end;
  end;
end;

function TuiUdsSubscribe(const ASockPath, AToken, ASessionId: string;
  out AErr: string): TUdsSnapRoute;
var
  Res: TUdsRpcResult;
begin
  AErr := '';
  if Trim(ASockPath) = '' then
    Exit(urLocal);
  Res := UdsRpcCall(ASockPath, AToken,
    TuiUdsSubscribeReq('tui-uds-1', ASessionId));
  Result := SnapRouteOfRes(ASockPath, Res);
  if Result = urHardError then
    AErr := 'uds: daemon: ' + Res.ErrorMessage +
      ' (code ' + IntToStr(Res.ErrorCode) + ')';
end;

end.
