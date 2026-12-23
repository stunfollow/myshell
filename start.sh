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
pkill -f "node bridge/server.mjs" 2>/dev/null || true
sleep 0.3
nohup node bridge/server.mjs > /tmp/bridge8730.log 2>&1 &
BRIDGE_BIND="$TAILNET_IP" BRIDGE_PORT=8731 nohup node bridge/server.mjs > /tmp/bridge8731.log 2>&1 &
sleep 0.8
echo "本机:   ws://127.0.0.1:8730/ws"
echo "无线:   ws://$TAILNET_IP:8731/ws"
echo "token:  $(pwd)/token （手机 Settings → Connection 里填同一个）"
