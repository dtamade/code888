# code888 ↔ nextpas.core 桥接与反哺规则

> **★ 实现依赖的唯一权威。**  
> 公理：code888 在 **nextpas.core** 上生长；底层能力不旁路。  
> 各模块只引用本文，不重复展开。  
> 对齐：design-conventions **§0**、module-registry、overview。
---

## 1. 为什么需要本文

code888 是 **agent 语义域**；`nextpas.core` 是 **无 agent 概念的通用能力库**。

文档与实现里会大量出现 `nextpas.core.git` / `.http` / `.tui` 等逻辑名。若不写清：

- 源码与文档在**哪棵仓库、哪个目录**
- **什么必须留下 code888、什么必须下沉 core**
- **反哺的具体步骤**

则「必须反哺」会变成无法执行的口号，并导致第二套 HTTP / TOML / git 绑定在 code888 内增生。

---

## 2. 仓库与物理路径

### 2.1 Sibling 约定（本机开发）

默认把两个仓库放在**同一父目录**下（名称可随本机调整，**逻辑关系固定**）：

```text
<workspace>/
├── code888/                 ← 本仓库（agent 域）
│   ├── docs/                ← 本文所在 docs/
│   └── src/                 ← code888.<area>*.pas（Phase 1+）
└── nextPas/                 ← nextPas  monorepo
    └── core/                ← nextpas.core 包根
        ├── AGENTS.md
        ├── docs/            ← core 模块文档与 design-conventions
        ├── src/             ← nextpas.core.*.pas
        ├── tests/
        └── examples/
```

本机常见父目录示例（**仅示意，勿写进构建脚本当死路径**）：

```text
/home/<user>/projects/code888
/home/<user>/projects/nextPas/core
```

构建时通过 Makefile / unit path / package 配置指向 `nextPas/core/src`，而不是硬编码家目录。

### 2.2 Unit 命名与文件落点

| 侧 | 命名 | 物理文件 |
|----|------|----------|
| core | `nextpas.core.<area>[.<sub>…]` | `nextPas/core/src/nextpas.core.<area>[.<sub>…].pas` |
| code888 | `code888.<area>[.<sub>…]` | `code888/src/code888.<area>[.<sub>…].pas` |

**入口 unit 示例**（以 core 树中实际存在的 facade 为准）：

| 逻辑名 | 入口文件（相对 `nextPas/core/src/`） |
|--------|--------------------------------------|
| `nextpas.core.git` | `nextpas.core.git.pas` |
| `nextpas.core.http` | `nextpas.core.http.pas` |
| `nextpas.core.tui` | `nextpas.core.tui.pas` |
| `nextpas.core.toml` | `nextpas.core.toml.pas` |
| `nextpas.core.process` | `nextpas.core.process.pas` |
| `nextpas.core.json` | `nextpas.core.json.pas` |
| `nextpas.core.fs` | `nextpas.core.fs.pas` |
| `nextpas.core.async` | `nextpas.core.async.pas` |
| `nextpas.core.event` | `nextpas.core.event.pas` |
| `nextpas.core.io` | `nextpas.core.io.pas`（**IStream / IReader / BytesStream**；禁 Classes.TStream） |
| `nextpas.core.system` / `.sysutils` | core 系统门面（**禁** RTL `SysUtils`） |
| `nextpas.core.test` | `nextpas.core.test.pas`（**code888 测试唯一框架**） |
| `nextpas.core.bench` | `nextpas.core.bench.pas`（**code888 基准唯一框架**） |

子实现（如 `nextpas.core.git.libgit2.*`、`nextpas.core.http.client.*`）由 core 内部组织；**code888 只 `uses` 公开 facade**，不直链 libgit2 / 平台 HTTP 库。

### 2.2.1 禁止 FPC RTL（全项目强制）

code888 **app 代码**（`src/`、`programs/`、`tests/`、`benchmarks/`）**不得**依赖 FPC RTL 作为正式能力路径，包括但不限于：

| 禁止 | 改用 |
|------|------|
| `Classes.TStream` / `TStringStream` / `TMemoryStream` | **`nextpas.core.io.IStream`**；内存：`BytesStream` / `BytesStreamFrom`（`nextpas.core.io`） |
| `SysUtils`（Format、IntToStr、异常…） | **`nextpas.core.system.sysutils`** 或对应 core.text / exception |
| 其它 RTL 容器/文件/网络直用 | 对应 **nextpas.core.*** facade |

说明：

- `nextpas.core.io.stream_adapter` 把 RTL `TStream` 包进 `IStream`——**仅 core 内部/互操作**；code888 **禁止**在公开 API 或业务路径暴露 RTL `TStream`。  
- HTTP 响应体：经 **`nextpas.core.http`** 的 body/`IReader` 面，再进 `IStream` 或直接读，**不**经 `Classes`。  
- 编译器固有 `System` 单元若无法完全剥离，仍以 **不主动 uses RTL 业务 unit** 为纪律；能力一律走 core。

### 2.3 core 文档入口（改 core 前必读）

| 文档 | 路径（相对 `nextPas/`） | 用途 |
|------|-------------------------|------|
| 仓库 AI 入口 | `AGENTS.md` | worktree / lane / 汇报纪律 |
| core AI 入口 | `core/AGENTS.md` | 在 core 内开工 |
| core 设计规范 | `core/docs/design-conventions.md` | 模块范式、分层、测试布局 |
| core 模块注册 | `core/docs/core-module-registry.md` | core 内部模块表 |
| 分域文档 | `core/docs/<area>/` | 如 `git/`、`http/`、`tui/`、`fs/`、`json/` |
| 反哺先例 | `core/docs/plans/2026-05-30-fafafa-backport.md` | 从业务域下沉通用模块的计划样例 |

**改 `nextpas.core` 代码时**：权威在 nextPas 侧文档，不在 code888。code888 只声明「我们依赖哪条 facade、反哺候选是什么」。

### 2.4 core 跟随口径（最新 main；`NEXTPAS_CORE.rev` 只作记录）

**开发口径：直接消费最新 `nextpas.core` main，不锁 rev。** core 在迭代，锁旧版必然过期；
core 有问题或不满足条件时按 AGENTS.md#7 开 worktree 反哺修复（修好合回 core main），
core 无问题则本仓代码跟进。

门 `make check-core` 四分工（`scripts/check-core.sh`）：

1. 检出存在性/完整性：`<core>/src` + `nextpas.core.base/test/bench.pas` 三 facade，缺即红；
2. 记录文件 `NEXTPAS_CORE.rev` 三键（`origin/rev/date`）可解析，缺/坏即红（发布取码依赖）；
3. 检出事实报告：rev / branch / commit date / `src` 脏文件数 + 相对 `origin/main` 领先落后，
   打印并写 `build/core-head.txt` 证据。
4. **能力硬门（T-01，G-02 的正面修法）**：本仓消费的 core 能力清单
   `scripts/core-required-symbols.txt`（每行 `固定串<TAB>期望 rev（advisory，只追溯不比较）<TAB>说明`）
   必须在检出里**逐条存在**，缺任一即红并打印「缺什么 + 需要哪个 rev + 怎么修」。扫描一律
   **限定 `<core>/src`**，两臂实现：单元臂＝`<unit>.pas` 存在性（与编译器同口径）+ 该文件内
   声明串；符号臂＝先在同一批单元文件里找，残留符号才全树扫 `*.pas`/`*.inc`（`-w` 卡词边界，
   防 `TAgentError` 被 `TAgentErrorCode` 前缀误命中）。**预算 ≤200 ms**：为什么不用 `git grep`
   ——实测 `git grep -o -F -f`（121 串 / 55 MB）**0.66 s**，GNU `grep -F -f` 同树 0.14 s，
   且「有/无 git 元数据」同一形态（导出树不再另走分支）。实测 gate total 见
   `build/logs/t01-verify-*.txt`。证据行：`required_symbols_checked/units/symbols/missing/scan`
   + `capability_gate=pass|fail`（`build/core-head.txt`）。

缺省检出解析（脚本侧单源 `scripts/core-resolve.sh`，与 `Makefile` 的 `NEXTPAS_CORE ?=`
逐项同序，一致性由 `probes/core-resolve-probe.sh` 断言；T-02 案 B）：显式 `NEXTPAS_CORE` →
专用 main 血缘检出 `<parent>/nextPas/.worktrees/code888-core-main/core`（把「跟随最新 main
的口径」与「多人共享树的磁盘现状」解耦）→ sibling `<parent>/nextPas/core` → 纵深回退
`$HOME/projects/nextPas/core`。**选路只看存在性**（与 Makefile 的 `$(wildcard …)` 同判据，
避免两条解析链在「血缘不干净」的边界上分叉而静默退回他人共享的脏检出）；检出健康一律由本门
第 3/4 步裁决（血缘分叉时解析器只往 stderr 报一条 note，绝不改选）。

### 2.4.1 消费时序（T-04 成文）

跨仓能力消费**必须**按下面三步，缺一步即为 G-02 类事故（app 已消费、缺省检出无该能力 →
缺省构建红而门禁全绿）：

1. **core 侧落 `origin/main`**：能力实现先按 `AGENTS.md` #7 在独立 worktree 完成 + 自测，
   安全合回 core main（合流前 core main 工作树必须干净）。
2. **探针登记**：在 `scripts/core-required-symbols.txt` 补一行（第 1 列＝固定串：单元声明
   `unit nextpas.core.x;` 或公开符号名；第 2 列＝引入该能力的 rev，**advisory 注释，永不参与
   比较**；第 3 列＝用途说明）。登记的新能力必须已在第 1 步的检出里存在。
3. **app 侧消费**：至此才允许在 `uses` / 调用点消费该能力；同一轮内 `make check-core` 必绿
   （能力面板 `capabilities : checked N (units A + symbols B, scan units+symbols), missing 0`）。

禁则：跳过第 1 步直接写 app（缺省构建必红）；只做第 1 步不登记（门禁失去牙）；把第 2 列 rev
写成比较条件（本门只校验存在性，检出 rev 与记录 rev 的漂移仍只报 note）。

**反向纪律（2026-11-14 事故）**：core **删**公开 API 前的「零引用」复核必须包含
下游消费仓。core `029b5e8475` 以「src+tests+examples 0 引用」删了 4 个公开 API，
其中 `widget.syntax.NewLangSpecHighlighter` **被本仓真实消费**（`tui.syntax`
首帧缓存 + `editor.highlight` 升级面）→ `make check-core` 红、`make code888`
编译失败。删名前的核对口径 = 本仓 `scripts/core-required-symbols.txt`
（消费方单源），或走 deprecate-then-remove 宽限。本次修法：本仓改直接构造
`TTuiLangSpecHighlighter`（与工厂体等价的 `tlNone→nil` + `Create`），并从
清单移除失效符号（189 能力 / missing 0）。

**HEAD 与记录 `rev` 不一致属常态**（记录 = 最近一次全量验证点），只报 note，永不因此红——
这正是与旧 pin 门的差别（旧门在此处报红）。反例门 `make check-core-negatives` 把语义钉住：
rev-mismatch 须 PASS，缺件/坏记录四探针 fail-closed。

取码（默认最新 main；复现历史构建时显式 checkout 记录 rev）：

```sh
set -eu
origin=$(sed -n 's/^origin=//p' NEXTPAS_CORE.rev)
git clone "$origin" nextPas
git -C nextPas checkout --detach origin/main        # 跟随最新
# 复现历史构建：git -C nextPas checkout --detach <NEXTPAS_CORE.rev 的 rev>
# 构建：make NEXTPAS_CORE="$PWD/nextPas/core" check-core
```

（Dockerfile 同理：默认取最新 `origin/main`；`--build-arg CORE_REV=<40hex>` 锁定历史 rev。）

记录刷新：全量门测绿后 `make core-record`（只改 `rev=`/`date=` 两行，历史注释保留）。
记录文件由 `.gitattributes` 钉 `text eol=lf`（CI 在 windows-latest 上要 `sed` 逐键解析；脚本侧另有 CRLF 容错，
两处并存是「成因 + 兜底」：前者防 autocrlf 转 CRLF，后者保证老检出仍可解析）。

### 2.4.2 编辑面能力档案（T2.1–T2.5，2026-11-03）

编辑器 P2 底座的 core 能力按 §2.4.1 三步逐卡落地并登记；本表是**消费档案**，
符号全集仍以 `scripts/core-required-symbols.txt` 为单源（本表不复制清单）。

| 能力单元 | 落地 rev（advisory） | 消费面 | 兼容/迁移 |
|---|---|---|---|
| `nextpas.core.text.buffer` | `52f6cee669` | `TTextBuffer`、`TBufferEditSpan`、`TBufferLineView`、`SnapEdit`/`SliceText` | 新增单元；旧 `IInputEditor` 不动，T2.4 在其内部适配 |
| `nextpas.core.text.undo` | `6b8a34cf74` | `TTextUndo`、默认预算常量、`SaveToBytes`/`LoadFromBytes` | 新增单元；持久化只给字节，文件 IO 归 app `editor.recovery` |
| `nextpas.core.text.marks` | `82edf75721` | `TTextMarks`、`TBufferMark`、`TMarkBias`、`TMarkKind` | 新增单元；marks 是会话态，无序列化 |
| `nextpas.core.text.newlines` | `5bf4a43dec` | `NormalizeToLF`/`NormalizeToCRLF`（既有）、`NormalizeToCR`（T2.5 加法） | app `code888.shared.text`/`tools.truncate` 只做 detect/BOM 策略与转发，不再写第二份归一循环 |
| `nextpas.core.tui.widget.input_editor` | `5bf4a43dec` | `ByteLen`/`LineStart`/`LineOfByte`/`TextSlice`（T2.5 加法） | `IInputEditor` 只读几何面；T2.5 删除 app 整串镜像与独立行表，行视图/行首/字节→行委托 buffer |

迁移规则（T2.10 冻结）：

1. **旧接口保留**：`IInputEditor` 的既有方法语义不变；新能力以 additive 方式接入
   （T2.4 增 `LineView`/`LineText`/`LineVersion`/`Version`/`Edit(span)`；
   T2.5 增 `ByteLen`/`LineStart`/`LineOfByte`/`TextSlice`），不删旧方法、
   不改旧返回值。
2. **同一编辑漏斗**：buffer、undo、marks 必须由同一个编辑入口驱动——先取
   `TBufferEditSpan`，再 `TTextUndo.Edit` 记录/应用（其 `LastEdit` 即 span），
   最后 `TTextMarks.Adjust(span)`；三者坐标同为 UTF-8 字节，禁止混用行列坐标。
3. **登记先行**：任何新 core 符号在 app 首次 `uses` 的同一轮登记并跑 `make check-core`；
   缺失符号的负向门已实测（临时清单加未知符号 → missing 1 + `check-core: FAILED`）。
4. **检出更新**：core 落 `origin/main` 后，缺省消费检出不自动跟随；本轮更新
   `nextPas/.worktrees/code888-core-main` 到落点 rev 后再验收（`make check-core`
   打印 `checkout rev` 与 `vs origin/main` 作为证据）。

发布收敛（`release-pack-min`）复用本节口径：
`make install PREFIX=… DESTDIR=…`（默认 `/usr/local/bin`，不改默认构建路径）
+ `make package`（`build/code888-<version>.tar.gz`，内含二进制、`LICENSE`、
`CHANGELOG.md`、`NEXTPAS_CORE.rev`，离线可复现）；版本单源为
`src/code888.version.pas`（`CODE888_VERSION`），暂存产物以
`code888 version` 双跑一致为准。

---

## 3. 依赖方向（只朝内）

```text
code888 Surfaces / Runtime / Session / Tools / …
        ↓  只依赖契约与 facade
code888 protocol（域内最稳，纯数据）
        ↓  可选基础类型
nextpas.core.*（无 agent 语义）
        ↓
平台 / libgit2 / OS / …
```

**禁止**：

- `nextpas.core` 依赖任何 `code888.*`
- code888 某模块绕过已登记的 core facade 再绑一套同等能力
- Surface（cli/tui）为图省事直接 `uses` 本不该碰的 core 子系统（见下表「限制」列）

---

## 4. code888 模块 → core 对照表

与 `module-registry.md` 对齐；表中「正式依赖」是**允许且推荐的出站能力**。未列出的 core 子系统默认**不要**从该模块直接 `uses`。

