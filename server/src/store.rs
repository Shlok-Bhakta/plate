//! Synced rows: reads, last-writer-wins writes, the sync snapshot, food dedupe by source_ref and
//! recipe math. Every write takes a new version from the global counter.

use crate::{db, goals, nutrients, time};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Map, Value};

pub struct Row {
    pub data: Value,
    pub updated_at: i64,
    pub deleted: bool,
}

fn check_table(table: &str) -> Result<&'static str, String> {
    db::SYNCED.iter().find(|t| **t == table).copied().ok_or_else(|| format!("unknown table {table:?}"))
}

pub fn get(db: &Connection, table: &str, id: &str) -> Result<Option<Row>, String> {
    let table = check_table(table)?;
    db.query_row(&format!("SELECT data, updated_at, deleted FROM {table} WHERE id = ?1"), [id], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?, row.get::<_, i64>(2)?))
    })
    .optional()
    .map_err(|e| e.to_string())?
    .map(|(data, updated_at, deleted)| {
        Ok(Row { data: serde_json::from_str(&data).map_err(|e| e.to_string())?, updated_at, deleted: deleted != 0 })
    })
    .transpose()
}

/// A live (not deleted) row's data.
pub fn live(db: &Connection, table: &str, id: &str) -> Result<Option<Value>, String> {
    Ok(get(db, table, id)?.filter(|r| !r.deleted).map(|r| r.data))
}

pub fn normal_barcode(code: &str) -> String {
    let digits: String = code.chars().filter(char::is_ascii_digit).collect();
    let trimmed = digits.trim_start_matches('0');
    if trimmed.is_empty() { digits } else { trimmed.to_string() }
}

/// Writes a row as is (the caller has already decided it wins). Returns its new version.
pub fn put(db: &Connection, table: &str, data: &Value) -> Result<i64, String> {
    let table = check_table(table)?;
    let id = data["id"].as_str().ok_or("row needs an id")?;
    let updated_at = data["updated_at"].as_i64().unwrap_or_else(time::now_ms);
    let deleted = i64::from(data["deleted"].as_bool().unwrap_or(false));
    let version = db::next_version(db)?;
    let text = data.to_string();
    let s = |key: &str| data.get(key).and_then(Value::as_str).map(str::to_string);
    let result = match table {
        "foods" => db.execute(
            "INSERT OR REPLACE INTO foods (id, version, updated_at, deleted, data, kind, name, source_ref, barcode, favorite)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            params![id, version, updated_at, deleted, text, s("kind"), s("name"), s("source_ref").filter(|r| !r.is_empty()),
                    s("barcode").map(|b| normal_barcode(&b)).filter(|b| !b.is_empty()),
                    i64::from(data["favorite"].as_bool().unwrap_or(false))]),
        "entries" => db.execute(
            "INSERT OR REPLACE INTO entries (id, version, updated_at, deleted, data, day, meal, food_id, logged_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![id, version, updated_at, deleted, text, s("day"), s("meal"), s("food_id"), data["logged_at"].as_i64()]),
        "health_days" => db.execute(
            "INSERT OR REPLACE INTO health_days (id, version, updated_at, deleted, data, day) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![id, version, updated_at, deleted, text, s("day")]),
        _ => db.execute("INSERT OR REPLACE INTO goals (id, version, updated_at, deleted, data) VALUES (?1, ?2, ?3, ?4, ?5)",
                        params![id, version, updated_at, deleted, text]),
    };
    result.map_err(|e| e.to_string())?;
    Ok(version)
}

/// Everything with a version past `since`, tombstones included.
pub fn sync(db: &Connection, since: i64) -> Result<Value, String> {
    let mut out = Map::new();
    out.insert("version".into(), json!(db::version(db)));
    for table in db::SYNCED {
        let mut statement = db
            .prepare_cached(&format!("SELECT data, version FROM {table} WHERE version > ?1 ORDER BY version"))
            .map_err(|e| e.to_string())?;
        let rows = statement
            .query_map([since], |row| Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?)))
            .map_err(|e| e.to_string())?;
        let mut list = Vec::new();
        for row in rows {
            let (data, version) = row.map_err(|e| e.to_string())?;
            let mut value: Value = serde_json::from_str(&data).map_err(|e| e.to_string())?;
            value["version"] = json!(version);
            list.push(value);
        }
        out.insert(table.to_string(), Value::Array(list));
    }
    Ok(Value::Object(out))
}

