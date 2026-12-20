extends RefCounted
## S09 dry run only. Owns a private scratch directory; never installs/activates.
const Index = preload("res://scripts/character_zip_index.gd")
const Inflate = preload("res://scripts/character_bounded_inflate.gd")
const Manifest = preload("res://scripts/character_manifest.gd")
const TextData = preload("res://scripts/character_data_file.gd")
const MediaSource = preload("res://scripts/pet_media_source.gd")
const Platform = preload("res://scripts/platform_support.gd")
const LIMITS := {
	"archive": 32 * 1024 * 1024, "entries": 128, "entry": 16 * 1024 * 1024,
	"expanded": 64 * 1024 * 1024, "ratio": 200, "json": 256 * 1024,
	"document": 64 * 1024, "text_total": 512 * 1024, "media_count": 32,
	"read_chunk": 16384, "absolute_path": 240
}
var _root := ""
var _files: Array[String] = []
var _directories: Array[String] = []
var _total := 0
var _text_total := 0
var _result: Dictionary


static func check(archive_path: String) -> Dictionary:
	var instance = new()
	return instance._check(archive_path)


func _check(archive_path: String) -> Dictionary:
	_result = {"ok": false, "index_path_status": "not_checked", "content_schema_status": "not_checked",
		"media_decode_status": "not_checked", "install_status": "not_checked", "installable": false,
		"destination_status": "not_installed", "errors": [], "limits": LIMITS.duplicate(),
		"actual_expanded": 0, "entries": [], "cleanup_status": "not_needed"}
	if not Platform.is_windows():
		return _reject("platform_unavailable", "acquisition")
	var acquisition := _acquire(archive_path)
	if not acquisition.ok:
		return _reject(acquisition.code, "acquisition")
	var snapshot: PackedByteArray = acquisition.data
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(snapshot)
	_result.snapshot_sha256 = hash.finish().hex_encode()
	var index: Dictionary = Index.scan_bytes(snapshot)
	_result.index_path_status = index.index_path_status
	if not index.ok:
		return _reject(index.errors[0].code, "index_path")
	if index.entries.size() > LIMITS.entries:
		return _reject("zip_entry_budget", "content")
	if index.total_uncompressed_size > LIMITS.expanded:
		return _reject("zip_total_budget", "content")
	var paths := {}
	var media: Array[String] = []
	for entry in index.entries:
		if entry.is_directory:
			continue
		var path: String = entry.path
		var cap := _entry_cap(path)
		if cap < 0:
			return _reject("content_file_forbidden", "content", path)
		if entry.uncompressed_size > cap:
			return _reject("zip_entry_budget", "content", path)
		if entry.uncompressed_size > entry.compressed_size * LIMITS.ratio:
			return _reject("zip_ratio_budget", "content", path)
		paths[path] = entry
		if path.get_extension() in ["png", "ogv"]:
			media.append(path)
	if not paths.has("manifest.json"):
		return _reject("missing_manifest", "content")
	if media.size() > LIMITS.media_count:
		return _reject("media_count_budget", "content")
	if not _create_root():
		return _reject("scratch_unavailable", "content")
	var text := {}
	for path in paths:
		var entry: Dictionary = paths[path]
		var decoded := _expand(snapshot, entry)
		if not decoded.ok:
			return _reject(decoded.code, "content", path)
		if path.get_extension() not in ["png", "ogv"]:
			if not TextData._valid_utf8(decoded.text_bytes):
				return _reject("invalid_utf8", "content", path)
			# Check the original bytes. Exported GDScript can normalize a BOM-only
			# string constant to empty, making begins_with() reject every document.
			if decoded.text_bytes.size() >= 3 and decoded.text_bytes[0] == 0xef and decoded.text_bytes[1] == 0xbb and decoded.text_bytes[2] == 0xbf:
				return _reject("text_bom", "content", path)
			text[path] = decoded.text_bytes.get_string_from_utf8()
	_result.actual_expanded = _total
	var parsed: Dictionary = Manifest.parse_json(text["manifest.json"])
	if not parsed.ok:
		return _reject(parsed.errors[0].code, "schema", "manifest.json")
	var manifest: Dictionary = parsed.manifest
	for action in manifest.actions.values():
		if not paths.has(action.file):
			return _reject("missing_media_reference", "schema", action.file)
	if manifest.has("preview") and not paths.has(manifest.preview):
		return _reject("missing_preview_reference", "schema", manifest.preview)
	_result.content_schema_status = "passed"
	_result.character_id = manifest.character_id
	# Media bridge is application-owned; no package chooses a worker or code path.
	var validation := _validate_media(media, manifest)
	_result.media = validation
	if not validation.ok:
		return _reject(validation.code, "media", validation.get("path", ""))
	_result.media_decode_status = "passed"
	if not _cleanup():
		return _reject("scratch_cleanup_failed", "cleanup")
	_result.ok = true
	_result.installable = true
	_result.install_status = "eligible"
	return _result


