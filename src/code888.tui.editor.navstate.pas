unit code888.tui.editor.navstate;

{**
 * T4.6 — 编辑器导航态纯数据层：命名寄存器 / mark / jumplist + JSON 持久化。
 *
 * 为什么独立成单元：三件状态都是「会话级、跨文件存活」的纯值语义，与
 * `TEditorPageCtl` 的渲染/栏/补全瞬态无关；抽成纯单元后可独立门测（含
 * 持久化 round-trip），页控只负责接线，符合「公共能力下沉单源」纪律。
 *
 * 三仓对照（AGENTS#3）：
 * - codex / opencode / grok-build 的 TUI 编辑面都不提供 Vim 式寄存器与
 *   mark（审计 grep 无命中）；本卡是 code888 自有的产品增量，不抄异语言 API。
 * - 持久化形状借鉴本仓 `code888.tui.foldpersist`（`ui.json` 的 `v` 版本 +
 *   `nextpas.core.json` builder/value + 坏输入 fail-soft），不另起第二套
 *   IO 或 JSON 框架。
 *
 * 零 FPC RTL：只用 `nextpas.core.json.*` + `nextpas.core.base`。纯函数、
 * 零 IO、零全局可变状态（所有状态经 var AState 显式传入）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  { 26 个命名槽：'a'..'z'。越界/非 ASCII 一律无效（不抛异常）。 }
  TUI_NAV_SLOT_COUNT = 26;
  { jumplist 环形容量（前进/后退 O(1)；满后覆盖最旧）。 }
  TUI_NAV_JUMP_CAP = 64;
  { 单条寄存器文本上限（防无界粘贴撑爆会话文件）。 }
  TUI_NAV_REG_MAX_BYTES = 65536;
  { 持久化协议版本与字节帽（与折补丁同族；显式拒收未知版本）。 }
  TUI_NAV_VERSION = 1;
  TUI_NAV_MAX_BYTES = 1024 * 1024;
  TUI_NAV_BAD_JSON = 'editor nav json parse error';
  TUI_NAV_ROOT_NOT_OBJECT = 'editor nav root not object';
  TUI_NAV_BAD_VERSION = 'editor nav bad version';
  TUI_NAV_TOO_LARGE = 'editor nav json too large';
  { T5.2 折叠持久化：每文件一条，按 path + content hash 校验。 }
  TUI_NAV_FOLD_FILES = 64;
  TUI_NAV_FOLD_ROWS = 512;
  { T5.3 多缓冲态：打开列表 + 活跃索引 + 每文件视图态（path+hash 身份）。 }
  TUI_NAV_BUFFERS = 16;

type
  { 位置键：文件 + 字节偏移（同一坐标口径 = `TEditorFile.PathText` +
    `CaretByte`；mark/jump 共用，避免两套坐标）。 }
  TEditorNavPos = record
    Path: string;
    Byte: Integer;
  end;

  TNavFoldRows = array of Integer;

  TEditorBufferPersist = record
    Path: string;
    ContentHash: string;
    CaretByte: Integer;
    AnchorByte: Integer;
    TopRow: Integer;
    TopSeg: Integer;
    ColOff: Integer;
    Wrap: Boolean;
    FoldRows: TNavFoldRows;
  end;

  TEditorFoldEntry = record
    Path: string;
    ContentHash: string;
    StartRows: TNavFoldRows;
  end;

  { 导航态（值语义；调用方整体持有）。 }
  TEditorNavState = record
    Registers: array[0..TUI_NAV_SLOT_COUNT - 1] of string;
    Marks: array[0..TUI_NAV_SLOT_COUNT - 1] of TEditorNavPos;
    MarkSet: array[0..TUI_NAV_SLOT_COUNT - 1] of Boolean;
    Jump: array[0..TUI_NAV_JUMP_CAP - 1] of TEditorNavPos;
    JumpCount: Integer;          { 有效条数 ≤ TUI_NAV_JUMP_CAP }
    JumpHead: Integer;           { 下一条写入位置（环形） }
    JumpCursor: Integer;         { 当前游标：0..JumpCount-1，-1 = 无历史 }
    Folds: array of TEditorFoldEntry;  { T5.2：按 path+hash 的折叠头行集 }
    Buffers: array of TEditorBufferPersist;  { T5.3：打开列表/视图态 }
    ActiveBuffer: Integer;             { 0..High(Buffers)，-1 = 无 }
  end;

{ 槽位解析：'a'..'z' → 0..25；其余 → -1。 }
function EditorNavSlotOf(ACh: AnsiChar): Integer; inline;

{ 初始/清空（不改版本常量）。 }
procedure EditorNavStateInit(out AState: TEditorNavState);

{ 寄存器：写入截断到 TUI_NAV_REG_MAX_BYTES；读回 '' 表示未写。
  无效槽 → 读 ''、写 False。 }
function EditorNavRegPut(var AState: TEditorNavState; ACh: AnsiChar;
  const AText: string): Boolean;
function EditorNavRegGet(const AState: TEditorNavState;
  ACh: AnsiChar): string;

{ mark：置/取/清；无效槽或未置 → False。 }
function EditorNavMarkPut(var AState: TEditorNavState; ACh: AnsiChar;
  const APath: string; AByte: Integer): Boolean;
function EditorNavMarkGet(const AState: TEditorNavState; ACh: AnsiChar;
  out APath: string; out AByte: Integer): Boolean;
function EditorNavMarkClear(var AState: TEditorNavState;
  ACh: AnsiChar): Boolean;

{ jumplist：记录一条（去重尾部：与上一跳同位置不重复入栈）；
  前进/后退各 O(1)，越界返回 False 不动游标。
  新记录时截断「游标之后」的前进分支（浏览器式语义）。 }
procedure EditorNavJumpPush(var AState: TEditorNavState;
  const APath: string; AByte: Integer);
function EditorNavJumpBack(var AState: TEditorNavState;
  out APath: string; out AByte: Integer): Boolean;
function EditorNavJumpForward(var AState: TEditorNavState;
  out APath: string; out AByte: Integer): Boolean;
function EditorNavJumpCount(const AState: TEditorNavState): Integer; inline;

{ T5.2 折叠：按 path 替换/追加一条（hash + 折叠头行）。空行集删除条目。
  路径空/超文件帽 → False；行集去重升序、截断到 TUI_NAV_FOLD_ROWS。 }
function EditorNavFoldPut(var AState: TEditorNavState;
  const APath, AContentHash: string;
  const AStartRows: array of Integer): Boolean;
function EditorNavFoldGet(const AState: TEditorNavState;
  const APath, AContentHash: string; out AStartRows: TNavFoldRows): Boolean;

{ 序列化：`{"v":1,"reg":{...},"marks":{...},"jump":[...],"jc":N}`。
  只写已写的寄存器与已置的 mark；jump 按环形逻辑顺序输出。 }
function EditorNavStateToJson(const AState: TEditorNavState): string;

{ 反序列化（fail-soft）：坏 JSON / 根非对象 / 版本不符 / 超帽 → False +
  AErr 具名 + 空态；缺字段按缺省；坏元素跳过；jump 截断到容量。
  AState 必须是与输入不同的变量（out 语义：入口先终结）。 }
function EditorNavStateFromJson(const AJson: string;
  out AState: TEditorNavState; out AErr: string): Boolean;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder;

{ 持久化入口的 JSON number 是 Int64，本层字段是 Integer。Integer(AsInt)
  会在 >2^31 时回绕：v=2^32+1→1 会接受伪造版本、mark.b=2^32→0 会把
  字节偏移静默改成文件头、jc=2^32-1→-1 会错置恢复游标。饱和钳到
  [0, High(Integer)]；版本号另用 Int64 直比，不转换。纯叶零新依赖。 }
function SaturateInt(const AV: TJsonValue): Integer;
var
  L: Int64;
begin
  L := AV.AsInt;
  if L <= 0 then
    Exit(0);
  if L > High(Integer) then
    Exit(High(Integer));
  Result := Integer(L);
end;

function EditorNavSlotOf(ACh: AnsiChar): Integer; inline;
begin
  if (ACh >= 'a') and (ACh <= 'z') then
    Result := Ord(ACh) - Ord('a')
  else if (ACh >= 'A') and (ACh <= 'Z') then
    Result := Ord(ACh) - Ord('A')
  else
    Result := -1;
end;

procedure EditorNavStateInit(out AState: TEditorNavState);
var
  LI: Integer;
begin
  for LI := 0 to TUI_NAV_SLOT_COUNT - 1 do
  begin
    AState.Registers[LI] := '';
    AState.Marks[LI].Path := '';
    AState.Marks[LI].Byte := 0;
    AState.MarkSet[LI] := False;
  end;
  SetLength(AState.Folds, 0);
  SetLength(AState.Buffers, 0);
  AState.ActiveBuffer := -1;
  for LI := 0 to TUI_NAV_JUMP_CAP - 1 do
  begin
    AState.Jump[LI].Path := '';
    AState.Jump[LI].Byte := 0;
  end;
  AState.JumpCount := 0;
  AState.JumpHead := 0;
  AState.JumpCursor := -1;
end;

function EditorNavRegPut(var AState: TEditorNavState; ACh: AnsiChar;
  const AText: string): Boolean;
var
  LSlot: Integer;
  LText: string;
  LLen: Integer;
begin
  Result := False;
  LSlot := EditorNavSlotOf(ACh);
  if LSlot < 0 then
    Exit;
  LText := AText;
  { 审查（2026-11-30，editor 批次3 medium）：**按码点边界截断**，不能按字节。
    旧实现直接 `SetLength(LText, TUI_NAV_REG_MAX_BYTES)`（字节帽），截断点
    落在第 65536 字节时可能正好是 3 字节汉字的第 1/2 个字节 ⇒ 产生的**非法
    UTF-8** 会被 (a) `EditorNavStateToJson` 原样写进 `editor-nav.json`，
    (b) 粘贴路径直接塞进编辑缓冲区（session.editor:2584 PasteText）。缓冲区
    一旦含非法序列，行/列换算与 LSP UTF-16 位置全部错位；保存时 feUtf8 分支
    是纯透传（encoding.pas:236-240），非法字节会落盘，之后又落到 GBK/Latin-1
    误判链。中文文档一次 yank 超 64 KiB 就必然触发（截断点落在多字节码位
    中间的概率约 3/4）。
    修法：截断后回退到码点起始字节。 }
  if System.Length(LText) > TUI_NAV_REG_MAX_BYTES then
  begin
    LLen := TUI_NAV_REG_MAX_BYTES;
    { **只在截断点落在多字节序列中间时才回退**（纯 ASCII 不改，保持既有
      「截到恰好帽值」的契约——`:6093` 的既有门测用纯 ASCII 钉住它）。
      判据：从 LLen 起的字节属于**一个不完整的多字节序列**，有两种形态：
        ① 第 LLen 字节是**续字节**（$80..$BF）⇒ 序列起点在它之前；
        ② 第 LLen 字节是**多字节起始字节**（$C0..$FF）⇒ 该字符只保留了首字节，
           也不完整（UTF8ByteLength 会告诉你它需要几字节，这里直接用 < LLen 判断）。
      两种都回退到该序列起点之前。 }
    if (Byte(LText[LLen]) and $C0) = $80 then
    begin
      while (LLen > 0) and ((Byte(LText[LLen]) and $C0) = $80) do
        Dec(LLen);                    { 跳过续字节，停在起始字节上 }
      if LLen > 0 then
        Dec(LLen);                      { 起始字节的字符不完整，整体丢弃 }
    end
    else if Byte(LText[LLen]) >= $C0 then
      Dec(LLen);
    System.SetLength(LText, LLen);
  end;
  AState.Registers[LSlot] := LText;
  Result := True;
end;

function EditorNavRegGet(const AState: TEditorNavState;
  ACh: AnsiChar): string;
var
  LSlot: Integer;
begin
  LSlot := EditorNavSlotOf(ACh);
  if LSlot < 0 then
    Exit('');
  Result := AState.Registers[LSlot];
end;

function EditorNavMarkPut(var AState: TEditorNavState; ACh: AnsiChar;
  const APath: string; AByte: Integer): Boolean;
var
  LSlot: Integer;
begin
  Result := False;
  LSlot := EditorNavSlotOf(ACh);
  if (LSlot < 0) or (APath = '') or (AByte < 0) then
    Exit;
  AState.Marks[LSlot].Path := APath;
  AState.Marks[LSlot].Byte := AByte;
  AState.MarkSet[LSlot] := True;
  Result := True;
end;

function EditorNavMarkGet(const AState: TEditorNavState; ACh: AnsiChar;
  out APath: string; out AByte: Integer): Boolean;
var
  LSlot: Integer;
begin
  APath := '';
  AByte := 0;
  LSlot := EditorNavSlotOf(ACh);
  if (LSlot < 0) or (not AState.MarkSet[LSlot]) then
    Exit(False);
  APath := AState.Marks[LSlot].Path;
  AByte := AState.Marks[LSlot].Byte;
  Result := True;
end;

function EditorNavMarkClear(var AState: TEditorNavState;
  ACh: AnsiChar): Boolean;
var
  LSlot: Integer;
begin
  Result := False;
  LSlot := EditorNavSlotOf(ACh);
  if LSlot < 0 then
    Exit;
  AState.Marks[LSlot].Path := '';
  AState.Marks[LSlot].Byte := 0;
  AState.MarkSet[LSlot] := False;
  Result := True;
end;

{ 逻辑序号 0..JumpCount-1 → 环形下标。 }
function JumpIndex(const AState: TEditorNavState; ALog: Integer): Integer;
begin
  Result := (AState.JumpHead - AState.JumpCount + ALog +
    TUI_NAV_JUMP_CAP * 2) mod TUI_NAV_JUMP_CAP;
end;

procedure EditorNavJumpPush(var AState: TEditorNavState;
  const APath: string; AByte: Integer);
var
  LIdx, LLast, LRemove: Integer;
begin
  if (APath = '') or (AByte < 0) then
    Exit;
  { 与当前游标所指位置相同 → 不重复入栈 }
  if AState.JumpCursor >= 0 then
  begin
    LLast := JumpIndex(AState, AState.JumpCursor);
    if (AState.Jump[LLast].Path = APath) and
      (AState.Jump[LLast].Byte = AByte) then
      Exit;
  end;
  { 新分支：丢掉游标之后的前进历史。
    审查（2026-11-30，editor 批次3 medium）：**缩小 JumpCount 必须同步回退
    JumpHead**，否则环形窗口整体前移。
    逻辑下标是 `JumpIndex = (JumpHead - JumpCount + ALog + CAP*2) mod CAP`；
    只缩 JumpCount 不动 Head，等价于把窗口起点从 `(Head-OldCount)` 挪到
    `(Head-NewCount)` ⇒ 保留下来的是「最新的若干条」而不是「游标之前的条目」。
    实测（CAP=8）：push A,B,C（head=3,count=3,cursor=2）→ back 两次（cursor=0，
    停在 A）→ push D：逻辑历史变成 **[C, D]** 而不是 [A, D]；此时 Ctrl+O 落到
    **C**（用户早已离开的位置），A 丢失。
    更糟的是此后 `Head != Count`，等 count 再涨到 CAP 时走下方「整体左移」分支
    （该分支假定物理顺序==逻辑顺序，即 Head=0）会把顺序进一步搅乱。
    修法：按删掉的条数回退 Head，恢复 `Head == Count` 不变量（未满环时成立）。 }
  if AState.JumpCursor + 1 < AState.JumpCount then
  begin
    LRemove := AState.JumpCount - (AState.JumpCursor + 1);
    AState.JumpCount := AState.JumpCursor + 1;
    AState.JumpHead := (AState.JumpHead - LRemove + TUI_NAV_JUMP_CAP)
      mod TUI_NAV_JUMP_CAP;
  end;
  if AState.JumpCount = TUI_NAV_JUMP_CAP then
  begin
    { 满环：整体左移一格（等价于覆盖最旧，O(cap) 仅此一次/满后每插） }
    for LIdx := 0 to TUI_NAV_JUMP_CAP - 2 do
      AState.Jump[LIdx] := AState.Jump[LIdx + 1];
    AState.Jump[TUI_NAV_JUMP_CAP - 1].Path := APath;
    AState.Jump[TUI_NAV_JUMP_CAP - 1].Byte := AByte;
    AState.JumpHead := 0;
    AState.JumpCount := TUI_NAV_JUMP_CAP;
    AState.JumpCursor := TUI_NAV_JUMP_CAP - 1;
    Exit;
  end;
  LIdx := AState.JumpHead;
  AState.Jump[LIdx].Path := APath;
  AState.Jump[LIdx].Byte := AByte;
  AState.JumpHead := (AState.JumpHead + 1) mod TUI_NAV_JUMP_CAP;
  Inc(AState.JumpCount);
  AState.JumpCursor := AState.JumpCount - 1;
end;

function EditorNavJumpBack(var AState: TEditorNavState;
  out APath: string; out AByte: Integer): Boolean;
var
  LIdx: Integer;
begin
  APath := '';
  AByte := 0;
  if (AState.JumpCount = 0) or (AState.JumpCursor <= 0) then
    Exit(False);
  Dec(AState.JumpCursor);
  LIdx := JumpIndex(AState, AState.JumpCursor);
  APath := AState.Jump[LIdx].Path;
  AByte := AState.Jump[LIdx].Byte;
  Result := True;
end;

function EditorNavJumpForward(var AState: TEditorNavState;
  out APath: string; out AByte: Integer): Boolean;
var
  LIdx: Integer;
begin
  APath := '';
  AByte := 0;
  if (AState.JumpCount = 0) or
    (AState.JumpCursor >= AState.JumpCount - 1) then
    Exit(False);
  Inc(AState.JumpCursor);
  LIdx := JumpIndex(AState, AState.JumpCursor);
  APath := AState.Jump[LIdx].Path;
  AByte := AState.Jump[LIdx].Byte;
  Result := True;
end;

function EditorNavJumpCount(const AState: TEditorNavState): Integer; inline;
begin
  Result := AState.JumpCount;
end;

function SlotName(ASlot: Integer): string;
begin
  Result := AnsiChar(Ord('a') + ASlot);
end;

function NavFoldRowsNormalize(const ARows: array of Integer): TNavFoldRows;
var
  LI, LJ, LN, LTmp: Integer;
  LSeen: Boolean;
begin
  Result := nil;
  LN := 0;
  for LI := 0 to System.High(ARows) do
  begin
    if LN >= TUI_NAV_FOLD_ROWS then
      Break;
    if ARows[LI] < 0 then
      Continue;
    LSeen := False;
    for LJ := 0 to LN - 1 do
      if Result[LJ] = ARows[LI] then
      begin
        LSeen := True;
        Break;
      end;
    if LSeen then
      Continue;
    SetLength(Result, LN + 1);
    Result[LN] := ARows[LI];
    Inc(LN);
  end;
  { Insertion sort (small per-file set). }
  for LI := 1 to LN - 1 do
  begin
    LTmp := Result[LI];
    LJ := LI - 1;
    while (LJ >= 0) and (Result[LJ] > LTmp) do
    begin
      Result[LJ + 1] := Result[LJ];
      Dec(LJ);
    end;
    Result[LJ + 1] := LTmp;
  end;
end;

function NavFoldIndex(const AState: TEditorNavState; const APath: string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.High(AState.Folds) do
    if AState.Folds[LI].Path = APath then
      Exit(LI);
  Result := -1;
end;

function EditorNavFoldPut(var AState: TEditorNavState;
  const APath, AContentHash: string;
  const AStartRows: array of Integer): Boolean;
var
  LIndex: Integer;
  LRows: TNavFoldRows;
begin
  Result := False;
  if APath = '' then
    Exit;
  LRows := NavFoldRowsNormalize(AStartRows);
  LIndex := NavFoldIndex(AState, APath);
  if System.Length(LRows) = 0 then
  begin
    if LIndex >= 0 then
    begin
      for LIndex := LIndex to System.High(AState.Folds) - 1 do
        AState.Folds[LIndex] := AState.Folds[LIndex + 1];
      SetLength(AState.Folds, System.Length(AState.Folds) - 1);
    end;
    Exit(True);
  end;
  if LIndex < 0 then
  begin
    if System.Length(AState.Folds) >= TUI_NAV_FOLD_FILES then
      Exit;
    LIndex := System.Length(AState.Folds);
    System.SetLength(AState.Folds, LIndex + 1);
  end;
  AState.Folds[LIndex].Path := APath;
  AState.Folds[LIndex].ContentHash := AContentHash;
  AState.Folds[LIndex].StartRows := LRows;
  Result := True;
end;

function EditorNavFoldGet(const AState: TEditorNavState;
  const APath, AContentHash: string; out AStartRows: TNavFoldRows): Boolean;
var
  LIndex, LI: Integer;
begin
  AStartRows := nil;
  LIndex := NavFoldIndex(AState, APath);
  if (LIndex < 0) or (AState.Folds[LIndex].ContentHash <> AContentHash) then
    Exit(False);
  SetLength(AStartRows, System.Length(AState.Folds[LIndex].StartRows));
  for LI := 0 to System.High(AStartRows) do
    AStartRows[LI] := AState.Folds[LIndex].StartRows[LI];
  Result := True;
end;

function EditorNavStateToJson(const AState: TEditorNavState): string;
var
  B: IJsonBuilder;
  LI, LLog, LIdx: Integer;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('v');
  B.Int(TUI_NAV_VERSION);
  B.Key('reg');
  B.BeginObject;
  for LI := 0 to TUI_NAV_SLOT_COUNT - 1 do
    if AState.Registers[LI] <> '' then
    begin
      B.Key(SlotName(LI));
      B.Str(AState.Registers[LI]);
    end;
  B.EndObject;
  B.Key('marks');
  B.BeginObject;
  for LI := 0 to TUI_NAV_SLOT_COUNT - 1 do
    if AState.MarkSet[LI] then
    begin
      B.Key(SlotName(LI));
      B.BeginObject;
      B.Key('p');
      B.Str(AState.Marks[LI].Path);
      B.Key('b');
      B.Int(AState.Marks[LI].Byte);
      B.EndObject;
    end;
  B.EndObject;
  B.Key('jump');
  B.BeginArray;
  for LLog := 0 to AState.JumpCount - 1 do
  begin
    LIdx := JumpIndex(AState, LLog);
    B.BeginObject;
    B.Key('p');
    B.Str(AState.Jump[LIdx].Path);
    B.Key('b');
    B.Int(AState.Jump[LIdx].Byte);
    B.EndObject;
  end;
  B.EndArray;
  B.Key('jc');
  B.Int(AState.JumpCursor);
  if System.Length(AState.Folds) > 0 then
  begin
    B.Key('fold');
    B.BeginArray;
    for LI := 0 to System.High(AState.Folds) do
    begin
      B.BeginObject;
      B.Key('p');
      B.Str(AState.Folds[LI].Path);
      B.Key('h');
      B.Str(AState.Folds[LI].ContentHash);
      B.Key('r');
      B.BeginArray;
      for LIdx := 0 to System.High(AState.Folds[LI].StartRows) do
        B.Int(AState.Folds[LI].StartRows[LIdx]);
      B.EndArray;
      B.EndObject;
    end;
    B.EndArray;
  end;
  if System.Length(AState.Buffers) > 0 then
  begin
    B.Key('buffers');
    B.BeginArray;
    for LI := 0 to System.High(AState.Buffers) do
    begin
      B.BeginObject;
      B.Key('p');
      B.Str(AState.Buffers[LI].Path);
      B.Key('h');
      B.Str(AState.Buffers[LI].ContentHash);
      B.Key('c');
      B.Int(AState.Buffers[LI].CaretByte);
      B.Key('an');
      B.Int(AState.Buffers[LI].AnchorByte);
      B.Key('t');
      B.Int(AState.Buffers[LI].TopRow);
      B.Key('s');
      B.Int(AState.Buffers[LI].TopSeg);
      B.Key('w');
      B.Bool(AState.Buffers[LI].Wrap);
      B.Key('co');
      B.Int(AState.Buffers[LI].ColOff);
      B.Key('r');
      B.BeginArray;
      for LIdx := 0 to System.High(AState.Buffers[LI].FoldRows) do
        B.Int(AState.Buffers[LI].FoldRows[LIdx]);
      B.EndArray;
      B.EndObject;
    end;
    B.EndArray;
    B.Key('ab');
    B.Int(AState.ActiveBuffer);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function EditorNavStateFromJson(const AJson: string;
  out AState: TEditorNavState; out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root, VVers, Reg, Marks, Jump, Fold, Elem, VPath, VByte, VRows, VRow: TJsonValue;
  LSlot, LI, LJ, LCount, LCursor: Integer;
  LPath: string;
  LByte: Integer;
  LFoldRows: TNavFoldRows;
begin
  EditorNavStateInit(AState);
  AErr := '';
  Result := False;
  if System.Length(AJson) > TUI_NAV_MAX_BYTES then
  begin
    AErr := TUI_NAV_TOO_LARGE;
    Exit;
  end;
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    AErr := TUI_NAV_BAD_JSON;
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := TUI_NAV_ROOT_NOT_OBJECT;
    Exit;
  end;
  if Root.ObjectHas('v') then
  begin
    VVers := Root.ObjectGet('v');
    if (not VVers.IsInt) or (VVers.AsInt <> TUI_NAV_VERSION) then
    begin
      AErr := TUI_NAV_BAD_VERSION;
      Exit;
    end;
  end;
  { 寄存器：只收字符串值，超长截断，非法键跳过 }
  if Root.ObjectHas('reg') and Root.ObjectGet('reg').IsObject then
  begin
    Reg := Root.ObjectGet('reg');
    for LSlot := 0 to TUI_NAV_SLOT_COUNT - 1 do
      if Reg.ObjectHas(SlotName(LSlot)) then
      begin
        Elem := Reg.ObjectGet(SlotName(LSlot));
        if Elem.IsStr then
          EditorNavRegPut(AState, AnsiChar(Ord('a') + LSlot),
            Elem.AsStr.ToString);
      end;
  end;
  { mark：对象值 {p:string,b:int}；坏元素跳过 }
  if Root.ObjectHas('marks') and Root.ObjectGet('marks').IsObject then
  begin
    Marks := Root.ObjectGet('marks');
    for LSlot := 0 to TUI_NAV_SLOT_COUNT - 1 do
      if Marks.ObjectHas(SlotName(LSlot)) then
      begin
        Elem := Marks.ObjectGet(SlotName(LSlot));
        if (not Elem.IsObject) or (not Elem.ObjectHas('p')) or
          (not Elem.ObjectHas('b')) then
          Continue;
        VPath := Elem.ObjectGet('p');
        VByte := Elem.ObjectGet('b');
        if (not VPath.IsStr) or (not VByte.IsInt) then
          Continue;
        LPath := VPath.AsStr.ToString;
        LByte := SaturateInt(VByte);
        if (LPath <> '') and (LByte >= 0) then
          EditorNavMarkPut(AState, AnsiChar(Ord('a') + LSlot), LPath, LByte);
      end;
  end;
  { T5.2 折叠：可选 fold 数组；坏对象/坏行跳过，行集归一后按 path 替换。 }
  if Root.ObjectHas('fold') and Root.ObjectGet('fold').IsArray then
  begin
    Fold := Root.ObjectGet('fold');
    for LI := 0 to Integer(Fold.ArrayLen) - 1 do
    begin
      Elem := Fold.ArrayGet(LI);
      if (not Elem.IsObject) or (not Elem.ObjectHas('p')) or
        (not Elem.ObjectHas('h')) or (not Elem.ObjectHas('r')) then
        Continue;
      VPath := Elem.ObjectGet('p');
      VByte := Elem.ObjectGet('h');
      VRows := Elem.ObjectGet('r');
      if (not VPath.IsStr) or (not VByte.IsStr) or (not VRows.IsArray) then
        Continue;
      SetLength(LFoldRows, 0);
      for LJ := 0 to Integer(VRows.ArrayLen) - 1 do
      begin
        VRow := VRows.ArrayGet(LJ);
        if VRow.IsInt then
        begin
          SetLength(LFoldRows, System.Length(LFoldRows) + 1);
          LFoldRows[System.High(LFoldRows)] := SaturateInt(VRow);
        end;
      end;
      EditorNavFoldPut(AState, VPath.AsStr.ToString, VByte.AsStr.ToString,
        LFoldRows);
    end;
  end;
  { T5.3 多缓冲：可选 buffers 数组；坏对象跳过，行/标量按 int 饱和。 }
  if Root.ObjectHas('buffers') and Root.ObjectGet('buffers').IsArray then
  begin
    Fold := Root.ObjectGet('buffers');
    LCount := 0;
    for LI := 0 to Integer(Fold.ArrayLen) - 1 do
    begin
      if LCount >= TUI_NAV_BUFFERS then
        Break;
      Elem := Fold.ArrayGet(LI);
      if (not Elem.IsObject) or (not Elem.ObjectHas('p')) then
        Continue;
      VPath := Elem.ObjectGet('p');
      if not VPath.IsStr then
        Continue;
      SetLength(AState.Buffers, LCount + 1);
      AState.Buffers[LCount].Path := VPath.AsStr.ToString;
      AState.Buffers[LCount].ContentHash := '';
      if Elem.ObjectHas('h') and Elem.ObjectGet('h').IsStr then
        AState.Buffers[LCount].ContentHash := Elem.ObjectGet('h').AsStr.ToString;
      if Elem.ObjectHas('c') and Elem.ObjectGet('c').IsInt then
        AState.Buffers[LCount].CaretByte := SaturateInt(Elem.ObjectGet('c'))
      else
        AState.Buffers[LCount].CaretByte := 0;
      if Elem.ObjectHas('an') and Elem.ObjectGet('an').IsInt then
        AState.Buffers[LCount].AnchorByte := SaturateInt(Elem.ObjectGet('an'))
      else
        AState.Buffers[LCount].AnchorByte := -1;
      if Elem.ObjectHas('t') and Elem.ObjectGet('t').IsInt then
        AState.Buffers[LCount].TopRow := SaturateInt(Elem.ObjectGet('t'))
      else
        AState.Buffers[LCount].TopRow := 0;
      if Elem.ObjectHas('s') and Elem.ObjectGet('s').IsInt then
        AState.Buffers[LCount].TopSeg := SaturateInt(Elem.ObjectGet('s'))
      else
        AState.Buffers[LCount].TopSeg := 0;
      AState.Buffers[LCount].Wrap := True;
      if Elem.ObjectHas('w') and Elem.ObjectGet('w').IsBool then
        AState.Buffers[LCount].Wrap := Elem.ObjectGet('w').AsBool;
      if Elem.ObjectHas('co') and Elem.ObjectGet('co').IsInt then
        AState.Buffers[LCount].ColOff := SaturateInt(Elem.ObjectGet('co'))
      else
        AState.Buffers[LCount].ColOff := 0;
      AState.Buffers[LCount].FoldRows := nil;
      if Elem.ObjectHas('r') and Elem.ObjectGet('r').IsArray then
      begin
        VRows := Elem.ObjectGet('r');
        for LJ := 0 to Integer(VRows.ArrayLen) - 1 do
        begin
          VRow := VRows.ArrayGet(LJ);
          if VRow.IsInt then
          begin
            SetLength(AState.Buffers[LCount].FoldRows,
              System.Length(AState.Buffers[LCount].FoldRows) + 1);
            AState.Buffers[LCount].FoldRows[System.High(
              AState.Buffers[LCount].FoldRows)] := SaturateInt(VRow);
          end;
        end;
      end;
      Inc(LCount);
    end;
  end;
  AState.ActiveBuffer := -1;
  if Root.ObjectHas('ab') and Root.ObjectGet('ab').IsInt then
  begin
    AState.ActiveBuffer := SaturateInt(Root.ObjectGet('ab'));
    if AState.ActiveBuffer > System.High(AState.Buffers) then
      AState.ActiveBuffer := System.High(AState.Buffers);
    if (System.Length(AState.Buffers) = 0) then
      AState.ActiveBuffer := -1;
  end
  else if System.Length(AState.Buffers) > 0 then
    AState.ActiveBuffer := 0;
  { jumplist：数组，按逻辑顺序重建（环形下标从 0 起） }
  if Root.ObjectHas('jump') and Root.ObjectGet('jump').IsArray then
  begin
    Jump := Root.ObjectGet('jump');
    LCount := 0;
    for LI := 0 to Integer(Jump.ArrayLen) - 1 do
    begin
      if LCount >= TUI_NAV_JUMP_CAP then
        Break;
      Elem := Jump.ArrayGet(LI);
      if (not Elem.IsObject) or (not Elem.ObjectHas('p')) or
        (not Elem.ObjectHas('b')) then
        Continue;
      VPath := Elem.ObjectGet('p');
      VByte := Elem.ObjectGet('b');
      if (not VPath.IsStr) or (not VByte.IsInt) then
        Continue;
      LPath := VPath.AsStr.ToString;
      LByte := SaturateInt(VByte);
      if (LPath = '') or (LByte < 0) then
        Continue;
      AState.Jump[LCount].Path := LPath;
      AState.Jump[LCount].Byte := LByte;
      Inc(LCount);
    end;
    AState.JumpCount := LCount;
    AState.JumpHead := LCount mod TUI_NAV_JUMP_CAP;
  end;
  { 游标：钳到 [−1, JumpCount−1] }
  LCursor := -1;
  if Root.ObjectHas('jc') and Root.ObjectGet('jc').IsInt then
  begin
    { IsInt 已保证是整数；正值饱和钳到 High(Integer)，负值统一 -1。
      直接 Integer(AsInt) 会让 2^32-1 回绕成 -1（伪装成合法哨兵）。 }
    if Root.ObjectGet('jc').AsInt < 0 then
      LCursor := -1
    else
      LCursor := SaturateInt(Root.ObjectGet('jc'));
  end;
  if LCursor >= AState.JumpCount then
    LCursor := AState.JumpCount - 1;
  if LCursor < -1 then
    LCursor := -1;
  AState.JumpCursor := LCursor;
  Result := True;
end;

end.
