unit code888.tui.editor.navkey;

{**
 * T4.6 — 编辑器导航前缀键判据（纯函数、零状态、零 IO）。
 *
 * 把「哪个键起什么导航动作」从 `TEditorPageCtl.KeyOp` 里抽成一张可测的
 * 判定表；页控只持 `TEditorNavPending` 一拍状态并消费 `out` 参数，不再在
 * 键路里散落 `Ord('"')`/`kmCtrl` 分支。
 *
 * 键表（编辑页在场时生效；前缀键必须在 `TEditorFile.KeyOp` 之前拦截——
 * `"`/`'` 是 E6-A 自动配对触发字符，落到下层会被吞掉）：
 *   `"` + [a-z]      → 命名寄存器（读/写由调用方按选区/动作定）
 *   `m`  + [a-z]     → 置 mark
 *   `'`  + [a-z]     → 跳 mark
 *   Ctrl+O            → jumplist 后退
 *   Ctrl+I            → jumplist 前进
 *   `g`  + `'` + [a-z] 不在本期（避免三段前缀态机）
 *
 * 三仓对照（AGENTS#3）：三仓 TUI 无 Vim 前缀键语义可借；本表借鉴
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
    naPendingCancel);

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

  if not IsPlain(AEv) then
    Exit;
  case LCh of
    Ord('"'):
    begin
      Result.Action := naArmRegister;
      Result.Pending := npRegister;
    end;
    Ord('m'):
    begin
      Result.Action := naArmMarkSet;
      Result.Pending := npMarkSet;
    end;
    Ord(''''):
    begin
      Result.Action := naArmMarkJump;
      Result.Pending := npMarkJump;
    end;
  else
    Result.Action := naNone;
  end;
end;

function EditorNavPendingNote(APending: TEditorNavPending): string;
begin
  case APending of
    npRegister: Result := '寄存器 a-z';
    npMarkSet: Result := '置 mark a-z';
    npMarkJump: Result := '跳 mark a-z';
  else
    Result := '';
  end;
end;

end.
