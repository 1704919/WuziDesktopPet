extends Node2D

enum PetState { IDLE, REACTION, DRAGGING, THROWING, ROAMING, SLEEPING, WAKING }

const InputGuard = preload("res://scripts/input_guard.gd")
const DialogueManager = preload("res://scripts/dialogue_manager.gd")
const InactivityManager = preload("res://scripts/inactivity_manager.gd")
const DreamTalkManager = preload("res://scripts/dream_talk_manager.gd")
const DynamicHitShapeManager = preload("res://scripts/dynamic_hit_shape_manager.gd")
const PetWindowLayout = preload("res://scripts/pet_window_layout.gd")
const PetContextMenu = preload("res://scripts/pet_context_menu.gd")
const PetDragThrowMotion = preload("res://scripts/pet_drag_throw_motion.gd")
const WeatherReplyFormatter = preload("res://scripts/weather_reply_formatter.gd")
const StreamStatus = preload("res://scripts/stream_status.gd")
const StreamReplyFormatter = preload("res://scripts/stream_reply_formatter.gd")
const PetClipCatalogLoader = preload("res://scripts/pet_clip_catalog_loader.gd")
const PetMovementCatalogLoader = preload("res://scripts/pet_movement_catalog_loader.gd")
const PetRoamingController = preload("res://scripts/pet_roaming_controller.gd")
const PetAnimationPlayback = preload("res://scripts/pet_animation_playback.gd")
const PetIdleActionPicker = preload("res://scripts/pet_idle_action_picker.gd")
const CharacterPresentation = preload("res://scripts/character_presentation.gd")
const CharacterDiscovery = preload("res://scripts/character_discovery.gd")
const CharacterPackageStore = preload("res://scripts/character_package_store.gd")
const CharacterRuntimeSwitch = preload("res://scripts/character_runtime_switch.gd")
const CharacterManager = preload("res://scripts/character_manager.gd")
const SettingsWindow = preload("res://scripts/settings_window.gd")

# A reminder stays on screen long enough to be read and answered; if it is not
# answered the next poll asks again (see StreamReminderManager).
const STREAM_REMINDER_BUBBLE_SEC := 12.0
const STREAM_CONFIRM_ACTION := "stream_confirm"

var dialogue_manager := DialogueManager.new()
var inactivity_manager := InactivityManager.new()
var dream_talk_manager := DreamTalkManager.new()
var dynamic_hit_shape_manager := DynamicHitShapeManager.new()
var roaming_controller := PetRoamingController.new()
var animation_playback: PetAnimationPlayback
var settings_window: Window
var character_manager: Node

@onready var pet_visual: Node2D = $PetVisual
@onready var body_pivot: Node2D = $PetVisual/BodyPivot
@onready var pet_sprite: Sprite2D = $PetVisual/BodyPivot/PetSprite
@onready var pet_sprite_next: Sprite2D = $PetVisual/BodyPivot/PetSpriteNext
@onready var pet_video: VideoStreamPlayer = $PetVisual/BodyPivot/PetVideo
@onready var bubble = $Bubble
@onready var context_menu: Control = $ContextBubble
@onready var settings_store = $SettingsStore
@onready var reminder_manager = $ReminderManager
@onready var action_registry = $ActionRegistry
@onready var mood_manager = $MoodManager
@onready var action_coordinator = $ActionCoordinator
@onready var weather_manager = $WeatherManager
@onready var stream_manager = $StreamReminderManager

var config: Dictionary = {}
var feature_config: Dictionary = {}
var clips: Dictionary = {}
var movement_catalog: Dictionary = {}
var idle_video_textures: Array[Texture2D] = []
var idle_video_frame := 0
var idle_video_accum_sec := 0.0
var idle_runtime_stream: VideoStream
var video_runtime_enabled := false
var release_slim := false
var active_video_action_id := ""
var active_video_fps := 12.0
var active_video_frame_count := 0
var rng := RandomNumberGenerator.new()
# Last canonical room id written to the settings file, so the frequent polls
# only persist when the resolved room actually changes.
var stream_persisted_room_id := ""

var state: PetState = PetState.IDLE
var master_texture: Texture2D
var base_scale := 1.0
var base_position := Vector2(550, 210)
var base_body_pivot_position := Vector2(0, 161)

var idle_action_countdown_sec := 9.0
var last_idle_action_id := ""
var last_idle_action_category := ""
var idle_category_streak := 0

const MENU_EXIT := PetContextMenu.MENU_EXIT
const MENU_PLAY_ACTION := PetContextMenu.MENU_PLAY_ACTION
const MENU_ACTION_BACK := PetContextMenu.MENU_ACTION_BACK
const MENU_STREAM_NOW := PetContextMenu.MENU_STREAM_NOW
const MENU_WEATHER_NOW := PetContextMenu.MENU_WEATHER_NOW
const MENU_SETTINGS := PetContextMenu.MENU_SETTINGS
const MENU_ACTION_CATEGORY_BACK := PetContextMenu.MENU_ACTION_CATEGORY_BACK
const MENU_TOGGLE_ROAMING := PetContextMenu.MENU_TOGGLE_ROAMING
const MENU_ACTION_PAGE_UP := PetContextMenu.MENU_ACTION_PAGE_UP
const MENU_ACTION_PAGE_DOWN := PetContextMenu.MENU_ACTION_PAGE_DOWN
const ACTION_CATEGORY_MENU_BASE := PetContextMenu.ACTION_CATEGORY_MENU_BASE
const ACTION_MENU_BASE := PetContextMenu.ACTION_MENU_BASE
const CONTEXT_MENU_FIXED_ANCHOR := PetContextMenu.CONTEXT_MENU_FIXED_ANCHOR

const ACTION_PRIORITY_IDLE := 10
const ACTION_PRIORITY_ROAMING := 20
const ACTION_PRIORITY_DIALOGUE := 50
const ACTION_PRIORITY_CLICK := 60
const ACTION_PRIORITY_SLEEP := 80
const ACTION_PRIORITY_MANUAL := 90
const ACTION_PRIORITY_DRAG := 100
const ACTION_PRIORITY_WAKE := 110

var sequence_token := 0
var sequence_running := false
var active_clip_uses_visual_fade := false
const ACTION_VISUAL_FADE_MIN_ALPHA := 0.55
const ACTION_VISUAL_FADE_OUT_SEC := 0.045
const ACTION_VISUAL_FADE_IN_SEC := 0.060

var last_reaction_id := ""
var last_reaction_tier := ""
var reaction_cooldown_until_ms := 0
var last_rapid_click_line_ms := -100000
const RAPID_CLICK_LINE_COOLDOWN_MS := 1500
var active_clip_id := ""
var sleep_phase := "none"
var sleep_unavailable := false

# dsh-pet style Q-bounce state. Keep this independent from the click-reaction
# video cooldown so every completed click can retrigger the tactile feedback.
var click_squash_active := false
var click_squash_phase := 0
var click_squash_elapsed_sec := 0.0
var click_squash_from_y := 1.0
const CLICK_SQUASH_SCALE_Y := 0.55
const CLICK_SQUASH_COMPRESS_SEC := 0.055
const CLICK_SQUASH_REBOUND_SEC := 0.285

var pointer_pressed := false
var dragging := false
var drag_moved := false
var drag_mouse_start := Vector2i.ZERO
var drag_window_start := Vector2.ZERO
var drag_current_position := Vector2.ZERO
var drag_target_position := Vector2.ZERO
var drag_velocity := Vector2.ZERO
var throw_velocity := Vector2.ZERO
var drag_threshold_px := 12

var bubble_interactive := false
var overlay_interactive := false
var passthrough_polygon := PackedVector2Array()
var active_hit_action_id := "idle"
var active_hit_frame := 0
var dynamic_hit_shapes_ready := false
var character_presentation: Dictionary = {}
var character_hit_tracks: Dictionary = {}
var character_canvas := Vector2.ZERO
var character_anchor := Vector2.ZERO
var character_static_polygon := PackedVector2Array()
var character_last_transform := Transform2D()
var character_last_window_size := Vector2.ZERO
var context_menu_anchor := Vector2.ZERO
var manual_action_map: Dictionary = {}
var manual_category_map: Dictionary = {}
var character_actions_injected := false
var character_idle_token := -1
var character_discovery: Dictionary = {}
var character_packages: RefCounted
var character_package_recovery: Dictionary = {}
var character_switch: Node
var _builtin_runtime_config: Dictionary = {}
var _builtin_geometry: Dictionary = {}


func _ready() -> void:
	rng.randomize()
	_builtin_geometry = {"pivot": body_pivot.position, "sprite": pet_sprite.position,
		"video_position": pet_video.position, "video_size": pet_video.size}
	animation_playback = PetAnimationPlayback.new()
	animation_playback.name = "PetAnimationPlayback"
	add_child(animation_playback)
	animation_playback.configure(
		pet_sprite,
		pet_sprite_next,
		pet_video,
		body_pivot,
		Callable(self, "_is_sequence_token_current"),
		Callable(self, "_show_runtime_video"),
		Callable(self, "_hide_runtime_video"),
		Callable(self, "_set_active_hit_frame")
	)
	settings_store.load_settings()
	# Discovery is a description snapshot, never an activation decision. The
	# normal entrance starts with Wuzi; S11 validates a saved ID before switching.
	character_packages = CharacterPackageStore.new("builtin_wuzi")
	character_packages.bind_runtime_identity(Callable(self, "actual_character_id"))
	character_package_recovery = character_packages.recover()
	character_discovery = CharacterDiscovery.scan(settings_store.get_value("current_character_id", "builtin_wuzi"))
	_load_config()
	_builtin_runtime_config = config.duplicate(true)
	_load_feature_config()
	base_position = pet_visual.position
	PetWindowLayout.configure(get_viewport(), config, settings_store, base_position)
	_load_clips()
	_load_dynamic_hit_shapes()
	_load_idle_video()
	_load_movement_catalog()
	action_registry.load_catalog()
	_configure_feature_modules()

	base_scale = float(config.get("sprite_scale", 1.0))
	base_position = pet_visual.position
	base_body_pivot_position = body_pivot.position
	pet_visual.scale = Vector2.ONE * base_scale
	var interaction := config.get("interaction", {}) as Dictionary
	drag_threshold_px = int(interaction.get("drag_threshold_px", 12))

	master_texture = load(str(config.get("master_texture", ""))) as Texture2D
	if master_texture == null:
		push_error("Failed to load master texture")
		get_tree().quit(2)
		return

	pet_sprite.texture = master_texture
	pet_sprite_next.texture = null
	pet_sprite.modulate = Color.WHITE
	pet_sprite_next.modulate.a = 0.0

	_configure_mouse_passthrough()
	_setup_control_menu()
	_schedule_next_idle_action()
	_return_to_idle(false)
	character_switch = CharacterRuntimeSwitch.new()
	character_switch.pet = self
	add_child(character_switch)
	character_manager = CharacterManager.new()
	character_manager.pet = self
	add_child(character_manager)
	character_switch.call_deferred("restore_startup")
	call_deferred("_try_auto_birthday_easter_egg")