pub struct Outcome {
    pub applied: bool,
    /// The row's id after dedupe: a food whose source_ref already existed maps to the existing food.
    pub id: String,
}

fn resolve_alias(db: &Connection, id: &str) -> String {
    db.query_row("SELECT id FROM food_aliases WHERE alias = ?1", [id], |row| row.get(0)).unwrap_or_else(|_| id.to_string())
}

fn food_by_source_ref(db: &Connection, source_ref: &str) -> Option<String> {
    db.query_row("SELECT id FROM foods WHERE source_ref = ?1 AND deleted = 0 ORDER BY version LIMIT 1", [source_ref], |r| r.get(0)).ok()
}

/// One client or CLI mutation. Last writer wins by `updated_at`; an older write is ignored.
pub fn apply(db: &Connection, table: &str, op: &str, row: &Value) -> Result<Outcome, String> {
    if !matches!(table, "foods" | "entries" | "goals") {
        return Err(format!("{table:?} can't be written; use foods, entries or goals"));
    }
    if !matches!(op, "upsert" | "delete") {
        return Err(format!("unknown op {op:?}"));
    }
    let mut data = row.as_object().cloned().ok_or("row must be an object")?;
    let mut id = data.get("id").and_then(Value::as_str).filter(|s| !s.is_empty() && s.len() <= 128)
        .ok_or("row needs an id")?.to_string();
    if table == "goals" && id != "current" {
        return Err("the goals row is id \"current\"".to_string());
    }
    if table == "foods" {
        id = resolve_alias(db, &id);
    }
    let updated_at = data.get("updated_at").and_then(Value::as_f64).map(|t| t as i64).unwrap_or_else(time::now_ms);
    let existing = get(db, table, &id)?;
    if existing.as_ref().is_some_and(|e| e.updated_at > updated_at) {
        return Ok(Outcome { applied: false, id });
    }
    data.insert("id".into(), json!(id));
    data.insert("updated_at".into(), json!(updated_at));
    data.remove("version");

    if op == "delete" {
        let mut tomb = existing.as_ref().and_then(|e| e.data.as_object().cloned()).unwrap_or_default();
        tomb.insert("id".into(), json!(id));
        tomb.insert("updated_at".into(), json!(updated_at));
        tomb.insert("deleted".into(), json!(true));
        let tomb = Value::Object(tomb);
        if existing.as_ref().is_some_and(|e| e.deleted && e.data == tomb) {
            return Ok(Outcome { applied: false, id });
        }
        put(db, table, &tomb)?;
        return Ok(Outcome { applied: true, id });
    }

    let deleted = data.get("deleted").and_then(Value::as_bool).unwrap_or(false);
    data.insert("deleted".into(), json!(deleted));
    let mut value = Value::Object(data);
    match table {
        "foods" => {
            normalize_food(&mut value);
            let source_ref = value["source_ref"].as_str().unwrap_or("").to_string();
            if existing.is_none() && !deleted && !source_ref.is_empty() {
                if let Some(original) = food_by_source_ref(db, &source_ref).filter(|o| *o != id) {
                    return merge_duplicate(db, &id, &original, &value);
                }
            }
            if value["kind"] == "recipe" {
                compute_recipe(db, &mut value)?;
            }
        }
        "entries" => normalize_entry(db, &mut value),
        _ => {
            // The basis belongs to the server; clients only choose mode, plan and overrides.
            let stored = existing.as_ref().map(|e| e.data.clone()).unwrap_or_else(goals::default_row);
            value["basis"] = stored["basis"].clone();
            goals::fill(&mut value);
            goals::apply_targets(&mut value);
        }
    }
    if existing.as_ref().is_some_and(|e| e.data == value) {
        return Ok(Outcome { applied: false, id });
    }
    put(db, table, &value)?;
    Ok(Outcome { applied: true, id })
}

