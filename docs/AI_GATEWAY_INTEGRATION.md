# AI Gateway 接続仕様

この文書は外部クライアント向けの正規仕様。公開仕様を変更するコミットでは必ず同時に更新する。

## 接続と信頼境界

対象はmacOS 15以上の直接配布アプリ。同一ユーザーのローカルアプリからUnix domain socketへ接続する。現時点の信頼境界はmacOSユーザー単位であり、同じUIDのアプリを個別に認可する仕組みはない。

socketは `/private/tmp/ai-gateway-<uid>/gateway.sock`。`getuid()`の10進表記を使用する。親ディレクトリ0700・socket0600・所有者UID・symlinkでないことを確認し、peer UIDも照合する。開発・テスト時のみクライアント初期化引数で別パスを指定できる。ProviderのAPIキーやOAuthトークンは不要で、取得もできない。

## wire形式

双方向の改行区切りUTF-8 JSON。各行はJSON-RPC 2.0のobject。改行はLF、JSON文字列内の改行はエスケープする。要求IDは1〜128 UTF-8 bytesのstringで、接続内で重複させない。batchと要求側notificationは非対応。1フレームはLFを除き8MiBまで。同時処理枠は64要求／接続（`generate`・`providers.list`・`conversations.delete`が対象）、64会話／接続、128接続／サービス。`cancel`は処理枠が埋まっていても送信できる。送信バッファの高水位は1MiBで、単一フレームの上限とは異なる。送信が滞った接続や受信キュー64フレームを超える接続は失効する場合がある。

最初に初期化する。

```json
{"jsonrpc":"2.0","id":"init-1","method":"initialize","params":{"protocolVersion":1,"clientName":"my-app"}}
{"jsonrpc":"2.0","id":"init-1","result":{"protocolVersion":1,"maxRequests":64,"maxFrameBytes":8388608}}
```

`clientName`は1〜128 UTF-8 bytesの空でないstringで、表示・識別用の値。認証情報ではない。`initialize`は接続ごとに1回だけ送る。バージョン不一致、名前の不正、初期化の再送は`version_mismatch`になる。バージョンが合わなければ接続実装を更新する。

## メソッド

| method | params | result |
| --- | --- | --- |
| `providers.list` | `{}` | Provider配列。下記の型を参照 |
| `generate` | GatewayGeneration | GatewayCompletion。stream時は途中に通知も届く |
| `cancel` | `{"requestID":"gen-1"}` | `{"accepted":true}`。既に終わった要求はfalse |
| `conversations.create` | `{}` | `{"conversationID":"opaque-id"}` |
| `conversations.delete` | `{"conversationID":"opaque-id"}` | `{}`。実行中の要求を中止し、後処理後に削除する |

生成要求とイベントの例。

```json
{"jsonrpc":"2.0","id":"gen-1","method":"generate","params":{"provider":"openai","instructions":"短く答えてください。","messages":[{"role":"user","text":"こんにちは"}],"maxTurns":10,"stream":true,"timeoutSeconds":180}}
{"jsonrpc":"2.0","method":"generation.event","params":{"requestID":"gen-1","sequence":1,"type":"started"}}
{"jsonrpc":"2.0","method":"generation.event","params":{"requestID":"gen-1","sequence":2,"type":"text.delta","text":"こんにちは。"}}
{"jsonrpc":"2.0","id":"gen-1","result":{"text":"こんにちは。","provider":"openai","authentication":"OpenAI API Key","model":"選択されたモデル"}}
```

`GatewayGeneration`の必須フィールドは`provider` string、`instructions` string、`messages`配列、`maxTurns` int、`stream` bool、`timeoutSeconds` int。任意フィールドは`model` string、`reasoningEffort` string、`maxOutputTokens` int、`conversationID` string。messagesは1〜1000件、roleはuser／assistant、最後はuser。maxTurnsは1〜10000、timeoutSecondsは1〜600秒、maxOutputTokensは1〜1000000。JSONのnullは任意フィールドで省略と同じ。

