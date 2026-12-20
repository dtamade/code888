#!/usr/bin/env python3
"""磁盘写不下时必须报错，不能静默消失（R133）。

## 缺陷

用 `ulimit -f 1`（每个文件最多 512 字节）模拟磁盘写满时：

- 修前：`analyze` 退出码 **153**（128+25 = SIGXFSZ），**没有任何输出**。
  用户只看到程序凭空消失，不知道是磁盘满了；还把 meta.json 写成半截。
- 真实场景：磁盘写满、配额用尽、tmpfs 满——都会这样。

SIGXFSZ 是**信号**，不是 IO 错误：进程在 `write()` 返回 EFBIG **之前**
就被杀了，所以任何 IO 错误处理都来不及跑。

## 门怎么判

1. 在文件大小受限的环境下跑一次 `analyze`；
2. 必须 **exit != 153**（不是被信号杀）；
3. 必须有**非空错误输出**，且点名原因（too large / 配额 / 空间）。

只有三条都满足，用户才可能自己修好问题。

用法：python3 scripts/check_disk_full.py <path-to-code888>
"""
import os
import resource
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
        print("ok: disk-full %s" % label)
    else:
        fail = 1
        print("FAIL: disk-full %s%s" % (label, (" — " + detail) if detail else ""))


def limit_files():
    """子进程里把单文件上限压到 1 block(512B)，模拟磁盘写满。"""
    resource.setrlimit(resource.RLIMIT_FSIZE, (512, 512))


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: disk-full binary not executable: %s" % BIN)
        return 91
    home = tempfile.mkdtemp(prefix="df-")
    work = tempfile.mkdtemp(prefix="dfw-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    try:
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env.update({"HOME": home,
                    "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file"})
        p = subprocess.run([BIN, "analyze", "-s", "full", "hello"],
                           capture_output=True, text=True, env=env, cwd=work,
                           timeout=120, stdin=subprocess.DEVNULL,
                           preexec_fn=limit_files)
        out = ((p.stdout or "") + (p.stderr or "")).strip()

        # 负的退出码 = 被信号杀死（subprocess 的约定）。
        # 修前是 SIGXFSZ(25) → 老版本可能给 153（shell 视角）。
        # 两种都算「被信号杀死」，必须都排除。
        killed_by_signal = (p.returncode < 0) or (p.returncode == 153)
        check(not killed_by_signal,
              "exits with a status, not killed by a signal",
              "rc=%d (negative = killed by signal; 153 = SIGXFSZ)" % p.returncode)
        check(bool(out),
              "prints something instead of disappearing silently",
              "(no output at all)")
        low = out.lower()
        check(any(k in low for k in ("too large", "no space", "quota",
                                     "file size", "space")),
              "the message names the cause (size / space / quota)",
              out[:300])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)

    if fail:
        print("FAILED: check-disk-full")
        return 1
    print("PASS: check-disk-full (a full disk is an error message, not a disappearance)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
