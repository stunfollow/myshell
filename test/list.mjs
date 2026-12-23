// 一次性探针：直连 herdr-core，正确解析帧，dump terminal.list 原始 JSON。
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';

const SOCK = process.env.HC_SOCKET || path.join(os.homedir(), '.local/state/herdr-core/default/default.sock');
const H = 9; // channel u32LE | kind u8 | len u32LE
const DATA = 0;

function enc(ch, kind, p) { const b = Buffer.alloc(H); b.writeUInt32LE(ch, 0); b[4] = kind; b.writeUInt32LE(p.length, 5); return p.length ? Buffer.concat([b, p]) : b; }

const sock = net.createConnection(SOCK);
let framed = false, pre = '', acc = Buffer.alloc(0);

function handleFrame(ch, kind, payload) {
  if (ch !== 0 || kind !== DATA) return;
  let msg; try { msg = JSON.parse(payload.toString('utf8')); } catch { return; }
  if (msg.id === 2) { console.log(JSON.stringify(msg.result ?? msg.error ?? msg, null, 2)); done(); }
}
function pump() {
  while (acc.length >= H) {
    const ch = acc.readUInt32LE(0), kind = acc[4], len = acc.readUInt32LE(5);
    if (acc.length < H + len) return;
    const payload = acc.subarray(H, H + len);
    acc = Buffer.from(acc.subarray(H + len));
    handleFrame(ch, kind, payload);
  }
}
function done() { try { sock.destroy(); } catch {} process.exit(0); }

sock.on('connect', () => sock.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'hello', params: { framed: true } }) + '\n'));
sock.on('data', (c) => {
  if (!framed) {
    pre += c.toString('utf8');
    const nl = pre.indexOf('\n');
    if (nl < 0) return;
    framed = true;
    acc = Buffer.from(pre.slice(nl + 1));
    pump();
    sock.write(enc(0, DATA, Buffer.from(JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'terminal.list', params: { all: true } }))));
  } else {
    acc = Buffer.concat([acc, c]);
    pump();
  }
});
sock.on('error', (e) => { console.error('sock error', e.message); process.exit(1); });
setTimeout(() => { console.error('TIMEOUT no reply'); process.exit(2); }, 8000);
