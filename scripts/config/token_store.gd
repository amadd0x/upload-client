class_name TokenStore
extends RefCounted
## Finds the game token without it ever touching the repo or the logs.
## Lookup order: DUNGEON_TOKEN env var, then a gitignored .env in the project
## folder, then the token saved by the in-game sign-in screen (user://).
## The server address has no default: set DUNGEON_URL in the environment or .env.

const SAVE_PATH := "user://credentials.cfg"


static func load_token() -> String:
	var tok := OS.get_environment("DUNGEON_TOKEN").strip_edges()
	if tok != "":
		return tok
	tok = String(_read_dotenv().get("DUNGEON_TOKEN", "")).strip_edges()
	if tok != "":
		return tok
	var cfg := ConfigFile.new()
	if cfg.load(SAVE_PATH) == OK:
		return String(cfg.get_value("auth", "token", "")).strip_edges()
	return ""


static func load_url() -> String:
	var url := OS.get_environment("DUNGEON_URL").strip_edges()
	if url == "":
		url = String(_read_dotenv().get("DUNGEON_URL", "")).strip_edges()
	return url


static func save_token(tok: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	cfg.set_value("auth", "token", tok.strip_edges())
	cfg.save(SAVE_PATH)


static func clear_saved_token() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SAVE_PATH) == OK:
		cfg.erase_section_key("auth", "token")
		cfg.save(SAVE_PATH)


## Minimal KEY=VALUE parser for the project-root .env (dev convenience only;
## exported builds have no .env and fall through to the sign-in screen).
static func _read_dotenv() -> Dictionary:
	var out := {}
	var path := ProjectSettings.globalize_path("res://.env")
	if not FileAccess.file_exists(path):
		return out
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return out
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line == "" or line.begins_with("#") or not line.contains("="):
			continue
		var k := line.get_slice("=", 0).strip_edges()
		var v := line.substr(line.find("=") + 1).strip_edges().trim_prefix("\"").trim_suffix("\"")
		out[k] = v
	return out
