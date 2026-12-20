extends RefCounted
## A task owns all of its data and Store/native objects. No scene or GPU access.
const Store = preload("res://scripts/character_package_store.gd")
const Discovery = preload("res://scripts/character_discovery.gd")
const Check = preload("res://scripts/character_activation_check.gd")
const Structure = preload("res://scripts/character_media_structure.gd")
const Platform = preload("res://scripts/platform_support.gd")

class Review extends "res://scripts/character_pack_preflight.gd":
	var metadata: Dictionary = {}
	func _validate_media(media: Array[String], manifest: Dictionary) -> Dictionary:
		metadata = manifest.duplicate(true)
		return super._validate_media(media, manifest)


static func capability() -> String:
	if not Platform.is_windows():
		return "此平台目前仅支持内置角色。"
	if not ClassDB.class_exists("S09BoundedInflate"):
		return "缺少 Windows 原生角色包组件，导入、预览和社区角色切换不可用。"
	if not OS.has_feature("template") or not FileAccess.file_exists("res://scripts/character_media_worker.gd"):
		return "缺少角色媒体校验组件，请完整解压程序。"
	return ""


func run(kind: String, active: String, payload: Dictionary) -> Dictionary:
	var reason := capability()
	if kind != "refresh" and not reason.is_empty():
		return {"ok": false, "code": "unavailable", "message": reason}
	var store := Store.new(active)
	match kind:
		"refresh":
			var scan := Discovery.scan(active)
			var opened := store._open() if reason.is_empty() else {"ok": false, "message": reason}
			for row: Dictionary in scan.entries:
				row["managed"] = false
				if opened.ok and row.error.is_empty():
					var receipt := store._read_receipt(row.root)
					row.managed = not receipt.is_empty() and receipt.character_id == row.character_id and store._tree_matches(row.root, receipt)
			store._close()
			return {"ok": scan.scan_complete and opened.ok, "code": "listing", "message": ("角色列表已刷新。" if opened.ok else str(opened.message)) if scan.scan_complete else "角色目录读取失败或超出扫描额度。", "scan": scan}
		"review":
			var review := Review.new()
			var checked := review._check(payload.path)
			if not checked.ok:
				return {"ok": false, "code": "preflight_rejected", "message": "角色包未通过严格预检。", "preflight": checked}
			var metadata := review.metadata
			if not str(payload.get("target", "")).is_empty() and payload.target != metadata.character_id:
				return {"ok": false, "code": "identity_mismatch", "message": "所选 ZIP 的角色 ID 与更新目标不符，未安装。"}
			var guard := store._guard_id(metadata.character_id)
			if not guard.ok:
				return guard
			var opened := store._open()
			if not opened.ok:
				return opened
			var recovery := store._recover_locked()
			var old_version := ""
			var destination: String = store._root.path_join(metadata.character_id)
			var conflict := false
			if store._exists(destination):
				var old := store._read_receipt(destination)
				conflict = old.is_empty() or old.character_id != metadata.character_id or not store._tree_matches(destination, old)
				old_version = str(old.get("version", ""))
			store._close()
			if not recovery.ok:
				return recovery
			if conflict:
				return {"ok": false, "code": "destination_conflict", "message": "目标目录身份或完整清单无法核验，不能覆盖。"}
			if not old_version.is_empty() and Store.compare_versions(metadata.version, old_version) < 0:
				return {"ok": false, "code": "downgrade_rejected", "message": "不支持降级：已安装 %s，所选版本 %s。" % [old_version, metadata.version]}
			return {"ok": true, "code": "review_ready", "message": "严格预检通过，请核对目标后确认。", "metadata": metadata,
				"old_version": old_version, "path": payload.path, "expected": {"character_id": metadata.character_id, "version": metadata.version, "snapshot_sha256": checked.snapshot_sha256}}
		"install":
			return store.install(payload.path, payload.expected)
		"preview":
			var opened := store.begin_activation(payload.id)
			if not opened.ok:
				return opened
			var result := _preview(opened.snapshot)
			store.end_activation()
			return result
	return {"ok": false, "code": "unknown_operation", "message": "不支持此操作。"}


func _preview(snapshot: Dictionary) -> Dictionary:
	var metadata: Dictionary = Store.Manifest.parse_json(snapshot.manifest_json).manifest
	var relative := str(metadata.get("preview", ""))
	if relative.is_empty():
		return {"ok": false, "code": "preview_absent", "message": "此角色未提供预览，使用占位。"}
	var entry: Dictionary = {}
	for item: Dictionary in snapshot.receipt.entries:
		if item.path == relative:
			entry = item
	if entry.is_empty() or int(entry.size) > 1024 * 1024:
		return {"ok": false, "code": "preview_budget", "message": "预览超过 1 MiB 显示额度，使用占位。"}
	var checked := Check.new().check_installed(snapshot)
	if not checked.ok:
		return {"ok": false, "code": str(checked.code), "message": "当前媒体未通过严格验证，预览使用占位。"}
	var path: String = snapshot.root.path_join(relative)
	if not Store.Media._link_free(path):
		return {"ok": false, "code": "preview_changed", "message": "预览路径已变化，使用占位。"}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() != int(entry.size):
		return {"ok": false, "code": "preview_changed", "message": "预览已丢失或变化，使用占位。"}
	var bytes := file.get_buffer(int(entry.size))
	file.close()
	if bytes.size() != int(entry.size) or Store._hash(bytes) != entry.sha256:
		return {"ok": false, "code": "preview_changed", "message": "预览内容已变化，使用占位。"}
	# Validate these exact bytes again; only these bytes reach Image on main thread.
	var structure := Structure.new().png(bytes)
	if not structure.ok or Structure.be32(bytes, 16) > 512 or Structure.be32(bytes, 20) > 512:
		return {"ok": false, "code": "preview_budget", "message": "预览格式不受支持或超过 512×512，使用占位。"}
	return {"ok": true, "code": "preview_ready", "message": "预览已验证；切换时仍会重新核验角色。", "bytes": bytes, "id": metadata.character_id}