会話なしの生成は独立する。会話IDを指定すると成功したmessagesと応答を次回へ引き継ぐ。同じ会話へ同時送信すると`conversation_busy`。要求内のProvider・モデル・推論・instructionsの値が前回から変わった場合や、保持messages件数÷2（整数除算）が今回の`maxTurns`以上の場合は、生成開始前に内部履歴をリセットする。通常のuser／assistantの1往復ずつなら、`maxTurns`回を保持した次の要求でリセットする。開始した生成の失敗・cancel時にも履歴をリセットするが、`conversation_busy`など開始前の拒否は実行中の会話を変更しない。成功後の履歴のtext合計が4MiBを超えてもリセットする。

モデル・推論の比較は要求のフィールド値で行い、省略と空文字も区別する。Gatewayの共有既定値だけの変更では公開会話履歴のリセットを保証しないため、設定変更時に履歴を確実に破棄したいクライアントは会話を作り直す。会話は接続に所有され、他接続からは使えない。切断・サービス再起動で失効する。任意の履歴を渡す場合は会話IDを省略し、messagesに履歴を含める。

`GatewayCompletion`はtext・provider・authentication・modelを持ち、reasoningEffortとusageは任意。usageはinput・cachedInput・output・reasoningOutput・totalの整数。使用量はProviderから得られた場合のみ返す。`authentication`は表示名（`OpenAI API Key`・`Google Gemini API Key`・`OpenAI OAuth`）で、認証情報を含まない。streamイベントはstarted／text.delta／usageで、sequenceは要求ごとに1から増える。usageイベントにはusageが入る。`stream:false`では通知を送らず最終応答のみ返す。上流への通信はこの値にかかわらずstream方式を使う。最終resultのtextが完成した正規結果で、deltaを二重に追記しない。

`GatewayProvider`はid・name・configured・connected・enabled・models・supportsOutputLimitを持ち、defaultModel・defaultReasoningEffortは任意。modelsはid・name・reasoningEfforts配列・isDefault boolを持つ。モデル・推論の省略は共有既定値を使用する。モデルの自由入力も可能だがProviderが拒否する場合がある。

## 並行・cancel・失敗

送信後に結果を待つ前に別要求を送信できる。単一の常時受信ループでID別に応答とイベントを配送する。異なる要求のイベントと結果は交互に届く。送信はフレーム単位で排他し、生成終了までソケット全体をロックしない。

cancel要求の応答は中止受付であり生成結果ではない。生成要求には別途cancelledエラーまたは競合して完了したresultが一度だけ届く。Swiftクライアントでは呼び出し元Taskのcancelが対象要求のcancelへ変換される。切断時はその接続の要求だけを中止する。再接続後に生成を自動再送しない。

```json
{"jsonrpc":"2.0","id":"gen-1","error":{"code":-32000,"message":"要求をキャンセルしました。","data":{"kind":"cancelled","message":"要求をキャンセルしました。"}}}
```

error.codeは一般に-32000、未知メソッドは-32601、不正なenvelopeは-32600。不正なenvelopeへのエラーでは`id`を省略するため、要求IDのないエラーも受信できるようにする。プログラムの分岐にはdata.kindを使用する。kindにはinvalid_params、not_initialized、version_mismatch、method_not_found、conversation_not_found、conversation_busy、overloaded、cancelled、timeout、disconnected、upstream_error等がある。messageは表示用で秘密情報を含まない。処理中の要求IDと重複する要求は接続を失効させる。完了済みIDの再利用は現在検出しないが、遅い通知との混同を避けるためクライアントは接続内で一意なIDを使う。

## Swift

SwiftPMからこのリポジトリの`GatewayClient` productを依存に追加する。隣接リポジトリなら`.package(path: "../ai-gateway")`。公開リポジトリ配布時はURLと固定タグを使う。

クライアントtargetが`GatewayProtocol`もimportする場合は、両方のproductを依存として宣言する。`Package.swift`の依存部分の例:

```swift
dependencies: [.package(path: "../ai-gateway")],
targets: [
  .executableTarget(name: "MyApp", dependencies: [
    .product(name: "GatewayClient", package: "ai-gateway"),
    .product(name: "GatewayProtocol", package: "ai-gateway"),
  ])
]
```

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

## 導入と起動

Gatewayは設定UIと常駐サービスをまとめた`AI Gateway.app`として配布する。外部アプリにProviderのSDK、Codexプロセス、管理XPCの実装を組み込む必要はない。