/// A new food duplicated `original` by source_ref: remember the alias, tombstone the duplicate so
/// the client drops it, and keep a favorite flag the client set.
fn merge_duplicate(db: &Connection, duplicate: &str, original: &str, incoming: &Value) -> Result<Outcome, String> {
    db.execute("INSERT OR REPLACE INTO food_aliases (alias, id) VALUES (?1, ?2)", params![duplicate, original]).map_err(|e| e.to_string())?;
    let at = incoming["updated_at"].as_i64().unwrap_or_else(time::now_ms);
    put(db, "foods", &json!({"id": duplicate, "deleted": true, "updated_at": at, "merged_into": original}))?;
    if incoming["favorite"] == true {
        if let Some(mut food) = live(db, "foods", original)? {
            if food["favorite"] != true {
                food["favorite"] = json!(true);
                food["updated_at"] = json!(at.max(food["updated_at"].as_i64().unwrap_or(0)));
                put(db, "foods", &food)?;
            }
        }
    }
    // Entries written under the duplicate's id point at the original from now on.
    let stale: Vec<String> = {
        let mut statement = db.prepare("SELECT id FROM entries WHERE food_id = ?1").map_err(|e| e.to_string())?;
        let ids = statement.query_map([duplicate], |r| r.get(0)).map_err(|e| e.to_string())?;
        ids.collect::<Result<_, _>>().map_err(|e| e.to_string())?
    };
    for entry_id in stale {
        if let Some(row) = get(db, "entries", &entry_id)? {
            let mut data = row.data;
            data["food_id"] = json!(original);
            put(db, "entries", &data)?;
        }
    }
    Ok(Outcome { applied: true, id: original.to_string() })
}

pub fn normalize_food(food: &mut Value) {
    if !food["kind"].is_string() {
        food["kind"] = json!("food");
    }
    food["nutrients"] = Value::Object(nutrients::clean(&food["nutrients"]));
    if !food["favorite"].is_boolean() {
        food["favorite"] = json!(false);
    }
    if !food["created_at"].is_i64() {
        food["created_at"] = food["updated_at"].clone();
    }
    if !food["portions"].is_array() {
        food["portions"] = json!([]);
    }
    if !food["serving"].is_object() {
        food["serving"] = json!({"amount": 1, "unit": "serving"});
    }
}

fn normalize_entry(db: &Connection, entry: &mut Value) {
    entry["nutrients"] = Value::Object(nutrients::clean(&entry["nutrients"]));
    if let Some(food_id) = entry["food_id"].as_str().map(str::to_string) {
        entry["food_id"] = json!(resolve_alias(db, &food_id));
    }
    let logged_at = entry["logged_at"].as_i64().unwrap_or_else(|| entry["updated_at"].as_i64().unwrap_or_else(time::now_ms));
    entry["logged_at"] = json!(logged_at);
    if entry["day"].as_str().and_then(time::parse_day).is_none() {
        entry["day"] = json!(time::day_of(logged_at));
    }
    if !matches!(entry["meal"].as_str(), Some("breakfast" | "lunch" | "dinner" | "snack")) {
        entry["meal"] = json!(time::meal_at(logged_at));
    }
    if !entry["servings"].is_number() {
        entry["servings"] = json!(1);
    }
}

pub fn serving_grams(food: &Value) -> Option<f64> {
    food["serving"]["grams"].as_f64().filter(|g| *g > 0.0)
}

/// Totals for `servings` of each component food, divided over `recipe_servings`. Returns the
/// per-serving nutrients and grams per serving when every component's weight is known.
pub fn recipe_math(parts: &[(Value, f64)], recipe_servings: f64) -> (Value, Option<f64>) {
    let mut total = Map::new();
    let mut grams = Some(0.0);
    for (food, servings) in parts {
        nutrients::add_into(&mut total, &nutrients::scale(&food["nutrients"], *servings));
        grams = grams.zip(serving_grams(food)).map(|(sum, g)| sum + g * servings);
    }
    let per = recipe_servings.max(f64::MIN_POSITIVE);
    (nutrients::scale(&Value::Object(total), 1.0 / per), grams.filter(|g| *g > 0.0).map(|g| nutrients::round(g / per)))
}

