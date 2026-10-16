unit code888.promptlib;

{**
 * M13 S34 — 内置提示词补全库（纯函数 + 内置数据，无 IO）。
 *
 * 契约见 docs/promptlib 下 README/CONTRACT/ARCHITECTURE/tests 四件套，
 * 门测 tests/promptlib（make test-promptlib-contract），消费侧 tests/tui/test_promptlib。
 * 设计源 docs/plans/prompt-library.md（词库规范 §3：keywords 3–6 个/条）。
 *
 * 输入联想：键入意图词（如「重构」「行」）→ 从内置多语言词库匹配
 * 任务提示模板 → 候选列表（由补全面板呈现，Tab 采纳）。
 * 语言：按输入文本扫描第一处非 ASCII 文字判定（CJK→zh / 假名→ja /
 * 其余→en）；当前会话只呈现当前语言候选。
 * 匹配：前缀命中优先于子串命中；同级按词库声明序。
 * 设计对照：opencode prompt queue（暂存形态，拒）/ codex roles
 * （命令形态，拒）→ 本形态为原创（联想式内置提示库）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  code888.tools.skill;

type
  TPromptLang = (plEn, plZh, plJa);

  { 中性候选（无 TUI 依赖；TUI 侧映射为 TCompletionEntry/csPrompt） }
  TPromptCandidate = record
    Text: string;                { 补全写入文本 }
    Detail: string;              { 右侧元信息 }
  end;
  TPromptCandidateArray = array of TPromptCandidate;

  { 内置提示词条目（v1 词库见 docs/plans/prompt-library.md §4） }
  TTuiPromptEntry = record
    Lang: TPromptLang;          { 语言（同意图按语言多份） }
    Text: string;               { 补全正文（完整任务提示） }
    Keywords: array of string;  { 触发关键词（本语言意图词） }
    Hint: string;               { 面板右侧元信息（如「✧ refactor」） }
    Group: string;              { 分组：code/explain/refactor/…（排序键1） }
  end;
  TTuiPromptEntryArray = array of TTuiPromptEntry;

  { 语言检测：扫输入文本（UTF-8 安全）。假名（$3040-$30FF）→ ja——
    日语文本常含汉字，假名优先；CJK（$4E00-$9FFF）→ zh；其余 → en }
  function TuiPromptLangOf(const AFilter: string): TPromptLang;

{ 候选构建：当前语言词库内 关键词子串匹配（前缀优先）→ 排序 → 截断 }
{ 中性结果；TUI 补全面板侧映射为 TCompletionEntry（Source := csPrompt） }
function TuiPromptCandidates(const AFilter: string; ALang: TPromptLang;
  AMax: Integer): TPromptCandidateArray;

{ 内置词库（v1：en/zh/ja × 8 意图；测试可只读） }
function TuiPromptLibrary: TTuiPromptEntryArray;

{ 匹配原语（B126 门测直驱；实现零改动）：大小写不敏感双向子串/前缀，
  CharCount 按 UTF-8 码点计（续字节 $80 掩码跳过）。 }
function TuiPromptIsSubstr(const AFilter, AKeyword: string): Boolean;
function TuiPromptIsPrefix(const AFilter, AKeyword: string): Boolean;
function TuiPromptCharCount(const AFilter: string): Integer;

{ Wave 4 刀 15：skills 候选扩展（纯函数，无 IO；发现由 tools.skill 供给，
  调用方经 DiscoverSkills 注入快照）。名/描述双向子串匹配（前缀优先），
  Text=技能名（Tab 采纳后由 skill 工具按名加载），Detail=skill·描述。 }
function TuiPromptSkillCandidates(const AFilter: string;
  const ASkills: array of TSkillMeta; AMax: Integer): TPromptCandidateArray;

implementation

{ ── 内置词库（v1） ──────────────────────────────────────────────────────── }
{ 规范（docs/plans/prompt-library.md §3）：每条 = 完整可执行任务；
  Keywords 用本语言意图词（含近义）；en/zh 必配，ja 鼓励。
  词库惰性构建一次后缓存（击键热路径；UI 线程单写，读侧引用计数安全） }

var
  FPromptLibrary: TTuiPromptEntryArray;
  FPromptLibraryInit: Boolean;

function TuiPromptLibrary: TTuiPromptEntryArray;
var
  LN: Integer;

  procedure Add(ALang: TPromptLang; const AText, AHint, AGroup: string;
    const AKeywords: array of string);
  var
    LI: Integer;
  begin
    LN := System.Length(Result);
    System.SetLength(Result, LN + 1);
    Result[LN].Lang := ALang;
    Result[LN].Text := AText;
    Result[LN].Hint := AHint;
    Result[LN].Group := AGroup;
    System.SetLength(Result[LN].Keywords, System.Length(AKeywords));
    for LI := 0 to High(AKeywords) do
      Result[LN].Keywords[LI] := AKeywords[LI];
  end;

begin
  if FPromptLibraryInit then
    Exit(FPromptLibrary);
  FPromptLibraryInit := True;
  LN := 0;

  { code }
  Add(plEn, 'Write code for: ', '✧ code', 'code',
    ['write', 'code', 'implement']);
  Add(plZh, '编写代码：', '✧ 代码', 'code',
    ['写', '代码', '编写', '实现']);
  Add(plJa, 'コードを書いて：', '✧ code', 'code',
    ['コード', '書い', '実装']);

  { explain }
  Add(plEn, 'Explain what this code does: ', '✧ explain', 'explain',
    ['explain', 'what', 'describe']);
  Add(plZh, '解释这段代码在做什么：', '✧ 解释', 'explain',
    ['解释', '说明', '讲讲']);
  Add(plJa, 'このコードを説明して：', '✧ explain', 'explain',
    ['説明', '何', '解説']);

  { refactor }
  Add(plEn, 'Refactor this code, keeping behavior unchanged: ',
    '✧ refactor', 'refactor', ['refactor', 'rewrite', 'clean']);
  Add(plZh, '重构这段代码，保持行为不变：', '✧ 重构', 'refactor',
    ['重构', '重写', '整理', '行']);
  Add(plJa, 'このコードをリファクタして（振る舞いを変えない）：',
    '✧ refactor', 'refactor', ['リファクタ', '整理', '書き換え']);

  { debug }
  Add(plEn, 'Find why this fails and fix it: ', '✧ debug', 'debug',
    ['debug', 'bug', 'fail', 'fix']);
  Add(plZh, '找出失败原因并修复：', '✧ 调试', 'debug',
    ['调试', '失败', '错误', '修复']);
  Add(plJa, '失敗原因を特定して修正：', '✧ debug', 'debug',
    ['失敗', 'バグ', '修正']);

  { test }
  Add(plEn, 'Write tests covering the edge cases: ', '✧ test', 'test',
    ['test', 'tests', 'coverage']);
  Add(plZh, '补测试覆盖边界情况：', '✧ 测试', 'test',
    ['测试', '用例', '单测']);
  Add(plJa, 'エッジケースをカバーするテストを書いて：', '✧ test', 'test',
    ['テスト', '単体', 'カバレッジ']);

  { doc }
  Add(plEn, 'Document the usage and design: ', '✧ doc', 'doc',
    ['document', 'docs', 'usage']);
  Add(plZh, '写文档说明用途与设计：', '✧ 文档', 'doc',
    ['文档', '写文档', '说明']);
  Add(plJa, '使い方と設計をドキュメント化して：', '✧ doc', 'doc',
    ['ドキュメント', '使い方', '文書化']);

  { review }
  Add(plEn, 'Review this code for defects: ', '✧ review', 'review',
    ['review', 'audit', 'inspect']);
  Add(plZh, '审查这段代码的问题：', '✧ 审查', 'review',
    ['审查', '评审', '检查']);
  Add(plJa, 'このコードをレビューして：', '✧ review', 'review',
    ['レビュー', '検査', '点検']);

  { summarize }
  Add(plEn, 'Summarize this session and give next steps: ', '✧ summary',
    'summarize', ['summarize', 'summary', 'recap']);
  Add(plZh, '总结本次会话并给出下一步：', '✧ 总结', 'summarize',
    ['总结', '概括', '汇总']);
  Add(plJa, 'このセッションを要約して次の一手を：', '✧ summary',
    'summarize', ['要約', 'まとめ', '概要']);

  FPromptLibrary := Result;
end;

{ ── 语言检测 ────────────────────────────────────────────────────────────── }

function TuiPromptLangOf(const AFilter: string): TPromptLang;
var
  LI: Integer;
  LDec: TUTF8DecodeResult;
  LHasCjk: Boolean;
begin
  Result := plEn;
  LHasCjk := False;
  LI := 0;
  while LI < System.Length(AFilter) do
  begin
    if Ord(AFilter[LI + 1]) < $80 then
    begin
      Inc(LI);
      Continue;
    end;
    LDec := UTF8Decode(@AFilter[LI + 1], System.Length(AFilter) - LI);
    if LDec.ByteLen = 0 then
      Break;   { 畸形尾部：停止扫描（已见 CJK 仍按 zh 判） }
    case LDec.CodePoint of
      $3040..$30FF: Exit(plJa);   { 平/片假名 → 日文（含汉字日语也按日文） }
      $4E00..$9FFF: LHasCjk := True;   { CJK 统一表意 → 记下，继续扫假名 }
    end;
    Inc(LI, LDec.ByteLen);
  end;
  if LHasCjk then
    Result := plZh;
end;

{ ── 匹配 ────────────────────────────────────────────────────────────────── }

{ 折叠经 core.text.conv（ASCII-only、locale 无关）：关键词含 CJK/日文
  （UTF-8 多字节）与用户输入混排，非 ASCII 字节原样保留 —— 大小写不敏感
  只作用于 ASCII，与旧 RTL 口径逐字节一致（探针 probes/t7_system_fold_probe.lpr）。 }
function TuiPromptIsSubstr(const AFilter, AKeyword: string): Boolean;
begin
  Result := (System.Pos(LowerCase(AFilter),
    LowerCase(AKeyword)) > 0) or
    (System.Pos(LowerCase(AKeyword),
    LowerCase(AFilter)) > 0);
end;

function TuiPromptIsPrefix(const AFilter, AKeyword: string): Boolean;
begin
  Result := (System.Pos(LowerCase(AFilter),
    LowerCase(AKeyword)) = 1) or
    (System.Pos(LowerCase(AKeyword),
    LowerCase(AFilter)) = 1);
end;

{ UTF-8 字符计数（仅数前导字节；ASCII + 多字节均 +1） }
function TuiPromptCharCount(const AFilter: string): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 1 to System.Length(AFilter) do
    if (Ord(AFilter[LI]) and $C0) <> $80 then
      Inc(Result);
end;

{ 双向匹配（S35）：输入可长于关键词——意图词 + 助词/补充文本
  （'重构一下' 含 '重构'、'説明して' 含 '説明'）同样命中；
  前缀双向（输入以意图词开头 = 意图词是输入前缀）优先于子串 }

function TuiPromptCandidates(const AFilter: string; ALang: TPromptLang;
  AMax: Integer): TPromptCandidateArray;
var
  LLib: TTuiPromptEntryArray;
  LI, LK: Integer;
  LPrefix, LSub: array of Integer;
  LPC, LSC: Integer;
begin
  Result := nil;
  if (AFilter = '') or (AMax <= 0) then
    Exit;
  { 触发阈值：拉丁 1 字母（'a'/'t'）子串命中噪音大，en 至少 2 字符；
    中文 1 字意图词（'行'）是核心场景，zh/ja 保持 1 字 }
  if (ALang = plEn) and (TuiPromptCharCount(AFilter) < 2) then
    Exit;
  LLib := TuiPromptLibrary;
  LPC := 0;
  LSC := 0;
  System.SetLength(LPrefix, 16);
  System.SetLength(LSub, 16);
  { 第一遍分桶：前缀命中 > 子串命中（仅当前语言） }
  for LI := 0 to High(LLib) do
    if LLib[LI].Lang = ALang then
      for LK := 0 to High(LLib[LI].Keywords) do
        if TuiPromptIsPrefix(AFilter, LLib[LI].Keywords[LK]) then
        begin
          if LPC < AMax then
          begin
            System.SetLength(LPrefix, LPC + 1);
            LPrefix[LPC] := LI;
            Inc(LPC);
          end;
          Break;
        end
        else if TuiPromptIsSubstr(AFilter, LLib[LI].Keywords[LK]) then
        begin
          if LSC < AMax then
          begin
            System.SetLength(LSub, LSC + 1);
            LSub[LSC] := LI;
            Inc(LSC);
          end;
          Break;
        end;
  { 组装：前缀桶 → 子串桶 → 截断；同桶保持词库声明序（Group 序） }
  if (LPC = 0) and (LSC = 0) then
    Exit;
  System.SetLength(Result, LPC + LSC);
  for LI := 0 to LPC - 1 do
  begin
    Result[LI].Text := LLib[LPrefix[LI]].Text;
    Result[LI].Detail := LLib[LPrefix[LI]].Hint;
  end;
  for LI := 0 to LSC - 1 do
  begin
    Result[LPC + LI].Text := LLib[LSub[LI]].Text;
    Result[LPC + LI].Detail := LLib[LSub[LI]].Hint;
  end;
  if System.Length(Result) > AMax then
    System.SetLength(Result, AMax);
end;

function TuiPromptSkillCandidates(const AFilter: string;
  const ASkills: array of TSkillMeta; AMax: Integer): TPromptCandidateArray;
var
  LI, LPC, LSC: Integer;
  LPrefix, LSub: array of Integer;
begin
  Result := nil;
  if (AFilter = '') or (AMax <= 0) then
    Exit;
  { 与内置库同律：前缀桶 → 子串桶 → 截断；名/描述双向子串 }
  System.SetLength(LPrefix, 16);
  System.SetLength(LSub, 16);
  LPC := 0;
  LSC := 0;
  for LI := 0 to High(ASkills) do
    if TuiPromptIsPrefix(AFilter, ASkills[LI].Name) or
      ((ASkills[LI].Description <> '') and
       TuiPromptIsPrefix(AFilter, ASkills[LI].Description)) then
    begin
      if LPC < AMax then
      begin
        System.SetLength(LPrefix, LPC + 1);
        LPrefix[LPC] := LI;
        Inc(LPC);
      end;
    end
    else if TuiPromptIsSubstr(AFilter, ASkills[LI].Name) or
      ((ASkills[LI].Description <> '') and
       TuiPromptIsSubstr(AFilter, ASkills[LI].Description)) then
    begin
      if LSC < AMax then
      begin
        System.SetLength(LSub, LSC + 1);
        LSub[LSC] := LI;
        Inc(LSC);
      end;
    end;
  if (LPC = 0) and (LSC = 0) then
    Exit;
  System.SetLength(Result, LPC + LSC);
  for LI := 0 to LPC - 1 do
  begin
    Result[LI].Text := ASkills[LPrefix[LI]].Name;
    Result[LI].Detail := 'skill · ' + ASkills[LPrefix[LI]].Description;
  end;
  for LI := 0 to LSC - 1 do
  begin
    Result[LPC + LI].Text := ASkills[LSub[LI]].Name;
    Result[LPC + LI].Detail := 'skill · ' + ASkills[LSub[LI]].Description;
  end;
  if System.Length(Result) > AMax then
    System.SetLength(Result, AMax);
end;

end.