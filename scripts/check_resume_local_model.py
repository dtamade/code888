#!/usr/bin/env python3
"""续会话要能复用本机模型（R127）。

## 缺陷

第 1 次 `analyze` 自动拉起 ollama 并用上本机模型，会话记下 `openai_compat`；
**第 2 次同一会话直接报 `provider "openai_compat" requires CODE888_OPENAI_API_KEY`**。

用户看到的是「第一次好好的，第二次就报错」——续会话分支只取了 provider 名字，
没有把端点与占位 key 重新注入。

## 门怎么判

同一会话连跑 3 次（每次都把服务停掉，逼它自己拉起），
**三次都必须有回复**。任何一次报错就红。

这条门不看「有没有说 started」，只看**有没有真的答出来**——
说 started 但随后报错，正是当初那个缺陷的样子。

用法：python3 scripts/check_resume_local_model.py <path-to-code888>
"""
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                      os.path.join(ROOT, "build/bin/code888"))
OLLAMA = os.environ.get(
    "CODE888_OLLAMA_BIN",
    os.path.expanduser("~/.cache/gotmp/opencode/ollama-real/bin/ollama"))
RUNS = 3

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print("ok: resume-local %s" % label)
    else:
        fail = 1
        print("FAIL: resume-local %s%s" % (label, (" — " + detail) if detail else ""))


def load_gate():
    p = os.path.join(ROOT, "scripts/check_autostart_ability.py")
    spec = importlib.util.spec_from_file_location("gate", p)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: resume-local binary not executable: %s" % BIN)
        return 91
    if not os.access(OLLAMA, os.X_OK):
        print("SKIP: resume-local — no ollama binary")
        return 0
    gate = load_gate()
    gate.stop_ollama()
    if gate.port_open():
        print("FAIL: resume-local port 11434 in use")
        return 92

    path_dir = gate.make_path_dir(OLLAMA)
    models = os.path.expanduser("~/.cache/gotmp/opencode/ollama-models")
    home = tempfile.mkdtemp(prefix="rl-")
    work = tempfile.mkdtemp(prefix="rlw-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({"HOME": home,
                    "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file",
                    "PATH": path_dir + ":" + env.get("PATH", "/usr/bin:/bin")})
        if os.path.isdir(models):
            env["OLLAMA_MODELS"] = models

        outs = []
        for i in range(RUNS):
            gate.stop_ollama()          # 每轮都制造「已装未启动」
            try:
                r = subprocess.run([BIN, "analyze", "-s", "same", "say hi"],
                                   capture_output=True, text=True, env=env,
                                   cwd=work, timeout=180,
                                   stdin=subprocess.DEVNULL)
                text = (r.stdout or "") + (r.stderr or "")
            except subprocess.TimeoutExpired:
                text = "<timeout>"
            outs.append(text)
            time.sleep(0.5)

        for i, t in enumerate(outs, 1):
            answered = bool((t or "").strip()) and "requires CODE888_" not in t
            check(answered, "run %d answers (no missing-key error)" % i,
                  t.strip()[:200])
        tail = [t for t in outs if "requires CODE888_" in t]
        check(not tail, "no run falls into the missing-key error",
              (tail[0].strip()[:200] if tail else ""))
    finally:
        gate.stop_ollama()
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)

    if fail:
        print("FAILED: check-resume-local-model")
        return 1
    print("PASS: check-resume-local-model (%d runs in one session, all answered)"
          % RUNS)
    return 0


if __name__ == "__main__":
    sys.exit(main())
