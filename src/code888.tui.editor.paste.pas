unit code888.tui.editor.paste;

{**
 * E-EDITOR E-T4 — 大粘贴占位纯面：阈值判定 + 占位构造 + 提交展开。
 *
 * 借 codex 大粘贴语义（插入 `[Pasted Content N chars](#n)` 占位 +
 * `pending_pastes` 存原文，提交时展开）与 grok 同形占位，经 Pascal 纯面
 * 重写，不搬运：占位阈走 version 单源
 * CODE888_TUI_PASTE_PLACEHOLDER_MIN_BYTES；拒绝上限沿用既有
 * CODE888_TUI_CLIP_PASTE_MAX_BYTES（`session.paste` 拒绝式执行，本面不重复）。
 *
 * 纯面，无 IO 无锁；pending 存储由调用方持有（序号 → 原文映射）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version;

{ 占位阈值判定：达到阈值即占位（调用方先过拒绝上限，本面只判占位线） }
function PasteNeedsPlaceholder(AByteLen: Integer): Boolean;

{ 占位文本（序号由调用方分配，单调即可；形状 `[Pasted N chars](#n)`） }
function PastePlaceholderText(AChars, ASeq: Integer): string;

{ 提交展开：AContent 中的占位整体替换为 AText；占位缺席返回 False
  （调用方此时走原文直插，不静默丢字） }
function PasteExpand(const AContent, APlaceholder, AText: string;
  out ANew: string): Boolean;

implementation

function PasteNeedsPlaceholder(AByteLen: Integer): Boolean;
begin
  Result := AByteLen >= CODE888_TUI_PASTE_PLACEHOLDER_MIN_BYTES;
end;

function PastePlaceholderText(AChars, ASeq: Integer): string;
var
  LC, LS: string;
begin
  System.Str(AChars, LC);
  System.Str(ASeq, LS);
  Result := '[Pasted ' + LC + ' chars](#' + LS + ')';
end;

function PasteExpand(const AContent, APlaceholder, AText: string;
  out ANew: string): Boolean;
var
  LPos: Integer;
begin
  LPos := System.Pos(APlaceholder, AContent);
  if (LPos <= 0) or (System.Length(APlaceholder) = 0) then
  begin
    ANew := '';
    Exit(False);
  end;
  ANew := System.Copy(AContent, 1, LPos - 1) + AText +
    System.Copy(AContent, LPos + System.Length(APlaceholder),
      System.Length(AContent));
  Result := True;
end;

end.
