program t11_codec_diag;
{ T-11 视图游标诊断探针（跨度走法 vs DOM 走法）：
  · 构造与 tests/protocol `CODEC message round-trip` 同形的 message JSON；
  · 分别跑 TryMessageFromView（被测：跨度游标）与 TryMessageFromJSON（DOM 对照）；
  · 打印 JSON 原文、两条判定的结果与错误文面，用于定位视图走法早退的字段。
  用法：t11_codec_diag [extra-json-file]，无参时只跑内建语料。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.text.view,
  code888.protocol,
  code888.protocol.types;

procedure Show(const ATag, AJson: string);
var
  M: TMessage;
  Err: string;
  OkView, OkDom: Boolean;
begin
  OkView := TryMessageFromView(TStringView.FromStr(AJson), M, Err);
  WriteLn(ATag, ' view=', OkView, ' err=[', Err, ']');
  OkDom := TryMessageFromJSON(AJson, M, Err);
  WriteLn(ATag, ' dom =', OkDom, ' err=[', Err, ']');
  WriteLn(ATag, ' json=[', AJson, ']');
  WriteLn;
end;

var
  Parts: array of TPart;
  M: TMessage;
  Json: string;
  Extra: string;
begin
  SetLength(Parts, 3);
  Parts[0] := MakeTextPart('hello');
  Parts[1] := MakeThinkingPart('reason');
  Parts[2] := MakeToolUsePart(MakeToolCall('c9', 'X', '{"n":1}', tsPending));
  M := MakeMessage('rt1', mrAssistant, Parts);
  M.Phase := mpCommentary;
  Json := MessageToJSON(M);
  Show('roundtrip', Json);

  { 逐字段裁剪：找出视图走法早退的最小面 }
  Show('minimal', '{"id":"a","role":"user","parts":[{"kind":"text","text":"x"}]}');
  Show('phase', '{"id":"a","role":"assistant","phase":"commentary","parts":[{"kind":"text","text":"x"}]}');
  Show('tooluse', '{"id":"a","role":"assistant","parts":[{"kind":"tool_use","id":"c9","name":"X","input":"{\"n\":1}","status":"pending"}]}');
  Show('thinking', '{"id":"a","role":"assistant","parts":[{"kind":"thinking","text":"reason"}]}');
  Show('toolinput-obj', '{"id":"a","role":"assistant","parts":[{"kind":"tool_use","id":"c9","name":"X","input":{"n":1},"status":"pending"}]}');
  Show('unknown-part-kind', '{"id":"a","role":"user","parts":[{"kind":"mention","text":"x"}]}');
  Show('unknown-role', '{"id":"a","role":"wizard","parts":[]}');
  Show('null-field', '{"id":"a","role":"user","parts":[],"phase":null}');
  Show('int-field', '{"id":"a","role":"user","parts":[{"kind":"thinking","text":"r","duration_ms":12}],"budget":{"tokens_used":5}}');
  Show('float-field', '{"id":"a","role":"user","parts":[{"kind":"thinking","text":"r","duration_ms":1.5}]}');
  Show('tools', '{"id":"a","role":"user","tools":[{"id":"1"}],"parts":[]}');

  if ParamCount >= 1 then
  begin
    Extra := ReadFileText(ParamStr(1));
    Show('file', Extra);
  end;
end.
