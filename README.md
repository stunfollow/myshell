# MyShell

Herdr 的手机端（HarmonyOS / ArkTS）。手机上查看、操作电脑上的终端与 Agent：
实时画面、多台电脑切换、工作区管理、主题、快捷键。

```
手机 (ArkTS / ArkUI)
   │  WebSocket（token 鉴权，二进制帧 = 键盘字节）
   ▼
bridge (Node.js，零依赖 WebSocket 实现)
   │  Unix socket + 9 字节帧协议
   ▼
herdr-core ──► 终端进程（本地或远程机器上的会话）
```

手机不承载进程，只镜像 core 持有的真终端。桥负责把终端字节流解析成
「行 + 颜色」（xterm-headless 在桥里做权威解析），手机只做渲染。

## 功能

- **实时终端**：颜色、粗体、表格竖线对齐、空行保留；自然折行与刻意换行区分
- **多电脑**：设置里登记多台电脑（名称 / 地址 / Token），左下角一键切换；
  每台电脑的工作区、机器列表互相独立
- **工作区**：按电脑分组显示；每台电脑一个 `＋` 新建；长按可重命名 / 删除
- **机器（Machines）**：挂在各自电脑下面，可新增 / 编辑 / 移除（走 core 的 machine RPC）
- **Agent 分组**：运行中 / 待处理 / 已完成 / 空闲，和桌面版状态语义一致
- **主题**：8 套（深色 4 + 浅色 4），横向 4 个一排，点击即时生效
- **输入**：底部输入框 + `↑` 发送；两行快捷键（Esc / ^C / ^V / Tab / ⇧⇥ / ⏎、← → ↑ ↓ / 换行 / ⌘）
- **快捷输入**：右下 `⌘` 弹出常用斜杠命令（/new、/compact、/model…），点一条填进输入框；
  直接输入 `/xxx` 会逐字打进终端，触发 TUI 自带的补全菜单
- **连接状态**：左下角电脑名旁的圆点（绿=已连接、红=连不上、空心=正在连）；
  侧栏右上角 ↻ 手动刷新（断开重连 + 重新拉列表）
- **稳定连接**：桥按 RFC 回 pong + 双向心跳，断线 0.4 秒内自动重连，历史不丢

- **后台保活**：`dataTransfer` 连续任务，退到后台不掉线

## 目录

```
bridge/            桥（server.mjs、package.json）
src/               HarmonyOS 工程（hvigor 根）
  AppScope/        应用级配置与图标
  entry/src/main/  页面、终端渲染、资源
CHANGELOG.md       版本变更记录
deploy.sh          构建 + 安装 + 启动（需 DEV、HOST 环境变量）
start.sh           起本机桥
test/              协议与回环测试脚本
releases/          签名 HAP 本地留档（不入库）
PROGRESS.md        开发与自测记录
LICENSE / NOTICE   Apache-2.0 许可与版权声明
THIRD_PARTY_NOTICES.md  第三方组件、字体、图标许可证与商标声明
licenses/          第三方许可证全文
```

## 依赖

- HarmonyOS SDK / DevEco Studio（API 26），命令行 hvigor 可构建
- Node.js 20+（桥）
- herdr-core（本机或可 SSH 到达的机器）
- 桥依赖：`cd bridge && npm install`（只有 `@xterm/headless`）

## 快速开始

```bash
# 1) 生成桥和服务共用的 token（两边一致），放在项目根
openssl rand -hex 16 > token

# 2) 起桥（默认 127.0.0.1:8730；手机经 Tailscale 访问时绑 tailnet IP）
#    不要绑 0.0.0.0：桥是明文 HTTP/WS，token 在 URL 里，暴露到局域网等于交出 Shell
BRIDGE_BIND=<tailnet-ip> BRIDGE_PORT=8731 node bridge/server.mjs

# 3) 构建并装到手机（DEV 用 hdc list targets 查）
export DEV=<设备序列号>
export HOST=ws://<tailnet-ip>:8731/ws
./deploy.sh <终端地址>
```

手机端首次使用：设置 → Computers → `＋ 新增`，填名称、`ws://<ip>:8731/ws`、token。

## 配置与数据

- 手机侧配置存 Preferences（`herdr_cfg`）：hosts / activeIdx / themeId / machCache / seen
- 桥的 token 文件是唯一凭据，**不入库**（`.gitignore`）
- 电脑版的 `view.json` 决定哪些工作区有效，桥读取后下发给手机做过滤

## 安全

- 桥只监听你指定的地址；所有连接必须带正确 token，否则 401
- 桥不提供文件写入能力；机器/工作区操作走 core 自身的 RPC
- 仓库不含 token、内网地址、签名材料；设备与主机标识已脱敏
- 签名材料（证书路径、签名口令）不入库：本地放在 `src/build-profile.local.json5`（已 gitignore），
  构建时 `deploy.sh` 会临时换入、构建完还原；`releases/` 的签名 HAP 同样不入库

## 已知限制

- 终端解析是 VT 子集：alt-screen（vim/htop）、kitty graphics 未支持
- 工作区的「删除」是结束其中的会话；电脑版删了又重建的同名空间会合并显示
- 浅色主题只影响外壳，终端正文颜色仍来自桥的调色板
- 手机端不修改终端尺寸（否则会顶乱电脑端布局），折行在桥里按视图宽度做

## 版本

- `v1.2.0`：Codex 状态/正文修复汇总、默认窄边模式（2026-12-05）
- `v1.0.8`：修 Codex 状态后缀跨行时错位留残段（2026-12-05）
- `v1.0.7`：Codex 工作状态常驻卡片底部（对齐 CC 的状态行）（2026-12-05）
- `v1.0.6`：修 Codex 状态行「时有时没有」（消息后缀被当页脚丢掉）（2026-12-05）
- `v1.0.5`：聊天区底部预留两行空白，Codex 工作时正文不再上下跳（2026-12-05）
- `v1.0.4`：回滚 Codex 工作行常驻（会把正常消息当状态行吃掉）（2026-12-05）
- `v1.0.3`：Codex 工作行常驻（已回滚）
- `v1.0.2`：输入框下方显示模型·话题名、聊天区底部裁干净、窄轨 Agent 列表与宽边一致（2026-12-05）
- `v1.0.1`：代码审查后的集中修复（粗体、连接状态机、横线裁剪、历史重复等）+ 桥的协议与安全加固（2026-11-19）
- `v1.0.0`：稳定连接（修 60 秒断线）、新建 shell 空白修复、快捷输入、主题、多电脑（2026-11-19）
- `v0.1.0`：多电脑、工作区管理、主题、发送修复（2026-11-18）

完整记录见 [CHANGELOG.md](CHANGELOG.md)。

## 许可证

- 本项目以 [Apache License 2.0](LICENSE) 发布，版权声明见 [NOTICE](NOTICE)。
- 第三方组件（xterm.js、字体、图标等）的许可证见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 `licenses/`。
- Claude / Codex / Gemini / opencode 的名称与图标仅用于标识对应工具，相关商标归各自所有者，Apache-2.0 不授予商标权。

## 开发约定

- 自测截图放 `/tmp`，用完即删，不进仓库
- 提交前跑 `./deploy.sh` 能装能起；构建失败会直接中止，不会静默装旧包
