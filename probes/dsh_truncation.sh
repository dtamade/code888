#!/bin/sh
# R119：dsh 截断策略的可复现测量（独立脚本，不依赖矩阵探针的编排）。
#
# 为什么单独一支：dsh 用 Anthropic Messages 且**要求 SSE**，与其余四家的
# OpenAI 兼容链路不同；把它塞进同一编排会把两边都搞复杂。
#
# 量到的仍是 dsh 自己的策略：SSE 桩只负责"发起一次 Read 调用"，
# 文件由 dsh 自己读，截断由 dsh 自己做。
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PORT=${1:-18395}
OUT=${2:-/tmp/r119-dsh.jsonl}
TARGET=${3:-src/code888.server.agent.pas}

rm -f "$OUT"
python3 "$ROOT/probes/sse_stub.py" "$PORT" "$OUT" >/dev/null 2>&1 &
STUB=$!
sleep 2
H=$(mktemp -d); W=$(mktemp -d)
trap 'kill $STUB 2>/dev/null; rm -rf "$H" "$W"' EXIT
cp -r "$ROOT/src" "$W/"
mkdir -p "$H/.dsh"
cat > "$H/p.yaml" <<EOF
- id: llm-deepseek
  config:
    baseURL: http://127.0.0.1:$PORT/v1
    models:
      - id: ds
        name: ds
        contextWindow: 200000
        inputModalities: [text]
        systemPromptUpdate: in-history
        toolUpdate: addition-only
- id: agent-default-model
  config:
    provider: deepseek-official
    model: ds
EOF
cd "$W"
timeout 600 env HOME="$H" DSH_HOME="$H/.dsh" DEEPSEEK_API_KEY=sk-local \
  dsh --from-default-profile headless --profile "r119$$" --patch "$H/p.yaml" \
  "Read $TARGET in full, then summarize in one sentence what its interface section declares." \
  >/dev/null 2>&1 || true

python3 - "$OUT" <<'PY'
import json, re, sys
best = None
for line in open(sys.argv[1], encoding="utf-8", errors="ignore"):
    try:
        b = json.loads(json.loads(line).get("body") or "{}")
    except Exception:
        continue
    for m in b.get("messages") or []:
        for blk in (m.get("content") or []):
            if not isinstance(blk, dict) or blk.get("type") != "tool_result":
                continue
            c = blk.get("content")
            if isinstance(c, list):
                c = "".join(x.get("text", "") for x in c if isinstance(x, dict))
            if isinstance(c, str) and len(c) > 500:
                if best is None or len(c) > len(best):
                    best = c
if not best:
    print("dsh: 未捕获到工具结果")
    sys.exit(0)
lines = best.splitlines()
print("dsh       chars=%d lines=%d lineno=%s more=%s"
      % (len(best), len(lines),
         # 行号判据：行首 "N:" / "N " ——但 dsh 的 <path>/home/... 也会命中，
         # 所以先剔掉包裹行再判（R119 实测踩到）。
         bool(re.search(r"(?m)^\s*\d+[:\t|]", "\n".join(
             l for l in lines if "<path>" not in l and "</content>" not in l))),
         bool(re.search(r"truncat|offset|more lines|continue|省略|已截断", best, re.I))))
print("  head:", repr(lines[0][:90]))
print("  tail:", repr(lines[-2][:130]))
PY
