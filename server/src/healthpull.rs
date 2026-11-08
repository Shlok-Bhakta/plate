//! `food health-refresh`, run as crabcake (the food service can't read health.db and must not):
//! reads Health through `health query`, following the health skill's rules (one source per day,
//! Watch first; local days from each sample's own offset; units as recorded), and pushes per-day
//! rows and a profile to the service, which recomputes the goals.

use crate::socket::call;
use crate::time;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};

const ACTIVE: &str = "HKQuantityTypeIdentifierActiveEnergyBurned";
const BASAL: &str = "HKQuantityTypeIdentifierBasalEnergyBurned";
const STEPS: &str = "HKQuantityTypeIdentifierStepCount";
const EXERCISE: &str = "HKQuantityTypeIdentifierAppleExerciseTime";
const WEIGHT: &str = "HKQuantityTypeIdentifierBodyMass";
const HEIGHT: &str = "HKQuantityTypeIdentifierHeight";
const LOCAL_DAY: &str = "date(start_at, substr(coalesce(tz, '-0600'), 1, 3) || ' hours')";

fn health_query(sql: &str) -> Result<Vec<Value>, String> {
    let binary = if std::path::Path::new("/usr/local/bin/health").exists() { "/usr/local/bin/health" } else { "health" };
    let output = std::process::Command::new(binary).arg("query").arg(sql).output().map_err(|e| format!("can't run health: {e}"))?;
    if !output.status.success() {
        return Err(format!("health query failed: {}", String::from_utf8_lossy(&output.stderr).trim()));
    }
    let rows: Value = serde_json::from_slice(&output.stdout).map_err(|e| format!("health query output: {e}"))?;
    Ok(rows.as_array().cloned().unwrap_or_default())
}

pub fn kg(value: f64, unit: &str) -> Option<f64> {
    Some(match unit {
        "kg" => value,
        "lb" | "lbs" => value * 0.453_592_37,
        "g" => value / 1000.0,
        "st" => value * 6.350_293_18,
        "oz" => value * 0.028_349_523,
        _ => return None,
    })
}

pub fn cm(value: f64, unit: &str) -> Option<f64> {
    Some(match unit {
        "cm" => value,
        "m" => value * 100.0,
        "ft" => value * 30.48,
        "in" => value * 2.54,
        "mm" => value / 10.0,
        _ => return None,
    })
}

fn kcal(value: f64, unit: &str) -> Option<f64> {
    match unit {
        "Cal" | "kcal" | "Kcal" => Some(value),
        "kJ" => Some(value / 4.184),
        "cal" => Some(value / 1000.0),
        _ => None,
    }
}

/// Lower is better: Shlok's Watch, any Watch, Shlok's iPhone, other apps. Other people's
/// devices ("Payal’s iPhone") are skipped.
pub fn source_rank(source: &str) -> Option<u8> {
    let owner = source.split(['’', '\'']).next().filter(|_| source.contains('’') || source.contains("'s "));
    if owner.is_some_and(|o| !o.starts_with("Shlok")) {
        return None;
    }
    Some(match source {
        s if s.contains("Apple Watch") && s.starts_with("Shlok") => 0,
        s if s.contains("Watch") => 1,
        s if s.contains("iPhone") => 2,
        _ => 3,
    })
}

/// One total per day: the best-ranked source's sum, never a sum across sources.
fn pick(rows: &[(String, String, f64)]) -> BTreeMap<String, f64> {
    let mut best: BTreeMap<String, (u8, f64)> = BTreeMap::new();
    for (day, source, value) in rows {
        let Some(rank) = source_rank(source) else { continue };
        let entry = best.entry(day.clone()).or_insert((u8::MAX, 0.0));
        if rank < entry.0 || (rank == entry.0 && *value > entry.1) {
            *entry = (rank, *value);
        }
    }
    best.into_iter().map(|(d, (_, v))| (d, v)).collect()
}

