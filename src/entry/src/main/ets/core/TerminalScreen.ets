// 最小但真实的 VT 终端仿真：把字节流解析成 cols×rows 网格供 Canvas 绘制。
// 支持：可打印字符（含双宽 CJK）、CR/LF/BS/TAB、CSI 光标移动/清屏/删行/SGR 颜色/滚动区。
// 不支持（v0 有意省略）：alt screen 分离缓冲、kitty graphics、图标字体、套索选择。
// 设计对齐 herdr-core 的 relay 语义：喂进来的是"程序要显示给 viewer 的字节"。

export class Cell {
  ch: string = ' ';
  fg: number = -1; // 调色板索引；-1 = 默认前景
  bg: number = -1; // -1 = 默认背景
  fgRgb: string = ''; // 真彩色前景（Claude Code 的 TUI 全用 RGB，不解析这个会全丢色）
  bgRgb: string = ''; // 真彩色背景（diff 的红/绿底就是它）
  bold: boolean = false;
  dim: boolean = false; // 暗色：工具调用等次要行常用
  ul: boolean = false;
  rev: boolean = false;
  wide: boolean = false; // 双宽字符的后半格
}

// Atom One Dark 调色板（与电脑版 defaults/themes/atom-one-dark.json 对齐）
const PALETTE: string[] = [
  '#454c59', '#e06c75', '#98c379', '#e5c07b', '#61afef', '#c678dd', '#56b6c2', '#abb2bf',
  '#767676', '#e06c75', '#98c379', '#e5c07b', '#61afef', '#c678dd', '#56b6c2', '#abb2bf',
];
const DEF_FG = '#abb2bf';
const DEF_BG = '#21252b';

export class TerminalScreen {
  cols: number;
  rows: number;
  grid: Cell[][] = [];
  cy = 0; // 光标行（0-based）
  cx = 0; // 光标列
  top = 0; // 滚动区上界
  bot = 0; // 滚动区下界
  fg = -1;
  bg = -1;
  fgRgb = '';
  bgRgb = '';
  bold = false;
  dim = false;
  ul = false;
  rev = false;
  dirty = true;
  visible = true;
  // 回滚缓冲：滚出屏幕顶部的行留在这里，供手机端往上翻（和 PC 一致）
  history: Cell[][] = [];
  private static readonly HIST_MAX = 1200;

  constructor(cols: number, rows: number) {
    this.cols = cols;
    this.rows = rows;
    this.bot = rows - 1;
    this.reset();
  }

  reset(): void {
    this.grid = [];
    for (let r = 0; r < this.rows; r++) {
      const row: Cell[] = [];
      for (let c = 0; c < this.cols; c++) row.push(new Cell());
      this.grid.push(row);
    }
    this.history = [];
    this.cy = 0;
    this.cx = 0;
    this.top = 0;
    this.bot = this.rows - 1;
    this.fg = -1;
    this.bg = -1;
    this.fgRgb = '';
    this.bgRgb = '';
    this.bold = false;
    this.ul = false;
    this.rev = false;
    this.dirty = true;
  }

  historyLen(): number { return this.history.length; }
  historyRuns(i: number): Run[] { return this.runsOf(this.history[i]); }

  private archive(row: Cell[]): void {
    this.history.push(row);
    const max = TerminalScreen.HIST_MAX;
    if (this.history.length > max + 200) this.history.splice(0, this.history.length - max);
  }

  private blank(): Cell {
    const c = new Cell();
    c.fg = this.fg;
    c.bg = this.bg;
    c.fgRgb = this.fgRgb;
    c.bgRgb = this.bgRgb;
    return c;
  }

  private clampX(): void {
    if (this.cx < 0) this.cx = 0;
    if (this.cx >= this.cols) this.cx = this.cols - 1;
  }
  private clampY(): void {
    if (this.cy < 0) this.cy = 0;
    if (this.cy >= this.rows) this.cy = this.rows - 1;
  }

  private scrollUp(n: number): void {
    for (let i = 0; i < n; i++) {
      if (this.top === 0) this.archive(this.grid[this.top]);
      this.grid.splice(this.top, 1);
      const row: Cell[] = [];
      for (let c = 0; c < this.cols; c++) row.push(new Cell());
      this.grid.splice(this.bot, 0, row);
    }
  }
  private scrollDown(n: number): void {
    for (let i = 0; i < n; i++) {
      this.grid.splice(this.bot, 1);
      this.grid.splice(this.top, 0, this.newRow());
    }
  }

