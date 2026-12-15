extends Node
## Inventory feature: the Module panel (I), equip/unequip/drop, and full-bag
## handling. Mounted by main.gd with `world` and `hud` set before _ready().
##
## Rules this file keeps:
## - Every intent is gated on the server's offer (`equip`/`unequip`/`drop` in
##   `you.actions`, `pick_up` on the entity) and on what `inventory` says
##   (item in bag, slot filled, bag space). No guessing, no doomed requests.
## - No optimistic UI: after sending we wait for the next `inventory` (or a
##   reject) before allowing another inventory intent, and the panel only ever
##   draws `Game.inventory`.
## - Full bag: clicking a Module on the ground never sends a `pick_up` that
##   would bounce with `bag_full`. Instead we offer "make room": drop the
##   weakest Module, wait for the server to confirm the space, then pick up.

const SLOTS := ["weapon", "head", "body", "feet", "ring"]
const SLOT_NAME := {
	"weapon": "EXPLOIT", "head": "CROWN", "body": "SHELL", "feet": "DRIVE", "ring": "LOOP",
}
const SLOT_HINT := {
	"weapon": "weapon", "head": "head", "body": "body", "feet": "feet", "ring": "ring",
}
const RARITY_RANK := {"normal": 0, "magic": 1, "rare": 2, "unique": 3}
const BUSY_TIMEOUT_S := 3.0        # give up waiting for an inventory reply
const MAKE_ROOM_TIMEOUT_S := 5.0   # drop -> space -> pick_up must finish in this
const OFFER_TIMEOUT_S := 8.0       # a full-bag offer lapses after this
const UPGRADE_COL := Color("#7dffb0")
const PANEL_BG := Color(0.02, 0.04, 0.08, 0.93)

var world: Node2D
var hud: CanvasLayer

var _layer: CanvasLayer
var _panel: PanelContainer
var _header: Label
var _equip_box: VBoxContainer
var _bag_grid: GridContainer
var _bag_title: Label
var _extras: RichTextLabel
var _tip: PanelContainer         # floating details beside the cursor
var _tip_text: RichTextLabel
var _tip_id := ""                 # item id the tooltip shows
var _offer_bar: PanelContainer
var _offer_label: Label
var _offer_btn: Button

## requestId we are waiting on (inventory intent), and how long we've waited.
var _busy_req := ""
var _busy_t := 0.0
## Full-bag offer: the ground item entity the player wanted.
var _offer_target := ""
var _offer_t := 0.0
## Make-room job: {"target": entity id, "drop": item id, "stage": "dropping"|"picking", "t": s}
var _job := {}
var _prev_inv := {}
var _was_full := false


func _ready() -> void:
	_build()
	Game.inventory_changed.connect(_on_inventory)
	Game.game_event.connect(_on_event)
	Net.request_rejected.connect(_on_reject)
	if world and "item_click_guard" in world:
		world.item_click_guard = guard_item_click


# ---------------------------------------------------------------- queries

func is_open() -> bool:
	return _layer.visible


func bag() -> Array:
	return Game.inventory.get("bag", [])


func capacity() -> int:
	return int(Game.inventory.get("capacity", 12))


func bag_full() -> bool:
	return not Game.inventory.is_empty() and bag().size() >= capacity()


func equipped(slot: String) -> Variant:
	return Game.inventory.get("equipment", {}).get(slot)


func bag_item(item_id: String) -> Dictionary:
	for it in bag():
		if String(it.get("id")) == item_id:
			return it
	return {}


func is_busy() -> bool:
	return _busy_req != "" or not _job.is_empty()


func has_offer() -> bool:
	return _offer_target != ""


## The Module we'd give up to make room: never an upgrade if avoidable, then
## lowest rarity, lowest level, lowest tier.
func weakest_item() -> Dictionary:
	var best := {}
	for it in bag():
		if best.is_empty() or _weaker(it, best):
			best = it
	return best


func _weaker(a: Dictionary, b: Dictionary) -> bool:
	# Keep up to 2 uniques for combination scoring (their Patches only count in sets).
	var ua: bool = a.get("rarity") == "unique"
	var ub: bool = b.get("rarity") == "unique"
	if ua != ub and unique_count() <= 2:
		return ub
	var ga := BuildLive.item_gain(a)
	var gb := BuildLive.item_gain(b)
	if ga >= 0.0 and gb >= 0.0 and absf(ga - gb) > 0.005:
		return ga < gb
	var ka := [int(bool(a.get("upgrade", false))), int(RARITY_RANK.get(a.get("rarity"), 0)), int(a.get("level", 0)), int(a.get("itemLevel", 0))]
	var kb := [int(bool(b.get("upgrade", false))), int(RARITY_RANK.get(b.get("rarity"), 0)), int(b.get("level", 0)), int(b.get("itemLevel", 0))]
	for i in ka.size():
		if ka[i] != kb[i]:
			return ka[i] < kb[i]
	return false


