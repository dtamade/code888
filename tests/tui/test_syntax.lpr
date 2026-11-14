program test_syntax;

{ M13 S17a — 语法引擎门测：围栏/工具检测 + 各语言 token 流。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.bench.memtrack,
  nextpas.core.text.conv,
  nextpas.core.tui.langspec,
  nextpas.core.tui.widget.syntax,
  code888.tui.syntax;

var
  T: TTestSuite;

{ 围栏检测 }
procedure TestFence;
begin
  CheckTrue(DetectFenceLanguage('```python') = lgPython, 'py fence');
  CheckTrue(DetectFenceLanguage('```bash') = lgShell, 'bash fence');
  CheckTrue(DetectFenceLanguage('```sh') = lgShell, 'sh fence');
  CheckTrue(DetectFenceLanguage('```json') = lgJSON, 'json fence');
  CheckTrue(DetectFenceLanguage('```diff') = lgDiff, 'diff fence');
  CheckTrue(DetectFenceLanguage('```patch') = lgDiff, 'patch fence');
  CheckTrue(DetectFenceLanguage('```markdown') = lgMarkdown, 'markdown fence');
  CheckTrue(DetectFenceLanguage('```md') = lgMarkdown, 'md fence');
  CheckTrue(DetectFenceLanguage('```pascal') = lgPascal, 'pascal fence');
  CheckTrue(DetectFenceLanguage('```toml') = lgToml, 'toml fence');
  CheckTrue(DetectFenceLanguage('no fence here') = lgNone, 'no fence');
  CheckTrue(DetectFenceLanguage('') = lgNone, 'empty');
  CheckTrue(DetectFenceLanguage('```') = lgNone, 'bare fence');
end;

{ E3-T8 F14①：围栏行可见化 token——标记 tkOperator / 语言名 tkType /
  尾注 tkText；闭围栏退化为单标记 token。标记判定单源 = IsFenceMarkerLineP
  （零分配 P 面；DetectFenceLanguage 与编辑器逐行判定同用）。 }
procedure TestFenceLineTokens;
var
  F: TTuiTokenArray;
  LBuf: array[0..15] of TTuiTokenSpan;
  LNeed: Integer;
  S0, S1: TMemoryStats;
  I: Integer;
begin
  CheckTrue(IsFenceMarkerLineP(PAnsiChar('```bash'), 7), 'marker: bare');
  CheckTrue(IsFenceMarkerLineP(PAnsiChar('  ```py'), 7), 'marker: indented');
  CheckFalse(IsFenceMarkerLineP(PAnsiChar('``'), 2), 'marker: two ticks');
  CheckFalse(IsFenceMarkerLineP(PAnsiChar('x```'), 4), 'marker: not at start');
  CheckFalse(IsFenceMarkerLineP(nil, 0), 'marker: nil');
  CheckTrue(LangName(lgFenceLine) = '', 'fence line has no display lang name');

  F := TokenizeLine('```bash', lgFenceLine);
  CheckEqual(Int64(2), Int64(System.Length(F)), 'fence line: marker + lang');
  CheckTrue(F[0].Kind = tkOperator, 'marker operator');
  CheckEqual(Int64(0), Int64(F[0].ByteFrom), 'marker from 0');
  CheckEqual(Int64(3), Int64(F[0].ByteLen), 'marker len 3');
  CheckTrue(F[1].Kind = tkType, 'lang type');
  CheckEqual(Int64(3), Int64(F[1].ByteFrom), 'lang from 3');
  CheckEqual(Int64(4), Int64(F[1].ByteLen), 'lang len 4');

  F := TokenizeLine('  ```python', lgFenceLine);
  CheckEqual(Int64(2), Int64(System.Length(F)), 'indented fence: two tokens');
  CheckEqual(Int64(2), Int64(F[0].ByteFrom), 'indented marker from');
  CheckTrue(F[1].Kind = tkType, 'indented lang type');

  F := TokenizeLine('```', lgFenceLine);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'closing fence: marker only');
  CheckTrue(F[0].Kind = tkOperator, 'closing marker operator');

  F := TokenizeLine('```bash extra', lgFenceLine);
  CheckEqual(Int64(3), Int64(System.Length(F)), 'fence note: three tokens');
  CheckTrue(F[2].Kind = tkText, 'trailing note text');
  CheckEqual(Int64(7), Int64(F[2].ByteFrom), 'trailing note from');

  { Into 面：Needed/写入数与字符串面一致；整轮零堆分配（渲染热路径）。 }
  LNeed := -1;
  CheckEqual(Int64(2), Int64(TokenizeLineInto(PAnsiChar('```bash'), 7,
    lgFenceLine, @LBuf[0], 16, LNeed)), 'into: written');
  CheckEqual(Int64(2), Int64(LNeed), 'into: needed');
  LNeed := -1;
  CheckEqual(Int64(1), Int64(TokenizeLineInto(PAnsiChar('```bash'), 7,
    lgFenceLine, @LBuf[0], 1, LNeed)), 'into small cap: written');
  CheckEqual(Int64(2), Int64(LNeed), 'into small cap: needed intact');

  TokenizeLineInto(PAnsiChar('```bash'), 7, lgFenceLine, @LBuf[0], 16, LNeed);
  CheckTrue(TryEnableGlobalMemoryTracking, 'fence into: memtrack installed');
  ResetGlobalMemoryTracker;
  S0 := GetGlobalMemoryStats;
  for I := 1 to 100 do
    TokenizeLineInto(PAnsiChar('```bash'), 7, lgFenceLine, @LBuf[0], 16, LNeed);
  S1 := GetGlobalMemoryStats;
  CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
    'fence line token into: zero heap allocations');
