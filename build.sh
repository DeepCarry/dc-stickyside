#!/bin/bash
# 构建并打包成可运行的 StickySide.app（随手贴）
set -e
cd "$(dirname "$0")"
CONFIG="${1:-release}"
# 打包后的 StickySide 位于 Contents/MacOS，Sparkle 位于 Contents/Frameworks。
swift build -c "$CONFIG" --disable-sandbox -Xlinker -rpath -Xlinker @executable_path/../Frameworks
BIN=".build/$CONFIG/StickySide"
APP="StickySide.app"

# 图标缺失时先生成（矢量渲染，改动 tools/icongen.swift 后删掉 Resources/AppIcon.icns 即可重出）
[ -f Resources/AppIcon.icns ] || ./tools/make-icon.sh

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/StickySide"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# 菜单栏模板图标（设计稿位图 1x/2x）：文件在才拷，缺失时 App 内自动回退代码绘制
for icon in Resources/StickySideMenuBar.png Resources/StickySideMenuBar@2x.png; do
  if [ -f "$icon" ]; then cp "$icon" "$APP/Contents/Resources/"; fi
done
# 嵌 Sparkle.framework（plan-052 Task 3）：SPM 动态库产物在 .build/<config>/ 下。
# 找不到就直接失败，别等启动时才报 library validation 错。
SPARKLE_FW=".build/$CONFIG/Sparkle.framework"
if [ ! -d "$SPARKLE_FW" ]; then echo "build.sh: 找不到 $SPARKLE_FW（Sparkle 依赖未构建）" >&2; exit 1; fi
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>StickySide</string>
  <key>CFBundleIdentifier</key><string>com.local.notewall</string>
  <key>CFBundleName</key><string>随手贴</string>
  <key>CFBundleDisplayName</key><string>随手贴</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key><array><string>zh_CN</string><string>zh_TW</string><string>en</string></array>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>0.3.26</string>
  <key>CFBundleVersion</key><string>56</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>SUFeedURL</key><string>https://github.com/DeepCarry/dc-stickyside/releases/latest/download/appcast.xml</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><false/>
  <key>SUPublicEDKey</key><string>EHZtmjfmOq06d5qdSFQ5clatFoqX4KcDGgN5sbFYF2w=</string>
</dict>
</plist>
PLIST
# 版本号自检（P1-18）：工作流从 build.sh 里 grep 版本号打 Release 标签，
# 模板写坏会打出空标签 `v`。这里校验刚生成的 Info.plist——模板坏了，
# plist 一定跟着坏，构建直接失败，别等发版才发现。
PLIST_VER=$(grep '<key>CFBundleShortVersionString</key>' "$APP/Contents/Info.plist" | grep -o '<string>[^<]*' | sed 's/<[^>]*>//')
PLIST_BUILD=$(grep '<key>CFBundleVersion</key>' "$APP/Contents/Info.plist" | grep -o '<string>[^<]*' | sed 's/<[^>]*>//')
case "$PLIST_VER" in ''|*[!0-9.]*) echo "build.sh: 版本号异常: '$PLIST_VER'" >&2; exit 1;; esac
case "$PLIST_BUILD" in ''|*[!0-9]*) echo "build.sh: 构建号异常: '$PLIST_BUILD'" >&2; exit 1;; esac
# 构建号（C11）：写进 Info.plist，设置页「关于」里露出。CI 里 git 一定在；
# 开发机没 git 时写 dev，不撒谎、不编一个假 SHA。
# 注意：plutil -insert 在键已存在时报错——本脚本每次 rm -rf "$APP" 重建，
# plist 是新生成的，不存在旧键，安全。
BUILD_SHA=$(git rev-parse --short HEAD 2>/dev/null || echo dev)
plutil -insert BuildSHA -string "$BUILD_SHA" "$APP/Contents/Info.plist"
case "$BUILD_SHA" in '' ) echo "build.sh: 构建号异常" >&2; exit 1;; esac
# 内向外签名（plan-052 Task 3）：codesign --deep 会坏掉内嵌 XPC 服务的签名，禁用。
# 顺序：先签 framework 内的 XPC 服务与 Updater.app，再签 framework，最后签 App 本体。
# 框架内嵌件已实测（Sparkle 2.10.1 官方包）：Versions/B/XPCServices/{Installer,Downloader}.xpc
# 与 Versions/B/Updater.app；glob 覆盖版本目录名变化，无匹配时守卫跳过。
for nested in "$APP/Contents/Frameworks/Sparkle.framework"/Versions/*/XPCServices/*.xpc "$APP/Contents/Frameworks/Sparkle.framework"/Versions/*/Updater.app; do
  [ -e "$nested" ] || continue
  codesign --force --sign - "$nested"
done
codesign --force --sign - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP/Contents/MacOS/StickySide"
codesign --force --sign - "$APP"
# D1 校验：framework 与 App 的签名均须通过；--deep 递归验内嵌签名，坏了构建直接失败。
codesign -v "$APP/Contents/Frameworks/Sparkle.framework"
codesign -v --deep "$APP"
echo "built: $(pwd)/$APP"
