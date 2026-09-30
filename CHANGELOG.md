# CHANGELOG — code888

> 真相源为 git 历史（`git log`）；叙事流水见 `docs/plans/ROADMAP.md` §8。
> 本文件为离线快照（HEAD `256394e`，2026-09-30；最近 50 条），重新生成：
> `git log --format='%h %ad %s' --date=short -50`（保留本头，只换快照段）。

## 快照（HEAD 256394e，2026-09-30）

- 256394e 2026-09-30 feat(convergence): land W1 TUI-T2 C1-C5 + W2 M14 R1/R2 http bearer fail-closed
- 8e57a32 2026-09-30 feat(server): H-K reactor first-frame timeout observable
- 57f3255 2026-09-30 feat(server): H-J transport read deadlines against slow-drip
- 8055bf7 2026-09-30 docs(roadmap,changelog): §8 补 K107 收口行 + 快照滚动到 2f6417f
- 2f6417f 2026-09-29 feat(tui): 状态行到货消毒 K107（FinishRun 入库先 RedactSecrets）
- 45710ee 2026-09-29 Merge branch 'lane/server-harden' into main (H-I)
- e1423dd 2026-09-29 docs(server): H-E2 行归位 H-G 之后
- b9aa97e 2026-09-29 feat(server): H-I transport truncated/malformed read buckets
- 0e750f9 2026-09-29 fix(bench,docs,tests): 补刀收敛：阈值去重/PERFORMANCE同步/注册表补登记/backslash用例
- a5c6ef1 2026-09-29 Merge branch 'review/remediation-k0-k19': close K0-K18 remediation rows
- 2e81cba 2026-09-29 feat(remediation): close K0-K18 rows with tests and contract updates
- c51184c 2026-09-29 feat(server): H-H detach-path closed-sink single bucket
- 6eea78f 2026-09-29 docs(roadmap): §8 补 H-E2 流水
- 13475a7 2026-09-29 refactor(tui): kHintNoClip 具名整串哨兵 + 拒收门测注记
- 9e94d1c 2026-09-29 feat(server): H-E2 泵门回调装配 runtime
- a3eb37c 2026-09-29 feat(runtime): 拒收分支真门测（探针泵+真池）
- 893659e 2026-09-29 docs(roadmap,changelog): §8 补 S6 收口行 + 快照滚动到 1d9c110
- 1d9c110 2026-09-29 feat(server): H-G land fallback writer pump loss
- 214c4fc 2026-09-29 docs(tui): CONTRACT§10 组合边界注册escarm（12单元+1/同族41文件）
- fc43e20 2026-09-29 feat(hooks): 中断事件 htTurnInterrupt（M10 S6）
- 153854a 2026-09-29 docs(tui): ARCH 会话核行补 t13w（escarm/41 文件/2540 行/222 方法）
- 12f943e 2026-09-29 docs(roadmap): §8 补 H-E/F13/t13x/runtime 四条流水
- 32d4654 2026-09-29 feat(runtime): H-E 反哺候选落位 SetTurnAllowed
- 941952f 2026-09-29 feat(tui): t13x narrow/short 合并行 arm 面
- 9342c49 2026-09-29 feat(server): H-F land shutdown drop counts
- 46f1cae 2026-09-29 feat(server): F13 retire blocking Enqueue dead code
- c69c92c 2026-09-29 feat(server): H-E pump-face shutdown submit gate
- e4bef92 2026-09-29 docs(changelog): 快照滚动到 613810f（漂移收口，最近 50 条）
- 613810f 2026-09-29 docs(tui): 漂移收口——facade 四族/loop 快道/Shift+C/行号
- 2b3a6aa 2026-09-29 docs(changelog): 快照滚动到 be66226（t13w 合入，最近 50 条）
- be66226 2026-09-29 fix(tui): t13w Esc 双击确认 + 草稿 stash
- ccda108 2026-09-29 feat(release): 发布收敛 worktree 验证收口
- 092c357 2026-09-29 docs(server): H-D contract one-knife-one-row
- 64db781 2026-09-29 feat(server): H-D detach orphan counts sink remainder
- 25d2d2e 2026-09-29 docs(tui,roadmap): 会话层冻结归档+§8升序+快照滚动到合入日
- bfd9aca 2026-09-28 docs(tui,roadmap): 会话层冻结归档+§8升序+快照滚动到合入日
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