end;

{ 工具/文件名检测 }
procedure TestToolDetect;begin
  CheckTrue(DetectLanguageByTool('bash', '') = lgShell, 'bash tool');
  CheckTrue(DetectLanguageByTool('read', 'a.json') = lgJSON, 'read json');
  CheckTrue(DetectLanguageByTool('write', 'x.pas') = lgPascal, 'write pascal');
  CheckTrue(DetectLanguageByTool('edit', 'y.py') = lgPython, 'edit python');
  CheckTrue(DetectLanguageByTool('read', 's.sh') = lgShell, 'read shell');
  CheckTrue(DetectLanguageByTool('write', 'c.toml') = lgToml, 'write toml');
  CheckTrue(DetectLanguageByTool('read', 'README.md') = lgMarkdown, 'read md');
  CheckTrue(DetectLanguageByTool('write', 'notes.markdown') = lgMarkdown,
    'write markdown');
  CheckTrue(DetectLanguageByTool('read', 'fix.diff') = lgDiff, 'read diff');
  CheckTrue(DetectLanguageByTool('edit', 'fix.patch') = lgDiff, 'edit patch');
  CheckTrue(DetectLanguageByTool('git', '') = lgDiff, 'git tool');
  CheckTrue(DetectLanguageByTool('ls', '') = lgNone, 'unknown tool');
end;


{ T3.4 — 16 语言覆盖：新 8 语言的围栏别名与扩展名都经 core 语言表单源。 }
procedure TestLangCoverage;
begin
  { 围栏别名（新 8 语言） }
  CheckTrue(DetectFenceLanguage('```c') = lgC, 'c fence');
  CheckTrue(DetectFenceLanguage('```cpp') = lgCpp, 'cpp fence');
  CheckTrue(DetectFenceLanguage('```c++') = lgCpp, 'c++ fence');
  CheckTrue(DetectFenceLanguage('```rust') = lgRust, 'rust fence');
  CheckTrue(DetectFenceLanguage('```go') = lgGo, 'go fence');
  CheckTrue(DetectFenceLanguage('```js') = lgJavaScript, 'js fence');
  CheckTrue(DetectFenceLanguage('```javascript') = lgJavaScript, 'javascript fence');
  CheckTrue(DetectFenceLanguage('```ts') = lgTypeScript, 'ts fence');
  CheckTrue(DetectFenceLanguage('```typescript') = lgTypeScript, 'typescript fence');
  CheckTrue(DetectFenceLanguage('```sql') = lgSql, 'sql fence');
  CheckTrue(DetectFenceLanguage('```html') = lgHtml, 'html fence');
  CheckTrue(DetectFenceLanguage('```xml') = lgHtml, 'xml fence');
  CheckTrue(DetectFenceLanguage('```svg') = lgHtml, 'svg fence');
  CheckTrue(DetectFenceLanguage('```git-diff') = lgDiff, 'git-diff alias');
  CheckTrue(DetectFenceLanguage('```nonsense') = lgNone, 'unknown fence');

  { 扩展名（工具面间接走 core 扩展名表；16 语言全覆盖） }
  CheckTrue(DetectLanguageByTool('read', 'm.c') = lgC, 'ext c');
  CheckTrue(DetectLanguageByTool('read', 'm.h') = lgC, 'ext h');
  CheckTrue(DetectLanguageByTool('read', 'm.cpp') = lgCpp, 'ext cpp');
  CheckTrue(DetectLanguageByTool('read', 'm.hpp') = lgCpp, 'ext hpp');
  CheckTrue(DetectLanguageByTool('read', 'm.rs') = lgRust, 'ext rs');
  CheckTrue(DetectLanguageByTool('read', 'm.go') = lgGo, 'ext go');
  CheckTrue(DetectLanguageByTool('read', 'm.js') = lgJavaScript, 'ext js');
  CheckTrue(DetectLanguageByTool('read', 'm.ts') = lgTypeScript, 'ext ts');
  CheckTrue(DetectLanguageByTool('read', 'm.sql') = lgSql, 'ext sql');
  CheckTrue(DetectLanguageByTool('read', 'm.html') = lgHtml, 'ext html');
  CheckTrue(DetectLanguageByTool('read', 'm.xml') = lgHtml, 'ext xml');
  CheckTrue(DetectLanguageByTool('read', 'm.json') = lgJSON, 'ext json');
  CheckTrue(DetectLanguageByTool('read', 'm.yaml') = lgYaml, 'ext yaml');
  CheckTrue(DetectLanguageByTool('read', 'm.toml') = lgToml, 'ext toml');
  CheckTrue(DetectLanguageByTool('read', 'm.pas') = lgPascal, 'ext pas');
  CheckTrue(DetectLanguageByTool('read', 'm.py') = lgPython, 'ext py');
  CheckTrue(DetectLanguageByTool('read', 'm.sh') = lgShell, 'ext sh');
  CheckTrue(DetectLanguageByTool('read', 'm.md') = lgMarkdown, 'ext md');
  CheckTrue(DetectLanguageByTool('read', 'm.diff') = lgDiff, 'ext diff');
  CheckTrue(DetectLanguageByTool('read', 'Makefile') = lgNone, 'no extension');
