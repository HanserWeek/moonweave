# Changelog

本项目遵循语义化版本。每次发布都要求：`moon check --deny-warn` 无警告、`moon test` 全绿、
`moon fmt` 无差异、`chaos` 全部分区种子收敛、`fuzz 200` 全部种子成立。

## 0.9.0 — 2026-12-11

已发布到 mooncakes：`moon add HanserWeek/moonweave`。

**文档**：新增 docs/POSITIONING.md（与同批获奖项目不重叠的论证、适用/不适用场景、与 Yjs /
Automerge 的差异）与 docs/SUBMISSION.md（按赛事"项目申报书样本"结构填好的申报书）；README
加「定位：它在生态里补哪一块」一节并链接两份文档。

## 0.9.0 — 2026-12-11

**CI**：优化模式门禁改为 wasm-gc + js，native 只跑 debug。moonc v1.0.0-rc2 的 native
release 有 5 个 codec 用例漂移（快照末字节差一、v1 兼容帧解出 i! 而非 h!），同一提交
在 native debug 与 wasm-gc/js release 全绿；crdt/delete_pos_test.mbt 已排除删除位置语义
这一类原因，说明问题在 codec 编解码路径而非文档模型。上游修复后一行改回
--target all --release，说明见 docs/TESTING.md。

**测试**：新增 crdt/delete_pos_test.mbt（8 个用例）——此前全套 delete 都是 pos == count，
正好盖住"定位塌回 0"这类缺陷；现在头、中、尾、等值、越界、以及删除操作指向的具体条目
各有一条断言。

## 0.8.0 — 2026-12-11

**格式也能合并**：粗体、斜体、代码这些属性不再是"位置区间"，而是挂在字符 id 上；两个人在离线
状态下给同一段文字加不同格式，重连后得到同一份文档，且不需要谁先谁后的裁决。

- 新：`crdt/marks.mbt` —— `Doc::mark(pos, count, key, value)` 产生一条 mark 操作，`value` 为空
  串表示清除；`Doc::attrs_at` / `attrs_of` / `attr_keys` / `to_html` 是读侧。
- 线格式升到 **v2**：新增 `0x06 TAG_MARK`（`key`、`value`、`targetCount`、`(client, seq) × n`）。
  v1 的快照与增量仍然照读，`BadVersion` 现在只拒"既不是 2 也不是 1"的版本字节。
- 修（真 bug，模糊测试抓的）：**清除属性时不能删条目**。第一版把被清除的 key 从 map 里移除，
  于是"旧 mark 晚到"时发现没有对手，又把属性点亮，合并结果依赖到达顺序。现在清除写成空值
  墓碑并参与 LWW 比较，渲染跳过空值。
- 修（真 bug）：`compact` 的 base 补发 mark 时用"已走过字符数"当 seq 起点，接收端把前面几段
  的格式当重复操作丢掉。现在先数全长再发。
- 新：`Session::format(peer, pos, count, key, value)`；`cmd/main -- format` 演示两人离线
  加不同格式再重连（输出可直接对照 `moon run cmd/main -- format`）。
- 新：诊断接口 `Doc::ids()` / `Doc::id_at(pos)` / `Doc::attr_winner_at(pos, key)`，是把
  "顺序依赖"缩到最小用例时才需要的放大镜。
- 测试 122 → 124（`crdt/marks_test.mbt` 两条回归：清除是墓碑、新值仍压过墓碑），
  `fuzz 200` 第一次包含格式化动作，24/24 种子 × 24 种投递顺序全过。
- 文档：`docs/WIRE.md` 补 mark 帧与真实 hex 样例，`docs/API.md` 补格式化小节，
  `docs/DESIGN.md` 新增第 4 节"格式为什么挂在字符上"（含这两个 bug）。

## 0.7.2 — 2026-12-11

**重开自己的快照之后，字打不进去了** —— 这是 `load_into` 那条"读回来继续写"的路径上一个
真实、且完全静默的 bug，被新写的 `examples/offline-notes` 当场撞出来。

