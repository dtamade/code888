unit code888.tui.scrollback;

{**
 * 虚拟 scrollback 编排（M13 S4）— 兼容转发壳。
 * Model 本体见 code888.tui.scrollback.model（单向分层：model 不引 render）。
 * 本单元仅保留 TScrollbackModel 别名供存量引用；新代码直用 model 单元。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.scrollback.model;

type
  TScrollbackModel = code888.tui.scrollback.model.TScrollbackModel;

implementation

end.
