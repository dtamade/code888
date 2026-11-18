#!/usr/bin/env python3
"""R-B83 gate — PWA 路由必须挂在**生产 daemon 的 HTTP 面**上。

背景（真机取证 2026-11-19）：`code888.server.web` 的 `/ui/*` 只有单测在调用，
`NewServerHttpRouter` 从未挂载它 —— 起 `server daemon --addr/--port` 后
`/ui/chat` 是 **404**，手机/浏览器拿不到任何页面（PWA 壳存在但不可达）。

本脚本用**真服务 + 真 HTTP** 断言（不是 in-process 近似）：
  * `/readyz`                     200（对照，证明同一个端口）
  * `/ui` `/ui/` `/ui/index.html` 200 + text/html + 含 <!doctype
  * `/ui/chat` `/ui/approve`      200 + text/html
  * `/ui/manifest.webmanifest`    200 + application/manifest+json + start_url=/ui/
  * `/ui/sw.js`                   200 + javascript

用法: scripts/check_web_ui.py [--bin build/bin/code888]
返回 0 = 全绿；非 0 = 任一断言失败。
"""
import argparse
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

BIN = "build/bin/code888"
PASSWORD = "web-ui-gate-pass"
READY_TIMEOUT = 8.0

HTML_ROUTES = ["/ui", "/ui/", "/ui/index.html", "/ui/chat", "/ui/approve"]


def free_port() -> int:
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]
    finally:
        s.close()


def wait_ready(base: str, deadline: float) -> bool:
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(base + "/readyz", timeout=1.0) as r:
                if r.status == 200:
                    return True
        except (urllib.error.URLError, ConnectionError, OSError):
            time.sleep(0.15)
    return False


def fetch(base: str, path: str):
    req = urllib.request.Request(base + path)
    with urllib.request.urlopen(req, timeout=3.0) as r:
        return r.status, r.headers.get("content-type", ""), r.read(65536).decode("utf-8", "replace")


def main(argv=None) -> int:
    global BIN
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=BIN)
    args = ap.parse_args(argv)
    BIN = args.bin
    if not os.path.exists(BIN):
        print(f"FAIL: {BIN} not found (run make code888)")
        return 2

    home = tempfile.mkdtemp(prefix="code888-webui-")
    os.chmod(home, 0o700)
    port = free_port()
    base = f"http://127.0.0.1:{port}"
    env = dict(os.environ)
    env["CODE888_HOME"] = home
    env["CODE888_SERVER_PASSWORD"] = PASSWORD
    log = open(home + "/daemon.log", "wb")
    p = subprocess.Popen(
        [BIN, "server", "daemon", "--addr", "127.0.0.1", "--port", str(port),
         "--provider", "fake"],
        env=env, stdout=log, stderr=subprocess.STDOUT,
    )
    ok = True
    failures = []
    try:
        if not wait_ready(base, time.time() + READY_TIMEOUT):
            print("FAIL: daemon /readyz never became 200")
            ok = False
        else:
            st, _, _ = fetch(base, "/readyz")
            good = st == 200
            print(f"{'PASS' if good else 'FAIL'}: /readyz 200 (same port as /ui/*)")
            ok = ok and good
            if not good:
                failures.append("/readyz")

            for path in HTML_ROUTES:
                try:
                    st, ctype, body = fetch(base, path)
                except urllib.error.HTTPError as e:
                    st, ctype, body = e.code, "", ""
                good = (st == 200 and "text/html" in ctype
                        and "<!doctype" in body.lower())
                print(f"{'PASS' if good else 'FAIL'}: {path} 200 html"
                      f" (status={st} ctype={ctype!r})")
                ok = ok and good
                if not good:
                    failures.append(path)

            try:
                st, ctype, body = fetch(base, "/ui/manifest.webmanifest")
            except urllib.error.HTTPError as e:
                st, ctype, body = e.code, "", "{}"
            try:
                manifest = json.loads(body)
            except Exception:
                manifest = {}
            good = (st == 200 and "manifest" in ctype
                    and manifest.get("start_url") == "/ui/")
            print(f"{'PASS' if good else 'FAIL'}: /ui/manifest.webmanifest"
                  f" start_url=/ui/ (status={st})")
            ok = ok and good
            if not good:
                failures.append("manifest")

            try:
                st, ctype, _ = fetch(base, "/ui/sw.js")
            except urllib.error.HTTPError as e:
                st, ctype = e.code, ""
            good = st == 200 and "javascript" in ctype
            print(f"{'PASS' if good else 'FAIL'}: /ui/sw.js 200 javascript (status={st})")
            ok = ok and good
            if not good:
                failures.append("sw.js")
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
        log.close()

    if ok:
        print("PASS: web ui gate green (PWA mounted on the daemon HTTP surface)")
        import shutil
        shutil.rmtree(home, ignore_errors=True)
        return 0
    print("FAIL: web ui gate — unmet: " + ", ".join(failures))
    print(f"kept HOME={home} (daemon log: {home}/daemon.log)")
    return 1


if __name__ == "__main__":
    sys.exit(main())
