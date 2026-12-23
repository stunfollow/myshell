#!/bin/bash
# 真机部署：构建签名 HAP → 装到手机 → 用 tailnet 桥地址启动
# 用法: ./deploy.sh [终端地址]   环境变量: DEV(设备key) HOST(桥地址)
set -e
export JAVA_HOME="/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home"
export PATH="$JAVA_HOME/bin:$HOME/command-line-tools/bin:$HOME/command-line-tools/tool/node/bin:$HOME/command-line-tools/sdk/default/openharmony/toolchains:$HOME/.local/bin:$PATH"
export OHOS_BASE="$HOME/command-line-tools"
export OHOS_SDK_HOME="$HOME/command-line-tools/sdk"
DEV="${DEV:?请先 export DEV=<hdc list targets 里的设备序列号>}"
HOST="${HOST:-}"
TERM_ADDR="${1:-}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT/src"
# 仓库里的 build-profile.json5 不含签名材料；构建时临时换成本地的签名版，结束后还原
cp build-profile.json5 build-profile.repo.json5
if [ -f build-profile.local.json5 ]; then
  cp build-profile.local.json5 build-profile.json5
  trap "cp \"$ROOT/src/build-profile.repo.json5\" \"$ROOT/src/build-profile.json5\"" EXIT
fi
# 构建失败必须停下：之前失败后照样装旧包，测了半天跑的是上一版
if ! hvigorw assembleHap --mode module -p product=default --no-daemon > /tmp/herdr-build.log 2>&1; then
  grep -E "Error Message|ERROR" /tmp/herdr-build.log | head -8
  echo "BUILD FAILED（未安装）"
  exit 1
fi
grep -E "BUILD SUCCESSFUL" /tmp/herdr-build.log | tail -1
cd "$ROOT"
TOK=$(cat token)
INST=$(hdc -t "$DEV" install -r "src/entry/build/default/outputs/default/entry-default-signed.hap" 2>&1)
echo "$INST" | grep -E "install bundle|Error|Fail" | head -3
case "$INST" in
  *successfully*) ;;
  *) echo "INSTALL FAILED（未启动）"; exit 1 ;;
esac
hdc -t "$DEV" shell "aa force-stop com.ronnie.herdrphone" >/dev/null 2>&1 || true
sleep 1
EXTRA=""
[ -n "$HOST" ] && EXTRA="--ps host $HOST"
[ -n "$TERM_ADDR" ] && EXTRA="$EXTRA --ps term $TERM_ADDR"
hdc -t "$DEV" shell "aa start -b com.ronnie.herdrphone -a EntryAbility --ps token $TOK $EXTRA" | tail -1
echo "deployed to $DEV ($HOST, term $TERM_ADDR)"
