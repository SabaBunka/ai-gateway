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