1. macOS 15以上、Swift 6.2以上で`AI_GATEWAY_CODESIGN_IDENTITY="署名ID" ./Scripts/build-app.sh release`を実行する。省略時の構成はrelease、署名証明書は`Clippika Local Development`。開発時は`AI_GATEWAY_CODESIGN_IDENTITY=-`でad-hoc署名も可能。生成先はリポジトリ直下の`AI Gateway.app`で、再ビルドすると既存の成果物を置き換える。登録済みサービスは設定UIから停止・解除し、アプリを終了してから再ビルドする。配布時のDeveloper ID署名・Hardened Runtime・タイムスタンプ・公証は別途用意する。スクリプトは公証やインストール、LaunchAgent登録を行わない。
2. 生成した`AI Gateway.app`を`/Applications`へ置いて起動する。
3. 「サービスを有効にする」を押す。必要ならシステム設定の「一般 → ログイン項目と機能拡張」でバックグラウンド実行を許可する。登録はユーザー単位で、ログイン時起動と異常終了後の再起動をLaunchAgentが管理する。アプリ本体を終了しても登録済みサービスは継続する。
4. Gatewayの設定UIでAPIキーを保存、またはChatGPTへログインし、「接続確認・モデル一覧を更新」で確認する。APIキーの保存だけではネットワーク検証を完了しない。設定の有効化・共通モデル・推論レベル・CLIパスは変更後に自動保存する。
5. クライアントの`providers.list`を更新し、使用するProviderを選ぶ。Gateway停止時もApple Translation等、Gatewayに依存しない機能は利用できる。

初回起動時はmacOSの登録状態が`notFound`（登録記録なし）となる場合もある。「サービスを有効にする」はこの状態からも登録を実行する。許可待ちならシステム設定を開き、登録エラーは画面上部にエラードメインとコードを表示する。未登録・許可待ちの間は管理XPCへ接続せず、先に登録・許可を案内する。

登録・許可の成功とサービスの稼働は別の状態である。設定UIは管理接続の応答を得るまで「登録済み（接続未確認）」または「登録済み・接続確認中」と表示し、応答成功時だけ「稼働中」と表示する。状態取得が5秒以内に応答しなければ「登録済み・接続失敗」と表示し、接続を破棄して次の操作で張り直す。接続できない間は認証・Provider・共有設定の操作を無効にする。復旧時は「サービスを停止・解除」して再度有効にする。

設定UIはbundle identifier `com.ai-gateway.app`で検索して開ける。Swiftなら`NSWorkspace.shared.urlForApplication(withBundleIdentifier:)`と`openApplication`を使う。インストール済みの絶対パスを固定せず、見つからない場合はGatewayのインストールを案内する。クライアントからLaunchAgentを登録したり認証操作を実行したりしない。

socketがない・接続できない場合はGateway設定アプリの起動とサービス許可状態を案内する。Swift SDKでは通常`disconnected`だが、socketの親ディレクトリがない場合や所有者・アクセス権が不正な場合は`unsafe_path`になる。検証を省略して接続しない。SDKは次の要求で接続を張り直す。会話IDは失効するので破棄する。利用者が生成を再実行するまでは自動再送しない。モデル一覧はGatewayのプロセス内キャッシュで、起動時に各Providerを並行検出する。起動直後や接続更新中は未取得のことがあるため、一覧と接続状態を再取得できるUIを用意する。

API Providerの`configured`は保存APIキーの存在、`connected`は現在のプロセスでモデル取得または生成に成功した状態を示す。OAuthでは両方ともCLIから取得したChatGPTアカウントがプロセス内に存在することを示す。OAuthの`connected:true`は生成成功やモデル一覧取得完了を意味しない。これらは状態のキャッシュで、次回生成の成功保証ではない。`enabled`とは独立しており、無効なProviderでも認証・接続状態がtrueの場合がある。

登録解除は設定UIの「サービスを停止・解除」で行う。認証情報や設定を自動削除しない。旧clippikaのKeychain・Codex保存先・設定からの移行は行わないので、新Gatewayで改めて認証する。

## Providerと設定

