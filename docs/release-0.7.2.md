## 重开自己的快照，然后字打不进去了

这是 `load_into` 那条"读回来继续写"路径上一个完全静默的 bug，被新写的示例当场撞出来。

```
BEFORE  重开自己的快照，再打一个字
  loaded 3 len 3 text abc
  after append: ops 1 len 3 text abc      <-- 一个字都没进去，却"成功"了
```

原因是本地计数器没跟着加载进来的 id 前进：快照里带着这个副本号的操作，重开之后
`next_id()` 仍然从 0 开始，新字符拿到一个**已经存在的 id**，集成判定为重复直接返回；
操作日志却照记，快照还在涨，只是文本永远不变。

修法是在集成和 `note_vector` / `adopt_state_vector` 里把本地计数器顶到"见过的最大 seq + 1"。
三个用例钉住了它（`cmd/main/snapshot_test.mbt`）：重开自己的、重开别人的、连续两次重载
指纹一致。

```
AFTER
  append same-client: ops 1 len 4 text abcX pending 0
```

## 新示例：`examples/offline-notes`

一篇笔记就是一个十六进制字符串，存成 txt，用 U 盘/网盘/聊天软件搬到另一台机器，
两台机器各改各的，一条命令合并：

```bash
moon run examples/offline-notes -- new 101 > note.txt
moon run examples/offline-notes -- type "$(cat note.txt)" "购物清单：牛奶" > note.txt
moon run examples/offline-notes -- fork "$(cat note.txt)" 102 > phone.txt
moon run examples/offline-notes -- merge "$(cat note.txt)" "$(cat phone.txt)"
```

```
A  [30 chars · replica 101 · 0 tombstones · epoch 0 · fbe70444]
B  [30 chars · replica 102 · 0 tombstones · epoch 0 · fbe70444]
same text on both sides
```

`fork` 是必须的：两份副本共用同一个副本号，两台机器会给不同字符发出同样的 id，合并时
静默丢一边。示例里专门留了一条"不 fork 就会丢"的反例测试。

合并用的是 `missing_ops`（对方缺哪些操作），不是状态向量 —— 副本可能中间缺一帧，
水位线会把那一段永久跳过。这一条也是 `Session::sync` 用的策略。
