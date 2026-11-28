unit code888.tui.session.derive;

{**
 * 快照派生纯函数单源（session 瘦身第一刀）。
 *
 * Side/Subagents/Todo/Plan 均由只读快照派生：无状态、无资源持有、
 * const 快照/串零拷贝只读，坏参收敛空值。session 仅薄转发保门测面。
 *
 * 对照 codex processor/tools 下沉、opencode session 域拆分、grok-build
 * 单关注点文件粒度，取小纯域先独立；拒 Effect DI/Store 大改。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.session,
  code888.protocol,
  code888.tui.app,
  code888.tui.session.export;

function TuiSideFromSnapshot(const ASnap: TSessionSnapshot): TTuiSideExt;
function TuiSubagentsFromSnapshot(const ASnap: TSessionSnapshot): TSubagentInfoArray;
{ P2-7 后台任务归并（纯；`job:` 回注 tool_result → 前景 run_agent 调用：
  回注 Id `job:<jobid>` 配 run_agent 的 CallId（`background:true` 项）；
  配对上即该行状态跟终态走（ok=done/!ok=failed；名称后缀 ` (bg)` 溯源，
  与前景行文区分）；未配对/空回注即原数组不动（零行为差）；只读不抛）。 }
function TuiSubagentsMergeJobs(const ASubs: TSubagentInfoArray;
  const ASnap: TSessionSnapshot): TSubagentInfoArray;
function TuiTodoFromSnapshot(const ASnap: TSessionSnapshot): TTodoItemArray;
function TuiPlanFromSnapshot(const ASnap: TSessionSnapshot): string;
{ P3-panel row5：断点行文解析（纯；桥 BreakpointList ANote 反向解析：
  'no breakpoints' 即空；否则 'id on|off' 逗点段；坏段跳过不抛；
  ACap 封顶（≤0 即 64），面板有界）。 }
function TuiBreakpointPanelRowsFromNote(const ANote: string;
  ACap: Integer): TBreakpointPanelRowArray;
{ P2-27 面板 cap 推导（纯；行数 >= 封顶即满表灰显：server
  `kBreakpointMaxPerSession=64` 新 Id 即 shed，本地桥同值封顶，
  两源行数恒 ≤64，>= 即精确满表判据非启发式；ACap ≤0 即 64）。 }
function TuiBreakpointCappedOf(ARowCount, ACap: Integer): Boolean;
{ P3-bptui 断点调用候选（纯；const 零拷贝只读）：ARootId 所在消息
  起至下一 mrUser（不含）区间内的 pkToolUse（Name 非空；input 原文直通，
  不重序列化）；时序收集至 ACap（≤0 即 64）；根缺席/空区间即空数组。 }
function TuiBreakpointCands(const AMsgs: array of TMessage;
  const ARootId: string; ACap: Integer): TBreakpointCandArray;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.runtime.breakpoint,
  code888.version;

const
  kMaxRecentTools = CODE888_TUI_MAX_RECENT_TOOLS;
  kMaxSubagents = CODE888_TUI_MAX_SUBAGENTS;
  kMaxTodos = CODE888_TUI_MAX_TODOS;


function TuiSideFromSnapshot(const ASnap: TSessionSnapshot): TTuiSideExt;
var
  LM, LP: Integer;
  LName: string;
  LSeen: Integer;
  LFound: Boolean;
  LI: Integer;
  LCapReached: Boolean;
begin
  Result := Default(TTuiSideExt);
  LCapReached := False;
  for LM := System.Length(ASnap.Messages) - 1 downto 0 do
  begin
    if LCapReached then
      Break;
    for LP := System.Length(ASnap.Messages[LM].Parts) - 1 downto 0 do
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolUse then
      begin
        LName := ASnap.Messages[LM].Parts[LP].ToolUse.Name;
        if LName = '' then
          Continue;
        LFound := False;
        for LI := 0 to System.Length(Result.RecentTools) - 1 do
          if Result.RecentTools[LI] = LName then
          begin
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          LSeen := System.Length(Result.RecentTools);
          System.SetLength(Result.RecentTools, LSeen + 1);
          Result.RecentTools[LSeen] := LName;
          { 审查批次1 high-1（2026-11-28）：**封顶不得退出整个函数**。
            旧实现此处 `Exit`，而下方 `Result.Subagents := ...`（子代理归并）
            在两层循环之后 ⇒ 会话里出现第 8 个不同工具名（bash/read/edit/
            write/grep/glob/todo/plan 常规配置即可）后，Subagents 永远为 nil，
            右栏 subagents 面板与 svSubagents 子视图从此恒空且无提示。
            改为置标志并跳出两层循环，让归并恒执行。 }
          if System.Length(Result.RecentTools) >= kMaxRecentTools then
          begin
            LCapReached := True;
            Break;
          end;
        end;
      end;
  end;
  { S32: 子代理面板数据源——run_agent 调用配对 tool_result；
    P2-7：后台回注归并（`job:` tool_result 配 `background:true` 调用，
    同快照同表一次归并，见 MergeJobs 注记）。 }
  Result.Subagents := TuiSubagentsMergeJobs(
    TuiSubagentsFromSnapshot(ASnap), ASnap);
end;

{ ── S32: subagents 派生 ─────────────────────────────────────────────────── }

{ 从 tool_use 输入 JSON 提取 prompt 首行（仅字符串扫描，展示级） }
function SubagentPromptFirstLine(const AInput: string): string;
const
  KMark = '"prompt"';
var
  LPos, LEnd: Integer;
begin
  Result := '';
  LPos := System.Pos(KMark, AInput);
  if LPos = 0 then
    Exit;
  LPos := System.Pos('"', AInput, LPos + System.Length(KMark));
  if LPos = 0 then
    Exit;
  LPos := LPos + 1;
  { 到下一个未转义引号 }
  LEnd := LPos;
  while LEnd <= System.Length(AInput) do
  begin
    if (AInput[LEnd] = '"') and ((LEnd = LPos) or (AInput[LEnd - 1] <> '\')) then
      Break;
    Inc(LEnd);
  end;
  Result := System.Copy(AInput, LPos, LEnd - LPos);
  { 首行截断 }
  LPos := System.Pos(#10, Result);
  if LPos > 0 then
    Result := System.Copy(Result, 1, LPos - 1);
end;

{ S32: run_agent 调用 → 子代理条目（S27 配对模式）。
  单遍收集 + Id 索引配对 + 预分配：先计数预分配 Run/Res 数组，一遍填入，
  再对 Run 查 Res 小表（R×Res，免 N+1 全消息重扫）；Result 一次预分配按序填。 }
function TuiSubagentsFromSnapshot(const ASnap: TSessionSnapshot): TSubagentInfoArray;
var
  LM, LP, LI, LN, LRunN, LResN, LCap, LFill: Integer;
  LRunMsg: array of Integer;
  LRunInput: array of string;
  LRunId: array of string;
  LResId: array of string;
  LResOk: array of Boolean;
  LResMsg: array of Integer;
  LFound: Boolean;
  LOk: Boolean;
  LFoundMsg: Integer;
  LOwner: TSubagentInfo;
begin
  Result := nil;
  LRunN := 0;
  LResN := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
    begin
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
        (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'run_agent') then
        Inc(LRunN);
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolResult then
        Inc(LResN);
    end;
  if LRunN = 0 then
    Exit;
  System.SetLength(LRunMsg, LRunN);
  System.SetLength(LRunInput, LRunN);
  System.SetLength(LRunId, LRunN);
  System.SetLength(LResId, LResN);
  System.SetLength(LResOk, LResN);
  System.SetLength(LResMsg, LResN);
  LRunN := 0;
  LResN := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
    begin
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
        (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'run_agent') then
      begin
        LRunMsg[LRunN] := LM;
        LRunInput[LRunN] := string(ASnap.Messages[LM].Parts[LP].ToolUse.Input);
        LRunId[LRunN] := ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        Inc(LRunN);
      end;
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolResult then
      begin
        LResId[LResN] := ASnap.Messages[LM].Parts[LP].ToolResult.Id;
        LResOk[LResN] := ASnap.Messages[LM].Parts[LP].ToolResult.Ok;
        LResMsg[LResN] := LM;
        Inc(LResN);
      end;
    end;
  LCap := LRunN;
  if LCap > kMaxSubagents then
    LCap := kMaxSubagents;
  System.SetLength(Result, LCap);
  LFill := 0;
  for LN := 0 to LRunN - 1 do
  begin
    if LFill >= kMaxSubagents then
      Break;
    LFound := False;
    LOk := True;
    LFoundMsg := LRunMsg[LN];
    for LI := 0 to LResN - 1 do
      if LResId[LI] = LRunId[LN] then
      begin
        if not LFound then
          LFoundMsg := LResMsg[LI];
        LFound := True;
        if not LResOk[LI] then
          LOk := False;
      end;
    if not LFound then
      LOwner.Status := ssRunning
    else if LOk then
      LOwner.Status := ssDone
    else
      LOwner.Status := ssFailed;
    LOwner.Id := 'subagent-' + IntToStr(LN + 1);
    LOwner.Name := SubagentPromptFirstLine(LRunInput[LN]);
    if LOwner.Name = '' then
      LOwner.Name := '(task)';
    LOwner.StartedAt := LRunMsg[LN] * 0.5;
    if LOwner.Status = ssRunning then
      LOwner.DoneAt := 0
    else
      LOwner.DoneAt := LFoundMsg * 0.5;
    LOwner.TokensUsed := 0;
    Result[LFill] := LOwner;
    Inc(LFill);
  end;
  if LFill < LCap then
    System.SetLength(Result, LFill);
end;

{ P2-7 后台 `background:true` 判定（与 runtime.jobs.InputWantsBackground
  同判据：JSON 对象 + `background` 真布尔；坏串/异型即 False，不抛）。 }
function JobInputIsBackground(const AInput: string): Boolean;
var
  LDoc: IJsonDocument;
  LV: TJsonValue;
begin
  Result := False;
  if not (TryJsonParse(AInput, LDoc) and Assigned(LDoc)) then
    Exit;
  if not LDoc.Root.IsObject then
    Exit;
  LV := LDoc.Root.ObjectGet('background');
  Result := LV.IsValid and (LV.Kind = jnkBool) and LV.AsBool;
end;

{ P2-7 后台任务归并实现（见接口注）：先扫 `job:` 回注成小表
  （R×Res，S32 同构），再逐行配对（行下标 LN ↔ run_agent 调用序 LN，
  S32 Id `subagent-<n>` 同源；CallId 必须同时是 `background:true` 项——
  前景项同名 Id 永不误配；`job:` 命名空间即来源证据）。 }
function TuiSubagentsMergeJobs(const ASubs: TSubagentInfoArray;
  const ASnap: TSessionSnapshot): TSubagentInfoArray;
var
  LM, LP, LI, LN, LRunN, LResN: Integer;
  LRunId: array of string;
  LRunBg: array of Boolean;
  LResJob: array of string;
  LResOk: array of Boolean;
begin
  Result := ASubs;
  LRunN := 0;
  LResN := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
    begin
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
        (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'run_agent') then
        Inc(LRunN);
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolResult) and
        (System.Copy(ASnap.Messages[LM].Parts[LP].ToolResult.Id, 1, 4) = 'job:') then
        Inc(LResN);
    end;
  if (LRunN = 0) or (LResN = 0) then
    Exit;
  System.SetLength(LRunId, LRunN);
  System.SetLength(LRunBg, LRunN);
  System.SetLength(LResJob, LResN);
  System.SetLength(LResOk, LResN);
  LRunN := 0;
  LResN := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
    begin
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
        (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'run_agent') then
      begin
        LRunId[LRunN] :=
          ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        LRunBg[LRunN] := JobInputIsBackground(
          string(ASnap.Messages[LM].Parts[LP].ToolUse.Input));
        Inc(LRunN);
      end;
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolResult) and
        (System.Copy(ASnap.Messages[LM].Parts[LP].ToolResult.Id, 1, 4) = 'job:') then
      begin
        LResJob[LResN] := System.Copy(
          ASnap.Messages[LM].Parts[LP].ToolResult.Id, 5,
          System.Length(ASnap.Messages[LM].Parts[LP].ToolResult.Id));
        LResOk[LResN] :=
          ASnap.Messages[LM].Parts[LP].ToolResult.Ok;
        Inc(LResN);
      end;
    end;
  { 原数组不动语义：先整表拷贝再改行（调用方别名不被写穿）。 }
  Result := System.Copy(ASubs, 0, System.Length(ASubs));
  for LN := 0 to System.Length(Result) - 1 do
    for LI := 0 to LResN - 1 do
    begin
      if (LN < LRunN) and LRunBg[LN] and
        (LResJob[LI] = LRunId[LN]) then
      begin
        if LResOk[LI] then
          Result[LN].Status := ssDone
        else
          Result[LN].Status := ssFailed;
        if System.Pos(' (bg)',
          Result[LN].Name) = 0 then
          Result[LN].Name := Result[LN].Name + ' (bg)';
        Break;
      end;
    end;
end;

function TuiTodoFromSnapshot(const ASnap: TSessionSnapshot): TTodoItemArray;
var
  LM, LP, LI, LXA, LXB: Integer;
  LId: string;
  LInFlight: array of Boolean;
  LIdx: Integer;
  LFoundTodo: Boolean;
  LExplicit: TTodoItemArray;
  LDoc: IJsonDocument;
  LItems, LItem, LCV, LSV, LPV: TJsonValue;
  LN, LI2: Integer;
  LStatus, LPriority: string;
begin
  Result := nil;

  { 第一级：最近一次 todo 工具调用（全量替换清单）→ 显式四态。
    历史调用忽略（清单以最新为准）；从未调用过 → 回退派生。 }
  LFoundTodo := False;
  LInFlight := nil;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
         (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'todo') then
      begin
        LFoundTodo := True;
        LExplicit := nil;
        if ASnap.Messages[LM].Parts[LP].ToolUse.Input <> '' then
        begin
          TryJsonParse(ASnap.Messages[LM].Parts[LP].ToolUse.Input, LDoc);
          if Assigned(LDoc) and LDoc.Root.IsObject then
          begin
            LItems := LDoc.Root.ObjectGet('items');
            if LItems.IsValid and (LItems.Kind = jnkArray) then
            begin
              LN := Integer(LItems.ArrayLen);
              if LN > kMaxTodos then
                LN := kMaxTodos;
              System.SetLength(LExplicit, 0);
              for LI2 := 0 to LN - 1 do
              begin
                LItem := LItems.ArrayGet(LI2);
                if (not LItem.IsValid) or (not LItem.IsObject) then
                  Continue;
                LCV := LItem.ObjectGet('content');
                if (not LCV.IsValid) or (LCV.Kind <> jnkString) or
                   (LCV.AsStr.ToString = '') then
                  Continue;
                System.SetLength(LExplicit, System.Length(LExplicit) + 1);
                LExplicit[System.Length(LExplicit) - 1].Content :=
                  LCV.AsStr.ToString;
                LSV := LItem.ObjectGet('status');
                LStatus := 'pending';
                if LSV.IsValid and (LSV.Kind = jnkString) then
                  case LSV.AsStr.ToString of
                    'in_progress', 'completed', 'cancelled':
                      LStatus := LSV.AsStr.ToString;
                  end;
                LExplicit[System.Length(LExplicit) - 1].Status := LStatus;
                LPV := LItem.ObjectGet('priority');
                LPriority := 'medium';
                if LPV.IsValid and (LPV.Kind = jnkString) then
                  case LPV.AsStr.ToString of
                    'high', 'low':
                      LPriority := LPV.AsStr.ToString;
                  end;
                LExplicit[System.Length(LExplicit) - 1].Priority := LPriority;
              end;
            end;
          end;
        end;
        Result := LExplicit;   { 覆盖：最后解析的 = 最近调用 }
      end;
  if LFoundTodo then
    Exit;

  { 第二级（回退）：未配对 tool_use 派生——「进行中工具」视图。
    映射四态：running→in_progress、done→completed、pending→pending。 }
  LIdx := 0;
  { 第一遍：按序登记每个 tool_use 的配对标记 }
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolUse then
      begin
        LId := ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        System.SetLength(LInFlight, System.Length(LInFlight) + 1);
        LInFlight[System.Length(LInFlight) - 1] := True;
        { 配对：同消息内 tool_use 之后的 part；不同消息整条扫描 }
        for LI := LM to System.Length(ASnap.Messages) - 1 do
          if LI = LM then
            for LXA := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
              if (ASnap.Messages[LI].Parts[LXA].Kind = pkToolResult) and
                (ASnap.Messages[LI].Parts[LXA].ToolResult.Id = LId) then
                LInFlight[System.Length(LInFlight) - 1] := False
          else
            for LXB := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
              if (ASnap.Messages[LI].Parts[LXB].Kind = pkToolResult) and
                (ASnap.Messages[LI].Parts[LXB].ToolResult.Id = LId) then
                LInFlight[System.Length(LInFlight) - 1] := False;
      end;
  { 第二遍：重新扫描，未配对 → todo（in_progress）；配对者不显示 }
  LIdx := 0;
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if ASnap.Messages[LM].Parts[LP].Kind = pkToolUse then
      begin
        if (System.Length(LInFlight) > LIdx) and LInFlight[LIdx] then
        begin
          if System.Length(Result) >= kMaxTodos then
            Exit;
          System.SetLength(Result, System.Length(Result) + 1);
          Result[System.Length(Result) - 1].Status := 'in_progress';
          Result[System.Length(Result) - 1].Priority := 'medium';
          Result[System.Length(Result) - 1].Content :=
            ASnap.Messages[LM].Parts[LP].ToolUse.Name;
        end;
        Inc(LIdx);
      end;
end;

{ 刀 22：最近 plan 工具调用 content（宽容解析；最后一次覆盖）。
  B3b：配对失败结果（拒绝/执行错）的提案不展示——回退到最近成功/在飞版本；
  无配对（在飞待批）照常展示（用户要看全文才能批）。denied 记录留事件流。 }
function TuiPlanFromSnapshot(const ASnap: TSessionSnapshot): string;
var
  LM, LP, LQ, LR: Integer;
  LDoc: IJsonDocument;
  LCV: TJsonValue;
  LId: string;
  LDenied, LFound: Boolean;
begin
  Result := '';
  for LM := 0 to System.Length(ASnap.Messages) - 1 do
    for LP := 0 to System.Length(ASnap.Messages[LM].Parts) - 1 do
      if (ASnap.Messages[LM].Parts[LP].Kind = pkToolUse) and
         (ASnap.Messages[LM].Parts[LP].ToolUse.Name = 'plan') then
      begin
        { 配对同 Id 的 tool_result（同消息后部 + 后续消息；S27 同构扫描） }
        LId := ASnap.Messages[LM].Parts[LP].ToolUse.Id;
        LDenied := False;
        LFound := False;
        for LQ := LM to System.Length(ASnap.Messages) - 1 do
        begin
          if LFound then
            Break;
          for LR := 0 to System.Length(ASnap.Messages[LQ].Parts) - 1 do
          begin
            if (LQ = LM) and (LR <= LP) then
              Continue;
            if (ASnap.Messages[LQ].Parts[LR].Kind = pkToolResult) and
               (ASnap.Messages[LQ].Parts[LR].ToolResult.Id = LId) then
            begin
              LDenied := not ASnap.Messages[LQ].Parts[LR].ToolResult.Ok;
              LFound := True;
              Break;
            end;
          end;
        end;
        if LDenied then
          Continue;
        if ASnap.Messages[LM].Parts[LP].ToolUse.Input = '' then
          Continue;
        TryJsonParse(ASnap.Messages[LM].Parts[LP].ToolUse.Input, LDoc);
        if not Assigned(LDoc) then
          Continue;
        if not LDoc.Root.IsObject then
          Continue;
        LCV := LDoc.Root.ObjectGet('content');
        if LCV.IsValid and (LCV.Kind = jnkString) then
          Result := LCV.AsStr.ToString;
      end;
end;

{ P3-bptui：断点调用候选实现（根消息下标定位 → 次 mrUser 截断 → 时序收集；
  Name 空跳过（side 面板同口径）；input 经 string() 原文直通；
  ACap 封顶保 picker 有界）。 }
function TuiBreakpointCands(const AMsgs: array of TMessage;
  const ARootId: string; ACap: Integer): TBreakpointCandArray;
var
  LStart, LEnd, LM, LP, LN: Integer;
  LName: string;
begin
  Result := nil;
  if ACap <= 0 then
    ACap := 64;
  LStart := -1;
  for LM := 0 to System.Length(AMsgs) - 1 do
    if AMsgs[LM].Id = ARootId then
    begin
      LStart := LM;
      Break;
    end;
  if LStart < 0 then
    Exit;
  LEnd := System.Length(AMsgs);
  for LM := LStart + 1 to System.Length(AMsgs) - 1 do
    if AMsgs[LM].Role = mrUser then
    begin
      LEnd := LM;
      Break;
    end;
  LN := 0;
  System.SetLength(Result, 0);
  for LM := LStart to LEnd - 1 do
    for LP := 0 to System.Length(AMsgs[LM].Parts) - 1 do
    begin
      if LN >= ACap then
        Exit;
      if AMsgs[LM].Parts[LP].Kind <> pkToolUse then
        Continue;
      LName := AMsgs[LM].Parts[LP].ToolUse.Name;
      if LName = '' then
        Continue;
      System.SetLength(Result, LN + 1);
      Result[LN].Tool := LName;
      Result[LN].Input := string(AMsgs[LM].Parts[LP].ToolUse.Input);
      Inc(LN);
    end;
end;

{ P3-panel row5：行文解析实现（'no breakpoints'/空即空；'id on|off'
  逗点段逐一切分：段 trim 后按末空格切 id/state；state 经显示词单源
  校验（P2-60，非单源词即坏段跳过）；id 空跳过；ACap 封顶保面板有界）。 }
function TuiBreakpointPanelRowsFromNote(const ANote: string;
  ACap: Integer): TBreakpointPanelRowArray;
var
  LRest, LSeg: string;
  LP, LS, LN: Integer;
  LId, LState: string;
begin
  Result := nil;
  if ACap <= 0 then
    ACap := 64;
  LRest := Trim(ANote);
  if (LRest = '') or (LRest = BreakpointEmptyNoteText) then
    Exit;
  LN := 0;
  while LRest <> '' do
  begin
    LP := System.Pos(',', LRest);
    if LP > 0 then
    begin
      LSeg := Trim(System.Copy(LRest, 1, LP - 1));
      LRest := Trim(System.Copy(LRest, LP + 1, System.Length(LRest)));
    end
    else
    begin
      LSeg := Trim(LRest);
      LRest := '';
    end;
    if LSeg = '' then
      Continue;
    LS := LastDelimiter(' ', LSeg);
    if LS <= 1 then
      Continue;
    LId := Trim(System.Copy(LSeg, 1, LS - 1));
    LState := Trim(System.Copy(LSeg, LS + 1, System.Length(LSeg)));
    if LId = '' then
      Continue;
    if (LState <> BreakpointEnabledStateText(True)) and
      (LState <> BreakpointEnabledStateText(False)) then
      Continue;
    if LN >= ACap then
      Exit;
    System.SetLength(Result, LN + 1);
    Result[LN].Id := LId;
    Result[LN].Enabled := LState = BreakpointEnabledStateText(True);
    Inc(LN);
  end;
end;

{ P2-27 面板 cap 推导实现（见上注）。 }
function TuiBreakpointCappedOf(ARowCount, ACap: Integer): Boolean;
begin
  if ACap <= 0 then
    ACap := 64;
  Result := ARowCount >= ACap;
end;

end.
