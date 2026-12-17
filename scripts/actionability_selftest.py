#!/usr/bin/env python3
"""actionability 评分的自测（R79）。

评分是启发式，必须证明它**有判别力**而不是恒给一个数。这里用最短的
正反例各一条，逐维断言——否则一个「总是 3/3」或「总是 0/3」的评分
同样能通过一次人工观察。
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from actionability import score_failure_output  # noqa: E402

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: actionability {label}")
    else:
        fail = 1
        print(f"FAIL: actionability {label}" + (f" — {detail}" if detail else ""))


# ---- 逐维度：每条只满足一个维度，其余不满足 -------------------------------

names_only = "Error: API key is required"
s, d = score_failure_output(names_only)
check(d["names_missing"], "names_missing fires on a concrete missing thing", str(d))
check(not d["gives_command"], "names_missing alone does not grant gives_command", str(d))
check(not d["explains_why"], "names_missing alone does not grant explains_why", str(d))

cmd_only = "Try: code888 init"
s, d = score_failure_output(cmd_only)
check(d["gives_command"], "gives_command fires on a real command line", str(d))
check(not d["names_missing"], "a bare command does not name what is missing", str(d))

why_only = "We cannot proceed because authentication is unavailable"
s, d = score_failure_output(why_only)
check(d["explains_why"], "explains_why fires on a causal clause", str(d))

# ---- 负向：不该得分的形态 -------------------------------------------------

s, d = score_failure_output("Error: something went wrong")
check(s == 0, "a vague error scores 0", str(d))

s, d = score_failure_output("Error: missing config\n  --config <path>")
check(not d["gives_command"],
      "a bare flag is not a runnable command", str(d))

s, d = score_failure_output("")
check(s == 0, "empty output scores 0")

# ---- 正向：完整引导得满分 -------------------------------------------------

full = """no model is configured yet. three ways to get real replies:
  A. ollama serve
  B. code888 login anthropic
C. code888 init
because the builtin provider does not contact any model"""
s, d = score_failure_output(full)
check(s == 3, "a full guide scores 3/3", str(d))

# ---- 真实竞品文本（R79 实测摘录）：评分必须能区分它们 ---------------------

real = {
    "grok": ("Error: Not signed in. To authenticate without a browser, run:\n"
             "  grok login --device-code\n"
             "Alternatively, set the XAI_API_KEY environment variable."),
    "dsh": ("Error: dsh: profile \"run\" does not exist; create it with "
            "'dsh plugin --profile run add <package>'"),
    "codex": ("Not inside a trusted directory and --skip-git-repo-check "
              "was not specified."),
}
scores = {k: score_failure_output(v)[0] for k, v in real.items()}
check(scores["grok"] == 3, "grok's real message scores 3/3", str(scores))
check(scores["dsh"] == 2, "dsh's real message scores 2/3 (no why)", str(scores))
check(scores["codex"] == 1, "codex's real message scores 1/3", str(scores))
check(len(set(scores.values())) == 3,
      "the three rivals are distinguishable, not lumped together", str(scores))

if fail:
    print("FAILED: actionability selftest")
    sys.exit(1)
print("PASS: actionability selftest (per-dimension, negative shapes, "
      "full guide, rivals distinguishable)")
