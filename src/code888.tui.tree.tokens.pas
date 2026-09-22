unit code888.tui.tree.tokens;

{**
 * 请求树 token 紧凑串薄包装（单源见 code888.shared.tokens；S42 half-up 口径不变）。
 * 保留既有调用面，tui.tree 与外部测试经此转调共享单元。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.shared.tokens;

{ token 紧凑展示（对齐 codex helpers.rs：≥1000 就近舍入 half-up，分级 K/M/B/T；
  999999 → '1000K' 属预期进位；负值钳 0） }
function FormatTokensCompact(const AValue: Int64): string;

implementation

{ 薄包装转调共享单源，无第二套舍入/阈值逻辑 }
function FormatTokensCompact(const AValue: Int64): string;
begin
  Result := code888.shared.tokens.FormatTokensCompact(AValue);
end;

end.