end;

{ T3.4 — 两阶段对拍：新 8 语言首帧 token 必须与 core 表驱动高亮器逐项一致
  （同表同引擎；kind 序数两套枚举在 0..8 同构）。 }
function AppTokenSig(const ALine: string; ALang: TLangId): string;
var
  F: TTuiTokenArray;
  LI: Integer;
begin
  Result := '';
  F := TokenizeLine(ALine, ALang);
  for LI := 0 to System.Length(F) - 1 do
  begin
    if LI > 0 then
      Result := Result + '|';
    Result := Result + IntToStr(Ord(F[LI].Kind)) + '@' +
      IntToStr(F[LI].ByteFrom) + '+' + IntToStr(F[LI].ByteLen);
  end;
end;

function CoreTokenSig(const ALine: string; ALang: TLangId): string;
var
  LHL: IHighlighter;
  LState, LOut: TLineState;
  LBuf: array[0..255] of TToken;
  LN, LI: Integer;
begin
  Result := '';
  LHL := TTuiLangSpecHighlighter.Create(TuiCoreLang(ALang));
  Assert(LHL <> nil, 'core highlighter for parity sample');
  LState := Default(TLineState);
  LN := LHL.TokenizeLine(PAnsiChar(ALine), System.Length(ALine), LState, LOut,
    @LBuf[0], 256);
  for LI := 0 to LN - 1 do
  begin
    if LI > 0 then
      Result := Result + '|';
    Result := Result + IntToStr(Ord(LBuf[LI].Kind)) + '@' +
      IntToStr(LBuf[LI].Start - 1) + '+' + IntToStr(LBuf[LI].Len);
  end;
end;

procedure CheckParity(const ALine: string; ALang: TLangId; const ALabel: string);
begin
  CheckEqual(CoreTokenSig(ALine, ALang), AppTokenSig(ALine, ALang),
    'parity ' + ALabel);
end;

