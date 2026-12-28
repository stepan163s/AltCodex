// AltCodex adapter for Cockpit Tools, see NOTICE.md. Credentials never cross stdout.
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    fs,
    io::{BufRead, Write},
    os::unix::fs::OpenOptionsExt,
    path::{Path, PathBuf},
    time::Duration,
};
use tokio::sync::mpsc::{self, UnboundedSender};

mod direct;
mod oauth_pending_state;
mod modules {
    pub(crate) use crate::oauth_pending_state;
    pub mod logger {
        pub fn log_info(_: &str) {}
        pub fn log_warn(_: &str) {}
        pub fn log_error(_: &str) {}
    }
    pub mod account {
        pub fn get_data_dir() -> Result<std::path::PathBuf, String> {
            std::env::current_dir().map_err(|e| e.to_string())
        }
    }
    pub mod atomic_write {
        use super::super::*;
        pub fn write_string_atomic(path: &Path, content: &str) -> std::io::Result<()> {
            let tmp = path.with_extension("tmp");
            let _ = fs::remove_file(&tmp);
            let mut f = fs::OpenOptions::new()
                .create_new(true)
                .write(true)
                .mode(0o600)
                .open(&tmp)?;
            f.write_all(content.as_bytes())?;
            f.sync_all()?;
            fs::rename(tmp, path)
        }
        pub fn quarantine_file(path: &Path, _: &str) -> std::io::Result<Option<PathBuf>> {
            // No backup of corrupt authorization material.
            fs::remove_file(path)?;
            Ok(None)
        }
    }
}
mod models {
    pub mod codex {
        #[derive(serde::Serialize, serde::Deserialize)]
        pub struct CodexTokens {
            pub id_token: String,
            pub access_token: String,
            pub refresh_token: Option<String>,
        }
    }
}
use models::codex::CodexTokens;

enum Event {
    Complete,
    Timeout,
    DeviceError,
    Manual(String),
    Cancel,
    Closed,
}
#[derive(Clone)]
pub struct AppHandle(UnboundedSender<Event>);
pub trait Emitter {
    fn emit<T: Serialize>(&self, name: &str, payload: T) -> Result<(), &'static str>;
}
impl Emitter for AppHandle {
    fn emit<T: Serialize>(&self, name: &str, _: T) -> Result<(), &'static str> {
        let event = match name {
            "codex-oauth-login-completed" => Event::Complete,
            "codex-oauth-login-timeout" => Event::Timeout,
            "codex-device-auth-error" => Event::DeviceError,
            _ => return Ok(()),
        };
        self.0.send(event).map_err(|_| "closed")
    }
}
extern crate self as tauri;
#[allow(dead_code)]
mod cockpit {
    include!("codex_oauth.rs");
    pub fn pending() -> Option<(String, String, bool, i64)> {
        hydrate_oauth_state_if_missing();
        OAUTH_STATE.lock().unwrap().as_ref().map(|s| {
            (
                s.login_id.clone(),
                s.auth_url.clone(),
                s.code.is_some(),
                s.expires_at - now_timestamp(),
            )
        })
    }
}

