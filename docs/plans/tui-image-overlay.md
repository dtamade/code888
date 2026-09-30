# 消息流图片渲染面（刀 23）— 设计定案

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**设计定案（2026-08-18）**；实现进行中。登记：next-plans 刀 4。
> 背景：core 已有图形管线（`image_cap` 能力探测 + `image_mgr` 槽位/限流/放置 + `buffer.PlaceImage` RGBA 路径 + `terminal` EndFrame 全接线），但**无终端图形渲染面**——消息流里 LLM 输出的图片只有引用、不可见。

## 1. 需求

- 消息流中的图片部分（`pkImage.ImageRef`）在 TUI 渲染为**真实图像**（协议 = kitty 图形序列），滚动/重放稳定
- 终端不支持 kitty 图形（或图片非 PNG）时**优雅降级**为元数据文本行，不破坏会话流布局
- 图片挂屏与现有滚动输入流、增量渲染、图像槽位限流语义一致（复用 core 管线，不重复造轮子）

## 2. 三家对照（关键设计 · 强制）

| 仓 | 实现 | 借鉴 / 拒绝 |
|----|------|-------------|
| `~/projects/grok-build`（锚） | `render/image_overlay.rs`、`video_overlay.rs`：kitty 图形序列 `f=100` 原始字节直传（终端自解码，不做像素缩放）、`z=-1` 对齐滚动语义、transmit-once / place-only 分离、完全可见才在渲染层放画 | **借鉴**：f=100 直传 + 完全可见才放置 + 槽位复用 + 滚动稳定后重放 |
| `~/projects/codex` | 消息流无图片渲染（sixel 仅宠物彩蛋） | 拒绝：与消息流语义无关 |
| `~/projects/opencode` | 附件模型：消息部分携带 `attachment.url`（file/data URI），roundtrip 透传 | **借鉴**：`pkImage.ImageRef` 携带 data URI——协议 roundtrip 零改动 |

**关键决策**：

- **D1 传输格式**：`kitty f=100` = PNG 原始字节直传，终端自解码。core **无** zlib/inflate、png/jpeg 解码器，写像素解码器违背「不复制通用解析器」——`f=100` 由终端承担解码。sixel/half-block 无终端解码能力 → encoded 图流只走 kitty（core `image_mgr` Resolve 中 non-kitty 直接 skip），调用方降级。
- **D2 数据模型**：`pkImage.ImageRef` 携带 data URI（`data:image/png;base64,…`）。协议层 `MakeImagePart`/serialize/parse **零改动**（历史刀已建）。
- **D3 块模型**：`TScrollbackKind.sbImage` 占位块——fit 尺寸行数铺空行（`FitRows` 行 `' '`），保证滚动布局稳定；fit 锚 grok：`cell_aspect = 0.5`（cell 宽=高/2 的常见终端比例），宽 ≤ 40 列、高 ≤ 24 行，先按宽后按高。
- **D4 渲染放置**：完全可见块（LVis = FitRows）整图 `PlaceImageEncoded`（水平居中）；部分可见带局部放置（刀 60 起：kitty source-crop 源矩形，见 §10），不可见不登记；图片挂屏禁重放逻辑（`FReplayWanted` 抑制）已存在，自然生效。
- **D5 降级**：非 kitty 协议（sixel/half-block）或非 PNG/非法 data URI → 首行元数据文本 `🖼 PNG WxH (size)` + 其余空行（`blockrender` 注册 `image` 内置块）。
- **D6 元数据解析**：data URI 头解析 mime + base64 解码（core `encoding.Base64Decode`，非法字节抛 core `EConvertError` → 安全拒绝）；PNG 尺寸从 IHDR 读（纯字节解析，不引入解码器）；指纹 FNV-1a 64 位（core 槽位 hash 去重层再用）。

### 2.1 不做的（归档，见 §11 NO-GO 裁决）

- **video**：❌ NO-GO 归档（见 §11：无媒体源，grok `video_overlay.rs` 仅播放器 chrome）。
- ~~source-crop~~：刀 60 兑现（见 §10），不再挂账。
- **JPEG 转换**：❌ NO-GO 归档（见 §11：kitty f=100 按 mime 透传，终端自解码，无需转换；core 无编码器）。
- **UI 输入附件入口**：需 IO/剪贴板能力，挂账。

## 3. 模块改动

- **core（反哺，worktree `feat/image-encoded-k23`）**：
  - `nextpas.core.tui.buffer`：`TImagePlacement.Encoded: Boolean` + `PlaceImageEncoded`（PlaceImage 后置位）。
  - `nextpas.core.tui.image_mgr`：`EncodeTransmitChunks` 加 `AEncoded`（Header `f=100` 或 `f=32`，s/v = 像素尺寸）；Resolve 中 encoded 且 non-kitty skip、encoded 不缩放（无解码器重编码）。
