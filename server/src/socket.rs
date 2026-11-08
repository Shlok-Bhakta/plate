//! Local access for agents on crabcake. The database and its key stay inside the service, which
//! answers one JSON request per connection on a Unix socket. The kernel says who is calling
//! (SO_PEERCRED); only root and crabcake are served. Unlike health's socket, this one can write.

use crate::db::{self, State};
use crate::http::{self, Gate};
use crate::{catalog, goals, service};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

const MAX_LINE: u64 = 64 << 20;

pub fn path() -> PathBuf {
    std::env::var_os("FOOD_SOCKET").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/run/personal-food/food.sock"))
}

fn allowed(uid: u32) -> bool {
    let reader = std::env::var("FOOD_READER_UID").ok().and_then(|v| v.parse::<u32>().ok()).unwrap_or(1000);
    uid == 0 || uid == reader || uid == unsafe { libc::getuid() }
}

pub fn spawn(state: Arc<State>) -> Result<(), String> {
    let path = path();
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path).map_err(|e| format!("can't listen on {}: {e}", path.display()))?;
    // Anyone may connect; the peer check decides who is answered.
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o666)).map_err(|e| e.to_string())?;
    std::thread::Builder::new()
        .name("socket".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                accept(&state, stream, &CLIENTS);
            }
        })
        .map_err(|e| format!("can't start the socket thread: {e}"))?;
    Ok(())
}

/// Connections served at once; past this a caller is told to try again.
static CLIENTS: Gate = Gate::new(16);

fn accept(state: &Arc<State>, stream: UnixStream, gate: &'static Gate) {
    let Some(pass) = gate.enter() else {
        refuse(stream, "the food service is busy; try again");
        return;
    };
    // A second handle on the connection, to answer on if its thread can't start.
    let spare = stream.try_clone();
    let state = state.clone();
    let spawned = std::thread::Builder::new().name("socket-client".into()).spawn(move || {
        let _pass = pass;
        serve_client(&state, stream);
    });
    if let Err(error) = spawned {
        eprintln!("can't start a socket thread: {error}");
        if let Ok(stream) = spare {
            refuse(stream, "the food service can't start a worker; try again");
        }
    }
}

fn refuse(mut stream: UnixStream, error: &str) {
    let _ = stream.set_write_timeout(Some(Duration::from_secs(1)));
    let _ = stream.write_all((json!({"ok": false, "error": error}).to_string() + "\n").as_bytes());
}

fn peer_uid(stream: &UnixStream) -> Option<u32> {
    use std::os::fd::AsRawFd;
    let mut cred = libc::ucred { pid: 0, uid: u32::MAX, gid: 0 };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let result = unsafe {
        libc::getsockopt(stream.as_raw_fd(), libc::SOL_SOCKET, libc::SO_PEERCRED,
                         &mut cred as *mut libc::ucred as *mut libc::c_void, &mut len)
    };
    (result == 0).then_some(cred.uid)
}

fn serve_client(state: &State, mut stream: UnixStream) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(120)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(120)));
    let reply = match peer_uid(&stream) {
        Some(uid) if allowed(uid) => {
            let mut line = String::new();
            match BufReader::new((&stream).take(MAX_LINE)).read_line(&mut line) {
                Ok(_) => handle(state, &line),
                Err(e) => json!({"ok": false, "error": e.to_string()}),
            }
        }
        _ => json!({"ok": false, "error": "not allowed"}),
    };
    let _ = stream.write_all((reply.to_string() + "\n").as_bytes());
}

fn text<'a>(request: &'a Value, key: &str) -> Result<&'a str, String> {
    request[key].as_str().ok_or_else(|| format!("{} needs {key}", request["cmd"]))
}

