{ 分层逐单元审查回归门测：本轮实锤修复的钉子测试。
  每个用例直驱 shipped 单元的真实入口；失败即对应修复回退。 }
program test_review_fixes;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  nextpas.core.text.utf8,
  code888.protocol,
  code888.version,
  code888.runtime.budget,
  code888.provider,
  code888.tools.base,
  code888.tools.truncate,
  code888.promptlib,
  code888.cli.base,
  code888.cli.format,
  code888.cli.parse,
  code888.shared.tokens,
  code888.server.auth,
  code888.tui.motion,
  code888.shared.textfit,
  code888.tui.session.view.geom;

var
  T: TTestSuite;

{ runtime.budget.WeightedTokens 多段累加（曾覆盖只计末段） }
procedure TestWeightedTokensAccumulate;
var
  B: TRuntimeBudget;
  D, Empty: array of TStreamDelta;
begin
  SetLength(D, 3);
  D[0] := Default(TStreamDelta);
  D[0].Kind := sdkMessageEnd;
  D[0].HasUsage := True;
  D[0].Usage.InputTokens := 100;
  D[0].Usage.OutputTokens := 10;
  D[1] := Default(TStreamDelta);
  D[1].Kind := sdkTextDelta;
  D[2] := Default(TStreamDelta);
  D[2].Kind := sdkMessageEnd;
  D[2].HasUsage := True;
  D[2].Usage.InputTokens := 50;
  D[2].Usage.OutputTokens := 5;
  B := TRuntimeBudget.Create;
  try
    CheckEqual(Int64(100 + 10 * 4 + 50 + 5 * 4), B.WeightedTokens(D), 'weighted sum');
    Empty := nil;
    CheckEqual(Int64(0), B.WeightedTokens(Empty), 'empty deltas');
  finally
    B.Free;
  end;
end;

{ DecCompactionBudget 钳零 }
procedure TestCompactionClamp;
var
  B: TRuntimeBudget;
begin
  B := TRuntimeBudget.Create;
  try
    B.SetCompactionBudget(1);
    B.DecCompactionBudget;
    CheckEqual(Int64(0), Int64(B.CompactionBudget), 'dec to zero');
    B.DecCompactionBudget;
    CheckEqual(Int64(0), Int64(B.CompactionBudget), 'clamped at zero');
  finally
    B.Free;
  end;
end;

{ 退避循环内钳帽：大基数不绕回负值（R-series T-PR1：封顶改 ±10% 抖动容差带） }
procedure TestBackoffClamp;
var
  V: Int64;
begin
  V := LLMRetryBackoffMs(20, High(Int64) div 2);
  CheckTrue((V >= 9000) and (V <= CODE888_LLM_RETRY_CAP_MS), 'huge base capped band');
  CheckTrue(LLMRetryBackoffMs(30, 1000) >= 0, 'no negative backoff');
  CheckTrue(LLMRetryBackoffMs(1, 200) >= 0, 'base attempt sane');
end;

{ 截断省略数非负 }
procedure TestTruncateNonNegative;
var
  R: TToolResult;
  I: Integer;
begin
  R := Default(TToolResult);
  R.BodyKind := trbText;
  SetLength(R.Text, MAX_TOOL_OUTPUT_BYTES + 10);
  for I := 1 to Length(R.Text) do
    R.Text[I] := 'x';
  TruncateToolResult(R);
  CheckTrue(Pos('truncated', R.Text) > 0, 'marker present');
  CheckTrue(Length(R.Text) > MAX_TOOL_OUTPUT_BYTES, 'marker appended');
  CheckEqual('...[truncated: 10 more bytes]', TruncationMarker(10), 'marker text');
end;

{ promptlib 非法 AMax 早退不抛 }
procedure TestPromptMaxGuard;
begin
  CheckTrue(Length(TuiPromptCandidates('code', plEn, 0)) = 0, 'amax zero');
  CheckTrue(Length(TuiPromptCandidates('code', plEn, -1)) = 0, 'amax negative');
  CheckTrue(Length(TuiPromptCandidates('', plEn, 8)) = 0, 'empty filter');
end;

{ doctor JSON 转义（引号/反斜杠不断信封） }
procedure TestDoctorJsonEscape;
var
  D: TDiagItemArray;
  J: string;
begin
  SetLength(D, 1);
  D[0].Name := 'paths';
  D[0].Detail := 'C:\a"b';
  D[0].Ok := False;
  D[0].Severe := True;
  J := DoctorDiagToJSON(D);
  CheckEqual('{"items":[{"name":"paths","ok":false,"severe":true,"detail":"C:\\a\"b"}]}', J, 'escaped');
  CheckEqual('{"items":[]}', DoctorDiagToJSON(nil), 'empty items');
  { P2-164：terminal 为追加字段；空串 = 旧输出逐字节不变；非对象忽略。 }
  CheckEqual('{"items":[],"terminal":{"issue":"none"}}',
    DoctorDiagToJSON(nil, '{"issue":"none"}'), 'terminal appended');
  CheckEqual('{"items":[]}', DoctorDiagToJSON(nil, 'not-json'),
    'non-object terminal ignored');
