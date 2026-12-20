extends Node

const InputGuard = preload("res://scripts/input_guard.gd")
const DataFile = preload("res://scripts/character_data_file.gd")
const Manifest = preload("res://scripts/character_manifest.gd")
const Bundled = preload("res://scripts/bundled_characters.gd")
const StreamStatus = preload("res://scripts/stream_status.gd")
const SETTINGS_PATH := "user://wuzi_pet_settings.json"
const NAMESPACE := "_character_preferences"
const BUILTIN_ID := "builtin_wuzi"
const LEGACY_PAUSE := "random_actions_paused"
const CITY_LIMIT := 64
const STREAM_LABEL_LIMIT := 32
const WATER_INTERVAL_DEFAULT := 90
const WATER_INTERVAL_MIN := 1
const WATER_INTERVAL_MAX := 1440
const CHARACTER_DEFAULTS := {
	"window_position": null, "window_layout_version": 1,
	"roaming_enabled": true
}

const DEFAULTS := {
	"window_position": null,
	"reminders_enabled": true,
	"water_interval_minutes": WATER_INTERVAL_DEFAULT,
	"roaming_enabled": true,
	"last_birthday_auto_trigger_year": -1
}
var data: Dictionary = DEFAULTS.duplicate(true)
var character_id := BUILTIN_ID
var last_error := ""
var migration_pending := false
var _loaded := false
var _writable := true
var _disk_hash := ""


## Runtime binding is committed with the ID and both positions in one document.
## Call only after the application's candidate has a real usable idle frame.
func commit_character(id: String, outgoing_position: Vector2i, incoming_position: Vector2i) -> bool:
	if not _loaded or not _valid_id(id):
		last_error = "invalid_character_binding"
		return false
	var previous := data.duplicate(true)
	var previous_id := character_id
	set_window_position(outgoing_position, false)
	character_id = id
	set_window_position(incoming_position, false)
	set_value("window_layout_version", 2, false)
	data["current_character_id"] = id
	if save_settings():
		return true
	data = previous
	character_id = previous_id
	return false


func character_preferences(id: String) -> Dictionary:
	var result := CHARACTER_DEFAULTS.duplicate(true)
	if id == BUILTIN_ID:
		for key: String in result:
			result[key] = data.get(key, result[key])
	elif _writable and _valid_id(id):
		result.merge(data.get(NAMESPACE, {}).get("characters", {}).get(id, {}), true)
	result.erase(LEGACY_PAUSE)
	return result


func load_settings() -> Dictionary:
	_loaded = true
	_writable = true
	last_error = ""
	migration_pending = false
	data = DEFAULTS.duplicate(true)
	_disk_hash = ""
	if not _safe_settings_path(SETTINGS_PATH):
		_block("unsafe_settings_path")
		return data
	if FileAccess.file_exists(SETTINGS_PATH):
		var read := DataFile.read_text(SETTINGS_PATH)
		if not read.ok:
			_block(read.error)
			return data
		_disk_hash = read.text.sha256_text()
		var parsed := DataFile.StrictJson.new().parse_text(read.text)
		if not parsed.ok or not parsed.data is Dictionary:
			_block("invalid_settings_json")
			return data
		data.merge(parsed.data, true)
	if not _valid_namespace(data):
		_block("unsupported_settings_namespace")
		return data
	# Copy only; loading never writes or removes the old flat keys. A normal save
	# commits migration and edits in one atomic replacement of the same file.
	migration_pending = not data.has(NAMESPACE) or _has_legacy_pause(data)
	_sync_builtin_preferences(data)
	return data


func save_settings() -> bool:
	return _save_candidate(data)