Gateway設定画面では、Codex CLIの「適用中のパス」と自動検出／手動指定の区別を表示する。手動指定欄の編集は自動保存して反映し、保存待ちの入力と適用済みのパスを区別する。実行可能なCLIが見つからない場合は警告する。検出はサービス側の環境で行い、パス情報は管理XPCの`status.codexExecutable`（`configuredPath`・`resolvedPath`・`automatic`）だけに含める。`resolvedPath`は見つからない場合null。外部クライアントの公開socketにはCLIパスを返さない。

共有設定の自動保存は約400msで入力をまとめ、保存処理を順番に実行して最後の変更を反映する。状態取得の応答で保存待ちの編集を上書きしない。保存・反映が失敗した場合は変更を保持して再試行を案内し、アプリ終了・サービス停止では保存完了を待つ。この設定画面の変更によって公開socketのメソッドや要求形式は変わらない。

| 公開id | 上流 | 認証・モデル | 出力上限 |
| --- | --- | --- | --- |
| `oauth` | Codex CLI app-server | ChatGPTサブスク。モデルと推論候補はCLIから取得 | 非対応。`maxOutputTokens`を省略する |
| `openai` | OpenAI Responses API | Gatewayに保存したAPIキー。`/v1/models`を取得 | 対応。省略時16384 |
| `gemini` | Gemini generateContent SSE | Gatewayに保存したAPIキー。generateContent対応モデルをページ取得 | 対応。省略時16384 |

`supportsOutputLimit`を参照し、非対応Providerでは出力上限を送信しない。各モデルの`reasoningEfforts`が空なら対応値を確認できていないため、推論指定を省略する。自由入力モデルへ未確認の推論値を送ると`unsupported_option`になる。共通設定に指定した推論値も同じ検証を受ける。モデル一覧には生成用途に適さないモデルが含まれる場合がある。Provider固有の上限・利用権限・rate limitは上流が適用し、Gatewayは生成全体を直列化しない。

`model`と`reasoningEffort`は省略または空白を除いて空文字なら共通既定値を使う。既定モデルが未指定の場合、API Providerでは取得済み一覧の先頭、OAuthではCLIが既定と示すモデル（なければ一覧の先頭）を使う。明示モデルも既定モデルもなく一覧が空の場合は`model_unavailable`になる。明示指定はこの要求だけを上書きし、共通設定へ保存しない。クライアントの機能別モデル・プロンプト・翻訳先・履歴・会話を持続する方針はクライアント自身で保存する。`maxTurns`も要求元の機能設定である。

OAuthにはCodex CLIが必要。0.161.0の公開app-server契約で初期化と独立thread作成を検証済み。実アカウントの生成は別途確認する。Gateway設定でCLIの絶対パスを指定でき、省略時はHomebrewの配置、Codex.appの候補、PATHから検出する。Gateway専用の`~/Library/Application Support/AI Gateway/Codex`を`CODEX_HOME`にする。既存Codexの設定・ログインを引き継がない。CLIのツール実行・Web検索・承認要求を無効化／拒否し、応答生成だけに使う。threadはephemeral、sandboxはread-only、approvalPolicyはnever。同一プロセス内で独立threadを並行処理し、cancelは対象turnのinterruptへ変換する。

APIキーはGateway専用Keychainサービス、OAuthは専用CODEX_HOMEに対応するCodexのKeychainに保存する。設定JSONには秘密情報を含めない。秘密の取得・設定変更・CLIパス変更・モデル更新・アカウント情報・ログインURLは公開socketへ返さない。管理UIは相互のコード署名要件と同一UIDを検証したXPCだけを使用する。一般クライアントには認証方式の表示名と公開接続状態だけを返す。ad-hocビルドの管理接続はコードのハッシュに結び付くため、再ビルド時はアプリとサービスを一緒に置き換える。

生成エラーには`authentication_required`、`provider_disabled`、`provider_not_found`、`model_unavailable`、`unsupported_option`、`rate_limited`、`credentials_changed`、`incomplete`、`response_too_large`、`codex_unavailable`、`codex_error`もある。失敗したstreamは確定履歴へ加えず、途中テキストを破棄する。APIキー変更中に古いキーの生成が完了しても成功として確定しない。生の上流エラーは返さない。

