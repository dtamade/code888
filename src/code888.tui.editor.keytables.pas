unit code888.tui.editor.keytables;

{**
 * T4.8 — 行命令「扩展 / 回退」两套键表（纯函数、零 IO、零状态）。
 *
 * 为什么独立成单元：键位表是「哪个键起哪个行命令」的纯判定，与
 * `editor.command` 的编辑语义（插入/删除/缩进）正交；抽成纯单元后可独立
 * 门测（矩阵 + 冲突面），并让 `editor.command` 保持 ≤800 行结构门。
 *
 * 三仓对照（AGENTS#3）：codex/opencode/grok-build 的 TUI 编辑面都不做
 * 显式「扩展/回退」双表（其键路由靠终端运行时解析），本表借鉴
 * `code888.tui.editor.command.EditorCommandOf`（单函数打表、返回枚举）的
 * 同形，不抄异语言 API。
 *
 * 键表语义（与 core 输入解析器对齐）：
 *   - ektFallback：legacy SS3 / tmux。core `nextpas.core.tui.input.
 *     ParseSingleByte` 把 Ctrl+Shift+字母 压成同一控制字节（无 Shift 区分），
 *     扩展别名**物理不可达**；7 个行命令全套经 Alt 组合 / 唯一 Ctrl 字母 /
 *     Ctrl+/ 命中，绝不假装扩展键可用。
 *   - ektExtended：kitty CSI-u / xterm modifyOtherKeys 能送出 kmShift+kmCtrl，
 *     扩展别名（Ctrl+Shift+D/K/J/U）与回退键同时有效。
 *
 * 零 FPC RTL：只依赖 `nextpas.core.tui.event`（键类型）与
 * `code888.tui.editor.doc`（TEditorCommand/TEditorKeyTable 底层声明）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.event,
  code888.tui.editor.doc;

{ Ctrl+字母比对（大小写等价：'a' 与 'A' 同判；非字母不命中）。 }
function CtrlLetterIs(ACh: LongWord; ALower: Char): Boolean;

{ 扩展键表：仅 kitty CSI-u / modifyOtherKeys 能送达的 Ctrl+Shift+字母别名。 }
function ExtendedCharCommand(const AEv: TKeyEvent;
  LCtrl, LAlt, LShift: Boolean): TEditorCommand;
{ 回退键表：Alt+方向 / Alt+K/J/U / 唯一 Ctrl 字母 / Ctrl+/。
  任何终端（含 tmux 内 xterm-256color、screen-256color）都能送达。 }
function FallbackCommand(const AEv: TKeyEvent;
  LCtrl, LAlt, LShift: Boolean): TEditorCommand;

{ 主判定：ATable 选表（扩展模式先试扩展表，未命中回落回退表；回退模式
  只用回退表）。两表覆盖同一组 edc* 命令，不产生重复/冲突动作。 }
function EditorCommandOfEx(const AEv: TKeyEvent;
  ATable: TEditorKeyTable): TEditorCommand;
{ 单参兼容重载：语义 = 同时认两种键形（真实 CSI u 事件到得了就命中）。
  生产装配改走 EditorCommandOfEx 按终端能力选表。 }
function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;

implementation

function CtrlLetterIs(ACh: LongWord; ALower: Char): Boolean;
var
  LUp: Char;
begin
  if ALower in ['a'..'z'] then
    LUp := Chr(Ord(ALower) - 32)
  else
    LUp := ALower;
  Result := (ACh = LongWord(Ord(ALower))) or (ACh = LongWord(Ord(LUp)));
end;

function ExtendedCharCommand(const AEv: TKeyEvent;
  LCtrl, LAlt, LShift: Boolean): TEditorCommand;
begin
  Result := edcNone;
  if (AEv.Code <> kcChar) or (not LCtrl) or (not LShift) or LAlt then
    Exit;
  if CtrlLetterIs(AEv.Ch, 'd') then
    Result := edcDuplicateLine
  else if CtrlLetterIs(AEv.Ch, 'k') then
    Result := edcDeleteLine
  else if CtrlLetterIs(AEv.Ch, 'j') then
    Result := edcJoinLine
  else if CtrlLetterIs(AEv.Ch, 'u') then
    Result := edcToggleCase;
end;

function FallbackCommand(const AEv: TKeyEvent;
  LCtrl, LAlt, LShift: Boolean): TEditorCommand;
begin
  Result := edcNone;
  case AEv.Code of
    kcUp:
      if LAlt and (not LCtrl) then
      begin
        if LShift then
          Result := edcDuplicateLine
        else
          Result := edcMoveLineUp;
      end;
    kcDown:
      if LAlt and (not LCtrl) then
      begin
        if LShift then
          Result := edcDuplicateLine
        else
          Result := edcMoveLineDown;
      end;
    kcChar:
      if LCtrl and (not LAlt) and (not LShift) then
      begin
        { 唯一 Ctrl 字母：core 未认领 K（未认领 Ctrl+字母在 core 只会因 <32 被拒） }
        if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteToLineEnd
        { T4.4 注释切换：Ctrl+/ 在多数终端发 0x1F → core 归一为 Ctrl+'_'；
          kitty 等能区分时发 Ctrl+'/'，两形同判。 }
        else if (AEv.Ch = Ord('/')) or (AEv.Ch = Ord('_')) then
          Result := edcToggleComment;
      end
      else if LAlt and (not LCtrl) then
      begin
        if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteLine
        else if CtrlLetterIs(AEv.Ch, 'j') then
          Result := edcJoinLine
        else if CtrlLetterIs(AEv.Ch, 'u') then
          Result := edcToggleCase;
      end;
  else
    begin end;
  end;
end;

function EditorCommandOfEx(const AEv: TKeyEvent;
  ATable: TEditorKeyTable): TEditorCommand;
var
  LCtrl, LAlt, LShift: Boolean;
begin
  LCtrl := kmCtrl in AEv.Modifiers;
  LAlt := kmAlt in AEv.Modifiers;
  LShift := kmShift in AEv.Modifiers;
  if ATable = ektExtended then
  begin
    Result := ExtendedCharCommand(AEv, LCtrl, LAlt, LShift);
    if Result <> edcNone then
      Exit;
  end;
  Result := FallbackCommand(AEv, LCtrl, LAlt, LShift);
end;

function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;
begin
  Result := EditorCommandOfEx(AEv, ektExtended);
end;

end.