func _load_config() -> void:
	var file := FileAccess.open("res://config/pet_behavior.json", FileAccess.READ)
	if file == null:
		push_error("Unable to open pet_behavior.json")
		get_tree().quit(2)
		return

	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("pet_behavior.json is not a JSON object")
		get_tree().quit(2)
		return

	config = parsed as Dictionary
	# This profile is set only in the isolated release staging project.
	release_slim = str(config.get("runtime_profile", "dev_full")) == "release_slim"


func _configure_character_presentation() -> void:
	character_presentation = action_registry.catalog.presentation
	character_hit_tracks = action_registry.catalog.hit_shapes
	character_canvas = CharacterPresentation.vector(character_presentation.canvas)
	character_anchor = CharacterPresentation.vector(character_presentation.anchor)
	character_static_polygon = CharacterPresentation.polygon(character_presentation.static_hit)
	var window_size := CharacterPresentation.vector(character_presentation.window_size)
	config.window.width = int(window_size.x)
	config.window.height = int(window_size.y)
	config.sprite_scale = character_presentation.base_scale
	# The root remains the canvas centre; anchor is the Q-bounce pivot.
	# Media pixel normalization is separate from the one root display scale.
	body_pivot.position = character_anchor - character_canvas * 0.5
	for sprite: Sprite2D in [pet_sprite, pet_sprite_next]:
		sprite.position = character_canvas * 0.5 - character_anchor
		if not sprite.texture_changed.is_connected(_fit_character_texture.bind(sprite)):
			sprite.texture_changed.connect(_fit_character_texture.bind(sprite))
	pet_video.position = -character_anchor
	pet_video.size = character_canvas
	var half := character_canvas * float(config.sprite_scale) * 0.5
	pet_visual.position = pet_visual.position.clamp(half + Vector2(8, 8), window_size - half - Vector2(8, 8))


func _fit_character_texture(sprite: Sprite2D) -> void:
	if character_actions_injected and sprite.texture != null:
		sprite.scale = character_canvas / sprite.texture.get_size()


func _character_canvas_to_window(point: Vector2) -> Vector2:
	return body_pivot.to_global(point - character_anchor)


func _sync_character_bubble() -> void:
	if not character_actions_injected:
		return
	var window_size := get_viewport_rect().size
	character_last_transform = body_pivot.global_transform
	character_last_window_size = window_size
	bubble.configure_layout(_character_canvas_to_window(
		CharacterPresentation.vector(character_presentation.bubble_anchor)), window_size)
	# Menu geometry is also in window coordinates (no pet scale applied).
	config.window.width = int(window_size.x)
	config.window.height = int(window_size.y)


func _load_feature_config() -> void:
	var file := FileAccess.open("res://config/feature_config.json", FileAccess.READ)
	if file == null:
		feature_config = {}
		push_warning("feature_config.json not found")
		return

	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		feature_config = {}
		push_warning("feature_config.json is not a JSON object")
		return

	feature_config = parsed as Dictionary


func _configure_feature_modules() -> void:
	dialogue_manager.load_config()
	dream_talk_manager.load_config()
	inactivity_manager.configure(
		feature_config.get("inactivity", {}) as Dictionary,
		Time.get_ticks_msec()
	)
	var mood_cfg := feature_config.get("mood", {}) as Dictionary
	mood_manager.configure(mood_cfg)
	action_coordinator.configure(
		action_registry,
		feature_config.get("action_coordinator", {}) as Dictionary
	)
	var reminder_cfg := feature_config.get("reminders", {}) as Dictionary
	reminder_manager.configure(reminder_cfg)
	var stored_reminders := bool(settings_store.get_value(
		"reminders_enabled",
		bool(reminder_cfg.get("enabled", true))
	))
	reminder_manager.set_enabled(stored_reminders)
	reminder_manager.set_water_interval_minutes(settings_store.get_water_interval_minutes())

	var weather_cfg := feature_config.get("weather", {}) as Dictionary
	var stored_weather_variant: Variant = settings_store.get_value("weather", {})
	var stored_weather: Dictionary = {}
	if typeof(stored_weather_variant) == TYPE_DICTIONARY:
		stored_weather = stored_weather_variant as Dictionary
	weather_manager.configure(weather_cfg, stored_weather)

	var stream_cfg := feature_config.get("stream_reminder", {}) as Dictionary
	var stored_stream_variant: Variant = settings_store.get_value(
		"stream_reminder",
		{}
	)
	var stored_stream: Dictionary = {}
	if typeof(stored_stream_variant) == TYPE_DICTIONARY:
		stored_stream = stored_stream_variant as Dictionary
	stream_manager.configure(stream_cfg, stored_stream)
	stream_persisted_room_id = str(stored_stream.get("resolved_room_id", ""))

	var roaming_cfg := config.get("roaming", {}) as Dictionary
	var stored_roaming_enabled := bool(settings_store.get_value(
		"roaming_enabled",
		true
	))
	roaming_controller.configure(
		roaming_cfg,
		movement_catalog,
		stored_roaming_enabled
	)

	reminder_manager.reminder_due.connect(_on_reminder_due)
	weather_manager.weather_updated.connect(_on_weather_updated)
	weather_manager.reminder_due.connect(_on_weather_reminder_due)
	weather_manager.request_failed.connect(_on_weather_request_failed)
	stream_manager.stream_updated.connect(_on_stream_updated)
	stream_manager.reminder_due.connect(_on_stream_reminder_due)
	stream_manager.request_failed.connect(_on_stream_request_failed)
	bubble.action_selected.connect(_on_bubble_action_selected)
	bubble.interactive_changed.connect(_on_bubble_interactive_changed)
	bubble.bounds_changed.connect(_on_bubble_bounds_changed)
	context_menu.interactive_changed.connect(_on_overlay_interactive_changed)




func _persist_window_position() -> void:
	PetWindowLayout.persist_position(settings_store)


func _setup_control_menu() -> void:
	context_menu.item_selected.connect(_on_control_menu_id_pressed)
	context_menu.message_submitted.connect(_on_chat_submitted)
	context_menu.bounds_changed.connect(_configure_mouse_passthrough)
	get_window().focus_exited.connect(_on_main_focus_exited)


func _open_control_menu(local_position: Vector2) -> void:

	context_menu_anchor = local_position
	var switching: bool = is_instance_valid(character_switch) and character_switch.busy
	PetContextMenu.open_root(
		context_menu, config, local_position, roaming_controller.is_enabled(),
		manual_action_map, manual_category_map, switching,
		not character_actions_injected or action_registry.roaming_available()
	)


func _open_action_picker() -> void:
	PetContextMenu.open_action_picker(
		context_menu,
		action_registry.manual_menu_config(config),
		context_menu_anchor,
		manual_action_map,
		manual_category_map
	)


func _open_action_category(category_id: String, page_index: int = 0) -> void:
	PetContextMenu.open_action_category(
		context_menu,
		action_registry.manual_menu_config(config),
		context_menu_anchor,
		category_id,
		manual_action_map,
		manual_category_map,
		page_index
	)


func _on_control_menu_id_pressed(id: int) -> void:
	if is_instance_valid(character_switch) and character_switch.busy and id not in [MENU_SETTINGS, MENU_WEATHER_NOW, MENU_STREAM_NOW, MENU_EXIT]:
		return
	_register_user_activity()
	if manual_action_map.has(id):
		if sleep_phase != "none":
			bubble.say(dream_talk_manager.chat_reply(settings_store.get_nickname()), 3.6)
			return
		var spec := manual_action_map.get(id, {}) as Dictionary
		if not spec.is_empty():
			_play_manual_action(spec)
		return
	if id >= ACTION_CATEGORY_MENU_BASE and manual_category_map.has(id):
		var category_id := str(manual_category_map.get(id, ""))
		if not category_id.is_empty():
			_open_action_category(category_id)
		return

	match id:
		MENU_PLAY_ACTION:
			_open_action_picker()
		MENU_ACTION_CATEGORY_BACK:
			_open_action_picker()
		MENU_ACTION_PAGE_UP, MENU_ACTION_PAGE_DOWN:
			var navigation := manual_category_map.get(id, {}) as Dictionary
			var category_id := str(navigation.get("category_id", ""))
			var page_index := int(navigation.get("page_index", 0))
			if not category_id.is_empty():
				_open_action_category(category_id, page_index)
		MENU_ACTION_BACK:
			_open_control_menu(context_menu_anchor)
		MENU_WEATHER_NOW:
			_request_weather_now()
		MENU_STREAM_NOW:
			_request_stream_now()
		MENU_SETTINGS:
			_open_settings()
		MENU_TOGGLE_ROAMING:
			_set_roaming_enabled(not roaming_controller.is_enabled())
		MENU_EXIT:
			_quit_pet()


func _play_manual_action(spec: Dictionary) -> void:
	var action_id := str(spec.get("id", ""))
	var kind := str(spec.get("kind", "clip"))
	if character_actions_injected:
		if not action_registry.accepts_request(action_id, "manual", ACTION_PRIORITY_MANUAL):
			return
		# Only explicit semantic bindings grant sleep; ignore supplied menu kinds.
		kind = "idle" if action_id == action_registry.idle_action_id() else "clip"
		if action_id == action_registry.sleep_entry_id():
			kind = "sleep"
		if kind == "idle":
			var request: Dictionary = action_coordinator.request_action(action_id, "manual", ACTION_PRIORITY_MANUAL)
			if not request.accepted:
				return

	match kind:
		"idle":
			_cancel_active_action()
			_return_to_idle(false)
		"sleep":
			_start_sleep_entry("manual", ACTION_PRIORITY_MANUAL)
		"clip":
			_request_coordinated_clip(
				action_id,
				"manual",
				ACTION_PRIORITY_MANUAL,
				true,
				PetState.REACTION
			)
		_:
			_cancel_active_action()
			_return_to_idle(false)


