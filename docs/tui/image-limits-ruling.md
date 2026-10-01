# G13 图像上限统一裁决（已合拢进 CONTRACT §33，2026-09-30 G14；本稿留细节）

> 来源：`docs/remediation.md` G13（Q6：上限三轨 + 双门不对齐，前置 G11）。
> Wave 2 CONTRACT 写者序为 G16→G13/G15→G14：本稿曾只落 `docs/tui/` 附录，
> 已由 G14 合拢进 CONTRACT §33，本节为准。
> 禁碰（G12 子代理正在改）：`tui.{loop,loop.services,port,modal,blockrender,scroll}`
> + `scripts/check-modules.sh` + `docs/tui/CONTRACT.md` 主节——本刀零触碰。
> 本刀只改：`tui.{img,clipimage,render}` 消费侧（实改仅 `img`）+ 本稿 + 门测。

## G13-1 上限单键裁决：50MB 单源，64MB 书面保留（保留）

- 现状：`version.pas:37-38` 双键并存（`CODE888_TUI_IMAGE_MAX_FILE_BYTES=50MB` /
  `CODE888_TUI_IMAGE_MAX_BYTES=64MB`）；消费三处：`img.pas:33` 别名（50MB）/
  `TuiLoadImageRefUri` FileSize（经别名，50MB）/ `TuiImageInspect` Length
  （经别名，50MB）/ `TuiImageFromDataUri:231` 本地 `kMaxImageBytes`（64MB，
  唯一偏离）。
- 去向二选一裁决：**保留 50MB 键为唯一单源；64MB 键书面保留、零消费**——
  `version.pas` 本轮零改动（纪律：version 不在本刀文件集；删 version 常量属
  破坏性变更，须走删版号）。`img.pas` 内 `CODE888_TUI_IMAGE_MAX_BYTES`
  引用清零（本地 `kMaxImageBytes` 删除，改直用 `kTuiImageMaxFileBytes` 别名）。
- 删除延期：`CODE888_TUI_IMAGE_MAX_BYTES` 的删除（若后刀仍要删）走
  `deprecated + REMOVAL_IN` 一轮删版号，版号合拢定为缺省 `0.2.0`
  （与 T2/T4 同族，见 CONTRACT §14/§15/§33）。
- 谓词：`grep -rn 'CODE888_TUI_IMAGE_MAX_BYTES' src/` → 仅
  `src/code888.version.pas:38` 定义行一处，消费零命中；
  `grep -rn 'kMaxImageBytes' src/code888.tui.img.pas` → 零命中。
- 数值锚：50MB 沿 grok `try_read_image_from_path` 50-MB cap（`img.pas:32`
  既有注释）；文本/OSC52 两键（`CODE888_TUI_CLIP_PASTE_MAX_BYTES=65536` /
  `CODE888_TUI_OSC52_MAX_BYTES=100000`）各自单源已立，本刀不动消费侧，
  只钉上限三键单源门测（见 G13-8）。

## G13-2 `TuiImageFromDataUri` 对齐 inspect 五级门（只增校验）

- 生成网关 signature 不变（`TuiImageFromDataUri(const ARef; out AMime;
  out ABytes; out AMeta): Boolean` 逐字保持；唯一生产调用方
  `scrollback.projection.pas:778` 零改动）。
- 门映射（按序，任一拒收即 `False`；`AMime/ABytes/AMeta` 保持失败清零语义）：

| # | Inspect 门 | FromDataUri 对应判据 | 说明 |
|---|-----------|---------------------|------|
| 1 | deny-ext（后缀白名单） | 头 mime 经 `TuiImageMimeOfPath('x.'+ext)` 复判，白名单外 → 拒 | 白名单单源仍在 `TuiImageMimeOfPath`（png/jpeg/gif/webp）；`image/svg+xml`/`image/bmp` 等旧 True+Valid=False，现 False |
| 2 | empty | 解码后 `Length=0` → 拒 | 既有行为保持 |
| 3 | over-cap | `Length > kTuiImageMaxFileBytes`（50MB 单键，原 64MB 本地键）→ 拒 | 唯一数值变化点；50–64MB 窗口旧放行现拒绝 |
| 4a | bad-magic | `TuiImageMimeOfBytes=''` → 拒 | 旧不验魔数（非图字节配 `image/png` 头曾 True+Valid=False），现 False |
| 4b | mime-mismatch | 魔数 mime ≠ 头 mime（小写比）→ 拒 | JPEG 字节配 `image/png` 头旧 True+Valid=False，现 False |
| 5 | broken-image | core `image.dispatch.ImageProbeInfo`（WI-11 头快道，只探头不全解码，永不抛）失败 → 拒 | 截断 PNG（魔数过、维度不过）旧 True+Valid=False，现 False |

