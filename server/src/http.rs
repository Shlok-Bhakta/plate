//! The app's HTTP API on 127.0.0.1:18792, exposed to the tailnet by `tailscale serve`. One thread
//! per request, so a long-poll doesn't hold up anything else.

use crate::db::{self, State};
use crate::{nutrients, service, store};
use serde_json::{json, Value};
use std::io::Read;
use std::sync::Arc;
use std::time::Duration;
use tiny_http::{Header, Method, Request, Response, Server};

const MAX_BODY: u64 = 8 * 1024 * 1024;

pub fn serve(state: Arc<State>) -> Result<(), String> {
    let listen = std::env::var("FOOD_LISTEN").unwrap_or_else(|_| "127.0.0.1:18792".to_string());
    let server = Server::http(&listen).map_err(|e| format!("can't listen on {listen}: {e}"))?;
    eprintln!("listening on {listen}");
    for request in server.incoming_requests() {
        let state = state.clone();
        std::thread::spawn(move || respond(&state, request));
    }
    Ok(())
}

fn respond(state: &State, mut request: Request) {
    let started = std::time::Instant::now();
    let (method, url) = (request.method().clone(), request.url().to_string());
    let (path, query) = url.split_once('?').unwrap_or((&url, ""));
    let (status, body) = match handle(state, &mut request, &method, path, query) {
        Ok(body) => (200, body),
        Err((status, error)) => (status, json!({"error": error})),
    };
    // Paths only: search terms and barcodes stay out of the journal.
    let shown = if path.starts_with("/v1/barcode/") { "/v1/barcode/…" } else { path };
    eprintln!("{method} {shown} -> {status} in {} ms", started.elapsed().as_millis());
    let header = Header::from_bytes("Content-Type", "application/json").expect("static header");
    let _ = request.respond(Response::from_string(body.to_string()).with_status_code(status).with_header(header));
}

type Reply = Result<Value, (u16, String)>;

fn bad(error: impl Into<String>) -> (u16, String) {
    (400, error.into())
}

fn server_error(error: String) -> (u16, String) {
    (500, error)
}

pub fn param(query: &str, name: &str) -> Option<String> {
    query.split('&').filter_map(|pair| pair.split_once('=').or(Some((pair, "")))).find(|(k, _)| *k == name).map(|(_, v)| decode(v))
}

fn decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = bytes.get(i + 1..i + 3).and_then(|h| std::str::from_utf8(h).ok()).and_then(|h| u8::from_str_radix(h, 16).ok());
        match (bytes[i], hex) {
            (b'+', _) => out.push(b' '),
            (b'%', Some(b)) => {
                out.push(b);
                i += 2;
            }
            (b, _) => out.push(b),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn authorized(state: &State, request: &Request) -> bool {
    // Tokens are stored hashed, so comparing hashes needs no constant-time trick.
    request.headers().iter().any(|h| {
        h.field.equiv("Authorization") && h.value.as_str().strip_prefix("Bearer ").is_some_and(|t| db::token_valid(&state.lock(), t.trim()))
    })
}

fn handle(state: &State, request: &mut Request, method: &Method, path: &str, query: &str) -> Reply {
    if (method, path) == (&Method::Get, "/v1/ping") {
        return Ok(json!({"ok": true, "version": db::version(&state.lock())}));
    }
    if !path.starts_with("/v1/") {
        return Err((404, "not found".into()));
    }
    if !authorized(state, request) {
        return Err((401, "bad or missing token".into()));
    }
    match (method, path) {
        (Method::Get, "/v1/meta") => Ok(nutrients::meta()),
        (Method::Get, "/v1/sync") => {
            let since = param(query, "since").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0).max(0);
            let wait = param(query, "wait").and_then(|s| s.parse::<f64>().ok()).unwrap_or(0.0).clamp(0.0, 25.0);
            let current = db::version(&state.lock());
            // A client ahead of the server (a restored database) gets everything again.
            if since > current {
                let mut snapshot = store::sync(&state.lock(), 0).map_err(server_error)?;
                snapshot["reset"] = json!(true);
                return Ok(snapshot);
            }
            if wait > 0.0 && current <= since {
                state.wait_past(since, Duration::from_secs_f64(wait));
            }
            store::sync(&state.lock(), since).map_err(server_error)
        }
        (Method::Post, "/v1/mutations") => {
            let body = read_json(request)?;
            let list = body["mutations"].as_array().ok_or_else(|| bad("send {\"mutations\": [...]}"))?;
            mutations(state, list).map_err(server_error)
        }
        (Method::Get, "/v1/search") => {
            let q = param(query, "q").unwrap_or_default();
            if q.trim().is_empty() {
                return Ok(json!({"results": []}));
            }
            let limit = param(query, "limit").and_then(|s| s.parse().ok()).unwrap_or(25);
            let with_off = param(query, "off").as_deref() != Some("0");
            service::search(state, &q, limit, with_off).map_err(server_error)
        }
        (Method::Get, "/v1/suggest") => {
            let (meal, day) = (param(query, "meal"), param(query, "day"));
            service::suggest(&state.lock(), meal.as_deref(), day.as_deref()).map_err(server_error)
        }
        (Method::Get, p) if p.starts_with("/v1/barcode/") => {
            let code = &p["/v1/barcode/".len()..];
            match service::barcode(state, code) {
                Ok(Some(food)) => Ok(json!({"food": food})),
                Ok(None) => Err((404, format!("no product with barcode {code}"))),
                Err(e) if e.starts_with("a barcode") => Err(bad(e)),
                Err(e) => Err((502, e)),
            }
        }
        _ => Err((404, "not found".into())),
    }
}

