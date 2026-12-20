extends VBoxContainer
## View state only. The application-lifetime Manager owns all work and results.
const Palette = preload("res://scripts/ui_theme.gd")
const Manager = preload("res://scripts/character_manager.gd")
const Bundled = preload("res://scripts/bundled_characters.gd")
var manager: Node
var active := false
var list: ItemList
var current_label: Label
var detail: Label
var detail_scroll: ScrollContainer
var content_scroll: ScrollContainer
var preview_image: TextureRect
var placeholder: Label
var status_label: Label
var capability_label: Label
var review_label: Label
var review_scroll: ScrollContainer
var confirmation_row: HBoxContainer
var import_button: Button
var switch_button: Button
var update_button: Button
var delete_button: Button
var preview_button: Button
var refresh_button: Button
var cancel_button: Button
var confirm_button: Button
var discard_button: Button
var more_button: Button
var more_actions: HBoxContainer
var details_button: Button
var delete_panel: VBoxContainer
var delete_label: Label
var delete_confirm_button: Button
var picker: FileDialog
var rows: Array[Dictionary] = []
var selected_id := "builtin_wuzi"
var _shown_revision := -1
var _preview_ticket: RefCounted
var _picker_generation := 0
var _picker_callback: Callable
var _delete_id := ""
var _review_key := ""
var _reveal_generation := 0


func _ready() -> void:
	_build()


func set_active(value: bool) -> void:
	if active == value:
		return
	active = value
	manager.page_active = value
	if active:
		_review_key = ""
		manager.changed.connect(_render)
		manager.preview_ready.connect(_receive_preview)
		_render()
		if manager.revision == 0:
			manager.refresh()
	else:
		_reveal_generation += 1
		manager.changed.disconnect(_render)
		manager.preview_ready.disconnect(_receive_preview)
		_clear_preview()
		_clear_picker()
		picker.hide()
		_cancel_delete()
		more_button.set_pressed_no_signal(false)
		_show_more(false)


func _exit_tree() -> void:
	if is_instance_valid(manager):
		set_active(false)


func _label(parent: Node, text := "") -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(label)
	return label


func _button(parent: Node, text: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 32
	button.pressed.connect(callback)
	parent.add_child(button)
	return button


func _scroll(parent: Node, height: float) -> ScrollContainer:
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size.y = height
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	parent.add_child(scroll)
	return scroll


func _build() -> void:
	add_theme_constant_override("separation", 6)
	current_label = _label(self)
	current_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	current_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	content_scroll = _scroll(self, 80)
	content_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 6)
	content_scroll.add_child(content)
	var top := HBoxContainer.new()
	content.add_child(top)
	import_button = _button(top, "导入角色…", _choose_zip.bind(false))
	var space := Control.new()
	space.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(space)
	refresh_button = _button(top, "刷新", manager.refresh)
	refresh_button.flat = true
	refresh_button.add_theme_stylebox_override("hover", StyleBoxEmpty.new())
	var body := HBoxContainer.new()
	content.add_child(body)
	body.add_theme_constant_override("separation", 8)
	list = ItemList.new()
	list.custom_minimum_size = Vector2(180, 130)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.item_selected.connect(_select)
	body.add_child(list)
	var preview := VBoxContainer.new()
	preview.custom_minimum_size.x = 136
	body.add_child(preview)
	var preview_panel := PanelContainer.new()
	preview_panel.custom_minimum_size = Vector2(136, 92)
	preview_panel.add_theme_stylebox_override("panel", Palette._list_panel_style())
	preview.add_child(preview_panel)
	preview_image = TextureRect.new()
	preview_image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview_image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	preview_image.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	preview_panel.add_child(preview_image)
	placeholder = _label(preview_panel, "点击查看预览")
	placeholder.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	placeholder.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	preview_button = _button(preview, "查看预览", _preview)
	var actions := HBoxContainer.new()
	content.add_child(actions)
	actions.alignment = BoxContainer.ALIGNMENT_END
	switch_button = _button(actions, "使用", _switch)
	more_button = _button(actions, "更多", func(): _show_more(more_button.button_pressed))
	more_button.toggle_mode = true
	more_actions = HBoxContainer.new()
	content.add_child(more_actions)
	details_button = _button(more_actions, "详细信息", _show_details)
	details_button.toggle_mode = true
	update_button = _button(more_actions, "更新…", _choose_zip.bind(true))
	delete_button = _button(more_actions, "移除…", _confirm_delete)
	more_actions.hide()
	detail_scroll = _scroll(content, 90)
	detail = _label(detail_scroll)
	detail_scroll.hide()
	delete_panel = VBoxContainer.new()
	content.add_child(delete_panel)
	delete_label = _label(delete_panel)
	var delete_actions := HBoxContainer.new()
	delete_panel.add_child(delete_actions)
	delete_confirm_button = _button(delete_actions, "确认移除", _delete_confirmed)
	_button(delete_actions, "保留角色", _cancel_delete)
	delete_panel.hide()
	review_scroll = _scroll(content, 96)
	review_label = _label(review_scroll)
	review_scroll.hide()
	confirmation_row = HBoxContainer.new()
	content.add_child(confirmation_row)
	confirm_button = _button(confirmation_row, "确认安装 / 更新", manager.confirm_install)
	discard_button = _button(confirmation_row, "放弃导入", manager.discard_review)
	confirmation_row.hide()
	capability_label = _label(content)
	capability_label.hide()
	# Progress remains visible even when expanded details/confirmation scroll.
	var feedback := _scroll(self, 58)
	status_label = _label(feedback)
	cancel_button = _button(self, "取消切换", manager.cancel)
	cancel_button.hide()
	picker = FileDialog.new()
	add_child(picker)
	picker.title = "选择本地角色 ZIP"
	picker.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	picker.access = FileDialog.ACCESS_FILESYSTEM
	picker.use_native_dialog = true
	picker.filters = PackedStringArray(["*.zip ; 角色包 ZIP"])
	picker.canceled.connect(_clear_picker)