func unique_count() -> int:
	var n := 0
	for it in Game.inventory.get("bag", []):
		if it.get("rarity") == "unique":
			n += 1
	return n


# ---------------------------------------------------------------- actions

func toggle() -> void:
	_layer.visible = not _layer.visible
	if _layer.visible:
		_refresh()
	else:
		_hide_tip()


## Left-click on a bag Module.
func equip_item(item_id: String) -> bool:
	if bag_item(item_id).is_empty():
		return _deny("That Module isn't in your bag any more.")
	return _send("equip", {"itemId": item_id})


## Right-click on a bag Module.
func drop_item(item_id: String) -> bool:
	if bag_item(item_id).is_empty():
		return _deny("That Module isn't in your bag any more.")
	return _send("drop", {"itemId": item_id})


## Click on an equipped Module.
func unequip_slot(slot: String) -> bool:
	if equipped(slot) == null:
		return _deny("Nothing mounted in %s." % SLOT_NAME.get(slot, slot))
	if bag_full():
		return _deny("Bag full (%d/%d): eject a Module before unmounting." % [bag().size(), capacity()])
	return _send("unequip", {"slot": slot})


## World's item-click hook. Returns true if we handled the click (full bag),
## so World must not send `pick_up` or walk.
func guard_item_click(e: Dictionary) -> bool:
	if not bag_full():
		return false
	var id := String(e.get("id", ""))
	if is_busy():
		_notice("Making room… hold on.", Look.TEXT_DIM)
		return true
	if _offer_target == id:
		# Second click on the same Module confirms the offer.
		make_room_and_pick_up(id)
		return true
	var w := weakest_item()
	if w.is_empty():
		return true
	_offer_target = id
	_offer_t = 0.0
	var want := String(e.get("item", {}).get("name", e.get("name", "Module")))
	_offer_label.text = "BAG FULL %d/%d · take %s? Eject %s%s to make room." % [
		bag().size(), capacity(), want, w.get("name", "?"), " (upgrade!)" if w.get("upgrade", false) else ""]
	_offer_bar.visible = true
	_notice("Bag full: can't take %s. Click it again or MAKE ROOM to eject %s." % [want, w.get("name", "?")], Look.ELITE)
	return true


## One click: drop the weakest Module, wait for the server to free the space,
## then pick up the target. Returns false if it could not start.
func make_room_and_pick_up(target_id: String) -> bool:
	_clear_offer()
	var e := Game.entity(target_id)
	if e.is_empty():
		return _deny("That Module is gone.")
	if not bag_full():
		# Space already: plain pick-up if offered.
		if "pick_up" in e.get("actions", []):
			Net.send_intent("pick_up", {"targetId": target_id})
			return true
		return _deny("Can't take that Module right now.")
	var w := weakest_item()
	if w.is_empty() or not _send("drop", {"itemId": String(w["id"])}):
		return false
	_job = {"target": target_id, "drop": String(w["id"]), "stage": "dropping", "t": 0.0}
	_notice("Ejecting %s to make room…" % w.get("name", "?"), Look.TEXT_DIM)
	return true


func _send(type: String, fields: Dictionary) -> bool:
	if is_busy():
		return _deny("Waiting for the server…")
	if not Game.can(type):
		var why := "Crashed: reboot first." if Game.you().get("state") == "dead" else "Can't %s right now." % type
		return _deny(why)
	_busy_req = Net.send_intent(type, fields)
	_busy_t = 0.0
	return true


func _deny(text: String) -> bool:
	_notice(text, Look.TEXT_DIM)
	return false


func _notice(text: String, col: Color) -> void:
	if hud and hud.has_method("push_line"):
		hud.push_line(text, col)
	else:
		print("[inventory] ", text)


func _clear_offer() -> void:
	_offer_target = ""
	_offer_bar.visible = false


