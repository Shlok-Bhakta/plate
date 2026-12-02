//! The `food` command line, for people, scripts and agents. Readable text by default, JSON with
//! --json. Its documentation is its help (help.rs).

use crate::socket::call;
use crate::{config, healthimport, healthpull, help, nutrients, time, usda};
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::io::Read;

const SWITCHES: &[&str] = &["json", "json-out", "favorites", "off", "no-off", "help", "force", "yes", "key-stdin", "default", "set", "reset", "dry-run"];

/// A short usage error that points at the command's help.
fn usage(command: &str, message: impl std::fmt::Display) -> String {
    format!("{message}\n  see `food {command} --help`")
}

/// The flags each command takes, besides --json. `true`: the nutrient flags too.
fn allowed_flags(command: &str) -> Option<(&'static [&'static str], bool)> {
    Some(match command {
        "today" => (&["date"], false),
        "log" => (&["catalog", "food", "servings", "grams", "meal", "date", "note", "brand", "json-out", "n"], true),
        "entries" => (&["date", "from", "to"], false),
        "edit" => (&["servings", "grams", "meal", "date", "name", "note", "n"], true),
        "search" => (&["limit", "no-off"], false),
        "suggest" => (&["meal"], false),
        "food" => (&["favorites", "off"], false),
        "report" => (&["days"], false),
        "workout" => (&["date", "from", "to"], false),
        "routine" => (&["session", "rest", "increment-kg", "increment-lb"], false),
        "health" => (&["format", "birth-date", "sex", "height-cm"], false),
        "init" => (&["data-dir", "listen", "timezone", "encryption", "force"], false),
        "agent" => (&["base-url", "model", "key-stdin", "auto-log", "max-jobs", "photo", "text", "meal", "date", "yes", "default", "set",
                      "reset", "effort", "verify-matches", "dry-run"], false),
        "rm" | "barcode" | "recipe" | "goals" | "health-refresh" | "query" | "rotate-token" | "token" | "seed-usda" | "config"
        | "export" | "import" => (&[], false),
        _ => return None,
    })
}

struct Args {
    command: String,
    positional: Vec<String>,
    flags: HashMap<String, Vec<String>>,
}

impl Args {
    fn parse(command: &str, raw: &[String]) -> Result<Args, String> {
        let mut positional = Vec::new();
        let mut flags: HashMap<String, Vec<String>> = HashMap::new();
        let mut i = 0;
        while i < raw.len() {
            let arg = &raw[i];
            if let Some(name) = arg.strip_prefix("--") {
                let (name, inline) = match name.split_once('=') {
                    Some((n, v)) => (n.to_string(), Some(v.to_string())),
                    None => (name.to_string(), None),
                };
                if SWITCHES.contains(&name.as_str()) {
                    flags.entry(name).or_default().push(String::new());
                } else {
                    let value = match inline {
                        Some(v) => v,
                        None => {
                            i += 1;
                            raw.get(i).cloned().ok_or_else(|| usage(command, format!("--{name} needs a value")))?
                        }
                    };
                    flags.entry(name).or_default().push(value);
                }
            } else {
                positional.push(arg.clone());
            }
            i += 1;
        }
        let args = Args { command: command.to_string(), positional, flags };
        if let Some((allowed, nutrient_flags)) = allowed_flags(command) {
            for name in args.flags.keys() {
                let known = matches!(name.as_str(), "json" | "help") || allowed.contains(&name.as_str()) || (nutrient_flags && nutrients::find(name).is_some());
                if !known {
                    return Err(usage(command, format!("food {command} has no --{name}")));
                }
            }
        }
        Ok(args)
    }

    fn usage(&self, message: impl std::fmt::Display) -> String {
        usage(&self.command, message)
    }

    fn has(&self, name: &str) -> bool {
        self.flags.contains_key(name)
    }

    fn get(&self, name: &str) -> Option<&str> {
        self.flags.get(name).and_then(|v| v.last()).map(String::as_str)
    }

    fn number(&self, name: &str) -> Result<Option<f64>, String> {
        self.get(name).map(|v| v.parse::<f64>().map_err(|_| self.usage(format!("--{name} needs a number, not {v:?}")))).transpose()
    }

    fn pos(&self, i: usize) -> Option<&str> {
        self.positional.get(i).map(String::as_str)
    }
}

fn stdin_json() -> Result<Value, String> {
    let mut text = String::new();
    std::io::stdin().read_to_string(&mut text).map_err(|e| e.to_string())?;
    serde_json::from_str(&text).map_err(|e| format!("stdin is not JSON: {e}"))
}

fn print_json(value: &Value) {
    let mut value = value.clone();
    if let Some(o) = value.as_object_mut() {
        o.remove("ok");
    }
    println!("{}", serde_json::to_string_pretty(&value).unwrap_or_default());
}

/// True when the command line asks for help, which never needs the service.
pub fn wants_help(raw: &[String]) -> bool {
    help::requested(raw).is_some()
}

pub fn run(raw: &[String]) -> Result<(), String> {
    if let Some(text) = help::requested(raw) {
        print!("{}", text?);
        return Ok(());
    }
    let command = &raw[0];
    if allowed_flags(command).is_none() {
        return Err(format!("unknown command {command:?}; run `food --help` for the list"));
    }
    let args = Args::parse(command, &raw[1..])?;
    let json_out = args.has("json");
    match command.as_str() {
        "today" => {
            // Days are resolved by the service, in its time zone.
            let reply = call(json!({"cmd": "today", "date": args.get("date").unwrap_or("today")}))?;
            if json_out { print_json(&reply) } else { print!("{}", format_day(&reply)) }
        }
        "log" => log(&args)?,
        "entries" => {
            let (from, to) = match (args.get("from"), args.get("to"), args.get("date")) {
                (Some(f), t, _) => (f, t.unwrap_or("today")),
                (None, _, d) => (d.unwrap_or("today"), d.unwrap_or("today")),
            };
            let reply = call(json!({"cmd": "entries", "from": from, "to": to}))?;
            let (from, to) = (reply["from"].as_str().unwrap_or(from), reply["to"].as_str().unwrap_or(to));
            if json_out {
                print_json(&reply);
            } else {
                let list = reply["entries"].as_array().cloned().unwrap_or_default();
                if list.is_empty() {
                    println!("no entries from {from} to {to}");
                }
                for e in list {
                    println!("{} {:<9} {}", e["day"].as_str().unwrap_or(""), e["meal"].as_str().unwrap_or(""), entry_line(&e));
                }
            }
        }
        "edit" => {
            let id = args.pos(0).ok_or_else(|| args.usage("food edit needs an entry id"))?;
            let mut changes = json!({});
            for key in ["servings", "grams"] {
                if let Some(x) = args.number(key)? { changes[key] = json!(x); }
            }
            for key in ["meal", "date", "name", "note"] {
                if let Some(v) = args.get(key) { changes[key] = json!(v); }
            }
            let extra = nutrient_flags(&args)?;
            if !extra.is_empty() { changes["nutrients"] = Value::Object(extra); }
            let reply = call(json!({"cmd": "edit", "id": id, "changes": changes}))?;
            if json_out { print_json(&reply) } else { println!("edited: {}", entry_line(&reply["entry"])) }
        }
        "rm" => {
            if args.positional.is_empty() {
                return Err(args.usage("food rm needs one or more entry ids"));
            }
            let reply = call(json!({"cmd": "rm", "table": "entries", "ids": args.positional}))?;
            if json_out { print_json(&reply) } else {
                for r in reply["removed"].as_array().cloned().unwrap_or_default() {
                    println!("removed {} {}", short(&r["id"]), r["name"].as_str().unwrap_or(""));
                }
            }
        }
        "search" => {
            let q = args.positional.join(" ");
            if q.trim().is_empty() { return Err(args.usage("food search needs a query")); }
            let limit = args.number("limit")?.unwrap_or(15.0) as u64;
            let reply = call(json!({"cmd": "search", "q": q, "limit": limit, "off": !args.has("no-off")}))?;
            if json_out { print_json(&reply) } else {
                let results = reply["results"].as_array().cloned().unwrap_or_default();
                if results.is_empty() { println!("nothing found for {q:?}"); }
                for f in results { println!("{}", food_line(&f)); }
            }
        }
        "barcode" => {
            let code = args.pos(0).ok_or_else(|| args.usage("food barcode needs the barcode digits"))?;
            let reply = call(json!({"cmd": "barcode", "code": code}))?;
            if reply["food"].is_null() {
                if json_out { print_json(&json!({"food": null})) } else { println!("no product with barcode {code}") }
                std::process::exit(2);
            }
            if json_out { print_json(&reply) } else { println!("{}", food_detail(&reply["food"])) }
        }
        "suggest" => {
            let reply = call(json!({"cmd": "suggest", "meal": args.get("meal")}))?;
            if json_out { print_json(&reply) } else { print!("{}", format_suggest(&reply)) }
        }
        "food" => food_command(&args, json_out)?,
        "recipe" => {
            if args.pos(0) != Some("add") { return Err(args.usage("use food recipe add --json < recipe.json")); }
            let mut recipe = stdin_json()?;
            recipe["kind"] = json!("recipe");
            let reply = call(json!({"cmd": "food-add", "food": recipe}))?;
            if json_out { print_json(&reply) } else { println!("saved recipe: {}", food_detail(&reply["food"])) }
        }
        "goals" => goals_command(&args, json_out)?,
        "workout" => workout_command(&args, json_out)?,
        "routine" => routine_command(&args, json_out)?,
        "report" => {
            let days = args.number("days")?.unwrap_or(7.0) as i64;
            let reply = call(json!({"cmd": "report", "days": days}))?;
            if json_out { print_json(&reply) } else { print!("{}", format_report(&reply)) }
        }
        "health-refresh" => {
            let reply = healthpull::refresh()?;
            if json_out { print_json(&reply) } else { println!("{}", healthpull::summary(&reply)) }
        }
        "health" => health_command(&args, json_out)?,
        "query" => {
            let sql = args.positional.join(" ");
            if sql.trim().is_empty() { return Err(args.usage("food query needs a SELECT")); }
        let reply = call(json!({"cmd": "query", "sql": sql}))?;
            println!("{}", serde_json::to_string_pretty(&reply["rows"]).unwrap_or_default());
            if reply["truncated"] == true {
                eprintln!("truncated: only the first {} rows (or 16 MB) came back; add a LIMIT or aggregate", reply["rows"].as_array().map_or(0, Vec::len));
            }
        }
        "rotate-token" | "token" => {
            // `food token new [grace-hours]`, or the older `food rotate-token [grace-hours]`.
            let rest = if command == "token" {
                match args.pos(0) {
                    Some("new" | "rotate") => &args.positional[1..],
                    _ => return Err(args.usage("use food token new [grace-hours]")),
                }
            } else {
                &args.positional[..]
            };
            let grace = rest.first().map(|h| h.parse::<i64>().map_err(|_| args.usage("grace-hours must be a whole number"))).transpose()?.unwrap_or(48);
            let reply = call(json!({"cmd": "rotate-token", "grace_hours": grace}))?;
            eprintln!("old tokens stop working at {} UTC", reply["old_tokens_expire"].as_str().unwrap_or("?"));
            println!("{}", reply["token"].as_str().unwrap_or(""));
        }
        "seed-usda" => usda::seed()?,
        "init" => {
            let options = config::InitOptions {
                data_dir: args.get("data-dir").map(str::to_string),
                listen: args.get("listen").map(str::to_string),
                timezone: args.get("timezone").map(str::to_string),
                encryption: args.get("encryption").map(str::to_string),
                force: args.has("force"),
            };
            print!("{}", config::init(&options, &|name| std::env::var(name).ok())?);
        }
        "config" => config_command(json_out)?,
        "agent" => agent_command(&args, json_out)?,
        "export" => {
            let mut reply = call(json!({"cmd": "export"}))?;
            if let Some(o) = reply.as_object_mut() { o.remove("ok"); }
            let text = serde_json::to_string(&reply).map_err(|e| e.to_string())? + "\n";
            let counts: Vec<String> = crate::db::SYNCED.iter()
                .map(|t| format!("{} {t}", reply["tables"][*t].as_array().map_or(0, Vec::len))).collect();
            match args.pos(0).filter(|p| *p != "-") {
                Some(path) => {
                    // The export is the user's whole log, unencrypted: only they may read it.
                    config::write_private(std::path::Path::new(path), &text)?;
                    eprintln!("exported {} to {path}", counts.join(", "));
                }
                None => {
                    print!("{text}");
                    eprintln!("exported {}", counts.join(", "));
                }
            }
        }
        "import" => {
            let text = read_input(args.pos(0))?;
            let dump: Value = serde_json::from_str(&text).map_err(|e| format!("not a Plate export: {e}"))?;
            if dump["format"] != crate::backup::FORMAT {
                return Err("not a Plate export (made by `food export`)".to_string());
            }
            let mut restored: HashMap<String, u64> = HashMap::new();
            let mut skipped = 0;
            let mut first = true;
            for table in crate::db::SYNCED {
                for chunk in dump["tables"][*table].as_array().cloned().unwrap_or_default().chunks(2000) {
                    let mut request = json!({"cmd": "restore", "tables": {*table: chunk}});
                    if first {
                        request["profile"] = dump["profile"].clone();
                        request["aliases"] = dump["aliases"].clone();
                        first = false;
                    }
                    let reply = call(request)?;
                    *restored.entry(table.to_string()).or_default() += reply["restored"][*table].as_u64().unwrap_or(0);
                    skipped += reply["skipped_older"].as_u64().unwrap_or(0);
                }
            }
            let counts: Vec<String> = crate::db::SYNCED.iter().map(|t| format!("{} {t}", restored.get(*t).copied().unwrap_or(0))).collect();
            println!("restored {}; {skipped} rows skipped because this database has the same or newer copies", counts.join(", "));
        }
        other => return Err(format!("unknown command {other:?}; run `food --help` for the list")),
    }
    Ok(())
}

