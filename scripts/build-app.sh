#!/bin/bash
# Gotoo 打包脚本：SwiftPM 产物 → 完整 .app bundle
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Gotoo.app"
CONFIG="release"
INSTALL=0

for arg in "$@"; do
  case "$arg" in
    --install)
      INSTALL=1
      ;;
    debug|release)
      CONFIG="$arg"
      ;;
    *)
      echo "未知参数: $arg (支持: release | debug | --install)"
      exit 1
      ;;
  esac
done

echo "==> 构建 ($CONFIG)"
cd "$ROOT"
swift build -c "$CONFIG"

BIN="$ROOT/.build/$CONFIG/Gotoo"
[ -f "$BIN" ] || { echo "构建产物缺失: $BIN"; exit 1; }

echo "==> 组装 bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN" "$APP/Contents/MacOS/Gotoo"
chmod +x "$APP/Contents/MacOS/Gotoo"

TSNET_DIR="$ROOT/Tools/gotoo-tsnet"
TSNET_BIN="$APP/Contents/Helpers/gotoo-tsnet"
GO_BIN=""
if found_go="$(command -v go)"; then
  GO_BIN="$found_go"
elif [ -x "$HOME/.local/go/bin/go" ]; then
  GO_BIN="$HOME/.local/go/bin/go"
fi
if [ -n "$GO_BIN" ] && [ -f "$TSNET_DIR/go.mod" ]; then
  echo "==> 编译内置 Tailscale 服务 (gotoo-tsnet)"
  (
    cd "$TSNET_DIR"
    GOPROXY="${GOPROXY:-https://goproxy.cn,https://proxy.golang.org,direct}" "$GO_BIN" build -ldflags="-s -w" -o "$TSNET_BIN" .
  )
  chmod +x "$TSNET_BIN"
  mkdir -p "$ROOT/.build"
  cp "$TSNET_BIN" "$ROOT/.build/gotoo-tsnet"
elif [ -x "$ROOT/.build/gotoo-tsnet" ]; then
  echo "==> 复制预编译 gotoo-tsnet"
  cp "$ROOT/.build/gotoo-tsnet" "$TSNET_BIN"
  chmod +x "$TSNET_BIN"
else
  echo "警告: 未找到 Go 工具链或预编译 gotoo-tsnet，将跳过内置 Tailscale 助手打包"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Gotoo</string>
    <key>CFBundleDisplayName</key><string>Gotoo</string>
    <key>CFBundleExecutable</key><string>Gotoo</string>
    <key>CFBundleIdentifier</key><string>com.gotoo.app</string>
    <key>CFBundleVersion</key><string>1.1.0</string>
    <key>CFBundleShortVersionString</key><string>1.1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSRequiresAquaSystemAppearance</key><false/>
    <key>NSDesktopFolderUsageDescription</key><string>Gotoo 需要访问桌面以浏览和管理文件。</string>
    <key>NSDocumentsFolderUsageDescription</key><string>Gotoo 需要访问文稿文件夹以浏览和管理文件。</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Gotoo 需要访问下载文件夹以浏览和管理文件。</string>
    <key>NSRemovableVolumesUsageDescription</key><string>Gotoo 需要访问外接磁盘以浏览和管理文件。</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
                <string>public.volume</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

# 生成应用图标：macOS 27 Liquid Glass 风格（AppIcon.icns + AppIcon.icon）
if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  echo "==> 生成图标"
  TMP_ICONGEN=$(mktemp)
  swiftc -O "$ROOT/scripts/generate-icon.swift" -o "$TMP_ICONGEN"
  "$TMP_ICONGEN" "$ROOT/Resources"
  rm -f "$TMP_ICONGEN"
fi

if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

