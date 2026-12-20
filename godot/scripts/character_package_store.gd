extends RefCounted
## S10 synchronous application service. No UI, activation, or runtime switching.
## Call only with the actual active character ID, never a manifest's preference.
const Stage = preload("res://scripts/character_pack_stage.gd")
const Preflight = preload("res://scripts/character_pack_preflight.gd")
const Manifest = preload("res://scripts/character_manifest.gd")
const Data = preload("res://scripts/character_data_file.gd")
const Media = preload("res://scripts/pet_media_source.gd")
const Platform = preload("res://scripts/platform_support.gd")
const Bundled = preload("res://scripts/bundled_characters.gd")
const RECEIPT := ".receipt.s10"
const MAX_RECORDS := 32
var _active: String
var _root := OS.get_user_data_dir().replace("\\", "/").path_join("characters")
var _native: Object
var last_fs_error := 0
var _runtime_identity: Callable
var _activation: Dictionary = {}


func _init(active_character_id: String = "builtin_wuzi") -> void:
	_active = active_character_id


func install(archive_path: String, expected: Dictionary = {}) -> Dictionary:
	if not _activation.is_empty():
		return _result(false, "busy", "角色切换正在进行，请稍后重试。")
	var opened := _open()
	if not opened.ok:
		return opened
	var recovered := _recover_locked()
	var result := recovered if not recovered.ok else _install_locked(archive_path, expected)
	_close()
	return result


func uninstall(character_id: String) -> Dictionary:
	if not _activation.is_empty():
		return _result(false, "busy", "角色切换正在进行，请稍后重试。")
	var guard := _guard_id(character_id)
	if not guard.ok:
		return guard
	var opened := _open()
	if not opened.ok:
		return opened
	var recovered := _recover_locked()
	var result := recovered if not recovered.ok else _uninstall_locked(character_id)
	_close()
	return result


func recover() -> Dictionary:
	if not _activation.is_empty():
		return _result(false, "busy", "角色切换正在进行，请稍后重试。")
	# Existing S07 users do not need the native extension just to discover packs.
	if not _exists(_internal()):
		return _result(true, "nothing_to_recover", "没有待恢复的角色事务。")
	var opened := _open()
	if not opened.ok:
		return opened
	var result := _recover_locked()
	_close()
	return result


## Application-owned identity provider, never a saved ID or package preference.
func bind_runtime_identity(provider: Callable) -> void:
	_runtime_identity = provider
	sync_runtime_identity()


func sync_runtime_identity() -> void:
	if _runtime_identity.is_valid():
		_active = str(_runtime_identity.call())


## Hold the transaction lock until preparation is either committed or cancelled.
## No historical preflight result is accepted here.
func begin_activation(id: String) -> Dictionary:
	if not _activation.is_empty() or _native != null:
		return _result(false, "busy", "角色事务或切换正在进行。")
	if Bundled.known(id):
		_activation = {"character_id": id}
		return {"ok": true, "character_id": id}
	if not _safe_id(id):
		return _result(false, "invalid_id", "角色标识不合法。")
	var opened := _open()
	if not opened.ok:
		return opened
	var recovered := _recover_locked()
	if not recovered.ok:
		_close()
		return recovered
	var path := _root.path_join(id)
	var receipt := _read_receipt(path)
	if receipt.is_empty() or receipt.character_id != id or not _tree_matches(path, receipt):
		_close()
		return _result(false, "activation_changed", "角色尚未完整提交、已丢失或内容被修改，不能启用。")
	var read := Data.read_text(path.path_join("manifest.json"))
	if not read.ok:
		_close()
		return _result(false, "activation_manifest", "无法读取当前角色描述。")
	_activation = {"character_id": id, "root": path, "receipt": receipt, "manifest_json": read.text}
	return {"ok": true, "snapshot": _activation.duplicate(true)}


func activation_unchanged() -> bool:
	if _activation.is_empty():
		return false
	if Bundled.known(str(_activation.character_id)):
		return true
	return _tree_matches(_activation.root, _activation.receipt)


func end_activation() -> void:
	_activation.clear()
	_close()
	sync_runtime_identity()


