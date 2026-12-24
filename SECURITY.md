# 安全说明

Quillterm 是一个**远程终端控制客户端**：能连上桥并知道 token 的人，就可以在电脑终端里执行任意命令
（因为 herdr-core 本身提供完整的终端能力）。请按下面的边界部署和使用。

## 信任边界

- **凭据 = token**：桥的唯一认证方式是共享 token（`token` 文件或环境变量 `BRIDGE_TOKEN`）。
  泄露 token 等同于交出终端控制权。请用 `openssl rand -hex 16` 等方式生成足够随机的值，
  不要复用其他密码，不要把 `token` 文件提交进仓库或发到聊天里。
- **传输**：桥目前使用明文 HTTP/WebSocket，token 放在 URL 查询参数里（`?token=`）。
  只应监听 `127.0.0.1` 或私有加密网络地址（如 Tailscale / WireGuard 网段的 `100.x` 地址），
  **不要绑定 `0.0.0.0`，不要把端口映射到公网**。网络层加密由 Tailscale 等工具提供。
- **本机文件**：桥在本机读取 herdr-core socket 与终端流、Herdr 桌面版配置
  （`~/.config/herdr-app/shared.json`、`view.json`）以及 Claude Code 会话记录里的模型名字段。
  这些内容连同终端画面只会通过你配置的 WebSocket 发给自己的客户端。
- **客户端存储**：手机端 token 明文存放在 App Preferences；Web 控制台 token 存放在浏览器
  `localStorage`；`deploy.sh` 通过 `aa start --ps token` 把 token 作为启动参数传入。
  不要在不受信任的设备或共享账号上使用。
- **App 导出能力**：`EntryAbility` 声明为 `exported: true`（方便 `aa start` 调试），但启动参数
  （`--ps host/token/term`）只在**首次安装、尚未保存配置**时生效；已配置的设备一律以本机保存的
  配置为准，并会在读完配置之后才自动连接。

## 桥已有的防护

- token 为空时拒绝所有连接；比较使用 `crypto.timingSafeEqual`（仅长度不同会提前返回）。
- 默认只监听 `127.0.0.1`；握手日志只记录是否带了 token，不记录 token 内容；启动日志不打印 token。
- WebSocket：手写解析器校验控制帧长度、保留 opcode、分片连续性，单帧与分片累计上限 8 MB；
  定时回 ping/发 pong，45 秒无流量断开。
- WebSocket 升级校验 Origin：请求带了 Origin 时，主机名必须与 Host 一致（忽略端口，兼容鸿蒙
  WebSocket 发送的 `Origin: http://<ip>`），否则返回 403；不带 Origin 的脚本/原生客户端放行。
- HTTP：畸形请求行返回 400，不抛出未捕获异常；静态文件限制在 `web/` 目录内（含路径前缀校验），
  响应带 `X-Content-Type-Options: nosniff`、`X-Frame-Options: DENY`、`Referrer-Policy: no-referrer`。
- Web 控制台不使用 `innerHTML` 拼接服务端返回的字段；不支持 `#<token>` 深链。
- 桥本身不直接执行命令，但会把键盘字节、`terminal.run`（`argv`/`cwd`/`machine`，用于新建终端）和标签/机器等
  JSON 控制消息转给 herdr-core，由其启动进程或操作终端——**能做什么由 herdr-core 的能力边界决定**；
  因此 token 等同于这些终端的完整凭据。
- 与 herdr-core 的 RPC 调用有 30 秒超时，core 断开时挂起的调用全部失败返回。

## 已知取舍（不是漏洞，但请知悉）

- 明文 WebSocket + URL 查询参数传 token：为了兼容手机侧简单接入；请依赖私有网络加密，或将桥
  仅绑定本机并通过 `hdc rport` / SSH 隧道转发。
- 手机端/浏览器端的 token 是明文存储。
- 桥的 `logs/`、PM2 日志会记录连接地址、终端地址、`terminal.run` 的 argv、工作目录等调试信息，
  分享日志前请先检查。

## 依赖安全

- 后端能力来自第三方项目 Herdr / herdr-core（Apache-2.0），请保持其更新；
  Herdr 的安全问题请反馈给 https://github.com/herdrdev/herdr-core 或 https://github.com/herdrdev/herdr-app 。
- 桥唯一的 npm 依赖是 `@xterm/headless`；Web 控制台只内置了 `xterm.js` 资源。

## 报告问题

如果发现本仓库（客户端 / 桥 / 脚本 / 文档）的安全问题，请通过 GitHub 仓库的
**Security → Report a vulnerability**（私密安全公告）报告，不要直接公开 issue。
请尽量附上复现步骤、受影响版本与影响范围；修复后会在 CHANGELOG 与 Release 中说明。
