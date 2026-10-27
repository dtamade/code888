# G27 范围裁决书：Q20 九项（写作初稿）

> 状态：写作初稿（纯写作面，零 src 实现）。合拢冻结待 G26 之后，最后由主代理合拢。
> 单源：本文件为 Q20 九项裁决主源，不另起新文档。
> 执行依据：`docs/remediation.md` G27（Q20：marketplace / 遥测 OTEL / 视频 / 语音 / ACP 矩阵 /
> screen-reader / IME / LSP 符号 / Rhai）；模板见 `docs/reference-codebases.md` §2.4；
> 反哺队列见 `docs/nextpas-core-bridge.md` §6.10（GQ1–GQ5）与 `docs/runtime/workflow-script-ruling.md`（K11 / K0b）。
> 对照方法：以 `~/projects/grok-build` 实仓路径为主逐项打开核对；
> `~/projects/codex` 与 `~/projects/opencode` 有对等则比，无则记 N/A 或 [未验证]。
> 本仓现状引用以 G 轮基线事实（remediation 头部）为准，本稿不复测数字。
> status-line 独立 crate、hooks 15 事件、session-search FTS5 三面已分别归 G18 / G24 / G17，
> 本书只收 Q20 九项，不越界。

## 0. 九项一览（结论先行）

| # | 项 | 结论 | 去向 |
|---|----|------|------|
| 1 | marketplace / 策略分发 | 拒绝：不立项，复用 skill + MCP | G28 复核 |
| 2 | 遥测 OTEL 外发 | 拒绝：不立项，本地诊断已覆盖 | G28 复核 |
| 3 | 视频 | 拒绝：不立项，图像面已超三家 | G28 复核 |
| 4 | 语音 | 拒绝：不立项，原生依赖链与单二进制冲突 | G28 复核 |
| 5 | ACP / IDE 嵌入全矩阵 | 兼容核对完成，不新增实现 | G28 复核 |
| 6 | screen-reader | 暂缓：进 core 反哺队列 | GQ3 |
| 7 | IME | 暂缓：进 core 反哺队列 | GQ3 |
| 8 | LSP 符号（补全 @ 符号源） | 暂缓：进 core 反哺队列，仓内禁第二套 | GQ2 |
| 9 | Rhai 脚本面 | 维持 K11 取 C，绑定后继排队 | K0b |

理由分类字典（拒绝项必填其一或多项）：隐私 / 性能 / 范围 / 已有替代。

---

## 1. marketplace / 策略分发

### 1.1 现状

本仓扩展面为 skill 双源发现 + MCP 最小客户端 + hooks 门面，无分发 / 安装 / 版本 / 信任面。
`src/code888.tools.skill.pas:80` 注 marketplace 明确后继；`src/code888.tools.mcp.pas:4` 注不做 marketplace。
TUI 侧 slash 三源注册表（builtin > skill > mcp，256 上限，server CONTRACT §9.1）已冻结。

### 1.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | MarketplaceConfig / MarketplaceSourceType（config/src/types.rs）+ marketplace_add / upgrade / remove CLI 用例 + marketplace_edit.rs：来源类型与增删改面可学 | [未验证] 未在 packages 内定位到对等面 | xai-grok-plugin-marketplace 全栈：catalog.rs / config.rs / git.rs（1039 行）/ index.rs / installer.rs（1482 行）/ install_resolve.rs / matcher.rs / scanner.rs / types.rs（合计约 5937 行）：七面划分与错误单源可学 | 借“最小可装配”思想：skill 发现 + MCP 装配已够用，拒分发全栈 |
| 拒绝 | 全套照搬（含远端源信任、版本升级面） | — | git 直装 + 重型 installer（理由：范围超 TUI 目标；供应链信任面缺审查；千行级维护成本） | 不搬运任何一家分发实现 |
| 旗舰理由 | — | — | — | 单二进制交付 + skill / MCP / hooks 既有扩展面已覆盖“能力可装配”；分发是产品运营面而非通用库能力，无 core 缺口，不开反哺 |

### 1.3 裁决

拒绝。理由分类：范围 + 已有替代（skill 双源发现、MCP 最小客户端、hooks 门控、slash 三源注册表）。
供应链信任（签名 / 来源审核 / 版本钉死）一旦做即须长期运营，不在 TUI 目标内。

### 1.4 去向

不立项；本裁决即去向，复核见 G28。

---

## 2. 遥测 OTEL 外发

### 2.1 现状

本仓明确不做外发遥测。`src/code888.server.diag.pas:150` 注 otel 明确不做；
键 `tui.privacy.telemetry` 无发送实现，已随 T-34 从设置注册表与面板**撤下**
（终态见 `tui.settings.pas` 决策表；本裁决即其去向）。
本地诊断面为 server.diag + G19 doctor 矩阵（`doctor --json` 机读）。