func _show_more(value: bool) -> void:
	more_actions.visible = value
	if not value:
		details_button.set_pressed_no_signal(false)
		detail_scroll.hide()
		_cancel_delete()
	else:
		_reveal(more_actions)


func _show_details() -> void:
	detail_scroll.visible = details_button.button_pressed
	if detail_scroll.visible:
		_reveal(detail_scroll)


func _reveal(control: Control) -> void:
	_reveal_generation += 1
	var generation := _reveal_generation
	# Visibility changes queue nested container layouts. Wait for their new bounds.
	await get_tree().process_frame
	await get_tree().process_frame
	if active and generation == _reveal_generation and is_instance_valid(control) and control.is_visible_in_tree():
		content_scroll.ensure_control_visible(control)


func _render() -> void:
	if not active or is_queued_for_deletion():
		return
	var actual: String = manager.pet.actual_character_id()
	if _shown_revision != manager.revision:
		_shown_revision = manager.revision
		_clear_preview()
		rows.assign(Bundled.rows())
		for row: Dictionary in manager.snapshot.get("entries", []):
			rows.append(row)
		list.clear()
		var selected := 0
		for i in range(rows.size()):
			var row := rows[i]
			var id := str(row.get("character_id", ""))
			var metadata: Dictionary = row.get("manifest", row)
			var name_text := plain(metadata.get("name", row.get("directory", "未知目录")))
			list.add_item(("● " if id == actual else "") + name_text)
			list.set_item_tooltip(i, name_text + "\n" + id)
			if id == selected_id:
				selected = i
		list.select(selected)
		selected_id = str(rows[selected].get("character_id", ""))
		_clear_preview()
	# Current marks follow runtime identity, even if a saved ID or scan is stale.
	for i in range(rows.size()):
		var row := rows[i]
		var metadata: Dictionary = row.get("manifest", row)
		list.set_item_text(i, ("● " if row.get("character_id") == actual else "") + plain(metadata.get("name", row.get("directory", "未知目录"))))
	current_label.text = "当前角色：%s" % plain(Bundled.display_name(actual))
	current_label.tooltip_text = current_label.text
	capability_label.text = manager.capability_message
	capability_label.visible = not capability_label.text.is_empty()
	var row := _selected()
	var metadata: Dictionary = row.get("manifest", row)
	var builtin := Bundled.known(selected_id)
	var managed := bool(row.get("managed", false))
	var ready: bool = manager.available()
	var supported: bool = manager.capability_message.is_empty()
	var explanation := "内置保底角色，始终不可卸载。" if builtin else ("安装清单已核对；切换时仍须严格验证媒体。" if managed else "仅发现描述或目录；身份、文件或媒体尚不可用。")
	if not str(row.get("error", "")).is_empty():
		explanation += "\n目录检查失败：" + plain(row.error)
	if not builtin and selected_id == actual:
		explanation += "\n当前角色不可更新，请先切换到其他角色。"
	detail.text = "名称：%s\n作者：%s\n版本：%s\nID：%s\n%s" % [plain(metadata.get("name", row.get("directory", "未知"))), plain(metadata.get("author", "内置角色" if builtin else "未提供")), plain(metadata.get("version", "随应用" if builtin else "未知")), plain(selected_id), explanation]
	detail.tooltip_text = detail.text
	import_button.disabled = not ready or not supported
	switch_button.disabled = not ready or selected_id == actual or not managed or (not builtin and not supported)
	update_button.disabled = not ready or not supported or builtin or not managed or selected_id == actual
	delete_button.disabled = not ready or builtin or not managed or not supported
	preview_button.disabled = not ready or builtin or not managed or not supported or not metadata.has("preview")
	refresh_button.disabled = not ready
	cancel_button.visible = manager.can_cancel()
	cancel_button.disabled = not manager.can_cancel()
	delete_confirm_button.disabled = not ready
	if manager.busy and manager.operation == "refresh":
		_clear_preview()
	var review: Dictionary = manager.review
	review_scroll.visible = not review.is_empty()
	confirmation_row.visible = not review.is_empty()
	confirm_button.visible = not review.is_empty()
	discard_button.visible = not review.is_empty()
	confirm_button.disabled = not ready
	discard_button.disabled = not ready
	if not review.is_empty():
		var meta: Dictionary = review.metadata
		var old := str(review.old_version)
		var relation := "首次安装" if old.is_empty() else ("升级" if Manager.Job.Store.compare_versions(meta.version, old) > 0 else "同优先级：仅完全相同内容可重复导入，否则拒绝")
		review_label.text = "待确认目标：%s\n版本：%s → %s\n%s\n名称：%s" % [plain(meta.character_id), "未安装" if old.is_empty() else plain(old), plain(meta.version), relation, plain(meta.name)]
		review_label.tooltip_text = review_label.text
		var key := str(review.expected.snapshot_sha256)
		if key != _review_key:
			_review_key = key
			_reveal(confirmation_row)
	else:
		_review_key = ""
	status_label.text = manager.phase if not str(manager.phase).is_empty() else ("" if manager.last_result.is_empty() else Manager.result_text(manager.last_result))
	if not manager.pet.character_switch.startup_complete:
		status_label.text = "正在恢复启动角色，请等待验证与收尾…"
	status_label.get_parent().visible = not status_label.text.is_empty()
	status_label.modulate = Color("74334b") if not manager.last_result.get("ok", true) and not manager.busy else Color.WHITE