func _on_chat_submitted(text: String) -> void:
	if is_instance_valid(character_switch) and character_switch.busy:
		return
	if not InputGuard.check(text, InputGuard.MESSAGE_LIMIT).ok:
		return
	_register_user_activity()
	_handle_command_text(text)


func _handle_command_text(text: String) -> void:
	if _is_sleep_dream_state():
		bubble.say(
			dream_talk_manager.chat_reply(settings_store.get_nickname()),
			4.0
		)
		return

	var result := dialogue_manager.submit_message(
		text,
		settings_store.get_nickname()
	)
	_apply_dialogue_result(result, "dialogue")


func _apply_dialogue_result(
	result: Dictionary,
	source: String
) -> void:
	if result.is_empty():
		return

	var mood_event := str(result.get("mood_event", ""))
	if not mood_event.is_empty():
		mood_manager.apply_event(mood_event)

	var reply := str(result.get("text", ""))
	if str(result.get("intent", "")) == "mood_query":
		# Use the current MoodManager snapshot; static templates can lie.
		reply = dialogue_manager.mood_reply(
			str(mood_manager.get_snapshot().get("mood", "normal"))
		)
	if not reply.is_empty():
		bubble.say(reply, 4.0)

	var action_request := str(result.get("action_request", ""))
	if character_actions_injected:
		# Dialogue result IDs are exact local allowlist keys, never commands or URLs.
		if source != "dialogue" or not action_registry.accepts_request(action_request, "dialogue", ACTION_PRIORITY_DIALOGUE):
			return
	if not action_request.is_empty() and action_request == action_registry.sleep_entry_id():
		_start_sleep_entry(source, ACTION_PRIORITY_DIALOGUE)
	elif not action_request.is_empty():
		_request_coordinated_clip(
			action_request,
			source,
			ACTION_PRIORITY_DIALOGUE,
			true,
			PetState.REACTION
		)


func _say_event_feedback(kind: String, duration: float = 3.2) -> void:
	var text := dialogue_manager.event_reply(kind)
	if not text.is_empty():
		bubble.say(text, duration)


func _try_auto_birthday_easter_egg() -> void:
	var date := Time.get_date_dict_from_system()
	var year := int(date.get("year", -1))
	var last_year := int(settings_store.get_value(
		"last_birthday_auto_trigger_year",
		-1
	))
	var result := dialogue_manager.birthday_auto_event(
		date,
		last_year
	) as Dictionary
	if result.is_empty():
		return

	settings_store.set_value(
		"last_birthday_auto_trigger_year",
		year
	)
	_apply_dialogue_result(result, "birthday_auto")


func _open_settings(field: String = "nickname") -> void:
	context_menu.hide_menu(false)
	if not is_instance_valid(settings_window):
		settings_window = SettingsWindow.new()
		settings_window.character_manager = character_manager
		add_child(settings_window)
		settings_window.interactive_changed.connect(_on_overlay_interactive_changed)
		settings_window.save_requested.connect(_on_common_settings_requested)
		settings_window.reload_requested.connect(_reload_common_settings)
	settings_window.fields.stream_enabled.tooltip_text = StreamReplyFormatter.build_settings_hint(stream_manager.check_interval_sec, stream_manager.retry_interval_sec)
	settings_window.fields.weather_enabled.tooltip_text = "天气由 Open-Meteo 提供；开启后定时查看，天气变化时提醒。"
	settings_window.open_for(_common_settings_values(), field)


func _common_settings_values() -> Dictionary:
	return {"nickname": settings_store.get_nickname(), "weather_city": weather_manager.location_query,
		"weather_enabled": weather_manager.enabled, "stream_room": stream_manager.room_query,
		"stream_label": stream_manager.label, "stream_enabled": stream_manager.enabled,
		"reminders_enabled": reminder_manager.enabled,
		"water_interval_minutes": str(int(reminder_manager.water_interval_sec / 60.0))}


func _save_common_settings(changes: Dictionary) -> Dictionary:
	var patch := changes.duplicate(true)
	var current := _common_settings_values()
	# Persist any missing service defaults from the current runtime, not a stale
	# form snapshot. R03 still validates the entire candidate before committing.
	var groups := {"weather": {"weather_city": "location_query", "weather_enabled": "enabled"},
		"stream_reminder": {"stream_room": "room_query", "stream_label": "label", "stream_enabled": "enabled"}}
	for group: String in groups:
		var mapping: Dictionary = groups[group]
		if not mapping.keys().any(func(key): return changes.has(key)):
			continue
		var stored: Variant = settings_store.get_value(group, {})
		if stored is Dictionary:
			for key: String in mapping:
				if not patch.has(key) and not stored.has(mapping[key]):
					patch[key] = current[key]
	var result: Dictionary = settings_store.save_common_settings(patch)
	if not result.ok:
		return result
	if result.changed.has("weather_city") or result.changed.has("weather_enabled"):
		weather_manager.apply_settings(settings_store.get_value("weather", {}))
	if result.changed.has("stream_room") or result.changed.has("stream_label") or result.changed.has("stream_enabled"):
		stream_manager.apply_settings(settings_store.get_value("stream_reminder", {}))
		stream_persisted_room_id = stream_manager.resolved_room_id
	if result.changed.has("water_interval_minutes"):
		reminder_manager.set_water_interval_minutes(settings_store.get_water_interval_minutes())
	if result.changed.has("reminders_enabled"):
		reminder_manager.set_enabled(bool(settings_store.get_value("reminders_enabled", true)))
	return result


func _on_common_settings_requested(changes: Dictionary) -> void:
	settings_window.finish_save(_save_common_settings(changes))


func _reload_common_settings() -> void:
	settings_store.load_settings()
	if not settings_store.last_error.is_empty():
		settings_window.finish_save({"ok": false, "error": settings_store.last_error})
		return
	for group in ["weather", "stream_reminder"]:
		if not settings_store.get_value(group, {}) is Dictionary:
			settings_window.finish_save({"ok": false, "error": "invalid_settings_group"})
			return
	weather_manager.configure(feature_config.get("weather", {}), settings_store.get_value("weather", {}))
	stream_manager.configure(feature_config.get("stream_reminder", {}), settings_store.get_value("stream_reminder", {}))
	stream_persisted_room_id = stream_manager.resolved_room_id
	reminder_manager.set_enabled(bool(settings_store.get_value("reminders_enabled", true)))
	reminder_manager.set_water_interval_minutes(settings_store.get_water_interval_minutes())
	settings_window.reset_form(_common_settings_values())


func _persist_service_settings(key: String, values: Dictionary) -> bool:
	var stored: Variant = settings_store.get_value(key, {})
	if not stored is Dictionary:
		return false
	var merged: Dictionary = stored.duplicate(true)
	merged.merge(values, true)
	return settings_store.set_value(key, merged)


func _request_weather_now() -> void:
	if str(weather_manager.location_query).is_empty():
		bubble.say("先在设置里填写天气城市吧～", 3.0)
		_open_settings("weather_city")
		return
	if weather_manager.is_busy():
		bubble.say("天气还在查询，请稍候～", 3.0)
		return

	bubble.say("我去瞄一眼天气～", 2.2)
	weather_manager.refresh_now()


func _request_stream_now() -> void:
	if str(stream_manager.room_query).is_empty():
		bubble.say("先在设置里填写直播间号吧～", 3.0)
		_open_settings("stream_room")
		return
	if stream_manager.is_busy():
		bubble.say("直播间状态还在查询，请稍候～", 3.0)
		return
	bubble.say("我去看看直播间～", 2.2)
	stream_manager.refresh_now()


func _on_weather_updated(summary: Dictionary) -> void:
	_persist_service_settings(
		"weather",
		weather_manager.export_settings()
	)
	if not summary.get("manual", false):
		return

	var weather_text := _build_weather_reply(summary)
	bubble.say(
		dream_talk_manager.format_notice("weather", weather_text)
		if _is_sleep_dream_state()
		else weather_text,
		7.0
	)


func _build_weather_reply(summary: Dictionary) -> String:
	return WeatherReplyFormatter.build(summary)


func _on_weather_reminder_due(text: String) -> void:
	bubble.say(
		dream_talk_manager.format_notice("weather", text)
		if _is_sleep_dream_state()
		else text,
		6.0
	)


func _on_weather_request_failed(message: String) -> void:
	bubble.say(
		dream_talk_manager.format_notice("weather", message)
		if _is_sleep_dream_state()
		else message,
		4.5
	)


func _on_stream_updated(status: Dictionary, manual: bool) -> void:
	# Keep the canonical room id on disk so the next start can query it
	# directly. Only write when it actually changed: polls run every couple of
	# minutes and must not rewrite the settings file each time.
	var resolved := str(status.get("room_id", ""))
	if resolved != stream_persisted_room_id:
		if _persist_service_settings("stream_reminder", stream_manager.export_settings()):
			stream_persisted_room_id = resolved

	if not manual:
		return
	var report := StreamReplyFormatter.build_check(status, stream_manager.label, stream_manager.enabled)
	bubble.say(
		dream_talk_manager.format_notice("stream", report)
		if _is_sleep_dream_state()
		else report,
		6.0
	)


func _on_stream_reminder_due(text: String, repeated: bool) -> void:
	# Nothing is written to disk here on purpose: the reminder is only settled by
	# the user pressing the button. Until then every poll asks again, and the
	# asking stops by itself once the broadcast ends.
	#
	# Only the first ask of a broadcast animates the pet. An unanswered reminder
	# comes back every 30 seconds, and waving again each time would be noise on
	# top of a bubble that already says the same thing.
	var dreaming := _is_sleep_dream_state()
	bubble.ask(
		dream_talk_manager.format_notice("stream", text) if dreaming else text,
		[{"id": STREAM_CONFIRM_ACTION, "label": "知道啦"}],
		STREAM_REMINDER_BUBBLE_SEC
	)
	if not dreaming and not repeated:
		_request_coordinated_clip(
			"click_wave_video",
			"stream",
			ACTION_PRIORITY_DIALOGUE,
			true,
			PetState.REACTION
		)


