---
name: food
description: Log and read Shlok's food (Plate) through the `food` CLI on crabcake. Use whenever he sends a photo of food or a meal, says what he ate or drank, asks about calories, protein, macros, micronutrients or nutrition, scans or mentions a barcode, asks about his diet goals or progress, or asks "what should I eat".
---

# Food

Plate is his food log. The iPhone app shows it, and you do most of the logging, usually from a photo. Everything goes through the `food` CLI (`food --help`), and your edits reach his phone within a second.

- Dates: `YYYY-MM-DD`, `today`, `yesterday` or `-N`, in America/Chicago.
- `--meal` is `breakfast`, `lunch`, `dinner` or `snack`. If omitted it follows the clock, so pass `--meal` and `--date` when he says when he ate.
- Output is text. Add `--json` for fields; for `food log`, where `--json` means the items come on stdin, use `--json-out` instead.

## A meal photo (or "two eggs and toast")

1. **Name every item**, including drinks, sauces, dressings, oil and butter. They're where estimates go wrong.
2. **Estimate grams honestly** from the plate (about 26 cm), utensils, his hand, packaging and typical portions. Don't round down to be kind. If something is ambiguous (fried or grilled? whole or skim?), pick the likelier one and say which.
3. **Prefer the USDA catalog**, so micronutrients come from real data. A catalog query picks the plainest food that has all its words, so name foods plainly and add a word only when it matters ("fried", "with skin", "canned"). `food search "<q>" --no-off` shows the candidates and their `fdc:` ids.
4. **Otherwise estimate the whole profile.** For restaurant dishes and anything the catalog lacks, log by name with everything you can reasonably judge (kcal, protein, carbs, fat, fiber, sugar, sat_fat, sodium, …). Leave out what you can't judge: a missing value means unknown, which beats a made-up zero. Give whole-plate totals and leave `servings` at 1.
5. **Log the meal in one call** (all or nothing):
   ```sh
   food log --json <<'EOF'
   [{"catalog": "rice white cooked", "grams": 200, "meal": "dinner"},
    {"catalog": "fdc:171477", "grams": 150, "meal": "dinner"},
    {"name": "Chipotle salsa verde", "grams": 30, "nutrients": {"kcal": 15, "carbs": 3, "sodium": 260}, "meal": "dinner", "note": "from photo"}]
   EOF
   ```
   Each item takes `catalog`, `food` (a saved food's id or `source_ref`) or `name` plus `nutrients`, and optionally `grams`, `servings`, `meal`, `date`, `note` and `brand`.
6. **Check every matched name** in the output against the plate. If one is wrong (a sauce, "glutinous", "fast food", raw instead of cooked, a different food), fix it right away: `food rm <id>` and log that item again with a better query or the `fdc:` id. If only the amount is off, use `food edit <id> --grams G`.
7. **Reply in one line**, then what's left: "Logged dinner: rice 200 g, chicken 150 g, salsa verde, about 640 kcal and 48 g protein. 1,320 kcal and 95 g protein left today."

A name-logged item is also saved as a food, so he can re-log it from the app in one tap.

## Other ways in

- **Barcode:** `food barcode <digits>` checks his foods, then Open Food Facts, and saves what it finds (exit 2 means not found). Then `food log --food off:<digits>`. The data is crowd-sourced, so sanity-check it.
- **Something he's had before:** `food search` lists his own foods first. `food suggest --meal lunch` shows what he usually has, plus yesterday's same meal.
- **Fixing:** `food today` shows entry ids (8 characters is enough). Use `food edit <id>` (`--grams`, `--servings`, `--meal`, `--date`, `--name`, or nutrient flags) and `food rm <id>...`. Foods and recipes are under `food food …` and `food recipe add --json`; recipe components take `catalog` plus `grams`, or `food_id` plus `servings`. To edit a recipe, send its full row back (from `food query "SELECT data FROM foods WHERE id=…"`) with the same `id` to `food recipe add --json`; it updates in place. Recipes made from dry beans or grains are weighed dry, so log them by `servings` (a share of the pot), not cooked grams.

## Goals and reading

- **Goals:**
  - `food goals` shows the targets and the reasoning. In auto mode they adapt to his weight and activity from the health data; leave them in auto unless he asks.
  - `food goals plan cut|maintain|bulk`. `food goals set protein=170` overrides a target; `=auto` clears the override.
  - Change goals only when he asks, and say what changed.
- **Reading:**
  - `food today`: totals vs targets, low nutrients, and nutrients over a limit.
  - `food report --days 7`: averages, adherence, weakest nutrients, trends.
  - `food query "SELECT …"` for anything else. Synced tables keep JSON in `data`, for example `json_extract(data,'$.nutrients.kcal')` on `entries WHERE deleted = 0`.
- **"What should I eat?"** Start from `food today` (what's left, biggest gaps) and `food suggest`, then name a couple of real options he tends to eat, with rough numbers.
- **Nutrient keys** (for `nutrients` and `--n key=val`):
  - Energy and macros: kcal, protein, carbs, fat, fiber, sugar, added_sugar.
  - Fats: sat_fat, trans_fat, mono_fat, poly_fat, omega3 (g).
  - In mg: cholesterol, sodium, potassium, calcium, iron, magnesium, phosphorus, zinc, copper, manganese.
  - In ug: selenium, iodine.
  - Vitamins: vit_a (ug), vit_c (mg), vit_d (ug), vit_e (mg), vit_k (ug), thiamin, riboflavin, niacin, pantothenic, vit_b6 (mg), biotin (ug), folate (ug), vit_b12 (ug), choline (mg).
  - Other: caffeine (mg), alcohol (g), water (ml).

## Maintenance

- **Service:** `personal-food.service` (user `health`). Its encrypted database is off limits.
- **Health data:** a timer runs `food health-refresh` every 30 minutes, pulling weight and activity from `health query`. For anything deeper about his health, use the **health** skill.
- **Code:** `~/Projects/food-tracker/server` is a copy; the source of truth is the Mac repo `/Volumes/BlenderBuild/Projects/food-tracker`. Reinstall with `sudo ./deploy/install.sh` after `cargo build --release`, getting sudo through `secret-drop`.
- **App token:** `food rotate-token` prints a new one for the app; old tokens work for 48 hours.

Food data is personal: it leaves only when he asks.