fn jwt(token: &str) -> Option<Value> {
    let bytes = URL_SAFE_NO_PAD.decode(token.split('.').nth(1)?).ok()?;
    serde_json::from_slice(&bytes).ok()
}
fn read_auth() -> Result<Value, &'static str> {
    serde_json::from_slice(&fs::read("auth.json").map_err(|_| "storage")?).map_err(|_| "storage")
}
fn identity(auth: &Value) -> Result<Value, &'static str> {
    let t = &auth["tokens"];
    let id = jwt(t["id_token"].as_str().ok_or("identity")?).ok_or("identity")?;
    let access = jwt(t["access_token"].as_str().ok_or("identity")?).unwrap_or_default();
    let account = "https://api.openai.com/auth";
    let email = id["email"]
        .as_str()
        .or_else(|| access["https://api.openai.com/profile"]["email"].as_str())
        .filter(|s| !s.is_empty())
        .ok_or("identity")?;
    let aid = id[account]["chatgpt_account_id"]
        .as_str()
        .or_else(|| access[account]["chatgpt_account_id"].as_str())
        .or_else(|| t["account_id"].as_str())
        .ok_or("identity")?;
    let plan = id[account]["chatgpt_plan_type"]
        .as_str()
        .or_else(|| access[account]["chatgpt_plan_type"].as_str())
        .unwrap_or("ChatGPT");
    Ok(json!({"event":"success","email":email,"plan":plan,"account":aid}))
}
fn save(tokens: CodexTokens, previous: Option<Value>) -> Result<Value, &'static str> {
    let mut auth = previous.unwrap_or_else(|| json!({"auth_mode":"chatgpt","OPENAI_API_KEY":null}));
    if tokens.access_token.is_empty() {
        return Err("identity");
    }
    let old_account = auth["tokens"]["account_id"].clone();
    auth["tokens"] = json!(tokens);
    auth["tokens"]["account_id"] = old_account;
    let profile = identity(&auth)?;
    auth["tokens"]["account_id"] = profile["account"].clone();
    auth["last_refresh"] = json!(time::OffsetDateTime::now_utc()
        .format(&time::format_description::well_known::Rfc3339)
        .map_err(|_| "storage")?);
    modules::atomic_write::write_string_atomic(Path::new("auth.json"), &auth.to_string())
        .map_err(|_| "storage")?;
    Ok(profile)
}
async fn refresh() -> Result<Value, &'static str> {
    let auth = read_auth()?;
    let t = &auth["tokens"];
    let access = t["access_token"].as_str().ok_or("identity")?;
    let id = t["id_token"].as_str().unwrap_or("");
    let recent = auth["last_refresh"]
        .as_str()
        .and_then(|v| {
            time::OffsetDateTime::parse(v, &time::format_description::well_known::Rfc3339).ok()
        })
        .is_some_and(|v| {
            (0..600)
                .contains(&(time::OffsetDateTime::now_utc().unix_timestamp() - v.unix_timestamp()))
        });
    if !cockpit::is_token_expired(access) && (recent || !cockpit::is_id_token_refresh_due(id)) {
        return Ok(json!({"event":"success"}));
    }
    let rt = t["refresh_token"].as_str().ok_or("reauth")?;
    let fresh = tokio::time::timeout(
        Duration::from_secs(30),
        cockpit::refresh_access_token_with_fallback(rt, Some(id)),
    )
    .await
    .map_err(|_| "network")?
    .map_err(|e| {
        if e.contains("401") || e.contains("invalid_grant") {
            "reauth"
        } else {
            "network"
        }
    })?;
    save(fresh, Some(auth))
}
fn emit(value: Value) {
    let _ = writeln!(std::io::stdout().lock(), "{}", value);
    let _ = std::io::stdout().flush();
}
async fn run(mode: &str) -> Result<Value, &'static str> {
    if mode == "refresh" {
        return refresh().await;
    }
    if Path::new("auth.json").is_file() {
        return identity(&read_auth()?);
    }
    let (tx, mut rx) = mpsc::unbounded_channel();
    let handle = AppHandle(tx.clone());
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            if let Ok(v) = serde_json::from_str::<Value>(&line) {
                if v["cancel"] == true {
                    let _ = tx.send(Event::Cancel);
                    return;
                }
                if let Some(url) = v["callback"].as_str() {
                    let _ = tx.send(Event::Manual(url.into()));
                }
            }
        }
        let _ = tx.send(Event::Closed);
    });
    let (login, seconds, done) = if mode == "device" {
        if cockpit::pending().is_some() {
            cockpit::cancel_oauth_flow_for(None).map_err(|_| "cancel")?;
        }
        let d = cockpit::start_device_auth(handle.clone())
            .await
            .map_err(|_| "device")?;
        emit(json!({"event":"start","url":d.verification_url,"code":d.user_code}));
        (d.login_id, 900, false)
    } else {
        let restored = cockpit::pending().is_some();
        if mode == "restore" && !restored {
            return Ok(json!({"event":"expired"}));
        }
        let b = cockpit::start_oauth_login(handle.clone())
            .await
            .map_err(|e| {
                if e.starts_with("CODEX_OAUTH_PORT_IN_USE") {
                    "port"
                } else {
                    "start"
                }
            })?;
        let (_, _, done, seconds) = cockpit::pending().ok_or("start")?;
        if !done {
            emit(json!({"event":"start","url":b.auth_url,"restored":restored}));
        }
        (b.login_id, seconds.max(1) as u64, done)
    };
    let deadline = tokio::time::Instant::now() + Duration::from_secs(seconds);
    if !done {
        loop {
            match tokio::time::timeout_at(deadline, rx.recv()).await {
                Ok(Some(Event::Complete)) => break,
                Ok(Some(Event::Manual(url))) if mode != "device" => {
                    let local = url::Url::parse(&url).ok().is_some_and(|u| {
                        u.scheme() == "http"
                            && matches!(u.host_str(), Some("localhost" | "127.0.0.1"))
                            && u.port() == Some(cockpit::get_callback_port())
                            && u.path() == "/auth/callback"
                    });
                    if local && cockpit::submit_callback_url(&login, &url).is_ok() {
                        break;
                    }
                    emit(json!({"event":"invalid"}))
                }
                Ok(Some(Event::DeviceError)) => return Err("device"),
                Ok(Some(Event::Closed)) | Ok(None) => return Err("closed"),
                Ok(Some(Event::Cancel)) => {
                    let _ = cockpit::cancel_oauth_flow_for(Some(&login));
                    return Err("cancel");
                }
                Ok(Some(Event::Manual(_))) => continue,
                _ => {
                    let _ = cockpit::cancel_oauth_flow_for(Some(&login));
                    return Err("timeout");
                }
            }
        }
    }
    emit(json!({"event":"exchange"}));
    let exchange = tokio::time::timeout(
        Duration::from_secs(30),
        cockpit::complete_oauth_login(&login),
    );
    tokio::pin!(exchange);
    loop {
        tokio::select! {
            biased;
            message=rx.recv()=>match message {
                Some(Event::Cancel)=>{let _=cockpit::cancel_oauth_flow_for(Some(&login));return Err("cancel")},
                Some(Event::Closed)|None=>return Err("closed"),
                _=>continue
            },
            result=&mut exchange=>return save(result.map_err(|_|"network")?.map_err(|_|"exchange")?,None)
        }
    }
}
#[tokio::main(worker_threads = 2)]
async fn main() {
    let mode = std::env::args().nth(1).unwrap_or_default();
    if mode == "route" || mode == "repair" {
        let Some(path) = std::env::args_os().nth(2) else {
            return;
        };
        let result = direct::run(path.into(), mode == "repair").await;
        emit(match result {
            Ok(()) => json!({"event":"stopped"}),
            Err(code) => json!({"event":"error","code":code}),
        });
        return;
    }
    if !matches!(mode.as_str(), "browser" | "device" | "refresh" | "restore") {
        return;
    }
    let result = run(&mode).await;
    if result.is_err() && result != Err("closed") && mode != "refresh" {
        let _ = modules::oauth_pending_state::clear("codex_oauth_pending.json");
    }
    emit(result.unwrap_or_else(|code| json!({"event":"error","code":code})));
}
