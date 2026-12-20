extends Node
## One application-selected candidate, one actual character, no character UI.
signal state_changed(state: String, request_id: int)
signal completed(result: Dictionary)
const Check = preload("res://scripts/character_activation_check.gd")
const Playback = preload("res://scripts/pet_animation_playback.gd")
const Loader = preload("res://scripts/pet_clip_catalog_loader.gd")
const Registry = preload("res://scripts/action_registry.gd")
const Bundled = preload("res://scripts/bundled_characters.gd")
const PackedAlphaShader = preload("res://shaders/packed_alpha_video.gdshader")
var pet: Node
var busy := false
var state := "idle"
var request_id := 0
var cancelled := false
var last_result: Dictionary = {}
var startup_result: Dictionary = {}
var startup_complete := false
var _candidate: Node2D
var _preview: Node
var _validation_thread: Thread
var _recovering := false


func cancel() -> bool:
	if not busy or state == "committing" or _recovering:
		return false
	cancelled = true
	_change_state("cancelling")
	return true


func restore_startup() -> void:
	var saved: Variant = pet.settings_store.get_value("current_character_id", "builtin_wuzi")
	if not pet.character_package_recovery.get("ok", false):
		startup_result = _result(false, "recovery_required", "角色事务恢复失败，已安全使用内置舞梓。")
	elif not saved is String or not pet.settings_store._valid_id(saved):
		startup_result = _result(false, "invalid_saved_id", "保存的角色标识无效，已安全使用内置舞梓。")
	elif saved != "builtin_wuzi":
		startup_result = await switch_to(saved)
	else:
		startup_result = _result(true, "builtin_startup", "已启动内置舞梓。")
	if not startup_result.ok and pet.actual_character_id() == "builtin_wuzi":
		var pos := DisplayServer.window_get_position()
		startup_result["persisted"] = pet.settings_store.commit_character("builtin_wuzi", pos, pos)
		startup_result["fallback"] = "builtin_wuzi"
		if not startup_result.persisted:
			startup_result["settings_error"] = pet.settings_store.last_error
			startup_result.message += "设置无法落盘；磁盘记录未改动，下次启动仍会重新核验并回退。"
	startup_complete = true


func switch_to(id: String) -> Dictionary:
	if busy:
		return _result(false, "busy", "角色切换正在进行，请稍后重试。")
	busy = true
	cancelled = false
	request_id += 1
	var position := DisplayServer.window_get_position()
	_change_state("preparing")
	# Let application cancellation/reentrant callers run before synchronous IO.
	await get_tree().process_frame
	var prepared: Dictionary = {"ok": false, "code": "cancelled", "message": "切换已取消。"}
	if not cancelled:
		prepared = await _prepare(id)
	if cancelled or not prepared.ok:
		return await _fail(prepared if not cancelled else _result(false, "cancelled", "切换已取消。"), position)
	_change_state("ready")
	await get_tree().process_frame
	if cancelled:
		return await _fail(_result(false, "cancelled", "切换已取消。"), position)
	if not pet.character_packages.activation_unchanged():
		return await _fail(_result(false, "activation_changed", "准备期间角色被删除或修改，未启用。"), position)
	var incoming := _position_for(id, prepared.config, prepared.base_position)
	_change_state("committing")
	# No await or externally callable completion between persistence and apply.
	if not pet.settings_store.commit_character(id, position, incoming):
		var rejected := _result(false, "settings_save_failed", "设置保存失败，未切换角色。")
		rejected.settings_error = pet.settings_store.last_error
		return await _fail(rejected, position)
	pet._apply_prepared_character(prepared, _take_video(), incoming)
	pet.character_packages.end_activation()
	_discard_candidate()
	var result := _result(true, "switched", "角色切换成功。")
	result.persisted = true
	result.media_job = prepared.get("media_job", {})
	return _finish(result, "succeeded")


func uninstall(id: String) -> Dictionary:
	if busy:
		return _result(false, "busy", "角色切换正在进行，不能卸载。")
	if Bundled.known(id):
		return pet.character_packages.uninstall(id)
	if id == pet.actual_character_id():
		var switched := await switch_to("builtin_wuzi")
		if not switched.ok:
			return {"ok": false, "code": "switch_before_uninstall_failed", "message": "切回内置舞梓失败，未卸载当前角色。", "switch": switched}
	# Identity comes from the actual runtime, never an invented active ID.
	pet.character_packages.sync_runtime_identity()
	return pet.character_packages.uninstall(id)


