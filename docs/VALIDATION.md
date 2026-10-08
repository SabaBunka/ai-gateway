# 分離実装の検証記録

2026-10-05、Apple Silicon Macで実施。ソースとコメントは日本語の開発指示に従い、変更したSwiftだけを各リポジトリの設定で整形した。

## 自動テスト

| 対象 | 結果 | 検証内容 |
| --- | --- | --- |
| AI Gateway | 21件、失敗0 | 同一接続／複数クライアントの並行生成、個別cancel、会話分離・削除、期限切れ、再接続、管理操作拒否、HTTP stream・usage、認証変更時の結果失効 |
| clippika | 258件、失敗0、skip 1 | Gatewayアダプター、機能別モデル、翻訳・チャットの会話分離、stream表示、キャンセル後の履歴と遅い応答、既存のクリップボード・保存・設定・翻訳機能 |
| Rust例 | ビルド・実IPC成功 | Tokio UnixStreamから初期化、生成、UTF-8 stream、最終応答 |
| 実Codex CLI 0.160.0 | 初期化・独立thread作成成功 | 一時CODEX_HOMEを使用。ログイン・推論なし |

clippikaのskipはキーウィンドウを利用できない実行環境での引用Popoverテスト。旧Providerの認証・HTTP・Codex実装に密結合したclippika側のテストは除去し、Gateway側のProviderテストとclippika側の公開契約fixtureに置き換えた。

再現コマンド:

```sh
# ai-gateway
CARGO_TARGET_DIR=/private/tmp/ai-gateway-rust-target cargo build --offline --manifest-path Examples/Rust/Cargo.toml
AI_GATEWAY_TEST_CODEX=1 \
AI_GATEWAY_RUST_EXAMPLE=/private/tmp/ai-gateway-rust-target/debug/ai-gateway-example \
CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache \
swift test --disable-sandbox

# clippika
CLANG_MODULE_CACHE_PATH=/private/tmp/clippika-clang-module-cache \
swift test --disable-sandbox --scratch-path /private/tmp/clippika-gateway-baseline
```

初回のRust依存取得時は`--offline`を外す。ローカルsocket、子プロセス、macOSのクリップボード／ウィンドウを使用できる環境で実行する。実Keychainへの書き込み、個人のCodex設定、API課金を使わない。

## アプリ同梱と署名

`Clippika Local Development`証明書で両アプリのdebugビルド・署名検証に成功。Gatewayは設定UI、サービス実行ファイル、LaunchAgent plistを同梱し、plist lintも成功。両バイナリの最低OSは15.0であることを確認した。

```sh
# ai-gateway
./Scripts/build-app.sh debug
./Scripts/verify-management.sh

# clippika
CLIPPIKA_BUILD_PATH=/private/tmp/clippika-gateway-app-build ./Scripts/build-app.sh debug
```

管理XPCの実機検証では認証検出を停止したdebugサービスを一時LaunchAgentとして起動し、同じ署名要件のクライアントからhealth応答を取得した。署名要件の異なるクライアントはOSによって拒否された。検証後に一時LaunchAgentを解除した。通常のGatewayサービスは登録していない。

## 手動で確認する項目

`AI Gateway.app`を安定した配置へ移したうえでSMAppServiceを有効にし、必要なOSのバックグラウンド許可を行う。Gatewayで新たにAPIキーまたはChatGPTログインを設定し、実アカウントのモデル一覧とstream生成を確認する。実アカウントの推論、SMAppServiceのユーザー承認、Developer IDでの配布／公証は今回の検証に含めていない。

既存clippikaの認証・保存データを移行・自動削除する処理は追加していない。

## 2026-10-08：初回サービス登録の修正

未登録のLaunchAgentにmacOSが`notFound`を返すと登録処理を飛ばしていた問題を修正した。登録記録なし・未登録・有効・許可待ち・登録失敗を扱う回帰テスト5件は失敗0。署名済みdebugアプリのビルド、コード署名検証、同梱plistのlintも成功した。

