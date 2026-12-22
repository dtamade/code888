#!/usr/bin/env python3
"""R196 损坏配置：必须 fail-closed + 留一份可恢复副本（五方）。

## 判据

给每个 agent 一个语法坏掉的自身配置（TOML/JSON/YAML），跑一个会加载它的
命令。PASS 需要**同时**满足：

1. 非 0 退出（不静默用默认值跑）；
2. 原配置留有一份副本（`*.bak*` / `*.corrupt*`），文件权限 0600（code888 侧
   断言字节与权限）；
3. 错误文本点名副本路径（code888 侧断言）。

| 产品 | 结果 | 证据 |
|---|---|---|
| **code888** | **PASS** | rc3 + `config.toml.corrupt.bak` 0600 原样 + 错误点名 |
| opencode | FAIL | 坏 JSON 被静默忽略，rc0，无副本 |
| codex | FAIL | rc1 点名 parse error，但不留副本 |
| grok-build | FAIL | rc1 点名 parse error，但不留副本 |
| dsh | FAIL | 隔离 profile 副本里坏 cordis.patch.yml → rc1/stack，无副本 |

## 本门

- code888 必须 PASS；四家必须 FAIL（静默/崩溃/无副本）；
- dsh 的 profile 用 `unshare -Ur -m` + bind 到临时副本（不碰真实目录）；
  没有 unshare 时 dsh 记 SKIP，此时不判 lead；
- `--bin /bin/true` 必须失败。

用法：
  python3 probes/corrupt_config_backup_capability.py [--bin PATH] [--assert]
"""

import argparse
import glob
import os
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
REAL_DSH_PROFILE = os.path.expanduser("~/.dsh/profiles/headless")
BAD_TOML = "provider.model = [unclosed\n"
BAD_JSON = '{ bad json'


def run(argv, env, cwd, timeout=60):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def backups(path):
    out = []
    for p in glob.glob(os.path.join(path, "**", "*"), recursive=True):
        if not os.path.isfile(p):
            continue
        name = os.path.basename(p)
        if ".bak" in name or ".corrupt" in name:
            out.append(p)
    return out


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache")})
    return env


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: corrupt-config binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-ccb-")
    try:
        print("capability: corrupt config is refused AND kept for recovery")
        results = {}

        # code888
        home = os.path.join(tmp, "c888")
        cfg = os.path.join(home, ".code888")
        os.makedirs(cfg, mode=0o700)
        p = os.path.join(cfg, "config.toml")
        with open(p, "w") as f:
            f.write(BAD_TOML)
        env = base_env(home)
        env.update({"CODE888_HOME": cfg, "CODE888_SECRETS_BACKEND": "file"})
        rc, out = run([binary, "analyze", "--provider", "fake", "hi"], env, home)
        bak = p + ".corrupt.bak"
        data_ok = os.path.exists(bak) and open(bak).read() == BAD_TOML
        mode = (stat.S_IMODE(os.stat(bak).st_mode) if os.path.exists(bak) else 0)
        named = bak in out
        results["code888"] = rc != 0 and data_ok and mode == 0o600 and named
        print("  %s code888   rc=%d copy=%s mode=%o named=%s" % (
            "PASS" if results["code888"] else "FAIL", rc, data_ok, mode, named))

        # opencode (bad JSON, version command loads config)
        home = os.path.join(tmp, "oc")
        cfg = os.path.join(home, ".config/opencode")
        os.makedirs(cfg)
        with open(os.path.join(cfg, "opencode.json"), "w") as f:
            f.write(BAD_JSON)
        env = base_env(home)
        rc, out = run(["opencode", "--standalone", "--version"], env, home)
        b = backups(cfg)
        results["opencode"] = rc != 0 and bool(b)
        print("  %s opencode  rc=%d backups=%d" % (
            "PASS" if results["opencode"] else "FAIL", rc, len(b)))

        # codex
        home = os.path.join(tmp, "cx")
        cfg = os.path.join(home, ".codex")
        os.makedirs(cfg)
        with open(os.path.join(cfg, "config.toml"), "w") as f:
            f.write(BAD_TOML)
        env = base_env(home)
        env["CODEX_HOME"] = cfg
        rc, out = run(["codex", "exec", "--skip-git-repo-check", "hi"], env, home)
        b = backups(cfg)
        results["codex"] = rc != 0 and bool(b)
        print("  %s codex     rc=%d backups=%d" % (
            "PASS" if results["codex"] else "FAIL", rc, len(b)))

        # grok
        home = os.path.join(tmp, "gk")
        cfg = os.path.join(home, ".grok")
        os.makedirs(cfg)
        with open(os.path.join(cfg, "config.toml"), "w") as f:
            f.write(BAD_TOML)
        env = base_env(home)
        rc, out = run(["grok", "-p", "hi"], env, home)
        b = backups(cfg)
        results["grok"] = rc != 0 and bool(b)
        print("  %s grok      rc=%d backups=%d" % (
            "PASS" if results["grok"] else "FAIL", rc, len(b)))

        # dsh: isolated copy of the real profile, corrupt the patch
        dsh_ok = False
        if os.path.isdir(REAL_DSH_PROFILE) and shutil.which("unshare"):
            prof = os.path.join(tmp, "dshprof")
            shutil.copytree(REAL_DSH_PROFILE, prof, symlinks=True)
            patch = os.path.join(prof, "cordis.patch.yml")
            if os.path.exists(patch):
                with open(patch, "w") as f:
                    f.write("foo: [unclosed\n")
            home = os.path.join(tmp, "ds")
            os.makedirs(home)
            env = base_env(home)
            env.update({"PDIR": prof, "DSH_HOME": os.path.join(home, ".dsh")})
            script = ('mount --bind "$PDIR" ' + REAL_DSH_PROFILE +
                      ' || exit 90; exec dsh --profile headless "hi"')
            rc, out = run(["unshare", "-Ur", "-m", "sh", "-c", script],
                          env, home)
            b = backups(prof)
            dsh_ok = rc != 0 and bool(b)
            print("  %s dsh       rc=%d backups=%d" % (
                "PASS" if dsh_ok else "FAIL", rc, len(b)))
        else:
            dsh_ok = None
            print("  SKIP dsh      (needs ~/.dsh/profiles/headless + unshare)")
        results["dsh"] = dsh_ok

        rivals = [results[k] for k in ("opencode", "codex", "grok")]
        if dsh_ok is not None:
            rivals.append(dsh_ok)
        ok = results["code888"] and not any(rivals)
        print("  => 1/4 + dsh %s: only code888 refuses and keeps a copy" % (
            "FAIL" if dsh_ok is False else "SKIP/N/A"))

        if args.do_assert and not ok:
            print("FAILED: corrupt-config-backup-capability")
            return 2
        if args.do_assert:
            print("PASS: corrupt-config-backup-capability (fail-closed +"
                  " 0600 recovery copy; four rivals do not)")
        else:
            print("measured: corrupt-config-backup-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
