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

if [ "$fail" -eq 0 ]; then
  echo "check-duplication: 用量/路径/token/Retry-After/主子重试单源收敛"
fi
exit "$fail"
