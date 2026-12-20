extends Window

signal interactive_changed(enabled: bool)
signal save_requested(changes: Dictionary)
signal reload_requested

const Frame = preload("res://scripts/frameless_window.gd")
const Palette = preload("res://scripts/ui_theme.gd")
const Settings = preload("res://scripts/settings_store.gd")
const CharacterPage = preload("res://scripts/character_page.gd")
var character_manager: Node
var character_page: Control
var fields: Dictionary = {}
var errors: Dictionary = {}
var baseline: Dictionary = {}
var tabs: TabContainer
var common_scroll: ScrollContainer
var footer: VBoxContainer
var status_label: Label
var reload_button: Button
var save_button: Button
var cancel_button: Button
var heading: Label
var saving := false


func _init() -> void:
	visible = false
	name = "SettingsWindow"


func _ready() -> void:
	title = "舞梓 · 设置"
	Frame.configure(self)
	always_on_top = false
	var area := Frame.usable_rect(self)
	min_size = Vector2i(480, 500).min(area.size)
	size = min_size
	position = area.position + (area.size - size) / 2
	close_requested.connect(close_settings)
	window_input.connect(_on_window_input)
	_build()
	visibility_changed.connect(_sync_character_page)
	Frame.add_resize_grip(self)


func _build() -> void:
	var panel := PanelContainer.new()
	panel.name = "Card"
	add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.theme = Palette.create_theme(true)
	panel.add_theme_stylebox_override("panel", Palette.panel_style())
	panel.theme.set_stylebox("panel", "TabContainer", StyleBoxEmpty.new())
	for state in ["tab_selected", "tab_unselected", "tab_hovered"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.90, 0.86, 0.96) if state == "tab_selected" else Color(0.96, 0.94, 0.98)
		style.content_margin_left = 18
		style.content_margin_right = 18
		style.content_margin_top = 7
		style.content_margin_bottom = 7
		style.corner_radius_top_left = 6
		style.corner_radius_top_right = 6
		panel.theme.set_stylebox(state, "TabContainer", style)
	for state in ["font_selected_color", "font_unselected_color", "font_hovered_color"]:
		panel.theme.set_color(state, "TabContainer", Color(0.12, 0.10, 0.16))
	var margin := MarginContainer.new()
	panel.add_child(margin)
	for edge in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + edge, 16)
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 10)
	margin.add_child(content)
	var title_row := HBoxContainer.new()
	content.add_child(title_row)
	heading = _label(title_row, "设置")
	heading.add_theme_font_size_override("font_size", 20)
	Frame.bind_drag_handle(heading, self)
	_button(title_row, "关闭", close_settings)
	tabs = TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(tabs)
	common_scroll = ScrollContainer.new()
	common_scroll.name = "常用"
	common_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tabs.add_child(common_scroll)
	var form := VBoxContainer.new()
	form.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form.add_theme_constant_override("separation", 5)
	common_scroll.add_child(form)
	_text_field(form, "nickname", "昵称", "如何称呼你（可留空）", Settings.InputGuard.NICKNAME_LIMIT)
	form.add_child(HSeparator.new())
	_toggle(form, "weather_enabled", "天气自动提醒")
	_text_field(form, "weather_city", "城市", "输入城市", Settings.CITY_LIMIT)
	form.add_child(HSeparator.new())
	_toggle(form, "stream_enabled", "直播自动提醒")
	_text_field(form, "stream_room", "直播间号", "仅数字", 10)
	_text_field(form, "stream_label", "主播称呼", "可留空", Settings.STREAM_LABEL_LIMIT)
	form.add_child(HSeparator.new())
	_toggle(form, "reminders_enabled", "日常提醒")
	_text_field(form, "water_interval_minutes", "喝水间隔（分钟）", "1–1440，默认 90", 4)
	character_page = CharacterPage.new()
	character_page.name = "角色"
	character_page.manager = character_manager
	tabs.add_child(character_page)
	footer = VBoxContainer.new()
	content.add_child(footer)
	status_label = _label(footer, "")
	status_label.add_theme_color_override("font_color", Color(0.65, 0.16, 0.23))
	status_label.hide()
	reload_button = _button(footer, "重新加载（放弃未保存修改）", func(): reload_requested.emit())
	reload_button.hide()
	var actions := HBoxContainer.new()
	actions.alignment = BoxContainer.ALIGNMENT_END
	footer.add_child(actions)
	cancel_button = _button(actions, "取消", close_settings)
	save_button = _button(actions, "保存", _save)
	tabs.tab_changed.connect(_on_tab_changed)


