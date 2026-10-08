# CHANGELOG — code888

> 真相源为 git 历史（`git log`）；叙事流水见 `docs/plans/ROADMAP.md` §8。
> 本文件为离线快照（HEAD `42e2b4c+c9dafb1合并`，2026-10-01；最近 50 条，另含 G 轮基线 `3b45337` 2026-09-30 行按时间倒序并存），重新生成：
> `git log --format='%h %ad %s' --date=short -50`（保留本头，只换快照段；合并提交后重滚；滚动纪律：G28 总验收时同步滚动）。
> fresh-until: 2026-10-09（现HEAD `c219308`，R-T1 docs-only 收敛轮）。

## 快照（HEAD c219308，2026-10-09；含 P0-1/P0-2 codelink 适配轨）

- c85a4d2 2026-10-09 feat(server,cli): P0-2 outbound handoff to codelink DONE (daemon loopback-only, CLI exit-3, gate retired)
- 751e805 2026-10-09 feat(server): freeze localhost loopback contract P0-1 DONE (hello v1 + golden)

## 快照（HEAD 42e2b4c+c9dafb1合并，2026-10-01；含 G 轮 3b45337 基线，2026-09-30）

- 5bc7bcc 2026-10-01 docs(roadmap,remediation): bench/test fixture-race §8 rows + final review deviation note
- 1254d88 2026-10-01 fix(tests): per-process unique fixture roots for test_git/test_worktree (kill shared-TMPDIR RemoveAll race)
- 7fe4410 2026-10-01 merge(fix): bench_phase1 unique fixture dirs + explicit init branch (landing/bench-fixture-race-20261001)
- c7e0d01 2026-10-01 fix(bench): unique per-process fixture dirs + explicit init branch (kill RemoveAll race / HEAD~1 EGitError under shared TMPDIR)
- a8a14ff 2026-10-01 merge(docs): roll snapshot to 0d48521 (landing/docsync-0d48521-20261001)
- fe082b2 2026-10-01 docs(changelog): roll snapshot to 0d48521
- 0d48521 2026-10-01 merge(docs): roll snapshot to ce035ac + R3 Phase 8 DONE §8 row (landing/docsync-ce035ac-20261001)
- b4d92d6 2026-10-01 docs(changelog,roadmap,remediation): roll snapshot to ce035ac + R3 Phase 8 DONE §8 row
- ce035ac 2026-10-01 docs(roadmap): mark R3 Phase 8 DONE minimal loop
- 91877a2 2026-10-01 merge(docs): roll snapshot to 9e30559 + R3 L3b §8 row (landing/docsync-9e30559-20261001)
- abb5881 2026-10-01 docs(changelog,roadmap): roll snapshot to 9e30559 + R3 L3b §8 row
- 9e30559 2026-10-01 merge(server): land R3 L3b-server tenant equation
- d50bb42 2026-10-01 feat(server): R3 L3b-server tenant delivery equation
- cc79b1d 2026-10-01 docs(session): durable ListSessions baseline + fresh skeptic evidence
- 9cb86d8 2026-10-01 fix(session): skeptic-panel gaps closeout
- e31da6c 2026-10-01 fix(session): re-pin core 0bb30d6 (WsAppendChunk de-inline, FPC miscompile fix)
- 6ce4fc1 2026-10-01 fix(session): pin core 297a6fd + facade SessionMetaHasMessages forward (foldpersist build)
- f6ad3a2 2026-10-01 feat(session): W0-W6 closeout收口
- e8e6efd 2026-10-01 merge(docs): roll snapshot to ebe05e0 + link/session-guard/R3-L0-L3a §8 rows (landing/docsync-ebe05e0-20261001)
- 6458395 2026-10-01 docs(changelog,roadmap,remediation): roll snapshot to ebe05e0 + link/session-guard/R3-L0-L3a §8 rows
- ebe05e0 2026-10-01 merge(server): land R3 L3a pair schema+code
- 5d167f3 2026-10-01 feat(server): R3 L3a pair schema+code windows
- f3d97d6 2026-10-01 merge(fix): host-misdetect guards for in-repo TMPDIR (landing/session-tmpdir-guards-20261001)
- 371a860 2026-10-01 fix(session): host-misdetect guards for in-repo TMPDIR (boundary scan + dangling-gitfile + capture carveouts)
- cb6f265 2026-10-01 merge(server): land R3 L0+L1a+L1b+L2 relay base
- e6b8ad3 2026-10-01 feat(server): R3 L2 relay ticket windows+backoff
- 2bf351e 2026-09-30 feat(server): R3 L1b resume dedup+absent codes
- 343ff2d 2026-09-30 merge(fix): test_link MakeBuf width follows row length (landing/tui-link-width-20260930)
- 6e08b90 2026-09-30 fix(tui): test_link MakeBuf width follows row length (long TMPDIR no longer truncates abs-path candidate)
- 7e86acc 2026-09-30 feat(session): R3 L0+L1a cursor index read path
- 66d00ba 2026-09-30 merge(docs): roll snapshot to 6ae6dd0 + M14 handoff §8 row + pin e50f4c6e note (landing/m14-docsync-20260930)
- 681121e 2026-09-30 docs(changelog,roadmap,remediation): roll snapshot to 6ae6dd0 + M14 handoff §8 row + pin e50f4c6e note
- dd52ce4 2026-09-30 feat(server): freeze R3 hub-relay spec+plan+roadmap
- 6ae6dd0 2026-09-30 merge(server): land M14 same-port HTTP handoff
- 3aa690f 2026-09-30 feat(server): same-port HTTP handoff on live daemon (M14)
- e470e20 2026-09-30 docs(changelog,roadmap,remediation): sync snapshot to 3b45337 + U-series/CONTRACT-sync §8 rows + stale-line closure (E1/E3)
- 3b45337 2026-09-30 merge(docs): tui CONTRACT U3接线/FixCommands/§30同步 (landing/tui-contract-sync-20260930)
- 97ff7f4 2026-09-30 docs(tui): CONTRACT同步U3接线/FixCommands/§30二处
- b73dd15 2026-09-30 feat(tui): land U-series U0-U8 onto main (search/worker/startup/settings/render/doctor)
- efa0fbd 2026-09-30 fix(tui): keep lane tail-flush on main loop body
- 47e2365 2026-09-30 merge(main): T0-T14 lane preserving N5/N2 guards
- 110946b 2026-09-30 feat(n5): split lsp.codec + subagent.seeds + turn.filelane behavior-preserving
- cc1aaaa 2026-09-30 feat(n10-n11): wire bench THR fast bodies + stability asserts
- c9a7008 2026-09-30 feat(n5): split 3 pure seams behavior-preserving
- 7e10960 2026-09-30 feat(tui): cherry-pick T12 resize-coalesce + mermaid triple caps
- d5aa428 2026-09-30 merge(tui): T0-T14 对标整改全落地+补刀（基于 H-K 主线，保留 H-K 四文件原样）
- d71642f 2026-09-30 feat(tui): T0-T14 对标整改全落地+补刀（脏标单源/结构收敛/@词搜索/图像主题/审批键位注册/性能无障碍+门测与契约）
- 37a3435 2026-09-30 docs(n1): close E1-E4 docs single-source (D30注销+Phase行+CHANGELOG+32档档案横幅)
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
