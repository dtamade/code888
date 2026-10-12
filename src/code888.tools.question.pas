unit code888.tools.question;

{**
 * tools/question — 反问工具（Question，Wave 1 刀 3）
 * 单轮多问题（header/options/多选）；执行中反问人要参数。
 * 架构适配本仓同步 turn：工具只做严格校验 + 规范序列化；
 * 真人作答经 TQuestionProvider 注入（TUI 模态）；无 provider 的
 * headless 按 policy fail-closed（默认拒绝并把问题记入结果）。
 * pcMeta 类：默认档走 policy 确认（同 TOOL_PLAN 范式）。
 * 对照 opencode question 工具（多问题单轮问询）。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

const
  TOOL_QUESTION = 'Question';

  kQuestionMaxQuestions = 8;
  kQuestionMaxOptions = 12;

type
  TQuestionOption = record
    Caption: string;
    Description: string;
  end;
  TQuestionOptionArray = array of TQuestionOption;

  TQuestion = record
    Header: string;
    Text: string;
    Multi: Boolean;
    Options: TQuestionOptionArray;
  end;
  TQuestionArray = array of TQuestion;

  TQuestionAnswerArray = array of TStringArray;

  { 作答提供者（TUI 模态实现后注入；仅启动期设置）：
    返回每题选中 caption 列表（与 Options 等长一一对应）。 }
  TQuestionProvider = function(const Questions: TQuestionArray): TQuestionAnswerArray;

function ToolQuestion(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;

{ 输入解析（严格；失败 False + 原因）：问题非空、每题 options>=1、
  caption 非空唯一、总数/每题数有帽。 }
function ParseQuestions(const AInput: TJsonValue; out AQuestions: TQuestionArray;
  out AErr: string): Boolean;
{ 作答校验（fail-closed）：每题选中 ⊆ options；单选恰 1；空选中拒绝。 }
function ValidateAnswers(const AQuestions: TQuestionArray;
  const AAnswers: TQuestionAnswerArray; out AErr: string): Boolean;
{ P2-114 校验前缀单源（`question <i>` 十一腿 + `question <i> option <j>`
  三腿共十四处手写，改前缀须十四改；此处叶常量唯一文本环 + 纯函数，
  十四腿同词消费，门测同词钉住）。非 inline：IntToStr 经实现区既有
  text.conv 边，接口段不新增 uses。 }
function QuestionErrPrefixText(const AIdx: Integer): string;
function QuestionOptionPrefixText(const AQ, AO: Integer): string;
{ P2-116 空数组文面单源（`questions must be a non-empty array` 双腿：
  非数组形 + 空数组形共两处手写，改词须两改；此处叶常量唯一文本环 +
  纯函数，双腿同词消费，门测同词钉住）。inline：纯字面转调，P2-95/96
  纯函数同形。 }
function QuestionEmptyArrayText: string; inline;
{ P2-119 残余双腿单源（`too many questions (max <n>)` 题数帽一腿 +
  `answer count must match question count` 答数对齐一腿共两处手写，
  改词须两改；此处叶常量唯一文本环 + 纯函数，双腿同词消费，门测同词钉住）。
  题数帽非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses；
  答数对齐 inline：纯字面转调。 }
function QuestionTooManyText(const AMax: Integer): string;
function QuestionAnswerCountText: string; inline;
function AnswersToJson(const AQuestions: TQuestionArray;
  const AAnswers: TQuestionAnswerArray): string;

procedure SetQuestionProvider(const AProvider: TQuestionProvider);
procedure ClearQuestionProvider;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.tools.errors;

var
  GProvider: TQuestionProvider = nil;

const
  { P2-114 校验前缀叶常量唯一文本环（`question ` + `<i>` 形十一腿 +
    `question <i> option ` + `<j>` 形三腿；ParseQuestions 八腿 +
    ValidateAnswers 六腿同词消费，门测同词钉住）。 }
  kQuestionErrPrefix = 'question ';

  { P2-116 空数组叶常量唯一文本环（非数组形 + 空数组形双腿同词消费，
    门测同词钉住）。 }
  kQuestionEmptyArrayText = 'questions must be a non-empty array';

  { P2-119 残余双腿叶常量唯一文本环（题数帽带数形 + 答数对齐裸形；
    双腿同词消费，门测同词钉住）。 }
  kQuestionTooManyPrefix = 'too many questions (max ';
  kQuestionTooManySuffix = ')';
  kQuestionAnswerCountText = 'answer count must match question count';

{ P2-114 校验前缀纯函数（叶常量唯一文本环） }
function QuestionErrPrefixText(const AIdx: Integer): string;
begin
  Result := kQuestionErrPrefix + IntToStr(AIdx);
end;

{ P2-114 选项前缀纯函数（叶常量唯一文本环：题前缀 + 选项缀） }
function QuestionOptionPrefixText(const AQ, AO: Integer): string;
begin
  Result := QuestionErrPrefixText(AQ) + ' option ' + IntToStr(AO);
end;

{ P2-116 空数组文面纯函数（叶常量唯一文本环） }
function QuestionEmptyArrayText: string; inline;
begin
  Result := kQuestionEmptyArrayText;
end;

{ P2-119 残余双腿纯函数（叶常量唯一文本环） }
function QuestionTooManyText(const AMax: Integer): string;
begin
  Result := kQuestionTooManyPrefix + IntToStr(AMax) + kQuestionTooManySuffix;
end;

function QuestionAnswerCountText: string; inline;
begin
  Result := kQuestionAnswerCountText;
end;

procedure SetQuestionProvider(const AProvider: TQuestionProvider);
begin
  GProvider := AProvider;
end;

procedure ClearQuestionProvider;
begin
  GProvider := nil;
end;

function GetStr(const AObj: TJsonValue; const AName, ADefault: string): string;
var
  V: TJsonValue;
begin
  V := AObj.ObjectGet(AName);
  if (V.IsValid) and (V.Kind = jnkString) then
    Result := V.AsStr.ToString
  else
    Result := ADefault;
end;

function GetBool(const AObj: TJsonValue; const AName: string;
  ADefault: Boolean): Boolean;
var
  V: TJsonValue;
begin
  V := AObj.ObjectGet(AName);
  if (V.IsValid) and (V.Kind = jnkBool) then
    Result := V.AsBool
  else
    Result := ADefault;
end;

function ParseQuestions(const AInput: TJsonValue; out AQuestions: TQuestionArray;
  out AErr: string): Boolean;
var
  Qs, Q, Opts, Opt: TJsonValue;
  I, J, K, NQ, NOpts: Integer;
begin
  Result := False;
  AQuestions := nil;
  AErr := '';
  if not AInput.IsObject then
  begin
    AErr := ToolInputMustBeObjectText;
    Exit;
  end;
  Qs := AInput.ObjectGet('questions');
  if (not Qs.IsValid) or (Qs.Kind <> jnkArray) then
  begin
    AErr := QuestionEmptyArrayText;
    Exit;
  end;
  if Qs.ArrayLen = 0 then
  begin
    AErr := QuestionEmptyArrayText;
    Exit;
  end;
  if Qs.ArrayLen > kQuestionMaxQuestions then
  begin
    AErr := QuestionTooManyText(kQuestionMaxQuestions);
    Exit;
  end;
  NQ := Integer(Qs.ArrayLen);
  SetLength(AQuestions, NQ);
  for I := 0 to NQ - 1 do
  begin
    Q := Qs.ArrayGet(I);
    if (not Q.IsValid) or (not Q.IsObject) then
    begin
      AErr := QuestionErrPrefixText(I) + ' must be an object';
      Exit;
    end;
    AQuestions[I].Header := GetStr(Q, 'header', '');
    AQuestions[I].Text := GetStr(Q, 'question', '');
    if Trim(AQuestions[I].Text) = '' then
    begin
      AErr := QuestionErrPrefixText(I) + ' needs non-empty question text';
      Exit;
    end;
    AQuestions[I].Multi := GetBool(Q, 'multi_select', False);
    Opts := Q.ObjectGet('options');
    if (not Opts.IsValid) or (Opts.Kind <> jnkArray) or (Opts.ArrayLen = 0) then
    begin
      AErr := QuestionErrPrefixText(I) + ' needs a non-empty options array';
      Exit;
    end;
    if Opts.ArrayLen > kQuestionMaxOptions then
    begin
      AErr := QuestionErrPrefixText(I) + ' has too many options (max ' +
        IntToStr(kQuestionMaxOptions) + ')';
      Exit;
    end;
    NOpts := Integer(Opts.ArrayLen);
    SetLength(AQuestions[I].Options, NOpts);
    for J := 0 to NOpts - 1 do
    begin
      Opt := Opts.ArrayGet(J);
      if (not Opt.IsValid) then
      begin
        AErr := QuestionOptionPrefixText(I, J) +
          ' is not usable';
        Exit;
      end;
      if Opt.Kind = jnkString then
      begin
        AQuestions[I].Options[J].Caption := Opt.AsStr.ToString;
        AQuestions[I].Options[J].Description := '';
      end
      else if Opt.IsObject then
      begin
        AQuestions[I].Options[J].Caption := GetStr(Opt, 'label', '');
        AQuestions[I].Options[J].Description := GetStr(Opt, 'description', '');
      end
      else
      begin
        AErr := QuestionOptionPrefixText(I, J) +
          ' must be a string or {label, description}';
        Exit;
      end;
      if Trim(AQuestions[I].Options[J].Caption) = '' then
      begin
        AErr := QuestionOptionPrefixText(I, J) +
          ' needs a non-empty label';
        Exit;
      end;
      for K := 0 to J - 1 do
        if AQuestions[I].Options[K].Caption =
           AQuestions[I].Options[J].Caption then
        begin
          AErr := QuestionErrPrefixText(I) + ' has duplicate option label';
          Exit;
        end;
    end;
  end;
  Result := True;
end;

function ValidateAnswers(const AQuestions: TQuestionArray;
  const AAnswers: TQuestionAnswerArray; out AErr: string): Boolean;
var
  I, J, K: Integer;
  Found: Boolean;
begin
  Result := False;
  AErr := '';
  if Length(AAnswers) <> Length(AQuestions) then
  begin
    AErr := QuestionAnswerCountText;
    Exit;
  end;
  for I := 0 to High(AQuestions) do
  begin
    if Length(AAnswers[I]) = 0 then
    begin
      AErr := QuestionErrPrefixText(I) + ' has no selection';
      Exit;
    end;
    if (not AQuestions[I].Multi) and (Length(AAnswers[I]) <> 1) then
    begin
      AErr := QuestionErrPrefixText(I) + ' allows a single selection';
      Exit;
    end;
    for J := 0 to High(AAnswers[I]) do
    begin
      Found := False;
      for K := 0 to High(AQuestions[I].Options) do
        if AQuestions[I].Options[K].Caption = AAnswers[I][J] then
        begin
          Found := True;
          Break;
        end;
      if not Found then
      begin
        AErr := QuestionErrPrefixText(I) + ' selection is not an option';
        Exit;
      end;
    end;
  end;
  Result := True;
end;

function AnswersToJson(const AQuestions: TQuestionArray;
  const AAnswers: TQuestionAnswerArray): string;
var
  B: IJsonBuilder;
  I, J: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('answers');
  B.BeginArray;
  for I := 0 to High(AQuestions) do
  begin
    B.BeginObject;
    if AQuestions[I].Header <> '' then
    begin
      B.Key('header');
      B.Str(AQuestions[I].Header);
    end
    else
    begin
      B.Key('index');
      B.Int(I);
    end;
    B.Key('selected');
    B.BeginArray;
    for J := 0 to High(AAnswers[I]) do
      B.Str(AAnswers[I][J]);
    B.EndArray;
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function QuestionsDigest(const AQuestions: TQuestionArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(AQuestions) do
  begin
    if I > 0 then
      Result := Result + '; ';
    if AQuestions[I].Header <> '' then
      Result := Result + '[' + AQuestions[I].Header + '] ';
    Result := Result + AQuestions[I].Text;
  end;
end;

function ToolQuestion(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  Questions: TQuestionArray;
  Answers: TQuestionAnswerArray;
  Err: string;
begin
  AResult := Default(TToolResult);
  if not ParseQuestions(AInput, Questions, Err) then
  begin
    AResult := MakeErrResultCtx(TOOL_QUESTION, ACtx.LogicalRoot, AInput, Err);
    Exit(False);
  end;
  if not Assigned(GProvider) then
  begin
    { headless fail-closed：拒绝并把问题记入结果（落事件轨可审计） }
    AResult := MakeErrResultCtx(TOOL_QUESTION, ACtx.LogicalRoot, AInput,
      'question requires an interactive channel (no answer provider); ' +
      IntToStr(Length(Questions)) + ' question(s) recorded: ' +
      QuestionsDigest(Questions));
    Exit(False);
  end;
  try
    Answers := GProvider(Questions);
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_QUESTION, ACtx.LogicalRoot, AInput,
        'answer provider failed: ' + E.Message);
      Exit(False);
    end;
  end;
  if not ValidateAnswers(Questions, Answers, Err) then
  begin
    AResult := MakeErrResultCtx(TOOL_QUESTION, ACtx.LogicalRoot, AInput, Err);
    Exit(False);
  end;
  AResult := MakeToolResultOkText('', AnswersToJson(Questions, Answers));
  Result := True;
end;

end.
