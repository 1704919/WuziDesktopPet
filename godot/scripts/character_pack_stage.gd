extends "res://scripts/character_pack_preflight.gd"
## Internal S10 ownership transfer. Never accepts an earlier eligible result.
var nonce: String
var retained := false


func prepare(archive_path: String, transaction_nonce: String) -> Dictionary:
	nonce = transaction_nonce
	var checked := _check(archive_path)
	if checked.ok:
		checked.install_status = "staged"
		checked.installable = false
	return checked


func _create_root() -> bool:
	var parent := ProjectSettings.globalize_path("user://characters/.s10/staging")
	if nonce.length() != 32 or not nonce.is_valid_hex_number() or not MediaSource._link_free(parent):
		return false
	_root = parent.path_join(nonce)
	if DirAccess.dir_exists_absolute(_root) or FileAccess.file_exists(_root) or DirAccess.make_dir_absolute(_root) != OK:
		_root = ""
		return false
	_directories.append(_root)
	_result.cleanup_status = "pending"
	return true


func _cleanup() -> bool:
	if _result.media_decode_status != "passed" or _result.install_status == "rejected":
		return super._cleanup()
	# Retain exactly the extracted files. Worker outputs are never installed.
	for name: String in ["request.s09", "result.s09", "worker.engine.log"]:
		var path := _root.path_join(name)
		if not MediaSource._link_free(path) or (FileAccess.file_exists(path) and DirAccess.remove_absolute(path) != OK):
			return false
		_files.erase(path)
	retained = true
	_result.cleanup_status = "transferred_to_transaction"
	return true