func current_content_unchanged() -> bool:
	sync_runtime_identity()
	if Bundled.known(_active):
		return true
	if not _activation.is_empty() or _native != null:
		return false
	var opened := _open()
	if not opened.ok:
		return false
	var path := _root.path_join(_active)
	var receipt := _read_receipt(path)
	var valid: bool = not receipt.is_empty() and receipt.character_id == _active and _tree_matches(path, receipt)
	_close()
	return valid


func _open() -> Dictionary:
	if _native != null:
		return _result(false, "busy", "角色包事务正在进行，请稍后重试。")
	if not Platform.is_windows() or not ClassDB.class_exists("S09BoundedInflate"):
		return _result(false, "native_unavailable", "当前程序未配备受支持的 Windows 角色包组件。")
	for path: String in [_root, _internal()]:
		if not Media._link_free(path) or FileAccess.file_exists(path):
			return _result(false, "unsafe_store", "角色目录路径不安全，未修改任何角色。")
		if DirAccess.make_dir_recursive_absolute(path) != OK:
			return _result(false, "store_write_failed", "无法创建角色事务目录。")
	_native = ClassDB.instantiate("S09BoundedInflate")
	if not _plain(_root) or not _plain(_internal()) or not _fs(1, _internal().path_join("store.lock")):
		_close()
		return _result(false, "store_locked", "角色目录正被占用或无法安全访问，请稍后重试。")
	for name: String in ["staging", "backups", "records"]:
		var path := _internal().path_join(name)
		if not Media._link_free(path) or FileAccess.file_exists(path) or DirAccess.make_dir_recursive_absolute(path) != OK or not _plain(path):
			_close()
			return _result(false, "unsafe_store", "角色事务目录存在路径冲突。")
	return _result(true, "opened", "角色事务目录已锁定。")


func _close() -> void:
	if _native != null:
		_native.free()
		_native = null


