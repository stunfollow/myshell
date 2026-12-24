#!/usr/bin/env node
// herdr 手机版桥（最小闭环）
// 手机浏览器 --WebSocket--> 本桥 --Unix socket / 9字节帧协议--> herdr-core
//
// 零依赖：手写 RFC6455 + 兼容 herdr-core 的 9 字节帧协议（协议定义见 crates/herdr-core/src/wire.rs，未拷贝其源码）
// 边界：不改 herdr 一行代码；只绑本机，手机走 Tailscale 访问；带 token 鉴权
//
// 手机→桥  文本帧 = JSON 控制；二进制帧 = 键盘字节
// 桥→手机  文本帧 = JSON 状态；二进制帧 = 终端输出字节

import http from 'node:http';
import net from 'node:net';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import os from 'node:os';
import { fileURLToPath } from 'node:url';
import xtermPkg from '@xterm/headless';
const { Terminal } = xtermPkg;

const HERE = path.dirname(fileURLToPath(import.meta.url)); // .../termperch/bridge（用 fileURLToPath：路径含空格/中文也能正确解码）
const ROOT = path.resolve(HERE, '..'); // .../termperch
const WEB = path.join(ROOT, 'web');

// ---- 配置 ----
const PORT = Number(process.env.BRIDGE_PORT || 8730);
const BIND = process.env.BRIDGE_BIND || '127.0.0.1'; // 真机走 Tailscale 时设成 tailnet IP
const TOKEN = (process.env.BRIDGE_TOKEN || fs.readFileSync(path.join(ROOT, 'token'), 'utf8')).trim();
const CORE_SOCK = process.env.HC_SOCKET || path.join(os.homedir(), '.local/state/herdr-core/default/default.sock');

// 手机竖屏的虚拟网格：attach 时定死一次，之后不发 RESIZE
const COLS_DEFAULT = Number(process.env.PHONE_COLS || 78);
const ROWS_DEFAULT = Number(process.env.PHONE_ROWS || 40);

// ---- 帧协议：对齐 wire.rs ----
const HEADER = 9;
const MAX_PAYLOAD = 16 << 20;
const DATA = 0;
const CREDIT = 1; // u32LE：已消费字节，补对端窗口（attach.rs:245）
const CLOSE = 2;
const RESIZE = 3; // u16LE cols + u16LE rows
const FOCUS = 4;
const FACTS = 5;
const AUTO_INPUT = 6;

function encodeFrame(channel, kind, payload) {
  const head = Buffer.alloc(HEADER);
  head.writeUInt32LE(channel >>> 0, 0);
  head.writeUInt8(kind, 4);
  head.writeUInt32LE(payload.length, 5);
  return payload.length ? Buffer.concat([head, payload]) : head;
}
const credit4 = (n) => {
  const b = Buffer.alloc(4);
  b.writeUInt32LE(n >>> 0, 0);
  return b;
};
const size4 = (cols, rows) => {
  const b = Buffer.alloc(4);
  b.writeUInt16LE(cols & 0xffff, 0);
  b.writeUInt16LE(rows & 0xffff, 2);
  return b;
};

// 把 socket 的碎字节攒成整帧
function frameParser(onFrame) {
  let acc = Buffer.alloc(0);
  return (chunk) => {
    acc = Buffer.concat([acc, chunk]);
    while (acc.length >= HEADER) {
      const channel = acc.readUInt32LE(0);
      const kind = acc[4];
      const len = acc.readUInt32LE(5);
      if (len > MAX_PAYLOAD) {
        acc = Buffer.alloc(0);
        return onFrame({ err: 'frame too long' });
      }
      if (acc.length < HEADER + len) return;
      const payload = acc.subarray(HEADER, HEADER + len);
      acc = Buffer.from(acc.subarray(HEADER + len));
      onFrame({ channel, kind, payload });
    }
  };
}

// ---- 一条到 core 的连接 ----
let rpcSeq = 0;
function openCore() {
  return new Promise((resolve, reject) => {
    const sock = net.createConnection(CORE_SOCK);
    let framed = false;
    let pre = '';
    const pending = new Map(); // id → { res, rej, timer }
    const listeners = { stream: null, event: null };
    // core 断开时把所有挂着的 RPC 全部拒掉：之前一直不 settle，调用方会永远 await 住
    const failPending = (err) => {
      for (const [id, p] of pending) { pending.delete(id); clearTimeout(p.timer); try { p.rej(err); } catch {} }
    };

    const onFrame = (f) => {
      if (f.err) return listeners.event?.({ t: 'err', msg: f.err });
      if (f.channel === 0) {
        if (f.kind === CLOSE) return listeners.event?.({ t: 'core-closed', reason: f.payload.toString('utf8') });
        if (f.kind !== DATA) return;
        let msg;
        try {
          msg = JSON.parse(f.payload.toString('utf8'));
        } catch {
          return;
        }
        if (msg.id != null && pending.has(msg.id)) {
          const p = pending.get(msg.id);
          pending.delete(msg.id);
          clearTimeout(p.timer);
          if (msg.error) p.rej(Object.assign(new Error(msg.error.message || 'core error'), msg.error));
          else p.res(msg.result);
        } else if (msg.method) {
          listeners.event?.({ t: 'notify', method: msg.method, params: msg.params });
        }
        return;
      }
      listeners.stream?.(f.channel, f.kind, f.payload);
    };
    const parse = frameParser(onFrame);

    sock.on('error', (e) => { failPending(e || new Error('core 连接错误')); reject(e); });
    sock.on('close', () => failPending(new Error('core 连接已断开')));
    sock.on('connect', () => {
      // 明文握手：一行 JSON-RPC。回完这一行，整条连接切帧模式
      sock.write(JSON.stringify({ jsonrpc: '2.0', id: ++rpcSeq, method: 'hello', params: { framed: true } }) + '\n');
    });
    sock.on('data', (chunk) => {
      if (framed) return parse(chunk);
      pre += chunk.toString('utf8');
      const nl = pre.indexOf('\n');
      if (nl < 0) return;
      const helloLine = pre.slice(0, nl);
      const rest = pre.slice(nl + 1);
      framed = true;
      let hello;
      try {
        hello = JSON.parse(helloLine);
      } catch (e) {
        return reject(e);
      }
      if (hello.error) return reject(Object.assign(new Error(hello.error.message), hello.error));
      resolve({ sock, hello: hello.result, call, onStream, onEvent, close });
      if (rest.length) parse(rest);
    });

    function call(method, params, timeoutMs = 30000) {
      return new Promise((res, rej) => {
        const id = ++rpcSeq;
        const timer = setTimeout(() => {
          if (!pending.has(id)) return;
          pending.delete(id);
          rej(Object.assign(new Error('core rpc 超时：' + method), { kind: 'timeout' }));
        }, timeoutMs);
        pending.set(id, { res, rej, timer });
        try {
          sock.write(encodeFrame(0, DATA, Buffer.from(JSON.stringify({ jsonrpc: '2.0', id, method, params: params ?? {} }), 'utf8')));
        } catch (e) {
          pending.delete(id); clearTimeout(timer); rej(e);
        }
      });
    }
    function onStream(fn) {
      listeners.stream = fn;
    }
    function onEvent(fn) {
      listeners.event = fn;
    }
    function close() {
      try {
        sock.destroy();
      } catch {}
    }
  });
}

