# Upload: dungeon game jam client

Godot 4.7 (GDScript) client for the game jam dungeon server. Diablo-like, skinned with original names inspired by the TV series *Pantheon* (uploaded minds, rogue code). Primary goal: meet all 22 checks (K-1..K-22) with zero errors and zero warnings; then milestones and polish.

## Source of truth

- `docs/spec/SPEC.md` is the protocol. If anything else disagrees, SPEC.md wins. `protocol.schema.json` and `examples.json` sit beside it. Read the relevant section before touching protocol code.
- `docs/game-jam-prompt.md` is the organisers' briefing for agents.
- The organisers' files (`docs/spec/`, `docs/game-jam-prompt.md`) and the server address stay out of the repo: they are gitignored and live only on disk; the address comes from `DUNGEON_URL`.
- `.state/game-jam/glossary.md` maps our player-facing names (Upload, Corruption, Uplink, Integrity...) to server terms. Use our names in UI text; use server terms in protocol code.

## Hard rules

- **Server owns every rule.** Never simulate damage, movement, cooldowns or paths. Send intents, render the latest snapshot. Interpolation/animation is presentation only.
- **Only offer what the server offers.** Gate every intent on entity `actions`, `you.actions`, or `you.skills[].usable`. Anything else earns a counted warning.
- **Never send unknown fields** (rejected as errors). Ignore unknown fields/types/events from the server.
- **All protocol traffic goes through `Net.send_intent()`**: it adds `requestId`, `seen`, rate limiting, ping, reconnect. Don't open other sockets except the `/replay` endpoint.
- **Token never in the repo, URLs or logs.** Loaded by `TokenStore` from `DUNGEON_TOKEN`, a gitignored `.env`, or `user://credentials.cfg`.
- **Clamp aim points to skill range client-side** (out-of-range points are rejected, not shortened).
- Godot's JSON parser returns every number as float. Cast with `int()` for ticks, seq, counts.

## Fair-play line ("cheating" policy)

Allowed: Daemons (client assists) that send normal intents from what the server already told us: auto-dodge via `you.danger[].exit`, auto-Restore below a threshold, auto-equip `upgrade: true`, auto-loot. Debug commands, but only in practice mode.
Not allowed: anything that affects other teams or stresses the server. No automated attacks on other players (manual PvP is an opt-in toggle, off by default), no running near the rate limit, no operator/admin endpoints, no fuzzing the server.

## Layout

- `scripts/net/net.gd` – autoload `Net`: socket, hello, ping, reconnect, send budget.
- `scripts/state/game_state.gd` – autoload `Game`: latest welcome/catalogue/room/tiles/inventory/snapshot; applies `reveal`; emits `game_event` per server event.
- `scripts/config/token_store.gd` – token lookup.
- `scripts/main.gd` – root: sign-in, World + HUD, link console overlay (F1), dev flags.
- `scripts/world/world.gd` – input to intents (click = entity's primary action or walk; hold to keep walking/attacking), camera. All gating lives here.
- `scripts/world/map_view.gd` – neon tile map; redraws on room/reveal only.
- `scripts/world/entity_view.gd` – entities, telegraphs (`windup`, `danger`, areas), path, hit numbers. Smoothing is presentation only.
- `scripts/ui/hud.gd` – bars, feed, place buttons (gated on `you.actions`), check count.
- `scripts/ui/look.gd` – palette + player-facing names. Route all display names through `Look`.
- `scripts/dev/autotest.gd` – scripted practice run of walk/stop/kill/loot through World's real click path.

## Run and verify

```sh
godot --path .                                   # editor/game (token via env, .env, or sign-in box)
godot --headless --path . -- --smoke             # exits 0 once signed in and the world arrived
godot --headless --path . -- --autotest          # practice-mode core loop; exits 0 on PASS
godot --path . -- --autotest --shot=/tmp/x.png   # same, windowed, saves a screenshot (don't touch the window)
tools/api.sh problems                            # server-side errors/warnings for our team (want: empty)
tools/api.sh checks                              # check progress
tools/api.sh trace seq=1234                      # one request, reply and what followed
```

Develop in practice mode (`enter_dungeon` mode `practice`); it has debug commands and nothing counts. Treat every entry in `tools/api.sh problems` as a bug.

## Features (parallel work streams)

Each stream owns one file under `scripts/features/`, mounted by `main.gd` with `world` and `hud` set: `skills.gd` (keys 1–5, aiming), `inventory_panel.gd` (I: bag/equipment), `daemons.gd` (assists). Keep edits to shared files (`world.gd`, `game_state.gd`, `look.gd`, `hud.gd`) small and additive.

Live-server runs must go through `tools/server-lock.sh` (one connection per token; parallel runs kick each other off). Scripted tests live in `scripts/dev/test_<name>.gd` and run with `-- --test=<name>`.
