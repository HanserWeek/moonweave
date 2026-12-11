## 跨代重连：折叠之后，落后的副本怎么办

0.7.0 加了墓碑回收：所有副本状态向量一致时，`Session::compact()` 把历史折成一个 base，
墓碑归零、快照变小。留下一个问题 —— **一个没参与折叠的副本回来时会发生什么**。

答案是"不能发增量"，而且是静默错，不是慢：

```bash
git clone https://github.com/HanserWeek/moonweave && cd moonweave
moon run cmd/main -- compact
```

```
--- before compaction ---
tombstones 1500  slab 4000  snapshot 4028 B
collapsed 3 replicas -> epoch 1  tombstones 0  snapshot 2528 B
--- a replica reconnects after the fold ---
rejoin cost 182 B -> carol epoch 1  converged true
```

落后副本的锚点指向已经不存在的 id，增量会在错误的位置落地，再把文本复制一份。
0.7.1 的处理是把它变成**显式动作**：

- `Session::sync` 发现两边 `epoch` 不同就直接拒绝发送，日志写明原因；
- `Session::rejoin(laggard, healthy)` 用健康副本的快照替换落后副本，并 adopt 对方的
  `state_vector` / `base` / `epoch`；
- `Session::heal_epochs()` 逐个重建落后的副本（无人在打字时用）。

### 顺手抓到一个真 bug

第一版 `rejoin` 在加载快照后又折了一次。结果两个副本自称**不同的** base 区间，
下一次增量把文本复制了一份，表面症状是"折叠后打字少一个字"。

定位方法是把 `fuzz` 的压缩阶段打点，发现两边 `state_vector` 打印完全一样、`len` 却差 10
—— 差的正是折叠之后插入的那两个片段。修完之后，`fuzz` 里保留了两条性质：折叠后继续
打字要收敛、重连的副本要和健康副本逐字节一致。

这就是 0.7.1 的全部内容：新 API 只有三个，但把它们写下来、把"不能怎么做"写进测试和
文档，比多写一千行代码更值。
