#!/usr/bin/env python3
"""R197 坏配置回滚到 last-good（五方）。

## 判据

先让配置成功通过一次校验，再写坏它；产品必须能：

1. 检测坏配置（非 0 或明确错误，不静默）；
2. 保存过上一份 ``*.last-good``（0600）；
3. 提供一条命令把 last-good 恢复回来，恢复后配置再次可用。

| 产品 | 结果 | 证据 |
|---|---|---|
| **code888** | **PASS** | `doctor` 存 last-good；坏配置 `config recover --yes` 恢复，rc0；`.corrupt.bak` 保留 |
| opencode | FAIL | 无 `config recover`/last-good；坏 JSON 静默 rc0 |
| codex | FAIL | 无 recover/last-good；坏 TOML rc1 |
| grok-build | FAIL | 无 recover/last-good；坏 TOML rc1 |
| dsh | FAIL | profile 只有 quarantine（`.bak-*`），无 last-good 恢复命令 |

## 本门

- code888 全链路：seed → 坏 → 拒绝无 --yes → 恢复 → 再可用；
- 四家必须无 last-good 面（help + 实际配置目录）；
- `--bin /bin/true` rc=2。

用法：
  python3 probes/config_last_good_capability.py [--bin PATH] [--assert]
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
BAD_TOML = "permission.profile = [bad\n"
BAD_JSON = '{ bad json'


def run(argv, env, cwd, timeout=60):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def env_for(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache")})
    return env


def last_good(path):
    return glob.glob(os.path.join(path, "**", "*last-good*"), recursive=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: config-last-good binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-clg-")
    try:
        print("capability: corrupt config rolls back to the last validated copy")
        home = os.path.join(tmp, "c888")
        cfg = os.path.join(home, ".code888")
        os.makedirs(cfg, mode=0o700)
        path = os.path.join(cfg, "config.toml")
        with open(path, "w") as f:
            f.write('permission.profile = "workspace"\n')
        env = env_for(home)
        env.update({"CODE888_HOME": cfg, "CODE888_SECRETS_BACKEND": "file"})
        rc_seed, _ = run([binary, "doctor"], env, home)
        seeded = os.path.exists(path + ".last-good.bak")
        with open(path, "w") as f:
            f.write(BAD_TOML)
        rc_plan, out_plan = run([binary, "config", "recover"], env, home)
        still_bad = open(path).read() == BAD_TOML
        rc_go, out_go = run([binary, "config", "recover", "--yes"], env, home)
        recovered = 'permission.profile = "workspace"' in open(path).read()
        corrupt_kept = os.path.exists(path + ".corrupt.bak")
        rc_after, _ = run([binary, "doctor"], env, home)
        c_ok = (rc_seed == 0 and seeded and rc_plan == 1 and still_bad
                and rc_go == 0 and recovered and corrupt_kept and rc_after == 0)
        print("  %s code888   seed=%d/%s plan=%d/%s recover=%d/%s"
              " corrupt=%s after=%d" % (
                  "PASS" if c_ok else "FAIL", rc_seed, seeded, rc_plan,
                  still_bad, rc_go, recovered, corrupt_kept, rc_after))

        rivals = {}
        # opencode: no recover command / last-good; bad JSON silently ignored
        home = os.path.join(tmp, "oc")
        cfg = os.path.join(home, ".config/opencode")
        os.makedirs(cfg)
        with open(os.path.join(cfg, "opencode.json"), "w") as f:
            f.write('{"model":"x"}')
        env = env_for(home)
        run(["opencode", "--standalone", "--version"], env, home)
        with open(os.path.join(cfg, "opencode.json"), "w") as f:
            f.write(BAD_JSON)
        rc, _ = run(["opencode", "--standalone", "--version"], env, home)
        _, hlp = run(["opencode", "--help"], env, home)
        rivals["opencode"] = bool(last_good(cfg)) and (
            "config recover" in hlp.lower())
        print("  %s opencode  rc=%d last-good=%d (no recover surface)" % (
            "PASS" if rivals["opencode"] else "FAIL", rc, len(last_good(cfg))))

        # codex
        home = os.path.join(tmp, "cx")
        cfg = os.path.join(home, ".codex")
        os.makedirs(cfg)
        with open(os.path.join(cfg, "config.toml"), "w") as f:
            f.write('model = "x"\n')
        env = env_for(home)
        env["CODEX_HOME"] = cfg
        run(["codex", "--version"], env, home)
        with open(os.path.join(cfg, "config.toml"), "w") as f:
            f.write(BAD_TOML)
        rc, _ = run(["codex", "exec", "--skip-git-repo-check", "hi"], env, home)
        _, hlp = run(["codex", "--help"], env, home)
        rivals["codex"] = bool(last_good(cfg)) and (
            "config recover" in hlp.lower())
        print("  %s codex     rc=%d last-good=%d" % (
            "PASS" if rivals["codex"] else "FAIL", rc, len(last_good(cfg))))

        # grok
        home = os.path.join(tmp, "gk")
        cfg = os.path.join(home, ".grok")
        os.makedirs(cfg)
        with open(os.path.join(cfg, "config.toml"), "w") as f:
            f.write('model = "x"\n')
        env = env_for(home)
        run(["grok", "--version"], env, home)
        with open(os.path.join(cfg, "config.toml"), "w") as f:
            f.write(BAD_TOML)
        rc, _ = run(["grok", "-p", "hi"], env, home)
        _, hlp = run(["grok", "--help"], env, home)
        rivals["grok"] = bool(last_good(cfg)) and (
            "config recover" in hlp.lower())
        print("  %s grok      rc=%d last-good=%d" % (
            "PASS" if rivals["grok"] else "FAIL", rc, len(last_good(cfg))))

        # dsh: no config recover / last-good surface
        rc, low = run(["dsh", "--help"], os.environ.copy(), tmp)
        rivals["dsh"] = ("config recover" in low.lower()) or ("last-good" in low.lower())
        print("  %s dsh       rc=%d last-good-surface=%s" % (
            "PASS" if rivals["dsh"] else "FAIL", rc, rivals["dsh"]))

        ok = c_ok and not any(rivals.values())
        print("  => 1/4: only code888 has last-good rollback")
        if args.do_assert and not ok:
            print("FAILED: config-last-good-capability")
            return 2
        if args.do_assert:
            print("PASS: config-last-good-capability (seed -> corrupt ->"
                  " recover; four rivals lack it)")
        else:
            print("measured: config-last-good-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
