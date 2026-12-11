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
2     version      1 字节  当前 1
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

**锚点**：`flag`（0 无 / 1 有），有则再跟 `clientIndex` + `seq`。

**`seqDelta`** 是相对"该副本在该帧内上一条操作的 seq"的差值，公式 `seq - last[clientIndex] - 1`。
连续打字时始终是 `0` → ZigZag `00`，**每字符省掉 1~2 字节**；乱序投递也能编码，因为差值是有符号的。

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

## 7. 错误码

`CodecError` 是 `suberror`，解码路径不允许出现其它异常：

| 错误 | 触发条件 |
| --- | --- |
| `Truncated` | 读越界（截断的帧、逐前缀损坏） |
| `BadMagic` | 头两字节不是 `MW` |
| `BadVersion(v)` | 版本不是 1 |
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
- 跨 epoch 只能走快照：没压缩的副本后续操作的锚点指向旧 id，传给压缩副本只会停在
  `pending`。`load_into` 会采纳帧里的状态向量（`note_vector`），否则文本相同、
  状态向量不同，指纹会对不上。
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
