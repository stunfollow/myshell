#!/bin/bash
# 启动桥：一份绑本机（给 USB 反向端口用），一份绑 tailnet（手机无线用）
#   手机无线地址：ws://<tailnet-ip>:8731/ws
#   USB 地址：    hdc rport tcp:8732 tcp:8730  →  ws://127.0.0.1:8732/ws
set -e
umask 077   # token 文件只给属主读
cd "$(dirname "$0")"
TAILNET_IP="${TAILNET_IP:-$(/Applications/Tailscale.app/Contents/MacOS/Tailscale ip -4 2>/dev/null | head -1)}"
[ -f token ] || openssl rand -hex 16 > token
chmod 600 token

# 只停本脚本上次起的两个桥（PID 文件记录），不再用 pkill -f 误杀别的目录里同名的 node 进程
PID_LOCAL=/tmp/myshell-bridge-8730.pid
PID_TAILNET=/tmp/myshell-bridge-8731.pid
stop_pid() {
  [ -f "$1" ] || return 0
  local pid
  pid=$(cat "$1" 2>/dev/null || true)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; fi
  rm -f "$1"
}
stop_pid "$PID_LOCAL"
stop_pid "$PID_TAILNET"
sleep 0.3

nohup node bridge/server.mjs > /tmp/bridge8730.log 2>&1 &
echo $! > "$PID_LOCAL"
BRIDGE_BIND="$TAILNET_IP" BRIDGE_PORT=8731 nohup node bridge/server.mjs > /tmp/bridge8731.log 2>&1 &
echo $! > "$PID_TAILNET"
sleep 0.8
echo "本机:   ws://127.0.0.1:8730/ws"
echo "无线:   ws://$TAILNET_IP:8731/ws"
echo "token:  $(pwd)/token （手机 Settings → Connection 里填同一个）"