| code888 模块 | 正式依赖的 nextpas.core | 限制 / 说明 |
|--------------|-------------------------|-------------|
| `protocol` | json + base + text.utf8（文件变更事实纯 codec/UTF-8 验证） | **禁止** fs/git/http 业务调用；纯数据 |
| `runtime` | **core.fs + core.git + core.process.sandbox + core.agent.resilience + core.thread.intf + core.sync + core.os.procinfo（D2-T3/T6 只读 `ProcessContainerMemLimitBytes` 经 `SchedExecRamBytes` 单源） + core.time（D2-T2 共享 deadline `GetTickCount64`） + core.text.conv（D2-T7 通道名归一 `LowerCase/Trim`）**（经 workspace 门面复用 git 原语，M7×D19 K97-K101；per-tool 取消令牌经 `ICancellationToken` 注入工具上下文，B65；steer 中断盒/jobs 注册表/subagent 团队锁，Wave 2） | 只发命令 / 调 `TLLMProvider`；不直连 `http` / `tui` |
| `session` | **`fs` + `json` + `git`（WorkdirPatchText/ApplyPatch/CheckoutPaths）+ `sync` + `platform.env`**（D19 落盘 + K97-K101 随迁） | 不持有物理树；不 chdir；**禁止** `http` / 业务 chdir |
| `workspace` | `git` + `hooks`（Fire htWorkspaceEvent，单向扇出） | 编排 Command/Event；cwd 所有权在此域 |
| `workspace/git` | `git`（+ `git.base` 类型 + `git.libgit2` 仅 factory 注册；零其它 code888 依赖） | 结构化 Status/Diff/Commit/Blame/Log + 只读发现面；错误门面；不直调 libgit2 FFI |
| `workspace/worktree` | `git`（worktree 原语） | lifecycle + isolation/apply_mode 策略在 code888 |
| `workspace/worktree.util` | `platform.random`（OS 熵播种）+ `math.random`（TRandomGen 拉伸） | 短随机串（碰撞后缀）；禁自研 RNG/熵源；不依赖 crypto |
| `workspace/restore` | `session`（只读） + `workspace` + `workspace/git` + `worktree.store`（只读） + `core.fs`（托管树目录存活检查 `DirectoryExists`，B158 归一配套） | M7×D19 恢复语义闭环：会话→工作树逻辑根重建（见 `workspace/restore/CONTRACT.md`） |
| `workspace/permission` | `core.json`（纯解析；无 IO） | 只看 class，不看工具名 |
| `tools` | 经 workspace；必要时 `http` 等；**exec 取消经 `core.async.cancellation`（turn 同步令牌→`IAsyncCancellationToken` 桥，直达 `TChild` Kill）+ `core.thread.intf`（`TToolContext.Cancel`，B65）**；检索经 `core.fs.glob`；**LSP stdio 服务器启停经 `core.process`（刀 11）；skill 双源发现经 `core.fs/path` + `core.platform.env`（刀 15）；MCP stdio wire 经 `core.agent.tools.mcp(.transport)` + `core.process`，仅 `tools.mcp.wire`/`tools.mcp.oauth` 消费** | 语义能力；不直接 git/chdir |
| `hooks` | `core.thread` + `core.time` + `session`（只读 Session 引用）/ `config` | 不可阻塞主流程；经 protocol Event；10ms 固定窗口限流（外部执行器 observe） |
| `config` | `config` + `config.watcher` + `regex`/`text.conv` + `ed25519` + `fs`/`path` + `errors`（C20 同步：`code888.config` uses 实测，D9） | agent 命名空间与默认值策略在 code888；对 protocol 为约定无代码依赖 |
| `provider` | `http`（含 HTTP/2；`provider.assemble` 允许 `http.impl.h1.client` 作传输工厂装配）+ `agent.base`（R1 值词汇桥 `provider.coremapping`：finish/usage/error 纯映射，不做协议逻辑）+ `agent.client.openai.decode`（R3 openai 非流成功体委托）+ `agent.client.anthropic.decode`（R3a anthropic 非流成功体委托，用量家系口径不变）+ `agent.client.openai.responses.decode`（R3b responses 非流成功体委托，用量明细桥覆盖）+ `agent.client.openai.responses.encode`（R3c responses 出站委托，域模型经 `provider.reqmapping` 纯翻译）+ `agent.client.openai.encode`（R3d chat 出站委托；`reasoning_content` 回显保留，penalties 直赋一等字段 `FrequencyPenalty`/`PresencePenalty`，哨兵+有限双门控）+ `agent.client.anthropic.encode`（R3e anthropic 出站委托；`top_k` 直赋一等字段 `TopK`，非 count 入口）+ `agent.intf/errors/fold/fallback`（R4 门面桥 `provider.agentbridge` 薄封装，旧栈经桥进韧性装饰器；运行时装配不动） | **唯一**正式出站；密钥不由 provider 持久化 |
| `tui` | `tui` + `workspace/git` 发现包装 + `session` 只读 + `checksum.fnv64`（图片指纹/投影输入指纹；装配点 `fs/path` 只读输入）+ `core.git`（review 恢复经包装取仓 + ApplyPatch reverse，刀 13）+ `core.text.conv`（review/keybinds 纯函数）+ **M-memo（`memo`：`json/builder/value + fs.path + checksum.fnv64 + text.conv/utf8 + tui.event + version`；`memostore`：`+ fs + bytes.ops + errors/exception`；`session.memoctl`：`+ tui.base/buffer/style + time`，落盘只经 memostore；`runtimeport` 零改）** + **E-EDITOR2 W1a 编辑面簇（`editor.filestate` 纯态机 + `session.editor`（`TEditorPageCtl`）会话编辑子面 + 窄口三法 `IWorkspacePort.ReadFileText`/`IRunPort.FileSave`/`IRunPort.ExternalEditRun`）：新增 core 依赖无**（编辑体经 `nextpas.core.tui.widget.input_editor` 的 `IInputEditor`；高亮/行级渲染经既有 `nextpas.core.tui.widget.syntax`；零 IO 面，读写走窄口）+ **T3.4 语言表单源 `nextpas.core.tui.langspec`（16 语言规格 + 表驱动高亮器 `TTuiLangSpecHighlighter`/`NewLangSpecHighlighter`）与其值类型层 `nextpas.core.tui.syntax.base`（token/行状态/IHighlighter）**：app `tui.syntax` 的围栏别名/扩展名/关键字判定与 8 个新语言的首帧 token 化全部消费 core 表，升级面 `editor.highlight` 对位同一引擎 | 呈现/编辑器高性能路径（D27）；agent 只经 runtime；仓库身份经包装查；通用能力强制反哺 core.tui（编辑面同此口径） |
| `cli` | `process`（argv/沙箱）+ `fs`/`path`（config 发现只读）+ `platform.console`（文本输出）+ provider（assemble/routing 命名装配，P2 刀 12）+ workspace.permission（M11 装配 + rules 导出，P2 刀 1） | 分发经 runtime/server/`tui.launch`；**禁止**直连 git/http、写 Session |
| `server` | `json` / `process` / 必要 net（含 `server.tcprpc` 经 `net.sync` 的 `TcpConnect` facade 复用 `UdsTransact` 同语义，见 server CONTRACT §3.1a；M14-L5-② T-X2） + `platform.io` / `platform.io.base`（C2 accept 就绪：`platform_poller_*` readiness + `ITcpSocketRuntime.NativeSocketHandle` + `ITcpListenerRuntime.TryAccept`）；QUIC 出站重入规格见 §4.2（未到前 relay 出站仍唯一 `ConnectWebSocket`，LAN 产品拨号走 `TcpConnect`） | 经 runtime 池执行 turn（S3/S13）；工具面仅 `--tools` 装配（S5）；无 tools 业务直连 |

**登记新增依赖**：先改 `module-registry.md` 与本文对照表，再改代码。

### 4.1 出站通讯通道（冻结）

> **HTTP 管道归 `nextpas.core.http`；「跟谁说话、说什么语义」归 code888。**  
> 对齐决策 **D18**（`design-conventions.md`）与 `provider/CONTRACT.md`。

#### 分层

```text
runtime / tools / server …
  → code888 语义出站接口（按通道，不是按 socket）
      → （可选，偏后期）transport 策略装配：超时/代理/默认头/脱敏/Cancel 绑定
          → nextpas.core.http.IHttpClient   ← 唯一通用 HTTP 客户端
              → 传输 / HTTP/2 / 流式 / SSE …
```

#### 通道表（code888「通讯接口」= 语义通道，≠ HttpClient）

| 通道 | code888 对外契约 | 落点模块 | 底层 |
|------|------------------|----------|------|
| 大模型对话 / 流式 / 工具**声明** | **`TLLMProvider`** | `provider` | `nextpas.core.http` |
| 工具侧拉网页 / 外部 API | **Tool 语义**（如 Fetch），非裸客户端 | `tools` | 实现内 `uses` core.http |
| IDE / LSP | `ServerCommand` / `ServerEvent` | `server` | stdio / JSON-RPC（非 LLM HTTP） |
| Workspace / git | `WorkspaceCommand` / Event | `workspace*` | `nextpas.core.git` |
| 进程内扩展 | `HookType` + protocol `Event` | `hooks` | 非网络；可选 core async |
| OS sandbox / 子进程隔离 | **Tool 语义**（Exec 等）+ 包裹门面（**D29**：bwrap 优先） | `runtime` / `tools` | `nextpas.core.process`（反哺候选，见 §6.4） |

**runtime / session / cli / tui：禁止 `uses nextpas.core.http`。**  
出站只通过上表契约（或经 provider/tools 的正式 API）。

#### 禁止：code888 第二套 HttpClient

| 禁止 | 说明 |
|------|------|
| 公开 `code888.*.HttpClient` / `ICode888HttpClient` 等 | 与 `IHttpClient` 双源，违反 D3 |
| 在 protocol / runtime 暴露 Get/Post 通用 HTTP API | 把传输泄漏成 agent 契约 |
| 用 fphttpclient / Indy 等绕过 `nextpas.core.http` | 已禁；正式路径唯一 |
| 把裸 `IHttpClient` 当作 runtime 的依赖注入主接口 | runtime 只认 `TLLMProvider` 等语义门面 |

HTTP 能力缺口 → **反哺 nextpas.core.http**，不在 code888 平行定义客户端接口。

#### 允许

| 允许 | 说明 |
|------|------|
| `provider` **实现内部** `uses nextpas.core.http` | 私有细节，不导出为 code888 公开 HTTP API |
| `server` **实现内部** `uses nextpas.core.http` inbound only（M14 R1/R2） | R1：`http.base/intf/server/router/sse` + `http.middleware.healthcheck`；R2：`+ http.websocket`（阻塞 `UpgradeWebSocket` 先行）+ `http.static`（`ServeVfs` 同端口 `/ui`）+ `vfs.embedded/os`；经 `NewHttpServer/NewRouter` 装配；禁 `http.impl.*`/`http.ext.*` 直链，禁出站 client，禁 QUIC-UDP 直连；agent 语义留 server |
| `server` R3 relay 出站第一跳（`server.relay.dial`，P0-2 起转参照行为） | 出站只经 `ConnectWebSocket` facade（P0-2 前为 `server.relay.dial` 唯一持有；现持有主体归 `codelink888`，本单元留仓参照；禁 `http.impl.*` 直链、禁 QUIC-UDP 直连；回环 serve 走 `THttpServer` 全栈；core 跟随最新 main，含 0bb30d6 WsAppendChunk 去 inline） |
| `server` H-series 出站 link 常驻（`server.relay.link`，单线程半双工；P0-2 起转参照行为由 `codelink888` 持有） | W0b 只读审计结论（2026-10-08 复核：`IWebSocket` 有 `Abort`（关流幂等不抛，parked 读以传输错误唤醒）vs `Close`（只发帧不断传输）+ 无并发 R/W 锁 + 无读超时 surface（`SetReadDeadline(Infinite)` 无界读）+ Pong 对 `ReadMessage` 不可见（被吞，`ReadFrame` 可见）；旧注“main 已移除 pin 住旧面可用”已过期（现 main 已回补）。故 link 维持单线程半双工：读边界即驱逐边界（`RelayLivenessShouldReap`），到期拆环走先 Cancel 建连 token（waitable 唤醒管即醒 parked 读，唯一可靠唤醒）再 Abort 拆传输，不另起写线程；U-T1 入站缝/响应 tap/应用层 code 缝均为同线程半双工内缝，不新增线程与锁序；缺面（并发写/读超时/Pong 可见）记反哺候选，不开 worktree。QUIC 门面：缺席（公共 `http.pas` 零 quic/h3/UdpDial/WebTransport；`net.quic.*` + `http.impl.h3.*` 冻结为实验回环 TCP framing；默认路径只有 WSS/TCP；`hub.transport=quic` 启动拒 exit 3）。link 另用 `bytes.ops.text`（payload 解码，dial 同形） |
| `server` QUIC 出站重入（M14-L5-③，未到达，规格见 §4.2） | 到达前出站仍唯一 `ConnectWebSocket`，禁 QUIC-UDP 直连保持；到达刀按 §4.2 白名单条件（规格 + 跟进三要素 + registry 同步登记）放行确切落定 facade 名，本轮不放行新 `uses` |
| `code888.tools.fetch` **唯一**实现内部 `uses` core.http（K3 落地；借 opencode fetch 形，拒云 relay；裁决经 `StrategyNet` pcNet 三道闸） | 经 Tool + `PermissionClass` 暴露能力，不暴露全局客户端 |
| Phase 1–2：各实现直接 `NewHttpClient` + options | 无独立 transport 模块亦可 |
| **可选后期** `code888.transport`（或等价） | **仅**策略/工厂：装配 `THttpClientOptions`、持有/产出 **core 的 `IHttpClient`**；**零**新 Get/Post 协议接口 |

#### 何时抽 `transport`

当 **≥2 处**（多 provider 实现、或 provider+tools）重复「代理 / 超时 / 默认头 / 审计脱敏 / Cancel↔Turn」装配时，再抽工厂；在此之前 **YAGNI**，禁止提前建空模块。

### 4.2 QUIC 出站重入规格（M14-L5-③，docs-only，未到前默认路径只有 WSS/TCP）

> 本节是 `docs/plans/codeServer888.md` §13.1③“门面名与 pin 条件见 bridge §4”的确切落点（空指针消空位）。只定需求规格与跟进模板，不预设 core 单元名，不改 core 记录（§2.4），不放行新 `uses`。

- 需求规格（能力面，落定单元名以 core worktree 内 `core/AGENTS.md` + `core/docs/design-conventions.md` 为准，本节不发明单元名）：出站 QUIC-UDP dial facade，含 UDP 承载 + TLS1.3 + ALPN `h3` + 证书必校验 + 0-RTT 关 + bearer/tenant 头同 WSS（`Authorization` + `X-Code888-Tenant`）；H3/WebTransport 为可选承载，不强制；`code888.server.relay.link` 拨号分流（到达刀）+ `RelayTransportGate(quic, QuicFacadeAvailable=True)` 放行 + 跟进三要素齐后才进 opt-in 路径，未到前默认路径只有 WSS/TCP。
- 现状（只读证据）：core 内 `nextpas.core.net.quic.*` 为协议栈零件，`nextpas.core.http.impl.h3.*` 头注冻结为实验回环（TCP loopback framing，QUIC-UDP dial pending）；公共 `nextpas.core.http.pas` 仅 `ConnectWebSocket/UpgradeWebSocket`，无可消费的出站 QUIC-UDP facade。以 code888 可消费口径计门面未到达。
- core 跟进模板（重入条件；模板 rev/date 以 `NEXTPAS_CORE.rev` 记录为参考（开发口径跟随最新 main，见 §2.4），现行记录 `rev=d50572fc532e69cdb4b345598c7160947d4eff14 date=2026-10-13`（举例非门限）；旧文 `32e86faaf663c058af397db0be350c2b1d7de655/2026-10-10`（P2-3b-core 反哺合流，受管PTY门面）、`6deec8ca137230b4731c46e27e7c7fc019ee9481/2026-10-08`（SortFlat 去 inline）、`d26799188d/2026-10-08`（WsAppendChunk 去 inline）、`90906875df/2026-10-07`、`4141c800b4/2026-10-05` 为过期快照，已删除线；到达刀按跟进三要素齐）：**跟进三要素** = 记录 rev/date 刷新（`make core-record`）+ core 落定门测名（QUIC facade 落定门测，名以 core 落定为准）+ 本仓 `TestReentryQuicFacade` 在 `CODE888_TEST_QUIC_FACADE` 在场下放行。
- check-modules 白名单条件：到达前出站唯一 `ConnectWebSocket` facade（`server.relay.dial` + `relay.link` 同门面），`http.impl.*`/`http.ext.*` 直链与 QUIC-UDP 直连保持禁令；到达刀跟进三要素齐 + registry 同步登记后，白名单新增确切落定 facade 名（本轮不放行新 `uses`）。
- TC-DEP：`server → 新 QUIC facade` 允许条件 = 本节规格 + 跟进三要素齐 + `module-registry.md` server 行同步登记 + `RelayTransportGate('quic', True)` + `TestReentryQuicFacade` 在场绿。缺任一即保持 `Gate('quic', False)` 启动拒退出码 3，不静默回落。
- 到达刀线程备忘（本轮零实现）：core 门面暴露流接口即走流 demux，否则单流直换；link 单线程半双工保持，另起写线程需 core 并发写面先行（W0b 半双工结论保持）。
- 到达刀五件清单（按 AGENTS.md#7 开 worktree，在 core 内完成 + 自测 → 安全合流 → 清理）：规格 + 跟进三要素 + registry 登记 + Gate True + gated 3 在场绿；daemon 到达刀 fail-closed 形状为 skip Start + 记 audit（另刀实现，本轮只冻形状）。
- 指针单源：`docs/plans/codeServer888.md` §13.1③ / `docs/server/CONTRACT.md` §9.4 出站行 / `docs/module-registry.md` server 行均指本节，不另复制语义。
- X8 冻结（2026-10-14，docs-only）：A 分支重入判据见 §6.11（pool 锁开放评审 或 同路由复用命中可测差值 + `PoolHit` 计数 + entry-relative 门测）；到达刀重建 `RelayTransportGate(quic, QuicFacadeAvailable)` 纯面（`Gate(quic,False)` 启动拒 exit 3 形状见 server CONTRACT §9.4 出站 link 行）；本轮不放行新 `uses`（registry + 本节同步登记为到达刀前置）。

