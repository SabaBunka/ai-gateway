#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$#" -ne 0 ]; then
  printf '%s\n' '使用方法: Scripts/verify-management.sh' >&2
  exit 1
fi
identity="${AI_GATEWAY_CODESIGN_IDENTITY:-Clippika Local Development}"
app="$root/AI Gateway.app"
uid=$(id -u)
label="com.ai-gateway.smoke.$uid"
domain="gui/$uid"
socket="/private/tmp/ai-gateway-$uid/gateway.sock"
if [ -e "$socket" ] || launchctl print "$domain/com.ai-gateway.service" >/dev/null 2>&1; then
  printf '%s\n' '既存Gatewayを停止・解除してから検証してください。検証は既存サービスを変更しません。' >&2
  exit 1
fi
if [ "$identity" = "-" ]; then
  printf '%s\n' 'この検証には同じ署名証明書で署名したアプリとprobeが必要です。' >&2
  exit 1
fi
if [ ! -f "$app/Contents/Info.plist" ] || [ ! -x "$app/Contents/MacOS/AIGatewayService" ]; then
  printf '%s\n' '先にScripts/build-app.sh debugで署名済みAI Gateway.appを作成してください。' >&2
  exit 1
fi
if ! security find-identity -v -p codesigning |
  grep -F -e "\"$identity\"" -e " $identity " >/dev/null; then
  printf '署名証明書が見つかりません: %s\n' "$identity" >&2
  printf '%s\n' 'ビルド時と同じAI_GATEWAY_CODESIGN_IDENTITYを指定してください。' >&2
  exit 1
fi
configuration=$(/usr/libexec/PlistBuddy -c 'Print :AIGatewayBuildConfiguration' "$app/Contents/Info.plist")
if [ "$configuration" != debug ]; then
  printf '%s\n' 'この検証には認証検出を停止できるdebugビルドが必要です。' >&2
  exit 1
fi
codesign --verify --deep --strict "$app"
temporary=$(mktemp -d "${TMPDIR:-/tmp}/gateway-management.XXXXXX")
loaded=0
cleanup() {
  if [ "$loaded" = 1 ]; then launchctl bootout "$domain/$label" >/dev/null 2>&1 || true; fi
  rm -rf "$temporary"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cat > "$temporary/Probe.swift" <<'SWIFT'
import Foundation
import Security

@objc protocol ProbeInterface {
  func perform(_ method: String, payload: Data, reply: @escaping (Data) -> Void)
}
var code: SecStaticCode?
var requirement: SecRequirement?
var text: CFString?
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
  let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
  SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
  let requirement, SecRequirementCopyString(requirement, [], &text) == errSecSuccess,
  let text else { exit(4) }
let connection = NSXPCConnection(machServiceName: "com.ai-gateway.management")
connection.setCodeSigningRequirement(text as String)
connection.remoteObjectInterface = NSXPCInterface(with: ProbeInterface.self)
connection.resume()
let proxy = connection.remoteObjectProxyWithErrorHandler { _ in exit(3) } as! ProbeInterface
proxy.perform("health", payload: Data("{}".utf8)) { data in
  guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let result = value["result"] as? [String: Any], result["protocolVersion"] as? Int == 1 else { exit(4) }
  exit(0)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 8) { exit(5) }
dispatchMain()
SWIFT
xcrun swiftc -target "$(uname -m)-apple-macosx15.0" -module-cache-path "$temporary/cache" "$temporary/Probe.swift" -o "$temporary/Probe"
cp "$temporary/Probe" "$temporary/UntrustedProbe"
codesign --force --sign "$identity" --identifier com.ai-gateway.app "$temporary/Probe"
python3 - "$app/Contents/MacOS/AIGatewayService" "$label" "$temporary/agent.plist" <<'PY'
import plistlib, sys
with open(sys.argv[3], 'wb') as output:
    plistlib.dump({'Label': sys.argv[2], 'Program': sys.argv[1],
                  'ProgramArguments': ['Contents/MacOS/AIGatewayService', '--no-discovery'],
                  'MachServices': {'com.ai-gateway.management': True}, 'RunAtLoad': True}, output)
PY
launchctl bootstrap "$domain" "$temporary/agent.plist"
loaded=1
"$temporary/Probe" "$app/Contents/MacOS/AIGatewayService"
set +e
"$temporary/UntrustedProbe" "$app/Contents/MacOS/AIGatewayService"
result=$?
set -e
if [ "$result" != 3 ]; then
  printf '署名の異なるクライアント拒否の検証に失敗しました（終了値 %s）。\n' "$result" >&2
  exit 1
fi
printf '%s\n' '署名済み管理XPCの疎通と異なる署名の拒否を確認しました。'
