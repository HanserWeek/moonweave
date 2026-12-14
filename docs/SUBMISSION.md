# MoonBit 开源大赛 · 项目申报书

**MoonWeave：MoonBit 协同文本引擎（YATA 序列 CRDT + 增量同步）**

版本 0.9.0（mooncakes 已发布）· 2026-12-14

## 一、基本信息

- **项目名称**：MoonWeave：MoonBit 协同文本引擎（YATA 序列 CRDT + 增量同步）
- **参赛者**：刘哲
- **联系方式**：18815309966 / 3075395620@qq.com
- **GitHub 仓库**：https://github.com/HanserWeek/moonweave
- **在线演示**：https://hanserweek.github.io/moonweave/
- **mooncakes**：moon add HanserWeek/moonweave（版本 0.9.0）
- **项目方向**：MoonBit 数据同步基础库 / 协同编辑内核
- **是否为移植项目**：否（原创实现；Yjs、Automerge 仅作行为参照，未移植代码）
- **开源许可证**：Apache-2.0（OSI 认可）
- **开发语言与工具链**：MoonBit；moon 0.1.20261207，moonc 1.0.0-rc2（≥ 1.0.0-rc1）

## 二、项目简介

MoonWeave 是一个用 MoonBit 写的协同文本引擎：多个副本可以在断网状态下各自编辑，重新连接后自动合并成同一份文本，不需要服务器裁决，也不会出现“最后写入者获胜”导致别人输入被吞掉。它面向需要多端同时编辑的库作者与应用开发者，提供 YATA 序列 CRDT 内核、状态向量增量同步、紧凑二进制线格式、格式（粗体/斜体/代码）合并、撤销/重做、在线成员与光标同步、快照压缩，并自带命令行工具、浏览器双副本演示与跨实现线格式校验。全部代码编译到 MoonBit 原生、WASM、WASM-GC 与 JavaScript 四个后端。

## 三、报名要求逐条对照

### 1. 以 MoonBit 为主要实现语言，moonc ≥ 1.0.0-rc1

全部业务代码为 MoonBit：crdt / codec / session / aware / web 五个包与命令行工具共 165 个 .mbt 文件；JavaScript 只出现在两处：浏览器页面的胶水代码，以及照线格式文档独立重写的校验解码器。
工具链：moon 0.1.20261207，moonc 1.0.0-rc2。复现：moon version。

### 2. GitHub 仓库公开可访问，提交记录清晰

仓库公开；提交按语义化前缀组织（feat / fix / test / docs / ci / chore），每个能力一条提交并写明动机；CHANGELOG.md 按版本记录，docs/release-notes/ 有逐版说明。

### 3. 源代码结构清晰，能够完成声明的核心功能

crdt（文档模型与集成）· codec（线格式与快照）· session（多副本房间）· aware（在线成员与光标）· web（浏览器适配）· cmd/main（命令行工具）· examples（可运行样例）。每个包有 moon.pkg 与生成的 .mbti 接口文件，`moon info` 在 CI 中校验接口漂移。

### 4. 提供 README，说明目标、安装方式、使用方法与示例，并可复现

README 含：项目目标、一行安装（moon add）、在线试玩、快速开始的三条命令、命令行子命令说明、性能数字与复现命令。复现：moon test（132 例）· moon run cmd/main -- demo · moon run cmd/main -- bench。

### 5. 使用持续集成并覆盖检查、构建、测试

GitHub Actions 三条流水线：stable_check.yml（ubuntu / macos / windows 三平台 × moon check --deny-warn + moon build + moon test，含 --release 与接口漂移检查）、pages.yml（构建浏览器演示并部署）、release.yml（推送 tag 自动生成发布说明）。最近一次全绿：check #37、pages #35。

### 6. 提供至少一个可运行示例或最小使用样例

examples/offline-notes：三个副本断网各自记笔记、重连合并的最小样例，含 README 与白盒测试；examples/main.mbt 演示库级 API；cmd/main 提供 demo / wire / chaos / bench / trace / collab / persist / format / verify / frames / dump 十一个可执行子命令。

### 7. 提供完整测试，覆盖核心功能路径

132 个测试用例（165 个 *_test.mbt 文件中的断言集合），覆盖：确定性乱序投递收敛（24 组种子 × 多副本）、分区重建、删除定位、格式合并与区间消除、撤销重做、awareness 心跳超时、线格式往返与错误码、快照压缩与加载、模糊测试失败用例最小化。复现：moon test --target all。