/// Resolves each component's food (and grams to servings) and recomputes the recipe's nutrients.
fn compute_recipe(db: &Connection, recipe: &mut Value) -> Result<(), String> {
    let components = recipe["components"].as_array().cloned().unwrap_or_default();
    let mut parts = Vec::new();
    let mut resolved = Vec::new();
    for component in components {
        let Some(food_id) = component["food_id"].as_str() else { continue };
        let food_id = resolve_alias(db, food_id);
        let Some(food) = live(db, "foods", &food_id)? else {
            return Err(format!("recipe component {food_id} is not a food"));
        };
        let servings = match (component["servings"].as_f64(), component["grams"].as_f64()) {
            (Some(s), _) => s,
            (None, Some(g)) => g / serving_grams(&food).ok_or_else(|| format!("{} has no gram weight; give servings", food["name"]))?,
            (None, None) => 1.0,
        };
        resolved.push(json!({"food_id": food_id, "servings": nutrients::round(servings)}));
        parts.push((food, servings));
    }
    let recipe_servings = recipe["recipe_servings"].as_f64().filter(|s| *s > 0.0).unwrap_or(1.0);
    let (per_serving, grams) = recipe_math(&parts, recipe_servings);
    recipe["components"] = Value::Array(resolved);
    recipe["recipe_servings"] = json!(recipe_servings);
    recipe["nutrients"] = per_serving;
    let mut serving = json!({"amount": 1, "unit": "serving"});
    if let Some(g) = grams {
        serving["grams"] = json!(g);
    }
    recipe["serving"] = serving;
    recipe["source"] = json!("recipe");
    Ok(())
}

/// A food's portion as a label for entries: `container (170 g)`.
pub fn serving_label(food: &Value, servings: f64) -> String {
    let unit = food["serving"]["unit"].as_str().unwrap_or("serving");
    let amount = food["serving"]["amount"].as_f64().unwrap_or(1.0);
    let base = if amount == 1.0 { unit.to_string() } else { format!("{} {unit}", trim_number(amount)) };
    match serving_grams(food) {
        Some(g) if unit != "g" => format!("{base} ({} g)", trim_number(g)),
        _ => {
            let _ = servings;
            base
        }
    }
}

pub fn trim_number(x: f64) -> String {
    let rounded = (x * 100.0).round() / 100.0;
    if rounded.fract() == 0.0 { format!("{}", rounded as i64) } else { format!("{rounded}") }
}

/// An entry for `servings` of `food` (or `grams` of it, when its serving weight is known).
pub fn entry_for(food: &Value, servings: Option<f64>, grams: Option<f64>) -> Result<Value, String> {
    let per = serving_grams(food);
    let servings = match (servings, grams) {
        (Some(s), _) => s,
        (None, Some(g)) => g / per.ok_or_else(|| format!("{} has no gram weight; use --servings", food["name"].as_str().unwrap_or("this food")))?,
        (None, None) => 1.0,
    };
    if !(servings > 0.0 && servings.is_finite()) {
        return Err("servings must be positive".to_string());
    }
    let grams = grams.or(per.map(|g| g * servings));
    let mut entry = json!({
        "food_id": food["id"], "name": food["name"], "brand": food["brand"],
        "servings": nutrients::round(servings), "serving_label": serving_label(food, servings),
        "nutrients": nutrients::scale(&food["nutrients"], servings),
    });
    if let Some(g) = grams {
        entry["grams"] = json!(nutrients::round(g));
    }
    Ok(entry)
}

