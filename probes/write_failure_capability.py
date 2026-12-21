#!/usr/bin/env python3
"""写失败诊断：五方对局（R153）。

## 判据（与 code888 既有 `check_disk_full.py` 同一方法）

用 `RLIMIT_FSIZE=512` 模拟磁盘写满/配额/file-size 限制，跑一次真实会话写入：

- **PASS**：进程以状态码退出（不是被信号杀），且有非空错误输出点名原因
  （`space` / `too large` / `file size` / `quota` / `EFBIG`）；
- **FAIL**：被 SIGXFSZ 杀死（rc<0 或 153）却零输出，或只报通用错误不点名写失败。

## 五方隔离

- code888：空 HOME + replay 夹具；
- opencode：空 `XDG_DATA_HOME` + 复制 62B `auth.json`，`--standalone` 私有 server；
- codex：最小 `CODEX_HOME`（magpie），`exec`；
- grok-build：空 HOME + 复制 `config.toml`/`auth.json`，`-p`；
- dsh：`DSH_HOME` 临时目录 + profiles 符号链接，`headless`。

## 结果口径

这是**部分领先审计**：code888 必须 PASS（本门断言）；其余四家的结果逐条打印，
**不**要求它们全失败——如果某家修好了，表会变绿，账本按新证据更新。
不把「2/5 通过」写成「超过四家」。

负向：
  python3 probes/write_failure_capability.py --bin /bin/true --assert
  -> FAILED（code888 无法建会话）

用法：
  python3 probes/write_failure_capability.py [--bin PATH] [--assert]
"""
import argparse
import json
import os
import resource
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
DEFAULT_RIVALS = {
    "opencode": "/home/dtamade/.opencode/bin/opencode",
    "codex": "/home/dtamade/.local/node24/bin/codex",
    "grok-build": "/home/dtamade/.grok/bin/grok",
    "dsh": "/home/dtamade/.local/bin/dsh",
}
CODEX_CONFIG = """model_provider = "magpie"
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
"""
LIMITS = (512, 128)
CAUSES = ("too large", "no space", "quota", "file size", "space", "efbig")


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def limited_run(cmd, env, cwd, limit, timeout=180):
    def lim():
        resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit))
    p = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=cwd,
                       stdin=subprocess.DEVNULL, timeout=timeout,
                       preexec_fn=lim)
    out = ((p.stdout or "") + (p.stderr or "")).strip()
    return p.returncode, out


def verdict(rc, out):
    signal = rc < 0 or rc == 153
    cause = any(k in out.lower() for k in CAUSES)
    stack = ("\n    at " in out) or out.lstrip().startswith("node:")
    ok = (not signal) and bool(out) and cause and not stack
    if signal:
        why = "killed by SIGXFSZ, no diagnosis" if not out else "killed by SIGXFSZ"
    elif not out:
        why = "silent (no error output)"
    elif not cause:
        why = "generic error does not name the write failure"
    elif stack:
        why = "unhandled runtime stack trace"
    else:
        why = "named write failure, no stack"
    return ok, f"rc={rc} {why} :: {out.splitlines()[0][:110] if out else ''}"


def code888(binary, tmp, limit):
    home = os.path.join(tmp, "c888", "home")
    ws = os.path.join(tmp, "c888", "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    fx = os.path.join(tmp, "c888", "fixture.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    rc, out = limited_run([binary, "analyze", "--local", "--provider", "replay",
                           "-s", "full", "hello"], env, ws, limit, 120)
    return verdict(rc, out)


def opencode(binary, tmp, limit):
    home = os.path.join(tmp, "oc")
    os.makedirs(os.path.join(home, "data", "opencode"), exist_ok=True)
    src = os.path.expanduser("~/.local/share/opencode/auth.json")
    if os.path.exists(src):
        shutil.copy(src, os.path.join(home, "data", "opencode", "auth.json"))
    env = clean_env()
    env["XDG_DATA_HOME"] = os.path.join(home, "data")
    rc, out = limited_run([binary, "--standalone", "run", "-s", "ses_wf_full",
                           "write failure" ], env, home, limit, 120)
    return verdict(rc, out)


def codex(binary, tmp, limit):
    home = os.path.join(tmp, "cx")
    os.makedirs(home, exist_ok=True)
    with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as f:
        f.write(CODEX_CONFIG)
    env = clean_env()
    env["CODEX_HOME"] = home
    rc, out = limited_run([binary, "exec", "--json", "--skip-git-repo-check",
                           "write failure"], env, home, limit, 180)
    return verdict(rc, out)


def grok(binary, tmp, limit):
    home = os.path.join(tmp, "gk")
    os.makedirs(os.path.join(home, ".grok"), exist_ok=True)
    for name in ("config.toml", "auth.json"):
        src = os.path.expanduser("~/.grok/" + name)
        if os.path.exists(src):
            shutil.copy(src, os.path.join(home, ".grok", name))
    env = clean_env()
    env["HOME"] = home
    rc, out = limited_run([binary, "-s", "11111111-1111-4111-8111-111111111111",
                           "-p", "write failure"], env, home, limit, 180)
    return verdict(rc, out)


def dsh(binary, tmp, limit):
    home = os.path.join(tmp, "dsh")
    os.makedirs(os.path.join(home, "profiles"), exist_ok=True)
    real = os.path.expanduser("~/.dsh/profiles")
    if os.path.isdir(real):
        for name in os.listdir(real):
            os.symlink(os.path.join(real, name), os.path.join(home, "profiles", name))
    env = clean_env()
    env["DSH_HOME"] = home
    rc, out = limited_run([binary, "headless", "write failure"], env, home, limit, 180)
    return verdict(rc, out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    for name, path in DEFAULT_RIVALS.items():
        ap.add_argument("--" + name, dest=name, default=path)
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: write-failure-capability binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-wf-")
    try:
        print("capability: write failure (RLIMIT_FSIZE=512 and 128) names the"
              " cause, no runtime stack, no signal")
        fn = {"opencode": opencode, "codex": codex, "grok-build": grok, "dsh": dsh}
        rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS}

        def run_product(name, func):
            ok_all = True
            parts = []
            for limit in LIMITS:
                sub = os.path.join(tmp, f"{name}-{limit}")
                os.makedirs(sub, exist_ok=True)
                ok, detail = func(sub, limit)
                parts.append(f"{limit}:{'PASS' if ok else 'FAIL'} {detail}")
                ok_all = ok_all and ok
            return ok_all, " | ".join(parts)

        results = {}
        ok, detail = run_product("code888", lambda sub, l: code888(binary, sub, l))
        results["code888"] = ok
        print(f"  {'PASS' if ok else 'FAIL'} code888      {detail}")
        for name, path in rivals.items():
            if not os.path.exists(path):
                ok, detail = False, "binary not found"
            else:
                ok, detail = run_product(name, lambda sub, l, n=name, p=path: fn[n](p, sub, l))
            results[name] = ok
            print(f"  {'PASS' if ok else 'FAIL'} {name:12s} {detail}")

        if args.do_assert and not results.get("code888"):
            print("FAILED: write-failure-capability code888 is not clean at both limits")
            return 1
        print("PASS: write-failure-capability (code888 is clean at 512+128;"
              f" {sum(results.values())}/{len(results)} products are)"
              if args.do_assert else "measured: write-failure-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