func _on_tab_changed(index: int) -> void:
	footer.visible = index == 0
	_sync_character_page()


func _sync_character_page() -> void:
	character_page.set_active(visible and tabs.current_tab == 1)


func _label(parent: Node, text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(label)
	return label


func _button(parent: Node, text: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(72, 34)
	button.pressed.connect(callback)
	parent.add_child(button)
	return button


func _text_field(parent: Node, key: String, caption: String, placeholder: String, limit: int) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var label := Label.new()
	label.text = caption
	label.custom_minimum_size.x = 76
	row.add_child(label)
	var input := LineEdit.new()
	input.name = key
	input.placeholder_text = placeholder
	input.max_length = limit
	input.set_meta("field_limit", limit)
	input.clear_button_enabled = true
	input.custom_minimum_size.y = 34
	input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(input)
	fields[key] = input
	_field_error(parent, key)
	input.text_change_rejected.connect(func(_value): show_error(key, "最多 %d 个字符，已保留可输入的内容。" % limit))


func _toggle(parent: Node, key: String, caption: String) -> void:
	var toggle := CheckButton.new()
	toggle.text = caption
	toggle.custom_minimum_size.y = 30
	parent.add_child(toggle)
	fields[key] = toggle
	_field_error(parent, key)


func _field_error(parent: Node, key: String) -> void:
	var label := _label(parent, "")
	label.add_theme_color_override("font_color", Color(0.65, 0.16, 0.23))
	label.add_theme_font_size_override("font_size", 12)
	label.hide()
	errors[key] = label


func open_for(values: Dictionary, focus_field: String = "nickname") -> void:
	# A repeated navigation only changes focus, never discards the open draft.
	if not visible:
		reset_form(values)
	tabs.current_tab = 1 if focus_field == "characters" else 0
	position = Frame.clamp_position(self, position)
	Frame.show_window(self)
	_sync_character_page()
	interactive_changed.emit(true)
	focus_on(focus_field)


func reset_form(values: Dictionary) -> void:
	baseline = values.duplicate(true)
	for key: String in fields:
		if fields[key] is LineEdit:
			# Display legacy values without turning truncation into an implicit edit.
			fields[key].max_length = maxi(int(fields[key].get_meta("field_limit")), str(values.get(key, "")).length())
			fields[key].text = str(values.get(key, ""))
		else:
			fields[key].set_pressed_no_signal(bool(values.get(key, false)))
	clear_errors()


func edited_values() -> Dictionary:
	var changes: Dictionary = {}
	for key: String in fields:
		var value: Variant = fields[key].text if fields[key] is LineEdit else fields[key].button_pressed
		if value != baseline.get(key):
			changes[key] = value
	return changes


func _save() -> void:
	if saving or not visible:
		return
	clear_errors()
	saving = true
	save_button.disabled = true
	save_requested.emit(edited_values())


func finish_save(result: Dictionary) -> void:
	saving = false
	save_button.disabled = false
	if result.ok:
		close_settings()
		return
	var error := str(result.get("error", ""))
	var messages := {"invalid_type": "请检查输入内容。", "too_long": "内容太长，请缩短后保存。",
		"invalid_interval": "喝水间隔需为 1–1440 分钟的整数。",
		"empty": "开启提醒前，请先填写城市。", "invalid_room": "直播间号需为 1–10 位数字。",
		"settings_changed": "设置已被其他程序修改。请重新加载后再编辑。",
		"invalid_settings_group": "已有设置格式异常，请检查设置文件后重新加载。"}
	show_error(str(result.get("field", "")), str(messages.get(error, "暂时无法保存，修改尚未生效，请稍后重试。")))
	reload_button.visible = error in ["settings_changed", "invalid_settings_group", "unsupported_settings_namespace", "invalid_settings_json"]


func clear_errors() -> void:
	for label: Label in errors.values():
		label.hide()
	status_label.hide()
	reload_button.hide()


func show_error(field: String, message: String) -> void:
	var label: Label = errors.get(field, status_label)
	label.text = message
	label.show()
	focus_on(field)


func focus_on(field: String) -> void:
	if not fields.has(field):
		return
	tabs.current_tab = 0
	fields[field].grab_focus()
	common_scroll.call_deferred("ensure_control_visible", fields[field])


func close_settings() -> void:
	if saving:
		return
	hide()
	baseline.clear()
	interactive_changed.emit(false)


func _on_window_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		close_settings()
		set_input_as_handled()
