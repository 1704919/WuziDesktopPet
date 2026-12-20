extends Control

signal item_selected(id: int)
signal message_submitted(text: String)
signal interactive_changed(enabled: bool)
signal bounds_changed

const Guard = preload("res://scripts/input_guard.gd")
const Palette = preload("res://scripts/ui_theme.gd")
@onready var card: PanelContainer = $Card
@onready var content: VBoxContainer = $Card/Margin/Scroll/Content
@onready var items_box: VBoxContainer = $Card/Margin/Scroll/Content/Items
var chat: VBoxContainer
var chat_title: Label
var chat_input: LineEdit
var send_button: Button
var session_active := false
var _ime_frame := -1
var _chat_allowed := true
var submenu: PanelContainer
var submenu_scroll: ScrollContainer
var submenu_items: VBoxContainer
var _base_position := Vector2.ZERO
var _base_size := Vector2.ZERO
var _window_size := Vector2.ZERO
var _submenu_owner: Button
var _hover_ticket := 0
const SUBMENU_DELAY := 0.18
const SUBMENU_GAP := 6.0


func _ready() -> void:
	card.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	card.theme = Palette.create_theme()
	submenu = PanelContainer.new()
	submenu.theme = card.theme
	submenu.add_theme_stylebox_override("panel", card.get_theme_stylebox("panel"))
	add_child(submenu)
	var submenu_margin := MarginContainer.new()
	for edge in ["left", "top", "right", "bottom"]:
		submenu_margin.add_theme_constant_override("margin_" + edge, 8)
	submenu.add_child(submenu_margin)
	submenu_scroll = ScrollContainer.new()
	submenu_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	submenu_margin.add_child(submenu_scroll)
	submenu_items = VBoxContainer.new()
	submenu_items.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	submenu_scroll.add_child(submenu_items)
	submenu.hide()
	chat = VBoxContainer.new()
	content.add_child(chat)
	content.move_child(chat, 0)
	chat_title = Label.new()
	chat_title.add_theme_font_size_override("font_size", 13)
	chat.add_child(chat_title)
	var row := HBoxContainer.new()
	chat.add_child(row)
	chat_input = LineEdit.new()
	chat_input.max_length = Guard.MESSAGE_LIMIT
	chat_input.placeholder_text = "说点什么吧…"
	chat_input.custom_minimum_size.y = 34
	chat_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chat_input.add_theme_font_size_override("font_size", 14)
	chat_input.add_theme_color_override("font_placeholder_color", Color("#62536D"))
	row.add_child(chat_input)
	send_button = Button.new()
	send_button.text = "发送"
	send_button.custom_minimum_size = Vector2(52, 34)
	row.add_child(send_button)
	chat_input.text_changed.connect(_text_changed)
	chat_input.text_submitted.connect(_submit)
	chat_input.text_change_rejected.connect(func(_text): chat_title.text = "最多 50 字，已保留能输入的内容")
	send_button.pressed.connect(func(): _submit(chat_input.text))
	_text_changed("")
	hide()


func _notification(what: int) -> void:
	if what == MainLoop.NOTIFICATION_OS_IME_UPDATE:
		# Includes the commit notification, whose displayed composition is empty.
		_ime_frame = Engine.get_process_frames()


func is_composing() -> bool:
	return is_instance_valid(chat_input) and (chat_input.has_ime_text() or not DisplayServer.ime_get_text().is_empty() or _ime_frame == Engine.get_process_frames())


func open_menu(items: Array, at_position: Vector2, window_size: Vector2, show_chat := false, allow_chat := true) -> void:
	_close_submenu()
	_window_size = window_size
	if not session_active:
		chat_input.clear()
	session_active = true
	_chat_allowed = allow_chat
	chat.visible = show_chat
	chat_input.editable = allow_chat
	_text_changed(chat_input.text)
	_rebuild(items)
	show()
	# Scroll the contents only when a small role window cannot fit the menu.
	var wanted := content.get_combined_minimum_size() + Vector2(16, 16) + card.get_theme_stylebox("panel").get_minimum_size()
	size = Vector2(minf(292.0, window_size.x - 16.0), minf(wanted.y, window_size.y - 16.0))
	card.size = size
	position = Vector2(roundf(clampf(at_position.x, 8, maxf(8, window_size.x - size.x - 8))), roundf(clampf(at_position.y, 8, maxf(8, window_size.y - size.y - 8))))
	_base_size = size
	_base_position = position
	var submenu_width := minf(size.x, (window_size.x - 16.0 - SUBMENU_GAP) * 0.5)
	var opens_left := position.x + size.x - submenu_width >= submenu_width + SUBMENU_GAP + 8
	for button in items_box.get_children():
		if button.has_meta("submenu_label"):
			button.text = "   " + str(button.get_meta("submenu_label")) + ("  ‹" if opens_left else "  ›")
	$Card/Margin/Scroll.scroll_vertical = 0
	interactive_changed.emit(true)
	bounds_changed.emit()
	if show_chat and allow_chat:
		chat_input.grab_focus()


func hide_menu(_animated := true) -> void:
	# Closing is synchronous: no fading menu can accept a second submission.
	_close_submenu()
	session_active = false
	hide()
	chat_input.release_focus()
	chat_input.clear()
	_text_changed("")
	interactive_changed.emit(false)
	bounds_changed.emit()


func contains_point(local_point: Vector2) -> bool:
	return visible and Rect2(position, size).has_point(local_point)


func _text_changed(text: String) -> void:
	chat_title.text = "对她说  %d / 50" % text.length() if _chat_allowed else "角色切换中，请稍候再聊"
	send_button.disabled = not _chat_allowed or not Guard.check(text, Guard.MESSAGE_LIMIT).ok