## Swiftの会話・キャンセル

会話IDは機能のStoreごとに所有する。翻訳とチャット、別ウィンドウ、別ドキュメントで同じIDを共有しない。SDKの`GatewayClient`はアプリ内で再利用できる。

```swift
let id = try await client.createConversation()
let generation = Task {
  try await client.generate(GatewayGeneration(
    provider: "openai", messages: [.init(role: "user", text: "質問")],
    conversationID: id)) { event in
      // UIへ配送する際は要求の所有者と更新順序も確認する。
      if event.type == "text.delta", let text = event.text {
        Task { @MainActor in /* 表示処理 */ }
      }
    }
}
generation.cancel()
_ = try? await generation.value
try await client.deleteConversation(id)
```

`conversations.delete`は対象会話の実行中要求をcancelし、後処理の終了後に応答する。他会話や会話なしの要求を止めず、後処理待ちで別フレームの受信を止めない。会話ID指定時はその回の新しいmessagesだけを送る。過去履歴を再送すると重複する。SwiftのTask cancelは共有接続を閉じない。自前の実装ではcancelしたIDへの遅い通知・最終応答も受信して廃棄し、他要求の配送を継続する。

## Rust / Tauri

macOSのTokio `UnixStream`を利用できる。TauriのRust側で常時1つのreader taskを置き、要求ID→oneshot sender／event channelのmapで配送する。writerのmutexは1行を書き終わるまでだけ保持する。streamの完了待ちでmutexを保持しない。UIへは各要求のevent channelからイベントを渡す。画面を閉じたらその要求IDへのcancelを送る。

以下はそのまま実行できる単発stream例。複数要求を送る場合は受信配送を上記のmapへ変更する。接続先・所有者・peer UIDのチェックは省略しない。

`Cargo.toml`:

```toml
[package]
name = "ai-gateway-example"
version = "0.1.0"
edition = "2021"

[dependencies]
tokio = { version = "1", features = ["rt-multi-thread", "macros", "net", "io-util"] }
serde_json = "1"
libc = "0.2"
```

`src/main.rs`:

