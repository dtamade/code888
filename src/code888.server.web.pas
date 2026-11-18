{ M14 R2 server.web — 最小 web 三页与 PWA 壳（同源自持，无 CDN/外域）。
  薄装配：core http.static.ServeVfs + vfs.os（dev）/ embedded（prod 占位）；
  三页只做呈现，语义走 /rpc + /event。 }
unit code888.server.web;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.router,
  nextpas.core.http.static,
  nextpas.core.vfs,
  nextpas.core.vfs.os;

{ R-B83：把 PWA 路由**注册进既有 router**（不另建一个）。daemon 的同端口
  HTTP 面只认一个 router——`NewServerHttpRouter` 负责 `/rpc` `/ws` `/event`
  `/readyz`，本函数把 `/ui/*` 挂上去，形成「一个端口、一套路由」。
  AUiRoot='' 时跳过 OS VFS 静态臂（内联三页仍在）。 }
procedure RegisterServerWeb(const ARouter: IHttpRouter; const AUiRoot: string);
{ 开发行：同源 wwwroot 目录 VFS，直挂 /ui/*filepath（自建 router 的旧入口，
  保留给单测与独立装配；生产走 RegisterServerWeb）。 }
function NewServerWebRouter(const AUiRoot: string): IHttpRouter;
{ 最小三页 + PWA 壳：全量自持字符串，无外域引用。 }
function WebIndexHtml: string;
function WebChatHtml: string;
function WebApproveHtml: string;
function WebManifest: string;
function WebServiceWorker: string;

implementation

function WebIndexHtml: string;
begin
  Result := '<!doctype html><html lang="zh"><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<link rel="manifest" href="/ui/manifest.webmanifest">' +
    '<title>code888</title></head><body>' +
    '<h1>sessions</h1><div id="list"></div>' +
    '<script src="/ui/app.js"></script></body></html>';
end;

function WebChatHtml: string;
begin
  Result := '<!doctype html><html lang="zh"><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<title>chat</title></head><body>' +
    '<div id="stream"></div>' +
    '<script>var es=new EventSource("/event");' +
    'es.onmessage=function(e){document.getElementById("stream").textContent+=e.data;};</script>' +
    '</body></html>';
end;

function WebApproveHtml: string;
begin
  Result := '<!doctype html><html lang="zh"><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<title>approve</title></head><body>' +
    '<button id="allow">allow</button><button id="deny">deny</button>' +
    '</body></html>';
end;

function WebManifest: string;
begin
  Result := '{"name":"code888","short_name":"code888","start_url":"/ui/",' +
    '"scope":"/ui/","display":"standalone","background_color":"#000000",' +
    '"theme_color":"#000000","icons":[]}';
end;

function WebServiceWorker: string;
begin
  Result := 'self.addEventListener("fetch",function(e){});';
end;

procedure RegisterServerWeb(const ARouter: IHttpRouter; const AUiRoot: string);
var
  LVfs: IVfs;
  LRouter: IHttpRouter;
begin
  if ARouter = nil then
    Exit;
  LRouter := ARouter;
  if AUiRoot <> '' then
  begin
    LVfs := CreateOsVfs(AUiRoot);
    LRouter.Get('/ui/*filepath', ServeVfs(LVfs));
  end;
  { R-B83：PWA 首页要能从 `/ui`、`/ui/`、`/ui/index.html` 三个入口进——
    manifest 的 start_url 是 `/ui/`（安装到主屏就点这个），用户手输常是
    `/ui`，静态服务器习惯还会试 index.html。radix 对「首尾斜杠忽略」的
    归一化在单段 pattern 上并不等价（实测 `/ui/` 注册后 `/ui` 与 `/ui/`
    都 404、而 `/ui/chat` 正常），所以三个 pattern 显式各注册一条。 }
  LRouter.Get('/ui',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    begin
      AW.GetHeaders.SetHeader('content-type', 'text/html; charset=utf-8');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(WebIndexHtml[1], SizeUInt(Length(WebIndexHtml)));
    end);
  LRouter.Get('/ui/',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    begin
      AW.GetHeaders.SetHeader('content-type', 'text/html; charset=utf-8');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(WebIndexHtml[1], SizeUInt(Length(WebIndexHtml)));
    end);
  LRouter.Get('/ui/index.html',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    begin
      AW.GetHeaders.SetHeader('content-type', 'text/html; charset=utf-8');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(WebIndexHtml[1], SizeUInt(Length(WebIndexHtml)));
    end);
  LRouter.Get('/ui/chat',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    begin
      AW.GetHeaders.SetHeader('content-type', 'text/html; charset=utf-8');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(WebChatHtml[1], SizeUInt(Length(WebChatHtml)));
    end);
  LRouter.Get('/ui/approve',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    begin
      AW.GetHeaders.SetHeader('content-type', 'text/html; charset=utf-8');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(WebApproveHtml[1], SizeUInt(Length(WebApproveHtml)));
    end);
  LRouter.Get('/ui/manifest.webmanifest',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      LBody: string;
    begin
      LBody := WebManifest;
      AW.GetHeaders.SetHeader('content-type', 'application/manifest+json');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(LBody[1], SizeUInt(Length(LBody)));
    end);
  LRouter.Get('/ui/sw.js',
    procedure(const AReq: IHttpRequest; const AW: IHttpResponseWriter)
    var
      LBody: string;
    begin
      LBody := WebServiceWorker;
      AW.GetHeaders.SetHeader('content-type', 'application/javascript');
      AW.WriteHeader(HTTP_STATUS_OK);
      AW.Write(LBody[1], SizeUInt(Length(LBody)));
    end);
end;

function NewServerWebRouter(const AUiRoot: string): IHttpRouter;
begin
  Result := NewRouter;
  RegisterServerWeb(Result, AUiRoot);
end;

end.
