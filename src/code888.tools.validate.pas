unit code888.tools.validate;

{**
 * tools.validate — 工具输入 schema 校验（S11：非法不入 Invoke，对照 opencode Tool.make decode）。
 * E-series T-E5 分工钉死：本单元只做调用侧输入形状校验（object/required/类型子集）；
 * 执行上限数值门（0=缺省 vs 界外拒绝）以 `code888.config *Resolve` 纯面为单源，
 * 不在此补第二套阈值（见 check-duplication 规则 11）。
 */}


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol;

function ValidateToolInput(const ASpec: TToolSpec; const AInput: TJsonValue): string;

{ R924：模型参数统一入口（主 turn + subagent 共用）。ARaw 为空=无参数；
  AFoldError 非空=fold 已在流边界判定原文坏 JSON（Input 已换成 {}）；
  非空坏 JSON 在此兜底也 fail-closed，绝不静默降级成 {} 进 Invoke。
  成功时 ADoc 持有解析文档，AInput 是根视图，调用方须让 ADoc 活到 Invoke 结束。 }
function PrepareToolInput(const ASpec: TToolSpec; const ARaw, AFoldError: string;
  out ADoc: IJsonDocument; out AInput: TJsonValue): string;
{ R924：tool_input_invalid 文面单源（reason 由 fold 的 InputError 提供）。 }
function ToolInputErrorText(const AToolName, AReason: string): string;

implementation

uses
  nextpas.core.text.utils;

function ValidateToolInput(const ASpec: TToolSpec; const AInput: TJsonValue): string;
var
  SchemaDoc: IJsonDocument;
  Root, Props, Req, FieldVal, PropVal: TJsonValue;
  { H1（2026-11-26 全仓审查）：循环变量必须是**有符号**类型。
    ArrayLen/ObjectLen 返回 UInt32；为 0 时 `0 - 1` 在 UInt32 上得
    4294967295，而 UInt32 循环变量不会回绕 ⇒ 跑满 2^32 次纯 CPU 忙等
    （实测空 properties 的真实 schema 单次调用 69–121 秒）。
    改 Int64 后 `0 - 1 = -1`，`for 0 to -1` 不执行（FPC 有符号语义）。 }
  I: Int64;
  NItems: Int64;
  FieldName, TypeName: string;
  Matched: Boolean;
begin
  Result := '';
  if (Trim(string(ASpec.Input)) = '') or (Trim(string(ASpec.Input)) = '{}') then Exit;
  { R924：坏 schema 必须 fail-closed。旧实现三处 Exit 返回 ''（放行），
    与 ValidateToolSpec 的注册门口径相反；schema 坏意味着约束不可执行，
    不能静默当「无约束」。 }
  if not TryJsonParse(string(ASpec.Input), SchemaDoc) then
    Exit('tool_schema_invalid: registered schema is not valid JSON [tool=' +
      ASpec.Name + ']');
  if SchemaDoc.HasError then
    Exit('tool_schema_invalid: registered schema is not valid JSON [tool=' +
      ASpec.Name + ']');
  Root := SchemaDoc.Root;
  if not Root.IsObject then
    Exit('tool_schema_invalid: registered schema must be an object [tool=' +
      ASpec.Name + ']');
  if (not AInput.IsValid) or (not AInput.IsObject) then
    Exit('tool_input_invalid: input must be an object [tool=' + ASpec.Name + ']');
  Req := Root.ObjectGet('required');
  if Req.IsValid and Req.IsArray then
  begin
    { 显式取计数再判 >0：双保险（即使将来有人改回 UInt32 也不会下溢）。 }
    NItems := Req.ArrayLen;
    if NItems > 0 then
    begin
      for I := 0 to NItems - 1 do
      begin
        FieldName := Req.ArrayGet(I).AsStr.ToString;
        if FieldName = '' then Continue;
        if not AInput.ObjectHas(FieldName) then
          Exit('tool_input_invalid: missing required "' + FieldName + '" [tool=' + ASpec.Name + ']');
      end;
    end;
  end;
  Props := Root.ObjectGet('properties');
  if not (Props.IsValid and Props.IsObject) then Exit;
  NItems := Props.ObjectLen;
  if NItems <= 0 then Exit;
  for I := 0 to NItems - 1 do
  begin
    FieldName := Props.ObjectKeyAt(I).ToString;
    PropVal := Props.ObjectValueAt(I);
    if not (PropVal.IsValid and PropVal.IsObject) then Continue;
    if not AInput.ObjectHas(FieldName) then Continue;
    TypeName := PropVal.ObjectGet('type').AsStr.ToString;
    if TypeName = '' then Continue;
    FieldVal := AInput.ObjectGet(FieldName);
    Matched := False;
    case FieldVal.Kind of
      jnkString: Matched := TypeName = 'string';
      jnkInt: Matched := (TypeName = 'integer') or (TypeName = 'number');
      jnkReal: Matched := TypeName = 'number';
      jnkBool: Matched := TypeName = 'boolean';
      jnkArray: Matched := TypeName = 'array';
      jnkObject: Matched := TypeName = 'object';
      jnkNull: Matched := True;
    end;
    if not Matched then
      Exit('tool_input_invalid: "' + FieldName + '" expects ' + TypeName + ' [tool=' + ASpec.Name + ']');
  end;
end;

function ToolInputErrorText(const AToolName, AReason: string): string;
begin
  Result := 'tool_input_invalid: ' + AReason + ' [tool=' + AToolName + ']';
end;

function PrepareToolInput(const ASpec: TToolSpec; const ARaw, AFoldError: string;
  out ADoc: IJsonDocument; out AInput: TJsonValue): string;
var
  Raw: string;
begin
  ADoc := nil;
  AInput := Default(TJsonValue);
  if AFoldError <> '' then
    Exit(ToolInputErrorText(ASpec.Name, AFoldError));
  Raw := ARaw;
  if Trim(Raw) = '' then
    Raw := JSON_EMPTY_OBJECT;
  if not TryJsonParse(Raw, ADoc) or (not Assigned(ADoc)) then
  begin
    ADoc := nil;
    Exit(ToolInputErrorText(ASpec.Name, TOOL_INPUT_INVALID_JSON_REASON));
  end;
  AInput := ADoc.Root;
  Result := ValidateToolInput(ASpec, AInput);
end;

end.
