---
name: food
description: Log and read Shlok's food (Plate) through the `food` CLI on crabcake. Use whenever he sends a photo of food or a meal, says what he ate or drank, asks about calories, protein, macros, micronutrients or nutrition, scans or mentions a barcode, asks about his diet goals or progress, or asks "what should I eat".
---

# Food

Plate is Shlok's food log. The iPhone app shows it; you do most of the logging, usually from a photo. Everything goes through the `food` CLI, which talks to the `personal-food` service over `/run/personal-food/food.sock`. Your edits reach his phone within a second.

```sh
food today                      # totals vs goals, per meal, entry ids, micronutrient gaps
food log --catalog "banana raw" --grams 118
```

Text output is for reading; add `--json` when you need fields (for `food log`, where `--json` means the items come on stdin, that is `--json-out`). Dates are `YYYY-MM-DD`, `today`, `yesterday` or `-N`, in America/Chicago. `--meal` is `breakfast`, `lunch`, `dinner` or `snack`; if you leave it out it follows the clock (before 10:30 breakfast, before 15:00 lunch, before 21:00 dinner, then snack). If he says when he ate, pass `--meal` and `--date`.

## A meal photo

1. **Name every item** on the plate, including drinks, sauces, dressings, oil and butter. They're where estimates usually go wrong.
2. **Estimate grams honestly.** Use the plate (about 26 cm), utensils, his hand, the packaging and typical restaurant portions. Don't round down to be kind. If something is hidden or ambiguous (fried or grilled? whole milk or skim?), pick the likelier one and say which you picked.
3. **Prefer the USDA catalog**, so the vitamins and minerals come from real data. A catalog query matches the plainest food that has all its words ("chicken breast grilled" is "Chicken breast, grilled without sauce, skin not eaten"), so name the food plainly and add a word only when it matters: "fried", "with skin", "canned", "fast food". `food search "chicken breast roasted" --no-off` shows the candidates; log `--catalog <query or fdc:ID> --grams G`, using the `fdc:` id when the top match isn't the one you want.
4. **Otherwise, estimate the whole profile.** For restaurant dishes or anything the catalog lacks, log by name with your best estimate of everything you can reasonably judge, not just calories: `--kcal --protein --carbs --fat --fiber --sugar --sat_fat --sodium`, and more with `--n key=value`. Leave out what you can't judge; a missing key means unknown, which is better than a made-up zero. Nutrient flags are per serving and get multiplied by `--servings` (default 1), so for a whole plate give the totals and leave `--servings` alone. Add `--grams` for the eaten weight and `--note "from photo"`.
5. **Log the meal in one call:**
   ```sh
   food log --json <<'EOF'
   [{"catalog": "rice white cooked no added fat", "grams": 200, "meal": "dinner"},
    {"catalog": "fdc:171477", "grams": 150, "meal": "dinner"},
    {"name": "Chipotle salsa verde", "grams": 30, "nutrients": {"kcal": 15, "carbs": 3, "sodium": 260}, "meal": "dinner", "note": "from photo"}]
   EOF
   ```
   Items take `catalog`, `food` (a saved food's id or `source_ref`) or `name` plus `nutrients`, and optionally `grams`, `servings`, `meal`, `date`, `note`, `brand`. The batch is all or nothing. It prints one line per item, then the day:
   ```
   logged 3f9a1c2e  Rice, white, cooked, no added fat · 200 g · 260 kcal · 5.4 g protein (fdc:2708408, for "rice white cooked no added fat") to dinner
   ...
   2026-11-08: 1,180 / 2,500 kcal (1,320 left) · protein 85 / 180 g (95 to go)
   ```
   Add `--json-out` only if you need the full entries and day as JSON (it's long).
6. **Read every matched name** in those lines against what's on the plate. If one is wrong (a sauce, "glutinous", "fast food", "baby food", "canned", a different food, or a raw food for a cooked one), fix it straight away: `food rm <id>` and log that item again with a more specific query or the `fdc:` id from `food search`, or `food edit <id> --grams G` if only the amount is off. Don't leave a mismatch for him to find.
7. **Confirm in one line**, then what's left: "Logged dinner: rice 200 g, chicken 150 g, salsa verde, about 640 kcal and 48 g protein. 1,320 kcal and 95 g protein left today." The last line of `food log` has the day's totals and what's left.

A name-logged item is also saved as a food (`source_ref` `agent:<name>`), so he can log it again from the app in one tap. Logging the same name again updates that food to your latest estimate.

## Other ways in

- **Barcode** (he sends the number or a photo of it): `food barcode 0049000028911`. It checks his foods, then Open Food Facts, and saves what it finds; exit status 2 means not found. Then `food log --food off:0049000028911 --servings 1` (or `--grams`). Product data is crowd-sourced, so glance at it.
- **Something he has had before:** `food search "overnight oats"` lists his own foods first (`[mine id]`, favorites, then most logged). Log with `--food <id>`. `food suggest --meal lunch` shows what he usually has at this time and yesterday's same meal.
- **Text only** ("two eggs and toast"): same as a photo, minus the looking.

## Fixing things

- `food today` and `food entries --date D` show each entry's id (the first 8 characters are enough).
- `food edit <id> --grams 150` or `--servings 2` rescales the whole nutrient snapshot. `--meal`, `--date`, `--name` and `--note` change those; `--kcal N` and similar overwrite single values.
- `food rm <id>...` deletes. To redo a wrong match, delete it and log again.
- Foods: `food food list [--favorites]`, `food food fav <id> [--off]`, `food food rm <id>`, `food food add --json < food.json` (a Food: `name`, `brand`, `serving: {amount, unit, grams}`, `portions`, `nutrients` per serving).
- Recipes: `food recipe add --json` with `{"name", "recipe_servings", "components": [{"catalog": "oats rolled dry", "grams": 80}, {"food_id": "<id>", "servings": 1}]}`. The server works out per-serving nutrients.

## Goals

`food goals` shows the targets and how they were worked out. In auto mode (the default) they adapt to his Health data: Mifflin-St Jeor BMR from his latest weight and height and his age, plus his 14-day average active energy, adjusted by the plan (`cut` is TDEE minus 20%, `bulk` plus 10%). Protein is 1.8 g/kg (2.0 on a cut), fat 30% of kcal, carbs the rest, fiber 14 g per 1,000 kcal, and micronutrients follow the adult RDAs for his sex and age. Sodium, saturated fat, added sugar and cholesterol are ceilings.

- `food goals plan cut|maintain|bulk`
- `food goals set protein=180 kcal=2400` overrides (they always win); `food goals set protein=auto` clears one. `water_ml=` sets the water target.
- `food goals manual` freezes the targets; `food goals auto` goes back to adapting. Leave it in auto unless he asks.

Change goals only when he asks, and say what changed.

## Reading it

- `food today [--date D]`: totals against targets, per meal, the nutrients that are low so far, those over a limit, and those no entry reports yet (unknown, not zero).
- `food report --days 7` (or 30): averages over finished days, how many days were near the kcal target and hit protein, the weakest micronutrients, kcal and protein trends, weight and active energy.
- `food query "SELECT ..."` for anything else, read-only. Synced tables (`foods`, `entries`, `goals`, `health_days`) keep JSON in `data`: `SELECT json_extract(data, '$.name'), json_extract(data, '$.nutrients.kcal') FROM entries WHERE deleted = 0 AND day = '2026-11-08'`. The USDA catalog is `catalog` (per 100 g) with full-text search in `catalog_fts`.
- **Nutrient keys:** kcal, protein, carbs, fat, fiber, sugar, added_sugar, sat_fat, trans_fat, mono_fat, poly_fat, omega3 (g), cholesterol, sodium, potassium, calcium, iron, magnesium, phosphorus, zinc, copper, manganese (mg), selenium, iodine (ug), vit_a (ug RAE), vit_c (mg), vit_d (ug), vit_e (mg), vit_k (ug), thiamin, riboflavin, niacin, pantothenic, vit_b6 (mg), biotin (ug), folate (ug DFE), vit_b12 (ug), choline, caffeine (mg), alcohol (g), water (ml).
- "What should I eat?": start from `food today` (kcal and protein left, the biggest gaps) and `food suggest`, then name a couple of real options he tends to eat, with rough numbers.

## Health context

`food health-refresh` (the user timer `personal-food-health.timer` runs it every 30 minutes) reads weight, height, date of birth, sex, active and basal energy, steps and exercise through `health query`, one source per day, and pushes them as `health_days` before recomputing the goals. The food service can't read health.db. For anything deeper about his health, use the **health** skill.

## Where things are

- Service `personal-food.service` (user `health`), SQLCipher database `/mnt/ssd/personal-health/food/food.db`, key sealed to the TPM at `/etc/credstore.encrypted/personal-food-key.cred`. You can't read the file, and shouldn't try.
- The app syncs with `https://crabcake.taildb44.ts.net:8445` (tailnet only, bearer token). `food rotate-token` prints a new token; old ones work for 48 more hours.
- Code: `~/Projects/food-tracker/server` (a copy; the source of truth is the Mac repo). Reinstall with `sudo ./deploy/install.sh` after `cargo build --release`; get sudo from Shlok through the secret-drop skill. `food seed-usda` reloads the USDA catalog and is safe to rerun.

**Food data is personal.** Don't put it in email, messages, public files or print jobs unless he asks.