  // 供页面在 attach 前锁定尺寸；resize 是整机重建（v0 不保 scrollback）
  resize(cols: number, rows: number): void {
    this.cols = cols;
    this.rows = rows;
    this.reset();
  }

  private put(ch: string): void {
    const w = charWidth(ch);
    if (this.cx + w > this.cols) {
      // 自动换行
      this.cx = 0;
      if (this.cy === this.bot) this.scrollUp(1);
      else this.cy++;
    }
    const cell = this.grid[this.cy][this.cx];
    cell.ch = ch;
    cell.fg = this.fg;
    cell.bg = this.bg;
    cell.fgRgb = this.fgRgb;
    cell.bgRgb = this.bgRgb;
    cell.bold = this.bold;
    cell.dim = this.dim;
    cell.ul = this.ul;
    cell.rev = this.rev;
    cell.wide = false;
    if (w === 2 && this.cx + 1 < this.cols) {
      const filler = this.grid[this.cy][this.cx + 1];
      filler.ch = '';
      filler.bg = this.bg;
      filler.bgRgb = this.bgRgb;
      filler.wide = true;
    }
    this.cx += w;
  }

  private csi(params: number[], priv: string, final: string): void {
    const def = (i: number, d: number): number => {
      const v = params[i];
      return v === undefined || Number.isNaN(v) ? d : v;
    };
    switch (final) {
      case 'A': this.cy -= def(0, 1); this.clampY(); break;
      case 'B': this.cy += def(0, 1); this.clampY(); break;
      case 'C': this.cx += def(0, 1); this.clampX(); break;
      case 'D': this.cx -= def(0, 1); this.clampX(); break;
      case 'E': this.cy += def(0, 1); this.cx = 0; this.clampY(); break;
      case 'F': this.cy -= def(0, 1); this.cx = 0; this.clampY(); break;
      case 'G': this.cx = def(0, 1) - 1; this.clampX(); break;
      case 'H':
      case 'f': {
        const rr = params.length > 0 ? def(0, 1) : 1;
        const cc = params.length > 1 ? def(1, 1) : 1;
        this.cy = rr - 1;
        this.cx = cc - 1;
        if (priv === '?') break;
        this.clampY();
        this.clampX();
        break;
      }
      case 'J': this.eraseDisplay(def(0, 0)); break;
      case 'K': this.eraseLine(def(0, 0)); break;
      case 'L': this.insertLines(def(0, 1)); break;
      case 'M': this.deleteLines(def(0, 1)); break;
      case 'P': this.deleteChars(def(0, 1)); break;
      case '@': this.insertChars(def(0, 1)); break;
      case 'X': this.eraseChars(def(0, 1)); break;
      case 'S': this.scrollUp(def(0, 1)); break;
      case 'T': this.scrollDown(def(0, 1)); break;
      case 'd': this.cy = def(0, 1) - 1; this.clampY(); break;
      case 'c': this.clampX(); this.clampY(); break;
      case 'r': {
        const t = def(0, 1) - 1;
        const b = params.length > 1 ? def(1, this.rows) - 1 : this.rows - 1;
        this.top = t < 0 ? 0 : t;
        this.bot = b >= this.rows ? this.rows - 1 : b;
        if (this.bot <= this.top) this.bot = this.rows - 1;
        this.cy = this.top;
        this.cx = 0;
        break;
      }
      case 'h':
      case 'l':
        if (priv === '?' && (final === 'h' || final === 'l')) {
          // 光标显隐 25；其余模式 v0 忽略
          if (params.indexOf(25) >= 0) this.visible = final === 'h';
        }
        break;
      case 'm': this.sgr(params); break;
      default: break;
    }
  }