func _install_locked(archive_path: String, expected: Dictionary = {}) -> Dictionary:
	var nonce := Crypto.new().generate_random_bytes(16).hex_encode()
	var stage := Stage.new()
	var checked := stage.prepare(archive_path, nonce)
	if not checked.ok:
		var rejected := _result(false, "preflight_rejected", "角色包预检失败，未安装：" + str(checked.errors[0].code))
		rejected.preflight = checked
		return rejected
	var staging := _stage(nonce)
	var parsed := _manifest(staging)
	if not parsed.ok:
		return _result(false, "staging_changed", "预检后的角色描述已变化，保留暂存数据供检查。")
	var metadata: Dictionary = parsed.manifest
	var receipt := {"format": 1, "nonce": nonce, "character_id": metadata.character_id,
		"version": metadata.version, "snapshot_sha256": checked.snapshot_sha256, "entries": []}
	for entry: Dictionary in checked.entries:
		receipt.entries.append({"path": entry.path, "size": entry.expanded, "sha256": entry.sha256})
	# UI confirmation constrains this fresh validation; it never authorizes it.
	if not expected.is_empty() and (metadata.character_id != expected.get("character_id") or metadata.version != expected.get("version") or checked.snapshot_sha256 != expected.get("snapshot_sha256")):
		var cleaned: bool = stage._cleanup()
		var rejected := _result(false, "confirmation_changed", "角色包与确认时的目标、版本或内容不一致，请重新选择。")
		rejected.cleanup_status = "passed" if cleaned else "failed"
		return rejected
	var guard := _guard_id(metadata.character_id)
	if not guard.ok:
		stage._result.install_status = "rejected"
		stage._cleanup()
		return guard
	if not _valid_receipt(receipt) or not _write(staging.path_join(RECEIPT), receipt):
		return _result(false, "staging_write_failed", "无法完成暂存凭据，未修改已安装角色。")
	# This reread is only a bounded hash comparison, never a second extraction.
	var source := Preflight.new()._acquire(archive_path)
	if not source.ok or _hash(source.get("data", PackedByteArray())) != checked.snapshot_sha256:
		return _abort_stage(receipt, "archive_changed", "源归档在预检后变化或消失，请重新导入。")
	if not _tree_matches(staging, receipt):
		return _result(false, "staging_changed", "已验证暂存文件发生变化，停止提交并保留现场。")
	var destination := _root.path_join(metadata.character_id)
	var candidates := _names_bounded(_root, 128, true)
	if not candidates.ok or (not _exists(destination) and candidates.count >= 128):
		return _abort_stage(receipt, "discovery_limit", "角色目录条目已达发现上限，未提交新角色。")
	var old: Dictionary = {}
	if _exists(destination):
		old = _read_receipt(destination)
		if old.is_empty() or old.character_id != metadata.character_id or not _tree_matches(destination, old):
			return _abort_stage(receipt, "destination_conflict", "目标目录不属于可核验的已安装角色，不能覆盖。")
		var comparison := compare_versions(metadata.version, old.version)
		if comparison < 0:
			return _abort_stage(receipt, "downgrade_rejected", "不支持降级，请使用比已安装版本更新的角色包。")
		if comparison == 0:
			if metadata.version == old.version and _entry_map(receipt) == _entry_map(old):
				var duplicate := _abort_stage(receipt, "already_installed", "相同角色、版本和内容已安装。")
				duplicate.ok = duplicate.cleanup_status == "passed"
				duplicate.destination_status = "installed"
				return duplicate
			return _abort_stage(receipt, "version_content_conflict", "相同版本优先级的内容或构建标识不同，拒绝覆盖。")
	var journal := {"format": 1, "nonce": nonce, "operation": "install", "new": receipt, "old": old}
	if not _write(_record(nonce), journal):
		return _abort_stage(receipt, "journal_write_failed", "无法保存事务记录，已安装角色未改动。")
	# Recheck immediately before the destructive boundary; no earlier result is a token.
	if not _tree_matches(staging, receipt) or (not old.is_empty() and not _tree_matches(destination, old)):
		return _result(false, "transaction_changed", "事务目录发生变化，请检查保留的数据。")
	if not old.is_empty():
		if not _move(destination, _backup(nonce)):
			return _rollback(journal, "backup_move_failed", "无法备份旧角色，旧版本保持不变。")
	if not _move(staging, destination):
		return _rollback(journal, "promotion_failed", "新角色提交失败，正在恢复旧版本。")
	# Commit boundary: complete validated directory has moved into its exact ID.
	var result := _finish_commit(journal)
	result.preflight = checked
	result.snapshot_sha256 = receipt.snapshot_sha256
	result.character_id = receipt.character_id
	result.version = receipt.version
	result.transaction_id = nonce
	return result


func _uninstall_locked(id: String) -> Dictionary:
	var path := _root.path_join(id)
	var receipt := _read_receipt(path)
	if receipt.is_empty() or receipt.character_id != id or not _tree_matches(path, receipt):
		return _result(false, "destination_conflict", "目标角色身份或文件清单无法核验，未删除任何数据。")
	var nonce := Crypto.new().generate_random_bytes(16).hex_encode()
	var journal := {"format": 1, "nonce": nonce, "operation": "uninstall", "new": {}, "old": receipt}
	if not _write(_record(nonce), journal):
		return _result(false, "journal_write_failed", "无法保存卸载记录，角色保持不变。")
	if not _tree_matches(path, receipt) or not _move(path, _backup(nonce)):
		return _rollback(journal, "uninstall_move_failed", "无法移出目标角色，未执行删除。")
	# Uninstall commits by moving the verified target out of discovery.
	return _finish_commit(journal)


