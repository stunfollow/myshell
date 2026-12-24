// 首页：仿 Herdr 桌面版视觉（Atom One Dark）左右分栏，侧栏收窄且常驻。
//   左栏(常驻)：品牌 · 会话(按状态分组, 彩色首字母头像, 状态点) · 底部设置
//   右栏：会话标签 · 圆角终端卡片(Span 原生渲染) · 提示条 · 输入
// 数据来自 herdr-core（经桥）。attach 时定死尺寸，不发 RESIZE。

import webSocket from '@ohos.net.webSocket';
import util from '@ohos.util';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import dataPreferences from '@ohos.data.preferences';
import display from '@ohos.display';
import common from '@ohos.app.ability.common';
import { font } from '@kit.ArkUI';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent } from '@kit.AbilityKit';
import { TerminalScreen, Run } from '../core/TerminalScreen';

// 快捷输入：常见斜杠命令（点了填进输入框，可再补参数后发送）
interface QuickCmd { cmd: string; label: string; }
const QUICK_CMDS: QuickCmd[] = [
  { cmd: '/new', label: '新会话' },
  { cmd: '/compact', label: '压缩上下文' },
  { cmd: '/clear', label: '清空对话' },
  { cmd: '/model', label: '切换模型' },
  { cmd: '/status', label: '状态' },
  { cmd: '/cost', label: '用量 / 花费' },
  { cmd: '/resume', label: '恢复历史会话' },
  { cmd: '/init', label: '初始化项目说明' },
  { cmd: '/help', label: '帮助' },
];
// WebSocket 关闭事件带回来的信息（用于日志：分清是网络断还是服务端关）
interface WsCloseInfo { code?: number; reason?: string; }

const COLS = 48;
const ROWS = 22;
const DEF_HOST = 'ws://10.0.2.2:8730/ws';

// Atom One Dark 令牌（对齐 defaults/themes/atom-one-dark.json）
const GREEN = '#98c379';
const YELLOW = '#e5c07b';
const PURPLE = '#c678dd';
const CYAN = '#56b6c2';
const RED = '#e06c75';
const CARD_EDGE = '#91b6ee'; // 桌面版聊天面板那圈淡蓝描边（截图取色）
const AVATARS: string[] = [GREEN, YELLOW, PURPLE, '#61afef', CYAN, RED];
const SPACE_COLORS: string[] = [GREEN, YELLOW, '#61afef', PURPLE, CYAN, RED];


// ── 主题：深色 4 个、浅色 4 个，参照桌面版配色 ──
interface ThemeDef {
  id: string; name: string;
  bg: string; panel: string; card: string; head: string; key: string; sel: string;
  border: string; fg: string; muted: string; ph: string; accent: string;
}
const THEMES: ThemeDef[] = [
  { id: 'atom', name: 'Atom Dark', bg: '#21252b', panel: '#1b1e24', card: '#282c34', head: '#2c313a', key: '#2a2f37', sel: '#242830', border: '#3b4048', fg: '#abb2bf', muted: '#7f8891', ph: '#8b929c', accent: '#61afef' },
  { id: 'tokyo', name: 'Tokyo Night', bg: '#1a1b26', panel: '#16161e', card: '#24283b', head: '#292e42', key: '#2a2f45', sel: '#2f334d', border: '#3b4261', fg: '#c0caf5', muted: '#7aa2f7', ph: '#8b9bd0', accent: '#7aa2f7' },
  { id: 'dracula', name: 'Dracula', bg: '#282a36', panel: '#21222c', card: '#343746', head: '#383a4c', key: '#3c3f51', sel: '#44475a', border: '#4a4d63', fg: '#f8f8f2', muted: '#8a8fb5', ph: '#a4a7c4', accent: '#bd93f9' },
  { id: 'nord', name: 'Nord', bg: '#2e3440', panel: '#272c36', card: '#3b4252', head: '#3f4758', key: '#434c5e', sel: '#4c566a', border: '#4c566a', fg: '#d8dee9', muted: '#8291a8', ph: '#9aa7bb', accent: '#88c0d0' },
  { id: 'light1', name: 'One Light', bg: '#fafafa', panel: '#eaeaeb', card: '#ffffff', head: '#f2f2f3', key: '#e6e6e7', sel: '#d5d5d6', border: '#c7c7c8', fg: '#24262b', muted: '#55595f', ph: '#64686e', accent: '#2f63d8' },
  { id: 'github', name: 'GitHub Light', bg: '#ffffff', panel: '#f6f8fa', card: '#ffffff', head: '#f6f8fa', key: '#eef1f4', sel: '#e0e6ec', border: '#c6cdd5', fg: '#1f2328', muted: '#4e5760', ph: '#5d666f', accent: '#0550ae' },
  { id: 'solarized', name: 'Solarized', bg: '#fdf6e3', panel: '#eee8d5', card: '#fffbf0', head: '#f5efdc', key: '#ece5d1', sel: '#ddd5c0', border: '#cbc2ac', fg: '#44575e', muted: '#5d7078', ph: '#6c7f86', accent: '#1c6ea4' },
  { id: 'paper', name: 'Paper', bg: '#f5f3ee', panel: '#e9e6df', card: '#ffffff', head: '#efece6', key: '#e4e0d8', sel: '#d6d0c6', border: '#c7c1b6', fg: '#2f2e2a', muted: '#544f46', ph: '#625d53', accent: '#266b5d' },
];

interface TermStatus { app?: string; state?: string; }
interface TermLabels { where?: string; }
interface TermFg { name?: string; cwd?: string; }
interface TermItem {
  address?: string; state?: string; cwd?: string; title?: string; turn?: number;
  cols?: number; rows?: number; status?: TermStatus; labels?: TermLabels; foreground?: TermFg;
  spaceId?: string; tabId?: string; spaceName?: string; tabName?: string; where?: string; spaceColor?: string;
  status_ms?: number; created_ms?: number; owned?: boolean; model?: string;
}
interface MachineItem { name?: string; target?: string; state?: string; }
// 每台电脑各自的 machines（只能从连上的那台 core 拿到，按地址缓存下来）
interface HostMach { url: string; items: string[]; }
interface CtrlMsg {
  t: string; terminal?: string; channel?: number; version?: string;
  reason?: string; msg?: string; terminals?: TermItem[]; machines?: MachineItem[];
  spaces?: string[]; target?: string; rows?: ScreenItem[]; full?: boolean; text?: string;
}
interface ScreenItem { i?: number; runs: string[][]; }
interface Cmd { t: string; terminal?: string; cols?: number; rows?: number; em?: number; view_em?: number; observe?: boolean; history?: number; argv?: string[]; name?: string; cwd?: string; machine?: string; labels?: Record<string, string>; target?: string; where?: string; }
interface Row { runs: Run[]; k: string; }
interface HostItem { name: string; url: string; token: string; }
interface Seg { runs: Run[]; cells: number; k: string; }
interface TabItem { tabId?: string; title?: string; address?: string; app?: string; }


// List + LazyForEach 用的数据源：只组合可视区域的行，长文档（上千行）也滑得动
class RowSource implements IDataSource {
  private data: Row[] = [];
  private listeners: DataChangeListener[] = [];
  totalCount(): number { return this.data.length; }
  getData(index: number): Row { return this.data[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i = this.listeners.indexOf(listener);
    if (i >= 0) this.listeners.splice(i, 1);
  }
  setAll(rows: Row[]): void {
    this.data = rows;
    for (const l of this.listeners) l.onDataReloaded();
  }
  update(index: number, row: Row): void {
    if (index < 0 || index >= this.data.length) return;
    this.data[index] = row;
    for (const l of this.listeners) l.onDataChange(index);
  }
}

@Entry
@Component
struct Index {
  term: TerminalScreen = new TerminalScreen(COLS, ROWS);
  @State status: string = '未连接';
  @State connected: boolean = false;
  @State attached: string = '';
  @State attachedAgent: string = '';
  @State attachedTitle: string = '';
  @State attachedCwd: string = '';
  @State cols: number = 140; // 终端列数（用于按格子排版）
  private rowsWanted: number = 40;
  @State fitWidth: boolean = true; // true = 整屏塞下终端所有列（不用左右拖）
  @State input: string = '';
  @State sideOpen: boolean = false;   // 默认窄边（主人 2026-12-05 定）
  @State settingsOpen: boolean = false;
  @State selectedSpace: string = ''; // '' = 全部空间
  @State fontSize: number = 12;
  @State soundsOn: boolean = true;
  @State modelInfo: string = ''; // 从终端底部状态行解析出的 模型+思考强度
  @State blinkOn: boolean = false; // 工作状态指示灯的闪烁
  @State spinAngle: number = 0;    // 刷新按钮转圈的角度
  @State quickDlgOpen: boolean = false; // 快捷输入面板
  private spinTimer: number = 0;
  private dispW: number = 0;       // 缓存的屏幕宽度（vp）
  private spinStartAt: number = 0;
  private wsSeq: number = 0;      // 连接尝试序号（日志里分清是哪一次）
  private retryN: number = 0;     // 连续重连次数（第一次快，之后退避）
  private listAt: number = 0;     // 最近一次 list 请求发出的时刻（算网络往返）
  private rttN: number = 0; private rttSum: number = 0; private rttMax: number = 0; private rttT0: number = Date.now();
  private wsOpenAt: number = 0;   // 本次连接建立的时刻（量连接活了多久）
  private lastMsgAt: number = 0;  // 最后一次收到桥消息的时刻（判断假死）
  @State newMachine: string = '';
  @State validSpaces: string[] = []; // 桌面版 view.json 里登记过的工作区 id
  @State autoMode: string = ''; // 从聊天区挪下来的 "Auto mode on" 提示
  // 底部工作状态行（✻ Marinating… (3m · ↓ 7.9k tokens)）：从网格里抽出来，钉在聊天区底部固定位置渲染
  @State workStar: string = '';
  @State modeInfo: string = '';
  @State workStarColor: string = '#7f8891'; // 初始化时还不能读主题（构造顺序），先给默认值
  @State workBody: Run[] = [];
  private workEmptyAt: number = 0; // 工作行暂时消失的时间点，用来做 1.2s 容忍
  @State atBottom: boolean = true; // 用户是否停在底部（手动上翻后不要强行拉回）
  private blinkTimer: number = 0;
  private liveTimer: number = 0;
  @State hosts: HostItem[] = [];
  @State activeIdx: number = 0;
  @State hostPanel: boolean = false;
  @State newName: string = '';
  @State newUrl: string = '';
  @State newToken: string = '';
  @State editHost: string = '';
  @State editToken: string = '';
  // 设置页：编辑模式 + 弹框（新增/编辑电脑、新增机器）
  @State hostsEdit: boolean = false;
  @State hostDlgOpen: boolean = false;
  @State hostDlgIdx: number = -1;
  @State machEdit: boolean = false;
  @State machDlgOpen: boolean = false;
  @State machDlgOld: string = ''; // 非空 = 编辑这台机器（旧名字）
  @State machCache: HostMach[] = [];
  // 工作区弹框：新增 / 重命名（spaces 跟着电脑走，machine 记的是哪台机器）
  @State newDlgOpen: boolean = false;
  @State spaceDlgOpen: boolean = false;
  @State spaceDlgMode: string = 'new'; // 'new' | 'rename'
  @State spaceDlgName: string = '';
  @State spaceDlgFolder: string = '';
  @State spaceDlgMachine: string = '这台电脑';
  @State spaceDlgSpace: string = '';
  pendingSpaceDlg: boolean = false;
  @State agents: TermItem[] = [];
  @State machines: MachineItem[] = [];
  private rows: Row[] = []; // 内容镜像，不参与观察（否则每帧赋值都会触发整页重建）
  @State cwState: number = 0; // 表格内容宽度（只在表格变宽/变窄时更新）
  @StorageProp('cfgHost') host: string = DEF_HOST;
  @StorageProp('cfgToken') token: string = '';
  @StorageProp('cfgTerm') wantTerm: string = '';
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;

