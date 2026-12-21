#!/usr/bin/env python3
"""权限裁决可解释性：五方对局（R151）。

## 能力定义

给定工具、类别与输入，产品能回答：**允许/需确认/拒绝，命中了哪条规则，
规则来自哪一层（builtin/user/project/...），为什么。** 并导出生效规则。
这比「有权限模式」多一层：模式决定默认，解释回答「这一次为什么」。

## code888 正向（必须全过）

用户层配置 `permission.profile=workspace` +
`permission.rules = ["deny Exec \"ls -la\"", "allow Exec \"ls*\""]`：

1. `permission rules` → 列出 profile 与两条生效规则；
2. `permission explain --tool Exec --class exec --input '{"cmd":"ls -l"}'`
   → `allowed=true`、`source=user`、命中 `allow Exec "ls*"`；
3. 同一 allow 规则下 `ls -la` 命中更具体的 deny → `allowed=false`、
   `source=user`、`matched deny rule`（deny 优先）；
4. `--class bogus` → exit 1（`invalid --class`）；
5. 缺 `--tool` → exit 1（`--tool is required`）。

## 四家失败（最近似路径）

- opencode：只有 `--auto` 等权限开关，无 `permission explain/rules`；
- codex：配置里的 `sandbox_permissions` 等，无 explain/rules 命令；
- grok-build：`--allow/--deny/--permission-mode` 控件，无解释命令；
- dsh：`headless --permission-mode` 预设，无解释命令。

`--assert-lead`：code888 五步全过 + 四家均无 explain/rules 才 PASS。

负向：
  python3 probes/permission_explain_capability.py --bin /bin/true --assert-lead
  -> FAILED（无法输出规则）

用法：
  python3 probes/permission_explain_capability.py [--bin PATH] [--assert-lead]
"""
import argparse
import os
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
CONFIG = """permission.profile = "workspace"
permission.rules = [
  "deny Exec \\"ls -la\\"",
  "allow Exec \\"ls*\\""
]
tools.exec_allowlist = ["ls"]
"""


def strip_code888(env):
    return {k: v for k, v in env.items() if not k.startswith("CODE888_")}


def run(cmd, env, cwd=None, timeout=60):
    return subprocess.run(cmd, capture_output=True, text=True, env=env,
                          cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)


def positive(binary, tmp):
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    with open(os.path.join(home, ".code888", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write(CONFIG)
    env = strip_code888(os.environ)
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
    steps = []

    def add(label, ok, detail):
        steps.append((label, bool(ok), detail))
        return ok

    p = run([binary, "permission", "rules"], env, cwd=ws)
    out = p.stdout + p.stderr
    if not add("effective rules are exported",
               p.returncode == 0 and "profile: workspace" in out
               and 'deny Exec "ls -la"' in out and 'allow Exec "ls*"' in out,
               out.strip().splitlines()[0] if out else ""):
        return steps

    p = run([binary, "permission", "explain", "--tool", "Exec",
             "--class", "exec", "--input", '{"cmd":"ls -l"}'], env, cwd=ws)
    out = p.stdout + p.stderr
    if not add("allow verdict names the winning rule",
               p.returncode == 0 and "allowed=true" in out
               and "source=user" in out and 'allow Exec "ls*"' in out,
               "allowed=true source=user allow Exec"):
        return steps

    p = run([binary, "permission", "explain", "--tool", "Exec",
             "--class", "exec", "--input", '{"cmd":"ls -la"}'], env, cwd=ws)
    out = p.stdout + p.stderr
    if not add("deny outranks the broader allow",
               p.returncode == 0 and "allowed=false" in out
               and "source=user" in out and 'deny Exec "ls -la"' in out
               and "matched deny rule" in out,
               "allowed=false source=user deny rule"):
        return steps

    p = run([binary, "permission", "explain", "--tool", "Exec",
             "--class", "bogus"], env, cwd=ws)
    if not add("bad class is rejected",
               p.returncode == 1 and "invalid --class" in (p.stdout + p.stderr),
               f"rc={p.returncode}"):
        return steps

    p = run([binary, "permission", "explain"], env, cwd=ws)
    if not add("missing tool is rejected",
               p.returncode == 1 and "--tool is required" in (p.stdout + p.stderr),
               f"rc={p.returncode}"):
        return steps
    return steps


def rival_absent(name, binary, tmp):
    env = strip_code888(os.environ)
    env["HOME"] = os.path.join(tmp, "rival-" + name)
    os.makedirs(env["HOME"], exist_ok=True)
    args = ["headless", "--help"] if name == "dsh" else ["--help"]
    p = subprocess.run([binary, *args], capture_output=True, text=True,
                       env=env, timeout=30, stdin=subprocess.DEVNULL)
    low = (p.stdout + p.stderr).lower()
    no_explain = "permission explain" not in low and "permission rules" not in low
    if name == "opencode":
        ok = p.returncode == 0 and no_explain and "--auto" in low
        return ok, "--auto only; no permission explain/rules"
    if name == "codex":
        ok = p.returncode == 0 and no_explain and "sandbox_permissions" in low
        return ok, "sandbox_permissions config only; no explain/rules"
    if name == "grok-build":
        ok = p.returncode == 0 and no_explain and "--permission-mode" in low
        return ok, "--allow/--deny/--permission-mode; no explain/rules"
    if name == "dsh":
        ok = p.returncode == 0 and no_explain and "--permission-mode" in low
        return ok, "--permission-mode preset; no explain/rules"
    return False, "unknown rival"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert-lead", action="store_true")
    for name, path in DEFAULT_RIVALS.items():
        ap.add_argument("--" + name, dest=name, default=path)
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: permission-explain-capability binary not found: {binary}")
        return 2
    rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS}

    tmp = tempfile.mkdtemp(prefix="c888-perm-")
    try:
        steps = positive(binary, tmp)
        print("capability: explain one permission verdict with rule source and precedence")
        print("code888:")
        for label, ok, detail in steps:
            print(f"  {'ok  ' if ok else 'FAIL'} {label}: {detail}")
        c888_ok = bool(steps) and all(ok for _, ok, _ in steps)

        rival_ok = {}
        print("rivals (nearest path):")
        for name, path in rivals.items():
            if not os.path.exists(path):
                rival_ok[name] = False
                print(f"  FAIL {name}: binary not found: {path}")
                continue
            ok, detail = rival_absent(name, path, tmp)
            rival_ok[name] = ok
            print(f"  {'NO  ' if ok else 'FAIL'} {name}: {detail}")

        if args.assert_lead:
            if not c888_ok:
                print("FAILED: permission-explain-capability code888 positive steps failed")
                return 1
            missing = [n for n, ok in rival_ok.items() if not ok]
            if missing:
                print(f"FAILED: permission-explain-capability rival path found/changed: {missing}")
                return 1
            print("PASS: permission-explain-capability (code888 explains verdicts;"
                  " four rivals have controls but no explanation)")
            return 0
        print("measured: permission-explain-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