- **code888**：
  - `code888.tui.img`（新）：data URI 解析 / PNG 尺寸 / fit / FNV-1a / 字节格式化 / 元数据行（纯函数）。
  - `code888.tui.scrollback`：`sbImage` 块 + `TScrollbackImage`（Meta/Ref/Bytes/FitCols/FitRows）+ ProjectMessage 图片块入流。
  - `code888.tui.blockrender`：`image` 内置块注册（占位/降级渲染）。
  - `code888.tui.render`：RenderSel 图片面（缩进对齐 + `PlaceImageEncoded` 居中放置）。
  - `code888.tui.session`：`SetImageProtocol`（ipKitty → 像素直传，其余降级）。
  - `code888.tui.loop`：EndFrame 前同步 `Terminal.ImageProtocol`。

## 4. 测试

- core `test_tui_image_mgr`：encoded kitty f=100（s/v=像素尺寸、无 f=32、a=p 放置）+ encoded sixel skip（零输出）。✅ 17 绿
- code888 `tests/tui/test_img`：data URI PNG / 拒绝面 / JPEG 降级 / PNG 尺寸 / fit / 指纹+字节 / 元数据行。✅ 7 绿
- 门测补：ProjectMessage 图片块占位行数、降级/像素渲染断言、SetImageProtocol 切换。

## 5. 挂账（后续刀候选）

1. UI 输入附件入口（IO/剪贴板能力）（刀 57/58 兑现）
2. ~~source-crop 平滑滚动（部分可见块局部放置）~~（刀 60 兑现，见 §10）
3. ~~JPEG/其他格式终端不支持的转换路径~~（❌ NO-GO 归档，见 §11）
4. ~~video overlay（需媒体源）~~（❌ NO-GO 归档，见 §11）

## 6. 刀 54/55 — 半块像素降级渲染（2026-08-23 收口）

ipHalfBlock 协议（tmux 内 / 无 kitty 探测回退）下图片像素级可见。

- **core 反哺（刀 54，worktree `backfeed/png-decode` → main `c8a22d4eb`）**：
  `nextpas.core.image.png` `PngDecodeRgba(AData, out W, H): TBytes`——最小面
  （位深 8 × color 0 灰度/2 RGB/6 RGBA × filter 0-4 含 Paeth × 非隔行），
  签名/chunk CRC/IHDR 参数 fail-closed（EArgumentError）/结构损坏
  （EIOError），IDAT 聚合 + 辅助 chunk 跳过；facade 再导出。
- **code888（刀 55）**：
  - `code888.tui.img`：`TTuiHalfCell`（Top/Bot RGB 对）+ `TuiImageHalfBlockFromPng`
    ——解码→`TuiFitImageToCells` 定格数→最近邻缩放 `ACols×(ARows*2)` 像素
    （alpha<255 预乘合黑）→相邻两像素行打包。失败 False 不抛。
  - `code888.tui.render`：单槽解码缓存（FHalfBlock 块索引）；半块成功占位行
    =空格、循环末直写 cell：▀ U+2580 + fg=上/bg=下 RgbColor + 居中同 kitty +
    DirtyRows 标脏；**缓存等价性豁免**（半块行 buffer 真值是 ▀ 非占位空格，
    RowTextEquals 恒假会每帧假阳性 SetString 重写 → LCurrHalf 跳过文本比较，
    cells 每帧由放置循环重画与 PlaceImageEncoded 同构）。
- 测试：core test_png 7 绿；test_img 11 绿（映射/alpha 合黑/双列采样/拒绝面）；
  test_render 13 绿（K55 全链路 + 缓存命中帧脏位隔离断言）。tmux E2E：
  fixture 注入 image part → /resume → 15 行 ▀ 居中色块、ANSI RGB 双命中、
  滚动稳定、干净退出。

## 7. 刀 56 — 图片出站 wire（2026-08-23 收口）

pkImage part → API 图像块（此前渲染面独活、provider 层断链）。

- `code888.provider.adaptercommon`：`SplitImageDataUri`（data URI 拆
  mime+载荷；mime ∈ {png,jpeg,gif,webp} fail-closed，svg 等跳过）+
  `MessageHasEncodableImage`。
- anthropic：pkImage 编码 `{"type":"image","source":{"type":"base64",
  "media_type","data"}}`；openai：user 含可编码图时 content 升级多模态数组
  （text 保序 + `image_url.url` = data URI 全串）；纯文本维持字符串零回归；
  assistant 图片不出站（vision 输入语义，锚 grok/codex/opencode）。
