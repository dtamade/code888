# tests/tui/fixtures — TUI 夹具说明（本目录单源）

本目录存放 `tests/tui` 的静态夹具与生成型性能夹具。生成型产物不提交：`/build/` 已被 `.gitignore` 忽略，需要时按下方命令重建。夹具清单、生成命令、确定性口径与实测 sha256 只在本文件维护。

## 静态夹具（入仓）

| 路径 | 用途 |
| --- | --- |
| `editor-sample.pas` | 编辑器 PTY 场景的固定 Pascal 输入（`editor-open-first-paint` / `editor-plan-undo` / `editor-upgrade-save` 经 `build/bin/editor_probe` 打开） |
| `editor-long-line.pas` | E3-T6 软换行夹具：首行精确 200 列 ASCII + 12 行短源码（13 行 → gutter 3）；`editor-wrap` 经 `build/bin/editor_probe --wrap` 打开，100×30 页面正文 97 列、内容宽 96 → 200 = 96+96+8 三段 |
| `image/*` | 图片解码与拒绝路径夹具（`test_img`、`test_loop` 使用；字节同 `tests/tools/fixtures/image/`） |

## E-EDITOR3 页面整帧性能夹具（生成型，不提交）

单源生成器：`gen_page_frame_fixture.py`（Python 3 标准库，无网络、无第三方依赖）。两档夹具服务于 `E3-T3` / `E3-T4` 的整帧 p50/p99 判据：

| 产物 | 行数 | 精确字节 | KiB | 用途 |
| --- | ---: | ---: | ---: | --- |
| `build/fixtures/e3-10k-244k.txt` | 10000 | 249856 | 244 | 页面整帧基线档（10k 行 / 244 KiB，±2% 字节） |
| `build/fixtures/e3-963k.txt` | 10000 | 986112 | 963 | 顶档整帧判据（963 KiB < 1 MiB 高亮字节帽） |

生成命令（仓库根执行）：

```sh
python3 tests/tui/fixtures/gen_page_frame_fixture.py \
    --lines 10000 --bytes 249856 --out build/fixtures/e3-10k-244k.txt
python3 tests/tui/fixtures/gen_page_frame_fixture.py \
    --lines 10000 --bytes 986112 --out build/fixtures/e3-963k.txt
sha256sum build/fixtures/e3-*.txt
```

实测 sha256（2026-10-19，默认 seed `20261019`）：

| 产物 | sha256 |
| --- | --- |
| `build/fixtures/e3-10k-244k.txt` | `f869385b8fada18faa36f756299bf2f08719c7898db7beec8e72d17f49696b16` |
| `build/fixtures/e3-963k.txt` | `d77d4d2b6945caf9fc7a004637924a9973f38ba3457f6d303f9ca39feb7fea0e` |

校验既有文件（行数 / 字节容差 / 重生成 sha256 一致）：

```sh
python3 tests/tui/fixtures/gen_page_frame_fixture.py \
    --check build/fixtures/e3-10k-244k.txt --lines 10000 --bytes 249856
python3 tests/tui/fixtures/gen_page_frame_fixture.py \
    --check build/fixtures/e3-963k.txt --lines 10000 --bytes 986112
```

## R882 T1.1 编辑器固定夹具（生成型，不提交）

单源生成器：`gen_editor_fixtures.py`（Python 3 标准库，无网络、无第三方依赖）；入口
`scripts/gen-editor-fixtures.sh`；期望 `(bytes, sha256)` 清单提交在同目录
`editor-fixtures.sha256`。所有产物落 `build/fixtures/`（`/build/` gitignored）。

| 产物 | 精确字节 | 特征 | 用途 |
| --- | ---: | --- | --- |
| `build/fixtures/e3-1m.pas` | 1048576 | UTF-8/LF/多行（16384 行，每行 64 B 含 LF） | 1MiB 主性能夹具 |
| `build/fixtures/e3-1m-single.pas` | 1048576 | 单行、无 LF/CR | 长行 / 列投影 / 水平滚动 |
| `build/fixtures/e3-10k.pas` | 640000 | 恰 10000 行（每行 64 B） | 行索引 / 滚动 |
| `build/fixtures/e3-8m-readonly.pas` | 8388608 | UTF-8/LF/多行 | 8MiB 只读降级窗口 |
| `build/fixtures/e3-cjk.pas` | 4096 | CJK + emoji + 组合字符 + tab，合法 UTF-8 | 宽度 / 选区 / 查找 |
| `build/fixtures/e3-crlf-bom.pas` | 4096 | UTF-8 BOM + CRLF | 文件形状往返 |
| `build/fixtures/e3-nul.bin` | 256 | 含 NUL | 二进制拒绝 |
| `build/fixtures/e3-bad-utf8.bin` | 256 | 非法 UTF-8 字节 | 坏编码 fail-soft |

生成 / 校验：

```sh
make editor-fixtures          # 生成并校验（幂等；同输入 hash 不变）
make check-editor-fixtures    # 只校验既有产物（缺失/漂移即红）
```

负例（已实测）：给任一产物追加 1 字节或删掉产物 → `check` 退出 1 并点名文件。
坏样本的产品侧拒绝由 `test_editor` 的 `FileOpenCheck` 四态腿覆盖（nul/bad encoding）；
R882 T1.2 的 `editor_probe --open` 已实测退出码 3（`binary` / `badenc`）。

## 确定性口径

- 默认 `--seed 20261019`；生成器使用自实现的 SplitMix64，不依赖 Python `random` 的跨版本序列。
- 同参数必须逐字节一致：脚本内部双跑比对，外部复跑 `sha256sum` 相同；任一不一致即 `exit 1`。
- 精确约束：行数 `== --lines`、总字节 `== --bytes`；同时断言 ±2% 容差（`--tolerance`，默认 `0.02`）。
- 编码：UTF-8、无 BOM、行尾 LF、无 CR；文件以 LF 结尾。
- 行长：每行 ≤4096 B；两档均为 9990/10000 行 <200 B，10 行长行（含 4096 B 与 4095 B 极端行）用于列映射窗口判据。
- 963KB 档满足高亮 caps：10000 逻辑行 + 4 KiB 行帽 + 1 MiB 字节帽（986112 < 1048576）。
- 内容为 Pascal 风格合成源码，覆盖关键字 / 字符串 / 注释 / 数字 / 类型 / 操作符；含 CJK 与 emoji 注释行（Unicode 断言）。
