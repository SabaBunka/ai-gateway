# AI Gateway - 外部クライアント向け接続仕様書

AI Gatewayに接続する外部クライアントのコーディングエージェント向けの正規仕様。接続実装サンプルは [`Examples/`](../Examples/) を参照し、各サンプルの実装範囲を確認して利用する。

## 接続条件

同一ユーザーのUnix domain socketへ接続する。信頼境界はUID単位で、同じUIDのアプリを個別に認可しない。

- 接続先: `/private/tmp/ai-gateway-<uid>/gateway.sock`。`<uid>`は`getuid()`の10進表記。
- 接続前に、親ディレクトリが0700、socketが0600、両方の所有者が自分のUID、symlinkでないことを確認する。接続後もpeer UIDを照合する。
- 別socketパスは開発・テスト用。別パスでも同じ検証を行う。
- クライアントには上記パスへのアクセスとUnix domain socket接続が必要。App Sandboxを有効にする場合は、これらの操作が許可されることを確認する。
- Providerの認証情報はクライアントへ渡さない。認証・共有設定の変更はAI Gateway Consoleで行う。クライアントにProvider SDKや管理XPC、Codexプロセス、管理用の`GatewayConfiguration`を組み込む必要はない。

接続できない場合はAI Gateway Consoleへ案内する。アプリはbundle identifier `com.ai-gateway.console`で検索し、インストール先を固定しない。Swiftでは`NSWorkspace.shared.urlForApplication(withBundleIdentifier:)`と`openApplication`を使う。Consoleの起動だけではサービスは有効化されないため、利用者へ「サービスを有効にする」操作を案内する。Console終了後もサービスは動き続ける。クライアントからサービス登録や認証操作を行わない。利用者向けの導入手順は[README](../README.md#導入)を参照する。

## 通信形式と初期化

双方向の改行区切りUTF-8 JSON。各行はJSON-RPC 2.0のobjectで、末尾はLF。JSON文字列内の改行はエスケープする。batchと要求側notificationは非対応。通常の応答は要求と同じ`id`を持ち、`result`か`error`の一方を含む。通知は`id`を持たない。

| 項目 | 制約 |
| --- | --- |
| 要求ID | 1〜128 UTF-8 bytesのstring。接続内で一意にする。処理中のID重複は接続を失効させる |
| フレーム | LFを除き8MiBまで。送受信とも上限を適用する |
| 同時処理 | 64要求／接続。`generate`・`providers.list`・`conversations.delete`が対象 |
| 会話・接続 | 64会話／接続、128接続／サービス |

接続ごとに最初に1回だけ`initialize`を送り、成功後に他の要求を送る。

```json
{"jsonrpc":"2.0","id":"init-1","method":"initialize","params":{"protocolVersion":2,"clientName":"my-app"}}
{"jsonrpc":"2.0","id":"init-1","result":{"protocolVersion":2,"maxRequests":64,"maxFrameBytes":8388608}}
```

`clientName`は1〜128 UTF-8 bytesの空でないstringで、認証には使わない。現在のプロトコルバージョンは2。Gatewayとクライアントを同時に更新する。バージョン不一致、名前の不正、初期化の再送は`version_mismatch`になる。

## メソッドと型

| method | params | result |
| --- | --- | --- |
| `providers.list` | `{}` | `GatewayProvider`配列 |
| `generate` | `GatewayGeneration` | `GatewayCompletion` |
| `cancel` | `{"requestID":"gen-1"}` | `{"accepted":true}`。対象要求が終了済みならfalse |
| `conversations.create` | `{}` | `{"conversationID":"opaque-id"}` |
| `conversations.delete` | `{"conversationID":"opaque-id"}` | `{}` |

### Providerと既定値

`GatewayProvider`の必須フィールドは`id`・`name` string、`configured`・`connected`・`enabled`・`supportsOutputLimit`・`supportsWebSearch` bool、`models`配列。`defaultModel`・`defaultReasoningEffort`は任意のstring。各modelは`id`・`name` string、`reasoningEfforts` string配列、`isDefault` boolを持つ。modelの`supportsWebSearch`は任意のboolで、trueは対応を確認済み、falseは非対応、省略・nullは未確認。Providerの`supportsWebSearch`は検索経路の有無で、全モデルでの利用を保証しない。

| 公開id | Provider | 出力上限 |
| --- | --- | --- |
| `openai` | OpenAI API | 対応。省略時16384 |
| `gemini` | Google Gemini API | 対応。省略時16384 |
| `oauth` | ChatGPTサブスク | 非対応。`maxOutputTokens`を省略する |

`models`には、取得済みモデルのうちConsoleの「使用可能モデル一覧」でチェックがオンのものだけを返す。初期状態はすべてオンで、新しく取得したモデルもオンになる。設定変更は次の`providers.list`・生成要求から適用されるため、一覧を再取得できるUIを用意する。全解除時や起動直後・更新中には空配列になることがある。空の場合はモデルを自由入力させず、必要に応じてConsoleで接続・公開設定を確認するよう案内する。一覧取得はキーチェーンの操作を待たず、確認済みの状態を返す。起動直後や認証確認中の`configured: false`だけでAPIキー未設定と断定せず、Consoleで確認し、一覧を再取得する。あるProviderの認証待ち・拒否は他のProviderの一覧取得を妨げない。API Providerの`configured`はAPIキーが設定済みと確認できた状態、`connected`はモデル取得または生成を検証済みの状態。OAuthでは両方ともChatGPTアカウントを認証済みの状態を示し、モデル取得完了を意味しない。これらは`enabled`とは独立し、次回生成の成功保証ではない。

`model`・`reasoningEffort`は省略または空白を除いて空文字なら共有既定値を使う。明示指定は要求ごとの上書きで、共有設定へ保存しない。共有既定モデルが未指定または公開対象外なら、公開一覧内の`isDefault`がtrueのモデル（なければ先頭）を使う。`defaultModel`もこの選択規則による公開中のモデルだけを返し、公開モデルがなければ省略する。選択できなければ`model_unavailable`。

クライアントのモデル選択・検索は返された`models`だけを対象にする。非公開・未取得のモデルを直接指定すると`model_unavailable`になる。設定変更後に選択済みモデルが使えなくなった場合は一覧を再取得し、利用者に選び直してもらう。推論値はmodelの`reasoningEfforts`から選び、空配列なら省略する。未確認の推論値は共有既定値も含め`unsupported_option`になる。出力上限は`supportsOutputLimit`を確認する。モデルの利用権限・上限・rate limitは上流が適用する。

### 生成要求

`GatewayGeneration`のJSONでは、以下の必須フィールドを省略しない。任意フィールドのnullは省略と同じ。

| フィールド | 型 | 必須 | 制約 |
| --- | --- | --- | --- |
| `provider` | string | 必須 | 上記の公開id |
| `instructions` | string | 必須 | 空文字可 |
| `messages` | object配列 | 必須 | 1〜1000件。各要素は`role` string（user／assistant）と`text` string。最後はuser |
| `maxTurns` | int | 必須 | 1〜10000。会話履歴をリセットする判定値。後述の規則を参照 |
| `stream` | bool | 必須 | trueで途中通知、falseで最終応答のみ |
| `timeoutSeconds` | int | 必須 | 1〜600秒 |
| `webSearch` | bool | 必須 | trueで標準Web検索を許可。falseでは無効 |
| `model`・`reasoningEffort` | string | 任意 | 上記の選択規則に従う |
| `maxOutputTokens` | int | 任意 | 1〜1000000。非対応Providerでは省略 |
| `conversationID` | string | 任意 | 同じ接続で作成した会話ID |

```json
{"jsonrpc":"2.0","id":"gen-1","method":"generate","params":{"provider":"openai","instructions":"短く答えてください。","messages":[{"role":"user","text":"こんにちは"}],"maxTurns":10,"stream":true,"timeoutSeconds":180,"webSearch":false}}
{"jsonrpc":"2.0","method":"generation.event","params":{"requestID":"gen-1","sequence":1,"type":"started"}}
{"jsonrpc":"2.0","method":"generation.event","params":{"requestID":"gen-1","sequence":2,"type":"text.delta","text":"こんにちは。"}}
{"jsonrpc":"2.0","id":"gen-1","result":{"text":"こんにちは。","provider":"openai","authentication":"OpenAI API Key","model":"選択されたモデル"}}
```

`GatewayCompletion`の必須フィールドは`text`・`provider`・`authentication`・`model` string。`reasoningEffort` string・`usage` object・`webSearch` objectは任意。`authentication`は表示名（`OpenAI API Key`・`Google Gemini API Key`・`OpenAI OAuth`）で、秘密情報を含まない。usageは`input`・`cachedInput`・`output`・`reasoningOutput`・`total` intを持ち、上流から取得できた場合のみ返す。

`generation.event`のparamsは`requestID` string、`sequence` int（要求ごとに1から増加）、`type` string。typeは`started`・`text.delta`・`usage`・`web_search.started`・`web_search.completed`で、deltaには`text` string、usageには`usage` objectを含む。最終resultのtextを確定値として扱い、deltaへ二重追記しない。失敗時は途中テキストを確定履歴へ保存しない。

### Web検索と出典

`webSearch: true`は検索を許可し、実行するかはAIが判断する。OpenAI APIではResponsesの`web_search`、Gemini APIでは`google_search`、ChatGPTサブスクではCodexのlive検索を使う。検索料金・利用権限・モデル対応は上流に従う。既知の非対応モデルと、OpenAIの`gpt-5`＋`minimal`推論は`unsupported_option`で拒否する。未確認モデルは上流で判定する。クライアントで検索を自動的に有効化したり、失敗時に別Providerへ切り替えたりしない。

実際に検索した場合だけ、確定応答の`webSearch`に次を返す。検索しなかった場合は省略する。

| フィールド | 型 | 内容 |
| --- | --- | --- |
| `sources` | object配列 | `url`・`title` string。上流から取得した出典。http/https、認証情報なしのURLのみ |
| `citations` | object配列 | `sourceIndex` intはsourcesの0始まりの位置。`startIndex`・`endIndex` intは確定text全体に対するUTF-16範囲（終端を含まない） |
| `queries` | string配列 | 上流が返した検索語。取得できない場合は空配列 |
| `searchSuggestionsHTML` | string、任意 | Geminiが返したGoogle検索候補のHTML/CSS |

本文の引用位置にはクリック可能な出典リンクを表示する。URL・sourceIndex・範囲を検証し、不正な引用は無視する。出典一覧も表示できる。最大128出典・512引用・32検索語で、それを超える項目は含めない。検索候補HTMLは256KiBまでで、超過時は`response_too_large`として生成を失敗させる。

Geminiの検索候補は、返されたHTML/CSSをWebView等で表示する。スクリプト実行と任意スキームへの遷移は許可せず、利用者が選択したhttp/httpsリンクをブラウザーで開く。検索候補をテキストの検索語一覧で置き換えない。[Googleの仕様](https://ai.google.dev/gemini-api/docs/generate-content/google-search)、[OpenAIの引用表示仕様](https://developers.openai.com/api/docs/guides/tools-web-search)も参照する。

検索状況の通知には本文・URL・検索語を含めない。Providerが進行状況を通知しない場合は`web_search.started`が届かないことがある。Geminiはメタデータを受け取った時点で`web_search.completed`だけを通知する。複数回の検索では通知が繰り返される。確定値は最終応答を使い、停止・失敗時の出典や検索状態を保存しない。

Codex app-serverは本文の構造化引用を返さないため、`citations`は空配列。構造化検索結果のURL・タイトルと、ページを開いた操作のURLを`sources`へ返し、本文のMarkdownリンクも表示する。CLIが検索結果のURLを返さない場合は出典一覧が空になる。本文からURLを抽出して出典とみなさない。

接続例は`--web-search`で検索を許可できる（Swift: `swift run GatewayExample --web-search openai "今日のニュース"`、Rust: `cargo run --locked --manifest-path Examples/Rust/Cargo.toml -- --web-search openai "今日のニュース"`）。サンプルはCLIのため、Geminiの検索候補HTMLを表示するGUIは含まない。GUIへ組み込む場合は必ず上記の表示を追加する。

## 会話・並行処理・終了

- 常時1つの受信ループで、応答は`id`、イベントは`params.requestID`別に配送する。異なる要求の応答・イベントは交互に届く。送信の排他は1フレームの書き込み中だけ保持し、生成完了を待つ間は保持しない。送受信が滞ると接続が失効する場合があるため、UI処理などで受信を止めない。
- 会話IDなしの生成は独立する。IDありでは成功したmessagesと応答を引き継ぐため、その回の新しいmessagesだけを送る。履歴を自前で渡す場合はIDを省略する。
- 会話IDは接続に所有され、他接続から使えない。機能・ウィンドウ・ドキュメントごとに分ける。同一会話の同時生成は`conversation_busy`。異なる会話や会話なしの生成は並行できる。
- 履歴は、要求のprovider・model・reasoningEffort・instructions変更、保持messages件数÷2（整数除算）が今回の`maxTurns`以上、開始した生成の失敗・cancel、成功後のtext合計がUTF-8で4MiB超でリセットする。開始前の拒否は会話を変更しない。model・推論の比較では省略と空文字を区別する。共有既定値だけの変更時に履歴を確実に破棄するには会話を作り直す。
- `cancel`の応答は受付結果。生成要求には別途`cancelled`エラーまたは競合して完了したresultが一度だけ届く。処理枠が埋まっていてもcancelできる。ローカルで待機を終了した要求への遅い通知・最終応答も受信して廃棄し、他要求の配送を続ける。
- `conversations.delete`は対象生成をcancelし、後処理完了後に応答する。他要求の受信・実行を止めない。cancel・期限切れは対象要求だけ、切断はその接続の要求だけを中止する。
- 切断・サービス再起動で会話IDは失効する。再接続時はIDを破棄し、生成を自動再送しない。再実行は利用者の操作で行う。

## エラー

```json
{"jsonrpc":"2.0","id":"gen-1","error":{"code":-32000,"message":"要求をキャンセルしました。","data":{"kind":"cancelled","message":"要求をキャンセルしました。"}}}
```

`error.code`は一般に-32000、未知メソッドは-32601、不正なenvelopeは-32600。不正なenvelopeへのエラーでは`id`を省略する。分岐には`error.data.kind`を使い、messageは表示用とする。生の上流エラーや秘密情報は返さない。

主なkindは次の通り。

- 要求・接続: `invalid_params`、`not_initialized`、`version_mismatch`、`method_not_found`、`overloaded`、`disconnected`、`unsafe_path`。
- 会話・終了: `conversation_not_found`、`conversation_busy`、`cancelled`、`timeout`。
- Provider: `authentication_required`、`provider_disabled`、`provider_not_found`、`model_unavailable`、`unsupported_option`、`rate_limited`、`credentials_changed`、`incomplete`、`response_too_large`、`codex_unavailable`、`codex_error`、`upstream_error`。

Swift SDKでは、socketの親ディレクトリの不存在・所有者・権限・種類の不正は`unsafe_path`、socket自体の異常や通常の接続失敗は`disconnected`になる。自前のクライアントでも、要求IDのないエラーや予期しないIDの応答を無視して待ち続けない。

## クライアント実装と検証

同梱Swift SDKを利用するtargetはmacOS 15以上を指定する。SwiftPMでは`.package(path: "../ai-gateway")`を追加し、クライアントtargetの依存に`.product(name: "GatewayClient", package: "ai-gateway")`と`.product(name: "GatewayProtocol", package: "ai-gateway")`を宣言する。

```swift
import GatewayClient
import GatewayProtocol

let client = GatewayClient(clientName: "my-app")
let completion = try await client.generate(GatewayGeneration(
  provider: "openai", messages: [.init(role: "user", text: "こんにちは")], stream: false
))
print(completion.text)
await client.disconnect()
```

`GatewayClient`は初期化と受信配送を行い、アプリ内で再利用できる。Provider一覧は`providers()`、会話は`createConversation()`／`deleteConversation(_:)`、生成の中止は呼び出し元Taskの`cancel()`を使う。Taskのcancelは共有接続を閉じない。stream通知は`generate(_:onEvent:)`で受け、UI更新をMainActorへ配送する際は要求の所有者と更新順序を確認する。

Rust／TauriではTokioの`UnixStream`を使い、上記の受信配送をreader taskと要求ID→応答sender／イベントchannelのmapで実装する。同梱の[Examples/Rust](../Examples/Rust/src/main.rs)は単一要求の接続例で、並行配送・キャンセル・再接続は実装していない。Swiftの接続例は[GatewayExample](../Sources/GatewayExample/main.swift)、実行手順は[READMEのクライアント](../README.md#クライアント)を参照する。

外部クライアントでは、最低限、同一接続・別クライアントの並行生成、片方だけcancel、期限切れ、切断後の再接続と旧会話ID拒否、分割UTF-8・改行・フレーム上限、失敗した途中結果を履歴へ保存しないことを検証する。Gateway側のfixture・実IPCの検証手順は[READMEの検証](../README.md#検証)を参照する。
