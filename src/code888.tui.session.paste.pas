{ S45h —— 输入域回写编排（组合面）：编辑器 → composer 状态回同步 +
  终端粘贴 + 系统剪贴板位图直粘。

  归属：从 `code888.tui.session` 搬出的**输入域回写**面（原拆分方案表
    刀 6 的 L 簇）。三条粘贴/回同步路径的共同收口在
    `SyncComposer` + `ClosePanel` 两步：写完编辑器一律回同步 composer 态、
    一律静默关掉补全面板（外源粘贴不是打字，补全候选无刷新意义）。

  持有什么：**什么都不持**。编辑器是 `IInputEditor` 接口（引用语义，借用
    不转移所有权），composer 态在 reducer（`FState`，按字段地址借——回同步
    是 `var` 写面）。
  不持有什么：补全面板的关闭动作（completion 单元自持，经窄口注入一个
    无参过程——本单元不持有面板状态，只知道「该关的时候叫一声」）。

  纯度：图片占位符判据（LooksLikeImagePath / MaxImageBytes /
    NextPlaceholderNo / ImagePlaceholder / ImageMimeOfBytes / ImageExtOfMime）
    与剪贴板位图读取（ReadClipboardImage）全在 `code888.tui.session.view.image`
    的纯面；composer 态回同步决策在 `code888.tui.session.input`。本单元只
    做文件系统副作用与编辑器调用。
}
unit code888.tui.session.paste;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.widget.input_editor,
  code888.tui.app,
  code888.tui.session.view.image;

type
  PTuiState = ^TTuiState;
  { 面板收口窄口（补全面板关闭；无参过程＝「该关的时候叫一声」）。 }
  TClosePanelFn = procedure of object;

  TPasteCtl = class
  public
    constructor Create(AState: PTuiState; AEditor: IInputEditor;
      AClosePanel: TClosePanelFn);
    destructor Destroy; override;

    { 编辑器 → composer 状态回同步；slash 菜单亮起时顺手关掉补全面板。 }
    procedure SyncComposer;
    { S19 调试/测试：editor 内容镜像 }
    function EditorContent: string;
    { t13o：清空编辑器并回同步（Esc 的 etComposer 落地端）。清与同步
      **必须成对**——本单元是「写完编辑器一律回同步 composer 态」这条
      约定的执行点，单写编辑器会把镜像留在旧值上。 }
    procedure Clear;
    { 终端粘贴（core bracketed paste 整包 evPaste）：文本进 composer 编辑器 }
    procedure PasteText(const AText: string);
    { 刀 58：系统剪贴板位图直粘（Ctrl+V） }
    procedure TryPasteClipboardImage;

  private
    FState: PTuiState;
    FEditor: IInputEditor;
    FClosePanel: TClosePanelFn;
  end;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.text.conv,
  code888.tui.session.input;

constructor TPasteCtl.Create(AState: PTuiState; AEditor: IInputEditor;
  AClosePanel: TClosePanelFn);
begin
  inherited Create;
  FState := AState;
  FEditor := AEditor;
  FClosePanel := AClosePanel;
end;

destructor TPasteCtl.Destroy;
begin
  inherited Destroy;
end;

procedure TPasteCtl.SyncComposer;
var
  LSlash: Boolean;
begin
  SessionInputSyncComposer(FEditor, FState^, LSlash);
  if LSlash then
    FClosePanel();   { S33：slash 菜单与补全面板互斥 }
end;

function TPasteCtl.EditorContent: string;
begin
  Result := FEditor.Content;
end;

procedure TPasteCtl.Clear;
begin
  FEditor.Clear;
  SyncComposer;
end;

procedure TPasteCtl.PasteText(const AText: string);
var
  LPath: string;
  LNext: Integer;
begin
  { core PasteText：单 undo 操作 + 行数裁剪；外源粘贴非打字，
    补全面板无刷新意义——静默关闭（同 S33 提交语义） }
  { 刀 57：整段粘贴为本地图片路径 → `[Image #N: path]` 占位符插入
    （锚 grok try_read_image_from_path）；存在性/大小校验 fail-soft，
    非图/不存在/超限按普通文本粘贴。序号 = composer 现有占位符数 + 1 }
  if SessionViewLooksLikeImagePath(AText, LPath)
     and FileExists(LPath)
     and (FileSize(LPath) <= SessionViewMaxImageBytes) then
  begin
    { 序号单源见 session.view（NextPlaceholderNo 纯面：现有占位+1）。 }
    LNext := SessionViewNextPlaceholderNo(EditorContent);
    FEditor.PasteText(SessionViewImagePlaceholder(LPath, LNext));
  end
  else
    FEditor.PasteText(AText);
  SyncComposer;
  FClosePanel();
end;

{ 刀 58：Ctrl+V 系统剪贴板位图 → 临时文件 → `[Image #N: path]` 占位符。
  链路：ReadClipboardImageBytes（外部工具回退链/门测注入）→ 魔数判定 mime
  → GetTempDir/code888-paste/paste-N.ext（首空槽，不覆盖）→ 占位符插入。
  无图/非图/超限/落盘失败一律静默（锚 codex clipboard_paste.rs——
  剪贴板无图空失败，不抛不重试；超限提前拒，避免占位符发送时才被剥） }
procedure TPasteCtl.TryPasteClipboardImage;
const
  kPasteDir = 'code888-paste';
var
  LBytes: TBytes;
  LMime, LExt, LDir, LPath: string;
  LN, LNext: Integer;
begin
  LBytes := SessionViewReadClipboardImage;
  if System.Length(LBytes) = 0 then
    Exit;
  if Int64(System.Length(LBytes)) > SessionViewMaxImageBytes then
    Exit;
  LMime := SessionViewImageMimeOfBytes(LBytes);
  if LMime = '' then
    Exit;
  { 扩展名映射单源见 session.view（ImageExtOfMime 纯映射）。 }
  LExt := SessionViewImageExtOfMime(LMime);
  try
    LDir := PathJoin2(GetTempDir, kPasteDir);
    if not Exists(LDir) then
      MkdirAll(LDir);
    LN := 1;
    while Exists(PathJoin2(LDir, 'paste-' + IntToStr(LN) + LExt)) do
      Inc(LN);
    LPath := PathJoin2(LDir, 'paste-' + IntToStr(LN) + LExt);
    WriteFile(LPath, LBytes);
  except
    on E: ECore do
      Exit;   { 目录/落盘故障 fail-soft：无占位符、无异常上抛 }
  end;
  { 序号单源见 session.view（NextPlaceholderNo 纯面；同刀 57 路径语义）。 }
  LNext := SessionViewNextPlaceholderNo(EditorContent);
  FEditor.PasteText(SessionViewImagePlaceholder(LPath, LNext));
  SyncComposer;
  FClosePanel();
end;

end.