- 修：`Doc` 的本地计数器没有跟着加载进来的 id 前进。快照里带着自己副本号的操作，重开之后
  `next_id()` 仍然从 0 开始，于是新字符拿到一个**已经存在的 id**，`integrate_ins` 判定重复、
  直接返回，字符消失；操作日志却照记，快照体积还在涨。现在集成与 `note_vector` /
  `adopt_state_vector` 都会把 `self.clock` 顶到"见过的最大 seq + 1"。
- 修：`Session::sync` 里重复粘贴了一段 `epoch` 检查（两遍一模一样的拒绝逻辑），删掉。
- 新：`examples/offline-notes` —— 一篇笔记就是一个十六进制字符串，两台机器各改各的，
  一条命令合并。`fork` 给副本换自己的副本号（同一个副本号会让两边的字符 id 撞车，
  合并时静默丢一边，示例里有这条反例测试）。
- 测试 105 → 108（`cmd/main/snapshot_test.mbt` 3 个重开用例、示例 3 个白盒用例）。

## 0.7.1 — 2026-12-11

**跨代重连**：折叠过的房间怎么接纳一个落后的副本。这是 0.7.0 剩下的最后一个坑 ——
`epoch` 不同的两个副本之间，增量不是"慢一点"，而是静默错。

- `Session::sync` 检查两边 `epoch`，不一致就拒绝发送并在日志里写明原因（明确失败，
  而不是把 base 当成新文本粘一份）。
- `Session::rejoin(laggard, healthy)`：用健康副本的快照**替换**落后副本，并 adopt 对方
  的 `state_vector` / `base` / `epoch`。丢弃的本地操作数写进日志。
- `Session::heal_epochs()`：把落后的副本逐个重建，返回重建个数；**不**让 `sync_all`
  自动调用它 —— 别人还在打字时替换副本会把 base 操作当新插入重新注入。
- `crdt`：新增重建路径专用的 `Doc::adopt_state_vector` / `Doc::adopt_base` /
  `Doc::set_epoch`；`Doc::compact` 现在会把 base 的 client 也写进时钟表，折叠过的副本
  与随后加载其快照的副本才报出同一个状态向量（指纹一致）。
- 修掉一个真 bug：重连时**重新折叠**会让两个副本自称不同的 base 区间，下一次增量把
  文本复制一份。表面症状是"折叠后打字少一个字"，根因在重连。fuzz 的压缩阶段现在会
  在折叠后继续打字、再让一个副本重连，两条性质一起验。
- CLI `compact` 末尾加"折叠后有人重连"的现场演示；`fuzz` 的检查清单加上跨代重连。
- 测试 96 → 102（`session/epoch_test.mbt` 5 个新用例），`fuzz 24` 全过。

## 0.7.0 — 2026-12-11

**墓碑回收（`Session::compact`）**，补掉 DESIGN.md 里那条"墓碑只增不减"的已知局限。

- `Doc::compact()`：按当前顺序把可见文本重建成 base（client `2147483647`），清空墓碑
  与操作日志，`base` 记录折叠前的状态向量，`epoch` 加一。待定队列非空时拒绝。
- base 是普通 `INSERT`：`Doc::base_ops()` 让快照带上它，`Doc::folded()` 挡住重放的旧
  操作，所以压缩过的副本和没压缩过的副本可以互相同步。
- `Session::compact()`：只有全体副本状态向量一致时才压缩，否则返回 0 —— 在旧 base 上
  打字会永远停在 `pending`（明确失败而非静默分叉）。
- `codec`：客户端表改为 `collect_clients_with(ops, sv)`，把状态向量里的 client 也编进
  表，否则压缩后的 SV 会指向 -1 并抛 `BadClient`。
- CLI `compact`：压缩前后的墓碑/体积/继续编辑的收敛情况；`bench` 增加压缩耗时与体积；
  `fuzz` 在每组种子末尾压缩一次再继续编辑（24/24 组仍收敛）。
