unit code888.tui.scrollback.compat;

{**
 * Scrollback 兼容垫片（t11 单源收敛）：旧公开面一版 deprecated 转发。
 * 单源为 code888.tui.scrollback.projection；新代码直用 projection，
 * 本单元仅供存量调用方（tree/test 外）过渡。
 * T4 去向：删除，REMOVAL_IN 0.2.0（见 docs/tui/view-ruling.md COMPAT 删版号节）。
 * 零拷贝：const/var 透传（串引用+1），无堆分配；异常路径无资源需终结。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.protocol,
  code888.session,
  code888.tui.scrollback.types;

{ 迁移指引：ProjectMessage/MessageBlockCount/StatusGlyph/StatusIsChanged
  改用 code888.tui.scrollback.projection 同名函数；本单元一版转发后移除
  （T4 去向：删除，REMOVAL_IN 0.2.0）。 }
procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string); deprecated 'use code888.tui.scrollback.projection.ProjectMessage (REMOVAL_IN 0.2.0)';
function MessageBlockCount(const AMsg: TMessage): Integer;
  deprecated 'use code888.tui.scrollback.projection.MessageBlockCount (REMOVAL_IN 0.2.0)';
function StatusGlyph(const AKind: string): Char;
  deprecated 'use code888.tui.scrollback.projection.StatusGlyph (REMOVAL_IN 0.2.0)';
function StatusIsChanged(const AKind: string): Boolean;
  deprecated 'use code888.tui.scrollback.projection.StatusIsChanged (REMOVAL_IN 0.2.0)';

implementation

uses
  code888.tui.scrollback.projection;

procedure ProjectMessage(const ASnap: TSessionSnapshot; AIndex: Integer;
  AWrapWidth: Integer;
  var ABlocks: TScrollbackBlockArray; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string);
begin
  code888.tui.scrollback.projection.ProjectMessage(ASnap, AIndex, AWrapWidth,
    ABlocks, ACount, AShowAfford, AFoldKeys);
end;

function MessageBlockCount(const AMsg: TMessage): Integer;
begin
  Result := code888.tui.scrollback.projection.MessageBlockCount(AMsg);
end;

function StatusGlyph(const AKind: string): Char;
begin
  Result := code888.tui.scrollback.projection.StatusGlyph(AKind);
end;

function StatusIsChanged(const AKind: string): Boolean;
begin
  Result := code888.tui.scrollback.projection.StatusIsChanged(AKind);
end;

end.
