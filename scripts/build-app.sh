#!/bin/bash
# Gotoo 打包脚本：SwiftPM 产物 → 完整 .app bundle
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Gotoo.app"
CONFIG="release"
INSTALL=0
ALLOW_MISSING_TSNET=0
APP_VERSION="${GOTOO_VERSION:-}"
BUILD_NUMBER="${GOTOO_BUILD_NUMBER:-${GOTOO_BUILD_VERSION:-}}"
TARGET_ARCH="${GOTOO_ARCH:-}"
REQUIRE_TSNET="${GOTOO_REQUIRE_TSNET:-0}"
HARDENED_RUNTIME="${GOTOO_HARDENED_RUNTIME:-0}"
KEYCHAIN_PATH="${GOTOO_KEYCHAIN_PATH:-}"
GOOGLE_OAUTH_CLIENT_ID="${GOTOO_GOOGLE_OAUTH_CLIENT_ID:-}"
GOOGLE_OAUTH_CLIENT_SECRET="${GOTOO_GOOGLE_OAUTH_CLIENT_SECRET:-}"
TMP_ICONGEN=""
TMP_ACTOOL=""

cleanup() {
  if [ -n "${TMP_ICONGEN:-}" ]; then
    rm -f "$TMP_ICONGEN"
  fi
  if [ -n "${TMP_ACTOOL:-}" ]; then
    rm -rf "$TMP_ACTOOL"
  fi
}
trap cleanup EXIT

usage() {
  echo "用法: $0 [release|debug] [--install] [--allow-missing-tsnet] [--version <ver>] [--build-number <num>] [--arch <arm64|x86_64>]"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --install)
      INSTALL=1
      ;;
    --allow-missing-tsnet)
      ALLOW_MISSING_TSNET=1
      ;;
    --version)
      if [ $# -lt 2 ] || [ -z "$2" ]; then
        echo "错误: --version 需要提供版本号参数" >&2
        usage >&2
        exit 1
      fi
      APP_VERSION="$2"
      shift
      ;;
    --version=*)
      APP_VERSION="${1#*=}"
      if [ -z "$APP_VERSION" ]; then
        echo "错误: --version 需要提供版本号参数" >&2
        usage >&2
        exit 1
      fi
      ;;
    --build-number)
      if [ $# -lt 2 ] || [ -z "$2" ]; then
        echo "错误: --build-number 需要提供构建号参数" >&2
        usage >&2
        exit 1
      fi
      BUILD_NUMBER="$2"
      shift
      ;;
    --build-number=*)
      BUILD_NUMBER="${1#*=}"
      if [ -z "$BUILD_NUMBER" ]; then
        echo "错误: --build-number 需要提供构建号参数" >&2
        usage >&2
        exit 1
      fi
      ;;
    --arch)
      if [ $# -lt 2 ] || [ -z "$2" ]; then
        echo "错误: --arch 需要提供目标架构参数 (arm64|x86_64)" >&2
        usage >&2
        exit 1
      fi
      TARGET_ARCH="$2"
      shift
      ;;
    --arch=*)
      TARGET_ARCH="${1#*=}"
      if [ -z "$TARGET_ARCH" ]; then
        echo "错误: --arch 需要提供目标架构参数 (arm64|x86_64)" >&2
        usage >&2
        exit 1
      fi
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    debug|release)
      CONFIG="$1"
      ;;
    *)
      echo "未知参数: $1 (支持: release | debug | --install | --allow-missing-tsnet | --version <ver> | --build-number <num> | --arch <arm64|x86_64>)" >&2
      exit 1
      ;;
  esac
  shift
done

if [ -z "$APP_VERSION" ]; then
  GIT_TAG="$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null || true)"
  APP_VERSION="${GIT_TAG#v}"
  APP_VERSION="${APP_VERSION:-1.1.0}"
fi
BUILD_NUMBER="${BUILD_NUMBER:-$APP_VERSION}"

VERSION_REGEX='^[0-9A-Za-z._-]+$'
if [[ ! "$APP_VERSION" =~ $VERSION_REGEX ]] || [[ ! "$BUILD_NUMBER" =~ $VERSION_REGEX ]]; then
  echo "无效版本号: APP_VERSION='$APP_VERSION', BUILD_NUMBER='$BUILD_NUMBER'" >&2
  exit 1
fi

GO_ARCH=""
if [ -n "$TARGET_ARCH" ]; then
  case "$TARGET_ARCH" in
    arm64)
      GO_ARCH="arm64"
      ;;
    x86_64)
      GO_ARCH="amd64"
      ;;
    *)
      echo "错误: 不支持的目标架构 '$TARGET_ARCH' (仅支持 arm64 或 x86_64)" >&2
      usage >&2
      exit 1
      ;;
  esac
fi

