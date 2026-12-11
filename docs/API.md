# API 速览

这个文件的目标是：**五分钟内看懂怎么用，以及每一步在协议里到底发生了什么**。
所有签名都从 `pkg.generated.mbti`（`moon info` 生成的真接口）摘出来，不是手写想象。

三个包，三种抽象层级：

| 包 | 抽象 | 什么时候用 |
|---|---|---|
| `crdt` | 一份副本（`Doc`）与操作的集合（`Op`） | 你要自己决定何时、发给谁、怎么存 |
| `codec` | 字节 | 你要把操作存进文件、塞进 WebSocket、贴成 hex |
| `session` | 多人房间（`Session` / `Peer`） | 你要一个能跑起来的多副本调度器 |

---

## 1. 一份副本：`crdt.Doc`

```moonbit
let doc = @crdt.Doc::new(1)          // 1 是副本号，全局唯一即可
ignore(doc.insert(0, "hello"))       // 返回的 Array[Op] 就是要发出去的东西
ignore(doc.delete(0, 2))             // 删两个字符：留下墓碑，不移动别的字符
println(doc.text())                  // "llo"
```

`insert` / `delete` / `type_text` 都返回 `Array[Op]` —— 库不替你发网络，它只告诉你"发生了变化，
这些是操作"。这个设计是刻意的：调度、重试、持久化属于应用层。

读状态：

```moonbit
doc.len()             // 可见字符数（墓碑不算）
doc.tombstones()      // 墓碑数：删掉的字符仍然占位，因为别人可能还在引用它
doc.pending()         // 待定队列长度：锚点还没到的操作在这里排队
doc.fingerprint()     // 文本 + 结构的指纹，两份副本收敛时它必然相等
doc.check_invariants() // 结构自检：调试与测试用，正常路径不调用
```

合并别人的操作：

```moonbit
doc.apply_batch(remote_ops)   // 任意顺序、任意次数、重复投递都安全（幂等）
doc.apply_op(op)              // 单条版本
```

**顺序无关性是算法的性质，不是调用者的责任**：先到 `b` 再到 `a`，和先 `a` 后 `b`，结果字节级相同。
`cmd/main -- fuzz` 就是拿这句话当性质来测的。

增量同步：

```moonbit
let sv = doc.state_vector()            // 我覆盖到哪儿了：[(client, seq), …]
let missing = other.ops_since(sv)      // 对方还缺哪些
```

这一对是"离线三天回来只传差量"的全部机制；实测 200 次操作只要 135 字节（对比整份快照 39 KB）。

撤销：

```moonbit
doc.undo()      // 一次动作（一次 insert 调用 / 一次 delete 调用），不是单个字符
doc.redo()
doc.can_undo()  // UI 用来置灰按钮
```

撤销同样走操作流：它产生的是新的操作，会同步给别人，所以"我撤销"和"他撤销"不会打架。

元数据（光标、颜色、任意键值）：

```moonbit
let op = doc.set_meta("cursor", "12")   // 后写者胜，带 Lamport 时间戳
doc.meta("cursor")                       // String?
doc.meta_keys()
```

墓碑回收（0.7.0）：

```moonbit
doc.compact()          // true = 折叠成功；待定队列非空时拒绝
doc.epoch()            // 折叠代次：0 表示"从没压缩过"
doc.base_vector()      // 折叠时全体副本的状态向量，用于判断谁落下了
doc.slab_size()        // 条目数（可见 + 墓碑），压缩后应等于 len()
```

压缩把可见文本重建成一串新 id 的 base，清空墓碑与操作日志。base 是普通 `INSERT`，
所以压缩过的副本和没压缩过的副本能互相同步。**在多副本场景请走 `Session::compact()`**：
它会先确认所有副本状态向量一致，再一起压缩（见第 3 节）。

重建路径专用（0.7.1）：从别人的快照拉起一个副本时，要用这三个函数把自己对齐到
对方的 id 空间，否则两个副本会自称不同的 base 区间。

```moonbit
doc.adopt_state_vector(sv)   // 用对方的时钟表替换自己的（不要再做一次并集）
doc.adopt_base(sv)           // 记住"我加载进来的这些条目就是 base"
doc.set_epoch(n)             // 跟随对方的折叠代次
```

存在性检查与历史：

```moonbit
doc.has_op(op)        // 去重用：中继重复投递时不必自己维护集合
doc.history()         // 一份可读的编辑历史（String），用于展示或审计
doc.replica()         // 副本号
```

格式化（0.8.0）：属性挂在字符上，所以它和字符一样收敛、一样可撤销、一样进快照。

