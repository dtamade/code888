unit code888.tui.complete;

{**
 * M13 S33 — 主输入框智能补全（docs/plans/tui-autocomplete.md）。
 * 纯函数层（无 IO 可单测）：caret 词 token 切分 + 命令/路径/会话三源
 * 候选合并排序 + Token 覆盖补全写出。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.fs.base,
  nextpas.core.text.conv,
  nextpas.core.thread.intf,
  code888.session.core,
  code888.tui.filepane,
  code888.tui.slash,
  code888.version;

const
  { t06 节流：子串兜底腿防抖窗（Plan §10：仅前缀零命中且防抖≥50ms后执行） }
  TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS = 50;

type
  { 候选来源类别 }
  { T5 F1 @文件词新增 csFile（插 csPath 之后，既有序稳定） }
  TCompletionSource = (csCommand, csPath, csFile, csSession, csPrompt);

  { 当前输入词的补全类型 }
  { T5 F1 @文件词新增 ckFile（插 ckPath 之后，既有枚举序稳定） }
  TCompletionKind = (ckNone, ckCommand, ckPath, ckFile, ckSession);

  { 单条候选（Text = 补全写入文本；Detail = 右侧元信息） }
  TCompletionEntry = record
    Source: TCompletionSource;
    Text: string;
    Detail: string;
  end;
  TCompletionEntryArray = array of TCompletionEntry;

  { 目录条目（bridge 注入，只读；core.fs 同型） }
  TDirEntry = nextpas.core.fs.base.TDirEntry;
  TDirEntryArray = nextpas.core.fs.base.TDirEntryArray;

  { 最近会话（bridge 注入，只读） }
  TSessionEntry = record
    Id: string;
    Title: string;
    MsgCount: Integer;
    UpdatedAt: string;
  end;
  TSessionEntryArray = array of TSessionEntry;
  { S33 补全交互装配（值语义；session 私有交互态，不入 reducer）。
    Open/Sel = 面板开关与选中；Entries = 当前候选；Dirs/DirBase/
    DirPending/DirSent = 目录基缓存机；Sessions = 最近会话源；
    FileNames = @文件词候选（bridge 经 core.fs.glob 注入，会话根相对路径串；
    complete 单元不做 IO，只做纯匹配）；
    FilePending/FileSent = @文件后台 glob 两态机（G21，与 ckPath 同族：
    Pending=后台在飞，Sent=请求已发；SetFiles 后 Sent=True 常置为已加载标，
    空列表亦不再重发，详见附录草稿 completion-ruling）。
    FileGeneration = 文件 glob 世代（FM-D；bridge 回包带 AGeneration，
    FileGlobGenerationFence 栅栏丢弃旧包；本刀只加字段，不改注入链）。 }
  TSessionCompletionBox = record
    Open: Boolean;
    Sel: Integer;
    Entries: TCompletionEntryArray;
    Dirs: TDirEntryArray;
    DirBase: string;
    DirPending: Boolean;
    DirSent: Boolean;
    Sessions: TSessionEntryArray;
    FileNames: array of string;
    FilePending: Boolean;
    FileSent: Boolean;
    FileGeneration: Int64;
  end;

{ 补全装配初值（关；选中 0；其余空）。 }
procedure TuiCompletionBoxInit(var ABox: TSessionCompletionBox);
{ 面板静默关闭（关 + 选中回 0；cpoClose/taEnter/写回后共用）。 }
procedure SessionCompleteClose(var ABox: TSessionCompletionBox);
{ 选中一移（开且界内才动；ADelta<0 上 else 下；cpoPrev/cpoNext 共用）。 }
procedure SessionCompleteSelMove(var ABox: TSessionCompletionBox;
  ADelta: Integer);
{ S33 候选重建单源（ComputeCompletion 整体下沉；var 装配整体落账；
  const 文本零拷贝；空文/slash 态/空 token 早退，语义与旧实现逐分支一致）。 }
procedure TuiCompletionBoxRebuild(var ABox: TSessionCompletionBox;
  const AText: string; ASlashMode: Boolean);

{ G21 @文件后台 glob 两态机 + channel/poll（注入侧后台经 core.thread 池投递，
  TUI 侧只 poll；忌全量锁 UI：NeedsFetch O(1) 查旗，Poll 为 TryReceive 形
  非阻塞取，锁只在后台投递侧，UI 线程不持桥锁做 filter）。
  NeedsFetch = Pending 且未 Sent（O(1)，无 IO 无锁）；
  MarkSent = 置 Sent（调用方发效后记，与 DirSent 同契约）；
  SetFiles = 后台交付（存表 + 清 Pending + 置 Sent 为已加载，空表亦不再重发）；
  FilePoll = 非阻塞取（未 Pending 或 AHasFiles=False 即 False 立返；
  True 即 SetFiles 后 True；AFiles 为后台已备表，调用方经 core.fs.glob 注入）。 }
function TuiCompletionBoxFileNeedsFetch(
  const ABox: TSessionCompletionBox): Boolean;
procedure TuiCompletionBoxFileMarkSent(var ABox: TSessionCompletionBox);
procedure TuiCompletionBoxSetFiles(var ABox: TSessionCompletionBox;
  const AFiles: array of string);
function TuiCompletionFilePoll(var ABox: TSessionCompletionBox;
  const AFiles: array of string; AHasFiles: Boolean): Boolean;

{ G21 后台泵缝（provider K70 同形：缝只说往哪投，不说用哪个池；
  低层 complete 不持池类型，调用方适配自家池；分层与 codex/opencode 一致）。
  生产适配见 CompletePumpFromPool（经 core.thread IThreadPool）。 }
type
  ICompletePumpSubmit = interface
    ['{C21A0B11-0B21-4E21-9A21-0021C0DE0021}']
    procedure Submit(AData: Pointer; AProc: TThreadProc);
  end;

{ 生产泵适配（IThreadPool → 缝；SubmitDirect 零闭包直投，AData 由调用方保活）。 }
function CompletePumpFromPool(const APool: IThreadPool): ICompletePumpSubmit;

{ token 切分：从 caret 左侧取连续非空白词（字节偏移）；
  kind 判定：词首 '@' = 文件（ALen>=2；单 '@' 零噪音 ckNone，行首与否无关）；
  行首首词以 '/' 开头 = 命令；词含 '/' 或以 . ~ 开头 = 路径；
  其余 = 会话（是否弹由调用方按命中数阈值决定）。 }
procedure TuiCompletionToken(const AText: string; ACaret: Integer;
  out AKind: TCompletionKind; out AStart, ALen: Integer);

{ t06 节流门（纯函数）：前缀有命中即 False；前缀零命中且自上次击键已静默
  ≥ TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS 才允许子串腿。单调 ms 由调用方注入
  （可单测）；ANowMs < ALastKeyMs（时钟回拨）一律视为未就绪。 }
function TuiCompletionSubstringReady(APrefixHits: Integer; ALastKeyMs,
  ANowMs: QWord): Boolean;

{ t06 节流路径：前缀腿恒执行（filter 一次规范化并缓存复用于子串腿，逐候选
  零分配大小写折叠）；子串腿仅 Ready 时执行。同步 TuiCompletionBuild 为防抖
  已决语义（前缀零命中即跑子串腿，供非交互/bench 确定性复现）。 }
function TuiCompletionBuildPathThrottled(const AFilter: string;
  const ADirs: TDirEntryArray; ALastKeyMs, ANowMs: QWord): TCompletionEntryArray;

{ 文件词候选：@文件词两腿（前缀恒前、零命中兜底子串，与路径腿同契约）；
  AFiles 为相对路径串（调用方经 core.fs.glob 注入，complete 单元不做 IO）；
  候选 Source=csFile，Detail='file'；写出即完整相对路径，不补尾部 '/'。 }
procedure TuiCompletionBuildFile(const AFilter: string;
  const AFiles: array of string; var AOut: TCompletionEntryArray;
  var ACount: Integer);

{ 构建候选：按 kind 取源 → filter → 匹配 + 排序。
  排序：命令（表序代分组序）→ 路径（前缀恒前，子串仅前缀零命中兜底）→
  文件（与路径腿同契约，前缀恒前 + 子串兜底）→
  会话（输入序 = 最近更新序）；同级前缀优先。 }
{ T5 F1：FPC open array 不支持默认形参 = nil，故用重载保持旧调用零改动；
  旧五参签名保留调新六参。 }
function TuiCompletionBuild(AKind: TCompletionKind; const AFilter: string;
  const ACommands: TuiCommandMetaArray; const ADirs: TDirEntryArray;
  const ASessions: TSessionEntryArray): TCompletionEntryArray; overload;
function TuiCompletionBuild(AKind: TCompletionKind; const AFilter: string;
  const ACommands: TuiCommandMetaArray; const ADirs: TDirEntryArray;
  const ASessions: TSessionEntryArray;
  const AFiles: array of string): TCompletionEntryArray; overload;
{ 路径 token 切分纯函数（目录基 = token 内最后一个 '/' 之前含分隔符；
  const 文本零拷贝；无 '/' 边缘语义与调用方旧内联循环逐字节一致）。 }
procedure TuiCompletionSplitPath(const AText: string; AStart, ALen: Integer;
  out AFilter, ABase: string);
{ 会话元映射纯构造（picker 同源镜像 → 补全会话源；const 零拷贝；
  调用方整体赋回后重算候选）。 }
function TuiCompletionSessionEntries(
  const ASessions: TSessionMetaArray): TSessionEntryArray;
{ 补全行文本纯函数（Text + 双空格 + Detail；const 零拷贝；截断口径仍由
  调用方 ClipToWidth 单点执行，与旧内联逐字节一致）。 }
function TuiCompletionRowText(const AEntry: TCompletionEntry): string;
{ 面板框高纯函数（3 + N，上限 kMaxRows；与旧内联逐字节一致）。 }
function TuiCompletionBoxHeight(AEntryN, AMaxRows: Integer): Integer;

{ 补全写出：替换文本 [AStart, AStart+ALen) 为候选文本；返回新文本与 caret；
  FM-O：csFile 保留尾区间后缀（`#起止` 归一化回写）。 }
procedure TuiCompletionApply(const AText: string; AStart, ALen: Integer;
  const AEntry: TCompletionEntry; out ANewText: string; out ANewCaret: Integer);

implementation

uses
  code888.promptlib;

procedure TuiCompletionSplitPath(const AText: string; AStart, ALen: Integer;
  out AFilter, ABase: string);
var
  LSlash, LI: Integer;
begin
  LSlash := 0;
  for LI := AStart + ALen - 1 downto AStart do
    if AText[LI] = '/' then
    begin
      LSlash := LI;
      Break;
    end;
  AFilter := System.Copy(AText, LSlash + 1, ALen - (LSlash - AStart + 1));
  ABase := System.Copy(AText, AStart, LSlash - AStart + 1);
end;

function TuiCompletionSessionEntries(
  const ASessions: TSessionMetaArray): TSessionEntryArray;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(ASessions));
  for LI := 0 to System.Length(ASessions) - 1 do
  begin
    Result[LI].Id := ASessions[LI].Id;
    Result[LI].Title := ASessions[LI].Title;
    Result[LI].MsgCount := ASessions[LI].MessageCount;
    Result[LI].UpdatedAt := ASessions[LI].UpdatedAt;
  end;
