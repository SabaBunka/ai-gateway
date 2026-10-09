# AI Gateway 開発指示

- チャットでの応答とソースコードのコメントは日本語で書く。
- 外部クライアントに影響する変更時は、 [外部アプリ向け接続仕様書](docs/AI_GATEWAY_INTEGRATION.md) を必ず同時更新し、この文書だけで他プロジェクトから接続実装できる状態を保つ。
- `外部アプリ向け接続仕様書` は、接続実装に必要な公開契約・制約・失敗時の扱い・最小例に絞り、必要十分かつ簡潔に保つ。更新は既存の説明へ統合し、重複を整理する。完全なサンプルコード・ビルド手順・管理UIの詳細はExamplesやREADMEへの参照にし、本文へ複製しない。
- 公開契約は `GatewayProtocol`、通信は `GatewayTransport`、外部Swiftクライアントは `GatewayClient`、Provider・認証は `GatewayCore` に置く。SwiftUI・AppKitを公開契約や生成コアへ持ち込まない。
- 管理XPCの契約・クライアント・サービス登録・設定保存の制御は `GatewayManagement`、設定UIは `AIGateway`、サービスの起動と管理XPCの受付は `AIGatewayService` に置く。
- 生成要求は独立したTaskで処理する。サービス全体・Provider全体の生成ロック、MainActor上の通信解析、要求ごとのHTTPセッション生成は禁止。同一会話の重複実行だけを拒否する。
- cancel・切断・期限切れは対象要求だけに伝播する。通常のcancelでHTTPセッションやCodexプロセス全体を終了しない。
- 外部ソケットでは認証情報の取得・変更、任意URL・CLIパスの指定を受け付けない。管理操作は署名要件を検証したGateway設定UIからのXPCに限定する。
- キー・トークン・ログインURL・上流の生レスポンス・入力出力全文をログへ出さない。保存済みAPIキーをUIへ読み返さない。
- 開発中のため旧形式・旧キー・旧保存先への互換処理やデータ移行を追加しない。既存ユーザーデータを自動削除しない。
- 変更したSwiftファイルだけを、ルートの `.swift-format` を使って `xcrun swift-format format --in-place --configuration .swift-format` で整形する。
- テストは `CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache swift test --disable-sandbox`。実Keychain・個人のCodex設定・UserDefaultsへ書かず、メモリ保存と一時ディレクトリを注入する。
- Rust接続例の変更時は `cargo fmt --manifest-path Examples/Rust/Cargo.toml` と `cargo test --locked --manifest-path Examples/Rust/Cargo.toml` を実行し、`外部アプリ向け接続仕様書` の契約・使用例・参照リンクとの整合性も確認する。実IPCの検証はビルド済みバイナリの絶対パスを `AI_GATEWAY_RUST_EXAMPLE` に指定してSwiftテストを実行する。
- `Scripts/build-app.sh` で設定アプリ・サービスを同梱する。直接配布の非Sandboxアプリを対象とし、署名とLaunchAgent登録は実機で確認する。
- 開発環境はmacOS 15以上・Swift 6.2以上。サービス単独起動は `swift run AIGatewayService --foreground` とし、管理XPCを利用する設定アプリは署名済み `.app` から起動する。`--no-discovery`・`--verify-service`・`--restart-service` はdebugビルド限定。
- コミットメッセージは日本語のConventional Commits形式。関係のない変更を混ぜず、公開仕様・対応テストを同じコミットに含める。
