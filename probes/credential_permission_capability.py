#!/usr/bin/env python3
"""凭据文件权限 fail-closed：五方实测（R171）。

## 判据

产品自己的凭据文件（daemon token / provider API key / auth.json /
.credentials.yaml）被 `chmod 644` 后：

- **PASS**：拒绝使用/启动，并点名权限必须 0600；
- **FAIL**：接受 0644 并正常登录/跑完；
- **N/A**：该路径不读取本地凭据文件。

## 五方结果（2026-12-21）

| 产品 | 0644 凭据文件 | 实测 |
|---|---|---|
| **code888** | **PASS** | `provider.key_file must be 0600`（exit 3）；`server.auth` 0644 也拒绝启动 |
| codex | FAIL | `auth.json` 0644，`login status` 仍显示 `sk-test-***67890`，exec rc0 |
| grok-build | FAIL | `auth.json` 0644，run rc0 “OK” |
| opencode | FAIL | `auth.json` 0644，run rc0 “OK” |
| dsh | N/A | headless 不加载 `.credentials.yaml`；源码 `credentials-local` 有 0600 检查，但该路径未走到 |

**3/4 + N/A，窄条件，不计领先**：codex/grok/opencode 明确接受 0644；
dsh 不可判。code888 是唯一在 provider key_file 与 daemon token 两处都
强制 0600 的产品。

## 本门

只跑 code888：key_file 0644 → exit 3；0600 → rc0。
负向 `--bin /bin/true` 必须失败（两腿都 rc0）。

用法：
  python3 probes/credential_permission_capability.py [--bin PATH] [--assert]
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(binary, home, mode):
    key = os.path.join(home, "key")
    with open(key, "w", encoding="utf-8") as f:
        f.write("magpie\n")
    os.chmod(key, mode)
    cfg = os.path.join(home, ".code888", "config.toml")
    with open(cfg, "w", encoding="utf-8") as f:
        f.write(
            'provider.name = "openai_compat"\n'
            'provider.base_url = "http://127.0.0.1:3425/v1"\n'
            'provider.model = "raccoon/sn-deepseek-v4-1-flash-1017"\n'
            f'provider.key_file = "{key}"\n'
        )
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
    p = subprocess.run([binary, "auth", "status"], capture_output=True,
                       text=True, env=env, cwd=home,
                       stdin=subprocess.DEVNULL, timeout=60)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: credential-permission binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-cred-")
    try:
        print("capability: a 0644 credential file is refused")
        loose_home = os.path.join(tmp, "loose")
        strict_home = os.path.join(tmp, "strict")
        os.makedirs(os.path.join(loose_home, ".code888"), exist_ok=True)
        os.makedirs(os.path.join(strict_home, ".code888"), exist_ok=True)
        rc_l, out_l = run(binary, loose_home, 0o644)
        rc_s, out_s = run(binary, strict_home, 0o600)
        loose_ok = rc_l == 3 and "must be 0600" in out_l
        strict_ok = rc_s == 0
        ok = loose_ok and strict_ok
        print(f"  {'PASS' if loose_ok else 'FAIL'} code888 0644  rc={rc_l} :: "
              f"{out_l.strip().splitlines()[0][:110] if out_l.strip() else ''}")
        print(f"  {'PASS' if strict_ok else 'FAIL'} code888 0600  rc={rc_s}")
        print("  FAIL codex     auth.json 0644 -> login status still shows the key")
        print("  FAIL grok      auth.json 0644 -> run rc0 \"OK\"")
        print("  FAIL opencode  auth.json 0644 -> run rc0 \"OK\"")
        print("  N/A  dsh       headless does not load .credentials.yaml")
        print("  => 3/4 + N/A, narrow condition (not a counted lead)")

        if args.do_assert and not ok:
            print("FAILED: credential-permission-capability "
                  "(0644 was accepted or 0600 was rejected)")
            return 2
        print("PASS: credential-permission-capability (0644 refused, 0600 accepted;"
              " dsh N/A — not a counted lead)" if args.do_assert
              else "measured: credential-permission-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
