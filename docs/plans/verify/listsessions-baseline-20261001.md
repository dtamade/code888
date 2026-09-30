# ListSessions 500-session baseline（session 收口 W4/W5 门，2026-10-01 落盘）

口径：`benchlist.lpr`（scratch 探针，同源见下）建 500 会话（仅 title + SaveMeta），
`ListSessions(home, wkey)` 连跑 20 轮，取总 ms；同机跑三次取轮均。

- 基线（stashed `e31da6c` 树，未改 session）：483 / 435 / 436ms（20 轮）→ 22.57ms/轮
- 本轮（`9cb86d8` 收口树）：464 / 490 / 475ms（20 轮）→ 23.82ms/轮
- delta = +5.5%，10% 界内（噪声主导，同量级）

探针源码（`{SCRATCH}/benchlist.lpr` 存档；复现：`fpc -O1` 编译后跑三次取均）：

```pascal
for R := 0 to 19 do
begin
  T0 := GetTickCount64;
  L := ListSessions(Home, WKey);
  T1 := GetTickCount64;
  Acc[R] := Int64(T1 - T0);
end;
```

注：CONTRACT §6.2.1 登记的 310–321ms/20 轮为异机历史数；本文件为同机 old-vs-new
比较器，替代 `timing-baseline.txt`（该文件是 `check-modules.sh` 耗时基线，
与 ListSessions 无关，不得混用）。
