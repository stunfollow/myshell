# TermPerch

Herdr 的第三方 HarmonyOS 手机客户端（**非官方**）。手机上查看、操作电脑上的终端与 Agent：
实时画面、多台电脑切换、工作区管理、主题、快捷键。

> TermPerch 是独立开发的第三方客户端，不是 Herdr 官方产品。终端的创建与运行、进程管理、
> Agent 工作区等能力全部由第三方项目 Herdr / herdr-core 提供，不是本项目的实现；
> 本仓库不包含、也不分发 Herdr 的任何源码或二进制。详见「与 Herdr 的关系」。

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

## 与 Herdr 的关系（重要）

- **TermPerch 是独立的第三方客户端，不是 Herdr 官方产品。** 本项目与 Herdr 项目
  （[herdrdev/herdr-app](https://github.com/herdrdev/herdr-app)、
  [herdrdev/herdr-core](https://github.com/herdrdev/herdr-core)）的开发者/维护者没有隶属、合作或背书关系。
- **能力来源**：终端进程的创建与保活、终端回放、Agent 会话、远程机器（SSH）、工作区与
  机器管理、状态上报等**全部能力都由 Herdr / herdr-core 提供**，属于第三方软件的功能，
  不是本项目的实现。TermPerch 只负责手机端界面与键盘输入转发；`bridge/server.mjs` 是一个适配层，
  通过 herdr-core 的本地 Unix socket RPC 读取画面、转发输入。
- **不在本仓库内**：本仓库不包含、也不重新分发 Herdr 桌面版或 herdr-core 的任何源码、二进制
  或安装包。使用前需要按 Herdr 官方渠道自行安装（两者均以 Apache License 2.0 发布）：
  - Herdr 桌面版：https://github.com/herdrdev/herdr-app （安装说明见其 README）
  - herdr-core（`hc`）：https://github.com/herdrdev/herdr-core
- **协议兼容性**：桥的 9 字节帧格式与 RPC 调用方式（`terminal.list/attach/run/kill/rm/read/label`、
  `machine.*` 等）是对 herdr-core 协议（`crates/herdr-core/src/wire.rs` 等）的兼容实现，
  未拷贝其源码；当前实测兼容 herdr-core 0.1.23。herdr-core 升级后协议如有变化，可能需要同步适配。
- **读取的本机数据**：桥会读取本机 Herdr 桌面版的 `~/.config/herdr-app/shared.json`（工作区颜色）
  与 `view.json`（有效工作区列表），以及 Claude Code 的会话记录里的模型名字段（见「隐私与数据」）。
- **名称与商标**："Herdr"、"herdr-core" 名称及相关标识归其各自权利人所有；本项目名称、界面与
  代码以 Apache-2.0 发布，不授予任何商标权，也不代表得到 Herdr 项目方认可。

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
web/               浏览器控制台（桥自带的静态页面，可选）
src/               HarmonyOS 工程（hvigor 根）
  AppScope/        应用级配置与图标
  entry/src/main/  页面、终端渲染、资源
CHANGELOG.md       版本变更记录
deploy.sh          构建 + 安装 + 启动（macOS，需 DEV、HOST 环境变量）
start.sh           起本机桥（本机 + tailnet 两个实例，用 PID 文件管理）
test/              协议与回环测试脚本（loop.mjs 跑全链路闭环）
releases/          签名 HAP 本地留档（不入库）
PROGRESS.md        开发与自测记录
SECURITY.md        信任边界、部署要求、已知取舍与漏洞报告
LICENSE / NOTICE   Apache-2.0 许可与版权声明
THIRD_PARTY_NOTICES.md  第三方组件、字体、图标许可证与商标声明
licenses/          第三方许可证全文
```

## 环境要求

- **运行时后端（必需）**：herdr-core（`hc`）正在运行，默认 socket 在
  `~/.local/state/herdr-core/default/default.sock`（可用 `HC_SOCKET` 改）。
  herdr-core 是**第三方软件，需另行安装**，不随本仓库分发；见「与 Herdr 的关系」。
- **Herdr 桌面版（可选）**：桥只在你装了它时才读取 `~/.config/herdr-app/shared.json`（工作区配色）和
  `view.json`（工作区过滤）；没装也能用，读不到就自动跳过（手机端用默认配色、不过滤）。
- **桥**：Node.js 20+；**macOS / Linux 已验证，Windows 未验证**（默认 socket 路径与 `start.sh` 未适配 Windows，必要时用 `HC_SOCKET` 指定 socket 并手动起桥）。依赖只有 `@xterm/headless`（`cd bridge && npm install`）。
- **构建 & 装手机（`deploy.sh` 仅支持 macOS）**：DevEco Studio + 华为 command-line-tools
  （`hvigorw`、`hdc`，HarmonyOS SDK API 26；产物可装 HarmonyOS 7 手机/平板）。
  `deploy.sh` 默认使用 `/Applications/DevEco-Studio.app` 和 `~/command-line-tools`，
  可用环境变量 `DEVECO_HOME`、`OHOS_BASE`、`JAVA_HOME` 覆盖。
  Windows / Linux 未验证 `deploy.sh`，可在 DevEco Studio 里手工构建、用 `hdc install` 安装。

## 快速开始

前置：本机已安装并运行 herdr-core；手机与电脑在同一 Tailscale 网络（或先用 USB 反向端口，见「不装手机先验证」）。

```bash
# 1) 生成桥和服务共用的 token（两边一致），放在项目根；只给属主读写
#    （子 shell 里设 umask，不影响当前终端）
(umask 077; openssl rand -hex 16 > token)

# 2) 安装桥依赖（只有 @xterm/headless）
cd bridge && npm install && cd ..

# 3) 起桥（默认 127.0.0.1:8730；手机经 Tailscale 访问时绑 tailnet IP）
#    不要绑 0.0.0.0：桥是明文 HTTP/WS，token 在 URL 里，暴露到局域网等于交出 Shell
BRIDGE_BIND=<tailnet-ip> BRIDGE_PORT=8731 node bridge/server.mjs

# 4) 构建并装到手机（仅 macOS；先按「真机签名」准备好 src/build-profile.local.json5）
#    DEV 用 hdc list targets 查；HOST 填桥地址
export DEV=<设备序列号>
export HOST=ws://<tailnet-ip>:8731/ws
./deploy.sh [终端地址]
```

手机端首次使用：设置 → Computers → `＋ 新增`，填名称、`ws://<ip>:8731/ws`、token。
（`终端地址` 参数可选：启动后自动 attach 到某个终端，例如 `t7`。）

### 真机签名（首次安装必做）

仓库里的 `src/build-profile.json5` 故意**不含签名配置**（证书路径与口令不入库）。`deploy.sh` 构建时会
临时用同目录的 `src/build-profile.local.json5` 覆盖它、构建完还原；没有这个文件 `deploy.sh` 会直接报错。

1. 用 DevEco Studio 打开本仓库的 **`src/` 目录**（hvigor 根，不是仓库根），在弹窗里点「信任项目」。
2. 菜单「文件 → 项目结构 → Signing Configs」，勾选「自动生成签名」（需要登录华为账号），等 Sync 完成。
3. DevEco 会把生成的签名配置写进 `src/build-profile.json5`。把这个文件另存为
   `src/build-profile.local.json5`（完整文件即可；里面 `signingConfigs` 是自动填好的），
   再执行 `git checkout src/build-profile.json5` 把仓库版本还原。
4. 此时 `./deploy.sh` 就会用你的本地签名构建并安装。

### 想换成自己的包名 / 作者名

默认 `bundleName` 是 `com.ronnie.herdrphone`，`vendor`/`author` 是 `ronnie`/`Ronnie`。沿用默认包名也能装到你自己手机上
（不同手机的签名互不影响）。如果要改，需要同步改两处代码：

- `src/AppScope/app.json5` 的 `bundleName`（`deploy.sh` 会自动从这里读取包名）
- `src/entry/src/main/ets/pages/Index.ets` 里 `wants: [{ bundleName: ... }]`（后台保活任务用）

**注意**：改 `bundleName` 等于换一个 App，手机上旧版本要先卸载、本地保存的电脑/Token 配置会丢。

## 不装手机先验证

- **Web 控制台**：起桥后浏览器打开 `http://127.0.0.1:8730/`（或 `http://<绑定地址>:<端口>/`），输入 token 即可
  在浏览器里看终端、发按键；页面里的「只读」按钮可切换能否写入。
- **回环测试**：桥在 `127.0.0.1:8730` 运行、本机 herdr-core 在跑时，执行 `node test/loop.mjs`，
  会自动新建一个临时终端跑完「桥 → core → PTY → 回显 → 退出」全流程并输出 6 项断言结果。
- **USB 反向端口（不经 Tailscale）**：`hdc rport tcp:8732 tcp:8730`，手机上把地址填成
  `ws://127.0.0.1:8732/ws`。

## 常见问题

- **起桥报 `Cannot find package '@xterm/headless'`**：没执行 `cd bridge && npm install`。
- **起桥报 `ENOENT ... token`**：项目根缺少 `token` 文件，按「快速开始」第 1 步生成。
- **克隆在带空格/中文的目录里**：桥已用 `fileURLToPath` 解析路径，正常可用；如果自己改过脚本请注意引号。
- **`deploy.sh` 报缺 `build-profile.local.json5` / `BUILD FAILED`**：先做「真机签名」；
  若提示找不到 `hvigorw` / `hdc` / `node`，确认装了 DevEco Studio 与 command-line-tools，
  或设置 `DEVECO_HOME` / `OHOS_BASE` 指向实际路径。
- **`deploy.sh` 报 `INSTALL FAILED`**：确认手机开了开发者模式与 USB 调试、`hdc list targets` 能看到设备且已授权；
  如果手机上装过**不同签名**的同一包名 App（比如别人构建的），需要先卸载旧版。
- **手机连不上桥**：确认 `BRIDGE_BIND` 绑的是手机能访问的地址（如 Tailscale IP）、`HOST` 与之一致、
  手机和电脑在同一 tailnet、两边 token 一致；可用 `curl http://<ip>:8731/health` 看桥是否在。
- **手机显示已连接但看不到终端**：确认电脑上 herdr-core 正在运行、socket 在默认位置（或 `HC_SOCKET` 指向正确位置）。

## 配置与数据

- 手机侧配置存 Preferences（`herdr_cfg`）：hosts / activeIdx / themeId / machCache / seen
- 桥的 token 文件是唯一凭据，**不入库**（`.gitignore`）
- 电脑版的 `view.json` 决定哪些工作区有效，桥读取后下发给手机做过滤

### 隐私与数据

- **桥在本机读取的内容**（只用于生成画面/状态，不主动上传到任何第三方服务）：
  - herdr-core 的终端列表、画面字节流与标签（经 `~/.local/state/herdr-core/default/default.sock`，可用 `HC_SOCKET` 改）
  - `~/.config/herdr-app/shared.json`（工作区配色）与 `~/.config/herdr-app/view.json`（工作区过滤）
  - 当前 Claude Code 会话的记录文件 `~/.claude/projects/<cwd>/<session>.jsonl`，只读取末尾
    最多 200 KB 并提取最近的 `"model"` 字段（用于显示模型名），按 cwd 缓存 15 秒
- 这些数据只会通过你配置的 WebSocket 连接发给你自己的手机；本项目和代码不包含遥测、统计或
  任何第三方上报。
- 凭据存放位置（请知悉）：手机端 token 以明文存在 App 的 Preferences（`herdr_cfg`）里；
  Web 控制台把 token 存在浏览器 `localStorage`；`deploy.sh` 启动 App 时通过 `aa start --ps token`
  把 token 作为启动参数传入（可在设备启动参数里看到）。敏感环境请勿共享设备或调试日志。

## 安全

- 桥只监听你指定的地址（默认 `127.0.0.1`）；所有 WebSocket 连接必须带正确 token，否则 401；
  token 比较为常量时间，token 为空时拒绝所有连接
- **传输是明文 WebSocket，token 放在 URL 查询参数里**（兼容简单客户端）。因此只应绑定
  `127.0.0.1` 或私有网络地址（如 Tailscale / WireGuard 网段），**不要绑 `0.0.0.0`、不要暴露到公网**；
  别人拿到 token 就等于拿到电脑的终端控制权
- 桥本身不直接执行命令，但会把 WebSocket 发来的键盘字节、JSON 控制消息（包括 `run` 的 `argv`/`cwd`/`machine`，
  用于新建终端）转交给 herdr-core，由 herdr-core 启动进程或操作终端——**拿到 token 就等于拿到这些终端的能力**；
  桥对单帧与分片累计大小设限，对畸形请求返回 400，不提供文件读写接口
- 仓库不含 token、内网地址、签名材料；设备与主机标识、个人邮箱均已脱敏
- 签名材料（证书路径、签名口令）不入库：本地放在 `src/build-profile.local.json5`（已 gitignore），
  构建时 `deploy.sh` 会临时换入、构建完还原；`releases/` 的签名 HAP 同样不入库
- 手机 App 的 `EntryAbility` 对外导出：启动参数（`--ps host/token/term`）**只在首次安装、尚未
  保存配置时生效**，已配置的设备一律以本机保存的配置为准
- 信任边界、已知取舍与漏洞报告方式见 [SECURITY.md](SECURITY.md)

## 已知限制

- 终端解析是 VT 子集：alt-screen（vim/htop）、kitty graphics 未支持
- 工作区的「删除」是结束其中的会话；电脑版删了又重建的同名空间会合并显示
- 浅色主题只影响外壳，终端正文颜色仍来自桥的调色板
- 手机端不修改终端尺寸（否则会顶乱电脑端布局），折行在桥里按视图宽度做

## 版本

- `v1.3.1`：文字收尾（PROGRESS 标题/路径清理、About 显示完整 TermPerch、包名 termperch）
- `v1.3.0`：正式定名 **TermPerch**（应用显示名、文档、Web 控制台、bridge 包名与仓库名）
- `v1.2.15`：临时改名 Quillterm（仅该版本，已由 1.3.0 取代）
- `v1.2.14`：脚本日志路径移到仓库内 `.run/` 私有目录
- `v1.2.13`：脚本与文档细化（start.sh 跨平台/安全、README 安全表述与版本、SECURITY 同步）
- `v1.2.12`：安装体验（真机签名步骤、环境要求、常见问题、Origin 校验、空格路径修复等）
- `v1.2.11`：合规（与 Herdr 的关系、隐私与数据、SECURITY.md）
- `v1.2.10`：安全加固（桥畸形 URL、分片上限、RPC 超时、Web 去 innerHTML/深链、启动参数防劫持）
- `v1.2.9`：修 Claude Code 往上翻没有历史；开源初始版本
- `v1.2.0`：Codex 状态/正文修复汇总、默认窄边模式

完整记录见 [CHANGELOG.md](CHANGELOG.md)。

## 许可证

- 本项目以 [Apache License 2.0](LICENSE) 发布，版权声明见 [NOTICE](NOTICE)。
- 第三方组件（xterm.js、字体、图标等）的许可证见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 `licenses/`。
- Herdr / herdr-core 是第三方软件（Apache-2.0），独立安装、不包含在本仓库中；本项目与 Herdr 项目方无关联，详见「与 Herdr 的关系」。
- Claude / Codex / Gemini / opencode 的名称与图标仅用于标识对应工具，相关商标归各自所有者，Apache-2.0 不授予商标权。

## 开发约定

- 自测截图放 `/tmp`，用完即删，不进仓库
- 提交前跑 `./deploy.sh` 能装能起；构建失败会直接中止，不会静默装旧包
