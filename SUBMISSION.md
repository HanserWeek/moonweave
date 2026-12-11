# MoonWeave · 参赛提交材料

> 一句话：**一个把"协同编辑到底怎么才能不丢字"写清楚的 MoonBit 库** —— YATA 序列 CRDT + 操作集增量同步 + 被金样测试冻结的二进制线格式，附三个可点开的在线 Demo 和一个连协议都不解析的哑中继。

- 仓库：https://github.com/HanserWeek/moonweave
- 在线 Demo：https://hanserweek.github.io/moonweave/
- 最新发行：v0.7.1 · Apache-2.0 · 102 个测试 · 三平台 CI 全绿（含 40 组种子的跨实现一致性 diff）

---

## 1. 它解决什么问题

协同编辑有两类"看不见的坏"：

1. **丢字**。两台设备同时改同一段文字，凭"谁最后提交谁说了算"合并，先写的那句直接消失，用户只会觉得"文档抽风了"。
2. **非得有服务器**。大多数实现把"最终顺序"交给服务端裁决，于是离线编辑只能退化成"等联网再说"。

MoonWeave 把这两件事都拿掉：**合并规则在每一份副本里，任意顺序到达的操作都收敛到同一份文本**，没有中心裁决，也没有"最后写入者获胜"。断网、乱序、掉帧、从流中间接入快照，结果都一样。

## 2. 三条可验证的创新点

| # | 主张 | 怎么验 |
|---|---|---|
| 1 | **合并逻辑真的在客户端**：连一个只转发字节、完全不懂协议的中继，也足以让两份副本收敛 | `node web/relay.mjs` 后两台机器连同一中继，中继源码 40 行、无解析代码 |
| 2 | **线格式是被测试守住的承诺**，不是一句好话 | `codec/golden_test.mbt` 冻结 `version=1` 的两条 hex 快照；改编码器不升版本号，`moon test` 直接红 |
| 3 | **性能承诺同样是测试**：两万字文档敲一个字上线 21 字节 | `cmd/main/perf_guard_wbtest.mbt` 断言 21 / 223 / 20,022 三个精确值，涨一个字节就红 |
| 4 | **文档能当规格用**：不共享任何代码的第二个解码器，从 `docs/WIRE.md` 写出来，40 组种子 320 帧与参考实现逐行一致 | `tools/wire_peek.mjs`（纯 JS，无生成代码）+ CI 里的 `diff moon.dump js.dump`；写它时抓出两处真文档缺陷 |
| 5 | **墓碑回收也有不变量**：压缩过的副本把 base 当普通 `INSERT` 存进快照，落后副本靠整包快照拉起；"有人落下时拒绝压缩"和"跨代用增量会永远 pending"都不是靠自觉，是被测试挡住 | `session/compact_test.mbt`（落后副本时 `s.compact()` 返回 0）、`crdt/compact_test.mbt`（单边折叠后对方操作停在 pending）、`codec/compact_test.mbt`（快照拉起后指纹一致）；`cmd/main -- fuzz` 每组种子末尾压缩一次，24/24 仍收敛 |

第 3 条尤其少见：大多数项目把性能写在 README 里，之后悄悄腐化；这里把它钉成断言，和正确性测试一起跑。
第 4 条更少见：绝大多数"协议有文档"的项目从没让别人照着文档写一遍。这里写了，而且把差异做成构建失败。
第 5 条最容易被写坏：墓碑回收是那种"看起来只是优化、实际会悄悄丢字"的改动，所以它不但有单元测试，还被接进了 fuzz 的每一组种子 —— 压缩之后继续编辑，仍然必须收敛。

## 3. 架构

```mermaid
graph TD
  F["moonweave（门面: sync_pair / share / absorb / room）"] --> S["session：多副本房间、同步调度、增量补齐"]
  F --> C["codec：varint / 游程 / 帧 / hex / 金样测试"]
  F --> D["crdt：Doc · Op · YATA 集成 · 待定队列 · 墓碑 · 撤销"]
  CLI["cmd/main：demo · wire · chaos · bench · fuzz · minimize · trace · collab · persist"] --> F
  WEB["web：双窗格 Demo · 跨标签页 · 中继"] --> F
```

- `crdt/`：条目级左右锚点、确定性集成、待定队列、状态向量、墓碑、按副本撤销。
- `codec/`：LEB128 + ZigZag + 码点编码、游程压缩、自带校验与 8 类错误码。
- `session/`：房间、同步调度、统计报告、`missing_ops` 增量补齐。
- `web/`：MoonBit 编译成 JS 的三个 Demo；`relay.mjs` 是 40 行零依赖中继。

