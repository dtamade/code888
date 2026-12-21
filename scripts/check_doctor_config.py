#!/usr/bin/env python3
"""doctor 必须真的解析 user config（R155）。

缺陷：`doctor` 的 `user config` 只查 FileExists；坏 TOML 仍报 ok，而
`analyze` 同一份配置已 exit 3。诊断工具把坏配置报成健康，会误导用户。

判据（fresh HOME/CODE888_HOME）：
- 坏 TOML → `user config` ok=false，detail 点名 load/parse/TOML；
- 好 TOML → ok=true；
- 缺文件 → ok=false，detail 有 not found (optional)。

用法：python3 scripts/check_doctor_config.py <path-to-code888>
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                      os.path.join(ROOT, "build/bin/code888"))
fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: doctor-config {label}")
    else:
        fail = 1
        print(f"FAIL: doctor-config {label}" + (f" — {detail}" if detail else ""))


def doctor(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
    p = subprocess.run([BIN, "doctor", "--format", "json"],
                       capture_output=True, text=True, env=env,
                       cwd=home, timeout=60, stdin=subprocess.DEVNULL)
    try:
        doc = json.loads(p.stdout)
    except Exception:  # noqa: BLE001
        return None, (p.stdout or "") + (p.stderr or "")
    for item in doc.get("items", []):
        if item.get("name") == "user config":
            return item, ""
    return None, "user config item missing"


def run_case(label, content, want_ok, want_detail):
    home = tempfile.mkdtemp(prefix="doc-cfg-")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    path = os.path.join(home, ".code888", "config.toml")
    if content is not None:
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
    try:
        item, raw = doctor(home)
        if item is None:
            check(False, label, raw)
            return
        detail = (item.get("detail") or "").lower()
        check(item.get("ok") is want_ok
              and all(k.lower() in detail for k in want_detail),
              label, f"ok={item.get('ok')} detail={item.get('detail')!r}")
    finally:
        shutil.rmtree(home, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print(f"FAIL: doctor-config binary not executable: {BIN}")
        return 91
    run_case("corrupt user config is reported", "this is not toml [[[",
             False, ["config load failed"])
    run_case("valid user config is ok", 'permission.profile = "workspace"\n',
             True, [])
    run_case("missing user config stays optional", None, False, ["not found"])
    if fail:
        print("FAILED: check-doctor-config")
        return 1
    print("PASS: check-doctor-config (doctor parses user config, not just FileExists)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