pub fn handle(state: &State, line: &str) -> Value {
    let Ok(request) = serde_json::from_str::<Value>(line) else {
        return json!({"ok": false, "error": "send one JSON object per line"});
    };
    let r = &request;
    let result: Result<Value, String> = match r["cmd"].as_str().unwrap_or("") {
        "ping" => Ok(json!({"version": db::version(&state.lock())})),
        "query" => (|| {
            let sql = text(r, "sql")?;
            let (rows, truncated) = db::run_query(&db::open_read_only()?, sql)?;
            Ok(json!({"rows": rows, "truncated": truncated}))
        })(),
        "rotate-token" => (|| {
            let grace = r["grace_hours"].as_i64().unwrap_or(48);
            let (token, expires) = state.write(|db| db::rotate_token(db, grace))?;
            Ok(json!({"token": token, "old_tokens_expire": expires}))
        })(),
        "log" => service::log(state, r["items"].as_array().map(Vec::as_slice).unwrap_or(&[])),
        "edit" => text(r, "id").and_then(|id| service::edit(state, id, &r["changes"])).map(|e| json!({"entry": e})),
        "rm" => {
            let ids: Vec<String> = r["ids"].as_array().map(|l| l.iter().filter_map(|v| v.as_str().map(str::to_string)).collect()).unwrap_or_default();
            let table = if r["table"] == "foods" { "foods" } else { "entries" };
            service::remove(state, table, &ids)
        }
        "today" => text(r, "date").and_then(|day| service::day_summary(&state.lock(), day)),
        "entries" => service::entries(&state.lock(), r["from"].as_str().unwrap_or(""), r["to"].as_str().unwrap_or("")),
        "search" => service::search(state, text(r, "q").unwrap_or(""), r["limit"].as_u64().unwrap_or(15) as usize, r["off"] != false),
        "barcode" => text(r, "code").and_then(|code| service::barcode(state, code)).map(|food| json!({"food": food})),
        "suggest" => service::suggest(&state.lock(), r["meal"].as_str(), r["day"].as_str()),
        "foods" => service::list_foods(&state.lock(), r["favorites"] == true),
        "food-add" => service::add_food(state, &r["food"]).map(|f| json!({"food": f})),
        "fav" => text(r, "id").and_then(|id| service::favorite(state, id, r["on"] != false)).map(|f| json!({"food": f})),
        "goals" => goals::current(&state.lock()).map(|g| json!({"goals": g})),
        "goals-update" => service::update_goals(state, &r["changes"]).map(|g| json!({"goals": g})),
        "report" => service::report(&state.lock(), r["days"].as_i64().unwrap_or(7)),
        "health" => service::health(state, r),
        "sync" => crate::store::sync(&state.lock(), r["since"].as_i64().unwrap_or(0)),
        "mutations" => http::mutations(state, r["mutations"].as_array().map(Vec::as_slice).unwrap_or(&[])),
        "catalog-import" => state
            .write(|db| catalog::import(db, r["items"].as_array().map(Vec::as_slice).unwrap_or(&[])))
            .map(|n| json!({"imported": n})),
        "catalog-finish" => state.write(|db| catalog::finish(db, &r["sources"])),
        other => Err(format!("unknown cmd {other:?}")),
    };
    match result {
        Ok(mut value) => {
            if let Some(object) = value.as_object_mut() {
                object.insert("ok".into(), json!(true));
                value
            } else {
                json!({"ok": true, "value": value})
            }
        }
        Err(error) => json!({"ok": false, "error": error}),
    }
}

/// The client side, used by every CLI command.
pub fn call(request: Value) -> Result<Value, String> {
    let path = path();
    let mut stream = UnixStream::connect(&path).map_err(|e| format!("can't reach the food service at {}: {e}", path.display()))?;
    stream.write_all((request.to_string() + "\n").as_bytes()).map_err(|e| e.to_string())?;
    let mut reply = String::new();
    stream.read_to_string(&mut reply).map_err(|e| e.to_string())?;
    let reply: Value = serde_json::from_str(&reply).map_err(|_| format!("bad reply: {reply}"))?;
    if reply.get("ok") == Some(&Value::Bool(true)) {
        Ok(reply)
    } else {
        Err(reply.get("error").and_then(Value::as_str).unwrap_or("failed").to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_root_crabcake_and_the_service_are_served() {
        std::env::set_var("FOOD_READER_UID", "1000");
        assert!(allowed(0) && allowed(1000) && allowed(unsafe { libc::getuid() }));
        if unsafe { libc::getuid() } != 1234 {
            assert!(!allowed(1234));
        }
    }

    #[test]
    fn a_full_socket_refuses_with_an_error() {
        let state = Arc::new(State::new(db::memory()));
        let gate: &'static Gate = Box::leak(Box::new(Gate::new(1)));
        let held = gate.enter();
        let (ours, theirs) = UnixStream::pair().unwrap();
        accept(&state, theirs, gate);
        let mut reply = String::new();
        BufReader::new(&ours).read_line(&mut reply).unwrap();
        let reply: Value = serde_json::from_str(&reply).unwrap();
        assert_eq!(reply["ok"], false);
        assert!(reply["error"].as_str().unwrap().contains("busy"));
        drop(held);
        // With room again, the connection is served (and its pass given back after).
        let (mut ours, theirs) = UnixStream::pair().unwrap();
        accept(&state, theirs, gate);
        ours.write_all(b"{\"cmd\":\"ping\"}\n").unwrap();
        let mut reply = String::new();
        ours.read_to_string(&mut reply).unwrap();
        assert!(reply.contains("\"ok\":true"), "{reply}");
        std::thread::sleep(Duration::from_millis(50));
        assert!(gate.enter().is_some());
    }

    #[test]
    fn requests_are_checked() {
        let state = State::new(db::memory());
        assert_eq!(handle(&state, "not json")["ok"], false);
        assert_eq!(handle(&state, r#"{"cmd":"drop"}"#)["ok"], false);
        assert_eq!(handle(&state, r#"{"cmd":"ping"}"#)["ok"], true);
        assert_eq!(handle(&state, r#"{"cmd":"log","items":[{"name":"x"}]}"#)["ok"], false);
    }
}