- **顺带修复既有缺口**：env 装配真 provider 从未注入 transport——assemble
  加 `DefaultLLMTransport`（core NewH1ClientTransport，30s/10s 超时）注入。
- 测试：test_provider 64→68 绿。tmux E2E（本地 mock OpenAI server）：
  user 图片 part 出站 data URI 逐字节精确往返；新发文本消息 content 保持字符串。

挂账：composer 输入附件入口（粘贴图片路径检测 + `[Image #N: path]` 占位符，
锚 grok prompt_images.rs，刀 57 候选）。

## 8. 刀 57 — composer 输入附件入口（2026-08-23 收口）

粘贴本地图片路径 → 图文消息（贴图问 LLM 全链路闭环）。

- **占位符模型（锚 grok prompt_images.rs）**：composer 粘贴整段
  `/path/to/img.png` → 插入 `[Image #N: path]`（wire 文本保留成功占位符
  = LLM 可读引用标记）；发送时 bridge 解析占位符 → 读文件 → data URI →
  `TMessage` parts = [text, image×N] → `RunTurnMessage`；附件失败剥占位符
  （锚 orphan strip），纯文本路径零改动。
- img.pas 纯函数族：`TuiLooksLikeImagePath`（trim 单行 + 后缀白名单形状，
  无 IO）/`TuiImageMimeOfPath`/`TuiImagePlaceholder`/
  `TuiExtractImagePlaceholders`/`TuiStripPlaceholder` +
  kTuiImageMaxFileBytes=50MB。
- session.PasteToComposer：存在性 + 大小 fail-soft 校验后插占位符；
  序号 = composer 现有占位符数 + 1。
- 测试：test_img 14 绿 / test_session 83 绿 / test_loop 15 绿（bridge
  端到端图文 parts + 失败剥离）。pty 直驱 E2E：bracketed paste 路径 →
  占位符上屏 → mock OpenAI server 收到 user content 数组 image_url block。

## 9. 刀 58 — 剪贴板位图直粘（2026-08-23 收口）

Ctrl+V 读系统剪贴板位图 → 占位符 → 图文消息（复用刀 56/57 出站管线）。

- **外部工具回退链（锚 codex clipboard_paste.rs）**：终端不经 bracketed
  paste 传位图，读剪贴板 = 产出外部工具——wl-paste（Wayland，png 先于
  jpeg）→ xclip（X11，同序）；剪贴板无图/工具不可用 → 空失败静默，
  不抛不重试（codex 同语义）。字节保真依赖 core process `StdOut` raw
  Move 聚合。新单元 `code888.tui.clipimage`：`GClipboardImageReader`
  测试注入点（nil = 生产链，门测零子进程）+ `ReadClipboardImageBytes`
  分派 + ChainRead 四步回退 + TryCapture（Run + ProcessSucceeded，
  ECore 吞管道故障进下一链）。
- **session.TryPasteClipboardImage**：字节 → `TuiImageMimeOfBytes` 魔数
  判定（img.pas：png `$89504E47` / jpeg `FFD8FF` / `GIF8` /
  RIFF+WEBP 双重校验）→ ext 映射 → GetTempDir/code888-paste/paste-N.ext
  （首空槽不覆盖）→ WriteFile → `[Image #N: path]` 占位符插入（序号 =
  现有占位符数 + 1，同刀 57）；超限 50MB 提前拒（防占位符发送时才被剥）；
  无图/非图/超限/落盘失败一律静默。ApplyEvent 在 editor 分发前拦
  Ctrl+V（kcChar+kmCtrl+'v'）恒吞键——无图放行会让 'v' 漏进 composer
  （锚 codex ctrl+v 拦截语义）。
- 测试：test_img 11→15（魔数四签名 + 拒收面）/ test_session 83→84
  （TestClipboardImagePaste：reader 注入假剪贴板零子进程——占位符格式/
  序号递增空槽推进/落盘字节保真/垃圾与空剪贴板静默/nil reader 静默）。
  辨别四轮红（钩子条件/mime 判定/落盘/reader 分派各中和一轮，含一次
  无效中和自纠：空槽扫描使 `if not Exists` 恒真非中和）。pty E2E：
  wl-paste shim（PATH 注入输出真 1x1 PNG）→ `\x16` → 屏面实显占位符 →
  落盘字节逐字节相等 → Enter → mock OpenAI 收 image_url data URI、
  base64 解码与原 PNG 一致 → 回复渲染闭环。

挂账：无新增；~~Open Image / Copy Image Path~~（❌ B72 NO-GO 归档，见 tui-mermaid-ext.md §8.1）；延续 source-crop、~~video overlay~~（❌ NO-GO，见 §11.1）。