func _recover_locked() -> Dictionary:
	var result := _result(true, "recovered", "角色事务恢复完成。")
	result.transactions = []
	result.retained_staging = []
	var listed := _names_bounded(_internal().path_join("records"), MAX_RECORDS * 3)
	if not listed.ok:
		return _result(false, "recovery_limit", "事务记录过多，请检查保留的事务数据。")
	for name: String in listed.files:
		if not name.ends_with(".json"):
			continue
		var nonce := name.trim_suffix(".json")
		var journal := _read(_record(nonce))
		if not _valid_journal(journal, nonce):
			result.ok = false
			result.transactions.append(_result(false, "journal_invalid", "事务记录损坏，保留所有数据，未自动删除。"))
			continue
		var id: String = journal.old.character_id if journal.operation == "uninstall" else journal.new.character_id
		var guard := _guard_id(id)
		if not guard.ok:
			result.ok = false
			result.transactions.append(guard)
			continue
		var path := _root.path_join(id)
		var completed := _read(_done(nonce)) == {"journal_sha256": _hash(JSON.stringify(journal).to_utf8_buffer())}
		var committed := false
		if journal.operation == "install":
			committed = _tree_matches(path, journal.new)
		else:
			committed = not _exists(path) and (completed or _tree_matches(_backup(nonce), journal.old))
		var item: Dictionary
		if committed:
			item = _finish_commit(journal)
		elif completed:
			item = _result(false, "committed_data_changed", "已提交角色被外部修改，保留备份及记录。")
		else:
			item = _rollback(journal, "interrupted_rolled_back", "中断事务已回滚。")
			# A successfully rolled-back interrupted request is successful recovery.
			item.ok = item.get("rollback_status") == "passed"
		result.transactions.append(item)
		result.ok = result.ok and item.ok and item.get("cleanup_status", "passed") == "passed"
	# Unjournaled stages may be interrupted validation or unknown user data.
	# Never infer ownership from a name alone and recursively delete them.
	var staging := _names_bounded(_internal().path_join("staging"), MAX_RECORDS)
	result.retained_staging = staging.directories
	var backups := _names_bounded(_internal().path_join("backups"), MAX_RECORDS)
	result.retained_backups = backups.directories
	if not staging.ok or not backups.ok or staging.count >= MAX_RECORDS or backups.count >= MAX_RECORDS:
		result.ok = false
	if not result.ok:
		result.code = "recovery_required"
		result.message = "部分角色事务需要恢复或清理，已保留数据；暂不接受新的修改。"
	return result


static func _names_bounded(path: String, limit: int, exclude_control: bool = false) -> Dictionary:
	var result := {"ok": false, "files": [], "directories": [], "count": 0}
	var directory := DirAccess.open(path)
	if directory == null:
		return result
	directory.include_hidden = true
	if directory.list_dir_begin() != OK:
		return result
	var name := directory.get_next()
	while not name.is_empty():
		if not (exclude_control and name == ".s10"):
			result.count += 1
			if result.count > limit:
				directory.list_dir_end()
				return result
			if directory.current_is_dir():
				result.directories.append(name)
			else:
				result.files.append(name)
		name = directory.get_next()
	directory.list_dir_end()
	result.files.sort()
	result.directories.sort()
	result.ok = true
	return result


func _rollback(journal: Dictionary, code: String, message: String) -> Dictionary:
	var nonce: String = journal.nonce
	var old: Dictionary = journal.old
	var fresh: Dictionary = journal.new
	var id: String = old.character_id if journal.operation == "uninstall" else fresh.character_id
	var destination := _root.path_join(id)
	var restored := false
	if old.is_empty():
		restored = not _exists(destination) and not _exists(_backup(nonce))
	elif _tree_matches(destination, old) and not _exists(_backup(nonce)):
		restored = true
	elif not _exists(destination) and _tree_matches(_backup(nonce), old):
		restored = _move(_backup(nonce), destination) and _tree_matches(destination, old)
	if not restored:
		var pending := _result(false, "recovery_required", "无法立即恢复角色；完整备份和事务记录已保留，请重试恢复。")
		pending.rollback_status = "pending"
		return pending
	var cleaned := fresh.is_empty() or _clean_tree(_stage(nonce), fresh, true)
	if cleaned:
		cleaned = _remove_record(nonce)
	var result := _result(false, code, message)
	result.rollback_status = "passed"
	result.cleanup_status = "passed" if cleaned else "pending"
	return result