# ---------------------------------------------------------------- loop

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and (event as InputEventKey).keycode == KEY_I:
		toggle()
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if _tip.visible:
		_place_tip()
	if _busy_req != "":
		_busy_t += delta
		if _busy_t > BUSY_TIMEOUT_S:
			_busy_req = ""
	if _offer_target != "":
		_offer_t += delta
		if _offer_t > OFFER_TIMEOUT_S or Game.entity(_offer_target).is_empty() or not bag_full():
			_clear_offer()
	if _job.is_empty():
		return
	_job["t"] = float(_job["t"]) + delta
	var target := Game.entity(String(_job["target"]))
	if float(_job["t"]) > MAKE_ROOM_TIMEOUT_S:
		_notice("Couldn't make room in time.", Look.TEXT_DIM)
		_job = {}
	elif target.is_empty():
		_notice("The Module you wanted is gone.", Look.TEXT_DIM)
		_job = {}
	elif _job["stage"] == "picking" and _busy_req == "" and not bag_full():
		# Space is confirmed by the server's inventory; pick up only when offered.
		if "pick_up" in target.get("actions", []):
			Net.send_intent("pick_up", {"targetId": String(_job["target"])})
			_job = {}


func _on_inventory(inv: Dictionary) -> void:
	_busy_req = ""
	if not _job.is_empty() and _job["stage"] == "dropping":
		var gone := true
		for it in inv.get("bag", []):
			if String(it.get("id")) == String(_job["drop"]):
				gone = false
		if gone:
			_job["stage"] = "picking"
	_announce(_prev_inv, inv)
	_prev_inv = inv.duplicate(true)
	var full := bag_full()
	if full and not _was_full:
		_notice("Bag full (%d/%d). Eject a Module (right-click in I) to make room." % [bag().size(), capacity()], Look.ELITE)
	_was_full = full
	if is_open():
		_refresh()


func _on_reject(msg: Dictionary, req: Dictionary) -> void:
	if String(req.get("requestId", "")) == _busy_req and _busy_req != "":
		_busy_req = ""
		if not _job.is_empty():
			_job = {}


## Feed lines for what changed between two inventories, in our names.
func _announce(old: Dictionary, new: Dictionary) -> void:
	if old.is_empty():
		return
	var old_bag := {}
	for it in old.get("bag", []):
		old_bag[String(it["id"])] = it
	var new_bag := {}
	for it in new.get("bag", []):
		new_bag[String(it["id"])] = it
	var oe: Dictionary = old.get("equipment", {})
	var ne: Dictionary = new.get("equipment", {})
	var lines := []
	var now_worn := {}
	for slot in SLOTS:
		var a = oe.get(slot)
		var b = ne.get(slot)
		var aid := String(a["id"]) if a is Dictionary else ""
		var bid := String(b["id"]) if b is Dictionary else ""
		if bid != "":
			now_worn[bid] = true
		if aid == bid:
			continue
		if bid != "" and old_bag.has(bid):
			var up: bool = old_bag[bid].get("upgrade", false)
			lines.append(["Mounted %s in %s%s" % [b.get("name"), SLOT_NAME[slot], " · power up" if up else ""], _rarity_col(b)])
		elif bid == "" and aid != "" and new_bag.has(aid):
			lines.append(["Unmounted %s to the bag." % a.get("name"), Look.TEXT])
	var vanished := 0
	for id in old_bag:
		if not new_bag.has(id) and not now_worn.has(id):
			vanished += 1
	if vanished <= 2:
		for id in old_bag:
			if not new_bag.has(id) and not now_worn.has(id):
				lines.append(["Ejected %s." % old_bag[id].get("name"), Look.TEXT_DIM])
	if lines.size() > 6:
		return  # wholesale change (new run / reset): not news
	for l in lines:
		_notice(l[0], l[1])


func _on_event(ev: Dictionary) -> void:
	if ev.get("type") == "item_dropped":
		var me := str(Game.you().get("id", ""))
		var item = ev.get("item")
		if not item is Dictionary:
			return
		if str(ev.get("sourceId")) != me and str(item.get("rarity", "normal")) in ["rare", "unique"]:
			_notice("%s Module leaked: %s" % [str(item.get("rarity")).to_upper(), item.get("name", "?")], _rarity_col(item))


# ---------------------------------------------------------------- drawing

func _rarity_col(it: Dictionary) -> Color:
	return Look.RARITY.get(String(it.get("rarity", "normal")), Look.TEXT)