## 10. 刀 60 — 图片块局部放置 source-crop（2026-08-23 收口）

部分可见块不再空窗：可见带经 kitty 源矩形裁剪局部放置（三家对照：grok
place 自带 crop 能力；codex/opencode 无终端图形放置拒）。

- **core 反哺（worktree `feat/image-crop-k60`，merge `737c4f8ef`）**：
  - `nextpas.core.tui.buffer`：`TImagePlacement` 加 `SrcX/SrcY/SrcW/SrcH`
    （源像素坐标；全 0 = 整图放置不变式）；`PlaceImageEncoded` 加可选参
    `ASrcX/ASrcY/ASrcW/ASrcH` 透传落 placement。
  - `nextpas.core.tui.image_mgr`：`AppendPlace` 改收 `TImagePlacement`，
    `SrcW/H > 0` 时放置命令发射源矩形键
    `a=p,q=2,z=-1,i=<id>,x,y,w,h,c,r,C=1`。
  - 门测 17→**18**（Resolve encoded crop keys：裁剪键逐字断言 + 整图无
    `,x=` 键）；中和红验证后恢复，零泄漏。
- **code888 render**：`SettlePlace` 重写——可见带 = 块相对行区间
  `[Band0..Band0+LVis−1]`（Band0 = 视图首可见行 LogicalLine）；整除映射
  `SrcY := Band0·H div FitRows`、`SrcH := (Band0+LVis)·H div FitRows −
  SrcY`（min 1）发裁剪放置；完全可见整图不变；LVis ≤ 0 不登记；半块 ▀
  取色索引按 `Band0+行内偏移` 对齐局部带；块边界判定改
  `(LogicalLine = 0) or (BlockIndex 变化)` 记录 Band0（修上端裁剪首可见
  行非 0 不登记缺陷）；删半块分支 `Rows := FHalfRows` 覆盖残留（部分
  可见时越界画满）。
- 测试：test_render 13→**15**（Partial 重写裁剪契约 / CropTop 上端裁 /
  HalfBand 半块整呈现零放置 / Pixels 补整图 SrcY=SrcH=0 锚）。辨别三轮
  红全恢复（部分可见收集中和 → 3 红；源带计算恒零 → 2 红；Rows 覆盖
  残留 → halfband 红）。
- pty E2E：20 行矮终端 < FitRows(24) 强制部分可见 → place 流断言
  `w=8 且 h<400` 裁剪帧与 `y>0` 上端裁形态双 PASS。

挂账：无新增；source-crop 清项；延续 Open Image / Copy Image Path、mermaid art PNG 渲染（❌ B72 NO-GO，见 tui-mermaid-ext.md §8.1）、video overlay（❌ NO-GO，见 §11）。

## 11. D73 — video overlay / JPEG 转换 NO-GO 正式裁决（2026-09-09 收口）

### 11.1 video overlay：NO-GO（归档，不再占队列）

- **裁决**：终端视频叠加层**正式不做**，从挂账队列移除。
- **三家对照实证**：
  - grok：`render/video_overlay.rs` 与 `image_overlay.rs` 同模式 kitty 图形序列，实为播放器 chrome（gboom 彩蛋同模式），需视频媒体源持续供帧。
  - codex：消息流无图片渲染（sixel 仅宠物彩蛋），无视频面（拒）。
  - opencode：附件模型只有静态 attachment，无视频叠加面（拒）。
- **否决理由**：code888 消息流无视频媒体源（pkImage 只有静态 data URI；剪贴板/粘贴入口均为位图），播放器 chrome 无承载内容；kitty 序列逐帧推视频与滚动稳定/槽位限流语义冲突。
- **后果**：后续提 video 需求直接引用本节关闭；若未来出现会话内视频媒体源，先立项媒体源再重议本节。

### 11.2 JPEG/其他格式转换路径：NO-GO（归档，不再占队列）

- **裁决**：终端不支持格式的转码路径**正式不做**。kitty `f=100` 按 data URI mime 透传原始字节、终端自解码即终态语义。
- **证据**：core 无图像编码器（只在刀 54 反哺最小面 `PngDecodeRgba` 解码器，且为降级显示用，不等于编码转码）；`code888.tui.img` 白名单与出站 `SplitImageDataUri` 同为 {png,jpeg,gif,webp} fail-closed（`src/code888.tui.img.pas`、`src/code888.provider.adaptercommon.pas`）；非 PNG/非 kitty 走元数据行降级（D5）+ 半块 ▀ 像素降级（刀 54/55），tmux 内已兑现可见性。
- **后果**：JPEG 即按 `image/jpeg` 透传（test_img JPEG 降级用例钉住 kitty 不可直传即降级）；转码需求直接引用本节关闭，不再立项。
