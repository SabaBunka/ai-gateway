# AI Gateway 接続仕様

この文書は外部クライアント向けの正規仕様。公開仕様を変更するコミットでは必ず同時に更新する。

## 接続と信頼境界

対象はmacOS 15以上の直接配布アプリ。同一ユーザーのローカルアプリからUnix domain socketへ接続する。現時点の信頼境界はmacOSユーザー単位であり、同じUIDのアプリを個別に認可する仕組みはない。

socketは `/private/tmp/ai-gateway-<uid>/gateway.sock`。`getuid()`の10進表記を使用する。親ディレクトリ0700・socket0600・所有者UID・symlinkでないことを確認し、peer UIDも照合する。開発・テスト時のみクライアント初期化引数で別パスを指定できる。ProviderのAPIキーやOAuthトークンは不要で、取得もできない。

## wire形式

双方向の改行区切りUTF-8 JSON。各行はJSON-RPC 2.0のobject。改行はLF、JSON文字列内の改行はエスケープする。要求IDは1〜128 UTF-8 bytesのstringで、接続内で重複させない。batchと要求側notificationは非対応。1フレームはLFを除き8MiBまで。同時実行64要求／接続、64会話／接続、128接続／サービス。送信バッファ約1MiB、受信キュー64フレームを超える遅い接続は失効する場合がある。

最初に初期化する。

```json
{"jsonrpc":"2.0","id":"init-1","method":"initialize","params":{"protocolVersion":1,"clientName":"my-app"}}
{"jsonrpc":"2.0","id":"init-1","result":{"protocolVersion":1,"maxRequests":64,"maxFrameBytes":8388608}}
```

`clientName`は表示・識別用で認証情報ではない。バージョンが合わなければ接続実装を更新する。

## メソッド

| method | params | result |
| --- | --- | --- |
| `providers.list` | `{}` | Provider配列。下記の型を参照 |
| `generate` | GatewayGeneration | GatewayCompletion。stream時は途中に通知も届く |
| `cancel` | `{"requestID":"gen-1"}` | `{"accepted":true}`。既に終わった要求はfalse |
| `conversations.create` | `{}` | `{"conversationID":"opaque-id"}` |
| `conversations.delete` | `{"conversationID":"opaque-id"}` | `{}`。実行中の会話は削除できない |

生成要求とイベントの例。

```json
{"jsonrpc":"2.0","id":"gen-1","method":"generate","params":{"provider":"openai","instructions":"短く答えてください。","messages":[{"role":"user","text":"こんにちは"}],"maxTurns":10,"stream":true,"timeoutSeconds":180}}
{"jsonrpc":"2.0","method":"generation.event","params":{"requestID":"gen-1","sequence":1,"type":"started"}}
{"jsonrpc":"2.0","method":"generation.event","params":{"requestID":"gen-1","sequence":2,"type":"text.delta","text":"こんにちは。"}}
{"jsonrpc":"2.0","id":"gen-1","result":{"text":"こんにちは。","provider":"openai","authentication":"OpenAI API Key","model":"選択されたモデル"}}
```

`GatewayGeneration`の必須フィールドは`provider` string、`instructions` string、`messages`配列、`maxTurns` int、`stream` bool、`timeoutSeconds` int。任意フィールドは`model` string、`reasoningEffort` string、`maxOutputTokens` int、`conversationID` string。messagesは1〜1000件、roleはuser／assistant、最後はuser。maxTurnsは1〜10000、timeoutSecondsは1〜600秒、maxOutputTokensは1〜1000000。JSONのnullは任意フィールドで省略と同じ。

会話なしの生成は独立する。会話IDを指定すると成功したmessagesと応答を次回へ引き継ぐ。同じ会話へ同時送信すると`conversation_busy`。Provider・モデル・推論・instructionsの変更、最大ターン到達、失敗・cancel時には内部履歴をリセットする。会話履歴が4MiBを超えてもリセットする。会話は接続に所有され、他接続からは使えない。切断・サービス再起動で失効する。任意の履歴を渡す場合は会話IDを省略し、messagesに履歴を含める。

`GatewayCompletion`はtext・provider・authentication・modelを持ち、reasoningEffortとusageは任意。usageはinput・cachedInput・output・reasoningOutput・totalの整数。使用量はProviderから得られた場合のみ返す。streamイベントはstarted／text.delta／usageで、sequenceは要求ごとに1から増える。usageイベントにはusageが入る。最終resultのtextが完成した正規結果で、deltaを二重に追記しない。

`GatewayProvider`はid・name・configured・connected・enabled・models・supportsOutputLimitを持ち、defaultModel・defaultReasoningEffortは任意。modelsはid・name・reasoningEfforts配列・isDefault boolを持つ。モデル・推論の省略は共有既定値を使用する。モデルの自由入力も可能だがProviderが拒否する場合がある。

## 並行・cancel・失敗

送信後に結果を待つ前に別要求を送信できる。単一の常時受信ループでID別に応答とイベントを配送する。異なる要求のイベントと結果は交互に届く。送信はフレーム単位で排他し、生成終了までソケット全体をロックしない。

cancel要求の応答は中止受付であり生成結果ではない。生成要求には別途cancelledエラーまたは競合して完了したresultが一度だけ届く。Swiftクライアントでは呼び出し元Taskのcancelが対象要求のcancelへ変換される。切断時はその接続の要求だけを中止する。再接続後に生成を自動再送しない。

```json
{"jsonrpc":"2.0","id":"gen-1","error":{"code":-32000,"message":"要求をキャンセルしました。","data":{"kind":"cancelled","message":"要求をキャンセルしました。"}}}
```

error.codeは一般に-32000、未知メソッドは-32601、不正なenvelopeは-32600。プログラムの分岐にはdata.kindを使用する。kindにはinvalid_params、not_initialized、version_mismatch、method_not_found、conversation_not_found、conversation_busy、overloaded、cancelled、timeout、disconnected、upstream_error等がある。messageは表示用で秘密情報を含まない。要求IDの重複は接続を失効させる。

## Swift

SwiftPMからこのリポジトリの`GatewayClient` productを依存に追加する。隣接リポジトリなら`.package(path: "../ai-gateway")`。公開リポジトリ配布時はURLと固定タグを使う。

```swift
import GatewayClient
import GatewayProtocol

let client = GatewayClient(clientName: "my-app")
let providers = try await client.providers()
let request = GatewayGeneration(
  provider: "openai", messages: [.init(role: "user", text: "こんにちは")])
let completion = try await client.generate(request) { event in
  if let text = event.text { print(text, terminator: "") }
}
print(completion.model)
await client.disconnect()
```

`swift run GatewayExample`で接続状態、`swift run GatewayExample openai こんにちは`でstream生成を確認できる。UI更新はクライアント側でMainActorへ配送する。

導入・サービス管理・Provider別能力・Rust例は後続の実装と同時にこの文書へ追加する。
