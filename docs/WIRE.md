# 线格式（wire format）参考

本文是 `codec` 包的字节级说明：帧布局、操作编码、压缩游程、错误码，以及一组真实的 hex 样例。

## 1. 设计目标

1. **小**：常见场景（打字）每字符 1 字节出头，而不是每条操作 17 字节。
2. **流式**：解码器读到操作就产出，不需要先缓冲整个帧。
3. **不 panic**：任意字节输入只能得到 `CodecError`，这条由模糊测试守护。
4. **无 schema 版本负担**：帧头只有一个 `version` 字节。

## 1.1 稳定性承诺

`version = 1` 的字节布局**冻结**。这意味着：

- 已经写到自己磁盘上的快照、已经发出去的帧，未来的解码器必须还能读；
- 任何会改变既有字节的改动都要上升 `version`，并且旧版本解码器要能报 `BadVersion` 而不是解析出垃圾；
- 冻结不是口头承诺：`codec/golden_test.mbt` 用两条 `inspect` 快照钉住了
  "三条操作后的整份快照" 与 "一次连续插入的增量帧" 的完整 hex，
  改动编码器而不改 `version` 会直接让 `moon test` 变红。

```text
snapshot(hi! 删掉 i)  -> 4d5701010101010003040400000000036869210200000001
delta(moonweave)      -> 4d5701000102090400000000096d6f6f6e7765617665
```


## 2. 整数原语

所有整数都是 **LEB128 varint**（小端、每字节 7 位、最高位是继续位）。解码器最多接受 10 字节，超出即 `Overflow`。

```
0        -> 00
1        -> 01
127      -> 7f
128      -> 80 01
```

有符号整数用 **ZigZag** 映射后再当无符号写：

```
zigzag(v) = (v << 1) ^ (v >> 31)
+1 -> 02   -1 -> 01   +64 -> 80 01   -64 -> 7f
```

字符按**码点**写 varint：ASCII 1 字节，拉丁扩展 2 字节，汉字 3 字节（`U+4E2D` → `AD 9C`）。
字符串是 `长度(varint) + 逐个码点`，长度单位是**字符数**，不是字节数。

## 3. 帧布局

> 这一节不是作者的自述，而是可验证的规格：`tools/wire_peek.mjs` 是仅依据本文写成的第二个解码器，
> CI 会把它恢复出的操作与 MoonBit 参考实现逐行对比（40 组种子 × 8 帧，见 README「跨实现验证」）。

```text
偏移  字段
0     magic        2 字节  0x4D 0x57  ("MW")
2     version      1 字节  当前 2（1 仍然可读）
3     kind         1 字节  0 = delta, 1 = snapshot
4     clientCount  varint
      clientId     varint × clientCount       升序
      [snapshot] svCount varint, 然后 svCount 组 (clientIndex, seq)
      opCount      varint
      ops          opCount 条，见第 4 节
```

**客户端表**把 8 字节的 `OpId(client, seq)` 里的 `client` 压成 1 字节下标。
一次编码要收集：插入操作自身的 `client`、它的 `origin` / `right_origin` 的 `client`、删除操作的作者与目标、
元数据的作者。跨副本引用（拓扑里常见的）因此只花 1 字节；**漏收集任何一方都会让解码报 `BadClient`**。

`snapshot` 帧多一段状态向量：`(clientIndex, seq)` 对，作用是从字节流直接还原"这份快照覆盖到哪"，
使 `share` 出去的一串 hex 能被独立导入成新文档。

## 4. 操作编码

每条操作以一个 tag 字节开头：

| tag | 名称 | 载荷 |
| --- | --- | --- |
| `0x01` | `TAG_INSERT` | `clientIndex` `seqDelta(svarint)` `leftAnchor` `rightAnchor` `char` |
| `0x02` | `TAG_DELETE` | `clientIndex` `seqDelta(svarint)` `targetClientIndex` `targetSeq` |
| `0x03` | `TAG_META` | `ts` `clientIndex` `key(string)` `value(string)` |
| `0x04` | `TAG_RUN` | `clientIndex` `seqDelta(svarint)` `leftAnchor` `rightAnchor` `count` `char × count` |
| `0x05` | `TAG_DELRUN` | `clientIndex` `seqDelta(svarint)` `targetClientIndex` `targetSeq` `count` |
| `0x06` | `TAG_MARK` | `clientIndex` `seqDelta(svarint)` `key(string)` `value(string)` `targetCount` `(clientIndex, seq) × targetCount` |