/// A file's text, or stdin for no path or "-".
fn read_input(path: Option<&str>) -> Result<String, String> {
    match path.filter(|p| *p != "-") {
        Some(path) => std::fs::read_to_string(path).map_err(|e| format!("can't read {path}: {e}")),
        None => {
            let mut text = String::new();
            std::io::stdin().read_to_string(&mut text).map_err(|e| e.to_string())?;
            Ok(text)
        }
    }
}

fn workout_command(args: &Args, json_out: bool) -> Result<(), String> {
    match args.pos(0) {
        None | Some("list") => {
            let (from, to) = match args.get("date") {
                Some(day) => (Some(day), Some(day)),
                None => (args.get("from"), args.get("to")),
            };
            let reply = call(json!({"cmd": "workouts", "from": from, "to": to}))?;
            if json_out {
                print_json(&reply);
                return Ok(());
            }
            let list = reply["workouts"].as_array().cloned().unwrap_or_default();
            if list.is_empty() {
                println!("no workouts from {} to {}", reply["from"].as_str().unwrap_or(""), reply["to"].as_str().unwrap_or(""));
            }
            for w in list { print!("{}", workout_text(&w)) }
        }
        Some("add") => {
            if !args.has("json") || args.positional.len() > 1 { return Err(args.usage("use food workout add --json < workout.json")) }
            let reply = call(json!({"cmd": "workout-add", "workout": stdin_json()?}))?;
            print!("saved {}", workout_text(&reply["workout"]));
        }
        Some("progress") => {
            let (from, to) = match args.get("date") {
                Some(day) => (Some(day), Some(day)),
                None => (Some(args.get("from").unwrap_or("2000-01-01")), args.get("to")),
            };
            let reply = call(json!({"cmd": "workouts", "from": from, "to": to}))?;
            let names: Vec<String> = args.positional[1..].iter().map(|n| n.trim().to_lowercase()).collect();
            let workouts = reply["workouts"].as_array().map(Vec::as_slice).unwrap_or_default();
            let mut progress = bodyweight_progress(workouts);
            let mut lifts = lift_progress(workouts);
            if !names.is_empty() {
                progress.retain(|p| names.contains(&p["name"].as_str().unwrap_or("").to_lowercase()));
                lifts.retain(|p| names.contains(&p["name"].as_str().unwrap_or("").to_lowercase()));
            }
            let last_test = last_test_day(workouts);
            if json_out {
                print_json(&json!({"exercises": progress, "lifts": lifts, "last_test": last_test,
                                   "next_test": last_test.as_deref().and_then(|d| time::add_days(d, TEST_EVERY_DAYS))}));
                return Ok(());
            }
            print!("{}", progress_text(&progress, last_test.as_deref()));
            print!("{}", lifts_text(&lifts));
        }
        Some("rm") => {
            if args.positional.len() < 2 { return Err(args.usage("food workout rm needs one or more workout ids")) }
            let reply = call(json!({"cmd": "rm", "table": "workouts", "ids": &args.positional[1..]}))?;
            if json_out { print_json(&reply) } else {
                for r in reply["removed"].as_array().cloned().unwrap_or_default() {
                    println!("removed {} {}", short(&r["id"]), r["name"].as_str().unwrap_or(""));
                }
            }
        }
        Some(other) => return Err(args.usage(format!("unknown workout command {other:?}; use list, add, progress or rm"))),
    }
    Ok(())
}

fn routines() -> Result<Vec<Value>, String> {
    Ok(call(json!({"cmd": "sync", "since": 0}))?["routines"].as_array().cloned().unwrap_or_default()
        .into_iter().filter(|r| r["deleted"] != true).collect())
}

fn routine_match<'a>(list: &'a mut [Value], id: &str) -> Result<&'a mut Value, String> {
    let matches: Vec<usize> = list.iter().enumerate().filter(|(_, r)| {
        r["id"].as_str().is_some_and(|v| v == id || v.starts_with(id))
            || r["name"].as_str().is_some_and(|v| v.eq_ignore_ascii_case(id))
    }).map(|(i, _)| i).collect();
    match matches.as_slice() {
        [i] => Ok(&mut list[*i]),
        [] => Err(format!("no routine matches {id:?}")),
        _ => Err(format!("more than one routine matches {id:?}; use its id")),
    }
}

fn routine_text(r: &Value) -> String {
    let mut out = format!("{}  {}\n", short(&r["id"]), r["name"].as_str().unwrap_or("Routine"));
    for (si, session) in r["sessions"].as_array().map(Vec::as_slice).unwrap_or_default().iter().enumerate() {
        out.push_str(&format!("  {}: {}\n", si + 1, session["name"].as_str().unwrap_or("Workout")));
        for e in session["exercises"].as_array().map(Vec::as_slice).unwrap_or_default() {
            out.push_str(&format!("    {}  {}x{}  rest {}s  +{:.2} kg\n", e["name"].as_str().unwrap_or("Exercise"),
                e["sets"].as_i64().unwrap_or(3), e["reps"].as_i64().unwrap_or(5), e["rest_s"].as_i64().unwrap_or(180),
                e["increment_kg"].as_f64().unwrap_or(0.0)));
        }
    }
    out
}

fn validate_routine_numbers(rest: Option<f64>, increment: Option<f64>) -> Result<(), &'static str> {
    if rest.is_some_and(|v| !v.is_finite()) || increment.is_some_and(|v| !v.is_finite()) {
        Err("rest and increment must be finite numbers")
    } else { Ok(()) }
}

fn supports_weight_increment(exercise: &Value) -> bool {
    !matches!(exercise["kind"].as_str(), Some("bodyweight" | "hold"))
}

fn routine_command(args: &Args, json_out: bool) -> Result<(), String> {
    let mut list = routines()?;
    match args.pos(0) {
        None | Some("list") => {
            if json_out { print_json(&json!({"routines": list})); }
            else if list.is_empty() { println!("no routines"); }
            else { for r in &list { println!("{}  {}", short(&r["id"]), r["name"].as_str().unwrap_or("Routine")); } }
        }
        Some("show") => {
            let key = args.pos(1).ok_or_else(|| args.usage("food routine show needs an id or exact name"))?;
            let r = routine_match(&mut list, key)?;
            if json_out { print_json(r); } else { print!("{}", routine_text(r)); }
        }
        Some("set") => {
            let key = args.pos(1).ok_or_else(|| args.usage("food routine set needs a routine id and exercise name"))?;
            let exercise = args.pos(2).ok_or_else(|| args.usage("food routine set needs an exercise name"))?;
            let rest_number = args.number("rest")?;
            let rest = rest_number.map(|v| v.round() as i64);
            let increment = match (args.number("increment-kg")?, args.number("increment-lb")?) {
                (Some(_), Some(_)) => return Err(args.usage("use only one of --increment-kg and --increment-lb")),
                (Some(v), None) => Some(v), (None, Some(v)) => Some(v * 0.453_592_37), (None, None) => None,
            };
            validate_routine_numbers(rest_number, increment).map_err(|message| args.usage(message))?;
            if rest.is_none() && increment.is_none() { return Err(args.usage("set --rest seconds and/or --increment-lb/--increment-kg")); }
            if rest.is_some_and(|v| v < 0) || increment.is_some_and(|v| v < 0.0) { return Err(args.usage("rest and increment cannot be negative")); }
            let session_filter = args.get("session").map(str::to_lowercase);
            let r = routine_match(&mut list, key)?;
            let matched: Vec<&Value> = r["sessions"].as_array().into_iter().flatten()
                .filter(|s| session_filter.as_ref().is_none_or(|wanted| s["name"].as_str().unwrap_or("").to_lowercase().contains(wanted)))
                .flat_map(|s| s["exercises"].as_array().into_iter().flatten())
                .filter(|e| e["name"].as_str().unwrap_or("").eq_ignore_ascii_case(exercise)).collect();
            if matched.is_empty() { return Err(format!("no {exercise:?} exercise matched in that routine")); }
            if increment.is_some() && matched.iter().any(|e| !supports_weight_increment(e)) {
                return Err(args.usage("weight increments cannot be set for bodyweight or hold exercises"));
            }
            let mut changed = 0;
            for session in r["sessions"].as_array_mut().into_iter().flatten() {
                if session_filter.as_ref().is_some_and(|wanted| !session["name"].as_str().unwrap_or("").to_lowercase().contains(wanted)) { continue; }
                for e in session["exercises"].as_array_mut().into_iter().flatten() {
                    if !e["name"].as_str().unwrap_or("").eq_ignore_ascii_case(exercise) { continue; }
                    if let Some(v) = rest { e["rest_s"] = json!(v); }
                    if let Some(v) = increment { e["increment_kg"] = json!(v); }
                    changed += 1;
                }
            }
            if changed == 0 { return Err(format!("no {exercise:?} exercise matched in that routine")); }
            r["updated_at"] = json!(time::now_ms());
            r.as_object_mut().map(|o| o.remove("version"));
            let reply = call(json!({"cmd": "mutations", "mutations": [{"table": "routines", "op": "upsert", "row": r}]}))?;
            if reply["applied"].as_i64().unwrap_or(0) != 1 { return Err("the routine was not updated".into()); }
            if json_out { print_json(r); } else { println!("updated {changed} exercise entr{}\n{}", if changed == 1 { "y" } else { "ies" }, routine_text(r)); }
        }
        Some(other) => return Err(args.usage(format!("unknown routine command {other:?}; use list, show or set"))),
    }
    Ok(())
}