- 调用方可见行为：唯一生产调用方 `PushImageBlock` 取
  `TuiImageFromDataUri(...) and Meta.Valid`——新拒收全部落在原 `else`
  分支（`FitCols=0` 占位文本），与旧 True+Valid=False 同出口，渲染零变；
  收紧仅体现在返回值（fail-closed 两阶段见 G13-7）。
- 非 PNG 维度保持：JPEG/GIF/WebP 探头通过仍 `Valid=False`，`Width/Height`
  保持 0（旧语义；填实维度会改变元数据行 `?`→`WxH`，属可见变化，
  故不填；inspect 侧维度照常返回，两门分工不变）。
- PNG 维度保持：仍经 `TuiPngSize`（IHDR 直读）赋值；探头只做门（5），
  不换维度源（零行为变化；`TestPngHeader` 24 字节裸头探头可过，见实现注）。

## G13-3 转码前头探维度先行（大图全解码仅按需）

- `TuiImageInspect`（5）与 `TuiImageFromDataUri`（5）均经 `ImageProbeInfo`
  头探先行：六格式经后端 `*ProbeDims` 单源（PNG/BMP/GIF/QOI 头解析 +
  JPEG SOF 段漫步 + WebP 头解析），零全解码回退，永不抛（core WI-11）。
- 全解码唯一点仍为 G11 `DecodeHalfCached`（LRU 未命中时
  `TuiImageHalfBlockFromPng` 经 `ImageDecode`，失败亦缓存 fail-closed）；
  本刀不增不改 render 解码路径（`render.pas` 消费侧零改动；
  LRU 命中零重解由 G11 门测复用，本刀不断言退化）。
- 编解码缺面（如 WebP 真机解码）走 worktree 反哺，不在仓内自写解码
  （纪律；`uses` 只走 nextpas.core facade，`img.pas` uses 零新增）。

## G13-4 kitty f=100 回接：保持占位直到 core P5（书面）

- 保持：`img.pas` 头注既有决议不变——本单元只产 data URI + 半块 cell，
  传输经 core `TImageManager.Resolve` 上层队列；终端 EndFrame 侧消费前
  一律半块 `▀` 色块 cell 直写可见带（`render.pas:PlaceImages`）。
- 回接条件：core P5 落地（`TImageManager.Resolve` 真传 f=100）后由后刀
  接线，本轮不探不接；`PlaceImages` 内 `Half=False` 分支保持 fail-closed
  跳过（占位文本保留）。

## G13-5 PRIMARY 保持只读 CLIPBOARD（书面，T6 决议保持）

- 保持：读链（`clipimage` wl-paste→xclip 四腿 + `cliptext` 文本三段）只取
  CLIPBOARD 选区，不碰 PRIMARY——PRIMARY 是 X11 中键选中即覆写的瞬态选择，
  误读会把框选文本当图片源；CLIPBOARD 才是显式复制语义。
- `clipimage.pas` 本轮消费侧零改动（注释内 `PRIMARY 支持与否待 T6 书面裁决`
  一句的裁决即本节：不支持，保持只读 CLIPBOARD；该注释回写由后刀决定，
  G14 合拢时不改消费侧）。

## G13-6 非法图像 fail-closed 收紧两阶段（过渡版号）

- 阶段 1（`0.1.0`，本轮，告警即降级）：新增拒收（deny-ext/mismatch/broken/
  50–64MB 窗口）返回 `False`，调用方走既有降级出口——显示侧元数据行
  （`🖼 … ? (…)` 可读告警）、粘贴侧剥占位符（`TuiStripPlaceholder`）。
  行为变化仅此（纪律允许的唯一例外）。