procedure TestSpecParity;
begin
  CheckParity('/*c*/ int main(void) { return 42; }', lgC, 'c');
  CheckParity('template <class T> T max(T a, T b);', lgCpp, 'cpp');
  CheckParity('fn main() { let s = "a\"b"; } // tail', lgRust, 'rust');
  CheckParity('var s := `a b` // tail', lgGo, 'go');
  CheckParity('const m = new Map(); // tail', lgJavaScript, 'javascript');
  CheckParity('interface X { readonly n: number; }', lgTypeScript, 'typescript');
  CheckParity('SELECT * FROM t WHERE a = ''it''''s''; -- tail', lgSql, 'sql');
  CheckParity('<!-- c --> <div class="a">42</div>', lgHtml, 'html');
  CheckParity('#include "x.h"', lgC, 'c directive');
  CheckParity('', lgRust, 'empty line');
  CheckEqual('', AppTokenSig('', lgC), 'empty line has no tokens');
end;

{ python：关键字/注释/字符串/数字 }
procedure TestPython;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('def add(a, b):  # sum', lgPython);
  CheckTrue(System.Length(F) >= 5, 'py tokens');
  CheckTrue(F[0].Kind = tkKeyword, 'def keyword');
  CheckEqual('def', System.Copy('def add(a, b):  # sum', F[0].ByteFrom + 1,
    F[0].ByteLen), 'def text');
  CheckTrue(F[High(F)].Kind = tkComment, 'comment tail');
  CheckTrue(F[1].Kind = tkText, 'space text');
end;

{ json：字符串/数字/类型 }
procedure TestJson;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('{"name": "code888", "rows": 42}', lgJSON);
  CheckTrue(System.Length(F) >= 6, 'json tokens');
  CheckTrue(F[1].Kind = tkString, 'key string');
  CheckTrue(F[4].Kind = tkString, 'value string');
  CheckTrue(F[9].Kind = tkNumber, 'number');
  F := TokenizeLine('{"ok": true, "no": null}', lgJSON);
  CheckTrue(System.Length(F) >= 8, 'json type tokens');
  CheckTrue(F[4].Kind = tkType, 'true as type');
end;

{ shell：注释/字符串/关键字 }
procedure TestShell;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('if [ "$x" = "1" ]; then echo hi; fi', lgShell);
  CheckTrue(System.Length(F) >= 10, 'shell tokens');
  CheckTrue(F[0].Kind = tkKeyword, 'if keyword');
  CheckTrue(F[2].Kind = tkString, 'shell string');
  F := TokenizeLine('# note', lgShell);
  CheckTrue(F[0].Kind = tkComment, 'shell comment');
end;

{ pascal：// 注释 / 字符串 / 关键字 }
procedure TestPascal;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('procedure TuiApp.Run; // start', lgPascal);
  CheckTrue(System.Length(F) >= 4, 'pas tokens');
  CheckTrue(F[0].Kind = tkKeyword, 'procedure keyword');
  CheckTrue(F[High(F)].Kind = tkComment, 'pas comment');
  F := TokenizeLine('S := ''hello'';', lgPascal);
  CheckTrue(F[4].Kind = tkString, 'pas string');
end;

{ toml：键前 `=` 判键（镜像 core cdToml）、注释/字符串/数字；yaml 不借该规则 }
procedure TestToml;
var
  F: TTuiTokenArray;
  I, LPos: Integer;
begin
  F := TokenizeLine('name = "code888"  # title', lgToml);
  CheckTrue(F[0].Kind = tkKeyword, 'toml key before =');
  CheckEqual('name', System.Copy('name = "code888"  # title', F[0].ByteFrom + 1,
    F[0].ByteLen), 'toml key text');
  CheckTrue(F[2].Kind = tkOperator, 'toml equals operator');
  CheckTrue(F[4].Kind = tkString, 'toml value string');
  CheckTrue(F[High(F)].Kind = tkComment, 'toml comment tail');
  F := TokenizeLine('port=8080', lgToml);
  CheckTrue(F[0].Kind = tkKeyword, 'toml key no space');
  CheckTrue(F[2].Kind = tkNumber, 'toml number');
  F := TokenizeLine('# table', lgToml);
  CheckTrue(F[0].Kind = tkComment, 'toml comment line');
  { 裁决钉死：yaml 同行不按 toml 键规则染色（'key:' 语义），toml 才是键 }
  F := TokenizeLine('name = "x"', lgYaml);
  CheckTrue(F[0].Kind = tkText, 'yaml keeps first paint (no toml key rule)');
  { 区间无缝覆盖（toml 一行） }
  F := TokenizeLine('name = "x"  # c', lgToml);
  LPos := 0;
  for I := 0 to High(F) do
  begin
    CheckTrue(F[I].ByteFrom = LPos, 'toml token start continues');
    LPos := F[I].ByteFrom + F[I].ByteLen;
  end;
  CheckEqual(System.Length('name = "x"  # c'), LPos, 'toml tokens cover line');
end;

{ 跨行策略首屏侧：TokenizeLine 逐行无状态（pascal 块注释状态不跨行携带；
  同一行在升级面为 tkComment，见 test_editor 跨行块腿） }
procedure TestLineStateless;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('still comment', lgPascal);
  CheckTrue(F[0].Kind = tkText, 'first paint carries no cross-line state');
  F := TokenizeLine('} end;', lgPascal);
  CheckTrue(F[1].Kind = tkKeyword, 'end stays keyword on closer line');
end;

{ T7 收敛差分腿：围栏/工具名折叠走 core.text.conv（ASCII-only、locale 无关），
  MiXeD 大小写仍按原语义归类；长 s U+017F 不折成 's'——若被替换为完全
  折叠（ſ→s 使 'bash' 成立，如 UTF8CaseFold）或恒等替换，本腿即红。 }
procedure TestFoldConvergence;
begin
  CheckTrue(DetectFenceLanguage('```PYTHON') = lgPython, 'upper fence folds');
  CheckTrue(DetectFenceLanguage('```PyThOn  ') = lgPython, 'mixed fence folds');
  CheckTrue(DetectLanguageByTool('READ', 'Page.JSON') = lgJSON,
    'mixed tool/file folds');
  CheckTrue(DetectLanguageByTool('BASH', '') = lgShell, 'upper tool folds');
  CheckTrue(DetectFenceLanguage('```ba' + #$C5#$BF + 'h') = lgNone,
    'long s U+017F stays unfolded (ASCII-only, not casefold)');
end;

{ 拼接：token 区间不重叠且覆盖全文 }
procedure TestCoverage;
var
  F: TTuiTokenArray;
  I: Integer;
  LPos: Integer;
begin
  F := TokenizeLine('if (a + b) = 3 then write "x y" # c', lgShell);
  LPos := 0;
  for I := 0 to High(F) do
  begin
    CheckTrue(F[I].ByteFrom = LPos, 'token start continues');
    LPos := F[I].ByteFrom + F[I].ByteLen;
  end;
  CheckEqual(System.Length('if (a + b) = 3 then write "x y" # c'), LPos,
    'tokens cover whole line');
end;

{ 门测表内编号 → 字符串（失败信息可定位到 语言/行/序号） }
function I2S(AValue: Integer): string;
begin
  System.Str(AValue, Result);
end;

{ 跨语言 tricky 语料（E3-T3）：F34 死循环回归与 Into 等价腿共用一份，
  覆盖每个字符类与病态组合（注释符/引号/转义/字符码/UTF-8/空行）。 }
const
  kTrickyLines: array[0..15] of string = (
    '{ Literals: 42 $FF 16#1F 1.5e-3 ''alpha'' ''fixture'' ''it''''s ok''; }',
    '16#1F 42 $FF',
    '#13#10',
    '{$IFDEF FPC} x := #$0A; {$ENDIF}',
    '  // comment with # and ''quote',
    '''it''''s ok'' #9 tail',
    'a'#9'b'#9'#c',
    '# not a comment in json',
    '{"a": "#v", "b": null}',
    'echo "#x" # tail',
    'x = "#1"  # py',
    'k: "#2" # yaml',
    'k = "#3" # toml',
    '## md # heading',
    'plain # text ~^%$',
    '');
  kTrickyLangs: array[0..17] of TLangId = (
    lgNone, lgPascal, lgJSON, lgShell, lgPython, lgYaml, lgToml, lgMarkdown,
    lgDiff, lgMermaidQuiet,
    { T3.4：新 8 语言也进逐字节覆盖 + 足帽/小帽对拍 + 零分配门
      （表驱动引擎首屏热路径必须在量测区外完成高亮器创建）。 }
    lgC, lgCpp, lgRust, lgGo, lgJavaScript, lgTypeScript, lgSql, lgHtml);