SWIFT_BUILD_ARGS=(-c "$CONFIG")
if [ -n "$TARGET_ARCH" ]; then
  SWIFT_BUILD_ARGS+=(--arch "$TARGET_ARCH")
  echo "==> 构建 ($CONFIG, 架构 $TARGET_ARCH, 版本 $APP_VERSION)"
else
  echo "==> 构建 ($CONFIG, 版本 $APP_VERSION)"
fi
cd "$ROOT"
swift build "${SWIFT_BUILD_ARGS[@]}"

BIN_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
BIN="$BIN_DIR/Gotoo"
[ -f "$BIN" ] || { echo "构建产物缺失: $BIN" >&2; exit 1; }
DROPLET_BIN="$BIN_DIR/GotooDropletLauncher"
[ -f "$DROPLET_BIN" ] || { echo "构建产物缺失: $DROPLET_BIN" >&2; exit 1; }

echo "==> 组装 bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN" "$APP/Contents/MacOS/Gotoo"
chmod +x "$APP/Contents/MacOS/Gotoo"
cp "$DROPLET_BIN" "$APP/Contents/Helpers/GotooDropletLauncher"
chmod +x "$APP/Contents/Helpers/GotooDropletLauncher"
if [ -f "$ROOT/docs/plugin-architecture-spec.md" ]; then
  cp "$ROOT/docs/plugin-architecture-spec.md" "$APP/Contents/Resources/plugin-architecture-spec.md"
fi

for res_bundle in Gotoo_GotooCore.bundle Gotoo_GotooAI.bundle; do
  if [ -d "$BIN_DIR/$res_bundle" ]; then
    cp -R "$BIN_DIR/$res_bundle" "$APP/Contents/Resources/$res_bundle"
  else
    echo "错误: 缺少 SwiftPM 本地化资源包: $BIN_DIR/$res_bundle" >&2
    exit 1
  fi
done

BUILTIN_PLUGINS_SRC="$ROOT/Sources/GotooCore/BuiltInPlugins"
if [ ! -d "$BUILTIN_PLUGINS_SRC" ]; then
  echo "错误: 缺少内置插件源目录: $BUILTIN_PLUGINS_SRC" >&2
  exit 1
fi

BUILTIN_MANIFEST_COUNT=0
while IFS= read -r -d '' manifest_path; do
  BUILTIN_MANIFEST_COUNT=$((BUILTIN_MANIFEST_COUNT + 1))
  manifest_rel="${manifest_path#"$BUILTIN_PLUGINS_SRC/"}"
  manifest_direct="$APP/Contents/Resources/Gotoo_GotooCore.bundle/BuiltInPlugins/$manifest_rel"
  manifest_nested="$APP/Contents/Resources/Gotoo_GotooCore.bundle/Contents/Resources/BuiltInPlugins/$manifest_rel"
  if [ ! -f "$manifest_direct" ] && [ ! -f "$manifest_nested" ]; then
    echo "错误: 缺少内置插件清单 BuiltInPlugins/$manifest_rel（位于 Gotoo_GotooCore.bundle）" >&2
    exit 1
  fi
done < <(find "$BUILTIN_PLUGINS_SRC" -type f -name 'manifest.json' -print0)

if [ "$BUILTIN_MANIFEST_COUNT" -eq 0 ]; then
  echo "错误: 未在 $BUILTIN_PLUGINS_SRC 中找到任何内置插件清单 manifest.json" >&2
  exit 1
fi