  private insertLines(n: number): void {
    if (this.cy < this.top || this.cy > this.bot) return;
    for (let i = 0; i < n; i++) {
      this.grid.splice(this.cy, 0, this.newRow());
      this.grid.splice(this.bot + 1, 1);
    }
  }
  private deleteLines(n: number): void {
    if (this.cy < this.top || this.cy > this.bot) return;
    for (let i = 0; i < n; i++) {
      this.grid.splice(this.cy, 1);
      this.grid.splice(this.bot, 0, this.newRow());
    }
  }
  private insertChars(n: number): void {
    const row = this.grid[this.cy];
    for (let i = 0; i < n; i++) {
      row.splice(this.cx, 0, this.blank());
      if (row.length > this.cols) row.splice(this.cols, 1);
    }
  }
  private deleteChars(n: number): void {
    const row = this.grid[this.cy];
    for (let i = 0; i < n; i++) {
      row.splice(this.cx, 1);
      row.push(this.blank());
    }
  }
  private eraseChars(n: number): void {
    const row = this.grid[this.cy];
    for (let i = 0; i < n && this.cx + i < this.cols; i++) row[this.cx + i] = this.blank();
  }

  private newRow(): Cell[] {
    const row: Cell[] = [];
    for (let c = 0; c < this.cols; c++) row.push(this.blank());
    return row;
  }

  private eraseDisplay(mode: number): void {
    if (mode === 2 || mode === 3) {
      for (let r = 0; r < this.rows; r++) for (let c = 0; c < this.cols; c++) this.grid[r][c] = this.blankCell();
      return;
    }
    if (mode === 0) {
      for (let c = this.cx; c < this.cols; c++) this.grid[this.cy][c] = this.blankCell();
      for (let r = this.cy + 1; r < this.rows; r++) for (let c = 0; c < this.cols; c++) this.grid[r][c] = this.blankCell();
    } else if (mode === 1) {
      for (let r = 0; r < this.cy; r++) for (let c = 0; c < this.cols; c++) this.grid[r][c] = this.blankCell();
      for (let c = 0; c <= this.cx && c < this.cols; c++) this.grid[this.cy][c] = this.blankCell();
    }
  }
  private blankCell(): Cell {
    const c = new Cell();
    c.bg = this.bg;
    c.bgRgb = this.bgRgb;
    return c;
  }

  private eraseLine(mode: number): void {
    const row = this.grid[this.cy];
    if (mode === 2) {
      for (let c = 0; c < this.cols; c++) row[c] = this.blankCell();
    } else if (mode === 0) {
      for (let c = this.cx; c < this.cols; c++) row[c] = this.blankCell();
    } else if (mode === 1) {
      for (let c = 0; c <= this.cx && c < this.cols; c++) row[c] = this.blankCell();
    }
  }

  private sgr(params: number[]): void {
    if (params.length === 0) params = [0];
    let i = 0;
    while (i < params.length) {
      const p = params[i];
      if (p === 0) {
        this.fg = -1; this.bg = -1; this.fgRgb = ''; this.bgRgb = '';
        this.bold = false; this.dim = false; this.ul = false; this.rev = false;
      } else if (p === 1) this.bold = true;
      else if (p === 2) this.dim = true;
      else if (p === 4) this.ul = true;
      else if (p === 7) this.rev = true;
      else if (p === 22) { this.bold = false; this.dim = false; }
      else if (p === 24) this.ul = false;
      else if (p === 27) this.rev = false;
      else if (p >= 30 && p <= 37) { this.fg = p - 30; this.fgRgb = ''; }
      else if (p === 39) { this.fg = -1; this.fgRgb = ''; }
      else if (p >= 40 && p <= 47) { this.bg = p - 40; this.bgRgb = ''; }
      else if (p === 49) { this.bg = -1; this.bgRgb = ''; }
      else if (p >= 90 && p <= 97) { this.fg = p - 90 + 8; this.fgRgb = ''; }
      else if (p >= 100 && p <= 107) { this.bg = p - 100 + 8; this.bgRgb = ''; }
      else if (p === 38 || p === 48) {
        // 真彩色 / 256 色：Claude Code 的 TUI 全用 38;2;r;g;b，不解析这里就会丢掉所有工具调用颜色
        const mode = params[i + 1];
        if (mode === 5) {
          const n = params[i + 2];
          const hex = xterm256hex(Number.isNaN(n) ? 7 : n);
          if (p === 38) { this.fgRgb = hex; this.fg = -1; } else { this.bgRgb = hex; this.bg = -1; }
          i += 2;
        } else if (mode === 2) {
          const r = params[i + 2] | 0, g = params[i + 3] | 0, b = params[i + 4] | 0;
          const hex = rgbHex(r, g, b);
          if (p === 38) { this.fgRgb = hex; this.fg = -1; } else { this.bgRgb = hex; this.bg = -1; }
          i += 4;
        } else {
          i += 1; // 未知扩展形式，至少别把后面的参数吞错位
        }
      }
      i++;
    }
  }