func _acquire(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"ok": false, "code": "archive_open_failed"}
	var size := file.get_length()
	if size > LIMITS.archive:
		file.close()
		return {"ok": false, "code": "zip_archive_budget"}
	var bytes := PackedByteArray()
	while bytes.size() < size:
		var count := mini(LIMITS.read_chunk, size - bytes.size())
		var part := file.get_buffer(count)
		if part.size() != count:
			file.close()
			return {"ok": false, "code": "archive_read_failed"}
		bytes.append_array(part)
	var unchanged_length := file.get_length() == size
	file.close()
	if not unchanged_length:
		return {"ok": false, "code": "archive_changed"}
	# No reopening after this point. A source changed in place can only yield a
	# new snapshot which must independently pass every structure/content check.
	return {"ok": true, "data": bytes}


func _entry_cap(path: String) -> int:
	if path == "manifest.json":
		return LIMITS.json
	if path in ["README.md", "LICENSE", "LICENSE.txt"]:
		return LIMITS.document
	if path.get_extension() in ["png", "ogv"]:
		return LIMITS.entry
	return -1


func _create_root() -> bool:
	var parent := ProjectSettings.globalize_path("user://s09_preflight")
	if not MediaSource._link_free(parent):
		return false
	if DirAccess.make_dir_recursive_absolute(parent) != OK or not MediaSource._link_free(parent):
		return false
	_root = parent.path_join(Crypto.new().generate_random_bytes(16).hex_encode())
	if DirAccess.dir_exists_absolute(_root) or DirAccess.make_dir_absolute(_root) != OK:
		_root = ""
		return false
	_directories.append(_root)
	_result.cleanup_status = "pending"
	return true


func _expand(snapshot: PackedByteArray, entry: Dictionary) -> Dictionary:
	var relative: String = entry.path
	var target := _root.path_join(relative)
	if target.length() > LIMITS.absolute_path or not target.begins_with(_root + "/"):
		return {"ok": false, "code": "destination_path_budget"}
	var current := _root
	var parts := relative.split("/")
	for i in range(parts.size() - 1):
		current = current.path_join(parts[i])
		if not MediaSource._link_free(current):
			return {"ok": false, "code": "unsafe_scratch_path"}
		if not DirAccess.dir_exists_absolute(current):
			if DirAccess.make_dir_absolute(current) != OK:
				return {"ok": false, "code": "scratch_write_failed"}
			_directories.append(current)
	if not MediaSource._link_free(target) or FileAccess.file_exists(target):
		return {"ok": false, "code": "unsafe_scratch_path"}
	var output := FileAccess.open(target, FileAccess.WRITE)
	if output == null:
		return {"ok": false, "code": "scratch_write_failed"}
	_files.append(target)
	var decoder := Inflate.new()
	var cap: int = mini(_entry_cap(relative), mini(LIMITS.expanded - _total, entry.compressed_size * LIMITS.ratio))
	# The declared length is not the decoder budget. Independently measure the
	# complete stream within actual business/ratio/remaining-total limits first.
	var steps := 4 + ceili(float(entry.compressed_size + cap) / Inflate.CHUNK)
	var result := decoder.begin(entry.compressed_size, cap, steps)
	var consumed := 0
	var expanded := 0
	var crc := 0
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	var text_bytes := PackedByteArray()
	var is_text := relative.get_extension() not in ["png", "ogv"]
	while result.ok:
		var count := mini(Inflate.CHUNK, entry.compressed_size - consumed)
		var input := snapshot.slice(entry.data_offset + consumed, entry.data_offset + consumed + count)
		if entry.method == 8:
			result = decoder.step(input, mini(Inflate.CHUNK, cap - expanded), consumed + count == entry.compressed_size)
		else:
			if input.size() > cap - expanded:
				result = {"ok": false, "code": "inflate_output_budget"}
			else:
				result = decoder.crc_part(input, crc)
				result.consumed = count
				result.produced = count
				result.data = input
				result.ended = consumed + count == entry.compressed_size
		if not result.ok:
			break
		consumed += result.consumed
		expanded += result.produced
		_total += result.produced
		crc = result.crc32
		hash.update(result.data)
		if is_text:
			if result.produced > LIMITS.text_total - _text_total:
				result = {"ok": false, "code": "text_total_budget"}
				break
			_text_total += result.produced
			text_bytes.append_array(result.data)
		output.store_buffer(result.data)
		if output.get_error() != OK:
			result = {"ok": false, "code": "scratch_write_failed"}
			break
		if result.ended:
			if consumed != entry.compressed_size:
				result = {"ok": false, "code": "inflate_trailing"}
			break
	output.flush()
	if output.get_error() != OK:
		result = {"ok": false, "code": "scratch_write_failed"}
	output.close()
	if not result.ok:
		return {"ok": false, "code": result.code}
	if expanded != entry.uncompressed_size:
		return {"ok": false, "code": "zip_size_mismatch"}
	if crc != entry.crc32:
		return {"ok": false, "code": "zip_crc_mismatch"}
	_result.entries.append({"path": relative, "consumed": consumed, "expanded": expanded,
		"crc32": crc, "stream_end": result.ended, "steps": result.get("steps", 0),
		"sha256": hash.finish().hex_encode()})
	return {"ok": true, "text_bytes": text_bytes}