if [ -d "$ROOT/Resources/Localization" ]; then
  for lproj in "$ROOT/Resources/Localization"/*.lproj; do
    [ -d "$lproj" ] || continue
    cp -R "$lproj" "$APP/Contents/Resources/"
  done
fi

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
    if [ -n "$GO_ARCH" ]; then
      GOOS=darwin GOARCH="$GO_ARCH" GOPROXY="${GOPROXY:-https://proxy.golang.org,https://goproxy.cn,direct}" "$GO_BIN" build -ldflags="-s -w" -o "$TSNET_BIN" .
    else
      GOPROXY="${GOPROXY:-https://proxy.golang.org,https://goproxy.cn,direct}" "$GO_BIN" build -ldflags="-s -w" -o "$TSNET_BIN" .
    fi
  )
  chmod +x "$TSNET_BIN"
  mkdir -p "$ROOT/.build"
  cp "$TSNET_BIN" "$ROOT/.build/gotoo-tsnet"
elif [ -x "$ROOT/.build/gotoo-tsnet" ]; then
  echo "==> 复制预编译 gotoo-tsnet"
  cp "$ROOT/.build/gotoo-tsnet" "$TSNET_BIN"
  chmod +x "$TSNET_BIN"
elif [ "$REQUIRE_TSNET" = "1" ]; then
  echo "错误: 未找到 Go 工具链或预编译 gotoo-tsnet，且已启用 GOTOO_REQUIRE_TSNET=1" >&2
  exit 1
elif [ "$CONFIG" = "debug" ] && [ "$ALLOW_MISSING_TSNET" -eq 1 ]; then
  echo "警告: 未找到 Go 工具链或预编译 gotoo-tsnet，因 --allow-missing-tsnet 跳过内置 Tailscale 助手打包" >&2
else
  echo "错误: 未找到 Go 工具链或预编译 gotoo-tsnet，无法打包内置 Tailscale 助手（可在 debug 模式下使用 --allow-missing-tsnet 跳过）" >&2
  exit 1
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
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSRequiresAquaSystemAppearance</key><false/>
    <key>NSDesktopFolderUsageDescription</key><string>Gotoo needs access to your Desktop folder to browse and manage files.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>Gotoo needs access to your Documents folder to browse and manage files.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Gotoo needs access to your Downloads folder to browse and manage files.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>Gotoo needs access to removable volumes to browse and manage files.</string>
    <key>NSAppleEventsUsageDescription</key><string>Gotoo needs Apple Events access to put externally trashed items back and move protected apps to Trash via Finder.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
                <string>public.volume</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>All Items</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.item</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>Gotoo Custom URL</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>gotoo</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleURLName</key><string>File URL</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>file</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

if [ -n "$GOOGLE_OAUTH_CLIENT_ID" ]; then
  /usr/bin/plutil -replace GotooGoogleOAuthClientID -string "$GOOGLE_OAUTH_CLIENT_ID" "$APP/Contents/Info.plist"
fi
if [ -n "$GOOGLE_OAUTH_CLIENT_SECRET" ]; then
  /usr/bin/plutil -replace GotooGoogleOAuthClientSecret -string "$GOOGLE_OAUTH_CLIENT_SECRET" "$APP/Contents/Info.plist"
fi

printf 'APPL????' > "$APP/Contents/PkgInfo"

# 生成应用图标：macOS 27 Liquid Glass 风格（AppIcon.icns + AppIcon.icon）
if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  echo "==> 生成图标"
  TMP_ICONGEN=$(mktemp)
  swiftc -O "$ROOT/scripts/generate-icon.swift" -o "$TMP_ICONGEN"
  "$TMP_ICONGEN" "$ROOT/Resources"
  rm -f "$TMP_ICONGEN"
  TMP_ICONGEN=""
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
  TMP_ACTOOL=""
fi

DROPLET_HELPER="$APP/Contents/Helpers/GotooDropletLauncher"
if [ ! -x "$DROPLET_HELPER" ]; then
  echo "错误: 缺少内置助手二进制或不可执行: $DROPLET_HELPER" >&2
  exit 1
fi

if [ ! -x "$TSNET_BIN" ]; then
  if [ "$CONFIG" = "release" ] || [ "$REQUIRE_TSNET" = "1" ] || [ "$ALLOW_MISSING_TSNET" -ne 1 ]; then
    echo "错误: 缺少内置助手二进制或不可执行: $TSNET_BIN" >&2
    exit 1
  fi
fi

if [ -n "$TARGET_ARCH" ]; then
  ARCH_CHECK_BINS=(
    "$APP/Contents/MacOS/Gotoo"
    "$DROPLET_HELPER"
  )
  if [ -e "$TSNET_BIN" ]; then
    ARCH_CHECK_BINS+=("$TSNET_BIN")
  fi
  for bin in "${ARCH_CHECK_BINS[@]}"; do
    if [ ! -x "$bin" ]; then
      echo "错误: 待校验二进制缺失或不可执行: $bin" >&2
      exit 1
    fi
    BIN_ARCHS="$(lipo -archs "$bin")"
    echo "==> 校验架构: ${bin} (${BIN_ARCHS})"
    if ! grep -Fxq "$TARGET_ARCH" <<< "${BIN_ARCHS// /$'\n'}"; then
      echo "错误: 二进制 '${bin}' 缺少目标架构 '${TARGET_ARCH}' 切片（实际: '${BIN_ARCHS}'）" >&2
      exit 1
    fi
  done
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
CODESIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [ "$HARDENED_RUNTIME" = "1" ] && [ "$SIGN_IDENTITY" != "-" ]; then
  CODESIGN_ARGS+=(--options runtime --timestamp)
fi
if [ -n "$KEYCHAIN_PATH" ]; then
  CODESIGN_ARGS+=(--keychain "$KEYCHAIN_PATH")
fi
if [ -x "$TSNET_BIN" ]; then
  codesign "${CODESIGN_ARGS[@]}" "$TSNET_BIN" 2>&1 | tail -2
fi
codesign "${CODESIGN_ARGS[@]}" "$DROPLET_HELPER" 2>&1 | tail -2
codesign "${CODESIGN_ARGS[@]}" "$APP" 2>&1 | tail -2
codesign --verify --deep --strict -vvv "$APP"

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