func _refresh() -> void:
	var inv := Game.inventory
	var b := bag()
	_header.text = "MODULES  ·  BAG %d/%d%s  ·  RESTORE %d/%d  ·  CERTS %d" % [
		b.size(), capacity(), " FULL" if bag_full() else "",
		int(inv.get("potions", 0)), int(inv.get("maxPotions", 0)), int(inv.get("keys", 0))]
	_header.add_theme_color_override("font_color", Look.ELITE if bag_full() else Look.YOU)

	for c in _equip_box.get_children():
		c.queue_free()
	for slot in SLOTS:
		var it = equipped(slot)
		var cell := _cell(it if it is Dictionary else {}, SLOT_NAME[slot] + "  · " + SLOT_HINT[slot])
		if it is Dictionary:
			cell.gui_input.connect(func(ev): _on_cell_input(ev, "equip", slot, it))
			cell.mouse_entered.connect(func(): _show_details(it, "Mounted. Click: unmount to bag.", false))
			cell.mouse_exited.connect(_hide_tip)
		_equip_box.add_child(cell)

	for c in _bag_grid.get_children():
		c.queue_free()
	_bag_title.text = "BAG  %d/%d" % [b.size(), capacity()]
	for it in b:
		var cell := _cell(it, "")
		cell.gui_input.connect(func(ev): _on_cell_input(ev, "bag", "", it))
		cell.mouse_entered.connect(func(): _show_details(it, "Left-click: mount · Right-click: eject", true))
		cell.mouse_exited.connect(_hide_tip)
		_bag_grid.add_child(cell)
	for i in maxi(0, capacity() - b.size()):
		_bag_grid.add_child(_cell({}, "empty"))

	_extras.text = _extras_text(inv)
	if _tip.visible and _find_item(_tip_id).is_empty():
		_hide_tip()


func _extras_text(inv: Dictionary) -> String:
	var names := {}
	for a in Game.catalogue.get("augments", []):
		names[String(a.get("id"))] = a
	var owned: Array = inv.get("augments", [])
	var s := "[color=#%s]PATCHES[/color]  " % Look.SYSOP.to_html(false)
	if owned.is_empty():
		s += "[color=#%s]none yet[/color]" % Look.TEXT_DIM.to_html(false)
	else:
		var parts := []
		for id in owned:
			var a: Dictionary = names.get(String(id), {})
			parts.append("%s (%s)" % [a.get("name", id), Look.skill_name(String(a.get("skillId", "")))])
		s += ", ".join(parts)
	var sockets: Dictionary = inv.get("sockets", {})
	if not sockets.is_empty():
		var parts := []
		for skill_id in sockets:
			var cells := []
			for v in sockets[skill_id]:
				cells.append("—" if v == null else String(names.get(String(v), {}).get("name", v)))
			parts.append("%s: %s" % [Look.skill_name(String(skill_id)), " / ".join(cells)])
		s += "\n[color=#%s]SOCKETS[/color]  %s" % [Look.SYSOP.to_html(false), "   ".join(parts)]
	return s


func _item_text(it: Dictionary) -> String:
	var col := _rarity_col(it).to_html(false)
	var s := "[color=#%s][b]%s[/b][/color]\n[color=#%s]%s · L%d · tier %d · %s[/color]\n" % [
		col, String(it.get("name", "?")).replace("[", "[lb]"), Look.TEXT_DIM.to_html(false),
		String(it.get("rarity", "")).to_upper(), int(it.get("level", 0)),
		int(it.get("itemLevel", 0)), SLOT_NAME.get(String(it.get("slot", "")), "")]
	for l in it.get("lines", []):
		s += "  %s\n" % String(l).replace("[", "[lb]")
	if it.get("grants") != null and String(it.get("grants", "")) != "":
		var g := String(it["grants"])
		for a in Game.catalogue.get("augments", []):
			if a.get("id") == g:
				g = "%s: %s" % [a.get("name", g), a.get("description", "")]
		s += "[color=#%s]  Grants Patch %s[/color]\n" % [Look.RARITY["unique"].to_html(false), g.replace("[", "[lb]")]
	return s


