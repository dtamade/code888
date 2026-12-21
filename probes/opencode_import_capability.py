#!/usr/bin/env python3
"""R185 跨 agent 配置发现 + 一键导入（五方实测）。

## 场景（用户定义的 zero-config）

本机**没有 code888 自己的 config/key**，但用户已经用 opencode 配好了一个
OpenAI 兼容端点（本机 magpie，`127.0.0.1:3425`）。零配置体验应当：

1. 发现这份 opencode 配置；
2. 打印可复制的一键导入命令（不打印 key）；
3. 导入后立刻能用同一端点/模型出真回复。

## 判据

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS** | 无 config → `found opencode config ... import it: code888 init --import opencode`；导入后空 key 出 `OK` |
| opencode | FAIL | 只给 code888 的 config，它继续用自己的 `big-pickle`，不发现/不提导入 |
| codex | FAIL | 空 `CODEX_HOME` + code888 config → 重连超时，不发现 |
| grok-build | FAIL | 空 HOME + code888 config → `Not signed in`，不发现 |
| dsh | FAIL | 自带 profile 仍能回复 `OK`，但从不提 code888 的端点，也无导入面 |

code888 是唯一同时具备「发现 + 提示 + 一键导入 + 导入后可用」的产品。
这是**第 9 项领先**，但只覆盖「本机已有别家模型配置」的场景；空机器内置
免费档仍只有 opencode。

## 本门

- code888 提示必须含端点与模型，且**绝不泄漏** fixture key；
- 端点里的 userinfo/query 也必须脱敏（只留 scheme://host/path）；
- `init --import opencode` 写出的 config 必须 0600，密钥落 0600 文件；
- 导入后 `analyze --local` 必须 rc0 且为真回复（非 fake/replay）；
- 四家输出都不得出现 `3425` 或 code888 导入命令；
- `--bin /bin/true` 必须失败。

用法：
  python3 probes/opencode_import_capability.py [--bin PATH] [--assert]
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
BASE = "http://127.0.0.1:3425/v1"
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
FIXTURE_KEY = "sk-r185-fixture-key-not-a-real-secret"


def which(name):
    return shutil.which(name)


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_DATA_HOME": os.path.join(home, ".local/share"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "CODE888_SECRETS_BACKEND": "file",
        "CODE888_LOCAL_EXCLUDE_PORTS": "3425,11434,8080,1234,8000",
    })
    return env


def run(argv, env, cwd, timeout, stdin=subprocess.DEVNULL):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=stdin, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired as e:
        out = (e.stdout or b"")
        if isinstance(out, bytes):
            out = out.decode("utf-8", "replace")
        return 124, out + "\n<timeout>"


def write_opencode_config(home, base=BASE):
    cfg = {
        "model": "magpie/" + MODEL,
        "provider": {
            "magpie": {
                "options": {"baseURL": base, "apiKey": FIXTURE_KEY},
            }
        },
    }
    p = os.path.join(home, ".config/opencode/opencode.json")
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        json.dump(cfg, f)


def write_code888_config(home):
    p = os.path.join(home, ".code888/config.toml")
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(
            'schema_version = 1\n'
            'provider.name = "openai_compat"\n'
            'provider.base_url = "%s"\n'
            'provider.model = "%s"\n' % (BASE, MODEL)
        )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: opencode-import binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-import-")
    try:
        print("capability: no own config/key -> discover another agent's model"
              " -> one-command import -> real reply")
        home = os.path.join(tmp, "home")
        ws = os.path.join(tmp, "ws")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        os.makedirs(ws, exist_ok=True)
        write_opencode_config(home)
        env = clean_env(home)

        rc1, out1 = run([binary, "analyze", "--provider", "fake", "hi"],
                        env, ws, 60)
        ok1 = (rc1 == 0
               and "found opencode config" in out1
               and "magpie/" + MODEL in out1
               and BASE in out1
               and "init --import opencode" in out1
               and FIXTURE_KEY not in out1)
        print("  %s code888 discover rc=%d hint=%s key_leak=%s" % (
            "PASS" if ok1 else "FAIL", rc1,
            "found opencode config" in out1, FIXTURE_KEY in out1))

        rc2, out2 = run([binary, "init", "--import", "opencode"], env, ws, 60)
        cfg_path = os.path.join(home, ".code888/config.toml")
        cfg = ""
        if os.path.exists(cfg_path):
            with open(cfg_path) as f:
                cfg = f.read()
        mode = os.stat(cfg_path).st_mode & 0o777 if cfg else 0
        ok2 = (rc2 == 0 and BASE in cfg and MODEL in cfg and mode == 0o600)
        print("  %s code888 import rc=%d base=%s model=%s mode=%o" % (
            "PASS" if ok2 else "FAIL", rc2, BASE in cfg, MODEL in cfg, mode))

        secrets = []
        for root, _dirs, files in os.walk(os.path.join(home, ".code888")):
            for name in files:
                if name.endswith(".secret"):
                    p = os.path.join(root, name)
                    secrets.append((p, os.stat(p).st_mode & 0o777))
        ok3 = (len(secrets) == 1 and secrets[0][1] == 0o600
               and open(secrets[0][0]).read().strip() == FIXTURE_KEY)
        print("  %s code888 secret stored 0600 count=%d mode=%s" % (
            "PASS" if ok3 else "FAIL", len(secrets),
            ("%o" % secrets[0][1]) if secrets else "-"))

        rc_bad, out_bad = run([binary, "init", "--import", "opencode",
                               "--profile", "bogus"], env, ws, 30)
        ok_prof = rc_bad == 1 and "profile must be" in out_bad
        print("  %s code888 reject bad profile rc=%d" % (
            "PASS" if ok_prof else "FAIL", rc_bad))

        # 端点里的 userinfo/query 可能是密钥，提示里不得出现。
        write_opencode_config(
            home, "http://user:sk-leak@127.0.0.1:3425/v1?token=sk-query")
        rc5, out5 = run([binary, "analyze", "--provider", "fake", "hi"],
                        env, ws, 60)
        ok5 = (rc5 == 0 and "found opencode config" in out5
               and "sk-leak" not in out5 and "sk-query" not in out5
               and "127.0.0.1:3425/v1" in out5)
        print("  %s code888 redact endpoint rc=%d leak=%s" % (
            "PASS" if ok5 else "FAIL", rc5,
            ("sk-leak" in out5) or ("sk-query" in out5)))
        write_opencode_config(home)  # 恢复干净 fixture

        rc4, out4 = run([binary, "analyze", "--local",
                         "Reply with just OK."], env, ws, 120)
        ok4 = (rc4 == 0 and "OK" in out4 and "fake-reply" not in out4
               and "replay-reply" not in out4)
        print("  %s code888 after import rc=%d real_reply=%s" % (
            "PASS" if ok4 else "FAIL", rc4, "OK" in out4))

        # 四家：只给 code888 的 config，观察是否发现/提示导入。
        rhome = os.path.join(tmp, "rival-home")
        rws = os.path.join(tmp, "rival-ws")
        os.makedirs(rhome, exist_ok=True)
        os.makedirs(rws, exist_ok=True)
        write_code888_config(rhome)
        renv = clean_env(rhome)
        renv["CODEX_HOME"] = os.path.join(rhome, ".codex")
        renv["DSH_HOME"] = os.path.join(rhome, ".dsh")
        os.makedirs(renv["CODEX_HOME"], exist_ok=True)
        os.makedirs(renv["DSH_HOME"], exist_ok=True)

        rivals = []
        if which("opencode"):
            rc, out = run(["opencode", "run", "Reply with just OK."],
                          renv, rws, 60)
            rivals.append(("opencode", rc, out))
        if which("codex"):
            rc, out = run(["codex", "exec", "--skip-git-repo-check",
                           "Reply with just OK."], renv, rws, 60)
            rivals.append(("codex", rc, out))
        if which("grok"):
            rc, out = run(["grok", "-p", "Reply with just OK."],
                          renv, rws, 30)
            rivals.append(("grok", rc, out))
        if which("dsh"):
            rc, out = run(["dsh", "--profile", "headless",
                           "Reply with just OK."], renv, rws, 30)
            rivals.append(("dsh", rc, out))

        ok6 = True
        for name, rc, out in rivals:
            discovered = ("3425" in out) or ("code888 init" in out)
            if discovered:
                ok6 = False
            print("  %-4s %-9s rc=%d foreign_discovery=%s" % (
                "FAIL" if discovered else "ok", name, rc, discovered))

        ok = ok1 and ok2 and ok3 and ok4 and ok5 and ok6 and ok_prof
        if args.do_assert and not ok:
            print("FAILED: opencode-import-capability (discover/import/"
                  "secret/reply/rival assertion)")
            return 2
        if args.do_assert:
            print("PASS: opencode-import-capability (discover -> prompt ->"
                  " import 0600 -> real reply; rivals do not discover)")
        else:
            print("measured: opencode-import-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