func _on_stream_confirmed() -> void:
	# The manager only accepts an answer for the broadcast it actually asked
	# about, so a click that arrives after the stream ended changes nothing.
	#
	# Deliberately no acknowledgement bubble: the bubble dismisses itself right
	# after emitting the action, so anything said here would be wiped by that
	# same dismissal. The reminder closing and staying closed is the feedback.
	if not stream_manager.confirm():
		return
	_persist_service_settings(
		"stream_reminder",
		stream_manager.export_settings()
	)


func _on_stream_request_failed(message: String) -> void:
	bubble.say(
		dream_talk_manager.format_notice("stream", message)
		if _is_sleep_dream_state()
		else message,
		4.5
	)


func _on_reminder_due(text: String) -> void:
	bubble.say(
		dream_talk_manager.format_notice("reminder", text)
		if _is_sleep_dream_state()
		else text,
		5.0
	)


func _on_bubble_action_selected(action_id: String) -> void:
	match action_id:
		"stream_setup":
			_open_settings("stream_room")
		"weather_setup":
			_open_settings("weather_city")
		STREAM_CONFIRM_ACTION:
			_on_stream_confirmed()
		"dismiss":
			pass


func _on_bubble_interactive_changed(enabled: bool) -> void:
	bubble_interactive = enabled
	call_deferred("_configure_mouse_passthrough")


func _on_bubble_bounds_changed() -> void:
	_configure_mouse_passthrough()


func _on_overlay_interactive_changed(_enabled: bool) -> void:
	overlay_interactive = (
		context_menu.visible
		or (is_instance_valid(settings_window) and settings_window.visible)
	)
	call_deferred("_configure_mouse_passthrough")


func _quit_pet() -> void:
	_persist_window_position()
	settings_store.save_settings()
	get_tree().quit()


func _exit_tree() -> void:
	if is_instance_valid(settings_store):
		settings_store.set_window_position(
			DisplayServer.window_get_position(),
			false
		)
		settings_store.save_settings()



func _load_dynamic_hit_shapes() -> void:
	var interaction := config.get("interaction", {}) as Dictionary
	var dynamic_cfg := interaction.get("dynamic_hit_shape", {}) as Dictionary
	if not bool(dynamic_cfg.get("enabled", true)):
		dynamic_hit_shapes_ready = false
		return

	var catalog_path := str(
		dynamic_cfg.get("catalog", "res://config/video_hit_shapes.json")
	)
	dynamic_hit_shapes_ready = dynamic_hit_shape_manager.load_catalog(catalog_path)
	if not dynamic_hit_shapes_ready:
		push_warning("Dynamic hit-shape catalog unavailable; using fallback pet hitbox.")


func _align_builtin_canvas(action_id: String) -> void:
	# Wide props can put the standing pose off-centre in the encoded frame.
	# Register video, PNG and sprite-local hit polygons to the same fixed pivot.
	var spec: Dictionary = config.clips.get(action_id, {})
	var center_x: float = _builtin_geometry.video_size.x * 0.5
	var offset := Vector2(center_x - float(spec.get("canvas_anchor_x", center_x)), 0.0)
	pet_video.position = _builtin_geometry.video_position + offset
	pet_sprite.position = _builtin_geometry.sprite + offset
	pet_sprite_next.position = pet_sprite.position


func _set_active_hit_frame(action_id: String, frame_index: int) -> void:
	var next_action := action_id if not action_id.is_empty() else "idle"
	var next_frame := maxi(0, frame_index)
	if active_hit_action_id == next_action and active_hit_frame == next_frame:
		return
	if not character_actions_injected and active_hit_action_id != next_action:
		_align_builtin_canvas(next_action)
	active_hit_action_id = next_action
	active_hit_frame = next_frame
	_configure_mouse_passthrough()


func _fallback_character_polygon() -> PackedVector2Array:
	var interaction := config.get("interaction", {}) as Dictionary
	var hitbox := interaction.get("pet_hitbox", {}) as Dictionary
	var dynamic_cfg := interaction.get("dynamic_hit_shape", {}) as Dictionary
	var pad := float(dynamic_cfg.get("fallback_padding_px", 12.0))
	var left := base_position.x + float(hitbox.get("left", -125.0)) * base_scale - pad
	var top := base_position.y + float(hitbox.get("top", -155.0)) * base_scale - pad
	var right := base_position.x + float(hitbox.get("right", 125.0)) * base_scale + pad
	var bottom := base_position.y + float(hitbox.get("bottom", 161.0)) * base_scale + pad
	return PackedVector2Array([
		Vector2(left, top),
		Vector2(right, top),
		Vector2(right, bottom),
		Vector2(left, bottom)
	])


func _current_character_passthrough_polygon() -> PackedVector2Array:
	if character_actions_injected:
		var raw := character_static_polygon
		# While waiting for a real video frame, the visible image is the static
		# fallback. Missing or exhausted frame samples also use that same bound.
		if animation_playback.runtime_ready and pet_video.visible:
			var track: Dictionary = character_hit_tracks.get(active_video_action_id, {})
			if not track.is_empty():
				var frame := int(floor(pet_video.stream_position * float(track.fps)))
				if frame >= 0 and frame < track.frames.size():
					raw = CharacterPresentation.polygon({"polygon": track.frames[frame]})
		var transformed := PackedVector2Array()
		for point in raw:
			transformed.append(_character_canvas_to_window(point))
		return transformed
	if not dynamic_hit_shapes_ready:
		return _fallback_character_polygon()

	var raw := dynamic_hit_shape_manager.polygon_for(
		active_hit_action_id,
		active_hit_frame
	)
	if raw.size() < 3:
		return _fallback_character_polygon()

	var canvas_center := dynamic_hit_shape_manager.canvas_size * 0.5
	var transformed := PackedVector2Array()
	for point in raw:
		transformed.append(pet_sprite.to_global(point - canvas_center))
	return transformed


func _append_rect_corners(points: PackedVector2Array, rect: Rect2) -> void:
	var grown := rect.grow(2.0)
	points.append(grown.position)
	points.append(Vector2(grown.end.x, grown.position.y))
	points.append(grown.end)
	points.append(Vector2(grown.position.x, grown.end.y))


func _visible_ui_passthrough_rects() -> Array[Rect2]:
	var rects: Array[Rect2] = []
	if bubble.visible:
		rects.append(bubble.call("get_window_bounds") as Rect2)
	if context_menu.visible:
		rects.append(context_menu.get_global_rect())
	return rects


func _configure_mouse_passthrough() -> void:
	_sync_character_bubble()
	# Normal mode follows the alpha-derived polygon for the *current animation
	# frame*. This keeps standing, crouching and lying poses clickable without
	# leaving a large invisible rectangle over desktop icons.
	var character_polygon := _current_character_passthrough_polygon()

	var ui_rects := _visible_ui_passthrough_rects()
	if ui_rects.is_empty():
		passthrough_polygon = character_polygon
	else:
		# DisplayServer accepts one polygon. When UI is visible, use the convex
		# hull of the current character plus only the actually visible cards.
		# This is intentionally much smaller than the full transparent window.
		var combined := PackedVector2Array(character_polygon)
		for rect in ui_rects:
			_append_rect_corners(combined, rect)
		passthrough_polygon = Geometry2D.convex_hull(combined)

	DisplayServer.window_set_mouse_passthrough(passthrough_polygon)


func _load_clips() -> void:
	clips.clear()
	var runtime_cfg := config.get("video_runtime", {}) as Dictionary
	video_runtime_enabled = true if release_slim else bool(runtime_cfg.get("enabled", false))
	PetClipCatalogLoader.populate(clips, config, video_runtime_enabled, release_slim)


func _load_idle_video() -> void:
	idle_video_textures.clear()
	idle_runtime_stream = null

	var spec := config.get("idle_video", {}) as Dictionary
	if not bool(spec.get("enabled", false)):
		return

	var frames_dir := str(spec.get("frames_dir", ""))
	var frame_count := int(spec.get("frame_count", 0))
	if frames_dir.is_empty() or frame_count <= 0:
		push_warning("idle_video is enabled but not configured")
		return

	var runtime_video_path := "%s/runtime_alpha.ogv" % frames_dir.get_base_dir()
	if video_runtime_enabled and ResourceLoader.exists(runtime_video_path):
		idle_runtime_stream = load(runtime_video_path) as VideoStream
		if idle_runtime_stream == null:
			push_warning("Failed to load idle runtime video.")

	if release_slim:
		# Keep 121-frame timing metadata but do not attempt missing PNG loads.
		_reset_idle_video()
		return

	for index in range(frame_count):
		var path := "%s/%03d.png" % [frames_dir, index]
		var texture := load(path) as Texture2D
		if texture == null:
			push_warning("Failed to load idle-video frame: %s" % path)
			idle_video_textures.clear()
			return
		idle_video_textures.append(texture)

	_reset_idle_video()


func _idle_video_is_ready() -> bool:
	return not idle_video_textures.is_empty()


func _idle_runtime_is_ready() -> bool:
	return video_runtime_enabled and idle_runtime_stream != null


func _runtime_video_is_active() -> bool:
	return (
		is_instance_valid(pet_video)
		and (pet_video.visible or animation_playback.runtime_pending)
		and pet_video.stream != null
	)


func _show_runtime_video(
	stream: VideoStream,
	action_id: String,
	fps: float,
	frame_count: int,
	loop_playback: bool
) -> bool:
	if not video_runtime_enabled or stream == null or not is_instance_valid(pet_video):
		return false

	var clip := clips.get(action_id, {}) as Dictionary
	if not character_actions_injected and action_id == "idle":
		pet_sprite.texture = idle_video_textures[idle_video_frame] if _idle_video_is_ready() else master_texture
	elif clip.get("start_texture") != null:
		pet_sprite.texture = clip.get("start_texture") as Texture2D
	animation_playback.start_runtime(stream, loop_playback, bool(clip.get("bundled_profile", false)))

	active_video_action_id = action_id if not action_id.is_empty() else "idle"
	active_video_fps = maxf(1.0, fps)
	active_video_frame_count = maxi(0, frame_count)
	_set_active_hit_frame(active_video_action_id, 0)
	return true


func _hide_runtime_video(_clear_stream: bool = true) -> void:
	animation_playback.clear_runtime()

	pet_sprite.visible = true
	pet_sprite_next.visible = true
	active_video_action_id = ""
	active_video_frame_count = 0