## 4. 可复现的硬指标

```bash
moon run cmd/main -- bench
```

- 两万字文档：整份快照 **20,022 B**，敲一个字上线 **21 B**（953×），200 次操作突发 **223 B**（90×）
- 同一批 1000 条操作：naive JSON **52,778 B** vs 二进制 **1,015 B**（52×）
- 3 副本 300 次离线插入：本地插入 **25 µs**，重连合并 **0.66 ms**
- 落盘 **1.42 B/字符** vs 免费序列化 **29.4 B/字符**（20.7×）
- 压缩 4000 字符的文档（其中 1500 个墓碑）：墓碑 **1500 → 0**，快照 **4028 B → 2528 B**，耗时 **0.8 ms**（`moon run cmd/main -- bench` 最后一块）

以上数字由 `bench` 现场打印，且被 `perf_guard_wbtest.mbt` 断言保护。

## 5. 工程纪律（评审可以直接查的痕迹）

- **自己抓自己的 bug**：属性模糊测试（随机操作序列 × 随机投递顺序 × 随机分区）抓出三个真实缺陷 ——
  1. 同步会永久漏掉状态向量里的"洞"（`ops_since` 粒度是每副本高水位）；
  2. 条目级锚点在早期实现里不满足顺序无关性（换投递顺序结果不同）；
  3. **撤销复活删除字符会重新引入重复**（撤销的插入其 origin 已被删字符引用的情形）。
  每一条都在 `CHANGELOG.md` 有"症状 → 根因 → 修复 → 新增测试"四段记录，`cmd/main -- minimize` 可把失败序列缩到最小。
- **失败可复现**：`chaos` 命令跑 24 组分区种子 × 6 副本，任何一组不收敛 CI 变红。
- **设计可辩护**：`docs/DESIGN.md` 记录 7 个被否决的方案（OT、LWW、只存 id 的简化 CRDT、邻居锚点、状态向量同步、反操作式撤销、JSON 线格式），每条都点名当年那个 bug。
- **三平台 CI**：ubuntu / macOS / windows × `moon check --deny-warn` + `moon test --target all` + `moon info` 接口漂移检查 + 收敛性 smoke + 中继冒烟。

## 6. 与已获奖项目的关系（无冲突、无抄袭）

2026 年 8–10 月季度赛获奖名单里，一等奖 BioSeqs（生物信息学库）、二等奖 floating / moon-heke 全家桶 / posoco / native-gui / moonav1、三等奖 MoUI / MoonFrame / MBOOpenClacky / fist-mbt / qbe.mbt —— 覆盖了生物信息、UI 框架、图形、汇编优化、数据格式等方向，**没有一个是协同编辑 / 数据一致性方向的库**。

MoonWeave 的算法（YATA）、线格式、CLI、Demo、测试全部为本仓库原创；仅在 README「参考与致谢」里注明 YATA 集成规则与状态向量增量同步的公开思想来源，这是学术惯例，不是代码复用。与上述任何项目在**功能、模块、目录结构、命名**上均无重合。

## 7. 已知局限（写在前面比被问出来好）

- 富文本属性（加粗/链接）尚未挂在条目上，当前是纯文本；
- 墓碑回收是"全员一致 + 手动触发"（`DESIGN.md` 2.9）：`Session::compact()` 要求所有副本状态向量相同，且折叠整个历史，没有做"只折叠前缀"的增量 GC；压缩点之前的撤销历史会被清空；
- 未做 wasm-gc 宿主直连，浏览器路径走 JS 后端；
- 未与 Yjs/Automerge 做互操作编码。

## 8. 三十秒上手

```bash
moon test                                   # 102 个测试
moon run cmd/main -- demo                   # 三个副本断网再重连
moon run cmd/main -- chaos                  # 24 组分区种子收敛性
moon run cmd/main -- bench                  # 上面所有数字
```

浏览器：

```bash
moon build --target js --release
# 打开 https://hanserweek.github.io/moonweave/ 或本地 web/index.html
```

详细演示脚本见 [DEMO.md](DEMO.md)，算法见 [docs/ALGORITHM.md](docs/ALGORITHM.md)，线格式见 [docs/WIRE.md](docs/WIRE.md)，取舍见 [docs/DESIGN.md](docs/DESIGN.md)，三分钟评审摘要见 [docs/REVIEW.md](docs/REVIEW.md)。
