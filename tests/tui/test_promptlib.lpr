program test_promptlib;

{ M13 S34 — 内置提示词补全库纯函数门测（docs/plans/prompt-library.md）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.fs,
  nextpas.core.test,
  code888.promptlib,
  code888.tools.skill;

var
  T: TTestSuite;

function SkillOf(const AName, ADesc: string): TSkillMeta;
begin
  Result.Name := AName;
  Result.Description := ADesc;
  Result.Dir := PathJoin2(GetTempDir, 'code888-promptlib-' + AName);
  Result.Source := ssProject;
end;

{ 语言检测：假名优先（日语含汉字）；CJK → zh；拉丁 → en；空/ASCII → en }
procedure TestLang;
begin
  CheckTrue(TuiPromptLangOf('重构') = plZh, 'cjk -> zh');
  CheckTrue(TuiPromptLangOf('行') = plZh, 'single cjk -> zh');
  CheckTrue(TuiPromptLangOf('こんにちは') = plJa, 'kana -> ja');
  CheckTrue(TuiPromptLangOf('日本語') = plZh, 'all-kanji -> zh (no kana)');
  CheckTrue(TuiPromptLangOf('日本語の') = plJa, 'kanji+kana -> ja (kana wins)');
  CheckTrue(TuiPromptLangOf('実装する') = plJa, 'ja verb phrase -> ja');
  CheckTrue(TuiPromptLangOf('説明して') = plJa, 'ja kana tail -> ja');
  CheckTrue(TuiPromptLangOf('explain') = plEn, 'latin -> en');
  CheckTrue(TuiPromptLangOf('') = plEn, 'empty -> en');
  CheckTrue(TuiPromptLangOf('a b c') = plEn, 'ascii -> en');
  CheckTrue(TuiPromptLangOf('x重构') = plZh, 'mixed finds cjk');
  CheckTrue(TuiPromptLangOf('👋重构') = plZh, 'emoji then cjk -> zh');
end;

{ 1 字意图词触发（用户场景：输入「行」→ 唯一 refactor 提示） }
procedure TestSingleChar;
var
  R: TPromptCandidateArray;
  LI: Integer;
  LHit: Boolean;
begin
  R := TuiPromptCandidates('行', plZh, 8);
  CheckTrue(System.Length(R) > 0, '行 hits zh library');
  LHit := False;
  for LI := 0 to High(R) do
    if System.Pos('重构', R[LI].Text) > 0 then
      LHit := True;
  CheckTrue(LHit, '行 -> refactor prompt');
  CheckTrue(System.Length(R) = 1, '行 resolves uniquely to refactor');
  CheckTrue(System.Length(R[0].Text) > 0, 'prompt text non-empty');
end;

{ 前缀优先于子串；同桶按词库声明序 }
procedure TestOrdering;
var
  R: TPromptCandidateArray;
begin
  { '重' 前缀命中「重构…」（refactor zh）——check 它排在子串命中之前 }
  R := TuiPromptCandidates('重', plZh, 8);
  CheckTrue(System.Length(R) >= 1, '重构 prefix hit');
  CheckTrue(System.Pos('重构', R[0].Text) > 0, 'prefix hit first');
end;

{ S35 双向匹配：输入可长于关键词（意图词 + 助词/补充文本仍命中） }
procedure TestBidirectional;
var
  R: TPromptCandidateArray;
  LI: Integer;
  LHit: Boolean;
begin
  LHit := False;
  R := TuiPromptCandidates('重构一下', plZh, 8);
  for LI := 0 to High(R) do
    if System.Pos('重构这段代码', R[LI].Text) > 0 then
      LHit := True;
  CheckTrue(LHit, 'zh: 意图词+助词命中（重构一下）');

  LHit := False;
  R := TuiPromptCandidates('説明して', plJa, 8);
  for LI := 0 to High(R) do
    if System.Pos('このコードを説明して', R[LI].Text) > 0 then
      LHit := True;
  CheckTrue(LHit, 'ja: 汉字+假名助词命中（説明して）');

  R := TuiPromptCandidates('帮我写个测试', plZh, 8);
  CheckTrue(System.Length(R) > 0, 'zh: 句中意图词命中（帮我写个测试）');

  R := TuiPromptCandidates('帮我写个', plZh, 8);
  LHit := False;
  for LI := 0 to High(R) do
    if System.Pos('编写代码', R[LI].Text) > 0 then
      LHit := True;
  CheckTrue(LHit, 'zh: 写 → code 命中');
end;

{ 子串命中 / 无命中空 / 上限截断 / 语言隔离 / en 阈值 }
procedure TestEdge;
var
  R: TPromptCandidateArray;
  LI: Integer;
begin
  { 子串：'试' 命中「调试…」（zh debug：调试/失败/错误/修复——'试' 前缀） }
  R := TuiPromptCandidates('试', plZh, 8);
  CheckTrue(System.Length(R) > 0, '子串/前缀 hit');
  for LI := 0 to High(R) do
    CheckTrue(System.Length(R[LI].Text) > 0, 'all hits have text');

  { 无命中 → 空 }
  R := TuiPromptCandidates('zzzz', plEn, 8);
  CheckTrue(System.Length(R) = 0, 'no hit -> empty');

  { 语言隔离：zh 输入不出现 en 提示 }
  R := TuiPromptCandidates('explain', plZh, 8);
  CheckTrue(System.Length(R) = 0, 'en keyword not in zh library');

  { 上限截断 }
  R := TuiPromptCandidates('', plEn, 8);
  CheckTrue(System.Length(R) = 0, 'empty filter -> empty');

  { en 触发阈值：1 个拉丁字母不触发（'a' 子串命中 what 的噪音），2 字符才弹 }
  R := TuiPromptCandidates('a', plEn, 8);
  CheckTrue(System.Length(R) = 0, 'en single latin char -> no candidates');
  R := TuiPromptCandidates('e', plEn, 8);
  CheckTrue(System.Length(R) = 0, 'en single char (explain 首字母) -> none');
  R := TuiPromptCandidates('co', plEn, 8);
  CheckTrue(System.Length(R) > 0, 'en two chars -> code hit');

  { zh 1 字仍触发（1 字意图词是中文核心场景） }
  R := TuiPromptCandidates('写', plZh, 8);
  CheckTrue(System.Length(R) > 0, 'zh single char still triggers');

  { 词库完整性：v1 应有 24 条（en/zh/ja × 8）且 en/zh 必配 }
  CheckTrue(System.Length(TuiPromptLibrary) = 24, 'library has 24 entries');
end;

{ B126：匹配原语直测（大小写折叠/双向/码点计数全仓零引用——
  大写输入静默无候选即用户可见回归，e2e 全小写无钉）。 }
procedure TestMatchPrimitives;
begin
  CheckTrue(TuiPromptIsSubstr('EX', 'explain the code'), 'upper filter fwd');
  CheckTrue(TuiPromptIsSubstr('EXPLAIN THE CODE', 'ex'), 'upper keyword rev');
  CheckTrue(TuiPromptIsSubstr('Explain', 'EXPLAIN'), 'mixed case both ways');
  CheckFalse(TuiPromptIsSubstr('zzz', 'explain'), 'no hit false');
  CheckTrue(TuiPromptIsPrefix('EX', 'explain'), 'upper prefix fwd');
  CheckTrue(TuiPromptIsPrefix('explain', 'EX'), 'upper prefix rev');
  CheckFalse(TuiPromptIsPrefix('xpl', 'explain'), 'mid substr not prefix');
  CheckFalse(TuiPromptIsPrefix('zzz', 'explain'), 'prefix no hit false');
  CheckEqual(Int64(3), Int64(TuiPromptCharCount('abc')), 'ascii count');
  CheckEqual(Int64(1), Int64(TuiPromptCharCount('行')), 'cjk one codepoint');
  CheckEqual(Int64(3), Int64(TuiPromptCharCount('a行b')), 'mixed count');
  CheckEqual(Int64(0), Int64(TuiPromptCharCount('')), 'empty zero');
end;

{ Wave 4 刀 15：skills 候选扩展（名/描述双向子串，前缀优先） }
procedure TestSkillCandidates;
var
  S: array of TSkillMeta;
  R: TPromptCandidateArray;
begin
  SetLength(S, 3);
  S[0] := SkillOf('reviewer', 'reviews code strictly');
  S[1] := SkillOf('plancheck', 'validates plans');
  S[2] := SkillOf('liveview', 'streams logs');
  R := TuiPromptSkillCandidates('rev', S, 8);
  CheckEqual(Int64(1), Int64(Length(R)), 'rev hits reviewer');
  CheckEqual('reviewer', R[0].Text, 'name text');
  CheckTrue(Pos('skill', R[0].Detail) > 0, 'skill detail');
  R := TuiPromptSkillCandidates('VALIDATES', S, 8);
  CheckEqual(Int64(1), Int64(Length(R)), 'desc case-insensitive hit');
  CheckEqual('plancheck', R[0].Text, 'desc hit name');
  R := TuiPromptSkillCandidates('zzz-nope', S, 8);
  CheckEqual(Int64(0), Int64(Length(R)), 'no hit empty');
  R := TuiPromptSkillCandidates('', S, 8);
  CheckEqual(Int64(0), Int64(Length(R)), 'empty filter empty');
end;

procedure TestSkillCandidatesCap;
var
  S: array of TSkillMeta;
  R: TPromptCandidateArray;
  I: Integer;
begin
  SetLength(S, 6);
  for I := 0 to 5 do
    S[I] := SkillOf('tool' + Chr(Ord('0') + I), 'does things');
  R := TuiPromptSkillCandidates('tool', S, 3);
  CheckEqual(Int64(3), Int64(Length(R)), 'capped at max');
  CheckEqual('tool0', R[0].Text, 'declaration order kept');
end;

begin
  T := TTestSuite.Create('tui prompt library (S34)');
  T.Test('lang detect', @TestLang);
  T.Test('single char trigger', @TestSingleChar);
  T.Test('prefix ordering', @TestOrdering);
  T.Test('bidirectional match', @TestBidirectional);
  T.Test('edge cases', @TestEdge);
  T.Test('match primitives case/codepoint (B126)', @TestMatchPrimitives);
  T.Test('skill candidates (wave4 knife15)', @TestSkillCandidates);
  T.Test('skill candidates cap (wave4 knife15)', @TestSkillCandidatesCap);
  if not T.Run then
    Halt(1);
end.