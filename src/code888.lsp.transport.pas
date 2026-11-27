unit code888.lsp.transport;

{**
 * lsp.transport — LSP stdio 传输层（T6.1 L1，layer 3，零线程/零 UI）。
 *
 * 只做机制，不做协议状态：
 *   · spawn 子进程（stdin/stdout/stderr 三管道、可建进程组）；
 *   · 写预成帧字符串（帧构造仍由 code888.tools.lsp.codec 单源提供）；
 *   · 带超时的读帧（core `PipeWaitReadable`；半帧留在缓冲，下次续读）；
 *   · stderr 64KiB 环形缓冲（启动/崩溃归因，不丢最后日志）；
 *   · 子进程退出探测/定时等待/KillTree。
 *
 * 线程、请求表、超时、取消、重启、队列均在 `code888.lsp.client`（L2）；
 * 本单元不 `uses` 任何 tui/editor 单元，可被 worker 线程独占调用。
 *
 * 复用裁决见 CONTRACT §86：帧编码/解析单源 = code888.tools.lsp.codec；
 * 本单元只补「预成帧写入 + 超时读取」的 IO 面，不复制 framing。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.base.utils,   { M2：core Supports（RTL Supports 禁用） }
  nextpas.core.exception,
  nextpas.core.io.intf,
  nextpas.core.io.pipe,   { M2：IPipeWriter.Close 打断阻塞写 }
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.process.pipe,
  nextpas.core.time,
  code888.tools.lsp.codec;

const
  { 单帧缓冲帽（与 tools.lsp 既有 16MiB 读侧帽同值；超帽 fail-soft 关连接）。 }
  kLspTransportFrameCapBytes = 16 * 1024 * 1024;
  { stderr 环：只保留尾部 64KiB（启动失败/崩溃诊断足够，内存有界）。 }
  kLspTransportStderrCapBytes = 64 * 1024;

type
  { 一次读帧的结果。lroTimeout 保留半帧在内部缓冲，下次调用续读。 }
  TLspReadOutcome = (lroFrame, lroTimeout, lroEof, lroError);

  { stderr 环形缓冲（纯记录；Append 为纯函数，便于门测）。 }
  TLspStderrRing = record
    Data: string;
    Dropped: Int64;
  end;

{ 追加一块 stderr；超过 ACapBytes 时只保留尾部并累计丢弃字节。 }
function LspStderrRingAppend(var ARing: TLspStderrRing;
  const AChunk: string; ACapBytes: Integer): Boolean;
function LspStderrRingText(const ARing: TLspStderrRing): string;

type
  { 传输窄口基类：client 只依赖此抽象；门测用脚本化假实现覆盖队列/
    超时/取消/重启而不起真实进程（CONTRACT §86 G）。实例所有权归
    client：client 在 Stop 后释放。 }
  TLspTransportBase = class
  public
    function Start(out AErr: string): Boolean; virtual; abstract;
    procedure Stop; virtual; abstract;
    function IsRunning: Boolean; virtual; abstract;
    function TryWait(out AExitCode: Integer): Boolean; virtual; abstract;
    function SendFrame(const AFrame: string; out AErr: string): Boolean;
      virtual; abstract;
    function ReadFrame(ATimeoutMs: Int32; out ABody: string;
      out AErr: string): TLspReadOutcome; virtual; abstract;
    procedure PollStderr; virtual; abstract;
    function StderrText: string; virtual; abstract;
    function StderrDroppedBytes: Int64; virtual; abstract;
  end;

  { 传输工厂：client 在启动/崩溃重启时都需要**新实例**（旧管道不可复用）；
    门测用假工厂返回脚本化 transport，不起进程。 }
  ILspTransportFactory = interface
    ['{B7D2F4A1-3C8E-4A69-8D52-1F0C9E7B6A43}']
    function CreateTransport(out AErr: string): TLspTransportBase;
  end;

  { stdio 传输工厂（真实实现；假工厂在门测里实现同一接口）。 }
  TLspStdioTransportFactory = class(TInterfacedObject, ILspTransportFactory)
  private
    FExe: string;
    FArgs: TStringArray;
    FWorkDir: string;
  public
    constructor Create(const AExe: string; const AArgs: array of string;
      const AWorkDir: string = '');
    function CreateTransport(out AErr: string): TLspTransportBase;
  end;

  { stdio 传输。非线程安全：同一实例只允许一个 worker 线程调用。 }
  TLspStdioTransport = class(TLspTransportBase)
  private
    FExe: string;
    FArgs: TStringArray;
    FWorkDir: string;
    FChild: IChild;
    FStdin: IWriter;
    FStdout: IReader;
    FStderr: IReader;
    FBuffer: string;
    FRing: TLspStderrRing;
    FFrameCap: Integer;
    FStarted: Boolean;
    FNewProcessGroup: Boolean;
    function FrameCap: Integer;
  public
    constructor Create(const AExe: string; const AArgs: array of string;
      const AWorkDir: string = '');
    destructor Destroy; override;

    { 启动子进程；失败返回 False 且 AErr 带原因（不抛异常给 UI）。 }
    function Start(out AErr: string): Boolean; override;
    { KillTree + 有界 reap；可重复调用。stderr 环保留供事后读取。 }
    procedure Stop; override;
    function IsRunning: Boolean; override;
    function Pid: Integer;

    { 写入**已成帧**字符串（LspBuildRequest/LspBuildNotify/LspFrameEncode）。 }
    function SendFrame(const AFrame: string; out AErr: string): Boolean;
      override;

    { 等待并读一帧 body（不含 Content-Length 头）。
      ATimeoutMs<=0 按 0 处理（非阻塞 poll 一次）。
      超时不丢半帧；EOF/超帽返回对应结果。 }
    function ReadFrame(ATimeoutMs: Int32; out ABody: string;
      out AErr: string): TLspReadOutcome; override;

    { 排空 stderr 到 64KiB 环（非阻塞；worker 每拍可调）。 }
    procedure PollStderr; override;
    function StderrText: string; override;
    function StderrDroppedBytes: Int64; override;

    { 非阻塞退出探测；已退出返回 True 并给退出码。 }
    function TryWait(out AExitCode: Integer): Boolean; override;
    { 定时等待退出（10ms 粒度）；超时返回 False。 }
    function WaitExit(ATimeoutMs: Int32; out AExitCode: Integer): Boolean;

    property FrameCapBytes: Integer read FFrameCap write FFrameCap;
    property Started: Boolean read FStarted;
    property NewProcessGroup: Boolean read FNewProcessGroup
      write FNewProcessGroup;
  end;

implementation

constructor TLspStdioTransportFactory.Create(const AExe: string;
  const AArgs: array of string; const AWorkDir: string);
var
  LI: Integer;
  LCloser: IWriteCloser;
begin
  inherited Create;
  FExe := AExe;
  SetLength(FArgs, System.Length(AArgs));
  for LI := 0 to High(AArgs) do
    FArgs[LI] := AArgs[LI];
  FWorkDir := AWorkDir;
end;

function TLspStdioTransportFactory.CreateTransport(
  out AErr: string): TLspTransportBase;
begin
  AErr := '';
  Result := TLspStdioTransport.Create(FExe, FArgs, FWorkDir);
end;

function LspStderrRingAppend(var ARing: TLspStderrRing;
  const AChunk: string; ACapBytes: Integer): Boolean;
var
  LCombined: string;
  LOver: Integer;
begin
  Result := False;
  if ACapBytes <= 0 then
    Exit;
  if AChunk = '' then
    Exit(True);
  if System.Length(ARing.Data) + System.Length(AChunk) <= ACapBytes then
    ARing.Data := ARing.Data + AChunk
  else
  begin
    LCombined := ARing.Data + AChunk;
    LOver := System.Length(LCombined) - ACapBytes;
    { 裁剪点落在 UTF-8 续字节（10xxxxxx）时前移到下一个 lead byte：
      诊断日志不为半个码位开天窗（代价 ≤3 字节）。 }
    while (LOver < System.Length(LCombined)) and
      ((Ord(LCombined[LOver + 1]) and $C0) = $80) do
      Inc(LOver);
    ARing.Dropped := ARing.Dropped + LOver;
    if LOver >= System.Length(LCombined) then
      ARing.Data := ''
    else
      ARing.Data := System.Copy(LCombined, LOver + 1,
        System.Length(LCombined) - LOver);
  end;
  Result := True;
end;

function LspStderrRingText(const ARing: TLspStderrRing): string;
begin
  Result := ARing.Data;
end;

constructor TLspStdioTransport.Create(const AExe: string;
  const AArgs: array of string; const AWorkDir: string);
var
  LI: Integer;
begin
  inherited Create;
  FExe := AExe;
  System.SetLength(FArgs, System.Length(AArgs));
  for LI := 0 to System.High(AArgs) do
    FArgs[LI] := AArgs[LI];
  FWorkDir := AWorkDir;
  FFrameCap := kLspTransportFrameCapBytes;
  FNewProcessGroup := True;
  FStarted := False;
  FBuffer := '';
  FRing.Data := '';
  FRing.Dropped := 0;
end;

destructor TLspStdioTransport.Destroy;
begin
  Stop;
  inherited Destroy;
end;

function TLspStdioTransport.FrameCap: Integer;
begin
  if FFrameCap <= 0 then
    Result := kLspTransportFrameCapBytes
  else
    Result := FFrameCap;
end;

function TLspStdioTransport.Start(out AErr: string): Boolean;
var
  LCmd: ICommand;
begin
  Result := False;
  AErr := '';
  if FStarted then
    Exit(True);
  if FExe = '' then
  begin
    AErr := 'lsp transport: empty executable';
    Exit;
  end;
  FBuffer := '';
  FRing.Data := '';
  FRing.Dropped := 0;
  try
    LCmd := Command(FExe);
    if System.Length(FArgs) > 0 then
      LCmd.Args(FArgs);
    if FWorkDir <> '' then
      LCmd.Dir(FWorkDir);
    LCmd.Stdin(stPiped);
    LCmd.Stdout(stPiped);
    LCmd.Stderr(stPiped);
    if FNewProcessGroup then
      LCmd.NewProcessGroup(True);
    FChild := LCmd.Spawn;
    FStdin := FChild.TakeStdin;
    FStdout := FChild.TakeStdout;
    FStderr := FChild.TakeStderr;
    if (FStdin = nil) or (FStdout = nil) or (FStderr = nil) then
    begin
      AErr := 'lsp transport: pipe setup failed';
      Stop;
      Exit;
    end;
  except
    on E: Exception do
    begin
      AErr := 'lsp transport: spawn failed: ' + E.Message;
      Stop;
      Exit;
    end;
  end;
  FStarted := True;
  Result := True;
end;

procedure TLspStdioTransport.Stop;
var
  LI: Integer;
  LOut: TProcessOutput;
  LReaped: Boolean;
  LCloser: IWriteCloser;
begin
  if FChild <> nil then
  begin
    { 先关 stdin：多数服务器收到 EOF 自行退出；再进程组击杀兜底。
      M2（2026-11-26 全仓审查）：**必须真正 Close 管道**，不能只置空引用。
      根因：worker 可能正阻塞在 `FStdin.Write`（服务端停止读 stdin、管道
      64KiB 写满时 write 永不返回）；仅 `FStdin := nil` 只减引用计数、不关
      fd，因此那条写永远不返回 ⇒ Stop 停不下 worker ⇒ JoinWorker 在 5s
      超时后回落**无界 WaitFor** ⇒ UI 线程永久挂死。
      关闭写端使阻塞中的 write 收到 EPIPE/EIO 立即返回。 }
    if FStdin <> nil then
    begin
      { 用 core 的 Supports + IWriteCloser（与 nextpas.core.process.child 的
        CloseWriterBestEffort 同一模式；**不能用 RTL Supports**）。 }
      LCloser := nil;
      try
        if nextpas.core.base.utils.Supports(FStdin, IWriteCloser, LCloser) then
          LCloser.Close;
      except
      end;
    end;
    FStdin := nil;
    try
      if FNewProcessGroup then
        FChild.KillTree
      else
        FChild.Kill;
    except
    end;
    { 有界收尸（200ms，10ms × 20）。IChild.Wait 无超时，KillTree 后仍
      不退时直接 Wait 可能卡住 worker/关闭路径；到点显式 Detach，绝不
      让析构走 core 的 5s 兜底。 }
    LReaped := False;
    for LI := 0 to 19 do
    begin
      try
        if FChild.TryWait(LOut) then
        begin
          LReaped := True;
          Break;
        end;
      except
        Break;
      end;
      MsSleep(10);
    end;
    if not LReaped then
    begin
      try
        LReaped := FChild.TryWait(LOut);
      except
      end;
    end;
    if not LReaped then
    begin
      try
        FChild.Detach;
      except
      end;
    end;
  end;
  FChild := nil;
  FStdin := nil;
  FStdout := nil;
  FStderr := nil;
  FStarted := False;
  FBuffer := '';
end;

function TLspStdioTransport.IsRunning: Boolean;
var
  LCode: Integer;
begin
  Result := (FChild <> nil) and (not TryWait(LCode));
end;

function TLspStdioTransport.Pid: Integer;
begin
  if FChild = nil then
    Result := 0
  else
    Result := FChild.Pid;
end;

function TLspStdioTransport.SendFrame(const AFrame: string;
  out AErr: string): Boolean;
var
  LDone, LTotal: Integer;
  LN: SizeUInt;
begin
  Result := False;
  AErr := '';
  if (not FStarted) or (FStdin = nil) then
  begin
    AErr := 'lsp transport: not started';
    Exit;
  end;
  LTotal := System.Length(AFrame);
  LDone := 0;
  try
    while LDone < LTotal do
    begin
      LN := FStdin.Write(AFrame[LDone + 1], SizeUInt(LTotal - LDone));
      if LN = 0 then
      begin
        AErr := 'lsp transport: stdin write failed';
        Exit;
      end;
      Inc(LDone, Integer(LN));
    end;
  except
    on E: Exception do
    begin
      AErr := 'lsp transport: stdin write failed: ' + E.Message;
      Exit;
    end;
  end;
  Result := True;
end;

function TLspStdioTransport.ReadFrame(ATimeoutMs: Int32; out ABody: string;
  out AErr: string): TLspReadOutcome;
var
  LStart: Int64;
  LElapsed, LRemaining: Int32;
  LPolled: Boolean;
  LChunk: array[0..8191] of AnsiChar;
  LN: SizeUInt;
  LPart: string;
begin
  ABody := '';
  AErr := '';
  if (not FStarted) or (FStdout = nil) then
  begin
    AErr := 'lsp transport: not started';
    Exit(lroError);
  end;
  if ATimeoutMs < 0 then
    ATimeoutMs := 0;
  LStart := Int64(GetTickCount64());
  LPolled := False;
  repeat
    case LspFrameDecodeEx(FBuffer, ABody) of
      lfdFrame:
        begin
          { 帽必须在**解码后**再验一次：最后一读可能恰好凑齐整帧，
            只查缓冲长度会漏掉超帽 body。 }
          if System.Length(ABody) > FrameCap then
          begin
            ABody := '';
            FBuffer := '';
            AErr := 'lsp transport: frame too large';
            Exit(lroError);
          end;
          Exit(lroFrame);
        end;
      lfdBadHeader:
        begin
          { 畸形/重复/超长 Content-Length：立即报错，交给 client 重启；
            绝不留在缓冲里反复解析（服务器保持连接时会永久卡住）。 }
          ABody := '';
          FBuffer := '';
          AErr := 'lsp transport: bad frame header';
          Exit(lroError);
        end;
      lfdNeedMore:
        ;
    else
      ;
    end;
    if System.Length(FBuffer) > FrameCap then
    begin
      FBuffer := '';
      AErr := 'lsp transport: frame too large';
      Exit(lroError);
    end;
    LElapsed := Int32(Int64(GetTickCount64()) - LStart);
    { 预算 0 = 非阻塞轮询：先给一次 poll 机会再判超时（否则管道里
      已有数据也会被误报超时）。 }
    if (LElapsed >= ATimeoutMs) and LPolled then
      Exit(lroTimeout);
    LRemaining := ATimeoutMs - LElapsed;
    if LRemaining < 0 then
      LRemaining := 0;
    if not PipeWaitReadable(FStdout, LRemaining) then
      Exit(lroTimeout);
    LPolled := True;
    try
      LN := FStdout.Read(LChunk[0], SizeOf(LChunk));
    except
      on E: Exception do
      begin
        AErr := 'lsp transport: stdout read failed: ' + E.Message;
        Exit(lroError);
      end;
    end;
    if LN = 0 then
    begin
      AErr := 'lsp transport: server closed stdout';
      Exit(lroEof);
    end;
    System.SetLength(LPart, LN);
    Move(LChunk[0], LPart[1], LN);
    FBuffer := FBuffer + LPart;
  until False;
end;

procedure TLspStdioTransport.PollStderr;
var
  LChunk: array[0..8191] of AnsiChar;
  LN: SizeUInt;
  LPart: string;
begin
  if (not FStarted) or (FStderr = nil) then
    Exit;
  repeat
    if not PipeWaitReadable(FStderr, 0) then
      Break;
    try
      LN := FStderr.Read(LChunk[0], SizeOf(LChunk));
    except
      Break;
    end;
    if LN = 0 then
      Break;
    System.SetLength(LPart, LN);
    Move(LChunk[0], LPart[1], LN);
    LspStderrRingAppend(FRing, LPart, kLspTransportStderrCapBytes);
  until False;
end;

function TLspStdioTransport.StderrText: string;
begin
  Result := FRing.Data;
end;

function TLspStdioTransport.StderrDroppedBytes: Int64;
begin
  Result := FRing.Dropped;
end;

function TLspStdioTransport.TryWait(out AExitCode: Integer): Boolean;
var
  LOut: TProcessOutput;
begin
  AExitCode := 0;
  if FChild = nil then
    Exit(True);
  try
    Result := FChild.TryWait(LOut);
  except
    Result := True;
  end;
  if Result then
    AExitCode := LOut.ExitCode;
end;

function TLspStdioTransport.WaitExit(ATimeoutMs: Int32;
  out AExitCode: Integer): Boolean;
var
  LStart: Int64;
begin
  if TryWait(AExitCode) then
    Exit(True);
  if ATimeoutMs <= 0 then
    Exit(False);
  LStart := Int64(GetTickCount64());
  repeat
    MsSleep(10);
    if TryWait(AExitCode) then
      Exit(True);
  until Int64(GetTickCount64()) - LStart >= ATimeoutMs;
  Result := False;
end;

end.