## Tooltip for a hovered Module: every line, the build optimiser's verdict and,
## for a bag item, what is mounted in that slot now.
func _show_details(it: Dictionary, hint: String, in_bag: bool) -> void:
	var s := _item_text(it)
	if it.get("upgrade", false):
		s += "[color=#%s]Server: UPGRADE (raises your power)[/color]\n" % UPGRADE_COL.to_html(false)
	if in_bag:
		var gain := BuildLive.item_gain(it)
		if gain > 0.0:
			var gcol := UPGRADE_COL if gain >= Build.MIN_GAIN else Look.TEXT_DIM
			s += "[color=#%s]Optimiser: %s[/color]\n" % [gcol.to_html(false),
				"%+.0f%% to your best loadout" % ((gain - 1.0) * 100.0) if gain >= 1.005 else "no gain over your best loadout"]
		var worn = equipped(String(it.get("slot", "")))
		s += "\n[color=#%s]MOUNTED NOW[/color]\n" % Look.SYSOP.to_html(false)
		s += _item_text(worn) if worn is Dictionary else "[color=#%s]  — empty slot —[/color]\n" % Look.TEXT_DIM.to_html(false)
	s += "\n[color=#%s]%s[/color]" % [Look.TEXT_DIM.to_html(false), hint]
	_tip_id = str(it.get("id", ""))
	_tip_text.text = s
	_tip.visible = true
	_tip.reset_size()
	_place_tip()


func _hide_tip() -> void:
	_tip.visible = false
	_tip_id = ""


## Beside the cursor, flipped and clamped so it never leaves the screen.
func _place_tip() -> void:
	var vp := get_viewport().get_visible_rect().size
	var m := get_viewport().get_mouse_position()
	var sz := _tip.get_combined_minimum_size()
	_tip.size = sz
	var pos := m + Vector2(18, 18)
	if pos.x + sz.x > vp.x - 8:
		pos.x = m.x - sz.x - 18
	if pos.y + sz.y > vp.y - 8:
		pos.y = vp.y - 8 - sz.y
	_tip.position = Vector2(maxf(8.0, pos.x), maxf(8.0, pos.y))


func _find_item(id: String) -> Dictionary:
	if id == "":
		return {}
	for it in bag():
		if str(it.get("id")) == id:
			return it
	for slot in SLOTS:
		var it = equipped(slot)
		if it is Dictionary and str(it.get("id")) == id:
			return it
	return {}


func _on_cell_input(ev: InputEvent, where: String, slot: String, it: Dictionary) -> void:
	if not (ev is InputEventMouseButton and ev.pressed):
		return
	var mb := ev as InputEventMouseButton
	if where == "equip" and mb.button_index == MOUSE_BUTTON_LEFT:
		unequip_slot(slot)
	elif where == "bag" and mb.button_index == MOUSE_BUTTON_LEFT:
		equip_item(String(it["id"]))
	elif where == "bag" and mb.button_index == MOUSE_BUTTON_RIGHT:
		drop_item(String(it["id"]))
	else:
		return
	get_viewport().set_input_as_handled()


func _cell(it: Dictionary, caption: String) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.08, 0.14, 0.95) if not it.is_empty() else Color(0.03, 0.05, 0.09, 0.6)
	var border := _rarity_col(it) if not it.is_empty() else Color(Look.YOU, 0.15)
	if it.get("upgrade", false):
		border = UPGRADE_COL
	sb.border_color = border
	sb.set_border_width_all(2 if it.get("upgrade", false) else 1)
	sb.set_corner_radius_all(3)
	sb.content_margin_left = 6; sb.content_margin_right = 6
	sb.content_margin_top = 4; sb.content_margin_bottom = 4
	p.add_theme_stylebox_override("panel", sb)
	p.custom_minimum_size = Vector2(150, 54)
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 0)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_child(v)
	if caption != "":
		v.add_child(_lbl(caption, 10, Look.TEXT_DIM))
	if it.is_empty():
		if caption == "" or caption == "empty":
			return p
		v.add_child(_lbl("— empty —", 12, Color(Look.TEXT_DIM, 0.35)))
		return p
	var name_l := _lbl(String(it.get("name", "?")), 13, _rarity_col(it))
	name_l.clip_text = true
	v.add_child(name_l)
	var sub := "L%d · %s" % [int(it.get("level", 0)), String(it.get("rarity", "")).to_upper()]
	if caption == "":
		sub += " · " + String(SLOT_NAME.get(String(it.get("slot", "")), ""))
	v.add_child(_lbl(sub, 10, Look.TEXT_DIM))
	var lines: Array = it.get("lines", [])
	for i in mini(2, lines.size()):
		var l := _lbl(String(lines[i]), 10, Look.TEXT)
		l.clip_text = true
		v.add_child(l)
	if lines.size() > 2:
		v.add_child(_lbl("+%d more (hover)" % (lines.size() - 2), 9, Look.TEXT_DIM))
	if it.get("upgrade", false):
		v.add_child(_lbl("UPGRADE", 11, UPGRADE_COL))
	return p