{ E3-T3 夹具暴露的死循环回归（F34）：'#' 在 Pascal/JSON/无语言上下文里既不是
  词/引号/运算符/数字，又被文本聚拢循环排除 → 零长 token 且 LPos 不前进 =
  TokenizeLine 死循环（10k 行夹具第 13 行 '16#1F' 实测整机挂死 12 分钟）。
  这里用「非空 token + 起点单调不减 + 区间落在行内」三条不变量把该缺陷钉进
  门测：表格是 语言 × 字符类 交叉项，任何未分类字符都会以零长 token 现形
  （死循环形态在本表下表现为门测挂死 → CI 超时即红）。主路径语言（除
  diff/markdown 首屏近似，其 hunk 尾空格按 core 口径有意留空）另加
  「逐字节无缝覆盖」强断言。 }
procedure TestTrickyCoverage;
var
  F: TTuiTokenArray;
  I, LI, LJ: Integer;
  LTag, LLine: string;
  LPrevEnd: Integer;
  LFull: Boolean;
begin
  for LI := 0 to High(kTrickyLangs) do
    for LJ := 0 to High(kTrickyLines) do
    begin
      LLine := kTrickyLines[LJ];
      F := TokenizeLine(LLine, kTrickyLangs[LI]);
      LTag := 'lang' + I2S(Ord(kTrickyLangs[LI])) + '(' +
        LangName(kTrickyLangs[LI]) + ')/line' + I2S(LJ);
      LPrevEnd := 0;
      for I := 0 to High(F) do
      begin
        CheckTrue(F[I].ByteLen > 0, LTag + ' token ' + I2S(I) +
          ' 非空（零长 token = 未分类字符）');
        CheckTrue(F[I].ByteFrom >= LPrevEnd, LTag + ' token ' + I2S(I) +
          ' 不重叠且起点单调');
        CheckTrue(F[I].ByteFrom + F[I].ByteLen <= System.Length(LLine),
          LTag + ' token ' + I2S(I) + ' 区间落在行内');
        LPrevEnd := F[I].ByteFrom + F[I].ByteLen;
      end;
      { 主路径（有状态首屏近似：diff/markdown/mermaid 之外）要求无缝覆盖 }
      LFull := (kTrickyLangs[LI] <> lgDiff) and
        (kTrickyLangs[LI] <> lgMarkdown) and
        (kTrickyLangs[LI] <> lgMermaidQuiet);
      if LFull and (System.Length(LLine) > 0) then
        CheckEqual(System.Length(LLine), LPrevEnd,
          LTag + ' 主路径逐字节无缝覆盖');
    end;
