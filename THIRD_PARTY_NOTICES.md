# 第三方组件与商标声明

MyShell 本体以 Apache License 2.0 发布（见 [LICENSE](LICENSE)）。仓库中随附或依赖的第三方组件如下，
各自按其原许可证分发。完整许可证文本放在 [licenses/](licenses/) 目录。

## 组件清单

| 组件 | 位置 | 许可证 | 版权 / 来源 |
|---|---|---|---|
| xterm.js | `web/vendor/xterm.js`、`web/vendor/xterm.css` | MIT | Copyright (c) 2014 The xterm.js authors；Copyright (c) 2012-2013 Christopher Jeffrey；部分源自 Fabrice Bellard 的 vt100（jslinux，Copyright (c) 2011）。<br>https://github.com/xtermjs/xterm.js — 见 `licenses/xterm.js-MIT.txt` |
| @xterm/headless | `bridge/package.json` 依赖（npm 安装，未入库） | MIT | Copyright (c) The xterm.js authors（与 xterm.js 相同的 MIT 许可）。<br>https://www.npmjs.com/package/@xterm/headless — 见 `licenses/xterm.js-MIT.txt` |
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