end;

function TuiCompletionRowText(const AEntry: TCompletionEntry): string;
begin
  Result := AEntry.Text;
  if AEntry.Detail <> '' then
    Result := Result + '  ' + AEntry.Detail;
end;

function TuiCompletionBoxHeight(AEntryN, AMaxRows: Integer): Integer;
begin
  Result := 3 + AEntryN;
  if Result > AMaxRows then
    Result := AMaxRows;
end;

procedure TuiCompletionBoxInit(var ABox: TSessionCompletionBox);
begin
  ABox.Open := False;
  ABox.Sel := 0;
  ABox.Entries := nil;
  ABox.Dirs := nil;
  ABox.DirBase := '';
  ABox.DirPending := False;
  ABox.DirSent := False;
  ABox.Sessions := nil;
  ABox.FileNames := nil;
  ABox.FilePending := False;
  ABox.FileSent := False;
  { FM-D 文件 glob 世代初值（两态机 + 栅栏语义见记录注释；旧调用零改动，
    TuiCompletionBoxInit 整体赋初值唯一写点）。 }
  ABox.FileGeneration := 0;
end;

procedure SessionCompleteClose(var ABox: TSessionCompletionBox);
begin
  ABox.Open := False;
  ABox.Sel := 0;
end;

procedure SessionCompleteSelMove(var ABox: TSessionCompletionBox;
  ADelta: Integer);