## Only dirty form fields belong here. Merge into current data, including any
## background updates since the form opened. Services apply changed fields only
## after ok; this method never starts requests or changes runtime managers.
func save_common_settings(changes: Dictionary) -> Dictionary:
	var normalized: Dictionary = {}
	for field: Variant in changes:
		var raw: Variant = changes[field]
		if field in ["reminders_enabled", "weather_enabled", "stream_enabled"]:
			if not raw is bool:
				return _common_error(str(field), "invalid_type")
			normalized[field] = raw
		elif field == "water_interval_minutes":
			var interval := check_water_interval(raw)
			if not interval.ok:
				return _common_error(field, "invalid_interval")
			normalized[field] = interval.minutes
		elif field in ["nickname", "weather_city", "stream_room", "stream_label"]:
			var limit := InputGuard.NICKNAME_LIMIT
			match field:
				"weather_city": limit = CITY_LIMIT
				"stream_room": limit = StreamStatus.MAX_ROOM_ID_DIGITS
				"stream_label": limit = STREAM_LABEL_LIMIT
			var checked := InputGuard.check(raw, limit, true)
			if not checked.ok:
				return _common_error(field, checked.error)
			if field == "stream_room" and not checked.text.is_empty() and StreamStatus.normalize_room_id(checked.text).is_empty():
				return _common_error(field, "invalid_room")
			normalized[field] = checked.text
		else:
			return _common_error(str(field), "unknown_field")
	var candidate := data.duplicate(true)
	var changed: Array[String] = []
	for field: String in normalized:
		var value: Variant = normalized[field]
		if field in ["nickname", "reminders_enabled", "water_interval_minutes"]:
			var fallback: Variant = "" if field == "nickname" else DEFAULTS[field]
			if candidate.get(field, fallback) != value:
				changed.append(field)
			if field == "nickname" and value.is_empty():
				candidate.erase(field)
			else:
				candidate[field] = value
			continue
		var group := "weather" if field.begins_with("weather_") else "stream_reminder"
		if not candidate.get(group, {}) is Dictionary:
			return _common_error(field, "invalid_settings_group")
		var settings: Dictionary = candidate.get(group, {})
		var key := "enabled"
		match field:
			"weather_city": key = "location_query"
			"stream_room": key = "room_query"
			"stream_label": key = "label"
		var previous: Variant = settings.get(key, false if key == "enabled" else "")
		if field == "weather_city":
			previous = settings.get(key, settings.get("location_name", ""))
		if previous != value:
			changed.append(field)
			if field == "weather_city":
				settings["location_name"] = value
				settings["latitude"] = null
				settings["longitude"] = null
			elif field == "stream_room":
				settings["resolved_room_id"] = ""
				# confirmed_key contains its room identity and remains meaningful.
		settings[key] = value
		candidate[group] = settings
	# A nickname-only edit must not reject unrelated legacy service settings.
	if normalized.has("weather_enabled") or normalized.has("weather_city"):
		var weather: Dictionary = candidate.weather
		if bool(weather.get("enabled", false)) and str(weather.get("location_query", weather.get("location_name", ""))).strip_edges().is_empty():
			return _common_error("weather_city", "empty")
	if normalized.has("stream_enabled") or normalized.has("stream_room"):
		var stream: Dictionary = candidate.stream_reminder
		if bool(stream.get("enabled", false)) and StreamStatus.normalize_room_id(stream.get("room_query", "")).is_empty():
			return _common_error("stream_room", "invalid_room")
	if not _save_candidate(candidate):
		return {"ok": false, "error": last_error, "field": "", "changed": []}
	return {"ok": true, "error": "", "field": "", "changed": changed}


## Invalid hand-edited/legacy values use the default without rewriting on load.
func get_water_interval_minutes() -> int:
	var checked := check_water_interval(data.get("water_interval_minutes", WATER_INTERVAL_DEFAULT))
	return int(checked.minutes) if checked.ok else WATER_INTERVAL_DEFAULT


static func check_water_interval(raw: Variant) -> Dictionary:
	var value := 0.0
	if raw is String:
		var text: String = raw.strip_edges()
		if text.length() > 4 or not text.is_valid_int():
			return {"ok": false}
		value = float(text)
	elif raw is int or raw is float:
		value = float(raw)
	else:
		return {"ok": false}
	if not is_finite(value) or value != floor(value) or value < WATER_INTERVAL_MIN or value > WATER_INTERVAL_MAX:
		return {"ok": false}
	return {"ok": true, "minutes": int(value)}


func _common_error(field: String, error: String) -> Dictionary:
	last_error = error
	return {"ok": false, "error": error, "field": field, "changed": []}


func _save_candidate(source: Dictionary) -> bool:
	if not _loaded:
		# Existing callers should load first; never overwrite an unread document.
		last_error = "settings_not_loaded"
		return false
	if not _writable:
		return false
	last_error = ""
	if not _safe_settings_path(SETTINGS_PATH) or not _safe_settings_path(SETTINGS_PATH + ".tmp"):
		last_error = "unsafe_settings_path"
		return false
	if not _disk_unchanged():
		last_error = "settings_changed"
		return false
	if not _valid_namespace(source):
		last_error = "unsupported_settings_namespace"
		return false
	var candidate := source.duplicate(true)
	# Legacy pause values are accepted on read but have no behavioral meaning.
	# Remove them only in the candidate committed by a successful normal save.
	candidate.erase(LEGACY_PAUSE)
	_sync_builtin_preferences(candidate)
	for preferences: Dictionary in candidate[NAMESPACE].characters.values():
		preferences.erase(LEGACY_PAUSE)
	var text := JSON.stringify(candidate, "\t") + "\n"
	var parsed := DataFile.StrictJson.new().parse_text(text)
	if not parsed.ok:
		last_error = "settings_limit_or_invalid_value"
		return false
	var temporary := SETTINGS_PATH + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		last_error = "temporary_write_failed"
		return false
	file.store_string(text)
	file.flush()
	var saved := file.get_error() == OK
	file.close()
	var verified := DataFile.read_text(temporary)
	if not saved or not verified.ok or verified.text != text:
		last_error = "temporary_verify_failed"
		return false
	if not _safe_settings_path(SETTINGS_PATH) or not _disk_unchanged():
		last_error = "settings_changed"
		return false
	# Same-directory replacement. Never remove the original first. A failed
	# rename leaves it intact; an orphan .tmp is ignored on the next load.
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary), ProjectSettings.globalize_path(SETTINGS_PATH)) != OK:
		last_error = "replace_failed"
		return false
	_disk_hash = text.sha256_text()
	data = candidate
	migration_pending = false
	return true