pub fn refresh() -> Result<Value, String> {
    let today = time::today();
    let from_day = time::add_days(&today, -400).unwrap_or_default();
    // A little before the first local day, since start_at is UTC.
    let from = format!("{}T00:00:00Z", time::add_days(&from_day, -1).unwrap_or_default());
    let mut profile = json!({});
    for row in health_query("SELECT key, value FROM profile")? {
        match (row["key"].as_str(), row["value"].as_str()) {
            (Some("HKCharacteristicTypeIdentifierDateOfBirth"), Some(v)) => profile["dob"] = json!(v.get(..10).unwrap_or(v)),
            (Some("HKCharacteristicTypeIdentifierBiologicalSex"), Some(v)) => {
                profile["sex"] = match v {
                    "HKBiologicalSexMale" => json!("male"),
                    "HKBiologicalSexFemale" => json!("female"),
                    _ => Value::Null,
                }
            }
            _ => {}
        }
    }
    let latest = |kind: &str| health_query(&format!(
        "SELECT value, unit, {LOCAL_DAY} AS day, source FROM samples WHERE type = '{kind}' AND value IS NOT NULL ORDER BY start_at DESC LIMIT 1"));
    if let Some(row) = latest(HEIGHT)?.first() {
        profile["height_cm"] = json!(row["value"].as_f64().and_then(|v| cm(v, row["unit"].as_str().unwrap_or(""))));
        profile["height_day"] = row["day"].clone();
    }
    if let Some(row) = latest(WEIGHT)?.first() {
        profile["weight_kg"] = json!(row["value"].as_f64().and_then(|v| kg(v, row["unit"].as_str().unwrap_or(""))).map(|k| (k * 100.0).round() / 100.0));
        profile["weight_day"] = row["day"].clone();
    }

    let mut days: BTreeMap<String, Value> = BTreeMap::new();
    // Weight: the day's last weighing, whichever app recorded it.
    for row in health_query(&format!(
        "SELECT {LOCAL_DAY} AS day, value, unit FROM samples WHERE type = '{WEIGHT}' AND start_at >= '{from}' AND value IS NOT NULL ORDER BY start_at"))? {
        let (Some(day), Some(v)) = (row["day"].as_str(), row["value"].as_f64()) else { continue };
        if let Some(k) = kg(v, row["unit"].as_str().unwrap_or("")) {
            days.entry(day.to_string()).or_insert_with(|| json!({"day": day}))["weight_kg"] = json!((k * 100.0).round() / 100.0);
        }
    }
    let sums = health_query(&format!(
        "SELECT {LOCAL_DAY} AS day, type, source, unit, sum(value) AS total FROM samples
         WHERE type IN ('{ACTIVE}', '{BASAL}', '{STEPS}', '{EXERCISE}') AND start_at >= '{from}' AND value IS NOT NULL
         GROUP BY 1, 2, 3, 4"))?;
    let mut by_type: HashMap<&str, Vec<(String, String, f64)>> = HashMap::new();
    let mut last_active_day = String::new();
    for row in &sums {
        let (Some(day), Some(kind), Some(total)) = (row["day"].as_str(), row["type"].as_str(), row["total"].as_f64()) else { continue };
        let unit = row["unit"].as_str().unwrap_or("");
        let value = match kind {
            ACTIVE | BASAL => kcal(total, unit),
            EXERCISE => (unit == "min").then_some(total),
            _ => Some(total),
        };
        let Some(value) = value else { continue };
        let source = row["source"].as_str().unwrap_or("").to_string();
        if kind == ACTIVE && source_rank(&source) == Some(0) && day > last_active_day.as_str() {
            last_active_day = day.to_string();
        }
        let key = match kind { ACTIVE => "active_kcal", BASAL => "basal_kcal", STEPS => "steps", _ => "exercise_min" };
        by_type.entry(key).or_default().push((day.to_string(), source, value));
    }
    for (key, rows) in by_type {
        for (day, value) in pick(&rows) {
            days.entry(day.clone()).or_insert_with(|| json!({"day": day}))[key] = json!((value * 10.0).round() / 10.0);
        }
    }
    // The newest day with Watch energy is usually cut off by the phone's daily sync.
    if !last_active_day.is_empty() {
        profile["active_through"] = json!(time::add_days(&last_active_day, -1));
    }
    let days: Vec<Value> = days.into_values().filter(|d| d["day"].as_str().is_some_and(|day| day >= from_day.as_str())).collect();
    let count = days.len();
    let reply = call(json!({"cmd": "health", "profile": profile, "days": days}))?;
    Ok(json!({"profile": profile, "days_sent": count, "days_written": reply["days_written"], "goals": reply["goals"]}))
}

pub fn summary(r: &Value) -> String {
    let p = &r["profile"];
    let g = &r["goals"];
    let weight = p["weight_kg"].as_f64().map(|w| format!("weight {w} kg on {}", p["weight_day"].as_str().unwrap_or("?"))).unwrap_or_else(|| "no weight in Health".into());
    let n = |v: &Value| v.as_f64().map(|x| format!("{}", x.round() as i64)).unwrap_or_else(|| "?".into());
    format!("health: {} days sent, {} changed · {weight} · goals {} kcal, {} g protein ({}, {})\n  {}",
            r["days_sent"], r["days_written"], n(&g["targets"]["kcal"]), n(&g["targets"]["protein"]),
            g["mode"].as_str().unwrap_or(""), g["plan"].as_str().unwrap_or(""), g["basis"]["note"].as_str().unwrap_or(""))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_source_per_day_watch_first() {
        let rows = vec![
            ("2026-11-06".to_string(), "Shlok’s Apple Watch".to_string(), 361.0),
            ("2026-11-06".to_string(), "GymKit".to_string(), 120.0),
            ("2026-11-06".to_string(), "Shlok’s iPhone".to_string(), 900.0),
            ("2026-11-05".to_string(), "Shlok’s iPhone".to_string(), 50.0),
            ("2026-11-04".to_string(), "Payal’s iPhone".to_string(), 7000.0),
        ];
        let picked = pick(&rows);
        assert_eq!(picked["2026-11-06"], 361.0);
        assert_eq!(picked["2026-11-05"], 50.0);
        assert!(!picked.contains_key("2026-11-04"));
        assert!((kg(256.0, "lb").unwrap() - 116.12).abs() < 0.01);
        assert!((cm(6.0833, "ft").unwrap() - 185.42).abs() < 0.01);
        assert_eq!(kcal(4184.0, "kJ"), Some(1000.0));
    }
}