func _pause_runtime_video_preserve_frame() -> void:
	if _runtime_video_is_active():
		animation_playback.pause_runtime_preserve_frame()


func _start_idle_runtime_video() -> bool:
	if not _idle_runtime_is_ready():
		return false
	var spec := config.get("idle_video", {}) as Dictionary
	return _show_runtime_video(
		idle_runtime_stream,
		"idle",
		float(spec.get("fps", 12.0)),
		int(spec.get("frame_count", 121)),
		true
	)


func _update_runtime_video_hit_frame() -> void:
	if character_actions_injected:
		if _runtime_video_is_active():
			_configure_mouse_passthrough()
		return
	if not _runtime_video_is_active() or active_video_frame_count <= 0:
		return

	var frame_index := int(floor(pet_video.stream_position * active_video_fps))
	frame_index = clampi(frame_index, 0, active_video_frame_count - 1)
	_set_active_hit_frame(active_video_action_id, frame_index)


func _reset_idle_video() -> void:
	idle_video_accum_sec = 0.0
	if idle_video_textures.is_empty():
		idle_video_frame = 0
		if not character_actions_injected:
			_set_active_hit_frame("idle", 0)
		return

	var spec := config.get("idle_video", {}) as Dictionary
	var start_frame := clampi(
		int(spec.get("start_frame", 0)),
		0,
		idle_video_textures.size() - 1
	)
	idle_video_frame = start_frame
	pet_sprite.texture = idle_video_textures[idle_video_frame]
	_set_active_hit_frame("idle", idle_video_frame)


func _update_idle_video(delta: float) -> void:
	if idle_video_textures.is_empty():
		return

	var spec := config.get("idle_video", {}) as Dictionary
	var fps := maxf(1.0, float(spec.get("fps", 24.0)))
	var start_frame := clampi(
		int(spec.get("start_frame", 0)),
		0,
		idle_video_textures.size() - 1
	)
	var end_frame := clampi(
		int(spec.get("end_frame", idle_video_textures.size() - 1)),
		start_frame,
		idle_video_textures.size() - 1
	)
	var frame_duration := 1.0 / fps

	idle_video_accum_sec += delta
	while idle_video_accum_sec >= frame_duration:
		idle_video_accum_sec -= frame_duration
		idle_video_frame += 1
		if idle_video_frame > end_frame:
			idle_video_frame = start_frame

	pet_sprite.texture = idle_video_textures[idle_video_frame]
	_set_active_hit_frame("idle", idle_video_frame)


func _load_movement_catalog() -> void:
	movement_catalog = PetMovementCatalogLoader.load_catalog(config)


func _configure_character_roaming() -> void:
	# Keep the existing controller's direction keys and motion envelope internal.
	# Only the requested animation ID is translated at its boundary.
	movement_catalog = {"ready": false, "clips": {}}
	if not action_registry.roaming_available():
		return
	for event in ["on_roam_left", "on_roam_right"]:
		if not _mapped_media_ready(action_registry.semantic_action(event)):
			return
	movement_catalog = {"ready": true, "clips": {
		"walk_left": {"direction": -1}, "walk_right": {"direction": 1}}}


func _roaming_media_ready() -> bool:
	return action_registry.roaming_available() and (
		_mapped_media_ready(action_registry.semantic_action("on_roam_left"))
		and _mapped_media_ready(action_registry.semantic_action("on_roam_right")))


func _update_roaming(delta: float) -> void:
	if roaming_controller.is_active():
		if state != PetState.ROAMING or not sequence_running:
			roaming_controller.cancel()
			_persist_window_position()
			return

		var current_position := DisplayServer.window_get_position()
		var usable_rect := PetWindowLayout.usable_rect_for_pet(
			current_position,
			base_position
		)
		var animation_time_sec := -1.0
		if (
			_runtime_video_is_active()
			and active_video_action_id == active_clip_id
		):
			animation_time_sec = maxf(0.0, pet_video.stream_position)

		var motion := roaming_controller.step_active(
			delta,
			current_position,
			base_position,
			usable_rect,
			animation_time_sec
		)
		var target_position: Variant = motion.get("position", current_position)
		if target_position is Vector2i and target_position != current_position:
			DisplayServer.window_set_position(target_position as Vector2i)
		if bool(motion.get("finished", false)):
			_persist_window_position()
		return

	var can_start := (
		state == PetState.IDLE
		and not sequence_running
		and sleep_phase == "none"
		and not pointer_pressed
		and not overlay_interactive
		and not bubble_interactive
	)
	var current_position := DisplayServer.window_get_position()
	var usable_rect := PetWindowLayout.usable_rect_for_pet(
		current_position,
		base_position
	)
	var action_id := roaming_controller.request_if_due(
		delta,
		can_start,
		current_position,
		base_position,
		usable_rect
	)
	if action_id.is_empty():
		return
	# Revalidate both directions at the request boundary, not on every frame.
	if character_actions_injected and not _roaming_media_ready():
		roaming_controller.configure(config.get("roaming", {}), {}, false)
		return

	var mapped_id: String = action_registry.semantic_action(
		"on_roam_left" if action_id == "walk_left" else "on_roam_right")
	if _request_coordinated_clip(
		mapped_id,
		"roaming",
		ACTION_PRIORITY_ROAMING,
		true,
		PetState.ROAMING
	):
		if not roaming_controller.mark_started(action_id):
			_cancel_active_action()
			_return_to_idle(false)
	else:
		roaming_controller.cancel()


func _set_roaming_enabled(value: bool) -> void:
	if value and not roaming_controller.is_available():
		settings_store.set_value("roaming_enabled", false)
		bubble.say("桌面漫游素材还没准备好。", 2.4)
		return

	if not value:
		_interrupt_roaming()
	roaming_controller.set_enabled(value)
	settings_store.set_value("roaming_enabled", value)
	bubble.say("桌面漫游已%s。" % ("开启" if value else "关闭"), 2.4)



func _interrupt_roaming() -> void:
	if state != PetState.ROAMING and not roaming_controller.is_active():
		return

	roaming_controller.cancel()
	if state == PetState.ROAMING and sequence_running:
		_cancel_active_action()
	if state == PetState.ROAMING:
		_return_to_idle(false)
	_persist_window_position()


func _process(delta: float) -> void:
	if is_instance_valid(character_switch) and character_switch.busy:
		return
	if character_actions_injected and (body_pivot.global_transform != character_last_transform or get_viewport_rect().size != character_last_window_size):
		_configure_mouse_passthrough()
	if animation_playback.runtime_failed and active_video_action_id == "idle":
		# Do not retry an undecodable idle stream every process frame.
		idle_runtime_stream = null
		_hide_runtime_video()
	# dsh-pet advances Q-bounce on its shared ~60 fps interaction tick rather
	# than as a one-shot animation. Updating it before early returns keeps the
	# bounce fluid even while another click/drag input is being processed.
	_update_click_squash(delta)
	_update_inactivity_rest()
	_update_runtime_video_hit_frame()

	if pointer_pressed:
		_update_drag(delta)
		return

	if state == PetState.THROWING:
		_update_throw(delta)
		return

	_update_roaming(delta)
	if state == PetState.ROAMING:
		return

	if state == PetState.IDLE and not sequence_running:
		if _idle_runtime_is_ready():
			if not _runtime_video_is_active() or active_video_action_id != "idle":
				_start_idle_runtime_video()
		elif _idle_video_is_ready():
			_update_idle_video(delta)

		var idle_cfg := config.get("idle_actions", {}) as Dictionary
		if (
			bool(idle_cfg.get("enabled", true))
			and not overlay_interactive
			and not bubble_interactive
		):
			idle_action_countdown_sec -= delta
			if idle_action_countdown_sec <= 0.0:
				_schedule_next_idle_action()
				_start_random_idle_action()
				return


func _on_main_focus_exited() -> void:
	# An IME candidate window may transiently own focus during composition.
	if context_menu.visible and not context_menu.is_composing():
		context_menu.hide_menu(false)


func _dismiss_overlays() -> void:
	if context_menu.visible:
		context_menu.hide_menu(false)
	elif is_instance_valid(settings_window) and settings_window.visible:
		settings_window.close_settings()


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		if not event.echo and not context_menu.is_composing():
			_dismiss_overlays()
		# Escape never exits the pet. During IME composition LineEdit handles it.
		return
	if overlay_interactive and event is InputEventMouseButton:
		if context_menu.visible and event.pressed and not context_menu.is_composing() and not context_menu.contains_point(event.position):
			context_menu.hide_menu(false)
		return # Let Controls receive inside clicks; never start a drag here.
	if is_instance_valid(character_switch) and character_switch.busy:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			_open_control_menu(CONTEXT_MENU_FIXED_ANCHOR)
		return
	if character_actions_injected and not pointer_pressed and event is InputEventMouseButton and bubble.visible and bubble.get_global_rect().has_point(event.position):
		return

	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		_register_user_activity()
		# Restore the original desktop-pet interaction: the context menu opens
		# at one stable position beside the character, independent of cursor.
		_open_control_menu(CONTEXT_MENU_FIXED_ANCHOR)
		return

	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_begin_drag()
		else:
			_end_drag()


func _begin_drag() -> void:
	if pointer_pressed or overlay_interactive:
		return
	_register_user_activity()
	if sleep_phase != "none":
		_interrupt_sleep_by_user()
		return

	pointer_pressed = true
	dragging = false
	drag_moved = false
	drag_mouse_start = DisplayServer.mouse_get_position()

	var window_pos := DisplayServer.window_get_position()
	drag_window_start = Vector2(window_pos.x, window_pos.y)
	drag_current_position = drag_window_start
	drag_target_position = drag_window_start
	drag_velocity = Vector2.ZERO

	if state == PetState.THROWING:
		state = PetState.IDLE
		throw_velocity = Vector2.ZERO

	if sequence_running:
		_cancel_active_action()
		state = PetState.IDLE

