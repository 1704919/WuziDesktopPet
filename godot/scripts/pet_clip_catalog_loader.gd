extends RefCounted

const MediaSource = preload("res://scripts/pet_media_source.gd")
const Manifest = preload("res://scripts/character_manifest.gd")


static func populate(
	target: Dictionary,
	config: Dictionary,
	video_runtime_enabled: bool,
	release_slim: bool = false
) -> void:
	# Only the application-owned bundled config uses this entry point.
	var media := MediaSource.new()
	var clip_cfg := config.get("clips", {}) as Dictionary

	for clip_id in clip_cfg.keys():
		var spec := clip_cfg[clip_id] as Dictionary
		var source_type := str(spec.get("source_type", ""))
		var render_mode := str(spec.get("render_mode", "direct"))
		var frames_dir := str(spec.get("frames_dir", ""))

		if source_type != "green_screen_video":
			push_warning("Skipped non-video runtime clip: %s" % str(clip_id))
			continue
		if render_mode != "direct":
			push_warning("Skipped non-direct runtime clip: %s" % str(clip_id))
			continue
		if not MediaSource.builtin_path(frames_dir):
			push_warning("Skipped clip outside current video runtime: %s" % str(clip_id))
			continue

		var fps := maxf(1.0, float(spec.get("fps", 12.0)))
		var configured_frame_count := maxi(0, int(spec.get("frame_count", 0)))
		var frame_paths: Array[String] = []
		var configured_paths := spec.get("frames", []) as Array
		if configured_paths.is_empty():
			for index in range(configured_frame_count):
				frame_paths.append("%s/%03d.png" % [frames_dir, index])
		else:
			for frame_path in configured_paths:
				frame_paths.append(str(frame_path))

		# Release keeps the first-frame anchor, never a fictitious 121-frame PNG sequence.
		var paths_to_check := frame_paths.slice(0, 1) if release_slim else frame_paths
		var valid_paths: Array[String] = []
		for frame_path_text in paths_to_check:
			if not frame_path_text.begins_with(frames_dir + "/") or not MediaSource.builtin_path(frame_path_text, "png"):
				push_warning("Skipped frame outside clip directory: %s" % frame_path_text)
				continue
			if not ResourceLoader.exists(frame_path_text):
				push_error("Missing clip frame: %s" % frame_path_text)
				continue
			valid_paths.append(frame_path_text)

		var timings: Array = spec.get("timing_ms", []) as Array
		if timings.is_empty() and not valid_paths.is_empty():
			var hold_ms := maxi(1, roundi(1000.0 / fps))
			for _index in range(valid_paths.size()):
				timings.append(hold_ms)

		var start_texture: Texture2D = null
		if not valid_paths.is_empty():
			start_texture = media.texture(valid_paths[0])
			if start_texture == null:
				push_error("Failed to load clip start frame: %s" % valid_paths[0])

		var runtime_video_path := "%s/runtime_alpha.ogv" % frames_dir.get_base_dir()
		var runtime_stream: VideoStream = null
		if video_runtime_enabled and ResourceLoader.exists(runtime_video_path):
			runtime_stream = media.video(runtime_video_path)
			if runtime_stream == null:
				push_warning("Failed to load runtime video: %s" % runtime_video_path)

		target[str(clip_id)] = {
			"media_source": media,
			"frame_paths": valid_paths,
			"timing_ms": timings,
			"source_type": source_type,
			"render_mode": render_mode,
			"frames_dir": frames_dir,
			"start_texture": start_texture,
			"loop": bool(spec.get("loop", false)),
			"fps": fps,
			"frame_count": configured_frame_count if configured_frame_count > 0 else valid_paths.size(),
			"runtime_video_path": runtime_video_path,
			"runtime_stream": runtime_stream,
			"release_slim": release_slim
		}


## S03 catalog only: no installation, action registry or character activation.
## Build atomically; failure leaves the caller's catalog untouched. No preloading.
static func populate_external(target: Dictionary, manifest_json: String, root_path: String) -> Dictionary:
	var parsed := Manifest.parse_json(manifest_json)
	if not parsed.ok:
		return parsed
	var media := MediaSource.external(root_path)
	if media == null:
		return {"ok": false, "error": "unsafe_root"}
	var pending := {}
	var idle: Dictionary = parsed.manifest.actions[parsed.manifest.idle_action]
	for id: String in parsed.manifest.actions:
		var action: Dictionary = parsed.manifest.actions[id]
		var extension := "png" if action.type == "static_png" else "ogv"
		if media.resolve(action.file, extension).is_empty():
			return {"ok": false, "error": "unsafe_or_missing_media", "action": id}
		pending[id] = {
			"media_source": media, "media_file": action.file, "media_type": action.type,
			"loop": action.loop, "frame_paths": [], "timing_ms": [],
			"start_texture": null, "runtime_stream": null,
			"frame_count": 0,
			"release_slim": false,
			"fallback_file": idle.file if idle.type == "static_png" else "",
		}
	target.merge(pending, true)
	return {"ok": true}


static func accepts(clip: Dictionary) -> bool:
	var media = clip.get("media_source")
	if media != null and not media is MediaSource:
		return false
	if media != null and (media.is_external() or bool(clip.get("bundled_profile", false))):
		var kind := str(clip.get("media_type", ""))
		if kind not in ["static_png", "packed_alpha_ogv"]:
			return false
		return not media.resolve(str(clip.get("media_file", "")), "png" if kind == "static_png" else "ogv").is_empty()
	# Preserve application-created legacy clips as well as populated catalogs.
	# No external path can enter this branch, even without a source object.
	var frames_dir := str(clip.get("frames_dir", ""))
	var paths := clip.get("frame_paths", []) as Array
	for path in paths:
		if not MediaSource.builtin_path(str(path), "png") or not str(path).begins_with(frames_dir + "/"):
			return false
	return (
		str(clip.get("source_type", "")) == "green_screen_video"
		and str(clip.get("render_mode", "")) == "direct"
		and MediaSource.builtin_path(frames_dir)
		and not paths.is_empty()
	)