### 8. 发布到 mooncakes.io

已发布：HanserWeek/moonweave@0.9.0（2026-12-11）。安装：moon add HanserWeek/moonweave；注册表接口 https://mooncakes.io/api/v0/modules/HanserWeek/moonweave 返回 0.9.0。

### 9. OSI 认可的开源许可证；如参考或移植其他项目需符合原许可证

本项目 Apache-2.0（OSI 认可），仓库根目录有 LICENSE。未移植任何项目：Yjs 与 Automerge 只作为行为参照（YATA 合并语义、快照压缩思路），代码、数据结构、线格式与工具链适配均为原创，见第七节说明。

## 四、核心功能范围

- YATA 序列 CRDT 文档模型：条目级左右锚点、确定性集成、待定队列、墓碑；
- 状态向量增量同步：只传对端缺失的操作，不传整篇文档；
- 紧凑二进制线格式（版本 2）：LEB128 + ZigZag + 码点编码、插入/删除游程压缩、自带校验与 8 类错误码；
- 格式合并：粗体/斜体/代码按操作合并，重叠格式做区间消除，支持“部分加粗”；
- 撤销/重做：含撤销已被其他副本合并过的操作，不产生复活幽灵；
- 在线成员与光标同步（awareness），带心跳超时；
- 快照压缩（compaction）：底座折叠后仍可继续编辑，快照可反复保存/加载不衰减；
- 多副本房间与十一个命令行子命令；浏览器双副本演示（BroadcastChannel 真实双连接、localStorage 离线恢复、中文输入法组合期保护）；
- 跨实现校验：tools/wire_peek.mjs 只依据 docs/WIRE.md 写成的独立 JavaScript 解码器，CI 中与 MoonBit 侧逐字节比对；
- 文档：README、docs/ALGORITHM.md（算法）、docs/WIRE.md（线格式）、docs/DESIGN.md（取舍）、docs/TESTING.md（测试策略）、docs/POSITIONING.md（定位）、docs/PUBLISH.md（发布流程）。

## 五、技术亮点（评审关注点）

1. **顺序无关的合并**：同一批操作无论以什么顺序到达，所有副本收敛到同一结果；用 24 组种子的乱序投递测试守住，不收敛就让 CI 变红。
2. **线格式可被第三方重写**：线格式有一份只依据文档实现的独立 JS 解码器，CI 里与参考实现逐字节 diff —— 说明格式是被文档定义的，不是被代码定义的。
3. **格式也是 CRDT**：富文本不是“位置区间”补丁，而是挂在条目上的操作；重叠格式做区间消除，撤销与合并都不会撕裂。
4. **真实的多端演示**：浏览器里两个副本真的通过 BroadcastChannel 交换帧：断网、乱序、中文输入法都能点。
5. **性能有数字**：20,000 字符文档上一次按键的同步帧 21 字节，整份快照 20,022 字节（953 倍）；1,000 字符段落线格式 1,015 字节，等价的 JSON 描述 52,778 字节（52 倍）。

## 六、证据

下图上半部分是浏览器里两个副本（网络已断开、指纹一致、两边正文完全相同），下半部分是 moon run cmd/main -- bench 的实测输出。仓库内 docs/demo.jpg 与 docs/screens/*.png 是同一批流程的逐步截图。

![证据](https://raw.githubusercontent.com/HanserWeek/moonweave/main/docs/evidence.png)

## 七、移植或参考说明

- **原项目名称**：无（本项目为原创实现）
- **参考实现（仅行为对照，未移植代码）**：Yjs — https://github.com/yjs/yjs（MIT）：YATA 合并语义
Automerge — https://github.com/automerge/automerge（MIT）：快照压缩与撤销思路
- **原项目许可证**：不适用
- **本项目许可证**：Apache-2.0

## 八、复现步骤

```bash
moon add HanserWeek/moonweave        # 或 git clone 后进入仓库
moon test                            # 132 个用例
moon run cmd/main -- demo            # 三副本断网再重连的合并
moon run cmd/main -- bench           # 性能与体积数字
python3 -m http.server -d web 8000   # 浏览器演示（或直接打开线上 Pages）
```
