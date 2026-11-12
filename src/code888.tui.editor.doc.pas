unit code888.tui.editor.doc;

{**
 * E-EDITOR E-T1 — 文件编辑产品面纯判据：打开门 + 脏态机 + 外部回退。
 *
 * 只做判定，不做 IO：字节/NUL/UTF-8 事实由调用方（session 装配 + core fs 面）
 * 采集后传入；落盘执行仍走 core fs 原子写。本单元保证：超帽/二进制/坏编码
 * 进不了 buffer；保存失败不丢 buffer；外部编辑器任何失败形状都保留原稿
 * （借 grok-build `external_editor.rs` 语义：stale/non-UTF8/超限/非零退出
 * 一律保留原稿，按 code888 安全基线重定，不照抄 /tmp 路径）。
 *
 * 纯面，无 IO 无锁。编码面：UTF-8 唯一；BOM 容忍（打开时剥计入在场事实，
 * 保存按事实回填恰一个）；行尾：内存编辑模型恒 LF（打开 CRLF/CR → LF 归一），
 * 保存按打开时记录的**首个现存行尾**回写（无行尾 → LF；孤立 CR 也算行尾；
 * 首现口径借 codex apply-patch `LineEnding`，见 CONTRACT §E1.6）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.shared.text,
  code888.tui.lex,
  code888.tui.editor.encoding;

type
  { 打开裁决单枚举（T3.5）：全仓唯一声明；`FileOpenCheck` 产出前五臂，
    `editor.document.EditorOpenVerdictOf` 追加 IO 失败臂并别名导出。
    按序判定：帽（读帽外拒绝 / 写帽外只读降级）→ 二进制 → 坏编码 → 可开。 }
  TEditorOpenVerdict = (eovOk, eovOverCap, eovReadOnlyOverCap, eovBinary,
    eovBadEncoding, eovIoError);

  { T4.8：行命令枚举唯一声明下沉本单元（最底层纯层），使
    `code888.tui.editor.keytables` 可独立判定键表而不反向依赖
    `editor.command`。`editor.command` 以类型别名导出，公共 API 零改。 }
  TEditorCommand = (edcNone, edcDuplicateLine, edcMoveLineUp, edcMoveLineDown,
    edcDeleteLine, edcDeleteToLineEnd, edcJoinLine, edcToggleCase,
    edcToggleComment);

  { 脏态（保存中收到新编辑时 PendingEdit 置位，存完落 dirty 而非 clean） }
  TFileDirtyFlag = (fdsClean, fdsDirty, fdsSaving, fdsSaveFailed);

  { 文件文档态（值语义；调用方整体持有） }
  TFileDoc = record
    Dirty: TFileDirtyFlag;
    PendingEdit: Boolean;
  end;

  { 外部编辑器回退 verdict：任何失败形状都保留原稿 }
  TExternalEditOutcome = (eeoApplied, eeoKeptOriginal);

  { 文件行尾形状（codex apply-patch `LineEnding{Lf,CrLf,Cr}` 同形）：打开时按
    **首个出现的行尾**记录默认（无行尾 → feLf），保存按记录回写 }
  TFileEol = (feLf, feCrLf, feCr);

  { 文件编码（T4.7）：唯一声明下沉 `code888.tui.editor.encoding`（纯检测/转码
    层），本单元别名导出，保持既有 `TFileShape.Encoding` API 与零值语义
    （feUtf8 = 0，缺省形状零变化）。UTF-8/UTF-16LE/UTF-16BE/GBK/Latin-1 五值。 }
  TFileEncoding = code888.tui.editor.encoding.TFileEncoding;

  { 文件形状（T2.5 单源）：打开/保存/外编共用同一记录。Eol = 首个现存行尾；
    HasBom = 打开时该编码 BOM 在场；Encoding = 打开时检测出的编码。 }
  TFileShape = record
    Eol: TFileEol;
    HasBom: Boolean;
    Encoding: TFileEncoding;
  end;

  { T4.8 终端键位表选择（最底层纯枚举，避免 document↔command 循环依赖）：
    ektFallback = legacy SS3 / tmux（扩展 Ctrl+Shift 别名不可达，全套 Alt
    回退键）；ektExtended = kitty CSI-u / xterm modifyOtherKeys（扩展别名 +
    回退键同时有效）。`tui.terminal.TTermKeyTable` 在 loop 装配点映射到此。 }
  TEditorKeyTable = (ektFallback, ektExtended);

const
  { T4.7：类型别名不转发枚举字面量，故按 T3.5 同形把 5 个编码值以 const
    别名导出，使只 `uses editor.doc` 的下游（document/session.editor/门测）
    无需再直接依赖 editor.encoding 即可判 `= feUtf8` 等。单源仍是
    `code888.tui.editor.encoding.TFileEncoding`。 }
  feUtf8 = code888.tui.editor.encoding.feUtf8;
  feUtf16LE = code888.tui.editor.encoding.feUtf16LE;
  feUtf16BE = code888.tui.editor.encoding.feUtf16BE;
  feGbk = code888.tui.editor.encoding.feGbk;
  feLatin1 = code888.tui.editor.encoding.feLatin1;
  { T4.8：TEditorKeyTable / TEditorCommand 是本单元声明的枚举，其字面量
    ekt*/edc* 在本单元及所有 `uses editor.doc` 的下游直接可见（枚举值随
    单元导出），无需再以 const 转发；重复声明反而触发 Duplicate identifier。 }

{ 打开门（按序判定）：
  ① AByteLen > CODE888_TUI_FILE_READONLY_MAX_BYTES → OverCap（连只读也不开）；
  ② AByteLen > CODE888_TUI_FILE_MAX_BYTES → ReadOnlyOverCap（只读降级打开）；
  ③ AHasNul → Binary；④ 非 AValidUtf8 → BadEncoding；否则 Ok。 }
function FileOpenCheck(AByteLen: Int64; AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;

{ 样本 NUL 扫描（binary 门；只扫调用方传入的头部样本，不读盘） }
function FileHasNul(const ASample: string): Boolean;

{ BOM 剥离（UTF-8 BOM `EF BB BF` 在首三字节即剥离返回 True；其余不动） }
function FileStripBom(const AText: string; out AStripped: string): Boolean;

{ 行尾检测（在**原始**文本上判，归一前；首个出现的行尾胜出）：
  CRLF → feCrLf；孤立 CR（后随非 LF）→ feCr；LF → feLf；无任何行尾 → feLf }
function FileEolOf(const AText: string): TFileEol;

{ 行尾编码：LF 缓冲的每个 #10 写成目标行尾（feCrLf 加长、feCr 等长）；
  feLf 与无 #10 的输入零改写 }
function FileEolEncode(const AText: string; AEol: TFileEol): string;

{ BOM 回填：AHasBom 时在文本前恰置一个 UTF-8 BOM（输入须为无 BOM 的 buffer
  文本——打开时已剥），否则原样返回 }
function FileApplyBom(const AText: string; AHasBom: Boolean): string;

{ 形状采集（归一前，从原始盘上文本）：首个现存行尾 + BOM 在场 + 编码。
  打开/外编共用；归一后信息不可逆。 }
function FileShapeCapture(const ARawText: string): TFileShape;
{ 旧签名 → 形状（调用方已分别采集 Eol/BOM 时用）。 }
function FileShapeOf(AEol: TFileEol; AHasBom: Boolean): TFileShape;
{ 形状归一：剥 BOM + 行尾 → LF；返回是否发生归一（BOM 剥离或 CR 在场）。 }
function FileShapeNormalize(const ARawText: string; out AText: string): Boolean;
{ 形状回写：LF buffer → 目标行尾 + BOM + 原编码字节（保存/外编落盘前唯一编码
  入口）。T4.7 起按 AShape.Encoding 转码；不可映射码位 → FileShapeEncodeChecked
  的 AOk=False 时 fail-soft 回落 UTF-8 无损字节（本面保留旧签名，AOk 丢弃）。 }
function FileShapeEncode(const AText: string; const AShape: TFileShape): string;

{ T4.7 打开/外编单源：原始盘上字节 → 形状 + UTF-8（无 BOM、恒 LF）buffer。
  检测编码 → 解码到 UTF-8 → 在**解码后**文本上判行尾 → 归一到 LF。
  AShape.Eol 从解码文本判（UTF-16 原始字节含 0x0A 码元，不能在原文判）。
  AOk = 解码是否成功（检测出的 5 编码恒可解码；防御未来严格编码）。
  Result = 是否发生展示归一（BOM 在场或解码文本含 CR），供页脚行尾提示；
  非 UTF-8 编码另由 FileShapeEncodingNote 提示，二者不混。 }
function FileShapeDecode(const ARawText: string; out AShape: TFileShape;
  out AText: string; out AOk: Boolean): Boolean;
{ 编码提示（非 UTF-8 文件打开后页脚展示；UTF-8 回 ''，不改既有归一提示）。 }
function FileShapeEncodingNote(const AShape: TFileShape): string;
{ 形状回写（带状态）：LF buffer → 目标行尾 → 原编码字节（含 BOM）。
  AOk=False（GBK/Latin-1 不可映射码位）→ 回落 UTF-8 无损字节；调用方据此把
  FShape 归 UTF-8 并提示，绝不静默丢字。 }
function FileShapeEncodeChecked(const AText: string; const AShape: TFileShape;
  out AOk: Boolean): string;

{ 脏态机（纯转移；返回新态，调用方整体赋回） }
function FileDocClean: TFileDoc;
function FileDirtyMark(const ADoc: TFileDoc): TFileDoc;
function FileSaveBegin(const ADoc: TFileDoc; out AStarted: Boolean): TFileDoc;
function FileSaveFinished(const ADoc: TFileDoc; AOk: Boolean): TFileDoc;

{ 外部回退：非零退出 / stale（并发改了草稿）/ 新内容超帽 / 新内容坏编码
  → KeptOriginal；否则 Applied（调用方此时才用新内容替换 buffer） }
function ExternalEditDecide(AExitCode: Integer; AStale, ANewOverCap,
  ANewBad: Boolean): TExternalEditOutcome;

type
  { 自动缩进语言族（E3-T1）：由 app 语言 id 映射（映射在 `editor.command`，本单元
    零 `tui.syntax` 依赖）。触发判据 = 行前缀去尾空白后的末字符/末词。 }
  TEditorIndentKind = (eikNone, eikBrace, eikColon, eikPascal, eikShell);

{ 行首前导空白（空格/制表；遇其他字节即止）。 }
function EditorLeadingWhite(const ALine: string): string;

{ 反缩进删除字节数（0 = 无可反缩进）：行首 #9 → 1；空格 → 至多
  `CODE888_TUI_TAB_WIDTH` 个且不越过首个非空格；其余 → 0。
  P/Len 面是行内热路径（多行反缩进逐行判，不拷行体）；字符串面转发。 }
function EditorOutdentBytesP(AP: PAnsiChar; ALen: Integer): Integer;
function EditorOutdentBytes(const ALine: string): Integer;

{ 回车插入文本（含行尾 #10）：继承 APrefix 前导空白 + 按语言族块增量。
  增量单位 = 前导空白含 #9 则 #9，否则 `CODE888_TUI_TAB_WIDTH` 空格；
  eikBrace：行尾是左花括号/左圆括号/左方括号；
  eikColon：行尾是冒号（Python/YAML）；
  eikPascal：begin/then/do/repeat/record/case/try/finally/except/else/of 收尾；
  eikShell：then/do/else 或左花括号/左圆括号收尾。纯函数，零 I/O。 }
function EditorEnterText(const APrefix: string; AKind: TEditorIndentKind): string;

{ T4.4 注释切换纯判据（单源；`editor.command.ToggleComment` 消费）。
  - `EditorCommentToggleLines`：AText 是行区间原文（行间 #10，不含末尾 LF）。
    空行（全空白）不参与判定也不改写；所有非空行已带 APrefix →
    全部去掉前缀（并去掉前缀后的一个空格）；否则给未带前缀的非空行在
    缩进后插入 `APrefix + ' '`。返回是否改变，行数不变。
  - `EditorCommentToggleBlock`：单行体块注释切换——已包裹（body 以 AOpen
    开头、以 AClose 结尾）→ 去包裹并去掉包裹时加的两侧单空格；否则
    `AOpen + ' ' + body + ' ' + AClose`（空 body 为 `AOpen + ' ' + AClose`）。
  纯函数、零 I/O。 }
function EditorCommentToggleLines(const AText, APrefix: string;
  out ANewText: string): Boolean;
function EditorCommentToggleBlock(const ABody, AOpen, AClose: string;
  out ANewText: string): Boolean;

{ T3.2：范围尾空白裁剪纯函数（自 `session.editor` 页控下沉；页控只做 buffer
  编排）。输入偏移 0-based（core `LineStart` 口径）；只处理与
  [AStartByte, AEndByte) 相交的行，逐行去尾空格/TAB/CR（不含 EOL），范围外
  逐字节原样保留；返回改变的行的数量。线性装配（IStringBuilder）。 }
function EditorTrimTrailingInRange(const AText: string;
  AStartByte, AEndByte: Int64; out ANewText: string): Integer;

implementation

uses
  nextpas.core.text.builder;   { T3.2：范围裁剪线性装配（仅实现内用） }

function FileOpenCheck(AByteLen: Int64; AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;
begin
  if AByteLen > CODE888_TUI_FILE_READONLY_MAX_BYTES then
    Exit(eovOverCap);
  if AByteLen > CODE888_TUI_FILE_MAX_BYTES then
    Exit(eovReadOnlyOverCap);
  if AHasNul then
    Exit(eovBinary);
  if not AValidUtf8 then
    Exit(eovBadEncoding);
  Result := eovOk;
end;

function FileHasNul(const ASample: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to System.Length(ASample) do
    if ASample[I] = #0 then
      Exit(True);
  Result := False;
end;

function FileStripBom(const AText: string; out AStripped: string): Boolean;
begin
  AStripped := StripUtf8Bom(AText);
  Result := HasUtf8Bom(AText);
end;

function FileEolOf(const AText: string): TFileEol;
begin
  case TextDetectLineEnding(AText) of
    'crlf': Result := feCrLf;
    'cr': Result := feCr;
  else
    Result := feLf;                      { lf / none：LF 缺省 }
  end;
end;

function EolName(AEol: TFileEol): string;
begin
  case AEol of
    feCrLf: Result := 'crlf';
    feCr: Result := 'cr';
  else
    Result := 'lf';
  end;
end;

function FileEolEncode(const AText: string; AEol: TFileEol): string;
begin
  Result := TextConvertBackToEOL(AText, EolName(AEol));
end;

function FileApplyBom(const AText: string; AHasBom: Boolean): string;
begin
  Result := ApplyUtf8Bom(AText, AHasBom);
end;

function FileShapeOf(AEol: TFileEol; AHasBom: Boolean): TFileShape;
begin
  Result.Eol := AEol;
  Result.HasBom := AHasBom;
  Result.Encoding := feUtf8;             { 直接 Open(EOL,BOM) 旧面恒 UTF-8 }
end;

function FileShapeDecode(const ARawText: string; out AShape: TFileShape;
  out AText: string; out AOk: Boolean): Boolean;
var
  LEnc: TFileEncoding;
  LBom: Boolean;
  LDecoded: string;
begin
  AText := '';
  AOk := False;
  { 检测单源 = editor.encoding.FileDetectEncoding（BOM → UTF-8 校验 → GBK →
    Latin-1）；解码单源 = FileDecodeToUtf8（剥该编码 BOM）。 }
  LEnc := FileDetectEncoding(ARawText, LBom);
  FileDecodeToUtf8(ARawText, LEnc, LBom, LDecoded, AOk);
  if not AOk then
  begin
    AShape := FileShapeOf(feLf, False);
    AText := ARawText;                    { fail-soft：原稿不下沉 }
    Exit(False);
  end;
  { EOL 必须从**解码后 UTF-8**判：UTF-16 原始字节里 0x0A 是码元低字节，
    在原文上判会把 UTF-16 误判成 LF/CRLF。 }
  AShape.Eol := FileEolOf(LDecoded);
  AShape.HasBom := LBom;
  AShape.Encoding := LEnc;
  { 行尾归一（内存编辑模型恒 LF）；归一判据 = BOM 在场或解码文本含 CR。 }
  Result := LBom or (System.Pos(#13, LDecoded) > 0);
  AText := TextNormalizeToLF(LDecoded);
end;

function FileShapeCapture(const ARawText: string): TFileShape;
var
  LText: string;
  LOk: Boolean;
begin
  { 委托单源（丢弃解码文本）：保持既有 public API + 编码/EOL 语义一致。 }
  FileShapeDecode(ARawText, Result, LText, LOk);
end;

function FileShapeNormalize(const ARawText: string; out AText: string): Boolean;
var
  LShape: TFileShape;
  LOk: Boolean;
begin
  { 委托单源（EditorTextNormalize / 纯测试保持旧行为：UTF-8 BOM 剥 + LF）。 }
  Result := FileShapeDecode(ARawText, LShape, AText, LOk);
end;

function FileShapeEncodingNote(const AShape: TFileShape): string;
begin
  if AShape.Encoding = feUtf8 then
    Exit('');
  Result := '编码 ' + FileEncodingName(AShape.Encoding) + ' · 保存按原编码写回';
end;

function FileShapeEncodeChecked(const AText: string; const AShape: TFileShape;
  out AOk: Boolean): string;
var
  LEolText, LEncoded: string;
begin
  { 先按记录行尾还原 CRLF/CR，再转回原编码字节（含该编码 BOM）。 }
  LEolText := FileEolEncode(AText, AShape.Eol);
  FileEncodeFromUtf8(LEolText, AShape.Encoding, AShape.HasBom, LEncoded, AOk);
  if AOk then
    Exit(LEncoded);
  { fail-soft：目标编码不可映射（GBK/Latin-1 的新码位）→ 回落 UTF-8 无损
    字节（保留已还原行尾），调用方把 FShape 归 UTF-8 并落提示。 }
  Result := FileApplyBom(LEolText, False);
end;

function FileShapeEncode(const AText: string; const AShape: TFileShape): string;
var
  LOk: Boolean;
begin
  Result := FileShapeEncodeChecked(AText, AShape, LOk);
end;

function FileDocClean: TFileDoc;
begin
  Result.Dirty := fdsClean;
  Result.PendingEdit := False;
end;

function FileDirtyMark(const ADoc: TFileDoc): TFileDoc;
begin
  Result := ADoc;
  case ADoc.Dirty of
    fdsSaving:
      Result.PendingEdit := True; { 存中编辑：存完落 dirty，不丢 }
  else
    Result.Dirty := fdsDirty;
  end;
end;

function FileSaveBegin(const ADoc: TFileDoc; out AStarted: Boolean): TFileDoc;
begin
  Result := ADoc;
  AStarted := ADoc.Dirty = fdsDirty;
  if AStarted then
  begin
    Result.Dirty := fdsSaving;
    Result.PendingEdit := False;
  end;
end;

function FileSaveFinished(const ADoc: TFileDoc; AOk: Boolean): TFileDoc;
begin
  Result := ADoc;
  if ADoc.Dirty <> fdsSaving then
    Exit; { 非保存中完成信号：误唤醒，态不动（fail-closed） }
  if ADoc.PendingEdit then
  begin
    Result.Dirty := fdsDirty; { 存中被改过：落 dirty，下轮再存 }
    Result.PendingEdit := False;
  end
  else if AOk then
  begin
    Result.Dirty := fdsClean;
    Result.PendingEdit := False;
  end
  else
  begin
    Result.Dirty := fdsSaveFailed;
    Result.PendingEdit := False;
  end;
end;

function ExternalEditDecide(AExitCode: Integer; AStale, ANewOverCap,
  ANewBad: Boolean): TExternalEditOutcome;
begin
  if (AExitCode <> 0) or AStale or ANewOverCap or ANewBad then
    Exit(eeoKeptOriginal);
  Result := eeoApplied;
end;

{ ── E3-T1 自动缩进纯判据 ── }

function EditorLeadingWhite(const ALine: string): string;
var
  I, L: Integer;
begin
  L := System.Length(ALine);
  I := 0;
  while (I < L) and ((ALine[I + 1] = ' ') or (ALine[I + 1] = #9)) do
    Inc(I);
  Result := System.Copy(ALine, 1, I);
end;

function EditorOutdentBytesP(AP: PAnsiChar; ALen: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  if (AP = nil) or (ALen <= 0) then
    Exit;
  if AP[0] = #9 then
    Exit(1);                             { 一个制表符 = 一层 }
  I := 0;
  while (I < ALen) and (I < CODE888_TUI_TAB_WIDTH) and (AP[I] = ' ') do
    Inc(I);
  Result := I;                           { 空格：至多一层，遇非空格即止 }
end;

function EditorOutdentBytes(const ALine: string): Integer;
begin
  if ALine = '' then
    Exit(0);
  Result := EditorOutdentBytesP(PAnsiChar(ALine), System.Length(ALine));
end;

{ 缩进单位：前导空白含制表符 → #9（保文件缩进风格），否则空格一层 }
function EditorIndentUnitOf(const ALead: string): string;
var
  I: Integer;
begin
  for I := 1 to System.Length(ALead) do
    if ALead[I] = #9 then
      Exit(#9);
  Result := StringOfChar(' ', CODE888_TUI_TAB_WIDTH);
end;

function EditorRTrimWhite(const S: string): string;
var
  L: Integer;
begin
  L := System.Length(S);
  while (L > 0) and ((S[L] = ' ') or (S[L] = #9)) do
    Dec(L);
  Result := System.Copy(S, 1, L);
end;

function EditorTrimTrailingInRange(const AText: string;
  AStartByte, AEndByte: Int64; out ANewText: string): Integer;
var
  LLen: Int64;
  LP, LLimit, LLineStart, LEol: Int64;
  LLine: string;
  LTail, LChanged: Integer;
  LB: IStringBuilder;
begin
  ANewText := AText;
  Result := 0;
  LLen := System.Length(AText);
  if LLen = 0 then
    Exit;
  if AStartByte < 0 then
    AStartByte := 0;
  if AEndByte > LLen then
    AEndByte := LLen;
  if AEndByte <= AStartByte then
    Exit;
  { 输入偏移是 0-based（core LineStart 口径），AText 是 1-based。 }
  LP := AStartByte;
  while (LP > 0) and (AText[LP] <> #10) do
    Dec(LP);
  LLimit := AEndByte;
  LChanged := 0;
  LB := MakeStringBuilder(SizeUInt(LLen) + 64);
  if LP > 0 then
    LB.AppendStr(System.Copy(AText, 1, LP));
  while LP < LLimit do
  begin
    LLineStart := LP;
    LEol := LP;
    while (LEol < LLen) and (AText[LEol + 1] <> #10) do
      Inc(LEol);
    LLine := System.Copy(AText, LLineStart + 1, LEol - LLineStart);
    LTail := System.Length(LLine);
    while (LTail > 0) and (LLine[LTail] in [' ', #9, #13]) do
      Dec(LTail);
    if LTail <> System.Length(LLine) then
      Inc(LChanged);
    if LTail > 0 then
      LB.AppendStr(System.Copy(LLine, 1, LTail));
    if LEol < LLen then
    begin
      LB.AppendChar(#10);
      LP := LEol + 1;
    end
    else
    begin
      LP := LEol;
      Break;
    end;
  end;
  if LP < LLen then
    LB.AppendStr(System.Copy(AText, LP + 1, MaxInt));
  ANewText := LB.ToString;
  Result := LChanged;
end;

{ 末词（标识符字符 run）：`begin` / `then` / `end`；非标识符收尾 → 空串 }
function EditorLastWord(const S: string): string;
var
  L, I: Integer;
begin
  L := System.Length(S);
  I := L;
  while (I > 0) and TuiLexIsIdentChar(S[I]) do
    Dec(I);
  Result := System.Copy(S, I + 1, L - I);
end;

function EditorWordIn(const AWord: string; const AWords: array of string): Boolean;
var
  I: Integer;
  L: string;
begin
  Result := False;
  if AWord = '' then
    Exit;
  L := LowerCase(AWord);
  for I := 0 to System.Length(AWords) - 1 do
    if L = AWords[I] then
      Exit(True);
end;

function CommentIndentLen(const ALine: string): Integer;
var
  LI: Integer;
begin
  LI := 1;
  while (LI <= System.Length(ALine)) and
    ((ALine[LI] = ' ') or (ALine[LI] = #9)) do
    Inc(LI);
  Result := LI - 1;
end;

function CommentPrefixAt(const ALine, APrefix: string; AAt: Integer): Boolean;
begin
  Result := (AAt + System.Length(APrefix) <= System.Length(ALine)) and
    (System.Copy(ALine, AAt + 1, System.Length(APrefix)) = APrefix);
end;

function EditorCommentToggleLines(const AText, APrefix: string;
  out ANewText: string): Boolean;
var
  LPos, LNext, LIndent, LNonBlank, LCommented: Integer;
  LLine, LOut, LBody: string;
  LStrip, LFirstLine: Boolean;

  procedure AppendLine(const ALineOut: string);
  begin
    { 独立首行标志，不能用 LOut<>'' 代替：首行内容为空时该判据失效，
      会把开头的空行整个吞掉（''#10'b' → '// b'）。 }
    if not LFirstLine then
      LOut := LOut + #10;
    LFirstLine := False;
    LOut := LOut + ALineOut;
  end;

begin
  ANewText := AText;
  Result := False;
  if APrefix = '' then
    Exit;
  { 第一遍：判定是「全部去注释」还是「补注释」 }
  LNonBlank := 0;
  LCommented := 0;
  LPos := 1;
  while LPos <= System.Length(AText) + 1 do
  begin
    LNext := LPos;
    while (LNext <= System.Length(AText)) and (AText[LNext] <> #10) do
      Inc(LNext);
    LLine := System.Copy(AText, LPos, LNext - LPos);
    LIndent := CommentIndentLen(LLine);
    if LIndent < System.Length(LLine) then
    begin
      Inc(LNonBlank);
      if CommentPrefixAt(LLine, APrefix, LIndent) then
        Inc(LCommented);
    end;
    LPos := LNext + 1;
    if LNext > System.Length(AText) then
      Break;
  end;
  if LNonBlank = 0 then
    Exit;                                { 全空白：零改变 }
  LStrip := LCommented = LNonBlank;

  { 第二遍：按判定改写 }
  LOut := '';
  LFirstLine := True;
  LPos := 1;
  while LPos <= System.Length(AText) + 1 do
  begin
    LNext := LPos;
    while (LNext <= System.Length(AText)) and (AText[LNext] <> #10) do
      Inc(LNext);
    LLine := System.Copy(AText, LPos, LNext - LPos);
    LIndent := CommentIndentLen(LLine);
    if LIndent < System.Length(LLine) then
    begin                       { 非空行：补/去注释；空行原样 }
      if LStrip then
      begin
        LBody := System.Copy(LLine, 1, LIndent) +
          System.Copy(LLine, LIndent + 1 + System.Length(APrefix),
            System.Length(LLine) - LIndent - System.Length(APrefix));
        if (System.Length(LBody) > LIndent) and (LBody[LIndent + 1] = ' ') then
          LBody := System.Copy(LBody, 1, LIndent) +
            System.Copy(LBody, LIndent + 2, System.Length(LBody) - LIndent - 1);
        AppendLine(LBody);
      end
      else if CommentPrefixAt(LLine, APrefix, LIndent) then
        AppendLine(LLine)             { 混合态：已注释行原样保留 }
      else
        AppendLine(System.Copy(LLine, 1, LIndent) + APrefix + ' ' +
          System.Copy(LLine, LIndent + 1, System.Length(LLine) - LIndent));
    end
    else
      AppendLine(LLine);
    LPos := LNext + 1;
    if LNext > System.Length(AText) then
      Break;
  end;
  ANewText := LOut;
  Result := ANewText <> AText;
end;

function EditorCommentToggleBlock(const ABody, AOpen, AClose: string;
  out ANewText: string): Boolean;
var
  LInner: string;
begin
  ANewText := ABody;
  if (AOpen = '') or (AClose = '') then
    Exit(False);
  if (System.Length(ABody) >= System.Length(AOpen) + System.Length(AClose)) and
    (System.Copy(ABody, 1, System.Length(AOpen)) = AOpen) and
    (System.Copy(ABody, System.Length(ABody) - System.Length(AClose) + 1,
      System.Length(AClose)) = AClose) then
  begin
    LInner := System.Copy(ABody, System.Length(AOpen) + 1,
      System.Length(ABody) - System.Length(AOpen) - System.Length(AClose));
    if (LInner <> '') and (LInner[1] = ' ') then
      LInner := System.Copy(LInner, 2, System.Length(LInner) - 1);
    if (LInner <> '') and (LInner[System.Length(LInner)] = ' ') then
      System.SetLength(LInner, System.Length(LInner) - 1);
    ANewText := LInner;
  end
  else if ABody = '' then
    ANewText := AOpen + ' ' + AClose
  else
    ANewText := AOpen + ' ' + ABody + ' ' + AClose;
  Result := ANewText <> ABody;
end;

function EditorEnterText(const APrefix: string; AKind: TEditorIndentKind): string;
var
  LLead, LTrim, LUnit: string;
  LLen: Integer;
begin
  LLead := EditorLeadingWhite(APrefix);
  Result := #10 + LLead;
  if AKind = eikNone then
    Exit;
  LTrim := EditorRTrimWhite(APrefix);
  LLen := System.Length(LTrim);
  if LLen = 0 then
    Exit;                                { 空行/纯空白行：只继承前导 }
  LUnit := EditorIndentUnitOf(LLead);
  case AKind of
    eikBrace:
      if LTrim[LLen] in ['{', '(', '['] then
        Result := Result + LUnit;
    eikColon:
      if LTrim[LLen] = ':' then
        Result := Result + LUnit;
    eikPascal:
      if EditorWordIn(EditorLastWord(LTrim),
        ['begin', 'then', 'do', 'repeat', 'record', 'case', 'try',
         'finally', 'except', 'else', 'of']) then
        Result := Result + LUnit;
    eikShell:
      if EditorWordIn(EditorLastWord(LTrim), ['then', 'do', 'else']) or
        (LTrim[LLen] in ['{', '(']) then
        Result := Result + LUnit;
  end;
end;

end.
