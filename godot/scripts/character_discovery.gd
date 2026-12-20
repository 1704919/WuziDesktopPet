extends RefCounted
## Read-only description discovery. Does not decode, install or activate packs.

const Manifest = preload("res://scripts/character_manifest.gd")
const DataFile = preload("res://scripts/character_data_file.gd")
const MediaSource = preload("res://scripts/pet_media_source.gd")
const BUILTIN_ID := "builtin_wuzi"
const Bundled = preload("res://scripts/bundled_characters.gd")
const MAX_ENTRIES := 128
const MAX_MANIFEST_BYTES := 4 * 1024 * 1024


static func scan(requested_id: Variant = BUILTIN_ID) -> Dictionary:
	var result := {"characters": Bundled.rows(),
		"entries": [], "scan_complete": true, "scan_error": "", "selection": {}}
	var root := OS.get_user_data_dir().replace("\\", "/").path_join("characters")
	if not MediaSource._link_free(root):
		return _finish(result, requested_id, "unsafe_root")
	if not DirAccess.dir_exists_absolute(root):
		return _finish(result, requested_id, "invalid_root" if FileAccess.file_exists(root) else "")
	if MediaSource.external(root) == null:
		return _finish(result, requested_id, "unsafe_root")
	var directory := DirAccess.open(root)
	if directory == null:
		return _finish(result, requested_id, "read_failed")
	directory.include_hidden = true
	directory.include_navigational = false
	if directory.list_dir_begin() != OK:
		return _finish(result, requested_id, "read_failed")
	var names: Array[String] = []
	var name := directory.get_next()
	while not name.is_empty():
		if name == ".s10":
			name = directory.get_next()
			continue # Internal control directory must not consume a S07 candidate slot.
		names.append(name)
		if names.size() > MAX_ENTRIES:
			directory.list_dir_end()
			return _finish(result, requested_id, "scan_limit")
		name = directory.get_next()
	directory.list_dir_end()
	names.sort()
	var ids: Dictionary = {}
	var bytes_read := 0
	for folder: String in names:
		var path := root.path_join(folder)
		# Ignore ordinary files; links (including broken directory links) are errors.
		if not directory.is_link(folder) and not DirAccess.dir_exists_absolute(path):
			continue
		var entry := {"directory": folder, "root": path, "character_id": "", "builtin": false,
			"description_valid": false, "media_paths_exist": false, "media_decode_status": "not_checked",
			"error": "", "manifest": {}}
		result.entries.append(entry)
		if not Manifest._safe_path(folder) or MediaSource.external(path) == null:
			entry.error = "unsafe_root"
			continue
		var manifest_path := path.path_join("manifest.json")
		if not MediaSource._link_free(manifest_path):
			entry.error = "unsafe_manifest"
			continue
		if not FileAccess.file_exists(manifest_path):
			entry.error = "missing_manifest"
			continue
		# Bound total text before retaining all normalized descriptions.
		var file := FileAccess.open(manifest_path, FileAccess.READ)
		if file == null:
			entry.error = "read_failed"
			continue
		var size := file.get_length()
		file.close()
		if size > DataFile.StrictJson.MAX_BYTES:
			entry.error = "json_limit"
			continue
		if bytes_read + size > MAX_MANIFEST_BYTES:
			result.entries.clear()
			return _finish(result, requested_id, "scan_limit")
		var read := DataFile.read_text(manifest_path)
		bytes_read += int(read.bytes)
		if bytes_read > MAX_MANIFEST_BYTES:
			result.entries.clear()
			return _finish(result, requested_id, "scan_limit")
		if not read.ok:
			entry.error = read.error
			continue
		var parsed := Manifest.parse_json(read.text)
		if not parsed.ok:
			entry.error = parsed.errors[0].code
			continue
		entry.manifest = parsed.manifest
		entry.character_id = parsed.manifest.character_id
		entry.description_valid = true
		# Count all valid claims before checking directory names/media so a broken
		# duplicate cannot silently hand its ID to a different package.
		ids[entry.character_id] = int(ids.get(entry.character_id, 0)) + 1
		entry.error = _media_error(path, parsed.manifest)
		entry.media_paths_exist = entry.error.is_empty()
	for entry: Dictionary in result.entries:
		if not entry.description_valid:
			continue
		if ids[entry.character_id] > 1:
			entry.error = "duplicate_id"
		elif entry.directory != entry.character_id:
			entry.error = "directory_id_mismatch"
		if entry.error.is_empty():
			result.characters.append(entry)
	return _finish(result, requested_id)


static func _media_error(root: String, manifest: Dictionary) -> String:
	var paths: Dictionary = {}
	for action: Dictionary in manifest.actions.values():
		paths[action.file] = "missing_media"
	if manifest.has("preview"):
		paths[manifest.preview] = "missing_preview"
	for relative: String in paths:
		# Schema already checked relative paths and extensions. Only existence here,
		# including uppercase extensions accepted by the schema; no media is opened.
		var path := root.path_join(relative)
		if not path.begins_with(root + "/") or not MediaSource._link_free(path):
			return "unsafe_media"
		if not FileAccess.file_exists(path):
			return paths[relative]
	return ""


static func _finish(result: Dictionary, requested_id: Variant, error: String = "") -> Dictionary:
	result.scan_error = error
	result.scan_complete = error.is_empty()
	var resolved := BUILTIN_ID
	var reason := "current_unavailable"
	if not requested_id is String or requested_id.is_empty():
		reason = "invalid_current_id"
	elif error.is_empty():
		for character: Dictionary in result.characters:
			if character.character_id == requested_id:
				resolved = requested_id
				reason = "builtin" if Bundled.known(resolved) else "requires_media_validation"
				break
	else:
		reason = error
	result.selection = {"requested_id": requested_id, "resolved_id": resolved,
		"fallback": not requested_id is String or requested_id != resolved, "reason": reason}
	return result
