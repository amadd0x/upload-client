# Upload

A Godot client for the game jam dungeon server, inspired by the ideas of *Pantheon*: you are an Upload, a mind scanned into the network, purging Corruptions layer by layer down the Deep Stack.

## Setup

1. Install Godot 4.7: `brew install --cask godot --appdir=~/Applications`, or with Nix run `nix develop` (or `nix-shell`, or `direnv allow`) for a shell with Godot 4.7, curl and python3. The shell imports the project on first run.
2. Give the client your team token (pick one):
   - `cp .env.example .env` and fill in `DUNGEON_TOKEN` (gitignored), or
   - `export DUNGEON_TOKEN=...`, or
   - run the game and paste it in the sign-in box (saved under Godot's `user://`, outside the repo).
3. Set the server address in `DUNGEON_URL` the same way (`.env` or `export`); there is no default.
4. Run: `godot --path .` (or open the folder in the Godot editor and press F5).

Controls: WASD walk; click to walk or to act on what you click (attack, pick up, open, greet), hold to keep walking/attacking; 1–5 skills at the cursor; E Restore; X stop; Q autopilot (any WASD takes control back); I inventory; G greet; R reboot; Shift+click for corrupted shrines; mouse wheel zoom; F1 link log; F5–F8 Daemons; F9 reclaim the link.

Smoke test: `godot --headless --path . -- --smoke` exits 0 after signing in.

## Docs

- Protocol: the organisers' spec, kept locally in `docs/spec/` (not in this repo)
- Names: `.state/game-jam/glossary.md`
- Agent rules and fair-play policy: `CLAUDE.md`