  private ws: webSocket.WebSocket | null = null;
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true, fatal: false });
  private encoder: util.TextEncoder = new util.TextEncoder();
  private timer: number = 0;
  private pollTimer: number = 0;
  private histRuns: Row[] = []; // 回滚行（由桥里的 xterm 提供，滚出屏幕后不再变）
  private viewRows: Run[][] = []; // 当前屏幕的每一行（同样是桥里的 xterm 渲染结果）
  private histSeq: number = 0;
  private scrN: number = 0;
  private resumeAddr: string = ''; // 断线前连着的终端，重连后要重挂
  private progUntil: number = 0; // 自己触发的滚动到这一刻为止，onScroll 不算用户上翻
  private touchUntil: number = 0; // 手指在屏幕上/刚离开：这段时间绝不自动滚到底，避免把用户拽回去
  private lastSig: string = ''; // 上次滚动时的内容指纹：内容没变就不滚
  private endKeep: number = 0; // 稳定后的"内容末尾行号"：防止 TUI 重绘造成的底部高度抖动
  private lastY: number = 1; // 最近一次滚动比例（1=底部），跟随判断用它，比布尔值更抗干扰
  private endAt: number = 0;
  private vScroller: Scroller = new Scroller();
  private settingsScroller: Scroller = new Scroller();
  private hScroller: Scroller = new Scroller();
  private lastCW: number = 0;
  private histReqAt: number = 0;
  private rowSource: RowSource = new RowSource();
  private bgRunning: boolean = false;
  private viewDirty: boolean = true; // 终端内容有没有变
  private lastBlinkState: boolean = false; // 上次重建时的闪烁相位
  // 电脑版同款：seen = 这次跑完我看见了没；lastWord = 上一轮状态，用来识别 working→非working 的跳变
  private seenOf: Record<string, boolean> = {};
  private lastWord: Record<string, string> = {};
  @State openedTick: number = 0; // 点开过谁，侧栏要立刻重排（openedMs 不是状态变量）
  private pendingNew: string = '';
  private wantDone: boolean = false;
  // 主题：themeId 一变，所有用到 c() 的组件都会重建
  @StorageProp('themeId') themeId: string = 'atom';
  c(k: string): string {
    let t: ThemeDef | undefined = undefined;
    for (const it of THEMES) { if (it.id === this.themeId) { t = it; break; } }
    const d: ThemeDef = t ?? THEMES[0];
    if (k === 'bg') return d.bg;
    if (k === 'panel') return d.panel;
    if (k === 'card') return d.card;
    if (k === 'head') return d.head;
    if (k === 'key') return d.key;
    if (k === 'sel') return d.sel;
    if (k === 'border') return d.border;
    if (k === 'fg') return d.fg;
    if (k === 'muted') return d.muted;
    if (k === 'ph') return d.ph;
    return d.accent;
  }
  themeName(): string {
    for (const it of THEMES) { if (it.id === this.themeId) return it.name; }
    return THEMES[0].name;
  }
  private closedByUser: boolean = false;
  private prefsLoaded: boolean = false;   // 配置读完之前不自动连，避免启动参数的竞态
  @State connecting: boolean = false;

  aboutToAppear(): void {
    // 用电脑版 Herdr 自带的字体：终端 JetBrains Mono，符号 Symbols Nerd Font
    try {
      font.registerFont({ familyName: 'JBMono', familySrc: $rawfile('fonts/JetBrainsMono-Variable.ttf') });
      font.registerFont({ familyName: 'NerdSymbols', familySrc: $rawfile('fonts/SymbolsNerdFont-Regular.ttf') });
      font.registerFont({ familyName: 'Geist', familySrc: $rawfile('fonts/Geist.ttf') });
    } catch (e) {
      console.error('FONT_REG_ERR ' + JSON.stringify(e));
    }
    this.loadPrefs();
  }
  // 每次回到前台都展开侧栏，避免系统恢复成收起态
  onPageShow(): void {
    if (this.prefsLoaded && !this.connected && !this.connecting && this.ws === null && this.token.length > 0) this.connect();
  }
  // 启动参数没带 host/token 时，用上次保存的（真机重启后也能自动连）
  async loadPrefs(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await dataPreferences.getPreferences(ctx, 'herdr_cfg');
      const hs = p.getSync('hosts', '') as string;
      if (hs.length > 0) { try { this.hosts = JSON.parse(hs) as HostItem[]; } catch (e) {} }
      const th = p.getSync('themeId', '') as string;
      if (th.length > 0) AppStorage.setOrCreate('themeId', th);
      const mc = p.getSync('machCache', '') as string;
      if (mc.length > 0) { try { this.machCache = JSON.parse(mc) as HostMach[]; } catch (e) {} }
      const ai = p.getSync('activeIdx', 0) as number;
      this.activeIdx = (ai >= 0 && ai < this.hosts.length) ? ai : 0;
      const h = p.getSync('host', '') as string;
      const t = p.getSync('token', '') as string;
      // 第一次用：把当前地址存成第一台电脑
      if (this.hosts.length === 0 && h.length > 0) {
        this.hosts = [{ name: 'My Mac', url: h, token: t }];
      }
      // 老版本默认叫「这台 Mac」，统一改成 My Mac
      for (const hh of this.hosts) { if (hh.name === '这台 Mac') hh.name = 'My Mac'; }
      const savedOk = h.length > 0 && t.length > 0;
      if (savedOk) {
        // 已配置过：以本机保存的配置为准，忽略 --ps 启动参数。
        // EntryAbility 是对外导出的，别的 App 也能用 --ps host/token 拉起它；
        // 之前启动参数优先、还会被 savePrefs 写回，等于能把连接劫持走。
        AppStorage.setOrCreate('cfgHost', h);
        AppStorage.setOrCreate('cfgToken', t);
        if (this.wantTerm.length > 0) AppStorage.setOrCreate('cfgTerm', '');
      } else {
        // 首次使用（还没保存过配置）：才采用启动参数（deploy.sh 的 --ps host/token/term）
        if (h && h.length > 0 && (this.host.length === 0 || this.host === DEF_HOST)) AppStorage.setOrCreate('cfgHost', h);
        if (t && t.length > 0 && this.token.length === 0) AppStorage.setOrCreate('cfgToken', t);
      }
      // 上次保存的地址若命中某台电脑，activeIdx 跟它对上（避免「名字显示主机 B、实际连着主机 A」）
      if (this.host.length > 0) {
        const hi = this.hosts.findIndex((x: HostItem) => x.url === this.host);
        if (hi >= 0) this.activeIdx = hi;
      }
    } catch (e) {}
    this.prefsLoaded = true;
    if (this.token.length > 0) setTimeout(() => this.connect(), 300);
  }
  async savePrefs(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await dataPreferences.getPreferences(ctx, 'herdr_cfg');
      p.putSync('host', this.host);
      p.putSync('token', this.token);
      p.putSync('hosts', JSON.stringify(this.hosts));
      p.putSync('activeIdx', this.activeIdx);
      p.putSync('themeId', this.themeId);
      p.putSync('machCache', JSON.stringify(this.machCache));
      await p.flush();
    } catch (e) {}
  }
  // 返回键：先关弹框，再关设置面板（标题在列表顶部，滚下去看不到 Done 时用它）
  onBackPress(): boolean {
    if (this.quickDlgOpen) { this.quickDlgOpen = false; return true; }
    if (this.newDlgOpen) { this.newDlgOpen = false; return true; }
    if (this.spaceDlgOpen) { this.spaceDlgOpen = false; return true; }
    if (this.hostDlgOpen) { this.hostDlgOpen = false; return true; }
    if (this.machDlgOpen) { this.machDlgOpen = false; return true; }
    if (this.hostPanel) { this.hostPanel = false; return true; }
    if (this.settingsOpen) { this.settingsOpen = false; return true; }
    return false;
  }
  aboutToDisappear(): void { this.disconnect('page-gone'); }

  connect(): void {
    if (this.connected || this.connecting) return;
    // token 为空时不能先把 connecting 置 true，否则提前 return 会把状态永久卡在"连接中"
    if (this.token.length === 0) { promptAction.showToast({ message: '请填写 token' }); return; }
    this.closedByUser = false;
    this.connecting = true;
    this.savePrefs(); // 先把地址/token 落盘，连不上也不丢配置
    this.status = '连接中…';
    const seq = ++this.wsSeq;
    console.info('WS_CONNECT #' + seq + ' ' + this.host);
    const ws = webSocket.createWebSocket();
    this.ws = ws;
    // 旧 socket 的 close/error 可能在新建连接之后才到，不能让它把新连接的状态冲掉
    ws.on('open', () => {
      if (this.ws !== ws) return;
      this.connected = true; this.connecting = false; this.status = '已连接'; this.stopSpin();
      this.wsOpenAt = Date.now(); this.lastMsgAt = Date.now(); this.retryN = 0;
      this.keepAlive(true);
      this.savePrefs(); // 连上了就把当前地址/token 存下来，下次启动直接用
      // 每 4s 拉一次列表，跟上桌面端的 working/idle 变化。
      // 顺带做假死检测：连着但 30s 收不到任何消息（桥每 4s 一定有回应），说明这条路已经断了，
      // 主动断开重连，否则画面会一直停在旧内容上
      if (this.pollTimer === 0) this.pollTimer = setInterval(() => {
        if (this.connected && this.lastMsgAt > 0 && Date.now() - this.lastMsgAt > 30000) {
          console.info('WS_DEAD silence=' + (Date.now() - this.lastMsgAt) + 'ms alive=' + (Date.now() - this.wsOpenAt) + 'ms → reconnect');
          this.connected = false; this.connecting = false; this.status = '重连中…';
          this.resumeAddr = this.attached;
          try { if (this.ws) this.ws.close(); } catch (e) {}
          this.ws = null;
          this.scheduleReconnect();
          return;
        }
        this.askList();
      }, 4000) as number;
    });
    ws.on('message', (err: Error, v: string | ArrayBuffer) => {
      if (err || this.ws !== ws) return;
      this.lastMsgAt = Date.now();
      if (typeof v === 'string') this.onControl(v); else this.onBytes(v as ArrayBuffer);
    });
    // 断线时保留当前画面（attached 不清空），否则会闪回"选择左侧会话"；
    // 重连成功后 hello 会重新 attach，画面再刷新
    ws.on('close', (e: Error, v: WsCloseInfo) => {
      try { console.info('WS_CLOSE code=' + (v?.code ?? -1) + ' reason=' + (v?.reason ?? '') + ' alive=' + (Date.now() - this.wsOpenAt) + 'ms'); } catch (er) {}
      if (this.ws !== ws) return;
      this.resumeAddr = this.attached; this.connected = false; this.connecting = false; this.ws = null;
      this.stopSpin(); this.stopBlink(); this.status = '重连中…'; this.scheduleReconnect();
    });
    ws.on('error', (e: Error) => {
      try { console.info('WS_ERROR #' + seq + ' ' + (e ? e.message : '')); } catch (er) {}
      if (this.ws !== ws) return;
      try { ws.close(); } catch (er) {}   // 把这个死掉的 socket 关干净，别留着继续重试
      this.resumeAddr = this.attached; this.connected = false; this.connecting = false; this.ws = null;
      this.stopSpin(); this.stopBlink(); this.status = '重连中…'; this.scheduleReconnect();
    });
    ws.connect(`${this.host}?token=${encodeURIComponent(this.token)}`, (e: Error, ok: boolean) => {
      try { console.info('WS_CONNECT_DONE #' + seq + ' ok=' + ok + ' err=' + (e ? e.message : '')); } catch (er) {}
      if (this.ws !== ws) return;
      if (e || !ok) { this.connected = false; this.connecting = false; try { ws.close(); } catch (er) {} this.ws = null; this.stopSpin(); this.status = '连不上桥'; this.scheduleReconnect(); }
    });
    // 看门狗：WS 可能既不 open 也不报错，卡住 6 秒就强制重来，否则 connecting 会永远卡住
    setTimeout(() => {
      if (this.ws !== ws) return;
      if (!this.connected && this.connecting) {
        this.connecting = false;
        this.stopSpin();
        try { ws.close(); } catch (err) {}
        this.ws = null;
        this.scheduleReconnect();
      }
    }, 6000);
  }
  disconnect(why: string = ''): void {
    try { console.info('WS_DISCONNECT why=' + why + ' alive=' + (Date.now() - this.wsOpenAt) + 'ms'); } catch (e) {}
    this.closedByUser = true;
    this.keepAlive(false);
    this.stopBlink();
    this.stopSpin();
    if (this.pollTimer !== 0) { clearInterval(this.pollTimer); this.pollTimer = 0; }
    if (this.ws) { try { this.ws.close(); } catch (err) {} this.ws = null; }
    // 断开要把"正在连接"也清掉：否则 saveSettings 里 250ms 后的 connect() 会被直接 return
    this.connected = false; this.connecting = false; this.retryN = 0;
    this.attached = ''; this.agents = [];
  }
  // 桥或网络抖动后自动重连，不用手动点
  scheduleReconnect(): void {
    if (this.closedByUser) return;
    if (this.pollTimer !== 0) { clearInterval(this.pollTimer); this.pollTimer = 0; }
    // 第一次重连要快：系统把后台连接掐掉（"link is down"）后，用户切回来就能立刻看到画面。
    // 连续失败才退避，避免网络真断时每 0.4 秒敲一次
    const delay = this.retryN === 0 ? 400 : (this.retryN < 3 ? 1500 : 3000);
    this.retryN++;
    setTimeout(() => {
      if (!this.connected && !this.connecting && this.ws === null && this.token.length > 0) this.connect();
    }, delay);
  }
  startBlink(): void {
    if (this.blinkTimer !== 0) return;
    this.blinkTimer = setInterval(() => { this.blinkOn = !this.blinkOn; }, 600) as number;
  }
  // 刷新按钮转圈：点下去马上转，连上/失败就停——不转的话用户不知道点没点到。
  // 连接很快（本地 0.3s）时也要转够 700ms，否则看起来像没反应
  startSpin(): void {
    if (this.spinTimer !== 0) return;
    this.spinStartAt = Date.now();
    this.spinTimer = setInterval(() => {
      animateTo({ duration: 500, curve: Curve.Linear }, () => { this.spinAngle += 180; });
    }, 500) as number;
  }
  stopSpin(): void {
    if (this.spinTimer === 0) return;
    const wait = Math.max(0, 700 - (Date.now() - this.spinStartAt));
    setTimeout(() => {
      if (this.spinTimer === 0) return;
      clearInterval(this.spinTimer);
      this.spinTimer = 0;
      // 转回正位，别停在歪的角度上
      const next = Math.ceil(this.spinAngle / 360) * 360;
      animateTo({ duration: 200, curve: Curve.Linear }, () => { this.spinAngle = next; });
    }, wait);
  }
  // 点状态行 = 立刻重连
  retryNow(): void {
    if (this.connected) return;
    this.closedByUser = false;
    this.connecting = false;
    try { if (this.ws) this.ws.close(); } catch (e) {}
    this.ws = null;
    this.connect();
  }
  // 侧栏右上角 ↻：手动刷新。连着也断开重来一遍（重新拉列表/工作区/机器），断线时等于立刻重连
  refreshNow(): void {
    promptAction.showToast({ message: this.connecting ? '正在连接…' : '刷新中…' });
    this.startSpin();               // 图标转起来，直到连上或失败
    const last = this.attached;
    this.closedByUser = false;
    this.connecting = false;
    try { if (this.ws) this.ws.close(); } catch (e) {}
    this.ws = null;                 // 旧 socket 的 close 回调被身份检查挡掉，不会冲掉新状态
    this.connected = false;
    this.status = '刷新中…';
    this.resumeAddr = last;         // 重连后自动挂回原来那个终端
    this.attached = last;
    this.connect();
  }
  stopBlink(): void { if (this.blinkTimer !== 0) { clearInterval(this.blinkTimer); this.blinkTimer = 0; } if (this.liveTimer !== 0) { clearInterval(this.liveTimer); this.liveTimer = 0; } }
  send(cmd: Cmd): void { if (this.ws && this.connected) this.ws.send(JSON.stringify(cmd)); }
  // 斜杠命令逐字发：TUI 的补全菜单是按字符输入触发的，整段 paste 进去它不弹。
  // thenEnter=false 时停在最后（比如只发了 "/"，让菜单留在屏幕上，再用 ↑↓ + ⏎ 选）
  typeOut(s: string, thenEnter: boolean): void {
    const target = this.attached;   // 绑定发起时的终端：中途切换就停，别把剩下的字打进新终端
    const step = (i: number): void => {
      if (this.attached !== target) return;
      if (i >= s.length) { if (thenEnter) setTimeout(() => { if (this.attached === target) this.keys('\r'); }, 150); return; }
      this.keys(s.charAt(i));
      setTimeout(() => step(i + 1), 18);
    };
    step(0);
  }
  // 拉一次列表；记下发出时间，收到回复时算"手机 ↔ 桥"的往返
  askList(): void { this.listAt = Date.now(); this.send({ t: 'list' }); }

  onControl(text: string): void {
    try { this.handleControl(text); } catch (e) {
      try { console.error('CTRL_ERR ' + (e as Error).message + ' | ' + (e as Error).stack); } catch {}
    }
  }
  handleControl(text: string): void {
    let m: CtrlMsg; try { m = JSON.parse(text) as CtrlMsg; } catch { return; }
    if (m.t === 'hello') {
      this.status = `core ${m.version ?? ''}`;
      setTimeout(() => {
        this.askList();
        // 重连后必须重新 attach：桥那边的挂载是跟着连接走的，不重新挂就是"看着像连着、其实没画面、输入也没人收"
        const again = this.resumeAddr.length > 0 ? this.resumeAddr : this.attached;
        if (again.length > 0) {
          this.resumeAddr = '';
          this.attach(again);
        }
      }, 150);
    }
    else if (m.t === 'list') {
      // 网络往返打点：每 10 秒报一次平均值/最大值，用来区分"慢在网络"还是"慢在渲染"
      if (this.listAt > 0) {
        const d = Date.now() - this.listAt;
        this.listAt = 0;
        this.rttN++; this.rttSum += d; if (d > this.rttMax) this.rttMax = d;
        if (Date.now() - this.rttT0 >= 10000) {
          try { console.info('RTT n=' + this.rttN + ' avg=' + Math.round(this.rttSum / Math.max(1, this.rttN)) + 'ms max=' + this.rttMax + 'ms'); } catch (er) {}
          this.rttN = 0; this.rttSum = 0; this.rttMax = 0; this.rttT0 = Date.now();
        }
      }
      this.agents = m.terminals ?? [];
      this.reconcileSeen(this.agents);
      this.machines = m.machines ?? [];
      this.setMachCache(this.host, this.machines.map((x: MachineItem) => x.name ?? x.target ?? ''));
      this.validSpaces = m.spaces ?? [];
      if (this.pendingMachDlg && this.connected) { this.pendingMachDlg = false; this.openMachDlg(''); }
      if (this.pendingSpaceDlg && this.connected) { this.pendingSpaceDlg = false; this.openSpaceDlg('new', '这台电脑', ''); }
      if (this.pendingNew.length > 0) {
        const addr = this.pendingNew; this.pendingNew = '';
        if (this.agents.some((a: TermItem) => a.address === addr)) this.attach(addr);
      }
      // 启动参数指定的终端：一旦出现就跳过去，只跳一次，之后不再抢用户的选择
      if (!this.wantDone && this.wantTerm.length > 0 && this.agents.some((a: TermItem) => a.address === this.wantTerm)) {
        this.wantDone = true;
        this.attach(this.wantTerm);
        return;
      }
      if (this.attached === '') {
        const live = this.agents.filter((a: TermItem) => (a.state ?? 'live') === 'live' && this.matches(a));
        const want = this.wantTerm ? live.find((a: TermItem) => a.address === this.wantTerm || this.displayName(a) === this.wantTerm) : undefined;
        // 没指定就优先打开正在干活的 Agent，跟桌面端主视线一致
        const busy = live.find((a: TermItem) => this.workState(a) === 'working');
        const pick = want ?? busy ?? live[0];
        if (pick && pick.address) this.attach(pick.address);
      }
    } else if (m.t === 'screen') {
      const rows = m.rows ?? [];
      this.scrN++;
      // full = 桥按新的折行宽度重算了整篇文档，之前的分屏行全部作废
      if (m.full === true) this.viewRows = new Array<Run[]>(rows.length);
      this.viewDirty = true;
      for (const it of rows) {
        if (it.i === undefined || !it.runs) continue;
        this.viewRows[it.i] = this.convRuns(it.runs);
      }
      if (this.pendingText.length > 0) {
        const probe = this.pendingText.slice(0, 12);
        for (const it of rows) {
          const t = (it.runs || []).map((r: string[]) => r[0]).join('');
          if (t.indexOf(probe) >= 0) { this.pendingText = ''; this.pendingSeq++; break; }
        }
      }
      if (this.submitAt > 0) {
        try { console.info('SUBMIT→SCREEN ' + (Date.now() - this.submitAt) + 'ms len=' + this.submitLen + ' rows=' + rows.length); } catch {}
        this.submitAt = 0;
      }
      if (this.timer === 0) this.timer = setTimeout(() => { this.timer = 0; this.rebuild(); }, 16) as number;
    } else if (m.t === 'mode') {
      this.modeInfo = m.text ?? '';
    } else if (m.t === 'model') {
      this.modelInfo = m.text ?? '';
    } else if (m.t === 'hist') {
      const rows = m.rows ?? [];
      this.viewDirty = true;
      console.info('PH_HIST rows=' + rows.length);
      for (const it of rows) {
        if (!it.runs) continue;
        const runs = this.convRuns(it.runs);
        const t = runs.map((x: Run) => x.text).join('').trim();
        const hidden = this.isChromeRow(t);
        this.histRuns.push({ runs: hidden ? [] : runs, k: 'h' + (this.histSeq++) + '_' + this.rowHash(hidden ? [] : runs) });
      }
      if (this.histRuns.length > 1500) this.histRuns = this.histRuns.slice(this.histRuns.length - 1500);
      if (this.timer === 0) this.timer = setTimeout(() => { this.timer = 0; this.rebuild(); }, 16) as number;
    } else if (m.t === 'attached') {
      this.attached = m.terminal ?? '';
      const it = this.agents.find((a: TermItem) => a.address === this.attached);
      this.attachedAgent = it ? (this.shortAgent(this.appOf(it)) || 'Term') : 'Term';
      this.attachedTitle = it ? this.displayName(it) : '';
      // 桌面版头部显示的是前台程序的工作目录（项目路径），不是 shell 的家目录
      const fg = it ? it.foreground : undefined;
      this.attachedCwd = fg && fg.cwd ? fg.cwd : (it && it.cwd ? it.cwd : '~');
      this.viewRows = []; this.histRuns = []; this.histSeq = 0; this.lastY = 1; this.viewDirty = true; this.endKeep = 0; this.endAt = 0; this.modelInfo = ''; this.autoMode = ''; this.rebuild();
      this.startBlink();
      // 兜底刷新：即使某些帧没触发重建，也保证画面跟随终端状态
      if (this.liveTimer === 0) {
        this.liveTimer = setInterval(() => { if (this.attached !== '') this.rebuild(); }, 400) as number;
      }
    } else if (m.t === 'ran') {
      // 新建后立刻接管，不再等 list 往返（之前这里有明显延迟）
      const addr = m.terminal ?? '';
      if (addr.length > 0) { this.pendingNew = ''; this.attach(addr); }
      this.send({ t: 'list' });
    } else if (m.t === 'killed') {
      this.send({ t: 'list' });
    } else if (m.t === 'machines') {
      this.machines = m.machines ?? [];
      this.setMachCache(this.host, this.machines.map((x: MachineItem) => x.name ?? x.target ?? ''));
    } else if (m.t === 'machineAdded') {
      promptAction.showToast({ message: '机器已添加' });
      this.send({ t: 'machineList' });
    } else if (m.t === 'detached') { this.attached = ''; this.stopBlink(); }
    else if (m.t === 'err') { this.status = `错误：${m.msg ?? ''}`; promptAction.showToast({ message: (m.msg ?? '出错') }); }
  }
  onBytes(ab: ArrayBuffer): void {
    // 桥现在在服务端用 xterm 解析，只发结构化的行；这里保留空实现以防旧桥还在发原始字节
  }
  // 行内容指纹：状态行里 "22s→23s"、"2.4k→2.5k" 这种等长变化也要能触发重绘
  // 鸿蒙的 emoji 字体抢字形：⏺ 会被画成蓝底白点 emoji，✳ 会变成绿底；这里统一换回文本字符
  mapGlyphs(t: string): string {
    let out = '';
    for (let i = 0; i < t.length; i++) {
      const ch = t.charAt(i);
      if (ch === '⏺') out += '●';
      else if ('✳✶✻✽✢✣✤✱✲❋✦✷✸✹✺❃'.indexOf(ch) >= 0) out += '✻';
      else out += ch;
    }
    return out;
  }
  convRuns(raw: string[][]): Run[] {
    const out: Run[] = [];
    // 桥发的 bold 是数字 1/0，以前拿它跟字符串 '1' 比 → 粗体从来没生效
    for (const r of raw) {
      if (!r || r.length < 3 || typeof r[0] !== 'string') continue;   // 畸形 run 跳过，别让整帧更新失败
      out.push({ text: this.mapGlyphs(r[0]), fg: r[1], bg: r[2], bold: String(r[3]) === '1' || String(r[3]) === 'true' });
    }
    return out;
  }
  // 终端按格子排版：每个 ASCII 一格、CJK 两格，表格就永远不会错位
  // 默认"适配宽度"：把所有列压进屏幕（不用左右拖），字号随之缩小
  // Canvas 的坐标单位是 vp，font 的单位是物理 px —— 两者不能混用
  cellPx(): number { return this.fontSize * 0.6; } // JetBrains Mono 字宽 = 0.6em
  fontPx(): number { return Math.round(vp2px(this.fontSize)); }
  // 一行有多少个显示格（CJK 2 格、ASCII 1 格）
  cellLen(t: string): number {
    let n = 0;
    for (const ch of t) n += /[\u1100-\u115f\u2e80-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe6f\uff00-\uff60\uffe0-\uffe6]/.test(ch) ? 2 : 1;
    return n;
  }
  // 表格行：按竖线切成固定宽度的段，段宽 = 格数 × 单元格宽。
  // 这样不管中文还是英文，竖线都落在整格边界上（中文字宽和等宽字不严格成 2:1，混排会漂）
  isTableRuns(runs: Run[]): boolean {
    if (runs.length === 0) return false;
    const t = runs.map((x: Run) => x.text).join('');
    return t.indexOf('│') >= 0 || t.indexOf('┃') >= 0 || t.indexOf('║') >= 0;
  }
  segments(runs: Run[]): Seg[] {
    const out: Seg[] = [];
    let cur: Run[] = [];
    let cells = 0;
    const flush = (): void => {
      if (cur.length > 0 || cells > 0) out.push({ runs: cur, cells, k: 's' + out.length });
      cur = []; cells = 0;
    };
    for (const run of runs) {
      let buf = '';
      for (const ch of run.text) {
        buf += ch;
        cells += this.cellLen(ch);
        if ('│┃║┬┼┴┤┐┘╗╣╝'.indexOf(ch) >= 0) {
          if (buf.length > 0) cur.push({ text: buf, fg: run.fg, bg: run.bg, bold: run.bold });
          buf = '';
          flush();
        }
      }
      if (buf.length > 0) cur.push({ text: buf, fg: run.fg, bg: run.bg, bold: run.bold });
    }
    if (cur.length > 0) flush();
    return out;
  }
  // 表格行不折行，需要按它自己的宽度显示（手机端横向拖）
  tableCells(): number {
    let m = 0;
    for (const row of this.rows) {
      const t = row.runs.map((x: Run) => x.text).join('');
      if (!/[│┃║┌┬┐├┼┤└┴┘╔╦╗╠╬╣╚╩╝]/.test(t)) continue;
      const n = this.cellLen(t);
      if (n > m) m = n;
    }
    return m;
  }
  contentW(): number {
    const w = this.cwState;
    return w > this.chatW() ? w : this.chatW();
  }
  // 聊天区真实宽度：窗口宽 - 侧栏（展开 150 / 收起 38）- 卡片留白
  chatW(): number {
    // 屏幕宽度缓存一次就够了：这个函数被每一行渲染调用，之前每次都做一次显示查询
    let w = this.dispW;
    if (w <= 0) {
      w = 380;
      try { const d = display.getDefaultDisplaySync(); w = px2vp(d.width); } catch (e) {}
      this.dispW = w;
    }
    return w - (this.sideOpen ? 150 : 32) - 12; // 卡片左右各留 6vp，其余全给正文
  }
  chatH(): number {
    let h = 760;
    try { const d = display.getDefaultDisplaySync(); h = px2vp(d.height); } catch (e) {}
    return h - this.safeTop - this.safeBottom - 300;
  }
  phoneCols(): number {
    return Math.max(30, Math.min(120, Math.floor(this.chatW() / (this.fontSize * 0.6))));
  }
  phoneRows(): number {
    return Math.max(16, Math.min(80, Math.floor(this.chatH() / (this.fontSize + 5))));
  }
  // 侧栏展开/收起、字号变化后：列数行数变了就重新 attach，让 TUI 按新宽度重排
  // 手机视图宽度（em）：桥按这个宽度把电脑端 159 列的行重新折行给手机
  viewEm(): number {
    return Math.max(8, Math.round((this.chatW() / this.fontSize - 0.15) * 10) / 10);
  }
  // 侧栏宽窄 / 字号变化：只通知桥换折行宽度，绝不重新 attach（attach 会改共享终端尺寸，电脑端会跳）
  syncDims(): void {
    if (this.attached === '') return;
    const em = this.viewEm();
    this.cols = Math.max(12, Math.floor(em / 0.6));
    this.send({ t: 'view', em: em });
    this.viewDirty = true;
    this.rebuild();
  }
  // 行指纹缓存：viewRows 里没变的行对象引用不变，直接复用之前算好的 key
  private hashCache: Map<Run[], string> = new Map();
  private submitAt: number = 0;
  private pendingText: string = ''; // 本地回显：点了发送先占一行，TUI 真回显后撤掉
  private pendingSeq: number = 0;
  private submitLen: number = 0;
  private rbN: number = 0;
  private rbMs: number = 0;
  private rbT0: number = Date.now();
  rowKey(runs: Run[]): string {
    const hit = this.hashCache.get(runs);
    if (hit !== undefined) return hit;
    const v = this.rowHash(runs);
    if (this.hashCache.size > 6000) this.hashCache.clear();
    this.hashCache.set(runs, v);
    return v;
  }
  rowHash(runs: Run[]): string {
    let h = 0x811c9dc5;
    for (const r of runs) {
      const s = r.text + '\u0001' + r.fg + '\u0001' + r.bg + (r.bold ? 'B' : '');
      for (let i = 0; i < s.length; i++) {
        h = ((h << 5) - h + s.charCodeAt(i)) | 0;
      }
    }
    return (h >>> 0).toString(36);
  }
  // 工作状态行：以旋转星号开头 + 带 tokens/- ↓（不能只认 tokens 字样，代码 diff 里也会有）
  // 侧栏展开/收起：加防抖（180ms 动画期间重复点会互相打断，看起来就是"有时成功有时失败"）
  private lastToggleAt: number = 0;
  toggleSide(): void {
    const now = Date.now();
    if (now - this.lastToggleAt < 280) return;
    this.lastToggleAt = now;
    this.sideOpen = !this.sideOpen;
    setTimeout(() => this.syncDims(), 260);
  }
  // 当前会话是不是 Codex（工作行常驻只对它开：CC 现在这样主人觉得没问题，别动）
  isCodexAgent(): boolean { return this.attachedAgent.toLowerCase().indexOf('codex') >= 0; }
  isWorkLine(t: string): boolean {
    if (t.length >= 220) return false;
    if (/[\u4e00-\u9fa5]/.test(t)) return false;   // 中文正文里的 "* 步骤…" 不是状态行
    // 旋转指示符：Claude 的 ✻/✳…
    const first = t.charAt(0);
    if ('✻✳✶✽✢✣✤✱✲❋✦✷✸✹✺❃*·•⋅'.indexOf(first) < 0) return false;
    if (t.indexOf('tokens') >= 0 || t.indexOf('· ↓') >= 0 || t.indexOf('· ↑') >= 0) return true;
    // 窄屏时 TUI 会省掉 token 计数，只剩「Ideating… (10m 17s)」这种，也要认出来
    return t.indexOf('…') >= 0 || /\(\d+[sm][^)]*\)/.test(t);
  }
  // 颜色朝背景压暗（不改变字宽，用来做"呼吸"）
  dimColor(c: string): string {
    if (c.length !== 7 || c.charAt(0) !== '#') return c;
    const r = parseInt(c.substring(1, 3), 16), g = parseInt(c.substring(3, 5), 16), b = parseInt(c.substring(5, 7), 16);
    const bl = (x: number, y: number): number => Math.round(y + (x - y) * 0.45);
    const h2 = (v: number): string => (v < 16 ? '0' : '') + v.toString(16);
    return '#' + h2(bl(r, 0x21)) + h2(bl(g, 0x25)) + h2(bl(b, 0x2b));
  }
  // 把状态行的第一个可见字符强制成固定星号 ✻：
  // TUI 轮换的几帧里有窄字符（·），字宽不同会把后面的文字带得左右跳。
  // 同时让星号做"呼吸"（只改颜色，不改字宽，绝不位移）
  forceStar(runs: Run[]): Run[] {
    for (let i = 0; i < runs.length; i++) {
      const t = runs[i].text;
      let idx = -1;
      for (let k = 0; k < t.length; k++) { if (t.charAt(k).trim().length > 0) { idx = k; break; } }
      if (idx < 0) continue;
      const nt = t.substring(0, idx) + '✻' + t.substring(idx + 1);
      const fg = this.blinkOn ? this.dimColor(runs[i].fg) : runs[i].fg;
      const out = runs.slice(0);
      out[i] = { text: nt, fg, bg: runs[i].bg, bold: runs[i].bold };
      return out;
    }
    return runs;
  }
  // 这些是 TUI 的"框架行"（状态行/分隔线/自动模式提示），聊天区不显示。
  // 回滚到历史里时也要同样过滤，否则滚出屏幕后会重新冒出来。
  isChromeRow(t: string): boolean {
    if (t.indexOf(' · ~') >= 0 || t.indexOf('· ~/') >= 0) return true;
    if (t.length < 220 && '✻✳✶✽✢✣✤✱✲❋✦✷✸✹✺❃*'.indexOf(t.charAt(0)) >= 0 &&
        (t.indexOf('tokens') >= 0 || t.indexOf('· ↓') >= 0 || t.indexOf('· ↑') >= 0)) return true;
    const boxy = /^[─━═╌╍┄┅\-_=\s]+$/.test(t) && t.length >= 3;
    const titledRule = /[─━═]{3,}/.test(t) && t.replace(/[─━═\s]/g, '').length <= 24;
    if (boxy || titledRule) return true;
    if (t.indexOf('Ask Claude to do anything') >= 0 || t.indexOf('Ask Codex to do anything') >= 0 ||
        t.indexOf('Ask Agent to do anything') >= 0) return true;
    // 输入框里的随机 Tip 行也是 TUI 自己的 chrome，不要出现在聊天区
    if (t.indexOf('Tip: Did you know') >= 0 || t.indexOf('Tip: Use /') >= 0) return true;
    // Codex 底部提示行：← for agents · ? for shortcuts …            ⚠ 3 warnings · f2 to view
    if (t.indexOf('for agents') >= 0 && t.indexOf('for shortcuts') >= 0) return true;
    const tl = t.toLowerCase();
    if ((tl.indexOf('auto mode') >= 0 || tl.indexOf('auto-accept') >= 0 || tl.indexOf('accept edits') >= 0 ||
         tl.indexOf('auto edits') >= 0) && t.length < 90) return true;
    return false;
  }
  // 把 "✻ Marinating… (3m · ↓ 7.9k tokens)" 拆成 「星号」+「其余文字」两部分：
  // 星号单独放进固定宽度的盒子里，后面文字的位置就永远不会被星号字宽变化带跑
  extractWork(runs: Run[]): boolean {
    const SPIN = '✢✳✶✻✽✱✷✸✹✺❃*·•⋅⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏';
    let star = '';
    let starColor = this.c('muted');
    const body: Run[] = [];
    let seen = false;
    for (const run of runs) {
      if (!seen) {
        let idx = -1;
        for (let i = 0; i < run.text.length; i++) {
          if (SPIN.indexOf(run.text.charAt(i)) >= 0) { idx = i; break; }
        }
        if (idx < 0) continue;
        star = run.text.charAt(idx);
        starColor = run.fg;
        seen = true;
        const rest = run.text.substring(idx + 1).replace('︎', ''); // 顺手去掉强制的文本变体选择符
        if (rest.length > 0) body.push({ text: rest, fg: run.fg, bg: run.bg, bold: run.bold });
        continue;
      }
      body.push(run);
    }
    // 去掉正文开头的空白
    while (body.length > 0) {
      const t = body[0].text.replace(/^\s+/, '');
      if (t.length === 0) { body.shift(); continue; }
      body[0] = { text: t, fg: body[0].fg, bg: body[0].bg, bold: body[0].bold };
      break;
    }
    // 旧词残留：TUI 重绘时新词从行首覆盖，旧词尾巴会留在后面；在 tokens) 处直接截断
    const joined = body.map((x: Run) => x.text).join('');
    const cut = joined.indexOf('tokens)');
    if (cut >= 0 && cut + 7 < joined.length) {
      let acc = 0;
      const trimmed: Run[] = [];
      for (const run of body) {
        if (acc >= cut + 7) break;
        const room = cut + 7 - acc;
        const take = run.text.length <= room ? run.text : run.text.substring(0, room);
        if (take.length > 0) trimmed.push({ text: take, fg: run.fg, bg: run.bg, bold: run.bold });
        acc += take.length;
      }
      body.length = 0;
      for (const r of trimmed) body.push(r);
    }
    // 去掉尾部空白（终端整行会补空格到 125 列，留着会把 "tokens)" 挤出可视区）
    while (body.length > 0) {
      const last = body[body.length - 1];
      const t = last.text.replace(/\s+$/, '');
      if (t.length === 0) { body.pop(); continue; }
      if (t.length !== last.text.length) body[body.length - 1] = { text: t, fg: last.fg, bg: last.bg, bold: last.bold };
      break;
    }
    // 正文太短说明认到了半截/误判，保留上一帧，别让文字消失
    const bodyLen = body.map((x: Run) => x.text).join('').trim().length;
    if (bodyLen < 3) return false;
    if (star.length > 0) { this.workStar = star; this.workStarColor = starColor; }
    else if (this.workStar.length === 0) { this.workStar = '✻'; this.workStarColor = this.c('muted'); }
    this.workBody = body;
    return true;
  }
  rebuild(): void {
    // 内容没变、闪烁相位也没变：不用重建整篇（1200 行的 ForEach 很贵，翻页卡就是它）
    // 只按内容变化重建：之前闪烁相位也触发，等于每 600ms 把整篇（上千行）重排一遍
    if (!this.viewDirty) return;
    this.viewDirty = false;
    const t0 = Date.now();
    try { this.rebuildInner(); } catch (e) {
      try { console.error('REBUILD_ERR ' + (e as Error).message + ' | ' + (e as Error).stack); } catch {}
    }
    // 慢重建打点：定位"响应慢"是渲染还是网络
    const ms = Date.now() - t0;
    this.rbN++; this.rbMs += ms;
    if (Date.now() - this.rbT0 >= 10000) {
      try { console.info('REBUILD_STATS n=' + this.rbN + ' avg=' + (this.rbMs / Math.max(1, this.rbN)).toFixed(1) + 'ms max=' + ms + ' rows=' + this.viewRows.length); } catch {}
      this.rbN = 0; this.rbMs = 0; this.rbT0 = Date.now();
    }
    if (ms >= 25) { try { console.info('REBUILD_SLOW ' + ms + 'ms rows=' + this.viewRows.length + ' hist=' + this.histRuns.length); } catch {} }
  }
  rebuildInner(): void {
    // 屏幕行直接用桥里 xterm 渲染好的"行 + 颜色"
    const hl = this.histRuns.length;
    const out: Row[] = [];
    for (let r = 0; r < this.viewRows.length; r++) {
      const runs = this.viewRows[r] ? this.viewRows[r] : [];
      out.push({ runs, k: 'r' + (hl + r) + '_' + this.rowKey(runs) });
    }
    // PC 端输入框（还没发出去的字）和底部快捷键提示**完全不同步**：
    // 找到最后两条整行分割线，从第一条开始整段砍掉——手机端内容就到状态栏为止
    // Codex/Claude 的 TUI 会在底部画一行 "模型 强度 · 路径 · 标题"；把它解析出来搬到输入框下方，画面上隐藏
    let model = '';
    let autoText = '';
    const floor = Math.max(0, out.length - 40);
    for (let r = out.length - 1; r >= floor; r--) {
      const t = out[r].runs.map((x: Run) => x.text).join('').trim();
      const hide = (): void => { out[r] = { runs: [], k: 'z' + (hl + r) }; };
      if (t.indexOf(' · ~') >= 0 || t.indexOf('· ~/') >= 0) {
        const head = t.split(' · ')[0];
        if (head.length > 0 && head.length < 90) model = head;
        hide(); // Codex 的 "模型 · 路径 · 标题" 状态行：挪到输入框下方，聊天区不显示
        continue;
      }
      // 自动模式/自动接受类提示：不属于聊天内容，挪到输入框下面
      // Claude 的输入框是「❯ 内容」+ 上下分隔线 + 中间居中会话名；手机端有独立输入框，整块隐藏
      // ❯ 开头的行现在是"用户消息"（TUI 输入框整块已按分割线隐藏），不能误删
      const boxy = /^[─━═╌╍┄┅\-_=\s]+$/.test(t) && t.length >= 3;
      const titledRule = /[─━═]{3,}/.test(t) && t.replace(/[─━═\s]/g, '').length <= 24;
      if (boxy || titledRule) { hide(); continue; }
      // 输入框里的随机 Tip 行
      // Tip 行交给下面的"整段隐藏"处理（要先看到原文才能找到折行残段）
      // TUI 底部快捷键提示（含折行后的残段：upt · ← 2 agents）
      // 注意：以 • / ✻ 开头的是「工作状态行」（"• Working (3m 25s • esc to interrupt)"），
      // 它也含 "esc to"、"to interrupt"，但那是正文/状态，不能当提示行隐藏
      const spinnerLine = '•·*✻✳✶✽✢✱✲⏺●'.indexOf(t.charAt(0)) >= 0;
      if (!spinnerLine && (t.indexOf('shift+tab') >= 0 || t.indexOf('to interrupt') >= 0 || t.indexOf('esc to') >= 0 ||
          /←\s*\d+\s*agent/.test(t) || /^upt\b/.test(t) || t.indexOf('· ←') >= 0 ||
          /^[\s·\-←→|0-9]*agents?$/.test(t))) { // 折行后只剩 "agents" 的残段
        // 这一行就是模式提示（auto mode on / accept edits on …）：解析出来显示在右下角。
        // 只认 "(shift+tab to" 前面那段短模式名，避免把正文里提到 shift+tab 的代码也当成模式
        const hi = t.indexOf('(shift+tab');
        // TUI 的这行以框线或 ⏵⏵ 开头；正文里提到 shift+tab 的代码行不会这样开头
        const looksLikeHint = '─━⏵▶►'.indexOf(t.charAt(0)) >= 0;
        if (looksLikeHint && hi > 0 && hi < 40) {
          const head = t.slice(0, hi).replace(/^[^A-Za-z0-9\u4e00-\u9fa5]+/, '').trim();
          if (head.length > 0 && head.length < 30 && !/[=<>()\"'`]/.test(head)) autoText = head;
        }
        hide();
        continue;
      }
      // Codex 底部提示行（for agents / for shortcuts / warnings）
      if (t.indexOf('for agents') >= 0 && t.indexOf('for shortcuts') >= 0) { hide(); continue; }
      // TUI 自己的输入框（Ask Claude/Codex to do anything）不要出现在聊天区——手机端已有独立输入框
      if (t.indexOf('Ask Claude to do anything') >= 0 || t.indexOf('Ask Codex to do anything') >= 0 ||
          t.indexOf('Ask Agent to do anything') >= 0) {
        hide();
        continue;
      }
      // TUI 底部的模式提示行（… auto mode on (shift+tab to cycle) · esc to interrupt）
      if (t.indexOf('shift+tab') >= 0 && t.length < 90) {
        autoText = t.replace(/^[^A-Za-z0-9\u4e00-\u9fa5]+/, '');
        hide();
        continue;
      }
      const tl = t.toLowerCase();
      const autoHit = (tl.indexOf('auto mode') >= 0 || tl.indexOf('auto-accept') >= 0 || tl.indexOf('accept edits') >= 0 || tl.indexOf('auto edits') >= 0);
      if (autoHit && t.length < 90) {
        autoText = t.replace(/^[^A-Za-z0-9]+/, '');
        hide();
        continue;
      }
    }
    // Tip/推广行：只隐藏它自己 + 紧跟的折行续行。
    // 旧逻辑是「从 Tip 行往下砍到遇到分隔线」——Codex 没有分隔线，等于把 Tip 下面
    // 所有内容（包括最后那条 • 状态行）全清掉，表现就是状态行时有时没有
    for (let r = floor; r < out.length; r++) {
      const t = out[r].runs.map((x: Run) => x.text).join('').trim();
      if (t.indexOf('Tip:') < 0 && t.indexOf('clau.de/desktop') < 0) continue;
      out[r] = { runs: [], k: 'z' + (hl + r) };
      for (let k = r + 1; k < out.length && k <= r + 2; k++) {
        const tk = out[k].runs.map((x: Run) => x.text).join('').trim();
        if (tk.length === 0) break;
        if ('•›❯✻✳✶✽✢✱*·'.indexOf(tk.charAt(0)) >= 0) break;
        out[k] = { runs: [], k: 'z' + (hl + k) };
      }
    }
    // TUI 的输入框整块（最后两条整行分割线之间）隐藏：手机端有自己的输入框。
    // 输入框在窄屏下会把用户消息折成好几行、还带大片底色空白，不隐藏就像正文错位
    const rules: number[] = [];
    for (let r = floor; r < out.length; r++) {
      const t = out[r].runs.map((x: Run) => x.text).join('').replace(/\s/g, '');
      if (t.length >= 6 && /^[─━═╌╍\-_]+$/.test(t)) rules.push(r);
    }
    if (rules.length >= 2) {
      const a = rules[rules.length - 2], b = rules[rules.length - 1];
      for (let r = a; r <= b; r++) out[r] = { runs: [], k: 'z' + (hl + r) };
    }
    if (model.length > 0) this.modelInfo = model;
    // 从底部往上找"输入框那一块"，整段砍掉。属于这一块的行：
    // 空行 / 纯装饰行（横线、边框、`─##` 这类残段）/ 带 ❯ 的输入框标题行 / 已知页脚提示行。
    // 工作状态行（✻ … tokens）算正文，遇到就停。
    // 旧规则只认"两条长横线"，认不出新版 CC 的「三条横线 + 标题行 + ─##」输入框，
    // 结果聊天区底部留一大块空白加一截 "─##"
    const isFooter = (t: string): boolean => {
      if (t.length === 0) return true;
      if (t.indexOf('⚠') >= 0 || /warnings?/i.test(t) || /f2 to view/i.test(t) || /for agents/i.test(t)) return true;
      if (/for shortcuts/i.test(t) || /shift\+tab/i.test(t)) return true;
      if (/Ask .{0,20}to do anything/i.test(t)) return true;
      if (/^[\s·\-←→|0-9]*agents?$/i.test(t)) return true;
      if (t.indexOf(' · ~') >= 0 || t.indexOf('· ~/') >= 0 || /^~\//.test(t)) return true;
      return false;
    };
    const boxChars = (t: string): number => t.replace(/[^─━═╌╍┄┈┅┉\-_=~⎯│┃║╭╮╰╯┌┐└┘├┤┬┴┼#]/g, '').length;
    const isBoxRow = (t: string): boolean => {
      if (t.length === 0) return true;
      if (this.isWorkLine(t)) return false;              // 工作状态行是内容，保留
      if (/^[\s─━═╌╍┄┈┅┉\-_=~⎯│┃║╭╮╰╯┌┐└┘├┤┬┴┼#*·…❯›]+$/.test(t)) return true;
      // 输入框标题行：一堆横线 + ❯（新版 CC 的标题里带中文，横线可能只剩一两个，
      // 但它一定以 ❯ 结尾或被桥和提示符拼成「… ─❯」）；用户消息的 ❯ 在行首，不会被误判
      if (t.indexOf('❯') >= 0 && (boxChars(t) >= 8 || t.endsWith('❯') || t.indexOf('─❯') >= 0)) return true;
      return isFooter(t);
    };
    let cut = out.length;
    for (let r = out.length - 1; r >= Math.max(0, out.length - 20); r--) {
      const t = out[r].runs.map((x: Run) => x.text).join('').trim();
      if (isBoxRow(t)) cut = r; else break;
    }
    for (let r = cut; r < out.length; r++) out[r] = { runs: [], k: 'z' + (hl + r) };

    // 工作行常驻实验已回滚：Codex 的圆点行是 agent 的正常消息，抽出来会把正文吃掉
    this.autoMode = autoText.length > 0 ? autoText : this.autoMode;
    // 状态行首字符统一成 ✻（不论 TUI 这一帧画的是哪个旋转帧）
    // 只对"首字是旋转星号"的行做完整判断：以前每行都 join 一次整行文本，
    // 上千行文档每次重绘要拼几万个字符串，是 REBUILD_SLOW 的主要来源
    for (let r = 0; r < out.length; r++) {
      const rs = out[r].runs;
      if (rs.length === 0) continue;
      const head = rs[0].text;
      if (head.length === 0 || '✻✳✶✢✽✷✹*⏺●'.indexOf(head.charAt(0)) < 0) continue;
      const t = rs.map((x: Run) => x.text).join('').trim();
      if (!this.isWorkLine(t)) continue;
      const runs = this.forceStar(out[r].runs);
      out[r] = { runs, k: 'r' + (hl + r) + '_' + this.rowKey(runs) };
    }
    // 桥发来的已经是"整篇文档"（含回滚、已按手机宽度折行），这里只做两件事：
    // 1) 把隐藏行（TUI 输入框/提示条）变成空行 2) 裁掉尾部空行
    // 不能再按"工作行"截断或裁顶部：那样行号会跟着重排，顶部内容看起来一直在被刷掉
    let end = out.length - 1;
    while (end > 0 && out[end].runs.map((x: Run) => x.text).join('').trim().length === 0) end--;
    const all: Row[] = [];
    for (let i = 0; i <= end; i++) { if (out[i]) all.push(out[i]); }
    // 本地回显：发送后先显示一行，等 TUI 回显后上面会把它撤掉
    if (this.pendingText.length > 0) {
      const txt = '❯\u00a0' + this.pendingText;
      all.push({ runs: [{ text: txt, fg: this.userFg(), bg: this.c('key'), bold: false }], k: 'pend_' + this.pendingText.length + '_' + txt });
    }
    // 底部预留一行空白：状态行出现/消失时先吃掉这行，正文不会被顶得上下跳；空闲时就是空着的
    const PAD_ROWS = 1;   // 底部只留一行空白（主人 2026-12-05 定：两行太高）
    for (let i = 0; i < PAD_ROWS; i++) all.push({ runs: [], k: 'pad' + i });

    // 只更新变化的行：整表 reload 会让 List 丢掉缓存、每次 TUI 重绘都抖一下
    if (this.rows.length === all.length) {
      for (let i = 0; i < all.length; i++) {
        if (this.rows[i].k === all[i].k) continue;
        this.rows[i] = all[i];
        this.rowSource.update(i, all[i]);
      }
    } else {
      this.rows = all;
      this.rowSource.setAll(all);
    }
    const tableW = Math.round(this.tableCells() * this.fontSize * 0.6) + 10;
    if (tableW !== this.cwState) this.cwState = tableW;
    // 内容宽度变了（出现/离开表格）：横向滚回最左边，不然表格会停在中间
    const cw = this.contentW();
    if (cw !== this.lastCW) {
      this.lastCW = cw;
      setTimeout(() => { try { this.hScroller.scrollEdge(Edge.Start); } catch (e) {} }, 30);
    }
    // 跟随判断直接用最近一次滚动比例：内容增长导致比例瞬时变小也不会把"在底部"这个事实丢掉
    const follow = this.lastY >= 0.95;
    const sig = all.length.toString() + ':' + (all.length > 0 ? all[all.length - 1].k : '');
    if (follow && sig !== this.lastSig) {
      this.lastSig = sig;
      setTimeout(() => {
        if (Date.now() < this.touchUntil) return; // 手指还在屏幕上或刚离开：不要抢用户的滚动
        this.progUntil = Date.now() + 120; // 自己滚到底产生的事件不要被当成"用户上翻"
        try { this.vScroller.scrollEdge(Edge.Bottom); } catch (e) {}
        this.atBottom = true; this.lastY = 1; // 滚过去了就明确记成"在底部"，不能指望 onScrollEdge 一定会回调
      }, 30);
    }
  }
  attach(addr: string): void {
    if (addr.length > 0) { this.seenOf[addr] = true; this.openedTick++; }
    // 桥会用终端自己的真实尺寸 attach（不再用手机尺寸改共享 PTY），手机只告诉它折行宽度
    const em = this.viewEm();
    this.cols = Math.max(12, Math.floor(em / 0.6));
    this.viewRows = []; this.histRuns = []; this.histSeq = 0; this.viewDirty = true;
    this.pendingText = ''; this.pendingSeq++;   // 本地回显不能带到新终端去
    this.atBottom = true; this.lastY = 1; this.workStar = ''; this.workBody = []; this.endKeep = 0; this.endAt = 0;
    this.rebuild();
    this.send({ t: 'attach', terminal: addr, view_em: em, observe: false, history: 2000 });
    this.status = addr;
  }
  // 后台保活：鸿蒙默认会把后台 App 冻结、断掉长连接。申请"数据传输"长时任务后，
  // 退到后台也不会断；只有被用户划掉/系统回收才会断，重新打开时自动重连。
  async keepAlive(on: boolean): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      if (on) {
        if (this.bgRunning) return;
        const info: wantAgent.WantAgentInfo = {
          wants: [{ bundleName: 'com.ronnie.herdrphone', abilityName: 'EntryAbility' }],
          actionType: wantAgent.OperationType.START_ABILITY,
          requestCode: 0,
        };
        const agent = await wantAgent.getWantAgent(info);
        await backgroundTaskManager.startBackgroundRunning(ctx, backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
        this.bgRunning = true;
      } else {
        if (!this.bgRunning) return;
        await backgroundTaskManager.stopBackgroundRunning(ctx);
        this.bgRunning = false;
      }
    } catch (e) {
      try { console.error('BG_ERR ' + JSON.stringify(e)); } catch {}
    }
  }
  // 键盘字节必须走二进制帧：桥把文本帧当 JSON 控制消息，二进制帧才送进 PTY
  keys(s: string): void {
    if (!this.connected || this.attached === '') { promptAction.showToast({ message: '未连接终端' }); return; }
    const u8 = this.encoder.encodeInto(s);
    this.ws!.send(u8.buffer.slice(0) as ArrayBuffer);
  }
  // 发送：有内容就「内容+回车」，空着就只送一个回车（TUI 里确认用）
  submit(): void {
    if (!this.connected || this.attached === '') { promptAction.showToast({ message: '未连接终端' }); return; }
    this.submitAt = Date.now();
    this.submitLen = this.input.length;
    const text = this.input;
    // 文字和回车分开发：TUI 正在干活时，整串"文字+回车"当 paste 处理，回车有时被吞掉
    if (text.length > 0) {
      if (text.charAt(0) === '/') {
        // 斜杠命令：逐字发，让 TUI 自己弹补全菜单（和终端里手敲一样）。
        // 只发一个 "/" 时不回车，菜单留在屏幕上，用 ↑↓ + ⏎ 选；不做本地回显，免得和菜单打架
        this.typeOut(text, text !== '/');
      } else {
        // 本地回显：先在这里占一行，TUI 回显后自动撤；超时 8 秒也撤
        this.pendingText = text;
        const seq = ++this.pendingSeq;
        this.viewDirty = true;
        if (this.timer === 0) this.timer = setTimeout(() => { this.timer = 0; this.rebuild(); }, 16) as number;
        setTimeout(() => {
          if (seq !== this.pendingSeq) return;
          this.pendingText = '';
          this.viewDirty = true;
          if (this.timer === 0) this.timer = setTimeout(() => { this.timer = 0; this.rebuild(); }, 16) as number;
        }, 8000);
          const target = this.attached;
        this.keys(text);
        setTimeout(() => { if (this.attached === target) this.keys('\r'); }, 50);
      }
    } else {
      this.keys('\r');
    }
    this.input = '';
  }
  // Ctrl+V：把系统剪贴板内容直接送进 PTY
  async paste(): Promise<void> {
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText();
      if (text && text.length > 0) this.keys(text);
    } catch (e) {
      promptAction.showToast({ message: '读剪贴板失败' });
    }
  }
  // 切换电脑：断开当前连接，换地址和 token 再连
  applyHost(i: number): void {
    if (i < 0 || i >= this.hosts.length) return;
    const h = this.hosts[i];
    this.activeIdx = i;
    this.hostPanel = false;
    try { if (this.ws) this.ws.close(); } catch (e) {}
    this.ws = null; this.connected = false; this.connecting = false; this.closedByUser = false;
    this.attached = ''; this.resumeAddr = ''; this.agents = [];
    // spaces 跟着电脑走：换电脑就把上一台的界面状态整清，等新电脑的 list 回来再铺
    this.validSpaces = [];
    this.selectedSpace = '';
    this.machines = [];
    this.hostsEdit = false; this.machEdit = false;
    this.histRuns = []; this.viewRows = []; this.histSeq = 0;
    this.modeInfo = ''; this.modelInfo = ''; this.autoMode = '';
    this.pendingNew = ''; this.pendingMachDlg = false;
    this.attachedAgent = ''; this.attachedTitle = ''; this.attachedCwd = '';
    this.rowSource.setAll([]);
    AppStorage.setOrCreate('cfgHost', h.url);
    AppStorage.setOrCreate('cfgToken', h.token);
    this.editHost = h.url; this.editToken = h.token;
    this.savePrefs();
    setTimeout(() => this.connect(), 300);
  }
  // 打开电脑弹框：i = -1 表示新增，否则编辑第 i 台
  openHostDlg(i: number): void {
    this.hostDlgIdx = i;
    if (i >= 0 && i < this.hosts.length) {
      this.newName = this.hosts[i].name;
      this.newUrl = this.hosts[i].url;
      this.newToken = this.hosts[i].token;
    } else {
      this.newName = ''; this.newUrl = ''; this.newToken = '';
    }
    this.hostDlgOpen = true;
  }
  saveHostDlg(): void {
    const n = this.newName.trim();
    const u = this.newUrl.trim();
    const k = this.newToken.trim();
    if (n.length === 0 || u.length === 0 || k.length === 0) {
      promptAction.showToast({ message: '名称、地址、Token 都要填' });
      return;
    }
    const i = this.hostDlgIdx;
    if (i >= 0 && i < this.hosts.length) {
      this.hosts.splice(i, 1, { name: n, url: u, token: k });
      this.savePrefs();
      if (i === this.activeIdx) this.applyHost(i); // 改的就是正在用的：按新地址重连
    } else {
      this.hosts.push({ name: n, url: u, token: k });
      this.savePrefs();
    }
    this.newName = ''; this.newUrl = ''; this.newToken = '';
    this.hostDlgOpen = false;
  }
  // 当前电脑名（弹框标题、「Machines · My Mac」都用它）
  activeName(): string {
    const i = this.activeIdx >= 0 && this.activeIdx < this.hosts.length ? this.activeIdx : 0;
    return this.hosts.length > 0 ? this.hosts[i].name : '未配置';
  }
  // 在任意一台电脑下点「编辑 / ＋新增」：不是当前电脑就先切过去，连上之后再弹框
  editMachinesFor(i: number): void {
    this.machEdit = !(this.machEdit && i === this.activeIdx);
    if (i !== this.activeIdx) { this.applyHost(i); }
  }
  pendingMachDlg: boolean = false;
  addMachineFor(i: number): void {
    if (i !== this.activeIdx) { this.pendingMachDlg = true; this.applyHost(i); return; }
    this.openMachDlg('');
  }
  // 打开机器弹框：nm 为空 = 新增，否则 = 重命名 nm
  openMachDlg(nm: string): void {
    this.machDlgOld = nm;
    this.newMachine = nm;
    this.machDlgOpen = true;
  }
  // 把当前电脑的机器列表写进缓存（按电脑地址区分）
  setMachCache(url: string, items: string[]): void {
    if (url.length === 0) return;
    const i = this.machCache.findIndex((x: HostMach) => x.url === url);
    if (i >= 0) this.machCache.splice(i, 1, { url: url, items: items });
    else this.machCache.push({ url: url, items: items });
    this.savePrefs();
  }
  machineState(nm: string): string {
    const it = this.machines.find((x: MachineItem) => (x.name ?? x.target ?? '') === nm);
    return it ? (it.state ?? '') : '';
  }
  machinesOf(url: string): string[] {
    const hit = this.machCache.find((x: HostMach) => x.url === url);
    return hit ? hit.items : [];
  }
  saveMachDlg(): void {
    const t = this.newMachine.trim();
    if (t.length === 0) { promptAction.showToast({ message: '填 user@host 或名字' }); return; }
    if (this.machDlgOld.length > 0) {
      if (t !== this.machDlgOld) this.send({ t: 'machineRename', machine: this.machDlgOld, name: t });
    } else {
      this.send({ t: 'machineAdd', target: t });
    }
    this.newMachine = '';
    this.machDlgOld = '';
    this.machDlgOpen = false;
  }
  removeMachine(name: string): void {
    if (name.length === 0) return;
    this.send({ t: 'machineRm', machine: name });
  }
  addHost(): void {
    if (this.newName.length === 0 || this.newUrl.length === 0 || this.newToken.length === 0) {
      promptAction.showToast({ message: '名称、地址、Token 都要填' });
      return;
    }
    this.hosts.push({ name: this.newName, url: this.newUrl, token: this.newToken });
    this.newName = ''; this.newUrl = ''; this.newToken = '';
    this.savePrefs();
  }
  removeHost(i: number): void {
    if (i < 0 || i >= this.hosts.length) return;
    this.hosts.splice(i, 1);
    if (i < this.activeIdx) this.activeIdx--;   // 删的是当前电脑前面那台，指针要跟着前移
    if (this.activeIdx >= this.hosts.length) this.activeIdx = Math.max(0, this.hosts.length - 1);
    if (this.activeIdx < 0) this.activeIdx = 0;
    this.savePrefs();
  }
  activeHostName(): string {
    if (this.hosts.length === 0) return '未配置';
    const i = this.activeIdx >= 0 && this.activeIdx < this.hosts.length ? this.activeIdx : 0;
    return this.hosts[i].name;
  }

  openSettings(): void {
    this.editHost = this.host; this.editToken = this.token; this.settingsOpen = true;
    // 面板的 Scroll 会记住上次位置，不回到顶部标题就看不见
    setTimeout(() => { try { this.settingsScroller.scrollTo({ xOffset: 0, yOffset: 0 }); } catch (e) {} }, 80);
  }
  // 新建工作区：开一个新 space 的 shell（labels 带 space/tab，桌面端同步可见）
  // 新建：shell / claude / codex 三选一，起始目录跟随当前终端
  openNewDlg(): void {
    if (!this.connected) { promptAction.showToast({ message: '先连接电脑' }); return; }
    this.newDlgOpen = true;
  }
  newAgent(kind: string): void {
    this.newDlgOpen = false;
    if (!this.connected) { promptAction.showToast({ message: '先连接电脑' }); return; }
    const cur = this.agents.find((a: TermItem) => a.address === this.attached);
    const cwd = (cur && cur.cwd) ? cur.cwd : (this.attachedCwd.length > 0 ? this.attachedCwd : '');
    let sid = cur ? (cur.spaceId ?? '') : '';
    let spaceName = cur ? (cur.spaceName ?? '') : '';
    let where = '新工作区 / 1';
    if (sid.length === 0) {
      sid = this.genId('sp');
      spaceName = '新工作区';
    } else {
      where = spaceName + ' / ' + (this.tabCount(spaceName) + 1);
    }
    let argv: string[] = ['/bin/zsh', '-l'];
    if (kind === 'claude') argv = ['/bin/zsh', '-lc', 'exec claude'];
    if (kind === 'codex') argv = ['/bin/zsh', '-lc', 'exec codex'];
    this.send({
      t: 'run', argv: argv, cols: COLS, rows: ROWS,
      cwd: cwd.length > 0 ? cwd : undefined,
      labels: { 'herdr.space': sid, 'herdr.tab': this.genId('tb'), 'where': where, 'myshell': '1' },
    });
  }
  newWorkspace(): void {
    if (!this.connected) { promptAction.showToast({ message: '先连接电脑' }); return; }
    const sid = this.genId('sp');
    const tid = this.genId('tb');
    this.send({
      t: 'run', argv: ['/bin/zsh', '-l'], cols: COLS, rows: ROWS,
      labels: { 'herdr.space': sid, 'herdr.tab': tid, 'where': '新工作区 / 1', 'myshell': '1' },
    });
  }
  // 新建会话：在当前 space 里开新 tab（桌面 cmd-T）
  newSession(): void {
    if (!this.connected) { promptAction.showToast({ message: '先连接电脑' }); return; }
    const cur = this.agents.find((a: TermItem) => a.address === this.attached);
    if (cur && (cur.spaceId ?? '').length > 0) {
      const n = this.spaceCount(cur.spaceName ?? '') + 1;
      this.send({
        t: 'run', argv: ['/bin/zsh', '-l'], cols: COLS, rows: ROWS,
        labels: { 'herdr.space': cur.spaceId ?? '', 'herdr.tab': this.genId('tb'), 'where': (cur.spaceName ?? '') + ' / ' + n, 'myshell': '1' },
      });
    } else {
      this.newWorkspace();
    }
  }
  genId(prefix: string): string { return prefix + Math.random().toString(16).slice(2, 10) + Date.now().toString(16).slice(-6); }
  saveSettings(): void {
    if (this.editHost.length === 0 || this.editToken.length === 0) { promptAction.showToast({ message: '地址和 Token 都要填' }); return; }
    AppStorage.setOrCreate('cfgHost', this.editHost);
    AppStorage.setOrCreate('cfgToken', this.editToken);
    this.savePrefs();
    this.settingsOpen = false;
    this.disconnect('save-settings');
    setTimeout(() => this.connect(), 250);
  }

  shortAgent(a: string): string { const m: Record<string, string> = { 'claude-code': 'Claude', 'codex': 'Codex', 'zsh': 'Shell', 'sh': 'Shell' }; return m[a] ?? a; }
  base(p: string): string { const parts = p.split('/'); return parts[parts.length - 1] || '~'; }
  // 真实字段：status.app 是 agent 身份，labels.where 是"空间 / 标签页"，status.state 是工作状态
  appOf(a: TermItem): string { return a.status?.app ?? a.foreground?.name ?? ''; }
  // 和电脑版 model.rs 一样的规则：
  //   working/blocked 时标 seen=true；从 working/blocked 落到非工作态时，
  //   "我当时正在看它" 才算已读，否则算 done（跑完但没看）。
  //   done 在我点开它之后变回 idle。
  reconcileSeen(list: TermItem[]): void {
    for (const a of list) {
      const addr = a.address ?? '';
      if (addr.length === 0) continue;
      const word = a.status?.state ?? '';
      const prev = this.lastWord[addr] ?? '';
      const wasBusy = prev === 'working' || prev === 'blocked';
      if (word === 'working' || word === 'blocked') {
        this.seenOf[addr] = true;
      } else if (wasBusy) {
        this.seenOf[addr] = (this.attached === addr) || (this.seenOf[addr] === true && (a.status_ms ?? 0) === 0);
      }
      this.lastWord[addr] = word;
    }
  }
  workState(a: TermItem): string {
    const s = a.status?.state ?? '';
    if (s === 'working' || s === 'blocked') return s;
    const addr = a.address ?? '';
    if (this.seenOf[addr] !== false) return 'idle';
    return 'done';
  }
  cleanTitle(t: string): string { return (t ?? '').replace(/^[⠀-⣿\s]+/, ''); }
  displayName(a: TermItem): string { const t = this.cleanTitle(a.title ?? ''); return t.length > 0 ? t : (a.labels?.where ?? this.shortAgent(this.appOf(a))); }
  // 侧栏第二行统一成「工作区 / 第几个会话」：Codex 的标签页常常是有名字的，
  // 直接用它 labels.where 会显示成 "Beta / Codex"，和 Claude 那几行不一致
  subLabel(a: TermItem): string {
    const sp = (a.spaceName ?? '').trim();
    if (sp.length > 0) {
      const list = this.agents.filter((x: TermItem) => (x.spaceName ?? '') === sp)
        .slice().sort((x: TermItem, y: TermItem) => (x.created_ms ?? 0) - (y.created_ms ?? 0));
      const tabs: string[] = [];
      for (const x of list) {
        const id = x.tabId ?? '';
        if (id.length > 0 && tabs.indexOf(id) < 0) tabs.push(id);
      }
      const idx = tabs.indexOf(a.tabId ?? '');
      if (idx >= 0) return sp + ' / ' + (idx + 1);
    }
    return a.labels?.where ?? a.address ?? '';
  }
  avatarColor(a: TermItem): string {
    const sp = (a.spaceName ?? '').trim();
    if (sp.length > 0) return this.spaceColor(sp); // 桌面版：头像跟随所属空间
    const app = this.appOf(a);
    if (app.indexOf('claude') === 0) return YELLOW;
    if (app.indexOf('codex') === 0) return PURPLE;
    const addr = a.address ?? '';
    const ch = addr.length > 0 ? addr.charAt(addr.length - 1) : '?';
    return AVATARS[ch.charCodeAt(0) % AVATARS.length];
  }
  avatarLetter(a: TermItem): string {
    const sp = (a.spaceName ?? '').trim();
    if (sp.length > 0) return sp.charAt(0).toUpperCase(); // Alpha→A, Beta→B, Gamma→G
    const app = this.appOf(a).toLowerCase();
    if (app === 'zsh' || app === 'sh' || app === 'bash' || app === '') return '›';
    const nm = this.displayName(a).trim();
    return nm.length > 0 ? nm.charAt(0).toUpperCase() : '?';
  }
  groupLabel(state: string): string { if (state === 'done') return '已完成'; if (state === 'working') return '运行中'; if (state === 'blocked') return '待处理'; return '空闲'; }
  statesOf(): string[] { const order: string[] = ['done', 'working', 'blocked', 'idle']; const seen: string[] = []; for (const a of this.agentList()) { const s = this.workState(a); if (seen.indexOf(s) < 0) seen.push(s); } const o = order.filter((x) => seen.indexOf(x) >= 0); const rest = seen.filter((x) => o.indexOf(x) < 0); return o.concat(rest); }
  // 桌面版侧栏的 Agents = 真正在跑 agent 的终端（claude/codex…），不含普通 shell；
  // 只统计还活着的，已经退出的旧会话不列出来（这就是手机端以前冒出 t8/t9 的原因）
  isAgent(a: TermItem): boolean {
    const app = this.appOf(a).toLowerCase();
    if (app.length === 0) return false;
    if (app === 'zsh' || app === 'sh' || app === 'bash' || app === 'fish' || app === 'nu') return false;
    return true;
  }
  // 底部状态栏用：整台电脑上所有活着的 agent（不分空间）
  globalAgents(): TermItem[] {
    return this.agents.filter((a: TermItem) => this.isAgent(a) && (a.state ?? 'live') === 'live' && this.spaceValid(a.spaceName ?? ''));
  }
  agentList(): TermItem[] {
    return this.agents.filter((a: TermItem) =>
      this.isAgent(a) && (a.state ?? 'live') === 'live' && this.spaceValid(a.spaceName ?? ''));
  }
  // 按最近一次状态变化排序（core 的 status_ms），桌面版就是这个顺序
  sortByRecent(list: TermItem[]): TermItem[] {
    return list.slice(0).sort((a: TermItem, b: TermItem) => (b.status_ms ?? b.created_ms ?? 0) - (a.status_ms ?? a.created_ms ?? 0));
  }
  // 当前工作区：显式选中优先，否则用当前终端所在的工作区
  activeSpaceName(): string {
    if (this.selectedSpace.length > 0) return this.selectedSpace;
    const cur = this.agents.find((a: TermItem) => a.address === this.attached);
    return cur ? (cur.spaceName ?? '') : '';
  }
  workingAgents(): TermItem[] {
    const sp = this.activeSpaceName();
    return this.sortByRecent(this.agentList().filter((a: TermItem) => {
      if (sp.length > 0 && a.spaceName !== sp) return false;
      const s = this.workState(a);
      return s === 'done' || s === 'working' || s === 'blocked';
    }));
  }
  otherAgents(): TermItem[] {
    const sp = this.activeSpaceName();
    return this.sortByRecent(this.agentList().filter((a: TermItem) => {
      if (sp.length > 0 && a.spaceName !== sp) return false;
      const s = this.workState(a);
      return s !== 'done' && s !== 'working' && s !== 'blocked';
    }));
  }
  // 桌面版每行右侧的"多久以前"（4m / 2h / 5h）
  ago(ms: number | undefined): string {
    if (ms === undefined || ms <= 0) return '';
    const d = Date.now() - ms;
    if (d < 60000) return '刚刚';
    const m = Math.floor(d / 60000);
    if (m < 60) return m + 'm';
    const h = Math.floor(m / 60);
    if (h < 24) return h + 'h';
    return Math.floor(h / 24) + 'd';
  }
  // 当前空间：显式选中的优先，否则不过滤（和 PC 一致：Agents 是整个桌面的，不按空间收窄）
  matches(a: TermItem): boolean {
    return this.selectedSpace === '' || a.spaceName === this.selectedSpace;
  }
  // 收起态的空间列表：和展开态用同一套过滤（view.json 里登记过的工作区），
  // 不然把 core 里残留的孤儿空间（测试开的临时终端等）也列出来了
  spacesOf(): string[] {
    const out: string[] = [];
    for (const a of this.agents) {
      if ((a.state ?? 'live') !== 'live') continue;
      const sp = a.spaceName ?? '';
      if (sp.length > 0 && out.indexOf(sp) < 0 && this.spaceValid(sp)) out.push(sp);
    }
    return out;
  }
  // 桌面版结构：电脑（本机 + 远程）分开，每台电脑下列它自己的工作区
  machineOf(a: TermItem): string { const addr = a.address ?? ''; const i = addr.indexOf('/'); return i > 0 ? addr.substring(0, i) : '这台电脑'; }
  machineOnline(m: string): boolean {
    if (m === '这台电脑') return this.connected;
    const hit = this.machines.find((x: MachineItem) => (x.name ?? x.target ?? '') === m);
    return hit ? (hit.state ?? '') === 'connected' : false;
  }
  machinesInUse(): string[] {
    const out: string[] = ['这台电脑'];
    for (const a of this.agents) { const m = this.machineOf(a); if (out.indexOf(m) < 0) out.push(m); }
    for (const mc of this.machines) { const n = mc.name ?? mc.target ?? ''; if (n.length > 0 && out.indexOf(n) < 0) out.push(n); }
    return out;
  }
  // spaces 区按条目数要高度：每台电脑一行 + 每个工作区一行，上限放宽到 620，
  // 这样"这台电脑"下的工作区不会被下面的分隔线挡掉一半
  spacesMaxH(): number {
    let n = 0;
    for (const m of this.machinesInUse()) {
      n += 1;
      n += this.spacesInMachine(m).length;
    }
    return Math.min(620, 16 + n * 30);
  }
  spacesInMachine(m: string): string[] {
    const out: string[] = [];
    const live: string[] = [];
    for (const a of this.agents) {
      if (this.machineOf(a) !== m) continue;
      const sp = a.spaceName ?? '';
      if (sp.length === 0) continue;
      if ((a.state ?? 'live') === 'live' && live.indexOf(sp) < 0) live.push(sp);
    }
    for (const a of this.agents) {
      if (this.machineOf(a) !== m) continue;
      const sp = a.spaceName ?? '';
      if (sp.length === 0 || out.indexOf(sp) >= 0) continue;
      // 只列有活终端的空间：电脑版改名后，旧名字的终端（已结束）还挂在 core 里，
      // 不筛掉就会出现「Gamma 和 GAMMA.DEV 两个都在」
      if (live.indexOf(sp) < 0) continue;
      if (!this.spaceValid(sp)) continue;
      out.push(sp);
    }
    return out;
  }
  spaceIdOf(sp: string): string { const a = this.agents.find((x: TermItem) => x.spaceName === sp); return a ? (a.spaceId ?? '') : ''; }
  spaceValid(sp: string): boolean {
    if (this.validSpaces.length === 0) return true;
    // 同一个名字可能对应多个 space id（电脑版删了又重建），
    // 只要其中有任何一个登记在 view.json 里，这个工作区就算有效——之前只查第一个，重开的空间会被整组藏掉
    let seen = false;
    for (const a of this.agents) {
      if (a.spaceName !== sp) continue;
      const id = a.spaceId ?? '';
      if (id.length === 0) continue;
      seen = true;
      if (this.validSpaces.some((v: string) => v === id || v.endsWith('/' + id))) return true;
    }
    return !seen ? false : false;
  }
  // 长按工作区：重命名 / 删除（和电脑版一致）
  spaceMenu(mch: string, sp: string): void {
    promptAction.showDialog({
      title: sp,
      message: mch + ' 上的工作区',
      buttons: [
        { text: '重命名', color: this.c('accent') },
        { text: '删除', color: RED },
        { text: '取消', color: this.c('muted') },
      ],
    }).then((r: promptAction.ShowDialogSuccessResponse) => {
      if (r.index === 0) this.openSpaceDlg('rename', mch, sp);
      if (r.index === 1) this.confirmDeleteSpace(mch, sp);
    }).catch(() => {});
  }
  openSpaceDlg(mode: string, mch: string, sp: string): void {
    this.spaceDlgMode = mode;
    this.spaceDlgMachine = mch;
    this.spaceDlgSpace = sp;
    this.spaceDlgName = mode === 'rename' ? sp : '';
    this.spaceDlgFolder = '';
    this.spaceDlgOpen = true;
  }
  // 新增工作区：在指定机器上开一个 shell，labels 带 space/tab/where
  saveSpaceDlg(): void {
    const name = this.spaceDlgName.trim();
    if (name.length === 0) { promptAction.showToast({ message: '给工作区起个名字' }); return; }
    if (this.spaceDlgMode === 'new') {
      const sid = this.genId('sp');
      const tid = this.genId('tb');
      const folder = this.spaceDlgFolder.trim();
      const remote = this.spaceDlgMachine !== '这台电脑' && this.spaceDlgMachine.length > 0;
      this.send({
        t: 'run', argv: ['/bin/zsh', '-l'], cols: COLS, rows: ROWS,
        labels: { 'herdr.space': sid, 'herdr.tab': tid, 'where': name + ' / 1', 'myshell': '1' },
        cwd: folder.length > 0 ? folder : undefined,
        machine: remote ? this.spaceDlgMachine : undefined,
      });
    } else {
      // 重命名：把这个工作区里所有终端的 where 换成 新名 / 原序号
      const list = this.agents.filter((a: TermItem) => a.spaceName === this.spaceDlgSpace && this.machineOf(a) === this.spaceDlgMachine);
      for (const a of list) {
        const w = a.where ?? '';
        const idx = w.lastIndexOf('/');
        const n = idx >= 0 ? w.substring(idx + 1).trim() : '1';
        this.send({ t: 'label', terminal: a.address ?? '', where: name + ' / ' + n });
      }
      setTimeout(() => this.send({ t: 'list' }), 400);
    }
    this.spaceDlgOpen = false;
  }
  // 删除工作区：活着的会话结束掉，已结束的从 core 里移除
  confirmDeleteSpace(mch: string, sp: string): void {
    const list = this.agents.filter((a: TermItem) => a.spaceName === sp && this.machineOf(a) === mch);
    const live = list.filter((a: TermItem) => (a.state ?? 'live') === 'live');
    promptAction.showDialog({
      title: '删除工作区',
      message: sp + '（' + live.length + ' 个会话会被结束）',
      buttons: [{ text: '取消', color: this.c('muted') }, { text: '删除', color: RED }],
    }).then((r: promptAction.ShowDialogSuccessResponse) => {
      if (r.index !== 1) return;
      for (const a of list) {
        const addr = a.address ?? '';
        if (addr.length === 0) continue;
        if ((a.state ?? 'live') === 'live') this.send({ t: 'kill', terminal: addr });
        else this.send({ t: 'rm', terminal: addr });
      }
      setTimeout(() => this.send({ t: 'list' }), 500);
    }).catch(() => {});
  }
  // 设置页：给某台电脑加工作区（不是当前电脑就先切过去）
  addSpaceFor(i: number): void {
    if (i !== this.activeIdx) { this.pendingSpaceDlg = true; this.applyHost(i); return; }
    this.openSpaceDlg('new', '这台电脑', '');
  }
  spaceCount(sp: string): number { let n = 0; for (const a of this.agents) { if (a.spaceName === sp && (a.state ?? 'live') === 'live') n++; } return n; }
  // 桌面版工作区后面显示的是「标签页数」，不是会话数；已经跑完/退出的旧会话不算
  tabCount(sp: string): number {
    const ids: string[] = [];
    for (const a of this.agents) {
      if (a.spaceName !== sp) continue;
      if ((a.state ?? 'live') !== 'live') continue;
      const k = a.tabId && a.tabId.length > 0 ? a.tabId : (a.address ?? '');
      if (ids.indexOf(k) < 0) ids.push(k);
    }
    return ids.length;
  }
  // 当前空间的所有 tab（桌面版：空间 → 标签页 → 终端）
  tabsOf(): TabItem[] {
    const sp = this.activeSpaceName();
    const out: TabItem[] = [];
    for (const a of this.agents) {
      if ((a.state ?? 'live') !== 'live') continue;
      // 顶部 tab 只属于当前工作区：选了空间就是那个空间，选了 agent 就是它所在的工作区
      if (sp.length > 0 && a.spaceName !== sp) continue;
      const key = a.tabId && a.tabId.length > 0 ? a.tabId : (a.address ?? '');
      if (out.some((t: TabItem) => t.tabId === key)) continue;
      out.push({ tabId: key, title: this.displayName(a), address: a.address, app: this.appOf(a) });
    }
    return out;
  }
  closeTab(t: TabItem): void {
    if (!t.address) return;
    const hit = this.agents.find((x: TermItem) => x.address === t.address);
    if (hit && !this.canTouch(hit)) return;
    this.send({ t: 'kill', terminal: t.address });
    if (this.attached === t.address) { this.attached = ''; this.rows = []; this.stopBlink(); }
    setTimeout(() => this.send({ t: 'list' }), 400);
  }
  // 2026-11-17 主人定：会话共享（主机 A 主用、主机 C 备用），手机上也能关电脑版开的会话。
  // owned 字段保留，只作标记，不做限制。
  canTouch(a: TermItem): boolean { return true; }
  confirmClose(a: TermItem): void {
    promptAction.showDialog({
      title: '关闭会话',
      message: this.displayName(a),
      buttons: [{ text: '取消', color: '#7f8891' }, { text: '关闭', color: '#e06c75' }],
    }).then((r: promptAction.ShowDialogSuccessResponse) => {
      if (r.index === 1) {
        this.send({ t: 'kill', terminal: a.address ?? '' });
        if (this.attached === a.address) { this.attached = ''; this.rows = []; this.stopBlink(); }
        setTimeout(() => this.send({ t: 'list' }), 400);
      }
    }).catch(() => {});
  }
  countInState(st: string): number { let n = 0; for (const a of this.agentList()) { if (this.workState(a) === st) n++; } return n; }
  spaceLetter(sp: string): string { return sp.length > 0 ? sp.charAt(0).toUpperCase() : '?'; }
  spaceColor(sp: string): string {
    // 优先用桌面版 shared.json 里的 space.colors（桥已转 hex）
    const a = this.agents.find((x: TermItem) => x.spaceName === sp && (x.spaceColor ?? '').length > 0);
    if (a && a.spaceColor) return a.spaceColor;
    const i = this.spacesOf().indexOf(sp);
    return SPACE_COLORS[i >= 0 ? i % SPACE_COLORS.length : 0];
  }
  // 点空间 = 切过去并显示该空间的会话（桌面版：切换 active space）
  pickSpace(sp: string): void {
    this.selectedSpace = this.selectedSpace === sp ? '' : sp;
    if (this.selectedSpace === '') return;
    const inSpace = this.agents.filter((a: TermItem) => a.spaceName === sp && (a.state ?? 'live') === 'live');
    const busy = inSpace.find((a: TermItem) => this.workState(a) === 'working');
    const pick = busy ?? inSpace[0];
    if (pick && pick.address) this.attach(pick.address);
  }
  // 点会话 = 只聚焦这个终端，不动工作区（左侧列表保持全部 Agent）
  pickAgent(a: TermItem): void {
    const addr = a.address ?? '';
    // 记下"我点开过它"：它的 done 状态就不该再挂在"已完成"里
    if (addr.length > 0) { this.seenOf[addr] = true; this.openedTick++; }
    this.attach(addr);
  }
  askPlaceholder(): string { return 'Ask ' + (this.attachedAgent.length > 0 ? this.attachedAgent : 'Agent') + ' to do anything'; }
  cwdShow(): string { return this.attachedCwd.replace(/^\/Users\/[^/]+/, '~'); }
  cleanModel(m: string): string {
    // 去掉 "gateway/" 这类网关前缀，只留模型名 + 强度
    const i = m.lastIndexOf('/');
    return i >= 0 && i < m.length - 1 ? m.substring(i + 1) : m;
  }
  // 输入框下方：左侧 = 模型名 + 会话名；右侧 = 模式（去掉括号内容）
  // 输入框下方那行只显示会话话题名（CC / Codex 一致）。
  // 之前把 modelInfo 拼在前面，Codex 会把命令输出里的 model_name 抓进来，又长又乱
  // 输入框下方：模型 · 话题名。
  // 模型来源：Claude Code 不在屏幕上印模型，桥从它的会话记录里读（list 里带 model 字段）；
  // Codex 的状态行自带「模型 强度」，手机端解析后放在 modelInfo 里
  statusLine(): string {
    if (this.attached === '') return this.connected ? '已连接电脑，选择左侧会话' : ('未连接 · ' + this.host);
    let t = this.attachedTitle;
    const a = this.agents.find((x: TermItem) => x.address === this.attached);
    // Codex 的标题常带「 | 空间名」后缀（"话题… | 空间名"），手机下面只留话题名
    const sp = a ? (a.spaceName ?? '') : '';
    if (sp.length > 0 && t.length > sp.length + 3 && t.substring(t.length - sp.length - 3) === ' | ' + sp) {
      t = t.substring(0, t.length - sp.length - 3).trim();
    }
    const raw = (a && a.model && a.model.length > 0) ? a.model : (this.modelInfo.length > 0 ? this.cleanModel(this.modelInfo) : '');
    const m = this.prettyModel(raw);
    if (m.length > 0 && t.length > 0) return m + ' · ' + t;
    return m.length > 0 ? m : t;
  }
  // "模型A（模型A） high" 这种重复括号收拾成 "模型A high"
  prettyModel(m: string): string {
    if (m.length === 0) return '';
    const x = m.replace(/（[^）]*）/g, '').replace(/\([^)]*\)/g, '').replace(/\s+/g, ' ').trim();
    return x.length > 0 ? x : m.trim();
  }
  modeText(): string {
    if (this.modeInfo.length > 0) return this.modeInfo; // 桥直接识别出来的模式（最准）
    const s = this.autoMode.replace(/\([^)]*\)/g, '').replace(/[⏵►▶←→↑↓]/g, '').trim();
    return s.split('·')[0].trim(); // 只保留模式本身，后面的快捷键/agents 提示不要
  }
  workStateOfAttached(): boolean {
    const it = this.agents.find((a: TermItem) => a.address === this.attached);
    return it ? this.workState(it) === 'working' : false;
  }

  @Builder TabChip(t: TabItem) {
    Row({ space: 5 }) {
      if ((t.app ?? '').indexOf('claude') === 0) {
        Image($r('app.media.claude')).width(13).height(13)
      } else if ((t.app ?? '').indexOf('codex') === 0) {
        Image($r('app.media.codex')).width(13).height(13)
      } else {
        Image($r('app.media.agent')).width(13).height(13)
      }
      Text(t.title ?? '').fontSize(11).fontColor(this.attached === t.address ? '#1b1e24' : this.c('fg')).maxLines(1)
      Text('×').fontSize(11).fontColor(this.attached === t.address ? '#1b1e24' : this.c('muted')).padding({ left: 2 }).onClick(() => this.closeTab(t))
    }.padding({ left: 8, right: 8, top: 4, bottom: 4 }).borderRadius(6)
    .backgroundColor(this.attached === t.address ? this.c('accent') : this.c('card'))
    .onClick(() => { if (t.address) this.attach(t.address); })
  }

  // 等宽快捷键按钮（两行四列用）
  @Builder keyBtnW(label: string, key: string, danger: boolean) {
    Text(label).fontSize(10).fontColor(danger ? RED : this.c('fg')).textAlign(TextAlign.Center).maxLines(1)
      .layoutWeight(1).height(this.sideOpen ? 24 : 22).borderRadius(5).backgroundColor(this.c('key'))
      .onClick(() => {
        if (key === '__paste') { this.paste(); }
        else if (key === '__submit') { this.submit(); }
        else if (key === '__quick') { this.quickDlgOpen = true; }
        else { this.keys(key); }
      })
  }
  @Builder keyBtn(label: string, key: string, danger: boolean) {
    Button(label).fontSize(12).fontColor(danger ? RED : this.c('muted')).backgroundColor('#00000000')
      .height(26).padding({ left: 8, right: 8 }).borderRadius(4).stateEffect(true)
      .onClick(() => { if (key === '__paste') { this.paste(); } else { this.keys(key); } })
  }

  // Agent 行头像：用 app 自带的品牌图标（claude.svg / codex.svg），没有图标再退回首字母
  @Builder Ava(a: TermItem, size: number) {
    if (this.appOf(a).indexOf('claude') === 0) {
      Image($r('app.media.claude')).width(size).height(size)
    } else if (this.appOf(a).indexOf('codex') === 0) {
      Image($r('app.media.codex')).width(size).height(size)
    } else if (this.appOf(a).indexOf('gemini') === 0) {
      Image($r('app.media.gemini')).width(size).height(size)
    } else {
      Text(this.avatarLetter(a)).width(size).height(size).fontSize(size * 0.5).fontWeight(FontWeight.Bold)
        .fontColor('#14161a').textAlign(TextAlign.Center).borderRadius(4).backgroundColor(this.avatarColor(a))
    }
  }

  @Builder AgentRow(a: TermItem) {
    Row({ space: 8 }) {
      this.Ava(a, 20)
      Column({ space: 0 }) {
        Text(this.displayName(a)).fontSize(12).fontColor(this.c('fg')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.subLabel(a)).fontSize(10).fontColor(this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.ago(a.status_ms ?? a.created_ms)).fontSize(9).fontColor(this.c('muted'))
      Circle().width(6).height(6).fill(GREEN).opacity(this.workState(a) === 'working' && !this.blinkOn ? 0.3 : 1)
        .animation({ duration: 500, curve: Curve.EaseInOut })
    }.width('100%').padding({ left: 8, right: 8, top: 6, bottom: 6 }).borderRadius(6)
    .backgroundColor(a.address === this.attached ? '#2f343d' : 'transparent')
    // 点击和长按放在同一个手势组里：两个分开挂时，长按会把点击吞掉（点 agent 没反应就是这个）
    .gesture(GestureGroup(GestureMode.Exclusive,
      LongPressGesture().onAction(() => this.confirmClose(a)),
      TapGesture().onAction(() => this.pickAgent(a))))
  }

  @Builder AgentGroup(st: string) {
    Column({ space: 2 }) {
      Row() {
        Text(this.groupLabel(st)).fontSize(9).fontColor(st === 'working' ? GREEN : this.c('muted'))
        Text(String(this.countInState(st))).fontSize(9).fontColor(this.c('muted')).padding({ left: 4 })
      }.width('100%').padding({ left: 12, top: 5, bottom: 1 })
      ForEach(this.sortByRecent(this.agentList().filter((a: TermItem) => this.workState(a) === st)), (a: TermItem) => {
        Column() { this.AgentRow(a) }.padding({ left: 4, right: 8 })
      }, (a: TermItem) => 'it' + (a.address ?? '') + st)
    }.width('100%')
  }

  @Builder Sidebar() {
    Column() {
      Row({ space: 7 }) {
        Row({ space: 7 }) {
          Image($r('app.media.logo')).width(24).height(24).hitTestBehavior(HitTestMode.None)
          Text('TermPerch').fontSize(14).fontWeight(FontWeight.Medium).letterSpacing(0.6).fontColor(this.c('fg'))
        }.height(44).onClick(() => this.toggleSide())
        Blank()
        // 收起箭头和刷新按钮贴右，组内间距收紧，避免把刷新挤出侧栏
        Row({ space: 8 }) {
          Text('‹').fontSize(15).fontColor(this.c('muted')).width(28).height(44).textAlign(TextAlign.Center).onClick(() => this.toggleSide())
          // 右上角：手动刷新（断开重连 + 重新拉列表），连接状态圆点移到左下角电脑名旁边
          Image($r('app.media.refresh')).width(15).height(15)
            .opacity(this.connecting ? 1 : 0.65)
            .rotate({ angle: this.spinAngle })
            .onClick(() => this.refreshNow())
        }
      }.width('100%').padding({ left: 10, right: 10, top: 12, bottom: 10 })

      Row() {
        Text('Spaces').fontSize(10).fontColor(this.c('muted'))
      }.width('100%').padding({ left: 12, right: 12, bottom: 2 })
      // 工作区列表：溢出时自己滚动
      Scroll() {
        Column({ space: 1 }) {
          ForEach(this.machinesInUse(), (mch: string) => {
            Column({ space: 1 }) {
              Row({ space: 6 }) {
                Circle().width(5).height(5).fill(this.machineOnline(mch) ? GREEN : this.c('muted'))
                Text(mch).fontSize(9).fontColor(this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                // 每台电脑自己一个＋：工作区归这台电脑
                if (this.machineOnline(mch)) {
                  Text('＋').fontSize(12).fontColor(this.c('accent')).padding({ left: 6, right: 2 })
                    .onClick(() => this.openSpaceDlg('new', mch, ''))
                }
              }.width('100%').padding({ left: 12, right: 12, top: 5, bottom: 2 })
              ForEach(this.spacesInMachine(mch), (sp: string) => {
                Row({ space: 8 }) {
                  Text(this.spaceLetter(sp)).width(18).height(18).fontSize(10).fontWeight(FontWeight.Bold)
                    .fontColor('#14161a').textAlign(TextAlign.Center).borderRadius(4).backgroundColor(this.spaceColor(sp))
                  Text(sp).fontSize(11).fontColor(this.selectedSpace === sp ? this.c('fg') : this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                  Text(String(this.tabCount(sp))).fontSize(9).fontColor(this.c('muted'))
                }.width('100%').padding({ left: 8, right: 12, top: 4, bottom: 4 }).borderRadius(5)
                .backgroundColor(this.selectedSpace === sp ? this.c('sel') : 'transparent')
                .gesture(GestureGroup(GestureMode.Exclusive,
                  LongPressGesture().onAction(() => this.spaceMenu(mch, sp)),
                  TapGesture().onAction(() => this.pickSpace(sp))))
              }, (sp: string) => 'sp' + mch + sp)
            }.width('100%')
          }, (mch: string) => 'mch' + mch)
        }.width('100%')
      }.constraintSize({ maxHeight: this.spacesMaxH() }).scrollable(ScrollDirection.Vertical).scrollBar(BarState.Off).align(Alignment.TopStart)

      Divider().color(this.c('border')).margin({ top: 6, bottom: 6 })

      Row() {
        Text('Agents').fontSize(10).fontColor(this.c('muted'))
      }.width('100%').padding({ left: 12, right: 12, bottom: 2 })

      // 运行中 / 待处理：固定区，不参与滚动——一眼就能看到谁在干活、谁在等我确认
      Column({ space: 2 }) {
        ForEach(this.statesOf().filter((st: string) => st === 'done' || st === 'working' || st === 'blocked'), (st: string) => {
          this.AgentGroup(st)
        }, (st: string) => 'gw' + st)
      }.width('100%')

      // 空闲 / 已完成：下面这部分溢出才滚动
      Scroll() {
        Column({ space: 2 }) {
          ForEach(this.statesOf().filter((st: string) => st !== 'done' && st !== 'working' && st !== 'blocked'), (st: string) => {
            this.AgentGroup(st)
          }, (st: string) => 'gi' + st)
        }.width('100%')
      }.layoutWeight(1).scrollable(ScrollDirection.Vertical).scrollBar(BarState.Off).align(Alignment.TopStart)

      // 左下角：和右侧快捷键同尺寸的两个"格子"（26 高、4 间距、8 内边距），底部一条状态行
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text('⇄').fontSize(12).fontColor(this.c('muted'))
          Text(this.activeHostName()).fontSize(11).fontColor(this.c('fg')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          // 这台电脑连没连上：绿=已连接，红=连不上，空心=正在连
          Circle().width(6).height(6)
            .fill(this.connected ? GREEN : (this.connecting ? this.c('key') : RED))
            .border({ width: this.connecting ? 1 : 0, color: this.c('muted') })
        }.width('100%').height(26).borderRadius(5).backgroundColor(this.c('key')).padding({ left: 8, right: 8 })
        .onClick(() => this.hostPanel = true)
        Row({ space: 6 }) {
          Image($r('app.media.gear')).width(13).height(13)
          Text('Settings').fontSize(11).fontColor(this.c('muted'))
          Blank()
        }.width('100%').height(26).borderRadius(5).backgroundColor(this.c('key')).padding({ left: 8, right: 8 })
        .onClick(() => this.openSettings())
        Row({ space: 8 }) {
          // "多少 agent · 多少台电脑"，整行右对齐：agent 数涨到两位数时是往左长，不会被屏幕右边缘吃掉
          Blank()
          Text(this.globalAgents().length + ' agents · ' + this.hosts.length + ' hosts').fontSize(9).fontColor(this.c('muted'))
          Text('v1.3.1').fontSize(9).fontColor(this.c('muted'))
        }.width('100%').height(14).padding({ left: 8, right: 0 })
      }.width('100%').height(78).padding({ left: 8, right: 8, top: 2, bottom: 4 }).backgroundColor(this.c('panel'))
      .border({ width: { top: 1 }, color: this.c('border') })
    }.width('100%').height('100%').backgroundColor(this.c('panel'))
  }

  // 用户消息统一用高对比前景色：深色主题纯白（和 Claude Code 一样），浅色主题近黑
  private ufKey: string = '';
  private ufVal: string = '#ffffff';
  userFg(): string {
    const k = this.c('key');
    if (this.ufKey !== k) {
      this.ufKey = k;
      const r = parseInt(k.substring(1, 3), 16), g = parseInt(k.substring(3, 5), 16), b = parseInt(k.substring(5, 7), 16);
      this.ufVal = (0.299 * r + 0.587 * g + 0.114 * b) > 140 ? '#101010' : '#ffffff';
    }
    return this.ufVal;
  }
  // 用户消息行：桥会给整段加 ❯ 前缀；手机上整行铺底色 + 文字提亮，和 AI 回复区分开
  isUserRow(row: Row): boolean {
    if (row.runs.length === 0) return false;
    const t = row.runs[0].text;
    return t.length > 0 && (t.charAt(0) === '❯' || t.charAt(0) === '›');
  }

  @Builder RowLine(row: Row) {
    if (this.isTableRuns(row.runs)) {
      // 表格：按竖线切段，每段固定宽度，竖线一定落在整格上
      Row() {
        ForEach(this.segments(row.runs), (seg: Seg, si: number) => {
          Text() {
            ForEach(seg.runs, (run: Run, ci: number) => {
              Span(run.text).fontColor(this.isUserRow(row) ? this.userFg() : run.fg).fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal).backgroundColor(run.bg)
            }, (run: Run, ci: number) => 'c' + ci + '_' + run.text + '_' + run.fg + run.bg)
          }.fontFamily('JBMono, NerdSymbols').fontSize(this.fontSize).lineHeight(this.fontSize + 5)
          .height(this.fontSize + 5).width(seg.cells * this.fontSize * 0.6)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Clip }).textAlign(TextAlign.Start)
          .copyOption(CopyOptions.LocalDevice)
        }, (seg: Seg, si: number) => 'g' + si + '_' + seg.cells)
      }.height(this.fontSize + 5).width(this.contentW()).padding({ left: 4 }).justifyContent(FlexAlign.Start)
      .backgroundColor(this.isUserRow(row) ? this.c('key') : '#00000000')
    } else {
      Text() {
        ForEach(row.runs, (run: Run, ci: number) => {
          Span(run.text).fontColor(this.isUserRow(row) ? this.userFg() : run.fg).fontWeight(run.bold ? FontWeight.Bold : FontWeight.Normal).backgroundColor(run.bg)
        }, (run: Run, ci: number) => 'c' + ci + '_' + run.text + '_' + run.fg + run.bg)
      }.fontFamily('JBMono, NerdSymbols').fontSize(this.fontSize).lineHeight(this.fontSize + 5)
      // 固定行高：空行（空字符串的 Text 会塌成 0 高）也要占一整行
      .height(this.fontSize + 5)
      .width(this.contentW()).maxLines(1).textOverflow({ overflow: TextOverflow.Clip })
      .padding({ left: 4 }).textAlign(TextAlign.Start)
      // 长按可选中复制（鸿蒙 Text 默认不可选）
      .copyOption(CopyOptions.LocalDevice)
      .backgroundColor(this.isUserRow(row) ? this.c('key') : '#00000000')
    }
  }

  @Builder TermCard() {
    Column() {
      Row({ space: 8 }) {
        Text(this.attachedAgent).fontSize(12).fontColor(this.c('fg'))
        Text('· ' + this.cwdShow()).fontSize(11).fontColor(this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 }).backgroundColor(this.c('head'))

      Stack({ alignContent: Alignment.Bottom }) {
        Scroll(this.hScroller) {
          // List + LazyForEach：只组合屏幕上看得到的行，上千行历史也能顺滑滚动
          List({ scroller: this.vScroller }) {
            LazyForEach(this.rowSource, (row: Row) => {
              ListItem() { this.RowLine(row) }
            }, (row: Row) => row.k)
          }
          .width(this.contentW()).height('100%').backgroundColor(this.c('bg')).scrollBar(BarState.Off)
          .onTouch((e: TouchEvent) => {
            if (e.type === TouchType.Down) this.touchUntil = Date.now() + 2000;
            if (e.type === TouchType.Move) { this.atBottom = false; this.touchUntil = Date.now() + 600; }
            if (e.type === TouchType.Up || e.type === TouchType.Cancel) this.touchUntil = Date.now() + 1200; // 覆盖惯性滑动
          })
          // List 的回调给的是"可见区间首尾索引"，比 Scroll 的比例更准
          .onScrollIndex((first: number, last: number) => {
            const total = this.rowSource.totalCount();
            if (last >= total - 1) { this.atBottom = true; this.lastY = 1; }
            else if (Date.now() < this.touchUntil) { this.atBottom = false; this.lastY = 0.5; }
            // 翻到顶了：向桥要一次"屏幕以外的历史"（full-screen TUI 只能由 core 滚动读取）
            if (first <= 1 && Date.now() > this.histReqAt) {
              this.histReqAt = Date.now() + 8000;
              this.send({ t: 'hist' });
            }
          })
          .onReachEnd(() => { this.atBottom = true; this.lastY = 1; })
        }
        .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').height('100%')
        // 只有真的比卡片宽（有表格）才接收手势：否则嵌套滚动会拖慢上下滑动
        .enableScrollInteraction(this.contentW() > this.chatW())

        // 上翻之后给一个"回到最新"的入口，避免卡在中间
        if (!this.atBottom) {
          Row() {
            Text('↓').fontSize(13).fontColor(this.c('fg'))
          }.backgroundColor('#2c313a').borderRadius(14).width(28).height(28).justifyContent(FlexAlign.Center)
          .margin({ bottom: 12 }).border({ width: 1, color: this.c('border') })
          .onClick(() => {
            this.atBottom = true; this.lastSig = '';
            try { this.vScroller.scrollEdge(Edge.Bottom); } catch (e) {}
          })
        }
      }.layoutWeight(1).width('100%')

    }.layoutWeight(1).width('100%').backgroundColor(this.c('card')).borderRadius(10).border({ width: 1, color: CARD_EDGE }).clip(true)
  }

  // 收起态的一个 Agent 头像（工作中的右下角带闪烁绿点）
  @Builder RailAva(a: TermItem) {
    Stack({ alignContent: Alignment.BottomEnd }) {
      this.Ava(a, 18)
      if (this.workState(a) === 'working') {
        Circle().width(6).height(6).fill(GREEN).border({ width: 1, color: this.c('panel') })
          .opacity(this.blinkOn ? 0.25 : 1)
          .animation({ duration: 500, curve: Curve.EaseInOut })
      }
    }
    .width(24).height(24).borderRadius(5)
    .border({ width: a.address === this.attached ? 2 : 0, color: this.c('accent') })
    .onClick(() => this.pickAgent(a))
  }

  // 收起后的常驻窄轨：空间在上、Agent 在下，全部可点
  @Builder Rail() {
    Column({ space: 2 }) {
      // 收起态顶部就是 logo，点一下展开（和展开态左上角那个图标一致）
      Column() { Image($r('app.media.logo')).width(22).height(22).borderRadius(6).hitTestBehavior(HitTestMode.None) }
        .width(32).height(40).justifyContent(FlexAlign.Center)
        .onClick(() => this.toggleSide())
      Scroll() {
        Column({ space: 6 }) {
          // 空间：点了按空间过滤
          ForEach(this.spacesOf(), (sp: string) => {
            Text(this.spaceLetter(sp)).width(22).height(22).fontSize(10).fontWeight(FontWeight.Bold)
              .fontColor('#14161a').textAlign(TextAlign.Center).borderRadius(5)
              .backgroundColor(this.spaceColor(sp))
              .border({ width: this.selectedSpace === sp ? 2 : 0, color: this.c('accent') })
              .onClick(() => this.pickSpace(sp))
          }, (sp: string) => 'rsp' + sp)
          // 和展开态完全一致：所有 Agent 按 已完成 / 运行中 / 待处理 / 空闲 分组，
          // 组内按最近状态时间排序（以前窄轨只看当前工作区，和宽边对不上）
          ForEach(this.statesOf(), (st: string) => {
            Divider().color(this.c('border')).width(20).margin({ top: 3, bottom: 3 })
            ForEach(this.sortByRecent(this.agentList().filter((a: TermItem) => this.workState(a) === st)),
              (a: TermItem) => { this.RailAva(a) },
              (a: TermItem) => 'rg' + st + (a.address ?? ''))
          }, (st: string) => 'rgrp' + st)
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.layoutWeight(1).scrollable(ScrollDirection.Vertical).scrollBar(BarState.Off)
      Text('＋').fontSize(16).fontColor(this.c('accent')).width(28).height(26).textAlign(TextAlign.Center).onClick(() => this.openNewDlg())
      // 切换电脑：放在设置按钮上方
      Text('⇄').fontSize(13).fontColor(this.c('accent')).width(28).height(24).textAlign(TextAlign.Center)
        .onClick(() => this.hostPanel = true)
      Column() { Image($r('app.media.gear')).width(14).height(14) }.width(28).height(26).justifyContent(FlexAlign.Center).onClick(() => this.openSettings())
    }.width('100%').height('100%').backgroundColor(this.c('panel')).padding({ top: 8, bottom: 24 }).alignItems(HorizontalAlign.Center)
  }

  @Builder HostPicker() {
    Column() {
      Column({ space: 2 }) {
        Row() {
          Text('切换电脑').fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.c('fg'))
          Blank()
          Text('关闭').fontSize(12).fontColor(this.c('accent')).onClick(() => this.hostPanel = false)
        }.width('100%').padding({ left: 16, right: 16, top: 12, bottom: 8 })
        ForEach(this.hosts, (h: HostItem, i: number) => {
          Row({ space: 8 }) {
            Circle().width(7).height(7).fill(i === this.activeIdx ? GREEN : this.c('border'))
            Column({ space: 1 }) {
              Text(h.name).fontSize(13).fontColor(this.c('fg')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(h.url).fontSize(9).fontColor(this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            if (i === this.activeIdx) { Text('使用中').fontSize(10).fontColor(GREEN); }
          }.width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .onClick(() => this.applyHost(i))
        }, (h: HostItem, i: number) => 'hp' + i + h.url)
        Row() {
          Text('在 Settings → Computers 里添加/删除电脑').fontSize(10).fontColor(this.c('muted'))
        }.width('100%').padding({ left: 16, right: 16, top: 8, bottom: 16 })
      }
      .width('86%').backgroundColor(this.c('panel')).borderRadius(14).border({ width: 1, color: this.c('border') }).padding({ top: 4, bottom: 4 })
    }
    .width('100%').height('100%').backgroundColor('#00000066').justifyContent(FlexAlign.Center)
    .onClick(() => this.hostPanel = false)
  }

  // 新增/编辑电脑：点「＋ 新增」或「编辑」才弹出
  @Builder HostDialog() {
    Column() {
      Column({ space: 8 }) {
        Text(this.hostDlgIdx >= 0 ? '编辑电脑' : '新增电脑')
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.c('fg')).width('100%')
        TextInput({ text: this.newName, placeholder: '名称（例：Work Mac）' })
          .height(40).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph')).backgroundColor('#00000000')
          .border({ width: { bottom: 1 }, color: this.c('border') })
          .onChange((v: string) => this.newName = v)
        TextInput({ text: this.newUrl, placeholder: '地址 ws://<tailnet-ip>:8731/ws' })
          .height(40).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph')).backgroundColor('#00000000')
          .border({ width: { bottom: 1 }, color: this.c('border') })
          .onChange((v: string) => this.newUrl = v)
        TextInput({ text: this.newToken, placeholder: 'Token（那台电脑上的 token 文件）' })
          .height(40).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph')).backgroundColor('#00000000')
          .border({ width: { bottom: 1 }, color: this.c('border') })
          .onChange((v: string) => this.newToken = v)
        Row({ space: 20 }) {
          Blank()
          Text('取消').fontSize(13).fontColor(this.c('muted')).onClick(() => this.hostDlgOpen = false)
          Text('保存').fontSize(13).fontColor(this.c('accent')).onClick(() => this.saveHostDlg())
        }.width('100%').padding({ top: 12 })
      }
      .width('86%').backgroundColor(this.c('panel')).borderRadius(14).border({ width: 1, color: this.c('border') }).padding(16)
    }
    .width('100%').height('100%').backgroundColor('#00000066').justifyContent(FlexAlign.Center)
    .onClick(() => this.hostDlgOpen = false)
  }

  // 新增机器（SSH 目标）用同一个弹框形态
  @Builder MachineDialog() {
    Column() {
      Column({ space: 8 }) {
        Text(this.machDlgOld.length > 0 ? '编辑机器' : '新增机器').fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.c('fg')).width('100%')
        TextInput({ text: this.newMachine, placeholder: 'user@host（SSH 目标）或名字' })
          .height(40).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph')).backgroundColor('#00000000')
          .border({ width: { bottom: 1 }, color: this.c('border') })
          .onChange((v: string) => this.newMachine = v)
        Row({ space: 20 }) {
          Blank()
          Text('取消').fontSize(13).fontColor(this.c('muted')).onClick(() => this.machDlgOpen = false)
          Text('保存').fontSize(13).fontColor(this.c('accent')).onClick(() => this.saveMachDlg())
        }.width('100%').padding({ top: 12 })
      }
      .width('86%').backgroundColor(this.c('panel')).borderRadius(14).border({ width: 1, color: this.c('border') }).padding(16)
    }
    .width('100%').height('100%').backgroundColor('#00000066').justifyContent(FlexAlign.Center)
    .onClick(() => this.machDlgOpen = false)
  }

  // 新增 / 重命名工作区（spaces 归属某台电脑，标题里写明）
  // 新建会话：Shell / Claude / Codex
  @Builder QuickDialog() {
    Column() {
      Column({ space: 6 }) {
        Text('快捷输入').fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.c('fg')).width('100%')
        Text('点一条填进输入框，可再补参数后点 ↑ 发送').fontSize(10).fontColor(this.c('muted')).width('100%')
        ForEach(QUICK_CMDS, (q: QuickCmd) => { this.QuickRow(q) }, (q: QuickCmd) => q.cmd)
        Row() {
          Blank()
          Text('取消').fontSize(13).fontColor(this.c('muted')).onClick(() => this.quickDlgOpen = false)
        }.width('100%').padding({ top: 8 })
      }
      .width('86%').backgroundColor(this.c('panel')).borderRadius(14).border({ width: 1, color: this.c('border') }).padding(16)
    }
    .width('100%').height('100%').backgroundColor('#00000066').justifyContent(FlexAlign.Center)
    .onClick(() => this.quickDlgOpen = false)
  }

  @Builder QuickRow(q: QuickCmd) {
    Row({ space: 10 }) {
      Text(q.cmd).fontFamily('JBMono, NerdSymbols').fontSize(12).fontColor(this.c('fg')).width(100)
      Text(q.label).fontSize(11).fontColor(this.c('muted')).layoutWeight(1)
    }
    .width('100%').height(36).padding({ left: 10, right: 10 }).borderRadius(8).backgroundColor(this.c('key'))
    .onClick(() => { this.input = q.cmd; this.quickDlgOpen = false; })
  }

  @Builder NewAgentDialog() {
    Column() {
      Column({ space: 6 }) {
        Text('新建会话').fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.c('fg')).width('100%')
        Text('起始目录跟随当前终端').fontSize(10).fontColor(this.c('muted')).width('100%')
        this.NewAgentRow('Shell', '登录 shell', '#98c379', 'shell')
        this.NewAgentRow('Claude', 'claude（当前目录）', '#e5c07b', 'claude')
        this.NewAgentRow('Codex', 'codex（当前目录）', '#61afef', 'codex')
        Row({ space: 20 }) {
          Blank()
          Text('取消').fontSize(13).fontColor(this.c('muted')).onClick(() => this.newDlgOpen = false)
        }.width('100%').padding({ top: 8 })
      }
      .width('86%').backgroundColor(this.c('panel')).borderRadius(14).border({ width: 1, color: this.c('border') }).padding(16)
    }
    .width('100%').height('100%').backgroundColor('#00000066').justifyContent(FlexAlign.Center)
    .onClick(() => this.newDlgOpen = false)
  }

  @Builder NewAgentRow(label: string, hint: string, color: string, kind: string) {
    Row({ space: 10 }) {
      Text(label.substring(0, 1)).fontSize(12).fontWeight(FontWeight.Bold).fontColor('#14161a')
        .width(24).height(24).textAlign(TextAlign.Center).borderRadius(6).backgroundColor(color)
      Column({ space: 1 }) {
        Text(label).fontSize(13).fontColor(this.c('fg'))
        Text(hint).fontSize(9).fontColor(this.c('muted'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }
    .width('100%').height(44).padding({ left: 8, right: 8 }).borderRadius(8).backgroundColor(this.c('key'))
    .onClick(() => this.newAgent(kind))
  }

  @Builder SpaceDialog() {
    Column() {
      Column({ space: 8 }) {
        Text(this.spaceDlgMode === 'rename' ? '重命名工作区' : ('在 ' + this.spaceDlgMachine + ' 上新增工作区'))
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.c('fg')).width('100%')
        TextInput({ text: this.spaceDlgName, placeholder: '名字（例：Beta）' })
          .height(40).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph')).backgroundColor('#00000000')
          .border({ width: { bottom: 1 }, color: this.c('border') })
          .onChange((v: string) => this.spaceDlgName = v)
        if (this.spaceDlgMode === 'new') {
          TextInput({ text: this.spaceDlgFolder, placeholder: '起始目录（可空，默认家目录）' })
            .height(40).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph')).backgroundColor('#00000000')
            .border({ width: { bottom: 1 }, color: this.c('border') })
            .onChange((v: string) => this.spaceDlgFolder = v)
        }
        Row({ space: 20 }) {
          Blank()
          Text('取消').fontSize(13).fontColor(this.c('muted')).onClick(() => this.spaceDlgOpen = false)
          Text('保存').fontSize(13).fontColor(this.c('accent')).onClick(() => this.saveSpaceDlg())
        }.width('100%').padding({ top: 12 })
      }
      .width('86%').backgroundColor(this.c('panel')).borderRadius(14).border({ width: 1, color: this.c('border') }).padding(16)
    }
    .width('100%').height('100%').backgroundColor('#00000066').justifyContent(FlexAlign.Center)
    .onClick(() => this.spaceDlgOpen = false)
  }

  // 主题色块：底用该主题的 bg，点用 accent，选中有描边
  @Builder ThemeSwatch(t: ThemeDef) {
    Column({ space: 3 }) {
      Circle().width(7).height(7).fill(t.accent)
      Text(t.name).fontSize(8).fontColor(t.fg).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1).height(36).justifyContent(FlexAlign.Center).borderRadius(6)
    .backgroundColor(t.bg)
    .border({ width: this.themeId === t.id ? 2 : 1, color: this.themeId === t.id ? t.accent : t.border })
    .onClick(() => { AppStorage.setOrCreate('themeId', t.id); this.savePrefs(); })
  }

  @Builder SettingsPanel() {
    Column() {
      Scroll(this.settingsScroller) {
        Column({ space: 12 }) {
          // 占位：这台机器上 @Builder 根容器的第一个子节点会被吞掉（标题条会消失），拿 0 高占位顶掉
          Column().width('100%').height(0)
          Row() {
            Text('Settings').fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.c('fg'))
            Blank()
            Text('Done').fontSize(14).fontColor(this.c('accent')).onClick(() => this.settingsOpen = false)
          }.width('100%').height(40).padding({ top: 6 })

          // ── Computers：列表 + 编辑/新增（新增/编辑走弹框） ──
          Row() {
            Text('Computers').fontSize(10).fontColor(this.c('muted'))
            Blank()
            Text(this.hostsEdit ? '完成' : '编辑').fontSize(11).fontColor(this.c('accent'))
              .padding({ left: 10 }).onClick(() => this.hostsEdit = !this.hostsEdit)
            Text('＋ 新增').fontSize(11).fontColor(this.c('accent'))
              .padding({ left: 14 }).onClick(() => this.openHostDlg(-1))
          }.width('100%').padding({ top: 2 })
          // 每台电脑 = 一行电脑 + 它自己的 machines（只缓存、不跨机器混）
          ForEach(this.hosts, (h: HostItem, i: number) => {
            Column({ space: 2 }) {
              Row({ space: 8 }) {
                Circle().width(7).height(7).fill(i === this.activeIdx ? GREEN : this.c('border'))
                Column({ space: 1 }) {
                  Text(h.name).fontSize(13).fontColor(this.c('fg')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(h.url).fontSize(9).fontColor(this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                if (this.hostsEdit) {
                  Text('编辑').fontSize(11).fontColor(this.c('accent')).onClick(() => this.openHostDlg(i))
                  Text('×').fontSize(14).fontColor(RED).padding({ left: 12 }).onClick(() => this.removeHost(i))
                } else if (i === this.activeIdx) {
                  Text('使用中').fontSize(10).fontColor(GREEN)
                } else {
                  Text('切换').fontSize(11).fontColor(this.c('accent')).onClick(() => this.applyHost(i))
                }
                if (!this.hostsEdit) {
                  Text('＋ 空间').fontSize(10).fontColor(this.c('accent')).padding({ left: 12 })
                    .onClick(() => this.addSpaceFor(i))
                }
              }.width('100%').padding({ top: 7, bottom: 3 })

              // 这台电脑的 machines（只能从连上的 core 读；别的电脑显示上次缓存）
              Row() {
                Text('Machines').fontSize(9).fontColor(this.c('muted'))
                Blank()
                Text(this.machEdit && i === this.activeIdx ? '完成' : '编辑').fontSize(10).fontColor(this.c('accent'))
                  .padding({ left: 10 }).onClick(() => this.editMachinesFor(i))
                Text('＋ 新增').fontSize(10).fontColor(this.c('accent'))
                  .padding({ left: 12 }).onClick(() => this.addMachineFor(i))
              }.width('100%').padding({ left: 15, top: 2, bottom: 1 })

              if (this.machinesOf(h.url).length === 0) {
                Text(i === this.activeIdx ? '没有机器' : '连上后自动读取').fontSize(9).fontColor(this.c('muted'))
                  .width('100%').padding({ left: 15, top: 1, bottom: 3 })
              } else {
                ForEach(this.machinesOf(h.url), (nm: string, k: number) => {
                  Row() {
                    Text('·').fontSize(10).fontColor(this.c('muted')).padding({ right: 6 })
                    Text(nm).fontSize(11).fontColor(this.c('fg'))
                    Blank()
                    if (i === this.activeIdx && this.machEdit) {
                      Text('编辑').fontSize(10).fontColor(this.c('accent')).onClick(() => this.openMachDlg(nm))
                      Text('×').fontSize(13).fontColor(RED).padding({ left: 10 }).onClick(() => this.removeMachine(nm))
                    } else {
                      Text(i === this.activeIdx ? this.machineState(nm) : '').fontSize(9).fontColor(this.c('muted'))
                    }
                  }.width('100%').padding({ left: 15, top: 3, bottom: 3 })
                }, (nm: string, k: number) => 'hm' + i + '_' + nm)
              }
            }.width('100%').padding({ bottom: 8 })
          }, (h: HostItem, i: number) => 'hc' + i + h.url)

          Divider().color(this.c('border')).margin({ top: 8, bottom: 4 })
          Text('Look').fontSize(10).fontColor(this.c('muted')).width('100%')
          Row() {
            Text('Theme').fontSize(12).fontColor(this.c('fg'))
            Blank()
            Text(this.themeName()).fontSize(12).fontColor(this.c('muted'))
          }.width('100%').padding({ top: 6, bottom: 4 })
          Row({ space: 6 }) {
            ForEach(THEMES.slice(0, 4), (t: ThemeDef) => { this.ThemeSwatch(t) }, (t: ThemeDef) => 'th' + t.id)
          }.width('100%')
          Row({ space: 6 }) {
            ForEach(THEMES.slice(4, 8), (t: ThemeDef) => { this.ThemeSwatch(t) }, (t: ThemeDef) => 'th' + t.id)
          }.width('100%').padding({ top: 6 })
          Row() {
            Text('Font size').fontSize(12).fontColor(this.c('fg'))
            Blank()
            Text(String(this.fontSize)).fontSize(12).fontColor(this.c('muted'))
          }.width('100%').padding({ top: 6, bottom: 2 })
          Slider({ value: this.fontSize, min: 10, max: 18, step: 1 })
            .width('100%').onChange((v: number) => { this.fontSize = Math.round(v); setTimeout(() => this.syncDims(), 600); })

          Divider().color(this.c('border')).margin({ top: 8, bottom: 4 })
          Row() {
            Text('Sounds').fontSize(12).fontColor(this.c('fg'))
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.soundsOn }).onChange((b: boolean) => this.soundsOn = b)
          }.width('100%').padding({ top: 6, bottom: 6 })


          Divider().color(this.c('border')).margin({ top: 8, bottom: 4 })
          Row() {
            Text('About').fontSize(10).fontColor(this.c('muted'))
            Blank()
            Text('TermPerch 1.3.1 · ' + this.status).fontSize(10).fontColor(this.c('muted'))
          }.width('100%').padding({ top: 6, bottom: 6 })

        }.width('100%').padding({ left: 18, right: 18, top: 8, bottom: 24 })
      }.width('100%').height('100%').scrollable(ScrollDirection.Vertical).scrollBar(BarState.Off).align(Alignment.Top)
    }.width('100%').height('100%').padding({ top: this.safeTop }).backgroundColor(this.c('bg'))
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row() {        Column() { if (this.sideOpen) { this.Sidebar() } else { this.Rail() } }.width(this.sideOpen ? 150 : 32).height('100%').animation({ duration: 180, curve: Curve.EaseOut })
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Scroll() {
            Row({ space: 6 }) {
              ForEach(this.tabsOf(), (t: TabItem) => { this.TabChip(t) }, (t: TabItem) => 'tb' + (t.tabId ?? ''))
            }
          }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
          Text('＋').fontSize(18).fontColor(this.c('accent')).width(30).height(30).textAlign(TextAlign.Center)
            .borderRadius(6).backgroundColor(this.c('key'))
            .onClick(() => this.openNewDlg())
        }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 1 })

        if (this.attached !== '') {
          Column() { this.TermCard() }.layoutWeight(1).width('100%').padding({ left: 6, right: 6 })
        } else {
          Column({ space: 10 }) {
            Text('选择左侧会话').fontSize(14).fontColor(this.c('muted'))
          }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).backgroundColor(this.c('bg')).borderRadius(10).border({ width: 1, color: this.c('border') })
        }

        // 输入栏：桌面版同款整行（❯ 前缀，Enter 发送）
        Row({ space: 4 }) {
          Text('❯').fontSize(14).fontColor(this.c('muted'))
          TextInput({ placeholder: this.askPlaceholder(), text: this.input })
            .id('askInput')
            .layoutWeight(1).height(34).fontSize(13).fontColor(this.c('fg')).placeholderColor(this.c('ph'))
            .backgroundColor('#00000000')
            .onChange((v: string) => this.input = v)
            .onSubmit(() => this.submit())
          // 发送：一个圆形箭头就够，不占字
          Text('↑').fontSize(15).fontColor(this.input.length > 0 ? this.c('panel') : this.c('muted'))
            .width(26).height(26).textAlign(TextAlign.Center).borderRadius(13)
            .backgroundColor(this.input.length > 0 ? this.c('accent') : this.c('key'))
            .onClick(() => this.submit())
        }
        .width('100%').padding({ left: 14, right: 10 })
        .backgroundColor(this.c('card')).borderRadius(8).border({ width: 1, color: this.c('border') })

        // 会话名 + 模式（auto mode on）：留在聊天区一侧，不参与下面那块黑色控制区
        Row() {
          Text(this.statusLine()).fontSize(10).fontColor(this.c('muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          Text(this.modeText()).fontSize(10).fontColor(this.c('muted')).maxLines(1)
        }.width('100%').padding({ left: 14, right: 14, top: 2, bottom: 2 }).onClick(() => this.retryNow())

        // 快捷方式及以下：通栏分隔线 + 与左侧同色的黑底（this.c('panel')）
        Column({ space: 2 }) {

        // 快捷键两行四列：全部放得下（横排时 "/" 会被挤出屏幕）
        Column({ space: 4 }) {
          Row({ space: this.sideOpen ? 3 : 2 }) {
            this.keyBtnW('Esc', '\u001b', false)
            this.keyBtnW('^C', '\u0003', true)
            this.keyBtnW('^V', '__paste', false)
            this.keyBtnW('Tab', '\t', false)
            this.keyBtnW('⇧⇥', '\u001b[Z', false)
            this.keyBtnW('⏎', '__submit', true)
          }.width('100%').padding({ left: 8, right: 8 })
          Row({ space: this.sideOpen ? 3 : 2 }) {
            // 左右一组、上下一组：拇指成对按，比"左上下右"顺手
            this.keyBtnW('←', '\u001b[D', false)
            this.keyBtnW('→', '\u001b[C', false)
            this.keyBtnW('↑', '\u001b[A', false)
            this.keyBtnW('↓', '\u001b[B', false)
            this.keyBtnW('换行', '\n', false)
            this.keyBtnW('⌘', '__quick', false)
          }.width('100%').padding({ left: 8, right: 8 })
        }.padding({ top: this.sideOpen ? 2 : 0, bottom: this.sideOpen ? 22 : 0 })

        // 窄边：箭头键下面那片空白利用起来——电脑名+状态（左对齐，和 ← 键同一列），版本号（右下角对齐）
        if (!this.sideOpen) {
          // 电脑名+状态 和 版本号 同一行：左边电脑名（和 ← 键对齐），右边版本号（右下角，避开弧度）
          Row() {
            Text(this.activeHostName()).fontSize(9).fontColor(this.c('muted')).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Circle().width(5).height(5).fill(this.connected ? GREEN : (this.connecting ? this.c('muted') : RED))
              .margin({ left: 5 })
            Blank()
            Text('v1.3.1').fontSize(9).fontColor(this.c('muted'))
          }.width('100%').height(18).padding({ left: 8, right: 44 }).margin({ top: 4 })
        }

        }.width('100%').height(78).padding({ bottom: this.sideOpen ? 0 : 2 }).backgroundColor(this.c('panel'))
        .border({ width: { top: 1, left: 1 }, color: this.c('border') })
        // 窄边时内容贴底（电脑名/版本号那一行要落在最下面），宽边保持居中
        .justifyContent(this.sideOpen ? FlexAlign.Center : FlexAlign.End)
      }.layoutWeight(1).height('100%').backgroundColor(this.c('bg'))
    }.width('100%').height('100%').backgroundColor(this.c('bg')).padding({ top: this.safeTop })
      if (this.quickDlgOpen) { this.QuickDialog() }
      if (this.hostPanel) { this.HostPicker() }
      if (this.settingsOpen) { this.SettingsPanel() }
      if (this.hostDlgOpen) { this.HostDialog() }
      if (this.machDlgOpen) { this.MachineDialog() }
      if (this.spaceDlgOpen) { this.SpaceDialog() }
      if (this.newDlgOpen) { this.NewAgentDialog() }
    }
  }
}


