# offline-notes —— 一台机器改，另一台机器也改，然后合并

一个"没有服务器"的笔记：整篇笔记就是一个十六进制字符串，存成 `.txt` 就能用 U 盘、网盘、
聊天软件搬来搬去。两台机器各自改各自的副本，最后一条命令合并，两边的修改都在。

```bash
cd moonweave

# 笔记本上：新建并写一句
moon run examples/offline-notes -- new 101 > note.txt
moon run examples/offline-notes -- type "$(cat note.txt)" "购物清单：牛奶" > note.txt

# 把副本交给手机，并给它一个自己的副本号
moon run examples/offline-notes -- fork "$(cat note.txt)" 102 > phone.txt

# 两台机器各写各的（这里直接在同一个 shell 里模拟）
moon run examples/offline-notes -- type "$(cat note.txt)"  " [笔记本补：鸡蛋]" > note.txt
moon run examples/offline-notes -- type "$(cat phone.txt)" " [手机补：咖啡]" > phone.txt

# 合并：两个方向结果一样
moon run examples/offline-notes -- merge "$(cat note.txt)" "$(cat phone.txt)"
moon run examples/offline-notes -- show <合并输出的最后一行>
```

合并输出：

```
A  [30 chars · replica 101 · 0 tombstones · epoch 0 · fbe70444]
B  [30 chars · replica 102 · 0 tombstones · epoch 0 · fbe70444]
same text on both sides
```

两边指纹相同，文字是"购物清单：牛奶 [笔记本补：鸡蛋] [手机补：咖啡]"——**没有一条被覆盖**。

## 为什么需要 `fork`（这一条是真踩过的坑）

两份副本如果共用同一个副本号（replica id），两台机器会给不同的字符发出**同样的 id**，
合并时对方会把它们当成重复操作丢掉 —— 表面现象是"合并成功但少了一段"。

`fork` 只做一件事：把文字原样复制过去，但换上新的副本号。副本号存在笔记的元数据里，所以
之后每次 `type` 都还是用这个号，删掉文件重开也一样。

## 这个例子真正在验证什么

- `codec.save` / `load_into`：一篇笔记 = 一份快照，可读可写可搬。
- `Doc::missing_ops`：合并用"对方缺哪些操作"来算，而不是状态向量 —— 副本可能中间缺一帧，
  水位线（state vector）会把那一段永久跳过。
- `Doc::type_text`：合并后再继续打字仍然收敛。

`merge_wbtest.mbt` 把这三条都钉成测试：fork 之后能合并、不 fork 会丢（故意的反例）、
合并后两边指纹一致。

## 文件

| 文件 | 作用 |
| --- | --- |
| `notes.mbt` | 打开/盖章/交换/摘要，全部是普通函数，可以单独测 |
| `main.mbt` | 只做参数分发：`new` / `fork` / `show` / `type` / `merge` |
| `merge_wbtest.mbt` | 白盒测试：副本号、合并、反例 |
