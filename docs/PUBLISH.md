# 发布到 mooncakes

> 状态：**0.9.0 已于 2026-12-11 发布**（`mooncakes.io` 上可 `moon add HanserWeek/moonweave` 安装，重发同版本会返回 409）。下面的流程留给下一个版本用。

包已经把发布所需的元数据都填好了（`moon.mod` 里的 name / version / license / keywords /
description / repository / readme，根目录有 `LICENSE` 与 `README.md`）。唯一缺的是**发布者身份**：
mooncakes 的登录是 GitHub OAuth，凭据落在本机的 `credentials.json` 里，`moon publish` 只认它。

## 一次性登录（约 10 秒）

```bash
moon login
```

终端会给出一个链接并在浏览器里授权，成功后再执行：

```bash
moon whoami      # 确认已登录、并打印用户名
moon publish     # 正式发布当前版本
```

`moon login` 必须有真实终端（它会检查是否为 tty），所以不能在脚本、CI 或重定向里跑。

## 发布前自检

```bash
moon publish --dry-run    # 只校验，不产生版本
```

## 版本号规则

mooncakes 上同一版本只能发布一次。已经发过的版本要改内容，必须升 `moon.mod` 里的 `version`
（本项目按语义化版本推进，发布说明写在 `docs/release-notes/`）。

## 发布后

- `moon add HanserWeek/moonweave` 即可安装；
- README 与 Release 里同步一次安装方式；
- 如果模块名与账号名不匹配（`moon publish` 报名字校验失败），把 `moon.mod` 的 `name` 改成
  `<你的账号名>/moonweave`，其余不用动。
