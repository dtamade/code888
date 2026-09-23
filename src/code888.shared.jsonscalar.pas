unit code888.shared.jsonscalar;

{**
 * JSON 标量取字段共享单源（K2.1；类比 shared/tokens 纯函数底座）。
 * tools.* 与 workspace/permission 的 StrField/GetStrField/NumField/IntField/
 * BoolField/TryJsonStrField 语义收敛：缺字段/坏类型 → 默认值（不抛）。
 * 注：core.json.JsonStrField 为通用值面（对象→标量，IsObject 守卫）；
 * 本单元语义与其等价，K2.1 仅收敛 code888 内四旧名为一行转发，
 * core 反哺候选另行登记（不强迁）。
 * 纯函数，无 IO；依赖 nextpas.core.json 值面 + code888.protocol（TJsonValue 中性类型）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol;

{ 对象标量：缺字段/非串 → ADefault }
function JsonScalarStr(const AInput: TJsonValue; const AName, ADefault: string): string;
{ 对象标量：缺字段/非整 → ADefault }
function JsonScalarInt(const AInput: TJsonValue; const AName: string;
  ADefault: Int64): Int64;
{ 对象标量：缺字段/非布尔 → ADefault }
function JsonScalarBool(const AInput: TJsonValue; const AName: string;
  ADefault: Boolean): Boolean;
{ 文本入口（permission 兼容路径：raw JSON 文本 → 串字段；非 JSON/缺字段/非串 → False）。
  文本解析经 core.json（纯内存无 IO）；对象语义与 JsonScalarStr 同源。 }
function TryJsonScalarStr(const Json, Field: string; out Value: string): Boolean;

implementation

function JsonScalarStr(const AInput: TJsonValue; const AName, ADefault: string): string;
var
  V: TJsonValue;
begin
  V := AInput.ObjectGet(AName);
  if (V.IsValid) and (V.Kind = jnkString) then
    Result := V.AsStr.ToString
  else
    Result := ADefault;
end;

function JsonScalarInt(const AInput: TJsonValue; const AName: string;
  ADefault: Int64): Int64;
var
  V: TJsonValue;
begin
  V := AInput.ObjectGet(AName);
  if (V.IsValid) and (V.Kind = jnkInt) then
    Result := V.AsInt
  else
    Result := ADefault;
end;

function JsonScalarBool(const AInput: TJsonValue; const AName: string;
  ADefault: Boolean): Boolean;
var
  V: TJsonValue;
begin
  V := AInput.ObjectGet(AName);
  if (V.IsValid) and (V.Kind = jnkBool) then
    Result := V.AsBool
  else
    Result := ADefault;
end;

function TryJsonScalarStr(const Json, Field: string; out Value: string): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  Value := '';
  if (Json = '') or (Field = '') then
    Exit;
  if not TryJsonParse(Json, Doc) then
    Exit;
  if Doc.HasError then
    Exit;
  V := Doc.Root.ObjectGet(Field);
  if not V.IsValid or not V.IsStr then
    Exit;
  Value := string(V.AsStr.ToString);
  Result := True;
end;

end.
