extends "res://scripts/character_pack_preflight.gd"
## Fresh, bounded copy of the committed files for the existing strict worker.
## This is not an install operation and does not accept an eligible token.

func check_installed(snapshot: Dictionary) -> Dictionary:
	if not Platform.is_windows():
		return {"ok": false, "code": "platform_unavailable", "message": "此平台尚不支持严格角色媒体验证。"}
	_result = {"entries": [], "cleanup_status": "not_needed"}
	if not _create_root():
		return {"ok": false, "code": "scratch_unavailable"}
	var media: Array[String] = []
	var failure := ""
	for entry: Dictionary in snapshot.receipt.entries:
		var path: String = entry.path
		# Store has already bounded/validated the receipt and exact current tree.
		if path.get_extension() not in ["png", "ogv"]:
			continue
		if media.size() >= LIMITS.media_count:
			failure = "media_count_budget"
			break
		var target := _root.path_join(path)
		if target.length() > LIMITS.absolute_path:
			failure = "destination_path_budget"
			break
		var current := _root
		var parts := path.split("/")
		for i in range(parts.size() - 1):
			current = current.path_join(parts[i])
			if not MediaSource._link_free(current):
				failure = "unsafe_scratch_path"
				break
			if not DirAccess.dir_exists_absolute(current):
				if DirAccess.make_dir_absolute(current) != OK:
					failure = "scratch_write_failed"
					break
				_directories.append(current)
		if not failure.is_empty():
			break
		var source: String = snapshot.root.path_join(path)
		if not MediaSource._link_free(source) or not MediaSource._link_free(target) or FileAccess.file_exists(target):
			failure = "activation_changed"
			break
		var input := FileAccess.open(source, FileAccess.READ)
		if input == null or input.get_length() != int(entry.size):
			failure = "activation_changed"
			break
		var output := FileAccess.open(target, FileAccess.WRITE)
		if output == null:
			failure = "scratch_write_failed"
			break
		_files.append(target)
		var left := int(entry.size)
		while left > 0:
			var count := mini(left, LIMITS.read_chunk)
			var bytes := input.get_buffer(count)
			if bytes.size() != count:
				failure = "activation_changed"
				break
			output.store_buffer(bytes)
			left -= count
		output.flush()
		if output.get_error() != OK:
			failure = "scratch_write_failed"
		output.close()
		input.close()
		if FileAccess.get_sha256(target) != entry.sha256:
			failure = "activation_changed"
		if not failure.is_empty():
			break
		media.append(path)
		_result.entries.append(entry)
	var result := {"ok": false, "code": failure}
	if failure.is_empty():
		result = _validate_media(media, {})
	result["media_job"] = _result.get("media_job", {})
	if not _cleanup():
		result = {"ok": false, "code": "scratch_cleanup_failed"}
	return result