func _update_drag(delta: float) -> void:
	var mouse_now := DisplayServer.mouse_get_position()
	var offset_i := mouse_now - drag_mouse_start
	var offset := Vector2(offset_i.x, offset_i.y)

	if not dragging:
		if offset.length() < float(drag_threshold_px):
			return

		dragging = true
		drag_moved = true
		_say_event_feedback("drag_start")
		_cancel_active_action()
		state = PetState.DRAGGING

		var current_pos := DisplayServer.window_get_position()
		drag_current_position = Vector2(current_pos.x, current_pos.y)
		drag_velocity = Vector2.ZERO

		var drag_action: String = action_registry.choose_event("on_drag", rng.randf(), config)
		if not drag_action.is_empty():
			_request_coordinated_clip(
				drag_action,
				"drag",
				ACTION_PRIORITY_DRAG,
				false,
				PetState.DRAGGING
			)

	drag_target_position = drag_window_start + offset

	var motion := PetDragThrowMotion.step_drag(
		drag_current_position,
		drag_target_position,
		drag_velocity,
		delta,
		config
	)
	drag_velocity = motion.get("velocity", drag_velocity)
	drag_current_position = motion.get("position", drag_current_position)

	DisplayServer.window_set_position(Vector2i(
		roundi(drag_current_position.x),
		roundi(drag_current_position.y)
	))


func _end_drag() -> void:
	if not pointer_pressed:
		return

	pointer_pressed = false

	if dragging:
		dragging = false
		if sequence_running:
			_cancel_active_action()
		_start_throw_or_idle()
		if state != PetState.THROWING:
			_persist_window_position()
			_say_event_feedback("drag_end")
	else:
		# Trigger only after a completed click. This prevents drag starts and a
		# fast double-click from restarting the reaction on mouse-down.
		_trigger_click_reaction()


func _cancel_active_action(
	clear_coordinator: bool = true,
	preserve_visual_transform: bool = false,
	preserve_visual_content: bool = false
) -> void:
	sequence_token += 1
	sequence_running = false
	active_clip_id = ""
	active_clip_uses_visual_fade = false
	_cancel_action_visual_fade(not preserve_visual_content)
	if clear_coordinator:
		action_coordinator.cancel("cancelled")
		_clear_sleep_session()
		roaming_controller.cancel()

	if not preserve_visual_transform:
		_reset_visual_transform()
	if preserve_visual_content:
		return
	if character_actions_injected:
		_start_character_idle()
		return

	if _runtime_video_is_active():
		_hide_runtime_video()
	_reset_idle_video()
	if not _start_idle_runtime_video():
		pet_sprite.texture = (
			idle_video_textures[idle_video_frame]
			if _idle_video_is_ready()
			else master_texture
		)
		pet_sprite.modulate = Color.WHITE
		pet_sprite_next.modulate.a = 0.0
		pet_sprite_next.texture = null


func _start_throw_or_idle() -> void:
	var launch := PetDragThrowMotion.prepare_throw(drag_velocity, config)
	if bool(launch.get("assign_velocity", false)):
		throw_velocity = launch.get("velocity", throw_velocity)
	if not bool(launch.get("should_throw", false)):
		_return_to_idle()
		return

	var current_pos := DisplayServer.window_get_position()
	drag_current_position = Vector2(current_pos.x, current_pos.y)
	state = PetState.THROWING
	sequence_running = false
	_reset_visual_transform()


func _update_throw(delta: float) -> void:
	var motion := PetDragThrowMotion.step_throw(
		drag_current_position,
		throw_velocity,
		delta,
		config,
		DisplayServer.screen_get_usable_rect(),
		base_position
	)
	if not bool(motion.get("enabled", false)):
		_return_to_idle()
		return

	drag_current_position = motion.get("position", drag_current_position)
	throw_velocity = motion.get("velocity", throw_velocity)
	DisplayServer.window_set_position(Vector2i(
		roundi(drag_current_position.x),
		roundi(drag_current_position.y)
	))

	if bool(motion.get("settled", false)):
		_return_to_idle()
		_persist_window_position()
		_say_event_feedback("drag_end")
		return


func _reset_visual_transform() -> void:
	click_squash_active = false
	click_squash_phase = 0
	click_squash_elapsed_sec = 0.0
	click_squash_from_y = 1.0

	pet_visual.position = base_position
	pet_visual.scale = Vector2.ONE * base_scale
	pet_visual.rotation = 0.0
	body_pivot.position = base_body_pivot_position
	body_pivot.scale = Vector2.ONE
	body_pivot.rotation = 0.0
	_configure_mouse_passthrough()


func _ease_out_back(t: float) -> float:
	# Standard easeOutBack (same family used by dsh-pet): slight overshoot
	# above 1.0, then settle without a second hard snap.
	var c1 := 1.70158
	var c3 := c1 + 1.0
	var x := t - 1.0
	return 1.0 + c3 * x * x * x + c1 * x * x


func _update_click_squash(delta: float) -> void:
	if not click_squash_active:
		return

	var dt := minf(maxf(delta, 0.0), 1.0 / 30.0)
	click_squash_elapsed_sec += dt

	if click_squash_phase == 0:
		var t := clampf(
			click_squash_elapsed_sec / CLICK_SQUASH_COMPRESS_SEC,
			0.0,
			1.0
		)
		# Smoothly continue from the *current* scale. This is the important
		# continuous-click behaviour: retriggering never teleports from a rebound
		# frame straight to 55%, it compresses from wherever the previous bounce
		# currently is.
		var eased := 1.0 - pow(1.0 - t, 2.0)
		var y := lerpf(click_squash_from_y, CLICK_SQUASH_SCALE_Y, eased)
		body_pivot.scale = Vector2(1.0, y)

		if t >= 1.0:
			click_squash_phase = 1
			click_squash_elapsed_sec = 0.0
			body_pivot.scale = Vector2(1.0, CLICK_SQUASH_SCALE_Y)
		_configure_mouse_passthrough()
		return

	var rebound_t := clampf(
		click_squash_elapsed_sec / CLICK_SQUASH_REBOUND_SEC,
		0.0,
		1.0
	)
	var rebound_y := lerpf(
		CLICK_SQUASH_SCALE_Y,
		1.0,
		_ease_out_back(rebound_t)
	)
	body_pivot.scale = Vector2(1.0, rebound_y)

	if rebound_t >= 1.0:
		click_squash_active = false
		click_squash_phase = 0
		click_squash_elapsed_sec = 0.0
		click_squash_from_y = 1.0
		body_pivot.scale = Vector2.ONE
	_configure_mouse_passthrough()


func _start_click_squash() -> void:
	# dsh-pet's Q-bounce is repeatable on continuous clicks. Restart the curve
	# from the current Y scale rather than snapping to a fixed start frame.
	if bool(config.get("reduce_motion", false)):
		return

	body_pivot.position = base_body_pivot_position
	body_pivot.rotation = 0.0
	click_squash_from_y = clampf(body_pivot.scale.y, CLICK_SQUASH_SCALE_Y, 1.12)
	click_squash_phase = 0
	click_squash_elapsed_sec = 0.0
	click_squash_active = true


func _schedule_next_idle_action() -> void:
	var idle_cfg := config.get("idle_actions", {}) as Dictionary
	var interval := idle_cfg.get("interval_sec", [7.0, 13.0]) as Array
	var min_sec := 7.0
	var max_sec := 13.0

	if interval.size() >= 2:
		min_sec = float(interval[0])
		max_sec = float(interval[1])

	idle_action_countdown_sec = rng.randf_range(min_sec, max_sec)


func _start_random_idle_action() -> void:
	if bool(config.get("reduce_motion", false)):
		return

	var actions: Array[Dictionary] = action_registry.event_candidates("on_idle", config)
	if actions.is_empty():
		return

	var candidates: Array[Dictionary] = []

	for item in actions:
		var action := item as Dictionary
		var action_id := str(action.get("id", ""))
		if not action_registry.is_action_ready(action_id):
			continue
		var resolved_id: String = action_registry.resolve_action_id(action_id)
		if resolved_id.is_empty() or not PetClipCatalogLoader.accepts(clips.get(resolved_id, {})):
			continue
		var weight := maxf(0.0, float(action.get("weight", 1.0)))
		if weight <= 0.0:
			continue
		candidates.append({
			"id": action_id,
			"weight": weight,
			"category": str(action.get("category", ""))
		})

	# After two consecutive actions of one category the next successful draw
	# must come from another category, even if individual actions differ.
	var blocked_category := last_idle_action_category if not character_actions_injected and idle_category_streak >= 2 else ""
	var chosen_id := PetIdleActionPicker.choose(
		candidates, rng.randf(), last_idle_action_id, blocked_category
	)
	if chosen_id.is_empty():
		return
	if not _request_coordinated_clip(
		chosen_id,
		"idle",
		ACTION_PRIORITY_IDLE,
		true,
		PetState.REACTION
	):
		return

	# Never count a request rejected by the action coordinator as played.
	var chosen_category := ""
	for candidate in candidates:
		if str(candidate["id"]) == chosen_id:
			chosen_category = str(candidate["category"])
			break
	last_idle_action_id = chosen_id
	if chosen_category == last_idle_action_category:
		idle_category_streak += 1
	else:
		last_idle_action_category = chosen_category
		idle_category_streak = 1


func _is_sequence_token_current(token: int) -> bool:
	return token == sequence_token


func _cancel_action_visual_fade(restore_alpha: bool = true) -> void:
	animation_playback.cancel_visual_fade(restore_alpha)


func _fade_action_visual_alpha(
	target_alpha: float,
	duration_sec: float,
	token: int
) -> bool:
	return await animation_playback.fade_visual_alpha(
		target_alpha,
		duration_sec,
		token,
		bool(config.get("reduce_motion", false))
	)


func _is_sleep_transition_clip_id(clip_id: String) -> bool:
	for action_id in ["sleep_down", "sleep_loop", "wake_up"]:
		var runtime_id := str(action_registry.resolve_action_id(action_id))
		if clip_id == action_id or (not runtime_id.is_empty() and clip_id == runtime_id):
			return true
	return false


func _should_use_action_visual_fade(
	clip_id: String,
	source: String,
	target_state: PetState
) -> bool:
	if bool(config.get("reduce_motion", false)):
		return false
	if source in ["click", "drag", "roaming", "sleep_chain", "sleep_complete", "sleep_interrupt"]:
		return false
	if target_state in [PetState.SLEEPING, PetState.WAKING]:
		return false
	return character_actions_injected or not _is_sleep_transition_clip_id(clip_id)


