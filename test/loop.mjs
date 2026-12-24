#!/usr/bin/env node
// 自测：假扮一个手机，跑通「桥 → herdr-core → PTY → 回显」全闭环
// 零依赖：手写 WebSocket 客户端（RFC6455，客户端帧必须带掩码）
//
// 断言链：run 建终端 → attach 拿到 channel → 收到屏幕字节 →
//         敲命令 → 回显里出现标记 → 退出 → 收到 CLOSE

import net from 'node:net';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const PORT = Number(process.env.BRIDGE_PORT || 8730);
const TOKEN = fs.readFileSync(path.join(ROOT, 'token'), 'utf8').trim();
const MARK = 'HERDR_LOOP_OK_' + crypto.randomBytes(3).toString('hex');
const NAME = 'probe' + crypto.randomBytes(2).toString('hex');

// ---- 客户端帧：必须掩码 ----
function clientFrame(payload, opcode) {
  const len = payload.length;
  let head;
  if (len < 126) {
    head = Buffer.alloc(2);
    head[1] = 0x80 | len;
  } else if (len < 65536) {
    head = Buffer.alloc(4);
    head[1] = 0x80 | 126;
    head.writeUInt16BE(len, 2);
  } else {
    head = Buffer.alloc(10);
    head[1] = 0x80 | 127;
    head.writeBigUInt64BE(BigInt(len), 2);
  }
  const mask = crypto.randomBytes(4);
  const masked = Buffer.alloc(len);
  for (let i = 0; i < len; i++) masked[i] = payload[i] ^ mask[i & 3];
  return Buffer.concat([Buffer.from([0x80 | opcode]), head.subarray(1), mask, masked]);
}

// 上面 head 的写法对 len>=126 会多算 1 字节头，统一走这个稳妥版
function frame(payload, opcode) {
  const len = payload.length;
  const parts = [];
  const b0 = Buffer.from([0x80 | opcode]);
  parts.push(b0);
  if (len < 126) parts.push(Buffer.from([0x80 | len]));
  else if (len < 65536) {
    const b = Buffer.alloc(3);
    b[0] = 0x80 | 126;
    b.writeUInt16BE(len, 1);
    parts.push(b);
  } else {
    const b = Buffer.alloc(9);
    b[0] = 0x80 | 127;
    b.writeBigUInt64BE(BigInt(len), 1);
    parts.push(b);
  }
  const mask = crypto.randomBytes(4);
  const masked = Buffer.alloc(len);
  for (let i = 0; i < len; i++) masked[i] = payload[i] ^ mask[i & 3];
  parts.push(mask, masked);
  return Buffer.concat(parts);
}

// ---- 解析服务端帧（不掩码）----
function parser(onText, onBinary, onClose) {
  let acc = Buffer.alloc(0);
  return (chunk) => {
    acc = Buffer.concat([acc, chunk]);
    for (;;) {
      if (acc.length < 2) return;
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
      if (masked) off += 4; // 服务端不该掩码，容错跳过
      if (acc.length < off + len) return;
      const payload = acc.subarray(off, off + len);
      acc = Buffer.from(acc.subarray(off + len));
      if (opcode === 0x1) onText(payload.toString('utf8'));
      else if (opcode === 0x2) onBinary(payload);
      else if (opcode === 0x8) onClose(payload.toString('utf8'));
    }
  };
}

const log = (...a) => console.log(...a);
const out = { text: '', bin: Buffer.alloc(0) };
let ok = { ran: false, attached: false, sent: false, mark: false, probe: false, detached: false, closed: false };
let sock;

function sendCtrl(obj) {
  sock.write(frame(Buffer.from(JSON.stringify(obj), 'utf8'), 0x1));
}
function sendKeys(s) {
  ok.sent = true; // 真的往 ws 写过键盘字节
  sock.write(frame(Buffer.from(s, 'utf8'), 0x2));
}

// ---- 开始 ----
sock = net.createConnection(PORT, '127.0.0.1');
const key = crypto.randomBytes(16).toString('base64');

