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
 * 纯面，无 IO 无锁。编码面：UTF-8 唯一；BOM 容忍（剥离后按 UTF-8 计）；
 * CRLF 保留（不做行尾归一，原样往返）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version;

type
  { 打开 verdict（按序判定：超帽 → 二进制 → 坏编码 → 可开） }
  TFileOpenVerdict = (fovOk, fovOverCap, fovBinary, fovBadEncoding);

  { 脏态（保存中收到新编辑时 PendingEdit 置位，存完落 dirty 而非 clean） }
  TFileDirtyFlag = (fdsClean, fdsDirty, fdsSaving, fdsSaveFailed);

  { 文件文档态（值语义；调用方整体持有） }
  TFileDoc = record
    Dirty: TFileDirtyFlag;
    PendingEdit: Boolean;
  end;

  { 外部编辑器回退 verdict：任何失败形状都保留原稿 }
  TExternalEditOutcome = (eeoApplied, eeoKeptOriginal);

{ 打开门：AByteLen 超 CODE888_TUI_FILE_MAX_BYTES → OverCap；
  AHasNul → Binary；非 AValidUtf8 → BadEncoding；否则 Ok }
function FileOpenCheck(AByteLen: Int64; AHasNul, AValidUtf8: Boolean): TFileOpenVerdict;

{ 样本 NUL 扫描（binary 门；只扫调用方传入的头部样本，不读盘） }
function FileHasNul(const ASample: string): Boolean;

{ BOM 剥离（UTF-8 BOM `EF BB BF` 在首三字节即剥离返回 True；其余不动） }
function FileStripBom(const AText: string; out AStripped: string): Boolean;

{ 脏态机（纯转移；返回新态，调用方整体赋回） }
function FileDocClean: TFileDoc;
function FileDirtyMark(const ADoc: TFileDoc): TFileDoc;
function FileSaveBegin(const ADoc: TFileDoc; out AStarted: Boolean): TFileDoc;
function FileSaveFinished(const ADoc: TFileDoc; AOk: Boolean): TFileDoc;

{ 外部回退：非零退出 / stale（并发改了草稿）/ 新内容超帽 / 新内容坏编码
  → KeptOriginal；否则 Applied（调用方此时才用新内容替换 buffer） }
function ExternalEditDecide(AExitCode: Integer; AStale, ANewOverCap,
  ANewBad: Boolean): TExternalEditOutcome;

implementation

function FileOpenCheck(AByteLen: Int64; AHasNul, AValidUtf8: Boolean): TFileOpenVerdict;
begin
  if AByteLen > CODE888_TUI_FILE_MAX_BYTES then
    Exit(fovOverCap);
  if AHasNul then
    Exit(fovBinary);
  if not AValidUtf8 then
    Exit(fovBadEncoding);
  Result := fovOk;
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
  if (System.Length(AText) >= 3) and (AText[1] = #$EF) and
    (AText[2] = #$BB) and (AText[3] = #$BF) then
  begin
    AStripped := System.Copy(AText, 4, System.Length(AText) - 3);
    Exit(True);
  end;
  AStripped := AText;
  Result := False;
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

end.