func _return_to_idle_after_action(token: int, use_visual_fade: bool) -> void:
	if token != sequence_token:
		return
	if not use_visual_fade:
		_return_to_idle(false)
		return

	if not await _fade_action_visual_alpha(
		ACTION_VISUAL_FADE_MIN_ALPHA,
		ACTION_VISUAL_FADE_OUT_SEC,
		token
	):
		return
	if token != sequence_token:
		return

	# Swap to idle at the dimmed transition midpoint. The idle hit shape changes
	# at the same moment, so visible pixels and mouse passthrough stay aligned.
	_return_to_idle(false, true)
	if token != sequence_token:
		return
	await _fade_action_visual_alpha(
		1.0,
		ACTION_VISUAL_FADE_IN_SEC,
		token
	)


func _transition_to_video_texture(texture: Texture2D, token: int) -> void:
	await animation_playback.transition_to_texture(texture, token)


func _start_clip_sequence(
	clip_id: String,
	target_state: PetState,
	return_to_idle_after: bool,
	preserve_visual_transform: bool = false,
	use_visual_fade: bool = false
) -> void:
	var clip := clips.get(clip_id, {}) as Dictionary
	if not PetClipCatalogLoader.accepts(clip):
		return

	sequence_token += 1
	var token: int = sequence_token
	sequence_running = true
	active_clip_id = clip_id
	active_clip_uses_visual_fade = use_visual_fade
	state = target_state
	if not preserve_visual_transform:
		_reset_visual_transform()
	var loop_limit := 0
	var sleep_loop_id: String = action_registry.resolve_action_id(action_registry.semantic_action("on_sleep_loop"))
	if sleep_phase in ["looping", "simple"] and clip_id == sleep_loop_id:
		loop_limit = inactivity_manager.sleep_loop_cycles
	_run_clip_sequence(
		clip,
		token,
		return_to_idle_after,
		clip_id,
		false if character_actions_injected and target_state == PetState.ROAMING else bool(clip.get("loop", false)),
		loop_limit,
		use_visual_fade
	)


func _run_clip_sequence(
	clip: Dictionary,
	token: int,
	return_to_idle_after: bool,
	clip_id: String,
	loop_playback: bool,
	loop_limit: int = 0,
	use_visual_fade: bool = false
) -> void:
	var result := await animation_playback.play_clip(
		clip,
		token,
		clip_id,
		loop_playback,
		loop_limit,
		use_visual_fade,
		video_runtime_enabled,
		bool(config.get("reduce_motion", false)),
		ACTION_VISUAL_FADE_MIN_ALPHA,
		ACTION_VISUAL_FADE_OUT_SEC,
		ACTION_VISUAL_FADE_IN_SEC
	) as Dictionary
	if token != sequence_token:
		return
	if str(result.get("status", "")) == "degraded":
		# Do not hold a sleeping/roaming action or retry broken optional media.
		if sleep_phase != "none":
			sleep_unavailable = true
		if state == PetState.ROAMING:
			roaming_controller.configure(config.get("roaming", {}), {}, false)
		action_coordinator.mark_finished(clip_id)
		_return_to_idle(false)
		return
	if str(result.get("status", "")) != "finished":
		return

	action_coordinator.mark_finished(clip_id)
	active_clip_id = ""

	if not return_to_idle_after:
		sequence_running = false
		_on_nonreturning_clip_finished(clip_id, token)
		return

	if use_visual_fade:
		await _return_to_idle_after_action(token, true)
		return

	if str(result.get("backend", "")) == "direct":
		_reset_idle_video()
		var idle_texture: Texture2D = master_texture
		if _idle_video_is_ready():
			idle_texture = idle_video_textures[idle_video_frame]
		await _transition_to_video_texture(idle_texture, token)
		if token == sequence_token:
			_return_to_idle(false)
		return

	_return_to_idle(false)


func _trigger_click_reaction() -> void:
	var now_ms := Time.get_ticks_msec()
	var click: Dictionary = mood_manager.register_click(now_ms) as Dictionary
	var tier := str(click.get("tier", "normal"))
	var click_cfg := config.get("click_reactions", {}) as Dictionary

	var action_id: String = action_registry.choose_event("on_click", rng.randf(), config, tier)

	var tier_changed := tier != last_reaction_tier
	var cooldown_sec := float(click_cfg.get("cooldown_sec", 0.5))

	# Every click counts toward the mood tier and retriggers Q-bounce even while
	# the longer video is cooling down. Escalating to shy/angry can play at once.
	if now_ms >= reaction_cooldown_until_ms or tier_changed:
		if _request_coordinated_clip(
			action_id,
			"click",
			ACTION_PRIORITY_CLICK,
			true,
			PetState.REACTION,
			true
		):
			last_reaction_id = action_id
			last_reaction_tier = tier
			reaction_cooldown_until_ms = now_ms + int(cooldown_sec * 1000.0)

	_start_click_squash()
	if int(click.get("click_count", 0)) >= 6 and (
		int(click.get("click_count", 0)) == 6
		or now_ms - last_rapid_click_line_ms >= RAPID_CLICK_LINE_COOLDOWN_MS
	):
		_say_event_feedback("click_spam", 3.0)
		last_rapid_click_line_ms = now_ms


func _return_to_idle(
	cancel_sequence: bool = true,
	preserve_visual_alpha: bool = false
) -> void:
	var ended_sleep_session := sleep_phase != "none"
	if roaming_controller.is_active():
		roaming_controller.cancel()
	if cancel_sequence:
		sequence_token += 1
	if not preserve_visual_alpha:
		_cancel_action_visual_fade(true)
	# A fresh interval begins after any action finishes (including roaming and
	# direct user interactions), never halfway through the previous animation.
	_schedule_next_idle_action()

	sequence_running = false
	active_clip_id = ""
	active_clip_uses_visual_fade = false
	sleep_phase = "none"
	state = PetState.IDLE
	if ended_sleep_session:
		inactivity_manager.finish_sleep(Time.get_ticks_msec())
	# A short community clip (including a one-shot PNG) can finish before the
	# tactile bounce. Finishing media must not truncate that independent feedback.
	if not (character_actions_injected and click_squash_active and not cancel_sequence):
		_reset_visual_transform()
	_reset_idle_video()
	if character_actions_injected:
		if cancel_sequence:
			action_coordinator.cancel("return_to_idle")
		_start_character_idle()
		return

	if not _start_idle_runtime_video():
		_hide_runtime_video()
		# Return directly to the first idle-video frame. Going through master_texture
		# for one frame caused the visible white/pose flash between action and idle.
		pet_sprite.texture = (
			idle_video_textures[idle_video_frame]
			if _idle_video_is_ready()
			else master_texture
		)
		pet_sprite.modulate = Color.WHITE
		pet_sprite_next.modulate.a = 0.0
		pet_sprite_next.texture = null


func _request_coordinated_clip(
	action_id: String,
	source: String,
	priority: int,
	return_to_idle_after: bool,
	target_state: PetState,
	preserve_visual_transform: bool = false
) -> bool:
	if is_instance_valid(character_switch) and character_switch.busy:
		return false
	# Validate media before taking ownership, so a removed/invalid clip cannot
	# displace an otherwise valid running action.
	var resolved_id: String = action_registry.resolve_action_id(action_id)
	if not PetClipCatalogLoader.accepts(clips.get(resolved_id, {})):
		return false
	var request := action_coordinator.request_action(
		action_id,
		source,
		priority,
		-1,
		0 if character_actions_injected else 15000
	) as Dictionary
	if not bool(request.get("accepted", false)):
		return false

	var runtime_id := str(request.get("action_id", ""))
	if runtime_id.is_empty() or not clips.has(runtime_id):
		action_coordinator.mark_finished(runtime_id)
		return false

	if target_state not in [PetState.SLEEPING, PetState.WAKING]:
		_clear_sleep_session()
	var use_visual_fade := _should_use_action_visual_fade(
		runtime_id,
		source,
		target_state
	)
	if sequence_running:
		var preserve_visual_content := (
			use_visual_fade
			and active_clip_uses_visual_fade
		)
		_cancel_active_action(
			false,
			preserve_visual_transform,
			preserve_visual_content
		)

	_start_clip_sequence(
		runtime_id,
		target_state,
		return_to_idle_after,
		preserve_visual_transform,
		use_visual_fade
	)
	if not sequence_running:
		action_coordinator.mark_finished(runtime_id)
		return false
	return true


func _start_character_idle() -> void:
	if character_idle_token == sequence_token:
		return
	character_idle_token = sequence_token
	_hide_runtime_video()
	var idle_id: String = action_registry.idle_action_id()
	var clip: Dictionary = clips.get(idle_id, {})
	pet_sprite.texture = master_texture
	pet_sprite_next.texture = null
	pet_sprite_next.modulate.a = 0.0
	_set_active_hit_frame(idle_id, 0)
	if not PetClipCatalogLoader.accepts(clip):
		return
	# Idle has no coordinator ownership and does not block the idle timer.
	# A completed or degraded idle is held; it is never retried every frame.
	var token := sequence_token
	await animation_playback.play_clip(clip, token, idle_id,
		bool(clip.get("loop", true)), 0, false, true,
		bool(config.get("reduce_motion", false)),
		ACTION_VISUAL_FADE_MIN_ALPHA, ACTION_VISUAL_FADE_OUT_SEC, ACTION_VISUAL_FADE_IN_SEC)


func _clear_sleep_session() -> void:
	if sleep_phase == "none":
		return
	sleep_phase = "none"
	inactivity_manager.finish_sleep(Time.get_ticks_msec())
	if state in [PetState.SLEEPING, PetState.WAKING]:
		state = PetState.IDLE


func _mapped_media_ready(action_id: String) -> bool:
	if action_id.is_empty() or not action_registry.is_action_ready(action_id):
		return false
	return PetClipCatalogLoader.accepts(clips.get(action_registry.resolve_action_id(action_id), {}))


func _sleep_loop_ready() -> bool:
	if sleep_unavailable or action_registry.sleep_mode() == "disabled":
		return false
	var events := ["on_sleep_loop"] if action_registry.sleep_mode() == "simple" else ["on_sleep_enter", "on_sleep_loop", "on_wake"]
	for event: String in events:
		if not _mapped_media_ready(action_registry.semantic_action(event)):
			return false
	return true


func _start_sleep_entry(source: String, priority: int) -> bool:
	if sleep_phase != "none" or not _sleep_loop_ready():
		return false
	sleep_phase = "simple" if action_registry.sleep_mode() == "simple" else "entering"
	inactivity_manager.set_sleep_frozen(true)
	if not _request_coordinated_clip(
		action_registry.sleep_entry_id(), source, priority, false, PetState.SLEEPING
	):
		_clear_sleep_session()
		return false
	return true


