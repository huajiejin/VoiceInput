#!/bin/bash
# 编译、打包并签名。
#   bash build.sh             生成 build/VoiceInput.app
#   bash build.sh --install   再安装到「应用程序」并打开
# 指定签名证书：SIGN_IDENTITY="证书名称或 SHA-1" bash build.sh
set -euo pipefail
cd "$(dirname "$0")"

# 想改名字或标识，改这几行就行。改名后数据文件夹会变，权限也要重新授予。
APP_NAME="VoiceInput"
BUNDLE_ID="local.voiceinput"
VERSION="1.4"

PRODUCT="VoiceInput"                         # Package.swift 里的名字，不用改
LOCAL_CERT="VoiceInput Local Signing"        # scripts/create-cert.sh 创建的证书
IDENTITY_FILE=".signing-identity"            # 记住上次用的证书，避免换来换去导致权限失效
APP="build/$APP_NAME.app"

fail() { echo "错误：$*" >&2; exit 1; }

[ "$(uname)" = "Darwin" ] || fail "只能在 macOS 上编译。"
xcrun --find swift >/dev/null 2>&1 || fail "没有找到 Swift。请先运行 xcode-select --install 安装命令行工具。"

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    *) fail "不认识的参数：$arg" ;;
  esac
done

# ---- 选择签名证书 ----
# 不加 -v：自签名证书没有被系统信任，加了 -v 就看不到，但不影响用它签名。
identities() { security find-identity -p codesigning; }
hash_of() { identities | grep -F "$1" | head -n 1 | grep -oE '[0-9A-F]{40}' | head -n 1 || true; }

IDENTITY=""
if [ -n "${SIGN_IDENTITY:-}" ]; then
  IDENTITY="$(hash_of "$SIGN_IDENTITY")"
  [ -n "$IDENTITY" ] || fail "钥匙串里没有找到证书：$SIGN_IDENTITY"
elif [ -f "$IDENTITY_FILE" ]; then
  IDENTITY="$(hash_of "$(cat "$IDENTITY_FILE")")"
  [ -n "$IDENTITY" ] || echo "提示：上次用的证书已经不在了，重新选择。换证书后需要重新授予权限。"
fi
[ -n "$IDENTITY" ] || IDENTITY="$(hash_of "\"$LOCAL_CERT\"")"
[ -n "$IDENTITY" ] || IDENTITY="$(hash_of "\"Apple Development: ")"
[ -n "$IDENTITY" ] || fail "没有可用的签名证书。请先运行：bash scripts/create-cert.sh"
echo "$IDENTITY" > "$IDENTITY_FILE"
echo "签名证书：$(identities | grep -F "$IDENTITY" | head -n 1 | sed -E 's/^[^"]*"([^"]*)".*/\1/')"

# ---- 编译 ----
echo "正在编译…"
swift build -c release --product "$PRODUCT"
BIN_DIR="$(swift build -c release --show-bin-path)"

# ---- 打包 ----
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT"
cp Resources/AppIcon.icns Resources/test.wav "$APP/Contents/Resources/"
cp -R Resources/icons "$APP/Contents/Resources/icons"
sed -e "s/__EXECUTABLE__/$PRODUCT/g" -e "s/__APP_NAME__/$APP_NAME/g" \
    -e "s/__BUNDLE_ID__/$BUNDLE_ID/g" -e "s/__VERSION__/$VERSION/g" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null || fail "Info.plist 格式不对。"
xattr -cr "$APP"                             # 去掉下载压缩包带来的隔离标记

# ---- 签名 ----
codesign --force --timestamp=none --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP" || fail "签名校验没有通过。"
echo "已生成 $APP"

# ---- 安装 ----
if [ "$INSTALL" = 1 ]; then
  TARGET="/Applications/$APP_NAME.app"
  if [ -d "$TARGET" ]; then
    OLD_ID="$(defaults read "$TARGET/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    [ "$OLD_ID" = "$BUNDLE_ID" ] || fail "$TARGET 是别的程序，没有覆盖。"
  fi
  if pgrep -f "$TARGET/Contents/MacOS/$PRODUCT" >/dev/null; then
    echo "正在退出旧版本…"
    pkill -f "$TARGET/Contents/MacOS/$PRODUCT" || true
    sleep 1
  fi
  rm -rf "$TARGET"
  ditto "$APP" "$TARGET"
  open "$TARGET"
  echo "已安装到 $TARGET 并打开，请看菜单栏右侧的麦克风图标。"
fi
