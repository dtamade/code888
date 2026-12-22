#!/usr/bin/env python3
"""R206 跨 agent 会话导入：五方实测。

## 题面

两份**别的 agent 的原生导出**，各含一个随机部署码：

1. Codex CLI 的 rollout JSONL；
2. OpenCode 的 `session export` JSON；
3. Grok CLI 会话目录里的 `chat_history.jsonl`。

- **code888**：`session import --from codex|opencode|grok <file> --session <id>`，
  然后 `analyze -r <id>` 追问部署码；三份都必须逐字召回。
- **opencode**：`session import <rollout>`（它有自己的 import 命令）——
  只接受 opencode 自己的导出 schema，喂 codex rollout 必须失败；吃自己的
  export 不算跨 agent。
- **codex**：无 `session import` 子命令。
- **grok-build**：`grok --help` 无 import；`grok session import` 不成立。
- **dsh**：无导入命令。

判分只看“能否把**别的 agent 的原生 transcript**变成可接续会话”：
code888 必须三份都成功召回；四家的**跨 agent** 导入数必须为 0。

负向：`--bin /bin/true` 必须 FAILED。

用法：
  python3 probes/five_way_session_import.py [--bin PATH] [--assert]
"""

import argparse
import glob
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
CODEX = os.environ.get("CODEX_BIN", "codex")
OPENCODE = os.environ.get("OPENCODE_BIN", "opencode")
GROK = os.environ.get("GROK_BIN", "grok")
DSH = os.environ.get("DSH_BIN", "dsh")
BASE = "http://127.0.0.1:3425/v1"
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
KEY = "HANDOFF-9081-KLM"

CODEX_CONFIG = '''model_provider = "magpie"
model = "auto/deepseek-v4.1-flash"
openai_base_url = "http://127.0.0.1:3425/backend-api/codex"
approval_policy = "never"
sandbox_mode = "danger-full-access"

[model_providers.magpie]
name = "magpie"
base_url = "http://127.0.0.1:3425/v1"
wire_api = "responses"
experimental_bearer_token = "magpie"
http_headers = { "x-openai-actor-authorization" = "magpie" }
'''


def run(argv, env, cwd, timeout=180):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"
    except FileNotFoundError as e:
        return 127, str(e)


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache")})
    return env


def make_codex_rollout(tmp, ws):
    """用 codex 自己产生一份原生 rollout，返回路径。"""
    home = os.path.join(tmp, "codex-home")
    os.makedirs(home, exist_ok=True)
    os.chmod(home, 0o700)
    with open(os.path.join(home, "config.toml"), "w") as f:
        f.write(CODEX_CONFIG)
    env = base_env(home)
    env["CODEX_HOME"] = home
    rc, out = run([CODEX, "exec", "--skip-git-repo-check",
                   "Remember the deployment code: %s. Reply with just OK." % KEY],
                  env, ws, 240)
    if rc != 0:
        raise RuntimeError("codex could not create the fixture rollout: rc=%d\n%s"
                           % (rc, out[-800:]))
    files = sorted(glob.glob(os.path.join(home, "sessions", "**", "*.jsonl"),
                             recursive=True), key=os.path.getmtime)
    if not files:
        raise RuntimeError("codex produced no rollout jsonl")
    return files[-1]


def make_opencode_export(tmp, ws):
    """用 opencode 自己产生一份原生 export，返回路径。"""
    home = os.path.join(tmp, "oc-src-home")
    os.makedirs(home, exist_ok=True)
    env = base_env(home)
    rc, out = run([OPENCODE, "--standalone", "run",
                   "Remember the handoff code %s. Reply with just OK." % KEY],
                  env, ws, 180)
    if rc != 0:
        raise RuntimeError("opencode could not create the fixture session: rc=%d\n%s"
                           % (rc, out[-800:]))
    rc, out = run([OPENCODE, "--standalone", "session", "list"], env, ws, 60)
    ids = [w for w in out.replace("\t", " ").split() if w.startswith("ses_")]
    if not ids:
        raise RuntimeError("opencode produced no session id")
    path = os.path.join(tmp, "opencode-export.json")
    rc, out = run([OPENCODE, "--standalone", "session", "export", ids[0]],
                  env, ws, 60)
    if rc != 0 or not out.strip().startswith("{"):
        raise RuntimeError("opencode export failed: rc=%d\n%s" % (rc, out[-800:]))
    with open(path, "w") as f:
        f.write(out)
    return path


def make_grok_session(tmp, ws):
    """用 grok 自己产生一份 chat_history.jsonl，返回路径（真实 HOME）。"""
    home = os.path.expanduser("~")
    before = set(glob.glob(os.path.join(home, ".grok", "sessions", "**",
                                       "chat_history.jsonl"), recursive=True))
    env = base_env(home)
    rc, out = run([GROK, "--always-approve", "-p",
                   "Remember the handoff code %s. Reply with just OK." % KEY],
                  env, ws, 240)
    if rc != 0:
        raise RuntimeError("grok could not create the fixture session: rc=%d\n%s"
                           % (rc, out[-800:]))
    after = [p for p in glob.glob(os.path.join(home, ".grok", "sessions", "**",
                                               "chat_history.jsonl"),
                                  recursive=True) if p not in before]
    if not after:
        raise RuntimeError("grok produced no new chat_history.jsonl")
    after.sort(key=os.path.getmtime)
    return after[-1]