### 2.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | analytics crate 事件 / reducer / facts 面 + otel-trace-websocket（已定位，未深读，细节 [未验证]）：事件分桶与 schema 纪律可学 | [未验证] 未定位到对等面 | 脱敏纪律三件：xai-grok-secrets redact_secrets / redact_user_paths + otel/src/redact_common.rs（redact_owned / redact_to_owned / url_origin / redact_urls_in_text）：先脱敏后外发的纪律可学 | 只借脱敏纪律，不借外发 |
| 拒绝 | analytics 全量事件谱照搬（理由：隐私 + 范围） | — | xai-grok-telemetry 全栈（events 30 余文件 + external / logs / session / spans / process）+ xai-grok-otel（otlp / provider / trace_context）+ xai-mixpanel track 外发（reqwest 直调 api.mixpanel.com，10s 超时）（理由：隐私；默认公网外发与既有 CI 纪律冲突） | 不做任何外发通道 |
| 旗舰理由 | — | — | — | 本地可机读诊断（server.diag + doctor --json + G19 矩阵）已覆盖排障；脱敏单源已在 bridge §6.6 提案（nextpas.core.text.redact）；外发本身不是通用库能力，不开反哺 |

### 2.3 裁决

拒绝。理由分类：隐私 + 范围。本地诊断为正式替代面，外发通道永不默认开启。

### 2.4 去向

不立项；本地诊断走 G19；本裁决复核见 G28。

---

## 3. 视频

### 3.1 现状

本仓为 image only。`src/code888.tools.media.pas:50,90` 注 voice kind 不走本入口且 voice 管线为后继；
`src/code888.tools.assemble.pas:323,332` 注 image only（voice is a successor）。
图像面已超三家：kitty f=100 直传 + 半块像素降级 + 粘贴三路由（刀 23 / 54–60）。
video overlay 已在 plans/tui-image-overlay.md §11 作 NO-GO 归档（无媒体源 + 无编码器）。

### 3.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | N/A（未定位到对等面，[未验证]） | N/A（未定位到对等面，[未验证]） | pager-render/render/video_overlay.rs 弹窗几何（90% 居中 / 圆角边框 / 标题 W×H / 底边进度条）+ VideoViewerState 几何思想：只学几何，不搬播放器 | 几何思想已够（图像 overlay 同源），播放管线不取 |
| 拒绝 | — | — | 视频播放管线（理由：范围——无媒体源；性能——解码与帧泵成本；已有替代——图像面 + NO-GO 归档） | 不新增视频面 |
| 旗舰理由 | — | — | — | kitty 图像 + 半块像素降级已超三家（grok non-kitty 直接文本回退）；编解码缺面走 GQ4 图像多格式队列，视频播放本身不进队列 |

### 3.3 裁决

拒绝。理由分类：范围 + 性能 + 已有替代（图像面）。

### 3.4 去向

不立项；本裁决复核见 G28。

---

## 4. 语音

### 4.1 现状

本仓语音为明确后继，零实现。tools.media 网关侧已拒 voice kind；
assemble 侧 image only（voice is a successor）。

### 4.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | voice-host 失败关闭纪律（hello / buildCommit / ready 握手，128KiB 帧帽，超限静默退；README 实读）：握手与配额纪律可学 | tui/src/audio.ts（Audio.create + loadSoundFile + play）：提示音播放面，非语音采集，可比性低，仅记 N/A 偏弱对等 | xai-grok-voice 全栈（audio / auth / config / pipeline / probe / stt）+ pager/src/voice 装配：PttPress / PttRelease / Shutdown 三态与 toggle + PTT 双形态（/voice、Ctrl+Shift+M、F12）交互语义可学 | 只学交互语义与失败关闭纪律，不搬采集链 |
| 拒绝 | GStreamer / Opus / ALSA-CoreAudio-WASAPI / CMake + C 编译器链（理由：单二进制交付冲突；隐私 mic 常开；范围） | — | mic 采集 + STT 流 + WebRTC 传输全栈（理由：隐私；性能与依赖成本；范围） | 不新增语音面 |
| 旗舰理由 | — | — | — | 零原生音频依赖是单二进制交付的前提；无 core 缺口，不开反哺 |

### 4.3 裁决

拒绝。理由分类：隐私 + 性能 + 范围。

### 4.4 去向

不立项；本裁决复核见 G28。

---

## 5. ACP / IDE 嵌入全矩阵

### 5.1 现状与兼容核对

