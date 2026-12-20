extends RefCounted
## Application-owned resources only. External ZIPs cannot register builtin IDs.
const Manifest = preload("res://scripts/character_manifest.gd")
const Media = preload("res://scripts/pet_media_source.gd")
const PROFILES := {
	"builtin_wazi": {"name": "蛙梓", "manifest": "res://config/bundled_frog.json", "root": "res://assets_display/wazi_chibi_hd"},
	"builtin_tuozi": {"name": "坨梓", "manifest": "res://config/bundled_tuozi.json", "root": "res://assets_display/tuozi_chibi"},
}


static func known(id: String) -> bool:
	return id == "builtin_wuzi" or (PROFILES.has(id) and FileAccess.file_exists(PROFILES[id].manifest))


static func display_name(id: String) -> String:
	if id == "builtin_wuzi":
		return "舞梓"
	return PROFILES[id].name if PROFILES.has(id) else id


static func rows() -> Array[Dictionary]:
	var result: Array[Dictionary] = [{"character_id": "builtin_wuzi", "name": "舞梓", "builtin": true, "managed": true}]
	for id: String in PROFILES:
		if known(id):
			result.append({"character_id": id, "name": display_name(id), "builtin": true, "managed": true})
	return result


static func prepare(character_id: String) -> Dictionary:
	if not PROFILES.has(character_id):
		return {"ok": false, "code": "builtin_manifest"}
	var profile: Dictionary = PROFILES[character_id]
	var root: String = profile.root
	var file := FileAccess.open(profile.manifest, FileAccess.READ)
	if file == null or file.get_length() > 262144:
		return {"ok": false, "code": "builtin_manifest"}
	var parsed := Manifest.parse_json(file.get_as_text())
	if not parsed.ok:
		return {"ok": false, "code": "builtin_manifest", "errors": parsed.errors}
	# Schema is shared, but identity and the resource root come only from this
	# compiled application code. No package can opt into this trusted branch.
	var catalog: Dictionary = parsed.manifest
	catalog.character_id = character_id
	var media := Media.new()
	var clips := {}
	for id: String in catalog.actions:
		var action: Dictionary = catalog.actions[id]
		var path := root.path_join(str(action.file))
		if media.resolve(path, "ogv").is_empty():
			return {"ok": false, "code": "builtin_media_missing", "action": id}
		action.ready = true
		clips[id] = {"media_source": media, "media_file": path, "media_type": "packed_alpha_ogv",
			"bundled_profile": true, "loop": action.loop, "fps": 12.0, "frame_count": 0,
			"frame_paths": [], "timing_ms": [], "start_texture": null, "runtime_stream": null,
			"release_slim": true, "fallback_file": root.path_join("preview.png")}
	return {"ok": true, "catalog": catalog, "clips": clips}