func _disk_unchanged() -> bool:
	if not FileAccess.file_exists(SETTINGS_PATH):
		return _disk_hash.is_empty()
	var current := DataFile.read_text(SETTINGS_PATH)
	return current.ok and current.text.sha256_text() == _disk_hash


static func _safe_settings_path(path: String) -> bool:
	return not DirAccess.dir_exists_absolute(path) and DataFile.MediaSource._link_free(ProjectSettings.globalize_path(path).replace("\\", "/"))


static func _valid_id(id: String) -> bool:
	return Bundled.known(id) or (id.length() <= 64 and Manifest._matches(id, "^[a-z0-9][a-z0-9_-]*$") and not id.begins_with("builtin_") and not Manifest._device_name(id))


func _valid_namespace(document: Dictionary) -> bool:
	if not document.has(NAMESPACE):
		return true
	var value: Variant = document[NAMESPACE]
	if not value is Dictionary or value.size() != 2 or not Manifest._number(value.get("schema_version")) or value.schema_version != 1 or not value.get("characters") is Dictionary:
		return false
	for id: Variant in value.characters:
		if not id is String or not _valid_id(id) or not value.characters[id] is Dictionary:
			return false
		for key: Variant in value.characters[id]:
			if not CHARACTER_DEFAULTS.has(key) and key != LEGACY_PAUSE:
				return false
	return true


func _has_legacy_pause(document: Dictionary) -> bool:
	if document.has(LEGACY_PAUSE):
		return true
	for preferences: Dictionary in document.get(NAMESPACE, {}).get("characters", {}).values():
		if preferences.has(LEGACY_PAUSE):
			return true
	return false


func _sync_builtin_preferences(document: Dictionary) -> void:
	if not document.has(NAMESPACE):
		document[NAMESPACE] = {"schema_version": 1, "characters": {}}
	document[NAMESPACE].schema_version = 1
	var builtin: Dictionary = {}
	for key: String in CHARACTER_DEFAULTS:
		if document.has(key):
			builtin[key] = document[key]
	# Flat builtin keys remain authoritative for compatibility with older builds.
	document[NAMESPACE].characters[BUILTIN_ID] = builtin


func _block(error: String) -> void:
	last_error = error
	_writable = false


func get_nickname() -> String:
	var checked := InputGuard.check(data.get("nickname", ""), InputGuard.NICKNAME_LIMIT, true)
	return checked.text if checked.ok else ""


func get_value(key: String, default_value: Variant = null) -> Variant:
	if key == LEGACY_PAUSE:
		return false
	if CHARACTER_DEFAULTS.has(key) and character_id != BUILTIN_ID:
		if not _writable:
			return CHARACTER_DEFAULTS[key] if default_value == null else default_value
		var preferences: Dictionary = data.get(NAMESPACE, {}).get("characters", {}).get(character_id, {})
		return preferences.get(key, CHARACTER_DEFAULTS[key] if default_value == null else default_value)
	return data.get(key, default_value)


func set_value(key: String, value: Variant, save_now: bool = true) -> bool:
	if key == NAMESPACE or key == LEGACY_PAUSE:
		last_error = "reserved_settings_key"
		return false
	var candidate := data.duplicate(true)
	if CHARACTER_DEFAULTS.has(key) and character_id != BUILTIN_ID:
		if not _writable or not _loaded:
			return false
		var characters: Dictionary = candidate[NAMESPACE].characters
		if not characters.has(character_id):
			characters[character_id] = {}
		characters[character_id][key] = value
	else:
		candidate[key] = value
	if save_now:
		return _save_candidate(candidate)
	data = candidate
	return true


func get_window_position() -> Variant:
	var raw: Variant = get_value("window_position")
	if typeof(raw) != TYPE_ARRAY:
		return null
	var values := raw as Array
	if values.size() < 2 or not Manifest._number(values[0]) or not Manifest._number(values[1]):
		return null
	return Vector2i(int(values[0]), int(values[1]))


func set_window_position(position: Vector2i, save_now: bool = true) -> void:
	set_value("window_position", [position.x, position.y], save_now)
