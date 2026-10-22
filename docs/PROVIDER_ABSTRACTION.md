# クライアントのProvider依存に関する調査

現状、通常の生成・ストリーミング・キャンセルでは、外部クライアントにOpenAI用／Codex用の処理を書く必要はない。

- クライアントは共通の`GatewayGeneration`を送り、共通の応答・イベントを受け取る。`GatewayClient`にProvider別の分岐はない。
- OpenAI APIへの変換、認証、Codexプロセスとの通信、Providerの振り分けは`GatewayCore`が担当する。
- 機能差は`supportsOutputLimit`・`supportsWebSearch`・`reasoningEfforts`などの公開情報で判断でき、Provider名による分岐は不要。
- `provider`の指定は必須だが、`providers.list`から取得したIDを渡せばよく、固定のIDをクライアントに埋め込む必要はない。

ただし、公開仕様には次の固有事情が残っている。

| 項目 | クライアントへの影響 |
| --- | --- |
| Geminiの検索候補 | `searchSuggestionsHTML`の表示処理が必要。フィールドの有無で処理できるが、固有の表示要件が残る |
| Codex固有エラー | `codex_unavailable`・`codex_error`が公開される。共通エラーとして表示するだけなら専用分岐は不要 |

通信・認証・生成方式の違いはGateway内に隠蔽されている。公開仕様からもProvider固有の知識を完全に排除する場合は、検索結果の表示要件とエラー分類に整理の余地がある。

根拠: [接続仕様書](AI_GATEWAY_INTEGRATION.md)、[共通クライアント](../Sources/GatewayClient/GatewayClient.swift)、[公開型](../Sources/GatewayProtocol/GatewayTypes.swift)、[内部振り分け](../Sources/GatewayCore/LiveBackend.swift)。
