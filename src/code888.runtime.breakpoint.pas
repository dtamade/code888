unit code888.runtime.breakpoint;
{**
 * runtime breakpoint 叶（P3 断点对象；纯 registry，零 IO 零线程）。
 * 用户在 agent 执行流上设暂停点：命中即走现有 ConfirmAsk 人工门（不停第二套
 * 暂停机制），与审批拒绝区分（命中不写 ApprovalStore、不记 user denied；
 * 接线归 turn wiring 另刀，本单元只给 registry）。
 * 键形 = MakeApprovalKey(tool, raw_input_json) 精确匹配（现货键单源）；
 * P2-17 起 tool-name-only 宽匹配：key 为裸 tool 名（无 ':'）的条目命中
 * 该 tool 全调用（exact 优先，宽匹配只在 exact 未命中时兜底；Enabled 门
 * 与 ApprovalKey 空拒不变；子串/通配符不做——精确前缀 `tool:` 即边界，
 * 见 BreakpointNameKeyOf 单源）。
 * 暂无 glob/计数/持久化（v1 最小交集）。
 * 对照：借 grok pause/resume 词义，拒其 goal 级状态 + codex/opencode 无复用
 * （codex skill 已请教 gpt-6.1-sol xhigh，结论落本单元头注）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  TBreakpoint = record
    Id: string;          { 稳定 UI 标识（空即非法，Set 拒） }
    ApprovalKey: string; { MakeApprovalKey 形（空即非法，Set 拒） }
    Enabled: Boolean;
  end;
  TBreakpointArray = array of TBreakpoint;
  TBreakpointRegistry = record
    Entries: TBreakpointArray;
  end;

{ 设点（同 Id 即覆盖更新；空 Id/空 Key 即 False 无副作用）。 }
function BreakpointSet(var R: TBreakpointRegistry;
  const AId, AApprovalKey: string; AEnabled: Boolean): Boolean;
{ 清点（无此 Id 即 False）。 }
function BreakpointClear(var R: TBreakpointRegistry;
  const AId: string): Boolean;
{ 全量值拷贝（调用方可读 UI 列表）。 }
function BreakpointList(const R: TBreakpointRegistry): TBreakpointArray;
{ 命中判定（精确 Key + Enabled；命中即 Hit 回条目，否则 False）。 }
function BreakpointHitCheck(const R: TBreakpointRegistry;
  const AApprovalKey: string; out AHit: TBreakpoint): Boolean;
{ P2-17 tool 名键单源（裸 tool 名即宽匹配键；`tool:` 前缀精确即边界，
  子串/通配符不做）：空名即 ''（调用方视为空拒，不建宽匹配条目）。 }
function BreakpointNameKeyOf(const AToolName: string): string;
{ 启用位数（门测缝；UI 角标计数单源）。 }
function BreakpointEnabledCount(const R: TBreakpointRegistry): Integer;
{ 管理表快照（值拷贝数组：推送 runtime 前与管理表断引用共享，
  桥侧后继变更不撕裂在飞 turn 视图；server 跨连接 Snapshot 同语义）。 }
function BreakpointSnapshot(const R: TBreakpointRegistry): TBreakpointRegistry;
{ 列表行文（纯；TUI 状态行/UI 角标单源：空表 'no breakpoints'，
  否则 'id on|off' 逗点拼接；key 不出 UI 行，v1 最小）。 }
function BreakpointListNote(const R: TBreakpointRegistry): string;
{ 启停显示词（纯；行文 on|off 单源：ListNote 与面板行同词；
  P2-57 收敛手写 if/else 双源）。 }
function BreakpointEnabledStateText(AEnabled: Boolean): string;
{ 空表词（纯；'no breakpoints' 单源：ListNote 空表 + 跟随行文空表 +
  桩空表 + 泵缺席 + 解析空判五处同词；P2-65 收敛手写字面）。 }
function BreakpointEmptyNoteText: string;

implementation

function BreakpointSet(var R: TBreakpointRegistry;
  const AId, AApprovalKey: string; AEnabled: Boolean): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (AId = '') or (AApprovalKey = '') then
    Exit;
  for I := 0 to High(R.Entries) do
    if R.Entries[I].Id = AId then
    begin
      R.Entries[I].ApprovalKey := AApprovalKey;
      R.Entries[I].Enabled := AEnabled;
      Exit(True);
    end;
  SetLength(R.Entries, Length(R.Entries) + 1);
  R.Entries[High(R.Entries)].Id := AId;
  R.Entries[High(R.Entries)].ApprovalKey := AApprovalKey;
  R.Entries[High(R.Entries)].Enabled := AEnabled;
  Result := True;
end;

function BreakpointClear(var R: TBreakpointRegistry;
  const AId: string): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  if AId = '' then
    Exit;
  for I := 0 to High(R.Entries) do
    if R.Entries[I].Id = AId then
    begin
      for J := I to High(R.Entries) - 1 do
        R.Entries[J] := R.Entries[J + 1];
      SetLength(R.Entries, Length(R.Entries) - 1);
      Exit(True);
    end;
end;

function BreakpointList(const R: TBreakpointRegistry): TBreakpointArray;
begin
  Result := Copy(R.Entries, 0, Length(R.Entries));
end;

function BreakpointHitCheck(const R: TBreakpointRegistry;
  const AApprovalKey: string; out AHit: TBreakpoint): Boolean;
var
  I, C: Integer;
  LTool: string;
begin
  Result := False;
  AHit := Default(TBreakpoint);
  if AApprovalKey = '' then
    Exit;
  for I := 0 to High(R.Entries) do
    if R.Entries[I].Enabled and (R.Entries[I].ApprovalKey = AApprovalKey) then
    begin
      AHit := R.Entries[I];
      Exit(True);
    end;
  { P2-17 tool-name-only 兜底：exact 未命中时，裸 tool 名条目命中该 tool
    全调用。tool 名取 key 首个 ':' 之前（MakeApprovalKey 形恒 `tool:json`；
    无 ':' 即整串——调用方恒传此形，无 ':' 形不误宽匹配别家 key）。 }
  C := System.Pos(':', AApprovalKey);
  if C > 1 then
    LTool := System.Copy(AApprovalKey, 1, C - 1)
  else
    LTool := AApprovalKey;
  for I := 0 to High(R.Entries) do
    if R.Entries[I].Enabled and (R.Entries[I].ApprovalKey = LTool) then
    begin
      AHit := R.Entries[I];
      Exit(True);
    end;
end;

{ P2-17 tool 名键单源实现（见上注；trim 不做——tool 名恒标识无空白，
  空白 tool 名由 Set 侧空 Key 拒收，见 BreakpointSet）。 }
function BreakpointNameKeyOf(const AToolName: string): string;
begin
  Result := AToolName;
end;

function BreakpointEnabledCount(const R: TBreakpointRegistry): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(R.Entries) do
    if R.Entries[I].Enabled then
      Inc(Result);
end;

function BreakpointSnapshot(const R: TBreakpointRegistry): TBreakpointRegistry;
begin
  Result := Default(TBreakpointRegistry);
  Result.Entries := System.Copy(R.Entries, 0, System.Length(R.Entries));
end;

function BreakpointListNote(const R: TBreakpointRegistry): string;
var
  I: Integer;
begin
  if System.Length(R.Entries) = 0 then
    Exit(BreakpointEmptyNoteText);
  Result := '';
  for I := 0 to High(R.Entries) do
  begin
    if I > 0 then
      Result := Result + ', ';
    Result := Result + R.Entries[I].Id + ' ' +
      BreakpointEnabledStateText(R.Entries[I].Enabled);
  end;
end;

{ P2-57 启停显示词实现（见上注；True 即 'on'，False 即 'off'）。 }
function BreakpointEnabledStateText(AEnabled: Boolean): string;
begin
  if AEnabled then
    Result := 'on'
  else
    Result := 'off';
end;

{ P2-65 空表词实现（见上注；与 ListNote 空表同值）。 }
function BreakpointEmptyNoteText: string;
begin
  Result := 'no breakpoints';
end;

end.
