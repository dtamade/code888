{ 探针：同一毫秒内两次 ForkSession 是否静默覆盖（只读仓，写临时 HOME）。 }
program fork_collision;
{$mode objfpc}{$H+}
uses
  nextpas.core.base, nextpas.core.fs, code888.session, code888.protocol;
var
  Home, WKey: string;
  Src, C1, C2: TSession;
  Kids: TSessionMetaArray;
  Msg: TMessage;
begin
  Home := '/tmp/opencode/forkprobe';
  RemoveAll(Home);
  WKey := EncodeWorkspaceKey('/ws/forkprobe');
  Src := CreatePersistedSession(Home, '/ws/forkprobe', 'src1');
  Msg.Role := mrUser; Msg.Id := 'm1';
  SetLength(Msg.Parts, 1); Msg.Parts[0].Kind := pkText; Msg.Parts[0].Text := 'one';
  Src.RecordMessage(Msg, 'probe');
  Msg.Id := 'm2'; Msg.Role := mrAssistant; Msg.Parts[0].Text := 'two';
  Src.RecordMessage(Msg, 'probe');
  Src.SaveMeta;
  Src.Free;
  C1 := ForkSession(Home, 'src1', 'm1'); C1.Free;
  C2 := ForkSession(Home, 'src1', 'm2'); C2.Free;
  Kids := ListForkChildren(Home, WKey, 'src1');
  WriteLn('children_expected=2 children_actual=', Length(Kids));
  RemoveAll(Home);
end.