- 文档：`DESIGN.md` 2.9 + 已知局限改写、`WIRE.md` 第 8 节、`API.md` 新增条目。
- 写这几条测试时发现并修掉两个真问题：单边折叠会让对方的后续操作永远停在 `pending`
  （所以只能整房间一起压，跨代只能靠快照拉起）；`load_into` 没有采纳帧里的状态向量，
  导致折叠后"文本一样、指纹不一样"。两处都补了测试。

测试从 81 增至 94。
## 0.6.0

### 新增

- docs/API.md：五分钟看懂三个包的 API 速览。所有签名摘自 moon info 生成的 .mbti，
  每个函数配一句

### 新增

- `frames` / `dump` 接受可选计数：`moon run cmd/main -- frames 40` 会跑 40 组随机种子
  （两副本轮流编辑并互相投递，产生跨副本锚点、删除对方插入的字符、从词中间开始的游程，最后一帧是快照）。
  单靠一个固定样例只能抓到一种错，种子扫描能抓到大部分：**320 帧 / 1160 行规范输出，两个解码器逐行一致**。
- CI 里的跨实现检查改用 `frames 40` / `dump 40`，并在 Windows 上固定用 bash 执行，避免 PowerShell 重定向写入 UTF-16。

## 0.5.0

### 新增

- `tools/wire_peek.mjs`：**第二个解码器**，只依据 `docs/WIRE.md` 写成，与本仓库不共享任何代码。
  它让"格式有文档"从一句自述变成可验证的事实：两边打印同一套规范行，
  `moon run cmd/main -- dump` 与 `node tools/wire_peek.mjs frames.hex` 逐行对比，CI 里 `diff` 不过就红。
- `cmd/main` 新增 `frames`（打印一致性场景的 5 个真实帧）与 `dump`（打印解码器恢复出的操作）。
  场景覆盖：连续打字（游程）、删除、快照、元数据、以及第二个副本把字符锚定在第一个副本的游程内部
  —— 客户端表收集不全就会在这里报 `BadClient`。

### 修复

- 写独立解码器时被它抓出两处文档漂移：`README.md` 的帧头多写了一个 `startSeq` 字段（格式里没有）；
  `opCount` 数的是**操作**条数而不是记录条数（一条游程记录覆盖多条操作）。两处都已改正。

## 0.4.3

### 新增

- `examples/` 包：`moon run examples` 依次跑三个十行左右的用法 —— 两个副本断网合并、快照变成可粘贴字符串并还原、五个副本共处一室。回答的是"所以到底怎么用它"，而不是再加一个 demo 命令。
## 0.4.2

### 修复

- **中文输入法把拼音打进了协议。** 输入法在候选阶段会为每个拼音片段触发 `input`，此前每次
  都会算一次差分并广播，于是"n""ni""nihao""你好"变成四轮增删操作，对端要集成的全是被
  删掉的垃圾。现在 `compositionstart` 到 `compositionend` 之间不发布任何操作，提交时只发
  一次（`web/main.mbt` 的 `js_on_input`，三个输入框共用）。

### 变更

- 中继端口被占用时给出可执行的提示（`PORT=8788 node web/relay.mjs`），而不是抛一段
  EADDRINUSE 栈；页面由中继自己服务时，中继地址自动填成当前 origin，跨设备只需一次点击。
## 0.4.1

### 新增

- `cmd/main/perf_guard_wbtest.mbt`：把 README 里的数字钉成断言 —— 两万字文档敲一个字必须是
  21 字节、200 次操作突发必须是 223 字节、整份快照必须是 20,022 字节。重构让每帧多出六个
  字节时，正确性测试全绿而性能承诺已经破了，这类腐化只有断言挡得住。
- `SUBMISSION.md`：参赛提交材料（问题、三条可验证主张、架构、可复现指标、工程痕迹、
  与已获奖项目的关系说明、已知局限）。
