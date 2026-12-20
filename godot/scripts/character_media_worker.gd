extends Node
## Isolated media verification process.
## No autoloads, package scripts, external ResourceLoader or installation here.
const Structure = preload("res://scripts/character_media_structure.gd")
const Media = preload("res://scripts/pet_media_source.gd")
const Playback = preload("res://scripts/pet_animation_playback.gd")
const Platform = preload("res://scripts/platform_support.gd")
const MAX_WORK := 128 * 1024 * 1024
var _root := ""
var _report := {"ok": false, "code": "media_worker_protocol", "format": 1, "media": []}
var _view: SubViewport
var _sprite: Sprite2D
var _video: VideoStreamPlayer
var _playback: Node


func _ready() -> void:
	if not Platform.is_windows() or not ClassDB.class_exists("S09BoundedInflate"):
		get_tree().quit(2)
		return
	var args := OS.get_cmdline_user_args()
	if args.size() != 2 or args[0] != "--s09-work":
		get_tree().quit(2)
		return
	_root = args[1].replace("\\", "/")
	var parent := ProjectSettings.globalize_path("user://s09_preflight").replace("\\", "/")
	var transaction_parent := ProjectSettings.globalize_path("user://characters/.s10/staging").replace("\\", "/")
	if _root.get_base_dir() not in [parent, transaction_parent] or _root.get_file().length() != 32 or not _root.get_file().is_valid_hex_number() or not Media._link_free(_root):
		get_tree().quit(3)
		return
	_report.nonce = _root.get_file()
	_report.windows_export = OS.has_feature("template") and DisplayServer.get_name() == "Windows"
	if not _report.windows_export:
		_finish()
		return
	var request := FileAccess.open(_root.path_join("request.s09"), FileAccess.READ)
	if request == null or request.get_length() > 32768:
		_finish()
		return
	var inputs: Variant = JSON.parse_string(request.get_as_text())
	request.close()
	if not inputs is Array or inputs.is_empty() or inputs.size() > 32:
		_finish()
		return
	var source := Media.external(_root)
	if source == null:
		_finish()
		return
	_setup_view()
	var work := 0
	for entry in inputs:
		if not entry is Dictionary or not entry.get("path") is String or not entry.get("sha256") is String:
			_finish()
			return
		var path: String = entry.path
		var absolute: String = source.resolve(path, path.get_extension())
		if absolute.is_empty():
			_report.code = "media_path"
			_report.path = path
			_finish()
			return
		# Separate native object: Structure.ogv() resets its own decoder.
		var lock: Object = ClassDB.instantiate("S09BoundedInflate")
		var q := PackedByteArray()
		q.resize(4)
		q.encode_u32(0, 7)
		q.append_array(absolute.to_utf8_buffer())
		var locked: PackedByteArray = lock.call("exchange", q)
		var result := {"ok": false, "code": "media_lock"}
		if locked.size() == 64 and locked.decode_s32(0) == 1:
			result = _structure(absolute, path.get_extension(), entry.sha256)
		if result.ok:
			work += result.pixel_work
			if work > MAX_WORK:
				result = Structure.failure("media_total_pixel_work_budget")
		if result.ok:
			var decoded: Dictionary = await _decode(source, path, result)
			result.merge(decoded, true)
		lock.free()
		result.path = path
		result.sha256 = entry.sha256
		_report.media.append(result)
		if not result.ok:
			_report.code = result.code
			_report.path = path
			_finish()
			return
	_report.ok = true
	_report.code = "passed"
	_report.pixel_work = work
	_finish()


func _structure(absolute: String, kind: String, expected_hash: String) -> Dictionary:
	var f := FileAccess.open(absolute, FileAccess.READ)
	if f == null or f.get_length() < 1 or f.get_length() > Structure.MAX_FILE:
		return Structure.failure("media_size_or_read")
	var size := f.get_length()
	var data := f.get_buffer(size)
	f.close()
	if data.size() != size:
		return Structure.failure("media_read")
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(data)
	if hash.finish().hex_encode() != expected_hash:
		return Structure.failure("media_changed")
	var validator := Structure.new()
	return validator.png(data) if kind == "png" else validator.ogv(data)


func _setup_view() -> void:
	_view = SubViewport.new()
	_view.size = Vector2i(64, 64)
	_view.transparent_bg = true
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_view)
	var pivot := Node2D.new()
	_view.add_child(pivot)
	_sprite = Sprite2D.new()
	_sprite.centered = false
	pivot.add_child(_sprite)
	var next := Sprite2D.new()
	pivot.add_child(next)
	_video = VideoStreamPlayer.new()
	_video.expand = true
	_video.size = Vector2(64, 64)
	_video.volume_db = -80
	pivot.add_child(_video)
	_playback = Playback.new()
	add_child(_playback)
	_playback.configure(_sprite, next, _video, pivot, func(_t): return true,
		func(): _video.show(), func(): _video.hide(), func(): pass)


func _decode(source: RefCounted, path: String, dimensions: Dictionary) -> Dictionary:
	var ok := false
	if path.get_extension() == "png":
		_sprite.texture = source.texture(path)
		ok = _sprite.texture is ImageTexture and _sprite.texture.get_width() == dimensions.width and _sprite.texture.get_height() == dimensions.height
		if ok:
			await RenderingServer.frame_post_draw
		_sprite.texture = null
	else:
		_playback.start_runtime(source.video(path), false)
		while _playback.runtime_pending:
			await get_tree().process_frame
		ok = _playback.runtime_ready
		if ok:
			var texture := _video.get_video_texture()
			ok = texture != null and texture.get_width() == dimensions.width and texture.get_height() == dimensions.height
			await RenderingServer.frame_post_draw
		_playback.clear_runtime()
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return {"ok": ok, "code": "passed" if ok else "media_runtime_decode", "runtime_decode": ok,
		"streams_cleared": _video.stream == null and _sprite.texture == null}


func _finish() -> void:
	var f := FileAccess.open(_root.path_join("result.s09"), FileAccess.WRITE)
	if f == null:
		get_tree().quit(4)
		return
	f.store_string(JSON.stringify(_report))
	f.flush()
	var written := f.get_error() == OK
	f.close()
	get_tree().quit(0 if written else 4)
