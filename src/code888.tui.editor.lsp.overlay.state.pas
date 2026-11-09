unit code888.tui.editor.lsp.overlay.state;

{**
 * T3.2 L2 — LSP 浮层子系统的**共享状态骨架**（组合式复用，零虚函数）。
 *
 * 实测 Hover / Signature / References 三个子系统字段形状同构：
 *     On / Pos / Version / Stale / Applied / Error
 * 且 Apply 的「四类陈旧丢弃 + 三计数 + pos/version 记账 + Close/Active」
 * 逐字相同，差异只在 payload 解析与内容结构。若各写一份模型就制造三份
 * 重复（违反「复用度」）；若做抽象基类 + virtual ApplyPayload 则引入
 * vtable 间接（违反卡片「渲染路径不增加间接层」的精神）。
 *
 * 最佳形态 = **无虚 Apply 的组合骨架**：本类只提供共享的标量状态与方法
 * （NoteRequested / IsStale / NoteError / NoteApplied / Close / Active /
 * 各计数与 pending 读口）。子类各自实现自己的 ApplyResult，在内部调用
 * 本类这些方法；页控持有具体子类、直接调具体方法，主路径零多态、零回调、
 * 零页控引用、不进入 1MiB 逐行热路径。唯一的 `ClearContent` 虚钩子只用于
 * Close 时清子类内容记录（三个子类 override），不承担请求/渲染分发。
 *
 * 结构门「字段单一所有者」钉住 FOn/FPos/FVersion/FStale/FApplied/FError
 * 不得在骨架与子类/页控之间重复声明；子类字段一律用不同名（如 FContent）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.editor.lsp.requests;

type
  { 共享骨架：只持六个标量，不持任何内容记录、不解析 payload。 }
  TEditorLspOverlayState = class
  private
    FOn: Boolean;
    FPos: Int64;
    FVersion: Int64;
    FStale: Integer;
    FApplied: Integer;
    FError: Integer;
  public
    constructor Create;

    { 请求发出成功后记下 pos/version；失败（LId=0）不记。 }
    procedure NoteRequested(APos, ADocVersion: Int64);

    { 四类陈旧丢弃（caret 移走 / 文档变了 / 结果 pos 不符 / 结果版本不符）。
      命中即计入 stale 并返回 True；调用方据此 Exit。Hover/Signature 用。 }
    function IsStale(const AResult: TEditorLspResult;
      ACaretByte, ACurrentVersion: Int64): Boolean;

    { 版本-only 陈旧丢弃（结果版本不符 / 当前文档版本不符）。
      References 的既有判据只有这两项（它不校验 caret/pos，因为引用列表
      是文档级结果）；单列窄方法以保持语义逐字不变，不给 IsStale 加标志位。 }
    function IsStaleVersionOnly(const AResult: TEditorLspResult;
      ACurrentVersion: Int64): Boolean;

    procedure NoteError;
    procedure NoteApplied;         { 成功显示：开浮层 + 计一次 }
    procedure Activate;            { 只开浮层、不增 applied（References 既有行为） }
    procedure Hide;                { 失败/空内容：关浮层但保留计数 }
    procedure Close;               { 关浮层 + 清内容钩子 + pos/version 复位 }

    function Active: Boolean;
    function StaleCount: Integer;
    function AppliedCount: Integer;
    function ErrorCount: Integer;
    function PendingPos: Int64;
    function PendingVersion: Int64;

  protected
    { 子类在 Close 时清理自己的内容记录；骨架只管标量。 }
    procedure ClearContent; virtual;
  end;

implementation

constructor TEditorLspOverlayState.Create;
begin
  inherited Create;
  { 六标量全部显式初值，不依赖类实例的隐式零初始化（审计 L2#25）。 }
  FOn := False;
  FPos := -1;
  FVersion := -1;
  FStale := 0;
  FApplied := 0;
  FError := 0;
end;

procedure TEditorLspOverlayState.NoteRequested(APos, ADocVersion: Int64);
begin
  FPos := APos;
  FVersion := ADocVersion;
end;

function TEditorLspOverlayState.IsStale(const AResult: TEditorLspResult;
  ACaretByte, ACurrentVersion: Int64): Boolean;
begin
  Result := (AResult.Pos <> FPos) or
    (AResult.DocVersion <> FVersion) or
    (ACaretByte <> FPos) or (ACurrentVersion <> FVersion);
  if Result then
    Inc(FStale);
end;

function TEditorLspOverlayState.IsStaleVersionOnly(
  const AResult: TEditorLspResult; ACurrentVersion: Int64): Boolean;
begin
  Result := (AResult.DocVersion <> FVersion) or
    (ACurrentVersion <> FVersion);
  if Result then
    Inc(FStale);
end;

procedure TEditorLspOverlayState.NoteError;
begin
  Inc(FError);
end;

procedure TEditorLspOverlayState.Activate;
begin
  FOn := True;
end;

procedure TEditorLspOverlayState.NoteApplied;
begin
  FOn := True;
  Inc(FApplied);
end;

procedure TEditorLspOverlayState.Hide;
begin
  FOn := False;
  ClearContent;
end;

procedure TEditorLspOverlayState.Close;
begin
  Hide;
  FPos := -1;
  FVersion := -1;
end;

function TEditorLspOverlayState.Active: Boolean;
begin
  Result := FOn;
end;

function TEditorLspOverlayState.StaleCount: Integer;
begin
  Result := FStale;
end;

function TEditorLspOverlayState.AppliedCount: Integer;
begin
  Result := FApplied;
end;

function TEditorLspOverlayState.ErrorCount: Integer;
begin
  Result := FError;
end;

function TEditorLspOverlayState.PendingPos: Int64;
begin
  Result := FPos;
end;

function TEditorLspOverlayState.PendingVersion: Int64;
begin
  Result := FVersion;
end;

procedure TEditorLspOverlayState.ClearContent;
begin
  { 默认无内容记录；子类 override 清理自己的记录。 }
end;

end.