---

## 5. 反哺规则（可判定）

### 5.1 一句话

> **无 agent 概念、换一个非 agent 项目仍成立的能力 → `nextpas.core`。**  
> **Agent / Session / Tool / Turn / Permission / WorkspaceCommand 等语义 → 留在 `code888`。**

对应冻结决策 **D3**。

> **强制（ [`design-conventions.md`](./design-conventions.md) §0.2.1 ）**：开发中遇到的 core bug 或能力缺口，**就地修复/完善并提交**，禁止在 code888 侧绕过、手抄第二套或留「待修」TODO。commit 须写清「问题/缺口 + 根因或设计要点 + 修复/完善点 + 验证方式」。

### 5.2 归属测试（按序问）

1. **是否出现 agent 专有类型或生命周期？**  
   （`Message` 业务过程、`AgentState`、`ToolSpec` 裁决、`Budget` 会话语义、`WorkspaceCommand` 编排……）  
   → **是** → 留 code888（至多把底层 IO 换成 core 调用）。

2. **是否可在无 agent 的 CLI/库/服务中单独复用？**  
   （HTTP/2 客户端、TOML 解析、libgit2 绑定、TUI 控件、fs.watch……）  
   → **是** → 应在 **nextpas.core**；code888 只做薄封装。

3. **是否在 code888 里复制了 core 已有能力？**  
   → **是** → 删除复制，改为 `uses` core；缺口则走反哺流程，而不是本地再写一套。

4. **是否只是「agent 配置形状 / 默认值 / 命名空间」？**  
   → 留 code888 `config`；**不要**把 `provider.openai.model` 这类 schema 塞进 `nextpas.core.toml`。

### 5.3 留 code888 的典型内容

- Runtime 状态机、Turn 调度  
- Session / Budget / 绑定关系  
- Tool 语义注册与执行编排  
- PermissionClass **裁决策略**（class 枚举可与 protocol 共享，裁决逻辑在 permission）  
- WorkspaceCommand / WorkspaceEvent 总线与逻辑根  
- Provider 供应商差异（在统一 `TLLMProvider` 后仍属 agent 集成）  
- LSP method ↔ agent 命令的翻译  

### 5.4 进 nextpas.core 的典型内容

- `git`：libgit2 绑定、仓库/worktree **原语**、与 agent 无关的 status/diff API  
- `http`：HTTP/1·2 客户端、连接复用、流式读  
- `toml` / `json`：解析与值模型  
- `tui`：终端绘制、控件、事件循环原语  
- `fs` / `fs.watch`：路径、目录、文件监听  
- `process`：子进程、argv  
- `async` / `event`：通用调度（若 hooks 需要的是通用能力而非 agent 钩子语义）  

### 5.5 明确禁止

| 禁止 | 原因 |
|------|------|
| 把 `Message` / `AgentState` / `PermissionClass` 业务过程下沉到 core | 污染无 agent 层（D3） |
| code888 内再实现第二套 TOML / HTTP / git 绑定 | 双源真理、无法反哺 |
| **公开** code888 版 `HttpClient` / 通用 Get·Post 接口 | 与 core `IHttpClient` 重复（D18 / §4.1） |
| provider 使用 fphttpclient / Indy 等绕过 `nextpas.core.http` | 破坏统一通信层 |
| runtime/session/cli/tui 直接 `uses nextpas.core.http` | 绕过语义通道（§4.1） |
| workspace/git 直链 libgit2，绕过 `nextpas.core.git` | 破坏门面与 D11 |
| cli/tui 为方便直接操作 git/fs 完成「本该 workspace 做的事」 | 破坏五平面 |
| 反哺 PR 把 agent 配置 schema 或 Tool 名写进 core | 方向错误 |
| 在高层堆 workaround 掩盖 core 缺陷而不修 core | 与 nextPas 自身「高层反哺低层」纪律冲突 |

---

## 6. 反哺流程（怎么做）

### 6.1 发现缺口时

1. 在 **code888 当前模块** 文档记一条「反哺候选」（README 开发指南或 issue），写清：  
   - 缺什么能力  
   - 为何判定为通用（过 §5.2）  
   - 临时是否允许 code888 内 **最小 stub**（仅 Phase 早期；不得变成长期实现）
2. **不要**在 code888 扩张成完整第二实现。

### 6.2 在 nextPas/core 落地

1. 读 `nextPas/core/AGENTS.md` + `core/docs/design-conventions.md`。  
2. 按 core 规范新增/扩展 unit（含 core 侧 CONTRACT / focused 测试，若该 area 已有文档则更新 `core/docs/<area>/`）。  
3. 参考流程与清单风格：`core/docs/plans/2026-05-30-fafafa-backport.md`。  
4. 在 core 的模块 lane / worktree 纪律下开发（见 nextPas `AGENTS.md`），**不要**把 core 大改混进 code888 业务 PR。

### 6.3 回到 code888 收口

1. 将 `uses` 切到新 facade；删除 code888 内临时重复代码。  
2. 仅保留：**类型映射、agent 错误包装、策略/默认值**。  
3. 更新：  
   - 本文 §4 对照表（若依赖变化）  
   - `module-registry.md`  
   - 相关模块 CONTRACT / focused-gate（依赖约束 TC-DEP）  
4. 设计决策 **Phase 7** 专门收口：git / worktree / tui 等反哺缺口（见 `design-conventions.md` §9）。

### 6.4 优先级建议

| 优先级 | 能力 | 主要消费方 |
|--------|------|------------|
| P0 | `http`（HTTP/2 + 流式） | provider、部分 tools |
| P0 | `git` facade 稳定 | workspace/git、worktree |
| P0 | `git` diff/revwalk 反哺契约（**M5 收口依据**，2026-08-14 登记）：`diff` 返回 hunks（对齐 git focused-gate TC-FUNC-003）、`revwalk` 多提交遍历 + `ParentOID`（TC-FUNC-005：Commit ID 40 hex）、非法 ref 语义（TC-EDGE-003）；DateTimeToStr 依赖随 facade 一并稳定 | workspace/git |
| P1 | `toml` + 可靠 watch | config |
| P1 | `tui` | tui Surface |
| P1 | `process`（子进程包裹 + **bwrap sandbox**，D29） | runtime、tools |
| P2 | 通用 JSON-RPC/帧编解码 | server（若证明与 LSP 无关） |
| P2 | 通用调度/钩子总线 | hooks（仅通用部分） |

### 6.5 首轮分诊结论（2026-09-16，详见 `docs/plans/core-triage.md`）

| 候选 | 判定 | 理由要点 | 单源/后继 |
|------|------|----------|-----------|
| shared-tokens（`FormatTokensCompact`） | 留 code888 | 产品显示 pin（`code888.version` D1-D4，S42 half-up/进位口径）；core.text.* 无此能力但 YAGNI（唯一消费者=本产品显示面） | tokens-task 落 code888 侧共享单元，消 `superset` 本地副本 |
| gate 容器（`TSessionGateTable`） | 留 code888 | 键=sessionId、生命周期=server 会话域；机制已全量 `uses` core.sync | gate-task 本仓优化（二分/删除/上限） |
| runtime 执行器（`TRuntimeRetry`） | 留 code888 | 绑 TSession/Event/`ELLMError`/note UX；策略已映射 `core.agent.retry`，无 core 缺口 | 不动；重审触发器见分诊文 |

本轮无 core 改动，未开 worktree（`AGENTS.md` #7：仅 core 改动才开）；
触发反哺时必须先开 worktree（见分诊文 §3）。

### 6.6 Redact 单源 core 反哺提案（K1.3a；本轮纯文档，不动 core main）

> 状态：仅提案落盘。code888 两端逻辑零改（无新增复制）、core main 零改。
> 判定：过 §5.2——无 agent 语义（纯文本脱敏，换非 agent 项目仍成立），应在
> `nextpas.core` 单源；两端现状为同口径独立实现（G8 复制抽象）。

#### 6.6.1 API 比对

| 维度 | `workspace.permission.RedactSecrets` | `session.export.SanitizeText` | core 现状 | 提案 `nextpas.core.text.redact` |
|------|--------------------------------------|-------------------------------|-----------|----------------------------------|
| 落点 | `src/code888.workspace.permission.pas:182-183,356-526` | `src/code888.session.export.pas:65-66,221-434` | 无对应能力（`text.*` 仅 ansi/ascii/conv/compare/builder 等；`RedactWireLine` 仅 ftp USER 行、`SanitizeHeaderValue` 仅 mime 头，不可复用） | 新建 `nextpas.core.text.redact.pas`（`nextpas.core.text` 门面下子单元） |
| 标记 | `[redacted]` / `[redacted:private-key]`（`KRedacted`/`KRedactedPKey`） | 同左（`REDACTED`/`REDACTED_PKEY`，恒保行 JSON 合法） | — | 同左两标记为单源常量 |
| secret 键表 | 16 键（apikey/api_key/api-key/api_keys/auth_token/authtoken/access_token/accesstoken/refresh_token/refreshtoken/client_secret/clientsecret/secret/token/password/passwd/pwd，大小写不敏感词界） | 同左 16 键逐字一致 | — | 同左键表单源（含词界规则） |
| 键分隔 | `:`/`=` + 可选引号值；键侧仅裸引号（`"key"`），无 `\"key\"` 形 | 同左 + 键侧多 JSON 转义形（`\"key\"`，events.jsonl 主形） | — | 取超集（含转义形） |
| Bearer | 大小写不敏感词界 `bearer`，留 scheme 吞 token 至值分隔符 | 同左（经 `MatchWordAtFold`，语义等价） | — | 同左（留 scheme + 计数 1） |
| PEM 整块 | 原始换行形：`-----BEGIN` 含 `PRIVATE KEY` → 逐行找 `-----END`，整块一标；无 END 吞至串尾 fail-closed | 双形：原始形同左 + JSON 转义形（同串内找 END，`\"`/`\n` 按转义跳过，以串引号为界；无 END 吞至串尾） | — | 取超集（双形，整块一计数） |
| 值分隔符 | ` space/#9/#10/#13/"/'/,/}/]/;` 两端一致 | 两端一致 | — | 同左集合单源 |
| 干净路径 | 恒重建（`Out := Out + Frag` 拼接） | 零拷贝（`ACount=0 → Result := S` 引用返回，否则 `IStringBuilder` 落盘） | — | 零拷贝（干净引用返回；脏文本单次预分配线性，不逐行 `+1` 增长） |
| 纯度/资源 | 纯函数无 IO；异常路径完整（空串早退、无 END/无配对引号 fail-closed 收敛，无堆对象故无泄漏） | 纯函数无 IO；同左 + `IStringBuilder` 栈上接口引用（异常即释，无泄漏） | — | 纯函数无 IO，仅 `uses core.text.*`/`core.text.builder`；异常路径同左收敛 |
| 门测 | `tests/workspace/permission/test_permission.lpr:TestK13aRedactSecrets`（4 类） | `tests/session/test_session.lpr:TestExportSanitize*`（键值/env 对/Bearer+PEM 双形/干净一致/JSON 复解析） | — | core 侧新增 focused 门测对齐两端 4 类 + 转义形 + 干净零拷贝断言 |

结论：`SanitizeText` 为超集（转义形 + 零拷贝）；`RedactSecrets` 缺转义键形与
干净零拷贝。core 无现成能力，不可复用 `ftp.wire`/`mime`，必须新建小单元。

#### 6.6.2 迁移（core 落地后 code888 收口）

1. 目标 facade：`nextpas.core.text.redact.RedactSecrets(const S: string; out ACount: Integer): string`
   + 无计数重载；两标记常量单源。仅依赖 `core.text.*`/`core.text.builder`，
   单遍线性扫描，干净零拷贝，脏文本单次预分配。
2. code888 收口：`workspace.permission` 与 `session.export` 同步 `uses` 新 facade；
   各保留一行薄转发 + `REMOVAL_IN` 删除轮次注一轮（deprecated 兼容），随后删除
   本地扫描器/`KIs*`/`Is*`/`Match*` 副本与双份键表。转发期间 K1.3a 双门测
   （`TestK13aRedactSecrets` + `TestExportSanitize*`）钉住同口径，逐行复解析
   断言保持 JSON 合法。
3. 分层：`permission`（L2）与 `session`（L1）皆向内依赖 core `text`（L0 通用），
   不新增同层边（permission 仍不依赖 session，裁决面零 IO 纯洁不变；session 落盘
   仍 `fs+json+git+sync`，不引 `http`）。对照表 §4/`module-registry` 在收口变更集
   同步登记 `core.text.redact`。
4. 性能：干净文本引用返回零拷贝；脏文本 `IStringBuilder` 预分配线性；不增每 turn
   分配。沿用既有 `benchmarks/` + `scripts/bench-check.sh`，不建新框架。
5. 本轮：两端逻辑零改，仅注释指向本节；无新增复制（以 `grep -rn RedactSecrets\|SanitizeText src` 仅两落点为准）。

#### 6.6.3 worktree 计划（`AGENTS.md` #7；本轮不执行）

1. 确认干净基线：`git -C code888 status --short`、`git -C nextPas status --short`
  （本轮两端已有他任务未提交改动，仅查不碰；core 有未提交改动则停下来问）。
2. 开 worktree（在 nextPas 仓执行，不动 core main 工作树）：
   `git -C <nextPas> worktree add ../nextPas-redact -b redact-singlesource origin/main`。
3. 进 worktree 读 `nextPas/core/AGENTS.md` + `core/docs/design-conventions.md` +
   `core/docs/core-module-registry.md` + `core/docs/text/`（若缺则按 core 规范新建）。
4. 新建 `core/src/nextpas.core.text.redact.pas`（§6.6.2 口径）+ core 侧 CONTRACT/
   focused 测试（含转义形/干净零拷贝/坏块 fail-closed）+ 更新 `core/docs/text/`。
5. worktree 内自测：core 侧 gate 全绿（以 core 规范命令为准），再回 code888 工作树
   做转发收口 + `sh scripts/check-modules.sh`（exit 0）+ `make test-permission test-session`。
6. 安全合并：确认 core main 工作树干净后合回（有未提交改动先停问），随后
   `git worktree remove ../nextPas-redact` 清理。
7. 本轮证据：未开 worktree（`git -C <nextPas> worktree list` 无新增）、core main
   零 diff（`git -C <nextPas> status --short` 无本任务改动、`ls core/src/nextpas.core.text.redact*` 缺席）。

### 6.7 reactor 反哺轮：drain / Windows 分支 / PendingCount（2026-09-26）

> 状态：**已落地**，落在 core 仓分支 `landing/reactor-drain-20260926`
> （基于 `main` = `9fb0c117c7`，4 个提交）。core main 未动——`main` 被
> `/home/dtamade/.grok/worktrees/projects-nextpas/2026-09-25-0be7ead1` 占用且该
> 工作树有未提交改动，按 `AGENTS.md` #7 改走 landing 分支，由 nextPas owner 决定并入时机。

来源：C1–C7 reactor 落地后的 core 能力盘点。三个改动彼此独立，commit 顺序即依赖顺序。

| # | 改动 | 性质 | 为什么属于 core |
|---|------|------|-----------------|
| 1 | `platform_poller_drain`（新增） | 能力缺口 | 三家对照（tokio/codex drain-then-park、opencode 单线程事件循环、grok-build 专用读线程、curl `multi_socket_action`）都把「处理就绪」与「等新事件」分开；core 只有阻塞的 `wait`/`wait_ctx`，reactor 只能二选一 |
| 2 | Windows 分支 `uses` 重复项 | **core 既有缺陷** | `{$IFDEF NEXTPAS_WINDOWS}` 重复列出 interface 已引入的 `nextpas.core.platform.error`，FPC 报 `Duplicate identifier` ⇒ 该单元在 win64 下根本无法编译，整段 Windows poller 分支从未被验证 |
| 3 | `IThreadPool.PendingCount` | 契约已列、实现缺失 | `core/docs/thread/CONTRACT.md` §1.2 早就列了 `PendingCount`，代码里计数器（`FPendingTasks`）也一直在同锁正确维护，只是没有 getter ⇒ 池无法做准入控制（`WaitAll`/`WaitAllTimeout` 都阻塞） |

改动 2 是本轮最有价值的产出：它在改动 1 之前就存在，掩盖了改动 1 的真实症状。
证据链（均为实测，非推断）：

- 真实 `-Twin64` 交叉编译下，**core main 原始版本即失败**（`Duplicate identifier`），
  改动 1 修好后 FPC 才暴露出真正的症状 `Forward declaration not solved "platform_poller_drain"`。
- `test_platform_windows_poller_compile_gate` 用的是 `-dNEXTPAS_FORCE_HOST_WINDOWS`，
  **覆盖不到真实 win64 目标**，所以这道门一直是绿的。
