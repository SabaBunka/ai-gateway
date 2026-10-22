# AI Gateway

同じMacの複数アプリでOpenAI API・Gemini API・ChatGPTサブスクを共有するローカルサービスです。認証・モデル・生成・共通設定をまとめて管理します。

常駐する **AI Gateway Service** と、必要なときだけ開く管理アプリ **AI Gateway Console** を、一つの `AI Gateway Console.app` に同梱します。Consoleはサービスの状態確認・設定・有効化と解除を担当し、生成処理・認証情報・設定の永続化はサービスが担当します。

## 導入

macOS 15以上とSwift 6.2以上を利用できるXcodeが必要です。以下のコマンドはリポジトリのルートで実行します。

```sh
./Scripts/build-app.sh
open 'AI Gateway Console.app'
```

署名証明書の既定値は`Clippika Local Development`。別の証明書は`AI_GATEWAY_CODESIGN_IDENTITY`で指定します。

1. `AI Gateway Console.app`を安定した場所へ配置し、Consoleで「サービスを有効にする」を押します。必要に応じてシステム設定でバックグラウンド実行を許可します。
2. 「稼働中」を確認し、APIキーまたはChatGPTログインを設定します。
3. 「接続確認・モデル一覧を更新」を実行します。
4. 接続とモデル取得の完了後、「使用可能モデル一覧…」でクライアントへ公開するモデルをチェックします。初期状態・新規取得モデルはすべてオンです。全選択・全解除もでき、チェック変更は即時に自動保存・反映されます。既定モデルの選択・検索は接続設定画面で、チェックしたモデルを対象に行います。

設定済みのProviderはサービス起動時に接続を確認し、確認が終わるとConsoleの接続状態とモデル一覧へ自動反映します。「状態を更新」を押す必要はありません。

許可を確認する場所は、システム設定の「一般」→「ログイン項目と機能拡張」にあるバックグラウンド実行の項目です。アクセシビリティ権限は不要です。「登録済み・接続失敗」はサービスへの管理XPC接続に失敗した状態で、バックグラウンド実行の許可だけでは接続成功を確認できません。管理XPCは、同梱のConsole実行ファイルの署名要件に一致する接続元だけを受け付けます。

ChatGPTサブスクにはCodex CLIが必要です。自動検出できない場合は設定画面で実行ファイルを指定してください。認証・設定はGateway専用で、既存のClippikaや通常のCodexから取り込みません。

共有設定は自動保存されます。保存失敗時は「保存を再試行」、接続失敗時は「サービスを停止・解除」してから再度有効にしてください。

Consoleを開くだけではサービスを登録・解除しません。有効化したサービスはログイン時に起動し、異常終了時は再起動します。Consoleの最後のウィンドウを閉じると最後の編集を保存してConsoleも終了しますが、サービスは動き続けます。終了時の保存に失敗した場合はConsoleを再表示し、編集を保持します。サービスを止めるには「サービスを停止・解除」を使います。

ChatGPTサブスク欄の「メニューバーの使用量表示」をオンにすると、接続済みの間だけ専用の `AIGatewayMenuBar.app` をサービスが起動します。初期値はオフ・更新間隔1分です。表示はCodex利用枠の5時間・1週間の残率で、取得できない枠は `—`、更新失敗時は最終値に警告印を付けます。右クリックから更新間隔（1・3・5・10・20・30・60分）の変更、「ログイン時に起動」の切り替え、表示オフができます。ログイン時の起動は初期値オフで、登録状態はmacOSが管理します。許可待ちの場合はシステム設定で許可してください。Consoleを閉じても表示は継続し、オフ・ログアウト・サービス停止で表示アプリも終了します。オン設定はログアウト後も保持され、再接続すると表示を再開します。スリープ復帰時は再取得します。