func _finish_commit(journal: Dictionary) -> Dictionary:
	var nonce: String = journal.nonce
	if journal.operation == "install" and not _tree_matches(_root.path_join(journal.new.character_id), journal.new):
		return _result(false, "recovery_required", "提交后的文件核验失败，完整备份和事务记录已保留。")
	var result := _result(true, "installed" if journal.operation == "install" else "uninstalled", "角色安装已提交。" if journal.operation == "install" else "角色卸载已提交。")
	result.destination_status = "installed" if journal.operation == "install" else "not_installed"
	result.transaction_id = nonce
	var marker := {"journal_sha256": _hash(JSON.stringify(journal).to_utf8_buffer())}
	var recorded := _read(_done(nonce)) == marker or _write(_done(nonce), marker)
	if not recorded:
		result.cleanup_status = "pending"
		result.message += "事务收尾记录暂不可写，备份已保留。"
		return result
	var cleaned: bool = journal.old.is_empty() or _clean_tree(_backup(nonce), journal.old, true)
	if cleaned:
		cleaned = _remove_record(nonce)
	result.cleanup_status = "passed" if cleaned else "pending"
	if not cleaned:
		result.message += "备份清理待重试，不影响已提交结果。"
	return result


func _abort_stage(receipt: Dictionary, code: String, message: String) -> Dictionary:
	var result := _result(false, code, message)
	result.cleanup_status = "passed" if _clean_tree(_stage(receipt.nonce), receipt, false) else "pending"
	return result


func _remove_record(nonce: String) -> bool:
	# Keep the commit marker until the journal is gone. Otherwise a crash after
	# deleting an uninstall backup could be misinterpreted as an unfinished move.
	if not _remove_file(_record(nonce)):
		return false
	return _remove_file(_done(nonce))


func _read_receipt(path: String) -> Dictionary:
	var receipt := _read(path.path_join(RECEIPT))
	return receipt if _valid_receipt(receipt) else {}


func _valid_receipt(receipt: Dictionary) -> bool:
	if receipt.size() != 6 or receipt.get("format") != 1 or not _hex(receipt.get("nonce"), 32) or not _hex(receipt.get("snapshot_sha256"), 64):
		return false
	if not _safe_id(receipt.get("character_id")) or not receipt.get("version") is String or not Manifest._matches(receipt.version, Manifest.VERSION_PATTERN):
		return false
	if not receipt.get("entries") is Array or receipt.entries.is_empty() or receipt.entries.size() > Preflight.LIMITS.entries:
		return false
	var paths := {}
	var total := 0
	var validator := Preflight.new()
	for entry: Variant in receipt.entries:
		if not entry is Dictionary or entry.size() != 3 or not entry.get("path") is String or not Manifest._safe_path(entry.path) or not _hex(entry.get("sha256"), 64):
			return false
		if paths.has(entry.path.to_lower()) or validator._entry_cap(entry.path) < 0 or not Manifest._number(entry.get("size")) or entry.size < 0 or entry.size != floor(entry.size) or entry.size > validator._entry_cap(entry.path):
			return false
		paths[entry.path.to_lower()] = true
		total += int(entry.size)
	return paths.has("manifest.json") and total <= Preflight.LIMITS.expanded


func _valid_journal(journal: Dictionary, nonce: String) -> bool:
	if not _hex(nonce, 32) or journal.size() != 5 or journal.get("format") != 1 or journal.get("nonce") != nonce or journal.get("operation") not in ["install", "uninstall"]:
		return false
	if not journal.get("old") is Dictionary or not journal.get("new") is Dictionary:
		return false
	if journal.operation == "uninstall":
		return journal.new.is_empty() and _valid_receipt(journal.old)
	return _valid_receipt(journal.new) and journal.new.nonce == nonce and (journal.old.is_empty() or (_valid_receipt(journal.old) and journal.old.character_id == journal.new.character_id))


func _tree_matches(path: String, receipt: Dictionary) -> bool:
	if receipt.is_empty() or not _tree_check(path, receipt, false):
		return false
	var parsed := _manifest(path)
	return parsed.ok and parsed.manifest.character_id == receipt.character_id and parsed.manifest.version == receipt.version