- `tests/common_compile_gate.mk` 的 `build` 目标不清 `.ppu` 缓存：实测出现过
  「只编译 2328 行就通过」的假绿，强制清理后才是真实的 158908 行。已记入
  `core/docs/platform/CONTRACT.md` Phase 13 的已知门测缺口。

#### 6.7.1 对 code888 的影响

- 改动 1 可用：reactor 可先排空就绪集再决定是否 park（需 code888 跟进新 core 后生效）。
- 改动 3 可用：turn 池终于能做准入控制，配合 C7 的 `TurnStats.QueueDepth` 做过载拒绝。
- 盘点同时**推翻了「异步 turn 需要 core 大改造」的判断**：`nextpas.core.async`
  （`TAsyncLoop` + `IAsyncTcpStream` + `AsyncTlsUpgrade`）已完整且有 19 个测试程序，
  `TH1Parser.Execute` 增量返回已消费字节、`TSSEFeeder.Feed` 与传输层解耦，
  缺的只是把它们串起来的 H1 请求写入端 + 状态行接 SSE 那一段胶水。详见 §6.8。

### 6.8 反哺候选：`nextpas.core.http` 异步客户端（2026-09-26 登记；2026-09-27 附实测与前置结论）

- 现状：`IHttpClient.Send` 是唯一的动词，跑完整响应才返回。`ResponseBodyChunk` +
  `SkipBodyBuffer` 已有增量投递，但 core 自己的契约写明是
  「**synchronously on the IO thread**」⇒ 增量拿到了，线程没释放。
- core 自身的 LLM 流式路径（`agent.transport.http.stream`）就是**每流一个
  `TWorkerThread`**，正是 code888 要消除的成本。
- 判定：过 §5.2 归属测试（纯 HTTP/1.1 客户端能力，换非 agent 项目仍成立），
  应在 core 单源。code888 侧**不得**平行定义第二套异步 HttpClient（§4.1 已冻结）。
- 规模：原判「LARGE」下修为「MEDIUM」——传输层、TLS、增量解析、SSE 解码、
  取消、连接池全部就位且有测试，缺的是胶水。
- 前置决策：code888 是否把出站 turn 从「池内线程同步跑」切到 `TAsyncLoop`。

#### 6.8.1 2026-09-27 实测结论：criterion 1 已达成，
#### K74 已验证：等模型彻底离开 turn 池（旧 §6.8.1 表作废）

走真实出站 HTTP 客户端的并发基准（`make bench-turn-real`，本地 SSE 端点 +
生产同款 `THttpLLMTransport`+`NewH1ClientTransport`，44 核）。

**旧表（K74 之前，turn 整段占 worker 等模型输出）**：

| N | turn 执行侧 `PoolStarted` | feeder 侧 `FeederLive` | 进程峰值 OS 线程 | 墙钟 |
|---|---|---|---|---|
| 128 | **44** | 44 | 137 | 382 / 400 ms |
| 256 | **44** | 44 | 137 | 646 / 633 ms |

**新表（K74 放行后，同一份 bench；mock 的 `TMockSSECompletion` 补上了
推送面——此前它没有 `StartPush`，走的是同步排空旧路，Async 读数恒 0，
量不到机器实际走的那条路，详见下）**：

| N | turn 侧 `PoolStarted` | feeder 侧 `FeederLive` | 泵池 `AsyncPending` / `AsyncStarted` | 进程峰值 OS 线程 | 墙钟 |
|---|---|---|---|---|---|
| 128 | 44 | 86–89 | 55–86 / **44** | 265–271 | 287 / 340 ms |
| 256 | 44 | 81 | 90 / **44** | 273 | 393 ms |

判读（先结论：**三个地方都不能再拿旧表说事**）：

1. **等模型彻底离开了 turn 池**：`PoolStarted` 恒 44（与 N 无关，C9 锁住），
   但 44 个 worker 不再整段等模型——它们只跑 turn 首段（把请求机挂到流上就
   归还）。证据：`AsyncStarted` 恒 **8**——等模型那段搬到了**定宽 8 的泵池**（K79 后调用期定宽）
   （续跑/泵池）上。这两个 44 是**两批线程**，不是同一批。
2. **feeder 侧终于能随 N 扩展**：旧表 feeder 恒 44（被 turn 池耦合死），
   新表 N=128 feeder 86–89、N=256 feeder 81——在飞 HTTP 不再被 turn worker 数
   掐住。两轮 N=128 的 feeder 读数不一致（89 vs 86）是**采样抖动**（feeder
   线程的生死窗口与 25ms 采样粒度错位），不是回归——决定性的是量级：80+，
   不是 44。
3. **进程峰值从 137 涨到 ~270 是**意料之中**：旧表 turn 池的 44 个等待线程
   「同时」也是 feeder 的上限；现在 turn 首段归还了，在飞请求翻倍，
   feeder 与泵任务各占一批。线程总数**不是本轮的目标函数**——目标是「等模型
   不占 turn 池」，而 `PoolPending` 从 112/196 降到 37–48/156（N=128 降
   2–3 倍）正是这个结论。feeder 层本身的消除（RoundTrip 同步阻塞）是 core 侧
   异步 HTTP 入口的事，仍在反哺候选里，不在本轮。
4. **墙钟降了**：N=128 从 378ms 到 287–340ms，N=256 从 636ms 到 393ms——
   turn 池不再是串行瓶颈，在飞请求翻倍，吞吐从 339/403 提到 ~400+ turn/s。

**mock 补推送面这件事必须写清楚**：`TMockSSECompletion`（bench 的 SSE 读侧）
此前只实现 `ILLMCompletion`，没有 `StartPush`。`DoStream` 的形状是「有推送面
且有泵面才挂起，否则老实同步排空」——mock 无推送面 ⇒ bench 全程走同步排空
旧路 ⇒ `AsyncPending`/`AsyncStarted` 恒 0。这不是「异步路没生效」，是 bench
的 mock **比生产 mock 少一个面**：生产 `TFakeCompletion` 早就有 `StartPush`，
而生产 `TLSSECompletion`（真实出站）自带推送面。bench 的意图是「走真实出站
**全路径**」，mock 就必须与生产同形。补上之后（`FPushed` 闩 + 泵任务读-推
循环 + `OnStreamEnd` 恰一次，与 `TFakePumpProc` 同构）读数才可比。

#### 6.8.2 K70 异步 turn 状态机边界规格（2026-09-27 设计 + 部分落地）

##### 6.8.2.1 为什么要拆这条边界

实测（`make bench-turn-real`，44 核，真实出站 HTTP，4 轮一致）：

| N | turn 执行侧 `PoolStarted` | feeder 侧 `FeederLive` | 进程峰值 OS 线程 | 墙钟 |
|---|---|---|---|---|
| 128 | 44 | 44 | 137 | 387–397 ms |
| 256 | 44 | 44 | 137 | 600–645 ms |

turn 执行侧线程数**与 N 无关**（恒 44），但这 44 正是 `ThreadPool(0)` 的
CPU 核数上限，它反过来**限死了并发度**：同时只有 44 个 turn 在跑 ⇒ 在飞
HTTP 恒 44 ⇒ `PoolPending` 随 N 涨（84→197）、墙钟随之涨。根因是
`DrainCompletionObserved`（`code888.runtime.request.pas:79`）的
`while Comp.NextDelta(D)` 把 **turn 执行线程整段钉在管道读上**：唯一阻塞点
是 `TLSSECompletion.NextDelta` 里的 `FReader.Read`（`adaptercommon.pas:585`
），其余全是 CPU。解耦这**一个**等待点，就够把 44 这个天花板拿掉。

##### 6.8.2.2 三仓对照：谁真的把「等模型」从执行线程上摘掉了

路径与行号为子代理逐条核实（70+ 次调用），与
`docs/reference-codebases.md` §3.15 同一批取证：

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| turn 是什么 | `tokio::spawn` 的 **task**（`core/src/tasks/mod.rs:388`；宿主 `Session::start_task` `:285`） | **Effect fiber**（`Effect.forkIn`，`src/effect/runner.ts:83-90`） | **每 session 一个 OS 线程** `ses-*`，8 MiB 栈（`spawn.rs:2616-2624`） |
| 等模型期间执行线程 | **让出**（task 在 `await` 处挂起，worker 归调度器） | **让出**（fiber 挂在 `Stream` 上，由 Effect 运行时调度） | **不让出**（整个 turn 在本 session 线程上同步跑完） |
| 字节流→帧流 | `ByteStream` → `ResponseStream`，**1600 容量有界 mpsc**（`codex-api/src/sse/responses.rs:70`） | `Transport<Body,Prepared,Frame>` + `Framing<Frame>`（`packages/llm/src/route/transport/index.ts:15-22` / `route/framing.ts:19-22`）——**两段显式分离** | 走自有 hub SDK |
| 出站 HTTP | 全异步 `reqwest`（`http-client/src/client_builder.rs:277`） | 平台 fetch + fiber 挂起 | 异步，但每 session runtime 挂 **16 宽 blocking 池**且 `thread_keep_alive = Duration::MAX`（`xai-tty-utils/src/runtime.rs:32,35,50-54`） |
| 取消 | 每 turn `CancellationToken`（`tasks/mod.rs:305,369`）+ `AbortOnDropHandle`（`:17,428`）+ 兜底 `handle.abort()`（`:922`，100 ms 宽限 `GRACEFULL_INTERRUPTION_TIMEOUT_MS:67`） | `AbortController` 挂 `Effect.acquireRelease`（`session/llm.ts:361-366`） | `biased select!` cancel 优先 |
| 全局 LLM 并发门 | **无** | **无** | 子代理准入 32 |

**取舍（AGENTS.md 规则 3）**
- **借 codex**：turn = 可取消的独立执行单元，等待处让出 worker；取消靠
  **对象生命周期**传导（token + Drop 哨兵 + 兜底 abort），而不是靠「谁在
  跑就打断谁」。本仓 turn 与连接已解耦（C4），这一半已经对上了。
- **借 opencode**：`Framing` 的**两段分离**——字节搬运与帧解码是两个角色。
  这正是本仓 feeder 层能被**单独记账**（C8.1 `FeederLive`）的结构前提，也是
  本次新增的推送缝沿用「推已解码帧、而不是让调用方拉原始字节」的理由。
- **借 codex 的有界背压**：delta 累积必须有界/可让出，拒无界堆积。
- **拒绝 grok-build**：每 session 一个 OS 线程 + 每线程一个
  `new_current_thread` runtime + 16 宽永不归还的 blocking 池——线程成本**按
  构造**随 session 数线性增长。且它证明了一件反直觉的事：**异步的 HTTP 不等于
  异步的 turn**；把异步 HTTP 装进同步 turn 骨架，线程照样按 session 常驻。

##### 6.8.2.3 状态机边界：IO 与状态的分界

**不变量**：*状态*住在 turn 侧对象里，*等待*发生在 turn 侧对象之外。
具体到本仓，边界落在唯一的阻塞点上：

```
                    ┌──────────────── turn 侧（可挂起，持有状态）──────────────┐
                    │  TTurnMachine                                           │
   start ──────────▶│  stPrepare → stInferStart ──┐                            │
                    │                            │ StartPushCompletion       │
                    │                            │ （非阻塞，立即返回）        │
                    │  stWaitLLM   ◀─────────────┘                            │
                    │    ↑ OnStreamEnd 唤醒                                    │
                    │    └─ stFold → stTools(阻塞，占 worker) → stRetry → …    │
                    └──────────────────────────────────────────────────────────┘
                                     │ 字节就绪 + 继续信号（唯一缝）
                    ┌──────────────── pump 侧（阻塞等待，已单独记账）─────────┐
                    │  feeder 线程：Read 管道 → SSE 解码 → 推已解码 delta     │
                    └──────────────────────────────────────────────────────────┘
```

**缝接口（已落地，`code888.provider.pas`）**

```pascal
ILLMDeltaSink = interface
  function OnDelta(const ADelta: TStreamDelta): Boolean;   // False = turn 已停
  function OnStreamEnd(const AErr: string): Boolean;        // 必到，恰一次
end;

ILLMCompletionPush = interface
  function StartPush(const ASink: ILLMDeltaSink;
    const APump: ILLMPumpSubmit): Boolean;                 // 立即返回
end;

{ 泵往哪投：故意只暴露「提交回调」，不给线程池类型。实测教训——把
  IThreadPool 放进低层 code888.provider 会把线程依赖拉进几乎所有单元的
  依赖图，提前触发 cthreads 初始化，test_provider 直接从 181/0 变成
  TestK65OpenSSELiveArrival 在 platform_thread_create 处 EAccessViolation
  （stash 复现已确证是本改动引入，非既有缺陷）。缝只需说「往哪投」，
  不必说「用哪个池」，由调用方适配自己的池。分层与 codex/opencode 一致：
  字节/帧层不认调度器。 }
ILLMPumpSubmit = interface
  procedure Submit(AProc: TProcedure; AData: Pointer);
end;

function StartPushCompletion(const AComp: ILLMCompletion;
  const ASink: ILLMDeltaSink; const APump: ILLMPumpSubmit): Boolean;
```

**冻结的缝语义**
1. `StartPush`/`StartPushCompletion` **注册后立即返回**，不等网络。返回
   False = 无推送能力，调用方**必须**回退拉模型路径。
2. 推送与拉**互斥**：`StartPush` 之后调用方不得再调 `NextDelta`。
   `TLSSECompletion.FPushed` 闩住二次 `StartPush`，杜绝两个泵抢同一管道。
3. `OnStreamEnd` **恰一次**：正常尾、取消、传输错都算；`AErr` 非空 = 以错误
   收尾。**这是活性契约**——turn 从它恢复，漏一次就挂死。
4. 推送线程**不是** turn 执行线程，二者**不得互等**。
5. 有界背压：累积有上限，让出优先于堆积。

**状态机驱动**：`TAsyncLoop`（`nextpas.core.async.loop`）。用
`PostRef(ACallback: TAsyncCallbackRef, ...)`——匿名方法引用由 core 管生命周期，
turn 挂起时把自己交出去，唤醒时再被 core 收回，**不需要手工 Retain**。

##### 6.8.2.4 为什么粒度是「一个推理轮」而不是「一个 delta」

`RequestAndFoldResilient` 是**流结束后一次性 fold** 的（`request.pas:170`
）：`ADeltas` 收齐才 `FoldStreamDeltas`。所以 turn 在流中**不需要**逐 delta
被调度。缝因此可以「静默累积 + 流尾唤醒一次」，把**每个推理轮的挂起次数
压到 1**，而不是每个 token 一次。流式上屏不受影响——`FHost.ObserveDelta`
在泵线程上直接推给呈现层，零延迟。

##### 6.8.2.5 本轮落地边界（诚实交代）

**已落地并门测**：缝接口（`ILLMDeltaSink`/`ILLMCompletionPush`）、
`TLSSECompletion.StartPush` 原生推送面、通用驱动 `StartPushCompletion`
（任何 completion 都能用，无需各自实现）、以及门测
`TestK70PushSeamReleasesCaller`（`tests/provider/test_provider.lpr`）——
它用一个**刻意阻塞 300ms** 的 completion 证明：调用方在 **80ms 内**返回
（即执行线程被释放），三个 delta 按序到达，`OnStreamEnd` 恰一次。

**未落地**：`TTurnMachine` 本体与 `TTurnRunner.Run` 的改写。原因与实测
边界见下：turn 的同步调用链有 6 层（`TurnTaskProc` → `RunTurnAsync` →
`Handle` → `TRuntimeTurnHost` → `TTurnRunner.Run` →
`RequestAndFoldResilient` → `DrainCompletionObserved`），且
`RequestAndFoldResilient` 有 5 处调用方（`runtime.turn` / `runtime.ops` /
`runtime.subagent` / `runtime.compact` / `runtime.hosts`）。要挂起，**这 6 层
每一层的栈帧状态都得可恢复**，否则 resume 无处可回。这是数百行量级、对皇冠
jewel 路径的重构，必须先冻结状态机的错误/取消/重试语义再动手，不能边写边定。

因此：**turn 侧线程数目前仍是 44，本轮没有让它下降。** 缝是它的前置条件，
不是它本身。下一刀 = 按本节规格实现 `TTurnMachine`，先只切
`runtime.turn` 一条链，其余 4 处调用方保留同步路径。

**core 侧动作**：本节**无**新增反哺。`TAsyncLoop.PostRef` 与有界 mpsc 语义
core 现货即可（§6.8.1 已登记的异步 HttpClient 仍是更大的一笔，未执行）。


##### 6.8.2.6 TTurnMachine 具体设计（先冻结语义，再动手）

上一小节说「未落地」，这一小节把**可执行的设计**钉死：状态、持久化什么、
哪些既有函数逐字复用、取消/错误/重试怎么冻结、以及验收判据。目的是让下一轮
**直接实现**而不是重新设计。

**为什么必须是状态机而不是闭包/生成器**：Pascal 的嵌套过程虽然能捕获变量，
但 `Run` 一返回其栈帧即失效，恢复时无处可回；而 turn 的 6 层同步帧要全部可
恢复。**结论：状态必须堆上，机器对象持有。**

###### 6.8.2.6.1 状态集

