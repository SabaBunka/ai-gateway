# AI Gateway

同じMacの複数アプリでOpenAI API・Gemini API・ChatGPTサブスクを共有するローカルサービスです。認証・モデル・生成・共通設定をまとめて管理します。

## 導入

macOS 15以上とSwift 6.2以上を利用できるXcodeが必要です。以下のコマンドはリポジトリのルートで実行します。

```sh
./Scripts/build-app.sh
open 'AI Gateway.app'
```

署名証明書の既定値は`Clippika Local Development`。別の証明書は`AI_GATEWAY_CODESIGN_IDENTITY`で指定します。

1. アプリを安定した場所へ配置し、「サービスを有効にする」を押します。必要に応じてシステム設定でバックグラウンド実行を許可します。
2. 「稼働中」を確認し、APIキーまたはChatGPTログインを設定します。
3. 「接続確認・モデル一覧を更新」を実行します。

ChatGPTサブスクにはCodex CLIが必要です。自動検出できない場合は設定画面で実行ファイルを指定してください。認証・設定はGateway専用で、既存のClippikaや通常のCodexから取り込みません。

共有設定は自動保存されます。保存失敗時は「保存を再試行」、接続失敗時は「サービスを停止・解除」してから再度有効にしてください。

debugビルドでは`'AI Gateway.app/Contents/MacOS/AIGateway' --verify-service`で接続確認、`--restart-service`で再登録できます。成功時は終了値0、失敗時は1です。

## クライアント

外部クライアントとの接続に関する詳細は、[外部クライアント向け接続仕様書](docs/AI_GATEWAY_INTEGRATION.md)を参照してください。同梱の接続例は以下で実行できます。

```sh
swift run GatewayExample
cargo run --manifest-path Examples/Rust/Cargo.toml
```

開発用のサービス単独起動は`swift run AIGatewayService --foreground`。管理XPC・認証設定の編集には署名済みアプリとLaunchAgentを使います。

## 検証

テストは一時ディレクトリとメモリ認証を使い、個人のKeychain・Codex設定を変更しません。Unix socketと子プロセスを利用できる環境で実行してください。

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache swift test --disable-sandbox
```

ローカルのCodex CLIで初期化・thread作成、Rust例で実IPCも検証する場合は以下を実行します。ログイン・API課金は行いません。初回のRust依存取得時は`--offline`を外してください。

```sh
CARGO_TARGET_DIR=/private/tmp/ai-gateway-rust-target cargo build --offline --manifest-path Examples/Rust/Cargo.toml
AI_GATEWAY_TEST_CODEX=1 \
AI_GATEWAY_RUST_EXAMPLE=/private/tmp/ai-gateway-rust-target/debug/ai-gateway-example \
CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache \
swift test --disable-sandbox
```

管理XPCの疎通と異なる署名の拒否は、一時LaunchAgentで検証します。既存Gatewayが動作中なら中断し、終了時に一時サービスを解除します。認証・永続設定は変更しません。

```sh
./Scripts/build-app.sh debug
./Scripts/verify-management.sh
```

実機では、導入手順に沿ったSMAppService登録・OSの許可・通常起動と、実アカウントのモデル一覧・stream生成を別途確認してください。配布時はDeveloper IDでの署名・公証も確認します。
