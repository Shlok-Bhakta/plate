//! The USDA FoodData Central catalog: Foundation, SR Legacy and FNDDS survey foods, per 100 g,
//! with USDA portions. Searched with FTS5; results come back as Food objects with `id: null`.

use crate::{db, nutrients};
use rusqlite::{params, Connection};
use serde_json::{json, Value};

/// Stores one batch from `food seed-usda`. Replaces rows with the same fdc_id, so reruns are safe.
pub fn import(db: &Connection, items: &[Value]) -> Result<usize, String> {
    let mut insert = db
        .prepare_cached("INSERT OR REPLACE INTO catalog (fdc_id, dataset, name, category, nutrients, portions) VALUES (?1, ?2, ?3, ?4, ?5, ?6)")
        .map_err(|e| e.to_string())?;
    let mut n = 0;
    for item in items {
        let (Some(fdc_id), Some(name)) = (item["fdc_id"].as_i64(), item["name"].as_str()) else { continue };
        let dataset = item["dataset"].as_str().unwrap_or("sr_legacy");
        let portions: Vec<Value> = item["portions"]
            .as_array()
            .map(|list| list.iter().filter(|p| p["label"].is_string() && p["grams"].as_f64().is_some_and(|g| g > 0.0)).cloned().collect())
            .unwrap_or_default();
        let nutrients = Value::Object(nutrients::clean(&item["nutrients"]));
        n += insert
            .execute(params![fdc_id, dataset, name, item["category"].as_str(), nutrients.to_string(), Value::Array(portions).to_string()])
            .map_err(|e| e.to_string())?;
    }
    Ok(n)
}

/// Rebuilds the search index after an import and records what was seeded.
pub fn finish(db: &Connection, sources: &Value) -> Result<Value, String> {
    db.execute("INSERT INTO catalog_fts (catalog_fts) VALUES ('rebuild')", []).map_err(|e| e.to_string())?;
    let counts = db::run_query(db, "SELECT dataset, count(*) AS foods FROM catalog GROUP BY 1 ORDER BY 1")?;
    let summary = json!({"sources": sources, "counts": counts, "at": crate::time::now_utc()});
    db::meta_set(db, "usda_seed", &summary.to_string())?;
    Ok(summary)
}

fn fts_query(text: &str, joiner: &str, prefix: bool) -> Option<String> {
    let words: Vec<String> = text
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(|w| format!("\"{}\"{}", w.to_lowercase(), if prefix { "*" } else { "" }))
        .collect();
    (!words.is_empty()).then(|| words.join(joiner))
}

fn row_to_item(row: &rusqlite::Row) -> rusqlite::Result<Value> {
    let nutrients: String = row.get(4)?;
    let portions: String = row.get(5)?;
    Ok(json!({
        "fdc_id": row.get::<_, i64>(0)?, "dataset": row.get::<_, String>(1)?, "name": row.get::<_, String>(2)?,
        "category": row.get::<_, Option<String>>(3)?,
        "nutrients": serde_json::from_str::<Value>(&nutrients).unwrap_or(json!({})),
        "portions": serde_json::from_str::<Value>(&portions).unwrap_or(json!([])),
    }))
}

/// Catalog rows for a text query, best first: every word matching whole (stemmed), then every word
/// as a prefix, then any word. Within each, generic names ("Rice, white") and short names rank
/// higher, and SR Legacy a little lower than the newer survey and Foundation sets.
pub fn search(db: &Connection, text: &str, limit: usize) -> Result<Vec<Value>, String> {
    let sql = "SELECT c.fdc_id, c.dataset, c.name, c.category, c.nutrients, c.portions FROM catalog_fts
               JOIN catalog c ON c.fdc_id = catalog_fts.rowid WHERE catalog_fts MATCH ?1
               ORDER BY bm25(catalog_fts, 10.0, 1.0) + length(c.name) * 0.04
                        + CASE WHEN lower(c.name) LIKE ?3 || ',%' OR lower(c.name) LIKE ?3 || 's,%' OR lower(c.name) LIKE ?3 || 'es,%' THEN -2.0
                               WHEN lower(c.name) LIKE ?3 || '%' THEN -1.0 ELSE 0 END
                        + CASE c.dataset WHEN 'sr_legacy' THEN 0.6 ELSE 0 END LIMIT ?2";
    let first = text.split(|c: char| !c.is_alphanumeric()).find(|w| !w.is_empty()).unwrap_or("").to_lowercase();
    let stem = first.trim_end_matches('s').replace(['%', '_'], "");
    let mut found: Vec<Value> = Vec::new();
    let mut names = std::collections::HashSet::new();
    for (joiner, prefix) in [(" ", false), (" ", true), (" OR ", true)] {
        let Some(query) = fts_query(text, joiner, prefix) else { return Ok(found) };
        let mut statement = db.prepare_cached(sql).map_err(|e| e.to_string())?;
        let rows = statement.query_map(params![query, (limit * 2) as i64, stem], row_to_item).map_err(|e| e.to_string())?;
        for row in rows {
            let row = row.map_err(|e| e.to_string())?;
            // Foundation repeats a name across releases; keep the first.
            if names.insert(row["name"].as_str().unwrap_or("").to_lowercase()) {
                found.push(row);
            }
        }
        if found.len() >= limit || (joiner == " " && prefix && !found.is_empty()) {
            break;
        }
    }
    found.truncate(limit);
    Ok(found)
}

