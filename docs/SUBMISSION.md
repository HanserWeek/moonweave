# 项目申报书 — MoonWeave

> 按赛事「项目申报书样本」的结构填写，可直接粘贴到提交表单。
> 方括号里是需要你替换的个人信息。

## 基本信息

- **项目名称**：MoonWeave：MoonBit 协同文本引擎（CRDT + 增量同步）
- **参赛者**：[参赛者姓名]
- **联系方式**：[手机号 / 邮箱]
- **GitHub 仓库链接**：https://github.com/HanserWeek/moonweave
- **在线演示**：https://hanserweek.github.io/moonweave/
- **已发布包**：`moon add HanserWeek/moonweave`（mooncakes.io，0.9.0）
- **项目方向**：MoonBit 数据同步基础库 / 协同编辑内核
- **是否为移植项目**：否（原创实现；Yjs、Automerge 仅作行为参照，未做逐行移植）

## 项目简介

MoonWeave 是一个用 MoonBit 写的协同文本引擎：多个副本可以在断网状态下各自编辑，重新连接后
自动合并成同一份文本，不需要服务器裁决，也不会出现"最后写入者获胜"导致别人输入被吞掉的情况。
它面向需要多端同时编辑的库作者与应用开发者，提供 YATA 序列 CRDT 内核、状态向量增量同步、
紧凑二进制线格式、格式（粗体/斜体/代码）合并、撤销/重做、在线成员与光标同步、快照压缩，
并自带命令行工具、浏览器双副本演示和一套跨实现线格式校验。全部代码编译到 MoonBit 原生、
WASM、WASM-GC 与 JavaScript 四个后端。

## 核心功能范围

- 提供 YATA 序列 CRDT 文档模型：条目级左右锚点、确定性集成、待定队列、墓碑；
- 提供状态向量增量同步：只传对端缺失的操作，不传整篇文档；
- 提供紧凑二进制线格式（版本 2）：LEB128 + ZigZag + 码点编码、插入/删除游程压缩、自带校验与 8 类错误码；
- 提供格式合并：粗体/斜体/代码等属性按操作合并，支持重叠格式的区间消除与"部分加粗";
- 提供撤销/重做：包括撤销已被其他副本合并过的操作（不产生复活幽灵）；
- 提供在线成员与光标同步（awareness），带心跳超时；
- 提供快照压缩（compaction）：底座折叠后仍可继续编辑，且快照可反复保存/加载不衰减；
- 提供多副本房间与命令行工具：`demo` / `wire` / `chaos` / `bench` / `trace` / `collab` / `persist` / `format` / `verify` / `frames` / `dump`；
- 提供浏览器演示：双副本并排、断网/重连、跨标签页真实双连接（BroadcastChannel）、localStorage 离线恢复、中文输入法组合期保护；
- 提供跨实现校验：`tools/wire_peek.mjs` 是只读 `docs/WIRE.md` 写成的独立 JavaScript 解码器，CI 中与 MoonBit 侧逐字节比对；
- 提供随机模糊测试与收敛性测试：乱序投递、分区重建、24 组种子 × 多副本、失败用例自动最小化；
- 提供 **132 个 MoonBit 测试**，四后端（wasm / wasm-gc / js / native）全绿，CI 覆盖 ubuntu / macos / windows；
- 提供 README、`docs/ALGORITHM.md`、`docs/WIRE.md`、`docs/DESIGN.md`、`docs/TESTING.md`、`docs/POSITIONING.md` 与发布说明。

## 技术亮点（评审关注点）

1. **顺序无关的合并**：同一批操作无论以什么顺序到达，所有副本收敛到同一结果；用 24 组种子的乱序投递测试守住，不收敛就让 CI 变红。
2. **线格式可被第三方重写**：线格式有一份独立 JS 解码器，只依据文档实现，CI 里与参考实现逐字节 diff —— 说明格式是被文档定义的，不是被代码定义的。
3. **格式也是 CRDT**：富文本不是"位置区间"补丁，而是挂在条目上的操作，重叠格式做区间消除，撤销/合并都不会撕裂。
4. **真实的多端演示**：浏览器里两个副本真的通过 BroadcastChannel 交换帧，断网、乱序、中文输入法都能点。
5. **性能有数字**：5,000 字符 / 3 副本 / 300 次离线插入，本地插入 25 µs，重连合并 0.66 ms；一次同步 135 B，整份快照 39,066 B。

## 证据

docs/evidence.png 是一张合成图：上半部分是浏览器里两个副本（网络已断开、指纹一致、两边正文完全相同），
下半部分是 moon run cmd/main -- bench 的实测输出。同一张 docs/demo.jpg 与 docs/screens/*.png
是同一批流程的逐步截图。

## 移植或参考说明

- **原项目名称**：无（本项目为原创实现）
- **参考实现（仅作行为对照，未移植代码）**：
  - Yjs — https://github.com/yjs/yjs （MIT）：YATA 合并语义、增量同步思路
  - Automerge — https://github.com/automerge/automerge （MIT）：快照压缩与撤销的思路
- **原项目许可证**：不适用
- **本项目许可证**：Apache-2.0