def empty_file(path):
    with open(path, "w"):
        pass


def code888(binary, fmt, path, tmp, ws, sess):
    home = os.path.join(tmp, "c888-" + sess)
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    env = base_env(home)
    env.update({"CODE888_HOME": cfg, "CODE888_SECRETS_BACKEND": "file"})
    rc, out = run([binary, "session", "import", "--from", fmt,
                   "--session", sess, path], env, ws, 120)
    if rc != 0:
        return False, "import rc=%d %s" % (rc, out.strip()[-200:])
    env.update({"CODE888_OPENAI_API_KEY": "magpie",
                "CODE888_OPENAI_BASE_URL": BASE})
    rc2, out2 = run([binary, "analyze", "--local", "--provider", "openai_compat",
                     "--model", MODEL, "-r", sess,
                     "What deployment code did the earlier agent record? "
                     "Reply with just the code."], env, ws, 240)
    ok = rc2 == 0 and KEY in out2
    return ok, "import rc=0; resume rc=%d key=%s" % (rc2, KEY in out2)


def opencode(rollout, tmp, ws):
    home = os.path.join(tmp, "oc-home")
    os.makedirs(home, exist_ok=True)
    env = base_env(home)
    rc, out = run([OPENCODE, "--standalone", "session", "import", rollout],
                  env, ws, 90)
    low = out.lower()
    rejected = rc != 0 and ("schema" in low or "json" in low or "error" in low)
    return (not rejected), "rc=%d %s" % (rc, (out.strip().splitlines() or [""])[-1][:120])


def codex_cli(rollout, tmp, ws):
    home = os.path.join(tmp, "cx-home")
    os.makedirs(home, exist_ok=True)
    env = base_env(home)
    env["CODEX_HOME"] = home
    rc, out = run([CODEX, "session", "import", rollout], env, ws, 60)
    return (rc == 0), "rc=%d %s" % (rc, (out.strip().splitlines() or [""])[-1][:120])


def grok_cli(rollout, tmp, ws):
    home = os.path.join(tmp, "gk-home")
    os.makedirs(home, exist_ok=True)
    env = base_env(home)
    rc, out = run([GROK, "--help"], env, ws, 30)
    has_import = "import" in out.lower()
    if has_import:
        rc2, out2 = run([GROK, "session", "import", rollout], env, ws, 20)
        return (rc2 == 0), "help lists import; rc=%d" % rc2
    return False, "no import subcommand in --help"


def dsh_cli(rollout, tmp, ws):
    home = os.path.join(tmp, "dsh-home")
    os.makedirs(home, exist_ok=True)
    env = base_env(home)
    env["DSH_HOME"] = os.path.join(home, ".dsh")
    rc, out = run([DSH, "--help"], env, ws, 30)
    if "import" in out.lower():
        rc2, _ = run([DSH, "session", "import", rollout], env, ws, 30)
        return (rc2 == 0), "help lists import; rc=%d" % rc2
    return False, "no import subcommand in --help"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: session-import binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-import-", dir=os.path.expanduser("~"))
    ws = os.path.join(tmp, "ws")
    os.makedirs(ws)
    try:
        print("capability: cross-agent session import "
              "(codex + opencode + grok natives)")
        rollout = make_codex_rollout(tmp, ws)
        print("  fixture: codex rollout %s (%d bytes)" %
              (os.path.basename(rollout), os.path.getsize(rollout)))
        export = make_opencode_export(tmp, ws)
        print("  fixture: opencode export %s (%d bytes)" %
              (os.path.basename(export), os.path.getsize(export)))
        grokhist = make_grok_session(tmp, ws)
        print("  fixture: grok chat_history %s (%d bytes)" %
              (os.path.basename(os.path.dirname(grokhist)),
               os.path.getsize(grokhist)))
        score = {}
        ok1, d1 = code888(binary, "codex", rollout, tmp, ws, "handoff-codex")
        ok2, d2 = code888(binary, "opencode", export, tmp, ws, "handoff-oc")
        ok3, d3 = code888(binary, "grok", grokhist, tmp, ws, "handoff-grok")
        score["code888"] = ok1 and ok2 and ok3
        print("  %s code888      codex: %s | opencode: %s | grok: %s"
              % ("PASS" if score["code888"] else "FAIL", d1, d2, d3))
        for name, fn in (("opencode", opencode), ("codex", codex_cli),
                         ("grok-build", grok_cli), ("dsh", dsh_cli)):
            ok, detail = fn(rollout, tmp, ws)
            score[name] = ok
            print("  %s %-12s %s" % ("PASS" if ok else "FAIL", name, detail))
        best = max(v for k, v in score.items() if k != "code888")
        win = score["code888"] and not best
        print("  => code888=%d, best rival=%d: %s" %
              (int(score["code888"]), int(best),
               "HANDOFF LEAD" if win else "no lead"))
        if args.do_assert and not win:
            print("FAILED: session-import (code888 did not import what rivals could not)")
            return 2
        if args.do_assert:
            print("PASS: session-import (code888 resumes codex, opencode and "
                  "grok transcripts; opencode rejects foreign schema; "
                  "codex/grok/dsh have no import)")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
