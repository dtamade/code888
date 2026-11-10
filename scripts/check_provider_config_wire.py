#!/usr/bin/env python3
# R-B3 刀 4 — config → 装配自动注入端到端门（0.2「下次自动用」验收）
#
# 为什么：R-B1 证明「真 provider wire」可跑，R-B2 证明「真 LLM 真任务」可跑，
# 但两者都要手动 export 一堆 CODE888_OPENAI_* env。R-B3 三刀补上产品化持久化：
#   provider.assemble.SetOpenAIProviderConfig（注入）+
#   config 层 provider.base_url/key_file/model/stream 键（配置/凭据分离）+
#   cli 启动期 ApplyProviderConfig（读 key_file 0600 → 注入）。
# 本门验证「全新 HOME、零 env、只放 config.toml + key_file(0600) 即可自动装配」，
# 这正是用户「存好来 下次自己拿出来用 不要再问我要」的可执行定义。
#
# 零公网、零真 key：本地 mock LLM server（Python stdlib http.server，127.0.0.1
# 随机端口）吐真 OpenAI 兼容 JSON；dummy key 仅供 Bearer 头形状校验。
#
# 三条腿：
#   1) POS：零 env + config.toml + key_file(0600) → analyze 回真 mock 文本、
#      真 HTTP POST /v1/chat/completions 到达、Authorization: Bearer <dummy> 正确
#   2) NEG1：key_file 权限 0644 → 退出码 3 + 具名 'must be 0600' + 零 HTTP
#   3) NEG2：删 config.toml（零配置）→ 显式真 provider fail-closed 具名错
#      （requires CODE888_OPENAI_API_KEY）+ 零 HTTP；不带 --provider 才 fake 兜底。
#
# 诚实边界：mock 非真实模型；本门证「config 自动装配通路」，不证真模型智能。
#
# 用法: python3 scripts/check_provider_config_wire.py [--bin build/bin/code888]
# 退出: 0 三腿全绿 / 1 断言失败 / 2 基建错误
import argparse
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

BIN_DEFAULT = "build/bin/code888"
DUMMY_KEY = "sk-rb3-dummy"
REPLY = "RB3_CONFIG_AUTO_OK"


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def _server(log):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            self.rfile.read(n)
            log.append({"path": self.path,
                        "auth": self.headers.get("Authorization", "")})
            body = ('{"choices":[{"message":{"role":"assistant","content":"' +
                    REPLY + '"},"finish_reason":"stop"}],'
                    '"usage":{"prompt_tokens":1,"completion_tokens":1,'
                    '"total_tokens":2}}').encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
    return H


def _clean_env():
    env = dict(os.environ)
    for k in list(env):
        if k.startswith("CODE888_") and (
                "OPENAI" in k or "CLAUDE" in k or "GEMINI" in k or
                "GROK" in k or k == "CODE888_PROVIDER"):
            env.pop(k, None)
    return env


def _run(bin_path, home, cfgdir, env):
    return subprocess.run(
        [bin_path, "analyze", "--local", "--provider", "openai_compat",
         "reply with exactly: PONG"],
        capture_output=True, timeout=60, env=env)


def _leg(bin_path, tag, mode):
    """mode: 'pos' | 'perm' | 'no_config' → (ok, detail)。"""
    home = tempfile.mkdtemp(prefix="rb3cfg-")
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, exist_ok=True)
    os.chmod(home, 0o700)
    os.chmod(cfgdir, 0o700)
    keyfile = os.path.join(cfgdir, "provider.key")
    with open(keyfile, "w", encoding="utf-8") as f:
        f.write(DUMMY_KEY)
    os.chmod(keyfile, 0o600)
    port = _free_port()
    log = []
    srv = HTTPServer(("127.0.0.1", port), _server(log))
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    env = _clean_env()
    env["HOME"] = home
    env["CODE888_HOME"] = cfgdir
    cfgpath = os.path.join(cfgdir, "config.toml")
    if mode != "no_config":
        with open(cfgpath, "w", encoding="utf-8") as f:
            f.write('provider.base_url = "http://127.0.0.1:%d/v1"\n' % port)
            f.write('provider.key_file = "%s"\n' % keyfile)
            f.write('provider.model = "rb3-model"\n')
            f.write('provider.stream = "0"\n')
    if mode == "perm":
        os.chmod(keyfile, 0o644)
    try:
        p = _run(bin_path, home, cfgdir, env)
        out = p.stdout.decode(errors="replace")
        err = p.stderr.decode(errors="replace")
        if mode == "pos":
            assert p.returncode == 0, \
                f"pos rc={p.returncode} stderr={err[:200]}"
            assert REPLY in out, f"pos reply missing: {out[:200]}"
            assert log, "NO real HTTP request (config did not auto-assemble)"
            first = log[0]
            assert first["path"].endswith("/chat/completions"), \
                f"wrong wire path: {first['path']}"
            assert first["auth"] == "Bearer " + DUMMY_KEY, \
                f"Authorization wrong: {first['auth']!r}"
            return True, (f"zero-env config auto-assembled, {len(log)} real "
                          f"HTTP request(s), Bearer+wire OK, reply '{REPLY}'")
        if mode == "perm":
            assert p.returncode == 3, \
                f"bad perm should exit 3, got {p.returncode}: {err[:200]}"
            assert "must be 0600" in err, f"perm error missing: {err[:200]}"
            assert not log, f"bad perm must send ZERO HTTP, got {len(log)}"
            return True, "0644 key_file -> exit 3 + named error + zero HTTP"
        # no_config：显式 --provider openai_compat 但零 config/零 env →
        # ResolveNamedProvider fail-closed 具名错（缺 key），零 HTTP。
        # 这才是诚实的旧行为：不带 --provider 才 fake 兜底；显式点名真
        # provider 却没凭据就该拒，不是静默回落 fake。
        assert p.returncode == 1, \
            f"no-config explicit real provider should fail-closed rc=1, " \
            f"got {p.returncode}: {err[:200]}"
        assert "requires CODE888_OPENAI_API_KEY" in err, \
            f"missing-key error missing: {err[:200]}"
        assert not log, \
            f"no-config must send ZERO HTTP, got {len(log)}"
        return True, ("no config -> fail-closed 'requires CODE888_OPENAI_API_KEY' "
                      "+ zero HTTP (explicit real provider not silently faked)")
    except AssertionError as ex:
        return False, str(ex)
    finally:
        srv.shutdown()
        shutil.rmtree(home, ignore_errors=True)


def run(bin_path: str) -> int:
    ok = True
    legs = [
        ("POS", "pos", "zero env + config.toml + 0600 key_file -> auto real wire"),
        ("NEG1", "perm", "0644 key_file -> fail-closed, zero HTTP"),
        ("NEG2", "no_config", "no config -> fail-closed missing key, zero HTTP"),
    ]
    for tag, mode, desc in legs:
        good, detail = _leg(bin_path, tag, mode)
        print(("PASS" if good else "FAIL") + f" [{tag}]: {desc} — {detail}")
        ok = ok and good
    if ok:
        print("PASS: provider config auto-assembly is a proven product "
              "capability (zero env, 0600 fail-closed, old behavior intact)")
    else:
        print("FAIL: provider-config-wire gate")
    return 0 if ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=BIN_DEFAULT)
    a = ap.parse_args()
    sys.exit(run(a.bin))