/// A workout as the app's history card shows it: each exercise's done sets, grouped by weight.
fn workout_text(w: &Value) -> String {
    let day = w["day"].as_str().unwrap_or("");
    let minutes = match (w["started_at"].as_i64(), w["ended_at"].as_i64()) {
        (Some(a), Some(b)) if b > a => format!(" · {} min", (b - a + 30_000) / 60_000),
        (_, None) => " · in progress".to_string(),
        _ => String::new(),
    };
    let mut out = format!("{day} {} {} {}{minutes}", weekday(day), short(&w["id"]), w["name"].as_str().unwrap_or("Workout"));
    if w["source"] == "health" {
        let mut parts = vec!["Apple Health".to_string()];
        if let Some(k) = w["active_kcal"].as_f64() { parts.push(format!("{} kcal (already in active energy)", k.round())); }
        if let Some(hr) = w["avg_hr"].as_f64() { parts.push(format!("avg {} bpm", hr.round())); }
        if let Some(m) = w["distance_m"].as_f64() { parts.push(format!("{:.2} km", m / 1000.0)); }
        if let Some(same) = w["same_as"].as_str() { parts.push(format!("the Watch's recording of {}", short(&json!(same)))); }
        return format!("{out}\n  {}\n", parts.join(" · "));
    }
    out.push('\n');
    for exercise in w["exercises"].as_array().cloned().unwrap_or_default() {
        let kind = exercise["kind"].as_str().unwrap_or("weight");
        let mut groups: Vec<(f64, bool, Vec<String>)> = Vec::new();
        for set in exercise["sets"].as_array().cloned().unwrap_or_default() {
            let Some(reps) = set["reps"].as_f64() else { continue };
            let kg = set["weight_kg"].as_f64().unwrap_or(0.0);
            let max = set["max"] == true;
            let mut shown = amount_text(reps, kind);
            if max {
                if let Some(cap) = set["cap_s"].as_f64().filter(|c| *c > 0.0) { shown.push_str(&format!(" in {}", clock(cap))); }
                match set["target"].as_f64().filter(|t| *t > 0.0) {
                    Some(best) if reps > best => shown.push_str(&format!(" (new best; was {})", amount_text(best, kind))),
                    Some(best) => shown.push_str(&format!(" (best {})", amount_text(best, kind))),
                    None => shown.push_str(" (baseline)"),
                }
            }
            match groups.last_mut() {
                Some((last, was_max, list)) if (*last - kg).abs() < 0.01 && *was_max == max => list.push(shown),
                _ => groups.push((kg, max, vec![shown])),
            }
        }
        let sets: Vec<String> = groups.iter()
            .map(|(kg, max, reps)| {
                let load = format!("{} kg ({} lb)", crate::store::trim_number((kg * 10.0).round() / 10.0),
                                   crate::store::trim_number((kg / 0.45359237).round()));
                let label = match kind {
                    _ if *max => "max".to_string(),
                    "hold" => "hold".to_string(),
                    "bodyweight" if *kg > 0.01 => format!("bodyweight +{load}"),
                    "bodyweight" => "bodyweight".to_string(),
                    _ => load,
                };
                format!("{label} x {}", reps.join(", "))
            })
            .collect();
        let name = exercise["name"].as_str().unwrap_or("?");
        out.push_str(&format!("  {name:<18} {}\n", if sets.is_empty() { "not started".to_string() } else { sets.join(" · ") }));
    }
    out
}

/// Reps as a number; a hold's seconds as "1:05".
fn amount_text(n: f64, kind: &str) -> String {
    if kind == "hold" { clock(n) } else { crate::store::trim_number(n) }
}

fn clock(seconds: f64) -> String {
    let s = seconds.max(0.0).round() as i64;
    format!("{}:{:02}", s / 60, s % 60)
}

/// How long until the bodyweight test is worth taking again (the app's Training.testEveryDays).
const TEST_EVERY_DAYS: i64 = 28;
/// The bodyweight test's exercises, in the app's order (Training.baseline).
const TEST_ORDER: &[&str] = &["push-up", "sit-up", "air squat", "plank"];

fn live_lifts(workouts: &[Value]) -> Vec<&Value> {
    let mut list: Vec<&Value> = workouts.iter().filter(|w| w["deleted"] != true && w["source"] != "health").collect();
    list.sort_by_key(|w| w["started_at"].as_i64().unwrap_or(0));
    list
}

fn work_sets(exercise: &Value) -> Vec<Value> {
    exercise["sets"].as_array().cloned().unwrap_or_default().into_iter().filter(|s| s["warmup"] != true).collect()
}

/// The day of the newest workout with a max effort done.
fn last_test_day(workouts: &[Value]) -> Option<String> {
    live_lifts(workouts).into_iter().rev()
        .find(|w| w["name"].as_str().is_some_and(|name| name.eq_ignore_ascii_case("Bodyweight test"))
            && w["exercises"].as_array().is_some_and(|list| list.iter().any(|e| {
            work_sets(e).iter().any(|s| s["max"] == true && s["reps"].is_number())
        })))
        .and_then(|w| w["day"].as_str().map(str::to_string))
}

/// Bodyweight exercises and holds over time, as the app's Trends card shows them (Training.progress): each
/// session's best set, oldest first, and once an exercise has max efforts (the bodyweight test), only those.
fn bodyweight_progress(workouts: &[Value]) -> Vec<Value> {
    type Point = (String, f64, bool); // day, value, a max effort
    let mut by_name: Vec<(String, String, String, Vec<Point>)> = Vec::new(); // key, name, kind, points
    for w in live_lifts(workouts) {
        let day = w["day"].as_str().unwrap_or("").to_string();
        let mut seen: Vec<(String, Point)> = Vec::new();
        for e in w["exercises"].as_array().cloned().unwrap_or_default() {
            let kind = e["kind"].as_str().unwrap_or("weight");
            if kind != "bodyweight" && kind != "hold" { continue }
            let done: Vec<Value> = work_sets(&e).into_iter().filter(|s| s["reps"].is_number()).collect();
            let test = done.iter().any(|s| s["max"] == true);
            // A test's point is its max efforts, not a regular set alongside them.
            let Some(top) = done.iter().filter(|s| s["max"] == true || !test).filter_map(|s| s["reps"].as_f64()).reduce(f64::max)
            else { continue };
            let name = e["name"].as_str().unwrap_or("?").trim().to_string();
            let key = format!("{kind}:{}", name.to_lowercase());
            let point = (day.clone(), top, test);
            match seen.iter_mut().find(|(k, _)| *k == key) {
                Some((_, old)) => {
                    if (old.2 && !point.2) || (old.2 == point.2 && old.1 >= point.1) { continue }
                    *old = point;
                }
                None => seen.push((key.clone(), point)),
            }
            if !by_name.iter().any(|(k, ..)| *k == key) { by_name.push((key, name, kind.to_string(), Vec::new())); }
        }
        for (key, point) in seen {
            if let Some(entry) = by_name.iter_mut().find(|(k, ..)| *k == key) { entry.3.push(point) }
        }
    }
    by_name.sort_by(|a, b| {
        let rank = |name: &str| TEST_ORDER.iter().position(|t| *t == name.to_lowercase()).unwrap_or(usize::MAX);
        rank(&a.1).cmp(&rank(&b.1)).then_with(|| a.0.cmp(&b.0))
    });
    by_name.into_iter().filter_map(|(_, name, kind, points)| {
        let tested = points.iter().any(|p| p.2);
        let points: Vec<_> = points.into_iter().filter(|p| p.2 || !tested).collect();
        let (first, last) = (points.first()?, points.last()?);
        let best = points.iter().map(|p| p.1).fold(f64::MIN, f64::max);
        Some(json!({
            "name": name, "kind": kind, "tested": tested, "best": best, "change": last.1 - first.1,
            "baseline": {"day": first.0, "value": first.1}, "latest": {"day": last.0, "value": last.1},
            "points": points.iter().map(|p| json!({"day": p.0, "value": p.1, "test": p.2})).collect::<Vec<_>>(),
        }))
    }).collect()
}

fn progress_text(progress: &[Value], last_test: Option<&str>) -> String {
    let mut out = match last_test {
        Some(day) => format!("bodyweight progress: max efforts, baseline to latest; last test {day}, next due {}\n",
                             time::add_days(day, TEST_EVERY_DAYS).unwrap_or_default()),
        None => "bodyweight progress: no test yet (each session's best set); the app's Bodyweight test sets a baseline\n".to_string(),
    };
    if progress.is_empty() {
        out.push_str("  no bodyweight exercises or holds done yet\n");
    }
    for p in progress {
        let kind = p["kind"].as_str().unwrap_or("bodyweight");
        let unit = if kind == "hold" { "" } else { " reps" };
        let value = |v: &Value| amount_text(v.as_f64().unwrap_or(0.0), kind);
        let change = p["change"].as_f64().unwrap_or(0.0);
        let sign = if change > 0.0 { "+" } else if change < 0.0 { "-" } else { "±" };
        let points = p["points"].as_array().cloned().unwrap_or_default();
        let history: Vec<String> = points.iter().map(|x| format!("{} {}", x["day"].as_str().unwrap_or(""), value(&x["value"]))).collect();
        out.push_str(&format!("  {:<14} {} -> {}{unit}  {sign}{}  best {}  ({} {}: {})\n",
            p["name"].as_str().unwrap_or("?"), value(&p["baseline"]["value"]), value(&p["latest"]["value"]),
            amount_text(change.abs(), kind), value(&p["best"]), points.len(),
            if p["tested"] == true { if points.len() == 1 { "test" } else { "tests" } } else { "sessions" }, history.join(", ")));
    }
    out
}

/// Epley's estimated one-rep max (the app's Training.e1RM): the weight itself for a single, and nothing past
/// 12 reps, where the guess is too rough.
fn e1rm(kg: f64, reps: f64) -> Option<f64> {
    if kg <= 0.01 || !(1.0..=12.0).contains(&reps) { return None }
    Some(if reps == 1.0 { kg } else { kg * (1.0 + reps / 30.0) })
}

/// Sessions in a row that missed a work set at the newest weight before the app takes 10% off
/// (Training.stallsBeforeDeload).
const STALLS_BEFORE_DELOAD: usize = 3;