- `DEMO.md`：三十秒 / 三分钟两个版子的演示脚本，含现场追问的回答口径。

### 变更

- README 顶部加上提交材料与演示脚本的入口，测试计数 81。
## 0.4.0

### 新增

- `web/relay.mjs`：40 行零依赖 Node 中继。`POST /frame` 收到什么就 SSE 广播给其他连接 ——
  不解析、不合并、不存状态。一个只会转发的哑管道也能让两份副本收敛，这就是"合并逻辑在
  客户端"最直接的证据；它同时把 Demo 从"同一个浏览器的两个标签页"扩到"两台机器"。
- `web/relay_smoke.mjs`：无浏览器的链路验证，起中继、连 SSE、POST 一帧黄金样例、断言原样
  收回，再断言静态页可服务。CI 的 pages 作业里跑这一步。
- Demo 的跨标签页卡片多了一行中继输入：填地址、点"连接中继"，帧会同时走
  `BroadcastChannel` 与网络，状态行显示"中继已连接/中继断开"。

### 变更

- `.github/workflows/pages.yml` 在发布前插入 relay 冒烟，站点的"能连"不再只靠人手点过。
- README 增加"跨设备协作"一节与目录结构、路线图条目。
## 0.3.1

### 新增

- `codec/golden_test.mbt`：用两条 hex 快照冻结 `version = 1` 的字节布局。改编码器而不升
  版本号，`moon test` 直接红 —— 线格式的稳定性从此是被测试守着的承诺，不是一句好话。
- `bench` 增加两组对照：同一批 1000 条操作作为 naive JSON 是 52,778 字节、二进制 1,015 字节
  （52×）；两万字文档里敲一个字上线 21 字节，整份快照 20,022 字节（953×）。
- `docs/DESIGN.md`：记录被否决的备选方案（OT、LWW、只存 id 的简化 CRDT、邻居锚点、
  状态向量同步、反操作式撤销、JSON 线格式），每条都点名当年那个 bug。
- `docs/REVIEW.md`：三分钟评审摘要 —— 三十秒能跑完的验证、读代码的顺序、已知局限。

### 变更

- 性能表改成量级（≈0.8 ms / ≈5 M 操作/秒），精确数字以 `bench` 输出为准，避免 README
  与机器抖动打架。
- `moon.mod` 的描述修掉了早先一次错误编码留下的乱码，版本号随发行更新。

## 0.3.0

### 修复（都由新加的属性模糊测试抓出来）

- **同步会永久漏掉状态向量里的洞。** `Session::sync` 过去用 `ops_since(state_vector)`，
  粒度是"每个副本追到第几号"。只要副本先收到 `b:42` 而缺 `b:10..41`（单条投递、掉帧、
  从流中间接入快照都会造成），高水位就认为 `b` 齐了，中间那段再也补不回来。
  症状：`fuzz` 报 `a still has 56 unresolved operations`。
  修复：新增 `Doc::has_op` / `Doc::missing_ops`，同步改为按 `seen` 逐条比对的集合差。

- **同源同副本的兄弟条目没有确定次序。** 集成扫描只比 `client`。同一副本"打字 → 删掉 →
  在原地再打一个"会留下两条同 `origin`、同 `client` 的条目，副本号分不开它们，先后由到达顺序决定。
  症状：`fuzz` 在 seed 2 得到两种文本（`toccdn` / `toccnd`）。
  修复：比较换成 `(client, seq)` 字典序。

- **撤销复活会跟着到达顺序漂移。** 复活字符过去沿用"删除当时的左右邻居"做锚点，而这些锚点
  可能已被并发插入占住。修复：把 `right_origin` 钉在墓碑自身、`origin` 取墓碑当前左邻，
  位置唯一确定。

### 新增

- `cmd/main/fuzz.mbt`：属性模糊测试 —— 4 副本 × 120 步随机编辑/删除/撤销/快照/部分投递，
  结束时要求 0 待定、同指纹、`check_invariants` 通过，并对操作集合做 24 种乱序重放比对。