| 状态 | 做什么 | 是否可能挂起 |
|---|---|---|
| `msPrepare` | `NewTurnCancel` / `ResetTurn` / `RecordMessage(user)` / `DrainJobs` 并入 | 否（纯 CPU/文件） |
| `msInfer` | 装配请求 → `StartPushCompletion`（**立即返回**） | **是（本刀的挂起点）** |
| `msAfterInfer` | `RecordMessage(asst)` / `DeductBudget` / `CollectToolUses` | 否 |
| `msTools` | `DrainSteer`/`DrainJobs`/`AskIfDoomLoop` 决策 + `ExecuteBatch` + `RecordMessage(tool)` | 否（工具执行**该**占 worker，天然阻塞） |
| `msDone` | 收尾状态迁移、释放在飞占位 | 否 |

`msInfer` 之后立刻走 `msAfterInfer`，**每个推理轮只挂起一次**（依据 6.8.2.4：
turn 是流结束后一次性 fold）。

###### 6.8.2.6.2 挂起与恢复

```
TurnTaskProc（turn 池 worker）
  └─ Rt.RunTurnMachine(Msg)
       ├─ Step() → mrSuspend   ⇒ 立刻返回，**worker 归还池**（本刀的收益）
       └─ …

OnStreamEnd（泵线程，已存在的 K70 缝）
  └─ Loop.PostRef(continuation)   ⇒ 回投到 TAsyncLoop
       └─ continuation → Rt.RunTurnMachine.Resume()
```

- 恢复走 `TAsyncLoop.PostRef`（匿名方法由 core 管生命周期，不需手工 Retain）。
- **续跑用哪个池**：恢复片（`msAfterInfer`/`msTools`）是短 CPU 段，走
  `TAsyncLoop`；首段与工具执行仍走 turn 池。两者分工在 CONTRACT 里冻结。
- 幂等：`Resume` 必须能安全地在已 `msDone` 后被调用（直接返回），防止
  `OnStreamEnd` 与取消竞态导致双收尾。

###### 6.8.2.6.3 冻结的错误 / 取消 / 重试语义

这一节是**先冻结的部分**，实现不得改动其语义：

| 事件 | 冻结行为 | 复用（**逐字调用，不重写**） |
|---|---|---|
| 流正常结束 | `FoldStreamDeltas` 成功 → `msAfterInfer` | `FoldStreamDeltas` |
| 流头后中断 | 判 `StreamDeltasTransportBroken`；`ShouldRetryFold` 决定重发或 `SetFailed` + `raise ERuntimeError`（**半截内容绝不静默定稿、绝不重复上屏**） | `RetryMgr.ShouldRetryFold` / `StreamDeltasTransportBroken` |
| 重试退避 | `EmitStreamRetry` 出延迟 → `WaitForRetry(AsyncTurnCancel(...), DelayMs)`（**取消感知退避可即时打断**）。机器在此**保持挂起**，由一个 `ScheduleRef` 定时器唤醒——不占 worker | `RetryMgr.EmitStreamRetry` / `WaitForRetry` |
| 预算化自动压缩 | 首轮/重推理同入口；否决或失败继续未压缩 | `CompactionAutoDue` / `CompactionSucceedAuto` |
| provider 错误 | `ELLMError` 重试循环与延迟语义**整段搬进机器**，逐字复用 | `ELLMError` / `RetryMgr` |
| 取消 | 每轮边界 + 每个挂起点检查 `StateMgr.TurnCancel.Token.IsCancelled`；取消即 `SetStateByEnum(8/asCancelled)`，**不重试不退避** | `StateMgr` / `AsyncTurnCancel` |
| 流式上屏 | `ObserveDelta` 在**泵线程**直推呈现层（缝已在做），机器不参与 | — |
| 异常出口 | 机器内部 `try/except` 兜底：非 core 系异常也要给客户端 `-32603`（否则静默挂死，且非 core 系异常会杀死池 worker） | `RunTurnAsync` 现有兜底 |

**新增不变量**：`msInfer` 挂起期间，`TurnCancel` 若被置位，恢复时**第一件事**
就是查标志并走取消分支（不得先 fold 再查）。

###### 6.8.2.6.4 持久化什么

`TTurnRunner.Run` 现在有 14 个局部量跨挂起点存活，机器必须逐个持有：
`Tools` / `Msgs` / `Asst` / `Deltas` / `ThinkMsList` / `ToolCalls` / `Round` /
`Parts` / `ToolMsg` / `HookStop` / `SteerDrained` / `SteerMsg` /
`JobsDrained` / `JobMsg`，外加两个机器自有的：

- `FMsgSite: TInferSite`（`isFirst` / `isSteer` / `isJobs` / `isRound`）——
  4 个推理调用点的后续行为不同（steer/jobs 分支会 `Continue` 回轮首，
  round 分支会 `Inc(Round)`），必须显式记站点，不能靠调用栈隐式表达；
- `FAttempt: Integer`（折叠重试计数）。

`TTurnRunner.Run` **原样保留**给另外 4 处调用方（`runtime.ops` /
`subagent` / `compact` / `hosts`）——它们继续走同步路径，零行为变化。

###### 6.8.2.6.5 验收判据（门测已经就位）

##### §6.8.2.6.7 落地状态（2026-09-27 更新，如实记账）

**已落地（编译过 + 门禁绿）**

- `TRequestMachine`（`code888.runtime.request`）：7 相状态机
  `rqOuter/rqBuild/rqStream/rqFold/rqOuterWait/rqInnerWait/rqEnd`，
  同步与异步两条驱动路共用**同一份**累积（`TDeltaAccum`）与**同一份**
  重试/压缩/折叠判定。**引用计数 + 驱动互斥**（`FRefs`/`FRefMut`/
  `FDriveMut`）：注册推送时留一票给续跑，续跑结束归还；`Drive` 与
  `OnWake` 互斥。
- `TTurnMachine`（`code888.runtime.turn`）：5 相堆上状态机
  `tmPrepare/tmInfer/tmAfterInfer/tmTools/tmDone`，14 个原局部量上堆
  + 4 个推理站点 + 提前收尾标志。`TTurnRunner.Run` 是它的**同步驱动**
  （泵面 nil ⇒ 永不挂起），所以 turn 编排只有一份实现，另外 4 处调用方
  语义逐字不变。
- `ILLMCompletionPush` 推送面、daemon 侧 `TPoolPump` 适配、续跑池的
  **关停次序硬约束**（必须最后关：core `TThreadPool.Shutdown` 会把队列里
  未派发的任务**静默丢弃**，挂在流上的 turn 等的正是一个续跑任务）。
- 测缝修正：`TFakeProvider` 的模拟延迟从 `ChatCompletion` 挪到
  `NextDelta`。旧版形状是**反的**——真实适配器（`ChatCompletionOpts`）建流
  只等到响应头（RoundTrip 在 feeder 线程上），整段模型响应都发生在
  `TLSSECompletion.NextDelta` 的 `FReader.Read`。旧 fake 把延迟堆在建流那一
  瞬、流本身零耗时，于是 C9 量到的排队来自错误的缝：K70 推送缝即使完全落地
  那个读数也不会动。**不修这一条，后面所有的数都是白测。**

**已放行：agent 层交接（`SetAsyncTurnEnabled` 默认 `true`）**

装配链全部落地并端到端跑通（`RunTurnMachine` 过 queue 端口 → cluster →
turn 机器挂起 → `OnStreamEnd` 回投 → 续跑回 turn 池 → 收尾钩子归还
gate/响应/在飞占位）。`tests/server/test_daemon.lpr` **31 passed / 0 failed**，
C6（`turn not starve dispatch`）与 C9（`turn threads bounded by pool`）同时绿。

**上一轮「异步路把关停卡住」的结论是误判，已作废。** 当时的观测
（主线程停在 `TThreadPool.Shutdown` 的无超时 join、worker 停在
`platform_poller_wait`）是真的，但归因错了：那条挂死是**门自己**造的
——C6/C9 的 `control/shutdown` 原本写在用例主体里，任一断言转红就跳过它，
而 accept 循环**只认那条 RPC**，不发它就必然挂死；把「红」变成「400s 超时」。
把关停移进 `finally`（未收束就保活该池）之后，异步路在 C6 下干净转红而
不是挂死——**异步路从来没卡过关停**。另外 C6 里那条
`S2.PoolPending >= 1` 断言本身就是同步路行为的编码（turn 堵满池），
异步路必然不成立。两条都修掉之后放行。

**放行这一刀修掉的真缺陷（都已进代码，按发现顺序）**

1. **turn 机器挂起不回话**：`DoInfer` 原来是普通过程，`FInfer.Drive(FPump)`
   返回 `roSuspend` 就 `Exit`。但 `StepBody` 是
   `repeat … until Flow <> sfContinue`，`Flow` 每圈重置成 `sfContinue`，
   于是**立刻再转一圈回到 `DoInfer`**——这时的 `FInfer` 非 nil、折叠尚未
   就绪，下面的 `TakeResult` 把「还没跑完」当成「这轮推理失败」，turn 当场
   以 `asFailed` 收尾。症状极具迷惑性：turn **1ms** 就完成、泵任务还在睡
   400ms、工具调用全丢。修法与 `TRequestMachine` 同纪律：相内一律用
   `AFlow` 回话，挂起回 `sfSuspend`。
2. **累积器的所有权错了**（最隐蔽的一个）：`TRequestMachine.FAcc` 原来是
   **裸类指针**，`TDeltaAccum` 唯一的引用在泵那边（`A^.Sink`）。泵任务收工
   时 `A^.Sink := nil` 放掉的就是那**最后一份**，累积器当场析构；紧跟着
   回投的续跑在**已析构对象**上跑 `Seal`（截断数组）+ `DoFold`（读数组）。
   症状：写的时候 `kind=5`，读的时候是 `0`；数组长度被清成 0，而
   `FN`/`FCap` 还留着旧值——因为只有动态数组字段会被析构清零，整数字段不会。
   折叠遂报 `missing message_end`，实测 24/24 必现。
   修法见字段处的注：**成对**持有（`FAccRef` 持引用 + `FAcc` 裸视图），
   少一个都不行——只持引用则各相调不到具体方法；只放引用而用
   `TDeltaAccum(接口变量)` 硬转类则更糟：`TDeltaAccum` 经
   `TInterfacedObject` **先**实现 `IInterface`，接口引用带 VMT 槽偏移，
   硬转类不回退偏移，拿到的是错位指针（实测 `test_compact` 的压缩摘要腿
   立刻访问违规）。方向只能是**类 → 接口**，让 FPC 做偏移换算。
3. **收尾钩子响过就没事了吗**：相里 raise 逃到驱动方时（`TurnMachineTask`），
   异常裸奔进 core 池，收尾钩子永不触发 ⇒ gate 不归还、在飞占位不释放 ⇒
   `Server.Destroy` 在等归零处**无限等**（实测整个门测套件挂死到超时）。
   修法：三个驱动方各自 `try/except` 兜住，交 `StopNow` 照常收尾，异常
   文本留在 `LastError`。
4. **`StopNow` 的幂等范围不够**：原来只对钩子幂等（`FOnDone := nil`），
   owner 票照旧还。于是第 3 条的 except 兜底在 `Drive` 已走到 `DoFinish`
   收过尾之后又调一次，票数穿到 −1 ⇒ `Free` 两次 ⇒
   `TMutex.Destroy failed: BUSY`（实测 C6 里必现的一条池任务异常）。
   修法：幂等覆盖 owner 票（用 `FRefMut` 判 `FFinished`，先到者发钩子与票）。
5. **跨内层重试不清累积**：`FAcc.Reset` 原先只在 `DoOuter`（外层轮首）做。
   内层重试（provider 在 `rqStream` 之前报错 → `rqInnerWait` → 回
   `rqBuild`）不清，上一轮的 `FEnded` 留在 True，下一轮 `rqStream` 直接
   走「恢复」分支，折叠的是**上一轮的陈旧增量**。修法：一次尝试 ↔ 一个
   completion ↔ 一份干净的累积，故 `Reset` 挪到 `DoBuild`。
6. **同单元的裸类指针泄漏**（顺手）：`DrainCompletionObserved` 的局部累积
   `Acc := TDeltaAccum.Create(…)` 是裸类指针，`finally Acc := nil` 并不放
   引用——每次排空泄漏一个。改为成对持有（同第 2 条的形状）。

**负例实测（证明稳态断言不是摆设）**

把 `MAX_SUSTAINED` 从 `POOL_CAP`(=8) 压到 **0**（真实读数 1–2）重跑：

```
x turn threads bounded by pool (C9) (2.72s)
  tier A turn pool has no sustained backlog while turns wait on the model (sustained=1 <= 0)
30 passed, 1 failed, 0 skipped        ← 干净转红，且套件继续跑完
```

**本轮新负例**：`SetAsyncTurnEnabled(False)`（退回同步路）重跑：

```
x turn threads bounded by pool (C9) (6.09s)
  tier A turn pool has no sustained backlog while turns wait on the model (sustained=32 <= 8)
30 passed, 1 failed, 0 skipped        ← 干净转红，且套件继续跑完
```

新加的稳态持平与续跑层接活断言同样咬合——同步路下稳态积压直接涨到 32，
远超容差。

**此前两次「负例没转红」不是环境问题，是门自己的缺陷**：C6/C9 的
`control/shutdown` 原本写在用例主体里，任一断言转红都会跳过它，而 accept
循环**只认那条 RPC** —— 不发它，帧退出时 `Ctl` 的无超时 join 永不返回，
表现为「400s 门限超时」而非红。关停已移进 `finally`（未收束就保活该池），
门这才**能红**。C6 同款加固一并做了。

**C9 现状：排队已与 N 解耦**

放行前（turn 整段占 worker 等模型输出）：

| N | PoolStarted | PoolPending |
|---|---|---|
| 64 | 8 | 64 |
| 128 | 8 | ≈128（逐次 127–128） |

放行后（turn 在流上挂起、worker 当场归还）：

| N | PoolStarted | PoolPending（峰值） | Sustained | AsyncStarted | AsyncPending |
|---|---|---|---|---|---|
| 64 | 8 | 2 | 1–2 | 8 | 64 |
| 128 | 8 | 1 | 1 | 8 | 128 |

本轮收紧后复测（读数一致，稳态进一步归零）：

| 64 | 8 | 0–4 | 0 | 8 | 64 |
| 128 | 8 | 1 | 0–1 | 8 | 128 |

`PoolStarted` 两档持平（8==8，容差 1）；`PoolPending` 不再随 N 放大；
「等模型输出」整段搬到了续跑/泵层（`AsyncPending` 仍等于 N——那是 N 个真实
并发的请求在等，**本来就该是 N**，不是缺陷）；续跑池的 worker 数两档持平
（8==8，上界是 POOL_CAP=8，K79 后泵池调用期定宽）。

`tests/server/test_daemon.lpr` 的 C9 是**两档并发**门（`TIER_A=64` /
`TIER_B=128`，差一倍；档位从 128/256 降到 64/128 的原因见 server CONTRACT
§3.2 C9 行——384 条连接在共享机上会间歇性挂死 accept 循环，192 条是稳定规模），
本刀把判据从「现状上界」改成**按池规模给**的真判据：

1. `PoolStarted` 两档**持平**（容差 1），且两档都 `<= MAX_STARTED`——
   `MAX_STARTED` 由 16（池上限 + 余量）收紧到 **8 = `POOL_CAP`**（worker 只增不减，
   采样不会偶发多出一条，不留余量）；
2. **稳态积压**（半程之后采样，见 `RunTier`）`<= MAX_SUSTAINED = POOL_CAP`，
   另加一条 `SustB < TIER_B div 4` 卡「不与 N 成正比」——**不为 0**：一轮 turn
   收工时它的续跑段要投回 turn 池，同一时刻另一条 turn 的首段可能正占着
   worker，队列里出现 1 个是正常波形（两档实测都读到 1–2）。要卡死的是
   「turn 池成了等模型输出的寄存处」，那会让稳态积压逼近 N。
   本轮追加两档**持平**（`MAX_SUSTAINED_DRIFT=POOL_CAP=8`，F1 后等位交出计入稳态读数，64 档读 8 属新形状正常波形，
   采样粒度与收尾竞态会让它差 1；回归到同步路则直接涨到 N−8，远超容差）——
   只设上限不设持平，等于允许「A 档 0、B 档 8」这种随 N 爬升蒙混过关；
3. **续跑/泵层实际接活**（本轮新增）：每档 `AsyncStarted > 0`（若有人把默认
   关回去，两档同为 0，持平断言照样过，故必须先断言大于 0），再断言两档
   持平（`MAX_ASYNC_DRIFT=4`，实测两档恒 8，K79 后泵池定宽 8）。`AsyncPending`
   **不断言持平**：它是 N 个真实并发请求在等，本就该等于 N（64→128），
   断言持平等于把正确的事判错，只打印；
4. 到达**瞬态**峰值（20ms 粒度采样）只打印不断言：突发到达的瞬间队列里就是
   N−8 个，这是构造事实而非缺陷，量级随机器负载漂移（同一份代码实测 1–41），
   拿它当判据等于做一条会随机红的门；
