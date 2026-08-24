unit code888.runtime.subagent;
{**
 * M8 ④ 子代理控制面登记簿（刀 77 自 code888.runtime 抽出——god-object 拆分第一片）。
 * 纯簿记：句柄数组 + 终态收敛；无 IO、无线程、不持 session/provider 引用。
 * Id 源（典型=session.NextId）与时钟（典型=runtime.NowTs）构造注入——零反向依赖。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json;

type
  TSubagentState = (ssRunning, ssDone, ssFailed, ssCancelled);

  { 子代理句柄——值语义（不持 session/provider 引用 = 弱注册表） }
  TSubagentHandle = record
    Id: string;
    Prompt: string;
    State: TSubagentState;
    CreatedTs: string;
    DoneTs: string;
    Output: string;
    Ok: Boolean;
  end;

  { Id 源：宿主对象绑定（运行期经绑定实例解引用） }
  TSubagentIdFn = function(const APrefix: string): string of object;
  { 时钟源：宿主对象绑定 }
  TSubagentNowFn = function: string of object;

  { 会话生命周期累计的子代理句柄登记簿（值拷贝进出） }
  TSubagentRegistry = class
  private
    FIdFn: TSubagentIdFn;
    FNowFn: TSubagentNowFn;
    FItems: array of TSubagentHandle;
  public
    constructor Create(AIdFn: TSubagentIdFn; ANowFn: TSubagentNowFn);
    { 追加 ssRunning 条目并返回索引；prompt 从 input-json 宽松提取
      （坏 JSON/缺键/非对象根=空串） }
    function RegisterStart(const AInputJson, ATs: string): Integer;
    { 终态收敛：cancelled > done > failed；越界索引静默忽略 }
    procedure RegisterEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    function Count: Integer;
    { 值拷贝；越界返回空句柄（Default） }
    function HandleAt(AIndex: Integer): TSubagentHandle;
    procedure Reset;
  end;

implementation

constructor TSubagentRegistry.Create(AIdFn: TSubagentIdFn; ANowFn: TSubagentNowFn);
begin
  inherited Create;
  FIdFn := AIdFn;
  FNowFn := ANowFn;
end;

function TSubagentRegistry.RegisterStart(const AInputJson, ATs: string): Integer;
var
  Doc: IJsonDocument;
  N: Integer;
begin
  N := Length(FItems);
  SetLength(FItems, N + 1);
  FItems[N].Id := FIdFn('sa');
  FItems[N].State := ssRunning;
  FItems[N].CreatedTs := ATs;
  FItems[N].Prompt := '';
  if TryJsonParse(AInputJson, Doc) and Assigned(Doc) then
  begin
    if Doc.Root.IsObject and Doc.Root.ObjectGet('prompt').IsValid then
      FItems[N].Prompt := Doc.Root.ObjectGet('prompt').AsStr.ToString;
  end;
  Result := N;
end;

procedure TSubagentRegistry.RegisterEnd(AIndex: Integer; const AOutput: string;
  AOk, ACancelled: Boolean);
begin
  if (AIndex < 0) or (AIndex > High(FItems)) then
    Exit;
  FItems[AIndex].Output := AOutput;
  FItems[AIndex].Ok := AOk;
  FItems[AIndex].DoneTs := FNowFn();
  if ACancelled then
    FItems[AIndex].State := ssCancelled
  else if AOk then
    FItems[AIndex].State := ssDone
  else
    FItems[AIndex].State := ssFailed;
end;

function TSubagentRegistry.Count: Integer;
begin
  Result := Length(FItems);
end;

function TSubagentRegistry.HandleAt(AIndex: Integer): TSubagentHandle;
begin
  Result := Default(TSubagentHandle);
  if (AIndex >= 0) and (AIndex < Length(FItems)) then
    Result := FItems[AIndex];
end;

procedure TSubagentRegistry.Reset;
begin
  SetLength(FItems, 0);
end;

end.