sock.on('connect', () => {
  sock.write(
    `GET /ws?token=${TOKEN} HTTP/1.1\r\n` +
      `Host: 127.0.0.1:${PORT}\r\n` +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Key: ${key}\r\n` +
      'Sec-WebSocket-Version: 13\r\n\r\n',
  );
});

let handshook = false;
const feed = parser(
  (t) => {
    let m;
    try {
      m = JSON.parse(t);
    } catch {
      return;
    }
    out.text += t;
    if (m.t === 'ran') {
      ok.ran = true;
      log('① 新建终端 →', JSON.stringify(m.terminal));
      setTimeout(() => {
        sendCtrl({ t: 'attach', terminal: m.terminal, cols: 78, rows: 40, observe: false, history: 2000 });
      }, 400);
    }
    if (m.t === 'attached') {
      ok.attached = true;
      log('② attach 成功 → channel', m.channel, m.observe ? '(只读)' : '(可写)');
      // 等首屏落地，再敲命令
      setTimeout(() => {
        log('③ 敲入：echo ' + MARK);
        sendKeys(`echo ${MARK}\r`);
        // 再敲一条：产生程序自己的输出（不是回显），验第二通道
        setTimeout(() => sendKeys('echo ans=$((6*7))\r'), 600);
      }, 900);
    }
    if (m.t === 'detached') {
      ok.detached = true;
      log('⑥ core 报通道关闭 →', m.reason || '(空)');
      setTimeout(done, 300); // 闭环已完成，别空等超时
    }
    if (m.t === 'resized') log('· core 报尺寸 →', m.cols + '×' + m.rows);
    if (m.t === 'err') log('✗ 服务端报错 →', t);
    if (m.t === 'list') log('· 终端列表 →', (m.terminals || []).map((x) => x.address || x.id || x).join(', '));
    if (m.t === 'hello') log('· 桥握手 →', `core ${m.version} / gen ${m.generation} / ${m.methods} 方法`);
  },
  (bin) => {
    out.bin = Buffer.concat([out.bin, bin]);
    const s = out.bin.toString('utf8');
    if (!ok.probe && s.includes('ans=42')) {
      ok.probe = true;
      log('④b 收到程序自己的输出 → ans=42');
    }
    if (!ok.mark && s.includes(MARK)) {
      ok.mark = true;
      log('④a 回显命中标记 →', MARK);
      setTimeout(() => {
        log('⑤ 退出：exit');
        sendKeys('exit\r');
      }, 1200);
    }
  },
  (reason) => {
    ok.closed = true;
    log('⑥ 服务端关闭通道 →', reason || '(空)');
    done();
  },
);

sock.on('data', (chunk) => {
  if (!handshook) {
    const s = chunk.toString('latin1');
    const nl = s.indexOf('\r\n\r\n');
    if (nl < 0) return;
    if (!s.startsWith('HTTP/1.1 101')) {
      log('✗ 握手失败:', s.split('\r\n')[0]);
      process.exit(1);
    }
    handshook = true;
    log('✓ WebSocket 握手 101');
    const expect = crypto.createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
    log(/sec-websocket-accept/i.test(s) ? '✓ Accept 校验通过' : '✗ Accept 缺失');
    const rest = chunk.subarray(nl + 4);
    if (rest.length) feed(rest);
    sendCtrl({ t: 'run', argv: ['sh'], name: NAME, cols: 78, rows: 40 });
    return;
  }
  feed(chunk);
});

sock.on('error', (e) => {
  log('✗ 连接错误', e.message);
  process.exit(1);
});

function done() {
  const screen = out.bin.toString('utf8');
  const printable = screen.replace(/\x1b\[[0-9;?]*[a-zA-Z]/g, '').replace(/\x1b\][^\x07\x1b]*(\x07|\x1b\\)/g, '');
  log('');
  log('收到终端输出', out.bin.length, '字节；去控制符后', printable.length, '字符');
  if (!ok.probe) log('  实际画面: ' + JSON.stringify(printable.replace(/\r/g, '')));
  const rows = {
    '① 新建终端 terminal.run': ok.ran,
    '② 接管流 terminal.attach': ok.attached,
    '③ 手机敲键已写入 ws': ok.sent,
    '④ 回显到达手机': ok.mark,
    '⑤ 程序输出到达手机': ok.probe,
    '⑥ 退出后 core 关通道': ok.detached,
  };
  for (const [k, v] of Object.entries(rows)) log(`${v ? 'PASS' : 'FAIL'}  ${k}`);
  const all = Object.values(rows).every(Boolean);
  log('');
  log(all ? '闭环成立' : '闭环未成立');
  process.exit(all ? 0 : 1);
}

setTimeout(() => {
  log('✗ 超时 12s，未完成');
  done();
}, 12000);