func _prepare(id: String) -> Dictionary:
	var opened: Dictionary = pet.character_packages.begin_activation(id)
	if not opened.ok:
		return opened
	var prepared := {"ok": true, "id": id, "clips": {}, "catalog": {}, "master": null,
		"config": pet._builtin_runtime_config.duplicate(true), "base_position": Vector2(550, 210)}
	var stream: VideoStream
	var looped := true
	if id == "builtin_wuzi":
		var cfg: Dictionary = prepared.config
		prepared.master = load(str(cfg.master_texture)) as Texture2D
		var idle: Dictionary = cfg.get("idle_video", {})
		if idle.get("enabled", false):
			var frames: String = idle.frames_dir
			var anchor := "%s/%03d.png" % [frames, int(idle.get("start_frame", 0))]
			if ResourceLoader.exists(anchor):
				prepared.master = load(anchor) as Texture2D
			var path := frames.get_base_dir().path_join("runtime_alpha.ogv")
			if ResourceLoader.exists(path):
				stream = load(path) as VideoStream
	elif Bundled.known(id):
		var bundle := Bundled.prepare(id)
		if not bundle.ok:
			return _result(false, str(bundle.code), "内置%s素材不可用，未切换角色。" % Bundled.display_name(id))
		prepared.catalog = bundle.catalog
		prepared.clips = bundle.clips
		var idle: Dictionary = prepared.clips[prepared.catalog.idle_action]
		stream = idle.media_source.video(idle.media_file)
		looped = bool(idle.loop)
	else:
		var snapshot: Dictionary = opened.snapshot
		# Only plain file IO and the bounded native Job run on this thread. It
		# owns its checker/snapshot; no scene, texture or shared dictionary edits.
		_validation_thread = Thread.new()
		var checker := Check.new()
		var started := _validation_thread.start(checker.check_installed.bind(snapshot.duplicate(true)))
		if started != OK:
			_validation_thread = null
			return _result(false, "validation_unavailable", "无法启动角色媒体验证。")
		_change_state("validating_media")
		while _validation_thread.is_alive():
			await get_tree().process_frame
		var validation: Dictionary = _validation_thread.wait_to_finish()
		_validation_thread = null
		if cancelled:
			return _result(false, "cancelled", "切换已取消，媒体验证与临时资源已收尾。")
		if not validation.ok:
			return _result(false, "activation_media_rejected", "角色当前媒体未通过严格预检：" + str(validation.get("code", "unknown")))
		prepared.media_job = validation.get("media_job", {})
		if not pet.character_packages.activation_unchanged():
			return _result(false, "activation_changed", "媒体验证期间角色内容发生变化。")
		var loaded := Loader.populate_external(prepared.clips, snapshot.manifest_json, snapshot.root)
		if not loaded.ok:
			return _result(false, "activation_manifest", "当前描述或媒体引用无效。")
		var registry := Registry.new()
		var configured := registry.configure_character(snapshot.manifest_json)
		prepared.catalog = registry.catalog
		registry.free()
		if not configured.ok:
			return _result(false, "activation_manifest", "当前角色描述无效。")
		var idle: Dictionary = prepared.clips[prepared.catalog.idle_action]
		looped = bool(idle.loop)
		if idle.media_type == "static_png":
			prepared.master = idle.media_source.texture(idle.media_file)
		else:
			stream = idle.media_source.video(idle.media_file)
	if id != "builtin_wuzi":
		var presentation: Dictionary = prepared.catalog.presentation
		prepared.config.window.width = int(presentation.window_size[0])
		prepared.config.window.height = int(presentation.window_size[1])
		prepared.config.sprite_scale = presentation.base_scale
		var half := Vector2(presentation.canvas[0], presentation.canvas[1]) * float(presentation.base_scale) * 0.5
		prepared.base_position = Vector2(550, 210).clamp(half + Vector2(8, 8), Vector2(presentation.window_size[0], presentation.window_size[1]) - half - Vector2(8, 8))
	if stream == null and prepared.master == null:
		return _result(false, "idle_unavailable", "无法准备角色待机资源。")
	_candidate = Node2D.new()
	_candidate.visible = false
	add_child(_candidate)
	if stream != null:
		var sprite := Sprite2D.new()
		var next := Sprite2D.new()
		var video := VideoStreamPlayer.new()
		_candidate.add_child(sprite)
		_candidate.add_child(next)
		# Leaving the scene tree stops VideoStreamPlayer even when paused.
		# Decode on its final parent, excluded from every canvas layer until commit.
		video.visibility_layer = 0
		pet.body_pivot.add_child(video)
		video.expand = true
		video.mouse_filter = Control.MOUSE_FILTER_IGNORE
		video.z_index = 2
		var material := ShaderMaterial.new()
		material.shader = PackedAlphaShader
		video.material = material
		_preview = Playback.new()
		_candidate.add_child(_preview)
		_preview.configure(sprite, next, video, _candidate, Callable(), Callable(), Callable(), Callable())
		_preview.start_runtime(stream, looped)
		_change_state("waiting_first_frame")
		while _preview.runtime_pending and not cancelled:
			await get_tree().process_frame
		if cancelled:
			return _result(false, "cancelled", "切换已取消。")
		if not _preview.runtime_ready:
			# Builtin may use its real PNG anchor; a community OGV-only idle may not.
			if id != "builtin_wuzi" or prepared.master == null:
				return _result(false, "first_frame_failed", "两秒内未取得真实待机首帧，未切换。")
			_preview.clear_runtime()
		else:
			_preview.pause_runtime_preserve_frame()
	return prepared