- 阶段 2（`0.2.0`，defer）：调用方可转硬拒绝（如粘贴超限式落提示并取消；
  显示侧是否丢块）。是否转、转哪侧由后刀定（G14 已合拢 defer），
  本稿只冻结阶段划分与版号。
- `TuiLoadImageRefUri`（粘贴侧）本轮只做单键（FileSize 经别名，已单源），
  不增魔数/探头门——显示侧新门已兜底（错 mime/坏图 data URI 在渲染网关
  被拒，落元数据行）；粘贴侧加门列后刀候选（见下）。

## G13-7 后刀候选（本轮不做，记分布表）

- 粘贴侧 `TuiLoadImageRefUri` 读后加 `TuiImageInspect` 全门（错后缀文件
  粘贴时即拒，不等渲染才降级）；`session.paste`/`runtimeport` 为消费方，
  动签名须主代理排期。
- `CODE888_TUI_IMAGE_MAX_BYTES` 删键（若要删，见 G13-1 删版号）。
- 解码炸弹双帽（`kTuiPngMaxSide=4096` / `kTuiPngMaxPixels=16M`）是否进
  version 单源：本轮不动（整改方案只列三处消费；动即改 version + 全量
  门测 pin，主代理排期）。

## G13-8 门测与谓词（先红后绿证据见本刀报告）

- fixture（`tests/tui/fixtures/image/`，字节同 `tests/tools/fixtures/image/`
  既有五文件复用，防跨模块引用故落 tui 一份）：真 PNG `valid.png`（1×1
  真 IDAT）/ 截断 `truncated.png`（20B，魔数过探头过不去）/ 非图
  `notimage.bin` / 拒格式 `denied.qoi`（魔数真但白名单外）/ 大头
  `large.bmp`（58B 自称 5000×5000，白名单外）。
- 五级门门测（`tests/tui/test_img.lpr`，驱动真实 `TuiImageInspect` /
  `TuiImageFromDataUri`，文件字节经 core `fs.ReadFile` 读入）：
  `inspect-file-fixtures`（五文件 verdict 全覆盖）/
  `datauri-five-gates`（同字节裹 data URI：deny-ext/mismatch/broken 三红转绿；
  真 PNG/真 JPEG（core 现场编码）/真 GIF 保持 True 锁零变）。
- 上限三键单源门测：`image-cap-single-source`（`kTuiImageMaxFileBytes =
  CODE888_TUI_IMAGE_MAX_FILE_BYTES = 50MB` pin；`test_version` 既有
  `size caps` 钉 50MB/64MB 双值；over-cap 全量分支（50MB+1 实数组）沿既有用例
  注释手动验证，不在 CI 分配 50MB 内存）。
- LRU：复用 G11 `test_render` 像素/半块命中计数门测，本刀零新增、
  不断言退化（`make test-tui` 同跑即覆盖）。
- 红转绿：新断言先写后跑红（deny-ext/svg 头、mismatch、broken 三处旧 True），
  再改 `img.pas` 跑绿（证据见报告）；`make test-tui` +
  `sh scripts/check-modules.sh` 双绿。

## 三仓对照（关键设计，借鉴/拒绝/理由）

- grok-build（`pager` 图片块 + `try_read_image_from_path` 50MB cap +
  `fit_image_to_cells` + 占位符）：借鉴——50MB 数值锚、五级门形状、占位符
  wire 可读标记；拒绝——自写解码（本仓编解码经 core `image.dispatch`
  单源，缺面走反哺）。
- codex（`clipboard_paste.rs` 空失败不抛不重试 + `clipboard_copy.rs`
  reject-don't-truncate）：借鉴——粘贴侧 fail-soft/拒绝不截断语义；
  拒绝——中断/退出键位形状（与本刀无关）。
- opencode（`attachment.url` data URI 携带）：借鉴——data URI 网关形状；
  拒绝——照抄异语言公开 API（本仓只增 `TuiImageFromDataUri` 内部门，
  signature 不动）。
- 实现不 `uses` 三仓（对照仅设计输入）。
