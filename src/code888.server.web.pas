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

{ 开发行：同源 wwwroot 目录 VFS，直挂 /ui/*filepath。 }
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

function NewServerWebRouter(const AUiRoot: string): IHttpRouter;
var
  LRouter: IHttpRouter;
  LVfs: IVfs;
begin
  LRouter := NewRouter;
  if AUiRoot <> '' then
  begin
    LVfs := CreateOsVfs(AUiRoot);
    LRouter.Get('/ui/*filepath', ServeVfs(LVfs));
  end;
  LRouter.Get('/ui/',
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
  Result := LRouter;
end;

end.
