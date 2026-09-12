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
    AErr := 'input must be an object';
    Exit;
  end;
  Qs := AInput.ObjectGet('questions');
  if (not Qs.IsValid) or (Qs.Kind <> jnkArray) then
  begin
    AErr := 'questions must be a non-empty array';
    Exit;
  end;
  if Qs.ArrayLen = 0 then
  begin
    AErr := 'questions must be a non-empty array';
    Exit;
  end;
  if Qs.ArrayLen > kQuestionMaxQuestions then
  begin
    AErr := 'too many questions (max ' + IntToStr(kQuestionMaxQuestions) + ')';
    Exit;
  end;
  NQ := Integer(Qs.ArrayLen);
  SetLength(AQuestions, NQ);
  for I := 0 to NQ - 1 do
  begin
    Q := Qs.ArrayGet(I);
    if (not Q.IsValid) or (not Q.IsObject) then
    begin
      AErr := 'question ' + IntToStr(I) + ' must be an object';
      Exit;
    end;
    AQuestions[I].Header := GetStr(Q, 'header', '');
    AQuestions[I].Text := GetStr(Q, 'question', '');
    if Trim(AQuestions[I].Text) = '' then
    begin
      AErr := 'question ' + IntToStr(I) + ' needs non-empty question text';
      Exit;
    end;
    AQuestions[I].Multi := GetBool(Q, 'multi_select', False);
    Opts := Q.ObjectGet('options');
    if (not Opts.IsValid) or (Opts.Kind <> jnkArray) or (Opts.ArrayLen = 0) then
    begin
      AErr := 'question ' + IntToStr(I) + ' needs a non-empty options array';
      Exit;
    end;
    if Opts.ArrayLen > kQuestionMaxOptions then
    begin
      AErr := 'question ' + IntToStr(I) + ' has too many options (max ' +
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
        AErr := 'question ' + IntToStr(I) + ' option ' + IntToStr(J) +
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
        AErr := 'question ' + IntToStr(I) + ' option ' + IntToStr(J) +
          ' must be a string or {label, description}';
        Exit;
      end;
      if Trim(AQuestions[I].Options[J].Caption) = '' then
      begin
        AErr := 'question ' + IntToStr(I) + ' option ' + IntToStr(J) +
          ' needs a non-empty label';
        Exit;
      end;
      for K := 0 to J - 1 do
        if AQuestions[I].Options[K].Caption =
           AQuestions[I].Options[J].Caption then
        begin
          AErr := 'question ' + IntToStr(I) + ' has duplicate option label';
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
    AErr := 'answer count must match question count';
    Exit;
  end;
  for I := 0 to High(AQuestions) do
  begin
    if Length(AAnswers[I]) = 0 then
    begin
      AErr := 'question ' + IntToStr(I) + ' has no selection';
      Exit;
    end;
    if (not AQuestions[I].Multi) and (Length(AAnswers[I]) <> 1) then
    begin
      AErr := 'question ' + IntToStr(I) + ' allows a single selection';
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
        AErr := 'question ' + IntToStr(I) + ' selection is not an option';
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
