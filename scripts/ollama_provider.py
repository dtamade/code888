#!/usr/bin/env python3
"""ollama 供应者：优先用**真实的** ollama，没有才退回替身，并且**说出来**。

## 为什么

R76–R82 的本地模型验证全部靠 `e2e/ollama_stub.py` 和 `e2e/ollama_standin.py`。
替身能验证「发现 + 拉起 + 协议形状」，但它证明不了「和真的 ollama 一起能跑」。
每轮 findings 都得补一句「边界未消除」——这句话本身就是证据不完整的标志。

## 规则

  · PATH 上有 `ollama` → 用它（真）。
  · 否则若 `CODE888_OLLAMA_BIN` 指向可执行 → 用它（真，用户自备）。
  · 都没有 → 退回替身，**并在每一条输出里标注** `[standin]`，且最终 PASS 行
    写明「本次用的是替身，兼容性未验证」。

第三条是核心：**允许降级，但不允许沉默降级**。一个不标注的替身证据，
和没有证据在可信度上是一样的。

## 环境变量

  CODE888_OLLAMA_BIN   真 ollama 可执行路径（自动化/CI 用）
  CODE888_OLLAMA_REQUIRE_REAL=1  找不到真 ollama 就让门**失败**而不是降级
                      （用于「本轮必须用真 ollama 验证」的场合）
"""
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STANDIN = os.path.join(ROOT, "e2e", "ollama_standin.py")


def find_real_ollama():
    """返回 (path, source) 或 (None, '')。source 用于输出说明。"""
    env_bin = os.environ.get("CODE888_OLLAMA_BIN", "").strip()
    if env_bin and os.path.isfile(env_bin) and os.access(env_bin, os.X_OK):
        return env_bin, "CODE888_OLLAMA_BIN"
    found = shutil.which("ollama")
    if found:
        return found, "PATH"
    return None, ""


def require_real():
    return os.environ.get("CODE888_OLLAMA_REQUIRE_REAL", "") == "1"


class Provider:
    """一个 ollama 可执行来源。kind 是 'real' 或 'standin'。"""

    def __init__(self):
        path, source = find_real_ollama()
        self.kind = "real" if path else "standin"
        self.path = path if path else None
        self.source = source
        self.workdir = None

    @property
    def is_real(self):
        return self.kind == "real"

    def label(self):
        if self.is_real:
            return "real ollama (%s:%s)" % (self.source, self.path)
        return "STAND-IN (e2e/ollama_standin.py -- not a real ollama)"

    def banner(self):
        """门开头打一行，说明本次用的是哪一种。"""
        if self.is_real:
            return "ollama under test: %s" % self.label()
        return ("ollama under test: %s\n"
                "  NOTE: the real ollama binary was not found, so this run "
                "verifies the discovery/start logic only -- compatibility with "
                "a real ollama release is NOT established by this run."
                % self.label())

    def path_env_dir(self):
        """返回一个含 `ollama` 可执行文件的目录（用于注入 PATH 前端）。

        真 ollama 直接用它所在的目录；替身则建一个放包装脚本的目录。
        """
        if self.is_real:
            return os.path.dirname(os.path.abspath(self.path))
        import tempfile
        d = tempfile.mkdtemp(prefix="ollama-standin-")
        self.workdir = d
        exe = os.path.join(d, "ollama")
        with open(exe, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexec %s %s \"$@\"\n" % (sys.executable, STANDIN))
        os.chmod(exe, 0o755)
        return d

    def cleanup(self):
        if self.workdir:
            import shutil as _sh
            _sh.rmtree(self.workdir, ignore_errors=True)
            self.workdir = None


def make_provider(strict_flag=True):
    """给门用：按环境构造一个 provider；REQUIRE_REAL 且找不到真 ollama 时返回 None。"""
    p = Provider()
    if (not p.is_real) and require_real() and strict_flag:
        return None
    return p