/// Lifts over time, as the app's Strength card shows them (Training.liftProgress): each session's best
/// estimated max, oldest first, the most-trained lift first; the heaviest set; and the stall the app's
/// deload counts (Training.stalls): sessions in a row, newest first, that missed a work set at one weight.
fn lift_progress(workouts: &[Value]) -> Vec<Value> {
    struct Lift { key: String, name: String, points: Vec<(String, f64, f64, f64)>, heaviest: f64, last_at: i64,
                  point_at: i64, sessions: Vec<(f64, bool)> }
    let mut lifts: Vec<Lift> = Vec::new();
    for w in live_lifts(workouts) {
        let day = w["day"].as_str().unwrap_or("").to_string();
        let at = w["started_at"].as_i64().unwrap_or(0);
        let mut touched: Vec<String> = Vec::new();
        for e in w["exercises"].as_array().cloned().unwrap_or_default() {
            if e["kind"].as_str().unwrap_or("weight") != "weight" { continue }
            let name = e["name"].as_str().unwrap_or("?").trim().to_string();
            let key = name.to_lowercase();
            let work = work_sets(&e);
            let done: Vec<(f64, f64)> = work.iter()
                .filter_map(|s| Some((s["weight_kg"].as_f64().unwrap_or(0.0), s["reps"].as_f64()?))).collect();
            if done.is_empty() { continue }
            let i = match lifts.iter().position(|l| l.key == key) {
                Some(i) => i,
                None => {
                    lifts.push(Lift { key: key.clone(), name, points: Vec::new(), heaviest: 0.0, last_at: 0, point_at: 0, sessions: Vec::new() });
                    lifts.len() - 1
                }
            };
            let lift = &mut lifts[i];
            for &(kg, reps) in &done {
                if reps > 0.0 { lift.heaviest = lift.heaviest.max(kg) }
                let Some(max) = e1rm(kg, reps) else { continue };
                match lift.points.last_mut() {
                    Some(p) if touched.contains(&key) => if max > p.1 { *p = (day.clone(), max, kg, reps) },
                    _ => {
                        lift.points.push((day.clone(), max, kg, reps));
                        lift.point_at = at;
                        touched.push(key.clone());
                    }
                }
            }
            // The app's stall counts the first of a lift's exercises in a workout.
            if lift.last_at != at || lift.sessions.is_empty() {
                let top = done.iter().map(|d| d.0).fold(0.0, f64::max);
                let missed = work.iter().any(|s| s["max"] != true && match s["reps"].as_f64() {
                    Some(reps) => reps < s["target"].as_f64().unwrap_or(5.0),
                    None => true,
                });
                lift.sessions.push((top, missed));
            }
            lift.last_at = at;
        }
    }
    lifts.retain(|l| !l.points.is_empty());
    lifts.sort_by(|a, b| b.points.len().cmp(&a.points.len()).then(b.point_at.cmp(&a.point_at)));
    lifts.into_iter().map(|l| {
        let (first, last) = (&l.points[0], &l.points[l.points.len() - 1]);
        let best = l.points.iter().map(|p| p.1).fold(f64::MIN, f64::max);
        let (newest_kg, _) = *l.sessions.last().unwrap_or(&(0.0, false));
        let stalls = l.sessions.iter().rev().take_while(|(kg, missed)| *missed && (kg - newest_kg).abs() < 0.01).count();
        let round = |x: f64| (x * 10.0).round() / 10.0;
        json!({
            "name": l.name, "kind": "weight", "sessions": l.points.len(), "heaviest_kg": l.heaviest,
            "e1rm_kg": {"first": round(first.1), "latest": round(last.1), "best": round(best)},
            "change_kg": round(last.1 - first.1),
            "stalls": stalls, "stalled_kg": if stalls > 0 { json!(newest_kg) } else { Value::Null },
            "points": l.points.iter().map(|p| json!({"day": p.0, "e1rm_kg": round(p.1), "weight_kg": p.2, "reps": p.3})).collect::<Vec<_>>(),
        })
    }).collect()
}

fn lifts_text(lifts: &[Value]) -> String {
    if lifts.is_empty() { return String::new() }
    let kg = |v: &Value| crate::store::trim_number(v.as_f64().unwrap_or(0.0));
    let lb = |v: &Value| crate::store::trim_number((v.as_f64().unwrap_or(0.0) / 0.45359237).round());
    let mut out = "lifts: estimated one-rep max (Epley, the best set of 12 reps or fewer each session), first to latest\n".to_string();
    for l in lifts {
        let e = &l["e1rm_kg"];
        let change = l["change_kg"].as_f64().unwrap_or(0.0);
        let sign = if change > 0.0 { "+" } else if change < 0.0 { "-" } else { "±" };
        let stalls = l["stalls"].as_u64().unwrap_or(0) as usize;
        let stall = match stalls {
            0 => String::new(),
            n if n >= STALLS_BEFORE_DELOAD => format!("  stalled {n}x at {} kg: the app's next session takes 10% off", kg(&l["stalled_kg"])),
            n => format!("  missed {n}x at {} kg", kg(&l["stalled_kg"])),
        };
        out.push_str(&format!("  {:<14} {} -> {} kg ({} -> {} lb)  {sign}{} kg  best {}  heaviest {} kg  {} {}{stall}\n",
            l["name"].as_str().unwrap_or("?"), kg(&e["first"]), kg(&e["latest"]), lb(&e["first"]), lb(&e["latest"]),
            crate::store::trim_number(change.abs()), kg(&e["best"]), kg(&l["heaviest_kg"]), l["sessions"],
            if l["sessions"] == 1 { "session" } else { "sessions" }));
    }
    out
}

fn health_command(args: &Args, json_out: bool) -> Result<(), String> {
    match args.pos(0) {
        Some("refresh") => {
            let reply = healthpull::refresh()?;
            if json_out { print_json(&reply) } else { println!("{}", healthpull::summary(&reply)) }
        }
        Some("import") => {
            let text = read_input(args.pos(1))?;
            let format = args.get("format").or_else(|| {
                args.pos(1).and_then(|p| p.rsplit('.').next()).filter(|ext| matches!(*ext, "json" | "csv"))
            });
            let parsed = healthimport::parse(&text, format)?;
            let mut profile = parsed["profile"].as_object().cloned().unwrap_or_default();
            if let Some(dob) = args.get("birth-date") { profile.insert("dob".into(), json!(dob)); }
            if let Some(sex) = args.get("sex") { profile.insert("sex".into(), json!(sex)); }
            if let Some(h) = args.number("height-cm")? { profile.insert("height_cm".into(), json!(h)); }
            let days = parsed["days"].as_array().cloned().unwrap_or_default();
            let (mut written, mut skipped, mut goals, mut ignored) = (0, 0, Value::Null, Vec::new());
            let batches: Vec<&[Value]> = if days.is_empty() { vec![&[]] } else { days.chunks(500).collect() };
            for (i, batch) in batches.into_iter().enumerate() {
                let mut request = json!({"cmd": "health", "days": batch});
                if i == 0 { request["profile"] = Value::Object(profile.clone()); }
                let reply = call(request)?;
                written += reply["days_written"].as_u64().unwrap_or(0);
                skipped += reply["days_skipped"].as_u64().unwrap_or(0);
                ignored.extend(reply["profile_ignored"].as_array().cloned().unwrap_or_default());
                goals = reply["goals"].clone();
            }
            let reply = json!({"days_read": days.len(), "days_written": written, "days_skipped": skipped,
                               "ignored_columns": parsed["ignored_columns"], "profile_ignored": ignored, "goals": goals});
            if json_out { print_json(&reply); return Ok(()); }
            println!("read {} days: {written} new or changed, {skipped} skipped (no valid day, or over 400 days old)", days.len());
            let unused: Vec<&str> = parsed["ignored_columns"].as_array().map(|l| l.iter().filter_map(Value::as_str).collect()).unwrap_or_default();
            if !unused.is_empty() { println!("ignored columns: {}", unused.join(", ")); }
            if !ignored.is_empty() {
                let names: Vec<&str> = ignored.iter().filter_map(Value::as_str).collect();
                println!("ignored profile values (out of range or malformed): {}", names.join(", "));
            }
            print!("{}", format_goals(&goals));
        }
        _ => return Err(args.usage("use food health import [FILE] or food health refresh")),
    }
    Ok(())
}

/// `food goals profile key=value ...`: weight, height, age or birth date, sex, activity.
fn profile_changes(args: &Args) -> Result<Value, String> {
    let mut set = json!({});
    for pair in &args.positional[1..] {
        let (key, value) = pair.split_once('=').ok_or_else(|| args.usage(format!("goals profile wants key=value, not {pair:?}")))?;
        let value = value.trim();
        if matches!(value, "" | "none") {
            let key = match key { "weight" => "weight_kg", "height" => "height_cm", "birth_date" | "birthday" => "dob", "activity" => "activity_factor", k => k };
            set[key] = Value::Null;
            if key == "age" { set["age_on"] = Value::Null; }
            continue;
        }
        let number = |text: &str| text.parse::<f64>().map_err(|_| args.usage(format!("{key} needs a number, not {value:?}")));
        let with_unit = |units: &[(&str, f64)]| -> Result<f64, String> {
            for (suffix, factor) in units {
                if let Some(n) = value.strip_suffix(suffix) {
                    return Ok(number(n.trim())? * factor);
                }
            }
            number(value)
        };
        match key {
            "weight" | "weight_kg" => {
                set["weight_kg"] = json!(with_unit(&[("kg", 1.0), ("lbs", 0.453_592_37), ("lb", 0.453_592_37)])?);
            }
            "height" | "height_cm" => set["height_cm"] = json!(with_unit(&[("cm", 1.0), ("in", 2.54), ("m", 100.0)])?),
            "age" => set["age"] = json!(number(value)?),
            "birth_date" | "birthday" | "dob" => set["dob"] = json!(value),
            "sex" => set["sex"] = json!(value),
            "activity" | "activity_factor" => {
                set["activity_factor"] = json!(match value {
                    "sedentary" => 1.2,
                    "light" => 1.375,
                    "moderate" => 1.55,
                    "active" => 1.725,
                    "very_active" | "very-active" => 1.9,
                    v => number(v)?,
                });
            }
            other => return Err(args.usage(format!("unknown profile key {other:?}; use weight, height, age, birth_date, sex or activity"))),
        }
    }
    Ok(set)
}

fn format_profile(p: &Value) -> String {
    let field = |key: &str, label: &str, unit: &str| p[key].as_f64().map(|x| format!("{label} {}{unit}", amount(x)))
        .or_else(|| p[key].as_str().map(|s| format!("{label} {s}")));
    let parts: Vec<String> = [field("weight_kg", "weight", " kg"), field("height_cm", "height", " cm"), field("dob", "born", ""),
                              field("age", "age", ""), field("sex", "sex", ""),
                              p["activity_factor"].as_f64().map(|f| format!("activity x{}", crate::store::trim_number(f)))]
        .into_iter().flatten().collect();
    format!("profile: {}\n", if parts.is_empty() { "empty".to_string() } else { parts.join(" · ") })
}

fn config_command(json_out: bool) -> Result<(), String> {
    let c = config::get();
    let zone = crate::tz::load(c.timezone.as_deref());
    let key = match crate::db::source() {
        Ok(source) => source.describe(),
        // Only the service has its credential; from the CLI's side that's expected.
        Err(_) if c.encryption == config::Encryption::Credential => {
            format!("SQLCipher, key from the service's systemd credential {:?}", c.credential)
        }
        Err(error) => format!("not ready: {error}"),
    };
    let service = call(json!({"cmd": "config"}));
    let me = unsafe { libc::getuid() };
    let mut uids = vec![format!("{me} (you)"), "0 (root)".to_string()];
    for uid in c.socket_uids.iter().filter(|u| **u != me && **u != 0).map(u32::to_string) {
        if !uids.contains(&uid) {
            uids.push(uid);
        }
    }
    let value = json!({
        "config_file": c.file, "data_dir": c.data_dir, "database": c.database, "listen": c.listen, "socket": c.socket,
        "socket_uids": c.socket_uids, "timezone": c.timezone, "timezone_resolved": zone.as_ref().map(|z| z.name.clone()).ok(),
        "encryption": c.encryption.name(), "key": key, "key_file": c.key_file, "credential": c.credential, "cache_dir": c.cache_dir,
        "user_agent": c.user_agent(), "health_command": c.health_command, "health_owner": c.health_owner,
        "service": service.as_ref().ok().map(|s| json!({"timezone": s["timezone"], "database": s["database"], "version": s["version"]})),
    });
    if json_out {
        print_json(&value);
        return Ok(());
    }
    let show = |p: &std::path::Path| p.display().to_string();
    let lines = [
        ("config file", c.file.as_deref().map(show).unwrap_or_else(|| format!("none (defaults and FOOD_* variables); `food init` writes {}",
            config::user_config_path(&|n| std::env::var(n).ok()).display()))),
        ("data_dir", show(&c.data_dir)),
        ("database", show(&c.database)),
        ("encryption", format!("{} → {key}", c.encryption.name())),
        ("listen", c.listen.clone()),
        ("socket", show(&c.socket)),
        ("socket_uids", uids.join(", ")),
        ("timezone", match (&c.timezone, &zone) {
            (Some(name), Ok(_)) => name.clone(),
            (None, Ok(z)) => format!("{} (the system zone)", z.name),
            (_, Err(e)) => format!("error: {e}"),
        }),
        ("cache_dir", show(&c.cache_dir)),
        ("user agent", c.user_agent()),
        ("health_command", c.health_command.clone().unwrap_or_else(|| "health (for `food health refresh` only)".into())),
        ("health_owner", c.health_owner.clone().unwrap_or_else(|| "inferred from device names".into())),
        ("service", match &service {
            Ok(s) => format!("running: version {}, time zone {}, database {}", s["version"], s["timezone"].as_str().unwrap_or("?"), s["database"].as_str().unwrap_or("?")),
            Err(e) => format!("not reachable: {}", e.lines().next().unwrap_or("")),
        }),
    ];
    for (label, value) in lines {
        println!("{label:<15} {value}");
    }
    Ok(())
}