func _tree_check(path: String, receipt: Dictionary, missing_ok: bool) -> bool:
	if not _exists(path):
		return missing_ok
	if not DirAccess.dir_exists_absolute(path) or not _plain(path):
		return false
	var expected := _entry_map(receipt)
	var bytes := JSON.stringify(receipt).to_utf8_buffer()
	expected[RECEIPT] = {"size": bytes.size(), "sha256": _hash(bytes)}
	var allowed_dirs := {"": true}
	for relative: String in expected:
		var parent := relative.get_base_dir()
		while not parent.is_empty():
			allowed_dirs[parent] = true
			parent = parent.get_base_dir()
	var pending: Array[String] = [""]
	var seen := {}
	var count := 0
	while not pending.is_empty():
		var relative: String = pending.pop_back()
		var current := path if relative.is_empty() else path.path_join(relative)
		if not _plain(current):
			return false
		var directory := DirAccess.open(current)
		if directory == null:
			return false
		directory.include_hidden = true
		if directory.list_dir_begin() != OK:
			return false
		var name := directory.get_next()
		while not name.is_empty():
			count += 1
			var child := name if relative.is_empty() else relative.path_join(name)
			var absolute := path.path_join(child)
			if count > 4096 or not _plain(absolute):
				return false
			if directory.current_is_dir():
				if not allowed_dirs.has(child):
					return false
				pending.append(child)
			else:
				if not expected.has(child):
					return false
				var file := FileAccess.open(absolute, FileAccess.READ)
				if file == null or file.get_length() != int(expected[child].size):
					return false
				file.close()
				if FileAccess.get_sha256(absolute) != expected[child].sha256:
					return false
				seen[child] = true
			name = directory.get_next()
		directory.list_dir_end()
	return missing_ok or seen.size() == expected.size()


func _clean_tree(path: String, receipt: Dictionary, missing_ok: bool) -> bool:
	if not _tree_check(path, receipt, missing_ok):
		return false
	if not _exists(path):
		return true
	var directories: Dictionary = {}
	var files: Array = _entry_map(receipt).keys()
	files.append(RECEIPT)
	for relative: String in files:
		if not _remove_file(path.path_join(relative)):
			return false
		var parent := relative.get_base_dir()
		while not parent.is_empty():
			directories[parent] = true
			parent = parent.get_base_dir()
	var ordered: Array = directories.keys()
	ordered.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())
	for relative: String in ordered:
		var directory := path.path_join(relative)
		if _exists(directory) and (not _plain(directory) or DirAccess.remove_absolute(directory) != OK):
			return false
	return _plain(path) and DirAccess.remove_absolute(path) == OK


func _manifest(path: String) -> Dictionary:
	var file := path.path_join("manifest.json")
	if not _plain(file):
		return {"ok": false}
	var read := Data.read_text(file)
	return Manifest.parse_json(read.text) if read.ok else {"ok": false}


func _read(path: String) -> Dictionary:
	if not _plain(path):
		return {}
	var read := Data.read_text(path)
	if not read.ok:
		return {}
	var parsed: Dictionary = Data.StrictJson.new().parse_text(read.text)
	return _normalize_integers(parsed.data) if parsed.ok and parsed.data is Dictionary else {}


static func _normalize_integers(value: Variant) -> Variant:
	# JSON numbers are parsed as floats. Receipts contain only small integral
	# counters; normalize before canonical hashing/equality across restarts.
	if value is float and is_finite(value) and value == floor(value) and absf(value) <= 67108864:
		return int(value)
	if value is Array:
		var normalized: Array = []
		for item: Variant in value:
			normalized.append(_normalize_integers(item))
		return normalized
	if value is Dictionary:
		var normalized: Dictionary = {}
		for key: String in value:
			normalized[key] = _normalize_integers(value[key])
		return normalized
	return value


func _write(path: String, value: Dictionary) -> bool:
	if _exists(path) or not Media._link_free(path):
		return false
	var temporary := path + ".tmp"
	if _exists(temporary) or not Media._link_free(temporary):
		return false
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(value))
	file.flush()
	var ok := file.get_error() == OK
	file.close()
	return ok and _read(temporary) == value and _move(temporary, path)


func _remove_file(path: String) -> bool:
	return not _exists(path) or (_plain(path) and FileAccess.file_exists(path) and DirAccess.remove_absolute(path) == OK)


