#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$#" -ne 0 ]; then
  printf '%s\n' '使用方法: Scripts/verify-management.sh' >&2
  exit 1
fi
identity="${AI_GATEWAY_CODESIGN_IDENTITY:-Clippika Local Development}"
app="$root/AI Gateway Console.app"
uid=$(id -u)
label="com.ai-gateway.smoke.$uid"
domain="gui/$uid"
socket="/private/tmp/ai-gateway-$uid/gateway.sock"
if [ -e "$socket" ] || launchctl print "$domain/com.ai-gateway.console.agent" >/dev/null 2>&1; then
  printf '%s\n' '既存Gatewayを停止・解除してから検証してください。検証は既存サービスを変更しません。' >&2
  exit 1
fi
if [ "$identity" = "-" ]; then
  printf '%s\n' 'この検証には同じ署名証明書で署名したアプリとprobeが必要です。' >&2
  exit 1
fi
if [ ! -f "$app/Contents/Info.plist" ] || [ ! -x "$app/Contents/MacOS/AIGatewayService" ]; then
  printf '%s\n' '先にScripts/build-app.sh debugで署名済みAI Gateway Console.appを作成してください。' >&2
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
temporary=$(mktemp -d "/private/tmp/gateway-management.XXXXXX")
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
import ServiceManagement
import Darwin

@objc protocol ProbeInterface {
  func perform(_ method: String, payload: Data, reply: @escaping (Data) -> Void)
}
let registration = CommandLine.arguments.contains("--register-agent")
  ? SMAppService.agent(plistName: "com.ai-gateway.console.agent.plist") : nil
func finish(_ result: Int32) -> Never {
  if let registration {
    do { try registration.unregister() } catch { exit(6) }
  }
  exit(result)
}
if let registration {
  do { try registration.register() } catch { exit(6) }
  guard registration.status == .enabled else { finish(6) }
  // 登録状態を残して起動ジョブだけを外し、接続不能からの自動修復を検証します。
  let unload = Process()
  unload.executableURL = URL(fileURLWithPath: "/bin/launchctl")
  unload.arguments = ["bootout", "gui/\(getuid())/com.ai-gateway.console.agent"]
  do { try unload.run() } catch { finish(8) }
  unload.waitUntilExit()
  guard unload.terminationStatus == 0, registration.status == .enabled else { finish(8) }
  let console = Process()
  console.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    .deletingLastPathComponent().appendingPathComponent("AIGatewayConsole")
  console.arguments = ["--verify-service"]
  do { try console.run() } catch { finish(8) }
  console.waitUntilExit()
  guard console.terminationStatus == 0 else { finish(8) }
}
var code: SecStaticCode?
var requirement: SecRequirement?
var text: CFString?
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
  let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
  SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
  let requirement, SecRequirementCopyString(requirement, [], &text) == errSecSuccess,
  let text else { finish(4) }
let connection = NSXPCConnection(machServiceName: "com.ai-gateway.management")
connection.setCodeSigningRequirement(text as String)
connection.remoteObjectInterface = NSXPCInterface(with: ProbeInterface.self)
connection.resume()
let proxy = connection.remoteObjectProxyWithErrorHandler { _ in finish(3) } as! ProbeInterface
proxy.perform("health", payload: Data("{}".utf8)) { data in
  guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let result = value["result"] as? [String: Any], result["protocolVersion"] as? Int == 2 else { finish(4) }
  // 同じ署名の旧コピーを誤って起動しても疎通成功とは判定しません。
  var buffer = [CChar](repeating: 0, count: 4096)
  guard proc_pidpath(connection.processIdentifier, &buffer, UInt32(buffer.count)) > 0,
    URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
      == url.resolvingSymlinksInPath() else { finish(7) }
  finish(0)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 8) { finish(5) }
dispatchMain()
SWIFT
xcrun swiftc -target "$(uname -m)-apple-macosx15.0" -module-cache-path "$temporary/cache" "$temporary/Probe.swift" -o "$temporary/Probe"
cp "$temporary/Probe" "$temporary/UntrustedProbe"
cp "$temporary/Probe" "$temporary/OtherAppProbe"
codesign --force --sign "$identity" --identifier com.ai-gateway.console "$temporary/Probe"
codesign --force --sign "$identity" --identifier com.ai-gateway.other "$temporary/OtherAppProbe"
# 実際のSMAppServiceでも登録し、起動した実行ファイルの場所まで確認します。
registered_app="$temporary/AI Gateway Console.app"
ditto "$app" "$registered_app"
cp "$temporary/Probe" "$registered_app/Contents/MacOS/RegistrationProbe"
plutil -insert ProgramArguments -json '["Contents/MacOS/AIGatewayService","--no-discovery"]' \
  "$registered_app/Contents/Library/LaunchAgents/com.ai-gateway.console.agent.plist"
codesign --force --sign "$identity" "$registered_app"
if "$registered_app/Contents/MacOS/RegistrationProbe" \
  "$registered_app/Contents/MacOS/AIGatewayService" --register-agent; then
  :
else
  result=$?
  printf 'SMAppServiceの登録・起動先・疎通の検証に失敗しました（終了値 %s）。\n' "$result" >&2
  exit "$result"
fi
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
for probe in UntrustedProbe OtherAppProbe; do
  "$temporary/$probe" "$app/Contents/MacOS/AIGatewayService"
  result=$?
  if [ "$result" != 3 ]; then
    printf '許可していないクライアントの拒否に失敗しました（%s、終了値 %s）。\n' "$probe" "$result" >&2
    exit 1
  fi
done
set -e
printf '%s\n' 'SMAppServiceの登録・起動先と接続不能時の修復、管理XPCの疎通、異なる署名・別アプリ識別子の拒否を確認しました。'