pub fn by_id(db: &Connection, fdc_id: i64) -> Result<Option<Value>, String> {
    let mut statement = db
        .prepare_cached("SELECT fdc_id, dataset, name, category, nutrients, portions FROM catalog WHERE fdc_id = ?1")
        .map_err(|e| e.to_string())?;
    let mut rows = statement.query_map([fdc_id], row_to_item).map_err(|e| e.to_string())?;
    rows.next().transpose().map_err(|e| e.to_string())
}

/// `fdc:171284`, `171284` or a text query to one catalog item.
pub fn resolve(db: &Connection, text: &str) -> Result<Value, String> {
    let digits = text.trim().trim_start_matches("fdc:");
    if let Ok(id) = digits.parse::<i64>() {
        return by_id(db, id)?.ok_or_else(|| format!("no catalog food fdc:{id}"));
    }
    search(db, text, 1)?.into_iter().next().ok_or_else(|| format!("nothing in the USDA catalog matches {text:?}"))
}

/// `1 cup, chopped` to (1, "cup, chopped"); `1/2 cup` to (0.5, "cup").
pub fn split_amount(label: &str) -> (f64, String) {
    let label = label.trim();
    let (head, rest) = label.split_once(' ').unwrap_or((label, ""));
    let amount = if let Some((a, b)) = head.split_once('/') {
        a.parse::<f64>().ok().zip(b.parse::<f64>().ok()).filter(|(_, b)| *b != 0.0).map(|(a, b)| a / b)
    } else {
        head.parse::<f64>().ok()
    };
    match amount {
        Some(a) if a > 0.0 && !rest.is_empty() => (a, rest.trim().to_string()),
        _ => (1.0, label.to_string()),
    }
}

/// A catalog item as an unsaved Food: one serving is the first USDA portion, or 100 g.
pub fn to_food(item: &Value) -> Value {
    let mut portions: Vec<Value> = item["portions"].as_array().cloned().unwrap_or_default();
    let first = portions.iter().find(|p| !p["label"].as_str().unwrap_or("").to_lowercase().contains("not specified")).cloned();
    portions.push(json!({"label": "100 g", "grams": 100}));
    let serving = match &first {
        Some(p) => {
            let (amount, unit) = split_amount(p["label"].as_str().unwrap_or("serving"));
            json!({"amount": amount, "unit": unit, "grams": p["grams"]})
        }
        None => json!({"amount": 100, "unit": "g", "grams": 100}),
    };
    let grams = serving["grams"].as_f64().unwrap_or(100.0);
    json!({
        "id": null, "kind": "food", "name": item["name"], "brand": null, "barcode": null,
        "serving": serving, "portions": portions,
        "nutrients": nutrients::scale(&item["nutrients"], grams / 100.0),
        "components": [], "recipe_servings": null,
        "source": "usda", "source_ref": format!("fdc:{}", item["fdc_id"]),
        "category": item["category"], "dataset": item["dataset"], "favorite": false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn seeded() -> Connection {
        let db = db::memory();
        import(&db, &[
            json!({"fdc_id": 173944, "dataset": "sr_legacy", "name": "Bananas, raw", "category": "Fruits and Fruit Juices",
                   "nutrients": {"kcal": 89, "protein": 1.09, "potassium": 358}, "portions": [{"label": "1 medium (7\" to 7-7/8\" long)", "grams": 118}]}),
            json!({"fdc_id": 1, "dataset": "survey", "name": "Banana bread", "nutrients": {"kcal": 326}, "portions": [{"label": "1 slice", "grams": 60}]}),
            json!({"fdc_id": 2, "dataset": "survey", "name": "Pizza, cheese, regular crust", "nutrients": {"kcal": 266}, "portions": [{"label": "Quantity not specified", "grams": 107}]}),
        ]).unwrap();
        finish(&db, &json!([])).unwrap();
        db
    }

    #[test]
    fn search_and_resolve() {
        let db = seeded();
        assert_eq!(search(&db, "banana raw", 5).unwrap()[0]["fdc_id"], 173944);
        assert_eq!(search(&db, "pizzas", 5).unwrap()[0]["fdc_id"], 2);
        assert_eq!(resolve(&db, "fdc:1").unwrap()["name"], "Banana bread");
        assert_eq!(resolve(&db, "banana bread").unwrap()["fdc_id"], 1);
        assert!(resolve(&db, "zzzz").is_err());
        assert!(search(&db, "\"*", 5).unwrap().is_empty());
    }

    #[test]
    fn catalog_items_become_foods() {
        let db = seeded();
        let food = to_food(&by_id(&db, 173944).unwrap().unwrap());
        assert_eq!(food["source_ref"], "fdc:173944");
        assert_eq!(food["serving"]["grams"], 118);
        assert_eq!(food["serving"]["unit"], "medium (7\" to 7-7/8\" long)");
        assert_eq!(food["nutrients"]["kcal"], json!(105.02));
        let pizza = to_food(&by_id(&db, 2).unwrap().unwrap());
        assert_eq!(pizza["serving"], json!({"amount": 100, "unit": "g", "grams": 100}));
        assert_eq!(split_amount("1/2 cup"), (0.5, "cup".to_string()));
        assert_eq!(split_amount("serving"), (1.0, "serving".to_string()));
    }
}