/// `--kcal 200 --protein 10` and `--n vit_c=30` as a nutrient map.
fn nutrient_flags(args: &Args) -> Result<Map<String, Value>, String> {
    let mut out = Map::new();
    for n in nutrients::ALL {
        if let Some(x) = args.number(n.key)? {
            out.insert(n.key.into(), json!(x));
        }
    }
    for pair in args.flags.get("n").cloned().unwrap_or_default() {
        let (key, value) = pair.split_once('=').ok_or_else(|| args.usage(format!("--n wants key=value, not {pair:?}")))?;
        nutrients::find(key).ok_or_else(|| args.usage(format!("unknown nutrient {key:?} (see `food help nutrients`)")))?;
        out.insert(key.into(), json!(value.parse::<f64>().map_err(|_| args.usage(format!("{key} needs a number")))?));
    }
    Ok(out)
}

fn log(args: &Args) -> Result<(), String> {
    // `--json` with no name, --food or --catalog means the items come as JSON on stdin; then the
    // reply is still the short summary unless --json-out asks for every entry and the whole day.
    let batch = args.has("json") && args.positional.is_empty() && !args.has("food") && !args.has("catalog");
    let items = if batch {
        match stdin_json()? {
            Value::Array(list) => list,
            single @ Value::Object(_) => vec![single],
            _ => return Err("send a JSON array of items".to_string()),
        }
    } else {
        let mut item = json!({});
        if let Some(c) = args.get("catalog") {
            item["catalog"] = json!(c);
        } else if let Some(f) = args.get("food") {
            item["food"] = json!(f);
        } else {
            let name = args.positional.join(" ");
            if name.trim().is_empty() {
                return Err(args.usage("give a name, --catalog, --food, or --json with items on stdin"));
            }
            item["name"] = json!(name);
            item["nutrients"] = Value::Object(nutrient_flags(args)?);
        }
        for key in ["servings", "grams"] {
            if let Some(x) = args.number(key)? { item[key] = json!(x); }
        }
        for key in ["meal", "date", "note", "brand"] {
            if let Some(v) = args.get(key) { item[key] = json!(v); }
        }
        vec![item]
    };
    let reply = call(json!({"cmd": "log", "items": items}))?;
    if args.has("json-out") || (args.has("json") && !batch) {
        print_json(&reply);
        return Ok(());
    }
    print!("{}", format_logged(&reply, &items));
    Ok(())
}

/// One line per logged entry, with the catalog query beside the name it matched so a wrong match
/// stands out, then the day's totals and what's left.
fn format_logged(reply: &Value, items: &[Value]) -> String {
    let mut out = String::new();
    for (i, logged) in reply["logged"].as_array().cloned().unwrap_or_default().iter().enumerate() {
        let e = &logged["entry"];
        let mut source = logged["matched"]["source_ref"].as_str().map(str::to_string).unwrap_or_default();
        if let Some(query) = items.get(i).and_then(|item| item["catalog"].as_str()).filter(|q| q.trim().trim_start_matches("fdc:").parse::<i64>().is_err()) {
            source.push_str(&format!(", for {query:?}"));
        }
        let source = if source.is_empty() { String::new() } else { format!(" ({source})") };
        out.push_str(&format!("logged {}{source} to {}\n", entry_line(e), e["meal"].as_str().unwrap_or("")));
    }
    out.push_str(&remaining_line(&reply["today"]));
    out.push('\n');
    out
}

fn food_command(args: &Args, json_out: bool) -> Result<(), String> {
    match args.pos(0) {
        Some("add") => {
            let reply = call(json!({"cmd": "food-add", "food": stdin_json()?}))?;
            if json_out { print_json(&reply) } else { println!("saved: {}", food_detail(&reply["food"])) }
        }
        Some("list") => {
            let reply = call(json!({"cmd": "foods", "favorites": args.has("favorites")}))?;
            if json_out { print_json(&reply) } else {
                for f in reply["foods"].as_array().cloned().unwrap_or_default() {
                    println!("{}  (logged {}x)", food_line(&f), f["times_logged"]);
                }
            }
        }
        Some("fav") => {
            let id = args.pos(1).ok_or_else(|| args.usage("food food fav needs a food id"))?;
            let reply = call(json!({"cmd": "fav", "id": id, "on": !args.has("off")}))?;
            if json_out { print_json(&reply) } else {
                println!("{} {}", if args.has("off") { "unfavorited" } else { "favorited" }, reply["food"]["name"].as_str().unwrap_or(""));
            }
        }
        Some("rm") => {
            let ids: Vec<String> = args.positional[1..].to_vec();
            if ids.is_empty() { return Err(args.usage("food food rm needs one or more food ids")); }
            let reply = call(json!({"cmd": "rm", "table": "foods", "ids": ids}))?;
            if json_out { print_json(&reply) } else {
                for r in reply["removed"].as_array().cloned().unwrap_or_default() {
                    println!("removed food {} {}", short(&r["id"]), r["name"].as_str().unwrap_or(""));
                }
            }
        }
        Some(other) => return Err(args.usage(format!("unknown food subcommand {other:?}; use add, list, fav or rm"))),
        None => return Err(args.usage("use food food add, list, fav or rm")),
    }
    Ok(())
}

fn goals_command(args: &Args, json_out: bool) -> Result<(), String> {
    let changes = match args.pos(0) {
        None => {
            let reply = call(json!({"cmd": "goals"}))?;
            if json_out { print_json(&reply) } else { print!("{}", format_goals(&reply["goals"])) }
            return Ok(());
        }
        Some("profile") => {
            // With no pairs, this just shows the profile.
            let reply = call(json!({"cmd": "profile", "set": profile_changes(args)?}))?;
            if json_out { print_json(&reply) } else { print!("{}{}", format_profile(&reply["profile"]), format_goals(&reply["goals"])) }
            return Ok(());
        }
        Some("auto") => json!({"mode": "auto"}),
        Some("manual") => json!({"mode": "manual"}),
        Some("plan") => match args.pos(1) {
            Some(p @ ("cut" | "maintain" | "bulk")) => json!({"plan": p}),
            _ => return Err(args.usage("use food goals plan cut|maintain|bulk")),
        },
        Some("set") => {
            let mut changes = json!({"overrides": {}});
            if args.positional.len() < 2 {
                return Err(args.usage("food goals set needs key=value pairs"));
            }
            for pair in &args.positional[1..] {
                let (key, value) = pair.split_once('=').ok_or_else(|| args.usage(format!("goals set wants key=value, not {pair:?}")))?;
                match key {
                    "plan" | "mode" => { changes[key] = json!(value); }
                    "water_ml" | "water" => {
                        changes["water_ml"] = json!(value.parse::<f64>().map_err(|_| "water_ml needs a number")?);
                    }
                    _ => {
                        nutrients::find(key).ok_or_else(|| args.usage(format!("unknown nutrient {key:?} (see `food help nutrients`)")))?;
                        changes["overrides"][key] = if matches!(value, "" | "auto" | "none") {
                            Value::Null
                        } else {
                            json!(value.parse::<f64>().map_err(|_| format!("{key} needs a number or auto"))?)
                        };
                    }
                }
            }
            changes
        }
        Some(other) => return Err(args.usage(format!("unknown goals command {other:?}"))),
    };
    let reply = call(json!({"cmd": "goals-update", "changes": changes}))?;
    if json_out { print_json(&reply) } else { print!("{}", format_goals(&reply["goals"])) }
    Ok(())
}

// MARK: AI logging

fn agent_command(args: &Args, json_out: bool) -> Result<(), String> {
    match args.pos(0) {
        None | Some("config") => {
            let mut set = json!({});
            if let Some(url) = args.get("base-url") { set["base_url"] = json!(url); }
            if let Some(model) = args.get("model") { set["model"] = json!(model); }
            if args.has("key-stdin") {
                let mut line = String::new();
                std::io::stdin().read_line(&mut line).map_err(|e| e.to_string())?;
                set["api_key"] = json!(line.trim());
            }
            for (flag, key) in [("auto-log", "auto_log"), ("verify-matches", "verify_matches")] {
                if let Some(on) = args.get(flag) {
                    set[key] = json!(match on {
                        "on" | "true" | "yes" => true,
                        "off" | "false" | "no" => false,
                        other => return Err(args.usage(format!("--{flag} takes on or off, not {other:?}"))),
                    });
                }
            }
            if let Some(effort) = args.get("effort") { set["reasoning_effort"] = json!(effort); }
            if let Some(n) = args.get("max-jobs") {
                set["max_jobs_per_day"] = json!(n.parse::<i64>().map_err(|_| args.usage("--max-jobs needs a whole number"))?);
            }
            let request = if set.as_object().is_some_and(|o| o.is_empty()) { json!({"cmd": "agent-config"}) } else { json!({"cmd": "agent-config", "set": set}) };
            let mut reply = call(request)?;
            if json_out {
                print_json(&reply);
            } else {
                if let Some(o) = reply.as_object_mut() { o.remove("default_system_prompt"); }
                print!("{}", format_agent_config(&reply));
            }
        }
        Some("models") => {
            let q = args.positional[1..].join(" ");
            let reply = call(json!({"cmd": "agent-models", "q": q}))?;
            if json_out { print_json(&reply); return Ok(()); }
            let list = reply["models"].as_array().cloned().unwrap_or_default();
            if list.is_empty() { println!("no models{}", if q.is_empty() { String::new() } else { format!(" match {q:?}") }); }
            let price = |v: &Value| v.as_f64().map(|p| format!("${}", crate::store::trim_number(p))).unwrap_or_else(|| "?".into());
            for m in &list {
                let context = m["context_length"].as_f64().map(|c| format!(" · {}k context", num(c / 1000.0))).unwrap_or_default();
                let prices = if m["prompt_price"].is_null() && m["completion_price"].is_null() { String::new() } else {
                    format!(" · {} in / {} out per 1M tokens", price(&m["prompt_price"]), price(&m["completion_price"]))
                };
                let name = if m["name"] == m["id"] { String::new() } else { format!("  {}", m["name"].as_str().unwrap_or("")) };
                println!("{}{name}{context}{prices}", m["id"].as_str().unwrap_or(""));
            }
        }
        Some("test") => {
            let reply = call(json!({"cmd": "agent-test"}))?;
            if json_out { print_json(&reply) } else {
                println!("ok: {} answered in {} ms", reply["model"].as_str().unwrap_or("?"), reply["latency_ms"]);
            }
        }
        Some("prompt") => {
            if args.has("set") {
                let mut text = String::new();
                std::io::stdin().read_to_string(&mut text).map_err(|e| e.to_string())?;
                if text.trim().is_empty() { return Err(args.usage("--set reads the prompt from stdin, and it was empty (use --reset)")); }
                call(json!({"cmd": "agent-config", "set": {"system_prompt": text}}))?;
                println!("set a custom system prompt ({} characters); `food agent prompt --reset` goes back to the built-in one", text.chars().count());
            } else if args.has("reset") {
                call(json!({"cmd": "agent-config", "set": {"system_prompt": null}}))?;
                println!("using the built-in system prompt");
            } else {
                let reply = call(json!({"cmd": "agent-config"}))?;
                let custom = reply["system_prompt"].as_str().filter(|_| !args.has("default"));
                let text = custom.or(reply["default_system_prompt"].as_str()).unwrap_or("");
                print!("{text}{}", if text.ends_with('\n') { "" } else { "\n" });
            }
        }
        Some("log") => agent_log(args, json_out)?,
        Some(other) => return Err(args.usage(format!("unknown agent subcommand {other:?}; use config, models, test, prompt or log"))),
    }
    Ok(())
}

