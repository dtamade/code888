{**
 * server/agent.documents — K5b 文档注册表 facet（TAgentServer 文档面搬运）。
 * 本单元只做 FOpenDocs 数组的锁内 CRUD + 快照读；锁由宿主经回调供给，
 * 本单元不 owns 锁、不碰 FEntries/turn/hook。零行为改动搬运。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

unit code888.server.agent.documents;

interface

uses
  nextpas.core.base,
  nextpas.core.sync;

type
  { M12 S7: LSP 文档注册表（server 级；VSCode 窗口 = 进程 = D24 语义） }
  TAgentOpenDocument = record
    Uri: string;
    Text: string;
  end;
  TAgentOpenDocumentArray = array of TAgentOpenDocument;

  { 锁供给端口：宿主（TAgentServer）实现，facet 只经此加锁 }
  IAgentDocLock = interface
    ['{FC307940-D72E-4E5E-82E8-D7454CE3B6A0}']
    procedure Acquire;
    procedure Release;
  end;

  TAgentDocStore = class
  private
    FDocs: TAgentOpenDocumentArray;
    FLock: IAgentDocLock;
    function FindUnlocked(const AUri: string): Integer;
  public
    constructor Create(ALock: IAgentDocLock);
    procedure RegisterDocument(const AUri, AText: string);
    procedure UpdateDocument(const AUri, AText: string);
    procedure RemoveDocument(const AUri: string);
    function FindDoc(const AUri: string): Integer;
    function GetOpenDocText(const AUri: string; out AText: string): Boolean;
    function DocumentCount: Integer;
    function Snapshot: TAgentOpenDocumentArray;
  end;

implementation

constructor TAgentDocStore.Create(ALock: IAgentDocLock);
begin
  inherited Create;
  FLock := ALock;
  SetLength(FDocs, 0);
end;

function TAgentDocStore.FindUnlocked(const AUri: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FDocs) do
    if FDocs[I].Uri = AUri then
      Exit(I);
  Result := -1;
end;

procedure TAgentDocStore.RegisterDocument(const AUri, AText: string);
var
  N: Integer;
begin
  FLock.Acquire;
  try
    N := FindUnlocked(AUri);
    if N < 0 then
    begin
      N := Length(FDocs);
      SetLength(FDocs, N + 1);
      FDocs[N].Uri := AUri;
    end;
    FDocs[N].Text := AText;
  finally
    FLock.Release;
  end;
end;

procedure TAgentDocStore.UpdateDocument(const AUri, AText: string);
begin
  RegisterDocument(AUri, AText);
end;

procedure TAgentDocStore.RemoveDocument(const AUri: string);
var
  I, N: Integer;
begin
  FLock.Acquire;
  try
    N := FindUnlocked(AUri);
    if N < 0 then
      Exit;
    for I := N to High(FDocs) - 1 do
      FDocs[I] := FDocs[I + 1];
    SetLength(FDocs, Length(FDocs) - 1);
  finally
    FLock.Release;
  end;
end;

function TAgentDocStore.FindDoc(const AUri: string): Integer;
begin
  FLock.Acquire;
  try
    Result := FindUnlocked(AUri);
  finally
    FLock.Release;
  end;
end;

function TAgentDocStore.GetOpenDocText(const AUri: string; out AText: string): Boolean;
var
  N: Integer;
begin
  FLock.Acquire;
  try
    N := FindUnlocked(AUri);
    Result := N >= 0;
    if Result then
      AText := FDocs[N].Text;
  finally
    FLock.Release;
  end;
end;

function TAgentDocStore.DocumentCount: Integer;
begin
  { 与原实现同语义：Length 直读（原 DocumentCount 无锁，原子读数组长度） }
  Result := Length(FDocs);
end;

function TAgentDocStore.Snapshot: TAgentOpenDocumentArray;
var
  I: Integer;
begin
  FLock.Acquire;
  try
    SetLength(Result, Length(FDocs));
    for I := 0 to High(FDocs) do
      Result[I] := FDocs[I];
  finally
    FLock.Release;
  end;
end;

end.
