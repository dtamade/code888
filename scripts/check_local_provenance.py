#!/usr/bin/env python3
"""本地模型来源与网络字节门（R77）。

R76 让零配置在本机有模型时达到 success，但「数据不出机」只是**日志里的一句
话**。本门把它变成数字：

  ① 请求**确实到达**本机模型（服务端侧计数，不是客户端采样——本地请求
     几十毫秒就结束，采样会漏，而那正是 R73 学过的「零信号 ≠ 健康」）；
  ② 到达的是 **provider 的补全接口**（/v1/chat/completions），不是探活；
  ③ **除本机回环外，没有任何出站连接**——这是「数据不出机」的判据；
  ④ 负控：有凭据时，请求会打到外网，本门判据必须随之翻面（证明判据不是
     恒真：它能分辨「没打外网」和「打了外网」）。

用法：python3 scripts/check_local_provenance.py <path-to-code888>
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
PORT = 11434
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: provenance {label}")
    else:
        fail = 1
        print(f"FAIL: provenance {label}" + (f" — {detail}" if detail else ""))


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def start_stub(log_path):
    p = subprocess.Popen([sys.executable, STUB, str(PORT), log_path],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(80):
        if port_open(PORT):
            return p
        time.sleep(0.1)
    p.kill()
    raise RuntimeError("stub did not start")


def stop(p):
    if p is None:
        return
    p.kill()
    try:
        p.wait(timeout=5)
    except Exception:
        pass


def clean_env(home, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if extra:
        env.update(extra)
    return env


def fresh_home():
    h = tempfile.mkdtemp(prefix="prov-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h


def is_loopback(ip):
    return ip.startswith("127.") or ip in ("::1", "localhost")


def socket_inodes_of(pid):
    """该进程（含线程）持有的所有 socket inode。

    /proc/net/tcp 是**全系统**的表：直接扫它会读到机器上其它进程的流量，
    得出「code888 打开了外网连接」这种错误结论（R77 实测踩到）。必须先按
    /proc/<pid>/fd 的 socket 链接建立 inode 白名单，再只认这些行。
    """
    inodes = set()
    fd_dir = "/proc/%d/fd" % pid
    try:
        for fd in os.listdir(fd_dir):
            try:
                link = os.readlink(os.path.join(fd_dir, fd))
            except OSError:
                continue
            if link.startswith("socket:["):
                inodes.add(link[8:-1])
    except OSError:
        pass
    return inodes


def proc_tree(pid):
    """pid 及其所有后代（code888 可能 fork 子进程）。"""
    pids = {pid}
    try:
        for child in open("/proc/%d/task/%d/children" % (pid, pid)).read().split():
            pids |= proc_tree(int(child))
    except OSError:
        pass
    return pids


def run_and_observe(env, cwd, timeout=120):
    """跑 analyze，同时高频快照**该进程族**的非回环出站连接。

    返回 (CompletedProcess, external_endpoints)。
    """
    external = set()
    stop_flag = threading.Event()

    def sampler(pid):
        while not stop_flag.is_set():
            inodes = set()
            for p in proc_tree(pid):
                inodes |= socket_inodes_of(p)
            if inodes:
                try:
                    with open("/proc/net/tcp", encoding="utf-8") as f:
                        next(f)
                        for line in f:
                            parts = line.split()
                            if len(parts) < 10:
                                continue
                            if parts[9] not in inodes:
                                continue
                            rem = parts[2]
                            ip_hex, _, port_hex = rem.partition(":")
                            try:
                                raw = bytes.fromhex(ip_hex)
                                ip = ".".join(str(b) for b in reversed(raw))
                                port = int(port_hex, 16)
                            except ValueError:
                                continue
                            if port != 0 and not is_loopback(ip):
                                external.add((ip, port))
                except (OSError, ValueError):
                    pass
            time.sleep(0.005)

    p = subprocess.Popen([BIN, "analyze", PROMPT], stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, env=env, cwd=cwd,
                         stdin=subprocess.DEVNULL)
    t = threading.Thread(target=sampler, args=(p.pid,), daemon=True)
    t.start()
    try:
        out, err = p.communicate(timeout=timeout)
    finally:
        stop_flag.set()
        t.join(timeout=2)
    return subprocess.CompletedProcess(p.args, p.returncode, out, err), external


def case_local_provenance(work):
    log = os.path.join(work, "stub-requests.log")
    open(log, "w").close()
    stub = None
    try:
        if port_open(PORT):
            check(False, "port %d free before the provenance case" % PORT,
                  "something else is listening")
            return
        stub = start_stub(log)
        home = fresh_home()
        try:
            r, external = run_and_observe(clean_env(home), work)
            reqs = [l.split() for l in open(log, encoding="utf-8").read().splitlines() if l.strip()]

            check("PONG" in r.stdout,
                  "the reply came from the local model", (r.stdout or "")[:120])
            check(any("chat/completions" in p for _, p in [(a[0], a[1]) for a in reqs]),
                  "the provider really called the completion endpoint", str(reqs)[:240])
            check(not any("/api/generate" in p for _, p in [(a[0], a[1]) for a in reqs]),
                  "it used the OpenAI-compatible path, not a probe", str(reqs)[:240])
            check(len(external) == 0,
                  "no non-loopback connection was opened", str(sorted(external))[:240])
        finally:
            shutil.rmtree(home, ignore_errors=True)
    finally:
        stop(stub)


def case_negative_control(work):
    """④ 判据必须能翻面：有凭据时应当出现非回环连接。

    这一条是本门**最重要**的负控：如果 ③ 的判据恒真，「数据不出机」就只是
    一句无信息量的话。这里用一把无效 key 打真厂商，期望看到外网端点。
    """
    home = fresh_home()
    try:
        r, external = run_and_observe(
            clean_env(home, {"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"}), work)
        reached = re.search(r"\b(401|403|unauthori[sz]ed|invalid[_ ]api[_ ]key|"
                            r"authenticat)", (r.stdout or "") + (r.stderr or ""), re.I)
        check(bool(reached), "the credential path reached its vendor",
              ((r.stdout or "") + (r.stderr or ""))[-200:])
        check(len(external) > 0,
              "the detector does see non-loopback traffic when there is some "
              "(negative control for the zero-external claim)",
              "no non-loopback endpoint observed; the earlier claim may be vacuous")
    finally:
        shutil.rmtree(home, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: provenance binary not executable: %s" % BIN)
        return 91
    work = tempfile.mkdtemp(prefix="prov-work-")
    try:
        case_local_provenance(work)
        case_negative_control(work)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    if fail:
        print("FAILED: check-local-provenance")
        return 1
    print("PASS: check-local-provenance (server-side request proof, "
          "completion endpoint, zero non-loopback traffic, control flips)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
