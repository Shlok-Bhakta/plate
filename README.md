<img src="assets/icon.svg" width="64" height="64" alt="">

# Plate

Shlok's food tracker. An agent on crabcake does most of the logging, usually from a meal photo, through the `food` CLI. The iPhone app is the quick place to see today, type or scan something in, and look at trends. Both sync with one small Rust service on crabcake, and changes show up on the phone within about a second.

| Part | What it does |
|---|---|
| `server/` | `food`, one Rust binary. `food serve` runs as `personal-food.service` (user `health`): an encrypted SQLCipher DB at `/mnt/ssd/personal-health/food/food.db` with a TPM-sealed key, HTTP on 127.0.0.1:18792 exposed tailnet-only at `https://crabcake.taildb44.ts.net:8445`, and a Unix socket for the CLI. It also holds the USDA catalog (13.6k foods with micronutrients), runs Open Food Facts barcode lookups, and computes adaptive goals from Health data. |
| `app/` | **Plate**, a SwiftUI iOS 26 app (Liquid Glass) built with plain `swiftc` and delivered with Gala (`cd app && gala deliver --host local`). It works offline first, keeps an outbox, and uses a long-poll for live sync. Screens: Today, Add (search, one-tap recents, barcode, quick add), Trends, Nutrients, Library with recipes, and Settings with goals. It also syncs every Apple Health type to the separate health service on crabcake (`app/Sources/HealthSync`, merged in from the old Personal Health app, whose bundle id it took over). `-PlateDemo YES` runs it on fixture data. |
| `skill/food/` | The agent skill, installed at `crabcake:~/.agents/skills/food`. |
| `docs/` | `SPEC.md` (data model, API, sync, CLI, plus server notes), `DESIGN.md` (the visual spec) and `screens/` (simulator screenshots). |

## Common commands (on crabcake)

```sh
food today                                  # totals vs goals, entry ids, gaps
food log --catalog "banana raw" --grams 118 # USDA data scaled by grams
food log --json < items.json                # a whole meal at once
food goals | food goals plan cut | food goals set protein=170
food report --days 7
```

- **Updating the server:** rsync `server/` to `crabcake:~/Projects/food-tracker/server`, run `cargo build --release`, then `sudo ./deploy/install.sh` (safe to rerun).
- **Health refresh:** the user timer `personal-food-health.timer` pulls weight, active energy and steps from `health query` every 30 minutes and recomputes goals.
- **App token:** the token lives in the gitignored `app/Secrets.swift`, with a copy in `~/.config/plate/Secrets.swift` for Gala. To issue a new one, run `food rotate-token`, update both files, and redeliver.
- **Health token:** the health service's token lives in the gitignored `app/HealthSecrets.swift`, with a copy in `~/.config/plate/HealthSecrets.swift`. `crabcake:~/Projects/personal-health/app/rotate-token.sh` issues a new one and writes both; then redeliver Plate. Never deliver the old app from that folder.