static func plain(value: Variant) -> String:
	var text := str(value)
	# Labels are plain text. Remove control/bidi formatting from presentation only.
	for code in [10, 13, 9, 0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2066, 0x2067, 0x2068, 0x2069]:
		text = text.replace(String.chr(code), " ")
	return text


func _selected() -> Dictionary:
	var selection := list.get_selected_items()
	return rows[selection[0]] if not selection.is_empty() else {}


func _select(index: int) -> void:
	selected_id = str(rows[index].get("character_id", ""))
	_cancel_delete()
	_clear_preview()
	_render()


func _clear_preview() -> void:
	_preview_ticket = null
	preview_image.texture = null
	placeholder.visible = true
	placeholder.text = "内置角色" if Bundled.known(selected_id) else "点击查看预览"


func _preview() -> void:
	if active and not preview_button.disabled and manager.available():
		_clear_preview()
		# A unique request identity, not the long-lived page instance identity.
		_preview_ticket = RefCounted.new()
		if not manager.preview(selected_id, _preview_ticket.get_instance_id()):
			_preview_ticket = null


func _receive_preview(bytes: PackedByteArray, id: String, owner: int) -> void:
	if not active or is_queued_for_deletion() or _preview_ticket == null or owner != _preview_ticket.get_instance_id() or selected_id != id:
		return
	_preview_ticket = null
	var image := Image.new()
	if image.load_png_from_buffer(bytes) == OK and not image.is_empty():
		preview_image.texture = ImageTexture.create_from_image(image)
		placeholder.visible = false


func _choose_zip(update: bool) -> void:
	if not active or not manager.available() or (update and update_button.disabled) or (not update and import_button.disabled):
		return
	_clear_picker()
	_picker_callback = _zip_selected.bind(_picker_generation, selected_id if update else "")
	picker.file_selected.connect(_picker_callback)
	picker.popup_centered_ratio(0.7)


func _clear_picker() -> void:
	_picker_generation += 1
	if _picker_callback.is_valid() and picker.file_selected.is_connected(_picker_callback):
		picker.file_selected.disconnect(_picker_callback)
	_picker_callback = Callable()


func _zip_selected(path: String, generation: int, target: String) -> void:
	if not active or is_queued_for_deletion() or generation != _picker_generation:
		return
	_clear_picker()
	_cancel_delete()
	manager.review_zip(path, target)


func _switch() -> void:
	if active and not switch_button.disabled:
		_cancel_delete()
		_clear_preview()
		manager.switch_to(selected_id)


func _confirm_delete() -> void:
	if not active or delete_button.disabled or not manager.available():
		return
	_delete_id = selected_id
	delete_label.text = "移除角色：%s\n%s\n保留全局设置与角色偏好。" % [plain(selected_id), "先完整成功切回舞梓，再移除；切回或保存失败则不移除。" if selected_id == manager.pet.actual_character_id() else "将移除此非当前角色。"]
	delete_panel.show()
	_reveal(delete_panel)


func _cancel_delete() -> void:
	_delete_id = ""
	delete_panel.hide()


func _delete_confirmed() -> void:
	if not active or _delete_id.is_empty() or _delete_id != selected_id or not manager.available():
		return
	var target := _delete_id
	_cancel_delete()
	_clear_preview()
	manager.remove(target)