# 若系统安装了完整 Xcode（含 actool），额外编译 layered .icon bundle -> Assets.car
if [ -d "$ROOT/Resources/AppIcon.icon" ] && xcrun actool --version >/dev/null 2>&1; then
  echo "==> 编译 AppIcon.icon (actool)"
  TMP_ACTOOL="$(mktemp -d)"
  ACTOOL_LOG="$TMP_ACTOOL/actool.log"
  if xcrun actool "$ROOT/Resources/AppIcon.icon" \
      --compile "$APP/Contents/Resources" \
      --output-format human-readable-text \
      --notices --warnings \
      --output-partial-info-plist "$TMP_ACTOOL/partial.plist" \
      --app-icon AppIcon \
      --include-all-app-icons \
      --enable-on-demand-resources NO \
      --development-region en \
      --target-device mac \
      --minimum-deployment-target 26.0 \
      --platform macosx >"$ACTOOL_LOG" 2>&1; then
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
  else
    echo "警告: actool 编译 AppIcon.icon 失败，跳过 Assets.car 生成:" >&2
    cat "$ACTOOL_LOG" >&2
  fi
  rm -rf "$TMP_ACTOOL"
fi

SIGN_IDENTITY="${GOTOO_SIGN_IDENTITY:-}"
SIGN_LABEL=""
if [ -z "$SIGN_IDENTITY" ]; then
  APPLE_DEV_LINE=""
  if IDENTITIES="$(security find-identity -v -p codesigning)"; then
    APPLE_DEV_LINE="$(printf '%s\n' "$IDENTITIES" | awk '/"Apple Development:/ {print; exit}')"
  else
    echo "警告: 无法读取 codesigning 证书列表，将回退到 ad-hoc 签名" >&2
  fi
  if [ -n "$APPLE_DEV_LINE" ]; then
    SIGN_IDENTITY="$(printf '%s\n' "$APPLE_DEV_LINE" | awk '{print $2}')"
    SIGN_LABEL="$(printf '%s\n' "$APPLE_DEV_LINE" | sed -E 's/.*"([^"]+)".*/\1/')"
  else
    SIGN_IDENTITY="-"
    SIGN_LABEL="ad-hoc（未找到 Apple Development 证书）"
  fi
elif [ "$SIGN_IDENTITY" = "-" ]; then
  SIGN_LABEL="ad-hoc（GOTOO_SIGN_IDENTITY=-）"
else
  SIGN_LABEL="$SIGN_IDENTITY"
fi

echo "==> 代码签名（${SIGN_LABEL}）"
if [ -x "$APP/Contents/Helpers/gotoo-tsnet" ]; then
  codesign --force --sign "$SIGN_IDENTITY" "$APP/Contents/Helpers/gotoo-tsnet" 2>&1 | tail -2
fi
codesign --force --sign "$SIGN_IDENTITY" "$APP" 2>&1 | tail -2

echo "==> 完成: $APP"
du -sh "$APP"

if [ "$INSTALL" -eq 1 ]; then
  echo "==> 安装到 /Applications（同步清理旧版）"
  if pgrep -x Gotoo >/dev/null 2>&1; then
    if ! osascript -e 'tell application "Gotoo" to quit'; then
      echo "警告: 通过 AppleScript 退出 Gotoo 失败，将继续尝试结束进程" >&2
    fi
    sleep 1
    if pgrep -x Gotoo >/dev/null 2>&1; then
      pkill -x Gotoo
    fi
  fi

  LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  for search_dir in "/Applications" "$HOME/Applications"; do
    [ -d "$search_dir" ] || continue
    for old_app in "$search_dir"/Gotoo*.app; do
      [ -e "$old_app" ] || continue
      if [ -x "$LSREG" ]; then
        if ! "$LSREG" -u "$old_app"; then
          echo "警告: 注销旧版 LaunchServices 记录失败: $old_app" >&2
        fi
      fi
      echo "    移除旧版: $old_app"
      rm -rf "$old_app"
    done
  done

  ditto "$APP" "/Applications/Gotoo.app"
  if [ -x "$LSREG" ]; then
    if ! "$LSREG" -f "/Applications/Gotoo.app"; then
      echo "警告: 刷新 LaunchServices 注册记录失败: /Applications/Gotoo.app" >&2
    fi
  fi
  codesign --verify --deep --strict -vvv "/Applications/Gotoo.app"
  echo "==> 已安装新版: /Applications/Gotoo.app"
fi
