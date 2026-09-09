{ 工作树 attach mock（调用计数 + 可注入错误）：workspace/worktree 门测共用。 }
unit wstest.attach;

{$mode objfpc}{$H+}

interface

var
  GAttachCallCount: Integer;
  GAttachResult: Boolean;
  GAttachError: string;

function MockAttach(const APath: string; out ARoot: string;
  out AError: string): Boolean;

implementation

function MockAttach(const APath: string; out ARoot: string;
  out AError: string): Boolean;
begin
  Inc(GAttachCallCount);
  ARoot := APath;
  AError := GAttachError;
  Result := GAttachResult;
end;

end.