fn read_json(request: &mut Request) -> Result<Value, (u16, String)> {
    if request.body_length().is_some_and(|n| n as u64 > MAX_BODY) {
        return Err((413, "body over 8 MB".into()));
    }
    let mut body = Vec::new();
    if request.as_reader().take(MAX_BODY + 1).read_to_end(&mut body).is_err() || body.len() as u64 > MAX_BODY {
        return Err((413, "body unreadable or over 8 MB".into()));
    }
    serde_json::from_slice(&body).map_err(|e| bad(format!("body is not JSON: {e}")))
}

/// Applies a batch in one transaction. A bad mutation is reported and skipped, so one broken row
/// can't wedge the phone's outbox.
pub fn mutations(state: &State, list: &[Value]) -> Result<Value, String> {
    state.write(|db| {
        let mut applied = 0;
        let mut ids = serde_json::Map::new();
        let mut errors = Vec::new();
        for (i, m) in list.iter().enumerate() {
            let (table, op) = (m["table"].as_str().unwrap_or(""), m["op"].as_str().unwrap_or(""));
            match store::apply_from(db, table, op, &m["row"], store::Origin::App) {
                Ok(outcome) => {
                    applied += usize::from(outcome.applied);
                    if let Some(sent) = m["row"]["id"].as_str().filter(|sent| *sent != outcome.id) {
                        ids.insert(sent.to_string(), json!(outcome.id));
                    }
                }
                Err(error) => errors.push(json!({"index": i, "error": error})),
            }
        }
        Ok(json!({"version": db::version(db), "applied": applied, "ids": ids, "errors": errors}))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const T: i64 = 1_790_000_000_000;

    #[test]
    fn query_params_decode() {
        assert_eq!(param("q=chicken+breast&limit=5", "q").unwrap(), "chicken breast");
        assert_eq!(param("q=caf%C3%A9%20au%20lait", "q").unwrap(), "café au lait");
        assert_eq!(param("q=100%", "q").unwrap(), "100%");
        assert_eq!(param("since=4", "wait"), None);
    }

    #[test]
    fn mutation_batches_skip_bad_rows_and_report_dedupes() {
        let state = State::new(db::memory());
        let out = mutations(&state, &[
            json!({"table": "foods", "op": "upsert", "row": {"id": "a", "name": "Oats", "source_ref": "fdc:1", "updated_at": T + 1}}),
            json!({"table": "foods", "op": "upsert", "row": {"id": "b", "name": "Oats", "source_ref": "fdc:1", "updated_at": T + 2}}),
            json!({"table": "health_days", "op": "upsert", "row": {"id": "2026-11-08"}}),
            json!({"table": "entries", "op": "upsert", "row": {"id": "e", "food_id": "b", "day": "2026-11-08", "updated_at": T + 3}}),
            json!({"table": "entries", "op": "upsert", "row": {"id": "late", "day": "2026-11-08", "updated_at": i64::MAX}}),
            json!({"table": "entries", "op": "upsert", "row": "not an object"}),
        ]).unwrap();
        assert_eq!(out["applied"], 3);
        assert_eq!(out["ids"]["b"], "a");
        assert_eq!(out["errors"][0]["index"], 2);
        assert_eq!(out["errors"][1]["index"], 4);
        assert!(out["errors"][1]["error"].as_str().unwrap().contains("updated_at"));
        assert_eq!(out["errors"][2]["index"], 5);
        assert_eq!(store::live(&state.lock(), "entries", "e").unwrap().unwrap()["food_id"], "a");
    }

    #[test]
    fn long_poll_wakes_on_a_write() {
        let state = Arc::new(State::new(db::memory()));
        let waiter = state.clone();
        let started = std::time::Instant::now();
        let handle = std::thread::spawn(move || waiter.wait_past(0, Duration::from_secs(10)));
        std::thread::sleep(Duration::from_millis(100));
        mutations(&state, &[json!({"table": "entries", "op": "upsert", "row": {"id": "e", "day": "2026-11-08", "updated_at": T + 1}})]).unwrap();
        assert!(handle.join().unwrap() > 0);
        assert!(started.elapsed() < Duration::from_secs(2));
        let started = std::time::Instant::now();
        state.wait_past(100, Duration::from_millis(200));
        assert!(started.elapsed() >= Duration::from_millis(200));
    }
}
