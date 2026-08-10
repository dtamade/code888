# protocol — agent 域模型

> **状态**：M1 DONE · 门测 `make test-protocol` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> **内部语言**（Message / Part / Event / StreamDelta / Usage / Tool\*）  
> 真源：[CONTRACT.md](CONTRACT.md) · 流图与取舍：[ARCHITECTURE.md](ARCHITECTURE.md)  
> 中间协议层（进程内结构体流 = 类型即协议）：[INTEROP.md](INTEROP.md)  
> 门测：[tests/focused-gate.md](tests/focused-gate.md)

## 一句话

全系统最稳的一层：**纯数据 + 纯函数**；零 IO、零业务；其它模块只 depends 此形状。

## 旗舰要点

| 点 | 选择 |
|----|------|
| 内容 | 五 Part + **kind**；**工具只在 parts**（禁 Message.tools 双轨） |
| 角色 | **闭枚举** user/assistant/system/tool |
| 流式 | **StreamDelta 完备最小集**（text/thinking/tool 生命周期/message_end/error） |
| 用量 | **TTokenUsage** inclusive + 可选 breakdown；禁止臆造 |
| 落盘 | **Event 五字段**；`events.jsonl` 一行一 Event |
| 权限形状 | **PermissionClass** 在此；裁决在 permission |
| 传输 | **无** HTTP；厂商映射在 provider |

## 先读顺序

1. CONTRACT §0–§3（立意、类型、公开 API）  
2. CONTRACT §2.8 + ARCH §5（流式）  
3. CONTRACT §10（三仓取舍）  
4. [../provider/mappings/](../provider/mappings/)（delta 从哪来）  
5. focused-gate（如何证明做对）

## 实现入口（M1）

```text
src/code888.protocol.pas    # CONTRACT §2–§3 真源实现
tests/protocol/             # nextpas.core.test：P0/P1 + mock 全回合
make test-protocol          # 模块门（必绿）
```

**M1 DONE：** 类型 + Make/Validate/Codec/派生；`TOwnedJson`；Role 闭枚举；禁 `tools[]`；mock 全回合（StreamDelta→Message→Event）代替真 e2e。

## 相关

provider · session · tools · permission · [ROADMAP M1](../plans/ROADMAP.md) · [reference-codebases](../reference-codebases.md)