// ---- 手写 WebSocket（RFC6455 最小子集）----
const HIST_CACHE = new Map(); // 终端地址 → { log, pre }：跨连接保留的历史
const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
const MAX_WS_FRAME = 8 * 1024 * 1024; // 客户端单帧上限 8MB（键盘/控制消息远小于这个数）

function wsAccept(key) {
  return crypto.createHash('sha1').update(key + WS_GUID).digest('base64');
}

// 服务端→客户端：不分片、不掩码
function wsFrame(payload, opcode) {
  const len = payload.length;
  let head;
  if (len < 126) {
    head = Buffer.from([0x80 | opcode, len]);
  } else if (len < 65536) {
    head = Buffer.alloc(4);
    head[0] = 0x80 | opcode;
    head[1] = 126;
    head.writeUInt16BE(len, 2);
  } else {
    head = Buffer.alloc(10);
    head[0] = 0x80 | opcode;
    head[1] = 127;
    head.writeBigUInt64BE(BigInt(len), 2);
  }
  return Buffer.concat([head, payload]);
}

// 客户端→服务端：必须带掩码，可能分片
function wsParser(onText, onBinary, onClose, onPing) {
  let acc = Buffer.alloc(0);
  let op = 0;
  let parts = [];
  let partLen = 0;   // 分片消息累计长度：单片有上限，不限制累计照样能撑爆内存
  return (chunk) => {
    acc = Buffer.concat([acc, chunk]);
    for (;;) {
      if (acc.length < 2) return;
      const fin = (acc[0] & 0x80) !== 0;
      const opcode = acc[0] & 0x0f;
      const masked = (acc[1] & 0x80) !== 0;
      let len = acc[1] & 0x7f;
      let off = 2;
      if (len === 126) {
        if (acc.length < 4) return;
        len = acc.readUInt16BE(2);
        off = 4;
      } else if (len === 127) {
        if (acc.length < 10) return;
        len = Number(acc.readBigUInt64BE(2));
        off = 10;
      }
      if (len > MAX_WS_FRAME) return onClose?.('frame too long');   // 客户端帧长上限，别让 acc 无限涨
      if (masked) {
        if (acc.length < off + 4) return;
      }
      if (acc.length < off + (masked ? 4 : 0) + len) return;
      let payload = acc.subarray(off + (masked ? 4 : 0), off + (masked ? 4 : 0) + len);
      if (masked) {
        const mask = acc.subarray(off, off + 4);
        const out = Buffer.alloc(len);
        for (let i = 0; i < len; i++) out[i] = payload[i] ^ mask[i & 3];
        payload = out;
      }
      acc = Buffer.from(acc.subarray(off + (masked ? 4 : 0) + len));

      if (opcode === 0x8) {
        if (len > 125 || !fin) return onClose?.('bad close');
        return onClose?.('client close');
      }
      // ping 必须回 pong！鸿蒙的 WebSocket 会定期发 ping，收不到 pong 就判"链路断了"——
      // 之前这里直接 continue（不回），结果连接每次都在 45-60 秒被客户端拆掉
      if (opcode === 0x9) {
        if (len > 125 || !fin) return onClose?.('bad ping');   // 控制帧必须 ≤125 且不可分片
        try { onPing?.(payload); } catch {}
        continue;
      }
      if (opcode === 0xa) { if (len > 125) return onClose?.('bad pong'); continue; }
      if (opcode >= 0xb) return onClose?.('reserved opcode');   // 0xB-0xF 是保留位
      if (opcode === 0x0) {
        if (parts.length === 0) return onClose?.('orphan continuation');
        partLen += len;
        if (partLen > MAX_WS_FRAME) return onClose?.('fragmented message too long');
        parts.push(payload);
        if (fin) {
          const full = Buffer.concat(parts);
          parts = []; partLen = 0;
          if (op === 0x2) onBinary(full);
          else onText(full.toString('utf8'));
        }
      } else {
        if (!fin) {
          op = opcode; parts = [payload]; partLen = len;   // 开始一个分片消息
        } else if (opcode === 0x2) { onBinary(payload); op = 0; parts = []; partLen = 0; }
        else { onText(payload.toString('utf8')); op = 0; parts = []; partLen = 0; }
      }
    }
  };
}

const log = (...a) => console.log(new Date().toISOString().slice(11,19), ...a);

// 桌面版把 space 颜色存在 herdr-app/shared.json（ansi 索引），这里读出来映射成 hex
const ANSI_HEX = {
  ansi0: '#454c59', ansi1: '#e06c75', ansi2: '#98c379', ansi3: '#e5c07b',
  ansi4: '#61afef', ansi5: '#c678dd', ansi6: '#56b6c2', ansi7: '#abb2bf',
};
let SPACE_COLORS = {};
try {
  const sh = JSON.parse(fs.readFileSync(path.join(os.homedir(), '.config/herdr-app/shared.json'), 'utf8'));
  const sc = sh['space.colors'] || {};
  for (const k of Object.keys(sc)) SPACE_COLORS[k] = ANSI_HEX[sc[k]] || '';
} catch { /* 没有桌面版配置就留空，手机端用默认色 */ }

// ---- HTTP：静态页 + WS 升级 ----
const server = http.createServer((req, res) => {
  // 畸形请求行（例如 `GET http://[ HTTP/1.1`）会让 new URL 抛异常 —— 不接住就是进程级崩溃，谁都能打
  let url;
  try { url = new URL(req.url, 'http://x'); } catch { res.writeHead(400); return res.end('bad request'); }
  log(`http ${req.method} ${url.pathname} from ${req.socket.remoteAddress}:${req.socket.remotePort}`);
  if (url.pathname === '/health') {
    res.writeHead(200, { 'content-type': 'application/json' });
    return res.end(JSON.stringify({ ok: true, port: PORT }));
  }
  let file = url.pathname === '/' ? '/index.html' : url.pathname;
  let full = '';
  try {
    full = path.normalize(path.join(WEB, file));
    if (!full.startsWith(WEB + path.sep) || !fs.statSync(full).isFile()) throw new Error('not a file');
  } catch {
    res.writeHead(404);
    return res.end('not found');
  }
  const type = full.endsWith('.html') ? 'text/html; charset=utf-8' : full.endsWith('.js') ? 'text/javascript; charset=utf-8' : full.endsWith('.css') ? 'text/css; charset=utf-8' : 'application/octet-stream';
  res.writeHead(200, {
    'content-type': type, 'cache-control': 'no-store',
    'x-content-type-options': 'nosniff', 'x-frame-options': 'DENY', 'referrer-policy': 'no-referrer',
  });
  const rstream = fs.createReadStream(full);
  rstream.on('error', () => { try { res.destroy(); } catch {} });
  rstream.pipe(res);
});

server.on('upgrade', (req, socket, head) => {
  // 兜底：处理过程中任何未捕获异常都只关掉这条连接，不能把整个桥进程带走
  upgradeWs(req, socket, head).catch((e) => {
    log('upgrade error: ' + (e && e.message ? e.message : e));
    try { socket.destroy(); } catch {}
  });
});