認証検出を停止した検証用アプリで、実際の`SMAppService.agent`を使用した。登録前の`notFound`から登録後の`enabled`への遷移を確認し、その後の再登録でサービス起動と署名検証付き管理XPCのhealth応答に成功した。検証用登録は終了時に解除した。APIキー・OAuthログイン・永続設定は変更していない。このMacでOSの追加承認は要求されず、許可待ち時の設定画面への案内は回帰テストで検証した。

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/ai-gateway-clang-module-cache \
swift test --disable-sandbox --filter ServiceRegistrationTests
./Scripts/build-app.sh debug
```

## 2026-10-09：通常起動と管理接続の復旧

通常の`BundleProgram`で起動すると`argv[0]`が相対パスになり、アプリの場所を特定できずにサービスが終了値1で再起動を繰り返していた。実行ファイルの場所を`_NSGetExecutablePath`から取得するよう修正した。以前の検証では絶対パスの`ProgramArguments`を使用しており、この通常起動との差を検出できていなかった。管理XPC検証スクリプトも相対`argv[0]`で検証するよう変更した。

登録状態と接続状態を分け、接続成功時だけ「稼働中」と表示する。状態取得の応答が5秒以内に届かなければ「登録済み・接続失敗」と表示し、応答のない管理接続は破棄する。接続失敗中はProviderの認証・設定操作を無効にする。

- 全30テスト：失敗0、skip 2（明示指定時のみ実行する実Codex CLI・Rust例）。
- 相対`argv[0]`でサービスを直接起動：以前の起動エラーが解消し、終了まで稼働。
- 修正版へ差し替えた際、OSの署名要件更新で再許可が必要となった。ユーザーがバックグラウンド実行を許可した後、通常のSMAppService LaunchAgentが`running`になり、設定アプリの`--verify-service`が「稼働中」と終了値0を返した。
- 接続失敗中の設定アプリでは5秒で「登録済み・接続失敗」となり、許可後の再確認では接続が成功した。
- 実Codexへの管理XPC経由のChatGPTログイン開始要求が正常応答し、検証用ログインのキャンセルにも成功した。認証URLはログへ出さず、ブラウザは開かず、認証完了・API推論は行っていない。

ユーザーの通常サービスは登録・稼働状態を維持した。APIキー・OAuth認証情報・保存済みの共有設定は変更していない。

### CLIパス表示と状態表示の改善

Codex CLIの適用済みパスを管理XPCの状態取得へ追加し、設定画面で自動検出／手動指定、適用中のパス、未保存の変更、CLIが見つからない場合を表示する。サービス稼働・Provider接続・認証状態は色、アイコン、大きめの文字で強調し、アカウント情報とエラーも見つけやすくした。

`CodexExecutableTests`の4件は失敗0。自動検出、空白を含む手動パスの優先、無効な手動パスで自動検出へ切り替わらないこと、管理状態にだけパスを含めることを確認した。署名済みdebugアプリのビルドと署名・plist検証も成功。通常のLaunchAgentから起動したサービスへの管理接続に成功し、サービス側が自動検出した`/opt/homebrew/bin/codex`を取得できた。手動指定の検証は一時ディレクトリとメモリ認証を使い、実設定・認証情報を変更していない。

### 共有設定の自動保存

CLIパス、Provider有効化、既定モデル、推論レベルの編集を約400msでまとめて自動保存するよう変更した。保存中の追加編集を順番に反映し、状態取得で編集中の値を上書きしない。保存失敗時は変更を保持して再試行を表示する。アプリ終了・サービス停止では保存完了を待ち、失敗した場合は終了・停止を中止する。

`SettingsAutosaveTests`6件と`SettingsModelAutosaveTests`2件は失敗0。連続入力、保存中の追加編集、元の値への戻し、失敗後の再試行、状態取得との競合、重複保存の抑制、画面モデルの編集からの自動保存、読み込み時の推論設定維持を確認した。テストは注入したメモリ管理クライアントを使い、実設定・認証情報を変更していない。署名済みdebugアプリのビルド、署名検証、同梱plistのlintも成功した。
