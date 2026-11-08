//! The `food` command line, for agents on crabcake. Readable text by default, JSON with --json.
//! Its documentation is its help (help.rs).

use crate::socket::call;
use crate::{healthpull, help, nutrients, time, usda};
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::io::Read;

const SWITCHES: &[&str] = &["json", "json-out", "favorites", "off", "no-off", "help"];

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
        "rm" | "barcode" | "recipe" | "goals" | "health-refresh" | "query" | "rotate-token" | "seed-usda" => (&[], false),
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
            let day = time::resolve_day(args.get("date").unwrap_or("today"))?;
            let reply = call(json!({"cmd": "today", "date": day}))?;
            if json_out { print_json(&reply) } else { print!("{}", format_day(&reply)) }
        }
        "log" => log(&args)?,
        "entries" => {
            let (from, to) = match (args.get("from"), args.get("to"), args.get("date")) {
                (Some(f), t, _) => (time::resolve_day(f)?, time::resolve_day(t.unwrap_or("today"))?),
                (None, _, d) => {
                    let d = time::resolve_day(d.unwrap_or("today"))?;
                    (d.clone(), d)
                }
            };
            let reply = call(json!({"cmd": "entries", "from": from, "to": to}))?;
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
            if json_out { print_json(&reply) } else {
                println!("for {}:", reply["meal"].as_str().unwrap_or(""));
                for (label, key) in [("frequent", "frequent"), ("recent", "recents")] {
                    for f in reply[key].as_array().cloned().unwrap_or_default().iter().take(8) {
                        println!("  {label:<8} {}", food_line(f));
                    }
                }
                for e in reply["yesterday"].as_array().cloned().unwrap_or_default() {
                    println!("  yesterday {}", entry_line(&e));
                }
            }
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
        "report" => {
            let days = args.number("days")?.unwrap_or(7.0) as i64;
            let reply = call(json!({"cmd": "report", "days": days}))?;
            if json_out { print_json(&reply) } else { print!("{}", format_report(&reply)) }
        }
        "health-refresh" => {
            let reply = healthpull::refresh()?;
            if json_out { print_json(&reply) } else { println!("{}", healthpull::summary(&reply)) }
        }
        "query" => {
            let sql = args.positional.join(" ");
            if sql.trim().is_empty() { return Err(args.usage("food query needs a SELECT")); }
        let reply = call(json!({"cmd": "query", "sql": sql}))?;
            println!("{}", serde_json::to_string_pretty(&reply["rows"]).unwrap_or_default());
            if reply["truncated"] == true {
                eprintln!("truncated: only the first {} rows (or 16 MB) came back; add a LIMIT or aggregate", reply["rows"].as_array().map_or(0, Vec::len));
            }
        }
        "rotate-token" => {
            let grace = args.pos(0).map(|h| h.parse::<i64>().map_err(|_| args.usage("grace-hours must be a whole number"))).transpose()?.unwrap_or(48);
            let reply = call(json!({"cmd": "rotate-token", "grace_hours": grace}))?;
            eprintln!("old tokens stop working at {} UTC", reply["old_tokens_expire"].as_str().unwrap_or("?"));
            println!("{}", reply["token"].as_str().unwrap_or(""));
        }
        "seed-usda" => usda::seed()?,
        other => return Err(format!("unknown command {other:?}; run `food --help` for the list")),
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

// MARK: Formatting

fn short(id: &Value) -> String {
    id.as_str().map(|s| s.chars().take(8).collect()).unwrap_or_else(|| "--------".into())
}

fn num(x: f64) -> String {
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
fn amount(x: f64) -> String {
    if x.abs() >= 10.0 { num(x) } else { crate::store::trim_number((x * 10.0).round() / 10.0) }
}

fn get(map: &Value, key: &str) -> f64 {
    map[key].as_f64().unwrap_or(0.0)
}

fn entry_line(e: &Value) -> String {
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
    format!("{}  {}{brand}{size} · {} kcal · {} g protein", short(&e["id"]), e["name"].as_str().unwrap_or("?"),
            num(get(n, "kcal")), amount(get(n, "protein")))
}

fn food_line(f: &Value) -> String {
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

fn food_detail(f: &Value) -> String {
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

fn weekday(day: &str) -> &'static str {
    let d = time::parse_day(day).unwrap_or(0);
    ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][(d + 4).rem_euclid(7) as usize]
}

fn remaining_line(s: &Value) -> String {
    let (t, total) = (&s["targets"], &s["totals"]);
    let kcal_left = get(t, "kcal") - get(total, "kcal");
    let protein_left = get(t, "protein") - get(total, "protein");
    format!("{}: {} / {} kcal ({} {}) · protein {} / {} g ({} {})", s["date"].as_str().unwrap_or(""),
            num(get(total, "kcal")), num(get(t, "kcal")), num(kcal_left.abs()), if kcal_left >= 0.0 { "left" } else { "over" },
            num(get(total, "protein")), num(get(t, "protein")), num(protein_left.abs()), if protein_left >= 0.0 { "to go" } else { "over" })
}

fn format_day(s: &Value) -> String {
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

fn capitalize(s: &str) -> String {
    let mut c = s.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

fn format_goals(g: &Value) -> String {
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
        out.push_str(&format!("basis: {} kg ({}), {} cm, {} y, {} · BMR {} + active {} = TDEE {}\n",
            amount(get(b, "weight_kg")), b["weight_day"].as_str().unwrap_or("?"), amount(get(b, "height_cm")), b["age"], b["sex"].as_str().unwrap_or("?"),
            num(get(b, "bmr")), b["active_kcal_avg14"].as_f64().map(num).unwrap_or_else(|| "?".into()), num(get(b, "tdee"))));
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
}
