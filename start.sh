#!/bin/bash
# 启动桥：一份绑本机（给 USB 反向端口用），一份绑 tailnet（手机无线用）
#   手机无线地址：ws://<tailnet-ip>:8731/ws
#   USB 地址：    hdc rport tcp:8732 tcp:8730  →  ws://127.0.0.1:8732/ws
# 可用环境变量 TAILNET_IP 直接指定 tailnet IP
set -e
umask 077   # token 文件只给属主读
cd "$(dirname "$0")"
[ -f token ] || openssl rand -hex 16 > token
chmod 600 token

# Tailscale IP：macOS App 内置命令或 PATH 里的 tailscale（Linux）都试一下
detect_tailnet_ip() {
  local bin
  if [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then
    bin=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  elif command -v tailscale >/dev/null 2>&1; then
    bin=tailscale
  else
    return 0
  fi
  "$bin" ip -4 2>/dev/null | head -1
}
TAILNET_IP="${TAILNET_IP:-$(detect_tailnet_ip)}"
if [ -z "$TAILNET_IP" ]; then
  echo "拿不到 Tailscale IPv4 地址（未安装/未登录 Tailscale，或不在默认路径）。" >&2
  echo "请先装好并登录 Tailscale，或手动指定：TAILNET_IP=<tailnet-ip> ./start.sh" >&2
  exit 1
fi

# 只停本脚本上次起的两个桥。PID 文件放在仓库内私有目录 .run/（700、不入库），
# 停之前校验命令行确实是 bridge/server.mjs，避免 /tmp 预置文件或 pid 复用误杀别的进程。
RUN_DIR="$(pwd)/.run"
mkdir -p "$RUN_DIR"
chmod 700 "$RUN_DIR"
PID_LOCAL="$RUN_DIR/bridge-8730.pid"
PID_TAILNET="$RUN_DIR/bridge-8731.pid"
stop_pid() {
  [ -f "$1" ] || return 0
  local pid
  pid=$(cat "$1" 2>/dev/null || true)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null \
     && ps -p "$pid" -o command= 2>/dev/null | grep -q 'bridge/server\.mjs'; then
    kill "$pid" 2>/dev/null || true
  fi
  rm -f "$1"
}
stop_pid "$PID_LOCAL"
stop_pid "$PID_TAILNET"
sleep 0.3

nohup node bridge/server.mjs > "$RUN_DIR/bridge-8730.log" 2>&1 &
echo $! > "$PID_LOCAL"
BRIDGE_BIND="$TAILNET_IP" BRIDGE_PORT=8731 nohup node bridge/server.mjs > "$RUN_DIR/bridge-8731.log" 2>&1 &
echo $! > "$PID_TAILNET"
sleep 0.8
echo "本机:   ws://127.0.0.1:8730/ws"
echo "无线:   ws://$TAILNET_IP:8731/ws"
echo "token:  $(pwd)/token （手机 Settings → Connection 里填同一个）"
