# version ARCHITECTURE.md

> code888/version — 位置、消费关系与单源理由

## 1. 模块位置

```
nextpas.core.*   （version 不依赖）
      ↑
code888.version  （L2，叶常量：零依赖）
      ↑
cli / runtime / hooks / tui / server / provider / tools（只读消费）
```

`check-modules` layer 1；依赖方向永远朝外（只被用，不用别人）。

## 2. 数据流

无运行时数据流。编译期常量内联进消费方；`Code888VersionLine` 在 `--version`/help/启动横幅处调用组装。

## 3. 邻层交界

| 消费方 | 引用内容 | 约束 |
|--------|----------|------|
| cli | 区间/留白/版本行 | 只读；`docs-check` 钉住 `TCliCommand` 与文档一致（与本模块无关，cli 自有门） |
| runtime | 缓存帽/重试帽 | 只读 |
| tui | 布局/滚动/节拍/token 步进/主题阈值 | 只读；渲染语义归 tui，数值归此 |
| server | 列表/预览/排空 | 只读 |
| provider/tools/hooks | 模型/输出帽/执行超时/容量 | 只读 |

## 4. 单源理由

同一数字曾散落在实现与测试两处（如超时、留白），改一处漏一处。收敛后：改值 → pin 变红 → 同步消费方，一次改完。本模块是“改数字”的唯一入口，不是“定语义”的地方（语义归各消费域 CONTRACT）。

## 5. 变更流程

1. 改 `src/code888.version.pas` 常量。
2. 同步 `tests/version/test_version.lpr` pin（先看到红）。
3. 跑 `make test-version` + 受影响模块门测。
4. 全量 `make test` 后按 `design-conventions` §6.3 登记 ROADMAP §8。
