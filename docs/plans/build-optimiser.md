# Plan: Self-modification (build optimiser)

Status: model built and unit-tested offline (`scripts/features/build.gd`, `scripts/dev/test_build_offline.gd`); wired into the autopilot, Daemon EQUIP and the inventory panel (`scripts/features/build_live.gd`); NOT yet tested live (see "Progress"). Written 2026-12-10 when tokens ran low; written so a fresh session can execute it cold.

## Why

All 22 checks are met. Leaderboard ties break on deepest layer, then level, then fewest errors+warnings. Our clear speed is fine (first 3 layers in ~69 s; leaders 53-128 s). Our power is not: biggest hit **208** vs leaders **7,000-15,000**, level 14 vs ~33, layer 10 vs 34-39. (Hypothesis: the gap is build quality, not speed. Not verified; Phase 0 tests it.)

Today the autopilot only equips items the server flags `upgrade: true` (the server's single `power` figure) and never chooses Patches (augments); the server drops whichever Patch we picked up first into empty sockets. SPEC says damage, crit, tagged damage, cooldown recovery and area size multiply, "spreading across them beats stacking one", and that a client that understands builds can beat `power`.

## Goal

Choose gear and Patches by our own damage model instead of `power`, so the character kills faster and survives deeper. Out of scope: anything the server does not offer, other teams' data, PvP automation.

## Inputs we already have

- `catalogue` (in `Game.catalogue`): `skills`, `augments`, `affixes`, `itemBases`, `uniques`, `monsters`, `rules`. Affix table: SPEC section H (damage/attack_speed/move_speed/crit_chance/crit_multi/cooldown/area/leech + melee/projectile/area tagged damage; ranges and stacking `added`/`increased`).
- `you.stats` (final, authoritative), `you.skills[]` (range, cooldownTicks, manaCost, shape, augments after gear), `inventory.bag/equipment/augments/sockets`, item `lines`, `affixes`, `grants`, `upgrade`.
- Rules (SPEC G): added values summed, then `increased` summed and applied once, then `more` multipliers one after another. Ceilings: attack speed 3, move speed 10, cooldown recovery 250%, area 200%, crit chance 75%. Those four stats' affixes do not grow with item level. Item base/affix growth 9%/5% per item level.
- `socket` intent: `{skillId, slot, augmentId|null}`; sockets at level 3 and 8; 18 augments, 3-4 per skill; a `unique` item grants one more without a socket.

## Design

New module `scripts/features/build.gd` (pure functions, no network) plus thin hooks.

1. **Model** `score_loadout(equipment, sockets, level) -> float`: expected damage per second over the skills the autopilot actually uses (Strike, Packet, Burst, Sweep; Jump/Defrag as utility), from: weapon damage range x level (+5%/lvl) x (1 + increased damage) x skill multiplier x tag bonuses (melee/projectile/area) x crit (1 + chance x (multi-1)) x attack speed or cooldown recovery x area size (for multi-hit skills) x augment multipliers (Heavy +40/50%, Swift -40% cooldown, Wide +40% area, Chain, Whirl...). Add a survivability term (maxHealth, armour -> armour/(armour+100), leech) with a weight, and cap the four ceilinged stats.
2. **Equip decision** `best_equip(bag, equipment)`: for each slot, take the bag item that maximises `score_loadout` if it beats the equipped one by a margin (avoid churn); also evaluate swaps that free a ring/other slot. Use the model, not `upgrade`. Fall back to `upgrade` when the model is unsure (unknown affix id).
3. **Patch choice** `best_sockets(augments, level)`: for each skill with owned augments > sockets, pick the best subset by model; send `socket` only when it differs from `inventory.sockets` (gate on `socket` in `you.actions`; one request at a time, wait for the next `inventory`).
4. **Loot value** `item_value(item)`: replaces `_worth_room` and the "weakest item" ordering in `inventory_panel.weakest_item()` so a full bag ejects by modelled value, not rarity.
5. **Integration points** (small, additive): `autopilot._inventory_chores()` and `_worth_room()`; `daemons` EQUIP (disable its `upgrade` auto-equip while the optimiser is active, or have it call `build.best_equip`); `inventory_panel` shows the modelled gain next to UPGRADE.

## Phases (each independently shippable)

0. **Lab (Simulation only, nothing counts, throwaway character).** Script `scripts/dev/test_build_lab.gd`: `debug reset`, `set_level`, `give_augments`, `spawn_item` (base/rarity/level), `spawn_monster` as a damage dummy. Measure real hits from `damage` events with different loadouts and compare with the model; record the error per skill. Also answer: does `you.stats.power` rank loadouts the same as DPS? Exit criterion: model within ~15% of measured on 10+ loadouts, and a case where model and `power` disagree is confirmed in the lab. If the model never beats `power`, stop here and say so.
1. **Equip + loot** by model (items 2 and 4). Unit-test `score_loadout` with fixed inputs (GDScript test, no network).
2. **Patch selection** (item 3). Gets M-6 (socket a Patch) as a side effect.
3. **Survivability tuning** and weight calibration against real runs: look at deaths per layer in `tools/api.sh log` and adjust the survivability weight.
4. (Optional) show modelled DPS in the inventory panel.

## Verification

- Lab test pass rate and model error table kept in `docs/plans/build-optimiser-results.md`.
- `tools/api.sh problems` must stay empty of new entries (equip/socket only when offered and not in flight).
- Real-run metrics to compare before/after, from `tools/api.sh checks` and the leaderboard: `topHit`, level, `maxDepth`, deaths. Before: topHit 208, level 14, depth 10.

## Risks and mitigations

- Model wrong: Phase 0 gates everything; keep `upgrade` as fallback.
- Item churn causing `not_in_bag` warnings: one inventory request in flight (reuse `inventory_panel._send` busy logic), pause across room changes (see `Game.in_sync()`), 1 s settle after any `inventory` message.
- Spec drift: server updates change numbers; read affix/augment tables from `Game.catalogue` at runtime, not hard-coded, and re-diff `docs/spec/` (see git log for the last refresh).
- Practice debug commands only apply to the throwaway practice character; never send `debug` outside practice.

## Fair play

Computation only. Everything the optimiser does goes out as ordinary `equip`, `unequip`, `drop`, `socket` intents the server already offers. No other team's data, no extra connections, no rate pressure.

## Execution notes for a fresh session

Read `CLAUDE.md`, this file, SPEC sections G and H. Live tests need nobody else on the token: `tools/server-lock.sh godot --headless --path . -- --test=<name>` (token via `DUNGEON_TOKEN`; the token is in the user's `.env`/shell, not the repo). Autopilot: Q toggles, any WASD takes control. Keys: E Restore, X stop.

## Progress (2026-12-10)

Done without touching the live session (passive calibration from the server log):
- **Hit model verified exactly.** From 615 logged non-crit hits at level ~25 (blast 152, bolt 285, cleave 109, attack 69): every hit fell inside `damageMin..damageMax x skill.damageMultiplier x (1 + tagBonus/100) x augmentDamage` (100%). `you.stats.damageMin/Max` already include level and `increased` damage; do NOT apply them again. Skill multipliers are in `catalogue.skills[].damageMultiplier` (attack 1, bolt 1.2, blast 1.5, cleave 1.3).
- `Build` class: `dps`, `value` (dps x ehp^0.5), `with_item`, `best_equip` (3% minimum gain), `item_gain`, `best_sockets`. Offline test covers: dps scaling, crit, ceilings, a damage ring beating a server-flagged life ring, junk rejection, weapon swap, Heavy over Chain in a single socket.

Still unverified: multi-target factors (blast 1.8, cleave 1.5, Chain/Wide/Whirl) and the survivability exponent are guesses; the rotation/time-share DPS is a simplification; crit damage events were excluded from the fit (formula x critMultiplier assumed).

Next (needs the live connection, so do it when the player is not connected):
1. Wire in: `autopilot._inventory_chores()` -> `Build.best_equip` (use `Game.you().stats`, `you.skills`, `Game.catalogue.skills`, `Game.inventory`); `_worth_room` and `inventory_panel.weakest_item()` -> `Build.item_gain`; Daemons EQUIP -> same (or off while the optimiser is active); a `socket` step from `Build.best_sockets` (gate on `socket` in `you.actions`, one request in flight, wait for the next `inventory`).
2. Test in the Simulation with `debug spawn_item`/`give_augments`/`set_level`; then compare `topHit`, level and depth against the pre-optimiser numbers (topHit 208, level 14, layer 10 at the time of writing; the player's run has since reached level ~25).
3. Tune the guessed constants against logged real runs.

### Wired in (2026-12-10, offline only)
- `BuildLive` reads `Game` and calls `Build`; returns empty when stats/catalogue/inventory are missing so callers fall back to `upgrade`.
- Autopilot `_inventory_chores`: equips `best_equip` (each item at most once, 2 s apart), then sends `socket` changes from `best_sockets` (gated on `socket` in `you.actions`, each change at most once). `_worth_room` compares modelled gains.
- Daemon EQUIP: only the model's pick when the model is ready, otherwise `upgrade: true` as before.
- Inventory panel `weakest_item()`: ranks by modelled gain, rarity/level as tie-break.
- Patch choice ignores Jump/Defrag and only changes sockets for a >1% modelled gain, keeping kept augments in place.
- Verified: offline unit tests (12 pass), full game loads without script errors. NOT verified: live behaviour, warnings.

Live test to run when the player is offline: `tools/server-lock.sh godot --headless --path . -- --test=autopilot`, then a Simulation check with `debug give_augments` + `spawn_item`, then `tools/api.sh problems` must show nothing new.

## Round 2: cohesive build (2026-12-10, agreed with the user)

Decisions (all accepted as recommended):

1. **Unique Patches count.** `Build.regrant` adds a worn unique's `grants` augment to its skill (Stormcaller: bolt_chain, Blinkstep: dash_reset, Whirlwind: cleave_whirl) and never spends a socket on a granted one.
2. **Packet-first.** `SKILL_WEIGHT` counts Strike at 0.15 and Sweep at 0.35 of their damage; projectile and general damage dominate.
3. **Whole-set scoring.** `Build.best_set` tries every combination of worn + bag (about 15 ms); `best_equip` walks toward that set, `item_gain` is a Module's marginal value to the best set.
4. **Loot filter.** The autopilot picks up weapons (magic or better), uniques, and items whose `item_gain` is at least `MIN_GAIN`.
5. **Survival weight 0.4** (was 0.25).
6. **Calibration.** `tools/damage_report.py` compares model and logged hits per skill (read-only).
7. **Range fighting.** Packet at up to its range; between Packets step 2.5 tiles away from anything within 3; Strike/Sweep only when cornered, finishing, or without a line; Jump to escape (below 50% and crowded) or to reach standoff range.
8. **Blinkstep sockets.** With Momentum granted, Jump's sockets go to Strike and Long (falls out of 1 + the preferred list).
9. **Uniques kept.** Up to 2 uniques are protected from bag ejection.

Model fix found on the way: `increased` damage adds to the level bonus, so the real total is `damageMin / weapon base - 1` (about 287% at level 30), not the gear affixes alone (134%). The old model doubled the value of +damage% affixes, which is why crit and uniques lost every comparison.

Baseline report (before restart, 10.5 min, depth 27): per-hit ratio actual/model 1.01-1.05 for every skill; Burst hits 2.28 per cast (model raised from 1.8 to 2.3), Sweep 1.75. On the real inventory the new optimiser would swap in the Warded iron helm (+15.7%) and scores Stormcaller at +19.4% (the old model said about -6%).
