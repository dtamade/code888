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
  { t13q：系统剪贴板写出口（会话 CopyToClipboard → TClipboard）。
    本单元**不持有**剪贴板对象，只知道「该写的时候写一笔」。
    签名逐字对齐会话那两个方法的 `const AText: string`——过程变量类型按
    值/const 分类，形状不一致编译器会直接拒（踩过一次）。 }
  TCopyTextFn = procedure(const AText: string) of object;
  { t13q：瞬态提示窄口（超限拒绝等「为什么没粘上」的场景）。 }
  TStatusNoteFn = procedure(const AText: string) of object;

  TPasteCtl = class
  public
    constructor Create(AState: PTuiState; AEditor: IInputEditor;
      AClosePanel: TClosePanelFn; ACopy: TCopyTextFn;
      ANote: TStatusNoteFn);
    destructor Destroy; override;

    { 编辑器 → composer 状态回同步；slash 菜单亮起时顺手关掉补全面板。 }
    procedure SyncComposer;
    { S19 调试/测试：editor 内容镜像 }
    function EditorContent: string;
    { t13o：清空编辑器并回同步（Esc 的 etComposer 落地端）。清与同步
      **必须成对**——本单元是「写完编辑器一律回同步 composer 态」这条
      约定的执行点，单写编辑器会把镜像留在旧值上。 }
    procedure Clear;
    { 终端粘贴（core bracketed paste 整包 evPaste）：文本进 composer 编辑器。
      R27 更名（原 PasteText）：编辑页在场时由会话路由到编辑页
      （`TEditorPageCtl.PasteText`），本方法只走 composer 端——名字标来源不标
      去处，避免与编辑页粘贴入口同名歧义。 }
    procedure PasteTerminalText(const AText: string);
    { 刀 58：系统剪贴板位图直粘（Ctrl+V） }
    procedure TryPasteClipboardImage;
    { t13q：Ctrl+V 的真身——**先文本、再图片**。键位只有一个，判据也只有
      一个：文本读得到、且不像本地图片路径，就贴文本（编码 agent 里从浏览器
      复制一段文字是最常见的一 paste）；文本为空、或文本本身就是图片路径时，
      落回刀 58 的图片链。超体积上限**拒绝并落提示**，不截断（锚 codex
      clipboard_copy.rs:488-493 的 reject-don't-truncate：截断出来的半段
      文本粘进 composer 比不粘更坏）。 }
    procedure PasteSystemClipboard;
    { t13q：Ctrl+C/Ctrl+X（**仅在编辑器确有选区时**被键路调用，见
      `code888.tui.session.input` 的 `peoCopySelection` 注）。复制走与
      scrollback 选区复制**同一条** TClipboard 出口；剪切 = 复制 + 删除
      选区（core `DeleteSelected` 入撤销栈，一次 Undo 恢复），删完同样
      回同步镜像。 }
    procedure CopySelectionToClipboard;
    procedure CutSelectionToClipboard;

  private
    FState: PTuiState;
    FEditor: IInputEditor;
    FClosePanel: TClosePanelFn;
    FCopy: TCopyTextFn;
    FNote: TStatusNoteFn;

    { t13q：把外部文本贴进编辑器（体积上限判定在此，与 PasteTerminalText 共用）。 }
    procedure PasteExternalText(const AText: string);
  end;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.text.conv,
  code888.version,
  code888.tui.cliptext,
  code888.tui.session.input;

constructor TPasteCtl.Create(AState: PTuiState; AEditor: IInputEditor;
  AClosePanel: TClosePanelFn; ACopy: TCopyTextFn; ANote: TStatusNoteFn);
begin
  inherited Create;
  FState := AState;
  FEditor := AEditor;
  FClosePanel := AClosePanel;
  FCopy := ACopy;
  FNote := ANote;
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

procedure TPasteCtl.PasteTerminalText(const AText: string);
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

{ ── t13q 剪贴板双向 ──────────────────────────────────────────────────── }

procedure TPasteCtl.PasteExternalText(const AText: string);
begin
  if AText = '' then
    Exit;
  { **拒绝**而非截断。截断出来的半段文本粘进 composer 是坏数据：用户以为
    粘全了、其实少了尾巴，比「没粘上」更难发现。锚 codex
    clipboard_copy.rs:488-493（reject, don't truncate）。 }
  if System.Length(AText) > CODE888_TUI_CLIP_PASTE_MAX_BYTES then
  begin
    if FNote <> nil then
      FNote('粘贴超上限（' + IntToStr(CODE888_TUI_CLIP_PASTE_MAX_BYTES div 1024)
        + 'K），已取消');
    Exit;
  end;
  { 与终端粘贴同一条路：core PasteText 是单 undo 操作 + 行数裁剪。 }
  FEditor.PasteText(AText);
  SyncComposer;
  FClosePanel();
end;

procedure TPasteCtl.PasteSystemClipboard;
var
  LText, LPath: string;
begin
  { **先文本、再图片**（grok-build 三段式 `clipboard/mod.rs:842-853` 的
    简化版：读文本 → 按文本形状决定要不要探测图片）。顺序选「文本先」而不
    是 opencode 的「图片先」：编码 agent 里从浏览器/编辑器复制一段文字是最
    常见的粘贴，图片先要白付 2–4 次外部命令失败；而 opencode 的图片路径还
    只认 PNG（比本仓现有链还窄）。

    **为什么不抄 grok 的完整三段式**：它靠 mime 列表判断
    （`image_pasteable_from_types`，广告 `public.file-url` 就算「不是可贴图」）
    与散文启发式（≥4096 字节或 >4 行就不必起子进程）。本仓的外部命令链拿不到
    mime 列表，只能退化到「文本本身像不像一条本地图片路径」——这条判据本仓
    **已经有了**（`SessionViewLooksLikeImagePath`，刀 57 为终端粘贴建的），
    直接复用。散文启发式那一层对本仓价值不大（composer 最多 6 行），不做。 }
  LText := ReadClipboardText;
  if (LText <> '') and (not SessionViewLooksLikeImagePath(LText, LPath)) then
  begin
    PasteExternalText(LText);
    Exit;
  end;
  { 文本为空、或文本本身就是一条图片路径 → 落刀 58 的图片链。 }
  TryPasteClipboardImage;
end;

procedure TPasteCtl.CopySelectionToClipboard;
begin
  if (FCopy = nil) or (not FEditor.HasSelection) then
    Exit;
  FCopy(string(FEditor.SelectedText));
end;

procedure TPasteCtl.CutSelectionToClipboard;
begin
  if (FCopy = nil) or (not FEditor.HasSelection) then
    Exit;
  FCopy(string(FEditor.SelectedText));
  { core DeleteSelected 把删除入撤销栈（单步 Undo 恢复）；删完必须回同步
    镜像，否则「镜像有字、编辑器没有」这条分家又会出现。 }
  FEditor.DeleteSelected;
  SyncComposer;
  FClosePanel();
end;

end.
