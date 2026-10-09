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
app="$staging/AI Gateway.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/LaunchAgents"
cp "$bin_path/AIGateway" "$app/Contents/MacOS/AIGateway"
cp "$bin_path/AIGatewayService" "$app/Contents/MacOS/AIGatewayService"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDisplayName</key><string>AI Gateway</string>
<key>CFBundleExecutable</key><string>AIGateway</string>
<key>CFBundleIdentifier</key><string>com.ai-gateway.app</string>
<key>CFBundleName</key><string>AI Gateway</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -insert AIGatewayBuildConfiguration -string "$configuration" "$app/Contents/Info.plist"
cat > "$app/Contents/Library/LaunchAgents/com.ai-gateway.service.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.ai-gateway.service</string>
<key>BundleProgram</key><string>Contents/MacOS/AIGatewayService</string>
<key>MachServices</key><dict><key>com.ai-gateway.management</key><true/></dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>ThrottleInterval</key><integer>5</integer>
</dict></plist>
PLIST
codesign --force --sign "$identity" --identifier com.ai-gateway.service "$app/Contents/MacOS/AIGatewayService"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
plutil -lint "$app/Contents/Info.plist" "$app/Contents/Library/LaunchAgents/com.ai-gateway.service.plist"
rm -rf "$root/AI Gateway.app"
mv "$app" "$root/AI Gateway.app"
printf '%s\n' "$root/AI Gateway.app"
