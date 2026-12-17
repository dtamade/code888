#!/usr/bin/env python3
"""workflow 端到端门（真实 CLI + 真实 spec 文件）。

`test_workflow` 覆盖引擎进程内行为；本门覆盖**用户真正会走的那条路**：
把 spec 放进 `<repo>/.code888/workflows/`，用 `workflow list/run/status` 驱动。

  ① 空目录：list 报 no workflows 且 rc=0（不是错误）；
  ② 关闭时 run 指出要开的配置键（可自救）；
  ③ 合法 spec：list 列出、run 跑完、status 一致、会话落轨；
  ④ **拼错字段的错误必须给出合法字段名**（UX-23：只报 unknown field
     等于让用户去读源码；实测用户写 "prompt" 而非 "detail"）；
  ⑤ 文件名与声明 name 不一致 → 具名拒绝（run <name> 的查找键唯一）；
  ⑥ 坏 JSON → 具名错误且 list 仍列出该条目（可发现，不静默消失）。

用法：python3 scripts/check_workflow.py [path-to-code888]
退出：0 全绿 / 非 0 首个失败用例号。
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: workflow {label}")
    else:
        fail = 1
        print(f"FAIL: workflow {label}" + (f" — {detail}" if detail else ""))


def setup(enabled=True, specs=None):
    home = tempfile.mkdtemp(prefix="code888-wf-home-")
    repo = tempfile.mkdtemp(prefix="code888-wf-repo-")
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, mode=0o700, exist_ok=True)
    with open(os.path.join(cfgdir, "config.toml"), "w", encoding="utf-8") as f:
        f.write(f"workflow.enabled = {'true' if enabled else 'false'}\n")
    wfdir = os.path.join(repo, ".code888", "workflows")
    os.makedirs(wfdir, exist_ok=True)
    for name, body in (specs or {}).items():
        with open(os.path.join(wfdir, f"{name}.json"), "w", encoding="utf-8") as f:
            f.write(body if isinstance(body, str) else json.dumps(body))
    return home, repo


def run(home, repo, *args):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
    p = subprocess.run([BIN, "workflow", *args], capture_output=True, text=True,
                       cwd=repo, env=env, timeout=180)
    return p


def case_empty():
    home, repo = setup()
    try:
        p = run(home, repo, "list")
        check(p.returncode == 0, "empty list exits 0", f"rc={p.returncode}")
        check("no workflows" in (p.stdout + p.stderr).lower(),
              "empty list says so explicitly", p.stdout[:120])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_disabled_hint():
    home, repo = setup(enabled=False, specs={"demo": {
        "name": "demo", "phases": [{"title": "a"}]}})
    try:
        p = run(home, repo, "run", "demo")
        out = p.stdout + p.stderr
        check(p.returncode != 0, "disabled run fails", f"rc={p.returncode}")
        check("workflow.enabled" in out,
              "disabled run names the config key to enable", out[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_roundtrip():
    spec = {"name": "demo", "description": "two steps", "phases": [
        {"title": "first", "detail": "say one"},
        {"title": "second", "detail": "say two"}]}
    home, repo = setup(specs={"demo": spec})
    try:
        listed = run(home, repo, "list")
        check(listed.returncode == 0, "list exits 0", f"rc={listed.returncode}")
        check("demo" in listed.stdout, "list shows the spec", listed.stdout[:160])
        check("phases=2" in listed.stdout, "list shows the phase count", listed.stdout[:160])

        ran = run(home, repo, "run", "demo")
        check(ran.returncode == 0, "run exits 0", ran.stderr[:200])
        check("finished" in (ran.stdout + ran.stderr),
              "run reports completion", ran.stdout[:200])
        check("steps=2" in (ran.stdout + ran.stderr),
              "run reports all phases ran", ran.stdout[:200])

        st = run(home, repo, "status", "demo")
        check(st.returncode == 0, "status exits 0", st.stderr[:200])
        check("finished" in st.stdout, "status agrees with run", st.stdout[:200])

        sessions = os.path.join(home, ".code888", "sessions")
        events = [os.path.join(d, f) for d, _, fs in os.walk(sessions)
                  for f in fs if f == "events.jsonl"]
        check(bool(events), "workflow run left a session event trail",
              str(sessions))
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_unknown_field_names_allowed():
    """UX-23 核心：拼错字段必须给出合法字段名。"""
    home, repo = setup(specs={"demo": {"name": "demo", "phases": [{"prompt": "x"}]}})
    try:
        p = run(home, repo, "list")
        out = p.stdout + p.stderr
        check("unknown field" in out, "misspelled phase field is rejected", out[:200])
        check('"title"' in out and '"detail"' in out,
              "phase error names the allowed fields",
              out[:240])
        bad_top = setup(specs={"demo": {"name": "demo", "bogus": 1,
                                        "phases": [{"title": "a"}]}})
        try:
            q = run(bad_top[0], bad_top[1], "list")
            out2 = q.stdout + q.stderr
            check("unknown field" in out2, "misspelled top-level field is rejected",
                  out2[:200])
            check('"name"' in out2 and '"phases"' in out2,
                  "top-level error names the allowed fields", out2[:240])
        finally:
            shutil.rmtree(bad_top[0], ignore_errors=True)
            shutil.rmtree(bad_top[1], ignore_errors=True)
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_name_mismatch():
    """文件名与声明 name 不一致必须在 list 里被点名（run 是按 name 查找，
    文件名不符就永远找不到——静默忽略会让用户以为 spec 不存在）。"""
    home, repo = setup(specs={"wrongfile": {
        "name": "demo", "phases": [{"title": "a"}]}})
    try:
        p = run(home, repo, "list")
        out = p.stdout + p.stderr
        check("wrongfile" in out, "mismatched spec still appears in list", out[:200])
        check("mismatch" in out.lower(),
              "mismatch is named, not silently dropped", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_bad_json_visible():
    home, repo = setup(specs={"broken": "{not json"})
    try:
        p = run(home, repo, "list")
        out = p.stdout + p.stderr
        check("broken" in out, "a broken spec stays visible in list", out[:200])
        check("invalid" in out.lower() or "error" in out.lower(),
              "the broken spec carries a named error", out[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print(f"FAIL: workflow binary not executable: {BIN}")
        return 91
    case_empty()
    case_disabled_hint()
    case_roundtrip()
    case_unknown_field_names_allowed()
    case_name_mismatch()
    case_bad_json_visible()
    if fail:
        print("FAILED: check-workflow")
        return 1
    print("PASS: check-workflow (empty, disabled hint, roundtrip, field hints, "
          "name mismatch, broken spec visibility)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