5. 关停活性门（单次 shutdown 有界收束）保持不变。

原先的 `MAX_PENDING = TIER_B` 已删除：那是**把现状当目标**，N 一改判据就跟着松。


### 6.9 悬垂副本：`Move` 位拷贝托管记录（2026-09-27 K74 放行时暴露，**本仓已修**）

**这段记的是一次判断失误的更正。** 最初的现象是 `test-provider` 与
`test-phase1` 在干净构建下崩：

```
MakeGitRepo (test_provider.lpr:3284) → InitRepository (…git.native.manager:159)
  → GitInitDefaultBranchName (…:305) → GlobalConfigValue (…:256)
  → GitParseConfig (…git.native.config:303) → UnescapeValue (…config:140)
  → fpc_ansistr_setlength → GetMem → SysGetMem   ← EAccessViolation
```

崩点全在 core 的 git 配置解析里，离本刀的改动十万八千里，于是第一反应是
「core 侧布局敏感的内存缺陷」：给 `TRequestMachine` 加一个持有引用的字段
（`test_provider` 全程不构造请求机器，纯代码扰动）就能 3/3 复现，加裸
`Pointer` 占位则不复现，`rm -rf build/lib` 全量重建后仍复现，valgrind 抓到
FPC 堆的 `PFREEVARCHUNK` 往 `0xb5` 写。据此还开了 core worktree、写了反哺
候选——**方向错了。**

**把范围收窄到最小复现才看清**：`--filter` 的逗号列表可以二分测试，
留一法定位到**必要条件只有 `Runtime + OpenAI mock stream` 一个测试**
（两测试即可复现：`Runtime + OpenAI mock stream` + `Scan git repo config status`，
本刀前的版本 3/3 不崩、本刀 5/5 崩）。而那个测试干的正是
`Rt.RunTurnText('hello')`——**全量同步 turn，走的就是本刀改的那条路径**。
所以这不是 core 的既有缺陷，是本刀自己踩的。

**真根因**：`TRequestMachine.FAcc` 原本是**裸类指针**，累积器唯一的引用在泵
那边；泵收工时 `A^.Sink := nil` 放掉的就是最后一份，累积器当场析构，续跑在
**已析构对象**上 `Seal`+`Fold`（写时 `kind=5` 读时 `0`、数组长度被清 0 而
`FN`/`FCap` 留旧值——只有动态数组字段会被析构清零，整数字段不会，折叠遂报
`missing message_end`，24/24 必现）。修法是让机器**自持**引用。

**而自持之后，"原来一直在泄漏"这件事才显出它的代价**：
`TakeResult` 把累积器的增量数组交出去时用的是

```pascal
SetLength(ADeltas, Length(FAcc.Deltas));
Move(FAcc.Deltas[0], ADeltas[0], Length(ADeltas) * SizeOf(TStreamDelta));
```

`TStreamDelta` 里有 **6 个 string**（外加 `ToolInput`）。`Move` 是**位拷贝，
不增引用计数**——`ADeltas` 与 `FAcc.Deltas` 共享同一批字符串缓冲区。此前
累积器**一直泄漏**（没人放它那一份引用），数组从不析构，副本也就「一直没
出事」；自持之后机器释放时累积器真的析构，字符串随之释放，`ADeltas` 当场
变成野指针。之后任何一次字符串分配都可能踩到它，崩点取决于**谁下一个要分配**
——恰好是 core 的 git 配置解析。

**修法**：逐条赋值，让编译器生成的引用计数生效
（`CopyDeltaArray`，两处 `Move` 都换掉：`TakeResult` 与
`DrainCompletionObserved`）。全仓扫过一遍，其余 `Move` 都在拷 `Char` 字节
或裸字节缓冲区（`fold.pas` / `compact.pas` / `session.core.pas` /
`tools.lsp.pas` / `transport.pas` 等），不涉及引用计数，无需改。

**教训（值得写进规范）**：
1. **「泄漏」会替托管类型的缺陷兜底。** 修好引用计数会引爆此前被泄漏掩盖的
   位拷贝缺陷。引入自持引用、或让任何此前只被持有的对象开始析构时，必须重审
   「谁持有它的内部缓冲」。
2. **崩点离现场越远，越要怀疑不是崩点。** 全程在 core 的 git 代码里，第一
   反射是「core 的锅」；真正该做的是先缩小复现面（这里一个 `--filter` 逗号
   列表就够）。判断失误的代价不只是方向错，还包括为此开错 worktree、写错
   反哺候选。
3. **`test-provider` / `test-phase1` 这类「不跑 turn」的套件并不是绝缘体**：
   `Runtime + OpenAI mock stream` 就跑 turn。

**验证**：两测试最小复现 3/3 不崩；`test_provider` 全套 182/182；
`test_phase1` 166/166。core 侧**无改动**，先前开的 worktree 已清理。

### 6.10 G 轮反哺候选队列（2026-09-30，G0 登记；触发时按 §6.2 开 worktree，串行排队）

| # | 候选 | 消费方 | 状态 |
|---|------|--------|------|
| GQ1 | 全文分词面（TUI 全局搜索复用判断，G17） | `tui.session.nodemodal` 只读 | Y-T3 审计完成（ASCII 回退 + 双侧同 stemming + token 级 df + 真词频真均长；CJK 完整词表缺面排队中，本章只留 `ACjkNgram` 参数位），缺面排队 |
| GQ2 | LSP 符号面（补全 `@`/符号源，G21） | `tui.complete` | 待审计，缺则排队；仓内禁第二套实现 |
| GQ3 | screen-reader / IME 面（G13 无障碍裁决后） | tui 感知层 | 待 G13 书面裁决，缺则排队 |
| GQ4 | 图像多格式面（G13，上限统一后） | `tui.img` 消费侧 | 待审计，缺则排队 |
| GQ5 | `TuiUcsToUtf8` vs `core.text.*` 等价面审计（G15） | `tui.input` | 有则委托，无则立项 |
| EQ1 | 超时杀 grace 新终端（E-series T-E10 tail：`Spawn+WaitGraceful` 重组，`ICommand` 一次性终端无 grace 形） | `tools.exec` 超时/取消路径 | 书面 defer，列队尾 |
| EQ2 | Landlock 纵深（E-series T-E10 tail：fail-closed 保持，mac/win 无替代面） | `tools.exec` 沙箱分支 | 书面 defer，列队尾 |
| EQ3 | CPU 配额内核 Q1（E-series T-E7：`ICommand.CpuQuotaPct` + `spawn_opts.CpuQuotaPct` + `cpu_limit_supported` 门面转发；Win Job 真布防，Linux-cgroup 委托列后继；分支 `task/cpuquota-20261005` 提交 `4141c800b4`，deep 38/38；本仓 T-E9 已消费（窄片尾部 + BuildExecCtx + pre-spawn + ExecRun + doctor 真值 + 引擎一次）；已合流：core main `b1bf60c983`→`4141c800b4` FF，他人脏改动原样保留；已跟进） | `tools.exec` 配额透传 | 已合流已消费（core 跟随口径见 §2.4） |
| EQ4 | OOM 分数分级 Q2（E-series T-E8 收敛：引擎 `set_self_oom_score_adj` + 子 `OomScoreAdj` 面 core 侧已有声明；独立 Q2 worktree 取消，不重复造面；本仓 T-E9 在启动链调引擎保护一次（-200，fail-soft 幂等），子进程分数保持 0=继承） | runtime 启动链引擎保护 | 已消费（D1 收敛） |
| TQ1 | M14-L5-⑤ 复用裁决（T-H，2026-10-07 登记）：引擎永不建影子租户桶（hub 权威 64+32/s；若将来本地准入需要，复用 `nextpas.core.agent` 的 `NewTokenBucketGate`，provider 侧已消费先例 `provider.assemble.pas:397`，不手写第二套）；`relay.audit` O(n) 左移保留（256 有界 + gated5 耗时证据）；本章零 core 改动不开 worktree | server relay 统计面 | 书面冻结，无代码 |
| XQ1 | RSS/cgroup 内存 enforcement 面（X8-series T-X8-4 登记，2026-10-14：cgroup `memory.max` + 输出封顶 + OOM 分数三件套代替 `RLIMIT_AS/RSS` 硬帽；`memory_limit_bytes: UInt64 option` 本地先 admission + 遥测分母；总量账本列后继） | `tools.exec` 内存帽后继 | 排队中（EQ1/EQ2 后，串行；触发时按 §6.2 开 worktree） |
| XQ2 | Job 内存轮询面（X8-series T-X8-4 登记，2026-10-14：Windows Job 内存轮询/kill 语义，Linux cgroup 面同排队；macOS 以 core 门面为准） | `tools.exec` 跨平台内存后继 | 排队中（XQ1 后，串行；触发时按 §6.2 开 worktree） |
| DQ1 | Markdown 围栏 + `IHighlighter` 一站式（E-EDITOR E-T5 登记 2026-10-16：core `widget.markdown` 无 syntax 引用，`widget.syntax` 无 markdown 引用，`TMarkdown` 无 `SetHighlighter` 面；code 日志全是代码块；code888 不得手搓 token 上色） | `tui.editor.highlight` 首屏外升级面 | 待 existence 审计，缺则排队；仓内禁第二套实现 |
| DQ2 | 流式 tail-stick 语义（E-EDITOR E-T5 登记：`TScrollView`/`TVirtualList` 只有手动 `ScrollToBottom`/`EnsureVisible`/`Normalize`，无 stick 状态/API；推理流式狂刷场景） | `tui.editor` + scrollback 跟随 | 待 existence 审计，缺则排队 |
| DQ3 | IME 组合输入 + 宽字符光标边界加固（E-EDITOR E-T5 登记：事件仅 key/mouse/resize/paste/focus，无 composition 面；`GraphemeNext/DisplayWidth` 单源已有） | tui 输入层 | 待 existence 审计，缺则排队 |
| DQ4 | 折叠 / 多光标 / 括号匹配（E-EDITOR E-T5 登记：`TInputEditor` 单 caret 单选区，无 fold/multicursor 面） | `tui.editor` | **多光标/折叠由 `docs/tui/remediation.md` T5.1/T5.2 承接（core 先行）；括号匹配 app 已落 E6-A（CONTRACT §57）**；code888 禁第二套引擎 |
| DQ5 | 可变行高 VirtualList / Markdown 增量解析（E-EDITOR E-T5 登记：provider 单串 + `SetSource` Render 时重解析；大会话先量后定） | scrollback 大文档面 | 未验证项先实测再立项 |
| DQ6 | core 侧新语言高亮器（shell/diff/python/yaml/markdown — E-EDITOR2 T3 登记 2026-10-16：core 现货仅 `TPascal/TJson/TToml`；`lgYaml` 曾借 TOML 引擎，已裁决为错位（`key:` vs `key =` 语义），code888 侧不写第二套 token 上色，上述语言留首屏行级） | `tui.editor.highlight` 升级面（`EditorHighlighterFor`） | **shell/python/yaml 已结清**（R33 core 落地 `88656deb66`：`TShell/TPython/TYamlHighlighter` + `TLineState` 4→24 字节跨行扩展，core 门测 `test_tui_syntax` 79/0/0 + HEAPTRC OK；R35 app 接线：三语言对位 + `test_editor` 跨行腿 heredoc/块标量/三引号 + 语言矩阵腿）。**diff/markdown core 引擎已落地**（R37 core `7fdcbc25d2`，三仓对照后定稿：`TUnifiedDiffHighlighter`（langid `diff`）hunk 在位 `Flags` bit0 行级角色 + 元数据/地标二分 + 冲突标记；`TMarkdownHighlighter`（langid `markdown`）零新词 + 围栏跨行 `Mode/Delim/Aux`；`TTokenKind` append-only +2（`tkAdded`=7/`tkRemoved`=8，`Ord(tkSymbol)`=6 保持）+ facade 255/120 + 双主题补 fg；core 门测 `test_tui_syntax` 94/0/0 + facade 面 15/0/0 + facade-gen 822 refs）。**app 接线已结清**（R38：`lgMarkdown` 词表 + `.md/.markdown/.diff/.patch` 探测臂（`DetectLanguageByTool` 工具名臂，导出围栏回认同步）+ `EditorHighlighterFor` 两臂（`TMarkdownHighlighter`/`TUnifiedDiffHighlighter`）+ core→app 九值映射补 `tkAdded/tkRemoved`（`code888.tui.render.pas` 单点）+ 坐标换算修正（core `TToken.Start` 全族 1-based → app `ByteFrom` 0-based；W1a 起潜伏、diff tint 腿逮住）；app 门测 `test_editor` 38/0/0 + `test_syntax` 12/0/0 + `test_tui_theme` 88/0/0 + `test_render` 31/0/0 + RED 双负控）。markdown 增量解析面仍随 DQ5 观察） |
| DQ7 | **E-EDITOR2 W2a 编辑器热路径 core 地基已落码待合流**（2026-10-17 登记：core worktree 分支 `task/code888-w2a-hotpath-20261016`（基线 `2569a31c68`）**5 提交**未合 core main —— `98bb8bbeca` `CursorRowCol` 单趟走查 + `CleanLineCount` 真干净前缀；`f3a63fbd3f` 新模块 `nextpas.core.text.lineindex`（`LineIndexBuildEditor`/O(改动) `LineIndexSplice`）；`ce74c5c67a` `TSyntaxDoc.ResetDoc` + 短路上界越界读修复；`d350ab6689` `input_editor` 唯一改动漏斗（`TEditorEditSpan`/O(1) `LineCount`/光标行缓存/锚定语法同步）；`b78fb61ea2` 撤销史字节预算（`UNDO_MAX_BYTES=4 MiB` + `UndoBytes` + 槽位主动释放）。app 侧已全量消费（`40668d89` R23 + R24 探针 D7 红→绿 19/19；R25 另消费 core main **既有**模块 `nextpas.core.tui.task`（`13da0da917` 引入、基线 `2569a31c68` 内含）做编辑器保存作业线程——无新反哺项） | `tui.editor` 热路径（`filestate`/`editor.highlight`/`loop`）+ `tui.syntax` + `text.lineindex` + `tui.task` | **已合流已消费**（R32 landing：候选 `landing/code888-w2a-hotpath-20261017` = `d26cca919a` + cherry-pick 任务线 6 提交（`bed9d7f4dc`…`2dfef11529`），landing-check PASS —— focused gate `test_tui_widget_input_editor` 64/0/0 + HEAPTRC OK + build-hygiene pass → **ff `origin/main` `d26cca919a` → `2dfef11529`** + tag `archive/code888-w2a-hotpath-landed-20261017`；主工作区扩大验证 `FULL=1 make test` 67 套件 3219/0/6 + `make test-tui-nested` 27 套件 852/0/0） |

### 6.11 目标 8 T8 连接复用 defer（B 分支，2026-10-04）

> 只写文档，零代码（`docs/remediation.md` 目标 8 章 T8 B 分支）。

- 现货结论（T0 只读确认）：core 有 `http.pool`（`pool.base/intf/pas` 三单元），但 `http.pool.intf` 头注显式禁新消费者（`do not add new IHttpPool consumers without owner review (locked by test_http_source_contracts)`，单 owner 拓扑）——本仓走 B 分支，不自建第二套池。
- 重入条件：core 侧 owner 开放新消费者评审，或某 bench 行出现可量握手热点（同路由复用命中可测）时，另立单模块刀走 A 分支（装配单源持有 + `PoolHit` 计数 + 门测 entry-relative 差值），反哺纪律按 §6.1–§6.3（core 改动先开 worktree）。
- X8 判据冻结（2026-10-14，A-X8-1 口径）：A 分支重入三选一可量门——① core 侧 pool 锁开放评审通过，或 ② 同路由复用命中差值可测（同路由复用 vs 新建：握手/建连耗时差值 + `PoolHit` 计数 + entry-relative 门测），或 ③ 某 bench 行握手热点可量；任一满足即另立单模块刀（装配单源持有），否则 B 分支保持。

### 6.12 E-EDITOR3 core 能力登记与决策书（E3-T10，2026-10-19，docs-only）

> **编号说明**：E3-T10 成文时预计落「§6.10」；落盘时 §6.10/§6.11 已被 G 轮反哺队列与 T8 连接复用 defer 占用，按「纯追加、不改已有行」纪律落 **§6.12**——内容与验收 grep 锚点（`E3-CORE1`/`E3-CORE2`/`E3-DEC`）不变。
> 本轮零 src / 零 scripts / 零 core 改动；全部结论来自只读取证。core 侧两个口径并列：**缺省检出** `/home/dtamade/projects/nextPas/.worktrees/code888-core-main/core` @ `9a1b1a9e25`（`scripts/core-resolve.sh` 选路口径）与 **`origin/main`** @ `e92e82723b`（本地 ref，未 fetch）。审计时间 2026-10-19。
> 评审锚点：`grep -n "E3-CORE1\|E3-CORE2" docs/nextpas-core-bridge.md`；`grep -n "E3-DEC" docs/nextpas-core-bridge.md`。

#### 6.12.1 登记条目 E3-CORE1：`IInputEditor.InsertChar` 放行 `#9`（Tab）

