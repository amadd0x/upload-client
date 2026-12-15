extends Node
## Autoload `Net`: the one WebSocket to the dungeon server.
##
## Owns everything protocol-mechanical so gameplay code never has to:
## hello on connect, unique requestIds, `seen` on every request, ping when
## idle, a send budget under the server's rate limit, and reconnect with
## backoff. Gameplay code calls `Net.send_intent("move", {"x": 3, "y": 4})`
## and listens to `Game` (game_state.gd) for what actually happened.

signal status_changed(status: String)
signal message_received(msg: Dictionary)
signal request_rejected(msg: Dictionary, request: Dictionary)
signal server_closing(reason: String, message: String)

const CLIENT_NAME := "upload-godot"
const PING_EVERY_S := 15.0           # server closes after 30 s of silence
const SEND_RATE_PER_S := 25.0        # server limit: 30/s sustained, bursts of 60
const SEND_BURST := 40.0
const MAX_BACKOFF_S := 10.0
const BAD_HOLD_S := 20.0             # refuse an identical resend of a warned request this long
## A stalled link (81 s of silence once) let ~190 intents pile up in the
## socket; they reached the server in one burst and earned 179 rate_limited
## warnings. While the server is quiet, or too much is unanswered, drop intents.
const QUIET_DROP_S := 1.0            # snapshots arrive 20/s: a second of silence is a stall
const MAX_UNANSWERED := 12
const INBOUND_BUFFER := 1 << 24      # catalogue / Commons room messages are big

## offline | connecting | signing_in | online
var status := "offline"
## seq of the last server message processed; sent as `seen`.
var last_seq := 0
## Print non-snapshot traffic to the output log (never the token).
var log_traffic := true

var _ws := WebSocketPeer.new()
var _url := ""
var _token := ""
var _want_connected := false
var _was_open := false
var _retry_in := -1.0
var _backoff := 1.0
var _idle := 0.0
var _since_ping := 0.0
var _budget := SEND_BURST
var _outbox: Array[Dictionary] = []
var _bad := {}  # signature of a request rejected as a warning -> refuse until (s)
var _last_once := {}  # respawn / use_potion -> last send (s)
var _pending := {}  # requestId -> request we sent, until ok/reject
var _last_rx := 0.0  # Time (s) of the last message from the server
var _stall_logged := false
var _id_prefix := ""
var _id_counter := 0


func _ready() -> void:
	# Random prefix keeps requestIds unique across restarts (no reuse within 10 s).
	_id_prefix = "%x" % (randi() & 0xFFFFFF)


func connect_to_server(token: String, url: String) -> void:
	_token = token
	_url = url
	_want_connected = true
	_backoff = 1.0
	_open()


## HTTP base of the same server, for the debug API (problems, checks...).
func http_base() -> String:
	return _url.replace("wss://", "https://").replace("ws://", "http://").trim_suffix("/")


func auth_header() -> String:
	return "Authorization: Bearer " + _token


func disconnect_from_server() -> void:
	_want_connected = false
	_retry_in = -1.0
	_ws.close(1000, "client quit")


## Queue an intent. Returns the requestId so callers can match ok/reject.
func send_intent(type: String, fields: Dictionary = {}) -> String:
	var msg := fields.duplicate()
	msg["type"] = type
	# Stale-state guards: these only ever earn counted warnings.
	if type == "respawn" and Game.you().get("state") != "dead":
		return ""
	if type == "use_potion" and int(Game.you().get("potions", 1)) <= 0:
		return ""
	if type == "respawn" or type == "use_potion":
		var last := float(_last_once.get(type, -100.0))
		var now := Time.get_ticks_msec() / 1000.0
		if now - last < 1.5:
			return ""  # the first one hasn't shown up in a snapshot yet
		_last_once[type] = now
	var sig := _signature(msg)
	if float(_bad.get(sig, -100.0)) > Time.get_ticks_msec() / 1000.0:
		return ""  # identical to a request the server just rejected: it would fail again
	if type == "use_skill":
		# Last line of defence for every sender: a skill we know is cooling
		# down would only earn a counted on_cooldown warning.
		var sid := String(fields.get("skillId", ""))
		if not bool(Game.skill(sid).get("usable", true)):
			print("[net] dropped use_skill %s: still cooling down" % sid)
			return ""
		Game.note_cast(sid)
	if type != "ping" and type != "hello":
		var quiet := Time.get_ticks_msec() / 1000.0 - _last_rx
		if quiet > QUIET_DROP_S or _pending.size() >= MAX_UNANSWERED:
			if not _stall_logged:
				_stall_logged = true
				print("[net] link stalled (%.1f s quiet, %d unanswered): dropping intents" % [quiet, _pending.size()])
			return ""
		_stall_logged = false
	msg["requestId"] = _new_request_id()
	if type != "hello" and type != "ping" and last_seq > 0:
		msg["seen"] = last_seq
	_pending[msg["requestId"]] = msg
	_outbox.append(msg)
	return msg["requestId"]


func _open() -> void:
	_ws = WebSocketPeer.new()
	_ws.inbound_buffer_size = INBOUND_BUFFER
	_ws.max_queued_packets = 4096
	_was_open = false
	_outbox.clear()
	_pending.clear()
	var err := _ws.connect_to_url(_url)
	if err != OK:
		push_warning("[net] connect_to_url failed: %s" % error_string(err))
		_schedule_retry()
		return
	_set_status("connecting")


