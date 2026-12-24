# 第三方组件与商标声明

Quillterm 本体以 Apache License 2.0 发布（见 [LICENSE](LICENSE)）。仓库中随附或依赖的第三方组件如下，
各自按其原许可证分发。完整许可证文本放在 [licenses/](licenses/) 目录。

## Herdr / herdr-core（外部后端，采用第三方能力，不包含在本仓库）

- **Herdr**（桌面应用，https://github.com/herdrdev/herdr-app ）与 **herdr-core**（`hc`，终端运行时，
  https://github.com/herdrdev/herdr-core ）是独立的第三方项目，均以 Apache License 2.0 发布。
- Quillterm 是**独立的第三方手机客户端，不是 Herdr 官方产品**；与 herdrdev 及其维护者没有隶属、
  合作或背书关系。"Herdr"、"herdr-core" 名称与标识归其各自权利人所有。
- 终端的创建与保活、终端回放、Agent 会话、远程机器（SSH）、工作区和机器管理等能力全部来自
  Herdr / herdr-core，**不是本项目的能力或实现**。本仓库不包含、也不重新分发 Herdr / herdr-core
  的任何源代码或二进制文件；用户需按官方渠道自行安装。
- 本项目的 `bridge/server.mjs` 实现了与 herdr-core 本地 Unix socket RPC 的兼容通信（帧格式参考
  herdr-core 的协议定义，未拷贝其源码；当前实测兼容 herdr-core 0.1.23）。运行时需要本机已安装
  并运行 herdr-core，其协议变更可能导致不兼容。
- 界面中的图标与字体资源取自 Herdr 桌面版的默认资源（`defaults/icons`、`assets/fonts`），
  它们本身的原始许可证见下表（LobeHub Icons、Simple Icons、Lucide、Geist、JetBrains Mono、
  Nerd Fonts）；不涉及 Herdr 源代码。

## 组件清单

| 组件 | 位置 | 许可证 | 版权 / 来源 |
|---|---|---|---|
| xterm.js 5.5.0 | `web/vendor/xterm.js`、`web/vendor/xterm.css`（取自 `@xterm/xterm@5.5.0` 的 `lib/xterm.js` 与 `css/xterm.css`，与上游文件哈希一致） | MIT | Copyright (c) 2014 The xterm.js authors；Copyright (c) 2012-2013 Christopher Jeffrey；部分源自 Fabrice Bellard 的 vt100（jslinux，Copyright (c) 2011）。<br>https://github.com/xtermjs/xterm.js — 见 `licenses/xterm.js-MIT.txt` |
| @xterm/headless 6.0.0 | `bridge/package.json` 依赖（npm 安装，未入库） | MIT | Copyright (c) The xterm.js authors（与 xterm.js 相同的 MIT 许可）。<br>https://www.npmjs.com/package/@xterm/headless — 见 `licenses/xterm.js-MIT.txt` |
| Geist | `src/entry/src/main/resources/rawfile/fonts/Geist.ttf` | SIL Open Font License 1.1 | Copyright 2024 The Geist Project Authors（https://github.com/vercel/geist-font）。<br>许可证随字体放在同目录，见 `licenses/OFL-Geist.txt` |
| JetBrains Mono | `src/entry/src/main/resources/rawfile/fonts/JetBrainsMono-Variable.ttf` | SIL Open Font License 1.1 | Copyright 2020 The JetBrains Mono Project Authors（https://github.com/JetBrains/JetBrainsMono）。<br>许可证随字体放在同目录，见 `licenses/OFL-JetBrainsMono.txt` |
| Symbols Nerd Font | `src/entry/src/main/resources/rawfile/fonts/SymbolsNerdFont-Regular.ttf` | MIT | Copyright (c) 2014 Ryan L McIntyre（Nerd Fonts Symbols）。<br>许可证随字体放在同目录，见 `licenses/SymbolsNerdFont-MIT.txt` |
| LobeHub Icons | `src/entry/src/main/resources/base/media/claude.svg`、`codex.svg`、`opencode.svg` | MIT | Copyright (c) 2023 LobeHub（https://github.com/lobehub/lobe-icons）。<br>见 `licenses/LobeHub-MIT.txt` |
| Simple Icons | `src/entry/src/main/resources/base/media/gemini.svg` | CC0 1.0（公有领域贡献） | https://simpleicons.org — https://creativecommons.org/publicdomain/zero/1.0/ |
| Lucide | `src/entry/src/main/resources/base/media/agent.svg`（bot 图标，源自 Feather，MIT） | ISC | Copyright (c) Lucide Icons and Contributors（https://lucide.dev）。<br>见 `licenses/Lucide-ISC.txt` |

其余文件（`gear.svg`、`logo.svg`、`refresh.svg`、`app_icon.png`、`icon.png`、`assets/*.png`、
`src/` 下的 ArkTS 源码、`bridge/` 下的 Node 代码、`web/index.html` 等）为本项目原创，
按 Apache License 2.0 发布。

## 商标

- **Claude / Claude Code** 是 Anthropic 的商标；**Codex / OpenAI** 是 OpenAI 的商标；
  **Google Gemini** 是 Google LLC 的商标；**opencode** 是其项目所有者的商标。
- 界面中使用上述名称与图标，仅用于标识用户终端里实际运行的对应工具或会话类型，
  方便用户辨认；不代表本项目与上述公司/项目存在任何关联、合作、赞助或背书。
- 本项目的 Apache-2.0 许可及上述第三方许可证**均不授予任何商标权**。
  如相关权利人提出要求，可自行替换 `resources/base/media/` 下的对应图标。

## 配色

界面内置的若干主题（Atom Dark、Tokyo Night、Dracula、Nord、One Light、GitHub Light、
Solarized、Paper）沿用了对应社区配色方案的名字与视觉风格，仅参考其配色色值，
不包含这些项目的源代码。
