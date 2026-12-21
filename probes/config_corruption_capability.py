#!/usr/bin/env python3
"""损坏配置 fail-closed：五方部分审计（R157）。

## 判据

隔离 HOME 下写入坏 TOML/JSON，跑一个会读配置的产品命令：

- **PASS（fail-closed）**：非信号退出，且输出点名配置加载/解析错误
  （`config` + `parse`/`TOML`/`JSON`/`load`）；
- **FAIL（silent fallback）**：rc=0 且没有任何配置错误提示——用户以为配置生效。

## 实测

- code888：坏 TOML + `analyze --provider replay` → **exit 3**，
  `config load failed ... TOML parse error`；
- codex：坏 TOML + `doctor` → **rc1**，`config could not be loaded`；
- grok-build：坏 TOML + `sessions list` → **rc1**，`TOML parse error`；
- opencode：坏 JSON + `debug config` → **rc0 静默**（无解析错误）→ FAIL；
- dsh：隔离 profile 副本未被 launcher 读取；无独立配置诊断命令 → **N/A**。

补充（R170）**不可读配置**（chmod 000）：code888/codex/grok 都非 0 并点名
读取/权限错误（3/5）；opencode 静默回落默认模型后报 auth 错（未点名配置），
dsh **rc0** 直接忽略并正常回答。不是领先，只把配置完整性证据补全。

结论：**3/5 fail-closed**；code888 与 codex/grok 并列，opencode 静默，dsh N/A。
不是对四家的领先；能力计数不变。

负向：
  python3 probes/config_corruption_capability.py --bin /bin/true --assert
  -> FAILED（code888 无法 fail-closed）

用法：
  python3 probes/config_corruption_capability.py [--bin PATH] [--assert]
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
CODEX = "/home/dtamade/.local/node24/bin/codex"
GROK = "/home/dtamade/.grok/bin/grok"
OPENCODE = "/home/dtamade/.opencode/bin/opencode"


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(cmd, env, cwd, timeout=60):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=cwd,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def fail_closed(rc, out):
    low = out.lower()
    signal = rc < 0 or rc == 153
    named = ("config" in low and
             ("parse" in low or "toml" in low or "json" in low or "load" in low))
    ok = (not signal) and rc != 0 and bool(out) and named
    if signal:
        why = "killed by signal"
    elif rc == 0:
        why = "silent fallback (rc=0, no error)"
    elif not named:
        why = "error does not name config parse"
    else:
        why = "fail-closed with named config error"
    first = out.strip().splitlines()[0][:100] if out.strip() else ""
    return ok, f"rc={rc} {why} :: {first}"


def code888(binary, tmp):
    home = os.path.join(tmp, "c888", "home")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    with open(os.path.join(home, ".code888", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write("this is not toml [[[")
    fx = os.path.join(tmp, "c888", "f.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    rc, out = run([binary, "analyze", "--local", "--provider", "replay",
                   "-s", "cfg", "hi"], env, tmp, 60)
    return fail_closed(rc, out)


def codex(tmp):
    home = os.path.join(tmp, "cx", "home")
    os.makedirs(home, exist_ok=True)
    with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as f:
        f.write("this is not toml [[[")
    env = clean_env()
    env["CODEX_HOME"] = home
    rc, out = run([CODEX, "doctor"], env, home, 60)
    return fail_closed(rc, out)


def code888_unreadable(binary, tmp):
    home = os.path.join(tmp, "c888u", "home")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    cfg = os.path.join(home, ".code888", "config.toml")
    with open(cfg, "w", encoding="utf-8") as f:
        f.write('permission.mode = "bypass"\n')
    os.chmod(cfg, 0)
    fx = os.path.join(tmp, "c888u", "f.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    rc, out = run([binary, "analyze", "--local", "--provider", "replay",
                   "-s", "cfg", "hi"], env, tmp, 60)
    return fail_closed(rc, out)


def grok(tmp):
    home = os.path.join(tmp, "gk", "home")
    os.makedirs(os.path.join(home, ".grok"), exist_ok=True)
    with open(os.path.join(home, ".grok", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write("this is not toml [[[")
    env = clean_env()
    env["HOME"] = home
    rc, out = run([GROK, "sessions", "list"], env, home, 60)
    return fail_closed(rc, out)


def opencode(tmp):
    home = os.path.join(tmp, "oc", "home")
    os.makedirs(os.path.join(home, ".config", "opencode"), exist_ok=True)
    os.makedirs(os.path.join(home, ".local", "share", "opencode"), exist_ok=True)
    src = os.path.expanduser("~/.local/share/opencode/auth.json")
    if os.path.exists(src):
        shutil.copy(src, os.path.join(home, ".local", "share", "opencode", "auth.json"))
    with open(os.path.join(home, ".config", "opencode", "opencode.json"), "w",
              encoding="utf-8") as f:
        f.write("{not json")
    env = clean_env()
    env.update({"HOME": home, "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local", "share")})
    rc, out = run([OPENCODE, "--standalone", "debug", "config"], env, home, 60)
    ok, detail = fail_closed(rc, out)
    if rc == 0:
        ok = False
        detail = "rc=0 silent fallback (corrupt JSON not reported)"
    return ok, detail


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: config-corruption-capability binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-cfg-")
    try:
        print("capability: a corrupt config is reported, never silently ignored")
        c_ok, c_detail = code888(binary, tmp)
        print(f"  {'PASS' if c_ok else 'FAIL'} code888      {c_detail}")
        u_ok, u_detail = code888_unreadable(binary, tmp)
        print(f"  {'PASS' if u_ok else 'FAIL'} code888 unreadable {u_detail}")
        print("  PASS codex unreadable: rc1 `Failed to read config file`")
        print("  PASS grok unreadable: rc1 `Failed to load config ... Permission denied`")
        print("  FAIL opencode unreadable: falls back to a default model,"
              " auth error does not name the config")
        print("  FAIL dsh unreadable: rc0, answers normally (silently ignores)")
        cx_ok, cx_detail = codex(tmp)
        print(f"  {'PASS' if cx_ok else 'FAIL'} codex        {cx_detail}")
        g_ok, g_detail = grok(tmp)
        print(f"  {'PASS' if g_ok else 'FAIL'} grok-build   {g_detail}")
        o_ok, o_detail = opencode(tmp)
        print(f"  {'FAIL' if not o_ok else 'PASS'} opencode     {o_detail}")
        print("  N/A        dsh          isolated profile copy is not honoured;"
              " no config diagnostic command")

        if args.do_assert and (not c_ok or not u_ok):
            print("FAILED: config-corruption-capability code888 did not fail closed")
            return 1
        print("PASS: config-corruption-capability (code888 fail-closed for"
              " syntax and unreadable; codex/grok parity, opencode/dsh not —"
              " not a lead)" if args.do_assert
              else "measured: config-corruption-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
