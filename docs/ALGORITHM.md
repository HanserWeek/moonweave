# 算法说明：为什么 MoonWeave 的合并与到达顺序无关

本文说明 `crdt` 包的复制模型、集成规则与两个不变式，以及它们为什么足以保证收敛。
代码引用形如 `crdt/doc.mbt` 的 `Doc::integrate_ins`。

## 1. 数据模型

文档是一条**条目双向链表**，外加一张并行数组 `slab`（条目只追加、不移动，索引即身份）。

```moonbit
///|
priv struct Doc {
  items : Array[Item]      // 全部条目，索引 = 条目句柄
  head : Int32             // 哨兵，索引 -1 表示链表头尾
  tail : Int32
  visible : Int32          // 可见字符数缓存
  clock : Int32            // 本副本 Lamport 时钟
  client : Int32           // 本副本编号
  seq : Int32              // 本副本已产生的操作数
  peers : Array[Doc]       // 演示用的副本集合（库本身不要求）
  pending : Array[Op]      // 待定操作（锚点未到）
}
```

一条条目同时是"插入操作"和"字符容器"：

| 字段 | 含义 |
| --- | --- |
| `id : OpId` | `(client, seq)`，全局唯一、全序可比较 |
| `origin` | 插入点**左侧条目**句柄（可以是墓碑，-1 表示文档头） |
| `right_origin` | 插入时 `origin` 的**直接后继**句柄（-1 表示文档尾） |
| `content : String` | 该操作写入的字符 |
| `deleted : Bool` | 墓碑标记 |
| `flags : Int` | 位 0 = 已结算（visible 不重复计数），位 1 = 内容已并入左侧条目 |

`right_origin` 的作用是划定"冲突窗口"：一条新条目只可能落在 `(origin, right_origin)` 这个开区间里。

## 2. 操作与 Lamport 时钟

```moonbit
///|
pub(all) struct Op {
  kind : Int        // 0 插入 / 1 删除 / 2 元数据
  id : OpId
  origin : OpId     // 插入
  right_origin : OpId
  left : OpId       // 删除：被删条目
  content : String  // 插入：字符
  meta_key : String
  meta_value : String
}
```

每个副本维护 `clock`：产生操作时 `clock += 1`，集成远端操作时 `clock = max(clock, remote_clock)`。
Lamport 时钟给出一个与物理时间无关的全序，用于元数据槽的 LWW 裁决（`Doc::apply_meta`）：

```text
(待定值) > (现值)  ⇔  value.clock > current.clock
                  或 value.clock == current.clock && value.client > current.client
```

并发写同一元数据槽时结果唯一，且与到达顺序无关。插入顺序**不**用 Lamport 裁决，而是用 YATA 的
`origin` / `right_origin` / 副本号三元规则（第 4 节）。

## 3. 生成的锚点是条目级

这是全文最关键的一段，因为它曾经是 v0.1 的漏洞所在。

插入位置 `pos` 指的是"第 `pos` 个**可见**字符之前"。把 `pos` 翻译成锚点时，有两种做法：

- **可视邻居级**（错误）：`origin = 第 pos-1 个可见字符`，`right_origin = 第 pos 个可见字符`。
- **条目级**（正确，当前实现）：`origin = 第 pos-1 个可见条目`（可能是墓碑），
  `right_origin = origin 在链表中的直接后继`（也可能是墓碑）。

`crdt/doc.mbt` 的 `Doc::locate` 实现后者：`pos <= 0` 时返回 `(-1, self.head)`，否则先走到第 `pos-1`
个可见条目，再取其 `.right`。

为什么要条目级：考虑同一个副本在同一个可见位置连续打字，中间的字符随后被删除。

```text
输入 "ab"，删除 "ab"，再在位置 0 输入 "c"
```

可视邻居级会给出 `c.origin = -1, c.right_origin = -1`（此时两侧都没有可见字符）；
若同一副本再生成一个 `d`，它也得到 `(-1, -1)`。两条**同一副本**的操作锚点完全一致，
YATA 的胜负规则靠副本号决胜，而两者副本号相同 —— 顺序再也无法确定，结果取决于谁先到。

`crdt/order_test.mbt` 用 60 组随机历史 × 16 种投递顺序把这个坑钉死：任何顺序都必须得到同一份文本。
v0.1 在该测试与 `chaos` 上分别有 4/50 与部分种子失败；改为条目级锚点后 50/50 全通过。

## 4. 集成规则

插入操作到达时（`Doc::integrate_ins`），沿链表扫描 `origin` 与 `right_origin` 之间的条目，
维护一个"冲突窗口"，找到自己的左邻 `left`，然后插到 `left` 之后：

```moonbit
let mut left = origin
let mut cur = origin.right
while cur != right_origin {
  let item = self.slab[cur]
  if item.origin == mine.origin {
    // 同锚点：按 (副本号, 序号) 升序；右侧锚点相同则插在它前面
    if (item.id.client, item.id.seq) < (mine.id.client, mine.id.seq) {
      left = cur
    } else if item.right_origin == mine.right_origin {
      break
    }
  } else if self.between(cur, left) {
    if !in_window(item.origin) {
      left = cur
    }
  } else {
    break
  }
  cur = item.right
}
```

三条规则合起来的语义是：