func _position_for(id: String, cfg: Dictionary, center: Vector2) -> Vector2i:
	var window_size := Vector2i(int(cfg.window.width), int(cfg.window.height))
	var usable := DisplayServer.screen_get_usable_rect()
	var position := usable.end - window_size - Vector2i(int(cfg.window.get("margin_right", 28)), int(cfg.window.get("margin_bottom", 28)))
	var values: Dictionary = pet.settings_store.character_preferences(id)
	var raw: Variant = values.window_position
	if raw is Array and raw.size() >= 2 and pet.settings_store.Manifest._number(raw[0]) and pet.settings_store.Manifest._number(raw[1]):
		var saved := Vector2i(int(raw[0]), int(raw[1]))
		if int(values.window_layout_version) < 2:
			saved.x -= roundi(center.x - pet.PetWindowLayout.LEGACY_PET_X)
		if pet.PetWindowLayout._position_is_visible(saved, window_size, center):
			position = saved
	return position


func _take_video() -> VideoStreamPlayer:
	if not is_instance_valid(_preview) or not _preview.runtime_ready:
		return null
	var video: VideoStreamPlayer = _preview.pet_video
	_preview.pet_video = null
	_preview.runtime_pending = false
	_preview._resume_after_draw = false
	return video


func _discard_candidate() -> void:
	# A committed player was detached from the preview by _take_video().
	if is_instance_valid(_preview) and is_instance_valid(_preview.pet_video):
		_preview.pet_video.free()
		_preview.pet_video = null
	if is_instance_valid(_candidate):
		# Free now, so duplicate completion cannot observe a second candidate.
		_candidate.free()
	_candidate = null
	_preview = null


func _fail(result: Dictionary, position: Vector2i) -> Dictionary:
	_recovering = true
	_change_state("recovering")
	_discard_candidate()
	pet.character_packages.end_activation()
	DisplayServer.window_set_position(position)
	# Old runtime was never replaced. Its resources remain usable while preparing.
	if pet.character_packages.current_content_unchanged() and pet._has_character_picture():
		pet._release_switch_pointer()
		return _finish(result, "failed_restored")
	# Exactly one fallback attempt; no recursive retry and no package hot update.
	cancelled = false
	var fallback := await _prepare("builtin_wuzi")
	if fallback.ok:
		var saved: bool = pet.settings_store.commit_character("builtin_wuzi", position, position)
		pet._apply_prepared_character(fallback, _take_video(), position)
		if not saved:
			# Actual identity is explicit even when disk is unwritable; never pretend
			# persistence succeeded. A later normal save can persist this safe ID.
			pet.settings_store.character_id = "builtin_wuzi"
			pet.settings_store.data["current_character_id"] = "builtin_wuzi"
			result.settings_error = pet.settings_store.last_error
		result.fallback = "builtin_wuzi"
		result.persisted = saved
		result.message += "旧角色也不可恢复，已回退内置舞梓。" + ("" if saved else "设置保存失败，磁盘记录未改动。")
	else:
		result.fallback = "unavailable"
		result.message += "内置待机也不可用，请检查应用资源；未无限重试。"
	pet.character_packages.end_activation()
	_discard_candidate()
	return _finish(result, "failed_fallback")


func _finish(result: Dictionary, terminal: String) -> Dictionary:
	result["actual_character_id"] = pet.actual_character_id()
	result["request_id"] = request_id
	result["state"] = terminal
	last_result = result
	_change_state(terminal)
	_recovering = false
	busy = false
	completed.emit(result.duplicate(true))
	return result


func _change_state(value: String) -> void:
	state = value
	state_changed.emit(state, request_id)


func _result(ok: bool, code: String, message: String) -> Dictionary:
	return {"ok": ok, "code": code, "message": message, "actual_character_id": pet.actual_character_id(), "persisted": false}


func _exit_tree() -> void:
	cancelled = true
	if _validation_thread != null:
		# Native worker has the unchanged 30-second wall deadline. Do not detach
		# a checker that could still write scratch files after its owner exits.
		_validation_thread.wait_to_finish()
		_validation_thread = null
	if is_instance_valid(pet) and pet.character_packages != null:
		pet.character_packages.end_activation()