`TAG_MARK` 是 0.8.0 加的（版本号随之 1 → 2），表示"把 `key = value` 写到这些字符上"。
`value` 为空串是**清除**语义 —— 但清除在副本内部必须留成墓碑（见 `DESIGN.md` 第 4 节），
否则晚到的旧 mark 会把属性又点亮，结果就依赖到达顺序了。

目标用**绝对 seq** 而不是 delta：一条 mark 的 targets 通常来自不同副本、不同 seq，
delta 只会在 key 大、区间短时赢一两次，换来的是每个 target 都可能多一个符号位。
一条覆盖 `n` 个字符的 mark 大约 `5 + len(key) + len(value) + n × 3` 字节。

**`seqDelta`** 是相对"该副本在该帧内上一条操作的 seq"的差值，公式 `seq - last[clientIndex] - 1`。
连续打字时始终是 `0` → ZigZag `00`，**每字符省掉 1~2 字节**；乱序投递也能编码，因为差值是有符号的。

**锚点**：`flag`（0 无 / 1 有），有则再跟 `clientIndex` + `seq`。

## 5. 游程压缩

`TAG_RUN` / `TAG_DELRUN` 把一串形状相同的操作压成一条记录。判定条件是两个操作**同时**满足：

```text
插入游程：同一副本 ∧ seq 连续(prev.seq + 1) ∧ cur.origin == prev.id ∧ cur.right_origin == prev.right_origin
删除游程：同一作者 ∧ 作者 seq 连续 ∧ 目标副本相同 ∧ 目标 seq 连续(prev.target.seq + 1)
```

即"在同一个位置连续打字"或"连续删除一串相邻字符"这两种形状。游程长度 ≥ 2 才启用，
单条操作走 `TAG_INSERT` / `TAG_DELETE`，所以不亏。

游程里**只有第一个字符带锚点**，后续字符的锚点由"前一个字符"隐式给出 —— 这正是本地打字的真实结构，
因此编码器不需要为了压缩而非要改写语义。

## 6. 真实样例

客户端 0 输入 `ab`，编码成 delta 帧：

```text
4d 57 01 00 01 00 02 04 00 00 00 00 02 61 62
│  │  │  │  │  │  │  │  │  │  │  │  │  │  └── 'b' (0x62)
│  │  │  │  │  │  │  │  │  │  │  │  │  └───── 'a' (0x61)
│  │  │  │  │  │  │  │  │  │  │  │  └──────── count = 2
│  │  │  │  │  │  │  │  │  │  │  └─────────── 右锚点 flag = 0（文档尾）
│  │  │  │  │  │  │  │  │  │  └────────────── 左锚点 flag = 0（文档头）
│  │  │  │  │  │  │  │  │  └───────────────── seqDelta = 0（首条操作，seq 0）
│  │  │  │  │  │  │  │  └──────────────────── clientIndex = 0
│  │  │  │  │  │  │  └─────────────────────── TAG_RUN
│  │  │  │  │  │  └────────────────────────── opCount = 2
│  │  │  │  │  └───────────────────────────── clientId = 0
│  │  │  │  └──────────────────────────────── clientCount = 1
│  │  │  └─────────────────────────────────── kind = delta
│  │  └────────────────────────────────────── version = 1
│  └───────────────────────────────────────── 'W'
└──────────────────────────────────────────── 'M'
```

15 字节 = 8 字节帧头 + 7 字节操作区；第三个字符起每字符只需 1 字节。

同一份文档的快照帧（多出状态向量段 `01 00 01`：1 组、clientIndex 0、seq 1）：

```text
4d 57 01 01 01 00 01 00 01 02 04 00 00 00 00 02 61 62     18 字节
```

带一条元数据的帧（`cursor=1`，两条操作，所以没有游程）：

```text
4d 57 01 00 01 00 02
   01 00 00 00 00 78          insert: clientIdx 0, seqDelta 0, 无锚点, 'x'
   03 00 00 06 63 75 72 73 6f 72 01 31
                              meta: ts 0, clientIdx 0, key "cursor", value "1"
```

