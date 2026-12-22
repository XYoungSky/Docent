#!/bin/zsh
# 编译并打包应用（名字取自 Info.plist 的 CFBundleName，现在是 Docent.app）。用法：
#   ./scripts/build-app.sh            # 生成 build/Products.noindex/Docent.app
#   ./scripts/build-app.sh --install  # 直接安装到 /Applications（不在 build/ 留副本）
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=false
case "${1:-}" in
  "") ;;
  --install) INSTALL=true ;;
  *) print -u2 "未知参数：$1（只认 --install）"; exit 1 ;;
esac

# 应用包和可执行文件的名字都取自 Info.plist（release.sh 也按 CFBundleName 找应用）。
APP_NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleName" Resources/Info.plist)
EXECUTABLE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" Resources/Info.plist)

# 构建副本不参与 Spotlight / 应用搜索，正式入口固定在 /Applications。
APP="build/Products.noindex/$APP_NAME.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

swift build -c release --arch arm64
BIN_DIR=$(swift build -c release --arch arm64 --show-bin-path)

# 在不受 iCloud 同步的临时目录里组装和签名：项目放在同步的文件夹（如桌面）里时，
# 系统可能在 xattr -cr 之后、codesign 之前又给文件加上扩展属性，签名就会偶尔失败。
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/docent-build.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
STAGED="$STAGE/$APP_NAME.app"

mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$STAGED/Contents/MacOS/$EXECUTABLE"
# 去掉符号表：可执行文件从约 13 MB 减到 6 MB，运行不受影响。要对照崩溃日志里的地址时，
# 用 .build 里没有去掉符号的那一份（同一次构建的）。
# 它会提示签名失效，后面会重新签，不用管；真的失败时要说一声，不能悄悄退出
strip -STx "$STAGED/Contents/MacOS/$EXECUTABLE" 2>"$STAGE/strip.log" || { print -u2 "去掉符号表失败："; cat "$STAGE/strip.log" >&2; exit 1; }
cp Resources/Info.plist "$STAGED/Contents/Info.plist"
cp -R Resources/Web "$STAGED/Contents/Resources/Web"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$STAGED/Contents/Resources/AppIcon.icns"

# Finder 在资源目录里留下的 .DS_Store 不放进应用包
find "$STAGED" -name .DS_Store -delete
xattr -cr "$STAGED"
# 有固定的自签名证书（./scripts/signing.sh create）就用它：应用的身份不随构建变化，
# 升级后钥匙串和麦克风的授权都还有效。没有就退回临时签名（ad-hoc），每次升级都要重新允许。
SIGN_KEYCHAIN="$HOME/Library/Keychains/Docent-Signing.keychain-db"
if SIGN_ID=$(./scripts/signing.sh unlock 2>/dev/null); then
  codesign --force --deep --timestamp=none --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_ID" "$STAGED" >/dev/null
  SIGNED_WITH="证书 Docent Signing"
else
  codesign --force --deep --sign - "$STAGED" >/dev/null
  SIGNED_WITH="临时签名（没有固定证书，升级后要重新允许钥匙串；运行 ./scripts/signing.sh create 生成）"
fi
codesign --verify --deep --strict "$STAGED"

rm -rf "$APP"
if $INSTALL; then
  # 安装时不在构建目录留副本：系统会在后台把新出现的 .app 登记进“打开方式”和应用列表，
  # 留着就会出现两个。只留 /Applications 这一份。
  "$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
  rm -rf "/Applications/$APP_NAME.app"
  ditto "$STAGED" "/Applications/$APP_NAME.app"
  "$LSREGISTER" -f "/Applications/$APP_NAME.app" 2>/dev/null || true
  echo "已安装到 /Applications/$APP_NAME.app（$(du -sh "/Applications/$APP_NAME.app" | cut -f1)，$SIGNED_WITH）"
else
  mkdir -p "$(dirname "$APP")"
  ditto "$STAGED" "$APP"
  echo "已生成 $APP（$(du -sh "$APP" | cut -f1)，$SIGNED_WITH）"
fi