fn format_agent_config(c: &Value) -> String {
    let usage = |u: &Value| {
        let cost = u["cost"].as_f64().map(|c| format!(" · ${c:.4}")).unwrap_or_default();
        format!("{} jobs · {} + {} tokens{cost}", u["jobs"], num(get(u, "prompt_tokens")), num(get(u, "completion_tokens")))
    };
    let key = if c["has_key"] == true { format!("set ({})", c["key_hint"].as_str().unwrap_or("…")) } else {
        "not set (food agent config --key-stdin)".to_string()
    };
    let prompt = match c["system_prompt"].as_str() {
        Some(p) => format!("custom, {} characters (food agent prompt)", p.chars().count()),
        None => "built in, from the CLI help (food agent prompt)".to_string(),
    };
    let model = c["model"].as_str().filter(|m| !m.is_empty()).unwrap_or("not set (food agent models, then --model ID)");
    [("base_url", c["base_url"].as_str().unwrap_or("").to_string()), ("model", model.to_string()), ("api key", key),
     ("auto_log", if c["auto_log"] == true { "on".into() } else { "off".into() }), ("max jobs/day", c["max_jobs_per_day"].to_string()),
     ("effort", c["reasoning_effort"].as_str().unwrap_or("low").to_string()),
     ("verify", if c["verify_matches"] == true { "on (the model checks its matches: slower)".into() } else { "off".into() }),
     ("system prompt", prompt), ("today", usage(&c["usage"]["today"])), ("this month", usage(&c["usage"]["month"]))]
        .iter().map(|(label, value)| format!("{label:<14} {value}\n")).collect()
}

fn agent_log(args: &Args, json_out: bool) -> Result<(), String> {
    let mut job = json!({});
    if let Some(path) = args.get("photo") {
        let bytes = std::fs::read(path).map_err(|e| format!("can't read {path}: {e}"))?;
        if !bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
            return Err(format!("{path} isn't a JPEG; convert it first (for example `sips -s format jpeg` or ImageMagick's `magick`)"));
        }
        if bytes.len() > crate::agent::MAX_IMAGE {
            return Err(format!("{path} is {:.1} MB; the limit is 1.5 MB, so shrink it to about 1024 px on the long edge first",
                               bytes.len() as f64 / 1_048_576.0));
        }
        job["image"] = json!(crate::llm::base64_encode(&bytes));
    }
    let text = args.get("text").map(str::to_string).unwrap_or_else(|| args.positional[1..].join(" "));
    if !text.trim().is_empty() { job["text"] = json!(text); }
    if job.as_object().is_some_and(|o| o.is_empty()) {
        return Err(args.usage("food agent log needs --photo PATH, --text T, or both"));
    }
    for key in ["meal", "date", "model"] {
        if let Some(v) = args.get(key) { job[key] = json!(v); }
    }
    if let Some(effort) = args.get("effort") { job["reasoning_effort"] = json!(effort); }
    let dry_run = args.has("dry-run");
    if dry_run { job["dry_run"] = json!(true); }
    let id = call(json!({"cmd": "agent-job", "job": job}))?["job"].as_str().unwrap_or("").to_string();
    let mut step = String::new();
    let job = loop {
        let reply = call(json!({"cmd": "agent-job-get", "id": id, "wait": 25}))?;
        if !json_out && reply["step"].as_str().is_some_and(|s| s != step) {
            step = reply["step"].as_str().unwrap_or("").to_string();
            eprintln!("  {step}");
        }
        if reply["status"] != "running" { break reply; }
    };
    if !json_out { eprintln!("  {}", job_timing(&job)); }
    match job["status"].as_str() {
        Some("failed") => return Err(format!("AI logging failed: {}", job["error"].as_str().unwrap_or("no reason given"))),
        Some("cancelled") => return Err("the job was cancelled".to_string()),
        Some("logged") => {
            if json_out { print_json(&job); return Ok(()); }
            println!("{}", job["draft"]["summary"].as_str().unwrap_or(""));
            for e in job["entries"].as_array().cloned().unwrap_or_default() {
                println!("logged {} to {}", entry_line(&e), e["meal"].as_str().unwrap_or(""));
            }
            println!("(auto-log is on)");
            return Ok(());
        }
        _ => {}
    }
    if json_out && (dry_run || !args.has("yes")) { print_json(&job); return Ok(()); }
    if !json_out {
        println!("{}", job["draft"]["summary"].as_str().unwrap_or(""));
        for (i, e) in job["draft"]["preview"].as_array().cloned().unwrap_or_default().iter().enumerate() {
            let source = job["draft"]["items"][i]["catalog"].as_str().or(job["draft"]["items"][i]["food"].as_str())
                .map(|s| format!(" (for {s:?})")).unwrap_or_default();
            println!("  {}{source} to {} {}", entry_text(e), e["meal"].as_str().unwrap_or(""), e["day"].as_str().unwrap_or(""));
        }
        if let Some(error) = job["error"].as_str() { println!("note: {error}"); }
    }
    if dry_run {
        println!("not logged (dry run)");
        return Ok(());
    }
    let yes = args.has("yes") || (unsafe { libc::isatty(0) } == 1 && {
        eprint!("Log this? [y/N] ");
        let mut answer = String::new();
        std::io::stdin().read_line(&mut answer).map_err(|e| e.to_string())?;
        matches!(answer.trim().to_ascii_lowercase().as_str(), "y" | "yes")
    });
    if !yes {
        println!("not logged{}", if unsafe { libc::isatty(0) } == 1 { "" } else { " (add --yes to log the draft)" });
        return Ok(());
    }
    let reply = call(json!({"cmd": "agent-confirm", "id": id}))?;
    if json_out { print_json(&reply); return Ok(()); }
    for e in reply["entries"].as_array().cloned().unwrap_or_default() {
        println!("logged {} to {}", entry_line(&e), e["meal"].as_str().unwrap_or(""));
    }
    println!("{}", remaining_line(&reply["today"]));
    Ok(())
}

/// "9.8 s, 2 turns: 1) 7.9 s propose_meal(4) 2) 1.9 s text · 5,210 + 310 tokens · $0.0004".
fn job_timing(job: &Value) -> String {
    let turns: Vec<String> = job["turns"].as_array().cloned().unwrap_or_default().iter().enumerate()
        .map(|(i, t)| format!("{}) {:.1} s {}", i + 1, get(t, "ms") / 1000.0, t["did"].as_str().unwrap_or(""))).collect();
    let cost = job["usage"]["cost"].as_f64().map(|c| format!(" · ${c:.4}")).unwrap_or_default();
    format!("{:.1} s, {} turn{}: {} · {} + {} tokens{cost}", get(job, "elapsed_ms") / 1000.0, turns.len(),
            if turns.len() == 1 { "" } else { "s" }, turns.join(" "), num(get(&job["usage"], "prompt_tokens")),
            num(get(&job["usage"], "completion_tokens")))
}

// MARK: Formatting

fn short(id: &Value) -> String {
    // Apple Health copies are "health-" and a hash, so they need a longer prefix to be told apart.
    id.as_str().map(|s| s.chars().take(if s.starts_with("health-") { 14 } else { 8 }).collect()).unwrap_or_else(|| "--------".into())
}

pub(crate) fn num(x: f64) -> String {
    let rounded = x.round() as i64;
    let digits = rounded.abs().to_string();
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i) % 3 == 0 { out.push(','); }
        out.push(c);
    }
    if rounded < 0 { format!("-{out}") } else { out }
}

/// Small values keep a decimal: 1.3 g, 0.4 mg.
pub(crate) fn amount(x: f64) -> String {
    if x.abs() >= 10.0 { num(x) } else { crate::store::trim_number((x * 10.0).round() / 10.0) }
}

fn get(map: &Value, key: &str) -> f64 {
    map[key].as_f64().unwrap_or(0.0)
}

fn entry_line(e: &Value) -> String {
    format!("{}  {}", short(&e["id"]), entry_text(e))
}

/// An entry without its id: name, brand, size, kcal and protein.
pub(crate) fn entry_text(e: &Value) -> String {
    let n = &e["nutrients"];
    // Whole or quarter servings read as servings; anything logged by weight reads as grams.
    let servings = e["servings"].as_f64().unwrap_or(1.0);
    let label = e["serving_label"].as_str().filter(|l| !l.is_empty());
    let mut size = Vec::new();
    match (e["grams"].as_f64(), label) {
        (Some(g), Some(label)) if (servings * 4.0).fract().abs() < 1e-6 => {
            size.push(format!("{}{label}", if servings == 1.0 { String::new() } else { format!("{}x ", crate::store::trim_number(servings)) }));
            if !label.contains(" g)") || servings != 1.0 { size.push(format!("= {} g", num(g))); }
        }
        (Some(g), _) => size.push(format!("{} g", num(g))),
        (None, Some(label)) if servings == 1.0 => size.push(label.to_string()),
        (None, Some(label)) => size.push(format!("{}x {label}", crate::store::trim_number(servings))),
        (None, None) if servings != 1.0 => size.push(format!("{}x", crate::store::trim_number(servings))),
        _ => {}
    }
    let size = if size.is_empty() { String::new() } else { format!(" · {}", size.join(" ")) };
    let brand = e["brand"].as_str().filter(|b| !b.is_empty()).map(|b| format!(" ({b})")).unwrap_or_default();
    format!("{}{brand}{size} · {} kcal · {} g protein", e["name"].as_str().unwrap_or("?"), num(get(n, "kcal")), amount(get(n, "protein")))
}

pub(crate) fn food_line(f: &Value) -> String {
    let source = f["source"].as_str().unwrap_or("");
    let tag = if f["id"].is_string() { format!("[mine {}]", short(&f["id"])) } else { format!("[{source}]") };
    let serving = &f["serving"];
    let unit = serving["unit"].as_str().unwrap_or("serving");
    let mut size = format!("{} {unit}", crate::store::trim_number(serving["amount"].as_f64().unwrap_or(1.0)));
    if let Some(g) = serving["grams"].as_f64().filter(|_| unit != "g") { size.push_str(&format!(" ({} g)", num(g))); }
    let n = &f["nutrients"];
    let brand = f["brand"].as_str().filter(|b| !b.is_empty()).map(|b| format!(" · {b}")).unwrap_or_default();
    let star = if f["favorite"] == true { " ★" } else { "" };
    format!("{tag} {}{brand}{star} · {size}: {} kcal, P {} C {} F {} · {}", f["name"].as_str().unwrap_or("?"),
            num(get(n, "kcal")), amount(get(n, "protein")), amount(get(n, "carbs")), amount(get(n, "fat")),
            f["source_ref"].as_str().unwrap_or(""))
}