async function upgradeWs(req, socket, head) {
  // 握手阶段的对端 reset 不能让整个桥崩掉（之前手机重连直接把桥打挂了）
  socket.on('error', () => {});
  let url;
  try { url = new URL(req.url, 'http://x'); } catch {
    try { socket.write('HTTP/1.1 400 Bad Request\r\n\r\n'); } catch {}
    return socket.destroy();
  }
  // 日志只记路径和"带没带 token"，绝不把 token 写进日志文件
  log(`upgrade ${req.socket.remoteAddress}:${req.socket.remotePort} ${url.pathname} token=${url.searchParams.get('token') ? 'ok' : 'none'}`);
  if (TOKEN.length === 0) {   // token 文件为空时不允许任何连接（否则 ?token= 就能进）
    log('拒绝连接：token 未配置');
    socket.write('HTTP/1.1 503 Service Unavailable\r\n\r\n');
    return socket.destroy();
  }
  const given = url.searchParams.get('token') || '';
  // 常量时间比较：长度先比，等长再 timingSafeEqual（长度不同时它会抛错，这里兜住）
  let tokOk = false;
  try {
    tokOk = given.length === TOKEN.length && crypto.timingSafeEqual(Buffer.from(given), Buffer.from(TOKEN));
  } catch { tokOk = false; }
  if (!tokOk) {
    socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
    return socket.destroy();
  }
  // 浏览器跨站页面不能借用本站的 token：带了 Origin 的请求，主机名必须与 Host 一致。
  // 只比主机名、不比端口——鸿蒙的 WebSocket 会发 Origin: http://<ip>（不带端口，Host 带端口）。
  const origin = req.headers.origin;
  if (origin) {
    let originHost = '';
    try { originHost = new URL(origin).hostname.toLowerCase(); } catch {}
    const reqHost = String(req.headers.host || '').replace(/:\d+$/, '').toLowerCase();
    if (!originHost || originHost !== reqHost) {
      log(`reject origin=${origin} host=${req.headers.host || ''}`);
      socket.write('HTTP/1.1 403 Forbidden\r\n\r\n');
      return socket.destroy();
    }
  }
  if (req.headers['sec-websocket-key'] == null) return socket.destroy();

  socket.write(
    'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Accept: ${wsAccept(req.headers['sec-websocket-key'])}\r\n\r\n`,
  );
  socket.setNoDelay(true);

  // 连接寿命打点：手机端每隔几十秒掉线一次，先量出"活多久"再判断是谁断的
  const wsOpenAt = Date.now();
  let lastRx = Date.now();
  // 心跳：15 秒一个 ping，45 秒没收到任何字节就判死。
  // 裸 TCP 在 tailnet 掉路径时不会立刻报错，没心跳就会挂着不动（看着"连上了"其实不收数据）
  const pingTimer = setInterval(() => {
    if (socket.destroyed) return;
    try { socket.write(wsFrame(Buffer.alloc(0), 0x9)); } catch {}
    if (Date.now() - lastRx > 45000) {
      log(`ws ping timeout, destroy (alive ${Date.now() - wsOpenAt}ms)`);
      socket.destroy();
    }
  }, 15000);
  socket.on('close', () => {
    clearInterval(pingTimer);
    clearInterval(perfTimer);   // 之前没清：每重连一次就多一个永远在跑的定时器
    log(`ws close dur=${Date.now() - wsOpenAt}ms`);
  });
  socket.on('end', () => log(`ws end dur=${Date.now() - wsOpenAt}ms`));

  let core;
  try {
    core = await openCore();
  } catch (e) {
    socket.write(wsFrame(Buffer.from(JSON.stringify({ t: 'err', msg: `连不上 herdr-core：${e.message}` }), 'utf8'), 0x1));
    return socket.destroy();
  }

  const push = (obj) => {
    if (socket.destroyed) return false;
    // 背压：手机链路慢、TUI 又在刷屏时，写缓冲会一路涨。积压超过 2MB 就先跳过这一帧，
    // 调用方（snapshot）不会更新 lastRowKeys，下一帧自然把这些行补上
    if (socket.writableLength > 2000000) return false;
    socket.write(wsFrame(Buffer.from(JSON.stringify(obj), 'utf8'), 0x1));
    return true;
  };
  const pushBin = (buf) => {
    if (!socket.destroyed) socket.write(wsFrame(buf, 0x2));
  };
  // ---- 真终端模拟：桥里跑 xterm 内核，手机只收"行 + 颜色"，不再自己解析 VT ----
  let term = null;
  let lastRowKeys = [];
  let snapTimer = 0;
  // 手机视图宽度（em）：桥按这个把真终端（可能是 159 列）的行重新折行给手机，
  // 这样 PC 的终端尺寸完全不受手机影响（之前用手机 cols/rows attach 会把共享 PTY 改小）
  let viewEm = 28;
  // Claude Code 这类 TUI 用"滚动区"重绘，xterm 的回滚缓冲抓不到——这里自己记历史：
  // 每次整屏内容相对上一帧整体上移 k 行，就把移出去的那几行进 log
  let histPre = []; // 用 terminal.read 的 stitched 文本拼出的历史（纯文本，无色）
  // 历史折行结果缓存：histPre 只在 fetchHistory 时变，viewEm 变了才需要重排。
  // 之前每次 snapshot 都把整段历史重新折行一遍（上千行），是手机上"反应慢"的大头。
  let histDisp = [];
  let histEm = 0;
  let attachedAddr = '';
  let histBusy = false;
  let lastHistAt = 0;
  let logLines = [];
  let prevRowsArr = [];
  let prevKeysArr = [];
  const MAX_LOG = 4000;
  // 历史跨连接保留：手机网络抖动时会重连（几十秒一次），之前每次重连历史都从零开始记。
  // 按终端地址存在模块级，重连后接着用；最多留 6 个终端，避免长跑吃内存。
  const HIST_CACHE_MAX = 6;

  const PALETTE16 = ['#454c59','#e06c75','#98c379','#e5c07b','#61afef','#c678dd','#56b6c2','#abb2bf',
                     '#767676','#e06c75','#98c379','#e5c07b','#61afef','#c678dd','#56b6c2','#abb2bf'];
  const CUBE = [0, 95, 135, 175, 215, 255];
  const h2 = (v) => (v < 16 ? '0' : '') + v.toString(16);
  const rgbHex = (v) => '#' + h2((v >> 16) & 255) + h2((v >> 8) & 255) + h2(v & 255);
  const ansi256 = (n) => {
    if (!(n >= 0)) return '#abb2bf';
    if (n < 16) return PALETTE16[n];
    if (n >= 232) { const v = 8 + Math.min(n, 255) * 10 - 232 * 10; return '#' + h2(v) + h2(v) + h2(v); }
    const c = n - 16;
    return '#' + h2(CUBE[Math.floor(c / 36) % 6]) + h2(CUBE[Math.floor(c / 6) % 6]) + h2(CUBE[c % 6]);
  };
  const styleOf = (cell) => {
    let fg = '#abb2bf', bg = '#21252b';
    if (cell.isFgRGB()) fg = rgbHex(cell.getFgColor());
    else if (cell.isFgPalette()) fg = ansi256(cell.getFgColor());
    if (cell.isBgRGB()) bg = rgbHex(cell.getBgColor());
    else if (cell.isBgPalette()) bg = ansi256(cell.getBgColor());
    return [fg, bg, cell.isBold() ? 1 : 0];
  };
  const runsOf = (line, cols) => {
    const runs = [];
    let cur = '', cf = '', cb = '', cbold = 0;
    for (let x = 0; x < cols; x++) {
      const cell = line.getCell(x);
      if (!cell) { cur += ' '; continue; }
      if (cell.getWidth() === 0) continue;
      const [fg, bg, bold] = styleOf(cell);
      const ch = cell.getChars() || ' ';
      if (cur && (fg !== cf || bg !== cb || bold !== cbold)) { runs.push([cur, cf, cb, cbold]); cur = ''; }
      cur += ch; cf = fg; cb = bg; cbold = bold;
    }
    if (cur) runs.push([cur, cf, cb, cbold]);
    return runs;
  };
  const rowKey = (runs) => runs.map((r) => r[0] + '\u0001' + r[1] + r[2] + r[3]).join('\u0002');
  const screenRowText = (y) => {
    const r = screenRuns(y);
    return r.map((x) => x[0]).join('').replace(/\s+$/, '');
  };
  const screenRuns = (y) => {
    const buf = term.buffer.active;
    const line = buf.getLine(buf.baseY + y);
    return line ? runsOf(line, term.cols) : [];
  };
  // 整屏对比：找到"上一帧的 i+k 行 == 这一帧的 i 行"的最长连续块。
  // TUI 只在聊天区滚动（顶部/底部是固定 chrome），所以不能用整屏严格位移来判断。
  const captureScroll = () => {
    if (!term) return;
    const rows = [];
    const keys = [];
    for (let y = 0; y < term.rows; y++) { const r = screenRuns(y); rows.push(r); keys.push(rowKey(r)); }
    if (prevKeysArr.length === keys.length) {
      let best = { k: 0, len: 0, start: 0 };
      for (let k = 1; k <= Math.min(20, term.rows - 4); k++) {
        let run = 0, bestLen = 0, runStart = 0, bestStart = 0;
        for (let i = 0; i + k < term.rows; i++) {
          if (prevKeysArr[i + k] === keys[i]) {
            if (run === 0) runStart = i;
            run++;
            if (run > bestLen) { bestLen = run; bestStart = runStart; }
          } else { run = 0; }
        }
        if (bestLen > best.len) best = { k, len: bestLen, start: bestStart };
      }
      if (best.k > 0 && best.len >= 12) {
        let nonEmpty = 0;
        for (let i = best.start; i < best.start + best.len && i < keys.length; i++) if (keys[i].length > 0) nonEmpty++;
        if (nonEmpty >= 3) {
          const block = prevRowsArr.slice(best.start, best.start + best.k);
          const blockKey = block.map(rowKey).join('\u0003');
          const tail = logLines.slice(-block.length);
          const same = tail.length === block.length && tail.map(rowKey).join('\u0003') === blockKey;
          if (block.length > 0 && !same) {
            console.log(`scroll k=${best.k} len=${best.len} start=${best.start} log=${logLines.length}`);
            for (const r of block) logLines.push(r);
            if (logLines.length > MAX_LOG) logLines.splice(0, logLines.length - MAX_LOG);
          }
        }
      }
    }
    prevKeysArr = keys;
    prevRowsArr = rows;
  };
  // 从 core 拿"屏幕以外的历史"：full-screen TUI 用 stitched 方式（core 会自己滚动读取）
  const fetchHistory = async () => {
    if (histBusy || !attachedAddr) return;
    histBusy = true;
    lastHistAt = Date.now();
    try {
      const r = await core.call('terminal.read', { terminal: attachedAddr, lines: 2000 });
      const text = r && typeof r.text === 'string' ? r.text : '';
      if (!text || (r.how === 'screen' && text.length < 200)) return;
      let lines = text.split('\n').map((t) => t.replace(/\s+$/, ''));
      // 去掉与当前屏幕重复的尾部（stitched 文本通常以当前屏幕结尾）
      const screenText = [];
      for (let y = 0; y < term.rows; y++) screenText.push(screenRowText(y));
      let overlap = 0;
      for (let k = Math.min(lines.length, screenText.length); k > 0; k--) {
        let ok = true;
        for (let i = 0; i < k; i++) if (lines[lines.length - k + i] !== screenText[i]) { ok = false; break; }
        if (ok) { overlap = k; break; }
      }
      if (overlap > 0) lines = lines.slice(0, lines.length - overlap);
      while (lines.length && lines[lines.length - 1].length === 0) lines.pop();
      histPre = lines.map((t) => (t.length ? [[t, '#abb2bf', '#21252b', 0]] : []));
      histEm = 0; // 失效，下次 docRows 重排
      snapshot(true);
    } catch (e) { /* 读不到就算了 */ } finally { histBusy = false; }
  };

  // 文档的源行：终端自己有回滚就用终端的，否则用我们自己记的历史 + 当前屏幕
  const srcRows = () => {
    const buf = term.buffer.active;
    // 只有"没有 core stitched 历史"时才用镜像自己的回滚。
    // Claude Code 是全屏 TUI，镜像里几乎没有回滚（baseY 小但内容就是当屏），
    // 之前碰到 baseY>2 就只用镜像，结果 CC 只剩当屏、往上翻没有历史
    if (buf.baseY > 2 && histPre.length === 0) {
      const total = buf.baseY + term.rows;
      const out = [];
      for (let y = 0; y < total; y++) {
        const line = buf.getLine(y);
        out.push(line ? runsOf(line, term.cols) : []);
      }
      return out;
    }
    const all = logLines.concat(prevRowsArr);
    return all.length > 2000 ? all.slice(all.length - 2000) : all;
  };

  const resetTerm = (cols, rows) => {
    try { if (term) term.dispose(); } catch {}
    term = new Terminal({ cols: Math.max(2, cols | 0), rows: Math.max(2, rows | 0), scrollback: 2000, allowProposedApi: true });
    lastRowKeys = [];
    logLines = []; prevRowsArr = []; prevKeysArr = [];
    histPre = []; histDisp = []; histEm = 0;   // 不清会把上一台机器的历史带到新终端
  };
  // 单个单元格占几 em：ASCII 0.6，CJK 1.0（手机端 JetBrains Mono + 系统中文字体）
  const cellEm = (ch) => {
    const c = ch.codePointAt(0) || 0;
    return ((c >= 0x1100 && c <= 0x115f) || (c >= 0x2e80 && c <= 0xa4cf && c !== 0x303f) ||
            (c >= 0xac00 && c <= 0xd7a3) || (c >= 0xf900 && c <= 0xfaff) ||
            (c >= 0xfe30 && c <= 0xfe6f) || (c >= 0xff00 && c <= 0xff60) ||
            (c >= 0xffe0 && c <= 0xffe6) || (c >= 0x20000 && c <= 0x3fffd)) ? 1.0 : 0.6;
  };
  // 去掉行尾空格（背景是默认色的才算空白），避免折行后多出一堆空行
  const trimTail = (runs) => {
    const out = runs.map((r) => r.slice());
    while (out.length) {
      const last = out[out.length - 1];
      last[0] = last[0].replace(/ +$/, '');
      if (last[0].length) break;
      out.pop();
    }
    return out;
  };
  // 一个行里有多少个单元格（用来判断 TUI 这一行是不是自然折行折到行尾）
  const cellCount = (runs) => {
    let n = 0;
    for (const r of runs) for (const ch of r[0]) n += cellEm(ch) >= 1 ? 2 : 1;
    return n;
  };
  const isCJK = (ch) => ch !== undefined && ch !== '' && cellEm(ch) >= 1;
  // 把"自然折行"的行拼回整段：TUI 在 159 列处自动折行的，手机端重新按自己的宽度折，
  // 只有在原文里就有换行（行没写满）的地方才保留硬换行
  // 表格行（含框线字符）不折行：折了就完全看不懂了，让它保持原宽度，手机端横向滚动
  const isTableRow = (runs) => {
    if (!runs || runs.length === 0) return false;
    const t = runs.map((r) => r[0]).join('');
    return /[│┃║┌┬┐├┼┤└┴┘╔╦╗╠╬╣╚╩╝]/.test(t) || /^\s*\|.*\|\s*$/.test(t) || /^\s*\+[-=+]+\+\s*$/.test(t);
  };
  // 页脚（输入框、快捷键提示、warnings、模型行）：手机端只显示到状态栏为止，这些整段不发
  const isFooterText = (t) => {
    if (!t) return true;
    if (t.includes('⚠') || /warnings?/i.test(t) || /f2 to view/i.test(t) || /for agents/i.test(t)) return true;
    if (/for shortcuts/i.test(t) || /shift\+tab/i.test(t)) return true;
    // 不能用 "esc to interrupt" 当页脚：Codex 的消息里经常出现这句
    // （如 "tool call (press esc to interrupt and send immediately)"），会把正文清掉。
    // TUI 自己的模式提示行含 shift+tab，已被上一条覆盖
    if (/Ask .{0,20}to do anything/i.test(t)) return true;
    if (/^[\s·\-←→|0-9]*agents?$/i.test(t)) return true;
    if (t.includes(' · ~') || t.includes('· ~/') || /^~\//.test(t)) return true;
    return false;
  };
  const logicalLines = () => {
    let src = srcRows();
    // 从底部往上找最高的一条页脚行，它之后（含折行残段）全部丢掉
    const from = Math.max(0, src.length - 20);
    let foot = -1;
    for (let y = from; y < src.length; y++) {
      const t = src[y].map((r) => r[0]).join('').trim();
      if (isFooterText(t)) foot = y;
    }
    if (foot >= 0) {
      // 相邻的页脚行（模型行/空行/残段）一起往上吃掉
      while (foot > 0) {
        const t = src[foot - 1].map((r) => r[0]).join('').trim();
        if (!isFooterText(t)) break;
        foot--;
      }
      src = src.slice(0, foot);
    }
    const total = src.length;
    // 右边界不写死成列数：TUI 的正文区可能比终端窄（有内边距），而且用户随时能拖宽窄。
    // 先量一遍当前缓冲里"最长的一行"，用它当正文右边界；折行判断只看行尾离这个边界有多近。
    let edge = 0;
    for (let y = 0; y < total; y++) {
      const n = cellCount(trimTail(src[y]));
      if (n > edge) edge = n;
    }
    const out = [];
    let cur = null;
    for (let y = 0; y < total; y++) {
      const raw = src[y];
      // 断点处原本有没有空格：有 = 词边界（拼回去要补一个空格），没有 = 长词被劈开（不要补）
      const tailSpace = raw.length > 0 && / $/.test(raw[raw.length - 1][0]);
      const runs = trimTail(raw);
      // 用户消息块：Claude 用 #373737，Codex 用 #373733（都是接近中灰的深色底，整行铺满）
      const isUserBg = (bg) => {
        if (!bg || bg.length !== 7) return false;
        const r = parseInt(bg.slice(1, 3), 16), g = parseInt(bg.slice(3, 5), 16), bl = parseInt(bg.slice(5, 7), 16);
        const mx = Math.max(r, g, bl), mn = Math.min(r, g, bl);
        return mx >= 0x2f && mx <= 0x45 && mx - mn <= 12;
      };
      const userRow = runs.length > 0 && isUserBg(runs[0][2]);
      // 行尾离右边界不到 12 格（约一个长单词）就算"TUI 自己折的行"；
      // 边界是从画面里量出来的，所以拖宽拖窄终端都不会判错
      const tableRow = isTableRow(runs);
      // 表格行不参与拼段，也不折行：每行都是独立对齐的
      const soft = !tableRow && runs.length > 0 && edge > 0 && cellCount(runs) >= edge - 12;
      if (cur && (cur.soft || (cur.user && userRow))) {
        const lastRun = cur.runs[cur.runs.length - 1];
        const firstRun = runs[0];
        if (lastRun && firstRun) {
          const a = lastRun[0].slice(-1), b = firstRun[0].charAt(0);
          if (cur.tailSpace && !isCJK(a) && !isCJK(b) && a !== ' ' && b !== ' ') lastRun[0] += ' ';
        }
        for (const r of runs) cur.runs.push(r);
        cur.soft = soft; cur.cells = cellCount(runs); cur.tailSpace = tailSpace;
        if (!soft && !userRow) { out.push(cur.runs); cur = null; }
        continue;
      }
      if (cur) { out.push(cur.runs); }
      cur = { runs: runs.slice(), soft, cells: cellCount(runs), tailSpace, user: userRow };
      if (!soft && !userRow) { out.push(cur.runs); cur = null; }
    }
    if (cur) out.push(cur.runs);
    return out;
  };
  // 按词折行（ASCII 单词不劈开，CJK 逐字断），续行保留原段缩进
  const wrapWord = (runs, em) => {
    const chars = [];
    for (const [text, fg, bg, bold] of runs) for (const ch of text) chars.push({ ch, fg, bg, bold: bold ? 1 : 0, w: cellEm(ch) });
    // 用户消息块：❯ 前缀 + 续行缩进两格，和电脑端排版一致
    let userPrefix = null;
    if (chars.length > 1 && (chars[0].ch === '❯' || chars[0].ch === '›')) {
      const mark = { ch: '❯', fg: chars[0].fg, bg: chars[0].bg, bold: chars[0].bold, w: 0.6 };
      let k = 1;
      while (k < chars.length && chars[k].ch === ' ') k++;
      chars.splice(0, k);
      userPrefix = { mark, bg: runs[0][2], fg: runs[0][1] };
      em = em - 1.2; // ❯ + 空格 或 续行两格缩进，各占 1.2em
    }
    // 段首缩进（空格）当作续行缩进
    let indent = 0;
    while (indent < chars.length && chars[indent].ch === ' ') indent++;
    const indentChars = chars.slice(0, indent);
    const indentW = indentChars.reduce((a, c) => a + c.w, 0);
    const keepIndent = indentW > 0.5 && indentW < em * 0.6;
    const rows = [];
    let cur = [], used = 0;
    const push = (c) => {
      const last = cur[cur.length - 1];
      if (last && last[1] === c.fg && last[2] === c.bg && last[3] === c.bold) last[0] += c.ch;
      else cur.push([c.ch, c.fg, c.bg, c.bold]);
    };
    const newline = () => {
      rows.push(cur);
      cur = [];
      used = 0;
      if (userPrefix) {
        const a = { ch: '\u00a0', fg: userPrefix.fg, bg: userPrefix.bg, bold: 0, w: 0.6 };
        const b = { ch: '\u00a0', fg: userPrefix.fg, bg: userPrefix.bg, bold: 0, w: 0.6 };
        push(a); push(b); used = 1.2;
      } else if (keepIndent) for (const c of indentChars) { push(c); used += c.w; }
    };
    let i = 0;
    while (i < chars.length) {
      // 取下一个"词"：空格串 / 单个 CJK 字 / 一个 ASCII 词
      let j = i, w = 0;
      if (chars[i].ch === ' ') { while (j < chars.length && chars[j].ch === ' ') { w += chars[j].w; j++; } }
      else if (chars[i].w >= 1) { w = chars[i].w; j = i + 1; }
      else { while (j < chars.length && chars[j].ch !== ' ' && chars[j].w < 1) { w += chars[j].w; j++; } }
      if (used > 0 && used + w > em + 0.01 && w <= em) { newline(); if (chars[i].ch === ' ') { i = j; continue; } }
      for (let k = i; k < j; k++) {
        if (used > 0 && used + chars[k].w > em + 0.01) newline();
        push(chars[k]); used += chars[k].w;
      }
      i = j;
    }
    rows.push(cur);
    if (userPrefix) {
      // ❯ + 空格，和电脑端的输入符号一致
      rows[0] = [['❯\u00a0', userPrefix.mark.fg, userPrefix.bg, 0]].concat(rows[0]);
    }
    return rows;
  };
  // 把整个缓冲（含回滚）折成"文档行"，只保留最后 MAX_ROWS 行
  // 整行都是横线（TUI 输入框的上下边框）：截成一行，不参与折行。
  // 之前 159 列的分割线按 28em 折成两三行，手机上看着像"输入框边界断成好几条"
  const isRuleLine = (runs) => {
    const t = runs.map((r) => r[0]).join('').trim();
    return t.length >= 8 && /^[─━═╌╍┄┈┅┉\-_=~⎯]+$/.test(t);
  };
  const ruleRow = (runs, em) => {
    const maxChars = Math.max(8, Math.floor(em / 0.6));
    const first = runs.find((r) => r[0].trim().length > 0) || ['─', '#abb2bf', '', 0];
    const ch = first[0].trim().charAt(0);
    return [[ch.repeat(maxChars), first[1], first[2], first[3]]];
  };
  const docRows = () => {
    if (!term) return [];
    const MAX_ROWS = 1200;
    const logical = logicalLines();
    const out = [];
    for (let i = logical.length - 1; i >= 0 && out.length < MAX_ROWS; i--) {
      const rows = isRuleLine(logical[i]) ? ruleRow(logical[i], viewEm) : (isTableRow(logical[i]) ? [logical[i]] : wrapWord(logical[i], viewEm));
      for (let k = rows.length - 1; k >= 0; k--) out.push(rows[k]);
    }
    if (out.length > MAX_ROWS) out.length = MAX_ROWS;
    if (histEm !== viewEm) {
      const hd = [];
      for (const ln of histPre) {
        const rr = isRuleLine(ln) ? ruleRow(ln, viewEm) : (isTableRow(ln) ? [ln] : wrapWord(ln, viewEm));
        for (const r of rr) hd.push(r);
      }
      histDisp = hd;
      histEm = viewEm;
    }
    // 有 core 的 stitched 历史就优先用它（CC 这类全屏 TUI 镜像里没有回滚）
    const rows = histPre.length > 0 ? histDisp.concat(out.reverse()) : out.reverse();
    return rows.length > MAX_ROWS ? rows.slice(rows.length - MAX_ROWS) : rows;
  };
  // 模式提示（auto mode on / accept edits on …）由桥直接从屏幕尾部识别，手机只管显示
  let lastMode = '';
  // Codex 的底部状态行「模型 强度 · ~/路径 · 标题」：直接从原始屏幕读（没被折行/裁剪），
  // 变化时推给手机，显示在输入框下方
  let lastModel = '';
  const publishModel = () => {
    if (!term) return;
    for (let y = term.rows - 1; y >= Math.max(0, term.rows - 10); y--) {
      const t = screenRowText(y);
      const i = t.indexOf(' · ~');
      if (i <= 0) continue;
      const head = t.slice(0, i).trim();
      if (head.length > 0 && head.length < 60 && head !== lastModel) { lastModel = head; push({ t: 'model', text: head }); }
      return;
    }
    // 找不到不主动清空：Codex 干活时这行会被工作提示顶掉，模型名应该保留上一次的
  };
  const publishMode = () => {
    if (!term) return;
    for (let y = term.rows - 1; y >= Math.max(0, term.rows - 6); y--) {
      const t = screenRowText(y);
      const hi = t.indexOf('(shift+tab');
      if (hi <= 0 || hi > 40) continue;
      const first = t.replace(/^\s+/, '').charAt(0);
      if ('─━⏵▶►'.indexOf(first) < 0 && t.indexOf('⏵') < 0) continue;
      const head = t.slice(0, hi).replace(/^[^A-Za-z0-9\u4e00-\u9fa5]+/, '').trim();
      if (!head || head.length > 30) continue;
      if (head !== lastMode) { lastMode = head; push({ t: 'mode', text: head }); }
      return;
    }
    // 整屏都找不到模式行了：说明用户把 auto mode 关掉了，手机那边要清空（以前是粘性的，一直显示）
    if (lastMode !== '') { lastMode = ''; push({ t: 'mode', text: '' }); }
  };
  // 轻量打点：每 10 秒一行，用来看"慢"到底在桥这边还是手机上
  let perfSnap = 0, perfMs = 0, perfRows = 0;
  const perfTimer = setInterval(() => {
    if (perfSnap > 0) {
      log(`perf snap=${perfSnap} avg=${(perfMs / perfSnap).toFixed(1)}ms rows=${Math.round(perfRows / perfSnap)}`);
      perfSnap = 0; perfMs = 0; perfRows = 0;
    }
  }, 10000);
  let keyAt = 0;
  const snapshot = (force) => {
    if (!term || socket.destroyed) return;
    const tS = Date.now();
    captureScroll();
    publishMode();
    publishModel();
    const rows = docRows();
    if (attachedAddr) {
      HIST_CACHE.set(attachedAddr, { log: logLines, pre: histPre });
      while (HIST_CACHE.size > HIST_CACHE_MAX) {
        const first = HIST_CACHE.keys().next().value;
        if (first === attachedAddr) break;
        HIST_CACHE.delete(first);
      }
    }
    perfSnap++; perfMs += Date.now() - tS; perfRows += rows.length;
    if (force || rows.length < lastRowKeys.length) {
      const keys = rows.map((r) => JSON.stringify(r));
      const ok = push({ t: 'screen', full: true, rows: rows.map((r, i) => ({ i, runs: r })) });
      if (ok) lastRowKeys = keys;
      return;
    }
    const changed = [];
    const keys = new Array(rows.length);
    for (let i = 0; i < rows.length; i++) {
      const k = JSON.stringify(rows[i]);
      keys[i] = k;
      if (k !== lastRowKeys[i]) changed.push({ i, runs: rows[i] });
    }
    if (changed.length && push({ t: 'screen', rows: changed })) {
      // 只有真的发出去了才认账；被背压跳过时保持旧值，下一帧会重新算这几行
      for (const c of changed) lastRowKeys[c.i] = keys[c.i];
      if (keyAt) { log('lat keys→screen ' + (Date.now() - keyAt) + 'ms'); keyAt = 0; }
    }
  };
  // 合并抖动：20ms 内的多次输出只算一帧。原来是 40ms，按住键连打时能明显感到迟滞；
  // 20ms 下桥的 CPU 仍然很低（snapshot 平均 2-5ms），但回显快了一截
  const kick = () => { if (snapTimer) return; snapTimer = setTimeout(() => { snapTimer = 0; snapshot(false); }, 20); };

  // core 断了就让手机也断开，触发手机端自动重连
  core.sock.on('close', () => { push({ t: 'err', msg: 'core 连接已断开' }); socket.destroy(); });
  core.sock.on('error', () => { push({ t: 'err', msg: 'core 连接错误' }); socket.destroy(); });

  let attached = null; // 当前 attach 的 stream channel
  let attaching = false; // attach 请求发出后、拿到 channel 前的窗口期
  const preBuf = []; // 窗口期内 core 回放的历史帧，先接住，拿到 channel 后再补发

  push({
    t: 'hello',
    version: core.hello?.version,
    generation: core.hello?.generation,
    framed: core.hello?.framed,
    methods: (core.hello?.methods || []).length,
  });

  const handleStream = (channel, kind, payload) => {
    if (channel !== attached) return;
    if (kind === DATA) {
      if (term) { term.write(payload); kick(); }
      core.sock.write(encodeFrame(channel, CREDIT, credit4(payload.length)));
    } else if (kind === CLOSE) {
      attached = null;
      push({ t: 'detached', reason: payload?.toString('utf8') || '' });
    } else if (kind === RESIZE && payload.length >= 4) {
      const c = payload.readUInt16LE(0), r = payload.readUInt16LE(2);
      if (term) { term.resize(c, r); kick(); }
      push({ t: 'resized', cols: c, rows: r });
    }
  };

  // 终端输出：转发给手机，并立刻回 CREDIT 补窗口
  core.onStream((channel, kind, payload) => {
    if (attaching) {
      preBuf.push({ channel, kind, payload });
      return;
    }
    handleStream(channel, kind, payload);
  });
  core.onEvent((e) => push(e));

  // Claude Code 的 TUI 不在屏幕上印模型名，只能从它的会话记录里取：
  // ~/.claude/projects/<cwd 转义的 slug>/<session>.jsonl 每条 assistant 消息都有 "model"。
  // 按 cwd 缓存 15 秒，避免每次 list 都读文件
  const modelCache = new Map();
  const claudeModel = (cwd) => {
    if (!cwd) return '';
    const now = Date.now();
    const hit = modelCache.get(cwd);
    if (hit && now - hit.at < 15000) return hit.model;
    let model = '';
    try {
      const base = path.join(os.homedir(), '.claude/projects');
      const slugs = [cwd.replace(/[\/.]/g, '-'), cwd.replace(/\//g, '-')];
      let dir = '';
      for (const sl of slugs) {
        const d = path.join(base, sl);
        try { if (fs.statSync(d).isDirectory()) { dir = d; break; } } catch {}
      }
      if (dir) {
        const files = fs.readdirSync(dir).filter((f) => f.endsWith('.jsonl'))
          .map((f) => { try { return { f, m: fs.statSync(path.join(dir, f)).mtimeMs }; } catch { return null; } })
          .filter(Boolean).sort((a, b) => b.m - a.m);
        if (files.length) {
          const p = path.join(dir, files[0].f);
          const size = fs.statSync(p).size;
          const len = Math.min(size, 200000);
          const buf = Buffer.alloc(len);
          const fd = fs.openSync(p, 'r');
          try { fs.readSync(fd, buf, 0, len, size - len); } finally { fs.closeSync(fd); }
          const ms = [...buf.toString('utf8').matchAll(/"model":"([^"]+)"/g)];
          if (ms.length) model = ms[ms.length - 1][1];
        }
      }
    } catch { /* 读不到就算了 */ }
    const cut = model.lastIndexOf('--');   // 网关前缀 vendor--model → model
    if (cut >= 0) model = model.slice(cut + 2);
    modelCache.set(cwd, { model, at: now });
    return model;
  };

  const list = async () => {
    try {
      const r = await core.call('terminal.list', { all: true });
      // labels.where 形如 "Alpha / 1"，拆成 spaceName / tabName 给手机侧栏用
      const enrich = (t) => {
        const labels = (t && t.labels) || {};
        const where = labels.where || '';
        const parts = where.split(' / ');
        return {
          ...t,
          spaceId: labels['herdr.space'] || '',
          tabId: labels['herdr.tab'] || '',
          spaceName: parts[0] || '',
          tabName: parts[1] || '',
          where,
          spaceColor: SPACE_COLORS[labels['herdr.space']] || '',
          // 谁建的：手机建的工作区带 myshell=1（历史标签名，沿用以免旧会话失效）；电脑版建的没有 → 手机上不许关，避免"一关两边都没"
          owned: labels['myshell'] === '1',
          // 只有 claude-code 需要从会话记录里取模型；codex 的状态行自带（手机端解析）
          model: (t && t.status && t.status.app === 'claude-code') ? claudeModel(t.cwd) : '',
        };
      };
      const terminals = (r?.terminals ?? []).map(enrich);
      let machines = [];
      try {
        const mm = await core.call('machine.list', {});
        machines = mm?.machines ?? mm ?? [];
      } catch { /* 机器列表失败不阻断 */ }
      // 桌面版真正登记的工作区（view.json）；用它过滤掉 core 里残留的孤儿标签空间
      let spaces = [];
      try {
        const v = JSON.parse(fs.readFileSync(path.join(os.homedir(), '.config/herdr-app/view.json'), 'utf8'));
        spaces = Object.keys(v.spaces || {});
      } catch { /* 没有桌面配置就不过滤 */ }
      push({ t: 'list', terminals, machines, spaces });
      // 当前终端空闲时自动把历史补齐（正在跑的时候 core 不让翻页读）
      try {
        const mine = terminals.find((t) => t.address === attachedAddr);
        const ws = (mine && mine.status && mine.status.state) || '';
        if (attached && ws !== 'working' && ws !== 'blocked' && Date.now() - lastHistAt > 30000) fetchHistory();
      } catch {}
    } catch (e) {
      push({ t: 'err', msg: `list 失败：${e.message}`, kind: e.kind });
    }
  };
  await list();

  const feed = wsParser(
    async (text) => {
      let msg;
      try {
        msg = JSON.parse(text);
      } catch {
        return;
      }
      try {
        if (msg.t === 'list') {
          // 量一下 list 的往返：core 的 terminal.list 本身 40-120ms，桥里再拼 JSON 下发。
          // 手机侧 RTT 大了先看这里，能分清是 core 慢还是链路慢
          const tL = Date.now();
          const r = await list();
          const dL = Date.now() - tL;
          if (dL > 80) log('list rpc took ' + dL + 'ms');
          return r;
        }
        if (msg.t === 'run') {
          log('run ' + JSON.stringify(msg.argv || []) + ' cwd=' + (msg.cwd || '-') + ' machine=' + (msg.machine || '-'));
          // 新建终端；msg.machine 指定时在远程机器上开（地址形如 machine/t7）
          const res = await core.call('terminal.run', {
            argv: msg.argv ?? ['sh'],
            name: msg.name ? String(msg.name) : undefined,
            cwd: msg.cwd ? String(msg.cwd) : undefined,
            machine: msg.machine ? String(msg.machine) : undefined,
            labels: msg.labels ?? undefined,
            size: { cols: msg.cols | 0 || COLS_DEFAULT, rows: msg.rows | 0 || ROWS_DEFAULT },
          });
          return push({ t: 'ran', terminal: res?.address ?? res?.terminal ?? res });
        }
        if (msg.t === 'attach') {
          log('attach ' + String(msg.terminal || ''));
          attaching = true; preBuf.length = 0;
          if (msg.view_em > 6) viewEm = Math.min(200, Number(msg.view_em));
          // 用终端自己的尺寸 attach：attach 会改共享 PTY 大小，用手机尺寸会把电脑端顶乱
          let tcols = msg.cols | 0 || 80;
          let trows = msg.rows | 0 || 24;
          try {
            const lr = await core.call('terminal.list', { all: true });
            const want = String(msg.terminal || '');
            const hit = (lr?.terminals ?? []).find((t) => t.address === want);
            if (hit && hit.cols > 0 && hit.rows > 0) { tcols = hit.cols; trows = hit.rows; }
          } catch {}
          resetTerm(tcols, trows);
          let res;
          try {
            res = await core.call('terminal.attach', {
              terminal: String(msg.terminal || ''),
              cols: tcols,
              rows: trows,
              observe: !!msg.observe,
              history: msg.history ?? 2000,
              display: msg.display ?? {},
              caller: 'harmony-phone',
            });
            // 换终端：先把旧 channel 关掉，不然它的流没人消费、也不回 CREDIT
            if (attached != null && attached !== res.channel) {
              try { core.sock.write(encodeFrame(attached, CLOSE, Buffer.alloc(0))); } catch {}
            }
            attached = res.channel;
          attachedAddr = String(msg.terminal || '');
          lastModel = '';
          const hc = HIST_CACHE.get(attachedAddr);
          if (hc) { logLines = hc.log.slice(); histPre = hc.pre.slice(); histEm = 0; }
            push({ t: 'attached', terminal: msg.terminal, channel: res.channel, observe: !!msg.observe, resize_notifications: res.resize_notifications });
          } finally {
            attaching = false;
          }
          // 补发窗口期内 core 已经推过来的历史字节（直接进 xterm）
          for (const f of preBuf) if (f.channel === attached) handleStream(f.channel, f.kind, f.payload);
          preBuf.length = 0;
          setTimeout(() => { snapshot(true); log('attach-snap ' + attachedAddr + ' rows=' + prevRowsArr.length); }, 30);
          setTimeout(() => { fetchHistory(); }, 1200);
          // 空屏兜底：shell 这类不会自己重画的程序，首帧可能错过（attach 前后脚），
          // 400ms 后镜子还是空的，就用 terminal.read 读一次屏幕补上
          setTimeout(async () => {
            try {
              if (!term) return;
              const buf = term.buffer.active;
              let hasText = false;
              for (let y = 0; y < term.rows; y++) {
                const line = buf.getLine(buf.baseY + y);
                if (line && line.translateToString(true).trim().length > 0) { hasText = true; break; }
              }
              if (hasText) { log('repaint-skip ' + attachedAddr + ' (mirror already has text)'); return; }
              const r = await core.call('terminal.read', { terminal: attachedAddr, lines: 400 });
              const txt = r && typeof r.text === 'string' ? r.text.replace(/\s+$/, '') : '';
              if (txt.length === 0) { log('repaint-empty ' + attachedAddr); return; }
              const lines = txt.split('\n').slice(-term.rows);
              term.write('\u001b[H\u001b[2J' + lines.join('\r\n'));
              log('repaint ' + attachedAddr + ' lines=' + lines.length);
              snapshot(true);
            } catch (e) { /* 读不到就算了 */ }
          }, 400);
          return;
        }
        if (msg.t === 'hist') {
          await fetchHistory();
          return;
        }
        if (msg.t === 'stats') {
          return push({ t: 'stats', log: logLines.length, rows: prevRowsArr.length, em: viewEm });
        }
        if (msg.t === 'view') {
          // 手机侧栏宽窄变化：只改折行宽度，不碰终端尺寸
          if (msg.em > 6) viewEm = Math.min(200, Number(msg.em));
          snapshot(true);
          return;
        }
        if (msg.t === 'label') {
          // 改终端 labels（重命名工作区就是改 where）
          const labels = msg.labels ?? (msg.where !== undefined ? { where: String(msg.where) } : {});
          await core.call('terminal.label', { terminal: String(msg.terminal || ''), labels: labels });
          return push({ t: 'labeled', terminal: msg.terminal });
        }
        if (msg.t === 'rm') {
          await core.call('terminal.rm', { terminal: String(msg.terminal || '') });
          return push({ t: 'rmok', terminal: msg.terminal });
        }
        if (msg.t === 'kill') {
          const res = await core.call('terminal.kill', { terminal: String(msg.terminal || '') });
          return push({ t: 'killed', terminal: msg.terminal, ok: true, res });
        }
        if (msg.t === 'machineAdd') {
          const res = await core.call('machine.add', { target: String(msg.target || ''), name: msg.name ? String(msg.name) : undefined });
          return push({ t: 'machineAdded', target: msg.target, res });
        }
        if (msg.t === 'machineRename') {
          try {
            await core.call('machine.rename', { machine: String(msg.machine || ''), new_name: String(msg.name || '') });
          } catch (e) {
            push({ t: 'err', msg: '改名失败：' + (e && e.message ? e.message : e) });
          }
          const mm2 = await core.call('machine.list', {});
          return push({ t: 'machines', machines: mm2?.machines ?? mm2 ?? [] });
        }
        if (msg.t === 'machineRm') {
          const name = String(msg.machine || '');
          try {
            await core.call('machine.rm', { machine: name });
          } catch (e) {
            push({ t: 'err', msg: '移除机器失败：' + (e && e.message ? e.message : e) });
          }
          const mm = await core.call('machine.list', {});
          return push({ t: 'machines', machines: mm?.machines ?? mm ?? [] });
        }
        if (msg.t === 'machineList') {
          const mm = await core.call('machine.list', {});
          return push({ t: 'machines', machines: mm?.machines ?? mm ?? [] });
        }
        if (msg.t === 'detach') {
          if (attached != null) core.sock.write(encodeFrame(attached, CLOSE, Buffer.alloc(0)));
          attached = null;
          attachedAddr = '';
          return push({ t: 'detached', reason: 'client' });
        }
        if (msg.t === 'keys') {
          if (attached == null) return;
          keyAt = Date.now();
          core.sock.write(encodeFrame(attached, DATA, Buffer.from(String(msg.data ?? ''), 'utf8')));
        }
      } catch (e) {
        push({ t: 'err', msg: `${e.message}`, kind: e.kind, hint: e.hint });
      }
    },
    (bin) => {
      // 手机敲的键盘字节 → PTY
      if (attached != null && bin.length) {
        keyAt = Date.now();
        log(`keys ${bin.length}B on ch ${attached}`);
        core.sock.write(encodeFrame(attached, DATA, bin));
      }
    },
    (why) => {
      if (attached != null) { try { core.sock.write(encodeFrame(attached, CLOSE, Buffer.alloc(0))); } catch {} }
      try { if (!socket.destroyed) socket.write(wsFrame(Buffer.alloc(0), 0x8)); } catch {}
      if (why) log('ws close by parser: ' + why);
      core.close();
      socket.destroy();
    },
    // 收到 ping 立刻回 pong（原样回 payload）
    (payload) => { if (!socket.destroyed) socket.write(wsFrame(payload, 0xa)); },
  );

  // 注意：不要提前挂 data 监听——那会让 socket 开始流动，feed 挂上之前到的字节会被丢掉
  socket.on('data', (c) => { lastRx = Date.now(); feed(c); });
  // 和握手同一个包到达的帧字节（Node 的 head 参数）：之前直接丢了，客户端一上来就发消息会解析错位
  if (head && head.length) { lastRx = Date.now(); feed(head); }
  socket.on('close', () => core.close());
  socket.on('error', () => core.close());
}

server.listen(PORT, BIND, () => {
  console.log(`termperch bridge    http://${BIND}:${PORT}`);
  console.log(`core socket         ${CORE_SOCK}`);
  console.log(`token               ${TOKEN.length > 0 ? '已配置' : '未配置（拒绝所有连接）'}`);
});