end;

{ diff 首屏（R38）：行首形状定角色——地标/元数据/行级角色三档；hunk 头
  body/title 二分（未闭合整行）；`+`/`-` 优先于尾缀长形状；上下文/空行无
  token。期望值对齐 core R37 腿（test_tui_syntax.TestR37Df*）的逐字节口径。 }
procedure TestDiffFirstPaint;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('diff --git a/x b/x', lgDiff);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'diff --git single token');
  CheckTrue(F[0].Kind = tkType, 'diff --git directive');
  CheckEqual(Int64(18), Int64(F[0].ByteLen), 'diff --git whole line');
  F := TokenizeLine('@@ -1,7 +1,6 @@ unit Foo;', lgDiff);
  CheckEqual(Int64(2), Int64(System.Length(F)), 'hunk header body/title split');
  CheckEqual(Int64(0), Int64(F[0].ByteFrom), 'hunk body from 0');
  CheckEqual(Int64(15), Int64(F[0].ByteLen), 'hunk body 15 bytes');
  CheckTrue(F[0].Kind = tkType, 'hunk body directive');
  CheckEqual(Int64(16), Int64(F[1].ByteFrom),
    'hunk title at col 16 (space after close @@ untokened, core 1-based 17)');
  CheckEqual(Int64(9), Int64(F[1].ByteLen), 'hunk title 9 bytes');
  CheckTrue(F[1].Kind = tkComment, 'hunk title comment');
  F := TokenizeLine('@@ -1,2 +1,2 @@', lgDiff);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'closed hunk single token');
  CheckEqual(Int64(15), Int64(F[0].ByteLen), 'closed hunk whole body');
  F := TokenizeLine('@@ -3 +3', lgDiff);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'unclosed hunk single token');
  CheckEqual(Int64(8), Int64(F[0].ByteLen), 'unclosed hunk whole line');
  CheckTrue(F[0].Kind = tkType, 'unclosed hunk directive');
  F := TokenizeLine('--- a/x', lgDiff);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkType),
    '--- path line directive');
  F := TokenizeLine('+++ b/x', lgDiff);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkType),
    '+++ path line directive');
  F := TokenizeLine('index 1a2b3c..4d5e6f 100644', lgDiff);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkComment),
    'index metadata comment');
  F := TokenizeLine('new file mode 100644', lgDiff);
  CheckTrue(F[0].Kind = tkComment, 'new file mode comment');
  F := TokenizeLine('<<<<<<< HEAD', lgDiff);
  CheckTrue(F[0].Kind = tkType, 'conflict marker directive');
  F := TokenizeLine('-- ', lgDiff);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkComment),
    'file separator comment');
  F := TokenizeLine('+added', lgDiff);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'added line single token');
  CheckTrue(F[0].Kind = tkAdded, 'added role whole line');
  CheckEqual(Int64(6), Int64(F[0].ByteLen), 'added whole line bytes');
  F := TokenizeLine('-removed', lgDiff);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkRemoved),
    'removed role whole line');
  F := TokenizeLine('\ No newline at end of file', lgDiff);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkComment),
    'no-newline marker comment');
  F := TokenizeLine(' context line', lgDiff);
  CheckEqual(Int64(0), Int64(System.Length(F)), 'context line no tokens');
  F := TokenizeLine('', lgDiff);
  CheckEqual(Int64(0), Int64(System.Length(F)), 'empty diff line no tokens');
end;

{ markdown 首屏（R38）：行级构造对齐 core `MdTokenizeLine` 无状态子集——
  围栏开启形（反引号围栏 info 含反引号即非围栏）、分隔线/setext、ATX（第 7
  个 # 即非标题）、引用、列表标记+任务框；行内强调/代码段留升级面（首屏
  整行 tkText，覆盖性质：非空行必有 token）。 }
procedure TestMarkdownFirstPaint;
var
  F: TTuiTokenArray;
