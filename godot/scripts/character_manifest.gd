extends RefCounted
## Character-pack v1 DRAFT. Pure metadata only; media fields await S02.
## This module does not discover, install, load or activate character packs.

const StrictJson = preload("res://scripts/character_manifest_json.gd")
const REQUIRED := ["schema_version", "character_id", "version", "name", "idle_action", "actions"]
const OPTIONAL := ["events", "author", "license", "description", "preview", "sleep", "presentation", "hit_shapes"]
const Presentation = preload("res://scripts/character_presentation.gd")
const ACTION_FIELDS := ["file", "type", "loop", "weight", "selectable", "category"]
const EVENTS := [
	"on_click", "on_drag", "on_idle", "on_sleep_enter", "on_sleep_loop",
	"on_wake", "on_roam_left", "on_roam_right", "on_dialogue"
]
const MEDIA_EXTENSIONS := {"static_png": "png", "packed_alpha_ogv": "ogv"}
const VERSION_PATTERN := (
	"^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)"
	+ "(-((0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?"
	+ "(\\+[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?$"
)


## occupied_ids is a caller-supplied snapshot, never a filesystem lookup.
## Returns only {ok, manifest, errors}. On failure manifest is always empty.
static func parse_json(text: String, occupied_ids: PackedStringArray = PackedStringArray()) -> Dictionary:
	var parsed := StrictJson.new().parse_text(text)
	if not parsed.ok:
		return {"ok": false, "manifest": {}, "errors": [parsed.error]}
	var error := _validate(parsed.data, occupied_ids)
	if not error.is_empty():
		return {"ok": false, "manifest": {}, "errors": [error]}
	var manifest: Dictionary = parsed.data
	manifest.schema_version = 1
	manifest.events = manifest.get("events", {})
	manifest.sleep = manifest.get("sleep", {"mode": "disabled"})
	manifest.presentation = Presentation.defaults(manifest.get("presentation", {}))
	manifest.hit_shapes = manifest.get("hit_shapes", {})
	for id: String in manifest.actions:
		var action: Dictionary = manifest.actions[id]
		action.loop = action.get("loop", id == manifest.idle_action)
		action.weight = action.get("weight", 1.0)
		action.selectable = action.get("selectable", false)
		action.category = action.get("category", "")
	return {"ok": true, "manifest": manifest, "errors": []}


static func _validate(data: Variant, occupied_ids: PackedStringArray) -> Dictionary:
	if not data is Dictionary:
		return _error("type", "", "Manifest root must be an object.")
	for field: String in REQUIRED:
		if not data.has(field):
			return _error("missing_field", "/" + field, "Required field is missing.")
	var error := _fields(data, REQUIRED + OPTIONAL, "")
	if not error.is_empty():
		return error
	if not _number(data.schema_version) or data.schema_version != 1:
		return _error("unsupported_schema", "/schema_version", "Only schema_version 1 is supported.")
	if not _text(data.character_id, 64) or not _matches(data.character_id, "^[a-z0-9][a-z0-9_-]*$") or _device_name(data.character_id):
		return _error("invalid_id", "/character_id", "Use 1-64 lowercase ASCII letters, digits, '_' or '-'; start with a letter or digit, and avoid device names.")
	if data.character_id.begins_with("builtin_"):
		return _error("reserved_id", "/character_id", "The builtin_ prefix is reserved for bundled characters.")
	for occupied: String in occupied_ids:
		if occupied.to_lower() == data.character_id:
			return _error("duplicate_id", "/character_id", "Character ID is already occupied.")
	if not _text(data.version, 64) or not _matches(data.version, VERSION_PATTERN):
		return _error("invalid_version", "/version", "Expected a SemVer 2.0 version of at most 64 characters.")
	for field: String in ["name", "author", "license", "description"]:
		var limit := 2048 if field == "description" else (256 if field == "license" else 128)
		if data.has(field) and not _text(data[field], limit):
			return _error("invalid_text", "/" + field, "Expected nonempty, trimmed text without control characters (max %s characters)." % limit)
	if not data.actions is Dictionary or data.actions.is_empty():
		return _error("type", "/actions", "Actions must be a nonempty object.")
	# Track spellings of every path component, including directories. An exact
	# file may be reused by actions, but aliases/file-directory conflicts fail.
	var paths: Dictionary = {"manifest.json": {"path": "manifest.json", "directory": false}}
	for id: String in data.actions:
		var path := "/actions/" + _pointer(id)
		if not _text(id, 64):
			return _error("invalid_id", path, "Action IDs must be 1-64 trimmed characters without controls.")
		var action: Variant = data.actions[id]
		if not action is Dictionary:
			return _error("type", path, "Action must be an object.")
		for field: String in ["file", "type"]:
			if not action.has(field):
				return _error("missing_field", path + "/" + field, "Required action field is missing.")
		error = _fields(action, ACTION_FIELDS, path)
		if not error.is_empty():
			return error
		if not action.type is String or not MEDIA_EXTENSIONS.has(action.type):
			return _error("resource_type", path + "/type", "Only static_png and packed_alpha_ogv are accepted.")
		error = _media_path(action.file, MEDIA_EXTENSIONS[action.type], path + "/file", paths)
		if not error.is_empty():
			return error
		for field: String in ["loop", "selectable"]:
			if action.has(field) and not action[field] is bool:
				return _error("type", path + "/" + field, "Expected a JSON boolean.")
		if action.has("weight") and (not _number(action.weight) or action.weight <= 0 or action.weight > 1000000):
			return _error("invalid_weight", path + "/weight", "Weight must be finite and greater than 0, at most 1000000.")
		if action.has("category") and not _text(action.category, 64, true):
			return _error("invalid_text", path + "/category", "Category must be trimmed text of at most 64 characters without controls.")
	if not data.idle_action is String or not data.actions.has(data.idle_action):
		return _error("invalid_reference", "/idle_action", "Idle must reference an action in this manifest.")
	if data.has("preview"):
		error = _media_path(data.preview, "png", "/preview", paths)
		if not error.is_empty():
			return error
	if data.has("events"):
		if not data.events is Dictionary:
			return _error("type", "/events", "Events must be an object.")
		for event: String in data.events:
			var path := "/events/" + _pointer(event)
			if not event in EVENTS:
				return _error("invalid_event", path, "Unknown event name.")
			var references: Variant = data.events[event]
			if not references is Array:
				return _error("invalid_reference", path, "Event mapping must be an array of local action IDs.")
			var seen: Dictionary = {}
			for index in range(references.size()):
				var id: Variant = references[index]
				var item_path := path + "/" + str(index)
				if not id is String or not data.actions.has(id):
					return _error("invalid_reference", item_path, "Event must reference an action in this manifest.")
				if seen.has(id):
					return _error("duplicate_reference", item_path, "Repeated action in the same event; use weight instead.")
				seen[id] = true
	error = _validate_sleep(data)
	return error if not error.is_empty() else Presentation.validate(data)


