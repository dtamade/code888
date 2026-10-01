#!/usr/bin/env sh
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

# 3b. 双跳收敛（G15）：tui.tree 若定义 FormatTokensCompact，须直调
# shared.tokens 单源一行转发，禁经 tree.tokens 中间层中转、禁自算阈值
f="$SRC/code888.tui.tree.pas"
if [ -f "$f" ]; then
  body=$(strip "$f")
  if echo "$body" | grep -q "function FormatTokensCompact"; then
    impl=$(awk 'BEGIN{p=0} /^implementation/{p=1} p==1 && index($0, "function FormatTokensCompact")>0 {f=1} f==1{print} f==1 && $0=="end;"{exit}' "$f")
    if ! echo "$impl" | grep -q "shared.tokens.FormatTokensCompact"; then
      echo "DRIFT: $f FormatTokensCompact 未直调 shared.tokens 单源（一行转发）"
      fail=1
    fi
    if echo "$impl" | grep -q "tree.tokens"; then
      echo "DRIFT: $f FormatTokensCompact 经 tree.tokens 中转（双跳已删，须直调 shared.tokens）"
      fail=1
    fi
    if echo "$impl" | grep -qE "1000|1000000|div 2"; then
      echo "DRIFT: $f FormatTokensCompact 自算阈值/舍入（须删实现改委托单源）"
      fail=1
    fi
  fi
fi

# 3c. 中间层删除（G15）：tree.tokens 不得再定义 FormatTokensCompact
# （已删，调用方经 tree→shared；复活即红）
f="$SRC/code888.tui.tree.tokens.pas"
if [ -f "$f" ]; then
  body=$(strip "$f")
  if echo "$body" | grep -q "function FormatTokensCompact"; then
    echo "DRIFT: $f 中间层 FormatTokensCompact 复活（G15 已删，须经 tree→shared 直调）"
    fail=1
  fi
fi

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

# 11. git 工具重复（T4/G5/G14 工具侧）：workspace.git 为真源，
# tools.base/tools.git 仅透明别名；新增平行枚举即红，8 串/hunk 六字段漂移即红。
# allowlist（工具侧 git 标识）：类型 TToolGitStatusKind/TToolGitStatusEntry/
# TToolGitStatusEntries/TToolGitDiffHunk/TToolGitDiff/IToolGitRepository，
# 函数 ToolGitStatusKindToStr/ToolGitStatus/ToolGitDiff，
# 常量 TOOL_GITSTATUS/TOOL_GITDIFF；其余 TToolGit*/IToolGit*/ToolGit*/TOOL_GIT* 即红。
# IToolGitRepository 本轮仅 Status/Diff（T4 书面 defer），新增方法即红
# （透传须先改 docs/tools/CONTRACT.md 4.4 裁决表）。
for f in "$SRC/code888.tools.base.pas" "$SRC/code888.tools.git.pas"; do
  [ -f "$f" ] || continue
  body=$(strip "$f")
  hits=$(echo "$body" | grep -oE "(TToolGit|IToolGit|ToolGit|TOOL_GIT)[A-Za-z0-9_]*" | sort -u)
  for h in $hits; do
    case "$h" in
      TToolGitStatusKind|TToolGitStatusEntry|TToolGitStatusEntries|TToolGitDiffHunk|TToolGitDiff|IToolGitRepository|ToolGitStatusKindToStr|ToolGitStatus|ToolGitDiff|TOOL_GITSTATUS|TOOL_GITDIFF) ;;
      *)
        echo "DRIFT: $f 新增平行 git 枚举/实现 $h（T4：workspace.git 为真源，工具侧仅透明别名）"
        fail=1 ;;
    esac
  done
done
# 8 状态串逐字同序（函数体内序列比对；注释已剥离）
ws_strings=$(awk '/function GitStatusKindToStr/,/^end;/' "$SRC/code888.workspace.git.pas" | grep -oE "Result := '[a-z]+'" | tr '\n' ' ')
tool_strings=$(awk '/function ToolGitStatusKindToStr/,/^end;/' "$SRC/code888.tools.base.pas" | grep -oE "Result := '[a-z]+'" | tr '\n' ' ')
if [ "$ws_strings" != "$tool_strings" ]; then
  echo "DRIFT: git 状态串漂移（workspace.git=[$ws_strings] tools.base=[$tool_strings]，T4 要求逐字同序）"
  fail=1
fi
# hunk 六字段同形（两边 record 块须各含 6 字段）
ws_hunk=$(awk '/TGitDiffHunk = record/,/end;/' "$SRC/code888.workspace.git.pas")
tool_hunk=$(awk '/TToolGitDiffHunk = record/,/end;/' "$SRC/code888.tools.base.pas")
for fld in OldStart OldCount NewStart NewCount Header Lines; do
  if ! echo "$ws_hunk" | grep -q "$fld"; then
    echo "DRIFT: workspace.git TGitDiffHunk 缺字段 $fld（真源异常）"
    fail=1
  fi
  if ! echo "$tool_hunk" | grep -q "$fld"; then
    echo "DRIFT: tools.base TToolGitDiffHunk 缺字段 $fld（须与真源同形）"
    fail=1
  fi
done
# IToolGitRepository 方法面：本轮仅 Status/Diff，新增即红
iface=$(awk '/IToolGitRepository = interface/,/end;/' "$SRC/code888.tools.base.pas")
mets=$(echo "$iface" | grep -oE "function [A-Za-z0-9_]+" | awk '{print $2}' | sort -u)
for m in $mets; do
  case "$m" in
    Status|Diff) ;;
    *)
      echo "DRIFT: IToolGitRepository 新增方法 $m（T4 书面 defer，透传须先改 CONTRACT 4.4）"
      fail=1 ;;
  esac
done

if [ "$fail" -eq 0 ]; then
  echo "check-duplication: 用量/路径/token/Retry-After/主子重试单源收敛"
fi
exit "$fail"