/// Scales an entry's snapshot to new servings or grams, as editing on the phone does.
pub fn rescale_entry(entry: &mut Value, servings: Option<f64>, grams: Option<f64>) -> Result<(), String> {
    let old_servings = entry["servings"].as_f64().filter(|s| *s > 0.0).unwrap_or(1.0);
    let old_grams = entry["grams"].as_f64().filter(|g| *g > 0.0);
    let factor = match (servings, grams) {
        (Some(s), _) => s / old_servings,
        (None, Some(g)) => g / old_grams.ok_or("this entry has no gram weight; use --servings")?,
        (None, None) => return Ok(()),
    };
    if !(factor > 0.0 && factor.is_finite()) {
        return Err("servings and grams must be positive".to_string());
    }
    entry["nutrients"] = nutrients::scale(&entry["nutrients"], factor);
    entry["servings"] = json!(nutrients::round(old_servings * factor));
    if let Some(g) = old_grams {
        entry["grams"] = json!(nutrients::round(g * factor));
    }
    Ok(())
}

/// Live rows of a table matching a WHERE clause, as data objects.
pub fn select(db: &Connection, table: &str, clause: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<Value>, String> {
    let table = check_table(table)?;
    let mut statement = db.prepare(&format!("SELECT data FROM {table} WHERE deleted = 0 AND {clause}")).map_err(|e| e.to_string())?;
    let rows = statement.query_map(args, |row| row.get::<_, String>(0)).map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for row in rows {
        out.push(serde_json::from_str(&row.map_err(|e| e.to_string())?).map_err(|e| e.to_string())?);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn upsert(db: &Connection, table: &str, row: Value) -> Outcome {
        apply(db, table, "upsert", &row).unwrap()
    }

    #[test]
    fn sync_returns_rows_past_a_version_with_tombstones() {
        let db = db::memory();
        upsert(&db, "foods", json!({"id": "a", "name": "Apple", "updated_at": 10, "nutrients": {"kcal": 95}}));
        let v1 = db::version(&db);
        upsert(&db, "entries", json!({"id": "e1", "day": "2026-11-08", "meal": "lunch", "name": "Apple", "updated_at": 11, "nutrients": {"kcal": 95}}));
        let full = sync(&db, 0).unwrap();
        assert_eq!(full["foods"].as_array().unwrap().len(), 1);
        assert_eq!(full["entries"].as_array().unwrap().len(), 1);
        let since = sync(&db, v1).unwrap();
        assert_eq!(since["foods"].as_array().unwrap().len(), 0);
        assert_eq!(since["entries"][0]["id"], "e1");
        apply(&db, "entries", "delete", &json!({"id": "e1", "updated_at": 12})).unwrap();
        let after = sync(&db, since["version"].as_i64().unwrap()).unwrap();
        assert_eq!(after["entries"][0]["deleted"], true);
        assert_eq!(after["entries"][0]["name"], "Apple");
        assert!(after["version"].as_i64().unwrap() > since["version"].as_i64().unwrap());
    }

    #[test]
    fn last_writer_wins_and_repeats_are_idempotent() {
        let db = db::memory();
        assert!(upsert(&db, "entries", json!({"id": "e", "name": "new", "servings": 2, "updated_at": 200, "day": "2026-11-08"})).applied);
        assert!(!upsert(&db, "entries", json!({"id": "e", "name": "old", "updated_at": 100, "day": "2026-11-08"})).applied);
        assert_eq!(live(&db, "entries", "e").unwrap().unwrap()["name"], "new");
        let v = db::version(&db);
        assert!(!upsert(&db, "entries", json!({"id": "e", "name": "new", "servings": 2, "updated_at": 200, "day": "2026-11-08"})).applied);
        assert_eq!(db::version(&db), v, "a repeat doesn't bump the version");
        // An old delete loses to a newer write, too.
        assert!(!apply(&db, "entries", "delete", &json!({"id": "e", "updated_at": 150})).unwrap().applied);
        assert!(apply(&db, "entries", "delete", &json!({"id": "e", "updated_at": 300})).unwrap().applied);
        assert!(live(&db, "entries", "e").unwrap().is_none());
        assert!(apply(&db, "health_days", "upsert", &json!({"id": "x"})).is_err());
    }

    #[test]
    fn foods_dedupe_by_source_ref() {
        let db = db::memory();
        upsert(&db, "foods", json!({"id": "first", "name": "Bananas, raw", "source_ref": "fdc:173944", "updated_at": 1}));
        let second = upsert(&db, "foods", json!({"id": "second", "name": "Bananas, raw", "source_ref": "fdc:173944", "favorite": true, "updated_at": 2}));
        assert_eq!(second.id, "first");
        assert_eq!(get(&db, "foods", "second").unwrap().unwrap().deleted, true);
        assert_eq!(live(&db, "foods", "first").unwrap().unwrap()["favorite"], true);
        let entry = upsert(&db, "entries", json!({"id": "e", "food_id": "second", "updated_at": 3, "day": "2026-11-08"}));
        assert!(entry.applied);
        assert_eq!(live(&db, "entries", "e").unwrap().unwrap()["food_id"], "first");
        // Later writes to the alias land on the original.
        upsert(&db, "foods", json!({"id": "second", "name": "Banana", "source_ref": "fdc:173944", "updated_at": 4}));
        assert_eq!(live(&db, "foods", "first").unwrap().unwrap()["name"], "Banana");
    }

    #[test]
    fn recipes_are_recomputed_on_the_server() {
        let db = db::memory();
        upsert(&db, "foods", json!({"id": "oats", "name": "Oats", "serving": {"amount": 1, "unit": "cup", "grams": 80},
                                     "nutrients": {"kcal": 300, "protein": 10, "fiber": 8}, "updated_at": 1}));
        upsert(&db, "foods", json!({"id": "milk", "name": "Milk", "serving": {"amount": 1, "unit": "cup", "grams": 244},
                                     "nutrients": {"kcal": 120, "protein": 8}, "updated_at": 1}));
        upsert(&db, "foods", json!({"id": "r", "kind": "recipe", "name": "Overnight oats", "recipe_servings": 2, "updated_at": 2,
                                     "nutrients": {"kcal": 1},
                                     "components": [{"food_id": "oats", "servings": 2}, {"food_id": "milk", "grams": 244}]}));
        let recipe = live(&db, "foods", "r").unwrap().unwrap();
        assert_eq!(recipe["nutrients"], json!({"kcal": 360.0, "protein": 14.0, "fiber": 8.0}));
        assert_eq!(recipe["serving"]["grams"], json!(202.0));
        assert_eq!(recipe["components"][1]["servings"], json!(1.0));
        let (per, grams) = recipe_math(&[(json!({"nutrients": {"kcal": 100}}), 3.0)], 4.0);
        assert_eq!((per, grams), (json!({"kcal": 75.0}), None));
    }

    #[test]
    fn servings_and_grams_scale_entries() {
        let food = json!({"id": "y", "name": "Greek yogurt", "brand": "Fage", "serving": {"amount": 1, "unit": "container", "grams": 170},
                          "nutrients": {"kcal": 90, "protein": 18}});
        let entry = entry_for(&food, Some(1.5), None).unwrap();
        assert_eq!(entry["nutrients"], json!({"kcal": 135.0, "protein": 27.0}));
        assert_eq!(entry["grams"], json!(255.0));
        assert_eq!(entry["serving_label"], "container (170 g)");
        let mut by_grams = entry_for(&food, None, Some(85.0)).unwrap();
        assert_eq!(by_grams["servings"], json!(0.5));
        rescale_entry(&mut by_grams, Some(2.0), None).unwrap();
        assert_eq!(by_grams["nutrients"]["kcal"], json!(180.0));
        assert_eq!(by_grams["grams"], json!(340.0));
        rescale_entry(&mut by_grams, None, Some(170.0)).unwrap();
        assert_eq!(by_grams["nutrients"]["protein"], json!(18.0));
        let no_weight = json!({"name": "Bar", "serving": {"amount": 1, "unit": "bar"}, "nutrients": {"kcal": 200}});
        assert!(entry_for(&no_weight, None, Some(30.0)).is_err());
        assert_eq!(normal_barcode("0049000028911"), "49000028911");
    }
}
