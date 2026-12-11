# MoonWeave

**MoonBit 写成的 local-first 协同文本引擎**：一个带完整二进制线协议的序列 CRDT 库，附带三副本演示、跨标签页实时协作、字节级编码器、属性模糊测试与基准测试。

[![check](https://github.com/HanserWeek/moonweave/actions/workflows/stable_check.yml/badge.svg)](https://github.com/HanserWeek/moonweave/actions/workflows/stable_check.yml)
[![release](https://img.shields.io/github/v/release/HanserWeek/moonweave)](https://github.com/HanserWeek/moonweave/releases)
[![license](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![tests](https://img.shields.io/badge/tests-81%20passing-brightgreen.svg)](README.md#测试)
[![wire](https://img.shields.io/badge/wire-1.1%20byte%2Fchar-informational.svg)](docs/WIRE.md)

> 一句话：两个人断网各写一段，重连后文本自动合并成同一份，不需要服务器裁决，也不需要"最后写入者获胜"这种会丢字的策略。

**[▶ 在线试一试](https://hanserweek.github.io/moonweave/)** —— 浏览器里两个副本并排，点"断开网络"各写一段，再"恢复连接"看它们合并。页面里跑的合并逻辑是 MoonBit 编译成 JavaScript 的同一份代码。

**[⚡ 三分钟评审摘要](docs/REVIEW.md)** · **[🧩 API 速览](docs/API.md)** · **[📋 参赛提交材料](SUBMISSION.md)** · **[🎬 演示脚本](DEMO.md)** —— 只看一页：解决什么问题、凭什么可信、怎么在 30 秒内自己验一遍。

![浏览器演示](docs/demo.jpg)

---

[![mooncakes](https://img.shields.io/badge/mooncakes-HanserWeek%2Fmoonweave-blue)](https://mooncakes.io/assets/HanserWeek/moonweave/0.9.0.json)

```bash
moon add HanserWeek/moonweave
```

## 为什么做这个

协同编辑的现实问题是：网络会断、延迟会抖、服务器可能不在。传统方案把"最终顺序"交给服务器裁决，离线编辑只能靠"谁最后提交谁说了算"，代价是别人的字被覆盖。

MoonWeave 走 local-first 路线：**每次按键就是一条不可变的操作（operation）**，操作可以在任意时刻、以任意顺序到达任意副本，合并结果只取决于操作集合本身，与到达顺序无关。于是：

- 断网期间照常编辑，重连后自动收敛；
- 没有中心服务器，点对点交换增量即可；
- 同一条操作重复投递不会重复生效（幂等）；
- 合并结果可验证：所有副本的文本指纹一致。

## 特性

| 能力 | 说明 |
| --- | --- |
| 序列 CRDT 文本 | 每条插入操作携带 `origin` / `right_origin` 双锚点，冲突按副本号决胜，收敛与到达顺序无关 |
| 墓碑保序 | 删除只打墓碑标记，锚点永远有效，不会因为删除导致后续合并错位 |
| 乱序自愈 | 锚点未到的操作进入待定队列，缺口补上的一刻自动并入（`pending` 计数可见） |
| 状态向量增量同步 | 只发对端缺的操作；空增量不发帧（元数据也一起比对） |
| LWW 元数据槽 | 光标、标题、用户名等附带信息用 Lamport 时钟 + 副本号做最后写入者获胜 |
| 紧凑二进制协议 | varint + ZigZag + 连续插入/删除的 run-length 压缩，实测 **1.10 字节/字符** |
| 快照与分享 | 整个文档可编码成 hex 字符串，复制粘贴即可分享，`absorb` 校验后还原 |
| 无 panic 解码 | 随机字节、按位翻转、逐前缀截断三种模糊测试下解码器只会返回错误 |
| 跨标签页实时协作 | 浏览器 Demo 用 BroadcastChannel + localStorage 在真实标签页之间传帧，合并仍在 MoonBit 里 |
| 格式（富文本属性） | 粗体/斜体/代码等字符级属性，按 `(client, seq)` 的 LWW 决胜；清除留墓碑不删条目，乱序到达也收敛（`to_html()` 渲染） |
| 墓碑回收 | `Session::compact()` 在全体副本收敛后把历史折叠成一个 base：墓碑归零、快照变小；跨代重连走 `Session::rejoin`（快照替换 + 对齐 id 空间），用增量会被测试挡住 |
| 属性模糊测试 | 4 副本随机编辑/删除/格式化/撤销/快照/部分投递，24 组投递顺序验证顺序无关性；`minimize` 能把失败缩到最短前缀 |

## 快速开始

```bash
git clone https://github.com/HanserWeek/moonweave
cd moonweave
moon test                    # 124 个测试
moon run cmd/main -- demo    # 三副本离线编辑 → 重连合并
moon run cmd/main -- wire    # 线格式体积与往返校验
moon run cmd/main -- chaos   # 50 个随机分区种子的收敛压测
moon run cmd/main -- fuzz    # 属性模糊测试：200 组种子 + 乱序重放
moon run cmd/main -- minimize 2  # 把某个种子的顺序依赖缩到最短前缀
moon run cmd/main -- bench   # 热路径基准 + 压缩前后的体积对比
moon run cmd/main -- compact # 墓碑回收：折叠历史前后的字节数，以及折叠后有人重连
moon run cmd/main -- format  # 两人离线给同一段文字加不同格式，重连后得到同一份文档
moon run examples            # 三个十行用法：断网合并 / 快照往返 / 五人房间
moon run examples/offline-notes -- new 101   # 一个能塞进 txt 的笔记（见 examples/offline-notes/README.md）
```

作为依赖使用（mooncakes）：

```bash
moon add HanserWeek/moonweave
```

```moonbit
///|
test "two replicas merge after being offline" {
  let alice = @moonweave.room("design-doc", ["alice", "bob"])
  alice.type_text("alice", 0, "wire protocol: ")
  alice.type_text("bob", 0, "draft ")
  ignore(alice.sync_all())
  assert_true(alice.converged())
}
```

完整可运行的三个例子在 [`examples/main.mbt`](examples/main.mbt)（`moon run examples`），从"两个副本"到"五个副本一间房"各十行左右。

## 演示输出（真实抓取）`moon run cmd/main -- demo`：三个副本共同写完一段话，然后**全部断网**各自编辑，再重连。

```text
--- after the shared paragraph ---
session pair-programming
replica     chars   tombstones  pending     fingerprint
alice             43         0         0  5d1b5d92
bob               43         0         0  5d1b5d92
carol             43         0         0  5d1b5d92
2 frames, 112 bytes on the wire, converged=true

--- everyone goes offline ---
  type alice @0 "The quick brown fox jumps over the lazy dog" (43 ops)
  type alice @45 " twice" (6 ops)
  delete bob @4 x6 (6 ops)
  type carol @0 "# note " (7 ops)
  meta alice cursor=45
  meta bob cursor=4

--- reconnecting ---
sync rounds: 2
  sync alice -> bob: 43 ops, 56 bytes
  sync alice -> carol: 43 ops, 56 bytes
  sync bob -> alice: 7 ops, 26 bytes
  sync carol -> bob: 7 ops, 23 bytes
  ...

session pair-programming
replica     chars   tombstones  pending     fingerprint
alice             50         6         0  6bde9dc5
bob               50         6         0  6bde9dc5
carol             50         6         0  6bde9dc5
8 frames, 278 bytes on the wire, converged=true

merged text:
  # note The brown fox jumps over the lazy dog twice
```

三次并发的编辑（alice 在开头重写、bob 删掉 6 个字符、carol 在开头插入标题）被合并成一份，三副本指纹一致：`6bde9dc5`。

`moon run cmd/main -- wire`：

```text
paragraph: 148 characters
operations: 148
wire bytes: 163
bytes per character: 1.10
frame prefix: 4d57010001019401040000000094014d6f6f6e57656176652...
round trip text equal: true
round trip fingerprint: 9630c04e == 9630c04e
snapshot bytes: 167
a naive fixed record of 17 bytes per op would need 2516 bytes
```

148 个字符的段落压成 163 字节；若按"每条操作固定 17 字节"的朴素写法需要 2516 字节，**省掉 93%**。

`moon run cmd/main -- bench` 最后两块把"省"量化成可核对的对照表（同一批操作，同一台机器）：

```text
encoding the same 1000 operations (bytes)

encoding                           bytes   ratio
binary delta (this library)         1015     1.0x
naive JSON of the ops              52778      52x
binary snapshot of the doc          1019     1.0x
naive JSON snapshot                53796      53x

what one sync frame costs on a 20,000 character document

frame                              bytes   vs snapshot
full snapshot                      20022         1x
1 keystroke delta                     21     953.4x
200 op burst delta                   223      89.8x
```

两万字的文档里敲一个字，上线只有 **21 字节**（整份快照 20,022 字节）—— 这就是"增量同步"在一帧里的真实价格。

## 富文本：格式也是可合并的

协同编辑器最后都会撞上同一个问题：两个人同时给同一段文字加格式怎么办？区间式的做法（"从第 3 到第 9 个字符是粗体"）在网络抖动时必然错位，因为区间是位置，位置会变。

MoonWeave 把格式做成**字符级属性**：一条 mark 操作携带 `key`、`value` 和一串**字符 id**，而不是区间。字符 id 在任何副本上都是同一串，所以格式化永远落在同一批字符上。两个值冲突时，比较 `(client, seq)` —— 这是所有副本都能独立算出的全序，不需要服务器说谁先到。

`moon run cmd/main -- format`：

```text
--- shared text ---
  collaborative editing
  html: collaborative editing

--- both go offline and format the same span differently ---
  alice: bold over [0,13)        (1 op)
  bob  : italic over [9,16)      (1 op)
  bob  : clear bold over [0,13)  (1 op)
  alice locally: <b>collaborative</b> editing
  bob   locally: collabora<i>tive ed</i>iting

--- reconnect ---
  sync rounds: 2
  alice: collabora<i>tive ed</i>iting
  bob  : collabora<i>tive ed</i>iting

both replicas agree, without asking anyone who was first.

--- snapshot round trip ---
  22 operations, 69 bytes
  html after reload: collabora<i>tive ed</i>iting
  same as live: true

--- wire cost of one mark ---
  8 characters          : 21 bytes
  a mark over 4 of them : 23 bytes
```

alice 在离线时把前 13 个字符加粗，bob 在同一段时间里加斜体、**又撤销了加粗**。重连后两边都是 `collabora<i>tive ed</i>iting`：bob 的"清除"带着更大的 `(client, seq)`，所以它压过 alice 的加粗 —— 每个副本都独立算出同样的结论。

这一块踩到并修掉了两个真 bug，都写在 `docs/DESIGN.md` 第 4 节：

1. **清除不能删条目**。第一版把被清除的属性直接从 map 里删掉，于是"旧 mark 晚到"时发现没有对手，又把属性点亮了 —— 合并结果依赖到达顺序。现在清除写成空值墓碑，值本身参与 LWW 比较。
2. **折叠历史时 mark 的 seq 起点算错**。`compact` 时用"已走过的字符数"当偏移，导致接收端把前面几段的格式当成重复操作丢掉。现在先数一遍全长再发。

`to_html()` 是这一层的渲染出口：同一份文档给出同样的 HTML，块级元素和列表暂不支持（见 `docs/DESIGN.md` 的"已知局限"）。

## 多标签页实时协作

在线 Demo 里还有第三张卡片：**不是两个窗格模拟，而是真的两个浏览器标签页**。每个标签页是一个独立副本，用 `BroadcastChannel` 传帧、`localStorage` 做离线存档，两条连接上流动的帧就是本库的二进制格式，合并逻辑仍然是 MoonBit 编译出来的那份代码。

![跨标签页协作](docs/tabs.png)

- 打开两个标签页，任一页打字，另一页立刻跟着变；
- 关掉标签页再打开，`localStorage` 把它从上次离开处恢复（截图里那句"从上次离开处恢复 10 个操作"）；
- 状态行显示 `字符 / 墓碑 / 待定 / 指纹 / 收发帧数`，两个标签页的指纹始终一致；
- 光标位置走 LWW 元数据槽，对端光标以彩色标签实时显示；
- 撤销/重做只作用于本标签页自己的编辑（每步一批），撤销的删除会把字符原地复活 —— 这条路径正是下面那个模糊测试逼出来的算法修复。

### 跨设备协作：一个不解析协议的中继

`BroadcastChannel` 只在同一个浏览器里通。要让两台机器协作，Demo 里还有一条**真正走网络**的路：卡片里填中继地址、点"连接中继"，两端就通过 SSE 互转帧。

中继的实现只有 40 行 Node（`web/relay.mjs`），它**不认识这个协议**：`POST /frame` 收到什么就 SSE 广播给其他连接，不解析、不合并、不存状态。这正是"合并逻辑在客户端"最硬的一条证据 —— 一个只会转发的哑管道，也足以让两份副本收敛。

```bash
moon build --target js --release
node web/relay.mjs                     # 默认 :8787，也服务 index.html 与 web.js
# 两台机器各自打开 http://<中继主机>:8787/index.html，都点"连接中继"
```

不带浏览器也能验证这条链路：`node web/relay_smoke.mjs` 会起中继、连 SSE、POST 一帧黄金样例、断言原样收回（CI 里就在跑这一步）。

## 架构
```mermaid
graph TD
  subgraph 用户层
    F["moonweave<br/>(门面: sync_pair / share / absorb / room)"]
    CLI["cmd/main<br/>demo · wire · chaos · bench · trace"]
  end
  subgraph 库层
    S["session<br/>多副本房间 + 字节计数"]
    C["codec<br/>varint · run-length · 帧 · hex"]
    D["crdt<br/>Doc · Op · 集成规则 · 待定队列"]
  end
  F --> S
  F --> C
  F --> D
  S --> D
  S --> C
  CLI --> F
```

| 包 | 职责 | 主要 API |
| --- | --- | --- |
| `crdt` | 复制文档本体：生成操作、集成远端操作、墓碑、元数据、状态向量 | `Doc::new` `insert` `insert_char` `type_text` `delete` `apply_op` `apply_batch` `ops_since` `state_vector` `fingerprint` `pending` `check_invariants` `order` `compact` `epoch` `base_vector` |
| `codec` | 二进制线格式：变长整数、字符、字符串、帧、hex | `encode_delta` `encode_snapshot` `decode` `decode_lenient` `to_hex` `from_hex` `Reader` |
| `session` | 命名房间、随机同步、统计与报告 | `Session::new` `join` `type_text` `sync` `sync_all` `report` `converged` |
| `moonweave` | 一次性导入的门面 | `pull` `sync_pair` `sync_all` `share` `absorb` `room` |

### 三个关键设计

**1. 锚点是条目级（item level），不是"可视邻居级"。**
插入时 `origin` 取插入点前一个**条目**（可能是墓碑），`right_origin` 取该条目的直接后继（同样可能是墓碑）。这一点是收敛性的根基：如果锚点只认"可见字符"，那么"删掉刚输入的字，又在同一位置再输入一个字"会产生两条锚点完全相同的操作，同副本的两条操作再也无法排定先后 —— v0.1 正是这样在 50 个随机分区中有 4 个没能收敛。修正后 `chaos` 50/50 全部收敛，并被 `crdt/order_test.mbt` 的两万次乱序重放牢牢钉住。

**2. 集成是"扫描 + 冲突窗口"，不依赖到达顺序。**

```moonbit
let mut left = origin            // 从 origin 之后开始找
let mut cur = origin.right
while cur != right_origin {
  if cur.origin == mine.origin {
    if (cur.id.client, cur.id.seq) < (mine.id.client, mine.id.seq) {
      left = cur                                             // 同源兄弟按 (副本号, 序号) 排序
    } else if cur.right_origin == mine.right_origin {
      break                                                  // 右侧锚点相同 → 插在它前面
    }
  } else if cur.origin 位于已扫描集合中 {
    if cur.origin 不在冲突窗口内 { left = cur }
  } else { break }
  cur = cur.right
}
```

只比副本号是不够的：同一个副本"打字 → 删掉 → 在原地再打一个字"会留下两条**同源同副本**的兄弟条目，副本号分不开它们，先后就只能取决于到达顺序。加上序号做第二关键字后，这种兄弟关系才有确定次序（`crdt/regress_test.mbt` 第一条用例）。

**3. 撤销的复活贴着墓碑落位。**
撤销一次删除，不是按"删除当时的左右邻居"重新播种字符 —— 那套锚点可能已经被别人插过东西，复活出来的字符会跟着到达顺序漂移。正确做法是把 `right_origin` 钉在那条墓碑自身上、`origin` 取墓碑当前左邻：新字符唯一可能的位置就是"紧贴墓碑之前"，没有第二个条目能抢这个位置，乱序投递也落回原地（`crdt/regress_test.mbt` 第二条用例）。

**4. 一切可验证。**
`fingerprint` 是文本 + 长度 + 状态向量的 FNV-1a 32 位摘要，两副本指纹相同即状态相同；`check_invariants` 交叉校验可见长度、墓碑数与链表结构；解码器在模糊测试下只返回 `CodecError`，不会 panic。

## 线协议一览

```
帧 = magic(2) version(1) kind(1) clientCount(varint) clientId(varint)* 
     opCount(varint) op*
op = TAG_INSERT | TAG_DELETE | TAG_META | TAG_RUN | TAG_DELRUN  + 载荷
```

- 整数用无符号 varint；带符号差值用 ZigZag（`(v << 1) ^ (v >> 31)`）。
- 字符按码点 varint 编码（ASCII 1 字节，常见汉字 3 字节）。
- `TAG_RUN`：同一副本、`seq` 连续、`origin` 链式、`right_origin` 相同的一串插入压成一个游程，逐条只剩 1 字节开销；删除同理。
- 客户端表把 8 字节的 `OpId` 压成 1 字节索引；跨副本引用的 `origin` 也会被收集进表，否则解码会报 `BadClient`。

'字节级细节、错误码与样例 hex 见 [docs/WIRE.md](docs/WIRE.md)。

### 跨实现验证：文档能不能当规格用

"格式有文档"这句话，只有别人照着文档写出解码器才算数。所以仓库里有一份**不共享任何代码**的第二实现：
[`tools/wire_peek.mjs`](tools/wire_peek.mjs) —— 只读 `docs/WIRE.md` 写出来的 JavaScript 解码器（无生成代码、无移植、无抄来的辅助函数）。

```bash
moon run cmd/main -- frames 1  > f1.hex    # 固定场景：每种 tag 各来一次，含 mark
moon run cmd/main -- dump 1    > f1.dump
node tools/wire_peek.mjs f1.hex > j1.dump
diff -u f1.dump j1.dump                    # 必须是空

moon run cmd/main -- frames 40 > frames.hex  # 40 组种子 × 9 帧 = 360 个真实帧
moon run cmd/main -- dump 40   > moon.dump   # MoonBit 解码器恢复出的全部操作
node tools/wire_peek.mjs frames.hex > js.dump
diff -u moon.dump js.dump                  # 必须是空
```

两边打印同一套规范行（`FRAME kind=… ops=…` / `INS client=1 seq=0 left=none char=U+0068` /
`MARK client=2 seq=1 key=b value=1 targets=2`），CI 里跑这两组 `diff`：**文档与编码器一漂移，构建就红**。

写这个工具的过程中它自己抓出三处真问题：帧头的 `opCount` 数的是操作数而不是记录数；客户端表每行
只有一个 `clientId`，文档里多写了个 `startSeq`；以及 0.8.0 加 `TAG_MARK` 时它当场拒绝了 v2 帧 ——
一个"只读文档的人"在不读实现的前提下发现规格变了，这正是它存在的理由。

## 性能

`moon run cmd/main -- bench`，wasm release 构建，同机重复测量取均值：

| 基准 | 均值 | 吞吐 |
| --- | --- | --- |
| 本地输入 1000 字符 | ≈0.8 ms | ≈1.3 M 字符/秒 |
| 集成 1000 条远端操作 | ≈0.2 ms | ≈5 M 操作/秒 |
| 编码 1000 字符增量 | ≈60 µs | ≈17 M 字符/秒 |
| 解码 1000 字符增量 | ≈50 µs | ≈20 M 字符/秒 |
| 合并两个 500 字符副本 | ≈0.25 ms | ≈4 k 次合并/秒 |
| 压缩 4000 字符（1500 个墓碑） | ≈0.8 ms | ≈5.2 M 字符/秒 |

（同一台机器多次测量会有 ±10% 抖动，所以这里写量级；精确数字跑一遍 `bench` 就有，表格随代码一起变。）

实现在两处做了针对性优化：可见长度缓存（`Doc::len` O(1) 而不是每次全表遍历），以及**尾部追加快路径**（打字是最常见操作，`pos == len` 时直接取链表尾为锚点，跳过定位扫描）。这两项让 1000 字符连续输入的耗时从 7.2 ms 降到 0.77 ms。

## 测试

```
moon test          # 124 个测试全绿
```

| 层次 | 覆盖内容 |
| --- | --- |
| 单元 | 插入/删除/切分、墓碑保锚、空操作、幂等重投、状态向量语义、LWW 元数据 |
| 并发 | 同位置插入、同锚点并发插入、删除与插入并发、倒序投递自愈、截断增量进入待定队列 |
| 随机 | 三副本 40 组随机会话（含机会式部分同步）始终收敛 |
| 乱序重放 | 60 组随机历史 × 16 次随机投递顺序，全部得到同一份文本（`crdt/order_test.mbt`） |
| 格式 | 同一段时间并发加粗/加斜体/清除、清除晚到不复活、新值压过墓碑、格式随折叠与快照往返（`crdt/marks_test.mbt`） |
| 属性模糊 | 4 副本 × 120 步随机编辑/删除/格式化/撤销/快照/部分投递 × 200 组种子，每组再验 24 种投递顺序（`cmd/main/fuzz.mbt`） |
| 回归 | 模糊测试抓到的三个顺序依赖缺陷，各自压成 5 行可读用例（`crdt/regress_test.mbt`） |
| 编解码 | 空帧、全类型帧、快照往返、逐字节损坏、随机字节、逐前缀截断 —— 只允许返回错误 |
| 线格式 | 148 字符段落往返后文本与指纹一致；`golden_test.mbt` 用两条 hex 快照钉住 `version = 1` 的字节布局，改编码器不改版本号就变红 |
| 端到端 | 门面 `sync_pair` / `share`+`absorb` / `room`，以及 `chaos` 50 个分区种子 |
| 重开快照 | 重开自己的快照后继续打字、重开别人的快照、连续两次重载指纹一致（`session/reload_test.mbt`） |
| 应用面 | `examples/offline-notes`：副本号、fork、合并收敛，以及"不 fork 就会丢"的反例 |

失败即抛弃：任何一条不收敛，`moon test` 与 CI 直接红。

模糊测试工具链的用法、三个缺陷的来龙去脉见 [docs/TESTING.md](docs/TESTING.md)；
每个取舍"为什么不是另一种做法"（含被否决的 OT、LWW、邻居锚点、状态向量）见 [docs/DESIGN.md](docs/DESIGN.md)。

## 目录结构

```text
crdt/      Doc / Item / Op / 集成与待定队列 / 撤销 / 顺序无关性与回归测试
codec/     varint / 编码 / 解码 / hex / 模糊测试
session/   房间、同步调度、统计报告、增量补齐（missing_ops）
cmd/main/  demo · wire · chaos · bench · fuzz · minimize · trace · collab · persist · compact · format
web/       浏览器 demo：双窗格断网演示、快照导入导出、跨标签页实时协作、中继
examples/  十行用法（断网合并 / 快照往返 / 五人房间）与 offline-notes 单文件笔记
docs/      算法 / 线格式 / 测试方法 / 设计取舍 / 评审摘要
```

## 路线图

- [x] 浏览器端 demo：MoonBit 编译到 JS + 双窗格实时同步
- [x] 跨标签页协作：BroadcastChannel 传输 + localStorage 离线存档
- [x] 属性模糊测试与失败最小化工具
- [x] 跨设备协作：40 行哑中继（SSE + POST），带无浏览器的冒烟测试
- [x] 线格式冻结：金样字节测试 + 版本兼容承诺
- [x] 富文本属性（加粗/斜体/代码）挂在字符上，复用同一套锚点，清除也走 LWW
- [ ] 格式的区间压缩（现在一条 mark 按字符发 id，500 字符的 mark ≈1.5KB）
- [ ] 块级结构（标题、列表）与标记语义（链接目标）
- [ ] WASM 宿主（`wasm-gc` 产物直接供宿主调用，而不是编一路 JS）
- [x] 墓碑回收：全体副本状态向量一致时折叠历史（`Session::compact`，见 DESIGN.md 2.9）
- [ ] 与 Yjs / Automerge 的互操作编码（只读导入）

![证据：断网两边各写、恢复后收敛成同一份文本，下面是热路径实测数字](docs/evidence.png)

## 定位：它在生态里补哪一块

MoonBit 生态里已经有 UI 框架、编译后端、数据格式、领域库，但**没有"文档状态如何在无服务器、
会断网、会乱序的环境下收敛"这一层**。任何多端应用都会撞上它：服务端裁决断网就瘫痪，时间戳覆盖
会吞掉别人的输入，整份文档广播在移动端不可接受。

MoonWeave 就是这一层：CRDT 内核 + 状态向量增量 + 紧凑线格式 + 快照压缩，全部在 MoonBit 里实现，
编译到原生 / WASM / JS 四个后端。它不和应用项目抢赛道 —— UI 框架需要协同，但 UI 框架本身不解决
合并语义。

- 与同批获奖项目的关系、适用场景与明确不适用场景：[`docs/POSITIONING.md`](docs/POSITIONING.md)
- 申报书（可直接粘贴到提交表单）：[`docs/SUBMISSION.md`](docs/SUBMISSION.md)

## 参考与致谢

- YATA 序列 CRDT 的集成规则（Yjs 的 `Item.integrate`）—— 本文档第 1 节的"条目级锚点"正是该算法能够收敛的前提。代码没有移植 Yjs：数据结构、线格式、CLI 与浏览器适配都是按 MoonBit 重写的。
- Automerge 的状态向量增量同步思路。
- MoonBit 官方 `core/bench` 提供计时与统计工具。

## 许可证

Apache-2.0，见 [LICENSE](LICENSE)。