  // 喂一段已解码文本
  writeText(s: string): void {
    let i = 0;
    const n = s.length;
    while (i < n) {
      const code = s.codePointAt(i) as number;
      const cl = countChars(code);
      const ch = s.substr(i, cl);
      i += cl;
      if (code === 0x1b) {
        if (i >= n) break;
        const next = s[i];
        if (next === '[') {
          i++;
          // 私有标记可能不止 '?'（还有 > = <），中间字节 0x20-0x2F 也要吃掉，否则会漏成正文
          let priv = '';
          while (i < n && s[i] >= '<' && s[i] <= '?') { priv += s[i]; i++; }
          let paramStr = '';
          while (i < n && ((s[i] >= '0' && s[i] <= '9') || s[i] === ';' || s[i] === ':')) { paramStr += s[i]; i++; }
          while (i < n && s[i] >= ' ' && s[i] <= '/') { i++; }
          if (i >= n) break;
          const final = s[i];
          i++;
          const params = paramStr.length === 0 ? [] : paramStr.split(';').map((x) => (x.length === 0 ? NaN : parseInt(x, 10)));
          this.csi(params, priv, final);
          this.dirty = true;
        } else if (next === ']') {
          i++;
          while (i < n && s.codePointAt(i) !== 0x07 && s.codePointAt(i) !== 0x1b) i++;
          if (i < n && s.codePointAt(i) === 0x07) i++;
          // ST (\x1b\\) 的前导 ESC 留给下一轮处理
        } else if (next === 'P' || next === 'X' || next === '^' || next === '_') {
          i++;
          while (i < n && s.codePointAt(i) !== 0x07 && s.codePointAt(i) !== 0x1b) i++;
          if (i < n && s.codePointAt(i) === 0x07) i++;
        } else if (next === 'M') {
          i++; this.reverseIndex();
        } else if (next === 'D') {
          i++; this.indexDown();
        } else if (next === 'E') {
          i++; this.cx = 0; this.indexDown();
        } else if (next === '7') { i++; this.saveCursor(); }
        else if (next === '8') { i++; this.restoreCursor(); }
        else if (next === 'c') { i++; this.reset(); }
        else { i++; }
      } else if (code === 0x0d) {
        this.cx = 0;
      } else if (code === 0x0a) {
        // 换行：只移动光标，不往网格里写字符（之前 put('\n') 会污染一格）
        this.cx = 0;
        if (this.cy === this.bot) this.scrollUp(1);
        else if (this.cy < this.rows - 1) this.cy++;
      } else if (code === 0x08) {
        if (this.cx > 0) this.cx--;
      } else if (code === 0x09) {
        this.cx = Math.min(this.cols - 1, (Math.floor(this.cx / 8) + 1) * 8);
      } else if (code === 0x07) {
        // BEL 忽略
      } else if (code < 0x20) {
        // 其它控制符忽略
      } else {
        this.put(ch);
      }
    }
    this.dirty = true;
  }

  private revRows = 0;
  private indexDown(): void {
    if (this.cy === this.bot) this.scrollUp(1);
    else if (this.cy < this.rows - 1) this.cy++;
    this.dirty = true;
  }
  private reverseIndex(): void {
    if (this.cy === this.top) {
      this.grid.splice(this.bot + 1, 0, this.newRow());
      this.grid.splice(this.top, 1);
    } else if (this.cy > this.top) this.cy--;
    this.dirty = true;
  }

  private savedY = 0;
  private savedX = 0;
  private saveCursor(): void {
    this.savedY = this.cy;
    this.savedX = this.cx;
  }
  private restoreCursor(): void {
    this.cy = this.savedY;
    this.cx = this.savedX;
    this.clampY();
    this.clampX();
    this.dirty = true;
  }