表示設定はサービスの設定保存先にある `usage-display.json` に保存し、Provider設定とは独立して更新します。表示ヘルパーは `Contents/Library/LoginItems` に同梱しますが、通常はサービスが子プロセスとして起動・監視します。「ログイン時に起動」をオンにするとmacOSのログイン項目にも登録され、二重起動は `$TMPDIR/com.ai-gateway.menubar/instance.lock` のロックで防ぎます（終了時にロックを解放し、ファイルは残します）。ログイン項目から起動しても、表示オフ・ChatGPT未接続・サービス接続失敗なら終了します。表示オフはログイン項目の登録状態を変更しません。専用XPC `com.ai-gateway.menubar` は同梱ヘルパーの署名を検証し、表示データ取得・表示設定変更・ログイン項目の切り替え・復帰時の更新要求だけを受け付けます。外部ソケットの契約は変更しません。

Consoleのbundle identifierは`com.ai-gateway.console`です。ソケット・設定保存先・Keychainの項目はAI Gateway全体に属し、Consoleの名称とは独立しています。

LaunchAgentの識別子と同梱plist名は`com.ai-gateway.console.agent`と`com.ai-gateway.console.agent.plist`です。Consoleの登録を旧管理アプリの登録と区別し、旧アプリがゴミ箱などに残っていても、そのサービスが起動対象に選ばれないようにします。

ビルド時にはサービスの署名ハッシュをLaunchAgentの`AI_GATEWAY_BUILD_ID`へ埋め込みます。再ビルドで実行ファイルが変わった場合にも登録plistを更新し、OSに古い起動制約が残ることを防ぎます。

アプリを移動・入れ替える際は、現在の管理アプリで先に「サービスを停止・解除」を実行し、配置後のConsoleで再度有効化してください。設定や認証情報は保持されます。

debugビルドでは`'AI Gateway Console.app/Contents/MacOS/AIGatewayConsole' --verify-service`で接続確認、`--restart-service`で再登録できます。成功時は終了値0、失敗時は1です。

VS Codeで画面をデバッグするには、「実行とデバッグ」の起動構成から`Debug AI Gateway Console（画面あり・署名済みアプリ）`を選んでF5を押します。署名済みアプリをビルドしてConsoleを起動します。`AIGatewayService（画面なし・単独起動）`はサービスだけを動かす構成で、ウィンドウは表示せず、正常起動時にはDebug Consoleへの出力もありません。サービス単独起動は、Consoleから登録したサービスを停止・解除してから行ってください。

## クライアント

外部クライアントとの接続に関する詳細は、[外部クライアント向け接続仕様書](docs/AI_GATEWAY_INTEGRATION.md)を参照してください。同梱の接続例は以下で実行できます。

```sh
swift run GatewayExample
cargo run --manifest-path Examples/Rust/Cargo.toml
```

開発用のサービス単独起動は`swift run AIGatewayService --foreground`。管理XPC・認証設定の編集には署名済みアプリとLaunchAgentを使います。

## 構成

| モジュール | 責務 |
| --- | --- |
| `GatewayProtocol` | 外部クライアント向けの公開契約 |
| `GatewayTransport` | Unix socketの通信・アクセス権検証 |
| `GatewayClient` | 外部Swiftクライアント |
| `GatewayConfiguration` | サービスとConsoleが共有する設定型。外部接続には不要 |
| `GatewayCore` | Provider・生成・認証・設定の永続化 |
| `GatewayManagement` | 管理XPC契約・クライアント・サービス登録制御・設定保存要求の制御 |
| `AIGatewayService` | サービスの起動・管理XPC受付と要求の解釈 |
| `AIGatewayConsole` | 管理画面・編集中の状態・Consoleの終了制御 |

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

一時アプリのSMAppService登録と実際の起動先パス、管理XPCの疎通、異なる署名と同じ証明書で署名した別アプリ識別子の拒否を検証します。既存Gatewayが動作中なら中断し、終了時に一時サービスを解除します。認証検出は停止し、認証・永続設定は変更しません。

```sh
./Scripts/build-app.sh debug
./Scripts/verify-management.sh
```

実機では、導入手順に沿ったSMAppService登録・OSの許可・通常起動、Console終了後のサービス継続と終了時の保存失敗からの復帰、実アカウントのモデル一覧・stream生成を別途確認してください。配布時はDeveloper IDでの署名・公証も確認します。