| 要素 | 内容 |
|---|---|
| 能力名 | `nextpas.core.tui.widget.input_editor.IInputEditor.InsertChar(Cp)` 的 Tab（`#9`）白名单放行 |
| core 现状 | **缺口（上游 `origin/main` 仍拒）**。命令：`grep -n 'Cp = 10\|Cp < 32' src/nextpas.core.tui.widget.input_editor.pas` → `1180: if Cp = 10 then begin InsertNewline; Exit; end;`、`1181: if Cp < 32 then Exit;`（缺省检出与 `origin/main` 同形）。在途反哺（并行写者，只读复核）：分支 `task/code888-core-tab-20261019` @ `72457e5983`（审计期间由 `origin/main` 前进至此），`git diff --stat origin/main...task/code888-core-tab-20261019` → `core/src/nextpas.core.tui.widget.input_editor.pas \| 4 +++-`（`if (Cp <> 9) and (Cp < 32) then Exit;`）+ `core/tests/…/test_tui_widget_input_editor.lpr \| 16 +++…`；**未落 `origin/main`**，不满足 §2.4.1 第 1 步 |
| 立项判据 | 门测名 = `tests/nextpas.core.tui/test_tui_widget_input_editor/test_tui_widget_input_editor.lpr: InsertChar Tab whitelist`（在途提交新增 `TestEditorInsertCharTabWhitelist`：插入 `#9` 一字节 / caret +1 / `#7` 仍拒 / Tab 后续插入连续）。**pin 三要素**：① core 合入 `origin/main` 后 `make core-record` 刷新 rev/date；② 缺省检出更新到含该提交的 rev 且 core 门测绿（`scripts/core-resolve.sh` 选路，缺省检出当前落后于 `origin/main`）；③ `scripts/core-required-symbols.txt` 记账——单元行 `unit nextpas.core.tui.widget.input_editor;` 已在 `:118`，本轮为**行为变化**（无新符号），追溯以 ① 的 rev 记录为准 |
| 消费面 | **E3-T1**（键面/缩进；该卡「core 反哺已落 `origin/main` + 登记 + `make check-core` 绿」为开工硬门）。**写者边界**：core worktree `/home/dtamade/projects/nextPas/.worktrees/code888-core-tab-20261019` @ `72457e5983`（`git status --porcelain` 空，清洁）；W3a 开工前按 `sh scripts/worktrees.sh` 复核，合流后复醒门测 |
| 反哺优先级 | P1（E3-T1 关键路径前置；core 槽位按 X3 W0 起跑，AGENTS.md §7） |

#### 6.12.2 登记条目 E3-CORE2：多光标 + 代码折叠内核面

| 要素 | 内容 |
|---|---|
| 能力名 | `IInputEditor` 多光标（multi-caret）与代码折叠（fold）内核面（F12 core 子项 / DQ4） |
| core 现状 | **缺口（零命中）**。命令：`grep -n 'MultiCaret\|AddCaret\|MultiCursor\|FoldRange\|Folded\|FoldToggle' src/nextpas.core.tui.widget.input_editor.pas` → **零命中（命令 + 空输出）**。正向形状（单点）：`FCurByte: Integer`（`:145`，单 caret）、`SetCaret(AOffset: Integer)`（`:209`）、`SelectionRange(out SelStart, SelEnd)`（`:192`）、`CollapseSelectionToStart/End`（`:193-194`，选区收缩，**非**代码折叠）；无多插入点、无折叠区间/可见行映射面 |
| 立项判据 | 门测名 = `tests/nextpas.core.tui/test_tui_widget_input_editor/test_tui_widget_input_editor.lpr` 新增 `TestEditorMultiCaretEdit`（两 caret 同步插入 + 单撤销步）与 `TestEditorFoldToggle`（折叠区间求值 + 展开还原 + 可见行映射；落定名以 core 侧为准）。**pin 三要素**：① `make core-record` 刷新 rev/date；② core 落定门测绿 + `scripts/core-required-symbols.txt` 追加新公开符号（如 `AddCaret`，落定名以 core 侧为准）；③ 本仓 `TestE3ReentryMultiCaret` 在 `CODE888_TEST_CORE_MULTICARET` 在场放行 |
| 消费面 | **2026-11-01 起由 `docs/tui/remediation.md` T5.1/T5.2 承接**；旧「登记不落码」SUPERSEDED。到达后由 `tui.editor` 升级面消费，app 禁第二套引擎（DQ4）。**2026-12-06 T5.1 落地**：core `text.selection`（有序不重叠半开字节区间 + 主选区 + 替换/删除计划）+ `IInputEditor` `BeginBatch/EndBatch/RollbackBatch/InBatch`、`SetLastTag/LastUndoTag` 已落；`IInputEditor` 仍单 caret 渲染，多光标集合由 app `editor.multi`/`editor.multictl` 管理，不在 core 复制第二套渲染 |
| 反哺优先级 | P2（排队位：DQ1 → DQ2/DQ3 → 本项；三仓对照后立项）。**2026-12-06 T5.2 落地**：core `text.fold` 行区间/投影/sticky/adjust 已落；折叠标记/键/持久化在 app，不在 core 复制页面语义 |

#### 6.12.3 附表：F14②（markdown 围栏内嵌语言委托）四要素补齐

> 主源 = §6.10 DQ1；本条**不另立 ID、不重复登记**，只补齐 E3-T10 要求的四要素审计。

| 要素 | 内容 |
|---|---|
| 能力名 | markdown 围栏内嵌子语言委托面（`widget.markdown` 消费 `widget.syntax` 子高亮器） |
| core 现状 | **缺口（零命中）**。命令 `grep -n 'syntax\|Highlighter' src/nextpas.core.tui.widget.markdown.pas` → **零命中（命令 + 空输出）**；`widget.syntax.pas` 只有自带 `TMarkdownHighlighter`（`:124`）行级近似，无「围栏 → 子语言高亮器」委托 |
| 立项判据 | 门测名 = core `test_tui_widget_markdown` 新增 `TestFenceDelegatesToSubHighlighter`（围栏内 `rust` 块 token 序列 == 直接 `widget.syntax` 同源输出）；pin 三要素同 §6.12.2 |
| 消费面 | E3-T8①（本轮只做围栏行语言名可见化，`DetectFenceLanguage` 单源）；委托面到达后由 `tui.editor.highlight` 升级面消费 |
| 反哺优先级 | P2（队列 = DQ1） |

#### 6.12.4 词表粒度决策书（F17，`E3-DEC-F17`）

**现状（两端单源计数）**：core `TTokenKind` 9 值（`nextpas.core.tui.widget.syntax.pas:19`：`tkNormal/tkKeyword/tkString/tkComment/tkNumber/tkDirective/tkSymbol/tkAdded/tkRemoved`）；app `TTuiTokenKind` 9 值（`src/code888.tui.syntax.pas:29`：`tkText/tkKeyword/tkString/tkComment/tkNumber/tkType/tkOperator/tkAdded/tkRemoved`）；core→app 映射单点 = `src/code888.tui.render.pas:377-419`（`tkNormal→tkText`、`tkSymbol→tkOperator`、`tkDirective→tkType`，其余 1:1）。`tkFunction`/`tkParameter` **两端都不存在**。

**三仓 scope→style 对照（只读 grep 证据）**：

| 仓 | 机制 | 证据（grep + 行号） | 粒度结论 |
|---|---|---|---|
| codex | TextMate scope 树（syntect + `two_face` 主题）；代码只按 scope 名取色 | `codex-rs/tui/src/render/highlight.rs:360` `foreground_style_for_scopes(scope_names)`；调用点 `markdown_render.rs:1448` `&["entity.name.type","support.type","variable"]`、`analytics/activity_chart.rs:115` `&["constant.numeric","constant"]`、`:120` `&["comment"]`、`markdown_render/mermaid.rs:63-68`；diff 背景查 `markup.inserted/deleted`（`highlight.rs:328-347`） | 无固定枚举；scope 由 `.tmTheme` 决定，样式 = 主题 selector 查表 |
| opencode | 显式 scope→style 规则表（opentui `SyntaxStyle.fromTheme`） | `packages/theme/src/tui/syntax.ts:5`；50 条 `rule(`、98 个 capture 串；`:28` `["keyword.function","function.method"]→syntax.function`；`:33` `["variable","variable.parameter","function.method.call","function.call","property","parameter","field"]→syntax.variable`；语义槽 9 值 = `packages/theme/src/tui/schema.ts:128-138` | scope 细节在规则表归并到 9 个语义槽（有 `function`/`variable` 槽，**无独立 `parameter` 槽**） |
| grok-build | TextMate scope 树（syntect + `.tmTheme` 资产），无自建词表 | `crates/codegen/xai-grok-markdown/src/syntax.rs:24-38` `Syntect::new(theme_bytes)` + `highlight_lines_by_file_path`；主题资产 `assets/tokyo-night.tmTheme` 114 个 `<key>scope</key>` selector（含 `:397 entity.name.function`、`:408 variable.parameter`）；渲染只产出 `(SyntectStyle, text)` 段（`open_code_highlighter.rs:47`） | 无固定枚举；scope 由主题 selector 决定 |

**append-only 扩词收益-改动量表（估算口径：`grep -c` 实测基数 + 逐语言产词启发式）**：

| 新 kind | 产出行数（core + app 估算） | 消费点清单 | 风险 |
|---|---|---|---|
| `tkFunction` | core ≈60–100（enum 1 + `Styles`/`StyleFor` 2 + 3 语言产词启发式 ≈30–45 + core 门测 ≈40）；app ≈25–40（enum 1 + 映射 1 臂 + 主题填充 + 门测） | core：`widget.syntax.pas:19/175/593` + 118 处 `Emit`/`AddToken` 产词点（Pascal/Python/shell 需新增函数名判定）+ facade `nextpas.core.tui.full.pas:321`；app：`code888.tui.syntax.pas:29`、`render.pas:377-419`、`theme.pas:69` + 75 处 `SyntaxPalette[tk*]` 填充（`tkKeyword` 12 处）、`tests/tui/{test_syntax,test_render,test_tui_theme,test_editor}.lpr` | ① core 无 AST/scope 树（按行词法器），「函数定义 vs 调用 vs 方法」只能启发式 → 与三家口径分叉、双源风险；② 首屏行级回落面与新值并存 → 同一文件「升级面有色、首屏无色」的可见跳变；③ 除序号 append-only 外任何插入都会打乱 `array[TTokenKind]` 下标 |
| `tkParameter` | core ≈40–80（形参位判定 3 语言 + 门测）；app ≈25–40（同上） | 同上（不新增消费面） | ① 形参 vs 局部变量 vs 调用实参边界模糊，单独做收益低；② 与 `tkFunction` 不同批做则语义不自洽（对照：opencode 把形参归并进 `variable` 槽而非独立槽） |
| `tkProperty`/变量细分（合议项） | core ≈50–90；app ≈25–40 | 同上 | 与 `tkParameter` 语义重叠；三仓只有 opencode 显式 `property`/`field` 规则且仍归并到 `variable` 槽 → 收益最弱 |

**结论行（`E3-DEC-F17`）**：**不做（条件做）**。理由：三家对照均以「语法/主题引擎的 scope 树」为真源（codex/grok-build 委托 syntect + `.tmTheme`，opencode 用 50 条规则把 98 个 capture 归并到 9 个语义槽），core 侧按行词法器、无 scope 树，扩词只能产出启发式且会与三家口径分叉；同时现值 9 个已被 `array[TTokenKind]`（core）与 `SyntaxPalette`（app）下标钉住，填充面广（core 118 处产词点、app 75 处填充、4 套门测），收益/改动比不成立。**到达条件（三者齐才立项）**：① E3-T8 属性层（`TTuiSyntaxStyle`）落地并稳定；② 出现 ≥2 个真实消费方需要区分函数名/形参（如 gutter 语义标记、查找命中分级、补全预览）；③ core 侧先按三家对照冻结判定规则（函数定义 vs 调用、形参 vs 变量），且新增仅 append-only（禁插入/重排）。在此之前维持 9 值；仅需配色区分时沿用 `tkKeyword`/`tkType`/`tkDirective` 近似口径（`widget.syntax.pas:1356` 既有「不扩 TTokenKind」契约注保持有效）。

#### 6.12.5 F31 自动配对排除登记（`E3-DEC-F31`）

| 项 | 内容 |
|---|---|
| 能力名 | 自动配对（autopair / `InsertPair` / pairchar） |
| core 现状 | **SUPERSEDED（2026-10-31 E6-A 已落 app 侧；见 CONTRACT §57）**。原审计：core `grep` 仅 3 处无关 `InsertPairIntoBuckets`，app 零命中 |
| 排除理由 | ① 与 F2 自动缩进叠加会改变输入语义（缩进 × 配对 × 越过已配对字符三重交互，需先有稳定缩进地基）；② core 无 pairing 契约（无「caret 紧邻已配对字符时跳过/包裹」语义面）；③ 本轮编辑页优先级在 F1/F2/F5 命令面。故**本轮不做落码** |
| 到达条件 | 自动缩进（E3-T1 ②）落地并稳定后重估：回车缩进腿全绿且过一个验收周期无回退 → 再按三仓对照立项（含 skip-over / wrap-selection / 单撤销步三条语义判据） |
| 消费面 | app 已落 E6-A（`EditorAutoPairPlan` / `AutoPairAtCaret`，CONTRACT §57）；core 契约仍缺，但不再阻塞编辑页。旧「登记不落码」SUPERSEDED |
| 反哺优先级 | P2（排除期；触发条件未达） |

#### 6.12.6 消费时序瑕疵裁决：`config.watcher` / `fs.watch`（`E3-DEC-T7`）

**事实（2026-10-19 只读复核，命令与真实输出）**：

```text
$ git -C /home/dtamade/projects/nextPas branch -a --contains 9a1b1a9e25
  code888/core-generic-capabilities
  landing/db-sqlite-advanced-20261018
  landing/tls-selfhold-20261018
  task/code888-core-fsreadlines-20261019
  task/code888-core-tab-20261019
  task/code888-core-ws-fastpath-20261019
  task/code888-t42a-t54a-20261019
  wt-proxy888-followmain
  remotes/origin/main                       ← 9a1b1a9e25 已在 origin/main 血缘内

$ git -C /home/dtamade/projects/nextPas ls-tree origin/main -- \
    core/src/nextpas.core.config.watcher.pas core/src/nextpas.core.fs.watch.pas
100644 blob ec2337cc6f16f45d7e03126d76c00842639bf8b9  core/src/nextpas.core.config.watcher.pas
100644 blob 1d0721dd8a9a6a4824c680b06efba1f6b18a533e  core/src/nextpas.core.fs.watch.pas

$ grep -n 'IFsWatcher\|NewFsWatcher\|Poll' /home/dtamade/projects/nextPas/.worktrees/code888-core-main/core/src/nextpas.core.fs.watch.pas
34:  IFsWatcher = interface
45:    function Poll(out AEvent: TFsWatchEvent; const ATimeout: TDuration): Boolean;
49:function NewFsWatcher: IFsWatcher;

$ sed -n '22p' src/code888.config.pas
  nextpas.core.config.watcher,

$ grep -n 'watcher\|fs.watch' scripts/core-required-symbols.txt
（零命中）
```

**裁决（`E3-DEC-T7`）**：**两者已在 `origin/main`**（本地 ref `e92e82723b`，未 fetch；`9a1b1a9e25` 为其祖先）→ E-EDITOR3 T7 卡「core 面在位但未落 `origin/main`」与 X-B #15 `[未验证]` **更正并结清**；`fs.watch` 首选路线的「落 `origin/main`」前置**已满足，不写回退**。残余瑕疵 = §2.4.1 第 2 步（登记）缺位：`scripts/core-required-symbols.txt` 无两者登记行（命令零命中），而 `src/code888.config.pas:22` 已在消费 `config.watcher` → 门禁对这两条能力失去牙。**动作归属**（本卡 docs-only，不改 scripts/core）：① E3-T7/W3c 落地时补 `nextpas.core.fs.watch` 登记行（单元臂 `unit nextpas.core.fs.watch;` + 符号 `IFsWatcher`/`NewFsWatcher`，第 2 列 rev 取落定提交、advisory）；② config 收口刀补 `unit nextpas.core.config.watcher;` 行；两行到位后 `make check-core` 能力面板逐条绿。**到达前 T7 开工硬门口径不变**（登记行在位 + `make check-core` 绿）。

#### 6.12.7 `SplitCommandLine` 收敛判据留存（`E3-DEC-SPLIT`）

```text
$ grep -n '^implementation\|SplitCommandLine' /home/dtamade/projects/nextPas/.worktrees/code888-core-main/core/src/nextpas.core.process.pas
325:implementation
386:function SplitCommandLine(const S: string): TStringArray;
424:  LOut := TCommand.New(APath).Args(SplitCommandLine(AParams))

$ grep -n 'SplitCommandLine' src/code888.tui.runtimeport.pas
2052:  逐字节对齐 core process.SplitCommandLine 语义）。core 该函数只存在于
2055:function BridgeSplitCommandLine(const S: string): TStringArray;
```

