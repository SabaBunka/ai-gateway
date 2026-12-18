# AI Gateway 開発指示

## README.md の編集

README.md の編集は、ユーザーから明示的に指示されていない限り、事前に理由と変更内容を説明し、確認を得る。

## 保存データの移行・互換処理

開発中のため、既存の保存データの引き継ぎは不要。
明示的な依頼がない限り、旧キー・旧形式・旧保存先への互換処理や移行処理は追加しない。
必要な場合は、実装前に対象・影響・方針を説明し、承認を得る。
再作成が必要なファイルやデータベースはユーザーに知らせる。

プロジェクト全体の破壊的な改修をしたほうが良い場合、事前の確認なしにそれを許容します。
既存構造の維持より、責務の整理と操作の一貫性を優先してください。

## 外部クライアントのコーディングエージェント向けのドキュメントの整合性を常に保つ

- 外部クライアントに影響する変更は、[外部クライアント向け接続仕様書](docs/AI_GATEWAY_INTEGRATION.md)、`Examplesフォルダ下` も同時更新する。
- `外部クライアント向け接続仕様書`:
  - 他プロジェクトのコーディングエージェントが仕様書だけで接続を実装・保守・検証できるよう、接続条件・公開プロトコル・応答の意味・表示要件・エラー対応・クライアント側の検証に必要な情報を簡潔に記す。
  - 記載前に「この情報によってクライアントの実装や判断が変わるか」を確認し、変わらない情報は追加しない。追記は既存の説明へ統合し、重複や不要になった説明も整理する。
  - Gateway本体の内部構造・管理用モジュールや型・認証情報の保存や確認処理・Console設定の初期状態・上流APIやCLIの呼び出し方式・本体開発用のビルドや検証手順は記載しない。
  - 内部事情に起因する制約でも、クライアントに影響する場合は、観測できる動作・制約と必要な対応だけを記す。クライアントに必要な条件とAI Gateway本体の要件を混同しない。
- `Examplesフォルダ下`:
  - AI Gatewayに接続する外部クライアントのコーディングエージェント向けの接続実装サンプル。

## 責務分離

- 公開契約は `GatewayProtocol`、通信は `GatewayTransport`、外部Swiftクライアントは `GatewayClient`、Provider・認証は `GatewayCore` に置く。SwiftUI・AppKitを公開契約や生成コアへ持ち込まない。
- サービスとConsoleで共有する設定型は `GatewayConfiguration` に置き、外部クライアント向けの公開契約へ含めない。`GatewayCore` は `GatewayManagement`・Consoleへ依存しない。
- 管理XPCの契約・クライアント・サービス登録・設定保存要求の制御は `GatewayManagement`、管理UIは `AIGatewayConsole`、サービスの起動と管理XPCの受付・要求の解釈は `AIGatewayService` に置く。
- `AI Gateway Console.app` にConsoleとサービスを同梱する。Consoleは必要なときだけ起動し、終了時は最後の編集を保存する。Consoleの終了・管理XPC切断でサービスを停止しない。

## 生成・キャンセル

- 生成要求は独立したTaskで処理し、実行の排他は同一会話に限る。サービス全体・Provider全体の生成ロック、MainActor上の通信解析、要求ごとのHTTPセッション生成は禁止。
- cancel・切断・期限切れは対象要求だけに伝播する。通常のcancelでHTTPセッションやCodexプロセス全体を終了しない。

## セキュリティ・データ管理

- 外部ソケットでは認証情報の取得・変更、任意URL・CLIパスの指定を受け付けない。管理操作は署名要件を検証したGateway設定UIからのXPCに限定する。
- キー・トークン・ログインURL・上流の生レスポンス・入力出力全文をログへ出さない。保存済みAPIキーをUIへ読み返さない。
- 既存ユーザーデータを自動削除しない。

## 整形・テスト

- 個人用途のアプリのため、テストコードは主要な動作と変更に伴う重要な不具合を確認できる必要最小限にとどめる。網羅性や厳密さを過度に追求せず、軽微な変更に対する不要なテスト追加や複雑なテスト基盤の導入を避ける。
- 変更したSwiftファイルだけを、ルートの設定で整形する：`xcrun swift-format format --in-place --configuration .swift-format`。
- テストは `CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache swift test --disable-sandbox`。実Keychain・個人のCodex設定・UserDefaultsへ書かず、メモリ保存と一時ディレクトリを注入する。
- Rust接続例の変更時は `cargo fmt --manifest-path Examples/Rust/Cargo.toml` と `cargo test --locked --manifest-path Examples/Rust/Cargo.toml` を実行し、接続仕様書との整合性を確認する。実IPCの検証は、ビルド済みバイナリの絶対パスを `AI_GATEWAY_RUST_EXAMPLE` に指定してSwiftテストを実行する。詳細は [README](README.md) を参照する。

## 開発環境・起動・配布

- 開発環境はmacOS 15以上・Swift 6.2以上。`Scripts/build-app.sh` で設定アプリ・サービスを同梱し、署名とLaunchAgent登録は実機で確認する。配布対象は非Sandboxアプリ。
- サービス単独起動は `swift run AIGatewayService --foreground`。管理XPCを利用する設定アプリは署名済み `.app` から起動する。`--no-discovery`・`--verify-service`・`--restart-service` はdebugビルド限定。

## Git コミット

コミットは指示が無い限り行わない。
コミットメッセージは日本語で、Conventional Commits の「type(scope): 説明」形式に従う。
scope は省略可。破壊的変更には「type!:」または「type(scope)!:」を使用する。

type は変更ファイルの種類ではなく、変更の目的で判断する。

type:

- feat: 新しい機能・振る舞いの追加
- fix: 不具合修正
- docs: ドキュメント変更
- refactor: 動作を変えないコード改善
- style: コード整形
- ui: UI デザイン・見た目の変更
- perf: 性能改善
- test: テスト変更
- build: ビルド・依存関係変更
- ci: CI 設定変更
- chore: 他に該当しない保守作業

注意:

- feat は機能追加のみ。既存コードの整理や typo 修正には使わない。
- style はコード整形のみ。UI・CSS の見た目変更には使わない。
- 複数の変更は主目的で分類し、独立した変更は可能な限り分割する。
