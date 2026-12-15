class_name Look
extends RefCounted
## Shared palette and player-facing names (see .state/game-jam/glossary.md).
## Protocol code uses server terms; everything a player reads goes through here.

const TILE := 32.0  # pixels per tile

const BG := Color("#04070d")
const FLOOR := Color("#0a1322")
const FLOOR_GRID := Color(0.22, 0.95, 1.0, 0.05)
const WALL := Color("#0d2233")
const WALL_EDGE := Color("#38f2ff")
const PIT := Color("#020205")
const PIT_EDGE := Color(1.0, 0.24, 0.94, 0.55)
const RAISED := Color("#132a44")
const RAMP := Color("#0f2038")
const DOORWAY := Color("#38f2ff")
const REGION_LABEL := Color(0.22, 0.95, 1.0, 0.22)
const SAFE_TINT := Color(0.3, 1.0, 0.6, 0.05)
# Circuit-board map (see map_view.gd)
const PCB := Color("#061419")               # solder mask substrate
const TRACE := Color(0.25, 0.95, 0.75, 0.16) # copper traces under mask
const TRACE_HOT := Color(0.35, 1.0, 0.85, 0.38)
const VIA := Color(0.95, 0.8, 0.35, 0.45)    # gold plated vias/pads
const CHIP := Color("#0b1a24")
const CHIP_TOP := Color("#10283a")
const PIN := Color(0.85, 0.78, 0.5, 0.55)
const SILK := Color(0.85, 1.0, 0.95, 0.30)   # silkscreen text

const YOU := Color("#38f2ff")
const PLAYER := Color("#7dffb0")
const SYSOP := Color("#ffe08a")
const MONSTER := Color("#ff3d6e")
const ELITE := Color("#ff9d2e")
const BOSS := Color("#ff2ef0")
const DANGER := Color(1.0, 0.15, 0.3, 0.22)
const DANGER_EDGE := Color(1.0, 0.25, 0.35, 0.9)
const BURN := Color(1.0, 0.55, 0.1, 0.25)
const PATH := Color(0.22, 0.95, 1.0, 0.45)
const TEXT := Color("#c8f6ff")
const TEXT_DIM := Color(0.78, 0.96, 1.0, 0.55)

const RARITY := {
	"normal": Color("#d6e2ea"),
	"magic": Color("#5aa8ff"),
	"rare": Color("#ffe066"),
	"unique": Color("#ff8a2e"),
}

const PLACE := {"hub": "THE COMMONS", "practice": "THE SIMULATION", "ranked": "THE DEEP STACK"}

const SKILL_NAME := {
	"attack": "Strike", "bolt": "Packet", "blast": "Burst",
	"cleave": "Sweep", "dash": "Jump", "mend": "Defrag",
}


static func px(v: Vector2) -> Vector2:
	return v * TILE


static func entity_pos(e: Dictionary) -> Vector2:
	return Vector2(float(e.get("x", 0)), float(e.get("y", 0)))


## Display name for an entity, in our vocabulary.
static func entity_label(e: Dictionary) -> String:
	var n := String(e.get("name", "?"))
	match e.get("kind"):
		"monster":
			var exe := n.to_lower().replace(" ", "_") + ".exe"
			match e.get("rank"):
				"elite": return "ROOTKIT " + exe
				"boss": return "KERNEL PANIC " + exe
			return exe
		"player":
			return "Sysop" if e.get("bot", false) else "Upload " + n
		"chest": return "Cache"
		"portal": return "Uplink" + (" (sealed)" if e.get("state") == "locked" else "")
		"key": return "Cert"
		"door": return "Firewall"
		"rune": return "Patch: " + n.trim_prefix("Rune of ")
		"shrine": return "Corrupted shrine" if e.get("shrineType") == "cursed" else n
		"item": return "Module: " + n
	return n


static func skill_name(id: String) -> String:
	return SKILL_NAME.get(id, id.capitalize())


## An edge tab with its label running down the middle (rotated a quarter
## turn): centred both ways so the glyphs stay inside the box.
static func draw_vtab(ci: CanvasItem, rect: Rect2, text: String, font: Font, size: int, col: Color) -> void:
	ci.draw_rect(rect, Color(0.02, 0.05, 0.09, 0.9))
	ci.draw_rect(rect, col * Color(1, 1, 1, 0.6), false, 1.5)
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var asc := font.get_ascent(size)
	var desc := font.get_descent(size)
	# Turned +90°: a glyph's "up" points right, so it spans x0-desc .. x0+asc.
	var x0 := rect.position.x + rect.size.x / 2.0 - (asc - desc) / 2.0
	var y0 := rect.position.y + maxf(4.0, (rect.size.y - w) / 2.0)
	ci.draw_set_transform(Vector2(x0, y0), PI / 2, Vector2.ONE)
	ci.draw_string(font, Vector2.ZERO, text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)
	ci.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
