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

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn accepts_maximum_frame_excluding_lf() {
        let mut frame = br#"{"jsonrpc":"2.0","result":""}"#.to_vec();
        frame.resize(MAX_FRAME, b' ');
        frame.push(b'\n');
        assert_eq!(read_frame(&mut &frame[..]).await.unwrap()["result"], "");
    }

    #[tokio::test]
    async fn rejects_oversized_frame_before_lf() {
        let frame = vec![b' '; MAX_FRAME + 1];
        let error = read_frame(&mut &frame[..]).await.unwrap_err();
        assert_eq!(error.to_string(), "フレームが上限を超えました");
    }

    #[tokio::test]
    async fn reads_fragmented_utf8_and_separate_frames() {
        let frames = "{\"jsonrpc\":\"2.0\",\"result\":\"日本語\\n改行\"}\n{\"jsonrpc\":\"2.0\",\"result\":[]}\n";
        let mut reader = BufReader::with_capacity(7, frames.as_bytes());
        assert_eq!(
            read_frame(&mut reader).await.unwrap()["result"],
            "日本語\n改行"
        );
        assert!(read_frame(&mut reader).await.unwrap()["result"].is_array());
    }

    #[tokio::test]
    async fn rejects_batch_and_wrong_protocol_version() {
        for frame in [b"[]\n".as_slice(), b"{\"jsonrpc\":\"1.0\"}\n".as_slice()] {
            assert!(read_frame(&mut &frame[..]).await.is_err());
        }
    }

    #[test]
    fn rejects_wrong_id_and_ambiguous_result() {
        for value in [
            json!({"id":"other", "result":{}}),
            json!({"id":"init", "result":{}, "error":{}}),
            json!({"id":"init"}),
        ] {
            assert!(response_result(&value, "init").is_err());
        }
    }

    #[tokio::test]
    async fn rejects_oversized_outgoing_frame() {
        let value = json!({"text":"あ".repeat(MAX_FRAME / 3)});
        assert!(write_frame(&mut tokio::io::sink(), &value).await.is_err());
    }
}