- `cmd/main/minimize.mbt`：二分到最短顺序依赖前缀，打印正序/逆序/24 种排列各自得到的文本。
- `crdt/regress_test.mbt`：上面两个算法缺陷各压成一条 5 行可读用例。
- 浏览器 Demo 第三块：**跨标签页实时协作** —— `BroadcastChannel` 传帧 + `localStorage` 离线存档，
  两个真实标签页各自是一个副本，指纹实时一致（`web/tabs.mbt`）。
- `docs/TESTING.md`：三层测试的分工、模糊测试的属性、失败最小化用法、两个缺陷的复盘。
- 浏览器 Demo 的 presence 加了心跳（`Tab::heartbeat` + `t_every(2000, ...)`）：关掉的标签页
  7 秒后从光标列表里消失，不再永久挂在上面冒充活人。
- CI 增加 `fuzz 24` / `collab` / `persist` 冒烟。

### 变更

- `bench` 的吞吐列改为带单位的速率（`1.3 M字符/s`），此前打印的是 `per keystroke/s` 这种会误导的量。
- README：多标签页章节、性能数字按最新一次测量更新（本地输入 1000 字符 773 µs）。

## 0.2.0

### 修复

- **收敛性缺陷：同一副本的重复锚点会让合并结果依赖到达顺序。**
  `Doc::locate` 过去返回"最近可见邻居"作为锚点。若同一副本在同一可见位置连续插入、而中间的字符随后被
  删成墓碑，两条插入会得到完全相同的 `(origin, right_origin)`；YATA 的决胜规则此时只能比较副本号，
  而同副本两条操作副本号相同，顺序于是无法确定 —— 文本取决于谁先到。
  复现：`moon run cmd/main -- chaos` 在 50 个随机分区种子里有失败种子（典型症状：两副本状态向量相同、
  指纹不同、文本字符顺序互异）。
  修复：锚点改为**条目级** —— `origin` 取插入点前一个条目（可以是墓碑），`right_origin` 取该条目的
  直接后继（同样可以是墓碑）。修复后 50/50 种子收敛，且新增的顺序无关性测试（60 组随机历史 ×
  16 种随机投递顺序）全部通过。

### 新增

- `crdt/order_test.mbt`：随机历史 + 随机投递顺序的顺序无关性回归测试，附带 `Doc::order()` 便于对比副本的物理条目序列。
- `codec/hex.mbt`：`from_hex`，与 `to_hex` 配对，用于快照的复制粘贴分享。
- `Doc::meta_restore`：从快照重建文档时直接装元数据，不产生操作、不推进 Lamport 时钟。
- 门面包 `moonweave`：`pull` / `sync_pair` / `sync_all` / `share` / `absorb` / `room`。
- CLI 子命令 `chaos` 与 `trace <seed>`：前者做 50 个随机分区种子的收敛压测，后者按条目顺序打印单个种子的历史，
  便于定位不收敛的具体形状。
- `docs/ALGORITHM.md`、`docs/WIRE.md`。

### 性能

- `Doc::len` 改为读取缓存的 `visible` 计数，从全表遍历变为 O(1)。
- 插入增加**尾部追加快路径**：`pos == len` 时直接取链表尾作锚点，跳过定位扫描。
- 连续输入 1000 字符：7.2 ms → **1.4 ms**；1000 字符段落的线格式为 1015 字节（1.02 字节/字符）。

## 0.1.0

- 首个可运行版本：序列 CRDT 文档、墓碑删除、Lamport 元数据、状态向量增量同步。
- 二进制线格式：varint / ZigZag、客户端表、seq 差值、插入与删除的游程压缩、快照与 delta 两种帧。
- 三副本演示（离线编辑 → 重连合并）与线格式体积演示。
- 编解码模糊测试：随机字节、逐字节损坏、逐前缀截断，解码器只返回 `CodecError`。
