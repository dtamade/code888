# CHANGELOG — code888

> 真相源为 git 历史（`git log`）；叙事流水见 `docs/plans/ROADMAP.md` §8。
> 本文件为离线快照（HEAD `10d61e1`，2026-09-28；最近 50 条），重新生成：
> `git log --format='%h %ad %s' --date=short -50`（保留本头，只换快照段）。

## 快照（HEAD 10d61e1，2026-09-28）

- 10d61e1 2026-09-28 docs(server): CONTRACT超长行按刀拆分，一刀一行
- 24f8f30 2026-09-28 docs(tui): t13u 面板三态与文档漂移收口 —— 判改文档，行为零改动
- bc3d778 2026-09-28 feat(server): H-C bounded drain before pool shutdown with drop accounting
- 209809d 2026-09-28 chore(core): pin 跟到含 ClearSelection 反哺的 core main（t13v，check-core-pin PASS）
- 04b0c2d 2026-09-28 fix(tui): t13t keybinds.<动作> 接线 —— 显式空=解绑，四键一次灌齐
- 7316b8d 2026-09-28 feat(server): F11 decode-fail semantics frozen
- 60b00e6 2026-09-28 feat(server): H-B submit gate with paired rollback after pool shutdown
- 85f77b2 2026-09-28 fix(tui): t13v composer 选区有了 Esc 清 —— 两格阶梯，单按不再丢草稿
- aa32df3 2026-09-28 feat(server): H-A conn sink pending bytes under instance lock
- c82bd06 2026-09-28 feat(server): H5 frame separator CRLF-only pinned
- c3257a7 2026-09-28 feat(server): H2 out-sink default cap single source
- 81bd924 2026-09-28 docs(tui): 订正 t13s 的「机制未明异常」——它就是本刀修的那个缺陷
- 174fca4 2026-09-28 fix(tui): t13s Ctrl+C 路由闸 —— 阶梯在真终端里收不到这个键
- efe0c3f 2026-09-28 feat(server): H1 inject root boundary delimiter guard
- 3867678 2026-09-28 feat(server): F12 wait-shed full drops SlowDrop bucket
- 9f454ba 2026-09-28 feat(server): F11 count decode-fail frames + HasError guard
- ea1dce6 2026-09-28 fix(tui): t13r 发布层呈现配置装配面接线 —— 六个「schema 合法、生产零读取点」的键
- 020d228 2026-09-28 fix(tui): t13q composer 剪贴板补成双向，Ctrl+C 补成三级阶梯
- 6f9d77b 2026-09-28 feat(server): BUF read-prefix compaction and writable disarm
- d39c554 2026-09-28 feat(server): SHUT shutdown phase machine
- 2fccb58 2026-09-28 fix(tui): t13p 选区按块身份 + 行内容指纹锚定 —— 内容一变，选区不再指向别人的话
- 759a417 2026-09-28 fix(tui): t13o Esc 真把 composer 清掉 —— 一条用户完全看不见的半动作
- 1fb0865 2026-09-28 fix(tui): t13n Esc 清选区 —— 有选区时 Esc 不再空按
- 1cec60c 2026-09-28 fix(tui): t13m 拖选到视口边缘自动滚屏 —— 长 scrollback 终于能靠拖选选中
- 6226952 2026-09-28 fix(tui): t13l 双击 CJK 选连续一段，不再逐字
- 503e964 2026-09-28 fix(tui): t13k 选区的字节↔显示列换算补齐 —— 双击 CJK 之前会多选后面几个字符
- e1cfbe3 2026-09-28 fix(tui): t13j /animations 命令面落地 —— 动画开关从「只能改代码」变成一条 slash 命令
- c13e47b 2026-09-28 feat(server): F10 slow-client outbound policy
- d0c8ef9 2026-09-28 fix(tui): t13i 动画行数预算退役 —— 三仓一致卡节拍不卡行数
- 385f7cf 2026-09-28 fix(tui): t13h 围栏状态机补基 —— 滚进代码块中段语法高亮不再整块消失
- 9575a4a 2026-09-28 fix(tui): t13g 复核 overlay 光标换算 + 模态按可用高度钳制
- dba8c74 2026-09-28 fix(tui): t13f 弹出列表的可见首项 —— 选中项不再滚出屏外
- ae87f8e 2026-09-28 fix(tui): t13e 选区高亮的全局行基 —— 滚动之后高亮不再整片消失
- 9369c5a 2026-09-28 feat(server): F9 count dequeued-but-undeliverable pump bytes
- aa3bfcc 2026-09-28 feat(server): F8 count -32603 separately from shed
- 19394bb 2026-09-28 fix(tui): t13d turn 期动画续帧 —— 节拍从 2000ms 落到 66ms
- efa2bb9 2026-09-28 feat(server): F7 free gate table after pools drain on shutdown
- 05be714 2026-09-28 feat(server): F6 drain turn waiters before pool shutdown
- e4cd41f 2026-09-28 feat(server): F5 inbox tryenqueue never blocks reactor
- 9fb26da 2026-09-28 docs(split-plan): 刀 10 收口 —— 最后一个候选 SetOptimizeResult 量过之后决定不拆
- 3e2aeb0 2026-09-28 refactor(session): S45o 刀 10 第四刀 —— 流式尾整块下沉 code888.tui.session.stream
- a10e4c8 2026-09-28 feat(server): F4 fire-and-close shutdown not lost
- 7f7d6e5 2026-09-28 refactor(session): S45n 刀 10 第三刀 —— DispatchMsgToEditor 并入 keyroute，负例补上一处真覆盖缺口
- 5394eaf 2026-09-28 test(server): F3洪泛对齐+读数口径合一——shed钉死136/24，零src改动
- 296d910 2026-09-28 refactor(session): S45m 刀 10 第二刀 —— 帧段绘制面下沉 code888.tui.session.frame
- 499c49e 2026-09-28 feat(server): F2单reactor三事上限——埋点+bench读数+不拆决策
- de9bae3 2026-09-28 refactor(session): S45l 刀 10 第一刀 —— 导航环下沉 code888.tui.session.navring
- 1867cbd 2026-09-28 feat(server): F1非阻塞准入——等位队列+Leave重试，drain永不阻塞
- 9823c45 2026-09-28 docs(split-plan): 订正 §6.2 的错误结论 + 落刀 10 设计（三仓对照）
- 51d7932 2026-09-28 refactor(session.view): S45k 刀 9 —— 删掉类型门面，类型跟着消费者走
