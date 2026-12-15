# Upload

A Godot client for the game jam dungeon server, inspired by the ideas of *Pantheon*: you are an Upload, a mind scanned into the network, purging Corruptions layer by layer down the Deep Stack.

## Quick start

1. **Install Godot 4.7.**
   - Any OS: download it from godotengine.org.
   - macOS: `brew install --cask godot --appdir=~/Applications`.
   - Nix: `nix develop` (or `nix-shell`, or `direnv allow`) gives a shell with Godot 4.7, curl and python3.
2. **Clone the repo and add your settings.** Generate your own token on the jam server's account page, then:
   ```sh
   git clone https://github.com/amadd0x/upload-client.git && cd upload-client
   cp .env.example .env      # gitignored: never commit it
   ```
   Fill in both lines of `.env`:
   - `DUNGEON_TOKEN=` your token
   - `DUNGEON_URL=` the server's WebSocket address (`wss://…/`). There is no default address.

   Instead of using `.env`, you can `export DUNGEON_TOKEN=… DUNGEON_URL=…` in your shell. If the client finds no token, it shows a sign-in box. A token pasted there is saved under Godot's `user://`, outside the repo; the address must still come from `.env` or the environment.
3. **Import the project once:** `godot --headless --path . --import`. Godot builds its class cache here; skip it and the first launch fails with errors like `Identifier "Look" not declared`.
4. **Check the connection:** `godot --headless --path . -- --smoke` prints `[smoke] OK` and exits 0 once it has signed in and received the world.
5. **Play:** `godot --path .` (or open the folder in the Godot editor and press F5).

## Starting a run

You arrive in the Sandbox (the hub). The buttons along the top start a run:

- **ENTER SIMULATION:** practice mode. Nothing counts toward the leaderboard, so it's a safe place to learn the controls.
- **ENTER DEEP STACK:** the ranked Descent. Your depth goes on the leaderboard.
- **ENTER DEEP STACK AT N:** a new ranked run from your highest checkpoint. Checkpoints come every 5 layers, and this ends any paused run.
- **RETURN TO SANDBOX** leaves a run. **REBOOT [R]** respawns you after a crash (death).

**Let the autopilot play:**
- Press **Q** in game to turn it on. Any WASD key takes control back.
- To start with it on: `godot --path . -- --autopilot`.
- Options:
  - `--autopilot-mode=practice` plays the Simulation instead.
  - `--autopilot-depth=N` stops on reaching layer N.
  - `--autopilot-start=N` starts a new ranked run at checkpoint N.
- The autopilot sends only the actions the server offers, and never targets another player.

**One connection per token:** a second client using the same token kicks the first one off. If you run scripts or tests against the server while the game is open, wrap them in `tools/server-lock.sh` so they take turns, e.g. `tools/server-lock.sh godot --path . -- --autopilot`.

**Server-side errors and progress:** `tools/api.sh problems` and `tools/api.sh checks`. These read the token and address from `.env`.

Controls: WASD walk; click to walk or to act on what you click (attack, pick up, open, greet), hold to keep walking/attacking; 1–5 skills at the cursor; E Restore; X stop; Q autopilot (any WASD takes control back); I inventory; G greet; R reboot; Shift+click for corrupted shrines; mouse wheel zoom; F1 link log; F5–F8 Daemons; F9 reclaim the link.

## Docs

- Protocol: the organisers' spec. It is not in this repo; get it from the jam organisers and keep it in `docs/spec/` (gitignored).
- Agent rules and fair-play policy: `CLAUDE.md`
