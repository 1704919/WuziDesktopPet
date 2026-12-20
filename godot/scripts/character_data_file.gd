extends RefCounted
## Bounded UTF-8 data only. Callers choose fixed application-owned paths.

const StrictJson = preload("res://scripts/character_manifest_json.gd")
const MediaSource = preload("res://scripts/pet_media_source.gd")


static func read_text(path: String) -> Dictionary:
	if not MediaSource._link_free(ProjectSettings.globalize_path(path).replace("\\", "/")):
		return {"ok": false, "error": "unsafe_path", "text": "", "bytes": 0}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"ok": false, "error": "read_failed", "text": "", "bytes": 0}
	var size := file.get_length()
	if size > StrictJson.MAX_BYTES:
		file.close()
		return {"ok": false, "error": "json_limit", "text": "", "bytes": size}
	var bytes := file.get_buffer(size)
	var complete := bytes.size() == size and file.get_length() == size
	file.close()
	if not complete:
		return {"ok": false, "error": "read_failed", "text": "", "bytes": size}
	if not _valid_utf8(bytes):
		return {"ok": false, "error": "invalid_utf8", "text": "", "bytes": size}
	return {"ok": true, "error": "", "text": bytes.get_string_from_utf8(), "bytes": size}


static func _valid_utf8(bytes: PackedByteArray) -> bool:
	# Reject overlong encodings, surrogates, > U+10FFFF and NUL before Godot's
	# replacement-character decoder can log errors or silently alter a path.
	var index := 0
	while index < bytes.size():
		var first := int(bytes[index])
		index += 1
		if first == 0:
			return false
		if first < 0x80:
			continue
		var count := 1 if first >= 0xc2 and first <= 0xdf else (2 if first >= 0xe0 and first <= 0xef else (3 if first >= 0xf0 and first <= 0xf4 else -1))
		if count < 0 or index + count > bytes.size():
			return false
		var second := int(bytes[index])
		if (first == 0xe0 and second < 0xa0) or (first == 0xed and second >= 0xa0) or (first == 0xf0 and second < 0x90) or (first == 0xf4 and second >= 0x90):
			return false
		for offset in range(count):
			if bytes[index + offset] < 0x80 or bytes[index + offset] > 0xbf:
				return false
		index += count
	return true