**判据（一句）**：core 的 `SplitCommandLine` 位于 `implementation`（`:325`）之后的实现段、**未导出**（interface 无声明，且全 core `src/` 无第二处同义分词函数）→ app 无法单源消费；桥内 `BridgeSplitCommandLine`（`src/code888.tui.runtimeport.pas:2055`）保持为「已书面留痕的同形最小实现」，**收敛条件** = core 将 `SplitCommandLine` 移入 interface（或提供无 `process` 依赖的纯文本分词 facade）且 tui 域白名单可消费（`scripts/check-modules.sh:349,356` 已允许 `nextpas.core.process` 全局 allow），满足即删桥内副本 + `check-duplication` 加唯一规则；未满足前不得在别处复制第三份。

**本轮取证方式**：以上全部为只读 `grep`/`git` 命令（逐条附输出行）；零 src/scripts/tests 改动；两个后续动作（T1 合流复醒、watcher/`fs.watch` 登记补行）均落在既有任务卡内，不新增任务。

---

### 6.13 T3.4 语言规格表下沉 core（2026-11-05，已 landing）

| 要素 | 内容 |
|---|---|
| 能力 | `nextpas.core.tui.syntax.base`（`TTokenKind`/`TToken`/`PToken`/`TTokenArray`/`TLineState`/`TGetLineFunc`/`IHighlighter`）+ `nextpas.core.tui.langspec`（`TTuiLangId` 16 内容语言、`TTuiLangSpec`、`TuiLangSpec`、`TuiLangIdOfFence/OfExtension/OfShebang/OfFile`、`TuiLangIsKeywordP`、`TTuiLangSpecHighlighter`）+ `tui.widget.syntax.NewLangSpecHighlighter` 工厂 |
| 落点 | core main `e995e31284`（worktree `/home/dtamade/.grok/worktrees/nextpas-core/t34-langspec-20261105`，分支 `task/core-tui-langspec-20261105`，基 main `f1752650e7`；用户授权 ff 合并）；消费检出 `nextPas/.worktrees/code888-core-main` 同步到该 rev |
| 为什么 | 首帧 tokenizer（app `tui.syntax`）与升级面高亮器（core `tui.widget.syntax`）此前各维护一套语言规则，首帧与升级必然漂移；本轮把「语言是什么」收敛为一张表，两阶段只消费表，新增语言只加一行规格。既有 8 语言的逐语言高亮器保留历史怪癖（JSON 键判定/TOML 表头/YAML/shell heredoc/diff/markdown 行级角色），但其关键字表改为读本表（core 128 槽手写 Pascal 关键字表已删除） |
| 检测面 | 围栏别名（含 `c++`/`js`/`ts`/`xml`/`svg`/`git-diff` 由 app 补的既有别名）、扩展名（路径/多点/大小写）、shebang（`/usr/bin/env python3` 与 `#!/bin/bash`）；app 的 `DetectFenceLanguage`/`DetectLanguageByTool` 不再持扩展名或别名表 |
| 对拍 | core 新套件 `test_tui_langspec` 6/6（HEAPTRC OK）；app `test_tui_syntax` 新增 `16-language coverage (T3.4)` + `spec parity with core highlighter (T3.4)`（8 新语言逐 token 的 kind/偏移/长度与 core `IHighlighter` 全等） |
| 记账 | `scripts/core-required-symbols.txt` 已登记两个单元 + 9 个符号（`check-core` capabilities 175 = units 100 + symbols 75，missing 0）；`docs/plans/tui-allowlist.md` 记录 app 侧新增两条 core 边（`code888.tui.syntax → nextpas.core.tui.langspec/widget.syntax`） |
| 后续 | T4.4 注释切换直接读 `TTuiLangSpec.CommentToggleOpen/Close`（表已带该字段）；T5.1 多光标与 T5.2 折叠仍走 core 反哺队列（§6.12.2 E3-CORE2） |

## 7. 双仓协作检查清单

改动涉及 core 边界时，提交前自问：

- [ ] 新代码含 agent 语义吗？有 → 应在 code888  
- [ ] 通用 IO/协议/绑定是否已有 `nextpas.core.*`？有 → 只 `uses`，不复制  
- [ ] 若 core 缺口：是否已记反哺候选，且未在 code888 做完整第二实现？  
- [ ] `module-registry` 与本文 §4 是否仍一致？  
- [ ] focused-gate 的 TC-DEP 是否覆盖「禁止绕过 core」？  
- [ ] 若改了 core：是否在 **nextPas** 侧按 core 规范验证，而不是只在 code888 里「能编过」？  
- [ ] 出站是否走 §4.1 语义通道（`TLLMProvider` / Tool / …），而非新建 code888 HttpClient？  
- [ ] runtime/cli/tui **禁止** `uses nextpas.core.http`；session 落盘 **fs+json+git（K97-K101）+sync**（无 http）？

### 7.1 TC-DEP「禁止绕过 core」交叉表（文档层）

| 模块 | 禁止旁路（gate 锚点） |
|------|------------------------|
| protocol | 无 fs/git/http 业务（TC-DEP-001..002） |
| runtime | 无 **http**/tui 直连（TC-DEP-001..003；D18）；**允许 fs/git/process.sandbox/agent.resilience**（K97-K101 经门面复用） |
| session | 无 http/chdir；落盘 **fs+json+git（K97-K101）+sync**（TC-DEP-001） |
| workspace 父 | 无 libgit2 直链（TC-DEP-001） |
| workspace/git | **只** core.git 系（§4 穷举；TC-DEP-001） |
| workspace/worktree | 不直调 libgit2 FFI（TC-DEP-001） |
| workspace/restore | 只读 `session`/`worktree.store`，不创建树（TC-DEP-001） |
| workspace/permission | 无 libgit2 / 无 IO（TC-DEP-002） |
| tools | 无 chdir；Fetch 实现内 core.http（TC-DEP-001/004） |
| hooks | 无 chdir/http；**允许 session 只读**（THookContext.Session，TC-DEP-001..002） |
| config | 无 LLM HTTP；只 core.toml（TC-DEP-002） |
| provider | 禁平台 HTTP 库；core.http + 装配允许 `http.impl.h1.client` 传输工厂（TC-DEP-005）；无公开 HttpClient |
| tui | 强制 core.tui；无 core.http；git 身份经 `workspace/git` 包装（TC-DEP-001/005） |
| cli | core.process + fs/path/console 只读输出（TC-DEP-003）；无 git/http/Session 写 |
| server | core 仅通用 I/O；经 runtime 池执行（S3/S13），工具面仅 `--tools` 装配（TC-DEP-002..003） |

实现期：上述用例在对应 `tests/focused-gate.md` 中为 **P1 依赖门**；与 registry / 本表冲突时以上游为准并回写 gate。
---

## 8. 相关文档

| 文档 | 说明 |
|------|------|
| [design-conventions.md](./design-conventions.md) | D3 反哺、**D18 出站通道**、D10 TUI、D11 git、五平面、Phase 7 |
| [module-registry.md](./module-registry.md) | 模块允许依赖、truth level |
| [architecture/overview.md](./architecture/overview.md) | 第 5 平面总图 |
| [provider/CONTRACT.md](./provider/CONTRACT.md) | `TLLMProvider` = LLM 通讯门面 |
| 各模块 `CONTRACT.md` | 该模块公开 API 与不变量 |
| `nextPas/core/docs/design-conventions.md` | core 内设计权威 |
| `nextPas/core/AGENTS.md` | core 开工入口 |
| `nextPas/core/docs/http/` | core HTTP 公开面（含 `IHttpClient`） |

---

## 9. 修订规则

- **路径与对照表**变更：改本文 + `module-registry.md`，同一变更集提交。  
- **反哺判定**变更：改本文 + `design-conventions.md` 决策表（若影响 D3 表述），并广播到活跃模块 gate 的 TC-DEP 描述。  
- **出站通道 / D18**变更：改本文 §4.1 + `design-conventions` D18 + `provider/CONTRACT` 通信节，保持三者一致。  
- 模块文档只链到本文；禁止在 14 个模块里维护第二份「core 路径长文」。

---

本文是 code888 与 nextpas.core 之间的**稳定桥接契约**。实现与补丁在触达通用能力时，以本文 + core 侧规范为准。

---

## 10. T-42a / T-54a core 反哺登记（2026-10-19，**未 landing**）

**状态：未 landing，原因：core main 工作树不干净 + T-02 裁决未落地。**
载体：core worktree `/home/dtamade/projects/nextPas/.worktrees/code888-t42a-t54a-20261019`，分支 `task/code888-t42a-t54a-20261019`，基线 `e92e82723b`（core origin/main）；仅在 worktree 内提交，未合并、未推送。按 §2.4 消费时序，**b 段 app 接线须待 landing（落 origin/main + `scripts/core-required-symbols.txt` 登记 + `make check-core` 绿）后启动**。

### 10.1 T-42a：core `AppendBatcher`（追加组提交）

**core 新面**（L2，fs 家族；归属 fs 而非 io：合并 fsync 依赖 `IFile.Sync`(L2)，io→fs 为反向依赖）：

- 单元：`nextpas.core.fs.appendbatcher`（新）；门面 re-export：`nextpas.core.fs`
- 契约：`core/docs/fs/CONTRACT.md` v1.18（§1.1/§1.2、INV-16、§4 线程安全、§5 内存、§6 测试）

```pascal
function NewAppendBatcher(const APath: string;
  const AOptions: TAppendBatcherOptions): IAppendBatcher;
function DefaultAppendBatcherOptions: TAppendBatcherOptions;   // 256 条 / 1000 ms / #10 行分隔
IAppendBatcher = interface
  function Append(const ARecord: string): Boolean;             // True = 本条已 fsync 确认
  function AppendBytes(const ABuf; const ACount: SizeUInt): Boolean;
  procedure Flush;                                             // 整批一次 Write + 单次 fsync
  function FlushIfDue: Boolean;                                // 协作式时间阈值泵
  function TimeUntilDueMs: Int64;
  procedure Close;                                             // Flush + 释放句柄；幂等
  function GetStats: TAppendBatcherStats;                      // Appended/Committed/Pending/FlushCount/SyncCount
end;
```

崩溃语义显式化：「已确认写入」= 已 fsync；`Append=False` 表示仍在内存缓冲、崩溃即丢（不冒充已确认，`Stats.RecordsPending` 可见）。阈值 `MaxRecords`/`MaxIntervalMs`（≤0 = 关闭）、`LineSep`、`InitialCapacity`；文件惰性打开（首次落盘 `fmAppend|fmCreate`）。

**单测/bench 结论**（core 既有 `nextpas.core.test` / `nextpas.core.bench` 框架）：

- 门测 `core/tests/nextpas.core.fs/test_fs_appendbatcher`：**11 passed / 0 failed / 0 skipped**，heaptrc 0 leak（条数阈值、时间阈值、强制 flush、崩溃语义、4 写者并发精确一次、空批/零阈值边界、fsync 合并比、门面转发）
- bench `core/benchmarks/nextpas.core.fs/bench_appendbatcher`（44 核，FPC 3.3.1）：单条追加 **P99 = 668.8 ns**（P50 530.8，1.80M 条/秒，内存缓冲非耐久）；**组提交（64 条/次 fsync）= 20,975 条/秒**；现路径基线（一条一开一写一 fsync 一关）= 315.2 条/秒 → **66.55×**
- 契约门禁 `scripts/fs-contract-check.sh`：49/0/0 全通过；`make hygiene` = pass
- 证据：`build/logs/t42a-appendbatcher-20261019.txt`

**b 段切换点**：`code888.session.core.pas` 的 `EventSyncBatch` / `FlushPendingOutside` / `WriteMetaOutside`（唯一耐久点）；本段未接线。

### 10.2 T-54a：JSON 标量面下沉 core

**判决：扩展既有 `nextpas.core.json` 门面**（不新建单元；明确不在 app 侧新建 `shared.jsonscalar` 扩面）。契约：`core/docs/json/CONTRACT.md` v2.2 §2.3。

```pascal
function TryJsonFieldStr(const AText, AKey: string; out AValue: string): Boolean;   // 文本入口，fail-closed
function TryJsonFieldInt(const AText, AKey: string; out AValue: Int64): Boolean;
function TryJsonFieldBool(const AText, AKey: string; out AValue: Boolean): Boolean;
function JsonIntFieldStrict(const AValue: TJsonValue; const AKey: string;
  ADefault: Int64 = 0): Int64;                                                      // 仅 jnkInt
function TryJsonFieldIntMin(const AObject: TJsonValue; const AKey: string;
  AMin: Int64; out AValue: Int64): Boolean;                                         // 严格 int + 闭区间下界
function JsonFieldIsNull(const AValue: TJsonValue; const AKey: string): Boolean;
```

- 覆盖 app 现状 5 处：`shared.jsonscalar` → `JsonStrField`/`JsonIntFieldStrict`/`JsonBoolField`/`TryJsonFieldStr`；`server.ide.pas GetIntField` → `TryJsonFieldIntMin(...,1,...)`；`tools.mcp.oauth.pas ExtractJsonStr` → `TryJsonFieldStr`；`tools.question.pas GetStr/GetBool`、`tools.patch.pas GetStrField` → 既有 `JsonStrField`/`JsonBoolField`（同语义）。
- **转义单源不在 json 面**：owner 为 `nextpas.core.text.conv.JsonEscape`（实现 `text.escape`；小写 hex、DEL 转义 `\u007f`）。与 app oauth 手写转义的两处字节差异（hex 大小写、DEL）已在门测钉住；语义（解码值）等价。
- **SQL 注入式转义：现状 5 处均无此需求**，core 面不引入。
- `JsonIntField` 宽松语义（int 或 real 截断）保持不动，与 strict 面的区别在门测显式钉住。

**单测结论**：

- 等价性门测 `core/tests/nextpas.core.json/test_json_scalar`：**11 passed / 0 failed / 0 skipped**，heaptrc 0 leak（app 现状实现逐行复刻对照；边界含空串、引号、反斜杠、控制字符、DEL、非 BMP（4 字节 UTF-8）、>100 KiB 超长串、int64 边界/指数/real 数字格式）
- 回归：`test_json_facade` 25/0/0；`test_json_facade_surface` 4/0/0
- 契约门禁 `scripts/json-contract-check.sh`：19/0/0 全通过
- 证据：`build/logs/t54a-jsonscalar-pathverdict-20261019.txt`

### 10.3 路径族逐族判决（复用判决；本轮不实现 app 替换）

判决：`nextpas.core.path` **在位可覆盖全部 5 族**，无需 core 新增原语。逐族：

| # | 族（app 位置） | 现状 | 判决 | core 复用函数 | 备注（b 段替换点） |
|---|----------------|------|------|----------------|--------------------|
| 1 | `tools.search.pas:129 RelPath` | ToSlash + 双归一 + within-root 门 + Copy 数学 | 复用 | `PathToSlash` + `PathNormalize` + `PathWithinRoot` + `PathStripPrefix` | 相等路径现状回退全路径、`PathStripPrefix` 返回 `'.'`——b 段显式处理相等分支保持现状输出 |
| 2 | `tools.flock.pas:235 NormalizePath` | trim + 快径（含 `System.Pos` RTL 直连）+ 全归一 + 循环剥尾斜杠 | 复用 | `PathToSlash` + `PathNormalize` + `ExcludeTrailingPathDelimiter`（=platform trim_sep：去全部尾分隔符、保留根） | 快径为等价短路（须门测钉住输出等于全归一）；替换后 RTL 直连清零；app 循环会把 `C:\` 削成 `C:`，core 语义更正确 |
| 3 | `runtime.hosts.pas:358 ToRel` | 不带归一的字符串前缀判定 + Copy | 复用 | `PathWithinRoot` + `PathStripPrefix` | core 双侧归一（更严）；相等路径现状返回 False，core 返回 `'.'`——b 段映射 |
| 4 | `tui.runtimeport.pas:274/313 TuiPathWithinRoot` | inline 转发 cells | **已复用**（K2.2 完成） | `PathWithinRoot`（经 `CellPathWithinRoot`） | 保留命名转发壳一版本 |
| 5 | `tui.runtimeport.cells.pas:196/775 CellPathWithinRoot` | 一行转发 core | **已复用**（K2.2 完成） | `PathWithinRoot` | — |

结论：路径族的 core 面已在上位（K2.2 已完成 2 族）；剩余 3 族属 b 段替换（含相等分支/Trim 方言显式处理），本段按口径不动 app `src/**`。

### 10.4 未完成项

- 未 landing（原因见节首）；未 merge、未 push。
- app 侧接线（T-42b 耐久点切换、T-54b 五处替换、路径族 1/2/3 替换）均属 b 段，待 landing 后启动。
- 路径族判决为逐族阅读判决（引用 core 在位原语与既有门测），本 lane 未在 app 侧建替换、未跑 app 测试。


### I01a-d2 文件变更执行事实消费面

`tools.filechanges` 用 core.fs.Lstat/Stat/Open、core.io.ReadAllLimited、core.bytes.BytesToString 与 core.text.utf8.UTF8ValidString。读取上限在 reader 层生效，原文不转码；异常 ENotFoundError 区分缺席与不可读，IO 失败只降级显示快照。通用读取/编码均复用 core，agent 文件事实 schema/预算复用 protocol.filechanges。无 core 源码改动；消费符号已登记 core-required-symbols。
