extends Node

const Manifest = preload("res://scripts/character_manifest.gd")
const Picker = preload("res://scripts/pet_idle_action_picker.gd")
const SOURCE_PRIORITIES := {"idle": 10, "roaming": 20, "dialogue": 50, "click": 60,
	"inactivity": 80, "sleep_chain": 80, "manual": 90, "drag": 100,
	"sleep_complete": 110, "sleep_interrupt": 110}

const BUNDLED_CLICK_TIERS := {
	"builtin_wazi": {"normal": ["点击开心跃动"], "shy": ["点击害羞"], "angry": ["点击生气"]},
	"builtin_tuozi": {"normal": ["点击回应开心", "点击回应惊吓"], "shy": ["害羞"], "angry": ["点击回应生气"]},
}

const CATALOG_PATH := "res://config/action_catalog.json"

var catalog: Dictionary = {}
var character_injected := false


func load_catalog() -> Dictionary:
	character_injected = false
	var file := FileAccess.open(CATALOG_PATH, FileAccess.READ)
	if file == null:
		catalog = {}
		return catalog

	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		catalog = {}
		return catalog

	catalog = parsed as Dictionary
	return catalog


func get_action(action_id: String) -> Dictionary:
	var actions := catalog.get("actions", {}) as Dictionary
	return actions.get(action_id, {}) as Dictionary


func is_action_ready(action_id: String) -> bool:
	var spec := get_action(action_id)
	return bool(spec.get("ready", false))


func resolve_action_id(action_id: String) -> String:
	var current := action_id
	for _step in range(4):
		var spec := get_action(current)
		if spec.is_empty():
			return ""
		var source_action := str(spec.get("source_action", ""))
		if source_action.is_empty():
			return current
		if source_action == current:
			return ""
		current = source_action
	return ""


func all_action_ids() -> PackedStringArray:
	var result := PackedStringArray()
	var actions := catalog.get("actions", {}) as Dictionary
	for action_id in actions.keys():
		result.append(str(action_id))
	return result


## Pure-data injection; validation failure leaves the current registry intact.
## Media paths remain the responsibility of PetClipCatalogLoader/MediaSource.
func configure_character(manifest_json: String) -> Dictionary:
	var result := Manifest.parse_json(manifest_json)
	if not result.ok:
		return result
	var pending: Dictionary = result.manifest.duplicate(true)
	for id: String in pending.actions:
		pending.actions[id]["ready"] = true
	catalog = pending
	character_injected = true
	return {"ok": true}


func idle_action_id() -> String:
	return str(catalog.get("idle_action", "")) if character_injected else "idle"


## Priorities are application policy, never executable/configurable pack data.
func accepts_request(action_id: String, source: String, priority: int) -> bool:
	if priority < 0 or priority > 110:
		return false
	if not character_injected:
		return true
	if not SOURCE_PRIORITIES.has(source) or priority != int(SOURCE_PRIORITIES[source]):
		return false
	if source == "manual":
		return bool(get_action(action_id).get("selectable", false))
	if source == "inactivity":
		return sleep_mode() != "disabled" and action_id == sleep_entry_id()
	if source == "sleep_chain":
		return sleep_mode() == "sequence" and action_id == semantic_action("on_sleep_loop")
	if source in ["sleep_complete", "sleep_interrupt"]:
		return sleep_mode() == "sequence" and action_id == semantic_action("on_wake")
	if source == "roaming":
		return roaming_available() and action_id in [semantic_action("on_roam_left"), semantic_action("on_roam_right")]
	var event: String = {"idle": "on_idle", "click": "on_click", "drag": "on_drag", "dialogue": "on_dialogue"}[source]
	return action_id in (catalog.get("events", {}) as Dictionary).get(event, [])


func sleep_mode() -> String:
	return str(catalog.get("sleep", {}).get("mode", "disabled")) if character_injected else "sequence"


## Singleton semantic bindings never infer capability from an action's spelling.
func semantic_action(event: String) -> String:
	if not character_injected:
		return {"on_sleep_enter": "sleep_down", "on_sleep_loop": "sleep_loop", "on_wake": "wake_up",
			"on_roam_left": "walk_left", "on_roam_right": "walk_right"}.get(event, "")
	var ids: Array = catalog.get("events", {}).get(event, [])
	return str(ids[0]) if ids.size() == 1 else ""


func sleep_entry_id() -> String:
	if sleep_mode() == "disabled":
		return ""
	return semantic_action("on_sleep_loop" if sleep_mode() == "simple" else "on_sleep_enter")


func roaming_available() -> bool:
	return not semantic_action("on_roam_left").is_empty() and not semantic_action("on_roam_right").is_empty()


func event_candidates(event: String, builtin_config: Dictionary = {}, tier: String = "normal") -> Array[Dictionary]:
	var candidates: Array[Dictionary] = []
	if character_injected:
		if event not in ["on_idle", "on_click", "on_drag"]:
			return candidates
		var ids: Array = catalog.get("events", {}).get(event, [])
		if event == "on_click":
			var tiers: Dictionary = BUNDLED_CLICK_TIERS.get(catalog.get("character_id", ""), {})
			if not tiers.is_empty():
				ids = tiers.get(tier, tiers.normal)
		for id: String in ids:
			var spec := get_action(id)
			candidates.append({"id": id, "weight": spec.weight, "category": spec.category})
		return candidates
	# Keep the bundled data's order, weights, aliases and click escalation.
	if event == "on_idle":
		for spec: Dictionary in (builtin_config.get("idle_actions", {}) as Dictionary).get("actions", []):
			if str(spec.get("id", "")) != "sleepy_video":
				candidates.append(spec.duplicate())
	elif event == "on_click":
		var click: Dictionary = builtin_config.get("click_reactions", {})
		var defaults := {"normal": "click_happy_video", "shy": "click_shy_video", "angry": "click_angry_video"}
		var key := tier if defaults.has(tier) else "normal"
		candidates.append({"id": str(click.get(key + "_action", defaults[key])), "weight": 1.0})
	elif event == "on_drag":
		var interaction: Dictionary = builtin_config.get("interaction", {})
		candidates.append({"id": str(interaction.get("drag_action", "")), "weight": 1.0})
	return candidates


func choose_event(event: String, roll: float, builtin_config: Dictionary = {}, tier: String = "normal") -> String:
	var candidates: Array[Dictionary] = []
	for candidate in event_candidates(event, builtin_config, tier):
		if is_action_ready(str(candidate.get("id", ""))):
			candidates.append(candidate)
	return Picker.choose(candidates, roll)


func manual_menu_config(builtin_config: Dictionary) -> Dictionary:
	if not character_injected:
		return builtin_config
	var actions: Array[Dictionary] = []
	var categories: Array[Dictionary] = []
	var seen: Dictionary = {}
	for id in all_action_ids():
		var action := get_action(id)
		if not bool(action.get("selectable", false)):
			continue
		var category := str(action.get("category", ""))
		# A generated category key keeps arbitrary labels (including "general") distinct.
		if not seen.has(category):
			seen[category] = "category_%d" % seen.size()
			categories.append({"id": seen[category], "label": category if not category.is_empty() else "一般动作"})
		actions.append({"id": id, "label": id, "category": seen[category],
			"kind": "idle" if id == idle_action_id() else "clip"})
	return {"window": builtin_config.get("window", {}), "manual_actions": actions,
		"manual_action_categories": categories}