真实负载：148 字符的段落 → **163 字节**（1.10 字节/字符）；1000 字符段落 → **1015 字节**。
作为对照，若每条操作固定 17 字节（tag + 两个 8 字节 id），148 条需要 2516 字节。

带格式的帧（`ab` 两个字符 + `b=1` 覆盖这两个字符，版本字节已是 2）：

```text
4d 57 02 00 01 00 03
   04 00 00 00 00 02 61 62                    run:  clientIdx 0, seqΔ 0, 无锚点, 2 字符 "ab"
   06 00 00 01 62 01 31 02 00 00 00 01        mark: clientIdx 0, seqΔ 0 (即 seq 2), key "b",
                                              value "1", 2 个目标 (0:0) 与 (0:1)
```

24 字节，其中 mark 占 12 字节 —— 每目标 3 字节（1 字节 client 下标 + 2 字节 seq），
由 `n × 3` 那一项解释。同一份文档的快照帧只是多个状态向量段：

```text
4d 57 02 01 01 00 01 02 03 ...
                 │  │  │  └── opCount 3
                 │  │  └───── sv: 1 组 (clientIdx 0, seq 2)
                 │  └──────── clientCount 1, clientId 0
                 └─────────── kind = snapshot
```

## 7. 错误码

`CodecError` 是 `suberror`，解码路径不允许出现其它异常：

| 错误 | 触发条件 |
| --- | --- |
| `Truncated` | 读越界（截断的帧、逐前缀损坏） |
| `BadMagic` | 头两字节不是 `MW` |
| `BadVersion(v)` | 版本既不是 2（当前）也不是 1（0.7.x 及更早，向前兼容） |
| `BadKind(v)` | kind 不是 0/1 |
| `BadTag(v)` | 未知操作 tag，或码点超出 `U+10FFFF` |
| `BadFlag(v)` | 锚点 flag 不是 0/1 |
| `BadClient(v)` | 客户端下标越界（客户端表缺项，例如锚点引用了未收集的副本） |
| `Overflow` | varint 超过 10 字节 |

`decode_lenient` 是给 CLI 用的宽松入口：吞掉错误并返回已解出的部分，方便调试破损数据。

## 8. 折叠后的 base（0.7.0）

`Doc::compact()` 把可见文本重建成一串新操作，base 里每个字符的 client 固定为
`2147483647`（`i32` 最大值，专用于 base，永远不会和真实副本号冲突），`seq` 从 0 递增。

- 快照（`encode_snapshot`）= `base_ops()` + `log` + meta。base 就是普通 `INSERT` 帧，
  走同一套解码与集成路径，所以接收方不需要知道"这是压缩过的历史"。
- 格式也要跟着 base 走：折叠掉的那些 `TAG_MARK` 已经不在 `log` 里了，所以 `base_ops()`
  在字符之后**按属性游程**补发 mark，id 用 `{ client: base_client, seq: 字符总数 + 游程序号 }`。
  seq 必须从**字符总数**起算，不能从"已走过的字符数"起算：接收方把 `seq ≤ base 高水位`
  的操作当成已折叠而丢弃，用错的基数会让前面几段格式凭空消失（0.8.0 修的就是这个）。
- 跨 epoch 只能走快照：没压缩的副本后续操作的锚点指向旧 id，传给压缩副本只会停在
  `pending`。`load_into` 会采纳帧里的状态向量（`note_vector`），否则文本相同、
  状态向量不同，指纹会对不上。
- 状态向量里仍然会出现已折叠客户端的条目（压缩后的 base 覆盖了它们）。因此编码帧时
  **客户端表必须包含状态向量里出现的 client**，否则 SV 按索引编码会指向 -1 并抛
  `BadClient` —— 这是 `collect_clients_with(ops, sv)` 存在的原因。
- `epoch` 不进线格式：它是本地的代次，用来让快照和增量不混用。跨 `epoch` 的同步必须
  走整包（`save`/`load`），不能靠 `ops_since` 补差量。

## 9. 扩展约定

- 新增操作类型：占用 `0x06` 及以上的 tag；旧解码器读到未知 tag 会报 `BadTag`，因此**破坏性变更必须同时提升 `version`**。
- 新增帧类型：`kind` 取 2 及以上。
- 可选字段一律用"flag + 载荷"形式追加在操作末尾，不要插入到已有字段中间。