func _lbl(text: String, size: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _build() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 8
	_layer.visible = false
	add_child(_layer)

	_panel = PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL_BG
	sb.border_color = Color(Look.YOU, 0.7)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.shadow_color = Color(Look.YOU, 0.18)
	sb.shadow_size = 10
	sb.set_content_margin_all(10)
	_panel.add_theme_stylebox_override("panel", sb)
	_panel.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	_panel.offset_left = 12; _panel.offset_top = 44; _panel.offset_right = 12 + 700; _panel.offset_bottom = -96
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_layer.add_child(_panel)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	_panel.add_child(root)
	_header = _lbl("MODULES", 16, Look.YOU)
	root.add_child(_header)

	# Everything below the header scrolls as one, so nothing is cut off on short screens.
	var outer := ScrollContainer.new()
	outer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	outer.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(outer)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 6)
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	outer.add_child(body)
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 12)
	body.add_child(cols)

	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(170, 0)
	cols.add_child(left)
	left.add_child(_lbl("MOUNTED", 12, Look.SYSOP))
	_equip_box = VBoxContainer.new()
	_equip_box.add_theme_constant_override("separation", 4)
	left.add_child(_equip_box)

	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cols.add_child(right)
	_bag_title = _lbl("BAG", 12, Look.SYSOP)
	right.add_child(_bag_title)
	_bag_grid = GridContainer.new()
	_bag_grid.columns = 3
	_bag_grid.add_theme_constant_override("h_separation", 4)
	_bag_grid.add_theme_constant_override("v_separation", 4)
	_bag_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_child(_bag_grid)

	_extras = RichTextLabel.new()
	_extras.bbcode_enabled = true
	_extras.fit_content = true
	_extras.scroll_active = false
	_extras.add_theme_font_size_override("normal_font_size", 11)
	_extras.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_child(_extras)


	root.add_child(_lbl("HOVER: full stats · L-CLICK bag: mount · R-CLICK bag: eject · CLICK mounted: unmount · I close", 10, Look.TEXT_DIM))

	# Floating details, drawn over the panel; follows the cursor (see _place_tip).
	_tip = PanelContainer.new()
	var tb := StyleBoxFlat.new()
	tb.bg_color = Color(0.02, 0.04, 0.08, 0.97)
	tb.border_color = Color(Look.YOU, 0.8)
	tb.set_border_width_all(1)
	tb.set_corner_radius_all(4)
	tb.set_content_margin_all(8)
	_tip.add_theme_stylebox_override("panel", tb)
	_tip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tip.visible = false
	_tip_text = RichTextLabel.new()
	_tip_text.bbcode_enabled = true
	_tip_text.fit_content = true
	_tip_text.scroll_active = false
	_tip_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tip_text.custom_minimum_size = Vector2(300, 0)
	_tip_text.add_theme_font_size_override("normal_font_size", 12)
	_tip_text.add_theme_font_size_override("bold_font_size", 14)
	_tip_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tip.add_child(_tip_text)
	_layer.add_child(_tip)

	# Full-bag offer bar: always available, even with the panel closed.
	_offer_bar = PanelContainer.new()
	var ob := StyleBoxFlat.new()
	ob.bg_color = PANEL_BG
	ob.border_color = Look.ELITE
	ob.set_border_width_all(1)
	ob.set_corner_radius_all(4)
	ob.set_content_margin_all(8)
	_offer_bar.add_theme_stylebox_override("panel", ob)
	_offer_bar.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_offer_bar.offset_left = -330; _offer_bar.offset_right = 330
	_offer_bar.offset_top = -150; _offer_bar.offset_bottom = -104
	_offer_bar.visible = false
	var offer_layer := CanvasLayer.new()
	offer_layer.layer = 9
	add_child(offer_layer)
	offer_layer.add_child(_offer_bar)
	var hb := HBoxContainer.new()
	_offer_bar.add_child(hb)
	_offer_label = _lbl("", 13, Look.ELITE)
	_offer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_offer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hb.add_child(_offer_label)
	_offer_btn = Button.new()
	_offer_btn.text = "MAKE ROOM + TAKE"
	_offer_btn.focus_mode = Control.FOCUS_NONE
	_offer_btn.pressed.connect(func(): if _offer_target != "": make_room_and_pick_up(_offer_target))
	hb.add_child(_offer_btn)
	var cancel := Button.new()
	cancel.text = "×"
	cancel.focus_mode = Control.FOCUS_NONE
	cancel.pressed.connect(_clear_offer)
	hb.add_child(cancel)