func _on_nonreturning_clip_finished(clip_id: String, token: int) -> void:
	if token != sequence_token:
		return
	var sleep_down_id: String = action_registry.resolve_action_id(action_registry.semantic_action("on_sleep_enter"))
	var sleep_loop_id: String = action_registry.resolve_action_id(action_registry.semantic_action("on_sleep_loop"))
	if clip_id == sleep_loop_id and sleep_phase == "simple":
		_return_to_idle(false)
	elif clip_id == sleep_down_id and sleep_phase == "entering":
		if not _sleep_loop_ready():
			sleep_unavailable = true
			_return_to_idle(false)
			return
		sleep_phase = "looping"
		if not _request_coordinated_clip(
			action_registry.semantic_action("on_sleep_loop"), "sleep_chain",
			ACTION_PRIORITY_SLEEP, false, PetState.SLEEPING
		):
			sleep_unavailable = true
			_return_to_idle(false)
	elif clip_id == sleep_loop_id and sleep_phase == "looping":
		_start_wake("sleep_complete")


func _start_wake(source: String) -> void:
	_stop_sequence_preserve_frame()
	sleep_phase = "waking"
	if not _request_coordinated_clip(
		action_registry.semantic_action("on_wake"), source,
		ACTION_PRIORITY_WAKE, true, PetState.WAKING
	):
		sleep_unavailable = true
		_return_to_idle(false)


func _stop_sequence_preserve_frame() -> void:
	sequence_token += 1
	sequence_running = false
	active_clip_id = ""
	action_coordinator.cancel("sleep_interrupt")
	_pause_runtime_video_preserve_frame()
	_reset_visual_transform()
	pet_sprite_next.modulate.a = 0.0
	pet_sprite_next.texture = null


func _interrupt_sleep_by_user() -> void:
	match sleep_phase:
		"entering", "waiting_loop", "simple":
			# User rule: interrupting the enter-sleep animation goes straight
			# back to the default idle state.
			_cancel_active_action()
			_return_to_idle(false)
		"looping":
			# User rule: interrupting the actual sleep loop must wake through
			# the dedicated wake-up animation, never snap directly to idle.
			_start_wake("sleep_interrupt")
		"waking":
			pass
		_:
			sleep_phase = "none"


func _register_user_activity(now_ms: int = -1) -> void:
	inactivity_manager.note_user_activity(now_ms)
	_schedule_next_idle_action()
	_interrupt_roaming()


func _is_sleep_dream_state() -> bool:
	return sleep_phase in ["entering", "waiting_loop", "looping", "waking", "simple"]


func _update_inactivity_rest() -> void:
	if sleep_unavailable or action_registry.sleep_mode() == "disabled":
		return
	if sleep_phase != "none" or state != PetState.IDLE or sequence_running:
		return

	var now_ms := Time.get_ticks_msec()
	if not inactivity_manager.should_check_rest(now_ms):
		return

	inactivity_manager.schedule_next_rest_check(rng, now_ms)
	var decision := inactivity_manager.choose_long_idle_action(rng.randf(), rng.randf())
	if decision == "sleep":
		_start_sleep_entry("inactivity", ACTION_PRIORITY_SLEEP)
	elif decision == "sleepy" and not character_actions_injected:
		_request_coordinated_clip(
			"sleepy_video",
			"inactivity",
			ACTION_PRIORITY_IDLE,
			true,
			PetState.REACTION
		)


## S11 application API. IDs only; no package chooses roots, code or loaders.
func actual_character_id() -> String:
	return str($ActionRegistry.catalog.get("character_id", "builtin_wuzi")) if character_actions_injected else "builtin_wuzi"


func switch_character(id: String) -> Dictionary:
	if is_instance_valid(character_manager) and character_manager.disk_busy:
		return {"ok": false, "code": "busy", "message": "角色包任务正在进行，请等待收尾。"}
	return await character_switch.switch_to(id)


func cancel_character_switch() -> bool:
	return character_switch.cancel()


func uninstall_character(id: String) -> Dictionary:
	if is_instance_valid(character_manager) and character_manager.disk_busy:
		return {"ok": false, "code": "busy", "message": "角色包任务正在进行，不能卸载。"}
	return await character_switch.uninstall(id)


func _has_character_picture() -> bool:
	return (pet_sprite.visible and pet_sprite.texture != null) or (animation_playback.runtime_ready and pet_video.stream != null)


func _release_switch_pointer() -> void:
	# Mouse-up may have arrived while the switch owned input. Never leave a grab.
	var moving := pointer_pressed or dragging or state in [PetState.THROWING, PetState.ROAMING]
	pointer_pressed = false
	dragging = false
	drag_moved = false
	drag_velocity = Vector2.ZERO
	throw_velocity = Vector2.ZERO
	if moving:
		roaming_controller.cancel()
		_return_to_idle()


func _apply_prepared_character(prepared: Dictionary, ready_video: VideoStreamPlayer, window_position: Vector2i) -> void:
	# Commit is synchronous and non-yielding. Invalidate all old work first.
	sequence_token += 1
	character_idle_token = -1
	sequence_running = false
	active_clip_id = ""
	active_clip_uses_visual_fade = false
	animation_playback.cancel_visual_fade()
	animation_playback.clear_runtime()
	action_coordinator.cancel("character_switch")
	action_coordinator.last_request_ms = -1
	roaming_controller.cancel()
	inactivity_manager.reset()
	sleep_phase = "none"
	sleep_unavailable = false
	pointer_pressed = false
	dragging = false
	drag_moved = false
	drag_velocity = Vector2.ZERO
	throw_velocity = Vector2.ZERO
	drag_current_position = Vector2(window_position)
	drag_target_position = drag_current_position
	drag_window_start = drag_current_position
	drag_mouse_start = Vector2i.ZERO
	last_idle_action_id = ""
	last_idle_action_category = ""
	idle_category_streak = 0
	last_reaction_id = ""
	last_reaction_tier = ""
	reaction_cooldown_until_ms = 0
	last_rapid_click_line_ms = -100000
	mood_manager.click_count = 0
	mood_manager.last_click_ms = -1
	mood_manager.temporary_mood = ""
	mood_manager.temporary_until_ms = 0
	dialogue_manager.recent_topics.clear()
	manual_action_map.clear()
	manual_category_map.clear()
	context_menu.call("hide_menu", false)
	bubble.show_generation += 1
	bubble.dismiss(false)
	# Global service nodes/configurations and workbench remain the same instances.
	clips.clear()
	idle_video_textures.clear()
	idle_runtime_stream = null
	master_texture = null
	pet_sprite.texture = null
	pet_sprite_next.texture = null
	dynamic_hit_shape_manager = DynamicHitShapeManager.new()
	dynamic_hit_shapes_ready = false
	character_presentation.clear()
	character_hit_tracks.clear()
	character_static_polygon.clear()
	character_canvas = Vector2.ZERO
	character_anchor = Vector2.ZERO
	config = prepared.config
	# Resetting passthrough syncs the menu to the outgoing viewport until resize.
	var target_window_size := Vector2i(int(config.window.width), int(config.window.height))
	character_actions_injected = prepared.id != "builtin_wuzi"
	pet_visual.position = prepared.base_position
	if ready_video != null:
		var old_video := pet_video
		ready_video.visibility_layer = old_video.visibility_layer
		body_pivot.remove_child(old_video)
		old_video.free()
		pet_video = ready_video
		pet_video.name = "PetVideo"
		animation_playback.pet_video = pet_video
	if character_actions_injected:
		action_registry.catalog = prepared.catalog
		action_registry.character_injected = true
		clips = prepared.clips
		video_runtime_enabled = true
		_configure_character_presentation()
		_configure_character_roaming()
	else:
		action_registry.load_catalog()
		body_pivot.position = _builtin_geometry.pivot
		for sprite: Sprite2D in [pet_sprite, pet_sprite_next]:
			var fit := _fit_character_texture.bind(sprite)
			if sprite.texture_changed.is_connected(fit):
				sprite.texture_changed.disconnect(fit)
			sprite.position = _builtin_geometry.sprite
			sprite.scale = Vector2.ONE
		pet_video.position = _builtin_geometry.video_position
		pet_video.size = _builtin_geometry.video_size
		bubble.character_layout = false
		bubble.layout_anchor = bubble.BUBBLE_BOTTOM_RIGHT_ANCHOR
		bubble.layout_window_size = Vector2(bubble.WINDOW_WIDTH, bubble.WINDOW_HEIGHT)
		_load_clips()
		_load_dynamic_hit_shapes()
		_load_idle_video()
		_load_movement_catalog()
	master_texture = prepared.master
	pet_sprite.texture = master_texture
	pet_sprite.modulate = Color.WHITE
	pet_sprite_next.modulate.a = 0.0
	base_position = pet_visual.position
	base_scale = float(config.get("sprite_scale", 1.0))
	base_body_pivot_position = body_pivot.position
	state = PetState.IDLE
	_reset_visual_transform()
	active_hit_action_id = action_registry.idle_action_id()
	active_hit_frame = 0
	active_video_action_id = ""
	active_video_frame_count = 0
	idle_video_frame = 0
	idle_video_accum_sec = 0.0
	if ready_video != null:
		# Keep the exact playback that supplied the verified first frame. Do not
		# call play() again and silently replace it with an unverified new stream.
		animation_playback.runtime_ready = true
		pet_video.visible = true
		pet_video.paused = false
		pet_sprite.visible = false
		pet_sprite_next.visible = false
		active_video_action_id = action_registry.idle_action_id()
		active_video_fps = float(config.get("idle_video", {}).get("fps", 12))
		active_video_frame_count = 0 if character_actions_injected else int(config.get("idle_video", {}).get("frame_count", 121))
	else:
		pet_sprite.visible = true
		pet_video.visible = false
	character_idle_token = sequence_token
	roaming_controller.configure(config.get("roaming", {}), movement_catalog, bool(settings_store.get_value("roaming_enabled", true)))
	_schedule_next_idle_action()
	DisplayServer.window_set_size(target_window_size)
	DisplayServer.window_set_position(window_position)
	_configure_mouse_passthrough()
	character_packages.sync_runtime_identity()
