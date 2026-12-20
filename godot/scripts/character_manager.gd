extends Node
## Application lifetime controller. Pages subscribe; they never own a transaction.
signal changed
signal preview_ready(bytes: PackedByteArray, id: String, owner: int)
const Job = preload("res://scripts/character_management_job.gd")
const Bundled = preload("res://scripts/bundled_characters.gd")
var pet: Node
var busy := false
var disk_busy := false
var phase := ""
var operation := ""
var snapshot: Dictionary = {"entries": []}
var revision := 0
var review: Dictionary = {}
var last_result: Dictionary = {}
var capability_message := ""
var page_active := false
var _thread: Thread
var _job: RefCounted
var _payload: Dictionary = {}


func _ready() -> void:
	set_process(false)
	pet.character_switch.state_changed.connect(_switch_state)
	pet.character_switch.completed.connect(_external_switch_finished)
	_watch_startup()


func _watch_startup() -> void:
	while not pet.character_switch.startup_complete:
		await get_tree().process_frame
	if not pet.character_switch.startup_result.get("ok", true):
		last_result = pet.character_switch.startup_result.duplicate(true)
	changed.emit()
	if page_active:
		refresh()


func available() -> bool:
	return not busy and not pet.character_switch.busy and pet.character_switch.startup_complete


func refresh() -> bool:
	if not available():
		return false
	capability_message = Job.capability()
	return _start("refresh", {}, "正在读取描述并核对安装清单…")


func review_zip(path: String, target := "") -> bool:
	if not available():
		return false
	review.clear()
	return _start("review", {"path": path, "target": target}, "正在严格验证 ZIP 与全部媒体…此步骤不可取消。")


func confirm_install() -> bool:
	if not available() or review.is_empty():
		return false
	var payload := {"path": review.path, "expected": review.expected.duplicate(true)}
	review.clear()
	return _start("install", payload, "正在重新严格验证并安装…事务不可取消，请等待收尾。")


func discard_review() -> void:
	if available():
		review.clear()
		changed.emit()


func preview(id: String, owner: int) -> bool:
	if not available() or Bundled.known(id):
		return false
	return _start("preview", {"id": id, "owner": owner}, "正在验证预览与当前媒体…此步骤不可取消。")


func switch_to(id: String) -> bool:
	if not available():
		return false
	busy = true
	operation = "switch"
	review.clear()
	_run_switch(id)
	return true


func remove(id: String) -> bool:
	if not available():
		return false
	busy = true
	operation = "remove"
	review.clear()
	phase = "正在卸载；当前角色须先完整切回舞梓…"
	changed.emit()
	_run_remove(id)
	return true


func can_cancel() -> bool:
	return pet.character_switch.busy and not pet.character_switch._recovering and pet.character_switch.state not in ["committing", "cancelling"]


func cancel() -> bool:
	return pet.cancel_character_switch() if can_cancel() else false


func _run_switch(id: String) -> void:
	var result: Dictionary = await pet.switch_character(id)
	_finish_action(result)


func _run_remove(id: String) -> void:
	await get_tree().process_frame # Paint the honest non-cancellable disk phase.
	var result: Dictionary = await pet.uninstall_character(id)
	_finish_action(result)


func _finish_action(result: Dictionary) -> void:
	busy = false
	last_result = result.duplicate(true)
	phase = ""
	changed.emit()
	_notify_if_closed()
	refresh()


func _start(kind: String, payload: Dictionary, text: String) -> bool:
	busy = true
	disk_busy = true
	operation = kind
	phase = text
	_payload = payload.duplicate(true)
	_thread = Thread.new()
	_job = Job.new()
	# Capture actual identity while trusted switching entry points are gated.
	var error := _thread.start(_job.run.bind(kind, pet.actual_character_id(), payload.duplicate(true)))
	if error != OK:
		_thread = null
		_job = null
		busy = false
		disk_busy = false
		last_result = {"ok": false, "code": "thread_unavailable", "message": "无法启动角色任务，请稍后重试。"}
		phase = ""
	changed.emit()
	set_process(_thread != null)
	return error == OK


