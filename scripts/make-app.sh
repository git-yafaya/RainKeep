#!/bin/sh
# 把 swift build 的产物包成 .build/Rainkeep.app（拾雨；系统通知、Dock、截图工具都要求正规 app 包）
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DEFAULT_SIGN_IDENTITY=Rainkeep

ARIA2_DIR=$(./scripts/build-aria2.sh)
: "${ARIA2_DIR:?build-aria2.sh 未返回产物目录}"

CONFIG="${CONFIG:-debug}"
swift build -c "$CONFIG"
BIN_DIR=$(swift build -c "$CONFIG" --show-bin-path)
APP=.build/Rainkeep.app

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN_DIR/Rainkeep" "$APP/Contents/MacOS/Rainkeep"
cp "$BIN_DIR/RainkeepHost" "$APP/Contents/MacOS/RainkeepHost"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# 清掉旧构建留在生成包里的 Homebrew 库及其许可证。
cp "$ARIA2_DIR/aria2c" "$APP/Contents/Helpers/aria2c"
rm -rf "$APP/Contents/Frameworks" "$APP/Contents/Resources/aria2"
mkdir -p "$APP/Contents/Resources/aria2"
cp "$ARIA2_DIR/COPYING" "$ARIA2_DIR/SOURCES.txt" "$APP/Contents/Resources/aria2/"

# 浏览器扩展随 App 带上，设置里点「接管」时复制到下载文件夹让用户拖进浏览器
rsync -a --delete --exclude README.md browser/chrome/ "$APP/Contents/Resources/ChromeExtension/"
# 访达、Dock、菜单栏里的名字跟系统语言：中文「拾雨」，其他 Rainkeep
mkdir -p "$APP/Contents/Resources/zh-Hans.lproj" "$APP/Contents/Resources/en.lproj"
printf 'CFBundleName = "拾雨";\nCFBundleDisplayName = "拾雨";\n' > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
printf 'CFBundleName = "Rainkeep";\nCFBundleDisplayName = "Rainkeep";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.yafaya.rainkeep</string>
    <key>CFBundleName</key><string>Rainkeep</string>
    <key>CFBundleDisplayName</key><string>Rainkeep</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
    <key>LSHasLocalizedDisplayName</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 yafaya · MIT License</string>
    <key>CFBundleExecutable</key><string>Rainkeep</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>2.1</string>
    <key>CFBundleVersion</key><string>11</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>com.yafaya.rainkeep.add</string>
            <key>CFBundleURLSchemes</key><array><string>rainkeep</string></array>
        </dict>
        <dict>
            <key>CFBundleURLName</key><string>com.yafaya.rainkeep.magnet</string>
            <key>CFBundleURLSchemes</key><array><string>magnet</string></array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>BitTorrent</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>org.bittorrent.torrent</string></array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>org.bittorrent.torrent</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>torrent</string></array>
                <key>public.mime-type</key><string>application/x-bittorrent</string>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST
sign_name="${RAINKEEP_SIGN_IDENTITY:-$DEFAULT_SIGN_IDENTITY}"
# 自签名证书也能用于签名，因此查询完整身份列表。
identities=$(security find-identity -p codesigning)
sign_identity=$(printf '%s\n' "$identities" | awk -v name="$sign_name" 'index($0, "\"" name "\"") {print $2; exit}')
if [ -z "$sign_identity" ]; then
    printf '未找到代码签名身份「%s」，使用临时签名。\n' "$sign_name" >&2
    sign_identity=-
fi
codesign --force --sign "$sign_identity" "$APP/Contents/Helpers/aria2c" "$APP/Contents/MacOS/RainkeepHost"
codesign --force --sign "$sign_identity" "$APP"
"$APP/Contents/Helpers/aria2c" --no-conf --version >/dev/null

echo "$APP"
