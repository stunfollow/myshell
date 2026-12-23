// 探针：直连 core，attach 某个终端，把原始字节落盘，用来核对 ANSI 颜色。
// 用法: node test/dump.mjs [地址] [秒数] [输出文件]
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import fs from 'node:fs';

const SOCK = process.env.HC_SOCKET || path.join(os.homedir(), '.local/state/herdr-core/default/default.sock');
const H = 9, DATA = 0;
function enc(ch, kind, p) { const b = Buffer.alloc(H); b.writeUInt32LE(ch, 0); b[4] = kind; b.writeUInt32LE(p.length, 5); return p.length ? Buffer.concat([b, p]) : b; }

const want = process.argv[2] || '';
const secs = Number(process.argv[3] || 8);
const outFile = process.argv[4] || '/tmp/herdr-dump.bin';

const sock = net.createConnection(SOCK);
let framed = false, pre = '', acc = Buffer.alloc(0), ch = null, total = 0;
const out = [];

function rpc(id, method, params) {
  sock.write(enc(0, DATA, Buffer.from(JSON.stringify({ jsonrpc: '2.0', id, method, params: params ?? {} }))));
}
function pump() {
  while (acc.length >= H) {
    const c = acc.readUInt32LE(0), kind = acc[4], len = acc.readUInt32LE(5);
    if (acc.length < H + len) return;
    const payload = Buffer.from(acc.subarray(H, H + len));
    acc = Buffer.from(acc.subarray(H + len));
    if (c === 0 && kind === DATA) {
      let msg; try { msg = JSON.parse(payload.toString('utf8')); } catch { continue; }
      if (msg.id === 2) {
        const terms = msg.result?.terminals || [];
        const live = terms.filter(t => t.status?.state !== 'exited');
        console.log(live.map(t => `${t.address}\t${t.status?.state || '?'}\t${t.labels?.where || ''}\t${t.title || ''}`).join('\n'));
        let pick = live.find(t => t.address === want) || live.find(t => (t.title || '').includes(want)) ||
                   live.find(t => t.status?.state === 'working') || live[0];
        if (!pick) { console.error('no terminal'); process.exit(1); }
        console.log('attach ->', pick.address, pick.title);
        rpc(3, 'terminal.attach', { terminal: pick.address, cols: pick.cols, rows: pick.rows, observe: true, history: 3000, display: {}, caller: 'dump' });
      } else if (msg.id === 3) {
        ch = msg.result?.channel;
        console.log('channel', ch, 'resize_notifications', msg.result?.resize_notifications);
      }
    } else if (ch != null && c === ch && kind === DATA) {
      out.push(payload); total += payload.length;
      sock.write(enc(ch, 1, (() => { const b = Buffer.alloc(4); b.writeUInt32LE(payload.length); return b; })()));
    }
  }
}

sock.on('connect', () => sock.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'hello', params: { framed: true } }) + '\n'));
sock.on('data', (c) => {
  if (!framed) {
    pre += c.toString('utf8');
    const nl = pre.indexOf('\n');
    if (nl < 0) return;
    framed = true;
    acc = Buffer.from(pre.slice(nl + 1));
    pump();
    rpc(2, 'terminal.list', { all: true });
  } else { acc = Buffer.concat([acc, c]); pump(); }
});
sock.on('error', (e) => { console.error('sock error', e.message); process.exit(1); });
setTimeout(() => {
  fs.writeFileSync(outFile, Buffer.concat(out));
  console.log(`wrote ${outFile} bytes=${total}`);
  try { if (ch != null) sock.write(enc(ch, 2, Buffer.alloc(0))); } catch {}
  process.exit(0);
}, secs * 1000);
