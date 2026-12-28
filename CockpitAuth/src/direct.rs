// Local Responses relay. Profile selection stays in the same Swift controller as the queue.
use super::{emit, json, Value};
use axum::{
    body::{Body, Bytes},
    extract::{DefaultBodyLimit, State},
    http::{HeaderMap, Method, StatusCode, Uri},
    response::{IntoResponse, Response},
    Router,
};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::{BufRead, Write},
    os::unix::fs::OpenOptionsExt,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};
use tokio::sync::{mpsc, oneshot};
use toml_edit::DocumentMut;
const UPSTREAM: &str = "https://chatgpt.com/backend-api/codex";
const KEY: &str = "openai_base_url";
const JOURNAL: &str = "direct-route.json";

fn read(path: &Path) -> Result<String, &'static str> {
    if path.is_symlink() {
        return Err("symlink");
    }
    match fs::read_to_string(path) {
        Ok(s) => Ok(s),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(_) => Err("config"),
    }
}
fn replace(path: &Path, prior: &str, text: &str) -> Result<(), &'static str> {
    let tmp = path.with_file_name(format!(".altcodex-{:016x}.tmp", rand::random::<u64>()));
    let mut f = fs::OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(&tmp)
        .map_err(|_| "config")?;
    let result = (|| {
        f.write_all(text.as_bytes())
            .and_then(|_| f.sync_all())
            .map_err(|_| "config")?;
        if read(path)? != prior {
            return Err("conflict");
        }
        fs::rename(&tmp, path).map_err(|_| "config")
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}
fn install(path: &Path, url: &str) -> Result<(), &'static str> {
    let original = read(path)?;
    let mut doc = original.parse::<DocumentMut>().map_err(|_| "config")?;
    if doc
        .get("model_provider")
        .is_some_and(|p| p.as_str() != Some("openai"))
    {
        return Err("provider");
    }
    if doc.get(KEY).is_some_and(|v| v.as_str().is_none()) {
        return Err("config");
    }
    let existed = path.exists();
    doc[KEY] = toml_edit::value(url);
    let updated = doc.to_string();
    let record = json!({"url":url,"before":original,"existed":existed});
    replace(Path::new(JOURNAL), "", &record.to_string())?;
    replace(path, &original, &updated)
}
fn restore(path: &Path) -> Result<bool, &'static str> {
    if !Path::new(JOURNAL).exists() {
        return Ok(false);
    }
    let record: Value = serde_json::from_str(&read(Path::new(JOURNAL))?).map_err(|_| "restore")?;
    let previous = record["before"].as_str().ok_or("restore")?;
    let url = record["url"].as_str().ok_or("restore")?;
    let now = read(path)?;
    let mut current = now.parse::<DocumentMut>().map_err(|_| "restore")?;
    let owned = current.get(KEY).and_then(|v| v.as_str()) == Some(url);
    if owned {
        let mut old = previous.parse::<DocumentMut>().map_err(|_| "restore")?;
        let prior = old.get(KEY).cloned();
        old[KEY] = toml_edit::value(url);
        if old.to_string() == now {
            if record["existed"] == false && previous.is_empty() {
                if read(path)? != now {
                    return Err("conflict");
                }
                fs::remove_file(path).map_err(|_| "restore")?;
            } else {
                replace(path, &now, previous)?;
            }
        } else {
            if let Some(v) = prior {
                current[KEY] = v;
            } else {
                current.remove(KEY);
            }
            replace(path, &now, &current.to_string())?;
        }
    }
    fs::remove_file(JOURNAL).map_err(|_| "restore")?;
    Ok(owned)
}
type Replies = Arc<Mutex<HashMap<u64, oneshot::Sender<String>>>>;
struct Relay {
    client: reqwest::Client,
    host: String,
    base: String,
    replies: Replies,
    sequence: AtomicU64,
}
impl Relay {
    async fn select(&self, thread: &str, attempt: usize) -> Option<String> {
        let seq = self.sequence.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        self.replies.lock().ok()?.insert(seq, tx);
        emit(json!({"event":"choose","id":seq,"thread":thread,"attempt":attempt}));
        let value = tokio::time::timeout(Duration::from_secs(8), rx).await;
        self.replies.lock().ok()?.remove(&seq);
        let id = value.ok()?.ok()?;
        if id.len() != 36 || !id.chars().all(|c| c.is_ascii_hexdigit() || c == '-') {
            return None;
        }
        Some(id)
    }
}
fn error(status: StatusCode, text: &str) -> Response {
    (
        status,
        axum::Json(json!({"error":{"message":text,"type":"altcodex_error"}})),
    )
        .into_response()
}
fn quota(data: &[u8]) -> bool {
    let Ok(value) = serde_json::from_slice::<Value>(data) else {
        return false;
    };
    ["type", "code"].iter().any(|key| {
        matches!(
            value["error"][key].as_str(),
            Some("usage_limit_reached" | "usage_limit_exceeded" | "quota_exceeded")
        )
    })
}
async fn relay(
    State(app): State<Arc<Relay>>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if headers.get("host").and_then(|s| s.to_str().ok()) != Some(&app.host)
        || headers.contains_key("origin")
        || !headers.contains_key("authorization")
    {
        return StatusCode::FORBIDDEN.into_response();
    }
    let Some(route) = uri.path().strip_prefix(&app.base) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    if method == Method::GET && route == "/responses" && headers.contains_key("upgrade") {
        // Codex supports a 426 handshake fallback to HTTP SSE, including on the first turn.
        return StatusCode::UPGRADE_REQUIRED.into_response();
    }
    if !((method == Method::GET && route == "/models")
        || (method == Method::POST && matches!(route, "/responses" | "/responses/compact")))
    {
        return StatusCode::NOT_FOUND.into_response();
    }
    let tid = ["thread-id", "session-id", "session_id"]
        .into_iter()
        .find_map(|k| headers.get(k))
        .map(|v| URL_SAFE_NO_PAD.encode(Sha256::digest(v.as_bytes())))
        .unwrap_or_default();
    let mut attempted = HashSet::new();
    let mut target = format!("{UPSTREAM}{route}");
    if let Some(q) = uri.query() {
        target.push('?');
        target.push_str(q);
    }
    loop {
        let Some(profile) = app.select(&tid, attempted.len()).await else {
            // Only a confirmed upstream quota rejection advances this loop.
            if !attempted.is_empty() {
                return (
                    StatusCode::TOO_MANY_REQUESTS,
                    axum::Json(json!({"error":{
                        "type":"usage_limit_reached",
                        "message":"AltCodex: доступный лимит исчерпан."
                    }})),
                )
                    .into_response();
            }
            return error(
                StatusCode::TOO_MANY_REQUESTS,
                "AltCodex: нет доступного аккаунта. Проверьте лимиты и подключение в AltCodex.",
            );
        };
        if !attempted.insert(profile.clone()) {
            return error(
                StatusCode::TOO_MANY_REQUESTS,
                "AltCodex: доступный лимит исчерпан.",
            );
        }
        let file = Path::new(&profile).join("auth.json");
        let auth: Value = fs::read(file)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        let (Some(token), Some(account)) = (
            auth["tokens"]["access_token"].as_str(),
            auth["tokens"]["account_id"].as_str(),
        ) else {
            return error(
                StatusCode::BAD_GATEWAY,
                "AltCodex: требуется повторный вход.",
            );
        };
        let mut request = app
            .client
            .request(method.clone(), &target)
            .bearer_auth(token)
            .header("chatgpt-account-id", account);
        for key in [
            "content-type",
            "content-encoding",
            "accept",
            "user-agent",
            "version",
            "originator",
            "openai-beta",
            "session-id",
            "session_id",
            "thread-id",
            "x-client-request-id",
            "x-codex-beta-features",
            "x-codex-window-id",
            "x-codex-turn-metadata",
            "x-codex-exclude",
            "x-codex-exclude-stream-fields",
            "x-codex-parent-thread-id",
            "x-codex-root-turn-id",
            "x-openai-subagent",
            "x-openai-internal-codex-responses-lite",
            "x-oai-attestation",
        ] {
            if let Some(v) = headers.get(key) {
                request = request.header(key, v)
            }
        }
        let Ok(mut upstream) = request.body(body.clone()).send().await else {
            return error(
                StatusCode::BAD_GATEWAY,
                "AltCodex: нет соединения с ChatGPT.",
            );
        };
        let status = upstream.status();
        let mut response = Response::builder().status(status);
        for (name, value) in upstream.headers() {
            if matches!(
                name.as_str(),
                "content-type"
                    | "content-encoding"
                    | "retry-after"
                    | "x-request-id"
                    | "etag"
                    | "openai-model"
                    | "x-models-etag"
                    | "x-reasoning-included"
            ) || name.as_str().starts_with("x-codex-")
            {
                response = response.header(name, value)
            }
        }
        let payload = if status == StatusCode::TOO_MANY_REQUESTS {
            let mut data = Vec::new();
            loop {
                match upstream.chunk().await {
                    Ok(Some(chunk)) if data.len() + chunk.len() <= 256 * 1024 => {
                        data.extend_from_slice(&chunk)
                    }
                    Ok(None) => break,
                    _ => return error(status, "AltCodex: получен отказ 429."),
                }
            }
            if quota(&data) {
                emit(json!({"event":"quota","profile":profile}));
                continue;
            }
            Body::from(data)
        } else {
            if status.is_success() && route != "/models" {
                emit(json!({"event":"served","profile":profile,"thread":tid}));
            }
            Body::from_stream(upstream.bytes_stream())
        };
        return response
            .body(payload)
            .unwrap_or_else(|_| StatusCode::BAD_GATEWAY.into_response());
    }
}