begin
  if not ABox.Open then
    Exit;
  if (ADelta < 0) and (ABox.Sel > 0) then
    Dec(ABox.Sel)
  else if (ADelta > 0) and
    (ABox.Sel < System.Length(ABox.Entries) - 1) then
    Inc(ABox.Sel);
end;

{ G21 文件后台 channel/poll 纯面（无 IO 无锁；后台投递侧持锁，UI 侧只读旗） }

function TuiCompletionBoxFileNeedsFetch(
  const ABox: TSessionCompletionBox): Boolean;
begin
  Result := ABox.FilePending and (not ABox.FileSent);
end;

procedure TuiCompletionBoxFileMarkSent(var ABox: TSessionCompletionBox);
begin
  if ABox.FilePending then
    ABox.FileSent := True;
end;

procedure TuiCompletionBoxSetFiles(var ABox: TSessionCompletionBox;
  const AFiles: array of string);
var
  LI: Integer;
begin
  System.SetLength(ABox.FileNames, System.Length(AFiles));
  for LI := 0 to System.Length(AFiles) - 1 do
    ABox.FileNames[LI] := AFiles[LI];
  ABox.FilePending := False;
  ABox.FileSent := True;
end;

function TuiCompletionFilePoll(var ABox: TSessionCompletionBox;
  const AFiles: array of string; AHasFiles: Boolean): Boolean;
begin
  Result := False;
  if not ABox.FilePending then
    Exit;
  if not AHasFiles then
    Exit;
  TuiCompletionBoxSetFiles(ABox, AFiles);
  Result := True;
end;

type
  TCompletePoolPump = class(TInterfacedObject, ICompletePumpSubmit)
  private
    FPool: IThreadPool;
  public
    constructor Create(const APool: IThreadPool);
    procedure Submit(AData: Pointer; AProc: TThreadProc);
  end;