func _submit(text: String) -> void:
	if not visible or not chat.visible or not _chat_allowed or is_composing():
		return
	var checked := Guard.check(text, Guard.MESSAGE_LIMIT)
	if not checked.ok:
		chat_title.text = "最多 50 字，请缩短后发送" if checked.error == "too_long" else "先说点什么吧～"
		return
	hide_menu(false)
	message_submitted.emit(checked.text)


func _rebuild(items: Array) -> void:
	for child in items_box.get_children():
		items_box.remove_child(child)
		child.queue_free()
	for raw in items:
		var spec := raw as Dictionary
		if bool(spec.get("separator", false)):
			var separator := HSeparator.new()
			separator.add_theme_constant_override("separation", 5)
			items_box.add_child(separator)
			continue
		var button := Button.new()
		var label := str(spec.get("label", ""))
		button.text = ("✓  " if bool(spec.get("checked", false)) else "   ") + label
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.custom_minimum_size = Vector2(184, 34)
		button.clip_text = true
		button.disabled = bool(spec.get("disabled", false))
		button.tooltip_text = str(spec.get("tooltip", label))
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.add_theme_font_size_override("font_size", 14)
		button.add_theme_color_override("font_color", Color("#2B2440"))
		button.add_theme_color_override("font_hover_color", Color("#211A38"))
		button.add_theme_color_override("font_disabled_color", Color("#9A94A5"))
		button.add_theme_stylebox_override("normal", _item_style(Color(0, 0, 0, 0)))
		button.add_theme_stylebox_override("hover", _item_style(Color("#E8DEF8")))
		button.add_theme_stylebox_override("pressed", _item_style(Color("#D8CCEF")))
		button.add_theme_stylebox_override("disabled", _item_style(Color(0, 0, 0, 0)))
		var id := int(spec.get("id", -1))
		button.set_meta("menu_id", id)
		if spec.has("submenu"):
			button.set_meta("submenu_label", label.trim_suffix("  ›"))
			button.pressed.connect(_show_submenu.bind(button, spec.submenu))
			button.mouse_entered.connect(_queue_submenu.bind(button, spec.submenu))
			button.mouse_exited.connect(_cancel_hover)
		else:
			button.pressed.connect(_on_item_pressed.bind(id, bool(spec.get("navigate", false))))
			button.mouse_entered.connect(_close_submenu)
		items_box.add_child(button)


func _cancel_hover() -> void:
	_hover_ticket += 1


func _queue_submenu(button: Button, items: Array) -> void:
	_cancel_hover()
	var ticket := _hover_ticket
	await get_tree().create_timer(SUBMENU_DELAY).timeout
	if ticket == _hover_ticket:
		_show_submenu(button, items)


func _close_submenu() -> void:
	_cancel_hover()
	if not is_instance_valid(submenu):
		return
	submenu.hide()
	if is_instance_valid(_submenu_owner):
		position = _base_position
		size = _base_size
		card.position = Vector2.ZERO
		card.size = _base_size
		bounds_changed.emit()
	_submenu_owner = null
	for child in submenu_items.get_children():
		submenu_items.remove_child(child)
		child.queue_free()


func _show_submenu(button: Button, items: Array) -> void:
	_cancel_hover()
	if not visible or not session_active or not is_instance_valid(button) or button.disabled or button.get_parent() != items_box:
		return
	if _submenu_owner == button and submenu.visible:
		return
	_close_submenu()
	_submenu_owner = button
	for spec: Dictionary in items:
		var action := Button.new()
		action.text = str(spec.get("label", "动作"))
		action.tooltip_text = action.text
		action.alignment = HORIZONTAL_ALIGNMENT_LEFT
		action.clip_text = true
		action.custom_minimum_size.y = 34
		action.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		action.add_theme_stylebox_override("normal", _item_style(Color.TRANSPARENT))
		action.add_theme_stylebox_override("hover", _item_style(Color("#E8DEF8")))
		action.set_meta("menu_id", int(spec.id))
		action.pressed.connect(_on_item_pressed.bind(int(spec.id)))
		submenu_items.add_child(action)
	# Keep both panels inside the pet window. Narrow role windows share the
	# available width; long lists scroll without replacing the category list.
	var width := minf(_base_size.x, (_window_size.x - 16.0 - SUBMENU_GAP) * 0.5)
	var main_pos := _base_position + Vector2(_base_size.x - width, 0)
	var height := minf(submenu_items.get_combined_minimum_size().y + 16 + submenu.get_theme_stylebox("panel").get_minimum_size().y, _window_size.y - 16)
	var left := main_pos.x >= width + SUBMENU_GAP + 8
	var sub_pos := Vector2(main_pos.x - width - SUBMENU_GAP if left else main_pos.x + width + SUBMENU_GAP,
		clampf(button.global_position.y, 8, _window_size.y - height - 8))
	position = Vector2(minf(main_pos.x, sub_pos.x), minf(main_pos.y, sub_pos.y))
	size = Vector2(width * 2 + SUBMENU_GAP, maxf(main_pos.y + _base_size.y, sub_pos.y + height) - position.y)
	card.position = main_pos - position
	card.size = Vector2(width, _base_size.y)
	submenu.position = sub_pos - position
	submenu.size = Vector2(width, height)
	submenu_scroll.scroll_vertical = 0
	submenu.show()
	bounds_changed.emit()


func _item_style(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(13)
	style.content_margin_left = 10
	style.content_margin_right = 10
	style.content_margin_top = 7
	style.content_margin_bottom = 7
	return style


func _on_item_pressed(id: int, navigation := false) -> void:
	if id < 0 or not visible:
		return
	if not navigation:
		hide_menu(false)
	item_selected.emit(id)
