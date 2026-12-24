#!/bin/bash
# 真机部署（仅 macOS）：构建签名 HAP → 装到手机 → 启动
# 用法: ./deploy.sh [终端地址]
# 环境变量:
#   DEV=<hdc list targets 里的设备序列号>（必填）
#   HOST=ws://<tailnet-ip>:8731/ws（桥地址，首次配置时用）
#   DEVECO_HOME=/Applications/DevEco-Studio.app    （可选覆盖）
#   OHOS_BASE=$HOME/command-line-tools              （可选覆盖）
#   JAVA_HOME=$DEVECO_HOME/Contents/jbr/Contents/Home（可选覆盖）
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# ---- 环境（可用环境变量覆盖）----
DEVECO_HOME="${DEVECO_HOME:-/Applications/DevEco-Studio.app}"
OHOS_BASE="${OHOS_BASE:-$HOME/command-line-tools}"
JAVA_HOME="${JAVA_HOME:-$DEVECO_HOME/Contents/jbr/Contents/Home}"
OHOS_SDK_HOME="${OHOS_SDK_HOME:-$OHOS_BASE/sdk}"
export JAVA_HOME OHOS_BASE OHOS_SDK_HOME
export PATH="$JAVA_HOME/bin:$OHOS_BASE/bin:$OHOS_BASE/tool/node/bin:$OHOS_SDK_HOME/default/openharmony/toolchains:$HOME/.local/bin:$PATH"

for tool in hvigorw hdc node; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "找不到 $tool。"
    echo "deploy.sh 仅支持 macOS，需要 DevEco Studio + 华为 command-line-tools（见 README「环境要求」）；"
    echo "如果装在别处，可用 DEVECO_HOME / OHOS_BASE / JAVA_HOME 环境变量指定。"
    exit 1
  fi
done

DEV="${DEV:-}"
if [ -z "$DEV" ]; then
  echo "请先 export DEV=<hdc list targets 里的设备序列号>"
  exit 1
fi
HOST="${HOST:-}"
TERM_ADDR="${1:-}"

if [ ! -f token ]; then
  echo "缺少 token 文件。先生成：umask 077; openssl rand -hex 16 > token（见 README「快速开始」）"
  exit 1
fi

cd "$ROOT/src"
if [ ! -f build-profile.local.json5 ]; then
  echo "缺少 src/build-profile.local.json5（本地签名配置）。"
  echo "步骤见 README「真机签名」：DevEco Studio 打开 src → 文件 → 项目结构 → Signing Configs → 自动生成签名，"
  echo "把写入了 signingConfigs 的 build-profile.json5 另存为 build-profile.local.json5，再还原 build-profile.json5。"
  exit 1
fi

# 包名从 app.json5 读取（改包名只需改 app.json5 与 Index.ets 里的 wants）
BUNDLE=$(sed -n 's/.*"bundleName"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' AppScope/app.json5 | head -1)
if [ -z "$BUNDLE" ]; then
  echo "读不到 src/AppScope/app.json5 里的 bundleName"
  exit 1
fi

# 仓库里的 build-profile.json5 不含签名材料；构建时临时换成本地的签名版，结束后还原
cp build-profile.json5 build-profile.repo.json5
trap "cp \"$ROOT/src/build-profile.repo.json5\" \"$ROOT/src/build-profile.json5\"" EXIT
cp build-profile.local.json5 build-profile.json5

# 构建日志放仓库内私有目录 .run/（700、不入库），不写共享 /tmp 里可预测的文件名
RUN_DIR="$ROOT/.run"
mkdir -p "$RUN_DIR"
chmod 700 "$RUN_DIR"
BUILD_LOG="$RUN_DIR/build.log"
# 构建失败必须停下：之前失败后照样装旧包，测了半天跑的是上一版
if ! hvigorw assembleHap --mode module -p product=default --no-daemon > "$BUILD_LOG" 2>&1; then
  grep -E "Error Message|ERROR" "$BUILD_LOG" | head -8
  echo "BUILD FAILED（未安装；完整日志：$BUILD_LOG）"
  exit 1
fi
grep -E "BUILD SUCCESSFUL" "$BUILD_LOG" | tail -1
cd "$ROOT"
TOK=$(cat token)
INST=$(hdc -t "$DEV" install -r "src/entry/build/default/outputs/default/entry-default-signed.hap" 2>&1)
echo "$INST" | grep -E "install bundle|Error|Fail" | head -3
case "$INST" in
  *successfully*) ;;
  *) echo "INSTALL FAILED（未启动）"; exit 1 ;;
esac
hdc -t "$DEV" shell "aa force-stop $BUNDLE" >/dev/null 2>&1 || true
sleep 1
EXTRA=""
[ -n "$HOST" ] && EXTRA="--ps host $HOST"
[ -n "$TERM_ADDR" ] && EXTRA="$EXTRA --ps term $TERM_ADDR"
hdc -t "$DEV" shell "aa start -b $BUNDLE -a EntryAbility --ps token $TOK $EXTRA" | tail -1
echo "deployed to $DEV ($HOST, term $TERM_ADDR)"
