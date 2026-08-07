unit code888.provider.adaptercommon;
{**
 * 适配器公共工具（P1 复用度）：openai/anthropic 双适配器共用的消息 → wire 文本映射与
 * 累计结果错误探测。schema 字段名差异留在各适配器内，公共逻辑只此一份。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider;

type
  TStreamDeltaArray = code888.provider.TStreamDeltaArray;

{ TStringView → string（core.text.view 便利别名） }
function ViewToStr(const V: TStringView): string;
{ 消息全部文本 part 合并（多段用换行连接；safety-only，不参与 JSON 结构） }
function MessageTextContent(const M: TMessage): string;
{ 工具结果 → 字符串（失败→Error；文本→Text；JSON→Output。适配器 wire content 共用） }
function ToolResultText(const R: TToolResult): string;
{ 累计结果中是否含 sdkError；有则回传 code/message（截断 ErrorMessage 为空时回 Code） }
function AccHasSdkError(const Acc: TStreamDeltaArray; out Code, Msg: string): Boolean;

implementation

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function MessageTextContent(const M: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkText then
    begin
      if Result <> '' then
        Result := Result + #10;
      Result := Result + M.Parts[I].Text;
    end;
end;

function ToolResultText(const R: TToolResult): string;
begin
  if not R.Ok then
    Result := R.Error
  else if R.BodyKind = trbText then
    Result := R.Text
  else if R.BodyKind = trbJson then
  begin
    Result := string(R.Output);
    if Result = '' then
      Result := '{}';
  end
  else
    Result := R.Text;
end;

function AccHasSdkError(const Acc: TStreamDeltaArray; out Code, Msg: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  Code := '';
  Msg := '';
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkError then
    begin
      Code := Acc[I].ErrorCode;
      Msg := Acc[I].ErrorMessage;
      if Msg = '' then
        Msg := Code;
      Exit(True);
    end;
end;

end.