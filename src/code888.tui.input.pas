unit code888.tui.input;

{**
 * M13 S8 — 终端事件 → TTuiAction 桥（纯函数，无 IO）。
 *
 * 键位映射集中在本单元：改键位只动这里，session/loop 不受影响。
 * kcChar（UCS-4）转 UTF-8 文本交给 dispatch（taTypeChar）。
 *
 * G15：TuiUcsToUtf8 保留（core text.utf8.UTF8EncodeToStr 非等价：
 * 非法码点 core 返 ''、本函数返 '?' fail-closed，语义不同故不委托；
 * 书面保留见 docs/tui/forwarding-ruling.md G15-3，反哺队列 GQ5）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.event,
  code888.tui.port;

type
  { 桥结果：action + 携带值（滚动量/文本） }
  TTuiInputMap = record
    Action: TTuiAction;
    Arg: Int64;
    ArgStr: string;
    Handled: Boolean;
  end;

{ 单键事件 → 动作映射。Unicode 字符返回 taTypeChar + UTF-8 串。 }
function TuiMapKey(const AKey: TKeyEvent; AViewHeight: Integer): TTuiInputMap;

{ UCS-4 码点 → UTF-8（taTypeChar 载荷） }
function TuiUcsToUtf8(ACp: LongWord): string;

implementation

function TuiUcsToUtf8(ACp: LongWord): string;
begin
  Result := '';
  if ACp > $10FFFF then
    Exit('?');
  if ACp < $80 then
    Result := Chr(ACp)
  else if ACp < $800 then
    Result := Chr($C0 or (ACp shr 6)) + Chr($80 or (ACp and $3F))
  else if ACp < $10000 then
  begin
    if (ACp >= $D800) and (ACp <= $DFFF) then
      Result := '?'    { 孤代理：替换 }
    else
      Result := Chr($E0 or (ACp shr 12)) +
        Chr($80 or ((ACp shr 6) and $3F)) + Chr($80 or (ACp and $3F));
  end
  else
    Result := Chr($F0 or (ACp shr 18)) +
      Chr($80 or ((ACp shr 12) and $3F)) +
      Chr($80 or ((ACp shr 6) and $3F)) + Chr($80 or (ACp and $3F));
end;

function TuiMapKey(const AKey: TKeyEvent; AViewHeight: Integer): TTuiInputMap;
begin
  Result := Default(TTuiInputMap);
  Result.Handled := True;
  case AKey.Code of
    kcChar:
      begin
        { S32+: Ctrl+C/M 双来源兼容——core 字节解析把 0x03/0x0D 映射成
          Ch='c'/'m'+kmCtrl（见 core ParseSingleByte），直构事件可能用
          原始控制字节 Ch=3/13；两种都得命中（此前判 Ch=3 使真实链路
          Ctrl+C 全盘失效） }
        if (kmCtrl in AKey.Modifiers) and
          ((AKey.Ch = 3) or (AKey.Ch = Ord('c'))) then
          Result.Action := taCancel          { Ctrl+C：取消/中断 }
        else if (kmCtrl in AKey.Modifiers) and
          ((AKey.Ch = Ord('m')) or (AKey.Ch = 13)) then
          Result.Action := taEnter
        else if (kmCtrl in AKey.Modifiers) and (AKey.Ch = Ord('l')) then
          Result.Action := taScrollBottom
        { S33b：Ctrl+字母 其余组合（Ctrl+Z undo / Ctrl+A 全选 / Ctrl+C 复制 /
          Ctrl+X 剪切 / Ctrl+V 粘贴 / Ctrl+Y redo…）让位 core IInputEditor
          HandleKey——TUI 不劫持编辑器快捷键（0x00-0x1F 控制字节由 core 解析
          成 Ch+kmCtrl） }
        else if (kmCtrl in AKey.Modifiers) and (AKey.Ch >= 32) then
          Result.Handled := False
        else
        begin
          Result.Action := taTypeChar;
          Result.ArgStr := TuiUcsToUtf8(AKey.Ch);
        end;
      end;
    kcEnter:
      Result.Action := taEnter;
    kcEsc:
      Result.Action := taEscape;
    kcBackspace:
      if kmCtrl in AKey.Modifiers then
        Result.Handled := False   { Ctrl+Backspace：让位 core IInputEditor 词删除 }
      else
        Result.Action := taBackspace;
    kcDelete:
      Result.Handled := False;    { Delete 键：让位 core IInputEditor DeleteForward }
    kcLeft:
      { Ctrl/Shift+←：让位 core IInputEditor 词移动/选区（S39 修 loop 快速
        路径——此前一律 taComposerMove 单格移动，真终端 Ctrl+← 词移动不可达） }
      if (kmCtrl in AKey.Modifiers) or (kmShift in AKey.Modifiers) then
        Result.Handled := False
      else
      begin
        Result.Action := taComposerMove;
        Result.Arg := -1;
      end;
    kcRight:
      if (kmCtrl in AKey.Modifiers) or (kmShift in AKey.Modifiers) then
        Result.Handled := False
      else
      begin
        Result.Action := taComposerMove;
        Result.Arg := 1;
      end;
    kcUp:
      begin
        { S40：↑ 一律让位 ApplyEvent —— 多行 composer 落到编辑器光标移动；
          空 composer/非编辑语境由 ApplyEvent 语境分支回落消息滚动（S38 语义），
          Alt+↑ 根级树导航（S39）。此前快速路径把 ↑↓ 全吞成 taScrollBy，
          多行输入无法在真终端点上行移动光标。 }
        Result.Handled := False;
      end;
    kcDown:
      { S40：同上，一律让位 ApplyEvent（多行 composer 光标 / 滚动语境） }
      Result.Handled := False;
    kcHome:
      { S38+3/S39：Ctrl+Home 全局滚顶保留；无修饰 Home 让位 editor 行首
        （bash 惯例）——此前 TuiMapKey 一律 taScrollTop，真终端快速路径
        把 Home 截走，ApplyEvent 内的让位逻辑根本走不到 }
      if kmCtrl in AKey.Modifiers then
        Result.Action := taScrollTop
      else
        Result.Handled := False;
    kcEnd:
      if kmCtrl in AKey.Modifiers then
        Result.Action := taScrollBottom
      else
        Result.Handled := False;
    kcTab:
      Result.Action := taSubviewNext;
    kcPageUp:
      begin
        Result.Action := taScrollBy;
        if AViewHeight < 1 then
          Result.Arg := -10
        else
          Result.Arg := -AViewHeight;
      end;
    kcPageDown:
      begin
        Result.Action := taScrollBy;
        if AViewHeight < 1 then
          Result.Arg := 10
        else
          Result.Arg := AViewHeight;
      end;
    else
      Result.Handled := False;
  end;
  { S27 修复：elk 分支命中即置 Handled——此前恒 False，导致非编辑键
    （Enter/Esc/Tab/方向/翻页）在 ApplyEvent 整体被丢弃（真终端冒烟暴露） }
  Result.Handled := Result.Action <> taNone;
end;

end.