# 三分钟评审摘要

给第一次点进这个仓库的人：**它解决什么问题、凭什么可信、三分钟怎么验。**

---

## 一句话

MoonWeave 是 MoonBit 写的 local-first 协同文本引擎：两个副本断网各写一段，重连后
合并成同一份文本，**没有服务器裁决，也没有"最后写入者获胜"**。算法、二进制线格式、
撤销、增量同步、模糊测试、浏览器 Demo 全在这一个仓库里，可以逐行读完。

## 为什么值得给奖

| 评审关注点 | 本项目的答复 | 证据 |
| --- | --- | --- |
| 是不是真库 | 4 个可复用包（`crdt` / `codec` / `session` / `moonweave` 门面），对外的 API 有 `.mbti` 接口文件约束 | `moon info` 无差异，CI 检查接口漂移 |
| 有没有工程纵深 | 算法 + 线格式 + 撤销 + 增量同步 + 浏览器运行时，五块都是自己写的，没有包装别的库 | `docs/ALGORITHM.md`、`docs/WIRE.md` |
| 正确性凭什么 | 76 个单元测试 + 60 组乱序重放 + 属性模糊（4 副本 × 120 步 × 200 种子 × 24 种投递顺序） | `moon test`、`moon run cmd/main -- fuzz` |
| 有没有真实发现 | 模糊测试抓出**三个**真实的收敛缺陷（状态向量的洞、同源兄弟无决胜、撤销复活漂移），每个都修了并压成回归用例 | `CHANGELOG.md` 0.3.0、`crdt/regress_test.mbt` |
| 数字硬不硬 | 线格式 1.10 字节/字符；两万字文档敲一个字上线 **21 字节**（整份快照 20,022）；同批操作 JSON 要 **52×** 字节 | `moon run cmd/main -- bench` |
| 能不能上手 | 在线 Demo（双窗格断网演示 + 两个真标签页协作），页面里跑的就是本库编译出的 JS | https://hanserweek.github.io/moonweave/ |
| 工程卫生 | 三平台 CI 全绿、`--deny-warn`、`moon fmt` 无差异、语义化提交、Apache-2.0 | `.github/workflows/` |

## 三十秒验证

```bash
moon test                                              # 76 个测试
moon run cmd/main -- demo                              # 三副本断网再重连，指纹一致
moon run cmd/main -- fuzz                              # 200 组种子，每组 24 种投递顺序
moon run cmd/main --release --target wasm-gc -- bench   # 性能与线格式体积对照表
```

浏览器里更好的验证：打开 https://hanserweek.github.io/moonweave/ ，点"断开网络"，
两个窗格各写一句，再点"恢复连接" —— 两句都在，顺序确定。然后点"新开一个标签页"，
两个真标签页会互相同步，状态行里的指纹始终一致。

## 读代码的顺序

1. `crdt/doc.mbt` 的 `integrate_ins` —— 整个算法的核心，约 40 行。
2. `crdt/doc.mbt` 的 `opid_lt` —— 决胜规则为什么必须是 `(client, seq)` 全序。
3. `crdt/undo.mbt` 的 `exec_add` —— 撤销为什么是"复活墓碑"而不是"发反操作"。
4. `session/session.mbt` 的 `missing_ops` —— 增量同步为什么不能用状态向量。
5. `cmd/main/fuzz.mbt` —— 收敛性是怎么被机器检查的。
6. `codec/encode.mbt` —— 1.10 字节/字符是怎么来的。

## 已知局限（不藏）

墓碑不回收（长会话内存随编辑量增长）、只有纯文本、presence 不持久、`Doc::text()`
是 O(n)。逐条说明和可选方案见 [DESIGN.md](DESIGN.md) 第 4 节。
