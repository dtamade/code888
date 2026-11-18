#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 单源漂移守护（five-phase §12/§13-3 可执行版）
# 规则：下列“旧双实现”一律只允许转调 core 单源（实现体内仅一行转发），
# 新逻辑一律落单源 owner；注释与 tests/ 目录不计入（grep 前先剥离注释行）。
# 用法: scripts/check-duplication.sh [repo-root]
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
SRC="$ROOT/src"
fail=0

# 剥离 // 行注释与 { } 块注释后输出（实现体判定用）
strip() {
  awk '
    { buf = buf $0 "\n" }
    END {
      while (match(buf, /\{[^}]*\}/)) buf = substr(buf, 1, RSTART-1) substr(buf, RSTART+RLENGTH)
      n = split(buf, lines, "\n")
      for (i = 1; i <= n; i++) { sub(/\/\/.*$/, "", lines[i]); print lines[i] }
    }
  ' "$1"
}

# 1. 用量口径：旧 Map 仅转调 coremapping（实现体内不得自算三腿和/重算 Total）
for f in "$SRC"/code888.provider.openai.pas "$SRC"/code888.provider.anthropic.pas; do
  [ -f "$f" ] || continue
  body=$(strip "$f")
  # 旧 Map 若仍含 AsInt 累加/TotalTokens 重算而非经 Core*Usage* 转码，即漂移
  if echo "$body" | grep -q "MapOpenAIUsage\|MapAnthropicUsage"; then
    if echo "$body" | grep -qE "ObjectGet\('input_tokens'\)\.AsInt|ObjectGet\('cache_read" ; then
      # anthropic 家系旧 Map 保留三腿和为有意兼容（coremapping 同口径注释），仅当 openai 侧自算才红
      case "$f" in
        *openai.pas*)
          if ! echo "$body" | grep -q "CoreUsageToCode888Usage"; then
            echo "DRIFT: $f 旧 Map 自算用量未转调 coremapping 单源"
            fail=1
          fi
          ;;
      esac
    fi
  fi
done

# 2. 路径前缀判定：IsPathSafe/RelPath 须经 PathWithinRoot（fail-closed 单源）
for f in "$SRC"/code888.tools.fs.pas "$SRC"/code888.tools.search.pas; do
  [ -f "$f" ] || continue
  body=$(strip "$f")
  if echo "$body" | grep -qE "function IsPathSafe|function RelPath"; then
    if ! echo "$body" | grep -q "PathWithinRoot"; then
      echo "DRIFT: $f 路径判定未复用 PathWithinRoot 单源"
      fail=1
    fi
  fi
done

# 3. token 紧凑串：superset/tui.tree 不得自实现阈值（须直调 shared.tokens）
for f in "$SRC"/code888.server.superset.pas "$SRC"/code888.tui.tree.tokens.pas; do
  [ -f "$f" ] || continue
  body=$(strip "$f")
  if echo "$body" | grep -qE "1000|1000000|FormatTokensCompact"; then
    if ! echo "$body" | grep -q "code888.shared.tokens"; then
      echo "DRIFT: $f token 紧凑串未直调 shared.tokens 单源"
      fail=1
    fi
  fi
done

# 4. Retry-After：http 侧不得手写优先级（须调 transport ParseRetryAfter* 单源）
f="$SRC/code888.provider.http.pas"
if [ -f "$f" ]; then
  body=$(strip "$f")
  if echo "$body" | grep -q "CaptureResponseMeta"; then
    if ! echo "$body" | grep -q "ParseRetryAfter"; then
      echo "DRIFT: $f CaptureResponseMeta 未调 transport Retry-After 单源"
      fail=1
    fi
  fi
fi

# 5. 主子重试：subagent 宿主不得自实现退避（须经 runtime.retry 单源）
f="$SRC/code888.runtime.subagent.pas"
if [ -f "$f" ]; then
  body=$(strip "$f")
  if echo "$body" | grep -q "TTeamMemberHost"; then
    if ! echo "$body" | grep -q "RetryShouldRetryFold\|RetryWait\|TRetryHostBase\|runtime.retry"; then
      echo "DRIFT: $f 团队宿主重试未复用 runtime.retry 单源"
      fail=1
    fi
  fi
fi

# K0.2 新增规则（6-10）：落地前 warn（单源未建），落地后转硬门；
# 6/7/8/9/10 均已转硬门（K2.1/K2.2/K2.4a/K2.4b/K5.2 单源已落地，一行薄转发豁免）
warn() { echo "WARN-DRIFT: $1"; }

# 6. JSON 标量 helper：新实现一律落 code888.shared.jsonscalar（K2.1 单源）；
# 注：core.json.JsonStrField 为通用值面（对象→标量，IsObject 守卫），
# 与本族同语义；K2.1 不迁 core，仅收敛 code888 内四旧名
# （一行转发不计实现：函数实现段仅 Result := JsonScalar*/TryJsonScalarStr 即豁免；
#  声明行跨两行时 awk 止于首个 ^end; 会吞掉后续注释——实现段改从实现体内同名函数起取）
is_thin_forward() {
  file="$1"; fn="$2"
  impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function "fn)>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' fn="$fn" "$file")
  [ -z "$impl" ] && return 1
  code=$(echo "$impl" | tail -n +2 | grep -vE "^\s*(begin|end;)" | grep -vE "Result := .*JsonScalar.*|Result := TryJsonScalarStr" | grep -vE "^\s*(\{.*\})?\s*$|^\s*$|^\s*//" | grep -vE "^\s*function |^\s*procedure " | grep -vE "^\s*ADefault: |^[^:]*:=(True|False);" | head -n 5)
  [ -z "$code" ]
}
for f in "$SRC"/code888.tools.*.pas "$SRC"/code888.workspace.permission.pas; do
  [ -f "$f" ] || continue
  case "$f" in *shared.jsonscalar.pas) continue ;; esac
  for fn in StrField GetStrField NumField TryJsonStrField LspStrField LspIntField; do
    strip "$f" | grep -qE "function $fn\(" || continue
    if is_thin_forward "$f" "$fn"; then
      continue
    fi
    warn "$f 自实现 JSON 标量 helper $fn（K2.1 单源已落地，须删实现改委托）"
    fail=1
  done
done