func _move(source: String, destination: String) -> bool:
	return _plain(source) and Media._link_free(destination) and not _exists(destination) and _fs(2, source, destination)


func _plain(path: String) -> bool:
	return Media._link_free(path) and _fs(3, path)


func _fs(operation: int, first: String, second: String = "") -> bool:
	if _native == null:
		return false
	var a := first.to_utf8_buffer()
	var request := PackedByteArray()
	request.resize(12)
	request.encode_u32(0, 8)
	request.encode_u32(4, operation)
	request.encode_u32(8, a.size())
	request.append_array(a)
	request.append_array(second.to_utf8_buffer())
	var response: PackedByteArray = _native.call("exchange", request)
	if response.size() != 64:
		return false
	last_fs_error = response.decode_u32(4)
	return response.decode_s32(0) == 1


func _guard_id(id: String) -> Dictionary:
	sync_runtime_identity()
	if id.begins_with("builtin_"):
		return _result(false, "builtin_protected", "内置舞梓始终保留，不能替换或卸载。")
	if not _safe_id(id):
		return _result(false, "invalid_id", "角色标识不合法，未访问目标路径。")
	if id == _active:
		return _result(false, "active_character", "该角色正在使用，不能替换或卸载；请先成功切换到内置舞梓。")
	return _result(true, "id_valid", "角色标识有效。")


static func _safe_id(id: Variant) -> bool:
	return id is String and id.length() <= 64 and Manifest._matches(id, "^[a-z0-9][a-z0-9_-]*$") and not id.begins_with("builtin_") and not Manifest._device_name(id)


static func _hex(value: Variant, size: int) -> bool:
	return value is String and value.length() == size and Manifest._matches(value, "^[a-f0-9]+$")


static func _entry_map(receipt: Dictionary) -> Dictionary:
	var result := {}
	for entry: Dictionary in receipt.entries:
		result[entry.path] = {"size": entry.size, "sha256": entry.sha256}
	return result


static func _hash(bytes: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(bytes)
	return context.finish().hex_encode()


static func compare_versions(a: String, b: String) -> int:
	# SemVer 2 precedence, not lexical version order. Numeric components remain
	# decimal strings, so valid 64-character versions cannot overflow int64.
	a = a.split("+", true, 1)[0]
	b = b.split("+", true, 1)[0]
	var left := a.split("-", true, 1)
	var right := b.split("-", true, 1)
	var lcore := left[0].split(".")
	var rcore := right[0].split(".")
	for i in range(3):
		var order := _numeric_compare(lcore[i], rcore[i])
		if order != 0:
			return order
	if left.size() != right.size():
		return 1 if left.size() == 1 else -1
	if left.size() == 1:
		return 0
	var lpre := left[1].split(".")
	var rpre := right[1].split(".")
	for i in range(mini(lpre.size(), rpre.size())):
		if lpre[i] == rpre[i]:
			continue
		var ln := Manifest._matches(lpre[i], "^[0-9]+$")
		var rn := Manifest._matches(rpre[i], "^[0-9]+$")
		if ln and rn:
			return _numeric_compare(lpre[i], rpre[i])
		if ln != rn:
			return -1 if ln else 1
		return -1 if lpre[i] < rpre[i] else 1
	return signi(lpre.size() - rpre.size())


static func _numeric_compare(a: String, b: String) -> int:
	if a.length() != b.length():
		return signi(a.length() - b.length())
	return 0 if a == b else (-1 if a < b else 1)




func _internal() -> String:
	return _root.path_join(".s10")


func _stage(nonce: String) -> String:
	return _internal().path_join("staging").path_join(nonce)


func _backup(nonce: String) -> String:
	return _internal().path_join("backups").path_join(nonce)


func _record(nonce: String) -> String:
	return _internal().path_join("records").path_join(nonce + ".json")


func _done(nonce: String) -> String:
	return _internal().path_join("records").path_join(nonce + ".done")


static func _exists(path: String) -> bool:
	return FileAccess.file_exists(path) or DirAccess.dir_exists_absolute(path)


static func _result(ok: bool, code: String, message: String) -> Dictionary:
	return {"ok": ok, "code": code, "message": message, "destination_status": "unchanged"}
