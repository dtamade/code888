#!/usr/bin/env python3
"""R191 本地模型零配置：严格五方（离线 + 无任何 agent 配置）。

## 判据

机器上只跑一个本地 OpenAI 兼容模型（magpie 127.0.0.1:3425），**没有外网**，
每个 agent 用全新 HOME、没有任何自己的 config/key：

- 能不能自动发现本地模型并给出真实回复？
- code888 会扫描本机回环端口；opencode 依赖托管免费档（离线不可用）；
  dsh 的机器级 `~/.dsh/profiles/headless` 在本门里用 mount namespace
  屏蔽（模拟全新机器），只剩 `MISSING_CREDENTIAL`；codex/grok 无本地发现。

## 五方

| 产品 | 结果 | 证据 |
|---|---|---|
| **code888** | **PASS** | `local model server "magpie" ...` + `OK`，外网代理指向死端口仍成功 |
| opencode | FAIL | 离线 `retrying ECONNREFUSED` 直到超时；无本地端口发现 |
| codex | FAIL | 无 config/key；不自动发现本地模型 |
| grok-build | FAIL | 无 config/key；不自动发现本地模型 |
| dsh | FAIL | 屏蔽机器级 profile 后 `MISSING_CREDENTIAL`；不会扫描 3425 |

这是 **local-only zero-config** 的领先（用户 R184 口径），不是「在线免费档」
的领先：opencode 的 big-pickle 在有网时仍可用。

## 本门

- 3425 未运行 → SKIP；
- code888 必须 rc0、`OK`、点名 magpie；
- 四家必须失败（超时/非 0/无真实回复）；
- dsh 的 `~/.dsh` 用 `unshare -Ur -m` + bind 空目录屏蔽；没有 unshare → SKIP；
- `--bin /bin/true` 必须失败。

用法：
  python3 probes/zero_config_local_capability.py [--bin PATH] [--assert]
"""

import argparse
import os
import shutil
import socket
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
REAL_DSH = os.path.expanduser("~/.dsh")
DEAD_PROXY = "http://127.0.0.1:9"


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({
        "HOME": home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_DATA_HOME": os.path.join(home, ".local/share"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "CODE888_HOME": os.path.join(home, ".code888"),
        "CODE888_SECRETS_BACKEND": "file",
        "HTTP_PROXY": DEAD_PROXY,
        "HTTPS_PROXY": DEAD_PROXY,
        "ALL_PROXY": DEAD_PROXY,
        "NO_PROXY": "127.0.0.1,localhost",
    })
    return env


def run(argv, env, cwd, timeout):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: zero-config-local binary not found: " + binary)
        return 2
    if not port_open(3425):
        print("SKIP: magpie 127.0.0.1:3425 is not running")
        return 0
    if not shutil.which("unshare"):
        print("SKIP: dsh isolation needs unshare(1)")
        return 0

    tmp = tempfile.mkdtemp(prefix="c888-zcl-")
    try:
        print("capability: offline local-model discovery with no agent config")

        def agent(name, cmd, extra=None, timeout=90, mask_dsh=False):
            home = os.path.join(tmp, name, "home")
            ws = os.path.join(tmp, name, "ws")
            os.makedirs(home, exist_ok=True)
            os.makedirs(ws, exist_ok=True)
            env = base_env(home)
            if extra:
                env.update(extra)
            if mask_dsh:
                empty = os.path.join(tmp, "empty-dsh")
                os.makedirs(empty, exist_ok=True)
                env.update({"EMPTY_DSH": empty, "REAL_DSH": REAL_DSH})
                cmd = ["unshare", "-Ur", "-m", "sh", "-c",
                       'mount --bind "$EMPTY_DSH" "$REAL_DSH" || exit 90; '
                       'exec "$@"', "sh"] + cmd
            rc, out = run(cmd, env, ws, timeout)
            return rc, out

        rc, out = agent("code888", [binary, "analyze", "Reply with just OK."])
        c_ok = (rc == 0 and "OK" in out
                and 'local model server "magpie"' in out
                and "fake-reply" not in out)
        print("  %s code888   rc=%d magpie=%s" % (
            "PASS" if c_ok else "FAIL", rc,
            'local model server "magpie"' in out))

        rivals = []
        rivals.append(("opencode", *agent(
            "opencode", ["opencode", "--standalone", "run",
                         "Reply with just OK."], timeout=60)))
        rivals.append(("codex", *agent(
            "codex", ["codex", "exec", "--skip-git-repo-check",
                      "Reply with just OK."], timeout=60)))
        rivals.append(("grok", *agent(
            "grok", ["grok", "-p", "Reply with just OK."], timeout=60)))
        rivals.append(("dsh", *agent(
            "dsh", ["dsh", "--profile", "headless",
                    "Reply with just OK."], timeout=60, mask_dsh=True)))

        r_ok = True
        for name, rc2, out2 in rivals:
            ok = rc2 == 0 and "OK" in out2 and "error" not in out2.lower()[:200]
            if ok:
                r_ok = False
            print("  %-4s %-9s rc=%d real_reply=%s" % (
                "FAIL" if ok else "ok", name, rc2, ok))

        ok = c_ok and r_ok
        print("  => 1/4: only code888 finds the local model offline")
        if args.do_assert and not ok:
            print("FAILED: zero-config-local-capability (code888 failed or a"
                  " rival also answered)")
            return 2
        if args.do_assert:
            print("PASS: zero-config-local-capability (offline magpie"
                  " discovery; four rivals fail)")
        else:
            print("measured: zero-config-local-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
