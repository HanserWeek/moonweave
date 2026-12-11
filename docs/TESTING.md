# 测试方法

MoonWeave 的收敛性不是"跑一遍看着对"就算数的。一个序列 CRDT 的正确性主张只有一句话：**同一组操作的最终文本与到达顺序无关**。这条主张没法靠举例证明，只能用三层手段去逼近：

1. 手写用例覆盖边界（`crdt/doc_test.mbt`、`crdt/undo_test.mbt`）；
2. 乱序重放把"到达顺序无关"直接当断言（`crdt/order_test.mbt`）；
3. 属性模糊测试随机造历史、随机造投递顺序，随机把副本的增量截断（`cmd/main/fuzz.mbt`）。

`moon test` 只跑前两层，跑得快；第三层是命令行工具，CI 里单独跑一小批种子。

## 三层测试怎么分工

| 层次 | 规模 | 断言什么 | 命令 |
| --- | --- | --- | --- |
| 单元 + 并发 | 76 个测试 | 具体故事的具体结果（文本、指纹、待定数） | `moon test` |
| 乱序重放 | 60 组历史 × 16 种顺序 | 不同投递顺序 → 同一份文本与指纹 | `moon test`（`crdt/order_test.mbt`） |
| 属性模糊 | 4 副本 × 120 步 × 200 种子 | 收敛、不变量、待定队列排空、快照往返、24 种顺序 | `moon run cmd/main -- fuzz 200` |
| 分区压测 | 50 个种子 | 随机分区/合并后仍收敛 | `moon run cmd/main -- chaos` |

`fuzz` 每一步随机做这些事之一：

- 在某个副本的随机位置输入 1–3 个随机字符；
- 删除某个副本的随机区间；
- 撤销 / 重做（把产生的操作记录进"全网操作流"，之后再随机投递）；
- 把某个副本编码成快照再解码回来（考快照往返）；
- 在两个副本之间做**部分投递**：只把对方增量的一截交过去，故意在状态向量里留洞。

结束后要求：所有副本指纹一致、`check_invariants` 通过、`pending == 0`。任一条不满足就打印种子并退出非零，CI 立刻红。

## 两个被模糊测试抓出来的缺陷

### 1. 状态向量增量会永久漏掉中间的洞

`Session::sync` 原来用 `ops_since(state_vector)`，粒度是"每个客户端的最高序号"。只要某个副本先收到 `b:42` 而缺 `b:10..41`（单条投递、掉帧、从流中间接入快照都会造成），状态向量就会认为 `b` 已经追到 42，中间那段永远补不回来 —— 模糊测试报的是 `a still has 56 unresolved operations`。

修法是让同步以**操作集合差**为准：`Doc::missing_ops(target)` 逐条比对 `seen`（元数据按 Lamport 时钟 + 副本号比），`Session::sync` 直接发这个差集。代价是每次同步要遍历日志，换来的是"任何到达顺序都能补齐"。高水位仍然留在状态向量里，用于快照与指纹，只是不再当同步依据。

### 2. 同源同副本的兄弟条目没有确定次序

集成扫描原来比 `cur.id.client < mine.id.client`。同一个副本"打字 → 删掉 → 在原地再打一个字"会留下两条**同源同副本**的条目（第二条的 `origin` 是那条墓碑，和第一条相同），副本号分不开它们，先后由到达顺序决定 —— 模糊测试在 seed 2 直接给出两种文本。

修法是把比较换成 `(client, seq)` 字典序：同副本的操作天然有先后，序号就是那个缺失的第二关键字。这个 bug 只在"撤销把字符复活"的路径上稳定复现，因为普通打字不会在同一个 `origin` 下堆两个同副本条目。

### 3. 撤销复活会跟着到达顺序漂移

撤销一次删除，最初是"按删除当时的左右邻居重新播种字符"。那套锚点可能已经被别人插过内容：复活出来的字符时而在新内容左边、时而在右边，两个副本还可能各选一边。

修法是把复活字符的 `right_origin` 钉在那条**墓碑自身**上、`origin` 取墓碑当前左邻。墓碑是唯一不会被别人抢走的锚点，于是新字符的位置被唯一确定：紧贴墓碑之前。乱序投递也只会落回原地。

## 失败最小化（`minimize`）

模糊测试的种子是最糟糕的 bug 报告：120 步、上百条操作、四个副本。所以有一个专用工具把失败缩到最短前缀：

```bash
moon run cmd/main -- minimize 2
```

它二分查找"最短的、能复现顺序依赖的操作前缀"，然后把这个前缀按正序、逆序、以及 24 种随机顺序各重放一遍，打印每种顺序得到的文本：

```text
shortest diverging prefix: 19 of 107 operations
  ins s @21:0 L=- R=-
  ins e @21:1 L=21:0 R=-
  ...
forward : [toccdn]
backward: [toccnd]
```

没有顺序依赖时它直接说清楚：

```text
seed 5: no order dependence, all 114 operations agree
checked 24 permutations of the whole operation set
```

上面那个 19 条操作的前缀就是缺陷 2 的现场：`ins n @22:1` 与 `ins d @22:6` 同源同副本，谁在前谁在后决定了最终文本。修完之后同一个种子变成 `no order dependence`，这两条故事被固化进 `crdt/regress_test.mbt`。

## 编解码器怎么测

`codec/` 的模糊测试不依赖随机历史，只喂字节：

- 随机字节串（含非法 magic、非法版本、越界 varint）；
- 合法帧逐位翻转；
- 合法帧逐前缀截断。

断言只有一条：**要么成功解码，要么返回 `CodecError`，绝不 panic、绝不越界读**。MoonBit 的 `raise` 在这里是契约，所以测试用 `try ... catch` 把错误当正常结果接住。

## 在 CI 里跑

`.github/workflows/stable_check.yml`：

- `moon check --deny-warn`（警告即错误）；
- `moon test --target all`（wasm / wasm-gc / js / native 全目标）；
- `moon info` 后检查 `.mbti` 有没有漂移（有变化就必须提交接口）；
- `moon run cmd/main -- fuzz 24` 与 `chaos` 冒烟；
- `moon build --target js --release` + Pages 部署。

### 优化模式跑哪几个后端

`moon test --target all`（四个后端，debug）是主门禁。优化模式单列一步：

- `moon test --target wasm-gc --release`
- `moon test --target js --release`

native 的 `--release` 暂不进 CI：在 moonc v1.0.0-rc2 上，同一套测试在 native debug 全绿、
在 wasm-gc 与 js 的 release 也全绿，但 native release 有 5 个 codec 用例漂移（快照末字节
差一、v1 兼容帧解出 `i!` 而不是 `h!`）。已用 `crdt/delete_pos_test.mbt` 排除"删除位置
语义"这一类原因：同一个 native release 里 crdt 的定位完全正确，问题落在 codec 的编解码路径。
上游修复后把 `--target all --release` 加回来即可，恢复方法就这一行。