constructor TCompletePoolPump.Create(const APool: IThreadPool);
begin
  inherited Create;
  FPool := APool;
end;

procedure TCompletePoolPump.Submit(AData: Pointer; AProc: TThreadProc);
begin
  FPool.SubmitDirect(AData, AProc);
end;

function CompletePumpFromPool(const APool: IThreadPool): ICompletePumpSubmit;
begin
  Result := TCompletePoolPump.Create(APool);
end;

procedure TuiCompletionBoxRebuild(var ABox: TSessionCompletionBox;
  const AText: string; ASlashMode: Boolean);
var
  LFilter, LBase: string;
  LKind: TCompletionKind;
  LS, LL: Integer;
begin
  ABox.Open := False;
  ABox.Sel := 0;
  if (AText = '') or ASlashMode then
    Exit;
  TuiCompletionToken(AText, System.Length(AText), LKind, LS, LL);
  if LL = 0 then
    Exit;
  case LKind of
    ckNone: ; { 空 token → 保持旧候选（下方 Open 照旧） }
    ckCommand:
      begin
        LFilter := System.Copy(AText, LS + 1, LL - 1);
        ABox.Entries := TuiCompletionBuild(ckCommand, LFilter,
          TuiSlashCommands, Default(TDirEntryArray), ABox.Sessions);
      end;
    ckPath:
      begin
        TuiCompletionSplitPath(AText, LS, LL, LFilter, LBase);
        { 基变化 → 重记 + 清空候选；等注入期间保持 pending（sent 不重置，
          避免每键重发 efNeedDirList） }
        if LBase <> ABox.DirBase then
        begin
          ABox.DirBase := LBase;
          ABox.DirPending := True;
          ABox.DirSent := False;
          ABox.Entries := Default(TCompletionEntryArray);
        end
        else if ABox.DirPending then
          ABox.Entries := Default(TCompletionEntryArray)
        else
          ABox.Entries := TuiCompletionBuild(ckPath, LFilter,
            Default(TuiCommandMetaArray), ABox.Dirs, ABox.Sessions);
      end;
    ckFile:
      begin
        { G21 后台 glob 两态机（与 ckPath 同族，基为全局单发）：
          Pending 即非阻塞空候选；未加载（空表且未 Sent）即置 Pending 待取；
          已加载（含空表）即同步内存 filter（50ms 防抖保持，BuildFile 内两腿）。
          T5 F1 filter 口径不变：token 去首 '@'；文件列表由 bridge
          经 core.fs.glob 注入（会话根相对路径），存 ABox.FileNames。
          FM-D 两态机 + 栅栏语义：后台回包带 AGeneration，
          落账前经 FileGlobGenerationFence(AGen, ABox.FileGeneration)
          旧包丢弃（AGen < ACurGen），TUI 侧保持同步内存 filter +
          50ms 防抖不变。 }
        if ABox.FilePending then
          ABox.Entries := Default(TCompletionEntryArray)
        else if (System.Length(ABox.FileNames) = 0) and (not ABox.FileSent) then
        begin
          ABox.FilePending := True;
          ABox.FileSent := False;
          ABox.Entries := Default(TCompletionEntryArray);
        end
        else
        begin
          LFilter := System.Copy(AText, LS + 1, LL - 1);
          ABox.Entries := TuiCompletionBuild(ckFile, LFilter,
            Default(TuiCommandMetaArray), Default(TDirEntryArray),
            ABox.Sessions, ABox.FileNames);
        end;
      end;
    ckSession:
      begin
        { 会话：阈值 ≥3 字符避免打字噪音；提示词（S34）：1 字意图词即可，
          命中才有候选（空态零噪音） }
        if LL < 3 then
          ABox.Entries := TuiCompletionBuild(ckSession,
            System.Copy(AText, LS, LL), Default(TuiCommandMetaArray),
            Default(TDirEntryArray), Default(TSessionEntryArray))
        else
          ABox.Entries := TuiCompletionBuild(ckSession,
            System.Copy(AText, LS, LL), Default(TuiCommandMetaArray),
            Default(TDirEntryArray), ABox.Sessions);
      end;
  end;
  ABox.Open := System.Length(ABox.Entries) > 0;
end;

{ 把字节位置收缩到不跨 UTF-8 序列边界 }
function TuiBounded(const AText: string; APos: Integer): Integer;
begin
  Result := APos;
  if Result < 0 then
    Result := 0;
  if Result > System.Length(AText) then
    Result := System.Length(AText);
  while (Result > 0) and (Ord(AText[Result]) and $C0 = $80) do
    Dec(Result);
  while (Result < System.Length(AText)) and
    (Ord(AText[Result + 1]) and $C0 = $80) do
    Inc(Result);
end;