1. **同锚点**（`item.origin == mine.origin`）：兄弟节点之间按 `(副本号, 序号)` 升序排列。
   只比副本号是不够的 —— 同一个副本在同一个 `origin` 下可能留下两条条目（打字、删掉、在原地再打一个），
   这时副本号相同、序号不同，正是序号决出先后。副本号与序号都相同说明是同一条操作（幂等重投）。
2. **跨锚点**：只有当 `cur` 的左端落在已扫描区间内、且它的 origin 不在冲突窗口内时才继续右移，
   否则立刻停止 —— 因为再往右的条目一定在正确的相对位置之外。
3. **`right_origin` 是硬边界**：扫描永远不会越过创建者当时看到的后继，这保证"后来者插在两者之间"
   这一局部性与全局性一致。

删除操作（`Doc::integrate_del`）只在链表中定位被删条目并打墓碑；若条目尚未到达（乱序），
`Item.content` 为空时把操作放进 `pending`，等条目到达后由 `Doc::flush_pending` 重放。

### 撤销的复活：把新字符钉在墓碑上

撤销一次删除不是"按删除当时的左右邻居重新播种" —— 那套邻居可能已经被其他副本插过内容，
复活出来的字符会跟着到达顺序漂移。做法是：

```moonbit
let ins : InsertOp = {
  id: self.next_id(),
  origin: 墓碑当前左邻,      // 可能为 None
  right_origin: Some(墓碑.id), // 硬边界就是墓碑本身
  ch: 墓碑.ch,
}
```

墓碑是唯一不会被别人抢走的锚点，新字符的位置因此被唯一确定（紧贴墓碑之前），
乱序投递也只会落回原地。这条规则与上面第 1 条互补：复活不会制造新的同源兄弟。

墓碑永远保留在链表中，所以**任何锚点在任意时刻都有效**，这是"删除之后还能插入"的前提。

## 5. 待定队列与缺口自愈

```moonbit
///|
pub fn Doc::flush_pending(self : Doc) -> Unit  // 反复尝试直到一轮没有任何进展
```

同步时若对端的 `state_vector` 比自己新，增量里可能有锚点缺失的操作（例如只收到了后一段）。
错误处理：

| 情况 | 行为 |
| --- | --- |
| 插入的 `origin` / `right_origin` 不在 `known` 中 | 进 `pending`，`pending()` 计数 +1 |
| 插入已存在（同 `OpId`） | 丢弃，幂等 |
| 删除的目标条目不存在 | 进 `pending` |
| 元数据 | 直接 LWW 裁决 |

`flush_pending` 在每次 `apply_op` 结束时被调用，所以缺口一补上，整条依赖链会立刻级联并入。

## 6. 增量同步

```text
A → B：select = A.missing_ops(B)      // 逐条比 seen，而不是比高水位
B ← A：integrate(select)
```

朴素写法是用状态向量做差：`ops_since(B.state_vector)`，粒度是"每个副本追到了第几号"。
问题在于状态向量表达不了**洞**：如果 B 先收到 `b:42` 而缺 `b:10..41`（单条投递、掉帧、
从流中间接入的快照都会造成），高水位就会认为 `b` 已经齐了，中间那段永远补不回来。
模糊测试抓到过这个场景，报的是 `a still has 56 unresolved operations`。

所以 `Session::sync` 改用 `Doc::missing_ops(target)`：按 `seen` 逐条比对（元数据按
Lamport 时钟 + 副本号比），把差集整批发过去。代价是每次同步要遍历日志（O(操作数)），
换来的是"任何到达顺序、任何截断方式都能补齐"。状态向量仍然保留，用于快照头与指纹。

`Session::sync` 另外比较两边 `fingerprint` 与待定计数：**如果差集为空且元数据也没有差异，
一帧都不发**（空增量不产生网络流量），这使重连后的"确认同步"成本为零。

演示里可以看到这个性质：第二次同步各副本之间发出 `7 ops`，第三次直接 `0 frames`。

## 7. 可验证性

| 工具 | 用途 |
| --- | --- |
| `Doc::fingerprint` | 文本 + 长度 + 状态向量的 FNV-1a 32 位摘要，相等即状态一致 |
| `Doc::check_invariants` | 交叉校验 `visible` 缓存、墓碑数、链表全序，返回错误描述 |
| `Doc::order` | 输出 `client:seq=c` 形式的条目序列，用于比较两个副本的"物理顺序" |
| `Chaos`（测试内） | 随机编辑 + 随机投递 + 随机会话，断言指纹与文本一致 |
| `fuzz`（命令行） | 4 副本随机历史 + 24 种投递顺序 + 部分投递，断言收敛、不变量、待定排空 |
| `minimize`（命令行） | 把失败种子二分到最短前缀，并打印各顺序的结果文本 |

方法与两个真实缺陷的复盘见 [TESTING.md](TESTING.md)。

## 8. 已知取舍

1. **没有段落合并**：每个字符一个条目，长文档内存开销高于 Yjs 的 run-length 条目。
   好处是实现简单、墓碑语义清晰、乱序场景不会因为拆分 run 而产生额外状态。
2. **元数据是 LWW，不是 CRDT 映射**：并发改同一键会丢一侧，符合"光标/标题"这类字段的预期语义。
3. **同步是整份增量，不是压缩补丁**：不做差分编码（如 Yjs 的 `Update` 二级压缩），
   但在 1.1 字节/字符的线格式下已经足够小。
