program t7_system_fold_probe;

{**
 * T7 结构卫生 — 裸 `System.*` 收敛 core.text.conv 的**语义差分探针**。
 *
 * 问题面：src 16 处 `System.LowerCase` 计划收敛到 `nextpas.core.text.conv.LowerCase`
 * （core 自述 ASCII-only）。RTL AnsiString LowerCase 的实现随编译器/代码页表走，
 * 对 ≥0x80 字节是否与 core 逐字节一致**必须实测**，不许凭记忆裁决。
 *
 * 事实前提（FPC 3.3.1 源码实测）：`LowerCase/UpCase` 在 **System**（可 System. 限定
 * 调用，src 现存裸调只此一族）；`UpperCase`/`Trim*`/`IntToHex` 在 **SysUtils**
 * （本仓禁 SysUtils，故 `System.UpperCase`/`System.Trim`/`System.IntToHex` 根本
 * 不存在，src 里也确为零命中 —— 见 SWEEP 段 FACTS 行）。
 *
 * 本探针两段（只读，退出码恒 0；结论只认 SUMMARY/BYTE-DIFF/CORPUS-DIFF 行）：
 *   A. 原语差分：0..255 全部单字节 + 全部 16 位字节对，比较 System.LowerCase /
 *      System.UpCase vs core.LowerCase / core.UpperCase；并记 core.IntToHex
 *      值×位宽参考表（无 RTL 对照）。
 *   B. 字母表 + shipped 决策表：对四个收敛单元的真实输入域
 *      （围栏语言标签 / 工具名+文件名 / slash 命令名与用户 filter / 提示词关键词
 *      与用户输入 / 补全 filter 与文件名，含 CJK、Latin-1、Kelvin 号非 ASCII 样本）
 *      打印 shipped 入口的确定性决策（语言归类 / 匹配命中 / 补全候选）。
 *
 * 用法（差分口径）：收敛前跑一次存 baseline，收敛后原样再跑一次存 post，
 * `diff baseline post` 必须为空 —— 收敛 = 行为保持，非 ASCII 输入决策逐字节不变。
 * 编译/运行：见 build/logs/t7-system-fold-probe-*.log 头部（compile-pas 持锁，
 * 与 Makefile 探针目标同 flags：-MObjfPC -Sh -O1 -gl -Sg）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.text.conv,
  code888.tui.syntax,
  code888.tui.slash,
  code888.promptlib,
  code888.tui.complete;

var
  SweepDiff, CorpusDiff: Integer;

function Hex2(AValue: Integer): string;
begin
  Result := nextpas.core.text.conv.IntToHex(AValue, 2);
end;

{ 非可打印字节 → %NN（日志 ASCII 稳定，可逐字节 diff） }
function Esc(const S: string): string;
var
  I: Integer;
  B: Byte;
begin
  Result := '';
  for I := 1 to System.Length(S) do
  begin
    B := Ord(S[I]);
    if (B > 32) and (B < 127) then
      Result := Result + S[I]
    else
      Result := Result + '%' + Hex2(B);
  end;
end;

function LangEsc(ALang: TLangId): string;
begin
  Result := LangName(ALang);
  if Result = '' then
    Result := 'none';
end;

function PromptLangEsc(ALang: TPromptLang): string;
begin
  case ALang of
    plEn: Result := 'en';
    plZh: Result := 'zh';
    plJa: Result := 'ja';
  end;
end;

{ ── A. 原语差分 ──────────────────────────────────────────────────────────── }

procedure DiffLower(const ATag: string; const ASys, ACore: string);
begin
  if ASys <> ACore then
  begin
    Inc(SweepDiff);
    WriteLn('BYTE-DIFF ', ATag, ' system=', Esc(ASys), ' core=', Esc(ACore));
  end;
end;

procedure DiffSweep;
var
  B1, B2: Integer;
  S: string;
begin
  for B1 := 0 to 255 do
  begin
    SetLength(S, 1);
    S[1] := AnsiChar(B1);
    DiffLower('LowerCase byte=' + Hex2(B1),
      System.LowerCase(S), nextpas.core.text.conv.LowerCase(S));
    DiffLower('UpCase byte=' + Hex2(B1),
      System.UpCase(S), nextpas.core.text.conv.UpperCase(S));
  end;
  WriteLn('SUMMARY sweep single-bytes=256 funcs=2 pairwise-diffs=', SweepDiff);
  for B1 := 0 to 255 do
    for B2 := 0 to 255 do
    begin
      SetLength(S, 2);
      S[1] := AnsiChar(B1);
      S[2] := AnsiChar(B2);
      DiffLower('LowerCase pair=' + Hex2(B1) + Hex2(B2),
        System.LowerCase(S), nextpas.core.text.conv.LowerCase(S));
      DiffLower('UpCase pair=' + Hex2(B1) + Hex2(B2),
        System.UpCase(S), nextpas.core.text.conv.UpperCase(S));
    end;
  WriteLn('SUMMARY sweep byte-pairs=65536 funcs=2 pairwise-diffs=', SweepDiff);
end;

procedure DumpIntToHex;
const
  kValues: array[0..7] of UInt64 =
    (0, 1, 15, 16, 255, 4096, 65535, 4294967295);
  kDigits: array[0..5] of Integer = (1, 2, 4, 8, 12, 16);
var
  VI, DI: Integer;
begin
  WriteLn('FACTS UpperCase/Trim/IntToHex 为 SysUtils 声明（禁），System.UpperCase/',
    'Trim/IntToHex 不存在；下为 core.text.conv.IntToHex 位宽参考（无 RTL 对照）');
  for VI := 0 to High(kValues) do
    for DI := 0 to High(kDigits) do
      WriteLn('HEX value=', kValues[VI], ' digits=', kDigits[DI], ' core=',
        nextpas.core.text.conv.IntToHex(kValues[VI], kDigits[DI]));
end;

{ ── B1. 字母表逐串差分（折叠原语） ──────────────────────────────────────── }

procedure DiffCorpusStrings;
const
  kCorpus: array[0..51] of string =
    ('python', 'PYTHON', 'Python', 'PyThOn', 'bash', 'BASH', 'sh', 'zsh',
     'json', 'JSON', 'yaml', 'yml', 'toml', 'TOML', 'diff', 'git-diff',
     'pascal', 'delphi', 'objectpascal', 'py', 'php',
     'pyth' + #$C3 + #$B6 + 'n',        { pythön（UTF-8 小写 ö） }
     'PYTH' + #$C3 + #$96 + 'N',        { PYTHÖN（UTF-8 大写 Ö） }
     'pytho' + #$E2 + #$84 + #$AA,      { pytho + Kelvin 号 U+212A }
     'a.json', 'A.JSON', 'x.pas', 'Y.PY', 's.sh', 'c.toml', 'PAGE.JSON',
     'file.' + 'JSON', '', '/', '/merge', '/MERGE', '/Ex', '/QUIT',
     'EXPLAIN THE CODE', 'explain', '重构', '重构一下', '説明', '説明して',
     #$C4, #$E4, #$D6, #$F6, 'Ä.JSON', 'ä.json', '中文文件.txt', 'README.md');
var
  I: Integer;
  LS, US: string;
begin
  for I := 0 to High(kCorpus) do
  begin
    LS := System.LowerCase(kCorpus[I]);
    if LS <> nextpas.core.text.conv.LowerCase(kCorpus[I]) then
    begin
      Inc(CorpusDiff);
      WriteLn('CORPUS-DIFF LowerCase in=', Esc(kCorpus[I]),
        ' system=', Esc(LS), ' core=', Esc(nextpas.core.text.conv.LowerCase(kCorpus[I])));
    end;
    US := System.UpCase(kCorpus[I]);
    if US <> nextpas.core.text.conv.UpperCase(kCorpus[I]) then
    begin
      Inc(CorpusDiff);
      WriteLn('CORPUS-DIFF UpCase in=', Esc(kCorpus[I]),
        ' system=', Esc(US), ' core=', Esc(nextpas.core.text.conv.UpperCase(kCorpus[I])));
    end;
  end;
  WriteLn('SUMMARY corpus strings=', High(kCorpus) + 1, ' diffs=', CorpusDiff);
end;

{ ── B2. shipped 决策表（收敛前后必须逐字节一致） ───────────────────────── }

procedure DumpShipped;
const
  kFences: array[0..12] of string =
    ('```python', '```PYTHON', '```PyThOn', '```PyThOn  ', '```php',
     '```Pyth' + #$C3 + #$B6 + 'n', '```PYTHO' + #$E2 + #$84 + #$AA,
     '```TOML', '```git-diff', '```objectpascal', '', '```', '```JSON x');
  kTools: array[0..8] of string =
    ('bash', 'BASH', 'read', 'READ', 'write', 'edit', 'git', 'Git', 'ls');
  kFiles: array[0..8] of string =
    ('', 'a.json', 'A.JSON', 'PAGE.JSON', 'x.pas', 'Y.PY', 's.sh', 'ä.json',
     '中文文件.txt');
  { slash 匹配 filter：调用方（面板）已剥 '/' 前缀，故不带 '/' }
  kSlashFilters: array[0..9] of string =
    ('', 'm', 'MERGE', 'MeR', 'ReSuMe', 'Ex', 'qui', '重构', 'Ä', 'READ');
  kFileFilters: array[0..5] of string =
    ('', 'READ', 'read', 'Ä', '/', '/m');
  kPromptFilters: array[0..7] of string =
    ('EXPLAIN', 'explain', '重构', '重构一下', '説明', '説明して', 'Ä', 'ä');
  kFileCorpus: array[0..6] of string =
    ('README.md', 'readme.md', 'READ.MD', 'ä.txt', 'Ä.TXT', '中文文件.txt',
     'makefile');
var
  I, J, N, H: Integer;
  Hits: array[0..31] of Integer;
  Cands: TCompletionEntryArray;
  PCands: TPromptCandidateArray;
  Line: string;
  Lib: TTuiPromptEntryArray;
  KI: Integer;
begin
  for I := 0 to High(kFences) do
    WriteLn('FENCE line=', Esc(kFences[I]), ' lang=',
      LangEsc(DetectFenceLanguage(kFences[I])));
  for I := 0 to High(kTools) do
    for J := 0 to High(kFiles) do
      WriteLn('TOOLDET tool=', Esc(kTools[I]), ' file=', Esc(kFiles[J]),
        ' lang=', LangEsc(DetectLanguageByTool(kTools[I], kFiles[J])));

  for I := 0 to High(kSlashFilters) do
    for J := 0 to High(TuiSlashCommands()) do
    begin
      for H := 0 to High(Hits) do
        Hits[H] := 0;
      if TuiSlashMatch(kSlashFilters[I], TuiSlashCommands()[J].Name, Hits) then
        N := 1
      else
        N := 0;
      H := 0;
      while (H <= High(Hits)) and (Hits[H] > 0) do
        Inc(H);
      WriteLn('SLASH filter=', Esc(kSlashFilters[I]), ' name=',
        TuiSlashCommands()[J].Name, ' match=', N, ' hits=', H);
    end;

  for I := 0 to High(kPromptFilters) do
  begin
    PCands := TuiPromptCandidates(kPromptFilters[I], TuiPromptLangOf(kPromptFilters[I]), 3);
    Line := '';
    for J := 0 to High(PCands) do
      Line := Line + Esc(PCands[J].Text) + '|';
    WriteLn('PROMPT filter=', Esc(kPromptFilters[I]), ' lang=',
      PromptLangEsc(TuiPromptLangOf(kPromptFilters[I])), ' n=', High(PCands) + 1,
      ' out=', Line);
  end;

  Lib := TuiPromptLibrary();
  for I := 0 to High(Lib) do
    for KI := 0 to High(Lib[I].Keywords) do
      WriteLn('PROMPTKW word=', Esc(Lib[I].Keywords[KI]), ' substr(EXPLAIN)=',
        Ord(TuiPromptIsSubstr('EXPLAIN', Lib[I].Keywords[KI])),
        ' prefix(重构)=', Ord(TuiPromptIsPrefix('重构', Lib[I].Keywords[KI])));

  for I := 0 to High(kFileFilters) do
  begin
    Cands := nil;
    N := 0;
    SetLength(Cands, 64);
    TuiCompletionBuildFile(kFileFilters[I], kFileCorpus, Cands, N);
    Line := '';
    for J := 0 to N - 1 do
      Line := Line + Cands[J].Text + '|';
    WriteLn('COMPLETE filter=', Esc(kFileFilters[I]), ' n=', N, ' out=', Line);
  end;
end;

begin
  SweepDiff := 0;
  CorpusDiff := 0;
  WriteLn('T7 fold probe: RTL System.* vs nextpas.core.text.conv');
  DiffSweep;
  DumpIntToHex;
  DiffCorpusStrings;
  DumpShipped;
  WriteLn('SUMMARY all pairwise-diffs=', SweepDiff + CorpusDiff);
end.