@Component
struct TermRowView {
  @Prop runs: Run[] = [];
  @Prop fontPx: number = 12;
  @Prop cellPx: number = 7;
  @Prop lhVp: number = 17;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);

  private cellOf(ch: string): number {
    const c = ch.codePointAt(0) ?? 32;
    if ((c >= 0x1100 && c <= 0x115f) || (c >= 0x2e80 && c <= 0xa4cf && c !== 0x303f) ||
        (c >= 0xac00 && c <= 0xd7a3) || (c >= 0xf900 && c <= 0xfaff) ||
        (c >= 0xfe10 && c <= 0xfe19) || (c >= 0xfe30 && c <= 0xfe6f) ||
        (c >= 0xff00 && c <= 0xff60) || (c >= 0xffe0 && c <= 0xffe6) ||
        (c >= 0x20000 && c <= 0x3fffd)) return 2;
    return 1;
  }

  private draw(): void {
    const c = this.ctx;
    // 坐标与字号统一按物理像素算（Canvas 的 font 是 px，坐标也是 px）
    const h = this.lhVp;
    c.clearRect(0, 0, 20000, h);
    c.textBaseline = 'top';
    let col = 0;
    for (const run of this.runs) {
      let cells = 0;
      for (let i = 0; i < run.text.length; i++) cells += this.cellOf(run.text.charAt(i));
      if (run.bg.length > 0 && run.bg !== '#21252b') {
        c.fillStyle = run.bg;
        c.fillRect(col * this.cellPx, 0, cells * this.cellPx, h);
      }
      c.fillStyle = run.fg;
      c.font = (run.bold ? 'bold ' : '') + this.fontPx + 'px monospace';
      let x = col * this.cellPx;
      for (let i = 0; i < run.text.length; i++) {
        const ch = run.text.charAt(i);
        if (ch !== ' ') c.fillText(ch, x, 1);
        x += this.cellOf(ch) * this.cellPx;
      }
      col += cells;
    }
  }

  build() {
    Canvas(this.ctx)
      .width('100%')
      .height(this.lhVp)
      .onReady(() => { this.draw(); })
  }
}
