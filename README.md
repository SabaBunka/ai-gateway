# AI Gateway

同じMacの複数アプリからOpenAI API・Gemini API・ChatGPTサブスクを共有するローカルサービスです。認証情報、Provider通信、streaming、モデル情報、共通設定をGatewayが所有します。

## 開発と導入

macOS 15以上、Swift 6.2以上を利用できるXcodeが必要です。SwiftPMで依存を取得してビルドします。

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache swift test --disable-sandbox
./Scripts/build-app.sh
open 'AI Gateway.app'
```

既定の署名証明書は `Clippika Local Development`。別の証明書は `AI_GATEWAY_CODESIGN_IDENTITY` で指定します。ローカルの一時確認用には `AI_GATEWAY_CODESIGN_IDENTITY=- ./Scripts/build-app.sh debug` でad-hoc署名できます。配布時は安定したコード署名証明書を使用してください。

アプリを安定した場所へ配置し、設定画面で「サービスを有効にする」を押します。macOSが許可を求めた場合は「システム設定」からバックグラウンド実行を許可します。その後、APIキーまたはChatGPTログインを設定し、「接続確認・モデル一覧を更新」を実行します。既存のClippikaや通常のCodexの認証・設定は取り込みません。

ChatGPTサブスクにはCodex CLIが必要です。自動検出できない場合はGateway設定で実行ファイルを指定してください。保存先はGateway専用で、通常のCodex設定を引き継ぎません。

設定画面の「Codex CLI実行ファイル」には自動検出／手動指定の区別と「適用中のパス」を表示します。パスは選択・コピーできます。CLIパスとProviderの共有設定は変更後に自動保存し、保存中・保存済み・失敗を表示します。サービス、Provider接続、ChatGPTログイン／APIキーの状態は色とアイコン付きで強調表示します。

文字入力は約400msの待ち時間でまとめて保存します。保存中に追加変更しても最後の設定を反映し、状態の読み直しで編集中の設定を戻しません。アプリ終了やサービス停止の際は保存完了を待ちます。保存・反映を確認できない場合は終了を中止し、「保存を再試行」からやり直せます。

## クライアント

[外部アプリ向け接続仕様](docs/AI_GATEWAY_INTEGRATION.md)だけでSwift／Rustクライアントを実装できます。Swift接続例は `swift run GatewayExample`、Rust接続例は `cargo run --manifest-path Examples/Rust/Cargo.toml`。

サービスだけを開発中に動かす場合は `swift run AIGatewayService --foreground`。このモードは管理XPCを公開せず、認証設定を編集できません。通常の利用は署名済みアプリとLaunchAgentを使用します。

共有サービスの「登録済み」は稼働確認前の状態です。管理接続に成功すると「稼働中」、状態取得に失敗すると「登録済み・接続失敗」と表示します。接続失敗時は「サービスを停止・解除」してから再度有効にしてください。

debugビルドでは、同梱実行ファイルの`--verify-service`で登録済みサービスへの接続を確認できます。`--restart-service`は登録を解除してから登録し直し、設定画面と同じ処理で接続を確認します。認証操作は行わず、成功時は終了値0、失敗時は1を返します。

```sh
'AI Gateway.app/Contents/MacOS/AIGateway' --verify-service
'AI Gateway.app/Contents/MacOS/AIGateway' --restart-service
```

## 検証

テストは一時ディレクトリとメモリ認証を使います。Unix socket・子プロセスを禁止する実行環境では、その制限を解除して実行してください。クリップボード・個人のKeychain・個人のCodex保存先へテストデータを書きません。

`AI_GATEWAY_TEST_CODEX=1`を指定すると実Codex CLIで初期化と独立thread作成も検証します。API課金や実アカウントへのログインは行いません。Rust例のビルド後、`AI_GATEWAY_RUST_EXAMPLE=/絶対パス/ai-gateway-example`をテストに渡すとRustからの実IPCも確認します。

以下はリポジトリのルートで実行します。初回のRust依存取得時は`--offline`を外してください。実Codex CLIの検証にはローカルのCodex CLIが必要です。

```sh
CARGO_TARGET_DIR=/private/tmp/ai-gateway-rust-target cargo build --offline --manifest-path Examples/Rust/Cargo.toml
AI_GATEWAY_TEST_CODEX=1 \
AI_GATEWAY_RUST_EXAMPLE=/private/tmp/ai-gateway-rust-target/debug/ai-gateway-example \
CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache \
swift test --disable-sandbox
```

署名付きのdebugアプリで`./Scripts/verify-management.sh`を実行すると、独立した一時LaunchAgentを起動し、管理XPCの疎通と署名が異なるクライアントの拒否を検証します。既存Gatewayが動作中の場合は中断します。終了時に一時サービスを解除し、認証・永続設定を変更しません。この検証はSMAppServiceのユーザー承認操作とは別です。

```sh
./Scripts/build-app.sh debug
./Scripts/verify-management.sh
```

自動テストと一時LaunchAgentの検証だけでは、通常のサービス登録や実アカウントでの推論、配布を確認できません。実機では以下を別途確認してください。

- アプリを安定した場所に配置し、設定画面からSMAppServiceを有効にする。必要なバックグラウンド許可を行い、通常のLaunchAgentから起動したサービスが「稼働中」と表示されることを確認する。debugビルドでは`--verify-service`でも確認できる。
- GatewayでAPIキーまたはChatGPTログインを設定し、実アカウントのモデル一覧とstream生成を確認する。
- 配布時はDeveloper IDでの署名・公証を確認する。