pub async fn run(path: PathBuf, repair: bool) -> Result<(), &'static str> {
    if path.file_name().and_then(|v| v.to_str()) != Some("config.toml") {
        return Err("config");
    }
    let lock = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .mode(0o600)
        .open("direct.lock")
        .map_err(|_| "config")?;
    lock.try_lock().map_err(|_| "busy")?;
    restore(&path)?;
    if repair {
        return Ok(());
    }
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .map_err(|_| "bind")?;
    let host = listener.local_addr().map_err(|_| "bind")?.to_string();
    let base = format!(
        "/altcodex-{}/v1",
        URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>())
    );
    let url = format!("http://{host}{base}");
    let replies = Replies::default();
    let app = Arc::new(Relay {
        host,
        base,
        replies: replies.clone(),
        sequence: AtomicU64::new(1),
        client: reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(20))
            .read_timeout(Duration::from_secs(180))
            .build()
            .map_err(|_| "client")?,
    });
    let router = Router::new()
        .fallback(relay)
        .layer(DefaultBodyLimit::max(64 * 1024 * 1024))
        .with_state(app);
    let (tx, mut rx) = mpsc::channel::<()>(1);
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            let Ok(msg) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            if msg["stop"] == true {
                break;
            }
            if let Some(seq) = msg["id"].as_u64() {
                if let Some(sender) = replies.lock().unwrap().remove(&seq) {
                    let _ = sender.send(msg["profile"].as_str().unwrap_or("").into());
                }
            }
        }
        let _ = tx.blocking_send(());
    });
    install(&path, &url)?;
    let server = tokio::spawn(async move { axum::serve(listener, router).await });
    emit(json!({"event":"listening"}));
    let result = loop {
        tokio::select! {
        _=rx.recv()=>break Ok(()),
        _=tokio::time::sleep(Duration::from_secs(3))=>{
        if server.is_finished(){break Err("bind")}
        let config=read(&path).ok().and_then(|v|v.parse::<DocumentMut>().ok());
        if config.as_ref().and_then(|v|v.get(KEY)).and_then(|v|v.as_str())!=Some(&url){break Err("conflict")}
        }
        }
    };
    restore(&path)?;
    server.abort();
    result
}
