#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$#" -gt 1 ]; then
  printf '%s\n' '使用方法: Scripts/build-app.sh [debug|release]' >&2
  exit 1
fi
configuration="${1:-release}"
identity="${AI_GATEWAY_CODESIGN_IDENTITY:-Clippika Local Development}"
case "$configuration" in
  debug|release) ;;
  *) printf '%s\n' '使用方法: Scripts/build-app.sh [debug|release]' >&2; exit 1 ;;
esac
if [ "$identity" != "-" ] && ! security find-identity -v -p codesigning |
  grep -F -e "\"$identity\"" -e " $identity " >/dev/null; then
  printf '署名証明書が見つかりません: %s\n' "$identity" >&2
  printf '%s\n' 'AI_GATEWAY_CODESIGN_IDENTITYで証明書を指定してください。ローカルの一時検証には「-」でad-hoc署名も指定できます。' >&2
  exit 1
fi

cache="${TMPDIR:-/tmp}/ai-gateway-module-cache"
mkdir -p "$cache"
CLANG_MODULE_CACHE_PATH="$cache" swift build --disable-sandbox --package-path "$root" --configuration "$configuration"
bin_path=$(CLANG_MODULE_CACHE_PATH="$cache" swift build --disable-sandbox --package-path "$root" --configuration "$configuration" --show-bin-path)
staging=$(mktemp -d "$root/.build/gateway-app.XXXXXX")
trap 'rm -rf "$staging"' EXIT
trap 'exit 1' HUP INT TERM
app="$staging/AI Gateway Console.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/LaunchAgents"
cp "$bin_path/AIGatewayConsole" "$app/Contents/MacOS/AIGatewayConsole"
helper="$app/Contents/Helpers/AIGatewayMenuBar.app"
mkdir -p "$helper/Contents/MacOS"
cp "$bin_path/AIGatewayMenuBar" "$helper/Contents/MacOS/AIGatewayMenuBar"
cat > "$helper/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AIGatewayMenuBar</string>
<key>CFBundleIdentifier</key><string>com.ai-gateway.menubar</string>
<key>CFBundleName</key><string>AI Gateway Usage</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$bin_path/AIGatewayService" "$app/Contents/MacOS/AIGatewayService"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDisplayName</key><string>AI Gateway Console</string>
<key>CFBundleExecutable</key><string>AIGatewayConsole</string>
<key>CFBundleIdentifier</key><string>com.ai-gateway.console</string>
<key>CFBundleName</key><string>AI Gateway Console</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>許可したLAN内の機器にNTPでMacの時刻を配信します。</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -insert AIGatewayBuildConfiguration -string "$configuration" "$app/Contents/Info.plist"
cat > "$app/Contents/Library/LaunchAgents/com.ai-gateway.console.agent.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.ai-gateway.console.agent</string>
<key>BundleProgram</key><string>Contents/MacOS/AIGatewayService</string>
<key>MachServices</key><dict><key>com.ai-gateway.management</key><true/><key>com.ai-gateway.management.menubar</key><true/></dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>ThrottleInterval</key><integer>5</integer>
</dict></plist>
PLIST
codesign --force --sign "$identity" "$helper"
codesign --force --sign "$identity" --identifier com.ai-gateway.service "$app/Contents/MacOS/AIGatewayService"
# 実行ファイルが変わったら登録plistも変え、SMAppServiceの起動制約を更新します。
service_cdhash=$(codesign -d --verbose=4 "$app/Contents/MacOS/AIGatewayService" 2>&1 | sed -n 's/^CDHash=//p')
if [ -z "$service_cdhash" ]; then
  printf '%s\n' 'サービスの署名ハッシュを取得できませんでした。' >&2
  exit 1
fi
plutil -insert EnvironmentVariables -json '{}' "$app/Contents/Library/LaunchAgents/com.ai-gateway.console.agent.plist"
plutil -insert EnvironmentVariables.AI_GATEWAY_BUILD_ID -string "$service_cdhash" \
  "$app/Contents/Library/LaunchAgents/com.ai-gateway.console.agent.plist"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
plutil -lint "$app/Contents/Info.plist" "$app/Contents/Library/LaunchAgents/com.ai-gateway.console.agent.plist"
rm -rf "$root/AI Gateway Console.app"
mv "$app" "$root/AI Gateway Console.app"
printf '%s\n' "$root/AI Gateway Console.app"