pub(crate) fn food_detail(f: &Value) -> String {
    let mut out = food_line(f);
    let portions: Vec<String> = f["portions"].as_array().cloned().unwrap_or_default().iter()
        .map(|p| format!("{} = {} g", p["label"].as_str().unwrap_or(""), amount(p["grams"].as_f64().unwrap_or(0.0)))).collect();
    if !portions.is_empty() { out.push_str(&format!("\n  portions: {}", portions.join(", "))); }
    if let Some(id) = f["id"].as_str() { out.push_str(&format!("\n  id {id}")); }
    if let Some(code) = f["barcode"].as_str() { out.push_str(&format!(" · barcode {code}")); }
    if f["partial"] == true {
        let n = f["missing_food_ids"].as_array().map_or(0, Vec::len);
        out.push_str(&format!("\n  partial: {n} deleted ingredient(s) left out of the nutrients"));
    }
    out
}

pub(crate) fn weekday(day: &str) -> &'static str {
    let d = time::parse_day(day).unwrap_or(0);
    ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][(d + 4).rem_euclid(7) as usize]
}

pub(crate) fn remaining_line(s: &Value) -> String {
    let (t, total) = (&s["targets"], &s["totals"]);
    let kcal_left = get(t, "kcal") - get(total, "kcal");
    let protein_left = get(t, "protein") - get(total, "protein");
    format!("{}: {} / {} kcal ({} {}) · protein {} / {} g ({} {})", s["date"].as_str().unwrap_or(""),
            num(get(total, "kcal")), num(get(t, "kcal")), num(kcal_left.abs()), if kcal_left >= 0.0 { "left" } else { "over" },
            num(get(total, "protein")), num(get(t, "protein")), num(protein_left.abs()), if protein_left >= 0.0 { "to go" } else { "over" })
}

pub(crate) fn format_day(s: &Value) -> String {
    let day = s["date"].as_str().unwrap_or("");
    let (t, total) = (&s["targets"], &s["totals"]);
    let mut out = format!("{} {day} · {} ({})\n", weekday(day), s["goals"]["plan"].as_str().unwrap_or(""), s["goals"]["mode"].as_str().unwrap_or(""));
    out.push_str(&remaining_line(s));
    out.push('\n');
    let macro_part = |key: &str, label: &str| format!("{label} {} / {} g", num(get(total, key)), num(get(t, key)));
    out.push_str(&format!("{} · {} · {}\n", macro_part("carbs", "carbs"), macro_part("fat", "fat"), macro_part("fiber", "fiber")));
    for meal in ["breakfast", "lunch", "dinner", "snack"] {
        let m = &s["meals"][meal];
        let list = m["entries"].as_array().cloned().unwrap_or_default();
        if list.is_empty() { continue; }
        out.push_str(&format!("\n{} · {} kcal · {} g protein\n", capitalize(meal), num(get(&m["totals"], "kcal")), amount(get(&m["totals"], "protein"))));
        for e in list { out.push_str(&format!("  {}\n", entry_line(&e))); }
    }
    if s["entry_count"] == 0 {
        out.push_str("\nnothing logged yet\n");
    } else {
        let gaps: Vec<String> = s["gaps"].as_array().cloned().unwrap_or_default().iter().take(8)
            .map(|g| format!("{} {}%", g["name"].as_str().unwrap_or(""), num(get(g, "pct")))).collect();
        if !gaps.is_empty() { out.push_str(&format!("\nlow so far: {}\n", gaps.join(" · "))); }
        let unknown: Vec<&str> = s["no_data"].as_array().map(|l| l.iter().filter_map(Value::as_str).collect()).unwrap_or_default();
        if !unknown.is_empty() { out.push_str(&format!("no data yet: {}\n", unknown.join(", "))); }
        let over: Vec<String> = s["over_limits"].as_array().cloned().unwrap_or_default().iter()
            .map(|g| format!("{} {} / {} {}", g["name"].as_str().unwrap_or(""), num(get(g, "total")), num(get(g, "target")), g["unit"].as_str().unwrap_or(""))).collect();
        if !over.is_empty() { out.push_str(&format!("over limits: {}\n", over.join(" · "))); }
    }
    out
}

/// `food suggest`: frequent and recent foods for the meal, then yesterday's same meal.
pub(crate) fn format_suggest(reply: &Value) -> String {
    let mut out = format!("for {}:\n", reply["meal"].as_str().unwrap_or(""));
    for (label, key) in [("frequent", "frequent"), ("recent", "recents")] {
        for f in reply[key].as_array().cloned().unwrap_or_default().iter().take(8) {
            out.push_str(&format!("  {label:<8} {}\n", food_line(f)));
        }
    }
    for e in reply["yesterday"].as_array().cloned().unwrap_or_default() {
        out.push_str(&format!("  yesterday {}\n", entry_line(&e)));
    }
    if out.lines().count() == 1 {
        out.push_str("  nothing yet: no foods logged in the last 90 days\n");
    }
    out
}

