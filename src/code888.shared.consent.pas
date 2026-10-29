unit code888.shared.consent;

{**
 * 审批同意门纯函数共享单源（T-51b）。
 *
 * `ConsentLegible` / `ConsentCanAccept` 原寄居 workspace.permission；TUI 审批
 * 视图 `tui.session.view.approval` 需要同一判据，但不应把整个 permission 裁决
 * 单元拉进 TUI。T-51b 将两函数下沉本底座单元，permission 保留同名一行转发
 * （公开面零变化、既有门测不动），approval 直取本单元。
 *
 * 纯函数，无 IO。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

{ consent 可读性门：标题 ≤78 列 / 正文 ≤2000B 且 ≤12 行 / 正文非空。
  列数按字节近似（UTF-8 高估即更严，fail-closed）；空标题拒。 }
function ConsentLegible(const ATitle, ABody: string): Boolean;

{ consent 可接受门：allowed / need_confirm / legible_painted 三与门。
  对照 grok-build pager consent.rs can_accept（legible 才可接受）。 }
function ConsentCanAccept(AAllowed, ANeedConfirm, ALegiblePainted: Boolean): Boolean;

implementation

uses
  nextpas.core.text.conv;

function ConsentLegible(const ATitle, ABody: string): Boolean;
var
  I, Rows: Integer;
  T: string;
begin
  T := Trim(ATitle);
  if (T = '') or (Length(T) > 78) then
    Exit(False);
  if Length(ABody) > 2000 then
    Exit(False);
  if Trim(ABody) = '' then
    Exit(False);
  Rows := 1;
  for I := 1 to Length(ABody) do
    if ABody[I] = #10 then
      Inc(Rows);
  Result := Rows <= 12;
end;

function ConsentCanAccept(AAllowed, ANeedConfirm, ALegiblePainted: Boolean): Boolean;
begin
  Result := AAllowed and ANeedConfirm and ALegiblePainted;
end;

end.
