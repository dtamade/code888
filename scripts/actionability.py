#!/usr/bin/env python3
"""失败可操作性评分（R79）。

## 为什么要有这个

R78 让零配置失败给出三条可执行路径。但当时代价只有一句话：「我们比三家
更会说人话」。那是判断，不是数字。本模块把它变成可比较的评分。

## 三个维度（各自独立、可观察，不是主观印象）

  names_missing   失败文本**点名**缺什么（"Not signed in" / "profile does not
                  exist" / "no model is configured"）。含糊的 "Error" 不算。
  gives_command   失败文本给出**可直接执行**的命令（能从中抽出形如
                  `cmd ...` 的可运行片段），且不是只给一个 flag。
  explains_why    失败文本说明**为什么**需要它（"it does not contact any model"
                  / "To authenticate without a browser"）。只有"你缺 X"没有
                  "因为 Y 所以需要 X" 不算。

满分 3。评分只读取产品自己打印的文本——不读源码、不读文档、不看品牌。

## 局限（必须写明）

评分基于**关键字与命令形状的启发式**，不是人类判断。它能区分「一句 Error」
和「三条带命令的解释」，但不能判断解释是否**准确**。所以它只回答
「这条失败信息里有没有用户能照着做的东西」，不回答「这个产品懂不懂行」。
"""
import re

# 能直接执行的命令形状。三种都算：
#   1) 以已知可执行开头（code888 / grosk / dsh / ...）
#   2) 行内被反引号或引号包住、且含至少两个词（`grok login`）
#   3) 「run X」「create it with X」「use X」引出的命令行（dsh 的写法）
_CMD_START = re.compile(
    r"(?:^|\n|`|'|\")"
    r"\s{0,8}(?:"
    r"code888|grok|dsh|codex|opencode|ollama|curl|brew|npx|export|set"
    r")\b",
    re.M)

# dsh 这类把命令写在句子里的：「create it with 'X'」「run X」「use X」
# 允许冒号/空格分隔（"Try: code888 init" 与 "run grok login" 都算）。
_CMD_CUE = re.compile(
    r"(?:run|create it with|use|try|execute)\s*:?\s*[`'\"]?"
    r"([a-z][\w.-]+\s+\S+)",
    re.I)

# 只给一个 flag 不算「给出命令」——用户要把它接到什么命令上仍是未知。
_FLAG_ONLY = re.compile(r"^\s{0,8}--?[a-z][\w-]*\s*$", re.M)

# 「点名缺什么」：具体名词 + 缺失/不存在语义
_NAMES = re.compile(
    r"(not signed in|not logged in|does not exist|not configured|"
    r"no model is configured|not inside a trusted directory|"
    r"missing|required|not set|credential|profile \".*\" does not exist|"
    r"api[ _]key|auth(?:entication)? (?:is )?required)",
    re.I)

# 「说明为什么」：因果/目的连词 + 具体动作
_WHY = re.compile(
    r"(so that|because|so you can|in order to|to authenticate|"
    r"to use a real model|to configure|otherwise|which means|"
    r"does not contact any model|without a browser)",
    re.I)


def score_failure_output(text):
    """对一段失败输出打分。返回 (得分, 明细 dict)。

    只在**失败**时调用：成功的输出没有"失败可操作性"可言。
    """
    if not text or not text.strip():
        return 0, {"names_missing": False, "gives_command": False,
                   "explains_why": False}

    names = bool(_NAMES.search(text))

    # 命令：先排除纯 flag 行，再看有没有已知可执行开头或「run X」引出的命令。
    lines = [l for l in text.splitlines() if not _FLAG_ONLY.match(l)]
    body = "\n".join(lines)
    gives = bool(_CMD_START.search(body)) or bool(_CMD_CUE.search(body))

    why = bool(_WHY.search(text))

    detail = {"names_missing": names, "gives_command": gives,
              "explains_why": why}
    return sum(1 for v in detail.values() if v), detail