func _process(delta: float) -> void:
	if _retry_in >= 0.0:
		_retry_in -= delta
		if _retry_in < 0.0:
			_open()
		return

	_ws.poll()
	var state := _ws.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN and not _was_open:
		_was_open = true
		_set_status("signing_in")
		_send_now({"type": "hello", "requestId": _new_request_id(),
			"token": _token, "clientName": CLIENT_NAME})
	# Drain in every state: the server's `closing` message (e.g. "replaced")
	# arrives just before the close, and missing it caused reconnect fights.
	while _ws.get_available_packet_count() > 0:
		_handle_text(_ws.get_packet().get_string_from_utf8())
	if state == WebSocketPeer.STATE_OPEN:
		_flush_outbox(delta)
		_idle += delta
		_since_ping += delta
		# Ping on a fixed cadence, not only when idle: cheap and timeout-proof.
		if status == "online" and (_since_ping >= PING_EVERY_S or _idle >= PING_EVERY_S):
			_since_ping = 0.0
			send_intent("ping")
	elif state == WebSocketPeer.STATE_CLOSED and status != "offline":
		var why := _ws.get_close_reason()
		print("[net] socket closed (code %d %s)" % [_ws.get_close_code(), why])
		if why.contains("replaced") and _want_connected:
			_want_connected = false
			server_closing.emit("replaced", "Another session signed in with this token.")
		_set_status("offline")
		if _want_connected:
			_schedule_retry()


## Manual reconnect after being replaced (another session took the token).
func reconnect() -> void:
	if _token != "" and status == "offline":
		connect_to_server(_token, _url)


func _flush_outbox(delta: float) -> void:
	_budget = minf(SEND_BURST, _budget + SEND_RATE_PER_S * delta)
	while not _outbox.is_empty() and _budget >= 1.0 and status == "online":
		_budget -= 1.0
		_send_now(_outbox.pop_front())


func _send_now(msg: Dictionary) -> void:
	_ws.send_text(JSON.stringify(msg))
	_idle = 0.0
	if log_traffic and msg["type"] != "ping":
		var shown := msg.duplicate()
		if shown.has("token"):
			shown["token"] = "<redacted>"
		print("[net] -> ", JSON.stringify(shown))


func _handle_text(text: String) -> void:
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("[net] non-object frame ignored")
		return
	var msg: Dictionary = parsed
	_last_rx = Time.get_ticks_msec() / 1000.0
	last_seq = maxi(last_seq, int(msg.get("seq", last_seq)))
	var type := String(msg.get("type", ""))

	match type:
		"welcome":
			_backoff = 1.0
			_set_status("online")
		"ok", "pong":
			_pending.erase(msg.get("requestId"))
		"reject":
			var req: Dictionary = _pending.get(msg.get("requestId"), {})
			_pending.erase(msg.get("requestId"))
			push_warning("[net] reject %s (%s): %s" % [msg.get("code"), msg.get("tier"), msg.get("message")])
			if req.get("type") == "use_skill":
				var sid := String(req.get("skillId", ""))
				Game._mana_pending.erase(sid)  # never cast: nothing spent
				if msg.get("code") == "on_cooldown":
					var m := RegEx.create_from_string("another ([0-9.]+) seconds").search(String(msg.get("message", "")))
					Game.note_cooldown_reject(sid, float(m.get_string(1)) if m else 1.0)
				else:
					Game._skill_lock.erase(sid)  # never cast: no cooldown started
			if msg.get("tier") != "normal" and not req.is_empty():
				_bad[_signature(req)] = Time.get_ticks_msec() / 1000.0 + BAD_HOLD_S
				if _bad.size() > 256:
					_bad.erase(_bad.keys()[0])
			request_rejected.emit(msg, req)
			if msg.get("code") == "invalid_token":
				_want_connected = false
		"closing":
			var reason := String(msg.get("reason", ""))
			print("[net] closing: %s - %s" % [reason, msg.get("message", "")])
			# "replaced" means another client took over this token; don't fight it.
			if reason == "replaced" or reason == "replay_end":
				_want_connected = false
			server_closing.emit(reason, String(msg.get("message", "")))

	if log_traffic and type != "snapshot" and type != "pong":
		var preview := text if text.length() < 400 else text.substr(0, 400) + "…(%d bytes)" % text.length()
		print("[net] <- ", preview)
	message_received.emit(msg)


func _schedule_retry() -> void:
	_retry_in = _backoff
	print("[net] reconnecting in %.1fs" % _backoff)
	_backoff = minf(_backoff * 2.0, MAX_BACKOFF_S)


## Type plus fields, without requestId/seen: what makes two requests "the same".
func _signature(msg: Dictionary) -> String:
	var d := msg.duplicate()
	d.erase("requestId")
	d.erase("seen")
	var keys := d.keys()
	keys.sort()
	var parts := PackedStringArray()
	for k in keys:
		parts.append("%s=%s" % [k, str(d[k])])
	return ",".join(parts)


func _new_request_id() -> String:
	_id_counter += 1
	return "%s-%d" % [_id_prefix, _id_counter]


func _set_status(s: String) -> void:
	if s != status:
		status = s
		status_changed.emit(s)