```moonbit
doc.mark(pos, count, "b", "1")   // 把 [pos, pos+count) 设成 bold，返回 Array[Op]
doc.mark(pos, count, "b", "")    // 清除：内部留墓碑，晚到的旧 mark 不会把它点亮
doc.attrs_at(pos)                // Map[String, String]，例如 {"b": "1"}
doc.attrs_of(op_id)              // 按 id 查，渲染器/远端常用
doc.attr_keys()                  // 文档里出现过的属性键
doc.to_html()                    // "<b>ell</b>o"：b/i/u/s/code/a，其它键渲染成 span
```

`mark` 返回的操作要像其它操作一样发出去；接收端若还没看到目标字符，会把它停在
`pending`，目标到齐后自动补上（而不是丢掉格式）。

诊断用（不参与合并逻辑，但排查分歧时省事）：

```moonbit
doc.ids()                        // 每个可见字符的 OpId，按文档序
doc.id_at(pos)                   // OpId?：两份副本文本相同、格式不同时，先看这里
doc.attr_winner_at(pos, "b")     // OpId?：这个位置的 bold 是谁赢的
```

---

## 2. 字节：`codec`

```moonbit
let bytes = @codec.encode_delta(ops)        // 一帧增量
let bytes = @codec.encode_snapshot(doc)     // 一帧快照（自带状态向量）
let frame = @codec.decode(bytes)            // raise CodecError
let frame = @codec.decode_lenient(bytes)    // 坏输入返回空帧，不 raise
let n     = @codec.load_into(doc, bytes)    // 解码并合并，返回应用条数
```

hex 是为了让人复制粘贴：

```moonbit
@codec.to_hex(bytes)      // "4d5701000101…"
@codec.from_hex(text)     // 跳过非 hex 字符，两个一组拼字节；长度异常要调用方自己判断
```

`encode_delta` 会自己完成客户端表收集、seq 差值计算和游程压缩 —— 你给操作，它给字节，
线格式细节见 [WIRE.md](WIRE.md)。

---

## 3. 多人房间：`session.Session`

```moonbit
let s = @session.Session::new("pair")     // 房间名
s.join("alice", 101)                      // 名字 + 副本号
s.join("bob", 102)

s.type_text("alice", 0, "hi")             // 替某人在某位置打字
s.format("alice", 0, 2, "b", "1")         // 格式化：返回要发出去的操作
s.set_cursor("alice", 2)                  // presence：光标位置，走 LWW 元数据
s.sync_all()                              // 全房间互相同步，返回同步轮数
s.converged()                             // 所有副本的指纹是否一致

s.report()                                // 人类可读的合并报告（demo 打印的就是它）
let bytes = s.save("bob")               // 该副本的快照字节：@codec.to_hex 之后就是可分享的 hex
let n = s.load("bob", bytes)            // 冷启动：把快照灌回一个空副本

s.compact()                               // 全员一致才折叠历史，返回被压缩的副本数（0 = 拒绝）
s.epochs_agree()                          // 所有副本是否折叠过同样的次数
s.rejoin("bob", "alice")                 // 跨代重连：用 alice 的快照替换 bob，返回字节数
s.heal_epochs()                           // 把落后的副本逐个重建，返回重建个数（无人在打字时用）
s.presence()                              // 谁在，光标在哪（按副本号排序）
s.aware_frame()                           // presence 的字节包，和文档帧走同一条通道
s.prune_presence()                        // 清掉心跳过期的副本，返回清掉几个`

`Session` 是"能直接跑"的那一层：它持有多份 `Doc`、负责投递顺序、统计流量。
生产环境里你会替换掉它的网络部分，保留 `Doc` + `codec`。

---

## 4. 浏览器里

`web/main.mbt` 把同一份 MoonBit 代码编译成 JavaScript：

```moonbit
extern "js" fn el_value(sel : String) -> String = ...
extern "js" fn js_on_input(sel : String, cb : (String) -> Unit) = ...
```

输入框的每次变更 → `Doc::insert/delete` → `encode_delta` → `WebSocket.send`，
收到的字节 → `load_into` → 回写输入框。**合并逻辑没有第二份实现**，
浏览器里的行为和 `moon test` 里测的是同一段代码 —— 这也是为什么页面上的字符数、
墓碑数、指纹和 CLI 打印的完全对得上。

---

## 5. 犯错时的样子

| 你会看到 | 意思 |
|---|---|
| `pending()` 一直不降 | 有操作的锚点还没到（网络只到一半）。这是正常中间态，收到缺失帧后会自己解开 |
| `converged()` 为 false | 两份副本还没交换完；如果 `sync_all()` 之后仍然 false，那是 bug，`chaos` 会复现它 |
| `decode` 报 `BadClient` | 帧里的客户端表不全 —— 自己拼字节时最容易犯的错，用 `encode_*` 就不会 |
| `decode` 报 `BadTag` | 版本不匹配：新编码器写了旧解码器不认识的 tag，见 WIRE.md「版本与兼容」 |
