unit code888.tools.meta;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

function ToolRunAgentGuard(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolTodo(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
function ToolPlan(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
{ R718 空 content 文案单源（ToolTodo 索引腿 + ToolPlan 裸腿共两处手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kMetaContentEmptyText = 'content must not be empty';
function MetaContentEmptyText: string;
{ Wave 4 刀 14：plan_exit——plan 完工问询切 build。静态 NeedsConfirm（注册侧）：
  用户批准 = 同意切 build（返回 approved 标记，agent 据此收尾）；
  拒绝/无通道由裁决层 fail-closed，本函数只产标记文本。 }
function ToolPlanExit(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;

implementation

uses
  nextpas.core.json.builder,
  code888.tools.errors;

function ToolRunAgentGuard(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
begin
  { Direct calls fail closed; the turn runtime intercepts run_agent before dispatch. }
  AResult := MakeErrResultCtx(TOOL_RUN_AGENT, ACtx.LogicalRoot, AInput, 'runtime-only tool (handled by turn runtime)');
  Exit(False);
end;

function ValidTodoStatus(const S: string): Boolean;
begin
  Result := (S = 'pending') or (S = 'in_progress') or (S = 'completed') or (S = 'cancelled');
end;

function ValidTodoPriority(const S: string): Boolean;
begin
  Result := (S = 'high') or (S = 'medium') or (S = 'low');
end;

{ R718 空 content 文案单源实现（与 kMetaContentEmptyText 同词；改词即两腿同红）。 }
function MetaContentEmptyText: string;
begin
  Result := kMetaContentEmptyText;
end;

function ToolTodo(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  Items: TJsonValue;
  N, I, LCompleted: Integer;
  Item, CV, SV, PV: TJsonValue;
  LContent, LStatus, LPriority: string;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  Items := AInput.ObjectGet('items');
  if (not Items.IsValid) or (Items.Kind <> jnkArray) then
  begin
    AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'missing required field: items input=' + ToolInputSnippet(AInput));
    Exit(False);
  end;
  N := Integer(Items.ArrayLen);
  if N > MAX_TODO_ITEMS then
  begin
    AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'too many todo items (max ' + IntToStr(MAX_TODO_ITEMS) + ' got ' + IntToStr(N) + ')');
    Exit(False);
  end;
  LCompleted := 0;
  for I := 0 to N - 1 do
  begin
    Item := Items.ArrayGet(I);
    if (not Item.IsValid) or (not Item.IsObject) then
    begin
      AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'items[' + IntToStr(I) + '] must be an object');
      Exit(False);
    end;
    CV := Item.ObjectGet('content');
    if (not CV.IsValid) or (CV.Kind <> jnkString) then
    begin
      AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'items[' + IntToStr(I) + ']: missing required field: content');
      Exit(False);
    end;
    LContent := CV.AsStr.ToString;
    if LContent = '' then
    begin
      AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'items[' + IntToStr(I) + ']: ' + MetaContentEmptyText);
      Exit(False);
    end;
    SV := Item.ObjectGet('status');
    if SV.IsValid and (SV.Kind = jnkString) then LStatus := SV.AsStr.ToString else LStatus := 'pending';
    if not ValidTodoStatus(LStatus) then
    begin
      AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'items[' + IntToStr(I) + ']: invalid status "' + LStatus + '"');
      Exit(False);
    end;
    PV := Item.ObjectGet('priority');
    if PV.IsValid and (PV.Kind = jnkString) then LPriority := PV.AsStr.ToString else LPriority := 'medium';
    if not ValidTodoPriority(LPriority) then
    begin
      AResult := MakeErrResultCtx(TOOL_TODO, ACtx.LogicalRoot, AInput, 'items[' + IntToStr(I) + ']: invalid priority "' + LPriority + '"');
      Exit(False);
    end;
    if LStatus = 'completed' then Inc(LCompleted);
  end;
  B := JsonBuilder(64);
  B.BeginObject; B.Key('status'); B.Str('ok'); B.Key('count'); B.Int(N); B.Key('completed'); B.Int(LCompleted); B.EndObject;
  AResult := MakeToolResultOkText('', B.ToString);
  Result := True;
end;

function ToolPlan(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  CV: TJsonValue;
  LContent: string;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_PLAN, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  CV := AInput.ObjectGet('content');
  if (not CV.IsValid) or (CV.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_PLAN, ACtx.LogicalRoot, AInput, 'missing required field: content input=' + ToolInputSnippet(AInput));
    Exit(False);
  end;
  LContent := CV.AsStr.ToString;
  if LContent = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_PLAN, ACtx.LogicalRoot, AInput, MetaContentEmptyText);
    Exit(False);
  end;
  if Length(LContent) > MAX_PLAN_CONTENT then
  begin
    AResult := MakeErrResultCtx(TOOL_PLAN, ACtx.LogicalRoot, AInput, 'plan too long (max ' + IntToStr(MAX_PLAN_CONTENT) + ' got ' + IntToStr(Length(LContent)) + ')');
    Exit(False);
  end;
  B := JsonBuilder(64);
  B.BeginObject; B.Key('status'); B.Str('submitted'); B.Key('content_length'); B.Int(Length(LContent)); B.EndObject;
  AResult := MakeToolResultOkText('', B.ToString);
  Result := True;
end;

function ToolPlanExit(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  B: IJsonBuilder;
begin
  { 到此即已过确认（裁决层 NeedsConfirm 先行；无通道 fail-closed 到不了）。
    只产批准标记：plan 定稿 + 用户同意切 build。 }
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_PLAN_EXIT, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  B := JsonBuilder(32);
  B.BeginObject; B.Key('status'); B.Str('approved'); B.Key('mode'); B.Str('build'); B.EndObject;
  AResult := MakeToolResultOkText('', B.ToString);
  Result := True;
end;

end.