```rust
use serde_json::{json, Value};
use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;

const MAX_FRAME: usize = 8 * 1024 * 1024;

async fn read_frame<R: AsyncBufRead + Unpin>(
    reader: &mut R,
) -> Result<Value, Box<dyn std::error::Error>> {
    let mut frame = Vec::new();
    loop {
        let bytes = reader.fill_buf().await?;
        if bytes.is_empty() {
            return Err("Gatewayとの接続が終了しました".into());
        }
        let end = bytes.iter().position(|b| *b == b'\n');
        let length = end.map_or(bytes.len(), |n| n + 1);
        let payload_length = end.unwrap_or(bytes.len());
        if frame.len() + payload_length > MAX_FRAME {
            return Err("フレームが上限を超えました".into());
        }
        frame.extend_from_slice(&bytes[..length]);
        reader.consume(length);
        if end.is_some() {
            let value: Value = serde_json::from_slice(&frame)?;
            if !value.is_object() || value["jsonrpc"] != "2.0" {
                return Err("Gatewayの応答形式が不正です".into());
            }
            return Ok(value);
        }
    }
}

async fn write_frame<W: AsyncWrite + Unpin>(
    writer: &mut W,
    value: &Value,
) -> Result<(), Box<dyn std::error::Error>> {
    let mut frame = serde_json::to_vec(value)?;
    if frame.len() > MAX_FRAME {
        return Err("送信フレームが上限を超えました".into());
    }
    frame.push(b'\n');
    writer.write_all(&frame).await?;
    Ok(())
}

fn response_result<'a>(
    value: &'a Value,
    id: &str,
) -> Result<&'a Value, Box<dyn std::error::Error>> {
    if value["id"] != id
        || value.get("method").is_some()
        || value.get("result").is_some() == value.get("error").is_some()
    {
        return Err("Gatewayの応答IDまたは結果形式が不正です".into());
    }
    if let Some(error) = value.get("error") {
        return Err(error["message"]
            .as_str()
            .unwrap_or("Gatewayの要求に失敗しました")
            .into());
    }
    Ok(&value["result"])
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let uid = unsafe { libc::getuid() };
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let path = if args.first().map(String::as_str) == Some("--socket") {
        if args.len() < 2 {
            return Err("--socketのパスが必要です".into());
        }
        let path = args[1].clone();
        args.drain(..2);
        path
    } else {
        format!("/private/tmp/ai-gateway-{uid}/gateway.sock")
    };
    let parent = std::path::Path::new(&path)
        .parent()
        .ok_or("保存先が不正です")?;
    let directory = std::fs::symlink_metadata(parent)?;
    let socket = std::fs::symlink_metadata(&path)?;
    if !directory.is_dir()
        || directory.uid() != uid
        || directory.permissions().mode() & 0o777 != 0o700
        || !socket.file_type().is_socket()
        || socket.uid() != uid
        || socket.permissions().mode() & 0o777 != 0o600
    {
        return Err("ソケットの所有者またはアクセス権が不正です".into());
    }
    let stream = UnixStream::connect(&path).await?;
    if stream.peer_cred()?.uid() != uid {
        return Err("接続先のユーザーが一致しません".into());
    }
    let (read, mut write) = stream.into_split();
    let mut reader = BufReader::new(read);
    // 書き込みは1フレーム単位。生成の終了を待つロックにはしません。
    let init = json!({"jsonrpc":"2.0","id":"init","method":"initialize","params":{"protocolVersion":1,"clientName":"rust-example"}});
    write_frame(&mut write, &init).await?;
    let initialized = read_frame(&mut reader).await?;
    if response_result(&initialized, "init")?["protocolVersion"] != 1 {
        return Err("初期化に失敗しました".into());
    }
    let request = if args.is_empty() {
        json!({"jsonrpc":"2.0","id":"request","method":"providers.list","params":{}})
    } else {
        json!({"jsonrpc":"2.0","id":"request","method":"generate","params":{
            "provider":args[0], "instructions":"", "messages":[{"role":"user","text":args[1..].join(" ")}],
            "maxTurns":10,"stream":true,"timeoutSeconds":180
        }})
    };
    write_frame(&mut write, &request).await?;
    // 通知と終端応答は同じ受信ループでID別に配送します。
    loop {
        let value = read_frame(&mut reader).await?;
        if value["method"] == "generation.event" && value["params"]["requestID"] == "request" {
            if let Some(text) = value["params"]["text"].as_str() {
                print!("{text}");
                std::io::Write::flush(&mut std::io::stdout())?;
            }
        } else if value["id"] == "request" {
            println!("\n{}", response_result(&value, "request")?);
            break;
        }
    }
    Ok(())
}

```

`cargo run -- openai こんにちは`で生成、引数なしでProvider一覧を表示する。リポジトリ同梱例は`cargo run --manifest-path Examples/Rust/Cargo.toml -- openai こんにちは`。`--socket <path>`はテスト用で、通常は標準パスを使用する。

## 接続実装の検証

最低限、同一接続で2生成、別クライアントでの同時生成、長い生成中の短い生成、片方だけcancel、期限切れ、socket切断後の再接続、旧会話IDの拒否、UTF-8と改行、部分結果を確定履歴へ保存しないことを検証する。Gatewayのfixtureテストは認証・課金なしでこれらを確認できる。実アカウントでの推論、SMAppServiceの許可、Developer ID配布／公証は実機の認証・署名・OS設定が必要。テストの成功だけで実アカウントでの推論まで確認済みとしない。

署名済みdebugアプリの管理経路は`./Scripts/verify-management.sh`で検証できる。ビルドと検証に同じ`AI_GATEWAY_CODESIGN_IDENTITY`を指定し、GUIログインセッションで実行する。ad-hoc署名では利用できない。同じ署名要件からのhealth応答と、異なる署名の拒否を確認して一時LaunchAgentを解除する。既存Gatewayが動作中なら中断する。これは認証やSMAppServiceのユーザー承認を行わない開発用検証である。Swift／Rustの実IPC、実Codex CLIの初期化とthread作成、管理XPCの詳しい検証コマンドと実機確認項目は[READMEの検証手順](../README.md#検証)にある。サンプルの使い方は[Examples](../Examples/README.md)、署名・デバッグの前提は[Scripts](../Scripts/README.md)を参照する。