function TuiIsSpace(const C: AnsiChar): Boolean;
begin
  Result := (C = ' ') or (C = #9) or (C = #10) or (C = #13);
end;

{ 词是否行首首个非空词之前只有空白 }
function TuiIsFirstWord(const AText: string; AStart: Integer): Boolean;
var
  LI: Integer;
begin
  Result := True;
  for LI := 1 to AStart - 1 do
    if not TuiIsSpace(AText[LI]) then
      Exit(False);
end;

{ token 是否含路径特征（词内 '/'、./ ../ ~/ 前缀、或非行首 '/'） }
function TuiLooksLikePath(const AText: string; AStart, ALen: Integer;
  AIsFirst: Boolean): Boolean;
var
  LWord: string;
begin
  LWord := System.Copy(AText, AStart, ALen);
  Result := (System.Length(LWord) > 1) and
    ((LWord[1] = '.') or (LWord[1] = '~') or
     (not AIsFirst and (LWord[1] = '/')) or
     (Pos('/', LWord) > 1));
end;

procedure TuiCompletionToken(const AText: string; ACaret: Integer;
  out AKind: TCompletionKind; out AStart, ALen: Integer);
var
  LEnd, LI: Integer;
  LIsFirst: Boolean;
begin
  AKind := ckNone;
  AStart := 0;
  ALen := 0;
  LEnd := TuiBounded(AText, ACaret);
  if LEnd = 0 then
    Exit;
  LI := LEnd;
  while (LI > 0) and not TuiIsSpace(AText[LI]) do
    Dec(LI);
  AStart := LI + 1;
  ALen := LEnd - AStart + 1;
  if ALen = 0 then
    Exit;
  { T5 F1 @文件词：词首 '@'（行首与否无关）；ALen=1 单 '@' 零噪音 ckNone }
  if AText[AStart] = '@' then
  begin
    if ALen >= 2 then
      AKind := ckFile
    else
      AKind := ckNone;
    Exit;
  end;
  LIsFirst := TuiIsFirstWord(AText, AStart);
  if (AText[AStart] = '/') and LIsFirst then
    AKind := ckCommand
  else if ALen = 1 then
    AKind := ckNone          { 单字符 '/' 或 '.'：无补全意义 }
  else if TuiLooksLikePath(AText, AStart, ALen, LIsFirst) then
    AKind := ckPath
  else
    AKind := ckSession;
end;

function TuiSlashFilter(const AText: string; AStart, ALen: Integer): string;
begin
  Result := System.Copy(AText, AStart + 1, ALen - 1);
end;

{ 路径：token 最后一个 '/' 之后 = filter；之前 = 目录基（未用，单层） }
function TuiPathFilter(const AText: string; AStart, ALen: Integer): string;
var
  LLast: Integer;
begin
  LLast := 0;
  for LLast := ALen downto 2 do
    if AText[AStart + LLast - 1] = '/' then
    begin
      Result := System.Copy(AText, AStart + LLast, ALen - LLast);
      Exit;
    end;
  Result := System.Copy(AText, AStart, ALen);
end;

function TuiIsPrefix(const AFilter, AName: string): Boolean;
var
  LI: Integer;
begin
  Result := False;
  if AFilter = '' then
    Exit(True);
  if System.Length(AFilter) > System.Length(AName) then
    Exit;
  for LI := 1 to System.Length(AFilter) do
    if UpCase(AFilter[LI]) <> UpCase(AName[LI]) then
      Exit;
  Result := True;
end;

procedure TuiCompletionBuildCommand(AKind: TCompletionKind;
  const AFilter: string; const ACommands: TuiCommandMetaArray;
  var AOut: TCompletionEntryArray; var ACount: Integer);
var
  LI: Integer;
  LHits: array[0..15] of Integer;
begin
  for LI := 0 to System.Length(ACommands) - 1 do
  begin
    { 输出有界：面板至多取 PICKER_COMPLETE_MAX，64 槽写满即停（防堆越界；
      命令表序即分组序，截断保序） }
    if ACount >= System.Length(AOut) then
      Break;
    if TuiSlashMatch(AFilter, ACommands[LI].Name, LHits) then
    begin
      AOut[ACount].Source := csCommand;
      AOut[ACount].Text := ACommands[LI].Name;
      AOut[ACount].Detail := ACommands[LI].Icon + ' ' + ACommands[LI].Desc;
      Inc(ACount);
    end;
  end;
end;

{ t06：规范化后前缀判定（NFilterLower 为已 LowerCase 的 filter 缓存；逐候选
  字节级折叠比较，零分配；空 filter 全命中，与旧 TuiIsPrefix 同义） }
function TuiPrefixNorm(const NFilterLower, AName: string): Boolean;
var
  LI: Integer;
begin
  Result := False;
  if System.Length(NFilterLower) > System.Length(AName) then
    Exit;
  if NFilterLower = '' then
    Exit(True);
  for LI := 1 to System.Length(NFilterLower) do
    if UpCase(NFilterLower[LI]) <> UpCase(AName[LI]) then
      Exit;
  Result := True;
end;

{ t06：规范化后子串判定（同上零分配；空 filter 全命中，与旧 Pos 语义同义；
  仅当前缀零命中且防抖已过时执行，见 Ready/Throttled） }
function TuiSubstringNorm(const NFilterLower, AName: string): Boolean;
var
  LI, LJ: Integer;
  LMatch: Boolean;
begin
  Result := False;
  if NFilterLower = '' then
    Exit(True);
  if System.Length(NFilterLower) > System.Length(AName) then
    Exit;
  for LI := 1 to System.Length(AName) - System.Length(NFilterLower) + 1 do
  begin
    LMatch := True;
    for LJ := 1 to System.Length(NFilterLower) do
      if UpCase(NFilterLower[LJ]) <> UpCase(AName[LI + LJ - 1]) then
      begin
        LMatch := False;
        Break;
      end;
    if LMatch then
      Exit(True);
  end;
end;

{ 单条路径候选写出（目录补尾部 '/'；写满即停由调用方保证） }
procedure TuiPathEmit(const AName: string; AIsDir: Boolean;
  var AOut: TCompletionEntryArray; var ACount: Integer);
begin
  AOut[ACount].Source := csPath;
  AOut[ACount].Text := AName;
  if AIsDir then
  begin
    AOut[ACount].Text := AOut[ACount].Text + '/';
    AOut[ACount].Detail := 'dir/';
  end
  else
    AOut[ACount].Detail := '';
  Inc(ACount);
end;

{ 前缀腿（恒执行；NFilterLower 为单次规范化缓存） }
procedure TuiCompletionPathPrefix(const NFilterLower: string;
  const ADirs: TDirEntryArray; var AOut: TCompletionEntryArray;
  var ACount: Integer; out APrefixHits: Integer);
var
  LI: Integer;
begin
  APrefixHits := 0;
  for LI := 0 to System.Length(ADirs) - 1 do
  begin
    { 前缀腿先行：写满即停，保前缀优先 }
    if ACount >= System.Length(AOut) then
      Break;
    { FM-J：空名损坏行不进候选（走文件窗失败行展示）。 }
    if ADirs[LI].Name = '' then
      Continue;
    if TuiPrefixNorm(NFilterLower, ADirs[LI].Name) then
    begin
      TuiPathEmit(ADirs[LI].Name, ADirs[LI].IsDir, AOut, ACount);
      Inc(APrefixHits);
    end;
  end;
end;

{ 子串兜底腿（仅前缀零命中且防抖已过时由调用方执行；复用同一规范化缓存，
  前缀已收录项跳过，零重复） }
procedure TuiCompletionPathSubstring(const NFilterLower: string;
  const ADirs: TDirEntryArray; var AOut: TCompletionEntryArray;
  var ACount: Integer);
var
  LI: Integer;
begin
  for LI := 0 to System.Length(ADirs) - 1 do
  begin
    { 子串腿兜底：前缀腿已占满时整腿跳过 }
    if ACount >= System.Length(AOut) then
      Break;
    if ADirs[LI].Name = '' then
      Continue;
    if TuiPrefixNorm(NFilterLower, ADirs[LI].Name) then
      Continue;
    if TuiSubstringNorm(NFilterLower, ADirs[LI].Name) then
      TuiPathEmit(ADirs[LI].Name, ADirs[LI].IsDir, AOut, ACount);
  end;
end;

procedure TuiCompletionBuildPath(const AFilter: string;
  const ADirs: TDirEntryArray; var AOut: TCompletionEntryArray;
  var ACount: Integer);
var
  NFilter: string;
  LPrefixHits: Integer;
begin
  { t06：filter 一次规范化并缓存复用两腿（旧逐候选两次 LowerCase，见 P3）；
    折叠经 core.text.conv（ASCII-only、locale 无关）——filter 与候选路径可含
    非 ASCII 字节，均原样保留，匹配逐字节确定（探针 probes/t7_system_fold_probe.lpr）。 }
  NFilter := LowerCase(AFilter);
  TuiCompletionPathPrefix(NFilter, ADirs, AOut, ACount, LPrefixHits);
  { 同步语义 = 防抖已决：前缀零命中即跑子串兜底（交互击键流由 Throttled 仲裁） }
  if LPrefixHits > 0 then
    Exit;
  TuiCompletionPathSubstring(NFilter, ADirs, AOut, ACount);
end;

{ T5 F1 @文件词两腿：前缀恒前、零命中兜底子串，与路径腿同契约；
  FM-O：filter 尾区间后缀（`#起止`，见 TuiFileRangeTail）剥除后匹配，
  候选仍写完整相对路径（区间由写出侧保留）。 }
procedure TuiCompletionBuildFile(const AFilter: string;
  const AFiles: array of string; var AOut: TCompletionEntryArray;
  var ACount: Integer);
var
  NFilter: string;
  LI: Integer;
  LPrefixHits: Integer;
begin
  NFilter := LowerCase(TuiFileFilterBase(AFilter));
  LPrefixHits := 0;
  for LI := 0 to System.Length(AFiles) - 1 do
  begin
    if ACount >= System.Length(AOut) then
      Break;
    { FM-J：空名损坏行不进候选（走文件窗失败行展示，不在此成空行）。 }
    if AFiles[LI] = '' then
      Continue;
    if TuiPrefixNorm(NFilter, AFiles[LI]) then
    begin
      AOut[ACount].Source := csFile;
      AOut[ACount].Text := AFiles[LI];
      AOut[ACount].Detail := 'file';
      Inc(ACount);
      Inc(LPrefixHits);
    end;
  end;
  if LPrefixHits > 0 then
    Exit;
  for LI := 0 to System.Length(AFiles) - 1 do
  begin
    if ACount >= System.Length(AOut) then
      Break;
    if AFiles[LI] = '' then
      Continue;
    if TuiPrefixNorm(NFilter, AFiles[LI]) then
      Continue;
    if TuiSubstringNorm(NFilter, AFiles[LI]) then
    begin
      AOut[ACount].Source := csFile;
      AOut[ACount].Text := AFiles[LI];
      AOut[ACount].Detail := 'file';
      Inc(ACount);
    end;
  end;
end;

function TuiCompletionSubstringReady(APrefixHits: Integer; ALastKeyMs,
  ANowMs: QWord): Boolean;
begin
  Result := False;
  if APrefixHits <> 0 then
    Exit;
  { 单调时钟回拨/同 tick：视为未静默，不跑重腿 }
  if ANowMs < ALastKeyMs then
    Exit;
  if ANowMs - ALastKeyMs < TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS then
    Exit;
  Result := True;
end;

function TuiCompletionBuildPathThrottled(const AFilter: string;
  const ADirs: TDirEntryArray; ALastKeyMs, ANowMs: QWord): TCompletionEntryArray;
var
  LCount, LPrefixHits: Integer;
  NFilter: string;
begin
  LCount := 0;
  Result := nil;
  { 输出槽 64：与 TuiCompletionBuild 同契约（截断保序：前缀腿在前） }
  SetLength(Result, 64);
  NFilter := LowerCase(AFilter);
  TuiCompletionPathPrefix(NFilter, ADirs, Result, LCount, LPrefixHits);
  if TuiCompletionSubstringReady(LPrefixHits, ALastKeyMs, ANowMs) then
    TuiCompletionPathSubstring(NFilter, ADirs, Result, LCount);
  SetLength(Result, LCount);
end;

procedure TuiCompletionBuildSession(const AFilter: string;
  const ASessions: TSessionEntryArray; var AOut: TCompletionEntryArray;
  var ACount: Integer);
var
  LI: Integer;
begin
  for LI := 0 to System.Length(ASessions) - 1 do
  begin
    { 会话数无界：写满即停（输入序=最近更新序，截断保新） }
    if ACount >= System.Length(AOut) then
      Break;
    { Id 或标题任一前缀命中（标题前加空格避免与 Id 粘连） }
    if TuiIsPrefix(AFilter, ASessions[LI].Id) or
      ((ASessions[LI].Title <> '') and
       TuiIsPrefix(AFilter, ASessions[LI].Title)) then
    begin
      AOut[ACount].Source := csSession;
      AOut[ACount].Text := ASessions[LI].Id + ' ';
      AOut[ACount].Detail := 'msgs=' + IntToStr(ASessions[LI].MsgCount) +
        ' ' + ASessions[LI].UpdatedAt;
      Inc(ACount);
    end;
  end;
end;

{ S34: 内置提示词候选（第四源；当前语言词库关键词匹配）；
  注意：不写入已有 build 签名（提示词为全局内置库，无需注入） }
procedure TuiCompletionBuildPrompt(const AFilter: string;
  var AOut: TCompletionEntryArray; var ACount: Integer);
const
  kMaxPrompts = CODE888_TUI_COMPLETE_MAX_PROMPTS;
var
  LPrompt: TPromptCandidateArray;
  LI: Integer;
begin
  LPrompt := TuiPromptCandidates(AFilter, TuiPromptLangOf(AFilter),
    kMaxPrompts);
  for LI := 0 to High(LPrompt) do
  begin
    { 提示词已按 kMaxPrompts 截断；此检为纵深（与上三腿同契约） }
    if ACount >= System.Length(AOut) then
      Break;
    { promptlib 中性候选 → 补全面板条目（Source 归属在此标定） }
    AOut[ACount].Source := csPrompt;
    AOut[ACount].Text := LPrompt[LI].Text;
    AOut[ACount].Detail := LPrompt[LI].Detail;
    Inc(ACount);
  end;
end;

function TuiCompletionBuild(AKind: TCompletionKind; const AFilter: string;
  const ACommands: TuiCommandMetaArray; const ADirs: TDirEntryArray;
  const ASessions: TSessionEntryArray;
  const AFiles: array of string): TCompletionEntryArray; overload;
var
  LCount: Integer;
begin
  LCount := 0;
  Result := nil;
  { 输出槽 64：面板至多取 PICKER_COMPLETE_MAX（10）；各 Build 腿写满即停，
    堆越界不可能（TC-EDGE-008）。截断保序：前缀腿/表序/新序在前。 }
  SetLength(Result, 64);
  case AKind of
    ckNone: ; { 无补全种类 → 空候选 }
    ckCommand:
      TuiCompletionBuildCommand(AKind, AFilter, ACommands, Result, LCount);
    ckPath:
      TuiCompletionBuildPath(AFilter, ADirs, Result, LCount);
    ckFile:
      TuiCompletionBuildFile(AFilter, AFiles, Result, LCount);
    ckSession:
      begin
        TuiCompletionBuildSession(AFilter, ASessions, Result, LCount);
        { S34: 提示词候选并入（词库全局，不依赖注入） }
        TuiCompletionBuildPrompt(AFilter, Result, LCount);
      end;
  end;
  SetLength(Result, LCount);
end;

function TuiCompletionBuild(AKind: TCompletionKind; const AFilter: string;
  const ACommands: TuiCommandMetaArray; const ADirs: TDirEntryArray;
  const ASessions: TSessionEntryArray): TCompletionEntryArray; overload;
var
  LNoFiles: array of string;
begin
  { 旧五参兼容：无文件注入即空文件列表 }
  LNoFiles := nil;
  Result := TuiCompletionBuild(AKind, AFilter, ACommands, ADirs,
    ASessions, LNoFiles);
end;

procedure TuiCompletionApply(const AText: string; AStart, ALen: Integer;
  const AEntry: TCompletionEntry; out ANewText: string; out ANewCaret: Integer);
var
  LI: Integer;
  LStart: Integer;
  LToken, LBase, LSpec, LSuffix: string;
  LF, LT: Integer;
begin
  LStart := AStart;
  { 路径补全：保留「最后一个 '/' 之前」的目录基，只换文件段（候选裸名）。 }
  if AEntry.Source = csPath then
    for LI := AStart + ALen - 1 downto AStart do
      if AText[LI] = '/' then
      begin
        LStart := LI + 1;
        ALen := AStart + ALen - LStart;
        Break;
      end;
  { 文件补全：候选为会话根相对全路径（FM-C 同源），'@' 为触发符保留：
    全路径候选替换 '@' 后整段（无双写）；裸名候选保留目录基（旧行为）。
    先跳 '@' 再按候选形态分支。 }
  if AEntry.Source = csFile then
  begin
    if (ALen > 0) and (AStart >= 1) and
      (AStart <= System.Length(AText)) and (AText[AStart] = '@') then
    begin
      LStart := AStart + 1;
      ALen := ALen - 1;
    end;
    if System.Pos('/', AEntry.Text) > 0 then
    begin
      { 全路径：整段替换，目录基不保留（防 '@src/'+'src/x' 双写）。 }
    end
    else
      for LI := LStart + ALen - 1 downto LStart do
        if AText[LI] = '/' then
        begin
          ALen := (LStart + ALen) - (LI + 1);
          LStart := LI + 1;
          Break;
        end;
  end;
  { FM-O：`@file#起止` 区间保留——候选只写路径，区间后缀归位；
    逆序/零值归一化（行数未知，钳界取 Integer 上限；非法形回原文，
    含 '#' 文件名不受影响）。 }
  LSuffix := '';
  if AEntry.Source = csFile then
  begin
    LToken := System.Copy(AText, LStart, ALen);
    if TuiFileRangeTail(LToken, LBase, LSpec) then
    begin
      if LSpec = '' then
        { 尾 '#' 输入进行态：保留 '#' 待续区间。 }
        LSuffix := '#'
      else
      begin
        TuiFileRangeParse('#' + LSpec, High(Integer), LF, LT);
        if (LF = 0) and (LT = 0) then
          LSuffix := '#' + LSpec
        else
        begin
          TuiFileRangeClamp(LF, LT, High(Integer));
          if LF = LT then
            LSuffix := '#' + IntToStr(LF)
          else
            LSuffix := '#' + IntToStr(LF) + '-' + IntToStr(LT);
        end;
      end;
    end;
  end;
  ANewText := System.Copy(AText, 1, LStart - 1) + AEntry.Text + LSuffix +
    System.Copy(AText, LStart + ALen, System.Length(AText));
  ANewCaret := LStart - 1 + System.Length(AEntry.Text) + System.Length(LSuffix);
end;

end.