func _validate_media(media: Array[String], _manifest: Dictionary) -> Dictionary:
	if not Platform.is_windows() or not ClassDB.class_exists("S09BoundedInflate"):
		return {"ok": false, "code": "native_preflight_unavailable"}
	var inputs: Array = []
	for entry in _result.entries:
		if entry.path in media:
			inputs.append({"path": entry.path, "sha256": entry.sha256})
	# These fixed filenames are outside the archive content whitelist. Register
	# them before launch so failed/crashed workers also receive cleanup.
	for name in ["request.s09", "result.s09", "worker.engine.log"]:
		var path := _root.path_join(name)
		if FileAccess.file_exists(path) or not MediaSource._link_free(path):
			return {"ok": false, "code": "unsafe_scratch_path"}
		_files.append(path)
	var request_file := FileAccess.open(_root.path_join("request.s09"), FileAccess.WRITE)
	if request_file == null:
		return {"ok": false, "code": "scratch_write_failed"}
	request_file.store_string(JSON.stringify(inputs))
	request_file.flush()
	var written := request_file.get_error() == OK
	request_file.close()
	if not written:
		return {"ok": false, "code": "scratch_write_failed"}
	var native: Object = ClassDB.instantiate("S09BoundedInflate")
	var request := PackedByteArray()
	request.resize(16)
	request.encode_u32(0, 3)
	request.encode_u32(4, 10000)
	request.encode_u32(8, 30000)
	request.encode_u32(12, 384)
	request.append_array(_root.to_utf8_buffer())
	var response: PackedByteArray = native.call("exchange", request)
	native.free()
	if response.size() != 64:
		return {"ok": false, "code": "media_job_protocol"}
	_result.media_job = {"status": response.decode_s32(0), "exit_code": response.decode_u32(4),
		"winerror": response.decode_u32(8), "pid": response.decode_u32(12),
		"cpu_100ns": response.decode_u64(16), "peak_job_commit": response.decode_u64(24),
		"wall_ms": response.decode_u64(32)}
	if response.decode_s32(0) != 1:
		return {"ok": false, "code": "media_worker_failed"}
	var result_path := _root.path_join("result.s09")
	if not MediaSource._link_free(result_path):
		return {"ok": false, "code": "media_worker_protocol"}
	var result_file := FileAccess.open(result_path, FileAccess.READ)
	if result_file == null or result_file.get_length() > 65536:
		return {"ok": false, "code": "media_worker_protocol"}
	var result: Variant = JSON.parse_string(result_file.get_as_text())
	result_file.close()
	if not result is Dictionary or result.get("format") != 1 or result.get("nonce") != _root.get_file() or result.get("windows_export") != true or not result.get("media") is Array:
		return {"ok": false, "code": "media_worker_protocol"}
	if result.get("ok") != true:
		return {"ok": false, "code": str(result.get("code", "media_worker_protocol")), "path": str(result.get("path", "")), "details": result}
	if result.media.size() != inputs.size():
		return {"ok": false, "code": "media_worker_protocol"}
	for i in range(inputs.size()):
		var item: Variant = result.media[i]
		if not item is Dictionary or item.get("path") != inputs[i].path or item.get("sha256") != inputs[i].sha256 or item.get("ok") != true or item.get("runtime_decode") != true or item.get("streams_cleared") != true:
			return {"ok": false, "code": "media_worker_protocol"}
	return result


func _reject(code: String, layer: String, path := "") -> Dictionary:
	_result.errors.append({"code": code, "layer": layer, "path": path})
	_result.actual_expanded = _total
	if layer in ["content", "schema"]:
		_result.content_schema_status = "rejected"
	if layer == "media":
		_result.media_decode_status = "not_checked" if code == "media_preflight_incomplete" else "rejected"
	_result.install_status = "rejected"
	if code == "media_preflight_incomplete":
		_result.install_status = "blocked"
	if not _cleanup():
		_result.errors.append({"code": "scratch_cleanup_failed", "layer": "cleanup", "path": ""})
	return _result


func _cleanup() -> bool:
	var ok := true
	for file in _files:
		if not file.begins_with(_root + "/") or not MediaSource._link_free(file):
			ok = false
		elif FileAccess.file_exists(file) and DirAccess.remove_absolute(file) != OK:
			ok = false
	var ordered := _directories.duplicate()
	ordered.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())
	for directory in ordered:
		if not MediaSource._link_free(directory):
			ok = false
		elif DirAccess.dir_exists_absolute(directory) and DirAccess.remove_absolute(directory) != OK:
			ok = false
	_result.cleanup_status = "passed" if ok else "failed"
	return ok