static func _validate_sleep(data: Dictionary) -> Dictionary:
	# Old drafts may carry dormant event mappings. Only an explicit mode opts in.
	if not data.has("sleep"):
		return {}
	if not data.sleep is Dictionary:
		return _error("unknown_field", "/sleep", "Only the sleep mode object is supported; scalar commands are not supported.")
	var error := _fields(data.sleep, ["mode"], "/sleep")
	if not error.is_empty():
		return error
	if data.sleep.get("mode") not in ["disabled", "simple", "sequence"]:
		return _error("invalid_sleep", "/sleep/mode", "Expected disabled, simple or sequence.")
	var mode: String = data.sleep.mode
	if mode == "disabled":
		return {}
	var events: Dictionary = data.get("events", {})
	var used: Array[String] = []
	for event: String in ["on_sleep_enter", "on_sleep_loop", "on_wake"]:
		var ids: Array = events.get(event, [])
		var required := mode == "sequence" or event == "on_sleep_loop"
		if ids.size() != (1 if required else 0):
			return _error("invalid_sleep", "/events/" + event, "Sleep mode requires exactly one action for each stage, and no unused stages.")
		if not required:
			continue
		var id: String = ids[0]
		if id == data.idle_action or id in used:
			return _error("invalid_sleep", "/events/" + event, "Sleep stages must be distinct from idle and each other.")
		used.append(id)
		var loop: bool = data.actions[id].get("loop", false)
		if mode == "sequence" and loop != (event == "on_sleep_loop"):
			return _error("invalid_sleep", "/actions/" + _pointer(id) + "/loop", "Sequence enter/wake must not loop; sleep loop must loop.")
	return {}


static func _media_path(value: Variant, extension: String, path: String, paths: Dictionary) -> Dictionary:
	if not _safe_path(value):
		return _error("unsafe_path", path, "Expected a safe package-relative path using '/' separators.")
	if value.get_extension().to_lower() != extension:
		return _error("path_type_mismatch", path, "Media filename must have the .%s extension." % extension)
	var parts: PackedStringArray = value.split("/")
	var prefix := ""
	for index in range(parts.size()):
		prefix = parts[index] if prefix.is_empty() else prefix + "/" + parts[index]
		var key := prefix.to_lower()
		var directory := index < parts.size() - 1
		if paths.has(key):
			if paths[key].path != prefix:
				return _error("path_case_conflict", path, "Referenced paths have conflicting case spellings.")
			if paths[key].directory != directory:
				return _error("path_conflict", path, "The same path is used as both file and directory.")
		paths[key] = {"path": prefix, "directory": directory}
	return {}


static func _safe_path(value: Variant) -> bool:
	if not _text(value, 1024) or value.to_utf8_buffer().size() > 1024:
		return false
	for forbidden in ["\\", ":", "<", ">", '"', "|", "?", "*", "%"]:
		if forbidden in value:
			return false
	for part: String in value.split("/"):
		if part.is_empty() or part in [".", ".."] or part != part.strip_edges() or part.ends_with("."):
			return false
		if part.to_utf8_buffer().size() > 255 or _device_name(part):
			return false
	return true


static func _device_name(value: String) -> bool:
	var stem := value.get_slice(".", 0).strip_edges().to_upper()
	if stem in ["CON", "PRN", "AUX", "NUL", "CLOCK$", "CONIN$", "CONOUT$"]:
		return true
	return stem.length() == 4 and (stem.begins_with("COM") or stem.begins_with("LPT")) and stem[3] in "123456789¹²³"


static func _text(value: Variant, limit: int, empty_allowed: bool = false) -> bool:
	if not value is String or value.length() > limit or value != value.strip_edges():
		return false
	if not empty_allowed and value.is_empty():
		return false
	for index in range(value.length()):
		var code: int = value.unicode_at(index)
		if code < 32 or (code >= 127 and code <= 159):
			return false
	return true


static func _number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))


static func _matches(value: String, pattern: String) -> bool:
	var regex := RegEx.new()
	regex.compile(pattern)
	return regex.search(value) != null


static func _fields(data: Dictionary, allowed: Array, path: String) -> Dictionary:
	for field: String in data:
		if not field in allowed:
			return _error("unknown_field", path + "/" + _pointer(field), "Unknown field in this draft; it is not silently ignored.")
	return {}


static func _pointer(value: String) -> String:
	return value.replace("~", "~0").replace("/", "~1")


static func _error(code: String, path: String, message: String) -> Dictionary:
	return {"code": code, "path": path, "message": message}
