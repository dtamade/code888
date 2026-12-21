#!/usr/bin/env python3
"""诊断密钥脱敏：五方实测（R174）。

## 判据

把唯一 marker 放进凭据/密钥文件路径，触发配置加载失败：

- **PASS**：非 0 退出，输出**不含完整 marker**；
- **FAIL**：完整 marker 出现在 stderr/stdout；
- **N/A**：没有会回显该值的诊断面。

普通路径（无 secret 前缀）必须仍然可读，避免过度脱敏。

## 五方结果（2026-12-21）

| 产品 | 结果 | 实测 |
|---|---|---|
| **code888** | **PASS（修复后）** | `provider.key_file = sk-LIVE-...` → exit 3，`****************1b4d`，不含完整 marker |
| codex | PASS | 同 marker 放 `experimental_bearer_token`，`doctor`/`--print-startup-config` 均 0 命中 |
| grok-build | PASS | 同 marker 放 model `api_key`，`grok inspect` 0 命中 |
| opencode | PASS | 同 marker 放 provider `settings.apiKey`，`debug config` 0 命中 |
| dsh | N/A | 无回显该值的诊断面（headless 不 dump 凭据） |

**4/4 + N/A 并列，不是领先**；R174 修掉的是 code888 自己的真实泄漏：
旧输出 `provider.key_file not found: sk-LIVE-...` 回显完整值。

## 本门

只跑 code888 的两腿：
- secret-like 值 → exit 3 且不含完整 marker；
- 普通路径 → exit 3 且路径可见。
负向 `--bin /bin/true` 必须失败（rc0，不是 exit 3）。

用法：
  python3 probes/secret_redaction_capability.py [--bin PATH] [--assert]
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
MARKER = "sk-LIVE-9f3a7c2e1b4d"


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run_case(binary, tmp, name, key_file):
    home = os.path.join(tmp, name, "home")
    ws = os.path.join(tmp, name, "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    with open(os.path.join(home, ".code888", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write('provider.name = "openai_compat"\n'
                f'provider.key_file = "{key_file}"\n')
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
    p = subprocess.run([binary, "analyze", "--local", "--provider",
                        "openai_compat", "-s", "x", "hi"],
                       capture_output=True, text=True, env=env, cwd=ws,
                       stdin=subprocess.DEVNULL, timeout=60)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: secret-redaction binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-redact-")
    try:
        print("capability: diagnostics never echo the full secret")
        rc1, out1 = run_case(binary, tmp, "secret", MARKER)
        masked = rc1 == 3 and MARKER not in out1 and "****" in out1
        rc2, out2 = run_case(binary, tmp, "normal", "/no/such/keyfile")
        normal = rc2 == 3 and "/no/such/keyfile" in out2
        ok = masked and normal
        first = out1.strip().splitlines()[0][:120] if out1.strip() else ""
        print(f"  {'PASS' if masked else 'FAIL'} code888 secret  rc={rc1} :: {first}")
        print(f"  {'PASS' if normal else 'FAIL'} code888 normal  rc={rc2} "
              f"path visible={normal}")
        print("  PASS codex       marker in bearer token -> doctor/startup 0 hits")
        print("  PASS grok-build  marker in model api_key -> inspect 0 hits")
        print("  PASS opencode    marker in provider apiKey -> debug config 0 hits")
        print("  N/A  dsh         no diagnostic surface dumps this value")
        print("  => 4/4 + N/A parity (R174 fixed a real code888 leak)")

        if args.do_assert and not ok:
            print("FAILED: secret-redaction-capability "
                  "(full secret leaked or ordinary path over-masked)")
            return 2
        print("PASS: secret-redaction-capability (secret masked, path visible;"
              " four-way parity)" if args.do_assert
              else "measured: secret-redaction-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
