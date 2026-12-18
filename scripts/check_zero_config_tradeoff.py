#!/usr/bin/env python3
"""零配置档的取舍量化（R99）。

## 这一档在测什么

零配置、无本机模型、无凭据时：

  · opencode 有**内置免费档**（`big-pickle`），能真出结果——但要走外网；
  · code888 不买免费档，给 `blocked` + 三条可执行路径。

R74–R98 我反复写「这是产品定位差异」，但从没量化过**它值多少秒**。
本门把它变成一个数字。

## 怎么拆

对 opencode 的零配置运行采样它进程树的连接时间线：

  ① 首个**本地**连接      —— 它启动自己的本地服务（sidecar / server）
  ② 首个**外网**连接      —— 开始真正请求模型
  ③ 总耗时               —— 端到端

对 code888 同样采样：它零配置时不建任何外网连接（`blocked` 是纯本地的）。

## 断言（全部是**观察**，不是偏好）

  ① opencode 零配置确实建立外网连接（免费档在远端）
  ② opencode 的首个外网连接晚于其首个本地连接（先起服务再联网）
  ③ code888 零配置**不建任何外网连接**（"数据不出机"在空机器上也成立）
  ④ 两者的总耗时都如实记录，**不做 "谁更好" 的结论**——那是产品取舍

用法：python3 scripts/check_zero_config_tradeoff.py <path-to-code888>
"""
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: zero-config {label}")
    else:
        fail = 1
        print(f"FAIL: zero-config {label}" + (f" — {detail}" if detail else ""))


def is_local(ip):
    return ip.startswith("127.") or ip in ("::1", "localhost")


def sample(argv, env_extra, timeout=180):
    """跑一次，采样连接时间线。返回 (总耗时, [(秒, 目标)])。"""
    try:
        import psutil
    except ImportError:
        return None, None
    home = tempfile.mkdtemp(prefix="zc-")
    work = tempfile.mkdtemp(prefix="zcw-")
    try:
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file"})
        env.update(env_extra)
        t0 = time.monotonic()
        p = subprocess.Popen(argv, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, env=env, cwd=work)
        seen = []
        while p.poll() is None:
            el = time.monotonic() - t0
            try:
                root = psutil.Process(p.pid)
                for proc in [root] + root.children(recursive=True):
                    try:
                        for c in proc.net_connections(kind="inet"):
                            if c.raddr:
                                target = "%s:%d" % (c.raddr.ip, c.raddr.port)
                                if target not in [t for _, t in seen]:
                                    seen.append((round(el, 2), target))
                    except psutil.Error:
                        pass
            except psutil.Error:
                pass
            if time.monotonic() - t0 > timeout:
                p.kill()
                break
            time.sleep(0.005)
        total = time.monotonic() - t0
        return round(total, 2), seen
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: zero-config binary not executable: %s" % BIN)
        return 91
    if shutil.which("opencode") is None:
        print("SKIP: zero-config — opencode is not installed")
        return 0

    print("measuring zero-config paths (no credentials, no local model)\n")

    oc_total, oc_conns = sample(["opencode", "run", PROMPT], {}, timeout=120)
    if oc_conns is None:
        print("FAIL: zero-config psutil unavailable")
        return 92
    oc_local = [t for t in oc_conns if is_local(t[1].rsplit(":", 1)[0])]
    oc_ext = [t for t in oc_conns if not is_local(t[1].rsplit(":", 1)[0])]

    print("  opencode: total %.2fs, %d connections (%d local, %d external)"
          % (oc_total, len(oc_conns), len(oc_local), len(oc_ext)))
    for t, target in oc_conns[:6]:
        tag = "local" if is_local(target.rsplit(":", 1)[0]) else "EXTERNAL"
        print("    %6.2fs  %-8s %s" % (t, tag, target))

    check(bool(oc_ext),
          "opencode's free tier reaches the network (it is remote)",
          str(oc_conns)[:200])
    if oc_local and oc_ext:
        check(oc_local[0][0] <= oc_ext[0][0],
              f"opencode starts its local services first "
              f"({oc_local[0][0]:.2f}s local vs {oc_ext[0][0]:.2f}s external)",
              "external came first")

    # 关键区分：零配置时 code888 几乎不做事（约 10ms），但**写会话文件**会碰
    # 磁盘日志。宿主机磁盘争用（loadavg 20+）时实测可达 18–28s——那是机器的
    # 状态，不是它的开销。所以这里同时在 tmpfs 上测一次，把两者分开报告。
    c_total, c_conns = sample([BIN, "analyze", PROMPT], {}, timeout=60)
    shm = tempfile.mkdtemp(prefix="zcshm-", dir="/dev/shm") \
        if os.path.isdir("/dev/shm") else None
    c_shm = None
    if shm:
        try:
            t0 = time.monotonic()
            subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                           env=dict(os.environ, HOME=shm,
                                    CODE888_HOME=os.path.join(shm, ".code888"),
                                    CODE888_SECRETS_BACKEND="file"),
                           timeout=60, stdin=subprocess.DEVNULL)
            c_shm = round(time.monotonic() - t0, 3)
        finally:
            shutil.rmtree(shm, ignore_errors=True)
    c_ext = [t for t in c_conns if not is_local(t[1].rsplit(":", 1)[0])]
    print("\n  code888: total %.2fs on disk, %d connections (%d external)"
          % (c_total, len(c_conns), len(c_ext)))
    if c_shm is not None:
        print("  code888: total %.3fs on tmpfs (no disk-journal wait)" % c_shm)

    check(not c_ext,
          "code888 makes no external connection when nothing is configured",
          str(c_conns)[:200])

    print("\n  the trade-off, as numbers rather than adjectives:")
    print("    opencode: %.1fs end-to-end, necessarily over the network, "
          "with a third-party model" % oc_total)
    print("    code888:  %.3fs of its own work (tmpfs), fully local, and it stops "
          "to explain the three ways forward" % (c_shm if c_shm else c_total))
    print("    what we do not give: a free remote model. what we do give:")
    print("    no traffic at all on an empty machine, and a decision the user makes.")

    if fail:
        print("FAILED: check-zero-config-tradeoff")
        return 1
    print("PASS: check-zero-config-tradeoff (the cost of not shipping a free "
          "tier is quantified, not asserted)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
