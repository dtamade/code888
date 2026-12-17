#!/usr/bin/env python3
"""首启向导（`code888 init`）端到端门。

这是**每个新用户的第一步**，此前没有独立门（`check_cli_contract` 只验退出码）。
本门验「装完之后用户知道下一步该做什么」：

  ① 非交互 init 在全新 home 下成功，写出 config.toml；
  ② 默认落 fake provider 时，输出必须**明确说明这是冒烟档**，并给出配置真实
     provider 的具体指引（否则用户会得到 `fake-reply` 却以为功能正常）——
     这是 R61 发现「doctor 全绿但请求 400」的同一个根因的入口侧；
  ③ `--skip-smoke` 不产生会话副作用；
  ④ `--format json` 与 plain 的 provider/model 字段一致（不漂移）；
  ⑤ 已有配置 + 无 `--force` 时拒绝覆盖，且**原文件逐字节不变**；
  ⑥ `--force` 覆盖时保留备份。

用法：python3 scripts/check_init.py [path-to-code888]
退出：0 全绿 / 非 0 首个失败用例号。
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: init {label}")
    else:
        fail = 1
        print(f"FAIL: init {label}" + (f" — {detail}" if detail else ""))


def run(home, *args, expect=0):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
    p = subprocess.run([BIN, "init", *args], capture_output=True, text=True,
                       env=env, timeout=120)
    if p.returncode != expect:
        print(f"  (rc={p.returncode} want={expect})\n  out: {p.stdout[:400]}\n  err: {p.stderr[:400]}")
    return p


def fresh():
    h = tempfile.mkdtemp(prefix="code888-init-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h


def case_basic():
    h = fresh()
    try:
        p = run(h, "--non-interactive")
        cfg = os.path.join(h, ".code888", "config.toml")
        check(p.returncode == 0, "non-interactive writes config")
        check(os.path.exists(cfg), "config.toml exists", cfg)
        if os.path.exists(cfg):
            body = open(cfg, encoding="utf-8").read()
            check("provider.model" in body, "config declares a model", body[:120])
            check("permission.profile" in body, "config declares a profile", body[:120])
        check("config:" in p.stdout, "output names the config path")
        check("next:" in p.stdout, "output tells the user what to do next")
    finally:
        shutil.rmtree(h, ignore_errors=True)


def case_fake_guidance():
    """默认 fake 档必须自曝，并给出配置真实 provider 的指引。"""
    h = fresh()
    try:
        p = run(h, "--non-interactive")
        out = p.stdout + p.stderr
        check("fake" in out, "output names the fake provider", out[:300])
        # 关键：不能只写 provider: fake 就完事——用户会拿 fake-reply 当成功。
        check("CODE888_" in out or "login" in out,
              "fake profile tells the user how to configure a real provider",
              out[-400:])
        check("smoke" in out.lower() or "冒烟" in out,
              "fake profile is labelled as a smoke-only default", out[-400:])
    finally:
        shutil.rmtree(h, ignore_errors=True)


def case_skip_smoke_no_sessions():
    h = fresh()
    try:
        run(h, "--non-interactive", "--skip-smoke")
        sessions = os.path.join(h, ".code888", "sessions")
        left = []
        for dirpath, _, files in os.walk(sessions):
            left.extend(files)
        check(not left, "--skip-smoke creates no session side effects", str(left[:3]))
    finally:
        shutil.rmtree(h, ignore_errors=True)


def case_json_matches_plain():
    h = fresh()
    try:
        plain = run(h, "--non-interactive", "--force")
        js = run(h, "--non-interactive", "--force", "--format", "json")
        try:
            doc = json.loads(js.stdout.strip().splitlines()[-1])
        except Exception as e:
            check(False, "json output parses", f"{e}: {js.stdout[:200]}")
            return
        check(doc.get("status") == "ok", "json reports ok", repr(doc)[:160])
        for key in ("provider", "model", "profile"):
            check(bool(doc.get(key)), f"json carries {key}", repr(doc)[:160])
            check(doc.get(key) in plain.stdout,
                  f"json {key} matches plain output", f"{doc.get(key)} not in {plain.stdout[:200]}")
    finally:
        shutil.rmtree(h, ignore_errors=True)


def case_refuse_overwrite():
    h = fresh()
    try:
        cfg = os.path.join(h, ".code888", "config.toml")
        run(h, "--non-interactive")
        before = open(cfg, "rb").read()
        p = run(h, "--non-interactive", expect=None)
        # 契约：已存在且无 --force 时不得覆盖原文件（退出码可为 0 或非 0，
        # 但内容必须逐字节不变——这是用户数据）。
        after = open(cfg, "rb").read()
        check(before == after, "existing config is not overwritten without --force",
              f"rc={p.returncode}")
    finally:
        shutil.rmtree(h, ignore_errors=True)


def case_force_backs_up():
    h = fresh()
    try:
        cfg = os.path.join(h, ".code888", "config.toml")
        run(h, "--non-interactive")
        open(cfg, "a", encoding="utf-8").write("\n# sentinel\n")
        p = run(h, "--non-interactive", "--force")
        body = open(cfg, encoding="utf-8").read()
        check("sentinel" not in body, "--force replaces the config", body[-80:])
        backups = [f for f in os.listdir(os.path.join(h, ".code888"))
                   if "config" in f and f != "config.toml"]
        check(bool(backups), "--force keeps a backup", str(os.listdir(os.path.join(h, ".code888"))))
    finally:
        shutil.rmtree(h, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print(f"FAIL: init binary not executable: {BIN}")
        return 91
    case_basic()
    case_fake_guidance()
    case_skip_smoke_no_sessions()
    case_json_matches_plain()
    case_refuse_overwrite()
    case_force_backs_up()
    if fail:
        print("FAILED: check-init")
        return 1
    print("PASS: check-init (write, fake guidance, --skip-smoke, json parity, overwrite guard, backup)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
