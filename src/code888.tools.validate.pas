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

implementation

uses
  nextpas.core.text.utils;

function ValidateToolInput(const ASpec: TToolSpec; const AInput: TJsonValue): string;
var
  SchemaDoc: IJsonDocument;
  Root, Props, Req, FieldVal, PropVal: TJsonValue;
  I: UInt32;
  FieldName, TypeName: string;
  Matched: Boolean;
begin
  Result := '';
  if (Trim(string(ASpec.Input)) = '') or (Trim(string(ASpec.Input)) = '{}') then Exit;
  if not TryJsonParse(string(ASpec.Input), SchemaDoc) then Exit;
  if SchemaDoc.HasError then Exit;
  Root := SchemaDoc.Root;
  if not Root.IsObject then Exit;
  if not AInput.IsObject then Exit('tool_input_invalid: input must be an object [tool=' + ASpec.Name + ']');
  Req := Root.ObjectGet('required');
  if Req.IsValid and Req.IsArray then
    for I := 0 to Req.ArrayLen - 1 do
    begin
      FieldName := Req.ArrayGet(I).AsStr.ToString;
      if FieldName = '' then Continue;
      if not AInput.ObjectHas(FieldName) then
        Exit('tool_input_invalid: missing required "' + FieldName + '" [tool=' + ASpec.Name + ']');
    end;
  Props := Root.ObjectGet('properties');
  if not (Props.IsValid and Props.IsObject) then Exit;
  for I := 0 to Props.ObjectLen - 1 do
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

end.