func _process(_delta: float) -> void:
	if _thread == null or _thread.is_alive():
		return
	var result: Dictionary = _thread.wait_to_finish()
	_thread = null
	_job = null
	set_process(false)
	busy = false
	disk_busy = false
	phase = ""
	var kind := operation
	if kind == "refresh":
		snapshot = result.get("scan", {"entries": []})
		revision += 1
		if not result.ok:
			last_result = result
	elif kind == "review":
		last_result = result.duplicate(true)
		if result.ok:
			review = result
	elif kind == "preview":
		if result.ok:
			preview_ready.emit(result.bytes, result.id, int(_payload.owner))
		result.erase("bytes") # No long-lived media cache in the service.
		last_result = result
	else:
		last_result = result
	_payload.clear()
	changed.emit()
	if kind != "refresh":
		_notify_if_closed()
	if kind == "install":
		refresh()


func _switch_state(value: String, _request: int) -> void:
	var labels := {"preparing": "正在准备角色…", "validating_media": "正在严格验证当前媒体…",
		"waiting_first_frame": "正在等待真实待机首帧…", "ready": "待机已准备，等待提交…",
		"committing": "正在保存设置并切换，不能取消…", "recovering": "正在恢复可用角色，不能取消…",
		"cancelling": "已请求取消；正在等待有界 worker 清理，可能需要最多约 30 秒。"}
	phase = str(labels.get(value, ""))
	changed.emit()


func _external_switch_finished(result: Dictionary) -> void:
	if not busy:
		last_result = result.duplicate(true)
		changed.emit()


func _notify_if_closed() -> void:
	if not page_active and not last_result.is_empty():
		pet.bubble.say(result_text(last_result) + "\n可在设置的角色页查看详情。", 8.0)


static func result_text(result: Dictionary) -> String:
	if result.is_empty():
		return "选择本地 ZIP 导入；安装后点击“使用”。"
	var text := str(result.get("message", "角色操作未完成。"))
	if result.has("switch"):
		text += "\n" + result_text(result.switch)
	var checked: Dictionary = result.get("preflight", {})
	for error: Dictionary in checked.get("errors", []):
		text += "\n" + error_text(str(error.code)) + "（%s）" % str(error.code)
	if result.get("state") == "failed_restored":
		text += "\n已保留原角色；本次没有切换成功。"
	if result.get("fallback") == "builtin_wuzi":
		text += "\n当前实际使用：舞梓（失败后的安全回退）。"
	if result.has("settings_error"):
		var reasons := {"unsafe_settings_path": "设置或临时路径被目录、链接占用", "settings_changed": "设置已被其他写入修改", "temporary_write_failed": "无法写入临时设置文件", "temporary_verify_failed": "临时设置回读校验失败", "replace_failed": "无法替换原设置文件", "unsupported_settings_namespace": "设置命名空间版本不受支持"}
		text += "\n设置未落盘：" + str(reasons.get(str(result.settings_error), "设置无法安全保存")) + "（" + str(result.settings_error) + "）。请解决写入问题后重试恢复舞梓或切换。"
	if result.get("cleanup_status") == "failed":
		text += "\n暂存清理失败，已保留数据供检查。"
	if result.get("cleanup_status") == "pending":
		text += "\n目录操作已提交，清理仍待恢复；请勿手动删除事务数据。"
	return text


static func error_text(code: String) -> String:
	if "native" in code:
		return "缺少受支持的原生验证组件"
	if "worker" in code:
		return "固定媒体 worker 不可用、异常或未完成验证"
	if "missing" in code:
		return "包内缺少描述、必需媒体或声明的预览"
	if "budget" in code or "limit" in code:
		return "包或媒体超过安全资源额度"
	if "png" in code or "theora" in code or "ogg" in code or "media" in code:
		return "媒体损坏、格式不受支持或严格解码失败"
	if "path" in code or "forbidden" in code:
		return "包内路径或文件类型不允许"
	return "归档结构、内容或描述校验失败"


func _exit_tree() -> void:
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null
	_job = null
	review.clear()
	_payload.clear()