  cellColor(cell: Cell, wantFg: boolean): string {
    let idx = wantFg ? cell.fg : cell.bg;
    let rgb = wantFg ? cell.fgRgb : cell.bgRgb;
    if (cell.rev) {
      idx = wantFg ? cell.bg : cell.fg;
      rgb = wantFg ? cell.bgRgb : cell.fgRgb;
    }
    if (rgb.length > 0) return rgb;
    if (idx < 0) {
      if (wantFg) return cell.dim ? '#828a95' : DEF_FG; // dim 用略暗前景，工具调用块才可见
      return DEF_BG;
    }
    return PALETTE[idx >= 0 && idx < 16 ? idx : 7];
  }

  // 按行导出带色文字片段，供原生 Text/Span 渲染（系统字体自带 CJK，颜色正确）。
  rowRuns(r: number): Run[] { return this.runsOf(this.grid[r]); }

  private runsOf(row: Cell[]): Run[] {
    const runs: Run[] = [];
    if (!row) return runs;
    let cur = '';
    let curFg = DEF_FG;
    let curBg = DEF_BG;
    let curBold = false;
    for (let c = 0; c < this.cols; c++) {
      const cell = row[c];
      if (!cell) continue;
      if (cell.wide) continue;
      const fg = this.cellColor(cell, true);
      const bg = this.cellColor(cell, false);
      if (cur !== '' && (fg !== curFg || bg !== curBg || cell.bold !== curBold)) {
        runs.push({ text: cur, fg: curFg, bg: curBg, bold: curBold });
        cur = '';
      }
      // 无字形空格用普通空格；保留原字符
      cur += cell.ch === '' ? ' ' : textGlyph(cell.ch);
      curFg = fg;
      curBg = bg;
      curBold = cell.bold;
    }
    if (cur !== '') runs.push({ text: cur, fg: curFg, bg: curBg, bold: curBold });
    return runs;
  }
}

export interface Run {
  text: string;
  fg: string;
  bg: string;
  bold: boolean;
}

// 鸿蒙的 emoji 字体会抢走这些符号，画成蓝方块/彩色 emoji，fontColor 完全失效。
// ⏺ → ● 保证和 PC 一样是"跟随配色的实心圆点"；旋转星号各帧字宽不同会引起抖动，
// 统一成一个固定字形 ✻（动态效果交给界面层做闪烁）
function textGlyph(ch: string): string {
  if (ch === '⏺') return '●';
  if (ch.length === 1 && '✳✶✻✽✢✣✤✱✲❋✦✷✸✹✺❃'.indexOf(ch) >= 0) return '✻';
  return ch;
}

function rgbHex(r: number, g: number, b: number): string {  const h = (v: number): string => {
    const x = v < 0 ? 0 : v > 255 ? 255 : v;
    return (x < 16 ? '0' : '') + x.toString(16);
  };
  return '#' + h(r) + h(g) + h(b);
}

// xterm 256 色 → hex。前 16 个直接映射主题调色板，保持和 PC 一致。
const CUBE = [0, 95, 135, 175, 215, 255];
function xterm256hex(n: number): string {
  if (!(n >= 0)) return PALETTE[7];
  if (n < 16) return PALETTE[n];
  if (n >= 232) {
    const v = 8 + (Math.min(n, 255) - 232) * 10;
    return rgbHex(v, v, v);
  }
  const c = n - 16;
  return rgbHex(CUBE[Math.floor(c / 36) % 6], CUBE[Math.floor(c / 6) % 6], CUBE[c % 6]);
}

function charWidth(ch: string): number {
  const code = ch.codePointAt(0) as number;
  if ((code >= 0x1100 && code <= 0x115f) ||
      (code >= 0x2e80 && code <= 0xa4cf && code !== 0x303f) ||
      (code >= 0xac00 && code <= 0xd7a3) ||
      (code >= 0xf900 && code <= 0xfaff) ||
      (code >= 0xfe10 && code <= 0xfe19) ||
      (code >= 0xfe30 && code <= 0xfe6f) ||
      (code >= 0xff00 && code <= 0xff60) ||
      (code >= 0xffe0 && code <= 0xffe6) ||
      (code >= 0x20000 && code <= 0x3fffd)) return 2;
  return 1;
}

function countChars(code: number): number {
  return code > 0xffff ? 2 : 1;
}
