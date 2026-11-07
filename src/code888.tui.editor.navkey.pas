unit code888.tui.editor.navkey;

{**
 * T4.6 — 编辑器导航前缀键判据（纯函数、零状态、零 IO）。
 *
 * 把「哪个键起什么导航动作」从 `TEditorPageCtl.KeyOp` 里抽成一张可测的
 * 判定表；页控只持 `TEditorNavPending` 一拍状态并消费 `out` 参数。
 *
 * **modeless 键表裁决（重要）**：本编辑器是**无模态**的，普通可打印字符
 * `"` / `'` / `m` 在正文里极常见（Pascal 字符串、英文单词…）。若照搬 Vim
 * 把这些字符做成前缀键，每敲一个 `m` 都会吞掉下一个字母 —— 首轮实测
 * 直接把 1MiB typing 探针打红（`typed=102`，`m` 后 `n` 被当成 mark 槽）。
 * 故改用 **Alt+字母前缀**（Alt 不产生可打印字符、不与正文输入冲突，也不与
 * 既有 Ctrl+F/H/G 栏快捷键、Ctrl+O/I 会话位相撞）：
 *   Alt+R + [a-z]     → 命名寄存器（有选区写 / 无选区粘贴）
 *   Alt+M + [a-z]     → 置 mark
 *   Alt+G + [a-z]     → 跳 mark
 *   Ctrl+O            → jumplist 后退
 *   Ctrl+I            → jumplist 前进
 * 前缀键必须在 `TEditorFile.KeyOp` 之前拦截（否则 E6-A 自动配对会吞引号，
 * 不过改用 Alt 后此风险已消除）。
 *
 * 三仓对照（AGENTS#3）：三仓 TUI 无 Vim 前缀键语义可借（modeless 输入面
 * 不会让普通字母变成命令前缀）；本表借鉴
 * `code888.tui.editor.command.EditorCommandOf`（单函数打表、返回枚举 + out
 * 参数）的同形，不引入第二套键表框架。
 *
 * 零 FPC RTL：只依赖 `nextpas.core.tui.event`（键类型）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.event;

type
  { 一拍前缀态：等什么。 }
  TEditorNavPending = (npNone, npRegister, npMarkSet, npMarkJump);

  { 判定结果动作。 }
  TEditorNavAction = (naNone, naArmRegister, naArmMarkSet, naArmMarkJump,
    naJumpBack, naJumpForward, naRegister, naMarkSet, naMarkJump,
    naPendingCancel,
    { T6.3 L4b：LSP 跳转（末位追加，既有序号不动）。Alt+D 定义、
      Alt+F 引用——沿用本单元「Alt+字母前缀」约定，不夺普通可打印字符。 }
    naLspDefinition, naLspReferences,
    { T6.3 L7b：Alt+O 打开大纲（末位追加，既有序号不动）。 }
    naLspOutline,
    { T6.3 L5b：Alt+E 重命名预览（末位追加）。 }
    naLspRename,
    { T6.3 L6b：Alt+A code action 选单、Alt+Shift+F 格式化（末位追加）。 }
    naLspCodeAction, naLspFormat);

  TEditorNavKeyResult = record
    Action: TEditorNavAction;
    Slot: AnsiChar;              { naRegister/naMarkSet/naMarkJump 的槽，其余 #0 }
    Pending: TEditorNavPending;  { 本键之后的待决态 }
  end;

{ 单键判定（纯函数）。APending = 进入本键前的待决态。
  待决态下：字母 → 完成动作并归零；Esc → 取消（naPendingCancel）；
  其它键 → 取消且**不吞键**（Action=naNone，调用方应把该键交回正常键路）。 }
function EditorNavKey(const AEv: TKeyEvent;
  APending: TEditorNavPending): TEditorNavKeyResult;

{ 待决态的页脚提示（纯函数；'' = 无待决）。 }
function EditorNavPendingNote(APending: TEditorNavPending): string;

implementation

function IsPlain(AEv: TKeyEvent): Boolean;
begin
  Result := (AEv.Code = kcChar) and (not (kmCtrl in AEv.Modifiers)) and
    (not (kmAlt in AEv.Modifiers)) and (not (kmShift in AEv.Modifiers));
end;

function IsAltOnly(AEv: TKeyEvent): Boolean;
begin
  Result := (AEv.Code = kcChar) and (kmAlt in AEv.Modifiers) and
    (not (kmCtrl in AEv.Modifiers)) and (not (kmShift in AEv.Modifiers));
end;

function IsLetterCh(ACh: LongWord): Boolean; inline;
begin
  Result := ((ACh >= Ord('a')) and (ACh <= Ord('z'))) or
    ((ACh >= Ord('A')) and (ACh <= Ord('Z')));
end;

function EditorNavKey(const AEv: TKeyEvent;
  APending: TEditorNavPending): TEditorNavKeyResult;
var
  LCh: LongWord;
  LSlot: AnsiChar;
begin
  Result.Action := naNone;
  Result.Slot := #0;
  Result.Pending := npNone;
  LCh := AEv.Ch;

  { 待决态优先：第二键只认 a-z/A-Z；Esc 取消；其余解臂并交回键路。 }
  if APending <> npNone then
  begin
    if (AEv.Code = kcEsc) and (AEv.Modifiers = []) then
    begin
      Result.Action := naPendingCancel;
      Exit;
    end;
    if IsPlain(AEv) and IsLetterCh(LCh) then
    begin
      LSlot := AnsiChar(LCh);
      if (LSlot >= 'A') and (LSlot <= 'Z') then
        LSlot := AnsiChar(Ord(LSlot) + 32);
      Result.Slot := LSlot;
      case APending of
        npRegister: Result.Action := naRegister;
        npMarkSet: Result.Action := naMarkSet;
        npMarkJump: Result.Action := naMarkJump;
      else
        Result.Action := naNone;
      end;
      Exit;
    end;
    { 非字母：解臂，本键不吞（调用方继续正常键路） }
    Result.Action := naNone;
    Exit;
  end;

  { Ctrl+O / Ctrl+I：大小写等价（core 的 Ctrl 字母归一为小写，kitty 可发大写）。
    kmShift 不参与（Ctrl+Shift+O 不是本卡动作，留给未来）。 }
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
    (not (kmAlt in AEv.Modifiers)) and (not (kmShift in AEv.Modifiers)) then
  begin
    if (LCh = Ord('o')) or (LCh = Ord('O')) then
    begin
      Result.Action := naJumpBack;
      Exit;
    end;
    if (LCh = Ord('i')) or (LCh = Ord('I')) then
    begin
      Result.Action := naJumpForward;
      Exit;
    end;
  end;

  { Alt+Shift+F：格式化（Alt+Shift 组合，与 Alt-only 前缀区分）。 }
  if (AEv.Code = kcChar) and (kmAlt in AEv.Modifiers) and
    (kmShift in AEv.Modifiers) and
    ((AEv.Ch = Ord('f')) or (AEv.Ch = Ord('F'))) then
  begin
    Result.Action := naLspFormat;
    Exit;
  end;

  { Alt+字母前缀（modeless 安全：不夺普通可打印字符） }
  if not IsAltOnly(AEv) then
    Exit;
  case LCh of
    Ord('r'), Ord('R'):
    begin
      Result.Action := naArmRegister;
      Result.Pending := npRegister;
    end;
    Ord('m'), Ord('M'):
    begin
      Result.Action := naArmMarkSet;
      Result.Pending := npMarkSet;
    end;
    Ord('g'), Ord('G'):
    begin
      Result.Action := naArmMarkJump;
      Result.Pending := npMarkJump;
    end;
    Ord('d'), Ord('D'):
      Result.Action := naLspDefinition;
    Ord('f'), Ord('F'):
      Result.Action := naLspReferences;
    Ord('o'), Ord('O'):
      Result.Action := naLspOutline;
    Ord('e'), Ord('E'):
      Result.Action := naLspRename;
    Ord('a'), Ord('A'):
      Result.Action := naLspCodeAction;
  else
    Result.Action := naNone;
  end;
end;

function EditorNavPendingNote(APending: TEditorNavPending): string;
begin
  case APending of
    npRegister: Result := '寄存器 a-z（Alt+R）';
    npMarkSet: Result := '置 mark a-z（Alt+M）';
    npMarkJump: Result := '跳 mark a-z（Alt+G）';
  else
    Result := '';
  end;
end;

end.