end;

{ 回环判定 octet 范围 }
procedure TestLoopback;
begin
  CheckTrue(IsLoopbackAddress('127.0.0.1'), 'loopback');
  CheckTrue(IsLoopbackAddress('localhost'), 'localhost');
  CheckTrue(IsLoopbackAddress('::1'), 'ipv6 loopback');
  CheckTrue(IsLoopbackAddress('127.1.2.3'), 'loopback range');
  CheckTrue(not IsLoopbackAddress('127.999.999.999'), 'octet overflow');
  CheckTrue(not IsLoopbackAddress('192.168.1.1'), 'lan');
  CheckTrue(not IsLoopbackAddress('127.0.0.1.'), 'trailing dot');
  CheckTrue(not IsLoopbackAddress(''), 'empty');
end;

{ 省略截断显示宽守恒 }
procedure TestEllipsisWidth;
var
  S: string;
begin
  S := ClipToWidthEllipsis('abcdefghijklmnopqrstuvwxyz', 10);
  CheckTrue(Integer(StringDisplayWidth(S)) <= 10, 'width bounded');
  CheckTrue(Copy(S, Length(S) - 2, 3) = '…', 'ellipsis suffix');
  CheckEqual('…', ClipToWidthEllipsis('abcdefghijklmnopqrstuvwxyz', 1), 'min width');
  CheckEqual('', ClipToWidthEllipsis('abc', 0), 'zero width');
  CheckEqual('abc', ClipToWidthEllipsis('abc', 10), 'no cut');
  { T3.8：算法单源 code888.shared.textfit.TuiEllipsize——CJK/emoji 整字素、
    不撕 UTF-8、显示宽 ≤ 预算；负宽空串。 }
  S := TuiEllipsize('✖ 1 工具失败 · action: inspect', 10);
  CheckTrue(Integer(StringDisplayWidth(S)) <= 10, 'T3.8 CJK width bounded');
  CheckTrue(UTF8IsValid(PByte(@S[1]), System.Length(S)), 'T3.8 CJK valid UTF-8');
  S := TuiEllipsize('👨‍👩‍👧‍👦 family emoji tail', 6);
  CheckTrue(Integer(StringDisplayWidth(S)) <= 6, 'T3.8 emoji width bounded');
  CheckTrue(UTF8IsValid(PByte(@S[1]), System.Length(S)), 'T3.8 emoji valid UTF-8');
  CheckEqual('', TuiEllipsize('abc', -1), 'T3.8 negative width empty');
end;

{ token 紧凑串语义钉（G15 中间层 tree.tokens 已删；
  此处只钉单源语义，parity 由 test_superset + test_tree 双钉） }
procedure TestTokensSingle;
begin
  CheckEqual('1.05K', code888.shared.tokens.FormatTokensCompact(1050), 'closeout 1050');
  CheckEqual('1000K', code888.shared.tokens.FormatTokensCompact(999999), 'carry 999999');
  CheckEqual('0', code888.shared.tokens.FormatTokensCompact(-5), 'negative clamp');
  CheckEqual('0', code888.shared.tokens.FormatTokensCompact(0), 'zero');
end;

{ 鉴权 token 形态 }
procedure TestAuthToken;
var
  A, B: string;
begin
  A := RandomHexToken;
  B := RandomHexToken;
  CheckEqual(Int64(64), Int64(Length(A)), 'token hex len');
  CheckTrue(A <> B, 'tokens differ');
end;

{ spinner 整周期 }
procedure TestSpinner;
begin
  CheckEqual(Int64(0), Int64(SpinnerFrame(0)), 'frame zero');
  CheckEqual(Int64(0), Int64(SpinnerFrame(QWord(CODE888_TUI_SPINNER_COUNT))), 'wrap');
end;

begin
  T := TTestSuite.Create('review fixes (layered audit)');
  T.Test('weighted tokens', @TestWeightedTokensAccumulate);
  T.Test('compaction clamp', @TestCompactionClamp);
  T.Test('backoff clamp', @TestBackoffClamp);
  T.Test('truncate nonneg', @TestTruncateNonNegative);
  T.Test('prompt guard', @TestPromptMaxGuard);
  T.Test('doctor json', @TestDoctorJsonEscape);
  T.Test('loopback', @TestLoopback);
  T.Test('ellipsis', @TestEllipsisWidth);
  T.Test('tokens single', @TestTokensSingle);
  T.Test('auth token', @TestAuthToken);
  T.Test('spinner', @TestSpinner);
  if not T.Run then Halt(1);
end.
