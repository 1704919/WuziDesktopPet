extends Node

# Media validation runs in a separate Windows Job using this same application.
func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if OS.get_name() == "Windows" and not args.is_empty() and args[0] == "--s09-work":
		get_window().position = Vector2i(-20000, -20000)
		get_window().size = Vector2i(64, 64)
		var worker: GDScript = load("res://scripts/character_media_worker.gd")
		if worker == null:
			get_tree().quit(2)
			return
		add_child(worker.new())
		return
	var scene: PackedScene = preload("res://scenes/main.tscn")
	add_child(scene.instantiate())