已读 `docs/protocol/CONTRACT.md`（纯数据：五 Part、StreamDelta 完备最小集、Event 一行落盘）
与 `docs/server/CONTRACT.md`（D24 code888/ 前缀冻结：session create / load / fork、
turn run / cancel、state get、event 订阅、auth、control、commands list、ide context、
session export；Wave 4 刀 17 SDK 使能 Freeze：结果形表、取消 signal 语义、流式事件线序；
M14 R1/R2 同端口 HTTP 承载）。核对结论：code888/ 与 ACP 在会话路由、取消幂等、
事件流线序、具名错误码四点可映射，无需新增实现；headless 烟雾 parity 保持。

### 5.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | app-server-protocol（含 rpc 与 schema_fixtures）：类型化 schema 快照纪律可学；自有协议非 ACP 标准，仅学纪律 | web/docs/acp.mdx 标准 ACP 形态（opencode acp stdio 子进程 + Zed ACP Registry）：编辑器侧调起思想可学 | headless 装配粒度（headless/cli.rs OutputFormat streaming-messages-json + ext_protocol / mcp_init / prompt_ack / reducer / signals）与机读输出纪律可学；xai-acp-lib（channel / gateway / message / normalize）传输形状可参考 | 只借 schema 纪律与机读输出纪律，不新增协议面 |
| 拒绝 | app-server 全套照搬（理由：已有替代 code888/；范围） | ACP 全矩阵服务端实现（理由：范围——IDE 嵌入是另一产品面；已有替代 daemon TCP / UDS / stdio + HTTP / WS / SSE 承载） | x.ai/* 扩展全矩阵（terminal/kill、terminal/pty/notification、task/list 等）+ acp/leader_bridge、tracker、subagent_message（理由：范围；已有替代 code888/event 订阅 + 跟随语义） | 不新增 ACP 实现 |
| 旗舰理由 | — | — | — | 单协议前缀 + 类型化结果形（仓外手写 SDK 无需猜）已够用；server 承载四路（stdio / TCP / UDS / HTTP）完整；无 core 缺口，不开反哺 |

### 5.3 裁决

兼容核对通过，不新增实现。理由分类：范围 + 已有替代（code888/ + SDK 使能面 + 四路承载）。

### 5.4 去向

核对完成，不立项；headless 烟雾 parity 保持；复核见 G28。

---

## 6. screen-reader

### 6.1 现状

本仓零面：a11y / ScreenReader 全仓零命中（G 轮基线事实）。动画与降级语义在 motion / theme 内，
无感知层注册表。

### 6.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | tui/src/screen_reader.rs 一次性 host 探针（450ms 有界超时 + animations=false + screen_reader_detection_done 持久化 + Windows narrator / DBus ScreenReaderEnabled）：主借鉴源，进队列后的设计输入 | [未验证] 未定位到对等面 | [未验证] 未定位到对等面（rg 命中均为误报） | 取 codex 探针语义，落点在 core |
| 拒绝 | 探针逻辑仓内直写（理由：感知层通用能力，应在 core 单源；仓内禁第二套） | — | — | 本仓零实现 |
| 旗舰理由 | — | — | — | 动画 / 降级 / 语义向量化后全端复用；core 边界：GQ3（待 G13 书面裁决后排队，一次一 worktree，串行排队，即用即删） |

### 6.3 裁决

暂缓，进 core 反哺队列。理由分类：范围（通用能力下沉）。

### 6.4 去向

反哺队列 GQ3（tui 感知层，待 G13 书面裁决，缺则排队）。

---

## 7. IME

### 7.1 现状

本仓提交路径已覆盖：launch.pas DECSET 2004 bracketed paste 整包 + session.paste 文本进 composer；
clipimage 注终端不经 bracketed paste 传位图。无 IME composition / preedit 内联面。

### 7.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | [未验证] 未定位到对等面 | [未验证] 未定位到对等面 | pager-render/terminal/mod.rs otty 封装（macOS IME 提交走 bracketed paste）+ pty-harness bracketed_ime_paste 双平台用例：IME 提交即粘贴整包是已落地主路径 | 沿既有 bracketed paste 主路径，preedit 内联若缺则排队 |
| 拒绝 | — | — | 独立 IME 协议面仓内自研（理由：通用终端能力，应进 core；已有替代 bracketed paste 覆盖提交路径） | 本仓零新增 |
| 旗舰理由 | — | — | — | 提交路径已与 grok 同形；core 边界：GQ3（与 screen-reader 同队列，感知层一起排队） |

### 7.3 裁决

暂缓，进 core 反哺队列。理由分类：已有替代（bracketed paste）+ 范围（通用能力下沉）。

### 7.4 去向

反哺队列 GQ3（tui 感知层，待 G13 书面裁决，缺则排队）。

---

## 8. LSP 符号（补全 @ 符号源）

### 8.1 现状

补全 @ 文件词 + 文件 picker + 同步内存过滤（50ms 防抖）已立；LSP 符号源缺（Q14 / G21 明示）。
tools 侧 LSP stdio 服务器启停经 core.process（bridge §4，刀 11）为执行面，符号消费面缺。
G21 后台 glob 两态机为第一符号无关源，LSP 符号为第二源。

### 8.2 对照（§2.4 冻结模板）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | [未验证] 未定位到符号对等面 | packages/opencode/src/tool/lsp.ts 九操作（goToDefinition / findReferences / hover / documentSymbol / workspaceSymbol / goToImplementation / prepareCallHierarchy / incomingCalls / outgoingCalls + LSP.Service + 权限面）：符号源语义可学 | xai-grok-tools/implementations/lsp 全栈（manager / client / dispatch / documents / restart / watched_files；goto_definition / references / implementation / hover / documentSymbol / workspace_symbols）：主借鉴源 | 取两家“符号源”语义作补全第二源，落点在 core |
| 拒绝 | — | 工具面直调形态照搬（理由：补全消费面只需只读符号源，不暴露执行面） | 仓内第二套 LSP 客户端 / 符号索引（理由：已有替代 session.index 只读 + G21 后台 glob；实现应在 core，禁重复） | 本仓零第二套实现 |
| 旗舰理由 | — | — | — | 符号源只读消费 + 非阻塞门测（G21）；core 边界：GQ2（待审计，缺则排队；仓内禁第二套实现） |

### 8.3 裁决

暂缓，进 core 反哺队列。理由分类：范围（通用能力下沉）+ 已有替代（G21 后台 glob 先行）。

### 8.4 去向

反哺队列 GQ2（tui.complete，待审计，缺则排队；仓内禁第二套实现）。

---

## 9. Rhai 脚本面

### 9.1 现状

已裁决：`docs/runtime/workflow-script-ruling.md` K11 取 C（拒脚本 DSL，数据驱动编排）。
`src/code888.runtime.workflow.pas` 为 800 行内单文件编排域（host 通道 / journal / validate /
pause / 三护栏 + 默认关），journal 与 host 名与 grok 兼容。

### 9.2 对照（§2.4 冻结模板，沿 K11 实证行号）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | N/A（沿 K11：无 workflow 引擎，仅 parallel_tool_calls + subagent 装配） | N/A（沿 K11：无 workflow DSL，仅 mode + 后台化） | xai-workflow（engine.rs disable_symbol eval + timestamp / sleep / exit 必错桩，DEFAULT_MAX_OPS=100M，host 12 通道，MAX_PARALLEL=1024，journal 64MiB，validate 干跑，pause / await_user）：journal 形状、host 通道名、parallel 预留语义已取 | 维持 K11 取 C，语义已兑现 |
| 拒绝 | — | — | Rhai 引擎绑定（理由：新语言运行时，需 core 落点 + worktree 串行；本轮 core 有占用，前置阻塞；性能与冻结成本高于数据驱动） | 本轮零实现 |
| 旗舰理由 | — | — | — | 数据即程序：Phase 列表 + host 调用序列天然确定，无解释器分叉面；parallel 收敛为 8（agent 上限，拒 grok 1024）；core 边界：K0b 排队（后继凭本裁决重开 A） |

### 9.3 裁决

维持 K11 取 C。Rhai 绑定后继需走反哺排队，本轮不启动。理由分类：范围 + 性能。

### 9.4 去向

反哺排队 K0b（后继重开 A 时定落点与 worktree 句）。

---

## 10. 暂缓清单（4 行，每行恰含一个小写英文标记）

| 项 | 去向 | 标记 |
|----|------|------|
| screen-reader | GQ3 | `defer:GQ3-screen-reader` |
| IME | GQ3 | `defer:GQ3-ime` |
| LSP 符号 | GQ2 | `defer:GQ2-lsp-symbols` |
| Rhai | K0b | `defer:K0b-rhai` |

核对口径：上表 4 行，每行恰含一个小写英文标记；全文件该标记计数为 4，与本表行数一致。
其余 5 项（marketplace / 遥测 / 视频 / 语音 / ACP）为拒绝或核对完成，不立项，复核见 G28。

## 11. 合拢与同步说明

- 本稿为写作初稿；合拢冻结待 G26 之后，由主代理合拢（remediation G27 执行顺序）。
- 零 src 实现：不碰 src / tests / benchmarks；bridge §4 对照表与 §6.10 队列无需本稿改动
  （GQ2 / GQ3 已登记，K0b 已在 workflow-script-ruling 登记）。
- ROADMAP 同步留待 G28 统一处理，本稿不改 ROADMAP；CHANGELOG 滚动同样留待 G28。
- 其他文档无需同步：本稿为 Q20 主源新附录，无既有文档与之冲突。
