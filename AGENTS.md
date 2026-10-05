# AI Gateway 開発指示

- チャットでの応答とソースコードのコメントは日本語で書く。
- 外部クライアントに影響する変更は `docs/AI_GATEWAY_INTEGRATION.md` も必ず同時に更新する。この文書だけで別プロジェクトから接続実装を完了できる状態を保つ。
- 公開契約は `GatewayProtocol`、通信は `GatewayTransport`、外部Swiftクライアントは `GatewayClient`、Provider・認証は `GatewayCore` に置く。SwiftUI・AppKitを公開契約や生成コアへ持ち込まない。
- 生成要求は独立したTaskで処理する。サービス全体・Provider全体の生成ロック、MainActor上の通信解析、要求ごとのHTTPセッション生成は禁止。同一会話の重複実行だけを拒否する。
- cancel・切断・期限切れは対象要求だけに伝播する。通常のcancelでHTTPセッションやCodexプロセス全体を終了しない。
- 外部ソケットでは認証情報の取得・変更、任意URL・CLIパスの指定を受け付けない。管理操作は署名要件を検証したGateway設定UIからのXPCに限定する。
- キー・トークン・ログインURL・上流の生レスポンス・入力出力全文をログへ出さない。保存済みAPIキーをUIへ読み返さない。
- 開発中のため旧形式・旧キー・旧保存先への互換処理やデータ移行を追加しない。既存ユーザーデータを自動削除しない。
- Swiftの初期化子ではプロパティ代入に `self.` を明示する。日本語のTextEditorには `.font(.body)` を付ける。
- 変更したSwiftファイルだけを、ルートの `.swift-format` を使って `xcrun swift-format format --in-place --configuration .swift-format` で整形する。
- テストは `CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache swift test --disable-sandbox`。実Keychain・個人のCodex設定・UserDefaultsへ書かず、メモリ保存と一時ディレクトリを注入する。
- `Scripts/build-app.sh` で設定アプリ・サービスを同梱する。直接配布の非Sandboxアプリを対象とし、署名とLaunchAgent登録は実機で確認する。
- コミットメッセージは日本語のConventional Commits形式。関係のない変更を混ぜず、公開仕様・対応テストを同じコミットに含める。
