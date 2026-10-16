# 外部クライアントの接続例

接続契約は[外部クライアント向け接続仕様書](../docs/AI_GATEWAY_INTEGRATION.md)を参照してください。`Rust/`は単一要求の接続例で、並行配送・キャンセル・再接続は実装していません。Swiftの例は[GatewayExample](../Sources/GatewayExample/main.swift)です。

`providers.list`の`models`には、Consoleの「使用可能モデル一覧」でチェックしたモデルだけが含まれます。初期状態と新規取得モデルはすべてオンです。モデルの選択・検索はこの一覧を対象にし、一覧外のIDを直接指定しません。全解除時は空配列になり、モデル省略でも`model_unavailable`になります。設定を変更したら一覧を再取得してください。サンプルの生成はモデルを省略して、公開中の共有既定モデルを使います。

生成要求は常駐するAI Gateway Serviceへ送ります。認証・共有設定・サービスの有効化はAI Gateway Consoleで行い、Consoleの起動状態に依存せず接続します。接続できない場合はConsoleへ案内してください。管理XPCやProvider SDKをクライアントへ組み込む必要はありません。

Consoleはbundle identifier `com.ai-gateway.console`で探し、アプリの配置先を固定しません。macOSのSwiftアプリで利用者の操作から開く例です。AppKitを利用する部分はクライアントのUI層に置いてください。

```swift
import AppKit

@MainActor
func openGatewayConsole() throws {
  guard let url = NSWorkspace.shared.urlForApplication(
    withBundleIdentifier: "com.ai-gateway.console")
  else {
    throw NSError(domain: "GatewayConsole", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "AI Gateway Consoleをインストールしてください。"])
  }
  NSWorkspace.shared.openApplication(at: url, configuration: .init())
}
```

Consoleを開くだけではサービスは有効化されません。未登録の場合は「サービスを有効にする」を案内してください。Consoleを閉じてもサービスは動き続けます。