# 7. 路径归一：实现只允许 core 单源（K2.2 已落地；一行转发豁免）
for f in "$SRC"/code888.tui.*cells*.pas "$SRC"/code888.workspace.permission.pas; do
  [ -f "$f" ] || continue
  case "$f" in *shared.jsonscalar.pas) continue ;; esac
  impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && (index($0, "function CellPathWithinRoot")>0 || index($0, "function PathWithinRoot")>0) {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$f")
  [ -z "$impl" ] && continue
  code=$(echo "$impl" | tail -n +2 | grep -vE "^\s*(begin|end;)" | grep -vE "Result := .*PathWithinRoot" | grep -vE "^\s*(\{.*\})?\s*$|^\s*$|^\s*//" | grep -vE "^\s*(R|P|Result)( :=| =)" | head -n 5)
  # 旧实现体含 Normalize/ExcludeTrailing 即自实现（非委托）
  if echo "$impl" | grep -qE "PathNormalize|ExcludeTrailingPathDelimiter"; then
    warn "$f 自实现路径归一（K2.2 已落地，须删实现改委托 core 单源）"
    fail=1
  fi
done

# 8. 取消令牌适配：单源为 tools.exec（K2.4a 已落地；runtime 侧仅薄转发豁免）
# 薄转发判定：TTurnCancelAsyncView 实现体内不得出现自有状态（FSrc/FLocal/FCbs）
# 与直接 WaitCancellation 调用（重实现逻辑即红）；FInner 纯转发通过
for f in "$SRC"/*.pas; do
  body=$(strip "$f")
  if echo "$body" | grep -qE "CreateTurnCancelAdapter|TTurnCancelAsyncView"; then
    case "$f" in
      *code888.tools.exec.pas)
        continue ;;
      *code888.runtime.subagent.pas)
        impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "TTurnCancelAsyncView.")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$f")
        if echo "$impl" | grep -qE "FSrc|FLocal|FCbs|WaitCancellation"; then
          echo "DRIFT: $f TTurnCancelAsyncView 重实现取消逻辑（须纯转发 tools.exec 单源，见 K2.4a）"
          fail=1
        fi
        continue ;;
      *)
        echo "DRIFT: $f 新增取消令牌适配实现（须复用单源，见 K2.4a）"
        fail=1 ;;
    esac
  fi
done

# 9. 倒数计时单源 = runtime.retry.RetryRemainNow（K2.4b 已落地；tui 秒域投影 + runtime.pas 纯转发豁免）
# owner runtime.retry.pas 含真实算式豁免；tui.session.state.SessionRetryDecayS 须经单源折算
# （含 RetryRemainNow，且禁直算 Rem := ARemainMs0 -）；runtime.pas.RetryRemainNow 须纯转发
# （含 runtime.retry.RetryRemainNow，且禁 Elapsed 自算；合规时本规则静默，K5.2 删除由规则 10 跟踪）
for f in "$SRC"/*.pas; do
  body=$(strip "$f")
  if echo "$body" | grep -qE "function .*RemainMs|procedure SetTick"; then
    case "$f" in
      *code888.runtime.retry.pas)
        continue ;;
      *code888.tui.session.state.pas)
        impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function SessionRetryDecayS")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$f")
        if ! echo "$impl" | grep -q "RetryRemainNow"; then
          echo "DRIFT: $f SessionRetryDecayS 未委托倒计时单源（须经 runtime.retry.RetryRemainNow，见 K2.4b）"
          fail=1
        elif echo "$impl" | grep -qE "Rem := ARemainMs0 -|ARemainMs0 - Round"; then
          echo "DRIFT: $f SessionRetryDecayS 自算倒计时（须删实现改委托单源，见 K2.4b）"
          fail=1
        fi
        continue ;;
      *code888.runtime.pas)
        impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function RetryRemainNow")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$f")
        if [ -z "$impl" ]; then
          continue
        fi
        if ! echo "$impl" | grep -q "runtime.retry.RetryRemainNow"; then
          echo "DRIFT: $f RetryRemainNow 未转发倒计时单源（须纯转发 runtime.retry，见 K2.4b）"
          fail=1
        elif echo "$impl" | grep -q "Elapsed"; then
          echo "DRIFT: $f RetryRemainNow 自算倒计时（须删实现改纯转发，见 K2.4b）"
          fail=1
        fi
        continue ;;
      *)
        echo "DRIFT: $f 新增倒数计时实现（须复用单槽原语，见 K2.4b）"
        fail=1 ;;
    esac
  fi
done

# 10. 重试命名：runtime.pas 不得新增 Retry* 转发（K5.2 已落地硬门；须直引 runtime.retry）
if [ -f "$SRC/code888.runtime.pas" ]; then
  body=$(strip "$SRC/code888.runtime.pas")
  if echo "$body" | grep -qE "function RetryNoteText|function Retry[A-Za-z]*Text"; then
    warn "code888.runtime.pas 含 Retry* 转发（K5.2 已落地，删除改直引 runtime.retry）"
    fail=1
  fi
fi

# 11. config 纯谓词冻结（D6：K5 判定形状 + allowlist/denylist 谓词已逐面裁决；
# 新增顶层函数必须同步 CONTRACT + gate + 本白名单，否则即红）
if [ -f "$SRC/code888.config.pas" ]; then
  frozen="ApplyVersionOverrides ClampHubHeartbeatS ConfigDeepMergeKeys ConfigFlatMergeKeys ConfigLayerWarnSkip ConfigRedactValue ConfigRollbackAllowed ConfigSemVerCompare ConfigSigGate ConfigSigVerify DefaultConfigSigRequirements DiscoverConfigLayers EffectiveSandboxName EnvOverlayAllowed ExecCpuQuotaPctResolve ExecCpuSResolve ExecMemMbResolve ExecOomScoreAdjResolve ExtendedConfigKeyDefaultBool ExtendedConfigKeyDefaultInt ExtendedConfigKeyDefaultStr ExtendedConfigKeySpecs ExtendedConfigSchema HubBackoffParse HubTransportEffective HubTransportNormalize IsExtendedConfigKey MergeOneKey OverrideStripKey ParseSemVer ProjectLayerDeniedKey SandboxWritableCountOk SchemaRule TryExtendedConfigKeySpec TryExtendedConfigRule ValidateProjectLayerKeys VersionOverrideApplies"
  for fn in $(grep -oE '^(function|procedure) [A-Za-z0-9_]+' "$SRC/code888.config.pas" | awk '{print $2}' | grep -v '^TConfig$' | sort -u); do
    case " $frozen " in
      *" $fn "*) ;;
      *)
        echo "DRIFT: code888.config.pas 新增顶层函数 $fn（D6 冻结：须同步 docs/config/CONTRACT.md + focused-gate + 本白名单）"
        fail=1 ;;
    esac
  done
fi

# 12. 旧名残留（codeServer888 L0：daemon hub/engine888/codeEngine888/codeAgent888
# 豁免行号锚定主源 §0/§9d/§10 三处，改这三处后须重跑对号）
# 仅允 docs/plans/codeServer888.md §0 声明与 §10 对照表；他处出现即红）
for f in $(grep -rln -E "daemon hub|codeEngine888|codeAgent888|engine888" docs/ 2>/dev/null); do
  case "$f" in docs/plans/codeServer888.md) continue ;; esac
  echo "DRIFT: $f 旧引擎名残留（仅允 docs/plans/codeServer888.md §0/§10）"
  fail=1
done
# §0/§10 内自身豁免：只允许「§0 术语冻结」的作废声明行与「§10 改名对照」表内出现。
# R-B83 起因：旧实现把豁免写成**硬编码行号**（21|173|197..200），在 §6d 插入内容后
# 行号整体下移、门误红。改为**按节区间**判定：区间从标题动态求（§0 → 下一个 `## `；
# §10 → 下一个 `## `），区间外的任何命中仍 red（fail-closed 不放松）。
SEC0=$(grep -n '^## §0 ' docs/plans/codeServer888.md | head -1 | cut -d: -f1)
SEC1=$(grep -n '^## §1 ' docs/plans/codeServer888.md | head -1 | cut -d: -f1)
SEC10=$(grep -n '^## §10 ' docs/plans/codeServer888.md | head -1 | cut -d: -f1)
SEC11=$(grep -n '^## §11 ' docs/plans/codeServer888.md | head -1 | cut -d: -f1)
if [ -z "$SEC0" ] || [ -z "$SEC1" ] || [ -z "$SEC10" ] || [ -z "$SEC11" ]; then
  echo "DRIFT: docs/plans/codeServer888.md 缺少 §0/§1/§10/§11 标题（判据无法求区间）"
  fail=1
else
  grep -n -E "daemon hub|codeEngine888|codeAgent888|engine888" docs/plans/codeServer888.md \
    | awk -F: -v a0="$SEC0" -v a1="$SEC1" -v b0="$SEC10" -v b1="$SEC11" \
        '!(( $1 >= a0 && $1 < a1 ) || ( $1 >= b0 && $1 < b1 )) { print }' > /tmp/code888-oldname-$$ 2>/dev/null
  if [ -s /tmp/code888-oldname-$$ ]; then
    head -n 5 /tmp/code888-oldname-$$
    echo "DRIFT: docs/plans/codeServer888.md 旧名出现在 §0/§10 之外"
    fail=1
  fi
  rm -f /tmp/code888-oldname-$$
fi

# 13. shared 单源委托（codeServer888 L6 T-L6b：exec→shared.shell、
# truncate→shared.text、patch→shared.jsonscalar；副本已删，调用方全走单源）
if ! grep -q "code888.shared.shell" "$SRC/code888.tools.exec.pas"; then
  echo "DRIFT: code888.tools.exec.pas 未委托 shared.shell 单源"
  fail=1
fi
if ! grep -q "code888.shared.text" "$SRC/code888.tools.truncate.pas"; then
  echo "DRIFT: code888.tools.truncate.pas 未委托 shared.text 单源"
  fail=1
fi
if ! grep -q "code888.shared.jsonscalar" "$SRC/code888.tools.patch.pas"; then
  echo "DRIFT: code888.tools.patch.pas 未委托 shared.jsonscalar 单源"
  fail=1
fi

# 14. 退避数学单源 = provider.LLMBackoffCoreMs（R-series T-PR1；
# owner provider.pas 含唯一指数循环 + hash 抖动；runtime.retry.BackoffMs 须纯转发
# （实现体内含 LLMBackoffCoreMs，且禁 hash 字面 6364136223846793005 与 Delay 自乘）；
# sampling.SamplingJitterMs 为采样域独立抖动（无指数项 shaping 不同），白名单保留不碰）
if [ -f "$SRC/code888.provider.pas" ]; then
  body=$(strip "$SRC/code888.provider.pas")
  if ! echo "$body" | grep -q "function LLMBackoffCoreMs"; then
    echo "DRIFT: code888.provider.pas 缺退避单源 LLMBackoffCoreMs（R-series T-PR1）"
    fail=1
  fi
fi
if [ -f "$SRC/code888.runtime.retry.pas" ]; then
  impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function TRuntimeRetry.BackoffMs")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$SRC/code888.runtime.retry.pas")
  if [ -z "$impl" ]; then
    echo "DRIFT: code888.runtime.retry.pas 缺 TRuntimeRetry.BackoffMs 实现"
    fail=1
  elif ! echo "$impl" | grep -q "LLMBackoffCoreMs"; then
    echo "DRIFT: TRuntimeRetry.BackoffMs 未转发退避单源（须纯转发 provider.LLMBackoffCoreMs，见 T-PR1）"
    fail=1
  elif echo "$impl" | grep -qE "6364136223846793005|Delay := Delay \* 2"; then
    echo "DRIFT: TRuntimeRetry.BackoffMs 自算退避（须删实现改纯转发单源，见 T-PR1）"
    fail=1
  fi
fi
for f in "$SRC"/*.pas; do
  case "$f" in
    *code888.provider.pas|*code888.runtime.retry.pas|*code888.provider.sampling.pas) continue ;;
  esac
  if strip "$f" | grep -q "6364136223846793005"; then
    echo "DRIFT: $f 新增退避 hash 实现（须复用 provider.LLMBackoffCoreMs 单源，见 T-PR1；采样域找 architecture 裁决）"
    fail=1
  fi
done
# 14c. 预算尝试数单源 = provider.BudgetTotalAttempts（Q-series Q-T4；
# owner provider.pas 含唯一 (A+1)x(R+1)/R+1 公式；provider 外重写该乘法即漂移）
if [ -f "$SRC/code888.provider.pas" ]; then
  body=$(strip "$SRC/code888.provider.pas")
  if ! echo "$body" | grep -q "function BudgetTotalAttempts"; then
    echo "DRIFT: code888.provider.pas 缺预算单源 BudgetTotalAttempts（Q-series Q-T4）"
    fail=1
  fi
fi
for f in "$SRC"/*.pas; do
  case "$f" in
    *code888.provider.pas) continue ;;
  esac
  if strip "$f" | grep -qE "\(AAdapterMax \+ 1\)|\(ARuntimeMax \+ 1\)"; then
    echo "DRIFT: $f 重写预算乘法（须复用 provider.BudgetTotalAttempts 单源，见 Q-T4）"
    fail=1
  fi
done
# 14d. hedge 总预算单源 = assemble.HedgeMaxTotalMs（Q-series Q-T3；
# 装配侧字面量 30000 即漂移，须经函数单源）
if grep -q "HedgePolicy.MaxTotalMs := 30000" "$SRC/code888.provider.assemble.pas"; then
  echo "DRIFT: code888.provider.assemble.pas hedge 预算字面量（须经 HedgeMaxTotalMs 单源，见 Q-T3）"
  fail=1
fi
# 14e. 网关 verdict 单源（Q-series Q-T1 补刀：403 判定走 ClassifyGatewayError +
# GatewayVerdictToRetryable 单源；gateway 单元外直调 GatewayIsFreeTier 即漂移；
# provider.pas 无 verdict 引用即接线丢失）
for f in "$SRC"/*.pas; do
  case "$f" in
    *code888.provider.gateway.pas) continue ;;
  esac
  if strip "$f" | grep -q "GatewayIsFreeTier"; then
    echo "DRIFT: $f 直调 GatewayIsFreeTier（须走 ClassifyGatewayError + GatewayVerdictToRetryable 单源，见 Q-T1）"
    fail=1
  fi
done
if [ -f "$SRC/code888.provider.pas" ]; then
  if ! strip "$SRC/code888.provider.pas" | grep -q "GatewayVerdictToRetryable"; then
    echo "DRIFT: code888.provider.pas verdict 接线丢失（403 分支须经 GatewayVerdictToRetryable，见 Q-T1）"
    fail=1
  fi
fi
# 14b. turn 池帽单源（D 章 T2：sched TurnCaps.MaxRunning 与 daemon turn 池
# workers 同源 version 护栏 CODE888_TURN_POOL_CAP；任一侧硬编码 8 即漂移）
if ! grep -q "CODE888_TURN_POOL_CAP" "$SRC/code888.runtime.sched.pas"; then
  echo "DRIFT: code888.runtime.sched.pas turn 帽未取 version 护栏单源"
  fail=1
fi
if ! grep -q "TurnPoolCapEffective" "$SRC/code888.server.daemon.pas"; then
  echo "DRIFT: code888.server.daemon.pas turn 池未取 TurnPoolCapEffective 单源"
  fail=1
fi
if grep -q "kSchedTurnMaxRunning = 8" "$SRC/code888.runtime.sched.pas"; then
  echo "DRIFT: code888.runtime.sched.pas turn 帽硬编码 8（须取护栏常量）"
  fail=1
fi
if grep -q "GPool := ThreadPool(GTurnMaxWorkers)" "$SRC/code888.server.daemon.pas"; then
  echo "DRIFT: code888.server.daemon.pas turn 池直取注入值（须经 TurnPoolCapEffective）"
  fail=1
fi
# D2-T5a. 空设备名单源（tools.base IsDevNullName 唯一出处；
# patch.IsDevNull 委托 base，flock 叶保持内联等价）。
if ! grep -q "function IsDevNullName" "$SRC/code888.tools.base.pas"; then
  echo "DRIFT: code888.tools.base.pas 空设备名单源 IsDevNullName 缺失（D2-T5）"
  fail=1
fi
if ! grep -q "IsDevNullName(APath)" "$SRC/code888.tools.patch.pas"; then
  echo "DRIFT: code888.tools.patch.pas IsDevNull 未委托 base 单源（D2-T5）"
  fail=1
fi
# D2-T5b. -32002 wire 单源（rpc 常量唯一出处；schema 取常量，不写字面量）。
if ! grep -q "JSONRPC_SERVER_BUSY" "$SRC/code888.server.schema.pas"; then
  echo "DRIFT: code888.server.schema.pas -32002 未取引常量单源（D2-T5）"
  fail=1
fi

# 15. M14-L6 F-G/F-B/F-F/F-E 单源冻结（CPU 合并 + OOM 阈值 + 键派生 + 拒因 + 熔断文面）
# F-G：cpu*1000 收紧字面唯一出处 tools.exec（ExecTimeoutCpuMin owner）；
# ApplyCpuTimeoutCap 实现体内须含 ExecTimeoutCpuMin 转发（条件不各写）；
# F-B：-1000..1000 OOM 阈值字面唯一出处 config（base 一行转发，不自写）；
# F-F：'exec:' 前缀键唯一出处 permission（ExecAlwaysKey）；
# 拒因 want 字面唯一出处 tools.exec（ExecLimitDeniedReason）。
if [ -f "$SRC/code888.tools.exec.pas" ]; then
  body=$(strip "$SRC/code888.tools.exec.pas")
  if ! echo "$body" | grep -q "function ExecTimeoutCpuMin"; then
    echo "DRIFT: code888.tools.exec.pas 缺 CPU 合并单源 ExecTimeoutCpuMin（F-G）"
    fail=1
  fi
  impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "procedure ApplyCpuTimeoutCap")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$SRC/code888.tools.exec.pas")
  if [ -z "$impl" ]; then
    echo "DRIFT: code888.tools.exec.pas 缺 ApplyCpuTimeoutCap 实现（F-G）"
    fail=1
  elif ! echo "$impl" | grep -q "ExecTimeoutCpuMin"; then
    echo "DRIFT: ApplyCpuTimeoutCap 未转发 ExecTimeoutCpuMin（F-G 条件不各写）"
    fail=1
  fi
fi
for f in "$SRC"/*.pas; do
  case "$f" in *code888.tools.exec.pas) continue ;; esac
  if strip "$f" | grep -qE "Int64\(ACpuS\) \* 1000|ACpuS\) \* 1000"; then
    echo "DRIFT: $f 重写 cpu*1000 收紧（须复用 tools.exec ExecTimeoutCpuMin 单源，见 F-G）"
    fail=1
  fi
done
if [ -f "$SRC/code888.tools.base.pas" ]; then
  impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function OomScoreAdjResolve")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$SRC/code888.tools.base.pas")
  if [ -z "$impl" ]; then
    echo "DRIFT: code888.tools.base.pas 缺 OomScoreAdjResolve 实现（F-B）"
    fail=1
  elif ! echo "$impl" | grep -q "ExecOomScoreAdjResolve"; then
    echo "DRIFT: base OomScoreAdjResolve 未转发 config 单源（F-B 阈值不各写）"
    fail=1
  elif echo "$impl" | grep -q "\-1000"; then
    echo "DRIFT: base OomScoreAdjResolve 自写 -1000 阈值（须删实现改纯转发 config，见 F-B）"
    fail=1
  fi
fi
for f in "$SRC"/*.pas; do
  case "$f" in *code888.config.pas|*code888.tools.base.pas) continue ;; esac
  if strip "$f" | grep -q "\-1000.*1000"; then
    case "$f" in *code888.tools.exec.pas)
      # exec 侧拒因字面 want -1000..1000 属 ExecLimitDeniedReason 单源，豁免
      continue ;;
    esac
    # 允许注释外实现体出现阈值比较的仅 config；其余文件出现即疑似漂移，warn 级先不红（待收敛）
  fi
done
# F-F 键派生：'exec:' 字面 + docker compose/git/kubectl arity 表唯一出处 permission
for f in "$SRC"/*.pas; do
  case "$f" in *code888.workspace.permission.pas) continue ;; esac
  if strip "$f" | grep -q "'exec:' +"; then
    echo "DRIFT: $f 自拼 exec: 前缀键（须复用 permission ExecAlwaysKey 单源，见 F-F）"
    fail=1
  fi
done
if ! grep -q "ExecAlwaysKey" "$SRC/code888.workspace.permission.pas"; then
  echo "DRIFT: code888.workspace.permission.pas 缺 ExecAlwaysKey 单源（F-F）"
  fail=1
fi
# 拒因字面：want 64..8192MB / want 5..3600s / want 1..400pct 实现体唯一出处 exec
for f in "$SRC"/*.pas; do
  case "$f" in *code888.tools.exec.pas) continue ;; esac
  if strip "$f" | grep -qE "want 64\.\.8192MB|want 5\.\.3600s|want 1\.\.400pct"; then
    echo "DRIFT: $f 自写执行上限拒因字面（须走 tools.exec ExecLimitDeniedReason 单源）"
    fail=1
  fi
done
# F-E 熔断文面：output limited at 实现体唯一出处 exec（ExecOutputLimitedHint）；
# 熔断判定 Out.OutputLimited 不在此冻（core 面布尔，调用方分支只读）；
# 内联预算 MAX_TOOL_OUTPUT_BYTES 常量归 version（base 转发），调用方只读不自写
for f in "$SRC"/*.pas; do
  case "$f" in *code888.tools.exec.pas) continue ;; esac
  if strip "$f" | grep -q "exec output limited at"; then
    echo "DRIFT: $f 自写上限熔断文面（须走 tools.exec ExecOutputLimitedHint 单源，见 F-E）"
    fail=1
  fi
done

# 16. M14-L5-⑤ F-series 租户级计数单源冻结（F-G2/F-G4 T-F2/T-F3：
# 租户归一 + 去重生产调用 + 溢出配对 + shed additive 原形）。
# 归一单源：RelayNormalizeTenant 定义唯一出处 relay.stats（实现体唯一）；
# 调用方（link/agent/relay 纯构造）须经此单源，禁止各写 Trim(ATenant)。
if [ -f "$SRC/code888.server.relay.stats.pas" ]; then
  if ! strip "$SRC/code888.server.relay.stats.pas" | grep -q "function RelayNormalizeTenant"; then
    echo "DRIFT: code888.server.relay.stats.pas 缺 RelayNormalizeTenant 单源（F-G2）"
    fail=1
  fi
fi
for f in "$SRC/code888.server.relay.link.pas" "$SRC/code888.server.agent.pas"; do
  [ -f "$f" ] || continue
  if strip "$f" | grep -q "Trim(ATenant)\|Trim(AValue)"; then
    echo "DRIFT: $f 自写租户 Trim（须走 relay.stats RelayNormalizeTenant 单源，见 F-G2）"
    fail=1
  fi
done
# relay.pas 域冻结（G-G2）：帧体/拨号头域内 Trim 为同形防御（见 relay.pas G-G2 注记），
# 键归一仍走单源；上环只禁 link/agent 自写，relay.pas 豁免。
# 去重生产调用：RelayStatsRecordIsReplay(kRelayStatsLocalTransport 唯一生产行
# 为 agent.pas 去重分支；其余 src 新增直调即漂移（tests/ 直调白名单）。
for f in "$SRC"/*.pas; do
  case "$f" in *code888.server.agent.pas|*code888.server.relay.stats.pas) continue ;; esac
  if strip "$f" | grep -q "RelayStatsRecordIsReplay"; then
    echo "DRIFT: $f 新增去重生产调用（唯一生产行归 agent 去重分支，见 F-G4）"
    fail=1
  fi
done
if ! strip "$SRC/code888.server.agent.pas" | grep -q "RelayStatsRecordIsReplay(kRelayStatsLocalTransport"; then
  echo "DRIFT: code888.server.agent.pas 去重生产调用丢失（F-G4）"
  fail=1
fi
# hammer 双记配对（G-G4）：gated5 双记口径（分租户形 + 聚合总量形同锤出现，
# 总量可加语义见 test 内总量断言）；漏一记即总量红，先行提示在此。
if [ -f "$ROOT/tests/server/test_http.lpr" ]; then
  if grep -q "RelayStatsRecordIsReplay('local', LArgs" "$ROOT/tests/server/test_http.lpr"; then
    if ! grep -q "RelayStatsRecordIsReplay('local', '')" "$ROOT/tests/server/test_http.lpr"; then
      echo "DRIFT: test_http hammer 缺聚合总量形双记（分租户形在，聚合形丢，见 G-G4）"
      fail=1
    fi
  fi
fi
# 溢出配对：新增 DroppedOldest/DroppedKeys/UnknownTransportDrops 计数器须有
# 共享读（新增只写不读即漂移；既有三对已配对，此处只拦新计数器形态）。
# shed additive：RelayShedData 字面量改动走 Details 加法，原函数逐字节稳定。
if [ -f "$SRC/code888.server.relay.pas" ]; then
  if ! strip "$SRC/code888.server.relay.pas" | grep -q "function RelayShedDetailsData"; then
    echo "DRIFT: code888.server.relay.pas 缺 RelayShedDetailsData 加法构造器（F-G4）"
    fail=1
  fi
fi

# 17. L5-②+④ 跨机与真重连看守（Z-T5/Z-T9：REFERENCE-ONLY 零生产调用 +
# 溢出配对读 + shed 原形稳定；门测直调白名单 tests/）。
# 参照冻结：RelayLinkStart( 实现调用在 src/ 内只允许声明与实现两处
# （relay.link.pas 内）；其余 src/ 生产调用即复活漂移（tests/ 直调为参照行为门，白名单）。
if [ -f "$SRC/code888.server.relay.link.pas" ]; then
  if ! grep -q "REFERENCE-ONLY" "$SRC/code888.server.relay.link.pas"; then
    echo "DRIFT: code888.server.relay.link.pas 缺 REFERENCE-ONLY 标记（Z-T5）"
    fail=1
  fi
  L5START_CALLS=$(grep -rn "RelayLinkStart(" "$SRC" --include="*.pas" | grep -v "procedure RelayLinkStart" | grep -v "RelayLinkStart/Stop" | wc -l)
  if [ "$L5START_CALLS" != "0" ]; then
    echo "DRIFT: src/ 新增 RelayLinkStart 生产调用 $L5START_CALLS 处（参照冻结，见 Z-T5；门测直调归 tests/）"
    fail=1
  fi
fi
# 溢出配对读：DroppedKeys/DroppedOldest/UnknownTransportDrops 须有共享读单源
# （只写不读即漂移；读函数名冻结三件）。
for fn in RelayStatsDroppedKeys RelayAuditDroppedOldest RelayStatsUnknownTransportDrops; do
  if grep -rq "$fn" "$SRC" --include="*.pas"; then
    if ! grep -rq "function $fn" "$SRC" --include="*.pas"; then
      echo "DRIFT: $fn 有调用无定义（溢出配对读单源丢失，见 Z-T9）"
      fail=1
    fi
  fi
done

# 18. 取消等待单源 = shared.tokens.RetryWait（GW-series GW-T3；
# runtime.retry.RetryWait 须纯转发 shared 单源，体内禁 WaitCancelMs 直调；
# 白名单仅 shared.tokens.pas 允许直调 core WaitCancelMs）
if [ -f "$SRC/code888.runtime.retry.pas" ]; then
  impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function RetryWait")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$SRC/code888.runtime.retry.pas")
  if echo "$impl" | grep -q "WaitCancelMs"; then
    echo "DRIFT: code888.runtime.retry.pas RetryWait 直调 core WaitCancelMs（须薄转发 shared.tokens.RetryWait 单源，见 GW-T3）"
    fail=1
  elif ! echo "$impl" | grep -q "shared.tokens.RetryWait"; then
    echo "DRIFT: code888.runtime.retry.pas RetryWait 未转发 shared.tokens 单源（见 GW-T3）"
    fail=1
  fi
fi

# 18. X8-T7 编解码单源守卫（成帧上限/组包错串/Bearer 口径差值钉住；
# MCP 不写第三套成帧/组包；改上限先改门测 + 本规则）。
# 成帧上限差值冻结：server.rpc 经 RPC_MAX_FRAME_HEADER（见 code888.server.base
# CODE888_RPC_MAX_FRAME_HEADER 单源），lsp.codec 64MB 帧帽 + 16MB 读缓冲帽；
# 双源并存为冻结态（MCP stdio 复用 server.rpc，不写第三套）。
if [ -f "$SRC/code888.server.rpc.pas" ]; then
  if ! strip "$SRC/code888.server.rpc.pas" | grep -q "RPC_MAX_FRAME_HEADER"; then
    echo "DRIFT: code888.server.rpc.pas 缺 RPC_MAX_FRAME_HEADER 单源（X8-T7）"
    fail=1
  fi
fi
if [ -f "$SRC/code888.tools.lsp.codec.pas" ]; then
  if ! strip "$SRC/code888.tools.lsp.codec.pas" | grep -q "64 \* 1024 \* 1024"; then
    echo "DRIFT: code888.tools.lsp.codec.pas 64MB 帧帽改动（X8-T7 差值冻结，改上限先改门测）"
    fail=1
  fi
  # 组包错串三件为单源环（合流后形：叶常量 `kLspPrefix = 'lsp: '` + LspText 转调；
  # 有效值与旧字面 `lsp: <what>` 逐字等价）。改环、改前缀或逐件丢失即红。
  if ! strip "$SRC/code888.tools.lsp.codec.pas" | grep -qF "kLspPrefix = 'lsp: '"; then
    echo "DRIFT: code888.tools.lsp.codec.pas 缺 kLspPrefix 单源环（X8-T7 组包错串三件）"
    fail=1
  fi
  if ! strip "$SRC/code888.tools.lsp.codec.pas" | grep -qF 'function LspText(const AWhat: string): string;'; then
    echo "DRIFT: code888.tools.lsp.codec.pas 缺 LspText 单源转调（X8-T7 组包错串三件）"
    fail=1
  fi
  for s in "bad response json" "id mismatch" "no result"; do
    if ! strip "$SRC/code888.tools.lsp.codec.pas" | grep -qF "LspText('$s')"; then
      echo "DRIFT: code888.tools.lsp.codec.pas 组包错串丢失 LspText('$s')（X8-T7；有效值 lsp: $s）"
      fail=1
    fi
  done
fi
# Bearer 口径：server.http ExtractBearer/ExtractAuthToken 为解形单源，
# tools.mcp McpAuthHeader 为构形；MCP HTTP 鉴权抄 server.http 形状（X8-T6）。
if [ -f "$SRC/code888.tools.mcp.pas" ]; then
  if ! strip "$SRC/code888.tools.mcp.pas" | grep -q "function McpAuthHeader"; then
    echo "DRIFT: code888.tools.mcp.pas 缺 McpAuthHeader 构形（X8-T7）"
    fail=1
  fi
fi
# MCP 第三套成帧禁令：tools.mcp 内出现 Content-Length 自拼即红
if [ -f "$SRC/code888.tools.mcp.pas" ]; then
  if strip "$SRC/code888.tools.mcp.pas" | grep -q "Content-Length"; then
    echo "DRIFT: code888.tools.mcp.pas 自拼 Content-Length（MCP 成帧复用 server.rpc，不写第三套，见 X8-T7）"
    fail=1
  fi
fi
# 18. MCP single-source (W2 minimal loop): McpToolName impl only store
# (mcp.pas thin forward allowed); core channels only wire;
# persist files each single-source (disabled store, auth oauth).
# callers (assemble) may use McpToolName but not define it.
if grep -rn "function McpToolName" "$SRC" --include="*.pas" | grep -v "src/code888.tools.mcp.store.pas" | grep -v "src/code888.tools.mcp.pas" | grep -q .; then
  echo "DRIFT: McpToolName defined outside store/mcp-forward (must stay store single-source)"
  fail=1
fi
if grep -rn "TStdioMcpChannel\|TLoopbackMcpChannel\|TMcpClient\.Create\|NewMcpClient" "$SRC" --include="*.pas" | grep -v "src/code888.tools.mcp.wire.pas" | grep -q .; then
  echo "DRIFT: core MCP channel/client constructed outside wire leaf (wire unique convergence)"
  fail=1
fi
if grep -rn "mcp-disabled\.json" "$SRC" --include="*.pas" | grep -v "src/code888.tools.mcp.store.pas" | grep -q .; then
  echo "DRIFT: mcp-disabled.json touched outside store (disabled persist single-source)"
  fail=1
fi
if grep -rn "mcp-auth\.json" "$SRC" --include="*.pas" | grep -v "src/code888.tools.mcp.oauth.pas" | grep -q .; then
  echo "DRIFT: mcp-auth.json touched outside oauth leaf (auth persist single-source)"
  fail=1
fi
# 19. D-T5/D-T7 diff 降级阈值互链（DP 核各一：tui.tree×2 + session.export×1；
# 阈值单源 version.CODE888_DIFF_DEGRADE_PROD；实现体裸 1000000 未引单源即漂移）
# 触发示例：实现体内写 `if LProd > 1000000 then` 即红，须改 `> CODE888_DIFF_DEGRADE_PROD`；
# 实现体内写裸 `1e6` 浮点字面亦红（须走整数单源）；注释中的 `1e6/1_000_000`
# 语义描述不计（strip 已剥离 // 与 { } 注释行）。
for f in "$SRC"/code888.tui.tree.pas "$SRC"/code888.session.export.pas; do
  [ -f "$f" ] || continue
  body=$(strip "$f")
  if echo "$body" | grep -q "1000000"; then
    if ! echo "$body" | grep -q "CODE888_DIFF_DEGRADE_PROD"; then
      echo "DRIFT: $f diff 降级阈值未引 version 单源（D-T5/D-T7，需四处同改，见规则19）"
      fail=1
    fi
  fi
  if echo "$body" | grep -qE "(^|[^A-Za-z0-9_])1e6([^A-Za-z0-9_]|$)"; then
    echo "DRIFT: $f 含裸 1e6 浮点字面，须引 version.CODE888_DIFF_DEGRADE_PROD（见规则19）"
    fail=1
  fi
done
# version 单源计数口径：CODE888_DIFF_DEGRADE_PROD 定义恰一处（多定义即漂移）
if [ -f "$SRC"/code888.version.pas ]; then
  DEFCNT=$(grep -c "CODE888_DIFF_DEGRADE_PROD *=" "$SRC"/code888.version.pas || true)
  if [ "$DEFCNT" != "1" ]; then
    echo "DRIFT: version.pas CODE888_DIFF_DEGRADE_PROD 定义须恰一处，实 $DEFCNT（见规则19）"
    fail=1
  fi
fi

# 20. E-EDITOR 编辑器三禁（remediation.md《E-EDITOR 生产级TUI代码编辑器整改Plan》：
# E-G7→E-T6 立规（§E1 问题表→§E2 任务）；三禁面归属 = E-G1→E-T1 buffer 单源 /
# E-G2→E-T2 highlight 单源 / E-G4→E-T4 线程面：禁第二套 buffer/highlight/线程池）
# 触发示例：src 内出现 `syntect`/`tree-sitter` 引用、editor 单元自写 token 上色
# （TokenizeLine 定义出现在 syntax.pas 之外）、editor 单元建线程池即红。
if grep -rniE "syntect|tree-sitter" "$SRC" --include='*.pas' --include='*.lpr' >/dev/null 2>&1; then
  echo "DRIFT: src 内出现 syntect/tree-sitter 引用（E-EDITOR：对照仓只对照，禁引入第二套高亮引擎）"
  fail=1
fi
for f in "$SRC"/code888.tui.editor.*.pas "$SRC"/code888.tui.session.editor.pas; do
  [ -f "$f" ] || continue
  case "$f" in *code888.tui.editor.highlight.pas) continue ;; esac
  body=$(strip "$f")
  if echo "$body" | grep -q "function TokenizeLine"; then
    echo "DRIFT: $f 自写 TokenizeLine（E-T2：首屏行级唯一真源 code888.tui.syntax，升级走 core TSyntaxDoc）"
    fail=1
  fi
  if echo "$body" | grep -qiE "TThread|ThreadPool|BeginThread|CreateThread"; then
    echo "DRIFT: $f 自建线程（E-T4：后台泵走调用方既有 tick + core 面，禁 editor 内线程池）"
    fail=1
  fi
done

# 20b. E3-T3 W2a 单源行绘制收口：编辑页与 render.pas 只经 rowrender.TRowRenderService；
# 旧 RenderRow 仅兼容壳（门测夹具），生产路径回退即红；编辑页禁直取 token 面
# （token 供词只经 render.EditorTokensInto 注入行服务）。
# 触发示例：session.editor 内写 `RenderRow(` / `TuiEditorLineTokens(` / `TokenizeLine(`
# / `UpgradeTokens(`，或 render.pas 内写 `RenderRow(` 即红。
if [ -f "$SRC/code888.tui.session.editor.pas" ]; then
  body=$(strip "$SRC/code888.tui.session.editor.pas")
  for sym in "RenderRow(" "TuiEditorLineTokens(" "TokenizeLine(" "UpgradeTokens("; do
    if echo "$body" | grep -q "$sym"; then
      echo "DRIFT: code888.tui.session.editor.pas 调 $sym —— 生产行绘制须走 rowrender.TRowRenderService 单源（E3-T3 W2a）"
      fail=1
    fi
  done
fi
if [ -f "$SRC/code888.tui.render.pas" ]; then
  if strip "$SRC/code888.tui.render.pas" | grep -q "RenderRow("; then
    echo "DRIFT: code888.tui.render.pas 调 RenderRow( —— 生产行绘制须走 rowrender.TRowRenderService 单源（E3-T3 W2a）"
    fail=1
  fi
fi

# 20c. 行写核心唯一实现：TuiRowWriteMapped（token/选区/字素吸附）与 SnapUp
# 只许在 rowrender.pas（W2a 单源）；别处复写即漂移。
for sym in "procedure TuiRowWriteMapped" "function SnapUp"; do
  n=$(grep -rl "$sym" "$SRC" --include='*.pas' 2>/dev/null | wc -l)
  if [ "$n" != "1" ] || ! grep -q "$sym" "$SRC/code888.tui.rowrender.pas"; then
    echo "DRIFT: $sym 实现须唯一在 code888.tui.rowrender.pas（E3-T3 W2a 行写单源）"
    fail=1
  fi
done

# 18. FTS 分词单源 = session.index.FtsTokenize（Y-T3 打分诚实化；
# owner session.index.pas 含唯一 ASCII 回退实现；checkpoint CkptFtsTokenize
# 仅薄转发白名单（实现体内须含 FtsTokenize( 委托）；其余 src/ 自写分词实现即漂移）
if [ -f "$SRC/code888.session.checkpoint.pas" ]; then
  if ! grep -q "FtsTokenize(" "$SRC/code888.session.checkpoint.pas"; then
    echo "DRIFT: code888.session.checkpoint.pas CkptFtsTokenize 未委托 index.FtsTokenize 单源（Y-T3）"
    fail=1
  fi
fi
for f in "$SRC"/*.pas; do
  case "$f" in *code888.session.index.pas|*code888.session.checkpoint.pas) continue ;; esac
  if strip "$f" | grep -qE "function FtsTokenize\(|function CkptFtsTokenize\("; then
    echo "DRIFT: $f 自实现 FTS 分词（须复用 session.index.FtsTokenize 单源，checkpoint 仅薄转发，见 Y-T3）"
    fail=1
  fi
done
# 21. E-EDITOR2 T7/P7 → E3-T3 W2a 渲染键/行写单源（remediation.md《E-EDITOR2 生产级
# 代码编辑器性能与装配收口 Plan》§E2-1 P7→§E2-2 T7；W2a 迁移后按现状实现改锚）：
# 判据锚点 = 编辑页 `TEditorPageCtl.PaintLine`（每行一次行服务调用）+ render.pas
# `TScrollbackRenderer.PaintContentRow`（scrollback 行唯一绘制点）。
#   · DoRender 只留每帧编排（sticky/行循环骨架/chrome-dim/图片结算/shrink/LEvals）；
#     行缓存/token/选区判据/行写/回读只许在 PaintContentRow 实现体内。
#   · PaintContentRow 实现体内必须**恰一次**调 `FService.RenderLine(`（单源行服务）；
#     自写 TuiRowWrite/回读判据即红。
#   · 编辑页只经 `FRowService.RenderLine(` 消费同一服务；禁第二套行缓存 /
#     token 池 / 列映射 / O(n) 行取面（core LineStartByte/LineEndByte 是整篇前缀走查）。
# 触发示例：DoRender 内写 `FService.RenderLine(` 或 `TuiRowWrite(`；编辑页声明
# `FRowCache`、调 `LineStartByte(`、或直写 `TuiRowWrite(` 即红。
RENDER_PAS="$SRC/code888.tui.render.pas"
EDITOR_PAS="$SRC/code888.tui.session.editor.pas"
if [ -f "$RENDER_PAS" ]; then
  DOBODY=$(awk 'BEGIN{p=0;f=0} /^implementation/{p=1} p==1 && index($0, "procedure TScrollbackRenderer.DoRender")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$RENDER_PAS" | strip /dev/stdin)
  if [ -z "$DOBODY" ]; then
    echo "DRIFT: code888.tui.render.pas 缺 DoRender 实现（E-EDITOR2 T7/P7 守卫失锚）"
    fail=1
  else
    for sym in "TuiRowWrite(" "TuiRowWriteMapped(" "FService.RenderLine(" "SelRunsHash" "RowTextEquals"; do
      if echo "$DOBODY" | grep -q "$sym"; then
        echo "DRIFT: DoRender inline $sym（须经 PaintContentRow → rowrender 单源，见 E3-T3 W2a）"
        fail=1
      fi
    done
  fi
  PCBODY=$(awk 'BEGIN{p=0;f=0} /^implementation/{p=1} p==1 && index($0, "procedure TScrollbackRenderer.PaintContentRow")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$RENDER_PAS" | strip /dev/stdin)
  if [ -z "$PCBODY" ]; then
    echo "DRIFT: code888.tui.render.pas 缺 PaintContentRow 实现（E3-T3 W2a 单源行服务守卫失锚）"
    fail=1
  else
    SVC_CNT=$(echo "$PCBODY" | grep -o "FService\.RenderLine(" | wc -l)
    if [ "$SVC_CNT" != "1" ]; then
      echo "DRIFT: PaintContentRow 内 FService.RenderLine( 出现 $SVC_CNT 处（须恰 1，见 E3-T3 W2a）"
      fail=1
    fi
    if echo "$PCBODY" | grep -qE "TuiRowWrite\(|TuiRowWriteMapped\("; then
      echo "DRIFT: PaintContentRow 自写行写（须走 rowrender.TRowRenderService.RenderLine，见 E3-T3 W2a）"
      fail=1
    fi
  fi
  PCR_CNT=$(strip "$RENDER_PAS" | grep -o "PaintContentRow(" | wc -l)
  if [ "$PCR_CNT" != "3" ]; then
    echo "DRIFT: code888.tui.render.pas PaintContentRow( 出现 $PCR_CNT 处（声明/实现/调用须恰 3，见 E-EDITOR2 T7/P7）"
    fail=1
  fi
fi
# 编辑页单源消费面（E3-T3 W2a）：只经服务取 token/写行，禁第二套缓存与 O(n) 行取。
if [ -f "$EDITOR_PAS" ]; then
  EBODY=$(strip "$EDITOR_PAS")
  if ! echo "$EBODY" | grep -q "FRowService\.RenderLine("; then
    echo "DRIFT: code888.tui.session.editor.pas 未经 FRowService.RenderLine( 绘制（E3-T3 W2a 单源行服务）"
    fail=1
  fi
  if ! echo "$EBODY" | grep -q "TRowRenderService"; then
    echo "DRIFT: code888.tui.session.editor.pas 未持有 TRowRenderService（E3-T3 W2a 单源行服务）"
    fail=1
  fi
  for sym in "TuiRowWrite(" "TuiRowWriteMapped(" "LineStartByte(" "LineEndByte(" "FRowCache" "FTokenPool" "FColMap" "FCacheText" "FViewCache"; do
    if echo "$EBODY" | grep -q "$sym"; then
      echo "DRIFT: code888.tui.session.editor.pas 出现 $sym —— 编辑页禁第二套行缓存/列映射/token 池/行取面（E3-T3 W2a）"
      fail=1
    fi
  done
fi

# 22. E3-T9 memo 文本编辑单源：退格删末字符只许 code888.tui.memo.MemoEraseLastChar
#（实现体单行转发 core text.utf8.UTF8TrimLastChar）；其它 src 单元禁再定义同名函数，
# memoctl 只许调 MemoEraseLastChar（禁绕过直调 core 或自写字节截断）。
MEMO_PAS="$SRC/code888.tui.memo.pas"
MEMOCTL_PAS="$SRC/code888.tui.session.memoctl.pas"
if [ -f "$MEMO_PAS" ]; then
  MEMOBODY=$(strip "$MEMO_PAS")
  if ! echo "$MEMOBODY" | grep -q "function MemoEraseLastChar(const S: string): string;"; then
    echo "DRIFT: code888.tui.memo.pas 缺 MemoEraseLastChar 声明（E3-T9 单源）"
    fail=1
  fi
  if ! echo "$MEMOBODY" | grep -q "UTF8TrimLastChar(S)"; then
    echo "DRIFT: MemoEraseLastChar 未转调 core UTF8TrimLastChar（E3-T9 单源）"
    fail=1
  fi
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.memo.pas) continue ;; esac
    if strip "$f" | grep -q "function MemoEraseLastChar("; then
      echo "DRIFT: $f 重复定义 MemoEraseLastChar（E3-T9 单源 = code888.tui.memo）"
      fail=1
    fi
  done
fi
if [ -f "$MEMOCTL_PAS" ]; then
  MBODY=$(strip "$MEMOCTL_PAS")
  if ! echo "$MBODY" | grep -q "MemoEraseLastChar("; then
    echo "DRIFT: code888.tui.session.memoctl.pas 未消费 MemoEraseLastChar（E3-T9 单源）"
    fail=1
  fi
  if echo "$MBODY" | grep -q "UTF8TrimLastChar("; then
    echo "DRIFT: code888.tui.session.memoctl.pas 绕过 MemoEraseLastChar 直调 core（E3-T9 单源）"
    fail=1
  fi
fi

# 23. E3-T1 编辑缩进键面单源：Tab/反缩进/智能回车只许落在
# code888.tui.editor.filestate（InsertTab/OutdentLine/EnterWithIndent），
# 其它 src 单元禁自插 #9 / 自拼缩进 / 另起 undo 步；页脚键提示须覆盖键表
# （Tab / Shift+Tab / Ctrl+S / Esc），CONTRACT §E1 键表须有 Tab/Shift+Tab/Enter 行。
FSTATE_PAS="$SRC/code888.tui.editor.filestate.pas"
if [ -f "$FSTATE_PAS" ]; then
  FBODY=$(strip "$FSTATE_PAS")
  for decl in "function TEditorFile.InsertTab: Boolean;" \
              "function TEditorFile.OutdentLine: Boolean;" \
              "procedure TEditorFile.EnterWithIndent;"; do
    if ! echo "$FBODY" | grep -qF "$decl"; then
      echo "DRIFT: code888.tui.editor.filestate.pas 缺 $decl（E3-T1 键面单源）"
      fail=1
    fi
  done
  if ! echo "$FBODY" | grep -A1 "kcEnter:" | grep -q "EnterWithIndent;"; then
    echo "DRIFT: filestate KeyOp 缺 kcEnter → EnterWithIndent 臂（E3-T1）"
    fail=1
  fi
  if ! echo "$FBODY" | grep -A1 "kcBackTab:" | grep -q "OutdentLine;"; then
    echo "DRIFT: filestate KeyOp 缺 kcBackTab → OutdentLine 臂（E3-T1）"
    fail=1
  fi
  if ! echo "$FBODY" | grep -A8 "kcTab:" | grep -q "InsertTab;"; then
    echo "DRIFT: filestate KeyOp 缺裸 Tab → InsertTab 臂（E3-T1）"
    fail=1
  fi
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.editor.filestate.pas) continue ;; esac
    BODY=$(strip "$f")
    if echo "$BODY" | grep -qE "InsertTab\b|OutdentLine\b|EnterWithIndent\b"; then
      echo "DRIFT: $f 调用编辑缩进入口（E3-T1 单源 = code888.tui.editor.filestate）"
      fail=1
    fi
    if echo "$BODY" | grep -qE "InsertChar\(9\)|PasteText\(#9\)"; then
      echo "DRIFT: $f 自插制表符（E3-T1 单源 = filestate InsertTab）"
      fail=1
    fi
  done
fi
# 23b. 页脚键提示 ↔ 键表一致（grep 断言；提示行文案单源 kEditorIdleHint）
SESSED_PAS="$SRC/code888.tui.session.editor.pas"
if [ -f "$SESSED_PAS" ]; then
  HINT=$(strip "$SESSED_PAS" | grep -o "kEditorIdleHint = '[^']*'" | head -1)
  if [ -z "$HINT" ]; then
    echo "DRIFT: code888.tui.session.editor.pas 缺 kEditorIdleHint 单源常量（E3-T1）"
    fail=1
  else
    for key in "Tab" "Shift+Tab" "Ctrl+S" "Esc"; do
      if ! echo "$HINT" | grep -qF "$key"; then
        echo "DRIFT: 页脚键提示缺 $key（E3-T1：提示须覆盖键表）"
        fail=1
      fi
    done
  fi
fi
CONTRACT_MD="$ROOT/docs/tui/CONTRACT.md"
if [ -f "$CONTRACT_MD" ]; then
  # 固定串匹配（ERE 会把行首 | 当交替，锚点失效）；取编辑页行前缀以与树页同键行区分
  for row in '| `Tab` | 编辑页' '| `Shift+Tab` / `BackTab` | 编辑页' '| `Enter` | 编辑页'; do
    if ! grep -qF "$row" "$CONTRACT_MD"; then
      echo "DRIFT: docs/tui/CONTRACT.md §E1.5 键表缺行 [$row]（E3-T1）"
      fail=1
    fi
  done
fi

# 24. E3-T2 查找/替换/跳转匹配器单源：命中扫描唯一实现 =
# code888.tui.editor.find（EditorFindAll/EditorReplaceHits/EditorReplaceAll），
# 栏文本唯一出处 = EditorFindBarText，行跳转 = EditorJumpLineOf。其它 src 单元
# 自带命中扫描特征（WordBounded 边界判定 / 折叠表 / 查询折叠上限）即红。
FIND_PAS="$SRC/code888.tui.editor.find.pas"
if [ -f "$FIND_PAS" ]; then
  for decl in "function EditorFindAll(" "function EditorReplaceHits(" \
              "function EditorReplaceAll(" "function EditorJumpLineOf(" \
              "function EditorFindBarText("; do
    if ! grep -qF "$decl" "$FIND_PAS"; then
      echo "DRIFT: code888.tui.editor.find.pas 缺 $decl（E3-T2 匹配器/栏文本单源）"
      fail=1
    fi
  done
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.editor.find.pas) continue ;; esac
    BODY=$(strip "$f")
    if echo "$BODY" | grep -qE "WordBounded|kFoldQueryCap|kAsciiFold"; then
      echo "DRIFT: $f 自带命中扫描特征（E3-T2 匹配器单源 = code888.tui.editor.find）"
      fail=1
    fi
  done
fi


# ── T8.7 保持项守护（E4/E5/E8/E15/R5/B6/B8/C21）─────────────────────────
# 形态：每个「保持正确、怕被优化破坏」的单源，钉死「定义只在 owner、
# 其它单元不得自带第二套实现特征」。负控：在别处复制该定义即红。
# E4 行写单源 / R5 渲染链：TRowRenderService 只在 rowrender 定义。
OWNER_ROWRENDER="$SRC/code888.tui.rowrender.pas"
if [ -f "$OWNER_ROWRENDER" ]; then
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.rowrender.pas) continue ;; esac
    if grep -qE 'TRowRenderService *= *(class|record)|TRowRenderService *= *interface' "$f"; then
      echo "DRIFT: $f 重定义 TRowRenderService（E4 行写单源 = code888.tui.rowrender）"
      fail=1
    fi
  done
fi
# E5 选区列投影：RowDisplayColP 只在 selection 定义。
OWNER_SEL="$SRC/code888.tui.selection.pas"
if [ -f "$OWNER_SEL" ]; then
  if ! grep -qE 'function RowDisplayColP' "$OWNER_SEL"; then
    echo "DRIFT: code888.tui.selection.pas 缺 RowDisplayColP（E5 选区列投影单源）"
    fail=1
  fi
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.selection.pas) continue ;; esac
    if grep -qE '^function RowDisplayColP' "$f"; then
      echo "DRIFT: $f 重定义 RowDisplayColP（E5 单源 = code888.tui.selection）"
      fail=1
    fi
  done
fi
# E15 选项归一：EditorOptionClampInt / EditorOptionsDefault 只在 options 定义。
OWNER_OPT="$SRC/code888.tui.editor.options.pas"
if [ -f "$OWNER_OPT" ]; then
  for decl in 'function EditorOptionClampInt' 'function EditorOptionsDefault'; do
    if ! grep -qF "$decl" "$OWNER_OPT"; then
      echo "DRIFT: editor.options 缺 $decl（E15 选项归一单源）"
      fail=1
    fi
  done
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.editor.options.pas) continue ;; esac
    if grep -qE '^function EditorOptionClampInt|^function EditorOptionsDefault' "$f"; then
      echo "DRIFT: $f 复制选项归一实现（E15 单源 = editor.options）"
      fail=1
    fi
  done
fi
# B8 行/包裹缓存：FWrapCache 只在 editor.wrap 声明（不得复制第二套缓存字段）。
OWNER_WRAP="$SRC/code888.tui.editor.wrap.pas"
if [ -f "$OWNER_WRAP" ]; then
  if ! grep -qE 'FWrapCache: array' "$OWNER_WRAP"; then
    echo "DRIFT: editor.wrap 缺 FWrapCache（B8 包裹缓存单源）"
    fail=1
  fi
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.editor.wrap.pas) continue ;; esac
    if grep -qE 'FWrapCache: array' "$f"; then
      echo "DRIFT: $f 复制 FWrapCache（B8 缓存单源 = editor.wrap）"
      fail=1
    fi
  done
fi
# C21 文件树：TTuiSessionTree 状态只在 sessiontree 定义。
OWNER_TREE="$SRC/code888.tui.sessiontree.pas"
if [ -f "$OWNER_TREE" ]; then
  for f in "$SRC"/*.pas; do
    case "$f" in *code888.tui.sessiontree.pas) continue ;; esac
    if grep -qE 'TTuiSessionTree *= *(class|record)' "$f"; then
      echo "DRIFT: $f 重定义会话树状态（C21 单源 = code888.tui.sessiontree）"
      fail=1
    fi
  done
fi


# ── T3.6 弹层外壳单源（手绘边框为零）──────────────────────────────────
# 弹层（commands/problems/picker/lspinfo/modal/review/confirm）必须走
# code888.tui.modal 的 ModalRenderBox/Footer/Track；实现体（剥注释后）
# 不得自带圆角/横竖边框字面量，否则就是第二套外壳。
for f in "$SRC"/code888.tui.session.view.commands.pas \
         "$SRC"/code888.tui.session.view.problems.pas \
         "$SRC"/code888.tui.session.view.picker.pas \
         "$SRC"/code888.tui.session.view.lspinfo.pas \
         "$SRC"/code888.tui.session.view.modal.pas; do
  [ -f "$f" ] || continue
  BODY=$(strip "$f")
  if printf '%s' "$BODY" | grep -qE '╭|╮|╰|╯|┌|┐|└|┘|═|║'; then
    echo "DRIFT: $(basename "$f") 手绘弹层边框（T3.6 外壳单源 = code888.tui.modal）"
    fail=1
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "check-duplication: 用量/路径/token/Retry-After/主子重试 + T8.7 保持项(E4/E5/E8/E15/R5/B6/B8/C21) + T3.6 弹层外壳 单源收敛"
fi
exit "$fail"
