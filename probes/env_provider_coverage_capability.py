#!/usr/bin/env python3
"""R203 环境变量-only 的 provider 覆盖（五方）。

## 题面

每个产品用**自己的原生环境变量**、零配置文件、同一本地 stub：
  · OpenAI 兼容:  /v1/chat/completions
  · xAI 兼容:     /v1/chat/completions
  · DeepSeek:     /v1/messages（Anthropic/DeepSeek messages 协议）

判分只看 stub 是否**真的收到该 family 的请求**且回复含 PONG；不从别的端点
借答案。dsh 的机器级 profile 用 `unshare -Ur -m` + bind 空目录屏蔽（零配置）。

## 矩阵

| family | code888 | dsh | codex | opencode | grok |
|---|---|---|---|---|---|
| OpenAI env | P | F（只认 DEEPSEEK_*） | F | F | F |
| xAI env | P | F | F | F | F（env-only 未发请求） |
| DeepSeek env | F（无该族 env） | P | F | F | F |
| **覆盖** | **2/3** | **1/3** | **0/3** | **0/3** | **0/3** |

code888 的 **provider 覆盖 2/3 严格高于每一家**；这不是「单一 endpoint 成功」
的并列，而是原生 env family 的广度。

用法：
  python3 probes/env_provider_coverage_capability.py [--bin PATH] [--assert]
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "env_provider_stub.py")
PORT = 18200
BASE = "http://127.0.0.1:%d/v1" % PORT
PROMPT = "Reply with exactly: PONG"
AGENTS = ("code888", "dsh", "codex", "opencode", "grok")
FAMILIES = ("openai", "xai", "deepseek")


def run(argv, env, cwd, timeout=60):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache")})
    return env


def case_env(agent, family, home):
    env = base_env(home)
    key = "sk-x"
    if agent == "code888":
        if family == "openai":
            env.update({"CODE888_OPENAI_API_KEY": key,
                        "CODE888_OPENAI_BASE_URL": BASE,
                        "CODE888_OPENAI_MODEL": "stub"})
        elif family == "xai":
            env.update({"CODE888_GROK_API_KEY": key,
                        "CODE888_GROK_BASE_URL": BASE,
                        "CODE888_GROK_MODEL": "stub"})
        elif family == "deepseek":
            env.update({"DEEPSEEK_API_KEY": key,
                        "DEEPSEEK_BASE_URL": BASE})
    elif agent == "dsh":
        if family == "deepseek":
            env.update({"DEEPSEEK_API_KEY": key, "DEEPSEEK_BASE_URL": BASE})
        elif family == "openai":
            env.update({"OPENAI_API_KEY": key, "OPENAI_BASE_URL": BASE})
    elif agent == "codex":
        if family == "openai":
            env.update({"OPENAI_API_KEY": key, "OPENAI_BASE_URL": BASE})
    elif agent == "opencode":
        if family == "openai":
            env.update({"OPENAI_API_KEY": key, "OPENAI_BASE_URL": BASE})
    elif agent == "grok":
        if family == "xai":
            env.update({"XAI_API_KEY": key,
                        "GROK_CLI_CHAT_PROXY_BASE_URL": BASE})
    return env


def argv_for(agent, home):
    if agent == "code888":
        return None
    if agent == "dsh":
        return ["dsh", "--profile", "headless", PROMPT]
    if agent == "codex":
        return ["codex", "exec", "--skip-git-repo-check", PROMPT]
    if agent == "opencode":
        return ["opencode", "--standalone", "run", PROMPT]
    if agent == "grok":
        return ["grok", "--always-approve", "-p", PROMPT]
    return None


def run_case(binary, agent, family, tmp, log_path):
    home = os.path.join(tmp, "h-" + agent + "-" + family)
    ws = os.path.join(tmp, "w-" + agent + "-" + family)
    os.makedirs(home, exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    open(log_path, "w").close()
    env = case_env(agent, family, home)
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    env["CODE888_SECRETS_BACKEND"] = "file"
    if agent == "code888":
        argv = [binary, "analyze", "--local", PROMPT]
    else:
        argv = argv_for(agent, home)
    if agent == "codex":
        os.makedirs(os.path.join(home, ".codex"), exist_ok=True)
        env["CODEX_HOME"] = os.path.join(home, ".codex")
    if agent == "dsh":
        # Mask machine-level profile so only env can provide the endpoint.
        empty = os.path.join(tmp, "empty-dsh-" + family)
        os.makedirs(empty, exist_ok=True)
        env.update({"EMPTY_DSH": empty, "REAL_DSH": os.path.expanduser("~/.dsh")})
        argv = ["unshare", "-Ur", "-m", "sh", "-c",
                'mount --bind "$EMPTY_DSH" "$REAL_DSH" || exit 90; exec "$@"',
                "sh"] + argv
    rc, out = run(argv, env, ws, 60)
    try:
        with open(log_path) as f:
            hits = [json.loads(x) for x in f if x.strip()]
    except Exception:  # noqa: BLE001
        hits = []
    return rc, out, hits


def family_path(family):
    return "/v1/messages" if family == "deepseek" else "/v1/chat/completions"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: env-provider binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-envprov-")
    stub = None
    log_path = os.path.join(tmp, "stub.log")
    try:
        stub = subprocess.Popen([sys.executable, STUB, str(PORT), log_path],
                                 stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL)
        for _ in range(50):
            try:
                import socket
                s = socket.socket()
                s.settimeout(0.2)
                if s.connect_ex(("127.0.0.1", PORT)) == 0:
                    s.close()
                    break
                s.close()
            except OSError:
                pass
            time.sleep(0.1)
        print("capability: env-only provider coverage (OpenAI/xAI/DeepSeek)")
        score = {a: 0 for a in AGENTS}
        for family in FAMILIES:
            print("  [%s]" % family)
            for agent in AGENTS:
                rc, out, hits = run_case(binary, agent, family, tmp, log_path)
                saw = any(h.get("path", "").endswith(family_path(family))
                          for h in hits)
                ok = rc == 0 and saw and "PONG" in out
                if ok:
                    score[agent] += 1
                print("    %-4s %-9s rc=%d stub=%-5s pong=%s" % (
                    "PASS" if ok else "FAIL", agent, rc, saw, "PONG" in out))
        print("  coverage: " + " ".join(
            "%s=%d/%d" % (a, score[a], len(FAMILIES)) for a in AGENTS))
        best = max(score[a] for a in AGENTS if a != "code888")
        win = score["code888"] > best
        print("  => code888=%d, best rival=%d: %s" % (
            score["code888"], best, "COVERAGE LEAD" if win else "no lead"))
        if args.do_assert and not win:
            print("FAILED: env-provider-coverage (code888 not strictly ahead)")
            return 2
        if args.do_assert:
            print("PASS: env-provider-coverage (code888 %d/%d, best rival %d/%d)"
                  % (score["code888"], len(FAMILIES), best, len(FAMILIES)))
        return 0
    finally:
        if stub is not None:
            stub.terminate()
            try:
                stub.wait(timeout=5)
            except subprocess.TimeoutExpired:
                stub.kill()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