begin
  F := TokenizeLine('```pascal', lgMarkdown);
  CheckEqual(Int64(2), Int64(System.Length(F)), 'fence open run/info split');
  CheckTrue(F[0].Kind = tkType, 'fence run directive');
  CheckEqual(Int64(3), Int64(F[0].ByteLen), 'fence run 3 bytes');
  CheckEqual(Int64(3), Int64(F[1].ByteFrom), 'fence info from col 3');
  CheckTrue(F[1].Kind = tkKeyword, 'fence info keyword');
  F := TokenizeLine('```', lgMarkdown);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'bare fence single run');
  CheckTrue(F[0].Kind = tkType, 'bare fence run directive');
  F := TokenizeLine('```a`b', lgMarkdown);
  CheckEqual(Int64(1), Int64(System.Length(F)), 'backtick-in-info not fence');
  CheckTrue(F[0].Kind = tkText, 'not-a-fence falls to text');
  F := TokenizeLine('---', lgMarkdown);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkType),
    'rule line directive');
  F := TokenizeLine('===', lgMarkdown);
  CheckTrue((System.Length(F) = 1) and (F[0].Kind = tkType),
    'setext underline directive');
  F := TokenizeLine('## Title', lgMarkdown);
  CheckEqual(Int64(2), Int64(System.Length(F)), 'atx mark/text split');
  CheckTrue(F[0].Kind = tkOperator, 'atx mark operator');
  CheckEqual(Int64(2), Int64(F[0].ByteLen), 'atx mark 2 bytes');
  CheckTrue(F[1].Kind = tkKeyword, 'atx text keyword');
  F := TokenizeLine('####### x', lgMarkdown);
  CheckEqual(Int64(1), Int64(System.Length(F)), '7-hash not atx');
  CheckTrue(F[0].Kind = tkText, '7-hash falls to text');
  F := TokenizeLine('> quoted', lgMarkdown);
  CheckEqual(Int64(2), Int64(System.Length(F)), 'quote mark/content split');
  CheckTrue(F[0].Kind = tkOperator, 'quote mark operator');
  CheckTrue(F[1].Kind = tkComment, 'quote content comment');
  F := TokenizeLine('1. item', lgMarkdown);
  CheckEqual(Int64(3), Int64(System.Length(F)), 'ordered list tokens');
  CheckTrue(F[0].Kind = tkNumber, 'list digit number');
  CheckTrue(F[1].Kind = tkOperator, 'list period operator');
  CheckTrue(F[2].Kind = tkText, 'list tail text (inline deferred)');
  F := TokenizeLine('- [x] done', lgMarkdown);
  CheckEqual(Int64(3), Int64(System.Length(F)), 'task box tokens');
  CheckTrue(F[0].Kind = tkOperator, 'bullet operator');
  CheckTrue(F[1].Kind = tkKeyword, 'checked box keyword');
  CheckEqual(Int64(2), Int64(F[1].ByteFrom), 'box from col 2');
  CheckEqual(Int64(3), Int64(F[1].ByteLen), 'box 3 bytes');
  CheckTrue(F[2].Kind = tkText, 'task tail text (inline deferred)');
end;

{ E3-T3 W1 等价安全网（Into 面 = 渲染热路径单源）：
  ① 字符串面与 Into 面逐字节同判（offset/len/kind 三元组）——语料 = tricky
     16 行 + 全部 256 个字节值 × 2 种构造 + UTF-8/组合字素行，10 语言全组合；
  ② 小帽（cap = 2）只写前 2 个但 `ANeeded` 仍为完整数（超帽只计数不写，输出
     永不截断）——服务池固定缓冲的正确性前提；
  ③ Into 面整轮 0 次堆分配（core memtrack 实测）——渲染热路径不再产垃圾。 }
procedure TestIntoEquivalence;
const
  kCapSmall = 2;
var
  LLines: array of string;
  F: TTuiTokenArray;
  LBuf: array[0..511] of TTuiTokenSpan;
  LSmall: array[0..kCapSmall - 1] of TTuiTokenSpan;
  LLine: string;
  S0, S1: TMemoryStats;
  LN, LNeed, LGot, LExp, I, J, LI, LC, LSink: Integer;
  LTag: string;
