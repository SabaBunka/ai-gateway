use serde_json::{json, Value};
use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;

const MAX_FRAME: usize = 8 * 1024 * 1024;

async fn read_frame(
    reader: &mut BufReader<tokio::net::unix::OwnedReadHalf>,
) -> Result<Value, Box<dyn std::error::Error>> {
    let mut frame = Vec::new();
    loop {
        let bytes = reader.fill_buf().await?;
        if bytes.is_empty() {
            return Err("Gatewayとの接続が終了しました".into());
        }
        let end = bytes.iter().position(|b| *b == b'\n');
        let length = end.map_or(bytes.len(), |n| n + 1);
        if frame.len() + length > MAX_FRAME + 1 {
            return Err("フレームが上限を超えました".into());
        }
        frame.extend_from_slice(&bytes[..length]);
        reader.consume(length);
        if end.is_some() {
            return Ok(serde_json::from_slice(&frame)?);
        }
    }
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
    write.write_all(format!("{init}\n").as_bytes()).await?;
    let initialized = read_frame(&mut reader).await?;
    if initialized["error"].is_object() || initialized["result"]["protocolVersion"] != 1 {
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
    write.write_all(format!("{request}\n").as_bytes()).await?;
    // 通知と終端応答は同じ受信ループでID別に配送します。
    loop {
        let value = read_frame(&mut reader).await?;
        if value["method"] == "generation.event" && value["params"]["requestID"] == "request" {
            if let Some(text) = value["params"]["text"].as_str() {
                print!("{text}");
                std::io::Write::flush(&mut std::io::stdout())?;
            }
        } else if value["id"] == "request" {
            if value["error"].is_object() {
                return Err(value["error"]["message"].to_string().into());
            }
            println!("\n{}", value["result"]);
            break;
        }
    }
    Ok(())
}
