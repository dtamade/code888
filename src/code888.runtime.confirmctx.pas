{ R-B33：确认展示上下文——runtime turn 在进入确认宿主前登记当前工具
  input（命令/路径/内容），宿主在同一工作线程内取用，供 docked 操作台渲染
  具体载荷而不是通用理由。

  线程局部：并发 turn/子代理各持一份，互不串味。
  取走即清空：一次确认消费一次，不跨调用残留；无登记时消费者回落快照。
  登记方与消费者都在同一 turn 工作线程，故无跨线程可见性要求。 }
unit code888.runtime.confirmctx;

{$mode objfpc}{$H+}

interface

{ 登记/覆盖当前线程的待确认 input。空串等价于“无 input”。 }
procedure SetConfirmInput(const S: string);
{ 取走并清空；返回 '' 表示本线程没有登记。 }
function TakeConfirmInput: string;

implementation

threadvar
  FConfirmInput: string;

procedure SetConfirmInput(const S: string);
begin
  FConfirmInput := S;
end;

function TakeConfirmInput: string;
begin
  Result := FConfirmInput;
  FConfirmInput := '';
end;

end.