fn capitalize(s: &str) -> String {
    let mut c = s.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

pub(crate) fn format_goals(g: &Value) -> String {
    let t = &g["targets"];
    let mut out = format!("mode {} · plan {}\n", g["mode"].as_str().unwrap_or(""), g["plan"].as_str().unwrap_or(""));
    out.push_str(&format!("targets: {} kcal · protein {} g · carbs {} g · fat {} g · fiber {} g · water {} ml\n",
        num(get(t, "kcal")), num(get(t, "protein")), num(get(t, "carbs")), num(get(t, "fat")), num(get(t, "fiber")), num(get(t, "water"))));
    let limits: Vec<String> = g["limits"].as_array().cloned().unwrap_or_default().iter().filter_map(|k| {
        let key = k.as_str()?;
        let n = nutrients::find(key)?;
        Some(format!("{} ≤ {} {}", n.name, amount(t[key].as_f64()?), n.unit))
    }).collect();
    out.push_str(&format!("limits: {}\n", limits.join(" · ")));
    let overrides: Vec<String> = g["overrides"].as_object().map(|o| o.iter().map(|(k, v)| format!("{k}={v}")).collect()).unwrap_or_default();
    out.push_str(&format!("overrides: {}\n", if overrides.is_empty() { "none".to_string() } else { overrides.join(" ") }));
    let b = &g["basis"];
    if b["bmr"].is_number() {
        let activity = match (b["active_kcal_avg14"].as_f64(), b["activity_factor"].as_f64()) {
            (Some(active), _) => format!("+ active {}", num(active)),
            (None, Some(f)) => format!("x {}", crate::store::trim_number(f)),
            (None, None) => "+ active ?".to_string(),
        };
        out.push_str(&format!("basis: {} kg ({}), {} cm, {} y, {} · BMR {} {} = TDEE {}\n",
            amount(get(b, "weight_kg")), b["weight_day"].as_str().unwrap_or("?"), amount(get(b, "height_cm")), b["age"], b["sex"].as_str().unwrap_or("?"),
            num(get(b, "bmr")), activity, num(get(b, "tdee"))));
    }
    if let Some(note) = b["note"].as_str() { out.push_str(&format!("  {note}\n")); }
    let micros: Vec<String> = nutrients::ALL.iter().filter(|n| matches!(n.group, "mineral" | "vitamin") && !g["limits"].as_array().is_some_and(|l| l.contains(&json!(n.key))))
        .filter_map(|n| Some(format!("{} {}{}", n.key, amount(t[n.key].as_f64()?), n.unit))).collect();
    out.push_str(&format!("micros: {}\n", micros.join(" · ")));
    out
}

fn format_report(r: &Value) -> String {
    let t = &r["targets"];
    let a = &r["averages"];
    let basis = if r["includes_today"] == true { "only today so far, which is partial" } else { "today is left out until it's over" };
    let mut out = format!("{} to {} · {} logged days ({basis})\n", r["from"].as_str().unwrap_or(""), r["to"].as_str().unwrap_or(""), r["logged_days"]);
    // Averages are over the days with data for each nutrient; say so when that isn't every day.
    let logged = r["logged_days"].as_u64().unwrap_or(0);
    let days = |key: &str| match r["coverage"][key].as_u64() {
        Some(n) if n < logged => format!(" ({n} of {logged} days)"),
        _ => String::new(),
    };
    let avg = |key: &str, unit: &str, target: bool, show: fn(f64) -> String| {
        let target = if target { format!(" (target {})", num(get(t, key))) } else { String::new() };
        match a[key].as_f64() {
            Some(x) => format!("{} {unit}{target}{}", show(x), days(key)),
            None => format!("— {unit}{target}"),
        }
    };
    out.push_str(&format!("average: {} · protein {} · carbs {} · fat {} · fiber {}\n", avg("kcal", "kcal", true, num),
        avg("protein", "g", true, num), avg("carbs", "g", false, num), avg("fat", "g", false, num), avg("fiber", "g", false, amount)));
    let ad = &r["adherence"];
    out.push_str(&format!("adherence: kcal within 10% on {}/{} days · protein hit on {}/{} days\n", ad["kcal_within_10pct"], ad["of_days"], ad["protein_hit"], ad["of_days"]));
    let weakest: Vec<String> = r["weakest"].as_array().cloned().unwrap_or_default().iter().map(|w| {
        format!("{} {} {} avg, {}% ({} of {logged} days)", w["key"].as_str().unwrap_or(""), amount(get(w, "avg")), w["unit"].as_str().unwrap_or(""),
                num(get(w, "pct")), w["days"].as_u64().unwrap_or(logged))
    }).collect();
    if !weakest.is_empty() { out.push_str(&format!("weakest: {}\n", weakest.join(" · "))); }
    let over: Vec<String> = r["over_limits"].as_array().cloned().unwrap_or_default().iter().map(|w| {
        format!("{} {} / {}{}", w["key"].as_str().unwrap_or(""), amount(get(w, "avg")), amount(get(w, "target")), days(w["key"].as_str().unwrap_or("")))
    }).collect();
    if !over.is_empty() { out.push_str(&format!("over limits on average: {}\n", over.join(" · "))); }
    for key in ["kcal", "protein"] {
        let tr = &r["trends"][key];
        if tr.is_object() { out.push_str(&format!("{key} trend: {} → {}\n", num(get(tr, "first_half")), num(get(tr, "second_half")))); }
    }
    if let (Some(first), Some(last)) = (r["weight"]["first"].as_object(), r["weight"]["last"].as_object()) {
        out.push_str(&format!("weight: {} kg ({}) → {} kg ({})\n", amount(first["kg"].as_f64().unwrap_or(0.0)), first["day"].as_str().unwrap_or(""),
            amount(last["kg"].as_f64().unwrap_or(0.0)), last["day"].as_str().unwrap_or("")));
    }
    if let Some(active) = r["active_kcal_avg"].as_f64() { out.push_str(&format!("active energy: {} kcal/day\n", num(active))); }
    out.push('\n');
    for d in r["per_day"].as_array().cloned().unwrap_or_default() {
        let day = d["day"].as_str().unwrap_or("");
        let partial = if d["partial"] == true { " (so far)" } else { "" };
        if d["entries"] == 0 { out.push_str(&format!("  {} {day}  —\n", weekday(day))); continue; }
        out.push_str(&format!("  {} {day}  {} kcal · {} g protein{partial}\n", weekday(day), num(d["kcal"].as_f64().unwrap_or(0.0)), num(d["protein"].as_f64().unwrap_or(0.0))));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bodyweight_progress_and_text() {
        let set = |reps: i64, target: i64, max: bool| json!({"weight_kg": 0, "reps": reps, "target": target, "max": max});
        let w = |day: &str, at: i64, exercises: Value| json!({"day": day, "started_at": at, "name": "Bodyweight test", "exercises": exercises});
        let workouts = vec![
            w("2026-11-20", 3, json!([{"name": "Push-up", "kind": "bodyweight", "sets": [set(26, 20, true)]},
                                      {"name": "Plank", "kind": "hold", "sets": [set(58, 62, true)]}])),
            w("2026-11-01", 1, json!([{"name": "Push-up", "kind": "bodyweight", "sets": [set(20, 0, true)]},
                                      {"name": "Plank", "kind": "hold", "sets": [set(62, 0, true)]},
                                      {"name": "Squat", "sets": [{"weight_kg": 60, "reps": 5, "target": 5}]}])),
            w("2026-11-05", 2, json!([{"name": "Push-up", "kind": "bodyweight", "sets": [set(12, 12, false), set(12, 12, false)]},
                                      {"name": "Plank", "kind": "hold", "sets": [set(50, 0, true), set(90, 90, false)]},
                                      {"name": "Lunge", "kind": "bodyweight", "sets": [set(10, 10, false)]}])),
            json!({"day": "2026-11-06", "source": "health", "started_at": 4, "exercises": []}),
        ];
        let p = bodyweight_progress(&workouts);
        let names: Vec<&str> = p.iter().map(|x| x["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["Push-up", "Plank", "Lunge"], "the test's order, then the rest; no barbell lifts");
        assert_eq!(p[0]["points"].as_array().unwrap().len(), 2, "tested: the training sets don't count");
        assert_eq!((p[0]["baseline"]["value"].as_f64(), p[0]["latest"]["value"].as_f64(), p[0]["change"].as_f64()),
                   (Some(20.0), Some(26.0), Some(6.0)));
        assert_eq!(p[1]["change"], json!(-4.0));
        assert_eq!(p[1]["points"][1]["value"], json!(50.0), "a test's point is its max efforts, not the 90 s set beside them");
        let mixed = vec![w("2026-11-02", 1, json!([{"name": "Plank", "kind": "bodyweight", "sets": [set(5, 5, false)]}])),
                         workouts[1].clone()];
        assert_eq!(bodyweight_progress(&mixed).len(), 3, "a Plank in reps and a Plank in seconds are two trends");
        assert_eq!((p[2]["tested"].clone(), p[2]["best"].clone()), (json!(false), json!(10.0)));
        assert_eq!(last_test_day(&workouts).as_deref(), Some("2026-11-20"));
        let mut quick = w("2026-11-21", 5, json!([{"name": "Push-up", "kind": "bodyweight", "sets": [set(30, 0, true)]}]));
        quick["name"] = json!("Quick 15 · Push-ups");
        assert_eq!(last_test_day(&[workouts.clone(), vec![quick]].concat()).as_deref(), Some("2026-11-20"),
                   "a Quick 15 max effort is not the bodyweight test");
        let text = progress_text(&p, Some("2026-11-20"));
        assert!(text.contains("next due 2026-12-18"), "{text}");
        assert!(text.contains("Plank          1:02 -> 0:58  -0:04  best 1:02"), "{text}");
        assert!(text.contains("Push-up        20 -> 26 reps  +6"), "{text}");
        let shown = workout_text(&workouts[0]);
        assert!(shown.contains("max x 26 (new best; was 20)") && shown.contains("max x 0:58 (best 1:02)"), "{shown}");
        let training = workout_text(&workouts[2]);
        assert!(training.contains("bodyweight x 12, 12"), "{training}");
    }

    #[test]
    fn lift_progress_and_text() {
        let set = |kg: f64, reps: i64| json!({"weight_kg": kg, "reps": reps, "target": 5});
        let w = |day: &str, at: i64, exercises: Value| json!({"day": day, "started_at": at, "name": "W", "exercises": exercises});
        let squat = |kg: f64, reps: &[i64]| json!([{"name": "Squat", "sets": reps.iter().map(|r| set(kg, *r)).collect::<Vec<_>>()}]);
        let workouts = vec![
            w("2026-11-09", 1, squat(100.0, &[5, 5, 5])),
            w("2026-11-11", 2, json!([{"name": "Squat", "sets": [{"weight_kg": 20, "reps": 5, "target": 5, "warmup": true},
                                                                set(102.5, 5), set(102.5, 4), set(102.5, 3)]},
                                     {"name": "Bench Press", "sets": [set(60.0, 5), set(60.0, 15)]},
                                     {"name": "Push-up", "kind": "bodyweight", "sets": [set(0.0, 20)]}])),
            w("2026-11-13", 3, squat(102.5, &[5, 5, 4])),
            w("2026-11-15", 4, squat(102.5, &[4, 4, 4])),
            json!({"day": "2026-11-16", "source": "health", "started_at": 5, "exercises": []}),
        ];
        let l = lift_progress(&workouts);
        let names: Vec<&str> = l.iter().map(|x| x["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["Squat", "Bench Press"], "lifts only, the most-trained first");
        assert_eq!((l[0]["e1rm_kg"]["first"].clone(), l[0]["e1rm_kg"]["best"].clone()), (json!(116.7), json!(119.6)));
        assert_eq!((l[0]["stalls"].clone(), l[0]["stalled_kg"].clone(), l[0]["heaviest_kg"].clone()), (json!(3), json!(102.5), json!(102.5)));
        assert_eq!(l[1]["points"][0]["reps"], json!(5.0), "15 reps don't estimate a max");
        assert_eq!(e1rm(100.0, 1.0), Some(100.0));
        let text = lifts_text(&l);
        assert!(text.contains("Squat          116.7 -> 116.2 kg (257 -> 256 lb)  -0.5 kg  best 119.6  heaviest 102.5 kg  4 sessions  stalled 3x at 102.5 kg"), "{text}");
        assert!(text.contains("Bench Press    70 -> 70 kg (154 -> 154 lb)  ±0 kg  best 70  heaviest 60 kg  1 session\n"), "{text}");
        let fixed = [workouts.clone(), vec![w("2026-11-17", 6, squat(92.5, &[5, 5, 5]))]].concat();
        assert_eq!(lift_progress(&fixed)[0]["stalls"], json!(0), "a session that went to plan ends the stall");
        assert_eq!(lifts_text(&[]), "");
    }

    #[test]
    fn flags_parse() {
        let raw: Vec<String> = ["Burrito", "bowl", "--kcal", "750", "--n", "vit_c=30", "--json", "--meal=lunch"].iter().map(|s| s.to_string()).collect();
        let args = Args::parse("log", &raw).unwrap();
        assert_eq!(args.positional, vec!["Burrito", "bowl"]);
        assert!(args.has("json"));
        assert_eq!(args.get("meal"), Some("lunch"));
        let n = nutrient_flags(&args).unwrap();
        assert_eq!(n["kcal"], json!(750.0));
        assert_eq!(n["vit_c"], json!(30.0));
        assert!(Args::parse("log", &["--kcal".to_string()]).is_err());
        assert_eq!(num(12345.4), "12,345");
        assert_eq!(num(-1000.0), "-1,000");
        assert_eq!(amount(1.26), "1.3");
        assert_eq!(weekday("2026-11-08"), "Sun");
    }

    #[test]
    fn batch_log_prints_a_summary() {
        let reply = json!({
            "logged": [
                {"entry": {"id": "0123456789ab", "name": "Rice, white, cooked, no added fat", "grams": 200, "servings": 1.6,
                           "serving_label": "cup", "meal": "dinner", "nutrients": {"kcal": 260, "protein": 5.4}},
                 "matched": {"source_ref": "fdc:2708408"}},
                {"entry": {"id": "abcdef012345", "name": "Salsa verde", "grams": 30, "meal": "dinner", "nutrients": {"kcal": 15}},
                 "matched": {"source_ref": "agent:salsa-verde"}},
            ],
            "today": {"date": "2026-11-08", "targets": {"kcal": 2000, "protein": 150}, "totals": {"kcal": 275, "protein": 5.4}},
        });
        let items = vec![json!({"catalog": "rice white cooked", "grams": 200}), json!({"name": "Salsa verde"})];
        let text = format_logged(&reply, &items);
        assert_eq!(text.lines().count(), 3);
        assert!(text.starts_with("logged 01234567  Rice, white, cooked, no added fat · 200 g · 260 kcal · 5.4 g protein (fdc:2708408, for \"rice white cooked\") to dinner\n"), "{text}");
        assert!(text.contains("logged abcdef01  Salsa verde · 30 g · 15 kcal · 0 g protein (agent:salsa-verde) to dinner"), "{text}");
        assert!(text.ends_with("2026-11-08: 275 / 2,000 kcal (1,725 left) · protein 5 / 150 g (145 to go)\n"), "{text}");
        assert!(Args::parse("log", &["--json".to_string(), "--json-out".to_string()]).unwrap().has("json-out"));
    }

    fn strings(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn help_is_a_flag_and_bad_usage_points_at_help() {
        // --help never wants a value, and help requests return before any socket call.
        assert!(Args::parse("recipe", &strings(&["--help"])).unwrap().has("help"));
        for line in [&["recipe", "--help"][..], &["recipe", "add", "-h"], &["food", "fav", "--help"], &["goals", "set", "-h"],
                     &["log", "--json", "--help"], &["help", "log"], &["help", "nutrients"], &[]] {
            assert!(run(&strings(line)).is_ok(), "{line:?}");
        }
        let error = Args::parse("log", &strings(&["Toast", "--kcal", "80", "--catlog", "x"])).err().unwrap();
        assert!(error.contains("--catlog") && error.contains("food log --help"), "{error}");
        assert!(Args::parse("edit", &strings(&["abcd", "--vit_c", "30", "--n", "iron=2"])).is_ok());
        assert!(Args::parse("today", &strings(&["--kcal", "5"])).is_err());
        assert!(Args::parse("search", &strings(&["rice", "--no-off", "--limit", "5", "--json"])).is_ok());
        let error = Args::parse("log", &strings(&["--grams"])).err().unwrap();
        assert!(error.contains("food log --help"), "{error}");
        let error = run(&strings(&["lgo"])).unwrap_err();
        assert!(error.contains("food --help"), "{error}");
        let error = run(&strings(&["goals", "plan", "shred"])).unwrap_err();
        assert!(error.contains("food goals --help"), "{error}");
    }

    #[test]
    fn routine_flags_match_and_show_synced_exercises() {
        let parsed = Args::parse("routine", &strings(&["set", "f4330de0", "Squat", "--rest", "120", "--increment-lb", "10"])).unwrap();
        assert_eq!(parsed.number("rest").unwrap(), Some(120.0));
        let mut rows = vec![json!({"id": "f4330de0-1e71-4cd4-8b08-5610e3899750", "name": "Starting Strength",
            "sessions": [{"name": "Workout A", "exercises": [{"name": "Squat", "sets": 3, "reps": 5,
                "rest_s": 180, "increment_kg": 2.26796185}]}]})];
        let routine = routine_match(&mut rows, "f4330de0").unwrap();
        let shown = routine_text(routine);
        assert!(shown.contains("Starting Strength") && shown.contains("Squat  3x5  rest 180s"), "{shown}");
        assert!(routine_match(&mut rows, "missing").is_err());
        assert_eq!(validate_routine_numbers(Some(f64::NAN), None), Err("rest and increment must be finite numbers"));
        assert_eq!(validate_routine_numbers(None, Some(f64::INFINITY)), Err("rest and increment must be finite numbers"));
        let bodyweight = json!({"name": "Push-up", "kind": "bodyweight"});
        let hold = json!({"name": "Plank", "kind": "hold"});
        assert!(!supports_weight_increment(&bodyweight) && !supports_weight_increment(&hold),
            "bodyweight and hold matches reject weight increments before mutation");
    }
}