begin
  { 语料：tricky + 单字节 × 2 构造 + UTF-8/组合字素 }
  SetLength(LLines, System.Length(kTrickyLines) + 512 + 4);
  LC := 0;
  for I := 0 to High(kTrickyLines) do
  begin
    LLines[LC] := kTrickyLines[I];
    Inc(LC);
  end;
  for I := 0 to 255 do
  begin
    SetLength(LLine, 3);
    LLine[1] := 'a';
    LLine[2] := AnsiChar(I);
    LLine[3] := 'z';
    LLines[LC] := LLine;
    Inc(LC);
    SetLength(LLine, 3);
    LLine[1] := AnsiChar(I);
    LLine[2] := 'x';
    LLine[3] := AnsiChar(I);
    LLines[LC] := LLine;
    Inc(LC);
  end;
  LLines[LC] := '中文标题：编辑 高亮 渲染';
  Inc(LC);
  LLines[LC] := '😀 👍🏽 🧑‍💻 ZWJ e'#204#129' combining';
  Inc(LC);
  LLines[LC] := '`code` **bold** [link](x) 🚀';
  Inc(LC);
  LLines[LC] := #$EF#$BB#$BF'BOM 前缀';
  Inc(LC);

  for LI := 0 to High(kTrickyLangs) do
    for J := 0 to High(LLines) do
    begin
      LLine := LLines[J];
      LN := System.Length(LLine);
      F := TokenizeLine(LLine, kTrickyLangs[LI]);
      LTag := 'lang(' + LangName(kTrickyLangs[LI]) + ')/line' + I2S(J);
      { ① 足帽：全量三元组 }
      LNeed := -1;
      LGot := TokenizeLineInto(PAnsiChar(LLine), LN, kTrickyLangs[LI],
        @LBuf[0], 512, LNeed);
      CheckEqual(Int64(System.Length(F)), Int64(LNeed),
        LTag + ' Needed = 字符串面长度');
      CheckEqual(Int64(LNeed), Int64(LGot), LTag + ' 足帽写入数 = Needed');
      CheckTrue(LNeed <= 512, LTag + ' 语料不超 512 token（缓冲前提）');
      for I := 0 to LNeed - 1 do
      begin
        CheckEqual(Int64(F[I].ByteFrom), Int64(LBuf[I].ByteFrom),
          LTag + ' token' + I2S(I) + ' from');
        CheckEqual(Int64(F[I].ByteLen), Int64(LBuf[I].ByteLen),
          LTag + ' token' + I2S(I) + ' len');
        CheckTrue(F[I].Kind = LBuf[I].Kind, LTag + ' token' + I2S(I) + ' kind');
      end;
      { ② 小帽：只写前 kCapSmall 个，Needed 不缩 }
      LNeed := -1;
      LGot := TokenizeLineInto(PAnsiChar(LLine), LN, kTrickyLangs[LI],
        @LSmall[0], kCapSmall, LNeed);
      CheckEqual(Int64(System.Length(F)), Int64(LNeed),
        LTag + ' 小帽 Needed 完整');
      if System.Length(F) < kCapSmall then
        LExp := System.Length(F)
      else
        LExp := kCapSmall;
      CheckEqual(Int64(LExp), Int64(LGot),
        LTag + ' 小帽写入数 = min(Needed, cap)');
      for I := 0 to LExp - 1 do
        CheckTrue((F[I].ByteFrom = LSmall[I].ByteFrom) and
          (F[I].ByteLen = LSmall[I].ByteLen) and
          (F[I].Kind = LSmall[I].Kind), LTag + ' 小帽前缀逐项相等');
    end;

  { ③ 零分配：整轮 Into 面（量测区内无 Check/字符串构造） }
  for LI := 0 to High(kTrickyLangs) do
    TokenizeLineInto(PAnsiChar(LLines[0]), System.Length(LLines[0]),
      kTrickyLangs[LI], @LBuf[0], 512, LNeed);   { 预热：排除首次惰性分配 }
  LSink := 0;
  CheckTrue(TryEnableGlobalMemoryTracking, 'memtrack 已装（拒绝空测）');
  ResetGlobalMemoryTracker;
  S0 := GetGlobalMemoryStats;
  for LI := 0 to High(kTrickyLangs) do
    for J := 0 to High(LLines) do
    begin
      TokenizeLineInto(PAnsiChar(LLines[J]), System.Length(LLines[J]),
        kTrickyLangs[LI], @LBuf[0], 512, LNeed);
      Inc(LSink, LNeed);
    end;
  S1 := GetGlobalMemoryStats;
  CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
    'Into 面整轮 0 次堆分配（渲染热路径零垃圾）');
  CheckTrue(LSink > 0, 'Into 面整轮产出 token');
end;

begin
  T := TTestSuite.Create('tui syntax (M13 S17a)');
  T.Test('fence detect', @TestFence);
  T.Test('16-language coverage (T3.4)', @TestLangCoverage);
  T.Test('spec parity with core highlighter (T3.4)', @TestSpecParity);
  T.Test('fence line tokens (E3-T8)', @TestFenceLineTokens);
  T.Test('tool detect', @TestToolDetect);
  T.Test('python tokens', @TestPython);
  T.Test('json tokens', @TestJson);
  T.Test('shell tokens', @TestShell);
  T.Test('pascal tokens', @TestPascal);
  T.Test('toml tokens + yaml rule boundary', @TestToml);
  T.Test('first paint line stateless', @TestLineStateless);
  T.Test('token coverage', @TestCoverage);
  T.Test('tricky coverage (F34 anti-hang)', @TestTrickyCoverage);
  T.Test('fold convergence (T7 ASCII-only)', @TestFoldConvergence);
  T.Test('diff first paint (R38)', @TestDiffFirstPaint);
  T.Test('markdown first paint (R38)', @TestMarkdownFirstPaint);
  T.Test('into face equivalence + zero-alloc (E3-T3 W1)',
    @TestIntoEquivalence);

  if not T.Run then
    Halt(1);
end.
